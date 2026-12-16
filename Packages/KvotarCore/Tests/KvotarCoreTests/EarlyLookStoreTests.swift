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
        try await series(nil, 34, reset: 38)
        try await series(nil, 41, reset: 45)
        try await ground()
        do {
            let value = try await adopted()
            XCTAssertEqual(value, time(50 * day))
        }
        let found = try await read()
        let look = try XCTUnwrap(found.earlyLook)
        XCTAssertEqual(look.weeks.count, 2)
        XCTAssertTrue(look.usesNoAccountRows)
        XCTAssertEqual(look.sources, [.kvotar])
    }

    func testAnotherAccountLeavesRowsWithNoAccountOut() async throws {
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
            let value = try await read().earlyLook
            XCTAssertNotNil(value)
        }
        for (name, add, remove) in cases {
            try await add()
            let found = try await read()
            XCTAssertNil(found.earlyLook, name)
            try await remove()
            do {
                let value = try await read().earlyLook
                XCTAssertNotNil(value, "\(name), removed")
            }
        }
    }

    func testNotAdoptedAndTheAdoptionTime() async throws {
        try await series(nil, 34, reset: 38)
        try await series(nil, 41, reset: 45)
        try await ground()
        try await sql("UPDATE known_accounts SET adopted_history_before = NULL")
        do {
            let value = try await read().earlyLook
            XCTAssertNil(value, "not adopted")
        }
        try await sql("UPDATE known_accounts SET adopted_history_before = ?", [time(41 * day)])
        do {
            let value = try await read().earlyLook
            XCTAssertNil(value, "a row at the adoption time")
        }
        try await sql("UPDATE known_accounts SET adopted_history_before = ?", [time(41 * day) + 1])
        do {
            let value = try await read().earlyLook
            XCTAssertNotNil(value)
        }
    }

    /// This account's keyed rows still count when another account is known; that one's never do.
    func testKeyedRows() async throws {
        try await series(codexKey, 34, reset: 38)
        try await series(b, 41, reset: 45)
        try await ground()
        try await sql("""
            INSERT INTO known_accounts (tool, account_key, kind, first_seen_at, last_seen_at)
            VALUES ('codex', ?, 'identified', 0, 0)
            """, [b.rawValue])
        do {
            let value = try await read().earlyLook
            XCTAssertNil(value, "B's row is not this account's")
        }
        try await series(codexKey, 41.5, reset: 45)
        let found = try await read()
        let look = try XCTUnwrap(found.earlyLook)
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
        try await rollup(nil, 41, plan: "pro")
        do {
            let value = try await read().earlyLook
            XCTAssertNotNil(value, "Pro throughout")
        }

        try await rollup(nil, 34, plan: "plus")
        do {
            let value = try await read().earlyLook
            XCTAssertNil(value, "before the event")
        }
        try await sql("DELETE FROM history_rollups")
        try await planChanged(codexKey, 50, from: "plus", to: "pro")
        do {
            let value = try await read().earlyLook
            XCTAssertNil(value, "after it")
        }
        try await sql("DELETE FROM discontinuity_events")
        try await imported(codexKey, 30, 20, plan: "plus")
        do {
            let value = try await read().earlyLook
            XCTAssertNil(value, "the import's word")
        }
        try await sql("DELETE FROM past_limit_readings")
        do {
            let value = try await read().earlyLook
            XCTAssertNotNil(value)
        }
    }

    func testNoPlanWordNow() async throws {
        try await series(codexKey, 34, reset: 38)
        try await series(codexKey, 41, reset: 45)
        try await ground()
        try await sql("UPDATE known_accounts SET plan_type = NULL")
        do {
            let value = try await read().earlyLook
            XCTAssertNil(value)
        }
    }

    // MARK: Which readings

    func testWidths() async throws {
        try await series(codexKey, 34, reset: 38, inPrimary: true)
        try await ground()
        // Not the weekly limit: a window with no width, the 5-hour one, a model's.
        try await series(codexKey, 41, reset: 45, width: nil)
        try await series(codexKey, 42, reset: 42.1, width: 18_000, inPrimary: true)
        // Each with a reset of its own, so it would be a run-out of its own if it were read.
        try await imported(codexKey, 43, reset: 50, key: "m1")
        try await imported(codexKey, 44, reset: 51, width: 18_000)
        do {
            let value = try await read().earlyLook
            XCTAssertNil(value)
        }
        try await imported(codexKey, 41.5, reset: 45)
        let found = try await read()
        let look = try XCTUnwrap(found.earlyLook)
        XCTAssertEqual(look.weeks.map(\.sources), [[.codexLog], [.kvotar]])
    }

    /// A reading taken after its weekly reset is dropped, in both older sources, also while the
    /// 5-hour reset is still ahead.
    func testAnExpiredReading() async throws {
        try await series(codexKey, 41, reset: 45)
        try await ground()
        try await series(codexKey, 38, reset: 38 - 90 / day, fiveReset: 38.1)
        try await imported(codexKey, 37, reset: 37 - 90 / day)
        do {
            let value = try await read().earlyLook
            XCTAssertNil(value)
        }
        try await imported(codexKey, 36, reset: 38)
        do {
            let value = try await read().earlyLook?.weeks.count
            XCTAssertEqual(value, 2)
        }
    }

    /// Only a first run under 42 days old reads the older tables.
    func testOnlyWhileTheFirstRunIsYoung() async throws {
        try await series(codexKey, 34, reset: 38)
        try await series(codexKey, 41, reset: 45)
        try await ground()
        let record = try await store.readPlanCheckRecord(tool: .codex, account: codexKey,
                                                         since: date(0), olderAsOf: date(92 * day))
        XCTAssertNil(record.older)
        let young = try await store.readPlanCheckRecord(tool: .codex, account: codexKey,
                                                        since: date(0), olderAsOf: date(91 * day))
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
