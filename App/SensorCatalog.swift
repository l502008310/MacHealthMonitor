import Foundation

// V2.2（任务 mh-v22b）：SMC 键 → TG Pro 友好名权威映射与显示分区（展示层）。
// 来源：tmp/v21/sensor-mapping.md（用户提供的 TG Pro 日志截图＋实时读数验证：
// GPU>90/CPU70–80 观感时 TVDG=104.3、Tg0R=88.7、Tp04=80.8、Ts04=79.4 吻合）。
// UI-13（紧凑界面 V1.6，D13 人工裁定 2026-12-29；证据
// tmp/ui-review-log/tgpro-content-2026-12-29.md）：
// - ②命名更新：风扇 F0*→「Left Side」、F1*→「Right Side」、TV11→「SSD」
//   （TG Pro 2.103 现名）；TB1T→「Battery」已一致保留；其余键保留 V2.1
//   已验证名。风扇左右序（F0=Left）为未验证假设（详见 friendlyNames 注释）。
// - ④nameSourceNote：改名传感器「名称来源」悬停语义（弹窗 help 消费；
//   详情窗口零改动不消费）。
// UI-26（V26 温度区映射重构，任务 ui26；人工已确认设计 V26，用户
// 2026-12-30 逐条确认；权威来源：tmp/sensor-audit-1230/TGPro映射清单-展示版.md
// 与同目录 mapping-correction-1230.md 复核修正版）：
// - ①ThermalZone 重构为 8 分类（CPU／GPU／Battery／Logic Board／Palm Rest／
//   Power Supply／Wireless／Hard Drive；分区显示名用文档分类英文名）；旧
//   memory／storage／otherSensors 三分区移除。顺序即分区显示顺序。
// - ②friendlyNames 温度键改用文档 32 个 SMC 键映射：CPU 15（Performance
//   Core 1–10＝Tm04…Tm2D、Super Core 1–5＝Tp04…Tp0j）、GPU 4（Tg08／Tg12／
//   Tg29／Tg3B→GPU Region 1–4）、Battery 4（TB0T／TD23／TB1T／TB2T）、
//   Logic Board 3（TaLP／TaRF／TaTP→Airflow Left／Right／Top）、Palm Rest 2
//   （Ts0P／Ts1P）、Power Supply 2（TCHP／TPSP）、Wireless 1（TW0P）、
//   Hard Drive 1（TH0a→SSD）。旧 8 主键中不在文档的 Tg0R／Ts04／TVDG／
//   Tm00／TV11 与旧 16 个「其他传感器」（TA0R／Ta00／TPD4／TPD3／TPD5／
//   TPS0／TW0P 旧名 ApplePMGT／TMD0–TMD5／TME0／TME1／TMVR）全部移除——
//   这些键不再命名，落入未命名簇；Tp04／TCHP／TB1T／TW0P 四键保留键、改用
//   文档新名（不是移除）。
// - ③风扇 6 键（F0Ac／F0Mn／F0Mx→Left Side、F1Ac／F1Mn／F1Mx→Right Side）
//   逐字不变（任务 ui26 §3.3；文档风扇区已确认 F0=Left、F1=Right；风扇不属
//   任何温度分区，由 FanView 单独展示，nameSourceNote 风扇标注逐字保留）。
// - ④未决项（按文档）：TD23→Battery Gas Gauge（文档标「推断；TDVx 等价」，
//   SMC 可读→收入 Battery 分区，nameSourceNote 标「名称来源：TG Pro（推断）」）；
//   SSD (NAND I/O) 文档为 HID「NAND CH0 temp」（推断）——App 只读 SMC、读不到
//   HID，不映射、不显示（不造数、不为其造键）。
// - ⑤适用范围：主界面（ThermalView）与弹窗（CompactThermalPanel）读同一共享
//   映射与每快照缓存（分区内文档键序排序在 buildThermalZoneSections 统一实现，
//   见 ThermalView.swift）。本文件为纯展示层映射与查询函数：不含硬件访问、
//   不改数据语义（行的 SensorGroup 归属仍由 3A 规则承载）；未命中映射的键一律
//   保持原始键并标「未命名」，不猜名、不造数（未知键优雅回退）。

// MARK: - TG Pro 式温度显示分区

/// TG Pro 式温度显示分区（UI-26；展示层分区，不改数据语义——行 group 仍为
/// 3A SensorGroup 口径，全部 smc.* °C 键归「其他」）。顺序即分区显示顺序
/// （文档 8 分类行序：CPU→GPU→Battery→Logic Board→Palm Rest→Power Supply→
/// Wireless→Hard Drive；分区显示名用文档分类英文名，与英文传感器名一致）。
/// 风扇不属于任何温度分区：风扇矩阵（Left Side／Right Side，UI-13 D13②
/// 2.103 现名；UI-26 逐字保留）由 FanView 单独展示。
public enum ThermalZone: String, CaseIterable, Sendable, Equatable {
    case cpu = "CPU"
    case gpu = "GPU"
    case battery = "Battery"
    case logicBoard = "Logic Board"
    case palmRest = "Palm Rest"
    case powerSupply = "Power Supply"
    case wireless = "Wireless"
    case hardDrive = "Hard Drive"
}

// MARK: - 权威映射目录

/// SMC 键 → TG Pro 传感器名权威目录（纯展示层；适用于本机 Apple Silicon）。
public enum SensorCatalog {
    /// SMC 键 → TG Pro 友好名（精确匹配，大小写敏感；UI-26：温度 32 键来自
    /// TGPro映射清单-展示版.md 权威映射＋风扇 6 键逐字保留＝38 项）。
    public static let friendlyNames: [String: String] = [
        // CPU（15）：Performance Core 1–10（Tm 键族）＋Super Core 1–5（Tp 键族）。
        // 文档复核修正（mapping-correction-1230.md §1.1–1.2）：Performance Core
        // 全部是 Tm 键、Super Core 是 Tp 键；Super Core 4 的 Tp0a 与 Tm0y／Tm2T
        // 数值等价，按 Super 核取 Tp0a。
        "Tm04": "Performance Core 1",
        "Tm0G": "Performance Core 2",
        "Tm0R": "Performance Core 3",
        "Tm0a": "Performance Core 4",
        "Tm0j": "Performance Core 5",
        "Tm1Q": "Performance Core 6",
        "Tm1c": "Performance Core 7",
        "Tm1o": "Performance Core 8",
        "Tm21": "Performance Core 9",
        "Tm2D": "Performance Core 10",
        "Tp04": "Super Core 1",
        "Tp0G": "Super Core 2",
        "Tp0R": "Super Core 3",
        "Tp0a": "Super Core 4",
        "Tp0j": "Super Core 5",
        // GPU（4）：GPU Region 1–4（UI-26 首次定位到具体键；Metal GPU 负载
        // 同步升温验证，mapping-correction-1230.md §1.3）。
        "Tg08": "GPU Region 1",
        "Tg12": "GPU Region 2",
        "Tg29": "GPU Region 3",
        "Tg3B": "GPU Region 4",
        // Battery（4）：TB0T 与 TB2T 同值（候选等价，文档行 20／23）；TD23
        // 文档标「推断；TDVx 等价」（nameSourceNote 附推断标注）；TB1T 为
        // Battery Management Unit（复核修正：不再是 Battery 候选）。
        "TB0T": "Battery",
        "TD23": "Battery Gas Gauge",
        "TB1T": "Battery Management Unit",
        "TB2T": "Battery Proximity",
        // Logic Board（3）：气流传感器（文档行 24–26，精确匹配确认）。
        "TaLP": "Airflow Left",
        "TaRF": "Airflow Right",
        "TaTP": "Airflow Top",
        // Palm Rest（2）：触控板（文档行 27–28）。
        "Ts0P": "Trackpad",
        "Ts1P": "Trackpad Actuator",
        // Power Supply（2）：充电器／电源附近（文档行 29–30）。TCHP 保留键、
        // 改用文档新名（旧名「Memory」移除）。
        "TCHP": "Charger Proximity",
        "TPSP": "Power Supply Proximity",
        // Wireless（1）：无线模块附近（文档行 31）。TW0P 保留键、改用文档
        // 新名（旧名「ApplePMGT」移除）。
        "TW0P": "Wireless Proximity",
        // Hard Drive（1）：SSD（文档行 32，原始浮点逐位吻合 TH0a；旧键 TV11
        // 移除）。文档行 33「SSD (NAND I/O)」为 HID 来源（推断）——App 只读
        // SMC、读不到 HID，不映射、不显示（不造数、不为其造键）。
        "TH0a": "SSD",
        // 风扇矩阵（F<i>Ac 实际转速，F<i>Mn／F<i>Mx 下／上限）。
        // UI-13（D13②）：TG Pro 2.103 现名——F0*→「Left Side」、F1*→
        // 「Right Side」（证据：tgpro-content-2026-12-29.md 风扇区
        // 「Left Side 4951 RPM（min 2317／max 7826）」／「Right Side
        // 5343 RPM（min 2317／max 7826）」，恰两扇，与我们 F0Ac／F1Ac
        // 两键一一对应）。UI-26：本组逐字保留（任务 ui26 §3.3；文档风扇区
        // 已确认 F0=Left、F1=Right）。
        // ⚠️ 左右序（F0=Left、F1=Right）为未验证假设：依据仅为 TG Pro 2.103
        // 主窗口风扇网格恰两扇、与我们 F0Ac／F1Ac 两键一一对应；左右对应
        // 未独立核实。若运行态反馈颠倒，将本组三键与 F1 组三键的名称一行
        // 调换即可；不得当作已验证事实引用。
        "F0Ac": "Left Side", "F0Mn": "Left Side", "F0Mx": "Left Side",
        "F1Ac": "Right Side", "F1Mn": "Right Side", "F1Mx": "Right Side",
    ]

    /// 已命名键 → 分区归属（UI-26：文档 32 温度键→8 分类；fanKeys 不属任何
    /// 温度分区——风扇矩阵另列，风扇键不入本表）。
    private static let zoneByKeyName: [String: ThermalZone] = [
        // CPU（15）：Performance Core 1–10＋Super Core 1–5。
        "Tm04": .cpu, "Tm0G": .cpu, "Tm0R": .cpu, "Tm0a": .cpu, "Tm0j": .cpu,
        "Tm1Q": .cpu, "Tm1c": .cpu, "Tm1o": .cpu, "Tm21": .cpu, "Tm2D": .cpu,
        "Tp04": .cpu, "Tp0G": .cpu, "Tp0R": .cpu, "Tp0a": .cpu, "Tp0j": .cpu,
        // GPU（4）：GPU Region 1–4。
        "Tg08": .gpu, "Tg12": .gpu, "Tg29": .gpu, "Tg3B": .gpu,
        // Battery（4）：Battery／Battery Gas Gauge／Battery Management Unit／
        // Battery Proximity。
        "TB0T": .battery, "TD23": .battery, "TB1T": .battery, "TB2T": .battery,
        // Logic Board（3）：Airflow Left／Right／Top。
        "TaLP": .logicBoard, "TaRF": .logicBoard, "TaTP": .logicBoard,
        // Palm Rest（2）：Trackpad／Trackpad Actuator。
        "Ts0P": .palmRest, "Ts1P": .palmRest,
        // Power Supply（2）：Charger Proximity／Power Supply Proximity。
        "TCHP": .powerSupply, "TPSP": .powerSupply,
        // Wireless（1）：Wireless Proximity。
        "TW0P": .wireless,
        // Hard Drive（1）：SSD。
        "TH0a": .hardDrive,
    ]

    /// 友好名查询：命中返回友好名；未命中返回 nil（未知键优雅回退，不猜名）。
    public static func friendlyName(forKey key: String) -> String? {
        friendlyNames[key]
    }

    /// 是否已命名键（命中权威映射）。
    public static func isNamedKey(_ key: String) -> Bool {
        friendlyNames[key] != nil
    }

    /// 改名传感器名称来源标注（UI-13 D13④起；UI-26 更新）：风扇 F0*／F1* 标注
    /// 「名称来源：TG Pro 2.103（左右序未验证）」——逐字保留（任务 ui26 §3.3；
    /// 左右序未验证声明随行携带，弹窗 help 消费、FanView／CompactThermalPanel
    /// 静态核对）；TD23（Battery Gas Gauge）标注「名称来源：TG Pro（推断）」
    /// （文档标「推断；TDVx 等价」，未决项如实携带）。旧 TV11 标注随键移除
    /// （TV11 不再命名）。其余键返回 nil（文档高置信映射或原始键回退，无需
    /// 来源标注；不猜名）。纯查询，不改数据语义。
    public static func nameSourceNote(forKey key: String) -> String? {
        switch key {
        case "F0Ac", "F0Mn", "F0Mx", "F1Ac", "F1Mn", "F1Mx":
            return "名称来源：TG Pro 2.103（左右序未验证）"
        case "TD23":
            return "名称来源：TG Pro（推断）"
        default:
            return nil
        }
    }

    /// 分区归属：已命名温度传感器按权威映射归入对应分区；未命中映射或风扇键
    /// 返回 nil（不进命名分区；未命中的进未命名簇，风扇键由风扇矩阵展示）。
    public static func zone(forKey key: String) -> ThermalZone? {
        zoneByKeyName[key]
    }

    /// 未命名键簇前缀：键名前 2 字符（大小写敏感；如 Tg／Tp／Tm／TV／TD／TB）。
    /// 键名不足 2 字符时取整键（不猜测、不补造）。
    public static func clusterPrefix(forKey key: String) -> String {
        String(key.prefix(2))
    }

    /// 显示名合成（TG Pro 式）：命中→友好名为主、原始键作次要信息；
    /// 未命中→原始键为主、标「未命名」（不猜名、不造数）。
    public static func displayParts(forKey key: String) -> (primary: String, secondary: String?) {
        if let friendly = friendlyNames[key] {
            return (friendly, key)
        }
        return (key, "未命名")
    }
}