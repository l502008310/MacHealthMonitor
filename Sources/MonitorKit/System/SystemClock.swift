import Foundation
import Darwin

// 系统时钟与平均负载（任务 mac-health-2A；设计 §2.2 S2）。
// S2 口径：
// - 1、5、15 分钟平均负载：getloadavg 校验实际返回个数（恰 3 个才接受），两位小数、不加百分号。
// - 系统运行时长：当前时间减 kern.boottime，包含休眠（boottime 为墙钟开机时刻，睡眠不重置）；
//   格式为天、时、分。时钟异常不显示负数，也不用应用运行时长替代。
// 纯函数（uptimeSeconds／formatUptime／validateLoadAverages／formatLoad）可独立测试；
// 生产 I/O（readBootTime／readLoadAverages）为薄封装，校验逻辑集中在纯函数。

// MARK: - 开机时长（含睡眠）

/// 计算含睡眠的开机时长（秒）：当前墙钟减 kern.boottime。
///
/// 睡眠不重置 boottime（它是墙钟开机时刻），故差值天然包含休眠时长——这是设计 S2
/// 「包含休眠」的落实，不使用会跳过睡眠时长的 ProcessInfo.systemUptime。
///
/// 时钟异常（boottime 缺失或在未来导致差值为负）返回 nil：不显示负数，也不以应用
/// 运行时长替代（设计 S2）。差值恰为 0（刚开机）是有效读数。
///
/// - Parameters:
///   - now: 当前墙钟时间。
///   - bootTime: kern.boottime 解析出的开机时刻；nil 表示不可读。
public func uptimeSeconds(now: Date, bootTime: Date?) -> Double? {
    guard let bootTime else { return nil }
    let seconds = now.timeIntervalSince(bootTime)
    // 时钟异常（boottime 在未来）：不显示负数，返回 nil。
    guard seconds >= 0 else { return nil }
    return seconds
}

/// 把开机时长格式化为「X天Y时Z分」（设计 S2：天、时、分）。
/// 秒数四舍五入到整秒后拆分；不足 1 天也显示「0天」。
public func formatUptime(seconds: Double) -> String {
    let total = Int(seconds.rounded())
    let days = total / 86_400
    let hours = (total % 86_400) / 3_600
    let minutes = (total % 3_600) / 60
    return "\(days)天\(hours)时\(minutes)分"
}

// MARK: - 平均负载（1／5／15 分钟）

/// 校验负载样本：getloadavg 实际返回恰 3 个值（1、5、15 分钟）才接受（设计 S2）。
/// 返回个数不足即拒绝，不伪造缺失的负载值。
/// - Returns: 接受时返回 (1 分钟, 5 分钟, 15 分钟)；否则 nil。
public func validateLoadAverages(_ samples: [Double]) -> (Double, Double, Double)? {
    guard samples.count == 3 else { return nil }
    return (samples[0], samples[1], samples[2])
}

/// 把负载格式化为两位小数、不加百分号（设计 S2：负载不是百分比）。
public func formatLoad(_ value: Double) -> String {
    String(format: "%.2f", value)
}

// MARK: - 生产 I/O（薄封装；校验逻辑在上面的纯函数）

/// 读取 kern.boottime 并解析为开机时刻（墙钟）。
///
/// kern.boottime 为 16 字节 timeval（tv_sec 小端位于偏移 0，本机 2026-12-28 实证）；
/// 只读取 tv_sec。不可读或字节不足返回 nil。只读，无写入路径。
public func readBootTime() -> Date? {
    guard let bytes = sysctlRawBytes("kern.boottime"), bytes.count >= 8 else { return nil }
    var tvSec: UInt64 = 0
    for index in 0..<8 {
        tvSec |= UInt64(bytes[index]) << (8 * index)
    }
    return Date(timeIntervalSince1970: Double(tvSec))
}

/// 读取 1、5、15 分钟平均负载。
///
/// getloadavg 返回实际填充的个数；恰为 3 才接受（校验实际返回个数，设计 S2）。
/// 调用失败或返回个数不足返回 nil，不伪造。
public func readLoadAverages() -> (Double, Double, Double)? {
    var samples = [Double](repeating: 0, count: 3)
    let count = samples.withUnsafeMutableBufferPointer { buffer in
        getloadavg(buffer.baseAddress, 3)
    }
    // 校验实际返回个数：恰 3 个（1、5、15 分钟）才接受。
    guard count == 3 else { return nil }
    return validateLoadAverages(samples)
}