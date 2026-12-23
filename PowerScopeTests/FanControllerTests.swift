import Foundation
import Testing
@testable import PowerScope

/// A helper that answers at once and records every request.
private final class FakeHelper: FanHelperClient {
    enum Call: Equatable {
        case setAutomatic
        case setManual(percent: Double, seconds: Double)
        case status
        case heartbeat
        case selfTest
        case reset
    }

    var calls: [Call] = []
    var onDisconnect: (() -> Void)?
    var helperStatus = FanHelperStatus(version: FanHelperProtocol.version, mode: "automatic",
                                       percent: nil, until: nil, lastRevert: nil, writeMethod: "plain")
    /// Status calls throw (helper unreachable).
    var unreachable = false
    /// What `setManual` answers (nil = accepted).
    var manualReply: String?
    var selfTestReply: String? = "plain"
    /// Runs inside `selfTest`, e.g. to change the status the next call sees.
    var duringSelfTest: (() -> Void)?

    struct Unreachable: Error {}

    /// `setAutomatic` takes this long to answer (a helper that hangs).
    var setAutomaticDelay: Duration?

    func setAutomatic() async throws -> String? {
        calls.append(.setAutomatic)
        if let setAutomaticDelay { try? await Task.sleep(for: setAutomaticDelay) }
        if unreachable { throw Unreachable() }
        helperStatus.mode = "automatic"
        return nil
    }

    func setManual(percent: Double, seconds: Double) async throws -> String? {
        calls.append(.setManual(percent: percent, seconds: seconds))
        if unreachable { throw Unreachable() }
        if manualReply == nil { helperStatus.mode = "manual" }
        return manualReply
    }

    func status() async throws -> FanHelperStatus {
        calls.append(.status)
        if unreachable { throw Unreachable() }
        return helperStatus
    }

    func heartbeat() { calls.append(.heartbeat) }

    func selfTest() async throws -> String? {
        calls.append(.selfTest)
        if unreachable { throw Unreachable() }
        duringSelfTest?()
        return selfTestReply
    }

    func reset() { calls.append(.reset) }

    var manualCalls: [Call] { calls.filter { if case .setManual = $0 { true } else { false } } }
}

private final class FakeRunner: PrivilegedRunner {
    var scripts: [String] = []
    var installed: Bool
    /// Thrown by the install script (before anything is installed).
    var installError: FanControlError?
    /// Thrown by the uninstall script (nothing is removed).
    var uninstallError: FanControlError?
    init(installed: Bool) { self.installed = installed }

    func run(shellScript: String) async throws {
        scripts.append(shellScript)
        let installing = shellScript.contains("bootstrap")
        if installing, let installError { throw installError }
        if !installing, let uninstallError { throw uninstallError }
        installed = installing
    }
}

/// Counts App Nap holds.
private final class FakeActivity: FanActivity {
    var begins = 0
    var ends = 0
    var isHeld: Bool { begins > ends }
    func begin() { begins += 1 }
    func end() { ends += 1 }
}

@MainActor
struct FanControllerTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
    static let appHash = String(repeating: "a1", count: 20)
    static let helperHash = String(repeating: "b2", count: 20)

    private final class Clock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    private func make(_ helper: FakeHelper, installed: Bool = true, clock: Clock? = nil,
                      executable: String = "/Applications/PowerScope.app/Contents/MacOS/PowerScope",
                      runner: FakeRunner? = nil, hasFans: Bool = true,
                      activity: FakeActivity = FakeActivity()) async -> (FanController, FakeRunner) {
        let clock = clock ?? Clock(t0)
        let runner = runner ?? FakeRunner(installed: installed)
        let defaults = UserDefaults(suiteName: "FanControllerTests-\(UUID().uuidString)")!
        let c = FanController(client: helper, runner: runner,
                              isInstalled: { runner.installed }, hasFans: { hasFans },
                              executablePath: executable,
                              embeddedHelperPath: "/Applications/PowerScope.app/Contents/Library/LaunchServices/local.powerscope.fanhelper",
                              defaults: defaults, now: { clock.now }, sleep: { _ in }, autoHeartbeat: false,
                              selfCDHash: { Self.appHash }, fileCDHash: { _ in Self.helperHash },
                              activity: activity)
        await c.start()
        return (c, runner)
    }

    // MARK: From the brief

    @Test func boostSendsFullSpeedForTenMinutes() async {
        let helper = FakeHelper()
        let (c, _) = await make(helper)
        c.boost(minutes: 10)
        await c.settle()
        #expect(helper.manualCalls == [.setManual(percent: 100, seconds: 600)])
        #expect(c.mode == .boost)
        #expect(c.endsAt == t0.addingTimeInterval(600))
        #expect(c.remaining(now: t0.addingTimeInterval(78)) == 522)
    }

    @Test func extendCapsAtSixtyMinutes() async {
        let helper = FakeHelper()
        let clock = Clock(t0)
        let (c, _) = await make(helper, clock: clock)
        c.boost(minutes: 30)
        clock.now = t0.addingTimeInterval(60)
        for _ in 0..<5 { c.extend() }
        await c.settle()
        #expect(c.endsAt == t0.addingTimeInterval(3600))
        // Sent as the time left from now, never past the cap.
        #expect(helper.manualCalls.last == .setManual(percent: 100, seconds: 3540))
    }

    @Test func manualLastsSixtyMinutes() async {
        let helper = FakeHelper()
        let clock = Clock(t0)
        let (c, _) = await make(helper, clock: clock)
        c.setManual(percent: 40)
        await c.settle()
        #expect(c.mode == .manual(percent: 40))
        #expect(c.endsAt == t0.addingTimeInterval(3600))
        #expect(helper.manualCalls == [.setManual(percent: 40, seconds: 3600)])

        // A new speed keeps the same end time.
        clock.now = t0.addingTimeInterval(600)
        c.setManual(percent: 70)
        await c.settle()
        #expect(c.endsAt == t0.addingTimeInterval(3600))
        #expect(helper.manualCalls.last == .setManual(percent: 70, seconds: 3000))
    }

    @Test func heartbeatOnlyWhileActive() async {
        let helper = FakeHelper()
        let (c, _) = await make(helper)
        #expect(!c.isHeartbeating)
        await c.pulse()
        #expect(!helper.calls.contains(.heartbeat))

        c.boost(minutes: 10)
        #expect(c.isHeartbeating)
        await c.pulse()
        #expect(helper.calls.filter { $0 == .heartbeat }.count == 1)

        c.setAutomatic()
        await c.settle()
        #expect(!c.isHeartbeating)
        await c.pulse()
        #expect(helper.calls.filter { $0 == .heartbeat }.count == 1)
        #expect(helper.calls.last == .setAutomatic)
    }

    @Test func statusRevertUpdatesMode() async {
        let helper = FakeHelper()
        let (c, _) = await make(helper)
        c.setManual(percent: 30)
        await c.settle()
        helper.helperStatus.mode = "automatic"
        helper.helperStatus.lastRevert = "overheat"
        await c.pulse()
        #expect(c.mode == .automatic)
        #expect(c.endsAt == nil)
        #expect(c.lastRevertReason == .overheat)
        #expect(!c.isHeartbeating)
    }

    @Test func relaunchStartsAutomatic() async {
        // A previous run left the helper in manual (it quit less than 10 s ago).
        let helper = FakeHelper()
        helper.helperStatus.mode = "manual"
        helper.helperStatus.percent = 100
        helper.helperStatus.until = t0.addingTimeInterval(300)
        let (c, _) = await make(helper)
        #expect(c.mode == .automatic)
        #expect(c.endsAt == nil)
        #expect(!c.isHeartbeating)
        #expect(helper.calls.contains(.setAutomatic))
        #expect(c.availability == .installed)
    }

    // MARK: Rulings

    @Test func versionMismatchNeedsUpdate() async {
        let helper = FakeHelper()
        helper.helperStatus.version = FanHelperProtocol.version + 1
        let (c, _) = await make(helper)
        #expect(c.availability == .needsUpdate)
        c.boost(minutes: 10)
        await c.settle()
        #expect(helper.manualCalls.isEmpty)
    }

    @Test func notInstalledAndNoFans() async {
        let (c, _) = await make(FakeHelper(), installed: false)
        #expect(c.availability == .notInstalled)
        let (d, _) = await make(FakeHelper(), hasFans: false)
        #expect(d.availability == .noFans)
    }

    @Test func helperRefusalIsShownAndModeStaysAutomatic() async {
        let helper = FakeHelper()
        helper.manualReply = "The chip temperature cannot be read on this Mac, so only full speed is available."
        let (c, _) = await make(helper)
        c.setManual(percent: 20)
        await c.settle()
        #expect(c.mode == .automatic)
        #expect(c.message == helper.manualReply)
        #expect(!c.isHeartbeating)
    }

    @Test func disconnectWhileActiveReconnectsOnceAndTakesHelpersReason() async {
        let helper = FakeHelper()
        let (c, _) = await make(helper)
        c.boost(minutes: 10)
        await c.settle()
        // The helper restarted: launchd brought it back and its startup check reverted.
        helper.helperStatus.mode = "automatic"
        helper.helperStatus.lastRevert = "startup"
        helper.calls.removeAll()
        helper.onDisconnect?()
        await c.settle()
        #expect(helper.calls == [.reset, .status])
        #expect(c.mode == .automatic)
        #expect(c.lastRevertReason == .startup)
    }

    @Test func disconnectWithHelperGoneFallsBackToAutomatic() async {
        let helper = FakeHelper()
        let (c, _) = await make(helper)
        c.boost(minutes: 10)
        await c.settle()
        helper.unreachable = true
        helper.calls.removeAll()
        helper.onDisconnect?()
        await c.settle()
        #expect(helper.calls == [.reset, .status])
        #expect(c.mode == .automatic)
        #expect(c.message != nil)
    }

    @Test func disconnectWhileAutomaticDoesNothing() async {
        let helper = FakeHelper()
        let (c, _) = await make(helper)
        helper.calls.removeAll()
        helper.onDisconnect?()
        await c.settle()
        #expect(helper.calls.isEmpty)
    }

    @Test func userActionClearsLastRevertReason() async {
        let helper = FakeHelper()
        let (c, _) = await make(helper)
        c.boost(minutes: 10)
        await c.settle()
        helper.helperStatus.mode = "automatic"
        helper.helperStatus.lastRevert = "expired"
        await c.pulse()
        #expect(c.lastRevertReason == .expired)
        c.boost(minutes: 10)
        #expect(c.lastRevertReason == nil)
    }

    // MARK: Install and self-test

    @Test func installRefusedOutsideApplications() async {
        let helper = FakeHelper()
        let runner = FakeRunner(installed: false)
        let (c, _) = await make(helper, installed: false,
                                executable: "/Users/me/Downloads/PowerScope.app/Contents/MacOS/PowerScope", runner: runner)
        await #expect(throws: FanControlError.self) { try await c.install() }
        #expect(runner.scripts.isEmpty)
        #expect(c.message == "Move PowerScope to the Applications folder to enable fan control.")
        #expect(c.availability == .notInstalled)
    }

    @Test func installRunsScriptThenSelfTest() async throws {
        let helper = FakeHelper()
        helper.helperStatus.writeMethod = nil
        let runner = FakeRunner(installed: false)
        let (c, _) = await make(helper, installed: false, runner: runner)
        helper.calls.removeAll()
        try await c.install()
        #expect(runner.scripts.count == 1)
        #expect(runner.scripts[0].contains("launchctl bootstrap system"))
        #expect(helper.calls.contains(.selfTest))
        #expect(c.availability == .installed)
    }

    @Test func nilSelfTestWithNoMethodMeansUnsupported() async throws {
        let helper = FakeHelper()
        helper.helperStatus.writeMethod = nil
        helper.selfTestReply = nil
        let runner = FakeRunner(installed: false)
        let (c, _) = await make(helper, installed: false, runner: runner)
        try await c.install()
        #expect(c.availability == .unsupported)
        #expect(c.message == "Fan control is not supported on this Mac")
        #expect(runner.scripts.count == 2)
        #expect(runner.scripts[1].contains("bootout system/local.powerscope.fanhelper"))
        #expect(!runner.installed)
    }

    @Test func nilSelfTestWithStoredMethodIsSupported() async throws {
        let helper = FakeHelper()
        helper.selfTestReply = nil   // e.g. cancelled, but an earlier run passed
        helper.helperStatus.writeMethod = "plain"
        let runner = FakeRunner(installed: false)
        let (c, _) = await make(helper, installed: false, runner: runner)
        try await c.install()
        #expect(c.availability == .installed)
        #expect(runner.scripts.count == 1)
    }

    @Test func cancelledSelfTestIsNotUnsupported() async {
        let helper = FakeHelper()
        helper.helperStatus.writeMethod = nil
        helper.selfTestReply = nil
        let runner = FakeRunner(installed: false)
        let (c, _) = await make(helper, installed: false, runner: runner)
        // A revert recorded during the run means the test was cut short (sleep, wake, SIGTERM).
        helper.duringSelfTest = { helper.helperStatus.lastRevert = "sleep" }
        await #expect(throws: FanControlError.self) { try await c.install() }
        #expect(c.availability != .unsupported)
        #expect(runner.scripts.count == 1)
    }

    @Test func sleepDuringSelfTestIsNotUnsupported() async {
        let helper = FakeHelper()
        helper.helperStatus.writeMethod = nil
        helper.selfTestReply = nil
        let runner = FakeRunner(installed: false)
        let (c, _) = await make(helper, installed: false, runner: runner)
        helper.duringSelfTest = { c.systemWillSleep() }
        await #expect(throws: FanControlError.self) { try await c.install() }
        #expect(c.availability != .unsupported)
        #expect(runner.scripts.count == 1)
    }

    @Test func uninstallRestoresAutomaticFirst() async throws {
        let helper = FakeHelper()
        let runner = FakeRunner(installed: true)
        let (c, _) = await make(helper, runner: runner)
        c.boost(minutes: 10)
        await c.settle()
        helper.calls.removeAll()
        try await c.uninstall()
        #expect(helper.calls.first == .setAutomatic)
        #expect(runner.scripts.count == 1)
        #expect(c.mode == .automatic)
        #expect(c.availability == .notInstalled)
    }

    @Test func revertReasonCopy() {
        #expect(FanController.revertText(.expired) == "time is up")
        #expect(FanController.revertText(.noHeartbeat) == "PowerScope stopped responding")
        #expect(FanController.revertText(.sleep) == "the Mac went to sleep")
        #expect(FanController.revertText(.overheat, unit: .celsius) == "chip reached 95 °C")
        #expect(FanController.revertText(.terminated) == "the helper restarted")
        #expect(FanController.revertText(.startup) == "the helper restarted")
    }

    @Test func countdownText() {
        #expect(FanController.countdown(3130) == "52:10")
        #expect(FanController.countdown(522) == "8:42")
        #expect(FanController.countdown(3600) == "60:00")
        #expect(FanController.countdown(0.4) == "0:01")
        #expect(FanController.countdown(0) == "0:00")
    }

    // MARK: Display fixes after the hardware checks

    @Test func selfTestIsNotBlamedOnAnotherAppOrShownAsNeedingAnUpdate() async throws {
        let helper = FakeHelper()
        helper.helperStatus.writeMethod = nil
        let clock = Clock(t0)
        let runner = FakeRunner(installed: false)
        let (c, _) = await make(helper, installed: false, clock: clock, runner: runner)
        var blamedAnotherApp: Bool?
        var availabilityDuringTest: FanController.Availability?
        helper.duringSelfTest = { [self] in
            // The self-test holds fan 0 in manual for about half a minute.
            clock.now = t0.addingTimeInterval(20)
            blamedAnotherApp = c.anotherAppIsControlling(manualFans(), now: clock.now)
            availabilityDuringTest = c.availability
        }
        try await c.install()
        #expect(blamedAnotherApp == false)
        #expect(availabilityDuringTest == .notInstalled)
        #expect(c.availability == .installed)
        // The fan readings lag the end of the test by a moment.
        #expect(!c.anotherAppIsControlling(manualFans(), now: clock.now.addingTimeInterval(2)))
        #expect(c.anotherAppIsControlling(manualFans(), now: clock.now.addingTimeInterval(10)))
    }

    @Test func helperThatDoesNotStartAfterInstallNeedsUpdate() async {
        let helper = FakeHelper()
        helper.unreachable = true
        let runner = FakeRunner(installed: false)
        let (c, _) = await make(helper, installed: false, runner: runner)
        await #expect(throws: FanControlError.self) { try await c.install() }
        #expect(c.availability == .needsUpdate)
        #expect(c.message == "The fan helper did not start.")
    }

    @Test func relaunchShowsWhyTheHelperTookTheFansBack() async {
        // PowerScope was killed during a mode; the helper reverted after 10 s without heartbeats.
        let helper = FakeHelper()
        helper.helperStatus.lastRevert = RevertReason.noHeartbeat.rawValue
        let (c, _) = await make(helper)
        #expect(c.mode == .automatic)
        #expect(c.lastRevertReason == .noHeartbeat)
        c.boost(minutes: 10)
        #expect(c.lastRevertReason == nil)
    }

    @Test func relaunchThatCancelsALeftoverModeShowsNoReason() async {
        let helper = FakeHelper()
        helper.helperStatus.mode = "manual"
        helper.helperStatus.lastRevert = RevertReason.expired.rawValue   // from an older mode
        let (c, _) = await make(helper)
        #expect(helper.calls.contains(.setAutomatic))
        #expect(c.lastRevertReason == nil)
    }

    @Test func unreachableHelperThrowsInsteadOfCrashing() async {
        // XPC reports a missing or refusing helper on its own queue, not the main actor.
        let client = XPCFanHelperClient(machServiceName: "local.powerscope.fanhelper.missing-in-tests")
        await #expect(throws: (any Error).self) { _ = try await client.status() }
        client.heartbeat()
        try? await Task.sleep(for: .milliseconds(300))
        client.reset()
    }

    // MARK: Fix round 1

    private func manualFans() -> [FanReading] {
        [FanReading(index: 0, actual: 5000, target: 5349, min: 1350, max: 5349, isManual: true, percent: 90)]
    }

    @Test func refusalWhileBoostingHandsHelperBackAndBlamesNoOtherApp() async {
        let helper = FakeHelper()
        let clock = Clock(t0)
        let (c, _) = await make(helper, clock: clock)
        c.boost(minutes: 10)
        await c.settle()
        #expect(helper.helperStatus.mode == "manual")

        clock.now = t0.addingTimeInterval(120)
        helper.manualReply = "The chip temperature cannot be read on this Mac, so only full speed is available."
        helper.calls.removeAll()
        c.setManual(percent: 30)
        await c.settle()
        #expect(helper.calls == [.setManual(percent: 30, seconds: 3600), .setAutomatic])
        #expect(helper.helperStatus.mode == "automatic")
        #expect(c.mode == .automatic)
        #expect(c.message == helper.manualReply)
        // The fans still read manual for a moment; that is PowerScope's own change, not another app.
        #expect(!c.anotherAppIsControlling(manualFans(), now: t0.addingTimeInterval(122)))
        #expect(c.anotherAppIsControlling(manualFans(), now: t0.addingTimeInterval(130)))
    }

    @Test func unsupportedWithCancelledUninstallOffersRemove() async throws {
        let helper = FakeHelper()
        helper.helperStatus.writeMethod = nil
        helper.selfTestReply = nil
        let runner = FakeRunner(installed: false)
        runner.uninstallError = .cancelled
        let (c, _) = await make(helper, installed: false, runner: runner)
        try await c.install()
        #expect(c.availability == .unsupported)
        #expect(c.canRemove)
        #expect(c.message == "Fan control is not supported on this Mac. Remove the helper to clean up.")

        runner.uninstallError = nil
        try await c.uninstall()
        #expect(!c.canRemove)
        #expect(c.availability == .unsupported)
        #expect(c.message == "Fan control is not supported on this Mac")
    }

    @Test func rejectedConnectionMeansNeedsUpdate() async {
        // A rebuilt or updated app has a new cdhash: the helper refuses the connection.
        let helper = FakeHelper()
        helper.unreachable = true
        let (c, _) = await make(helper)
        #expect(c.availability == .needsUpdate)
        c.boost(minutes: 10)
        await c.settle()
        #expect(helper.manualCalls.isEmpty)
    }

    @Test func installPinsAppAndHelperHashes() async throws {
        let helper = FakeHelper()
        let runner = FakeRunner(installed: false)
        let (c, _) = await make(helper, installed: false, runner: runner)
        try await c.install()
        let script = try #require(runner.scripts.first)
        #expect(script.contains("'/Applications/PowerScope.app/Contents/MacOS/PowerScope' '\(Self.appHash)' > "))
        #expect(script.contains("/usr/bin/codesign --verify --strict --arch \(HelperInstaller.nativeArchitecture) -R '=cdhash H\"\(Self.helperHash)\"' \"$STAGE\""))
    }

    @Test func swappedHelperAbortsInstall() async {
        let helper = FakeHelper()
        let runner = FakeRunner(installed: false)
        runner.installError = .helperChanged
        let (c, _) = await make(helper, installed: false, runner: runner)
        await #expect(throws: FanControlError.self) { try await c.install() }
        #expect(c.message == "The helper in PowerScope.app changed during install. Try again.")
        #expect(c.availability == .notInstalled)
        #expect(!helper.calls.contains(.selfTest))
    }

    // MARK: Final review fixes

    /// I3: App Nap must not throttle the heartbeat, so an activity is held exactly while a
    /// mode runs, and every way back to Automatic ends it.
    @Test func appNapActivityHeldExactlyWhileAModeRuns() async {
        let helper = FakeHelper()
        let activity = FakeActivity()
        let (c, _) = await make(helper, activity: activity)
        #expect(activity.begins == 0)

        c.boost(minutes: 10)
        await c.settle()
        #expect(activity.begins == 1 && activity.isHeld)
        c.extend()
        c.setManual(percent: 40)
        c.setManual(percent: 60)
        await c.settle()
        #expect(activity.begins == 1)

        c.setAutomatic()
        await c.settle()
        #expect(activity.ends == 1 && !activity.isHeld)
        c.setAutomatic()
        #expect(activity.ends == 1)

        // The helper reverts by itself.
        c.setManual(percent: 40)
        await c.settle()
        helper.helperStatus.mode = "automatic"
        helper.helperStatus.lastRevert = RevertReason.overheat.rawValue
        await c.pulse()
        #expect(activity.begins == 2 && activity.ends == 2)

        // The helper refuses.
        helper.manualReply = "No."
        c.boost(minutes: 10)
        await c.settle()
        #expect(c.mode == .automatic)
        #expect(activity.begins == 3 && activity.ends == 3)

        // The helper cannot be reached.
        helper.manualReply = nil
        helper.unreachable = true
        c.boost(minutes: 10)
        await c.settle()
        #expect(activity.begins == 4 && activity.ends == 4)
    }

    /// M2: quitting during a mode hands the fans back to macOS first.
    @Test func quitSendsAutomaticWhileAModeRuns() async {
        let helper = FakeHelper()
        let activity = FakeActivity()
        let (c, _) = await make(helper, activity: activity)
        c.boost(minutes: 10)
        await c.settle()
        helper.calls.removeAll()
        await c.prepareToQuit(timeout: .seconds(5))
        #expect(helper.calls == [.setAutomatic])
        #expect(c.mode == .automatic)
        #expect(!activity.isHeld)
    }

    @Test func quitInAutomaticSendsNothing() async {
        let helper = FakeHelper()
        let (c, _) = await make(helper)
        helper.calls.removeAll()
        await c.prepareToQuit(timeout: .seconds(5))
        #expect(helper.calls.isEmpty)
    }

    /// A helper that does not answer never holds up quitting for longer than the timeout.
    @Test func quitWaitsAtMostTheTimeout() async {
        let helper = FakeHelper()
        let (c, _) = await make(helper)
        c.boost(minutes: 10)
        await c.settle()
        helper.setAutomaticDelay = .seconds(10)
        let start = ContinuousClock.now
        await c.prepareToQuit(timeout: .milliseconds(200))
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(helper.calls.last == .setAutomatic)
    }

    /// M1, M7: controls stay up while a mode runs (Back to Automatic is always reachable),
    /// and an unsupported Mac gets one line instead of buttons that cannot work.
    @Test func controlsVisibility() {
        #expect(FanUI.showsControls(mode: .boost, availability: .noFans, hasFanReadings: false))
        #expect(FanUI.showsControls(mode: .manual(percent: 40), availability: .noFans, hasFanReadings: false))
        #expect(!FanUI.showsControls(mode: .automatic, availability: .noFans, hasFanReadings: false))
        #expect(!FanUI.showsControls(mode: .automatic, availability: .installed, hasFanReadings: false))
        #expect(FanUI.showsControls(mode: .automatic, availability: .installed, hasFanReadings: true))

        #expect(FanUI.panelControls(mode: .automatic, availability: .unsupported) == .unsupported)
        #expect(FanUI.panelControls(mode: .automatic, availability: .installed) == .quickBoost)
        #expect(FanUI.panelControls(mode: .automatic, availability: .notInstalled) == .quickBoost)
        #expect(FanUI.panelControls(mode: .boost, availability: .unsupported) == .running)
        #expect(FanUI.panelControls(mode: .manual(percent: 10), availability: .installed) == .running)
    }

    /// M4: Remove follows the files on disk, also on a Mac that reads no fans.
    @Test func settingsButtons() {
        #expect(FanUI.settingsButtons(.noFans, canRemove: true) == [.remove])
        #expect(FanUI.settingsButtons(.noFans, canRemove: false) == [])
        #expect(FanUI.settingsButtons(.installed, canRemove: true) == [.remove])
        #expect(FanUI.settingsButtons(.needsUpdate, canRemove: true) == [.update, .remove])
        #expect(FanUI.settingsButtons(.notInstalled, canRemove: false) == [.enable])
        #expect(FanUI.settingsButtons(.unsupported, canRemove: true) == [.remove])
        #expect(FanUI.settingsButtons(.unsupported, canRemove: false) == [.enable])
    }
}
