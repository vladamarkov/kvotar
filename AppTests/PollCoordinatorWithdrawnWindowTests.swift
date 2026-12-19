import XCTest
@testable import KvotarCore
import ClaudeAdapter
import CodexAdapter
import KvotarUI

/// A withdrawn weekly window through the coordinator: the forecast takes the state engine's
/// withdrawal test, so a stale recovery (which clears the forecast) cannot turn the withdrawn
/// zero into the baseline of a 46-point rise. Everything is synthetic: scripted readings, a
/// recording presenter and a database in a temporary folder.
@MainActor
final class PollCoordinatorWithdrawnWindowTests: XCTestCase {

    private actor ScriptedAdapter: AccountAdapter {
        private var script: [Result<QuotaSnapshot, Error>] = []
        func enqueue(_ snapshot: QuotaSnapshot) { script.append(.success(snapshot)) }
        func enqueue(error: Error) { script.append(.failure(error)) }
        func fetchQuotaSnapshot() async throws -> QuotaSnapshot {
            guard !script.isEmpty else { throw AccountAdapterError.setupRequired }
            return try script.removeFirst().get()
        }
        var health: AdapterHealth { get async { .healthy } }
        func credentialChanged() async -> Bool { false }
        var claudeAppConnection: ClaudeAppConnection? { nil }
        func connectClaudeApp() async {}
    }

    private final class RecordingPresenter: NotificationPresenter, @unchecked Sendable {
        private let lock = NSLock()
        private var decisions: [NotificationDecision] = []
        func present(_ decision: NotificationDecision) async {
            lock.withLock { decisions.append(decision) }
        }
        func count(_ type: NotificationEventType) -> Int {
            lock.withLock { decisions.filter { $0.eventType == type }.count }
        }
    }

    private final class TestClock { var now = Date() }

    private var directory: URL!
    private var store: SQLiteStore!
    private var presenter: RecordingPresenter!
    private var codex: ScriptedAdapter!
    private var viewModel: AppViewModel!
    private var coordinator: PollCoordinator!
    private let clock = TestClock()

    private let user = "user-synthetic-0001"
    private var personal: AccountKey {
        .identified(tool: .codex, userId: user, workspaceId: "00000000-0000-4000-8000-0000000000a1")
    }
    private var business: AccountKey {
        .identified(tool: .codex, userId: user, workspaceId: "00000000-0000-4000-8000-0000000000b2")
    }
    /// The open weekly's reset, three days out.
    private let openReset = Date().addingTimeInterval(3 * 86_400)

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-withdrawn-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try SQLiteStore(path: directory.appendingPathComponent("kvotar.sqlite").path)
        presenter = RecordingPresenter()
        codex = ScriptedAdapter()
        viewModel = AppViewModel()
        let sessions = directory.appendingPathComponent("sessions")
        coordinator = PollCoordinator(
            viewModel: viewModel, store: store, notificationPresenter: presenter,
            claude: ScriptedAdapter(), codex: codex, codexRPC: CodexRPCClient(),
            claudeLocal: ClaudeLocalAdapter(root: sessions),
            codexLocal: CodexLocalAdapter(
                roots: [sessions],
                metadataReader: CodexSQLiteMetadataReader(
                    statePath: directory.appendingPathComponent("state.sqlite"),
                    goalsPath: directory.appendingPathComponent("goals.sqlite"))))
        let clock = self.clock
        coordinator.clock = { clock.now }
    }

    override func tearDown() async throws {
        await SyntheticDatabaseTeardown.finish(coordinator: coordinator, store: store,
                                               directory: directory)
        coordinator = nil
        store = nil
    }

    /// A weekly primary: dated, or not started (0 %, no reset, width known).
    private func weekly(_ account: AccountKey, used: Double, reset: Date?) -> QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: used, primaryResetsAt: reset,
                      primaryWindowSeconds: 604_800, secondaryUsedPct: nil,
                      secondaryResetsAt: nil, rateLimitReached: false, source: .appServerRPC,
                      email: "name@example.com", planType: "plus", accountKey: account)
    }

    @discardableResult
    private func poll(_ snapshot: QuotaSnapshot) async -> Bool {
        await codex.enqueue(snapshot)
        return await coordinator.pollOnceForTesting(tool: .codex)
    }

    private func spikeTransitions() async throws -> Int {
        try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: """
                    SELECT COUNT(*) FROM state_transitions
                    WHERE tool = 'codex' AND to_state = 'fast_burn_spike'
                    """) ?? 0
            }
        }
    }

    /// The forecast samples at the wall clock and the state engine at the coordinator's clock, so
    /// the first success is put twelve minutes in the state engine's past and every later poll
    /// runs at the wall clock: the failed poll then finds the reading past the TTL.
    private func goStale() async {
        await codex.enqueue(error: URLError(.notConnectedToInternet))
        clock.now = Date()
        let failed = await coordinator.pollOnceForTesting(tool: .codex)
        XCTAssertFalse(failed)
    }

    func testStaleRecoveryThenWithdrawnZeroThenReturnRaisesNoSpike() async throws {
        clock.now = Date().addingTimeInterval(-12 * 60)
        await poll(weekly(personal, used: 46, reset: openReset))
        await goStale()

        clock.now = Date()
        await poll(weekly(personal, used: 0, reset: nil))
        clock.now = Date()
        await poll(weekly(personal, used: 46, reset: openReset))
        clock.now = Date()
        await poll(weekly(personal, used: 46, reset: openReset))

        let spikes = try await spikeTransitions()
        XCTAssertEqual(spikes, 0, "no Fast burn spike from the withdrawn zero")
        XCTAssertEqual(presenter.count(.fastBurnSpike), 0)
        XCTAssertFalse(viewModel.codexState.recommendation?.contains("exhausts") ?? false,
                       "no runway from a zero baseline: \(viewModel.codexState.recommendation ?? "")")
    }

    /// The harness can see a spike: the same recovery followed by a real 20 → 46 rise raises it.
    func testStaleRecoveryThenARealRiseStillRaisesTheSpike() async throws {
        clock.now = Date().addingTimeInterval(-12 * 60)
        await poll(weekly(personal, used: 10, reset: openReset))
        await goStale()

        clock.now = Date()
        await poll(weekly(personal, used: 20, reset: openReset))
        clock.now = Date()
        await poll(weekly(personal, used: 46, reset: openReset))

        let spikes = try await spikeTransitions()
        XCTAssertEqual(spikes, 1)
        XCTAssertEqual(presenter.count(.fastBurnSpike), 1)
    }

    /// Another account's open window never marks this account's zero withdrawn: after a switch
    /// the state engine holds only the incoming account's own anchor (none here), so the zero is
    /// an ordinary start and the rise from it is measured.
    func testAnotherAccountsOpenWindowDoesNotMarkTheZeroWithdrawn() async throws {
        clock.now = Date()
        await poll(weekly(personal, used: 46, reset: openReset))
        XCTAssertEqual(coordinator.liveAccount[.codex], personal)

        clock.now = Date()
        await poll(weekly(business, used: 0, reset: nil))
        XCTAssertEqual(coordinator.liveAccount[.codex], business)
        clock.now = Date()
        await poll(weekly(business, used: 30, reset: nil))

        let spikes = try await spikeTransitions()
        XCTAssertEqual(spikes, 1, "the business account's own 0 → 30 is a real rise")
    }
}
