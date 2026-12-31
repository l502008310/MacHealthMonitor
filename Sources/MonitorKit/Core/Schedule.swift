import Foundation

// 单调调度纯函数（任务 mac-health-1B，计划 1B 节）。
// 分组与周期以人工已确认的设计 §3 表为准（主控裁定①）：
// CPU 组（详情 1s／悬浮 2s／菜单 5s）、GPU＋内存组（2s／3s／5s）、
// 负载＋温度＋风扇组（3s／5s／10s）。计划 1B 文字「CPU／GPU 与内存／负载与温度风扇」
// 的分法不采纳，差异记录在任务报告。
// 本文件只含纯函数与枚举，不含时钟、任务或硬件访问；协调器生命周期见 Coordinator.swift。

// MARK: - 调度窗口与分组

/// 调度窗口档位（设计 §3 表的三个可见入口列）。
public enum ScheduleWindow: Int, Sendable, CaseIterable {
    /// 详情可见。
    case detail = 0
    /// 仅悬浮窗。
    case floating = 1
    /// 仅菜单栏。
    case menuBar = 2
}

/// 调度分组（主控裁定①：按设计 §3 表分组）。
public enum ScheduleGroup: Sendable, CaseIterable {
    /// CPU 组：详情 1s／悬浮 2s／菜单 5s。
    case cpu
    /// GPU＋内存组：2s／3s／5s。
    case gpuMemory
    /// 负载＋温度＋风扇组：3s／5s／10s。
    case loadThermalFan
}

/// 功耗模式：标准／节能（周期翻倍，设计 §3）。
public enum PowerMode: Sendable {
    case standard
    case energySaving
}

/// 系统热状态（设计 S5 四级）；仅严重／危急影响调度（设计 §3）。
public enum ThermalLevel: Sendable, CaseIterable {
    /// 正常：不限制。
    case normal
    /// 偏高：不限制（设计 §3 未对偏高设周期限制）。
    case fair
    /// 严重：周期至少 5 秒。
    case severe
    /// 危急：暂停 GPU 增强采集，其余至少 10 秒。
    case critical
}

// MARK: - 代次接受判定（计划 1B 骨架）

/// 代次接受判定：仅当派发代次等于当前代次、且未暂停、未睡眠时接受回调。
/// 旧代次（暂停／睡眠／恢复作废代次）、用户暂停、睡眠三条件各自独立拒绝；
/// 旧回调不得更新新快照（设计 §3.1）。
public func accept(issued: Int, current: Int, paused: Bool, asleep: Bool) -> Bool {
    issued == current && !paused && !asleep
}

// MARK: - 读取结果分类

/// 一次读取结果的分类：协调器据此决定源的重试安排。
public enum ReadOutcome: Sendable {
    /// 至少一个指标有效或采样中：源工作正常，失败计数清零。
    case success
    /// 拒绝访问或不支持：仅在重扫或环境变化后重试，不自动退避重试（设计 §3）。
    case rescanOnly
    /// 其余失败（读取失败、过期或无指标）：按 5、15、60 秒退避。
    case failure
}

// MARK: - Schedule 纯函数

public enum Schedule {

    /// 基础周期表（设计 §3）：分组 × 窗口 → 单调秒。
    public static func basePeriod(group: ScheduleGroup, window: ScheduleWindow) -> Int {
        switch (group, window) {
        case (.cpu, .detail): return 1
        case (.cpu, .floating): return 2
        case (.cpu, .menuBar): return 5
        case (.gpuMemory, .detail): return 2
        case (.gpuMemory, .floating): return 3
        case (.gpuMemory, .menuBar): return 5
        case (.loadThermalFan, .detail): return 3
        case (.loadThermalFan, .floating): return 5
        case (.loadThermalFan, .menuBar): return 10
        }
    }

    /// 多入口同时可见取最快的一档（最小周期），不相加（设计 §3）；无可见入口返回 nil（不派发）。
    public static func basePeriod(group: ScheduleGroup, windows: Set<ScheduleWindow>) -> Int? {
        windows.map { basePeriod(group: group, window: $0) }.min()
    }

    /// 有效周期：基础周期 → 节能翻倍 → 严重至少 5 秒 → 危急非 GPU 增强至少 10 秒（设计 §3）。
    /// - gpuEnhanced 标记该源是否属于「GPU 增强采集」：危急热状态下暂停（返回 nil）。
    /// - 返回 nil 表示暂停派发；协调器不为其安排截止点。
    public static func effectivePeriod(group: ScheduleGroup, windows: Set<ScheduleWindow>,
                                       power: PowerMode, thermal: ThermalLevel,
                                       gpuEnhanced: Bool = false) -> Int? {
        guard let base = basePeriod(group: group, windows: windows) else { return nil }
        var period = power == .energySaving ? base * 2 : base
        switch thermal {
        case .severe:
            period = max(period, 5)
        case .critical:
            if gpuEnhanced { return nil }
            period = max(period, 10)
        case .normal, .fair:
            break
        }
        return period
    }

    /// 失败退避：第 1、2、3 次及以上分别为 5、15、60 秒，且不快于当前有效周期
    /// （设计 §3 原文「单源失败按 5、15、60 秒退避且不快于当前周期」；「当前周期」指
    /// 当前有效周期：多窗口取最短 → 节能翻倍 → 严重至少 5 秒 → 危急非 GPU 增强至少 10 秒
    /// 之后的值，见 effectivePeriod）。
    /// failureCount 非正时不安排退避（返回当前有效周期）。
    public static func failureBackoff(failureCount: Int, currentPeriod: Int) -> Int {
        guard failureCount > 0 else { return currentPeriod }
        let step: Int
        switch failureCount {
        case 1: step = 5
        case 2: step = 15
        default: step = 60
        }
        return max(step, currentPeriod)
    }

    /// 读取结果分类：驱动协调器的重试安排。
    /// - 至少一个指标 .valid 或 .sampling：源工作正常（.success）。
    /// - 否则含 .accessDenied 或 .unsupported：仅重扫或环境变化后重试（.rescanOnly）。
    /// - 其余（全为失败态或空列表）：按退避序列重试（.failure）。
    public static func classifyRead(_ metrics: [Metric]) -> ReadOutcome {
        let alive = metrics.contains { $0.state == .valid || $0.state == .sampling }
        if alive { return .success }
        let deniedOrUnsupported = metrics.contains { $0.state == .accessDenied || $0.state == .unsupported }
        if deniedOrUnsupported { return .rescanOnly }
        return .failure
    }
}
