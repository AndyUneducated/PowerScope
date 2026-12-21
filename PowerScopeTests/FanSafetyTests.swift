import Foundation
import Testing
@testable import PowerScope

/// The helper's safety rules, driven by a synthetic clock. No hardware.
struct FanSafetyTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    /// Manual at `percent` until `t0 + duration`, applied at `t0`.
    private func manual(_ percent: Double = 50, for duration: TimeInterval = 600) -> FanSafety {
        var s = FanSafety(now: t0)
        s.apply(.manual(percent: percent, until: at(duration)), now: t0)
        return s
    }

    /// Ticks once per second from `from` to `to` (inclusive) at `temperature`, sending a heartbeat
    /// each second. Returns the first revert reason, or nil.
    private func run(_ s: inout FanSafety, from: Int, to: Int, temperature: Double?) -> RevertReason? {
        for second in from ... to {
            s.heartbeat(now: at(Double(second)))
            if let reason = s.tick(now: at(Double(second)), chipTemperature: temperature) { return reason }
        }
        return nil
    }

    @Test func expiresAtUntil() {
        var s = manual(for: 30)
        s.heartbeat(now: at(29.9))
        #expect(s.tick(now: at(29.9), chipTemperature: 50) == nil)
        s.heartbeat(now: at(30))
        #expect(s.tick(now: at(30), chipTemperature: 50) == .expired)
        #expect(s.request == .automatic)
        #expect(s.tick(now: at(31), chipTemperature: 50) == nil)
    }

    @Test func missedHeartbeatReverts() {
        var quiet = manual()
        #expect(quiet.tick(now: at(9.9), chipTemperature: 50) == nil)
        #expect(quiet.request != .automatic)
        #expect(quiet.tick(now: at(10.1), chipTemperature: 50) == .noHeartbeat)
        #expect(quiet.request == .automatic)

        var later = manual()
        later.heartbeat(now: at(20))
        #expect(later.tick(now: at(29.9), chipTemperature: 50) == nil)
        #expect(later.tick(now: at(30.1), chipTemperature: 50) == .noHeartbeat)
    }

    @Test func overheatNeedsTenSeconds() {
        var s = manual(20)
        #expect(run(&s, from: 0, to: 9, temperature: 95) == nil)
        #expect(s.hotSince == t0)
        s.heartbeat(now: at(10))
        #expect(s.tick(now: at(10), chipTemperature: 95) == .overheat)
        #expect(s.request == .automatic)
        #expect(s.hotSince == nil)
    }

    @Test func overheatIgnoredAtFullSpeed() {
        var s = manual(100, for: 3600)
        #expect(run(&s, from: 0, to: 60, temperature: 99) == nil)
        #expect(s.request == .manual(percent: 100, until: at(3600)))
    }

    @Test func coolingResetsOverheatTimer() {
        var s = manual(20)
        #expect(run(&s, from: 0, to: 7, temperature: 95) == nil)   // 95 °C for 8 s
        #expect(run(&s, from: 8, to: 8, temperature: 94) == nil)   // 94 °C for 1 s
        #expect(s.hotSince == nil)
        #expect(run(&s, from: 9, to: 16, temperature: 95) == nil)  // 95 °C for 8 s
        #expect(s.request != .automatic)
    }

    @Test func missingTemperatureKeepsOverheatTimer() {
        var s = manual(20)
        #expect(run(&s, from: 0, to: 5, temperature: 96) == nil)
        #expect(run(&s, from: 6, to: 6, temperature: nil) == nil)
        #expect(s.hotSince == t0)
        #expect(run(&s, from: 7, to: 9, temperature: 96) == nil)
        #expect(run(&s, from: 10, to: 10, temperature: 96) == .overheat)
    }

    @Test func blindForTenSecondsReverts() {
        var s = manual(20)
        #expect(run(&s, from: 0, to: 9, temperature: nil) == nil)
        #expect(run(&s, from: 10, to: 10, temperature: nil) == .overheat)
        #expect(s.request == .automatic)
    }

    @Test func readingResetsBlindTimer() {
        var s = manual(20)
        #expect(run(&s, from: 0, to: 8, temperature: nil) == nil)
        #expect(run(&s, from: 9, to: 9, temperature: 50) == nil)
        #expect(run(&s, from: 10, to: 18, temperature: nil) == nil)
        #expect(s.request != .automatic)
    }

    @Test func blindIgnoredAtFullSpeed() {
        var s = manual(100)
        #expect(run(&s, from: 0, to: 60, temperature: nil) == nil)
    }

    @Test func sleepReverts() {
        var s = manual()
        #expect(s.willSleep() == .sleep)
        #expect(s.request == .automatic)
        #expect(s.willSleep() == nil)
    }

    @Test func clampsPercentAndDuration() {
        var s = FanSafety(now: t0)
        s.apply(.manual(percent: 150, until: at(2 * 3600)), now: t0)
        #expect(s.request == .manual(percent: 100, until: at(FanSafety.maxDuration)))
        #expect(FanSafety.maxDuration == 3600)

        s.apply(.manual(percent: -20, until: at(60)), now: t0)
        #expect(s.request == .manual(percent: 0, until: at(60)))

        s.apply(.manual(percent: .nan, until: at(60)), now: t0)
        #expect(s.request == .manual(percent: 0, until: at(60)))
    }

    @Test func applyCountsAsHeartbeatAndResetsOverheat() {
        var s = manual(20)
        #expect(run(&s, from: 0, to: 5, temperature: 96) == nil)
        s.apply(.manual(percent: 30, until: at(600)), now: at(9))
        #expect(s.hotSince == nil)
        #expect(s.lastHeartbeat == at(9))
        #expect(s.tick(now: at(18.9), chipTemperature: 50) == nil)
    }

    @Test func automaticNeverReverts() {
        var s = FanSafety(now: t0)
        #expect(s.request == .automatic)
        #expect(s.tick(now: at(3600 * 5), chipTemperature: 120) == nil)
        #expect(s.willSleep() == nil)

        var back = manual()
        back.apply(.automatic, now: at(5))
        #expect(back.tick(now: at(100), chipTemperature: 120) == nil)
    }

    @Test func versionMismatchRequiresUpdate() {
        let old = FanHelperStatus(version: 0, mode: "automatic", percent: nil, until: nil,
                                  lastRevert: nil, writeMethod: nil)
        #expect(old.needsUpdate)
        let current = FanHelperStatus(version: FanHelperProtocol.version, mode: "automatic",
                                      percent: nil, until: nil, lastRevert: nil, writeMethod: "plain")
        #expect(!current.needsUpdate)
        #expect(FanHelperProtocol.version == 2)
    }

    @Test func statusRoundTripsThroughJSON() throws {
        let status = FanHelperStatus(version: 1, mode: "manual", percent: 40, until: at(60),
                                     lastRevert: RevertReason.overheat.rawValue, writeMethod: "plain")
        let decoded = try FanHelperStatus.decode(status.encoded())
        #expect(decoded == status)
    }

    @Test func percentMapsOntoEachFansRange() {
        #expect(FanSafety.targetRPM(percent: 0, min: 1350, max: 5349) == 1350)
        #expect(FanSafety.targetRPM(percent: 100, min: 1350, max: 5349) == 5349)
        #expect(FanSafety.targetRPM(percent: 50, min: 1350, max: 5777) == 3563.5)
        #expect(FanSafety.targetRPM(percent: 150, min: 1350, max: 5349) == 5349)
        #expect(FanSafety.targetRPM(percent: -5, min: 1350, max: 5349) == 1350)
    }

    @Test func selfTestAimsFartherFromCurrentSpeed() {
        // Range 1350–5349: 25 % = 2349.75, 75 % = 4349.25.
        #expect(FanSafety.selfTestTarget(current: 0, min: 1350, max: 5349) == 4349.25)
        #expect(FanSafety.selfTestTarget(current: 5000, min: 1350, max: 5349) == 2349.75)
    }

    @Test func selfTestTrialVerdict() {
        var works = SelfTestTrial(baseline: 0, target: 4349)
        for (ac, md) in [(0.0, 1.0), (0, 1), (900, 1), (2500, 1)] { works.record(actual: ac, mode: md) }
        #expect(works.passed)

        var slow = SelfTestTrial(baseline: 0, target: 4349)
        for ac in [0.0, 100, 250] { slow.record(actual: ac, mode: 1) }
        #expect(!slow.passed)

        var dropped = SelfTestTrial(baseline: 0, target: 4349)
        dropped.record(actual: 2000, mode: 1)
        dropped.record(actual: 2500, mode: 0)
        #expect(!dropped.passed)
        #expect(dropped.failedEarly)

        var down = SelfTestTrial(baseline: 5000, target: 2349)
        down.record(actual: 4600, mode: 1)
        #expect(down.passed)
        var wrongWay = SelfTestTrial(baseline: 3000, target: 4349)
        wrongWay.record(actual: 2500, mode: 1)
        #expect(!wrongWay.passed)

        var unread = SelfTestTrial(baseline: 0, target: 4349)
        unread.record(actual: nil, mode: nil)
        #expect(unread.failedEarly)
    }
}
