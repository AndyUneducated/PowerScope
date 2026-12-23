import AppKit
import SwiftUI

/// How this process was started.
nonisolated enum RunContext {
    /// True when the app is the host of a test run (`xcodebuild test`, Xcode's Test action):
    /// the test runner sets this variable for hosted XCTest and Swift Testing runs. The app
    /// then keeps its hands off everything that belongs to the user: the history store, the
    /// preferences, the battery notifications and the root fan helper.
    static let isTestRun = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
}

/// A fan helper that is never there, for the test host: it opens no XPC connection.
private final class AbsentFanHelper: FanHelperClient {
    var onDisconnect: (() -> Void)?
    func setAutomatic() async throws -> String? { throw FanHelperClientError.unavailable }
    func setManual(percent: Double, seconds: Double) async throws -> String? { throw FanHelperClientError.unavailable }
    func status() async throws -> FanHelperStatus { throw FanHelperClientError.unavailable }
    func heartbeat() {}
    func selfTest() async throws -> String? { throw FanHelperClientError.unavailable }
    func reset() {}
}

/// Never asks for the admin password.
private final class AbsentRunner: PrivilegedRunner {
    func run(shellScript: String) async throws { throw FanControlError.cancelled }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Keep sampling from the menu bar after the main window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opens the main window; set by the menu bar label, which exists for the whole run.
    static var openMainWindow: (() -> Void)?

    /// Runs before the app quits (hands the fans back to macOS); set by the app.
    static var prepareToQuit: (() async -> Void)?

    /// Quit waits (at most about a second) for the fans to be handed back to macOS.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let prepare = Self.prepareToQuit else { return .terminateNow }
        Task {
            await prepare()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Opening the app again (Finder, Spotlight) while no window is showing brings the main
    /// window back, the way in when the menu bar item is out of reach.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, let open = Self.openMainWindow else { return true }
        open()
        NSApp.activate()
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 1.4 had a "Hide Dock icon" switch; the Dock icon now follows the window by itself.
        // (Not from a test run: the test host shares the app's preferences.)
        if !RunContext.isTestRun {
            UserDefaults.standard.removeObject(forKey: "general.hideDockIcon")
        }

        // The app starts without a Dock icon (LSUIElement) and shows one while a window is open.
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
                     NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                // After the change has settled: a closing window is still visible here.
                DispatchQueue.main.async { MainActor.assumeIsolated { Self.updateDockIcon() } }
            }
        }
        // Started by the system at login: stay in the menu bar instead of opening the window,
        // without the Dock icon appearing or the app taking focus in between.
        if Self.launchedAtLogin, !Self.pageRequested {
            Self.closingForLogin = true
            DispatchQueue.main.async {
                for window in NSApp.windows where Self.isAppWindow(window) {
                    window.close()
                }
                Self.closingForLogin = false
                Self.updateDockIcon()
            }
        } else {
            Self.updateDockIcon()
        }
    }

    /// Set while a login launch closes the window it opened.
    private static var closingForLogin = false

    private static var hasOpenWindow: Bool {
        NSApp.windows.contains { isAppWindow($0) && ($0.isVisible || $0.isMiniaturized) }
    }

    /// A window of the app's own, as opposed to the menu bar item, its panel, or a save panel.
    /// Not `canBecomeMain`: a minimized window answers false to that.
    static func isAppWindow(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.titled) && !(window is NSPanel)
    }

    /// Shows the Dock icon while a window is open (minimized counts) and hides it otherwise.
    static func updateDockIcon() {
        guard !closingForLogin else { return }
        let hasWindow = hasOpenWindow
        let policy: NSApplication.ActivationPolicy = hasWindow ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        let front = NSApp.keyWindow
        NSApp.setActivationPolicy(policy)
        // Gaining the Dock icon takes the app out of the foreground; once the change has
        // settled, bring the window back in front.
        guard hasWindow else { return }
        DispatchQueue.main.async {
            // The window may have closed in the meantime; never bring a closed one back.
            guard !closingForLogin, hasOpenWindow else { return }
            // `activate()` only asks, and the system can decline right after a policy change:
            // measured, the window was left without focus. The older call keeps it in front.
            NSApp.activate(ignoringOtherApps: true)
            if let front, front.isVisible { front.makeKeyAndOrderFront(nil) }
        }
    }

    /// Whether this launch came from the login item rather than from the user.
    static var launchedAtLogin: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// `-page charging` on the command line asks for the main window explicitly.
    static var pageRequested: Bool { UserDefaults.standard.string(forKey: "page") != nil }
}

@main
struct PowerScopeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var monitor: BatteryMonitor
    @State private var navigation = AppNavigation()
    /// One fan controller for the whole app: the Cooling page, Settings and the menu bar.
    @State private var fans: FanController

    init() {
        let monitor = BatteryMonitor.live()
        _monitor = State(initialValue: monitor)
        let fans: FanController
        if RunContext.isTestRun {
            // Never started and without a real client: the installed helper is not contacted.
            fans = FanController(client: AbsentFanHelper(), runner: AbsentRunner(), isInstalled: { false },
                                 hasFans: { false }, executablePath: "", embeddedHelperPath: "")
            NSLog("PowerScope: hosted test run. History store in memory, no polling, fan helper not contacted.")
        } else {
            fans = FanController.live(monitor: monitor)
        }
        _fans = State(initialValue: fans)
        AppDelegate.prepareToQuit = { await fans.prepareToQuit() }
    }

    var body: some Scene {
        Window("PowerScope", id: "main") {
            ContentView()
                .environment(monitor)
                .environment(navigation)
                .environment(fans)
        }
        .defaultSize(width: 1040, height: 760)
        .restorationBehavior(.disabled)
        .commands {
            // Settings is a page of the main window rather than a window of its own.
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    navigation.page = .settings
                    AppDelegate.openMainWindow?()
                    NSApp.activate()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .saveItem) {
                Button("Export History as CSV…") { monitor.exportHistory() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Export PD Events as CSV…") { monitor.exportEvents() }
            }
        }

        MenuBarExtra {
            MenuBarPanel()
                .environment(monitor)
                .environment(navigation)
                .environment(fans)
        } label: {
            MenuBarLabel(snapshot: monitor.snapshot, fans: fans)
        }
        .menuBarExtraStyle(.window)

        #if DEBUG
        // `-panelPreview YES`: the menu bar panel in an ordinary window, to look at it without
        // clicking the menu bar item. The menu bar label opens it once the fan preview has
        // settled.
        Window("Panel preview", id: "panelPreview") {
            MenuBarPanel(alwaysLive: true)
                .environment(monitor)
                .environment(navigation)
                .environment(fans)
                // `-panelPreviewScheme dark|light` to check both appearances.
                .preferredColorScheme(ColorScheme.preview)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        #endif
    }
}

#if DEBUG
private extension ColorScheme {
    static var preview: ColorScheme? {
        switch UserDefaults.standard.string(forKey: "panelPreviewScheme") {
        case "dark": .dark
        case "light": .light
        default: nil
        }
    }
}
#endif
