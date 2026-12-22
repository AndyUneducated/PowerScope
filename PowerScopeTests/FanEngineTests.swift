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
    var unreadable: Set<String> = []
    var failWrites = false
    /// Writes report success but the mode keys keep their value.
    var ignoreModeWrites = false
    var writes: [(key: String, value: Double)] = []

    struct Failure: Error {}

    func exists(_ key: String) -> Bool { values[key] != nil }

    func read(_ key: String) -> Double? { unreadable.contains(key) ? nil : values[key] }

    func writeUInt8(_ key: String, _ value: UInt8) throws { try write(key, Double(value)) }

    func writeFloat(_ key: String, _ value: Double) throws { try write(key, value) }

    private func write(_ key: String, _ value: Double) throws {
        writes.append((key, value))
        guard !failWrites, values[key] != nil else { throw Failure() }
        if ignoreModeWrites, key.hasSuffix("md") { return }
        values[key] = value
    }

    func modes() -> [Double?] { [values["F0md"], values["F1md"]] }
}

struct FanEngineTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private final class Clock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    private func make(_ smc: FakeFanSMC, clock: Clock? = nil, chip: Double? = 50) -> FanEngine {
        let clock = clock ?? Clock(t0)
        return FanEngine(writer: smc, chipTemperature: { chip }, now: { clock.now },
                             storedMethod: "plain", saveMethod: { _ in })
    }

    /// Full speed ignores the chip temperature, so the helper does not read it (I1).
    @Test func fullSpeedSkipsTheChipRead() {
        final class Counter { var reads = 0 }
        let counter = Counter()
        let smc = FakeFanSMC()
        let clock = Clock(t0)
        let c = FanEngine(writer: smc, chipTemperature: { counter.reads += 1; return 50 }, now: { clock.now },
                          storedMethod: "plain", saveMethod: { _ in })
        #expect(c.setManual(percent: 100, seconds: 600) == nil)
        for second in 1 ... 5 {
            clock.now = t0.addingTimeInterval(Double(second))
            c.tick()
        }
        #expect(counter.reads == 0)

        #expect(c.setManual(percent: 50, seconds: 600) == nil)
        let afterSet = counter.reads
        #expect(afterSet >= 1)
        clock.now = t0.addingTimeInterval(6)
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
        clock.now = t0.addingTimeInterval(11)
        c.tick()
        #expect(c.status().mode == "automatic")
        #expect(c.status().lastRevert == RevertReason.expired.rawValue)
        #expect(c.needsRevert)

        smc.failWrites = false
        clock.now = t0.addingTimeInterval(12)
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
            clock.now = t0.addingTimeInterval(second)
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
}
