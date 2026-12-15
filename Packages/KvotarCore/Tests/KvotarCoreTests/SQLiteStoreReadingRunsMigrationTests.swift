import XCTest
import GRDB
@testable import KvotarCore

/// `v32_reading_runs`: two new permanent tables and one mark on `notification_events`. Nothing
/// existing changes, and an older build's writes leave the runs alone.
final class SQLiteStoreReadingRunsMigrationTests: XCTestCase {

    private var path: String!

    override func setUp() {
        path = NSTemporaryDirectory().appending("kvotar-v32-\(UUID().uuidString).db")
    }

    override func tearDown() {
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) }
    }

    /// The insert `writeNotificationEvent` ran before `v32`, word for word.
    private static let v31NotificationInsert = """
        INSERT INTO notification_events
            (tool, event_type, fired_at, window_start, dismissed_at, copy_variant,
             account_key)
        VALUES (?, ?, ?, ?, NULL, ?, ?)
        """

    func testFromV31OldRowsStayAndNothingIsBackfilled() throws {
        var migrator = DatabaseMigrator()
        SQLiteStore.registerMigrations(&migrator)
        let pool = try DatabasePool(path: path)
        try migrator.migrate(pool, upTo: "v31_local_session_project_root")
        try pool.write { db in
            try db.execute(sql: Self.v31NotificationInsert, arguments: [
                "claude", "over_quota", 1_700_000_000, 1_699_990_000, "case_1", "claude:synthetic"])
            try db.execute(sql: """
                INSERT INTO poll_snapshots (tool, polled_at, primary_used_pct, primary_resets_at,
                                            account_key)
                VALUES ('claude', 1700000000, 100.0, 1700003600, 'claude:synthetic')
                """)
        }
        try migrator.migrate(pool)
        try migrator.migrate(pool)   // opened twice

        try pool.read { db in
            XCTAssertEqual(try String.fetchOne(
                db, sql: "SELECT value FROM settings WHERE key = 'schema_version'"), "32")
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM reading_runs"), 0)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM weekly_series"), 0)
            let row = try XCTUnwrap(Row.fetchOne(db, sql: "SELECT * FROM notification_events"))
            XCTAssertEqual(row["event_type"] as String?, "over_quota")
            XCTAssertEqual(row["fired_at"] as Int?, 1_700_000_000)
            XCTAssertNil(row["beside_runs"] as Int?)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM poll_snapshots"), 1)
        }
    }

    func testANotificationWrittenWithRunsCarriesTheMark() async throws {
        let store = try SQLiteStore(path: path)
        try await store.writeNotificationEvent(
            tool: .claude, eventType: .overQuota, firedAt: 1_700_000_000,
            windowStart: 1_699_990_000, copyVariant: "case_1",
            account: AccountKey(rawValue: "claude:synthetic"))
        let mark = try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: "SELECT beside_runs FROM notification_events")
            }
        }
        XCTAssertEqual(mark, 1)
    }

    /// Going back to an older build: its insert and its cleanup on a `v32` database change no run.
    func testAnOlderBuildsWritesLeaveTheRunsAlone() async throws {
        let store = try SQLiteStore(path: path)
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let account = AccountKey(rawValue: "claude:synthetic")
        try await store.writePoll(snapshot: QuotaSnapshot(
            tool: .claude, primaryUsedPct: 100, primaryResetsAt: base + 3_600,
            primaryWindowSeconds: 18_000, secondaryUsedPct: 40, secondaryResetsAt: base + 400_000,
            rateLimitReached: true, accountKey: account), now: base)
        let before = try await store.readReadingRuns(tool: .claude, account: account)
        XCTAssertEqual(before.count, 1)

        let insert = Self.v31NotificationInsert
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: insert, arguments: [
                    "claude", "over_quota", 1_800_000_480, 1_799_985_600, "case_1",
                    "claude:synthetic"])
            }
        }
        try await store.runRetentionCleanup()

        let after = try await store.readReadingRuns(tool: .claude, account: account)
        XCTAssertEqual(after, before)
        let marks = try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchAll(db, sql: "SELECT COUNT(*) FROM notification_events WHERE beside_runs IS NULL")
            }
        }
        XCTAssertEqual(marks, [1], "an older build's row carries no mark")
    }
}
