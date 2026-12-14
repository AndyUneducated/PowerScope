import AppKit
import SwiftUI

/// The menu bar item: the battery icon and, beside it, whatever Settings asks for.
///
/// The system draws a menu bar label's text with proportional digits and ignores
/// `monospacedDigit()`, so a value that changes every second makes the item, and every item
/// to its left, shift by a few points. The icon and text are therefore drawn into one
/// template image, with fixed-width digits and room reserved for the widest value of each
/// part, so the item keeps its width while the numbers change.
struct MenuBarLabel: View {
    let snapshot: BatterySnapshot
    @Environment(\.openWindow) private var openWindow
    @AppStorage(SettingsKey.showPercent) private var showPercent = false
    @AppStorage(SettingsKey.power) private var power = MenuBarPower.battery
    @AppStorage(SettingsKey.powerDecimals) private var decimals = false
    @AppStorage(SettingsKey.showTime) private var showTime = false

    var body: some View {
        let segments = MenuBarText.segments(MenuBarReading(snapshot),
                                            MenuBarOptions(showPercent: showPercent, power: power,
                                                           decimals: decimals, showTime: showTime))
        let text = segments.map(\.text).joined(separator: " ")
        Image(nsImage: MenuBarImage.make(symbol: snapshot.batterySymbol, segments: segments))
            .accessibilityLabel(text.isEmpty ? "PowerScope" : "PowerScope, \(text)")
            .onAppear { AppDelegate.openMainWindow = { openWindow(id: "main") } }
    }
}

enum MenuBarImage {
    /// Between the icon and the text, and between parts of the text.
    private static let spacing: CGFloat = 4

    /// Every symbol `BatterySnapshot.batterySymbol` can return.
    static let batterySymbols = ["battery.0percent", "battery.25percent", "battery.50percent",
                                 "battery.75percent", "battery.100percent", "battery.100percent.bolt"]

    /// Fixed-width digits at the menu bar's own text size.
    static let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)

    private static func icon(_ symbol: String) -> NSImage? {
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .regular))
    }

    /// Room for the widest battery symbol, so switching to the charging symbol keeps the width.
    static let iconWidth: CGFloat = ceil(batterySymbols.compactMap { icon($0)?.size.width }.max() ?? 0)

    static func textWidth(_ text: String) -> CGFloat {
        text.isEmpty ? 0 : ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// The width kept for a part: its widest possible value, or the current one if that is
    /// somehow wider, so text is never clipped.
    static func boxWidth(_ segment: MenuBarSegment) -> CGFloat {
        (segment.widest + [segment.text]).map(textWidth).max() ?? 0
    }

    /// The battery symbol followed by the text parts, each right-aligned in its reserved
    /// space, as a template image so the menu bar tints it for light, dark and highlighted states.
    static func make(symbol: String, segments: [MenuBarSegment]) -> NSImage {
        let font = font
        let icon = icon(symbol)
        let iconSize = icon?.size ?? .zero
        let iconWidth = max(iconWidth, ceil(iconSize.width))
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let boxes = segments.map(boxWidth)
        let width = iconWidth + boxes.reduce(0) { $0 + spacing + $1 }
        let textHeight = ceil(font.ascender - font.descender)
        let height = max(ceil(iconSize.height), textHeight, 16)

        let image = NSImage(size: NSSize(width: max(width, 1), height: height), flipped: false) { _ in
            icon?.draw(in: NSRect(x: (iconWidth - iconSize.width) / 2, y: (height - iconSize.height) / 2,
                                  width: iconSize.width, height: iconSize.height))
            var x = iconWidth
            for (segment, box) in zip(segments, boxes) {
                x += spacing
                let size = (segment.text as NSString).size(withAttributes: attributes)
                (segment.text as NSString).draw(at: NSPoint(x: x + box - ceil(size.width), y: (height - size.height) / 2),
                                                withAttributes: attributes)
                x += box
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
