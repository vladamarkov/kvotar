import Foundation
import XCTest
import KvotarCore
@testable import KvotarUI

/// Where the page's records start (docs/spec/history-v2.md, "Coverage"): the coverage line under
/// each tool's name, the `Partial history` mark, the eyebrow and the dates in the page's own zone.
final class HistoryPageCoverageTests: HistoryPageTestCase {

    // MARK: The coverage lines

    private func lines(_ stops: String?, _ readings: String?, earlier: String? = nil, unread: Set<Facts.Unread> = [],
                       period: HistoryPeriod = .twelveMonths) -> [String] {
        let p = page([limits(period: period, closed: stops == nil ? nil : closed(0), windows: weeks([30, 40]),
                             stops: stops, readings: readings, earlierReadings: earlier, unread: unread)], [], period: period)
        return p.coverage[.claude] ?? []
    }

    /// Records that start at or before the period's first instant cover it: no line.
    func testTheWholePeriodCoveredSaysNothing() {
        XCTAssertEqual(lines("2025-01-01", "2025-01-01"), [])
        XCTAssertEqual(lines("2025-12-20", "2025-12-20"), [], "midnight of the first day")
    }

    /// Each record named on its own when it starts inside the period, both on the same date too.
    func testEachRecordThatStartsInsideThePeriod() {
        XCTAssertEqual(lines("2025-01-01", "2026-09-13"), ["Weekly readings since Sep 13"])
        XCTAssertEqual(lines("2026-12-16", "2025-01-01"), ["Access records since Dec 16"])
        XCTAssertEqual(lines("2026-09-13", "2026-09-13"), ["Weekly readings since Sep 13", "Access records since Sep 13"])
        XCTAssertEqual(lines("2025-12-20 12:00", "2025-01-01"), ["Access records since Dec 20, 2025"],
                       "noon on the first day starts inside it, and keeps its year")
    }

    /// Weekly readings start at the earliest of Kvotar's own and the earlier ones.
    func testEarlierReadingsCount() {
        XCTAssertEqual(lines("2025-01-01", "2026-09-13", earlier: "2026-08-02"), ["Weekly readings since Aug 2"])
    }

    /// A source that could not be read gives no date; none at all, no line.
    func testUnreadAndMissingSourcesGiveNoDate() {
        XCTAssertEqual(lines("2026-12-16", "2026-09-13", unread: [.stops]),
                       ["Weekly readings since Sep 13", "Access records couldn’t be read just now"],
                       "no Unavailable row: the failure is said under the name")
        XCTAssertEqual(lines("2026-12-16", "2026-09-13", unread: [.readings]), ["Access records since Dec 16"])
        XCTAssertEqual(lines(nil, nil), [])
        let codex = page([limits(.codex, closed: closed(0), windows: weeks([40]), stops: "2026-12-16", readings: "2026-12-01",
                                 unread: [.weekEnds])], [])
        XCTAssertEqual(codex.coverage[.codex], ["Access records since Dec 16"], "no week ends read: no weekly date")
    }

    /// A column of work alone still says where its access record starts.
    func testAWorkOnlyColumnKeepsItsAccessStart() {
        let p = page([limits(.claude, stops: "2026-12-01", readings: nil)], [work(.claude)])
        XCTAssertEqual(p.coverage[.claude], ["Access records since Dec 1"])
    }

    // MARK: Partial history

    private func mark(_ work: [Work], period: HistoryPeriod = .twelveMonths) -> String? {
        page([], work, period: period).partialMark
    }

    func testPartialHistoryForms() {
        XCTAssertNil(mark([work(.claude, period: .twelveMonths)]))
        XCTAssertEqual(mark([work(.claude, period: .twelveMonths, recordsFrom: "2026-09-20")]),
                       "Partial history · records on this Mac start Sep 20, 2026")
        XCTAssertEqual(mark([work(.claude, period: .twelveMonths, recordsFrom: "2026-09-20"),
                             work(.codex, period: .twelveMonths, recordsFrom: "2026-09-20")]),
                       "Partial history · records on this Mac start Sep 20, 2026")
        XCTAssertEqual(mark([work(.claude, period: .twelveMonths, recordsFrom: "2026-07-02"),
                             work(.codex, period: .twelveMonths)]),
                       "Partial history · Claude records on this Mac start Jul 2, 2026")
        XCTAssertEqual(mark([work(.claude, period: .twelveMonths, recordsFrom: "2026-07-02"),
                             work(.codex, period: .twelveMonths, recordsFrom: "2026-04-29")]),
                       "Partial history · records on this Mac start Jul 2, 2026 (Claude) and Apr 29, 2026 (Codex)")
    }

    /// Where the records' start is not established there is no date to give.
    func testPartialHistoryWithoutADate() {
        XCTAssertEqual(mark([work(.claude, period: .twelveMonths, recordsFrom: nil)]), "Partial history")
        XCTAssertEqual(mark([work(.claude, period: .twelveMonths, recordsFrom: nil),
                             work(.codex, period: .twelveMonths, recordsFrom: nil)]), "Partial history")
        XCTAssertEqual(mark([work(.claude, period: .twelveMonths, recordsFrom: nil),
                             work(.codex, period: .twelveMonths, recordsFrom: "2026-04-29")]),
                       "Partial history · Codex records on this Mac start Apr 29, 2026")
        XCTAssertNil(mark([work(.claude, period: .thirtyDays, recordsFrom: nil)], period: .thirtyDays),
                     "up to 30 days counts as covered")
    }

    /// Work that could not be read is neither covered nor partial.
    func testUnreadWorkMakesNoMark() {
        XCTAssertNil(mark([work(.claude, period: .twelveMonths), unreadWork(.codex, period: .twelveMonths)]))
        XCTAssertEqual(mark([work(.claude, period: .twelveMonths, recordsFrom: "2026-09-20"),
                             unreadWork(.codex, period: .twelveMonths)]),
                       "Partial history · Claude records on this Mac start Sep 20, 2026")
    }

    // MARK: The eyebrow and the dates

    func testTheEyebrow() {
        XCTAssertEqual(page([], [work()]).eyebrow, "Last 30 days · Nov 20 – Dec 19, 2026")
        XCTAssertEqual(page([], [work(period: .sevenDays)], period: .sevenDays).eyebrow, "Last 7 days · Dec 13 – Dec 19, 2026")
        XCTAssertEqual(page([], [work(period: .twelveMonths)], period: .twelveMonths).eyebrow,
                       "Last 12 months · Dec 20, 2025 – Dec 19, 2026")
        XCTAssertEqual(page([], []).eyebrow, "Last 30 days · Nov 20 – Dec 19, 2026", "also on the empty page")
        now = d("2027-01-03 10:00")
        XCTAssertEqual(page([], [work(period: .sevenDays)], period: .sevenDays).eyebrow,
                       "Last 7 days · Dec 28, 2026 – Jan 3, 2027")
    }

    func testThePeriodAndItsLabels() {
        XCTAssertEqual(HistoryPeriod.opening, .thirtyDays)
        XCTAssertEqual(HistoryPeriod.allCases.map(\.label), ["7 days", "30 days", "12 months"])
        let p = page([], [work()])
        XCTAssertEqual(p.periodLabels, ["7 days", "30 days", "12 months"])
        XCTAssertEqual([p.title, p.limitsHeading, p.workHeading, p.loadingText, p.noReportText],
                       ["History", "Limits", "Work", "Reading local records…", "No local records yet."])
        XCTAssertEqual(p.toolNames, ["Claude"])
    }

    /// A report at midnight exactly: today is one of the period's days.
    func testAReportAtMidnight() {
        now = d("2026-12-19 00:00")
        XCTAssertEqual(HistoryPeriod.thirtyDays.start(now: now, calendar: calendar), d("2026-11-20"))
        XCTAssertEqual(HistoryPeriod.sevenDays.start(now: now, calendar: calendar), d("2026-12-13"))
        XCTAssertEqual(page([], [work()]).eyebrow, "Last 30 days · Nov 20 – Dec 19, 2026")
    }

    /// The clocks change inside the period: the start is still a local midnight.
    func testAClockChangeInsideThePeriod() {
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        now = d("2026-11-10 12:00")
        let start = HistoryPeriod.thirtyDays.start(now: now, calendar: calendar)
        XCTAssertEqual(start, d("2026-10-12"))
        XCTAssertEqual(calendar.component(.hour, from: start), 0)
        XCTAssertEqual(page([], [work()]).eyebrow, "Last 30 days · Oct 12 – Nov 10, 2026")
        let closing = page([limits(.claude, closed: closed(1, last: "2026-10-26 00:30", seconds: 600))], [])
        XCTAssertEqual(closing.supporting, "Last on Oct 26 · about 10m in total.")
    }

    /// Every date is in the page's calendar zone, never the machine's.
    func testDatesAreInThePagesZone() {
        for zone in ["America/Los_Angeles", "Pacific/Kiritimati"] {
            calendar.timeZone = TimeZone(identifier: zone)!
            now = d("2026-12-19 23:30")
            let p = page([limits(.claude, closed: closed(1, last: "2026-12-10 23:30", seconds: 600),
                                 windows: weeks([40], last: "2026-12-17 23:00"))],
                         [work(.claude, busiest: "2026-12-09")])
            XCTAssertEqual(p.eyebrow, "Last 30 days · Nov 20 – Dec 19, 2026", zone)
            XCTAssertEqual(p.supporting, "Last on Dec 10 · about 10m in total.", zone)
            XCTAssertEqual(cell(p, "Unavailable"), ["Once · Dec 10", "About 10m in total"], zone)
            XCTAssertEqual(cell(p, "Weekly limit"), ["Highest reading 40%", "Week ending Dec 17"], zone)
            XCTAssertEqual(cell(p, "Active days").last, "Busiest Wed Dec 9", zone)
        }
    }
}
