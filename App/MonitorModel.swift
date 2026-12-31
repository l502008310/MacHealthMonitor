import Foundation
import MonitorKit

// 主线程视图模型与装配（任务 mac-health-2C，计划 2C 节；设计 §3 数据流
// 「系统适配器→各指标采集器→监控协调器→最新快照与定长历史→主线程视图模型→三个展示入口」）。
// MonitorModel 只订阅 Coordinator.stream() 并发布最新快照：
// - 慢消费者仅保留最新帧——Coordinator 侧 .bufferingNewest(1) 已具备，
//   本类不重复缓冲整帧数组（设计 §3.1「快照、趋势与诊断」行）；
// - 视图模型不持有硬件句柄（设计 §3），只持有协调器引用与只读快照；
// - 定长历史（1A HistoryManager）在视图模型侧写入：每序列最多 60 个一秒桶，
//   仅写有效值，供 TrendView 最近 60 秒走势。
// 装配（makeMonitorCoordinator）按 0A 能力清单接线：
// - 停用字段（GPU 利用率、全机 GPU 驻留、memory.used／app）由采集器产出
//   .unsupported／nil 指标，界面显示不可用／「—」，不造数（设计 S3、S4）；
// - CPU 分组「映射未验证」由 CPUCollector 产出值 nil＋.unsupported＋来源写明
//   组核数与原因的指标（设计 §2.2 核心分组硬条件），界面只显示核数与原因。
// 4A（任务 mac-health-4a，计划 4A 节；主控裁定子目标①⑥）：
// - 收藏闭环接线：toggleFavorite 经注入的 SensorRegistry（内存注册表，非硬件句柄）
//   登记／取消收藏；名称／单位取自当前指标（视图模型仍不持有 ThermalCollector／
//   SMCSession，设计 §3「界面只读快照，不持有硬件句柄」）；
// - 单一协调器保障：MonitorRuntime 统一管理三入口可见档与暂停（调度数仍为 1）；
//   装配守卫在 AppHolder（MacHealthMonitorApp.swift），本文件只提供运行时对象。
// mh-v21-lag（卡顿修复）：
// - 每帧温度聚合（行构建／分组汇总／温度条尺度）在 ingest 中只计算一次并缓存
//   （thermalSensorRows／thermalGroupSummaries／thermalBarScaleCache），视图只读
//   缓存；收藏切换同步刷新缓存。此前 ThermalView 计算属性每次访问都经
//   buildThermalRows 重建全部传感器行，单次渲染重复全量构建约 270 次，
//   占满主线程造成卡顿。数据语义不变：不新增采集循环、不持有硬件句柄、
//   单一协调器（调度数仍为 1）。
// mh-v22b（V2.2）：
// - 每快照聚合缓存扩展：TG Pro 式分区（thermalZoneSections）、未命名键簇
//   （thermalUnnamedClusters）、风扇行（fanRows）沿用同一架构——ingest 每帧
//   只计算一次、视图只读（O(1)），收藏切换同步刷新；不重新引入每行／每组
//   重复全量计算。
// - SystemStaticInfo 增 perfLevels（readPerfLevels 已验证静态事实：性能层级名
//   ＋逻辑核数）：系统页 CPU 分组显示真实层级名＋核数，不再显示「分组 0/1」；
//   不可读为 nil（视图优雅回退，不显示无意义编号）。数据语义不变。

// MARK: - 顶部静态信息

/// 顶部静态信息（设计 §2.2「顶部常显芯片、核心数量、系统自开机时长」的静态部分）。
/// 装配时读取一次；测试可注入合成值。芯片名不可读时为 nil（显示「—」，不造数）。
public struct SystemStaticInfo: Sendable {
    /// 芯片名（machdep.cpu.brand_string）；不可读为 nil。
    public let chipName: String?
    /// 逻辑核总数（hw.logicalcpu）；不可读为 nil。
    public let logicalCoreCount: Int?
    /// 开机时刻（kern.boottime，墙钟）；不可读为 nil。运行时长＝当前时间减该时刻（含睡眠）。
    public let bootTime: Date?
    /// 机型（hw.machine，只读 sysctl；V2.1 弹窗顶部「机型」）；不可读为 nil
    /// （显示「—」，不造数）。
    public let machineModel: String?
    /// 性能层级（readPerfLevels：层级名＋逻辑核数，hw.perflevel*，已验证静态
    /// 事实；V2.2 系统页 CPU 分组显示真实层级名＋核数）；不可读为 nil
    /// （视图优雅回退，不显示无意义编号，不伪造）。
    public let perfLevels: [PerfLevel]?

    public init(chipName: String?, logicalCoreCount: Int?, bootTime: Date?,
                machineModel: String? = nil,
                perfLevels: [PerfLevel]? = nil) {
        self.chipName = chipName
        self.logicalCoreCount = logicalCoreCount
        self.bootTime = bootTime
        self.machineModel = machineModel
        self.perfLevels = perfLevels
    }
}

/// 生产读取顶部静态信息：芯片名（App 层只读 sysctl）、逻辑核数与开机时刻
/// （MonitorKit 公开函数）。全部只读，不可读项为 nil，不造数。
public func readSystemStaticInfo() -> SystemStaticInfo {
    SystemStaticInfo(chipName: readChipName(),
                     logicalCoreCount: readLogicalCoreCount(),
                     bootTime: readBootTime(),
                     machineModel: readMachineModel(),
                     perfLevels: readPerfLevels())
}

/// 芯片名（machdep.cpu.brand_string，只读 sysctl）；不可读或空返回 nil。
/// MonitorKit 未提供公开芯片名 API（其 sysctl 辅助为 internal），App 层为此保留
/// 一个小型只读辅助；只读，无写入路径。
func readChipName() -> String? {
    var size = 0
    let probe = sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
    guard probe == 0, size > 0, size <= 256 else { return nil }
    var buffer = [CChar](repeating: 0, count: size)
    let result = "machdep.cpu.brand_string".withCString { name in
        buffer.withUnsafeMutableBufferPointer { pointer in
            sysctlbyname(name, pointer.baseAddress, &size, nil, 0)
        }
    }
    guard result == 0 else { return nil }
    let text = String(cString: buffer)
    return text.isEmpty ? nil : text
}

/// 机型（hw.machine，只读 sysctl；V2.1 弹窗顶部「机型」）；不可读或空返回 nil
/// （显示「—」，不造数）。只读，无写入路径。
func readMachineModel() -> String? {
    var size = 0
    let probe = sysctlbyname("hw.machine", nil, &size, nil, 0)
    guard probe == 0, size > 0, size <= 64 else { return nil }
    var buffer = [CChar](repeating: 0, count: size)
    let result = "hw.machine".withCString { name in
        buffer.withUnsafeMutableBufferPointer { pointer in
            sysctlbyname(name, pointer.baseAddress, &size, nil, 0)
        }
    }
    guard result == 0 else { return nil }
    let text = String(cString: buffer)
    return text.isEmpty ? nil : text
}

// MARK: - 主线程视图模型

/// 主线程视图模型（设计 §3「主线程视图模型」）：订阅协调器快照流并发布最新快照。
/// 只读快照，不持有硬件句柄；慢消费者仅保留最新帧（不重复缓冲整帧数组）。
@MainActor
public final class MonitorModel: ObservableObject {
    /// 最新快照（只读发布）；尚无帧时为 nil。
    @Published public private(set) var snapshot: Snapshot?
    /// 最近一帧到达的墙钟时间（顶部「最近更新时间」）；尚无帧时为 nil。
    @Published public private(set) var snapshotReceivedAt: Date?
    /// 趋势窗口锚点：最新帧的最大 sampledAt（单调秒）；尚无帧时为 nil。
    @Published public private(set) var trendNow: Int?
    /// 顶部静态信息（装配时读取；测试可注入）。
    @Published public private(set) var staticInfo: SystemStaticInfo
    /// 定长历史（1A HistoryManager）：仅写有效值，每序列最多 60 个一秒桶。
    public let historyManager: HistoryManager
    /// 收藏（H1 收藏功能，3B）：视图模型级星标标识。失联收藏的名称保留与
    /// 「不可读」标注由 3A SensorRegistry／ThermalCollector 承载（来源文本），
    /// 本类只维护星标与序列优先级，不持有硬件句柄。
    @Published public private(set) var favoriteSensorIDs: Set<MetricID> = []

    // MARK: 每快照温度聚合缓存（mh-v21-lag 卡顿修复）

    /// 每快照温度行缓存：ingest 每帧计算一次（收藏切换时重算），视图只读。
    /// 行仍由 buildThermalRows 构建（语义不变：仅 smc.* 温度点成行；过期／失败
    /// 映射为空；收藏失联保留名称；近 60 秒统计来自定长历史）。
    public private(set) var thermalSensorRows: [ThermalSensorRow] = []
    /// 每快照分组汇总缓存（summarizeThermalGroups 每帧一次；空分组不输出）。
    public private(set) var thermalGroupSummaries: [ThermalGroupSummary] = []
    /// 每快照温度条尺度缓存（thermalBarScale 每帧一次；无有效值为 nil——
    /// 不画条、不伪造尺度）。
    public private(set) var thermalBarScaleCache: (minimum: Double, maximum: Double)?
    /// V2.2：TG Pro 式分区缓存（已命名温度传感器按权威映射归区；每快照计算
    /// 一次，视图只读；空分区不输出）。
    public private(set) var thermalZoneSections: [ThermalZoneSection] = []
    /// V2.2：未命名键簇缓存（未命中映射的键按键名前缀分组，全部展示；每快照
    /// 计算一次，视图只读）。
    public private(set) var thermalUnnamedClusters: [ThermalClusterSection] = []
    /// V2.2：风扇行缓存（FanView 不再每渲染重建；每快照计算一次，视图只读）。
    public private(set) var fanRows: [FanRowData] = []

    /// 收藏闭环接线（4A 主控裁定子目标①）：注入的传感器注册表（内存注册表，
    /// 非硬件句柄，设计 §3）。生产装配经 makeMonitorCoordinatorWithSensorRegistry
    /// 提供与 ThermalCollector 共用的同一注册表；测试可为 nil（仅本地星标）。
    private let sensorRegistry: SensorRegistry?
    /// 趋势跟踪的核心指标标识（默认 CPU 总使用率；设计 §3.1 优先核心指标）。
    private let trendCoreIDs: [MetricID]
    /// 协调器引用（非硬件句柄）：视图模型经订阅获取快照，不直接访问采集器。
    private let coordinator: Coordinator
    /// 消费任务；nil 表示未启动。完整生命周期管理（暂停／唤醒／退出）属 4A。
    private var consumeTask: Task<Void, Never>?

    /// - Parameters:
    ///   - coordinator: 监控协调器（生产装配见 makeMonitorCoordinator）。
    ///   - sensorRegistry: 收藏闭环接线的传感器注册表（4A；生产装配见
    ///     makeMonitorCoordinatorWithSensorRegistry，测试可省略）。
    ///   - staticInfo: 顶部静态信息；默认生产读取（测试可注入合成值）。
    ///   - trendCoreIDs: 趋势跟踪的核心指标；默认仅 CPU 总使用率。
    public init(coordinator: Coordinator,
                sensorRegistry: SensorRegistry? = nil,
                staticInfo: SystemStaticInfo = readSystemStaticInfo(),
                trendCoreIDs: [MetricID] = [MetricID(rawValue: "cpu.total")]) {
        self.coordinator = coordinator
        self.sensorRegistry = sensorRegistry
        self.staticInfo = staticInfo
        self.trendCoreIDs = trendCoreIDs
        self.historyManager = HistoryManager()
        for id in trendCoreIDs {
            historyManager.register(id: id, priority: .core)
        }
    }

    /// 开始消费快照流（幂等：重复调用不重复创建消费任务；协调器亦只允许一个订阅者）。
    public func start() {
        guard consumeTask == nil else { return }
        consumeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for await frame in self.coordinator.stream() {
                self.ingest(frame)
            }
        }
    }

    /// 停止消费：取消消费任务（4A 接管完整生命周期后由此扩展退出路径）。
    public func stop() {
        consumeTask?.cancel()
        consumeTask = nil
    }

    /// 收藏／取消收藏（H1）。失联后 3A 采集器继续输出保留名称的失联收藏指标，
    /// 视图据此显示名称并注明不可读；失联收藏不再保留采样任务（3A 注册表语义）。
    /// 4A 收藏闭环接线（主控裁定子目标①）：收藏→registry.registerFavorite
    /// （名称／单位取自当前指标：名称按稳定标识原始键口径，与 SensorDescriptor.displayName
    /// 一致；单位取指标单位）；取消→registry.removeFavorite（不再保留）。
    /// 接线约束：视图模型不持有 ThermalCollector／SMCSession 等硬件句柄；
    /// SensorRegistry 是内存注册表（非硬件句柄），经装配注入（MonitorAssembly）。
    /// 当前指标缺失或单位未知时不登记注册表（不造名称／单位），仅保留本地星标。
    public func toggleFavorite(_ id: MetricID) {
        if favoriteSensorIDs.contains(id) {
            favoriteSensorIDs.remove(id)
            sensorRegistry?.removeFavorite(metricID: id)
        } else {
            favoriteSensorIDs.insert(id)
            // 接线约束不变：当前指标与单位齐备才登记注册表（不造名称／单位），
            // 否则仅保留本地星标（原 guard 提前返回语义保持）。
            if let registry = sensorRegistry,
               let name = smcKeyFromID(id),
               let unit = smcUnitFromUnitString(snapshot?[id]?.unit) {
                registry.registerFavorite(metricID: id, name: name, unit: unit)
            }
        }
        // mh-v21-lag 卡顿修复：收藏变化刷新每快照缓存行的 isFavorite（无需新帧）。
        recomputeThermalAggregates()
    }

    /// 重算每快照温度聚合缓存（mh-v21-lag 卡顿修复）：行构建→分组汇总→温度条
    /// 尺度各只计算一次。调用点仅 ingest（每帧一次，历史写入与 trendNow 更新后）
    /// 与 toggleFavorite（收藏变化）；视图只读缓存，不再触发全量行重建。
    /// 闭包语义与原 ThermalView 计算属性实现一致：isFavorite 读当前收藏集合，
    /// points60 以当前 trendNow 为窗口锚点。
    /// V2.2（mh-v22b）：同一次重算中扩展 TG Pro 分区／未命名簇／风扇行缓存
    /// （沿用每快照一次架构；风扇行 trendPoints 锚点与温度行一致）。
    private func recomputeThermalAggregates() {
        let favorites = favoriteSensorIDs
        let anchor = trendNow ?? 0
        let rows = buildThermalRows(thermalMetrics,
                                    isFavorite: { favorites.contains($0) },
                                    points60: { [historyManager] id in
                                        historyManager.history(for: id)?.points(at: anchor) ?? []
                                    })
        thermalSensorRows = rows
        thermalGroupSummaries = summarizeThermalGroups(rows)
        thermalBarScaleCache = thermalBarScale(rows)
        thermalZoneSections = buildThermalZoneSections(rows)
        thermalUnnamedClusters = buildThermalUnnamedClusters(rows)
        fanRows = buildFanRows(fanMetrics,
                               trendPoints: { [historyManager] id in
                                   historyManager.history(for: id)?.points(at: anchor) ?? []
                               })
    }

    /// 稳定标识→原始键（smc.<device>.<source>.<key> 的最后一段）；收藏名称用
    /// 原始键（与 SensorDescriptor.displayName 口径一致）。非 smc 标识返回 nil。
    func smcKeyFromID(_ id: MetricID) -> String? {
        guard id.rawValue.hasPrefix("smc.") else { return nil }
        return id.rawValue.split(separator: ".").last.map(String.init)
    }

    /// 指标单位字符串→SMCUnit；未知单位返回 nil（不造单位）。
    func smcUnitFromUnitString(_ unit: String?) -> SMCUnit? {
        switch unit {
        case "°C": return .celsius
        case "RPM": return .rpm
        case "台": return .count
        default: return nil
        }
    }

    /// 是否已收藏。
    public func isFavorite(_ id: MetricID) -> Bool {
        favoriteSensorIDs.contains(id)
    }

    /// 温度指标（只读派生属性，3B）：smc.* 温度点（°C）与 thermal.peak／
    /// thermal.discovery 汇总。供 ThermalView 只读消费；视图模型仍只读快照，
    /// 不持有硬件句柄（设计 §3）。
    public var thermalMetrics: [Metric] {
        (snapshot?.metrics ?? []).filter { metric in
            (metric.id.rawValue.hasPrefix("smc.") && metric.unit == "°C")
                || metric.id == .thermalPeak || metric.id == .thermalDiscovery
        }
    }

    /// 风扇指标（只读派生属性，3B）：fan.presence 与 smc F* 风扇键（RPM）。
    /// 供 FanView 只读消费；上下限与四态判定由 3A 指标状态承载。
    public var fanMetrics: [Metric] {
        (snapshot?.metrics ?? []).filter { metric in
            metric.id == .fanPresence
                || (metric.id.rawValue.hasPrefix("smc.") && metric.unit == "RPM")
        }
    }

    /// 发布一帧：只保留最新快照，不保留整帧数组（设计 §3.1）；
    /// 有效值写入定长历史（供 TrendView 最近 60 秒走势，真实时间坐标）。
    private func ingest(_ frame: Snapshot) {
        snapshot = frame
        snapshotReceivedAt = Date()
        var maxSampledAt: Int?
        for metric in frame.metrics {
            if let sampledAt = metric.sampledAt {
                if maxSampledAt == nil || sampledAt > maxSampledAt! { maxSampledAt = sampledAt }
            }
            // H1／H2 近 60 秒走势（3B）：温度／风扇（smc.*）序列登记定长历史。
            // 设计 §3.1 全局最多 256 条趋势、优先核心指标与收藏：收藏序列按
            // favorite 优先级登记（重复登记仅更新优先级，不重建序列）；其余按
            // other 优先级，超出上限由 HistoryManager 按优先级与注册顺序淘汰。
            if metric.id.rawValue.hasPrefix("smc.") {
                let favorite = favoriteSensorIDs.contains(metric.id)
                if historyManager.history(for: metric.id) == nil
                    || (favorite && historyManager.priority(for: metric.id) != .favorite) {
                    _ = historyManager.register(id: metric.id,
                                                priority: favorite ? .favorite : .other)
                }
            }
            // UI-16 紧凑面板趋势序列：分组利用率（cpu.level.util.*）、GPU 驱动报告
            // 在用内存与驱动报告利用率（审查修复 medium-01：绿青双线同图需要利用率
            // 历史）首现即登记定长历史（复用 HistoryManager，与 smc.* 动态登记同
            // 架构；core 优先级保障 256 上限下不被优先淘汰）。仅后续写入逻辑写有效
            // 值，非有效值不写入——真实 60 秒断档不回填、不连线。
            if metric.id.rawValue.hasPrefix(compactCPUGroupIDPrefix)
                || metric.id == .gpuDriverReportedInUseBytes
                || metric.id == .gpuDriverReportedUtilization {
                if historyManager.history(for: metric.id) == nil {
                    _ = historyManager.register(id: metric.id, priority: .core)
                }
            }
            guard metric.state == .valid, let value = metric.value,
                  let sampledAt = metric.sampledAt,
                  let history = historyManager.history(for: metric.id) else { continue }
            history.put(second: sampledAt, value: value)
        }
        trendNow = maxSampledAt
        // mh-v21-lag 卡顿修复：每帧聚合只计算一次并缓存（置于历史写入与
        // trendNow 更新之后，points60 取当前帧锚点）。视图只读缓存；
        // ingest 为主线程同步函数，SwiftUI 渲染不会在本函数中途插入，
        // 快照与缓存对视图恒一致。
        recomputeThermalAggregates()
    }
}

// MARK: - 压力／热状态文本适配器（主控裁定）

/// 快照文本适配器（2C 主控裁定）：PressureSource 为 2B 文件只读不可改，
/// 其现有接口（memoryPressureText／thermalText）不在 Collector 协议内，
/// 故在 App 层装配处包一层适配器实现协议并委托 PressureSource。
/// read／close 同样转发源采集器；文本经协议扩展的 snapshotText 供协调器聚合。
public final class PressureTextAdapter: Collector, @unchecked Sendable {
    private let source: PressureSource?
    private let pressureTextProvider: @Sendable () -> String?
    private let thermalTextProvider: @Sendable () -> String?

    /// 生产装配：委托 PressureSource 的公开文本属性。
    public init(source: PressureSource) {
        self.source = source
        self.pressureTextProvider = { source.memoryPressureText }
        self.thermalTextProvider = { source.thermalText }
    }

    /// 测试装配：注入文本提供者（不触硬件）；read 返回空（无源）。
    init(pressureText: @escaping @Sendable () -> String?,
         thermalText: @escaping @Sendable () -> String?) {
        self.source = nil
        self.pressureTextProvider = pressureText
        self.thermalTextProvider = thermalText
    }

    /// 快照文本：逐字段委托提供者；首次未知的压力保持 nil（不按使用率推断）。
    public var snapshotText: SnapshotText? {
        SnapshotText(systemPressure: pressureTextProvider(), thermalState: thermalTextProvider())
    }

    /// 转发源采集器读取；无源（测试装配）返回空，不造数。
    public func read() async -> [Metric] {
        await source?.read() ?? []
    }

    /// 转发源采集器关闭。
    public func close() async {
        await source?.close()
    }
}

// MARK: - 负载／运行时长采集（2A SystemClock 纯函数的 App 层包装）

/// 负载与运行时长采集器（设计 S2）：包装 2A SystemClock 的纯函数与薄封装。
/// SystemClock.swift 只提供函数（readBootTime／readLoadAverages／uptimeSeconds），
/// 无 Collector 实现，故在 App 层装配处包装；读函数可注入以便测试。
/// 口径：负载两位小数不加百分号；运行时长＝当前时间减 kern.boottime（含睡眠），
/// 时钟异常不显示负数、不用应用运行时长替代；失败产出读取失败指标，不造数。
public final class SystemClockCollector: Collector, @unchecked Sendable {
    public static let load1ID = MetricID(rawValue: "load.1min")
    public static let load5ID = MetricID(rawValue: "load.5min")
    public static let load15ID = MetricID(rawValue: "load.15min")
    public static let uptimeID = MetricID(rawValue: "system.uptimeSeconds")

    private let readLoad: @Sendable () -> (Double, Double, Double)?
    private let readBoot: @Sendable () -> Date?
    private let nowProvider: @Sendable () -> Date

    /// 生产装配：真实系统调用（getloadavg／kern.boottime／当前墙钟）。
    /// 经闭包包装为 @Sendable（全局函数直接赋值在 Swift 5 模式下有 Sendable 转换警告）。
    public init() {
        readLoad = { readLoadAverages() }
        readBoot = { readBootTime() }
        nowProvider = { Date() }
    }

    /// 测试装配：注入读取函数（确定性断言，不依赖本机实时状态）。
    init(readLoad: @escaping @Sendable () -> (Double, Double, Double)?,
         readBoot: @escaping @Sendable () -> Date?,
         now: @escaping @Sendable () -> Date) {
        self.readLoad = readLoad
        self.readBoot = readBoot
        self.nowProvider = now
    }

    /// 读取一次：负载三值与运行时长；各路独立失败，互不覆盖。
    public func read() async -> [Metric] {
        var metrics: [Metric] = []
        if let (one, five, fifteen) = readLoad() {
            let entries: [(MetricID, Double)] = [
                (Self.load1ID, one), (Self.load5ID, five), (Self.load15ID, fifteen),
            ]
            for (id, value) in entries {
                metrics.append(Metric(id: id, value: value, unit: "负载", scope: .system,
                                      source: "getloadavg（1／5／15 分钟平均负载，两位小数，不加百分号）",
                                      trustedSource: true, quality: .measured, state: .valid))
            }
        } else {
            for id in [Self.load1ID, Self.load5ID, Self.load15ID] {
                metrics.append(Metric(id: id, value: nil, unit: "负载", scope: .system,
                                      source: "getloadavg（读取失败或返回个数不足）",
                                      trustedSource: false, quality: .measured, state: .readFailure))
            }
        }
        if let boot = readBoot(),
           let seconds = uptimeSeconds(now: nowProvider(), bootTime: boot) {
            metrics.append(Metric(id: Self.uptimeID, value: seconds, unit: "秒", scope: .system,
                                  source: "kern.boottime（当前时间减开机时刻，包含休眠）",
                                  trustedSource: true, quality: .measured, state: .valid))
        } else {
            metrics.append(Metric(id: Self.uptimeID, value: nil, unit: "秒", scope: .system,
                                  source: "kern.boottime（不可读或时钟异常；不显示负数）",
                                  trustedSource: false, quality: .measured, state: .readFailure))
        }
        return metrics
    }

    /// 无连接资源；关闭为空操作（与协议契约一致）。
    public func close() async {}
}

// MARK: - 装配（0A 能力清单接线）

/// 装配结果（4A）：协调器＋内存传感器注册表（收藏闭环接线用）＋环境变化重扫信号。
/// - sensorRegistry 与 ThermalCollector 共用同一注册表：收藏经视图模型写入注册表，
///   失联收藏由采集器按注册表输出保留名称的指标（收藏闭环）；
/// - onEnvironmentChanged 在唤醒／屏幕设备变化时触发 ThermalCollector 重扫
///   （设计 §2.3「仅在启动、唤醒、设备变化或主动重扫时发现传感器」）。该闭包由
///   装配／生命周期对象持有（捕获采集器，非视图模型；设计 §3.1 闭包避免强引用环），
///   退出时随生命周期对象释放。
public struct MonitorAssembly: Sendable {
    public let coordinator: Coordinator
    public let sensorRegistry: SensorRegistry
    public let onEnvironmentChanged: @Sendable () -> Void

    public init(coordinator: Coordinator, sensorRegistry: SensorRegistry,
                onEnvironmentChanged: @escaping @Sendable () -> Void) {
        self.coordinator = coordinator
        self.sensorRegistry = sensorRegistry
        self.onEnvironmentChanged = onEnvironmentChanged
    }
}

/// 装配（App 层）：登记全部采集源并返回协调器（不启动；由应用入口调用 start）。
/// 异步：addSource 为协调器 actor 隔离方法，登记需经 actor 跳转。
/// 分组按设计 §3 表：CPU→.cpu；GPU、内存→.gpuMemory；
/// 负载、运行时长、压力／热状态→.loadThermalFan。
/// GPU 源标记 gpuEnhanced（危急热状态暂停 GPU 增强采集，设计 §3）。
/// 停用字段与「映射未验证」分组的展示约束由采集器指标状态承载（见文件头注释），
/// 装配不额外过滤或改写指标。
public func makeMonitorCoordinator() async -> Coordinator {
    await makeMonitorCoordinatorWithSensorRegistry().coordinator
}

/// 装配（4A 收藏闭环接线）：与 makeMonitorCoordinator 同源，额外返回共用的
/// SensorRegistry 与环境变化重扫信号（见 MonitorAssembly）。协调器与视图模型
/// 仍各一份（装配守卫在 AppHolder）。
public func makeMonitorCoordinatorWithSensorRegistry() async -> MonitorAssembly {
    let coordinator = Coordinator()
    // CPU：生产便利初始化（默认 init 使用模块内 fetchMachFrame 与系统拓扑）。
    let cpu = CPUCollector()
    _ = await coordinator.addSource(id: "cpu", group: .cpu, collector: cpu)
    // GPU：利用率与全机驻留未核实，采集器产出停用指标（0A 能力清单）。
    _ = await coordinator.addSource(id: "gpu", group: .gpuMemory, gpuEnhanced: true,
                                    collector: GPUCollector())
    // 内存：已用／应用估算停用，采集器产出 .unsupported 指标（0A 能力清单）。
    _ = await coordinator.addSource(id: "memory", group: .gpuMemory, collector: MemoryCollector())
    // 负载与运行时长：2A SystemClock 纯函数的 App 层包装。
    _ = await coordinator.addSource(id: "clock", group: .loadThermalFan,
                                    collector: SystemClockCollector())
    // 压力与热状态：PressureSource（2B）经文本适配器接线（主控裁定）。
    let pressureSource = PressureSource()
    _ = await coordinator.addSource(id: "pressure", group: .loadThermalFan,
                                    collector: PressureTextAdapter(source: pressureSource))
    // 温度与风扇（3A ThermalCollector，3B 主控白名单裁定）：「接入硬件页」必要
    // 补完——3A 采集器尚未接线协调器，设计 §3 数据流要求热源经协调器；分组
    // .loadThermalFan（设计 §3 表：负载、温度、风扇 3s／5s／10s）。协调器与视图
    // 模型仍各一份；完整生命周期（暂停／唤醒／退出清理）属 4A，本任务不动。
    // 4A：注册表在此创建并与 ThermalCollector 共用（同一注册表）；视图模型经
    // MonitorAssembly.sensorRegistry 接线收藏闭环（主控裁定子目标①）。
    let sensorRegistry = SensorRegistry()
    let thermal = ThermalCollector(registry: sensorRegistry)
    _ = await coordinator.addSource(id: "thermal", group: .loadThermalFan, collector: thermal)
    return MonitorAssembly(coordinator: coordinator, sensorRegistry: sensorRegistry,
                           onEnvironmentChanged: { thermal.rescan() })
}

// MARK: - 单一协调器运行时（4A 主控裁定子目标⑥）

/// 单一协调器运行时（主线程）：三入口（详情／悬浮窗／菜单栏）共存时只有一份
/// 协调器与视图模型、调度数仍为 1（AppHolder 装配守卫保证只装配一次；本对象是
/// 唯一的调度与入口可见性管理引用）。
/// - 入口可见性→coordinator.setVisibleWindows：多入口同时可见取最快档、不相加；
///   隐藏后仅保留菜单栏低频档（不重建采集器，只调整周期档，设计 §2.1／§3）；
/// - 暂停由 PauseController（Lifecycle.swift）承载：暂停明确显示暂停时间、冻结
///   趋势、不把旧值当实时值；用户暂停优先于唤醒；
/// - systemDidWake／screenParametersChanged 经 onEnvironmentChanged 触发重扫
///   （装配级闭包，非硬件句柄）。
@MainActor
public final class MonitorRuntime: ObservableObject {
    /// 协调器（唯一；非硬件句柄）。
    public let coordinator: Coordinator
    /// 视图模型（唯一；只读快照发布）。
    public let model: MonitorModel
    /// 暂停控制：暂停时间、暂停／恢复（Lifecycle.swift）。
    public let pauseControl: PauseController
    /// 环境变化重扫信号（装配级闭包；退出时随对象释放）。
    private let onEnvironmentChanged: @Sendable () -> Void
    private var detailVisible = false
    private var floatingVisible = false
    private var started = false
    /// 「定位详情」请求：悬浮窗点击资源／温度／风扇行时设置目标标签页
    /// （0 系统／1 硬件）；详情窗口消费后由 requestDetailTab(nil) 清除。
    @Published public private(set) var pendingDetailTab: Int?

    public init(coordinator: Coordinator, model: MonitorModel,
                pauseControl: PauseController? = nil,
                onEnvironmentChanged: @escaping @Sendable () -> Void = {}) {
        self.coordinator = coordinator
        self.model = model
        self.pauseControl = pauseControl ?? PauseController(coordinator: coordinator)
        self.onEnvironmentChanged = onEnvironmentChanged
    }

    /// 启动调度（幂等：重复调用不启动多份调度；协调器亦保证单一循环）。
    public func start() async {
        guard !started else { return }
        started = true
        // 同步当前入口可见档（初始至少菜单栏常驻档）：避免协调器空窗口集
        // 停派发（PanelTests testRuntimeUserPauseSurvivesSystemWake 发现）。
        await coordinator.setVisibleWindows(visibleScheduleWindows())
        await coordinator.start()
    }

    /// 当前可见入口的调度窗口：菜单栏恒常驻（入口自身存在）；详情／悬浮窗
    /// 可见时加入。多入口取最快档、不相加（设计 §3）。
    public func visibleScheduleWindows() -> Set<ScheduleWindow> {
        var windows: Set<ScheduleWindow> = [.menuBar]
        if detailVisible { windows.insert(.detail) }
        if floatingVisible { windows.insert(.floating) }
        return windows
    }

    /// 悬浮窗可见性（菜单栏摘要的「显示／隐藏悬浮窗」与退出清理用）。
    public var isFloatingVisible: Bool { floatingVisible }

    /// 设置详情窗口可见性：隐藏取消绘图（屏外窗口 SwiftUI 停止渲染）、
    /// 调整调度档（不重建采集器，设计 §2.1「隐藏后仅保留菜单栏低频更新」）。
    public func setDetailVisible(_ visible: Bool) async {
        guard detailVisible != visible else { return }
        detailVisible = visible
        await coordinator.setVisibleWindows(visibleScheduleWindows())
    }

    /// 设置悬浮窗可见性（同上：只调整周期档，不重建采集器）。
    public func setFloatingVisible(_ visible: Bool) async {
        guard floatingVisible != visible else { return }
        floatingVisible = visible
        await coordinator.setVisibleWindows(visibleScheduleWindows())
    }

    /// 是否处于用户暂停（视图显示暂停时间、冻结趋势的依据）。
    public var isPaused: Bool { pauseControl.isPaused }

    /// 用户暂停：明确显示暂停时间、冻结趋势、不把旧值当实时值（设计 §2.1）。
    public func pause() async { await pauseControl.pause() }
    /// 用户恢复：用户暂停优先于唤醒——仅此路径可恢复（设计 §3.1）。
    public func resume() async { await pauseControl.resume() }

    /// 系统睡眠：与用户暂停分开记录；作废代次、停派发（设计 §3.1）。
    public func systemWillSleep() async { await coordinator.setAsleep(true) }

    /// 系统唤醒：不覆盖用户暂停（暂停期间唤醒仍暂停）；触发环境变化重扫
    /// （仅唤醒时发现传感器，设计 §2.3）。
    public func systemDidWake() async {
        await coordinator.setAsleep(false)
        onEnvironmentChanged()
        await coordinator.rescan()
    }

    /// 屏幕参数变化（外接屏拔除等）：触发设备变化重扫；悬浮窗位置恢复由
    /// 装配层接线 FloatingPanelController.handleScreenParametersChanged。
    public func screenParametersChanged() async {
        onEnvironmentChanged()
        await coordinator.rescan()
    }

    /// 「定位详情」：目标标签页（0 系统／1 硬件）；传 nil 清除请求。
    public func requestDetailTab(_ tab: Int?) { pendingDetailTab = tab }

    /// 停机：先停止消费（停止生产），再 coordinator.shutdown（作废代次→等在途→
    /// 关闭连接→终止订阅→退出循环）；观察注销由生命周期对象在其后执行
    /// （设计 §3.1「退出等协调器关闭后注销观察」「退出先停止生产再关闭连接」）。
    public func shutdown() async {
        model.stop()
        pauseControl.invalidateTimer()
        await coordinator.shutdown()
    }
}
