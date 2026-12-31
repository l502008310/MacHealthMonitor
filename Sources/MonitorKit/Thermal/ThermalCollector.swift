import Foundation

// 温度与风扇采集器（任务 mac-health-3A，计划 3A 节；设计 H1–H3 的采集层）。
// 实现 1B Collector（read/close），输出稳定标识的 Metric。温度与风扇共用 SMCSession；
// 发现只在首次读取（启动）或显式 rescan（唤醒、设备变化、主动重扫由应用层触发）时发生。
// 当前最高温只统计有效、未过期、非范围异常且按物理点去重后的读数。
// 风扇逐台分别读取实际值与硬件上下限；零转速、读取失败、明确无风扇、未能探测四态分离。

public extension MetricID {
    static let thermalPeak = MetricID(rawValue: "thermal.peak")
    static let fanPresence = MetricID(rawValue: "fan.presence")
    static let thermalDiscovery = MetricID(rawValue: "thermal.discovery")
}

/// 当前最高温结果。
public struct ThermalPeak: Equatable, Sendable {
    public let value: Double
    public let metricID: MetricID
    public let physicalPoint: String

    public init(value: Double, metricID: MetricID, physicalPoint: String) {
        self.value = value
        self.metricID = metricID
        self.physicalPoint = physicalPoint
    }
}

/// 参与最高温统计的样本（采集器内部与纯函数测试共用）。
public struct ThermalPointSample: Equatable, Sendable {
    public let metricID: MetricID
    public let physicalPoint: String
    public let value: Double?
    public let unit: String?
    public let state: MetricState
    public let lastSuccessAt: Int?
    public let sourcePriority: Int
    public let isRangeAnomaly: Bool

    public init(metricID: MetricID, physicalPoint: String, value: Double?, unit: String?,
                state: MetricState, lastSuccessAt: Int?, sourcePriority: Int,
                isRangeAnomaly: Bool) {
        self.metricID = metricID
        self.physicalPoint = physicalPoint
        self.value = value
        self.unit = unit
        self.state = state
        self.lastSuccessAt = lastSuccessAt
        self.sourcePriority = sourcePriority
        self.isRangeAnomaly = isRangeAnomaly
    }
}

/// 当前最高温：只统计 state=.valid、值有限、单位 °C、非范围异常、最近成功时间已知且
/// 未超过当前周期三倍（isExpired 为 false）的点；同一物理点按来源优先级择一，别名不重复计数。
public func peakTemperature(_ samples: [ThermalPointSample], now: Int,
                            periodSeconds: Int) -> ThermalPeak? {
    var chosenByPoint: [String: ThermalPointSample] = [:]
    for sample in samples {
        guard sample.state == .valid,
              let value = sample.value, value.isFinite,
              sample.unit == "°C",
              !sample.isRangeAnomaly,
              let lastSuccessAt = sample.lastSuccessAt,
              !isExpired(lastSuccessAt: lastSuccessAt, now: now, periodSeconds: periodSeconds) else {
            continue
        }
        if let existing = chosenByPoint[sample.physicalPoint] {
            if sample.sourcePriority < existing.sourcePriority
                || (sample.sourcePriority == existing.sourcePriority
                    && sample.metricID.rawValue < existing.metricID.rawValue) {
                chosenByPoint[sample.physicalPoint] = sample
            }
        } else {
            chosenByPoint[sample.physicalPoint] = sample
        }
    }
    var best: ThermalPointSample?
    var bestValue: Double = -.infinity
    for sample in chosenByPoint.values {
        guard let value = sample.value else { continue }
        if value > bestValue
            || (value == bestValue
                && (best?.metricID.rawValue ?? "") > sample.metricID.rawValue) {
            best = sample
            bestValue = value
        }
    }
    guard let best, let value = best.value else { return nil }
    return ThermalPeak(value: value, metricID: best.metricID,
                       physicalPoint: best.physicalPoint)
}

/// 风扇硬件上下限是否可信：两端均存在、有限、非负且下限不大于上限。
/// 上下限缺失或不可信时不影响当前转速；不画占比条由调用方据此判断。
public func fanBoundsTrustworthy(minimum: Double?, maximum: Double?) -> Bool {
    guard let minimum, let maximum else { return false }
    return minimum.isFinite && maximum.isFinite
        && minimum >= 0 && maximum >= 0 && minimum <= maximum
}

public final class ThermalCollector: Collector, @unchecked Sendable {
    private let lock = NSLock()
    private let session: SMCSession
    public let registry: SensorRegistry
    private let periodSeconds: Int
    private let now: @Sendable () -> Int
    private var closed = false
    private var needsDiscovery = true
    private var lastSuccess: [MetricID: Int] = [:]
    private var lastDiscoveryFailure: SMCFailure?
    private var lastDiscoveryRejections: [SMCRejectedKey] = []

    /// periodSeconds 用于过期判定（超过周期三倍未更新即过期）；now 可注入单调秒。
    public init(session: SMCSession = SMCSession(),
                registry: SensorRegistry = SensorRegistry(),
                periodSeconds: Int = 3,
                now: @escaping @Sendable () -> Int = {
                    Int(ProcessInfo.processInfo.systemUptime)
                }) {
        self.session = session
        self.registry = registry
        self.periodSeconds = periodSeconds
        self.now = now
    }

    /// 请求重扫：下一次读取时枚举并以新表替换旧表。由启动、唤醒、设备变化或主动重扫触发。
    public func rescan() {
        withLock {
            guard !closed else { return }
            needsDiscovery = true
            lastDiscoveryFailure = nil
            lastDiscoveryRejections = []
        }
    }

    public func read() async -> [Metric] {
        performRead()
    }

    public func close() async {
        withLock {
            guard !closed else { return }
            closed = true
            needsDiscovery = false
            lastSuccess.removeAll()
            session.close()
        }
    }

    // MARK: - 同步读取实现（锁内完成，避免 async 上下文直接使用 NSLock）

    private func performRead() -> [Metric] {
        withLock {
            if closed { return closedMetrics() }
            if needsDiscovery {
                performDiscovery()
                needsDiscovery = false
            }
            let nowSecond = now()
            var metrics: [Metric] = []
            if let failure = lastDiscoveryFailure {
                metrics.append(Metric(
                    id: .thermalDiscovery, value: nil, unit: nil, scope: .system,
                    source: "SMC 发现失败：\(failure.message)", trustedSource: false,
                    sampledAt: nowSecond, lastSuccessAt: nil, quality: .measured,
                    state: metricState(for: failure)))
            }
            let sensors = registry.sensors
            if lastDiscoveryFailure == nil, sensors.isEmpty,
               let rejected = lastDiscoveryRejections.first(where: { $0.failure != nil }),
               let failure = rejected.failure {
                metrics.append(Metric(
                    id: .thermalDiscovery, value: nil, unit: nil, scope: .system,
                    source: "SMC 候选键元数据被拒绝：\(failure.message)",
                    trustedSource: false, sampledAt: nowSecond, lastSuccessAt: nil,
                    quality: .measured, state: metricState(for: failure)))
            }
            let sensorsByKey = Dictionary(sensors.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            var samples: [ThermalPointSample] = []

            for sensor in sensors where sensor.kind == .temperature {
                let result = session.read(sensor.key)
                let id = sensor.metricID
                switch result {
                case .success(let reading):
                    let anomaly = reading.rangeAnomaly
                    let state: MetricState = anomaly ? .readFailure : .valid
                    if !anomaly { lastSuccess[id] = nowSecond }
                    let source: String
                    if anomaly {
                        source = "SMC:\(sensor.key)（候选：键→部件映射与 °C 口径未独立核实）；范围异常（候选启发式 \(ReadOnlyProbe.smcTemperatureRange.lowerBound)...\(ReadOnlyProbe.smcTemperatureRange.upperBound)°C），保留原值但不参与当前最高温"
                    } else {
                        source = "SMC:\(sensor.key)（候选：键→部件映射与 °C 口径未独立核实）"
                    }
                    metrics.append(Metric(
                        id: id, value: reading.value, unit: "°C", scope: .device,
                        source: source, trustedSource: false, sampledAt: nowSecond,
                        lastSuccessAt: anomaly ? nil : nowSecond, quality: .measured,
                        state: state))
                    samples.append(ThermalPointSample(
                        metricID: id, physicalPoint: sensor.physicalPoint,
                        value: reading.value, unit: "°C", state: state,
                        lastSuccessAt: lastSuccess[id], sourcePriority: sensor.sourcePriority,
                        isRangeAnomaly: anomaly))
                case .failure(let failure):
                    metrics.append(Metric(
                        id: id, value: nil, unit: "°C", scope: .device,
                        source: "SMC:\(sensor.key)（候选）读取失败：\(failure.message)",
                        trustedSource: false, sampledAt: nowSecond,
                        lastSuccessAt: lastSuccess[id], quality: .measured,
                        state: metricState(for: failure)))
                    samples.append(ThermalPointSample(
                        metricID: id, physicalPoint: sensor.physicalPoint,
                        value: nil, unit: "°C", state: metricState(for: failure),
                        lastSuccessAt: lastSuccess[id], sourcePriority: sensor.sourcePriority,
                        isRangeAnomaly: false))
                }
            }

            if !samples.isEmpty {
                if let peak = peakTemperature(samples, now: nowSecond,
                                              periodSeconds: periodSeconds) {
                    let winningKey = sensors.first(where: { $0.metricID == peak.metricID })?.key
                        ?? peak.metricID.rawValue
                    metrics.append(Metric(
                        id: .thermalPeak, value: peak.value, unit: "°C", scope: .system,
                        source: "SMC:\(winningKey)（候选最高温；键→部件映射未独立核实）",
                        trustedSource: false, sampledAt: nowSecond,
                        lastSuccessAt: nowSecond, quality: .measured, state: .valid))
                } else {
                    metrics.append(Metric(
                        id: .thermalPeak, value: nil, unit: "°C", scope: .system,
                        source: "SMC（当前无有效且未过期的温度点）",
                        trustedSource: false, sampledAt: nowSecond,
                        lastSuccessAt: nil, quality: .measured, state: .readFailure))
                }
            }

            // 风扇：数量由 FNum 独立给出；0 是明确无风扇，FNum 缺失/失败是未能探测。
            let fanCountSensor = sensors.first { $0.kind == .fanCount }
            let presence: Metric
            var fanCount: Int?
            if let fanCountSensor {
                switch session.read(fanCountSensor.key) {
                case .success(let reading):
                    let count = Int(reading.value)
                    fanCount = count
                    if count == 0 {
                        presence = Metric(
                            id: .fanPresence, value: 0, unit: "台", scope: .system,
                            source: "SMC:FNum=0（明确无风扇的独立证据）",
                            trustedSource: false, sampledAt: nowSecond,
                            lastSuccessAt: nowSecond, quality: .measured, state: .valid)
                    } else {
                        presence = Metric(
                            id: .fanPresence, value: Double(count), unit: "台", scope: .system,
                            source: "SMC:FNum=\(count)（候选：风扇数量口径未独立核实）",
                            trustedSource: false, sampledAt: nowSecond,
                            lastSuccessAt: nowSecond, quality: .measured, state: .valid)
                    }
                case .failure(let failure):
                    presence = Metric(
                        id: .fanPresence, value: nil, unit: "台", scope: .system,
                        source: "SMC:FNum 读取失败：\(failure.message)，未能探测风扇（不等同明确无风扇）",
                        trustedSource: false, sampledAt: nowSecond,
                        lastSuccessAt: nil, quality: .measured,
                        state: metricState(for: failure))
                }
            } else {
                presence = Metric(
                    id: .fanPresence, value: nil, unit: "台", scope: .system,
                    source: "SMC:未发现 FNum，无法证明无风扇，未能探测",
                    trustedSource: false, sampledAt: nowSecond,
                    lastSuccessAt: nil, quality: .measured, state: .unsupported)
            }
            metrics.append(presence)

            if let fanCount {
                if fanCount > 0 {
                    appendFanMetrics(indices: Array(0..<fanCount), sensorsByKey: sensorsByKey,
                                     now: nowSecond, metrics: &metrics)
                }
            } else {
                let discoveredIndices = Set(sensors.compactMap { fanIndex(for: $0.key) }).sorted()
                if !discoveredIndices.isEmpty {
                    appendFanMetrics(indices: discoveredIndices, sensorsByKey: sensorsByKey,
                                     now: nowSecond, metrics: &metrics)
                }
            }

            // 失联收藏保留名称并注明不可读，但不发采样请求。
            for favorite in registry.lostFavorites {
                metrics.append(Metric(
                    id: favorite.metricID, value: nil, unit: favorite.unit.rawValue,
                    scope: .device,
                    source: "SMC（收藏失联，不可读；名称：\(favorite.name)）",
                    trustedSource: false, sampledAt: nowSecond,
                    lastSuccessAt: nil, quality: .measured, state: .readFailure))
            }
            return metrics
        }
    }

    private func performDiscovery() {
        switch session.discover() {
        case .success(let discovery):
            let descriptors = discovery.keys.map { SensorDescriptor.from(discovered: $0) }
            registry.replace(with: descriptors)
            lastDiscoveryFailure = nil
            lastDiscoveryRejections = discovery.rejectedKeys
            let activeIDs = Set(registry.sensors.map { $0.metricID.rawValue })
            lastSuccess = lastSuccess.filter { activeIDs.contains($0.key.rawValue) }
        case .failure(let failure):
            registry.replace(with: [])
            lastDiscoveryFailure = failure
            lastDiscoveryRejections = []
            lastSuccess.removeAll()
        }
    }

    private func appendFanMetrics(indices: [Int], sensorsByKey: [String: SensorDescriptor],
                                  now: Int, metrics: inout [Metric]) {
        for index in indices {
            let actualKey = "F\(index)Ac"
            let minimumKey = "F\(index)Mn"
            let maximumKey = "F\(index)Mx"
            let actual = readFanMetric(
                key: actualKey, sensor: sensorsByKey[actualKey], now: now,
                note: "候选：RPM 单位与物理风扇映射未独立核实")
            metrics.append(actual.metric)
            var minimum = readFanMetric(
                key: minimumKey, sensor: sensorsByKey[minimumKey], now: now,
                note: "候选：硬件下限口径未独立核实")
            var maximum = readFanMetric(
                key: maximumKey, sensor: sensorsByKey[maximumKey], now: now,
                note: "候选：硬件上限口径未独立核实")
            if let minimumValue = minimum.value, let maximumValue = maximum.value,
               !fanBoundsTrustworthy(minimum: minimumValue, maximum: maximumValue) {
                minimum.metric.state = .readFailure
                maximum.metric.state = .readFailure
                minimum.metric.source += "；硬件上下限不可信（min > max），不画占比条"
                maximum.metric.source += "；硬件上下限不可信（min > max），不画占比条"
            }
            metrics.append(minimum.metric)
            metrics.append(maximum.metric)
        }
    }

    private func readFanMetric(key: String, sensor: SensorDescriptor?, now: Int,
                               note: String) -> (metric: Metric, value: Double?) {
        let id = MetricID.smcSensor(device: "AppleSMC", source: "SMC", key: key)
        guard let sensor else {
            return (Metric(
                id: id, value: nil, unit: "RPM", scope: .device,
                source: "SMC:\(key) 未发现（缺失，不影响其他读数）",
                trustedSource: false, sampledAt: now, lastSuccessAt: nil,
                quality: .measured, state: .unsupported), nil)
        }
        switch session.read(sensor.key) {
        case .success(let reading):
            return (Metric(
                id: id, value: reading.value, unit: "RPM", scope: .device,
                source: "SMC:\(key)（\(note)）", trustedSource: false,
                sampledAt: now, lastSuccessAt: now, quality: .measured,
                state: .valid), reading.value)
        case .failure(let failure):
            return (Metric(
                id: id, value: nil, unit: "RPM", scope: .device,
                source: "SMC:\(key)（\(note)）读取失败：\(failure.message)",
                trustedSource: false, sampledAt: now, lastSuccessAt: nil,
                quality: .measured, state: metricState(for: failure)), nil)
        }
    }

    private func closedMetrics() -> [Metric] {
        let nowSecond = now()
        return registry.sensors.map { sensor in
            Metric(
                id: sensor.metricID, value: nil, unit: sensor.unit.rawValue,
                scope: .device, source: "SMC（采集器已关闭）",
                trustedSource: false, sampledAt: nowSecond, lastSuccessAt: nil,
                quality: .measured, state: .readFailure)
        }
    }

    private func fanIndex(for key: String) -> Int? {
        guard let role = smcKeyRole(for: key, dataType: "flt") else { return nil }
        switch role {
        case .fanActual(let index), .fanMinimum(let index), .fanMaximum(let index):
            return index
        case .temperature, .fanCount:
            return nil
        }
    }

    private func metricState(for failure: SMCFailure) -> MetricState {
        switch failure {
        case .permissionDenied:
            return .accessDenied
        case .unsupported, .unknownUnit, .typeMismatch:
            return .unsupported
        case .closed, .notDiscovered, .metadataFailed, .lengthMismatch,
             .truncatedPayload, .nonFinite, .invalidValue, .keyUnavailable,
             .smcError, .callFailed:
            return .readFailure
        }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
