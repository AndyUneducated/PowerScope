import Foundation
import Testing
@testable import PowerScope

/// Spec: chip temperature and fans are read once a second only while something shows them
/// live (Cooling page, the open menu bar panel, Raw Data) or a fan mode runs; otherwise every
/// 5 s, which is what history needs.
struct ThermalCadenceTests {
    private let t0: TimeInterval = 1_000_000

    @Test func intervalFollowsDemand() {
        #expect(ThermalDemand().interval == 5)
        #expect(!ThermalDemand().needsLive)
        #expect(ThermalDemand(coolingPage: true).interval == 1)
        #expect(ThermalDemand(panel: true).interval == 1)
        #expect(ThermalDemand(rawData: true).interval == 1)
        #expect(ThermalDemand(fanMode: true).interval == 1)
        #expect(ThermalDemand(coolingPage: true, panel: true, rawData: true, fanMode: true).interval == 1)
    }

    /// Runs the clock with one tick per `every` seconds for `seconds`.
    private func run(demand: ThermalDemand, hasBattery: Bool = true, seconds: Int = 60,
                     every: TimeInterval = 1) -> [(t: TimeInterval, step: SamplingClock.Step)] {
        var clock = SamplingClock(windowStart: t0)
        var steps: [(TimeInterval, SamplingClock.Step)] = []
        var t: TimeInterval = every
        while t <= Double(seconds) + 0.001 {
            steps.append((t, clock.step(now: t0 + t, demand: demand, hasBattery: hasBattery)))
            t += every
        }
        return steps
    }

    @Test func idleReadsEveryFiveSecondsAndEveryHistoryWindowGetsAFreshReading() {
        let steps = run(demand: ThermalDemand())
        let flushes = steps.filter(\.step.flushHistory)
        let reads = steps.filter(\.step.readThermal)
        #expect(flushes.map(\.t) == stride(from: 5.0, through: 60, by: 5).map { $0 })
        // Every window closes with a reading taken that tick.
        #expect(flushes.allSatisfy { $0.step.readThermal })
        // The first tick reads (nothing read yet); after that, only at the 5 s marks.
        #expect(reads.map(\.t) == [1] + stride(from: 5.0, through: 60, by: 5).map { $0 })
    }

    @Test func liveDemandReadsEverySecondAndHistoryStillEveryFive() {
        for demand in [ThermalDemand(coolingPage: true), ThermalDemand(panel: true),
                       ThermalDemand(rawData: true), ThermalDemand(fanMode: true)] {
            let steps = run(demand: demand)
            #expect(steps.allSatisfy { $0.step.readThermal })
            #expect(steps.filter(\.step.flushHistory).count == 12)
        }
    }

    /// Battery notifications add ticks between the 1 s timer ticks; they do not add SMC reads.
    @Test func extraTicksDoNotAddReads() {
        var clock = SamplingClock(windowStart: t0)
        let live = ThermalDemand(panel: true)
        #expect(clock.step(now: t0 + 1, demand: live, hasBattery: true).readThermal)
        #expect(!clock.step(now: t0 + 1.3, demand: live, hasBattery: true).readThermal)
        #expect(clock.step(now: t0 + 2, demand: live, hasBattery: true).readThermal)
        #expect(!clock.step(now: t0 + 3, demand: ThermalDemand(), hasBattery: true).readThermal)
    }

    /// Without a battery there is no history window; the reading still refreshes every 5 s.
    @Test func noBatteryReadsEveryFiveSecondsWithoutHistory() {
        let steps = run(demand: ThermalDemand(), hasBattery: false, seconds: 20)
        #expect(steps.filter(\.step.flushHistory).isEmpty)
        #expect(steps.filter(\.step.readThermal).map(\.t) == [1, 6, 11, 16])
    }

    /// A view that starts showing live values asks for a reading at once.
    @Test func becomingLiveReadsAtOnce() {
        var clock = SamplingClock(windowStart: t0)
        _ = clock.step(now: t0 + 1, demand: ThermalDemand(), hasBattery: true)
        #expect(!clock.step(now: t0 + 2, demand: ThermalDemand(), hasBattery: true).readThermal)
        clock.didReadThermal(at: t0 + 2.5)
        #expect(!clock.step(now: t0 + 3, demand: ThermalDemand(coolingPage: true), hasBattery: true).readThermal)
        #expect(clock.step(now: t0 + 3.5, demand: ThermalDemand(coolingPage: true), hasBattery: true).readThermal)
    }

    @Test func restartWindowMovesTheNextFlush() {
        var clock = SamplingClock(windowStart: t0)
        clock.restartWindow(at: t0 + 3)
        #expect(!clock.step(now: t0 + 5, demand: ThermalDemand(), hasBattery: true).flushHistory)
        #expect(clock.step(now: t0 + 8, demand: ThermalDemand(), hasBattery: true).flushHistory)
    }

    /// The first window after wake (or any long pause) must not be stamped "now" while it
    /// averages readings from before the pause: the clock asks for them to be dropped and
    /// starts a full new window.
    @Test func longPauseDropsTheOpenWindow() {
        var clock = SamplingClock(windowStart: t0)
        for t in 1...3 {
            let step = clock.step(now: t0 + Double(t), demand: ThermalDemand(), hasBattery: true)
            #expect(!step.dropStaleWindow)
        }
        // The Mac slept for an hour.
        let wake = t0 + 3603
        let first = clock.step(now: wake, demand: ThermalDemand(), hasBattery: true)
        #expect(first.dropStaleWindow)
        #expect(!first.flushHistory)
        #expect(first.readThermal)
        // The next window is a full 5 s from the wake.
        let steps = (1...5).map { clock.step(now: wake + Double($0), demand: ThermalDemand(), hasBattery: true) }
        #expect(steps.map(\.flushHistory) == [false, false, false, false, true])
        #expect(steps.allSatisfy { !$0.dropStaleWindow })
    }

    /// Ticks a few seconds late (a busy main thread) are not a pause.
    @Test func lateTicksKeepTheWindow() {
        var clock = SamplingClock(windowStart: t0)
        _ = clock.step(now: t0 + 1, demand: ThermalDemand(), hasBattery: true)
        let late = clock.step(now: t0 + 1 + SamplingClock.staleGap, demand: ThermalDemand(), hasBattery: true)
        #expect(!late.dropStaleWindow)
        #expect(late.flushHistory)
    }
}
