import SwiftUI

// 分段导航（任务 UI-02，计划 UI-02 节；设计 D4 分段导航）。
// 原生紧凑 Picker 的分段样式：纯文字、共享灰色轨道、低对比选中底、细分隔、
// 约 5 pt 圆角（系统 .segmented 小尺寸原生渲染，主控裁定 11）；不自画胶囊、
// 图标、下划线或焦点框（D4）。导航固定在内容上方、正文距控件约 8 pt 的组合
// 布局属 DetailRootView（D1/D4）；本组件只显示一次（详情窗口内一条导航）。
// 页面身份稳定：0＝系统状态、1＝温度与风扇（D4）；不新增第三页、风扇模式
// 或写入能力，只读快照（设计 §3）。手动切换与悬浮窗定位共用同一选择状态
// （D4），请求消费与清除逻辑在 DetailRootView 的私有装配视图（本文件只提供
// 控件与纯函数 resolve，不持有运行时）。

/// 详情分段导航（D4）：原生分段 Picker，固定两页（0 系统状态／1 温度与风扇）。
public struct MonitorSegmentedTab: View {
    /// 当前选中页（0 系统状态、1 温度与风扇）；与手动切换、悬浮窗定位共用
    /// （D4「手动切换与悬浮窗定位共用同一选择状态」）。
    @Binding public var selection: Int

    public init(selection: Binding<Int>) {
        self._selection = selection
    }

    public var body: some View {
        // 计划 UI-02 固定代码块（裁定 11：首选系统 .segmented 小尺寸，
        // 不自画胶囊／图标／下划线／焦点框；labelsHidden 隐藏「详情页面」标签）。
        Picker("详情页面", selection: $selection) {
            Text("系统状态").tag(0)
            Text("温度与风扇").tag(1)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(.small)
    }

    /// 「定位详情」请求解析（纯函数，可单元测试）：只有 0、1 可改选中项；
    /// 非法请求（0／1 之外的值，含 nil）返回 current——非法值不切换
    /// （计划 UI-02、审查重点 1「非法值不切换」）。消费方先 resolve 再
    /// requestDetailTab(nil) 清除（相同页也清除，见 DetailRootView 私有装配）。
    /// - Parameters:
    ///   - request：runtime.pendingDetailTab 请求值（nil 表示无请求）。
    ///   - current：当前选中页。
    /// - Returns：应选中的目标页（0 或 1）。
    public static func resolve(_ request: Int?, current: Int) -> Int {
        guard let request, (0...1).contains(request) else { return current }
        return request
    }
}