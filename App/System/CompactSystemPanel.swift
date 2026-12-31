import SwiftUI
import MonitorKit

// 菜单栏弹窗「系统状态」紧凑面板（任务 ui16；用户已确认 V1.0 方案 B）。
// 审查修复（review16 ui16-sol.md，基线 f8ecfca）落实：
// - high-02：断档分段阈值由协调器只读打戳的实际调度周期推导
//   （compactTrendGapThreshold：周期＋2 秒），正常 5 秒／2 秒／1 秒节奏连续可见，
//   跨缺测断开；不改采样频率、不新增循环；
// - medium-01：GPU 绿青双线同图——驱动报告利用率序列登记历史
//   （MonitorModel.ingest）并按百分数与内存÷总量×100 统一单位同图；超总量或
//   非法点不画；
// - medium-02：段顺序 CPU→GPU→内存；12 pt 标题行名称左、等宽数值右＋下一行
//   整宽 5 pt 细条；趋势图上方常驻短彩色标识、系列名与「60 秒」；左右 16 pt
//   内边距；百分比固定 0–100 尺度、轻微渐变填充、细线无坐标轴；
// - medium-03：内存单行「已用估算／总量」＋右侧百分比＋9 pt 连续分段条＋四行
//   色块名称与右侧容量；估算超总量不展示矛盾结果，分项缺失为「—」；
// - high-01：测试类型错误修正见各测试文件（accuracy 仅标量、元组数组不比空）。
// 排布依据会话参考图与任务口径：
// - 紧凑三段（CPU／GPU／内存），每段居中小号蓝色标题＋段间细分隔线；
// - 行文案 12 pt、数值右对齐等宽数字（monospacedDigit）；
// - 内存分段条 9 pt：蓝（锁定）／红（活跃）／紫（压缩）／灰（剩余）＋四行容量；
// - 原生材质深浅适配：颜色全部取系统语义色（systemBlue 等），不写死浅色值；
// - 尽量一屏自适应：内容紧凑；滚动兜底为外层单一 ScrollView（UI-17B 裁定①，
//   本面板内部 ScrollView 已移除）；
// - 趋势真实 60 秒：复用 HistoryManager 定长历史（MonitorModel.ingest 登记），
//   断档不连线（trendSegments 按实际周期阈值分段），非有效值显示「—」不造数；
// - 口径标注（硬约束）：GPU 利用率／在用内存标「驱动报告、时间窗未知、非全机
//   利用率／驻留」，长口径说明放悬停不占正文；内存「锁定＋活跃＋压缩」标估算、
//   其余标剩余而非真实空闲；GPU 内存趋势按总物理内存归一化并在说明中写明；
// - 数据零改动：只读同一 MonitorModel 快照；旧指标语义不变（详情显示零改动）；
//   紧凑拓扑未核实时 CPU 分组回退总使用率（cpu.total），不猜百分比。
// 未验证：无头环境不触渲染（本机 CLT 无 Xcode），视觉与深浅色以 tmp 离屏预览
// 与运行态验收补充。

// MARK: - 纯函数与常量（可测试）

/// 内存分段（UI-16）：name 与图例同名（锁定／活跃／压缩／剩余）；bytes 为该段字节量；
/// fraction 为占实际物理总量的比例（分母＝memory.totalBytes，已验证静态事实）。
struct CompactMemorySegment: Equatable, Sendable {
    let name: String
    let bytes: Double
    let fraction: Double
}

/// 图例与分段顺序（固定）：蓝＝锁定、红＝活跃、紫＝压缩、灰＝剩余。
let compactMemoryLegendNames = ["锁定", "活跃", "压缩", "剩余"]

/// 估算和（锁定＋活跃＋压缩）：任一缺失返回 nil（不造数）；用于「已用（估算）」行。
func compactEstimatedMemoryBytes(wiredBytes: Double?, activeBytes: Double?,
                                 compressedBytes: Double?) -> Double? {
    guard let wiredBytes, let activeBytes, let compressedBytes else { return nil }
    guard wiredBytes.isFinite, activeBytes.isFinite, compressedBytes.isFinite,
          wiredBytes >= 0, activeBytes >= 0, compressedBytes >= 0 else { return nil }
    return wiredBytes + activeBytes + compressedBytes
}

/// 内存分段（以实际物理总量为分母）：锁定／活跃／压缩之和标估算，其余标剩余而非
/// 真实空闲。守卫（缺一即 nil，不画条、不造数）：总量缺失／非有限／非正；任一分项
/// 缺失／非有限／负；估算和超过总量（口径不一致）。剩余＝总量−估算和。
func compactMemorySegments(totalBytes: Double?, wiredBytes: Double?, activeBytes: Double?,
                           compressedBytes: Double?) -> [CompactMemorySegment]? {
    guard let totalBytes, totalBytes.isFinite, totalBytes > 0 else { return nil }
    guard let wiredBytes, let activeBytes, let compressedBytes else { return nil }
    guard wiredBytes.isFinite, activeBytes.isFinite, compressedBytes.isFinite,
          wiredBytes >= 0, activeBytes >= 0, compressedBytes >= 0 else { return nil }
    let estimated = wiredBytes + activeBytes + compressedBytes
    guard estimated <= totalBytes else { return nil }
    let remaining = totalBytes - estimated
    let parts: [(String, Double)] = [("锁定", wiredBytes), ("活跃", activeBytes),
                                     ("压缩", compressedBytes), ("剩余", remaining)]
    return parts.map { CompactMemorySegment(name: $0.0, bytes: $0.1,
                                             fraction: $0.1 / totalBytes) }
}

/// 负载文案（1／5／15 分钟）：两位小数不加百分号（formatLoad 同口径），以「 / 」
/// 连接；单路缺失／非有效该路显示「—」（不造数）。
func compactLoadText(_ metrics: [Metric]) -> String {
    let ids = ["load.1min", "load.5min", "load.15min"]
    let parts = ids.map { rawID -> String in
        guard let metric = metrics.first(where: { $0.id.rawValue == rawID }),
              metric.state == .valid, let value = metric.value, value.isFinite else { return "—" }
        return formatLoad(value)
    }
    return parts.joined(separator: " / ")
}

/// CPU 趋势计划（UI-16）：紧凑拓扑可核实→分组双线序列（cpu.level.util.0／1，
/// 橙／蓝同图）；未验证→回退总使用率单线（cpu.total）。序列标识供历史读取。
func compactCPUTrendPlanIDs(compactVerified: Bool) -> [String] {
    compactVerified ? [compactCPUGroupIDPrefix + "0", compactCPUGroupIDPrefix + "1"]
                    : ["cpu.total"]
}

/// 紧凑拓扑未验证回退文案（CPU 段辅助行）。
let compactCPUFallbackNote = "分组映射未验证，回退总使用率"

/// GPU 内存趋势口径说明（帮助与辅助行）：按总物理内存归一化＋驱动报告口径。
let compactGPUMemoryTrendHelpNote = "GPU 内存趋势：驱动报告在用 ÷ 总物理内存（按总物理内存"
    + "归一化）；驱动报告口径，时间窗未知，非全机驻留"

/// 断档分段阈值（审查修复 high-02）：由协调器只读打戳的实际调度周期
/// （Metric.expectedSampleIntervalSeconds）推导，阈值＝周期＋2 秒——吸收整秒
/// 抖动与读取耗时取整，正常节奏（相邻秒差 ≤ 周期＋2）连续一段；超过阈值即明显
/// 缺采，不连线。元数据缺失回退 1 秒（一秒粒度语义）。不改变采样频率。
func compactTrendGapThreshold(expectedIntervalSeconds: Int?) -> Int {
    guard let interval = expectedIntervalSeconds, interval > 0 else { return 1 }
    return interval + 2
}

/// GPU 内存趋势百分数序列（审查修复 medium-01：统一单位）：驱动报告在用字节
/// ÷ 总物理内存 × 100，与利用率百分数同单位（0–100）同图可比。守卫：总量缺失／
/// 非有限／非正返回空；非有限、负或超总量的点过滤（不画不造数）。
func compactGPUMemoryPercentTrendPoints(
    _ points: [(second: Int, value: Double)], totalBytes: Double?
) -> [(second: Int, value: Double)] {
    guard let totalBytes, totalBytes.isFinite, totalBytes > 0 else { return [] }
    return points.filter { $0.value.isFinite && $0.value >= 0 && $0.value <= totalBytes }
        .map { (second: $0.second, value: $0.value / totalBytes * 100) }
}

/// 面板段顺序（审查修复 medium-02，参考图自上而下）：CPU→GPU→内存。
let compactPanelSectionOrder = ["CPU", "GPU", "内存"]

/// 趋势图上方常驻窗口标识（审查修复 medium-02）：不依赖悬停说明。
let compactTrendWindowLabel = "最近 60 秒"

/// 有效字节量（展示守卫）：有限且非负才返回，其余 nil（显示「—」不造数）。
func compactValidBytes(_ value: Double?) -> Double? {
    guard let value, value.isFinite, value >= 0 else { return nil }
    return value
}

/// 内存四行容量文案（审查修复 medium-03）：按固定图例顺序（锁定／活跃／压缩／
/// 剩余）返回容量文案；锁定／活跃／压缩取各自分项有效读数（缺失显示「—」）；
/// 剩余仅在分段守卫通过（口径一致）时显示容量，否则「—」（估算超总量不展示
/// 矛盾结果）。分项可用仍展示，缺失为「—」。
func compactMemoryRowCapacities(segments: [CompactMemorySegment]?, wiredBytes: Double?,
                                activeBytes: Double?, compressedBytes: Double?) -> [String] {
    [compactValidBytes(wiredBytes), compactValidBytes(activeBytes),
     compactValidBytes(compressedBytes)].map { displayBytes($0) }
        + [segments?.last.map { displayBytes($0.bytes) } ?? "—"]
}

// MARK: - 紧凑面板组件

/// 段标题：居中、小号、蓝色（系统语义色，深浅适配）。
private struct CompactSectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color(nsColor: .systemBlue))
            .frame(maxWidth: .infinity)
    }
}

/// 紧凑行：标签左、数值右对齐等宽（12 pt）；help 为悬停口径说明。
private struct CompactValueRow: View {
    let label: String
    let value: String
    var help: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
        .frame(minHeight: 18)
        .help(help ?? "")
    }
}

/// 比例条行（审查修复 medium-02，参考图）：12 pt 标题行名称左、等宽数值右；
/// 下一行整宽 5 pt 圆角细条。fraction 为 nil／越界不画条（不伪造比例）；
/// 长口径说明不进正文，放 help 悬停。
private struct CompactBarRow: View {
    let label: String
    let value: String
    let fraction: Double?
    let color: Color
    var help: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(value)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
            bar
                .frame(height: 5)
        }
        .frame(minHeight: 18)
        .help(help ?? "")
    }

    /// 整宽 5 pt 细条（通栏）：轨道＋准入比例填充。
    private var bar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(Color.secondary.opacity(0.15))
                if let fraction, fraction.isFinite, fraction > 0, fraction <= 1 {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(color)
                        .frame(width: geo.size.width * fraction)
                }
            }
        }
    }
}

/// 内存分段条：9 pt 高、蓝／红／紫／灰四段（颜色按名取系统语义色）。
/// segments 为 nil（守卫不通过）时整条不显示（不伪造分段）；图例改为四行
/// 容量行（CompactMemoryLegendRows，审查修复 medium-03）。
private struct CompactMemorySegmentBar: View {
    let segments: [CompactMemorySegment]?

    static func color(for name: String) -> Color {
        switch name {
        case "锁定": return Color(nsColor: .systemBlue)
        case "活跃": return Color(nsColor: .systemRed)
        case "压缩": return Color(nsColor: .systemPurple)
        default: return Color(nsColor: .systemGray)
        }
    }

    var body: some View {
        if let segments, !segments.isEmpty {
            GeometryReader { geo in
                HStack(spacing: 1) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(Self.color(for: segment.name))
                            .frame(width: max(0, geo.size.width * segment.fraction))
                    }
                }
            }
            .frame(height: 9)
            .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
        }
    }
}

/// 内存图例四行（审查修复 medium-03，参考图）：色块＋名称左、等宽容量右；
/// 容量缺失显示「—」（compactMemoryRowCapacities 守卫，不造数）。
private struct CompactMemoryLegendRows: View {
    let capacities: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(compactMemoryLegendNames.enumerated()), id: \.offset) { index, name in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(CompactMemorySegmentBar.color(for: name))
                        .frame(width: 10, height: 8)
                    Text(name)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Text(capacities[index])
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
            }
        }
    }
}

/// 趋势图上方常驻标识（审查修复 medium-02，参考图）：每序列短彩色标识＋系列名，
/// 右侧窗口标识（含「60 秒」）；不依赖悬停说明。
private struct CompactTrendHeader: View {
    let series: [(color: Color, name: String)]
    let windowLabel: String

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(series.enumerated()), id: \.offset) { _, entry in
                HStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(entry.color)
                        .frame(width: 10, height: 3)
                    Text(entry.name)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(windowLabel)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
        }
    }
}

/// 多序列折线趋势：真实时间坐标、断档不连线（trendSegments 按 gapThreshold 分段，
/// 阈值由实际调度周期推导，审查修复 high-02）、空序列只画背景；百分比固定
/// 0–100 尺度（防止微小抖动放大）；背景轻微渐变填充、细线无坐标轴。
private struct CompactLineChart: View {
    let series: [(color: Color, points: [(second: Int, value: Double)])]
    let now: Int
    let windowSeconds: Int
    let gapThreshold: Int
    let help: String

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: [Color.secondary.opacity(0.10),
                                        Color.secondary.opacity(0.02)],
                               startPoint: .top, endPoint: .bottom)
                ForEach(Array(series.enumerated()), id: \.offset) { _, entry in
                    ForEach(Array(trendSegments(entry.points, gapThreshold: gapThreshold)
                        .enumerated()), id: \.offset) { _, segment in
                        linePath(for: segment, in: geo.size)
                            .stroke(entry.color, style: StrokeStyle(lineWidth: 1.5,
                                                                    lineJoin: .round))
                    }
                }
            }
        }
        .help(help)
    }

    private func linePath(for segment: [(second: Int, value: Double)],
                          in size: CGSize) -> Path {
        var path = Path()
        guard segment.count > 1, size.width > 0, size.height > 0 else { return path }
        // 百分比固定 0–100：值域由序列守卫保证在界内（利用率采集器校验、内存
        // 百分数序列过滤超总量点），不按数据极差自动缩放（防微小抖动放大）。
        let minValue = 0.0
        let maxValue = 100.0
        let span = maxValue - minValue
        let windowStart = now - windowSeconds
        for (index, point) in segment.enumerated() {
            let xRatio = Double(point.second - windowStart) / Double(windowSeconds)
            // 固定值域下 span 恒为正（0–100），直接归一化。
            let yRatio = (point.value - minValue) / span
            let coordinate = CGPoint(x: xRatio * size.width, y: (1 - yRatio) * size.height)
            if index == 0 {
                path.move(to: coordinate)
            } else {
                path.addLine(to: coordinate)
            }
        }
        return path
    }
}

// MARK: - 紧凑面板

/// 菜单栏弹窗系统状态紧凑面板（UI-16）：只读同一 MonitorModel 快照，不持有硬件
/// 句柄、不新增采集循环（采样频率零改动）。UI-17B（裁定①）：仅移除内部
/// ScrollView 包装（外层 MenuPopoverContent 整页单一 ScrollView 兜底），内容
/// 结构、段顺序（CPU→GPU→内存）、行、样式零改动。
public struct CompactSystemPanel: View {
    @ObservedObject public var model: MonitorModel

    public init(model: MonitorModel) {
        self.model = model
    }

    public var body: some View {
        // UI-17B 裁定①：移除内部 ScrollView（外层 MenuPopoverContent 整页单一
        // ScrollView 滚动兜底）；内容结构、段顺序、样式零改动。
        VStack(alignment: .leading, spacing: 10) {
            // 审查修复 medium-02：段顺序固定 CPU→GPU→内存（参考图自上而下）。
            ForEach(compactPanelSectionOrder, id: \.self) { section in
                if section == "CPU" {
                    cpuSection
                } else if section == "GPU" {
                    gpuSection
                } else {
                    memorySection
                }
                if section != compactPanelSectionOrder.last {
                    Divider()
                }
            }
        }
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: CPU 段

    private var cpuSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            CompactSectionTitle(text: "CPU")
            if compactTopologyVerified {
                ForEach(Array(levelMetrics.enumerated()), id: \.offset) { index, metric in
                    CompactBarRow(label: cpuGroupRowLabel(groupIndex: index,
                                                           perfLevels: model.staticInfo.perfLevels),
                                  value: percentText(metric),
                                  fraction: progressBarFraction(for: metric),
                                  color: groupColor(index),
                                  help: metricHelpText(metric))
                }
            } else {
                CompactBarRow(label: "总使用率",
                              value: percentText(metric(MetricID(rawValue: "cpu.total"))),
                              fraction: progressBarFraction(for: metric(MetricID(rawValue: "cpu.total"))),
                              color: Color.accentColor,
                              help: metricHelpText(metric(MetricID(rawValue: "cpu.total"))))
                Text(compactCPUFallbackNote)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            CompactTrendHeader(series: cpuTrendSeries.map { (color: $0.color, name: $0.name) },
                               windowLabel: compactTrendWindowLabel)
            CompactLineChart(series: cpuTrendSeries.map { (color: $0.color, points: $0.points) },
                             now: model.trendNow ?? 0,
                             windowSeconds: 60,
                             gapThreshold: cpuTrendGapThreshold,
                             help: "来源：\(compactCPUTrendPlanIDs(compactVerified: compactTopologyVerified).joined(separator: "、"))；"
                                 + "单位：%（固定 0–100）；窗口 60 秒；断档不连线；非有效值不画")
                .frame(height: 48)
            CompactValueRow(label: "热状态",
                            value: model.snapshot?.thermalState ?? "—",
                            help: "来源：ProcessInfo.thermalState（订阅变化）；首次未知显示「—」")
            CompactValueRow(label: "负载 1／5／15",
                            value: compactLoadText(loadMetrics),
                            help: "来源：getloadavg（1／5／15 分钟平均负载，两位小数，不加百分号）")
            CompactValueRow(label: "运行时长",
                            value: uptimeText,
                            help: "来源：kern.boottime（当前时间减开机时刻，包含休眠；时钟异常不显示负数）")
        }
    }

    /// 分组配色（UI-16「橙蓝两组」）：层级 0 橙、层级 1 蓝；更多层级回退次要色。
    private func groupColor(_ index: Int) -> Color {
        switch index {
        case 0: return Color.orange
        case 1: return Color.blue
        default: return Color.secondary
        }
    }

    private var levelMetrics: [Metric] {
        (model.snapshot?.metrics ?? [])
            .filter { $0.id.rawValue.hasPrefix(compactCPUGroupIDPrefix) }
            .sorted { coreIndex($0) < coreIndex($1) }
    }

    private func coreIndex(_ metric: Metric) -> Int {
        Int(metric.id.rawValue.dropFirst(compactCPUGroupIDPrefix.count)) ?? Int.max
    }

    /// 紧凑拓扑是否可核实：存在分组指标且非「不可用」状态（采样中亦视为已核实，
    /// 等待基线帧；不可用＝未核实回退路径）。
    private var compactTopologyVerified: Bool {
        !levelMetrics.isEmpty
            && levelMetrics.allSatisfy { $0.state != .unsupported }
    }

    /// CPU 趋势序列（含图例系列名，审查修复 medium-02）：可核实＝真实层级名双线，
    /// 未核实＝总使用率单线。
    private var cpuTrendSeries: [(color: Color, name: String,
                                  points: [(second: Int, value: Double)])] {
        let verified = compactTopologyVerified
        let plan = compactCPUTrendPlanIDs(compactVerified: verified)
        return plan.enumerated().map { index, rawID in
            let color: Color = verified ? groupColor(index) : Color.accentColor
            let name: String
            if verified {
                if let levels = model.staticInfo.perfLevels, levels.indices.contains(index) {
                    name = levels[index].name
                } else {
                    name = "层级 \(index)"
                }
            } else {
                name = "总使用率"
            }
            return (color: color, name: name,
                    points: trendPoints(for: MetricID(rawValue: rawID)))
        }
    }

    /// CPU 趋势断档阈值：取当前帧 CPU 序列的只读周期元数据（审查修复 high-02）。
    private var cpuTrendGapThreshold: Int {
        let plan = compactCPUTrendPlanIDs(compactVerified: compactTopologyVerified)
        let interval = plan.compactMap {
            model.snapshot?[MetricID(rawValue: $0)]?.expectedSampleIntervalSeconds
        }.first
        return compactTrendGapThreshold(expectedIntervalSeconds: interval)
    }

    private func trendPoints(for id: MetricID) -> [(second: Int, value: Double)] {
        guard let trendNow = model.trendNow else { return [] }
        return model.historyManager.history(for: id)?.points(at: trendNow) ?? []
    }

    private var loadMetrics: [Metric] {
        let ids: Set<String> = ["load.1min", "load.5min", "load.15min"]
        return (model.snapshot?.metrics ?? []).filter { ids.contains($0.id.rawValue) }
    }

    private var uptimeText: String {
        guard let boot = model.staticInfo.bootTime,
              let seconds = uptimeSeconds(now: Date(), bootTime: boot) else { return "—" }
        return formatUptime(seconds: seconds)
    }

    private func percentText(_ metric: Metric?) -> String {
        guard let metric, metric.state == .valid, let value = metric.value else { return "—" }
        return displayPercent(value)
    }

    // MARK: 内存段

    private var memorySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            CompactSectionTitle(text: "内存")
            // 审查修复 medium-03：单行摘要「已用估算／总量」＋右侧百分比；估算超
            // 总量或分项缺失时百分比与条为「—」／不画（不展示矛盾结果）。
            CompactBarRow(label: "已用（估算）\(displayBytes(estimatedMemoryBytes))"
                            + " / \(displayBytes(validValue(.memoryTotalBytes)))",
                          value: memorySummaryPercentText,
                          fraction: memorySummaryFraction,
                          color: Color(nsColor: .systemBlue),
                          help: "来源：host_statistics64 wire_count／active_count／"
                              + "compressor_page_count × 页大小；口径为估算（活动监视器对照未完成）；"
                              + "剩余＝物理总量−估算和，非真实空闲口径；估算和超总量不展示矛盾百分比")
            CompactMemorySegmentBar(segments: memorySegments)
            CompactMemoryLegendRows(capacities: compactMemoryRowCapacities(
                segments: memorySegments,
                wiredBytes: validValue(.memoryWiredBytes),
                activeBytes: validValue(.memoryActiveBytes),
                compressedBytes: validValue(.memoryCompressedBytes)))
        }
    }

    private var memorySegments: [CompactMemorySegment]? {
        compactMemorySegments(totalBytes: validValue(.memoryTotalBytes),
                              wiredBytes: validValue(.memoryWiredBytes),
                              activeBytes: validValue(.memoryActiveBytes),
                              compressedBytes: validValue(.memoryCompressedBytes))
    }

    private var estimatedMemoryBytes: Double? {
        compactEstimatedMemoryBytes(wiredBytes: validValue(.memoryWiredBytes),
                                    activeBytes: validValue(.memoryActiveBytes),
                                    compressedBytes: validValue(.memoryCompressedBytes))
    }

    /// 摘要行条比例：仅分段守卫通过（口径一致）时返回，否则 nil 不画条。
    private var memorySummaryFraction: Double? {
        guard let total = validValue(.memoryTotalBytes), total > 0,
              let estimated = estimatedMemoryBytes, estimated <= total else { return nil }
        return estimated / total
    }

    /// 摘要行百分比文案：口径不一致或分项缺失显示「—」（不展示矛盾结果）。
    private var memorySummaryPercentText: String {
        guard let fraction = memorySummaryFraction else { return "—" }
        return displayPercent(fraction * 100)
    }

    // MARK: GPU 段

    private var gpuSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            CompactSectionTitle(text: "GPU")
            // 审查修复 medium-02：行标签简短（口径详情放悬停，不占正文）。
            CompactBarRow(label: "GPU（驱动报告）",
                          value: percentText(metric(.gpuDriverReportedUtilization)),
                          fraction: progressBarFraction(for: metric(.gpuDriverReportedUtilization)),
                          color: Color(nsColor: .systemGreen),
                          help: metricHelpText(metric(.gpuDriverReportedUtilization))
                              + "\n口径：驱动报告，时间窗未知，非全机利用率")
            CompactBarRow(label: "GPU 内存（驱动在用）",
                          value: gpuMemoryRowValue,
                          fraction: inUseFraction,
                          color: Color(nsColor: .systemCyan),
                          help: metricHelpText(metric(.gpuDriverReportedInUseBytes))
                              + "\n" + compactGPUMemoryTrendHelpNote)
            // 审查修复 medium-01：绿青双线同图——利用率百分数与内存÷总量×100
            // 统一单位；超总量或非法点不画（compactGPUMemoryPercentTrendPoints）。
            CompactTrendHeader(series: gpuTrendSeries.map { (color: $0.color, name: $0.name) },
                               windowLabel: compactTrendWindowLabel)
            CompactLineChart(series: gpuTrendSeries.map { (color: $0.color, points: $0.points) },
                             now: model.trendNow ?? 0,
                             windowSeconds: 60,
                             gapThreshold: gpuTrendGapThreshold,
                             help: compactGPUMemoryTrendHelpNote
                                 + "；GPU 利用率驱动报告、时间窗未知、非全机利用率；"
                                 + "窗口 60 秒；百分比固定 0–100；断档不连线；非有效值不画")
                .frame(height: 48)
        }
    }

    /// GPU 趋势序列（审查修复 medium-01）：绿＝驱动报告利用率百分数、青＝内存
    /// 在用÷总物理内存×100；同图统一百分数单位。
    private var gpuTrendSeries: [(color: Color, name: String,
                                  points: [(second: Int, value: Double)])] {
        [
            (color: Color(nsColor: .systemGreen), name: "GPU 利用率",
             points: trendPoints(for: .gpuDriverReportedUtilization)),
            (color: Color(nsColor: .systemCyan), name: "GPU 内存",
             points: gpuMemoryPercentTrendPoints),
        ]
    }

    /// GPU 内存趋势百分数序列：按总物理内存归一化×100（总量无效返回空，不造数）。
    private var gpuMemoryPercentTrendPoints: [(second: Int, value: Double)] {
        compactGPUMemoryPercentTrendPoints(trendPoints(for: .gpuDriverReportedInUseBytes),
                                           totalBytes: validValue(.memoryTotalBytes))
    }

    /// GPU 趋势断档阈值：取驱动报告序列的只读周期元数据（审查修复 high-02）。
    private var gpuTrendGapThreshold: Int {
        compactTrendGapThreshold(expectedIntervalSeconds:
            model.snapshot?[.gpuDriverReportedUtilization]?.expectedSampleIntervalSeconds
            ?? model.snapshot?[.gpuDriverReportedInUseBytes]?.expectedSampleIntervalSeconds)
    }

    /// 驱动报告在用行数值：字节量＋（口径一致时）占比百分数；均缺失显示「—」。
    private var gpuMemoryRowValue: String {
        let bytes = displayBytes(validValue(.gpuDriverReportedInUseBytes))
        guard let fraction = inUseFraction else { return bytes }
        return "\(bytes)  \(displayPercent(fraction * 100))"
    }

    /// 驱动报告在用占物理总量比例（条准入）：总量与在用均有效、总量为正、在用非负
    /// 且不超过总量才画条；其余 nil（不伪造比例）。
    private var inUseFraction: Double? {
        guard let total = validValue(.memoryTotalBytes), total > 0,
              let inUse = validValue(.gpuDriverReportedInUseBytes),
              inUse >= 0, inUse <= total else { return nil }
        return inUse / total
    }

    // MARK: 数据访问（只读快照）

    private func metric(_ id: MetricID) -> Metric? {
        model.snapshot?[id]
    }

    /// 有效读数（仅状态有效且值有限）；其余 nil（视图显示「—」不造数）。
    private func validValue(_ id: MetricID) -> Double? {
        guard let metric = model.snapshot?[id], metric.state == .valid,
              let value = metric.value, value.isFinite else { return nil }
        return value
    }
}
