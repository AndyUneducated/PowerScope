import AppKit
import Foundation
import Observation

/// The app side of fan control: talks to the root helper, keeps the countdown, sends the
/// heartbeat, and installs or removes the helper. One instance for the whole app (Cooling
/// page, Settings and the menu bar). The helper owns safety; this class only asks, and
/// follows what the helper reports.
///
/// Every helper request goes through one serial queue, so a status poll can never overtake
/// the request before it.
@Observable
final class FanController {
    enum Mode: Equatable {
        case automatic
        case manual(percent: Double)
        case boost
    }

    enum Availability: Equatable {
        case notInstalled, needsUpdate, installed, unsupported, noFans
    }

    /// A mode never runs longer than this from its start (the helper clamps to the same).
    static let maxDuration: TimeInterval = 3600
    static let manualDuration: TimeInterval = 3600
    static let heartbeatInterval: Duration = .seconds(2)
    static let unsupportedKey = "fans.unsupported"
    static let unsupportedMessage = "Fan control is not supported on this Mac"
    static let unsupportedRemoveMessage = "Fan control is not supported on this Mac. Remove the helper to clean up."
    static let interruptedMessage = "The fan check was interrupted. Try again."

    private(set) var mode: Mode = .automatic
    private(set) var endsAt: Date?
    private(set) var lastRevertReason: RevertReason?
    /// Something to tell the user: a refusal from the helper, or why installing failed.
    private(set) var message: String?
    /// Installing, checking the fans or removing the helper.
    private(set) var isBusy = false
    private(set) var isHeartbeating = false
    /// When PowerScope last changed the fans. The fan readings lag by up to a second.
    private(set) var lastChange: Date?
    private var state: Availability = .notInstalled

    var availability: Availability { hasFans() ? state : .noFans }

    @ObservationIgnored private let client: FanHelperClient
    @ObservationIgnored private let runner: PrivilegedRunner
    @ObservationIgnored private let isInstalled: () -> Bool
    @ObservationIgnored private let hasFans: () -> Bool
    @ObservationIgnored private let executablePath: String
    @ObservationIgnored private let embeddedHelperPath: String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let sleep: (Duration) async -> Void
    @ObservationIgnored private let autoHeartbeat: Bool
    @ObservationIgnored private let selfCDHash: () -> String?
    @ObservationIgnored private let fileCDHash: (String) -> String?
    @ObservationIgnored private let activity: FanActivity
    @ObservationIgnored private var modeStart: Date?
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var heartbeatTask: Task<Void, Never>?
    /// Bumped by every user choice of mode; a late failure of an older request is ignored.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var selfTestRunning = false
    @ObservationIgnored private var sleptDuringSelfTest = false

    init(client: FanHelperClient, runner: PrivilegedRunner, isInstalled: @escaping () -> Bool,
         hasFans: @escaping () -> Bool, executablePath: String, embeddedHelperPath: String,
         defaults: UserDefaults = .standard, now: @escaping () -> Date = { Date() },
         sleep: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         autoHeartbeat: Bool = true,
         selfCDHash: @escaping () -> String? = { HelperInstaller.selfCDHash() },
         fileCDHash: @escaping (String) -> String? = { HelperInstaller.cdhash(ofFileAt: $0) },
         activity: FanActivity = ProcessFanActivity()) {
        self.client = client
        self.runner = runner
        self.isInstalled = isInstalled
        self.hasFans = hasFans
        self.executablePath = executablePath
        self.embeddedHelperPath = embeddedHelperPath
        self.defaults = defaults
        self.now = now
        self.sleep = sleep
        self.autoHeartbeat = autoHeartbeat
        self.selfCDHash = selfCDHash
        self.fileCDHash = fileCDHash
        self.activity = activity
        client.onDisconnect = { [weak self] in self?.connectionLost() }
    }

    /// The app's instance: real XPC, `osascript` for the password prompt.
    static func live(monitor: BatteryMonitor) -> FanController {
        let bundle = Bundle.main
        let executable = bundle.executableURL?.resolvingSymlinksInPath().path ?? ""
        let helper = bundle.bundleURL.appending(path: FanHelperProtocol.embeddedHelperSubpath).resolvingSymlinksInPath().path
        var client: FanHelperClient = XPCFanHelperClient()
        var isInstalled: () -> Bool = {
            FileManager.default.fileExists(atPath: FanHelperProtocol.launchDaemonPath)
                || FileManager.default.fileExists(atPath: FanHelperProtocol.helperPath)
        }
        #if DEBUG
        // `-fanPreview YES`: an in-memory helper that touches nothing, to look at the controls.
        if UserDefaults.standard.bool(forKey: "fanPreview") {
            client = PreviewFanHelper()
            isInstalled = { true }
        }
        #endif
        let controller = FanController(
            client: client, runner: OsascriptRunner(),
            isInstalled: isInstalled,
            hasFans: { [weak monitor] in !(monitor?.thermal.fans.isEmpty ?? true) },
            executablePath: executable, embeddedHelperPath: helper)
        // Live (1 Hz) chip and fan readings while a mode runs.
        monitor.fanModeActive = { [weak controller] in controller.map { $0.mode != .automatic } ?? false }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak controller] _ in
            MainActor.assumeIsolated { controller?.systemWillSleep() }
        }
        Task {
            await controller.start()
            #if DEBUG
            switch UserDefaults.standard.string(forKey: "fanPreviewMode") {
            case "boost": controller.boost(minutes: 10)
            case "manual": controller.setManual(percent: 40)
            default: break
            }
            #endif
        }
        return controller
    }

    // MARK: Queue

    private func enqueue(_ op: @escaping @MainActor () async -> Void) {
        let previous = queue
        queue = Task { await previous?.value; await op() }
    }

    /// Waits until every request sent so far has been answered.
    func settle() async {
        while let q = queue {
            await q.value
            if queue == q { break }
        }
    }

    // MARK: Start

    /// Finds out whether the helper is installed and current. A relaunched app always starts in
    /// Automatic: a request a previous run left behind is cancelled. If the helper took the fans
    /// back while PowerScope was not running (it was killed mid-mode), its reason is shown.
    func start() async {
        enqueue { [self] in await connect() }
        await settle()
    }

    private func connect() async {
        guard isInstalled() else {
            state = defaults.bool(forKey: Self.unsupportedKey) ? .unsupported : .notInstalled
            return
        }
        do {
            let s = try await client.status()
            state = s.needsUpdate || s.writeMethod == nil ? .needsUpdate : .installed
            if s.mode != "automatic" {
                _ = try? await client.setAutomatic()
            } else if mode == .automatic {
                lastRevertReason = s.lastRevert.flatMap(RevertReason.init(rawValue:))
            }
        } catch {
            // Installed but not answering (an older helper, or the app moved): reinstall.
            state = .needsUpdate
        }
    }

    // MARK: Modes

    private var canControl: Bool { state == .installed && !isBusy }

    /// Full speed for `minutes` (at most 60).
    func boost(minutes: Int) {
        guard canControl else { return }
        let t = now()
        begin(.boost, at: t, until: t.addingTimeInterval(min(Double(minutes) * 60, Self.maxDuration)))
        sendManual(percent: 100)
    }

    /// Adds time, up to 60 minutes from the start of the current mode.
    func extend(minutes: Int = 10) {
        guard canControl, let start = modeStart, let end = endsAt else { return }
        let percent: Double
        switch mode {
        case .automatic: return
        case .boost: percent = 100
        case let .manual(p): percent = p
        }
        endsAt = min(end.addingTimeInterval(Double(minutes) * 60), start.addingTimeInterval(Self.maxDuration))
        sendManual(percent: percent)
    }

    /// `percent` of each fan's own range (0 % is each fan's minimum speed, not off), for 60
    /// minutes. Changing the speed while in Manual keeps the end time.
    func setManual(percent: Double) {
        guard canControl else { return }
        let p = percent.isNaN ? 0 : min(max(percent, 0), 100)
        let t = now()
        if case .manual = mode, let end = endsAt, end > t {
            mode = .manual(percent: p)
            lastChange = t
        } else {
            begin(.manual(percent: p), at: t, until: t.addingTimeInterval(Self.manualDuration))
        }
        sendManual(percent: p)
    }

    func setAutomatic() {
        let wasActive = mode != .automatic
        enterAutomatic()
        generation += 1
        lastRevertReason = nil
        message = nil
        lastChange = now()
        // Never during the self-test: the helper would take it as a cancel.
        guard !selfTestRunning, wasActive || state == .installed else { return }
        enqueue { [self] in _ = try? await client.setAutomatic() }
    }

    /// "+10 min" would add time (the mode is below its 60-minute cap).
    var canExtend: Bool {
        guard mode != .automatic, let start = modeStart, let endsAt else { return false }
        return endsAt < start.addingTimeInterval(Self.maxDuration)
    }

    /// Fans in manual that PowerScope did not put there. The readings lag a change by up to a
    /// second, so a change of PowerScope's own is given a few seconds to show. The helper's
    /// self-test (which holds fan 0 in manual) is PowerScope's own too.
    func anotherAppIsControlling(_ fans: [FanReading], now: Date) -> Bool {
        guard mode == .automatic, !selfTestRunning, fans.contains(where: \.isManual) else { return false }
        return lastChange.map { now.timeIntervalSince($0) > 3 } ?? true
    }

    /// The helper's files are on disk, so "Remove fan control…" makes sense.
    var canRemove: Bool { isInstalled() }

    /// Why this copy of the app may not install the helper, or nil.
    var installBlocker: String? { HelperInstaller.locationProblem(executablePath: executablePath) }

    /// Time left in the current mode; nil in Automatic.
    func remaining(now: Date) -> TimeInterval? {
        guard mode != .automatic, let endsAt else { return nil }
        return max(0, endsAt.timeIntervalSince(now))
    }

    private func begin(_ newMode: Mode, at t: Date, until end: Date) {
        mode = newMode
        modeStart = t
        endsAt = end
        lastRevertReason = nil
        message = nil
        lastChange = t
        generation += 1
        updateHeartbeat()
    }

    private func enterAutomatic() {
        mode = .automatic
        endsAt = nil
        modeStart = nil
        updateHeartbeat()
    }

    private func sendManual(percent: Double) {
        guard let end = endsAt else { return }
        let gen = generation
        enqueue { [self] in
            let reply: String?
            do {
                reply = try await client.setManual(percent: percent, seconds: max(1, end.timeIntervalSince(now())))
            } catch {
                // One fresh connection, then give up; the helper reverts by itself without heartbeats.
                client.reset()
                do {
                    reply = try await client.setManual(percent: percent, seconds: max(1, end.timeIntervalSince(now())))
                } catch {
                    guard gen == generation else { return }
                    enterAutomatic()
                    lastChange = now()
                    message = "The fan helper is not answering, so macOS keeps control of the fans."
                    return
                }
            }
            if let reply, gen == generation {
                // The helper refused without changing anything, so it may still run an earlier
                // Manual or Boost: hand it back to macOS too, so the UI is not lying.
                enterAutomatic()
                message = reply
                lastChange = now()
                _ = try? await client.setAutomatic()
            }
        }
    }

    // MARK: Heartbeat and status

    /// Starts or stops the heartbeat as a mode starts or ends. While it runs, an activity keeps
    /// App Nap from stretching the 2 s timer past the helper's 10 s heartbeat timeout (this is a
    /// menu bar app, often with no window open).
    private func updateHeartbeat() {
        let active = mode != .automatic
        guard active != isHeartbeating else { return }
        isHeartbeating = active
        heartbeatTask?.cancel()
        heartbeatTask = nil
        if active { activity.begin() } else { activity.end() }
        guard active, autoHeartbeat else { return }
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.heartbeatInterval)
                guard !Task.isCancelled, let self else { return }
                await self.pulse()
            }
        }
    }

    /// One heartbeat, then a status check, so a revert by the helper (time up, overheat, sleep)
    /// shows up within a couple of seconds. Does nothing in Automatic.
    func pulse() async {
        guard mode != .automatic else { return }
        client.heartbeat()
        let gen = generation
        enqueue { [self] in
            guard gen == generation, mode != .automatic else { return }
            do {
                reconcile(try await client.status())
            } catch {
                await reconnect()
            }
        }
        await settle()
    }

    /// Follows the helper: if it has gone back to automatic, so does the app, with its reason.
    private func reconcile(_ s: FanHelperStatus) {
        if s.needsUpdate { state = .needsUpdate }
        guard mode != .automatic, s.mode == "automatic" || s.needsUpdate else { return }
        let expired = endsAt.map { now() >= $0 } ?? false
        let reason = s.lastRevert.flatMap(RevertReason.init(rawValue:)) ?? (expired ? .expired : nil)
        enterAutomatic()
        lastRevertReason = reason
        lastChange = now()
    }

    /// The XPC connection dropped. While a mode is active: reconnect once and follow the
    /// helper's status; if it cannot be reached, show Automatic (the helper, if alive, reverts
    /// within 10 s without heartbeats; a restarted one reverts at startup).
    private func connectionLost() {
        guard mode != .automatic else { return }
        enqueue { [self] in await reconnect() }
    }

    private func reconnect() async {
        guard mode != .automatic else { return }
        client.reset()
        do {
            reconcile(try await client.status())
        } catch {
            enterAutomatic()
            lastChange = now()
            message = "Lost contact with the fan helper. macOS controls the fans again."
        }
    }

    /// The Mac is going to sleep. The helper reverts by itself; this only marks a running
    /// self-test as interrupted, since the helper cancels it.
    func systemWillSleep() {
        if selfTestRunning { sleptDuringSelfTest = true }
    }

    // MARK: Quit

    /// Before the app quits: if a mode runs, hand the fans back to macOS now rather than leaving
    /// it to the helper's heartbeat timeout. Waits for the helper at most `timeout`.
    func prepareToQuit(timeout: Duration = .seconds(1)) async {
        guard mode != .automatic else { return }
        enterAutomatic()
        generation += 1
        lastChange = now()
        enqueue { [self] in _ = try? await client.setAutomatic() }
        let sent = queue
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let once = ResumeFlag()
            Task { await sent?.value; if once.claim() { done.resume() } }
            Task { try? await Task.sleep(for: timeout); if once.claim() { done.resume() } }
        }
    }

    // MARK: Install

    /// Asks for the admin password, installs (or updates) the helper, then runs its self-test.
    /// A Mac where no write method works ends up `.unsupported` with the helper removed again.
    func install() async throws {
        if let problem = HelperInstaller.locationProblem(executablePath: executablePath) {
            message = problem
            throw FanControlError.failed(problem)
        }
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        message = nil
        if mode != .automatic { setAutomatic() }
        await settle()

        guard let appHash = selfCDHash() else {
            throw fail("PowerScope's code signature could not be read, so fan control cannot be set up.")
        }
        guard let helperHash = fileCDHash(embeddedHelperPath) else {
            throw fail("The fan helper inside PowerScope.app is missing or not signed.")
        }
        guard let script = HelperInstaller.installScript(helperSource: embeddedHelperPath, helperCDHash: helperHash,
                                                         client: FanClientRecord(path: executablePath, cdhash: appHash))
        else { throw fail("PowerScope's code signature could not be read, so fan control cannot be set up.") }
        do {
            try await runner.run(shellScript: script)
        } catch FanControlError.cancelled {
            throw FanControlError.cancelled
        } catch FanControlError.helperChanged {
            throw fail(FanControlError.helperChanged.errorDescription ?? "")
        } catch {
            message = "Fan control could not be installed. \(error.localizedDescription)"
            throw error
        }
        client.reset()
        defaults.removeObject(forKey: Self.unsupportedKey)
        // The helper is on disk but not verified. While it is checked the UI keeps saying what it
        // said before (with the "setting up" line); "needs update" is only for a check that fails.
        if state == .unsupported { state = .notInstalled }
        var outcome = Availability.needsUpdate
        defer { state = outcome }

        var first: FanHelperStatus?
        for _ in 0..<10 {
            if let s = try? await client.status() { first = s; break }
            await sleep(.milliseconds(500))
        }
        guard let before = first else { throw fail("The fan helper did not start.") }
        guard !before.needsUpdate else { throw fail("The installed fan helper does not match this version of PowerScope.") }

        selfTestRunning = true
        sleptDuringSelfTest = false
        // The fan readings lag the end of the test by a moment, like any change of our own.
        defer { selfTestRunning = false; lastChange = now() }
        let method: String?
        do {
            method = try await client.selfTest()
        } catch {
            throw fail(Self.interruptedMessage)
        }
        if method != nil {
            outcome = .installed
            return
        }
        // Nil also means "cancelled" (sleep, wake or SIGTERM during the run). Only call it
        // unsupported when no method is stored and nothing reverted or slept meanwhile.
        let after = try? await client.status()
        if let after, after.writeMethod != nil {
            outcome = .installed
            return
        }
        guard let after, !after.needsUpdate, !sleptDuringSelfTest, after.lastRevert == before.lastRevert else {
            throw fail(Self.interruptedMessage)
        }
        defaults.set(true, forKey: Self.unsupportedKey)
        outcome = .unsupported
        state = .unsupported
        do {
            try await runner.run(shellScript: HelperInstaller.uninstallScript())
            client.reset()
            message = Self.unsupportedMessage
        } catch {
            // Cancelled or failed: the daemon is still loaded. `canRemove` keeps Remove on offer.
            message = Self.unsupportedRemoveMessage
        }
    }

    private func fail(_ text: String) -> FanControlError {
        message = text
        return .failed(text)
    }

    /// Returns the fans to automatic, then asks for the admin password and removes the helper.
    func uninstall() async throws {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        enterAutomatic()
        generation += 1
        await settle()
        _ = try? await client.setAutomatic()
        do {
            try await runner.run(shellScript: HelperInstaller.uninstallScript())
        } catch FanControlError.cancelled {
            throw FanControlError.cancelled
        } catch {
            message = "Fan control could not be removed. \(error.localizedDescription)"
            throw error
        }
        client.reset()
        if state == .unsupported {
            message = Self.unsupportedMessage
        } else {
            state = .notInstalled
            message = nil
        }
        lastRevertReason = nil
    }

    // MARK: Copy

    /// Completes "Returned to Automatic: …".
    static func revertText(_ reason: RevertReason, unit: TemperatureUnit = .current) -> String {
        switch reason {
        case .expired: "time is up"
        case .noHeartbeat: "PowerScope stopped responding"
        case .sleep: "the Mac went to sleep"
        case .overheat: "chip reached \(Format.temperature(FanSafety.overheatCelsius, digits: 0, unit: unit))"
        case .terminated, .startup: "the helper restarted"
        }
    }

    /// "52:10": minutes and seconds left, rounded up.
    static func countdown(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds).rounded(.up))
        return "\(s / 60):" + (s % 60 < 10 ? "0" : "") + "\(s % 60)"
    }
}

/// Holds off App Nap while a fan mode runs; a seam so tests can count begin/end.
protocol FanActivity: AnyObject {
    func begin()
    func end()
}

final class ProcessFanActivity: FanActivity {
    private var token: NSObjectProtocol?

    func begin() {
        guard token == nil else { return }
        token = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                      reason: "Fan control heartbeat")
    }

    func end() {
        guard let token else { return }
        ProcessInfo.processInfo.endActivity(token)
        self.token = nil
    }
}

/// True for the first `claim` only.
private final class ResumeFlag {
    private var claimed = false
    func claim() -> Bool {
        defer { claimed = true }
        return !claimed
    }
}

/// Which fan controls the Cooling page, the menu bar panel and Settings show; kept apart from
/// the views so it can be tested.
enum FanUI {
    /// The fan controls stay up whenever a mode runs, so Back to Automatic is always one click
    /// away, even if the fan readings drop out.
    static func showsControls(mode: FanController.Mode, availability: FanController.Availability,
                              hasFanReadings: Bool) -> Bool {
        mode != .automatic || (availability != .noFans && hasFanReadings)
    }

    enum PanelControls: Equatable {
        /// "Max fans 10 min", "30 min", "Set speed…"
        case quickBoost
        /// One line: fan control is not supported on this Mac.
        case unsupported
        /// The running mode's banner with Back to Auto.
        case running
    }

    static func panelControls(mode: FanController.Mode, availability: FanController.Availability) -> PanelControls {
        if mode != .automatic { return .running }
        return availability == .unsupported ? .unsupported : .quickBoost
    }

    enum SettingsButton: Equatable {
        case enable, update, remove
    }

    /// Remove is offered whenever the helper's files are on disk, whatever the fans read.
    static func settingsButtons(_ availability: FanController.Availability, canRemove: Bool) -> [SettingsButton] {
        switch availability {
        case .unsupported: canRemove ? [.remove] : [.enable]
        case .notInstalled: [.enable]
        case .needsUpdate: [.update, .remove]
        case .installed: [.remove]
        case .noFans: canRemove ? [.remove] : []
        }
    }
}

#if DEBUG
/// Stands in for the helper in Debug builds (`-fanPreview YES`): answers like an installed,
/// verified helper and writes nothing anywhere.
final class PreviewFanHelper: FanHelperClient {
    var onDisconnect: (() -> Void)?
    private var current = FanHelperStatus(version: FanHelperProtocol.version, mode: "automatic", percent: nil,
                                          until: nil, lastRevert: nil, writeMethod: "plain")

    func setAutomatic() async throws -> String? { current.mode = "automatic"; return nil }
    func setManual(percent: Double, seconds: Double) async throws -> String? {
        current.mode = "manual"
        current.percent = percent
        current.until = Date().addingTimeInterval(seconds)
        return nil
    }
    func status() async throws -> FanHelperStatus {
        if current.mode == "manual", let until = current.until, until <= Date() {
            current.mode = "automatic"
            current.lastRevert = RevertReason.expired.rawValue
        }
        return current
    }
    func heartbeat() {}
    func selfTest() async throws -> String? { "plain" }
    func reset() {}
}
#endif
