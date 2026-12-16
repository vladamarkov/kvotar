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
                           unreadable: Set<String> = [],
                           isCancelled: @escaping @Sendable () -> Bool = { false }) async throws
        -> SQLiteStore.PastLimitImportResult {
        try await store.importPastLimitReadings(.init(
            source: source, start: start, candidates: candidates,
            expectedLiveAccount: expected, unreadableSessions: unreadable),
            isCancelled: isCancelled)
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

    /// The attempts are cleared the way other settings are: an audit row records it.
    func testTheDoneImportClearsItsKeys() async throws {
        try await store.writeSetting(key: "past_limits_unreadable_codex", value: "{}")
        try await importing([])
        let kept = try await store.readSetting(key: "past_limits_unreadable_codex")
        XCTAssertNil(kept)
        let audit = try await store.withPool { pool in
            try pool.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT old_value, new_value FROM settings_changes
                    WHERE key = 'past_limits_unreadable_codex' ORDER BY rowid
                    """).map { [$0[0] as String? ?? "nil", $0[1] as String? ?? "nil"] }
            }
        }
        XCTAssertEqual(audit, [["nil", "{}"], ["{}", "nil"]])
    }

    /// With no attempts stored, finishing does not add a key.
    func testADoneImportWithNoAttemptsAddsNoKey() async throws {
        try await importing([])
        let rows = try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: """
                    SELECT COUNT(*) FROM settings WHERE key = 'past_limits_unreadable_codex'
                    """)
            }
        }
        XCTAssertEqual(rows, 0)
    }

    // MARK: Attempts and cancellation

    private func attempts() async throws -> String? {
        try await store.readSetting(key: "past_limits_unreadable_codex")
    }

    /// A file met unreadable is counted inside the import's own transaction: twice it returns for
    /// another try with the count stored; the third time it is left out and the import finishes.
    func testAnUnreadableFileIsCountedInTheSameTransaction() async throws {
        let batch = [candidate(reading(start - 600), header: alice)]
        let first = try await importing(batch, unreadable: ["s-locked"])
        XCTAssertEqual(first, .tryAgain)
        let one = try await attempts()
        XCTAssertEqual(one, #"{"s-locked":1}"#)
        let rowsAfterFirst = try await allRows().count
        XCTAssertEqual(rowsAfterFirst, 0)
        let second = try await importing(batch, unreadable: ["s-locked"])
        XCTAssertEqual(second, .tryAgain)
        let third = try await importing(batch, unreadable: ["s-locked"])
        XCTAssertEqual(third, .written(rows: 1))
        let cleared = try await attempts()
        XCTAssertNil(cleared)
    }

    /// The third meeting's write is refused: the count stays at two, because it is saved only
    /// with an outcome that returns for another try.
    func testARefusedThirdWriteKeepsTheCount() async throws {
        let batch = [candidate(reading(start - 600), header: alice)]
        _ = try await importing(batch, unreadable: ["s-locked"])
        _ = try await importing(batch, unreadable: ["s-locked"])
        try await refuseDoneMark(true)
        let refused = try? await importing(batch, unreadable: ["s-locked"])
        XCTAssertNil(refused)
        let kept = try await attempts()
        XCTAssertEqual(kept, #"{"s-locked":2}"#)
        try await refuseDoneMark(false)
        let next = try await importing(batch, unreadable: ["s-locked"])
        XCTAssertEqual(next, .written(rows: 1))
    }

    /// Cancelled on entry, or just before either outcome is committed: nothing is written, not
    /// the rows, not the done mark, not an attempt.
    func testACancelWritesNothingAtEitherPoint() async throws {
        let batch = [candidate(reading(start - 600), header: alice)]
        let onEntry = try await importing(batch, isCancelled: { true })
        XCTAssertEqual(onEntry, .cancelled)
        final class Calls: @unchecked Sendable {
            private let lock = NSLock(); private var count = 0
            func next() -> Int { lock.withLock { count += 1; return count } }
            var total: Int { lock.withLock { count } }
        }
        // One row: on entry, before and after the sort, and the last check before commit.
        let calls = Calls()
        let beforeCommit = try await importing(batch, isCancelled: { calls.next() > 3 })
        XCTAssertEqual(beforeCommit, .cancelled)
        XCTAssertEqual(calls.total, 4, "cancelled at the last check, after the rows were written")
        let retryCalls = Calls()
        let beforeRetry = try await importing(batch, unreadable: ["s-locked"],
                                              isCancelled: { retryCalls.next() > 1 })
        XCTAssertEqual(beforeRetry, .cancelled)
        let rows = try await allRows().count
        XCTAssertEqual(rows, 0)
        let done = try await store.readSetting(key: "past_limits_done_codex")
        XCTAssertNil(done)
        let counted = try await attempts()
        XCTAssertNil(counted)
    }

    /// A large import checks for a quit as it goes — every thousand candidates and rows, and
    /// around the sort — not only on entry and before commit, so a quit is seen within the
    /// quit's two seconds; one seen part way writes nothing.
    func testALargeImportChecksForAQuitAsItGoes() async throws {
        final class Calls: @unchecked Sendable {
            private let lock = NSLock(); private var count = 0
            func next() -> Int { lock.withLock { count += 1; return count } }
            var total: Int { lock.withLock { count } }
        }
        let batch = (0..<5_000).map { candidate(reading(start - 600 - $0 * 60), header: alice) }
        let partWay = Calls()
        let cancelled = try await importing(batch, isCancelled: { partWay.next() >= 3 })
        XCTAssertEqual(cancelled, .cancelled, "seen at the third check, among the candidates")
        XCTAssertEqual(partWay.total, 3, "and nothing checked after it")
        let rows = try await allRows().count
        XCTAssertEqual(rows, 0)

        let counted = Calls()
        let written = try await importing(batch, isCancelled: { _ = counted.next(); return false })
        XCTAssertEqual(written, .written(rows: 5_000))
        // On entry, at candidates 1000…4000, around the sort, at rows 1000…4000, before commit.
        XCTAssertEqual(counted.total, 12)
    }

    /// The start is stored once and kept for every later call; once done there is none.
    func testTheStartIsStoredOnce() async throws {
        let first = try await store.pastLimitStart(source: .codexLog, now: start)
        let later = try await store.pastLimitStart(source: .codexLog, now: start + 9_999)
        XCTAssertEqual(first, start)
        XCTAssertEqual(later, start)
        try await importing([])
        let done = try await store.pastLimitStart(source: .codexLog, now: start + 9_999)
        XCTAssertNil(done)
    }

    /// A failed write of the import logs a fixed kind at ERROR, never the database's own text.
    func testAFailedWriteLogsAFixedKind() async throws {
        let basename = "past-limit-\(UUID().uuidString.prefix(8))"
        Logger.useLogFile(basename: basename)
        defer {
            Logger.useLogFile(basename: ProductIdentity.logBasename)
            try? FileManager.default.removeItem(at: Logger.logFileURL(basename: basename))
        }
        let marker = "PAST-LIMIT-MARKER-\(UUID().uuidString.prefix(6))"
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    CREATE TRIGGER refuse_all BEFORE INSERT ON settings
                    BEGIN SELECT RAISE(ABORT, '\(marker)'); END
                    """)
            }
        }
        _ = try? await store.pastLimitStart(source: .codexLog, now: start)
        _ = try? await importing([candidate(reading(start - 600), header: alice)])
        _ = try? await importing([], unreadable: ["s-locked"])
        let url = Logger.logFileURL(basename: basename)
        let sentinel = "past-limit-probe-\(UUID().uuidString)"
        Logger.error(sentinel, component: .sqliteStore)
        var log = ""
        for _ in 0..<100 {
            log = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            if log.contains(sentinel) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(log.contains("Past limit import write failed"))
        XCTAssertTrue(log.contains("Past limit start write failed"))
        XCTAssertFalse(log.contains(marker), "the database's own text reached the log")
        XCTAssertFalse(log.contains("INSERT"), "SQL reached the log")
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

    /// A poll from before accounts were tracked, with no reset, leaves only a snapshot; the
    /// cleanup rolls it into an hour with no owner. The first identified account, proven later in
    /// that hour, adopts it.
    private func legacyPoll(at: Int) async throws {
        try await store.writePoll(snapshot: QuotaSnapshot(
            tool: .codex, primaryUsedPct: 10, primaryResetsAt: nil, primaryWindowSeconds: 18_000,
            secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: false,
            accountKey: nil), now: Date(timeIntervalSince1970: TimeInterval(at)))
    }

    /// One legacy poll at :05, Alice proven at :47: her cutoff and the tool's are :05, before
    /// the cleanup and after it, so a reading at :30 stays out and one at :02 gets in.
    func testALegacyHourWithOnePollUsesItsTime() async throws {
        let now = Int(Date().timeIntervalSince1970)
        let hour = now - now % 3_600 - 5 * 3_600
        try await legacyPoll(at: hour + 5 * 60)
        try await poll(alice, at: hour + 47 * 60)
        try await poll(alice, at: now - 60)
        let before = try await store.pastLimitCutoffs(tool: .codex)
        XCTAssertEqual(before.cutoff(for: alice), hour + 5 * 60)
        XCTAssertEqual(before.cutoff(for: nil), hour + 5 * 60)
        try await store.runRetentionCleanup()
        let legacyRollup = try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: """
                    SELECT snapshot_count FROM history_rollups WHERE account_key IS NULL
                    """)
            }
        }
        XCTAssertEqual(legacyRollup, 1, "the legacy poll was rolled up")
        let after = try await store.pastLimitCutoffs(tool: .codex)
        XCTAssertEqual(after.cutoff(for: alice), hour + 5 * 60)
        XCTAssertEqual(after.cutoff(for: nil), hour + 5 * 60)
        try await store.importPastLimitReadings(.init(
            source: .codexLog, start: now,
            candidates: [candidate(reading(hour + 2 * 60), header: alice),
                         candidate(reading(hour + 30 * 60), header: alice),
                         candidate(reading(hour + 30 * 60))]))
        let alices = try await store.readPastLimitReadings(tool: .codex, account: alice)
        XCTAssertEqual(alices.map(\.readAt), [hour + 2 * 60])
        let nobody = try await store.readPastLimitReadings(tool: .codex, account: nil)
        XCTAssertTrue(nobody.isEmpty)
    }

    /// Two legacy polls in one hour: once rolled up, the earlier one's time is not known, so the
    /// whole hour is left out.
    func testALegacyHourWithMorePollsIsLeftOutWhole() async throws {
        let now = Int(Date().timeIntervalSince1970)
        let hour = now - now % 3_600 - 5 * 3_600
        try await legacyPoll(at: hour + 5 * 60)
        try await legacyPoll(at: hour + 20 * 60)
        try await poll(alice, at: hour + 47 * 60)
        try await poll(alice, at: now - 60)
        let before = try await store.pastLimitCutoffs(tool: .codex)
        XCTAssertEqual(before.cutoff(for: alice), hour + 5 * 60)
        XCTAssertEqual(before.cutoff(for: nil), hour + 5 * 60)
        try await store.runRetentionCleanup()
        let after = try await store.pastLimitCutoffs(tool: .codex)
        XCTAssertEqual(after.cutoff(for: alice), hour)
        XCTAssertEqual(after.cutoff(for: nil), hour)
        try await store.importPastLimitReadings(.init(
            source: .codexLog, start: now,
            candidates: [candidate(reading(hour - 60), header: alice),
                         candidate(reading(hour + 2 * 60), header: alice),
                         candidate(reading(hour + 30 * 60), header: alice)]))
        let alices = try await store.readPastLimitReadings(tool: .codex, account: alice)
        XCTAssertEqual(alices.map(\.readAt), [hour - 60])
    }

    /// A snapshot alone sets the cutoff (no series, run or sighting row).
    func testASnapshotAloneSetsTheCutoff() async throws {
        let at = start - 4 * 86_400
        let owner = alice.rawValue
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO poll_snapshots (tool, polled_at, account_key, rate_limit_reached)
                    VALUES ('codex', ?, ?, 0)
                    """, arguments: [at, owner])
            }
        }
        let cutoffs = try await store.pastLimitCutoffs(tool: .codex)
        XCTAssertEqual(cutoffs.cutoff(for: alice), at)
        XCTAssertEqual(cutoffs.cutoff(for: nil), at)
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
