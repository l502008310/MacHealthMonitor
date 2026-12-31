import Foundation
import Darwin
import IOKit

// 核心拓扑与性能层级（任务 mac-health-2A；设计 §2.2「核心分组的硬条件」）。
// 硬条件落实：
// 1. 先取性能层级名与核数（hw.perflevel*）——readPerfLevels，属已验证静态事实。
// 2. 再通过可核实的拓扑关联逐核样本——resolveTopology 校验候选关联是否
//    「覆盖全部逻辑核、无重复且与层级数量一致」；只有满足才接受逐核归组。
// 3. 无法映射仍显示总量、无组别逐核值及组核数，分组利用率写明「映射未验证」；
//    严禁按前 N 核或数量比例猜测（productionTopologyAssociation 在本机返回未验证）。
// 0A 证据（Documentation/硬件能力清单.md）：设备树 CPU 节点编号与 Mach 逻辑核顺序的
// 对应关系未验证，sysctl 亦不提供各层级逻辑核编号列表；故本机无可核实关联来源。

// MARK: - 性能层级

/// 性能层级（设计 §2.2 硬条件第一步）：名称与逻辑核数。
/// 名称与核数来自 sysctl hw.perflevel*.name / .logicalcpu，属已验证静态事实；
/// 它们不证明逻辑核编号顺序（设计 §1、§2.2）。
public struct PerfLevel: Sendable, Equatable {
    public let name: String
    public let logicalCoreCount: Int

    public init(name: String, logicalCoreCount: Int) {
        self.name = name
        self.logicalCoreCount = logicalCoreCount
    }
}

// MARK: - 拓扑关联结果

/// 拓扑关联结果（设计 §2.2 硬条件）。
public enum TopologyAssociation: Sendable {
    /// 可核实关联成立：coreToLevel[i] 为逻辑核 i 所属的层级索引。
    /// 仅在「覆盖全部逻辑核、无重复且与层级数量一致」时产生（resolveTopology 校验）。
    case mapped(coreToLevel: [Int])
    /// 映射未验证：只能显示总量、无组别逐核值及组核数；
    /// 分组利用率必须写明「映射未验证」。严禁按前 N 核或数量比例猜测。
    case unverified(reason: String)
}

// MARK: - 硬条件校验（纯函数，可测试）

/// 校验候选关联是否满足核心分组硬条件（设计 §2.2）。
/// - Parameters:
///   - levelCounts: 各性能层级的逻辑核数（来自 readPerfLevels，层级声明）。
///   - levelCoreIndices: 候选关联——每个层级所属的逻辑核索引列表；nil 表示无可核实来源。
///   - logicalCoreCount: 逻辑核总数。
/// - Returns: 满足全部硬条件时 .mapped(coreToLevel)；否则 .unverified(reason)。
///
/// 硬条件（缺一即拒绝，不猜测）：
/// 1. 候选层级数与层级声明一致；
/// 2. 关联中的核索引均在 0..<logicalCoreCount 范围内；
/// 3. 无重复核（同一逻辑核不得出现在多个层级或同层级重复）；
/// 4. 覆盖全部逻辑核（缺核即拒绝）；
/// 5. 各层级核数与层级声明一致（计数不匹配即拒绝）。
public func resolveTopology(levelCounts: [Int], levelCoreIndices: [[Int]]?,
                            logicalCoreCount: Int) -> TopologyAssociation {
    guard let levelCoreIndices else {
        return .unverified(reason: "无可核实的逻辑核→性能层级拓扑关联来源")
    }
    guard levelCoreIndices.count == levelCounts.count else {
        return .unverified(reason: "候选关联层级数（\(levelCoreIndices.count)）与性能层级数（\(levelCounts.count)）不一致")
    }
    guard logicalCoreCount > 0 else {
        return .unverified(reason: "逻辑核总数非正（\(logicalCoreCount)），无法校验覆盖")
    }
    // 校验核索引范围、无重复，并统计各层级核数。
    var seen = Set<Int>()
    var perLevelCount = Array(repeating: 0, count: levelCounts.count)
    for (level, indices) in levelCoreIndices.enumerated() {
        for core in indices {
            guard core >= 0, core < logicalCoreCount else {
                return .unverified(reason: "候选关联含越界逻辑核索引 \(core)（应在 0..<\(logicalCoreCount)）")
            }
            guard !seen.contains(core) else {
                return .unverified(reason: "候选关联含重复逻辑核 \(core)")
            }
            seen.insert(core)
            perLevelCount[level] += 1
        }
    }
    // 覆盖全部逻辑核：缺核即拒绝。
    guard seen.count == logicalCoreCount else {
        return .unverified(reason: "候选关联未覆盖全部逻辑核：覆盖 \(seen.count)/\(logicalCoreCount)（存在缺核）")
    }
    // 与层级数量一致：计数不匹配即拒绝。
    guard perLevelCount == levelCounts else {
        return .unverified(reason: "各层级核数（\(perLevelCount)）与性能层级声明（\(levelCounts)）不一致")
    }
    // 全部硬条件满足：构造逐核→层级映射。
    var coreToLevel = Array(repeating: -1, count: logicalCoreCount)
    for (level, indices) in levelCoreIndices.enumerated() {
        for core in indices { coreToLevel[core] = level }
    }
    return .mapped(coreToLevel: coreToLevel)
}

// MARK: - 生产拓扑关联

// MARK: - UI-16 设备树拓扑核实（紧凑面板分组利用率的可核实关联来源）
//
// 0A 曾判定「设备树 CPU 节点编号与 Mach 逻辑核顺序的对应关系未验证」，故旧路径
// productionTopologyAssociation 恒返回映射未验证（详情显示零改动）。UI-16 经本机
// 只读探针（tmp/ui16-probe-*）实证：IORegistry 路径「IODeviceTree:/cpus」下各 cpu
// 节点带 logical-cpu-id 与 cluster-type 属性；本机 M5 Pro 实测 M 集群＝逻辑 ID 0–9
// （10 核）、P 集群＝逻辑 ID 10–14（5 核），与 sysctl hw.perflevel0=Super/5、
// hw.perflevel1=Performance/10 按「唯一数量＋完整逻辑 ID」唯一对应（P≠Performance，
// 核数不同）。本节不改变旧路径语义：仅向紧凑面板（新稳定标识 cpu.level.util.*）
// 提供候选关联，且必须经 resolveTopology 全部硬条件校验才生效；任一条件不满足
// 回退映射未验证（紧凑面板回退总使用率），不按顺序猜。

/// 设备树 CPU 集群（cluster-type 相同的逻辑核分组）：clusterType 为设备树
/// cluster-type 原文（去 NUL）；logicalCpuIDs 为该集群 logical-cpu-id 升序列表。
public struct DeviceTreeCluster: Sendable, Equatable {
    public let clusterType: String
    public let logicalCpuIDs: [Int]

    public init(clusterType: String, logicalCpuIDs: [Int]) {
        self.clusterType = clusterType
        self.logicalCpuIDs = logicalCpuIDs
    }
}

/// 读取 IORegistry 设备树「IODeviceTree:/cpus」下各 cpu 节点的 logical-cpu-id 与
/// cluster-type，按 cluster-type 聚簇（逻辑 ID 升序）。只读，无写入路径。
/// - 任一 cpu 节点缺任一属性、或无子节点：返回 nil（不猜、不部分采信）；
/// - 句柄生命周期：先收集子节点句柄、再逐个读取并即时释放（避免迭代器与释放
///   交叉导致的悬空句柄，本机探针实证）；返回前全部释放。
public func readDeviceTreeCpuClusters() -> [DeviceTreeCluster]? {
    let root = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
    guard root != 0 else { return nil }
    defer { IOObjectRelease(root) }
    var iterator: io_iterator_t = 0
    guard IORegistryEntryGetChildIterator(root, "IODeviceTree", &iterator) == KERN_SUCCESS else {
        return nil
    }
    defer { IOObjectRelease(iterator) }
    var handles: [io_registry_entry_t] = []
    var child = IOIteratorNext(iterator)
    while child != 0 {
        handles.append(child)
        child = IOIteratorNext(iterator)
    }
    guard !handles.isEmpty else { return nil }
    var grouped: [String: [Int]] = [:]
    for handle in handles {
        defer { IOObjectRelease(handle) }
        guard let idProperty = IORegistryEntryCreateCFProperty(
            handle, "logical-cpu-id" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue(),
            let idNumber = idProperty as? NSNumber,
            let clusterProperty = IORegistryEntryCreateCFProperty(
                handle, "cluster-type" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue(),
            let clusterData = clusterProperty as? Data else {
            return nil
        }
        let cpuID = idNumber.intValue
        guard cpuID >= 0 else { return nil }
        let clusterType = String(decoding: clusterData.prefix(while: { $0 != 0 }), as: UTF8.self)
        guard !clusterType.isEmpty else { return nil }
        grouped[clusterType, default: []].append(cpuID)
    }
    return grouped.map { DeviceTreeCluster(clusterType: $0.key, logicalCpuIDs: $0.value.sorted()) }
        .sorted { $0.clusterType < $1.clusterType }
}

/// 按「唯一数量」把设备树集群唯一匹配到性能层级声明，产出候选关联（各层级逻辑核
/// 索引升序）。可核实硬条件（缺一即 nil，不猜）：
/// 1. 集群数与层级数一致；
/// 2. 每个层级核数恰有一个未使用的同数量集群（数量歧义即拒绝——本机 P=5 核不得
///    被当作 Performance=10 核，故不按顺序／名称字母猜）；
/// 3. 全部集群被恰一次使用（数量互异时由条件 2 保证双射）。
/// 覆盖／重复／范围校验交 resolveTopology（完整逻辑 ID 校验）。
public func matchDeviceTreeClustersToLevelIndices(
    clusters: [DeviceTreeCluster], levelCounts: [Int]
) -> [[Int]]? {
    guard !levelCounts.isEmpty, clusters.count == levelCounts.count else { return nil }
    var used = Set<String>()
    var candidate: [[Int]] = []
    for levelCount in levelCounts {
        let matches = clusters.filter { !$0.logicalCpuIDs.isEmpty
            && !used.contains($0.clusterType)
            && $0.logicalCpuIDs.count == levelCount }
        guard matches.count == 1, let only = matches.first else { return nil }
        used.insert(only.clusterType)
        candidate.append(only.logicalCpuIDs)
    }
    guard used.count == clusters.count else { return nil }
    return candidate
}

/// 紧凑面板拓扑关联：设备树集群候选＋resolveTopology 硬条件校验（覆盖全部逻辑核、
/// 无重复、索引在界内、各层级核数与声明一致）。任一环节不可核实返回映射未验证；
/// 调用方（紧凑面板）据此回退总使用率，不猜百分比。
public func compactCpuTopologyAssociation(levels: [PerfLevel],
                                          logicalCoreCount: Int) -> TopologyAssociation {
    let levelCounts = levels.map { $0.logicalCoreCount }
    guard let clusters = readDeviceTreeCpuClusters() else {
        return .unverified(reason: "IOKit IODeviceTree:/cpus 不可读（无设备树拓扑来源）")
    }
    let candidate = matchDeviceTreeClustersToLevelIndices(clusters: clusters,
                                                          levelCounts: levelCounts)
    return resolveTopology(levelCounts: levelCounts, levelCoreIndices: candidate,
                           logicalCoreCount: logicalCoreCount)
}

/// 生产拓扑关联：读取性能层级与逻辑核数后，尝试建立可核实的逻辑核→层级关联。
///
/// 截至 0A（2026-12-28，Documentation/硬件能力清单.md）：未见可证实设备树 CPU 节点编号
/// 与 Mach 逻辑核顺序对应的字段，sysctl 也不提供各层级逻辑核编号列表，因此本机没有
/// 可核实关联来源，本函数返回「映射未验证」。严禁按前 N 核或数量比例猜测。
/// 若未来出现可核实关联来源，应在此接入候选并交 resolveTopology 做硬条件校验。
///
/// - Parameters:
///   - levels: 已读取的性能层级（readPerfLevels）。
///   - logicalCoreCount: 逻辑核总数（readLogicalCoreCount）。
public func productionTopologyAssociation(levels: [PerfLevel], logicalCoreCount: Int) -> TopologyAssociation {
    // 候选关联来源：本机无可核实来源（0A 证据），传 nil → resolveTopology 返回映射未验证。
    let candidate: [[Int]]? = nil
    let levelCounts = levels.map { $0.logicalCoreCount }
    return resolveTopology(levelCounts: levelCounts, levelCoreIndices: candidate,
                           logicalCoreCount: logicalCoreCount)
}

// MARK: - sysctl 只读（性能层级名与核数）

/// 读取性能层级名与逻辑核数（hw.nperflevels / hw.perflevel*.name / .logicalcpu）。
/// 任一层级名称或核数不可读即返回 nil（不伪造）。只读静态事实，不猜核号顺序。
public func readPerfLevels() -> [PerfLevel]? {
    guard let levelCount = sysctlInt64("hw.nperflevels"), levelCount > 0, levelCount <= 8 else {
        return nil
    }
    var levels: [PerfLevel] = []
    levels.reserveCapacity(Int(levelCount))
    for index in 0..<Int(levelCount) {
        guard let name = sysctlString("hw.perflevel\(index).name"), !name.isEmpty else {
            return nil
        }
        guard let cores = sysctlInt64("hw.perflevel\(index).logicalcpu"), cores > 0 else {
            return nil
        }
        levels.append(PerfLevel(name: name, logicalCoreCount: Int(cores)))
    }
    return levels
}

/// 读取逻辑核总数（hw.logicalcpu）。不可读返回 nil。
public func readLogicalCoreCount() -> Int? {
    guard let cores = sysctlInt64("hw.logicalcpu"), cores > 0 else { return nil }
    return Int(cores)
}

// MARK: - sysctl 底层只读辅助（模块内共用；只读，无写入路径）

/// 以 sysctlbyname 读取原始字节。失败或超限返回 nil。只读，无写入路径。
func sysctlRawBytes(_ name: String) -> [UInt8]? {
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

/// 读取 sysctl 整数值（小端，前 8 字节）。不可读返回 nil。
func sysctlInt64(_ name: String) -> Int64? {
    guard let bytes = sysctlRawBytes(name), !bytes.isEmpty else { return nil }
    var value: UInt64 = 0
    for (index, byte) in bytes.prefix(8).enumerated() {
        value |= UInt64(byte) << (8 * index)
    }
    return Int64(clamping: value)
}

/// 读取 sysctl 字符串值（NUL 截断）。空值或不可读返回 nil。
func sysctlString(_ name: String) -> String? {
    guard let bytes = sysctlRawBytes(name) else { return nil }
    let text = String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
    return text.isEmpty ? nil : text
}
