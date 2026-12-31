import AppKit
import SwiftUI
import MonitorKit

// 生命周期（任务 mac-health-4A，计划 4A 节；设计 §2.1、§3.1「窗口与通知」行）。
// - 睡眠唤醒、屏幕变化和退出通知由生命周期对象统一登记与注销：观察令牌集中
//   注销、闭包弱引用避免强引用环；退出先停止生产（协调器关闭连接）再注销观察；
// - 暂停语义（设计 §2.1 硬要求）：暂停明确显示暂停时间、冻结趋势、不把旧值当
//   实时值；隐藏后仅保留菜单栏低频更新、不重建采集器；恢复用户暂停优先；
// - 状态文字：颜色之外同时提供状态文字（暂停／恢复／热状态均有文字），使用
//   语义色与系统文本，支持浅色和深色（不单独依赖颜色区分）。

// MARK: - 暂停时间格式化（纯函数）

/// 暂停时长格式化：HH:MM:SS；非正数按 0 处理（不显示负数）。
/// 设计 §2.1「暂停时明确显示暂停时间」的文本口径。
public func formatPauseElapsed(_ seconds: Int) -> String {
    let clamped = max(0, seconds)
    return String(format: "%02d:%02d:%02d",
                  clamped / 3600, (clamped % 3600) / 60, clamped % 60)
}

// MARK: - 暂停控制

/// 暂停控制（主线程）：暂停时间记录与协调器暂停／恢复的联动。
/// - 暂停：记录暂停时刻并启动秒级计时（状态文字「暂停 HH:MM:SS」），协调器
///   停派发并作废代次（旧回调不得更新新快照，设计 §3.1）；
/// - 冻结趋势、不把旧值当实时值：暂停期间协调器不再产出新帧，视图层消费
///   isPaused／pausedElapsedText 显示暂停时间与冻结状态（详情横幅、菜单栏、
///   悬浮窗），不把最后一帧当实时值；
/// - 恢复仅由用户触发：系统唤醒不覆盖用户暂停（设计 §3.1「用户暂停优先于唤醒」）。
@MainActor
public final class PauseController: ObservableObject {
    /// 是否处于用户暂停。
    @Published public private(set) var isPaused = false
    /// 暂停开始墙钟时刻；未暂停为 nil。
    @Published public private(set) var pausedAt: Date?
    /// 暂停时长文字（HH:MM:SS；暂停期间每秒刷新）。
    @Published public private(set) var pausedElapsedText = "00:00:00"

    private let coordinator: Coordinator
    private var timer: Timer?

    public init(coordinator: Coordinator) {
        self.coordinator = coordinator
    }

    /// 用户暂停：先记录暂停时间并启动计时，再停协调器派发（作废代次）。
    public func pause() async {
        guard !isPaused else { return }
        isPaused = true
        pausedAt = Date()
        startTimer()
        await coordinator.pause()
    }

    /// 用户恢复：停计时并恢复派发（仅用户路径；系统唤醒不触发本方法）。
    public func resume() async {
        guard isPaused else { return }
        isPaused = false
        pausedAt = nil
        stopTimer()
        pausedElapsedText = "00:00:00"
        await coordinator.resume()
    }

    /// 刷新暂停时长文字（计时器每秒调用；视图亦可主动调用）。
    public func refreshElapsedText(now: Date = Date()) {
        guard isPaused, let pausedAt else { return }
        pausedElapsedText = formatPauseElapsed(Int(now.timeIntervalSince(pausedAt)))
    }

    /// 注销计时器（停机路径调用；退出后不残留回调，设计 §3.1）。
    public func invalidateTimer() { stopTimer() }

    private func startTimer() {
        stopTimer()
        refreshElapsedText()
        // 计时器在主 runloop 触发；闭包弱引用并 assumeIsolated 回主 actor。
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshElapsedText() }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    deinit {
        timer?.invalidate()
    }
}

// MARK: - 生命周期观察

/// 生命周期观察器（主线程）：统一登记睡眠唤醒、屏幕变化通知；观察令牌由本
/// 对象集中注销（设计 §3.1「观察令牌由生命周期对象统一注销，闭包避免强引用环」）。
/// - 睡眠→协调器记录睡眠并停派发；唤醒→不覆盖用户暂停（暂停期间唤醒仍暂停），
///   并触发环境变化重扫（仅唤醒时发现传感器，设计 §2.3）；
/// - 屏幕参数变化（外接屏拔除等）→触发设备变化重扫，并经 onScreenChange 通知
///   悬浮窗移回可见区域（先恢复位置再锁定，审查重点 5）；
/// - 退出：应用终止路径先停止生产（MonitorRuntime.shutdown：停消费→协调器关闭
///   连接），再调用 removeObservers() 注销观察（「退出等协调器关闭后注销观察」）；
///   终止协调由应用壳的 applicationShouldTerminate 接线（MacHealthMonitorApp.swift）。
@MainActor
public final class LifecycleCoordinator {
    private weak var runtime: MonitorRuntime?
    private var observerTokens: [NSObjectProtocol] = []
    private var observing = false
    /// 屏幕参数变化回调（装配层接线悬浮窗位置恢复；弱引用闭包避免强引用环）。
    public var onScreenChange: (() -> Void)?

    public init(runtime: MonitorRuntime) {
        self.runtime = runtime
    }

    /// 是否正在观察（测试与退出路径断言用）。
    public var isObserving: Bool { observing }

    /// 登记观察：睡眠唤醒（NSWorkspace）与屏幕参数变化（NSApplication）。
    public func startObserving() {
        guard !observing, let runtime else { return }
        observing = true
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        observerTokens.append(workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak runtime] _ in
            guard let runtime else { return }
            Task { @MainActor in await runtime.systemWillSleep() }
        })
        observerTokens.append(workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak runtime] _ in
            guard let runtime else { return }
            Task { @MainActor in await runtime.systemDidWake() }
        })
        let applicationCenter = NotificationCenter.default
        observerTokens.append(applicationCenter.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self, weak runtime] _ in
            guard let runtime else { return }
            Task { @MainActor in
                await runtime.screenParametersChanged()
                self?.onScreenChange?()
            }
        })
    }

    /// 注销全部观察（退出路径在协调器关闭后调用；对错误通知中心移除为无操作，
    /// 逐一在两个中心尝试保证令牌被正确移除）。
    public func removeObservers() {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        observerTokens = []
        observing = false
    }
}

// MARK: - 暂停状态横幅

/// 暂停状态横幅（详情窗口等共用）：明确显示暂停时间与冻结状态。
/// 设计 §2.1：不把旧值当实时值；颜色之外提供状态文字（图标＋文字＋语义色，
/// 支持浅色和深色，不单独依赖颜色）。
public struct PauseStatusBanner: View {
    @ObservedObject public var pauseControl: PauseController

    public init(pauseControl: PauseController) {
        self.pauseControl = pauseControl
    }

    public var body: some View {
        if pauseControl.isPaused {
            HStack(spacing: 6) {
                Image(systemName: "pause.circle.fill")
                Text("监控已暂停 \(pauseControl.pausedElapsedText)（趋势已冻结，下方为暂停前数值，非实时值）")
                    .font(.callout)
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .background(.yellow.opacity(0.25))
            .accessibilityLabel("监控已暂停，时长 \(pauseControl.pausedElapsedText)")
        }
    }
}