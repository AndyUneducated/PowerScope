import ServiceManagement

/// Launch at login through the system's own login item list. The system is the source of
/// truth (the user can also switch it off in System Settings), so nothing is stored here.
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// True when the item is registered but waiting for the user to allow it in System Settings.
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    static func setEnabled(_ on: Bool) throws {
        if on {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
