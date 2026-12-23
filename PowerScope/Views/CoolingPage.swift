import SwiftUI

/// Temperatures and fans; `controls` is where fan control goes inside the Fans card.
struct CoolingPage<Controls: View>: View {
    @Environment(BatteryMonitor.self) private var monitor
    @Environment(AppNavigation.self) private var navigation
    @Environment(FanController.self) private var fans
    @AppStorage(SettingsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.systemDefault()
    @ViewBuilder var controls: Controls

    private func temp(_ celsius: Double?, digits: Int = 1) -> String {
        Format.temperature(celsius, digits: digits, unit: temperatureUnit)
    }

    private func batteryCaption(_ s: BatterySnapshot) -> String {
        guard let life = s.lifetime, let lo = life.minTemperature, let hi = life.maxTemperature else { return "Current" }
        return "Lifetime \(Format.number(temperatureUnit.convert(Double(lo)), digits: 0))–\(temp(Double(hi), digits: 0))"
    }

    private func range(_ values: [Double]) -> String {
        guard let lo = values.min(), let hi = values.max() else { return "—" }
        let low = Format.number(temperatureUnit.convert(lo), digits: 1)
        return lo == hi ? temp(lo) : "\(low)–\(temp(hi))"
    }

    var body: some View {
        let s = monitor.snapshot
        let t = monitor.thermal
        PageScroll {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                let chip = FanUI.chipFigure(t)
                if t.chipTemperature != nil {
                    SummaryCard(title: "Chip", symbol: "cpu",
                                value: Format.number(chip.celsius.map(temperatureUnit.convert), digits: 0), unit: temperatureUnit.symbol,
                                caption: "Hottest sensor \(temp(t.hottestTemperature))",
                                tone: chip.level.tone)
                } else {
                    SummaryCard(title: "Chip (hottest)", symbol: "cpu",
                                value: Format.number(chip.celsius.map(temperatureUnit.convert), digits: 0), unit: temperatureUnit.symbol,
                                caption: "Highest CPU/GPU sensor",
                                tone: chip.level.tone)
                }
                SummaryCard(title: "Battery temperature", symbol: "thermometer.medium",
                            value: Format.number(s.temperature.map(temperatureUnit.convert), digits: 1), unit: temperatureUnit.symbol,
                            caption: batteryCaption(s),
                            tone: ReadingLevel.temperature(s.temperature).tone)
                SummaryCard(title: "System load", symbol: "bolt.horizontal",
                            value: Format.number(s.systemLoadW, digits: 0), unit: "W",
                            caption: "Heat the fans have to move")
            }

            if !FanUI.showsControls(mode: fans.mode, availability: fans.availability, hasFanReadings: !t.fans.isEmpty) {
                Card(title: "Fans", symbol: "fan") {
                    Text("This Mac has no fans").foregroundStyle(.secondary)
                }
            } else {
                Card(title: "Fans", symbol: "fan") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 20)], spacing: 16) {
                        ForEach(t.fans, id: \.index) { fan in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(t.fans.count > 1 ? "Fan \(fan.index + 1)" : "Fan")
                                    Spacer()
                                    Text("\(Format.number(fan.actual, digits: 0)) rpm").fontWeight(.semibold)
                                }
                                .font(.callout.monospacedDigit())
                                ProgressView(value: min(max(fan.percent / 100, 0), 1))
                                Text("\(Format.number(fan.min, digits: 0)) to \(Format.number(fan.max, digits: 0)) rpm")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    controls
                }
            }

            HStack(alignment: .top, spacing: 16) {
                Card(title: "Sensors", symbol: "thermometer.variable") {
                    VStack(spacing: 0) {
                        if t.chipTemperature != nil {
                            InfoRow(label: "CPU cores, average", value: temp(t.cpuAverage))
                            InfoRow(label: "GPU, average", value: temp(t.gpuAverage))
                        }
                        InfoRow(label: "Hottest sensor", value: temp(t.hottestTemperature),
                                valueColor: ReadingLevel.hottestTemperature(t.hottestTemperature).tone.foreground)
                        InfoRow(label: "Battery, \(t.batteryTemperatures.count) sensor\(t.batteryTemperatures.count == 1 ? "" : "s")",
                                value: range(t.batteryTemperatures))
                    }
                    Button("All sensors") { navigation.showTemperatureSensors() }
                        .buttonStyle(.link)
                }
                // History is recorded only on Macs with a battery (it is stored with the
                // battery samples), so a desktop Mac would show empty charts forever. The same
                // goes for the chip chart on a model without a sensor table, where no chip
                // temperature is recorded.
                let chipHistory = FanUI.showsChipHistory(hasChipReading: FanUI.modelHasChipReading, hasBattery: s.hasBattery)
                if s.hasBattery, chipHistory || !t.fans.isEmpty {
                    Card(title: "Last hour", symbol: "chart.xyaxis.line") {
                        if chipHistory {
                            Text("Chip temperature").font(.caption).foregroundStyle(.secondary)
                            HistoryChart(metric: .chipTemperature, range: .hour, compact: true).frame(height: 110)
                        }
                        if !t.fans.isEmpty {
                            Text("Fan speed").font(.caption).foregroundStyle(.secondary)
                            HistoryChart(metric: .fanSpeed, range: .hour, compact: true).frame(height: 110)
                        }
                    }
                }
            }
        }
        // Chip and fans every second while this page shows (every 5 s otherwise).
        .onAppear { monitor.setShowsLiveThermal(true, .coolingPage) }
        .onDisappear { monitor.setShowsLiveThermal(false, .coolingPage) }
    }
}

extension CoolingPage where Controls == FanControls {
    init() { self.init { FanControls() } }
}

/// The fan control part of the Fans card: Automatic / Manual / Boost, or the button that
/// installs the helper.
struct FanControls: View {
    @Environment(FanController.self) private var fans
    @Environment(BatteryMonitor.self) private var monitor
    @AppStorage(SettingsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.systemDefault()
    /// The slider's value, sent when the drag ends; remembered for the next Manual.
    @AppStorage("fans.manualPercent") private var draft = 50.0

    private enum Segment: Hashable { case automatic, manual, boost }

    private var segment: Binding<Segment> {
        Binding {
            switch fans.mode {
            case .automatic: .automatic
            case .manual: .manual
            case .boost: .boost
            }
        } set: { new in
            switch new {
            case .automatic: fans.setAutomatic()
            case .manual: fans.setManual(percent: draft)
            case .boost: fans.boost(minutes: 10)
            }
        }
    }

    private var overheat: String { Format.temperature(FanSafety.overheatCelsius, digits: 0, unit: temperatureUnit) }

    var body: some View {
        let thermal = monitor.thermal
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            if fans.anotherAppIsControlling(thermal.fans, now: .now) {
                Label("Another app is controlling the fans.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Tone.attention.foreground)
            }
            // A running mode keeps its controls (and Back to Automatic) even if the fan
            // readings drop out, which would otherwise read as "no fans".
            switch fans.mode != .automatic ? .installed : fans.availability {
            case .noFans:
                EmptyView()
            case .checking:
                Text("Checking fan control…").font(.callout).foregroundStyle(.secondary)
            case .unsupported:
                Label(fans.canRemove ? FanController.unsupportedRemoveMessage : FanController.unsupportedMessage,
                      systemImage: "fan.slash")
                    .foregroundStyle(.secondary)
                if fans.canRemove {
                    Button("Remove fan control…") { Task { try? await fans.uninstall() } }
                        .disabled(fans.isBusy)
                }
            case .notInstalled, .needsUpdate:
                setup
            case .installed:
                controls(thermal)
            }
            if let busy = fans.busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(FanUI.busyText(busy)).foregroundStyle(.secondary)
                }
                .font(.callout)
            }
            // In Unsupported the label above already says it; other messages (a failed removal) still show.
            if let message = FanUI.extraMessage(fans.message) {
                Text(message).font(.callout).foregroundStyle(Tone.critical.foreground)
            }
        }
        .onAppear {
            if case let .manual(p) = fans.mode { draft = p }
            // The helper may have been removed, replaced or restarted since the last look.
            fans.refresh()
        }
        .onChange(of: fans.mode) { _, mode in
            if case let .manual(p) = mode { draft = p }
        }
    }

    @ViewBuilder private var setup: some View {
        let update = fans.availability == .needsUpdate
        let blocker = fans.installBlocker
        Text(update
             ? "The fan helper is not answering or needs to be updated before PowerScope can control the fans."
             : "Fan control needs a small helper that runs as root. macOS asks for an administrator password once.")
            .font(.callout).foregroundStyle(.secondary)
        if let blocker {
            Text(blocker).font(.callout)
        }
        Button(update ? "Update fan control…" : "Enable fan control…") {
            Task { try? await fans.install() }
        }
        .disabled(fans.isBusy || blocker != nil)
    }

    @ViewBuilder private func controls(_ thermal: ThermalSnapshot) -> some View {
        // Without a chip reading the helper refuses Manual by design, so it is not offered
        // (a disabled segment of a segmented picker stays clickable on macOS).
        let offersManual = FanUI.offersManual(hasChipReading: FanUI.modelHasChipReading, mode: fans.mode)
        VStack(alignment: .leading, spacing: 4) {
            Picker("Fan mode", selection: segment) {
                Text("Automatic").tag(Segment.automatic)
                if offersManual {
                    Text("Manual").tag(Segment.manual)
                }
                Text("Boost").tag(Segment.boost)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(fans.isBusy)
            if !offersManual {
                Text(FanUI.manualUnavailableText)
                    .font(.caption).foregroundStyle(.secondary)
            }
        }

        switch fans.mode {
        case .automatic:
            if let reason = fans.lastRevertReason {
                Label("Returned to Automatic: \(FanController.revertText(reason, unit: temperatureUnit))",
                      systemImage: "arrow.uturn.backward.circle")
                    .font(.callout)
            }
            HStack {
                Button("Max for 10 min") { fans.boost(minutes: 10) }
                Button("Max for 30 min") { fans.boost(minutes: 30) }
            }
        case .manual:
            manualSlider(thermal)
            banner { left in
                "Manual for \(left) more. Returns to Automatic sooner if the chip passes \(overheat), on sleep, or if PowerScope quits."
            } buttons: {
                Button("Back to Automatic") { fans.setAutomatic() }
            }
        case .boost:
            banner { left in
                "Full speed for \(left) more, then back to Automatic."
            } buttons: {
                Button("+10 min") { fans.extend(minutes: 10) }.disabled(!fans.canExtend)
                Button("Back to Automatic") { fans.setAutomatic() }
            }
        }
    }

    @ViewBuilder private func manualSlider(_ thermal: ThermalSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text("Min").font(.caption).foregroundStyle(.secondary)
                Slider(value: $draft, in: 0...100, step: 5) { editing in
                    if !editing { fans.setManual(percent: draft) }
                }
                .frame(maxWidth: 320)
                Text("Max").font(.caption).foregroundStyle(.secondary)
                Text("\(Int(draft)) %").font(.callout.monospacedDigit()).frame(width: 48, alignment: .trailing)
            }
            let lowest = thermal.fans.map(\.min).min()
            Text("Min is each fan's lowest running speed\(lowest.map { ", about \(Format.number($0, digits: 0)) rpm" } ?? ""), not off. Automatic can be quieter: macOS may stop idle fans.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// A countdown line with its buttons; redrawn every second.
    private func banner(_ text: @escaping (String) -> String, @ViewBuilder buttons: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 12) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(text(FanController.countdown(fans.remaining(now: context.date) ?? 0)))
                    .font(.callout.monospacedDigit())
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            buttons()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.1)))
    }
}
