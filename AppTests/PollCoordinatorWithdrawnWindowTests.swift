import XCTest
@testable import KvotarCore
import ClaudeAdapter
import CodexAdapter
import KvotarUI

/// Set while the poll under test runs, and in the tasks it starts: tells its clock reads from
/// those of work an earlier poll left running.
private enum PollUnderTest {
    @TaskLocal static var reads = false
}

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

    /// The first success is put twelve minutes in the coordinator's past and every later poll
    /// runs at the wall clock: the failed poll then finds the reading past the TTL.
    private func goStale() async {
        await codex.enqueue(error: URLError(.notConnectedToInternet))
        clock.now = Date()
        let failed = await coordinator.pollOnceForTesting(tool: .codex)
        XCTAssertFalse(failed)
    }

    /// Polls one reading and returns the inputs the state engine evaluated it with: the
    /// forecast, the bounded delta and the evaluation instant, as the coordinator computed them.
    private func pollCapturing(_ snapshot: QuotaSnapshot) async throws -> StateInputs {
        var captured: StateInputs?
        coordinator.onStateInputsForTesting = { captured = $0 }
        defer { coordinator.onStateInputsForTesting = nil }
        await poll(snapshot)
        return try XCTUnwrap(captured, "the reading was evaluated")
    }

    private func assertQuietReturn(_ inputs: StateInputs, line: UInt = #line) {
        XCTAssertNil(inputs.fastBurnDelta, "no rise measured from the zero", line: line)
        XCTAssertNil(inputs.forecast.runwayMinutes, "no runway from a zero baseline", line: line)
        XCTAssertEqual(inputs.forecast.pollCount, 1, "the return starts fresh", line: line)
    }

    /// The state engine still holds the open window after the recovery: it names the withdrawal.
    func testStaleRecoveryThenWithdrawnZeroThenReturnRaisesNoSpike() async throws {
        clock.now = Date().addingTimeInterval(-12 * 60)
        await poll(weekly(personal, used: 46, reset: openReset))
        await goStale()

        clock.now = Date()
        await poll(weekly(personal, used: 0, reset: nil))
        clock.now = Date()
        assertQuietReturn(try await pollCapturing(weekly(personal, used: 46, reset: openReset)))
        clock.now = Date()
        await poll(weekly(personal, used: 46, reset: openReset))

        let spikes = try await spikeTransitions()
        XCTAssertEqual(spikes, 0, "no Fast burn spike from the withdrawn zero")
        XCTAssertEqual(presenter.count(.fastBurnSpike), 0)
    }

    /// The window was withdrawn before the recovery: the state engine's anchor went with that
    /// first zero and the recovery cleared the samples, but the forecast kept the deadline, so the
    /// zero after the recovery is still no baseline.
    func testWithdrawnBeforeStaleRecoveryThenZeroThenReturnRaisesNoSpike() async throws {
        clock.now = Date().addingTimeInterval(-12 * 60)
        await poll(weekly(personal, used: 46, reset: openReset))
        clock.now = Date().addingTimeInterval(-11 * 60)
        await poll(weekly(personal, used: 0, reset: nil))
        await goStale()

        clock.now = Date()
        await poll(weekly(personal, used: 0, reset: nil))
        clock.now = Date()
        assertQuietReturn(try await pollCapturing(weekly(personal, used: 46, reset: openReset)))

        let spikes = try await spikeTransitions()
        XCTAssertEqual(spikes, 0)
        XCTAssertEqual(presenter.count(.fastBurnSpike), 0)
    }

    /// One poll reads the clock once: the withdrawal question and the evaluation share that
    /// instant even when the clock moves past R + 60 s between reads.
    func testTheWithdrawalQuestionAndTheEvaluationShareOneInstant() async throws {
        let reset = Date().addingTimeInterval(-59)
        clock.now = reset.addingTimeInterval(-120)
        await poll(weekly(personal, used: 46, reset: reset))

        // Each read of the clock by the poll moves it 2 s: the first read is R + 59, every later
        // one is past the tolerance. The work the first poll left running (today's report, the
        // products setting, the spans) reads the clock at moments of its own, which may fall
        // before this poll takes its instant: those reads neither move the clock nor count.
        let clock = self.clock
        clock.now = reset.addingTimeInterval(59)
        var reads: [Date] = []
        coordinator.clock = {
            let now = clock.now
            guard PollUnderTest.reads else { return now }
            reads.append(now)
            clock.now = now.addingTimeInterval(2)
            return now
        }
        let inputs = try await PollUnderTest.$reads.withValue(true) {
            try await pollCapturing(weekly(personal, used: 0, reset: nil))
        }
        XCTAssertEqual(inputs.now, reset.addingTimeInterval(59), "evaluated at the first read")
        XCTAssertEqual(reads.first, inputs.now)

        let kinds = try await store.withPool { pool in
            try pool.read { db in
                try String.fetchAll(db, sql: """
                    SELECT event_type FROM discontinuity_events
                    WHERE tool = 'codex' AND event_type IN ('window_demolished', 'window_reset')
                    """)
            }
        }
        XCTAssertEqual(kinds, ["window_demolished"], "the state engine saw a withdrawal")
        // The forecast was told of the same withdrawal: the zero is no baseline for what follows.
        let next = try await pollCapturing(weekly(personal, used: 46, reset: nil))
        XCTAssertNil(next.fastBurnDelta, "the forecast saw the withdrawal the state engine saw")
    }

    /// Account A: 46 % dated R, then a withdrawn zero; then a reading of account B. Each at the
    /// coordinator's clock, two to three minutes before R.
    private func withdrawOnAThenSwitchToB(reset: Date) async {
        clock.now = reset.addingTimeInterval(-180)
        await poll(weekly(personal, used: 46, reset: reset))
        clock.now = reset.addingTimeInterval(-120)
        await poll(weekly(personal, used: 0, reset: nil))
        clock.now = reset.addingTimeInterval(-60)
        await poll(weekly(business, used: 10, reset: openReset))
        XCTAssertEqual(coordinator.liveAccount[.codex], business)
    }

    /// Back on A: a second withdrawn zero, stored at R + 59 s, just inside the tolerance, while
    /// the wall clock is already past it, as when the switch back finishes after the cutoff. The
    /// restored history keeps R as A's withdrawn deadline, and the poll's own instant judges it,
    /// so the zero is no baseline and the next undated 46 % is no jump.
    func testSwitchBackWithAWithdrawnZeroJustBeforeTheCutoffRaisesNoSpike() async throws {
        let reset = Date().addingTimeInterval(-90)
        await withdrawOnAThenSwitchToB(reset: reset)

        clock.now = reset.addingTimeInterval(59)
        let zero = try await pollCapturing(weekly(personal, used: 0, reset: nil))
        XCTAssertEqual(coordinator.liveAccount[.codex], personal)
        XCTAssertEqual(zero.now, reset.addingTimeInterval(59))
        clock.now = reset.addingTimeInterval(62)
        let rise = try await pollCapturing(weekly(personal, used: 46, reset: nil))

        XCTAssertNil(rise.fastBurnDelta, "no rise measured from the withdrawn zero")
        let spikes = try await spikeTransitions()
        XCTAssertEqual(spikes, 0)
        XCTAssertEqual(presenter.count(.fastBurnSpike), 0)
    }

    /// The same switch back on the real clock: the zero is stored at about R + 57 s and the
    /// switch is held up past R + 60 s before the reading is evaluated.
    func testSwitchBackFinishingAfterTheCutoffOnTheWallClockRaisesNoSpike() async throws {
        let reset = Date().addingTimeInterval(-57)
        await withdrawOnAThenSwitchToB(reset: reset)

        coordinator.clock = Date.init
        coordinator.duringPublishForTesting = {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
        }
        let zero = try await pollCapturing(weekly(personal, used: 0, reset: nil))
        coordinator.duringPublishForTesting = nil
        XCTAssertEqual(coordinator.liveAccount[.codex], personal)
        XCTAssertLessThanOrEqual(zero.now.timeIntervalSince(reset), 60,
                                 "the zero was stored before the cutoff")
        XCTAssertGreaterThan(Date().timeIntervalSince(reset), 60,
                             "the switch finished after the cutoff")
        let rise = try await pollCapturing(weekly(personal, used: 46, reset: nil))

        XCTAssertNil(rise.fastBurnDelta, "no rise measured from the withdrawn zero")
        let spikes = try await spikeTransitions()
        XCTAssertEqual(spikes, 0)
        XCTAssertEqual(presenter.count(.fastBurnSpike), 0)
    }

    /// The control: the switch back and its zero well before the cutoff, on both clocks.
    func testSwitchBackWithAWithdrawnZeroBeforeTheCutoffRaisesNoSpike() async throws {
        let reset = Date().addingTimeInterval(-30)
        await withdrawOnAThenSwitchToB(reset: reset)

        clock.now = reset.addingTimeInterval(30)
        await poll(weekly(personal, used: 0, reset: nil))
        clock.now = reset.addingTimeInterval(33)
        let rise = try await pollCapturing(weekly(personal, used: 46, reset: nil))

        XCTAssertNil(rise.fastBurnDelta)
        let spikes = try await spikeTransitions()
        XCTAssertEqual(spikes, 0)
        XCTAssertEqual(presenter.count(.fastBurnSpike), 0)
    }

    /// A zero that itself arrived after the cutoff is an ordinary start, not a withdrawal: the
    /// rise from it is real and still raises the spike.
    func testSwitchBackWithAZeroAfterTheCutoffStillCountsALaterRise() async throws {
        let reset = Date().addingTimeInterval(-120)
        await withdrawOnAThenSwitchToB(reset: reset)

        clock.now = reset.addingTimeInterval(61)
        await poll(weekly(personal, used: 0, reset: nil))
        XCTAssertEqual(coordinator.liveAccount[.codex], personal)
        clock.now = reset.addingTimeInterval(120)
        let rise = try await pollCapturing(weekly(personal, used: 46, reset: nil))

        XCTAssertEqual(rise.fastBurnDelta, 46, "the rise from a real start is measured")
        let spikes = try await spikeTransitions()
        XCTAssertEqual(spikes, 1)
        XCTAssertEqual(presenter.count(.fastBurnSpike), 1)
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
