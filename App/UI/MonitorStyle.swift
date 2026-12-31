import SwiftUI
import AppKit

// 紧凑界面共用样式（任务 UI-01，计划 UI-01 节；设计 D1 布局、D2 字体、D3 材质与颜色）。
// 集中定义布局常量、D2 字体、系统颜色、窗口材质与物理像素发丝线；后续任务
// （UI-02 至 UI-06）只消费这些接口，不在此之外另定义样式常量。
// UI-27（V27 四点调整；用户 2026-12-30 逐条确认；任务 ui27）：新增温度阈值
// 色常量与纯函数 thermalValueAccentColor（80／90／95 三档阈值；主界面
// ThermalView.sensorRow 与弹窗 CompactThermalPanel 温度行两侧共用，样式
// 权威在本文件；nil 表示不着色——无效／占位值用）。其余常量零改动。
// 材质只在根容器应用一次（MonitorWindowMaterial，由后续接线任务装配），
// 不向各分组重复叠加；本文件组件自身不铺材质背景。
// 字体使用系统字体及其中文回退（Font.system 默认回退行为）；数字启用等宽数字，
// 名称不使用等宽字体（D2）；所有值为默认字号，行以最小高度承载，辅助功能放大时
// 允许垂直增长（D2）。无第三方依赖；仅用 macOS 14 可用 API。

enum MonitorStyle {
    // MARK: - 布局常量（D1）

    /// 普通行高：连续温度行基线差 24 pt（D1 锚点「连续行基线差 24 pt」）。
    static let rowHeight: CGFloat = 24
    /// 风扇行高：相邻风扇名称基线差 42 pt（D1 锚点，风扇双行）。
    static let fanRowHeight: CGFloat = 42
    /// 主读数区宽：左边约 316 pt 为主读数区，不是整窗宽度（D1）。
    static let primaryWidth: CGFloat = 316
    /// 比例条宽：约 156 pt（D1 锚点「条宽约 156」；不平铺到宽窗口右边）。
    static let barWidth: CGFloat = 156
    /// 比例条高：16 pt（D1 锚点）。
    static let barHeight: CGFloat = 16
    /// 比例条圆角：2 pt（D5）。
    static let barCornerRadius: CGFloat = 2
    /// 分组标题行高：约 22 pt（D2「标题行约 22 pt」）。
    static let sectionTitleHeight: CGFloat = 22
    /// 分组标题图标字号：15–16 pt 区间取 15（D1 锚点「图标 15–16 pt」）。
    static let sectionSymbolSize: CGFloat = 15
    /// 分组图标与标题图文距：6 pt（D1 锚点）。
    static let sectionSymbolTextSpacing: CGFloat = 6
    /// 名称（含冒号）与数值的视觉间距：冒号后 2–4 pt 取 3，避免双重留白（D1/D2）。
    static let nameValueSpacing: CGFloat = 3

    // MARK: - 字体（D2）

    /// 一级标题：13 pt 粗体，主文字色（D2）。
    static let titleFont: Font = .system(size: 13, weight: .bold)
    /// 名称与冒号：13 pt 常规；不对名称使用等宽字体（D2）。
    static let nameFont: Font = .system(size: 13)
    /// 当前数值及单位：13 pt 粗体＋等宽数字；紧邻名称、同一首基线（D2）。
    static let valueFont: Font = .system(size: 13, weight: .bold).monospacedDigit()
    /// 辅助信息：转速、组摘要、来源、时间、历史值；11 pt 常规＋等宽数字，
    /// 次要文字色（D2）。
    static let auxiliaryFont: Font = .system(size: 11).monospacedDigit()
    /// 状态文本：12 pt 中等（D2「分段文本、状态 12 pt 常规／中等」取中等；
    /// 分段文本优先原生控件字形，状态须有文字）。
    static let statusFont: Font = .system(size: 12, weight: .medium)

    // MARK: - 颜色（D3）

    /// 主文字色：系统主文字色，浅色深色自适应（D3）。
    static let textPrimary: Color = .primary
    /// 次要文字色：系统次文字色，浅色深色自适应（D3）。
    static let textSecondary: Color = .secondary
    /// 比例条轨道色：低对比背景（D5；与现有风扇条轨道同口径）。
    static let barTrackColor: Color = Color.secondary.opacity(0.15)
    /// 比例条填充色：纯系统绿（D5；无渐变、无阴影，不用橙色红色——仅警告/严重
    /// 状态才用橙红且须配文字，D3）。
    static let barFillColor: Color = Color(nsColor: .systemGreen)
    /// 比例条边框色：系统分隔色（D3）。
    static let barBorderColor: Color = Color(nsColor: .separatorColor)

    // MARK: - 温度阈值色（UI-27 点④，V27 用户已确认设计）

    /// 温度阈值常量（°C）：80／90／95 三档（V27 用户 2026-12-30 确认；
    /// 主界面与弹窗两侧共用，阈值口径唯一权威在本文件）。
    static let thermalThresholdWarm: Double = 80
    static let thermalThresholdHot: Double = 90
    static let thermalThresholdCritical: Double = 95
    /// 浅橙（>80–≤90 档）：系统橙 65% 不透明。
    static let thermalWarmColor: Color = Color(nsColor: .systemOrange).opacity(0.65)
    /// 浅红（>90–≤95 档）：系统红 60% 不透明。
    static let thermalHotColor: Color = Color(nsColor: .systemRed).opacity(0.6)
    /// 红（>95 档）：系统红（不透明）。
    static let thermalCriticalColor: Color = Color(nsColor: .systemRed)

    /// 温度值阈值着色（UI-27 点④；纯函数、两侧共用、可测试）：分层判定——
    /// value 为 nil→nil（不着色，无效／占位值用）；>95→红；>90→浅红；
    /// >80→浅橙；其余→nil。边界口径：80.0→nil、80.1→浅橙、90.0→浅橙、
    /// 90.1→浅红、95.0→浅红、95.1→红（阈值为「大于」判定，等值不上档）。
    /// NaN 各比较均 false→nil（不着色）；±∞ 走数值分支（+∞>95→红、
    /// −∞ 各比较均 false→nil）——纯函数比较语义，不另造判定。
    static func thermalValueAccentColor(value: Double?) -> Color? {
        guard let value else { return nil }
        if value > thermalThresholdCritical { return thermalCriticalColor }
        if value > thermalThresholdHot { return thermalHotColor }
        if value > thermalThresholdWarm { return thermalWarmColor }
        return nil
    }

    // MARK: - 物理像素发丝线（D5）

    /// 1 物理像素换算为点（D5 轨道「一个物理像素边框」）。
    /// displayScale 由环境读取（MonitorProgressBar 经 @Environment 取得）；
    /// 非 Retina（scale=1）时为 1 pt，异常 scale 兜底为 1。
    static func hairlineWidth(displayScale: CGFloat) -> CGFloat {
        return 1 / max(displayScale, 1)
    }
}

// MARK: - 窗口材质（D3）

/// 窗口材质背景：原生菜单材质、窗口后混合（D3 建议「窗口后混合的菜单材质」）。
/// 仅供 MonitorWindowMaterial 使用；只在根容器应用一次，不向分组重复叠加。
private struct MonitorMaterialBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .menu
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// 窗口材质修饰器（D3）：读取 accessibilityReduceTransparency——
/// - 正常：铺一层原生菜单材质（窗口后混合）；
/// - 降低透明度：改用不透明窗口背景（D3「降低透明度时用不透明窗口背景」）。
/// 只在根容器应用一次（后续接线任务装配）；displayScale 由样式层另经
/// MonitorStyle.hairlineWidth 读取，用于 D5 轨道一个物理像素边框。
struct MonitorWindowMaterial: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Color(nsColor: .windowBackgroundColor))
        } else {
            content.background(MonitorMaterialBackground())
        }
    }
}

extension View {
    /// 应用窗口材质（D3）：只应在根容器调用一次，不向各分组重复叠加。
    func monitorWindowMaterial() -> some View {
        modifier(MonitorWindowMaterial())
    }
}
