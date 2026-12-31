import Foundation
import IOKit
import Darwin

/// SMC 端点只读探测（任务 mac-health-0A；修复审查 mac-health-0a-088ab83 的 high-1 与 medium-2）。
///
/// 边界（验收标准）：
/// - 仅使用公开文档的 IOKit 调用：端点枚举（IOServiceMatching／IOServiceGetMatchingService）
///   与普通用户打开后立即配对关闭（IOServiceOpen／IOServiceClose／IOObjectRelease）。
/// - IOConnectCallStructMethod 调用、候选选择器、参数块布局与原始回包导出已全部删除；
///   不保留任何默认或可选绕开路径。
/// - 打开成功仅证明端点可达，不构成任何读语义证据；温度与风扇无已核实读接口
///   （结论记录见 ReadOnlyProbe 的 temperature.smc／fan.smc）。

/// 单次端点探测的类型化结果（medium-2）：区分操作阶段与实际错误码。
/// 等级判定只经类型 switch；理由字符串仅供展示，不参与判定。
public enum SMCAttemptOutcome: Sendable {
    /// IOServiceMatching 返回空（无法构造匹配字典）；未尝试连接。
    case matchingEmpty
    /// 缺服务：注册表未见该名称（IO_OBJECT_NULL）；未尝试连接。
    case serviceNotFound
    /// 明确权限拒绝：IOServiceOpen 返回 kIOReturnNotPermitted 或 kIOReturnNotPrivileged（IOKit IOReturn.h 常量）；保留实际错误码。
    case permissionDenied(kern_return_t)
    /// 不支持：IOServiceOpen 返回 kIOReturnUnsupported（IOKit IOReturn.h 常量）；保留实际错误码。
    case unsupported(kern_return_t)
    /// 其他失败：IOServiceOpen 返回其余任何非零错误码；保留实际错误码，不归类为权限拒绝。
    case openFailed(kern_return_t)
    /// 成功：IOServiceOpen 返回 KERN_SUCCESS；打开后已立即配对关闭，不保留连接。
    case opened
}

/// 单次端点探测结果（端点名 + 类型化结果）。
public struct SMCAttempt: Sendable {
    public let name: String
    public let outcome: SMCAttemptOutcome
}

/// SMC 端点只读探测。
///
/// 只做端点枚举与打开后立即配对关闭；不发送任何方法调用（含未公开选择器），
/// 不保留连接，不导出原始回包。
public enum SMCReadOnlyProbe {

    /// 将 IOServiceOpen 结果归类为类型化结果（medium-2）。
    /// 明确权限错误映射 permissionDenied：kIOReturnNotPermitted（not permitted）与
    /// kIOReturnNotPrivileged（IOReturn.h:101 privilege violation）均为权限类，
    /// 仅 kIOReturnUnsupported 映射 unsupported；其余非零错误码归入 openFailed 并保留实际码。
    public static func classifyOpenResult(_ kr: kern_return_t) -> SMCAttemptOutcome {
        if kr == KERN_SUCCESS { return .opened }
        if kr == kIOReturnNotPermitted || kr == kIOReturnNotPrivileged { return .permissionDenied(kr) }
        if kr == kIOReturnUnsupported { return .unsupported(kr) }
        return .openFailed(kr)
    }

    /// 按顺序枚举候选端点，每个名字仅尝试一次（不循环重试）。
    /// 可打开的端点打开后立即配对关闭。返回全部尝试结果（负面证据如实保留）。
    public static func probeEndpoints(
        names: [String] = ["AppleSMC", "AppleSMCKeysEndpoint", "SMCEndpoint1"]
    ) -> [SMCAttempt] {
        names.map { probeEndpoint(name: $0) }
    }

    /// 单端点探测：枚举 → 打开 →（成功即）关闭 → 释放；全程配对，不发送方法调用（high-1）。
    private static func probeEndpoint(name: String) -> SMCAttempt {
        guard let matching = IOServiceMatching(name) else {
            return SMCAttempt(name: name, outcome: .matchingEmpty)
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else {
            return SMCAttempt(name: name, outcome: .serviceNotFound)
        }
        var conn: io_connect_t = 0
        // mach_task_self 是 C 宏，Swift 中直接使用其底层全局变量 mach_task_self_。
        let kr = IOServiceOpen(service, mach_task_self_, 0, &conn)
        if kr == KERN_SUCCESS {
            // 打开后立即配对关闭：不保留连接、不发送任何方法调用（high-1）。
            IOServiceClose(conn)
        }
        IOObjectRelease(service)
        return SMCAttempt(name: name, outcome: classifyOpenResult(kr))
    }
}

// MARK: - SMC 只读取证纯函数（任务 mac-health-0a-smc）
//
// 接口约定来源（两个独立开源来源一致，见任务简报 task-0A-smc-brief.md）：
// 1. exelban/stats（Swift）SMC/smc.swift：IOKit selector 恒为 2，子命令在 data8 字段；
//    只读子命令 5（读键数据）／8（按键索引读键名）／9（读键元数据）；6 为写入，本项目禁止。
// 2. jwalin-shah/m5tools（C99）smc/smc.h：KERNEL_INDEX_SMC=2、SMC_CMD_READ_BYTES=5、
//    SMC_CMD_READ_INDEX=8、SMC_CMD_READ_KEYINFO=9；SMC_CMD_WRITE_BYTES=6 禁用。
// 只读硬边界：本文件不存在任何写命令（6）路径；子命令枚举本身不含写入值。

/// SMC 只读子命令白名单（data8 字段取值）。
/// 刻意不包含写入命令 6：枚举层面即无可调用写路径（SMCSubcommand(rawValue: 6) == nil）。
public enum SMCSubcommand: UInt8, Sendable {
    /// 读键数据（先经元数据取得 dataSize）。
    case readKeyData = 5
    /// 按键索引读键名（输入 data32=索引，输出键为 fourCharCode）。
    case readKeyIndex = 8
    /// 读键元数据（输出 keyInfo.dataSize/dataType；result=0x84 表示键不可用）。
    case readKeyInfo = 9
}

/// 单次 SMC 读取的结果分类。各类失败不得混同，尤其不得把失败当零值或「键不存在」。
/// 调用失败按错误码类型化分流（复审 mac-health-0a-smc-fix2 medium-1）：
/// 权限拒绝／不支持／其他失败各自独立分支，码表单一来源见 classifySMCCallFailure。
public enum SMCReadOutcome: Equatable, Sendable {
    /// 成功：IOKit 调用返回 KERN_SUCCESS 且 SMC result=0。
    case success
    /// 键不可用：SMC result=0x84（键不存在或当前不可用）。
    case keyUnavailable
    /// SMC 层其他错误：result 非零且非 0x84；保留实际码。
    case smcError(UInt8)
    /// 明确权限拒绝（IOKit 调用阶段）：kIOReturnNotPermitted 或 kIOReturnNotPrivileged；保留实际错误码。
    case permissionDenied(kern_return_t)
    /// 不支持（IOKit 调用阶段）：kIOReturnUnsupported；保留实际错误码，不得混同权限拒绝。
    case unsupported(kern_return_t)
    /// 其他 IOKit 调用失败：其余任何非零错误码；保留实际错误码，不得归类为权限拒绝。
    case callFailed(kern_return_t)
}

/// 将 IOKit 调用返回码与 SMC result 字节归类（纯函数，可单测）。
/// 判定顺序：调用失败优先于 result 解读——调用失败时 result 字节不可信。
/// 调用失败按错误码分流（复审 fix2 medium-1）：与打开阶段 classifyOpenFailure 共享单一来源
/// classifySMCCallFailure，不再统一 callFailed。
public func classifySMCRead(kr: kern_return_t, smcResult: UInt8) -> SMCReadOutcome {
    if kr != KERN_SUCCESS { return classifySMCCallFailureOutcome(kr) }
    if smcResult == 0 { return .success }
    if smcResult == 0x84 { return .keyUnavailable }
    return .smcError(smcResult)
}

/// IOKit 调用失败码分流类别（纯枚举，可单测；复审 mac-health-0a-smc-fix2 medium-1）。
/// 读取／打开阶段失败分流规则的唯一来源：classifySMCRead 与 classifyOpenFailure 均委托
/// classifySMCCallFailure，权限／不支持码表只写一处，不得两处各写一份。
public enum SMCCallFailureCategory: String, Sendable {
    /// 明确权限拒绝：kIOReturnNotPermitted 或 kIOReturnNotPrivileged。
    case permissionDenied = "permissionDenied"
    /// 不支持：kIOReturnUnsupported。
    case unsupported = "unsupported"
    /// 其他失败：其余任何错误码；不得归类为权限拒绝。
    case otherFailed = "otherFailed"
}

/// 将 IOKit 调用失败码分流为类别（纯函数，可单测；失败分流规则单一来源）。
/// kIOReturnNotPermitted／kIOReturnNotPrivileged → permissionDenied；kIOReturnUnsupported → unsupported；
/// 其余任何错误码 → otherFailed（含 0，由调用方按语义处理）。
/// 实际错误码由调用方保留在 detail，本函数只分流类别、不丢弃码。
public func classifySMCCallFailure(_ kr: kern_return_t) -> SMCCallFailureCategory {
    if kr == kIOReturnNotPermitted || kr == kIOReturnNotPrivileged { return .permissionDenied }
    if kr == kIOReturnUnsupported { return .unsupported }
    return .otherFailed
}

/// IOServiceOpen 失败分流类别（纯枚举，可单测；复审 mac-health-0a-smc medium-2(a)）。
/// rawValue 直接作为取证快照 sessionOpen 失败记录的 classification，不再统一 openFailed。
public enum SMCOpenFailureCategory: String, Sendable {
    /// 明确权限拒绝：kIOReturnNotPermitted 或 kIOReturnNotPrivileged。
    case permissionDenied = "permissionDenied"
    /// 不支持：kIOReturnUnsupported。
    case unsupported = "unsupported"
    /// 其他失败：其余任何非零错误码；不归类为权限拒绝。
    case openFailed = "openFailed"
}

/// 将 IOServiceOpen 失败码分流为类别（纯函数，可单测；复审 mac-health-0a-smc medium-2(a)）。
/// 语义与同模块 SMCReadOnlyProbe.classifyOpenResult 的失败部分一致；委托单一来源
/// classifySMCCallFailure（复审 fix2 medium-1：码表只写一处）：
/// kIOReturnNotPermitted／kIOReturnNotPrivileged → permissionDenied；kIOReturnUnsupported → unsupported；
/// 其余任何非零错误码 → openFailed。实际错误码由调用方保留在 detail，本函数只分流类别、不丢弃码。
public func classifyOpenFailure(_ kr: kern_return_t) -> SMCOpenFailureCategory {
    switch classifySMCCallFailure(kr) {
    case .permissionDenied: return .permissionDenied
    case .unsupported: return .unsupported
    case .otherFailed: return .openFailed
    }
}

/// 将 IOKit 调用失败码分流为读取阶段类型化结果（纯函数，可单测；复审 fix2 medium-1）。
/// kr != KERN_SUCCESS 时与打开阶段共享单一来源 classifySMCCallFailure：
/// permissionDenied／unsupported／callFailed，保留实际错误码；
/// kr == KERN_SUCCESS（防御分支：输出短／解析失败等本地失败）返回 callFailed(0)，与旧行为一致。
/// 供 keyInfo／readKeyValue 的 call() 短路 detail 路径返回类型化 outcome。
public func classifySMCCallFailureOutcome(_ kr: kern_return_t) -> SMCReadOutcome {
    switch classifySMCCallFailure(kr) {
    case .permissionDenied: return .permissionDenied(kr)
    case .unsupported: return .unsupported(kr)
    case .otherFailed: return .callFailed(kr)
    }
}

/// 读取阶段调用失败分类字符串（纯函数，可单测；复审 fix2 medium-1）。
/// kr != KERN_SUCCESS 经单一来源 classifySMCCallFailure 分流，字符串与 SMCReadOutcome
/// 类型化分支及 ReadOnlyProbe.classifyFailure 一一对应：permissionDenied／unsupported／callFailed；
/// kr == KERN_SUCCESS（输出短／解析失败等本地失败）保持 callFailed。
/// 供 readKeyName 等直接 append SMCIndexFailure 的记录路径使用；实际码由调用方保留在 detail。
public func smcCallFailureClassification(_ kr: kern_return_t) -> String {
    switch classifySMCCallFailure(kr) {
    case .permissionDenied: return SMCCallFailureCategory.permissionDenied.rawValue
    case .unsupported: return SMCCallFailureCategory.unsupported.rawValue
    case .otherFailed: return "callFailed"
    }
}

/// SMC 数据类型解码信息（来源一致的类型码与换算表）。
public struct SMCDataType: Equatable, Sendable {
    /// 类型四字符码（如 "ui16"、"flt"、"sp78"）。
    public let name: String
    /// 常规字节宽度（元数据校验参考）。
    public let byteSize: Int
    /// 是否 IEEE754 单精度浮点（"flt"）。
    public let isFloat: Bool
    /// 定点换算除数：解码值 = 原始整数 / divisor；整数与浮点为 1。
    public let divisor: Double
}

/// 已知数据类型表（两来源一致）。
/// 未知码与位段式 fpe2 返回 nil：不猜测语义、不解码，由调用方如实记录。
/// 类型码在 SMC 中为 4 字节 fourCharCode，可能含尾随空格（如 "flt "、"ui8 "，见 smc.h DATATYPE_*），
/// 查找前先规整首尾空白。
public func smcDataType(for code: String) -> SMCDataType? {
    let code = code.trimmingCharacters(in: .whitespaces)
    // (名称, 字节宽度, 是否浮点, 除数)
    let table: [(String, Int, Bool, Double)] = [
        ("ui8", 1, false, 1), ("ui16", 2, false, 1), ("ui32", 4, false, 1),
        ("flt", 4, true, 1),
        ("sp1e", 2, false, 16384), ("sp3c", 2, false, 4096), ("sp4b", 2, false, 2048),
        ("sp5a", 2, false, 1024), ("spa5", 2, false, 32), ("sp69", 2, false, 512),
        ("sp78", 2, false, 256), ("sp87", 2, false, 128), ("sp96", 2, false, 64),
        ("spb4", 2, false, 16), ("spf0", 2, false, 1),
    ]
    guard let entry = table.first(where: { $0.0 == code }) else { return nil }
    return SMCDataType(name: entry.0, byteSize: entry.1, isFloat: entry.2, divisor: entry.3)
}

/// 按类型解码 SMC 原始字节（纯函数，可单测）。
/// 端序规范（主控裁定 2026-12-28，依据 stats blob dc9b81b8 解码器原文与本机实证）：
/// - 浮点（flt）：必须恰好 4 字节，原生小端 IEEE754 加载（stats：Float(val.bytes)）；
///   字节数不符返回 nil，不补零冒充。本机实证：TAOL=26.70°C、F0Ac=4952.0。
/// - 整数与定点（ui*/sp*）：大端合成无符号整数（stats：bytes.0<<8|bytes.1 等），再除以除数；
///   空字节返回 nil。本机实证：#KEY 数据区 00 00 0e 1d 大端=3613，与枚举数精确一致。
/// 调用方须先按元数据 dataSize 校验字节长度。
public func smcDecodeValue(_ type: SMCDataType, _ bytes: [UInt8]) -> Double? {
    if type.isFloat {
        guard bytes.count == 4 else { return nil }
        let bits = UInt32(bytes[0]) | (UInt32(bytes[1]) << 8) | (UInt32(bytes[2]) << 16) | (UInt32(bytes[3]) << 24)
        let value = Double(Float(bitPattern: bits))
        return value.isFinite ? value : nil
    }
    // 类型宽度校验（审查 medium-1）：整数/定点分支字节数必须恰好等于类型标称宽度 byteSize，
    // 不符返回 nil，不补零不冒充；旧实现仅检查 1...8，会让元数据 dataSize 与类型不相容的
    // 响应（如 sp78/ui16 给 1 字节、ui8 给 2 字节）被当成数值进入温度/风扇候选。
    guard bytes.count == type.byteSize else { return nil }
    var raw: UInt64 = 0
    for byte in bytes {
        raw = (raw << 8) | UInt64(byte)
    }
    let value = Double(raw) / type.divisor
    return value.isFinite ? value : nil
}

/// 键名转 fourCharCode（大端 4 个 ASCII 字节：首字符为最高字节）。
/// 长度不为 4 或含非 ASCII 可打印字符返回 nil，不截断不补位。
public func smcKeyCode(from key: String) -> UInt32? {
    let scalars = Array(key.unicodeScalars)
    guard scalars.count == 4 else { return nil }
    var code: UInt32 = 0
    for scalar in scalars {
        guard scalar.value >= 0x20, scalar.value < 0x7F else { return nil }
        code = (code << 8) | UInt32(scalar.value)
    }
    return code
}

/// fourCharCode 转键名（大端 4 个 ASCII 字节）。含非可打印 ASCII 字节返回 nil。
public func smcKeyString(from code: UInt32) -> String {
    let bytes: [UInt8] = [
        UInt8((code >> 24) & 0xFF), UInt8((code >> 16) & 0xFF),
        UInt8((code >> 8) & 0xFF), UInt8(code & 0xFF),
    ]
    guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return "" }
    return String(decoding: bytes, as: UTF8.self)
}

// MARK: - SMC 参数块布局（任务 mac-health-0a-smc）
//
// 偏移证据：tmp/layout-probe/布局核实证据.md——clang 对 jwalin-shah/m5tools smc/smc.h
// （blob b0a11e1c）真实编译的 offsetof 输出与 exelban/stats Swift 哨兵转储逐一相同：
// sizeof=80、align=4、多字节字段本机小端。
// 陷阱（证据已记录）：C 结构直译 Swift 不加显式 padding 会得到 size=76 的错误布局；
// 本实现采用手工字节偏移，不依赖 Swift 结构体布局，并以断言测试回归全部关键偏移。
public enum SMCParamLayout {
    /// 块总尺寸（clang sizeof(SMCKeyData_t)=80）。
    public static let blockSize = 80
    /// key（UInt32，fourCharCode 本机小端）。
    public static let keyOffset = 0
    /// vers：major@4 minor@5 build@6 reserved@7 release(u16)@8。
    public static let versOffset = 4
    public static let releaseOffset = 8
    /// pLimitData@12：version(u16)@12 length(u16)@14 cpuPLimit@16 gpuPLimit@20 memPLimit@24。
    public static let pLimitOffset = 12
    /// keyInfo：dataSize(u32)@28 dataType(u32)@32 dataAttributes(u8)@36（C 中补齐至 40）。
    public static let keyInfoDataSizeOffset = 28
    public static let keyInfoDataTypeOffset = 32
    public static let dataAttributesOffset = 36
    /// result(u8)@40 status(u8)@41 data8(u8)@42 data32(u32)@44。
    public static let resultOffset = 40
    public static let statusOffset = 41
    public static let data8Offset = 42
    public static let data32Offset = 44
    /// bytes 数据区@48 起 32 字节（48..80）。
    public static let bytesOffset = 48
    public static let bytesLength = 32
}

/// 构造只读调用输入块（纯函数，可单测）。
/// 仅置本子命令所需字段，其余字节一律为零；子命令经 SMCSubcommand 枚举约束，
/// 写入命令 6 无构造路径。多字节字段按本机小端写入。
public func smcBuildInput(keyCode: UInt32, subcommand: SMCSubcommand,
                          data32: UInt32? = nil, keyInfoDataSize: UInt32 = 0) -> [UInt8] {
    var block = [UInt8](repeating: 0, count: SMCParamLayout.blockSize)
    func writeU32(_ offset: Int, _ value: UInt32) {
        block[offset] = UInt8(value & 0xFF)
        block[offset + 1] = UInt8((value >> 8) & 0xFF)
        block[offset + 2] = UInt8((value >> 16) & 0xFF)
        block[offset + 3] = UInt8((value >> 24) & 0xFF)
    }
    writeU32(SMCParamLayout.keyOffset, keyCode)
    block[SMCParamLayout.data8Offset] = subcommand.rawValue
    if let data32 { writeU32(SMCParamLayout.data32Offset, data32) }
    if keyInfoDataSize > 0 { writeU32(SMCParamLayout.keyInfoDataSizeOffset, keyInfoDataSize) }
    return block
}

/// 输出块解析结果（纯函数产物）。
public struct SMCOutput: Sendable {
    /// key 字段原值（@0；readIndex 成功时为键名 fourCharCode，与输入 _strtoul 数值对称）。
    public let key: UInt32
    public let result: UInt8
    public let status: UInt8
    public let data8: UInt8
    public let data32: UInt32
    public let keyInfoDataSize: UInt32
    public let keyInfoDataType: UInt32
    /// bytes 数据区（32 字节原样；有效长度以 keyInfoDataSize 为准，调用方校验）。
    public let bytes: [UInt8]
}

/// 解析输出块（纯函数，可单测）。块长不足 80 返回 nil，不越界读取。
public func smcParseOutput(_ block: [UInt8]) -> SMCOutput? {
    guard block.count >= SMCParamLayout.blockSize else { return nil }
    func readU32(_ offset: Int) -> UInt32 {
        UInt32(block[offset]) | (UInt32(block[offset + 1]) << 8)
            | (UInt32(block[offset + 2]) << 16) | (UInt32(block[offset + 3]) << 24)
    }
    return SMCOutput(
        key: readU32(SMCParamLayout.keyOffset),
        result: block[SMCParamLayout.resultOffset],
        status: block[SMCParamLayout.statusOffset],
        data8: block[SMCParamLayout.data8Offset],
        data32: readU32(SMCParamLayout.data32Offset),
        keyInfoDataSize: readU32(SMCParamLayout.keyInfoDataSizeOffset),
        keyInfoDataType: readU32(SMCParamLayout.keyInfoDataTypeOffset),
        bytes: Array(block[SMCParamLayout.bytesOffset..<(SMCParamLayout.bytesOffset + SMCParamLayout.bytesLength)])
    )
}

// MARK: - SMC 只读会话（枚举与取值；selector 恒 2，子命令仅 5/8/9）

/// 枚举到的单个键元数据。
public struct SMCKeyInfo: Sendable {
    /// 键名（fourCharCode 还原的四字符 ASCII）。
    public let name: String
    /// 类型 fourCharCode 原值（如 "flt " 含尾随空格的 4 字节码）。
    public let dataTypeCode: UInt32
    /// 类型码规整文本（去首尾空白）。
    public let dataType: String
    /// 数据字节数（元数据）。
    public let dataSize: UInt32
}

/// 枚举失败记录：分类与细节分开，不与「键不存在」或零值混同。
public struct SMCIndexFailure: Sendable {
    public let index: Int
    public let classification: String
    public let detail: String
}

/// 键名扫描结果（全量枚举仅 readIndex；元数据与取值由调用方对候选键另行执行——主控裁定 2026-12-28）。
public struct SMCKeyScanResult: Sendable {
    public let limit: Int
    /// 实际扫描的索引数（有界单遍、无重试）。
    public let scannedIndices: Int
    /// 枚举到的键名（fourCharCode 还原；保持枚举顺序）。
    public let names: [String]
    public let failures: [SMCIndexFailure]
    /// 达到上限时仍有键（枚举未完整；截断事实如实记录）。
    public let truncated: Bool
}

/// #KEY 读取结果：按 stats 规范大端解码（UInt32 = bytes.0<<24|...），并保留原始 4 字节供复核。
/// 本机实证（2026-12-28，tmp/logs/diag-smc*）：数据区 00 00 0e 1d 大端=3613，
/// 与 readIndex 全量枚举数精确一致；小端解释 487,456,768 不合理，不采用。
public struct SMCKeyCountResult: Sendable {
    public let rawBytes: [UInt8]
    /// 大端解码值（stats 规范）。
    public let count: UInt32
    public let failure: String?
    public var isSuccess: Bool { failure == nil }
}

/// #KEY 元数据校验结果（纯函数产物；复审 mac-health-0a-smc medium-3）。
/// #KEY 必须先取元数据（keyInfo），校验 dataType 规整后为 ui32 且 dataSize==4，
/// 才可按元数据 dataSize 取值；不符时如实记录失败、不盲读取值。
public struct SMCKeyCountMetadata: Sendable {
    /// 元数据校验是否通过（dataType 规整后为 ui32 且 dataSize==4）。
    public let isValid: Bool
    /// 期望数据长度（校验通过为 4；其余为 nil，表示不得盲读取值）。
    public let expectedDataLength: Int?
    /// 分类：ok／typeMismatch（类型非 ui32）／lengthMismatch（长度非 4）。
    public let classification: String
    /// 细节（保留实际类型码与长度）。
    public let detail: String?
}

/// 校验 #KEY 元数据（纯函数，可单测；复审 mac-health-0a-smc medium-3）。
/// dataType 规整（去首尾空白）后必须为 ui32，dataSize 必须 ==4；
/// 任一不符返回对应失败分类与细节，不盲读取值、不猜测。
public func validateKeyCountMetadata(dataType: String, dataSize: UInt32) -> SMCKeyCountMetadata {
    let normalized = dataType.trimmingCharacters(in: .whitespaces)
    guard normalized == "ui32" else {
        return SMCKeyCountMetadata(isValid: false, expectedDataLength: nil,
                                   classification: "typeMismatch",
                                   detail: "#KEY 元数据类型「\(dataType)」规整后非 ui32，不盲读取值")
    }
    guard dataSize == 4 else {
        return SMCKeyCountMetadata(isValid: false, expectedDataLength: nil,
                                   classification: "lengthMismatch",
                                   detail: "#KEY 元数据 dataSize=\(dataSize) 非 4，不盲读取值")
    }
    return SMCKeyCountMetadata(isValid: true, expectedDataLength: 4, classification: "ok", detail: nil)
}

/// 单键取值结果。
public struct SMCKeyValueResult: Sendable {
    public let key: String
    public let outcome: SMCReadOutcome
    /// 成功时的原始字节（长度 = 元数据 dataSize）。
    public let bytes: [UInt8]
    /// 失败细节（分类字符串 + 实际码/长度），成功为 nil。
    public let failure: String?
}

/// SMC 只读会话：打开 AppleSMC 后在会话内执行只读调用；deinit 配对关闭。
///
/// 只读硬边界：
/// - IOKit selector 恒为 2（KERNEL_INDEX_SMC，两来源一致，clang 输出确认）。
/// - 子命令仅经 SMCSubcommand 白名单（5/8/9）；写入命令 6 不存在于任何路径。
/// - 枚举有界：键名全量扫描受硬顶约束（默认 4096，参数只能下调），连续 64 次未命中即止，
///   单遍无重试；元数据与取值仅对候选键执行，且每键先元数据后取值。
///   （主控裁定 2026-12-28：简报默认 512 为派单时保守自设，本机键总数 3613 且
///   温度/风扇键均在 512 之后，批准硬顶 4096、以 #KEY 声明数交叉核对。）
/// - 任何失败单 attempt 记录，不循环重试。
public final class SMCReadOnlySession {

    /// 会话打开失败分类（复审 mac-health-0a-smc medium-2(a)：IOServiceOpen 失败按
    /// classifyOpenFailure 类型化分流为 permissionDenied／unsupported／openFailed，均保留实际码；
    /// matchingEmpty／serviceNotFound 保持独立分类）。
    public enum OpenError: Error {
        case matchingEmpty
        case serviceNotFound
        /// 明确权限拒绝：kIOReturnNotPermitted 或 kIOReturnNotPrivileged；保留实际码。
        case permissionDenied(kern_return_t)
        /// 不支持：kIOReturnUnsupported；保留实际码。
        case unsupported(kern_return_t)
        /// 其他失败：其余任何非零错误码；保留实际码，不归类为权限拒绝。
        case openFailed(kern_return_t)
    }

    /// IOKit selector：KERNEL_INDEX_SMC=2（两来源一致）。
    public static let kernelIndexSMC: UInt32 = 2
    /// 键名扫描硬顶（主控裁定 2026-12-28：突破简报 512 字面值，硬顶 4096；参数只能下调）。
    public static let defaultEnumerationLimit = 4096
    /// 连续未命中即止的阈值（本机实证：键区连续，越界后连续失败；有界单遍的一部分）。
    public static let stopAfterConsecutiveFailures = 64

    private let service: io_object_t
    private let connection: io_connect_t

    public init() throws {
        guard let matching = IOServiceMatching("AppleSMC") else { throw OpenError.matchingEmpty }
        let found = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard found != IO_OBJECT_NULL else { throw OpenError.serviceNotFound }
        var conn: io_connect_t = 0
        // mach_task_self 是 C 宏，Swift 中直接使用其底层全局变量 mach_task_self_。
        let kr = IOServiceOpen(found, mach_task_self_, 0, &conn)
        guard kr == KERN_SUCCESS else {
            IOObjectRelease(found)
            // 类型化分流（复审 medium-2(a)）：复用同模块 classifyOpenResult 的语义
            // （抽纯函数 classifyOpenFailure 供单测），保留实际错误码，不再统一 openFailed。
            switch classifyOpenFailure(kr) {
            case .permissionDenied: throw OpenError.permissionDenied(kr)
            case .unsupported: throw OpenError.unsupported(kr)
            case .openFailed: throw OpenError.openFailed(kr)
            }
        }
        self.service = found
        self.connection = conn
    }

    deinit {
        // 会话结束配对关闭：连接与服务引用一一对应释放。
        IOServiceClose(connection)
        IOObjectRelease(service)
    }

    /// 单次结构调用（selector 恒 2）。失败不重试，如实返回错误码与输出。
    private func call(keyCode: UInt32, subcommand: SMCSubcommand,
                      data32: UInt32? = nil, keyInfoDataSize: UInt32 = 0) -> (kr: kern_return_t, output: SMCOutput?, detail: String?) {
        let input = smcBuildInput(keyCode: keyCode, subcommand: subcommand,
                                  data32: data32, keyInfoDataSize: keyInfoDataSize)
        var output = [UInt8](repeating: 0, count: SMCParamLayout.blockSize)
        // Swift 覆盖层把计数参数导入为 Int（mach_msg_type_number_t 的底层宽度一致）。
        // outputStructCnt 是 in/out 参数：入口必须预置输出缓冲容量，否则驱动按 0 容量回
        // kIOReturnBadArgument（本机实测 -536870206，证据 tmp/logs/smc-probe-forensics-*）。
        var outputCount: Int = SMCParamLayout.blockSize
        let kr = input.withUnsafeBytes { inputPtr -> kern_return_t in
            output.withUnsafeMutableBytes { outputPtr in
                IOConnectCallStructMethod(
                    connection,
                    SMCReadOnlySession.kernelIndexSMC,
                    inputPtr.baseAddress,
                    SMCParamLayout.blockSize,
                    outputPtr.baseAddress,
                    &outputCount
                )
            }
        }
        guard kr == KERN_SUCCESS else { return (kr, nil, "IOConnectCallStructMethod 返回 \(kr)") }
        guard Int(outputCount) >= SMCParamLayout.blockSize else {
            return (kr, nil, "输出长度不足：\(outputCount) < \(SMCParamLayout.blockSize)")
        }
        guard let parsed = smcParseOutput(output) else {
            return (kr, nil, "输出块解析失败")
        }
        return (kr, parsed, nil)
    }

    /// 读 #KEY（键数量，ui32 语义）：元数据先行（复审 mac-health-0a-smc medium-3）——
    /// 先 keyInfo("#KEY") 取元数据，校验 dataType 规整后为 ui32 且 dataSize==4（不符如实记录失败、
    /// 不盲读取值），再用元数据 dataSize 经 readKeyValue 取值；按 stats 规范大端解码，保留原始 4 字节供复核。
    /// 失败返回具体分类与细节，不重试。
    public func keyCount() -> SMCKeyCountResult {
        // 第 1 步：元数据先行。旧实现直接 readKeyData(size:4)，绕过元数据契约。
        let (metaInfo, _, metaFailure) = keyInfo(for: "#KEY")
        guard let info = metaInfo else {
            // 元数据读失败：如实返回分类与细节，不重试、不盲读取值。
            return SMCKeyCountResult(rawBytes: [], count: 0,
                                     failure: "#KEY 元数据读取失败：\(metaFailure ?? "未知失败")")
        }
        // 第 2 步：校验元数据（dataType 规整后为 ui32 且 dataSize==4）；不符如实记录，不盲读取值。
        let validation = validateKeyCountMetadata(dataType: info.dataType, dataSize: info.dataSize)
        guard validation.isValid, let expectedLength = validation.expectedDataLength else {
            return SMCKeyCountResult(rawBytes: [], count: 0, failure: validation.detail ?? "#KEY 元数据校验失败")
        }
        // 第 3 步：用元数据 dataSize 经 readKeyValue 取值（每键先元数据后取值）。
        let result = readKeyValue(key: "#KEY", dataSize: expectedLength)
        guard result.outcome == .success else {
            return SMCKeyCountResult(rawBytes: [], count: 0,
                                     failure: "#KEY 取值失败：\(result.failure ?? "未知失败")")
        }
        // 本机实证（保留）：驱动在 READ_BYTES 成功时不回写 keyInfo.dataSize（恒 0），
        // 以元数据 dataSize 为准；数据区固定 32 字节，取前 4 字节按大端解码（stats 规范）。
        guard result.bytes.count >= 4 else {
            return SMCKeyCountResult(rawBytes: [], count: 0, failure: "返回数据区不足 4 字节")
        }
        let raw = Array(result.bytes.prefix(4))
        let count = (UInt32(raw[0]) << 24) | (UInt32(raw[1]) << 16) | (UInt32(raw[2]) << 8) | UInt32(raw[3])
        return SMCKeyCountResult(rawBytes: raw, count: count, failure: nil)
    }

    /// 键名全量扫描（有界单遍、无重试）：按索引 0 起 readIndex（data8=8），
    /// 连续 stopAfterConsecutiveFailures 个索引未命中即止（本机实证键区连续，尾部 64 失败即越界）；
    /// 硬顶 defaultEnumerationLimit（参数只能下调；截断时 truncated=true 如实记录）。
    /// 仅枚举键名；元数据与取值由调用方对候选键执行（主控裁定 2026-12-28，控制调用量）。
    public func scanKeyNames(limit: Int = SMCReadOnlySession.defaultEnumerationLimit) -> SMCKeyScanResult {
        let effectiveLimit = max(1, min(limit, SMCReadOnlySession.defaultEnumerationLimit))
        var names: [String] = []
        var failures: [SMCIndexFailure] = []
        var consecutiveFailures = 0
        var scanned = 0
        var index = 0
        while index < effectiveLimit && consecutiveFailures < SMCReadOnlySession.stopAfterConsecutiveFailures {
            if let name = readKeyName(index: index, failures: &failures) {
                names.append(name)
                consecutiveFailures = 0
            } else {
                consecutiveFailures += 1
            }
            scanned += 1
            index += 1
        }
        var truncated = false
        if scanned >= effectiveLimit && consecutiveFailures < SMCReadOnlySession.stopAfterConsecutiveFailures {
            // 扫到上限仍有键：截断事实如实记录，不静默。
            truncated = true
            failures.append(SMCIndexFailure(index: -1, classification: "truncated",
                                            detail: "达到硬顶 \(effectiveLimit) 索引仍有键，枚举不完整"))
        }
        return SMCKeyScanResult(limit: effectiveLimit, scannedIndices: scanned,
                                names: names, failures: failures, truncated: truncated)
    }

    /// 单索引读键名（readIndex）；失败写入 failures 并返回 nil，不重试。
    private func readKeyName(index: Int, failures: inout [SMCIndexFailure]) -> String? {
        let (nameKr, nameOutput, nameDetail) = call(keyCode: 0, subcommand: .readKeyIndex, data32: UInt32(index))
        if let nameDetail {
            // 短路 detail 路径（复审 fix2 medium-1）：classification 按错误码分流
            // （permissionDenied／unsupported／callFailed），detail 保留实际码。
            failures.append(SMCIndexFailure(index: index, classification: smcCallFailureClassification(nameKr), detail: nameDetail))
            return nil
        }
        guard let nameOutput else {
            // 防御分支（当前 call() 无输出时必带 detail，不可达）：与 detail 路径同规则分流，
            // kr=0 时仍为 callFailed，行为不变。
            failures.append(SMCIndexFailure(index: index, classification: smcCallFailureClassification(nameKr), detail: "无输出"))
            return nil
        }
        switch classifySMCRead(kr: nameKr, smcResult: nameOutput.result) {
        case .success: break
        case .keyUnavailable:
            failures.append(SMCIndexFailure(index: index, classification: "keyUnavailable", detail: "result=0x84"))
            return nil
        case .smcError(let code):
            failures.append(SMCIndexFailure(index: index, classification: "smcError",
                                            detail: "result=0x\(String(code, radix: 16, uppercase: true))"))
            return nil
        case .permissionDenied(let failureCode):
            failures.append(SMCIndexFailure(index: index, classification: "permissionDenied", detail: "kr=\(failureCode)"))
            return nil
        case .unsupported(let failureCode):
            failures.append(SMCIndexFailure(index: index, classification: "unsupported", detail: "kr=\(failureCode)"))
            return nil
        case .callFailed(let failureCode):
            failures.append(SMCIndexFailure(index: index, classification: "callFailed", detail: "kr=\(failureCode)"))
            return nil
        }
        // 输出键名为 fourCharCode（简报与两来源一致；数值按 _strtoul 对称取输出 key 字段）。
        let name = smcKeyString(from: nameOutput.key)
        guard !name.isEmpty, name.count == 4 else {
            failures.append(SMCIndexFailure(index: index, classification: "decodeFailed",
                                            detail: "输出 key=0x\(String(nameOutput.key, radix: 16, uppercase: true)) data32=0x\(String(nameOutput.data32, radix: 16, uppercase: true)) 均不可还原为四字符 ASCII"))
            return nil
        }
        return name
    }

    /// 读单键元数据（readKeyInfo，data8=9）；返回类型化结果分类与细节，不重试。
    public func keyInfo(for key: String) -> (info: SMCKeyInfo?, outcome: SMCReadOutcome, failure: String?) {
        guard let keyCode = smcKeyCode(from: key) else {
            return (nil, .callFailed(KERN_FAILURE), "键名转换失败")
        }
        let (metaKr, metaOutput, metaDetail) = call(keyCode: keyCode, subcommand: .readKeyInfo)
        if let metaDetail {
            // 短路 detail 路径（复审 fix2 medium-1）：outcome 按错误码分流
            // （permissionDenied／unsupported／callFailed），detail 保留实际码；
            // 上层 classifyFailure 将映射为对应 classification 字符串。
            return (nil, classifySMCCallFailureOutcome(metaKr), metaDetail)
        }
        guard let metaOutput else {
            return (nil, classifySMCCallFailureOutcome(metaKr), "无输出")
        }
        let outcome = classifySMCRead(kr: metaKr, smcResult: metaOutput.result)
        switch outcome {
        case .success:
            let dataTypeText = smcKeyString(from: metaOutput.keyInfoDataType)
            return (SMCKeyInfo(name: key, dataTypeCode: metaOutput.keyInfoDataType,
                               dataType: dataTypeText.trimmingCharacters(in: .whitespaces),
                               dataSize: metaOutput.keyInfoDataSize), outcome, nil)
        case .keyUnavailable:
            return (nil, outcome, "result=0x84：键不可用")
        case .smcError(let code):
            return (nil, outcome, "SMC 错误 result=0x\(String(code, radix: 16, uppercase: true))")
        case .permissionDenied(let failureCode):
            return (nil, outcome, "明确权限拒绝 kr=\(failureCode)")
        case .unsupported(let failureCode):
            return (nil, outcome, "不支持 kr=\(failureCode)")
        case .callFailed(let failureCode):
            return (nil, outcome, "调用失败 kr=\(failureCode)")
        }
    }

    /// 读单键数据（data8=5；调用方须先经元数据取得 dataSize——每键先元数据后取值）。
    /// 字节数与元数据不符时如实记录，不按零值或短读冒充。
    public func readKeyValue(key: String, dataSize: Int) -> SMCKeyValueResult {
        guard let keyCode = smcKeyCode(from: key) else {
            return SMCKeyValueResult(key: key, outcome: .callFailed(KERN_FAILURE), bytes: [], failure: "键名转换失败")
        }
        guard dataSize > 0, dataSize <= SMCParamLayout.bytesLength else {
            return SMCKeyValueResult(key: key, outcome: .callFailed(KERN_FAILURE), bytes: [],
                                     failure: "dataSize \(dataSize) 超出只读边界（1...\(SMCParamLayout.bytesLength)）")
        }
        let (kr, output, detail) = call(keyCode: keyCode, subcommand: .readKeyData, keyInfoDataSize: UInt32(dataSize))
        if let detail {
            // 短路 detail 路径（复审 fix2 medium-1）：outcome 按错误码分流，detail 保留实际码。
            return SMCKeyValueResult(key: key, outcome: classifySMCCallFailureOutcome(kr), bytes: [], failure: detail)
        }
        guard let output else {
            return SMCKeyValueResult(key: key, outcome: classifySMCCallFailureOutcome(kr), bytes: [], failure: "无输出")
        }
        let outcome = classifySMCRead(kr: kr, smcResult: output.result)
        guard outcome == .success else {
            var failure: String? = nil
            switch outcome {
            case .keyUnavailable: failure = "result=0x84：键不可用"
            case .smcError(let code): failure = "SMC 错误 result=0x\(String(code, radix: 16, uppercase: true))"
            case .permissionDenied(let failureCode): failure = "明确权限拒绝 kr=\(failureCode)"
            case .unsupported(let failureCode): failure = "不支持 kr=\(failureCode)"
            case .callFailed(let failureCode): failure = "调用失败 kr=\(failureCode)"
            case .success: break
            }
            return SMCKeyValueResult(key: key, outcome: outcome, bytes: [], failure: failure)
        }
        // 本机实证：驱动在 READ_BYTES 成功时不回写 keyInfo.dataSize（恒 0），
        // 有效长度以元数据 dataSize 为准；数据区固定 32 字节，取前 dataSize 字节。
        guard output.bytes.count >= dataSize else {
            return SMCKeyValueResult(key: key, outcome: outcome, bytes: [],
                                     failure: "返回数据区不足 \(dataSize) 字节")
        }
        return SMCKeyValueResult(key: key, outcome: .success, bytes: Array(output.bytes.prefix(dataSize)), failure: nil)
    }
}
