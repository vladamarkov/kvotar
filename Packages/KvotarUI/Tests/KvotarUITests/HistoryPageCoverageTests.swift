import Foundation
import XCTest
import KvotarCore
@testable import KvotarUI

/// Where the page's records start (docs/spec/history-v2.md, "Coverage"): the coverage line under
/// each tool's name, the `Partial history` mark, the eyebrow and the dates in the page's own zone.
final class HistoryPageCoverageTests: HistoryPageTestCase {

    // MARK: The coverage line

    private func line(_ stops: String?, _ readings: String?, weeks count: Int = 12, unread: Set<Facts.Unread> = [],
                      period: HistoryPeriod = .twelveMonths) -> String? {
        let p = page([limits(period: period, closed: stops == nil ? nil : closed(0), windows: weeks(Array(repeating: 30, count: count)),
                             stops: stops, readings: readings, unread: unread)], [], period: period)
        return p.coverage[.claude]
    }

    func testTheWholePeriodCoveredGivesTheCount() {
        XCTAssertEqual(line("2025-01-01", "2025-01-01", weeks: 4, period: .thirtyDays), "4 finished weeks")
        XCTAssertEqual(line("2025-01-01", "2025-01-01", weeks: 1, period: .thirtyDays), "1 finished week")
        XCTAssertEqual(line("2025-01-01", "2025-01-01", weeks: 0, period: .thirtyDays), nil)
        XCTAssertEqual(line("2025-03-01", "2025-06-01", weeks: 4, period: .thirtyDays), "4 finished weeks",
                       "two days, both before the start")
        XCTAssertEqual(line("2026-11-20", "2026-11-20", weeks: 4, period: .thirtyDays), "4 finished weeks",
                       "on the first day of the period")
    }

    func testRecordsThatStartInsideThePeriod() {
        XCTAssertEqual(line("2026-09-20", "2026-08-02"), "Weekly readings since Aug 2 · stops since Sep 20")
        XCTAssertEqual(line("2026-09-20", "2025-01-01"), "Weekly readings since Jan 1, 2025 · stops since Sep 20",
                       "a date before the period is named too, with its year")
        XCTAssertEqual(line("2025-01-01", "2026-08-02"), "Weekly readings since Aug 2 · stops since Jan 1, 2025")
        XCTAssertEqual(line("2026-09-20 08:00", "2026-09-20 17:00"), "Since Sep 20 · 12 finished weeks")
        XCTAssertEqual(line("2026-09-20", "2026-09-20", weeks: 0), "Since Sep 20")
        XCTAssertEqual(line(nil, "2026-08-02"), "Weekly readings since Aug 2 · 12 finished weeks")
        XCTAssertEqual(line(nil, "2025-08-02"), "12 finished weeks")
        XCTAssertEqual(line("2026-09-20", nil, weeks: 0), "Stops since Sep 20")
        XCTAssertEqual(line(nil, nil, weeks: 3), nil)
    }

    /// Two starts on different days, one of them before the period: both named, in both directions.
    func testOneStartBeforeThePeriodAndOneInsideIt() {
        XCTAssertEqual(line("2026-12-01", "2026-11-15", weeks: 4, period: .thirtyDays),
                       "Weekly readings since Nov 15 · stops since Dec 1")
        XCTAssertEqual(line("2026-11-15", "2026-12-01", weeks: 4, period: .thirtyDays),
                       "Weekly readings since Dec 1 · stops since Nov 15")
        XCTAssertEqual(line("2026-12-01", "2025-11-15", weeks: 4, period: .thirtyDays),
                       "Weekly readings since Nov 15, 2025 · stops since Dec 1")
        XCTAssertEqual(line("2026-11-15", "2026-11-10", weeks: 4, period: .thirtyDays), "4 finished weeks",
                       "both before the period")
    }

    /// A date that was not read is not shown, and neither is a count of weeks not read.
    func testUnreadPartsGiveNoDate() {
        XCTAssertEqual(line("2026-09-20", "2025-01-01", unread: [.stops]), "12 finished weeks")
        XCTAssertEqual(line("2025-01-01", "2026-08-02", weeks: 0, unread: [.readings]), nil)
        let p = page([limits(.codex, period: .twelveMonths, closed: closed(0), stops: "2026-09-20", readings: "2026-08-02",
                             unread: [.weekEnds])], [], period: .twelveMonths)
        XCTAssertEqual(p.coverage[.codex], "Stops since Sep 20")
    }

    func testNoLimitFactsNoLine() {
        let p = page([limits(.claude, stops: "2026-12-01", readings: nil)], [work(.claude)])
        XCTAssertNil(p.coverage[.claude])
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
        XCTAssertEqual(closing.supporting, "Last on Oct 26. About 10m unavailable in total.")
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
            XCTAssertEqual(p.supporting, "Last on Dec 10. About 10m unavailable in total.", zone)
            XCTAssertEqual(cell(p, "Access closed"), ["Closed once · Dec 10", "About 10m unavailable in total"], zone)
            XCTAssertEqual(cell(p, "Weekly limit"), ["Not reached", "Week ending Dec 17: 40%"], zone)
            XCTAssertEqual(cell(p, "Active days").last, "Busiest Wed Dec 9", zone)
        }
    }
}
