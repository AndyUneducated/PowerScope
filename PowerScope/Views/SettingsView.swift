import SwiftUI

struct SettingsView: View {
    @Environment(BatteryMonitor.self) private var monitor

    @AppStorage(SettingsKey.showPercent) private var showPercent = false
    @AppStorage(SettingsKey.power) private var power = MenuBarPower.battery
    @AppStorage(SettingsKey.powerDecimals) private var decimals = false
    @AppStorage(SettingsKey.showTime) private var showTime = false
    @AppStorage(SettingsKey.showBatteryTemperature) private var showBatteryTemperature = false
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
                Toggle("Show battery temperature", isOn: $showBatteryTemperature)
            }

            Section("General") {
                // A closure rather than the method itself: passing the method crashes the Swift 6.2 compiler.
                Toggle("Launch at login", isOn: Binding(get: { launchAtLogin }, set: { setLaunchAtLogin($0) }))
                if let loginMessage {
                    Text(loginMessage).font(.caption).foregroundStyle(.red)
                }
                Picker("Temperature unit", selection: $temperatureUnit) {
                    ForEach(TemperatureUnit.allCases) { Text($0.symbol).tag($0) }
                }
            }

            Section("Fan control") {
                FanControlSettingsRow()
            }

            Section("Data") {
                LabeledContent("History") {
                    Button("Clear History…", role: .destructive) { confirmingClear = true }
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .onAppear { launchAtLogin = LoginItem.isEnabled }
        // The login item can also be changed in System Settings while this window is open.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin = LoginItem.isEnabled
        }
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

/// Enable / Update / Remove for the root fan helper.
private struct FanControlSettingsRow: View {
    @Environment(FanController.self) private var fans

    private var status: String {
        switch fans.availability {
        case .checking: "Checking…"
        case .installed: "On"
        case .notInstalled: "Off"
        case .needsUpdate: "Needs update"
        case .unsupported: "Not supported on this Mac"
        case .noFans: "This Mac has no fans"
        }
    }

    var body: some View {
        LabeledContent("Fan control") {
            HStack {
                if fans.isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Text(status).foregroundStyle(.secondary)
                }
                ForEach(FanUI.settingsButtons(fans.availability, canRemove: fans.canRemove), id: \.self) { button in
                    switch button {
                    case .enable:
                        Button("Enable…") { Task { try? await fans.install() } }
                            .disabled(fans.isBusy || fans.installBlocker != nil)
                    case .update:
                        Button("Update…") { Task { try? await fans.install() } }
                            .disabled(fans.isBusy || fans.installBlocker != nil)
                    case .remove:
                        Button("Remove…") { Task { try? await fans.uninstall() } }
                            .disabled(fans.isBusy)
                    }
                }
            }
        }
        // The helper may have been removed, replaced or restarted since the last look.
        .onAppear { fans.refresh() }
        if fans.availability != .noFans {
            Text("Lets PowerScope set the fan speed from the Cooling page. Installs a small helper that runs as root; macOS asks for an administrator password. Control always returns to macOS after at most an hour, on sleep, when the chip gets too hot, or if PowerScope quits.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if let blocker = fans.installBlocker, fans.availability != .installed, fans.availability != .noFans {
            Text(blocker).font(.caption)
        }
        // In Unsupported the status above already says it.
        if let message = FanUI.extraMessage(fans.message) {
            Text(message).font(.caption).foregroundStyle(Tone.critical.foreground)
        }
    }
}
