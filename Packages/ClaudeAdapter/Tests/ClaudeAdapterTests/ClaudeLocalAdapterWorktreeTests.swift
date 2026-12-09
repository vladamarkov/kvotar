import XCTest
import KvotarCore
@testable import ClaudeAdapter

/// The live worktree rule on the Claude side ([local usage](docs/spec/local-usage.md#worktrees)):
/// which requests cause a pointer read, how many, and which events carry the repository. A
/// counting reader stands in for the pointer file; no folder here exists on disk.
final class ClaudeLocalAdapterWorktreeTests: XCTestCase {

    /// Counts reads per folder and answers from a table.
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

    private let worktree = "/private/tmp/kvotar-factory/item-12"
    private let other = "/private/tmp/kvotar-factory/item-13"
    private let made = Date().addingTimeInterval(-3_600)

    private func pointer(_ root: String, at: Date? = nil) -> WorktreePointerObservation {
        WorktreePointerObservation(root: root, modifiedAt: at ?? made, changedAt: at ?? made)
    }

    private func adapter(_ reads: Reads, root: URL? = nil) -> ClaudeLocalAdapter {
        ClaudeLocalAdapter(root: root ?? URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"),
                           worktreeRoots: WorktreeRootCache(read: { reads.read($0) }))
    }

    private static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    private func line(session: String = "S", request: String, folder: String,
                      at: Date?) -> String {
        let time = at.map { #","timestamp":"\#(Self.iso($0))""# } ?? ""
        return #"{"type":"assistant","sessionId":"\#(session)","requestId":"\#(request)","cwd":"\#(folder)"\#(time),"isSidechain":false,"message":{"id":"m-\#(request)","model":"claude-sonnet-4-6","usage":{"input_tokens":100,"output_tokens":50}}}"# + "\n"
    }

    private func parse(_ adapter: ClaudeLocalAdapter, _ lines: String) async -> [TokenEvent] {
        await adapter.parseEvents(Data(lines.utf8), path: "/nonexistent/proj/session.jsonl")
    }

    func testOneReadPerSessionAndFolder() async {
        let reads = Reads([worktree: pointer("/u/repo")])
        let a = adapter(reads)
        let first = await parse(a, line(request: "r1", folder: worktree, at: Date().addingTimeInterval(-60)))
        let second = await parse(a, line(request: "r2", folder: worktree, at: Date().addingTimeInterval(-30)))
        XCTAssertEqual((first + second).map(\.projectRoot), ["/u/repo", "/u/repo"])
        XCTAssertEqual(reads.folders, [worktree])
    }

    func testTwoFoldersInOneSessionAreTwoReadsAndTheWinningFolderKeepsItsRoot() async throws {
        let reads = Reads([worktree: pointer("/u/repo"), other: pointer("/u/repo2")])
        let a = adapter(reads)
        let events = await parse(a,
            line(request: "r1", folder: worktree, at: Date().addingTimeInterval(-120))
            + line(request: "r2", folder: other, at: Date().addingTimeInterval(-60)))
        XCTAssertEqual(events.map(\.projectRoot), ["/u/repo", "/u/repo2"])
        XCTAssertEqual(reads.folders, [worktree, other])

        let dbPath = NSTemporaryDirectory().appending("kvotar-claude-wt-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(atPath: dbPath) }
        let store = try SQLiteStore(path: dbPath)
        try await store.writeTokenEvents(events)
        let totals = try await store.projectTotals(tool: .claude, since: .distantPast)
        XCTAssertEqual(totals.map(\.project), ["/u/repo"], "the earliest folder's root wins")
    }

    func testTwoSessionsReusingOnePathAreReadApart() async {
        let reads = Reads([worktree: pointer("/u/repo")])
        let a = adapter(reads)
        _ = await parse(a, line(session: "A", request: "r1", folder: worktree, at: Date().addingTimeInterval(-60)))
        _ = await parse(a, line(session: "B", request: "r2", folder: worktree, at: Date().addingTimeInterval(-30)))
        XCTAssertEqual(reads.folders, [worktree, worktree])
    }

    /// A newly discovered file is read from its start: its old requests are not live.
    func testOldRequestsCauseNoRead() async {
        let reads = Reads([worktree: pointer("/u/repo")])
        let events = await parse(adapter(reads),
            line(request: "r1", folder: worktree, at: Date().addingTimeInterval(-3 * 3_600))
            + line(request: "r2", folder: worktree, at: Date().addingTimeInterval(-16 * 60)))
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events.map(\.projectRoot), [nil, nil])
        XCTAssertEqual(reads.folders, [])
    }

    /// An undated line (stamped with the read time), a stale dated line and a live dated line in
    /// one batch: only the live one causes a read and carries the root.
    func testOnlyALiveDatedRequestGetsARoot() async {
        let reads = Reads([worktree: pointer("/u/repo")])
        let events = await parse(adapter(reads),
            line(request: "undated", folder: worktree, at: nil)
            + line(request: "stale", folder: worktree, at: Date().addingTimeInterval(-20 * 60))
            + line(request: "live", folder: worktree, at: Date().addingTimeInterval(-60)))
        XCTAssertEqual(events.map(\.projectRoot), [nil, nil, "/u/repo"])
        XCTAssertEqual(events.map(\.inputTokens), [100, 100, 100], "token output is unchanged")
        XCTAssertEqual(reads.folders.count, 1)
    }

    func testAFutureRequestCausesNoRead() async {
        let reads = Reads([worktree: pointer("/u/repo")])
        let events = await parse(adapter(reads),
            line(request: "r1", folder: worktree, at: Date().addingTimeInterval(600)))
        XCTAssertNil(events.first?.projectRoot)
        XCTAssertEqual(reads.folders, [])
    }

    func testAnOrdinaryFolderCausesNoRead() async {
        let reads = Reads([:])
        let events = await parse(adapter(reads),
            line(request: "r1", folder: "/Users/x/Documents/repo", at: Date().addingTimeInterval(-60)))
        XCTAssertNil(events.first?.projectRoot)
        XCTAssertEqual(reads.folders, [])
    }

    /// Session A worked in a temp folder; the worktree was then made at the same path, and
    /// Kvotar read A's request only afterwards. A gets no root; the new session's request does.
    func testARequestOlderThanThePointerGetsNoRoot() async {
        let replacedAt = Date().addingTimeInterval(-120)
        let reads = Reads([worktree: pointer("/u/repo", at: replacedAt)])
        let a = adapter(reads)
        let old = await parse(a, line(session: "A", request: "a", folder: worktree,
                                      at: replacedAt.addingTimeInterval(-60)))
        let new = await parse(a, line(session: "B", request: "b", folder: worktree,
                                      at: replacedAt.addingTimeInterval(60)))
        XCTAssertNil(old.first?.projectRoot)
        XCTAssertEqual(new.first?.projectRoot, "/u/repo")
    }

    func testTheBackfillNeverReads() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-wt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("proj"),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(line(request: "r1", folder: worktree, at: Date().addingTimeInterval(-30)).utf8)
            .write(to: root.appendingPathComponent("proj/session.jsonl"))
        let reads = Reads([worktree: pointer("/u/repo")])
        let seen = Seen()
        let summary = await adapter(reads, root: root).backfillEvents(since: .distantPast) { events in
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

    /// The stored root outlives the worktree folder and the app run: a new adapter whose read
    /// finds nothing (the folder is gone) leaves the stored root as it was.
    func testAStoredRootSurvivesARestartAfterTheFolderIsGone() async throws {
        let dbPath = NSTemporaryDirectory().appending("kvotar-claude-wt-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(atPath: dbPath) }
        let store = try SQLiteStore(path: dbPath)
        let before = await parse(adapter(Reads([worktree: pointer("/u/repo")])),
                                 line(request: "r1", folder: worktree, at: Date().addingTimeInterval(-120)))
        try await store.writeTokenEvents(before)

        let afterReads = Reads([:])
        let after = await parse(adapter(afterReads),
                                line(request: "r2", folder: worktree, at: Date().addingTimeInterval(-60)))
        XCTAssertNil(after.first?.projectRoot)
        XCTAssertEqual(afterReads.folders, [worktree], "a restart may read once more")
        try await store.writeTokenEvents(after)
        let totals = try await store.projectTotals(tool: .claude, since: .distantPast)
        XCTAssertEqual(totals.map(\.project), ["/u/repo"])
    }
}
