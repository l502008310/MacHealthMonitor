import SwiftUI

// 分组容器（任务 UI-01，计划 UI-01 节；设计 D1 布局、D2 一级标题）。
// 接口固定为 MonitorSection(title:symbol:content:)；后续任务只消费。
// 标题行＋正文；正文行栈间距为零（普通行用最小高度，外层间距由调用方
// VStack(spacing: 0) 维持，D1）。本组件不加水平留白、不画分隔线——
// 页面级留白与组间分隔属布局任务（UI-03 至 UI-06）的组合职责。
// UI-23（V23 主界面布局调整）：标题行改为居中显示——全仓唯一调用点为
// 「CPU（S1）」段（SystemView cpuColumn），标头居中、正文（参数行）仍左对齐；
// init 签名 title:symbol:content: 不变，不影响任何其他段。

/// 分组容器：一级标题行（单色系统图标＋13 pt 粗体标题）＋正文内容。
/// - 图标 15 pt、次要色（D2「单色系统图标用次要色」）；图文距 6 pt；
/// - 标题行约 22 pt（D2）；正文行栈间距为零（D1）；
/// - UI-23：标题行居中显示（maxWidth .infinity 撑满行宽、frame 默认 .center）；
///   正文仍左对齐（外层 VStack alignment .leading）。
/// - 无辅助列的正文由调用方自行组织（如 MonitorMetricRow 传 EmptyView()）。
public struct MonitorSection<Content: View>: View {
    /// 分组标题（如「风扇」「温度」）。
    private let title: String
    /// 分组图标（SF Symbol 名称；单色、次要色）。
    private let symbol: String
    /// 正文内容（行栈间距为零）。
    private let content: () -> Content

    public init(title: String, symbol: String,
                @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 标题行（D1 锚点：标题行约 22 pt；图标 15 pt 次要色；图文距 6 pt）。
            // UI-23：maxWidth .infinity 撑满行宽、frame 默认 .center 使图标＋标题
            // 水平居中；正文 content() 仍左对齐（外层 VStack alignment .leading），
            // 标头居中与正文左对齐兼得。minHeight 原样保留（D2 标题行约 22 pt）。
            HStack(spacing: MonitorStyle.sectionSymbolTextSpacing) {
                Image(systemName: symbol)
                    .font(.system(size: MonitorStyle.sectionSymbolSize))
                    .foregroundColor(MonitorStyle.textSecondary)
                Text(title)
                    .font(MonitorStyle.titleFont)
                    .foregroundColor(MonitorStyle.textPrimary)
            }
            .frame(maxWidth: .infinity, minHeight: MonitorStyle.sectionTitleHeight)
            // 正文：行栈间距为零；普通行用最小高度（MonitorMetricRow），
            // 长行与展开行允许增高（D1「长行和展开行除外」）。
            content()
        }
    }
}
