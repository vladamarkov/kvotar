import XCTest
import SQLite3
import KvotarCore
@testable import CodexAdapter

/// Compressed Codex sessions (`.jsonl.zst`) through the real adapter: the same session as its
/// plain file, its header and metadata from the same read, the owner pass, and the paths that
/// must not read archives (the live watcher, the account adapter's goal lookup). Every file is
/// synthetic; nothing under the real `~/.codex` is read.
final class CodexCompressedSessionTests: XCTestCase {

    private var root: URL!
    private var sessions: URL { root.appendingPathComponent("sessions") }
    private var archived: URL { root.appendingPathComponent("archived_sessions") }

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aptest-codex-zst-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        root = nil
        super.tearDown()
    }

    // MARK: Fixtures

    private let personal = AccountKey.identified(
        tool: .codex, userId: "user-synthetic-0001",
        workspaceId: "00000000-0000-4000-8000-0000000000a1")
    private let business = AccountKey.identified(
        tool: .codex, userId: "user-synthetic-0001",
        workspaceId: "00000000-0000-4000-8000-0000000000b2")

    private func header(workspace: String? = "00000000-0000-4000-8000-0000000000a1",
                        padding: Int = 0) -> String {
        let tag = workspace.map {
            #","creator_user_id":"user-synthetic-0001","creator_account_id":"\#($0)""#
        } ?? ""
        let pad = padding > 0 ? #","instructions":"\#(String(repeating: "i", count: padding))""# : ""
        return #"{"timestamp":"2026-07-01T10:00:00.000Z","type":"session_meta","payload":{"id":"01900000-0000-7000-8000-0000000000c1","originator":"codex_cli_rs","source":"cli"\#(tag)\#(pad)}}"# + "\n"
    }

    private func turnContext(_ model: String, minute: Int) -> String {
        #"{"timestamp":"2026-07-01T10:\#(String(format: "%02d", minute)):00.000Z","type":"turn_context","payload":{"model":"\#(model)","cwd":"/synthetic/project"}}"# + "\n"
    }

    private func tokenLine(minute: Int, second: Int = 0, total: Int) -> String {
        let at = String(format: "2026-07-01T10:%02d:%02d.000Z", minute, second)
        return #"{"timestamp":"\#(at)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(total),"cached_input_tokens":0,"output_tokens":0,"reasoning_output_tokens":0,"total_tokens":\#(total)},"last_token_usage":{"input_tokens":10,"cached_input_tokens":0,"output_tokens":0,"reasoning_output_tokens":0,"total_tokens":10}}}}"# + "\n"
    }

    private let quota429Line =
        #"{"type":"event_msg","timestamp":"2026-07-01T10:06:00Z","payload":{"type":"error","message":"Rate limit exceeded (429): usage_limit_reached"}}"# + "\n"

    private actor Collector {
        private(set) var events: [TokenEvent] = []
        var onFirstWrite: (@Sendable () -> Void)?
        func set(onFirstWrite: @escaping @Sendable () -> Void) { self.onFirstWrite = onFirstWrite }
        func add(_ batch: [TokenEvent]) -> JSONLBackfillReader.WriteCounts {
            onFirstWrite?()
            onFirstWrite = nil
            events.append(contentsOf: batch)
            return .init(inserted: batch.count, insertedTokens: batch.count)
        }
    }

    private func backfill(_ adapter: CodexLocalAdapter, since: Date = .distantPast,
                          compressedSince: Date? = nil,
                          into collector: Collector) async -> JSONLBackfillReader.Summary {
        await adapter.backfillEvents(since: since, compressedSince: compressedSince) {
            await collector.add($0)
        }
    }

    // MARK: Interop

    /// A file made by the stock `zstd` tool at level 3 with its size in the header, as Codex
    /// writes it, decodes to the same events as the plain file it was made from.
    func testStockToolFixtureDecodesToThePlainFilesEvents() async throws {
        let plain = try XCTUnwrap(Bundle.module.url(forResource: "codex_local_compressed",
                                                    withExtension: "jsonl"))
        let archive = try XCTUnwrap(Bundle.module.url(forResource: "codex_local_compressed.jsonl",
                                                      withExtension: "zst"))
        try FileManager.default.copyItem(
            at: plain, to: sessions.appendingPathComponent("rollout-interop.jsonl"))
        try FileManager.default.copyItem(
            at: archive, to: archived.appendingPathComponent("rollout-interop.jsonl.zst"))

        let fromPlain = Collector()
        let fromArchive = Collector()
        let plainSummary = await backfill(
            CodexLocalAdapter(roots: [sessions], metadataReader: .isolated()), into: fromPlain)
        let archiveSummary = await backfill(
            CodexLocalAdapter(roots: [archived], metadataReader: .isolated()), into: fromArchive)

        let plainEvents = await fromPlain.events
        let archiveEvents = await fromArchive.events
        XCTAssertEqual(plainEvents.count, 120)
        XCTAssertEqual(archiveEvents.map(\.dedupKey), plainEvents.map(\.dedupKey))
        XCTAssertEqual(archiveEvents.map(\.model), plainEvents.map(\.model))
        XCTAssertEqual(archiveEvents.map(\.sessionId), plainEvents.map(\.sessionId))
        XCTAssertTrue(archiveEvents.allSatisfy { $0.accountKey == personal })
        XCTAssertEqual(archiveSummary.files.map(\.end), [.clean])
        XCTAssertTrue(plainSummary.complete && archiveSummary.complete)
    }

    // MARK: Nothing counts twice

    /// Rows stored from the plain file before the upgrade, under today's id rule (an odd name
    /// included), are the rows the archive gives: it is parsed, and nothing is inserted again.
    func testArchiveReplacingThePlainFileInsertsNothing() async throws {
        let store = try SQLiteStore(path: root.appendingPathComponent("kvotar.db").path)
        let name = "rollout-2026-07-01.jsonl.b"
        let text = header() + turnContext("gpt-a", minute: 1)
            + tokenLine(minute: 1, total: 10) + tokenLine(minute: 2, total: 20)
        let plainFile = sessions.appendingPathComponent("\(name).jsonl")
        try Data(text.utf8).write(to: plainFile)
        let write: @Sendable ([TokenEvent]) async -> JSONLBackfillReader.WriteCounts? = { events in
            try? await store.backfillTokenEvents(events)
        }
        let adapter = CodexLocalAdapter(roots: [sessions], metadataReader: .isolated())
        let first = await adapter.backfillEvents(since: .distantPast, write: write)
        XCTAssertEqual(first.eventsInserted, 2)
        let keysBefore = storedKeys()

        try FileManager.default.removeItem(at: plainFile)
        try ZstdTestFrame.make(text).write(to: sessions.appendingPathComponent("\(name).jsonl.zst"))
        let second = await CodexLocalAdapter(roots: [sessions], metadataReader: .isolated())
            .backfillEvents(since: .distantPast, write: write)
        XCTAssertEqual(second.eventsParsed, 2, "the archive is read")
        XCTAssertEqual(second.eventsInserted, 0, "and nothing in it is new")
        XCTAssertEqual(storedKeys(), keysBefore)
        XCTAssertEqual(keysBefore.count, 2)
        XCTAssertEqual(Set(keysBefore.map { $0[0] }), ["rollout-2026-07-01.b"],
                       "the id rule is today's, for both forms")
        XCTAssertEqual(CodexLocalAdapter.sessionId(forFilePath: "/x/\(name).jsonl.zst"),
                       CodexLocalAdapter.sessionId(forFilePath: "/x/\(name).jsonl"))
    }

    /// Every stored (session id, dedup key), read straight from the database file.
    private func storedKeys() -> [[String]] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(root.appendingPathComponent("kvotar.db").path, &db,
                              SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT session_id, dedup_key FROM local_usage_events ORDER BY dedup_key",
                           -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        var rows: [[String]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append([String(cString: sqlite3_column_text(statement, 0)),
                         String(cString: sqlite3_column_text(statement, 1))])
        }
        return rows
    }

    // MARK: First install: header, metadata and models from the archive

    private func stateDatabase(rows: [(path: String, model: String)]) throws -> URL {
        let path = root.appendingPathComponent("state_5.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        var sql = """
            CREATE TABLE threads (id TEXT PRIMARY KEY, rollout_path TEXT, model TEXT, cwd TEXT,
                                  source TEXT, git_branch TEXT);
            """
        for (index, row) in rows.enumerated() {
            sql += "INSERT INTO threads VALUES ('t\(index)', '\(row.path)', '\(row.model)', "
                + "'/synthetic/project', 'cli', NULL);"
        }
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        return path
    }

    /// An archive read on a first install: the project and the fallback model come from the
    /// thread row recorded under the plain path, the owner, originator and surface from its
    /// header, the model from its `turn_context` lines; a second read from byte 0 starts again
    /// with the fallback model, not the one the first read ended on.
    func testArchiveOnFirstInstallGetsMetadataHeaderAndModels() async throws {
        let walk = SessionFile.walkRoot(sessions)
        let plainPath = walk.appendingPathComponent("rollout-m.jsonl").path
        let state = try stateDatabase(rows: [(plainPath, "gpt-db")])
        let text = header() + tokenLine(minute: 1, total: 10)
            + turnContext("gpt-a", minute: 2) + tokenLine(minute: 2, total: 20)
            + turnContext("gpt-b", minute: 3) + tokenLine(minute: 3, total: 30)
        try ZstdTestFrame.make(text).write(to: URL(fileURLWithPath: plainPath + ".zst"))
        let adapter = CodexLocalAdapter(
            roots: [sessions],
            metadataReader: CodexSQLiteMetadataReader(
                statePath: state, goalsPath: root.appendingPathComponent("goals_1.sqlite")))

        for pass in 1...2 {
            let collector = Collector()
            _ = await backfill(adapter, into: collector)
            let events = await collector.events
            XCTAssertEqual(events.map(\.model), ["gpt-db", "gpt-a", "gpt-b"], "pass \(pass)")
            for event in events {
                XCTAssertEqual(event.project, "/synthetic/project")
                XCTAssertEqual(event.accountKey, personal)
                XCTAssertEqual(event.originator, "codex_cli_rs")
                XCTAssertEqual(event.surfaceBucket, "CLI")
                XCTAssertEqual(event.sessionId, "rollout-m")
            }
        }
    }

    /// The header is taken from the bytes being read: a file removed while it is read still
    /// gives every one of its events the owner and surface its first line named.
    func testHeaderComesFromTheSameRead() async throws {
        var text = header(workspace: "00000000-0000-4000-8000-0000000000b2")
        for index in 0..<2500 {
            text += tokenLine(minute: index / 60 % 60, second: index % 60, total: 10 * (index + 1))
        }
        let file = sessions.appendingPathComponent("rollout-h.jsonl.zst")
        try ZstdTestFrame.make(text).write(to: file)
        let collector = Collector()
        await collector.set(onFirstWrite: { try? FileManager.default.removeItem(at: file) })
        let summary = await backfill(
            CodexLocalAdapter(roots: [sessions], metadataReader: .isolated()), into: collector)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let events = await collector.events
        XCTAssertEqual(events.count, 2500)
        XCTAssertTrue(events.allSatisfy { $0.accountKey == business && $0.surfaceBucket == "CLI" })
        XCTAssertEqual(summary.files.map(\.end), [.clean])
    }

    /// A tagged header that ends just past the 1 MiB header limit is no header, for a session
    /// the backfill inserts and for one the owner pass reads.
    func testHeaderPastTheLimitGivesNoOwner() async throws {
        let long = header(padding: SessionFile.headerLimit)
        XCTAssertGreaterThan(long.utf8.count, SessionFile.headerLimit)
        try ZstdTestFrame.make(long + tokenLine(minute: 1, total: 10))
            .write(to: sessions.appendingPathComponent("rollout-long.jsonl.zst"))
        let adapter = CodexLocalAdapter(roots: [sessions], metadataReader: .isolated())
        let collector = Collector()
        _ = await backfill(adapter, into: collector)
        let events = await collector.events
        XCTAssertEqual(events.count, 1)
        XCTAssertNil(events.first?.accountKey)
        XCTAssertEqual(events.first?.surfaceBucket, CodexJSONLParser.surfaceUnknown)

        let owners = OwnerLog()
        let summary = await adapter.sessionOwners { await owners.add($0) }
        let found = await owners.owners
        XCTAssertTrue(found.isEmpty)
        XCTAssertTrue(summary.complete)
    }

    // MARK: The owner pass

    private actor OwnerLog {
        private(set) var owners: [String: AccountKey] = [:]
        func add(_ batch: [String: AccountKey]) -> Bool {
            owners.merge(batch) { first, _ in first }
            return true
        }
    }

    /// Archives are read for their owner: an archive alone, an archive whose tail is damaged
    /// (its header is whole), and both forms present (the plain file is read). An archive
    /// damaged before its first line ends has no header, like an untagged file, and does not
    /// keep the pass open.
    func testOwnerPassReadsArchives() async throws {
        try ZstdTestFrame.make(header() + tokenLine(minute: 1, total: 10))
            .write(to: sessions.appendingPathComponent("rollout-z.jsonl.zst"))
        let damagedTail = ZstdTestFrame.make(
            header(workspace: "00000000-0000-4000-8000-0000000000b2")
            + String(repeating: tokenLine(minute: 1, total: 10), count: 2000))
        try damagedTail.prefix(damagedTail.count - 500)
            .write(to: archived.appendingPathComponent("rollout-t.jsonl.zst"))
        try Data(header().utf8).write(to: sessions.appendingPathComponent("rollout-both.jsonl"))
        try ZstdTestFrame.make(header(workspace: "00000000-0000-4000-8000-0000000000b2"))
            .write(to: sessions.appendingPathComponent("rollout-both.jsonl.zst"))
        let damagedHead = ZstdTestFrame.make(header(padding: 300_000))
        try damagedHead.prefix(100_000)
            .write(to: sessions.appendingPathComponent("rollout-d.jsonl.zst"))

        let owners = OwnerLog()
        let summary = await CodexLocalAdapter(roots: [sessions, archived],
                                              metadataReader: .isolated())
            .sessionOwners { await owners.add($0) }
        let found = await owners.owners
        XCTAssertEqual(found, ["rollout-z": personal, "rollout-t": business,
                               "rollout-both": personal])
        XCTAssertEqual(summary.filesScanned, 4, "one entry per session")
        XCTAssertEqual(summary.filesUnreadable, 0)
        XCTAssertTrue(summary.complete, "a damaged header is permanent: the pass finishes")
    }

    /// An archive restored to its plain name between the listing and the read is read under
    /// its new name.
    func testOwnerPassFollowsAnArchiveRestoredMidPass() async throws {
        let archive = sessions.appendingPathComponent("rollout-r.jsonl.zst")
        try ZstdTestFrame.make(header()).write(to: archive)
        let restored = sessions.appendingPathComponent("rollout-r.jsonl")
        let restoredText = Data(header().utf8)
        let owners = OwnerLog()
        let summary = await CodexLocalAdapter(roots: [sessions], metadataReader: .isolated())
            .sessionOwners(beforeRead: { path in
                if path.hasSuffix("rollout-r.jsonl.zst") {
                    try? FileManager.default.removeItem(at: archive)
                    try? restoredText.write(to: restored)
                }
            }) { await owners.add($0) }
        let found = await owners.owners
        XCTAssertEqual(found, ["rollout-r": personal])
        XCTAssertTrue(summary.complete)
    }

    /// An archive that cannot be opened keeps the pass open.
    func testUnreadableArchiveKeepsTheOwnerPassOpen() async throws {
        let archive = sessions.appendingPathComponent("rollout-u.jsonl.zst")
        try ZstdTestFrame.make(header()).write(to: archive)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: archive.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644],
                                                   ofItemAtPath: archive.path)
        }
        let summary = await CodexLocalAdapter(roots: [sessions], metadataReader: .isolated())
            .sessionOwners { _ in true }
        XCTAssertEqual(summary.filesUnreadable, 1)
        XCTAssertFalse(summary.complete)
    }

    // MARK: Paths that do not read archives

    private actor Signals {
        private(set) var batches: [[TokenEvent]] = []
        private(set) var deltas: [LocalDeltaSignal] = []
        private(set) var writes: [LocalWrite] = []
        func add(_ batch: [TokenEvent]) { batches.append(batch) }
        func add(_ delta: LocalDeltaSignal) { deltas.append(delta) }
        func add(_ write: LocalWrite) { writes.append(write) }
    }

    private func observe(_ adapter: CodexLocalAdapter, into signals: Signals) -> [Task<Void, Never>] {
        [Task { for await b in adapter.tokenEvents { await signals.add(b) } },
         Task { for await d in adapter.deltaSignals { await signals.add(d) } },
         Task { for await w in adapter.localWrites { await signals.add(w) } }]
    }

    /// The live watcher does not read archives: one appearing under either root gives no
    /// event, no write, no change signal and no limit observation, while a plain file beside it
    /// does.
    func testLiveWatcherIgnoresArchives() async throws {
        let plain = sessions.appendingPathComponent("rollout-live.jsonl")
        try Data(header().utf8).write(to: plain)
        let adapter = CodexLocalAdapter(roots: [sessions, archived], metadataReader: .isolated(),
                                        debounceInterval: .milliseconds(50))
        let signals = Signals()
        let observers = observe(adapter, into: signals)
        defer { observers.forEach { $0.cancel() } }
        await adapter.startWatching()

        let archiveText = header() + tokenLine(minute: 1, total: 10) + quota429Line
        for folder in [sessions, archived] {
            try ZstdTestFrame.make(archiveText)
                .write(to: folder.appendingPathComponent("rollout-old.jsonl.zst"))
        }
        let handle = try FileHandle(forWritingTo: plain)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(tokenLine(minute: 5, total: 50).utf8))
        try handle.close()
        for _ in 0..<40 {
            await adapter.flush()
            if !(await signals.batches).isEmpty { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        await adapter.flush()
        await adapter.stopWatching()

        let events = await signals.batches.flatMap { $0 }
        XCTAssertEqual(events.map(\.sessionId), ["rollout-live"], "the plain file is the control")
        let writes = await signals.writes
        XCTAssertFalse(writes.isEmpty)
        XCTAssertTrue(writes.allSatisfy { $0.sessionId == "rollout-live" })
        let deltas = await signals.deltas
        XCTAssertTrue(deltas.allSatisfy { $0.quota429Observations.isEmpty })
    }

    /// The backfill sends nothing on the live streams, even for an archive carrying a limit
    /// line and enough tokens to cross a burn tier.
    func testBackfillSendsNothingLive() async throws {
        var text = header()
        for index in 0..<50 { text += tokenLine(minute: index, total: 1_000_000 * (index + 1)) }
        text += quota429Line
        try ZstdTestFrame.make(text).write(to: sessions.appendingPathComponent("rollout-b.jsonl.zst"))
        let adapter = CodexLocalAdapter(roots: [sessions], metadataReader: .isolated())
        let signals = Signals()
        let observers = observe(adapter, into: signals)
        defer { observers.forEach { $0.cancel() } }
        let collector = Collector()
        let summary = await backfill(adapter, into: collector)
        XCTAssertEqual(summary.eventsParsed, 50)
        try await Task.sleep(nanoseconds: 200_000_000)
        let batches = await signals.batches
        let deltas = await signals.deltas
        let writes = await signals.writes
        XCTAssertTrue(batches.isEmpty)
        XCTAssertTrue(deltas.isEmpty)
        XCTAssertTrue(writes.isEmpty)
    }

    /// The account adapter's goal lookup reads plain files only, as before: a database path in
    /// either spelling that leads only to an archive names no owner, so an old goal of an
    /// archived session never sets the over-quota flag.
    func testGoalLookupDoesNotReadArchives() throws {
        let plainPath = sessions.appendingPathComponent("rollout-g.jsonl").path
        try ZstdTestFrame.make(header()).write(to: URL(fileURLWithPath: plainPath + ".zst"))
        let parser = CodexJSONLParser()
        XCTAssertNil(parser.sessionOwner(ofFileAtPath: plainPath))
        XCTAssertNil(parser.sessionOwner(ofFileAtPath: plainPath + ".zst"))
        try Data(header().utf8).write(to: URL(fileURLWithPath: plainPath))
        XCTAssertEqual(parser.sessionOwner(ofFileAtPath: plainPath), personal, "the control")
    }

    // MARK: The line limit is Codex's own

    /// A token line longer than the Codex line limit is skipped and counted; the next one is
    /// read.
    func testLineOverTheCodexLimitIsSkipped() async throws {
        let long = #"{"timestamp":"2026-07-01T10:01:30.000Z","type":"event_msg","payload":{"type":"token_count","pad":"\#(String(repeating: "p", count: 4000))"}}"# + "\n"
        try ZstdTestFrame.make(header() + tokenLine(minute: 1, total: 10) + long
                               + tokenLine(minute: 2, total: 20))
            .write(to: sessions.appendingPathComponent("rollout-l.jsonl.zst"))
        let collector = Collector()
        let summary = await backfill(
            CodexLocalAdapter(roots: [sessions], metadataReader: .isolated(),
                              backfillLineLimit: 1024), into: collector)
        let events = await collector.events
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(summary.linesOverLimit, 1)
        XCTAssertEqual(summary.files.first?.readWhole, false)
    }
}
