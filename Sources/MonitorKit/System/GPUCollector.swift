import Foundation
import IOKit

// GPU 与统一内存采集（任务 mac-health-2B，设计 S3–S5）。
// 0A 证据：PerformanceStatistics 可读，但 Device Utilization % 的统计范围/时间窗/分母未核实，
// In use system memory 的全机驻留语义未核实；因此二者不以实测展示。
// In use system memory (driver) 只有驱动分配语义，单列为 driverAllocatedBytes，不冒充系统驻留。
// Alloc system memory、Metal 本进程分配量、建议工作集上限、模型权重均不作为全机驻留。
// UI-16（紧凑面板）：新增两个驱动报告口径的稳定标识（旧三个指标语义零改动）：
// - gpu.driverReportedUtilization：Device Utilization %，严格校验（有限、0–100、整数）；
//   来源明确标「驱动报告、时间窗未知、非全机利用率」，不冒充全机利用率或驻留；
// - gpu.driverReportedInUseBytes：In use system memory（主控 2026-12-30 裁定：本机该
//   字段约 26 GB 而 (driver) 字段为 0，紧凑面板单独用前者并标「驱动报告在用」，
//   非全机驻留）；严格校验同驱动分配量口径。
// 二者 trustedSource=false（统计范围/时间窗未核实，仅字段可读已证实），界面须带口径标注。

public extension MetricID {
    static let gpuUtilization = MetricID(rawValue: "gpu.utilization")
    static let gpuSystemResidentBytes = MetricID(rawValue: "gpu.systemResidentBytes")
    static let gpuDriverAllocatedBytes = MetricID(rawValue: "gpu.driverAllocatedBytes")
    static let memoryTotalBytes = MetricID(rawValue: "memory.totalBytes")
    static let memoryUsedBytes = MetricID(rawValue: "memory.usedBytes")
    static let memoryAppBytes = MetricID(rawValue: "memory.appBytes")
    static let memoryWiredBytes = MetricID(rawValue: "memory.wiredBytes")
    static let memoryCompressedBytes = MetricID(rawValue: "memory.compressedBytes")
    static let memoryCachedBytes = MetricID(rawValue: "memory.cachedBytes")
    static let memoryFreeBytes = MetricID(rawValue: "memory.freeBytes")
    static let memorySwapTotalBytes = MetricID(rawValue: "memory.swapTotalBytes")
    static let memorySwapUsedBytes = MetricID(rawValue: "memory.swapUsedBytes")
    static let memoryPressure = MetricID(rawValue: "system.memoryPressure")
    static let thermalState = MetricID(rawValue: "system.thermalState")
    // UI-16 紧凑面板新增（驱动报告口径；旧指标语义零改动）。
    static let gpuDriverReportedUtilization = MetricID(rawValue: "gpu.driverReportedUtilization")
    static let gpuDriverReportedInUseBytes = MetricID(rawValue: "gpu.driverReportedInUseBytes")
    static let memoryActiveBytes = MetricID(rawValue: "memory.activeBytes")
}

/// 全机 GPU 驻留字节量纯函数（计划 2B 示例）。
/// 只有已核实为系统驻留的统计才返回字节量；非驻留统计一律返回 nil，避免把分配量当驻留。
public func gpuBytes(_ bytes: UInt64?, systemResident: Bool) -> UInt64? {
    systemResident ? bytes : nil
}

/// UI-16 GPU 内存趋势归一化（纯函数）：驱动报告在用字节量除以总物理内存得占比
/// （0–1），供紧凑面板同图趋势与「按总物理内存归一化」说明使用；总量缺失、非有限
/// 或非正返回空数组（不造数、不猜分母）。
public func gpuMemoryNormalizedTrendPoints(
    _ points: [(second: Int, value: Double)], totalBytes: Double?
) -> [(second: Int, value: Double)] {
    guard let totalBytes, totalBytes.isFinite, totalBytes > 0 else { return [] }
    return points.map { (second: $0.second, value: $0.value / totalBytes) }
}

/// 读取加速器 PerformanceStatistics 并输出三个独立指标。
/// 百分比（未核实，停用）、全机驻留字节量（未核实，停用）、驱动分配量（单列）互不覆盖：
/// 驱动字段缺失只影响驱动指标，不会把百分比或全机驻留改写成失败。
public final class GPUCollector: Collector, @unchecked Sendable {
    /// 本机 0A 已验证的服务类；保留通用类名作为后续环境变化的候选。
    static let acceleratorClasses = ["AGXAcceleratorG17X", "AGXAccelerator"]

    private let lock = NSLock()
    private var lastSourceClass: String?
    private var needsBaseline = false
    private var closed = false

    public init() {}

    public func read() async -> [Metric] {
        if isClosedForRead() {
            return GPUCollector.unavailableMetrics(note: "采集器已关闭")
        }

        var service: io_service_t = IO_OBJECT_NULL
        var sourceClass: String?
        for candidateClass in GPUCollector.acceleratorClasses {
            let candidate = IOServiceGetMatchingService(
                kIOMainPortDefault, IOServiceMatching(candidateClass))
            if candidate != IO_OBJECT_NULL {
                service = candidate
                sourceClass = candidateClass
                break
            }
        }
        guard service != IO_OBJECT_NULL, let sourceClass else {
            markSourceUnavailable()
            return GPUCollector.parsePerformanceStatistics(
                nil, sourceChanged: false, sourceClass: "AGXAccelerator",
                unavailableNote: "AGXAccelerator 服务未见")
        }
        // IOServiceGetMatchingService 返回 +1 引用，所有返回路径在此配对释放。
        defer { IOObjectRelease(service) }

        // IORegistryEntryCreateCFProperty 返回 +1 的 CFTypeRef，takeRetainedValue 接管并释放；
        // 字典只在本函数内使用，不保留旧样本。
        let property = IORegistryEntryCreateCFProperty(
            service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
        let stats = property as? [String: Any]

        let sourceChanged = noteSourceClass(sourceClass)

        return GPUCollector.parsePerformanceStatistics(
            stats, sourceChanged: sourceChanged, sourceClass: sourceClass,
            unavailableNote: "PerformanceStatistics 属性不可读或非字典")
    }

    public func close() async {
        markClosed()
    }

    // 同步锁辅助：避免在 async 上下文直接调用 NSLock（Swift 6 语言模式为错误）。
    private func isClosedForRead() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    private func markClosed() {
        lock.lock()
        closed = true
        lastSourceClass = nil
        needsBaseline = false
        lock.unlock()
    }

    private func markSourceUnavailable() {
        lock.lock()
        needsBaseline = true
        lock.unlock()
    }

    private func noteSourceClass(_ sourceClass: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let changed = needsBaseline || (lastSourceClass != nil && lastSourceClass != sourceClass)
        needsBaseline = false
        lastSourceClass = sourceClass
        return changed
    }

    /// 纯解析函数，供单元测试与 read() 共用；不访问硬件。
    static func parsePerformanceStatistics(
        _ stats: [String: Any]?,
        sourceChanged: Bool = false,
        sourceClass: String = "AGXAcceleratorG17X",
        unavailableNote: String = "PerformanceStatistics 不可读"
    ) -> [Metric] {
        let prefix = "IORegistry:\(sourceClass):PerformanceStatistics"

        // 百分比：0A 只证实字段可读，未核实统计范围、时间窗和分母；不升级为实测。
        let utilization = Metric(
            id: .gpuUtilization,
            value: nil,
            unit: "%",
            scope: .system,
            source: "\(prefix).Device Utilization %（候选百分比；统计范围、时间窗、分母未核实，已停用）",
            trustedSource: false,
            quality: .measured,
            state: .unsupported)

        // 全机 GPU 驻留：In use system memory 的驻留语义未证实，不能把分配量或本进程量当全机驻留。
        let systemResident = Metric(
            id: .gpuSystemResidentBytes,
            value: nil,
            unit: "字节",
            scope: .system,
            source: "\(prefix).In use system memory（全机驻留语义未核实，不展示；驱动分配量单列）",
            trustedSource: false,
            quality: .measured,
            state: .unsupported)

        var driver: Metric
        if let raw = stats?["In use system memory (driver)"] as? NSNumber {
            let value = raw.doubleValue
            // 注意 Double(UInt64.max) 会舍入为 2^64，必须用严格小于避免 UInt64 转换越界陷阱。
            if value.isFinite, value >= 0, value < Double(UInt64.max), value.rounded() == value {
                // 源变化时先断线（本轮不给值、标采样中），下一轮再以新源建立有效读数。
                driver = Metric(
                    id: .gpuDriverAllocatedBytes,
                    value: sourceChanged ? nil : value,
                    unit: "字节",
                    scope: .system,
                    source: "\(prefix).In use system memory (driver)（驱动分配量，非系统驻留）",
                    trustedSource: true,
                    quality: .measured,
                    state: sourceChanged ? .sampling : .valid)
            } else {
                driver = Metric(
                    id: .gpuDriverAllocatedBytes,
                    value: nil,
                    unit: "字节",
                    scope: .system,
                    source: "\(prefix).In use system memory (driver)（数值非有限、负数或非整数）",
                    trustedSource: false,
                    quality: .measured,
                    state: .readFailure)
            }
        } else {
            driver = Metric(
                id: .gpuDriverAllocatedBytes,
                value: nil,
                unit: "字节",
                scope: .system,
                source: "\(prefix).In use system memory (driver)（\(unavailableNote)）",
                trustedSource: false,
                quality: .measured,
                state: .readFailure)
        }

        // UI-16 驱动报告利用率（Device Utilization %）：严格校验后才给值；口径标注
        // 进入来源文本（驱动报告、时间窗未知、非全机利用率），不冒充全机利用率或驻留。
        let reportedUtilization: Metric
        if let raw = stats?["Device Utilization %"] as? NSNumber {
            let value = raw.doubleValue
            if value.isFinite, value >= 0, value <= 100, value.rounded() == value {
                reportedUtilization = Metric(
                    id: .gpuDriverReportedUtilization,
                    value: sourceChanged ? nil : value,
                    unit: "%",
                    scope: .system,
                    source: "\(prefix).Device Utilization %（驱动报告百分比，时间窗未知，"
                        + "非全机利用率；统计范围未核实）",
                    trustedSource: false,
                    quality: .measured,
                    state: sourceChanged ? .sampling : .valid)
            } else {
                reportedUtilization = Metric(
                    id: .gpuDriverReportedUtilization,
                    value: nil,
                    unit: "%",
                    scope: .system,
                    source: "\(prefix).Device Utilization %（数值非有限、负数、越界 0–100 或非整数）",
                    trustedSource: false,
                    quality: .measured,
                    state: .readFailure)
            }
        } else {
            reportedUtilization = Metric(
                id: .gpuDriverReportedUtilization,
                value: nil,
                unit: "%",
                scope: .system,
                source: "\(prefix).Device Utilization %（\(unavailableNote)）",
                trustedSource: false,
                quality: .measured,
                state: .readFailure)
        }

        // UI-16 驱动报告在用内存（In use system memory，非 (driver) 字段）：主控裁定
        // 紧凑面板单独使用并标「驱动报告在用」，非全机驻留；严格校验同驱动分配量口径。
        let reportedInUse: Metric
        if let raw = stats?["In use system memory"] as? NSNumber {
            let value = raw.doubleValue
            if value.isFinite, value >= 0, value < Double(UInt64.max), value.rounded() == value {
                reportedInUse = Metric(
                    id: .gpuDriverReportedInUseBytes,
                    value: sourceChanged ? nil : value,
                    unit: "字节",
                    scope: .system,
                    source: "\(prefix).In use system memory（驱动报告在用，非全机驻留；时间窗未知）",
                    trustedSource: false,
                    quality: .measured,
                    state: sourceChanged ? .sampling : .valid)
            } else {
                reportedInUse = Metric(
                    id: .gpuDriverReportedInUseBytes,
                    value: nil,
                    unit: "字节",
                    scope: .system,
                    source: "\(prefix).In use system memory（数值非有限、负数或非整数）",
                    trustedSource: false,
                    quality: .measured,
                    state: .readFailure)
            }
        } else {
            reportedInUse = Metric(
                id: .gpuDriverReportedInUseBytes,
                value: nil,
                unit: "字节",
                scope: .system,
                source: "\(prefix).In use system memory（\(unavailableNote)）",
                trustedSource: false,
                quality: .measured,
                state: .readFailure)
        }

        return [utilization, systemResident, driver, reportedUtilization, reportedInUse]
    }

    static func unavailableMetrics(note: String) -> [Metric] {
        [
            Metric(id: .gpuUtilization, value: nil, unit: "%", scope: .system,
                   source: "IORegistry:AGXAccelerator（\(note)）",
                   trustedSource: false, quality: .measured, state: .readFailure),
            Metric(id: .gpuSystemResidentBytes, value: nil, unit: "字节", scope: .system,
                   source: "IORegistry:AGXAccelerator（\(note)）",
                   trustedSource: false, quality: .measured, state: .readFailure),
            Metric(id: .gpuDriverAllocatedBytes, value: nil, unit: "字节", scope: .system,
                   source: "IORegistry:AGXAccelerator（\(note)）",
                   trustedSource: false, quality: .measured, state: .readFailure),
            Metric(id: .gpuDriverReportedUtilization, value: nil, unit: "%", scope: .system,
                   source: "IORegistry:AGXAccelerator（\(note)）",
                   trustedSource: false, quality: .measured, state: .readFailure),
            Metric(id: .gpuDriverReportedInUseBytes, value: nil, unit: "字节", scope: .system,
                   source: "IORegistry:AGXAccelerator（\(note)）",
                   trustedSource: false, quality: .measured, state: .readFailure)
        ]
    }
}
