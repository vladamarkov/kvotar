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

    static let titleSize: CGFloat = 17
    static let headlineSize: CGFloat = 22
    /// The large figures: tokens and est. token value.
    static let figureSize: CGFloat = 19
    static let valueSize: CGFloat = 13
    /// Labels, detail and small lines, notes and the supporting line.
    static let labelSize: CGFloat = 12
    /// The year grids' month and weekday names and the key.
    static let gridLabelSize: CGFloat = 10

    /// The window's title, in the system font.
    static let title = Font.system(size: titleSize, weight: .semibold)
    static let headline = Font.system(size: headlineSize, weight: .semibold, design: .monospaced)
    static let value = Font.system(size: valueSize, design: .monospaced)
    static let figure = Font.system(size: figureSize, weight: .semibold, design: .monospaced)
    static let label = Font.system(size: labelSize, design: .monospaced)
    static let eyebrowFont = Font.system(size: labelSize, weight: .medium, design: .monospaced)
    static let gridLabel = Font.system(size: gridLabelSize, design: .monospaced)
    /// Supporting line and footer notes: the system font, so long sentences stay readable.
    static let note = Font.system(size: labelSize)
    static let supporting = Font.system(size: labelSize)

    /// The page content while another period is read (docs/spec/history-v2.md, "The period").
    static let pendingOpacity = 0.45

    // MARK: Squares

    /// The four filled levels' opacities of the tool's colour. The lowest keeps 3 : 1 against the
    /// panel, also under the glow at its brightest (`HistoryPageThemeTests`).
    static let levelOpacities: [Double] = [0.6, 0.73, 0.86, 1]
    /// An outlined day: white at 18 %.
    static let outlineOpacity = 0.18
    static let outline = Color.white.opacity(outlineOpacity)
    static func fill(_ level: Int, _ colour: Color) -> Color {
        colour.opacity(levelOpacities[max(0, min(levelOpacities.count - 1, level - 1))])
    }

    /// `7 days` and `30 days`: one row per tool column.
    static let stripSquare: CGFloat = 8
    static let stripGap: CGFloat = 2
    /// `12 months`: about 9 pt, so a year is readable.
    static let gridSquare: CGFloat = 9
    static let gridGap: CGFloat = 2
    static let gridWeekdayColumn: CGFloat = 26
    static let gridMonthRow: CGFloat = 13
    /// The hovered square's outline and the hover label beside the pointer.
    static let hoverOutline = Color.white.opacity(0.9)
    static let hoverLabelFillHex = 0x080A12
    static let hoverLabelFillOpacity = 1.0
    static let hoverLabelFill = color(hoverLabelFillHex).opacity(hoverLabelFillOpacity)
    /// How far the label stands from the pointer, on each axis.
    static let hoverLabelOffset: CGFloat = 14

    /// The width a strip of `days` squares needs.
    static func stripWidth(days: Int) -> CGFloat {
        CGFloat(days) * stripSquare + CGFloat(max(days - 1, 0)) * stripGap
    }
    /// The width a year grid of `weeks` columns needs, its weekday names included.
    static func gridWidth(weeks: Int) -> CGFloat {
        gridWeekdayColumn + gridGap + CGFloat(weeks) * gridSquare + CGFloat(max(weeks - 1, 0)) * gridGap
    }

    // MARK: Layout

    /// The page's content is no wider than this, centred, header included.
    static let contentMaxWidth: CGFloat = 960
    static let labelColumnWidth: CGFloat = 128
    static let columnSpacing: CGFloat = 14
    static let panelPadding: CGFloat = 16
    static let pagePadding: CGFloat = 28

    /// The width of one tool column, and of both together, in a panel of `panelWidth` with
    /// `tools` columns.
    static func toolColumnWidth(panelWidth: CGFloat, tools: Int) -> CGFloat {
        let n = CGFloat(max(tools, 1))
        let inner = panelWidth - 2 * panelPadding - labelColumnWidth - n * columnSpacing
        return max(0, inner / n)
    }
    static func acrossWidth(panelWidth: CGFloat, tools: Int) -> CGFloat {
        let n = CGFloat(max(tools, 1))
        return toolColumnWidth(panelWidth: panelWidth, tools: tools) * n + (n - 1) * columnSpacing
    }

    /// Whether the page's squares fit at `panelWidth`: every strip in its column on `7 days` and
    /// `30 days`, every year grid across the columns on `12 months`. Where they do not, the text
    /// stands alone and the note about brightness is left out.
    static func squaresFit(_ page: HistoryPage, panelWidth: CGFloat) -> Bool {
        let column = toolColumnWidth(panelWidth: panelWidth, tools: page.tools.count)
        let across = acrossWidth(panelWidth: panelWidth, tools: page.tools.count)
        for row in page.work {
            for cell in row.cells where !cell.squares.isEmpty && row.across.isEmpty {
                if stripWidth(days: cell.squares.count) > column { return false }
            }
            for block in row.across {
                if let grid = block.grid, gridWidth(weeks: grid.weeks.count) > across { return false }
            }
        }
        return true
    }

    static func color(_ hex: Int) -> Color {
        Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}
