import Foundation

/// Reads chip temperatures and fans from the SMC. Read-only.
///
/// The first `read` enumerates the SMC's key names once and keeps the float `T*` keys; later
/// reads fetch only the classified CPU/GPU/battery keys (for a model without a table, the
/// die-sensor candidates and battery keys), or every temperature key when the caller wants the
/// full sensor list (Raw Data). Discovery is retried on later reads
/// until it succeeds, so an SMC that was unavailable at launch does not leave it empty for good.
final class ThermalReader {
    /// Readings outside this range are dead or placeholder sensors.
    nonisolated static let validRange = 1.0 ... 130.0

    private let smc: SMCSource
    private let model: String
    private var temperatureKeys: [String]?
    /// The keys a read without the sensor list fetches.
    private var chipKeys: [String] = []
    private var fanCount: Int?

    init(smc: SMCSource = SMC.shared, model: String = ThermalReader.hardwareModel()) {
        self.smc = smc
        self.model = model
    }

    func read(includeSensors: Bool) -> ThermalSnapshot {
        let all = discoverKeys()
        let keys = includeSensors ? all : chipKeys
        var values: [String: Double] = [:]
        for key in keys { values[key] = smc.value(key) }

        var fanValues: [String: Double] = [:]
        let fanCount = fanCount ?? 0
        for index in 0 ..< fanCount {
            for suffix in ["Ac", "Tg", "Mn", "Mx", "md"] {
                let key = "F\(index)\(suffix)"
                fanValues[key] = smc.value(key)
            }
        }

        var snapshot = Self.classify(values, model: model, fanCount: fanCount, fanValues: fanValues)
        if !includeSensors { snapshot.sensors = [] }
        return snapshot
    }

    /// The chip average alone, for the helper's overheat guard. Nil without reading anything
    /// on a model without a sensor table, where there is no chip average.
    func chipTemperature() -> Double? {
        guard SensorTable.isKnown(model: model) else { return nil }
        return read(includeSensors: false).chipTemperature
    }

    /// Caches the key list and fan count only once each has been read successfully.
    private func discoverKeys() -> [String] {
        if temperatureKeys == nil {
            let keys = smc.allKeys().filter { $0.hasPrefix("T") && smc.rawValue($0)?.type == "flt " }
            if !keys.isEmpty {
                temperatureKeys = keys
                let known = SensorTable.isKnown(model: model)
                chipKeys = keys.filter {
                    SensorTable.kind(of: $0, model: model) != .other || (!known && SensorTable.isFallbackDieSensor($0))
                }
            }
        }
        if fanCount == nil, let count = smc.value("FNum") {
            fanCount = Int(count)
        }
        return temperatureKeys ?? []
    }

    nonisolated static func classify(_ values: [String: Double], model: String,
                                     fanCount: Int, fanValues: [String: Double]) -> ThermalSnapshot {
        let sensors = values
            .filter { $0.key.hasPrefix("T") }
            .map { SensorValue(key: $0.key, value: $0.value, kind: SensorTable.kind(of: $0.key, model: model)) }
            .sorted { $0.key < $1.key }
        let valid = sensors.filter { validRange.contains($0.value) }
        func readings(_ kind: SensorKind) -> [Double] { valid.filter { $0.kind == kind }.map(\.value) }

        let cpu = readings(.cpu), gpu = readings(.gpu)
        let chip = cpu + gpu
        let isKnown = SensorTable.isKnown(model: model)
        let fans = (0 ..< max(fanCount, 0)).compactMap { fan(at: $0, from: fanValues) }

        return ThermalSnapshot(
            chipTemperature: isKnown ? average(chip) : nil,
            hottestTemperature: isKnown
                ? chip.max()
                : valid.filter { SensorTable.isFallbackDieSensor($0.key) }.map(\.value).max(),
            cpuAverage: average(cpu),
            gpuAverage: average(gpu),
            batteryTemperatures: readings(.battery),
            fans: fans,
            sensors: sensors,
            fanPercent: average(fans.map(\.percent))
        )
    }

    private nonisolated static func fan(at index: Int, from values: [String: Double]) -> FanReading? {
        guard let actual = values["F\(index)Ac"] else { return nil }
        let min = values["F\(index)Mn"] ?? 0
        let max = values["F\(index)Mx"] ?? 0
        let percent = max > min ? Swift.min(Swift.max((actual - min) / (max - min) * 100, 0), 100) : 0
        return FanReading(index: index, actual: actual, target: values["F\(index)Tg"] ?? actual,
                          min: min, max: max, isManual: (values["F\(index)md"] ?? 0) != 0,
                          percent: percent)
    }

    private nonisolated static func average(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// `hw.model`, e.g. "Mac17,6".
    nonisolated static func hardwareModel() -> String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }
}

/// The SMC calls `ThermalReader` makes; a seam so tests can simulate an SMC that fails at first.
protocol SMCSource: AnyObject {
    func allKeys() -> [String]
    func rawValue(_ key: String) -> (type: String, bytes: [UInt8])?
    func value(_ key: String) -> Double?
}

extension SMC: SMCSource {}
