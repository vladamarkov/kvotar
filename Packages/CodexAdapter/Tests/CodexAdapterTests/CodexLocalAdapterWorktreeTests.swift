import XCTest
import SQLite3
import KvotarCore
@testable import CodexAdapter

/// The live worktree rule on the Codex side ([local usage](docs/spec/local-usage.md#worktrees)):
/// the folder comes from this flush's own thread row, exactly one row must hold the rollout path
/// and name the header's thread, and only a live `token_count` request causes a read. A counting
/// reader stands in for the pointer file; the thread rows live in a fixture `state_5.sqlite`.
final class CodexLocalAdapterWorktreeTests: XCTestCase {

    final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var _folders: [String] = []
        private let answers: [String: WorktreePointerObservation]
        init(_ answers: [String: WorktreePointerObservation]) { self.answers = answers }
        var folders: [String] { lock.withLock { _folders } }
        func read(_ folder: String) -> WorktreePointerObservation? {
            lock.withLock { _folders.append(folder) }
            return answers[folder]
        }
    }

    private var dir: URL!
    private var statePath: URL!
    private let worktree = "/private/tmp/kvotar-factory/item-12"
    private let made = Date().addingTimeInterval(-3_600)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-wt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sessions"),
                                                withIntermediateDirectories: true)
        statePath = dir.appendingPathComponent("state_5.sqlite")
        try sql("""
            CREATE TABLE threads (id TEXT, rollout_path TEXT, model TEXT, cwd TEXT, source TEXT,
                                  git_branch TEXT);
            """)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - Fixtures

    private func sql(_ text: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open(statePath.path, &db) == SQLITE_OK else { throw NSError(domain: "open", code: 1) }
        defer { sqlite3_close(db) }
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, text, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "?"
            sqlite3_free(error)
            throw NSError(domain: "sql", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private func row(thread: String, path: String, cwd: String) throws {
        try sql("INSERT INTO threads (id, rollout_path, model, cwd) VALUES ('\(thread)', '\(path)', 'gpt-5.5', '\(cwd)');")
    }

    private func rollout(_ name: String = "rollout-2026-12-09T10-00-00-abc") -> String {
        dir.appendingPathComponent("sessions/\(name).jsonl").path
    }

    private func adapter(_ reads: Reads) -> CodexLocalAdapter {
        CodexLocalAdapter(
            roots: [dir.appendingPathComponent("sessions")],
            metadataReader: CodexSQLiteMetadataReader(
                statePath: statePath, goalsPath: dir.appendingPathComponent("goals_1.sqlite")),
            worktreeRoots: WorktreeRootCache(read: { reads.read($0) }))
    }

    private static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    private func header(thread: String, at: Date = Date().addingTimeInterval(-600),
                        forkedFrom: String? = nil) -> String {
        let fork = forkedFrom.map { #","forked_from_id":"\#($0)""# } ?? ""
        return #"{"type":"session_meta","timestamp":"\#(Self.iso(at))","payload":{"id":"\#(thread)","originator":"codex_cli_rs","source":"cli"\#(fork)}}"# + "\n"
    }

    private func tokens(at: Date?, total: Int, rawTime: String? = nil) -> String {
        let time = rawTime ?? at.map(Self.iso) ?? ""
        return #"{"type":"event_msg","timestamp":"\#(time)","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":100,"output_tokens":10,"total_tokens":110},"total_token_usage":{"total_tokens":\#(total)}}}}"# + "\n"
    }

    private func live(_ seconds: TimeInterval = 60) -> Date { Date().addingTimeInterval(-seconds) }

    private func parse(_ adapter: CodexLocalAdapter, _ text: String,
                       path: String? = nil) async -> [TokenEvent] {
        await adapter.parseEvents(Data(text.utf8), path: path ?? rollout())
    }

    private var pointer: [String: WorktreePointerObservation] {
        [worktree: WorktreePointerObservation(root: "/u/repo", modifiedAt: made, changedAt: made)]
    }

    // MARK: - Tests

    func testALiveThreadInATempFolderIsReadOnce() async throws {
        try row(thread: "T1", path: rollout(), cwd: worktree)
        let reads = Reads(pointer)
        let a = adapter(reads)
        let first = await parse(a, header(thread: "T1") + tokens(at: live(90), total: 110))
        let second = await parse(a, tokens(at: live(30), total: 220))
        XCTAssertEqual((first + second).map(\.projectRoot), ["/u/repo", "/u/repo"])
        XCTAssertEqual((first + second).map(\.project), [worktree, worktree])
        XCTAssertEqual(reads.folders, [worktree])
    }

    func testAnUnparseableTimestampIsNeverLive() async throws {
        try row(thread: "T1", path: rollout(), cwd: worktree)
        let reads = Reads(pointer)
        let events = await parse(adapter(reads),
                                 header(thread: "T1") + tokens(at: nil, total: 110, rawTime: "soon"))
        XCTAssertEqual(events.count, 1)
        XCTAssertNil(events.first?.projectRoot)
        XCTAssertEqual(reads.folders, [])
    }

    func testOldRequestsInANewlyFoundFileCauseNoRead() async throws {
        try row(thread: "T1", path: rollout(), cwd: worktree)
        let reads = Reads(pointer)
        let events = await parse(adapter(reads), header(thread: "T1")
                                 + tokens(at: Date().addingTimeInterval(-7_200), total: 110))
        XCTAssertNil(events.first?.projectRoot)
        XCTAssertEqual(reads.folders, [])
    }

    func testTheBackfillNeverReads() async throws {
        try row(thread: "T1", path: rollout(), cwd: worktree)
        try Data((header(thread: "T1") + tokens(at: live(), total: 110)).utf8)
            .write(to: URL(fileURLWithPath: rollout()))
        let reads = Reads(pointer)
        let seen = Seen()
        let summary = await adapter(reads).backfillEvents(since: .distantPast) { events in
            await seen.add(events)
            return .init(inserted: events.count, insertedTokens: 0)
        }
        XCTAssertEqual(summary.eventsParsed, 1)
        let roots = await seen.events.map(\.projectRoot)
        XCTAssertEqual(roots, [nil])
        XCTAssertEqual(reads.folders, [])
    }

    private actor Seen {
        private(set) var events: [TokenEvent] = []
        func add(_ batch: [TokenEvent]) { events += batch }
    }

    func testNoThreadRowNoRead() async {
        let reads = Reads(pointer)
        let events = await parse(adapter(reads), header(thread: "T1") + tokens(at: live(), total: 110))
        XCTAssertNil(events.first?.projectRoot)
        XCTAssertEqual(reads.folders, [])
    }

    func testAHelperThreadInTheSameFolderIsItsOwnRead() async throws {
        let helper = rollout("rollout-2026-12-09T10-05-00-def")
        try row(thread: "T1", path: rollout(), cwd: worktree)
        try row(thread: "H1", path: helper, cwd: worktree)
        let reads = Reads(pointer)
        let a = adapter(reads)
        _ = await parse(a, header(thread: "T1") + tokens(at: live(90), total: 110))
        let helperEvents = await parse(a, header(thread: "H1") + tokens(at: live(60), total: 110),
                                       path: helper)
        XCTAssertEqual(helperEvents.first?.projectRoot, "/u/repo")
        XCTAssertEqual(reads.folders, [worktree, worktree])
    }

    func testAnOrdinaryFolderOrANearPrefixIsNeverRead() async throws {
        let second = rollout("rollout-2026-12-09T10-06-00-ghi")
        try row(thread: "T1", path: rollout(), cwd: "/Users/x/Documents/repo")
        try row(thread: "T2", path: second, cwd: "/private/tmpx/a")
        let reads = Reads(pointer)
        let a = adapter(reads)
        _ = await parse(a, header(thread: "T1") + tokens(at: live(), total: 110))
        _ = await parse(a, header(thread: "T2") + tokens(at: live(), total: 110), path: second)
        XCTAssertEqual(reads.folders, [])
    }

    /// A flush holding only lines that produce no event — inherited fork history, then a
    /// re-emitted turn — never causes a read.
    func testDroppedForkHistoryAndReEmissionsCauseNoRead() async throws {
        let forkAt = live(120)
        try row(thread: "F1", path: rollout(), cwd: worktree)
        let reads = Reads(pointer)
        let a = adapter(reads)
        let forked = await parse(a, header(thread: "F1", at: forkAt, forkedFrom: "P1")
                                 + tokens(at: forkAt.addingTimeInterval(1), total: 5_000))
        XCTAssertEqual(forked.count, 0)
        // A stale request sets the cumulative carry, then a live line that does not advance it.
        let second = rollout("rollout-2026-12-09T10-07-00-jkl")
        try row(thread: "T2", path: second, cwd: worktree)
        _ = await parse(a, header(thread: "T2") + tokens(at: Date().addingTimeInterval(-7_200),
                                                         total: 1_000), path: second)
        let reEmitted = await parse(a, tokens(at: live(), total: 1_000), path: second)
        XCTAssertEqual(reEmitted.count, 0)
        XCTAssertEqual(reads.folders, [])
    }

    /// A rollout rewritten in place as another thread while the one row at that path still
    /// describes the previous thread: no read, no root. Once the index catches up, the new
    /// thread's own folder is read.
    func testARewrittenRolloutWaitsForItsOwnThreadRow() async throws {
        let newFolder = "/private/tmp/kvotar-factory/item-14"
        try row(thread: "T1", path: rollout(), cwd: worktree)
        let reads = Reads([worktree: pointer[worktree]!,
                           newFolder: WorktreePointerObservation(root: "/u/other", modifiedAt: made,
                                                                 changedAt: made)])
        let a = adapter(reads)
        let before = await parse(a, header(thread: "T1") + tokens(at: live(300), total: 110))
        XCTAssertEqual(before.first?.projectRoot, "/u/repo")

        let rewritten = await parse(a, header(thread: "T2") + tokens(at: live(200), total: 1_000))
        XCTAssertNil(rewritten.first?.projectRoot, "the row still describes the previous thread")
        XCTAssertEqual(reads.folders, [worktree])

        try sql("UPDATE threads SET id = 'T2', cwd = '\(newFolder)';")
        let caughtUp = await parse(a, tokens(at: live(100), total: 1_110))
        XCTAssertEqual(caughtUp.first?.projectRoot, "/u/other")
        XCTAssertEqual(reads.folders, [worktree, newFolder])
    }

    /// A rollout rewritten as another thread with the index missing its row: the remembered
    /// folder of the previous thread is never read.
    func testARewrittenRolloutWithAnIndexMissReadsNothing() async throws {
        try row(thread: "T1", path: rollout(), cwd: "/Users/x/Documents/repo")
        let reads = Reads(pointer)
        let a = adapter(reads)
        _ = await parse(a, header(thread: "T1") + tokens(at: live(300), total: 110))
        try sql("DELETE FROM threads;")
        let events = await parse(a, header(thread: "T2") + tokens(at: live(60), total: 1_000))
        XCTAssertEqual(events.first?.project, "/Users/x/Documents/repo",
                       "the token fallback is unchanged")
        XCTAssertNil(events.first?.projectRoot)
        XCTAssertEqual(reads.folders, [])
    }

    func testTwoThreadRowsForOneRolloutPathReadNothing() async throws {
        try row(thread: "T1", path: rollout(), cwd: worktree)
        try row(thread: "T9", path: rollout(), cwd: worktree)
        let reads = Reads(pointer)
        let events = await parse(adapter(reads), header(thread: "T1") + tokens(at: live(), total: 110))
        XCTAssertEqual(events.first?.project, worktree)
        XCTAssertNil(events.first?.projectRoot)
        XCTAssertEqual(reads.folders, [])
    }

    /// A miss is kept for the session: the same thread's rollout moved to the archive does not
    /// earn a second read.
    func testARolloutMovedToTheArchiveAfterAMissIsNotReadAgain() async throws {
        try row(thread: "T1", path: rollout(), cwd: worktree)
        let reads = Reads([:])
        let a = adapter(reads)
        _ = await parse(a, header(thread: "T1") + tokens(at: live(120), total: 110))
        XCTAssertEqual(reads.folders, [worktree])
        let archived = dir.appendingPathComponent("archived_sessions/rollout-2026-12-09T10-00-00-abc.jsonl").path
        try sql("UPDATE threads SET rollout_path = '\(archived)';")
        _ = await parse(a, header(thread: "T1") + tokens(at: live(120), total: 110)
                        + tokens(at: live(30), total: 220), path: archived)
        XCTAssertEqual(reads.folders, [worktree])
    }

    func testAFolderHoldingANulIsNeverRead() async throws {
        // `/private/tmp/a` NUL `b`, stored as text: the plain read stops at the NUL.
        try sql("""
            INSERT INTO threads (id, rollout_path, model, cwd)
            VALUES ('T1', '\(rollout())', 'gpt-5.5', CAST(X'2F707269766174652F746D702F610062' AS TEXT));
            """)
        let reads = Reads(["/private/tmp/a": pointer[worktree]!])
        let events = await parse(adapter(reads), header(thread: "T1") + tokens(at: live(), total: 110))
        XCTAssertEqual(events.count, 1)
        XCTAssertNil(events.first?.projectRoot)
        XCTAssertEqual(reads.folders, [])
    }

    func testThePointerCandidateRefusesNulAndDuplicateRows() throws {
        let reader = CodexSQLiteMetadataReader(statePath: statePath,
                                               goalsPath: dir.appendingPathComponent("goals_1.sqlite"))
        try row(thread: "T1", path: "/r/one.jsonl", cwd: worktree)
        XCTAssertEqual(reader.pointerCandidate(rolloutPath: "/r/one.jsonl"),
                       .init(threadId: "T1", cwd: worktree))
        try row(thread: "T2", path: "/r/one.jsonl", cwd: worktree)
        XCTAssertNil(reader.pointerCandidate(rolloutPath: "/r/one.jsonl"))
        try sql("""
            INSERT INTO threads (id, rollout_path, cwd)
            VALUES ('T3', '/r/nul.jsonl', CAST(X'2F7000' AS TEXT)),
                   ('T4', '/r/bad.jsonl', CAST(X'2F70FF' AS TEXT));
            """)
        XCTAssertNil(reader.pointerCandidate(rolloutPath: "/r/nul.jsonl"))
        XCTAssertNil(reader.pointerCandidate(rolloutPath: "/r/bad.jsonl"))
        XCTAssertNil(reader.pointerCandidate(rolloutPath: "/r/none.jsonl"))
    }

    // MARK: - Review round 2: the thread check comes before any root, kept or new

    /// A warm cache, then a second row claims the rollout path: no root, and no second read.
    func testAWarmCacheGivesNoRootOnceTheThreadIsAmbiguous() async throws {
        try row(thread: "T1", path: rollout(), cwd: worktree)
        let reads = Reads(pointer)
        let a = adapter(reads)
        let warm = await parse(a, header(thread: "T1") + tokens(at: live(120), total: 110))
        XCTAssertEqual(warm.first?.projectRoot, "/u/repo")
        try row(thread: "T9", path: rollout(), cwd: worktree)
        let later = await parse(a, tokens(at: live(60), total: 220))
        XCTAssertEqual(later.first?.project, worktree)
        XCTAssertNil(later.first?.projectRoot)
        XCTAssertEqual(reads.folders, [worktree])
    }

    /// A warm cache, then the file starts again with a header that names no thread: the header's
    /// thread is cleared although the header carries no originator or owner, so no root.
    func testAWarmCacheGivesNoRootOnceTheHeaderNamesNoThread() async throws {
        try row(thread: "T1", path: rollout(), cwd: worktree)
        let reads = Reads(pointer)
        let a = adapter(reads)
        _ = await parse(a, header(thread: "T1") + tokens(at: live(120), total: 110))
        let bare = #"{"type":"session_meta","timestamp":"\#(Self.iso(live(100)))","payload":{}}"# + "\n"
        let later = await parse(a, bare + tokens(at: live(60), total: 1_000))
        XCTAssertEqual(later.count, 1)
        XCTAssertNil(later.first?.projectRoot)
        XCTAssertEqual(reads.folders, [worktree])
    }

    /// A warm cache, then the row's folder gains a NUL after the cached folder (the plain lookup
    /// stops at the NUL and still names the cached folder): no root.
    func testAWarmCacheGivesNoRootWhenTheStoredFolderIsNoLongerClean() async throws {
        try row(thread: "T1", path: rollout(), cwd: worktree)
        let reads = Reads(pointer)
        let a = adapter(reads)
        _ = await parse(a, header(thread: "T1") + tokens(at: live(120), total: 110))
        let hex = (Array(worktree.utf8) + [0, UInt8(ascii: "x")])
            .map { String(format: "%02X", $0) }.joined()
        try sql("UPDATE threads SET cwd = CAST(X'\(hex)' AS TEXT);")
        let later = await parse(a, tokens(at: live(60), total: 220))
        XCTAssertEqual(later.first?.project, worktree)
        XCTAssertNil(later.first?.projectRoot)
        XCTAssertEqual(reads.folders, [worktree])
    }

    /// A header naming only its thread, with no originator and no owner, still counts.
    func testAHeaderWithOnlyAThreadIdIsEnough() async throws {
        try row(thread: "T1", path: rollout(), cwd: worktree)
        let reads = Reads(pointer)
        let idOnly = #"{"type":"session_meta","timestamp":"\#(Self.iso(live(300)))","payload":{"id":"T1"}}"# + "\n"
        let events = await parse(adapter(reads), idOnly + tokens(at: live(60), total: 110))
        XCTAssertEqual(events.first?.projectRoot, "/u/repo")
        XCTAssertEqual(reads.folders, [worktree])
    }

    func testThePointerCandidateRefusesAThreadIdThatIsNotCleanText() throws {
        let reader = CodexSQLiteMetadataReader(statePath: statePath,
                                               goalsPath: dir.appendingPathComponent("goals_1.sqlite"))
        try sql("""
            INSERT INTO threads (id, rollout_path, cwd)
            VALUES (CAST(X'543100' AS TEXT), '/r/id.jsonl', '\(worktree)');
            """)
        XCTAssertNil(reader.pointerCandidate(rolloutPath: "/r/id.jsonl"))
    }

    // MARK: - Review round 3: a header replaces the remembered thread id, whatever else it holds

    /// The file starts over as T2, with an originator that is an object (the full header decode
    /// fails), while the index still names T1: T2 replaces T1, so no root and no extra read.
    func testAReplacementHeaderWithAnOddOriginatorStillReplacesTheThread() async throws {
        try row(thread: "T1", path: rollout(), cwd: worktree)
        let reads = Reads(pointer)
        let a = adapter(reads)
        let warm = await parse(a, header(thread: "T1") + tokens(at: live(120), total: 110))
        XCTAssertEqual(warm.first?.projectRoot, "/u/repo")
        let odd = #"{"type":"session_meta","timestamp":"\#(Self.iso(live(100)))","payload":{"id":"T2","originator":{"x":1},"source":"cli"}}"# + "\n"
        let later = await parse(a, odd + tokens(at: live(60), total: 1_000))
        XCTAssertEqual(later.count, 1)
        XCTAssertNil(later.first?.projectRoot)
        XCTAssertEqual(reads.folders, [worktree])
    }

    /// The file starts over with a header whose id cannot be read: no thread, so no root.
    func testAReplacementHeaderWithAnUnreadableIdGivesNoRoot() async throws {
        try row(thread: "T1", path: rollout(), cwd: worktree)
        let reads = Reads(pointer)
        let a = adapter(reads)
        _ = await parse(a, header(thread: "T1") + tokens(at: live(120), total: 110))
        let unreadable = #"{"type":"session_meta","timestamp":"\#(Self.iso(live(100)))","payload":{"id":42,"originator":"codex_cli_rs","source":"cli"}}"# + "\n"
        let later = await parse(a, unreadable + tokens(at: live(60), total: 1_000))
        XCTAssertEqual(later.count, 1)
        XCTAssertNil(later.first?.projectRoot)
        XCTAssertEqual(reads.folders, [worktree])
    }
}
