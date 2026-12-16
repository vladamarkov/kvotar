import XCTest
import GRDB
@testable import KvotarCore

/// The account boundary in storage (decision record 0006, migration `v26_account_boundary`).
/// Account keys are digests of made-up ids.
final class SQLiteStoreAccountsTests: XCTestCase {

    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    /// The tool under test. Most tests run once for each tool, since the account boundary is
    /// shared code keyed by `Tool`; setting it gives that tool a database of its own.
    private var tool: Tool = .codex {
        didSet { store = try? SQLiteStore(path: dbPath + ".\(tool.rawValue)") }
    }
    private var personal: AccountKey {
        .identified(tool: tool, userId: "user-synthetic-0001",
                    workspaceId: "workspace-synthetic-personal")
    }
    private var business: AccountKey {
        .identified(tool: tool, userId: "user-synthetic-0001",
                    workspaceId: "workspace-synthetic-business")
    }

    private var dbPath: String!
    private var store: SQLiteStore!

    override func setUpWithError() throws {
        dbPath = NSTemporaryDirectory().appending("kvotar-accounts-\(UUID().uuidString).db")
        store = try SQLiteStore(path: dbPath)
    }

    override func tearDown() {
        store = nil
        for tool in ["", ".claude", ".codex"] {
            for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + tool + s) }
        }
    }

    private func snapshot(_ account: AccountKey?, used: Double = 10, email: String? = nil,
                          plan: String? = nil, tool: Tool? = nil,
                          limits: [AdditionalRateLimit] = []) -> QuotaSnapshot {
        QuotaSnapshot(
            tool: tool ?? self.tool, primaryUsedPct: used,
            primaryResetsAt: base.addingTimeInterval(18_000), primaryWindowSeconds: 18_000,
            secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: false,
            additionalRateLimits: limits, email: email, planType: plan, accountKey: account)
    }

    private func count(_ sql: String) async throws -> Int {
        try await store.withPool { pool in try pool.read { db in try Int.fetchOne(db, sql: sql) ?? -1 } }
    }

    private func switchEvents() async throws -> [(old: String?, new: String?, account: String?)] {
        try await store.withPool { pool in
            try pool.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT old_value, new_value, account_key FROM discontinuity_events
                    WHERE event_type = 'account_switched' ORDER BY id
                    """).map { ($0["old_value"], $0["new_value"], $0["account_key"]) }
            }
        }
    }

    // MARK: The migration

    /// A database written by the previous version keeps every row, and the new columns are NULL.
    func testV26KeepsOldRowsAndAddsNullColumns() throws {
        let path = NSTemporaryDirectory().appending("kvotar-v26-\(UUID().uuidString).db")
        defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }

        var migrator = DatabaseMigrator()
        SQLiteStore.registerMigrations(&migrator)
        let pool = try DatabasePool(path: path)
        try migrator.migrate(pool, upTo: "v25_model_limit_series")
        try pool.write { db in
            try db.execute(sql: """
                INSERT INTO accounts (tool, email, plan_type, updated_at)
                VALUES ('codex', 'name@example.com', 'prolite', 1700000000)
                """)
            try db.execute(sql: """
                INSERT INTO poll_snapshots (tool, polled_at, primary_used_pct)
                VALUES ('codex', 1700000000, 41.0)
                """)
            try db.execute(sql: """
                INSERT INTO quota_series (tool, polled_at, primary_used_pct, primary_resets_at)
                VALUES ('codex', 1700000000, 41.0, 1700018000)
                """)
        }

        try migrator.migrate(pool)

        try pool.read { db in
            XCTAssertEqual(try String.fetchOne(
                db, sql: "SELECT value FROM settings WHERE key = 'schema_version'"), "33")
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM known_accounts"), 0)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM poll_snapshots"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM quota_series"), 1)
            let account = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM accounts"))
            XCTAssertEqual(account["email"] as String?, "name@example.com")
            XCTAssertNil(account["account_key"] as String?)
            for table in SQLiteStore.accountKeyedTables {
                XCTAssertTrue(try db.columns(in: table).contains { $0.name == "account_key" },
                              "\(table) has no account_key")
            }
            XCTAssertEqual(try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM poll_snapshots WHERE account_key IS NULL AND plan_type IS NULL
                """), 1)
            XCTAssertEqual(try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM quota_series WHERE account_key IS NULL"), 1)
        }
    }

    /// No raw id reaches the new storage: the marker is the digest and the table has no column
    /// for an id or a workspace name.
    func testAccountStorageHoldsNoRawId() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            try await store.writePoll(snapshot: snapshot(personal, email: "name@example.com"), now: base)
            let expected = personal.rawValue
            try await store.withPool { pool in
                try pool.read { db in
                    let columns = try db.columns(in: "known_accounts").map(\.name)
                    XCTAssertEqual(Set(columns), [
                        "tool", "account_key", "kind", "email", "plan_type", "first_seen_at",
                        "last_seen_at", "adopted_history_before", "baseline_pending",
                    ])
                    let dump = try Row.fetchAll(db, sql: """
                        SELECT account_key FROM known_accounts
                        UNION ALL SELECT account_key FROM accounts
                        UNION ALL SELECT account_key FROM poll_snapshots
                        UNION ALL SELECT account_key FROM quota_series
                        """).compactMap { $0["account_key"] as String? }
                    XCTAssertFalse(dump.isEmpty)
                    for value in dump {
                        XCTAssertEqual(value, expected)
                        XCTAssertFalse(value.contains("user-synthetic"))
                        XCTAssertFalse(value.contains("workspace-synthetic"))
                    }
                }
            }
        }
    }

    // MARK: First proof and switch

    func testFirstProvenAccountIsNotASwitch() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let write = try await store.writePoll(
                snapshot: snapshot(personal, email: "name@example.com", plan: "prolite"), now: base)

            XCTAssertEqual(write.change, .firstProof)
            XCTAssertNil(write.previousAccount)
            let events = try await switchEvents()
            XCTAssertTrue(events.isEmpty)
            let live = try await store.liveAccountKey(tool: tool)
            XCTAssertEqual(live, personal)

            let again = try await store.writePoll(snapshot: snapshot(personal), now: base.addingTimeInterval(60))
            XCTAssertEqual(again.change, .none)
            let stillNone = try await switchEvents()
            XCTAssertTrue(stillNone.isEmpty)
        }
    }

    /// The live pointer, the account's row, its first reading and the event are one transaction:
    /// a failure writes none of them, and the retry gives exactly one event.
    func testSwitchAccountAndFirstReadingWrittenTogether() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            try await store.writePoll(snapshot: snapshot(personal, used: 9, plan: "prolite"), now: base)

            // The last statement of the write fails.
            try await store.withPool { pool in
                try pool.write { db in
                    try db.execute(sql: """
                        CREATE TRIGGER fail_series BEFORE INSERT ON quota_series
                        BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END
                        """)
                }
            }
            do {
                try await store.writePoll(snapshot: snapshot(business, used: 0, plan: "team"),
                                          now: base.addingTimeInterval(60))
                XCTFail("expected the write to fail")
            } catch {}

            var live = try await store.liveAccountKey(tool: tool)
            XCTAssertEqual(live, personal, "the previous account stays live")
            var events = try await switchEvents()
            XCTAssertTrue(events.isEmpty)
            var readings = try await count("SELECT COUNT(*) FROM poll_snapshots")
            XCTAssertEqual(readings, 1)
            var known = try await count("SELECT COUNT(*) FROM known_accounts")
            XCTAssertEqual(known, 1)

            // The retry.
            try await store.withPool { pool in
                try pool.write { db in try db.execute(sql: "DROP TRIGGER fail_series") }
            }
            let write = try await store.writePoll(snapshot: snapshot(business, used: 0, plan: "team"),
                                                  now: base.addingTimeInterval(120))

            XCTAssertEqual(write.change, .switched)
            XCTAssertEqual(write.previousAccount, personal)
            live = try await store.liveAccountKey(tool: tool)
            XCTAssertEqual(live, business)
            events = try await switchEvents()
            XCTAssertEqual(events.count, 1)
            XCTAssertEqual(events.first?.old, personal.rawValue)
            XCTAssertEqual(events.first?.new, business.rawValue)
            XCTAssertEqual(events.first?.account, business.rawValue)
            readings = try await count("SELECT COUNT(*) FROM poll_snapshots")
            XCTAssertEqual(readings, 2)
            known = try await count("SELECT COUNT(*) FROM known_accounts")
            XCTAssertEqual(known, 2)
        }
    }

    func testSwitchThereAndBackGivesTwoEvents() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            try await store.writePoll(snapshot: snapshot(personal), now: base)
            try await store.writePoll(snapshot: snapshot(business), now: base.addingTimeInterval(60))
            try await store.writePoll(snapshot: snapshot(business), now: base.addingTimeInterval(120))
            try await store.writePoll(snapshot: snapshot(personal), now: base.addingTimeInterval(180))

            let events = try await switchEvents()
            XCTAssertEqual(events.map(\.new), [business.rawValue, personal.rawValue])
            let known = try await store.knownAccounts(tool: tool)
            XCTAssertEqual(known.map(\.key), [personal, business])
            XCTAssertEqual(known.first?.lastSeenAt, base.addingTimeInterval(180))
        }
    }

    // MARK: No borrowed label

    func testSwitchMovesPointerWhenEmailAndPlanAreMissing() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            try await store.writePoll(
                snapshot: snapshot(personal, email: "name@example.com", plan: "prolite"), now: base)
            try await store.writePoll(snapshot: snapshot(business), now: base.addingTimeInterval(60))

            let live = try await store.liveAccountKey(tool: tool)
            XCTAssertEqual(live, business)
            try await store.withPool { pool in
                try pool.read { db in
                    let row = try XCTUnwrap(try Row.fetchOne(
                        db, sql: "SELECT email, plan_type FROM accounts WHERE tool = '\(tool.rawValue)'"))
                    XCTAssertNil(row["email"] as String?, "the previous account's email is not kept")
                    XCTAssertNil(row["plan_type"] as String?)
                }
            }
            let known = try await store.knownAccounts(tool: tool)
            XCTAssertNil(known.last?.email)
            XCTAssertEqual(known.first?.email, "name@example.com", "and the previous account keeps its own")
        }
    }

    func testRestoredReadingCarriesItsOwnPlanAndEmail() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            try await store.writePoll(
                snapshot: snapshot(personal, used: 9, email: "name@example.com", plan: "prolite"),
                now: base)
            try await store.writePoll(snapshot: snapshot(business, used: 0, plan: "team"),
                                      now: base.addingTimeInterval(60))

            let mine = try await store.readLatestPollSnapshot(tool: tool, account: personal)
            XCTAssertEqual(mine?.snapshot.primaryUsedPct, 9)
            XCTAssertEqual(mine?.snapshot.planType, "prolite")
            XCTAssertEqual(mine?.snapshot.email, "name@example.com")
            XCTAssertEqual(mine?.snapshot.accountKey, personal)

            let theirs = try await store.readLatestPollSnapshot(tool: tool, account: business)
            XCTAssertEqual(theirs?.snapshot.primaryUsedPct, 0)
            XCTAssertEqual(theirs?.snapshot.planType, "team")
            XCTAssertNil(theirs?.snapshot.email, "no email was reported for it, so none is shown")
        }
    }

    // MARK: Exact-owner reads

    /// A relaunch between switches: restore and the forecast seed read the live account only.
    func testRestoreAndSeedReadOnlyTheLiveAccount() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            // A row from before accounts were tracked.
            try await store.writePoll(snapshot: snapshot(nil, used: 77), now: base)
            try await store.writePoll(snapshot: snapshot(personal, used: 9), now: base.addingTimeInterval(60))
            try await store.writePoll(snapshot: snapshot(business, used: 1), now: base.addingTimeInterval(120))
            try await store.writePoll(snapshot: snapshot(personal, used: 11), now: base.addingTimeInterval(180))

            let live = try await store.liveAccountKey(tool: tool)
            XCTAssertEqual(live, personal)
            let restored = try await store.readLatestPollSnapshot(tool: tool, account: live)
            XCTAssertEqual(restored?.snapshot.primaryUsedPct, 11)

            let seed = try await store.readForecastSeedSamples(
                tool: tool, since: base.addingTimeInterval(-1), account: personal)
            XCTAssertEqual(seed.map(\.usedPct), [9, 11])
            let other = try await store.readForecastSeedSamples(
                tool: tool, since: base.addingTimeInterval(-1), account: business)
            XCTAssertEqual(other.map(\.usedPct), [1])
        }
    }

    func testExactOwnerReadsNeverReturnNullRows() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            try await store.writePoll(snapshot: snapshot(nil, used: 77), now: base)

            let named = try await store.readLatestPollSnapshot(tool: tool, account: personal)
            XCTAssertNil(named, "a row with no account belongs to no named account")
            let seed = try await store.readForecastSeedSamples(
                tool: tool, since: base.addingTimeInterval(-1), account: personal)
            XCTAssertTrue(seed.isEmpty)

            // And the rows with no account are still read as such (the history from before accounts).
            let unnamed = try await store.readLatestPollSnapshot(tool: tool)
            XCTAssertEqual(unnamed?.snapshot.primaryUsedPct, 77)
        }
    }

    /// A snapshot that names no account leaves the live pointer alone.
    func testUnnamedSnapshotDoesNotMoveThePointer() async throws {
        try await store.writePoll(snapshot: snapshot(personal), now: base)
        let write = try await store.writePoll(
            snapshot: snapshot(nil, email: "name@example.com"), now: base.addingTimeInterval(60))
        XCTAssertEqual(write.change, .none)
        let live = try await store.liveAccountKey(tool: .codex)
        XCTAssertEqual(live, personal)

        try await store.writePoll(snapshot: snapshot(nil, tool: .claude), now: base)
        let claude = try await store.liveAccountKey(tool: .claude)
        XCTAssertNil(claude)
    }

    // MARK: Adoption mark

    func testOnlyOneAdopterPerToolAndNeverUnidentified() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            // History from before accounts were tracked.
            try await store.writePoll(snapshot: snapshot(nil, used: 50), now: base)

            try await store.writePoll(snapshot: snapshot(.unidentified), now: base.addingTimeInterval(60))
            try await store.writePoll(snapshot: snapshot(personal), now: base.addingTimeInterval(120))
            try await store.writePoll(snapshot: snapshot(business), now: base.addingTimeInterval(180))
            try await store.writePoll(snapshot: snapshot(personal), now: base.addingTimeInterval(240))

            let known = try await store.knownAccounts(tool: tool)
            let adopters = known.filter { $0.adoptedHistoryBefore != nil }
            XCTAssertEqual(adopters.map(\.key), [personal])
            XCTAssertEqual(adopters.first?.adoptedHistoryBefore, base.addingTimeInterval(120),
                           "the mark is the moment of first proof and does not move")
        }
    }

    /// The first identified account is the identified row written first, the unidentified mode
    /// never, whether or not anything was adopted. The order of writing decides, not the clock:
    /// a later account stored with an earlier time (a clock set back) is not first, nor is one
    /// stored in the same second; the first stays the first after A → B → A.
    func testFirstIdentifiedAccountIsTheIdentifiedRowWrittenFirst() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            func first(_ account: AccountKey) async throws -> Bool {
                try await store.isFirstIdentifiedAccount(tool: tool, account: account)
            }
            var isFirst = try await first(personal)
            XCTAssertFalse(isFirst, "no account yet")
            try await store.writePoll(snapshot: snapshot(.unidentified), now: base)
            isFirst = try await first(.unidentified)
            XCTAssertFalse(isFirst)
            try await store.writePoll(snapshot: snapshot(personal), now: base.addingTimeInterval(600))
            // The clock was set back: Business is stored later with an earlier time.
            try await store.writePoll(snapshot: snapshot(business), now: base.addingTimeInterval(60))
            try await store.writePoll(snapshot: snapshot(personal), now: base.addingTimeInterval(120))
            let known = try await store.knownAccounts(tool: tool)
            XCTAssertTrue(known.allSatisfy { $0.adoptedHistoryBefore == nil }, "nothing adopted")
            XCTAssertLessThan(try XCTUnwrap(known.first { $0.key == business }).firstSeenAt,
                              try XCTUnwrap(known.first { $0.key == personal }).firstSeenAt)
            isFirst = try await first(personal)
            XCTAssertTrue(isFirst, "written first, though its time is later")
            isFirst = try await first(business)
            XCTAssertFalse(isFirst)

            // A third account in the same second as Personal is not first either.
            let other = AccountKey.identified(tool: tool, userId: "user-synthetic-0002",
                                              workspaceId: "workspace-synthetic-other")
            try await store.writePoll(snapshot: snapshot(other), now: base.addingTimeInterval(600))
            isFirst = try await first(other)
            XCTAssertFalse(isFirst)
            isFirst = try await first(personal)
            XCTAssertTrue(isFirst, "still first after A → B → A and later accounts")
        }
    }

    func testNoAdoptionWithoutOlderHistory() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            try await store.writePoll(snapshot: snapshot(personal), now: base)
            let known = try await store.knownAccounts(tool: tool)
            XCTAssertNil(known.first?.adoptedHistoryBefore)
        }
    }

    private func insertHourlySummary(account: AccountKey? = nil) async throws {
        let hour = Int(base.timeIntervalSince1970) - 7_200
        let key = account?.rawValue
        let tool = self.tool.rawValue
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO history_rollups
                        (tool, hour_start, snapshot_count, last_polled_at, account_key)
                    VALUES (?, ?, 1, ?, ?)
                    """, arguments: [tool, hour, hour, key])
            }
        }
    }

    /// Hourly summaries alone are older history, and the first named account shows them.
    func testHourlySummariesAloneAreAdopted() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            try await insertHourlySummary()
            try await store.writePoll(snapshot: snapshot(personal), now: base)
            let known = try await store.knownAccounts(tool: tool)
            XCTAssertNotNil(known.first?.adoptedHistoryBefore)
        }
    }

    /// The hourly summaries of the "no sign-in file" mode carry that mode's key. That history is
    /// never merged into a named account, so they are not adopted.
    func testSummariesOfTheNoSignInFileModeAreNotAdopted() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            try await store.writePoll(snapshot: snapshot(.unidentified), now: base)
            try await insertHourlySummary(account: .unidentified)
            try await store.writePoll(snapshot: snapshot(personal), now: base.addingTimeInterval(60))

            let known = try await store.knownAccounts(tool: tool)
            XCTAssertTrue(known.allSatisfy { $0.adoptedHistoryBefore == nil })
        }
    }

    // MARK: A write never replaces another account's row

    private func seriesRows() async throws -> [(account: String?, used: Double)] {
        try await store.withPool { pool in
            try pool.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT account_key, primary_used_pct FROM quota_series ORDER BY polled_at
                    """).map { ($0["account_key"], $0["primary_used_pct"]) }
            }
        }
    }

    func testTwoOwnersInOneSecondFirstRowSurvives() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let spark = AdditionalRateLimit(
                id: "codex_bengalfox", name: "Spark", usedPercent: 4,
                resetsAt: base.addingTimeInterval(9_000), primaryWindowSeconds: 18_000)
            let sparkLater = AdditionalRateLimit(
                id: "codex_bengalfox", name: "Spark", usedPercent: 60,
                resetsAt: base.addingTimeInterval(9_000), primaryWindowSeconds: 18_000)

            try await store.writePoll(snapshot: snapshot(personal, used: 9, limits: [spark]), now: base)
            try await store.writePoll(snapshot: snapshot(business, used: 1, limits: [sparkLater]), now: base)

            let rows = try await seriesRows()
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?.account, personal.rawValue)
            XCTAssertEqual(rows.first?.used, 9, "the first account's sample is untouched")

            let expected = personal.rawValue
            try await store.withPool { pool in
                try pool.read { db in
                    let model = try Row.fetchAll(
                        db, sql: "SELECT account_key, used_pct FROM model_limit_series")
                    XCTAssertEqual(model.count, 1)
                    XCTAssertEqual(model.first?["account_key"] as String?, expected)
                    XCTAssertEqual(model.first?["used_pct"] as Double?, 4)
                }
            }
            // The second reading is still stored, and the switch happened.
            let readings = try await count("SELECT COUNT(*) FROM poll_snapshots")
            XCTAssertEqual(readings, 2)
            let live = try await store.liveAccountKey(tool: tool)
            XCTAssertEqual(live, business)
        }
    }

    func testSameOwnerSameSecondReplaces() async throws {
        try await store.writePoll(snapshot: snapshot(personal, used: 9), now: base)
        try await store.writePoll(snapshot: snapshot(personal, used: 12), now: base)
        let rows = try await seriesRows()
        XCTAssertEqual(rows.map(\.used), [12])

        // Rows with no account behave as they always did.
        try await store.writePoll(snapshot: snapshot(nil, used: 30, tool: .claude), now: base)
        try await store.writePoll(snapshot: snapshot(nil, used: 31, tool: .claude), now: base)
        let claude = try await store.withPool { pool in
            try pool.read { db in
                try Double.fetchAll(
                    db, sql: "SELECT primary_used_pct FROM quota_series WHERE tool = 'claude'")
            }
        }
        XCTAssertEqual(claude, [31])
    }

    // MARK: The window an estimate is made over is one account's

    /// Two accounts with the same reset time. The newest series point, the window's rows and
    /// the last active window are each account's own when an owner is given.
    func testSeriesReadsForAnEstimateAreOneAccounts() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let base = Date(timeIntervalSince1970: 1_800_000_000)
            let reset = base.addingTimeInterval(3_600)
            func reading(_ account: AccountKey, used: Double) -> QuotaSnapshot {
                QuotaSnapshot(tool: tool, primaryUsedPct: used, primaryResetsAt: reset,
                              primaryWindowSeconds: 18_000, secondaryUsedPct: nil,
                              secondaryResetsAt: nil, rateLimitReached: false, accountKey: account)
            }
            let a = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                          workspaceId: "00000000-0000-4000-8000-0000000000a1")
            let b = AccountKey.identified(tool: tool, userId: "user-synthetic-0002",
                                          workspaceId: "00000000-0000-4000-8000-0000000000a1")
            try await store.writePoll(snapshot: reading(a, used: 10), now: base)
            try await store.writePoll(snapshot: reading(a, used: 20), now: base.addingTimeInterval(60))
            try await store.writePoll(snapshot: reading(b, used: 70), now: base.addingTimeInterval(120))

            let latestA = try await store.latestQuotaSeriesPoint(tool: tool, owner: .some(a))
            XCTAssertEqual(latestA?.usedPct, 20)
            let latestAny = try await store.latestQuotaSeriesPoint(tool: tool)
            XCTAssertEqual(latestAny?.usedPct, 70)

            let windowA = try await store.quotaSeries(tool: tool, resetsAtNear: reset,
                                                      owner: .some(a))
            XCTAssertEqual(windowA.map(\.usedPct), [10, 20])
            let windowB = try await store.quotaSeries(tool: tool, resetsAtNear: reset,
                                                      owner: .some(b))
            XCTAssertEqual(windowB.map(\.usedPct), [70])
            let unowned = try await store.quotaSeries(tool: tool, resetsAtNear: reset,
                                                      owner: .some(nil))
            XCTAssertTrue(unowned.isEmpty)

            let after = reset.addingTimeInterval(600)
            let lastA = try await store.lastActiveWindow(tool: tool, now: after, owner: .some(a))
            XCTAssertEqual(lastA?.end, reset)
            let c = AccountKey.identified(tool: tool, userId: "user-synthetic-0003",
                                          workspaceId: "00000000-0000-4000-8000-0000000000a1")
            let lastC = try await store.lastActiveWindow(tool: tool, now: after, owner: .some(c))
            XCTAssertNil(lastC, "an account with no readings has no last window")
        }
    }

    /// The popover's "last window ended at" line reads only the live account's window. Account B
    /// polled after A's window ended; A's previous window is still A's own.
    func testPreviousWindowOutcomeReadsOnlyTheLiveAccount() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let base = Date(timeIntervalSince1970: 1_800_000_000)
            let ended = base.addingTimeInterval(3_600)
            func reading(_ account: AccountKey, used: Double, reset: Date) -> QuotaSnapshot {
                QuotaSnapshot(tool: tool, primaryUsedPct: used, primaryResetsAt: reset,
                              primaryWindowSeconds: 18_000, secondaryUsedPct: nil,
                              secondaryResetsAt: nil, rateLimitReached: false, accountKey: account)
            }
            let a = personal, b = business
            try await store.writePoll(snapshot: reading(a, used: 40, reset: ended), now: base)
            try await store.writePoll(snapshot: reading(b, used: 100, reset: ended.addingTimeInterval(600)),
                                      now: base.addingTimeInterval(60))
            let now = ended.addingTimeInterval(1_200)

            let outcomeA = try await store.previousWindowOutcome(tool: tool, before: nil, now: now,
                                                                 owner: .some(a))
            XCTAssertEqual(outcomeA?.highWaterPct, 40)
            XCTAssertEqual(outcomeA?.resetsAt, ended)
            XCTAssertNil(outcomeA?.hitLimitAt)

            let c = AccountKey.identified(tool: tool, userId: "user-synthetic-0003",
                                          workspaceId: "workspace-synthetic-personal")
            let outcomeC = try await store.previousWindowOutcome(tool: tool, before: nil, now: now,
                                                                 owner: .some(c))
            XCTAssertNil(outcomeC, "an account with no readings has no previous window")
        }
    }

    // MARK: Exact-owner reads

    /// Every History reader given an owner returns that account's rows only: never the rows that
    /// name no account, never another account's. Left out, it reads every row as before.
    func testHistoryReadersGivenAnOwnerReturnOnlyItsRows() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let base = Int(self.base.timeIntervalSince1970)
            let owners: [(key: String?, pct: Double)] = [
                (nil, 10), (personal.rawValue, 20), (business.rawValue, 30),
            ]
            try await store.withPool { pool in
                try pool.write { db in
                    for (index, owner) in owners.enumerated() {
                        let at = base + index * 60
                        try db.execute(sql: """
                            INSERT INTO quota_series
                                (tool, polled_at, primary_used_pct, primary_resets_at,
                                 secondary_used_pct, secondary_resets_at, account_key)
                            VALUES ('\(tool.rawValue)', ?, ?, ?, ?, ?, ?)
                            """, arguments: [at, owner.pct, base + 18_000, owner.pct,
                                             base + 604_800, owner.key])
                        try db.execute(sql: """
                            INSERT INTO model_limit_series
                                (tool, polled_at, limit_key, window_slot, used_pct, resets_at,
                                 account_key)
                            VALUES ('\(tool.rawValue)', ?, 'model-synthetic', 'primary', ?, ?, ?)
                            """, arguments: [at, owner.pct, base + 18_000, owner.key])
                        try db.execute(sql: """
                            INSERT INTO state_transitions
                                (tool, timestamp, from_state, to_state, triggered_by,
                                 utilization_pct, account_key)
                            VALUES ('\(tool.rawValue)', ?, 'on_track', 'at_risk', 'poll', ?, ?)
                            """, arguments: [at, owner.pct, owner.key])
                        try db.execute(sql: """
                            INSERT INTO notification_events
                                (tool, event_type, fired_at, window_start, account_key)
                            VALUES ('\(tool.rawValue)', 'over_quota', ?, ?, ?)
                            """, arguments: [at, at, owner.key])
                        if let key = owner.key {
                            // A run always names its account.
                            try db.execute(sql: """
                                INSERT INTO reading_runs
                                    (tool, account_key, first_at, last_at, blocked, signals,
                                     limits, plans)
                                VALUES ('\(tool.rawValue)', ?, ?, ?, 1, '[]', '[]', '[]')
                                """, arguments: [key, at, at])
                        }
                        try db.execute(sql: """
                            INSERT INTO quota_limit_events
                                (tool, timestamp, utilization_pct, window_type, source_file,
                                 plan_type, account_key)
                            VALUES ('\(tool.rawValue)', ?, ?, 'five_hour', 'synthetic', 'pro', ?)
                            """, arguments: [at, owner.pct, owner.key])
                        try db.execute(sql: """
                            INSERT INTO history_rollups
                                (tool, hour_start, snapshot_count, primary_used_pct_last,
                                 last_polled_at, account_key)
                            VALUES ('\(tool.rawValue)', ?, 1, ?, ?, ?)
                            """, arguments: [base + index * 3_600, owner.pct,
                                             base + index * 3_600, owner.key])
                    }
                }
            }
            let since = self.base.addingTimeInterval(-60)
            let until = self.base.addingTimeInterval(86_400)

            for (key, pct) in [(Optional(personal), 20.0), (Optional(business), 30.0), (nil, 10.0)] {
                let owner: AccountKey?? = .some(key)
                let secondary = try await store.quotaSeriesSecondaryRange(
                    tool: tool, since: since, until: until, owner: owner)
                XCTAssertEqual(secondary.map(\.usedPct), [pct])
                let models = try await store.modelLimitSeriesRange(
                    tool: tool, since: since, until: until, owner: owner)
                XCTAssertEqual(models.map(\.usedPct), [pct])
                let critical = try await store.criticalStateEntries(
                    tool: tool, since: since, until: until, owner: owner)
                XCTAssertEqual(critical.map(\.utilizationPct), [pct])
                let hits = try await store.limitHits(tool: tool, since: since, until: until,
                                                     owner: owner)
                XCTAssertEqual(hits.count, 1)
                let runs = try await store.stopRecordRuns(tool: tool, since: since, owner: owner)
                XCTAssertEqual(runs.map { $0.map(\.accountKey) }, key.map { [[$0.rawValue]] } ?? [])
                let firstRun = try await store.firstRunAt(tool: tool, owner: owner)
                XCTAssertEqual(firstRun, key == nil ? nil
                               : self.base.addingTimeInterval(pct == 20 ? 60 : 120))
                let ceilings = try await store.readQuotaLimitUtilizations(
                    tool: tool, windowType: .fiveHour, planType: "pro", owner: owner)
                XCTAssertEqual(ceilings, [pct])
                let rollups = try await store.historyRollups(tool: tool, since: since, until: until,
                                                             owner: owner)
                XCTAssertEqual(rollups.map(\.primaryUsedPctLast), [pct])
            }
            let watchingB = try await store.watchingSince(tool: tool, owner: .some(business))
            XCTAssertEqual(watchingB, self.base.addingTimeInterval(7_200))
            let allRuns = try await store.stopRecordRuns(tool: tool, since: since)
            XCTAssertEqual(allRuns.count, 2, "left out, every account's runs, one list each")
            let watchingAll = try await store.watchingSince(tool: tool)
            XCTAssertEqual(watchingAll, self.base)
            let all = try await store.modelLimitSeriesRange(tool: tool, since: since, until: until)
            XCTAssertEqual(all.count, 3, "left out, every row is read")
        }
    }
    // MARK: The update carries the notification state once

    /// The plain per-tool notification keys as an install from before accounts were tracked
    /// left them: a block, a nearly-spent warning and a weekly step already sent, and a pre-reset
    /// mark. One unrelated key beside them.
    private func writePlainNotificationState(_ store: SQLiteStore, tool: Tool) async throws {
        let t = tool.rawValue
        try await store.writeSetting(key: "block_episode.\(t)", value: "secondary|1800300000")
        try await store.writeSetting(key: "nearly_spent.\(t).secondary", value: "1800400000")
        try await store.writeSetting(key: "ladder.\(t).secondary", value: "half|1800400000")
        try await store.writeSetting(key: "prereset_seen.\(t)", value: "1800018000|18000")
        try await store.writeSetting(key: "last_open_snapshot_\(t)", value: "{}")
    }

    private func ownState(_ store: SQLiteStore, tool: Tool,
                          _ account: AccountKey) async throws -> [String: String] {
        var values: [String: String] = [:]
        for key in NotificationEngine.accountSettingsKeys(for: tool) {
            let own = AccountKey.settingsKey(key, account: account)
            if let value = try await store.readSetting(key: own) { values[key] = value }
        }
        return values
    }

    /// The first identified account takes over what the plain keys say was already sent; the
    /// unidentified account before it and a second account after it start clean. The plain keys
    /// are left as they are, and nothing else is carried.
    func testFirstIdentifiedAccountInheritsThePlainNotificationState() async throws {
        for tool in Tool.allCases {
            let path = NSTemporaryDirectory().appending("kvotar-carry-\(UUID().uuidString).db")
            defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }
            let store = try SQLiteStore(path: path)
            let first = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                              workspaceId: "workspace-synthetic-personal")
            let second = AccountKey.identified(tool: tool, userId: "user-synthetic-0002",
                                               workspaceId: "workspace-synthetic-personal")
            try await writePlainNotificationState(store, tool: tool)

            try await store.writePoll(snapshot: snapshot(.unidentified, tool: tool), now: base)
            var unidentified = try await ownState(store, tool: tool, .unidentified)
            XCTAssertTrue(unidentified.isEmpty, "\(tool): \(unidentified)")

            try await store.writePoll(snapshot: snapshot(first, tool: tool),
                                      now: base.addingTimeInterval(60))
            let inherited = try await ownState(store, tool: tool, first)
            XCTAssertEqual(inherited, [
                "block_episode.\(tool.rawValue)": "secondary|1800300000",
                "nearly_spent.\(tool.rawValue).secondary": "1800400000",
                "ladder.\(tool.rawValue).secondary": "half|1800400000",
                "prereset_seen.\(tool.rawValue)": "1800018000|18000",
            ], "\(tool)")
            let look = try await store.readSetting(
                key: "last_open_snapshot_\(tool.rawValue).\(first.rawValue)")
            XCTAssertNil(look, "\(tool): only notification state is carried")
            let plain = try await store.readSetting(key: "block_episode.\(tool.rawValue)")
            XCTAssertEqual(plain, "secondary|1800300000", "\(tool): the plain key stays")

            try await store.writePoll(snapshot: snapshot(second, tool: tool),
                                      now: base.addingTimeInterval(120))
            let fresh = try await ownState(store, tool: tool, second)
            XCTAssertTrue(fresh.isEmpty, "\(tool): a second account starts clean: \(fresh)")
            unidentified = try await ownState(store, tool: tool, .unidentified)
            XCTAssertTrue(unidentified.isEmpty, "\(tool)")
        }
    }

    /// A "resets soon" notice sent in the current window before accounts were tracked left only
    /// an unowned event row, no plain mark: the first identified account gets the window's mark,
    /// so the notice is not sent again. A notice of an earlier window marks nothing.
    func testPreResetSentBeforeTheUpdateMarksTheWindowForTheFirstAccount() async throws {
        for tool in Tool.allCases {
            let path = NSTemporaryDirectory().appending("kvotar-carry-\(UUID().uuidString).db")
            defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }
            let store = try SQLiteStore(path: path)
            let first = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                              workspaceId: "workspace-synthetic-personal")
            let reading = snapshot(first, tool: tool)
            let window = Int(base.timeIntervalSince1970)   // resets in 18 000 s, 18 000 s wide
            try await store.writeNotificationEvent(
                tool: tool, eventType: .windowResetPre, firedAt: window - 18_000,
                windowStart: window - 18_000, copyVariant: nil)

            try await store.writePoll(snapshot: reading, now: base)
            let earlier = try await ownState(store, tool: tool, first)
            XCTAssertTrue(earlier.isEmpty, "\(tool): another window's notice marks nothing")

            let fresh = try SQLiteStore(path: path + ".2")
            defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + ".2" + s) } }
            try await fresh.writeNotificationEvent(
                tool: tool, eventType: .windowResetPre, firedAt: window + 16_500,
                windowStart: window + 1, copyVariant: nil)
            try await fresh.writePoll(snapshot: reading, now: base)
            let marked = try await ownState(fresh, tool: tool, first)
            XCTAssertEqual(marked, ["prereset_seen.\(tool.rawValue)": "\(window + 18_000)|18000"],
                           "\(tool)")
        }
    }

    /// The carry happens once. After a relaunch the first account's own state, changed since,
    /// is not replaced by the plain keys again, also when they changed too.
    func testRelaunchDoesNotCarryTwice() async throws {
        for tool in Tool.allCases {
            let path = NSTemporaryDirectory().appending("kvotar-carry-\(UUID().uuidString).db")
            defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }
            let key = BlockEpisode.settingsKey(for: tool)
            let first = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                              workspaceId: "workspace-synthetic-personal")
            var store: SQLiteStore? = try SQLiteStore(path: path)
            try await writePlainNotificationState(store!, tool: tool)
            try await store!.writePoll(snapshot: snapshot(first, tool: tool), now: base)
            try await store!.writeSetting(key: AccountKey.settingsKey(key, account: first),
                                          value: nil)
            store = nil

            let reopened = try SQLiteStore(path: path)
            try await reopened.writeSetting(key: key, value: "primary|1800500000")
            try await reopened.writePoll(snapshot: snapshot(first, tool: tool),
                                         now: base.addingTimeInterval(60))
            let own = try await reopened.readSetting(key: AccountKey.settingsKey(key, account: first))
            XCTAssertNil(own, "\(tool): the account's own value stands")
            let changes = try await reopened.withPool { pool in
                try pool.read { db in
                    try Int.fetchOne(db, sql: """
                        SELECT COUNT(*) FROM settings_changes WHERE key = ? AND old_value IS NULL
                        """, arguments: [AccountKey.settingsKey(key, account: first)]) ?? 0
                }
            }
            XCTAssertEqual(changes, 1, "\(tool): carried once")
        }
    }

    /// A first account that already has a value of its own keeps it: the carry never
    /// replaces one.
    func testCarryNeverReplacesTheAccountsOwnValue() async throws {
        let key = BlockEpisode.settingsKey(for: .claude)
        let first = AccountKey.identified(tool: .claude, userId: "user-synthetic-0001",
                                          workspaceId: "workspace-synthetic-personal")
        try await writePlainNotificationState(store, tool: .claude)
        try await store.writeSetting(key: AccountKey.settingsKey(key, account: first),
                                     value: "primary|1800600000")
        try await store.writePoll(snapshot: snapshot(first, tool: .claude), now: base)
        let own = try await store.readSetting(key: AccountKey.settingsKey(key, account: first))
        XCTAssertEqual(own, "primary|1800600000")
    }
    // MARK: Claude-only data follows the account

    private func claudeKey(_ user: String) -> AccountKey {
        .identified(tool: .claude, userId: user, workspaceId: "org-synthetic-one")
    }

    /// Claude's monthly spend limit (the Enterprise layout) and the rate read from it are each
    /// account's own: the restored limit, and the samples the hourly rate is computed from.
    func testClaudeMonthlyLimitAndItsRateAreTheAccountsOwn() async throws {
        let a = claudeKey("user-synthetic-0001"), b = claudeKey("user-synthetic-0002")
        let cycle = base.addingTimeInterval(20 * 86_400)
        func monthly(_ account: AccountKey?, used: Double, at: TimeInterval) async throws {
            let snapshot = QuotaSnapshot(
                tool: .claude, primaryUsedPct: nil, primaryResetsAt: nil,
                secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: false,
                monthlyLimit: MonthlyLimit(limitAmount: 50_000, usedAmount: used,
                                           remainingPercent: Int(100 - used / 500),
                                           resetsAt: cycle,
                                           unit: .money(currency: "USD", exponent: 2)),
                planType: "enterprise", accountKey: account)
            try await store.writePoll(snapshot: snapshot, now: base.addingTimeInterval(at))
        }
        try await monthly(nil, used: 9_000, at: 0)
        try await monthly(a, used: 1_000, at: 60)
        try await monthly(a, used: 1_300, at: 120)
        try await monthly(b, used: 30_000, at: 180)
        try await monthly(b, used: 30_500, at: 240)

        let restoredA = try await store.readLatestPollSnapshot(tool: .claude, account: a)
        XCTAssertEqual(restoredA?.snapshot.monthlyLimit?.usedAmount, 1_300)
        let restoredB = try await store.readLatestPollSnapshot(tool: .claude, account: b)
        XCTAssertEqual(restoredB?.snapshot.monthlyLimit?.usedAmount, 30_500)

        let since = base.addingTimeInterval(-1)
        let samplesA = try await store.readMonthlyUsedSamples(tool: .claude, since: since,
                                                              owner: .some(a))
        XCTAssertEqual(samplesA.map(\.usedAmount), [1_000, 1_300])
        let samplesB = try await store.readMonthlyUsedSamples(tool: .claude, since: since,
                                                              owner: .some(b))
        XCTAssertEqual(samplesB.map(\.usedAmount), [30_000, 30_500])
        let old = try await store.readMonthlyUsedSamples(tool: .claude, since: since,
                                                         owner: .some(nil))
        XCTAssertEqual(old.map(\.usedAmount), [9_000], "and the rows from before stay apart")
    }

    /// Claude's weekly scoped limits (one per model) are stored under the reading's account and
    /// read back per account: the exact read for one account, and History's read, where the
    /// first account also shows the rows from before accounts were tracked and a later one
    /// shows only its own.
    func testClaudeScopedWeeklyLimitsAreTheAccountsOwn() async throws {
        let a = claudeKey("user-synthetic-0001"), b = claudeKey("user-synthetic-0002")
        let week = base.addingTimeInterval(5 * 86_400)
        func reading(_ account: AccountKey?, opus: Double, at: TimeInterval) async throws {
            let scoped = AdditionalRateLimit(id: "model-synthetic-opus", name: "Opus",
                                             usedPercent: opus, resetsAt: week,
                                             primaryWindowSeconds: 7 * 86_400)
            try await store.writePoll(
                snapshot: snapshot(account, used: 10, tool: .claude, limits: [scoped]),
                now: base.addingTimeInterval(at))
        }
        try await reading(nil, opus: 5, at: 0)
        try await reading(a, opus: 20, at: 60)
        let since = base.addingTimeInterval(-1), until = base.addingTimeInterval(3_600)

        var history = try await store.historyOwner(tool: .claude)
        XCTAssertEqual(history.live, a)
        var shown = try await store.modelLimitSeriesRange(tool: .claude, since: since,
                                                          until: until, history: history)
        XCTAssertEqual(shown.map(\.usedPct), [5, 20], "the first account shows the older rows")
        XCTAssertEqual(shown.map(\.windowSeconds), [7 * 86_400, 7 * 86_400])

        try await reading(b, opus: 70, at: 120)
        history = try await store.historyOwner(tool: .claude)
        XCTAssertEqual(history.live, b)
        shown = try await store.modelLimitSeriesRange(tool: .claude, since: since, until: until,
                                                      history: history)
        XCTAssertEqual(shown.map(\.usedPct), [70], "a later account shows only its own")
        let exactA = try await store.modelLimitSeriesRange(tool: .claude, since: since,
                                                           until: until, owner: .some(a))
        XCTAssertEqual(exactA.map(\.usedPct), [20])
    }
}
