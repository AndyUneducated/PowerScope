import AppKit
import Charts
import SwiftUI

/// The menu bar panel: Power, Battery and Cooling sections, a 30-minute chart of
/// system load and chip temperature, then Open PowerScope / Quit.
struct MenuBarPanel: View {
    @Environment(BatteryMonitor.self) private var monitor
    @Environment(FanController.self) private var fans
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.openWindow) private var openWindow
    @State private var isVisible = false
    @AppStorage(SettingsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.systemDefault()
    /// What the panel shows while closed, so it reads nothing live from the monitor.
    @State private var frozen = BatterySnapshot()
    @State private var frozenThermal = ThermalSnapshot()
    /// Debug preview only: stay live even when the window reports itself hidden (a screen
    /// that is asleep reports every window as occluded).
    var alwaysLive = false

    var body: some View {
        let live = isVisible || alwaysLive
        // Reading monitor values only while visible keeps the closed panel from
        // re-rendering every second.
        let s = live ? monitor.snapshot : frozen
        let t = live ? monitor.thermal : frozenThermal
        VStack(alignment: .leading, spacing: 10) {
            PanelPowerSection(snapshot: s)
            if s.hasBattery {
                PanelBatterySection(snapshot: s, unit: temperatureUnit)
            }
            PanelCoolingSection(thermal: t, chipBefore: live ? chipFiveMinutesAgo(s.date) : nil,
                                isVisible: live, unit: temperatureUnit, openCooling: openCooling)

            // History (and so this chart) is recorded only on Macs with a battery.
            if s.hasBattery {
                Group {
                    if live {
                        LoadAndChipChart()
                    } else {
                        Color.clear
                    }
                }
                .frame(height: 88)
            }

            Divider()
            HStack {
                Button("Open PowerScope") { openMain() }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .controlSize(.large)
        }
        .padding(14)
        .frame(width: 360)
        .background(WindowVisibilityReader(isVisible: $isVisible))
        .onChange(of: live, initial: true) { _, visible in
            // Chip and fans every second while the panel is open (every 5 s otherwise).
            monitor.setShowsLiveThermal(visible, .panel)
            // The helper may have been removed, replaced or restarted since the last look.
            if visible { fans.refresh() }
            if !visible {
                frozen = monitor.snapshot
                frozenThermal = monitor.thermal
            }
        }
    }

    private func openMain() {
        openWindow(id: "main")
        NSApp.activate()
    }

    private func openCooling() {
        navigation.page = .cooling
        openMain()
    }

    /// The stored chip temperature from about five minutes ago, for the change caption.
    private func chipFiveMinutesAgo(_ now: Date) -> Double? {
        monitor.points(since: now.addingTimeInterval(-360))
            .first { $0.date <= now.addingTimeInterval(-240) && $0.chipTemperature != nil }?
            .chipTemperature
    }
}

// MARK: - Sections

/// A titled block of the panel.
private struct PanelSection<Accessory: View, Content: View>: View {
    let title: String
    let color: Color
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title.uppercased())
                    .font(.caption.weight(.semibold))
                    .tracking(0.5)
                    .foregroundStyle(color)
                Spacer(minLength: 8)
                accessory
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            content
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

/// A large figure with a smaller caption after it on the same baseline.
private struct PanelFigure: View {
    let value: String
    var caption: String?
    var color: Color = .primary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(value)
                .font(.system(size: 26, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(color)
            if let caption {
                Text(caption)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}

private struct PanelPowerSection: View {
    let snapshot: BatterySnapshot

    var body: some View {
        let s = snapshot
        let budget = PowerBudget(s)
        PanelSection(title: "Power", color: Palette.system) {
            if let contract = s.pd.contract {
                Text(PanelText.contract(voltage: contract.voltage, current: contract.displayCurrent,
                                        isLimit: contract.current == nil))
            } else if s.externalConnected {
                Text(s.adapter?.watts.map { "\($0) W adapter" } ?? "Connected to power")
            } else {
                Text("On battery")
            }
        } content: {
            PanelFigure(value: Format.number(s.systemLoadW.map { max($0, 0) }, digits: 0, unit: "W"),
                        caption: budget.map { "of \(Format.number($0.budget, digits: 0, unit: "W"))" } ?? "system load")
            if let budget {
                budgetBar(budget)
                budgetLegend(budget)
            }
        }
    }

    /// What the bar's parts are, in the Charging page's names and colors; parts at 0 W are left out.
    private func budgetLegend(_ b: PowerBudget) -> some View {
        HStack(spacing: 12) {
            ForEach(PanelText.budgetLegend(system: b.system, battery: b.battery), id: \.text) { item in
                HStack(spacing: 5) {
                    Circle().fill(item.part == .mac ? Palette.system : Palette.battery).frame(width: 7, height: 7)
                    Text(item.text).monospacedDigit()
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    /// The charger's budget: the Mac's share, then the battery's, the rest empty.
    private func budgetBar(_ b: PowerBudget) -> some View {
        GeometryReader { geo in
            let scale = geo.size.width / max(b.budget, b.used, 1)
            HStack(spacing: 1) {
                Rectangle().fill(Palette.system.gradient).frame(width: max(0, b.system * scale))
                Rectangle().fill(Palette.battery.gradient).frame(width: max(0, b.battery * scale))
                Spacer(minLength: 0)
            }
            .frame(width: geo.size.width, alignment: .leading)
            .background(Color.primary.opacity(0.08))
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(b.assist > 0 ? Tone.attention.color : .clear, lineWidth: 1.5))
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel("Charger \(PowerBudgetBar.w(b.used)) of \(PowerBudgetBar.w(b.budget)) used")
    }
}

private struct PanelBatterySection: View {
    let snapshot: BatterySnapshot
    let unit: TemperatureUnit

    var body: some View {
        let s = snapshot
        PanelSection(title: "Battery", color: Palette.battery) {
            Text("Health \(Format.percent(s.healthPercent)) · \(Format.int(s.cycleCount)) cycles")
        } content: {
            PanelFigure(value: "\(s.percent) %", caption: caption(s))
            if let time = s.remainingMinutes {
                Text(s.mode.isCharging ? "\(Format.minutes(time)) until full" : "\(Format.minutes(time)) remaining")
                    .font(.caption).foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                Capsule().fill(Color.primary.opacity(0.08))
                    .overlay(alignment: .leading) {
                        Capsule().fill(s.levelColor)
                            .frame(width: geo.size.width * min(max(Double(s.percent) / 100, 0), 1))
                    }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
        }
    }

    private func caption(_ s: BatterySnapshot) -> String {
        let state = PanelText.batteryState(s.mode)
        guard let celsius = s.temperature else { return state }
        return "\(state) · \(Format.temperature(celsius, digits: 1, unit: unit))"
    }
}

private struct PanelCoolingSection: View {
    @Environment(FanController.self) private var fans
    let thermal: ThermalSnapshot
    let chipBefore: Double?
    let isVisible: Bool
    let unit: TemperatureUnit
    let openCooling: () -> Void

    var body: some View {
        let t = thermal
        // On a Mac without a sensor table the hottest sensor stands in, labelled as such; no
        // history of it is stored, so there is no five-minute change to show.
        let chip = FanUI.chipFigure(t)
        // Taken from the readings this view was given, not from the monitor: the closed panel
        // must not be redrawn with every thermal reading.
        let availability = fans.availability(hasFans: !t.fans.isEmpty)
        PanelSection(title: "Cooling", color: Palette.other) {
            if !t.fans.isEmpty {
                Text(t.fans.map { Format.number($0.actual, digits: 0) }.joined(separator: " · ") + " rpm")
            }
        } content: {
            PanelFigure(value: Format.temperature(chip.celsius, digits: 0, unit: unit),
                        caption: PanelText.chipCaption(now: chip.celsius, before: chip.isHottest ? nil : chipBefore,
                                                       unit: unit, hottest: chip.isHottest),
                        color: chip.level.tone.foreground)
            // Back to Auto stays one click away while a mode runs, even if the fan readings drop out.
            if FanUI.showsControls(mode: fans.mode, availability: availability, hasFanReadings: !t.fans.isEmpty) {
                controls(availability)
            }
        }
    }

    @ViewBuilder private func controls(_ availability: FanController.Availability) -> some View {
        if fans.anotherAppIsControlling(thermal.fans, now: .now) {
            Label("Another app is controlling the fans.", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(Tone.attention.foreground)
        }
        let canAct = availability == .installed
        // "Set speed…" leads to the Manual slider, which a Mac without a chip reading cannot use.
        let offersManual = FanUI.offersManual(hasChipReading: FanUI.modelHasChipReading, mode: fans.mode)
        switch FanUI.panelControls(mode: fans.mode, availability: availability) {
        case .unsupported:
            Text(FanController.unsupportedMessage)
                .font(.caption).foregroundStyle(.secondary)
        case .quickBoost:
            if let reason = fans.lastRevertReason {
                Text("Returned to Automatic: \(FanController.revertText(reason, unit: unit))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                panelButton("Max fans 10 min") { canAct ? fans.boost(minutes: 10) : openCooling() }
                    .fixedSize()
                panelButton("30 min") { canAct ? fans.boost(minutes: 30) : openCooling() }
                if offersManual {
                    panelButton("Set speed…", action: openCooling)
                        .fixedSize()
                }
            }
            .disabled(fans.isBusy)
            if !offersManual, canAct {
                manualUnavailable
            }
        case .running:
            banner
            let showsExtend = FanUI.showsExtend(mode: fans.mode)
            if showsExtend || offersManual {
                HStack(spacing: 6) {
                    if showsExtend {
                        panelButton("+10 min") { fans.extend(minutes: 10) }
                            .disabled(!fans.canExtend || fans.isBusy)
                    }
                    if offersManual {
                        panelButton("Set speed…", action: openCooling)
                    }
                }
            }
            if !offersManual {
                manualUnavailable
            }
        }
        // In Unsupported the line above already says it.
        if let message = FanUI.extraMessage(fans.message) {
            Text(message).font(.caption).foregroundStyle(Tone.critical.foreground)
        }
    }

    private var manualUnavailable: some View {
        Text(FanUI.manualUnavailableText)
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// What the fans are doing and the time left; ticks every second only while the panel shows.
    private var banner: some View {
        HStack(spacing: 10) {
            if isVisible {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    bannerText(at: context.date)
                }
            } else {
                bannerText(at: .now)
            }
            Button("Back to Auto") { fans.setAutomatic() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.14)))
    }

    private func bannerText(at now: Date) -> some View {
        let lines = PanelText.fanBanner(MenuBarFan(mode: fans.mode, remaining: fans.remaining(now: now)))
        return VStack(alignment: .leading, spacing: 2) {
            Text(lines.headline).font(.callout)
            (Text(lines.timeLeft).font(.body.weight(.semibold)) + Text(lines.tail).font(.callout))
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func panelButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).lineLimit(1).frame(maxWidth: .infinity)
        }
        .controlSize(.large)
    }
}

// MARK: - Chart

/// System load and chip temperature over the last 30 minutes, each on its own scale (the
/// panel has no room for two axes); the caption says which line is which.
private struct LoadAndChipChart: View {
    @Environment(BatteryMonitor.self) private var monitor

    var body: some View {
        let end = monitor.snapshot.date
        let start = end.addingTimeInterval(-HistoryRange.halfHour.seconds)
        let raw = monitor.points(since: start)
        let load = ChartData.points(from: raw, metric: .power, start: start, end: end, maxBuckets: 120)
            .filter { $0.series == "System load" }
        let chip = ChartData.points(from: raw, metric: .chipTemperature, start: start, end: end, maxBuckets: 120)
        let loadLine = PanelText.normalized(load.map(\.value), floor: 0)
        let chipLine = PanelText.normalized(chip.map(\.value), floor: nil)
        // Models without a chip reading (not in `SensorTable`) store no chip history, so
        // there is no dashed line and the caption and label must not promise one.
        let hasChipLine = !chip.isEmpty

        VStack(alignment: .leading, spacing: 4) {
            Text(PanelText.chartCaption(hasChipLine: hasChipLine))
                .font(.caption).foregroundStyle(.secondary)
            if load.isEmpty && chip.isEmpty {
                Text("No history yet").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                chart(load: Array(zip(load, loadLine)), chip: Array(zip(chip, chipLine)), start: start, end: end)
                    .accessibilityLabel(PanelText.chartAccessibilityLabel(hasChipLine: hasChipLine))
            }
        }
    }

    private func chart(load: [(ChartPoint, Double)], chip: [(ChartPoint, Double)], start: Date, end: Date) -> some View {
            Chart {
                ForEach(load, id: \.0.id) { p, y in
                    LineMark(x: .value("Time", p.date), y: .value("Level", y),
                             series: .value("Series", "load#\(p.segment)"))
                        .foregroundStyle(Palette.system)
                        .lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round))
                        .interpolationMethod(.monotone)
                }
                ForEach(chip, id: \.0.id) { p, y in
                    LineMark(x: .value("Time", p.date), y: .value("Level", y),
                             series: .value("Series", "chip#\(p.segment)"))
                        .foregroundStyle(Palette.other)
                        .lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: [4, 3]))
                        .interpolationMethod(.monotone)
                }
            }
            .chartXScale(domain: start...end)
            .chartYScale(domain: 0...1)
            .chartYAxis(.hidden)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) {
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.hour().minute())
                }
            }
            .chartLegend(.hidden)
    }
}

// MARK: - Text

/// The panel's wording, kept apart from the views so it can be tested.
nonisolated enum PanelText {
    /// "28 V · 5 A contract"; "≤" when only the source's limit is known.
    static func contract(voltage mV: Int, current mA: Int?, isLimit: Bool, locale: Locale = .current) -> String {
        let volts = Format.number(Double(mV) / 1000, digits: digits(Double(mV) / 1000), unit: "V", locale: locale)
        guard let mA else { return "\(volts) contract" }
        let amps = Double(mA) / 1000
        return "\(volts) · \(isLimit ? "≤ " : "")\(Format.number(amps, digits: digits(amps), unit: "A", locale: locale)) contract"
    }

    /// Whole numbers without decimals, else as many as needed up to two.
    private static func digits(_ value: Double) -> Int {
        if (value * 1).rounded() == value { return 0 }
        if (value * 10).rounded() == value * 10 { return 1 }
        return 2
    }

    /// "Mac 45.2 W · Battery 15.0 W" as items: the budget bar's coloured parts, with the
    /// Charging page's names and its rounding. A part that rounds to 0 W is left out.
    static func budgetLegend(system: Double, battery: Double, locale: Locale = .current) -> [(part: PowerBudget.Part, text: String)] {
        func w(_ watts: Double) -> String { Format.number(watts, digits: watts >= 100 ? 0 : 1, unit: "W", locale: locale) }
        var items: [(part: PowerBudget.Part, text: String)] = []
        if system >= 0.05 { items.append((.mac, "Mac \(w(system))")) }
        if battery >= 0.05 { items.append((.battery, "Battery \(w(battery))")) }
        return items
    }

    /// The chart's caption: it names the dashed line only when there is one.
    static func chartCaption(hasChipLine: Bool) -> String {
        hasChipLine ? "Last 30 minutes · solid: load · dashed: chip temperature" : "Last 30 minutes · system load"
    }

    static func chartAccessibilityLabel(hasChipLine: Bool) -> String {
        hasChipLine ? "System load and chip temperature over the last 30 minutes"
                    : "System load over the last 30 minutes"
    }

    /// Short state for the battery figure's caption.
    static func batteryState(_ mode: ChargeMode) -> String {
        switch mode {
        case .noBattery: "no battery"
        case .onBattery: "on battery"
        case .supplementing: "battery assisting"
        case .veryFastCharging: "very fast charging"
        case .fastCharging: "fast charging"
        case .charging: "charging"
        case .slowCharging: "slow charging"
        case .pluggedNotCharging: "not charging"
        case .full: "full"
        }
    }

    /// "chip · down 7 °C": the change since about five minutes ago, in whole degrees of `unit`.
    /// "chip (hottest)" when the hottest sensor stands in for the chip average.
    static func chipCaption(now: Double?, before: Double?, unit: TemperatureUnit, hottest: Bool = false,
                            locale: Locale = .current) -> String {
        if hottest { return "chip (hottest)" }
        guard let now, let before else { return "chip" }
        let delta = (unit.convert(now) - unit.convert(before)).rounded()
        if delta == 0 { return "chip · steady" }
        let amount = Format.number(abs(delta), digits: 0, unit: unit.symbol, locale: locale)
        return "chip · \(delta < 0 ? "down" : "up") \(amount)"
    }

    struct Banner: Equatable {
        var headline: String
        var timeLeft: String
        var tail: String
    }

    /// "Fans at full speed / 8:42 left, then Automatic"; "Fans at 60 % / 52:10 left, then Automatic".
    static func fanBanner(_ fan: MenuBarFan?, locale: Locale = .current) -> Banner {
        let headline: String
        let seconds: Int
        switch fan {
        case let .boost(s)?:
            headline = "Fans at full speed"; seconds = s
        case let .manual(percent, s)?:
            headline = "Fans at \(Format.number(Double(percent), digits: 0, unit: "%", locale: locale))"; seconds = s
        case nil:
            headline = "Fans returning to Automatic"; seconds = 0
        }
        let s = max(0, seconds)
        return Banner(headline: headline, timeLeft: "\(s / 60):" + String(format: "%02d", s % 60) + " left",
                      tail: ", then Automatic")
    }

    /// Scales values into 0...1 for a line drawn on its own scale. `floor` pins the bottom
    /// (0 W for load); otherwise the range is the values' own, padded so a flat line sits mid-height.
    static func normalized(_ values: [Double], floor: Double?) -> [Double] {
        guard let lo = values.min(), let hi = values.max() else { return [] }
        let bottom = floor.map { Swift.min($0, lo) } ?? lo - 2
        let top = Swift.max(hi + (floor == nil ? 2 : 0), bottom + 1)
        // A little headroom so the highest point is not drawn on the edge.
        let span = (top - bottom) * 1.08
        return values.map { ($0 - bottom) / span }
    }
}
