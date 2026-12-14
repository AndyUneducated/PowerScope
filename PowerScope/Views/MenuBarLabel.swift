import AppKit
import SwiftUI

/// The menu bar item: the battery icon and, beside it, whatever Settings asks for.
///
/// The system draws a menu bar label's text with proportional digits and ignores
/// `monospacedDigit()`, so a value that changes every second makes the item, and every item
/// to its left, shift by a few points. The icon and text are therefore drawn into one
/// template image with fixed-width digits.
struct MenuBarLabel: View {
    let snapshot: BatterySnapshot
    @Environment(\.openWindow) private var openWindow
    @AppStorage(SettingsKey.showPercent) private var showPercent = false
    @AppStorage(SettingsKey.power) private var power = MenuBarPower.battery
    @AppStorage(SettingsKey.powerDecimals) private var decimals = false
    @AppStorage(SettingsKey.showTime) private var showTime = false

    var body: some View {
        let text = MenuBarText.text(MenuBarReading(snapshot),
                                    MenuBarOptions(showPercent: showPercent, power: power, decimals: decimals, showTime: showTime))
        Image(nsImage: MenuBarImage.make(symbol: snapshot.batterySymbol, text: text))
            .accessibilityLabel(text.isEmpty ? "PowerScope" : "PowerScope, \(text)")
            .onAppear { AppDelegate.openMainWindow = { openWindow(id: "main") } }
    }
}

enum MenuBarImage {
    private static let spacing: CGFloat = 4

    /// Fixed-width digits at the menu bar's own text size.
    static var font: NSFont {
        .monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
    }

    /// Width of the text part. With fixed-width digits it depends on how many digits there
    /// are, not on which ones.
    static func textWidth(_ text: String) -> CGFloat {
        text.isEmpty ? 0 : ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// The battery symbol followed by `text`, as a template image so the menu bar tints it
    /// for light, dark and highlighted states.
    static func make(symbol: String, text: String) -> NSImage {
        let font = font
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .regular))
        let iconSize = icon?.size ?? .zero
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let textSize = text.isEmpty ? .zero : (text as NSString).size(withAttributes: attributes)
        let width = ceil(iconSize.width) + (text.isEmpty ? 0 : spacing + textWidth(text))
        let height = max(ceil(iconSize.height), ceil(textSize.height), 16)

        let image = NSImage(size: NSSize(width: max(width, 1), height: height), flipped: false) { _ in
            icon?.draw(in: NSRect(x: 0, y: (height - iconSize.height) / 2, width: iconSize.width, height: iconSize.height))
            if !text.isEmpty {
                (text as NSString).draw(at: NSPoint(x: ceil(iconSize.width) + spacing, y: (height - textSize.height) / 2),
                                        withAttributes: attributes)
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
