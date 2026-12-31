import SwiftUI

// 比例条（任务 UI-01，计划 UI-01 节；设计 D5 轨道样式、D1 锚点尺寸）。
// 接口固定为 MonitorProgressBar(fraction:) 与 static normalized(_:)；
// 后续任务只消费。真零转速、无边界、非有限值与探测失败不共用空轨或零值
// （审查重点）：是否传值由调用端（UI-03）按业务状态先行排除，本组件只按
// normalized 结果绘制——nil／非有限值不绘制，0 画空轨，有限值截断到 [0,1]。

/// 比例条：轨道低对比背景＋一个物理像素边框＋2 pt 圆角，填充纯系统绿；
/// 单条以容器宽乘比例，不用固定最小填充伪造非零值；无渐变、无阴影、
/// 无持续补间（D5）。
public struct MonitorProgressBar: View {
    /// 已确认的比例（业务无效值由调用端先排除，D5）；nil＝无值，不绘制。
    private let fraction: Double?
    /// 显示倍率：一个物理像素边框换算为点（D5）。
    @Environment(\.displayScale) private var displayScale

    public init(fraction: Double?) {
        self.fraction = fraction
    }

    /// 仅处理已确认的比例：nil／非有限值（NaN、正负无穷）返回 nil（不绘制）；
    /// 有限值截断到 [0, 1]。不用固定最小填充伪造非零值；零比例显示空轨
    /// （是否绘制轨道由本组件按结果决定：0 画空轨，nil 不画）。
    public static func normalized(_ fraction: Double?) -> Double? {
        guard let fraction, fraction.isFinite else { return nil }
        return min(1, max(0, fraction))
    }

    public var body: some View {
        if let normalized = MonitorProgressBar.normalized(fraction) {
            track(fraction: normalized)
        } else {
            // 无值（nil／非有限值）：不绘制轨道，与真零转速的空轨区分（D5）。
            EmptyView()
        }
    }

    /// 轨道：默认宽 barWidth（156 pt）、高 barHeight（16 pt）；填充宽＝容器宽×比例。
    @ViewBuilder
    private func track(fraction: Double) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                // 轨道：低对比背景（D5）。
                RoundedRectangle(cornerRadius: MonitorStyle.barCornerRadius)
                    .fill(MonitorStyle.barTrackColor)
                // 填充：容器宽×比例；零比例不画填充（空轨）；
                // 小比例按实际比例宽度绘制，不用固定最小填充伪造非零值。
                if fraction > 0 {
                    RoundedRectangle(cornerRadius: MonitorStyle.barCornerRadius)
                        .fill(MonitorStyle.barFillColor)
                        .frame(width: proxy.size.width * CGFloat(fraction),
                               alignment: .leading)
                }
            }
        }
        .overlay {
            // 一个物理像素边框（D5；按 displayScale 换算为点）。
            RoundedRectangle(cornerRadius: MonitorStyle.barCornerRadius)
                .strokeBorder(MonitorStyle.barBorderColor,
                              lineWidth: MonitorStyle.hairlineWidth(displayScale: displayScale))
        }
        .frame(width: MonitorStyle.barWidth, height: MonitorStyle.barHeight)
    }
}