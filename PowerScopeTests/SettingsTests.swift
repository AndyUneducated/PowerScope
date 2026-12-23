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

@Suite("Menu bar text: battery temperature and fans")
struct MenuBarCoolingTextTests {
    private let english = Locale(identifier: "en_US")

    private func text(_ reading: MenuBarReading, _ options: MenuBarOptions) -> String {
        MenuBarText.text(reading, options, locale: english)
    }

    @Test func batteryTemperatureOffByDefault() {
        #expect(MenuBarOptions().showBatteryTemperature == false)
        let r = MenuBarReading(percent: 82, batteryW: 45.26, systemLoadW: 18.4, inputW: 63.7, minutesLeft: 80,
                               batteryTemperature: 31.4)
        #expect(text(r, MenuBarOptions()) == "+45 W")
        #expect(text(r, MenuBarOptions(showPercent: true, showTime: true)) == "82% +45 W 1:20")
    }

    @Test func batteryTemperatureSegment() {
        let r = MenuBarReading(percent: 82, batteryW: -8.4, systemLoadW: 8.4, inputW: nil, minutesLeft: nil,
                               batteryTemperature: 31.4)
        let options = MenuBarOptions(showBatteryTemperature: true, temperatureUnit: .celsius)
        #expect(text(r, options) == "-8 W 31 °C")
        #expect(MenuBarText.segments(r, options, locale: english).last?.format == "temperature")
        #expect(text(r, MenuBarOptions(showBatteryTemperature: true, temperatureUnit: .fahrenheit)) == "-8 W 89 °F")
        // No reading: the segment is left out rather than showing a dash.
        var none = r
        none.batteryTemperature = nil
        #expect(text(none, options) == "-8 W")
    }

    @Test func fanBoostPrefix() {
        let r = MenuBarReading(percent: 82, batteryW: -8.4, systemLoadW: 8.4, inputW: nil, minutesLeft: nil,
                               fan: .boost(secondsLeft: 522))
        #expect(text(r, MenuBarOptions()).hasPrefix("Fans max 8:42 "))
        #expect(MenuBarText.segments(r, MenuBarOptions(), locale: english).first?.format == "fan")
    }

    @Test func fanManualPrefix() {
        let r = MenuBarReading(percent: 82, batteryW: -8.4, systemLoadW: 8.4, inputW: nil, minutesLeft: nil,
                               fan: .manual(percent: 60, secondsLeft: 3130))
        #expect(text(r, MenuBarOptions(power: .none)) == "Fans 60 % 52:10")
        #expect(text(r, MenuBarOptions()) == "Fans 60 % 52:10 -8 W")
    }

    @Test func fanPrefixShownWithEverythingOff() {
        let r = MenuBarReading(percent: 82, batteryW: -8.4, systemLoadW: 8.4, inputW: nil, minutesLeft: 80,
                               batteryTemperature: 31.4, fan: .boost(secondsLeft: 522))
        let off = MenuBarOptions(showPercent: false, power: .none, decimals: false, showTime: false,
                                 showBatteryTemperature: false)
        #expect(text(r, off) == "Fans max 8:42")
    }

    @MainActor @Test func fanSegmentFollowsTheController() {
        #expect(MenuBarFan(mode: .automatic, remaining: nil) == nil)
        #expect(MenuBarFan(mode: .automatic, remaining: 30) == nil)
        #expect(MenuBarFan(mode: .boost, remaining: 521.2) == .boost(secondsLeft: 522))
        #expect(MenuBarFan(mode: .manual(percent: 59.6), remaining: 3130) == .manual(percent: 60, secondsLeft: 3130))
        #expect(MenuBarFan(mode: .boost, remaining: nil) == nil)
    }
}

@Suite("Menu bar panel text")
struct MenuBarPanelTextTests {
    private let english = Locale(identifier: "en_US")

    @Test func contractDropsNeedlessDecimals() {
        #expect(PanelText.contract(voltage: 28_000, current: 5_000, isLimit: false, locale: english) == "28 V · 5 A contract")
        #expect(PanelText.contract(voltage: 20_000, current: 3_250, isLimit: true, locale: english) == "20 V · ≤ 3.25 A contract")
        #expect(PanelText.contract(voltage: 15_000, current: 1_500, isLimit: false, locale: english) == "15 V · 1.5 A contract")
    }

    @Test func chipCaptionSaysWhichWay() {
        #expect(PanelText.chipCaption(now: 81, before: 88.2, unit: .celsius, locale: english) == "chip · down 7 °C")
        #expect(PanelText.chipCaption(now: 70, before: 67, unit: .celsius, locale: english) == "chip · up 3 °C")
        #expect(PanelText.chipCaption(now: 70.2, before: 70, unit: .celsius, locale: english) == "chip · steady")
        #expect(PanelText.chipCaption(now: 70, before: 65, unit: .fahrenheit, locale: english) == "chip · up 9 °F")
        #expect(PanelText.chipCaption(now: 70, before: nil, unit: .celsius, locale: english) == "chip")
        // The hottest sensor standing in for the average is labelled, with no change (no history of it).
        #expect(PanelText.chipCaption(now: 99, before: nil, unit: .celsius, hottest: true, locale: english) == "chip (hottest)")
        #expect(PanelText.chipCaption(now: 99, before: 90, unit: .celsius, hottest: true, locale: english) == "chip (hottest)")
    }

    @Test func fanBannerCountsDown() {
        let boost = PanelText.fanBanner(.boost(secondsLeft: 522), locale: english)
        #expect(boost.headline == "Fans at full speed")
        #expect(boost.timeLeft == "8:42 left")
        #expect(boost.tail == ", then Automatic")
        let manual = PanelText.fanBanner(.manual(percent: 60, secondsLeft: 3130), locale: english)
        #expect(manual.headline == "Fans at 60 %")
        #expect(manual.timeLeft == "52:10 left")
    }

    @Test func budgetLegendNamesOnlyThePartsPresent() {
        #expect(PanelText.budgetLegend(system: 45.24, battery: 15, locale: english).map(\.text) == ["Mac 45.2 W", "Battery 15.0 W"])
        #expect(PanelText.budgetLegend(system: 45.24, battery: 15, locale: english).map(\.part) == [.mac, .battery])
        // Not charging: only the Mac's share is drawn, so only it is named.
        #expect(PanelText.budgetLegend(system: 121.4, battery: 0, locale: english).map(\.text) == ["Mac 121 W"])
        #expect(PanelText.budgetLegend(system: 0, battery: 0.01, locale: english).isEmpty)
    }

    @MainActor @Test func chartCaptionNamesTheDashedLineOnlyWhenThereIsOne() {
        #expect(PanelText.chartCaption(hasChipLine: true) == "Last 30 minutes · solid: load · dashed: chip temperature")
        // A model not in SensorTable: no chip reading, only the hottest sensor. History then
        // stores no chip temperature, so the chart has no dashed line to name.
        var unknownModel = ThermalSnapshot()
        unknownModel.hottestTemperature = 70
        let hasChipLine = BatteryMonitor.thermalStats([unknownModel]).chip != nil
        #expect(PanelText.chartCaption(hasChipLine: hasChipLine) == "Last 30 minutes · system load")
        #expect(PanelText.chartAccessibilityLabel(hasChipLine: hasChipLine) == "System load over the last 30 minutes")
    }

    @Test func normalizedLinesStayInside() {
        #expect(PanelText.normalized([], floor: 0) == [])
        let load = PanelText.normalized([0, 50, 100], floor: 0)
        #expect(load.first == 0)
        #expect(load.allSatisfy { (0...1).contains($0) })
        let flat = PanelText.normalized([70, 70], floor: nil)
        #expect(flat.allSatisfy { $0 > 0.3 && $0 < 0.7 })
    }
}

@Suite("Menu bar width")
@MainActor
struct MenuBarWidthTests {
    private let english = Locale(identifier: "en_US")
    private let t0 = Date(timeIntervalSinceReferenceDate: 0)

    private func reading(watts: Double? = -6.1, percent: Int = 82, minutes: Int? = 80) -> MenuBarReading {
        MenuBarReading(percent: percent, batteryW: watts, systemLoadW: watts.map(abs), inputW: watts.map(abs),
                       minutesLeft: minutes)
    }

    private func segments(_ r: MenuBarReading, _ o: MenuBarOptions) -> [MenuBarSegment] {
        MenuBarText.segments(r, o, locale: english)
    }

    /// The width with no history: the icon and text as they are, nothing reserved.
    private func tight(_ r: MenuBarReading, _ o: MenuBarOptions, symbol: String = "battery.100percent") -> CGFloat {
        MenuBarImage.make(symbol: symbol, segments: segments(r, o)).size.width
    }

    // MARK: The width history

    @Test func growsAtOnce() {
        let widths = MenuBarWidths()
        #expect(widths.reserve(10, for: "a", at: t0) == 10)
        #expect(widths.reserve(20, for: "a", at: t0 + 1) == 20)
    }

    @Test func keepsTheWidestSeenWithinFiveMinutes() {
        let widths = MenuBarWidths()
        _ = widths.reserve(20, for: "a", at: t0)
        #expect(widths.reserve(10, for: "a", at: t0 + 1) == 20)
        #expect(widths.reserve(10, for: "a", at: t0 + 299) == 20)
    }

    @Test func shrinksOnceTheWiderValueIsFiveMinutesOld() {
        let widths = MenuBarWidths()
        _ = widths.reserve(20, for: "a", at: t0)
        _ = widths.reserve(10, for: "a", at: t0 + 1)
        #expect(widths.reserve(10, for: "a", at: t0 + 300) == 10)
    }

    /// Shrinking goes to the widest value still in the window, not straight to the current one.
    @Test func shrinksToTheWidestStillRecent() {
        let widths = MenuBarWidths()
        _ = widths.reserve(30, for: "a", at: t0)
        _ = widths.reserve(20, for: "a", at: t0 + 100)
        #expect(widths.reserve(10, for: "a", at: t0 + 300) == 20)
        #expect(widths.reserve(10, for: "a", at: t0 + 400) == 10)
    }

    @Test func partsKeepSeparateHistories() {
        let widths = MenuBarWidths()
        _ = widths.reserve(30, for: "a", at: t0)
        #expect(widths.reserve(10, for: "b", at: t0 + 1) == 10)
    }

    // MARK: The menu bar image

    /// Battery power wandering between one and two digits keeps the two-digit width.
    @Test func powerCrossingDigitsKeepsTheWiderWidth() {
        let widths = MenuBarWidths()
        let options = MenuBarOptions()
        func width(_ w: Double, _ s: TimeInterval) -> CGFloat {
            MenuBarImage.make(symbol: "battery.75percent", segments: segments(reading(watts: w), options),
                              widths: widths, at: t0 + s).size.width
        }
        let first = width(-6, 0)
        let wide = width(-12, 1)
        #expect(wide > first)
        for (i, w) in [-8.0, -11, -9, -6, -14, -7].enumerated() {
            #expect(width(w, Double(i) + 2) == wide, "\(w) W")
        }
        // Five minutes after the last two-digit value, it tightens again.
        #expect(width(-6, 8 + 300) == first)
    }

    /// With nothing wider in the last five minutes the item is no wider than its content.
    @Test func noRoomBeyondWhatWasShown() {
        let widths = MenuBarWidths()
        let options = MenuBarOptions(showPercent: true, power: .battery, decimals: true, showTime: true)
        let r = reading(watts: 0, percent: 100, minutes: 5)
        let reserved = MenuBarImage.make(symbol: "battery.100percent", segments: segments(r, options),
                                         widths: widths, at: t0).size.width
        #expect(reserved == tight(r, options))
    }

    /// The charging symbol is wider; switching back within five minutes keeps its width.
    @Test func iconKeepsTheWiderSymbolForFiveMinutes() {
        let widths = MenuBarWidths()
        let options = MenuBarOptions(power: .none)
        func width(_ symbol: String, _ s: TimeInterval) -> CGFloat {
            MenuBarImage.make(symbol: symbol, segments: [], widths: widths, at: t0 + s).size.width
        }
        let bolt = width("battery.100percent.bolt", 0)
        #expect(bolt == tight(reading(), options, symbol: "battery.100percent.bolt"))
        #expect(width("battery.100percent", 1) == bolt)
        #expect(width("battery.100percent", 301) == tight(reading(), options, symbol: "battery.100percent"))
    }

    /// Turning decimals on is a new format, so its width does not inherit the old history.
    @Test func changingAnOptionStartsAfresh() {
        let widths = MenuBarWidths()
        func width(_ o: MenuBarOptions, _ w: Double, _ s: TimeInterval) -> CGFloat {
            MenuBarImage.make(symbol: "battery.75percent", segments: segments(reading(watts: w), o),
                              widths: widths, at: t0 + s).size.width
        }
        _ = width(MenuBarOptions(power: .systemLoad), 140, 0)
        let decimals = MenuBarOptions(power: .systemLoad, decimals: true)
        #expect(width(decimals, 6, 1) == tight(reading(watts: 6), decimals))
    }

    @Test func formatsDiffer() {
        let formats = Set([MenuBarOptions(power: .battery), MenuBarOptions(power: .battery, decimals: true),
                           MenuBarOptions(power: .input), MenuBarOptions(power: .input, decimals: true)]
            .map { segments(reading(), $0)[0].format })
        #expect(formats.count == 4)
    }

    // MARK: The text

    /// Beyond 99 h the gauge is not giving a useful estimate; it is left out like an unknown time.
    @Test func timeBeyondNinetyNineHoursIsLeftOut() {
        let options = MenuBarOptions(power: .none, showTime: true)
        #expect(segments(reading(minutes: 5999), options).map(\.text) == ["99:59"])
        #expect(segments(reading(minutes: 6000), options).isEmpty)
        #expect(segments(reading(minutes: 65534), options).isEmpty)
    }

    /// System load and input power cannot be negative.
    @Test func unsignedPowerNeverGoesNegative() {
        for power in [MenuBarPower.systemLoad, .input] {
            let r = MenuBarReading(percent: 50, batteryW: 0, systemLoadW: -123, inputW: -123, minutesLeft: nil)
            #expect(MenuBarText.text(r, MenuBarOptions(power: power), locale: english) == "0 W")
        }
    }

    @Test func unknownTimeIsLeftOut() {
        let options = MenuBarOptions(showTime: true)
        #expect(segments(reading(minutes: nil), options).map(\.text) == ["-6 W"])
    }

    @Test func textMatchesTheSegments() {
        let options = MenuBarOptions(showPercent: true, power: .battery, decimals: true, showTime: true)
        let r = reading(watts: 45.26, percent: 82, minutes: 80)
        #expect(segments(r, options).map(\.text) == ["82%", "+45.3 W", "1:20"])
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
