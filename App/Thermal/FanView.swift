import SwiftUI
import MonitorKit

// 风扇详情（任务 mac-health-3B，计划 3B 节；设计 §2.3 H2）。
// 独立区域逐台显示编号或已证实名称、当前 RPM、硬件下限与上限、趋势和更新时间。
// 上下限缺失不影响当前值；上下限不可信（3A fanBoundsTrustworthy=false）时不画占比条。
// 区分真实零转速、读取失败、明确无风扇、未能探测四态（消费 3A Metric 状态）；
// 零转速本身不报故障。禁止写入转速或切换控制模式（本文件无任何写入路径）。
// 界面只读快照，不持有硬件句柄（设计 §3）。
// mh-v22b（V2.2）：TG Pro 式风扇矩阵——F0*／F1* 命中权威映射（SensorCatalog）
// 显示 Fan 1／Fan 2（原始键作次要信息），未知风扇优雅回退编号＋未核实标注
// （不猜名）；行改读 MonitorModel 每快照缓存 fanRows（每帧计算一次，O(1)
// 读取，不再每渲染重建）；排版收紧。四态／上下限可信／收藏语义不变。
// UI-03（紧凑界面 V1.0，设计 D5）：风扇行改双行布局（主标题＋读数），占比条
// 换 MonitorProgressBar 并经新增 visibleFanFraction 显示层门槛（降级态不画、
// 真零空轨）；独立展开按钮（默认收起，展开看上下限／原始键／更新时间／趋势），
// 展开身份以 FanRowData.index 为键；行高锚点 MonitorStyle.fanRowHeight。
// fanBarFraction／buildFanRows／fanDisplayState 等纯函数与四态语义不变。
// UI-13（紧凑界面 V1.6，D13 人工裁定 2026-12-29；仅弹窗风扇行内容对齐
// TG Pro 2.103，详情模式风扇行零改动）：
// - ②命名：F0*→「Left Side」、F1*→「Right Side」（TG Pro 2.103 现名，
//   SensorCatalog 权威映射更新；左右序 F0=Left 为未验证假设，依据与调换
//   方式见 SensorCatalog.friendlyNames 注释）。
// - ③弹窗风扇行（showsSensorDetails=false 分支，与 UI-10③／UI-11① 同门禁）
//   名称＋当前 RPM＋进度条之外补 min／max RPM 文本（fanRowBoundsLineText，
//   TG Pro 口径＝当前/min/max 三值；上下限缺失或不可信回退 fanBoundsText
//   占位语义，不造数）。详情模式行结构零改动（min/max 仍仅在展开区）。
// - ④弹窗风扇名称行补「名称来源：TG Pro 2.103（左右序未验证）」悬停语义；
//   既有展开按钮 help 等声明不动；详情模式不附（零改动）。

// MARK: - 纯展示与聚合函数（可测试）

/// 风扇键角色：F<编号>Ac 当前值、F<编号>Mn 硬件下限、F<编号>Mx 硬件上限。
public enum FanKeyRole: Equatable, Sendable {
    case actual
    case minimum
    case maximum
}

/// 解析风扇键：「F」＋十进制编号＋角色后缀；非法键（无编号、后缀不符、多余字符）
/// 返回 nil，不猜测。
public func parseFanKey(_ key: String) -> (index: Int, role: FanKeyRole)? {
    guard key.hasPrefix("F") else { return nil }
    let body = key.dropFirst()
    var digits = ""
    var suffix = ""
    var inSuffix = false
    for character in body {
        if character.isNumber, !inSuffix {
            digits.append(character)
        } else {
            inSuffix = true
            suffix.append(character)
        }
    }
    guard !digits.isEmpty, let index = Int(digits) else { return nil }
    let role: FanKeyRole
    switch suffix {
    case "Ac": role = .actual
    case "Mn": role = .minimum
    case "Mx": role = .maximum
    default: return nil
    }
    return (index: index, role: role)
}

/// 风扇显示状态：区分真实零转速、读取失败、明确无风扇、未能探测四态
/// （设计 H2；消费 3A Metric 状态，不共用零值）。
public enum FanDisplayState: Equatable, Sendable {
    /// 采样中（首帧或基线重建）。
    case sampling
    /// 有效读数；0 为真实零转速（有效读数，本身不报故障）。
    case rpm(Double)
    /// 读取失败／拒绝访问（与零转速区分）。
    case readFailure(String)
    /// 缺失／不可用（如上下限缺失不影响当前值；实际值缺失显示不可用）。
    case unavailable(String)
    /// 明确无风扇（FNum=0 的独立证据）。
    case noFans
    /// 未能探测（FNum 缺失／读取失败；不等同明确无风扇）。
    case probeFailed(String)
}

/// 由实际值指标与风扇数量指标推导显示状态（消费 3A Metric 状态）。
/// 优先级：有实际值指标按实际值四态；无实际值时按 fan.presence 判定
/// 明确无风扇／未能探测／采样中。
public func fanDisplayState(actual: Metric?, presence: Metric?) -> FanDisplayState {
    if let actual {
        switch actual.state {
        case .valid:
            guard let value = actual.value, value.isFinite, value >= 0 else {
                return .unavailable("无效读数")
            }
            return .rpm(value)
        case .sampling:
            return .sampling
        case .readFailure:
            return .readFailure(actual.source)
        case .accessDenied:
            return .readFailure("拒绝访问")
        case .expired:
            return .unavailable("过期，不作为实时值")
        case .paused:
            return .unavailable("暂停，冻结旧值")
        case .unsupported:
            return .unavailable("不可用")
        }
    }
    // 无实际值指标：按 fan.presence 判定（3A：0 是明确无风扇，FNum 缺失/失败是未能探测）。
    guard let presence else {
        return .probeFailed("无风扇数量证据，未能探测")
    }
    switch presence.state {
    case .valid:
        if let count = presence.value, count == 0 {
            return .noFans
        }
        return .sampling
    case .readFailure:
        return .probeFailed(presence.source)
    case .accessDenied:
        return .probeFailed("拒绝访问，未能探测")
    case .unsupported:
        return .probeFailed("未发现风扇数量（FNum），未能探测")
    default:
        return .sampling
    }
}

/// H2 风扇行（显示数据）。
public struct FanRowData {
    /// 编号（F 键数字）。
    public let index: Int
    /// 名称：命中权威映射用 TG Pro 名（Left Side／Right Side，UI-13 D13②
    /// 2.103 现名）；未知风扇回退编号＋未核实标注（不猜名）。
    public let name: String
    /// 原始键（F<编号>Ac；次要显示信息；无实际值指标为 nil）。
    public let actualKey: String?
    public let state: FanDisplayState
    /// 当前 RPM（真实零转速为 0；读取失败为 nil）。
    public let currentRPM: Double?
    /// 硬件下限（缺失或不可信为 nil，不影响当前值）。
    public let minimum: Double?
    /// 硬件上限（缺失或不可信为 nil，不影响当前值）。
    public let maximum: Double?
    /// 上下限是否可信（false 不画占比条，设计 H2）。
    public let boundsTrustworthy: Bool
    /// 更新时间（单调秒；界面另显示快照墙钟时间）。
    public let sampledAt: Int?
    /// 近 60 秒趋势点（真实时间坐标）。
    public let trendPoints: [(second: Int, value: Double)]
}

/// 构建设计风扇行：按编号分组 F<编号>Ac／Mn／Mx 指标；只输出有实际值指标（或
/// 上下限指标）的编号；上下限缺失不影响当前值；上下限按 3A fanBoundsTrustworthy
/// 判定（不可信时 boundsTrustworthy=false，视图不画占比条）。
public func buildFanRows(_ metrics: [Metric],
                         trendPoints: (MetricID) -> [(second: Int, value: Double)] = { _ in [] }
) -> [FanRowData] {
    // 仅 smc.* 风扇键参与（fan.presence 由视图单独展示）。
    var actualByID: [Int: Metric] = [:]
    var minimumByID: [Int: Metric] = [:]
    var maximumByID: [Int: Metric] = [:]
    for metric in metrics where metric.id.rawValue.hasPrefix("smc.") {
        let key = metric.id.rawValue.components(separatedBy: ".").last ?? ""
        guard let parsed = parseFanKey(key) else { continue }
        switch parsed.role {
        case .actual: actualByID[parsed.index] = metric
        case .minimum: minimumByID[parsed.index] = metric
        case .maximum: maximumByID[parsed.index] = metric
        }
    }
    let indices = Set(actualByID.keys).union(minimumByID.keys).union(maximumByID.keys).sorted()
    return indices.map { index in
        let actual = actualByID[index]
        let minimum = minimumByID[index]
        let maximum = maximumByID[index]
        let minimumValue = (minimum?.state == .valid) ? minimum?.value : nil
        let maximumValue = (maximum?.state == .valid) ? maximum?.value : nil
        let trustworthy = fanBoundsTrustworthy(minimum: minimumValue, maximum: maximumValue)
        let currentRPM: Double?
        if let actual, actual.state == .valid {
            currentRPM = actual.value
        } else {
            currentRPM = nil
        }
        // V2.2：名称命中权威映射用 TG Pro 名；未知风扇回退编号＋未核实标注。
        let friendlyName = SensorCatalog.friendlyName(forKey: "F\(index)Ac")
        return FanRowData(
            index: index,
            name: friendlyName ?? "风扇 \(index)（映射未核实）",
            actualKey: actual.map {
                $0.id.rawValue.components(separatedBy: ".").last ?? $0.id.rawValue
            },
            state: fanDisplayState(actual: actual, presence: nil),
            currentRPM: currentRPM,
            minimum: trustworthy ? minimumValue : nil,
            maximum: trustworthy ? maximumValue : nil,
            boundsTrustworthy: trustworthy,
            sampledAt: actual?.sampledAt,
            trendPoints: actual.map { trendPoints($0.id) } ?? [])
    }
}

/// 占比条宽度比例：上下限缺失或不可信（fanBoundsTrustworthy=false）返回 nil
/// ——不画占比条（设计 H2）；当前值缺失也返回 nil（不伪造条）。
/// 可信时 (current − minimum) / (maximum − minimum) 钳制到 0…1；
/// 上下限相等时当前值不大于下限取 0，否则取 1。
public func fanBarFraction(current: Double?, minimum: Double?, maximum: Double?) -> Double? {
    guard fanBoundsTrustworthy(minimum: minimum, maximum: maximum),
          let current, current.isFinite else { return nil }
    guard let minimum, let maximum else { return nil }
    let span = maximum - minimum
    if span <= 0 {
        return current <= minimum ? 0 : 1
    }
    return min(max((current - minimum) / span, 0), 1)
}

/// 显示层门槛（任务 UI-03，设计 D5 显示契约；审查重点：真零转速、无边界、非有限值
/// 与探测失败不共用空轨或零值）。仅当上下限可信（trusted）且状态为有限非负的
/// `.rpm` 时，才委托旧区间算法 `fanBarFraction` 并直接返回其结果；其余一律返回
/// nil（不画占比条）。
/// 四类降级语义由此分离：可信 `.rpm(0)` → `0`（有效空轨，真零转速）；
/// `readFailure`／`probeFailed`／`unavailable`／`sampling`／`noFans`／非有限／负值／
/// 不可信 → `nil`（不画）。`fanBarFraction` 本体不修改（键解析、边界可信性、
/// 转速算法不动）；本函数只做显示层准入，不改算法。
public func visibleFanFraction(state: FanDisplayState, trusted: Bool,
                               minimum: Double?, maximum: Double?) -> Double? {
    guard trusted, case let .rpm(value) = state,
          value.isFinite, value >= 0 else { return nil }
    return fanBarFraction(current: value, minimum: minimum, maximum: maximum)
}

/// 风扇状态文案：真实零转速显示 0 RPM 且不报故障；读取失败明示「读取失败」；
/// 明确无风扇与未能探测分开表述；缺失／不可用显示「—（不可用）」类文案，不造数。
public func fanStatusText(_ state: FanDisplayState) -> String {
    switch state {
    case .sampling:
        return "采样中"
    case .rpm(let value):
        if value == 0 { return "0 RPM（真实零转速）" }
        return String(format: "%.0f RPM", value)
    case .readFailure:
        return "—（读取失败）"
    case .unavailable(let reason):
        return "—（\(reason)）"
    case .noFans:
        return "明确无风扇（FNum=0 独立证据）"
    case .probeFailed:
        return "未能探测风扇（不等同明确无风扇）"
    }
}

/// 上下限文案：不可信或缺失时不显示伪值（「上下限不可用（不画占比条）」）；
/// 可信时显示下限／上限数值。
public func fanBoundsText(minimum: Double?, maximum: Double?, trustworthy: Bool) -> String {
    guard trustworthy, let minimum, let maximum else {
        return "上下限不可用（不画占比条）"
    }
    return String(format: "下限 %.0f RPM／上限 %.0f RPM", minimum, maximum)
}

/// 弹窗风扇行 min/max 文本（UI-13，D13③；仅弹窗模式消费——详情模式行结构
/// 零改动、不消费本函数）。TG Pro 2.103 口径＝当前/min/max 三值（证据：
/// tgpro-content-2026-12-29.md「Left Side 4951 RPM（min 2317／max 7826）」）：
/// 上下限可信且齐备时格式化「min %.0f / max %.0f RPM」；缺失或不可信回退
/// fanBoundsText 既有占位语义（「上下限不可用（不画占比条）」，不造数）。
/// 纯格式化，不改数据语义。
public func fanRowBoundsLineText(minimum: Double?, maximum: Double?, trustworthy: Bool) -> String {
    guard trustworthy, let minimum, let maximum else {
        return fanBoundsText(minimum: minimum, maximum: maximum, trustworthy: trustworthy)
    }
    return String(format: "min %.0f / max %.0f RPM", minimum, maximum)
}

// MARK: - 风扇视图（H2）

/// 风扇详情区（H2）：独立区域逐台显示；只读 MonitorModel 快照派生数据，
/// 不持有硬件句柄；无任何写入转速或切换控制模式的路径。
/// V2.2：TG Pro 式风扇矩阵标题；行读 MonitorModel 每快照缓存 fanRows
/// （每帧计算一次，本视图不再每渲染重建）。
public struct FanView: View {
    @ObservedObject public var model: MonitorModel
    /// 呈现配置（任务 UI-09，D9 修订 V1.2；任务 UI-10，D10 V1.3 ①）：默认
    /// .detail＝详情窗口现状（行为零变化）；弹窗以 .popover 风扇进度条恢复
    /// （showsFanBars=true，与详情窗口同形，经 visibleFanFraction 显示层门槛
    /// ——降级态不画、真零空轨），行高仍收紧（名称行基线间距 40 pt ≤ 锚点
    /// 42 pt）；名称行＋RPM 行双行结构、映射文本、状态文本、展开等其余元素
    /// 不变（展示元素与数据口径与详情窗口一致）。由 HardwareView 传入，不
    /// 单独对外装配。
    public var presentation: HardwarePresentation

    /// 展开身份（任务 UI-03，设计 D5「默认收起」）：展开状态与行身份均以
    /// FanRowData.index 为键（与 ForEach id 同键，行重排／刷新不错位）。
    @State private var expandedFanIndices: Set<Int> = []

    public init(model: MonitorModel,
                presentation: HardwarePresentation = .detail) {
        self.model = model
        self.presentation = presentation
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: presentation.fanListSpacing) {
            Text("风扇矩阵")
                .font(.headline)
            presenceBanner
            ForEach(rows, id: \.index) { row in
                fanRow(row, isExpanded: fanExpansionBinding(row.index))
            }
            if rows.isEmpty && presenceState == nil {
                Text("暂无风扇读数（未能探测或无来源，不造数）")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
            Text("最近更新：\(updatedText)")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    /// 风扇数量状态（明确无风扇／未能探测／台数）；无 fan.presence 指标为 nil。
    private var presenceState: FanDisplayState? {
        guard let presence = model.snapshot?[.fanPresence] else { return nil }
        return fanDisplayState(actual: nil, presence: presence)
    }

    @ViewBuilder
    private var presenceBanner: some View {
        if let presence = model.snapshot?[.fanPresence] {
            if presence.state == .valid, let count = presence.value, count > 0 {
                // 有风扇：显示台数（候选口径，3A 来源注明未独立核实）。
                Text("风扇数量：\(Int(count)) 台")
                    .font(.callout)
                    .foregroundColor(.secondary)
            } else {
                let state = fanDisplayState(actual: nil, presence: presence)
                switch state {
                case .noFans:
                    Text(fanStatusText(.noFans))
                        .font(.callout)
                        .foregroundColor(.secondary)
                case .probeFailed:
                    Text(fanStatusText(state))
                        .font(.callout)
                        .foregroundColor(.orange)
                default:
                    EmptyView()
                }
            }
        }
    }

    /// V2.2：读 MonitorModel 每快照缓存（fanRows 每帧计算一次，O(1) 读取；
    /// trendPoints 锚点与温度行一致，收藏／过期／失联语义由行状态承载）。
    private var rows: [FanRowData] {
        model.fanRows
    }

    /// 风扇行展开绑定（任务 UI-03，设计 D5「默认收起」）：展开状态与行身份均以
    /// FanRowData.index 为键；切换只读写该 Set，与占比条无任何交互。
    private func fanExpansionBinding(_ index: Int) -> Binding<Bool> {
        Binding(
            get: { expandedFanIndices.contains(index) },
            set: { isExpanded in
                if isExpanded { expandedFanIndices.insert(index) }
                else { expandedFanIndices.remove(index) }
            })
    }

    /// 读数文案与样式（任务 UI-03，Ruling 15＋设计 D2／D3）：
    /// - 有效 RPM（含真实零）→ 11 pt 常规＋等宽数字（MonitorStyle.auxiliaryFont）、
    ///   次要文字色——D2 转速条目「转速、组摘要、来源、时间、历史值｜11 pt 常规｜
    ///   次要文字色；转速独占第二行，如 `4956 RPM`」（Ruling 15：该特定条目优先
    ///   于泛化的「读数 13 pt 粗体」；13 pt 粗体仅适用 UI-04 温度读数「当前数值
    ///   及单位」）。
    /// - 无有效数值的降级态（采样／读取失败／不可用／无风扇／未能探测）→ 保留
    ///   状态说明，13 pt 常规＋次要文字色，不套用粗体数字样式（D3「无有效数值
    ///   时……不套用正常粗体数字样式」；Ruling 15：降级分支维持现状）。
    @ViewBuilder
    private func fanReading(_ state: FanDisplayState) -> some View {
        if case .rpm = state {
            Text(fanStatusText(state))
                .font(MonitorStyle.auxiliaryFont)
                .foregroundColor(MonitorStyle.textSecondary)
        } else {
            Text(fanStatusText(state))
                .font(MonitorStyle.nameFont)
                .foregroundColor(MonitorStyle.textSecondary)
        }
    }

    /// 单台风扇行（任务 UI-03，设计 D5 双行布局）：左侧两行——主标题＝完整
    /// row.name（长名称先换行、不拆字符串猜左右、保留完整原文语义）＋读数
    /// （fanStatusText）；右侧比例条与名称行中心对齐（MonitorProgressBar，先经
    /// visibleFanFraction 显示层门槛：降级态不画、真零画空轨）；独立展开按钮
    /// 不与条交互。展开（默认收起）显示上下限、原始键、更新时间与原趋势。行高
    /// 锚点 MonitorStyle.fanRowHeight（42 pt，D1）。只读快照，无写入路径。
    /// 任务 UI-09（D9 修订 V1.2）：行最小高度经 fanRowMinHeight 收紧（名称行
    /// 基线间距 40 pt ≤ 锚点 42 pt）；名称行＋RPM 行双行结构、映射文本、状态
    /// 文本、展开等其余元素不变。任务 UI-10（D10 V1.3 ①）：弹窗模式风扇
    /// 进度条恢复（showsFanBars=true，与详情窗口同形）；详情模式（默认）
    /// 行为零变化。
    /// UI-13（D13③／④）：弹窗模式（showsSensorDetails=false 分支）名称行
    /// 补「名称来源：TG Pro 2.103（左右序未验证）」悬停 help；RPM 读数行
    /// 之下补 min/max RPM 文本行（fanRowBoundsLineText，TG Pro 口径三值；
    /// 缺失／不可信回退占位语义）。详情模式行结构零改动（min/max 仍仅在
    /// 展开区；名称不附 help）。行最小高度 fanRowMinHeight 与列表间距不变
    /// （新增行由内容自然撑高，D13③ 为用户裁定的弹窗内容对齐）。
    private func fanRow(_ row: FanRowData, isExpanded: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // 主行：左两行＋右条＋独立展开按钮（顶对齐，条与名称行高近似故中心对齐）。
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    // D13④（仅弹窗模式）：改名风扇名称行附名称来源悬停语义
                    // （左右序未验证声明随行携带）；名称渲染逻辑两分支一致。
                    if !presentation.showsSensorDetails,
                       let note = SensorCatalog.nameSourceNote(forKey: "F\(row.index)Ac") {
                        Text(row.name)
                            .font(MonitorStyle.nameFont)
                            .foregroundColor(MonitorStyle.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(note)
                    } else {
                        Text(row.name)
                            .font(MonitorStyle.nameFont)
                            .foregroundColor(MonitorStyle.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    fanReading(row.state)
                    // D13③（仅弹窗模式）：TG Pro 2.103 口径三值——名称＋当前
                    // RPM＋min/max RPM＋进度条；上下限缺失／不可信回退占位
                    // 语义（不造数）。详情模式不渲染本行（行结构零改动）。
                    if !presentation.showsSensorDetails {
                        Text(fanRowBoundsLineText(minimum: row.minimum,
                                                  maximum: row.maximum,
                                                  trustworthy: row.boundsTrustworthy))
                            .font(MonitorStyle.auxiliaryFont)
                            .foregroundColor(MonitorStyle.textSecondary)
                    }
                }
                .frame(minWidth: 120, alignment: .leading)

                // 右侧比例条：D5 轨道（低对比背景＋发丝边框＋2 pt 圆角＋系统绿），
                // nil 不画／0 空轨／有限值截断 [0,1] 由组件承载。弹窗模式恢复
                // 渲染（D10 V1.3 ①：与详情窗口同形）；两模式均经
                // visibleFanFraction 显示层门槛：降级态不画、真零空轨。
                if presentation.showsFanBars {
                    MonitorProgressBar(
                        fraction: visibleFanFraction(state: row.state,
                                                     trusted: row.boundsTrustworthy,
                                                     minimum: row.minimum,
                                                     maximum: row.maximum))
                }

                // 独立展开按钮：独立命中区域，不与条重叠、不与条交互（D5）。
                Button {
                    isExpanded.wrappedValue.toggle()
                } label: {
                    Image(systemName: isExpanded.wrappedValue ? "chevron.up" : "chevron.down")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded.wrappedValue
                    ? "收起风扇 \(row.index) 详情"
                    : "展开风扇 \(row.index) 详情")
                .help(isExpanded.wrappedValue
                    ? "收起风扇详情"
                    : "展开风扇详情（上下限／原始键／更新时间／趋势）")
            }
            // 行最小高度经呈现配置：详情 42（MonitorStyle.fanRowHeight，V1.0
            // 现状）／弹窗 34（名称＋RPM 双行内容约 31–32 pt，名称行基线间距
            // ＝34＋列表间距 6＝40 pt ≤ 锚点 42 pt）。
            .frame(minHeight: presentation.fanRowMinHeight, alignment: .top)

            // 展开区（默认收起，D5）：上下限、原始键、更新时间、原趋势。
            if isExpanded.wrappedValue {
                VStack(alignment: .leading, spacing: 2) {
                    Text(fanBoundsText(minimum: row.minimum, maximum: row.maximum,
                                       trustworthy: row.boundsTrustworthy))
                    if let actualKey = row.actualKey {
                        Text("原始键：\(actualKey)")
                    }
                    Text("时间：单调秒 \(row.sampledAt.map(String.init) ?? "尚未采样")")
                    TrendView(points: row.trendPoints,
                              now: model.trendNow ?? 0,
                              chartHelp: "风扇 \(row.index) 当前转速；单位：RPM；窗口 60 秒")
                        .frame(height: 48)
                }
                .font(MonitorStyle.auxiliaryFont)
                .foregroundColor(MonitorStyle.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// 最近更新时间：最新帧到达的墙钟时间；尚无帧显示「—」。
    private var updatedText: String {
        guard let receivedAt = model.snapshotReceivedAt else { return "—" }
        return receivedAt.formatted(date: .omitted, time: .standard)
    }
}
