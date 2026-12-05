import XCTest
import GRDB
@testable import KvotarCore

/// What the History window reads per account (decision record 0006): the live account's rows,
/// plus the rows from before accounts were tracked for the account that adopted them. Account
/// keys are digests of made-up ids.
final class HistoryReportReaderAccountTests: XCTestCase {

    private var dbPath: String!
    /// 2026-08-16 12:00:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_786_881_600)
    private var base: Date { now.addingTimeInterval(-10 * 86_400) }

    private let personal = AccountKey.identified(
        tool: .codex, userId: "user-synthetic-0001", workspaceId: "workspace-synthetic-personal")
    private let business = AccountKey.identified(
        tool: .codex, userId: "user-synthetic-0001", workspaceId: "workspace-synthetic-business")

    override func setUp() {
        super.setUp()
        dbPath = NSTemporaryDirectory().appending("kvotar-history-accounts-\(UUID().uuidString).db")
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + suffix) }
        dbPath = nil
        super.tearDown()
    }

    private func reader(_ store: SQLiteStore) async throws -> HistoryReportReader {
        let table = PricingTable(
            version: "1.0.0", updated: "2026-06-08", models: [:],
            fallback: ["codex": ModelPricing(inputPerMtok: 2.00, outputPerMtok: 8.00,
                                             cacheCreationPerMtok: 0.50, cacheReadPerMtok: 0.50)])
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("history-accounts-pricing-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: dir.appendingPathComponent("pricing.json"))
        let engine = EstimatedValueEngine(store: store, bundle: try XCTUnwrap(Bundle(url: dir)))
        await engine.loadPricingTable()
        return HistoryReportReader(store: store, valueEngine: engine)
    }

    /// One Codex reading `day` days after `base`, in a five-hour window of its own.
    private func reading(_ account: AccountKey?, used: Double, day: Double,
                         minute: Double = 0) -> (QuotaSnapshot, Date) {
        let at = base.addingTimeInterval(day * 86_400 + minute * 60)
        let window = base.addingTimeInterval(day * 86_400 + 18_000)
        return (QuotaSnapshot(tool: .codex, primaryUsedPct: used, primaryResetsAt: window,
                              primaryWindowSeconds: 18_000, secondaryUsedPct: nil,
                              secondaryResetsAt: nil, rateLimitReached: false,
                              accountKey: account), at)
    }

    private func write(_ store: SQLiteStore, _ account: AccountKey?, used: Double, day: Double,
                       minute: Double = 0) async throws {
        let (snapshot, at) = reading(account, used: used, day: day, minute: minute)
        try await store.writePoll(snapshot: snapshot, now: at)
    }

    private func codex(_ report: HistoryReport) throws -> HistoryReport.ToolReport {
        try XCTUnwrap(report.tools.first { $0.tool == .codex })
    }

    // MARK: The legacy read

    /// Rows with no account, of the unidentified mode, of A and of B in one table. What History
    /// reads depends only on the live account and whether it adopted the old rows.
    func testLegacyReadWithNullUnidentifiedAAndB() async throws {
        let store = try SQLiteStore(path: dbPath)
        let owners: [(AccountKey?, Double)] = [
            (nil, 10), (.unidentified, 20), (personal, 30), (business, 40),
        ]
        let start = Int(base.timeIntervalSince1970)
        try await store.withPool { pool in
            try pool.write { db in
                for (index, (owner, pct)) in owners.enumerated() {
                    try db.execute(sql: """
                        INSERT INTO quota_series
                            (tool, polled_at, primary_used_pct, primary_resets_at, account_key)
                        VALUES ('codex', ?, ?, ?, ?)
                        """, arguments: [start + index * 60, pct, start + 18_000, owner?.rawValue])
                }
            }
        }
        func read(_ owner: SQLiteStore.HistoryOwner) async throws -> [Double] {
            try await store.quotaSeriesRange(tool: .codex, since: base, until: now, history: owner)
                .map(\.usedPct)
        }

        // No live account yet: the rows from before accounts were tracked, not marked.
        var owner = try await store.historyOwner(tool: .codex)
        XCTAssertNil(owner.live)
        XCTAssertNil(owner.assumedBefore)
        var values = try await read(owner)
        XCTAssertEqual(values, [10])

        let adopter = SQLiteStore.HistoryOwner(live: personal, includesRowsWithNoAccount: true,
                                               assumedBefore: base)
        values = try await read(adopter)
        XCTAssertEqual(values, [10, 30])
        values = try await read(SQLiteStore.HistoryOwner(
            live: business, includesRowsWithNoAccount: false, assumedBefore: nil))
        XCTAssertEqual(values, [40])
        owner = SQLiteStore.HistoryOwner(live: .unidentified, includesRowsWithNoAccount: false,
                                         assumedBefore: nil)
        values = try await read(owner)
        XCTAssertEqual(values, [20])
        XCTAssertFalse(owner.accountIdentified)
        XCTAssertTrue(adopter.accountIdentified)
    }

    /// The decision is the store's: the adopter reads the old rows marked, another account never.
    func testHistoryOwnerFollowsTheAdoptionMark() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await write(store, nil, used: 10, day: 0)
        try await write(store, personal, used: 30, day: 1)
        var owner = try await store.historyOwner(tool: .codex)
        XCTAssertEqual(owner.live, personal)
        XCTAssertTrue(owner.includesRowsWithNoAccount)
        XCTAssertEqual(owner.assumedBefore, base.addingTimeInterval(86_400))

        try await write(store, business, used: 40, day: 2)
        owner = try await store.historyOwner(tool: .codex)
        XCTAssertEqual(owner.live, business)
        XCTAssertFalse(owner.includesRowsWithNoAccount)
        XCTAssertNil(owner.assumedBefore)

        let claude = try await store.historyOwner(tool: .claude)
        XCTAssertNil(claude.live)
        XCTAssertTrue(claude.includesRowsWithNoAccount)
        XCTAssertNil(claude.assumedBefore, "Claude's history is its one ordinary history")
        XCTAssertTrue(claude.accountIdentified)
    }

    // MARK: The report

    func testAdoptedRowsShownOnlyUnderAdopterAndNeverSeedForecast() async throws {
        let store = try SQLiteStore(path: dbPath)
        let reader = try await reader(store)
        try await write(store, nil, used: 10, day: 0)
        try await write(store, nil, used: 20, day: 0, minute: 5)
        try await write(store, personal, used: 30, day: 1)
        try await write(store, business, used: 70, day: 2)

        // Business is live: none of the old rows, none of Personal's.
        var report = try codex(await reader.report(now: now))
        XCTAssertEqual(report.quotaWindows.map(\.highWaterPct), [70])
        XCTAssertNil(report.assumedBefore)
        XCTAssertTrue(report.accountIdentified)
        XCTAssertEqual(report.accountChanges.filter { $0.kind == .accountSwitched }.count, 1,
                       "a switch shows under either account")

        // Back to Personal, the adopter: the old rows are shown and marked.
        try await write(store, personal, used: 35, day: 3)
        report = try codex(await reader.report(now: now))
        XCTAssertEqual(report.quotaWindows.map(\.highWaterPct), [20, 30, 35])
        XCTAssertEqual(report.assumedBefore, base.addingTimeInterval(86_400))
        XCTAssertEqual(report.accountChanges.filter { $0.kind == .accountSwitched }.count, 2)

        // The forecast reads Personal's own rows only.
        let seed = try await store.readForecastSeedSamples(tool: .codex, since: base,
                                                           account: personal)
        XCTAssertEqual(seed.map(\.usedPct), [30, 35])
    }

    /// When the owner cannot be decided, History shows no quota-side rows for the tool: the
    /// rows that name no account belong to the adopter, and the live account may not be it.
    func testFailedOwnerLookupShowsNoQuotaRows() async throws {
        let store = try SQLiteStore(path: dbPath)
        let reader = try await reader(store)
        try await write(store, nil, used: 10, day: 0)
        try await write(store, personal, used: 30, day: 1)
        try await write(store, business, used: 70, day: 2)
        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: "DROP TABLE known_accounts") }
        }
        do {
            _ = try await store.historyOwner(tool: .codex)
            XCTFail("the lookup should fail without known_accounts")
        } catch {}

        let report = try codex(await reader.report(now: now))
        XCTAssertTrue(report.quotaWindows.isEmpty, "\(report.quotaWindows.map(\.highWaterPct))")
        XCTAssertTrue(report.weeklyLimits.isEmpty)
        XCTAssertTrue(report.limitBlocks.isEmpty)
        XCTAssertTrue(report.accountChanges.isEmpty)
        XCTAssertNil(report.watchingSince)
        XCTAssertNil(report.assumedBefore)
    }

    func testUnidentifiedHistoryIsNeverAdopted() async throws {
        let store = try SQLiteStore(path: dbPath)
        let reader = try await reader(store)
        try await write(store, nil, used: 10, day: 0)
        try await write(store, .unidentified, used: 50, day: 1)

        let report = try codex(await reader.report(now: now))
        XCTAssertEqual(report.quotaWindows.map(\.highWaterPct), [50])
        XCTAssertNil(report.assumedBefore)
        XCTAssertFalse(report.accountIdentified)

        // The first named account after it adopts the old rows; the unidentified ones stay apart.
        try await write(store, personal, used: 30, day: 2)
        let named = try codex(await reader.report(now: now))
        XCTAssertEqual(named.quotaWindows.map(\.highWaterPct), [10, 30])
        XCTAssertNotNil(named.assumedBefore)
    }

    /// The hour of the first verified poll holds two hourly summaries, the old one and the
    /// account's. Neither may silently replace the other. Here the window that blocked ended
    /// inside the hour: the old row saw it at 100 % with its reset, the account's newer row
    /// already sees the next window. The block keeps the old row's reset; the newer row alone
    /// would claim the block lasted until the next window's reset.
    func testBoundaryHourWithTwoRollupsKeepsBoth() async throws {
        let store = try SQLiteStore(path: dbPath)
        let reader = try await reader(store)
        let hour = Int(base.timeIntervalSince1970) / 3_600 * 3_600
        let blockingReset = hour + 1_800
        let nextReset = blockingReset + 18_000
        let personalKey = personal.rawValue
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO history_rollups
                        (tool, hour_start, snapshot_count, primary_used_pct_max,
                         primary_used_pct_last, primary_resets_at_last, last_polled_at,
                         account_key)
                    VALUES ('codex', ?, 1, 100, 100, ?, ?, NULL),
                           ('codex', ?, 2, 20, 20, ?, ?, ?)
                    """, arguments: [hour, blockingReset, hour + 1_000,
                                     hour, nextReset, hour + 3_000, personalKey])
            }
        }
        let owner = SQLiteStore.HistoryOwner(live: personal, includesRowsWithNoAccount: true,
                                             assumedBefore: base)
        let hit = SQLiteStore.LimitHit(
            firedAt: Date(timeIntervalSince1970: TimeInterval(hour + 500)),
            windowStart: Date(timeIntervalSince1970: TimeInterval(blockingReset - 18_000)))
        let blocks = await reader.limitBlocks(tool: .codex, hits: [hit], owner: owner)
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(blocks.first?.resetAt,
                       Date(timeIntervalSince1970: TimeInterval(blockingReset)),
                       "the old row's reset is the block's, not the next window's")
        XCTAssertEqual(blocks.first?.windowSeconds, 18_000)

        let rows = try await store.historyRollups(
            tool: .codex, since: base.addingTimeInterval(-3_600),
            until: base.addingTimeInterval(3_600), history: owner)
        XCTAssertEqual(rows.count, 2)
        let folded = HistoryRollup.oneRowPerHour(rows)
        XCTAssertEqual(folded.count, 1)
        XCTAssertEqual(folded.first?.snapshotCount, 3)
        XCTAssertEqual(folded.first?.primaryUsedPctMax, 100)
        XCTAssertEqual(folded.first?.primaryUsedPctLast, 20)
        XCTAssertEqual(folded.first?.primaryResetsAtLast, nextReset)
    }
}
