import SwiftUI
import MonitorKit

// 最近 60 秒走势（任务 mac-health-2C，计划 2C 节；设计 §2.2「默认 60 秒」、§3.1
// 「每序列最多 60 个一秒桶，按时间淘汰」）。
// - 真实时间坐标：x 按单调秒映射到窗口 (now − windowSeconds, now]，
//   样本时间来自 1A History.points(at:)（带时间，不按点数冒充秒数）；
// - 断档不连线：相邻样本秒差 > 1 即分段，段间不留线（设计 §3「无数据的趋势断线」；
//   绘图层据秒差断线，见 trendSegments）；
// - 无数据不画线：空点集只画背景（不伪造序列）。

// MARK: - 断档分段纯函数（可测试）

/// 断档分段：按输入顺序，相邻样本秒差 > gapThreshold 即断档，分成多段；
/// 每段内部连续。空输入返回空数组；单点为一段。
/// - Parameter gapThreshold: 断档阈值（秒），默认 1——一秒粒度下秒差 > 1 即有缺口。
public func trendSegments(_ points: [(second: Int, value: Double)],
                          gapThreshold: Int = 1) -> [[(second: Int, value: Double)]] {
    var segments: [[(second: Int, value: Double)]] = []
    var current: [(second: Int, value: Double)] = []
    for point in points {
        if let last = current.last, point.second - last.second > gapThreshold {
            segments.append(current)
            current = []
        }
        current.append(point)
    }
    if !current.isEmpty { segments.append(current) }
    return segments
}

// MARK: - 走势视图

/// 最近 60 秒走势视图：真实时间坐标，断档不连线，悬停显示来源与单位说明。
public struct TrendView: View {
    /// 样本点（单调秒＋值），按秒升序（1A History.points(at:) 输出）。
    public let points: [(second: Int, value: Double)]
    /// 窗口右端（单调秒）；通常取 MonitorModel.trendNow（最新帧的最大 sampledAt）。
    public let now: Int
    /// 窗口长度（秒），默认 60（设计 §2.2「默认 60 秒」）。
    public let windowSeconds: Int
    /// 悬停提示：来源、单位与统计口径说明（设计 §2.2「悬停显示样本时间、来源和单位」）。
    public let chartHelp: String?
    /// 值文案（悬停与刻度提示用）。
    public let valueText: (Double) -> String

    public init(points: [(second: Int, value: Double)],
                now: Int,
                windowSeconds: Int = 60,
                chartHelp: String? = nil,
                valueText: @escaping (Double) -> String = { String(format: "%.2f", $0) }) {
        self.points = points
        self.now = now
        self.windowSeconds = windowSeconds
        self.chartHelp = chartHelp
        self.valueText = valueText
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                // 背景：窗口区域（无样本时只有背景，不伪造序列）。
                Rectangle()
                    .fill(Color.secondary.opacity(0.08))
                // 逐段绘制：段间断档不连线（trendSegments 据秒差分段）。
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    linePath(for: segment, in: geo.size)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5,
                                                                      lineJoin: .round))
                }
            }
        }
        .help(chartHelp ?? "最近 \(windowSeconds) 秒走势")
    }

    /// 分段结果（纯函数 trendSegments）。
    private var segments: [[(second: Int, value: Double)]] {
        trendSegments(points)
    }

    /// 段内折线路径：x 为真实时间坐标（秒 → 窗口比例 × 宽度），y 为值在窗口极差
    /// 中的比例（翻转后 × 高度）。极差为 0（全等值）时画在中线；段内点按秒升序。
    /// 单点段不画线（无连线对象）；尺寸为零不画。
    private func linePath(for segment: [(second: Int, value: Double)], in size: CGSize) -> Path {
        var path = Path()
        guard segment.count > 1, size.width > 0, size.height > 0 else { return path }
        let values = points.map { $0.value }
        let minValue = values.min() ?? 0
        let maxValue = values.max() ?? 0
        let span = maxValue - minValue
        let windowStart = now - windowSeconds
        for (index, point) in segment.enumerated() {
            let xRatio = Double(point.second - windowStart) / Double(windowSeconds)
            let yRatio = span > 0 ? (point.value - minValue) / span : 0.5
            let coordinate = CGPoint(x: xRatio * size.width, y: (1 - yRatio) * size.height)
            if index == 0 {
                path.move(to: coordinate)
            } else {
                path.addLine(to: coordinate)
            }
        }
        return path
    }
}
