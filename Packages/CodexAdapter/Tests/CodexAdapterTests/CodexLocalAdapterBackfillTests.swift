import XCTest
import SQLite3
import KvotarCore
@testable import CodexAdapter

/// STEP_95 backfill through the real Codex adapter: a whole session file that was never watched
/// (10 such files were missing on the dogfood machine) is swept with its originator resolved
/// from the `session_meta` first line — the sweep cannot rely on the live watcher's discovery
/// pass having seen the file.
final class CodexLocalAdapterBackfillTests: XCTestCase {

    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aptest-codex-backfill-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: root.appendingPathComponent("sessions", isDirectory: true),
            withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        root = nil
        super.tearDown()
    }

    private let sessionMeta =
        #"{"type":"session_meta","payload":{"originator":"codex_cli_rs","source":"cli"}}"# + "\n"

    private func tokenLine(timestamp: String, total: Int) -> String {
        #"{"type":"response_item","timestamp":"\#(timestamp)","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":30,"output_tokens":10,"cached_input_tokens":0,"reasoning_output_tokens":0,"total_tokens":\#(total)}}}}"# + "\n"
    }

    func testWholeUnwatchedFileIsSweptWithOriginatorResolved() async throws {
        let file = root.appendingPathComponent("sessions/rollout-2026-06-01.jsonl")
        try Data((sessionMeta
                  + tokenLine(timestamp: "2026-06-01T10:05:00Z", total: 40)
                  + tokenLine(timestamp: "2026-06-01T10:06:00Z", total: 41)).utf8)
            .write(to: file)

        actor Collector {
            private(set) var events: [TokenEvent] = []
            func add(_ batch: [TokenEvent]) -> JSONLBackfillReader.WriteCounts {
                events.append(contentsOf: batch)
                return .init(inserted: batch.count,
                             insertedTokens: batch.reduce(0) { $0 + $1.inputTokens + $1.outputTokens })
            }
        }
        let collector = Collector()

        // No `startWatching()` — the sweep must resolve everything itself.
        let adapter = CodexLocalAdapter(roots: [root], metadataReader: .isolated())
        let summary = await adapter.backfillEvents(since: .distantPast) { events in
            await collector.add(events)
        }

        XCTAssertEqual(summary.filesScanned, 1)
        XCTAssertEqual(summary.eventsParsed, 2)
        XCTAssertEqual(summary.eventsInserted, 2)
        XCTAssertEqual(summary.insertedTokens, 80)

        let events = await collector.events
        XCTAssertEqual(events.count, 2)
        for event in events {
            XCTAssertEqual(event.tool, .codex)
            XCTAssertEqual(event.sessionId, "rollout-2026-06-01",
                           "session identity is the file basename (§17.1)")
            XCTAssertEqual(event.surfaceBucket, "CLI",
                           "originator must resolve from the session_meta first line")
            XCTAssertEqual(event.originator, "codex_cli_rs")
        }
        XCTAssertEqual(Set(events.map(\.dedupKey)).count, 2,
                       "dedup keys keep the basename_timestamp_total format")
        XCTAssertTrue(events.allSatisfy { $0.dedupKey.hasPrefix("rollout-2026-06-01_") })
    }

    // MARK: - Session owners (decision record 0006)

    private let personal = AccountKey.identified(
        tool: .codex, userId: "user-synthetic-0001",
        workspaceId: "00000000-0000-4000-8000-0000000000a1")
    private let business = AccountKey.identified(
        tool: .codex, userId: "user-synthetic-0001",
        workspaceId: "00000000-0000-4000-8000-0000000000b2")

    /// Copies a fixture into the sessions tree as `name.jsonl`, optionally dated long ago.
    @discardableResult
    private func place(_ fixture: String, as name: String, modified: Date? = nil) throws -> URL {
        let source = try XCTUnwrap(Bundle.module.url(forResource: fixture, withExtension: "jsonl"))
        let target = root.appendingPathComponent("sessions/\(name).jsonl")
        try FileManager.default.copyItem(at: source, to: target)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified],
                                                  ofItemAtPath: target.path)
        }
        return target
    }

    private actor OwnerCollector {
        private(set) var owners: [String: AccountKey] = [:]
        private(set) var calls = 0
        var failCall: Int?
        init(failCall: Int? = nil) { self.failCall = failCall }
        func add(_ batch: [String: AccountKey]) -> Bool {
            calls += 1
            if calls == failCall { return false }
            owners.merge(batch) { first, _ in first }
            return true
        }
    }

    /// Every file is visited whatever its age; a tagged file gives its session's account, an
    /// untagged one gives nothing, and a file with no complete first line is skipped without
    /// keeping the pass from being done.
    func testPassReadsEveryFileAndSkipsUntaggedOnes() async throws {
        try place("codex_local_tagged_personal", as: "rollout-p",
                  modified: Date(timeIntervalSince1970: 1_000_000))
        try place("codex_local_tagged_business", as: "rollout-b")
        try place("codex_local_untagged", as: "rollout-u")
        try Data(#"{"type":"session_meta""#.utf8)
            .write(to: root.appendingPathComponent("sessions/rollout-partial.jsonl"))

        let collector = OwnerCollector()
        let adapter = CodexLocalAdapter(roots: [root], metadataReader: .isolated())
        let summary = await adapter.sessionOwners(batchSize: 1) { await collector.add($0) }

        XCTAssertEqual(summary.filesScanned, 4)
        XCTAssertEqual(summary.filesEmpty, 1)
        XCTAssertEqual(summary.filesUnreadable, 0)
        XCTAssertEqual(summary.filesTagged, 2)
        XCTAssertTrue(summary.allWritten)
        XCTAssertTrue(summary.complete)
        let owners = await collector.owners
        XCTAssertEqual(owners, ["rollout-p": personal, "rollout-b": business])
    }

    // MARK: Files that move, vanish or cannot be read

    private var sessions: URL { root.appendingPathComponent("sessions") }
    private var archived: URL { root.appendingPathComponent("archived_sessions") }

    /// A rollout archived between the listing and its read is read where it now is.
    func testFileArchivedMidPassIsReadWhereItNowIs() async throws {
        try FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)
        try place("codex_local_tagged_personal", as: "rollout-p")
        let (from, to) = (sessions.appendingPathComponent("rollout-p.jsonl"),
                          archived.appendingPathComponent("rollout-p.jsonl"))
        let collector = OwnerCollector()
        let adapter = CodexLocalAdapter(roots: [sessions, archived], metadataReader: .isolated())
        let summary = await adapter.sessionOwners(beforeRead: { path in
            // The listing may name the folder through its resolved path: match the name.
            if path.hasSuffix("/sessions/rollout-p.jsonl") {
                try? FileManager.default.moveItem(at: from, to: to)
            }
        }) { await collector.add($0) }

        XCTAssertFalse(FileManager.default.fileExists(atPath: from.path), "the file was moved")
        XCTAssertEqual(summary.filesUnreadable, 0)
        XCTAssertEqual(summary.filesGone, 0)
        XCTAssertTrue(summary.complete)
        let owners = await collector.owners
        XCTAssertEqual(owners, ["rollout-p": personal])
    }

    /// A file deleted between the listing and its read is gone from both roots: nothing to read,
    /// and the pass is still done.
    func testFileGoneFromBothRootsLetsThePassFinish() async throws {
        try place("codex_local_tagged_personal", as: "rollout-p")
        let file = sessions.appendingPathComponent("rollout-p.jsonl")
        let adapter = CodexLocalAdapter(roots: [sessions, archived], metadataReader: .isolated())
        let summary = await adapter.sessionOwners(beforeRead: { path in
            if path.hasSuffix("/sessions/rollout-p.jsonl") {
                try? FileManager.default.removeItem(at: file)
            }
        }) { _ in true }

        XCTAssertEqual(summary.filesGone, 1)
        XCTAssertEqual(summary.filesUnreadable, 0)
        XCTAssertTrue(summary.complete)
    }

    /// A file that exists and cannot be opened leaves the pass to run again.
    func testFileThatCannotBeOpenedKeepsThePassOpen() async throws {
        let file = try place("codex_local_tagged_personal", as: "rollout-p")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644],
                                                   ofItemAtPath: file.path)
        }
        let adapter = CodexLocalAdapter(roots: [sessions, archived], metadataReader: .isolated())
        let summary = await adapter.sessionOwners { _ in true }

        XCTAssertEqual(summary.filesUnreadable, 1)
        XCTAssertFalse(summary.complete)
    }

    /// A rollout still in its place and unreadable is not stood in for by a copy of the same
    /// name under the other root: the pass stays open.
    func testUnreadableFileStillInPlaceKeepsThePassOpenBesideACopy() async throws {
        let file = try place("codex_local_tagged_personal", as: "rollout-p")
        try FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: file,
                                         to: archived.appendingPathComponent("rollout-p.jsonl"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644],
                                                   ofItemAtPath: file.path)
        }
        let adapter = CodexLocalAdapter(roots: [sessions, archived], metadataReader: .isolated())
        let summary = await adapter.sessionOwners { _ in true }
        XCTAssertEqual(summary.filesUnreadable, 1)
        XCTAssertFalse(summary.complete)
    }

    /// A root that does not exist holds nothing and is fine; one that exists and cannot be listed
    /// leaves the pass to run again.
    func testMissingRootIsFineUnlistableRootIsNot() async throws {
        try place("codex_local_tagged_personal", as: "rollout-p")
        let missing = root.appendingPathComponent("no-such-root")
        var adapter = CodexLocalAdapter(roots: [sessions, missing], metadataReader: .isolated())
        var summary = await adapter.sessionOwners { _ in true }
        XCTAssertFalse(summary.listingFailed)
        XCTAssertTrue(summary.complete)

        let locked = root.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                   ofItemAtPath: locked.path)
        }
        adapter = CodexLocalAdapter(roots: [sessions, locked], metadataReader: .isolated())
        summary = await adapter.sessionOwners { _ in true }
        XCTAssertTrue(summary.listingFailed)
        XCTAssertFalse(summary.complete)
    }

    /// A root whose parent cannot be entered is not "absent": it could not be looked up, so
    /// the listing failed and the pass stays open.
    func testRootBehindAParentThatCannotBeEnteredIsAFailedListing() async throws {
        try place("codex_local_tagged_personal", as: "rollout-p")
        let parent = root.appendingPathComponent("closed-parent")
        let behind = parent.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: behind, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: parent.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                   ofItemAtPath: parent.path)
        }
        let adapter = CodexLocalAdapter(roots: [sessions, behind], metadataReader: .isolated())
        let summary = await adapter.sessionOwners { _ in true }
        XCTAssertTrue(summary.listingFailed)
        XCTAssertFalse(summary.complete)
    }

    /// One failed batch marks the pass incomplete, so its completion is not recorded.
    func testPassStampsOnlyAfterAllReadableFiles() async throws {
        try place("codex_local_tagged_personal", as: "rollout-p")
        try place("codex_local_tagged_business", as: "rollout-b")
        let adapter = CodexLocalAdapter(roots: [root], metadataReader: .isolated())

        let failing = OwnerCollector(failCall: 1)
        let failed = await adapter.sessionOwners(batchSize: 1) { await failing.add($0) }
        XCTAssertFalse(failed.allWritten)

        let clean = OwnerCollector()
        let complete = await adapter.sessionOwners(batchSize: 1) { await clean.add($0) }
        XCTAssertTrue(complete.allWritten)
        let owners = await clean.owners
        XCTAssertEqual(owners.count, 2)
    }

    /// A session whose events are all stored never reaches the session upsert again (its
    /// duplicates are skipped first), so only the pass can give it an owner.
    func testFullyStoredSessionGetsOwnerFromMetadataPass() async throws {
        try place("codex_local_tagged_personal", as: "rollout-p")
        try place("codex_local_untagged", as: "rollout-u")
        let dbPath = root.appendingPathComponent("kvotar.sqlite").path
        let store = try SQLiteStore(path: dbPath)
        let adapter = CodexLocalAdapter(roots: [root], metadataReader: .isolated())

        // As a build from before accounts were stored left it: events without their account.
        _ = await adapter.backfillEvents(since: .distantPast) { events in
            let untagged = events.map { var event = $0; event.accountKey = nil; return event }
            return try? await store.backfillTokenEvents(untagged)
        }
        // The ordinary backfill sees only duplicates and leaves the session as it is.
        _ = await adapter.backfillEvents(since: .distantPast) { events in
            try? await store.backfillTokenEvents(events)
        }
        let before = try owners(dbPath)
        XCTAssertEqual(before, ["rollout-p": nil, "rollout-u": nil])

        let summary = await adapter.sessionOwners { owners in
            (try? await store.setSessionOwners(tool: .codex, owners: owners)) != nil
        }
        XCTAssertTrue(summary.allWritten)
        let after = try owners(dbPath)
        XCTAssertEqual(after, ["rollout-p": personal.rawValue, "rollout-u": nil],
                       "the untagged session stays unassigned")
        let tokens = try query(dbPath, """
            SELECT SUM(input_tokens + output_tokens) FROM local_usage_events
            """).first?[0].flatMap { Int($0) }
        XCTAssertEqual(tokens, 75, "no token count moves")
    }

    private func owners(_ dbPath: String) throws -> [String: String?] {
        var result: [String: String?] = [:]
        for row in try query(dbPath, """
            SELECT session_id, account_key FROM local_sessions WHERE tool = 'codex'
            """) {
            result[row[0] ?? ""] = .some(row[1])
        }
        return result
    }

    /// Rows of a read-only query, every value as text (test targets cannot share the
    /// store's own database library).
    private func query(_ dbPath: String, _ sql: String) throws -> [[String?]] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            throw NSError(domain: "sqlite", code: 1)
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw NSError(domain: "sqlite", code: 2)
        }
        defer { sqlite3_finalize(statement) }
        var rows: [[String?]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append((0..<sqlite3_column_count(statement)).map { i in
                sqlite3_column_text(statement, i).map { String(cString: $0) }
            })
        }
        return rows
    }
}
