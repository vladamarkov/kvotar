import Foundation
import XCTest
import KvotarCore
@testable import KvotarUI

/// The History page's Limits table (docs/spec/history-v2.md, "The Limits table"): one row per
/// limit, how often it was reached and how close it came; the Unavailable row; what could not be
/// read.
final class HistoryPageLimitsTests: HistoryPageTestCase {

    private func weekly(_ windows: [Facts.Window], unplaced: Facts.Unplaced? = nil) -> [String] {
        cell(page([limits(closed: closed(0), windows: windows, unplaced: unplaced)], []), "Weekly limit")
    }

    // MARK: Weekly

    func testReachedWithEveryEndingSeen() {
        XCTAssertEqual(weekly(weeks([60, 100, 81, 100])), ["Reached in 2 of 4 weeks", "Highest other reading 81%"])
        XCTAssertEqual(weekly(weeks([100, 100])), ["Reached in 2 of 2 weeks"], "no other window: no other line")
        XCTAssertEqual(weekly(weeks([100])), ["Reached", "Week ending Dec 17"])
        let roles = page([limits(windows: weeks([60, 100]))], []).limits[0].cells[0].lines.map(\.role)
        XCTAssertEqual(roles, [.value, .detail])
    }

    /// An ending not seen: no fraction and no count of what was not seen.
    func testReachedWithAnEndingNotSeen() {
        let partly = window(end: "2026-12-03", peak: 70, seen: false)
        XCTAssertEqual(weekly(weeks([100, 100], last: "2026-12-17") + [partly]),
                       ["Reached twice", "Highest other reading 70%"])
        XCTAssertEqual(weekly([window(end: "2026-12-10", hit: "2026-12-09"), window(end: "2026-12-17", peak: 40, seen: false)]),
                       ["Reached once", "Highest other reading 40%"])
    }

    /// Not reached: the highest reading over every window that ended in the period, partly seen
    /// ones too, then what it is the highest of. Never `Never` and never `Not reached`.
    func testNotReached() {
        XCTAssertEqual(weekly(weeks([60, 70, 81, 55])), ["Highest reading 81%", "in 4 weeks"])
        XCTAssertEqual(weekly(weeks([81])), ["Highest reading 81%", "Week ending Dec 17"])
        XCTAssertEqual(weekly([window(end: "2026-12-10", peak: 64, seen: false), window(end: "2026-12-17", peak: 50)]),
                       ["Highest reading 64%", "in 2 weeks"], "a partly seen window counts toward the highest")
        XCTAssertEqual(weekly(weeks([99.6, 40])), ["Highest reading 99%", "in 2 weeks"], "never 100% below the limit")
        let roles = page([limits(windows: weeks([60, 70]))], []).limits[0].cells[0].lines.map(\.role)
        XCTAssertEqual(roles, [.value, .small])
    }

    /// A period holding a week that ended early says `weekly windows`.
    func testWeeklyWindowsWhereAWeekEndedEarly() {
        XCTAssertEqual(weekly(weeks([100, 60], early: true)),
                       ["Reached in 1 of 2 weekly windows", "Highest other reading 60%"])
        XCTAssertEqual(weekly(weeks([60, 70], early: true)), ["Highest reading 70%", "in 2 weekly windows"])
        XCTAssertEqual(weekly([window(end: "2026-12-17", peak: 30, early: true)]),
                       ["Highest reading 30%", "Weekly window ending Dec 17"])
    }

    /// The other tool has weeks, this one none ended: said for this limit, never "no readings".
    func testNoWeeklyWindowEnded() {
        let p = page([limits(.claude, closed: closed(0), windows: weeks([60, 70])),
                      limits(.codex, closed: closed(0), windows: [window(.fiveHour, end: "2026-12-10 05:00", peak: 40)])], [])
        XCTAssertEqual(cell(p, "Weekly limit", .codex), ["No weekly window ended in this period"])
        XCTAssertEqual(cell(p, "5-hour limit", .claude), ["No 5-hour window ended in this period"])
    }

    /// The Claude app's readings that name no reset: their own dated line, which counts no week.
    /// Alone, it stands alone.
    func testTheEarlierReading() {
        let earlier = Facts.Unplaced(highestPct: 93, highestAt: d("2026-12-04"), reachedAt: nil)
        XCTAssertEqual(weekly(weeks([40]), unplaced: earlier),
                       ["Highest reading 40%", "Week ending Dec 17", "Earlier reading: 93% on Dec 4"])
        XCTAssertEqual(weekly([], unplaced: earlier), ["Earlier reading: 93% on Dec 4"])
        let full = Facts.Unplaced(highestPct: 100, highestAt: d("2026-12-04"), reachedAt: d("2026-12-04"))
        XCTAssertEqual(weekly(weeks([40]), unplaced: full),
                       ["Highest reading 40%", "Week ending Dec 17", "Earlier reading: 100% on Dec 4"],
                       "an undated 100% adds no reached week, and the 40% stays scoped to its week")
    }

    // MARK: Models

    /// One row per tool and model key, the other tool's cell blank; by tool, then name, unnamed
    /// last, then key. Keys are never shown.
    func testModelRows() {
        let p = page([limits(.claude, closed: closed(0), windows: weeks([50]) + [
                        window(.model(key: "k-z", name: "Fable"), end: "2026-12-10", hit: "2026-12-09"),
                        window(.model(key: "k-a", name: nil), end: "2026-12-10", peak: 70),
                        window(.model(key: "k-b", name: nil), end: "2026-12-17", peak: 20),
                        window(.model(key: "k-c", name: "Atlas"), end: "2026-12-17", peak: 88)]),
                      limits(.codex, closed: closed(0), windows: weeks([40]) + [
                        window(.model(key: "x-1", name: "Fable"), end: "2026-12-10", peak: 55, early: true)])], [])
        XCTAssertEqual(labels(p), ["Weekly limit", "Atlas weekly limit", "Fable weekly limit",
                                   "Unnamed model 1 weekly limit", "Unnamed model 2 weekly limit",
                                   "Fable weekly limit"])
        XCTAssertEqual(p.limits[1].cells.map(\.texts), [["Highest reading 88%", "Week ending Dec 17"], []])
        XCTAssertEqual(p.limits[2].cells.map(\.texts), [["Reached", "Week ending Dec 10"], []])
        XCTAssertEqual(p.limits[3].cells[0].texts, ["Highest reading 70%", "Week ending Dec 10"])
        XCTAssertEqual(p.limits[5].cells.map(\.texts), [[], ["Highest reading 55%", "Weekly window ending Dec 10"]],
                       "the model's own early end, in the other tool's column")
        XCTAssertFalse(p.allStrings.contains { $0.contains("k-") || $0.contains("x-1") }, "no key is shown")
    }

    func testTwoModelsOfOneNameTakeAnOrdinal() {
        let p = page([limits(closed: closed(0), windows: [
            window(.model(key: "b", name: "Fable"), end: "2026-12-10", peak: 10),
            window(.model(key: "a", name: "Fable"), end: "2026-12-10", peak: 20)])], [])
        XCTAssertEqual(labels(p), ["Fable 1 weekly limit", "Fable 2 weekly limit"])
        XCTAssertEqual(p.limits[0].cells[0].texts.first, "Highest reading 20%", "by key")
    }

    // MARK: Monthly

    func testMonthlyShapes() {
        let month = { (end: String, peak: Double, hit: String?) in self.window(.monthWindow, end: end, peak: peak, hit: hit) }
        let p = page([limits(period: .twelveMonths, closed: closed(0), windows: [
            month("2026-10-15", 60, nil), month("2026-11-15", 100, "2026-11-10"), month("2026-12-15", 81, nil)])], [],
            period: .twelveMonths)
        XCTAssertEqual(cell(p, "Monthly limit"), ["Reached in 1 of 3 months", "Highest other reading 81%"])
        let pool = page([limits(closed: closed(0), windows: [window(.monthPool, end: "2026-12-01", peak: 70)])], [])
        XCTAssertEqual(cell(pool, "Monthly limit"), ["Highest reading 70%", "Month ending Dec 1"])
        let both = page([limits(closed: closed(0), windows: [
            window(.monthWindow, end: "2026-12-10", peak: 60),
            window(.monthPool, end: "2026-12-01", hit: "2026-11-28")])], [])
        XCTAssertEqual(cell(both, "Monthly limit"),
                       ["Highest reading 60%", "Month ending Dec 10", "Calendar-month limit reached once"])
        let hidden = page([limits(closed: closed(0), windows: [
            window(.monthWindow, end: "2026-12-10", peak: 60), window(.monthPool, end: "2026-12-01", peak: 98)])], [])
        XCTAssertEqual(cell(hidden, "Monthly limit"), ["Highest reading 60%", "Month ending Dec 10"],
                       "a calendar month below 100 beside a provider month is not shown")
        let other = page([limits(.claude, closed: closed(0), windows: [window(.monthPool, end: "2026-12-01", peak: 70)]),
                          limits(.codex, closed: closed(0), windows: weeks([40]))], [])
        XCTAssertEqual(cell(other, "Monthly limit", .codex), ["No monthly window ended in this period"])
        XCTAssertNil(row(page([limits(closed: closed(0), windows: weeks([40]))], []), "Monthly limit"))
    }

    func testMonthlyWithAPartNotRead() {
        let stops = page([limits(closed: nil, windows: weeks([40]), unread: [.stops])], [])
        XCTAssertEqual(cell(stops, "Monthly limit"), ["Kvotar couldn’t read its records just now"])
        let readings = page([limits(closed: closed(0), windows: [window(.monthPool, end: "2026-12-01", hit: "2026-11-30")],
                                    unread: [.readings])], [])
        XCTAssertEqual(cell(readings, "Monthly limit"),
                       ["Kvotar couldn’t read its records just now", "Calendar-month limit reached once"])
    }

    // MARK: 5-hour

    /// Reached: how many windows, then the latest reached window's end, never its first hit's
    /// date, and never a later ordinary window's.
    func testFiveHour() {
        let hit = window(.fiveHour, end: "2026-12-10 05:00", hit: "2026-12-09 23:30")
        let ordinary = window(.fiveHour, end: "2026-12-12 05:00", peak: 70)
        let p = page([limits(closed: closed(0), windows: [window(.fiveHour, end: "2026-12-01 05:00", hit: "2026-12-01 01:00"),
                                                           hit, ordinary])], [])
        XCTAssertEqual(cell(p, "5-hour limit"), ["Reached in 2 windows", "Last window at 100% ended Dec 10"])
        XCTAssertEqual(cell(page([limits(windows: [hit])], []), "5-hour limit"),
                       ["Reached in 1 window", "Last window at 100% ended Dec 10"])
        XCTAssertEqual(cell(page([limits(windows: [ordinary, window(.fiveHour, end: "2026-12-13 05:00", peak: 88, seen: false)])],
                                 []), "5-hour limit"), ["Highest reading 88%"], "no denominator")
    }

    // MARK: Unavailable

    func testTheUnavailableRow() {
        let p = page([limits(.claude, closed: closed(4, last: "2026-12-10 14:00", seconds: 4 * 3_600 + 5 * 60)),
                      limits(.codex, closed: closed(0), windows: weeks([40]))], [])
        XCTAssertEqual(cell(p, "Unavailable"), ["4 times · last Dec 10", "About 4h 5m in total"])
        XCTAssertEqual(cell(p, "Unavailable", .codex), ["None recorded"])
        XCTAssertEqual(cell(page([limits(closed: closed(1, last: "2026-12-10", seconds: 30))], []), "Unavailable"),
                       ["Once · Dec 10", "Under 1m in total"])
        XCTAssertEqual(cell(page([limits(closed: closed(2, last: "2026-12-10", withoutLength: 1, stillClosed: true))], []),
                            "Unavailable"), ["Twice · last Dec 10", "Total duration unknown"])
        XCTAssertEqual(cell(page([limits(closed: closed(3))], []), "Unavailable"), ["3 times", "Total duration unknown"])
    }

    /// Only when a tool was unavailable: a zero count beside a zero count is no row.
    func testNoUnavailableRowWithoutAClosing() {
        let p = page([limits(.claude, closed: closed(0), windows: weeks([40])),
                      limits(.codex, closed: closed(0), windows: weeks([40]))], [])
        XCTAssertNil(row(p, "Unavailable"))
    }

    /// The other tool's cell says what its record allows: none over the whole period, none since
    /// the record began, no record, or not read.
    func testTheOtherToolsUnavailableCell() {
        func other(_ codex: Facts) -> [String] {
            cell(page([limits(.claude, closed: closed(2, last: "2026-12-10", seconds: 600)), codex], []), "Unavailable", .codex)
        }
        XCTAssertEqual(other(limits(.codex, closed: closed(0), windows: weeks([40]))), ["None recorded"])
        XCTAssertEqual(other(limits(.codex, closed: closed(0), windows: weeks([40]), stops: "2026-12-16 09:00")),
                       ["None recorded since Dec 16"])
        XCTAssertEqual(other(limits(.codex, closed: closed(0), windows: weeks([40]), stops: "2026-11-20 12:00")),
                       ["None recorded since Nov 20"], "noon on the period's first day starts inside it")
        XCTAssertEqual(other(limits(.codex, closed: closed(0), windows: weeks([40]), stops: "2026-11-20 00:00")),
                       ["None recorded"], "midnight of the first day covers it")
        XCTAssertEqual(other(limits(.codex, closed: nil, windows: weeks([40]), stops: nil)),
                       ["No access records for these dates"])
        XCTAssertEqual(other(limits(.codex, closed: nil, windows: weeks([40]), unread: [.stops])),
                       ["Kvotar couldn’t read its records just now"])
    }

    /// A stop record that could not be read keeps the row, so the failure is not hidden.
    func testAnUnreadStopRecordKeepsTheRow() {
        let p = page([limits(.claude, closed: nil, windows: weeks([40]), unread: [.stops]),
                      limits(.codex, closed: closed(0), windows: weeks([40]))], [])
        XCTAssertEqual(cell(p, "Unavailable"), ["Kvotar couldn’t read its records just now"])
        XCTAssertEqual(cell(p, "Unavailable", .codex), ["None recorded"])
    }

    // MARK: Order, caution, nothing to show

    func testTheOrderOfTheRows() {
        let p = page([limits(.claude, closed: closed(1, last: "2026-12-10", seconds: 60), windows: weeks([40]) + [
            window(.monthPool, end: "2026-12-01", peak: 30),
            window(.model(key: "f", name: "Fable"), end: "2026-12-10", peak: 20),
            window(.fiveHour, end: "2026-12-10 05:00", peak: 20)],
            changes: [change(.planChanged, "2026-12-14", old: "pro", new: "max")])], [])
        XCTAssertEqual(labels(p), ["Weekly limit", "Monthly limit", "Fable weekly limit", "5-hour limit", "Unavailable",
                                   "Changes"])
    }

    /// One caution under the table, when any counted window was last read well before its end.
    func testTheCaution() {
        XCTAssertNil(page([limits(closed: closed(0), windows: weeks([40, 100]))], []).limitsCaution)
        let partly = page([limits(closed: closed(0), windows: weeks([40]) + [window(.fiveHour, end: "2026-12-10 05:00",
                                                                                  peak: 20, seen: false)])], [])
        XCTAssertEqual(partly.limitsCaution,
                       "Based on recorded readings. Some limits may have been reached between readings.")
        let model = page([limits(closed: closed(0), windows: [window(.model(key: "f", name: "Fable"), end: "2026-12-10",
                                                                      peak: 20, seen: false)])], [])
        XCTAssertNotNil(model.limitsCaution)
    }

    /// A tool with nothing the table shows says so once; with no row at all, once across.
    func testNothingToShow() {
        let one = page([limits(.claude, closed: closed(0), windows: weeks([40])), limits(.codex, closed: closed(0))],
                       [work(.claude), work(.codex)])
        XCTAssertEqual(one.tools, [.claude, .codex])
        XCTAssertEqual(one.limits.map { $0.cells[1].texts }, [["No completed limit windows to show"]])
        let none = page([limits(.claude, stops: nil, readings: nil), limits(.codex, stops: nil, readings: nil)],
                        [work(.claude), work(.codex)])
        XCTAssertEqual(none.limits, [])
        XCTAssertEqual(none.limitsEmptyLine, "No completed limit windows to show")
        XCTAssertNil(page([limits(closed: closed(0), windows: weeks([40]))], []).limitsEmptyLine)
    }

    /// A zero count of closings or a change the page leaves out makes no column.
    func testAHiddenFactAloneMakesNoColumn() {
        XCTAssertTrue(page([limits(.codex, closed: closed(0))], []).isEmpty)
        XCTAssertTrue(page([limits(.codex, closed: closed(0), changes: [change(.earlyReset, "2026-12-10", type: "weekly")])],
                           []).isEmpty)
        XCTAssertEqual(page([limits(.codex, closed: closed(0), changes: [change(.accountSwitched, "2026-12-10")])], []).tools,
                       [.codex])
    }

    /// Each part that could not be read says so in the cells that rest on it, and nowhere says none.
    func testWhatEachUnreadPartRemoves() {
        let readings = page([limits(closed: closed(0), unread: [.readings])], [])
        XCTAssertEqual(cell(readings, "Weekly limit"), ["Kvotar couldn’t read its records just now"])
        XCTAssertEqual(cell(readings, "5-hour limit"), ["Kvotar couldn’t read its records just now"])
        let weekEnds = page([limits(.codex, closed: closed(0), windows: [window(.fiveHour, end: "2026-12-10 05:00", peak: 40)],
                                    unread: [.weekEnds])], [])
        XCTAssertEqual(cell(weekEnds, "Weekly limit", .codex), ["Kvotar couldn’t read its records just now"])
        XCTAssertEqual(cell(weekEnds, "5-hour limit", .codex), ["Highest reading 40%"])
        let changes = page([limits(closed: closed(0), windows: weeks([40]), unread: [.changes])], [])
        XCTAssertEqual(cell(changes, "Changes"), ["Kvotar couldn’t read its records just now"])
    }
}
