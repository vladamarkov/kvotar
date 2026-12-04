import XCTest
import Foundation
import KvotarCore
@testable import KvotarCLI

/// `status` reads the last reading of the account the tool is on, not a reading recorded before
/// accounts were tracked. Synthetic rows in a temporary database.
final class StatusReaderAccountTests: XCTestCase {

    private var dbPath: String!

    override func setUp() {
        super.setUp()
        dbPath = NSTemporaryDirectory().appending("kvotar-status-account-\(UUID().uuidString).db")
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbPath + suffix)
        }
        super.tearDown()
    }

    private func reading(_ account: AccountKey?, used: Double, at now: Date) -> QuotaSnapshot {
        QuotaSnapshot(
            tool: .codex, primaryUsedPct: used,
            primaryResetsAt: now.addingTimeInterval(10_000), primaryWindowSeconds: 18_000,
            secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: false,
            email: "name@example.com", planType: "prolite", accountKey: account)
    }

    func testStatusReadsTheLiveAccountsReading() async throws {
        let store = try SQLiteStore(path: dbPath)
        let now = Date()
        let account = AccountKey.identified(tool: .codex, userId: "user-synthetic-0001",
                                            workspaceId: "00000000-0000-4000-8000-0000000000a1")
        // A reading from before accounts were tracked, then the proven account's own.
        try await store.writePoll(snapshot: reading(nil, used: 50, at: now),
                                  now: now.addingTimeInterval(-3_600))
        try await store.writePoll(snapshot: reading(account, used: 7, at: now),
                                  now: now.addingTimeInterval(-60))

        let status = try await StatusReader.read(tool: .codex, from: store, now: now)

        XCTAssertEqual(status.snapshot?.primaryUsedPct, 7)
        XCTAssertEqual(status.snapshot?.accountKey, account)
    }

    func testStatusBeforeAnyAccountIsProvenReadsTheUnownedReading() async throws {
        let store = try SQLiteStore(path: dbPath)
        let now = Date()
        try await store.writePoll(snapshot: reading(nil, used: 50, at: now),
                                  now: now.addingTimeInterval(-60))

        let status = try await StatusReader.read(tool: .codex, from: store, now: now)

        XCTAssertEqual(status.snapshot?.primaryUsedPct, 50)
    }
}
