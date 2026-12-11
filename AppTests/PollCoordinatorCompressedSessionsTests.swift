import XCTest
@testable import KvotarCore
import ClaudeAdapter
import CodexAdapter
import KvotarUI

/// Compressed Codex sessions (`.jsonl.zst`) at the coordinator: the one-time catch-up in the
/// launch backfill, the one-time repairs that delete only on a whole read, and the owner pass
/// that runs once more on upgrade. Everything is synthetic: a database and session folders in a
/// temporary folder, archives made by `ZstdTestFrame`.
@MainActor
final class PollCoordinatorCompressedSessionsTests: XCTestCase {

    // MARK: Doubles

    private actor ScriptedAdapter: AccountAdapter {
        private var script: [QuotaSnapshot] = []
        func enqueue(_ snapshot: QuotaSnapshot) { script.append(snapshot) }
        func fetchQuotaSnapshot() async throws -> QuotaSnapshot {
            guard !script.isEmpty else { throw AccountAdapterError.setupRequired }
            return script.removeFirst()
        }
        var health: AdapterHealth { get async { .healthy } }
        func credentialChanged() async -> Bool { false }
        var claudeAppConnection: ClaudeAppConnection? { nil }
        func connectClaudeApp() async {}
    }

    private final class SilentPresenter: NotificationPresenter, @unchecked Sendable {
        func present(_ decision: NotificationDecision) async {}
    }

    // MARK: Fixture

    private var directory: URL!
    private var store: SQLiteStore!
    private var codex: ScriptedAdapter!
    private var viewModel: AppViewModel!
    private var coordinator: PollCoordinator!

    private let user = "user-synthetic-0001"
    private let personalWorkspace = "00000000-0000-4000-8000-0000000000a1"
    private let businessWorkspace = "00000000-0000-4000-8000-0000000000b2"
    private var personal: AccountKey {
        .identified(tool: .codex, userId: user, workspaceId: personalWorkspace)
    }
    private var business: AccountKey {
        .identified(tool: .codex, userId: user, workspaceId: businessWorkspace)
    }

    private var sessions: URL { directory.appendingPathComponent("sessions") }
    private var archived: URL { directory.appendingPathComponent("archived_sessions") }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-zst-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)
        store = try SQLiteStore(path: directory.appendingPathComponent("kvotar.sqlite").path)
        codex = ScriptedAdapter()
        viewModel = AppViewModel()
        coordinator = makeCoordinator()
    }

    override func tearDown() async throws {
        await SyntheticDatabaseTeardown.finish(coordinator: coordinator, store: store,
                                               directory: directory)
        coordinator = nil
        store = nil
    }

    private func makeCoordinator(lineLimit: Int = JSONLBackfillReader.codexLineLimit)
        -> PollCoordinator {
        PollCoordinator(
            viewModel: viewModel, store: store, notificationPresenter: SilentPresenter(),
            claude: ScriptedAdapter(), codex: codex, codexRPC: CodexRPCClient(),
            claudeLocal: ClaudeLocalAdapter(root: directory.appendingPathComponent("claude")),
            codexLocal: CodexLocalAdapter(
                roots: [sessions, archived],
                metadataReader: CodexSQLiteMetadataReader(
                    statePath: directory.appendingPathComponent("state.sqlite"),
                    goalsPath: directory.appendingPathComponent("goals.sqlite")),
                backfillLineLimit: lineLimit))
    }

    // MARK: Session text

    private func header(workspace: String? = nil, forked: Bool = false) -> String {
        let tag = workspace.map {
            #","creator_user_id":"\#(user)","creator_account_id":"\#($0)""#
        } ?? ""
        let fork = forked ? #","forked_from_id":"01900000-0000-7000-8000-0000000000f0""# : ""
        return #"{"timestamp":"2026-07-01T10:00:00.000Z","type":"session_meta","payload":{"originator":"codex_cli_rs","source":"cli"\#(tag)\#(fork)}}"# + "\n"
    }

    /// A token line at `at` (seconds after 10:00:00) whose own turn is `last` tokens; its
    /// stored key is `session_<timestamp>_<last>`.
    private func token(at seconds: Int, cumulative: Int, last: Int = 10, pad: Int = 0) -> String {
        let padding = pad > 0 ? #","pad":"\#(String(repeating: "p", count: pad))""# : ""
        return #"{"timestamp":"\#(stamp(seconds))","type":"event_msg","payload":{"type":"token_count"\#(padding),"info":{"total_token_usage":{"input_tokens":\#(cumulative),"cached_input_tokens":0,"output_tokens":0,"reasoning_output_tokens":0,"total_tokens":\#(cumulative)},"last_token_usage":{"input_tokens":\#(last),"cached_input_tokens":0,"output_tokens":0,"reasoning_output_tokens":0,"total_tokens":\#(last)}}}}"# + "\n"
    }

    private func stamp(_ seconds: Int) -> String {
        String(format: "2026-07-01T10:%02d:%02d.000Z", seconds / 60, seconds % 60)
    }

    /// About 140 KB of lines that carry no tokens: pushes what follows into a later block.
    private var filler: String {
        String(repeating: #"{"type":"response_item","payload":{"type":"reasoning","summary":[]},"pad":"\#(String(repeating: "f", count: 900))"}"# + "\n",
               count: 150)
    }

    @discardableResult
    private func archive(_ name: String, _ text: String, in folder: URL? = nil,
                         cutBy cut: Int = 0, modified: Date? = nil) throws -> URL {
        let url = (folder ?? sessions).appendingPathComponent("\(name).jsonl.zst")
        let frame = ZstdTestFrame.make(text)
        try frame.prefix(frame.count - cut).write(to: url)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified],
                                                  ofItemAtPath: url.path)
        }
        return url
    }

    /// A stored row of `session` for the token line at `seconds`.
    private func storedRow(_ session: String, at seconds: Int, last: Int = 10,
                           account: AccountKey? = nil, recordedAt: Date? = nil) async throws {
        let at = recordedAt ?? ISO8601DateFormatter().date(from: String(stamp(seconds).prefix(19)) + "Z")!
        var event = TokenEvent(
            tool: .codex, sessionId: session, project: "/synthetic", model: "gpt-synthetic",
            surfaceBucket: "CLI", slug: nil, startedAt: at, inputTokens: last, outputTokens: 0,
            cacheCreationTokens: 0, cacheReadTokens: 0, recordedAt: at,
            dedupKey: "\(session)_\(stamp(seconds))_\(last)", legacyDedupKey: nil,
            originator: "codex_cli_rs")
        event.accountKey = account
        try await store.writeTokenEvents([event])
    }

    private func keys(_ session: String) async throws -> Set<String> {
        try await store.withPool { pool in
            try pool.read { db in
                Set(try String.fetchAll(db, sql: """
                    SELECT dedup_key FROM local_usage_events WHERE session_id = ? AND tool = 'codex'
                    """, arguments: [session]))
            }
        }
    }

    private func sessionExists(_ session: String) async throws -> Bool {
        try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: """
                    SELECT COUNT(*) FROM local_sessions WHERE session_id = ? AND tool = 'codex'
                    """, arguments: [session]) ?? 0 > 0
            }
        }
    }

    private func refuseTokenInserts(_ refuse: Bool) async throws {
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: refuse ? """
                    CREATE TRIGGER refuse_tokens BEFORE INSERT ON local_usage_events
                    BEGIN SELECT RAISE(ABORT, 'refused'); END
                    """ : "DROP TRIGGER refuse_tokens")
            }
        }
    }

    private func setting(_ key: String) async throws -> String? {
        try await store.readSetting(key: key)
    }

    private let doneKey = "jsonl_zst_catchup_done_codex"
    private let cutoffKey = "jsonl_zst_catchup_cutoff_codex"
    private let watermarkKey = "jsonl_backfill_watermark_codex"

    private func setWatermark(_ date: Date) async throws {
        try await store.writeSetting(key: watermarkKey,
                                     value: String(Int(date.timeIntervalSince1970)))
    }

    // MARK: The catch-up

    /// An archive older than the routine watermark is read once by the catch-up; the done key
    /// is written. A failed write keeps the key unset and the next launch recovers the rows;
    /// once done, a later launch reads no old archive.
    func testCatchUpReadsOldArchivesOnceAndRetriesAfterAFailedWrite() async throws {
        let now = Date()
        try await setWatermark(now.addingTimeInterval(-86_400))
        try archive("rollout-old", header() + token(at: 60, cumulative: 10),
                    modified: now.addingTimeInterval(-20 * 86_400))

        try await refuseTokenInserts(true)
        await coordinator.runBackfill(tool: .codex)
        var done = try await setting(doneKey)
        XCTAssertNil(done, "a failed write leaves the catch-up to run again")
        var stored = try await keys("rollout-old")
        XCTAssertTrue(stored.isEmpty)

        try await refuseTokenInserts(false)
        await coordinator.runBackfill(tool: .codex)
        done = try await setting(doneKey)
        XCTAssertNotNil(done)
        stored = try await keys("rollout-old")
        XCTAssertEqual(stored, ["rollout-old_\(stamp(60))_10"], "recovered on the next launch")

        // Done: the old archive is not read again (its row, removed, does not come back).
        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: "DELETE FROM local_usage_events") }
        }
        await coordinator.runBackfill(tool: .codex)
        stored = try await keys("rollout-old")
        XCTAssertTrue(stored.isEmpty, "no catch-up read once it is done")
    }

    /// A retry covers the first attempt's range even after the watermark advanced and the
    /// clock moved on, so an archive outside a recomputed range is still read.
    func testCatchUpRetryKeepsItsFirstRange() async throws {
        let now = Date()
        try await setWatermark(now.addingTimeInterval(-180 * 86_400))
        try archive("rollout-120", header() + token(at: 60, cumulative: 10),
                    modified: now.addingTimeInterval(-120 * 86_400))

        try await refuseTokenInserts(true)
        await coordinator.runBackfill(tool: .codex)
        let bound = try await setting(cutoffKey).flatMap { Int($0) }
        XCTAssertEqual(Double(bound ?? 0), now.addingTimeInterval(-180 * 86_400).timeIntervalSince1970,
                       accuracy: 5, "the earlier of the watermark and 90 days ago")
        let advanced = try await setting(watermarkKey).flatMap { Int($0) }
        XCTAssertGreaterThan(advanced ?? 0, Int(now.timeIntervalSince1970) - 60,
                             "the routine watermark moved on")

        try await refuseTokenInserts(false)
        coordinator.clock = { now.addingTimeInterval(10 * 86_400) }
        await coordinator.runBackfill(tool: .codex)
        let stored = try await keys("rollout-120")
        XCTAssertEqual(stored, ["rollout-120_\(stamp(60))_10"])
        let done = try await setting(doneKey)
        XCTAssertNotNil(done)
    }

    /// An archive that cannot be opened is transient: the key stays unset, and once it can be
    /// read the next launch reads it and finishes.
    func testUnreadableArchiveKeepsTheCatchUpOpen() async throws {
        let now = Date()
        try await setWatermark(now.addingTimeInterval(-86_400))
        let file = try archive("rollout-locked", header() + token(at: 60, cumulative: 10),
                               modified: now.addingTimeInterval(-10 * 86_400))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        await coordinator.runBackfill(tool: .codex)
        var done = try await setting(doneKey)
        XCTAssertNil(done)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        await coordinator.runBackfill(tool: .codex)
        done = try await setting(doneKey)
        XCTAssertNotNil(done)
        let stored = try await keys("rollout-locked")
        XCTAssertEqual(stored.count, 1)
    }

    /// A damaged archive is permanent: the lines before the damage are stored and the
    /// catch-up is done.
    func testDamagedArchiveStillFinishesTheCatchUp() async throws {
        let now = Date()
        try await setWatermark(now.addingTimeInterval(-86_400))
        try archive("rollout-damaged",
                    header() + token(at: 60, cumulative: 10) + filler
                        + token(at: 120, cumulative: 20),
                    cutBy: 200, modified: now.addingTimeInterval(-10 * 86_400))
        await coordinator.runBackfill(tool: .codex)
        let done = try await setting(doneKey)
        XCTAssertNotNil(done)
        let stored = try await keys("rollout-damaged")
        XCTAssertEqual(stored, ["rollout-damaged_\(stamp(60))_10"])
    }

    // MARK: The re-emission cleanup deletes only on a whole read

    /// The control: a session read whole loses its stored row that a clean read no longer
    /// gives. A damaged archive's rows beyond the damage stay, and so does a row whose line was
    /// skipped as too long.
    func testReEmissionCleanupDeletesOnlyFromSessionsReadWhole() async throws {
        coordinator = makeCoordinator(lineLimit: 2048)
        // Read whole: one stored row is a re-record the file no longer gives.
        try Data((header() + token(at: 60, cumulative: 10) + token(at: 120, cumulative: 20)).utf8)
            .write(to: sessions.appendingPathComponent("rollout-clean.jsonl"))
        try await storedRow("rollout-clean", at: 60)
        try await storedRow("rollout-clean", at: 120)
        try await storedRow("rollout-clean", at: 90)
        // Damaged after the first line.
        try archive("rollout-cut", header() + token(at: 60, cumulative: 10) + filler
                        + token(at: 120, cumulative: 20) + token(at: 180, cumulative: 30),
                    cutBy: 200)
        for at in [60, 120, 180] { try await storedRow("rollout-cut", at: at) }
        // A valid frame with one line skipped as too long between ordinary ones.
        try archive("rollout-long", header() + token(at: 60, cumulative: 10)
                        + token(at: 120, cumulative: 20, pad: 4000)
                        + token(at: 180, cumulative: 30))
        for at in [60, 120, 180] { try await storedRow("rollout-long", at: at) }

        await coordinator.runCodexReEmissionCleanup()

        let clean = try await keys("rollout-clean")
        XCTAssertEqual(clean, ["rollout-clean_\(stamp(60))_10", "rollout-clean_\(stamp(120))_10"],
                       "the control: a whole read deletes the re-record")
        let cut = try await keys("rollout-cut")
        XCTAssertEqual(cut.count, 3, "rows beyond the damage stay")
        let long = try await keys("rollout-long")
        XCTAssertEqual(long.count, 3, "the skipped line's row stays")
    }

    // MARK: The forked-history cleanup deletes only on a whole read

    /// The control: a clean fork holding only inherited turns is emptied and its session
    /// removed. A damaged fork, a fork read in an earlier sweep and gone since, and a fork with
    /// a skipped line keep their rows and their session.
    func testForkCleanupDeletesOnlyFromForksReadWhole() async throws {
        coordinator = makeCoordinator(lineLimit: 2048)
        // Only inherited turns, read whole.
        try archive("rollout-fork-clean", header(forked: true) + token(at: 1, cumulative: 10)
                        + token(at: 1, cumulative: 20, last: 11))
        try await storedRow("rollout-fork-clean", at: 1)
        try await storedRow("rollout-fork-clean", at: 1, last: 11)
        // Damaged: inherited at the start, genuine turns beyond the damage.
        try archive("rollout-fork-cut", header(forked: true) + token(at: 1, cumulative: 10)
                        + filler + token(at: 60, cumulative: 20) + token(at: 120, cumulative: 30),
                    cutBy: 200)
        for at in [1, 60, 120] { try await storedRow("rollout-fork-cut", at: at) }
        // A skipped line between ordinary ones.
        try archive("rollout-fork-long", header(forked: true) + token(at: 1, cumulative: 10)
                        + token(at: 60, cumulative: 20, pad: 4000) + token(at: 120, cumulative: 30))
        for at in [1, 60, 120] { try await storedRow("rollout-fork-long", at: at) }
        // Read by an earlier sweep, gone before the cleanup's own.
        let gone = try archive("rollout-fork-gone", header(forked: true)
                                   + token(at: 1, cumulative: 10))
        try await storedRow("rollout-fork-gone", at: 1)
        await coordinator.runBackfill(tool: .codex)
        try FileManager.default.removeItem(at: gone)

        await coordinator.runCodexForkedHistoryCleanup()

        let clean = try await keys("rollout-fork-clean")
        XCTAssertTrue(clean.isEmpty, "the control: inherited turns of a fork read whole go")
        let cleanSession = try await sessionExists("rollout-fork-clean")
        XCTAssertFalse(cleanSession)
        let cut = try await keys("rollout-fork-cut")
        XCTAssertEqual(cut.count, 3)
        let cutSession = try await sessionExists("rollout-fork-cut")
        XCTAssertTrue(cutSession)
        let long = try await keys("rollout-fork-long")
        XCTAssertTrue(long.contains("rollout-fork-long_\(stamp(60))_10"), "the skipped line's row stays")
        let goneRows = try await keys("rollout-fork-gone")
        XCTAssertEqual(goneRows.count, 1, "a marker from an earlier sweep deletes nothing")
    }

    // MARK: The owner pass on upgrade

    /// Today's event of a session stored before owners were recorded (or with `account`).
    private func todaysRow(_ session: String, tokens: Int, account: AccountKey? = nil) async throws {
        let at = Date().addingTimeInterval(-60)
        var event = TokenEvent(
            tool: .codex, sessionId: session, project: "/synthetic", model: "gpt-synthetic",
            surfaceBucket: "CLI", slug: nil, startedAt: at, inputTokens: tokens, outputTokens: 0,
            cacheCreationTokens: 0, cacheReadTokens: 0, recordedAt: at,
            dedupKey: "\(session)_today", legacyDedupKey: nil, originator: "codex_cli_rs")
        event.accountKey = account
        try await store.writeTokenEvents([event])
    }

    private func owner(_ session: String) async throws -> String? {
        try await store.withPool { pool in
            try pool.read { db in
                try String.fetchOne(db, sql: """
                    SELECT account_key FROM local_sessions WHERE session_id = ? AND tool = 'codex'
                    """, arguments: [session])
            }
        }
    }

    private func until(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private var shownTokens: Int? { viewModel.dailyReport(for: .codex)?.report?.totalTokens }

    private func reading(_ account: AccountKey) -> QuotaSnapshot {
        QuotaSnapshot(
            tool: .codex, primaryUsedPct: 9, primaryResetsAt: Date().addingTimeInterval(3 * 3600),
            primaryWindowSeconds: 18_000, secondaryUsedPct: nil, secondaryResetsAt: nil,
            secondaryWindowSeconds: nil, rateLimitReached: false, source: .appServerRPC,
            email: "name@example.com", planType: "prolite", accountKey: account)
    }

    /// An install whose pass finished under the first key runs it once more, now reading
    /// archives: a wholly stored archived session of the second account, one older than 90
    /// days, and one already assigned. The first account reads no unowned session before and
    /// while the pass runs, and reads them after it; a header damaged for good leaves its
    /// session unassigned without keeping the pass open.
    func testOwnerPassRunsAgainOnUpgradeAndReadsArchives() async throws {
        try await store.writeSetting(key: "jsonl_account_tag_done_codex", value: "1700000000")
        try archive("rollout-dup", header(workspace: businessWorkspace))
        try await todaysRow("rollout-dup", tokens: 1000)
        try archive("rollout-old", header(workspace: personalWorkspace), in: archived,
                    modified: Date().addingTimeInterval(-200 * 86_400))
        try await todaysRow("rollout-old", tokens: 10)
        try archive("rollout-assigned", header(workspace: businessWorkspace))
        try await todaysRow("rollout-assigned", tokens: 100, account: personal)
        let damaged = ZstdTestFrame.make(String(repeating: "h", count: 300_000) + "\n")
        try damaged.prefix(100_000)
            .write(to: sessions.appendingPathComponent("rollout-damaged.jsonl.zst"))
        try await todaysRow("rollout-damaged", tokens: 7)

        coordinator = makeCoordinator()
        await coordinator.restoreForTesting()
        await codex.enqueue(reading(personal))
        _ = await coordinator.pollOnceForTesting(tool: .codex)
        var shown = await until { self.shownTokens == 100 }
        XCTAssertTrue(shown, "before the pass: own sessions only (\(String(describing: shownTokens)))")

        var heldDuringPass = false
        coordinator.whileOwnerPassRunsForTesting = { [weak coordinator] tool in
            heldDuringPass = coordinator?.holdsLocalRead(tool) ?? false
        }
        await coordinator.runSessionOwnerPass(tool: .codex)
        XCTAssertTrue(heldDuringPass, "the first account's local read is held while it runs")

        let stamp = try await setting("jsonl_account_tag_done_codex_v2")
        XCTAssertNotNil(stamp)
        let dup = try await owner("rollout-dup")
        let old = try await owner("rollout-old")
        let assigned = try await owner("rollout-assigned")
        let damagedOwner = try await owner("rollout-damaged")
        XCTAssertEqual(dup, business.rawValue)
        XCTAssertEqual(old, personal.rawValue)
        XCTAssertEqual(assigned, personal.rawValue, "a stored owner is never replaced")
        XCTAssertNil(damagedOwner)
        shown = await until { self.shownTokens == 117 }
        XCTAssertTrue(shown, "after: own, the old archive's and the unassigned session's "
                      + "(\(String(describing: shownTokens)))")
    }

    /// A failed owner write keeps the new key unset; the next launch finishes.
    func testOwnerPassWithAFailedWriteRunsAgain() async throws {
        try await store.writeSetting(key: "jsonl_account_tag_done_codex", value: "1700000000")
        try archive("rollout-dup", header(workspace: businessWorkspace))
        try await todaysRow("rollout-dup", tokens: 1000)
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    CREATE TRIGGER refuse_owner BEFORE UPDATE OF account_key ON local_sessions
                    BEGIN SELECT RAISE(ABORT, 'refused'); END
                    """)
            }
        }
        await coordinator.runSessionOwnerPass(tool: .codex)
        var stamp = try await setting("jsonl_account_tag_done_codex_v2")
        XCTAssertNil(stamp)

        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: "DROP TRIGGER refuse_owner") }
        }
        coordinator = makeCoordinator()
        await coordinator.runSessionOwnerPass(tool: .codex)
        stamp = try await setting("jsonl_account_tag_done_codex_v2")
        XCTAssertNotNil(stamp)
        let dup = try await owner("rollout-dup")
        XCTAssertEqual(dup, business.rawValue)
    }
}
