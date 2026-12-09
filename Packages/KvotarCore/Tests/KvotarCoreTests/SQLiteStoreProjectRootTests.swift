import XCTest
import GRDB
@testable import KvotarCore

/// `local_sessions.project_root` ([local usage](docs/spec/local-usage.md#worktrees),
/// [storage](docs/spec/storage.md)): which root is stored, and that every usage report groups by
/// `COALESCE(project_root, project)` while banners and receipts keep the raw folder.
final class SQLiteStoreProjectRootTests: XCTestCase {

    private var dbPath: String!
    private let worktree = "/private/tmp/kvotar-factory/item-12"
    private let repo = "/u/repo"

    override func setUp() {
        super.setUp()
        dbPath = NSTemporaryDirectory().appending("kvotar-root-test-\(UUID().uuidString).db")
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbPath + suffix)
        }
        dbPath = nil
        super.tearDown()
    }

    private func event(tool: Tool = .claude, session: String = "s", key: String,
                       project: String?, root: String? = nil, at: TimeInterval,
                       input: Int = 1_000, output: Int = 100,
                       account: AccountKey? = nil) -> TokenEvent {
        let time = Date(timeIntervalSince1970: at)
        var e = TokenEvent(tool: tool, sessionId: session, project: project,
                           model: tool == .claude ? "claude-fable-5-1" : "gpt-5.5",
                           surfaceBucket: tool == .claude ? "Claude Code" : "Desktop",
                           startedAt: time, inputTokens: input, outputTokens: output,
                           cacheCreationTokens: 0, cacheReadTokens: 0, recordedAt: time,
                           dedupKey: key, projectRoot: root)
        e.accountKey = account
        return e
    }

    private func row(_ store: SQLiteStore, _ session: String,
                     tool: Tool = .claude) async throws -> (project: String?, root: String?)? {
        try await store.withPool { pool in
            try pool.read { db in
                try Row.fetchOne(db, sql: """
                    SELECT project, project_root FROM local_sessions
                    WHERE session_id = ? AND tool = ?
                    """, arguments: [session, tool.rawValue])
                .map { ($0["project"], $0["project_root"]) }
            }
        }
    }

    private func eventCount(_ store: SQLiteStore) async throws -> Int {
        try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM local_usage_events") ?? 0
            }
        }
    }

    // MARK: - The root follows the winning folder

    func testAnEarlierRequestFromAnotherFolderClearsTheRoot() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await store.writeTokenEvents([
            event(key: "live", project: worktree, root: repo, at: 2_000)])
        let value1 = try await row(store, "s")?.root
        XCTAssertEqual(value1, repo)
        _ = try await store.backfillTokenEvents([event(key: "early", project: "/u/other", at: 1_000)])
        let stored = try await row(store, "s")
        XCTAssertEqual(stored?.project, "/u/other")
        XCTAssertNil(stored?.root)
    }

    func testAnEarlierSameFolderBackfillKeepsTheLiveRoot() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await store.writeTokenEvents([
            event(key: "live", project: worktree, root: repo, at: 2_000)])
        _ = try await store.backfillTokenEvents([event(key: "early", project: worktree, at: 1_000)])
        let stored = try await row(store, "s")
        XCTAssertEqual(stored?.project, worktree)
        XCTAssertEqual(stored?.root, repo)
    }

    func testTheSameFolderFillsANullRoot() async throws {
        let store = try SQLiteStore(path: dbPath)
        _ = try await store.backfillTokenEvents([event(key: "early", project: worktree, at: 1_000)])
        let value2 = try await row(store, "s")?.root
        XCTAssertNil(value2)
        try await store.writeTokenEvents([
            event(key: "live", project: worktree, root: repo, at: 2_000)])
        let value3 = try await row(store, "s")?.root
        XCTAssertEqual(value3, repo)
    }

    func testALaterRequestFromAnotherFolderChangesNothing() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await store.writeTokenEvents([event(key: "a", project: "/u/first", at: 1_000)])
        try await store.writeTokenEvents([
            event(key: "b", project: worktree, root: repo, at: 2_000)])
        let stored = try await row(store, "s")
        XCTAssertEqual(stored?.project, "/u/first")
        XCTAssertNil(stored?.root, "a root is only stored for the winning folder")
    }

    // MARK: - Both arrival orders

    func testBothArrivalOrdersStoreTheSameRootAndCountTheRequestOnce() async throws {
        for liveFirst in [true, false] {
            dbPath = NSTemporaryDirectory().appending("kvotar-root-test-\(UUID().uuidString).db")
            let store = try SQLiteStore(path: dbPath)
            let live = event(key: "k", project: worktree, root: repo, at: 1_000)
            let backfill = event(key: "k", project: worktree, at: 1_000)
            if liveFirst {
                try await store.writeTokenEvents([live])
                _ = try await store.backfillTokenEvents([backfill])
            } else {
                _ = try await store.backfillTokenEvents([backfill])
                try await store.writeTokenEvents([live])
            }
            let stored = try await row(store, "s")
            XCTAssertEqual(stored?.project, worktree, "live first: \(liveFirst)")
            XCTAssertEqual(stored?.root, repo, "live first: \(liveFirst)")
            let value4 = try await eventCount(store)
            XCTAssertEqual(value4, 1, "live first: \(liveFirst)")
            let totals = try await store.projectTotals(tool: .claude, since: .distantPast)
            XCTAssertEqual(totals.map(\.project), [repo])
            XCTAssertEqual(totals.first?.totals.inputTokens, 1_000)
        }
    }

    /// A Codex session first stored without a folder (no thread row yet), then the live copy of
    /// the same request with its folder and root: same request, same tokens, same project row in
    /// either order.
    func testADuplicateFillsAFolderTheFirstCopyLacked() async throws {
        for liveFirst in [true, false] {
            dbPath = NSTemporaryDirectory().appending("kvotar-root-test-\(UUID().uuidString).db")
            let store = try SQLiteStore(path: dbPath)
            let live = event(tool: .codex, session: "rollout-a", key: "rollout-a_t_1",
                             project: worktree, root: repo, at: 1_000)
            let bare = event(tool: .codex, session: "rollout-a", key: "rollout-a_t_1",
                             project: nil, at: 1_000)
            if liveFirst {
                try await store.writeTokenEvents([live])
                _ = try await store.backfillTokenEvents([bare])
            } else {
                _ = try await store.backfillTokenEvents([bare])
                try await store.writeTokenEvents([live])
            }
            let stored = try await row(store, "rollout-a", tool: .codex)
            XCTAssertEqual(stored?.project, worktree, "live first: \(liveFirst)")
            XCTAssertEqual(stored?.root, repo, "live first: \(liveFirst)")
            let value5 = try await eventCount(store)
            XCTAssertEqual(value5, 1)
            let totals = try await store.projectTotals(tool: .codex, since: .distantPast)
            XCTAssertEqual(totals.map(\.project), [repo], "live first: \(liveFirst)")
        }
    }

    func testADuplicateNeverReplacesAStoredFolderOrRoot() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await store.writeTokenEvents([event(key: "k", project: "/u/elsewhere", at: 1_000)])
        try await store.writeTokenEvents([
            event(key: "k", project: worktree, root: repo, at: 1_000)])
        let stored = try await row(store, "s")
        XCTAssertEqual(stored?.project, "/u/elsewhere")
        XCTAssertNil(stored?.root)
    }

    // MARK: - Forks

    /// A fork's copy of its parent's request stays the parent's tokens. It never fills the
    /// fork's folder; it fills the fork's root only when the fork's own folder is the same.
    func testAForkCopyNeverMovesWork() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await store.writeTokenEvents([event(session: "parent", key: "k", project: worktree,
                                                at: 1_000)])
        // The fork's own first turn had no folder.
        try await store.writeTokenEvents([event(session: "fork", key: "own", project: nil,
                                                at: 1_100)])
        try await store.writeTokenEvents([event(session: "fork", key: "k", project: worktree,
                                                root: repo, at: 1_000)])
        var fork = try await row(store, "fork")
        XCTAssertNil(fork?.project, "a copied request never fills the fork's folder")
        XCTAssertNil(fork?.root)
        let parent = try await row(store, "parent")
        XCTAssertEqual(parent?.project, worktree)
        XCTAssertNil(parent?.root, "the copy under another session never fills the parent")
        let value6 = try await eventCount(store)
        XCTAssertEqual(value6, 2)

        // A fork whose own folder is the same gets the root, and the tokens stay put.
        try await store.writeTokenEvents([event(session: "fork2", key: "own2", project: worktree,
                                                at: 1_200)])
        try await store.writeTokenEvents([event(session: "fork2", key: "k", project: worktree,
                                                root: repo, at: 1_000)])
        fork = try await row(store, "fork2")
        XCTAssertEqual(fork?.root, repo)
        let value7 = try await eventCount(store)
        XCTAssertEqual(value7, 3)
    }

    func testARootWithoutAFolderIsNeverStored() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await store.writeTokenEvents([event(key: "k", project: nil, root: repo, at: 1_000)])
        let value8 = try await row(store, "s")?.root
        XCTAssertNil(value8)
    }

    // MARK: - Migration

    func testV31KeepsRawFoldersAndStartsEmpty() throws {
        try SQLiteStore.createDatabaseForTesting(path: dbPath, through: "v30_codex_week_reports") {
            try $0.execute(sql: """
                INSERT INTO local_sessions (session_id, tool, project, started_at, last_seen_at)
                VALUES ('a', 'claude', '/private/tmp/x', 100, 200),
                       ('b', 'codex', '/u/repo/.claude/worktrees/w', 100, 300)
                """)
        }
        _ = try SQLiteStore(path: dbPath)
        let pool = try DatabasePool(path: dbPath)
        defer { try? pool.close() }
        try pool.read { db in
            XCTAssertEqual(try String.fetchOne(
                db, sql: "SELECT value FROM settings WHERE key = 'schema_version'"), "31")
            XCTAssertEqual(try String.fetchAll(
                db, sql: "SELECT project FROM local_sessions ORDER BY session_id"),
                ["/private/tmp/x", "/u/repo/.claude/worktrees/w"])
            XCTAssertEqual(try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM local_sessions WHERE project_root IS NULL"), 2)
        }
    }

    // MARK: - Banners and receipts keep the raw folder

    func testTheCurrentSessionKeepsTheRawFolder() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await store.writeTokenEvents([
            event(key: "k", project: worktree, root: repo, at: 1_000)])
        let current = try await store.currentSession(
            tool: .claude, since: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(current?.project, worktree)
    }

    func testTheSessionReceiptKeepsTheRawFolder() async throws {
        let store = try SQLiteStore(path: dbPath)
        let old = Date().addingTimeInterval(-3 * 86_400).timeIntervalSince1970
        try await store.writeTokenEvents([event(key: "k", project: worktree, root: repo, at: old)])
        try await store.runRetentionCleanup()
        let receipt = try await store.withPool { pool in
            try pool.read { db in
                try String.fetchOne(db, sql: "SELECT project FROM session_summaries WHERE session_id = 's'")
            }
        }
        XCTAssertEqual(receipt, worktree)
    }

    // MARK: - Every usage read groups by the effective project

    func testHistoryReadsGroupByTheEffectiveProject() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await store.writeTokenEvents([
            event(session: "direct", key: "d", project: repo, at: 3_600),
            event(session: "wt", key: "w1", project: worktree, root: repo, at: 3_700),
            event(session: "wt", key: "w2", project: worktree, root: repo, at: 7_300),
            event(session: "scratch", key: "x", project: "/private/tmp/scratch", at: 3_800),
        ])
        let projects = try await store.projectTotals(tool: .claude, since: .distantPast)
        let byName = Dictionary(uniqueKeysWithValues: projects.map { ($0.project, $0) })
        XCTAssertEqual(byName[repo]?.sessionCount, 2)
        XCTAssertEqual(byName[repo]?.totals.inputTokens, 3_000)
        XCTAssertEqual(byName["/private/tmp/scratch"]?.sessionCount, 1)
        XCTAssertNil(byName[worktree])

        let hourly = try await store.hourlyProjectTotals(
            tool: .claude, since: .distantPast, until: Date(timeIntervalSince1970: 10_000))
        XCTAssertEqual(Set(hourly.map(\.project)), [repo, "/private/tmp/scratch"])
        XCTAssertEqual(hourly.filter { $0.project == repo }.map(\.totals.inputTokens), [2_000, 1_000])

        let sessions = try await store.sessionTotals(tool: .claude, since: .distantPast)
        XCTAssertEqual(sessions.first { $0.sessionId == "wt" }?.project, repo)
        XCTAssertEqual(sessions.first { $0.sessionId == "direct" }?.project, repo)
    }
}
