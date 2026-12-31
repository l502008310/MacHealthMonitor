import Foundation
import MonitorKit

// Probe 探针命令行（任务 mac-health-0A）。
//
// 边界：只读快照；支持显式有限次数与间隔的有界采样（--samples 1...120，--interval-ms 0...60000）。
// 不执行合成工作负载、不关闭或启动其他服务、不改变硬件状态。探针不随应用发布。
// 输出为 JSON（stdout），逐样本流式写出；摘要信息走 stderr，保持 stdout 可机器解析。
//
// mac-health-0a-smc：新增 --smc-forensics（SMC 只读取证模式）。
// 参数选择：与 --samples／--interval-ms 兼容而非互斥——取证模式复用同一套有界采样参数，
// 每个样本输出一次 SMCForensicsSnapshot（枚举键清单 + 温度类/风扇类候选读数）；
// 不带该参数时行为与基线完全一致（能力扫描）。

enum ProbeUsageError: Error {
    case invalid(String)
}

struct SampleSnapshot: Encodable {
    let sampleIndex: Int
    let takenAt: String
    let capabilityCount: Int
    let capabilities: [Capability]
}

func parseArguments(_ arguments: [String]) throws -> (samples: Int, intervalMs: Int, smcForensics: Bool) {
    var samples = 1
    var intervalMs = 0
    var smcForensics = false
    var index = 1
    while index < arguments.count {
        switch arguments[index] {
        case "--smc-forensics":
            smcForensics = true
        case "--samples":
            index += 1
            guard index < arguments.count, let value = Int(arguments[index]), (1...120).contains(value) else {
                throw ProbeUsageError.invalid("--samples 需为 1...120 的整数")
            }
            samples = value
        case "--interval-ms":
            index += 1
            guard index < arguments.count, let value = Int(arguments[index]), (0...60_000).contains(value) else {
                throw ProbeUsageError.invalid("--interval-ms 需为 0...60000 的整数")
            }
            intervalMs = value
        default:
            throw ProbeUsageError.invalid("未知参数: \(arguments[index])")
        }
        index += 1
    }
    return (samples, intervalMs, smcForensics)
}

func emit(_ text: String) {
    FileHandle.standardOutput.write(Data(text.utf8))
}

do {
    let (samples, intervalMs, smcForensics) = try parseArguments(CommandLine.arguments)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    for sampleIndex in 0..<samples {
        let data: Data
        let recordCount: Int
        if smcForensics {
            let snapshot = ReadOnlyProbe.smcForensics(sampleIndex: sampleIndex)
            data = try encoder.encode(snapshot)
            recordCount = snapshot.keys.count
        } else {
            let capabilities = await ReadOnlyProbe.scan()
            let snapshot = SampleSnapshot(
                sampleIndex: sampleIndex,
                takenAt: capabilities.first?.sampledAt ?? "",
                capabilityCount: capabilities.count,
                capabilities: capabilities
            )
            data = try encoder.encode(snapshot)
            recordCount = capabilities.count
        }
        emit(String(decoding: data, as: UTF8.self))
        emit("\n")
        let label = smcForensics ? "条 SMC 键记录" : "条能力记录"
        FileHandle.standardError.write("样本 \(sampleIndex + 1)/\(samples) 完成：\(recordCount) \(label)\n".data(using: .utf8)!)
        if intervalMs > 0 && sampleIndex < samples - 1 {
            try await Task.sleep(nanoseconds: UInt64(intervalMs) * 1_000_000)
        }
    }
    exit(0)
} catch {
    FileHandle.standardError.write("Probe 失败: \(error)\n用法: Probe [--smc-forensics] [--samples N(1...120)] [--interval-ms MS(0...60000)]\n".data(using: .utf8)!)
    exit(2)
}
