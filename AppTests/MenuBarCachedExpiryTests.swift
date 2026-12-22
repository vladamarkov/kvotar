import XCTest
@testable import KvotarCore
import ClaudeAdapter
import CodexAdapter
@testable import KvotarUI

/// **A cached row changes when its window ends, with every surface closed.** A repeat failed
/// Codex poll that keeps the same stale classification is not redrawn from the cached reading,
/// but every poll outcome hands over today's local report, and that hand-over renders the tool.
/// The row on the status item is derived there from the cached inputs, so a five-hour window
/// that ends between failed polls turns the bar into no reading at the next poll, without the
/// popover being opened and without another fetch. Everything is synthetic: scripted readings
/// and a database in a temporary folder.
@MainActor
final class MenuBarCachedExpiryTests: XCTestCase {

    private actor ScriptedAdapter: AccountAdapter {
        private var script: [Result<QuotaSnapshot, Error>] = []
        private(set) var fetches = 0
        func enqueue(_ snapshot: QuotaSnapshot) { script.append(.success(snapshot)) }
        func enqueue(error: Error) { script.append(.failure(error)) }
        func fetchQuotaSnapshot() async throws -> QuotaSnapshot {
            fetches += 1
            guard !script.isEmpty else { throw AccountAdapterError.setupRequired }
            return try script.removeFirst().get()
        }
        var health: AdapterHealth { get async { .healthy } }
        func credentialChanged() async -> Bool { false }
        var claudeAppConnection: ClaudeAppConnection? { nil }
        func connectClaudeApp() async {}
    }

    private final class SilentPresenter: NotificationPresenter, @unchecked Sendable {
        func present(_ decision: NotificationDecision) async {}
    }

    private final class TestClock { var now = Date() }

    private var directory: URL!
    private var store: SQLiteStore!
    private var codex: ScriptedAdapter!
    private var viewModel: AppViewModel!
    private var coordinator: PollCoordinator!
    private let clock = TestClock()
    private var reportsApplied = 0

    private var account: AccountKey {
        .identified(tool: .codex, userId: "user-synthetic-0002",
                    workspaceId: "00000000-0000-4000-8000-0000000000c3")
    }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-cached-expiry-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try SQLiteStore(path: directory.appendingPathComponent("kvotar.sqlite").path)
        codex = ScriptedAdapter()
        viewModel = AppViewModel()
        viewModel.forcedFixtures = [:]
        let sessions = directory.appendingPathComponent("sessions")
        coordinator = PollCoordinator(
            viewModel: viewModel, store: store, notificationPresenter: SilentPresenter(),
            claude: ScriptedAdapter(), codex: codex, codexRPC: CodexRPCClient(),
            claudeLocal: ClaudeLocalAdapter(root: sessions),
            codexLocal: CodexLocalAdapter(
                roots: [sessions],
                metadataReader: CodexSQLiteMetadataReader(
                    statePath: directory.appendingPathComponent("state.sqlite"),
                    goalsPath: directory.appendingPathComponent("goals.sqlite"))))
        let clock = self.clock
        coordinator.clock = { clock.now }
        viewModel.clock = { clock.now }
        coordinator.onDailyReportAppliedForTesting = { [weak self] tool, _ in
            if tool == .codex { self?.reportsApplied += 1 }
        }
    }

    override func tearDown() async throws {
        await SyntheticDatabaseTeardown.finish(coordinator: coordinator, store: store,
                                               directory: directory)
        coordinator = nil
        store = nil
    }

    /// A five-hour window under a calm weekly.
    private func reading(used: Double, reset: Date, at now: Date) -> QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: used, primaryResetsAt: reset,
                      primaryWindowSeconds: 18_000, secondaryUsedPct: 20,
                      secondaryResetsAt: now.addingTimeInterval(3 * 86_400),
                      secondaryWindowSeconds: 604_800, rateLimitReached: false,
                      source: .appServerRPC, email: "name@example.com", planType: "plus",
                      accountKey: account)
    }

    /// A failed poll, then the day report its outcome hands over. Every poll makes exactly
    /// its own one fetch: nothing else in the redraw reaches the provider.
    private func failAndHandOver(at now: Date, file: StaticString = #filePath,
                                 line: UInt = #line) async {
        clock.now = now
        let before = reportsApplied
        let fetchesBefore = await codex.fetches
        await codex.enqueue(error: URLError(.notConnectedToInternet))
        let succeeded = await coordinator.pollOnceForTesting(tool: .codex)
        XCTAssertFalse(succeeded, file: file, line: line)
        let handed = await until { self.reportsApplied > before }
        XCTAssertTrue(handed, "the poll outcome handed over today's report", file: file, line: line)
        let fetchesAfter = await codex.fetches
        XCTAssertEqual(fetchesAfter, fetchesBefore + 1, "only the poll's own fetch",
                       file: file, line: line)
    }

    private func until(_ condition: @escaping () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private var row: MenuBarRender.TextLine? { viewModel.menuBarRender.lines.first }

    func testACachedRowTurnsIntoNoReadingWhenItsWindowEndsWithEverySurfaceClosed() async throws {
        viewModel.setMenuBarDisplayMode(.codexOnly)
        viewModel.setMenuBarStyle(.paceBars)
        let base = Date()
        let reset = base.addingTimeInterval(12 * 60)
        clock.now = base
        await codex.enqueue(reading(used: 38, reset: reset, at: base))
        let fetchesAtStart = await codex.fetches
        let first = await coordinator.pollOnceForTesting(tool: .codex)
        XCTAssertTrue(first)
        let fetchesAfterFirst = await codex.fetches
        XCTAssertEqual(fetchesAfterFirst, fetchesAtStart + 1)
        XCTAssertEqual(row?.text, "CX 62% ↻12m")

        // Past the TTL: the failed poll redraws from the cached reading, grey, no slot.
        await failAndHandOver(at: base.addingTimeInterval(11 * 60))
        XCTAssertEqual(row?.text, "CX 62%")
        XCTAssertEqual(row?.dot, .grey)

        // A repeat failure keeps the same stale classification, so no cached redraw is made;
        // the window is still inside its tolerance at reset + 60 s.
        await failAndHandOver(at: reset.addingTimeInterval(60))
        XCTAssertEqual(row?.text, "CX 62%", "not early")

        // One second later the window has ended: the published row is no reading.
        await failAndHandOver(at: reset.addingTimeInterval(61))
        let ended = try XCTUnwrap(row)
        XCTAssertEqual(ended.text, "CX ––")
        XCTAssertEqual(ended.kind, .noReading)
        XCTAssertEqual(ended.dot, .grey, "the ring")
        XCTAssertNil(ended.fields?.slot)
        XCTAssertEqual(ended.accessibilityLabel, "Codex, no reading")
        XCTAssertTrue(viewModel.menuBarRender.drawsGauges)
        let gauge = try XCTUnwrap(ended.gauge)
        XCTAssertEqual(gauge.frame, .noReading)
        XCTAssertEqual(gauge.word, "––")
        XCTAssertNil(gauge.left)
        XCTAssertNil(gauge.timeLeft)
        for style in [MenuBarStyle.paceRings, .classic] {
            viewModel.setMenuBarStyle(style)
            XCTAssertEqual(viewModel.menuBarRender.drawsGauges, style != .classic, "\(style)")
            XCTAssertEqual(row?.text, "CX ––", "\(style)")
            XCTAssertEqual(row?.gauge, gauge, "\(style)")
            XCTAssertEqual(row?.accessibilityLabel, "Codex, no reading", "\(style)")
        }

        // The next success replaces it.
        let later = reset.addingTimeInterval(5 * 60)
        clock.now = later
        await codex.enqueue(reading(used: 10, reset: later.addingTimeInterval(4 * 3600),
                                    at: later))
        let fetchesBeforeRecovery = await codex.fetches
        let recovered = await coordinator.pollOnceForTesting(tool: .codex)
        XCTAssertTrue(recovered)
        let fetchesAfterRecovery = await codex.fetches
        XCTAssertEqual(fetchesAfterRecovery, fetchesBeforeRecovery + 1)
        XCTAssertEqual(row?.text, "CX 90% ↻4h00m")
        XCTAssertEqual(row?.kind, .value)
    }
}
