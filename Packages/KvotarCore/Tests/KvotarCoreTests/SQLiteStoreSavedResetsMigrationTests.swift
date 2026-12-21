import XCTest
import GRDB
@testable import KvotarCore

/// `v34_saved_resets_and_units`: two nullable text columns on `reading_runs`, with no backfill.
/// Nothing existing changes, and an older build's inserts, updates and cleanup work beside them.
final class SQLiteStoreSavedResetsMigrationTests: XCTestCase {

    private var path: String!

    override func setUp() {
        path = NSTemporaryDirectory().appending("kvotar-v34-\(UUID().uuidString).db")
    }

    override func tearDown() {
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) }
    }

    private static let account = "codex:synthetic"

    /// The columns the run writer of a `v33` build wrote, in its order.
    private static let v33Columns = """
        tool, account_key, first_at, last_at, blocked, signals, credits_paying, limits, plans,
        credits_first, credits_first_at, credits_last, credits_last_at, credits_cap,
        credits_currency, credits_exponent, credits_managed_by_org, balance_first, balance_last,
        monthly_used_first, monthly_used_last, monthly_cap, monthly_currency, monthly_exponent
        """

    private static var v33ColumnNames: [String] {
        v33Columns.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// The `v33` build's insert and update, word for word.
    private static let v33Insert = """
        INSERT INTO reading_runs (\(v33Columns))
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """
    private static let v33Update = """
        UPDATE reading_runs SET (\(v33Columns)) =
            (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        WHERE id = ?
        """

    func testFromV33OldValuesStayAndTheNewColumnsAreNull() throws {
        var migrator = DatabaseMigrator()
        SQLiteStore.registerMigrations(&migrator)
        let pool = try DatabasePool(path: path)
        try migrator.migrate(pool, upTo: "v33_past_limit_readings")
        try pool.write { db in
            try db.execute(sql: """
                INSERT INTO quota_series (tool, polled_at, primary_used_pct, primary_resets_at,
                                          account_key)
                VALUES ('codex', 1700000000, 40.0, 1700003600, ?)
                """, arguments: [Self.account])
            try db.execute(sql: """
                INSERT INTO weekly_series (tool, account_key, polled_at, slot, used_pct,
                                           resets_at, window_seconds)
                VALUES ('codex', ?, 1700000000, 'secondary', 30.0, 1700400000, 604800)
                """, arguments: [Self.account])
            try db.execute(sql: """
                INSERT INTO reading_runs (tool, account_key, first_at, last_at, blocked, signals,
                                          limits, plans, monthly_cap, monthly_currency,
                                          monthly_exponent)
                VALUES ('claude', 'claude:synthetic', 1700000000, 1700000600, 0, '[]', '[]', '[]',
                        50000, 'USD', 2)
                """)
            try db.execute(sql: """
                INSERT INTO past_limit_readings (tool, source, account_key, read_at, limit_key,
                                                 slot, used_pct)
                VALUES ('codex', 'codex_log', ?, 1690000000, 'codex', 'primary', 55.0)
                """, arguments: [Self.account])
        }
        let columns = Self.v33Columns
        let tables = ["quota_series", "weekly_series", "past_limit_readings"]
        let before = try pool.read { db in
            (try tables.map { try Row.fetchAll(db, sql: "SELECT * FROM \($0)") },
             try Row.fetchAll(db, sql: "SELECT id, \(columns) FROM reading_runs"))
        }
        try migrator.migrate(pool)
        try migrator.migrate(pool)   // opened twice

        try pool.read { db in
            XCTAssertEqual(try String.fetchOne(
                db, sql: "SELECT value FROM settings WHERE key = 'schema_version'"), "34")
            XCTAssertEqual(try tables.map { try Row.fetchAll(db, sql: "SELECT * FROM \($0)") },
                           before.0)
            XCTAssertEqual(try Row.fetchAll(db, sql: "SELECT id, \(columns) FROM reading_runs"),
                           before.1)
            XCTAssertEqual(try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM reading_runs
                WHERE saved_resets IS NULL AND monthly_units_sent IS NULL
                """), 1)
            let names = try db.columns(in: "reading_runs").map(\.name)
            XCTAssertEqual(Array(names.suffix(2)), ["saved_resets", "monthly_units_sent"])
        }
        // The old run still reads, with no ends and its `v32` unit as it was.
        let run = try pool.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM reading_runs").flatMap(ReadingRun.init(row:))
        }
        XCTAssertNotNil(run)
        XCTAssertNil(run?.savedResetsFirst)
        XCTAssertNil(run?.monthlyUnitsLast)
        XCTAssertEqual(run?.monthlyCurrency, "USD")
    }

    /// Going back to an older build and forward again: its insert, its update of a row that already
    /// holds counts and units, then this build extending that row, then the real cleanup. The
    /// cleanup runs on the wall clock, so the dates are relative to it. The store keeps whatever
    /// the reading's provenance carries, so one Claude reading carries both.
    func testAnOlderBuildsInsertAndUpdateThenThisBuildExtends() async throws {
        let store = try SQLiteStore(path: path)
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let base = now.addingTimeInterval(-3 * 3_600)
        let hour = Date(timeIntervalSince1970: (base.timeIntervalSince1970 / 3_600).rounded(.down)
                        * 3_600 + 3_600)
        let t = Int(hour.timeIntervalSince1970)
        let account = AccountKey(rawValue: "claude:synthetic")
        let copied = AccountKey(rawValue: "claude:synthetic-copy")
        func reading(_ key: AccountKey) -> QuotaSnapshot {
            QuotaSnapshot(
                tool: .claude, primaryUsedPct: 20, primaryResetsAt: hour + 3_600,
                primaryWindowSeconds: 18_000, secondaryUsedPct: nil, secondaryResetsAt: nil,
                rateLimitReached: false,
                monthlyLimit: MonthlyLimit(limitAmount: 50_000, usedAmount: 1_000,
                                           remainingPercent: 98, resetsAt: hour + 900_000,
                                           unit: .money(currency: "USD", exponent: 2)),
                accountKey: key,
                provenance: ReadingProvenance(
                    savedResets: SavedResets(count: 2, complete: true, nextExpiry: t + 50_000),
                    monthlyUnitsSent: MonthlyUnitsSent(currency: "USD", exponent: 2)))
        }
        try await store.writePoll(snapshot: reading(account), now: hour)
        try await store.writePoll(snapshot: reading(account), now: hour + 120)

        // The older build: an insert by column name (a copy of the row, for another account),
        // then an update of the row that holds counts and units, moving its last reading.
        let update = Self.v33Update
        let insert = Self.v33Insert
        let names = Self.v33ColumnNames
        try await store.withPool { pool in
            try pool.write { db in
                let row = try XCTUnwrap(Row.fetchOne(db, sql: "SELECT * FROM reading_runs"))
                var values: [DatabaseValue] = names.map { row[$0] as DatabaseValue }
                values[1] = copied.rawValue.databaseValue
                try db.execute(sql: insert, arguments: StatementArguments(values))
                values = names.map { row[$0] as DatabaseValue }
                values[3] = (t + 240).databaseValue
                try db.execute(sql: update, arguments: StatementArguments(
                    values + [(row["id"] as Int64).databaseValue]))
            }
        }
        var stored = try await store.readReadingRuns(tool: .claude, account: account)
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored[0].lastAt, t + 240)
        XCTAssertEqual(stored[0].savedResetsFirst?.at, t, "the first end still counts")
        XCTAssertNil(stored[0].savedResetsLast, "the last end is the older build's: dropped")
        XCTAssertNil(stored[0].monthlyUnitsLast)
        let copy = try await store.readReadingRuns(tool: .claude, account: copied)
        XCTAssertEqual(copy.count, 1)
        XCTAssertNil(copy[0].savedResetsFirst, "an older build's insert holds no count")

        // This build extends both.
        try await store.writePoll(snapshot: reading(account), now: hour + 360)
        try await store.writePoll(snapshot: reading(copied), now: hour + 360)
        stored = try await store.readReadingRuns(tool: .claude, account: account)
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored[0].savedResetsLast?.at, t + 360)
        XCTAssertEqual(stored[0].monthlyUnitsLast?.at, t + 360)
        XCTAssertEqual(stored[0].monthlyUnitsFirst?.at, t)
        let extendedCopy = try await store.readReadingRuns(tool: .claude, account: copied)
        XCTAssertEqual(extendedCopy.count, 1)
        XCTAssertNil(extendedCopy[0].savedResetsFirst)
        XCTAssertEqual(extendedCopy[0].savedResetsLast?.count, 2)

        // The real cleanup: two old polls, superseded by a newer one, so it really rolls them up.
        for at in [base, base + 120, now - 60] {
            try await store.writePoll(snapshot: QuotaSnapshot(
                tool: .codex, primaryUsedPct: 20, primaryResetsAt: base + 3_600,
                primaryWindowSeconds: 18_000, secondaryUsedPct: 10,
                secondaryResetsAt: base + 400_000, rateLimitReached: false,
                accountKey: AccountKey(rawValue: Self.account)), now: at)
        }
        let runsBefore = try await store.readReadingRuns(tool: .claude, account: account)
        try await store.runRetentionCleanup()
        let rolled = try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: "SELECT SUM(snapshot_count) FROM history_rollups") ?? 0
            }
        }
        XCTAssertGreaterThanOrEqual(rolled, 2, "the cleanup rolled the old polls up")
        let runsAfter = try await store.readReadingRuns(tool: .claude, account: account)
        XCTAssertEqual(runsAfter, runsBefore)
    }
}
