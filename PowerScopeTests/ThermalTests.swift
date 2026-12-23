import Foundation
import Testing
@testable import PowerScope

struct ThermalTests {
    private let known = "Mac17,6"
    private let unknown = "Mac99,1"

    private func classify(_ values: [String: Double], model: String,
                          fanCount: Int = 0, fanValues: [String: Double] = [:]) -> ThermalSnapshot {
        ThermalReader.classify(values, model: model, fanCount: fanCount, fanValues: fanValues)
    }

    @Test func mac17_6KeysClassify() {
        #expect(SensorTable.isKnown(model: known))
        #expect(!SensorTable.isKnown(model: unknown))
        #expect(SensorTable.kind(of: "Tp00", model: known) == .cpu)
        #expect(SensorTable.kind(of: "Tg0U", model: known) == .gpu)
        #expect(SensorTable.kind(of: "TB0T", model: known) == .battery)
        #expect(SensorTable.kind(of: "Tf06", model: known) == .other)
        #expect(SensorTable.kind(of: "Tp00", model: unknown) == .other)
        #expect(SensorTable.kind(of: "TB0T", model: unknown) == .battery)
    }

    @Test func chipIsAverageOfCpuAndGpu() throws {
        let s = classify(["Tp00": 80, "Tp04": 90, "Tg0U": 70, "TCMb": 103], model: known)
        #expect(try #require(s.chipTemperature) == 80)
        #expect(s.hottestTemperature == 90)
        #expect(s.cpuAverage == 85)
        #expect(s.gpuAverage == 70)
    }

    @Test func batteryKeysExcluded() {
        let s = classify(["Tp00": 30, "TB0T": 31.7], model: known)
        #expect(s.chipTemperature == 30)
        #expect(s.hottestTemperature == 30)
        #expect(s.batteryTemperatures == [31.7])

        let fallback = classify(["Tp01": 25, "TB0T": 31.7], model: unknown)
        #expect(fallback.hottestTemperature == 25)
        #expect(fallback.batteryTemperatures == [31.7])
    }

    @Test func outOfRangeIgnored() {
        let s = classify(["Tp00": 0.5, "Tp04": 140, "Tp08": 60, "TB0T": 0.5], model: known)
        #expect(s.chipTemperature == 60)
        #expect(s.hottestTemperature == 60)
        #expect(s.cpuAverage == 60)
        #expect(s.batteryTemperatures.isEmpty)
    }

    @Test func unknownModelFallsBackToHottest() {
        let s = classify(["Tp00": 80, "Tg0U": 95, "TB0T": 99], model: unknown)
        #expect(s.chipTemperature == nil)
        #expect(s.cpuAverage == nil)
        #expect(s.gpuAverage == nil)
        #expect(s.hottestTemperature == 95)
    }

    @Test func sensorsListEveryKeyWithKind() {
        let s = classify(["Tg0U": 70, "Tp00": 80, "TB0T": 31.7], model: known)
        #expect(s.sensors == [
            SensorValue(key: "TB0T", value: 31.7, kind: .battery),
            SensorValue(key: "Tg0U", value: 70, kind: .gpu),
            SensorValue(key: "Tp00", value: 80, kind: .cpu),
        ])
    }

    @Test func noFansWhenFNumZero() {
        let s = classify(["Tp00": 50], model: known, fanCount: 0, fanValues: ["F0Ac": 2000])
        #expect(s.fans.isEmpty)
        #expect(s.fanPercent == nil)
    }

    @Test func fanPercentMapsRange() throws {
        let s = classify([:], model: known, fanCount: 1,
                         fanValues: ["F0Ac": 4133, "F0Tg": 4100, "F0Mn": 1350, "F0Mx": 5349, "F0md": 1])
        let fan = try #require(s.fans.first)
        #expect(abs(fan.percent - 69.6) < 0.1)
        #expect(fan.isManual)
        #expect(fan.target == 4100)
        #expect(abs(try #require(s.fanPercent) - 69.6) < 0.1)
    }

    /// A mode key can read 3 while macOS is in control; only 1 is manual.
    @Test func onlyModeOneIsManual() throws {
        func isManual(_ mode: Double?) throws -> Bool {
            var values = ["F0Ac": 3000.0, "F0Mn": 1350, "F0Mx": 5349]
            values["F0md"] = mode
            return try #require(classify([:], model: known, fanCount: 1, fanValues: values).fans.first).isManual
        }
        #expect(try isManual(1))
        #expect(try !isManual(0))
        #expect(try !isManual(3))
        #expect(try !isManual(2))
        #expect(try !isManual(nil))
    }

    /// Some Macs spell the mode key `F<n>Md`; the reader finds it.
    @Test func uppercaseFanModeKeyIsRead() throws {
        let upper = TableSMC(["FNum": 1, "F0Ac": 3000, "F0Mn": 1350, "F0Mx": 5349, "F0Md": 1])
        let fan = try #require(ThermalReader(smc: upper, model: known).read(includeSensors: false).fans.first)
        #expect(fan.isManual)
        #expect(!upper.reads.contains("F0md"))

        let lower = TableSMC(["FNum": 1, "F0Ac": 3000, "F0Mn": 1350, "F0Mx": 5349, "F0md": 1])
        let reader = ThermalReader(smc: lower, model: known)
        #expect(try #require(reader.read(includeSensors: false).fans.first).isManual)
        #expect(!lower.reads.contains("F0Md"))
    }

    /// M6: a fan count that is not a number, or absurd, never traps.
    @Test func absurdFanCountNeverTraps() {
        for bad in [Double.nan, .infinity, -.infinity, -2] {
            let smc = TableSMC(["FNum": bad, "F0Ac": 3000])
            #expect(ThermalReader(smc: smc, model: known).read(includeSensors: false).fans.isEmpty)
        }
        let huge = TableSMC(["FNum": 1e300, "F0Ac": 3000, "F0Mn": 1350, "F0Mx": 5349, "F0md": 0])
        #expect(ThermalReader(smc: huge, model: known).read(includeSensors: false).fans.count == 1)
        #expect(!huge.reads.contains("F16Ac"))
        #expect(huge.reads.contains("F15Ac"))
    }

    @Test func fanPercentClampsAndAverages() throws {
        let s = classify([:], model: known, fanCount: 2, fanValues: [
            "F0Ac": 6000, "F0Mn": 1350, "F0Mx": 5349, "F0md": 0,
            "F1Ac": 1000, "F1Mn": 1350, "F1Mx": 5777,
        ])
        #expect(s.fans.map(\.percent) == [100, 0])
        #expect(s.fans.map(\.index) == [0, 1])
        #expect(s.fans.allSatisfy { !$0.isManual })
        #expect(s.fanPercent == 50)
    }

    /// Unknown models: "hottest" covers die sensors only, never the constant setpoints
    /// (`Tf06`/`Tf16` read 99.3/99.6 °C, `TCMb` up to 103 °C) or board sensors.
    @Test func fallbackHottestExcludesConstantsAndNonDieKeys() {
        let s = classify(["Tp00": 70, "Tf04": 72, "Tg0U": 75, "Te05": 60,
                          "Tf06": 99.3, "Tf16": 99.6, "TCMb": 103, "TA0P": 80, "TB0T": 31],
                         model: unknown)
        #expect(s.hottestTemperature == 75)
        #expect(s.chipTemperature == nil)
        #expect(s.batteryTemperatures == [31])
        #expect(SensorTable.isFallbackDieSensor("Tp00"))
        #expect(SensorTable.isFallbackDieSensor("Tf04"))
        #expect(!SensorTable.isFallbackDieSensor("Tf06"))
        #expect(!SensorTable.isFallbackDieSensor("Tf16"))
        #expect(!SensorTable.isFallbackDieSensor("TCMb"))
        #expect(!SensorTable.isFallbackDieSensor("TA0P"))
    }

    /// The unknown-model read fetches the die sensors and battery keys only, not every `T*` key.
    @Test func fallbackReadsOnlyDieAndBatteryKeys() {
        let smc = RecordingSMC()
        let reader = ThermalReader(smc: smc, model: unknown)
        _ = reader.read(includeSensors: false)
        smc.reads.removeAll()
        let s = reader.read(includeSensors: false)
        let temperatureReads = Set(smc.reads.filter { $0.hasPrefix("T") })
        #expect(temperatureReads == ["Tp00", "Tg0U", "Tf04", "TB0T"])
        #expect(s.hottestTemperature == 75)
        #expect(s.sensors.isEmpty)
    }

    /// Raw Data still lists every key on unknown models; "hottest" still skips the constants.
    @Test func fallbackWithSensorsListsEverythingButHottestStaysOnDie() {
        let smc = RecordingSMC()
        let reader = ThermalReader(smc: smc, model: unknown)
        let s = reader.read(includeSensors: true)
        #expect(s.sensors.map(\.key) == RecordingSMC.temperatures.keys.sorted())
        #expect(s.hottestTemperature == 75)
    }

    /// Mac17,6 reads exactly the table's keys (plus battery), and averages as before.
    @Test func knownModelReadsTableKeysOnly() throws {
        let smc = RecordingSMC()
        let reader = ThermalReader(smc: smc, model: known)
        _ = reader.read(includeSensors: false)
        smc.reads.removeAll()
        let s = reader.read(includeSensors: false)
        #expect(Set(smc.reads.filter { $0.hasPrefix("T") }) == ["Tp00", "Tg0U", "TB0T"])
        #expect(try #require(s.chipTemperature) == 72.5)
        #expect(s.hottestTemperature == 75)
    }

    /// The helper's overheat input: nothing is read on a model without a table.
    @Test func chipTemperatureSkipsUnknownModels() {
        let smc = RecordingSMC()
        #expect(ThermalReader(smc: smc, model: unknown).chipTemperature() == nil)
        #expect(smc.reads.isEmpty)
        #expect(ThermalReader(smc: smc, model: known).chipTemperature() == 72.5)
    }

    /// An SMC that is unavailable on the first read must not leave the reader empty for good.
    @Test func failedDiscoveryIsRetried() throws {
        let smc = FakeSMC()
        let reader = ThermalReader(smc: smc, model: known)

        let first = reader.read(includeSensors: false)
        #expect(first.chipTemperature == nil)
        #expect(first.fans.isEmpty)

        smc.available = true
        let second = reader.read(includeSensors: false)
        #expect(second.chipTemperature == 80)
        #expect(second.batteryTemperatures == [31.5])
        #expect(try #require(second.fans.first).actual == 3000)
    }
}

/// Answers nothing until `available` is set, like an SMC that could not be opened yet.
private final class FakeSMC: SMCSource {
    var available = false
    private let values: [String: Double] = [
        "Tp00": 80, "TB0T": 31.5, "FNum": 1,
        "F0Ac": 3000, "F0Tg": 3000, "F0Mn": 1350, "F0Mx": 5349, "F0md": 0,
    ]

    func allKeys() -> [String] { available ? values.keys.sorted() : [] }

    func rawValue(_ key: String) -> (type: String, bytes: [UInt8])? {
        guard available, values[key] != nil else { return nil }
        return (key == "FNum" || key.hasSuffix("md") ? "ui8 " : "flt ", [])
    }

    func value(_ key: String) -> Double? { available ? values[key] : nil }
}

/// An SMC holding exactly the given keys, recording every value read.
private final class TableSMC: SMCSource {
    private let values: [String: Double]
    var reads: [String] = []

    init(_ values: [String: Double]) { self.values = values }

    func allKeys() -> [String] { values.keys.sorted() }

    func rawValue(_ key: String) -> (type: String, bytes: [UInt8])? {
        values[key] == nil ? nil : ("flt ", [])
    }

    func value(_ key: String) -> Double? {
        reads.append(key)
        return values[key]
    }
}

/// An available SMC that records every key read.
private final class RecordingSMC: SMCSource {
    static let temperatures: [String: Double] = [
        "Tp00": 70, "Tg0U": 75, "Tf04": 72, "Tf06": 99.3, "Tf16": 99.6,
        "TCMb": 103, "TD00": 40, "TA0P": 30, "TB0T": 31,
    ]
    private let values = temperatures.merging(["FNum": 0]) { a, _ in a }
    var reads: [String] = []

    func allKeys() -> [String] { values.keys.sorted() }

    func rawValue(_ key: String) -> (type: String, bytes: [UInt8])? {
        guard values[key] != nil else { return nil }
        return (key == "FNum" ? "ui8 " : "flt ", [])
    }

    func value(_ key: String) -> Double? {
        reads.append(key)
        return values[key]
    }
}
