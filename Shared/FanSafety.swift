import Foundation

/// What the app asked the helper for.
nonisolated enum FanRequest: Equatable, Sendable {
    case automatic
    /// `percent` of each fan's own min–max range. `until` is the wall-clock time shown to the
    /// user; the helper times the request on a monotonic clock (`FanSafety.deadline`).
    case manual(percent: Double, until: Date)
}

/// Why the helper handed the fans back to macOS.
nonisolated enum RevertReason: String, Sendable {
    case expired, noHeartbeat, sleep, overheat, terminated, startup
}

/// The helper's safety rules as a pure state machine: inputs are time, heartbeats, sleep and
/// the chip temperature; the output is "keep the request" or a reason to return to automatic.
/// The helper owns the clock and the SMC writes; this type owns every decision.
///
/// Every `now` is a reading of a monotonic clock in seconds (`FanEngine.monotonicNow` in the
/// helper), never the wall clock: setting the date must not move a deadline. The only `Date` is
/// the `until` kept in `request` for the app to display. Time seen going backwards (which a
/// monotonic clock never does) reverts at the next `tick`.
nonisolated struct FanSafety {
    static let heartbeatTimeout: TimeInterval = 10
    static let overheatCelsius = 95.0
    static let overheatHold: TimeInterval = 10
    static let maxDuration: TimeInterval = 3600

    private(set) var request: FanRequest = .automatic
    /// When the manual request expires, on the monotonic clock. Nil in automatic.
    private(set) var deadline: TimeInterval?
    var lastHeartbeat: TimeInterval
    /// Start of the current run of readings at or above `overheatCelsius`.
    var hotSince: TimeInterval?
    /// Start of the current run of missing chip readings (treated as unsafe below 100 %).
    var blindSince: TimeInterval?
    /// The latest time seen, and whether a later call brought an earlier one.
    private var latest: TimeInterval
    private var timeWentBack = false

    init(now: TimeInterval) {
        lastHeartbeat = now
        latest = now
    }

    /// Back to automatic. Counts as a heartbeat and clears both holds.
    mutating func setAutomatic(now: TimeInterval) {
        request = .automatic
        deadline = nil
        lastHeartbeat = now
        hotSince = nil
        blindSince = nil
        latest = now
        timeWentBack = false
    }

    /// Takes a manual request for `seconds` from `now`. Clamps percent to 0…100 (NaN → 0) and
    /// `seconds` to 0…`maxDuration` (NaN → 0). `wallClock` is the current date, used only for
    /// the `until` shown to the user. Counts as a heartbeat.
    ///
    /// A request below 100 % keeps a running overheat or blind-sensor hold: re-sending a low
    /// speed must not postpone the revert. Only full speed (or automatic) clears them.
    mutating func setManual(percent: Double, seconds: TimeInterval, now: TimeInterval, wallClock: Date) {
        let p = percent.isNaN ? 0 : Swift.min(Swift.max(percent, 0), 100)
        let duration = seconds.isNaN ? 0 : Swift.min(Swift.max(seconds, 0), Self.maxDuration)
        request = .manual(percent: p, until: wallClock.addingTimeInterval(duration))
        deadline = now + duration
        lastHeartbeat = now
        if p >= 100 {
            hotSince = nil
            blindSince = nil
        }
        observe(now)
    }

    mutating func heartbeat(now: TimeInterval) {
        lastHeartbeat = now
        observe(now)
    }

    /// Called once per second. Returns a reason when the fans must go back to automatic; the
    /// request is then already `.automatic`. Never returns a reason in `.automatic`.
    ///
    /// Below 100 %, a nil `chipTemperature` (unreadable, or a model without a sensor table) for
    /// `overheatHold` seconds reverts with `.overheat`, like a hot chip does. Time that went
    /// backwards since an earlier call reverts with `.noHeartbeat`: no timer can be trusted.
    mutating func tick(now: TimeInterval, chipTemperature: Double?) -> RevertReason? {
        observe(now)
        latest = now
        guard case let .manual(percent, _) = request, let deadline else {
            hotSince = nil
            blindSince = nil
            timeWentBack = false
            return nil
        }
        if timeWentBack { return revert(.noHeartbeat) }
        if now >= deadline { return revert(.expired) }
        if now - lastHeartbeat > Self.heartbeatTimeout { return revert(.noHeartbeat) }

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
            if let blindSince, now - blindSince >= Self.overheatHold { return revert(.overheat) }
        }
        if let hotSince, now - hotSince >= Self.overheatHold { return revert(.overheat) }
        return nil
    }

    /// The Mac is about to sleep.
    mutating func willSleep() -> RevertReason? {
        guard case .manual = request else { return nil }
        return revert(.sleep)
    }

    private mutating func observe(_ now: TimeInterval) {
        if now < latest { timeWentBack = true } else { latest = now }
    }

    private mutating func revert(_ reason: RevertReason) -> RevertReason {
        request = .automatic
        deadline = nil
        hotSince = nil
        blindSince = nil
        timeWentBack = false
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

    /// A fan count from a raw `FNum` reading: nil when it is not a number, otherwise clamped to
    /// 0…`maxFans`, so a corrupt key can neither trap the conversion nor start a huge loop.
    static func fanCount(_ raw: Double) -> Int? {
        guard raw.isFinite else { return nil }
        return Int(Swift.min(Swift.max(raw, 0), Double(maxFans)))
    }

    static let maxFans = 16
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
