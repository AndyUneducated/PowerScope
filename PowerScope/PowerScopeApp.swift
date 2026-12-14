import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Keep sampling from the menu bar after the main window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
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
    }
}

struct MenuBarLabel: View {
    let snapshot: BatterySnapshot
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
    }
}
