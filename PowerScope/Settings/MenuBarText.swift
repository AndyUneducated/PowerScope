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
    /// °C, the figure the app labels "Battery temperature".
    var batteryTemperature: Double?
    /// Set while PowerScope has the fans under its own control.
    var fan: MenuBarFan?

    init(percent: Int, batteryW: Double?, systemLoadW: Double?, inputW: Double?, minutesLeft: Int?,
         hasBattery: Bool = true, batteryTemperature: Double? = nil, fan: MenuBarFan? = nil) {
        self.percent = percent
        self.batteryW = batteryW
        self.systemLoadW = systemLoadW
        self.inputW = inputW
        self.minutesLeft = minutesLeft
        self.hasBattery = hasBattery
        self.batteryTemperature = batteryTemperature
        self.fan = fan
    }

    @MainActor init(_ snapshot: BatterySnapshot, fan: MenuBarFan? = nil) {
        self.init(percent: snapshot.percent, batteryW: snapshot.batteryPowerW, systemLoadW: snapshot.systemLoadW,
                  inputW: snapshot.inputPowerW, minutesLeft: snapshot.remainingMinutes,
                  hasBattery: snapshot.hasBattery, batteryTemperature: snapshot.temperature, fan: fan)
    }
}

/// What PowerScope is doing with the fans, for the front of the menu bar text.
nonisolated enum MenuBarFan: Equatable {
    case boost(secondsLeft: Int)
    case manual(percent: Int, secondsLeft: Int)
}

@MainActor extension MenuBarFan {
    /// The fan controller's mode and time left, or nil in Automatic. Seconds round up, like
    /// the Cooling page's countdown.
    init?(mode: FanController.Mode, remaining: TimeInterval?) {
        guard let remaining else { return nil }
        let seconds = Int(max(0, remaining).rounded(.up))
        switch mode {
        case .automatic: return nil
        case .boost: self = .boost(secondsLeft: seconds)
        case let .manual(percent): self = .manual(percent: Int(percent.rounded()), secondsLeft: seconds)
        }
    }
}

nonisolated struct MenuBarOptions: Equatable {
    var showPercent = false
    var power = MenuBarPower.battery
    var decimals = false
    var showTime = false
    var showBatteryTemperature = false
    var temperatureUnit = TemperatureUnit.celsius
}

/// One part of the menu bar text.
nonisolated struct MenuBarSegment: Equatable {
    var text: String
    /// Which part this is and how it is formatted (percent, signed or unsigned watts, with or
    /// without a decimal, time). The menu bar keeps a width history per format, so changing an
    /// option starts that part afresh.
    var format: String
}

nonisolated enum MenuBarText {
    /// The text beside the menu bar icon: percentage, power, time and battery temperature, each
    /// only when enabled, after the fan state whenever PowerScope controls the fans. Empty when
    /// everything is off and the fans are automatic, which leaves the icon alone.
    static func text(_ reading: MenuBarReading, _ options: MenuBarOptions, locale: Locale = .current) -> String {
        segments(reading, options, locale: locale).map(\.text).joined(separator: " ")
    }

    /// The parts of the menu bar text, in order. Time is left out while there is none to
    /// show (calculating, full, charging paused).
    static func segments(_ reading: MenuBarReading, _ options: MenuBarOptions, locale: Locale = .current) -> [MenuBarSegment] {
        var parts: [MenuBarSegment] = []
        // Always shown, whatever the options, so fans held at a speed are never hidden.
        switch reading.fan {
        case let .boost(seconds)?:
            parts.append(MenuBarSegment(text: "Fans max \(countdown(seconds))", format: "fan"))
        case let .manual(percent, seconds)?:
            parts.append(MenuBarSegment(text: "Fans \(Format.number(Double(percent), digits: 0, unit: "%", locale: locale)) \(countdown(seconds))",
                                        format: "fan"))
        case nil: break
        }
        if options.showPercent, reading.hasBattery {
            parts.append(MenuBarSegment(text: "\(reading.percent)%", format: "percent"))
        }
        switch options.power {
        case .battery where !reading.hasBattery:
            // No battery to report on: show what the Mac draws ("—" while there is no reading).
            parts.append(power(reading.systemLoadW, signed: false, decimals: options.decimals, locale: locale))
        case .battery: parts.append(power(reading.batteryW, signed: true, decimals: options.decimals, locale: locale))
        case .systemLoad: parts.append(power(reading.systemLoadW, signed: false, decimals: options.decimals, locale: locale))
        case .input: parts.append(power(reading.inputW, signed: false, decimals: options.decimals, locale: locale))
        case .none: break
        }
        // Beyond 99 h the gauge is not giving a useful estimate; treat it like no estimate.
        if options.showTime, let minutes = reading.minutesLeft, (0..<6000).contains(minutes) {
            parts.append(MenuBarSegment(text: "\(minutes / 60):" + String(format: "%02d", minutes % 60), format: "time"))
        }
        if options.showBatteryTemperature, reading.hasBattery, let celsius = reading.batteryTemperature, celsius.isFinite {
            parts.append(MenuBarSegment(text: Format.temperature(celsius, digits: 0, unit: options.temperatureUnit, locale: locale),
                                        format: "temperature"))
        }
        return parts
    }

    /// "8:42": minutes and seconds.
    private static func countdown(_ seconds: Int) -> String {
        let s = max(0, seconds)
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    /// Rounds first so a value that displays as zero never carries a sign.
    private static func power(_ watts: Double?, signed: Bool, decimals: Bool, locale: Locale) -> MenuBarSegment {
        let digits = decimals ? 1 : 0
        let format = "power" + (signed ? "±" : "") + (decimals ? ".1" : "")
        guard var watts, watts.isFinite else { return MenuBarSegment(text: "—", format: format) }
        // System load and input power are never negative; a glitch must not widen the item.
        if !signed { watts = max(watts, 0) }
        let scale = decimals ? 10.0 : 1.0
        let rounded = (watts * scale).rounded() / scale
        let text: String
        if rounded == 0 {
            text = Format.number(0, digits: digits, unit: "W", locale: locale)
        } else {
            text = signed ? Format.signed(rounded, digits: digits, unit: "W", locale: locale)
                          : Format.number(rounded, digits: digits, unit: "W", locale: locale)
        }
        return MenuBarSegment(text: text, format: format)
    }
}
