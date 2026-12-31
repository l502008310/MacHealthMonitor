import Foundation
import Darwin

// 统一内存采集（任务 mac-health-2B，设计 S4）。
// 页数来自 host_statistics64（HOST_VM_INFO64），页大小来自 host_page_size，总量来自 hw.memsize，
// 交换来自 vm.swapusage（sysctl）。所有页数先做下溢检查，再做乘法/加法溢出检查。
// 已用候选估算与应用内存候选在活动监视器对照完成前停用，只显示已验证分项。
// UI-16（紧凑面板）：新增稳定标识 memory.activeBytes（active_count × 页大小，已验证
// 分项口径，供紧凑面板「锁定／活跃／压缩」估算分段使用）；旧指标值与状态语义零改动
// （memoryUsedBytes／memoryAppBytes 仍停用，不以使用率推断压力）。

/// 页数 × 页大小，溢出返回 nil。
public func pageBytes(_ pages: UInt64, pageSize: UInt64) -> UInt64? {
    guard pageSize > 0 else { return nil }
    let (value, overflow) = pages.multipliedReportingOverflow(by: pageSize)
    return overflow ? nil : value
}

/// 已用候选估算：（匿名内部页 − 可清除页 + 联动页 + 压缩器页）× 页大小。
/// 可清除页大于内部页时返回 nil；加法或乘法溢出返回 nil。
public func usedMemoryBytes(
    internalPages: UInt64,
    purgeablePages: UInt64,
    wiredPages: UInt64,
    compressorPages: UInt64,
    pageSize: UInt64
) -> UInt64? {
    guard pageSize > 0, internalPages >= purgeablePages else { return nil }
    let anonymousPages = internalPages - purgeablePages
    let (withWired, wiredOverflow) = anonymousPages.addingReportingOverflow(wiredPages)
    guard !wiredOverflow else { return nil }
    let (totalPages, compressorOverflow) = withWired.addingReportingOverflow(compressorPages)
    guard !compressorOverflow else { return nil }
    return pageBytes(totalPages, pageSize: pageSize)
}

/// 应用内存候选：匿名内部页 − 可清除页；不取 active_count（活跃页不等于应用内存）。
public func appMemoryBytes(
    internalPages: UInt64,
    purgeablePages: UInt64,
    pageSize: UInt64
) -> UInt64? {
    guard pageSize > 0, internalPages >= purgeablePages else { return nil }
    return pageBytes(internalPages - purgeablePages, pageSize: pageSize)
}

/// 物理内存页统计样本（内部类型，供组合函数与单元测试使用）。
struct MemoryPageSample: Sendable {
    let pageSize: UInt64
    let internalPages: UInt64
    let purgeablePages: UInt64
    let wiredPages: UInt64
    /// 活跃页（active_count；UI-16 紧凑面板估算分段用）。缺省 0 保持旧调用点兼容
    /// （0 是有效读数：active_count 为 0 时 memory.activeBytes 仍产出有效零值）。
    var activePages: UInt64 = 0
    let compressorPages: UInt64
    let freePages: UInt64
}

/// 交换样本（内部类型）。
struct MemorySwapSample: Sendable {
    let totalBytes: UInt64
    let usedBytes: UInt64
}

public final class MemoryCollector: Collector, @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false

    public init() {}

    public func read() async -> [Metric] {
        if isClosedForRead() {
            return MemoryCollector.compose(totalBytes: nil, pages: nil, swap: nil)
        }
        let total = MemoryCollector.readTotalBytes()
        let pages = MemoryCollector.readPageSample()
        let swap = MemoryCollector.readSwapUsage()
        return MemoryCollector.compose(totalBytes: total, pages: pages, swap: swap)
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
        lock.unlock()
    }

    /// 纯组合函数：总内存、页统计、交换三路独立失败，互不覆盖。
    /// 交换读取失败时，物理内存分项仍保持有效。
    static func compose(
        totalBytes: UInt64?,
        pages: MemoryPageSample?,
        swap: MemorySwapSample?
    ) -> [Metric] {
        var metrics: [Metric] = []

        if let totalBytes {
            metrics.append(Metric(
                id: .memoryTotalBytes, value: Double(totalBytes), unit: "字节",
                scope: .system, source: "sysctl hw.memsize",
                trustedSource: true, quality: .measured, state: .valid))
        } else {
            metrics.append(Metric(
                id: .memoryTotalBytes, value: nil, unit: "字节",
                scope: .system, source: "sysctl hw.memsize（读取失败）",
                trustedSource: false, quality: .measured, state: .readFailure))
        }

        // 已用候选估算：口径与活动监视器对照尚未完成，停用；不以使用率推断压力。
        metrics.append(Metric(
            id: .memoryUsedBytes, value: nil, unit: "字节",
            scope: .system,
            source: "候选估算（匿名内部页−可清除页+联动页+压缩器页）×页大小；活动监视器对照未完成，已停用",
            trustedSource: false, quality: .estimated, state: .unsupported))

        // 应用内存候选：匿名内部页−可清除页（不取活跃页）；口径未核实，停用。
        metrics.append(Metric(
            id: .memoryAppBytes, value: nil, unit: "字节",
            scope: .system,
            source: "应用内存候选（匿名内部页−可清除页，非活跃页）；活动监视器口径未核实，已停用",
            trustedSource: false, quality: .estimated, state: .unsupported))

        let pageMetricIDs: [MetricID] = [
            .memoryWiredBytes, .memoryActiveBytes, .memoryCompressedBytes,
            .memoryCachedBytes, .memoryFreeBytes
        ]
        if let pages {
            let components: [(MetricID, UInt64, String)] = [
                (.memoryWiredBytes, pages.wiredPages,
                 "host_statistics64 wire_count × host_page_size（联动内存）"),
                (.memoryActiveBytes, pages.activePages,
                 "host_statistics64 active_count × host_page_size（活跃页；"
                     + "紧凑面板锁定／活跃／压缩估算口径，非应用内存）"),
                (.memoryCompressedBytes, pages.compressorPages,
                 "host_statistics64 compressor_page_count × host_page_size（压缩器实际占用）"),
                (.memoryCachedBytes, pages.purgeablePages,
                 "host_statistics64 purgeable_count × host_page_size（可清除页；文件缓存口径未与活动监视器对照）"),
                (.memoryFreeBytes, pages.freePages,
                 "host_statistics64 free_count × host_page_size（空闲）")
            ]
            for (id, count, source) in components {
                if let bytes = pageBytes(count, pageSize: pages.pageSize) {
                    metrics.append(Metric(
                        id: id, value: Double(bytes), unit: "字节",
                        scope: .system, source: source,
                        trustedSource: true, quality: .measured, state: .valid))
                } else {
                    metrics.append(Metric(
                        id: id, value: nil, unit: "字节",
                        scope: .system, source: source + "（乘法溢出）",
                        trustedSource: false, quality: .measured, state: .readFailure))
                }
            }
        } else {
            for id in pageMetricIDs {
                metrics.append(Metric(
                    id: id, value: nil, unit: "字节",
                    scope: .system, source: "host_statistics64（读取失败）",
                    trustedSource: false, quality: .measured, state: .readFailure))
            }
        }

        if let swap {
            metrics.append(Metric(
                id: .memorySwapTotalBytes, value: Double(swap.totalBytes), unit: "字节",
                scope: .system, source: "sysctl vm.swapusage xsu_total",
                trustedSource: true, quality: .measured, state: .valid))
            metrics.append(Metric(
                id: .memorySwapUsedBytes, value: Double(swap.usedBytes), unit: "字节",
                scope: .system, source: "sysctl vm.swapusage xsu_used",
                trustedSource: true, quality: .measured, state: .valid))
        } else {
            metrics.append(Metric(
                id: .memorySwapTotalBytes, value: nil, unit: "字节",
                scope: .system, source: "sysctl vm.swapusage（读取失败）",
                trustedSource: false, quality: .measured, state: .readFailure))
            metrics.append(Metric(
                id: .memorySwapUsedBytes, value: nil, unit: "字节",
                scope: .system, source: "sysctl vm.swapusage（读取失败）",
                trustedSource: false, quality: .measured, state: .readFailure))
        }

        return metrics
    }

    // MARK: - 只读系统调用

    static func readTotalBytes() -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        let result = sysctlbyname("hw.memsize", &value, &size, nil, 0)
        guard result == 0, size == MemoryLayout<UInt64>.size, value > 0 else { return nil }
        return value
    }

    static func readPageSample() -> MemoryPageSample? {
        // mach_host_self 返回发送权；所有返回路径配对释放。
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }

        var pageSize: vm_size_t = 0
        guard host_page_size(host, &pageSize) == KERN_SUCCESS, pageSize > 0 else { return nil }

        var info = vm_statistics64_data_t()
        let expectedCount = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        var count = expectedCount
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { integerPointer in
                host_statistics64(host, HOST_VM_INFO64, integerPointer, &count)
            }
        }
        guard result == KERN_SUCCESS, count == expectedCount else { return nil }

        return MemoryPageSample(
            pageSize: UInt64(pageSize),
            internalPages: UInt64(info.internal_page_count),
            purgeablePages: UInt64(info.purgeable_count),
            wiredPages: UInt64(info.wire_count),
            activePages: UInt64(info.active_count),
            compressorPages: UInt64(info.compressor_page_count),
            freePages: UInt64(info.free_count))
    }

    static func readSwapUsage() -> MemorySwapSample? {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let result = sysctlbyname("vm.swapusage", &swap, &size, nil, 0)
        guard result == 0, size == MemoryLayout<xsw_usage>.size,
              swap.xsu_used <= swap.xsu_total else { return nil }
        return MemorySwapSample(
            totalBytes: UInt64(swap.xsu_total),
            usedBytes: UInt64(swap.xsu_used))
    }
}
