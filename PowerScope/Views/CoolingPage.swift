import SwiftUI

/// Temperatures and fans. Read-only; `controls` is where fan control goes inside the Fans card.
struct CoolingPage<Controls: View>: View {
    @Environment(BatteryMonitor.self) private var monitor
    @Environment(AppNavigation.self) private var navigation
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
                if let chip = t.chipTemperature {
                    SummaryCard(title: "Chip", symbol: "cpu",
                                value: Format.number(temperatureUnit.convert(chip), digits: 0), unit: temperatureUnit.symbol,
                                caption: "Hottest sensor \(temp(t.hottestTemperature))",
                                tone: ReadingLevel.chipTemperature(chip).tone)
                } else {
                    SummaryCard(title: "Chip (hottest)", symbol: "cpu",
                                value: Format.number(t.hottestTemperature.map(temperatureUnit.convert), digits: 0), unit: temperatureUnit.symbol,
                                caption: "Highest of all sensors",
                                tone: ReadingLevel.chipTemperature(t.hottestTemperature).tone)
                }
                SummaryCard(title: "Battery temperature", symbol: "thermometer.medium",
                            value: Format.number(s.temperature.map(temperatureUnit.convert), digits: 1), unit: temperatureUnit.symbol,
                            caption: batteryCaption(s),
                            tone: ReadingLevel.temperature(s.temperature).tone)
                SummaryCard(title: "System load", symbol: "bolt.horizontal",
                            value: Format.number(s.systemLoadW, digits: 0), unit: "W",
                            caption: "Heat the fans have to move")
            }

            if t.fans.isEmpty {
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
                                valueColor: ReadingLevel.chipTemperature(t.hottestTemperature).tone.foreground)
                        InfoRow(label: "Battery, \(t.batteryTemperatures.count) sensor\(t.batteryTemperatures.count == 1 ? "" : "s")",
                                value: range(t.batteryTemperatures))
                    }
                    Button("All sensors") { navigation.showTemperatureSensors() }
                        .buttonStyle(.link)
                }
                Card(title: "Last hour", symbol: "chart.xyaxis.line") {
                    Text("Chip temperature").font(.caption).foregroundStyle(.secondary)
                    HistoryChart(metric: .chipTemperature, range: .hour, compact: true).frame(height: 110)
                    Text("Fan speed").font(.caption).foregroundStyle(.secondary)
                    HistoryChart(metric: .fanSpeed, range: .hour, compact: true).frame(height: 110)
                }
            }
        }
    }
}

extension CoolingPage where Controls == EmptyView {
    init() { self.init { EmptyView() } }
}
