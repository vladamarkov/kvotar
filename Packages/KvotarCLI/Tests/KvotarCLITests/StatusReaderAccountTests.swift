import XCTest
import Foundation
@testable import KvotarCore
@testable import KvotarCLI

/// `status` reads the last reading of the account the tool is on, not a reading recorded before
/// accounts were tracked, for either tool. Synthetic rows in a temporary database.
final class StatusReaderAccountTests: XCTestCase {

    private var dbPath: String!

    override func setUp() {
        super.setUp()
        dbPath = NSTemporaryDirectory().appending("kvotar-status-account-\(UUID().uuidString).db")
    }

    override func tearDown() {
        for tool in ["", ".claude", ".codex"] {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: dbPath + tool + suffix)
            }
        }
        super.tearDown()
    }

    /// The tool under test: the account-aware tests run once for each tool.
    private var tool: Tool = .codex

    private func reading(_ account: AccountKey?, used: Double, at now: Date) -> QuotaSnapshot {
        QuotaSnapshot(
            tool: tool, primaryUsedPct: used,
            primaryResetsAt: now.addingTimeInterval(10_000), primaryWindowSeconds: 18_000,
            secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: false,
            email: "name@example.com", planType: "prolite", accountKey: account)
    }

    func testStatusReadsTheLiveAccountsReading() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let now = Date()
            let account = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                                workspaceId: "00000000-0000-4000-8000-0000000000a1")
            // A reading from before accounts were tracked, then the proven account's own.
            try await store.writePoll(snapshot: reading(nil, used: 50, at: now),
                                      now: now.addingTimeInterval(-3_600))
            try await store.writePoll(snapshot: reading(account, used: 7, at: now),
                                      now: now.addingTimeInterval(-60))

            let status = try await StatusReader.read(tool: tool, from: store, now: now)

            XCTAssertEqual(status.snapshot?.primaryUsedPct, 7)
            XCTAssertEqual(status.snapshot?.accountKey, account)
        }
    }

    func testStatusBeforeAnyAccountIsProvenReadsTheUnownedReading() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let now = Date()
            try await store.writePoll(snapshot: reading(nil, used: 50, at: now),
                                      now: now.addingTimeInterval(-60))

            let status = try await StatusReader.read(tool: tool, from: store, now: now)

            XCTAssertEqual(status.snapshot?.primaryUsedPct, 50)
        }
    }

    /// The live pointer and the reading come from one database read and always agree: before
    /// the first proof both name no account, after it both name the proven one. (The interleaving
    /// itself, a proof landing between two separate reads, needs a race harness and is not
    /// tested here; one read leaves no point for it to land.)
    func testLivePointerAndReadingComeFromOneRead() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let now = Date()
            try await store.writePoll(snapshot: reading(nil, used: 50, at: now),
                                      now: now.addingTimeInterval(-3_600))
            var pair = try await store.readLiveAccountsLatestPollSnapshot(tool: tool)
            XCTAssertNil(pair.account)
            XCTAssertEqual(pair.latest?.snapshot.primaryUsedPct, 50)

            let account = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                                workspaceId: "00000000-0000-4000-8000-0000000000a1")
            try await store.writePoll(snapshot: reading(account, used: 7, at: now),
                                      now: now.addingTimeInterval(-60))
            pair = try await store.readLiveAccountsLatestPollSnapshot(tool: tool)
            XCTAssertEqual(pair.account, account)
            XCTAssertEqual(pair.latest?.snapshot.accountKey, account)
            XCTAssertEqual(pair.latest?.snapshot.primaryUsedPct, 7)
        }
    }

    /// The command-line tool runs before the updated app's first launch: the database is still
    /// the earlier version's, with no account columns, and is opened without migrating. Status
    /// reads the tool's last reading as it always did.
    func testStatusOnADatabaseFromBeforeAccounts() async throws {
        let now = Date()
        let polled = Int(now.timeIntervalSince1970) - 60
        let resets = Int(now.timeIntervalSince1970) + 10_000
        try SQLiteStore.createDatabaseForTesting(
            path: dbPath, through: "v25_model_limit_series"
        ) { db in
            try db.execute(sql: """
                INSERT INTO poll_snapshots
                    (tool, polled_at, primary_used_pct, primary_resets_at, rate_limit_reached,
                     primary_window_seconds)
                VALUES ('codex', ?, 50, ?, 0, 18000)
                """, arguments: [polled, resets])
            try db.execute(sql: """
                INSERT INTO accounts (tool, email, plan_type, updated_at)
                VALUES ('codex', 'name@example.com', 'prolite', ?)
                ON CONFLICT(tool) DO UPDATE SET email = excluded.email, plan_type = excluded.plan_type
                """, arguments: [polled])
        }
        let store = try SQLiteStore(path: dbPath, readOnly: true)

        let status = try await StatusReader.read(tool: .codex, from: store, now: now)

        XCTAssertEqual(status.snapshot?.primaryUsedPct, 50)
        XCTAssertEqual(status.snapshot?.email, "name@example.com")
        XCTAssertEqual(status.snapshot?.planType, "prolite")
        XCTAssertNil(status.snapshot?.accountKey)
    }
}
