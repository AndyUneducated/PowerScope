import Foundation
import SwiftData
import Testing
@testable import PowerScope

@Suite("CSV export")
struct CSVExportTests {
    @Test func escaping() {
        #expect(CSVExport.escape("plain") == "plain")
        #expect(CSVExport.escape("a,b") == "\"a,b\"")
        #expect(CSVExport.escape("say \"hi\"") == "\"say \"\"hi\"\"\"")
        #expect(CSVExport.escape("two\nlines") == "\"two\nlines\"")
    }

    @Test func historyRow() throws {
        let point = HistoryPoint(date: Date(timeIntervalSince1970: 1_795_500_000), percent: 44, voltage: 12.0611,
                                 current: 8.007, batteryPower: 96.6, inputPower: 135.3, systemLoad: 39.3,
                                 temperature: 36.7, isCharging: true, onExternalPower: true,
                                 voltageMin: 12.05, voltageMax: 12.07,
                                 inputVoltage: 27.14, inputVoltageMin: 27.1, inputVoltageMax: 27.2,
                                 contractVoltage: 28, contractCurrent: nil)
        let lines = CSVExport.history([point]).split(separator: "\n").map(String.init)
        #expect(lines.count == 2)
        let header = lines[0].split(separator: ",", omittingEmptySubsequences: false)
        let row = lines[1].split(separator: ",", omittingEmptySubsequences: false)
        #expect(header.count == row.count)
        let column = Dictionary(uniqueKeysWithValues: zip(header.map(String.init), row.map(String.init)))
        #expect(column["battery_voltage_v"] == "12.061")
        #expect(column["input_voltage_min_v"] == "27.100")
        #expect(column["negotiated_voltage_v"] == "28.00")
        #expect(column["negotiated_current_a"] == "")      // unknown stays empty, not 0
        #expect(column["charging"] == "1")
        #expect(try #require(column["timestamp"]).hasPrefix("2026-"))
    }

    @Test func csvHeaderNamesBatteryTemperature() {
        let header = CSVExport.history([]).split(separator: "\n").map(String.init).first ?? ""
        #expect(header.contains("battery_temperature_c"))
        #expect(!header.contains(",temperature_c"))
    }

    @Test func csvIncludesChipAndFanColumns() throws {
        var point = HistoryPoint(date: Date(timeIntervalSince1970: 1_795_500_000), percent: 44, voltage: 12,
                                 current: 1, batteryPower: 10, inputPower: 20, systemLoad: 10,
                                 temperature: 36.7, isCharging: true, onExternalPower: true)
        point.chipTemperature = 61.234
        point.chipTemperatureMin = 55
        point.chipTemperatureMax = 70.5
        point.fanPercent = 42.4
        let lines = CSVExport.history([point]).split(separator: "\n").map(String.init)
        let header = lines[0].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        let row = lines[1].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        #expect(header.count == row.count)
        let i = try #require(header.firstIndex(of: "battery_temperature_c"))
        #expect(Array(header[(i + 1)...(i + 4)]) == ["chip_temperature_c", "chip_temperature_min_c",
                                                     "chip_temperature_max_c", "fan_percent"])
        #expect(Array(row[(i + 1)...(i + 4)]) == ["61.23", "55.00", "70.50", "42.4"])
    }

    @Test func newMetricsHaveTitlesAndUnits() {
        #expect(HistoryMetric.chipTemperature.title == "Chip Temperature")
        #expect(HistoryMetric.chipTemperature.unit == TemperatureUnit.current.symbol)
        #expect(HistoryMetric.fanSpeed.title == "Fan Speed")
        #expect(HistoryMetric.fanSpeed.unit == "%")
        #expect(HistoryMetric.fanSpeed.digits == 0)
        var point = HistoryPoint(date: .now, percent: 1, voltage: 1, current: 1, batteryPower: 1, inputPower: 1,
                                 systemLoad: 1, temperature: nil, isCharging: false, onExternalPower: false)
        point.chipTemperature = 50
        point.fanPercent = 30
        #expect(HistoryMetric.fanSpeed.series.first?.value(point) == 30)
        #expect(HistoryMetric.chipTemperature.series.first?.value(point) == TemperatureUnit.current.convert(50))
    }

    @Test func windowAveragesChipTemperature() throws {
        let thermals = [80.0, 90, 100].map { ThermalSnapshot(chipTemperature: $0, fanPercent: $0 - 70) }
        let stats = BatteryMonitor.thermalStats(thermals)
        let chip = try #require(stats.chip)
        #expect(chip.avg == 90)
        #expect(chip.min == 80)
        #expect(chip.max == 100)
        #expect(stats.fanPercent == 20)
        #expect(BatteryMonitor.thermalStats([ThermalSnapshot()]).chip == nil)
        #expect(BatteryMonitor.thermalStats([]).fanPercent == nil)
    }

    @Test func temperatureMetricTitle() {
        #expect(HistoryMetric.temperature.title == "Battery Temperature")
    }

    @Test func eventsAreChronologicalAndQuoted() {
        let late = PDEvent(date: Date(timeIntervalSince1970: 2000), kind: .hardReset, port: 0, count: 1,
                           detail: "PD hard reset", voltage: 20000, current: 4700)
        let early = PDEvent(date: Date(timeIntervalSince1970: 1000), kind: .changed, port: 1, count: 1,
                            detail: "20.00 V, PDO 4 → 28.00 V", voltage: 28000, current: nil)
        let lines = CSVExport.events([late, early]).split(separator: "\n").map(String.init)
        #expect(lines.count == 3)
        #expect(lines[0] == "\u{FEFF}first_seen,last_seen,event,port,count,detail,voltage_v,current_a")
        #expect(lines[1].contains("Contract changed"))
        #expect(lines[1].contains("\"20.00 V, PDO 4 → 28.00 V\""))
        #expect(lines[2].contains("Hard reset"))
        #expect(lines[2].hasSuffix("20.00,4.70"))
    }
}

@Suite("CSV encoding")
struct CSVEncodingTests {
    /// Review M4: event details contain "→", "≤" and "×". Excel only reads a double-clicked
    /// CSV as UTF-8 when it starts with a byte order mark.
    @Test func eventsFileStartsWithAByteOrderMark() {
        let event = PDEvent(date: Date(timeIntervalSince1970: 1000), kind: .changed, port: 1, count: 1,
                            detail: "20.00 V, PDO 4 → 28.00 V", voltage: 28000, current: nil)
        let data = Data(CSVExport.events([event]).utf8)
        #expect(Array(data.prefix(3)) == [0xEF, 0xBB, 0xBF])
        // Once, at the start only.
        #expect(CSVExport.events([event]).unicodeScalars.filter { $0 == "\u{FEFF}" }.count == 1)
        #expect(Array(Data(CSVExport.events([]).utf8).prefix(3)) == [0xEF, 0xBB, 0xBF])
    }

    /// The history CSV is ASCII and stays as it was, for scripts that read it.
    @Test func historyFileIsPlainASCII() {
        let point = HistoryPoint(date: Date(timeIntervalSince1970: 1_795_500_000), percent: 44, voltage: 12,
                                 current: 1, batteryPower: 10, inputPower: 20, systemLoad: 10,
                                 temperature: 36.7, isCharging: true, onExternalPower: true)
        let csv = CSVExport.history([point])
        #expect(csv.hasPrefix("timestamp,"))
        #expect(csv.utf8.allSatisfy { $0 < 0x80 })
    }
}

/// The store as the first release wrote it: PowerSample without the precision fields,
/// and no PDEvent entity.
enum StoreSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    static var models: [any PersistentModel.Type] { [PowerSample.self] }

    @Model
    final class PowerSample {
        var timestamp: Date
        var percent: Double
        var voltage: Double
        var current: Double
        var batteryPower: Double
        var inputPower: Double
        var systemLoad: Double
        var temperature: Double?
        var isCharging: Bool
        var onExternalPower: Bool

        init(timestamp: Date, voltage: Double) {
            self.timestamp = timestamp
            percent = 50
            self.voltage = voltage
            current = 1
            batteryPower = 12
            inputPower = 40
            systemLoad = 28
            temperature = 30
            isCharging = true
            onExternalPower = true
        }
    }
}

@Suite("History store")
struct StoreMigrationTests {
    /// Opening a first-release store with the current models must keep the old rows,
    /// leave the new fields empty, and add the PD event table.
    @Test func firstReleaseStoreOpensWithCurrentModels() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "powerscope-migration-\(UUID().uuidString).store")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().appending(path: url.lastPathComponent)) }
        let date = Date(timeIntervalSince1970: 1_795_000_000)

        do {
            let old = try ModelContainer(for: Schema(versionedSchema: StoreSchemaV1.self),
                                         configurations: ModelConfiguration(url: url))
            let context = ModelContext(old)
            context.insert(StoreSchemaV1.PowerSample(timestamp: date, voltage: 11.5))
            try context.save()
        }

        let current = try ModelContainer(for: PowerScope.PowerSample.self, PDEvent.self,
                                         configurations: ModelConfiguration(url: url))
        let context = ModelContext(current)
        let samples = try context.fetch(FetchDescriptor<PowerScope.PowerSample>())
        #expect(samples.count == 1)
        #expect(samples.first?.timestamp == date)
        #expect(samples.first?.voltage == 11.5)
        #expect(samples.first?.inputVoltage == nil)
        #expect(samples.first?.contractVoltage == nil)

        context.insert(PDEvent(date: date, kind: .started, port: 0, count: 1, detail: "", voltage: nil, current: nil))
        try context.save()
        #expect(try context.fetchCount(FetchDescriptor<PDEvent>()) == 1)
    }

    @Test func oldStoreOpens() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "powerscope-old-\(UUID().uuidString).store")
        defer { for suffix in ["", "-shm", "-wal"] { try? FileManager.default.removeItem(at: URL(filePath: url.path + suffix)) } }
        do {
            let old = try ModelContainer(for: Schema(versionedSchema: StoreSchemaV1.self),
                                         configurations: ModelConfiguration(url: url))
            let context = ModelContext(old)
            context.insert(StoreSchemaV1.PowerSample(timestamp: Date(timeIntervalSince1970: 1_795_000_000), voltage: 11.5))
            try context.save()
        }
        let current = try ModelContainer(for: PowerScope.PowerSample.self, PDEvent.self,
                                         configurations: ModelConfiguration(url: url))
        let sample = try #require(try ModelContext(current).fetch(FetchDescriptor<PowerScope.PowerSample>()).first)
        #expect(sample.chipTemperature == nil)
        #expect(sample.chipTemperatureMin == nil)
        #expect(sample.chipTemperatureMax == nil)
        #expect(sample.fanPercent == nil)
    }

    @Test func samplePointRoundTrip() {
        let point = HistoryPoint(date: .now, percent: 80, voltage: 12.2, current: -1.5, batteryPower: -18,
                                 inputPower: 0, systemLoad: 18, temperature: nil, isCharging: false, onExternalPower: false,
                                 voltageMin: 12.1, voltageMax: 12.3, inputVoltage: nil, inputVoltageMin: nil,
                                 inputVoltageMax: nil, contractVoltage: nil, contractCurrent: nil,
                                 chipTemperature: 61, chipTemperatureMin: 55, chipTemperatureMax: 70, fanPercent: 33)
        #expect(PowerSample(point: point).point == point)
    }

    @Test func clearingHistoryDeletesSamplesAndKeepsEvents() throws {
        let container = try ModelContainer(for: PowerScope.PowerSample.self, PDEvent.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        for offset in [0.0, 5.0] {
            let point = HistoryPoint(date: Date(timeIntervalSince1970: 1_795_500_000 + offset), percent: 80, voltage: 12.2,
                                     current: -1.5, batteryPower: -18, inputPower: 0, systemLoad: 18, temperature: 30,
                                     isCharging: false, onExternalPower: false)
            context.insert(PowerScope.PowerSample(point: point))
        }
        context.insert(PDEvent(date: .now, kind: .started, port: 0, count: 1, detail: "", voltage: nil, current: nil))
        try context.save()
        #expect(try context.fetchCount(FetchDescriptor<PowerScope.PowerSample>()) == 2)

        try BatteryMonitor.deleteAllSamples(in: context)
        #expect(try context.fetchCount(FetchDescriptor<PowerScope.PowerSample>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<PDEvent>()) == 1)
    }

    @Test func failedClearReportsTheErrorAndKeepsTheSamples() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "powerscope-readonly-\(UUID().uuidString).store")
        defer {
            for suffix in ["", "-shm", "-wal"] { try? FileManager.default.removeItem(at: URL(filePath: url.path + suffix)) }
        }
        do {
            let writable = try ModelContainer(for: PowerScope.PowerSample.self, PDEvent.self,
                                              configurations: ModelConfiguration(url: url))
            let context = ModelContext(writable)
            let point = HistoryPoint(date: Date(timeIntervalSince1970: 1_795_500_000), percent: 80, voltage: 12.2,
                                     current: -1.5, batteryPower: -18, inputPower: 0, systemLoad: 18, temperature: 30,
                                     isCharging: false, onExternalPower: false)
            context.insert(PowerScope.PowerSample(point: point))
            try context.save()
        }

        // The same store, opened so that nothing can be written.
        let readOnly = try ModelContainer(for: PowerScope.PowerSample.self, PDEvent.self,
                                          configurations: ModelConfiguration(url: url, allowsSave: false))
        let context = ModelContext(readOnly)
        #expect(throws: (any Error).self) { try BatteryMonitor.deleteAllSamples(in: context) }
        #expect(try context.fetchCount(FetchDescriptor<PowerScope.PowerSample>()) == 1)
    }
}
