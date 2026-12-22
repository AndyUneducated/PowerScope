import Foundation
import os

nonisolated let fanHelperLog = Logger(subsystem: "local.powerscope.fanhelper", category: "helper")

/// The SMC operations `FanEngine` needs; `SMCWriter` in the helper, a fake in tests.
protocol FanSMCWriting: AnyObject {
    func exists(_ key: String) -> Bool
    func read(_ key: String) -> Double?
    func writeUInt8(_ key: String, _ value: UInt8) throws
    func writeFloat(_ key: String, _ value: Double) throws
}

/// Owns the fans while the helper runs. Compiled into the app only so it can be unit-tested; only
/// the helper drives real fans with it. Everything runs on the main actor (in the helper, the main
/// dispatch queue): the 1 Hz tick, XPC requests, sleep/wake and SIGTERM, so SMC writes never
/// interleave. Decisions about reverting come from `FanSafety`; this class does the I/O and makes
/// sure a revert actually lands (`needsRevert` until a read confirms every fan is automatic).
final class FanEngine {
    private let writer: FanSMCWriting
    private let chipTemperature: () -> Double?
    private let now: () -> Date
    private let saveMethod: (String?) -> Void
    private var safety: FanSafety
    private var lastRevert: RevertReason?
    private(set) var writeMethod: String?
    /// The last return to automatic failed or could not be confirmed; `tick` retries it.
    private(set) var needsRevert = false
    /// Consecutive failed retries from `tick`, and when the last one ran.
    private var failedRetries = 0
    private var lastRetry: Date?
    /// Most fans `setManual` has ever written, so a revert covers them even if `FNum` misreads.
    private var lastWrittenCount = 0
    /// `Ftst` was set to 1 by this process and not yet cleared.
    private var ftstSet = false
    private var selfTestRunning = false
    private var runningSelfTest: Task<String?, Never>?
    /// Bumped to cancel a running self-test (by setAutomatic, sleep, wake or termination).
    private var selfTestGeneration = 0

    init(writer: FanSMCWriting, chipTemperature: @escaping () -> Double?, now: @escaping () -> Date = { Date() },
         storedMethod: String?, saveMethod: @escaping (String?) -> Void) {
        self.writer = writer
        self.chipTemperature = chipTemperature
        self.now = now
        self.saveMethod = saveMethod
        safety = FanSafety(now: now())
        writeMethod = storedMethod
    }

    // MARK: Lifecycle

    /// On start, every fan is written back to automatic, whatever it reads (a crashed or killed
    /// helper, or another tool, may have left one in manual). `.startup` is recorded only when a
    /// fan definitely read manual.
    func start() {
        let seenManual = definitelyManual()
        writeAutomatic()
        if seenManual { record(.startup) }
    }

    /// Called once per second. In manual, applies the safety rules. In automatic it writes
    /// nothing, except to finish PowerScope's own revert that has not yet been confirmed
    /// (`needsRevert`): every tick for the first `fastRetries` failures, then every
    /// `slowRetryInterval` seconds, without ever giving up. A fan another app puts in manual is
    /// left alone.
    func tick() {
        if case let .manual(percent, _) = safety.request {
            // Full speed ignores the chip temperature (`FanSafety.tick`), so skip the SMC read.
            let chip = percent < 100 ? chipTemperature() : nil
            if let reason = safety.tick(now: now(), chipTemperature: chip) { revert(reason) }
            return
        }
        guard needsRevert, !selfTestRunning else { return }
        let time = now()
        if failedRetries >= Self.fastRetries, let lastRetry,
           time.timeIntervalSince(lastRetry) < Self.slowRetryInterval { return }
        lastRetry = time
        if writeAutomatic() != nil {
            failedRetries += 1
            if failedRetries == Self.fastRetries {
                fanHelperLog.fault("revert still unconfirmed after \(Self.fastRetries) retries; retrying every \(Int(Self.slowRetryInterval)) s")
            }
        }
    }

    static let fastRetries = 60
    static let slowRetryInterval: TimeInterval = 10

    func willSleep() {
        cancelSelfTest()
        let reason = safety.willSleep()
        writeAutomatic()
        if let reason { record(reason) }
    }

    /// Always writes automatic (idempotent), so a failed read cannot skip it.
    func didWake() {
        cancelSelfTest()
        if case .manual = safety.request {
            revert(.sleep)
        } else {
            writeAutomatic()
        }
    }

    /// SIGTERM: back to automatic (a few attempts, since nothing retries after exit), then the
    /// caller exits.
    func terminate() {
        cancelSelfTest()
        safety.apply(.automatic, now: now())
        for attempt in 0 ..< 3 {
            if attempt > 0 { usleep(100_000) }
            if writeAutomatic() == nil { break }
        }
        record(.terminated)
    }

    // MARK: Requests

    func setAutomatic() -> String? {
        cancelSelfTest()
        safety.apply(.automatic, now: now())
        lastRevert = nil
        return writeAutomatic()
    }

    func setManual(percent: Double, seconds: Double) -> String? {
        guard percent.isFinite, seconds.isFinite, seconds > 0 else { return "Invalid request." }
        guard !selfTestRunning else { return "The fan self-test is still running." }
        guard let method = writeMethod else { return "Fan control has not passed the self-test on this Mac." }
        // Below full speed the overheat guard must be able to see the chip.
        if percent < 100, chipTemperature() == nil {
            return "The chip temperature cannot be read on this Mac, so only full speed is available."
        }

        // Read every fan's limits before writing anything.
        guard let fans = readFanCount() else { return "Could not read the number of fans." }
        guard fans > 0 else { return "No fans found." }
        var limits: [(min: Double, max: Double)] = []
        for fan in 0 ..< fans {
            guard let mn = writer.read("F\(fan)Mn"), let mx = writer.read("F\(fan)Mx"),
                  mn.isFinite, mx.isFinite, mn > 0, mx > mn
            else { return "Could not read the limits of fan \(fan)." }
            limits.append((mn, mx))
        }

        let start = now()
        safety.apply(.manual(percent: percent, until: start.addingTimeInterval(seconds)), now: start)
        guard case let .manual(clamped, _) = safety.request else { return "Invalid request." }
        lastWrittenCount = max(lastWrittenCount, limits.count)
        do {
            if method == "ftst" {
                ftstSet = true
                try writer.writeUInt8("Ftst", 1)
            }
            for (fan, limit) in limits.enumerated() {
                try writer.writeUInt8("F\(fan)md", 1)
                try writer.writeFloat("F\(fan)Tg", FanSafety.targetRPM(percent: clamped, min: limit.min, max: limit.max))
            }
        } catch {
            safety.apply(.automatic, now: now())
            writeAutomatic()
            fanHelperLog.error("setManual failed: \(String(describing: error), privacy: .public)")
            return "Could not set the fans: \(error)"
        }
        needsRevert = false
        failedRetries = 0
        lastRetry = nil
        lastRevert = nil
        return nil
    }

    func heartbeat() {
        safety.heartbeat(now: now())
    }

    func status() -> FanHelperStatus {
        var status = FanHelperStatus(version: FanHelperProtocol.version, mode: "automatic", percent: nil,
                                     until: nil, lastRevert: lastRevert?.rawValue, writeMethod: writeMethod)
        if case let .manual(percent, until) = safety.request {
            status.mode = "manual"
            status.percent = percent
            status.until = until
        }
        return status
    }

    // MARK: Self-test

    /// Tries the plain method, then `Ftst` (only if the key exists). Returns the first that moved
    /// fan 0, or nil. Always ends in automatic. A cancelled run returns nil and keeps the stored
    /// method unchanged. A call while a test is running waits for that test's result.
    func selfTest() async -> String? {
        if let running = runningSelfTest { return await running.value }
        let task = Task { await runSelfTest() }
        runningSelfTest = task
        let result = await task.value
        runningSelfTest = nil
        return result
    }

    private func runSelfTest() async -> String? {
        if case .manual = safety.request { safety.apply(.automatic, now: now()) }
        writeAutomatic()

        selfTestRunning = true
        selfTestGeneration += 1
        let generation = selfTestGeneration
        defer { selfTestRunning = false }

        var found: String?
        for method in ["plain", "ftst"] {
            if method == "ftst", !writer.exists("Ftst") { continue }
            let passed = await trial(method: method, generation: generation)
            writeAutomatic()
            guard generation == selfTestGeneration else { return nil }
            fanHelperLog.notice("self-test \(method, privacy: .public): \(passed ? "works" : "does not work", privacy: .public)")
            if passed { found = method; break }
            // Let the fan settle under automatic control before the next method.
            try? await Task.sleep(for: .seconds(5))
            guard generation == selfTestGeneration else { return nil }
        }
        writeMethod = found
        saveMethod(found)
        return found
    }

    /// One method on fan 0: manual at the 25 % / 75 % point farther from the current speed,
    /// held up to `SelfTestTrial.hold` seconds and sampled once per second.
    private func trial(method: String, generation: Int) async -> Bool {
        guard (readFanCount() ?? 0) > 0, let ac0 = writer.read("F0Ac"),
              let mn = writer.read("F0Mn"), let mx = writer.read("F0Mx"),
              mn.isFinite, mx.isFinite, mn > 0, mx > mn
        else { return false }
        let target = FanSafety.selfTestTarget(current: ac0, min: mn, max: mx)
        lastWrittenCount = max(lastWrittenCount, 1)
        do {
            if method == "ftst" {
                ftstSet = true
                try writer.writeUInt8("Ftst", 1)
            }
            try writer.writeUInt8("F0md", 1)
            try writer.writeFloat("F0Tg", target)
        } catch {
            fanHelperLog.error("self-test \(method, privacy: .public) write failed: \(String(describing: error), privacy: .public)")
            return false
        }

        var result = SelfTestTrial(baseline: ac0, target: target)
        let clock = ContinuousClock()
        let start = clock.now
        for second in 1 ... Int(SelfTestTrial.hold) {
            try? await clock.sleep(until: start.advanced(by: .seconds(second)))
            guard generation == selfTestGeneration else { return false }
            result.record(actual: writer.read("F0Ac"), mode: writer.read("F0md"))
            if result.failedEarly { return false }
        }
        return result.passed
    }

    private func cancelSelfTest() {
        selfTestGeneration += 1
    }

    // MARK: Writes

    private func revert(_ reason: RevertReason) {
        safety.apply(.automatic, now: now())
        writeAutomatic()
        record(reason)
    }

    private func record(_ reason: RevertReason) {
        lastRevert = reason
        fanHelperLog.notice("returned fans to automatic: \(reason.rawValue, privacy: .public)")
    }

    /// `FNum`, or nil when the key exists but cannot be read. A Mac without the key has no fans.
    private func readFanCount() -> Int? {
        guard writer.exists("FNum") else { return 0 }
        return writer.read("FNum").map { max(Int($0), 0) }
    }

    /// `F<n>md = 0` for `max(FNum, fans ever written)` fans, then `Ftst = 0` if this process set
    /// it, the stored method uses it, or it does not read 0; then reads every key back. Idempotent.
    /// Any failure (including an unreadable `FNum`) sets `needsRevert` so `tick` tries again; only
    /// a clean read-back clears it. Returns an error message on failure.
    @discardableResult
    private func writeAutomatic() -> String? {
        var failures: [String] = []
        let fnum = readFanCount()
        if fnum == nil { failures.append("FNum unreadable") }
        let count = max(fnum ?? 0, lastWrittenCount)
        for fan in 0 ..< count {
            do { try writer.writeUInt8("F\(fan)md", 0) } catch { failures.append("F\(fan)md: \(error)") }
        }
        let clearFtst = writer.exists("Ftst") && (ftstSet || writeMethod == "ftst" || writer.read("Ftst") != 0)
        if clearFtst {
            do { try writer.writeUInt8("Ftst", 0) } catch { failures.append("Ftst: \(error)") }
        }
        // Verify: a write that "succeeded" but did not take still counts as a failure.
        for fan in 0 ..< count where writer.read("F\(fan)md") != 0 {
            failures.append("F\(fan)md does not read 0")
        }
        if clearFtst {
            if writer.read("Ftst") == 0 { ftstSet = false } else { failures.append("Ftst does not read 0") }
        }

        guard !failures.isEmpty else {
            if needsRevert { fanHelperLog.notice("fans confirmed automatic after a failed revert") }
            needsRevert = false
            failedRetries = 0
            lastRetry = nil
            return nil
        }
        let message = failures.joined(separator: "; ")
        if !needsRevert { fanHelperLog.fault("restoring automatic failed, will retry: \(message, privacy: .public)") }
        needsRevert = true
        return "Could not return the fans to automatic: \(message)"
    }

    /// Some fan (or `Ftst`) definitely reads non-zero.
    private func definitelyManual() -> Bool {
        let count = max(readFanCount() ?? 0, lastWrittenCount)
        let fan = (0 ..< count).contains { (writer.read("F\($0)md") ?? 0) != 0 }
        return fan || (writer.read("Ftst") ?? 0) != 0
    }
}
