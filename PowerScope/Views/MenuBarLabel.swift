import AppKit
import SwiftUI

/// The menu bar item: the battery icon and, beside it, whatever Settings asks for.
///
/// The system draws a menu bar label's text with proportional digits and ignores
/// `monospacedDigit()`, so a value that changes every second makes the item, and every item
/// to its left, shift by a few points. The icon and text are therefore drawn into one
/// template image with fixed-width digits. Each part keeps room for the widest value it
/// showed in the last five minutes, so numbers that keep crossing a digit hold one width,
/// and a part that has stayed narrow takes no more room than it needs.
struct MenuBarLabel: View {
    let snapshot: BatterySnapshot
    let fans: FanController
    @Environment(\.openWindow) private var openWindow
    @AppStorage(SettingsKey.showPercent) private var showPercent = false
    @AppStorage(SettingsKey.power) private var power = MenuBarPower.battery
    @AppStorage(SettingsKey.powerDecimals) private var decimals = false
    @AppStorage(SettingsKey.showTime) private var showTime = false
    @AppStorage(SettingsKey.showBatteryTemperature) private var showBatteryTemperature = false
    @AppStorage(SettingsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.systemDefault()
    @State private var widths = MenuBarWidths()
    /// Advanced once a second while PowerScope holds the fans, for the countdown. Not a
    /// `TimelineView`: inside a menu bar label that redraws the status item without pause.
    @State private var tick = Date.now

    var body: some View {
        let holding = fans.mode != .automatic
        // In Automatic the item redraws with the readings alone.
        label(at: holding ? max(tick, .now) : .now)
            .task(id: holding) {
                while holding, !Task.isCancelled {
                    tick = .now
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            .onAppear {
                AppDelegate.openMainWindow = { openWindow(id: "main") }
                #if DEBUG
                if UserDefaults.standard.bool(forKey: "panelPreview") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        openWindow(id: "panelPreview")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
                #endif
            }
    }

    private func label(at now: Date) -> some View {
        let fan = MenuBarFan(mode: fans.mode, remaining: fans.remaining(now: now))
        let segments = MenuBarText.segments(MenuBarReading(snapshot, fan: fan),
                                            MenuBarOptions(showPercent: showPercent, power: power,
                                                           decimals: decimals, showTime: showTime,
                                                           showBatteryTemperature: showBatteryTemperature,
                                                           temperatureUnit: temperatureUnit))
        let text = segments.map(\.text).joined(separator: " ")
        return Image(nsImage: MenuBarImage.make(symbol: snapshot.batterySymbol, segments: segments,
                                                widths: widths, at: now))
            .accessibilityLabel(text.isEmpty ? "PowerScope" : "PowerScope, \(text)")
    }
}

enum MenuBarImage {
    /// Between the icon and the text, and between parts of the text.
    nonisolated private static let spacing: CGFloat = 4

    /// Fixed-width digits at the menu bar's own text size.
    static let font = font(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize)

    nonisolated private static func font(ofSize pointSize: CGFloat) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: pointSize, weight: .regular)
    }

    nonisolated private static func icon(_ symbol: String, pointSize: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .regular))
    }

    static func textWidth(_ text: String) -> CGFloat {
        text.isEmpty ? 0 : ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// The battery symbol followed by the text parts, each right-aligned in the room `widths`
    /// keeps for it (or exactly its own width without a history), as a template image so the
    /// menu bar tints it for light, dark and highlighted states.
    static func make(symbol: String, segments: [MenuBarSegment],
                     widths: MenuBarWidths? = nil, at now: Date = .now) -> NSImage {
        let font = font
        let pointSize = font.pointSize
        let iconSize = icon(symbol, pointSize: pointSize)?.size ?? .zero
        let ownIconWidth = ceil(iconSize.width)
        let iconWidth = widths?.reserve(ownIconWidth, for: "icon", at: now) ?? ownIconWidth
        let boxes = segments.map { segment in
            let own = textWidth(segment.text)
            return widths?.reserve(own, for: segment.format, at: now) ?? own
        }
        let width = iconWidth + boxes.reduce(0) { $0 + spacing + $1 }
        let textHeight = ceil(font.ascender - font.descender)
        let height = max(ceil(iconSize.height), textHeight, 16)

        // AppKit may call the drawing handler "on whatever thread the image itself is drawn on"
        // (NSImage.h). A closure written here would be main-actor isolated and trap off the
        // main thread, so the handler is `@Sendable`, captures only values and draws in a
        // nonisolated function.
        let texts = segments.map(\.text)
        let draw: @Sendable (NSRect) -> Bool = { _ in
            drawContents(symbol: symbol, texts: texts, boxes: boxes, iconWidth: iconWidth,
                         height: height, pointSize: pointSize)
            return true
        }
        let image = NSImage(size: NSSize(width: max(width, 1), height: height), flipped: false,
                            drawingHandler: draw)
        image.isTemplate = true
        return image
    }

    /// Draws the icon, centred in `iconWidth`, then each text right-aligned in its box.
    nonisolated private static func drawContents(symbol: String, texts: [String], boxes: [CGFloat],
                                                 iconWidth: CGFloat, height: CGFloat, pointSize: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font(ofSize: pointSize),
                                                         .foregroundColor: NSColor.black]
        if let icon = icon(symbol, pointSize: pointSize) {
            let iconSize = icon.size
            icon.draw(in: NSRect(x: (iconWidth - iconSize.width) / 2, y: (height - iconSize.height) / 2,
                                 width: iconSize.width, height: iconSize.height))
        }
        var x = iconWidth
        for (text, box) in zip(texts, boxes) {
            x += spacing
            let size = (text as NSString).size(withAttributes: attributes)
            (text as NSString).draw(at: NSPoint(x: x + box - ceil(size.width), y: (height - size.height) / 2),
                                    withAttributes: attributes)
            x += box
        }
    }
}

/// The widths each part of the menu bar item showed recently. A part's room is the widest it
/// has been within `window`: it grows at once and shrinks only after the wider value has not
/// come back for that long.
@MainActor
final class MenuBarWidths {
    let window: TimeInterval
    /// For each part, when each width was last shown.
    private var seen: [String: [CGFloat: Date]] = [:]

    init(window: TimeInterval = 5 * 60) {
        self.window = window
    }

    /// Records `width` for `part` and returns the room to keep for it.
    func reserve(_ width: CGFloat, for part: String, at now: Date) -> CGFloat {
        var widths = seen[part, default: [:]]
        widths[width] = now
        widths = widths.filter { now.timeIntervalSince($0.value) < window }
        seen[part] = widths
        // A part that has not been shown for a while (time remaining, a format no longer in
        // use) has nothing recent left; drop it so the history stays small.
        seen = seen.filter { key, value in key == part || value.values.contains { now.timeIntervalSince($0) < window } }
        return widths.keys.max() ?? width
    }
}
