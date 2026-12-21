import XCTest
@testable import KvotarCore
import ClaudeAdapter
import CodexAdapter
import KvotarUI

/// The one-time import of Codex's past limit readings at the coordinator
/// (docs/spec/stops-and-plan-check.md, "Past limit readings"): once, with a range fixed by its first
/// start, nothing written on a failure, and a file that cannot be read left out only after three
/// imports met it. Everything is synthetic: a database and session folders in a temporary folder.
@MainActor
final class PastLimitImportCoordinatorTests: XCTestCase {

    // MARK: Doubles

    private actor ScriptedAdapter: AccountAdapter {
        func fetchQuotaSnapshot() async throws -> QuotaSnapshot {
            throw AccountAdapterError.setupRequired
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
    private var coordinator: PollCoordinator!

    private var sessions: URL { directory.appendingPathComponent("sessions") }
    private var archived: URL { directory.appendingPathComponent("archived_sessions") }

    /// The import's start on the first launch: now, to the second.
    private let start = Int(Date().timeIntervalSince1970)

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-past-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)
        store = try SQLiteStore(path: directory.appendingPathComponent("kvotar.sqlite").path)
        coordinator = makeCoordinator()
    }

    override func tearDown() async throws {
        // A folder left unreadable by a test must not keep the folder from being removed.
        try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                               ofItemAtPath: sessions.appendingPathComponent("locked").path)
        await SyntheticDatabaseTeardown.finish(coordinator: coordinator, store: store,
                                               directory: directory)
        coordinator = nil
        store = nil
    }

    private func makeCoordinator() -> PollCoordinator {
        let made = PollCoordinator(
            viewModel: AppViewModel(), store: store, notificationPresenter: SilentPresenter(),
            claude: ScriptedAdapter(), codex: ScriptedAdapter(), codexRPC: CodexRPCClient(),
            claudeLocal: ClaudeLocalAdapter(root: directory.appendingPathComponent("claude")),
            codexLocal: CodexLocalAdapter(
                roots: [sessions, archived],
                metadataReader: CodexSQLiteMetadataReader(
                    statePath: directory.appendingPathComponent("state.sqlite"),
                    goalsPath: directory.appendingPathComponent("goals.sqlite"))))
        let start = start
        made.clock = { Date(timeIntervalSince1970: TimeInterval(start)) }
        return made
    }

    // MARK: Session text

    private let user = "user-synthetic-0001"
    private let workspace = "00000000-0000-4000-8000-0000000000a1"
    private var owner: AccountKey {
        .identified(tool: .codex, userId: user, workspaceId: workspace)
    }

    private var header: String {
        #"{"timestamp":"2026-07-01T10:00:00.000Z","type":"session_meta","payload":{"originator":"codex_cli_rs","creator_user_id":"\#(user)","creator_account_id":"\#(workspace)"}}"# + "\n"
    }

    private func iso(_ unix: Int) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(unix)))
    }

    /// A limit line read at `at`, unix seconds.
    private func limitLine(at: Int, pct: Double = 30) -> String {
        #"{"timestamp":"\#(iso(at))","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":\#(pct),"window_minutes":300,"resets_at":\#(at + 3_000)},"plan_type":"synthplan"}}}"# + "\n"
    }

    @discardableResult
    private func session(_ name: String, _ lines: [String], in folder: URL? = nil) throws -> URL {
        let url = (folder ?? sessions).appendingPathComponent("\(name).jsonl")
        try (header + lines.joined()).write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func rows() async throws -> [PastLimitReading] {
        try await store.readPastLimitReadings(tool: .codex, account: owner)
    }

    private func setting(_ key: String) async throws -> String? {
        try await store.readSetting(key: key)
    }

    private func refuseSetting(_ key: String, _ refuse: Bool) async throws {
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: refuse ? """
                    CREATE TRIGGER refuse_setting BEFORE INSERT ON settings WHEN NEW.key = '\(key)'
                    BEGIN SELECT RAISE(ABORT, 'refused'); END
                    """ : "DROP TRIGGER refuse_setting")
            }
        }
    }

    private let doneKey = "past_limits_done_codex"
    private let startKey = "past_limits_started_codex"
    private let unreadableKey = "past_limits_unreadable_codex"

    // MARK: Once

    func testRunsOnce() async throws {
        try session("rollout-a", [limitLine(at: start - 86_400)])
        await coordinator.runCodexPastLimitImport()
        let first = try await rows()
        XCTAssertEqual(first.map(\.readAt), [start - 86_400])
        let done = try await setting(doneKey)
        XCTAssertEqual(done, String(start))

        try session("rollout-b", [limitLine(at: start - 2 * 86_400)])
        await coordinator.runCodexPastLimitImport()
        let second = try await rows()
        XCTAssertEqual(second, first, "a done import does not run again")
    }

    /// A written import tells an open History, once; a done import tells nothing.
    func testAWrittenImportRefreshesHistory() async throws {
        var told: [Tool] = []
        coordinator.onPastReadingsImported = { told.append($0) }
        try session("rollout-a", [limitLine(at: start - 86_400)])
        await coordinator.runCodexPastLimitImport()
        XCTAssertEqual(told, [.codex])
        await coordinator.runCodexPastLimitImport()
        XCTAssertEqual(told, [.codex])
    }

    func testNoStoredStartNoRun() async throws {
        try session("rollout-a", [limitLine(at: start - 86_400)])
        try await refuseSetting(startKey, true)
        var sweeps = 0
        coordinator.onCodexPastLimitSweepForTesting = { _ in sweeps += 1 }
        await coordinator.runCodexPastLimitImport()
        let none = try await rows()
        XCTAssertTrue(none.isEmpty)
        let done = try await setting(doneKey)
        XCTAssertNil(done)
        XCTAssertEqual(sweeps, 0, "no file was opened")
    }

    func testRetriesKeepTheFirstRange() async throws {
        // The first launch stores its start and fails to write.
        try session("rollout-a", [limitLine(at: start - 89 * 86_400),
                                  limitLine(at: start - 90 * 86_400),
                                  limitLine(at: start + 86_400)])
        try await refuseSetting(doneKey, true)
        await coordinator.runCodexPastLimitImport()
        let stored = try await setting(startKey)
        XCTAssertEqual(stored, String(start))
        let none = try await rows()
        XCTAssertTrue(none.isEmpty)
        try await refuseSetting(doneKey, false)

        // A month later the range is still the first one: the lower end is excluded, and a
        // reading after the first start is not imported.
        let later = start + 30 * 86_400
        coordinator.clock = { Date(timeIntervalSince1970: TimeInterval(later)) }
        try session("rollout-b", [limitLine(at: start + 2 * 86_400)])
        await coordinator.runCodexPastLimitImport()
        let kept = try await rows()
        XCTAssertEqual(kept.map(\.readAt), [start - 89 * 86_400])
        let done = try await setting(doneKey)
        XCTAssertEqual(done, String(start))
    }

    // MARK: Files and folders that cannot be read

    func testAFileUnreadableThreeTimesIsLeftOut() async throws {
        try session("rollout-good", [limitLine(at: start - 86_400)])
        let bad = try session("rollout-bad", [limitLine(at: start - 2 * 86_400)])
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: bad.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644],
                                                   ofItemAtPath: bad.path)
        }
        for attempt in 1...2 {
            await coordinator.runCodexPastLimitImport()
            let none = try await rows()
            XCTAssertTrue(none.isEmpty, "attempt \(attempt)")
            let noted = try await setting(unreadableKey)
            XCTAssertEqual(noted, #"{"rollout-bad":\#(attempt)}"#)
        }
        await coordinator.runCodexPastLimitImport()
        let kept = try await rows()
        XCTAssertEqual(kept.map(\.readAt), [start - 86_400])
        let done = try await setting(doneKey)
        XCTAssertNotNil(done)
        let cleared = try await setting(unreadableKey)
        XCTAssertNil(cleared)
    }

    func testAFolderBackOnTheFourthLaunch() async throws {
        let locked = sessions.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try session("rollout-hidden", [limitLine(at: start - 86_400)], in: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        for _ in 1...3 {
            await coordinator.runCodexPastLimitImport()
            let done = try await setting(doneKey)
            XCTAssertNil(done)
            let noted = try await setting(unreadableKey)
            XCTAssertNil(noted, "a folder that cannot be listed is no attempt")
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        await coordinator.runCodexPastLimitImport()
        let kept = try await rows()
        XCTAssertEqual(kept.map(\.readAt), [start - 86_400])
    }

    func testACancelIsNoAttempt() async throws {
        let bad = try session("rollout-bad", [limitLine(at: start - 2 * 86_400)])
        try session("rollout-good", [limitLine(at: start - 86_400)])
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: bad.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644],
                                                   ofItemAtPath: bad.path)
        }
        let coordinator = coordinator!
        let task = Task { await coordinator.runCodexPastLimitImport() }
        task.cancel()
        await task.value
        let none = try await rows()
        XCTAssertTrue(none.isEmpty)
        let noted = try await setting(unreadableKey)
        XCTAssertNil(noted)
        let done = try await setting(doneKey)
        XCTAssertNil(done)
    }

    // MARK: Owners

    func testAFailedLookupIsNotNoOwner() async throws {
        let other = AccountKey.identified(tool: .codex, userId: user, workspaceId: "other-workspace")
        try session("rollout-a", [limitLine(at: start - 86_400)])
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO local_sessions (session_id, tool, last_seen_at, account_key)
                    VALUES ('rollout-a', 'codex', 0, ?)
                    """, arguments: [other.rawValue])
                try db.execute(sql: "ALTER TABLE local_sessions RENAME TO local_sessions_away")
            }
        }
        await coordinator.runCodexPastLimitImport()
        let unowned = try await store.readPastLimitReadings(tool: .codex, account: nil)
        let headers = try await rows()
        XCTAssertTrue(unowned.isEmpty)
        XCTAssertTrue(headers.isEmpty)
        let notDone = try await setting(doneKey)
        XCTAssertNil(notDone)

        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: "ALTER TABLE local_sessions_away RENAME TO local_sessions")
            }
        }
        await coordinator.runCodexPastLimitImport()
        let stored = try await store.readPastLimitReadings(tool: .codex, account: other)
        XCTAssertEqual(stored.map(\.readAt), [start - 86_400], "the stored owner wins")
    }

    func testOnlyAStoredOwnerSkipsAFile() async throws {
        // The header names an account watched for 100 days; the session's stored owner is not.
        let watched = owner
        let newer = AccountKey.identified(tool: .codex, userId: user, workspaceId: "newer-workspace")
        try await store.writePoll(snapshot: QuotaSnapshot(
            tool: .codex, primaryUsedPct: 1, primaryResetsAt: nil, primaryWindowSeconds: 18_000,
            secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: false,
            accountKey: watched), now: Date(timeIntervalSince1970: TimeInterval(start - 100 * 86_400)))
        try session("rollout-stored-newer", [limitLine(at: start - 86_400)])
        try session("rollout-header-only", [limitLine(at: start - 86_400, pct: 50)])
        try session("rollout-stored-watched", [limitLine(at: start - 86_400, pct: 70)])
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO local_sessions (session_id, tool, last_seen_at, account_key)
                    VALUES ('rollout-stored-newer', 'codex', 0, ?),
                           ('rollout-stored-watched', 'codex', 0, ?)
                    """, arguments: [newer.rawValue, watched.rawValue])
            }
        }
        var lastSweep: JSONLBackfillReader.Summary?
        coordinator.onCodexPastLimitSweepForTesting = { lastSweep = $0 }
        await coordinator.runCodexPastLimitImport()
        let newers = try await store.readPastLimitReadings(tool: .codex, account: newer)
        XCTAssertEqual(newers.map(\.usedPct), [30])
        let watchedRows = try await rows()
        XCTAssertTrue(watchedRows.isEmpty, "watched time imports nothing")
        let sweep = try XCTUnwrap(lastSweep)
        XCTAssertEqual(sweep.filesSkipped, 1)
        let opened = Set(sweep.files.map { URL(fileURLWithPath: $0.path).lastPathComponent })
        XCTAssertEqual(opened, ["rollout-stored-newer.jsonl", "rollout-header-only.jsonl"],
                       "only the file whose stored owner was watched is not opened")
    }

    // MARK: Failures inside the write

    /// The third launch that meets a file unreadable has its done mark refused: the count stays
    /// at two, so the next launch is the third meeting again and finishes.
    func testARefusedThirdWriteKeepsTheCount() async throws {
        try session("rollout-good", [limitLine(at: start - 86_400)])
        let bad = try session("rollout-bad", [limitLine(at: start - 2 * 86_400)])
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: bad.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644],
                                                   ofItemAtPath: bad.path)
        }
        await coordinator.runCodexPastLimitImport()
        await coordinator.runCodexPastLimitImport()
        try await refuseSetting(doneKey, true)
        await coordinator.runCodexPastLimitImport()
        let kept = try await setting(unreadableKey)
        XCTAssertEqual(kept, #"{"rollout-bad":2}"#)
        let none = try await rows()
        XCTAssertTrue(none.isEmpty)
        try await refuseSetting(doneKey, false)
        await coordinator.runCodexPastLimitImport()
        let done = try await setting(doneKey)
        XCTAssertNotNil(done)
    }

    /// Kvotar quits while the third import that meets a file unreadable is inside its write, held
    /// at its first cancel check. The quit stops the import before the quit event is queued for
    /// the store, so the import commits nothing and the count stays at two; the quit event is
    /// still written, and the next launch, with the file readable, imports both files.
    func testAQuitDuringTheThirdWriteCommitsNothing() async throws {
        try session("rollout-good", [limitLine(at: start - 86_400)])
        let bad = try session("rollout-bad", [limitLine(at: start - 2 * 86_400)])
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: bad.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644],
                                                   ofItemAtPath: bad.path)
        }
        await coordinator.runCodexPastLimitImport()
        await coordinator.runCodexPastLimitImport()

        let reached = expectation(description: "the write reached its first cancel check")
        let release = DispatchSemaphore(value: 0)
        let held = HeldOnce()
        coordinator.onPastLimitCancelCheckForTesting = {
            guard held.take() else { return }
            reached.fulfill()
            release.wait()
        }
        let coordinator = coordinator!
        let third = Task { await coordinator.runCodexPastLimitImport() }
        await fulfillment(of: [reached], timeout: 10)
        let store = store!
        let written = HeldOnce()
        // The quit's own two seconds: the event is written by the time it returns.
        QuitEventWrite.run(cancelImports: { coordinator.cancelPastLimitImports() },
                           write: {
                               release.signal()
                               try? await store.writeLifecycleEvent(.quit, appVersion: "test")
                               _ = written.take()
                           })
        XCTAssertTrue(written.wasTaken, "the quit event was written before the quit returned")
        await third.value
        coordinator.stop()

        let none = try await rows()
        XCTAssertTrue(none.isEmpty)
        let done = try await setting(doneKey)
        XCTAssertNil(done)
        let count = try await setting(unreadableKey)
        XCTAssertEqual(count, #"{"rollout-bad":2}"#)
        let events = try await store.withPool { pool in
            try pool.read { db in
                try String.fetchAll(db, sql: "SELECT event FROM app_lifecycle_events")
            }
        }
        XCTAssertEqual(events, ["quit"])

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: bad.path)
        self.coordinator = makeCoordinator()
        await self.coordinator.runCodexPastLimitImport()
        let both = try await rows()
        XCTAssertEqual(both.map(\.readAt), [start - 2 * 86_400, start - 86_400])
        let finished = try await setting(doneKey)
        XCTAssertNotNil(finished)
    }

    /// True the first time only, from any thread.
    private final class HeldOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        var wasTaken: Bool { lock.withLock { used } }
        func take() -> Bool {
            lock.withLock {
                defer { used = true }
                return !used
            }
        }
    }

    /// A start, a retry count and a final write that the database refuses with a marked message:
    /// the marker reaches neither the log nor an ordinary diagnostics bundle.
    func testARefusedWriteLeavesNoDatabaseTextInTheLogOrBundle() async throws {
        let basename = "past-limit-coordinator-\(UUID().uuidString.prefix(8))"
        Logger.useLogFile(basename: basename)
        defer {
            Logger.useLogFile(basename: ProductIdentity.logBasename)
            try? FileManager.default.removeItem(at: Logger.logFileURL(basename: basename))
        }
        let marker = "PAST-LIMIT-DB-MARKER-\(UUID().uuidString.prefix(6))"
        func refuse(_ key: String) async throws {
            try await store.withPool { pool in
                try pool.write { db in
                    try db.execute(sql: """
                        CREATE TRIGGER refuse_marked BEFORE INSERT ON settings
                        WHEN NEW.key = '\(key)'
                        BEGIN SELECT RAISE(ABORT, '\(marker)'); END
                        """)
                }
            }
        }
        func allow() async throws {
            try await store.withPool { pool in
                try pool.write { db in try db.execute(sql: "DROP TRIGGER refuse_marked") }
            }
        }
        try session("rollout-good", [limitLine(at: start - 86_400)])
        try await refuse(startKey)
        await coordinator.runCodexPastLimitImport()
        try await allow()
        let bad = try session("rollout-bad", [limitLine(at: start - 2 * 86_400)])
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: bad.path)
        try await refuse(unreadableKey)
        await coordinator.runCodexPastLimitImport()
        try await allow()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: bad.path)
        try await refuse(doneKey)
        await coordinator.runCodexPastLimitImport()
        try await allow()

        let url = Logger.logFileURL(basename: basename)
        let sentinel = "past-limit-probe-\(UUID().uuidString)"
        Logger.info(sentinel, component: .codexLocalAdapter)
        var log = ""
        for _ in 0..<100 {
            log = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            if log.contains(sentinel) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(log.contains("Past limit start write failed"))
        XCTAssertEqual(log.components(separatedBy: "Past limit import write failed").count - 1, 2)
        XCTAssertFalse(log.contains(marker), "the database's text reached the log")

        let bundleDirectory = directory.appendingPathComponent("bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleDirectory,
                                                withIntermediateDirectories: true)
        let archive = try await DiagnosticsBundle.build(
            store: store,
            facts: .init(appVersion: "0.0.0 (0)", channel: .release,
                         notificationAuthorization: "authorized", openAtLogin: false),
            extended: false,
            logDirectory: Logger.logDirectoryURL, destinationDirectory: bundleDirectory)
        let unzipped = directory.appendingPathComponent("unzipped", isDirectory: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", archive.path, unzipped.path]
        try ditto.run()
        ditto.waitUntilExit()
        let files = FileManager.default.enumerator(at: unzipped, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { !$0.hasDirectoryPath } ?? []
        XCTAssertFalse(files.isEmpty)
        var sawOurLog = false
        for file in files {
            let bytes = try Data(contentsOf: file)
            if bytes.range(of: Data(sentinel.utf8)) != nil { sawOurLog = true }
            XCTAssertNil(bytes.range(of: Data(marker.utf8)), file.lastPathComponent)
        }
        XCTAssertTrue(sawOurLog, "the bundle holds the log the failures were written to")
    }
}

/// The one-time import of the Claude desktop app's past readings at the coordinator: it waits for
/// a Claude reading that proved its owner and was written, runs once per launch, and finishes only
/// on a file read to its end or no file. The file is a fake source.
@MainActor
final class ClaudePastLimitImportCoordinatorTests: XCTestCase {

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

    /// Answers with a scripted state, and records whom it was asked for. `beforeAnswer` runs
    /// first, so a test can change the live account while the file is being read.
    private actor FakeSource: PastLimitSource {
        var answer: PastLimitFileRead = .read([])
        private(set) var asked: [AccountKey] = []
        var beforeAnswer: (@Sendable () async -> Void)?
        func set(_ answer: PastLimitFileRead) { self.answer = answer }
        func set(beforeAnswer: @escaping @Sendable () async -> Void) { self.beforeAnswer = beforeAnswer }
        func pastLimitReadings(expected: AccountKey) async -> PastLimitFileRead {
            asked.append(expected)
            await beforeAnswer?()
            return answer
        }
    }

    private var directory: URL!
    private var store: SQLiteStore!
    private var claude: ScriptedAdapter!
    private var source: FakeSource!
    private var coordinator: PollCoordinator!

    private let alice = AccountKey(rawValue: "claude:synthetic-alice")
    private let bob = AccountKey(rawValue: "claude:synthetic-bob")
    private let start = Int(Date().timeIntervalSince1970)

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-claude-past-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try SQLiteStore(path: directory.appendingPathComponent("kvotar.sqlite").path)
        claude = ScriptedAdapter()
        source = FakeSource()
        coordinator = makeCoordinator()
    }

    override func tearDown() async throws {
        await SyntheticDatabaseTeardown.finish(coordinator: coordinator, store: store,
                                               directory: directory)
        coordinator = nil
        store = nil
    }

    private func makeCoordinator() -> PollCoordinator {
        PollCoordinator(
            viewModel: AppViewModel(), store: store, notificationPresenter: SilentPresenter(),
            claude: claude, codex: ScriptedAdapter(), codexRPC: CodexRPCClient(),
            claudeLocal: ClaudeLocalAdapter(root: directory.appendingPathComponent("claude")),
            codexLocal: CodexLocalAdapter(
                roots: [directory.appendingPathComponent("codex")],
                metadataReader: CodexSQLiteMetadataReader(
                    statePath: directory.appendingPathComponent("state.sqlite"),
                    goalsPath: directory.appendingPathComponent("goals.sqlite"))),
            pastLimitSource: source)
    }

    private func reading(_ account: AccountKey?) -> QuotaSnapshot {
        QuotaSnapshot(tool: .claude, primaryUsedPct: 12, primaryResetsAt: Date().addingTimeInterval(3_600),
                      primaryWindowSeconds: 18_000, secondaryUsedPct: 30,
                      secondaryResetsAt: Date().addingTimeInterval(4 * 86_400),
                      rateLimitReached: false, accountKey: account)
    }

    private func poll(_ account: AccountKey?) async {
        await claude.enqueue(reading(account))
        _ = await coordinator.pollOnceForTesting(tool: .claude)
        await coordinator.waitForClaudePastLimitImportForTesting()
    }

    private func sample(_ at: Int) -> PastLimitReading {
        PastLimitReading(tool: .claude, source: .claudeApp, account: nil, readAt: at,
                         slot: .secondary, usedPct: 44, windowSeconds: 604_800)
    }

    private func done() async throws -> String? {
        try await store.readSetting(key: "past_limits_done_claude")
    }

    func testClaudeWaitsForAProvenOwner() async throws {
        await poll(nil)
        await poll(.unidentified)
        let none = await source.asked
        XCTAssertTrue(none.isEmpty)
        await source.set(.read([sample(start - 86_400)]))
        await poll(alice)
        let asked = await source.asked
        XCTAssertEqual(asked, [alice])
        let rows = try await store.readPastLimitReadings(tool: .claude, account: alice)
        XCTAssertEqual(rows.map(\.readAt), [start - 86_400])
        let finished = try await done()
        XCTAssertNotNil(finished)
    }

    func testClaudeWaitsForAWrittenPoll() async throws {
        // A first launch proves Alice; her file cannot be read, so the import is not done.
        await source.set(.notRead(.unreadable))
        await poll(alice)
        try await refusePolls(true)

        // A new launch that restores Alice: her ordinary poll write fails.
        source = FakeSource()
        coordinator = makeCoordinator()
        await coordinator.restoreForTesting()
        await poll(alice)
        // Another new launch with nothing restored: her arrival write fails.
        coordinator = makeCoordinator()
        await poll(alice)
        let notAsked = await source.asked
        XCTAssertTrue(notAsked.isEmpty)

        try await refusePolls(false)
        await poll(alice)
        let asked = await source.asked
        XCTAssertEqual(asked, [alice])
        let finished = try await done()
        XCTAssertNotNil(finished)
    }

    private func refusePolls(_ refuse: Bool) async throws {
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: refuse ? """
                    CREATE TRIGGER refuse_poll BEFORE INSERT ON poll_snapshots
                    BEGIN SELECT RAISE(ABORT, 'refused'); END
                    """ : "DROP TRIGGER refuse_poll")
            }
        }
    }

    /// Stopped while the file is being read: the readings that come back afterwards, or no file,
    /// write nothing and leave the import for the next launch.
    func testAStopDuringTheReadWritesNothing() async throws {
        for answer in [PastLimitFileRead.read([sample(start - 86_400)]), .absent] {
            let gate = Gate()
            let source = FakeSource()
            self.source = source
            await source.set(answer)
            await source.set(beforeAnswer: { await gate.wait() })
            coordinator = makeCoordinator()
            await claude.enqueue(reading(alice))
            _ = await coordinator.pollOnceForTesting(tool: .claude)
            let reached = await gate.waitUntilWaiting()
            XCTAssertTrue(reached, "the read started: \(answer)")
            coordinator.stop()
            await gate.open()
            await coordinator.waitForClaudePastLimitImportForTesting()
            let asked = await source.asked
            XCTAssertEqual(asked, [alice])
            let notFinished = try await done()
            XCTAssertNil(notFinished, "\(answer)")
            let rows = try await store.readPastLimitReadings(tool: .claude, account: alice)
            XCTAssertTrue(rows.isEmpty)
        }
    }

    /// Holds a read until the test opens it.
    private actor Gate {
        private var waiting: CheckedContinuation<Void, Never>?
        private var isOpen = false
        private var arrived = false
        func wait() async {
            arrived = true
            guard !isOpen else { return }
            await withCheckedContinuation { waiting = $0 }
        }
        /// False when no read arrived within five seconds.
        func waitUntilWaiting() async -> Bool {
            for _ in 0..<500 where !arrived {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return arrived
        }
        func open() {
            isOpen = true
            waiting?.resume()
            waiting = nil
        }
    }

    func testOncePerLaunch() async throws {
        await source.set(.notRead(.unreadable))
        await poll(alice)
        await poll(alice)
        let asked = await source.asked
        XCTAssertEqual(asked, [alice], "tried once in this launch")
        let notFinished = try await done()
        XCTAssertNil(notFinished)
    }

    func testAnOwnerChangeWritesNothing() async throws {
        await source.set(.notRead(.unreadable))
        await poll(bob)
        source = FakeSource()
        coordinator = makeCoordinator()
        // Alice's reading is written; while her file is read, Bob becomes the live account.
        let store = store!
        await source.set(.read([sample(start - 86_400)]))
        await source.set(beforeAnswer: {
            try? await store.writePoll(snapshot: QuotaSnapshot(
                tool: .claude, primaryUsedPct: 1, primaryResetsAt: nil,
                primaryWindowSeconds: 18_000, secondaryUsedPct: nil, secondaryResetsAt: nil,
                rateLimitReached: false, accountKey: AccountKey(rawValue: "claude:synthetic-bob")))
        })
        await poll(alice)
        let asked = await source.asked
        XCTAssertEqual(asked, [alice])
        let rows = try await store.readPastLimitReadings(tool: .claude, account: alice)
        XCTAssertTrue(rows.isEmpty)
        let notFinished = try await done()
        XCTAssertNil(notFinished)
    }

    func testEachFileStateAndWhetherItIsDone() async throws {
        let states: [(PastLimitFileRead, Bool)] = [
            (.notRead(.unreadable), false), (.notRead(.changedDuringRead), false),
            (.notRead(.notJSON), false), (.notRead(.unknownVersion), false),
            (.notRead(.ownerChanged), false),
            (.read([sample(start + 86_400)]), true),
        ]
        for (state, finishes) in states {
            // Each state at a new launch.
            coordinator = makeCoordinator()
            await source.set(state)
            await poll(alice)
            let finished = try await done()
            XCTAssertEqual(finished != nil, finishes, "\(state)")
        }
        let asked = await source.asked
        XCTAssertEqual(asked.count, states.count)
        let rows = try await store.readPastLimitReadings(tool: .claude, account: alice)
        XCTAssertTrue(rows.isEmpty, "a sample after the start is not imported")
    }

    func testNoFileFinishes() async throws {
        await source.set(.absent)
        await poll(alice)
        let finished = try await done()
        XCTAssertNotNil(finished)
        let rows = try await store.readPastLimitReadings(tool: .claude, account: alice)
        XCTAssertTrue(rows.isEmpty)
    }
}
