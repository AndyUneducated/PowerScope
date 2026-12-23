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
        /// Before the helper has answered for the first time in this run.
        case checking
        case notInstalled, needsUpdate, installed, unsupported, noFans
    }

    /// What `install()` or `uninstall()` is doing right now, so the UI can say it.
    enum Busy: Equatable {
        /// The password prompt and the install script.
        case installing
        /// The helper's self-test (about half a minute).
        case checking
        /// The user asked to remove the helper.
        case removing
        /// The self-test found no way to drive the fans; the helper is removed again, which
        /// asks for the password a second time.
        case cleaningUp
    }

    /// A mode never runs longer than this from its start (the helper clamps to the same).
    static let maxDuration: TimeInterval = 3600
    static let manualDuration: TimeInterval = 3600
    static let heartbeatInterval: Duration = .seconds(2)
    static let unsupportedKey = "fans.unsupported"
    static let unsupportedMessage = "Fan control is not supported on this Mac"
    static let unsupportedRemoveMessage = "Fan control is not supported on this Mac. Remove the helper to clean up."
    static let interruptedMessage = "The fan check was interrupted. Try again."
    static let notAnsweringMessage = "The fan helper is not answering, so macOS keeps control of the fans."
    static let revertUnconfirmedMessage = "The fan helper did not answer. If it is still running, it returns the fans to macOS by itself within 10 seconds."
    /// After a status check at launch that got no answer (a helper that launchd is still
    /// starting, a busy disk), the check is repeated after these waits.
    static let launchRetryDelays: [Duration] = [.seconds(2), .seconds(5), .seconds(10)]

    private(set) var mode: Mode = .automatic
    private(set) var endsAt: Date?
    private(set) var lastRevertReason: RevertReason?
    /// Something to tell the user: a refusal from the helper, or why installing failed.
    private(set) var message: String?
    /// Installing, checking the fans or removing the helper; nil when idle.
    private(set) var busy: Busy?
    var isBusy: Bool { busy != nil }
    private(set) var isHeartbeating = false
    /// When PowerScope last changed the fans. The fan readings lag by up to a second.
    private(set) var lastChange: Date?
    private var state: Availability = .checking
    /// The helper did not confirm PowerScope's own return to Automatic (it refused, or did not
    /// answer). Until the next choice of mode, fans that still read manual are not blamed on
    /// another app: `message` says what happened.
    private var revertUnconfirmed = false

    var availability: Availability { availability(hasFans: hasFans()) }

    /// For a view that already has the fan readings (the menu bar panel shows a frozen copy
    /// while it is closed): unlike `availability` this reads nothing from the monitor, so the
    /// view is not redrawn with every thermal reading.
    func availability(hasFans: Bool) -> Availability { hasFans ? state : .noFans }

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
    @ObservationIgnored private var refreshQueued = false
    /// The last status check got no answer from an installed helper.
    @ObservationIgnored private var unanswered = false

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
            // Sticky: one failed fan read must not flip the page to "no fans".
            hasFans: { [weak monitor] in monitor?.hasFans ?? false },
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
    ///
    /// A check that gets no answer shows "needs update" at once (the usual cause is an updated
    /// app the helper no longer accepts) and is repeated a few times, so a helper that was only
    /// slow to start is found without the user doing anything.
    func start() async {
        enqueue { [self] in await connect(initial: true) }
        await settle()
        for delay in Self.launchRetryDelays {
            guard unanswered, !isBusy, mode == .automatic else { return }
            await sleep(delay)
            guard unanswered, !isBusy, mode == .automatic else { return }
            enqueue { [self] in
                guard unanswered, !isBusy, mode == .automatic else { return }
                client.reset()
                await connect(initial: true)
            }
            await settle()
        }
    }

    /// Looks at the helper again: it may have been removed, replaced or restarted since the
    /// last check, or the last check may have failed for a passing reason. Called when the
    /// Cooling page, Settings or the menu bar panel appears. Does nothing while a mode runs
    /// (the heartbeat's status checks cover that) or during install and removal.
    func refresh() {
        guard mode == .automatic, !isBusy, !refreshQueued else { return }
        refreshQueued = true
        enqueue { [self] in
            refreshQueued = false
            guard mode == .automatic, !isBusy else { return }
            await connect(initial: false)
        }
    }

    /// Sets `state` from the files on disk and the helper's status. `initial` is the check at
    /// launch, the only one that takes over the helper's last revert reason; a later check
    /// tries a fresh connection once before it gives up.
    private func connect(initial: Bool) async {
        guard isInstalled() else {
            unanswered = false
            state = stateWithoutHelper
            return
        }
        var answer = try? await client.status()
        if answer == nil, !initial {
            client.reset()
            answer = try? await client.status()
        }
        guard let s = answer else {
            // Installed but not answering: the app was updated, rebuilt or moved (the helper
            // only accepts the build it was installed from), the helper is older, or it has
            // not started yet. Setting it up again fixes all but the last, which the next
            // check finds.
            unanswered = true
            state = .needsUpdate
            return
        }
        unanswered = false
        if s.needsUpdate {
            state = .needsUpdate
        } else if s.writeMethod == nil {
            // No self-test has passed. If an earlier one found that nothing works here and
            // the clean-up was cancelled, say that again instead of offering an update that
            // ends the same way.
            state = defaults.bool(forKey: Self.unsupportedKey) ? .unsupported : .needsUpdate
        } else {
            state = .installed
        }
        // The user may have chosen a mode while the helper was answering.
        guard mode == .automatic else { return }
        if s.mode != "automatic" {
            _ = try? await client.setAutomatic()
        } else if initial {
            lastRevertReason = s.lastRevert.flatMap(RevertReason.init(rawValue:))
        }
    }

    private var stateWithoutHelper: Availability {
        defaults.bool(forKey: Self.unsupportedKey) ? .unsupported : .notInstalled
    }

    /// A request got no answer, also not on a fresh connection: stop offering controls that
    /// would fail the same way. The next `refresh()` (or the first step of `install()`) finds
    /// a helper that has come back.
    private func helperDidNotAnswer() {
        guard isInstalled() else {
            state = stateWithoutHelper
            return
        }
        unanswered = true
        state = .needsUpdate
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
        lastRevertReason = nil
        message = nil
        revertUnconfirmed = false
        lastChange = now()
        // Never during the self-test: the helper would take it as a cancel.
        guard !selfTestRunning, wasActive || state == .installed else { return }
        let gen = generation
        enqueue { [self] in
            let problem: String?
            do {
                problem = try await client.setAutomatic()
            } catch {
                client.reset()
                do {
                    problem = try await client.setAutomatic()
                } catch {
                    guard gen == generation else { return }
                    revertUnconfirmed = true
                    message = Self.revertUnconfirmedMessage
                    helperDidNotAnswer()
                    return
                }
            }
            // The helper could not hand the fans back (it keeps trying): the UI's Automatic
            // is not true yet, so say why instead of blaming another app.
            if let problem, gen == generation {
                revertUnconfirmed = true
                message = problem
            }
        }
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
        guard mode == .automatic, !selfTestRunning, !revertUnconfirmed,
              fans.contains(where: \.isManual) else { return false }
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
        revertUnconfirmed = false
        lastChange = t
        generation += 1
        updateHeartbeat()
    }

    /// Every way back to Automatic starts a new generation, so a request that is still in the
    /// queue for the mode that just ended is dropped instead of sent.
    private func enterAutomatic() {
        mode = .automatic
        endsAt = nil
        modeStart = nil
        generation += 1
        updateHeartbeat()
    }

    private func sendManual(percent: Double) {
        guard let end = endsAt else { return }
        let gen = generation
        enqueue { [self] in
            // The app went back to Automatic (the helper reverted, the connection was lost) or
            // the user chose again while this waited: sending it now would run the fans
            // behind a UI that says Automatic.
            guard gen == generation, mode != .automatic else { return }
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
                    message = Self.notAnsweringMessage
                    helperDidNotAnswer()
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
                let s = try await client.status()
                // Not if the user chose again while the helper was answering.
                guard gen == generation else { return }
                reconcile(s)
            } catch {
                guard gen == generation else { return }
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
            helperDidNotAnswer()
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
    /// A "Back to Automatic" clicked a moment earlier may still be in the queue; that is waited
    /// for too.
    func prepareToQuit(timeout: Duration = .seconds(1)) async {
        if mode != .automatic {
            enterAutomatic()
            lastChange = now()
            enqueue { [self] in _ = try? await client.setAutomatic() }
        }
        guard let sent = queue else { return }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let once = ResumeFlag()
            Task { await sent.value; if once.claim() { done.resume() } }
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
        busy = .installing
        defer { busy = nil }
        message = nil
        if mode != .automatic { setAutomatic() }
        await settle()

        // "Needs update" may come from a check that failed for a passing reason. A helper that
        // answers, is current and has passed its self-test needs no password and no new test.
        if isInstalled(), let s = try? await client.status(), !s.needsUpdate, s.writeMethod != nil {
            unanswered = false
            state = .installed
            return
        }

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
            await recheckAfterFailedScript()
            throw fail(FanControlError.helperChanged.errorDescription ?? "")
        } catch {
            // The script may have stopped half-way, with the old helper already unloaded.
            await recheckAfterFailedScript()
            message = "Fan control could not be installed. \(error.localizedDescription)"
            throw error
        }
        client.reset()
        unanswered = false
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

        busy = .checking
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
        // Removing the helper again asks for the password a second time; the UI says why
        // before the prompt appears.
        busy = .cleaningUp
        do {
            try await runner.run(shellScript: HelperInstaller.uninstallScript())
            client.reset()
            message = Self.unsupportedMessage
        } catch {
            // Cancelled or failed: the daemon is still loaded. `canRemove` keeps Remove on offer.
            message = Self.unsupportedRemoveMessage
        }
    }

    /// The install or uninstall script failed after the password was given: look at what is
    /// there now instead of keeping what the UI said before.
    private func recheckAfterFailedScript() async {
        client.reset()
        enqueue { [self] in await connect(initial: false) }
        await settle()
    }

    private func fail(_ text: String) -> FanControlError {
        message = text
        return .failed(text)
    }

    /// Returns the fans to automatic, then asks for the admin password and removes the helper.
    func uninstall() async throws {
        guard !isBusy else { return }
        busy = .removing
        defer { busy = nil }
        enterAutomatic()
        await settle()
        _ = try? await client.setAutomatic()
        do {
            try await runner.run(shellScript: HelperInstaller.uninstallScript())
        } catch FanControlError.cancelled {
            throw FanControlError.cancelled
        } catch {
            await recheckAfterFailedScript()
            message = "Fan control could not be removed. \(error.localizedDescription)"
            throw error
        }
        client.reset()
        unanswered = false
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

    /// "+10 min" is offered in Boost only: Manual always starts at the 60-minute cap, so there
    /// it could never add time.
    static func showsExtend(mode: FanController.Mode) -> Bool {
        mode == .boost
    }

    /// The line next to the spinner while the helper is installed, checked or removed.
    static func busyText(_ busy: FanController.Busy) -> String {
        switch busy {
        case .installing: "Setting up fan control. Checking the fans takes about half a minute."
        case .checking: "Checking the fans. This takes about half a minute."
        case .removing: "Removing fan control."
        case .cleaningUp: "Fan control is not supported on this Mac. macOS asks for the password once more, to remove the helper again."
        }
    }

    /// The controller's message as an extra (red) line, or nil when the view's own
    /// "not supported" line already says it.
    static func extraMessage(_ message: String?) -> String? {
        guard let message, message != FanController.unsupportedMessage,
              message != FanController.unsupportedRemoveMessage else { return nil }
        return message
    }

    /// This Mac model has a sensor table, so there is a chip (CPU/GPU average) temperature.
    /// Without one only the hottest die sensor is known: no chip history is stored, and the
    /// helper refuses Manual, whose overheat guard needs the average.
    static let modelHasChipReading = SensorTable.isKnown(model: ThermalReader.hardwareModel())

    static let manualUnavailableText = "Manual speed is not available on this Mac: its chip temperature cannot be read, and Manual needs it as a safety check. Boost works."

    /// Whether to offer Manual (the segment on the Cooling page, "Set speed…" in the panel).
    /// A Manual that already runs keeps its controls.
    static func offersManual(hasChipReading: Bool, mode: FanController.Mode) -> Bool {
        if case .manual = mode { return true }
        return hasChipReading
    }

    /// The chip temperature chart is shown only where chip history is recorded.
    static func showsChipHistory(hasChipReading: Bool, hasBattery: Bool) -> Bool {
        hasChipReading && hasBattery
    }

    /// The headline temperature of the Cooling page and the menu bar panel.
    struct ChipFigure: Equatable {
        var celsius: Double?
        /// The hottest die sensor stands in for the chip average, and must be labelled so.
        var isHottest: Bool
        var level: ReadingLevel
    }

    /// The chip average where there is one, else the hottest sensor, each with its own
    /// colour thresholds.
    static func chipFigure(_ thermal: ThermalSnapshot) -> ChipFigure {
        if let chip = thermal.chipTemperature {
            return ChipFigure(celsius: chip, isHottest: false, level: .chipTemperature(chip))
        }
        let hottest = thermal.hottestTemperature
        return ChipFigure(celsius: hottest, isHottest: hottest != nil, level: .hottestTemperature(hottest))
    }

    enum SettingsButton: Equatable {
        case enable, update, remove
    }

    /// Remove is offered whenever the helper's files are on disk, whatever the fans read.
    static func settingsButtons(_ availability: FanController.Availability, canRemove: Bool) -> [SettingsButton] {
        switch availability {
        case .checking: []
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
