import Charts
import SwiftUI

enum HistoryRange: String, CaseIterable, Identifiable {
    case halfHour, hour, sixHours, day, week
    var id: Self { self }

    var title: String {
        switch self {
        case .halfHour: "30 min"
        case .hour: "1 h"
        case .sixHours: "6 h"
        case .day: "24 h"
        case .week: "7 days"
        }
    }

    var seconds: TimeInterval {
        switch self {
        case .halfHour: 1800
        case .hour: 3600
        case .sixHours: 6 * 3600
        case .day: 24 * 3600
        case .week: 7 * 24 * 3600
        }
    }
}

struct MetricSeries {
    let name: String
    let color: Color
    let value: (HistoryPoint) -> Double?
    /// Minimum and maximum inside each stored window, drawn as a range bar.
    var range: ((HistoryPoint) -> (Double, Double)?)? = nil
}

enum HistoryMetric: String, CaseIterable, Identifiable {
    case power, current, voltage, inputVoltage, percent, temperature, chipTemperature, fanSpeed
    var id: Self { self }

    /// The metrics this Mac can have history for, in display order. History is recorded only
    /// on a Mac with a battery; chip temperature only where the chip's sensors are known
    /// (`SensorTable`); fan speed only with fans. A chart for anything else would stay empty
    /// for good, so it is not offered.
    nonisolated static func available(hasBattery: Bool, hasChipSensorTable: Bool, hasFans: Bool) -> [HistoryMetric] {
        guard hasBattery else { return [] }
        return allCases.filter {
            switch $0 {
            case .chipTemperature: hasChipSensorTable
            case .fanSpeed: hasFans
            default: true
            }
        }
    }

    var title: String {
        switch self {
        case .power: "Power"
        case .current: "Current"
        case .voltage: "Battery Voltage"
        case .inputVoltage: "Input Voltage"
        case .percent: "Charge"
        case .temperature: "Battery Temperature"
        case .chipTemperature: "Chip Temperature"
        case .fanSpeed: "Fan Speed"
        }
    }

    var unit: String {
        switch self {
        case .power: "W"
        case .current: "A"
        case .voltage, .inputVoltage: "V"
        case .percent, .fanSpeed: "%"
        case .temperature, .chipTemperature: TemperatureUnit.current.symbol
        }
    }

    var digits: Int {
        switch self {
        case .percent, .fanSpeed: 0
        case .voltage, .inputVoltage, .current: 2
        default: 1
        }
    }

    var series: [MetricSeries] {
        switch self {
        case .power:
            [MetricSeries(name: "Battery power", color: Palette.battery, value: { $0.batteryPower }),
             MetricSeries(name: "Input power", color: Palette.input, value: { $0.inputPower }),
             MetricSeries(name: "System load", color: Palette.system, value: { $0.systemLoad })]
        case .current:
            [MetricSeries(name: "Battery current", color: Palette.battery, value: { $0.current })]
        case .voltage:
            [MetricSeries(name: "Battery voltage", color: Palette.battery, value: { $0.voltage },
                          range: { p in p.voltageMin.flatMap { lo in p.voltageMax.map { (lo, $0) } } })]
        case .inputVoltage:
            [MetricSeries(name: "Negotiated", color: Palette.input, value: { $0.contractVoltage }),
             MetricSeries(name: "System input", color: Palette.inputSecondary, value: { $0.inputVoltage },
                          range: { p in p.inputVoltageMin.flatMap { lo in p.inputVoltageMax.map { (lo, $0) } } })]
        case .percent:
            [MetricSeries(name: "Charge", color: Palette.battery, value: { $0.percent })]
        case .temperature:
            // The capture list reads the unit once per chart rather than once per point.
            [MetricSeries(name: "Battery temperature", color: Palette.other,
                          value: { [unit = TemperatureUnit.current] in $0.temperature.map(unit.convert) })]
        case .chipTemperature:
            [MetricSeries(name: "Chip temperature", color: Palette.other,
                          value: { [unit = TemperatureUnit.current] in $0.chipTemperature.map(unit.convert) },
                          range: { [unit = TemperatureUnit.current] p in
                              p.chipTemperatureMin.flatMap { lo in
                                  p.chipTemperatureMax.map { (unit.convert(lo), unit.convert($0)) }
                              }
                          })]
        case .fanSpeed:
            [MetricSeries(name: "Fan speed", color: Palette.other, value: { $0.fanPercent })]
        }
    }
}

struct ChartPoint: Identifiable {
    let id: Int
    let date: Date
    let value: Double
    let series: String
    let segment: Int
    var low: Double? = nil
    var high: Double? = nil
}

enum ChartData {
    /// Averages raw samples into at most `maxBuckets` buckets per series and starts a new
    /// line segment wherever the app was not running, so gaps are not drawn as lines.
    static func points(from raw: ArraySlice<HistoryPoint>, metric: HistoryMetric,
                       start: Date, end: Date, maxBuckets: Int = 360) -> [ChartPoint] {
        let span = max(end.timeIntervalSince(start), 1)
        let bucketWidth = max(BatteryMonitor.sampleInterval, span / Double(maxBuckets))
        let gapLimit = max(30, bucketWidth * 2.5)
        let series = metric.series

        var result: [ChartPoint] = []
        var segment = 0
        var previous: Date?
        var bucketKey: Int?
        var dateSum = 0.0, dateCount = 0
        var sums = [Double](repeating: 0, count: series.count)
        var counts = [Int](repeating: 0, count: series.count)
        var lows = [Double?](repeating: nil, count: series.count)
        var highs = [Double?](repeating: nil, count: series.count)

        func flush() {
            guard dateCount > 0 else { return }
            let date = Date(timeIntervalSinceReferenceDate: dateSum / Double(dateCount))
            for (i, s) in series.enumerated() where counts[i] > 0 {
                result.append(ChartPoint(id: result.count, date: date, value: sums[i] / Double(counts[i]),
                                         series: s.name, segment: segment, low: lows[i], high: highs[i]))
            }
            dateSum = 0; dateCount = 0
            sums = [Double](repeating: 0, count: series.count)
            counts = [Int](repeating: 0, count: series.count)
            lows = [Double?](repeating: nil, count: series.count)
            highs = [Double?](repeating: nil, count: series.count)
        }

        for point in raw where point.date <= end {
            if let previous, point.date.timeIntervalSince(previous) > gapLimit {
                flush()
                segment += 1
            }
            previous = point.date
            let key = Int(point.date.timeIntervalSince(start) / bucketWidth)
            if key != bucketKey {
                flush()
                bucketKey = key
            }
            dateSum += point.date.timeIntervalSinceReferenceDate
            dateCount += 1
            for (i, s) in series.enumerated() {
                if let v = s.value(point) { sums[i] += v; counts[i] += 1 }
                if let (lo, hi) = s.range?(point) {
                    lows[i] = Swift.min(lows[i] ?? lo, lo)
                    highs[i] = Swift.max(highs[i] ?? hi, hi)
                }
            }
        }
        flush()
        return result
    }
}

/// What a chart says while it has nothing to draw: only a metric this Mac can record is
/// promised to fill in.
nonisolated enum HistoryEmptyState {
    static let noBattery = (title: "No history on this Mac",
                            detail: "PowerScope records history only on a Mac with a battery, and this Mac has none.")

    static func message(for metric: HistoryMetric, hasBattery: Bool, hasChipSensorTable: Bool,
                        hasFans: Bool) -> (title: String, detail: String) {
        guard hasBattery else { return noBattery }
        let available = HistoryMetric.available(hasBattery: hasBattery, hasChipSensorTable: hasChipSensorTable,
                                                hasFans: hasFans)
        if available.contains(metric) {
            return ("No history yet",
                    "PowerScope stores a reading window every 5 seconds while it runs. Check back shortly.")
        }
        return switch metric {
        case .chipTemperature:
            ("No chip temperature history",
             "PowerScope does not know this Mac model's chip sensors, so it records no chip temperature.")
        case .fanSpeed:
            ("No fan history", "This Mac has no fans.")
        default:
            ("No history", "This is not recorded on this Mac.")
        }
    }
}

extension BatteryMonitor {
    /// The history metrics to offer on this Mac (`HistoryMetric.available`).
    var availableMetrics: [HistoryMetric] {
        HistoryMetric.available(hasBattery: snapshot.hasBattery, hasChipSensorTable: hasChipSensorTable,
                                hasFans: hasFans)
    }
}

struct HistoryChart: View {
    @Environment(BatteryMonitor.self) private var monitor
    /// Read only so the chart redraws when the unit changes; `HistoryMetric` applies it.
    @AppStorage(SettingsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.systemDefault()
    let metric: HistoryMetric
    let range: HistoryRange
    var compact = false

    @State private var selection: Date?

    var body: some View {
        let _ = temperatureUnit   // redraw at once when the unit changes
        let end = monitor.snapshot.date
        let start = end.addingTimeInterval(-range.seconds)
        let points = ChartData.points(from: monitor.points(since: start), metric: metric, start: start, end: end,
                                      maxBuckets: compact ? 180 : 360)

        if points.isEmpty {
            let message = HistoryEmptyState.message(for: metric, hasBattery: monitor.snapshot.hasBattery,
                                                    hasChipSensorTable: monitor.hasChipSensorTable,
                                                    hasFans: monitor.hasFans)
            ContentUnavailableView(message.title, systemImage: "chart.xyaxis.line",
                                   description: Text(message.detail))
        } else {
            Chart {
                ForEach(points.filter { $0.low != nil }) { p in
                    if let low = p.low, let high = p.high {
                        RuleMark(x: .value("Time", p.date), yStart: .value("Min", low), yEnd: .value("Max", high))
                            .foregroundStyle(by: .value("Metric", p.series))
                            .opacity(0.3)
                            .lineStyle(StrokeStyle(lineWidth: compact ? 2 : 3, lineCap: .round))
                    }
                }
                ForEach(points) { p in
                    LineMark(
                        x: .value("Time", p.date),
                        y: .value(metric.unit, p.value),
                        series: .value("Series", "\(p.series)#\(p.segment)")
                    )
                    .foregroundStyle(by: .value("Metric", p.series))
                    .interpolationMethod(p.series == "Negotiated" ? .stepEnd : .monotone)
                    .lineStyle(StrokeStyle(lineWidth: compact ? 1.6 : 2))
                }
                if metric == .power || metric == .current {
                    RuleMark(y: .value("Zero", 0))
                        .foregroundStyle(Color.secondary.opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                if let selection, let tooltip = tooltip(at: selection, points: points) {
                    RuleMark(x: .value("Selected", tooltip.date))
                        .foregroundStyle(Color.secondary.opacity(0.5))
                        .annotation(position: .top, spacing: 4,
                                    overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            tooltipView(tooltip)
                        }
                }
            }
            .chartXScale(domain: start...end)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: compact ? 3 : 6)) {
                    AxisGridLine()
                    AxisValueLabel(format: range == .week
                                   ? .dateTime.month(.defaultDigits).day().hour()
                                   : .dateTime.hour().minute())
                }
            }
            .chartForegroundStyleScale(domain: metric.series.map(\.name), range: metric.series.map(\.color))
            .chartYAxisLabel(metric.unit)
            .chartLegend(metric.series.count > 1 ? .visible : .hidden)
            .chartXSelection(value: $selection)
            .chartYScale(domain: .automatic(includesZero: metric == .power || metric == .current))
        }
    }

    private struct Tooltip {
        let date: Date
        let values: [(String, Double, Color)]
    }

    private func tooltip(at date: Date, points: [ChartPoint]) -> Tooltip? {
        var values: [(String, Double, Color)] = []
        var anchor: Date?
        for s in metric.series {
            let nearest = points.lazy.filter { $0.series == s.name }
                .min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
            if let nearest {
                values.append((s.name, nearest.value, s.color))
                anchor = anchor ?? nearest.date
            }
        }
        guard let anchor else { return nil }
        return Tooltip(date: anchor, values: values)
    }

    private func tooltipView(_ t: Tooltip) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(t.date, format: .dateTime.month().day().hour().minute().second())
                .font(.caption2).foregroundStyle(.secondary)
            ForEach(t.values, id: \.0) { name, value, color in
                HStack(spacing: 6) {
                    Circle().fill(color).frame(width: 6, height: 6)
                    Text(name).font(.caption)
                    Spacer(minLength: 8)
                    Text(Format.number(value, digits: metric.digits, unit: metric.unit))
                        .font(.caption.monospacedDigit().weight(.semibold))
                }
            }
        }
        .padding(8)
        .frame(minWidth: 140)
        .background(RoundedRectangle(cornerRadius: 8).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08)))
    }
}
