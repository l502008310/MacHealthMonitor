import SwiftUI
import MonitorKit

// 菜单栏弹窗「温度／风扇」紧凑面板（任务 ui17；用户已确认 V1.1 单页设计）。
// 弹窗合并为单页：头部不变；CompactSystemPanel 原样零改动；其下新增本面板
// 「温度」「风扇」两个分组；底部不变。去掉双标签分段控件与弹窗标签记忆 UI
// （不再嵌 HardwareView）——页签与记忆类型随单页合并消失（MenuPopoverTab／
// PopoverTabMemory 删除，用例同步见 PanelTests UI-17 注释块）。
// 设计依据（用户已确认 V1.1）：
// - 「温度」分组：居中蓝色小标题＋细分隔线（与 CompactSystemPanel 段样式同款）；
//   命名温度传感器左名称右数值 12 pt 等宽行；沿用现有命名分组（ThermalZone
//   分区顺序展平）与 V1.6 未命名簇隐藏裁定（D13①：仅命名分区行，未命名键
//   不展示、不谎称无来源）；悬停来源＋60 秒最高；
// - 「风扇」分组：名称左、RPM min–max 右同款行（TG Pro 2.103 口径三值，
//   V1.6 D13③ 同口径；上下限缺失／不可信回退「min–max 不可用」，不造数）；
//   名称悬停沿用 D13④「名称来源：TG Pro 2.103」标注（风扇左右序未验证声明
//   随行携带——Left Side／Right Side 命名来自 D13②，未验证假设不得静默）；
// - 温度行悬停在来源＋60 秒最高之外，对改名传感器（当前仅 TV11→SSD）附
//   D13④ 名称来源标注（与 V1.6 弹窗语义一致）。
// 数据零改动：只读同一 MonitorModel 每快照缓存（thermalZoneSections／
// thermalUnnamedClusters／fanRows，O(1) 读取），不持有硬件句柄、不新增
// 采集／定时器／订阅／网络／权限；采样频率零改动。详情窗口（ThermalView／
// FanView／HardwareView .detail）、悬浮窗、外点关闭机制（UI-15 三保险）、
// CompactSystemPanel 全部零改动。
// 行文案语义沿用既有纯函数：当前温度 thermalValueText（状态分支先行，过期／
// 失败等占位不造数）；风扇当前转速无效时 fanStatusText（四态占位）；名称
// SensorCatalog.displayParts（命中权威映射用友好名，不猜名）。
// UI-17B（用户裁定；任务 ui17b）：①移除内部 ScrollView——外层 MenuPopoverContent
// 整页单一 ScrollView 滚动兜底（内容结构、行、分组不变）；②分组顺序改为
// 风扇→温度（body 中 fanSection 先于 thermalSection；整页序＝系统状态→风扇→
// 温度）。数据消费口径零改动（仍只读同一 MonitorModel 每快照缓存）。
// 未验证：无头环境不触渲染（本机 CLT 无 Xcode），视觉与深浅色、悬停实际
// 呈现留运行态验收（记录在任务报告）。
// UI-27（V27 四点调整；用户 2026-12-30 逐条确认；任务 ui27；仅弹窗侧
// 三点①②③，点④主界面侧见 ThermalView／MonitorStyle）：
// - 点①风扇段行改复用主界面 DetailFanBarRow（App/System/CompactSections.swift
//   内组件，同 App 模块直接访问；CompactSections.swift 本体零改动）：效果
//   ＝主界面同款两行（第一行名称 96 pt 列＋转速进度条、第二行转速 .secondary
//   灰 11 pt，UI-25 后样式）；进度条封装在 DetailFanBarRow 内部，本文件只
//   消费组件、不直接接线进度条组件（保持 UI-20「弹窗不直接接线进度条组件」
//   语义；SystemViewTests 断言同步见该文件 UI-27 条目）；数值口径
//   compactFanRowValueText 与 nameSourceNote help 不变；「暂无风扇读数」
//   占位保留；
// - 点②温度区改按分区分隔：由展平行改为遍历 model.thermalZoneSections
//   （缓存已按 8 分区序与文档键序排好），每个分区前插「横线＋居中嵌小标题」
//   条（横线总宽 100 pt、与内容左对齐；标题 10 pt .secondary，比内容行
//   12 pt 小两号；横线色＝既有分隔线口径 separatorColor）；compactThermalNamedRows
//   纯函数保留（渲染不再消费，测试断言同步适配见 PanelTests）；「暂无温度
//   来源」占位逻辑保留（两缓存皆空才显示）；
// - 点③温度行改行内式左对齐：名称后半角冒号紧跟（「label:」），温度值紧跟
//   冒号（HStack spacing 3、无 Spacer、不右对齐）、加粗＋等宽数字；温度色
//   经 MonitorStyle.thermalValueAccentColor 阈值分层（accentValue 传
//   row.currentValue；nil 占位文本不着色）；.frame(minHeight: 18) 与 help
//   保留。分区内行 help（thermalRowHelp）保留。

// MARK: - 纯函数（可测试）

/// 温度分组行（UI-17；V1.6 D13① 沿用）：仅消费命名分区行——
/// buildThermalZoneSections 只含已命名键（未命名键归 thermalUnnamedClusters，
/// 本面板不消费：隐藏、不谎称无来源）；按 ThermalZone.allCases 分区顺序
/// 展平（缓存构建顺序，O(1) 读取）。不过滤、不造数。
/// UI-27 点②：渲染改按分区遍历（thermalSection 直接消费
/// model.thermalZoneSections，每分区前插横线＋小标题条），本纯函数渲染
/// 不再消费——按任务要求保留（不删；PanelTests 既有纯函数断言保留，
/// 语义与本函数实现一致）。
func compactThermalNamedRows(_ sections: [ThermalZoneSection]) -> [ThermalSensorRow] {
    sections.flatMap { $0.rows }
}

/// 温度行悬停文案（UI-17「悬停来源＋60 秒最高」）：来源＋60 秒最高；
/// peak60 缺失显示「—」（compactTemperature 口径，不造数）。纯格式化，
/// 不含状态语义（当前值占位由 thermalValueText 承载）。
func compactThermalRowHelp(source: String, peak60: Double?) -> String {
    "来源：\(source)；60 秒最高：\(compactTemperature(peak60))"
}

/// 风扇行数值文本（UI-17；TG Pro 2.103 口径三值，V1.6 D13③ 同口径）：
/// 当前有效（.rpm，含真实零转速——0 为有效读数、与读取失败结构区分）且
/// 上下限可信→「当前 RPM (min min / max max)」；上下限缺失或不可信→
/// 「当前 RPM (min–max 不可用)」（不造数）；当前无效→fanStatusText 既有
/// 占位语义（采样中／读取失败／过期等，状态分支先行，不造数）。
/// 纯格式化，不改数据语义。
func compactFanRowValueText(state: FanDisplayState, minimum: Double?, maximum: Double?,
                            trustworthy: Bool) -> String {
    guard case let .rpm(value) = state else {
        return fanStatusText(state)
    }
    guard trustworthy, let minimum, let maximum else {
        return String(format: "%.0f RPM (min–max 不可用)", value)
    }
    return String(format: "%.0f RPM (min %.0f / max %.0f)", value, minimum, maximum)
}

// MARK: - 紧凑面板组件（与 CompactSystemPanel 同款样式）

/// 分组标题（UI-17，与 CompactSystemPanel.CompactSectionTitle 同款）：居中、
/// 小号、蓝色（系统语义色，深浅适配）。
private struct CompactThermalSectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color(nsColor: .systemBlue))
            .frame(maxWidth: .infinity)
    }
}

/// 紧凑行（UI-17；UI-27 点③改行内式左对齐）：名称后半角冒号紧跟
/// （「label:」），温度值紧跟冒号（HStack spacing 3、无 Spacer、不右对齐），
/// 温度加粗＋等宽数字（12 pt）；accentValue 为当前温度值（阈值着色用，
/// nil＝占位文本「—」等不着色），色经 MonitorStyle.thermalValueAccentColor
/// 分层判定（>95 红、>90 浅红、>80 浅橙；其余与 nil 回退 .primary）；
/// help 为悬停语义（nil 不附）。行最小高度 18 pt 保留。
private struct CompactThermalRow: View {
    let label: String
    let value: String
    /// 当前温度值（阈值着色用；nil 表示占位文本，不着色）。
    var accentValue: Double? = nil
    var help: String? = nil

    var body: some View {
        // UI-27 点③（V27 已确认设计）：行内式左对齐——「label:」冒号紧跟，
        // 温度值紧跟冒号（spacing 3 稍微间隔）、不右对齐（无 Spacer）、
        // 加粗；等宽数字保留；阈值着色经 MonitorStyle 共享纯函数。
        HStack(spacing: 3) {
            Text("\(label):")
                .font(.system(size: 12))
                .foregroundStyle(.primary)
            Text(value)
                .font(.system(size: 12))
                .bold()
                .monospacedDigit()
                .foregroundColor(MonitorStyle.thermalValueAccentColor(value: accentValue) ?? .primary)
        }
        .frame(minHeight: 18)
        .help(help ?? "")
    }
}

// MARK: - 紧凑面板

/// 菜单栏弹窗「温度／风扇」紧凑面板（UI-17）：只读同一 MonitorModel 每快照
/// 缓存，不持有硬件句柄、不新增采集／定时器（采样频率零改动）。
public struct CompactThermalPanel: View {
    @ObservedObject public var model: MonitorModel

    public init(model: MonitorModel) {
        self.model = model
    }

    public var body: some View {
        // UI-17B 裁定①：移除内部 ScrollView（外层 MenuPopoverContent 整页单一
        // ScrollView 滚动兜底）；裁定②：分组顺序 风扇→温度（fanSection 先于
        // thermalSection）。内容结构、行、分组零改动。
        VStack(alignment: .leading, spacing: 10) {
            fanSection
            Divider()
            thermalSection
        }
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 温度段

    private var thermalSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            CompactThermalSectionTitle(text: "温度")
            // UI-27 点②（V27 已确认设计）：按分区遍历 model.thermalZoneSections
            // （缓存已按 8 分区序与文档键序排好，O(1) 读取），每个分区前插
            // 「横线＋居中嵌小标题」条；仅命名分区行（V1.6 D13①：未命名簇
            // 不消费——隐藏、不谎称无来源）。
            ForEach(model.thermalZoneSections, id: \.zone) { section in
                zoneDividerTitle(section.zone.rawValue)
                ForEach(section.rows, id: \.metricID) { row in
                    CompactThermalRow(label: thermalRowName(row),
                                      value: thermalValueText(row),
                                      accentValue: row.currentValue,
                                      help: thermalRowHelp(row))
                }
            }
            // 占位语义与 ThermalView 同口径：两缓存皆空（确无来源）才显示
            // 「暂无温度来源」；全部为未命名行而隐藏时不显示（有来源、仅按
            // D13① 隐藏，不谎称无来源）。
            if model.thermalZoneSections.isEmpty && model.thermalUnnamedClusters.isEmpty {
                Text("暂无温度来源（无来源不生成部件）")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// 分区横线条（UI-27 点②，V27 已确认设计）：横线总宽 100 pt、与内容
    /// 左对齐；标题 10 pt（比内容行 12 pt 小两号）、.secondary；两条横线
    /// （height 1）分享 100 pt 余量；横线色用既有分隔线口径
    /// Color(nsColor: .separatorColor)（与 Divider 同款）。
    private func zoneDividerTitle(_ zone: String) -> some View {
        HStack(spacing: 6) {
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: 1)
            Text(zone)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .fixedSize()
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: 1)
        }
        .frame(width: 100, alignment: .leading)
    }

    /// 温度行名称：失联收藏保留名称（既有语义）；其余按权威映射（命中用
    /// 友好名，未命中保持原始键——命名分区行均已命名，正常不触发回退）。
    private func thermalRowName(_ row: ThermalSensorRow) -> String {
        if row.isLostFavorite { return row.name }
        return SensorCatalog.displayParts(forKey: row.rawKey).primary
    }

    /// 温度行悬停：D13④ 名称来源标注（改名传感器，当前仅 TV11→SSD；
    /// 未改名传感器无标注）＋来源＋60 秒最高（UI-17 设计口径）。
    private func thermalRowHelp(_ row: ThermalSensorRow) -> String {
        var parts: [String] = []
        if let note = SensorCatalog.nameSourceNote(forKey: row.rawKey) {
            parts.append(note)
        }
        parts.append(compactThermalRowHelp(source: row.source, peak60: row.peak60))
        return parts.joined(separator: "；")
    }

    // MARK: 风扇段

    private var fanSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            CompactThermalSectionTitle(text: "风扇")
            // UI-27 点①（V27 已确认设计）：行改复用主界面 DetailFanBarRow
            // （CompactSections.swift 内组件，同 App 模块直接访问；该文件
            // 本体零改动）——效果＝主界面同款：第一行名称（96 pt 列）＋转速
            // 进度条、第二行转速 .secondary 灰 11 pt（UI-25 后样式）。进度条
            // 封装在 DetailFanBarRow 内部，本文件只消费组件、不直接接线
            // 进度条组件（保持 UI-20 语义）。数值口径 compactFanRowValueText
            // 与 nameSourceNote help 不变。
            ForEach(model.fanRows, id: \.index) { row in
                DetailFanBarRow(name: row.name,
                                state: row.state,
                                trusted: row.boundsTrustworthy,
                                minimum: row.minimum,
                                maximum: row.maximum,
                                value: compactFanRowValueText(state: row.state,
                                                              minimum: row.minimum,
                                                              maximum: row.maximum,
                                                              trustworthy: row.boundsTrustworthy),
                                help: SensorCatalog.nameSourceNote(forKey: "F\(row.index)Ac"))
            }
            if model.fanRows.isEmpty {
                Text("暂无风扇读数（未能探测或无来源，不造数）")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
