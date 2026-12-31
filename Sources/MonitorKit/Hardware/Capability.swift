import Foundation

/// 能力状态分级。负面结果（拒绝访问、不可用、读取失败）同样必须成为记录并给出原因，
/// 不得静默丢弃，也不得把不可读写成零值。
public enum CapabilityStatus: String, Codable, Sendable {
    /// 已验证：来源已核实、范围／单位语义已核实、普通用户可访问，且数值通过 verified 门槛。
    case verified
    /// 仅有候选：存在原始读数或候选字段，但单位、时间窗或全机驻留语义未经核实，不得升级。
    case candidate
    /// 不可用：服务未发现、键索引未能枚举等。
    case unavailable
    /// 拒绝访问：实际的服务连接或权限拒绝（记录实际错误）。
    case denied
    /// 读取失败：连接或调用返回实际错误码。
    case failed
}

/// 信任只能由已核实的来源、已核实的范围／语义与普通用户可访问性三者共同产生。
/// 任一未经核实即不产生信任（对应测试：来源不明、范围不明、权限拒绝均不通过）。
public func trust(sourceVerified: Bool, rangeVerified: Bool, accessible: Bool) -> Bool {
    sourceVerified && rangeVerified && accessible
}

/// 数值有效性门槛：可信、数值有限（非 NaN／无穷）且单位非空。
/// 明确记录零值可有效（例如风扇 0 RPM 是有效读数，不等于无风扇）。
/// 本门槛只适用于数值读数；字符串类事实（机型、构建、工具链路径）以来源直读为准，
/// 其记录以 rawType 标注为字符串事实。
public func verified(value: Double?, unit: String?, trusted: Bool) -> Bool {
    trusted && value?.isFinite == true && unit?.isEmpty == false
}

/// 一行能力证据。字段覆盖：字段名、机型、构建、来源、原始类型、单位、范围、权限、
/// 样本时间、结果及原因。value 与 unit 可空：无读数即 nil，不伪造零值；单位未核实即 nil。
/// stringValue 保存受控文本事实（版本、品牌、机型等）的实际原值（medium-1）：
/// 仅非空直读原值进入本字段；nil 或空回退不得写入，也不得记为 verified。
/// 不保存完整系统信息或标识字段（识别字段由探针侧排除）。
public struct Capability: Codable, Sendable {
    public let field: String
    public let model: String
    public let build: String
    public let source: String
    public let rawType: String
    public let value: Double?
    public let stringValue: String?
    public let unit: String?
    public let range: String?
    public let permission: String
    public let sampledAt: String
    public let status: CapabilityStatus
    public let reason: String

    public init(field: String, model: String, build: String, source: String, rawType: String,
                value: Double?, stringValue: String? = nil, unit: String?, range: String?, permission: String,
                sampledAt: String, status: CapabilityStatus, reason: String) {
        self.field = field
        self.model = model
        self.build = build
        self.source = source
        self.rawType = rawType
        self.value = value
        self.stringValue = stringValue
        self.unit = unit
        self.range = range
        self.permission = permission
        self.sampledAt = sampledAt
        self.status = status
        self.reason = reason
    }
}
