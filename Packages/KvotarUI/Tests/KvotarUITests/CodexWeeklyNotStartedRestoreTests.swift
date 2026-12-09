import XCTest
import KvotarCore
@testable import KvotarUI

/// Write → restore → cached render of a Codex reading with both windows not started. The stored
/// reading keeps the primary's width and not the weekly's (accepted gap), so the weekly row reads
/// `reset unknown` until the first poll — and, with no date on the row, opens no reset card that
/// would call a date exact. Every key and figure here is invented.
@MainActor
final class CodexWeeklyNotStartedRestoreTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_890_000_000)
    private let account = AccountKey.identified(tool: .codex, userId: "user-synthetic-3b",
                                                workspaceId: "ws-synthetic-3b")
    private var dbPath: String!
    private var store: SQLiteStore!

    override func setUp() async throws {
        dbPath = NSTemporaryDirectory().appending("kvotar-3b-restore-\(UUID().uuidString).db")
        store = try SQLiteStore(path: dbPath)
    }

    override func tearDown() async throws {
        store = nil
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + s) }
    }

    func testRestoredBothNotStartedShowsResetUnknownWithNoDateCard() async throws {
        // As the adapter builds it: both placeholders dropped, 0 % and the widths kept.
        let live = QuotaSnapshot(tool: .codex, primaryUsedPct: 0, primaryResetsAt: nil,
                                 primaryWindowSeconds: 18_000, secondaryUsedPct: 0,
                                 secondaryResetsAt: nil, secondaryWindowSeconds: 604_800,
                                 rateLimitReached: false, source: .appServerRPC,
                                 email: "user@example.com", planType: "plus",
                                 accountKey: account)
        let polledAt = now.addingTimeInterval(-90)
        try await store.writePoll(snapshot: live, now: polledAt)
        let read = try await store.readLatestPollSnapshot(tool: .codex, account: account)
        let restored = try XCTUnwrap(read).snapshot

        let vm = AppViewModel()
        vm.applyCached(tool: .codex, state: .idleFallback, snapshot: restored,
                       asOf: polledAt, now: now)

        XCTAssertEqual(vm.codexState.header?.heroDetails.map(\.text), ["not started"],
                       "the primary width is stored, so the five-hour still reads not started")
        let weekly = try XCTUnwrap(vm.codexState.otherLimits?.rows
            .first { $0.id == .secondaryWindow })
        XCTAssertEqual(weekly.value.hasPrefix("100% left"), true)
        XCTAssertEqual(weekly.reset, "reset unknown")
        XCTAssertNil(weekly.resetExplanation, "no card calls a date exact beside no date")
    }
}
