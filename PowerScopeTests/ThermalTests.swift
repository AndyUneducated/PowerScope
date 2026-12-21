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

        let fallback = classify(["Tz01": 25, "TB0T": 31.7], model: unknown)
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
