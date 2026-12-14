import SwiftUI

struct SettingsView: View {
    @Environment(BatteryMonitor.self) private var monitor

    @AppStorage(SettingsKey.showPercent) private var showPercent = false
    @AppStorage(SettingsKey.power) private var power = MenuBarPower.battery
    @AppStorage(SettingsKey.powerDecimals) private var decimals = false
    @AppStorage(SettingsKey.showTime) private var showTime = false
    @AppStorage(SettingsKey.hideDockIcon) private var hideDockIcon = false
    @AppStorage(SettingsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.systemDefault()

    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var loginMessage: String?
    @State private var confirmingClear = false
    @State private var clearError: String?

    var body: some View {
        Form {
            Section("Menu Bar") {
                Toggle("Show percentage", isOn: $showPercent)
                Picker("Power", selection: $power) {
                    ForEach(MenuBarPower.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Show one decimal place", isOn: $decimals)
                    .disabled(power == .none)
                Toggle("Show time remaining", isOn: $showTime)
            }

            Section("General") {
                // A closure rather than the method itself: passing the method crashes the Swift 6.2 compiler.
                Toggle("Launch at login", isOn: Binding(get: { launchAtLogin }, set: { setLaunchAtLogin($0) }))
                if let loginMessage {
                    Text(loginMessage).font(.caption).foregroundStyle(.red)
                }
                Toggle("Hide Dock icon", isOn: $hideDockIcon)
                Picker("Temperature unit", selection: $temperatureUnit) {
                    ForEach(TemperatureUnit.allCases) { Text($0.symbol).tag($0) }
                }
            }

            Section("Data") {
                LabeledContent("History") {
                    Button("Clear History…", role: .destructive) { confirmingClear = true }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { launchAtLogin = LoginItem.isEnabled }
        // The login item can also be changed in System Settings while this window is open.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin = LoginItem.isEnabled
        }
        .onChange(of: hideDockIcon) { AppDelegate.applyDockPolicy() }
        .confirmationDialog("Clear all recorded history?", isPresented: $confirmingClear) {
            Button("Clear History", role: .destructive) {
                do {
                    try monitor.clearHistory()
                } catch {
                    clearError = error.localizedDescription
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes every stored sample. Charts start again from now. This cannot be undone.")
        }
        .alert("History could not be cleared", isPresented: Binding(get: { clearError != nil }, set: { if !$0 { clearError = nil } })) {
            Button("OK") { clearError = nil }
        } message: {
            Text("Nothing was deleted. \(clearError ?? "")")
        }
    }

    /// Asks the system, then shows what the system actually did rather than what was asked.
    private func setLaunchAtLogin(_ on: Bool) {
        do {
            try LoginItem.setEnabled(on)
            loginMessage = on && LoginItem.needsApproval
                ? "Allow PowerScope in System Settings → General → Login Items."
                : nil
        } catch {
            // Switched off by the user in System Settings: the system refuses until they allow it there.
            loginMessage = LoginItem.needsApproval
                ? "Allow PowerScope in System Settings → General → Login Items."
                : error.localizedDescription
        }
        launchAtLogin = LoginItem.isEnabled
    }
}
