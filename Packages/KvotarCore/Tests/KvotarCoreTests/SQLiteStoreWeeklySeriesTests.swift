import XCTest
import GRDB
@testable import KvotarCore

/// `weekly_series`: the weekly readings `quota_series` has no row for, one row per poll and weekly
/// slot, so a week's sum, peak and last reading keep every poll with its own time.
final class SQLiteStoreWeeklySeriesTests: XCTestCase {

    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let a = AccountKey(rawValue: "codex:synthetic-a")
    private let b = AccountKey(rawValue: "codex:synthetic-b")

    private var dbPath: String!
    private var store: SQLiteStore!

    override func setUpWithError() throws {
        dbPath = NSTemporaryDirectory().appending("kvotar-weekly-series-\(UUID().uuidString).db")
        store = try SQLiteStore(path: dbPath)
    }

    override func tearDown() {
        store = nil
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + s) }
    }

    private struct Stored: Equatable {
        let account: String
        let polledAt: Int
        let slot: String
        let usedPct: Double?
        let resetsAt: Int?
        let windowSeconds: Int?
    }

    private func stored(_ account: AccountKey? = nil) async throws -> [Stored] {
        try await store.withPool { pool in
            try pool.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT * FROM weekly_series ORDER BY account_key, polled_at, slot
                    """).map {
                    Stored(account: $0["account_key"], polledAt: $0["polled_at"], slot: $0["slot"],
                           usedPct: $0["used_pct"], resetsAt: $0["resets_at"],
                           windowSeconds: $0["window_seconds"])
                }.filter { account == nil || $0.account == account?.rawValue }
            }
        }
    }

    private func count(_ sql: String) async throws -> Int {
        try await store.withPool { pool in try pool.read { db in try Int.fetchOne(db, sql: sql) ?? 0 } }
    }

    /// A Codex reading with no primary window running: the weekly alone.
    private func weeklyOnly(_ used: Double?, account: AccountKey? = nil,
                            reset: TimeInterval = 400_000) -> QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: nil, primaryResetsAt: nil,
                      primaryWindowSeconds: 18_000, secondaryUsedPct: used,
                      secondaryResetsAt: base + reset, secondaryWindowSeconds: 604_800,
                      rateLimitReached: false, accountKey: account ?? a)
    }

    /// Each pair of sequences reads the same at its ends and differs in between; every poll keeps
    /// its own row, so the two stay different, also after the retention job.
    func testEveryPollKeepsItsOwnReading() async throws {
        let pairs: [([Double?], [Double?])] = [
            ([10, 10, 10, 20], [10, 10, 20, 20]),
            ([89, 90, 90], [89, 89, 90]),
            ([10, nil, 20], [10, 15, 20]),
        ]
        for (index, pair) in pairs.enumerated() {
            let one = AccountKey(rawValue: "codex:pair-\(index)-one")
            let two = AccountKey(rawValue: "codex:pair-\(index)-two")
            for (i, used) in pair.0.enumerated() {
                try await store.writePoll(snapshot: weeklyOnly(used, account: one),
                                          now: base + TimeInterval(i * 300))
            }
            for (i, used) in pair.1.enumerated() {
                try await store.writePoll(snapshot: weeklyOnly(used, account: two),
                                          now: base + TimeInterval(i * 300))
            }
        }
        func sequences() async throws -> [[Double?]] {
            var out: [[Double?]] = []
            for index in pairs.indices {
                for side in ["one", "two"] {
                    out.append(try await stored(AccountKey(rawValue: "codex:pair-\(index)-\(side)"))
                        .map(\.usedPct))
                }
            }
            return out
        }
        let before = try await sequences()
        XCTAssertEqual(before, [[10, 10, 10, 20], [10, 10, 20, 20], [89, 90, 90], [89, 89, 90],
                                [10, nil, 20], [10, 15, 20]])
        try await store.runRetentionCleanup()
        let after = try await sequences()
        XCTAssertEqual(after, before)
    }

    /// The last poll before a reset at :25 against one at :29: each keeps its own time.
    func testTheLastPollBeforeTheResetKeepsItsTime() async throws {
        let reset: TimeInterval = 1_800 // :30
        try await store.writePoll(snapshot: weeklyOnly(97, reset: reset), now: base + 1_500)
        try await store.writePoll(snapshot: weeklyOnly(98, account: b, reset: reset),
                                  now: base + 1_740)
        let rows = try await stored()
        XCTAssertEqual(rows.map(\.polledAt), [Int(base.timeIntervalSince1970) + 1_500,
                                              Int(base.timeIntervalSince1970) + 1_740])
        XCTAssertEqual(rows.map(\.resetsAt), [Int(base.timeIntervalSince1970) + 1_800,
                                              Int(base.timeIntervalSince1970) + 1_800])
    }

    func testASevenDayPrimaryWithNoReset() async throws {
        let snapshot = QuotaSnapshot(tool: .codex, primaryUsedPct: 30, primaryResetsAt: nil,
                                     primaryWindowSeconds: 604_800, secondaryUsedPct: nil,
                                     secondaryResetsAt: nil, rateLimitReached: false,
                                     accountKey: a)
        try await store.writePoll(snapshot: snapshot, now: base)
        let awaited1 = try await count("SELECT COUNT(*) FROM quota_series")
        XCTAssertEqual(awaited1, 0)
        let awaited2 = try await stored()
        XCTAssertEqual(awaited2, [Stored(
            account: a.rawValue, polledAt: Int(base.timeIntervalSince1970), slot: "primary",
            usedPct: 30, resetsAt: nil, windowSeconds: 604_800)])
    }

    /// Claude states no weekly width: a secondary with none counts as weekly.
    func testASecondaryWithNoWidth() async throws {
        let snapshot = QuotaSnapshot(tool: .claude, primaryUsedPct: nil, primaryResetsAt: nil,
                                     primaryWindowSeconds: 18_000, secondaryUsedPct: 44,
                                     secondaryResetsAt: base + 400_000, rateLimitReached: nil,
                                     nullWindowSource: .provider,
                                     accountKey: AccountKey(rawValue: "claude:synthetic"))
        try await store.writePoll(snapshot: snapshot, now: base)
        let awaited3 = try await stored().map(\.slot)
        XCTAssertEqual(awaited3, ["secondary"])
        let awaited4 = try await stored().map(\.windowSeconds)
        XCTAssertEqual(awaited4, [nil])
    }

    /// A primary running beside a weekly with no reset: `quota_series` holds it, with NULL there.
    func testAPrimaryWithAWeeklyMissingItsResetStaysInQuotaSeries() async throws {
        let snapshot = QuotaSnapshot(tool: .codex, primaryUsedPct: 12, primaryResetsAt: base + 9_000,
                                     primaryWindowSeconds: 18_000, secondaryUsedPct: 40,
                                     secondaryResetsAt: nil, secondaryWindowSeconds: 604_800,
                                     rateLimitReached: false, accountKey: a)
        try await store.writePoll(snapshot: snapshot, now: base)
        let awaited5 = try await count("SELECT COUNT(*) FROM quota_series WHERE secondary_resets_at IS NULL")
        XCTAssertEqual(awaited5, 1)
        let awaited6 = try await stored()
        XCTAssertEqual(awaited6, [])
    }

    /// The second is held in `quota_series` by another account: this reading's weekly lands here.
    func testTheSecondHeldByAnotherAccount() async throws {
        func running(_ account: AccountKey) -> QuotaSnapshot {
            QuotaSnapshot(tool: .codex, primaryUsedPct: 12, primaryResetsAt: base + 9_000,
                          primaryWindowSeconds: 18_000, secondaryUsedPct: 40,
                          secondaryResetsAt: base + 400_000, secondaryWindowSeconds: 604_800,
                          rateLimitReached: false, accountKey: account)
        }
        try await store.writePoll(snapshot: running(b), now: base)
        try await store.writePoll(snapshot: running(a), now: base)
        let awaited7 = try await count("SELECT COUNT(*) FROM quota_series")
        XCTAssertEqual(awaited7, 1)
        let awaited8 = try await stored()
        XCTAssertEqual(awaited8, [Stored(
            account: a.rawValue, polledAt: Int(base.timeIntervalSince1970), slot: "secondary",
            usedPct: 40, resetsAt: Int(base.timeIntervalSince1970) + 400_000,
            windowSeconds: 604_800)])
    }

    func testTwoAccountsInOneSecondAndTheSameAccountReplaces() async throws {
        try await store.writePoll(snapshot: weeklyOnly(10, account: a), now: base)
        try await store.writePoll(snapshot: weeklyOnly(20, account: b), now: base)
        try await store.writePoll(snapshot: weeklyOnly(11, account: a), now: base)
        let awaited9 = try await stored().map(\.usedPct)
        XCTAssertEqual(awaited9, [11, 20])
    }
}
