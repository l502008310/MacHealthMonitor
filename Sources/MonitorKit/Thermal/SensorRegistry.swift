import Foundation

// 传感器注册表与分组（任务 mac-health-3A，计划 3A 节；设计 H1–H2）。
// 分组固定为 CPU、GPU、电池、存储、供电、散热区域、无线及其他；无来源不生成部件，
// 空分组不输出；同一物理点多来源择一，别名不重复参与统计；收藏失联保留名称并注明不可读，
// 失联收藏不进入采样键列表（不再保留采样任务）。

public extension MetricID {
    /// 稳定标识：由设备、来源及原始键组成，不用行号（设计 §2.3）。
    static func smcSensor(device: String, source: String, key: String) -> MetricID {
        MetricID(rawValue: "smc.\(device).\(source).\(key)")
    }
}

/// H1 温度分组。顺序即界面折叠顺序；没有来源的分组不生成。
public enum SensorGroup: String, CaseIterable, Sendable, Equatable {
    case cpu = "CPU"
    case gpu = "GPU"
    case battery = "电池"
    case storage = "存储"
    case power = "供电"
    case cooling = "散热区域"
    case wireless = "无线"
    case other = "其他"
}

public enum SensorKind: String, Sendable, Equatable {
    case temperature
    case fanActual
    case fanMinimum
    case fanMaximum
    case fanCount
}

/// 注册表条目。source/device/displayName 为空或长度非正时视为无效，不生成部件。
public struct SensorDescriptor: Equatable, Sendable {
    public let key: String
    public let dataType: String
    public let dataSize: Int
    public let unit: SMCUnit
    public let kind: SensorKind
    public let group: SensorGroup
    public let physicalPoint: String
    public let device: String
    public let source: String
    public let displayName: String
    /// 同一物理点多来源时取优先级数值更小者；再按设备/来源/键字典序决定，保证确定性。
    public let sourcePriority: Int

    public init(key: String, dataType: String, dataSize: Int, unit: SMCUnit,
                kind: SensorKind, group: SensorGroup, physicalPoint: String,
                device: String, source: String, displayName: String,
                sourcePriority: Int = 0) {
        self.key = key
        self.dataType = dataType
        self.dataSize = dataSize
        self.unit = unit
        self.kind = kind
        self.group = group
        self.physicalPoint = physicalPoint
        self.device = device
        self.source = source
        self.displayName = displayName
        self.sourcePriority = sourcePriority
    }

    public var metricID: MetricID {
        .smcSensor(device: device, source: source, key: key)
    }

    public var isValid: Bool {
        !key.isEmpty && !device.isEmpty && !source.isEmpty
            && !displayName.isEmpty && dataSize > 0
    }
}

public extension SensorDescriptor {
    /// 从 SMC 发现结果生成条目。键→部件映射未核实：温度一律归「其他」，
    /// 不猜核号/部件名；显示名用原始键；风扇条目归散热区域。
    static func from(discovered: SMCDiscoveredKey,
                     device: String = "AppleSMC",
                     source: String = "SMC") -> SensorDescriptor {
        let group: SensorGroup = discovered.role == .temperature ? .other : .cooling
        return SensorDescriptor(
            key: discovered.key,
            dataType: discovered.metadata.dataType,
            dataSize: discovered.metadata.dataSize,
            unit: discovered.role.unit,
            kind: discovered.role.kind,
            group: group,
            physicalPoint: smcPhysicalPoint(for: discovered.key, role: discovered.role),
            device: device,
            source: source,
            displayName: discovered.key,
            sourcePriority: 0)
    }
}

public struct SensorGrouping: Equatable, Sendable {
    public let group: SensorGroup
    public let sensors: [SensorDescriptor]
}

/// 收藏状态：失联时保留名称并注明不可读；可读时仍用登记的名称。
public struct FavoriteSensorStatus: Equatable, Sendable {
    public let metricID: MetricID
    public let name: String
    public let unit: SMCUnit
    public let readable: Bool
    public let source: String
}

/// 传感器注册表。所有方法内部加锁，可在采集器与测试中共享。
public final class SensorRegistry: @unchecked Sendable {
    private struct FavoriteRecord {
        let metricID: MetricID
        let name: String
        let unit: SMCUnit
    }

    private let lock = NSLock()
    private var activeSensors: [SensorDescriptor] = []
    private var aliasSensors: [SensorDescriptor] = []
    private var favorites: [String: FavoriteRecord] = [:]

    public init() {}

    /// 以新发现表替换旧表。无效条目（无来源/无设备/无名称/无键/长度非正）不生成部件；
    /// 同一稳定标识只留一条；同一物理点按 sourcePriority、设备、来源、键择一，其余记为别名。
    public func replace(with descriptors: [SensorDescriptor]) {
        withLock {
            var uniqueByID: [String: SensorDescriptor] = [:]
            var order: [String] = []
            for descriptor in descriptors where descriptor.isValid {
                let id = descriptor.metricID.rawValue
                if uniqueByID[id] == nil {
                    uniqueByID[id] = descriptor
                    order.append(id)
                }
            }
            var chosenByPoint: [String: SensorDescriptor] = [:]
            for id in order {
                guard let descriptor = uniqueByID[id] else { continue }
                if let existing = chosenByPoint[descriptor.physicalPoint] {
                    if isPreferred(descriptor, over: existing) {
                        chosenByPoint[descriptor.physicalPoint] = descriptor
                    }
                } else {
                    chosenByPoint[descriptor.physicalPoint] = descriptor
                }
            }
            let chosenIDs = Set(chosenByPoint.values.map { $0.metricID.rawValue })
            let all = order.compactMap { uniqueByID[$0] }
            activeSensors = all.filter { chosenIDs.contains($0.metricID.rawValue) }
            aliasSensors = all.filter { !chosenIDs.contains($0.metricID.rawValue) }
        }
    }

    /// 登记收藏。失联后名称与单位保留在记录中，供界面注明不可读。
    public func registerFavorite(_ descriptor: SensorDescriptor) {
        registerFavorite(metricID: descriptor.metricID,
                         name: descriptor.displayName, unit: descriptor.unit)
    }

    public func registerFavorite(metricID: MetricID, name: String, unit: SMCUnit) {
        withLock {
            favorites[metricID.rawValue] = FavoriteRecord(metricID: metricID, name: name, unit: unit)
        }
    }

    /// 取消收藏（任务 mac-health-4A 收藏闭环补完，主控裁定）：从收藏中移除，
    /// 后续 favoriteStatuses／lostFavorites 不再保留该名称。复用既有 NSLock
    /// （与登记／失联查询同一把锁），确保「主线程写＋采集线程读」场景的线程安全；
    /// 登记与失联的行为逻辑不变（纯增接口）。
    public func removeFavorite(metricID: MetricID) {
        withLock {
            _ = favorites.removeValue(forKey: metricID.rawValue)
        }
    }

    /// 当前有效传感器（已去重，保持发现顺序）。
    public var sensors: [SensorDescriptor] {
        withLock { activeSensors }
    }

    /// 被同一物理点去重掉的别名来源，仅作诊断，不参与采样与统计。
    public var aliasSources: [SensorDescriptor] {
        withLock { aliasSensors }
    }

    /// 当前采样键（去重后的有效传感器；失联收藏不在其中，故不再保留采样任务）。
    public var samplingKeys: [String] {
        withLock {
            var seen = Set<String>()
            var keys: [String] = []
            for descriptor in activeSensors where seen.insert(descriptor.key).inserted {
                keys.append(descriptor.key)
            }
            return keys
        }
    }

    /// 只输出有来源的分组，顺序按 SensorGroup.allCases；空分组不生成部件。
    public var groupings: [SensorGrouping] {
        withLock {
            SensorGroup.allCases.compactMap { group in
                let sensors = activeSensors.filter { $0.group == group }
                return sensors.isEmpty ? nil : SensorGrouping(group: group, sensors: sensors)
            }
        }
    }

    /// 收藏状态（按稳定标识排序）。readable=false 即失联不可读，名称保留。
    public var favoriteStatuses: [FavoriteSensorStatus] {
        withLock {
            let activeIDs = Set(activeSensors.map { $0.metricID.rawValue })
            return favorites.values
                .sorted { $0.metricID.rawValue < $1.metricID.rawValue }
                .map { record in
                    let readable = activeIDs.contains(record.metricID.rawValue)
                    return FavoriteSensorStatus(
                        metricID: record.metricID,
                        name: record.name,
                        unit: record.unit,
                        readable: readable,
                        source: readable ? "SMC（收藏可读）" : "SMC（收藏失联，不可读）")
                }
        }
    }

    public var lostFavorites: [FavoriteSensorStatus] {
        favoriteStatuses.filter { !$0.readable }
    }

    private func isPreferred(_ candidate: SensorDescriptor, over current: SensorDescriptor) -> Bool {
        if candidate.sourcePriority != current.sourcePriority {
            return candidate.sourcePriority < current.sourcePriority
        }
        if candidate.device != current.device { return candidate.device < current.device }
        if candidate.source != current.source { return candidate.source < current.source }
        return candidate.key < current.key
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
