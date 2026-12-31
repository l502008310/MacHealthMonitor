import SwiftUI
import MonitorKit

// 详情窗右列「弹窗同款」紧凑段（任务 ui19；用户已确认 V19 设计，任务裁定：
// 右列＝CPU／GPU／内存／风扇四段弹窗同款）。
// 背景与实现方式（任务白名单预案）：CompactSystemPanel／CompactThermalPanel 的
// 段组件（CompactSectionTitle／CompactValueRow／CompactBarRow／
// CompactMemorySegmentBar／CompactMemoryLegendRows／CompactTrendHeader／
// CompactLineChart 等）均为该文件 private（文件私有），无法跨文件复用；两文件
// 属零改动硬边界（一字不改），故本文件新建同款组件（Detail* 前缀），行文案、
// 守卫、悬停帮助文案、颜色与口径与弹窗文件逐字一致。纯函数全部复用既有实现
// （compactLoadText／compactMemorySegments／compactEstimatedMemoryBytes／
// compactMemoryRowCapacities／compactValidBytes／compactTrendGapThreshold／
// compactGPUMemoryPercentTrendPoints／compactCPUTrendPlanIDs／compactFanRowValueText
// 与 displayPercent／displayBytes／metricHelpText／progressBarFraction／
// cpuGroupRowLabel／trendSegments／uptimeSeconds／formatUptime），不复制口径。
// 数据零改动：四段只读同一 MonitorModel 每快照缓存（model.snapshot／
// historyManager／fanRows，O(1) 读取），不持有硬件句柄、不新增采集／定时器／
// 订阅／网络／权限；不造数规则与弹窗一致（缺失「—」、守卫不过不画条／不画段、
// 非有效值不入趋势）。
// 与弹窗的唯一差异：本文件组件供详情窗右列消费（弹窗文件自身零改动）；段标题
// 文案与弹窗分段一致（CPU／GPU／内存／风扇）。
// 未验证：无头环境不触渲染（本机 CLT 无 Xcode），视觉与深浅色以运行态验收
// 补充（与 ui16／ui17 先例一致）。
// UI-20（V20 主界面调整；用户已确认，弹窗零改动硬边界）：
// - 主界面左右列交换（SystemView.cpuTwoColumn）：本文件四段改装配于左列、
//   S1 CPU 段（总使用率＋逐核条）居右；本文件组件命名与「右列」字样保留
//   历史命名，装配位置以 SystemView 为准；
// - 风扇段行改三列（名称左＋转速进度条中＋数值右）：新增 DetailFanBarRow，
//   进度条与「风扇矩阵」同款——MonitorProgressBar 经 visibleFanFraction 显示层
//   门槛（降级态不画／真零空轨／截断 [0,1]，不造数；两符号均 public 只读复用，
//   FanView.swift 零改动）；数值文案仍经 compactFanRowValueText 逐字不变、名称
//   悬停 help（SensorCatalog.nameSourceNote）保留、空占位文案不变；
// - DetailValueRow 与其余组件零改动（CPU／GPU／内存段消费方行为零变化）；
//   弹窗风扇段（CompactThermalPanel.fanSection）不加进度条（零改动硬边界）。
// UI-24（V24 主界面五点调整；用户 2026-12-30 逐条确认；仅点 3，弹窗／悬浮窗
// 零改动硬边界）：
// - 风扇段行改两行（仅 DetailFanBarRow 内部布局改）：第一行＝风扇名称＋转速
//   进度条——进度条紧贴名称（小间距、不甩到最右），名称列定宽 64 pt（最长
//   「Right Side」12 pt 系统字体实测约 57.8 pt），各风扇行进度条左端对齐；
//   第二行＝转速文案 value 落在名称正下方，字体小一号（12→11 pt），
//   monospacedDigit() 保留；行最小高度 18 pt 保留为最小高度（两行内容自然高出）；
//   悬停 help 保留（.help(help ?? "")）；
// - DetailFanSection 调用点传参（name／state／trusted／minimum／maximum／value／
//   help）与 compactFanRowValueText、SensorCatalog.nameSourceNote、空占位文案、
//   visibleFanFraction 显示层门槛接线口径不变。
// UI-25（V25 主界面两点调整；用户 2026-12-30 确认；仅 DetailFanBarRow，弹窗／悬浮窗
// 零改动硬边界）：
// - 风扇名称列定宽 64→96 pt、HStack spacing 6→8：进度条左缘落到 x=104，与 S1
//   PercentBarRow（标签列定宽 96 pt＋spacing 8；SystemView.swift 只读参考、零改动）
//   精确对齐；名称 12 pt 字体／.primary 保持，MonitorProgressBar 及其传参逐字不变；
// - 转速文案 value 颜色 .primary→.secondary（系统次要灰，名称保持 .primary 黑、
//   颜色区分）；.font(.system(size: 11)) 与 .monospacedDigit() 保持不变。

// MARK: - 弹窗同款组件（UI-19）

/// 段标题：居中、小号、蓝色（系统语义色，深浅适配）。
/// 与 CompactSystemPanel.CompactSectionTitle 同款（逐字）。
struct DetailSectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color(nsColor: .systemBlue))
            .frame(maxWidth: .infinity)
    }
}

/// 紧凑行：标签左、数值右对齐等宽（12 pt）；help 为悬停口径说明。
/// 与 CompactSystemPanel.CompactValueRow／CompactThermalPanel.CompactThermalRow
/// 同款（逐字）。
struct DetailValueRow: View {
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

/// 比例条行：12 pt 标题行名称左、等宽数值右；下一行整宽 5 pt 圆角细条。
/// fraction 为 nil／越界不画条（不伪造比例）；长口径说明不进正文，放 help 悬停。
/// 与 CompactSystemPanel.CompactBarRow 同款（逐字）。
struct DetailBarRow: View {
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
/// segments 为 nil（守卫不通过）时整条不显示（不伪造分段）。
/// 与 CompactSystemPanel.CompactMemorySegmentBar 同款（逐字）。
struct DetailMemorySegmentBar: View {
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

/// 内存图例四行：色块＋名称左、等宽容量右；容量缺失显示「—」
/// （compactMemoryRowCapacities 守卫，不造数）。
/// 与 CompactSystemPanel.CompactMemoryLegendRows 同款（逐字）。
struct DetailMemoryLegendRows: View {
    let capacities: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(compactMemoryLegendNames.enumerated()), id: \.offset) { index, name in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(DetailMemorySegmentBar.color(for: name))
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

/// 趋势图上方常驻标识：每序列短彩色标识＋系列名，右侧窗口标识（含「60 秒」）；
/// 不依赖悬停说明。与 CompactSystemPanel.CompactTrendHeader 同款（逐字）。
struct DetailTrendHeader: View {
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
/// 阈值由实际调度周期推导）、空序列只画背景；百分比固定 0–100 尺度（防止微小
/// 抖动放大）；背景轻微渐变填充、细线无坐标轴。与 CompactSystemPanel.CompactLineChart
/// 同款（逐字；复用 TrendView.swift 公开纯函数 trendSegments）。
struct DetailLineChart: View {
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

// MARK: - 右列四段（弹窗同款；只读同一 MonitorModel 快照）

/// 右列 CPU 段（UI-19，与 CompactSystemPanel.cpuSection 同款逐字）：分组条
/// （紧凑拓扑可核实）或总使用率条（未核实回退＋回退文案）＋60 秒趋势图＋
/// 热状态／负载 1／5／15／运行时长行；口径与悬停帮助文案与弹窗逐字一致。
struct DetailCPUSection: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DetailSectionTitle(text: "CPU")
            if compactTopologyVerified {
                ForEach(Array(levelMetrics.enumerated()), id: \.offset) { index, metric in
                    DetailBarRow(label: cpuGroupRowLabel(groupIndex: index,
                                                         perfLevels: model.staticInfo.perfLevels),
                                 value: percentText(metric),
                                 fraction: progressBarFraction(for: metric),
                                 color: groupColor(index),
                                 help: metricHelpText(metric))
                }
            } else {
                DetailBarRow(label: "总使用率",
                             value: percentText(metric(MetricID(rawValue: "cpu.total"))),
                             fraction: progressBarFraction(for: metric(MetricID(rawValue: "cpu.total"))),
                             color: Color.accentColor,
                             help: metricHelpText(metric(MetricID(rawValue: "cpu.total"))))
                Text(compactCPUFallbackNote)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            DetailTrendHeader(series: cpuTrendSeries.map { (color: $0.color, name: $0.name) },
                              windowLabel: compactTrendWindowLabel)
            DetailLineChart(series: cpuTrendSeries.map { (color: $0.color, points: $0.points) },
                            now: model.trendNow ?? 0,
                            windowSeconds: 60,
                            gapThreshold: cpuTrendGapThreshold,
                            help: "来源：\(compactCPUTrendPlanIDs(compactVerified: compactTopologyVerified).joined(separator: "、"))；"
                                + "单位：%（固定 0–100）；窗口 60 秒；断档不连线；非有效值不画")
                .frame(height: 48)
            DetailValueRow(label: "热状态",
                           value: model.snapshot?.thermalState ?? "—",
                           help: "来源：ProcessInfo.thermalState（订阅变化）；首次未知显示「—」")
            DetailValueRow(label: "负载 1／5／15",
                           value: compactLoadText(loadMetrics),
                           help: "来源：getloadavg（1／5／15 分钟平均负载，两位小数，不加百分号）")
            DetailValueRow(label: "运行时长",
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
            .sorted { levelIndex($0) < levelIndex($1) }
    }

    /// 分组指标核号解析（cpu.level.util.<N> 后缀；与 CompactSystemPanel 私有
    /// coreIndex 同口径；SystemView 顶层 coreIndex 为 cpu.core.* 前缀，不复用）。
    private func levelIndex(_ metric: Metric) -> Int {
        Int(metric.id.rawValue.dropFirst(compactCPUGroupIDPrefix.count)) ?? Int.max
    }

    /// 紧凑拓扑是否可核实：存在分组指标且非「不可用」状态（采样中亦视为已核实，
    /// 等待基线帧；不可用＝未核实回退路径）。
    private var compactTopologyVerified: Bool {
        !levelMetrics.isEmpty
            && levelMetrics.allSatisfy { $0.state != .unsupported }
    }

    /// CPU 趋势序列（含图例系列名）：可核实＝真实层级名双线，未核实＝总使用率单线。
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

    /// CPU 趋势断档阈值：取当前帧 CPU 序列的只读周期元数据。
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

    /// 运行时长（kern.boottime 口径，与弹窗／S2 单行一致）：不可读或时钟异常「—」。
    private var uptimeText: String {
        guard let boot = model.staticInfo.bootTime,
              let seconds = uptimeSeconds(now: Date(), bootTime: boot) else { return "—" }
        return formatUptime(seconds: seconds)
    }

    private func percentText(_ metric: Metric?) -> String {
        guard let metric, metric.state == .valid, let value = metric.value else { return "—" }
        return displayPercent(value)
    }

    private func metric(_ id: MetricID) -> Metric? {
        model.snapshot?[id]
    }
}

/// 右列 GPU 段（UI-19，与 CompactSystemPanel.gpuSection 同款逐字）：驱动报告
/// 利用率条＋在用内存条＋绿青双线趋势（利用率百分数与内存÷总量×100 统一单位）
/// ＋口径标注（驱动报告、时间窗未知、非全机利用率／驻留）。
struct DetailGPUSection: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DetailSectionTitle(text: "GPU")
            // 行标签简短（口径详情放悬停，不占正文）。
            DetailBarRow(label: "GPU（驱动报告）",
                         value: percentText(metric(.gpuDriverReportedUtilization)),
                         fraction: progressBarFraction(for: metric(.gpuDriverReportedUtilization)),
                         color: Color(nsColor: .systemGreen),
                         help: metricHelpText(metric(.gpuDriverReportedUtilization))
                             + "\n口径：驱动报告，时间窗未知，非全机利用率")
            DetailBarRow(label: "GPU 内存（驱动在用）",
                         value: gpuMemoryRowValue,
                         fraction: inUseFraction,
                         color: Color(nsColor: .systemCyan),
                         help: metricHelpText(metric(.gpuDriverReportedInUseBytes))
                             + "\n" + compactGPUMemoryTrendHelpNote)
            // 绿青双线同图——利用率百分数与内存÷总量×100 统一单位；超总量或
            // 非法点不画（compactGPUMemoryPercentTrendPoints）。
            DetailTrendHeader(series: gpuTrendSeries.map { (color: $0.color, name: $0.name) },
                              windowLabel: compactTrendWindowLabel)
            DetailLineChart(series: gpuTrendSeries.map { (color: $0.color, points: $0.points) },
                            now: model.trendNow ?? 0,
                            windowSeconds: 60,
                            gapThreshold: gpuTrendGapThreshold,
                            help: compactGPUMemoryTrendHelpNote
                                + "；GPU 利用率驱动报告、时间窗未知、非全机利用率；"
                                + "窗口 60 秒；百分比固定 0–100；断档不连线；非有效值不画")
                .frame(height: 48)
        }
    }

    /// GPU 趋势序列：绿＝驱动报告利用率百分数、青＝内存在用÷总物理内存×100；
    /// 同图统一百分数单位。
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

    /// GPU 趋势断档阈值：取驱动报告序列的只读周期元数据。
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

    private func percentText(_ metric: Metric?) -> String {
        guard let metric, metric.state == .valid, let value = metric.value else { return "—" }
        return displayPercent(value)
    }

    private func trendPoints(for id: MetricID) -> [(second: Int, value: Double)] {
        guard let trendNow = model.trendNow else { return [] }
        return model.historyManager.history(for: id)?.points(at: trendNow) ?? []
    }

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

/// 右列内存段（UI-19，与 CompactSystemPanel.memorySection 同款逐字）：单行摘要
/// 「已用（估算）／总量」＋右侧百分比＋9 pt 蓝红紫灰分段条＋图例四行容量；
/// 估算超总量或分项缺失时百分比与条为「—」／不画（不展示矛盾结果）。
struct DetailMemorySection: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DetailSectionTitle(text: "内存")
            // 单行摘要「已用估算／总量」＋右侧百分比；估算超总量或分项缺失时
            // 百分比与条为「—」／不画（不展示矛盾结果）。
            DetailBarRow(label: "已用（估算）\(displayBytes(estimatedMemoryBytes))"
                            + " / \(displayBytes(validValue(.memoryTotalBytes)))",
                         value: memorySummaryPercentText,
                         fraction: memorySummaryFraction,
                         color: Color(nsColor: .systemBlue),
                         help: "来源：host_statistics64 wire_count／active_count／"
                             + "compressor_page_count × 页大小；口径为估算（活动监视器对照未完成）；"
                             + "剩余＝物理总量−估算和，非真实空闲口径；估算和超总量不展示矛盾百分比")
            DetailMemorySegmentBar(segments: memorySegments)
            DetailMemoryLegendRows(capacities: compactMemoryRowCapacities(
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

    private func validValue(_ id: MetricID) -> Double? {
        guard let metric = model.snapshot?[id], metric.state == .valid,
              let value = metric.value, value.isFinite else { return nil }
        return value
    }
}

/// 风扇进度条行（UI-20；用户已确认 V20 设计；UI-24 点 3 改两行布局；UI-25
/// 微调）：第一行＝风扇名称＋转速进度条（进度条紧贴名称），第二行＝转速文案
/// 落在名称正下方。
/// 进度条与「风扇矩阵」（FanView.fanRow 右侧条）同款：MonitorProgressBar 经
/// visibleFanFraction 显示层门槛——降级态不画、真零转速空轨、有限值截断
/// [0,1]，不造数（门槛语义由 FanView.swift 公开纯函数承载，只读复用不改）；
/// 条为固定组件（156×16 pt）。UI-24：转速文案字体小一号（12→11 pt）落在名称
/// 正下方，monospacedDigit() 保留。UI-25（V25 已确认设计）：名称列定宽
/// 64→96 pt（最长「Right Side」12 pt 实测约 57.8 pt，96 pt 容纳无虞），HStack
/// spacing 6→8，进度条左缘落到 x=104，与 S1 PercentBarRow（标签列定宽 96 pt＋
/// spacing 8）精确对齐；转速文案 value 颜色 .primary→.secondary（系统次要灰），
/// 名称保持 .primary 黑、颜色区分。数值文案仍经 compactFanRowValueText 逐字
/// 不变（状态分支先行、上下限不可信回退占位）；名称悬停 help 保留
/// （SensorCatalog.nameSourceNote，D13④ 标注）；行最小高度 18 pt 保留为最小高度
/// （与 DetailValueRow 一致；两行内容自然高出，不裁切）。
struct DetailFanBarRow: View {
    let name: String
    let state: FanDisplayState
    let trusted: Bool
    let minimum: Double?
    let maximum: Double?
    let value: String
    var help: String? = nil

    var body: some View {
        // UI-24 点 3（V24 已确认设计）：两行布局——第一行＝风扇名称＋转速进度条；
        // 第二行＝转速文案 value 落在名称正下方，字体小一号（12→11 pt），
        // monospacedDigit() 保留。行最小高度 18 pt 保留为最小高度（两行内容自然
        // 高出）；悬停 help 保留。
        // UI-25（V25 已确认设计）：名称列定宽 64→96 pt、HStack spacing 6→8，进度条
        // 左缘落到 x=104，与 S1 PercentBarRow（标签列定宽 96 pt＋spacing 8）精确
        // 对齐；转速文案 value 颜色 .primary→.secondary（系统次要灰，本文件既有
        // 辅助色口径），名称保持 .primary 黑——名称黑、转速灰，颜色区分；字体
        // 11 pt 与 monospacedDigit() 保持不变。
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(name)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .frame(width: 96, alignment: .leading)
                // 转速进度条：风扇矩阵同款组件＋显示层门槛（降级态不画／真零空轨／
                // 截断 [0,1]；是否传值由 FanView.swift 公开函数先行排除，本组件只按
                // 结果绘制，不造数）。
                MonitorProgressBar(
                    fraction: visibleFanFraction(state: state, trusted: trusted,
                                                 minimum: minimum, maximum: maximum))
            }
            Text(value)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .frame(minHeight: 18)
        .help(help ?? "")
    }
}

/// 风扇段（UI-19；UI-20 行改三列进度条行）：名称左、转速进度条中、RPM
/// min–max 右（TG Pro 2.103 口径三值；上下限缺失／不可信回退「min–max
/// 不可用」，不造数；当前无效时 fanStatusText 四态占位经
/// compactFanRowValueText）；名称悬停沿用 D13④「名称来源：TG Pro 2.103」标注；
/// 空占位文案与弹窗逐字；弹窗风扇段（CompactThermalPanel.fanSection）不加
/// 进度条（零改动硬边界）。
/// UI-24 点 3（V24 已确认设计）：本段调用点传参（name／state／trusted／minimum／
/// maximum／value／help）与口径不变；DetailFanBarRow 内部布局改两行（名称＋进度条
/// 在上、转速文案在下），见该组件注释。
struct DetailFanSection: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DetailSectionTitle(text: "风扇")
            ForEach(model.fanRows, id: \.index) { row in
                DetailFanBarRow(name: row.name,
                                state: row.state,
                                trusted: row.boundsTrustworthy,
                                minimum: row.minimum,
                                maximum: row.maximum,
                                value: compactFanRowValueText(state: row.state, minimum: row.minimum, maximum: row.maximum, trustworthy: row.boundsTrustworthy),
                                help: SensorCatalog.nameSourceNote(forKey: "F\(row.index)Ac"))
            }
            if model.fanRows.isEmpty {
                Text("暂无风扇读数（未能探测或无来源，不造数）")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
