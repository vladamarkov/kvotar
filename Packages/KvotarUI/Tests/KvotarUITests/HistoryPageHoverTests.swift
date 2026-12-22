import Foundation
import XCTest
import KvotarCore
@testable import KvotarUI

/// The squares' own hover label: which day a point falls on (docs/spec/history-v2.md, "Active
/// days"). Every square of a real page, at its centre and at every corner of its own place, maps
/// to that square and no other; a blank square and the space around the squares map to none.
final class HistoryPageHoverTests: HistoryPageTestCase {

    private typealias T = HistoryPageTheme
    private typealias Hit = HistorySquareHit

    private func strip(_ page: Page, _ tool: Tool = .claude) -> [HistoryPage.DaySquare] {
        guard let row = row(page, "Active days"), let i = page.tools.firstIndex(of: tool) else { return [] }
        return row.cells[i].squares
    }

    private func grid(_ page: Page) -> HistoryPage.DayGrid? {
        row(page, "Active days")?.across.first?.grid
    }

    /// The points that must find square `i` of a run: its centre, its corners and the gap after it.
    private func points(_ i: Int, size: CGFloat, gap: CGFloat) -> [CGFloat] {
        let start = CGFloat(i) * (size + gap)
        return [start, start + size / 2, start + size - 0.01, start + size + gap / 2]
    }

    private func checkStrip(_ squares: [HistoryPage.DaySquare], file: StaticString = #filePath, line: UInt = #line) {
        let (size, gap) = (T.stripSquare, T.stripGap)
        for (i, square) in squares.enumerated() {
            for x in points(i, size: size, gap: gap) where x < CGFloat(squares.count) * (size + gap) - gap {
                for y in [0, size / 2, size - 0.01] {
                    let found = Hit.strip(CGPoint(x: x, y: y), squares: squares)
                    XCTAssertEqual(found, square.tip == nil ? nil : i, "square \(i) at \(x), \(y)", file: file, line: line)
                }
            }
        }
        let end = CGFloat(squares.count) * (size + gap) - gap
        for p in [CGPoint(x: -0.5, y: 2), CGPoint(x: end, y: 2), CGPoint(x: 2, y: -0.5), CGPoint(x: 2, y: size)] {
            XCTAssertNil(Hit.strip(p, squares: squares), "\(p) is off the squares", file: file, line: line)
        }
    }

    func testEverySquareOfSevenDays() {
        let squares = strip(page([], [work(period: .sevenDays, on: ["2026-12-13", "2026-12-19"])], period: .sevenDays))
        XCTAssertEqual(squares.count, 7)
        checkStrip(squares)
        XCTAssertEqual(squares[0].tip, "Sun Dec 13 · 600k")
    }

    /// 30 days with the records starting on Dec 10: the blank days before it are no day.
    func testEverySquareOfThirtyDaysWithBlankPadding() {
        let squares = strip(page([], [work(tokens: 300, recordsFrom: "2026-12-10", covered: false,
                                           on: ["2026-11-25", "2026-12-12"])]))
        XCTAssertEqual(squares.count, 30)
        XCTAssertTrue(squares.contains { $0.tip == nil }, "some padding")
        checkStrip(squares)
        XCTAssertNil(Hit.strip(CGPoint(x: 1, y: 1), squares: squares), "Nov 20 is blank")
    }

    /// A 54-column year: every day's square maps to its own week and weekday; the blank days
    /// before the period and after today map to none.
    func testEverySquareOfAFiftyFourColumnYear() {
        now = d("2028-03-05 12:00")
        let g = try! XCTUnwrap(grid(page([], [work(period: .twelveMonths, on: ["2028-02-29"])], period: .twelveMonths)))
        XCTAssertEqual(g.weeks.count, 54)
        let (size, gap) = (T.gridSquare, T.gridGap)
        var days = 0
        for (w, week) in g.weeks.enumerated() {
            for (d, square) in week.enumerated() {
                for x in points(w, size: size, gap: gap) where x < CGFloat(g.weeks.count) * (size + gap) - gap {
                    for y in points(d, size: size, gap: gap) where y < 7 * (size + gap) - gap {
                        let found = Hit.grid(CGPoint(x: x, y: y), weeks: g.weeks)
                        if square.tip == nil {
                            XCTAssertNil(found, "week \(w) day \(d) is blank")
                        } else {
                            XCTAssertEqual(found?.week, w)
                            XCTAssertEqual(found?.day, d)
                        }
                    }
                }
                if square.tip != nil { days += 1 }
            }
        }
        XCTAssertEqual(days, 366)
        XCTAssertNil(Hit.grid(CGPoint(x: -0.5, y: 1), weeks: g.weeks))
        XCTAssertNil(Hit.grid(CGPoint(x: 1, y: 7 * (size + gap) - gap), weeks: g.weeks))
        XCTAssertNil(Hit.grid(CGPoint(x: CGFloat(g.weeks.count) * (size + gap) - gap, y: 1), weeks: g.weeks))
    }

    // MARK: Where the label stands (review 6, finding 1)

    private let visible = CGRect(x: 0, y: 0, width: 800, height: 600)
    private let label = CGSize(width: 150, height: 24)
    private func place(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        HistoryHoverPlacement.origin(pointer: CGPoint(x: x, y: y), label: label, visible: visible, offset: 14)
    }

    func testTheLabelStandsBelowRightOfThePointer() {
        XCTAssertEqual(place(100, 100), CGPoint(x: 114, y: 114))
    }

    func testNearTheBottomTheLabelStandsAbove() {
        XCTAssertEqual(place(100, 590), CGPoint(x: 114, y: 590 - 14 - 24))
        XCTAssertEqual(place(100, 562), CGPoint(x: 114, y: 576), "it just fits below")
        XCTAssertEqual(place(100, 563), CGPoint(x: 114, y: 525), "one point more and it goes above")
    }

    func testNearTheRightEdgeTheLabelStandsLeft() {
        XCTAssertEqual(place(790, 100), CGPoint(x: 790 - 14 - 150, y: 114))
        XCTAssertEqual(place(636, 100), CGPoint(x: 650, y: 114), "it just fits right")
    }

    func testInTheCornerTheLabelStandsAboveLeft() {
        XCTAssertEqual(place(795, 595), CGPoint(x: 795 - 14 - 150, y: 595 - 14 - 24))
    }

    /// Every point of the visible area puts the whole label inside it.
    func testTheLabelIsNeverCut() {
        for x in stride(from: CGFloat(0), through: 800, by: 25) {
            for y in stride(from: CGFloat(0), through: 600, by: 25) {
                let o = place(x, y)
                XCTAssertTrue(visible.contains(CGRect(origin: o, size: label)), "\(x), \(y) → \(o)")
            }
        }
        let scrolled = CGRect(x: 0, y: 0, width: 300, height: 40)
        let o = HistoryHoverPlacement.origin(pointer: CGPoint(x: 290, y: 30), label: label, visible: scrolled)
        XCTAssertTrue(scrolled.contains(CGRect(origin: o, size: label)), "a short window: \(o)")
    }
}
