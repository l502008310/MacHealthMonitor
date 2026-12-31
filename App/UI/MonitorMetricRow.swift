import SwiftUI

// 指标行（任务 UI-01，计划 UI-01 节；设计 D1 布局、D2 字体）。
// 接口固定为 MonitorMetricRow(label:value:isCurrent:trailing:)；后续任务只消费。
// 名称、冒号和数值共用首基线；弹性间距仅出现在值之后；不设固定名称列、
// 不用弹性空白隔开名称与数值（D2）；普通行用最小高度，行栈间距为零
// （外层 VStack(spacing: 0) 维持，本组件不加垂直内边距，D1）。

/// 指标行：`名称：数值`＋可选尾列（收藏、展开、趋势等）。
/// - 名称与冒号：13 pt 常规、主文字色；冒号由调用方按中英文约定并入 label
///   （中文全角「：」、英文键半角「:」，D2），本组件不代为补冒号，
///   冒号后以 nameValueSpacing（3 pt）留视觉空隙，避免双重留白；
/// - 数值：isCurrent=true 为当前数值（13 pt 粗体、等宽数字、主文字色）；
///   isCurrent=false 为非当前值（11 pt 常规、次要文字色）——历史值、过期值
///   不冒充实时读数（D2/D3）；
/// - 无辅助列时 trailing 传 EmptyView()（计划接口约定）。
public struct MonitorMetricRow<Trailing: View>: View {
    /// 名称（含冒号；调用方按中英文约定拼装）。
    private let label: String
    /// 数值文本（如「77.0°C」「4956 RPM」；单位不另起行，D2）。
    private let value: String
    /// 是否当前读数（true＝当前值粗体主色；false＝非当前辅助样式）。
    private let isCurrent: Bool
    /// 尾列内容（无辅助列传 EmptyView()）。
    private let trailing: () -> Trailing

    public init(label: String, value: String, isCurrent: Bool,
                @ViewBuilder trailing: @escaping () -> Trailing) {
        self.label = label
        self.value = value
        self.isCurrent = isCurrent
        self.trailing = trailing
    }

    public var body: some View {
        // 名称、冒号和数值共用首基线（D1）；弹性间距仅在值之后（D2）。
        HStack(alignment: .firstTextBaseline, spacing: MonitorStyle.nameValueSpacing) {
            Text(label)
                .font(MonitorStyle.nameFont)
                .foregroundColor(MonitorStyle.textPrimary)
            Text(value)
                .font(isCurrent ? MonitorStyle.valueFont : MonitorStyle.auxiliaryFont)
                .foregroundColor(isCurrent ? MonitorStyle.textPrimary : MonitorStyle.textSecondary)
            // 弹性间距仅出现在值之后：值后到结束撑满，尾列靠右。
            Spacer(minLength: 0)
            trailing()
        }
        // 普通行用最小高度（24 pt）；长名称允许换行增高（D1「长行…除外」）；
        // 不加垂直内边距，外层行栈间距保持为零。
        .frame(minHeight: MonitorStyle.rowHeight)
    }
}