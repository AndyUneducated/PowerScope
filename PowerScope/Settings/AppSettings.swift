import Foundation

/// UserDefaults keys for what the Settings page stores. Fan control keeps two more of its own:
/// `FanController.unsupportedKey` and the Cooling page's `fans.manualPercent`.
nonisolated enum SettingsKey {
    static let showPercent = "menuBar.showPercent"
    static let power = "menuBar.power"
    static let powerDecimals = "menuBar.powerDecimals"
    static let showTime = "menuBar.showTime"
    static let showBatteryTemperature = "menuBar.showBatteryTemperature"
    static let temperatureUnit = "general.temperatureUnit"
}

/// Which power figure the menu bar item shows.
nonisolated enum MenuBarPower: String, CaseIterable, Identifiable {
    case battery, systemLoad, input, none
    var id: Self { self }

    var title: String {
        switch self {
        case .battery: "Battery power"
        case .systemLoad: "System load"
        case .input: "Input power"
        case .none: "None"
        }
    }
}

/// The unit temperatures are shown in. Stored values, thresholds and CSV exports stay in °C.
nonisolated enum TemperatureUnit: String, CaseIterable, Identifiable {
    case celsius, fahrenheit
    var id: Self { self }

    var symbol: String { self == .celsius ? "°C" : "°F" }

    func convert(_ celsius: Double) -> Double {
        self == .celsius ? celsius : celsius * 9 / 5 + 32
    }

    /// The unit the region uses, honouring the Temperature choice in System Settings → Language & Region.
    static func systemDefault(_ locale: Locale = .current) -> TemperatureUnit {
        UnitTemperature(forLocale: locale) == .fahrenheit ? .fahrenheit : .celsius
    }

    /// The chosen unit, or the region's when nothing has been chosen.
    static var current: TemperatureUnit {
        UserDefaults.standard.string(forKey: SettingsKey.temperatureUnit).flatMap(TemperatureUnit.init) ?? systemDefault()
    }
}
