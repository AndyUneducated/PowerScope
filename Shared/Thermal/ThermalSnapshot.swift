import Foundation

nonisolated enum SensorKind: Equatable, Sendable {
    case cpu, gpu, battery, other
}

/// One temperature key and its reading in °C, for the Raw Data list.
nonisolated struct SensorValue: Equatable, Sendable {
    var key: String
    var value: Double
    var kind: SensorKind
}

nonisolated struct FanReading: Equatable, Sendable {
    var index: Int
    var actual: Double    // rpm
    var target: Double    // rpm
    var min: Double       // rpm
    var max: Double       // rpm
    var isManual: Bool
    /// Position of `actual` within this fan's own min–max range, 0–100.
    var percent: Double
}

nonisolated struct ThermalSnapshot: Equatable, Sendable {
    /// Average of the CPU and GPU die sensors. Nil when the model is not in `SensorTable`.
    var chipTemperature: Double?
    /// Maximum over the CPU and GPU die sensors; for unknown models, over the die-sensor
    /// candidates (`SensorTable.isFallbackDieSensor`).
    var hottestTemperature: Double?
    var cpuAverage: Double?
    var gpuAverage: Double?
    var batteryTemperatures: [Double] = []
    var fans: [FanReading] = []
    /// Every temperature key, sorted by key. Filled only when asked for (Raw Data).
    var sensors: [SensorValue] = []
    /// Mean of the fans' `percent`; nil without fans.
    var fanPercent: Double?
}
