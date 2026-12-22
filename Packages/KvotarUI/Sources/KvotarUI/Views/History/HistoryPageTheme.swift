import SwiftUI
import KvotarCore

/// The History page's fixed look (docs/spec/history-v2.md, "The look"): dark on every Mac, so no
/// value follows the system appearance. Colours are kept as hex and opacity, so the tests can pin
/// them and work out their contrast.
enum HistoryPageTheme {

    // MARK: Colours

    static let pageHex = 0x020B16
    /// The faint glow at the top right of the page. Blue, low enough that no text over it changes
    /// its contrast by more than the page's own panels do.
    static let glowHex = 0x1C4F7C
    static let glowOpacity = 0.32
    /// Panels: white at 3 % over the page, a 1 px border at `#B8DBEF` 15 %, 10 pt corners.
    static let panelOpacity = 0.03
    static let borderHex = 0xB8DBEF
    static let borderOpacity = 0.15
    /// The border's width in pixels, not points.
    static let borderPixels: CGFloat = 1
    static let panelCorner: CGFloat = 10

    static let textHex = 0xFFF6E4
    static let secondaryHex = 0xB7CEDA
    static let notesHex = 0x8FA7B6
    /// The eyebrow and the `Partial history` mark.
    static let eyebrowHex = 0xFFC074
    /// The dark values of `Theme.claudeAccent` and `Theme.codexAccent`, fixed.
    static let claudeHex = 0x6FB0EE
    static let codexHex = 0x5EC4B6

    static func toolHex(_ tool: Tool) -> Int {
        switch tool {
        case .claude: return claudeHex
        case .codex: return codexHex
        }
    }

    static let page = color(pageHex)
    static let glow = color(glowHex).opacity(glowOpacity)
    static let panel = Color.white.opacity(panelOpacity)
    static let border = color(borderHex).opacity(borderOpacity)
    static let text = color(textHex)
    static let secondary = color(secondaryHex)
    static let notes = color(notesHex)
    static let eyebrow = color(eyebrowHex)
    static func tool(_ tool: Tool) -> Color { color(toolHex(tool)) }

    // MARK: Type

    static let titleSize: CGFloat = 20
    static let headlineSize: CGFloat = 31
    static let valueSize: CGFloat = 15
    static let figureSize: CGFloat = 20
    /// Labels and notes.
    static let labelSize: CGFloat = 13

    /// The window's title, in the system font.
    static let title = Font.system(size: titleSize, weight: .semibold)
    static let headline = Font.system(size: headlineSize, weight: .semibold, design: .monospaced)
    static let value = Font.system(size: valueSize, design: .monospaced)
    static let figure = Font.system(size: figureSize, weight: .semibold, design: .monospaced)
    static let label = Font.system(size: labelSize, design: .monospaced)
    static let eyebrowFont = Font.system(size: labelSize, weight: .medium, design: .monospaced)
    /// Supporting line and footer notes: the system font, so long sentences stay readable.
    static let note = Font.system(size: labelSize)
    static let supporting = Font.system(size: valueSize)

    /// The page content while another period is read (docs/spec/history-v2.md, "The period").
    static let pendingOpacity = 0.45

    // MARK: Layout

    static let labelColumnWidth: CGFloat = 130
    static let pagePadding: CGFloat = 28

    static func color(_ hex: Int) -> Color {
        Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}
