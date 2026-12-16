import XCTest
import GRDB
@testable import KvotarCore

/// `v33_past_limit_readings`: one new permanent table, empty at creation. Nothing existing changes,
/// and an older build's writes and cleanup leave the past rows alone.
final class SQLiteStorePastLimitReadingsMigrationTests: XCTestCase {

    private var path: String!

    override func setUp() {
        path = NSTemporaryDirectory().appending("kvotar-v33-\(UUID().uuidString).db")
    }

    override func tearDown() {
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) }
    }

    private static let account = "codex:synthetic"

    private func counts(_ db: Database) throws -> [String: Int] {
        var result: [String: Int] = [:]
        for table in ["quota_series", "weekly_series", "reading_runs", "poll_snapshots"] {
            result[table] = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)")
        }
        return result
    }

    func testFromV32OldRowsStayAndTheNewTableIsEmpty() throws {
        var migrator = DatabaseMigrator()
        SQLiteStore.registerMigrations(&migrator)
        let pool = try DatabasePool(path: path)
        try migrator.migrate(pool, upTo: "v32_reading_runs")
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
                                          limits, plans)
                VALUES ('codex', ?, 1700000000, 1700000600, 0, '[]', '[]', '[]')
                """, arguments: [Self.account])
        }
        let before = try pool.read { db in
            (try counts(db), try Row.fetchAll(db, sql: "SELECT * FROM quota_series"),
             try Row.fetchAll(db, sql: "SELECT * FROM weekly_series"),
             try Row.fetchAll(db, sql: "SELECT * FROM reading_runs"))
        }
        // Up to `v33` itself: a later migration may add columns to these tables.
        try migrator.migrate(pool, upTo: "v33_past_limit_readings")
        try migrator.migrate(pool, upTo: "v33_past_limit_readings")   // opened twice

        try pool.read { db in
            XCTAssertEqual(try String.fetchOne(
                db, sql: "SELECT value FROM settings WHERE key = 'schema_version'"), "33")
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM past_limit_readings"), 0)
            XCTAssertEqual(try counts(db), before.0)
            XCTAssertEqual(try Row.fetchAll(db, sql: "SELECT * FROM quota_series"), before.1)
            XCTAssertEqual(try Row.fetchAll(db, sql: "SELECT * FROM weekly_series"), before.2)
            XCTAssertEqual(try Row.fetchAll(db, sql: "SELECT * FROM reading_runs"), before.3)
            let columns = try db.columns(in: "past_limit_readings").map(\.name)
            XCTAssertEqual(columns, ["id", "tool", "source", "account_key", "read_at", "limit_key",
                                     "limit_name", "slot", "used_pct", "resets_at",
                                     "window_seconds", "plan_type"])
        }
    }

    /// Going back to an older build: its poll write and its cleanup on a `v33` database change no
    /// past row. The cleanup runs on the wall clock, so the dates are relative to it.
    func testAnOlderBuildsWritesLeaveThePastRowsAlone() async throws {
        let store = try SQLiteStore(path: path)
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let start = Int(now.timeIntervalSince1970)
        let account = AccountKey(rawValue: Self.account)
        let past = PastLimitReading(tool: .codex, source: .codexLog, account: nil,
                                    readAt: start - 10 * 86_400, slot: .primary, usedPct: 55,
                                    resetsAt: start - 10 * 86_400 + 3_600, windowSeconds: 18_000,
                                    planType: "synthetic")
        let result = try await store.importPastLimitReadings(.init(
            source: .codexLog, start: start,
            candidates: [.init(sessionId: nil, headerAccount: account, reading: past)]))
        XCTAssertEqual(result, .written(rows: 1))
        let before = try await store.readPastLimitReadings(tool: .codex, account: account)
        XCTAssertEqual(before.count, 1)

        // An older build's poll writes: two old polls, superseded by a newer one, so the cleanup
        // really rolls them up.
        let base = now.addingTimeInterval(-3 * 3_600)
        for at in [base, base + 120, now - 60] {
            try await store.writePoll(snapshot: QuotaSnapshot(
                tool: .codex, primaryUsedPct: 20, primaryResetsAt: base + 3_600,
                primaryWindowSeconds: 18_000, secondaryUsedPct: 10,
                secondaryResetsAt: base + 400_000, rateLimitReached: false,
                accountKey: account), now: at)
        }
        try await store.runRetentionCleanup()
        let rolled = try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: "SELECT SUM(snapshot_count) FROM history_rollups") ?? 0
            }
        }
        XCTAssertEqual(rolled, 2, "the cleanup rolled the two old polls up")
        let after = try await store.readPastLimitReadings(tool: .codex, account: account)
        XCTAssertEqual(after, before)
    }
}
