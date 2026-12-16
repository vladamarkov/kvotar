import XCTest
import GRDB
@testable import KvotarCore

/// The one-transaction write of a past-limit import (docs/spec/stops-and-plan-check.md, "Past limit
/// readings"): the owner, the range, the cutoff, the repeats, and a write that is whole or nothing.
/// Everything is synthetic.
final class PastLimitImportTests: XCTestCase {

    private var path: String!
    private var store: SQLiteStore!

    override func setUp() async throws {
        path = NSTemporaryDirectory().appending("kvotar-past-\(UUID().uuidString).db")
        store = try SQLiteStore(path: path)
    }

    override func tearDown() {
        store = nil
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) }
    }

    private let start = 1_780_000_000
    private let alice = AccountKey(rawValue: "codex:synthetic-alice")
    private let bob = AccountKey(rawValue: "codex:synthetic-bob")

    private func reading(_ at: Int, pct: Double = 40, reset: Int? = nil, slot: PastLimitReading.Slot = .primary,
                         limit: String = PastLimitReading.accountLimit) -> PastLimitReading {
        PastLimitReading(tool: .codex, source: .codexLog, account: nil, readAt: at,
                         limitKey: limit, slot: slot, usedPct: pct,
                         resetsAt: reset ?? at + 3_600, windowSeconds: 18_000,
                         planType: "synthetic")
    }

    private func candidate(_ reading: PastLimitReading, session: String? = nil,
                           header: AccountKey? = nil) -> SQLiteStore.PastLimitImport.Candidate {
        .init(sessionId: session, headerAccount: header, reading: reading)
    }

    @discardableResult
    private func importing(_ candidates: [SQLiteStore.PastLimitImport.Candidate],
                           expected: AccountKey? = nil, source: PastLimitReading.Source = .codexLog,
                           cleared: [String] = []) async throws
        -> SQLiteStore.PastLimitImportResult {
        try await store.importPastLimitReadings(.init(
            source: source, start: start, candidates: candidates,
            expectedLiveAccount: expected, clearedKeys: cleared))
    }

    /// Every past row, each as its column values in text, `id` first.
    private func allRows() async throws -> [[String]] {
        try await store.withPool { pool in
            try pool.read { db in
                try Row.fetchAll(db, sql: "SELECT * FROM past_limit_readings ORDER BY id")
                    .map { $0.databaseValues.map(\.description) }
            }
        }
    }

    private func poll(_ account: AccountKey?, at: Int, tool: Tool = .codex) async throws {
        try await store.writePoll(snapshot: QuotaSnapshot(
            tool: tool, primaryUsedPct: 10, primaryResetsAt: Date(timeIntervalSince1970: TimeInterval(at + 3_600)),
            primaryWindowSeconds: 18_000, secondaryUsedPct: 5,
            secondaryResetsAt: Date(timeIntervalSince1970: TimeInterval(at + 500_000)),
            rateLimitReached: false, accountKey: account),
            now: Date(timeIntervalSince1970: TimeInterval(at)))
    }

    private func storeSession(_ session: String, owner: AccountKey) async throws {
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO local_sessions (tool, session_id, last_seen_at,
                                                account_key)
                    VALUES ('codex', ?, 0, ?)
                    """, arguments: [session, owner.rawValue])
            }
        }
    }

    // MARK: Once, whole or nothing

    func testTwoAttemptsReachingTheWrite() async throws {
        let batch = [candidate(reading(start - 86_400), header: alice)]
        let first = try await importing(batch)
        let second = try await importing(batch)
        XCTAssertEqual(first, .written(rows: 1))
        XCTAssertEqual(second, .alreadyDone)
        let rowCount = try await allRows().count
        XCTAssertEqual(rowCount, 1)
        let done = try await store.readSetting(key: "past_limits_done_codex")
        XCTAssertEqual(done, String(start))
    }

    func testAFailedWriteLeavesNothing() async throws {
        try await refuseDoneMark(true)
        do {
            try await importing([candidate(reading(start - 86_400), header: alice),
                                 candidate(reading(start - 7_200), header: alice)])
            XCTFail("the write was refused")
        } catch {}
        let rows = try await allRows()
        XCTAssertTrue(rows.isEmpty)
        let done = try await store.readSetting(key: "past_limits_done_codex")
        XCTAssertNil(done)
    }

    func testARetryLeavesNoSecondCopy() async throws {
        let batch = [candidate(reading(start - 86_400), header: alice),
                     candidate(reading(start - 7_200), header: alice)]
        try await refuseDoneMark(true)
        _ = try? await importing(batch)
        try await refuseDoneMark(false)
        let result = try await importing(batch)
        XCTAssertEqual(result, .written(rows: 2))
        let rowCount = try await allRows().count
        XCTAssertEqual(rowCount, 2)
    }

    func testTheDoneImportClearsItsKeys() async throws {
        try await store.writeSetting(key: "past_limits_unreadable_codex", value: "{}")
        try await importing([], cleared: ["past_limits_unreadable_codex"])
        let kept = try await store.readSetting(key: "past_limits_unreadable_codex")
        XCTAssertNil(kept)
    }

    private func refuseDoneMark(_ refuse: Bool) async throws {
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: refuse ? """
                    CREATE TRIGGER refuse_done BEFORE INSERT ON settings
                    WHEN NEW.key = 'past_limits_done_codex'
                    BEGIN SELECT RAISE(ABORT, 'refused'); END
                    """ : "DROP TRIGGER refuse_done")
            }
        }
    }

    // MARK: Range

    func testTheRangeExcludesItsLowerEnd() async throws {
        let lower = start - 90 * 86_400
        try await importing([lower, lower + 1, start, start + 1].map {
            candidate(reading($0), header: alice)
        })
        let kept = try await store.readPastLimitReadings(tool: .codex, account: alice)
        XCTAssertEqual(kept.map(\.readAt), [lower + 1, start])
    }

    // MARK: Owners

    func testTheStoredOwnerWinsOverTheHeader() async throws {
        try await storeSession("s-1", owner: bob)
        try await importing([candidate(reading(start - 600), session: "s-1", header: alice),
                             candidate(reading(start - 500), session: "s-2", header: alice),
                             candidate(reading(start - 400), session: "s-3")])
        let bobs = try await store.readPastLimitReadings(tool: .codex, account: bob)
        let alices = try await store.readPastLimitReadings(tool: .codex, account: alice)
        let nobody = try await store.readPastLimitReadings(tool: .codex, account: nil)
        XCTAssertEqual(bobs.map(\.readAt), [start - 600])
        XCTAssertEqual(alices.map(\.readAt), [start - 500])
        XCTAssertEqual(nobody.map(\.readAt), [start - 400])
    }

    func testTheSameSampleInTwoAccounts() async throws {
        try await storeSession("s-a", owner: alice)
        try await storeSession("s-b", owner: bob)
        let same = reading(start - 600)
        try await importing([candidate(same, session: "s-a"), candidate(same, session: "s-b")])
        let rowCount = try await allRows().count
        XCTAssertEqual(rowCount, 2)
    }

    func testOnlyExactRepeatsCollapse() async throws {
        let base = reading(start - 600)
        var otherPct = base; otherPct.usedPct = 41
        var otherReset = base; otherReset.resetsAt = base.resetsAt.map { $0 + 3_600 }
        var otherSlot = base; otherSlot.slot = .secondary
        var otherLimit = base; otherLimit.limitKey = "model-synthetic"
        var otherPlan = base; otherPlan.planType = "synthetic-2"
        var otherName = base; otherName.limitName = "Synthetic model"
        var otherWidth = base; otherWidth.windowSeconds = 604_800
        let all = [base, base, otherPct, otherReset, otherSlot, otherLimit, otherPlan, otherName,
                   otherWidth, otherWidth]
        try await importing(all.map { candidate($0, session: "s-\($0.usedPct)", header: alice) })
        let rowCount = try await allRows().count
        XCTAssertEqual(rowCount, 8)
    }

    func testReversedFilesGiveTheSameRows() async throws {
        let batch = (0..<20).map { candidate(reading(start - 600 - ($0 % 5) * 60, pct: Double($0)),
                                             header: alice) }
        try await importing(batch)
        let forward = try await allRows().map { Array($0.dropFirst()) }
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: "DELETE FROM past_limit_readings")
                try db.execute(sql: "DELETE FROM settings WHERE key = 'past_limits_done_codex'")
            }
        }
        try await importing(batch.reversed())
        let backward = try await allRows().map { Array($0.dropFirst()) }
        XCTAssertEqual(forward, backward)
        let times = try await store.readPastLimitReadings(tool: .codex, account: alice)
        XCTAssertEqual(times, times.sorted())
    }

    // MARK: Cutoffs

    func testCutoffs() async throws {
        // Alice watched from start − 10 days; Bob never; the tool's first record is Alice's.
        try await poll(alice, at: start - 10 * 86_400)
        try await storeSession("s-bob", owner: bob)
        try await importing([
            candidate(reading(start - 11 * 86_400), header: alice),
            candidate(reading(start - 9 * 86_400), header: alice),
            candidate(reading(start - 9 * 86_400), session: "s-bob"),
            candidate(reading(start - 11 * 86_400)),
            candidate(reading(start - 9 * 86_400)),
        ])
        let alices = try await store.readPastLimitReadings(tool: .codex, account: alice)
        let bobs = try await store.readPastLimitReadings(tool: .codex, account: bob)
        let nobody = try await store.readPastLimitReadings(tool: .codex, account: nil)
        XCTAssertEqual(alices.map(\.readAt), [start - 11 * 86_400])
        XCTAssertEqual(bobs.map(\.readAt), [start - 9 * 86_400], "an account never polled keeps all")
        XCTAssertEqual(nobody.map(\.readAt), [start - 11 * 86_400], "no account: the tool's first")
    }

    func testAdoptedRowsCountAsTheAdoptersOwn() async throws {
        // A row from before accounts were tracked, then Alice, the first identified account,
        // adopts it.
        let start = start
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO quota_series (tool, polled_at, primary_used_pct, primary_resets_at)
                    VALUES ('codex', ?, 10, ?)
                    """, arguments: [start - 20 * 86_400, start - 20 * 86_400 + 3_600])
            }
        }
        try await poll(alice, at: start - 10 * 86_400)
        let cutoffs = try await store.pastLimitCutoffs(tool: .codex)
        XCTAssertEqual(cutoffs.cutoff(for: alice), start - 20 * 86_400)
        try await poll(bob, at: start - 5 * 86_400)
        let later = try await store.pastLimitCutoffs(tool: .codex)
        XCTAssertEqual(later.cutoff(for: bob), start - 5 * 86_400, "only the adopter")
    }

    func testEveryExactRecordCounts() async throws {
        let first = start - 30 * 86_400
        let alice = alice.rawValue, bob = bob.rawValue
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO weekly_series (tool, account_key, polled_at, slot, used_pct)
                    VALUES ('codex', ?, ?, 'secondary', 1)
                    """, arguments: [alice, first])
                try db.execute(sql: """
                    INSERT INTO reading_runs (tool, account_key, first_at, last_at, blocked,
                                              signals, limits, plans)
                    VALUES ('codex', ?, ?, ?, 0, '[]', '[]', '[]')
                    """, arguments: [bob, first + 60, first + 600])
            }
        }
        let cutoffs = try await store.pastLimitCutoffs(tool: .codex)
        XCTAssertEqual(cutoffs.cutoff(for: AccountKey(rawValue: alice)), first)
        XCTAssertEqual(cutoffs.cutoff(for: AccountKey(rawValue: bob)), first + 60)
        XCTAssertEqual(cutoffs.cutoff(for: nil), first)
    }

    /// A first poll at :47 past an hour keeps a reading from :15 of the same hour, before the
    /// cleanup rolls that poll into an hourly summary and after it. The cleanup runs on the wall
    /// clock, so the hour is a few hours ago.
    func testAnHourlyRowInTheSameHourDoesNotCount() async throws {
        let now = Int(Date().timeIntervalSince1970)
        let hour = now - now % 3_600 - 5 * 3_600
        try await poll(alice, at: hour + 47 * 60)
        // A newer poll, so the cleanup rolls the first one up rather than keeping it as latest.
        try await poll(alice, at: now - 60)
        func cutoff() async throws -> Int? {
            try await store.pastLimitCutoffs(tool: .codex).cutoff(for: alice)
        }
        let before = try await cutoff()
        XCTAssertEqual(before, hour + 47 * 60)
        try await store.runRetentionCleanup()
        let rollups = try await store.withPool { pool in
            try pool.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM history_rollups") }
        }
        XCTAssertEqual(rollups, 1, "the poll was rolled up")
        let after = try await cutoff()
        XCTAssertEqual(after, hour + 47 * 60)
        try await store.importPastLimitReadings(.init(
            source: .codexLog, start: now,
            candidates: [candidate(reading(hour + 15 * 60), header: alice)]))
        let kept = try await store.readPastLimitReadings(tool: .codex, account: alice)
        XCTAssertEqual(kept.map(\.readAt), [hour + 15 * 60])
    }

    func testAnOlderHourCountsFromItsStart() async throws {
        let hour = start - 3 * 86_400 - (start % 3_600)
        let owner = alice.rawValue
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO history_rollups (tool, hour_start, snapshot_count, last_polled_at,
                                                 account_key)
                    VALUES ('codex', ?, 1, ?, ?)
                    """, arguments: [hour, hour + 3_000, owner])
            }
        }
        try await poll(alice, at: start - 86_400)
        try await importing([candidate(reading(hour - 60), header: alice),
                             candidate(reading(hour + 60), header: alice),
                             candidate(reading(hour + 3_599), header: alice)])
        let kept = try await store.readPastLimitReadings(tool: .codex, account: alice)
        XCTAssertEqual(kept.map(\.readAt), [hour - 60], "the older hour is left out whole")
    }

    func testCombinedCutoff() {
        XCTAssertNil(SQLiteStore.combinedCutoff(exact: nil, hourly: nil))
        XCTAssertEqual(SQLiteStore.combinedCutoff(exact: 7_200 + 2_820, hourly: 7_200), 10_020)
        XCTAssertEqual(SQLiteStore.combinedCutoff(exact: 7_200 + 2_820, hourly: 3_600), 3_600)
        XCTAssertEqual(SQLiteStore.combinedCutoff(exact: nil, hourly: 3_600), 3_600)
        XCTAssertEqual(SQLiteStore.combinedCutoff(exact: 99, hourly: nil), 99)
    }

    // MARK: Watched time

    func testWatchedNinetyDaysImportsNothing() async throws {
        try await poll(alice, at: start - 100 * 86_400)
        try await storeSession("s-1", owner: alice)
        try await importing((1..<90).map {
            candidate(reading(start - $0 * 86_400), session: "s-1")
        })
        let rowCount = try await allRows().count
        XCTAssertEqual(rowCount, 0)
        let skipped = try await store.pastLimitSessionsWatchedBefore(
            tool: .codex, lowerBound: start - 90 * 86_400)
        XCTAssertEqual(skipped, ["s-1"])
    }

    func testOnlyAStoredOwnerSkipsAFile() async throws {
        try await poll(alice, at: start - 100 * 86_400)
        try await poll(bob, at: start - 86_400)
        try await storeSession("s-alice", owner: alice)
        try await storeSession("s-bob", owner: bob)
        let skipped = try await store.pastLimitSessionsWatchedBefore(
            tool: .codex, lowerBound: start - 90 * 86_400)
        // Bob was first watched yesterday, and a session with no stored owner is not listed, even
        // when its header would name Alice.
        XCTAssertEqual(skipped, ["s-alice"])
    }

    func testAnAccountNeverPolledIsFound() async throws {
        try await poll(alice, at: start - 100 * 86_400)
        let carol = AccountKey(rawValue: "codex:synthetic-carol")
        try await importing([candidate(reading(start - 600), session: "s-c", header: carol)])
        let kept = try await store.readPastLimitReadings(tool: .codex, account: carol)
        XCTAssertEqual(kept.map(\.readAt), [start - 600])
    }

    // MARK: Nothing else changes

    func testOnlyThePastTableAndSettingsChange() async throws {
        try await poll(alice, at: start - 86_400)
        let before = try await snapshotOfEveryOtherTable()
        try await importing([candidate(reading(start - 2 * 86_400, pct: 100), header: alice)])
        let after = try await snapshotOfEveryOtherTable()
        XCTAssertEqual(before.keys.sorted(), after.keys.sorted())
        for (table, rows) in before { XCTAssertEqual(after[table], rows, table) }
        let rowCount = try await allRows().count
        XCTAssertEqual(rowCount, 1)
    }

    func testAPastRunOutMakesNoHardBlock() async throws {
        try await poll(alice, at: start - 86_400)
        let runsBefore = try await store.readReadingRuns(tool: .codex, account: alice)
        try await importing([candidate(reading(start - 2 * 86_400, pct: 100), header: alice),
                             candidate(reading(start - 2 * 86_400 + 60, pct: 105), header: alice)])
        let runsAfter = try await store.readReadingRuns(tool: .codex, account: alice)
        XCTAssertEqual(runsAfter, runsBefore)
        let events = try await store.withPool { pool in
            try pool.read { db in
                (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM quota_limit_events") ?? 0)
                    + (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM notification_events") ?? 0)
            }
        }
        XCTAssertEqual(events, 0)
    }

    private func snapshotOfEveryOtherTable() async throws -> [String: [[String]]] {
        try await store.withPool { pool in
            try pool.read { db in
                let tables = try String.fetchAll(db, sql: """
                    SELECT name FROM sqlite_master WHERE type = 'table'
                      AND name NOT IN ('past_limit_readings', 'settings', 'settings_changes',
                                       'sqlite_sequence')
                    """)
                var result: [String: [[String]]] = [:]
                for table in tables {
                    result[table] = try Row.fetchAll(db, sql: "SELECT * FROM \"\(table)\"")
                        .map { $0.databaseValues.map(\.description) }
                }
                return result
            }
        }
    }

    // MARK: A source that belongs to an account

    func testAnOwnerChangeWritesNothing() async throws {
        let claudeAlice = AccountKey(rawValue: "claude:synthetic-alice")
        let claudeBob = AccountKey(rawValue: "claude:synthetic-bob")
        try await poll(claudeBob, at: start - 86_400, tool: .claude)
        var sample = reading(start - 2 * 86_400)
        sample.tool = .claude; sample.source = .claudeApp
        let result = try await importing([candidate(sample, header: claudeAlice)],
                                         expected: claudeAlice, source: .claudeApp)
        XCTAssertEqual(result, .ownerChanged)
        let rowCount = try await allRows().count
        XCTAssertEqual(rowCount, 0)
        let done = try await store.readSetting(key: "past_limits_done_claude")
        XCTAssertNil(done)

        let written = try await importing([candidate(sample, header: claudeBob)],
                                          expected: claudeBob, source: .claudeApp)
        XCTAssertEqual(written, .written(rows: 1))
    }
}
