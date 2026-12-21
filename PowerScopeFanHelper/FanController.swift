import Foundation
import os

nonisolated let log = Logger(subsystem: "local.powerscope.fanhelper", category: "helper")

/// Owns the fans while the helper runs. Everything here runs on the main actor (the main
/// dispatch queue): the 1 Hz tick, XPC requests, sleep/wake and SIGTERM, so SMC writes never
/// interleave. All decisions about reverting come from `FanSafety`; this class does the I/O.
final class FanController {
    static let shared = FanController()

    private let writer = SMCWriter()
    private let thermal = ThermalReader()
    private var safety = FanSafety(now: Date())
    private var lastRevert: RevertReason?
    private(set) var writeMethod: String?
    /// `Ftst` was set to 1 by this process and not yet cleared.
    private var ftstSet = false
    private var selfTestRunning = false
    private var runningSelfTest: Task<String?, Never>?
    /// Bumped to cancel a running self-test (by setAutomatic, sleep, wake or termination).
    private var selfTestGeneration = 0

    private init() {
        writeMethod = Self.loadMethod()
    }

    // MARK: Lifecycle

    /// On start, any fan left in manual (helper crashed, was killed, or another tool) goes back
    /// to automatic.
    func start() {
        if !writer.isAvailable { log.error("AppleSMC is not available") }
        if anyFanManual() {
            log.notice("found a fan in manual mode at startup")
            revert(.startup)
        }
    }

    /// Called once per second.
    func tick() {
        guard case .manual = safety.request else { return }
        let chip = thermal.read(includeSensors: false).chipTemperature
        if let reason = safety.tick(now: Date(), chipTemperature: chip) { revert(reason) }
    }

    func willSleep() {
        cancelSelfTest()
        let reason = safety.willSleep()
        writeAutomatic()
        if let reason { record(reason) }
    }

    func didWake() {
        cancelSelfTest()
        if case .manual = safety.request {
            revert(.sleep)
        } else if anyFanManual() {
            writeAutomatic()
        }
    }

    /// SIGTERM: back to automatic, then the caller exits.
    func terminate() {
        cancelSelfTest()
        safety.apply(.automatic, now: Date())
        writeAutomatic()
        record(.terminated)
    }

    // MARK: Requests

    func setAutomatic() -> String? {
        cancelSelfTest()
        safety.apply(.automatic, now: Date())
        lastRevert = nil
        return writeAutomatic()
    }

    func setManual(percent: Double, seconds: Double) -> String? {
        guard percent.isFinite, seconds.isFinite, seconds > 0 else { return "Invalid request." }
        guard !selfTestRunning else { return "The fan self-test is still running." }
        guard let method = writeMethod else { return "Fan control has not passed the self-test on this Mac." }

        // Read every fan's limits before writing anything.
        let fans = writer.fanCount
        guard fans > 0 else { return "No fans found." }
        var limits: [(min: Double, max: Double)] = []
        for fan in 0 ..< fans {
            guard let mn = writer.read("F\(fan)Mn"), let mx = writer.read("F\(fan)Mx"),
                  mn.isFinite, mx.isFinite, mn > 0, mx > mn
            else { return "Could not read the limits of fan \(fan)." }
            limits.append((mn, mx))
        }

        let now = Date()
        safety.apply(.manual(percent: percent, until: now.addingTimeInterval(seconds)), now: now)
        guard case let .manual(clamped, _) = safety.request else { return "Invalid request." }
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
            safety.apply(.automatic, now: Date())
            writeAutomatic()
            log.error("setManual failed: \(String(describing: error), privacy: .public)")
            return "Could not set the fans: \(error)"
        }
        lastRevert = nil
        return nil
    }

    func heartbeat() {
        safety.heartbeat(now: Date())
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
        if case .manual = safety.request { safety.apply(.automatic, now: Date()) }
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
            log.notice("self-test \(method, privacy: .public): \(passed ? "works" : "does not work", privacy: .public)")
            if passed { found = method; break }
            // Let the fan settle under automatic control before the next method.
            try? await Task.sleep(for: .seconds(5))
            guard generation == selfTestGeneration else { return nil }
        }
        writeMethod = found
        Self.saveMethod(found)
        return found
    }

    /// One method on fan 0: manual at the 25 % / 75 % point farther from the current speed,
    /// held up to `SelfTestTrial.hold` seconds and sampled once per second.
    private func trial(method: String, generation: Int) async -> Bool {
        guard writer.fanCount > 0, let ac0 = writer.read("F0Ac"),
              let mn = writer.read("F0Mn"), let mx = writer.read("F0Mx"),
              mn.isFinite, mx.isFinite, mn > 0, mx > mn
        else { return false }
        let target = FanSafety.selfTestTarget(current: ac0, min: mn, max: mx)
        do {
            if method == "ftst" {
                ftstSet = true
                try writer.writeUInt8("Ftst", 1)
            }
            try writer.writeUInt8("F0md", 1)
            try writer.writeFloat("F0Tg", target)
        } catch {
            log.error("self-test \(method, privacy: .public) write failed: \(String(describing: error), privacy: .public)")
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
        safety.apply(.automatic, now: Date())
        writeAutomatic()
        record(reason)
    }

    private func record(_ reason: RevertReason) {
        lastRevert = reason
        log.notice("returned fans to automatic: \(reason.rawValue, privacy: .public)")
    }

    /// `F<n>md = 0` for every fan, then `Ftst = 0` if this process set it, the stored method
    /// uses it, or it reads non-zero. Idempotent. Returns an error message if any write failed.
    @discardableResult
    private func writeAutomatic() -> String? {
        var failures: [String] = []
        for fan in 0 ..< writer.fanCount {
            do { try writer.writeUInt8("F\(fan)md", 0) } catch { failures.append("\(error)") }
        }
        if writer.exists("Ftst"), ftstSet || writeMethod == "ftst" || (writer.read("Ftst") ?? 0) != 0 {
            do {
                try writer.writeUInt8("Ftst", 0)
                ftstSet = false
            } catch { failures.append("\(error)") }
        }
        guard !failures.isEmpty else { return nil }
        let message = failures.joined(separator: "; ")
        log.fault("restoring automatic failed: \(message, privacy: .public)")
        return "Could not return the fans to automatic: \(message)"
    }

    private func anyFanManual() -> Bool {
        let fanManual = (0 ..< writer.fanCount).contains { (writer.read("F\($0)md") ?? 0) != 0 }
        let ftstOn = (writer.read("Ftst") ?? 0) != 0
        return fanManual || ftstOn
    }

    // MARK: Stored method

    private static func loadMethod() -> String? {
        guard let text = try? String(contentsOfFile: FanHelperProtocol.methodFile, encoding: .utf8) else { return nil }
        let method = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["plain", "ftst"].contains(method) ? method : nil
    }

    private static func saveMethod(_ method: String?) {
        let path = FanHelperProtocol.methodFile
        if let method {
            do {
                try Data((method + "\n").utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
            } catch {
                log.error("could not store write method: \(String(describing: error), privacy: .public)")
            }
        } else {
            try? FileManager.default.removeItem(atPath: path)
        }
    }
}
