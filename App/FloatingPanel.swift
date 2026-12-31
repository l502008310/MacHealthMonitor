import AppKit
import SwiftUI
import MonitorKit

// 悬浮窗（任务 mac-health-4A，计划 4A 节；设计 §2.1 桌面面板）。
// - 默认约 300×180 点，可拖动、锁定、调透明度、选择置顶；
// - 紧凑模式看当前值，详细模式加最近 60 秒走势（定长历史一秒桶，不按点数冒充秒数）；
// - 普通模式不抢键盘焦点（.nonactivatingPanel＋canBecomeKey／canBecomeMain 恒 false）；
// - 记录屏幕与相对位置；外接屏拔除后移回可见区域（originX／originY 纯函数：两轴
//   按可见区域约束；屏幕过小先缩小窗口；恢复位置后再锁定——审查重点 5）；
// - 点击资源行定位详情（资源行→系统页，温度／风扇行→硬件页）；
// - 暂停：显示暂停时间与冻结状态（状态文字，不把旧值当实时值；设计 §2.1）。
// - UI-06（悬浮窗一致性，设计 D8/D2/D3）：FloatingPanelContent 复用 D2 字体
//   （MonitorStyle 常量：名称 13 常规、读数 13 粗体等宽数字、辅助 11、状态 12
//   中等）与 D3 材质（MonitorWindowMaterial 只在内容根容器铺设一次，降低透明
//   度时自动改不透明窗口背景）；最小 280×150 优先保留读数和操作，压缩装饰
//   间距并允许垂直滚动；不添加第二套导航。FloatingPanelController 与
//   panelFitSize 未改。
// - UI-21（V21 运行态 bug 修复，人工已确认设计 2026-12-30）：悬浮窗显示在当前
//   活动显示器——show() 先确保面板位于活动屏可见区域内（activeDisplayScreen 共用
//   选屏口径，与详情窗一致；复用 panelRestorePlan 纯函数，先恢复位置语义不变）；
//   面板内容（展示元素、布局）零改动。
// 渲染行为（NSPanel 实际呈现、透明度、置顶、拔屏视觉）未经 xcodebuild 或运行验证
// （本机 CLT 无 Xcode，xcodebuild -version 退出 1）；位置恢复逻辑由 PanelTests
// 纯函数真实运行覆盖。

// MARK: - 位置恢复纯函数（可测试）

/// X 轴按可见区域约束（计划 4A 示例）：originX(2000, width: 300, visible:
/// 1440×860) == 1140。窗口宽于可见区域时取 minX（随后由缩小逻辑处理尺寸）。
public func originX(_ x: CGFloat, width: CGFloat, visible: CGRect) -> CGFloat {
    max(visible.minX, min(x, visible.maxX - width))
}

/// Y 轴按可见区域约束（与 originX 同口径）。
public func originY(_ y: CGFloat, height: CGFloat, visible: CGRect) -> CGFloat {
    max(visible.minY, min(y, visible.maxY - height))
}

/// 屏幕过小时先缩小窗口：窗口大于可见区域则缩到可见区域尺寸；合适时不放大。
public func panelFitSize(windowSize: CGSize, visible: CGRect) -> CGSize {
    CGSize(width: min(windowSize.width, visible.width),
           height: min(windowSize.height, visible.height))
}

/// 拔屏恢复方案（纯函数结果，控制器按「先恢复位置、再锁定」的顺序应用）。
public struct PanelRestorePlan: Equatable, Sendable {
    /// 目标框架（必要时已缩小，两轴已按可见区域约束）。
    public let targetFrame: CGRect
    /// 是否发生缩小（屏幕过小先缩小窗口）。
    public let didShrink: Bool
    /// 恢复位置后再锁定：锁定窗口在框架恢复后重新施加锁定（审查重点 5：
    /// 必须先移回可见区域再恢复锁定）。
    public let reLockAfterRestore: Bool

    public init(targetFrame: CGRect, didShrink: Bool, reLockAfterRestore: Bool) {
        self.targetFrame = targetFrame
        self.didShrink = didShrink
        self.reLockAfterRestore = reLockAfterRestore
    }
}

/// 恢复方案：窗口完全在新可见区域内返回 nil（无需恢复）；否则先缩小（屏幕过小），
/// 再按两轴约束可见区域；锁定状态决定恢复后是否再锁定。
public func panelRestorePlan(frame: CGRect, visible: CGRect, isLocked: Bool) -> PanelRestorePlan? {
    guard !visible.contains(frame) else { return nil }
    let fitted = panelFitSize(windowSize: frame.size, visible: visible)
    let didShrink = fitted.width != frame.size.width || fitted.height != frame.size.height
    let x = originX(frame.minX, width: fitted.width, visible: visible)
    let y = originY(frame.minY, height: fitted.height, visible: visible)
    return PanelRestorePlan(
        targetFrame: CGRect(x: x, y: y, width: fitted.width, height: fitted.height),
        didShrink: didShrink,
        reLockAfterRestore: isLocked)
}

// MARK: - 活动显示器选择（UI-21 共用选屏口径）

/// 当前活动显示器（UI-21：详情窗与悬浮窗共用——任务要求悬浮窗显示在当前活动
/// 显示器，与详情窗同一选屏逻辑）：优先有键窗口的屏（焦点屏），其次主屏（菜单栏
/// 屏）；多显示器下不默认丢到副屏。仅 NSScreen.screens 为空时返回 nil（理论上
/// 不可达；调用方各自兜底：详情窗 center()、悬浮窗保持原位）。
@MainActor
public func activeDisplayScreen() -> NSScreen? {
    if let keyScreen = NSApp.keyWindow?.screen { return keyScreen }
    return NSScreen.main ?? NSScreen.screens.first
}

// MARK: - 面板设置（持久化偏好）

/// 悬浮窗面板模式（设计 §2.1：紧凑模式看当前值，详细模式加最近 60 秒走势）。
public enum FloatingPanelMode: String, CaseIterable, Sendable {
    case compact = "紧凑"
    case detailed = "详细"
}

/// 悬浮窗设置（主线程；模式／锁定／置顶／透明度，UserDefaults 持久化——
/// 设计 §3.1「首版仅本地保存窗口位置、偏好和收藏」）。
@MainActor
public final class FloatingPanelSettings: ObservableObject {
    private static let modeKey = "floatingPanel.mode"
    private static let lockedKey = "floatingPanel.locked"
    private static let alwaysOnTopKey = "floatingPanel.alwaysOnTop"
    private static let opacityKey = "floatingPanel.opacity"

    @Published public var mode: FloatingPanelMode
    @Published public var isLocked: Bool
    @Published public var alwaysOnTop: Bool
    /// 透明度（0.3…1.0；面板 alphaValue）。
    @Published public var opacity: Double

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let modeRaw = defaults.string(forKey: Self.modeKey) ?? ""
        mode = FloatingPanelMode(rawValue: modeRaw) ?? .compact
        isLocked = defaults.bool(forKey: Self.lockedKey)
        alwaysOnTop = defaults.bool(forKey: Self.alwaysOnTopKey)
        let stored = defaults.double(forKey: Self.opacityKey)
        // 未设置过（0）时取默认不透明；范围约束到 0.3…1.0。
        opacity = stored > 0 ? min(max(stored, 0.3), 1.0) : 1.0
    }

    public func persistMode() { defaults.set(mode.rawValue, forKey: Self.modeKey) }
    public func persistLocked() { defaults.set(isLocked, forKey: Self.lockedKey) }
    public func persistAlwaysOnTop() { defaults.set(alwaysOnTop, forKey: Self.alwaysOnTopKey) }
    public func persistOpacity() { defaults.set(opacity, forKey: Self.opacityKey) }
}

// MARK: - 面板与控制器

/// 悬浮窗面板：普通模式不抢键盘焦点（canBecomeKey／canBecomeMain 恒 false，
/// 设计 §2.1「普通模式不抢键盘焦点」）。
final class FloatingNSPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 悬浮窗控制器（主线程）：NSPanel 呈现、拖动／锁定／透明度／置顶、拔屏恢复、
/// 点击行定位详情。渲染行为未经原生验证（见文件头）；位置恢复经纯函数覆盖。
@MainActor
public final class FloatingPanelController: NSObject, NSWindowDelegate {
    /// 默认约 300×180 点（设计 §2.1）。
    public static let defaultSize = CGSize(width: 300, height: 180)

    private static let frameKey = "floatingPanel.frame"
    private static let screenKey = "floatingPanel.screen"

    /// 面板动作：定位详情（目标标签页：0 系统／1 硬件；nil 仅打开详情）。
    public struct Actions {
        public var onOpenDetail: (Int?) -> Void
        public init(onOpenDetail: @escaping (Int?) -> Void) {
            self.onOpenDetail = onOpenDetail
        }
    }

    private let panel: FloatingNSPanel
    private let model: MonitorModel
    private let runtime: MonitorRuntime
    private let actions: Actions
    /// 面板设置（模式／锁定／置顶／透明度；内容视图观察同一对象）。
    public let settings: FloatingPanelSettings
    private let defaults = UserDefaults.standard

    public init(model: MonitorModel, runtime: MonitorRuntime, actions: Actions) {
        self.model = model
        self.runtime = runtime
        self.actions = actions
        settings = FloatingPanelSettings()
        // 两阶段初始化：super.init 前不得调用实例方法，恢复位置用静态函数。
        let frame = FloatingPanelController.restoredFrame(defaults: defaults)
        panel = FloatingNSPanel(contentRect: frame,
                                styleMask: [.nonactivatingPanel, .titled, .closable, .resizable],
                                backing: .buffered, defer: false)
        super.init()
        panel.delegate = self
        panel.title = "MacHealthMonitor 悬浮窗"
        panel.isMovableByWindowBackground = true  // 可拖动
        panel.collectionBehavior = [.canJoinAllSpaces]
        // M1 修复（4A 复审待核实项）：NSPanel 默认关闭即释放；本面板带关闭钮（.closable）
        // 且控制器以 let panel 持引用，若不关闭该项，用户经关闭钮关闭后再点「显示悬浮窗」
        // 会经 toggle() 读取 isVisible 访问已释放窗口。与设置窗口口径一致
        // （MacHealthMonitorApp.swift AppDelegate.openSettings）。
        panel.isReleasedWhenClosed = false
        applySettingsToPanel()
        panel.contentView = NSHostingView(rootView: FloatingPanelContent(
            model: model,
            pauseControl: runtime.pauseControl,
            settings: settings,
            onOpenDetail: { [weak self] tab in self?.handleRowTap(tab) },
            onSettingsChanged: { [weak self] in self?.applySettingsToPanel() }))
        applyLockState()
    }

    /// 呈现面板并登记悬浮窗可见档（调度取悬浮档位；不重建采集器）。
    /// UI-21：确保面板显示在当前活动显示器（与详情窗同一选屏口径
    /// activeDisplayScreen）：面板框架不在活动屏可见区域内时（如记录屏幕为副屏、
    /// 或屏幕拔除）先按 panelRestorePlan 移回可见区域（必要时缩小、两轴约束）再
    /// 呈现；面板内容与布局零改动。
    public func show() {
        ensurePanelOnActiveScreen()
        panel.orderFrontRegardless()
        Task { @MainActor in await runtime.setFloatingVisible(true) }
    }

    /// UI-21：面板移回活动显示器可见区域（选屏／前置必要逻辑；复用
    /// panelRestorePlan 纯函数与「先恢复位置」语义；不触碰面板内容与布局；位置
    /// 记录语义仍由 windowWillClose／handleScreenParametersChanged 等既有路径
    /// 承载，本方法不写 UserDefaults）。
    private func ensurePanelOnActiveScreen() {
        guard let active = activeDisplayScreen() else { return }
        let visible = active.visibleFrame
        guard !visible.contains(panel.frame) else { return }
        if let plan = panelRestorePlan(frame: panel.frame, visible: visible,
                                       isLocked: settings.isLocked) {
            panel.setFrame(plan.targetFrame, display: true, animate: false)
        }
    }

    /// 隐藏面板并取消绘图档（SwiftUI 屏外窗口停止渲染；仅保留菜单栏低频档）。
    public func hide() {
        panel.orderOut(nil)
        Task { @MainActor in await runtime.setFloatingVisible(false) }
    }

    /// 显示／隐藏切换（菜单栏「显示或隐藏悬浮窗」）。
    public func toggle() {
        if panel.isVisible { hide() } else { show() }
    }

    /// 屏幕参数变化（外接屏拔除等）：先移回可见区域（必要时先缩小窗口），
    /// 再恢复锁定（审查重点 5）。记录屏幕与相对位置（UserDefaults）。
    public func handleScreenParametersChanged() {
        let (screen, visible) = FloatingPanelController.targetScreenAndVisibleFrame(defaults: defaults)
        guard let plan = panelRestorePlan(frame: panel.frame, visible: visible,
                                          isLocked: settings.isLocked) else {
            persistFrame(screenName: screen.localizedName)
            return
        }
        // 先恢复位置：按方案设置框架（已缩小并两轴约束）。
        panel.setFrame(plan.targetFrame, display: true, animate: false)
        // 再锁定：锁定窗口在位置恢复后重新施加锁定约束。
        if plan.reLockAfterRestore {
            applyLockState()
        }
        persistFrame(screenName: screen.localizedName)
    }

    // MARK: NSWindowDelegate

    public func windowWillClose(_ notification: Notification) {
        // 面板关闭：取消悬浮窗可见档并保存位置（下次启动恢复）。
        persistFrame(screenName: (panel.screen ?? NSScreen.main)?.localizedName)
        Task { @MainActor in await runtime.setFloatingVisible(false) }
    }

    // MARK: 内部

    private func handleRowTap(_ tab: Int?) {
        // 点击资源行定位详情：目标标签页交装配层（打开详情并切换页签）。
        actions.onOpenDetail(tab)
    }

    /// 设置应用到面板：透明度（alphaValue）、置顶（level）、锁定（拖动）。
    private func applySettingsToPanel() {
        panel.alphaValue = CGFloat(min(max(settings.opacity, 0.3), 1.0))
        panel.level = settings.alwaysOnTop ? .floating : .normal
        applyLockState()
    }

    /// 锁定状态：锁定时禁用背景拖动（「锁定」语义）；解锁恢复可拖动。
    private func applyLockState() {
        panel.isMovableByWindowBackground = !settings.isLocked
    }

    /// 目标屏幕与可见区域：优先记录屏幕（同名存在时），否则主屏。
    private static func targetScreenAndVisibleFrame(defaults: UserDefaults) -> (NSScreen, CGRect) {
        let screenName = defaults.string(forKey: Self.screenKey)
        if let screenName,
           let screen = NSScreen.screens.first(where: { $0.localizedName == screenName }) {
            return (screen, screen.visibleFrame)
        }
        let main = NSScreen.main ?? NSScreen.screens.first
        if let main { return (main, main.visibleFrame) }
        return (NSScreen.screens[0], NSScreen.screens[0].visibleFrame)
    }

    /// 恢复位置：读取记录；越界或无记录时按可见区域约束／默认位置。
    private static func restoredFrame(defaults: UserDefaults) -> CGRect {
        let (_, visible) = targetScreenAndVisibleFrame(defaults: defaults)
        if let string = defaults.string(forKey: Self.frameKey),
           let frame = FloatingPanelController.parseFrame(string) {
            if let plan = panelRestorePlan(frame: frame, visible: visible, isLocked: false) {
                return plan.targetFrame
            }
            return frame
        }
        return defaultFrame(on: visible)
    }

    private static func defaultFrame(on visible: CGRect) -> CGRect {
        // 默认位置：可见区域右下（贴近常见桌面面板习惯），尺寸约 300×180。
        let size = FloatingPanelController.defaultSize
        return CGRect(x: visible.maxX - size.width - 20,
                      y: visible.minY + 20,
                      width: size.width, height: size.height)
    }

    private func persistFrame(screenName: String?) {
        if let screenName { defaults.set(screenName, forKey: Self.screenKey) }
        defaults.set(FloatingPanelController.formatFrame(panel.frame), forKey: Self.frameKey)
    }

    private static func formatFrame(_ frame: CGRect) -> String {
        String(format: "%.1f,%.1f,%.1f,%.1f",
               frame.origin.x, frame.origin.y, frame.size.width, frame.size.height)
    }

    private static func parseFrame(_ string: String) -> CGRect? {
        let parts = string.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 4 else { return nil }
        return CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
    }
}

// MARK: - 面板内容（SwiftUI）

/// 悬浮窗内容：紧凑模式看当前值，详细模式加最近 60 秒走势；暂停时显示暂停
/// 时间与冻结状态（状态文字，不把旧值当实时值）；点击资源行定位详情。
/// UI-06（设计 D8）：同步 D2 主次字重、等宽数字与 D3 材质，不添加第二套导航；
/// 最小 280×150 下优先保留读数和操作，压缩装饰间距并允许垂直滚动。
struct FloatingPanelContent: View {
    @ObservedObject var model: MonitorModel
    @ObservedObject var pauseControl: PauseController
    @ObservedObject var settings: FloatingPanelSettings
    var onOpenDetail: (Int?) -> Void
    var onSettingsChanged: () -> Void

    var body: some View {
        // UI-06（D8）：压缩装饰间距（基线 6→4）；状态行（header）与操作行
        // （controlRow）固定可见，读数以垂直滚动承载——最小 280×150 下优先
        // 保留读数和操作，不只放大字号后裁掉内容。
        VStack(alignment: .leading, spacing: 4) {
            header
            Divider()
            // D8：空间不足时允许垂直滚动（详细模式走势与更多读数行在滚动区内）。
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 2) {
                    rows
                    if settings.mode == .detailed {
                        Divider()
                        trendSection
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            controlRow
        }
        .padding(8)
        .frame(minWidth: 280, minHeight: 150)
        // D3：窗口材质只在根容器铺设一层（复用 UI-01 MonitorWindowMaterial：
        // 正常为窗口后混合菜单材质；降低透明度时自动改不透明窗口背景）。
        // 内容级背景，不改 FloatingPanelController 的窗口级设置。
        .monitorWindowMaterial()
    }

    private var header: some View {
        HStack {
            // 暂停状态文字（设计 §2.1：明确显示暂停时间，不只靠颜色）。
            if pauseControl.isPaused {
                Text("已暂停 \(pauseControl.pausedElapsedText)")
                    // D2：状态 12 pt 中等；D3：警告/状态色橙色且配文字（保留原语义）。
                    .font(MonitorStyle.statusFont)
                    .foregroundStyle(.orange)
            } else {
                Text(model.snapshot?.thermalState ?? "热状态 —")
                    .font(MonitorStyle.statusFont)
                    .foregroundStyle(MonitorStyle.textSecondary)
            }
            Spacer()
            Text("悬浮窗")
                // D2：辅助信息 11 pt 常规、次要文字色。
                .font(MonitorStyle.auxiliaryFont)
                .foregroundStyle(MonitorStyle.textSecondary)
        }
    }

    private var rows: some View {
        // D8：压缩装饰间距（基线 4→2），配合垂直滚动保证最小尺寸可读。
        VStack(alignment: .leading, spacing: 2) {
            resourceRow(label: "CPU", metricID: MetricID(rawValue: "cpu.total"),
                        unitFormat: "%.0f%%", tab: 0)
            resourceRow(label: "GPU", metricID: MetricID(rawValue: "gpu.utilization"),
                        unitFormat: "%.0f%%", tab: 0)
            memoryRow
            Divider().opacity(0.5)
            thermalRow
            fanRow
        }
    }

    private func resourceRow(label: String, metricID: MetricID,
                             unitFormat: String, tab: Int) -> some View {
        let metric = model.snapshot?[metricID]
        let text: String = {
            guard let metric, metric.state == .valid, let value = metric.value else { return "—" }
            return String(format: unitFormat, value)
        }()
        return Button {
            onOpenDetail(tab)  // 点击资源行定位详情（系统页）。
        } label: {
            HStack {
                // D2：名称 13 pt 常规；读数 13 pt 粗体＋等宽数字（UI-06 复用）。
                Text(label).font(MonitorStyle.nameFont)
                Spacer()
                Text(frozenText(text)).font(MonitorStyle.valueFont)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var memoryRow: some View {
        let used = model.snapshot?[MetricID(rawValue: "memory.usedBytes")]
        let total = model.snapshot?[MetricID(rawValue: "memory.totalBytes")]
        let usedText: String = {
            guard let used, used.state == .valid, let value = used.value else { return "—" }
            return String(format: "%.1f GiB", value / 1_073_741_824)
        }()
        let totalText: String = {
            guard let total, total.state == .valid, let value = total.value else { return "—" }
            return String(format: "%.0f GiB", value / 1_073_741_824)
        }()
        return Button {
            onOpenDetail(0)
        } label: {
            HStack {
                Text("内存").font(MonitorStyle.nameFont)
                Spacer()
                Text(frozenText("\(usedText) / \(totalText)")).font(MonitorStyle.valueFont)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var thermalRow: some View {
        let peak = model.snapshot?[.thermalPeak]
        let text: String = {
            guard let peak, peak.state == .valid, let value = peak.value else { return "—" }
            return String(format: "%.0f°C", value)
        }()
        return Button {
            onOpenDetail(1)  // 温度行定位硬件页。
        } label: {
            HStack {
                Text("最高温").font(MonitorStyle.nameFont)
                Spacer()
                Text(frozenText(text)).font(MonitorStyle.valueFont)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var fanRow: some View {
        let fans = (model.snapshot?.metrics ?? []).filter {
            $0.id.rawValue.hasPrefix("smc.") && $0.unit == "RPM"
                && $0.state == .valid && ($0.value ?? -.infinity).isFinite
        }
        let fastest = fans.map { $0.value ?? 0 }.max()
        return Button {
            onOpenDetail(1)  // 风扇行定位硬件页。
        } label: {
            HStack {
                Text("风扇").font(MonitorStyle.nameFont)
                Spacer()
                Text(frozenText(fastest.map { String(format: "%.0f RPM", $0) } ?? "—"))
                    .font(MonitorStyle.valueFont)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 详细模式：最近 60 秒走势（CPU 总使用率；定长历史一秒桶，真实时间坐标，
    /// 断档不连线；不按点数冒充秒数——设计 §3.1）。
    private var trendSection: some View {
        let history = model.historyManager.history(for: MetricID(rawValue: "cpu.total"))
        let points = history?.points(at: model.trendNow ?? 0) ?? []
        return VStack(alignment: .leading, spacing: 2) {
            // D2：历史/时间类辅助信息 11 pt 常规、次要文字色。
            Text("最近 60 秒（CPU）").font(MonitorStyle.auxiliaryFont)
                .foregroundStyle(MonitorStyle.textSecondary)
            Sparkline(points: points, now: model.trendNow ?? 0, windowSeconds: 60)
                .frame(height: 32)
        }
    }

    private var controlRow: some View {
        HStack(spacing: 8) {
            Button(settings.mode == .compact ? "详细" : "紧凑") {
                settings.mode = settings.mode == .compact ? .detailed : .compact
                settings.persistMode()
                onSettingsChanged()
            }
            .font(MonitorStyle.auxiliaryFont)
            Button(settings.isLocked ? "解锁" : "锁定") {
                settings.isLocked.toggle()
                settings.persistLocked()
                onSettingsChanged()
            }
            .font(MonitorStyle.auxiliaryFont)
            Button(settings.alwaysOnTop ? "取消置顶" : "置顶") {
                settings.alwaysOnTop.toggle()
                settings.persistAlwaysOnTop()
                onSettingsChanged()
            }
            .font(MonitorStyle.auxiliaryFont)
            Slider(value: Binding(
                get: { settings.opacity },
                set: {
                    settings.opacity = $0
                    settings.persistOpacity()
                    onSettingsChanged()
                }), in: 0.3...1.0)
                .controlSize(.mini)
                .frame(width: 60)
        }
    }

    /// 暂停时标注冻结（不把旧值当实时值；状态文字，设计 §2.1）。
    private func frozenText(_ text: String) -> String {
        pauseControl.isPaused ? "\(text)（冻结）" : text
    }
}

/// 极简走势线：真实时间坐标（x 按单调秒映射到窗口），断档不连线，无数据不画线。
struct Sparkline: View {
    let points: [(second: Int, value: Double)]
    let now: Int
    let windowSeconds: Int

    var body: some View {
        Canvas { context, size in
            let windowStart = now - windowSeconds
            let visiblePoints = points.filter { $0.second > windowStart && $0.second <= now }
            guard visiblePoints.count > 1 else { return }  // 无数据不画线。
            let minValue = visiblePoints.map { $0.value }.min() ?? 0
            let maxValue = visiblePoints.map { $0.value }.max() ?? 1
            let span = max(maxValue - minValue, 0.0001)
            var path = Path()
            var previousSecond: Int?
            for (index, point) in visiblePoints.enumerated() {
                let x = size.width * CGFloat(point.second - windowStart) / CGFloat(windowSeconds)
                let y = size.height * (1 - CGFloat((point.value - minValue) / span))
                if let previous = previousSecond, point.second - previous > 1 {
                    // 断档不连线（设计 §3「无数据的趋势断线」）：分段起点。
                    path.move(to: CGPoint(x: x, y: y))
                } else if index == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                }
                previousSecond = point.second
            }
            context.stroke(path, with: .color(.accentColor), lineWidth: 1)
        }
    }
}
