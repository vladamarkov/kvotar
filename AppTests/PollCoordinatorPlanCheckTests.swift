import XCTest
@testable import KvotarCore
import ClaudeAdapter
import CodexAdapter
import KvotarUI

/// The coordinator's three hooks into the Plan check: a committed run write, an account change
/// and the launch restore. The poll never waits for a read, and a reading that wrote no run asks
/// for none. Every reading is invented; nothing is shown.
@MainActor
final class PollCoordinatorPlanCheckTests: XCTestCase {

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
    private var written: [Tool] = []
    private var changed: [AccountKey?] = []

    private let first = AccountKey.identified(
        tool: .codex, userId: "user-synthetic-0001",
        workspaceId: "00000000-0000-4000-8000-0000000000a1")
    private let second = AccountKey.identified(
        tool: .codex, userId: "user-synthetic-0001",
        workspaceId: "00000000-0000-4000-8000-0000000000b2")

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-plan-check-poll-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try SQLiteStore(path: directory.appendingPathComponent("kvotar.sqlite").path)
        coordinator = makeCoordinator()
    }

    override func tearDown() async throws {
        await SyntheticDatabaseTeardown.finish(coordinator: coordinator, store: store,
                                               directory: directory)
        coordinator = nil
        store = nil
    }

    private func makeCoordinator() -> PollCoordinator {
        codex = ScriptedAdapter()
        let sessions = directory.appendingPathComponent("sessions")
        let made = PollCoordinator(
            viewModel: AppViewModel(), store: store, notificationPresenter: SilentPresenter(),
            claude: ScriptedAdapter(), codex: codex, codexRPC: CodexRPCClient(),
            claudeLocal: ClaudeLocalAdapter(root: sessions),
            codexLocal: CodexLocalAdapter(
                roots: [sessions],
                metadataReader: CodexSQLiteMetadataReader(
                    statePath: directory.appendingPathComponent("state.sqlite"),
                    goalsPath: directory.appendingPathComponent("goals.sqlite"))))
        made.onPlanCheckRunWritten = { [weak self] in self?.written.append($0) }
        made.onPlanCheckAccountChanged = { [weak self] _, account in self?.changed.append(account) }
        return made
    }

    private func reading(_ account: AccountKey?, used: Double = 20) -> QuotaSnapshot {
        QuotaSnapshot(
            tool: .codex, primaryUsedPct: used,
            primaryResetsAt: Date().addingTimeInterval(3 * 3_600), primaryWindowSeconds: 18_000,
            secondaryUsedPct: 30, secondaryResetsAt: Date().addingTimeInterval(4 * 86_400),
            secondaryWindowSeconds: 604_800, rateLimitReached: false, source: .appServerRPC,
            planType: "plus", accountKey: account)
    }

    @discardableResult
    private func poll(_ snapshot: QuotaSnapshot) async -> Bool {
        await codex.enqueue(snapshot)
        return await coordinator.pollOnceForTesting(tool: .codex)
    }

    /// The poll returns while the read it started is still held: nothing in the poll awaits it.
    func testThePollDoesNotWait() async throws {
        let script = LoadScript(.noReadings)
        let vm = PlanCheckViewModel(tools: [.codex], load: { _, _ in try await script.load() },
                                    save: { _, _, _ in }, copy: { _ in })
        let refresher = PlanCheckRefresher()
        refresher.attach(vm)
        refresher.isVisible = { true }
        coordinator.onPlanCheckRunWritten = { refresher.runWritten($0) }
        coordinator.onPlanCheckAccountChanged = { refresher.accountChanged($0, to: $1) }
        await poll(reading(first))
        for _ in 0..<20 { await Task.yield() }
        await script.hold()
        let before = await script.count

        let ok = await poll(reading(first, used: 21))
        XCTAssertTrue(ok, "the poll finished while the read was held")
        for _ in 0..<20 { await Task.yield() }
        let started = await script.count
        XCTAssertEqual(started, before + 1, "the write asked for one read")
        XCTAssertFalse(vm.isConfirmed, "and that read has not finished")
        await script.release()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(vm.isConfirmed)
    }

    /// Each committed run write asks once; a reading with no account writes no run and asks for
    /// nothing.
    func testOnlyAWrittenRunAsks() async throws {
        await poll(reading(first))
        await poll(reading(first, used: 21))
        XCTAssertEqual(written, [.codex, .codex])
        await poll(reading(nil, used: 22))
        XCTAssertEqual(written, [.codex, .codex], "no account, no run, no read")
    }

    /// The first proof and each switch tell the Plan check, once each, with the new account.
    func testAnAccountChangeTellsThePlanCheck() async throws {
        await poll(reading(first))
        await poll(reading(first, used: 21))
        await poll(reading(second))
        XCTAssertEqual(changed, [first, second])
    }

    /// A relaunch restores the stored account and tells the Plan check once.
    func testLaunchRestoreReads() async throws {
        await poll(reading(first))
        await SyntheticDatabaseTeardown.finish(coordinator: coordinator, store: nil, directory: nil)
        changed = []
        coordinator = makeCoordinator()
        await coordinator.restoreForTesting()
        XCTAssertEqual(changed, [first])
    }
}
