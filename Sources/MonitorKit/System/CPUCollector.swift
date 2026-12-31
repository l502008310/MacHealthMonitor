import Foundation
import Darwin

// CPU 采集器（任务 mac-health-2A；计划 2A 节；设计 §2.2 S1）。
//
// S1 口径：
// - Mach host_processor_info 连续两帧；忙碌增量 = user + system + nice，总增量再加 idle。
// - 先分别求和再相除，不对两组百分比简单平均（设计 §4.1：5 核全忙＋10 核全闲且每核总增量
//   相同应得 33.3% 而非 50%）。
// - 相邻帧先检查拓扑（核数）与每种计数单调性；首帧与唤醒帧只建基线（采样中）；
//   计数回退重建基线；零分母重建基线；层级标签不匹配时禁用归组、不影响总量。
// - 资源所有权（设计 §3.1）：Mach 读取后复制必要计数，立即用 defer 配对释放返回缓冲
//   （字节数 = 返回元素数 × integer_t 大小，vm_deallocate）与自持主机端口。
//
// 核心分组硬条件（设计 §2.2）见 Topology.swift：只有可核实拓扑关联才做逐核归组；
// 无法映射仍显示总量、无组别逐核值及组核数，分组利用率写明「映射未验证」。
// UI-16（紧凑面板分组利用率）：新增紧凑面板专用稳定标识 cpu.level.util.<层级> 与
// 独立的 compactAssociation（设备树 cluster-type＋logical-cpu-id 按唯一数量＋完整
// 逻辑 ID 核实，见 Topology.swift）；旧标识 cpu.group.*／cpu.core.*／cpu.total 的
// 值与状态语义零改动（详情显示零改动）。紧凑关联未核实时 cpu.level.util.* 为
// 不可用（值 nil＋来源写明映射未验证），紧凑面板回退总使用率（cpu.total），不猜。

/// 紧凑面板分组利用率稳定标识前缀（UI-16）：cpu.level.util.<层级索引>。
public let compactCPUGroupIDPrefix = "cpu.level.util."

// MARK: - 计数与增量类型

/// 单核累计计数（host_processor_info 的 cpu_states，单位：tick）。
/// 字段顺序对应 CPU_STATE_USER / SYSTEM / IDLE / NICE。
public struct CoreCounters: Sendable, Equatable {
    public var user: UInt64
    public var system: UInt64
    public var idle: UInt64
    public var nice: UInt64

    public init(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }
}

/// 单核（或分组）增量：busy = user+system+nice 增量；total = busy + idle 增量。
public struct CoreDelta: Sendable, Equatable {
    public var busy: UInt64
    public var total: UInt64

    public init(busy: UInt64, total: UInt64) {
        self.busy = busy
        self.total = total
    }
}

/// 分组增量（先分别求和的结果）；与 CoreDelta 同形，语义为某一性能层级的合计。
public struct LevelDelta: Sendable, Equatable {
    public var busy: UInt64
    public var total: UInt64

    public init(busy: UInt64, total: UInt64) {
        self.busy = busy
        self.total = total
    }
}

// MARK: - 纯函数（可独立测试）

/// 百分比纯函数（计划 2A 示例）：busy > total 或 total == 0 返回 nil；否则 100×busy/total。
/// 先有分子分母、再相除——这是「先分别求和再相除」的最内层口径。
public func percent(busy: UInt64, total: UInt64) -> Double? {
    guard total > 0, busy <= total else { return nil }
    return 100 * Double(busy) / Double(total)
}

/// 相邻两帧逐核差分。
///
/// 先检查拓扑（核数一致）与每种计数单调性（user/system/idle/nice 均不回退）；
/// 任一不满足返回 nil（调用方重建基线）。忙碌增量 = user+system+nice，总增量再加 idle。
///
/// - Returns: 每核增量（与输入顺序一致）；核数变化或计数回退返回 nil。
public func diffFrames(previous: [CoreCounters], current: [CoreCounters]) -> [CoreDelta]? {
    guard previous.count == current.count else { return nil }
    var deltas: [CoreDelta] = []
    deltas.reserveCapacity(current.count)
    for (prev, cur) in zip(previous, current) {
        // 每种计数单调性：任一计数器回退即整帧拒绝（重建基线，不产出负增量）。
        guard cur.user >= prev.user, cur.system >= prev.system,
              cur.idle >= prev.idle, cur.nice >= prev.nice else {
            return nil
        }
        let busy = (cur.user - prev.user) + (cur.system - prev.system) + (cur.nice - prev.nice)
        let total = busy + (cur.idle - prev.idle)
        deltas.append(CoreDelta(busy: busy, total: total))
    }
    return deltas
}

/// 按可核实拓扑把逐核增量聚合为分组增量（先分别求和；设计 S1）。
///
/// coreToLevel 为 nil（映射未验证）时不归组，返回 nil——总量与无组别逐核值不受影响。
/// 各核增量按 coreToLevel 累加到对应层级；层级索引越界或核数不匹配返回 nil。
///
/// - Parameters:
///   - deltas: 逐核增量（顺序与帧一致）。
///   - coreToLevel: 逐核→层级映射；nil 表示未验证。
///   - levelCount: 层级总数。
public func aggregateLevels(deltas: [CoreDelta], coreToLevel: [Int]?,
                            levelCount: Int) -> [LevelDelta]? {
    guard let coreToLevel else { return nil }
    guard levelCount > 0, deltas.count == coreToLevel.count else { return nil }
    var levels = Array(repeating: LevelDelta(busy: 0, total: 0), count: levelCount)
    for (index, delta) in deltas.enumerated() {
        let level = coreToLevel[index]
        guard level >= 0, level < levelCount else { return nil }
        levels[level].busy += delta.busy
        levels[level].total += delta.total
    }
    return levels
}

// MARK: - CPU 采集器

/// CPU 指标来源标识（稳定来源文本）。
private let cpuMetricSource = "Mach:host_processor_info(PROCESSOR_CPU_LOAD_INFO)"

/// CPU 采集器：实现 1B Collector 协议，输出逐核、分组与总计 Metric（设计 §2.2 S1）。
///
/// 状态机（processFrame）：首帧／唤醒帧只建基线；拓扑变化、计数回退、零分母重建基线；
/// 其余计算逐核／分组／总计百分比。基线由 NSLock 保护；close 后不再产出。
/// 帧源可注入（fetchFrame）以便测试；生产用 fetchMachFrame（真实 Mach 读取）。
public final class CPUCollector: Collector, @unchecked Sendable {

    /// 帧源：返回本帧逐核计数；读取失败返回 nil。
    public typealias FrameProvider = () -> [CoreCounters]?

    private let levels: [PerfLevel]
    private let association: TopologyAssociation
    /// 紧凑面板分组关联（UI-16）：与旧 association 独立；未核实时分组指标不可用。
    private let compactAssociation: TopologyAssociation
    private let fetchFrame: FrameProvider
    private let lock = NSLock()
    private var baseline: [CoreCounters]?
    private var closed = false

    /// - Parameters:
    ///   - levels: 性能层级（名称与核数，readPerfLevels）。
    ///   - association: 拓扑关联（productionTopologyAssociation；本机为映射未验证）。
    ///   - compactAssociation: 紧凑面板分组关联（UI-16）；缺省未验证（测试注入路径
    ///     不读设备树，保持确定性；生产便利初始化经 compactCpuTopologyAssociation 注入）。
    ///   - fetchFrame: 帧源；生产传 fetchMachFrame，测试注入合成帧或恒 nil。
    public init(levels: [PerfLevel], association: TopologyAssociation,
                compactAssociation: TopologyAssociation = .unverified(
                    reason: "测试注入路径：未提供紧凑拓扑来源"),
                fetchFrame: @escaping FrameProvider) {
        self.levels = levels
        self.association = association
        self.compactAssociation = compactAssociation
        self.fetchFrame = fetchFrame
    }

    /// 生产便利初始化（任务 mac-health-2C，主控裁定）：使用模块内 fetchMachFrame 为帧源，
    /// 性能层级与拓扑关联取自系统（readPerfLevels／productionTopologyAssociation）。
    /// 层级不可读时用空层级列表（不产出分组指标，总量与逐核不受影响）。
    /// 行为与显式传参等价；App 层装配用本初始化，测试保留可注入初始化。
    public convenience init() {
        let levels = readPerfLevels() ?? []
        let coreCount = readLogicalCoreCount() ?? 0
        self.init(levels: levels,
                  association: productionTopologyAssociation(levels: levels,
                                                             logicalCoreCount: coreCount),
                  compactAssociation: compactCpuTopologyAssociation(levels: levels,
                                                                    logicalCoreCount: coreCount),
                  fetchFrame: fetchMachFrame)
    }

    // MARK: Collector 协议（1B）

    /// 执行一次读取：取一帧 Mach 计数后交状态机；读取失败返回失败态指标。
    public func read() async -> [Metric] {
        if closedFlag() { return [] }
        guard let frame = fetchFrame() else { return failureMetrics() }
        return processFrame(frame)
    }

    /// 关闭：清空基线并置关闭标志；停机路径恰调用一次。
    public func close() async {
        markClosed()
    }

    /// 同步辅助：读取关闭标志。避免在 async 上下文直接调用 NSLock
    /// （Swift 6 语言模式下该用法为错误；与 1B SystemMonotonicClock 同一规避模式）。
    private func closedFlag() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    /// 同步辅助：置关闭标志并清空基线（规避同上）。
    private func markClosed() {
        lock.lock()
        closed = true
        baseline = nil
        lock.unlock()
    }

    // MARK: 状态机（可测试：注入帧）

    /// 处理一帧逐核计数并产出指标（纯状态机，测试可直接注入帧）。
    ///
    /// 首帧只建基线；拓扑变化（核数不同）、计数回退、零分母（总增量 0）均重建基线
    /// 并返回采样中；其余计算逐核／分组／总计。唤醒／代次变化经 invalidateBaseline
    /// 触发「下一帧只建基线」，不产生尖峰（设计 §3.1、§4.1）。
    public func processFrame(_ cores: [CoreCounters]) -> [Metric] {
        lock.lock()
        if closed {
            lock.unlock()
            return []
        }
        // 首帧：只建基线。
        guard let previous = baseline else {
            baseline = cores
            lock.unlock()
            return samplingMetrics(coreCount: cores.count)
        }
        // 拓扑变化（核数不同）：重建基线。
        guard previous.count == cores.count else {
            baseline = cores
            lock.unlock()
            return samplingMetrics(coreCount: cores.count)
        }
        // 相邻帧：先检查每种计数单调性；回退重建基线。
        guard let deltas = diffFrames(previous: previous, current: cores) else {
            baseline = cores
            lock.unlock()
            return samplingMetrics(coreCount: cores.count)
        }
        // 零分母：总增量为 0 重建基线（不产出无穷或伪造零）。
        let totalAll = deltas.reduce(UInt64(0)) { $0 + $1.total }
        guard totalAll > 0 else {
            baseline = cores
            lock.unlock()
            return samplingMetrics(coreCount: cores.count)
        }
        baseline = cores
        lock.unlock()
        return buildMetrics(deltas: deltas)
    }

    /// 作废基线（唤醒／暂停恢复／代次变化）：下一帧只建基线，不产生尖峰。
    public func invalidateBaseline() {
        lock.lock()
        baseline = nil
        lock.unlock()
    }

    // MARK: 指标构造

    /// 由增量构造逐核、分组与总计指标。
    private func buildMetrics(deltas: [CoreDelta]) -> [Metric] {
        var metrics: [Metric] = []
        // 总计：先分别求和再相除。
        let totalBusy = deltas.reduce(UInt64(0)) { $0 + $1.busy }
        let totalAll = deltas.reduce(UInt64(0)) { $0 + $1.total }
        metrics.append(percentMetric(id: "cpu.total", scope: .system, busy: totalBusy, total: totalAll))
        // 逐核（始终无组别标签；组别信息由分组指标承载）。
        for (index, delta) in deltas.enumerated() {
            metrics.append(percentMetric(id: "cpu.core.\(index)", scope: .device,
                                          busy: delta.busy, total: delta.total))
        }
        // 分组：仅可核实拓扑才归组；未验证时分组利用率不可用（写明映射未验证）。
        switch association {
        case .mapped(let coreToLevel):
            if let levelDeltas = aggregateLevels(deltas: deltas, coreToLevel: coreToLevel,
                                                 levelCount: levels.count) {
                for (level, levelDelta) in levelDeltas.enumerated() {
                    let name = level < levels.count ? levels[level].name : "层级\(level)"
                    metrics.append(verifiedGroupMetric(level: level, name: name,
                                                        busy: levelDelta.busy, total: levelDelta.total))
                }
            }
        case .unverified:
            for (level, perf) in levels.enumerated() {
                metrics.append(unverifiedGroupMetric(level: level, name: perf.name,
                                                      coreCount: perf.logicalCoreCount))
            }
        }
        // UI-16 紧凑面板分组（新稳定标识）：与旧分组路径独立，语义同上但标识不同；
        // 旧 cpu.group.* 的值与状态不受本分支影响。
        switch compactAssociation {
        case .mapped(let coreToLevel):
            if let levelDeltas = aggregateLevels(deltas: deltas, coreToLevel: coreToLevel,
                                                 levelCount: levels.count) {
                for (level, levelDelta) in levelDeltas.enumerated() {
                    let name = level < levels.count ? levels[level].name : "层级\(level)"
                    metrics.append(verifiedCompactLevelMetric(level: level, name: name,
                                                              busy: levelDelta.busy,
                                                              total: levelDelta.total))
                }
            }
        case .unverified:
            for (level, perf) in levels.enumerated() {
                metrics.append(unverifiedCompactLevelMetric(level: level, name: perf.name,
                                                            coreCount: perf.logicalCoreCount))
            }
        }
        return metrics
    }

    /// 百分比指标：有值则有效，零分母（无值）则采样中。
    private func percentMetric(id: String, scope: MetricScope, busy: UInt64, total: UInt64) -> Metric {
        let value = percent(busy: busy, total: total)
        return Metric(id: MetricID(rawValue: id), value: value, unit: "%", scope: scope,
                      source: cpuMetricSource, trustedSource: true, quality: .measured,
                      state: value != nil ? .valid : .sampling)
    }

    /// 可核实拓扑的分组指标。
    private func verifiedGroupMetric(level: Int, name: String, busy: UInt64, total: UInt64) -> Metric {
        let value = percent(busy: busy, total: total)
        let source = "Mach:host_processor_info + sysctl:hw.perflevel; 性能层级「\(name)」，可核实拓扑关联"
        return Metric(id: MetricID(rawValue: "cpu.group.\(level)"), value: value, unit: "%", scope: .group,
                      source: source, trustedSource: true, quality: .measured,
                      state: value != nil ? .valid : .sampling)
    }

    /// 映射未验证的分组指标：值 nil（不伪造），来源写明组核数与「映射未验证」。
    private func unverifiedGroupMetric(level: Int, name: String, coreCount: Int) -> Metric {
        let source = "Mach:host_processor_info + sysctl:hw.perflevel; 性能层级「\(name)」\(coreCount) 核；"
            + "逻辑核→层级映射未验证，分组利用率不计算（映射未验证）"
        return Metric(id: MetricID(rawValue: "cpu.group.\(level)"), value: nil, unit: "%", scope: .group,
                      source: source, trustedSource: true, quality: .measured, state: .unsupported)
    }

    /// UI-16 可核实紧凑分组指标（新稳定标识 cpu.level.util.<层级>）。
    private func verifiedCompactLevelMetric(level: Int, name: String,
                                            busy: UInt64, total: UInt64) -> Metric {
        let value = percent(busy: busy, total: total)
        let source = "Mach:host_processor_info + IOKit:IODeviceTree:/cpus(cluster-type,logical-cpu-id)"
            + " + sysctl:hw.perflevel; 性能层级「\(name)」，可核实拓扑关联"
            + "（设备树集群按唯一数量＋完整逻辑 ID 唯一匹配）"
        return Metric(id: MetricID(rawValue: compactCPUGroupIDPrefix + "\(level)"),
                      value: value, unit: "%", scope: .group,
                      source: source, trustedSource: true, quality: .measured,
                      state: value != nil ? .valid : .sampling)
    }

    /// UI-16 未核实紧凑分组指标：值 nil（不伪造），来源写明组核数与「映射未验证」；
    /// 紧凑面板据此回退总使用率（cpu.total）。
    private func unverifiedCompactLevelMetric(level: Int, name: String, coreCount: Int) -> Metric {
        let source = "Mach:host_processor_info + sysctl:hw.perflevel; 性能层级「\(name)」\(coreCount) 核；"
            + "逻辑核→层级映射未验证，分组利用率不计算（映射未验证）；紧凑面板回退总使用率"
        return Metric(id: MetricID(rawValue: compactCPUGroupIDPrefix + "\(level)"),
                      value: nil, unit: "%", scope: .group,
                      source: source, trustedSource: true, quality: .measured, state: .unsupported)
    }

    /// 采样中指标（首帧／基线重建）：值 nil、状态采样中。
    private func samplingMetrics(coreCount: Int) -> [Metric] {
        var metrics: [Metric] = []
        metrics.append(samplingMetric(id: "cpu.total", scope: .system))
        for index in 0..<coreCount {
            metrics.append(samplingMetric(id: "cpu.core.\(index)", scope: .device))
        }
        for (level, _) in levels.enumerated() {
            metrics.append(samplingMetric(id: "cpu.group.\(level)", scope: .group))
        }
        for (level, _) in levels.enumerated() {
            metrics.append(samplingMetric(id: compactCPUGroupIDPrefix + "\(level)", scope: .group))
        }
        return metrics
    }

    private func samplingMetric(id: String, scope: MetricScope) -> Metric {
        Metric(id: MetricID(rawValue: id), value: nil, unit: "%", scope: scope,
               source: cpuMetricSource, trustedSource: true, quality: .measured, state: .sampling)
    }

    /// 读取失败指标：总量与分组为读取失败（无在途帧，不产出逐核）。
    private func failureMetrics() -> [Metric] {
        var metrics: [Metric] = []
        metrics.append(Metric(id: MetricID(rawValue: "cpu.total"), value: nil, unit: "%", scope: .system,
                              source: cpuMetricSource, trustedSource: true, quality: .measured,
                              state: .readFailure))
        for (level, perf) in levels.enumerated() {
            metrics.append(Metric(id: MetricID(rawValue: "cpu.group.\(level)"), value: nil, unit: "%",
                                  scope: .group,
                                  source: "Mach:host_processor_info + sysctl:hw.perflevel; 性能层级「\(perf.name)」",
                                  trustedSource: true, quality: .measured, state: .readFailure))
        }
        for (level, perf) in levels.enumerated() {
            metrics.append(Metric(id: MetricID(rawValue: compactCPUGroupIDPrefix + "\(level)"),
                                  value: nil, unit: "%", scope: .group,
                                  source: "Mach:host_processor_info + sysctl:hw.perflevel; 性能层级「\(perf.name)」",
                                  trustedSource: true, quality: .measured, state: .readFailure))
        }
        return metrics
    }
}

// MARK: - 生产帧源（Mach host_processor_info）

/// 用 Mach host_processor_info（PROCESSOR_CPU_LOAD_INFO）取一帧逐核计数。
///
/// 资源所有权（设计 §3.1）：mach_host_self 的自持发送权与返回缓冲均在出口 defer 配对释放；
/// 返回缓冲字节数 = 返回元素数 × integer_t 大小（vm_deallocate）。读取后先把必要计数复制
/// 到 Swift 数组，defer 在复制完成后才释放缓冲。读取失败、未返回数组或计数不一致返回 nil。
func fetchMachFrame() -> [CoreCounters]? {
    let host = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_, host) }
    var cpuCount: natural_t = 0
    var infoArray: processor_info_array_t? = nil
    var infoCount: mach_msg_type_number_t = 0
    let kr = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &infoArray, &infoCount)
    guard kr == KERN_SUCCESS, let infoArray else { return nil }
    // 所有返回路径释放 Mach 返回缓冲（字节数 = 元素数 × integer_t 大小）。
    defer {
        // mach_task_self 是 C 宏，Swift 中直接使用其底层全局变量 mach_task_self_。
        vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: infoArray)),
                      vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
    }
    let stride = 4  // CPU_STATE_USER / SYSTEM / IDLE / NICE
    let coreCount = Int(cpuCount)
    guard coreCount > 0, Int(infoCount) >= coreCount * stride else { return nil }
    // 复制必要计数到 Swift 数组（defer 释放缓冲前完成复制）。
    let ints = UnsafeMutableBufferPointer(start: infoArray, count: Int(infoCount))
    var frame: [CoreCounters] = []
    frame.reserveCapacity(coreCount)
    for core in 0..<coreCount {
        let base = core * stride
        // integer_t 为 Int32 累计 tick；位模式转换保持非负计数值（与 0A 探针口径一致）。
        frame.append(CoreCounters(
            user: UInt64(bitPattern: Int64(ints[base + 0])),
            system: UInt64(bitPattern: Int64(ints[base + 1])),
            idle: UInt64(bitPattern: Int64(ints[base + 2])),
            nice: UInt64(bitPattern: Int64(ints[base + 3]))))
    }
    return frame
}
