import Foundation

/// 指标稳定标识：由设备、来源及原始键组成，不用行号（设计 §2.3）。
/// 1A 只定义标识类型；具体构造规则留给后续采集器（主控裁定③）。
public struct MetricID: Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

/// 指标状态：恰为设计 §3 的七种（主控裁定①：不自行增加第八种）。
public enum MetricState: String, Sendable, CaseIterable {
    /// 首帧或基线重建中，尚无可比较读数。
    case sampling = "采样中"
    /// 读数通过可信门槛且未过期。
    case valid = "有效"
    /// 超过当前周期三倍未更新（判定见 isExpired(lastSuccessAt:now:periodSeconds:)）。
    case expired = "过期"
    /// 本机或本构建不提供该读数。
    case unsupported = "不支持"
    /// 权限或服务连接被实际拒绝；必须记录原因，不得静默丢弃。
    case accessDenied = "拒绝访问"
    /// 连接或调用返回实际错误。
    case readFailure = "读取失败"
    /// 用户暂停或睡眠期间冻结；不得把旧值当实时值。
    case paused = "暂停"
}

/// 指标范围：系统／分组／单设备（设计 §3）。
public enum MetricScope: String, Sendable, CaseIterable {
    case system = "系统"
    case group = "分组"
    case device = "单设备"
}

/// 读数质量：实测／估算（设计 §3）。未核实的字段不得标为实测。
public enum MetricQuality: String, Sendable, CaseIterable {
    case measured = "实测"
    case estimated = "估算"
}

/// 过期判定辅助：超过当前周期三倍未更新即过期（设计 §3）。
/// - 恰为周期三倍不算过期，超过才算（严格大于）。
/// - lastSuccessAt 为 nil（从未成功）时不判过期；该语义由状态字段表达。
/// - periodSeconds 非正时不判过期，避免周期未定时误判。
public func isExpired(lastSuccessAt: Int?, now: Int, periodSeconds: Int) -> Bool {
    guard periodSeconds > 0, let last = lastSuccessAt else { return false }
    return now - last > 3 * periodSeconds
}

/// 单个指标。字段覆盖设计 §3：稳定标识、可空值、单位、范围、来源、
/// 采样时间、最近成功时间、质量、状态。值可空：无读数即 nil，不伪造零值。
/// 时间字段为单调时钟秒，与 History 同基准。
public struct Metric: Sendable {
    public let id: MetricID
    public var value: Double?
    public var unit: String?
    public var scope: MetricScope
    public var source: String
    /// 来源是否可信：仅由 0A trust(sourceVerified:rangeVerified:accessible:) 产生；来源不明即 false。
    public var trustedSource: Bool
    /// 最近一次采样尝试（可为失败）的单调秒；nil 表示尚未采样。
    public var sampledAt: Int?
    /// 最近一次成功读数的单调秒；过期判定基准。
    public var lastSuccessAt: Int?
    public var quality: MetricQuality
    public var state: MetricState
    /// 只读采样周期元数据（审查修复 high-02）：协调器打戳时赋值的该指标实际调度
    /// 周期（秒），供展示层推导断档分段阈值（正常节奏连续、跨缺测断开）；
    /// 默认 nil（不造数）。纯只读标注：不参与调度、退避与过期判定等行为。
    public var expectedSampleIntervalSeconds: Int?

    public init(id: MetricID, value: Double? = nil, unit: String? = nil,
                scope: MetricScope = .system, source: String, trustedSource: Bool = false,
                sampledAt: Int? = nil, lastSuccessAt: Int? = nil,
                quality: MetricQuality = .measured, state: MetricState = .sampling,
                expectedSampleIntervalSeconds: Int? = nil) {
        self.id = id
        self.value = value
        self.unit = unit
        self.scope = scope
        self.source = source
        self.trustedSource = trustedSource
        self.sampledAt = sampledAt
        self.lastSuccessAt = lastSuccessAt
        self.quality = quality
        self.state = state
        self.expectedSampleIntervalSeconds = expectedSampleIntervalSeconds
    }

    /// 可信门槛：沿用 0A verified 语义——值有限、单位非空且来源可信。
    /// 缺失单位或不可信来源不得标为可信；零值加单位且可信可有效（0 RPM 是有效读数）。
    public func isReliable() -> Bool {
        verified(value: value, unit: unit, trusted: trustedSource)
    }
}

/// 一次采集快照：以稳定标识索引 Metric（保持插入顺序），
/// 另存系统压力与热状态文字（均可空）。不含硬件句柄（设计 §3：界面只读快照）。
public struct Snapshot: Sendable {
    /// 快照内全部指标，保持插入顺序。
    public let metrics: [Metric]
    /// 系统压力文字（设计 S5）；首次无可靠状态时为 nil，不按已用百分比推断。
    public let systemPressure: String?
    /// 系统热状态文字（设计 S5）：区分正常、偏高、严重、危急。
    public let thermalState: String?
    /// 稳定标识到插入位置的映射；重复标识以最后一条为索引依据。
    private let positions: [MetricID: Int]

    public init(metrics: [Metric], systemPressure: String?, thermalState: String?) {
        self.metrics = metrics
        self.systemPressure = systemPressure
        self.thermalState = thermalState
        var positions: [MetricID: Int] = [:]
        for (offset, metric) in metrics.enumerated() {
            positions[metric.id] = offset
        }
        self.positions = positions
    }

    /// 以稳定标识索引；不存在返回 nil。
    public subscript(id: MetricID) -> Metric? {
        positions[id].flatMap { metrics[$0] }
    }

    /// 标识的插入位置；不存在返回 nil。
    public func index(of id: MetricID) -> Int? {
        positions[id]
    }
}
