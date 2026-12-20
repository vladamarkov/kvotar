import XCTest
import GRDB
@testable import KvotarCore

/// The early look's older evidence as the store reads it (docs/spec/stops-and-plan-check.md, "The
/// early look"): whose rows, whose plan, which widths, and the read beside an answer save. Rows
/// are written as an older Kvotar and the imports left them; the runs through the real writer.
///
/// The ground: Codex readings every 4 hours from day 50 to day 60, asked at day 60.
final class EarlyLookStoreTests: PlanCheckRuleTestCase {

    var reader: PlanCheckReader { PlanCheckReader(store: store, table: table) }
    let b = AccountKey(rawValue: "codex:synthetic-early-b")

    func sql(_ text: String, _ arguments: StatementArguments = []) async throws {
        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: text, arguments: arguments) }
        }
    }

    /// A `quota_series` row at `d` days: the 5-hour window in the primary slot and the weekly in
    /// the secondary, or the weekly alone in the primary.
    func series(_ account: AccountKey?, _ d: Double, _ used: Double = 100, reset: Double,
                width: Int? = 604_800, inPrimary: Bool = false, fiveReset: Double? = nil) async throws {
        let at = time(d * day)
        if inPrimary {
            try await sql("""
                INSERT INTO quota_series (tool, polled_at, primary_used_pct, primary_resets_at,
                    primary_window_seconds, account_key) VALUES ('codex', ?, ?, ?, ?, ?)
                """, [at, used, time(reset * day), width, account?.rawValue])
        } else {
            try await sql("""
                INSERT INTO quota_series (tool, polled_at, primary_used_pct, primary_resets_at,
                    primary_window_seconds, secondary_used_pct, secondary_resets_at,
                    secondary_window_seconds, account_key) VALUES ('codex', ?, 5, ?, 18000, ?, ?, ?, ?)
                """, [at, time((fiveReset ?? d + 0.2) * day), used, time(reset * day), width,
                      account?.rawValue])
        }
    }

    func imported(_ account: AccountKey?, _ d: Double, _ used: Double = 100, reset: Double? = nil,
                  key: String = "", width: Int? = 604_800, plan: String? = nil) async throws {
        try await sql("""
            INSERT INTO past_limit_readings (tool, source, account_key, read_at, limit_key, slot,
                used_pct, resets_at, window_seconds, plan_type)
            VALUES ('codex', 'codex_log', ?, ?, ?, 'secondary', ?, ?, ?, ?)
            """, [account?.rawValue, time(d * day), key, used, reset.map { time($0 * day) }, width, plan])
    }

    func rollup(_ account: AccountKey?, _ d: Double, plan: String) async throws {
        let at = time(d * day)
        try await sql("""
            INSERT INTO history_rollups (tool, hour_start, snapshot_count, plan_type, last_polled_at,
                account_key) VALUES ('codex', ?, 1, ?, ?, ?)
            """, [at - at % 3_600, plan, at, account?.rawValue])
    }

    func planChanged(_ account: AccountKey?, _ d: Double, from: String, to: String) async throws {
        try await sql("""
            INSERT INTO discontinuity_events (tool, event_type, observed_at, old_value, new_value,
                account_key) VALUES ('codex', 'plan_changed', ?, ?, ?, ?)
            """, [time(d * day), from, to, account?.rawValue])
    }

    /// The runs from day 50, the plan word now and, where `adopted`, the adoption at the first
    /// write, as the writer sets it when rows with no account exist.
    func ground(plan: String = "plus") async throws {
        try await history(from: 50 * day, to: 60 * day, plan: plan)
        try await flush()
        held = []
        try await sql("UPDATE known_accounts SET plan_type = ? WHERE account_key = ?", [plan, codexKey.rawValue])
    }

    func adopted() async throws -> Int? {
        let key = codexKey.rawValue
        return try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: "SELECT adopted_history_before FROM known_accounts WHERE account_key = ?",
                                 arguments: [key])
            }
        }
    }

    func read(_ account: AccountKey? = nil, asOf: TimeInterval? = nil) async throws -> PlanCheckResult {
        try await reader.read(tool: .codex, account: account ?? codexKey, asOf: date(asOf ?? 60 * day),
                              calendar: utcCalendar)
    }

    // MARK: Whose rows

    /// Rows with no account, adopted, with no other account known: they count, with the note.
    func testAdoptedRowsWithNoAccount() async throws {
        try await rollup(nil, 30, plan: "plus")
        try await series(nil, 34, reset: 38)
        try await series(nil, 41, reset: 45)
        try await ground()
        do {
            let value = try await adopted()
            XCTAssertEqual(value, time(50 * day))
        }
        let found = try await read()
        let look = try XCTUnwrap(found.olderPattern)
        XCTAssertEqual(look.weeks.count, 2)
        XCTAssertTrue(look.usesNoAccountRows)
        XCTAssertEqual(look.sources, [.kvotar])
    }

    func testAnotherAccountLeavesRowsWithNoAccountOut() async throws {
        try await rollup(nil, 30, plan: "plus")
        try await series(nil, 34, reset: 38)
        try await series(nil, 41, reset: 45)
        try await ground()
        let cases: [(String, () async throws -> Void, () async throws -> Void)] = [
            ("by a session", {
                try await self.sql("""
                    INSERT INTO local_sessions (session_id, tool, last_seen_at, account_key)
                    VALUES ('s1', 'codex', ?, ?)
                    """, [self.time(40 * self.day), self.b.rawValue])
            }, { try await self.sql("DELETE FROM local_sessions") }),
            ("by an import", { try await self.imported(self.b, 20, 10) },
             { try await self.sql("DELETE FROM past_limit_readings") }),
            ("as unidentified", {
                try await self.sql("""
                    INSERT INTO known_accounts (tool, account_key, kind, first_seen_at, last_seen_at)
                    VALUES ('codex', 'unidentified', 'unidentified', 0, 0)
                    """)
            }, { try await self.sql("DELETE FROM known_accounts WHERE account_key = 'unidentified'") }),
        ]
        do {
            let value = try await read().olderPattern
            XCTAssertNotNil(value)
        }
        for (name, add, remove) in cases {
            try await add()
            let found = try await read()
            XCTAssertNil(found.olderPattern, name)
            try await remove()
            do {
                let value = try await read().olderPattern
                XCTAssertNotNil(value, "\(name), removed")
            }
        }
    }

    func testNotAdoptedAndTheAdoptionTime() async throws {
        try await rollup(nil, 30, plan: "plus")
        try await series(nil, 34, reset: 38)
        try await series(nil, 41, reset: 45)
        try await ground()
        try await sql("UPDATE known_accounts SET adopted_history_before = NULL")
        do {
            let value = try await read().olderPattern
            XCTAssertNil(value, "not adopted")
        }
        try await sql("UPDATE known_accounts SET adopted_history_before = ?", [time(41 * day)])
        do {
            let value = try await read().olderPattern
            XCTAssertNil(value, "a row at the adoption time")
        }
        try await sql("UPDATE known_accounts SET adopted_history_before = ?", [time(41 * day) + 1])
        do {
            let value = try await read().olderPattern
            XCTAssertNotNil(value)
        }
    }

    /// This account's keyed rows still count when another account is known; that one's never do.
    func testKeyedRows() async throws {
        try await rollup(codexKey, 30, plan: "plus")
        try await series(codexKey, 34, reset: 38)
        try await series(b, 41, reset: 45)
        try await ground()
        try await sql("""
            INSERT INTO known_accounts (tool, account_key, kind, first_seen_at, last_seen_at)
            VALUES ('codex', ?, 'identified', 0, 0)
            """, [b.rawValue])
        do {
            let value = try await read().olderPattern
            XCTAssertNil(value, "B's row is not this account's")
        }
        try await series(codexKey, 41.5, reset: 45)
        let found = try await read()
        let look = try XCTUnwrap(found.olderPattern)
        XCTAssertEqual(look.weeks.count, 2)
        XCTAssertFalse(look.usesNoAccountRows)
    }

    // MARK: Whose plan

    /// Plus weeks, then the first run on Pro: no early look before the plan event is written, after
    /// it, from the imports' own word, and from a word on a row with no account.
    func testAnUpgradeWhileClosed() async throws {
        try await series(nil, 34, reset: 38)
        try await series(nil, 41, reset: 45)
        try await ground(plan: "pro")
        try await rollup(nil, 33, plan: "pro")
        do {
            let value = try await read().olderPattern
            XCTAssertNotNil(value, "Pro throughout")
        }

        try await rollup(nil, 34, plan: "plus")
        do {
            let value = try await read().olderPattern
            XCTAssertNil(value, "before the event")
        }
        try await sql("DELETE FROM history_rollups")
        try await planChanged(codexKey, 50, from: "plus", to: "pro")
        do {
            let value = try await read().olderPattern
            XCTAssertNil(value, "after it")
        }
        try await sql("DELETE FROM discontinuity_events")
        try await imported(codexKey, 30, 20, plan: "plus")
        do {
            let value = try await read().olderPattern
            XCTAssertNil(value, "the import's word")
        }
        try await sql("DELETE FROM past_limit_readings")
        do {
            let value = try await read().olderPattern
            XCTAssertNil(value, "no word before the readings: uncertain, never counted")
        }
        try await rollup(nil, 33, plan: "pro")
        do {
            let value = try await read().olderPattern
            XCTAssertNotNil(value)
        }
    }

    func testNoPlanWordNow() async throws {
        try await series(codexKey, 34, reset: 38)
        try await series(codexKey, 41, reset: 45)
        try await ground()
        try await sql("UPDATE known_accounts SET plan_type = NULL")
        do {
            let value = try await read().olderPattern
            XCTAssertNil(value)
        }
    }

    // MARK: Which readings

    func testWidths() async throws {
        try await rollup(codexKey, 30, plan: "plus")
        try await series(codexKey, 34, reset: 38, inPrimary: true)
        try await ground()
        // Not the weekly limit: a window with no width, the 5-hour one, a model's.
        try await series(codexKey, 41, reset: 45, width: nil)
        try await series(codexKey, 42, reset: 42.1, width: 18_000, inPrimary: true)
        // Each with a reset of its own, so it would be a run-out of its own if it were read.
        try await imported(codexKey, 43, reset: 50, key: "m1")
        try await imported(codexKey, 44, reset: 51, width: 18_000)
        do {
            let value = try await read().olderPattern
            XCTAssertNil(value)
        }
        try await imported(codexKey, 41.5, reset: 45)
        let found = try await read()
        let look = try XCTUnwrap(found.olderPattern)
        XCTAssertEqual(look.weeks.map(\.sources), [[.codexLog], [.kvotar]])
    }

    /// A reading taken after its weekly reset is dropped, in both older sources, also while the
    /// 5-hour reset is still ahead.
    func testAnExpiredReading() async throws {
        try await rollup(codexKey, 30, plan: "plus")
        try await series(codexKey, 41, reset: 45)
        try await ground()
        try await series(codexKey, 38, reset: 38 - 90 / day, fiveReset: 38.1)
        try await imported(codexKey, 37, reset: 37 - 90 / day)
        do {
            let value = try await read().olderPattern
            XCTAssertNil(value)
        }
        try await imported(codexKey, 36, reset: 38)
        do {
            let value = try await read().olderPattern?.weeks.count
            XCTAssertEqual(value, 2)
        }
    }

    /// A payer change re-evaluates the record last read for the account with the new state: no
    /// older reading or run is read again, so it works when those tables can't be read. Another
    /// account, and a full read, read the store.
    func testAPayerChangeReEvaluatesWithoutReadingAgain() async throws {
        try await series(codexKey, 34, reset: 38)
        try await ground()
        let reader = self.reader
        let first = try await reader.read(tool: .codex, account: codexKey, asOf: date(60 * day),
                                          calendar: utcCalendar)
        let older = try XCTUnwrap(first.older?.readings.count)
        XCTAssertGreaterThan(older, 0)
        try await sql("DROP TABLE quota_series")
        try await sql("DROP TABLE reading_runs")
        try await reader.save(.payer(.company), tool: .codex, account: codexKey, asOf: date(60 * day))
        let again = try await reader.reevaluate(tool: .codex, account: codexKey, asOf: date(60 * day),
                                                calendar: utcCalendar)
        XCTAssertEqual(again.state.payer?.value, .company)
        XCTAssertEqual(again.older?.readings.count, older)
        XCTAssertEqual(again.plan.firstOwnReading, first.plan.firstOwnReading)
        let other = AccountKey(rawValue: "codex:synthetic-other")
        do {
            _ = try await reader.reevaluate(tool: .codex, account: other, asOf: date(60 * day),
                                            calendar: utcCalendar)
            XCTFail("another account is read from the store")
        } catch {}
        do {
            _ = try await reader.read(tool: .codex, account: codexKey, asOf: date(60 * day),
                                      calendar: utcCalendar)
            XCTFail("a full read reads the store")
        } catch {}
    }

    /// Ruling 26 d: the result another payer would give, from the record the last read kept and
    /// the state it settled on. Nothing is read or written, so a click can show it at once.
    func testAnotherPayerIsWorkedOutFromTheKeptRecordAlone() async throws {
        try await series(codexKey, 34, reset: 38)
        try await ground()
        let reader = self.reader
        let first = try await reader.read(tool: .codex, account: codexKey, asOf: date(60 * day),
                                          calendar: utcCalendar)
        try await sql("DROP TABLE quota_series")
        try await sql("DROP TABLE reading_runs")
        try await sql("DROP TABLE settings")
        let company = try XCTUnwrap(reader.withChoice(.payer(.company), after: first, tool: .codex,
                                                      account: codexKey, asOf: date(60 * day),
                                                      calendar: utcCalendar))
        XCTAssertEqual(company.payer.value, .company)
        XCTAssertTrue(company.payer.told)
        XCTAssertEqual(company.older?.readings.count, first.older?.readings.count)
        let other = AccountKey(rawValue: "codex:synthetic-other")
        XCTAssertNil(reader.withChoice(.payer(.company), after: first, tool: .codex, account: other,
                                       asOf: date(60 * day), calendar: utcCalendar),
                     "no kept record for another account")
    }

    /// Only a first run under 91 days old reads the older tables.
    func testOnlyWhileTheFirstRunIsYoung() async throws {
        try await series(codexKey, 34, reset: 38)
        try await series(codexKey, 41, reset: 45)
        try await ground()
        let record = try await store.readPlanCheckRecord(tool: .codex, account: codexKey,
                                                         since: date(0), olderAsOf: date(141 * day))
        XCTAssertNil(record.older)
        let young = try await store.readPlanCheckRecord(tool: .codex, account: codexKey,
                                                        since: date(0), olderAsOf: date(140 * day))
        XCTAssertNotNil(young.older)
    }

    /// An answer saves when the older tables can't be read; a full read then fails, as for the
    /// rest.
    func testAnAnswerSavesWhenTheOlderTablesCannotBeRead() async throws {
        try await ground()
        try await sql("DROP TABLE history_rollups")
        try await reader.saveAnswer(.once, tool: .codex, account: codexKey, asOf: date(60 * day))
        let stored = try await store.readPlanCheckState(tool: .codex, account: codexKey)
        XCTAssertEqual(stored.answer?.value, .once)
        do {
            _ = try await read()
            XCTFail("a full read fails")
        } catch {}
    }
}

/// Review c1, cases 8 and 9: Claude's older weeks as the store reads them. Hourly maxima are
/// dated highs; exact readings of the plan now can cover a week by the same checks as new runs.
/// The ground: Claude Pro readings every 4 hours from day 50 to day 60; provider weeks end on
/// days 38, 45, 52 and 59.
final class OlderClaudeWeeksStoreTests: PlanCheckRuleTestCase {

    var reader: PlanCheckReader { PlanCheckReader(store: store, table: table) }

    func sql(_ text: String, _ arguments: StatementArguments = []) async throws {
        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: text, arguments: arguments) }
        }
    }

    /// A keyed Claude `quota_series` row: the 5-hour limit with its width, the weekly with its.
    func sample(_ t: TimeInterval, five: Double? = 5, weekly: Double = 10) async throws {
        let reset = weeklyReset(t)
        try await sql("""
            INSERT INTO quota_series (tool, polled_at, primary_used_pct, primary_resets_at,
                primary_window_seconds, secondary_used_pct, secondary_resets_at,
                secondary_window_seconds, account_key) VALUES ('claude', ?, ?, ?, ?, ?, ?, 604800, ?)
            """, [time(t), five ?? 0, time(t + 5 * hour), five == nil ? nil : 18_000, weekly,
                  time(reset), claudeKey.rawValue])
    }

    func word(_ d: Double, _ plan: String = "pro") async throws {
        let at = time(d * day)
        try await sql("""
            INSERT INTO history_rollups (tool, hour_start, snapshot_count, plan_type, last_polled_at,
                account_key) VALUES ('claude', ?, 1, ?, ?, ?)
            """, [at - at % 3_600, plan, at, claudeKey.rawValue])
    }

    func ground() async throws {
        try await history(.claude, from: 50 * day, to: 60 * day, plan: "pro")
        try await flush()
        held = []
        try await sql("UPDATE known_accounts SET plan_type = 'pro' WHERE account_key = ?", [claudeKey.rawValue])
    }

    func read() async throws -> PlanCheckResult {
        try await reader.read(tool: .claude, account: claudeKey, asOf: date(60 * day), calendar: utcCalendar)
    }

    func slot(_ result: PlanCheckResult, ending d: Double) throws -> PlanCheckHistory.Week {
        try XCTUnwrap(result.weeklyHistory.completed.first { $0.period.end == time(d * day) })
    }

    /// Case 9: two whole weeks every 4 hours from an hour after the reset, both widths, the plan
    /// word before them, the last readings 3 hours before each reset: both covered. Without the
    /// last 16 hours, the second is not.
    func testExactOlderReadingsCoverAWeek() async throws {
        try await word(30)
        for t in stride(from: 31 * day + hour, to: 45 * day, by: 4 * hour) { try await sample(t) }
        try await ground()
        var found = try await read()
        XCTAssertTrue(try slot(found, ending: 38).covered)
        XCTAssertTrue(try slot(found, ending: 45).covered)
        XCTAssertEqual(try slot(found, ending: 45).atMost, 10)
        XCTAssertFalse(try slot(found, ending: 52).covered, "the first run's week is neither's")

        try await sql("DELETE FROM quota_series WHERE polled_at > ?", [time(45 * day - 20 * hour)])
        found = try await read()
        XCTAssertTrue(try slot(found, ending: 38).covered)
        XCTAssertFalse(try slot(found, ending: 45).covered, "20 hours before the reset")
        XCTAssertNil(try slot(found, ending: 45).atMost)
        XCTAssertEqual(try slot(found, ending: 45).atLeast, 10, "the provider's week began at zero")
    }

    /// Case 9: a missing 5-hour field leaves the week unknown, never covered.
    func testAMissingFiveHourFieldIsNoCoverage() async throws {
        try await word(30)
        for t in stride(from: 31 * day + hour, to: 45 * day, by: 4 * hour) { try await sample(t, five: nil) }
        try await ground()
        let found = try await read()
        XCTAssertFalse(try slot(found, ending: 38).covered)
        let five = try XCTUnwrap(found.weeklyHistory.record(.accountFiveHour))
        XCTAssertEqual(five.completed.first { $0.period.end == time(38 * day) }?.missing, .notReported)
    }

    /// Case 8: an hour with no 5-hour reading, its weekly highest 100 and its last 2 across a
    /// reset, then quiet weeks: the 100 is the slot's dated high, at the hour, with no reset; a
    /// hit with no window, never coverage. An exact reading of that hour at 100 replaces it.
    func testAnHourlyHundredIsTheSlotsDatedHigh() async throws {
        try await word(30)
        let hour40 = time(40 * day) - time(40 * day) % 3_600
        try await sql("""
            INSERT INTO history_rollups (tool, hour_start, snapshot_count, secondary_used_pct_max,
                secondary_used_pct_last, secondary_resets_at_last, plan_type, last_polled_at, account_key)
            VALUES ('claude', ?, 4, 100, 2, ?, 'pro', ?, ?)
            """, [hour40, time(52 * day), hour40 + 3_000, claudeKey.rawValue])
        try await ground()
        var found = try await read()
        let row = try slot(found, ending: 45)
        let peak = try XCTUnwrap(row.earlierPeak)
        XCTAssertEqual(peak.percent, 100)
        XCTAssertTrue(peak.hourly)
        XCTAssertEqual(peak.at, hour40)
        XCTAssertNil(peak.reset, "never the last poll's reset")
        XCTAssertFalse(row.covered)
        XCTAssertNil(row.atLeast, "no low use from an hour's highest")
        XCTAssertEqual(row.hit?.claim, .noInterval)
        XCTAssertEqual(found.weeklyHistory.recentCountedHits, 0)

        try await sql("""
            INSERT INTO quota_series (tool, polled_at, primary_used_pct, primary_resets_at,
                secondary_used_pct, secondary_resets_at, account_key) VALUES ('claude', ?, 0, 0, 100, ?, ?)
            """, [hour40 + 600, time(45 * day), claudeKey.rawValue])
        found = try await read()
        let exact = try XCTUnwrap(try slot(found, ending: 45).earlierPeak)
        XCTAssertFalse(exact.hourly)
        XCTAssertEqual(exact.at, hour40 + 600)
    }
}
