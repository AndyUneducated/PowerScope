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

    func setAutomatic() async throws -> String? {
        calls.append(.setAutomatic)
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
    init(installed: Bool) { self.installed = installed }

    func run(shellScript: String) async throws {
        scripts.append(shellScript)
        installed = shellScript.contains("bootstrap")
    }
}

@MainActor
struct FanControllerTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private final class Clock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    private func make(_ helper: FakeHelper, installed: Bool = true, clock: Clock? = nil,
                      executable: String = "/Applications/PowerScope.app/Contents/MacOS/PowerScope",
                      runner: FakeRunner? = nil, hasFans: Bool = true) async -> (FanController, FakeRunner) {
        let clock = clock ?? Clock(t0)
        let runner = runner ?? FakeRunner(installed: installed)
        let defaults = UserDefaults(suiteName: "FanControllerTests-\(UUID().uuidString)")!
        let c = FanController(client: helper, runner: runner,
                              isInstalled: { runner.installed }, hasFans: { hasFans },
                              executablePath: executable,
                              embeddedHelperPath: "/Applications/PowerScope.app/Contents/Library/LaunchServices/local.powerscope.fanhelper",
                              defaults: defaults, now: { clock.now }, sleep: { _ in }, autoHeartbeat: false)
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
}

struct HelperInstallerTests {
    private let exe = "/Applications/Power Scope's \"Beta\" $HOME `x` \\.app/Contents/MacOS/PowerScope"

    @Test func locationMustBeApplications() {
        let msg = "Move PowerScope to the Applications folder to enable fan control."
        #expect(HelperInstaller.locationProblem(executablePath: "/Applications/PowerScope.app/Contents/MacOS/PowerScope") == nil)
        #expect(HelperInstaller.locationProblem(executablePath: "/Users/me/Applications/PowerScope.app/Contents/MacOS/PowerScope") == msg)
        #expect(HelperInstaller.locationProblem(executablePath: "/Applications/../tmp/PowerScope.app/Contents/MacOS/PowerScope") == msg)
        #expect(HelperInstaller.locationProblem(executablePath: "/private/var/folders/x/AppTranslocation/y/d/PowerScope.app/Contents/MacOS/PowerScope") == msg)
        #expect(HelperInstaller.locationProblem(executablePath: "/Applications/Power\nScope.app/Contents/MacOS/PowerScope") == msg)
        #expect(HelperInstaller.locationProblem(executablePath: "/Applications/PowerScope") == msg)
    }

    @Test func installScriptInstallsEveryFileAsRoot() {
        let script = HelperInstaller.installScript(
            helperSource: "/Applications/PowerScope.app/Contents/Library/LaunchServices/local.powerscope.fanhelper",
            executablePath: "/Applications/PowerScope.app/Contents/MacOS/PowerScope")
        #expect(script.hasPrefix("set -e\n"))
        #expect(script.contains("/usr/bin/install -o root -g wheel -m 0755 '/Applications/PowerScope.app/Contents/Library/LaunchServices/local.powerscope.fanhelper' '/Library/PrivilegedHelperTools/local.powerscope.fanhelper'"))
        #expect(script.contains("/usr/bin/printf '%s\\n' '/Applications/PowerScope.app/Contents/MacOS/PowerScope' > '/Library/PrivilegedHelperTools/local.powerscope.fanhelper.client'"))
        #expect(script.contains("/usr/sbin/chown root:wheel '/Library/PrivilegedHelperTools/local.powerscope.fanhelper.client'"))
        #expect(script.contains("/bin/chmod 0644 '/Library/PrivilegedHelperTools/local.powerscope.fanhelper.client'"))
        #expect(script.contains("> '/Library/LaunchDaemons/local.powerscope.fanhelper.plist'"))
        #expect(script.contains("/usr/sbin/chown root:wheel '/Library/LaunchDaemons/local.powerscope.fanhelper.plist'"))
        #expect(script.contains("/bin/chmod 0644 '/Library/LaunchDaemons/local.powerscope.fanhelper.plist'"))
        #expect(script.hasSuffix("/bin/launchctl bootstrap system '/Library/LaunchDaemons/local.powerscope.fanhelper.plist'\n"))
        // An older helper is stopped first, and the old self-test result is dropped.
        let bootout = script.range(of: "bootout system/local.powerscope.fanhelper")
        let copy = script.range(of: "/usr/bin/install")
        #expect(bootout != nil && copy != nil && bootout!.lowerBound < copy!.lowerBound)
        #expect(script.contains("/bin/rm -f '/Library/PrivilegedHelperTools/local.powerscope.fanhelper.method'"))
    }

    @Test func uninstallScriptRemovesEverything() {
        let script = HelperInstaller.uninstallScript()
        #expect(script.contains("/bin/launchctl bootout system/local.powerscope.fanhelper"))
        for path in [FanHelperProtocol.helperPath, FanHelperProtocol.launchDaemonPath,
                     FanHelperProtocol.clientPathFile, FanHelperProtocol.methodFile] {
            #expect(script.contains("'\(path)'"))
        }
    }

    @Test func plistMatchesTheHelpersPlist() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let file = try Data(contentsOf: repo.appending(path: "PowerScopeFanHelper/local.powerscope.fanhelper.plist"))
        let expected = try PropertyListSerialization.propertyList(from: file, format: nil) as? NSDictionary
        let generated = try PropertyListSerialization.propertyList(from: Data(HelperInstaller.launchDaemonPlist.utf8), format: nil) as? NSDictionary
        #expect(expected != nil)
        #expect(generated == expected)
        #expect(!HelperInstaller.launchDaemonPlist.contains("'"))
    }

    /// The shell quoting survives a real `/bin/sh` (nothing privileged runs).
    @Test func shellQuotingRoundTrips() throws {
        let out = try run("/bin/sh", ["-c", "/usr/bin/printf '%s' " + HelperInstaller.shellQuote(exe)])
        #expect(out == exe)
    }

    /// The AppleScript string literal survives a real `osascript` (a plain `return`, no privileges).
    @Test func appleScriptQuotingRoundTrips() throws {
        let text = exe + "\nline two\ttab"
        let out = try run("/usr/bin/osascript", ["-e", "return " + HelperInstaller.appleScriptString(text)])
        #expect(out == text + "\n")
    }

    @Test func appleScriptWrapsTheWholeScriptOnce() {
        let shell = HelperInstaller.installScript(helperSource: "/Applications/A.app/h", executablePath: exe)
        let apple = HelperInstaller.appleScript(shell)
        #expect(apple == "do shell script " + HelperInstaller.appleScriptString(shell) + " with administrator privileges")
        #expect(shell.contains(HelperInstaller.shellQuote(exe)))
    }

    private func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
