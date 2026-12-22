import Foundation
import XCTest
import KvotarCore
@testable import KvotarUI

/// The Active days squares (docs/spec/history-v2.md, "Active days"): one square per local day,
/// filled at four levels against the tool's busiest day, outlined where the records cover a day
/// without work, blank where they do not; one row on `7 days` and `30 days`, a labelled year grid
/// across both columns on `12 months`.
final class HistoryPageSquaresTests: HistoryPageTestCase {

    private typealias Square = HistoryPage.DaySquare

    private func squares(_ page: Page, _ tool: Tool = .claude) -> [Square] {
        guard let row = row(page, "Active days"), let i = page.tools.firstIndex(of: tool) else { return [] }
        return row.cells[i].squares
    }

    private func grid(_ page: Page, _ tool: Tool = .claude) -> HistoryPage.DayGrid? {
        row(page, "Active days")?.across.first { $0.tool == tool }?.grid
    }

    // MARK: One row

    /// One square per local day of the period, oldest first, today included.
    func testOneSquarePerDay() {
        let seven = page([], [work(period: .sevenDays, tokens: 400, on: ["2026-12-13", "2026-12-16", "2026-12-19"])],
                         period: .sevenDays)
        let row = squares(seven)
        XCTAssertEqual(row.count, 7)
        XCTAssertEqual(row.map(\.fill), [.filled(level: 4), .outlined, .outlined, .filled(level: 4), .outlined, .outlined,
                                         .filled(level: 4)])
        XCTAssertEqual(row[0].tip, "Sun Dec 13 · 133")
        XCTAssertEqual(row[1].tip, "Mon Dec 14 · no work")
        XCTAssertEqual(squares(page([], [work()])).count, 30)
    }

    /// Four levels against the tool's own busiest day of the period.
    func testFourLevels() {
        XCTAssertEqual(HistoryDisplay.level(1, of: 1_000), 1)
        XCTAssertEqual(HistoryDisplay.level(249, of: 1_000), 1)
        XCTAssertEqual(HistoryDisplay.level(250, of: 1_000), 2)
        XCTAssertEqual(HistoryDisplay.level(500, of: 1_000), 3)
        XCTAssertEqual(HistoryDisplay.level(999, of: 1_000), 4)
        XCTAssertEqual(HistoryDisplay.level(1_000, of: 1_000), 4)
        var facts = work(period: .sevenDays, tokens: 100, on: ["2026-12-15", "2026-12-16"])
        let days = [Work.Day(start: d("2026-12-15"), tokens: 100), Work.Day(start: d("2026-12-16"), tokens: 10_000)]
        facts = Work(tool: .claude, start: facts.start, end: facts.end, daysInRange: facts.daysInRange,
                     work: Work.Work(tokens: 10_100, comparison: nil, days: days, topProjects: [], topModels: [],
                                     sessions: 2, value: 1, valueIsApproximate: false),
                     recordsFrom: facts.recordsFrom, isCovered: true, isUnread: false, ownerKnown: true)
        let row = squares(page([], [facts], period: .sevenDays))
        XCTAssertEqual(row[2].fill, .filled(level: 1))
        XCTAssertEqual(row[3].fill, .filled(level: 4))
        XCTAssertEqual(row[3].tip, "Wed Dec 16 · 10k")
    }

    /// Each tool is measured against its own busiest day.
    func testEachToolAgainstItsOwnBusiestDay() {
        let p = page([], [work(.claude, period: .sevenDays, tokens: 1_000, on: ["2026-12-18"]),
                          work(.codex, period: .sevenDays, tokens: 9_000_000, on: ["2026-12-18"])], period: .sevenDays)
        XCTAssertEqual(squares(p, .claude)[5].fill, .filled(level: 4))
        XCTAssertEqual(squares(p, .codex)[5].fill, .filled(level: 4))
    }

    /// Days before the tool's records start, without work, are blank; covered days are outlined;
    /// a recorded day is filled even before the start.
    func testAPartialPeriod() {
        let p = page([], [work(tokens: 300, recordsFrom: "2026-12-10", covered: false,
                               on: ["2026-11-25", "2026-12-12", "2026-12-18"])])
        let row = squares(p)
        XCTAssertEqual(row.count, 30)
        XCTAssertEqual(row[0].fill, .blank)
        XCTAssertNil(row[0].tip)
        XCTAssertEqual(row[5].fill, .filled(level: 4), "Nov 25 holds work before the records' start")
        XCTAssertEqual(row[19].fill, .blank, "Dec 9")
        XCTAssertEqual(row[20].fill, .outlined, "Dec 10, the records' first day")
        XCTAssertEqual(row[22].fill, .filled(level: 4))
    }

    /// With the start unknown and the period not covered, only the recorded days are drawn.
    func testAnUnknownStart() {
        let p = page([], [work(period: .twelveMonths, tokens: 200, recordsFrom: nil, covered: false,
                               on: ["2026-12-01", "2026-12-18"])], period: .twelveMonths)
        let all = grid(p)?.weeks.flatMap { $0 } ?? []
        XCTAssertEqual(all.filter { if case .filled = $0.fill { return true }; return false }.count, 2)
        XCTAssertFalse(all.contains { $0.fill == .outlined })
    }

    /// No squares for a column whose work was not read, or has none; no note then.
    func testNoSquaresWithoutWork() {
        let p = page([limits(.codex, closed: closed(1, last: "2026-12-10", seconds: 60))], [unreadWork(.claude), noWork(.codex)])
        XCTAssertEqual(squares(p, .claude), [])
        XCTAssertEqual(squares(p, .codex), [])
        XCTAssertNil(p.squaresNote)
        XCTAssertEqual(page([], [work()]).squaresNote, "Brighter squares mean more tokens for that tool.")
        XCTAssertNil(page([], [work()]).squaresKey, "the key is the year grid's")
    }

    /// The squares are decoration: the spoken cell keeps the count and the busiest day only.
    func testTheSpokenCellIgnoresTheSquares() {
        let p = page([], [work(busiest: "2026-12-09")])
        let row = try! XCTUnwrap(row(p, "Active days"))
        XCTAssertEqual(p.spokenCell(row, column: 0), "Active days, Claude, 24 of 30 days, Busiest Wed Dec 9")
    }

    // MARK: The year grid

    /// `12 months`: the row spans both tools, one labelled grid each, weeks as columns starting on
    /// Sunday; days outside the period blank.
    func testTheYearGrid() {
        let p = page([], [work(.claude, period: .twelveMonths, busiest: "2026-12-09"),
                          work(.codex, period: .twelveMonths)], period: .twelveMonths)
        let row = try! XCTUnwrap(row(p, "Active days"))
        XCTAssertEqual(row.across.map(\.name), ["Claude", "Codex"])
        XCTAssertEqual(row.across[0].lines.map(\.text), ["24 of 365 days", "Busiest month Dec 2026 · busiest week Dec 6 – 12"])
        XCTAssertEqual(row.cells.map(\.squares), [[], []], "the cells keep the words only")
        let g = try! XCTUnwrap(grid(p))
        XCTAssertTrue(g.weeks.allSatisfy { $0.count == 7 })
        // Dec 20, 2025 is a Saturday: six blanks before it.
        XCTAssertEqual(g.weeks[0].prefix(6).map(\.fill), Array(repeating: .blank, count: 6))
        XCTAssertEqual(g.weeks[0][6].tip, "Sat Dec 20 · no work")
        XCTAssertEqual(g.weeks.count, 53)
        // Dec 19, 2026 is a Saturday: the last column ends on it.
        XCTAssertEqual(g.weeks.last?[6].tip?.hasPrefix("Sat Dec 19"), true)
        XCTAssertEqual(g.weekdays, [.init(1, "Mon"), .init(3, "Wed"), .init(5, "Fri")])
        XCTAssertEqual(Array(g.months.prefix(2)), [.init(0, "Dec"), .init(3, "Jan")],
                       "the first column's month, then each month over its first Sunday")
        XCTAssertEqual(g.months.map(\.text), ["Dec", "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct",
                                              "Nov", "Dec"])
        // A start two columns before the next month's first Sunday: the first name gives way.
        now = d("2026-12-26 12:00")
        let late = try! XCTUnwrap(grid(page([], [work(period: .twelveMonths)], period: .twelveMonths)))
        XCTAssertEqual(late.months.first, .init(2, "Jan"), "Dec 27, 2025 is a Saturday; Jan 4 is two columns on")
        XCTAssertEqual(p.squaresKey, .init(less: "Less", more: "More"))
        XCTAssertNotNil(p.squaresNote)
    }

    /// 366 days starting on a Saturday: six leading blanks and 54 columns.
    func testALeapYearOnASaturday() {
        now = d("2028-03-05 12:00")
        let p = page([], [work(period: .twelveMonths, on: ["2028-02-29"])], period: .twelveMonths)
        let g = try! XCTUnwrap(grid(p))
        XCTAssertEqual(g.weeks.flatMap { $0 }.filter { $0.fill != .blank }.count, 366)
        XCTAssertEqual(g.weeks.count, 54)
        XCTAssertEqual(g.weeks[0].prefix(6).map(\.fill), Array(repeating: .blank, count: 6))
        XCTAssertTrue(g.weeks.flatMap { $0 }.contains { $0.tip == "Tue Feb 29 · 1.2M" })
    }

    /// Days of 23 and 25 hours are one square each, on their own weekday.
    func testClockChanges() {
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        now = d("2026-12-19 12:00")
        let p = page([], [work(period: .twelveMonths, on: ["2026-03-29", "2026-10-25"])], period: .twelveMonths)
        let g = try! XCTUnwrap(grid(p))
        let all = g.weeks.flatMap { $0 }
        XCTAssertEqual(all.filter { $0.fill != .blank }.count, 365)
        for (i, square) in all.enumerated() where square.tip?.contains("Mar 29") == true || square.tip?.contains("Oct 25") == true {
            XCTAssertEqual(i % 7, 0, "\(square.tip ?? "") is a Sunday")
            XCTAssertEqual(square.fill, .filled(level: 4))
        }
        XCTAssertEqual(Set(all.compactMap(\.tip)).count, 365, "no day twice, none missing")
    }

    // MARK: Fit

    /// Where the squares do not fit their column, the text stands alone and the note goes.
    func testTheSquaresFitOrStandAside() {
        typealias T = HistoryPageTheme
        func panel(_ window: CGFloat) -> CGFloat { min(window, T.contentMaxWidth) - 2 * T.pagePadding }
        let thirty = page([], [work(.claude), work(.codex)])
        XCTAssertTrue(T.squaresFit(thirty, panelWidth: panel(860)))
        XCTAssertFalse(T.squaresFit(thirty, panelWidth: panel(560)))
        let seven = page([], [work(.claude, period: .sevenDays), work(.codex, period: .sevenDays)], period: .sevenDays)
        XCTAssertTrue(T.squaresFit(seven, panelWidth: panel(560)))
        let year = page([], [work(.claude, period: .twelveMonths), work(.codex, period: .twelveMonths)], period: .twelveMonths)
        XCTAssertTrue(T.squaresFit(year, panelWidth: panel(860)))
        XCTAssertFalse(T.squaresFit(year, panelWidth: panel(560)))
        now = d("2028-03-05 12:00")
        let leap = page([], [work(.claude, period: .twelveMonths), work(.codex, period: .twelveMonths)], period: .twelveMonths)
        XCTAssertEqual(grid(leap)?.weeks.count, 54)
        XCTAssertTrue(T.squaresFit(leap, panelWidth: panel(860)), "54 columns fit the opening window")
        XCTAssertGreaterThanOrEqual(T.gridSquare, 9, "about 9 pt")
    }
}
