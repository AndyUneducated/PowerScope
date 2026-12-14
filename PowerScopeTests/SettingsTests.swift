import Foundation
import Testing
@testable import PowerScope

@Suite("Menu bar text")
struct MenuBarTextTests {
    private let r = MenuBarReading(percent: 82, batteryW: 45.26, systemLoadW: 18.4, inputW: 63.7, minutesLeft: 80)

    @Test func defaultShowsSignedBatteryPowerOnly() {
        #expect(MenuBarText.text(r, MenuBarOptions()) == "+45 W")
    }

    @Test func percentAndPowerMatchTheOldLabel() {
        #expect(MenuBarText.text(r, MenuBarOptions(showPercent: true)) == "82% +45 W")
    }

    @Test func dischargingIsNegative() {
        var d = r; d.batteryW = -12.4
        #expect(MenuBarText.text(d, MenuBarOptions()) == "-12 W")
    }

    @Test func nearZeroHasNoSign() {
        var z = r; z.batteryW = -0.3
        #expect(MenuBarText.text(z, MenuBarOptions()) == "0 W")
        #expect(MenuBarText.text(z, MenuBarOptions(decimals: true)) == "-0.3 W")
        z.batteryW = 0.04
        #expect(MenuBarText.text(z, MenuBarOptions(decimals: true)) == "0.0 W")
    }

    @Test func systemLoadAndInputAreUnsigned() {
        #expect(MenuBarText.text(r, MenuBarOptions(power: .systemLoad)) == "18 W")
        #expect(MenuBarText.text(r, MenuBarOptions(power: .input, decimals: true)) == "63.7 W")
    }

    @Test func missingPowerShowsDash() {
        var m = r; m.batteryW = nil
        #expect(MenuBarText.text(m, MenuBarOptions()) == "—")
    }

    @Test func timeIsHoursAndMinutes() {
        #expect(MenuBarText.text(r, MenuBarOptions(showTime: true)) == "+45 W 1:20")
        var s = r; s.minutesLeft = 5
        #expect(MenuBarText.text(s, MenuBarOptions(power: .none, showTime: true)) == "0:05")
        s.minutesLeft = nil
        #expect(MenuBarText.text(s, MenuBarOptions(showTime: true)) == "+45 W")
    }

    @Test func everythingOffIsEmpty() {
        #expect(MenuBarText.text(r, MenuBarOptions(power: .none)) == "")
    }

    @MainActor @Test func remainingMinutesFollowTheChargeDirection() {
        var s = BatterySnapshot()
        s.hasBattery = true
        s.timeToFull = 40
        s.timeToEmpty = 300
        s.externalConnected = false
        #expect(s.remainingMinutes == 300)
        #expect(MenuBarReading(s).minutesLeft == 300)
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
        #expect(Format.temperature(30, unit: .celsius) == "30.0 °C")
        #expect(Format.temperature(30, unit: .fahrenheit) == "86.0 °F")
        #expect(Format.temperature(nil, unit: .fahrenheit) == "—")
    }

    @Test func followsRegion() {
        #expect(TemperatureUnit.systemDefault(Locale(identifier: "en_US")) == .fahrenheit)
        #expect(TemperatureUnit.systemDefault(Locale(identifier: "en_GB")) == .celsius)
        #expect(TemperatureUnit.systemDefault(Locale(identifier: "zh_CN")) == .celsius)
    }
}
