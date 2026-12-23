import Foundation
import IOKit
import Observation
import SwiftData

/// A 1 Hz reading kept in memory for the live charts and stability checks.
struct LiveReading: Identifiable {
    let date: Date
    let systemInput: Double?     // V, power telemetry SystemVoltageIn
    let smcInput: Double?        // V, SMC VD0R
    let contract: Double?        // V, negotiated PD voltage
    let pack: Double?            // V, gauge pack voltage
    let smcPack: Double?         // V, SMC B0AV
    var id: Date { date }
}

/// Polls the battery every second (and immediately on IOKit battery notifications),
/// keeps the latest snapshot for the UI, records 5-second history windows and logs PD events.
/// Chip temperatures and fans are read every second only while something shows them live
/// (`ThermalDemand`), otherwise every 5 s for the history.
///
/// Intervals (the read throttle, the sampling cadence, the hourly prune) are measured on a
/// monotonic clock; the wall clock only stamps readings. A changed system date therefore
/// neither stalls the readings nor ages the stored history (see `pruneReference`).
@Observable
final class BatteryMonitor {
    /// Where the readings and the two clocks come from; replaced in tests.
    struct Sources {
        var now: () -> Date = { .now }
        /// `Monotonic` seconds.
        var uptime: () -> TimeInterval = { Monotonic.now() }
        /// Battery snapshot stamped with the given date; the flag asks for the raw registry list.
        var battery: (Date, Bool) -> BatterySnapshot = { BatteryReader.read(now: $0, includeRaw: $1) }
        /// Chip temperatures and fans; the flag asks for the full sensor list.
        var thermal: (Bool) -> ThermalSnapshot
        /// Whether this Mac's chip sensors are known (`SensorTable`), so a chip temperature exists.
        var hasChipSensorTable = SensorTable.isKnown(model: ThermalReader.hardwareModel())

        /// IOKit and the SMC.
        static func live() -> Sources {
            let reader = ThermalReader()
            return Sources(thermal: { reader.read(includeSensors: $0) })
        }

        /// Reads nothing: an empty snapshot without a battery, no sensors, no fans.
        static func inert() -> Sources {
            Sources(battery: { date, _ in BatterySnapshot(date: date) }, thermal: { _ in ThermalSnapshot() },
                    hasChipSensorTable: false)
        }
    }

    static let refreshInterval: Duration = .seconds(1)
    static let sampleInterval: TimeInterval = SamplingClock.historyInterval
    static let retention: TimeInterval = 7 * 24 * 3600
    static let liveWindow: TimeInterval = 180

    private(set) var snapshot: BatterySnapshot
    /// Latest chip temperature and fan reading, also on Macs without a battery. Updated every
    /// second while `thermalDemand` needs live values, else every 5 s.
    private(set) var thermal = ThermalSnapshot()
    /// Whether this Mac has shown a fan since launch. It stays true through a failed read, so
    /// what depends on it does not come and go.
    private(set) var hasFans = false
    let hasChipSensorTable: Bool
    private(set) var history: [HistoryPoint] = []
    private(set) var live: [LiveReading] = []
    private(set) var events: [PDEvent] = []
    /// Count of link problems over every stored event (7 days, or since the last clear).
    /// `events` keeps only the latest 300 rows, so it cannot be summed for this.
    private(set) var problemTotal = 0
    /// Chip counter values when issues were last cleared, per port controller index.
    private(set) var counterBaseline: [Int: PDCounters] = [:]
    private(set) var issuesClearedAt: Date?

    @ObservationIgnored private let container: ModelContainer?
    @ObservationIgnored private var window: [BatterySnapshot] = []
    /// One thermal reading per entry of `window`, for the chip temperature statistics.
    @ObservationIgnored private var thermalWindow: [ThermalSnapshot] = []
    @ObservationIgnored private let sources: Sources
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var clock: SamplingClock
    /// The wall clock and the monotonic clock at launch: together they say what the date
    /// would be now had nobody changed the system clock.
    @ObservationIgnored private let launchDate: Date
    @ObservationIgnored private let launchUptime: TimeInterval
    @ObservationIgnored private var lastPruneUptime = -TimeInterval.infinity
    @ObservationIgnored private var lastReadUptime = -TimeInterval.infinity
    @ObservationIgnored private var previousTracking = PDTrackingState()
    @ObservationIgnored private var linkClassifier = PDLinkClassifier()
    @ObservationIgnored private var previousExternal: Bool?
    @ObservationIgnored private var trackingStarted = false
    @ObservationIgnored private var notificationPort: IONotificationPortRef?
    @ObservationIgnored private var interestNotifier: io_object_t = 0
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    /// Set while the Raw Data page is open; building that list every second is wasted otherwise.
    @ObservationIgnored var includeRawData = false {
        didSet { if includeRawData { lastReadUptime = -.infinity; tick() } }
    }

    /// Set while the Raw Data page is open: a full sensor read costs ~70 ms against ~7 ms for chip-only.
    @ObservationIgnored var includeThermalSensors = false {
        didSet { if includeThermalSensors, !oldValue { refreshThermal() } }
    }

    /// Views on screen that show chip temperature or fans live.
    enum ThermalViewer: Hashable {
        case coolingPage, panel
    }

    @ObservationIgnored private var liveViewers: Set<ThermalViewer> = []
    /// Whether a fan mode runs; set by `FanController.live`.
    @ObservationIgnored var fanModeActive: () -> Bool = { false }

    var thermalDemand: ThermalDemand {
        ThermalDemand(coolingPage: liveViewers.contains(.coolingPage), panel: liveViewers.contains(.panel),
                      rawData: includeThermalSensors, fanMode: fanModeActive())
    }

    /// Called as a view that shows live thermal values appears and disappears. Appearing reads
    /// at once, so the view does not start from a reading up to 5 s old.
    func setShowsLiveThermal(_ shows: Bool, _ viewer: ThermalViewer) {
        if shows {
            if liveViewers.insert(viewer).inserted { refreshThermal() }
        } else {
            liveViewers.remove(viewer)
        }
    }

    private func refreshThermal() {
        readThermal()
        clock.didReadThermal(at: sources.uptime())
    }

    private func readThermal() {
        thermal = sources.thermal(includeThermalSensors)
        if !hasFans, !thermal.fans.isEmpty { hasFans = true }
    }

    /// The app's monitor: the history store in Application Support, IOKit, the SMC and the
    /// 1 s poll loop. Under a hosted test run the app must leave the user's data alone, so there
    /// it is inert: a store in memory, no readings, no polling.
    static func live() -> BatteryMonitor {
        if RunContext.isTestRun {
            return BatteryMonitor(container: makeContainer(inMemory: true), sources: .inert(), polls: false)
        }
        return BatteryMonitor(container: makeContainer(inMemory: false), sources: .live(), polls: true)
    }

    /// - Parameters:
    ///   - container: where history and PD events are kept; nil keeps them in memory only.
    ///   - polls: whether to read every second and on battery notifications. Without it the
    ///     monitor reads only when `tick()` is called.
    init(container: ModelContainer?, sources: Sources, defaults: UserDefaults = .standard, polls: Bool) {
        self.container = container
        self.sources = sources
        self.defaults = defaults
        hasChipSensorTable = sources.hasChipSensorTable
        launchDate = sources.now()
        launchUptime = sources.uptime()
        clock = SamplingClock(windowStart: launchUptime)
        snapshot = sources.battery(launchDate, false)
        // Read once now, so fan availability and the Cooling figures are right before the first tick.
        let firstThermal = sources.thermal(false)
        thermal = firstThermal
        hasFans = !firstThermal.fans.isEmpty
        clock.didReadThermal(at: launchUptime)
        loadHistory()
        loadEvents()
        loadIssueBaseline()
        guard polls else { return }
        subscribeToBatteryNotifications()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: Self.refreshInterval)
            }
        }
    }

    /// Path of the history database, shown in the UI.
    static var storeURL: URL {
        URL.applicationSupportDirectory.appending(path: "PowerScope", directoryHint: .isDirectory)
            .appending(path: "history.store")
    }

    /// Opens the history store. A hosted test run never gets the user's store, whatever is
    /// asked for: the test host is the app itself and would otherwise write into it.
    static func makeContainer(inMemory: Bool) -> ModelContainer? {
        let config: ModelConfiguration
        if inMemory || RunContext.isTestRun {
            config = ModelConfiguration(isStoredInMemoryOnly: true)
        } else {
            try? FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            config = ModelConfiguration(url: storeURL)
        }
        return try? ModelContainer(for: PowerSample.self, PDEvent.self, configurations: config)
    }

    // MARK: Sampling

    /// Called by the 1 s timer and by battery notifications; reads at most every 0.3 s.
    func tick() {
        let uptime = sources.uptime()
        let sinceLastRead = uptime - lastReadUptime
        // A clock that appears to have gone backwards must not hold the readings back.
        guard sinceLastRead < 0 || sinceLastRead >= 0.3 else { return }
        lastReadUptime = uptime
        let now = sources.now()
        snapshot = sources.battery(now, includeRawData)
        appendLive(snapshot)
        trackPowerDelivery(snapshot)
        let step = clock.step(now: uptime, demand: thermalDemand, hasBattery: snapshot.hasBattery)
        if step.dropStaleWindow {
            // After sleep or another long pause: readings from before it are not readings of now.
            window.removeAll()
            thermalWindow.removeAll()
        }
        if step.readThermal {
            readThermal()
            if snapshot.hasBattery { thermalWindow.append(thermal) }
        }

        guard snapshot.hasBattery else { return }
        window.append(snapshot)
        if step.flushHistory {
            flushWindow(endingAt: now)
        }
        if uptime - lastPruneUptime > 3600 { prune(now: now, uptime: uptime) }
    }

    /// Seconds since the battery gauge last published new values (`UpdateTime` is a Unix timestamp).
    var gaugeAge: TimeInterval? {
        snapshot.gaugeUpdateTime.map { max(0, snapshot.date.timeIntervalSince1970 - Double($0)) }
    }

    private func appendLive(_ s: BatterySnapshot) {
        live.append(LiveReading(date: s.date, systemInput: s.inputVoltageV, smcInput: s.smc.dcInVoltage,
                                contract: s.pd.contract.map { Double($0.voltage) / 1000 },
                                pack: s.voltageV, smcPack: s.smc.batteryVoltage))
        let cutoff = s.date.addingTimeInterval(-Self.liveWindow)
        // Readings dated after this one are left from before the system clock was set back.
        if let first = live.first, first.date < cutoff || first.date > s.date {
            live.removeAll { $0.date < cutoff || $0.date > s.date }
        }
    }

    private func flushWindow(endingAt end: Date) {
        defer { window.removeAll(); thermalWindow.removeAll() }
        guard let last = window.last else { return }

        func stats(_ values: [Double]) -> (avg: Double, min: Double, max: Double)? {
            guard let lo = values.min(), let hi = values.max() else { return nil }
            return (values.reduce(0, +) / Double(values.count), lo, hi)
        }
        // SMC B0AV updates every second; the gauge's Voltage only every few seconds, so
        // prefer SMC to catch real sags under load.
        let volts = stats(window.compactMap { $0.smc.batteryVoltage ?? $0.voltageV })
        let input = stats(window.compactMap(\.inputVoltageV))
        let avg = { (key: (BatterySnapshot) -> Double?) in stats(self.window.compactMap(key))?.avg }

        let thermalStats = Self.thermalStats(thermalWindow)

        let point = HistoryPoint(
            date: end,
            percent: Double(last.percent),
            voltage: volts?.avg ?? 0,
            current: avg(\.currentA) ?? 0,
            batteryPower: avg(\.batteryPowerW) ?? 0,
            inputPower: avg(\.inputPowerW) ?? 0,
            systemLoad: avg(\.systemLoadW) ?? 0,
            temperature: last.temperature,
            isCharging: last.isCharging,
            onExternalPower: last.externalConnected,
            voltageMin: volts?.min, voltageMax: volts?.max,
            inputVoltage: input?.avg, inputVoltageMin: input?.min, inputVoltageMax: input?.max,
            contractVoltage: last.pd.contract.map { Double($0.voltage) / 1000 },
            contractCurrent: last.pd.contract?.current.map { Double($0) / 1000 },
            chipTemperature: thermalStats.chip?.avg, chipTemperatureMin: thermalStats.chip?.min,
            chipTemperatureMax: thermalStats.chip?.max, fanPercent: thermalStats.fanPercent
        )
        // `points(since:)` searches by date: keep the order even if the system clock was set back.
        if let newest = history.last, newest.date > point.date {
            history.insert(point, at: history.partitioningIndex { $0.date > point.date })
        } else {
            history.append(point)
        }
        guard let context = container?.mainContext else { return }
        context.insert(PowerSample(point: point))
        try? context.save()
    }

    /// Chip temperature avg/min/max and mean fan position over one history window.
    nonisolated static func thermalStats(_ window: [ThermalSnapshot])
        -> (chip: (avg: Double, min: Double, max: Double)?, fanPercent: Double?) {
        let chips = window.compactMap(\.chipTemperature)
        let fans = window.compactMap(\.fanPercent)
        let chip = chips.min().flatMap { lo in
            chips.max().map { (avg: chips.reduce(0, +) / Double(chips.count), min: lo, max: $0) }
        }
        return (chip, fans.isEmpty ? nil : fans.reduce(0, +) / Double(fans.count))
    }

    // MARK: Power Delivery tracking

    private func trackPowerDelivery(_ s: BatterySnapshot) {
        let current = PDTrackingState(s.pd)
        let justConnected = previousExternal == false && s.externalConnected
        defer { previousTracking = current; previousExternal = s.externalConnected }
        guard trackingStarted else {
            trackingStarted = true
            record(PDEventDetector.started(s.pd), at: s.date)
            return
        }
        let detected = PDEventDetector.detect(previous: previousTracking, current: current,
                                              activePort: s.pd.activePort?.index ?? -1)
        for event in linkClassifier.classify(detected, at: s.date, externalConnected: s.externalConnected,
                                             externalJustConnected: justConnected) {
            record(event, at: s.date)
        }
    }

    /// Folds repeats of the same kind on the same port within the fold window into the latest event.
    private func record(_ event: DetectedPDEvent, at date: Date) {
        if let latest = events.first(where: { $0.kind == event.kind.rawValue && $0.port == event.port }),
           PDEventDetector.shouldFold(event, at: date, intoKind: latest.kind, port: latest.port, lastDate: latest.lastDate) {
            latest.count += event.count
            latest.lastDate = date
            latest.detail = event.detail
            latest.voltage = event.voltage
            latest.current = event.current
            events.sort { $0.lastDate > $1.lastDate }
        } else {
            let model = PDEvent(date: date, kind: event.kind, port: event.port, count: event.count,
                                detail: event.detail, voltage: event.voltage, current: event.current)
            events.insert(model, at: 0)
            container?.mainContext.insert(model)
            if events.count > Self.eventLimit { events.removeLast(events.count - Self.eventLimit) }
        }
        if event.kind.isProblem { problemTotal += event.count }
        try? container?.mainContext.save()
    }

    // MARK: Clearing issues

    private static let baselineKey = "pd.counterBaseline.v1"
    private static let clearedAtKey = "pd.issuesClearedAt"

    /// Deletes the PD timeline and resets the issue counts. The chip's own counters cannot be
    /// reset, so their current values become the baseline the app counts from.
    func clearIssues() {
        let now = sources.now()
        if let context = container?.mainContext {
            try? context.delete(model: PDEvent.self)
            try? context.save()
        }
        events.removeAll()
        problemTotal = 0
        counterBaseline = Dictionary(uniqueKeysWithValues: snapshot.pd.ports.map { ($0.index, $0.counters) })
        issuesClearedAt = now
        if let data = try? JSONEncoder().encode(Dictionary(uniqueKeysWithValues: counterBaseline.map { (String($0.key), $0.value) })) {
            defaults.set(data, forKey: Self.baselineKey)
        }
        defaults.set(now, forKey: Self.clearedAtKey)
        record(DetectedPDEvent(kind: .cleared, port: -1, count: 1, detail: "Timeline and issue counts reset",
                               voltage: snapshot.pd.contract?.voltage, current: snapshot.pd.contract?.current), at: now)
    }

    /// A controller's counters since the last clear.
    func countersSinceClear(_ port: PDPortState) -> PDCounters {
        port.counters.since(counterBaseline[port.index])
    }

    private func loadIssueBaseline() {
        issuesClearedAt = defaults.object(forKey: Self.clearedAtKey) as? Date
        guard let data = defaults.data(forKey: Self.baselineKey),
              let stored = try? JSONDecoder().decode([String: PDCounters].self, from: data) else { return }
        counterBaseline = Dictionary(uniqueKeysWithValues: stored.compactMap { key, value in Int(key).map { ($0, value) } })
    }

    /// Total count of link problems (reconnects, resets, rejects, source switches) in the given window.
    func problemCount(within seconds: TimeInterval) -> Int {
        let cutoff = snapshot.date.addingTimeInterval(-seconds)
        return events.filter { $0.eventKind.isProblem && $0.lastDate >= cutoff }.reduce(0) { $0 + $1.count }
    }

    // MARK: Notifications

    /// The battery driver posts general-interest messages when it publishes new data;
    /// reading on those messages catches changes between timer ticks.
    private func subscribeToBatteryNotifications() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(port, .main)
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { IONotificationPortDestroy(port); return }
        defer { IOObjectRelease(service) }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        if IOServiceAddInterestNotification(port, service, "IOGeneralInterest", batteryInterestCallback,
                                            refcon, &interestNotifier) == KERN_SUCCESS {
            notificationPort = port
        } else {
            IONotificationPortDestroy(port)
        }
    }

    // MARK: Persistence

    private func loadHistory() {
        guard let context = container?.mainContext else { return }
        let cutoff = launchDate.addingTimeInterval(-Self.retention)
        let descriptor = FetchDescriptor<PowerSample>(
            predicate: #Predicate { $0.timestamp >= cutoff },
            sortBy: [SortDescriptor(\.timestamp)]
        )
        history = (try? context.fetch(descriptor))?.map(\.point) ?? []
        prune(now: launchDate, uptime: launchUptime)
    }

    /// The in-memory timeline keeps this many rows; the store keeps them all.
    static let eventLimit = 300

    /// Every stored PD event, for export (the in-memory list keeps only the latest 300).
    func allEvents() -> [PDEvent] {
        guard let context = container?.mainContext else { return events }
        return (try? context.fetch(FetchDescriptor<PDEvent>(sortBy: [SortDescriptor(\.firstDate)]))) ?? events
    }

    private func loadEvents() {
        guard let context = container?.mainContext else { return }
        var descriptor = FetchDescriptor<PDEvent>(sortBy: [SortDescriptor(\.lastDate, order: .reverse)])
        descriptor.fetchLimit = Self.eventLimit
        events = (try? context.fetch(descriptor)) ?? []
        refreshProblemTotal()
    }

    /// Recounts the problems from the store, so the total covers rows the timeline has dropped.
    private func refreshProblemTotal() {
        let stored = try? container?.mainContext.fetch(FetchDescriptor<PDEvent>())
        problemTotal = (stored ?? events).filter(\.eventKind.isProblem).reduce(0) { $0 + $1.count }
    }

    /// The date retention counts back from: the wall clock, but never later than the launch
    /// date plus the monotonic time run since. Pruning deletes for good, so it must not trust
    /// a system date that jumped ahead while the app runs (set by hand, a bad time sync):
    /// against such a date the whole history would look older than the retention period.
    /// A clock set back only makes pruning keep more.
    nonisolated static func pruneReference(now: Date, launchDate: Date, sinceLaunch: TimeInterval) -> Date {
        min(now, launchDate.addingTimeInterval(max(0, sinceLaunch)))
    }

    private func prune(now: Date, uptime: TimeInterval) {
        lastPruneUptime = uptime
        let reference = Self.pruneReference(now: now, launchDate: launchDate, sinceLaunch: uptime - launchUptime)
        let cutoff = reference.addingTimeInterval(-Self.retention)
        history.removeAll { $0.date < cutoff }
        events.removeAll { $0.lastDate < cutoff }
        guard let context = container?.mainContext else { return }
        try? context.delete(model: PowerSample.self, where: #Predicate { $0.timestamp < cutoff })
        try? context.delete(model: PDEvent.self, where: #Predicate { $0.lastDate < cutoff })
        try? context.save()
        refreshProblemTotal()
    }

    /// Deletes every stored sample and starts the charts again from now. The PD timeline and
    /// issue counts are kept; they have their own clear.
    ///
    /// Throws when the store could not be emptied. Nothing is cleared in that case, so the
    /// charts never show an empty history that would come back at the next launch.
    func clearHistory() throws {
        if let context = container?.mainContext {
            try Self.deleteAllSamples(in: context)
        }
        history.removeAll()
        window.removeAll()
        thermalWindow.removeAll()
        clock.restartWindow(at: sources.uptime())
    }

    nonisolated static func deleteAllSamples(in context: ModelContext) throws {
        do {
            try context.delete(model: PowerSample.self)
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    func points(since start: Date) -> ArraySlice<HistoryPoint> {
        let index = history.partitioningIndex { $0.date >= start }
        return history[index...]
    }
}

/// C callback for IOServiceAddInterestNotification; delivered on the main queue.
private nonisolated func batteryInterestCallback(refcon: UnsafeMutableRawPointer?, service: io_service_t,
                                                 messageType: UInt32, argument: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    // Pass the address as an integer: a raw pointer is not Sendable.
    let address = UInt(bitPattern: refcon)
    MainActor.assumeIsolated {
        guard let pointer = UnsafeMutableRawPointer(bitPattern: address) else { return }
        Unmanaged<BatteryMonitor>.fromOpaque(pointer).takeUnretainedValue().tick()
    }
}

private extension Array {
    /// Binary search for the first index whose element satisfies a monotonic predicate.
    func partitioningIndex(where belongs: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if belongs(self[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}
