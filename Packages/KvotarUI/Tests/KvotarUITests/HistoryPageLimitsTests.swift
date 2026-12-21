import Foundation
import XCTest
import KvotarCore
@testable import KvotarUI

/// The History page's Limits table (docs/spec/history-v2.md, "The Limits table"): each cell form,
/// and what a part that was not read takes away.
final class HistoryPageLimitsTests: HistoryPageTestCase {

    private let access = "Access closed", weekly = "Weekly limit", monthly = "Monthly limit",
                five = "5-hour limit", changes = "Changes"
    private let unread = ["Kvotar couldn’t read its records just now"]

    // MARK: Access closed

    func testAccessClosedForms() {
        func cellFor(_ c: Facts.Closed?, unread: Set<Facts.Unread> = []) -> [String] {
            cell(page([limits(closed: c, windows: weeks([30]), unread: unread)], []), access)
        }
        XCTAssertEqual(cellFor(closed(4, last: "2026-12-10", seconds: 13_200)),
                       ["Closed 4 times · last Dec 10", "About 3h 40m unavailable in total"])
        XCTAssertEqual(cellFor(closed(1, last: "2026-12-10", seconds: 40 * 60)),
                       ["Closed once · Dec 10", "About 40m unavailable in total"])
        XCTAssertEqual(cellFor(closed(2, last: "2026-12-10", seconds: 52 * 3_600 + 10 * 60)),
                       ["Closed twice · last Dec 10", "About 2d 4h unavailable in total"])
        XCTAssertEqual(cellFor(closed(1, last: "2026-12-10", seconds: 20)),
                       ["Closed once · Dec 10", "Under 1m unavailable in total"])
        XCTAssertEqual(cellFor(closed(0)), ["No stop recorded"])
        XCTAssertEqual(cellFor(nil), ["No stop records for these dates"])
        XCTAssertEqual(cellFor(nil, unread: [.stops]), unread)
    }

    /// A stop still under way has no recorded end; an ended stop whose length is unknown has no
    /// known length.
    func testUnknownLengths() {
        func cellFor(_ c: Facts.Closed) -> [String] { cell(page([limits(closed: c)], []), access) }
        XCTAssertEqual(cellFor(closed(2, last: "2026-12-10", withoutLength: 1, stillClosed: true)),
                       ["Closed twice · last Dec 10", "Total unknown: 1 stop has no recorded end"])
        XCTAssertEqual(cellFor(closed(2, last: "2026-12-10", withoutLength: 1)),
                       ["Closed twice · last Dec 10", "Total unknown: 1 stop has no known length"])
        XCTAssertEqual(cellFor(closed(3, last: "2026-12-10", withoutLength: 2, stillClosed: true)),
                       ["Closed 3 times · last Dec 10", "Total unknown: 2 stops have no known length"])
    }

    // MARK: Weekly

    func testWeeklyForms() {
        func cellFor(_ windows: [Facts.Window], unplaced: Facts.Unplaced? = nil) -> [String] {
            cell(page([limits(closed: closed(0), windows: windows, unplaced: unplaced)], []), weekly)
        }
        var w = weeks([40, 81, 60, 30])
        w[0] = window(end: iso(w[0].actualEnd), hit: iso(w[0].actualEnd - day))
        w[2] = window(end: iso(w[2].actualEnd), hit: iso(w[2].actualEnd - day))
        XCTAssertEqual(cellFor(w), ["Reached in 2 of 4 finished weeks", "Highest other reading 81%"])
        XCTAssertEqual(cellFor(weeks([40, 71, 60, 30])), ["Not reached in 4 finished weeks", "Highest reading 71%"])
        XCTAssertEqual(cellFor(weeks([81])), ["Not reached", "Week ending Dec 17: 81%"])
        XCTAssertEqual(cellFor([window(end: "2026-12-17", hit: "2026-12-16")]), ["Reached", "Week ending Dec 17"])
        XCTAssertEqual(cellFor(weeks([40, 50, 60]) + [window(end: "2026-12-18", peak: 20, seen: false)]),
                       ["Not reached in 3 finished weeks", "Highest reading 60%", "1 more was only partly seen"])
        XCTAssertEqual(cellFor(weeks([40, 50]) + [window(end: "2026-12-18", peak: 20, seen: false),
                                                  window(end: "2026-12-19 01:00", peak: 20, seen: false)]),
                       ["Not reached in 2 finished weeks", "Highest reading 50%", "2 more were only partly seen"])
        XCTAssertEqual(cellFor([window(end: "2026-12-10", peak: 64, seen: false), window(end: "2026-12-17", peak: 30, seen: false)]),
                       ["2 weeks were only partly seen", "Highest reading 64%"])
        XCTAssertEqual(cellFor([window(end: "2026-12-17", peak: 30, seen: false)]),
                       ["1 week was only partly seen", "Highest reading 30%"])
        let beside = page([limits(.claude, windows: [window(.fiveHour, end: "2026-12-17 05:00")]),
                           limits(.codex, windows: weeks([30]))], [])
        XCTAssertEqual(cell(beside, weekly, .claude), ["No week finished in these dates"])
        XCTAssertFalse(labels(page([limits(.claude, windows: [window(.fiveHour, end: "2026-12-17 05:00")])], []))
            .contains(weekly), "no row where no tool finished a week")
    }

    func testModelLinesAndTheEarlierReading() {
        let p = page([limits(closed: closed(0), windows: weeks([40, 50]) + [
            window(.model(key: "fable", name: "Fable"), end: "2026-12-03", hit: "2026-12-02"),
            window(.model(key: "fable", name: "Fable"), end: "2026-12-10", hit: "2026-12-09"),
            window(.model(key: "m", name: nil), end: "2026-12-10", hit: "2026-12-09"),
            window(.model(key: "quiet", name: "Quiet"), end: "2026-12-10", peak: 90)],
                             unplaced: .init(highestPct: 93, highestAt: d("2026-12-04"), reachedAt: nil))], [])
        XCTAssertEqual(cell(p, weekly), ["Not reached in 2 finished weeks", "Highest reading 50%",
                                         "Fable weekly limit reached twice", "A model’s weekly limit reached once",
                                         "Earlier reading: 93% on Dec 4"])
        let floor = page([limits(windows: weeks([40]),
                                 unplaced: .init(highestPct: 99.7, highestAt: d("2026-12-04"), reachedAt: nil))], [])
        XCTAssertEqual(cell(floor, weekly).last, "Earlier reading: 99% on Dec 4")
    }

    /// A period that holds a week that ended early counts weekly windows, in the cell and the
    /// coverage line.
    func testWeeklyWindowsWhereAWeekEndedEarly() {
        var w = weeks([40, 50, 60, 70, 80, 30])
        w[1] = window(end: iso(w[1].actualEnd), hit: iso(w[1].actualEnd - day), early: true)
        w[3] = window(end: iso(w[3].actualEnd), hit: iso(w[3].actualEnd - day))
        w[4] = window(end: iso(w[4].actualEnd), hit: iso(w[4].actualEnd - day))
        let p = page([limits(period: .twelveMonths, closed: closed(0), windows: w)], [], period: .twelveMonths)
        XCTAssertEqual(cell(p, weekly), ["Reached in 3 of 6 finished weekly windows", "Highest other reading 60%"])
        XCTAssertEqual(p.coverage[.claude], "6 finished weekly windows")
        let one = page([limits(windows: [window(end: "2026-12-17", peak: 81, early: true)])], [])
        XCTAssertEqual(cell(one, weekly), ["Not reached", "Weekly window ending Dec 17: 81%"])
    }

    // MARK: Monthly

    /// The provider window where one ended in the period; the calendar month adds a line only
    /// when it was reached. One shape alone is the ordinary lines.
    func testMonthlyShapes() {
        let monthWindow = window(.monthWindow, end: "2026-12-01", peak: 81)
        let poolHit = window(.monthPool, end: "2026-12-01", hit: "2026-11-29")
        let poolQuiet = window(.monthPool, end: "2026-12-01", peak: 70)
        XCTAssertEqual(cell(page([limits(windows: [monthWindow])], []), monthly), ["Not reached", "Month ending Dec 1: 81%"])
        XCTAssertEqual(cell(page([limits(windows: [poolHit])], []), monthly), ["Reached", "Month ending Dec 1"])
        XCTAssertEqual(cell(page([limits(windows: [monthWindow, poolHit])], []), monthly),
                       ["Not reached", "Month ending Dec 1: 81%", "Calendar-month limit reached once"])
        XCTAssertEqual(cell(page([limits(windows: [monthWindow, poolQuiet])], []), monthly),
                       ["Not reached", "Month ending Dec 1: 81%"])
        let year = page([limits(period: .twelveMonths, windows: [
            window(.monthWindow, end: "2026-10-01", hit: "2026-09-28"), window(.monthWindow, end: "2026-11-01", peak: 81),
            window(.monthWindow, end: "2026-12-01", hit: "2026-11-30"), window(.monthWindow, end: "2026-12-18", peak: 30, seen: false)])],
                        [], period: .twelveMonths)
        XCTAssertEqual(cell(year, monthly), ["Reached in 2 of 3 finished months", "Highest other reading 81%",
                                             "1 more was only partly seen"])
        XCTAssertEqual(year.coverage[.claude], "3 finished months", "no weekly window, monthly ones")
    }

    /// The row only where a tool has a monthly limit; `No month finished` only beside another's.
    func testTheMonthlyRowIsKeptOnlyForAMonthlyLimit() {
        let quiet = page([limits(.claude, closed: closed(0), windows: weeks([30])),
                          limits(.codex, closed: closed(0), windows: weeks([30]))], [])
        XCTAssertFalse(labels(quiet).contains(monthly))
        let beside = page([limits(.claude, closed: closed(0), windows: weeks([30])),
                           limits(.codex, closed: closed(0), windows: [window(.monthWindow, end: "2026-12-01")])], [])
        XCTAssertEqual(cell(beside, monthly, .claude), ["No month finished in these dates"])
    }

    /// With the stop record unread and no provider month, the month is not known.
    func testMonthlyWithTheStopRecordUnread() {
        let alone = page([limits(.claude, windows: weeks([30]), unread: [.stops])], [])
        XCTAssertEqual(cell(alone, monthly), unread)
        let beside = page([limits(.claude, windows: weeks([30]), unread: [.stops]),
                           limits(.codex, closed: closed(0), windows: [window(.monthWindow, end: "2026-12-01", peak: 50)])], [])
        XCTAssertEqual(cell(beside, monthly, .claude), unread)
        XCTAssertEqual(cell(beside, monthly, .codex), ["Not reached", "Month ending Dec 1: 50%"])
        let provider = page([limits(.codex, windows: [window(.monthWindow, end: "2026-12-01", peak: 50)], unread: [.stops])], [])
        XCTAssertEqual(cell(provider, monthly, .codex), ["Not reached", "Month ending Dec 1: 50%"])
    }

    /// With the readings unread, the pool still shows its line when reached.
    func testMonthlyWithTheReadingsUnread() {
        let p = page([limits(closed: closed(0), windows: [window(.monthPool, end: "2026-12-01", hit: "2026-11-29")],
                             unread: [.readings])], [])
        XCTAssertEqual(cell(p, monthly), unread + ["Calendar-month limit reached once"])
    }

    // MARK: 5-hour

    func testFiveHourForms() {
        func fives(seen: Int, hit: Int, partly: Int = 0) -> [Facts.Window] {
            (0..<(seen + partly)).map { i in
                let end = d("2026-12-01 05:00") + Double(i) * 6 * hour
                return window(.fiveHour, end: iso(end), hit: i < hit ? iso(end - hour) : nil, seen: i < seen)
            }
        }
        func cellFor(_ w: [Facts.Window]) -> [String] { cell(page([limits(windows: w)], []), five) }
        XCTAssertEqual(cellFor(fives(seen: 38, hit: 3)), ["3 of 38 windows hit the limit"])
        XCTAssertEqual(cellFor(fives(seen: 38, hit: 1, partly: 3)),
                       ["1 of 38 windows hit the limit", "3 more were only partly seen"])
        XCTAssertEqual(cellFor(fives(seen: 22, hit: 0, partly: 1)),
                       ["None of 22 windows hit the limit", "1 more was only partly seen"])
        XCTAssertEqual(cellFor(fives(seen: 0, hit: 0, partly: 3)), ["3 windows were only partly seen"])
        XCTAssertEqual(cellFor(fives(seen: 0, hit: 0, partly: 1)), ["1 window was only partly seen"])
        XCTAssertEqual(cellFor(fives(seen: 1, hit: 1)), ["1 window, which hit the limit"])
        XCTAssertEqual(cellFor(fives(seen: 1, hit: 0)), ["1 window, which did not hit the limit"])
        let beside = page([limits(.claude, windows: weeks([30])), limits(.codex, windows: fives(seen: 2, hit: 0))], [])
        XCTAssertEqual(cell(beside, five, .claude), ["No 5-hour windows recorded"])
    }

    // MARK: Rows and unread parts

    func testRowsAreLeftOutWhenNoToolHasAnythingForThem() {
        let p = page([limits(closed: closed(0))], [work()])
        XCTAssertEqual(labels(p), [access])
        let all = page([limits(.claude, closed: closed(0), windows: weeks([30]) + [
            window(.monthWindow, end: "2026-12-01"), window(.fiveHour, end: "2026-12-10 05:00")],
                               changes: [change(.earlyReset, "2026-12-01", type: "weekly")])], [])
        XCTAssertEqual(labels(all), [access, weekly, monthly, five, changes])
    }

    /// A tool with work and no limit facts says so in the first row and is empty below; a tool
    /// with nothing in a kept row has an empty cell.
    func testAToolWithWorkAndNoLimitFacts() {
        let p = page([limits(.claude, closed: closed(0), windows: weeks([30]))], [work(.claude), work(.codex)])
        XCTAssertEqual(p.tools, [.claude, .codex])
        XCTAssertEqual(cell(p, access, .codex), ["No limit readings for these dates"])
        XCTAssertEqual(cell(p, weekly, .codex), [])
        XCTAssertNil(p.coverage[.codex])
    }

    /// Each failed source removes what rests on it, and nothing else; a row is kept for an unread
    /// source.
    func testWhatEachUnreadPartRemoves() {
        let full: [Facts.Window] = weeks([30, 40]) + [window(.monthWindow, end: "2026-12-01", peak: 50),
                                                      window(.fiveHour, end: "2026-12-10 05:00", peak: 20)]
        let changeList = [change(.earlyReset, "2026-12-01", type: "weekly")]
        func p(_ unread: Set<Facts.Unread>) -> Page {
            page([limits(.codex, closed: closed(1, last: "2026-12-05", seconds: 600),
                         windows: unread.contains(.readings) ? [] : (unread.contains(.weekEnds)
                             ? full.filter { $0.limit != .accountWeekly } : full),
                         changes: changeList, unread: unread)], [])
        }
        let stops = p([.stops])
        XCTAssertEqual(cell(stops, access, .codex), unread)
        XCTAssertEqual(cell(stops, weekly, .codex), ["Not reached in 2 finished weeks", "Highest reading 40%"])
        XCTAssertEqual(cell(stops, monthly, .codex), ["Not reached", "Month ending Dec 1: 50%"])
        XCTAssertEqual(cell(stops, five, .codex), ["1 window, which did not hit the limit"])
        XCTAssertEqual(stops.coverage[.codex], "2 finished weeks")

        let readings = p([.readings])
        XCTAssertEqual(cell(readings, access, .codex), ["Closed once · Dec 5", "About 10m unavailable in total"])
        for label in [weekly, monthly, five] { XCTAssertEqual(cell(readings, label, .codex), unread, label) }
        XCTAssertEqual(readings.coverage[.codex], nil, "the stops date is long before the start, and no count")

        let weekEnds = p([.weekEnds])
        XCTAssertEqual(cell(weekEnds, weekly, .codex), unread)
        XCTAssertEqual(cell(weekEnds, monthly, .codex), ["Not reached", "Month ending Dec 1: 50%"])
        XCTAssertEqual(cell(weekEnds, five, .codex), ["1 window, which did not hit the limit"])

        let changed = p([.changes])
        XCTAssertEqual(cell(changed, changes, .codex), unread)
        XCTAssertEqual(cell(changed, weekly, .codex), ["Not reached in 2 finished weeks", "Highest reading 40%"])

        let kept = page([limits(.claude, closed: closed(0), windows: weeks([30])),
                         limits(.codex, unread: [.readings, .changes])], [])
        XCTAssertEqual(labels(kept), [access, weekly, monthly, five, changes])
        XCTAssertEqual(cell(kept, five, .claude), ["No 5-hour windows recorded"])
        XCTAssertEqual(cell(kept, changes, .claude), [])
        XCTAssertEqual(cell(kept, access, .codex), ["No stop records for these dates"])
    }
}
