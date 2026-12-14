import Foundation

/// The values the menu bar item can show, taken from one snapshot.
nonisolated struct MenuBarReading: Equatable {
    var percent: Int
    var batteryW: Double?
    var systemLoadW: Double?
    var inputW: Double?
    var minutesLeft: Int?
    /// False on a Mac without a battery, where charge and battery power mean nothing.
    var hasBattery = true

    init(percent: Int, batteryW: Double?, systemLoadW: Double?, inputW: Double?, minutesLeft: Int?,
         hasBattery: Bool = true) {
        self.percent = percent
        self.batteryW = batteryW
        self.systemLoadW = systemLoadW
        self.inputW = inputW
        self.minutesLeft = minutesLeft
        self.hasBattery = hasBattery
    }

    @MainActor init(_ snapshot: BatterySnapshot) {
        self.init(percent: snapshot.percent, batteryW: snapshot.batteryPowerW, systemLoadW: snapshot.systemLoadW,
                  inputW: snapshot.inputPowerW, minutesLeft: snapshot.remainingMinutes,
                  hasBattery: snapshot.hasBattery)
    }
}

nonisolated struct MenuBarOptions: Equatable {
    var showPercent = false
    var power = MenuBarPower.battery
    var decimals = false
    var showTime = false
}

nonisolated enum MenuBarText {
    /// The text beside the menu bar icon: percentage, power and time, each only when enabled.
    /// Empty when everything is off, which leaves the icon alone.
    static func text(_ reading: MenuBarReading, _ options: MenuBarOptions, locale: Locale = .current) -> String {
        var parts: [String] = []
        if options.showPercent, reading.hasBattery { parts.append("\(reading.percent)%") }
        switch options.power {
        case .battery where !reading.hasBattery:
            // No battery to report on: show what the Mac draws, or leave the icon alone.
            if reading.systemLoadW != nil {
                parts.append(power(reading.systemLoadW, signed: false, decimals: options.decimals, locale: locale))
            }
        case .battery: parts.append(power(reading.batteryW, signed: true, decimals: options.decimals, locale: locale))
        case .systemLoad: parts.append(power(reading.systemLoadW, signed: false, decimals: options.decimals, locale: locale))
        case .input: parts.append(power(reading.inputW, signed: false, decimals: options.decimals, locale: locale))
        case .none: break
        }
        if options.showTime, let minutes = reading.minutesLeft, minutes >= 0 {
            parts.append("\(minutes / 60):" + String(format: "%02d", minutes % 60))
        }
        return parts.joined(separator: " ")
    }

    /// Rounds first so a value that displays as zero never carries a sign.
    private static func power(_ watts: Double?, signed: Bool, decimals: Bool, locale: Locale) -> String {
        guard let watts, watts.isFinite else { return "—" }
        let digits = decimals ? 1 : 0
        let scale = decimals ? 10.0 : 1.0
        let rounded = (watts * scale).rounded() / scale
        if rounded == 0 { return Format.number(0, digits: digits, unit: "W", locale: locale) }
        return signed ? Format.signed(rounded, digits: digits, unit: "W", locale: locale)
                      : Format.number(rounded, digits: digits, unit: "W", locale: locale)
    }
}
