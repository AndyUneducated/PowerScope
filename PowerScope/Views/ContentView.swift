import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case overview, charging, cooling, history, battery, raw, settings
    var id: Self { self }

    /// The pages listed at the top of the sidebar; Settings sits apart at the bottom.
    static let dataPages: [Page] = [.overview, .charging, .cooling, .history, .battery, .raw]

    var title: String {
        switch self {
        case .overview: "Overview"
        case .charging: "Charging"
        case .cooling: "Cooling"
        case .history: "History"
        case .battery: "Battery Health"
        case .raw: "Raw Data"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.67percent"
        case .charging: "bolt.fill"
        case .cooling: "fan"
        case .history: "chart.xyaxis.line"
        case .battery: "heart.text.square"
        case .raw: "list.bullet.rectangle"
        case .settings: "gearshape"
        }
    }
}

/// The two lists on the Raw Data page.
enum RawSection: String, CaseIterable, Identifiable {
    case battery = "Battery keys"
    case temperature = "Temperature sensors"
    var id: Self { self }
}

/// Which page the main window shows. Shared so the Settings command (⌘,) can switch to the
/// Settings page from outside the window.
@Observable
final class AppNavigation {
    /// `-page charging` on the command line opens a specific page.
    var page: Page? = Page(rawValue: UserDefaults.standard.string(forKey: "page") ?? "") ?? .overview
    /// The Raw Data list to open first. Raw Data takes it on appearing and resets it, so
    /// only a link that sets it (Cooling's "All sensors") changes the default.
    var rawSection: RawSection = .battery

    /// Opens Raw Data on the temperature sensors.
    func showTemperatureSensors() {
        rawSection = .temperature
        page = .raw
    }
}

struct ContentView: View {
    @Environment(AppNavigation.self) private var navigation
    /// SwiftUI keeps this view alive after the window closes; pages are only built
    /// (and only observe live data) while the window is actually visible.
    @State private var isVisible = true

    var body: some View {
        @Bindable var navigation = navigation
        let page = navigation.page
        NavigationSplitView {
            List(Page.dataPages, selection: $navigation.page) { page in
                Label(page.title, systemImage: page.symbol).tag(page)
            }
            .safeAreaInset(edge: .bottom) {
                SidebarSettingsRow(isSelected: page == .settings) { navigation.page = .settings }
            }
            .navigationSplitViewColumnWidth(min: 150, ideal: 170, max: 220)
        } detail: {
            Group {
                // Settings reads no live data, and its state (a login item hint, an open
                // dialog) must survive the window being covered by System Settings.
                if isVisible || page == .settings {
                    switch page ?? .overview {
                    case .overview: OverviewPage()
                    case .charging: ChargingPage()
                    case .cooling: CoolingPage()
                    case .history: HistoryPage()
                    case .battery: BatteryPage()
                    case .raw: RawDataPage()
                    case .settings: SettingsView()
                    }
                } else {
                    Color.clear
                }
            }
            .navigationTitle((page ?? .overview).title)
        }
        .background(WindowVisibilityReader(isVisible: $isVisible))
    }
}

/// Settings at the bottom of the sidebar, apart from the data pages.
private struct SidebarSettingsRow: View {
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                Text(Page.settings.title)
            } icon: {
                Image(systemName: Page.settings.symbol).foregroundStyle(.tint)   // like the list's icons
            }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? Color.primary.opacity(0.1) : .clear))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }
}

// MARK: - Overview

struct OverviewPage: View {
    @Environment(BatteryMonitor.self) private var monitor
    @AppStorage(SettingsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.systemDefault()
    @State private var metric: HistoryMetric = .power

    private var metricPicker: some View {
        Picker("Metric", selection: $metric) {
            ForEach(monitor.availableMetrics) { Text($0.title).tag($0) }
        }
        .labelsHidden()
    }

    private func headline(_ s: BatterySnapshot) -> String {
        switch s.mode {
        case .veryFastCharging, .fastCharging, .charging, .slowCharging:
            s.timeToFull.map { "\(Format.minutes($0)) until full" } ?? "Charging"
        case .onBattery, .supplementing:
            s.timeToEmpty.map { "\(Format.minutes($0)) remaining" } ?? "Estimating time remaining…"
        // The badge already says the state; the headline says what powers the Mac.
        case .full: "Running on adapter power"
        case .pluggedNotCharging: "Charging paused"
        case .noBattery: "No battery"
        }
    }

    /// What the budget bar does not already show: on battery the system load, on a charger
    /// the contract voltage. Nil when there is nothing to add.
    private func subline(_ s: BatterySnapshot) -> String? {
        guard s.externalConnected else {
            return "Battery \(Format.signed(s.batteryPowerW, digits: 1, unit: "W")) · system \(Format.number(s.systemLoadW, digits: 1, unit: "W"))"
        }
        guard PowerBudget(s) != nil else {
            return "Battery " + Format.signed(s.batteryPowerW, digits: 1, unit: "W")
        }
        return s.pd.contract.map {
            "USB-C PD contract \(Format.number(Double($0.voltage) / 1000, digits: $0.voltage % 1000 == 0 ? 0 : 2)) V"
        }
    }

    private func temperatureCaption(_ s: BatterySnapshot) -> String {
        guard let life = s.lifetime, let lo = life.minTemperature, let hi = life.maxTemperature else { return "Current" }
        return "Lifetime \(Format.number(temperatureUnit.convert(Double(lo)), digits: 0))–\(Format.temperature(Double(hi), digits: 0, unit: temperatureUnit))"
    }

    private func worst(_ a: ReadingLevel, _ b: ReadingLevel) -> ReadingLevel {
        [a, b].contains(.critical) ? .critical : [a, b].contains(.attention) ? .attention : .normal
    }

    var body: some View {
        let s = monitor.snapshot
        PageScroll {
            Card {
                HStack(alignment: .center, spacing: 28) {
                    BatteryRing(snapshot: s, lineWidth: 14, fontSize: 38)
                        .frame(width: 164, height: 164)
                    VStack(alignment: .leading, spacing: 10) {
                        StatusBadge(snapshot: s)
                        Text(headline(s))
                            .font(.system(size: 28, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        if let line = subline(s) {
                            Text(line)
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if let budget = PowerBudget(s) {
                            PowerBudgetBar(budget: budget, compact: true)
                                .frame(maxWidth: 460)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                SummaryCard(title: "Charge", symbol: "battery.75percent",
                            value: Format.int(s.remainingCapacity), unit: "mAh",
                            caption: s.fullChargeCapacity.map { "of \($0) mAh when full" } ?? "",
                            progress: Double(s.percent) / 100, tone: .neutral,
                            progressTint: s.levelColor)
                SummaryCard(title: "Health", symbol: "heart",
                            value: Format.number(s.healthPercent, digits: 1), unit: "%",
                            caption: [s.cycleCount.map { c in "\(c)" + (s.designCycleCount.map { " of \($0)" } ?? "") + " cycles" },
                                      "Status: \(s.healthStatusText)"].compactMap { $0 }.joined(separator: " · "),
                            progress: (s.healthPercent ?? 0) / 100,
                            tone: worst(ReadingLevel.health(s.healthPercent), .cycles(s.cycleCount, design: s.designCycleCount)).tone)
                SummaryCard(title: "Battery temperature", symbol: "thermometer.medium",
                            value: Format.number(s.temperature.map(temperatureUnit.convert), digits: 1), unit: temperatureUnit.symbol,
                            caption: temperatureCaption(s),
                            // 0–50 °C scale; amber from 40 °C, red from 45 °C.
                            progress: (s.temperature ?? 0) / 50,
                            tone: ReadingLevel.temperature(s.temperature).tone)
            }

            Card(title: "Last Hour", symbol: "chart.xyaxis.line") {
                let metrics = monitor.availableMetrics
                if !metrics.isEmpty {
                    // Segmented when there is room; a menu when the window is too narrow.
                    ViewThatFits(in: .horizontal) {
                        metricPicker.pickerStyle(.segmented).fixedSize()
                        metricPicker.pickerStyle(.menu).fixedSize()
                    }
                }
                // Without a battery the chart explains why it is empty.
                HistoryChart(metric: metrics.contains(metric) ? metric : metrics.first ?? .power, range: .hour)
                    .frame(height: 230)
            }
        }
    }
}

// MARK: - History

struct HistoryPage: View {
    @Environment(BatteryMonitor.self) private var monitor
    @AppStorage(SettingsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.systemDefault()
    @State private var range: HistoryRange = .hour

    private var rangePicker: some View {
        Picker("Time range", selection: $range) {
            ForEach(HistoryRange.allCases) { Text($0.title).tag($0) }
        }
        .labelsHidden()
    }

    var body: some View {
        PageScroll {
            HStack(spacing: 12) {
                // Segmented when there is room; a menu when the window is too narrow.
                ViewThatFits(in: .horizontal) {
                    rangePicker.pickerStyle(.segmented).fixedSize()
                    rangePicker.pickerStyle(.menu).fixedSize()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Menu {
                    Button("History…") { monitor.exportHistory() }
                    Button("PD events…") { monitor.exportEvents() }
                } label: {
                    Label("Export CSV", systemImage: "square.and.arrow.up")
                }
                .fixedSize()
            }
            let metrics = monitor.availableMetrics
            Text(footer(metrics))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if metrics.isEmpty {
                let message = HistoryEmptyState.noBattery
                Card {
                    ContentUnavailableView(message.title, systemImage: "chart.xyaxis.line",
                                           description: Text(message.detail))
                }
            }
            ForEach(metrics) { metric in
                Card(title: metric.title + " (\(metric.unit))", symbol: symbol(metric)) {
                    HistoryChart(metric: metric, range: range)
                        .frame(height: metric == .power || metric == .inputVoltage ? 240 : 170)
                }
            }
            Text("Shaded bars show the minimum–maximum range inside each window; lines are averages.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Database: \(BatteryMonitor.storeURL.path(percentEncoded: false))")
                .font(.caption2).foregroundStyle(.tertiary).textSelection(.enabled)
        }
    }

    /// How the readings behind the charts are taken; chip temperature and fans have their own
    /// cadence (every second only while shown live).
    private func footer(_ metrics: [HistoryMetric]) -> String {
        let thermal = metrics.contains(.chipTemperature) || metrics.contains(.fanSpeed)
        return "Battery and power read every 1 s"
            + (thermal ? ", chip temperature and fans every 1–5 s" : "")
            + " · stored per 5 s (avg, min, max) · kept 7 days · \(monitor.history.count) windows"
    }

    private func symbol(_ m: HistoryMetric) -> String {
        switch m {
        case .power: "bolt"
        case .current: "arrow.left.arrow.right"
        case .voltage: "bolt.horizontal"
        case .inputVoltage: "powerplug"
        case .percent: "battery.75percent"
        case .temperature: "thermometer.medium"
        case .chipTemperature: "cpu"
        case .fanSpeed: "fan"
        }
    }
}

// MARK: - Battery

struct BatteryPage: View {
    @Environment(BatteryMonitor.self) private var monitor
    @AppStorage(SettingsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.systemDefault()

    var body: some View {
        let s = monitor.snapshot
        PageScroll {
            Card(title: "Health", symbol: "heart.fill") {
                HStack(alignment: .center, spacing: 24) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Format.percent(s.healthPercent))
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        Text("Full charge ÷ design capacity").font(.caption).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: min((s.healthPercent ?? 0) / 100, 1))
                            .tint(ReadingLevel.health(s.healthPercent).tone.color)
                        HStack {
                            Text("Status: \(s.healthStatusText)")
                            if let c = s.healthCondition { Text("· \(c)") }
                            Spacer()
                            Text("Nominal health \(Format.percent(s.nominalHealthPercent))")
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Divider()
                InfoGrid(rows: [
                    ("Design capacity", Format.int(s.designCapacity, unit: "mAh")),
                    ("Full charge capacity (FCC)", Format.int(s.fullChargeCapacity, unit: "mAh")),
                    ("Nominal charge capacity (NCC)", Format.int(s.nominalChargeCapacity, unit: "mAh")),
                    ("Remaining capacity", Format.int(s.remainingCapacity, unit: "mAh")),
                    ("Cycle count", Format.int(s.cycleCount)),
                    ("Design cycle count", Format.int(s.designCycleCount)),
                    ("Lowest charge today", Format.int(s.dailyMinSoc, unit: "%")),
                    ("Highest charge today", Format.int(s.dailyMaxSoc, unit: "%")),
                ])
            }

            HStack(alignment: .top, spacing: 16) {
                Card(title: "Battery temperature", symbol: "thermometer.medium") {
                    VStack(spacing: 0) {
                        InfoRow(label: "Current", value: Format.temperature(s.temperature, digits: 2, unit: temperatureUnit))
                        InfoRow(label: "Virtual", value: Format.temperature(s.virtualTemperature, digits: 2, unit: temperatureUnit))
                        InfoRow(label: "Lifetime max", value: Format.temperature(s.lifetime?.maxTemperature.map(Double.init), digits: 0, unit: temperatureUnit))
                        InfoRow(label: "Lifetime min", value: Format.temperature(s.lifetime?.minTemperature.map(Double.init), digits: 0, unit: temperatureUnit))
                        InfoRow(label: "Lifetime average", value: Format.temperature(s.lifetime?.averageTemperature, unit: temperatureUnit))
                    }
                }
                Card(title: "Cells", symbol: "square.stack.3d.up") {
                    VStack(spacing: 0) {
                        ForEach(s.cells) { cell in
                            InfoRow(label: "Cell group \(cell.id + 1)",
                                    value: "\(Format.number(cell.voltage.map { Double($0) / 1000 }, digits: 3, unit: "V"))"
                                        + (cell.qmax.map { " · Qmax \($0) mAh" } ?? ""))
                        }
                        let volts = s.cells.compactMap(\.voltage)
                        if let lo = volts.min(), let hi = volts.max() {
                            InfoRow(label: "Voltage spread", value: "\(hi - lo) mV",
                                    valueColor: hi - lo > 50 ? Tone.attention.color : .primary)
                        }
                        if s.cells.isEmpty {
                            Text("No cell data available").foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Card(title: "Battery Info", symbol: "info.circle") {
                InfoGrid(rows: [
                    ("Serial number", s.serial ?? "—"),
                    ("Gauge chip", s.deviceName ?? "—"),
                    ("Cell vendor", s.mfgStrings.last ?? "—"),
                    ("Manufacturer data", s.mfgStrings.isEmpty ? "—" : s.mfgStrings.joined(separator: " / ")),
                    ("Manufacture date code", s.manufactureCode ?? "—"),
                    ("Chemistry ID", Format.int(s.chemID)),
                    ("Gauge firmware", Format.hex(s.gaugeFirmware)),
                    ("Total operating time", Format.int(s.lifetime?.operatingTime, unit: "h")),
                    ("Lifetime max charge current", Format.number(s.lifetime?.maxChargeCurrent.map { Double($0) / 1000 }, digits: 2, unit: "A")),
                    ("Lifetime max discharge current", Format.number(s.lifetime?.maxDischargeCurrent.map { Double(abs($0)) / 1000 }, digits: 2, unit: "A")),
                    ("Lifetime max pack voltage", Format.number(s.lifetime?.maxPackVoltage.map { Double($0) / 1000 }, digits: 3, unit: "V")),
                    ("Lifetime min pack voltage", Format.number(s.lifetime?.minPackVoltage.map { Double($0) / 1000 }, digits: 3, unit: "V")),
                ])
            }
        }
    }
}

// MARK: - Raw data

struct RawRow: Identifiable {
    let key: String
    let value: String
    var id: String { key }
}

struct RawDataPage: View {
    @Environment(BatteryMonitor.self) private var monitor
    @Environment(AppNavigation.self) private var navigation
    @AppStorage(SettingsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.systemDefault()
    @State private var query = ""
    @State private var section: RawSection = .battery

    private func matches(_ strings: String...) -> Bool {
        query.isEmpty || strings.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    private func kindName(_ kind: SensorKind) -> String {
        switch kind {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .battery: "Battery"
        case .other: "Other"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Data", selection: $section) {
                ForEach(RawSection.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            .padding(10)
            switch section {
            case .battery: batteryTable
            case .temperature: sensorTable
            }
        }
        .searchable(text: $query, prompt: "Search keys or values")
        .onAppear {
            section = navigation.rawSection
            navigation.rawSection = .battery
            monitor.includeRawData = true; monitor.includeThermalSensors = true
        }
        .onDisappear { monitor.includeRawData = false; monitor.includeThermalSensors = false }
    }

    private var batteryTable: some View {
        let rows = monitor.snapshot.raw
            .filter { matches($0.key, $0.value) }
            .map { RawRow(key: $0.key, value: $0.value) }
        return Table(rows) {
            TableColumn("Key (IOKit AppleSmartBattery)") { Text($0.key).textSelection(.enabled) }
                .width(min: 220, ideal: 340)
            TableColumn("Value") { Text($0.value).monospacedDigit().textSelection(.enabled) }
        }
    }

    private var sensorTable: some View {
        let rows = monitor.thermal.sensors
            .filter { matches($0.key, kindName($0.kind), Format.temperature($0.value, digits: 1, unit: temperatureUnit)) }
            .map { SensorRow(key: $0.key, kind: kindName($0.kind), value: Format.temperature($0.value, digits: 1, unit: temperatureUnit)) }
        return Table(rows) {
            TableColumn("Key (SMC)") { Text($0.key).textSelection(.enabled) }
                .width(min: 120, ideal: 200)
            TableColumn("Kind") { Text($0.kind) }
                .width(min: 70, ideal: 90)
            TableColumn("Value") { Text($0.value).monospacedDigit().textSelection(.enabled) }
        }
        .overlay {
            if monitor.thermal.sensors.isEmpty { Text("No temperature sensors read yet").foregroundStyle(.secondary) }
        }
    }
}

struct SensorRow: Identifiable {
    let key: String
    let kind: String
    let value: String
    var id: String { key }
}
