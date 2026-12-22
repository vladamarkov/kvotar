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

    /// The tool under test. The quota-side and local-session tests run once for each tool, since
    /// History's owner rule and the local owner rule are shared code keyed by `Tool`.
    private var tool: Tool = .codex
    private var personal: AccountKey {
        .identified(tool: tool, userId: "user-synthetic-0001",
                    workspaceId: "workspace-synthetic-personal")
    }
    private var business: AccountKey {
        .identified(tool: tool, userId: "user-synthetic-0001",
                    workspaceId: "workspace-synthetic-business")
    }

    override func setUp() {
        super.setUp()
        dbPath = NSTemporaryDirectory().appending("kvotar-history-accounts-\(UUID().uuidString).db")
    }

    override func tearDown() {
        for tool in ["", ".claude", ".codex"] {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: dbPath + tool + suffix)
            }
        }
        dbPath = nil
        super.tearDown()
    }

    private func reader(_ store: SQLiteStore) async throws -> HistoryReportReader {
        let table = PricingTable(
            version: "1.0.0", updated: "2026-06-08", models: [:],
            fallback: Dictionary(uniqueKeysWithValues: Tool.allCases.map {
                ($0.rawValue, ModelPricing(inputPerMtok: 2.00, outputPerMtok: 8.00,
                                           cacheCreationPerMtok: 0.50, cacheReadPerMtok: 0.50))
            }))
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("history-accounts-pricing-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: dir.appendingPathComponent("pricing.json"))
        let engine = EstimatedValueEngine(store: store, bundle: try XCTUnwrap(Bundle(url: dir)))
        await engine.loadPricingTable()
        return HistoryReportReader(store: store, valueEngine: engine)
    }

    /// One reading of the tool under test `day` days after `base`, in a five-hour window of its
    /// own.
    private func reading(_ account: AccountKey?, used: Double, day: Double,
                         minute: Double = 0) -> (QuotaSnapshot, Date) {
        let at = base.addingTimeInterval(day * 86_400 + minute * 60)
        let window = base.addingTimeInterval(day * 86_400 + 18_000)
        return (QuotaSnapshot(tool: tool, primaryUsedPct: used, primaryResetsAt: window,
                              primaryWindowSeconds: 18_000, secondaryUsedPct: nil,
                              secondaryResetsAt: nil, rateLimitReached: false,
                              accountKey: account), at)
    }

    private func write(_ store: SQLiteStore, _ account: AccountKey?, used: Double, day: Double,
                       minute: Double = 0) async throws {
        let (snapshot, at) = reading(account, used: used, day: day, minute: minute)
        try await store.writePoll(snapshot: snapshot, now: at)
    }

    /// The History page's 30-day range, in UTC.
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// The page's limit facts of the tool under test, for the 30 days to `now`.
    private func limits(_ reader: HistoryReportReader) async -> HistoryLimitFacts {
        await reader.limitFacts(tool: tool, from: now.addingTimeInterval(-30 * 86_400), until: now,
                                calendar: utc)
    }

    /// The highest reading of each 5-hour window the page's limit facts hold, oldest first.
    private func fiveHourPeaks(_ reader: HistoryReportReader) async -> [Double] {
        await limits(reader).windows.filter { $0.limit == .fiveHour }.map(\.peak)
    }

    /// The page's work facts of the tool under test, for the 30 days to `now`.
    private func work(_ reader: HistoryReportReader) async -> HistoryWorkFacts {
        await reader.workFacts(tool: tool, from: now.addingTimeInterval(-30 * 86_400), until: now,
                               calendar: utc)
    }

    // MARK: The legacy read

    /// Rows with no account, of the unidentified mode, of A and of B in one table. What History
    /// reads depends only on the live account and whether it adopted the old rows.
    func testLegacyReadWithNullUnidentifiedAAndB() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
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
                            VALUES ('\(tool.rawValue)', ?, ?, ?, ?)
                            """, arguments: [start + index * 60, pct, start + 18_000, owner?.rawValue])
                    }
                }
            }
            func read(_ owner: SQLiteStore.HistoryOwner) async throws -> [Double] {
                try await store.quotaSeriesRange(tool: tool, since: base, until: now, history: owner)
                    .map(\.usedPct)
            }

            // No live account yet: the rows from before accounts were tracked.
            var owner = try await store.historyOwner(tool: tool)
            XCTAssertNil(owner.live)
            XCTAssertTrue(owner.includesRowsWithNoAccount)
            var values = try await read(owner)
            XCTAssertEqual(values, [10])

            let adopter = SQLiteStore.HistoryOwner(live: personal, includesRowsWithNoAccount: true)
            values = try await read(adopter)
            XCTAssertEqual(values, [10, 30])
            values = try await read(SQLiteStore.HistoryOwner(
                live: business, includesRowsWithNoAccount: false))
            XCTAssertEqual(values, [40])
            owner = SQLiteStore.HistoryOwner(live: .unidentified, includesRowsWithNoAccount: false)
            values = try await read(owner)
            XCTAssertEqual(values, [20])
            XCTAssertFalse(owner.accountIdentified)
            XCTAssertTrue(adopter.accountIdentified)
        }
    }

    /// The decision is the store's: the adopter reads the old rows, another account never.
    func testHistoryOwnerFollowsTheAdoptionMark() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            try await write(store, nil, used: 10, day: 0)
            try await write(store, personal, used: 30, day: 1)
            var owner = try await store.historyOwner(tool: tool)
            XCTAssertEqual(owner.live, personal)
            XCTAssertTrue(owner.includesRowsWithNoAccount)

            try await write(store, business, used: 40, day: 2)
            owner = try await store.historyOwner(tool: tool)
            XCTAssertEqual(owner.live, business)
            XCTAssertFalse(owner.includesRowsWithNoAccount)

            // The other tool, with no account proven, is untouched.
            let other = try await store.historyOwner(tool: tool == .codex ? .claude : .codex)
            XCTAssertNil(other.live)
            XCTAssertTrue(other.includesRowsWithNoAccount)
            XCTAssertTrue(other.accountIdentified)
        }
    }

    // MARK: The Claude app reconnect

    private func claudeReading(_ store: SQLiteStore, _ account: AccountKey, used: Double,
                               day: Double, minute: Double = 0) async throws {
        let at = base.addingTimeInterval(day * 86_400 + minute * 60)
        try await store.writePoll(snapshot: QuotaSnapshot(
            tool: .claude, primaryUsedPct: used,
            primaryResetsAt: base.addingTimeInterval(day * 86_400 + 18_000),
            primaryWindowSeconds: 18_000, secondaryUsedPct: nil, secondaryResetsAt: nil,
            rateLimitReached: false, email: "\(used)@example.com", planType: "max",
            accountKey: account), now: at)
    }

    /// The reconnect marker: with the account it verified, as the store writes it now, or with
    /// none, as it was written before.
    private func reconnect(_ store: SQLiteStore, day: Double, minute: Double = 0,
                           to account: AccountKey? = nil) async throws {
        let at = Int(base.addingTimeInterval(day * 86_400 + minute * 60).timeIntervalSince1970)
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO discontinuity_events (tool, event_type, new_value, observed_at)
                    VALUES ('claude', 'account_rebound', ?, ?)
                    """, arguments: [account?.rawValue, at])
            }
        }
    }

    /// A reconnect names the account it verified and folds into the switch arriving at that
    /// account however late it lands (lid closed for hours); a switch to another account soon
    /// after does not hide it, nor does a later switch to its account after that one.
    func testClaudeReconnectFoldsIntoTheSwitchToItsAccountWhateverTheTime() async throws {
        let a = AccountKey.identified(tool: .claude, userId: "aaaaaaaa-1111-4111-8111-111111111111",
                                      workspaceId: "cccccccc-3333-4333-8333-333333333333")
        let b = AccountKey.identified(tool: .claude, userId: "bbbbbbbb-2222-4222-8222-222222222222",
                                      workspaceId: "cccccccc-3333-4333-8333-333333333333")
        let c = AccountKey.identified(tool: .claude, userId: "dddddddd-4444-4444-8444-444444444444",
                                      workspaceId: "cccccccc-3333-4333-8333-333333333333")
        let store = try SQLiteStore(path: dbPath)
        let reader = try await reader(store)
        try await claudeReading(store, a, used: 10, day: 0)
        // Reconnected to B; B's first reading lands three hours later: one row, the switch's.
        try await reconnect(store, day: 1, to: b)
        try await claudeReading(store, b, used: 20, day: 1, minute: 180)
        tool = .claude
        let changes = await limits(reader).changes.map(\.kind)
        XCTAssertEqual(changes, [.accountSwitched])

        // Reconnected to A, but the next switch, a minute later, arrives at C: both rows stay.
        try await reconnect(store, day: 2, to: a)
        try await claudeReading(store, c, used: 30, day: 2, minute: 1)
        let withReconnect = await limits(reader).changes.map(\.kind)
        XCTAssertEqual(withReconnect,
                       [.accountSwitched, .accountRebound, .accountSwitched])

        // A later switch back to A is not the one the reconnect led to: the reconnect stays.
        try await claudeReading(store, a, used: 40, day: 3)
        let withLaterSwitch = await limits(reader).changes.map(\.kind)
        XCTAssertEqual(withLaterSwitch,
                       [.accountSwitched, .accountRebound, .accountSwitched, .accountSwitched])
    }

    /// The "Connected again to the Claude app" row stays visible under the account that is live,
    /// although the marker names no account; when a reconnect led to a switch, the two are one
    /// row, the switch's.
    func testClaudeReconnectShowsUnderTheLiveAccountAndFoldsIntoItsSwitch() async throws {
        let a = AccountKey.identified(tool: .claude, userId: "aaaaaaaa-1111-4111-8111-111111111111",
                                      workspaceId: "cccccccc-3333-4333-8333-333333333333")
        let b = AccountKey.identified(tool: .claude, userId: "bbbbbbbb-2222-4222-8222-222222222222",
                                      workspaceId: "cccccccc-3333-4333-8333-333333333333")
        let store = try SQLiteStore(path: dbPath)
        let reader = try await reader(store)
        try await claudeReading(store, a, used: 10, day: 0)
        try await claudeReading(store, b, used: 20, day: 1)
        // A reconnect that changed nothing Kvotar could see: no switch follows it.
        try await reconnect(store, day: 2)
        tool = .claude
        let changes = await limits(reader).changes.map(\.kind)
        XCTAssertEqual(changes, [.accountSwitched, .accountRebound])

        // A reconnect followed a minute later by the switch it led to: one row.
        try await reconnect(store, day: 3)
        try await claudeReading(store, a, used: 30, day: 3, minute: 1)
        let withSwitch = await limits(reader).changes.map(\.kind)
        XCTAssertEqual(withSwitch,
                       [.accountSwitched, .accountRebound, .accountSwitched])
    }

    // MARK: The page's limit facts

    func testAdoptedRowsShownOnlyUnderAdopterAndNeverSeedForecast() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let reader = try await reader(store)
            try await write(store, nil, used: 10, day: 0)
            try await write(store, nil, used: 20, day: 0, minute: 5)
            try await write(store, personal, used: 30, day: 1)
            try await write(store, business, used: 70, day: 2)

            // Business is live: none of the old rows, none of Personal's.
            let peaks = await fiveHourPeaks(reader)
            XCTAssertEqual(peaks, [70])
            let owner = try await store.historyOwner(tool: tool)
            XCTAssertTrue(owner.accountIdentified)
            let switches = await limits(reader).changes.filter { $0.kind == .accountSwitched }.count
            XCTAssertEqual(switches, 1,
                           "a switch shows under either account")

            // Back to Personal, the adopter: the old rows are shown.
            try await write(store, personal, used: 35, day: 3)
            let adopterPeaks = await fiveHourPeaks(reader)
            XCTAssertEqual(adopterPeaks, [20, 30, 35])
            let bothSwitches = await limits(reader).changes.filter { $0.kind == .accountSwitched }.count
            XCTAssertEqual(bothSwitches, 2)

            // The forecast reads Personal's own rows only.
            let seed = try await store.readForecastSeedSamples(tool: tool, since: base,
                                                               account: personal)
            XCTAssertEqual(seed.map(\.usedPct), [30, 35])
        }
    }

    /// When the owner cannot be decided, History shows no quota-side rows for the tool: the
    /// rows that name no account belong to the adopter, and the live account may not be it.
    /// The local side shows no session either, tagged or not: whose they are is just as unknown.
    func testFailedOwnerLookupShowsNoQuotaRows() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let reader = try await reader(store)
            try await write(store, nil, used: 10, day: 0)
            try await write(store, personal, used: 30, day: 1)
            try await write(store, business, used: 70, day: 2)
            // Personal, the adopter, is live again: its own and the unowned sessions are still not
            // shown when the lookup fails.
            try await write(store, personal, used: 35, day: 3)
            try await session(store, "rollout-p", personal, project: "/work/p", tokens: 1_000, day: 1)
            try await session(store, "rollout-b", business, project: "/work/b", tokens: 50_000, day: 2)
            try await session(store, "rollout-u", nil, project: "/work/u", tokens: 7_000, day: 2)
            try await store.withPool { pool in
                try pool.write { db in try db.execute(sql: "DROP TABLE known_accounts") }
            }
            do {
                _ = try await store.historyOwner(tool: tool)
                XCTFail("the lookup should fail without known_accounts")
            } catch {}

            let facts = await limits(reader)
            XCTAssertTrue(facts.windows.isEmpty, "\(facts.windows.map(\.peak))")
            XCTAssertNil(facts.closed)
            XCTAssertTrue(facts.changes.isEmpty)
            XCTAssertFalse(facts.unread.isEmpty, "unknown, never none")
            let work = await work(reader)
            XCTAssertNil(work.work, "\(String(describing: work.work?.topProjects.map(\.name)))")
            XCTAssertTrue(work.isUnread)
            XCTAssertNil(work.recordsFrom)
        }
    }

    func testUnidentifiedHistoryIsNeverAdopted() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let reader = try await reader(store)
            try await write(store, nil, used: 10, day: 0)
            try await write(store, .unidentified, used: 50, day: 1)

            let peaks = await fiveHourPeaks(reader)
            XCTAssertEqual(peaks, [50])
            let owner = try await store.historyOwner(tool: tool)
            XCTAssertFalse(owner.accountIdentified)

            // The first named account after it adopts the old rows; the unidentified ones stay apart.
            try await write(store, personal, used: 30, day: 2)
            let namedPeaks = await fiveHourPeaks(reader)
            XCTAssertEqual(namedPeaks, [10, 30])
        }
    }

    /// The hour of the first verified poll holds two hourly summaries, the old one and the
    /// account's. Neither may silently replace the other: the read keeps both rows, and the fold
    /// into one row per hour (the work-per-1% series reads it) adds their counts and keeps the
    /// highest reading and the newer last values.
    func testBoundaryHourWithTwoRollupsKeepsBoth() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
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
                        VALUES ('\(tool.rawValue)', ?, 1, 100, 100, ?, ?, NULL),
                               ('\(tool.rawValue)', ?, 2, 20, 20, ?, ?, ?)
                        """, arguments: [hour, blockingReset, hour + 1_000,
                                         hour, nextReset, hour + 3_000, personalKey])
                }
            }
            let owner = SQLiteStore.HistoryOwner(live: personal, includesRowsWithNoAccount: true)
            let resets = rowsResets(try await store.historyRollups(
                tool: tool, since: base.addingTimeInterval(-3_600),
                until: base.addingTimeInterval(3_600), history: owner))
            XCTAssertEqual(resets, [blockingReset, nextReset], "the old row's reset is not lost")

            let rows = try await store.historyRollups(
                tool: tool, since: base.addingTimeInterval(-3_600),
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

    private func rowsResets(_ rows: [HistoryRollup]) -> [Int] {
        rows.compactMap(\.primaryResetsAtLast).sorted()
    }

    // MARK: Local activity per account

    /// One session of the tool under test, of `account` (nil: no owner), with one event `day`
    /// days after `base`.
    private func session(_ store: SQLiteStore, _ id: String, _ account: AccountKey?,
                         project: String, tokens: Int, day: Double) async throws {
        let at = base.addingTimeInterval(day * 86_400 + 600)
        var event = TokenEvent(tool: tool, sessionId: id, project: project,
                               model: "gpt-synthetic", surfaceBucket: "CLI", startedAt: at,
                               inputTokens: tokens, outputTokens: 0, cacheCreationTokens: 0,
                               cacheReadTokens: 0, recordedAt: at, dedupKey: "\(id)_1")
        event.accountKey = account
        try await store.writeTokenEvents([event])
    }

    /// Records the one-time pass over past session files as complete, as at the launch after it.
    private func ownerPassDone(_ store: SQLiteStore) async throws {
        try await store.writeSetting(key: SQLiteStore.sessionOwnerPassKey(tool: tool), value: "1")
    }

    /// The page's work figures of the tool under test: what any period, project, day or value
    /// line of the Work table is made of.
    private func localTotals(_ facts: HistoryWorkFacts) -> [String: AnyHashable] {
        let work = facts.work
        return [
            "tokens": work?.tokens ?? 0,
            "sessions": work?.sessions ?? 0,
            "value": work?.value ?? 0,
            "projects": work?.topProjects.map { $0.name ?? "-" } ?? [],
            "days": work?.days.reduce(0) { $0 + $1.tokens } ?? 0,
            "activeDays": work?.days.count ?? 0,
        ]
    }

    private func tokens(_ facts: HistoryWorkFacts) -> Int { facts.work?.tokens ?? 0 }
    private func projects(_ facts: HistoryWorkFacts) -> Set<String?> {
        Set(facts.work?.topProjects.map(\.name) ?? [])
    }

    /// A session tagged with Business adds nothing to Personal's History, while Personal is
    /// live: tokens, sessions, projects, the days and the value are the same as if Business had
    /// never worked on this Mac. A session with no tag counts under
    /// Personal, the first identified account, and never under Business.
    func testOtherAccountsSessionAddsNothingToTokensProjectsOrValue() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let reader = try await reader(store)
            try await ownerPassDone(store)
            try await write(store, personal, used: 30, day: 1)
            try await session(store, "rollout-p", personal, project: "/work/p", tokens: 1_000, day: 2)
            try await session(store, "rollout-u", nil, project: "/work/u", tokens: 7_000, day: 4)
            let alone = await work(reader)

            try await session(store, "rollout-b", business, project: "/work/b", tokens: 50_000, day: 3)
            let beside = await work(reader)
            XCTAssertEqual(localTotals(beside), localTotals(alone))
            XCTAssertEqual(tokens(beside), 8_000)
            XCTAssertEqual(projects(beside), ["/work/p", "/work/u"])

            // Business live: its own session only, none with no tag.
            try await write(store, business, used: 40, day: 5)
            let underBusiness = await work(reader)
            XCTAssertEqual(tokens(underBusiness), 50_000)
            XCTAssertEqual(projects(underBusiness), ["/work/b"])
        }
    }

    /// The first identified account reads every session with no tag beside its own, whatever
    /// its date: tokens, sessions, projects, the days and the value.
    /// Business reads its own only, and Personal the same again after A → B → A. Here the first
    /// account also adopted old quota rows, the shape of a real update: one row is both.
    func testFirstAccountReadsItsOwnAndUnownedSessions() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let reader = try await reader(store)
            try await ownerPassDone(store)
            try await write(store, nil, used: 10, day: 0)
            try await session(store, "rollout-u-old", nil, project: "/work/u", tokens: 5_000, day: 0)
            try await write(store, personal, used: 30, day: 1)
            let known = try await store.knownAccounts(tool: tool)
            XCTAssertEqual(known.filter { $0.adoptedHistoryBefore != nil }.map(\.key), [personal])
            let personalIsFirst = try await store.isFirstIdentifiedAccount(tool: tool,
                                                                          account: personal)
            XCTAssertTrue(personalIsFirst, "the adopter and the first account are one row")
            try await session(store, "rollout-p", personal, project: "/work/p", tokens: 1_000, day: 2)
            try await session(store, "rollout-b", business, project: "/work/b", tokens: 50_000, day: 3)
            try await session(store, "rollout-u", nil, project: "/work/u2", tokens: 7_000, day: 4)

            let underPersonal = await work(reader)
            XCTAssertEqual(tokens(underPersonal), 13_000)
            XCTAssertEqual(underPersonal.work?.sessions, 3)
            XCTAssertEqual(projects(underPersonal), ["/work/p", "/work/u", "/work/u2"])
            XCTAssertEqual(underPersonal.work?.days.reduce(0) { $0 + $1.tokens }, 13_000)
            // 13,000 input tokens at the synthetic $2.00 per million.
            XCTAssertEqual(underPersonal.work?.value ?? 0, 0.026, accuracy: 1e-9)

            try await write(store, business, used: 40, day: 5)
            let underBusiness = await work(reader)
            XCTAssertEqual(tokens(underBusiness), 50_000)
            XCTAssertEqual(underBusiness.work?.sessions, 1)
            XCTAssertEqual(projects(underBusiness), ["/work/b"])

            try await write(store, personal, used: 35, day: 6)
            let again = await work(reader)
            XCTAssertEqual(localTotals(again), localTotals(underPersonal))
        }
    }

    /// A database with no quota rows from before accounts were tracked: nothing is adopted and
    /// the quota side shows no old row, yet the first identified account still reads the
    /// sessions with no tag. Business does not, and Personal does again after A → B → A.
    func testFirstAccountReadsUnownedSessionsWithNoOldQuotaRows() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let reader = try await reader(store)
            try await ownerPassDone(store)
            try await session(store, "rollout-u-old", nil, project: "/work/u", tokens: 5_000, day: 0)
            try await write(store, personal, used: 30, day: 1)
            try await session(store, "rollout-p", personal, project: "/work/p", tokens: 1_000, day: 2)
            try await session(store, "rollout-b", business, project: "/work/b", tokens: 50_000, day: 3)
            let known = try await store.knownAccounts(tool: tool)
            XCTAssertTrue(known.allSatisfy { $0.adoptedHistoryBefore == nil }, "nothing adopted")
            let owner = try await store.historyOwner(tool: tool)
            XCTAssertFalse(owner.includesRowsWithNoAccount, "the quota side is unchanged")
            XCTAssertTrue(owner.liveIsFirstAccount)

            let underPersonal = await work(reader)
            XCTAssertEqual(tokens(underPersonal), 6_000)
            XCTAssertEqual(underPersonal.work?.sessions, 2)
            XCTAssertEqual(projects(underPersonal), ["/work/p", "/work/u"])
            let peaks = await fiveHourPeaks(reader)
            XCTAssertEqual(peaks, [30])

            try await write(store, business, used: 40, day: 5)
            let underBusiness = await work(reader)
            XCTAssertEqual(tokens(underBusiness), 50_000)
            XCTAssertEqual(projects(underBusiness), ["/work/b"])

            try await write(store, personal, used: 35, day: 6)
            let again = await work(reader)
            XCTAssertEqual(localTotals(again), localTotals(underPersonal))
        }
    }

    /// The first account reads the sessions with no owner only once its own tool's pass is
    /// recorded as complete: before it, its own sessions only; the other tool's pass does not
    /// count.
    func testFirstAccountWaitsForItsOwnToolsOwnerPass() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let reader = try await reader(store)
            let other: Tool = tool == .claude ? .codex : .claude
            try await store.writeSetting(key: SQLiteStore.sessionOwnerPassKey(tool: other),
                                         value: "1")
            try await write(store, personal, used: 30, day: 1)
            try await session(store, "s-p", personal, project: "/work/p", tokens: 1_000, day: 2)
            try await session(store, "s-u", nil, project: "/work/u", tokens: 7_000, day: 3)
            var owner = try await store.historyOwner(tool: tool)
            XCTAssertFalse(owner.sessionOwnersAssigned, "\(tool)")
            XCTAssertEqual(owner.localOwner, .only(personal))
            let before = tokens(await work(reader))
            XCTAssertEqual(before, 1_000)

            try await ownerPassDone(store)
            owner = try await store.historyOwner(tool: tool)
            XCTAssertEqual(owner.localOwner, .withUnowned(personal))
            let after = tokens(await work(reader))
            XCTAssertEqual(after, 8_000)
        }
        XCTAssertEqual(SQLiteStore.sessionOwnerPassKey(tool: .codex),
                       "jsonl_account_tag_done_codex_v2")
        XCTAssertEqual(SQLiteStore.sessionOwnerPassKey(tool: .claude),
                       "jsonl_account_tag_done_claude")
    }

    /// The "account not identified" mode and a tool with no account proven yet read every
    /// session of the tool, tagged or not.
    func testUnidentifiedModeAndUnprovenToolReadEverySession() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let reader = try await reader(store)
            try await session(store, "rollout-p", personal, project: "/work/p", tokens: 1_000, day: 2)
            try await session(store, "rollout-b", business, project: "/work/b", tokens: 50_000, day: 3)
            try await session(store, "rollout-u", nil, project: "/work/u", tokens: 7_000, day: 4)

            let unproven = tokens(await work(reader))
            XCTAssertEqual(unproven, 58_000)

            try await write(store, .unidentified, used: 50, day: 5)
            let unidentified = await work(reader)
            XCTAssertEqual(tokens(unidentified), 58_000)
            XCTAssertEqual(unidentified.work?.sessions, 3)

            for first in [false, true] {
                for assigned in [false, true] {
                    XCTAssertNil(AccountKey.localOwner(live: nil, firstAccount: first,
                                                       ownersAssigned: assigned))
                    XCTAssertNil(AccountKey.localOwner(live: nil, firstAccount: first,
                                                       ownersAssigned: assigned))
                    XCTAssertNil(AccountKey.localOwner(live: .unidentified,
                                                       firstAccount: first, ownersAssigned: assigned))
                }
            }
            XCTAssertEqual(AccountKey.localOwner(live: personal, firstAccount: false,
                                                 ownersAssigned: true), .only(personal))
            XCTAssertEqual(AccountKey.localOwner(live: personal, firstAccount: true,
                                                 ownersAssigned: false), .only(personal),
                           "before the owner pass, a session with no owner may be another account's")
            XCTAssertEqual(AccountKey.localOwner(live: personal, firstAccount: true,
                                                 ownersAssigned: true), .withUnowned(personal))
        }
    }
}
