import XCTest
import KvotarCore
@testable import KvotarUI

/// The History page's look as the spec's table gives it (docs/spec/history-v2.md, "The look"),
/// and the WCAG contrast of each text colour on the page, on a panel and under the glow at its
/// brightest. The ratios are the spec's Contrast row.
final class HistoryPageThemeTests: XCTestCase {

    private typealias T = HistoryPageTheme

    func testTheColoursAreTheSpecs() {
        XCTAssertEqual(T.pageHex, 0x020B16)
        XCTAssertEqual(T.panelOpacity, 0.03)
        XCTAssertEqual(T.borderHex, 0xB8DBEF)
        XCTAssertEqual(T.borderOpacity, 0.15)
        XCTAssertEqual(T.panelCorner, 10)
        XCTAssertEqual(T.borderPixels, 1, "one pixel, not one point")
        XCTAssertEqual(T.textHex, 0xFFF6E4)
        XCTAssertEqual(T.secondaryHex, 0xB7CEDA)
        XCTAssertEqual(T.notesHex, 0x8FA7B6)
        XCTAssertEqual(T.eyebrowHex, 0xFFC074)
        XCTAssertEqual(T.toolHex(.claude), 0x6FB0EE)
        XCTAssertEqual(T.toolHex(.codex), 0x5EC4B6)
    }

    func testTheSizesAreTheSpecs() {
        XCTAssertEqual(T.titleSize, 17)
        XCTAssertEqual(T.headlineSize, 22)
        XCTAssertEqual(T.figureSize, 19)
        XCTAssertEqual(T.valueSize, 13)
        XCTAssertEqual(T.labelSize, 12)
        XCTAssertEqual(T.pendingOpacity, 0.45)
        XCTAssertEqual(T.contentMaxWidth, 960)
    }

    /// The lowest filled square keeps 3 : 1 against the panel, composited as drawn, also where the
    /// glow is strongest; each level is brighter than the one below.
    func testTheSquaresStandOutFromThePanel() {
        let page = Self.rgb(T.pageHex)
        let panels = [("panel", Self.over((1, 1, 1), T.panelOpacity, on: page)),
                      ("panel under the glow", Self.over((1, 1, 1), T.panelOpacity,
                                                         on: Self.over(Self.rgb(T.glowHex), T.glowOpacity, on: page)))]
        XCTAssertEqual(T.levelOpacities.count, 4)
        XCTAssertEqual(T.levelOpacities, T.levelOpacities.sorted())
        for tool in Tool.allCases {
            for (name, panel) in panels {
                let lowest = Self.over(Self.rgb(T.toolHex(tool)), T.levelOpacities[0], on: panel)
                XCTAssertGreaterThanOrEqual(Self.contrast(lowest, panel), 3, "\(tool) on the \(name)")
            }
        }
        let key = Self.over(Self.rgb(T.secondaryHex), T.levelOpacities[0], on: panels[1].1)
        XCTAssertGreaterThanOrEqual(Self.contrast(key, panels[1].1), 3, "the key's lowest square")
    }

    // MARK: Contrast

    typealias RGB = (r: Double, g: Double, b: Double)

    static func rgb(_ hex: Int) -> RGB {
        (Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }

    static func over(_ top: RGB, _ opacity: Double, on base: RGB) -> RGB {
        (top.r * opacity + base.r * (1 - opacity), top.g * opacity + base.g * (1 - opacity),
         top.b * opacity + base.b * (1 - opacity))
    }

    static func luminance(_ c: RGB) -> Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }

    static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// The three grounds text sits on: the page, a panel, and the page where the glow is strongest.
    static var grounds: [(String, RGB)] {
        let page = rgb(T.pageHex)
        return [("page", page),
                ("panel", over((1, 1, 1), T.panelOpacity, on: page)),
                ("glow", over(rgb(T.glowHex), T.glowOpacity, on: page))]
    }

    /// Every text colour by the smallest size it is set in: ≥ 4.5 : 1 for 12–13 pt, ≥ 3 : 1 for the
    /// 22 pt headline and the 19 pt figure, which are in the text colour.
    func testEveryTextColourReadsOnEveryGround() {
        let texts: [(String, Int, Double)] = [
            ("text", T.textHex, 4.5), ("secondary", T.secondaryHex, 4.5), ("notes", T.notesHex, 4.5),
            ("eyebrow", T.eyebrowHex, 4.5), ("Claude", T.claudeHex, 4.5), ("Codex", T.codexHex, 4.5),
            ("headline", T.textHex, 3), ("figure", T.textHex, 3)]
        var report: [String] = []
        for (name, hex, needed) in texts {
            for (ground, colour) in Self.grounds {
                let ratio = Self.contrast(Self.rgb(hex), colour)
                report.append("\(name) on \(ground): \(String(format: "%.1f", ratio))")
                XCTAssertGreaterThanOrEqual(ratio, needed, "\(name) on \(ground)")
            }
        }
        print("History page contrast: " + report.joined(separator: "; "))
    }

    /// The hover label's text on its fill as drawn, the fill composited over every ground and over
    /// the brightest square it can stand on.
    func testTheHoverLabelReads() {
        var grounds = Self.grounds
        for tool in Tool.allCases { grounds.append(("\(tool) square", Self.rgb(T.toolHex(tool)))) }
        for (name, ground) in grounds {
            let fill = Self.over(Self.rgb(T.hoverLabelFillHex), T.hoverLabelFillOpacity, on: ground)
            XCTAssertGreaterThanOrEqual(Self.contrast(Self.rgb(T.textHex), fill), 4.5, "on the label over the \(name)")
        }
    }

    /// The dimmed page while another period is read is a passing state, not a reading surface;
    /// its secondary text still stays above 3 : 1 on the page.
    func testTheDimmedPageStaysLegible() {
        let page = Self.rgb(T.pageHex)
        let dimmed = Self.over(Self.rgb(T.secondaryHex), T.pendingOpacity, on: page)
        XCTAssertGreaterThanOrEqual(Self.contrast(dimmed, page), 3)
    }
}
