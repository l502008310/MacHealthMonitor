import Foundation
import SMCReadOnly

// 温度与风扇共用的 SMC 只读会话（任务 mac-health-3A，计划 3A 节；设计 H1–H2）。
// 复用 0A 已验证的只读访问层 SMCReadOnlySession：selector 恒 2、data8 仅 5/8/9，
// 写入命令 6 在本模块没有任何构造或调用路径。本文件只做发现、元数据、读取、关闭四类操作，
// 并把温度与风扇的调用串行化；每次发现以新表替换旧缓存，不保留旧键采样入口。

/// SMC 读数单位。未知单位不进入数值过滤，由 smcKeyRole 返回 nil 拒绝。
public enum SMCUnit: String, Sendable, Equatable {
    case celsius = "°C"
    case rpm = "RPM"
    case count = "台"
}

/// 0A 实证的端序：flt 原生小端；整数与定点（ui*、sp*）大端。
public enum SMCByteOrder: String, Sendable, Equatable {
    case little = "小端"
    case big = "大端"
}

/// 单键在温度/风扇采集中的角色。未知部位不猜核号，只按原始键区分。
public enum SMCKeyRole: Equatable, Sendable {
    case temperature
    case fanActual(Int)
    case fanMinimum(Int)
    case fanMaximum(Int)
    case fanCount

    public var unit: SMCUnit {
        switch self {
        case .temperature: return .celsius
        case .fanActual, .fanMinimum, .fanMaximum: return .rpm
        case .fanCount: return .count
        }
    }

    public var kind: SensorKind {
        switch self {
        case .temperature: return .temperature
        case .fanActual: return .fanActual
        case .fanMinimum: return .fanMinimum
        case .fanMaximum: return .fanMaximum
        case .fanCount: return .fanCount
        }
    }

}

/// 物理点标识。温度键到部件映射未核实，因此每个原始键独立成点，不猜别名；
/// 同一物理点的多来源去重由注册表按显式 physicalPoint 处理。
public func smcPhysicalPoint(for key: String, role: SMCKeyRole) -> String {
    switch role {
    case .temperature: return "temperature.\(key)"
    case .fanActual(let index): return "fan.\(index).actual"
    case .fanMinimum(let index): return "fan.\(index).minimum"
    case .fanMaximum(let index): return "fan.\(index).maximum"
    case .fanCount: return "fan.count"
    }
}

/// 判定键角色与单位。只有已知数值类型、键名提示与单位三者一致才接受：
/// - 温度：T/t 前缀且类型为 flt 或 sp* → °C（候选口径，未独立核实）；
/// - 风扇实际/下限/上限：F<索引>Ac/Mn/Mx（索引 0...31）且已知数值类型 → RPM；
/// - 风扇数量：FNum 且整数类型 → 台。
/// 其余一律返回 nil（未知单位），不进入数值过滤。
public func smcKeyRole(for key: String, dataType: String) -> SMCKeyRole? {
    let normalizedType = dataType.trimmingCharacters(in: .whitespaces)
    guard let type = smcDataType(for: normalizedType) else { return nil }
    if key == "FNum" {
        guard type.name == "ui8" || type.name == "ui16" || type.name == "ui32" else { return nil }
        return .fanCount
    }
    if let fan = fanRole(for: key) { return fan }
    if let first = key.first, first == "T" || first == "t" {
        guard type.isFloat || type.name.hasPrefix("sp") else { return nil }
        return .temperature
    }
    return nil
}

private func fanRole(for key: String) -> SMCKeyRole? {
    let characters = Array(key)
    guard characters.count >= 4, characters.first == "F" else { return nil }
    let suffix = String(characters.suffix(2))
    let digits = characters[1..<(characters.count - 2)]
    guard !digits.isEmpty,
          digits.allSatisfy({ $0.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 } }),
          let index = Int(String(digits)), index >= 0, index <= 31 else { return nil }
    switch suffix {
    case "Ac": return .fanActual(index)
    case "Mn": return .fanMinimum(index)
    case "Mx": return .fanMaximum(index)
    default: return nil
    }
}

/// 类型决定的字节序：flt 原生小端，其余整数/定点大端（0A 双源与本机实证）。
public func smcByteOrder(for type: SMCDataType) -> SMCByteOrder {
    type.isFloat ? .little : .big
}

/// 类型化失败。权限、不支持、键不可用、SMC 错误、调用失败各自独立，不混同；
/// 解码阶段再区分类型、长度、截断、单位、非有限数与数值无效。
public enum SMCFailure: Error, Equatable, Sendable {
    case permissionDenied(String)
    case unsupported(String)
    case keyUnavailable(String)
    case smcError(UInt8)
    case callFailed(String)
    case closed
    case notDiscovered(String)
    case metadataFailed(String)
    case typeMismatch(String)
    case lengthMismatch(expected: Int, actual: Int)
    case truncatedPayload(expected: Int, actual: Int)
    case unknownUnit(String)
    case nonFinite
    case invalidValue(String)

    /// 供 Metric.source 与诊断使用的分类文本，保留类型名与实际细节。
    public var message: String {
        switch self {
        case .permissionDenied(let detail):
            return "权限拒绝（permissionDenied：\(detail)）"
        case .unsupported(let detail):
            return "不支持（unsupported：\(detail)）"
        case .keyUnavailable(let detail):
            return "键不可用（keyUnavailable：\(detail)）"
        case .smcError(let code):
            return "SMC 错误（smcError：0x\(String(code, radix: 16, uppercase: true))）"
        case .callFailed(let detail):
            return "调用失败（callFailed：\(detail)）"
        case .closed:
            return "会话已关闭（closed）"
        case .notDiscovered(let key):
            return "键未在发现表中（notDiscovered：\(key)）"
        case .metadataFailed(let detail):
            return "元数据读取失败（metadataFailed：\(detail)）"
        case .typeMismatch(let detail):
            return "类型未知（typeMismatch：\(detail)）"
        case .lengthMismatch(let expected, let actual):
            return "长度与类型不符（lengthMismatch：期望 \(expected)，实际 \(actual)）"
        case .truncatedPayload(let expected, let actual):
            return "载荷截断（truncatedPayload：期望 \(expected)，实际 \(actual)）"
        case .unknownUnit(let detail):
            return "单位未知（unknownUnit：\(detail)）"
        case .nonFinite:
            return "非有限数（nonFinite）"
        case .invalidValue(let detail):
            return "数值无效（invalidValue：\(detail)）"
        }
    }
}

/// 单键元数据。unit 可空：空表示尚未核实/未知单位，解码阶段拒绝。
public struct SMCKeyMetadata: Equatable, Sendable {
    public let key: String
    public let dataType: String
    public let dataSize: Int
    public let unit: SMCUnit?

    public init(key: String, dataType: String, dataSize: Int, unit: SMCUnit? = nil) {
        self.key = key
        self.dataType = dataType
        self.dataSize = dataSize
        self.unit = unit
    }
}

/// 通过全部校验后的读数。
public struct SMCReading: Equatable, Sendable {
    public let key: String
    public let unit: SMCUnit
    public let value: Double
    public let dataType: String
    public let byteOrder: SMCByteOrder
    public let rawByteCount: Int
    /// 温度超出 0A 候选启发式 -50...150°C 的标记；保留原值，不丢弃，不参与当前最高温。
    public let rangeAnomaly: Bool

    public init(key: String, unit: SMCUnit, value: Double, dataType: String,
                byteOrder: SMCByteOrder, rawByteCount: Int, rangeAnomaly: Bool) {
        self.key = key
        self.unit = unit
        self.value = value
        self.dataType = dataType
        self.byteOrder = byteOrder
        self.rawByteCount = rawByteCount
        self.rangeAnomaly = rangeAnomaly
    }
}

/// 风扇转速数值过滤（计划 3A 示例）：0 为有效，nil/NaN/无穷/负数拒绝返回 nil。
public func validRPM(_ raw: Double?) -> Double? {
    guard let raw, raw.isFinite, raw >= 0 else { return nil }
    return raw
}

/// 校验类型、单位、长度、字节序后解码，再送入数值过滤。
/// 顺序：类型已知 → 键角色/单位已知且一致 → 元数据长度等于类型宽度 →
/// 实际载荷不截断且长度一致 → 按类型端序解码 → 非有限/负 RPM/风扇数范围过滤。
public func decodeSMCValue(key: String, metadata: SMCKeyMetadata,
                           bytes: [UInt8]) -> Result<SMCReading, SMCFailure> {
    guard let type = smcDataType(for: metadata.dataType) else {
        return .failure(.typeMismatch(metadata.dataType))
    }
    guard let role = smcKeyRole(for: key, dataType: metadata.dataType) else {
        return .failure(.unknownUnit(key))
    }
    guard metadata.unit == role.unit else {
        return .failure(.unknownUnit(key))
    }
    guard metadata.dataSize == type.byteSize else {
        return .failure(.lengthMismatch(expected: type.byteSize, actual: metadata.dataSize))
    }
    guard bytes.count >= metadata.dataSize else {
        return .failure(.truncatedPayload(expected: metadata.dataSize, actual: bytes.count))
    }
    guard bytes.count == metadata.dataSize else {
        return .failure(.lengthMismatch(expected: metadata.dataSize, actual: bytes.count))
    }
    let payload = Array(bytes.prefix(metadata.dataSize))
    guard let decoded = smcDecodeValue(type, payload) else {
        // 长度已校验；flt 解码返回 nil 只可能是 NaN/无穷，其余为解码失败。
        return .failure(type.isFloat ? .nonFinite : .invalidValue("类型 \(type.name) 解码失败"))
    }
    let value: Double
    switch role {
    case .fanActual, .fanMinimum, .fanMaximum:
        guard let rpm = validRPM(decoded) else {
            return .failure(.invalidValue("RPM 无效：\(decoded)"))
        }
        value = rpm
    case .temperature:
        guard decoded.isFinite else { return .failure(.nonFinite) }
        value = decoded
    case .fanCount:
        guard decoded.isFinite, decoded >= 0, decoded <= 32, decoded.rounded() == decoded else {
            return .failure(.invalidValue("风扇数无效：\(decoded)"))
        }
        value = decoded
    }
    let rangeAnomaly = role == .temperature
        ? ReadOnlyProbe.isTemperatureRangeAnomaly(value)
        : false
    return .success(SMCReading(
        key: key, unit: role.unit, value: value, dataType: type.name,
        byteOrder: smcByteOrder(for: type), rawByteCount: payload.count,
        rangeAnomaly: rangeAnomaly))
}

/// 会话公开操作仅四类：发现、元数据、读取、关闭。
public enum SMCSessionOperation: String, CaseIterable, Sendable {
    case discover
    case metadata
    case read
    case close
}

/// 发现到的候选键（含已规整元数据与角色）。
public struct SMCDiscoveredKey: Equatable, Sendable {
    public let key: String
    public let metadata: SMCKeyMetadata
    public let role: SMCKeyRole

    public init(key: String, metadata: SMCKeyMetadata, role: SMCKeyRole) {
        self.key = key
        self.metadata = metadata
        self.role = role
    }
}

/// 候选提示命中但元数据/单位/类型不可用的键，仅用于诊断，不生成部件。
public struct SMCRejectedKey: Equatable, Sendable {
    public let key: String
    public let reason: String
    /// 类型化失败（未知单位/元数据失败等），供上层区分权限拒绝、不支持与普通读取失败。
    public let failure: SMCFailure?

    public init(key: String, reason: String, failure: SMCFailure? = nil) {
        self.key = key
        self.reason = reason
        self.failure = failure
    }
}

/// 一次发现的结果（新表）。enumeratedKeyCount 与 #KEY 声明值分别保留，不互相覆盖。
public struct SMCDiscovery: Equatable, Sendable {
    public let keys: [SMCDiscoveredKey]
    public let rejectedKeys: [SMCRejectedKey]
    public let enumeratedKeyCount: Int
    public let keyCount: UInt32?
    public let keyCountFailure: String?
    public let scannedIndices: Int
    public let truncated: Bool

    public init(keys: [SMCDiscoveredKey], rejectedKeys: [SMCRejectedKey],
                enumeratedKeyCount: Int, keyCount: UInt32?, keyCountFailure: String?,
                scannedIndices: Int, truncated: Bool) {
        self.keys = keys
        self.rejectedKeys = rejectedKeys
        self.enumeratedKeyCount = enumeratedKeyCount
        self.keyCount = keyCount
        self.keyCountFailure = keyCountFailure
        self.scannedIndices = scannedIndices
        self.truncated = truncated
    }
}

// MARK: - 底层只读设备抽象（测试可注入替身；生产只用 SMCReadOnlySession）

protocol SMCDevice: AnyObject, Sendable {
    func discover() -> SMCDeviceDiscovery
    func metadata(for key: String) -> SMCDeviceMetadataResult
    func read(key: String, dataSize: Int) -> SMCDeviceReadResult
    func close()
}

struct SMCDeviceDiscovery: Sendable {
    let names: [String]
    let keyCount: UInt32?
    let keyCountFailure: String?
    let scannedIndices: Int
    let truncated: Bool
    let failure: SMCFailure?
}

enum SMCDeviceMetadataResult: Sendable {
    case success(SMCKeyMetadata)
    case failure(SMCFailure)
}

enum SMCDeviceReadResult: Sendable {
    case success([UInt8])
    case failure(SMCFailure)
}

/// 生产设备适配：只调用 0A 已验证的只读会话方法（枚举/元数据/读取/关闭）。
/// SMCReadOnlySession 在打开失败时已释放服务对象，deinit 配对关闭连接并释放服务；
/// 本适配器不构造任何 SMC 输入块、不调用 IOKit 私有方法，因此不存在写入路径。
final class AppleSMCDevice: SMCDevice, @unchecked Sendable {
    private var session: SMCReadOnlySession?

    func discover() -> SMCDeviceDiscovery {
        if let failure = ensureSession() {
            return SMCDeviceDiscovery(names: [], keyCount: nil, keyCountFailure: "会话未建立",
                                      scannedIndices: 0, truncated: false, failure: failure)
        }
        guard let session else {
            return SMCDeviceDiscovery(names: [], keyCount: nil, keyCountFailure: "会话未建立",
                                      scannedIndices: 0, truncated: false,
                                      failure: .closed)
        }
        let count = session.keyCount()
        let scan = session.scanKeyNames()
        var failure: SMCFailure?
        if scan.names.isEmpty, let first = scan.failures.first {
            failure = classifyScanFailure(first)
        }
        return SMCDeviceDiscovery(
            names: scan.names,
            keyCount: count.isSuccess ? count.count : nil,
            keyCountFailure: count.failure,
            scannedIndices: scan.scannedIndices,
            truncated: scan.truncated,
            failure: failure)
    }

    func metadata(for key: String) -> SMCDeviceMetadataResult {
        guard let session else { return .failure(.closed) }
        let (info, outcome, failure) = session.keyInfo(for: key)
        switch outcome {
        case .success:
            guard let info else {
                return .failure(.metadataFailed(failure ?? "元数据为空"))
            }
            return .success(SMCKeyMetadata(key: key, dataType: info.dataType,
                                           dataSize: Int(info.dataSize), unit: nil))
        case .keyUnavailable:
            return .failure(.keyUnavailable(failure ?? "result=0x84"))
        case .smcError(let code):
            return .failure(.smcError(code))
        case .permissionDenied(let code):
            return .failure(.permissionDenied("kr=\(code)"))
        case .unsupported(let code):
            return .failure(.unsupported("kr=\(code)"))
        case .callFailed(let code):
            return .failure(.callFailed("kr=\(code)"))
        }
    }

    func read(key: String, dataSize: Int) -> SMCDeviceReadResult {
        guard let session else { return .failure(.closed) }
        let result = session.readKeyValue(key: key, dataSize: dataSize)
        switch result.outcome {
        case .success:
            return .success(result.bytes)
        case .keyUnavailable:
            return .failure(.keyUnavailable(result.failure ?? "result=0x84"))
        case .smcError(let code):
            return .failure(.smcError(code))
        case .permissionDenied(let code):
            return .failure(.permissionDenied("kr=\(code)"))
        case .unsupported(let code):
            return .failure(.unsupported("kr=\(code)"))
        case .callFailed(let code):
            return .failure(.callFailed("kr=\(code)"))
        }
    }

    func close() {
        // SMCReadOnlySession 的 deinit 配对关闭连接并释放服务引用。
        session = nil
    }

    private func ensureSession() -> SMCFailure? {
        if session != nil { return nil }
        do {
            session = try SMCReadOnlySession()
            return nil
        } catch let error as SMCReadOnlySession.OpenError {
            switch error {
            case .matchingEmpty:
                return .callFailed("IOServiceMatching 返回空")
            case .serviceNotFound:
                return .callFailed("注册表未见 AppleSMC")
            case .permissionDenied(let code):
                return .permissionDenied("kr=\(code)")
            case .unsupported(let code):
                return .unsupported("kr=\(code)")
            case .openFailed(let code):
                return .callFailed("kr=\(code)")
            }
        } catch {
            return .callFailed("\(error)")
        }
    }

    private func classifyScanFailure(_ failure: SMCIndexFailure) -> SMCFailure {
        switch failure.classification {
        case "permissionDenied":
            return .permissionDenied(failure.detail)
        case "unsupported":
            return .unsupported(failure.detail)
        case "keyUnavailable":
            return .keyUnavailable(failure.detail)
        case "smcError":
            let hex = failure.detail.replacingOccurrences(of: "result=0x", with: "")
            if let code = UInt8(hex, radix: 16) { return .smcError(code) }
            return .callFailed(failure.detail)
        default:
            return .callFailed("\(failure.classification)：\(failure.detail)")
        }
    }
}

// MARK: - 共用串行会话

/// 温度与风扇共用同一串行会话。所有设备调用在同一把锁内完成，不并发；
/// 发现只在调用 discover 时发生（由采集器在启动、唤醒、设备变化、主动重扫时触发），
/// 读取只用发现时缓存的元数据。close 幂等，关闭后拒绝一切操作。
public final class SMCSession: @unchecked Sendable {
    private let lock = NSLock()
    private let device: any SMCDevice
    private var metadataCache: [String: SMCKeyMetadata] = [:]
    private var closed = false

    public init() {
        self.device = AppleSMCDevice()
    }

    init(device: any SMCDevice) {
        self.device = device
    }

    /// 发现（枚举一次并读取候选键元数据）。成功时以新表替换旧缓存，失败时旧缓存也清空。
    public func discover() -> Result<SMCDiscovery, SMCFailure> {
        withLock { discoverLocked() }
    }

    /// 读取单键元数据并更新缓存。未知类型/单位返回类型化失败。
    public func metadata(for key: String) -> Result<SMCKeyMetadata, SMCFailure> {
        withLock {
            if closed { return .failure(.closed) }
            switch device.metadata(for: key) {
            case .failure(let failure):
                return .failure(failure)
            case .success(let raw):
                guard let role = smcKeyRole(for: key, dataType: raw.dataType) else {
                    return .failure(.unknownUnit(key))
                }
                let metadata = SMCKeyMetadata(key: key, dataType: raw.dataType,
                                              dataSize: raw.dataSize, unit: role.unit)
                metadataCache[key] = metadata
                return .success(metadata)
            }
        }
    }

    /// 读取单键值。只用发现/元数据阶段缓存的元数据；先校验类型、单位、长度，再读设备，
    /// 读回后校验载荷长度、字节序、有限性与数值范围。
    public func read(_ key: String) -> Result<SMCReading, SMCFailure> {
        withLock {
            if closed { return .failure(.closed) }
            guard let metadata = metadataCache[key] else {
                return .failure(.notDiscovered(key))
            }
            guard let type = smcDataType(for: metadata.dataType) else {
                return .failure(.typeMismatch(metadata.dataType))
            }
            guard let role = smcKeyRole(for: key, dataType: metadata.dataType),
                  metadata.unit == role.unit else {
                return .failure(.unknownUnit(key))
            }
            guard metadata.dataSize == type.byteSize else {
                return .failure(.lengthMismatch(expected: type.byteSize, actual: metadata.dataSize))
            }
            switch device.read(key: key, dataSize: metadata.dataSize) {
            case .failure(let failure):
                return .failure(failure)
            case .success(let bytes):
                return decodeSMCValue(key: key, metadata: metadata, bytes: bytes)
            }
        }
    }

    /// 关闭会话并释放设备资源；重复调用不重复释放。
    public func close() {
        withLock {
            guard !closed else { return }
            closed = true
            metadataCache.removeAll()
            device.close()
        }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func discoverLocked() -> Result<SMCDiscovery, SMCFailure> {
        if closed { return .failure(.closed) }
        metadataCache.removeAll()
        let deviceDiscovery = device.discover()
        if let failure = deviceDiscovery.failure { return .failure(failure) }

        var keys: [SMCDiscoveredKey] = []
        var rejected: [SMCRejectedKey] = []
        var seen = Set<String>()
        for name in deviceDiscovery.names {
            guard seen.insert(name).inserted else { continue }
            guard isCandidateKeyName(name) else { continue }
            switch device.metadata(for: name) {
            case .failure(let failure):
                rejected.append(SMCRejectedKey(key: name, reason: failure.message,
                                               failure: failure))
            case .success(let raw):
                guard let role = smcKeyRole(for: name, dataType: raw.dataType) else {
                    let failure = SMCFailure.unknownUnit(name)
                    rejected.append(SMCRejectedKey(
                        key: name,
                        reason: "单位未知或类型不适用（unknownUnit：\(raw.dataType)）",
                        failure: failure))
                    continue
                }
                let metadata = SMCKeyMetadata(key: name, dataType: raw.dataType,
                                              dataSize: raw.dataSize, unit: role.unit)
                metadataCache[name] = metadata
                keys.append(SMCDiscoveredKey(key: name, metadata: metadata, role: role))
            }
        }
        return .success(SMCDiscovery(
            keys: keys, rejectedKeys: rejected,
            enumeratedKeyCount: deviceDiscovery.names.count,
            keyCount: deviceDiscovery.keyCount,
            keyCountFailure: deviceDiscovery.keyCountFailure,
            scannedIndices: deviceDiscovery.scannedIndices,
            truncated: deviceDiscovery.truncated))
    }
}

/// 候选键名提示：T/t 前缀、FNum、F<索引>Ac/Mn/Mx。只有命中提示才读元数据，
/// 不把 3613 个键全部取元数据（0A 只读边界与调用量约束）。
private func isCandidateKeyName(_ key: String) -> Bool {
    if key == "FNum" { return true }
    if let first = key.first, first == "T" || first == "t" { return true }
    let characters = Array(key)
    guard characters.count >= 4, characters.first == "F" else { return false }
    let suffix = String(characters.suffix(2))
    guard suffix == "Ac" || suffix == "Mn" || suffix == "Mx" else { return false }
    let digits = characters[1..<(characters.count - 2)]
    return !digits.isEmpty
        && digits.allSatisfy { $0.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 } }
}
