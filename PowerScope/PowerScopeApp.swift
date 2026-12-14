import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Keep sampling from the menu bar after the main window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opens the main window; set by the menu bar label, which exists for the whole run.
    static var openMainWindow: (() -> Void)?

    /// Opening the app again (Finder, Spotlight, Dock) while no window is showing brings the
    /// main window back. With the Dock icon hidden this is the way in if the menu bar item
    /// is out of reach.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, let open = Self.openMainWindow else { return true }
        open()
        NSApp.activate()
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.applyDockPolicy()
        // Started by the system at login: stay in the menu bar instead of opening the window.
        if Self.launchedAtLogin, !Self.pageRequested {
            DispatchQueue.main.async {
                for window in NSApp.windows where window.identifier?.rawValue.hasPrefix("main") == true {
                    window.close()
                }
            }
        }
    }

    /// Shows or hides the Dock icon to match the setting. Windows that are open stay open.
    static func applyDockPolicy() {
        let hidden = UserDefaults.standard.bool(forKey: SettingsKey.hideDockIcon)
        let policy: NSApplication.ActivationPolicy = hidden ? .accessory : .regular
        guard NSApp.activationPolicy() != policy else { return }
        let front = NSApp.keyWindow
        let hadWindows = NSApp.windows.contains { $0.isVisible && $0.canBecomeKey }
        NSApp.setActivationPolicy(policy)
        // Changing the policy takes the app out of the foreground; once the change has
        // settled, bring its windows back with the same one in front.
        guard hadWindows else { return }
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            front?.makeKeyAndOrderFront(nil)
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

    /// With the Dock icon hidden the app lives in the menu bar, so it starts without the window.
    static var opensMainWindowAtLaunch: Bool {
        pageRequested || !UserDefaults.standard.bool(forKey: SettingsKey.hideDockIcon)
    }
}

@main
struct PowerScopeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var monitor = BatteryMonitor()

    var body: some Scene {
        Window("PowerScope", id: "main") {
            ContentView()
                .environment(monitor)
        }
        .defaultSize(width: 1040, height: 760)
        .defaultLaunchBehavior(AppDelegate.opensMainWindowAtLaunch ? .automatic : .suppressed)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(after: .saveItem) {
                Button("Export History as CSV…") { monitor.exportHistory() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Export PD Events as CSV…") { monitor.exportEvents() }
            }
        }

        MenuBarExtra {
            MenuBarPanel()
                .environment(monitor)
        } label: {
            MenuBarLabel(snapshot: monitor.snapshot)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(monitor)
        }
    }
}

struct MenuBarLabel: View {
    let snapshot: BatterySnapshot
    @Environment(\.openWindow) private var openWindow
    @AppStorage(SettingsKey.showPercent) private var showPercent = false
    @AppStorage(SettingsKey.power) private var power = MenuBarPower.battery
    @AppStorage(SettingsKey.powerDecimals) private var decimals = false
    @AppStorage(SettingsKey.showTime) private var showTime = false

    var body: some View {
        let text = MenuBarText.text(MenuBarReading(snapshot),
                                    MenuBarOptions(showPercent: showPercent, power: power, decimals: decimals, showTime: showTime))
        HStack(spacing: 4) {
            Image(systemName: snapshot.batterySymbol)
            if !text.isEmpty {
                Text(text).monospacedDigit()
            }
        }
        .onAppear { AppDelegate.openMainWindow = { openWindow(id: "main") } }
    }
}
