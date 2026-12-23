import AppKit
import Foundation
import SwiftData
import Testing
@testable import PowerScope

/// A wall clock and a monotonic clock that tests move by hand, together or apart.
private final class TestClock {
    var date = Date(timeIntervalSince1970: 1_795_500_000)
    var uptime: TimeInterval = 50_000

    /// Real time passes: both clocks move.
    func pass(_ seconds: TimeInterval) {
        date += seconds
        uptime += seconds
    }
}

/// What the fake battery and SMC report next.
private final class TestReadings {
    var hasBattery = true
    var millivolts = 12_000
    var thermal = ThermalSnapshot()
}

@MainActor
private func makeContainer() throws -> ModelContainer {
    try ModelContainer(for: PowerScope.PowerSample.self, PDEvent.self,
                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
}

@MainActor
private func makeMonitor(_ container: ModelContainer?, _ clock: TestClock, _ readings: TestReadings = TestReadings(),
                         hasChipSensorTable: Bool = true, defaults: UserDefaults = .standard) -> BatteryMonitor {
    let sources = BatteryMonitor.Sources(
        now: { clock.date }, uptime: { clock.uptime },
        battery: { date, _ in
            var s = BatterySnapshot(date: date)
            s.hasBattery = readings.hasBattery
            s.percent = 50
            s.voltage = readings.millivolts
            return s
        },
        thermal: { _ in readings.thermal },
        hasChipSensorTable: hasChipSensorTable)
    return BatteryMonitor(container: container, sources: sources, defaults: defaults, polls: false)
}

private func sample(at date: Date) -> PowerScope.PowerSample {
    PowerScope.PowerSample(point: HistoryPoint(date: date, percent: 80, voltage: 12.2, current: -1.5, batteryPower: -18,
                                               inputPower: 0, systemLoad: 18, temperature: 30,
                                               isCharging: false, onExternalPower: false))
}

/// Review I1: nothing the monitor does may depend on the wall clock being right.
@Suite("Monitor and the system clock")
@MainActor
struct MonitorClockTests {
    private let day: TimeInterval = 24 * 3600

    /// Scenario A: the date is set 8 days ahead while the app runs. The hourly prune must not
    /// take the 7 days of history for expired.
    @Test func dateSetEightDaysAheadDoesNotWipeTheHistory() throws {
        let clock = TestClock()
        let container = try makeContainer()
        let context = container.mainContext
        context.insert(sample(at: clock.date - 3600))
        context.insert(sample(at: clock.date - 6 * day))
        context.insert(PDEvent(date: clock.date - day, kind: .hardReset, port: 0, count: 1, detail: "PD hard reset",
                               voltage: nil, current: nil))
        try context.save()
        let monitor = makeMonitor(container, clock)
        #expect(monitor.history.count == 2)

        clock.pass(3700)            // an hour later (so the next tick prunes) ...
        clock.date += 8 * day       // ... somebody sets the date 8 days ahead
        monitor.tick()

        #expect(try context.fetchCount(FetchDescriptor<PowerScope.PowerSample>()) == 2)
        #expect(try context.fetch(FetchDescriptor<PDEvent>()).contains { $0.eventKind == .hardReset })
        #expect(monitor.history.count == 2)
        #expect(monitor.events.contains { $0.eventKind == .hardReset })
        #expect(monitor.problemTotal == 1)
    }

    /// Retention itself still works: time that really passed ages the history.
    @Test func timeThatReallyPassedStillPrunes() throws {
        let clock = TestClock()
        let container = try makeContainer()
        let context = container.mainContext
        context.insert(sample(at: clock.date - 8 * day))      // already expired at launch
        context.insert(sample(at: clock.date - 6 * day))
        context.insert(sample(at: clock.date - 3600))
        try context.save()
        let monitor = makeMonitor(container, clock)
        #expect(try context.fetchCount(FetchDescriptor<PowerScope.PowerSample>()) == 2)
        #expect(monitor.history.count == 2)

        clock.pass(2 * day)
        monitor.tick()
        #expect(try context.fetchCount(FetchDescriptor<PowerScope.PowerSample>()) == 1)
        #expect(monitor.history.count == 1)
    }

    @Test func pruneNeverCountsFromADateAheadOfTheTimeThatPassed() {
        let launch = Date(timeIntervalSince1970: 1_795_500_000)
        // Clocks agree.
        #expect(BatteryMonitor.pruneReference(now: launch + 3600, launchDate: launch, sinceLaunch: 3600) == launch + 3600)
        // Date jumped ahead: count from where the date would be without the jump.
        #expect(BatteryMonitor.pruneReference(now: launch + 8 * day, launchDate: launch, sinceLaunch: 3600) == launch + 3600)
        // Date set back: the earlier date, which only keeps more.
        #expect(BatteryMonitor.pruneReference(now: launch - day, launchDate: launch, sinceLaunch: 3600) == launch - day)
    }

    /// Scenario B: the date is set back. Readings must go on; before, every tick returned
    /// early until the wall clock had caught up with the last read.
    @Test func dateSetBackDoesNotFreezeTheReadings() throws {
        let clock = TestClock()
        let monitor = makeMonitor(try makeContainer(), clock)
        clock.pass(1)
        monitor.tick()
        #expect(monitor.snapshot.date == clock.date)

        clock.pass(1)
        clock.date -= 8 * day
        monitor.tick()
        #expect(monitor.snapshot.date == clock.date)
        #expect(monitor.live.map(\.date) == [clock.date])   // nothing left over from "the future"

        // And history windows keep closing every 5 s.
        let before = monitor.history.count
        for _ in 0 ..< 5 { clock.pass(1); monitor.tick() }
        #expect(monitor.history.count == before + 1)
    }

    /// The throttle (at most one read per 0.3 s) follows the monotonic clock.
    @Test func throttleUsesTheMonotonicClock() throws {
        let clock = TestClock()
        let monitor = makeMonitor(try makeContainer(), clock)
        clock.pass(1)
        monitor.tick()
        let first = monitor.snapshot.date
        clock.pass(0.1)
        monitor.tick()
        #expect(monitor.snapshot.date == first)
        clock.pass(0.3)
        monitor.tick()
        #expect(monitor.snapshot.date == clock.date)
    }

    /// A window stored after the date went back lands where its date belongs, so the charts'
    /// search by date still works.
    @Test func historyStaysSortedWhenTheDateGoesBack() throws {
        let clock = TestClock()
        let monitor = makeMonitor(try makeContainer(), clock)
        for _ in 0 ..< 5 { clock.pass(1); monitor.tick() }
        let firstDate = clock.date
        clock.date -= 3600
        for _ in 0 ..< 5 { clock.pass(1); monitor.tick() }
        #expect(monitor.history.map(\.date) == [clock.date, firstDate])
        #expect(monitor.points(since: firstDate - 10).map(\.date) == [firstDate])
    }
}

@Suite("Monitor history windows")
@MainActor
struct MonitorWindowTests {
    /// Review M2: readings from before sleep must not be averaged into a window dated at wake.
    @Test func windowFromBeforeSleepIsDropped() throws {
        let clock = TestClock()
        let readings = TestReadings()
        let container = try makeContainer()
        let monitor = makeMonitor(container, clock, readings)
        readings.millivolts = 13_000
        for _ in 0 ..< 3 { clock.pass(1); monitor.tick() }
        #expect(monitor.history.isEmpty)

        clock.pass(3600)                 // asleep
        readings.millivolts = 11_000
        monitor.tick()                   // the first tick after wake stores nothing
        #expect(monitor.history.isEmpty)
        for _ in 0 ..< 5 { clock.pass(1); monitor.tick() }

        #expect(monitor.history.count == 1)
        let point = try #require(monitor.history.first)
        #expect(point.voltage == 11)
        #expect(point.voltageMax == 11)
        #expect(point.date == clock.date)
        #expect(try container.mainContext.fetchCount(FetchDescriptor<PowerScope.PowerSample>()) == 1)
    }

    @Test func aWindowAveragesItsOwnReadings() throws {
        let clock = TestClock()
        let readings = TestReadings()
        let monitor = makeMonitor(try makeContainer(), clock, readings)
        for millivolts in [12_000, 12_100, 12_200, 12_300, 12_400] {
            readings.millivolts = millivolts
            clock.pass(1)
            monitor.tick()
        }
        let point = try #require(monitor.history.first)
        #expect(abs(point.voltage - 12.2) < 1e-9)
        #expect(point.voltageMin == 12)
        #expect(point.voltageMax == 12.4)
    }

    /// No battery, no history: nothing is stored however long it runs.
    @Test func noBatteryStoresNothing() throws {
        let clock = TestClock()
        let readings = TestReadings()
        readings.hasBattery = false
        let monitor = makeMonitor(try makeContainer(), clock, readings)
        for _ in 0 ..< 12 { clock.pass(1); monitor.tick() }
        #expect(monitor.history.isEmpty)
        #expect(monitor.availableMetrics.isEmpty)
    }
}

/// Review M10: the issue total must cover every stored event, not only the 300 rows the
/// timeline keeps in memory.
@Suite("Issue total")
@MainActor
struct IssueTotalTests {
    @Test func totalCountsEventsBeyondTheTimelineLimit() throws {
        let clock = TestClock()
        let container = try makeContainer()
        let context = container.mainContext
        for i in 0 ..< 400 {
            context.insert(PDEvent(date: clock.date - Double(i + 1) * 60, kind: .reconnected, port: 0, count: 2,
                                   detail: "", voltage: nil, current: nil))
        }
        for i in 0 ..< 5 {
            context.insert(PDEvent(date: clock.date - Double(i + 1) * 90, kind: .started, port: -1, count: 1,
                                   detail: "", voltage: nil, current: nil))
        }
        try context.save()

        let monitor = makeMonitor(container, clock)
        #expect(monitor.events.count == BatteryMonitor.eventLimit)
        #expect(monitor.problemTotal == 800)
    }

    @Test func clearingIssuesResetsTheTotal() throws {
        let suite = "powerscope-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let clock = TestClock()
        let container = try makeContainer()
        container.mainContext.insert(PDEvent(date: clock.date - 60, kind: .hardReset, port: 0, count: 3,
                                             detail: "", voltage: nil, current: nil))
        try container.mainContext.save()
        let monitor = makeMonitor(container, clock, defaults: defaults)
        #expect(monitor.problemTotal == 3)

        monitor.clearIssues()
        #expect(monitor.problemTotal == 0)
        #expect(monitor.events.map(\.eventKind) == [.cleared])
        #expect(monitor.issuesClearedAt == clock.date)
        // The clear went to the given defaults, not to the app's.
        #expect(defaults.object(forKey: "pd.issuesClearedAt") as? Date == clock.date)
    }
}

/// Review I2: the test host is the app itself. It must not open the user's history store,
/// poll, or contact the fan helper.
@Suite("Hosted test run")
@MainActor
struct HostedTestRunTests {
    @Test func theRunIsDetected() {
        #expect(RunContext.isTestRun)
    }

    @Test func theAppsMonitorIsInertAndInMemory() throws {
        // Even when the store on disk is asked for.
        let container = try #require(BatteryMonitor.makeContainer(inMemory: false))
        #expect(!container.configurations.isEmpty)
        let inMemory = container.configurations.map { $0.isStoredInMemoryOnly }
        #expect(inMemory.allSatisfy { $0 })
        let urls = container.configurations.map { $0.url }
        #expect(!urls.contains(BatteryMonitor.storeURL))

        let monitor = BatteryMonitor.live()
        #expect(!monitor.snapshot.hasBattery)
        #expect(monitor.history.isEmpty)
        #expect(monitor.events.isEmpty)
        monitor.tick()
        #expect(monitor.events.count == 1)      // "Monitoring started", in memory only
        #expect(monitor.thermal == ThermalSnapshot())
    }
}

/// Review I3: only metrics this Mac can have history for are offered, and an empty chart
/// does not promise data that will never come.
@Suite("Available history metrics")
struct AvailableMetricsTests {
    @Test func everythingOnAKnownMacWithBatteryAndFans() {
        #expect(HistoryMetric.available(hasBattery: true, hasChipSensorTable: true, hasFans: true) == HistoryMetric.allCases)
    }

    @Test func noChipTemperatureWithoutASensorTable() {
        let metrics = HistoryMetric.available(hasBattery: true, hasChipSensorTable: false, hasFans: true)
        #expect(!metrics.contains(.chipTemperature))
        #expect(metrics.contains(.fanSpeed))
        #expect(metrics.count == HistoryMetric.allCases.count - 1)
    }

    @Test func noFanSpeedWithoutFans() {
        let metrics = HistoryMetric.available(hasBattery: true, hasChipSensorTable: true, hasFans: false)
        #expect(!metrics.contains(.fanSpeed))
        #expect(metrics.contains(.chipTemperature))
        #expect(metrics.first == .power)
    }

    @Test func nothingWithoutABattery() {
        #expect(HistoryMetric.available(hasBattery: false, hasChipSensorTable: true, hasFans: true).isEmpty)
    }

    @Test func emptyChartOnlyPromisesWhatCanCome() {
        let waiting = HistoryEmptyState.message(for: .power, hasBattery: true, hasChipSensorTable: true, hasFans: true)
        #expect(waiting.detail.contains("Check back shortly"))

        let noBattery = HistoryEmptyState.message(for: .power, hasBattery: false, hasChipSensorTable: true, hasFans: true)
        #expect(noBattery.title == HistoryEmptyState.noBattery.title)
        #expect(noBattery.detail.contains("battery"))
        #expect(!noBattery.detail.contains("Check back"))

        let noTable = HistoryEmptyState.message(for: .chipTemperature, hasBattery: true, hasChipSensorTable: false, hasFans: true)
        #expect(noTable.detail.contains("chip sensors"))
        #expect(!noTable.detail.contains("Check back"))

        let noFans = HistoryEmptyState.message(for: .fanSpeed, hasBattery: true, hasChipSensorTable: true, hasFans: false)
        #expect(noFans.detail.contains("no fans"))
    }

    @MainActor @Test func monitorReportsWhatThisMacHas() throws {
        let clock = TestClock()
        let readings = TestReadings()
        let monitor = makeMonitor(nil, clock, readings, hasChipSensorTable: false)
        #expect(!monitor.hasFans)
        #expect(monitor.availableMetrics == HistoryMetric.available(hasBattery: true, hasChipSensorTable: false, hasFans: false))

        // A fan shows up; a later failed read does not take the chart away again.
        readings.thermal.fans = [FanReading(index: 0, actual: 2000, target: 2000, min: 1350, max: 5349,
                                            isManual: false, percent: 16)]
        clock.pass(5)
        monitor.tick()
        #expect(monitor.hasFans)
        readings.thermal.fans = []
        clock.pass(5)
        monitor.tick()
        #expect(monitor.thermal.fans.isEmpty)
        #expect(monitor.hasFans)
        #expect(monitor.availableMetrics.contains(.fanSpeed))
        #expect(!monitor.availableMetrics.contains(.chipTemperature))
    }
}

/// Review M1: AppKit may call an image's drawing handler on any thread.
@Suite("Menu bar image drawing")
@MainActor
struct MenuBarImageDrawingTests {
    private let segments = [MenuBarSegment(text: "82%", format: "percent"),
                            MenuBarSegment(text: "-6.1 W", format: "watts")]

    nonisolated private static func isOnMainThread() -> Bool { Thread.isMainThread }

    /// Draws the image into a 2x bitmap and returns its bytes.
    nonisolated private static func render(_ image: NSImage) -> [UInt8]? {
        let size = image.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2,
                                         pixelsHigh: Int(size.height) * 2, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.bitmapData else { return nil }
        return Array(UnsafeBufferPointer(start: data, count: rep.bytesPerRow * rep.pixelsHigh))
    }

    @Test func drawsTheSameOffTheMainThread() async throws {
        let onMain = try #require(Self.render(MenuBarImage.make(symbol: "battery.75percent", segments: segments)))
        #expect(onMain.contains { $0 != 0 })

        nonisolated(unsafe) let image = MenuBarImage.make(symbol: "battery.75percent", segments: segments)
        #expect(image.isTemplate)
        let offMain = await Task.detached { () -> [UInt8]? in
            #expect(!Self.isOnMainThread())
            return Self.render(image)
        }.value
        #expect(offMain == onMain)
    }
}
