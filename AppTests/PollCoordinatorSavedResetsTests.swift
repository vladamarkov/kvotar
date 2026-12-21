import XCTest
@testable import KvotarCore
import ClaudeAdapter
@testable import CodexAdapter
import KvotarUI

/// Saved resets through the coordinator (docs/spec/stops-and-plan-check.md, "Resets before the
/// deadline"): a count that drops beside an early reset is kept in the record of runs, and named
/// in no log line and no file of an ordinary diagnostics bundle. Every figure is invented.
@MainActor
final class PollCoordinatorSavedResetsTests: XCTestCase {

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

    private var directory: URL!
    private var store: SQLiteStore!
    private var codex: ScriptedAdapter!
    private var coordinator: PollCoordinator!

    private let account = AccountKey.identified(
        tool: .codex, userId: "user-synthetic-0001",
        workspaceId: "00000000-0000-4000-8000-0000000000a1")

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-saved-resets-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try SQLiteStore(path: directory.appendingPathComponent("kvotar.sqlite").path)
        codex = ScriptedAdapter()
        let sessions = directory.appendingPathComponent("sessions")
        coordinator = PollCoordinator(
            viewModel: AppViewModel(), store: store, notificationPresenter: SilentPresenter(),
            claude: ScriptedAdapter(), codex: codex, codexRPC: CodexRPCClient(),
            claudeLocal: ClaudeLocalAdapter(root: sessions),
            codexLocal: CodexLocalAdapter(
                roots: [sessions],
                metadataReader: CodexSQLiteMetadataReader(
                    statePath: directory.appendingPathComponent("state.sqlite"),
                    goalsPath: directory.appendingPathComponent("goals.sqlite"))))
    }

    override func tearDown() async throws {
        await SyntheticDatabaseTeardown.finish(coordinator: coordinator, store: store,
                                               directory: directory)
        coordinator = nil
        store = nil
    }

    /// A reading with `count` saved resets, as both paths report one: the snapshot count the web
    /// path fills, and the provenance the record of runs keeps.
    private func reading(used: Double, resetsIn: TimeInterval, count: Int) -> QuotaSnapshot {
        QuotaSnapshot(
            tool: .codex, primaryUsedPct: used,
            primaryResetsAt: Date().addingTimeInterval(resetsIn), primaryWindowSeconds: 18_000,
            secondaryUsedPct: 30, secondaryResetsAt: Date().addingTimeInterval(4 * 86_400),
            secondaryWindowSeconds: 604_800, rateLimitReached: false,
            rateLimitResetCreditsCount: count, source: .wham, planType: "plus",
            accountKey: account,
            provenance: ReadingProvenance(savedResets: SavedResets(count: count)))
    }

    func testADroppedCountReachesNoLogAndNoOrdinaryBundle() async throws {
        let basename = "saved-resets-\(UUID().uuidString.prefix(8))"
        Logger.useLogFile(basename: basename)
        defer {
            Logger.useLogFile(basename: ProductIdentity.logBasename)
            try? FileManager.default.removeItem(at: Logger.logFileURL(basename: basename))
        }
        // Counts no other line of a log or a bundle would print.
        let before = 98_761, after = 98_760
        await codex.enqueue(reading(used: 80, resetsIn: 3 * 3_600, count: before))
        var ok = await coordinator.pollOnceForTesting(tool: .codex)
        XCTAssertTrue(ok)
        // The window renews hours before its deadline, and the count drops by one.
        await codex.enqueue(reading(used: 1, resetsIn: 5 * 3_600, count: after))
        ok = await coordinator.pollOnceForTesting(tool: .codex)
        XCTAssertTrue(ok)

        let early = try await store.discontinuityEvents(
            tool: .codex, since: .distantPast, until: Date().addingTimeInterval(60),
            types: ["early_reset"])
        XCTAssertEqual(early.count, 1, "the history this test is about: an early reset")
        let runs = try await store.readReadingRuns(tool: .codex, account: account)
        XCTAssertEqual(runs.last?.savedResetsLast?.count, after, "the count is kept in the runs")

        let url = Logger.logFileURL(basename: basename)
        let sentinel = "saved-resets-probe-\(UUID().uuidString)"
        Logger.info(sentinel, component: .pollEngine)
        var log = ""
        for _ in 0..<100 {
            log = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            if log.contains(sentinel) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(log.contains(sentinel))
        XCTAssertFalse(log.contains("Banked reset"), "no line says a saved reset was used")
        for figure in [before, after] {
            XCTAssertFalse(log.contains(String(figure)), "the log names a count")
        }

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
            for text in [String(before), String(after), "Banked reset"] {
                XCTAssertNil(bytes.range(of: Data(text.utf8)), "\(file.lastPathComponent): \(text)")
            }
        }
        XCTAssertTrue(sawOurLog, "the bundle holds the log the polls were written to")
    }
}
