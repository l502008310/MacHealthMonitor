import AppKit
import Combine
import MonitorKit
import SwiftUI

// 菜单栏常驻入口（任务 mac-health-4A，计划 4A 节；设计 §2.1）。
// V2.1（任务 mh-v21，Task 1）：
// - 菜单默认 CPU 总占用＋候选最高温（缺少已证 CPU 映射时明确显示候选最高温，
//   一位小数＋原始键，悬停标出来源与采样时间；失败及过期不当实时，暂停显式
//   标注；不猜部件映射、不无依据排除恒定键）；
// - 按钮单击切换原生临时 NSPopover（MenuBarPopover.swift；原按钮无 action，
//   本版接线）：内容共享同一 MonitorModel（单一数据源，切换不重复采集）；
//   弹窗独立可见状态不覆盖详情（不改变入口可见档）；
// - 保留原菜单各操作：打开详情、显示／隐藏悬浮窗（弹窗底部），摘要指标切换、
//   暂停／继续监控、设置、退出（弹窗顶部「更多」）。
// - 默认显示 CPU 总占用与最高可信温度，可切换 GPU、内存或风扇；
// - 点击展开摘要：能打开详情、显示或隐藏悬浮窗、暂停或继续、打开设置和退出；
//   关闭详情不退出应用（applicationShouldTerminateAfterLastWindowClosed 返回
//   false，见 MacHealthMonitorApp.swift 的 AppDelegate）；
// - 暂停显示暂停时间（状态文字，不只靠颜色；设计 §2.1）；
// - 只读 MonitorModel 发布的快照（设计 §3「界面只读快照，不持有硬件句柄」）。
// 渲染行为（NSStatusItem 实际呈现、菜单展开）未经 xcodebuild 或运行验证
// （本机 CLT 无 Xcode，xcodebuild -version 退出 1）；本对象只承载接线与标题更新。
//
// UI-11（紧凑界面 V1.4，D11 人工确认 2026-12-29；仅三条，其余零改动）：
// - ②菜单栏刷新飘动修复：状态项固定宽度（menuBarStatusItemFixedLength，
//   取代 variableLength）＋标题等宽数字（NSFont.monospacedDigitSystemFont）
//   ＋缺失「—」同宽占位——根因（运行态实证）＝variableLength 状态项宽度随
//   标题字符宽度变化（实测 239↔234 pt）→弹窗锚点 x 5 pt 步进→弹窗随锚横移
//   ±7 pt；固定后状态项与锚点（statusItem.button）frame 恒定，标题宽度变化
//   由等宽数字吸收（验收＝刷新期间状态项宽度与弹窗 x 漂移 ≤1 pt，主控运行态
//   采样，本层只做代码保证）。
// - ③菜单栏标题改易：默认 CPU 摘要改「占用% · CPU 温度/GPU 温度」（如
//   「12% · 95.1°C/72.7°C」，用户裁定）——CPU 温度＝CPU 命名传感器（CPU
//   Performance Cores／CPU Efficiency Cores／CPU Accelerator）当前温度最高者，
//   GPU 温度＝名为 GPU 的传感器行当前温度（用户裁定）；缺失「—」同宽占位、
//   不造数；悬停提示同步新来源口径（来源／采样时间／映射未核实声明保留既有
//   语义）。
//
// UI-12（紧凑界面 V1.5，D12 用户裁定 2026-12-29；仅宽度贴紧，其余零改动）：
// - 状态项固定宽贴最坏格式＋一点（取代 D11② 单一 350 pt 常量
//   menuBarStatusItemFixedLength）：运行态＝全部摘要指标（CPU／GPU／内存／
//   风扇）最坏格式标题（含「—」占位）实测宽＋余量；暂停态＝最坏暂停前缀
//   「暂停 99:59:59 · 」实测宽＋余量（暂停小时位超 99 小时为已知限制，D12
//   裁定不扩宽覆盖，仅记录）。两宽度以与 statusItem.button 同字体（等宽
//   数字）启动时实测一次；仅在暂停／恢复切换（离散状态变更）时更换，状态内
//   宽度恒定——刷新只改 title 不改 length，状态项与弹窗不移动（验收＝主控
//   运行态采样漂移 ≤1 pt，本层只做代码保证）。
// - 零改动：标题格式与口径、悬停提示、弹窗、详情窗口、悬浮窗、白名单外
//   文件；不新增订阅、定时器、网络、权限。
//
// UI-26b（V26 菜单栏口径对齐修复，任务 ui26b；人工已确认设计 V26，用户
// 2026-12-30 确认选项 A）：
// - 根因：UI-26 在 SensorCatalog 移除旧传感器名（Tg0R→CPU Performance
//   Cores、Tp04→CPU Efficiency Cores、Ts04→CPU Accelerator、TVDG→GPU 均
//   移除或改名）后，本文件 CPU／GPU 命名传感器匹配仍依赖旧名→V26 映射下
//   无键命中旧口径→菜单栏 CPU／GPU 温度恒显「—」占位。
// - 修复（用户已确认选项 A：菜单栏对齐 V26 新映射）：
//   ① CPU 口径：cpuNamedSensorNames 由旧三名改「Performance Core」「Super
//   Core」——前缀匹配命中 V26 的 15 个 CPU 键（Tm04…Tm2D→Performance
//   Core 1–10、Tp04…Tp0j→Super Core 1–5），取当前温度最高者；前缀匹配
//   机制（hasPrefix＋max）不变；
//   ② GPU 口径：语义由「精确名 GPU 单键（TVDG）」改「GPU Region 键中当前
//   温度最高者」——gpuNamedSensorName 改 gpuNamedSensorPrefixes（「GPU
//   Region」，命中 Tg08／Tg12／Tg29／Tg3B→GPU Region 1–4），前缀匹配＋取
//   最高温（与 CPU 一致的确定性语义：同分取快照顺序首个）；
//   ③ NamedSensorTemperature 结构与返回语义、menuBarHelpText 命中分支逻辑
//   （值／名称／原始键／来源／采样时间）不变；未命名键不参与、不猜名，
//   无效／过期／缺失／非有限不参与等既有语义声明保留。
// - 零改动：标题格式与宽度口径（D11／D12）、弹窗、详情窗口、悬浮窗、
//   白名单外文件；不新增订阅、定时器、网络、权限。
//
// UI-28（V28 菜单栏两行自定义视图，任务 ui28；人工已确认设计 V28，用户
// 2026-12-30 逐条确认，含布局图拍板与风扇占位补充）：
// - 菜单栏标题由单行文本改两行自定义视图（用户拍板布局图）：statusItem
//   .button 内水平 NSStackView [暂停前缀（运行态隐藏）, 占用, 分隔, 垂直
//   stack（温度上行, 风扇下行）]——占用「12%」垂直居中跨两行（10 pt）、
//   分隔「 · 」垂直居中（10 pt）、右侧上下两行左对齐（左缘对齐）：上行
//   温度「95.1°C/72.7°C」（10 pt）、下行风扇「风扇 4951 RPM」（9 pt）；
//   等宽数字字体保留（D11② monospacedDigitSystemFont）；stack 居中于
//   button＋边缘 2 pt padding（translatesAutoresizingMaskIntoConstraints=false）；
// - 内容口径：新增结构化纯函数 menuBarTwoLineContent（与 menuBarSummaryText
//   cpu 分支同源原语，后者输出语义不变、保留为测试权威口径）——占用＝
//   cpu.total「%.0f%%」；温度上行＝cpuNamedSensorTemperature／
//   gpuNamedSensorTemperature「%.1f°C/%.1f°C」；风扇下行＝fastestFanRPM
//   只读复用「风扇 %.0f RPM」，过期／无有效值占位「-RPM」（用户明确补充：
//   展示 -RPM，不是「风扇 —」；不当实时）；缺失「—」同宽占位、不造数；
// - 暂停态：最左暂停前缀「暂停 HH:MM:SS · 」（同样垂直居中，结构同运行
//   态）；风扇行按有效值口径（暂停读数过期→「-RPM」，不当实时）；前缀
//   格式沿用 menuBarPausedPrefixWorst／formatPauseElapsed 口径（%02d 小时，
//   超 99 小时已知限制 D12 裁定沿用）；
// - 状态项固定宽度按两行结构重算（D12 口径延续）：宽＝占用段宽＋分隔段宽
//   ＋max(温度行宽, 风扇行宽)＋余量 8 pt（暂停态另加最坏前缀）；最坏清单
//   改结构化两行形态（不再单行字符串）；测宽用标签实际字体（10／9 pt，
//   与渲染一致；NSAttributedString.size() 口径沿用）；
// - 摘要指标切换机制不变：CPU 摘要→两行自定义视图；GPU／内存／风扇→单行
//   标题（menuBarSummaryText 既有口径，设计未定义其余指标两行形态、不新
//   造）；悬停 menuBarHelpText／toolTip、点击 statusButtonTapped、弹窗均
//   不变；
// - 零改动：menuBarSummaryText／menuBarTitleFont／menuBarTitleWidth／
//   menuBarPausedPrefixWorst／menuBarStatusItemWidthMargin 纯函数与常量、
//   弹窗／详情窗口／悬浮窗／采集层／白名单外文件；不新增订阅、定时器、
//   网络、权限。
//
// UI-28b（V28.1 菜单栏指标移除与贴边 0，任务 ui28b；人工已确认设计 V28.1，
// 用户 2026-12-31 拍板：①移除内存指标、②贴边直接为 0、③内容保持现状）：
// - ①移除内存指标：MenuSummaryMetric 移除 case memory（剩 CPU／GPU／风扇
//   三 case），menuBarSummaryText 移除 .memory 分支（含 memory.usedBytes／
//   totalBytes 的 GiB 格式化）；弹窗「更多→摘要指标」按钮由遍历
//   MenuSummaryMetric.allCases 生成（MenuBarPopover.swift :733），移除后
//   「内存」按钮自动消失，弹窗代码零改动；采集层内存采集器（MemoryCollector）
//   零改动，仅移除菜单栏摘要指标入口；
// - ②贴边直接为 0（用户明确「直接为 0」，不是 2 pt）：
//   menuBarStatusItemWidthMargin 8→0（D12「一点」余量移除，UI-28 沿用值
//   作废）；两行 stack 边缘不等式护栏 constant 2／-2→0（两条不等式保留作
//   「stack 不溢出 button」护栏，仅边距归 0，不删除约束）；移除内存后非
//   CPU 仅剩 GPU（单行 67.2 pt）／风扇（单行 101.4 pt），均低于 CPU 两行
//   最坏内容宽（约 124.2 pt），固定宽由 CPU 两行最坏决定；margin=0 后运行态
//   固定宽＝最坏实测宽（约 124.2 pt，较原 132.2 pt 窄约 8 pt）；
// - ③内容保持现状：温度行「95.1°C/72.7°C」（两个 °C 各自保留）、风扇行
//   「风扇 %.0f RPM」／过期占位「-RPM」；menuBarTwoLineContent、
//   menuBarWorstCaseRunningContents、menuBarTwoLineSegmentsWidth 全部
//   零改动；
// - 零改动：弹窗／主界面／悬浮窗／采集层／共享纯函数与白名单外文件；
//   不新增订阅、定时器、网络、权限。
//
// UI-28c（V28.2 菜单栏占用／分隔改回原字体大小，任务 ui28c；人工已确认设计
// V28.2，用户 2026-12-31 在 UI-28 运行态验证中拍板：占用与分隔符「·」改回
// 菜单栏原字体大小，选 A＝分隔符跟着占用）：
// - 占用标签与分隔标签字体改回菜单栏原字体：新增派生字号常量
//   menuBarTwoLineUsageFontSize＝menuBarTitleFont().pointSize（实测 13 pt；
//   monospacedDigitSystemFont regular 口径与 menuBarTitleFont 一致，与单行
//   标题字号同源），usageLabel／separatorLabel 创建与测宽共用该单一权威
//   ——渲染字体＝测宽字体（同经 menuBarTwoLineLabelFont(pointSize:)，避免
//   固定宽与渲染不符造成裁切或留白）；
// - 宽度公式同步（menuBarTwoLineSegmentsWidth）：占用段与分隔段改原字体
//   （13 pt）实测，暂停前缀段仍 10 pt、温度行 10 pt／风扇行 9 pt 不变；
//   最坏清单字符串内容不变（仅测量字体变）；运行态固定宽实测由约
//   124.2 pt 增至约 134.6 pt（占用「100%」@13 pt＝36.3 pt＋分隔「 · 」
//   @13 pt＝13.4 pt＋max(温度 84.9, 风扇 72.4)；探针实测
//   tmp/ui28c-width-probe——设计预估分隔 10.7 pt 为旧 10 pt 口径宽，
//   13 pt 实测 13.4 pt，仍在测试量级宽带 110–140 内）；
// - 其余零改动：暂停前缀 10 pt、温度标签 10 pt、风扇标签 9 pt 不变；内容
//   格式（menuBarTwoLineContent／menuBarSummaryText／最坏清单字符串）、
//   menuBarTitleFont／menuBarTitleWidth、弹窗／主界面／悬浮窗／采集层／
//   共享纯函数全部零改动；
// - 零改动：白名单外文件；不新增订阅、定时器、网络、权限。

// UI-28d（V28.3 菜单栏分隔符加大＋文字加深＋温度阈值着色，任务 ui28d；人工已确认
// 设计 V28.3，用户 2026-12-31 在 UI-28c 运行态验证中拍板：①分隔符加大、②字体不加粗
// 单纯加深颜色、③温度数字按弹窗阈值着色）：
// - ①分隔符「 · 」加大到 15 pt：新增独立字号常量 menuBarTwoLineSeparatorFontSize
//   ＝15（不复用占用常量），separatorLabel 创建与宽度公式分隔段同步改用——渲染＝
//   测宽同口径（同一常量）；占用仍 menuBarTwoLineUsageFontSize（菜单栏原字体
//   13 pt）不变；运行态固定宽实测由约 134.6 pt 增至约 136.7 pt（探针实测
//   tmp/ui28d-width-probe，仍在测试量级宽带 110–140 内，见任务报告）；
// - ②字体不加粗、单纯加深颜色：menuBarTwoLineLabelFont／menuBarTitleFont 字重保持
//   .regular（未加粗）；makeTwoLineLabel 统一显式 label.textColor = .textColor
//   （全不透明 A=1.000、深浅色自动适应，取代 NSTextField 默认 labelColor
//   A=0.847 发淡）；
// - ③温度两数按弹窗阈值着色：新增纯函数 menuBarTemperatureAttributedString
//   （只读复用 MonitorStyle.thermalValueAccentColor——>95 红／>90 浅红／>80
//   浅橙／nil 不着色，与弹窗同一权威；Color→NSColor 经 NSColor(_: SwiftUI.Color)
//   转换，macOS 11+），温度行改 attributedStringValue 渲染；字体＝
//   menuBarTwoLineLabelFont(pointSize: menuBarTwoLinePrimaryFontSize)（10 pt
//   regular，与宽度公式测宽口径完全一致——颜色不影响宽）；温度行字符串口径
//   （menuBarTwoLineContent 输出）逐字不变（着色是视图层渲染）；宽度公式温度段
//   不变；新增 import SwiftUI（NSColor(SwiftUI.Color) 转换所需）；
// - 零改动：menuBarTwoLineContent／menuBarSummaryText／最坏清单字符串、
//   menuBarTitleFont／menuBarTitleWidth、menuBarTwoLineLabelFont 函数体（weight
//   仍 .regular）、MenuSummaryMetric 枚举、MonitorStyle.swift（只调用其纯函数、
//   绝不修改）、弹窗／主界面／悬浮窗／采集层／Sources/**；白名单仅
//   App/MenuBar.swift＋AppTests/PanelTests.swift；不新增订阅、定时器、网络、权限。

//
// UI-28e（设计 V28.3e，用户 2026-12-31 拍板：菜单栏字体调整为 95% 不透明——
// V28.3②「加深」的微调；原 labelColor 85% → V28.3 textColor 100% → 本次 95%）：
// - 新增动态颜色常量 menuBarTextColor95：按给定外观动态解析 textColor 再置
//   95% alpha（浅色黑 95%／深色白 95%，深浅色自适应保留；主代理实测：直接
//   .textColor.withAlphaComponent(0.95) 会在当前外观下被解析固定为单一颜色、
//   破坏深色模式自适应（黑底黑字），严禁直接用）；
// - makeTwoLineLabel 标签基色与 menuBarTemperatureAttributedString appendSegment
//   else 分支基色由 .textColor 改用 menuBarTextColor95（占用／分隔／风扇／暂停
//   前缀段与 nil「—」及「/」段基色）；
// - 零改动：字重仍 .regular 不加粗（menuBarTwoLineLabelFont／menuBarTitleFont
//   函数体不动）、内容格式与宽度公式（menuBarTwoLineContent／menuBarSummaryText／
//   最坏清单字符串／menuBarTwoLineSegmentsWidth）、阈值色段（MonitorStyle.
//   thermalValueAccentColor 只读复用、绝不修改）、弹窗／主界面／悬浮窗／采集层／
//   Sources/**。

// MARK: - 摘要纯函数（可测试）

/// 菜单栏摘要指标（设计 §2.1：默认 CPU，可换为 GPU 或风扇）。
public enum MenuSummaryMetric: String, CaseIterable, Sendable {
    case cpu = "CPU"
    case gpu = "GPU"
    case fan = "风扇"
}

/// 菜单栏摘要文本（纯函数）。
/// - 默认 CPU（D11 V1.4 ③，用户裁定 2026-12-29；UI-26b 对齐 V26 新映射，
///   用户 2026-12-30 确认）：占用＋温度口径为
///   「占用% · CPU 温度/GPU 温度」（如「12% · 95.1°C/72.7°C」）——CPU 温度＝
///   CPU 命名传感器（V26 映射 Performance Core／Super Core 前缀匹配，15
///   键）当前温度最高者，GPU 温度＝GPU Region 键中当前温度最高者
///   （cpuNamedSensorTemperature／gpuNamedSensorTemperature）；无效／过期／
///   缺失「—」占位（不造数、不当实时）；候选最高温口径不再上标题
///   （menuTemperatureText 保留为纯函数，测试仍覆盖，零改动）；
/// - 暂停：前缀「暂停 HH:MM:SS」（状态文字；设计 §2.1 不把旧值当实时值）；
/// - GPU／风扇切换：显示对应指标，缺失显示「—」（GPU 利用率未核实，
///   采集器产出 .unsupported／nil，见 0A 能力清单；V28.1 移除内存指标）。
/// - Parameter verifiedCpuMetricIDs: D11 V1.4 ③起不再消费（标题温度口径改为
///   CPU／GPU 命名传感器名称匹配，用户裁定）；保留以兼容既有签名与测试
///   （旧口径纯函数 menuTemperatureText 语义不变）。
public func menuBarSummaryText(selection: MenuSummaryMetric, snapshot: Snapshot?,
                               paused: Bool, pausedElapsed: String,
                               verifiedCpuMetricIDs: Set<MetricID> = []) -> String {
    let core: String
    switch selection {
    case .cpu:
        let cpu = validMetricValue(snapshot?[MetricID(rawValue: "cpu.total")])
        let cpuText = cpu.map { String(format: "%.0f%%", $0) } ?? "—"
        // D11 V1.4 ③（用户裁定）：温度口径改 CPU／GPU 命名传感器当前温度
        // （「占用% · CPU 温度/GPU 温度」）；缺失「—」占位（不造数、不当
        // 实时；无效／过期经 thermalCurrentValue 映射为空）。
        let cpuTempText = cpuNamedSensorTemperature(snapshot)
            .map { String(format: "%.1f°C", $0.value) } ?? "—"
        let gpuTempText = gpuNamedSensorTemperature(snapshot)
            .map { String(format: "%.1f°C", $0.value) } ?? "—"
        core = "\(cpuText) · \(cpuTempText)/\(gpuTempText)"
    case .gpu:
        let gpu = validMetricValue(snapshot?[MetricID(rawValue: "gpu.utilization")])
        core = "GPU \(gpu.map { String(format: "%.0f%%", $0) } ?? "—")"
    case .fan:
        let rpm = fastestFanRPM(snapshot)
        core = "风扇 \(rpm.map { String(format: "%.0f RPM", $0) } ?? "—")"
    }
    if paused {
        return "暂停 \(pausedElapsed) · \(core)"
    }
    return core
}

/// 仅取有效值：缺失／失败／不支持／过期一律映射为 nil（不把旧值当实时值，不造数）。
private func validMetricValue(_ metric: Metric?) -> Double? {
    guard let metric, metric.state == .valid,
          let value = metric.value, value.isFinite else { return nil }
    return value
}

/// 最高有效风扇转速：多风扇实时转速取最大（设计 §2.1 紧凑模式显示最高有效
/// 转速并标注「最快」；菜单栏摘要同口径取最高值）。fanfix（用户 2026-12-31
/// 「取左右风扇实时中最大」）：只取实时键（F*Ac），排除最小（Mn）／最大
/// （Mx）键——采集层每风扇读 Ac/Mn/Mx 三种 RPM 键（unit 均 RPM），此前
/// 混取 .max() 恒取 Mx 上限→菜单栏永远显示最大值、从不随实时变化。
private func fastestFanRPM(_ snapshot: Snapshot?) -> Double? {
    (snapshot?.metrics ?? []).compactMap { metric in
        guard metric.id.rawValue.hasPrefix("smc."), metric.unit == "RPM",
              metric.state == .valid, let value = metric.value, value.isFinite
        else { return nil }
        // 风扇修复（用户 2026-12-31「取左右风扇实时中最大」）：key＝id 末段
        // （smc.<device>.<source>.<key>），F 前缀＋Ac 后缀＋长度≥4 与 fanRole
        // 的 F<数字><Ac|Mn|Mx> 格式一致；RPM 单位范围内仅风扇三键 Ac/Mn/Mx
        // （温度／fanCount 单位不同已被 unit=="RPM" 排除），Ac 后缀判定无歧义。
        let key = metric.id.rawValue.split(separator: ".").last.map(String.init) ?? ""
        guard key.hasPrefix("F"), key.hasSuffix("Ac"), key.count >= 4 else { return nil }
        return value
    }.max()
}

// MARK: - CPU／GPU 命名传感器温度（任务 UI-11，D11 V1.4 ③；UI-26b 对齐 V26
// 新映射；可测试纯函数）

/// CPU 命名传感器集合（用户裁定 2026-12-29；UI-26b 对齐 V26 新映射，用户
/// 2026-12-30 确认）：CPU 温度＝集合内当前温度最高者。名称按前缀匹配
/// SensorCatalog 友好名（V26 映射：Tm04…Tm2D→Performance Core 1–10、
/// Tp04…Tp0j→Super Core 1–5，共 15 键；未命名键不参与，不猜名）。
public let cpuNamedSensorNames: [String] = [
    "Performance Core",
    "Super Core",
]

/// GPU 命名传感器名前缀（UI-26b：语义由「精确名 GPU 单键（TVDG）」改
/// 「GPU Region 键中当前温度最高者」，用户 2026-12-30 确认；V26 映射：
/// Tg08／Tg12／Tg29／Tg3B→GPU Region 1–4；前缀匹配，未命名键不参与，
/// 不猜名）。
public let gpuNamedSensorPrefixes: [String] = [
    "GPU Region",
]

/// 命名传感器温度命中结果（值＋命中信息，供标题格式化与悬停提示）。
public struct NamedSensorTemperature: Equatable, Sendable {
    /// 当前温度（°C；仅 .valid 且有限，经 thermalCurrentValue）。
    public let value: Double
    /// 命中传感器友好名（SensorCatalog 权威映射）。
    public let name: String
    /// 原始键（smc.* 标识最后一段；键→部件映射未核实，不猜部件）。
    public let rawKey: String
    /// 来源（可追溯，悬停提示用）。
    public let source: String
    /// 采样时间（单调秒，悬停提示用）。
    public let sampledAt: Int?

    public init(value: Double, name: String, rawKey: String,
                source: String, sampledAt: Int?) {
        self.value = value
        self.name = name
        self.rawKey = rawKey
        self.source = source
        self.sampledAt = sampledAt
    }
}

/// smc 温度指标原始键（与 buildThermalRows 同口径：标识最后一段）；非 smc
/// 温度点返回 nil。
private func smcTemperatureRawKey(_ metric: Metric) -> String? {
    guard metric.id.rawValue.hasPrefix("smc."), metric.unit == "°C" else { return nil }
    return metric.id.rawValue.components(separatedBy: ".").last
        ?? metric.id.rawValue
}

/// 指标友好名（SensorCatalog 权威映射）；未命名键返回 nil（不猜名、不造数）。
private func sensorFriendlyName(_ metric: Metric) -> String? {
    guard let key = smcTemperatureRawKey(metric) else { return nil }
    return SensorCatalog.friendlyName(forKey: key)
}

/// CPU 温度（D11 V1.4 ③，用户裁定；UI-26b 对齐 V26 新映射）：CPU 命名传感器
/// 集合（cpuNamedSensorNames，前缀匹配命中 V26 的 15 个 CPU 键）内当前温度
/// 最高者；未命名键不参与；无效／过期／缺失／非有限不参与（不当实时、不造数）；
/// 同分取快照顺序首个（max(by:) 确定性语义，严格小于才替换）；无命中返回 nil。
public func cpuNamedSensorTemperature(_ snapshot: Snapshot?) -> NamedSensorTemperature? {
    let candidates: [NamedSensorTemperature] = (snapshot?.metrics ?? []).compactMap { metric in
        guard let name = sensorFriendlyName(metric),
              cpuNamedSensorNames.contains(where: { name.hasPrefix($0) }),
              let value = thermalCurrentValue(metric),
              let key = smcTemperatureRawKey(metric) else { return nil }
        return NamedSensorTemperature(value: value, name: name, rawKey: key,
                                      source: metric.source, sampledAt: metric.sampledAt)
    }
    return candidates.max { $0.value < $1.value }
}

/// GPU 温度（UI-26b：语义由「精确名 GPU 单键」改「GPU Region 键中当前温度
/// 最高者」，用户 2026-12-30 确认）：前缀匹配（gpuNamedSensorPrefixes，命中
/// V26 的 GPU Region 1–4 四键）；未命名键不参与；无效／过期／缺失／非有限
/// 不参与（不当实时、不造数）；同分取快照顺序首个（与 CPU 一致的确定性
/// 语义，严格小于才替换）；无命中返回 nil。
public func gpuNamedSensorTemperature(_ snapshot: Snapshot?) -> NamedSensorTemperature? {
    let candidates: [NamedSensorTemperature] = (snapshot?.metrics ?? []).compactMap { metric in
        guard let name = sensorFriendlyName(metric),
              gpuNamedSensorPrefixes.contains(where: { name.hasPrefix($0) }),
              let value = thermalCurrentValue(metric),
              let key = smcTemperatureRawKey(metric) else { return nil }
        return NamedSensorTemperature(value: value, name: name, rawKey: key,
                                      source: metric.source, sampledAt: metric.sampledAt)
    }
    return candidates.max { $0.value < $1.value }
}

// MARK: - 候选最高温（V2.1 Task 1；菜单温度口径）

/// 候选最高温摘要（菜单口径）。仅 thermal.peak 有效且值有限时产出；原始键取自
/// 3A 来源文本（peakComponentKey，与详情页同源）：键→部件映射未核实，显示原始
/// 键、不猜部件、不无依据排除恒定键（12 次只读取证：TVMX／TVmS／TVms 恒 61、
/// 其余 233 键变化——全局最高掩盖变化，必须明确标出候选与原始键，收藏可快速
/// 查看真实各项温度）。
public struct CandidatePeakSummary: Equatable, Sendable {
    /// 候选最高温值（°C）。
    public let value: Double
    /// 原始键（3A 来源文本）；来源格式不符为 nil。
    public let rawKey: String?
    /// 来源（可追溯）。
    public let source: String
    /// 采样时间（单调秒）。
    public let sampledAt: Int?

    public init(value: Double, rawKey: String?, source: String, sampledAt: Int?) {
        self.value = value
        self.rawKey = rawKey
        self.source = source
        self.sampledAt = sampledAt
    }
}

/// 候选最高温摘要：仅 thermal.peak 状态 .valid 且值有限时产出；失败／过期／暂停／
/// 缺失一律 nil（不把旧值当实时值、不造数；3A 已保证有效且未过期、按物理点去重）。
/// D11 V1.4 ③注：菜单栏标题与悬停提示已改用 CPU／GPU 命名传感器口径
/// （cpuNamedSensorTemperature／gpuNamedSensorTemperature，用户裁定）；本函数
/// 保留为纯函数（候选最高温语义不变，测试仍覆盖；详情窗口顶部摘要不消费本
/// 函数，不受影响）。
public func candidatePeakSummary(_ snapshot: Snapshot?) -> CandidatePeakSummary? {
    guard let metric = snapshot?[.thermalPeak],
          metric.state == .valid,
          let value = metric.value, value.isFinite else { return nil }
    return CandidatePeakSummary(value: value,
                                rawKey: peakComponentKey(metric),
                                source: metric.source,
                                sampledAt: metric.sampledAt)
}

/// 菜单温度口径（V2.1 Task 1「菜单默认 CPU 总占用＋已验证 CPU 温度最高值，缺少
/// 已证 CPU 映射则明确显示候选最高温」）：
/// - 已验证 CPU 温度最高值：仅当存在已验证 CPU 映射（注入 verifiedCpuMetricIDs；
///   当前 0A 能力清单与 3A 注册表键→部件映射未核实、不产 .cpu 分组，生产为空集
///   →走候选口径；不猜映射）；已证集合非空但无有效值时回退候选（不把无效值当
///   实时）；
/// - 候选最高温：thermal.peak（3A 口径：有效且未过期、按物理点去重），一位小数
///   ＋原始键；失败／过期／缺失显示「—」（不当实时、不造数）。
/// D11 V1.4 ③注：菜单栏摘要标题不再消费本函数（D11③改 CPU／GPU 命名传感器
/// 温度口径，用户裁定）；本函数语义不变（已证映射优先／候选回退），保留为
/// 纯函数供测试与只读参考。
public func menuTemperatureText(snapshot: Snapshot?,
                                verifiedCpuMetricIDs: Set<MetricID> = []) -> String {
    if !verifiedCpuMetricIDs.isEmpty {
        let verified = (snapshot?.metrics ?? []).filter { metric in
            verifiedCpuMetricIDs.contains(metric.id) && metric.unit == "°C"
        }
        if let highest = peak(verified.map { thermalCurrentValue($0) }) {
            return String(format: "已证最高 %.1f°C", highest)
        }
    }
    guard let summary = candidatePeakSummary(snapshot) else { return "候选最高 —" }
    if let key = summary.rawKey {
        return String(format: "候选最高 %.1f°C（%@）", summary.value, key)
    }
    return String(format: "候选最高 %.1f°C", summary.value)
}

// MARK: - 两行自定义视图内容与测宽（任务 UI-28，V28 菜单栏两行布局；可测试纯函数）

/// 两行视图分隔文本（UI-28）：「 · 」（与单行标题「占用% · 温度」分隔同
/// 格式，前后半角空格；水平 NSStackView spacing 为 0，段间空隙由本文本
/// 承载，与单行口径字符布局一致）。
public let menuBarTwoLineSeparatorText = " · "

/// 两行视图主文字字号（10 pt：温度上行、暂停前缀——用户裁定「字体可以
/// 适当调小」「其他按建议」；UI-28c V28.2：占用／分隔改回菜单栏原字体，
/// 见 menuBarTwoLineUsageFontSize，不再消费本常量）。
public let menuBarTwoLinePrimaryFontSize: CGFloat = 10

/// 两行视图风扇行字号（9 pt；用户裁定「字体可以适当调小」）。
public let menuBarTwoLineFanFontSize: CGFloat = 9

/// 两行视图占用／分隔字号（UI-28c V28.2：改回菜单栏原字体——派生自
/// menuBarTitleFont().pointSize，实测 13 pt；monospacedDigitSystemFont
/// regular 口径与 menuBarTitleFont 一致，与单行标题字号同源）。占用／分隔
/// 标签创建与宽度公式共用该单一权威——保证渲染字体＝测宽字体（同经
/// menuBarTwoLineLabelFont(pointSize:)，避免固定宽与渲染不符造成裁切或
/// 留白）。
public let menuBarTwoLineUsageFontSize: CGFloat = menuBarTitleFont().pointSize

/// 两行视图分隔字号（UI-28d V28.3：用户 2026-12-31 拍板分隔符「 · 」加大到
/// 15 pt——独立常量、不复用占用常量 menuBarTwoLineUsageFontSize）。
/// separatorLabel 创建与宽度公式分隔段共用该单一权威——渲染字体＝测宽字体
/// （同经 menuBarTwoLineLabelFont(pointSize:)，避免固定宽与渲染不符造成裁切
/// 或留白）。占用标签仍 menuBarTwoLineUsageFontSize（菜单栏原字体 13 pt）不变。
public let menuBarTwoLineSeparatorFontSize: CGFloat = 15

/// V28.3e（用户 2026-12-31 拍板）：菜单栏字体 95% 不透明。必须用动态颜色保持
/// 深浅色自适应——.textColor.withAlphaComponent(0.95) 会在当前外观下被解析固定、
/// 破坏深色模式自适应（黑底黑字）；此处按给定外观动态解析 textColor 再置 95%
/// alpha（主代理实测：浅色黑 95%／深色白 95%）。
public let menuBarTextColor95: NSColor = NSColor(name: nil) { appearance in
    var result: NSColor = .black
    appearance.performAsCurrentDrawingAppearance {
        if let c = NSColor.textColor.usingColorSpace(.sRGB) { result = c }
    }
    return result.withAlphaComponent(0.95)
}

/// 两行自定义视图标签字体（UI-28）：等宽数字、regular 权重（D11② 等宽
/// 数字语义保留；字号由调用方指定——UI-28c V28.2：占用＝菜单栏原字体
/// 13 pt（menuBarTwoLineUsageFontSize）；UI-28d V28.3：分隔＝15 pt 加大
/// （menuBarTwoLineSeparatorFontSize）、温度／前缀 10 pt、风扇 9 pt；
/// V28.3 字重保持 .regular 不加粗——文字加深经标签 textColor 实现，见
/// makeTwoLineLabel）。
public func menuBarTwoLineLabelFont(pointSize: CGFloat) -> NSFont {
    NSFont.monospacedDigitSystemFont(ofSize: pointSize, weight: .regular)
}

/// 以两行视图标签实际字体实测文本段宽度（pt；测宽口径沿用 menuBarTitleWidth
/// 的 NSAttributedString.size()，字体用标签实际字体——测宽与渲染一致，
/// 固定宽贴最坏；V28.1 贴边 0、D12 余量移除，按钮内边距与字体度量取整
/// 不再由余量吸收，实际渲染归运行态）。
public func menuBarTwoLineTextWidth(_ text: String, pointSize: CGFloat) -> CGFloat {
    NSAttributedString(string: text,
                       attributes: [.font: menuBarTwoLineLabelFont(pointSize: pointSize)]).size().width
}

/// 菜单栏两行标题内容（UI-28 V28 布局；纯函数、可测试）。段与水平
/// NSStackView 一一对应：[暂停前缀（运行态隐藏）, 占用, 分隔, 垂直 stack
/// （温度上行, 风扇下行）]。
public struct MenuBarTwoLineContent: Equatable, Sendable {
    /// 暂停前缀段（「暂停 HH:MM:SS · 」，含尾部分隔空格；nil＝运行态）。
    public let pausedPrefix: String?
    /// 占用段（cpu.total「%.0f%%」；缺失「—」）。
    public let usage: String
    /// 温度上行段（「CPU 温度/GPU 温度」如「95.1°C/72.7°C」；缺失「—/—」）。
    public let temperatureLine: String
    /// 风扇下行段（「风扇 %.0f RPM」；过期／无有效值「-RPM」——不是
    /// 「风扇 —」，不当实时）。
    public let fanLine: String

    public init(pausedPrefix: String?, usage: String, temperatureLine: String, fanLine: String) {
        self.pausedPrefix = pausedPrefix
        self.usage = usage
        self.temperatureLine = temperatureLine
        self.fanLine = fanLine
    }
}

/// 菜单栏两行标题内容（UI-28 V28；纯函数）。口径与 menuBarSummaryText cpu
/// 分支共享同一批纯函数原语（该函数输出语义不变、保留为测试权威口径；本
/// 函数为其两行自定义视图的结构化分段形态，测试断言拆段一致性）：
/// - 占用＝cpu.total「%.0f%%」（缺失「—」占位，不造数）；
/// - 温度上行＝cpuNamedSensorTemperature／gpuNamedSensorTemperature（V26
///   映射：CPU 前缀 Performance Core／Super Core 15 键最高温、GPU 前缀 GPU
///   Region 4 键最高温）「%.1f°C/%.1f°C」（无效／过期／缺失经
///   thermalCurrentValue 映射为空→「—」，不当实时）；
/// - 风扇下行＝fastestFanRPM（多风扇取最高有效 RPM，只读复用）「风扇
///   %.0f RPM」；过期／无有效值占位「-RPM」（用户明确补充：展示 -RPM，
///   不是「风扇 —」；暂停时读数过期同走此占位，不当实时）；
/// - 暂停：最左前缀「暂停 HH:MM:SS · 」（formatPauseElapsed %02d 小时
///   口径；小时位超 99 小时为已知限制，D12 裁定：记录即可）。
public func menuBarTwoLineContent(snapshot: Snapshot?, paused: Bool,
                                  pausedElapsed: String) -> MenuBarTwoLineContent {
    let usage = validMetricValue(snapshot?[MetricID(rawValue: "cpu.total")])
        .map { String(format: "%.0f%%", $0) } ?? "—"
    let cpuTempText = cpuNamedSensorTemperature(snapshot)
        .map { String(format: "%.1f°C", $0.value) } ?? "—"
    let gpuTempText = gpuNamedSensorTemperature(snapshot)
        .map { String(format: "%.1f°C", $0.value) } ?? "—"
    let fanText = fastestFanRPM(snapshot)
        .map { String(format: "风扇 %.0f RPM", $0) } ?? "-RPM"
    return MenuBarTwoLineContent(
        pausedPrefix: paused ? "暂停 \(pausedElapsed) · " : nil,
        usage: usage,
        temperatureLine: "\(cpuTempText)/\(gpuTempText)",
        fanLine: fanText)
}

/// 两行视图温度行 attributedString（UI-28d V28.3；纯函数、可测试）：温度两数
/// 分别按弹窗阈值色着色——只读复用 MonitorStyle.thermalValueAccentColor
/// （>95 红／>90 浅红／>80 浅橙／其余及 nil 不着色；与弹窗 ThermalView／
/// CompactThermalPanel 同一阈值权威，绝不另造判定）；Color→NSColor 经
/// NSColor(_: SwiftUI.Color) 转换（macOS 11+，import SwiftUI）。nil（无效／
/// 缺失／过期「—」）与「/」分隔段用 menuBarTextColor95（UI-28e V28.3e：
/// 95% 不透明动态颜色、深浅色自适应，中性、不造数）；单位「°C」
/// 跟随其前数字同色（与弹窗「整值着色」口径一致）。字体＝
/// menuBarTwoLineLabelFont(pointSize: menuBarTwoLinePrimaryFontSize)（10 pt
/// regular，与宽度公式测宽口径完全一致——颜色不影响宽、等宽数字保持）。
/// 字符串口径与 menuBarTwoLineContent 温度行逐字一致（语义不变、只是带色）。
public func menuBarTemperatureAttributedString(snapshot: Snapshot?) -> NSAttributedString {
    let cpuSensor = cpuNamedSensorTemperature(snapshot)
    let gpuSensor = gpuNamedSensorTemperature(snapshot)
    let cpuText = cpuSensor.map { String(format: "%.1f°C", $0.value) } ?? "—"
    let gpuText = gpuSensor.map { String(format: "%.1f°C", $0.value) } ?? "—"
    let result = NSMutableAttributedString()
    // 追加一段：阈值色（阈值函数返回 nil→menuBarTextColor95 基色不着色）＋
    // 标签同口径字体。
    func appendSegment(_ text: String, sensorValue: Double?) {
        let color: NSColor
        if let accent = MonitorStyle.thermalValueAccentColor(value: sensorValue) {
            color = NSColor(accent)
        } else {
            color = menuBarTextColor95
        }
        result.append(NSAttributedString(
            string: text,
            attributes: [.font: menuBarTwoLineLabelFont(pointSize: menuBarTwoLinePrimaryFontSize),
                         .foregroundColor: color]))
    }
    appendSegment(cpuText, sensorValue: cpuSensor?.value)
    appendSegment("/", sensorValue: nil)
    appendSegment(gpuText, sensorValue: gpuSensor?.value)
    return result
}

/// 菜单栏悬停提示（D11 V1.4 ③，用户裁定；V2.1 Task 1「标出来源、采样时间」
/// 语义保留）：CPU／GPU 命名传感器温度的值、命中传感器名与原始键、来源、
/// 采样时间与暂停状态；键→部件映射未核实声明保留（既有语义）；失败／过期
/// 明示不当实时（不造数）。
public func menuBarHelpText(snapshot: Snapshot?, paused: Bool) -> String {
    var lines: [String] = []
    if let cpu = cpuNamedSensorTemperature(snapshot) {
        lines.append(String(format: "CPU 温度：%.1f °C", cpu.value))
        lines.append(namedSensorHelpLine(cpu))
        lines.append("来源：\(cpu.source)")
        lines.append("样本时间：单调秒 \(cpu.sampledAt.map(String.init) ?? "尚未采样")")
    } else {
        lines.append("CPU 温度：—（无有效且未过期的 CPU 命名传感器读数；失败与过期不当实时）")
    }
    if let gpu = gpuNamedSensorTemperature(snapshot) {
        lines.append(String(format: "GPU 温度：%.1f °C", gpu.value))
        lines.append(namedSensorHelpLine(gpu))
        lines.append("来源：\(gpu.source)")
        lines.append("样本时间：单调秒 \(gpu.sampledAt.map(String.init) ?? "尚未采样")")
    } else {
        lines.append("GPU 温度：—（无有效且未过期的 GPU 命名传感器读数；失败与过期不当实时）")
    }
    if paused {
        lines.append("监控已暂停：数值冻结，非实时值")
    }
    return lines.joined(separator: "\n")
}

/// 命名传感器悬停行（传感器名＋原始键＋映射未核实声明——既有语义保留）。
private func namedSensorHelpLine(_ sensor: NamedSensorTemperature) -> String {
    "传感器：\(sensor.name)（原始键 \(sensor.rawKey)；键→部件映射未核实，不猜部件）"
}

// MARK: - 状态项固定宽度（任务 UI-12，D12：贴最坏格式＋一点；取代 D11② 单一 350 pt 常量）

/// 菜单栏标题字体（与 statusItem.button 一致：等宽数字、菜单栏字号、regular
/// 权重——D11② 等宽数字语义保留；D12 宽度实测同口径）。
public func menuBarTitleFont() -> NSFont {
    NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize,
                                     weight: .regular)
}

/// 以菜单栏字体实测标题串宽度（pt；D12 实测口径：NSAttributedString.size()，
/// 与 statusItem.button 同字体；启动时计算一次，状态内恒定）。
public func menuBarTitleWidth(_ text: String) -> CGFloat {
    NSAttributedString(string: text, attributes: [.font: menuBarTitleFont()]).size().width
}

/// 暂停前缀最坏串（D12：「暂停 99:59:59 · 」、含尾部分隔空格）。
/// formatPauseElapsed 以 %02d 输出小时，暂停超 99 小时后小时位变三位、标题宽
/// 一字——已知限制（D12 裁定：记录即可，宽度不扩宽覆盖）。
public let menuBarPausedPrefixWorst = "暂停 99:59:59 · "

/// 结构化两行测宽（pt，UI-28；UI-28c V28.2 字号口径同步）：横向段宽之和
/// ——暂停前缀段（若有）＋占用段＋分隔段（「 · 」）＋max(温度行, 风扇行)；
/// 以标签实际字体实测（占用＝菜单栏原字体 13 pt、分隔＝15 pt 加大
/// （UI-28d V28.3，menuBarTwoLineSeparatorFontSize——与 separatorLabel 创建
/// 同用该常量，渲染＝测宽同口径）、温度 10 pt、风扇 9 pt、前缀 10 pt
/// 等宽数字，与渲染一致；测宽口径沿用 D12 的 NSAttributedString.size()）。
public func menuBarTwoLineSegmentsWidth(_ content: MenuBarTwoLineContent) -> CGFloat {
    var width: CGFloat = 0
    if let pausedPrefix = content.pausedPrefix {
        width += menuBarTwoLineTextWidth(pausedPrefix, pointSize: menuBarTwoLinePrimaryFontSize)
    }
    width += menuBarTwoLineTextWidth(content.usage, pointSize: menuBarTwoLineUsageFontSize)
    width += menuBarTwoLineTextWidth(menuBarTwoLineSeparatorText, pointSize: menuBarTwoLineSeparatorFontSize)
    width += max(
        menuBarTwoLineTextWidth(content.temperatureLine, pointSize: menuBarTwoLinePrimaryFontSize),
        menuBarTwoLineTextWidth(content.fanLine, pointSize: menuBarTwoLineFanFontSize))
    return width
}

/// 运行态最坏形态清单（UI-28：D12 口径延续，结构化两行形态——取代单行字符串
/// 清单 menuBarWorstCaseRunningTitles，宽度口径改分段实测，见
/// menuBarTwoLineSegmentsWidth）。占用（满值「100%」／全缺失「—」）×温度行
/// （最坏「100.0°C/100.0°C」／全缺失「—/—」）×风扇行（上限「风扇 99999
/// RPM」／占位「-RPM」）全组合；温度 100.0–999.9°C 数值位同宽（沿用旧清单
/// 覆盖口径）、风扇按 99999 RPM 上限覆盖。
public let menuBarWorstCaseRunningContents: [MenuBarTwoLineContent] = [
    MenuBarTwoLineContent(pausedPrefix: nil, usage: "100%",
                          temperatureLine: "100.0°C/100.0°C", fanLine: "风扇 99999 RPM"),
    MenuBarTwoLineContent(pausedPrefix: nil, usage: "100%",
                          temperatureLine: "100.0°C/100.0°C", fanLine: "-RPM"),
    MenuBarTwoLineContent(pausedPrefix: nil, usage: "100%",
                          temperatureLine: "—/—", fanLine: "风扇 99999 RPM"),
    MenuBarTwoLineContent(pausedPrefix: nil, usage: "100%",
                          temperatureLine: "—/—", fanLine: "-RPM"),
    MenuBarTwoLineContent(pausedPrefix: nil, usage: "—",
                          temperatureLine: "100.0°C/100.0°C", fanLine: "风扇 99999 RPM"),
    MenuBarTwoLineContent(pausedPrefix: nil, usage: "—",
                          temperatureLine: "100.0°C/100.0°C", fanLine: "-RPM"),
    MenuBarTwoLineContent(pausedPrefix: nil, usage: "—",
                          temperatureLine: "—/—", fanLine: "风扇 99999 RPM"),
    MenuBarTwoLineContent(pausedPrefix: nil, usage: "—",
                          temperatureLine: "—/—", fanLine: "-RPM"),
]

/// 暂停态最坏形态清单（UI-28：最坏前缀 menuBarPausedPrefixWorst「暂停
/// 99:59:59 · 」＋各运行态最坏形态，一一对应，结构锁定）。
public let menuBarWorstCasePausedContents: [MenuBarTwoLineContent] =
    menuBarWorstCaseRunningContents.map {
        MenuBarTwoLineContent(pausedPrefix: menuBarPausedPrefixWorst,
                              usage: $0.usage, temperatureLine: $0.temperatureLine,
                              fanLine: $0.fanLine)
    }

/// 宽度余量（pt，V28.1 用户裁定 2026-12-31：贴边直接为 0、余量移除——
/// 取代 D12「一点」8 pt 与 UI-28 沿用值；按钮内边距与字体度量取整不再由
/// 余量吸收，实际渲染归运行态，见任务报告风险节）。
public let menuBarStatusItemWidthMargin: CGFloat = 0

/// 运行态固定宽（pt，UI-28 两行结构重算；D12 口径延续）＝运行态最坏结构化
/// 形态实测宽＋余量。惰性全局常量：首次访问（启动，MenuBarController.init，
/// 主线程）以标签实际字体实测一次，进程生命周期内恒定；状态内宽度恒定，
/// 刷新不触碰（长度仅在暂停／恢复离散切换时设置，见
/// applyStatusItemLengthIfNeeded）。
public let menuBarStatusItemRunningLength: CGFloat =
    (menuBarWorstCaseRunningContents.map { menuBarTwoLineSegmentsWidth($0) }.max() ?? 0)
        + menuBarStatusItemWidthMargin

/// 暂停态固定宽（pt，UI-28）＝暂停态最坏结构化形态（最坏前缀＋运行态最坏
/// 形态）实测宽＋余量；等价于「运行态最坏实测＋前缀实测＋余量」（余量计
/// 一次，不重复计入）。暂停小时位超 99 小时为已知限制（见
/// menuBarPausedPrefixWorst）。
public let menuBarStatusItemPausedLength: CGFloat =
    (menuBarWorstCasePausedContents.map { menuBarTwoLineSegmentsWidth($0) }.max() ?? 0)
        + menuBarStatusItemWidthMargin

// MARK: - 菜单栏控制器

/// 菜单栏控制器（主线程）：NSStatusItem 常驻入口。
/// - 标题＝两行自定义视图（UI-28 V28：CPU 摘要占用／分隔垂直居中跨行＋温度
///   上行／风扇下行左对齐，水平 NSStackView 装于 statusItem.button；内容＝
///   menuBarTwoLineContent 结构化分段，口径与 menuBarSummaryText cpu 分支
///   同源）；其他指标→单行标题（menuBarSummaryText 既有口径，摘要指标切换
///   机制不变）；悬停＝menuBarHelpText（CPU／GPU 命名传感器来源、采样时间、
///   暂停状态）；
/// - 状态项固定宽度＋标题等宽数字（D11 V1.4 ②消除刷新飘动；D12／UI-12 宽度
///   贴最坏格式＋一点；UI-28 按两行结构化形态重算，见
///   menuBarStatusItemRunningLength／
///   menuBarStatusItemPausedLength）；
/// - 单击切换原生临时 NSPopover（V2.1 Task 1；原按钮无 action，本版接线）：
///   内容共享同一 MonitorModel（单一数据源）；弹窗独立可见状态不覆盖详情；
/// - 保留原菜单各操作：打开详情、显示／隐藏悬浮窗（弹窗底部），摘要指标切换、
///   暂停／继续监控、设置、退出（弹窗顶部「更多」）；
/// - 快照与暂停状态变化→刷新标题与悬停提示（Combine 订阅 @Published；只读快照）。
@MainActor
public final class MenuBarController: NSObject {
    /// 菜单动作（装配层接线，见 MacHealthMonitorApp.swift AppHolder）。
    public struct Actions {
        public var onOpenDetail: () -> Void
        public var onToggleFloating: () -> Void
        public var onOpenSettings: () -> Void
        public var onQuit: () -> Void

        public init(onOpenDetail: @escaping () -> Void,
                    onToggleFloating: @escaping () -> Void,
                    onOpenSettings: @escaping () -> Void,
                    onQuit: @escaping () -> Void) {
            self.onOpenDetail = onOpenDetail
            self.onToggleFloating = onToggleFloating
            self.onOpenSettings = onOpenSettings
            self.onQuit = onQuit
        }
    }

    private let statusItem: NSStatusItem
    private let model: MonitorModel
    private let runtime: MonitorRuntime
    private let actions: Actions
    private var cancellables: Set<AnyCancellable> = []
    /// 当前显示的摘要指标（默认 CPU；设计 §2.1 可切换）。
    private var selection: MenuSummaryMetric = .cpu
    /// 当前已应用状态项宽度对应的暂停态（nil＝尚未应用；D12 离散切换检测：
    /// 宽度仅在暂停态实际变化时设置，同态重复通知不重设——状态内无 frame
    /// 变动，刷新不引起状态项或弹窗移动）。
    private var appliedLengthPaused: Bool?
    /// 两行自定义视图（UI-28 V28）：水平 NSStackView 段——[暂停前缀（运行态
    /// 隐藏）, 占用, 分隔, 垂直 stack（温度上行, 风扇下行）]，装于
    /// statusItem.button（居中＋边缘 0 边距，V28.1 贴边）；nil＝尚未装配。摘要指标
    /// 切到非 CPU 时整 stack 隐藏、button 回单行标题口径（menuBarSummaryText
    /// 既有形态，切换机制不变；切回 CPU 恢复显示）。
    private var twoLineStack: NSStackView?
    private var twoLinePrefixLabel: NSTextField?
    private var twoLineUsageLabel: NSTextField?
    private var twoLineTemperatureLabel: NSTextField?
    private var twoLineFanLabel: NSTextField?
    /// 弹窗控制器（V2.1 Task 1）：共享 model/runtime（单一数据源）；super.init
    /// 后创建（两阶段初始化，与 FloatingPanelController 同模式；闭包仅用户交互
    /// 后执行，[weak self] 捕获安全）。
    private var popoverController: MenuPopoverController?

    public init(model: MonitorModel, runtime: MonitorRuntime, actions: Actions) {
        self.model = model
        self.runtime = runtime
        self.actions = actions
        // D12（UI-12）：固定宽贴最坏格式＋一点——运行态取运行态常量（UI-28
        // 两行结构化最坏形态实测＋余量，启动时以标签实际字体实测一次，见
        // menuBarStatusItemRunningLength），取代 D11② 单一 350 pt 常量；暂停
        // 态仅在暂停／恢复离散切换时设暂停态常量（applyStatusItemLengthIfNeeded），
        // 状态内宽度恒定。
        statusItem = NSStatusBar.system.statusItem(withLength: menuBarStatusItemRunningLength)
        super.init()
        // D11 V1.4 ②（UI-11）：标题等宽数字——同格式字符宽度恒定（95.1／72.7／
        // 00:00:00 等数字等宽），配合固定宽度状态项消除刷新飘动；字号取系统
        // 菜单栏字号、权重 regular 与菜单栏默认一致（视觉大小不变）。
        // UI-28 注：该字体服务单行标题口径（非 CPU 指标路径）；两行自定义
        // 视图标签用自有等宽数字字体（UI-28c V28.2：占用／分隔＝菜单栏原
        // 字体 13 pt、温度／前缀 10 pt、风扇 9 pt，见 menuBarTwoLineLabelFont）。
        statusItem.button?.font = NSFont.monospacedDigitSystemFont(
            ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        // UI-28：标题渲染统一走 updateTitle（CPU 摘要→两行自定义视图；非 CPU
        // 指标→单行标题既有口径），同时设置悬停提示。
        updateTitle()
        // D12（UI-12）：按初始暂停态设置状态项宽度（正常启动未暂停→运行态
        // 常量；离散检测 appliedLengthPaused 记录已应用态，暂停态创建时同步
        // 纠正，不等异步订阅首帧）。
        applyStatusItemLengthIfNeeded()
        // 单击切换弹窗（原按钮无 action；V2.1 Task 1 接线）。
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusButtonTapped)
        popoverController = MenuPopoverController(
            model: model, runtime: runtime,
            handlers: MenuPopoverController.Handlers(
                onOpenDetail: { [weak self] in self?.actions.onOpenDetail() },
                onToggleFloating: { [weak self] in self?.actions.onToggleFloating() },
                onOpenSettings: { [weak self] in self?.actions.onOpenSettings() },
                onQuit: { [weak self] in self?.actions.onQuit() },
                onSummaryMetric: { [weak self] metric in self?.selectSummaryMetric(metric) }))
        // 快照与暂停状态变化→刷新标题（只读快照；主线程合并）。
        model.$snapshot
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateTitle() }
            .store(in: &cancellables)
        runtime.pauseControl.$isPaused
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                // D12（UI-12）：暂停／恢复是设置状态项宽度的唯一离散状态变更
                // 点（状态内宽度恒定，刷新不触碰 length）；随后刷新标题与
                // 悬停提示（既有语义不变）。
                self?.applyStatusItemLengthIfNeeded()
                self?.updateTitle()
            }
            .store(in: &cancellables)
        runtime.pauseControl.$pausedElapsedText
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateTitle() }
            .store(in: &cancellables)
    }

    private func currentSummaryText() -> String {
        menuBarSummaryText(selection: selection, snapshot: model.snapshot,
                           paused: runtime.isPaused,
                           pausedElapsed: runtime.pauseControl.pausedElapsedText)
    }

    private func currentHelpText() -> String {
        menuBarHelpText(snapshot: model.snapshot, paused: runtime.isPaused)
    }

    /// 刷新标题与悬停提示（UI-28：CPU 摘要→两行自定义视图——占用／分隔／
    /// 暂停前缀垂直居中跨行、温度上行／风扇下行左对齐；其他指标→单行标题
    /// （menuBarSummaryText 既有口径，摘要指标切换机制不变）。D12：只改内容
    /// 不改 length——状态项宽度仅在暂停／恢复离散切换时设置
    /// （applyStatusItemLengthIfNeeded），刷新不引起状态项或弹窗移动）。
    private func updateTitle() {
        guard let button = statusItem.button else { return }
        if selection == .cpu {
            // 两行自定义视图：清单行标题，更新各段文本（首次使用即装配；只改
            // 文本不重建视图，避免布局抖动）。
            installTwoLineStackIfNeeded()
            twoLineStack?.isHidden = false
            button.title = ""
            let content = menuBarTwoLineContent(
                snapshot: model.snapshot, paused: runtime.isPaused,
                pausedElapsed: runtime.pauseControl.pausedElapsedText)
            twoLinePrefixLabel?.stringValue = content.pausedPrefix ?? ""
            twoLinePrefixLabel?.isHidden = content.pausedPrefix == nil
            twoLineUsageLabel?.stringValue = content.usage
            // UI-28d V28.3：温度行改 attributedString——两数分别按弹窗阈值着色
            // （menuBarTemperatureAttributedString，只读复用 MonitorStyle.
            // thermalValueAccentColor；字符串口径与 content.temperatureLine
            // 逐字一致，着色是视图层渲染、不改内容语义）。
            twoLineTemperatureLabel?.attributedStringValue =
                menuBarTemperatureAttributedString(snapshot: model.snapshot)
            twoLineFanLabel?.stringValue = content.fanLine
        } else {
            // 非 CPU 指标：单行标题（既有口径；两行 stack 整体隐藏，切回 CPU
            // 恢复显示）。
            twoLineStack?.isHidden = true
            button.title = currentSummaryText()
        }
        button.toolTip = currentHelpText()
    }

    /// 装配两行自定义视图（UI-28 V28；幂等——仅首次装配，后续刷新只改段文本）。
    /// 布局（用户拍板布局图）：
    /// - 水平 NSStackView（spacing 0、alignment .centerY——占用／分隔／暂停
    ///   前缀垂直居中跨两行）按序 [暂停前缀, 占用, 分隔, 垂直 stack]；
    /// - 垂直 NSStackView（alignment .leading——两行左缘对齐）按序 [温度上行,
    ///   风扇下行]；
    /// - 标签等宽数字字体（占用／分隔＝菜单栏原字体 13 pt（UI-28c V28.2）、
    ///   温度／前缀 10 pt、风扇 9 pt；UI-28d V28.3：分隔＝15 pt 加大、字重
    ///   仍 .regular 不加粗；D11② 保留）；
    /// - stack 居中于 button、边缘 0 边距（V28.1 用户裁定贴边 0、余量移除；
    ///   下方两条不等式为「stack 不溢出 button」护栏，仅边距归 0、约束保留）；
    /// - 与单行标题口径互斥呈现：stack 隐藏时 button.title 生效（非 CPU 指标
    ///   路径），stack 显示时 button.title 置空。
    private func installTwoLineStackIfNeeded() {
        guard twoLineStack == nil, let button = statusItem.button else { return }
        let prefixLabel = Self.makeTwoLineLabel(pointSize: menuBarTwoLinePrimaryFontSize)
        let usageLabel = Self.makeTwoLineLabel(pointSize: menuBarTwoLineUsageFontSize)
        // UI-28d V28.3：分隔标签加大到 15 pt（menuBarTwoLineSeparatorFontSize，
        // 与宽度公式分隔段同用该常量——渲染＝测宽同口径）。
        let separatorLabel = Self.makeTwoLineLabel(pointSize: menuBarTwoLineSeparatorFontSize)
        separatorLabel.stringValue = menuBarTwoLineSeparatorText
        let temperatureLabel = Self.makeTwoLineLabel(pointSize: menuBarTwoLinePrimaryFontSize)
        let fanLabel = Self.makeTwoLineLabel(pointSize: menuBarTwoLineFanFontSize)
        let verticalStack = NSStackView(views: [temperatureLabel, fanLabel])
        verticalStack.orientation = .vertical
        verticalStack.alignment = .leading
        verticalStack.spacing = 0
        let stack = NSStackView(views: [prefixLabel, usageLabel, separatorLabel, verticalStack])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: button.leadingAnchor,
                                           constant: 0),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: button.trailingAnchor,
                                            constant: 0),
        ])
        twoLineStack = stack
        twoLinePrefixLabel = prefixLabel
        twoLineUsageLabel = usageLabel
        twoLineTemperatureLabel = temperatureLabel
        twoLineFanLabel = fanLabel
    }

    /// 两行视图标签（UI-28）：等宽数字字体（字号由调用方指定——UI-28c
    /// V28.2：占用＝菜单栏原字体 13 pt；UI-28d V28.3：分隔＝15 pt 加大、
    /// 温度／前缀 10 pt、风扇 9 pt；字重仍 .regular 不加粗）、不可编辑不可选、
    /// 无边框、透明背景（菜单栏文本外观；UI-28e V28.3e：显式 menuBarTextColor95
    /// 动态颜色——用户 2026-12-31 拍板 95% 不透明，深浅色自适应保留：浅色黑
    /// 95%／深色白 95%，取代 NSTextField 默认 labelColor A=0.847 发淡；温度标签随后被
    /// attributedStringValue 覆盖颜色 run，本设置为兜底、不冲突；颜色随
    /// button 有效外观——深浅色随系统菜单栏口径，无头环境实际渲染归运行态，
    /// 见任务报告风险节）。
    private static func makeTwoLineLabel(pointSize: CGFloat) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = menuBarTwoLineLabelFont(pointSize: pointSize)
        // UI-28e V28.3e：95% 不透明动态颜色（menuBarTextColor95——按外观动态
        // 解析 textColor 再置 95% alpha，深浅色自适应保留；字重不加粗——仍
        // .regular，见 menuBarTwoLineLabelFont；严禁直接 .textColor.withAlphaComponent
        // ——会在当前外观下解析固定、破坏深色模式自适应，见常量注释）。
        label.textColor = menuBarTextColor95
        label.isEditable = false
        label.isSelectable = false
        label.isBordered = false
        label.isBezeled = false
        label.drawsBackground = false
        return label
    }

    /// 暂停／恢复切换（离散状态变更）设置状态项宽度（D12：仅两固定宽——
    /// menuBarStatusItemRunningLength／menuBarStatusItemPausedLength，启动时
    /// 实测一次；同态重复通知不重设；暂停小时位超 99 小时为已知限制，宽度
    /// 不扩宽覆盖，见 menuBarPausedPrefixWorst）。
    private func applyStatusItemLengthIfNeeded() {
        let isPaused = runtime.isPaused
        guard appliedLengthPaused != isPaused else { return }
        appliedLengthPaused = isPaused
        statusItem.length = isPaused
            ? menuBarStatusItemPausedLength
            : menuBarStatusItemRunningLength
    }

    /// 当前显示的摘要指标（弹窗「更多」摘要指标切换用）。
    public var currentSummaryMetric: MenuSummaryMetric { selection }

    /// 切换摘要指标（弹窗「更多」）：刷新标题与悬停提示。
    public func selectSummaryMetric(_ metric: MenuSummaryMetric) {
        selection = metric
        updateTitle()
    }

    /// 状态栏按钮单击：切换弹窗（V2.1 Task 1 点击接线；呈现与可见性独立语义
    /// 由 MenuPopoverController 承载，测试以呈现记录器覆盖）。
    @objc private func statusButtonTapped() {
        popoverController?.toggle(anchor: statusItem.button)
    }

    /// 注销：移除状态项与订阅（退出路径调用；设计 §3.1「窗口与通知」行）。
    public func destroy() {
        cancellables.removeAll()
        popoverController?.dismiss()
        NSStatusBar.system.removeStatusItem(statusItem)
    }
}
