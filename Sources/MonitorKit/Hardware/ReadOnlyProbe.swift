import Foundation
import IOKit
import Darwin
import SMCReadOnly

/// 只读能力探针（任务 mac-health-0A）。
///
/// 原则：
/// - 每个区块独立取证；服务不可访问立即记录具体错误，不循环尝试。
/// - 负面证据（拒绝访问、不可用、读取失败、语义未核实）一律成记录并给出原因，
///   不静默丢弃，不把不可读写成零或「无风扇」。
/// - 未核实单位／时间窗／全机驻留语义的读数保持候选，不升级。
/// - 逻辑核分组绝不按索引猜；无可靠拓扑关联时只留总量与无标签逐核值。
/// - 不记录序列号或完整注册表；不执行合成工作负载，不改变硬件状态。
public enum ReadOnlyProbe {

    /// 一次完整只读扫描。返回全部能力记录（含负面证据）。
    /// medium-3：主机发送权在 scan 内一次持有，CPU／内存共享同一引用，出口 defer 配对释放。
    public static func scan() async -> [Capability] {
        withHostPort { host in scanInternal(host: host) }
    }

    /// 扫描主体（在主机发送权持有范围内执行；medium-3：CPU 与内存共享同一 host 引用）。
    static func scanInternal(host: mach_port_t) -> [Capability] {
        let now = timestamp()
        let modelRaw = sysctlString("hw.model")
        let buildRaw = sysctlString("kern.osversion") ?? swVersionBuild()
        // 元数据字段允许占位；hw.model 事实记录本身严格保留原值（medium-1），
        // 回退字符串不进入 fact 路径、不记 verified。
        let model = modelRaw ?? "未知（hw.model 读取失败）"
        let build = buildRaw ?? "未知"
        var caps: [Capability] = []
        caps.append(contentsOf: staticInfo(model: model, build: build, modelRaw: modelRaw, now: now))
        caps.append(contentsOf: toolchain(now: now, model: model, build: build))
        caps.append(contentsOf: cpu(now: now, model: model, build: build, host: host))
        caps.append(contentsOf: memory(now: now, model: model, build: build, host: host))
        caps.append(contentsOf: gpu(now: now, model: model, build: build))
        caps.append(contentsOf: smc(now: now, model: model, build: build))
        caps.append(thermal(now: now, model: model, build: build))
        return caps
    }

    // MARK: - 静态信息（简报必查项）

    private static func staticInfo(model: String, build: String, modelRaw: String?, now: String) -> [Capability] {
        var caps: [Capability] = []
        caps.append(fact(field: "os.version", model: model, build: build, source: "sw_vers:ProductVersion",
                         value: swVersionProduct(), now: now, reason: "sw_vers 直读"))
        caps.append(fact(field: "os.build", model: model, build: build, source: "sw_vers:BuildVersion",
                         value: swVersionBuild(), now: now, reason: "sw_vers 直读"))
        caps.append(fact(field: "hw.model", model: model, build: build, source: "sysctl:hw.model",
                         value: modelRaw, now: now, reason: "sysctl 直读"))
        caps.append(fact(field: "cpu.brand", model: model, build: build, source: "sysctl:machdep.cpu.brand_string",
                         value: sysctlString("machdep.cpu.brand_string"), now: now, reason: "sysctl 直读"))
        if let memsize = sysctlInt("hw.memsize") {
            caps.append(reading(field: "memory.totalBytes", model: model, build: build,
                                source: "sysctl:hw.memsize", rawType: "uint64", value: Double(memsize),
                                unit: "字节", range: "全机", trusted: true, now: now,
                                reason: "sysctl 直读；字节语义明确"))
        } else {
            caps.append(missing(field: "memory.totalBytes", model: model, build: build,
                                source: "sysctl:hw.memsize", now: now, reason: "sysctl 读取失败"))
        }
        for key in ["hw.physicalcpu", "hw.logicalcpu", "hw.nperflevels"] {
            if let v = sysctlInt(key) {
                caps.append(reading(field: "cpu.\(key)", model: model, build: build, source: "sysctl:\(key)",
                                    rawType: "uint32/int32", value: Double(v), unit: "计数", range: "全机",
                                    trusted: true, now: now, reason: "sysctl 直读；键名语义明确"))
            } else {
                caps.append(missing(field: "cpu.\(key)", model: model, build: build, source: "sysctl:\(key)",
                                    now: now, reason: "sysctl 读取失败"))
            }
        }
        // 性能层级核数：逐层读取；层级名称（性能／能效）映射未验证，不按索引猜。
        if let levels = sysctlInt("hw.nperflevels"), levels > 0, levels <= 8 {
            for level in 0..<levels {
                for suffix in ["physicalcpu", "logicalcpu"] {
                    let key = "hw.perflevel\(level).\(suffix)"
                    if let v = sysctlInt(key) {
                        caps.append(reading(field: "cpu.\(key)", model: model, build: build, source: "sysctl:\(key)",
                                            rawType: "uint32/int32", value: Double(v), unit: "计数", range: "层级\(level)",
                                            trusted: true, now: now,
                                            reason: "sysctl 直读；层级名称映射未验证，不据此认定性能／能效核"))
                    } else {
                        caps.append(missing(field: "cpu.\(key)", model: model, build: build, source: "sysctl:\(key)",
                                            now: now, reason: "sysctl 读取失败"))
                    }
                }
            }
            caps.append(missing(field: "cpu.levelNaming", model: model, build: build, source: "候选：层级命名约定",
                                now: now, reason: "perflevel0/1 到性能／能效核的名称映射未经核实，不升级"))
        }
        // 显示信息：仅非识别字段（GPU 层级）；显示器名称等识别字段排除。
        caps.append(contentsOf: displayInfo(model: model, build: build, now: now))
        return caps
    }

    private static func displayInfo(model: String, build: String, now: String) -> [Capability] {
        let result = runProcess("/usr/sbin/system_profiler", ["SPDisplaysDataType"])
        guard result.exitCode == 0 else {
            return [missing(field: "display.gpuFields", model: model, build: build,
                            source: "system_profiler:SPDisplaysDataType", now: now,
                            reason: "进程退出码 \(result.exitCode)：\(result.stderr.trimmedHead())")]
        }
        var caps: [Capability] = []
        var inDisplaysSection = false
        var recorded = 0
        for rawLine in result.stdout.split(separator: "\n") {
            let line = String(rawLine)
            // 仅精确匹配逐屏小节标题；顶部 "Graphics/Displays:" 不是小节边界。
            if line.trimmingCharacters(in: .whitespaces) == "Displays:" { inDisplaysSection = true; continue }
            if inDisplaysSection { continue }  // 显示器名称与逐屏条目按识别字段排除
            guard let colon = line.firstIndex(of: ":") else { continue }
            let label = String(line[line.startIndex..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            guard label.count >= 3, !value.isEmpty else { continue }
            // 识别字段排除：序列号、UUID、设备 ID 等。
            let lower = label.lowercased()
            if lower.contains("serial") || lower.contains("uuid") || lower.contains("unique")
                || lower.contains("identifier") || lower.contains("id") { continue }
            guard recorded < 12 else { break }
            let field = "display." + label.lowercased().replacingOccurrences(of: " ", with: "_")
            caps.append(fact(field: field, model: model, build: build,
                             source: "system_profiler:SPDisplaysDataType", value: value, now: now,
                             reason: "非识别字段直读；识别字段已排除"))
            recorded += 1
        }
        if caps.isEmpty {
            caps.append(missing(field: "display.gpuFields", model: model, build: build,
                                source: "system_profiler:SPDisplaysDataType", now: now,
                                reason: "输出中未解析到非识别字段"))
        }
        return caps
    }

    // MARK: - 工具链检查

    private static func toolchain(now: String, model: String, build: String) -> [Capability] {
        var caps: [Capability] = []
        let xcodeSelect = runProcess("/usr/bin/xcode-select", ["-p"])
        if xcodeSelect.exitCode == 0 {
            caps.append(fact(field: "toolchain.xcodeSelectPath", model: model, build: build,
                             source: "xcode-select:-p", value: xcodeSelect.stdout.trimmedHead(), now: now,
                             reason: "直读；退出码 0"))
        } else {
            caps.append(missing(field: "toolchain.xcodeSelectPath", model: model, build: build,
                                source: "xcode-select:-p", now: now,
                                reason: "退出码 \(xcodeSelect.exitCode)：\(xcodeSelect.stderr.trimmedHead())"))
        }
        let swiftVersion = runProcess("/usr/bin/swift", ["--version"])
        if swiftVersion.exitCode == 0 {
            caps.append(fact(field: "toolchain.swiftVersion", model: model, build: build,
                             source: "swift:--version", value: swiftVersion.stdout.trimmedHead(), now: now,
                             reason: "直读；退出码 0"))
        } else {
            caps.append(missing(field: "toolchain.swiftVersion", model: model, build: build,
                                source: "swift:--version", now: now,
                                reason: "退出码 \(swiftVersion.exitCode)：\(swiftVersion.stderr.trimmedHead())"))
        }
        // 仅安装命令行工具时，界面构建不能记为通过：如实记录 xcodebuild 的实际拒绝。
        let xcodeBuild = runProcess("/usr/bin/xcodebuild", ["-version"])
        if xcodeBuild.exitCode == 0 {
            caps.append(fact(field: "toolchain.xcodebuildVersion", model: model, build: build,
                             source: "xcodebuild:-version", value: xcodeBuild.stdout.trimmedHead(), now: now,
                             reason: "直读；退出码 0"))
        } else {
            caps.append(missing(field: "toolchain.xcodebuildVersion", model: model, build: build,
                                source: "xcodebuild:-version", now: now,
                                reason: "退出码 \(xcodeBuild.exitCode)：\(xcodeBuild.stderr.trimmedHead())（仅命令行工具时界面构建不可记为通过）"))
        }
        return caps
    }

    // MARK: - CPU（Mach 逐核计数与层级关联）

    private static func cpu(now: String, model: String, build: String, host: mach_port_t) -> [Capability] {
        var caps: [Capability] = []
        var cpuCount: natural_t = 0
        var infoArray: processor_info_array_t? = nil
        var infoCount: mach_msg_type_number_t = 0
        // medium-3：使用 scan 持有的主机发送权，不再各自 mach_host_self()。
        let kr = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &infoArray, &infoCount)
        guard kr == KERN_SUCCESS else {
            return [Capability(field: "cpu.perCore", model: model, build: build,
                               source: "Mach:host_processor_info(PROCESSOR_CPU_LOAD_INFO)", rawType: "kern_return_t",
                               value: nil, unit: nil, range: "逐核（无标签）", permission: "普通用户",
                               sampledAt: now, status: .failed,
                               reason: "host_processor_info 返回实际错误码 \(kr)；未循环重试")]
        }
        guard let infoArray else {
            return [Capability(field: "cpu.perCore", model: model, build: build,
                               source: "Mach:host_processor_info(PROCESSOR_CPU_LOAD_INFO)", rawType: "指针",
                               value: nil, unit: nil, range: "逐核（无标签）", permission: "普通用户",
                               sampledAt: now, status: .failed,
                               reason: "调用成功但未返回信息数组；不循环重试")]
        }
        // 所有返回路径释放 Mach 返回缓冲（字节数 = 元素数 × integer_t 大小）。
        defer {
            // mach_task_self 是 C 宏，Swift 中直接使用其底层全局变量 mach_task_self_。
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: infoArray)),
                          vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        let stride = 4  // CPU_STATE_USER/SYSTEM/IDLE/NICE
        let coreCount = Int(cpuCount)
        guard coreCount > 0, Int(infoCount) >= coreCount * stride else {
            return [Capability(field: "cpu.perCore", model: model, build: build,
                               source: "Mach:host_processor_info(PROCESSOR_CPU_LOAD_INFO)", rawType: "计数不一致",
                               value: nil, unit: nil, range: "逐核（无标签）", permission: "普通用户",
                               sampledAt: now, status: .failed,
                               reason: "计数回退或拓扑异常：cpuCount=\(cpuCount), infoCount=\(infoCount)；重建基线，不按索引猜")]
        }
        let ints = UnsafeMutableBufferPointer(start: infoArray, count: Int(infoCount))
        for core in 0..<coreCount {
            let base = core * stride
            let user = Int64(ints[base + 0])
            let system = Int64(ints[base + 1])
            let idle = Int64(ints[base + 2])
            let nice = Int64(ints[base + 3])
            let total = user + system + idle + nice
            caps.append(Capability(
                field: "cpu.core\(core).ticks", model: model, build: build,
                source: "Mach:host_processor_info(PROCESSOR_CPU_LOAD_INFO)", rawType: "cpu_states 求和（integer×4）",
                value: Double(total), unit: nil, range: "单核（无标签）", permission: "普通用户",
                sampledAt: now, status: .candidate,
                reason: "Mach 公开 API；tick 单位与时间窗未经核实，保持候选；层级归属未映射，绝不按索引猜。u=\(user) s=\(system) i=\(idle) n=\(nice)"))
        }
        caps.append(Capability(
            field: "cpu.levelAssociation", model: model, build: build,
            source: "Mach:host_processor_info + sysctl:hw.nperflevels", rawType: "关联结论",
            value: nil, unit: nil, range: "层级↔逻辑核", permission: "普通用户",
            sampledAt: now, status: .candidate,
            reason: "逐核计数已取（\(coreCount) 核），但未建立可核实的逻辑核到层级拓扑关联；仅提供无标签逐核值与层级核数，不做分组百分比"))
        return caps
    }

    // MARK: - 内存（VM 页统计）

    private static func memory(now: String, model: String, build: String, host: mach_port_t) -> [Capability] {
        var caps: [Capability] = []
        var pageSize: vm_size_t = 0
        // medium-3：使用 scan 持有的主机发送权。
        let pageKr = host_page_size(host, &pageSize)
        if pageKr == KERN_SUCCESS, pageSize > 0 {
            caps.append(reading(field: "memory.pageSize", model: model, build: build,
                                source: "Mach:host_page_size", rawType: "vm_size_t", value: Double(pageSize),
                                unit: "字节", range: "全机", trusted: true, now: now,
                                reason: "Mach 公开 API；页大小语义明确"))
        } else {
            caps.append(missing(field: "memory.pageSize", model: model, build: build,
                                source: "Mach:host_page_size", now: now, reason: "host_page_size 错误码 \(pageKr)"))
        }
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebounded in
                host_statistics64(host, HOST_VM_INFO64, rebounded, &count)
            }
        }
        guard kr == KERN_SUCCESS else {
            return caps + [Capability(field: "memory.vmStats", model: model, build: build,
                                      source: "Mach:host_statistics64(HOST_VM_INFO64)", rawType: "kern_return_t",
                                      value: nil, unit: nil, range: "全机", permission: "普通用户",
                                      sampledAt: now, status: .failed,
                                      reason: "host_statistics64 返回实际错误码 \(kr)；不循环重试")]
        }
        // 页计数语义（哪些页计入已用）须与活动监视器对照，未对照前保持候选；字节换算为估算。
        let pageFields: [(String, UInt64)] = [
            ("free_count", UInt64(stats.free_count)),
            ("active_count", UInt64(stats.active_count)),
            ("inactive_count", UInt64(stats.inactive_count)),
            ("wire_count", UInt64(stats.wire_count)),
            ("purgeable_count", UInt64(stats.purgeable_count)),
            ("speculative_count", UInt64(stats.speculative_count)),
            ("compressor_page_count", UInt64(stats.compressor_page_count)),
            ("internal_page_count", UInt64(stats.internal_page_count)),
            ("external_page_count", UInt64(stats.external_page_count)),
        ]
        for (name, value) in pageFields {
            caps.append(Capability(
                field: "memory.vm.\(name)", model: model, build: build,
                source: "Mach:host_statistics64(HOST_VM_INFO64)", rawType: "页计数（natural_t/uint64）",
                value: Double(value), unit: "页数", range: "全机", permission: "普通用户",
                sampledAt: now, status: .candidate,
                reason: "页语义未经活动监视器对照，保持候选；×页大小(\(pageSize)B) 换算仅为估算，不冒充已验证内存量"))
        }
        // vm.swapusage：本机实测 sysctlbyname 返回 KERN_SUCCESS 但内容为空（负面证据记入原因），
        // 改用 sysctl 命令行直读；字符串解析语义未核实，保持候选。
        let swap = runProcess("/usr/sbin/sysctl", ["vm.swapusage"])
        if swap.exitCode == 0 {
            let raw = swap.stdout.trimmingCharacters(in: .whitespaces)
            caps.append(Capability(
                field: "memory.swapusage.raw", model: model, build: build,
                source: "sysctl:vm.swapusage（命令行）", rawType: "字符串解析", value: nil, unit: nil,
                range: "全机", permission: "普通用户", sampledAt: now, status: .candidate,
                reason: "原始输出：\(raw)；单位与口径未经核实，不换算升级；sysctlbyname 本机返回空内容"))
            // 解析 used／total（候选数值；扫描标记后的首个可解析数值）。
            let tokens = raw.split(separator: " ").map(String.init)
            for pair in [("used", "memory.swapUsedMB"), ("total", "memory.swapTotalMB")] {
                guard let markerIndex = tokens.firstIndex(of: pair.0) else { continue }
                for token in tokens[(markerIndex + 1)...] {
                    let numberText = token.replacingOccurrences(of: "M", with: "")
                    if let value = Double(numberText) {
                        caps.append(reading(field: pair.1, model: model, build: build,
                                            source: "sysctl:vm.swapusage（命令行解析）", rawType: "字符串解析",
                                            value: value, unit: "MB（未核实）", range: "全机",
                                            trusted: false, now: now,
                                            reason: "「\(pair.0)」解析值；单位与口径未经核实，保持候选"))
                        break
                    }
                }
            }
        } else {
            caps.append(missing(field: "memory.swapusage.raw", model: model, build: build,
                                source: "sysctl:vm.swapusage（命令行）", now: now,
                                reason: "sysctl 退出码 \(swap.exitCode)：\(swap.stderr.trimmedHead())"))
        }
        return caps
    }

    // MARK: - GPU（IORegistry 加速器候选字段）

    private static func gpu(now: String, model: String, build: String) -> [Capability] {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AGXAcceleratorG17X"))
        guard service != IO_OBJECT_NULL else {
            return [Capability(field: "gpu.performanceStatistics", model: model, build: build,
                               source: "IORegistry:AGXAcceleratorG17X", rawType: "服务可见性",
                               value: nil, unit: nil, range: "全机", permission: "普通用户",
                               sampledAt: now, status: .unavailable,
                               reason: "IOServiceGetMatchingService 返回 IO_OBJECT_NULL；加速器服务未见，不循环重试")]
        }
        defer { IOObjectRelease(service) }
        var caps: [Capability] = []
        if let modelProp = IORegistryEntryCreateCFProperty(service, "model" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String {
            caps.append(fact(field: "gpu.model", model: model, build: build,
                             source: "IORegistry:AGXAcceleratorG17X:model", value: modelProp, now: now,
                             reason: "注册表属性直读；静态标识，非动态验证"))
        }
        if let coreCount = IORegistryEntryCreateCFProperty(service, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber {
            caps.append(reading(field: "gpu.coreCount", model: model, build: build,
                                source: "IORegistry:AGXAcceleratorG17X:gpu-core-count", rawType: "NSNumber",
                                value: coreCount.doubleValue, unit: "计数（GPU 核）", range: "单设备",
                                trusted: false, now: now,
                                reason: "静态拓扑候选；语义未经独立核实，不升级"))
        }
        guard let statsProp = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString,
                                                              kCFAllocatorDefault, 0)?.takeRetainedValue(),
              let stats = statsProp as? [String: Any] else {
            return caps + [Capability(field: "gpu.performanceStatistics", model: model, build: build,
                                      source: "IORegistry:AGXAcceleratorG17X:PerformanceStatistics", rawType: "属性缺失",
                                      value: nil, unit: nil, range: "全机", permission: "普通用户",
                                      sampledAt: now, status: .unavailable,
                                      reason: "PerformanceStatistics 属性不可读；不循环重试")]
        }
        // 候选字段：单位／时间窗／全机驻留语义未经核实，一律候选，不升级。
        let candidates: [(key: String, field: String, unit: String?, note: String)] = [
            ("Device Utilization %", "gpu.deviceUtilization", "%", "时间窗与全机语义未核实"),
            ("Renderer Utilization %", "gpu.rendererUtilization", "%", "时间窗与全机语义未核实"),
            ("Tiler Utilization %", "gpu.tilerUtilization", "%", "时间窗与全机语义未核实"),
            ("In use system memory", "gpu.inUseSystemMemory", "字节（未核实）", "全机驻留语义未核实"),
            ("Alloc system memory", "gpu.allocSystemMemory", "字节（未核实）", "分配语义，非实际驻留，单列不冒充"),
            ("In use system memory (driver)", "gpu.inUseSystemMemoryDriver", "字节（未核实）", "驱动口径未核实"),
        ]
        for candidate in candidates {
            guard let number = stats[candidate.key] as? NSNumber else {
                caps.append(missing(field: candidate.field, model: model, build: build,
                                    source: "IORegistry:AGXAcceleratorG17X:PerformanceStatistics", now: now,
                                    reason: "候选键「\(candidate.key)」不存在于本次快照"))
                continue
            }
            caps.append(reading(field: candidate.field, model: model, build: build,
                                source: "IORegistry:AGXAcceleratorG17X:PerformanceStatistics", rawType: "NSNumber",
                                value: number.doubleValue, unit: candidate.unit, range: "全机（未核实）",
                                trusted: false, now: now,
                                reason: "候选字段「\(candidate.key)」：\(candidate.note)；不得升级"))
        }
        return caps
    }

    // MARK: - SMC（端点可达性探测；温度与风扇无已核实读接口）

    private static func smc(now: String, model: String, build: String) -> [Capability] {
        // high-1：仅做端点枚举与打开后立即配对关闭；结构调用与候选选择器已全部删除。
        let attempts = SMCReadOnlyProbe.probeEndpoints()
        var caps: [Capability] = attempts.map { attempt in
            Capability(
                field: "smc.endpoint.\(attempt.name)", model: model, build: build,
                source: "IORegistry:SMC 端点枚举", rawType: "可见性／打开结果", value: nil,
                stringValue: nil, unit: nil, range: "端点", permission: "普通用户",
                sampledAt: now, status: smcEndpointStatus(attempt.outcome),
                reason: smcEndpointReason(attempt.outcome))
        }
        // 温度与风扇结论（high-1 验收）：无已核实读接口；不冒充零值，不声称「无风扇」。
        // 系统热状态另由 thermal.systemState 以系统级状态记录，不换算部件温度。
        caps.append(Capability(field: "temperature.smc", model: model, build: build,
                               source: "SMC:无已核实读接口", rawType: "探测结论", value: nil,
                               stringValue: nil, unit: nil, range: "部件点位（未确认）",
                               permission: "普通用户", sampledAt: now, status: .unavailable,
                               reason: "无已核实的只读读接口（候选私有 selector 与结构调用已全部删除，无默认或可选绕开）；温度点位未探测，不以零值或系统热状态冒充"))
        caps.append(Capability(field: "fan.smc", model: model, build: build,
                               source: "SMC:无已核实读接口", rawType: "探测结论", value: nil,
                               stringValue: nil, unit: nil, range: "风扇（未探测）",
                               permission: "普通用户", sampledAt: now, status: .unavailable,
                               reason: "无已核实的只读读接口（候选私有 selector 与结构调用已全部删除，无默认或可选绕开）；风扇数量与转速未探测，不冒充零转速，也不等同明确无风扇"))
        return caps
    }

    /// 端点结果 → 能力等级（medium-2：类型化 switch，不在理由字符串内匹配；实际码由理由保留）。
    static func smcEndpointStatus(_ outcome: SMCAttemptOutcome) -> CapabilityStatus {
        switch outcome {
        case .opened: return .candidate
        case .matchingEmpty, .serviceNotFound: return .unavailable
        case .permissionDenied: return .denied
        case .unsupported, .openFailed: return .failed
        }
    }

    /// 端点结果理由文本：保留实际错误码；仅供展示，不参与等级判定。
    static func smcEndpointReason(_ outcome: SMCAttemptOutcome) -> String {
        switch outcome {
        case .opened:
            return "IOServiceOpen 成功（KERN_SUCCESS）；打开后已立即配对关闭，未发任何方法调用。仅证明端点可达，读语义未核实，保持候选"
        case .matchingEmpty:
            return "IOServiceMatching 返回空；未尝试连接"
        case .serviceNotFound:
            return "注册表未见该名称（IO_OBJECT_NULL）；缺服务，未尝试连接"
        case .permissionDenied(let kr):
            return "IOServiceOpen 明确权限拒绝（kIOReturnNotPermitted 或 kIOReturnNotPrivileged）：=\(kr)；未发任何方法调用"
        case .unsupported(let kr):
            return "IOServiceOpen 不支持：kIOReturnUnsupported=\(kr)；不归类为权限拒绝"
        case .openFailed(let kr):
            return "IOServiceOpen 其他失败：kern_return=\(kr)；不归类为权限拒绝，未发任何方法调用"
        }
    }

    // MARK: - 系统热状态（公开 API，非部件温度）

    private static func thermal(now: String, model: String, build: String) -> Capability {
        let state = ProcessInfo.processInfo.thermalState.rawValue
        return reading(field: "thermal.systemState", model: model, build: build,
                       source: "ProcessInfo.thermalState", rawType: "枚举 rawValue（0...3）",
                       value: Double(state), unit: "状态码", range: "系统级", trusted: true, now: now,
                       reason: "公开 API，语义已文档化；系统级热状态，非部件温度，不换算摄氏度")
    }

    // MARK: - SMC 取证采样（任务 mac-health-0a-smc；--smc-forensics）
    //
    // 只读边界（SMCReadOnly 会话层强制）：selector 恒 2；子命令仅 5/8/9；
    // 键名枚举有界单遍（硬顶 4096、连续 64 次未命中即止；主控裁定 2026-12-28 突破简报 512 字面值）；
    // 元数据与取值仅对候选键执行，每键先元数据后取值；失败分类记录不混同；会话结束配对关闭。
    // 端序规范（主控裁定 2，stats blob dc9b81b8 原文 + 本机实证）：数据区整数（ui8/ui16/ui32/sp*）大端；
    // flt 原生小端加载；#KEY 大端=3613 与枚举数精确一致。
    // 证据定级：本层全部读数保持 candidate——键到部件映射未核实不命名部件，
    // 单位（°C／RPM）为类型与键名约定的候选，未独立核实不升级。

    /// 温度类名称提示：键名以 T/t 开头（常见温度键前缀均以 T 起；仅作筛选提示）。
    static func isTemperatureNameKey(_ key: String) -> Bool {
        guard let first = key.first else { return false }
        return first == "T" || first == "t"
    }

    /// 温度类取值筛选：名称提示（T/t 开头）且元数据类型为 flt 或 sp*（定点）。
    /// 仅作筛选提示，不作部件断言（如不得把 Tp09 直接叫「CPU 核心」）。
    static func isTemperatureHintKey(_ key: String, dataType: String) -> Bool {
        guard isTemperatureNameKey(key) else { return false }
        guard let type = smcDataType(for: dataType) else { return false }
        return type.isFloat || type.name.hasPrefix("sp")
    }

    /// 温度候选合理范围（°C；复审 mac-health-0a-smc medium-4）。
    /// 候选启发式：依据实现报告「268 条温度候选中 267 条落入 -50..150°C」的实证分析（唯一例外为
    /// TTPD 异常值 -306783232）；**非已核实规范**——仅用于标记范围异常（rangeAnomaly）并记入 failures，
    /// 不升级或降低任何读数，不作为有效性判据，超范围读数不丢弃、不改名部件。
    public static let smcTemperatureRange: ClosedRange<Double> = -50...150

    /// 温度范围异常判定（纯函数，可单测；复审 mac-health-0a-smc medium-4）。
    /// 解码温度值落在候选合理范围 smcTemperatureRange 之外返回 true（范围异常）；边界值 -50 与 150 在范围内。
    /// 超范围读数保持 candidate，仅标记并如实记录，不丢弃。
    public static func isTemperatureRangeAnomaly(_ value: Double) -> Bool {
        return !smcTemperatureRange.contains(value)
    }

    /// 枚举到的键记录（键名；类型/大小仅候选键有元数据——主控裁定：全量枚举仅键名）。
    public struct SMCKeyRecord: Codable, Sendable {
        public let key: String
        public let dataType: String?
        public let dataSize: UInt32?
    }

    /// 失败记录：分类与细节分开（键不存在／不支持／拒绝／其他失败不得混同）。
    public struct SMCFailureRecord: Codable, Sendable {
        public let key: String?
        public let operation: String
        public let classification: String
        public let detail: String
    }

    /// 单条取证读数：全部保持 candidate。
    public struct SMCForensicReading: Codable, Sendable {
        public let key: String
        public let dataType: String
        public let rawByteLength: Int
        public let decodedValue: Double?
        /// 范围异常标记（复审 mac-health-0a-smc medium-4）：温度读数超出候选合理范围
        /// smcTemperatureRange 为 true、范围内为 false；风扇读数无温度范围概念，为 nil。
        /// 超范围仅标记并记入 failures，读数保持 candidate，不丢弃。
        public let rangeAnomaly: Bool?
        public let unitCandidate: String?
        public let sampledAt: String
        public let status: String
        public let note: String
    }

    /// 一次 SMC 取证样本。
    public struct SMCForensicsSnapshot: Codable, Sendable {
        public let sampleIndex: Int
        public let takenAt: String
        /// 会话打开失败描述（nil 表示会话已建立）。
        public let sessionFailure: String?
        /// #KEY 原始 4 字节（hex，供复核）。
        public let keyCountRawHex: String?
        /// #KEY 大端解码值（stats 规范）。
        public let keyCountBigEndian: UInt32?
        public let keyCountFailure: String?
        /// #KEY 与枚举键数的交叉核对结论。
        public let keyCountCrossCheck: String?
        public let enumerationLimit: Int
        public let scannedIndices: Int
        public let enumeratedKeyCount: Int
        public let enumerationTruncated: Bool
        public let keys: [SMCKeyRecord]
        public let temperatureReads: [SMCForensicReading]
        public let fanCount: Double?
        public let fanCountFailure: String?
        public let fanReads: [SMCForensicReading]
        public let failures: [SMCFailureRecord]
        /// 边界与定级说明（随样本落盘，便于复核）。
        public let boundaryNote: String
    }

    /// FNum 风扇数解析状态（纯枚举；复审 mac-health-0a-smc medium-2(b)）。
    /// 区分成功／未枚举／元数据失败／类型未知／读取失败／解码失败；旧实现的合并 if-let
    /// 在「元数据成功但类型未知」时静默跳过、「元数据读失败」时 fanCountFailure 留空，均为静默缺陷。
    public enum SMCFanCountState: Sendable {
        /// 枚举结果中无 FNum 键。
        case notEnumerated
        /// 元数据读失败（keyInfo 失败已由调用方另行记入 failures）。
        case metadataFailed
        /// 元数据成功但类型码不在已知表（携带原始类型码文本）。
        case unknownType(String)
        /// 取值失败（携带失败分类与细节；分类来自 classifyFailure(result.outcome)）。
        case readFailed(String, String)
        /// 解码失败（携带细节）。
        case decodeFailed(String)
        /// 成功读到风扇数。
        case success(Double)
    }

    /// FNum 风扇数解析结果（纯函数产物；复审 mac-health-0a-smc medium-2(b)）。
    public struct SMCFanCountResolution: Sendable {
        /// 风扇数（未成功读到为 nil）。
        public let fanCount: Double?
        /// 失败原因（成功为 nil）；每个失败状态都必须给出非空原因，不得静默。
        public let fanCountFailure: String?
        /// 需追加的 failures 记录分类（nil 表示无需追加：元数据失败已由 keyInfo 记录，不重复）。
        public let recordClassification: String?
        /// 需追加的 failures 记录细节。
        public let recordDetail: String?
    }

    /// FNum 风扇数解析（纯函数，可单测；复审 mac-health-0a-smc medium-2(b)）。
    /// 每个失败状态都给出明确原因与（除元数据失败已由 keyInfo 记录外）failures 记录，
    /// 消除旧实现「类型未知静默跳过」「元数据失败原因留空」两处静默分支。
    public static func resolveFanCount(_ state: SMCFanCountState) -> SMCFanCountResolution {
        switch state {
        case .success(let value):
            return SMCFanCountResolution(fanCount: value, fanCountFailure: nil,
                                         recordClassification: nil, recordDetail: nil)
        case .notEnumerated:
            let reason = "枚举结果中无 FNum 键"
            return SMCFanCountResolution(fanCount: nil, fanCountFailure: reason,
                                         recordClassification: "notEnumerated", recordDetail: reason)
        case .metadataFailed:
            // 元数据读失败：fanCountFailure 必须给出原因（旧实现留空）；
            // keyInfo 失败已由调用方记录，此处不重复追加。
            return SMCFanCountResolution(fanCount: nil,
                                         fanCountFailure: "FNum 元数据读取失败，风扇数未知（详见 failures 的 keyInfo 记录）",
                                         recordClassification: nil, recordDetail: nil)
        case .unknownType(let dataType):
            // 元数据成功但类型未知：不得静默（旧实现合并 if-let 直接跳过）。
            let reason = "FNum 元数据类型码「\(dataType)」不在已知表，无法解码，不猜测"
            return SMCFanCountResolution(fanCount: nil, fanCountFailure: reason,
                                         recordClassification: "unknownType", recordDetail: reason)
        case .readFailed(let classification, let detail):
            let reason = detail.isEmpty ? "FNum 读取失败" : "FNum 读取失败：\(detail)"
            return SMCFanCountResolution(fanCount: nil, fanCountFailure: reason,
                                         recordClassification: classification, recordDetail: reason)
        case .decodeFailed(let detail):
            let reason = detail.isEmpty ? "FNum 解码失败" : "FNum 解码失败：\(detail)"
            return SMCFanCountResolution(fanCount: nil, fanCountFailure: reason,
                                         recordClassification: "decodeFailed", recordDetail: reason)
        }
    }

    /// SMC 取证采样：#KEY 交叉核对 + 键名全量有界扫描 + 候选键（温度类提示／风扇类）元数据与取值。
    /// 候选键每键先元数据后取值；失败分类记录，不循环重试。
    public static func smcForensics(sampleIndex: Int) -> SMCForensicsSnapshot {
        let now = timestamp()
        let boundary = "只读硬边界：selector=2、子命令仅 5/8/9、键名枚举有界单遍（硬顶 4096、连续 64 次未命中即止；主控裁定 2026-12-28）、候选键先元数据后取值、会话配对关闭；端序：数据区整数大端、flt 原生小端（stats 规范+本机实证）；全部读数保持 candidate，键到部件映射未核实不命名部件；不记录序列号"
        do {
            let session = try SMCReadOnlySession()
            var failures: [SMCFailureRecord] = []
            // #KEY（stats 规范大端解码；原始字节随样本落盘供复核）。
            let countResult = session.keyCount()
            let keyCountRawHex = countResult.rawBytes.isEmpty
                ? nil
                : countResult.rawBytes.map { String(format: "%02x", $0) }.joined()
            // 键名全量扫描（有界单遍、无重试）。
            let scan = session.scanKeyNames()
            for failure in scan.failures {
                failures.append(SMCFailureRecord(key: nil, operation: "scanKeyNames",
                                                 classification: failure.classification, detail: failure.detail))
            }
            let names = scan.names
            let crossCheck: String?
            if countResult.isSuccess {
                crossCheck = countResult.count == UInt32(names.count)
                    ? "#KEY 大端 \(countResult.count) == 枚举键数 \(names.count)，一致"
                    : "#KEY 大端 \(countResult.count) != 枚举键数 \(names.count)，不一致如实记录"
            } else {
                crossCheck = nil
            }
            // 候选键元数据缓存（仅候选键取元数据；每键先元数据后取值）。
            var metadata: [String: SMCKeyInfo] = [:]
            func metadataFor(_ key: String) -> SMCKeyInfo? {
                if let cached = metadata[key] { return cached }
                let (info, outcome, failure) = session.keyInfo(for: key)
                if let info { metadata[key] = info }
                if info == nil {
                    failures.append(SMCFailureRecord(key: key, operation: "keyInfo",
                                                     classification: classifyFailure(outcome),
                                                     detail: failure ?? "未知失败"))
                }
                return info
            }
            // 温度类：T/t 名称提示 → 元数据 → flt/sp* 类型确认 → 取值。
            var temperatureReads: [SMCForensicReading] = []
            for name in names where isTemperatureNameKey(name) {
                guard let info = metadataFor(name) else { continue }
                guard isTemperatureHintKey(name, dataType: info.dataType) else { continue }
                guard let type = smcDataType(for: info.dataType) else {
                    failures.append(SMCFailureRecord(key: name, operation: "temperatureRead",
                                                     classification: "unknownType",
                                                     detail: "类型码「\(info.dataType)」不在已知表，不解码不猜测"))
                    continue
                }
                let result = session.readKeyValue(key: name, dataSize: Int(info.dataSize))
                guard result.outcome == .success else {
                    failures.append(SMCFailureRecord(key: name, operation: "temperatureRead",
                                                     classification: classifyFailure(result.outcome),
                                                     detail: result.failure ?? "未知失败"))
                    continue
                }
                guard let value = smcDecodeValue(type, result.bytes) else {
                    failures.append(SMCFailureRecord(key: name, operation: "temperatureRead",
                                                     classification: "decodeFailed",
                                                     detail: "类型「\(info.dataType)」字节 \(result.bytes.count) 解码失败"))
                    continue
                }
                // 范围异常判定（复审 mac-health-0a-smc medium-4）：超范围读数保持 candidate，
                // 但加 rangeAnomaly 标记并记入 failures（键名、原始值、原因）；不丢弃、不改名部件。
                let rangeAnomaly = isTemperatureRangeAnomaly(value)
                if rangeAnomaly {
                    let lower = smcTemperatureRange.lowerBound
                    let upper = smcTemperatureRange.upperBound
                    failures.append(SMCFailureRecord(key: name, operation: "temperatureRead",
                                                      classification: "rangeAnomaly",
                                                      detail: "解码温度 \(value) 超出候选合理范围 \(lower)...\(upper)°C（候选启发式，非已核实规范）；保持 candidate，不丢弃"))
                }
                temperatureReads.append(SMCForensicReading(
                    key: name, dataType: info.dataType, rawByteLength: result.bytes.count,
                    decodedValue: value, rangeAnomaly: rangeAnomaly,
                    unitCandidate: "°C（候选，单位未核实）", sampledAt: now, status: "candidate",
                    note: "筛选提示命中（T/t 前缀且 flt/sp* 类型）；端序：flt 原生小端／sp* 大端（stats 规范）；键到部件映射未核实，不命名部件；保持候选"))
            }
            // 风扇类：FNum 数量 → F<i>Ac 实际转速（i 为十进制索引，两来源一致）。
            // FNum 解析经纯函数 resolveFanCount（复审 medium-2(b)）：每个失败状态都给出
            // 明确的 fanCountFailure 与 failures 记录，消除旧实现「元数据成功但类型未知」
            // 与「元数据读失败」的静默分支。
            var fanCount: Double? = nil
            var fanCountFailure: String? = nil
            let fanCountState: SMCFanCountState
            if !names.contains("FNum") {
                fanCountState = .notEnumerated
            } else if let info = metadataFor("FNum") {
                if let type = smcDataType(for: info.dataType) {
                    let result = session.readKeyValue(key: "FNum", dataSize: Int(info.dataSize))
                    if result.outcome == .success {
                        if let value = smcDecodeValue(type, result.bytes) {
                            fanCountState = .success(value)
                        } else {
                            fanCountState = .decodeFailed("类型「\(info.dataType)」字节 \(result.bytes.count) 解码失败")
                        }
                    } else {
                        fanCountState = .readFailed(classifyFailure(result.outcome), result.failure ?? "未知失败")
                    }
                } else {
                    // 元数据成功但类型未知：不得静默（复审 medium-2(b)）。
                    fanCountState = .unknownType(info.dataType)
                }
            } else {
                // 元数据读失败：fanCountFailure 须给出原因（复审 medium-2(b)；metadataFor 已记 keyInfo 失败）。
                fanCountState = .metadataFailed
            }
            let fanCountResolution = resolveFanCount(fanCountState)
            fanCount = fanCountResolution.fanCount
            fanCountFailure = fanCountResolution.fanCountFailure
            if let classification = fanCountResolution.recordClassification, let detail = fanCountResolution.recordDetail {
                failures.append(SMCFailureRecord(key: "FNum", operation: "fanCount",
                                                 classification: classification, detail: detail))
            }
            var fanReads: [SMCForensicReading] = []
            if let count = fanCount {
                guard count >= 0, count <= 32 else {
                    failures.append(SMCFailureRecord(key: "FNum", operation: "fanRead",
                                                     classification: "rangeAnomaly",
                                                     detail: "风扇数量 \(count) 不在 0...32，超出只读取证上限，不读取 F<i>Ac"))
                    return SMCForensicsSnapshot(
                        sampleIndex: sampleIndex, takenAt: now, sessionFailure: nil,
                        keyCountRawHex: keyCountRawHex, keyCountBigEndian: countResult.isSuccess ? countResult.count : nil,
                        keyCountFailure: countResult.failure, keyCountCrossCheck: crossCheck,
                        enumerationLimit: scan.limit, scannedIndices: scan.scannedIndices,
                        enumeratedKeyCount: names.count, enumerationTruncated: scan.truncated,
                        keys: keyRecords(names: names, metadata: metadata),
                        temperatureReads: temperatureReads,
                        fanCount: fanCount, fanCountFailure: fanCountFailure, fanReads: fanReads,
                        failures: failures, boundaryNote: boundary)
                }
                for index in 0..<Int(count) {
                    let fanKey = "F\(index)Ac"
                    guard names.contains(fanKey) else {
                        failures.append(SMCFailureRecord(key: fanKey, operation: "fanRead",
                                                         classification: "notEnumerated", detail: "枚举结果中无该键"))
                        continue
                    }
                    guard let info = metadataFor(fanKey) else { continue }
                    guard let type = smcDataType(for: info.dataType) else {
                        failures.append(SMCFailureRecord(key: fanKey, operation: "fanRead",
                                                         classification: "unknownType",
                                                         detail: "类型码「\(info.dataType)」不在已知表，不解码不猜测"))
                        continue
                    }
                    let result = session.readKeyValue(key: fanKey, dataSize: Int(info.dataSize))
                    guard result.outcome == .success else {
                        failures.append(SMCFailureRecord(key: fanKey, operation: "fanRead",
                                                         classification: classifyFailure(result.outcome),
                                                         detail: result.failure ?? "未知失败"))
                        continue
                    }
                    guard let value = smcDecodeValue(type, result.bytes) else {
                        failures.append(SMCFailureRecord(key: fanKey, operation: "fanRead",
                                                         classification: "decodeFailed",
                                                         detail: "类型「\(info.dataType)」字节 \(result.bytes.count) 解码失败"))
                        continue
                    }
                    fanReads.append(SMCForensicReading(
                        key: fanKey, dataType: info.dataType, rawByteLength: result.bytes.count,
                        decodedValue: value, rangeAnomaly: nil,
                        unitCandidate: "RPM（候选，未核实）", sampledAt: now, status: "candidate",
                        note: "风扇实际转速键（F<i>Ac，两来源一致）；端序：整数大端／flt 原生小端（stats 规范）；RPM 单位与全机语义未核实，保持候选"))
                }
            }
            return SMCForensicsSnapshot(
                sampleIndex: sampleIndex, takenAt: now, sessionFailure: nil,
                keyCountRawHex: keyCountRawHex, keyCountBigEndian: countResult.isSuccess ? countResult.count : nil,
                keyCountFailure: countResult.failure, keyCountCrossCheck: crossCheck,
                enumerationLimit: scan.limit, scannedIndices: scan.scannedIndices,
                enumeratedKeyCount: names.count, enumerationTruncated: scan.truncated,
                keys: keyRecords(names: names, metadata: metadata),
                temperatureReads: temperatureReads,
                fanCount: fanCount, fanCountFailure: fanCountFailure, fanReads: fanReads,
                failures: failures, boundaryNote: boundary)
        } catch let error as SMCReadOnlySession.OpenError {
            // 类型化分流（复审 medium-2(a)）：sessionOpen 失败记录的 classification 用分流后字符串，
            // 不再统一 openFailed；实际错误码保留在 detail。
            let description: String
            let classification: String
            switch error {
            case .matchingEmpty:
                description = "IOServiceMatching 返回空"
                classification = "matchingEmpty"
            case .serviceNotFound:
                description = "注册表未见 AppleSMC"
                classification = "serviceNotFound"
            case .permissionDenied(let kr):
                description = "IOServiceOpen 明确权限拒绝（kIOReturnNotPermitted 或 kIOReturnNotPrivileged）：\(kr)"
                classification = SMCOpenFailureCategory.permissionDenied.rawValue
            case .unsupported(let kr):
                description = "IOServiceOpen 不支持：kIOReturnUnsupported=\(kr)"
                classification = SMCOpenFailureCategory.unsupported.rawValue
            case .openFailed(let kr):
                description = "IOServiceOpen 其他失败：\(kr)"
                classification = SMCOpenFailureCategory.openFailed.rawValue
            }
            return SMCForensicsSnapshot(
                sampleIndex: sampleIndex, takenAt: now, sessionFailure: description,
                keyCountRawHex: nil, keyCountBigEndian: nil, keyCountFailure: "会话未建立", keyCountCrossCheck: nil,
                enumerationLimit: SMCReadOnlySession.defaultEnumerationLimit, scannedIndices: 0,
                enumeratedKeyCount: 0, enumerationTruncated: false,
                keys: [], temperatureReads: [], fanCount: nil, fanCountFailure: "会话未建立",
                fanReads: [], failures: [SMCFailureRecord(key: nil, operation: "sessionOpen", classification: classification, detail: description)],
                boundaryNote: boundary)
        } catch {
            return SMCForensicsSnapshot(
                sampleIndex: sampleIndex, takenAt: now, sessionFailure: "会话异常：\(error)",
                keyCountRawHex: nil, keyCountBigEndian: nil, keyCountFailure: "会话未建立", keyCountCrossCheck: nil,
                enumerationLimit: SMCReadOnlySession.defaultEnumerationLimit, scannedIndices: 0,
                enumeratedKeyCount: 0, enumerationTruncated: false,
                keys: [], temperatureReads: [], fanCount: nil, fanCountFailure: "会话未建立",
                fanReads: [], failures: [SMCFailureRecord(key: nil, operation: "sessionOpen", classification: "openFailed", detail: "\(error)")],
                boundaryNote: boundary)
        }
    }

    /// 键记录清单：全量键名；候选键附元数据（类型/大小），其余为 null。
    private static func keyRecords(names: [String], metadata: [String: SMCKeyInfo]) -> [SMCKeyRecord] {
        names.map { name in
            if let info = metadata[name] {
                return SMCKeyRecord(key: name, dataType: info.dataType, dataSize: info.dataSize)
            }
            return SMCKeyRecord(key: name, dataType: nil, dataSize: nil)
        }
    }

    /// 失败分类字符串（与 SMCReadOutcome 类型化分支一一对应；不混同）。
    /// 复审 mac-health-0a-smc-fix2 medium-1：补 permissionDenied／unsupported 分支映射，
    /// 与 callFailed 不混同；既有分支字符串不变。
    static func classifyFailure(_ outcome: SMCReadOutcome) -> String {
        switch outcome {
        case .success: return "success"
        case .keyUnavailable: return "keyUnavailable"
        case .smcError: return "smcError"
        case .permissionDenied: return "permissionDenied"
        case .unsupported: return "unsupported"
        case .callFailed: return "callFailed"
        }
    }

    // MARK: - Mach 主机发送权生命周期（medium-3）

    /// 在闭包内一次持有主机发送权，并在出口配对释放。
    /// mach_host_self() 返回自持发送权，调用方必须 mach_port_deallocate 释放；
    /// 不得将 mach_task_self_ 的特殊所有权规则套用于它。CPU 与内存共享同一引用。
    static func withHostPort<T>(_ body: (mach_port_t) throws -> T) rethrows -> T {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        return try body(host)
    }

    /// 查询主机端口当前发送权引用数（公开 Mach API；供生命周期回归测试）。
    /// 查询失败返回 nil；调用方不得把 nil 当作零。
    static func hostPortSendRefCount() -> natural_t? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var refs: natural_t = 0
        let kr = mach_port_get_refs(mach_task_self_, host, MACH_PORT_RIGHT_SEND, &refs)
        guard kr == KERN_SUCCESS else { return nil }
        return refs
    }

    // MARK: - 记录构造辅助

    /// 数值读数：通过 verified 门槛记为已验证，否则降为候选并说明原因。
    private static func reading(field: String, model: String, build: String, source: String, rawType: String,
                                value: Double?, unit: String?, range: String?, trusted: Bool,
                                now: String, reason: String) -> Capability {
        let ok = verified(value: value, unit: unit, trusted: trusted)
        return Capability(field: field, model: model, build: build, source: source, rawType: rawType,
                          value: value, unit: unit, range: range, permission: "普通用户",
                          sampledAt: now, status: ok ? .verified : .candidate, reason: reason)
    }

    /// 字符串事实（medium-1）：保存实际原值并标注 rawType 字符串事实。
    /// nil 或空字符串视为无值：记 unavailable，不得 verified，不保存回退字符串。
    static func fact(field: String, model: String, build: String, source: String,
                     value: String?, now: String, reason: String) -> Capability {
        if let value, !value.isEmpty {
            return Capability(field: field, model: model, build: build, source: source,
                              rawType: "String（事实）", value: nil, stringValue: value,
                              unit: nil, range: nil, permission: "普通用户",
                              sampledAt: now, status: .verified, reason: reason)
        }
        return Capability(field: field, model: model, build: build, source: source,
                          rawType: "String（事实）", value: nil, stringValue: nil,
                          unit: nil, range: nil, permission: "普通用户",
                          sampledAt: now, status: .unavailable,
                          reason: "直读失败或空值，无值可记；不以回退字符串冒充已验证")
    }

    /// 负面记录：不可用／读取失败，附实际原因。
    private static func missing(field: String, model: String, build: String, source: String,
                                now: String, reason: String) -> Capability {
        return Capability(field: field, model: model, build: build, source: source, rawType: "无值",
                          value: nil, unit: nil, range: nil, permission: "普通用户",
                          sampledAt: now, status: .unavailable, reason: reason)
    }

    // MARK: - 系统辅助

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        return formatter.string(from: Date())
    }

    private static func sysctlString(_ name: String) -> String? {
        guard let bytes = sysctlBytes(name) else { return nil }
        let text = String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
        return text.isEmpty ? nil : text
    }

    private static func sysctlInt(_ name: String) -> Int64? {
        guard let bytes = sysctlBytes(name), !bytes.isEmpty else { return nil }
        var value: UInt64 = 0
        for (index, byte) in bytes.prefix(8).enumerated() {
            value |= UInt64(byte) << (8 * index)
        }
        return Int64(clamping: value)
    }

    private static func sysctlBytes(_ name: String) -> [UInt8]? {
        var size = 0
        let probe = name.withCString { cName in sysctlbyname(cName, nil, &size, nil, 0) }
        guard probe == 0, size > 0, size <= 4096 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        let result = name.withCString { cName in
            buffer.withUnsafeMutableBufferPointer { pointer in
                sysctlbyname(cName, pointer.baseAddress, &size, nil, 0)
            }
        }
        guard result == 0 else { return nil }
        return buffer
    }

    private static func swVersionProduct() -> String? {
        let result = runProcess("/usr/bin/sw_vers", [])
        guard result.exitCode == 0 else { return nil }
        return parseSwVers(result.stdout, key: "ProductVersion")
    }

    private static func swVersionBuild() -> String? {
        let result = runProcess("/usr/bin/sw_vers", [])
        guard result.exitCode == 0 else { return nil }
        return parseSwVers(result.stdout, key: "BuildVersion")
    }

    private static func parseSwVers(_ output: String, key: String) -> String? {
        for line in output.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let label = String(line[line.startIndex..<colon]).trimmingCharacters(in: .whitespaces)
            if label == key {
                return String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private struct ProcessResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private static func runProcess(_ executable: String, _ arguments: [String]) -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        do {
            try process.run()
        } catch {
            return ProcessResult(exitCode: -1, stdout: "", stderr: "启动失败: \(error.localizedDescription)")
        }
        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return ProcessResult(
            exitCode: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }
}

private extension String {
    /// 取首个非空行（用于版本与路径输出）。
    func trimmedHead() -> String {
        for line in split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { return trimmed }
        }
        return ""
    }
}
