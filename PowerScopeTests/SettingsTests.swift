import Foundation
import Testing
@testable import PowerScope

@Suite("Menu bar text")
struct MenuBarTextTests {
    private let r = MenuBarReading(percent: 82, batteryW: 45.26, systemLoadW: 18.4, inputW: 63.7, minutesLeft: 80)
    private let english = Locale(identifier: "en_US")

    /// Formats in a fixed locale so the expected strings hold on any machine.
    private func text(_ reading: MenuBarReading, _ options: MenuBarOptions) -> String {
        MenuBarText.text(reading, options, locale: english)
    }

    @Test func numbersFollowTheLocale() {
        let german = MenuBarText.text(r, MenuBarOptions(power: .input, decimals: true), locale: Locale(identifier: "de_DE"))
        #expect(german == "63,7 W")
    }

    @Test func tinyNegativeValuesHaveNoSign() {
        var z = r; z.batteryW = -0.04
        #expect(text(z, MenuBarOptions(decimals: true)) == "0.0 W")
        z.batteryW = -0.4
        #expect(text(z, MenuBarOptions()) == "0 W")
    }

    @Test func defaultShowsSignedBatteryPowerOnly() {
        #expect(text(r, MenuBarOptions()) == "+45 W")
    }

    @Test func percentAndPowerMatchTheOldLabel() {
        #expect(text(r, MenuBarOptions(showPercent: true)) == "82% +45 W")
    }

    @Test func dischargingIsNegative() {
        var d = r; d.batteryW = -12.4
        #expect(text(d, MenuBarOptions()) == "-12 W")
    }

    @Test func nearZeroHasNoSign() {
        var z = r; z.batteryW = -0.3
        #expect(text(z, MenuBarOptions()) == "0 W")
        #expect(text(z, MenuBarOptions(decimals: true)) == "-0.3 W")
        z.batteryW = 0.04
        #expect(text(z, MenuBarOptions(decimals: true)) == "0.0 W")
    }

    @Test func systemLoadAndInputAreUnsigned() {
        #expect(text(r, MenuBarOptions(power: .systemLoad)) == "18 W")
        #expect(text(r, MenuBarOptions(power: .input, decimals: true)) == "63.7 W")
    }

    @Test func missingPowerShowsDash() {
        var m = r; m.batteryW = nil
        #expect(text(m, MenuBarOptions()) == "—")
    }

    @Test func timeIsHoursAndMinutes() {
        #expect(text(r, MenuBarOptions(showTime: true)) == "+45 W 1:20")
        var s = r; s.minutesLeft = 5
        #expect(text(s, MenuBarOptions(power: .none, showTime: true)) == "0:05")
        s.minutesLeft = nil
        #expect(text(s, MenuBarOptions(showTime: true)) == "+45 W")
    }

    @Test func everythingOffIsEmpty() {
        #expect(text(r, MenuBarOptions(power: .none)) == "")
    }

    @Test func macWithoutBatteryShowsSystemLoadInstead() {
        var desktop = MenuBarReading(percent: 0, batteryW: nil, systemLoadW: 18.4, inputW: 18.4, minutesLeft: nil,
                                     hasBattery: false)
        // No battery power to show, and a 0% charge would be meaningless.
        #expect(text(desktop, MenuBarOptions()) == "18 W")
        #expect(text(desktop, MenuBarOptions(showPercent: true, showTime: true)) == "18 W")
        #expect(text(desktop, MenuBarOptions(power: .input, decimals: true)) == "18.4 W")
        desktop.systemLoadW = nil
        #expect(text(desktop, MenuBarOptions()) == "")
    }

    @MainActor @Test func readingCarriesWhetherThereIsABattery() {
        var s = BatterySnapshot()
        #expect(MenuBarReading(s).hasBattery == false)
        s.hasBattery = true
        #expect(MenuBarReading(s).hasBattery)
    }

    @MainActor @Test func remainingMinutesWhileCharging() {
        var s = BatterySnapshot()
        s.hasBattery = true
        s.externalConnected = true
        s.percent = 60
        s.voltage = 12_000      // mV
        s.amperage = 3_000      // mA into the battery: 36 W, fast charging
        s.timeToFull = 40
        s.timeToEmpty = 300
        #expect(s.mode.isCharging)
        #expect(s.remainingMinutes == 40)
        #expect(MenuBarText.text(MenuBarReading(s), MenuBarOptions(showTime: true), locale: english) == "+36 W 0:40")
    }

    @MainActor @Test func remainingMinutesFollowTheChargeDirection() {
        var s = BatterySnapshot()
        s.hasBattery = true
        s.timeToFull = 40
        s.timeToEmpty = 300
        s.externalConnected = false
        #expect(s.remainingMinutes == 300)
        #expect(MenuBarReading(s).minutesLeft == 300)
        // Plugged in and full: there is nothing left to count down.
        s.externalConnected = true
        s.fullyCharged = true
        s.percent = 100
        #expect(s.remainingMinutes == nil)
    }
}

@Suite("Menu bar width")
@MainActor
struct MenuBarWidthTests {
    @Test func widthDependsOnDigitCountNotOnTheDigits() {
        // The pairs the system's own label drew at different widths.
        #expect(MenuBarImage.textWidth("-6.1 W 8:32") == MenuBarImage.textWidth("-6.8 W 8:32"))
        #expect(MenuBarImage.textWidth("-13.1 W") == MenuBarImage.textWidth("-23.3 W"))
        #expect(MenuBarImage.textWidth("100% +41 W") == MenuBarImage.textWidth("100% +17 W"))
        #expect(MenuBarImage.textWidth("-9.9 W") < MenuBarImage.textWidth("-10.0 W"))
    }

    @Test func imageWidthFollowsTheText() {
        let iconOnly = MenuBarImage.make(symbol: "battery.100percent", text: "")
        let a = MenuBarImage.make(symbol: "battery.100percent", text: "-6.1 W")
        let b = MenuBarImage.make(symbol: "battery.100percent", text: "-6.8 W")
        #expect(iconOnly.size.width > 1)
        #expect(a.size.width > iconOnly.size.width)
        #expect(a.size == b.size)
        #expect(a.isTemplate)
    }
}

@Suite("Temperature unit")
struct TemperatureUnitTests {
    @Test func converts() {
        #expect(TemperatureUnit.fahrenheit.convert(0) == 32)
        #expect(TemperatureUnit.fahrenheit.convert(37.5) == 99.5)
        #expect(TemperatureUnit.celsius.convert(37.5) == 37.5)
    }

    @Test func formats() {
        let english = Locale(identifier: "en_US")
        #expect(Format.temperature(30, unit: .celsius, locale: english) == "30.0 °C")
        #expect(Format.temperature(30, unit: .fahrenheit, locale: english) == "86.0 °F")
        #expect(Format.temperature(nil, unit: .fahrenheit, locale: english) == "—")
    }

    @Test func followsRegion() {
        #expect(TemperatureUnit.systemDefault(Locale(identifier: "en_US")) == .fahrenheit)
        #expect(TemperatureUnit.systemDefault(Locale(identifier: "en_GB")) == .celsius)
        #expect(TemperatureUnit.systemDefault(Locale(identifier: "zh_CN")) == .celsius)
    }
}
