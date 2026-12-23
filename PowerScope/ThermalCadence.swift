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

/// Seconds on a clock that only moves forward and keeps counting while the Mac sleeps. Unlike
/// `Date` it does not follow changes to the system clock, so throttles and the sampling cadence
/// measure with it and `Date` is kept for timestamps.
nonisolated enum Monotonic {
    static func now() -> TimeInterval {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }
}

/// Decides, tick by tick, whether `BatteryMonitor` reads the SMC's temperatures and fans and
/// whether it closes the current 5 s history window. A closing window always gets a fresh
/// thermal reading, so the history keeps its chip and fan values at the slow cadence.
///
/// Times are `Monotonic` seconds, not dates: a changed system clock neither stalls nor
/// hurries the cadence.
nonisolated struct SamplingClock: Sendable {
    static let historyInterval: TimeInterval = 5
    /// Ticks come about a second apart, give or take; a read or flush this early still counts.
    static let slack: TimeInterval = 0.25

    /// A pause between ticks longer than this (sleep, a stalled process) ends the open window:
    /// what it collected is from before the pause and must not be stored as a reading of now.
    static let staleGap: TimeInterval = 10

    struct Step: Equatable, Sendable {
        var readThermal: Bool
        var flushHistory: Bool
        /// The readings collected so far are from before a long pause: discard them. The
        /// window has been restarted at this tick.
        var dropStaleWindow = false
    }

    private(set) var windowStart: TimeInterval
    private var lastThermalRead: TimeInterval?
    private var lastStep: TimeInterval

    init(windowStart: TimeInterval) {
        self.windowStart = windowStart
        lastStep = windowStart
    }

    mutating func step(now: TimeInterval, demand: ThermalDemand, hasBattery: Bool) -> Step {
        let stale = now - lastStep > Self.staleGap
        lastStep = now
        if stale { windowStart = now }
        let flush = hasBattery && now - windowStart >= Self.historyInterval - Self.slack
        let read = flush || lastThermalRead.map { now - $0 >= demand.interval - Self.slack } ?? true
        if read { lastThermalRead = now }
        if flush { windowStart = now }
        return Step(readThermal: read, flushHistory: flush, dropStaleWindow: stale)
    }

    /// A reading taken outside `step` (a view that just started showing live values).
    mutating func didReadThermal(at time: TimeInterval) {
        lastThermalRead = time
    }

    mutating func restartWindow(at time: TimeInterval) {
        windowStart = time
    }
}
