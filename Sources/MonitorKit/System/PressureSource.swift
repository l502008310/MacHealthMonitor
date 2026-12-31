import Foundation
import Dispatch

// 内存压力与系统热状态（任务 mac-health-2B，设计 S5）。
// 内存压力只使用 DispatchSource 内存压力事件的已知状态；首次未知保持 nil，不按内存使用率推断。
// 热状态读取 ProcessInfo.thermalState 并订阅变化，关闭时取消压力源并注销通知观察者。

/// 内存压力事件状态；数值仅作为 Metric.value 的稳定状态码，展示使用 text 或 read() 的 unit 说明。
public enum MemoryPressureLevel: Int, Sendable, CaseIterable {
    case normal = 0
    case warning = 1
    case critical = 2

    public var text: String {
        switch self {
        case .normal: return "正常"
        case .warning: return "偏高"
        case .critical: return "严重"
        }
    }
}

public final class PressureSource: Collector, @unchecked Sendable {
    private let lock = NSLock()
    private let notificationCenter: NotificationCenter
    private let thermalProvider: @Sendable () -> ProcessInfo.ThermalState
    private let queue: DispatchQueue
    private var pressureSource: DispatchSourceMemoryPressure?
    private var thermalObserver: NSObjectProtocol?
    private var pressureLevel: MemoryPressureLevel?
    private var thermalStateLevel: ThermalLevel?
    private var closed = false

    /// - Parameters:
    ///   - notificationCenter: 默认系统通知中心；测试可注入独立中心。
    ///   - thermalProvider: 默认读取 ProcessInfo.processInfo.thermalState；测试可注入可控状态。
    public init(
        notificationCenter: NotificationCenter = .default,
        thermalProvider: @escaping @Sendable () -> ProcessInfo.ThermalState = {
            ProcessInfo.processInfo.thermalState
        }
    ) {
        self.notificationCenter = notificationCenter
        self.thermalProvider = thermalProvider
        self.queue = DispatchQueue(label: "MonitorKit.PressureSource")
        self.pressureLevel = nil
        self.thermalStateLevel = PressureSource.mapThermalState(thermalProvider())
        self.start()
    }

    deinit {
        stop()
    }

    private func start() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical], queue: queue)
        // 闭包弱引用 self，避免 source → handler → self 的强引用环；旧样本不保留。
        source.setEventHandler { [weak self] in
            self?.refreshPressureFromSource()
        }
        let observer = notificationCenter.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.refreshThermal()
        }

        lock.lock()
        if closed {
            lock.unlock()
            source.cancel()
            notificationCenter.removeObserver(observer)
            return
        }
        pressureSource = source
        thermalObserver = observer
        lock.unlock()
        source.activate()
    }

    private func refreshPressureFromSource() {
        lock.lock()
        guard !closed, let source = pressureSource else {
            lock.unlock()
            return
        }
        let event = source.data
        lock.unlock()
        applyPressureEvent(event)
    }

    private func refreshThermal() {
        let state = thermalProvider()
        guard let level = PressureSource.mapThermalState(state) else { return }
        lock.lock()
        if !closed { thermalStateLevel = level }
        lock.unlock()
    }

    /// 事件到压力等级的纯映射；critical 优先于 warning，warning 优先于 normal。
    static func mapPressureEvent(
        _ event: DispatchSource.MemoryPressureEvent
    ) -> MemoryPressureLevel? {
        if event.contains(.critical) { return .critical }
        if event.contains(.warning) { return .warning }
        if event.contains(.normal) { return .normal }
        return nil
    }

    /// 测试与事件处理共用：仅更新已知状态，空事件或关闭后不更新。
    func handlePressureEvent(_ event: DispatchSource.MemoryPressureEvent) {
        guard let level = PressureSource.mapPressureEvent(event) else { return }
        applyPressureEvent(level)
    }

    private func applyPressureEvent(_ event: DispatchSource.MemoryPressureEvent) {
        guard let level = PressureSource.mapPressureEvent(event) else { return }
        applyPressureEvent(level)
    }

    private func applyPressureEvent(_ level: MemoryPressureLevel) {
        lock.lock()
        if !closed { pressureLevel = level }
        lock.unlock()
    }

    static func mapThermalState(_ state: ProcessInfo.ThermalState) -> ThermalLevel? {
        switch state {
        case .nominal: return .normal
        case .fair: return .fair
        case .serious: return .severe
        case .critical: return .critical
        @unknown default: return nil
        }
    }

    static func text(for level: ThermalLevel) -> String {
        switch level {
        case .normal: return "正常"
        case .fair: return "偏高"
        case .severe: return "严重"
        case .critical: return "危急"
        }
    }

    public static func thermalText(for state: ProcessInfo.ThermalState) -> String? {
        guard let level = mapThermalState(state) else { return nil }
        return text(for: level)
    }

    public var memoryPressureLevel: MemoryPressureLevel? {
        lock.lock()
        defer { lock.unlock() }
        return pressureLevel
    }

    public var memoryPressureText: String? {
        memoryPressureLevel?.text
    }

    public var thermalLevel: ThermalLevel? {
        lock.lock()
        defer { lock.unlock() }
        return thermalStateLevel
    }

    public var thermalText: String? {
        thermalLevel.map { PressureSource.text(for: $0) }
    }

    public var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    public func read() async -> [Metric] {
        let snapshot = snapshotForRead()
        let pressure = snapshot.pressure
        let thermal = snapshot.thermal
        let isClosed = snapshot.closed

        let pressureUnit = "状态码（0 正常／1 偏高／2 严重）"
        let thermalUnit = "状态码（0 正常／1 偏高／2 严重／3 危急）"

        let pressureMetric: Metric
        if isClosed {
            pressureMetric = Metric(
                id: .memoryPressure, value: nil, unit: pressureUnit, scope: .system,
                source: "DispatchSource 内存压力事件（采集器已关闭）",
                trustedSource: false, quality: .measured, state: .paused)
        } else if let pressure {
            pressureMetric = Metric(
                id: .memoryPressure, value: Double(pressure.rawValue), unit: pressureUnit,
                scope: .system,
                source: "DispatchSource 内存压力事件（已知状态：\(pressure.text)；首次未知不按使用率推断）",
                trustedSource: true, quality: .measured, state: .valid)
        } else {
            pressureMetric = Metric(
                id: .memoryPressure, value: nil, unit: pressureUnit, scope: .system,
                source: "DispatchSource 内存压力事件（首次未知；不按使用率推断）",
                trustedSource: false, quality: .measured, state: .sampling)
        }

        let thermalMetric: Metric
        if isClosed {
            thermalMetric = Metric(
                id: .thermalState, value: nil, unit: thermalUnit, scope: .system,
                source: "ProcessInfo.thermalState（采集器已关闭）",
                trustedSource: false, quality: .measured, state: .paused)
        } else if let thermal {
            thermalMetric = Metric(
                id: .thermalState, value: Double(thermalCode(thermal)), unit: thermalUnit,
                scope: .system,
                source: "ProcessInfo.thermalState（订阅变化：\(PressureSource.text(for: thermal))）",
                trustedSource: true, quality: .measured, state: .valid)
        } else {
            thermalMetric = Metric(
                id: .thermalState, value: nil, unit: thermalUnit, scope: .system,
                source: "ProcessInfo.thermalState（未知）",
                trustedSource: false, quality: .measured, state: .sampling)
        }

        return [pressureMetric, thermalMetric]
    }

    private func thermalCode(_ level: ThermalLevel) -> Int {
        switch level {
        case .normal: return 0
        case .fair: return 1
        case .severe: return 2
        case .critical: return 3
        }
    }

    public func close() async {
        stop()
    }

    // 同步锁辅助：避免在 async 上下文直接调用 NSLock（Swift 6 语言模式为错误）。
    private func snapshotForRead() -> (pressure: MemoryPressureLevel?, thermal: ThermalLevel?, closed: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (pressureLevel, thermalStateLevel, closed)
    }

    private func stop() {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        let source = pressureSource
        pressureSource = nil
        let observer = thermalObserver
        thermalObserver = nil
        lock.unlock()

        source?.cancel()
        if let observer {
            notificationCenter.removeObserver(observer)
        }
    }
}
