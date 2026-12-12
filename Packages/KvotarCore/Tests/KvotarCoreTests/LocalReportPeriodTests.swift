import XCTest
@testable import KvotarCore

/// The period rule (docs/spec/usage-breakdown.md, "The section"): each period's start and end,
/// the periods with no span, and the start of the live reading's weekly window. Every date here
/// is invented.
final class LocalReportPeriodTests: XCTestCase {

    private func calendar(_ zone: String) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }

    private func d(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    private var now: Date { d("2026-11-12T12:00:00Z") }
    private var utc: Calendar { calendar("UTC") }

    // MARK: - The rule table

    func testEachPeriodRunsFromItsStartToItsEnd() {
        let fiveHour = d("2026-11-12T09:00:00Z")
        let week = d("2026-11-09T09:00:00Z")
        let previous = (start: d("2026-11-02T09:00:00Z"), end: d("2026-11-07T18:30:00Z"))
        let month = d("2026-11-01T00:00:00Z")
        func interval(_ period: LocalReportPeriod) -> DateInterval? {
            period.interval(now: now, calendar: utc, fiveHourStart: fiveHour,
                            currentWeekStart: week, previousWeek: previous, monthStart: month)
        }
        XCTAssertEqual(interval(.today), DateInterval(start: d("2026-11-12T00:00:00Z"), end: now))
        XCTAssertEqual(interval(.fiveHour), DateInterval(start: fiveHour, end: now))
        XCTAssertEqual(interval(.thisWeek), DateInterval(start: week, end: now))
        XCTAssertEqual(interval(.lastWeek), DateInterval(start: previous.start, end: previous.end))
        XCTAssertEqual(interval(.thisMonth), DateInterval(start: month, end: now))
    }

    func testAPeriodWithNoStartHasNoInterval() {
        for period in [LocalReportPeriod.fiveHour, .thisWeek, .lastWeek, .thisMonth] {
            XCTAssertNil(period.interval(now: now, calendar: utc), "\(period)")
        }
        XCTAssertNotNil(LocalReportPeriod.today.interval(now: now, calendar: utc),
                        "today always has a span")
    }

    func testReversedBoundsGiveAnEmptyInterval() {
        let ahead = now.addingTimeInterval(30)
        let open = LocalReportPeriod.thisWeek.interval(now: now, calendar: utc,
                                                       currentWeekStart: ahead)
        XCTAssertEqual(open, DateInterval(start: ahead, end: ahead))
        let closed = LocalReportPeriod.lastWeek.interval(
            now: now, calendar: utc, previousWeek: (start: ahead, end: now))
        XCTAssertEqual(closed?.duration, 0)
        XCTAssertEqual(closed?.start, ahead)
    }

    func testTodayAcrossATwentyThreeHourDayEqualsTheLocalDayPolicy() {
        let berlin = calendar("Europe/Berlin")
        let noon = d("2026-03-29T10:00:00Z")   // the spring-forward day
        let interval = LocalReportPeriod.today.interval(now: noon, calendar: berlin)
        XCTAssertEqual(interval, LocalDayPolicy.population(now: noon, calendar: berlin))
        XCTAssertEqual(interval?.start, d("2026-03-28T23:00:00Z"))
    }

    // MARK: - The live reading's weekly start

    /// Reset Mon 16 Nov 09:00; the reset less seven days is Mon 9 Nov 09:00.
    private var reset: Date { d("2026-11-16T09:00:00Z") }
    private var fallback: Date { d("2026-11-09T09:00:00Z") }
    private var polledAt: Date { d("2026-11-12T10:00:00Z") }

    private func reading(start: Date?, asOf: Date? = nil, named: Bool = true,
                         weekly: Bool = true) -> QuotaSnapshot {
        let rows = named
            ? [WeeklySplit.Row(key: "claude_code", displayName: nil, percentOfLimit: 31,
                               percentOfUsage: 74)!]
            : []
        return QuotaSnapshot(tool: .claude, primaryUsedPct: 12,
                             primaryResetsAt: d("2026-11-12T13:00:00Z"),
                             primaryWindowSeconds: 18_000, secondaryUsedPct: weekly ? 30 : nil,
                             secondaryResetsAt: weekly ? reset : nil, rateLimitReached: false,
                             accountKey: .unidentified,
                             weeklySplit: WeeklySplit(rows: rows, windowStartedAt: start,
                                                      asOf: asOf))
    }

    func testLiveWeeklyStartTakesAValidProvidersStart() {
        let wednesday = d("2026-11-11T09:00:00Z")
        XCTAssertEqual(reading(start: wednesday).liveWeeklyStart(polledAt: polledAt), wednesday)
        XCTAssertEqual(reading(start: wednesday, asOf: wednesday.addingTimeInterval(-60))
            .liveWeeklyStart(polledAt: polledAt), wednesday, "an as-of 60 s early still fits")
    }

    func testLiveWeeklyStartAcceptsSixtySecondsAfterThePollAndNotSixtyOne() {
        let at60 = polledAt.addingTimeInterval(60)
        XCTAssertEqual(reading(start: at60).liveWeeklyStart(polledAt: polledAt), at60)
        let interval = LocalReportPeriod.thisWeek.interval(now: polledAt, calendar: utc,
                                                           currentWeekStart: at60)
        XCTAssertEqual(interval?.duration, 0, "a start ahead of now counts nothing")
        XCTAssertEqual(reading(start: polledAt.addingTimeInterval(61))
            .liveWeeklyStart(polledAt: polledAt), fallback)
    }

    func testLiveWeeklyStartIsJudgedAtThePollNotTheCallersClock() {
        let start = d("2026-11-12T10:01:00Z")   // 60 s after the poll
        let snapshot = reading(start: start)
        XCTAssertEqual(snapshot.liveWeeklyStart(polledAt: polledAt), start)
        XCTAssertEqual(snapshot.liveWeeklyStart(polledAt: polledAt.addingTimeInterval(-1)),
                       fallback, "61 s after an earlier poll")
    }

    func testLiveWeeklyStartFallsBackAtOrAfterTheReset() {
        XCTAssertEqual(reading(start: reset).liveWeeklyStart(polledAt: reset), fallback)
        XCTAssertEqual(reading(start: reset.addingTimeInterval(-1))
            .liveWeeklyStart(polledAt: reset), reset.addingTimeInterval(-1))
    }

    func testLiveWeeklyStartFallsBackWithoutANamedProductRow() {
        XCTAssertEqual(reading(start: d("2026-11-11T09:00:00Z"), named: false)
            .liveWeeklyStart(polledAt: polledAt), fallback)
    }

    func testLiveWeeklyStartFallsBackOnAStaleAsOf() {
        XCTAssertEqual(reading(start: d("2026-11-11T09:00:00Z"), asOf: d("2026-11-10T12:00:00Z"))
            .liveWeeklyStart(polledAt: polledAt), fallback)
        XCTAssertEqual(reading(start: d("2026-11-11T09:00:00Z"),
                               asOf: d("2026-11-11T08:58:59Z"))
            .liveWeeklyStart(polledAt: polledAt), fallback, "61 s before the start")
    }

    func testLiveWeeklyStartWithoutASplitIsResetLessWidth() {
        let plain = QuotaSnapshot(tool: .codex, primaryUsedPct: 40, primaryResetsAt: reset,
                                  primaryWindowSeconds: 604_800, secondaryUsedPct: nil,
                                  secondaryResetsAt: nil, rateLimitReached: false)
        XCTAssertEqual(plain.liveWeeklyStart(polledAt: polledAt), fallback)
        XCTAssertEqual(reading(start: nil).liveWeeklyStart(polledAt: polledAt), fallback)
    }

    func testNoWeeklyWindowHasNoLiveWeeklyStart() {
        XCTAssertNil(reading(start: nil, weekly: false).liveWeeklyStart(polledAt: polledAt))
    }
}
