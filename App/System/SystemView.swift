import SwiftUI
import MonitorKit

// 系统页（任务 mac-health-2C，计划 2C 节；设计 §2.2 S1–S5 与「紧凑面板示意」）。
// 按「总览 → 分组 → 趋势 → 统计口径」组织：
// - 顶部常显：芯片、核心数量、系统自开机时长、热状态、最近更新时间（设计 §2.2）；
// - CPU 分组（S1）：总使用率、分组与逐核条形图；映射未验证时只显示组核数与原因，
//   不猜百分比（设计 §2.2 核心分组硬条件）；
// - 负载与运行时长（S2）：1／5／15 分钟平均负载（两位小数不加百分号）、运行时长
//   （天时分，含睡眠；时钟异常不显示负数）；
// - GPU 分组（S3）：利用率与全机驻留未核实（0A 能力清单）→ 显示不可用／「—」不造数；
//   驱动分配量单列，不冒充系统驻留；
// - 内存分组（S4）：已验证分项照常显示；已用／应用估算停用 → 显示不可用／「—」；
// - 压力与热状态（S5）：使用 Snapshot 的文本字段（2C 主控裁定接线）；首次未知显示
//   「—」，不按已用百分比推断。
// 图表用真实时间坐标（TrendView）；悬停显示来源、时间、单位与估算标志。
// 界面只读快照，不持有硬件句柄（设计 §3）。
// mh-v22b（V2.2）：
// - CPU 分组修复：分组行标签显示真实性能层级名＋核数（cpuGroupRowLabel，数据
//   取自 readPerfLevels 已验证静态事实，经 SystemStaticInfo.perfLevels 注入；
//   本机实测 hw.perflevel0=Super/5、hw.perflevel1=Performance/10），拓扑不可读
//   优雅回退「性能层级（拓扑不可读）」，不再显示「分组 0/1」类无意义编号；
//   分组利用率仍按映射未验证口径显示核数与原因（不猜百分比）。
// - 排版收紧：卡片间距／内距压缩、标签左对齐＋数值右对齐等宽（monospacedDigit）。
// UI-05（紧凑界面调整 V1.0，设计 D7 去卡片化）：
// - Card→MonitorSection、MetricRow→MonitorMetricRow（UI-01 固定接口，本单首次
//   生产接线）；去 170 pt 固定名称列与卡片背景，样式全部经 MonitorStyle 常量；
// - 绿色条准入门槛 progressBarFraction：仅已验证、有限、0–100 的百分数传
//   MonitorProgressBar（value/100），其余 nil 不画条；不由格式化字符串反推比例；
// - D7 语义保留：负载不加百分号、压力不用占用率推算、未验证说明、趋势、
//   悬停来源（.help）、统计口径；百分数文案固定宽＋条固定宽，数值刷新不
//   推动右侧图形列左右移动。
// UI-18（V18 详情单页改版，人工已确认设计）：
// - CPU 段去黑框内容：「性能层级（拓扑不可读）」组行、Super／Performance 分组行、
//   逐核进度条与来源说明行不再渲染（cpuGroupRowLabel 纯函数保留——CompactSystemPanel
//   菜单栏弹窗仍消费，零改动文件依赖）；
// - CPU 段改双栏：左列＝CPU 总使用率行（绿条复用现有 PercentBarRow／MonitorProgressBar
//   组件与 progressBarFraction 门槛）＋60 秒趋势图（现有 TrendView 保留）；右列＝负载与
//   运行时长、GPU、内存、内存压力与热状态四组自上而下堆叠（内容与数据口径不变）；
//   宽度不足时右列下折、不横向滚动（detailLayoutIsTwoColumn 纯函数，门槛
//   detailTwoColumnBreakpointWidth）；
// - 「温度与风扇」页内容整体（严重热状态提示、FanView、Divider、ThermalView）移入系统
//   状态内容下方，展示内容与样式和现温度页一致（分组、传感器行、风扇、热状态全保留；
//   复用 HardwarePresentation.detail 默认配置，语义零改动；单页合并后唯一差异：严重提示
//   置于温度区头部并随内容滚动）；
// - 悬浮窗「定位详情」请求（pendingDetailTab 0 系统／1 温度）改为滚动定位到对应区域
//   （resolveDetailScrollAnchor 纯函数＋ScrollViewReader 锚点）；悬浮窗本身零改动；
//   详情窗口「系统状态／温度与风扇」分段控件移除（MonitorSegmentedTab 不再装配）。
// UI-18b（用户验收反馈追加）：逐核进度条恢复——当初黑框移除误删核心行，现按用户
// 要求在左列总使用率行之下、60 秒趋势之上加回逐核行（core 0..N）；复用删改前的
// PercentBarRow 与 coreMetrics 数据访问，口径／绿条准入／悬停来源说明与基线 9dcbec4
// 逐核行一致；「性能层级（拓扑不可读）」与 Super／Performance 分组行及其来源说明行
// 保持移除；右列与温度下半部分零改动。coreIndex／coreLabel 恢复为顶层 internal
// 纯函数（与 displayPercent 同风格，仅供单测访问；行为与基线私有实例方法一致），
// coreMetrics 数据访问保持实例属性（口径与基线一致）。
// UI-19（V19 主界面改版；用户已确认 V19 设计，两处歧义经用户选择确认：S2＝顶部
// 信息栏下方整行；右列＝CPU／GPU／内存／风扇四段弹窗同款）：
// - S2 单行：负载与运行时长在 topInfo 之下整行一行展示（「1/5/15 分钟负载：
//   a / b / c　系统运行时长：x」）；负载文案复用弹窗纯函数 compactLoadText（同
//   模块 internal，「a / b / c」口径，缺失路「—」不造数），运行时长复用
//   uptimeText（kern.boottime → uptimeSeconds → formatUptime）口径；等宽数字、
//   悬停保留来源说明（弹窗 CompactValueRow help 口径逐字）；紧凑行、不加
//   MonitorSection 分组标题；原右列负载分组移除（detailLoadUptimeLine／
//   detailLoadUptimeHelp 顶层纯函数，可测）；
// - 左列（S1）：总使用率行＋逐核进度条保留（UI-18b 形态）；60 秒趋势图移除
//   （趋势改由右列 CPU 段弹窗同款承载），趋势点死代码清理；
// - 右列＝四段弹窗同款（替换原 S3／S4／S5 三组）：CPU／GPU／内存／风扇段为
//   CompactSystemPanel／CompactThermalPanel 同款组件（App/System/CompactSections.swift
//   新增——弹窗组件为文件私有无法跨文件复用，两弹窗面板文件属零改动硬边界；
//   口径逐字一致：帮助文案、守卫、不造数规则）；数据只读同一 MonitorModel 快照
//   （model.snapshot／historyManager／fanRows 既有缓存），不新增采集、不新增
//   定时器、不改 MonitorModel；
// - 不动项：topInfo 顶部信息栏、thermalSection（严重提示＋FanView＋ThermalView）、
//   滚动定位（pendingDetailTab／ScrollViewReader／DetailScrollAnchorID）、双栏折行
//   门槛 detailLayoutIsTwoColumn 与 GeometryReader 宽度接线（右列内容变高属预期，
//   靠外层 ScrollView 兜底）；
// - 弹窗除加一个「主界面」按钮外零改动（MenuBarPopover.swift header；见该文件
//   注释与任务报告）。
// UI-20（V20 主界面调整；用户已确认 V20 设计，两处仅主界面、弹窗零改动硬边界）：
// - 左右列交换（仅 cpuTwoColumn 装配顺序）：宽屏 HStack＝四段弹窗同款（CPU／GPU／
//   内存／风扇，detailGroupsColumn）居左、S1 CPU 段（总使用率行＋逐核进度条，
//   cpuColumn）居右；窄屏折行 VStack＝四段在上、S1 在下（用户已确认）。
//   detailLayoutIsTwoColumn 门槛、GeometryReader 宽度接线、cpuColumn／
//   detailGroupsColumn 内部内容零改动，仅交换装配顺序；
// - 风扇段进度条在 CompactSections.swift（DetailFanSection → DetailFanBarRow，
//   MonitorProgressBar 经 visibleFanFraction 显示层门槛），本文件不涉及；
// - 不动项：topInfo、S2 单行、thermalSection（FanView／ThermalView）、滚动定位、
//   悬浮窗、弹窗三文件（MenuBarPopover／CompactSystemPanel／CompactThermalPanel）
//   零改动。
// UI-23（V23 主界面布局调整；用户 2026-12-30 逐条确认设计；三点，弹窗／硬件视图
// 文件零改动硬边界）：
// - 风扇段移右列：DetailFanSection（组件本体在 CompactSections.swift，一字不改）
//   自左列 detailGroupsColumn（四段）移至右列 cpuColumn、「CPU（S1）」段下面；
//   左列变为 CPU／GPU／内存三段，右列变为 CPU（S1）＋风扇；段间距／Divider 沿用
//   左列风格（VStack spacing 10＋Divider）；双栏 HStack 与窄宽 VStack 两路径语义
//   连贯（单栏顺序＝左列三段→S1＋风扇）；cpuColumn 声明顺序移至
//   detailGroupsColumn 之后，源码内四段调用序 CPU→GPU→内存→风扇保持不变
//   （结构断言按调用序核对；声明位置调整无运行时行为差异）；
// - S1 标头居中：MonitorSection 标题行（图标＋标题）居中（maxWidth .infinity 撑满
//   行宽＋frame 默认 .center），正文（总使用率、逐核条）仍左对齐；init 签名
//   title:symbol:content: 不变；MonitorSection 全仓唯一调用点即本文件 S1 段，
//   不影响任何其他段；
// - 主界面删风扇矩阵：thermalSection 移除 FanView(model: model) 及其后孤儿
//   Divider（FanView 与 ThermalView 之间的分隔线）；保留热状态提示＋ThermalView；
//   App/Thermal/FanView.swift、ThermalView.swift（含 HardwareView 死代码）源文件
//   保留不删——FanView 主界面不再渲染，结构体唯一剩余引用为 HardwareView 内
//   （全仓无实际调用）；FanView.swift 公开纯函数 visibleFanFraction 仍由
//   CompactSections 风扇段只读复用（文件未成完全死代码）；
// - 不动项：topInfo、S2 单行、滚动定位（pendingDetailTab／ScrollViewReader／
//   DetailScrollAnchorID）、双栏折行门槛 detailLayoutIsTwoColumn 与 GeometryReader
//   宽度接线、弹窗三文件（MenuBarPopover／CompactSystemPanel／CompactThermalPanel）、
//   FanView／ThermalView／CompactSections 组件本体、Sources/**。
// UI-24（V24 主界面五点调整；用户 2026-12-30 逐条确认，V24 设计；点 1／2／4 在
// 本文件，点 3 在 CompactSections.swift、点 5 在 ThermalView.swift；弹窗／悬浮窗／
// 其他文件零改动硬边界）：
// - 点 1：宽屏双栏 HStack 左右列间隔 16→24（仅左右两列间隔；窄屏折行 VStack
//   spacing 12 是上下堆叠，不动）；
// - 点 2：PercentBarRow 标签列固定宽 96 pt 左对齐——S1 总使用率行与逐核行共用
//   组件，最长标签「CPU 总使用率：」13 pt 系统字体实测约 88.7 pt、逐核「核心 N」
//   更短，96 pt 留余量不换行，所有进度条左端对齐；百分比保持 48 pt 右对齐等宽
//   数字（不变）；两个调用点（总使用率行、ForEach 逐核）不变；
// - 点 4：cpuTwoColumn 与 thermalSection 之间插入 Divider()（上下间距由 VStack
//   spacing 12 提供，另加 4 pt 垂直 padding 不与内容贴死）；
// - 不动项：topInfo、S2 单行、四段调用序（CPU→GPU→内存→风扇）、双栏折行门槛
//   detailLayoutIsTwoColumn 与 GeometryReader 宽度接线、滚动定位
//   （pendingDetailTab／ScrollViewReader／DetailScrollAnchorID）、thermalSection
//   内部内容、弹窗三文件、Sources/**。

// MARK: - 纯展示函数（可测试）

/// 百分比文案（计划 2C 示例）：nil→「—」、0→「0%」、有值→整数百分比。
/// 实测零与缺失值区分：0 是有效读数，显示「0%」。
public func displayPercent(_ value: Double?) -> String {
    value.map { String(format: "%.0f%%", $0) } ?? "—"
}

/// 字节量文案：nil→「—」；0→「0 B」；其余二进制单位（B／KB／MB／GB／TB）两位小数。
/// 缺失值不显示为零（设计 §3：无读数即 nil，不伪造零值）。
public func displayBytes(_ bytes: Double?) -> String {
    guard let bytes else { return "—" }
    if bytes == 0 { return "0 B" }
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = bytes
    var index = 0
    while value >= 1024, index < units.count - 1 {
        value /= 1024
        index += 1
    }
    if index == 0 {
        return String(format: "%.0f %@", value, units[index])
    }
    return String(format: "%.2f %@", value, units[index])
}

/// 按指标状态生成展示文案（设计 §3：失败立即标明原因；停用字段显示不可用，不造数）。
/// - nil 指标→「—」；
/// - 有效：按单位分派（「%」走 displayPercent，「字节」走 displayBytes，其余两位小数）；
///   有效但值缺失→「—」；
/// - 其余状态：「采样中」或「—（状态）」。
public func displayMetricText(_ metric: Metric?) -> String {
    guard let metric else { return "—" }
    switch metric.state {
    case .valid:
        guard let value = metric.value else { return "—" }
        switch metric.unit {
        case "%": return displayPercent(value)
        case "字节": return displayBytes(value)
        case "时长": return formatUptime(seconds: value)
        default: return String(format: "%.2f", value)
        }
    case .sampling: return "采样中"
    case .expired: return "—（过期）"
    case .unsupported: return "—（不可用）"
    case .accessDenied: return "—（拒绝访问）"
    case .readFailure: return "—（读取失败）"
    case .paused: return "—（暂停）"
    }
}

/// 悬停提示文本：来源、时间、单位、质量（实测／估算）与状态（设计 §2.2
/// 「鼠标悬停显示样本时间、来源和单位」；§3 质量字段）。
public func metricHelpText(_ metric: Metric?) -> String {
    guard let metric else { return "暂无数据" }
    var lines: [String] = ["来源：\(metric.source)"]
    if let sampledAt = metric.sampledAt {
        lines.append("样本时间：单调秒 \(sampledAt)")
    } else {
        lines.append("样本时间：尚未采样")
    }
    if let unit = metric.unit, !unit.isEmpty {
        lines.append("单位：\(unit)")
    }
    lines.append("质量：\(metric.quality.rawValue)")
    lines.append("状态：\(metric.state.rawValue)")
    return lines.joined(separator: "\n")
}

/// CPU 分组行标签（V2.2 修复）：显示真实性能层级名＋核数（数据取自
/// readPerfLevels 已验证静态事实，如「Super（5 核）」；本机实测
/// hw.perflevel0=Super/5、hw.perflevel1=Performance/10）。拓扑不可读或索引
/// 越界时优雅回退「性能层级（拓扑不可读）」，不显示「分组 0/1」类无意义编号。
public func cpuGroupRowLabel(groupIndex: Int, perfLevels: [PerfLevel]?) -> String {
    guard let perfLevels, perfLevels.indices.contains(groupIndex) else {
        return "性能层级（拓扑不可读）"
    }
    let level = perfLevels[groupIndex]
    return "\(level.name)（\(level.logicalCoreCount) 核）"
}

/// 核号解析（UI-18b 恢复基线 9dcbec4 逐核数据访问口径）：cpu.core.<N> 后缀→N；
/// 畸形后缀回退 Int.max（排序最后，不造数）。顶层纯函数（与 displayPercent 同风格，
/// 可单测）；行为与基线私有实例方法一致。
internal func coreIndex(_ metric: Metric) -> Int {
    Int(metric.id.rawValue.dropFirst("cpu.core.".count)) ?? Int.max
}

/// 逐核行标签（UI-18b 恢复）：「核心 <核号>」（与基线逐核行一致）。顶层纯函数
/// （可单测）；行为与基线私有实例方法一致。
internal func coreLabel(_ metric: Metric) -> String {
    "核心 \(coreIndex(metric))"
}

/// S2 单行文本（UI-19）：负载与运行时长一行展示——「1/5/15 分钟负载：a / b / c　
/// 系统运行时长：x」（全角空格分隔两段）。loadText 口径为弹窗纯函数
/// compactLoadText 输出（「a / b / c」，缺失路「—」不造数）；uptimeText 口径为
/// formatUptime 输出（「x」，时钟异常「—」）。顶层 internal 纯函数（与
/// coreIndex／coreLabel 同风格，供 S2 单行视图与单测访问）。
internal func detailLoadUptimeLine(loadText: String, uptimeText: String) -> String {
    "1/5/15 分钟负载：\(loadText)　系统运行时长：\(uptimeText)"
}

/// S2 单行悬停来源说明（UI-19「悬停保留来源说明」）：负载与运行时长两路来源
/// 说明合并保留（弹窗 CompactValueRow help 口径逐字；两段以「；」合并）。顶层
/// internal 纯函数（可单测）。
internal func detailLoadUptimeHelp(loadHelp: String, uptimeHelp: String) -> String {
    "\(loadHelp)；\(uptimeHelp)"
}

// MARK: - 展示层门槛（UI-05；D7 绿色条准入与当前读数判定）

/// 当前读数判定（D3：无有效数值时保留原有状态说明，不套用正常粗体数字样式）：
/// 仅指标状态有效且值非 nil 才算当前读数；历史／过期／缺失／不可用值均为 false
/// （MonitorMetricRow 按辅助样式显示）。
public func isCurrentReading(_ metric: Metric?) -> Bool {
    guard let metric else { return false }
    return metric.state == .valid && metric.value != nil
}

/// 绿色条准入门槛（D7「仅已验证、有明确分母的占比显示绿色条」；计划 UI-05
/// 复选框 3）：仅已验证（状态有效）、有限、且在合法范围（0–100）内的百分数
/// 返回 value / 100；未验证（状态非有效）／值缺失／非百分比单位（无明确分母）
/// ／越界／非有限一律返回 nil（MonitorProgressBar 不画条）。口径以 Metric 数值
/// 本身为准，不得由格式化字符串反推比例。
public func progressBarFraction(for metric: Metric?) -> Double? {
    guard let metric, metric.state == .valid,
          let value = metric.value, metric.unit == "%" else { return nil }
    guard value.isFinite, value >= 0, value <= 100 else { return nil }
    return value / 100
}

// MARK: - UI-18（V18 详情单页）：定位滚动解析与双栏折行（纯函数，可测试）

/// 详情滚动锚点标识（UI-18）：系统区顶部／温度区顶部。滚动定位依赖标识稳定
/// （分段控件移除后「定位详情」请求改滚动定位，悬浮窗请求语义不变）。
public enum DetailScrollAnchorID {
    /// 系统区顶部（顶部信息行）。
    public static let systemTop = "detail-system-top"
    /// 温度区顶部（温度与风扇内容头部）。
    public static let thermal = "detail-thermal"
}

/// 详情滚动定位目标（UI-18）：0→系统区、1→温度区（对应 pendingDetailTab 的
/// 旧页面身份 0 系统／1 温度；悬浮窗请求语义不变、悬浮窗零改动）。
public enum DetailScrollAnchor: Equatable, Sendable {
    case systemTop
    case thermal

    /// 滚动锚点标识（ScrollViewReader.scrollTo 消费）。
    public var id: String {
        switch self {
        case .systemTop: return DetailScrollAnchorID.systemTop
        case .thermal: return DetailScrollAnchorID.thermal
        }
    }
}

/// 「定位详情」请求解析（纯函数）：0→系统区顶部、1→温度区顶部；非法值
/// （含 nil）→nil（不定位；消费方仍清除请求——沿用 UI-02「非法值不切换」
/// 语义，改为「非法值不定位」）。
public func resolveDetailScrollAnchor(_ request: Int?) -> DetailScrollAnchor? {
    guard let request else { return nil }
    switch request {
    case 0: return .systemTop
    case 1: return .thermal
    default: return nil
    }
}

/// 双栏折行门槛（pt）：滚动内容可用宽度（窗宽减两侧内边距 32）低于该值时右列
/// 下折（不横向滚动）。构成：左列最小内容宽约 324（标签＋绿条 156＋百分比 48＋
/// 行距）＋右列最小约 250（最长内存行）＋栏距 16≈590，留余量上取整 640。
/// 定值可测。
public let detailTwoColumnBreakpointWidth: CGFloat = 640

/// 双栏布局选择（纯函数）：可用宽度 ≥ 门槛→双栏并排；低于门槛→右列下折。
/// 端点含等值（门槛当值并排）。
public func detailLayoutIsTwoColumn(availableWidth: CGFloat,
                                    breakpoint: CGFloat = detailTwoColumnBreakpointWidth) -> Bool {
    availableWidth >= breakpoint
}

/// 百分比条形行（UI-05 改造，设计 §2.2 S1 逐核条形图＋D5 轨道）：标签＋
/// MonitorProgressBar＋百分比文案；悬停显示来源、时间、单位与质量说明。
/// UI-18：组件保留并复用于 CPU 总使用率行（逐核行已移除）；绿条准入与
/// 固定宽文案口径不变（D7）。
/// UI-24 点 2（V24 已确认设计）：标签列固定宽 96 pt 左对齐——S1 总使用率行与
/// 逐核行共用本组件，固定标签列使所有进度条左端对齐（最长标签「CPU 总使用率：」
/// 13 pt 实测约 88.7 pt，不换行）；百分比 48 pt 右对齐等宽数字不变；两个调用点
/// 不变。
/// - 去原 170 pt 固定名称列与自绘强调色条；轨道用固定组件 MonitorProgressBar
///   （156×16 pt、纯系统绿、发丝边框、2 pt 圆角，D5）；
/// - 条准入经 progressBarFraction（D7）：仅已验证、有限、0–100 百分数画条，
///   其余 nil 不画（不伪造条、不由格式化字符串反推）；
/// - 百分比文案固定宽 48 pt 右对齐＋等宽数字：数值刷新不推动条与行内元素
///   （D7「数值刷新不推动右侧图形列左右移动」）；
/// - 行最小高度 24 pt 与普通行一致（D1 连续行基线差）。
struct PercentBarRow: View {
    let label: String
    let value: Double?
    let metric: Metric?

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(label)
                .font(MonitorStyle.nameFont)
                .foregroundColor(MonitorStyle.textPrimary)
                // UI-24 点 2：标签列固定宽 96 pt 左对齐（最长「CPU 总使用率：」
                // 13 pt 实测约 88.7 pt，不换行），总使用率行与逐核行进度条左端对齐。
                .frame(width: 96, alignment: .leading)
            MonitorProgressBar(fraction: progressBarFraction(for: metric))
            Text(displayPercent(value))
                .font(isCurrentReading(metric) ? MonitorStyle.valueFont : MonitorStyle.auxiliaryFont)
                .foregroundColor(isCurrentReading(metric) ? MonitorStyle.textPrimary : MonitorStyle.textSecondary)
                .monospacedDigit()
                .frame(width: 48, alignment: .trailing)
        }
        .frame(minHeight: MonitorStyle.rowHeight)
        .help(metricHelpText(metric))
    }
}

// MARK: - 系统页

/// 系统页（设计 §2.2 S1–S5；UI-18 V18 单页改版）：只读 MonitorModel 发布的
/// 快照，不持有硬件句柄。单页详情：系统状态内容＋「温度与风扇」内容整体在下；
/// 「定位详情」请求消费为滚动定位（悬浮窗零改动）。
public struct SystemView: View {
    @ObservedObject public var model: MonitorModel
    /// UI-18：运行时——消费「定位详情」请求（pendingDetailTab）为滚动定位；
    /// 直接观察保证发布可靠触发 onChange 消费（与 UI-02 DetailRuntimeView 同机制）。
    @ObservedObject public var runtime: MonitorRuntime

    public init(model: MonitorModel, runtime: MonitorRuntime) {
        self.model = model
        self.runtime = runtime
    }

    public var body: some View {
        // GeometryReader 居根：取窗口可用宽度（垂直滚动场景宽度有界）作双栏
        // 折行判据；ScrollViewReader 提供滚动锚点（「定位详情」滚动定位）。
        GeometryReader { outer in
            ScrollViewReader { proxy in
                ScrollView {
                    // UI-05（D7）：卡片→分组（MonitorSection），组间距保持 12 pt；
                    // 总览非卡片，保持顶部 HStack（五项信息与顺序不变）。
                    // UI-18：温度与风扇内容整体移入下方（thermalSection）。
                    VStack(alignment: .leading, spacing: 12) {
                        topInfo
                            .id(DetailScrollAnchorID.systemTop)
                        // S2 单行（UI-19）：负载与运行时长，topInfo 之下整行
                        // （不加 MonitorSection 分组标题；见 loadUptimeRow）。
                        loadUptimeRow
                        cpuTwoColumn(availableWidth: outer.size.width - 32)
                        // UI-24 点 4（V24 已确认设计）：双栏区与温度区之间分隔线；
                        // 上下间距由外层 VStack spacing 12 提供，另加少量垂直 padding
                        // （4 pt）使分隔线不与上下内容贴死。
                        Divider()
                            .padding(.vertical, 4)
                        thermalSection
                            .id(DetailScrollAnchorID.thermal)
                    }
                    .padding(16)
                }
                .onChange(of: runtime.pendingDetailTab, initial: true) { _, newValue in
                    // 「定位详情」消费（UI-18）：滚动定位替代分页切换（悬浮窗请求
                    // 语义不变、悬浮窗零改动）。0→系统区顶、1→温度区顶；非法值
                    // （含 nil）不定位；请求一律清除（重复／同区请求语义沿用 UI-02：
                    // 先 resolve 再清除）。
                    if let anchor = resolveDetailScrollAnchor(newValue) {
                        proxy.scrollTo(anchor.id, anchor: .top)
                        // 「请求先于首次布局到达」（悬浮窗在详情窗出现前定位）尽力
                        // 补偿：未布局内容的 scrollTo 为 no-op，延后再滚一次（幂等，
                        // 常规路径无副作用）。
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 150_000_000)
                            proxy.scrollTo(anchor.id, anchor: .top)
                        }
                    }
                    runtime.requestDetailTab(nil)
                }
            }
        }
        .navigationTitle("系统状态")
    }

    // MARK: 顶部信息（芯片、核心数量、开机时长、热状态、最近更新时间）

    private var topInfo: some View {
        HStack(spacing: 16) {
            Label("芯片：\(model.staticInfo.chipName ?? "—")", systemImage: "cpu")
            Label("核心数量：\(model.staticInfo.logicalCoreCount.map(String.init) ?? "—")",
                  systemImage: "cpu")
            Label("自开机：\(uptimeText)", systemImage: "clock")
            Label("热状态：\(snapshot?.thermalState ?? "—")", systemImage: "thermometer.medium")
            Label("最近更新：\(updatedText)", systemImage: "arrow.triangle.2.circlepath")
        }
        .font(.callout)
    }

    /// 自开机时长（含睡眠）：当前时间减 kern.boottime；不可读或时钟异常显示「—」。
    private var uptimeText: String {
        guard let boot = model.staticInfo.bootTime,
              let seconds = uptimeSeconds(now: Date(), bootTime: boot) else { return "—" }
        return formatUptime(seconds: seconds)
    }

    /// 最近更新时间：最新帧到达的墙钟时间；尚无帧显示「—」。
    private var updatedText: String {
        guard let receivedAt = model.snapshotReceivedAt else { return "—" }
        return receivedAt.formatted(date: .omitted, time: .standard)
    }

    // MARK: CPU 段双栏（UI-23：左三段弹窗同款；右 S1＋风扇）

    /// CPU 段双栏（UI-18；UI-19 四段弹窗同款；UI-20 左右列交换；UI-23 风扇段
    /// 移右列）：左列＝CPU／GPU／内存三段弹窗同款自上而下堆叠；右列＝「CPU（S1）」
    /// 段（总使用率行＋逐核进度条）＋风扇段（DetailFanSection，UI-23 自左列移入）。
    /// 可用宽度低于门槛（detailLayoutIsTwoColumn）时折为 VStack：左列三段在上、
    /// S1＋风扇在下，不横向滚动。仅调整装配位置（UI-23）：双栏门槛判定与
    /// GeometryReader 宽度接线零改动。
    @ViewBuilder
    private func cpuTwoColumn(availableWidth: CGFloat) -> some View {
        if detailLayoutIsTwoColumn(availableWidth: availableWidth) {
            // UI-24 点 1（V24 已确认设计）：左右列间隔 16→24（仅左右两列间隔；
            // 窄屏折行 VStack spacing 12 是上下堆叠，不动）。
            HStack(alignment: .top, spacing: 24) {
                detailGroupsColumn
                cpuColumn
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                detailGroupsColumn
                cpuColumn
            }
        }
    }

    /// 左列（UI-20 交换；UI-19 原右列；UI-23 风扇段移出）：三段弹窗同款——
    /// CPU／GPU／内存（UI-23 风扇段 DetailFanSection 移至右列 cpuColumn「CPU（S1）」
    /// 段下面；S2 负载移顶部单行）。段组件为弹窗同款（App/System/CompactSections.swift；
    /// 弹窗面板文件组件为文件私有无法复用、属零改动硬边界，口径逐字一致）；间距与
    /// Divider 同弹窗面板样式（Compact SystemPanel body 同款）。数据只读同一
    /// MonitorModel 快照（不新增采集／定时器）。
    private var detailGroupsColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailCPUSection(model: model)
            Divider()
            DetailGPUSection(model: model)
            Divider()
            DetailMemorySection(model: model)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 右列（UI-20 交换；UI-18／UI-19 原左列；UI-23 风扇段移入）：「CPU（S1）」段
    /// （总使用率行＋逐核进度条）＋风扇段 DetailFanSection（UI-23 自左列移入，组件
    /// 本体在 CompactSections.swift 一字不改）。段间距／Divider 沿用左列
    /// detailGroupsColumn 风格（VStack spacing 10＋Divider）；数据只读同一
    /// MonitorModel 快照（不新增采集／定时器）。声明顺序置于 detailGroupsColumn
    /// 之后（UI-23）：源码内四段调用序 CPU→GPU→内存→风扇保持不变（结构断言按
    /// 调用序核对）；纯声明位置调整，无运行时行为差异。
    /// 60 秒趋势图按 UI-19 移除（趋势改由左列 CPU 段弹窗同款 DetailCPUSection 承载）；
    /// 黑框内容中「性能层级组行、Super／Performance 分组行、来源说明行」保持移除；
    /// 悬停来源说明与真实断档保留（逐核行组件既有口径承载）。
    private var cpuColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            MonitorSection(title: "CPU（S1）", symbol: "cpu") {
                // 正文行栈间距为零（D1；MonitorSection 约定由调用方 VStack 维持）。
                VStack(alignment: .leading, spacing: 0) {
                    PercentBarRow(label: "CPU 总使用率：",
                                  value: cpuTotalMetric?.value,
                                  metric: cpuTotalMetric)
                    // 逐核进度条（UI-18b 恢复，用户验收反馈）：口径与基线 9dcbec4
                    // 逐核行一致——PercentBarRow 绿条准入（progressBarFraction）与
                    // 悬停来源说明由组件既有口径承载；按核号数字序排序。
                    ForEach(coreMetrics, id: \.id.rawValue) { coreMetric in
                        PercentBarRow(label: coreLabel(coreMetric),
                                      value: coreMetric.value, metric: coreMetric)
                    }
                }
            }
            Divider()
            DetailFanSection(model: model)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 温度区（UI-18：现温度页内容整体下移；UI-23：风扇矩阵移除）

    /// 温度区（UI-18；UI-23 风扇矩阵移除）：严重／危急热状态提示＋ThermalView
    /// （温度传感器）。UI-23 移除原 FanView 渲染及其后孤儿 Divider（FanView 与
    /// ThermalView 之间的分隔线，FanView 移除后成孤儿线一并删）；风扇矩阵不再于
    /// 主界面渲染（App/Thermal/FanView.swift 源文件保留不删；FanView 结构体唯一
    /// 剩余引用为 ThermalView.swift 内 HardwareView 死代码）。展示内容与样式和
    /// 现温度页一致（分组、传感器行、热状态保留；间距同 HardwarePresentation
    /// .detail：分区 12 pt、内边距随整页 16 pt）。单页合并后唯一差异：严重提示置于
    /// 温度区头部并随内容滚动（现温度页在滚动区外仅渲染一次）。
    private var thermalSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let alert = thermalAlertText(thermalState: model.snapshot?.thermalState) {
                Text(alert)
                    .font(.callout.weight(.semibold))
                    .foregroundColor(.red)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.1))
                    .cornerRadius(6)
            }
            ThermalView(model: model)
        }
    }

    // MARK: S2 单行（UI-19：负载与运行时长，topInfo 之下整行）

    /// S2 单行（UI-19）：负载与运行时长一行展示——「1/5/15 分钟负载：a / b / c　
    /// 系统运行时长：x」（全角空格分隔两段，detailLoadUptimeLine 纯函数口径）；
    /// 负载文案复用弹窗纯函数 compactLoadText（「a / b / c」，缺失路「—」不造数），
    /// 运行时长复用 uptimeText（kern.boottime 口径）；等宽数字；悬停保留来源
    /// 说明（弹窗 CompactValueRow help 口径逐字）；紧凑行、不加 MonitorSection
    /// 分组标题（任务裁定：topInfo 之下整行）。
    private var loadUptimeRow: some View {
        Text(detailLoadUptimeLine(loadText: compactLoadText(loadMetrics),
                                  uptimeText: uptimeText))
            .font(.callout)
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(detailLoadUptimeHelp(
                loadHelp: "来源：getloadavg（1／5／15 分钟平均负载，两位小数，不加百分号）",
                uptimeHelp: "来源：kern.boottime（当前时间减开机时刻，包含休眠；时钟异常不显示负数）"))
    }

    // MARK: 数据访问（只读快照）

    private var snapshot: Snapshot? { model.snapshot }

    private func metric(_ id: String) -> Metric? {
        snapshot?[MetricID(rawValue: id)]
    }

    /// CPU 总使用率指标（UI-18 单点取用：总使用率行的数值／绿条准入／悬停共用）。
    private var cpuTotalMetric: Metric? {
        metric("cpu.total")
    }

    /// 逐核指标（cpu.core.*），按核号排序（数字序，非字典序）。UI-18b 恢复
    /// （逐核进度条加回）；口径与基线 9dcbec4 一致；解析／标签经顶层纯函数
    /// coreIndex／coreLabel（可单测）。
    private var coreMetrics: [Metric] {
        (snapshot?.metrics ?? [])
            .filter { $0.id.rawValue.hasPrefix("cpu.core.") }
            .sorted { coreIndex($0) < coreIndex($1) }
    }

    /// 负载指标（load.1min／5min／15min；与弹窗 CompactSystemPanel 的 loadMetrics
    /// 同口径）；S2 单行 compactLoadText 消费（UI-19）。
    private var loadMetrics: [Metric] {
        let ids: Set<String> = ["load.1min", "load.5min", "load.15min"]
        return (snapshot?.metrics ?? []).filter { ids.contains($0.id.rawValue) }
    }
}
