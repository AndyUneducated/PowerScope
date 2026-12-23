import Foundation
import Testing
@testable import PowerScope

/// The helper's safety rules, driven by a synthetic monotonic clock. No hardware.
struct FanSafetyTests {
    /// Monotonic seconds at the start, and the wall-clock date at that moment.
    private let t0: TimeInterval = 1_000
    private let w0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func at(_ seconds: TimeInterval) -> TimeInterval { t0 + seconds }
    private func wall(_ seconds: TimeInterval) -> Date { w0.addingTimeInterval(seconds) }

    /// Manual at `percent` for `duration` seconds, applied at `t0`.
    private func manual(_ percent: Double = 50, for duration: TimeInterval = 600) -> FanSafety {
        var s = FanSafety(now: t0)
        s.setManual(percent: percent, seconds: duration, now: t0, wallClock: w0)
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
        #expect(s.request == .manual(percent: 100, until: wall(3600)))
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
        s.setManual(percent: 150, seconds: 2 * 3600, now: t0, wallClock: w0)
        #expect(s.request == .manual(percent: 100, until: wall(FanSafety.maxDuration)))
        #expect(s.deadline == at(FanSafety.maxDuration))
        #expect(FanSafety.maxDuration == 3600)

        s.setManual(percent: -20, seconds: 60, now: t0, wallClock: w0)
        #expect(s.request == .manual(percent: 0, until: wall(60)))
        #expect(s.deadline == at(60))

        s.setManual(percent: .nan, seconds: 60, now: t0, wallClock: w0)
        #expect(s.request == .manual(percent: 0, until: wall(60)))

        s.setManual(percent: 50, seconds: .nan, now: t0, wallClock: w0)
        #expect(s.deadline == t0)
        #expect(s.tick(now: t0, chipTemperature: 50) == .expired)
    }

    @Test func manualRequestCountsAsHeartbeat() {
        var s = manual(20)
        s.setManual(percent: 30, seconds: 591, now: at(9), wallClock: wall(9))
        #expect(s.lastHeartbeat == at(9))
        #expect(s.tick(now: at(18.9), chipTemperature: 50) == nil)
        #expect(s.tick(now: at(19.1), chipTemperature: 50) == .noHeartbeat)
    }

    /// I4: a caller that keeps re-sending a low speed (the slider, "+10 min", or a hostile
    /// peer) must not hold that speed through a hot chip.
    @Test func resendingALowSpeedKeepsTheOverheatHold() {
        var s = manual(0)
        for second in 0 ... 9 {
            if second > 0, second % 3 == 0 {
                s.setManual(percent: Double(second), seconds: 600, now: at(Double(second)), wallClock: wall(Double(second)))
            }
            #expect(s.tick(now: at(Double(second)), chipTemperature: 98) == nil)
        }
        #expect(s.hotSince == t0)
        s.setManual(percent: 99, seconds: 600, now: at(9.5), wallClock: wall(9.5))
        #expect(s.tick(now: at(10), chipTemperature: 98) == .overheat)
        #expect(s.request == .automatic)
    }

    @Test func resendingALowSpeedKeepsTheBlindSensorHold() {
        var s = manual(20)
        for second in 0 ... 9 {
            s.setManual(percent: 20, seconds: 600, now: at(Double(second)), wallClock: wall(Double(second)))
            #expect(s.tick(now: at(Double(second)), chipTemperature: nil) == nil)
        }
        #expect(s.blindSince == t0)
        s.setManual(percent: 20, seconds: 600, now: at(10), wallClock: wall(10))
        #expect(s.tick(now: at(10), chipTemperature: nil) == .overheat)
    }

    @Test func fullSpeedOrAutomaticClearsTheHolds() {
        var full = manual(20)
        #expect(run(&full, from: 0, to: 5, temperature: 96) == nil)
        #expect(full.hotSince == t0)
        full.setManual(percent: 100, seconds: 600, now: at(6), wallClock: wall(6))
        #expect(full.hotSince == nil)

        var blind = manual(20)
        #expect(run(&blind, from: 0, to: 5, temperature: nil) == nil)
        #expect(blind.blindSince == t0)
        blind.setManual(percent: 150, seconds: 600, now: at(6), wallClock: wall(6))
        #expect(blind.blindSince == nil)

        var auto = manual(20)
        #expect(run(&auto, from: 0, to: 5, temperature: 96) == nil)
        auto.setAutomatic(now: at(6))
        #expect(auto.hotSince == nil)
        // A new low request after automatic starts a fresh hold.
        auto.setManual(percent: 20, seconds: 600, now: at(7), wallClock: wall(7))
        #expect(run(&auto, from: 7, to: 16, temperature: 96) == nil)
        #expect(run(&auto, from: 17, to: 17, temperature: 96) == .overheat)
    }

    /// I1: no timer can be trusted once time has been seen going backwards.
    @Test func timeGoingBackwardsReverts() {
        var s = manual()
        #expect(run(&s, from: 1, to: 5, temperature: 50) == nil)
        #expect(s.tick(now: at(-3600), chipTemperature: 50) == .noHeartbeat)
        #expect(s.request == .automatic)
        #expect(s.deadline == nil)

        // Seen in a heartbeat only, with the tick back past the old time: still reverts.
        var beat = manual()
        #expect(run(&beat, from: 1, to: 5, temperature: 50) == nil)
        beat.heartbeat(now: at(2))
        #expect(beat.tick(now: at(6), chipTemperature: 50) == .noHeartbeat)

        // Seen in a new request: that request does not survive the next tick.
        var again = manual()
        #expect(run(&again, from: 1, to: 5, temperature: 50) == nil)
        again.setManual(percent: 30, seconds: 600, now: at(-50), wallClock: wall(5))
        #expect(again.tick(now: at(-49), chipTemperature: 50) == .noHeartbeat)

        // In automatic there is nothing to revert, and the new time becomes the baseline.
        var idle = FanSafety(now: t0)
        #expect(idle.tick(now: at(-100), chipTemperature: 50) == nil)
        idle.setManual(percent: 50, seconds: 600, now: at(-99), wallClock: w0)
        #expect(idle.tick(now: at(-98), chipTemperature: 50) == nil)
        #expect(idle.request != .automatic)
    }

    /// M6: `FNum` is converted without trapping and never above 16.
    @Test func fanCountIsClamped() {
        #expect(FanSafety.fanCount(2) == 2)
        #expect(FanSafety.fanCount(0) == 0)
        #expect(FanSafety.fanCount(-3) == 0)
        #expect(FanSafety.fanCount(1e12) == 16)
        #expect(FanSafety.fanCount(.infinity) == nil)
        #expect(FanSafety.fanCount(-.infinity) == nil)
        #expect(FanSafety.fanCount(.nan) == nil)
    }

    @Test func automaticNeverReverts() {
        var s = FanSafety(now: t0)
        #expect(s.request == .automatic)
        #expect(s.tick(now: at(3600 * 5), chipTemperature: 120) == nil)
        #expect(s.willSleep() == nil)

        var back = manual()
        back.setAutomatic(now: at(5))
        #expect(back.tick(now: at(100), chipTemperature: 120) == nil)
    }

    @Test func versionMismatchRequiresUpdate() {
        let old = FanHelperStatus(version: 0, mode: "automatic", percent: nil, until: nil,
                                  lastRevert: nil, writeMethod: nil)
        #expect(old.needsUpdate)
        let current = FanHelperStatus(version: FanHelperProtocol.version, mode: "automatic",
                                      percent: nil, until: nil, lastRevert: nil, writeMethod: "plain")
        #expect(!current.needsUpdate)
        #expect(FanHelperProtocol.version == 3)
    }

    @Test func statusRoundTripsThroughJSON() throws {
        let status = FanHelperStatus(version: 1, mode: "manual", percent: 40, until: wall(60),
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
