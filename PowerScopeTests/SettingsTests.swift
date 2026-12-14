import AppKit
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
        // A missing reading keeps its place rather than making the item jump.
        desktop.systemLoadW = nil
        #expect(text(desktop, MenuBarOptions()) == "—")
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
    private let english = Locale(identifier: "en_US")
    private let watts: [Double?] = [-140.4, -101, -99.96, -23.3, -6.1, -0.3, 0, 0.04, 5, 17, 45.26, 99.9, 100, 139.6, nil]

    private func reading(watts: Double? = -6.1, percent: Int = 82, minutes: Int? = 80) -> MenuBarReading {
        MenuBarReading(percent: percent, batteryW: watts, systemLoadW: watts.map(abs), inputW: watts.map(abs),
                       minutesLeft: minutes)
    }

    private func width(_ r: MenuBarReading, _ o: MenuBarOptions, symbol: String = "battery.100percent") -> CGFloat {
        MenuBarImage.make(symbol: symbol, segments: MenuBarText.segments(r, o, locale: english)).size.width
    }

    @Test(arguments: MenuBarPower.allCases, [false, true])
    func powerKeepsOneWidth(power: MenuBarPower, decimals: Bool) {
        let options = MenuBarOptions(power: power, decimals: decimals)
        let widths = Set(watts.map { width(reading(watts: $0), options) })
        #expect(widths.count == 1, "\(power) decimals=\(decimals): \(widths.sorted())")
    }

    @Test func percentKeepsOneWidth() {
        let options = MenuBarOptions(showPercent: true, power: .none)
        let widths = Set([0, 5, 9, 10, 82, 99, 100].map { width(reading(percent: $0), options) })
        #expect(widths.count == 1, "\(widths.sorted())")
    }

    @Test func timeKeepsOneWidth() {
        let options = MenuBarOptions(power: .none, showTime: true)
        let widths = Set([0, 5, 59, 60, 80, 520, 917, 5999].map { width(reading(minutes: $0), options) })
        #expect(widths.count == 1, "\(widths.sorted())")
    }

    @Test func everythingOnKeepsOneWidth() {
        let options = MenuBarOptions(showPercent: true, power: .battery, decimals: true, showTime: true)
        var widths = Set<CGFloat>()
        for w in watts { for p in [5, 100] { for m in [5, 917] { widths.insert(width(reading(watts: w, percent: p, minutes: m), options)) } } }
        #expect(widths.count == 1, "\(widths.sorted())")
    }

    @Test func iconKeepsOneWidth() {
        let options = MenuBarOptions()
        let widths = Set(MenuBarImage.batterySymbols.map { width(reading(), options, symbol: $0) })
        #expect(widths.count == 1, "\(widths.sorted())")
        let iconOnly = Set(MenuBarImage.batterySymbols.map { width(reading(), MenuBarOptions(power: .none), symbol: $0) })
        #expect(iconOnly.count == 1, "\(iconOnly.sorted())")
    }

    /// The reserved space is exactly what the widest value needs, so nothing is wasted.
    @Test func widestValueFillsTheReservedSpace() {
        let options = MenuBarOptions(power: .battery)
        let segments = MenuBarText.segments(reading(watts: -888), options, locale: english)
        // "+" is wider than "-" in the menu bar font, so the room is for whichever sign is wider.
        #expect(MenuBarImage.boxWidth(segments[0])
                == max(MenuBarImage.textWidth("+888 W"), MenuBarImage.textWidth("-888 W")))
        #expect(width(reading(watts: -888), options) == width(reading(watts: -6), options))
    }

    /// Beyond 99 h the gauge is not giving a useful estimate; it is left out like an unknown time.
    @Test func timeBeyondNinetyNineHoursIsLeftOut() {
        let options = MenuBarOptions(power: .none, showTime: true)
        #expect(MenuBarText.segments(reading(minutes: 5999), options, locale: english).map(\.text) == ["99:59"])
        #expect(MenuBarText.segments(reading(minutes: 6000), options, locale: english).isEmpty)
        #expect(MenuBarText.segments(reading(minutes: 65534), options, locale: english).isEmpty)
    }

    /// System load and input power cannot be negative; a glitch must not widen the item.
    @Test func unsignedPowerNeverGoesNegative() {
        for power in [MenuBarPower.systemLoad, .input] {
            let r = MenuBarReading(percent: 50, batteryW: 0, systemLoadW: -123, inputW: -123, minutesLeft: nil)
            #expect(MenuBarText.text(r, MenuBarOptions(power: power), locale: english) == "0 W")
            #expect(width(r, MenuBarOptions(power: power)) == width(reading(watts: 5), MenuBarOptions(power: power)))
        }
    }

    @Test func unknownTimeIsLeftOut() {
        let options = MenuBarOptions(showTime: true)
        #expect(MenuBarText.segments(reading(minutes: nil), options, locale: english).map(\.text) == ["-6 W"])
        #expect(width(reading(minutes: nil), options) < width(reading(minutes: 80), options))
    }

    @Test func textMatchesTheSegments() {
        let options = MenuBarOptions(showPercent: true, power: .battery, decimals: true, showTime: true)
        let r = reading(watts: 45.26, percent: 82, minutes: 80)
        #expect(MenuBarText.segments(r, options, locale: english).map(\.text) == ["82%", "+45.3 W", "1:20"])
        #expect(MenuBarText.text(r, options, locale: english) == "82% +45.3 W 1:20")
    }

    @Test func imageIsATemplate() {
        #expect(MenuBarImage.make(symbol: "battery.100percent", segments: []).isTemplate)
        #expect(MenuBarImage.make(symbol: "battery.100percent", segments: []).size.width > 1)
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

@Suite("Dock icon")
@MainActor
struct DockIconTests {
    @Test func countsTitledWindowsOnly() {
        let main = NSWindow(contentRect: .init(x: 0, y: 0, width: 100, height: 100),
                            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        let panel = NSPanel(contentRect: .init(x: 0, y: 0, width: 100, height: 100),
                            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: true)
        let statusItem = NSWindow(contentRect: .init(x: 0, y: 0, width: 20, height: 20),
                                  styleMask: [.borderless], backing: .buffered, defer: true)
        #expect(AppDelegate.isAppWindow(main))
        #expect(!AppDelegate.isAppWindow(panel))
        #expect(!AppDelegate.isAppWindow(statusItem))
    }

    /// Minimized windows answer false to canBecomeMainWindow, which hid the Dock icon and
    /// stranded the window; the check must not depend on it.
    @Test func doesNotDependOnBecomingMain() {
        final class NeverMain: NSWindow { override var canBecomeMain: Bool { false } }
        let window = NeverMain(contentRect: .init(x: 0, y: 0, width: 100, height: 100),
                               styleMask: [.titled, .miniaturizable], backing: .buffered, defer: true)
        #expect(AppDelegate.isAppWindow(window))
    }
}
