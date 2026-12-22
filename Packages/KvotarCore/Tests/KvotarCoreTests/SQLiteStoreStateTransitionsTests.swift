import XCTest
import GRDB
@testable import KvotarCore

final class SQLiteStoreStateTransitionsTests: XCTestCase {

    private var dbPath: String!

    override func setUp() {
        super.setUp()
        dbPath = NSTemporaryDirectory().appending("kvotar-transitions-\(UUID().uuidString).db")
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbPath + suffix)
        }
        dbPath = nil
        super.tearDown()
    }

    func testWriteStateTransitionRoundTrips() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await store.writeStateTransition(
            tool: .claude, from: .healthy, to: .elevated,
            triggeredBy: .poll, utilizationPct: 68)

        try await store.withPool { pool in
            try pool.read { db in
                let row = try Row.fetchOne(db, sql: "SELECT * FROM state_transitions")
                XCTAssertEqual(row?["tool"], "claude")
                XCTAssertEqual(row?["from_state"], "healthy")
                XCTAssertEqual(row?["to_state"], "elevated")
                XCTAssertEqual(row?["triggered_by"], "poll")
                XCTAssertEqual(row?["utilization_pct"], 68.0)
            }
        }
    }

    func testTimestampStoredAsInt() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await store.writeStateTransition(
            tool: .codex, from: .healthy, to: .nullWindow,
            triggeredBy: .jsonlDelta, utilizationPct: nil)

        try await store.withPool { pool in
            try pool.read { db in
                // Decoding as Int must succeed — a REAL-stored Double would break this.
                let ts = try Int.fetchOne(db, sql: "SELECT timestamp FROM state_transitions")
                XCTAssertNotNil(ts)
                let util = try Row.fetchOne(db, sql: "SELECT utilization_pct FROM state_transitions")
                XCTAssertNil(util?["utilization_pct"] as Double?, "null utilization persists as NULL")
            }
        }
    }
}
