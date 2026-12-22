import Foundation

/// What wants live (1 Hz) chip temperature and fan readings right now. Without any of these the
/// SMC is read every 5 s, which is all the history needs.
nonisolated struct ThermalDemand: Equatable, Sendable {
    /// The Cooling page is on screen.
    var coolingPage = false
    /// The menu bar panel is open.
    var panel = false
    /// Raw Data is on screen (it also lists every sensor).
    var rawData = false
    /// Manual or Boost runs: the countdown and fan speeds should follow along.
    var fanMode = false

    var needsLive: Bool { coolingPage || panel || rawData || fanMode }

    /// Seconds between SMC thermal reads.
    var interval: TimeInterval { needsLive ? 1 : SamplingClock.historyInterval }
}

/// Decides, tick by tick, whether `BatteryMonitor` reads the SMC's temperatures and fans and
/// whether it closes the current 5 s history window. A closing window always gets a fresh
/// thermal reading, so the history keeps its chip and fan values at the slow cadence.
nonisolated struct SamplingClock: Sendable {
    static let historyInterval: TimeInterval = 5
    /// Ticks come about a second apart, give or take; a read or flush this early still counts.
    static let slack: TimeInterval = 0.25

    struct Step: Equatable, Sendable {
        var readThermal: Bool
        var flushHistory: Bool
    }

    private(set) var windowStart: Date
    private(set) var lastThermalRead = Date.distantPast

    init(windowStart: Date) {
        self.windowStart = windowStart
    }

    mutating func step(now: Date, demand: ThermalDemand, hasBattery: Bool) -> Step {
        let flush = hasBattery && now.timeIntervalSince(windowStart) >= Self.historyInterval - Self.slack
        let read = flush || now.timeIntervalSince(lastThermalRead) >= demand.interval - Self.slack
        if read { lastThermalRead = now }
        if flush { windowStart = now }
        return Step(readThermal: read, flushHistory: flush)
    }

    /// A reading taken outside `step` (a view that just started showing live values).
    mutating func didReadThermal(at date: Date) {
        lastThermalRead = date
    }

    mutating func restartWindow(at date: Date) {
        windowStart = date
    }
}
