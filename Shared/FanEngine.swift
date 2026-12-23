import Foundation
import os

nonisolated let fanHelperLog = Logger(subsystem: "local.powerscope.fanhelper", category: "helper")

/// The SMC operations `FanEngine` needs; `SMCWriter` in the helper, a fake in tests.
protocol FanSMCWriting: AnyObject {
    /// False while the SMC connection could not be opened; nothing can then be read or written.
    var isAvailable: Bool { get }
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
    /// Monotonic seconds: every timer here and in `FanSafety` runs on it.
    private let now: () -> TimeInterval
    /// The date, only for the `until` reported in `status()`.
    private let wallClock: () -> Date
    /// Blocks for the given seconds (between retries in `terminate` and `setManual`).
    private let pause: (TimeInterval) -> Void
    /// Suspends for the given seconds (the self-test).
    private let sleep: (TimeInterval) async -> Void
    private let saveMethod: (String?) -> Void
    private var safety: FanSafety
    private var lastRevert: RevertReason?
    private(set) var writeMethod: String?
    /// The last return to automatic failed or could not be confirmed; `tick` retries it.
    private(set) var needsRevert = false
    /// Consecutive failed retries from `tick`, and when the last one ran.
    private var failedRetries = 0
    private var lastRetry: TimeInterval?
    /// Most fans `setManual` has ever written, so a revert covers them even if `FNum` misreads.
    private var lastWrittenCount = 0
    /// `Ftst` was set to 1 by this process and not yet cleared.
    private var ftstSet = false
    /// Between "will sleep" and "did wake": nothing may put a fan in manual.
    private var sleeping = false
    /// "md" or "Md" once one of `F0md` / `F0Md` has been seen to exist (`modeKey`).
    private var modeSuffix: String?
    /// The self-test that is queued, running or winding down after a cancel, with the
    /// generation it was started under.
    private var selfTestRun: (generation: Int, task: Task<String?, Never>)?
    /// Bumped to cancel a self-test (by setAutomatic, sleep, wake or termination).
    private var selfTestGeneration = 0

    init(writer: FanSMCWriting, chipTemperature: @escaping () -> Double?,
         now: @escaping () -> TimeInterval = FanEngine.monotonicNow,
         wallClock: @escaping () -> Date = { Date() },
         pause: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
         sleep: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
         storedMethod: String?, saveMethod: @escaping (String?) -> Void) {
        self.writer = writer
        self.chipTemperature = chipTemperature
        self.now = now
        self.wallClock = wallClock
        self.pause = pause
        self.sleep = sleep
        self.saveMethod = saveMethod
        safety = FanSafety(now: now())
        writeMethod = storedMethod
    }

    /// Seconds on a clock that only moves forward and that setting the date cannot move
    /// (`CLOCK_MONOTONIC_RAW`; it keeps counting during sleep, which only makes a request end
    /// sooner, and sleep reverts anyway).
    nonisolated static func monotonicNow() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }

    // MARK: Lifecycle

    /// On start, every fan is written back to automatic, whatever it reads (a crashed or killed
    /// helper may have left one in manual), and a non-zero `Ftst` is cleared. This happens at
    /// every helper launch, so it also takes a fan back from another fan tool that set it before
    /// the helper started. `.startup` is recorded only when a fan definitely read manual.
    func start() {
        let seenManual = definitelyManual()
        writeAutomatic()
        if seenManual { record(.startup) }
    }

    /// Called once per second. In manual, applies the safety rules. In automatic it writes
    /// nothing, except to finish PowerScope's own revert that has not yet been confirmed
    /// (`needsRevert`): every tick for the first `fastRetries` failures, then every
    /// `slowRetryInterval` seconds, without ever giving up. Apart from that (and from `start`), a
    /// fan another app puts in manual while the helper runs is left alone.
    func tick() {
        let time = now()
        if case let .manual(percent, _) = safety.request {
            // Full speed ignores the chip temperature (`FanSafety.tick`), so skip the SMC read.
            let chip = percent < 100 ? chipTemperature() : nil
            if let reason = safety.tick(now: time, chipTemperature: chip) { revert(reason) }
            return
        }
        _ = safety.tick(now: time, chipTemperature: nil)
        guard needsRevert, selfTestRun == nil else { return }
        // A clock that went backwards must not postpone the retry.
        if failedRetries >= Self.fastRetries, let lastRetry,
           time >= lastRetry, time - lastRetry < Self.slowRetryInterval { return }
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

    /// How long `terminate` keeps trying, well under the 20 s launchd allows before SIGKILL.
    static let terminateBudget: TimeInterval = 5
    static let terminateRetryPause: TimeInterval = 0.1
    /// How long `setManual` waits for the mode write after `Ftst = 1` (it blocks the main queue,
    /// and the app gives a request 5 s). The self-test waits exactly as long, so it cannot
    /// pass on a Mac where every later request would then give up too early.
    static let ftstWait: TimeInterval = 4
    static let ftstSelfTestWait: TimeInterval = ftstWait
    static let ftstRetryPause: TimeInterval = 0.1

    func willSleep() {
        sleeping = true
        cancelSelfTest()
        let reason = safety.willSleep()
        writeAutomatic()
        if let reason { record(reason) }
    }

    /// Always writes automatic (idempotent), so a failed read cannot skip it.
    func didWake() {
        sleeping = false
        cancelSelfTest()
        if case .manual = safety.request {
            revert(.sleep)
        } else {
            writeAutomatic()
        }
    }

    /// SIGTERM: back to automatic, then the caller exits. Nothing retries after exit (on
    /// uninstall no helper is left to), so this keeps trying for `terminateBudget` seconds.
    func terminate() {
        cancelSelfTest()
        safety.setAutomatic(now: now())
        let start = now()
        let attempts = Int(Self.terminateBudget / Self.terminateRetryPause)
        var confirmed = false
        for attempt in 0 ... attempts {
            if attempt > 0 { pause(Self.terminateRetryPause) }
            if writeAutomatic() == nil { confirmed = true; break }
            let elapsed = now() - start
            if elapsed < 0 || elapsed >= Self.terminateBudget { break }
        }
        if !confirmed {
            fanHelperLog.fault("exiting without a confirmed return to automatic after \(Int(Self.terminateBudget)) s of retries")
        }
        record(.terminated)
    }

    // MARK: Requests

    func setAutomatic() -> String? {
        cancelSelfTest()
        safety.setAutomatic(now: now())
        lastRevert = nil
        return writeAutomatic()
    }

    func setManual(percent: Double, seconds: Double) -> String? {
        guard percent.isFinite, seconds.isFinite, seconds > 0 else { return "Invalid request." }
        guard !sleeping else { return "The Mac is going to sleep." }
        guard !selfTestPending else { return "The fan self-test is still running." }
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

        safety.setManual(percent: percent, seconds: seconds, now: now(), wallClock: wallClock())
        guard case let .manual(clamped, _) = safety.request else { return "Invalid request." }
        lastWrittenCount = max(lastWrittenCount, limits.count)
        do {
            if method == "ftst" {
                ftstSet = true
                try writer.writeUInt8("Ftst", 1)
            }
            // After `Ftst = 1` macOS takes a moment to let go of the fans; until then the mode
            // write is refused or dropped. One waiting budget covers all fans.
            var retries = Int(Self.ftstWait / Self.ftstRetryPause)
            for (fan, limit) in limits.enumerated() {
                if method == "ftst" {
                    while let error = tryManualMode(fan) {
                        guard retries > 0 else { throw error }
                        retries -= 1
                        pause(Self.ftstRetryPause)
                    }
                } else {
                    try writer.writeUInt8(modeKey(fan), 1)
                }
                try writer.writeFloat("F\(fan)Tg", FanSafety.targetRPM(percent: clamped, min: limit.min, max: limit.max))
            }
        } catch {
            safety.setAutomatic(now: now())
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
    /// method unchanged.
    func selfTest() async -> String? {
        await startSelfTest().value
    }

    /// A self-test is queued, running or winding down; `setManual` is refused meanwhile.
    var selfTestPending: Bool { selfTestRun != nil }

    /// Starts a self-test and returns at once; `selfTestPending` is true from this call on, so a
    /// `setManual` handled before the test's first step is already refused. A call during a live
    /// test gets that test. A call while a cancelled test is still winding down gets a new test
    /// that starts when the old one has ended, never the cancelled run's nil.
    func startSelfTest() -> Task<String?, Never> {
        if let run = selfTestRun, run.generation == selfTestGeneration { return run.task }
        let previous = selfTestRun?.task
        selfTestGeneration += 1
        let generation = selfTestGeneration
        let task = Task {
            _ = await previous?.value
            let result = await self.runSelfTest(generation: generation)
            if self.selfTestRun?.generation == generation { self.selfTestRun = nil }
            return result
        }
        selfTestRun = (generation, task)
        return task
    }

    private func runSelfTest(generation: Int) async -> String? {
        // Cancelled before it began, or the Mac is going to sleep.
        guard generation == selfTestGeneration, !sleeping else { return nil }
        if case .manual = safety.request { safety.setAutomatic(now: now()) }
        writeAutomatic()

        var found: String?
        for method in ["plain", "ftst"] {
            if method == "ftst", !writer.exists("Ftst") { continue }
            let passed = await trial(method: method, generation: generation)
            writeAutomatic()
            guard generation == selfTestGeneration else { return nil }
            fanHelperLog.notice("self-test \(method, privacy: .public): \(passed ? "works" : "does not work", privacy: .public)")
            if passed { found = method; break }
            // Let the fan settle under automatic control before the next method.
            await sleep(Self.selfTestSettle)
            guard generation == selfTestGeneration else { return nil }
        }
        writeMethod = found
        saveMethod(found)
        return found
    }

    static let selfTestSettle: TimeInterval = 5

    /// One method on fan 0: manual at the 25 % / 75 % point farther from the current speed,
    /// held up to `SelfTestTrial.hold` seconds and sampled once per second. For `ftst`, the mode
    /// write is retried for up to `ftstSelfTestWait` seconds after `Ftst = 1`.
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
                var retries = Int(Self.ftstSelfTestWait / Self.ftstRetryPause)
                while let error = tryManualMode(0) {
                    guard retries > 0 else { throw error }
                    retries -= 1
                    await sleep(Self.ftstRetryPause)
                    guard generation == selfTestGeneration else { return false }
                }
            } else {
                try writer.writeUInt8(modeKey(0), 1)
            }
            try writer.writeFloat("F0Tg", target)
        } catch {
            fanHelperLog.error("self-test \(method, privacy: .public) write failed: \(String(describing: error), privacy: .public)")
            return false
        }

        var result = SelfTestTrial(baseline: ac0, target: target)
        let start = now()
        for second in 1 ... Int(SelfTestTrial.hold) {
            let wait = start + Double(second) - now()
            if wait > 0 { await sleep(wait) }
            guard generation == selfTestGeneration else { return false }
            result.record(actual: writer.read("F0Ac"), mode: writer.read(modeKey(0)))
            if result.failedEarly { return false }
        }
        return result.passed
    }

    private func cancelSelfTest() {
        selfTestGeneration += 1
    }

    // MARK: Writes

    private func revert(_ reason: RevertReason) {
        safety.setAutomatic(now: now())
        writeAutomatic()
        record(reason)
    }

    private func record(_ reason: RevertReason) {
        lastRevert = reason
        fanHelperLog.notice("returned fans to automatic: \(reason.rawValue, privacy: .public)")
    }

    /// `FNum`, or nil when it cannot be read: the SMC connection is not open, the key exists but
    /// the read fails, or it holds no number. A Mac without the key has no fans. Never more
    /// than `FanSafety.maxFans`.
    private func readFanCount() -> Int? {
        guard writer.isAvailable else { return nil }
        guard writer.exists("FNum") else { return 0 }
        return writer.read("FNum").flatMap(FanSafety.fanCount)
    }

    /// The mode key of a fan: `F<n>md`, or `F<n>Md` on Macs that spell it that way. Decided once,
    /// by which of `F0md` / `F0Md` exists; until one is seen (SMC not open yet) the lowercase
    /// spelling is used and the question stays open.
    private func modeKey(_ fan: Int) -> String {
        if modeSuffix == nil {
            if writer.exists("F0md") { modeSuffix = "md" } else if writer.exists("F0Md") { modeSuffix = "Md" }
        }
        return "F\(fan)\(modeSuffix ?? "md")"
    }

    private struct ModeNotHeld: Error, CustomStringConvertible {
        let key: String
        var description: String { "\(key) did not stay at 1" }
    }

    /// One attempt to put a fan in manual for the `ftst` method: the write must be accepted and
    /// the key must then read 1. Returns the reason it did not work, or nil.
    private func tryManualMode(_ fan: Int) -> Error? {
        let key = modeKey(fan)
        do { try writer.writeUInt8(key, 1) } catch { return error }
        return writer.read(key) == 1 ? nil : ModeNotHeld(key: key)
    }

    /// Mode key = 0 for `max(FNum, fans ever written)` fans, then `Ftst = 0` if this process set
    /// it, the stored method uses it, or it does not read 0; then reads every key back. Idempotent.
    ///
    /// A fan is confirmed automatic when its mode key can be read and is not 1 (manual). Only 1
    /// means manual: the key can read 3 while macOS is in control. That read-back decides, not
    /// the write call: a refused write on a fan that reads automatic is no failure. Anything
    /// unconfirmed (including an unreadable `FNum`) sets `needsRevert` so `tick` tries again.
    /// Returns an error message on failure.
    @discardableResult
    private func writeAutomatic() -> String? {
        var failures: [String] = []
        let fnum = readFanCount()
        if fnum == nil { failures.append("FNum unreadable") }
        let count = max(fnum ?? 0, lastWrittenCount)
        var writeErrors: [Int: String] = [:]
        for fan in 0 ..< count {
            do { try writer.writeUInt8(modeKey(fan), 0) } catch { writeErrors[fan] = "\(error)" }
        }
        let clearFtst = writer.exists("Ftst") && (ftstSet || writeMethod == "ftst" || writer.read("Ftst") != 0)
        if clearFtst {
            do { try writer.writeUInt8("Ftst", 0) } catch { failures.append("Ftst: \(error)") }
        }
        // Verify: a write that "succeeded" but did not take still counts as a failure.
        for fan in 0 ..< count {
            let key = modeKey(fan)
            let detail = writeErrors[fan].map { " (write failed: \($0))" } ?? ""
            switch writer.read(key) {
            case nil: failures.append("\(key) cannot be read\(detail)")
            case 1?: failures.append("\(key) still reads 1\(detail)")
            default: break
            }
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

    /// Some fan definitely reads manual (1), or `Ftst` definitely reads non-zero.
    private func definitelyManual() -> Bool {
        let count = max(readFanCount() ?? 0, lastWrittenCount)
        let fan = (0 ..< count).contains { writer.read(modeKey($0)) == 1 }
        return fan || (writer.read("Ftst") ?? 0) != 0
    }
}
