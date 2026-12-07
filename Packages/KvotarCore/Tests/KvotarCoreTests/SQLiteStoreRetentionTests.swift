import XCTest
import GRDB
@testable import KvotarCore

/// The §17.2 ordered aggregate-before-purge pass (STEP_50 — REV-42 + REV-43).
/// `runRetentionCleanup()` reads the wall clock, so fixtures are laid out relative to real
/// `now`: doomed snapshots sit in a fully-elapsed UTC hour older than the 2h cutoff.
final class SQLiteStoreRetentionTests: XCTestCase {

    private var dbPath: String!
    private var now: Int!
    /// An hour bucket old enough that everything in it is past the 2h snapshot cutoff.
    private var hourStart: Int!

    override func setUp() {
        super.setUp()
        dbPath = NSTemporaryDirectory()
            .appending("kvotar-retention-\(UUID().uuidString).db")
        now = Int(Date().timeIntervalSince1970)
        hourStart = ((now - 10800) / 3600) * 3600
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] {
            for tool in ["", ".claude", ".codex"] {
                try? FileManager.default.removeItem(atPath: dbPath + tool + suffix)
            }
        }
        dbPath = nil
        super.tearDown()
    }

    // MARK: - Fixture helpers

    private func insertSnapshot(
        _ store: SQLiteStore, tool: String = "claude", polledAt: Int,
        primaryPct: Double?, secondaryPct: Double? = nil, rateLimitReached: Int? = nil
    ) async throws {
        // Locals only in the closure — capturing test-class properties is a Sendable violation.
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO poll_snapshots
                        (tool, polled_at, primary_used_pct, secondary_used_pct,
                         rate_limit_reached)
                    VALUES (?, ?, ?, ?, ?)
                    """, arguments: [tool, polledAt, primaryPct, secondaryPct, rateLimitReached])
            }
        }
    }

    private struct RollupFacts {
        var snapshotCount: Int
        var primaryMin: Double?
        var primaryMax: Double?
        var primaryLast: Double?
        var rateLimitReachedMax: Int?
        var planType: String?
        var lastPolledAt: Int
    }

    private func rollupFacts(_ store: SQLiteStore, tool: String = "claude")
        async throws -> RollupFacts?
    {
        let hourStart: Int = hourStart
        return try await store.withPool { pool in
            try pool.read { db in
                guard let row = try Row.fetchOne(db, sql: """
                    SELECT * FROM history_rollups WHERE tool = ? AND hour_start = ?
                    """, arguments: [tool, hourStart]) else { return nil }
                return RollupFacts(
                    snapshotCount: row["snapshot_count"],
                    primaryMin: row["primary_used_pct_min"],
                    primaryMax: row["primary_used_pct_max"],
                    primaryLast: row["primary_used_pct_last"],
                    rateLimitReachedMax: row["rate_limit_reached_max"],
                    planType: row["plan_type"],
                    lastPolledAt: row["last_polled_at"])
            }
        }
    }

    private func count(_ store: SQLiteStore, _ sql: String, _ args: StatementArguments = [])
        async throws -> Int
    {
        try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: sql, arguments: args) ?? 0
            }
        }
    }

    // MARK: - history_rollups: aggregate-before-purge

    /// One hour bucket fed by two successive cleanup passes merges into a single row with
    /// correct min/max/count/last (§17.1 merge semantics) — the 2h-retention / 30-min-cadence
    /// case where a bucket is purged across up to three runs.
    func testRollupMergesAcrossCleanupRuns() async throws {
        let store = try SQLiteStore(path: dbPath)
        let now: Int = now
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO accounts (tool, email, plan_type, updated_at)
                    VALUES ('claude', NULL, 'max', ?)
                    """, arguments: [now])
            }
        }

        // Pass 1: two doomed rows in the bucket + a fresh exempt row keeping MAX(id) recent.
        try await insertSnapshot(store, polledAt: hourStart, primaryPct: 10,
                                 secondaryPct: 1, rateLimitReached: 0)
        try await insertSnapshot(store, polledAt: hourStart + 60, primaryPct: 20,
                                 secondaryPct: 2, rateLimitReached: 1)
        try await insertSnapshot(store, polledAt: now, primaryPct: 99)
        try await store.runRetentionCleanup()

        var fetched = try await rollupFacts(store)
        var facts = try XCTUnwrap(fetched)
        XCTAssertEqual(facts.snapshotCount, 2)
        XCTAssertEqual(facts.primaryMin, 10.0)
        XCTAssertEqual(facts.primaryMax, 20.0)
        XCTAssertEqual(facts.primaryLast, 20.0)
        XCTAssertEqual(facts.rateLimitReachedMax, 1)
        XCTAssertEqual(facts.planType, "max")
        XCTAssertEqual(facts.lastPolledAt, hourStart + 60)

        // Pass 2: a third row of the same hour surfaces (was the exempt row's junior — now a
        // newer exempt row exists), lands in the same bucket via merge.
        try await insertSnapshot(store, polledAt: hourStart + 120, primaryPct: 5,
                                 secondaryPct: 3, rateLimitReached: 0)
        try await insertSnapshot(store, polledAt: now + 1, primaryPct: 98)
        try await store.runRetentionCleanup()

        fetched = try await rollupFacts(store)
        facts = try XCTUnwrap(fetched)
        XCTAssertEqual(facts.snapshotCount, 3, "merge must add, not replace")
        XCTAssertEqual(facts.primaryMin, 5.0, "min must consider both runs")
        XCTAssertEqual(facts.primaryMax, 20.0, "max must survive the second run")
        XCTAssertEqual(facts.primaryLast, 5.0, "newer batch must take the _last columns")
        XCTAssertEqual(facts.rateLimitReachedMax, 1, "an hour with any hit keeps max = 1")
        XCTAssertEqual(facts.lastPolledAt, hourStart + 120)

        // Exactly one bucket row; the doomed snapshots are gone, the exempt rows remain.
        let buckets = try await count(store, "SELECT COUNT(*) FROM history_rollups")
        XCTAssertEqual(buckets, 1)
        let snapshots = try await count(store, "SELECT COUNT(*) FROM poll_snapshots")
        XCTAssertEqual(snapshots, 2)
    }

    /// The retention-exempt latest row per tool is not rolled up while exempt; once superseded
    /// and purged it lands in its own (old) bucket — the long-sleep case (§17.1).
    func testExemptRowRollsUpOnlyOnceSuperseded() async throws {
        let store = try SQLiteStore(path: dbPath)

        // A single old row: past the cutoff but MAX(id) for the tool → exempt.
        try await insertSnapshot(store, polledAt: hourStart, primaryPct: 42)
        try await store.runRetentionCleanup()

        let earlyRollup = try await rollupFacts(store)
        XCTAssertNil(earlyRollup,
                     "the exempt row must not be rolled up while it is the last known state")
        let earlySnapshots = try await count(store, "SELECT COUNT(*) FROM poll_snapshots")
        XCTAssertEqual(earlySnapshots, 1)

        // A fresh poll supersedes it → next pass purges and rolls it into its own bucket.
        try await insertSnapshot(store, polledAt: now, primaryPct: 7)
        try await store.runRetentionCleanup()

        let fetched = try await rollupFacts(store)
        let facts = try XCTUnwrap(fetched)
        XCTAssertEqual(facts.snapshotCount, 1)
        XCTAssertEqual(facts.primaryLast, 42.0)
        let snapshots = try await count(store, "SELECT COUNT(*) FROM poll_snapshots")
        XCTAssertEqual(snapshots, 1, "only the new exempt row remains")
    }

    // MARK: - session_summaries: idle-session receipts

    private func insertSession(
        _ store: SQLiteStore, id: String, lastSeenAt: Int,
        events: [(key: String, input: Int, output: Int)]
    ) async throws {
        try await store.withPool { pool in
            try pool.write { db in
                // ON CONFLICT UPDATE, not INSERT OR REPLACE — REPLACE deletes the session row
                // and the FK cascade would wipe its earlier events.
                try db.execute(sql: """
                    INSERT INTO local_sessions
                        (session_id, tool, project, model, last_seen_at)
                    VALUES (?, 'claude', '/tmp/proj', 'claude-sonnet-4-6', ?)
                    ON CONFLICT(session_id, tool) DO UPDATE SET last_seen_at = excluded.last_seen_at
                    """, arguments: [id, lastSeenAt])
                for e in events {
                    try db.execute(sql: """
                        INSERT INTO local_usage_events
                            (session_id, tool, dedup_key, recorded_at, input_tokens, output_tokens)
                        VALUES (?, 'claude', ?, ?, ?, ?)
                        """, arguments: [id, e.key, lastSeenAt, e.input, e.output])
                }
            }
        }
    }

    private func summaryFacts(_ store: SQLiteStore, id: String)
        async throws -> (eventCount: Int, input: Int, output: Int)?
    {
        try await store.withPool { pool in
            try pool.read { db in
                guard let row = try Row.fetchOne(db, sql: """
                    SELECT * FROM session_summaries WHERE session_id = ? AND tool = 'claude'
                    """, arguments: [id]) else { return nil }
                return (eventCount: row["event_count"],
                        input: row["input_tokens"],
                        output: row["output_tokens"])
            }
        }
    }

    /// A session summarized once idle >24h is re-summarized after it resumes — sums correct,
    /// still one row (the upsert is self-correcting, §17.1).
    func testResumedSessionIsReSummarizedWithoutDuplicates() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await insertSession(store, id: "s1", lastSeenAt: now - 100_000,
                                events: [("e1", 100, 10), ("e2", 200, 20)])
        try await store.runRetentionCleanup()

        var facts = try await summaryFacts(store, id: "s1")
        XCTAssertEqual(facts?.eventCount, 2)
        XCTAssertEqual(facts?.input, 300)
        XCTAssertEqual(facts?.output, 30)

        // Session resumes (new event, still idle >24h at the next pass) → re-upsert.
        try await insertSession(store, id: "s1", lastSeenAt: now - 90_000,
                                events: [("e3", 50, 5)])
        try await store.runRetentionCleanup()

        facts = try await summaryFacts(store, id: "s1")
        XCTAssertEqual(facts?.eventCount, 3, "re-summarize must include the resumed event")
        XCTAssertEqual(facts?.input, 350)
        let summaryCount = try await count(store, "SELECT COUNT(*) FROM session_summaries")
        XCTAssertEqual(summaryCount, 1, "re-upsert must not duplicate the receipt")
    }

    /// A recently-active session (idle < 24h) is not summarized yet.
    func testActiveSessionNotSummarized() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await insertSession(store, id: "fresh", lastSeenAt: now - 3600,
                                events: [("e1", 1, 1)])
        try await store.runRetentionCleanup()
        let summaries = try await count(store, "SELECT COUNT(*) FROM session_summaries")
        XCTAssertEqual(summaries, 0)
    }

    // MARK: - Raw corpus permanence (v5.18 — REV-43)

    /// A session far past the retired 30-day cutoff survives the pass, events intact.
    func testRawCorpusSurvivesCleanup() async throws {
        let store = try SQLiteStore(path: dbPath)
        let fortyDaysAgo = now - 40 * 86400
        try await insertSession(store, id: "ancient", lastSeenAt: fortyDaysAgo,
                                events: [("e1", 10, 1), ("e2", 20, 2)])
        try await store.runRetentionCleanup()

        let sessions = try await count(store,
            "SELECT COUNT(*) FROM local_sessions WHERE session_id = 'ancient'")
        XCTAssertEqual(sessions, 1, "the raw corpus is permanent — no 30d delete")
        let events = try await count(store,
            "SELECT COUNT(*) FROM local_usage_events WHERE session_id = 'ancient'")
        XCTAssertEqual(events, 2, "events must survive with their session")
        // And it still gets its summary receipt.
        let summaries = try await count(store,
            "SELECT COUNT(*) FROM session_summaries WHERE session_id = 'ancient'")
        XCTAssertEqual(summaries, 1)
    }

    // MARK: - Time-based deletes at 90 days

    func testNinetyDayDeletesSpareRecentRows() async throws {
        let store = try SQLiteStore(path: dbPath)
        let old = now - 91 * 86400
        let recent = now - 89 * 86400
        try await store.withPool { pool in
            try pool.write { db in
                for ts in [old, recent] {
                    try db.execute(sql: """
                        INSERT INTO poll_health_events
                            (tool, endpoint, timestamp, retry_after_seconds,
                             consecutive_count, base_interval_at_time)
                        VALUES ('claude', 'oauth_usage', ?, 0, 1, 60)
                        """, arguments: [ts])
                    try db.execute(sql: """
                        INSERT INTO state_transitions
                            (tool, timestamp, from_state, to_state, triggered_by)
                        VALUES ('claude', ?, 'healthy', 'elevated', 'poll')
                        """, arguments: [ts])
                    try db.execute(sql: """
                        INSERT INTO notification_events
                            (tool, event_type, fired_at, window_start)
                        VALUES ('claude', 'at_risk', ?, ?)
                        """, arguments: [ts, ts])
                }
            }
        }
        try await store.runRetentionCleanup()

        for table in ["poll_health_events", "state_transitions"] {
            let remaining = try await count(store,
                "SELECT COUNT(*) FROM \(table)")
            XCTAssertEqual(remaining, 1, "\(table): 90d cutoff must spare the recent row")
        }
        let notifRemaining = try await count(store,
            "SELECT COUNT(*) FROM notification_events")
        XCTAssertEqual(notifRemaining, 1,
                       "notification_events: 90d delete on fired_at replaces window-scoped deletion")
        let survivor = try await count(store,
            "SELECT COUNT(*) FROM notification_events WHERE fired_at = ?", [recent])
        XCTAssertEqual(survivor, 1)
    }

    // MARK: STEP_114 read

    func testHistoryRollupsReadReturnsRowsInRangeOldestFirst() async throws {
        let store = try SQLiteStore(path: dbPath)
        let base = (now - 10 * 3600) - (now - 10 * 3600) % 3600   // ten hours ago, hour-aligned: purged by the 2h cutoff
        try await insertSnapshot(store, polledAt: base + 100, primaryPct: 10, secondaryPct: 3)
        try await insertSnapshot(store, polledAt: base + 3700, primaryPct: 20, secondaryPct: 4)
        try await insertSnapshot(store, polledAt: base + 7300, primaryPct: 25, secondaryPct: 4)
        try await insertSnapshot(store, tool: "codex", polledAt: base + 100, primaryPct: 2)
        try await store.runRetentionCleanup()

        let rows = try await store.historyRollups(
            tool: .claude, since: Date(timeIntervalSince1970: TimeInterval(base)),
            until: Date(timeIntervalSince1970: TimeInterval(base + 7200)))
        XCTAssertEqual(rows.map(\.hourStart), [base, base + 3600], "third hour is past `until`")
        XCTAssertEqual(rows.map(\.primaryUsedPctLast), [10, 20])
        XCTAssertEqual(rows.map(\.secondaryUsedPctMax), [3, 4])
        XCTAssertEqual(rows[0].tool, "claude")
    }

    // MARK: - Hourly summaries per account (migration v27_rollups_per_account)

    /// The tool under test. The per-account summaries are shared code keyed by `Tool`, so each
    /// of these tests runs once for each tool, on a database of its own.
    private var tool: Tool = .codex
    private var accountA: AccountKey {
        .identified(tool: tool, userId: "user-synthetic-0001",
                    workspaceId: "workspace-synthetic-personal")
    }
    private var accountB: AccountKey {
        .identified(tool: tool, userId: "user-synthetic-0001",
                    workspaceId: "workspace-synthetic-business")
    }

    private func insertSnapshot(
        _ store: SQLiteStore, account: AccountKey?, polledAt: Int, primaryPct: Double,
        plan: String? = nil
    ) async throws {
        let key = account?.rawValue
        let tool = self.tool.rawValue
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO poll_snapshots
                        (tool, polled_at, primary_used_pct, account_key, plan_type)
                    VALUES (?, ?, ?, ?, ?)
                    """, arguments: [tool, polledAt, primaryPct, key, plan])
            }
        }
    }

    /// Makes `account` the tool's live account, with `plan` as the pointer's plan.
    private func setLive(_ store: SQLiteStore, _ account: AccountKey?, plan: String? = nil)
        async throws
    {
        let key = account?.rawValue
        let now: Int = now
        let tool = self.tool.rawValue
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO accounts (tool, email, plan_type, updated_at, account_key)
                    VALUES (?, NULL, ?, ?, ?)
                    ON CONFLICT(tool) DO UPDATE SET plan_type = excluded.plan_type,
                        account_key = excluded.account_key
                    """, arguments: [tool, plan, now, key])
            }
        }
    }

    private func toolRollups(_ store: SQLiteStore)
        async throws -> [(account: String?, count: Int, last: Double?, plan: String?)]
    {
        let hourStart: Int = hourStart
        let tool = self.tool.rawValue
        return try await store.withPool { pool in
            try pool.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT account_key, snapshot_count, primary_used_pct_last, plan_type
                    FROM history_rollups WHERE tool = ? AND hour_start = ?
                    ORDER BY IFNULL(account_key, ''), last_polled_at
                    """, arguments: [tool, hourStart]).map {
                    (account: $0["account_key"], count: $0["snapshot_count"],
                     last: $0["primary_used_pct_last"], plan: $0["plan_type"])
                }
            }
        }
    }

    func testTwoAccountsInOneHourGiveTwoRollups() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            try await setLive(store, accountB)
            try await insertSnapshot(store, account: accountA, polledAt: hourStart, primaryPct: 10)
            try await insertSnapshot(store, account: accountB, polledAt: hourStart + 60,
                                          primaryPct: 70)
            try await insertSnapshot(store, account: accountA, polledAt: hourStart + 120,
                                          primaryPct: 12)
            try await insertSnapshot(store, account: accountA, polledAt: now, primaryPct: 13)
            try await insertSnapshot(store, account: accountB, polledAt: now + 1, primaryPct: 71)
            try await store.runRetentionCleanup()

            let rows = try await toolRollups(store)
            let expected = [accountA.rawValue, accountB.rawValue].sorted()
            XCTAssertEqual(rows.map(\.account), expected)
            let a = try XCTUnwrap(rows.first { $0.account == accountA.rawValue })
            let b = try XCTUnwrap(rows.first { $0.account == accountB.rawValue })
            XCTAssertEqual(a.count, 2)
            XCTAssertEqual(a.last, 12)
            XCTAssertEqual(b.count, 1)
            XCTAssertEqual(b.last, 70)
        }
    }

    /// The hour of the first verified poll holds rows from before accounts were tracked and the
    /// account's first rows. They never merge, also across later passes.
    func testAssumedRowsStayApartWhenFirstVerifiedPollSharesTheHour() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            try await setLive(store, accountA)
            try await insertSnapshot(store, account: nil, polledAt: hourStart, primaryPct: 30)
            try await insertSnapshot(store, account: accountA, polledAt: hourStart + 60,
                                          primaryPct: 31)
            try await insertSnapshot(store, account: accountA, polledAt: now, primaryPct: 33)
            try await store.runRetentionCleanup()
            try await insertSnapshot(store, account: nil, polledAt: hourStart + 120,
                                          primaryPct: 32)
            try await store.runRetentionCleanup()

            let rows = try await toolRollups(store)
            XCTAssertEqual(rows.map(\.account), [nil, accountA.rawValue])
            XCTAssertEqual(rows[0].count, 2)
            XCTAssertEqual(rows[0].last, 32)
            XCTAssertEqual(rows[1].count, 1)
            XCTAssertEqual(rows[1].last, 31)
        }
    }

    /// The hour's plan is the plan its last poll was recorded under, not the live account's.
    func testHourKeepsPlanOfItsLastPoll() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            try await setLive(store, accountB, plan: "team")
            try await insertSnapshot(store, account: accountA, polledAt: hourStart,
                                          primaryPct: 10, plan: "plus")
            try await insertSnapshot(store, account: accountA, polledAt: hourStart + 60,
                                          primaryPct: 11, plan: "pro")
            try await insertSnapshot(store, account: accountA, polledAt: now, primaryPct: 12,
                                          plan: "pro")
            try await insertSnapshot(store, account: accountB, polledAt: now + 1, primaryPct: 1,
                                          plan: "team")
            try await store.runRetentionCleanup()

            let rows = try await toolRollups(store)
            XCTAssertEqual(rows.map(\.plan), ["pro"])
        }
    }

    /// A plan change inside one account's hour, rolled up over two passes: the hour takes the
    /// plan of its newest poll.
    func testPlanChangeInsideOneAccountHour() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            try await setLive(store, accountA, plan: "pro")
            try await insertSnapshot(store, account: accountA, polledAt: hourStart,
                                          primaryPct: 10, plan: "plus")
            try await insertSnapshot(store, account: accountA, polledAt: now, primaryPct: 12,
                                          plan: "pro")
            try await store.runRetentionCleanup()
            var rows = try await toolRollups(store)
            XCTAssertEqual(rows.map(\.plan), ["plus"])

            try await insertSnapshot(store, account: accountA, polledAt: hourStart + 60,
                                          primaryPct: 11, plan: "pro")
            try await insertSnapshot(store, account: accountA, polledAt: now + 1,
                                          primaryPct: 13, plan: "pro")
            try await store.runRetentionCleanup()
            rows = try await toolRollups(store)
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows[0].plan, "pro")
            XCTAssertEqual(rows[0].count, 2)
        }
    }

    /// Two readings of one account in the same stored second, `plus` then `team`, with another
    /// account polling before cleanup: the first pass rolls up `plus` and keeps the `team` row
    /// as the account's newest. A later pass folds `team` in at the same second; it was
    /// written after everything folded before it, so the hour ends with its plan and values.
    func testSameSecondRowFoldedInALaterPassWins() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            try await setLive(store, accountB, plan: "team")
            try await insertSnapshot(store, account: accountA, polledAt: hourStart,
                                          primaryPct: 10, plan: "plus")
            try await insertSnapshot(store, account: accountA, polledAt: hourStart,
                                          primaryPct: 11, plan: "team")
            try await insertSnapshot(store, account: accountB, polledAt: now, primaryPct: 1,
                                          plan: "team")
            try await store.runRetentionCleanup()
            var rows = try await toolRollups(store)
            XCTAssertEqual(rows.map(\.plan), ["plus"])

            try await insertSnapshot(store, account: accountA, polledAt: now + 1,
                                          primaryPct: 12, plan: "team")
            try await store.runRetentionCleanup()
            rows = try await toolRollups(store)
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows[0].plan, "team")
            XCTAssertEqual(rows[0].last, 11)
            XCTAssertEqual(rows[0].count, 2)
        }
    }

    /// Rows from before `v26` carry neither a plan nor an account: they keep the pointer's plan.
    func testRowWithNeitherPlanNorAccountTakesThePointersPlan() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            try await setLive(store, nil, plan: "pro")
            try await insertSnapshot(store, account: nil, polledAt: hourStart, primaryPct: 10)
            try await insertSnapshot(store, account: nil, polledAt: now, primaryPct: 12)
            try await store.runRetentionCleanup()
            let rows = try await toolRollups(store)
            XCTAssertEqual(rows.map(\.plan), ["pro"])
        }
    }

    func testNewestRowOfEachAccountIsKept() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            try await setLive(store, accountB)
            try await insertSnapshot(store, account: accountA, polledAt: hourStart, primaryPct: 10)
            try await insertSnapshot(store, account: accountA, polledAt: hourStart + 60,
                                          primaryPct: 11)
            try await insertSnapshot(store, account: accountB, polledAt: hourStart + 120,
                                          primaryPct: 70)
            try await store.runRetentionCleanup()

            let kept = try await count(store, """
                SELECT COUNT(*) FROM poll_snapshots WHERE tool = '\(tool.rawValue)'
                """)
            XCTAssertEqual(kept, 2, "one newest row per account survives")
            let keptA = try await count(store, """
                SELECT COUNT(*) FROM poll_snapshots WHERE account_key = ? AND primary_used_pct = 11
                """, [accountA.rawValue])
            XCTAssertEqual(keptA, 1)
            let rows = try await toolRollups(store)
            XCTAssertEqual(rows.map(\.account), [accountA.rawValue])
            XCTAssertEqual(rows.first?.last, 10)
        }
    }

    func testThreeCleanupPassesMergeOneAccountHour() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            try await setLive(store, accountA)
            for (index, pct) in [10.0, 20.0, 5.0].enumerated() {
                try await insertSnapshot(store, account: accountA,
                                              polledAt: hourStart + index * 60, primaryPct: pct)
                try await insertSnapshot(store, account: accountA, polledAt: now + index,
                                              primaryPct: 50)
                try await store.runRetentionCleanup()
            }
            let rows = try await toolRollups(store)
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows[0].count, 3)
            XCTAssertEqual(rows[0].last, 5)
        }
    }

    /// The last reading from before the update has no account. While the tool has no live
    /// account it is the exempt newest row; once an account is live it reaches its hourly
    /// summary as an old row.
    func testLastReadingBeforeUpdateIsRolledUpOnceAnAccountIsLive() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            try await insertSnapshot(store, account: nil, polledAt: hourStart, primaryPct: 42)
            try await store.runRetentionCleanup()
            var rows = try await toolRollups(store)
            XCTAssertTrue(rows.isEmpty, "still the newest reading while no account is live")

            try await setLive(store, accountA)
            try await insertSnapshot(store, account: accountA, polledAt: now, primaryPct: 7)
            try await store.runRetentionCleanup()
            rows = try await toolRollups(store)
            XCTAssertEqual(rows.map(\.account), [nil])
            XCTAssertEqual(rows.first?.last, 42)
            let left = try await count(store, "SELECT COUNT(*) FROM poll_snapshots WHERE tool = '\(tool.rawValue)'")
            XCTAssertEqual(left, 1)
        }
    }

    // MARK: - The rebuild

    private func rollupRows(_ pool: DatabasePool) throws -> [[String: String]] {
        try pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM history_rollups ORDER BY tool, hour_start
                """).map { row in
                var values: [String: String] = [:]
                for column in row.columnNames where column != "account_key" {
                    values[column] = row[column].map { "\($0)" } ?? "NULL"
                }
                return values
            }
        }
    }

    private func seedRollups(_ db: Database) throws {
        try db.execute(sql: """
            INSERT INTO history_rollups
                (tool, hour_start, snapshot_count, primary_used_pct_min, primary_used_pct_max,
                 primary_used_pct_last, monthly_currency_last, plan_type, last_polled_at)
            VALUES ('codex', 1700000000, 3, 1.5, 9.0, 4.0, 'USD', 'pro', 1700003000),
                   ('claude', 1700003600, 1, NULL, NULL, NULL, NULL, 'max', 1700003700)
            """)
    }

    func testV27CopiesRollupsUnchanged() throws {
        try SQLiteStore.createDatabaseForTesting(path: dbPath, through: "v26_account_boundary",
                                                 seed: seedRollups)
        let before = try DatabasePool(path: dbPath)
        let original = try rollupRows(before)
        try before.close()
        XCTAssertEqual(original.count, 2)

        _ = try SQLiteStore(path: dbPath)
        let after = try DatabasePool(path: dbPath)
        defer { try? after.close() }
        XCTAssertEqual(try rollupRows(after), original)
        let unowned = try after.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM history_rollups WHERE account_key IS NULL
                """)
        }
        XCTAssertEqual(unowned, 2)
        let version = try after.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'schema_version'")
        }
        XCTAssertEqual(version, "29")
    }

    /// A rebuild that fails at its last step, the unique index, after the copy, the drop and
    /// the rename, is rolled back whole: the old table and its rows are as they were, and the
    /// next launch tries again.
    func testFailedRollupRebuildKeepsOldRowsAndRetries() throws {
        try SQLiteStore.createDatabaseForTesting(path: dbPath, through: "v26_account_boundary") {
            try self.seedRollups($0)
            // An index already holding the rebuild's index name, on another table: every step
            // before the index succeeds, the index fails.
            try $0.execute(sql: "CREATE INDEX history_rollups_tool_account_hour ON settings (key)")
        }
        let pool = try DatabasePool(path: dbPath)
        let original = try rollupRows(pool)
        try pool.close()

        XCTAssertThrowsError(try SQLiteStore(path: dbPath)) { error in
            XCTAssertTrue("\(error)".contains("history_rollups_tool_account_hour"), "\(error)")
        }

        let failed = try DatabasePool(path: dbPath)
        XCTAssertEqual(try rollupRows(failed), original)
        let (hasAccountColumn, leftover, version) = try failed.read { db in
            (try db.columns(in: "history_rollups").contains { $0.name == "account_key" },
             try db.tableExists("history_rollups_new"),
             try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'schema_version'"))
        }
        XCTAssertFalse(hasAccountColumn, "the rename was rolled back")
        XCTAssertFalse(leftover, "the working table was rolled back")
        XCTAssertNotEqual(version, "27")
        try failed.write { db in
            try db.execute(sql: "DROP INDEX history_rollups_tool_account_hour")
        }
        try failed.close()

        _ = try SQLiteStore(path: dbPath)
        let retried = try DatabasePool(path: dbPath)
        defer { try? retried.close() }
        XCTAssertEqual(try rollupRows(retried), original)
        let rebuilt = try retried.read { db in
            try db.columns(in: "history_rollups").contains { $0.name == "account_key" }
        }
        XCTAssertTrue(rebuilt)
    }

    /// The hourly-summary lookups use the unique index on tool, account and hour, not `tool`
    /// alone.
    func testRollupLookupsUseTheAccountHourIndex() async throws {
        let store = try SQLiteStore(path: dbPath)
        func plan(_ sql: String, _ arguments: [DatabaseValueConvertible?]) async throws -> String {
            let values = arguments.map { $0?.databaseValue ?? .null }
            return try await store.withPool { pool in
                try pool.read { db in
                    try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql,
                                     arguments: StatementArguments(values))
                        .map { $0["detail"] as String? ?? "" }.joined(separator: " | ")
                }
            }
        }
        let point = try await plan(SQLiteStore.rollupLookupSQL, ["codex", "key-synthetic", 0])
        XCTAssertTrue(point.contains(
            "USING INDEX history_rollups_tool_account_hour (tool=? AND <expr>=? AND hour_start=?)"),
            point)

        let exact = SQLiteStore.OwnerFilter.exact(.some(nil))
        let range = try await plan(SQLiteStore.rollupRangeSQL(exact),
                                   ["codex", 0, 3_600] + exact.arguments)
        XCTAssertTrue(range.contains(
            "USING INDEX history_rollups_tool_account_hour (tool=? AND <expr>=? AND hour_start>? AND hour_start<?)"),
            range)
        let legacy = SQLiteStore.HistoryOwner(live: .unidentified, includesRowsWithNoAccount: true).filter
        let both = try await plan(SQLiteStore.rollupRangeSQL(legacy),
                                  ["codex", 0, 3_600] + legacy.arguments)
        XCTAssertTrue(both.contains("USING INDEX history_rollups_tool_account_hour (tool=? AND <expr>=?"),
                      both)
    }
}
