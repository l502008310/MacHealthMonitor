import SwiftUI
import ServiceManagement

// 设置（任务 mac-health-4A，计划 4A 节；设计 §2.1「登录启动默认关闭，由用户开启」）。
// - 登录启动默认关闭，仅用户打开开关后向系统申请（SMAppService.mainApp
//   register／unregister）；
// - 失败时回滚显示：重新读取系统实际状态显示，并给出失败原因文字（状态文字，
//   不只靠颜色；支持浅色和深色——语义色＋系统文本）；
// - 渲染行为（设置窗口实际呈现）未经 xcodebuild 或运行验证（本机 CLT 无 Xcode，
//   xcodebuild -version 退出 1）；回滚逻辑由 PanelTests 注入替身真实运行覆盖。

/// 登录启动控制器（主线程）：仅用户打开开关后向系统申请；失败时回滚显示。
/// readStatus／applyAction 可注入（测试不触真实系统设置；生产用 SMAppService.mainApp）。
@MainActor
public final class LaunchAtLoginController: ObservableObject {
    /// 是否启用（显示值；申请失败时回滚为系统实际状态）。默认关闭。
    @Published public private(set) var isEnabled: Bool
    /// 状态文字：失败时显示原因（颜色之外提供文字，设计 §2.1）。
    @Published public private(set) var statusText: String?

    private let readStatus: @Sendable () -> Bool
    private let applyAction: @Sendable (Bool) throws -> Void

    /// 生产装配：SMAppService.mainApp（仅用户打开开关后申请；默认关闭）。
    public init() {
        readStatus = { SMAppService.mainApp.status == .enabled }
        applyAction = { enabled in
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        }
        isEnabled = readStatus()
    }

    /// 测试装配：注入状态读取与申请动作（不触真实系统设置；internal 供同模块测试）。
    init(readStatus: @escaping @Sendable () -> Bool,
         applyAction: @escaping @Sendable (Bool) throws -> Void) {
        self.readStatus = readStatus
        self.applyAction = applyAction
        isEnabled = readStatus()
    }

    /// 用户切换开关：此刻才向系统申请；失败时回滚显示（重读系统实际状态）并显示原因。
    public func setEnabled(_ enabled: Bool) {
        do {
            try applyAction(enabled)
            isEnabled = readStatus()
            statusText = nil
        } catch {
            // 回滚显示：以系统实际状态为准，不伪造开关结果。
            isEnabled = readStatus()
            statusText = "设置失败（\(error.localizedDescription)），已回滚到当前实际状态"
        }
    }

    /// 刷新显示（设置页出现时重读系统实际状态）。
    public func refresh() {
        isEnabled = readStatus()
    }
}

/// 设置页（设计 §2.1：登录启动默认关闭，由用户开启）。
public struct SettingsView: View {
    @StateObject private var controller = LaunchAtLoginController()

    public init() {}

    public var body: some View {
        Form {
            Toggle("登录时启动", isOn: Binding(
                get: { controller.isEnabled },
                set: { controller.setEnabled($0) }))
            Text("默认关闭；打开后才会向系统申请登录启动。设置失败时自动回滚到当前实际状态。")
                .font(.callout)
                .foregroundStyle(.secondary)
            if let statusText = controller.statusText {
                Text(statusText)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { controller.refresh() }
    }
}