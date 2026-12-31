import Foundation

/// 定长趋势历史：60 个可空槽，槽位为单调秒 % 60，存（单调秒，值）。
/// 每序列最多 60 个一秒桶，按时间淘汰，不以点数冒充秒数（设计 §3.1）。
/// 引用语义：HistoryManager 持有并释放同一实例；移除序列后槽存储随实例释放。
public final class History {
    /// 槽位数：60 个一秒桶（设计 §3.1）。
    public static let slotCount = 60

    /// 可空槽：nil 表示该槽暂无样本；(second, value) 为槽内实际保存的样本。
    private var slots: [(second: Int, value: Double)?]
    /// 最近接受的单调秒，非递减校验基准；nil 表示尚未写入过。
    private var lastSecond: Int?

    public init() {
        slots = Array(repeating: nil, count: Self.slotCount)
    }

    /// 写入一个样本。仅接受非负、非递减的单调秒与有限值（主控裁定②）：
    /// - 负秒拒绝；
    /// - 小于最近接受秒的拒绝（同秒允许覆盖更新值）；
    /// - 非有限值（NaN／±inf）拒绝。
    /// 被拒绝时不写入、不覆盖槽，返回 false 供测试与协调器观察。
    @discardableResult
    public func put(second: Int, value: Double) -> Bool {
        guard second >= 0 else { return false }
        if let last = lastSecond, second < last { return false }
        guard value.isFinite else { return false }
        slots[second % Self.slotCount] = (second, value)
        lastSecond = second
        return true
    }

    /// 取窗口 (now-60, now] 内的样本，按秒升序。
    /// 槽内保存真实单调秒，上一圈同槽旧数据因秒出窗自动排除（回绕）；
    /// 不回填、不连接空档：只返回实际写入过的样本。
    /// 查询应随单调时钟非递减推进：60 槽为固定预算（设计 §3.1 不扩容），
    /// 同槽位被后续秒复用后，不回答已回收槽的过去查询。
    public func points(at now: Int) -> [(second: Int, value: Double)] {
        let lower = now - Self.slotCount
        return slots.compactMap { $0 }
            .filter { $0.second > lower && $0.second <= now }
            .sorted { $0.second < $1.second }
    }

    /// 窗口内的值序列（按秒升序），供只需要数值的场景；带时间请用 points(at:)。
    public func values(at now: Int) -> [Double] {
        points(at: now).map { $0.value }
    }
}

/// 趋势序列优先级（主控裁定③：1A 不硬编码具体指标清单，由调用方传入）。
/// 淘汰顺序：其余最先被淘汰，收藏次之，核心最后；同级按注册先后，先注册者先淘汰。
public enum TrendPriority: Int, Comparable, Sendable {
    case other = 0
    case favorite = 1
    case core = 2

    public static func < (lhs: TrendPriority, rhs: TrendPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// 历史管理器：全局最多 256 条趋势序列（设计 §3.1），超过上限不扩容。
/// 第 257 条注册的行为确定：在优先级不高于新序列的已有序列中，淘汰优先级最低、
/// 注册最早的一条后接纳新序列；无可淘汰序列时拒绝注册并返回 false。
public final class HistoryManager {
    /// 全局趋势序列上限（设计 §3.1）。
    public static let maxSeries = 256

    private var histories: [MetricID: History] = [:]
    private var priorities: [MetricID: TrendPriority] = [:]
    /// 注册顺序；同级淘汰与「注册最早」判定依据。
    private var order: [MetricID] = []

    public init() {}

    /// 当前序列数，恒不超过 maxSeries。
    public var count: Int { histories.count }

    /// 注册一条趋势序列。
    /// - 已注册的标识：仅更新优先级，不占新槽，返回 true。
    /// - 未满：直接接纳，返回 true。
    /// - 已满：淘汰候选见类型注释；无可淘汰序列时拒绝，返回 false，不扩容。
    @discardableResult
    public func register(id: MetricID, priority: TrendPriority) -> Bool {
        if histories[id] != nil {
            priorities[id] = priority
            return true
        }
        if histories.count >= Self.maxSeries {
            // 候选：优先级不高于新序列的已有序列（其余最先被淘汰，核心最后）。
            // 同优先级取注册最早者（order 为注册顺序，严格小于保留先者）。
            var victim: MetricID?
            var victimPriority: TrendPriority = .core
            for candidate in order {
                let p = priorities[candidate] ?? .other
                guard p <= priority else { continue }
                if victim == nil || p < victimPriority {
                    victim = candidate
                    victimPriority = p
                }
            }
            guard let victim else { return false }
            remove(id: victim)
        }
        histories[id] = History()
        priorities[id] = priority
        order.append(id)
        return true
    }

    /// 移除序列并释放对应槽（设计 §3.1：设备移除清理失效历史）。
    /// 历史实例随引用释放，其 60 槽存储不再被本管理器持有。
    public func remove(id: MetricID) {
        guard histories.removeValue(forKey: id) != nil else { return }
        priorities[id] = nil
        order.removeAll { $0 == id }
    }

    /// 取序列历史；未注册返回 nil。返回同一实例，写入即生效。
    public func history(for id: MetricID) -> History? {
        histories[id]
    }

    /// 取序列优先级；未注册返回 nil。
    public func priority(for id: MetricID) -> TrendPriority? {
        priorities[id]
    }
}

/// 一条诊断记录。同一错误（同 key）重复发生时计数合并，不占新条目。
public struct DiagnosticEntry: Sendable {
    /// 错误判据标识（如来源＋键）；同一 key 视为同一错误。
    public let key: String
    /// 最近一次发生的消息文本。
    public private(set) var message: String
    /// 合并计数：同一错误累计发生次数。
    public private(set) var count: Int
    /// 首次发生的单调秒。
    public let firstAt: Int
    /// 最近一次发生的单调秒。
    public private(set) var lastAt: Int

    init(key: String, message: String, count: Int, firstAt: Int, lastAt: Int) {
        self.key = key
        self.message = message
        self.count = count
        self.firstAt = firstAt
        self.lastAt = lastAt
    }

    /// 合并一次同一错误的重复发生：累加计数、刷新消息与时间；条目位置不变。
    mutating func merge(message: String, at second: Int) {
        self.message = message
        self.count += 1
        self.lastAt = second
    }
}

/// 诊断环形缓冲：最多 200 条（设计 §3.1），重复错误计数合并，超限淘汰最旧。
/// 合并只刷新计数、消息与时间，保留条目原位置（环形语义按首次出现位置）。
public final class DiagnosticLog {
    /// 诊断条目上限（设计 §3.1）。
    public static let capacity = 200

    private var entries: [DiagnosticEntry] = []

    public init() {}

    /// 当前条目数，恒不超过 capacity。
    public var count: Int { entries.count }

    /// 全部条目，按记录顺序（最旧在前）。
    public func all() -> [DiagnosticEntry] { entries }

    /// 记录一条诊断。同 key 已存在时合并计数并刷新消息与时间，不新增条目；
    /// 否则追加新条目，超过 200 条时淘汰最旧一条。
    public func record(key: String, message: String, at second: Int) {
        if let index = entries.firstIndex(where: { $0.key == key }) {
            entries[index].merge(message: message, at: second)
            return
        }
        entries.append(DiagnosticEntry(key: key, message: message, count: 1, firstAt: second, lastAt: second))
        if entries.count > Self.capacity {
            entries.removeFirst()
        }
    }
}
