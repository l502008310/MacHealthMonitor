import Foundation

// 单调调度、慢源隔离与停机（任务 mac-health-1B，计划 1B 节；设计 §3、§3.1）。
// 协调器为 actor：唯一调度循环、每源最多一个在途请求、慢读跳过下一次派发、
// 超时标失败但不重复启动仍阻塞的调用、暂停／睡眠分开记录并作废代次、
// 关闭先作废代次再等在途完成并关闭连接；订阅只允许一个视图模型，
// AsyncStream 采用 .bufferingNewest(1)，终止时移除续体，不保留整帧快照数组。
// 时钟可注入（主控裁定③）：生产用 SystemMonotonicClock（ContinuousClock），
// 测试注入可控时钟。Collector 协议（主控裁定②）由本文件定义；
// 硬件采集器在 2A/2B/3A 实现，本任务不含硬件访问。

// MARK: - 单调时钟抽象（主控裁定③）

/// 单调时钟协议：生产注入 SystemMonotonicClock（ContinuousClock），测试注入可控时钟。
/// 一个时钟实例只服务一个调度循环（sleep 的唤醒句柄为单槽）。
public protocol MonotonicClock: Sendable {
    /// 当前单调秒（整数秒，与 History／Metric 同基准）。
    func now() -> Int
    /// 挂起到目标秒。到点返回 true；被 wake() 或取消提前唤醒返回 false。
    @discardableResult
    func sleep(until target: Int) async -> Bool
    /// 提前唤醒全部睡眠等待者（协调器状态变化时调用）。
    func wake()
}

/// 生产单调时钟：ContinuousClock 基底的单调递增整数秒（初始化锚点）。
public final class SystemMonotonicClock: MonotonicClock, @unchecked Sendable {
    private let underlying = ContinuousClock()
    private let anchor: ContinuousClock.Instant
    private let lock = NSLock()
    private var sleeper: Task<Bool, Never>?

    public init() {
        anchor = underlying.now
    }

    public func now() -> Int {
        let elapsed = underlying.now - anchor
        let seconds = elapsed.components.seconds
        return seconds > 0 ? Int(seconds) : 0
    }

    public func sleep(until target: Int) async -> Bool {
        let delta = max(0, target - now())
        let task = Task<Bool, Never> {
            do {
                try await Task.sleep(nanoseconds: UInt64(delta) * 1_000_000_000)
            } catch {
                return false
            }
            return !Task.isCancelled
        }
        installSleeper(task)
        let result = await task.value
        clearSleeper(task)
        return result
    }

    public func wake() {
        lock.lock()
        let current = sleeper
        sleeper = nil
        lock.unlock()
        current?.cancel()
    }

    /// 登记当前睡眠任务（同步辅助：避免在 async 上下文直接调用 NSLock，
    /// Swift 6 语言模式下该用法为错误；本管线为 Swift 5 模式）。
    private func installSleeper(_ task: Task<Bool, Never>) {
        lock.lock()
        sleeper = task
        lock.unlock()
    }

    /// 清除睡眠任务槽（仅当仍是本次任务）。
    private func clearSleeper(_ task: Task<Bool, Never>) {
        lock.lock()
        if sleeper == task { sleeper = nil }
        lock.unlock()
    }
}

// MARK: - 采集器协议（主控裁定②）

/// 快照文本：系统压力与热状态文字（均可空；2C 主控裁定接线用）。
/// Collector 可选提供（见 Collector.snapshotText）；协调器在 mergeAndYield 中
/// 按登记顺序逐字段聚合各源首个非 nil 文本，填入 Snapshot 两字段。
public struct SnapshotText: Sendable {
    /// 系统压力文字（设计 S5）；无可靠状态时为 nil，不按已用百分比推断。
    public let systemPressure: String?
    /// 系统热状态文字（设计 S5）：区分正常、偏高、严重、危急。
    public let thermalState: String?

    public init(systemPressure: String?, thermalState: String?) {
        self.systemPressure = systemPressure
        self.thermalState = thermalState
    }
}

/// 采集器协议：1B 定义契约；硬件采集器在 2A/2B/3A 实现。
public protocol Collector: Sendable {
    /// 执行一次读取，返回本次采到的指标。指标的时间字段由协调器在返回时登记。
    func read() async -> [Metric]
    /// 关闭连接并释放资源；停机路径恰调用一次。
    func close() async
    /// 可选快照文本提供者（2C 主控裁定）：提供本帧的系统压力／热状态文字。
    /// 默认实现返回 nil（见协议扩展），不破坏既有采集器一致性；
    /// 协调器在 mergeAndYield 中聚合各已登记源的文本填入 Snapshot 两字段。
    var snapshotText: SnapshotText? { get }
}

extension Collector {
    /// 默认不提供快照文本：Snapshot 两字段保持 nil（采样语义不变）。
    public var snapshotText: SnapshotText? { nil }
}

// MARK: - 源调度状态（可观察）

/// 协调器对单个源的调度状态记录。
public enum SourceState: String, Sendable {
    /// 等待派发（正常周期或退避倒计时）。
    case idle
    /// 读取在途（真实返回前不释放在途名额）。
    case inFlight
    /// 失败或超时退避中：下次派发不早于退避截止点。
    case backoff
    /// 拒绝访问或不支持：仅在重扫或环境变化后重试，不自动退避重试。
    case rescanOnly
    /// 持续阻塞：报告不可恢复，不再派发，禁止创建替代读取。
    case unrecoverable
}

// MARK: - 订阅续体存储

/// 订阅续体存储（非隔离）：stream() 为非隔离方法，不能同步写 actor 隔离属性；
/// 以加锁类承载唯一续体与订阅计数，保证「只允许一个视图模型订阅」。
final class ContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<Snapshot>.Continuation?
    private var countValue = 0
    /// 安装令牌：每次安装递增；终止回调凭令牌确认自己仍是最新订阅，
    /// 迟到的旧终止不得移除新订阅（身份校验的值化替代，避免循环引用）。
    private var installToken = 0

    /// 尝试安装订阅：无活跃订阅者时创建 .bufferingNewest(1) 流并登记续体，
    /// 返回流本身；已有活跃订阅者时返回 nil（调用方给出立即终止的流）。
    func tryInstall() -> AsyncStream<Snapshot>? {
        lock.lock()
        guard continuation == nil else {
            lock.unlock()
            return nil
        }
        lock.unlock()
        final class Slot: @unchecked Sendable {
            var continuation: AsyncStream<Snapshot>.Continuation?
        }
        let slot = Slot()
        let stream = AsyncStream(bufferingPolicy: .bufferingNewest(1)) { cont in
            slot.continuation = cont
        }
        guard let installed = slot.continuation else { return nil }
        lock.lock()
        // 双检：安装期间若已有其他订阅者登记，则放弃本次（以先登记者为准）。
        guard continuation == nil else {
            lock.unlock()
            return nil
        }
        installToken += 1
        let token = installToken
        continuation = installed
        countValue += 1
        lock.unlock()
        // 终止时移除续体（设计 §3.1）：onTermination 是续体属性，签名为
        // (@Sendable (Continuation.Termination) -> Void)?；闭包弱引用本对象并捕获
        // 令牌值，避免「续体持有闭包、闭包强引用续体」的循环引用。
        installed.onTermination = { [weak self] _ in
            self?.removeIfToken(token)
        }
        return stream
    }

    /// 令牌匹配的订阅才移除（迟到的旧终止不生效）；计数相应减一。
    private func removeIfToken(_ token: Int) {
        lock.lock()
        if installToken == token {
            continuation = nil
            countValue -= 1
        }
        lock.unlock()
    }

    /// 终止并移除当前订阅（停机路径）：先 finish 续体使消费方退出，再清登记。
    func finishAll() {
        lock.lock()
        let current = continuation
        continuation = nil
        countValue = 0
        installToken += 1
        lock.unlock()
        current?.finish()
    }

    /// 当前订阅数（0 或 1）。
    var count: Int { lock.lock(); defer { lock.unlock() }; return countValue }
    /// 当前续体；无订阅时为 nil。
    var current: AsyncStream<Snapshot>.Continuation? { lock.lock(); defer { lock.unlock() }; return continuation }
}

// MARK: - 协调器

/// 监控协调器：唯一调度循环、每源最多一个在途请求（设计 §3.1「调度、采集任务」行）。
public actor Coordinator {
    /// 空闲轮询切片：无任务可派发时按此间隔复查；状态变化经 wake() 即时唤醒。
    static let pollSliceSeconds = 5
    /// 持续阻塞升级倍数：在途读取超过 3 倍读取超时仍未返回即标记不可恢复。
    /// 设计未规定具体倍数，此为 1B 层决策，记录在任务报告。
    static let unrecoverableEscalationFactor = 3

    private struct Entry {
        let id: String
        let group: ScheduleGroup
        let gpuEnhanced: Bool
        let collector: any Collector
        /// 世代／周期信号（基线重建约定接口）：基线重建由采集器负责，协调器只提供信号。
        let onGenerationChanged: (@Sendable (Int, Int) -> Void)?
        var nextDispatch: Int = 0
        var failureCount = 0
        var state: SourceState = .idle
        /// 在途读取任务；真实返回前不得释放名额（设计 §3.1）。
        var readTask: Task<Void, Never>?
        var dispatchedAt = 0
        /// 本次在途是否已标记超时（避免重复标记与诊断刷屏）。
        var timedOut = false
        /// 该源最近一次接受的指标（仅保留最新，不保留整帧快照数组）。
        var latestMetrics: [Metric] = []
    }

    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private var loopTask: Task<Void, Never>?
    /// 调度循环已退出标志（Task 无 isCompleted API；循环末尾置位供 activeLoopCount 观察）。
    private var loopExited = false
    private var generation = 1
    /// 用户暂停与系统睡眠分开记录（设计 §3.1）。
    private var userPaused = false
    private var asleep = false
    private var shutDown = false
    private var windows = Set<ScheduleWindow>()
    private var power: PowerMode = .standard
    private var thermal: ThermalLevel = .normal
    private let clock: MonotonicClock
    private let readTimeoutSeconds: Int
    private var droppedCallbacks = 0
    private let diagnosticLog = DiagnosticLog()
    private let box = ContinuationBox()

    /// - Parameters:
    ///   - clock: 单调时钟；生产用 SystemMonotonicClock，测试注入可控时钟（主控裁定③）。
    ///   - readTimeoutSeconds: 单次读取超时（秒）；超时标失败但不重复启动仍阻塞的调用。
    public init(clock: MonotonicClock = SystemMonotonicClock(), readTimeoutSeconds: Int = 10) {
        self.clock = clock
        self.readTimeoutSeconds = readTimeoutSeconds
    }

    // MARK: 源登记与策略

    /// 登记采集源。重复标识或停机后返回 false；start() 之后可登记（新源立即进入派发）。
    @discardableResult
    public func addSource(id: String, group: ScheduleGroup, gpuEnhanced: Bool = false,
                          collector: any Collector,
                          onGenerationChanged: (@Sendable (Int, Int) -> Void)? = nil) -> Bool {
        guard !shutDown, entries[id] == nil else { return false }
        var entry = Entry(id: id, group: group, gpuEnhanced: gpuEnhanced,
                          collector: collector, onGenerationChanged: onGenerationChanged)
        entry.nextDispatch = clock.now()
        entries[id] = entry
        order.append(id)
        return true
    }

    /// 设置可见入口：多入口同时可见取最快档，不相加（设计 §3）。
    /// 策略变化不触发即时派发，只影响之后的周期计算。
    public func setVisibleWindows(_ newWindows: Set<ScheduleWindow>) {
        windows = newWindows
        rescheduleIdleSources()
    }

    /// 设置功耗模式：节能周期翻倍（设计 §3）。变化不触发即时派发。
    public func setPowerMode(_ mode: PowerMode) {
        power = mode
        rescheduleIdleSources()
    }

    /// 设置系统热状态。系统热状态通知本身不触发提频（设计 §3）：不即时派发，
    /// 仅抬高／放宽之后的周期（severe 至少 5 秒；critical 暂停 GPU 增强采集、其余至少 10 秒）。
    public func setThermalState(_ level: ThermalLevel) {
        thermal = level
        rescheduleIdleSources()
    }

    /// 按当前策略自当前时间重排正常源的截止点（仅 .idle 源；退避与仅重扫状态不受影响）。
    private func rescheduleIdleSources() {
        guard !shutDown, !userPaused, !asleep else { return }
        let now = clock.now()
        for id in order {
            guard var entry = entries[id] else { continue }
            guard entry.state == .idle, entry.readTask == nil else { continue }
            guard let period = effectivePeriod(for: entry) else { continue }
            entry.nextDispatch = now + period
            entries[id] = entry
        }
    }

    private func effectivePeriod(for entry: Entry) -> Int? {
        Schedule.effectivePeriod(group: entry.group, windows: windows,
                                 power: power, thermal: thermal, gpuEnhanced: entry.gpuEnhanced)
    }

    // MARK: 生命周期

    /// 启动调度：仅首次调用生效（连续两次启动只运行一份调度）；停机后不再重启。
    public func start() async {
        guard !shutDown, loopTask == nil else { return }
        let now = clock.now()
        for id in order {
            guard var entry = entries[id] else { continue }
            guard entry.state == .idle else { continue }
            entry.nextDispatch = now
            entries[id] = entry
        }
        loopTask = Task { [weak self] in
            await self?.runLoop()
        }
    }

    /// 用户暂停：停派发并作废代次（旧回调不得更新新快照）；与睡眠分开记录。
    public func pause() async {
        guard !shutDown, !userPaused else { return }
        userPaused = true
        invalidateGeneration()
    }

    /// 恢复：用户暂停优先于唤醒——若仍处于睡眠则不重启派发。
    /// 仅真实的暂停→恢复转移作废代次并通知采集器（基线重建信号）。
    public func resume() async {
        guard !shutDown, userPaused else { return }
        userPaused = false
        invalidateGeneration()
        if !asleep { restartCycleFromNow() }
    }

    /// 系统睡眠／唤醒：与用户暂停分开记录。睡眠作废代次；
    /// 唤醒不覆盖用户暂停（设计 §3：恢复时用户暂停优先于唤醒），也不额外作废代次。
    public func setAsleep(_ sleeping: Bool) async {
        guard !shutDown, asleep != sleeping else { return }
        asleep = sleeping
        if sleeping {
            invalidateGeneration()
        } else if !userPaused {
            restartCycleFromNow()
        }
    }

    /// 重扫（或环境变化）：拒绝访问、不支持与不可恢复的源立即恢复派发；
    /// 其他源的退避不受影响。环境变化事件（设备插拔等，由应用层接线）同样调用本方法。
    public func rescan() async {
        guard !shutDown else { return }
        let now = clock.now()
        for id in order {
            guard var entry = entries[id] else { continue }
            guard entry.state == .rescanOnly || entry.state == .unrecoverable else { continue }
            entry.state = .idle
            entry.failureCount = 0
            entry.nextDispatch = now
            entries[id] = entry
        }
        clock.wake()
    }

    /// 停机：先作废代次，再等在途读取完成（真实返回前不释放在途名额），
    /// 关闭全部采集器连接（恰一次），终止订阅流并退出调度循环。幂等。
    public func shutdown() async {
        guard !shutDown else { return }
        shutDown = true
        invalidateGeneration()
        // 收集在途读取并清空名额槽；等待真实返回后再继续。
        var pending: [Task<Void, Never>] = []
        for id in order {
            guard var entry = entries[id], let task = entry.readTask else { continue }
            entry.readTask = nil
            entries[id] = entry
            pending.append(task)
        }
        for task in pending { _ = await task.value }
        // 关闭连接（设计 §3.1：退出先停止生产再关闭连接）。
        for id in order {
            guard let entry = entries[id] else { continue }
            await entry.collector.close()
        }
        // 终止订阅流：finish 续体使消费方退出并移除续体（设计 §3.1）。
        box.finishAll()
        // 退出调度循环。
        clock.wake()
        if let loop = loopTask {
            loop.cancel()
            _ = await loop.value
            loopTask = nil
        }
    }

    /// 作废代次：代次加一并通知全部已登记源（世代／周期信号；基线重建由采集器负责）。
    /// periodSeconds 为 0 表示当前无派发周期（暂停中或危急暂停的 GPU 增强采集）。
    private func invalidateGeneration() {
        generation += 1
        for id in order {
            guard let entry = entries[id] else { continue }
            let period = effectivePeriod(for: entry) ?? 0
            entry.onGenerationChanged?(generation, period)
        }
        clock.wake()
    }

    /// 自当前时间重置正常源的周期（恢复／唤醒路径）：不延续旧截止点。
    private func restartCycleFromNow() {
        let now = clock.now()
        for id in order {
            guard var entry = entries[id] else { continue }
            guard entry.state == .idle, entry.readTask == nil else { continue }
            entry.nextDispatch = now
            entries[id] = entry
        }
        clock.wake()
    }

    // MARK: 调度循环

    /// 唯一调度循环：计算下个截止点、派发到期源、检查超时；状态变化经 wake() 唤醒。
    private func runLoop() async {
        while !shutDown {
            let now = clock.now()
            checkTimeouts(now: now)
            if !userPaused && !asleep {
                for id in order {
                    guard let entry = entries[id], entry.readTask == nil else { continue }
                    guard entry.state == .idle || entry.state == .backoff else { continue }
                    guard effectivePeriod(for: entry) != nil else { continue }
                    guard entry.nextDispatch <= now else { continue }
                    dispatch(entry, now: now)
                }
            }
            let target = nextWakeTarget(now: clock.now())
            _ = await clock.sleep(until: target)
        }
        loopExited = true
    }

    /// 下次唤醒时刻：有可派发任务时取最近截止点（上限为空闲轮询切片）；否则轮询切片。
    private func nextWakeTarget(now: Int) -> Int {
        var nearest: Int?
        if !userPaused && !asleep {
            for id in order {
                guard let entry = entries[id], entry.readTask == nil else { continue }
                guard entry.state == .idle || entry.state == .backoff else { continue }
                guard effectivePeriod(for: entry) != nil else { continue }
                let deadline = max(entry.nextDispatch, now)
                if nearest == nil || deadline < nearest! { nearest = deadline }
            }
        }
        guard let nearest else { return now + Self.pollSliceSeconds }
        return min(nearest, now + Self.pollSliceSeconds)
    }

    /// 派发一次读取：派发前登记源和代次；每源最多一个在途请求；
    /// 同步阻塞读取经采集器的 async read() 在协调器之外执行，真实返回前不释放在途名额。
    private func dispatch(_ entry: Entry, now: Int) {
        let issued = generation
        let collector = entry.collector
        let sourceId = entry.id
        var updated = entry
        updated.state = .inFlight
        updated.dispatchedAt = now
        updated.timedOut = false
        updated.readTask = Task { [weak self] in
            let metrics = await collector.read()
            await self?.handleReadCompletion(id: sourceId, issued: issued, metrics: metrics)
        }
        entries[sourceId] = updated
    }

    /// 读取返回处理：旧代次、暂停、睡眠或不可恢复后的迟到结果一律丢弃，
    /// 不得更新新快照（设计 §3.1）；丢弃计数供观察。
    private func handleReadCompletion(id: String, issued: Int, metrics: [Metric]) {
        guard var entry = entries[id] else { return }
        entry.readTask = nil
        let accepted = accept(issued: issued, current: generation, paused: userPaused, asleep: asleep)
        if !accepted || entry.state == .unrecoverable {
            if entry.state == .inFlight { entry.state = .idle }
            entries[id] = entry
            droppedCallbacks += 1
            let reason = accepted ? "不可恢复后的迟到结果" : "旧代次回调（issued=\(issued), current=\(generation)）"
            diagnosticLog.record(key: "coordinator:dropped:\(id)",
                               message: "源 \(id) \(reason)被丢弃", at: clock.now())
            clock.wake()
            return
        }
        let now = clock.now()
        // 审查修复 high-02（只读元数据，不改调度行为）：打戳时把当前有效调度周期
        // 赋值为 Metric.expectedSampleIntervalSeconds，供展示层按实际节奏推导断档
        // 分段阈值；周期计算与既有派发／退避同源，仅新增只读字段赋值。
        let intervalMetadata = effectivePeriod(for: entry)
            ?? Schedule.basePeriod(group: entry.group, windows: windows)
        let stamped = metrics.map { stamp($0, at: now, intervalSeconds: intervalMetadata) }
        switch Schedule.classifyRead(stamped) {
        case .success:
            entry.failureCount = 0
            entry.state = .idle
            entry.latestMetrics = stamped
            let period = intervalMetadata ?? 0
            entry.nextDispatch = now + period
        case .failure:
            entry.failureCount += 1
            entry.latestMetrics = stamped
            if let currentPeriod = effectivePeriod(for: entry) {
                entry.state = .backoff
                let delay = Schedule.failureBackoff(failureCount: entry.failureCount, currentPeriod: currentPeriod)
                entry.nextDispatch = now + delay
                diagnosticLog.record(key: "coordinator:failure:\(id)",
                                   message: "源 \(id) 读取失败，按 \(delay) 秒退避", at: now)
            } else {
                // 暂停源不排退避（设计 §3：退避不快于当前周期；暂停源无当前有效周期）：
                // 不更新截止点、不进退避状态；恢复派发时由 rescheduleIdleSources 按当前周期重排。
                entry.state = .idle
                diagnosticLog.record(key: "coordinator:failure-paused:\(id)",
                                   message: "源 \(id) 读取失败但当前暂停（无有效周期），不安排退避", at: now)
            }
        case .rescanOnly:
            entry.state = .rescanOnly
            entry.latestMetrics = stamped
            diagnosticLog.record(key: "coordinator:rescan-only:\(id)",
                               message: "源 \(id) 拒绝访问或不支持，仅在重扫或环境变化后重试", at: now)
        }
        entries[id] = entry
        mergeAndYield()
        clock.wake()
    }

    /// 时间登记：sampledAt 记录本次尝试；.valid 且值非空时记录 lastSuccessAt（过期判定基准）。
    /// intervalSeconds 为只读采样周期元数据（审查修复 high-02）：仅赋值标注字段，
    /// 不参与调度决策；nil 表示无有效周期（不造数）。
    private func stamp(_ metric: Metric, at second: Int,
                       intervalSeconds: Int? = nil) -> Metric {
        var stamped = metric
        stamped.sampledAt = second
        stamped.expectedSampleIntervalSeconds = intervalSeconds
        if stamped.state == .valid && stamped.value != nil {
            stamped.lastSuccessAt = second
        }
        return stamped
    }

    /// 超时与持续阻塞检查：超时标失败并写诊断，但不重复启动仍阻塞的调用；
    /// 在途超过 3 倍读取超时仍未返回则标记不可恢复（禁止创建替代读取）。
    private func checkTimeouts(now: Int) {
        for id in order {
            guard var entry = entries[id] else { continue }
            guard entry.readTask != nil else { continue }
            let elapsed = now - entry.dispatchedAt
            if !entry.timedOut, elapsed >= readTimeoutSeconds {
                entry.timedOut = true
                entry.failureCount += 1
                if let currentPeriod = effectivePeriod(for: entry) {
                    entry.state = .backoff
                    let delay = Schedule.failureBackoff(failureCount: entry.failureCount, currentPeriod: currentPeriod)
                    entry.nextDispatch = now + delay
                    diagnosticLog.record(key: "coordinator:timeout:\(id)",
                                       message: "源 \(id) 读取超时（在途 \(elapsed) 秒 ≥ \(readTimeoutSeconds) 秒），标失败并退避 \(delay) 秒",
                                       at: now)
                } else {
                    // 暂停源不排退避（同失败分支）：超时标失败但不更新截止点。
                    entry.state = .idle
                    diagnosticLog.record(key: "coordinator:timeout-paused:\(id)",
                                       message: "源 \(id) 读取超时但当前暂停（无有效周期），标失败、不安排退避",
                                       at: now)
                }
            } else if entry.timedOut, entry.state != .unrecoverable,
                      elapsed >= readTimeoutSeconds * Self.unrecoverableEscalationFactor {
                entry.state = .unrecoverable
                diagnosticLog.record(key: "coordinator:unrecoverable:\(id)",
                                   message: "源 \(id) 持续阻塞（在途 \(elapsed) 秒 ≥ \(readTimeoutSeconds * Self.unrecoverableEscalationFactor) 秒），标记不可恢复，不再派发",
                                   at: now)
            }
            entries[id] = entry
        }
    }

    /// 合并各源最新指标并推送一帧。每源仅保留最新指标，不保留整帧快照数组（设计 §3.1）。
    /// 快照文本（2C 主控裁定）：按登记顺序聚合各已登记源的可选快照文本，
    /// 逐字段取首个非 nil（systemPressure／thermalState 独立）；无提供者时保持 nil。
    private func mergeAndYield() {
        var merged: [Metric] = []
        var index: [String: Int] = [:]
        for id in order {
            guard let entry = entries[id] else { continue }
            for metric in entry.latestMetrics {
                if let existing = index[metric.id.rawValue] {
                    merged[existing] = metric
                } else {
                    index[metric.id.rawValue] = merged.count
                    merged.append(metric)
                }
            }
        }
        var pressure: String?
        var thermal: String?
        for id in order {
            guard let entry = entries[id] else { continue }
            let text = entry.collector.snapshotText
            if pressure == nil { pressure = text?.systemPressure }
            if thermal == nil { thermal = text?.thermalState }
            if pressure != nil && thermal != nil { break }
        }
        box.current?.yield(Snapshot(metrics: merged, systemPressure: pressure, thermalState: thermal))
    }

    // MARK: 订阅

    /// 快照订阅：只允许一个视图模型订阅；采用 .bufferingNewest(1)（慢消费者仅保留
    /// 最新一帧）；已有活跃订阅者时返回立即终止的流；订阅终止时移除续体。
    public nonisolated func stream() -> AsyncStream<Snapshot> {
        if let installed = box.tryInstall() {
            return installed
        }
        return AsyncStream { continuation in
            continuation.finish()
        }
    }

    /// 当前订阅数（0 或 1）。
    public func activeSubscriberCount() -> Int { box.count }

    // MARK: 可观察计数（设计 §3.1「记录调度数、在途数、被丢弃的迟到回调」）

    /// 在途读取数：真实返回前计入，返回后清零；停机完成后恒为 0。
    public func inFlightCount() -> Int {
        var count = 0
        for id in order {
            if entries[id]?.readTask != nil { count += 1 }
        }
        return count
    }

    /// 被丢弃的迟到／过期回调计数。
    public func droppedCallbackCount() -> Int { droppedCallbacks }

    /// 单个源的调度状态；未登记返回 nil。
    public func sourceState(id: String) -> SourceState? { entries[id]?.state }

    /// 当前调度循环数（0 或 1）：连续两次启动只运行一份调度。
    public func activeLoopCount() -> Int {
        guard loopTask != nil else { return 0 }
        return loopExited ? 0 : 1
    }

    /// 诊断记录（1A DiagnosticLog：最多 200 条，重复错误合并）。
    public func diagnostics() -> [DiagnosticEntry] { diagnosticLog.all() }
}
