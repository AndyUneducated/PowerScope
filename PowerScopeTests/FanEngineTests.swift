import Foundation
import Testing
@testable import PowerScope

/// An SMC with two fans that can be told to fail reads or writes.
private final class FakeFanSMC: FanSMCWriting {
    var values: [String: Double] = [
        "FNum": 2,
        "F0md": 0, "F0Tg": 0, "F0Ac": 0, "F0Mn": 1350, "F0Mx": 5349,
        "F1md": 0, "F1Tg": 0, "F1Ac": 0, "F1Mn": 1350, "F1Mx": 5777,
    ]
    /// False: the connection could not be opened; nothing exists, reads or writes.
    var isAvailable = true
    var unreadable: Set<String> = []
    var failWrites = false
    /// Writes to these keys are refused.
    var refusedKeys: Set<String> = []
    /// Writes report success but the mode keys keep their value.
    var ignoreModeWrites = false
    /// The next this-many writes of 1 to a mode key are refused (macOS has not let go yet).
    var refuseManualMode = 0
    /// The next this-many writes of 1 to a mode key are accepted but do not take.
    var dropManualMode = 0
    /// Writing `Ftst = 1` arms this many refusals of the mode write.
    var refusalsAfterFtst = 0
    /// A mode write of 1 takes only while `Ftst` reads 1 (a Mac that needs the `ftst` method).
    var manualNeedsFtst = false
    /// A fan in manual runs at its target as soon as the target is written.
    var fansFollowTarget = false
    var writes: [(key: String, value: Double)] = []

    struct Failure: Error {}

    func exists(_ key: String) -> Bool { isAvailable && values[key] != nil }

    func read(_ key: String) -> Double? { isAvailable && !unreadable.contains(key) ? values[key] : nil }

    func writeUInt8(_ key: String, _ value: UInt8) throws { try write(key, Double(value)) }

    func writeFloat(_ key: String, _ value: Double) throws { try write(key, value) }

    private func write(_ key: String, _ value: Double) throws {
        writes.append((key, value))
        guard isAvailable, !failWrites, !refusedKeys.contains(key), values[key] != nil else { throw Failure() }
        let isMode = key.hasSuffix("md") || key.hasSuffix("Md")
        if isMode {
            if ignoreModeWrites { return }
            if value == 1 {
                if refuseManualMode > 0 { refuseManualMode -= 1; throw Failure() }
                if dropManualMode > 0 { dropManualMode -= 1; return }
                if manualNeedsFtst, values["Ftst"] != 1 { return }
            }
        }
        values[key] = value
        if key == "Ftst", value == 1, refusalsAfterFtst > 0 { refuseManualMode = refusalsAfterFtst }
        if fansFollowTarget, key.hasSuffix("Tg") {
            let fan = key.dropLast(2)
            if values["\(fan)md"] == 1 || values["\(fan)Md"] == 1 { values["\(fan)Ac"] = value }
        }
    }

    func modes() -> [Double?] { [values["F0md"], values["F1md"]] }

    func wrote(_ key: String, _ value: Double) -> Int { writes.filter { $0.key == key && $0.value == value }.count }
}

struct FanEngineTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

    /// The helper's two clocks: `uptime` (monotonic seconds, what every timer uses) and `wall`
    /// (the date, only for the reported `until`). Pauses and sleeps advance both at once.
    private final class Clock {
        static let start: TimeInterval = 5_000
        var uptime = Clock.start
        var wall: Date
        let wallStart: Date
        var pauses = 0
        var sleeps = 0
        var onPause: (() -> Void)?
        var onSleep: (() -> Void)?

        init(_ wall: Date) {
            self.wall = wall
            wallStart = wall
        }

        /// Both clocks at `seconds` after the start.
        func set(_ seconds: TimeInterval) {
            uptime = Clock.start + seconds
            wall = wallStart.addingTimeInterval(seconds)
        }

        func advance(_ seconds: TimeInterval) {
            uptime += seconds
            wall = wall.addingTimeInterval(seconds)
        }
    }

    private final class Box<T> {
        var value: T
        init(_ value: T) { self.value = value }
    }

    private func make(_ smc: FakeFanSMC, clock: Clock? = nil, chip: Double? = 50, method: String? = "plain",
                      chipBox: Box<Double?>? = nil, saved: Box<[String?]>? = nil) -> FanEngine {
        let clock = clock ?? Clock(t0)
        return FanEngine(writer: smc, chipTemperature: { chipBox?.value ?? chip },
                         now: { clock.uptime }, wallClock: { clock.wall },
                         pause: { clock.pauses += 1; clock.advance($0); clock.onPause?() },
                         sleep: { clock.sleeps += 1; clock.advance($0); clock.onSleep?(); await Task.yield() },
                         storedMethod: method, saveMethod: { saved?.value.append($0) })
    }

    /// Full speed ignores the chip temperature, so the helper does not read it (I1).
    @Test func fullSpeedSkipsTheChipRead() {
        final class Counter { var reads = 0 }
        let counter = Counter()
        let smc = FakeFanSMC()
        let clock = Clock(t0)
        let c = FanEngine(writer: smc, chipTemperature: { counter.reads += 1; return 50 },
                          now: { clock.uptime }, wallClock: { clock.wall },
                          storedMethod: "plain", saveMethod: { _ in })
        #expect(c.setManual(percent: 100, seconds: 600) == nil)
        for second in 1 ... 5 {
            clock.set(Double(second))
            c.tick()
        }
        #expect(counter.reads == 0)

        #expect(c.setManual(percent: 50, seconds: 600) == nil)
        let afterSet = counter.reads
        #expect(afterSet >= 1)
        clock.set(6)
        c.tick()
        #expect(counter.reads == afterSet + 1)
    }

    @Test func revertRetriedUntilVerifiedReadShowsAutomatic() {
        let smc = FakeFanSMC()
        let c = make(smc)
        #expect(c.setManual(percent: 50, seconds: 600) == nil)
        #expect(smc.modes() == [1, 1])

        smc.failWrites = true
        #expect(c.setAutomatic() != nil)
        #expect(c.needsRevert)
        c.tick()
        #expect(c.needsRevert)
        #expect(smc.modes() == [1, 1])

        // Writes "succeed" but the mode does not change: still not verified.
        smc.failWrites = false
        smc.ignoreModeWrites = true
        c.tick()
        #expect(c.needsRevert)

        smc.ignoreModeWrites = false
        c.tick()
        #expect(smc.modes() == [0, 0])
        #expect(!c.needsRevert)
    }

    @Test func expiryRevertIsRetried() {
        let smc = FakeFanSMC()
        let clock = Clock(t0)
        let c = make(smc, clock: clock)
        #expect(c.setManual(percent: 50, seconds: 10) == nil)
        smc.failWrites = true
        clock.set(11)
        c.tick()
        #expect(c.status().mode == "automatic")
        #expect(c.status().lastRevert == RevertReason.expired.rawValue)
        #expect(c.needsRevert)

        smc.failWrites = false
        clock.set(12)
        c.tick()
        #expect(smc.modes() == [0, 0])
        #expect(!c.needsRevert)
    }

    @Test func unreadableFanCountIsAnError() {
        let fresh = FakeFanSMC()
        fresh.unreadable = ["FNum"]
        let idle = make(fresh)
        #expect(idle.setAutomatic() != nil)
        #expect(idle.needsRevert)

        let smc = FakeFanSMC()
        let c = make(smc)
        #expect(c.setManual(percent: 50, seconds: 600) == nil)
        smc.unreadable = ["FNum"]
        #expect(c.setAutomatic() != nil)
        // Still reverts every fan it set, from memory.
        #expect(smc.modes() == [0, 0])
        #expect(c.needsRevert)

        smc.unreadable = []
        c.tick()
        #expect(!c.needsRevert)
    }

    @Test func revertCoversFansWrittenEvenIfFanCountShrinks() {
        let smc = FakeFanSMC()
        let c = make(smc)
        #expect(c.setManual(percent: 50, seconds: 600) == nil)
        smc.values["FNum"] = 1
        _ = c.setAutomatic()
        #expect(smc.modes() == [0, 0])
    }

    @Test func wakeRevertsEvenWhenReadsFail() {
        let smc = FakeFanSMC()
        smc.values["F0md"] = 1
        smc.values["F1md"] = 1
        let c = make(smc)
        smc.unreadable = ["F0md", "F1md"]
        c.didWake()
        #expect(smc.modes() == [0, 0])
        #expect(c.needsRevert) // cannot verify while md is unreadable

        smc.unreadable = []
        c.tick()
        #expect(!c.needsRevert)
    }

    @Test func startupRevertsEvenWhenReadsFail() {
        let smc = FakeFanSMC()
        smc.values["F1md"] = 1
        smc.unreadable = ["F1md"]
        let c = make(smc)
        c.start()
        #expect(smc.modes() == [0, 0])
        #expect(c.status().lastRevert == nil) // no definite read of manual

        let seen = FakeFanSMC()
        seen.values["F0md"] = 1
        let d = make(seen)
        d.start()
        #expect(seen.modes() == [0, 0])
        #expect(d.status().lastRevert == RevertReason.startup.rawValue)
    }

    @Test func automaticLeavesAnotherAppsManualFanAlone() {
        let smc = FakeFanSMC()
        let c = make(smc)
        #expect(!c.needsRevert)
        smc.values["F1md"] = 1
        for _ in 0 ..< 5 { c.tick() }
        #expect(smc.writes.isEmpty)
        #expect(smc.modes() == [0, 1])

        // An unreadable key alone is no reason to write either.
        smc.unreadable = ["F0md", "FNum"]
        c.tick()
        #expect(smc.writes.isEmpty)
    }

    @Test func retryBacksOffAfterSixtyFailedTicks() {
        let smc = FakeFanSMC()
        let clock = Clock(t0)
        let c = make(smc, clock: clock)
        #expect(c.setManual(percent: 50, seconds: 600) == nil)
        smc.failWrites = true
        #expect(c.setAutomatic() != nil)

        var second = 0.0
        func tick() -> Bool {
            second += 1
            clock.set(second)
            let before = smc.writes.count
            c.tick()
            return smc.writes.count > before
        }
        for _ in 0 ..< 60 { #expect(tick()) }   // every second for the first 60 failures
        #expect(c.needsRevert)
        // Then at most every 10 s: the last retry was at second 60.
        for _ in 61 ... 69 { #expect(!tick()) }
        #expect(tick())                          // second 70
        for _ in 71 ... 79 { #expect(!tick()) }

        smc.failWrites = false
        #expect(tick())                          // second 80: retried and verified
        #expect(!c.needsRevert)
        #expect(smc.modes() == [0, 0])
        #expect(!tick())                         // nothing left to do
    }

    @Test func belowFullSpeedNeedsAChipReading() {
        let smc = FakeFanSMC()
        let c = make(smc, chip: nil)
        #expect(c.setManual(percent: 99, seconds: 600) != nil)
        #expect(smc.modes() == [0, 0])
        #expect(c.status().mode == "automatic")

        #expect(c.setManual(percent: 100, seconds: 600) == nil)
        #expect(smc.modes() == [1, 1])
    }

    // MARK: I1 — timers do not follow the wall clock

    /// The date is set back by a day: expiry, the heartbeat timeout and the overheat hold still
    /// fire at the same moment, because they run on the monotonic clock.
    @Test func wallClockStepBackDoesNotPostponeAnyRevert() {
        // Expiry after 30 s.
        do {
            let smc = FakeFanSMC(), clock = Clock(t0)
            let c = make(smc, clock: clock)
            #expect(c.setManual(percent: 50, seconds: 30) == nil)
            #expect(c.status().until == t0.addingTimeInterval(30))
            clock.wall = clock.wall.addingTimeInterval(-86_400)
            for _ in 1 ... 29 {
                clock.advance(1)
                c.heartbeat()
                c.tick()
            }
            #expect(c.status().mode == "manual")
            clock.advance(1)
            c.heartbeat()
            c.tick()
            #expect(c.status().mode == "automatic")
            #expect(c.status().lastRevert == RevertReason.expired.rawValue)
            #expect(smc.modes() == [0, 0])
        }
        // No heartbeat for more than 10 s.
        do {
            let smc = FakeFanSMC(), clock = Clock(t0)
            let c = make(smc, clock: clock)
            #expect(c.setManual(percent: 50, seconds: 600) == nil)
            clock.wall = clock.wall.addingTimeInterval(-86_400)
            for _ in 1 ... 10 {
                clock.advance(1)
                c.tick()
            }
            #expect(c.status().mode == "manual")
            clock.advance(1)
            c.tick()
            #expect(c.status().lastRevert == RevertReason.noHeartbeat.rawValue)
            #expect(smc.modes() == [0, 0])
        }
        // Chip at 98 °C for 10 s (the hold starts at the first tick, one second in).
        do {
            let smc = FakeFanSMC(), clock = Clock(t0)
            let c = make(smc, clock: clock, chip: 98)
            #expect(c.setManual(percent: 20, seconds: 600) == nil)
            for second in 1 ... 10 {
                clock.advance(1)
                if second == 3 { clock.wall = clock.wall.addingTimeInterval(-86_400) }
                c.heartbeat()
                c.tick()
            }
            #expect(c.status().mode == "manual")
            clock.advance(1)
            c.heartbeat()
            c.tick()
            #expect(c.status().lastRevert == RevertReason.overheat.rawValue)
            #expect(smc.modes() == [0, 0])
        }
    }

    /// The date jumping forward does not end a request early either.
    @Test func wallClockStepForwardDoesNotExpireEarly() {
        let smc = FakeFanSMC(), clock = Clock(t0)
        let c = make(smc, clock: clock)
        #expect(c.setManual(percent: 50, seconds: 600) == nil)
        clock.wall = clock.wall.addingTimeInterval(86_400)
        clock.advance(1)
        c.heartbeat()
        c.tick()
        #expect(c.status().mode == "manual")
    }

    @Test func monotonicClockGoingBackwardsReverts() {
        let smc = FakeFanSMC(), clock = Clock(t0)
        let c = make(smc, clock: clock)
        #expect(c.setManual(percent: 50, seconds: 600) == nil)
        clock.advance(2)
        c.heartbeat()
        c.tick()
        #expect(c.status().mode == "manual")
        clock.uptime -= 3600
        c.heartbeat()
        c.tick()
        #expect(c.status().mode == "automatic")
        #expect(c.status().lastRevert == RevertReason.noHeartbeat.rawValue)
        #expect(smc.modes() == [0, 0])
    }

    @Test func backwardClockDoesNotPostponeTheSlowRetry() {
        let smc = FakeFanSMC(), clock = Clock(t0)
        let c = make(smc, clock: clock)
        #expect(c.setManual(percent: 50, seconds: 600) == nil)
        smc.failWrites = true
        #expect(c.setAutomatic() != nil)
        for _ in 0 ..< 60 {
            clock.advance(1)
            c.tick()
        }
        clock.uptime -= 3600
        let before = smc.writes.count
        c.tick()
        #expect(smc.writes.count > before)
    }

    // MARK: I4

    /// Re-sending a low speed every few seconds does not hold it through a hot chip.
    @Test func resendingManualDoesNotRestartTheOverheatHold() {
        let smc = FakeFanSMC(), clock = Clock(t0)
        let c = make(smc, clock: clock, chip: 98)
        #expect(c.setManual(percent: 0, seconds: 600) == nil)
        for second in 1 ... 10 {
            clock.advance(1)
            if second % 3 == 0 { #expect(c.setManual(percent: 0, seconds: 600) == nil) }
            c.tick()
        }
        #expect(c.status().mode == "manual")
        clock.advance(1)
        #expect(c.setManual(percent: 5, seconds: 600) == nil)
        c.tick()
        #expect(c.status().mode == "automatic")
        #expect(c.status().lastRevert == RevertReason.overheat.rawValue)
        #expect(smc.modes() == [0, 0])
    }

    // MARK: I3 — mode key spelling, the ftst wait, refused writes

    @Test func uppercaseModeKeyIsUsedWhenThatIsWhatTheMacHas() {
        let smc = FakeFanSMC()
        smc.values["F0md"] = nil
        smc.values["F1md"] = nil
        smc.values["F0Md"] = 1 // left in manual by a crash
        smc.values["F1Md"] = 0
        let c = make(smc)
        c.start()
        #expect(smc.values["F0Md"] == 0)
        #expect(!c.needsRevert)
        #expect(c.status().lastRevert == RevertReason.startup.rawValue)

        #expect(c.setManual(percent: 50, seconds: 600) == nil)
        #expect(smc.values["F0Md"] == 1)
        #expect(smc.values["F1Md"] == 1)
        #expect(c.setAutomatic() == nil)
        #expect(smc.values["F0Md"] == 0)
        #expect(smc.values["F1Md"] == 0)
        #expect(!smc.writes.contains { $0.key.hasSuffix("md") })
    }

    @Test func lowercaseModeKeyStaysTheDefault() {
        let smc = FakeFanSMC()
        let c = make(smc)
        #expect(c.setManual(percent: 50, seconds: 600) == nil)
        #expect(c.setAutomatic() == nil)
        #expect(!smc.writes.contains { $0.key.hasSuffix("Md") })
        #expect(smc.wrote("F0md", 1) == 1)
        #expect(smc.wrote("F1md", 1) == 1)
    }

    /// After `Ftst = 1` the mode write is refused for a while; `setManual` waits and retries.
    @Test func ftstMethodWaitsUntilTheModeWriteIsAccepted() {
        let smc = FakeFanSMC(), clock = Clock(t0)
        smc.values["Ftst"] = 0
        smc.refuseManualMode = 12
        let c = make(smc, clock: clock, method: "ftst")
        #expect(c.setManual(percent: 50, seconds: 600) == nil)
        #expect(smc.values["Ftst"] == 1)
        #expect(smc.modes() == [1, 1])
        #expect(clock.pauses == 12)
        #expect(c.status().mode == "manual")
        #expect(smc.values["F0Tg"] == FanSafety.targetRPM(percent: 50, min: 1350, max: 5349))

        #expect(c.setAutomatic() == nil)
        #expect(smc.values["Ftst"] == 0)
        #expect(smc.modes() == [0, 0])
    }

    /// The write is accepted but the key does not change: that is retried too.
    @Test func ftstMethodRetriesAModeWriteThatDidNotTake() {
        let smc = FakeFanSMC(), clock = Clock(t0)
        smc.values["Ftst"] = 0
        smc.dropManualMode = 7
        let c = make(smc, clock: clock, method: "ftst")
        #expect(c.setManual(percent: 50, seconds: 600) == nil)
        #expect(smc.modes() == [1, 1])
        #expect(clock.pauses == 7)
    }

    @Test func ftstMethodGivesUpAfterItsWaitAndEndsInAutomatic() {
        let smc = FakeFanSMC(), clock = Clock(t0)
        smc.values["Ftst"] = 0
        smc.refuseManualMode = .max
        let c = make(smc, clock: clock, method: "ftst")
        #expect(c.setManual(percent: 50, seconds: 600) != nil)
        // 4 s of waiting, under the 5 s the app gives a request.
        #expect(clock.pauses == 40)
        #expect(clock.uptime - Clock.start < 5)
        #expect(c.status().mode == "automatic")
        #expect(smc.values["Ftst"] == 0)
        #expect(smc.modes() == [0, 0])
        #expect(!c.needsRevert)
    }

    /// The plain method (the only one on Mac17,6) is unchanged: one write, no waiting.
    @Test func plainMethodDoesNotWaitOrRetry() {
        let smc = FakeFanSMC(), clock = Clock(t0)
        smc.refuseManualMode = 1
        let c = make(smc, clock: clock)
        #expect(c.setManual(percent: 50, seconds: 600) != nil)
        #expect(clock.pauses == 0)
        #expect(smc.wrote("F0md", 1) == 1)
        #expect(c.status().mode == "automatic")

        let ok = FakeFanSMC()
        let d = make(ok, clock: clock)
        #expect(d.setManual(percent: 50, seconds: 600) == nil)
        #expect(clock.pauses == 0)
        #expect(ok.writes.map(\.key) == ["F0md", "F0Tg", "F1md", "F1Tg"])
    }

    /// The read-back decides: a refused write on a fan that reads automatic is not a failure.
    @Test func refusedWriteOnAFanThatReadsAutomaticIsConfirmed() {
        let smc = FakeFanSMC()
        smc.refusedKeys = ["F0md", "F1md"]
        let c = make(smc)
        c.start()
        #expect(!c.needsRevert)
        #expect(c.setAutomatic() == nil)

        // Refused and still reading manual: a failure, retried.
        smc.values["F1md"] = 1
        #expect(c.setAutomatic() != nil)
        #expect(c.needsRevert)
        smc.refusedKeys = []
        c.tick()
        #expect(!c.needsRevert)
        #expect(smc.modes() == [0, 0])
    }

    // MARK: Mode value 3

    /// A mode key can read 3 while macOS is in control; only 1 is manual.
    @Test func modeThreeCountsAsAutomatic() {
        let smc = FakeFanSMC()
        smc.values["F0md"] = 3
        smc.values["F1md"] = 3
        smc.ignoreModeWrites = true
        let c = make(smc)
        c.start()
        #expect(c.status().lastRevert == nil)   // not "definitely manual"
        #expect(!c.needsRevert)                 // the read-back confirms the revert
        #expect(c.setAutomatic() == nil)
        for _ in 0 ..< 3 { c.tick() }
        #expect(!c.needsRevert)

        // 1 is still manual and still unconfirmed.
        smc.values["F1md"] = 1
        #expect(c.setAutomatic() != nil)
        #expect(c.needsRevert)
    }

    // MARK: M1

    /// An SMC that could not be opened is a failed revert, retried until it can be confirmed.
    @Test func unavailableSMCIsAFailedRevertAndIsRetried() {
        let smc = FakeFanSMC()
        smc.values["F0md"] = 1 // left in manual by a crash
        smc.isAvailable = false
        let c = make(smc)
        c.start()
        #expect(c.needsRevert)
        #expect(c.setManual(percent: 100, seconds: 600) != nil)
        c.tick()
        #expect(c.needsRevert)

        smc.isAvailable = true
        c.tick()
        #expect(smc.modes() == [0, 0])
        #expect(!c.needsRevert)
    }

    // MARK: M2

    @Test func setManualIsRefusedBetweenWillSleepAndDidWake() {
        let smc = FakeFanSMC()
        let c = make(smc)
        #expect(c.setManual(percent: 50, seconds: 600) == nil)
        c.willSleep()
        #expect(smc.modes() == [0, 0])
        #expect(c.setManual(percent: 50, seconds: 600) != nil)
        #expect(c.setManual(percent: 100, seconds: 600) != nil)
        #expect(smc.modes() == [0, 0])
        #expect(c.status().mode == "automatic")
        #expect(c.status().lastRevert == RevertReason.sleep.rawValue)

        c.didWake()
        #expect(c.setManual(percent: 50, seconds: 600) == nil)
        #expect(smc.modes() == [1, 1])
    }

    @Test func selfTestDoesNotStartWhileGoingToSleep() async {
        let smc = FakeFanSMC()
        smc.fansFollowTarget = true
        let saved = Box<[String?]>([])
        let c = make(smc, saved: saved)
        c.willSleep()
        #expect(await c.selfTest() == nil)
        #expect(smc.wrote("F0md", 1) == 0)
        #expect(saved.value.isEmpty)        // the stored method is untouched
        #expect(c.writeMethod == "plain")
    }

    // MARK: M3

    @Test func terminateKeepsRetryingUntilTheRevertIsConfirmed() {
        let smc = FakeFanSMC(), clock = Clock(t0)
        let c = make(smc, clock: clock)
        #expect(c.setManual(percent: 50, seconds: 600) == nil)
        smc.failWrites = true
        clock.onPause = { if clock.pauses == 25 { smc.failWrites = false } }
        c.terminate()
        #expect(clock.pauses == 25) // 2.5 s in; the old code gave up after 0.2 s
        #expect(smc.modes() == [0, 0])
        #expect(!c.needsRevert)
        #expect(c.status().lastRevert == RevertReason.terminated.rawValue)
    }

    @Test func terminateStopsAfterItsBudget() {
        let smc = FakeFanSMC(), clock = Clock(t0)
        let c = make(smc, clock: clock)
        #expect(c.setManual(percent: 50, seconds: 600) == nil)
        smc.failWrites = true
        c.terminate()
        let waited = clock.uptime - Clock.start
        #expect(waited >= 4.5 && waited <= FanEngine.terminateBudget + 0.5)
        #expect(FanEngine.terminateBudget <= 10) // launchd kills after 20 s
        #expect(c.needsRevert)
        #expect(c.status().mode == "automatic")
    }

    // MARK: Self-test, M4, M5

    @Test func selfTestFindsThePlainMethodAndEndsInAutomatic() async {
        let smc = FakeFanSMC()
        smc.fansFollowTarget = true
        let saved = Box<[String?]>([])
        let c = make(smc, method: nil, saved: saved)
        #expect(await c.selfTest() == "plain")
        #expect(saved.value == ["plain"])
        #expect(c.writeMethod == "plain")
        #expect(smc.modes() == [0, 0])
        #expect(!c.selfTestPending)
        #expect(!smc.writes.contains { $0.key == "Ftst" })
    }

    /// A Mac where the mode only takes after `Ftst = 1`, and only a while after: the trial
    /// waits for it instead of failing on the first refusal.
    @Test func selfTestFindsTheFtstMethodAfterWaitingForTheModeWrite() async {
        let smc = FakeFanSMC(), clock = Clock(t0)
        smc.values["Ftst"] = 0
        smc.manualNeedsFtst = true
        smc.fansFollowTarget = true
        let saved = Box<[String?]>([])
        let c = make(smc, clock: clock, method: nil, saved: saved)
        smc.refusalsAfterFtst = 30 // macOS lets go 3 s after `Ftst = 1`
        #expect(await c.selfTest() == "ftst")
        // One plain attempt (dropped), then 30 refused and 1 accepted under ftst.
        #expect(smc.wrote("F0md", 1) == 32)
        #expect(saved.value == ["ftst"])
        #expect(smc.values["Ftst"] == 0)
        #expect(smc.modes() == [0, 0])
        #expect(!c.needsRevert)
    }

    @Test func selfTestGivesUpOnFtstAfterItsWait() async {
        let smc = FakeFanSMC(), clock = Clock(t0)
        smc.values["Ftst"] = 0
        smc.refuseManualMode = .max
        let saved = Box<[String?]>([])
        let c = make(smc, clock: clock, method: "plain", saved: saved)
        #expect(await c.selfTest() == nil)
        #expect(saved.value == [nil])
        #expect(smc.values["Ftst"] == 0)
        #expect(smc.modes() == [0, 0])
        // One plain attempt, then one ftst attempt plus a retry every 0.1 s for the same wait
        // `setManual` allows, so the test cannot pass where a later request would give up.
        #expect(FanEngine.ftstSelfTestWait == FanEngine.ftstWait)
        #expect(smc.wrote("F0md", 1) == 2 + Int(FanEngine.ftstWait / FanEngine.ftstRetryPause))
    }

    /// M4: the test is pending from the moment it is asked for, so a `setManual` that was
    /// queued right behind it is refused instead of being accepted and then undone.
    @Test func setManualBehindASelfTestIsRefused() async {
        let smc = FakeFanSMC()
        smc.fansFollowTarget = true
        let c = make(smc, method: "plain")
        let run = c.startSelfTest()
        #expect(c.selfTestPending)
        #expect(c.setManual(percent: 50, seconds: 600) != nil)
        #expect(smc.writes.isEmpty)
        #expect(c.status().mode == "automatic")

        #expect(await run.value == "plain")
        #expect(!c.selfTestPending)
        #expect(c.setManual(percent: 50, seconds: 600) == nil)
    }

    @Test func secondCallJoinsARunningSelfTest() async {
        let smc = FakeFanSMC()
        smc.fansFollowTarget = true
        let c = make(smc, method: nil)
        let first = c.startSelfTest()
        let second = c.startSelfTest()
        #expect(await first.value == "plain")
        #expect(await second.value == "plain")
        #expect(smc.wrote("F0md", 1) == 1) // one trial, not two
    }

    /// M5: a call that arrives while a cancelled run is still winding down gets a fresh run's
    /// result, not the cancelled run's nil.
    @Test func selfTestAfterACancelledRunStartsAFreshOne() async {
        let smc = FakeFanSMC(), clock = Clock(t0)
        smc.fansFollowTarget = true
        let saved = Box<[String?]>([])
        let c = make(smc, clock: clock, method: nil, saved: saved)
        let second = Box<Task<String?, Never>?>(nil)
        // Three samples into the first trial, the app asks for automatic and then for a new test.
        clock.onSleep = {
            guard clock.sleeps == 3 else { return }
            #expect(c.setAutomatic() == nil)
            second.value = c.startSelfTest()
            #expect(c.selfTestPending)
            #expect(c.setManual(percent: 50, seconds: 600) != nil)
        }
        let first = c.startSelfTest()
        #expect(await first.value == nil)
        let rerun = await second.value?.value
        #expect(rerun == "plain")
        #expect(saved.value == ["plain"])   // the cancelled run stored nothing
        #expect(smc.modes() == [0, 0])
        #expect(!c.selfTestPending)
    }

    /// A test that is cancelled before its first step never touches a fan.
    @Test func selfTestCancelledBeforeItStartsDoesNothing() async {
        let smc = FakeFanSMC()
        smc.fansFollowTarget = true
        let saved = Box<[String?]>([])
        let c = make(smc, saved: saved)
        let run = c.startSelfTest()
        c.willSleep()
        #expect(await run.value == nil)
        #expect(smc.wrote("F0md", 1) == 0)
        #expect(saved.value.isEmpty)
        #expect(!c.selfTestPending)
    }

    // MARK: M6

    @Test func absurdFanCountNeverTraps() {
        for bad in [Double.nan, .infinity, -.infinity] {
            let smc = FakeFanSMC()
            smc.values["FNum"] = bad
            let c = make(smc)
            c.start()
            #expect(c.needsRevert)   // not a number: unreadable, retried
            #expect(c.setManual(percent: 50, seconds: 600) != nil)
        }

        let huge = FakeFanSMC()
        huge.values["FNum"] = 1e300
        let c = make(huge)
        c.start()
        // Clamped to 16: fans 2…15 do not exist, so the revert cannot be confirmed, but
        // nothing loops for long or traps.
        #expect(huge.writes.filter { $0.key.hasSuffix("md") }.count == 16)
        #expect(c.needsRevert)

        let negative = FakeFanSMC()
        negative.values["FNum"] = -4
        let d = make(negative)
        d.start()
        #expect(!d.needsRevert)
        #expect(d.setManual(percent: 50, seconds: 600) != nil) // no fans
    }
}
