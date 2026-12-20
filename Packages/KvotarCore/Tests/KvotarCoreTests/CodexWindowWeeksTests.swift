import XCTest
@testable import KvotarCore

/// Codex's weeks are its own weekly windows (docs/spec/plan-check-v2.md, "Weeks"): one period per
/// window with its own start and end, the same dates the popover's `This week` shows; a gap between
/// windows is no period; an early end counts as pressure only on a high reading or a Yes.
final class CodexWindowWeeksTests: PlanCheckTestCase {

    var reader: PlanCheckReader { PlanCheckReader(store: store, table: table) }
    private let weekly = PlanCheckLimit(slot: "secondary", seconds: 604_800)

    /// One Codex weekly window as a test lays it down: readings from `start` until `end` (its
    /// scheduled `reset`, or earlier where it ended early), the weekly at `pct(t)`.
    struct Window {
        let start: TimeInterval
        let reset: TimeInterval
        var end: TimeInterval
        var pct: (TimeInterval) -> Double
        var models: (TimeInterval) -> [M] = { _ in [] }
        init(start: TimeInterval, reset: TimeInterval, end: TimeInterval? = nil,
             pct: @escaping (TimeInterval) -> Double = { _ in 5 },
             models: @escaping (TimeInterval) -> [M] = { _ in [] }) {
            self.start = start
            self.reset = reset
            self.end = end ?? reset
            self.pct = pct
            self.models = models
        }
    }

    /// A reading every `every` seconds from 0 to `to`: inside a window its weekly, between windows
    /// the not-started weekly Codex sends (0 %, no reset) unless `quiet` leaves that time unread.
    private func lay(_ windows: [Window], to: TimeInterval, every: TimeInterval = 4 * 3_600,
                     quiet: [ClosedRange<TimeInterval>] = [], account: AccountKey? = nil) async throws {
        var at: TimeInterval = 0
        while at <= to {
            defer { at += every }
            if let w = windows.first(where: { $0.start <= at && at < $0.end }) {
                try await write(codex(weekly: L(w.pct(at), w.reset), models: w.models(at), account: account, at: at),
                                at: at)
            } else if !quiet.contains(where: { $0.contains(at) }) {
                try await write(codex(weekly: L(0, nil), account: account, at: at), at: at)
            }
        }
    }

    /// Five windows: a gap after the first, an early end in the second.
    private func fiveWindows(early pct: Double = 90, models: [M] = []) -> [Window] {
        let cut = 12 * day - 4 * hour
        let start = 12 * day
        return [Window(start: 0, reset: 7 * day),
                Window(start: 8 * day, reset: 15 * day, end: 12 * day,
                       pct: { t in t >= cut ? pct : 5 },
                       models: { t in t >= cut ? models : [] }),
                Window(start: 12 * day, reset: 19 * day, pct: { t in t == start ? 0 : 10 }),
                Window(start: 19 * day, reset: 26 * day),
                Window(start: 26 * day, reset: 33 * day)]
    }

    // MARK: Fixed periods

    /// The review's case: the same readings read 8 h 25 min apart give the same finished periods,
    /// with the same figures.
    func testTheSameReadingsHoursApartGiveTheSamePastPeriods() async throws {
        try await lay(fiveWindows(), to: 30 * day)
        let a = try await reader.read(tool: .codex, account: codexKey, asOf: date(30 * day + hour))
        let b = try await reader.read(tool: .codex, account: codexKey, asOf: date(30 * day + 9 * hour + 25 * 60))
        let periods = { (r: PlanCheckResult) in r.weeklyHistory.completed.filter { $0.missing == nil }.map(\.period) }
        XCTAssertEqual(periods(a), periods(b))
        XCTAssertEqual(a.weeklyHistory.completed.map(\.atLeast), b.weeklyHistory.completed.map(\.atLeast))
        XCTAssertEqual(a.weeklyHistory.completed.map(\.observed), b.weeklyHistory.completed.map(\.observed))
        // Each period is one window, on its own dates, newest first.
        XCTAssertEqual(periods(a).map { [$0.start, $0.end] },
                       [[time(19 * day), time(26 * day)], [time(12 * day), time(19 * day)],
                        [time(8 * day), time(12 * day)], [time(0), time(7 * day)]])
    }

    /// The open window is `This week`, with the popover's dates.
    func testTheOpenWindowIsThisWeekWithThePopoversDates() async throws {
        let windows = fiveWindows()
        try await lay(windows, to: 30 * day)
        let result = try await reader.read(tool: .codex, account: codexKey, asOf: date(30 * day + hour))
        let open = try XCTUnwrap(result.weeklyHistory.open)
        XCTAssertEqual(open.period.start, time(26 * day))
        XCTAssertEqual(open.period.end, time(33 * day))

        let last = codex(weekly: L(5, 33 * day), at: 30 * day)
        let span = await LocalReportPeriod.thisWeek.span(
            snapshot: last, polledAt: date(30 * day), restored: false, account: codexKey,
            store: store, now: date(30 * day + hour), calendar: Calendar(identifier: .gregorian))
        XCTAssertEqual(span.interval.map { Int($0.start.timeIntervalSince1970) }, open.period.start)
    }

    // MARK: Gaps

    /// Between two windows Kvotar was watching: no use. Unwatched: no reading. Neither is a period.
    func testAGapWatchedAndAGapNotWatched() async throws {
        try await lay(fiveWindows(), to: 30 * day)
        let watched = try await reader.read(tool: .codex, account: codexKey, asOf: date(30 * day + hour))
        let second = try XCTUnwrap(watched.weeklyHistory.completed.first { $0.period.start == time(8 * day) })
        XCTAssertEqual(second.period.gapBefore, .init(seconds: Int(day), watched: true))
        XCTAssertEqual(watched.weeklyHistory.completed.count, 4, "the gap is no period")

        let other = AccountKey(rawValue: "codex:synthetic-quiet")
        try await lay(fiveWindows(), to: 30 * day, quiet: [7 * day...8 * day - 1], account: other)
        let unwatched = try await reader.read(tool: .codex, account: other, asOf: date(30 * day + hour))
        let again = try XCTUnwrap(unwatched.weeklyHistory.completed.first { $0.period.start == time(8 * day) })
        XCTAssertEqual(again.period.gapBefore?.watched, false)
    }

    /// Readings with no window dates give no period, never a made-up rolling week.
    func testReadingsWithNoWindowAreNoPeriod() async throws {
        try await lay([Window(start: 10 * day, reset: 17 * day)], to: 12 * day)
        let result = try await reader.read(tool: .codex, account: codexKey, asOf: date(12 * day + hour))
        XCTAssertTrue(result.weeklyHistory.completed.isEmpty)
        XCTAssertEqual(result.weeklyHistory.open?.period.start, time(10 * day))
    }

    // MARK: Early ends

    private func secondWindow(_ result: PlanCheckResult) throws -> PlanCheckHistory.Week {
        try XCTUnwrap(result.weeklyHistory.completed.first { $0.period.start == time(8 * day) })
    }

    private func answer(_ value: PlanCheckState.ResetAnswer.Value) async throws -> PlanCheckResult {
        let first = try await reader.read(tool: .codex, account: codexKey, asOf: date(30 * day + hour))
        let reset = try XCTUnwrap(first.resets.first { $0.reset.windowEnd != nil }?.reset)
        try await reader.saveResetAnswer(value, for: reset, tool: .codex, account: codexKey,
                                         asOf: date(30 * day + hour))
        return try await reader.read(tool: .codex, account: codexKey, asOf: date(30 * day + hour))
    }

    func testAnEarlyEndAtNinetyPercentWeeklyIsPressure() async throws {
        try await lay(fiveWindows(early: 90), to: 30 * day)
        let result = try await reader.read(tool: .codex, account: codexKey, asOf: date(30 * day + hour))
        let w = try secondWindow(result)
        XCTAssertTrue(w.period.endedEarly)
        XCTAssertEqual(w.period.scheduledEnd, time(15 * day))
        XCTAssertTrue(w.rescued)
        let end = try XCTUnwrap(result.resets.first { $0.reset.windowEnd != nil }?.reset.windowEnd)
        XCTAssertEqual(end.limit, weekly)
        XCTAssertEqual(end.percent, 90)
        XCTAssertTrue(end.pressure)
    }

    func testAnEarlyEndWithAModelAtNinetySevenIsPressureNamingTheModel() async throws {
        let model = M(key: "m", used: 97, reset: 15 * day)
        try await lay(fiveWindows(early: 40, models: [model]), to: 30 * day)
        let result = try await reader.read(tool: .codex, account: codexKey, asOf: date(30 * day + hour))
        XCTAssertTrue(try secondWindow(result).rescued)
        let end = try XCTUnwrap(result.resets.first { $0.reset.windowEnd != nil }?.reset.windowEnd)
        XCTAssertEqual(end.limit.model, "m")
        XCTAssertEqual(end.percent, 97)
    }

    func testAnEarlyEndAtTwelvePercentWithNoAnswerIsNeither() async throws {
        try await lay(fiveWindows(early: 12), to: 30 * day)
        let result = try await reader.read(tool: .codex, account: codexKey, asOf: date(30 * day + hour))
        let w = try secondWindow(result)
        XCTAssertTrue(w.period.endedEarly)
        XCTAssertFalse(w.rescued)
        XCTAssertFalse(w.possiblyRescued)
        XCTAssertEqual(result.resets.first { $0.reset.windowEnd != nil }?.asks, true)
    }

    func testAnEarlyEndAtTwelvePercentWithYesIsPressure() async throws {
        try await lay(fiveWindows(early: 12), to: 30 * day)
        let result = try await answer(.confirmed)
        XCTAssertTrue(try secondWindow(result).rescued)
    }

    func testAnEarlyEndAtNinetyPercentWithNoIsNeverPressure() async throws {
        try await lay(fiveWindows(early: 90), to: 30 * day)
        let result = try await answer(.denied)
        let w = try secondWindow(result)
        XCTAssertFalse(w.rescued)
        XCTAssertFalse(w.possiblyRescued)
    }

    /// Two early ends at 90 % in the latest four finished windows: the weekly limit keeps running
    /// out, counted on windows.
    func testRecurrenceCountsPressureInTheLatestFourFinishedWindows() async throws {
        let lead = 4 * hour
        let high = { (t: TimeInterval, end: TimeInterval) -> Double in t >= end - lead ? 92 : 30 }
        let (five, sixteen) = (5 * day, 16 * day)
        try await lay([Window(start: 0, reset: 7 * day, end: 5 * day, pct: { high($0, five) }),
                       Window(start: 5 * day, reset: 12 * day),
                       Window(start: 12 * day, reset: 19 * day, end: 16 * day, pct: { high($0, sixteen) }),
                       Window(start: 16 * day, reset: 23 * day),
                       Window(start: 23 * day, reset: 30 * day)], to: 25 * day)
        let result = try await reader.read(tool: .codex, account: codexKey, asOf: date(25 * day + hour))
        guard case .weeklyKeepsRunningOut(let weeks, _) = result.conclusion else {
            return XCTFail("\(result.conclusion)")
        }
        XCTAssertEqual(weeks, 2)
    }

    // MARK: Fit and Compare

    /// Room to spare reads eight windows that ran their full length: a short window between them,
    /// whatever it read, is neither room nor its absence.
    func testRoomToSpareIgnoresAShortWindow() async throws {
        var windows: [Window] = []
        var start: TimeInterval = 0
        for k in 0..<11 {
            if k == 4 {
                let cut = start + 3 * day - 4 * hour
                windows.append(Window(start: start, reset: start + 7 * day, end: start + 3 * day,
                                      pct: { t in t >= cut ? 30 : 0 }))
                start += 3 * day
            } else {
                windows.append(Window(start: start, reset: start + 7 * day))
                start += 7 * day
            }
        }
        try await lay(windows, to: start - 6 * day)
        let result = try await reader.read(tool: .codex, account: codexKey, asOf: date(start - 6 * day + hour))
        guard case .roomToSpare = result.conclusion else { return XCTFail("\(result.conclusion)") }
    }

    /// A plan that fits says so from windows that ran their full length: a short window's figure
    /// is shown, but never the busiest week of a fit.
    func testCompareFitsOnFullWindowsOnly() async throws {
        try await lay(fiveWindows(early: 40), to: 30 * day)
        let result = try await reader.read(tool: .codex, account: codexKey, asOf: date(30 * day + hour))
        let compared = result.compare(target: .custom(percent: 50), range: .four, table: table)
        guard case .fits(let busiest?) = compared.outcome else { return XCTFail("\(compared.outcome)") }
        XCTAssertTrue(busiest.period.isFull)
        XCTAssertTrue(compared.weeks.contains { !$0.period.isFull }, "the short window is still shown")
    }

    /// Compare plans' 4, 8 and 12 are finished windows, on their own dates.
    func testCompareRangesAreWindows() async throws {
        try await lay(fiveWindows(early: 12), to: 30 * day)
        let result = try await reader.read(tool: .codex, account: codexKey, asOf: date(30 * day + hour))
        let four = result.compare(target: .custom(percent: 75), range: .four, table: table)
        let periods = Array(Set(four.weeks.filter { $0.limit == self.weekly }.map(\.period)))
            .sorted { $0.start > $1.start }
        XCTAssertEqual(periods.map(\.start), [time(19 * day), time(12 * day), time(8 * day), time(0)])
        XCTAssertEqual(periods.map(\.end), [time(26 * day), time(19 * day), time(12 * day), time(7 * day)])
    }
}
