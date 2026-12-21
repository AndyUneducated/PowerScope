import Foundation

/// What the app asked the helper for.
nonisolated enum FanRequest: Equatable, Sendable {
    case automatic
    /// `percent` of each fan's own min–max range, held until `until`.
    case manual(percent: Double, until: Date)
}

/// Why the helper handed the fans back to macOS.
nonisolated enum RevertReason: String, Sendable {
    case expired, noHeartbeat, sleep, overheat, terminated, startup
}

/// The helper's safety rules as a pure state machine: inputs are time, heartbeats, sleep and
/// the chip temperature; the output is "keep the request" or a reason to return to automatic.
/// The helper owns the clock and the SMC writes; this type owns every decision.
nonisolated struct FanSafety {
    static let heartbeatTimeout: TimeInterval = 10
    static let overheatCelsius = 95.0
    static let overheatHold: TimeInterval = 10
    static let maxDuration: TimeInterval = 3600

    private(set) var request: FanRequest = .automatic
    var lastHeartbeat: Date
    /// Start of the current run of readings at or above `overheatCelsius`.
    var hotSince: Date?
    /// Start of the current run of missing chip readings (treated as unsafe below 100 %).
    var blindSince: Date?

    init(now: Date) {
        lastHeartbeat = now
    }

    /// Takes a new request. Clamps percent to 0…100 (NaN → 0) and `until` to `now + maxDuration`.
    /// Counts as a heartbeat and restarts the overheat timer.
    mutating func apply(_ r: FanRequest, now: Date) {
        switch r {
        case .automatic:
            request = .automatic
        case let .manual(percent, until):
            let p = percent.isNaN ? 0 : Swift.min(Swift.max(percent, 0), 100)
            request = .manual(percent: p, until: Swift.min(until, now.addingTimeInterval(Self.maxDuration)))
        }
        lastHeartbeat = now
        hotSince = nil
        blindSince = nil
    }

    mutating func heartbeat(now: Date) {
        lastHeartbeat = now
    }

    /// Called once per second. A nil `chipTemperature` (unreadable, or a model without a sensor
    /// table) for `overheatHold` seconds below 100 % also reverts with `.overheat`. Returns a reason when the fans must go back to automatic; the
    /// request is then already `.automatic`. Never returns a reason in `.automatic`.
    mutating func tick(now: Date, chipTemperature: Double?) -> RevertReason? {
        guard case let .manual(percent, until) = request else {
            hotSince = nil
            blindSince = nil
            return nil
        }
        if now >= until { return revert(.expired) }
        if now.timeIntervalSince(lastHeartbeat) > Self.heartbeatTimeout { return revert(.noHeartbeat) }

        // Full speed is already the most cooling a manual setting can give; only a slower
        // setting hands back to macOS when the chip stays hot, or cannot be seen at all.
        guard percent < 100 else {
            hotSince = nil
            blindSince = nil
            return nil
        }
        if let t = chipTemperature {
            blindSince = nil
            hotSince = t >= Self.overheatCelsius ? (hotSince ?? now) : nil
        } else {
            // A missing reading neither clears nor starts the hot run; it starts its own.
            blindSince = blindSince ?? now
            if let blindSince, now.timeIntervalSince(blindSince) >= Self.overheatHold { return revert(.overheat) }
        }
        if let hotSince, now.timeIntervalSince(hotSince) >= Self.overheatHold { return revert(.overheat) }
        return nil
    }

    /// The Mac is about to sleep.
    mutating func willSleep() -> RevertReason? {
        guard case .manual = request else { return nil }
        return revert(.sleep)
    }

    private mutating func revert(_ reason: RevertReason) -> RevertReason {
        request = .automatic
        hotSince = nil
        blindSince = nil
        return reason
    }

    // MARK: - Fan arithmetic

    /// `percent` (clamped to 0…100) of a fan's own min–max range, in rpm.
    static func targetRPM(percent: Double, min: Double, max: Double) -> Double {
        let p = percent.isNaN ? 0 : Swift.min(Swift.max(percent, 0), 100)
        return min + p / 100 * (max - min)
    }

    /// Self-test target: 25 % or 75 % of the range, whichever is farther from `current`, so a
    /// working write moves the fan by a clear margin (a stopped fan takes ~7 s to spin up).
    static func selfTestTarget(current: Double, min: Double, max: Double) -> Double {
        let low = targetRPM(percent: 25, min: min, max: max)
        let high = targetRPM(percent: 75, min: min, max: max)
        return abs(high - current) >= abs(low - current) ? high : low
    }
}

/// Readings taken once per second during one self-test method. Passes when the fan moved at
/// least `minimumMove` rpm toward the target and the mode key read manual (1) at every sample.
nonisolated struct SelfTestTrial {
    static let minimumMove = 300.0
    static let hold: TimeInterval = 12

    let baseline: Double
    let target: Double
    private(set) var bestToward = 0.0
    private(set) var modeHeld = true
    private(set) var samples = 0

    init(baseline: Double, target: Double) {
        self.baseline = baseline
        self.target = target
    }

    mutating func record(actual: Double?, mode: Double?) {
        samples += 1
        if mode != 1 { modeHeld = false }
        if let actual {
            let direction: Double = target >= baseline ? 1 : -1
            bestToward = Swift.max(bestToward, (actual - baseline) * direction)
        }
    }

    /// The mode key stopped reading manual: no point holding any longer.
    var failedEarly: Bool { !modeHeld }

    var passed: Bool { samples > 0 && modeHeld && bestToward >= Self.minimumMove }
}
