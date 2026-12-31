import SwiftUI
import AppKit
import MonitorKit

// 应用入口（任务 mac-health-2C，计划 2C 节；4A 扩展为常驻入口与完整生命周期）。
// 3B（计划 3B 节）：详情入口接入硬件页——TabView 两页：系统状态（SystemView）
// 与温度与风扇（HardwareView＝ThermalView H1＋FanView H2）。
// 4A（计划 4A 节；主控裁定子目标②③④⑤⑥）：
// - 常驻入口：菜单栏（MenuBar.swift NSStatusItem）与悬浮窗（FloatingPanel.swift
//   NSPanel）与详情窗口共享同一协调器与视图模型；
// - 单一协调器保障：AppHolder 装配守卫保持（只装配一次），MonitorRuntime 统一管理
//   入口可见档与暂停（三入口共存调度数仍为 1；暂停期间唤醒仍暂停）；
// - 生命周期：LifecycleCoordinator 统一登记睡眠唤醒、屏幕变化通知；退出先停止
//   生产（协调器 shutdown 关闭连接），再注销观察（设计 §3.1）；
// - 关闭详情不退出应用（applicationShouldTerminateAfterLastWindowClosed 返回 false）；
// - 详情窗口：暂停横幅（明确显示暂停时间、冻结趋势、不把旧值当实时值）＋
//   「定位详情」标签页切换（悬浮窗点击资源／温度／风扇行）。
// UI-18（V18 详情单页改版，人工已确认设计）：
// - 详情窗口改单页：移除「系统状态／温度与风扇」分段控件（MonitorSegmentedTab
//   不再装配）与常驻页面容器；「温度与风扇」页内容整体由 SystemView 移入下方
//   （展示内容与样式和现温度页一致）；
// - 「定位详情」请求（pendingDetailTab 0 系统／1 温度）改滚动定位到对应区域
//   （消费点移至 SystemView：resolveDetailScrollAnchor＋ScrollViewReader）；
//   悬浮窗本身零改动；
// - 详情窗最小宽度放宽（720→560）：宽度不足时双栏右列下折（不横向滚动），
//   最小尺寸放宽适配。
// 装配见 MonitorModel.swift 的 makeMonitorCoordinatorWithSensorRegistry（0A 能力
// 清单接线＋4A 收藏闭环；停用字段与「映射未验证」分组由采集器指标状态承载）。
// 限制（如实记录）：NSStatusItem／NSPanel／设置窗口的实际渲染与通知行为未经
// xcodebuild 或运行验证（本机 CLT 无 Xcode）；新增文件未登记进
// MacHealthMonitor.xcodeproj（pbxproj 不在本任务白名单，与 3B 先例一致）。
// UI-21（V21 运行态 bug 修复，人工已确认设计 2026-12-30）：
// - 根因①循环依赖：AppDelegate.openDetail() 依赖 DetailOpenActionBox.isRegistered，
//   而该动作只在详情窗内容出现（DetailRootView.onAppear）才登记——详情窗不正常
//   打开则按钮永远空转；
// - 根因②引导依赖窗口：AppHolder.assemble()（菜单栏／悬浮窗／运行时／悬浮窗动作）
//   唯一调用点是 DetailRootView 的 .task——详情窗不正常则整个应用引导不跑；
// - 根因③SwiftUI WindowGroup(id:"detail") 在「强杀重启＋多显示器」下不可靠：启动
//   日志「No windows open yet」＋状态恢复 hasPersistentStateToRestore=0；窗口创建
//   后 isOnScreen=false（存在但不可见）；程序化 reopen 报「未观察到可见窗口」；
//   窗口闪现后消失。
// 修复（V21 设计，用户已确认）：
// 1. 引导解耦：assemble() 移至 AppDelegate.applicationDidFinishLaunching（不再依赖
//    详情窗是否打开；菜单栏图标与悬浮窗随时可用）；AppHolder 改由 AppDelegate
//    创建持有（避免 @StateObject 与 AppKit 窗口管理的循环依赖）；
// 2. 详情窗改 AppKit 管理（仿 openSettings 的 NSWindow＋NSHostingView 模式）：
//    openDetail() 按需建窗（详情内容＝PauseStatusBanner＋SystemView，即原
//    DetailRuntimeView 内容），定位当前活动显示器（activeDisplayScreen：优先有
//    焦点／菜单栏的屏，多显示器不得默认丢到副屏），isRestorable=false（避开状态
//    恢复丢失），重复调用前置已有窗口；Dock 点击经 applicationShouldHandleReopen
//    显示详情窗；窗口关闭识别改窗口 identifier（基线按 title=="MacHealthMonitor"
//    匹配，而详情窗 navigationTitle 是「系统状态」，匹配本就不中——一并修复该
//    既有潜在缺陷）；
// 3. 悬浮窗：FloatingPanelController.show() 确保面板显示在当前活动显示器（与详情
//    窗同一选屏口径；复用 panelRestorePlan 纯函数；面板内容与布局零改动）；
// 4. SwiftUI App body 不再用 WindowGroup（改 Settings 占位场景，启动不自动开窗：
//    菜单栏应用惯例——启动只驻菜单栏，详情窗按需打开）；「定位详情」
//    （pendingDetailTab）消费逻辑零改动（SystemView 内；NSHostingView 内 SwiftUI
//    正常）。
// UI-22（V22 运行态 bug 修复，人工已确认设计 2026-12-30；任务 ui22）：
// - 修复 2：隐藏 SwiftUI Settings 场景占位窗——运行态启动时弹出标题
//   「MacHealthMonitor设置」的黑色空窗（900×450；触发源与用户启动方式相关，
//   主代理后台 open／激活下未复现，用户截图确认其启动时出现）。触发源未完全
//   确诊，方案触发源无关：观察窗口出现信号（didBecomeKey／didBecomeMain——
//   设计稿示例 didBecomeVisibleNotification 经核对 SDK 不存在），出现即
//   orderOut 隐藏＋isRestorable=false（防状态恢复重显）；注册时另对既有窗口
//   一次性清扫（防极早触发源漏网）；
// - 识别双条件（硬要求：绝不误隐藏本应用自有窗口）：①非应用自有管理窗
//   （详情窗／设置窗，引用与 identifier 比较）；②标题精确命中 Settings 场景
//   标题特征（「<CFBundleName>设置」／「<CFBundleName> Settings」，Bundle.main
//   拼装）。悬浮窗（标题「MacHealthMonitor 悬浮窗」）与弹窗内容窗（无标题）
//   在各自控制器内私有、本代理不可达，但其标题不可能精确命中特征，条件②兜底
//   （记录在报告）；
// - 观察者防泄漏：applicationDidFinishLaunching 唯一注册、applicationShouldTerminate
//   成对移除（仿 MenuBarPopover.swift resignObserver 模式），块仅捕获 [weak self]；
// - 副作用（可接受取舍）：隐藏后系统菜单「设置…」（Cmd+,）打开占位窗将无效——
//   应用真实设置入口是菜单栏「设置…」→openSettings（body 设计注释已说明占位
//   场景非有意使用）；
// - 修复 1（弹窗四按钮无效，NSPopover .transient→.applicationDefined）见
//   App/MenuBarPopover.swift 文件头 UI-22；本文件对其零改动。
@main
struct MacHealthMonitorApp: App {
    /// 应用壳代理：UI-21——引导（assemble）移至 applicationDidFinishLaunching，
    /// 不再依赖详情窗；详情窗由 AppKit 按需创建（openDetail）。
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // UI-21：不再用 WindowGroup（「强杀重启＋多显示器」下不可靠：启动「No
        // windows open yet」、窗口创建后 isOnScreen=false、reopen 报「未观察到可见
        // 窗口」；且启动自动开详情窗——菜单栏应用惯例为启动只驻菜单栏，详情窗
        // 按需打开，AppKit 管理见 AppDelegate.openDetail）。Settings 场景不自动开
        // 窗口，仅作系统菜单「设置…」入口占位（应用设置入口实际走菜单栏「设置…」
        // →AppDelegate.openSettings）。
        Settings { EmptyView() }
    }
}

/// 详情窗口标识（UI-21）：AppKit 详情窗口携带该标识；observeDetailWindows 按
/// 标识识别详情窗关闭（取消详情档）。基线按标题「MacHealthMonitor」匹配，而详情
/// 窗 navigationTitle 是「系统状态」，匹配本就不中（既有潜在缺陷，一并修复）。
let detailWindowIdentifier = "MacHealthMonitor.detailWindow"

// MARK: - 详情窗口根视图

/// 详情窗口根视图（UI-21：由 AppKit NSWindow 承载，取代基线 WindowGroup 的
/// DetailRootView——装配与窗口登记不再发生在视图内）：观察装配持有者——装配完成
/// 前显示「正在装配…」，完成后切换详情内容（PauseStatusBanner＋SystemView，即
/// 基线 DetailRuntimeView 内容）。「定位详情」请求（pendingDetailTab）仍由
/// SystemView 消费为滚动定位（机制零改动；NSHostingView 内 SwiftUI 正常）。
struct DetailWindowRootView: View {
    @ObservedObject var holder: AppHolder

    var body: some View {
        Group {
            if let runtime = holder.runtime {
                // 私有装配视图：直接观察 MonitorRuntime（计划 UI-02：仅观察
                // 持有者不保证收到嵌套对象的发布）。
                DetailRuntimeView(runtime: runtime)
            } else {
                ProgressView("正在装配…")
            }
        }
        // UI-18：最小宽度放宽（720→560）——宽度不足时双栏右列下折（不横向滚动）；
        // 与窗口 contentMinSize（560×560）对齐。
        .frame(minWidth: 560, minHeight: 560)
    }
}

/// 详情私有装配视图（UI-18 V18 单页改版）：暂停横幅＋单页 SystemView。
/// - UI-18 移除 UI-02 的分段导航（MonitorSegmentedTab）与常驻页面容器：
///   只留一页，「温度与风扇」内容整体由 SystemView 移入下方（展示内容与
///   样式和现温度页一致）；
/// - 「定位详情」请求（pendingDetailTab 0 系统／1 温度）的消费移至 SystemView
///   （滚动定位到对应区域；悬浮窗本身零改动）；本视图不再持有 selectedTab
///   与焦点收敛逻辑；
/// - 暂停横幅仍在最上方（A3：不随内容滚动消失）。
private struct DetailRuntimeView: View {
    /// 直接观察运行时：pendingDetailTab 的发布触发 onChange 消费（计划
    /// UI-02：仅观察持有者不保证收到嵌套对象的发布）。
    @ObservedObject var runtime: MonitorRuntime

    var body: some View {
        VStack(spacing: 0) {
            // 暂停状态横幅（颜色之外提供状态文字；支持浅色和深色）；
            // 置于页面内容之外，不随内容滚动消失（A3）。
            PauseStatusBanner(pauseControl: runtime.pauseControl)
            // UI-18 单页：系统状态内容＋温度与风扇内容（SystemView 内整体
            // 堆叠）；「定位详情」请求由 SystemView 消费为滚动定位。
            SystemView(model: runtime.model, runtime: runtime)
        }
    }
}

// MARK: - 悬浮窗打开动作登记（AppKit 侧菜单动作复用）

// UI-21 注：基线的详情窗打开动作登记（DetailOpenActionBox，窗口内容出现时登记
// openWindow 闭包）随 AppKit 窗口管理移除——详情窗由 AppDelegate.openDetail 直接
// 创建／前置，不再存在「按钮动作依赖窗口内容出现」的循环依赖。

/// 悬浮窗打开动作登记（AppHolder 创建面板后由装配层登记；菜单栏动作复用）。
@MainActor
enum FloatingOpenActionBox {
    private static var action: (() -> Void)?
    static func register(_ closure: @escaping () -> Void) { action = closure }
    static func open() { action?() }
    static var isRegistered: Bool { action != nil }
}

// MARK: - 应用壳代理（4A）

/// 应用壳代理：
/// - 关闭详情不退出应用（applicationShouldTerminateAfterLastWindowClosed false）；
/// - 退出：先停止生产（协调器 shutdown 关闭连接、停消费），再注销观察
///   （「退出等协调器关闭后注销观察」，设计 §3.1），最后放行终止；
/// - 菜单栏动作接线：打开详情（定位详情标签页）、显示／隐藏悬浮窗、设置、退出；
/// - 屏幕参数变化→悬浮窗移回可见区域（先恢复位置再锁定）＋设备变化重扫。
/// UI-21 扩展：
/// - 引导解耦：applicationDidFinishLaunching 触发 assemble（不再依赖详情窗）；
/// - 详情窗 AppKit 管理：openDetail 按需建窗＋活动显示器定位＋前置；
/// - Dock 点击：applicationShouldHandleReopen 无可见窗口时显示详情窗。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 装配持有者（UI-21：由 AppDelegate 创建持有——基线 @StateObject 由 App 结构
    /// 持有，assemble 只能由详情窗内容 .task 触发，形成「引导依赖窗口、窗口动作
    /// 依赖引导」的循环依赖；AppHolder 侧弱引用本代理避免强引用环）。
    let holder = AppHolder()
    private var settingsWindow: NSWindow?
    /// 详情窗口（UI-21：AppKit 管理，按需创建；重复调用前置已有窗口，不重复建窗；
    /// isReleasedWhenClosed=false，关闭钮关闭后仍可再前置）。
    private var detailWindow: NSWindow?

    /// UI-22（修复 2）：Settings 场景占位窗隐藏观察者令牌——窗口出现信号
    /// （NSWindow.didBecomeKeyNotification／didBecomeMainNotification：任何路径
    /// 显示窗口都会使其 key／main，出现即隐藏，触发源无关）。设计稿示例
    /// NSWindow.didBecomeVisibleNotification 经核对 SDK AppKit 头文件不存在，
    /// key／main 为窗口显示的确定性 AppKit 信号；注册时对既有窗口一次性清扫
    /// 防极早触发源漏网。唯一注册点 applicationDidFinishLaunching，
    /// applicationShouldTerminate 成对移除（仿 MenuBarPopover.swift resignObserver
    /// 防泄漏模式：唯一注册、成对移除、块仅捕获 [weak self]）。
    private var settingsPlaceholderKeyObserver: NSObjectProtocol?
    private var settingsPlaceholderMainObserver: NSObjectProtocol?

    /// 应用启动（UI-21 引导解耦）：登记代理引用后装配（菜单栏／悬浮窗／运行时／
    /// 生命周期）——不再依赖详情窗是否打开；菜单栏图标与悬浮窗随时可用。
    func applicationDidFinishLaunching(_ notification: Notification) {
        holder.attach(appDelegate: self)
        // UI-22（修复 2）：注册 Settings 场景占位窗隐藏观察者（出现即隐藏；
        // 含既有窗口一次性清扫，防极早触发源漏网；见方法注释）。
        registerSettingsPlaceholderHiding()
        Task { @MainActor in
            await holder.assemble()
        }
    }

    /// Dock 图标点击（UI-21）：无可见窗口时显示详情窗（修复「Dock 点击打不开主
    /// 界面」）；有可见窗口时仅前置应用。返回 true 表示事件已处理。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if flag {
            NSApp.activate(ignoringOtherApps: true)
        } else {
            openDetail()
        }
        return true
    }

    /// 关闭详情窗口不退出应用（设计 §2.1「关闭详情不退出应用」）。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    /// 退出路径：先停止生产（协调器关闭连接），再注销观察，最后放行终止。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // UI-22 防泄漏：成对移除 applicationDidFinishLaunching 注册的占位窗隐藏
        // 观察者（唯一注册点，成对移除；显式命名避免 if-let 影子遮蔽属性）。
        if let observer = settingsPlaceholderKeyObserver {
            NotificationCenter.default.removeObserver(observer)
            settingsPlaceholderKeyObserver = nil
        }
        if let observer = settingsPlaceholderMainObserver {
            NotificationCenter.default.removeObserver(observer)
            settingsPlaceholderMainObserver = nil
        }
        Task { @MainActor in
            await holder.shutdownAndTerminate()
        }
        return .terminateLater
    }

    /// 打开详情（菜单栏／弹窗「打开详情」「主界面」、悬浮窗行点击、Dock 点击）：
    /// UI-21 AppKit 管理（仿 openSettings 的 NSWindow＋NSHostingView 模式）——基线
    /// 依赖 DetailOpenActionBox（详情窗内容出现才登记）与 SwiftUI openWindow，形成
    /// 「详情窗不正常打开则按钮空转」的循环依赖。现在：按需创建 NSWindow（详情
    /// 内容＝PauseStatusBanner＋SystemView），定位当前活动显示器（多显示器不默认
    /// 丢到副屏），isRestorable=false（避开状态恢复丢失），重复调用前置已有窗口。
    func openDetail(tab: Int? = nil) {
        // 「定位详情」请求：目标标签页（0 系统／1 温度）；SystemView 消费为滚动
        // 定位（机制零改动）。
        holder.runtime?.requestDetailTab(tab)
        let window = detailWindow ?? makeDetailWindow()
        detailWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // 详情可见档登记（调度取详情档；不重建采集器；幂等——重复调用不重复登记）。
        Task { @MainActor in
            await holder.runtime?.setDetailVisible(true)
        }
    }

    /// 创建详情窗口（UI-21）：标题维持「MacHealthMonitor」语义；identifier 供
    /// observeDetailWindows 识别详情窗关闭（取消详情档）；isRestorable=false 避开
    /// 状态恢复丢失；contentView＝NSHostingView 承载详情内容；定位当前活动显示器
    /// （多显示器优先有焦点／菜单栏的屏，可见区域居中）。
    private func makeDetailWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "MacHealthMonitor"
        window.identifier = NSUserInterfaceItemIdentifier(detailWindowIdentifier)
        // NSWindow 默认关闭即释放；本窗口带关闭钮且以 detailWindow 持引用，若不关闭
        // 该项，用户经关闭钮关闭后再 openDetail 会访问已释放窗口（与设置窗口、悬浮
        // 面板同口径）。
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentMinSize = NSSize(width: 560, height: 560)
        window.contentView = NSHostingView(rootView: DetailWindowRootView(holder: holder))
        // 定位当前活动显示器（可见区域水平垂直居中；多显示器不默认丢到副屏——
        // activeDisplayScreen 优先有焦点／菜单栏的屏）。
        if let screen = activeDisplayScreen() {
            let visible = screen.visibleFrame
            let size = window.frame.size
            window.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2,
                                          y: visible.midY - size.height / 2))
        } else {
            window.center()
        }
        return window
    }

    /// 详情窗口当前是否可见（UI-21 防御兜底：openDetail 可能在装配完成前被调用
    /// ——窗口已可见但 runtime 未就绪；装配完成后 AppHolder.assemble 经本属性补
    /// 登记详情可见档）。
    var isDetailWindowVisible: Bool { detailWindow?.isVisible ?? false }

    /// 显示／隐藏悬浮窗（菜单栏动作）。
    func toggleFloating() {
        FloatingOpenActionBox.open()
    }

    /// 打开设置窗口（菜单栏「设置…」）。
    func openSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 240),
                                  styleMask: [.titled, .closable],
                                  backing: .buffered, defer: false)
            window.title = "设置"
            window.contentView = NSHostingView(rootView: SettingsView())
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 退出（菜单栏「退出 MacHealthMonitor」）：走与系统终止相同的路径。
    func quit() {
        NSApp.terminate(nil)
    }

    /// UI-22（修复 2）：注册 Settings 场景占位窗隐藏观察者——触发源无关：无论
    /// 何种路径（SwiftUI 场景初始化／状态恢复等，触发源未完全确诊）使占位窗
    /// 出现，窗口显示即触发 didBecomeKey／didBecomeMain 通知（任何路径显示窗口
    /// 都会使其 key／main），出现即隐藏。设计稿示例 NSWindow.didBecomeVisible-
    /// Notification 经核对 SDK AppKit 头文件不存在（NSWindow 公开通知仅 key／
    /// main／expose／move／resize／update／close 等），故取 key／main 两个确定性
    /// 信号；expose 依赖窗口服务器曝光时序、未采用。防泄漏：唯一注册点（本
    /// 方法，applicationDidFinishLaunching 调用一次），applicationShouldTerminate
    /// 成对移除；块仅捕获 [weak self]（无强引用环）。副作用（可接受取舍）：
    /// 隐藏后系统菜单「设置…」（Cmd+,）打开占位窗将无效——应用真实设置入口是
    /// 菜单栏「设置…」→openSettings。
    private func registerSettingsPlaceholderHiding() {
        let center = NotificationCenter.default
        settingsPlaceholderKeyObserver = center.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let window = notification.object as? NSWindow else { return }
            Task { @MainActor in
                self?.hideSettingsPlaceholderWindowIfNeeded(window)
            }
        }
        settingsPlaceholderMainObserver = center.addObserver(
            forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let window = notification.object as? NSWindow else { return }
            Task { @MainActor in
                self?.hideSettingsPlaceholderWindowIfNeeded(window)
            }
        }
        // 防御清扫：观察者注册前占位窗已可见（极早触发源）时通知已发出、收不
        // 到——注册时对既有窗口一次性检查。
        for window in NSApp.windows {
            hideSettingsPlaceholderWindowIfNeeded(window)
        }
    }

    /// UI-22（修复 2）：窗口命中 Settings 场景占位窗特征时隐藏（orderOut＋
    /// isRestorable=false 防状态恢复重显）；不命中不动作。决策为纯函数
    /// （settingsPlaceholderWindowHideDecision，双条件：非应用自有窗＋标题精确
    /// 命中；见函数注释）。
    private func hideSettingsPlaceholderWindowIfNeeded(_ window: NSWindow) {
        let hide = settingsPlaceholderWindowHideDecision(
            windowTitle: window.title,
            settingsSceneTitles: settingsSceneTitleCandidates,
            isAppManagedWindow: isAppManagedWindow(window))
        guard hide else { return }
        window.isRestorable = false  // 防状态恢复重显
        window.orderOut(nil)
    }

    /// Settings 场景占位窗标题候选（UI-22）：SwiftUI Settings 场景窗标题随系统
    /// 语言本地化（「<CFBundleName>设置」／「<CFBundleName> Settings」）。应用名
    /// 取 Bundle.main（CFBundleDisplayName→CFBundleName→进程名兜底；本项目
    /// Info.plist 的 CFBundleName=MacHealthMonitor，与用户截图「MacHealthMonitor
    /// 设置」标题一致）。
    private var settingsSceneTitleCandidates: [String] {
        let name = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? ProcessInfo.processInfo.processName
        return settingsScenePlaceholderTitleCandidates(bundleName: name)
    }

    /// UI-22：窗口是否应用自有管理窗（占位窗隐藏双条件的第一条件；硬要求：绝不
    /// 误隐藏本应用自有窗口）。引用与 identifier 比较：详情窗（detailWindow
    /// 引用＋identifier）、设置窗（settingsWindow 引用）。悬浮窗（FloatingNSPanel）
    /// 与弹窗内容窗在各自控制器内私有、本代理不可达——但其标题不可能精确命中
    /// Settings 场景标题特征（悬浮窗标题「MacHealthMonitor 悬浮窗」、弹窗内容窗
    /// 无标题），第二条件兜底（记录在报告）。
    private func isAppManagedWindow(_ window: NSWindow) -> Bool {
        if window === detailWindow || window === settingsWindow { return true }
        if window.identifier?.rawValue == detailWindowIdentifier { return true }
        return false
    }

    /// 屏幕参数变化：悬浮窗移回可见区域（先恢复位置再锁定）。
    func screenParametersChanged() {
        holder.floatingPanel?.handleScreenParametersChanged()
    }
}

// MARK: - UI-22 Settings 占位窗隐藏决策（纯函数，可测试）

/// SwiftUI Settings 场景占位窗标题候选（UI-22 修复 2）：系统菜单「设置…」与
/// 占位场景窗标题随系统语言本地化——中文环境「<CFBundleName>设置」、英文环境
/// 「<CFBundleName> Settings」。按传入应用名拼装（调用方经 Bundle.main 取值，
/// 不造数）；nil／空返回空数组（存疑不隐藏——宁可占位窗残留可见，不可误隐藏
/// 应用窗口；PanelTests testSettingsScenePlaceholderTitleCandidates 覆盖）。
func settingsScenePlaceholderTitleCandidates(bundleName: String?) -> [String] {
    guard let bundleName, !bundleName.isEmpty else { return [] }
    return ["\(bundleName)设置", "\(bundleName) Settings"]
}

/// UI-22（修复 2）：出现的窗口是否应作为 Settings 场景占位窗隐藏（纯决策，
/// 可测试）——双条件（硬要求：绝不误隐藏本应用自有窗口）：
/// ① 非应用自有管理窗（isAppManagedWindow=false；调用方按引用与 identifier
///    比较详情窗／设置窗——悬浮窗／弹窗内容窗在各自控制器内私有不可达，但其
///    标题不可能精确命中条件②候选：悬浮窗标题「MacHealthMonitor 悬浮窗」、
///    弹窗内容窗无标题）；
/// ② 标题精确命中 Settings 场景标题候选之一（settingsSceneTitles；精确匹配
///    而非包含，防近似标题误伤）。
/// 任一条件不满足→false（不隐藏；存疑不隐藏）。
func settingsPlaceholderWindowHideDecision(windowTitle: String?,
                                           settingsSceneTitles: [String],
                                           isAppManagedWindow: Bool) -> Bool {
    guard !isAppManagedWindow else { return false }
    guard let windowTitle else { return false }
    return settingsSceneTitles.contains(windowTitle)
}

// MARK: - 装配持有者

/// 装配持有者（主线程）：异步装配协调器与视图模型；守卫保证只装配一次
/// （4A 扩展：运行时、生命周期、菜单栏、悬浮窗与设置窗口同属本持有者，
/// 三入口共存仍只有一份协调器与视图模型）。
@MainActor
final class AppHolder: ObservableObject {
    /// 视图模型（详情窗口显示用）；装配完成前为 nil（界面显示装配中）。
    @Published var model: MonitorModel?
    /// 运行时（4A）：三入口共享的协调器／视图模型／暂停控制；装配完成前为 nil。
    @Published var runtime: MonitorRuntime?
    /// 悬浮窗控制器（4A）；懒创建（首次「显示悬浮窗」时）。
    private(set) var floatingPanel: FloatingPanelController?
    /// 装配守卫：重复调用（窗口重开等）不再装配（2C 保持，4A 扩展装配内容）。
    private var assembled = false
    private var lifecycle: LifecycleCoordinator?
    private var menuBar: MenuBarController?
    private weak var appDelegate: AppDelegate?
    private var windowObserverTokens: [NSObjectProtocol] = []

    /// 应用壳代理引用（AppDelegate 创建持有者后自登记；菜单栏动作与退出路径用）。
    /// UI-21：AppDelegate 直接持有 AppHolder，不再需要 holderRef 反向登记
    /// （消除 App 结构与代理互相强持有）。
    func attach(appDelegate: AppDelegate) {
        guard self.appDelegate == nil else { return }
        self.appDelegate = appDelegate
    }

    /// 装配：登记全部采集源→创建视图模型与运行时→先启动消费（安装订阅）→
    /// 再启动调度→登记生命周期观察与常驻入口（4A）。
    /// 订阅先于调度安装，避免首帧在续体安装前产出而被丢弃。
    func assemble() async {
        guard !assembled else { return }
        assembled = true
        let assembly = await makeMonitorCoordinatorWithSensorRegistry()
        let coordinator = assembly.coordinator
        // 收藏闭环接线（4A 主控裁定子目标①）：注入与 ThermalCollector 共用的
        // 内存注册表（非硬件句柄；视图模型不持有 ThermalCollector／SMCSession）。
        let model = MonitorModel(coordinator: coordinator, sensorRegistry: assembly.sensorRegistry)
        let runtime = MonitorRuntime(coordinator: coordinator, model: model,
                                     onEnvironmentChanged: assembly.onEnvironmentChanged)
        model.start()
        self.model = model
        self.runtime = runtime
        await runtime.start()
        // UI-21：详情窗不再启动自动打开（WindowGroup 移除）：详情可见档由
        // AppDelegate.openDetail（显示时登记）与窗口关闭通知（observeDetailWindows
        // 取消）驱动。防御兜底：装配完成前 openDetail 已被调用（窗口已可见但
        // runtime 未就绪）时在此补登记详情可见档（常规路径菜单栏在装配完成后才
        // 创建，本分支为防御）。
        if appDelegate?.isDetailWindowVisible == true {
            await runtime.setDetailVisible(true)
        }
        // 生命周期：睡眠唤醒、屏幕变化（观察令牌统一注销，设计 §3.1）。
        let lifecycle = LifecycleCoordinator(runtime: runtime)
        lifecycle.onScreenChange = { [weak self] in self?.appDelegate?.screenParametersChanged() }
        lifecycle.startObserving()
        self.lifecycle = lifecycle
        // 菜单栏常驻入口（4A 子目标②）：摘要、详情、悬浮窗、暂停、设置、退出。
        // 动作闭包弱引用 self（避免「AppHolder→menuBar→闭包→AppHolder」强引用环，
        // 设计 §3.1）；appDelegate 经 attach 到达（onAppear 先于用户交互）。
        let menuBar = MenuBarController(
            model: model, runtime: runtime,
            actions: MenuBarController.Actions(
                onOpenDetail: { [weak self] in self?.appDelegate?.openDetail() },
                onToggleFloating: { [weak self] in self?.appDelegate?.toggleFloating() },
                onOpenSettings: { [weak self] in self?.appDelegate?.openSettings() },
                onQuit: { [weak self] in self?.appDelegate?.quit() }))
        self.menuBar = menuBar
        // 悬浮窗打开动作登记（AppKit 侧复用）。
        FloatingOpenActionBox.register { [weak self] in self?.toggleFloatingPanel() }
        // 详情窗口可见性跟踪：关闭→取消绘图档与详情档（只调整周期档，
        // 不重建采集器，设计 §2.1）。
        observeDetailWindows()
    }

    /// 显示／隐藏悬浮窗（懒创建；4A 子目标③）。
    func toggleFloatingPanel() {
        if floatingPanel == nil {
            guard let runtime, let appDelegate else { return }
            let panel = FloatingPanelController(
                model: runtime.model, runtime: runtime,
                actions: FloatingPanelController.Actions { [weak appDelegate] tab in
                    appDelegate?.openDetail(tab: tab)
                })
            floatingPanel = panel
        }
        floatingPanel?.toggle()
    }

    /// 详情窗口可见性跟踪（尽力而为的 AppKit 通知接线）：
    /// - willClose：详情窗口（按 identifier 识别；UI-21 修复——基线按标题
    ///   「MacHealthMonitor」匹配，而详情窗 navigationTitle 是「系统状态」，匹配
    ///   本就不中，属既有潜在缺陷）→取消详情档与绘图；
    /// - didChangeScreenParameters 之外无其他窗口通知依赖。
    /// 渲染与通知实际行为未经运行验证（本机 CLT 无 Xcode），记录在任务报告。
    private func observeDetailWindows() {
        let center = NotificationCenter.default
        windowObserverTokens.append(center.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let window = notification.object as? NSWindow,
                  window.identifier?.rawValue == detailWindowIdentifier else { return }
            Task { @MainActor in
                await self?.runtime?.setDetailVisible(false)
            }
        })
    }

    /// 退出路径（4A 子目标⑤）：先停止生产（停消费→协调器 shutdown 关闭连接），
    /// 再注销观察（生命周期与窗口通知），最后放行应用终止
    /// （「退出等协调器关闭后注销观察」「退出先停止生产再关闭连接」，设计 §3.1）。
    func shutdownAndTerminate() async {
        if let runtime {
            await runtime.shutdown()
        }
        lifecycle?.removeObservers()
        for token in windowObserverTokens {
            NotificationCenter.default.removeObserver(token)
        }
        windowObserverTokens = []
        menuBar?.destroy()
        NSApp.reply(toApplicationShouldTerminate: true)
    }
}
