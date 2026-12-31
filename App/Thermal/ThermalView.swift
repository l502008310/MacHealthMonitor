import SwiftUI
import MonitorKit

// 温度详情（任务 mac-health-3B，计划 3B 节；设计 §2.3 H1／H3 与 §3 数据流）。
// H1：顶部最高温／对应部件／系统热状态；按 CPU、GPU、电池、存储、供电、散热区域、
// 无线及其他分组折叠；每组显示有效数／已发现数与组内最高值；每行列名称、当前 °C、
// 近 60 秒最高值与小趋势；展开显示最低、平均、原始键、来源、时间和状态。
// 支持搜索、收藏、按当前温度排序、只看异常；过期和失败映射为空后聚合（不造数）；
// 严重与危急热状态不受列表过滤影响、始终突出（H3）；收藏失联保留名称并注明不可读；
// 无来源不生成部件（空分组不输出）；生产映射未核实的温度显示原始键、不猜部件
// （3A 归「其他」组）。
// 界面只读快照，不持有硬件句柄（设计 §3）：本文件只消费 MonitorModel 发布的
// 快照派生数据与纯函数聚合结果，绘图与聚合均不含硬件访问。
// mh-v21-lag（卡顿修复）：行构建／分组汇总／温度条尺度改为 MonitorModel
// 每快照缓存（ingest 每帧只计算一次），本视图只读缓存（O(1) 读取），不再调用
// buildThermalRows；每段过滤行只计算一次。旧实现计算属性每次访问都重建全部
// 传感器行，单次渲染重复全量构建约 270 次（约 267 个传感器），占满主线程造成
// 卡顿。数据语义不变。V2.2 视图读取 thermalZoneSections／thermalUnnamedClusters／
// thermalBarScaleCache 缓存（风扇行缓存由 FanView 读取）。
// mh-v22b（V2.2，TG Pro 式改造）：
// - 传感器命名：命中权威映射（SensorCatalog，来源 sensor-mapping.md）显示 TG Pro
//   友好名（原始键作次要信息）；未命中保持原始键并标「未命名」（不猜名、不造数）。
// - TG Pro 式分区：温度区按 CPU／内存／存储／电池／电源／其他传感器组织
//   （buildThermalZoneSections，每快照缓存一次）；未命名键按键名前缀分簇全部
//   展示（buildThermalUnnamedClusters，每快照缓存一次）。行 group 仍为 3A
//   SensorGroup 口径（数据语义不变），分区为展示层叠加。
// - 排版收紧：分区／组间距、行距压缩，标签左对齐＋数值右对齐等宽；深浅色适配
//   沿用系统语义色。搜索／收藏／排序／只看异常／过期／失联语义全部保留。
// UI-04（紧凑界面 V1.0，设计 D6／A1–A4）：
// - 温度格式化统一 compactTemperature（D6「统一成 77.0°C」）：thermalValueText、
//   候选最高温、组内最高、60 秒峰值、最低、平均共用；状态分支先行（失联／过期
//   等文案不被覆盖）。
// - 严重／危急热状态提示（thermalAlertText，函数体不变）渲染移至 HardwareView
//   滚动区外、仅一次——滚动与过滤不遮蔽严重提示（H3 强化，A4）。
// - 行布局 D6：名称与值在前；峰值、小趋势、星标与展开在后；名称与数字之间
//   不插星／箭头／图表。行级展开以 MetricID 为键（D6 稳定身份，不用排序后
//   行号），经可测类型 ThermalExpansionState 维护（视图 @State 消费）；分区／
//   簇折叠沿用既有标识。行改独立展开按钮（UI-03 FanView 模式，避免
//   DisclosureGroup 缩进叠加），与收藏星独立命中、不互相触发。收藏仍为
//   MonitorModel 模型级语义（favoriteSensorIDs，天然跨视图持久）。
// UI-11（紧凑界面 V1.4，D11 人工确认 2026-12-29；仅三条，其余零改动）：
// - ①弹窗传感器行去标注：showsSensorDetails=false（弹窗）分支内，行内原始键
//   次级标注（如 TVDG／Tg0R，及未命名键「未命名」标注）不渲染——弹窗温度
//   传感器行仅展示名称＋当前温度；详情窗口（showsSensorDetails=true）标注
//   保留（零改动）。不新增配置项、不改数据结构。
// UI-13（紧凑界面 V1.6，D13 人工裁定 2026-12-29；仅弹窗温度与风扇页内容
// 对齐 TG Pro 2.103 可验证精选集，详情窗口／系统状态／菜单栏／悬浮窗零改动）：
// - ①弹窗隐藏未命名：showsSensorDetails=false（弹窗）分支仅渲染命名分区
//   （popoverVisibleZoneSections，防御性过滤空分区）；未命名键行与「未命名键」
//   簇分区不渲染。.detail 分支全量保留（零改动）。数据层缓存函数
//   （buildThermalZoneSections／buildThermalUnnamedClusters）零改动——隐藏为
//   视图渲染层门禁，缓存与聚合语义不变。
// - ④改名传感器（TV11→SSD）弹窗名称行补「名称来源：TG Pro 2.103」悬停语义
//   （sensorNameLabel）；既有来源／采样／未核实声明由展开区、温度条、TrendView
//   承载，一律不动；详情模式不附 help（详情窗口零改动）。
// UI-24（V24 主界面五点调整；用户 2026-12-30 逐条确认；仅点 5 主界面渲染层，
// 弹窗／悬浮窗零改动硬边界）：
// - 主界面温度区移除整个控件行：搜索 TextField（「搜索传感器（名称／原始键／
//   来源）」）、「只看异常」Toggle、「按当前温度排序」Toggle 三者都不再渲染
//   （用户明确：移除选项、不过滤、不排序）——显示全部温度传感器、不按温度排序；
//   sectionRows 不再调用 filterThermalRows（纯函数本身零改动、单测保留），
//   传感器行按原样渲染；
// - CPU 分区内传感器固定顺序（渲染层）：GPU → CPU Performance Cores → CPU
//   Efficiency Cores → CPU Accelerator → Temperature（对应原始键 TVDG、Tg0R、
//   Tp04、Ts04、Tm00）；ThermalView 渲染层对 .cpu 分区创建渲染副本重排
//   （cpuFixedOrderKeys 固定秩＋稳定排序），不改动 MonitorModel 每快照缓存；
//   其余分区（内存／存储／电池／其他传感器）与未命名键簇保持当前不变；
// - 范围控制：弹窗温度面板用 CompactThermalPanel、悬浮窗用 FloatingPanel，均
//   不引用本视图；HardwareView（含旧 FanView 引用）为死代码原样保留；共享
//   纯函数／属性零改动——filterThermalRows、isThermalAnomaly、
//   buildThermalZoneSections、buildThermalUnnamedClusters、
//   popoverVisibleZoneSections、defaultSensorGroup、
//   HardwarePresentation.showsFilterControls、SensorCatalog 全部不动；CPU
//   固定顺序仅在 ThermalView 主界面渲染层实现，弹窗顺序保持原样。
// UI-26（V26 温度区映射重构，任务 ui26；人工已确认设计 V26，用户
// 2026-12-30 逐条确认；权威来源：tmp/sensor-audit-1230/TGPro映射清单-展示版.md
// 与 mapping-correction-1230.md 复核修正版）：
// - 温度区改用文档 32 个 SMC 键映射＋8 分类（SensorCatalog.UI-26）；分区内
//   顺序按文档行序在 buildThermalZoneSections 统一排序
//   （thermalZoneDocumentKeyOrder／thermalRowsSortedByDocumentKeyOrder，值语义
//   副本、不改 MonitorModel 每快照缓存语义）——主界面（本视图）与弹窗
//   （CompactThermalPanel 读同一共享缓存 thermalZoneSections）顺序两侧一致；
// - cpuFixedOrderKeys 更新为 V26 文档 CPU 键序（Performance Core 1–10 →
//   Super Core 1–5）；displayRows(for:) 渲染层重排机制保留（与共享排序同序、
//   幂等无冲突；分区内排序唯一权威在共享缓存构建处）；
// - 未命名簇维持现有按前缀分组（buildThermalUnnamedClusters 零改动；旧映射
//   移除键自然落入未命名簇）；filterThermalRows／isThermalAnomaly／
//   popoverVisibleZoneSections 等纯函数零改动；弹窗组件代码／布局零改动
//   （CompactThermalPanel 硬边界，仅读共享映射／缓存）。
// UI-27（V27 四点调整；用户 2026-12-30 逐条确认；任务 ui27；仅点④主界面
// 着色一处，其余零改动）：
// - 点④主界面 sensorRow 当前值 Text 着色接 MonitorStyle.
//   thermalValueAccentColor(value: row.currentValue)（阈值 80／90／95 分层：
//   >95 红、>90 浅红、>80 浅橙、其余与 nil 不着色回退 textPrimary）；
//   .font(MonitorStyle.valueFont)（13 pt 粗体）保留（「保留加粗」）；
//   其余行元素（60s 峰值／趋势／收藏／展开／温度条）零改动；色值与分层
//   判定唯一权威在 MonitorStyle（共享常量＋纯函数，两侧共用）。

// MARK: - 纯展示与聚合函数（可测试）

/// 当前温度值：仅 .valid 且值有限才取值；过期／读取失败／拒绝访问／采样中／暂停
/// 映射为空（nil）后参与聚合（设计 §3：失败立即标明原因，不造数；历史值不冒充当前值）。
public func thermalCurrentValue(_ metric: Metric?) -> Double? {
    guard let metric, metric.state == .valid,
          let value = metric.value, value.isFinite else { return nil }
    return value
}

/// 计划 3B 示例纯函数：peak([51, nil, 74]) == 74；peak([nil, nil]) == nil
/// （compactMap 后 max）。过期和失败先映射为空再参与聚合。
public func peak(_ current: [Double?]) -> Double? {
    current.compactMap { $0 }.max()
}

/// 分组推导：与 3A SensorDescriptor.from 规则一致——键→部件映射未核实的温度
/// （°C）归「其他」，不猜核号／部件名；风扇读数（RPM）归「散热区域」；
/// 其余单位归「其他」（未知类型仅诊断展示，不生成部件名称）。
public func defaultSensorGroup(for metric: Metric) -> SensorGroup {
    switch metric.unit {
    case "°C": return .other
    case "RPM": return .cooling
    default: return .other
    }
}

/// 解析 3A 失联收藏指标（来源「SMC（收藏失联，不可读；名称：X）」）并保留名称。
/// 非失联收藏返回 nil；名称为空返回 nil。
public func lostFavoriteName(from metric: Metric) -> String? {
    guard metric.state == .readFailure, metric.source.contains("收藏失联"),
          let nameRange = metric.source.range(of: "名称：") else { return nil }
    let rest = metric.source[nameRange.upperBound...]
    guard let end = rest.firstIndex(of: "）") else { return nil }
    let name = String(rest[..<end])
    return name.isEmpty ? nil : name
}

/// 解析 3A 最高温指标（来源「SMC:<键>（候选最高温；…）」）中的胜出原始键。
/// 键→部件映射未核实：显示原始键，不猜部件。来源格式不符返回 nil。
public func peakComponentKey(_ metric: Metric?) -> String? {
    guard let metric, metric.id == .thermalPeak,
          metric.source.hasPrefix("SMC:") else { return nil }
    let rest = metric.source.dropFirst("SMC:".count)
    guard let paren = rest.firstIndex(of: "（") else { return nil }
    let key = String(rest[..<paren])
    return key.isEmpty ? nil : key
}

/// 峰值采样时间文案（V2.1 Task 1「标出来源、采样时间」）：单调秒；尚未采样
/// →「尚未采样」；指标缺失→「—」（不造数）。
public func thermalPeakTimeText(_ metric: Metric?) -> String {
    guard let metric else { return "—" }
    guard let sampledAt = metric.sampledAt else { return "尚未采样" }
    return "单调秒 \(sampledAt)"
}

/// 温度条尺度（V2.1 Task 1「温度条」）：取行集全部有效当前值的最低／最高
/// （数据驱动，不造阈值）；过期／失败／缺失值不参与（不当实时）；无有效值
/// 返回 nil（不画条、不伪造尺度）。
public func thermalBarScale(_ rows: [ThermalSensorRow]) -> (minimum: Double, maximum: Double)? {
    let values = rows.compactMap { $0.currentValue }
    guard let minimum = values.min(), let maximum = values.max() else { return nil }
    return (minimum: minimum, maximum: maximum)
}

/// 温度条宽度比例：当前值钳制到尺度内；缺失当前值或尺度返回 nil（不画条、
/// 不伪造）。尺度上下限相等时当前值不大于下限取 0，否则取 1。
public func thermalBarFraction(current: Double?,
                               scale: (minimum: Double, maximum: Double)?) -> Double? {
    guard let scale, let current, current.isFinite else { return nil }
    let span = scale.maximum - scale.minimum
    if span <= 0 {
        return current <= scale.minimum ? 0 : 1
    }
    return min(max((current - scale.minimum) / span, 0), 1)
}

/// H1 温度行（显示数据）。
public struct ThermalSensorRow {
    public let metricID: MetricID
    /// 名称：生产映射未核实用原始键；失联收藏用保留名称。
    public let name: String
    public let group: SensorGroup
    /// 当前 °C（过期／失败映射为空）。
    public let currentValue: Double?
    /// 近 60 秒最高值（无有效点为 nil，不造数）。
    public let peak60: Double?
    /// 展开：近 60 秒最低值。
    public let minimum60: Double?
    /// 展开：近 60 秒平均值。
    public let mean60: Double?
    /// 展开：原始键。
    public let rawKey: String
    /// 展开：来源（可追溯）。
    public let source: String
    /// 展开：时间（单调秒）。
    public let sampledAt: Int?
    /// 展开：状态。
    public let state: MetricState
    /// 收藏标记。
    public let isFavorite: Bool
    /// 收藏失联（保留名称并注明不可读）。
    public let isLostFavorite: Bool
    /// 失联收藏保留的名称。
    public let lostFavoriteName: String?
    /// 近 60 秒走势点（真实时间坐标，断档不连线由 TrendView 处理）。
    public let points60: [(second: Int, value: Double)]
}

/// 从快照指标构建温度行（只读聚合）：仅 smc.* 温度点（°C）成行；
/// 名称用原始键（不猜部件）；过期／失败经 thermalCurrentValue 映射为空；
/// 近 60 秒最高／最低／平均来自注入的历史点（1A History.points(at:)）。
public func buildThermalRows(_ metrics: [Metric],
                             isFavorite: (MetricID) -> Bool = { _ in false },
                             points60: (MetricID) -> [(second: Int, value: Double)] = { _ in [] }
) -> [ThermalSensorRow] {
    metrics
        .filter { $0.id.rawValue.hasPrefix("smc.") && $0.unit == "°C" }
        .map { metric in
            let key = metric.id.rawValue.components(separatedBy: ".").last
                ?? metric.id.rawValue
            let lost = lostFavoriteName(from: metric)
            let points = points60(metric.id)
            let values = points.map { $0.value }
            return ThermalSensorRow(
                metricID: metric.id,
                name: lost ?? key,
                group: defaultSensorGroup(for: metric),
                currentValue: thermalCurrentValue(metric),
                peak60: peak(values.map { Optional($0) }),
                minimum60: values.min(),
                mean60: values.isEmpty ? nil : values.reduce(0, +) / Double(values.count),
                rawKey: key,
                source: metric.source,
                sampledAt: metric.sampledAt,
                state: metric.state,
                isFavorite: isFavorite(metric.id),
                isLostFavorite: lost != nil,
                lostFavoriteName: lost,
                points60: points)
        }
}

/// H1 分组聚合结果。
public struct ThermalGroupSummary {
    public let group: SensorGroup
    /// 已发现数（组内行数）。
    public let discoveredCount: Int
    /// 有效数（当前值非空的行数）。
    public let validCount: Int
    /// 组内最高值（无有效值为 nil）。
    public let highest: Double?
}

/// 分组聚合：只输出有来源的分组（空分组不生成部件＝折叠列表不输出），
/// 顺序按 SensorGroup.allCases（即界面折叠顺序）。
public func summarizeThermalGroups(_ rows: [ThermalSensorRow]) -> [ThermalGroupSummary] {
    SensorGroup.allCases.compactMap { group in
        let groupRows = rows.filter { $0.group == group }
        guard !groupRows.isEmpty else { return nil }
        return ThermalGroupSummary(
            group: group,
            discoveredCount: groupRows.count,
            validCount: groupRows.filter { $0.currentValue != nil }.count,
            highest: peak(groupRows.map { $0.currentValue }))
    }
}

/// TG Pro 式分区段（V2.2，展示层）：分区内的已命名温度传感器行。
public struct ThermalZoneSection {
    public let zone: ThermalZone
    public let rows: [ThermalSensorRow]
}

/// 未命名键簇段（V2.2，展示层）：按键名前缀（前 2 字符）分组的未命名行。
public struct ThermalClusterSection {
    public let prefix: String
    public let rows: [ThermalSensorRow]
}

/// UI-26（V26，任务 ui26）：各分区内文档键序（TGPro映射清单-展示版.md 行列出
/// 顺序；分区内排序的唯一权威依据）。buildThermalZoneSections 按此对各分区行
/// 稳定排序（值语义副本、不改 MonitorModel 每快照缓存语义）；主界面
/// （ThermalView）与弹窗（CompactThermalPanel）读同一共享缓存，分区内顺序
/// 两侧一致。秩外键（防御；当前 SensorCatalog.zoneByKeyName 32 键已全覆盖）
/// 保持相对顺序排后（稳定）。
let thermalZoneDocumentKeyOrder: [ThermalZone: [String]] = [
    // CPU：Performance Core 1–10（Tm 键族）→Super Core 1–5（Tp 键族）。
    .cpu: ["Tm04", "Tm0G", "Tm0R", "Tm0a", "Tm0j", "Tm1Q", "Tm1c", "Tm1o",
           "Tm21", "Tm2D", "Tp04", "Tp0G", "Tp0R", "Tp0a", "Tp0j"],
    // GPU：GPU Region 1–4。
    .gpu: ["Tg08", "Tg12", "Tg29", "Tg3B"],
    // Battery：Battery→Battery Gas Gauge→Battery Management Unit→Battery
    // Proximity（文档行 20–23）。
    .battery: ["TB0T", "TD23", "TB1T", "TB2T"],
    // Logic Board：Airflow Left→Right→Top（文档行 24–26）。
    .logicBoard: ["TaLP", "TaRF", "TaTP"],
    // Palm Rest：Trackpad→Trackpad Actuator（文档行 27–28）。
    .palmRest: ["Ts0P", "Ts1P"],
    // Power Supply：Charger Proximity→Power Supply Proximity（文档行 29–30）。
    .powerSupply: ["TCHP", "TPSP"],
    // Wireless：Wireless Proximity（文档行 31）。
    .wireless: ["TW0P"],
    // Hard Drive：SSD（文档行 32；行 33 SSD (NAND I/O) 为 HID 来源、App 不映射）。
    .hardDrive: ["TH0a"],
]

/// UI-26：分区行按文档键序稳定排序（值语义副本；不改传入行集与共享缓存）。
/// 秩＝thermalZoneDocumentKeyOrder 中键的位置；秩外键秩取键序表计数（排后），
/// 同秩保持原相对顺序（稳定）。纯函数，可测试。
public func thermalRowsSortedByDocumentKeyOrder(_ rows: [ThermalSensorRow],
                                                 zone: ThermalZone) -> [ThermalSensorRow] {
    let order = thermalZoneDocumentKeyOrder[zone] ?? []
    return rows.enumerated().sorted { lhs, rhs in
        let l = order.firstIndex(of: lhs.element.rawKey) ?? order.count
        let r = order.firstIndex(of: rhs.element.rawKey) ?? order.count
        if l != r { return l < r }
        return lhs.offset < rhs.offset
    }.map { $0.element }
}

/// 构建 TG Pro 式分区段（V2.2，展示层；UI-26 更新）：已命名温度传感器按权威
/// 映射归区（SensorCatalog.zone）；分区顺序按 ThermalZone.allCases（UI-26 8
/// 分类）；分区内行按文档键序稳定排序（thermalRowsSortedByDocumentKeyOrder，
/// UI-26——主界面与弹窗读同一共享缓存、顺序两侧一致）；空分区不输出（不伪造
/// 分区）；失联收藏仍按原始键归区（保留名称语义不变）。
public func buildThermalZoneSections(_ rows: [ThermalSensorRow]) -> [ThermalZoneSection] {
    ThermalZone.allCases.compactMap { zone in
        let zoneRows = rows.filter { SensorCatalog.zone(forKey: $0.rawKey) == zone }
        guard !zoneRows.isEmpty else { return nil }
        return ThermalZoneSection(zone: zone,
                                  rows: thermalRowsSortedByDocumentKeyOrder(zoneRows, zone: zone))
    }
}

/// 构建未命名键簇（V2.2，展示层）：未命中映射的键按键名前 2 字符（大小写
/// 敏感）分组，前缀排序、组内按键（再按指标标识稳定）排序；全部成组列出
/// （不隐藏）；空簇不输出。
public func buildThermalUnnamedClusters(_ rows: [ThermalSensorRow]) -> [ThermalClusterSection] {
    let unnamed = rows.filter { !SensorCatalog.isNamedKey($0.rawKey) }
    let grouped = Dictionary(grouping: unnamed,
                             by: { SensorCatalog.clusterPrefix(forKey: $0.rawKey) })
    return grouped.keys.sorted().map { prefix in
        let clusterRows = (grouped[prefix] ?? []).sorted { lhs, rhs in
            if lhs.rawKey != rhs.rawKey { return lhs.rawKey < rhs.rawKey }
            return lhs.metricID.rawValue < rhs.metricID.rawValue
        }
        return ThermalClusterSection(prefix: prefix, rows: clusterRows)
    }
}

/// 弹窗可见命名分区（UI-13，D13①；仅弹窗模式消费）：过滤空行分区（避免空
/// 分区头）。buildThermalZoneSections 仅含已命名行且不输出空分区（不变量：
/// guard !zoneRows.isEmpty），正常缓存下本过滤与不过滤等价；显式过滤防御
/// 未来缓存构建变化产生空分区。详情模式不消费本函数（全量渲染，零改动）；
/// 未命名键行的隐藏由视图不渲染簇分区实现（本函数与缓存函数均不改数据）。
public func popoverVisibleZoneSections(_ sections: [ThermalZoneSection]) -> [ThermalZoneSection] {
    sections.filter { !$0.rows.isEmpty }
}

/// 异常行判定（只看异常）：过期／读取失败／拒绝访问；
/// 有效／采样中／暂停／不支持不算异常（不支持是停用，不是故障）。
public func isThermalAnomaly(_ row: ThermalSensorRow) -> Bool {
    switch row.state {
    case .expired, .readFailure, .accessDenied: return true
    default: return false
    }
}

/// 行过滤：搜索（名称／原始键／来源，大小写不敏感）、只看异常、
/// 按当前温度降序（无值行排最后，保持稳定顺序）。
public func filterThermalRows(_ rows: [ThermalSensorRow],
                              search: String = "",
                              anomaliesOnly: Bool = false,
                              sortByTemperatureDescending: Bool = false) -> [ThermalSensorRow] {
    var result = rows
    if !search.isEmpty {
        result = result.filter {
            $0.name.localizedCaseInsensitiveContains(search)
                || $0.rawKey.localizedCaseInsensitiveContains(search)
                || $0.source.localizedCaseInsensitiveContains(search)
        }
    }
    if anomaliesOnly {
        result = result.filter { isThermalAnomaly($0) }
    }
    if sortByTemperatureDescending {
        result = result.enumerated().sorted { lhs, rhs in
            switch (lhs.element.currentValue, rhs.element.currentValue) {
            case (let a?, let b?): return a > b
            case (.some, .none): return true
            case (.none, .some): return false
            case (.none, .none): return lhs.offset < rhs.offset
            }
        }.map { $0.element }
    }
    return result
}

// MARK: - UI-04 展开状态（可测类型）

/// 温度行／分区展开状态（任务 UI-04，设计 D6；可测类型，ThermalView 经
/// @State 消费——视图 @State 无法直接单测，状态操作抽取于此）。
/// - 行展开集合以 MetricID 为键：D6「稳定身份用 MetricID，不能用排序后的
///   行号」——排序／过滤改变行顺序或可见性，但不改变 MetricID，展开状态
///   不随行重排或过滤丢失（过滤掉行后状态仍在，清空筛选恢复可见）。
/// - 分区／簇折叠沿用既有标识（分区名／「未命名键」／簇前缀）：视图分区
///   为显示层 ThermalZone 口径；SensorGroup 为数据层分组口径（定义于
///   Sources/MonitorKit，只读依赖；全部 °C 温度行同组，不能作分区折叠键，
///   行→组归属经 ThermalSensorRow.group 只读消费）。
/// - 收藏不入本类型：MonitorModel.favoriteSensorIDs（模型级 Set<MetricID>，
///   天然跨视图持久；切换经 toggleFavorite）。
public struct ThermalExpansionState: Equatable {
    /// 行展开集合（MetricID 为键；D6 稳定身份）。
    public private(set) var expandedRowIDs: Set<MetricID>
    /// 分区折叠集合（默认展开；键为分区名／「未命名键」）。
    public private(set) var collapsedSections: Set<String>
    /// 未命名簇展开集合（默认折叠；键为簇前缀）。
    public private(set) var expandedClusters: Set<String>

    public init(expandedRowIDs: Set<MetricID> = [],
                collapsedSections: Set<String> = [],
                expandedClusters: Set<String> = []) {
        self.expandedRowIDs = expandedRowIDs
        self.collapsedSections = collapsedSections
        self.expandedClusters = expandedClusters
    }

    // MARK: 行展开（MetricID 为键）

    /// 行是否展开。
    public func isRowExpanded(_ metricID: MetricID) -> Bool {
        expandedRowIDs.contains(metricID)
    }

    /// 设置行展开状态（幂等）。
    public mutating func setRowExpanded(_ metricID: MetricID, _ isExpanded: Bool) {
        if isExpanded { expandedRowIDs.insert(metricID) }
        else { expandedRowIDs.remove(metricID) }
    }

    /// 切换行展开状态（展开按钮消费；与收藏切换互不影响）。
    public mutating func toggleRowExpansion(_ metricID: MetricID) {
        setRowExpanded(metricID, !isRowExpanded(metricID))
    }

    // MARK: 分区折叠（默认展开）

    /// 分区是否展开（未折叠即展开）。
    public func isSectionExpanded(_ key: String) -> Bool {
        !collapsedSections.contains(key)
    }

    /// 设置分区折叠状态。
    public mutating func setSectionExpanded(_ key: String, _ isExpanded: Bool) {
        if isExpanded { collapsedSections.remove(key) }
        else { collapsedSections.insert(key) }
    }

    // MARK: 未命名簇展开（默认折叠；搜索时强制展开）

    /// 簇是否展开：显式展开或搜索非空（搜索时强制展开以便检索，视图侧语义）。
    public func isClusterExpanded(_ prefix: String, searchNotEmpty: Bool) -> Bool {
        expandedClusters.contains(prefix) || searchNotEmpty
    }

    /// 设置簇展开状态。
    public mutating func setClusterExpanded(_ prefix: String, _ isExpanded: Bool) {
        if isExpanded { expandedClusters.insert(prefix) }
        else { expandedClusters.remove(prefix) }
    }
}

/// 温度统一格式化（任务 UI-04，设计 D6「保持一位小数，统一成 77.0°C，与截图
/// 整数的差异是为了保留现有精度」）：有限值 → `String(format: "%.1f°C", value)`；
/// nil／NaN／±∞ → 「—」（不造数）。纯数值格式化、不含状态语义——调用方必须
/// 先走原状态分支（失联收藏、过期等状态文案不被本函数覆盖）；统一
/// thermalValueText、候选最高温（摘要）、组内最高、60 秒峰值、最低、平均的
/// 数值格式化。
public func compactTemperature(_ value: Double?) -> String {
    guard let value, value.isFinite else { return "—" }
    return String(format: "%.1f°C", value)
}

/// 温度行当前值文案：失联收藏注明不可读；有效按一位小数加 °C；
/// 其余状态显示「—（状态）」或「采样中」（设计 §3：失败标明原因，不造数）。
/// UI-04：状态分支先行且保留（失联／过期等文案不被覆盖）；.valid 分支的
/// 数值格式化委托 compactTemperature（D6 统一「77.0°C」）。
public func thermalValueText(_ row: ThermalSensorRow) -> String {
    if row.isLostFavorite { return "—（收藏失联，不可读）" }
    switch row.state {
    case .valid:
        return compactTemperature(row.currentValue)
    case .sampling: return "采样中"
    case .expired: return "—（过期）"
    case .unsupported: return "—（不可用）"
    case .accessDenied: return "—（拒绝访问）"
    case .readFailure: return "—（读取失败）"
    case .paused: return "—（暂停）"
    }
}

/// 系统热状态是否严重／危急（H3：始终突出显示）。
public func isSevereThermalState(_ text: String?) -> Bool {
    guard let text else { return false }
    return text.contains("严重") || text.contains("危急")
}

/// H3 健康提示文本：严重／危急始终返回提示（不受列表过滤影响）；其余返回 nil。
/// 首版不做健康总分／推送告警；不凭通用阈值宣称硬件损坏。
public func thermalAlertText(thermalState: String?) -> String? {
    guard isSevereThermalState(thermalState), let thermalState else { return nil }
    return "系统热状态：\(thermalState)——始终突出显示，不受列表过滤影响；不凭通用阈值宣称硬件损坏"
}

// MARK: - 硬件页呈现配置（任务 UI-09，设计 D9 修订 V1.2；任务 UI-10，设计 D10 V1.3 增量修订；任务 UI-11，设计 D11 V1.4 增量修订）

/// 硬件页（风扇＋温度）呈现配置：默认值＝详情窗口现状——详情窗口调用点
/// `HardwareView(model: model)`（MacHealthMonitorApp.swift 装配）不改一行也能
/// 编译、行为零变化；菜单栏弹窗以 `.popover` 装配。
/// D9 修订 V1.2（UI-09）：隐藏筛选控制行（搜索 TextField、只看异常、按当前
/// 温度排序 Toggle）与风扇／温度分区间 Divider，收紧分区间距与内容内边距。
/// D10 V1.3（UI-10，增量修订仅三条，其余一律维持 V1.2）：
/// - ①风扇进度条恢复：条开关拆分为 showsFanBars／showsThermalBars——弹窗
///   模式风扇行渲染 MonitorProgressBar（与详情窗口同形，仍经 visibleFanFraction
///   显示层门槛：降级态不画、真零空轨）；温度条维持隐藏（本次未要求恢复，不动）。
/// - ②分区间隔收紧：sectionSpacing 6→2、zoneListSpacing 3→1（较 V1.2 现状
///   明显更紧的定值，构成与校准依据见 UI-10 报告）。
/// - ③传感器行简化：showsSensorDetails=false——弹窗模式每个温度传感器行仅
///   展示「名称＋当前温度」，不渲染收藏按钮、展开详情按钮、小趋势（TrendView）、
///   60 秒最高与展开区；无效值沿用 thermalValueText 现有占位语义（不造数）；
///   分区、传感器、分区头与热状态提示全部保留。
/// D11 V1.4（UI-11，增量修订仅一条，其余一律维持 V1.3）：
/// - ①showsSensorDetails=false（弹窗）时，行内原始键次级标注（TVDG／Tg0R
///   等，及未命名键「未命名」标注）一并去除——弹窗行仅「名称＋当前温度」；
///   showsSensorDetails=true（详情窗口）标注保留（零改动）。不新增配置项，
///   复用既有 showsSensorDetails 开关（名称／当前温度／占位语义不受影响）。
/// 展示元素与数据口径与详情窗口一致（除 D10③行简化外）：分组命名、逐台
/// RPM、60 秒最高、小趋势、收藏、展开（详情模式）、严重热状态提示、过期／
/// 失联「—」口径、过滤语义（详情模式搜索／筛选照常工作）。纯数据结构
/// （Equatable、可测试）；视图只读消费。间距数值依据（设计稿第 2 节锚点：
/// 温度行基线差 24 pt／风扇名称行 42 pt 为上界；「较 V1.0 弹窗明显更密」）：
/// - contentPadding 16→8：V1.0 弹窗为 ScrollView 内容 padding 16；8 不超过
///   锚点「左右普通内容留白约 12 pt」（设计稿第 2 节允许差异列）且明显更紧。
/// - sectionSpacing 12→6→2（V1.3 再收紧）：V1.0 为 ScrollView VStack spacing
///   12；Divider 移除后 V1.2 为 6 pt；V1.3 取 2 pt——风扇→温度分区间边界
///   较 V1.2 明显更紧（构成与依据见 UI-10 报告）。
/// - thermalBlockSpacing 6→4（V1.3 不变）：ThermalView 内部（顶部摘要↔控制行
///   ↔分区列表）间距；非分区间间隔，不在 D10②范围。
/// - zoneListSpacing 5→3→1（V1.3 再收紧）：V1.0 为 5、V1.2 为 3；V1.3 取
///   1 pt——温度分区内各分区段间隔较 V1.2 明显更紧（DisclosureGroup 固有
///   标签／内容间距不计入，自定义 DisclosureGroupStyle 不在本任务范围）。
/// - sensorRowSpacing 3→0（V1.3 不变）：V1.2 依据行高由小趋势决定（24 pt
///   锚点）；V1.3 弹窗行不再渲染小趋势（D10③），行高由名称／值行决定
///   （约 16–17 pt），行距维持 0（D10 未要求改行距，不动）。
/// - fanRowMinHeight 42→34＋fanListSpacing 6 不变：名称行（13 pt≈16 pt）＋
///   间距 2＋RPM 行（11 pt≈13–14 pt）内容约 31–32 pt，取 34 留 2–3 pt 余量；
///   风扇名称行基线间距＝34＋6＝40 pt ≤ 锚点 42 pt（V1.0 为 42＋6＝48 pt）。
///   列表间距保持 6 使分区标题／横幅／更新时间不与行贴死。
public struct HardwarePresentation: Equatable, Sendable {
    /// 是否渲染筛选控制行（搜索 TextField、只看异常、按当前温度排序 Toggle）。
    /// 详情窗口 true（过滤语义照常工作）；弹窗模式 false（D9 修订 V1.2 ②）。
    public let showsFilterControls: Bool
    /// 是否渲染风扇进度条（FanView MonitorProgressBar）。详情窗口 true；弹窗
    /// 模式 true（D10 V1.3 ①：风扇进度条恢复，与详情窗口同形，仍经
    /// visibleFanFraction 显示层门槛——降级态不画、真零空轨）。
    public let showsFanBars: Bool
    /// 是否渲染温度条（ThermalView thermalBarFraction 使用处）。详情窗口
    /// true；弹窗模式 false（D9 修订 ①隐藏；D10 V1.3 ①确认维持隐藏——本次
    /// 未要求恢复，不动）。
    public let showsThermalBars: Bool
    /// 是否渲染传感器行详情（60 秒最高、小趋势 TrendView、收藏按钮、展开
    /// 详情按钮与展开区）。详情窗口 true（D6 全保留）；弹窗模式 false
    /// （D10 V1.3 ③：行仅展示「名称＋当前温度」，无效值沿用 thermalValueText
    /// 现有占位语义，不造数）。
    public let showsSensorDetails: Bool
    /// 是否渲染滚动区内风扇分区与温度分区间 Divider。详情窗口 true；弹窗模式
    /// false（D9 修订 ③：移除分隔线及其外围多余留白）。
    public let showsSectionDivider: Bool
    /// 滚动区内容内边距（pt）。详情窗口 16（V1.0 现状）；弹窗模式 8
    /// （≤锚点约 12 pt 且较 V1.0 明显更紧）。
    public let contentPadding: CGFloat
    /// 滚动区主 VStack 分区（FanView↔ThermalView）间距（pt）。详情窗口 12
    /// （V1.0 现状）；弹窗模式 2（V1.2 为 6；D10 V1.3 ②进一步收紧，较
    /// V1.2 现状明显更紧）。
    public let sectionSpacing: CGFloat
    /// ThermalView 内部 VStack 间距（pt：顶部摘要↔控制行↔分区列表）。详情
    /// 窗口 6（V1.0 现状）；弹窗模式 4（D10 V1.3 不变——非分区间间隔）。
    public let thermalBlockSpacing: CGFloat
    /// 分区列表（zoneSectionsList）间距（pt）。详情窗口 5（V1.0 现状）；
    /// 弹窗模式 1（V1.2 为 3；D10 V1.3 ②进一步收紧，较 V1.2 现状明显更紧）。
    public let zoneListSpacing: CGFloat
    /// 分区行区（sectionRows）行间距（pt）。详情窗口 3（V1.0 现状）；弹窗
    /// 模式 0（D9 修订 V1.2 定值，D10 V1.3 不变；V1.3 弹窗行不再渲染小趋势，
    /// 行高改由名称／值行决定，详见类型注释）。
    public let sensorRowSpacing: CGFloat
    /// FanView 内部 VStack 间距（pt）。详情窗口 6（V1.0 现状）；弹窗模式 6
    /// （不变——风扇行经 fanRowMinHeight 收紧，标题／横幅／更新时间保持
    /// 6 pt 间距，避免整体零间距贴死）。
    public let fanListSpacing: CGFloat
    /// 单台风扇行最小高度（pt）。详情窗口 MonitorStyle.fanRowHeight＝42
    /// （V1.0 现状，D1 锚点）；弹窗模式 34（名称＋RPM 双行内容约 31–32 pt，
    /// 留 2–3 pt 余量；名称行基线间距＝34＋fanListSpacing＝40 pt ≤ 锚点
    /// 42 pt，详见类型注释）。
    public let fanRowMinHeight: CGFloat

    /// 默认配置：详情窗口现状（V1.0 排布与行为零变化；详情调用点零改动）。
    public static let detail = HardwarePresentation(
        showsFilterControls: true,
        showsFanBars: true,
        showsThermalBars: true,
        showsSensorDetails: true,
        showsSectionDivider: true,
        contentPadding: 16,
        sectionSpacing: 12,
        thermalBlockSpacing: 6,
        zoneListSpacing: 5,
        sensorRowSpacing: 3,
        fanListSpacing: 6,
        fanRowMinHeight: MonitorStyle.fanRowHeight)

    /// 菜单栏弹窗配置（D9 修订 V1.2＋D10 V1.3 增量修订三条；各值依据见
    /// 类型注释与任务报告）。
    public static let popover = HardwarePresentation(
        showsFilterControls: false,
        showsFanBars: true,
        showsThermalBars: false,
        showsSensorDetails: false,
        showsSectionDivider: false,
        contentPadding: 8,
        sectionSpacing: 2,
        thermalBlockSpacing: 4,
        zoneListSpacing: 1,
        sensorRowSpacing: 0,
        fanListSpacing: 6,
        fanRowMinHeight: 34)

    // fanRowMinHeight 默认值用字面量 42（＝MonitorStyle.fanRowHeight，D1 锚点）：
    // public 声明的默认参数不得引用 internal 符号（MonitorStyle 为 internal，
    // swiftc 访问控制限制）；.detail 静态量仍直接引用 MonitorStyle.fanRowHeight，
    // 两者数值一致（PanelTests 断言 HardwarePresentation() 与 .detail 逐字段相等）。
    public init(showsFilterControls: Bool = true,
                showsFanBars: Bool = true,
                showsThermalBars: Bool = true,
                showsSensorDetails: Bool = true,
                showsSectionDivider: Bool = true,
                contentPadding: CGFloat = 16,
                sectionSpacing: CGFloat = 12,
                thermalBlockSpacing: CGFloat = 6,
                zoneListSpacing: CGFloat = 5,
                sensorRowSpacing: CGFloat = 3,
                fanListSpacing: CGFloat = 6,
                fanRowMinHeight: CGFloat = 42) {
        self.showsFilterControls = showsFilterControls
        self.showsFanBars = showsFanBars
        self.showsThermalBars = showsThermalBars
        self.showsSensorDetails = showsSensorDetails
        self.showsSectionDivider = showsSectionDivider
        self.contentPadding = contentPadding
        self.sectionSpacing = sectionSpacing
        self.thermalBlockSpacing = thermalBlockSpacing
        self.zoneListSpacing = zoneListSpacing
        self.sensorRowSpacing = sensorRowSpacing
        self.fanListSpacing = fanListSpacing
        self.fanRowMinHeight = fanRowMinHeight
    }
}

// MARK: - 温度视图（H1）

/// 温度详情区（H1）：只读 MonitorModel 快照派生数据，不持有硬件句柄。
/// UI-24 点 5（V24 已确认设计）：主界面渲染层——控件行（搜索／只看异常／按当前
/// 温度排序）整体移除，显示全部温度传感器且不过滤不排序。UI-26（V26）：CPU
/// 分区内传感器固定顺序更新为文档键序（Performance Core 1–10 → Super Core
/// 1–5；分区内排序唯一权威在 buildThermalZoneSections 共享排序，主界面与弹窗
/// 一致；渲染层副本重排与其同序、幂等）。弹窗温度面板用 CompactThermalPanel、
/// 悬浮窗用 FloatingPanel，均不引用本视图；HardwareView（含旧 FanView 引用）
/// 为死代码原样保留。
public struct ThermalView: View {
    @ObservedObject public var model: MonitorModel
    /// 呈现配置（任务 UI-09，D9 修订 V1.2；任务 UI-10，D10 V1.3）：默认
    /// .detail＝详情窗口现状（行为零变化）；弹窗以 .popover 收紧排布（隐藏
    /// 控制行与温度条、传感器行简化为名称＋当前温度、收紧分区间隔；其余
    /// 展示元素与数据口径不变）。
    public var presentation: HardwarePresentation
    // UI-24 点 5（V24 已确认设计）：控件行移除——searchText／anomaliesOnly／
    // sortByTemperature 三个视图状态不再存在（不过滤、不排序、显示全部传感器）；
    // showsFilterControls 属性本身零改动（HardwarePresentation 共享配置、
    // PanelTests 单测保留），仅本视图不再渲染它。
    /// UI-04（设计 D6）：行／分区展开状态集中于可测类型 ThermalExpansionState
    /// （行展开以 MetricID 为键——排序／过滤不漂移；分区／簇沿用既有标识；
    /// 收藏在 MonitorModel 模型级，不入本状态）。
    @State private var expansionState = ThermalExpansionState()
    /// V2.2：未命名键总段标识。
    private static let unnamedAllKey = "未命名键"
    /// UI-26（V26 已确认设计）：CPU 分区固定显示秩（原始键）＝文档 CPU 键序
    /// （Performance Core 1–10：Tm04…Tm2D；Super Core 1–5：Tp04…Tp0j；
    /// TGPro映射清单-展示版.md 行 1–15）。与 thermalZoneDocumentKeyOrder[.cpu]
    /// 同序（分区内排序唯一权威在 buildThermalZoneSections 共享排序；本渲染层
    /// 重排与其一致、幂等无冲突，防御秩外键）。秩外键保持相对顺序排后（稳定）。
    private static let cpuFixedOrderKeys: [String] = [
        "Tm04", "Tm0G", "Tm0R", "Tm0a", "Tm0j", "Tm1Q", "Tm1c", "Tm1o",
        "Tm21", "Tm2D", "Tp04", "Tp0G", "Tp0R", "Tp0a", "Tp0j"]

    public init(model: MonitorModel,
                presentation: HardwarePresentation = .detail) {
        self.model = model
        self.presentation = presentation
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: presentation.thermalBlockSpacing) {
            topSummary
            // UI-24 点 5（V24 已确认设计）：控制行（搜索 TextField、「只看异常」
            // Toggle、「按当前温度排序」Toggle）整体移除——三者都不再渲染（用户
            // 明确：移除选项、不过滤、不排序），显示全部温度传感器。
            zoneSectionsList
        }
    }

    /// 顶部：候选最高温（V2.1：键→部件映射未核实，明确标候选）、对应部件
    /// （原始键，映射未核实不猜部件）、采样时间、系统热状态。
    private var topSummary: some View {
        HStack(spacing: 16) {
            Label("候选最高温：\(peakText)", systemImage: "thermometer.medium")
            Label("对应部件：\(peakComponentText)", systemImage: "cpu")
            Label("采样时间：\(thermalPeakTimeText(model.snapshot?[.thermalPeak]))",
                  systemImage: "clock")
            Label("系统热状态：\(model.snapshot?.thermalState ?? "—")",
                  systemImage: "exclamationmark.shield")
        }
        .font(.callout)
    }

    /// 候选最高温文案：thermal.peak 有效且值有限按一位小数加 °C；否则「—」
    /// （不造数；失败／过期不当实时——3A 状态承载）。UI-04：状态分支先行，
    /// 数值格式化委托 compactTemperature（D6 统一「77.0°C」）。
    private var peakText: String {
        guard let peakMetric = model.snapshot?[.thermalPeak],
              peakMetric.state == .valid else { return "—" }
        return compactTemperature(peakMetric.value)
    }

    /// 对应部件：3A 最高温指标的胜出原始键；无则「—」（映射未核实，不猜部件）。
    private var peakComponentText: String {
        peakComponentKey(model.snapshot?[.thermalPeak]) ?? "—"
    }

    /// TG Pro 式分区折叠列表（V2.2）：命名分区（CPU／内存／存储／电池／其他
    /// 传感器）＋未命名键簇（按前缀分组，全部展示）。行／分区／簇／尺度均读
    /// MonitorModel 每快照缓存（O(1) 读取，本次渲染各取一次）；每段过滤行只
    /// 计算一次（段展开时才构建，DisclosureGroup 内容惰性求值）。
    /// UI-13（D13①）：弹窗模式（showsSensorDetails=false）仅渲染命名分区
    /// （popoverVisibleZoneSections）；未命名键行与「未命名键」簇分区不渲染；
    /// 详情模式全量保留（零改动）。占位文案按缓存原值（sections／clusters）
    /// 判定：全部为未命名行而隐藏时不显示「暂无温度来源」（有来源、仅按
    /// D13 隐藏，不谎称无来源）；两缓存皆空（确无来源）才显示占位。
    private var zoneSectionsList: some View {
        let scale = thermalScale
        let sections = model.thermalZoneSections
        let clusters = model.thermalUnnamedClusters
        // D13①：弹窗模式隐藏未命名（复用 showsSensorDetails=false 既有门禁，
        // 与 UI-10③／UI-11① 同口径；不新增配置项）。
        let popoverMode = !presentation.showsSensorDetails
        let visibleSections = popoverMode ? popoverVisibleZoneSections(sections) : sections
        return VStack(alignment: .leading, spacing: presentation.zoneListSpacing) {
            ForEach(visibleSections, id: \.zone) { section in
                DisclosureGroup(isExpanded: sectionExpansionBinding(section.zone.rawValue)) {
                    // UI-26：CPU 分区固定顺序重排（渲染副本，不改共享缓存；
                    // 键序与共享排序一致、幂等）；其余分区原样。见 displayRows(for:)。
                    sectionRows(displayRows(for: section), scale: scale)
                } label: {
                    zoneLabel(section)
                }
            }
            // 未命名键簇分区仅详情模式渲染（D13①；详情全量保留零改动）。
            if !popoverMode {
                unnamedClustersSection(clusters, scale: scale)
            }
            if sections.isEmpty && clusters.isEmpty {
                Text("暂无温度来源（无来源不生成部件）")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
        }
    }

    /// UI-26（V26 已确认设计）：分区渲染行——CPU 分区固定顺序重排（Performance
    /// Core 1–10 → Super Core 1–5，cpuFixedOrderKeys 文档键序）；其余分区原样
    /// 返回。UI-24 点 5 的渲染层重排机制保留，固定秩更新为 V26 文档 CPU 键序；
    /// 与 buildThermalZoneSections 共享排序（thermalZoneDocumentKeyOrder[.cpu]）
    /// 同序、幂等无冲突——分区内排序唯一权威在共享缓存构建处（主界面与弹窗
    /// 一致的基础），本处为渲染层防御（秩外键排后、稳定）。重排经 sorted 生成
    /// 渲染副本（值语义），不改动 MonitorModel 每快照缓存 thermalZoneSections。
    /// 弹窗温度面板用 CompactThermalPanel（不引用本视图，读同一共享缓存）。
    private func displayRows(for section: ThermalZoneSection) -> [ThermalSensorRow] {
        guard section.zone == .cpu else { return section.rows }
        return section.rows.enumerated().sorted { lhs, rhs in
            let l = Self.cpuFixedOrderKeys.firstIndex(of: lhs.element.rawKey)
                ?? Self.cpuFixedOrderKeys.count
            let r = Self.cpuFixedOrderKeys.firstIndex(of: rhs.element.rawKey)
                ?? Self.cpuFixedOrderKeys.count
            if l != r { return l < r }
            return lhs.offset < rhs.offset
        }.map { $0.element }
    }

    /// 温度条尺度：读 MonitorModel 每快照缓存（thermalBarScale 每帧一次；
    /// 数据驱动：当前快照有效温度最低／最高；无有效值 nil 不画条）。
    private var thermalScale: (minimum: Double, maximum: Double)? {
        model.thermalBarScaleCache
    }

    /// 未命名键簇总段（V2.2）：默认展开（簇头可见计数）；各簇默认折叠、
    /// 搜索时强制展开——全部键成簇列出（不隐藏），标「未命名」。
    @ViewBuilder
    private func unnamedClustersSection(_ clusters: [ThermalClusterSection],
                                        scale: (minimum: Double, maximum: Double)?) -> some View {
        let total = clusters.reduce(0) { $0 + $1.rows.count }
        if total > 0 {
            DisclosureGroup(isExpanded: sectionExpansionBinding(Self.unnamedAllKey)) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(clusters, id: \.prefix) { cluster in
                        DisclosureGroup(isExpanded: clusterExpansionBinding(cluster.prefix)) {
                            sectionRows(cluster.rows, scale: scale)
                        } label: {
                            Text("\(cluster.prefix) 簇（未命名，\(cluster.rows.count) 个）")
                                .font(.subheadline)
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text("未命名键（按簇分组，全部展示）")
                        .font(.headline)
                    Text("共 \(total) 个（键→部件映射未核实，不猜名）")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    /// 分区标题：分区名＋有效／总数＋段内最高值（紧凑）。
    private func zoneLabel(_ section: ThermalZoneSection) -> some View {
        HStack(spacing: 8) {
            Text(section.zone.rawValue)
                .font(.headline)
            Text("有效 \(section.rows.filter { $0.currentValue != nil }.count)／共 \(section.rows.count)")
                .font(.caption)
                .foregroundColor(.secondary)
            if let highest = peak(section.rows.map { $0.currentValue }) {
                Text("最高 \(compactTemperature(highest))")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    /// 单段行区（V2.2）：段内行原样渲染，不触发全量行重建。
    /// UI-24 点 5（V24 已确认设计）：主界面温度区控件行移除——不再搜索过滤、
    /// 不再「只看异常」、不再按当前温度排序，全部行按原样渲染（filterThermalRows
    /// 纯函数本身零改动，单测保留）。
    private func sectionRows(_ rows: [ThermalSensorRow],
                             scale: (minimum: Double, maximum: Double)?) -> some View {
        // UI-24 点 5：不过滤、不排序（控件行移除），全部行按原样渲染。
        let visible = rows
        return VStack(alignment: .leading, spacing: presentation.sensorRowSpacing) {
            ForEach(visible, id: \.metricID) { row in
                sensorRow(row, scale: scale)
            }
            if visible.isEmpty {
                Text("无匹配行").font(.caption).foregroundColor(.secondary)
            }
        }
    }

    /// 分区段／未命名总段折叠绑定（默认展开；UI-04：状态经
    /// ThermalExpansionState 维护）。
    private func sectionExpansionBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { expansionState.isSectionExpanded(key) },
            set: { isExpanded in
                expansionState.setSectionExpanded(key, isExpanded)
            })
    }

    /// 未命名簇折叠绑定（默认折叠；UI-04：状态经 ThermalExpansionState 维护）。
    /// UI-24 点 5（V24 已确认设计）：搜索控件行移除，searchNotEmpty 恒为 false
    /// （原「搜索时强制展开」语义随控件一并移除；簇默认折叠语义不变）。
    private func clusterExpansionBinding(_ prefix: String) -> Binding<Bool> {
        Binding(
            get: { expansionState.isClusterExpanded(prefix, searchNotEmpty: false) },
            set: { isExpanded in
                expansionState.setClusterExpanded(prefix, isExpanded)
            })
    }

    /// 传感器行（任务 UI-04，设计 D6；任务 UI-10，设计 D10 V1.3 ③行简化）：
    /// 名称与当前值在前；60 秒峰值、紧凑小趋势、收藏星与展开在后——名称与
    /// 数字之间不插入收藏星、箭头或图表。行级展开以 MetricID 为键（D6 稳定
    /// 身份，不用排序后行号），经独立展开按钮控制（UI-03 FanView 模式，避免
    /// DisclosureGroup 默认缩进叠加），与收藏星独立命中、不互相触发；展开显示
    /// 最低、平均、原始键、来源、时间和状态。数值格式化统一 compactTemperature
    /// （D6「77.0°C」；字体经 MonitorStyle 常量：值 13 pt 粗体＋等宽数字、
    /// 名称 13 pt 常规、辅助 11 pt——D2／Ruling 15）。温度条保留数据驱动尺度
    /// （不造阈值；无有效值不画条）。V2.2：显示名——命中权威映射显示友好名
    /// （原始键作次要信息）；未命中保持原始键并标「未命名」；失联收藏保留
    /// 名称（既有语义不变）。D10 V1.3 ③（弹窗模式 showsSensorDetails=false）：
    /// 行仅展示「名称＋当前温度」——不渲染收藏按钮、展开详情按钮、小趋势
    /// （TrendView）、60 秒最高与展开区；无效值沿用 thermalValueText 现有
    /// 占位语义（不造数）；名称块（友好名／原始键＋「未命名」标注）为名称
    /// 语义，保留。详情模式（默认）全部元素不变。
    /// D11 V1.4 ①（UI-11）：弹窗模式行内原始键次级标注（TVDG／Tg0R 等，及
    /// 未命名键「未命名」标注）不渲染——行仅名称＋当前温度；详情模式
    /// （showsSensorDetails=true）次级标注保留（零改动）。
    /// UI-13 D13④（UI-13）：弹窗模式改名传感器（TV11→SSD）名称行补「名称
    /// 来源：TG Pro 2.103」悬停语义（sensorNameLabel）；名称渲染逻辑（名称
    /// 文本／字体／宽度）两分支一致，仅悬停标注差异；详情模式不附 help
    /// （详情窗口零改动）。
    private func sensorRow(_ row: ThermalSensorRow,
                           scale: (minimum: Double, maximum: Double)?) -> some View {
        let parts: (primary: String, secondary: String?)
        if row.isLostFavorite {
            parts = (row.name, nil)
        } else {
            parts = SensorCatalog.displayParts(forKey: row.rawKey)
        }
        let isExpanded = expansionState.isRowExpanded(row.metricID)
        return VStack(alignment: .leading, spacing: 2) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    // 名称在前（D6：名称与数字之间不插星／箭头／图表）。
                    VStack(alignment: .leading, spacing: 1) {
                        sensorNameLabel(parts, rawKey: row.rawKey)
                        // 次级标注（原始键／「未命名」）仅详情模式渲染
                        // （D11 V1.4 ①：弹窗行仅名称＋当前温度；详情零改动）。
                        if presentation.showsSensorDetails, let secondary = parts.secondary {
                            Text(secondary)
                                .font(.caption2)
                                .foregroundColor(MonitorStyle.textSecondary)
                        }
                    }
                    // 当前值：13 pt 粗体＋等宽数字（D2「当前数值及单位」；
                    // Ruling 15：UI-04 温度读数适用 13 pt 粗体）。无效值沿用
                    // thermalValueText 现有占位语义（D10 V1.3 ③：不造数）。
                    // UI-27 点④：按阈值分层着色（MonitorStyle.
                    // thermalValueAccentColor——>95 红、>90 浅红、>80 浅橙；
                    // nil／其余回退 textPrimary 不着色）；字体保留粗体。
                    Text(thermalValueText(row))
                        .font(MonitorStyle.valueFont)
                        .foregroundColor(MonitorStyle.thermalValueAccentColor(value: row.currentValue) ?? MonitorStyle.textPrimary)
                        .frame(minWidth: 100, alignment: .trailing)
                    // 以下次列与行尾元素仅详情模式渲染（D6 保留项）；弹窗
                    // 模式不渲染（D10 V1.3 ③：行仅名称＋当前温度）。
                    if presentation.showsSensorDetails {
                        // 次列：60 秒峰值＋紧凑小趋势（D6「次列保留 60 秒峰值和
                        // 紧凑小趋势」；格式化统一 compactTemperature）。
                        Text("60s 最高：\(compactTemperature(row.peak60))")
                            .font(MonitorStyle.auxiliaryFont)
                            .foregroundColor(MonitorStyle.textSecondary)
                        TrendView(points: row.points60,
                                  now: model.trendNow ?? 0,
                                  chartHelp: "来源：\(row.source)；单位：°C；窗口 60 秒")
                            .frame(width: 96, height: 24)
                        Spacer(minLength: 0)
                        // 行尾：收藏星＋独立展开按钮（D6「行尾保留收藏与展开」；
                        // 独立命中区域，互不触发——对照 UI-03 FanView 模式）。
                        Button {
                            model.toggleFavorite(row.metricID)
                        } label: {
                            Image(systemName: row.isFavorite ? "star.fill" : "star")
                        }
                        .buttonStyle(.plain)
                        .help(row.isFavorite ? "取消收藏" : "收藏（失联后保留名称并注明不可读）")
                        Button {
                            expansionState.toggleRowExpansion(row.metricID)
                        } label: {
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isExpanded
                            ? "收起 \(parts.primary) 详情"
                            : "展开 \(parts.primary) 详情")
                        .help(isExpanded
                            ? "收起详情"
                            : "展开详情（最低／平均／原始键／来源／时间／状态）")
                    } else {
                        Spacer(minLength: 0)
                    }
                }
                // 温度条：宽度相对当前快照有效温度范围（数据驱动尺度，不造阈值；
                // 无有效值不画条、不伪造；键→部件映射未核实，仅供相对对比）。
                // 弹窗模式不渲染（D9 修订 V1.2 ①；D10 V1.3 ①确认维持隐藏）；
                // 详情模式照常。
                if presentation.showsThermalBars,
                   let fraction = thermalBarFraction(current: row.currentValue, scale: scale) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(Color.secondary.opacity(0.15))
                            Rectangle()
                                .fill(Color.accentColor)
                                .frame(width: geo.size.width * CGFloat(fraction))
                        }
                        .clipShape(Capsule())
                    }
                    .frame(height: 4)
                    .frame(maxWidth: 240, alignment: .leading)
                    .help("温度条：相对当前快照有效温度范围（最低 \(scale.map { String(format: "%.1f", $0.minimum) } ?? "—")°C／最高 \(scale.map { String(format: "%.1f", $0.maximum) } ?? "—")°C）；键→部件映射未核实，仅供相对对比")
                }
            }
            // 展开区（独立展开按钮控制，避免 DisclosureGroup 默认缩进叠加）：
            // 最低、平均、原始键、来源、时间、状态（D6 保留项；格式化统一
            // compactTemperature；辅助信息 11 pt——D2）。弹窗模式不渲染
            // （D10 V1.3 ③：行仅名称＋当前温度；展开按钮已移除，展开不可达）。
            if presentation.showsSensorDetails, isExpanded {
                VStack(alignment: .leading, spacing: 2) {
                    Text("最低：\(compactTemperature(row.minimum60))")
                    Text("平均：\(compactTemperature(row.mean60))")
                    Text("原始键：\(row.rawKey)")
                    Text("来源：\(row.source)")
                    Text("时间：单调秒 \(row.sampledAt.map(String.init) ?? "尚未采样")")
                    Text("状态：\(row.state.rawValue)")
                }
                .font(MonitorStyle.auxiliaryFont)
                .foregroundColor(MonitorStyle.textSecondary)
            }
        }
    }

    /// 传感器名称标签（UI-13，D13④）：弹窗模式改名传感器（命中
    /// SensorCatalog.nameSourceNote，当前仅 TV11→SSD）附「名称来源：
    /// TG Pro 2.103」悬停语义；其余传感器与详情模式不附 help（详情窗口
    /// 零改动）。名称渲染逻辑（文本／字体／最小宽度）两分支一致；悬停
    /// 提示仅补名称来源语义，既有来源／采样／未核实声明由展开区、温度条、
    /// TrendView 承载，不动。
    @ViewBuilder
    private func sensorNameLabel(_ parts: (primary: String, secondary: String?),
                                 rawKey: String) -> some View {
        if !presentation.showsSensorDetails,
           let note = SensorCatalog.nameSourceNote(forKey: rawKey) {
            Text(parts.primary)
                .font(MonitorStyle.nameFont)
                .foregroundColor(MonitorStyle.textPrimary)
                .frame(minWidth: 120, alignment: .leading)
                .help(note)
        } else {
            Text(parts.primary)
                .font(MonitorStyle.nameFont)
                .foregroundColor(MonitorStyle.textPrimary)
                .frame(minWidth: 120, alignment: .leading)
        }
    }
}

// MARK: - 硬件页（H1＋H2 容器）

/// 硬件页：H1 温度＋H2 风扇（独立区域）。详情入口经 MacHealthMonitorApp 接入；
/// 只读快照，不持有硬件句柄（设计 §3）。
/// V2.2：TG Pro 式页序——风扇矩阵在前（Left Side／Right Side 转速＋上下限，
/// UI-13 D13② 2.103 现名），温度分区与未命名簇在后；排版收紧。
/// UI-04（设计 H3／A4）：严重／危急热状态提示渲染在滚动区外、仅一次——滚动
/// 与列表过滤不遮蔽严重提示（thermalAlertText 函数体与逻辑不变）；容器次序
/// FanView→Divider→ThermalView 沿用 UI-03，不重复添加 ScrollView。
public struct HardwareView: View {
    @ObservedObject public var model: MonitorModel
    /// 呈现配置（任务 UI-09，D9 修订 V1.2；任务 UI-10，D10 V1.3）：默认
    /// .detail＝详情窗口现状（MacHealthMonitorApp.swift 调用点零改动、行为
    /// 零变化）；菜单栏弹窗以 .popover 装配（隐藏控制行／温度条／分隔线、
    /// 传感器行简化为名称＋当前温度、风扇进度条恢复、收紧分区间隔；其余
    /// 展示元素与数据口径与详情窗口一致）。
    public var presentation: HardwarePresentation

    public init(model: MonitorModel,
                presentation: HardwarePresentation = .detail) {
        self.model = model
        self.presentation = presentation
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // H3／A4（任务 UI-04）：严重／危急热状态提示置于滚动区外、仅渲染
            // 一次（独立于列表过滤与搜索；滚动不遮蔽）——弹窗模式同样保留
            // （D9 修订 V1.2 共同保留项）。样式沿用原提示块；水平内边距随
            // 呈现配置（详情 16／弹窗 8）。
            if let alert = thermalAlertText(thermalState: model.snapshot?.thermalState) {
                Text(alert)
                    .font(.callout.weight(.semibold))
                    .foregroundColor(.red)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.1))
                    .cornerRadius(6)
                    .padding(.horizontal, presentation.contentPadding)
                    .padding(.top, 12)
            }
            ScrollView {
                // 分区与行间距经呈现配置（详情 12／弹窗 2；V1.2 弹窗为 6，
                // D10 V1.3 ②再收紧）。
                VStack(alignment: .leading, spacing: presentation.sectionSpacing) {
                    FanView(model: model, presentation: presentation)
                    // 风扇／温度分区间分隔线：弹窗模式移除（D9 修订 V1.2 ③，
                    // 含其外围多余留白——经 sectionSpacing 收紧一并处理）；
                    // 详情模式照常。
                    if presentation.showsSectionDivider {
                        Divider()
                    }
                    ThermalView(model: model, presentation: presentation)
                }
                // 内容内边距经呈现配置（详情 16＝V1.0 现状／弹窗 8）。
                .padding(presentation.contentPadding)
            }
        }
        .navigationTitle("温度与风扇")
    }
}
