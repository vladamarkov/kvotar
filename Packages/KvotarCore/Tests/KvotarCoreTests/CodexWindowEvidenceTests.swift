import XCTest
import GRDB
@testable import KvotarCore

/// Review c5-1's cases, each through the store as the poll and the reports leave it: which
/// windows a verdict may rest on, how each early end is classified (docs/spec/plan-check-v2.md,
/// "Weeks"), and that the popover and Plan check give one window the same dates.
final class CodexWindowEvidenceTests: PlanCheckTestCase {

    var reader: PlanCheckReader { PlanCheckReader(store: store, table: table) }
    private let weekly = PlanCheckLimit(slot: "secondary", seconds: 604_800)

    private func sql(_ text: String, _ arguments: StatementArguments = []) async throws {
        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: text, arguments: arguments) }
        }
    }

    /// One Codex reading at `t`: the weekly at `pct`, due `reset` (nil: no window running).
    private func at(_ t: TimeInterval, _ pct: Double, _ reset: TimeInterval?, models: [M] = [],
                    five: L? = nil, saved: SavedResets? = nil, account: AccountKey? = nil) async throws {
        try await write(codex(five: five, weekly: reset == nil && pct < 0 ? nil : L(pct, reset),
                              models: models, account: account, saved: saved, at: t), at: t)
    }

    private func read(_ t: TimeInterval, account: AccountKey? = nil) async throws -> PlanCheckResult {
        try await reader.read(tool: .codex, account: account ?? codexKey, asOf: date(t),
                              calendar: MonthlyRecord.utc)
    }

    private func row(_ result: PlanCheckResult, from start: TimeInterval) throws -> PlanCheckHistory.Week {
        try XCTUnwrap((result.weeklyHistory.completed + [result.weeklyHistory.open].compactMap { $0 })
            .first { $0.period.start == time(start) }, "no window from \(start / day) days")
    }

    /// OpenAI's saved report of one week, as the history reply leaves it.
    private func report(start: TimeInterval, end: TimeInterval, id: String = "p-1") async throws {
        try await sql("""
            INSERT INTO codex_week_reports (account_key, period_id, plan, starts_at, ends_at,
                window_seconds, has_surface_group, read_at) VALUES (?, ?, 'plus', ?, ?, 604800, 0, ?)
            """, [codexKey.rawValue, id, Double(time(start)), Double(time(end)), Double(time(end + day))])
    }

    // MARK: 1. Fit rests on full windows only

    /// Windows start on days 0, 3 and 6, each due seven days later, 0 % at each start and 12 %
    /// after: on day 7 both finished windows are short, so nothing fits and Compare gives the
    /// minimum.
    func testTwoShortWindowsNeverProveFit() async throws {
        for t in stride(from: 0, through: 7 * day, by: 4 * hour) {
            let start = t >= 6 * day ? 6 * day : t >= 3 * day ? 3 * day : 0
            try await at(t, t == start ? 0 : 12, start + 7 * day)
        }
        let result = try await read(7 * day + hour)
        XCTAssertEqual(result.weeklyHistory.completed.map(\.period.isFull), [false, false])
        guard case .tooEarly = result.conclusion else { return XCTFail("\(result.conclusion)") }
        let compared = result.compare(target: .custom(percent: 50), range: .four, table: table)
        guard case .demandUnknown = compared.outcome else { return XCTFail("\(compared.outcome)") }
    }

    /// The coordinator's case: every finished window ended early, the first at 90 %: no fit.
    func testOnlyEarlyEndedWindowsGiveNoFit() async throws {
        let ends: [(start: TimeInterval, cut: TimeInterval, high: Double)] =
            [(0, 3 * day, 90), (3 * day, 6 * day, 39), (6 * day, 9 * day, 12)]
        for t in stride(from: 0, through: 10 * day, by: 4 * hour) {
            if let w = ends.first(where: { $0.start <= t && t < $0.cut }) {
                try await at(t, t >= w.cut - 4 * hour ? w.high : (t == w.start ? 0 : 5), w.start + 7 * day)
            } else {
                try await at(t, t == 9 * day ? 0 : 5, 16 * day)
            }
        }
        let result = try await read(10 * day)
        XCTAssertEqual(result.weeklyHistory.completed.count, 3)
        XCTAssertTrue(try row(result, from: 0).rescued, "90 % just before the end")
        switch result.conclusion {
        case .fits, .fitsButTight, .roomToSpare, .oftenTight:
            XCTFail("\(result.conclusion)")
        default: break
        }
    }

    // MARK: 3. Every early end is classified

    /// The weekly at 3 %, a model at 97 % two minutes before day 4, both due day 7; then both 0 %
    /// due day 11. The weekly drop is too small to be a reset step, but the window ended early.
    func testAModelHighJustBeforeAnEarlyEndIsPressureWithoutAWeeklyFall() async throws {
        let cut = 4 * day
        for t in stride(from: 0, through: cut - 4 * hour, by: 4 * hour) {
            try await at(t, 3, 7 * day, models: [M(key: "m", used: 50, reset: 7 * day)])
        }
        try await at(cut - 120, 3, 7 * day, models: [M(key: "m", used: 97, reset: 7 * day)])
        for t in stride(from: cut, through: 9 * day, by: 4 * hour) {
            try await at(t, 0, 11 * day, models: [M(key: "m", used: 0, reset: 11 * day)])
        }
        let result = try await read(9 * day + hour)
        let first = try row(result, from: 0)
        XCTAssertTrue(first.period.endedEarly)
        XCTAssertEqual(first.period.end, time(cut))
        XCTAssertTrue(first.rescued)
        let event = try XCTUnwrap(result.resets.first { $0.reset.windowEnd != nil })
        XCTAssertEqual(event.reset.windowEnd?.limit.model, "m")
        XCTAssertEqual(event.reset.windowEnd?.percent, 97)
        XCTAssertTrue(event.asks, "the account reset is asked about")
        XCTAssertEqual(event.reset.markAt, time(cut - 120))
    }

    /// A saved report says the window ended on day 4; the weekly read 92 % two minutes before;
    /// the next poll came on day 8, after the old deadline.
    func testASavedReportsEarlyEndIsClassifiedFromTheReadingBeforeIt() async throws {
        for t in stride(from: 0, through: 4 * day - 4 * hour, by: 4 * hour) { try await at(t, 50, 7 * day) }
        try await at(4 * day - 120, 92, 7 * day)
        for t in stride(from: 8 * day, through: 9 * day, by: 4 * hour) { try await at(t, 5, 11 * day) }
        try await report(start: 0, end: 4 * day)
        let result = try await read(9 * day + hour)
        let first = try row(result, from: 0)
        XCTAssertEqual(first.period.end, time(4 * day))
        XCTAssertTrue(first.period.endedEarly)
        XCTAssertTrue(first.rescued)
        XCTAssertEqual(result.resets.first { $0.reset.windowEnd != nil }?.reset.windowEnd?.percent, 92)
    }

    // MARK: 4. Older readings follow the same rule

    /// Older readings of the same plan at 92 % just before days 4 and 8, then 0 % with the
    /// deadline moving from day 7 to 11 to 15; the first live reading on day 9. Both windows
    /// ended early under pressure: the weekly limit keeps getting tight, each question in its own
    /// window, and a No reaches the older calculation.
    func testOlderEarlyEndsFollowTheWindowRule() async throws {
        let rollup = time(0.5 * day)
        try await sql("""
            INSERT INTO history_rollups (tool, hour_start, snapshot_count, plan_type, last_polled_at,
                account_key) VALUES ('codex', ?, 1, 'plus', ?, ?)
            """, [rollup - rollup % 3_600, rollup, codexKey.rawValue])
        func older(_ t: TimeInterval, _ used: Double, _ reset: TimeInterval) async throws {
            try await sql("""
                INSERT INTO quota_series (tool, polled_at, primary_used_pct, primary_resets_at,
                    primary_window_seconds, secondary_used_pct, secondary_resets_at,
                    secondary_window_seconds, account_key) VALUES ('codex', ?, 5, ?, 18000, ?, ?, 604800, ?)
                """, [time(t), time(t + 5 * hour), used, time(reset), codexKey.rawValue])
        }
        for t in stride(from: day, through: 4 * day - 4 * hour, by: 4 * hour) { try await older(t, 30, 7 * day) }
        try await older(4 * day - 120, 92, 7 * day)
        for t in stride(from: 4 * day, through: 8 * day - 4 * hour, by: 4 * hour) {
            try await older(t, t == 4 * day ? 0 : 30, 11 * day)
        }
        try await older(8 * day - 120, 92, 11 * day)
        for t in stride(from: 8 * day, through: 9 * day - 4 * hour, by: 4 * hour) {
            try await older(t, t == 8 * day ? 0 : 10, 15 * day)
        }
        for t in stride(from: 9 * day, through: 12 * day, by: 4 * hour) {
            try await at(t, 10, 15 * day, five: L(5, t + 5 * hour))
        }
        try await sql("UPDATE known_accounts SET plan_type = 'plus' WHERE account_key = ?", [codexKey.rawValue])

        let result = try await read(12 * day)
        XCTAssertTrue(try row(result, from: 0).rescued)
        XCTAssertTrue(try row(result, from: 4 * day).rescued)
        guard case .weeklyKeepsRunningOut(let weeks, 0) = result.conclusion else {
            return XCTFail("\(result.conclusion)")
        }
        XCTAssertEqual(weeks, 2)
        let ends = result.resets.filter { $0.reset.windowEnd != nil }
        XCTAssertEqual(ends.map(\.reset.markAt), [time(4 * day - 120), time(8 * day - 120)],
                       "each question in the window it ended")

        try await reader.saveResetAnswer(.denied, for: ends[0].reset, tool: .codex, account: codexKey,
                                         asOf: date(12 * day))
        let after = try await read(12 * day)
        XCTAssertFalse(try row(after, from: 0).rescued)
        XCTAssertFalse(try row(after, from: 0).tight, "No: the provider reset it, never pressure")
        XCTAssertTrue(try row(after, from: 4 * day).rescued)
    }

    // MARK: 5. A saved-reset count is proof of use, never pressure on its own

    /// A count of 2 before and after a 92 % early end: pressure on the reading, asked, and Yes
    /// keeps it pressure.
    func testAnUnchangedCountDoesNotOverruleAHighReadingOrAYes() async throws {
        let two = SavedResets(count: 2, complete: true)
        for t in stride(from: 0, through: 4 * day - 4 * hour, by: 4 * hour) { try await at(t, 50, 7 * day, saved: two) }
        try await at(4 * day - 120, 92, 7 * day, saved: two)
        for t in stride(from: 4 * day, through: 6 * day, by: 4 * hour) { try await at(t, 0, 11 * day, saved: two) }
        var result = try await read(6 * day)
        XCTAssertTrue(try row(result, from: 0).rescued)
        let event = try XCTUnwrap(result.resets.first { $0.reset.windowEnd != nil })
        XCTAssertTrue(event.asks)
        try await reader.saveResetAnswer(.confirmed, for: event.reset, tool: .codex, account: codexKey,
                                         asOf: date(6 * day))
        result = try await read(6 * day)
        XCTAssertTrue(try row(result, from: 0).rescued)
    }

    /// A count of 2 then 1 two minutes apart, the weekly at 12 %, no model, no answer: a saved
    /// reset was used, but nothing was high and nobody said Yes, so it is no pressure.
    func testAProvenCountAloneIsNoPressure() async throws {
        for t in stride(from: 0, through: 4 * day - 4 * hour, by: 4 * hour) {
            try await at(t, 12, 7 * day, saved: SavedResets(count: 2, complete: true))
        }
        try await at(4 * day - 120, 12, 7 * day, saved: SavedResets(count: 2, complete: true))
        for t in stride(from: 4 * day, through: 6 * day, by: 4 * hour) {
            try await at(t, 0, 11 * day, saved: SavedResets(count: 1, complete: true))
        }
        let result = try await read(6 * day)
        let first = try row(result, from: 0)
        XCTAssertTrue(first.period.endedEarly)
        XCTAssertFalse(first.rescued)
        let end = try XCTUnwrap(result.resets.first { $0.reset.windowEnd != nil }?.reset)
        XCTAssertEqual(end.savedReset, .proven)
        XCTAssertEqual(end.windowEnd?.pressure, false)
    }

    /// Three windows ended on their third day at 92 %, each answered No: neither rescued nor
    /// tight.
    func testANoClearsTheTightReadingBeforeTheEnd() async throws {
        let cuts: [TimeInterval] = [3 * day, 6 * day, 9 * day]
        for t in stride(from: 0, through: 10 * day, by: 4 * hour) {
            let start = cuts.last { $0 <= t } ?? 0
            let cut = cuts.first { $0 > t }
            let pct: Double = t == start ? 0 : (cut.map { t >= $0 - 4 * hour } ?? false) ? 92 : 30
            try await at(t, pct, start + 7 * day)
        }
        var result = try await read(10 * day)
        XCTAssertEqual(result.resets.filter { $0.reset.windowEnd != nil }.count, 3)
        for event in result.resets where event.reset.windowEnd != nil {
            try await reader.saveResetAnswer(.denied, for: event.reset, tool: .codex, account: codexKey,
                                             asOf: date(10 * day))
        }
        result = try await read(10 * day)
        for start in [0, 3 * day, 6 * day] {
            let w = try row(result, from: start)
            XCTAssertFalse(w.rescued)
            XCTAssertFalse(w.tight)
        }
        XCTAssertEqual(result.evidence.weeks.limit(weekly)?.weeks.compactMap(\.mark), [])
    }

    // MARK: 6. Finished windows keep their dates; answers last while their window is read

    /// 92 % on day 3 at +22 h, due day 7; then readings with no window on day 4 and two hours
    /// later; the next windows start on days 13 and 96. Read an hour either side of day 97, the
    /// finished windows are the same.
    func testAFinishedWindowNeverMovesAsItsReadingsAgeOut() async throws {
        try await at(3 * day + 22 * hour, 92, 7 * day)
        try await at(4 * day, 0, nil)
        try await at(4 * day + 2 * hour, 0, nil)
        for t in stride(from: 13 * day, through: 15 * day, by: 4 * hour) { try await at(t, 5, 20 * day) }
        for t in stride(from: 96 * day, through: 97 * day + hour, by: 4 * hour) { try await at(t, 5, 103 * day) }
        let a = try await read(97 * day - hour)
        let b = try await read(97 * day + hour)
        let shown = { (r: PlanCheckResult) in r.weeklyHistory.completed.map { [$0.period.start, $0.period.end] } }
        XCTAssertEqual(shown(a), shown(b))
        XCTAssertEqual(a.weeklyHistory.completed.map(\.observed), b.weeklyHistory.completed.map(\.observed))
    }

    /// A No to a 92 % early end holds as long as its window is read, also past 91 days after the
    /// reset, and ends once the window leaves.
    func testAnAnswerLastsWhileItsWindowIsRead() async throws {
        let start = 10 * day
        let cut = start + 12 * hour
        for t in stride(from: start, through: cut - 4 * hour, by: 4 * hour) { try await at(t, 30, start + 7 * day) }
        try await at(cut - 120, 92, start + 7 * day)
        for t in stride(from: cut, through: 11 * day, by: 4 * hour) { try await at(t, t == cut ? 0 : 10, cut + 7 * day) }
        let first = try await read(11 * day)
        let event = try XCTUnwrap(first.resets.first { $0.reset.windowEnd != nil })
        try await reader.saveResetAnswer(.denied, for: event.reset, tool: .codex, account: codexKey,
                                         asOf: date(11 * day))
        for t in stride(from: 100 * day, through: 102 * day, by: 4 * hour) { try await at(t, 5, 107 * day) }

        let later = try await read(102 * day)
        XCTAssertFalse(try row(later, from: start).rescued, "still answered No")
        XCTAssertEqual(later.state.resetAnswers?.first?.ended, false)

        try await at(104 * day, 5, 107 * day)
        let gone = try await read(104 * day)
        XCTAssertNil(gone.weeklyHistory.completed.first { $0.period.start == time(start) })
        XCTAssertEqual(gone.state.resetAnswers?.first?.ended, true)
    }

    // MARK: 7. No weekly window, no week

    /// A Plus account that sends only 5-hour readings, at 10 % every four hours for 16 days: no
    /// Codex window is known, so there are no periods to move, and nothing fits.
    func testOnlyFiveHourReadingsGiveNoWeeks() async throws {
        for t in stride(from: 0, through: 16 * day, by: 4 * hour) {
            try await write(codex(five: L(10, t + 5 * hour), at: t), at: t)
        }
        let a = try await read(16 * day + hour)
        let b = try await read(16 * day + 9 * hour + 25 * 60)
        XCTAssertEqual(a.evidence.weeks.accountWeeks, [])
        XCTAssertEqual(b.evidence.weeks.accountWeeks, [])
        XCTAssertEqual(a.conclusion, b.conclusion)
        if case .fits = a.conclusion { XCTFail("no window, no fit") }
    }

    /// The same 5-hour readings with two saved reports for days 0–7 and 7–14: report dates alone
    /// give no watched week, so nothing fits (review c8, Must fix 1).
    func testReportsWithNoWeeklyReadingGiveNoWeeks() async throws {
        for t in stride(from: 0, through: 16 * day, by: 4 * hour) {
            try await write(codex(five: L(10, t + 5 * hour), at: t), at: t)
        }
        try await report(start: 0, end: 7 * day, id: "p-1")
        try await report(start: 7 * day, end: 14 * day, id: "p-2")
        let result = try await read(16 * day + hour)
        XCTAssertEqual(result.evidence.weeks.accountWeeks, [])
        if case .fits = result.conclusion { XCTFail("report dates alone gave \(result.conclusion)") }
        guard case .tooEarly = result.conclusion else { return XCTFail("\(result.conclusion)") }
    }

    // MARK: 8. The popover's dates

    /// A replacement starts at 08:00 UTC and is first polled at 08:10: both the popover's `Last
    /// week` and Plan check end the old window at 08:10, and `This week` starts at 08:00.
    func testAReplacedWindowEndsWhereThePopoverEndsIt() async throws {
        for t in stride(from: 0, through: 3 * day - 4 * hour, by: 4 * hour) { try await at(t, 5, 7 * day) }
        let first = 3 * day + 10 * 60
        try await at(first, 0, 10 * day)
        let now = date(3 * day + hour)
        let result = try await read(3 * day + hour)
        let last = codex(weekly: L(0, 10 * day), at: first)
        let calendar = Calendar(identifier: .gregorian)
        let lastWeek = await LocalReportPeriod.lastWeek.span(
            snapshot: last, polledAt: date(first), restored: false, account: codexKey, store: store,
            now: now, calendar: calendar).interval
        let thisWeek = await LocalReportPeriod.thisWeek.span(
            snapshot: last, polledAt: date(first), restored: false, account: codexKey, store: store,
            now: now, calendar: calendar).interval
        let old = try XCTUnwrap(result.weeklyHistory.completed.first)
        XCTAssertEqual(old.period.end, time(first))
        XCTAssertEqual(lastWeek.map { Int($0.end.timeIntervalSince1970) }, old.period.end)
        XCTAssertEqual(lastWeek.map { Int($0.start.timeIntervalSince1970) }, old.period.start)
        XCTAssertEqual(thisWeek.map { Int($0.start.timeIntervalSince1970) }, result.weeklyHistory.open?.period.start)
        XCTAssertEqual(result.weeklyHistory.open?.period.start, time(3 * day))
    }

    /// Two distinct weekly resets 90 s apart, polled at +60 s and +120 s: the popover has both
    /// windows, and so does Plan check, `This week` included.
    func testResetsNinetySecondsApartAreTwoWindows() async throws {
        try await at(60, 5, 7 * day)
        try await at(120, 5, 7 * day + 90)
        let now = date(180)
        let result = try await read(180)
        let snapshot = codex(weekly: L(5, 7 * day + 90), at: 120)
        let calendar = Calendar(identifier: .gregorian)
        let lastWeek = await LocalReportPeriod.lastWeek.span(
            snapshot: snapshot, polledAt: date(120), restored: false, account: codexKey, store: store,
            now: now, calendar: calendar).interval
        let thisWeek = await LocalReportPeriod.thisWeek.span(
            snapshot: snapshot, polledAt: date(120), restored: false, account: codexKey, store: store,
            now: now, calendar: calendar).interval
        let open = try XCTUnwrap(result.weeklyHistory.open)
        XCTAssertEqual(thisWeek.map { Int($0.start.timeIntervalSince1970) }, open.period.start)
        let old = try XCTUnwrap(result.weeklyHistory.completed.first)
        XCTAssertEqual(lastWeek.map { Int($0.start.timeIntervalSince1970) }, old.period.start)
        XCTAssertEqual(lastWeek.map { Int($0.end.timeIntervalSince1970) }, old.period.end)
    }

    // MARK: 9. A gap nobody watched

    /// Polls up to day 6, then none until day 8; the old deadline is day 7 and the next window
    /// begins eight hours later: nothing was read around the gap, so it is `No reading`.
    func testAGapWithNoReadingAroundItIsNotWatched() async throws {
        for t in stride(from: 0, through: 6 * day, by: 4 * hour) { try await at(t, 5, 7 * day) }
        for t in stride(from: 8 * day, through: 9 * day, by: 4 * hour) { try await at(t, 5, 14 * day + 8 * hour) }
        let result = try await read(9 * day + hour)
        let open = try XCTUnwrap(result.weeklyHistory.open)
        XCTAssertEqual(open.period.start, time(7 * day + 8 * hour))
        XCTAssertEqual(open.period.gapBefore, .init(seconds: Int(8 * hour), watched: false))
    }

    // MARK: 10. A model's own reset inside the window

    /// The account window runs days 0 to 7, watched. A model at 5 % is last read on day 1 before
    /// its day-3 reset, and next on day 6 at +20 h, due day 10: its week is not covered.
    func testAModelsUnwatchedResetLeavesItsWeekUncovered() async throws {
        for t in stride(from: 0, through: 7 * day + hour, by: 4 * hour) {
            let models: [M] = t <= day ? [M(key: "m", used: 5, reset: 3 * day)]
                : t >= 6 * day + 20 * hour ? [M(key: "m", used: 5, reset: 10 * day)] : []
            try await at(t, 5, t >= 7 * day ? 14 * day : 7 * day, models: models)
        }
        let result = try await read(7 * day + 2 * hour)
        let model = try XCTUnwrap(result.weeklyHistory.limits.first { $0.limit.model == "m" })
        let week = try XCTUnwrap(model.completed.first { $0.period.start == time(0) })
        XCTAssertFalse(week.covered)
        XCTAssertTrue(try row(result, from: 0).covered, "the account limit was watched")
    }

    // MARK: Review c5-2: each reading and each end in the one window it belongs to

    /// Case 8 with 92 % at 08:05 on the old deadline, the replacement started at 08:00 and first
    /// polled at 08:10; then the replacement itself ends early at 5 %. The overlap's reading is the
    /// old window's alone: one pressure window, and the replacement peaks at 5 %.
    func testAReadingInTheOverlapBelongsToTheWindowOfItsDeadline() async throws {
        for t in stride(from: 0, through: 3 * day - 4 * hour, by: 4 * hour) { try await at(t, 50, 7 * day) }
        try await at(3 * day + 5 * 60, 92, 7 * day)
        for t in stride(from: 3 * day + 10 * 60, through: 5 * day, by: 4 * hour) {
            try await at(t, t == 3 * day + 10 * 60 ? 0 : 5, 10 * day)
        }
        let cut = 5 * day + 6 * hour + 10 * 60
        for t in stride(from: cut, through: 6 * day, by: 4 * hour) { try await at(t, 0, 12 * day + 6 * hour) }
        let result = try await read(6 * day)
        let old = try row(result, from: 0)
        let replacement = try row(result, from: 3 * day)
        XCTAssertEqual(old.period.end, time(3 * day + 10 * 60), "the popover's dates stay")
        XCTAssertTrue(old.rescued)
        XCTAssertFalse(replacement.rescued, "one early end, counted once")
        XCTAssertEqual(replacement.observed, 5)
        XCTAssertTrue(replacement.period.endedEarly)
        let ends = result.resets.filter { $0.reset.windowEnd != nil }
        XCTAssertEqual(ends.map { $0.reset.windowEnd?.percent }, [92, 5])
        let marks = result.evidence.weeks.limit(weekly)?.weeks.filter { $0.mark != nil }.map(\.week.start)
        XCTAssertEqual(marks, [time(0)])
    }

    /// 92 % two minutes before day 4, due day 7; a saved report ends the window on day 4; No on
    /// day 5. The poll on day 8 neither undoes the No nor moves the end past the old deadline.
    func testALaterPollKeepsTheAnswerToAWindowsEnd() async throws {
        for t in stride(from: 0, through: 4 * day - 4 * hour, by: 4 * hour) { try await at(t, 50, 7 * day) }
        try await at(4 * day - 120, 92, 7 * day)
        try await report(start: 0, end: 4 * day)
        let before = try await read(5 * day)
        let event = try XCTUnwrap(before.resets.first { $0.reset.windowEnd != nil })
        XCTAssertEqual(event.reset.at, time(4 * day))
        try await reader.saveResetAnswer(.denied, for: event.reset, tool: .codex, account: codexKey,
                                         asOf: date(5 * day))
        let hourLater = try await read(5 * day + hour)
        XCTAssertFalse(try row(hourLater, from: 0).rescued)

        for t in stride(from: 8 * day, through: 9 * day, by: 4 * hour) { try await at(t, 5, 11 * day) }
        let later = try await read(9 * day)
        XCTAssertFalse(try row(later, from: 0).rescued, "still answered No")
        let same = try XCTUnwrap(later.resets.first { $0.reset.windowEnd != nil })
        XCTAssertEqual(same.answer, .denied)
        XCTAssertFalse(same.asks)
        XCTAssertEqual(same.reset.at, time(4 * day), "the recorded end, not the next poll")
        XCTAssertEqual(later.state.resetAnswers?.first?.ended, false)
    }

    /// A window ended early on day 4 with a fall at 92 % and the No given; read on day 95 the
    /// window is gone, and its fall is asked nowhere, also not in the window after it.
    func testAFallWhoseWindowIsGoneIsAskedNowhere() async throws {
        for t in stride(from: 0, through: 4 * day - 4 * hour, by: 4 * hour) { try await at(t, 30, 7 * day) }
        try await at(4 * day - 120, 92, 7 * day)
        for t in stride(from: 4 * day, through: 5 * day, by: 4 * hour) { try await at(t, t == 4 * day ? 0 : 5, 11 * day) }
        let first = try await read(5 * day)
        let event = try XCTUnwrap(first.resets.first { $0.reset.windowEnd != nil })
        try await reader.saveResetAnswer(.denied, for: event.reset, tool: .codex, account: codexKey,
                                         asOf: date(5 * day))
        for t in stride(from: 94 * day, through: 95 * day, by: 4 * hour) { try await at(t, 5, 100 * day) }
        let later = try await read(95 * day)
        XCTAssertNotNil(later.weeklyHistory.completed.first { $0.period.start == time(4 * day) })
        XCTAssertEqual(later.resets.filter { $0.reset.limit == weekly }.map(\.reset.before), [])
    }

    // MARK: Review c5-3: one event once, an older reset kept, one end one date

    /// The overlap case with 100 % at 08:05 on the old deadline: SQLite gives both windows the
    /// same hit. It is the old window's alone, also in the request.
    func testARunOutInTheOverlapCountsOnceAcrossBothWindows() async throws {
        for t in stride(from: 0, through: 3 * day - 4 * hour, by: 4 * hour) { try await at(t, 50, 7 * day) }
        try await at(3 * day + 5 * 60, 100, 7 * day)
        for t in stride(from: 3 * day + 10 * 60, through: 5 * day, by: 4 * hour) {
            try await at(t, t == 3 * day + 10 * 60 ? 0 : 5, 10 * day)
        }
        let cut = 5 * day + 6 * hour + 10 * 60
        for t in stride(from: cut, through: 6 * day, by: 4 * hour) { try await at(t, 0, 12 * day + 6 * hour) }
        let result = try await read(6 * day)
        let old = try row(result, from: 0)
        let replacement = try row(result, from: 3 * day)
        XCTAssertNotNil(old.hit)
        XCTAssertNil(replacement.hit, "the run-out is the old window's")
        XCTAssertEqual(replacement.datedHits, [])
        XCTAssertEqual(replacement.observed, 5)
        let filled = result.requestFacts.first { $0.limit == weekly }?.filled.map(\.start)
        XCTAssertEqual(filled, [time(0)], "one filled window in the request")
    }

    /// Older weekly readings of the same plan at 84 % on day 1 and 5 % on day 2, both due day 7;
    /// live readings from day 3 at 10 % with that deadline. The fall is in a week still on screen,
    /// so its question stays on day 6 and on day 8.
    func testAnOlderResetInAWeekStillOnScreenStaysVisible() async throws {
        let rollup = time(0.5 * day)
        try await sql("""
            INSERT INTO history_rollups (tool, hour_start, snapshot_count, plan_type, last_polled_at,
                account_key) VALUES ('codex', ?, 1, 'plus', ?, ?)
            """, [rollup - rollup % 3_600, rollup, codexKey.rawValue])
        for (t, used) in [(day, 84.0), (2 * day, 5.0)] {
            try await sql("""
                INSERT INTO quota_series (tool, polled_at, primary_used_pct, primary_resets_at,
                    primary_window_seconds, secondary_used_pct, secondary_resets_at,
                    secondary_window_seconds, account_key) VALUES ('codex', ?, 5, ?, 18000, ?, ?, 604800, ?)
                """, [time(t), time(t + 5 * hour), used, time(7 * day), codexKey.rawValue])
        }
        for t in stride(from: 3 * day, through: 6 * day, by: 4 * hour) { try await at(t, 10, 7 * day) }
        try await sql("UPDATE known_accounts SET plan_type = 'plus' WHERE account_key = ?", [codexKey.rawValue])
        let sixth = try await read(6 * day)
        XCTAssertEqual(sixth.resets.filter { $0.reset.limit == weekly }.map(\.reset.before), [time(day)])
        XCTAssertEqual(sixth.resets.filter { $0.reset.limit == weekly }.map(\.asks), [true], "the question stays")

        for t in stride(from: 7 * day, through: 8 * day, by: 4 * hour) { try await at(t, t == 7 * day ? 0 : 2, 14 * day) }
        let eighth = try await read(8 * day)
        XCTAssertEqual(eighth.resets.filter { $0.reset.limit == weekly }.map(\.reset.before), [time(day)])
        XCTAssertEqual(eighth.resets.filter { $0.reset.limit == weekly }.map(\.asks), [true])
    }

    /// The later-poll case with the next poll on day 6 at 0 % and no window running, before the
    /// day-7 deadline: the event keeps the recorded end, day 4, and the No stays.
    func testAPollBeforeTheDeadlineKeepsTheRecordedEnd() async throws {
        for t in stride(from: 0, through: 4 * day - 4 * hour, by: 4 * hour) { try await at(t, 50, 7 * day) }
        try await at(4 * day - 120, 92, 7 * day)
        try await report(start: 0, end: 4 * day)
        let before = try await read(5 * day)
        let event = try XCTUnwrap(before.resets.first { $0.reset.windowEnd != nil })
        try await reader.saveResetAnswer(.denied, for: event.reset, tool: .codex, account: codexKey,
                                         asOf: date(5 * day))
        try await at(6 * day, 0, nil)
        let later = try await read(6 * day + hour)
        let same = try XCTUnwrap(later.resets.first { $0.reset.windowEnd != nil })
        XCTAssertEqual(same.answer, .denied)
        XCTAssertEqual(try row(later, from: 0).period.end, time(4 * day))
        XCTAssertEqual(same.reset.at, time(4 * day), "one end, one date")
    }

    /// Case 3 with the model at 40 % four hours before the end, and two minutes before it the
    /// weekly deadline without a percent and the model at 97 %: each limit's last usable reading
    /// in the window decides.
    func testEachLimitsLastReadingInTheWindowDecides() async throws {
        let cut = 4 * day
        for t in stride(from: 0, through: cut - 4 * hour, by: 4 * hour) {
            try await at(t, 3, 7 * day, models: [M(key: "m", used: 40, reset: 7 * day)])
        }
        try await write(codex(weekly: L(nil, 7 * day), models: [M(key: "m", used: 97, reset: 7 * day)],
                              at: cut - 120), at: cut - 120)
        for t in stride(from: cut, through: 9 * day, by: 4 * hour) {
            try await at(t, 0, 11 * day, models: [M(key: "m", used: 0, reset: 11 * day)])
        }
        let result = try await read(9 * day + hour)
        XCTAssertTrue(try row(result, from: 0).rescued)
        let end = try XCTUnwrap(result.resets.first { $0.reset.windowEnd != nil }?.reset.windowEnd)
        XCTAssertEqual(end.limit.model, "m")
        XCTAssertEqual(end.percent, 97)
    }

    /// Two full windows at 20 %, then one cut short at 40 % weekly and 97 % on a model, more than
    /// a day before its reset. No clears the model's tight reading as well as the account's.
    func testANoClearsAModelsTightReadingInThatWindow() async throws {
        func history(model peak: Double) async throws {
            for t in stride(from: 0, through: 14 * day - 4 * hour, by: 4 * hour) {
                let due = t < 7 * day ? 7 * day : 14 * day
                try await at(t, 20, due, models: [M(key: "m", used: 20, reset: due)])
            }
            for t in stride(from: 14 * day, through: 17 * day - 4 * hour, by: 4 * hour) {
                try await at(t, 40, 21 * day, models: [M(key: "m", used: 40, reset: 21 * day)])
            }
            try await at(17 * day - 120, 40, 21 * day, models: [M(key: "m", used: peak, reset: 21 * day)])
            for t in stride(from: 17 * day, through: 18 * day, by: 4 * hour) {
                try await at(t, 0, 24 * day, models: [M(key: "m", used: 0, reset: 24 * day)])
            }
        }
        try await history(model: 97)
        let asked = try await read(18 * day)
        let event = try XCTUnwrap(asked.resets.first { $0.reset.windowEnd != nil })
        XCTAssertEqual(event.reset.windowEnd?.percent, 97)
        try await reader.saveResetAnswer(.denied, for: event.reset, tool: .codex, account: codexKey,
                                         asOf: date(18 * day))
        let answered = try await read(18 * day)
        let model = try XCTUnwrap(answered.weeklyHistory.limits.first { $0.limit.model == "m" })
        let cutShort = try XCTUnwrap(model.completed.first { $0.period.start == time(14 * day) })
        XCTAssertFalse(cutShort.tight)
        XCTAssertFalse(cutShort.possiblyTight)
        let marks = answered.evidence.weeks.limits.flatMap { $0.weeks.compactMap(\.mark) }
        XCTAssertEqual(marks, [])
        XCTAssertEqual(answered.conclusion, .fits)
    }
}

extension CodexWindowEvidenceTests {
    func testSleepingThroughAReplacementKeepsItsUnreadWeek() async throws {
        try await at(day, 20, week)
        try await at(5 * day, 9, 5 * day + week)
        try await report(start: 2 * day, end: 4 * day)
        let result = try await read(6 * day)
        let rows = result.compare(target: .custom(percent: 100), table: table).weeks
            .filter { $0.limit == .accountWeekly }
        XCTAssertEqual(rows.map(\.period.start), [time(2 * day), time(0)])
        XCTAssertEqual(rows.map(\.use), [nil, 20])
        XCTAssertEqual(result.weeklyHistory.open?.period.start, time(5 * day))
    }

    private typealias Source = LimitWeeks.WindowSource

    private func spans(_ sources: [Source], readings: [(Int, Int)]) -> [LimitWeeks.WindowSpan] {
        let points = readings.map { LimitWeeks.Point(at: $0.0, percent: 10, reset: $0.1, spent: false, run: 0) }
        return LimitWeeks.windowSpans(sources: sources, points: points, limit: weekly, now: 500_000)
    }

    func testOnlyContradictedReportsDisappear() {
        let due = 604_800, end = 300_000
        let record = Source(start: 0, scheduledEnd: due, end: end, width: due, recorded: true)
        let open = Source(start: 0, scheduledEnd: due, end: nil, width: due, recorded: true)
        let report = Source(start: 100_000, scheduledEnd: due + 100_000, end: end, width: due)
        let inner = Source(start: 100_000, scheduledEnd: due + 100_000, end: end - 3_600, width: due)
        let next = Source(start: end, scheduledEnd: due + end, end: nil, width: due, recorded: true)
        let watched = end - 12 * 3_600
        for (last, kept) in [(watched, false), (watched - 1, true), (86_400, true), (end, true)] {
            let result = spans([record, report, next], readings: [(last, due), (end, due + end)])
            XCTAssertEqual(result.map(\.start), kept ? [0, 100_000, end] : [0, end])
        }
        let after = [(end - 3_600, due)]
        XCTAssertEqual(spans([open, inner], readings: after).map(\.end), [due])
        XCTAssertEqual(spans([open, inner], readings: [(end - 3_601, due)]).count, 2)
        XCTAssertEqual(spans([record, inner], readings: [(end - 4 * 3_600, due)]).count, 1)
        let own = [(150_000, report.scheduledEnd)] + after
        XCTAssertEqual(spans([record, inner], readings: own).count, 2)
        XCTAssertEqual(spans([record], readings: own).count, 2, "a reading creates its own window")
        let short = Source(start: 260_000, scheduledEnd: due + 260_000, end: end, width: due)
        for delta in [60, 61] {
            XCTAssertEqual(spans([record, short], readings: [(260_000 + delta, due)]).count, delta == 60 ? 2 : 1)
        }
    }

    func testReportGroupMustFitBeforeAnyWindowIsClipped() {
        let due = 604_800
        let record = Source(start: 0, scheduledEnd: due, end: 300_000, width: due, recorded: true)
        let short = Source(start: 100_000, scheduledEnd: due + 100_000, end: 200_000, width: due)
        let next = Source(start: 250_000, scheduledEnd: due + 250_000, end: 280_000, width: due)
        let readings = [(290_000, due)]
        XCTAssertEqual(spans([record, short, next], readings: readings).map(\.start), [0])
        let earlier = Source(start: -1_000, scheduledEnd: due + 100_030, end: 210_000, width: due + 101_030)
        XCTAssertEqual(spans([record, short, earlier], readings: readings).count, 2)
        for end: Int? in [310_000, nil] {
            let longer = Source(start: 100_030, scheduledEnd: due + 100_030, end: end, width: due)
            for group in [[longer, short], [short, longer]] {
                let result = spans([record, next] + group, readings: readings)
                XCTAssertEqual(result.map(\.start), [0, 100_000])
                XCTAssertEqual(result.last?.end, 200_000)
            }
        }
    }
}
