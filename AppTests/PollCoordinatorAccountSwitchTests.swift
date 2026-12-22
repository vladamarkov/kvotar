import XCTest
@testable import KvotarCore
import ClaudeAdapter
import CodexAdapter
import KvotarUI

/// The coordinator across a Codex account switch (decision record 0006), one poll at a time.
/// Everything is synthetic: scripted readings, a recording presenter, a database in a temporary
/// folder, and local adapters rooted in that same folder, so no real session file is read and
/// nothing is shown.
@MainActor
final class PollCoordinatorAccountSwitchTests: XCTestCase {

    // MARK: Doubles

    /// Hands out the next scripted reading, or throws the next scripted error.
    private actor ScriptedAdapter: AccountAdapter {
        private var script: [Result<QuotaSnapshot, Error>] = []
        func enqueue(_ snapshot: QuotaSnapshot) { script.append(.success(snapshot)) }
        func enqueue(error: Error) { script.append(.failure(error)) }

        func fetchQuotaSnapshot() async throws -> QuotaSnapshot {
            guard !script.isEmpty else { throw AccountAdapterError.setupRequired }
            return try script.removeFirst().get()
        }
        /// `holdNextHealthRead()` makes the next read of `health` wait for `release()`: the
        /// point where work that began on one account is suspended while the account changes.
        private var armed = false
        private var gate: CheckedContinuation<Void, Never>?
        private(set) var isHeld = false
        func holdNextHealthRead() { armed = true }
        func release() { gate?.resume(); gate = nil }

        /// How often `health` was read: every evaluation that runs to its end reads it once.
        private(set) var healthReads = 0
        var health: AdapterHealth {
            get async {
                healthReads += 1
                if armed {
                    armed = false
                    isHeld = true
                    await withCheckedContinuation { gate = $0 }
                    isHeld = false
                }
                return .healthy
            }
        }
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
        var presented: [NotificationEventType] { lock.withLock { decisions.map(\.eventType) } }
    }

    // MARK: Fixture

    private var directory: URL!
    private var store: SQLiteStore!
    private var presenter: RecordingPresenter!
    private var codex: ScriptedAdapter!
    private var viewModel: AppViewModel!
    private var coordinator: PollCoordinator!

    private let user = "user-synthetic-0001"
    private let otherUser = "user-synthetic-0002"
    private let personalWorkspace = "00000000-0000-4000-8000-0000000000a1"
    private let businessWorkspace = "00000000-0000-4000-8000-0000000000b2"
    private var personal: AccountKey {
        .identified(tool: .codex, userId: user, workspaceId: personalWorkspace)
    }
    private var business: AccountKey {
        .identified(tool: .codex, userId: user, workspaceId: businessWorkspace)
    }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-switch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try SQLiteStore(path: directory.appendingPathComponent("kvotar.sqlite").path)
        presenter = RecordingPresenter()
        codex = ScriptedAdapter()
        viewModel = AppViewModel()
        coordinator = makeCoordinator(viewModel: viewModel)
        // As the composition root wires it: expired spans are resolved again.
        viewModel.onReadingSpansExpired = { [weak coordinator] tool, reading in
            coordinator?.refreshReadingSpans(tool, reading: reading)
        }
    }

    override func tearDown() async throws {
        await SyntheticDatabaseTeardown.finish(coordinator: coordinator, store: store,
                                               directory: directory)
        coordinator = nil
        store = nil
    }

    private func makeCoordinator(viewModel: AppViewModel) -> PollCoordinator {
        let sessions = directory.appendingPathComponent("sessions")
        return PollCoordinator(
            viewModel: viewModel, store: store, notificationPresenter: presenter,
            claude: ScriptedAdapter(), codex: codex, codexRPC: CodexRPCClient(),
            claudeLocal: ClaudeLocalAdapter(root: sessions),
            codexLocal: CodexLocalAdapter(
                roots: [sessions],
                metadataReader: CodexSQLiteMetadataReader(
                    statePath: directory.appendingPathComponent("state.sqlite"),
                    goalsPath: directory.appendingPathComponent("goals.sqlite"))))
    }

    /// A five-hour reading three hours from its reset. `weekly` adds a secondary window.
    private func reading(_ account: AccountKey?, used: Double, plan: String?, email: String?,
                         blocked: Bool = false, weekly: Double? = nil,
                         resetsIn: TimeInterval = 3 * 3600,
                         resetsAt: Date? = nil, weeklyResetsAt: Date? = nil,
                         weeklySplit: WeeklySplit? = nil) -> QuotaSnapshot {
        QuotaSnapshot(
            tool: .codex, primaryUsedPct: used,
            primaryResetsAt: resetsAt ?? Date().addingTimeInterval(resetsIn),
            primaryWindowSeconds: 18_000,
            secondaryUsedPct: weekly,
            secondaryResetsAt: weekly == nil ? nil
                : weeklyResetsAt ?? Date().addingTimeInterval(4 * 86_400),
            secondaryWindowSeconds: weekly == nil ? nil : 604_800,
            rateLimitReached: blocked, source: .appServerRPC, email: email, planType: plan,
            accountKey: account, weeklySplit: weeklySplit)
    }

    @discardableResult
    private func poll(_ snapshot: QuotaSnapshot) async -> Bool {
        await codex.enqueue(snapshot)
        return await coordinator.pollOnceForTesting(tool: .codex)
    }

    private static let recordedKinds = [
        "account_switched", "plan_changed", "window_added", "window_removed",
        "window_width_changed", "early_reset",
    ]

    private func events() async throws -> [SQLiteStore.DiscontinuityRow] {
        try await store.discontinuityEvents(
            tool: .codex, since: .distantPast, until: Date().addingTimeInterval(60),
            types: Self.recordedKinds)
    }

    private func count(_ sql: String) async throws -> Int {
        try await store.withPool { pool in try pool.read { db in try Int.fetchOne(db, sql: sql) ?? 0 } }
    }

    // MARK: A → B → A

    /// The shared walk: A is proven, B arrives, A returns. Each real switch writes one event,
    /// sends nothing, and records nothing that compares one account with the other.
    private func walkABA(a: AccountKey, aEmail: String, aPlan: String,
                         b: AccountKey, bEmail: String, bPlan: String) async throws {
        // A, proven for the first time: not a switch.
        var ok = await poll(reading(a, used: 9, plan: aPlan, email: aEmail, weekly: 20))
        XCTAssertTrue(ok)
        XCTAssertEqual(coordinator.liveAccount[.codex], a)
        var rows = try await events()
        XCTAssertTrue(rows.isEmpty, "the first proven account is not a switch")
        let afterFirstProof = presenter.presented.count

        // B: another shape of windows, a far higher reading. None of it is a change of A's.
        ok = await poll(reading(b, used: 80, plan: bPlan, email: bEmail))
        XCTAssertTrue(ok)
        XCTAssertEqual(coordinator.liveAccount[.codex], b)
        rows = try await events()
        XCTAssertEqual(rows.map(\.eventType), ["account_switched"])
        XCTAssertEqual(rows.first?.oldValue, a.rawValue)
        XCTAssertEqual(rows.first?.newValue, b.rawValue)
        XCTAssertEqual(viewModel.codexState.header?.email, bEmail)

        // The next unchanged poll of B is quiet too.
        ok = await poll(reading(b, used: 80, plan: bPlan, email: bEmail))
        XCTAssertTrue(ok)

        // Back to A, a little further along its own window.
        ok = await poll(reading(a, used: 12, plan: aPlan, email: aEmail, weekly: 21))
        XCTAssertTrue(ok)
        XCTAssertEqual(coordinator.liveAccount[.codex], a)
        rows = try await events()
        XCTAssertEqual(rows.map(\.eventType), ["account_switched", "account_switched"],
                       "one event per switch, and no window or plan change across accounts")
        XCTAssertEqual(rows.last?.newValue, a.rawValue)
        XCTAssertEqual(viewModel.codexState.header?.email, aEmail)
        XCTAssertEqual(presenter.presented.count, afterFirstProof,
                       "a switch sends nothing: \(presenter.presented)")

        let known = try await store.knownAccounts(tool: .codex)
        XCTAssertEqual(Set(known.map(\.key)), [a, b], "both accounts are remembered")
        let aReadings = try await count(
            "SELECT COUNT(*) FROM poll_snapshots WHERE account_key = '\(a.rawValue)'")
        XCTAssertEqual(aReadings, 2, "A's own history is kept and continued")
    }

    func testSwitchABAOneUserTwoWorkspaces() async throws {
        try await walkABA(a: personal, aEmail: "name@example.com", aPlan: "prolite",
                          b: business, bEmail: "name@example.com", bPlan: "team")
    }

    func testSwitchABATwoUsersOneWorkspace() async throws {
        let other = AccountKey.identified(tool: .codex, userId: otherUser,
                                          workspaceId: personalWorkspace)
        try await walkABA(a: personal, aEmail: "name@example.com", aPlan: "prolite",
                          b: other, bEmail: "other@example.com", bPlan: "plus")
    }

    func testSwitchWithIdenticalPlanNames() async throws {
        try await walkABA(a: personal, aEmail: "name@example.com", aPlan: "prolite",
                          b: business, bEmail: "name@example.com", bPlan: "prolite")
    }

    // MARK: Inside one account

    /// The account boundary hides nothing that happens inside an account.
    func testPlanAndWindowChangeInsideOneAccountStillRecorded() async throws {
        await poll(reading(personal, used: 9, plan: "plus", email: "name@example.com"))
        await poll(reading(personal, used: 10, plan: "prolite", email: "name@example.com",
                           weekly: 5))
        let rows = try await events()
        XCTAssertTrue(rows.contains { $0.eventType == "plan_changed" })
        XCTAssertTrue(rows.contains { $0.eventType == "window_added" })
        XCTAssertFalse(rows.contains { $0.eventType == "account_switched" })
        let unowned = try await count(
            "SELECT COUNT(*) FROM discontinuity_events WHERE account_key IS NOT '\(personal.rawValue)'")
        XCTAssertEqual(unowned, 0, "every event carries its account")
    }

    // MARK: Unproven and failed

    /// A poll whose owner is not established changes nothing: the last verified reading stays,
    /// and so does a polling hold, through the loop's step for a failed poll and through the
    /// switch that follows (a switch itself never touches the hold).
    func testUnprovenPollKeepsLastVerifiedReadingAndHold() async throws {
        // A real hold: an advertised wait stored by an earlier run, picked up at launch.
        let until = Date().addingTimeInterval(1_800).timeIntervalSince1970
        try await store.writeSetting(key: "poll_cooldown_until.codex", value: String(until))
        coordinator = makeCoordinator(viewModel: viewModel)
        await coordinator.restoreForTesting()
        XCTAssertGreaterThan(coordinator.holdRemainingForTesting(tool: .codex), 1_700)
        defer {
            XCTAssertGreaterThan(coordinator.holdRemainingForTesting(tool: .codex), 1_700,
                                 "the hold is the endpoint's: no poll outcome here ends it")
        }

        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        let readingsBefore = try await count("SELECT COUNT(*) FROM poll_snapshots")

        // Through the loop's own step for a failed poll, which is where a hold could be lost.
        await codex.enqueue(error: AccountAdapterError.ownerNotEstablished("synthetic"))
        let wait = await coordinator.pollThenFailureStepForTesting(tool: .codex)

        XCTAssertNotNil(wait, "an unproven poll is a failed poll")
        XCTAssertGreaterThan(coordinator.holdRemainingForTesting(tool: .codex), 1_700)
        XCTAssertEqual(coordinator.liveAccount[.codex], personal)
        XCTAssertEqual(viewModel.codexState.header?.email, "name@example.com")
        let readingsAfter = try await count("SELECT COUNT(*) FROM poll_snapshots")
        XCTAssertEqual(readingsAfter, readingsBefore)
        let rows = try await events()
        XCTAssertTrue(rows.isEmpty)

        await poll(reading(business, used: 30, plan: "team", email: "name@example.com"))
        XCTAssertEqual(coordinator.liveAccount[.codex], business)
    }

    /// A switch that could not be written did not happen; the retry gives exactly one event.
    func testFailedSwitchWriteKeepsPreviousAccountAndRetryGivesOneEvent() async throws {
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    CREATE TRIGGER fail_series BEFORE INSERT ON quota_series
                    BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END
                    """)
            }
        }

        var ok = await poll(reading(business, used: 0, plan: "team", email: "name@example.com"))
        XCTAssertFalse(ok, "the poll counts as failed")
        XCTAssertEqual(coordinator.liveAccount[.codex], personal)
        var live = try await store.liveAccountKey(tool: .codex)
        XCTAssertEqual(live, personal)
        XCTAssertEqual(viewModel.codexState.header?.planBadge, "Pro",
                       "the display still shows the previous account")
        var rows = try await events()
        XCTAssertTrue(rows.isEmpty)

        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: "DROP TRIGGER fail_series") }
        }
        ok = await poll(reading(business, used: 0, plan: "team", email: "name@example.com"))
        XCTAssertTrue(ok)
        XCTAssertEqual(coordinator.liveAccount[.codex], business)
        live = try await store.liveAccountKey(tool: .codex)
        XCTAssertEqual(live, business)
        rows = try await events()
        XCTAssertEqual(rows.map(\.eventType), ["account_switched"])
    }

    /// The pointer and the first reading are one transaction, so a process that ends right after
    /// a switch comes back on the new account with that account's own reading.
    func testCrashBetweenSwitchAndFirstReading() async throws {
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        // The switch as the store commits it, and nothing after: the process ended before the
        // coordinator published the account or recorded its silent baseline.
        let write = try await store.writePoll(
            snapshot: reading(business, used: 40, plan: "team", email: "work@example.com"))
        XCTAssertEqual(write.change, .switched)
        var owed = try await store.isBaselinePending(tool: .codex, account: business)
        XCTAssertTrue(owed)
        let sentBefore = presenter.presented.count

        let relaunchedModel = AppViewModel()
        let relaunched = makeCoordinator(viewModel: relaunchedModel)
        await relaunched.restoreForTesting()

        XCTAssertEqual(relaunched.liveAccount[.codex], business)
        XCTAssertEqual(relaunchedModel.accountKeys[.codex], business)
        XCTAssertEqual(relaunchedModel.codexState.header?.email, "work@example.com",
                       "the restored reading is the live account's own")
        XCTAssertEqual(relaunchedModel.codexState.header?.planBadge, "Business")
        let rows = try await events()
        XCTAssertEqual(rows.map(\.eventType), ["account_switched"], "one event, not a second")
        owed = try await store.isBaselinePending(tool: .codex, account: business)
        XCTAssertFalse(owed, "the baseline is taken at launch from the stored arrival reading")
        XCTAssertEqual(presenter.presented.count, sentBefore, "and sends nothing")

        // The account was at 40% when it arrived. A block the first poll finds is news.
        coordinator = relaunched
        await poll(reading(business, used: 100, plan: "team", email: "work@example.com",
                           blocked: true))
        XCTAssertEqual(Array(presenter.presented.dropFirst(sentBefore)), [.overQuota])
    }

    // MARK: Arrival is silent

    /// Arriving on an account that is already blocked sends nothing, on that poll and on the
    /// next unchanged one.
    func testArrivalOnBlockedAccountIsSilent() async throws {
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        let before = presenter.presented.count

        await poll(reading(business, used: 100, plan: "team", email: "name@example.com",
                           blocked: true))
        await poll(reading(business, used: 100, plan: "team", email: "name@example.com",
                           blocked: true))

        XCTAssertEqual(presenter.presented.count, before, "\(presenter.presented)")
        let rows = try await count("SELECT COUNT(*) FROM notification_events")
        XCTAssertEqual(rows, 0, "the baseline writes no notification row")
    }

    // MARK: The line

    /// The line is shown at the next display of the tab also when the account arrived at was
    /// never looked at before, and it names that account, never the previous one.
    func testSwitchLineShownWithoutEarlierLook() async throws {
        let other = AccountKey.identified(tool: .codex, userId: otherUser,
                                          workspaceId: personalWorkspace)
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        await poll(reading(other, used: 30, plan: "plus", email: "other@example.com"))

        viewModel.selectTab(.codex)

        XCTAssertEqual(viewModel.deltaLines[.codex],
                       "Codex account changed · other@example.com · Plus")
        // Consumed by the display that showed it.
        viewModel.popoverDidClose()
        viewModel.selectTab(.claude)
        viewModel.selectTab(.codex)
        XCTAssertNil(viewModel.deltaLines[.codex])
    }

    /// A switch that happens while another tab is shown leaves that tab shown.
    func testBackgroundSwitchKeepsActiveTab() async throws {
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        viewModel.activeTab = .claude

        await poll(reading(business, used: 30, plan: "team", email: "name@example.com"))

        XCTAssertEqual(viewModel.activeTab, .claude)
        XCTAssertEqual(coordinator.liveAccount[.codex], business)
    }

    // MARK: Local limit events

    /// A limit event seen in another account's session, or in a file with no tag, is not joined
    /// to the live account's reading. Before any account is identified nothing is filtered.
    func testLate429FromAnotherAccountIgnored() async throws {
        let at = Date()
        let mine = Quota429Observation(sourceFile: "a.jsonl", observedAt: at, accountKey: personal)
        let theirs = Quota429Observation(sourceFile: "b.jsonl", observedAt: at, accountKey: business)
        let untagged = Quota429Observation(sourceFile: "c.jsonl", observedAt: at)
        let all = [mine, theirs, untagged]

        XCTAssertEqual(PollCoordinator.limitEvents(all, live: personal), [mine])
        XCTAssertEqual(PollCoordinator.limitEvents(all, live: nil), all)
        XCTAssertEqual(PollCoordinator.limitEvents(all, live: .unidentified), all)

        // And what is written: one row, the live account's own session's, under its key.
        await poll(reading(personal, used: 100, plan: "prolite", email: "name@example.com",
                           blocked: true))
        await coordinator.handleLocalDeltaForTesting(LocalDeltaSignal(
            tool: .codex, subagentCountChanged: false, surfaceBucketChanged: false,
            quota429Observations: all))
        let files = try await store.withPool { pool in
            try pool.read { db in
                try String.fetchAll(db, sql: """
                    SELECT source_file || '|' || COALESCE(account_key, '') FROM quota_limit_events
                    """)
            }
        }
        XCTAssertEqual(files, ["a.jsonl|\(personal.rawValue)"])
    }

    // MARK: Nothing carried across, nothing late

    /// The forecast of the account arrived at starts from its own readings: the jump from A's
    /// number to B's is not a rate.
    func testBurnRateIsNotInheritedAcrossASwitch() async throws {
        await poll(reading(personal, used: 10, plan: "prolite", email: "name@example.com"))
        await poll(reading(personal, used: 11, plan: "prolite", email: "name@example.com"))
        var delta = await coordinator.lastTwoPollDeltaForTesting(tool: .codex)
        XCTAssertEqual(delta, 1)

        await poll(reading(business, used: 80, plan: "team", email: "name@example.com"))
        delta = await coordinator.lastTwoPollDeltaForTesting(tool: .codex)
        XCTAssertNil(delta, "one reading of B is no rate, and A's reading is not its predecessor")

        await poll(reading(business, used: 81, plan: "team", email: "name@example.com"))
        delta = await coordinator.lastTwoPollDeltaForTesting(tool: .codex)
        XCTAssertEqual(delta, 1)

        // Back on A: its own two readings are its predecessors again, not B's 81.
        await poll(reading(personal, used: 12, plan: "prolite", email: "name@example.com"))
        delta = await coordinator.lastTwoPollDeltaForTesting(tool: .codex)
        XCTAssertEqual(delta, 1)
    }

    /// A relaunch on B, then a poll that finds A again: one more switch, nothing sent, and A's
    /// own history continued.
    func testRelaunchThenPollBackToTheFirstAccount() async throws {
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        await poll(reading(business, used: 40, plan: "team", email: "work@example.com"))
        let before = presenter.presented.count

        viewModel = AppViewModel()
        coordinator = makeCoordinator(viewModel: viewModel)
        await coordinator.restoreForTesting()
        XCTAssertEqual(coordinator.liveAccount[.codex], business)

        let ok = await poll(reading(personal, used: 12, plan: "prolite", email: "name@example.com"))

        XCTAssertTrue(ok)
        XCTAssertEqual(coordinator.liveAccount[.codex], personal)
        XCTAssertEqual(viewModel.accountKeys[.codex], personal)
        XCTAssertEqual(viewModel.codexState.header?.email, "name@example.com")
        let rows = try await events()
        XCTAssertEqual(rows.map(\.eventType), ["account_switched", "account_switched"])
        XCTAssertEqual(presenter.presented.count, before, "\(presenter.presented)")
        let own = try await count(
            "SELECT COUNT(*) FROM poll_snapshots WHERE account_key = '\(personal.rawValue)'")
        XCTAssertEqual(own, 2)
    }

    /// A local evaluation that began on A and was suspended while the tool went to B and came
    /// back to A draws nothing when it resumes: what it holds is A's reading from before.
    func testWorkSuspendedAcrossASwitchAndBackDrawsNothing() async throws {
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))

        await codex.holdNextHealthRead()
        let late = Task { [coordinator] in
            await coordinator!.handleLocalDeltaForTesting(
                LocalDeltaSignal(tool: .codex, subagentCountChanged: false,
                                 surfaceBucketChanged: true))
        }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if await codex.isHeld { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let held = await codex.isHeld
        XCTAssertTrue(held, "the evaluation is suspended mid-way")

        await poll(reading(business, used: 80, plan: "team", email: "work@example.com"))
        // A again. Its sign-in now reports another address, which is what tells the two of A's
        // readings apart on screen.
        await poll(reading(personal, used: 12, plan: "prolite", email: "renamed@example.com"))
        let logged = try await count("SELECT COUNT(*) FROM forecast_log")
        let sent = presenter.presented.count

        await codex.release()
        await late.value

        XCTAssertEqual(viewModel.codexState.header?.email, "renamed@example.com",
                       "the suspended evaluation did not draw its old reading")
        let loggedAfter = try await count("SELECT COUNT(*) FROM forecast_log")
        XCTAssertEqual(loggedAfter, logged, "and recorded nothing")
        XCTAssertEqual(presenter.presented.count, sent)
    }

    /// The popover shown while the key already names B and the tab still draws A: that is not a
    /// look at B. Nothing is saved under B's key, and the switch line waits for B's own reading.
    func testLookTakenMidSwitchIsNotSavedForTheNewAccount() async throws {
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        var saved: [String] = []
        viewModel.onPersistLastOpenSnapshot = { _, json in saved.append(json) }

        // The moment inside a switch: the key has moved, the render has not.
        viewModel.resetAccountDisplay(tool: .codex, account: business)
        viewModel.noteAccountChanged(tool: .codex, email: "work@example.com", planType: "team")
        viewModel.selectTab(.codex)
        XCTAssertTrue(saved.isEmpty, "A's reading is not saved as a look at B")
        XCTAssertNil(viewModel.deltaLines[.codex])
        viewModel.popoverDidClose()
        viewModel.selectTab(.claude)

        // The switch completes with B's reading.
        await poll(reading(business, used: 40, plan: "team", email: "work@example.com"))
        viewModel.selectTab(.codex)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(viewModel.deltaLines[.codex],
                       "Codex account changed · work@example.com · Business")
    }

    // MARK: Before any account is proven

    /// The first launch after the update: Codex has stored readings and no proven account. A
    /// block among them, still inside its window, is not restored as live state. No card, no
    /// notification, no row. The polling hold is kept, and the first proven reading is handled
    /// as any first reading is.
    func testStoredBlockWithNoProvenAccountIsNotRestoredAsLive() async throws {
        try await store.writePoll(
            snapshot: reading(nil, used: 100, plan: "prolite", email: "name@example.com",
                              blocked: true),
            lastLocalActivityAt: nil, now: Date().addingTimeInterval(-600))
        let pointer = try await store.liveAccountKey(tool: .codex)
        XCTAssertNil(pointer)
        let until = Date().addingTimeInterval(1_800).timeIntervalSince1970
        try await store.writeSetting(key: "poll_cooldown_until.codex", value: String(until))

        viewModel = AppViewModel()
        coordinator = makeCoordinator(viewModel: viewModel)
        await coordinator.restoreForTesting()

        XCTAssertNil(viewModel.codexState.header, "no card from readings that have no owner")
        XCTAssertTrue(presenter.presented.isEmpty, "\(presenter.presented)")
        var rows = try await count("SELECT COUNT(*) FROM notification_events")
        XCTAssertEqual(rows, 0)
        XCTAssertGreaterThan(coordinator.holdRemainingForTesting(tool: .codex), 1_700)
        let delta = await coordinator.lastTwoPollDeltaForTesting(tool: .codex)
        XCTAssertNil(delta, "the forecast was not seeded from them either")

        // The first proven reading: blocked, and told as a first reading is.
        let ok = await poll(reading(personal, used: 100, plan: "prolite",
                                    email: "name@example.com", blocked: true))
        XCTAssertTrue(ok)
        XCTAssertEqual(presenter.presented, [.overQuota])
        rows = try await count("""
            SELECT COUNT(*) FROM notification_events WHERE account_key = '\(personal.rawValue)'
            """)
        XCTAssertEqual(rows, 1)
        let switches = try await events()
        XCTAssertTrue(switches.isEmpty, "a first proof is not a switch")
    }

    /// The same first launch, but the block was already told before the update: the plain
    /// per-tool key holds its episode. The first proven account takes that state over, so the
    /// block is not told a second time. A later, different block is.
    func testBlockToldBeforeTheUpdateIsNotToldAgainAtFirstProof() async throws {
        let resets = Date().addingTimeInterval(3 * 3600)
        try await store.writePoll(
            snapshot: reading(nil, used: 100, plan: "prolite", email: "name@example.com",
                              blocked: true, resetsAt: resets),
            lastLocalActivityAt: nil, now: Date().addingTimeInterval(-600))
        try await store.writeSetting(key: BlockEpisode.settingsKey(for: .codex),
                                     value: "primary|\(Int(resets.timeIntervalSince1970))")
        viewModel = AppViewModel()
        coordinator = makeCoordinator(viewModel: viewModel)
        await coordinator.restoreForTesting()

        await poll(reading(personal, used: 100, plan: "prolite", email: "name@example.com",
                           blocked: true, resetsAt: resets))
        await poll(reading(personal, used: 100, plan: "prolite", email: "name@example.com",
                           blocked: true, resetsAt: resets))
        XCTAssertTrue(presenter.presented.isEmpty, "\(presenter.presented)")

        // The window resets and a new block begins: that one is news.
        await poll(reading(personal, used: 10, plan: "prolite", email: "name@example.com",
                           resetsAt: resets.addingTimeInterval(18_000)))
        await poll(reading(personal, used: 100, plan: "prolite", email: "name@example.com",
                           blocked: true, resetsAt: resets.addingTimeInterval(18_000)))
        XCTAssertTrue(presenter.presented.contains(.overQuota), "\(presenter.presented)")
    }

    /// An arrival writes the reading with its own clock reading; the evaluation judges the reading
    /// by that same instant. Here the primary's reset passes between the write and the later clock
    /// reading: with two instants the state would read the window as expired while the stored
    /// reading was written at a moment it was spent.
    func testArrivalEvaluatesAtTheInstantItWasWritten() async throws {
        let written = Date().addingTimeInterval(-600)
        let later = written.addingTimeInterval(180)
        var reads = 0
        coordinator.clock = {
            reads += 1
            return reads == 1 ? written : later
        }
        var inputs: StateInputs?
        coordinator.onStateInputsForTesting = { inputs = $0 }
        await poll(reading(personal, used: 100, plan: "prolite", email: "name@example.com",
                           blocked: true, resetsAt: written.addingTimeInterval(30)))
        coordinator.onStateInputsForTesting = nil
        XCTAssertEqual(inputs?.now, written)
        let polledAt = try await count("SELECT MAX(polled_at) FROM poll_snapshots")
        XCTAssertEqual(polledAt, Int(written.timeIntervalSince1970))
        XCTAssertEqual(StateEngine.classify(try XCTUnwrap(inputs), isStale: false), .overQuota)
    }

    /// The record of runs and the weekly readings fail on their own: the reading, the account
    /// switch and the evaluation stay, on an arrival and on an ordinary poll, and the next poll
    /// after the failure ends writes its run.
    func testARunOrWeeklyFailureKeepsThePollAndTheSwitch() async throws {
        try await store.withPool { pool in
            try pool.write { db in
                for table in ["reading_runs", "weekly_series"] {
                    for event in ["INSERT", "UPDATE"] {
                        try db.execute(sql: """
                            CREATE TRIGGER fail_\(table)_\(event) BEFORE \(event) ON \(table)
                            BEGIN SELECT RAISE(ABORT, 'forced'); END
                            """)
                    }
                }
            }
        }
        var inputs = 0
        coordinator.onStateInputsForTesting = { _ in inputs += 1 }
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        await poll(reading(business, used: 20, plan: "team", email: "name@example.com"))
        await poll(reading(business, used: 21, plan: "team", email: "name@example.com"))
        coordinator.onStateInputsForTesting = nil
        XCTAssertEqual(inputs, 3, "every poll was evaluated")
        let live = try await store.liveAccountKey(tool: .codex)
        XCTAssertEqual(live, business)
        let switches = try await count(
            "SELECT COUNT(*) FROM discontinuity_events WHERE event_type = 'account_switched'")
        XCTAssertEqual(switches, 1)
        let polls = try await count("SELECT COUNT(*) FROM poll_snapshots WHERE tool = 'codex'")
        XCTAssertEqual(polls, 3)
        var runs = try await count("SELECT COUNT(*) FROM reading_runs")
        XCTAssertEqual(runs, 0)

        try await store.withPool { pool in
            try pool.write { db in
                for table in ["reading_runs", "weekly_series"] {
                    for event in ["INSERT", "UPDATE"] {
                        try db.execute(sql: "DROP TRIGGER fail_\(table)_\(event)")
                    }
                }
            }
        }
        await poll(reading(business, used: 22, plan: "team", email: "name@example.com"))
        runs = try await count(
            "SELECT COUNT(*) FROM reading_runs WHERE account_key = '\(business.rawValue)'")
        XCTAssertEqual(runs, 1)
    }

    /// A weekly-only arrival (no anchored primary, so `quota_series` has no row and the weekly
    /// writer runs) with that writer forced to fail: the poll is evaluated and keeps its usage rows.
    func testAWeeklyOnlyArrivalKeepsItsRowsWhenTheWeeklyWriterFails() async throws {
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    CREATE TRIGGER fail_weekly_series BEFORE INSERT ON weekly_series
                    BEGIN SELECT RAISE(ABORT, 'forced'); END
                    """)
            }
        }
        var inputs = 0
        coordinator.onStateInputsForTesting = { _ in inputs += 1 }
        await poll(QuotaSnapshot(
            tool: .codex, primaryUsedPct: 0, primaryResetsAt: nil, primaryWindowSeconds: 18_000,
            secondaryUsedPct: 30, secondaryResetsAt: Date().addingTimeInterval(4 * 86_400),
            secondaryWindowSeconds: 604_800, rateLimitReached: false, source: .appServerRPC,
            email: "name@example.com", planType: "prolite", accountKey: personal))
        coordinator.onStateInputsForTesting = nil
        XCTAssertEqual(inputs, 1, "the poll was evaluated")
        let polls = try await count("SELECT COUNT(*) FROM poll_snapshots WHERE tool = 'codex'")
        XCTAssertEqual(polls, 1)
        let series = try await count("SELECT COUNT(*) FROM quota_series WHERE tool = 'codex'")
        XCTAssertEqual(series, 0, "no anchored primary: the weekly writer was the one to run")
        let weeks = try await count(
            "SELECT COUNT(*) FROM weekly_windows WHERE account_key = '\(personal.rawValue)'")
        XCTAssertEqual(weeks, 1, "the record of weekly windows is kept")
        let weekly = try await count("SELECT COUNT(*) FROM weekly_series")
        XCTAssertEqual(weekly, 0)
        let runs = try await count(
            "SELECT COUNT(*) FROM reading_runs WHERE account_key = '\(personal.rawValue)'")
        XCTAssertEqual(runs, 1, "the run is written in a savepoint of its own")
    }

    /// Every row a poll writes for an identified account names it.
    func testNewRowsCarryTheirAccount() async throws {
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        await poll(reading(personal, used: 100, plan: "prolite", email: "name@example.com",
                           blocked: true))
        for table in ["forecast_log", "state_transitions", "poll_snapshots", "quota_series"] {
            let all = try await count("SELECT COUNT(*) FROM \(table) WHERE tool = 'codex'")
            let owned = try await count("""
                SELECT COUNT(*) FROM \(table)
                WHERE tool = 'codex' AND account_key = '\(personal.rawValue)'
                """)
            XCTAssertGreaterThan(all, 0, table)
            XCTAssertEqual(owned, all, table)
        }
    }

    // MARK: Late results of other work

    /// A day report that was read while A was live and arrives when B is: dropped, not drawn.
    func testLateDailyReportForPreviousAccountDropped() async throws {
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        let startedUnder = coordinator.activation[.codex]
        await poll(reading(business, used: 40, plan: "team", email: "work@example.com"))

        struct ReadFailed: Error {}
        coordinator.finishDailyRefresh(tool: .codex, reason: "test", result: .failure(ReadFailed()),
                                       now: Date(), startedUnder: startedUnder)

        if case .unavailable = viewModel.dailyReport(for: .codex) {
            XCTFail("a result read under the previous account was drawn")
        }
        // The same result for the account that is live is taken.
        coordinator.finishDailyRefresh(tool: .codex, reason: "test", result: .failure(ReadFailed()),
                                       now: Date(), startedUnder: coordinator.activation[.codex])
        guard case .unavailable = viewModel.dailyReport(for: .codex) else {
            return XCTFail("the live account's own result is drawn")
        }
    }

    /// Tables built, and a History report loaded, while the tool went from A to B and back to
    /// A: the same account is live again, and the results are still not taken.
    func testLateShadowRebuildAndHistoryLoadDroppedAfterABA() async throws {
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        let startedUnder = coordinator.activation[.codex]

        var loads = 0
        let loaded: Int? = await coordinator.loadUnderOneAccount {
            loads += 1
            if loads == 1 {
                // The account changes twice while the first load runs.
                await self.poll(self.reading(self.business, used: 40, plan: "team",
                                             email: "work@example.com"))
                await self.poll(self.reading(self.personal, used: 12, plan: "prolite",
                                             email: "name@example.com"))
            }
            return loads
        }
        XCTAssertEqual(loaded, 2, "the load that ran across the switches is not the one returned")
        XCTAssertEqual(coordinator.liveAccount[.codex], personal)

        XCTAssertFalse(coordinator.adoptShadowTables(.empty, tool: .codex, anchor: nil,
                                                     startedUnder: startedUnder))
        XCTAssertTrue(coordinator.adoptShadowTables(.empty, tool: .codex, anchor: nil,
                                                    startedUnder: coordinator.activation[.codex]))
    }

    /// A load cancelled while it ran across a switch (the History window closed) is not run
    /// again, and returns nothing.
    func testACancelledLoadAcrossASwitchIsNotRepeated() async throws {
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        var loads = 0
        let loaded: Int? = await coordinator.loadUnderOneAccount {
            loads += 1
            await self.poll(self.reading(loads % 2 == 1 ? self.business : self.personal, used: 40,
                                         plan: "team", email: "work@example.com"))
            withUnsafeCurrentTask { $0?.cancel() }
            return loads
        }
        XCTAssertNil(loaded)
        XCTAssertEqual(loads, 1, "no second read after the cancel")
    }

    /// A first proof and a switch ask an open History window to load again: the adopted rows
    /// appear without a refocus. An unchanged poll does not. Only the switch writes an event
    /// and a popover line.
    func testOpenHistoryRefreshesAtFirstProofAndSwitch() async throws {
        var refreshes = 0
        coordinator.onAccountActivated = { refreshes += 1 }

        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        XCTAssertEqual(refreshes, 1, "first proof")
        XCTAssertNil(viewModel.deltaLines[.codex])
        var rows = try await events()
        XCTAssertTrue(rows.isEmpty)
        await poll(reading(personal, used: 10, plan: "prolite", email: "name@example.com"))
        XCTAssertEqual(refreshes, 1)

        await poll(reading(business, used: 40, plan: "team", email: "work@example.com"))
        XCTAssertEqual(refreshes, 2)
        rows = try await events()
        XCTAssertEqual(rows.map(\.eventType), ["account_switched"])
        await poll(reading(business, used: 41, plan: "team", email: "work@example.com"))
        XCTAssertEqual(refreshes, 2)
    }

    // MARK: Second review

    /// A returns after B. Its forecast continues from its own last reading, a plan change that
    /// happened while it was away is recorded as A's, and none of it sends anything.
    func testReturnResumesOwnForecastAndRecordsChangeWithoutNotifying() async throws {
        await poll(reading(personal, used: 10, plan: "plus", email: "name@example.com"))
        await poll(reading(personal, used: 11, plan: "plus", email: "name@example.com"))
        await poll(reading(business, used: 80, plan: "team", email: "work@example.com"))
        let sent = presenter.presented.count

        await poll(reading(personal, used: 13, plan: "prolite", email: "name@example.com"))

        let delta = await coordinator.lastTwoPollDeltaForTesting(tool: .codex)
        XCTAssertEqual(delta, 2, "from A's own 11, not from B's 80")
        let rows = try await events()
        XCTAssertEqual(rows.map(\.eventType),
                       ["account_switched", "account_switched", "plan_changed"])
        let planOwner = try await store.withPool { pool in
            try pool.read { db in
                try String.fetchOne(db, sql: """
                    SELECT account_key FROM discontinuity_events WHERE event_type = 'plan_changed'
                    """)
            }
        }
        XCTAssertEqual(planOwner, personal.rawValue)
        XCTAssertEqual(presenter.presented.count, sent, "\(presenter.presented)")
        XCTAssertEqual(viewModel.codexState.header?.planBadge, "Pro")
    }

    /// Another user in the same workspace, with the same reset time and A blocked: B is not
    /// blocked, has no history, and its own later block is told as its own.
    func testSameWorkspaceAndSameResetBorrowNothing() async throws {
        let colleague = AccountKey.identified(tool: .codex, userId: otherUser,
                                              workspaceId: personalWorkspace)
        let reset = Date().addingTimeInterval(3 * 3600)
        await poll(reading(personal, used: 50, plan: "team", email: "name@example.com",
                           resetsAt: reset))
        await poll(reading(personal, used: 100, plan: "team", email: "name@example.com",
                           blocked: true, resetsAt: reset))
        XCTAssertEqual(presenter.presented, [.overQuota])

        await poll(reading(colleague, used: 40, plan: "team", email: "other@example.com",
                           resetsAt: reset))
        XCTAssertEqual(presenter.presented, [.overQuota], "arrival sends nothing")
        let delta = await coordinator.lastTwoPollDeltaForTesting(tool: .codex)
        XCTAssertNil(delta, "A's readings are not B's history")
        let own = try await count(
            "SELECT COUNT(*) FROM poll_snapshots WHERE account_key = '\(colleague.rawValue)'")
        XCTAssertEqual(own, 1)
        let blockedRows = try await count("""
            SELECT COUNT(*) FROM state_transitions
            WHERE account_key = '\(colleague.rawValue)' AND to_state = 'over_quota'
            """)
        XCTAssertEqual(blockedRows, 0, "A's block is not B's")

        // B's own block in the window with the same reset: its own episode, told once.
        await poll(reading(colleague, used: 100, plan: "team", email: "other@example.com",
                           blocked: true, resetsAt: reset))
        XCTAssertEqual(presenter.presented, [.overQuota, .overQuota])
    }

    /// A load that an account change overtakes every time gives nothing back: the caller keeps
    /// what it shows.
    func testLoadOvertakenEveryTimeReturnsNothing() async throws {
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        var loads = 0
        let loaded: Int? = await coordinator.loadUnderOneAccount {
            loads += 1
            let next = loads % 2 == 1 ? self.business : self.personal
            await self.poll(self.reading(next, used: 40, plan: "team", email: "work@example.com"))
            return loads
        }
        XCTAssertNil(loaded)
        XCTAssertEqual(loads, 4, "bounded")
    }

    /// A local evaluation that starts while a switch is half published is skipped: it would
    /// read part of the old account's state under the new account's generation.
    func testLocalEvaluationDuringPublishIsSkipped() async throws {
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        let signal = LocalDeltaSignal(tool: .codex, subagentCountChanged: false,
                                      surfaceBucketChanged: true)
        // Outside a switch the same signal is evaluated to its end, which reads the adapter's
        // health.
        let before = await codex.healthReads
        await coordinator.handleLocalDeltaForTesting(signal)
        let control = await codex.healthReads
        XCTAssertGreaterThan(control, before, "the control evaluation runs")

        var during: (before: Int, after: Int)?
        coordinator.duringPublishForTesting = { [coordinator, codex] in
            let b = await codex!.healthReads
            await coordinator!.handleLocalDeltaForTesting(signal)
            during = (b, await codex!.healthReads)
        }
        await poll(reading(business, used: 80, plan: "team", email: "work@example.com"))
        coordinator.duringPublishForTesting = nil

        let seen = try XCTUnwrap(during, "the switch ran its publish step")
        XCTAssertEqual(seen.after, seen.before, "nothing is evaluated mid-publish")
        XCTAssertEqual(viewModel.codexState.header?.email, "work@example.com")
    }

    /// A table rebuild that a switch overtook ends later than the new account's rebuild began.
    /// It hands over nothing and does not free the slot the new rebuild holds.
    func testOvertakenRebuildNeitherHandsOverNorFreesTheNewSlot() async throws {
        actor Gate {
            private var waiting: [CheckedContinuation<Void, Never>] = []
            private(set) var arrivals = 0
            func wait() async {
                arrivals += 1
                await withCheckedContinuation { waiting.append($0) }
            }
            func releaseFirst() { if !waiting.isEmpty { waiting.removeFirst().resume() } }
        }
        func until(_ condition: @escaping () async -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                if await condition() { return true }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            return false
        }
        let gate = Gate()
        var ended = 0
        coordinator.beforeShadowAdoptForTesting = { await gate.wait() }
        coordinator.afterShadowRebuildForTesting = { ended += 1 }

        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        coordinator.refreshShadowTablesForTesting(tool: .codex)
        var reached = await until { await gate.arrivals == 1 }
        XCTAssertTrue(reached, "A's rebuild is held before the handover")

        await poll(reading(business, used: 40, plan: "team", email: "work@example.com"))
        coordinator.refreshShadowTablesForTesting(tool: .codex)
        reached = await until { await gate.arrivals == 2 }
        XCTAssertTrue(reached, "B's rebuild started: the switch freed the slot")

        // A's rebuild ends first.
        await gate.releaseFirst()
        reached = await until { ended == 1 }
        XCTAssertTrue(reached)
        XCTAssertTrue(coordinator.isShadowRebuildInFlightForTesting(tool: .codex),
                      "B's rebuild still holds the slot")

        await gate.releaseFirst()
        reached = await until { ended == 2 }
        XCTAssertTrue(reached)
        XCTAssertFalse(coordinator.isShadowRebuildInFlightForTesting(tool: .codex))
    }

    /// A dismissed notice with no window, from before notices named one: nothing is marked,
    /// since it cannot be told whose notice it was. Both tools name their account.
    func testDismissalOfANoticeWithNoWindow() {
        XCTAssertEqual(PollCoordinator.dismissal(window: 1_700_000_000),
                       .namedWindow(1_700_000_000))
        XCTAssertEqual(PollCoordinator.dismissal(window: nil), .none)
    }

    // MARK: Past sessions get their account

    /// Writes a session file whose first line names `account` (nil: no tag), and stores one
    /// event of it with no account, as a build from before accounts were stored left it.
    private func pastSession(_ name: String, workspace: String?) async throws {
        let sessions = directory.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let tag = workspace.map {
            #","creator_user_id":"\#(user)","creator_account_id":"\#($0)""#
        } ?? ""
        try Data((#"{"type":"session_meta","payload":{"originator":"codex_cli_rs","source":"cli"\#(tag)}}"#
                  + "\n").utf8)
            .write(to: sessions.appendingPathComponent("\(name).jsonl"))
        try await store.writeTokenEvents([TokenEvent(
            tool: .codex, sessionId: name, project: "/synthetic", model: "gpt-synthetic",
            surfaceBucket: "CLI", slug: nil, startedAt: Date(timeIntervalSince1970: 1_800_000_000),
            inputTokens: 10, outputTokens: 5, cacheCreationTokens: 0, cacheReadTokens: 0,
            recordedAt: Date(timeIntervalSince1970: 1_800_000_000), dedupKey: "\(name)_1",
            legacyDedupKey: nil, originator: "codex_cli_rs")])
    }

    private func owner(_ session: String) async throws -> String? {
        try await store.withPool { pool in
            try pool.read { db in
                try String.fetchOne(db, sql: """
                    SELECT account_key FROM local_sessions WHERE session_id = ? AND tool = 'codex'
                    """, arguments: [session])
            }
        }
    }

    /// The pass runs before any poll, with no live account, and records its completion; an
    /// untagged session stays unassigned. An open History window loads again.
    func testPassRunsWithNoLiveAccount() async throws {
        try await pastSession("rollout-personal", workspace: personalWorkspace)
        try await pastSession("rollout-business", workspace: businessWorkspace)
        try await pastSession("rollout-untagged", workspace: nil)
        var refreshes = 0
        var switches = 0
        coordinator.onSessionOwnersAssigned = { refreshes += 1 }
        coordinator.onAccountActivated = { switches += 1 }
        XCTAssertNil(coordinator.liveAccount[.codex])

        await coordinator.runSessionOwnerPass(tool: .codex)

        let ownerOfPersonal = try await owner("rollout-personal")
        let ownerOfBusiness = try await owner("rollout-business")
        let ownerOfUntagged = try await owner("rollout-untagged")
        XCTAssertEqual(ownerOfPersonal, personal.rawValue)
        XCTAssertEqual(ownerOfBusiness, business.rawValue)
        XCTAssertNil(ownerOfUntagged)
        let stamp = try await store.readSetting(key: "jsonl_account_tag_done_codex_v2")
        XCTAssertNotNil(stamp)
        XCTAssertEqual(refreshes, 1)
        XCTAssertEqual(switches, 0, "no account changed: History keeps what it shows meanwhile")
    }

    /// Owners stored for past sessions can name another account, which takes older rows out of
    /// the Plan check's early look: the pass asks for a read through the refresher, with no
    /// poll, and a pass that stores no owner asks for none.
    func testStoredOwnersReadThePlanCheckAgain() async throws {
        let script = LoadScript(.noReadings)
        let vm = PlanCheckViewModel(tools: [.codex], load: { _, _ in try await script.load() },
                                    save: { _, _, _ in }, copy: { _ in true })
        let refresher = PlanCheckRefresher()
        refresher.attach(vm)
        refresher.listen(to: coordinator)
        refresher.accountChanged(.codex, to: personal)
        for _ in 0..<20 { await Task.yield() }
        let before = await script.count

        try await pastSession("rollout-business", workspace: businessWorkspace)
        await coordinator.runSessionOwnerPass(tool: .codex)
        for _ in 0..<20 { await Task.yield() }
        let after = await script.count
        XCTAssertEqual(after, before + 1, "one read, with no poll")

        try await store.writeSetting(key: "jsonl_account_tag_done_codex_v2", value: nil)
        await coordinator.runSessionOwnerPass(tool: .codex)
        for _ in 0..<20 { await Task.yield() }
        let again = await script.count
        XCTAssertEqual(again, after, "nothing new stored, nothing to read")
    }

    /// A pass whose write fails records no completion, so the next launch runs it again; the
    /// second run finishes the job and records it.
    func testPassWithAFailedWriteRunsAgain() async throws {
        try await pastSession("rollout-personal", workspace: personalWorkspace)
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    CREATE TRIGGER refuse_owner BEFORE UPDATE OF account_key ON local_sessions
                    BEGIN SELECT RAISE(ABORT, 'refused'); END
                    """)
            }
        }
        await coordinator.runSessionOwnerPass(tool: .codex)
        var stamp = try await store.readSetting(key: "jsonl_account_tag_done_codex_v2")
        XCTAssertNil(stamp)
        var ownerOfPersonal = try await owner("rollout-personal")
        XCTAssertNil(ownerOfPersonal)

        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: "DROP TRIGGER refuse_owner") }
        }
        await coordinator.runSessionOwnerPass(tool: .codex)
        stamp = try await store.readSetting(key: "jsonl_account_tag_done_codex_v2")
        XCTAssertNotNil(stamp)
        ownerOfPersonal = try await owner("rollout-personal")
        XCTAssertEqual(ownerOfPersonal, personal.rawValue)
    }

    /// A session file that exists and cannot be opened keeps the pass from recording its
    /// completion; once it can be read, the next run gives its session the owner and is done.
    func testPassWithAnUnreadableFileRunsAgain() async throws {
        try await pastSession("rollout-personal", workspace: personalWorkspace)
        let file = directory.appendingPathComponent("sessions/rollout-personal.jsonl")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        await coordinator.runSessionOwnerPass(tool: .codex)
        var stamp = try await store.readSetting(key: "jsonl_account_tag_done_codex_v2")
        XCTAssertNil(stamp)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        await coordinator.runSessionOwnerPass(tool: .codex)
        stamp = try await store.readSetting(key: "jsonl_account_tag_done_codex_v2")
        XCTAssertNotNil(stamp)
        let ownerOfPersonal = try await owner("rollout-personal")
        XCTAssertEqual(ownerOfPersonal, personal.rawValue)
    }

    /// The popover's local figures are computed again when the pass completes, from the reading
    /// on screen: a past session of the live account counts for it at once, not at the next poll.
    func testPassRecomputesTheLocalFiguresFromTheReadingOnScreen() async throws {
        let at = Date().addingTimeInterval(-3_600)
        let sessions = directory.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try Data((#"{"type":"session_meta","payload":{"originator":"codex_cli_rs","source":"cli","creator_user_id":"\#(user)","creator_account_id":"\#(personalWorkspace)"}}"#
                  + "\n").utf8)
            .write(to: sessions.appendingPathComponent("rollout-past.jsonl"))
        // Stored by a build from before accounts were recorded: no owner.
        try await store.writeTokenEvents([TokenEvent(
            tool: .codex, sessionId: "rollout-past", project: "/synthetic", model: "gpt-synthetic",
            surfaceBucket: "CLI", slug: nil, startedAt: at, inputTokens: 10, outputTokens: 5,
            cacheCreationTokens: 0, cacheReadTokens: 0, recordedAt: at,
            dedupKey: "rollout-past_1", legacyDedupKey: nil, originator: "codex_cli_rs")])
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))

        var redrawn: [LocalAttribution?] = []
        coordinator.onCachedRedrawForTesting = { _, local in redrawn.append(local) }
        await coordinator.runSessionOwnerPass(tool: .codex)

        XCTAssertEqual(redrawn.count, 1, "one redraw from the reading on screen")
        let local = try XCTUnwrap(redrawn.first ?? nil)
        XCTAssertEqual(local.lastActivityAt?.timeIntervalSince1970 ?? 0,
                       at.timeIntervalSince1970, accuracy: 1,
                       "the past session now counts for the live account")
    }

    // MARK: The popover's day report across a switch

    /// Stores one of today's events of a session that `account` started (nil: a session file
    /// with no tag).
    private func todaysSession(_ name: String, account: AccountKey?, tokens: Int,
                               project: String = "/synthetic",
                               ago: TimeInterval = 60) async throws {
        let at = Date().addingTimeInterval(-ago)
        var event = TokenEvent(
            tool: .codex, sessionId: name, project: project, model: "gpt-synthetic",
            surfaceBucket: "CLI", slug: nil, startedAt: at, inputTokens: tokens, outputTokens: 0,
            cacheCreationTokens: 0, cacheReadTokens: 0, recordedAt: at, dedupKey: "\(name)_1",
            legacyDedupKey: nil, originator: "codex_cli_rs")
        event.accountKey = account
        try await store.writeTokenEvents([event])
    }

    /// Waits, a bounded time, until `condition` holds.
    private func until(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private var shownTokens: Int? { viewModel.dailyReport(for: .codex)?.report?.totalTokens }

    /// A's populated day, then B with none: from the switch on, nothing of A is shown, and no
    /// report handed over after the switch carries A's work.
    func testDayReportOfPopulatedAIsNotShownUnderEmptyB() async throws {
        try await todaysSession("rollout-a", account: personal, tokens: 700)
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        let aShown = await until { self.shownTokens == 700 }
        XCTAssertTrue(aShown, "A's own day is shown")

        var applied: [Int?] = []
        coordinator.onDailyReportAppliedForTesting = { _, state in
            applied.append(state.report?.totalTokens)
        }
        await poll(reading(business, used: 40, plan: "team", email: "work@example.com"))
        XCTAssertNotEqual(shownTokens, 700, "A's day is gone at the switch")
        let bShown = await until { self.shownTokens == 0 }
        XCTAssertTrue(bShown, "B's own, empty day is shown")
        XCTAssertFalse(applied.contains(700), "no report after the switch carries A: \(applied)")
    }

    /// B's first read fails: the failure keeps nothing of A to show in its place.
    func testFailedFirstReadUnderBRetainsNothingOfA() async throws {
        try await todaysSession("rollout-a", account: personal, tokens: 700)
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        let aShown = await until { self.shownTokens == 700 }
        XCTAssertTrue(aShown)
        await poll(reading(business, used: 40, plan: "team", email: "work@example.com"))

        struct ReadFailed: Error {}
        coordinator.finishDailyRefresh(tool: .codex, reason: "test", result: .failure(ReadFailed()),
                                       now: Date(), startedUnder: coordinator.activation[.codex])
        guard case .unavailable(let retained, _) = viewModel.dailyReport(for: .codex) else {
            return XCTFail("the failure is shown")
        }
        XCTAssertNil(retained, "nothing of A stands in for B's failed read")
    }

    /// A, B, then A again: each shows its own day only.
    func testDayReportFollowsABA() async throws {
        try await todaysSession("rollout-a", account: personal, tokens: 700)
        try await todaysSession("rollout-b", account: business, tokens: 40)
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        var shown = await until { self.shownTokens == 700 }
        XCTAssertTrue(shown, "A")
        await poll(reading(business, used: 40, plan: "team", email: "work@example.com"))
        shown = await until { self.shownTokens == 40 }
        XCTAssertTrue(shown, "B")
        await poll(reading(personal, used: 12, plan: "prolite", email: "name@example.com"))
        shown = await until { self.shownTokens == 700 }
        XCTAssertTrue(shown, "A again")
    }

    /// A read asked for while the switch is half published waits for it: it would carry B's
    /// generation and still read A's sessions.
    func testDayReportAskedForDuringPublishReadsTheIncomingAccount() async throws {
        try await todaysSession("rollout-a", account: personal, tokens: 700)
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        let aShown = await until { self.shownTokens == 700 }
        XCTAssertTrue(aShown)

        var applied: [Int?] = []
        coordinator.onDailyReportAppliedForTesting = { _, state in
            applied.append(state.report?.totalTokens)
        }
        coordinator.duringPublishForTesting = { [coordinator] in
            coordinator!.refreshDailyReport(.codex, reason: "test")
            // Give a read that did start the time to finish under the half-published switch.
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        await poll(reading(business, used: 40, plan: "team", email: "work@example.com"))
        coordinator.duringPublishForTesting = nil
        let bShown = await until { self.shownTokens == 0 }
        XCTAssertTrue(bShown)
        XCTAssertFalse(applied.contains(700), "a mid-publish read showed A's day: \(applied)")
    }

    /// The History window hears of a switch before the coordinator's first suspension: a page
    /// it holds for the outgoing account is never checked against the activation again, so it
    /// must leave before anything can show it. A page read while the switch is being published
    /// waits for it and is the incoming account's.
    func testHistoryDropsTheOutgoingAccountBeforeThePublishPause() async throws {
        try await todaysSession("rollout-a", account: personal, tokens: 700)
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        let aPage = await coordinator.historyPage(period: .thirtyDays)
        XCTAssertTrue(aPage?.allStrings.contains("700") == true, "A's work: \(aPage?.allStrings ?? [])")

        var told = 0
        coordinator.onAccountActivated = { told += 1 }
        var toldAtPause: Int?
        var readDuringPublish: Task<HistoryPage?, Never>?
        coordinator.duringPublishForTesting = { [coordinator] in
            toldAtPause = told
            readDuringPublish = Task { await coordinator!.historyPage(pick: { .thirtyDays }) }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        await poll(reading(business, used: 40, plan: "team", email: "work@example.com"))
        coordinator.duringPublishForTesting = nil
        XCTAssertEqual(toldAtPause, 1, "History was told before the pause")
        XCTAssertEqual(told, 1, "and once")
        let bPage = await readDuringPublish?.value
        XCTAssertNotNil(bPage)
        XCTAssertFalse(bPage?.allStrings.contains("700") ?? true, "a mid-publish read showed A's work")
    }

    /// At launch a day report can be read before restore told the engine the live account, so
    /// it counts every session of the tool. Shown or still in flight, it does not outlive the
    /// restore.
    func testDayReportReadBeforeRestoreDoesNotSurviveIt() async throws {
        try await todaysSession("rollout-a", account: personal, tokens: 700)
        try await todaysSession("rollout-b", account: business, tokens: 40)
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        await poll(reading(business, used: 40, plan: "team", email: "work@example.com"))

        viewModel = AppViewModel()
        coordinator = makeCoordinator(viewModel: viewModel)
        let everySession = DailyLocalReport(
            tool: .codex, dayStart: Calendar.current.startOfDay(for: Date()), readUntil: Date(),
            totalTokens: 740, sessionCount: 2, cacheHitRatio: nil, projects: [],
            lastEventAt: nil, value: 0, surfaces: [])
        let beforeRestore = coordinator.activation[.codex]
        coordinator.finishDailyRefresh(tool: .codex, reason: "test", result: .success(everySession),
                                       now: Date(), startedUnder: beforeRestore)
        XCTAssertEqual(shownTokens, 740, "shown before restore")

        await coordinator.restoreForTesting()
        XCTAssertNotEqual(shownTokens, 740, "a report shown before restore is taken away")
        coordinator.finishDailyRefresh(tool: .codex, reason: "test", result: .success(everySession),
                                       now: Date(), startedUnder: beforeRestore)
        XCTAssertNotEqual(shownTokens, 740, "a read in flight across the restore is dropped")
        let own = await until { self.shownTokens == 40 }
        XCTAssertTrue(own, "the live account's own day is read")
    }

    /// The first identified account's day also holds the sessions that name no account, at first
    /// proof, after A → B → A and after a relaunch; the other account's day never does. With a
    /// reading stored before accounts were tracked (the first account also adopts it) and on a
    /// fresh database with none.
    func testFirstAccountDayHoldsSessionsWithNoAccount() async throws {
        try await walkFirstAccountDay(withOldReading: true)
    }

    func testFirstAccountDayHoldsSessionsWithNoAccountOnAFreshDatabase() async throws {
        try await walkFirstAccountDay(withOldReading: false)
    }

    private func walkFirstAccountDay(withOldReading: Bool) async throws {
        if withOldReading {
            try await store.writePoll(snapshot: reading(nil, used: 5, plan: nil, email: nil),
                                      now: Date().addingTimeInterval(-3600))
        }
        try await todaysSession("rollout-a", account: personal, tokens: 700)
        try await todaysSession("rollout-b", account: business, tokens: 40)
        try await todaysSession("rollout-u", account: nil, tokens: 7)
        // The owner pass over past files (none here) is complete.
        await coordinator.runSessionOwnerPass(tool: .codex)
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        let adopted = try await store.knownAccounts(tool: .codex)
            .contains { $0.adoptedHistoryBefore != nil }
        XCTAssertEqual(adopted, withOldReading)
        var shown = await until { self.shownTokens == 707 }
        XCTAssertTrue(shown, "A, the first account: its own and the unowned session")
        await poll(reading(business, used: 40, plan: "team", email: "work@example.com"))
        shown = await until { self.shownTokens == 40 }
        XCTAssertTrue(shown, "B: its own only")
        await poll(reading(personal, used: 12, plan: "prolite", email: "name@example.com"))
        shown = await until { self.shownTokens == 707 }
        XCTAssertTrue(shown, "A again")

        viewModel = AppViewModel()
        coordinator = makeCoordinator(viewModel: viewModel)
        await coordinator.restoreForTesting()
        shown = await until { self.shownTokens == 707 }
        XCTAssertTrue(shown, "A after a relaunch")
    }

    /// One of today's events of a session stored by a build from before owners were recorded:
    /// no owner in the database, and a session file that names `workspace` (nil: no tag).
    private func legacyTodaysSession(_ name: String, workspace: String?,
                                     tokens: Int) async throws {
        let sessions = directory.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let tag = workspace.map {
            #","creator_user_id":"\#(user)","creator_account_id":"\#($0)""#
        } ?? ""
        try Data((#"{"type":"session_meta","payload":{"originator":"codex_cli_rs","source":"cli"\#(tag)}}"#
                  + "\n").utf8)
            .write(to: sessions.appendingPathComponent("\(name).jsonl"))
        try await todaysSession(name, account: nil, tokens: tokens)
    }

    /// Shows the day report read now and returns its tokens.
    private func freshDayTokens() async -> Int? {
        var applied: Int??
        coordinator.onDailyReportAppliedForTesting = { _, state in applied = state.report?.totalTokens }
        coordinator.refreshDailyReport(.codex, reason: "test")
        _ = await until { applied != nil }
        coordinator.onDailyReportAppliedForTesting = nil
        return applied ?? nil
    }

    /// Before the owner pass is recorded as complete, a session with no owner may be one whose
    /// file names another account: the first account reads neither it nor an untagged one. After
    /// a pass that could not complete still neither, and the pass runs again; after a complete
    /// pass the untagged session is the first account's and the other one is its account's.
    func testFirstAccountReadsNoUnownedSessionBeforeTheOwnerPassCompletes() async throws {
        try await todaysSession("rollout-a", account: personal, tokens: 700)
        try await legacyTodaysSession("rollout-b", workspace: businessWorkspace, tokens: 40)
        try await legacyTodaysSession("rollout-u", workspace: nil, tokens: 7)
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        var tokens = await freshDayTokens()
        XCTAssertEqual(tokens, 700, "before the pass: neither")

        let file = directory.appendingPathComponent("sessions/rollout-b.jsonl")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        await coordinator.runSessionOwnerPass(tool: .codex)
        var stamp = try await store.readSetting(key: SQLiteStore.sessionOwnerPassKey(tool: .codex))
        XCTAssertNil(stamp, "the pass could not complete")
        tokens = await freshDayTokens()
        XCTAssertEqual(tokens, 700, "after a pass that could not complete: neither")

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        await coordinator.runSessionOwnerPass(tool: .codex)
        stamp = try await store.readSetting(key: SQLiteStore.sessionOwnerPassKey(tool: .codex))
        XCTAssertNotNil(stamp, "it ran again and completed")
        let shown = await until { self.shownTokens == 707 }
        XCTAssertTrue(shown, "after the pass: the untagged session only")
        let history = try await store.historyOwner(tool: .codex)
        XCTAssertEqual(history.localOwner, .withUnowned(personal))
    }

    /// A failed read of "is this the first account" at launch is not kept as "no": the account
    /// reads its own sessions only meanwhile, and its next successful poll, with no switch, reads
    /// it again and the sessions with no owner come back.
    func testFailedFirstAccountLookupRecoversAtTheNextPoll() async throws {
        try await todaysSession("rollout-a", account: personal, tokens: 700)
        try await todaysSession("rollout-u", account: nil, tokens: 7)
        await coordinator.runSessionOwnerPass(tool: .codex)
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        var shown = await until { self.shownTokens == 707 }
        XCTAssertTrue(shown)

        // The relaunch reads with the account table out of reach: the lookup fails.
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: "ALTER TABLE known_accounts RENAME TO known_accounts_away")
            }
        }
        viewModel = AppViewModel()
        coordinator = makeCoordinator(viewModel: viewModel)
        await coordinator.restoreForTesting()
        let tokens = await freshDayTokens()
        XCTAssertEqual(tokens, 700, "unknown: own sessions only")

        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: "ALTER TABLE known_accounts_away RENAME TO known_accounts")
            }
        }
        let activations = coordinator.activation[.codex]
        await poll(reading(personal, used: 10, plan: "prolite", email: "name@example.com"))
        XCTAssertEqual(coordinator.activation[.codex], activations, "no switch")
        shown = await until { self.shownTokens == 707 }
        XCTAssertTrue(shown, "read again at the next poll")
    }

    // MARK: Usage breakdown periods (docs/spec/usage-breakdown.md, "By project")

    private struct ReadFailed: Error {}

    private func report(tokens: Int, identity: LocalReportIdentity?) -> DailyLocalReport {
        DailyLocalReport(tool: .codex, dayStart: identity?.start ?? Date(), readUntil: Date(),
                         totalTokens: tokens, sessionCount: 1, cacheHitRatio: nil, projects: [],
                         lastEventAt: nil, value: 0, readAt: Date(), identity: identity)
    }

    /// Makes `span` the span the reading on screen resolved `period` to, as a resolution of that
    /// same reading would.
    private func resolve(_ period: LocalReportPeriod, _ span: LocalPeriodSpan) {
        let held = viewModel.readingSpans(for: .codex)
        var spans = held?.spans ?? [:]
        spans[period] = span
        viewModel.applyReadingSpans(tool: .codex, ReadingSpans(reading: held?.reading ?? 0,
                                                               spans: spans, validUntil: nil))
    }

    private func identity(_ period: LocalReportPeriod, start: Date) -> LocalReportIdentity {
        LocalReportIdentity(tool: .codex, account: personal, owner: nil, period: period,
                            start: start)
    }

    /// Today's failed read keeps the earlier report on the same day, and nothing after midnight.
    func testTodaysFailureRetainsOnlyTheSameDay() async throws {
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        let day = Calendar.current.startOfDay(for: Date())
        let held = report(tokens: 700, identity: identity(.today, start: day))
        viewModel.applyDailyReport(tool: .codex, .available(held))

        coordinator.finishDailyRefresh(tool: .codex, reason: "test", result: .failure(ReadFailed()),
                                       now: Date(), startedUnder: coordinator.activation[.codex],
                                       requested: identity(.today, start: day))
        guard case .unavailable(let kept, _) = viewModel.dailyReport(for: .codex) else {
            return XCTFail("the failure is shown")
        }
        XCTAssertEqual(kept?.totalTokens, 700, "a same-day retry keeps the day")

        viewModel.applyDailyReport(tool: .codex, .available(held))
        // A read that started after midnight (tomorrow's identity), handed over after midnight.
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        coordinator.clock = { tomorrow.addingTimeInterval(5) }
        coordinator.finishDailyRefresh(tool: .codex, reason: "test", result: .failure(ReadFailed()),
                                       now: Date(), startedUnder: coordinator.activation[.codex],
                                       requested: identity(.today, start: tomorrow))
        guard case .unavailable(let dropped, _) = viewModel.dailyReport(for: .codex) else {
            return XCTFail("the failure is shown")
        }
        XCTAssertNil(dropped, "yesterday's projects never stand in after midnight")
    }

    /// A period's failed read keeps the earlier report only for the same window.
    func testAPeriodsFailureRetainsOnlyTheSameWindow() async throws {
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com",
                           weekly: 20))
        let start = Date().addingTimeInterval(-2 * 86_400)
        let week = LocalPeriodSpan.interval(DateInterval(start: start, end: Date()))
        resolve(.thisWeek, week)
        let held = report(tokens: 900, identity: identity(.thisWeek, start: start))
        func hold() {
            viewModel.applyPeriodReport(tool: .codex, period: .thisWeek,
                                        PeriodReportEntry(state: .read(.available(held)),
                                                          span: week))
        }
        hold()
        coordinator.finishPeriodRefresh(tool: .codex, period: .thisWeek, reason: "test",
                                        span: week, requested: identity(.thisWeek, start: start),
                                        result: .failure(ReadFailed()), now: Date(),
                                        startedUnder: coordinator.activation[.codex])
        XCTAssertEqual(
            viewModel.periodReport(for: .codex, period: .thisWeek)?.state.report?.totalTokens, 900)

        hold()
        let next = start.addingTimeInterval(604_800)
        let nextWeek = LocalPeriodSpan.interval(DateInterval(start: next, end: next))
        resolve(.thisWeek, nextWeek)
        coordinator.finishPeriodRefresh(tool: .codex, period: .thisWeek, reason: "test",
                                        span: nextWeek,
                                        requested: identity(.thisWeek, start: next),
                                        result: .failure(ReadFailed()), now: Date(),
                                        startedUnder: coordinator.activation[.codex])
        XCTAssertNil(viewModel.periodReport(for: .codex, period: .thisWeek)?.state.report,
                     "another week's numbers never stand in")
    }

    /// An unstarted five-hour window is handed over as such: no read.
    func testAnUnstartedFiveHourIsNotRead() async throws {
        let unstarted = QuotaSnapshot(
            tool: .codex, primaryUsedPct: 0, primaryResetsAt: nil, primaryWindowSeconds: 18_000,
            secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: false,
            source: .appServerRPC, email: "name@example.com", planType: "prolite",
            accountKey: personal)
        await poll(unstarted)
        var applied: [LocalPeriodReportState] = []
        coordinator.onPeriodReportAppliedForTesting = { _, _, state in applied.append(state) }
        coordinator.refreshPeriodReport(.codex, .fiveHour, reason: "test")
        let done = await until { !applied.isEmpty }
        XCTAssertTrue(done)
        // The daily read after the poll may hand the shown step over too; never as a read.
        XCTAssertTrue(applied.allSatisfy { $0 == .noSpan(.notStarted) }, "\(applied)")
    }

    /// Lets the daily read after a poll, and the period read it brings, land first.
    private func settle() async {
        var landed = false
        coordinator.onPeriodReportAppliedForTesting = { _, period, _ in
            if period == .fiveHour { landed = true }
        }
        _ = await until { landed }
    }

    /// A request for the same window while a read is in flight: the finished read is still
    /// handed over, then the coalesced read runs and is handed over too. A steady stream of
    /// requests can never keep a finished report off the screen.
    func testARequestForTheSameWindowStillPublishesThenReadsAgain() async throws {
        try await todaysSession("rollout-a", account: personal, tokens: 700)
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com",
                           weekly: 20))
        await settle()
        var applied: [LocalPeriodReportState] = []
        coordinator.onPeriodReportAppliedForTesting = { _, period, state in
            if period == .thisWeek { applied.append(state) }
        }
        var asked = false
        coordinator.beforePeriodFinishForTesting = { [coordinator] in
            guard !asked else { return }
            asked = true
            await MainActor.run { coordinator!.refreshPeriodReport(.codex, .thisWeek,
                                                                   reason: "local update") }
        }
        coordinator.refreshPeriodReport(.codex, .thisWeek, reason: "test")
        let done = await until { applied.count >= 2 }
        XCTAssertTrue(done, "the first read, then the coalesced one: \(applied)")
        XCTAssertEqual(applied.map { $0.report?.totalTokens }, [700, 700])
    }

    /// The week ends while its read is in flight: that read is never handed over, and the next
    /// week's read is. Each week has a project of its own, so what is visible tells them apart.
    func testAReadOfAWeekThatEndedMeanwhileIsNeverHandedOver() async throws {
        try await todaysSession("week-a", account: personal, tokens: 500, project: "/alpha",
                                ago: 2 * 3600)
        try await todaysSession("week-b", account: personal, tokens: 300, project: "/beta")
        let weekA = Date().addingTimeInterval(4 * 86_400)
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com",
                           weekly: 20, weeklyResetsAt: weekA))
        await settle()
        var applied: [LocalPeriodReportState] = []
        coordinator.onPeriodReportAppliedForTesting = { _, period, state in
            if period == .thisWeek { applied.append(state) }
        }
        // Week B began 30 minutes ago: `/alpha` (two hours ago) is week A's alone.
        let weekB = Date().addingTimeInterval(604_800 - 30 * 60)
        var rolled = false
        var during: [String?]?
        coordinator.beforePeriodFinishForTesting = { [weak self] in
            guard let self, !rolled else { return }
            rolled = true
            await self.poll(reading(personal, used: 9, plan: "prolite",
                                    email: "name@example.com", weekly: 1, weeklyResetsAt: weekB))
            during = await MainActor.run {
                self.viewModel.periodReport(for: .codex, period: .thisWeek)?
                    .state.report?.projects.map(\.name)
            }
        }
        coordinator.refreshPeriodReport(.codex, .thisWeek, reason: "test")
        let done = await until { applied.contains { $0.report != nil } }
        XCTAssertTrue(done, "week B's read lands: \(applied)")
        XCTAssertNil(during ?? nil, "no week A projects while week B is read")
        let names = applied.compactMap { $0.report }.map { $0.projects.map(\.name) }
        XCTAssertEqual(names, [["/beta"]], "week A's read is never handed over")
        let shown = viewModel.periodReport(for: .codex, period: .thisWeek)
        XCTAssertEqual(shown?.state.report?.projects.map(\.name), ["/beta"])
        XCTAssertEqual(shown?.span.interval?.start.timeIntervalSince1970 ?? 0,
                       weekB.addingTimeInterval(-604_800).timeIntervalSince1970, accuracy: 1,
                       "read for week B's span")
    }

    /// A clock the test moves; the coordinator reads and hands over at its time.
    private final class TestClock { var now = Date() }

    /// The reading changes after the read's window was checked again and before the hand-over:
    /// the same reset, now with a start the provider supplies (the week starts 30 minutes ago).
    /// The hand-over decides on the reading as it is then, so the read of the fallback week (with
    /// `/alpha`, two hours ago) is never handed over; the read of the new population is.
    func testTheHandOverDecidesOnTheReadingAsItIsAfterTheRecheck() async throws {
        try await todaysSession("early", account: personal, tokens: 500, project: "/alpha",
                                ago: 2 * 3600)
        try await todaysSession("late", account: personal, tokens: 300, project: "/beta")
        let weekly = Date().addingTimeInterval(4 * 86_400)
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com",
                           weekly: 20, weeklyResetsAt: weekly))
        await settle()
        var applied: [LocalPeriodReportState] = []
        coordinator.onPeriodReportAppliedForTesting = { _, period, state in
            if period == .thisWeek { applied.append(state) }
        }
        let split = WeeklySplit(rows: [WeeklySplit.Row(key: "codex", displayName: "Codex",
                                                       percentOfLimit: 20, percentOfUsage: 100)!],
                                windowStartedAt: Date().addingTimeInterval(-30 * 60), asOf: nil)
        var changed = false
        coordinator.beforePeriodPublishForTesting = { [weak self] in
            guard let self, !changed else { return }
            changed = true
            await self.poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com",
                                    weekly: 21, weeklyResetsAt: weekly, weeklySplit: split))
        }
        coordinator.refreshPeriodReport(.codex, .thisWeek, reason: "test")
        let done = await until { applied.contains { $0.report != nil } }
        XCTAssertTrue(done, "\(applied)")
        let names = applied.compactMap { $0.report }.map { $0.projects.map(\.name) }
        XCTAssertEqual(names, [["/beta"]], "the fallback week's read is never handed over")
    }

    /// A weekly read is released after the five-hour primary has expired and a freshness tick
    /// has removed it. The hand-over renders at its own time: the header and the switch stay
    /// without the expired window.
    func testAWeeklyReadReleasedAfterTheFiveHourExpiredLeavesItGone() async throws {
        let clock = TestClock()
        coordinator.clock = { clock.now }
        try await todaysSession("rollout-a", account: personal, tokens: 700)
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com",
                           weekly: 20, resetsIn: 3 * 3600))
        await settle()
        viewModel.selectPeriod(.thisWeek, tool: .codex, now: clock.now)
        XCTAssertTrue(viewModel.codexState.localActivity?.steps.contains { $0.period == .fiveHour }
                      ?? false, "the window is there before it expires")
        var applied: [LocalPeriodReportState] = []
        coordinator.onPeriodReportAppliedForTesting = { _, period, state in
            if period == .thisWeek { applied.append(state) }
        }
        var atTick: [LocalReportPeriod]?
        var headerAtTick: AccountLimitID?
        coordinator.beforePeriodFinishForTesting = { [weak self] in
            guard let self, atTick == nil else { return }
            await MainActor.run {
                clock.now = clock.now.addingTimeInterval(3 * 3600 + 120)
                self.viewModel.refreshFreshness(now: clock.now)
                atTick = self.viewModel.codexState.localActivity?.steps.map(\.period)
                headerAtTick = self.viewModel.codexState.header?.limit?.id
            }
        }
        coordinator.refreshPeriodReport(.codex, .thisWeek, reason: "test")
        let done = await until { applied.contains { $0.report != nil } }
        XCTAssertTrue(done, "\(applied)")
        let tick = try XCTUnwrap(atTick)
        XCTAssertFalse(tick.contains(.fiveHour), "the tick removed the expired window")
        XCTAssertEqual(viewModel.codexState.localActivity?.steps.map(\.period), tick)
        XCTAssertEqual(viewModel.codexState.header?.limit?.id, headerAtTick)
        XCTAssertEqual(viewModel.codexState.localActivity?.summary?.value, "700 tokens · 1 thread")
    }

    /// Today's read is held across the real day change: when it completes, yesterday's projects
    /// and value are not handed over, and today is read again. A failure of such a read keeps
    /// nothing of yesterday either.
    func testATodayReadHeldAcrossMidnightIsNotHandedOver() async throws {
        let clock = TestClock()
        coordinator.clock = { clock.now }
        try await todaysSession("rollout-a", account: personal, tokens: 700)
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        let first = await until { self.shownTokens == 700 }
        XCTAssertTrue(first)
        var applied: [DailyLocalReportState] = []
        coordinator.onDailyReportAppliedForTesting = { _, state in applied.append(state) }
        let tomorrow = Calendar.current.date(
            byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: clock.now))!
        var crossed = false
        coordinator.beforeDailyFinishForTesting = {
            guard !crossed else { return }
            crossed = true
            await MainActor.run { clock.now = tomorrow.addingTimeInterval(5) }
        }
        coordinator.refreshDailyReport(.codex, reason: "test")
        let done = await until { !applied.isEmpty }
        XCTAssertTrue(done)
        XCTAssertFalse(applied.contains { $0.report?.totalTokens == 700 },
                       "yesterday's read is never handed over: \(applied)")
        XCTAssertEqual(viewModel.dailyReport(for: .codex)?.report?.dayStart, tomorrow)
        XCTAssertEqual(viewModel.dailyReport(for: .codex)?.report?.totalTokens, 0)

        // The failure of a read that asked for yesterday, handed over today.
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: tomorrow)!
        let held = report(tokens: 700, identity: identity(.today, start: yesterday))
        viewModel.applyDailyReport(tool: .codex, .available(held))
        applied = []
        coordinator.finishDailyRefresh(tool: .codex, reason: "test", result: .failure(ReadFailed()),
                                       now: yesterday.addingTimeInterval(86_000),
                                       startedUnder: coordinator.activation[.codex],
                                       requested: identity(.today, start: yesterday))
        _ = await until { !applied.isEmpty }
        XCTAssertFalse(applied.contains { $0.report?.totalTokens == 700 },
                       "yesterday's numbers never stand in: \(applied)")
    }

    /// A five-hour window whose reset moves forward 30 s after the read's window was checked
    /// again: within the reset jitter, but the window's start moved, and `/edge`, whose only
    /// request was ten seconds after the old start, is outside the new window. The read of the
    /// old window is never handed over; the read of the new one is.
    func testAResetMovedWithinTheJitterAfterTheRecheckIsNeverHandedOver() async throws {
        let base = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        try await todaysSession("edge", account: personal, tokens: 500, project: "/edge", ago: 90)
        try await todaysSession("late", account: personal, tokens: 300, project: "/late", ago: 10)
        let reset = base.addingTimeInterval(18_000 - 100)
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com",
                           resetsAt: reset))
        await settle()
        XCTAssertEqual(viewModel.shownPeriod(.codex), .fiveHour)
        var applied: [LocalPeriodReportState] = []
        coordinator.onPeriodReportAppliedForTesting = { _, period, state in
            if period == .fiveHour { applied.append(state) }
        }
        var moved = false
        coordinator.beforePeriodPublishForTesting = { [weak self] in
            guard let self, !moved else { return }
            moved = true
            await self.poll(reading(personal, used: 9, plan: "prolite",
                                    email: "name@example.com",
                                    resetsAt: reset.addingTimeInterval(30)))
        }
        coordinator.refreshPeriodReport(.codex, .fiveHour, reason: "test")
        let done = await until {
            applied.contains { $0.report?.projects.map(\.name) == ["/late"] }
        }
        XCTAssertTrue(done, "the new window's read lands: \(applied)")
        XCTAssertFalse(applied.contains { $0.report?.projects.contains { $0.name == "/edge" } == true },
                       "the old window's read is never handed over: \(applied)")
        XCTAssertEqual(viewModel.periodReport(for: .codex, period: .fiveHour)?
                        .state.report?.projects.map(\.name), ["/late"])
    }

    /// `Last week` was read while week B's early sighting ended it at noon (`/morning` only).
    /// The provider then shows week A again and week B at 14:00, so the finished week now runs
    /// to 14:00 and holds a request at 13:00 as well. The read of the corrected week fails: the
    /// noon totals are not kept for it. A failure for the very same week keeps them, with the
    /// span they were read for.
    func testAFailedLastWeekReadNeverKeepsTotalsOfAnotherEnd() async throws {
        let snapshot = reading(personal, used: 9, plan: "prolite", email: "name@example.com",
                               weekly: 20)
        await poll(snapshot)
        let day = Calendar.current.startOfDay(for: Date())
        let start = day.addingTimeInterval(-7 * 86_400 + 12 * 3600)
        let noon = day.addingTimeInterval(12 * 3600 - 86_400)
        let corrected = noon.addingTimeInterval(2 * 3600)
        let requested = identity(.lastWeek, start: start)
        let heldReport = DailyLocalReport(
            tool: .codex, dayStart: start, readUntil: noon, totalTokens: 500, sessionCount: 1,
            cacheHitRatio: nil,
            projects: [DailyLocalReport.Project(name: "/morning", tokens: 500, models: [],
                                                latestEventAt: noon - 3600, value: 0)],
            lastEventAt: noon - 3600, value: 0, readAt: noon, identity: requested)
        _ = snapshot
        let readToNoon = LocalPeriodSpan.interval(DateInterval(start: start, end: noon))
        let readTo14 = LocalPeriodSpan.interval(DateInterval(start: start, end: corrected))
        func hold() {
            viewModel.applyPeriodReport(tool: .codex, period: .lastWeek,
                                        PeriodReportEntry(state: .read(.available(heldReport)),
                                                          span: readToNoon))
        }
        hold()
        resolve(.lastWeek, readTo14)
        coordinator.finishPeriodRefresh(
            tool: .codex, period: .lastWeek, reason: "test",
            span: readTo14, requested: requested,
            result: .failure(ReadFailed()), now: Date(),
            startedUnder: coordinator.activation[.codex])
        let after = viewModel.periodReport(for: .codex, period: .lastWeek)
        guard case .read(.unavailable(let kept, _))? = after?.state else {
            return XCTFail("the failure is shown: \(String(describing: after))")
        }
        XCTAssertNil(kept, "the noon totals are not the week that ends at 14:00")

        hold()
        resolve(.lastWeek, readToNoon)
        coordinator.finishPeriodRefresh(
            tool: .codex, period: .lastWeek, reason: "test", span: readToNoon,
            requested: requested, result: .failure(ReadFailed()), now: Date(),
            startedUnder: coordinator.activation[.codex])
        let same = viewModel.periodReport(for: .codex, period: .lastWeek)
        XCTAssertEqual(same?.state.report?.projects.map(\.name), ["/morning"])
        XCTAssertEqual(same?.span, readToNoon, "kept with the span it was read for")
    }

    /// Yesterday's report is on screen; midnight passes while today's read is held, that read is
    /// dropped and the replacement read is held too. Until it lands, `Today` shows loading and
    /// the value row has no figure: yesterday's projects and value are not drawn under today.
    func testTodaysCachedReportIsNotDrawnAfterMidnight() async throws {
        let clock = TestClock()
        coordinator.clock = { clock.now }
        try await todaysSession("rollout-a", account: personal, tokens: 700, project: "/yesterday")
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com"))
        let first = await until { self.shownTokens == 700 }
        XCTAssertTrue(first)
        let tomorrow = Calendar.current.date(
            byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: clock.now))!
        var finishes = 0
        var release = false
        coordinator.beforeDailyFinishForTesting = {
            finishes += 1
            if finishes == 1 {
                await MainActor.run { clock.now = tomorrow.addingTimeInterval(5) }
            } else {
                while !release { try? await Task.sleep(nanoseconds: 10_000_000) }
            }
        }
        var applied: [DailyLocalReportState] = []
        coordinator.onDailyReportAppliedForTesting = { _, state in applied.append(state) }
        coordinator.refreshDailyReport(.codex, reason: "test")
        let replacementHeld = await until { finishes >= 2 }
        XCTAssertTrue(replacementHeld, "the replacement read is under way")
        viewModel.selectPeriod(.today, tool: .codex, now: tomorrow.addingTimeInterval(6))
        let section = try XCTUnwrap(viewModel.codexState.localActivity)
        XCTAssertEqual(section.period, .today)
        XCTAssertEqual(section.availability, .loading)
        XCTAssertEqual(section.projects.map(\.name), [])
        XCTAssertEqual(section.valueRows.first?.value, "—", "no yesterday figure")
        XCTAssertTrue(applied.isEmpty, "nothing handed over yet: \(applied)")
        release = true
        let landed = await until { !applied.isEmpty }
        XCTAssertTrue(landed)
        XCTAssertEqual(viewModel.dailyReport(for: .codex)?.report?.dayStart, tomorrow)
    }

    // MARK: Spans resolved per reading

    private func codexSplit(start: Date) -> WeeklySplit {
        WeeklySplit(rows: [WeeklySplit.Row(key: "codex", displayName: "Codex",
                                           percentOfLimit: 20, percentOfUsage: 100)!],
                    windowStartedAt: start, asOf: nil)
    }

    /// Holds every period read at its finish until `release` is set.
    private final class Gate { var held = 0; var release = false }

    private var shownWeekProjects: [String?] {
        viewModel.codexState.localActivity?.projects.map(\.fullName) ?? []
    }

    /// An account not identified, a weekly reset three days out and a split whose start is two
    /// minutes after the 12:00 poll: at 12:00 the start is too far ahead (more than 60 s after the
    /// poll), so This week is the fallback week and counts `/sunday`; at 12:03 the identical reply
    /// accepts the start. The fallback week's report is not drawn for the 12:03 reading, and a read
    /// of the fallback week held across the 12:03 poll is never handed over.
    func testASuppliedStartAcceptedOnlyAtTheLaterPollNeverDrawsTheFallbackWeek() async throws {
        let clock = TestClock()
        let noon = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 600).rounded(.down))
        clock.now = noon
        coordinator.clock = { clock.now }
        let start = noon.addingTimeInterval(120)
        let reset = noon.addingTimeInterval(3 * 86_400)
        try await todaysSession("sunday", account: nil, tokens: 900, project: "/sunday",
                                ago: Date().timeIntervalSince(noon) + 2 * 86_400)
        try await todaysSession("after", account: nil, tokens: 100, project: "/after",
                                ago: Date().timeIntervalSince(noon) - 150)
        let reply = reading(.unidentified, used: 9, plan: "plus", email: nil, weekly: 20,
                            weeklyResetsAt: reset, weeklySplit: codexSplit(start: start))
        await poll(reply)
        viewModel.selectPeriod(.thisWeek, tool: .codex, now: clock.now)
        coordinator.refreshPeriodReport(.codex, .thisWeek, reason: "test")
        let first = await until { self.shownWeekProjects == ["/sunday"] }
        XCTAssertTrue(first, "the 12:00 reading's fallback week: \(shownWeekProjects)")

        // Cached render: the 12:03 reading arrives while its own read is held.
        let gate = Gate()
        coordinator.beforePeriodFinishForTesting = {
            gate.held += 1
            while !gate.release { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        clock.now = noon.addingTimeInterval(180)
        await poll(reply)
        viewModel.selectPeriod(.thisWeek, tool: .codex, now: clock.now)
        XCTAssertFalse(shownWeekProjects.contains("/sunday"),
                       "the fallback week is not drawn for the 12:03 reading")
        XCTAssertEqual(viewModel.codexState.localActivity?.availability, .loading)
        gate.release = true
        let second = await until { self.shownWeekProjects == ["/after"] }
        XCTAssertTrue(second, "the accepted start's week: \(shownWeekProjects)")

        // Held completion: a read made for the 12:00 reading, held while the 12:03 one arrives.
        clock.now = noon
        coordinator.beforePeriodFinishForTesting = nil
        await poll(reply)
        _ = await until { self.shownWeekProjects == ["/sunday"] }
        var applied: [LocalPeriodReportState] = []
        coordinator.onPeriodReportAppliedForTesting = { _, period, state in
            if period == .thisWeek { applied.append(state) }
        }
        var arrived = false
        coordinator.beforePeriodPublishForTesting = { [weak self] in
            guard let self, !arrived else { return }
            arrived = true
            clock.now = noon.addingTimeInterval(180)
            await self.poll(reply)
        }
        coordinator.refreshPeriodReport(.codex, .thisWeek, reason: "test")
        let landed = await until {
            applied.contains { $0.report?.projects.map(\.name) == ["/after"] }
        }
        XCTAssertTrue(landed, "\(applied)")
        XCTAssertFalse(applied.contains { $0.report?.projects.contains { $0.name == "/sunday" } == true },
                       "the 12:00 read is never handed over for the 12:03 reading: \(applied)")
    }

    /// A five-hour window with no reset: at 0 % it has not started (nothing recorded), and that
    /// result is held; the next reading reports 10 % and still no reset, so its bounds cannot be
    /// known. The section says the figures are unavailable, never "nothing recorded".
    func testAResetlessFiveHourGoingToTenPercentIsUnavailableNotEmpty() async throws {
        func resetless(_ used: Double) -> QuotaSnapshot {
            QuotaSnapshot(tool: .codex, primaryUsedPct: used, primaryResetsAt: nil,
                          primaryWindowSeconds: 18_000, secondaryUsedPct: 20,
                          secondaryResetsAt: Date().addingTimeInterval(4 * 86_400),
                          secondaryWindowSeconds: 604_800, rateLimitReached: false,
                          source: .appServerRPC, email: "name@example.com", planType: "prolite",
                          accountKey: personal)
        }
        var applied: [LocalPeriodReportState] = []
        coordinator.onPeriodReportAppliedForTesting = { _, period, state in
            if period == .fiveHour { applied.append(state) }
        }
        await poll(resetless(0))
        viewModel.selectPeriod(.fiveHour, tool: .codex)
        coordinator.refreshPeriodReport(.codex, .fiveHour, reason: "test")
        let cached = await until { applied.contains(.noSpan(.notStarted)) }
        XCTAssertTrue(cached, "the unstarted result is held: \(applied)")
        XCTAssertEqual(viewModel.codexState.localActivity?.availability, .empty)

        await poll(resetless(10))
        viewModel.selectPeriod(.fiveHour, tool: .codex)
        XCTAssertEqual(viewModel.codexState.localActivity?.period, .fiveHour)
        XCTAssertEqual(viewModel.codexState.localActivity?.availability, .unavailable,
                       "10 % with no reset: bounds nobody can know")
    }

    /// An identified account whose record says the week began Friday. Monday's reply supplies a
    /// later start, but its poll write fails, so the record still says Friday and the week counts
    /// `/weekend`. The identical next reply is written, and the record moves to Monday: the
    /// Friday week's report (with `/weekend`) is not drawn for that reading, and a read of the
    /// Friday week held across that poll is never handed over.
    func testAFailedWriteThenASuccessfulRetryNeverDrawsTheWeekendProject() async throws {
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let friday = now.addingTimeInterval(-4 * 86_400)
        let monday = now.addingTimeInterval(-86_400)
        let reset = friday.addingTimeInterval(604_800)
        try await todaysSession("weekend", account: personal, tokens: 900, project: "/weekend",
                                ago: 2.5 * 86_400)
        try await todaysSession("recent", account: personal, tokens: 100, project: "/recent",
                                ago: 3600)
        func reply(_ start: Date) -> QuotaSnapshot {
            reading(personal, used: 9, plan: "prolite", email: "name@example.com", weekly: 20,
                    weeklyResetsAt: reset, weeklySplit: codexSplit(start: start))
        }
        func writes(fail: Bool) async throws {
            try await store.withPool { pool in
                try pool.write { db in
                    try db.execute(sql: fail
                        ? """
                          CREATE TRIGGER fail_weekly BEFORE UPDATE ON weekly_windows
                          BEGIN SELECT RAISE(ABORT, 'synthetic write failure'); END
                          """
                        : "DROP TRIGGER fail_weekly")
                }
            }
        }
        await poll(reply(friday))
        viewModel.selectPeriod(.thisWeek, tool: .codex)
        coordinator.refreshPeriodReport(.codex, .thisWeek, reason: "test")
        let fridayWeek = await until { self.shownWeekProjects == ["/weekend", "/recent"] }
        XCTAssertTrue(fridayWeek, "\(shownWeekProjects)")

        try await writes(fail: true)
        await poll(reply(monday))
        let stillFriday = await until { self.shownWeekProjects == ["/weekend", "/recent"] }
        XCTAssertTrue(stillFriday, "the record still says Friday: \(shownWeekProjects)")
        try await writes(fail: false)

        // Cached render: the written retry arrives while its own read is held.
        let gate = Gate()
        coordinator.beforePeriodFinishForTesting = {
            gate.held += 1
            while !gate.release { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        await poll(reply(monday))
        viewModel.selectPeriod(.thisWeek, tool: .codex)
        XCTAssertFalse(shownWeekProjects.contains("/weekend"),
                       "the record moved to Monday: \(shownWeekProjects)")
        XCTAssertEqual(viewModel.codexState.localActivity?.availability, .loading)
        gate.release = true
        let mondayWeek = await until { self.shownWeekProjects == ["/recent"] }
        XCTAssertTrue(mondayWeek, "\(shownWeekProjects)")
        coordinator.beforePeriodFinishForTesting = nil
    }

    /// The same failed write and retry, the Friday week's read pending while the retry lands: it
    /// is never handed over.
    func testAFridayReadPendingAcrossTheRetryIsNeverHandedOver() async throws {
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let friday = now.addingTimeInterval(-4 * 86_400)
        let monday = now.addingTimeInterval(-86_400)
        let reset = friday.addingTimeInterval(604_800)
        try await todaysSession("weekend", account: personal, tokens: 900, project: "/weekend",
                                ago: 2.5 * 86_400)
        try await todaysSession("recent", account: personal, tokens: 100, project: "/recent",
                                ago: 3600)
        func reply(_ start: Date) -> QuotaSnapshot {
            reading(personal, used: 9, plan: "prolite", email: "name@example.com", weekly: 20,
                    weeklyResetsAt: reset, weeklySplit: codexSplit(start: start))
        }
        await poll(reply(friday))
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    CREATE TRIGGER fail_weekly BEFORE UPDATE ON weekly_windows
                    BEGIN SELECT RAISE(ABORT, 'synthetic write failure'); END
                    """)
            }
        }
        await poll(reply(monday))
        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: "DROP TRIGGER fail_weekly") }
        }
        await settle()
        viewModel.selectPeriod(.thisWeek, tool: .codex)
        // Only this read is in flight: it reads the Friday week (the record's) and is held at
        // its hand-over while the written retry reaches the screen.
        var applied: [LocalPeriodReportState] = []
        var afterRetry: [LocalPeriodReportState] = []
        var retried = false, retryOnScreen = false
        coordinator.onPeriodReportAppliedForTesting = { _, period, state in
            guard period == .thisWeek else { return }
            applied.append(state)
            if retryOnScreen { afterRetry.append(state) }
        }
        coordinator.beforePeriodPublishForTesting = { [weak self] in
            guard let self, !retried else { return }
            retried = true
            await self.poll(reply(monday))
            retryOnScreen = true
        }
        coordinator.refreshPeriodReport(.codex, .thisWeek, reason: "test")
        let landed = await until {
            applied.contains { $0.report?.projects.map(\.name) == ["/recent"] }
        }
        XCTAssertTrue(landed, "\(applied)")
        XCTAssertTrue(retried)
        XCTAssertFalse(afterRetry.contains { $0.report?.projects.contains { $0.name == "/weekend" } == true },
                       "the Friday read is never handed over after the retry: \(applied)")
        XCTAssertFalse(applied.contains { $0.report?.projects.contains { $0.name == "/weekend" } == true },
                       "the held Friday read is dropped: \(applied)")
        XCTAssertEqual(shownWeekProjects, ["/recent"])
    }

    // MARK: Redraws bound to the reading on screen

    private var shownHero: String? { viewModel.codexState.header?.heroText }

    /// Reading A's record says the week began Friday (`/weekend` and `/recent` count); reading B
    /// is written next and moves it to Monday (`/recent` alone), with other figures.
    private func fridayThenMonday() async throws
        -> (a: QuotaSnapshot, b: QuotaSnapshot) {
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let friday = now.addingTimeInterval(-4 * 86_400)
        let monday = now.addingTimeInterval(-86_400)
        let reset = friday.addingTimeInterval(604_800)
        try await todaysSession("weekend", account: personal, tokens: 900, project: "/weekend",
                                ago: 2.5 * 86_400)
        try await todaysSession("recent", account: personal, tokens: 100, project: "/recent",
                                ago: 3600)
        let a = reading(personal, used: 9, plan: "prolite", email: "name@example.com",
                        weekly: 20, weeklyResetsAt: reset, weeklySplit: codexSplit(start: friday))
        let b = reading(personal, used: 31, plan: "prolite", email: "name@example.com",
                        weekly: 40, weeklyResetsAt: reset, weeklySplit: codexSplit(start: monday))
        return (a, b)
    }

    private func localDelta() async {
        await coordinator.handleLocalDeltaForTesting(
            LocalDeltaSignal(tool: .codex, subagentCountChanged: false, surfaceBucketChanged: true))
    }

    /// A local delta's redraw captured reading A and is held after its reads while reading B is
    /// published and B's week report lands. Released, it is dropped: A's figures never come back
    /// over B, and B's report stays drawn under B.
    func testALocalRedrawHeldAcrossTheNextReadingWithItsReportHeldIsDropped() async throws {
        let (a, b) = try await fridayThenMonday()
        await poll(a)
        viewModel.selectPeriod(.thisWeek, tool: .codex)
        coordinator.refreshPeriodReport(.codex, .thisWeek, reason: "test")
        let fridayWeek = await until { self.shownWeekProjects == ["/weekend", "/recent"] }
        XCTAssertTrue(fridayWeek, "\(shownWeekProjects)")
        let heroA = shownHero
        var heroB: String?
        var redraws = 0
        coordinator.onCachedRedrawForTesting = { _, _ in redraws += 1 }
        coordinator.beforeCachedRedrawForTesting = { [weak self] _ in
            guard let self, heroB == nil else { return }
            await self.poll(b)
            _ = await self.until { self.shownWeekProjects == ["/recent"] }
            heroB = self.shownHero
        }
        await localDelta()
        XCTAssertNotNil(heroB, "B was published while the redraw was held")
        XCTAssertNotEqual(heroA, heroB)
        XCTAssertEqual(shownHero, heroB, "A's figures do not come back over B")
        XCTAssertEqual(shownWeekProjects, ["/recent"])
        XCTAssertEqual(redraws, 0, "the redraw of A is dropped")
    }

    /// The same held redraw of A, released while B's week read is still pending: it is dropped,
    /// so B's report is handed over under B alone, and the weekend project is never drawn.
    func testALocalRedrawHeldAcrossTheNextReadingWithItsReportPendingIsDropped() async throws {
        let (a, b) = try await fridayThenMonday()
        await poll(a)
        viewModel.selectPeriod(.thisWeek, tool: .codex)
        coordinator.refreshPeriodReport(.codex, .thisWeek, reason: "test")
        let fridayWeek = await until { self.shownWeekProjects == ["/weekend", "/recent"] }
        XCTAssertTrue(fridayWeek, "\(shownWeekProjects)")
        let gate = Gate()
        coordinator.beforePeriodFinishForTesting = {
            gate.held += 1
            while !gate.release { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        var heroB: String?
        var redraws = 0
        coordinator.onCachedRedrawForTesting = { _, _ in redraws += 1 }
        coordinator.beforeCachedRedrawForTesting = { [weak self] _ in
            guard let self, heroB == nil else { return }
            await self.poll(b)
            heroB = self.shownHero
            _ = await self.until { gate.held >= 1 }
        }
        await localDelta()
        XCTAssertGreaterThanOrEqual(gate.held, 1, "B's week read is pending")
        XCTAssertEqual(shownHero, heroB, "A's figures do not come back over B")
        XCTAssertFalse(shownWeekProjects.contains("/weekend"), "\(shownWeekProjects)")
        XCTAssertEqual(viewModel.codexState.localActivity?.availability, .loading)
        XCTAssertEqual(redraws, 0, "the redraw of A is dropped")
        gate.release = true
        let mondayWeek = await until { self.shownWeekProjects == ["/recent"] }
        XCTAssertTrue(mondayWeek, "\(shownWeekProjects)")
        XCTAssertEqual(shownHero, heroB)
        coordinator.beforePeriodFinishForTesting = nil
    }

    /// Poll B has cached its snapshot (a week that began yesterday, under another reset) and is
    /// paused before its hand-over; reading A (its week began four days ago) is still on screen
    /// when its five-hour window expires. A's real expiry callback re-resolves A's own spans,
    /// never B's: A keeps drawing its own week until B is published.
    func testAnExpiryWhileTheNextPollIsInProgressResolvesTheReadingOnScreen() async throws {
        let clock = TestClock()
        coordinator.clock = { clock.now }
        let base = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        clock.now = base
        try await todaysSession("weekend", account: personal, tokens: 900, project: "/weekend",
                                ago: 2.5 * 86_400)
        try await todaysSession("recent", account: personal, tokens: 100, project: "/recent",
                                ago: 3600)
        let fiveHourReset = base.addingTimeInterval(600)
        let a = reading(personal, used: 9, plan: "prolite", email: "name@example.com",
                        weekly: 20, resetsAt: fiveHourReset,
                        weeklyResetsAt: base.addingTimeInterval(3 * 86_400))
        let b = reading(personal, used: 31, plan: "prolite", email: "name@example.com",
                        weekly: 40, resetsAt: base.addingTimeInterval(4 * 3600),
                        weeklyResetsAt: base.addingTimeInterval(6 * 86_400))
        let aStart = base.addingTimeInterval(3 * 86_400 - 604_800)
        await poll(a)
        viewModel.selectPeriod(.thisWeek, tool: .codex, now: clock.now)
        coordinator.refreshPeriodReport(.codex, .thisWeek, reason: "test")
        let aWeek = await until { self.shownWeekProjects == ["/weekend", "/recent"] }
        XCTAssertTrue(aWeek, "\(shownWeekProjects)")
        var resolved = 0
        coordinator.spansResolvedForTesting = { _ in resolved += 1 }
        var duringB: (start: Date?, projects: [String?])?
        coordinator.afterPollCachedForTesting = { [weak self] _ in
            guard let self, duringB == nil else { return }
            clock.now = fiveHourReset.addingTimeInterval(120)
            self.viewModel.refreshFreshness(now: clock.now)
            _ = await self.until { resolved >= 1 }
            await self.settle()
            duringB = (self.viewModel.readingSpans(for: .codex)?.spans[.thisWeek]?.interval?.start,
                       self.shownWeekProjects)
        }
        await poll(b)
        XCTAssertEqual(resolved, 1, "A's expiry was resolved while B was in progress")
        let seen = try XCTUnwrap(duringB)
        XCTAssertEqual(seen.start, aStart, "A's own week, never B's")
        XCTAssertEqual(seen.projects, ["/weekend", "/recent"], "A keeps drawing its own week")
        let bWeek = await until { self.shownWeekProjects == ["/recent"] }
        XCTAssertTrue(bWeek, "B's week once B is published: \(shownWeekProjects)")
    }

    /// The weekly record cannot be read (its table is gone) while This week is selected and the
    /// five-hour window is anchored, the clock advancing at every reading of it: the section stays
    /// unavailable and the lookup is not retried on its own. Once the record is back, one later
    /// read request recovers the week.
    func testAFailingLookupIsRetriedOnlyOnTheNextReadRequest() async throws {
        let clock = TestClock()
        coordinator.clock = { clock.now = clock.now.addingTimeInterval(1); return clock.now }
        try await todaysSession("recent", account: personal, tokens: 100, project: "/recent",
                                ago: 3600)
        func table(_ sql: String) async throws {
            try await store.withPool { pool in try pool.write { db in try db.execute(sql: sql) } }
        }
        let reply = reading(personal, used: 9, plan: "prolite", email: "name@example.com",
                            weekly: 20, weeklyResetsAt: Date().addingTimeInterval(3 * 86_400))
        await poll(reply)
        try await table("ALTER TABLE weekly_windows RENAME TO weekly_windows_away")
        var resolved = 0
        coordinator.spansResolvedForTesting = { _ in resolved += 1 }
        await poll(reply)
        XCTAssertEqual(viewModel.readingSpans(for: .codex)?.spans[.thisWeek], .lookupFailed)
        XCTAssertEqual(resolved, 0)
        // The pick's read request (the composition root sends it on selection).
        viewModel.selectPeriod(.thisWeek, tool: .codex)
        coordinator.refreshPeriodReport(.codex, .thisWeek, reason: "test")
        let first = await until { resolved >= 1 }
        XCTAssertTrue(first, "the read request retried the lookup")
        try? await Task.sleep(nanoseconds: 300_000_000)
        let settled = resolved
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(resolved, settled, "no retry without a request")
        XCTAssertEqual(settled, 1)
        XCTAssertEqual(viewModel.codexState.localActivity?.availability, .unavailable)

        try await table("ALTER TABLE weekly_windows_away RENAME TO weekly_windows")
        coordinator.refreshPeriodReport(.codex, .thisWeek, reason: "test")
        let recovered = await until { self.shownWeekProjects == ["/recent"] }
        XCTAssertTrue(recovered, "\(shownWeekProjects)")
        XCTAssertEqual(resolved, settled + 1, "one request, one retry")
    }

    /// Today is selected and today's report (`/yesterday`, read before midnight) is held. A
    /// failed poll's stale redraw is evaluated at 23:59:59 and held after its reads while the
    /// midnight tick shows loading; released at 00:00:01, it renders at its own hand-over time:
    /// yesterday's projects and value are not drawn again.
    func testAFailedPollsStaleRedrawHeldAcrossMidnightDrawsNoYesterday() async throws {
        let clock = TestClock()
        coordinator.clock = { clock.now }
        let tomorrow = Calendar.current.date(
            byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!
        clock.now = tomorrow.addingTimeInterval(-3600)
        try await todaysSession("late", account: personal, tokens: 700, project: "/yesterday",
                                ago: Date().timeIntervalSince(tomorrow.addingTimeInterval(-7200)))
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com",
                           resetsAt: tomorrow.addingTimeInterval(3 * 3600)))
        let first = await until { self.shownTokens == 700 }
        XCTAssertTrue(first)
        viewModel.selectPeriod(.today, tool: .codex, now: clock.now)
        XCTAssertEqual(viewModel.codexState.localActivity?.projects.map(\.name), ["yesterday"])
        await codex.enqueue(error: URLError(.notConnectedToInternet))
        clock.now = tomorrow.addingTimeInterval(-1)
        var atTick: LocalActivitySection?
        coordinator.beforeCachedRedrawForTesting = { [weak self] _ in
            guard let self, atTick == nil else { return }
            clock.now = tomorrow.addingTimeInterval(1)
            self.viewModel.refreshFreshness(now: clock.now)
            atTick = self.viewModel.codexState.localActivity
        }
        _ = await coordinator.pollThenFailureStepForTesting(tool: .codex)
        XCTAssertEqual(atTick?.availability, .loading, "the midnight tick shows loading")
        let section = try XCTUnwrap(viewModel.codexState.localActivity)
        XCTAssertEqual(section.period, .today)
        XCTAssertEqual(section.availability, .loading)
        XCTAssertEqual(section.projects.map(\.name), [])
        XCTAssertEqual(section.valueRows.first?.value, "—", "no yesterday figure")
    }

    /// The same across midnight on the local-delta path: the stale card is on screen, a delta's
    /// redraw evaluated at 23:59:58 is held while the midnight tick shows loading, and is drawn at
    /// 00:00:01 without yesterday's projects or value.
    func testALocalDeltasStaleRedrawHeldAcrossMidnightDrawsNoYesterday() async throws {
        let clock = TestClock()
        coordinator.clock = { clock.now }
        let tomorrow = Calendar.current.date(
            byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!
        clock.now = tomorrow.addingTimeInterval(-3600)
        try await todaysSession("late", account: personal, tokens: 700, project: "/yesterday",
                                ago: Date().timeIntervalSince(tomorrow.addingTimeInterval(-7200)))
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com",
                           resetsAt: tomorrow.addingTimeInterval(3 * 3600)))
        let first = await until { self.shownTokens == 700 }
        XCTAssertTrue(first)
        viewModel.selectPeriod(.today, tool: .codex, now: clock.now)
        // The stale card, drawn before midnight.
        await codex.enqueue(error: URLError(.notConnectedToInternet))
        clock.now = tomorrow.addingTimeInterval(-2)
        _ = await coordinator.pollThenFailureStepForTesting(tool: .codex)
        XCTAssertEqual(viewModel.codexState.localActivity?.projects.map(\.name), ["yesterday"])
        var atTick: LocalActivitySection?
        var drawn: LocalActivitySection?
        coordinator.beforeCachedRedrawForTesting = { [weak self] _ in
            guard let self, atTick == nil else { return }
            clock.now = tomorrow.addingTimeInterval(1)
            self.viewModel.refreshFreshness(now: clock.now)
            atTick = self.viewModel.codexState.localActivity
        }
        coordinator.onCachedRedrawForTesting = { [weak self] _, _ in
            drawn = self?.viewModel.codexState.localActivity
        }
        await localDelta()
        XCTAssertEqual(atTick?.availability, .loading, "the midnight tick shows loading")
        let section = try XCTUnwrap(drawn, "the stale redraw was drawn")
        XCTAssertEqual(section.period, .today)
        XCTAssertEqual(section.availability, .loading)
        XCTAssertEqual(section.projects.map(\.name), [])
        XCTAssertEqual(section.valueRows.first?.value, "—", "no yesterday figure")
    }

    // MARK: An assumed Last week

    /// Stores one event of a session `account` started, at `at`.
    private func session(_ name: String, project: String, tokens: Int, at: Date) async throws {
        var event = TokenEvent(
            tool: .codex, sessionId: name, project: project, model: "gpt-synthetic",
            surfaceBucket: "CLI", slug: nil, startedAt: at, inputTokens: tokens, outputTokens: 0,
            cacheCreationTokens: 0, cacheReadTokens: 0, recordedAt: at, dedupKey: "\(name)_1",
            legacyDedupKey: nil, originator: "codex_cli_rs")
        event.accountKey = personal
        try await store.writeTokenEvents([event])
    }

    private var shownTitle: String? { viewModel.codexState.localActivity?.title }

    /// The account's first weekly window, with no record before it: `Last week` is the seven
    /// days that end where `This week` starts, read through the real store. A request just before
    /// the assumed start is out, one at it is in, one just before This week's start is in, and
    /// one at This week's start belongs to This week. The title carries the dates.
    func testAnAssumedLastWeekReadsTheSevenDaysBeforeThisWeek() async throws {
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let reset = now.addingTimeInterval(3 * 86_400)
        let thisWeekStart = reset.addingTimeInterval(-604_800)
        let assumedStart = thisWeekStart.addingTimeInterval(-604_800)
        try await session("before", project: "/before", tokens: 400,
                          at: assumedStart.addingTimeInterval(-1))
        try await session("at-start", project: "/at-start", tokens: 300, at: assumedStart)
        try await session("last-second", project: "/last-second", tokens: 200,
                          at: thisWeekStart.addingTimeInterval(-1))
        try await session("this-week", project: "/this-week", tokens: 100, at: thisWeekStart)
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com",
                           weekly: 20, weeklyResetsAt: reset))

        viewModel.selectPeriod(.lastWeek, tool: .codex)
        coordinator.refreshPeriodReport(.codex, .lastWeek, reason: "test")
        let lastWeek = await until { self.shownWeekProjects == ["/at-start", "/last-second"] }
        XCTAssertTrue(lastWeek, "\(shownWeekProjects)")
        // The last day inside the span is the day before This week's start instant.
        func day(_ date: Date, month: Bool) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = month ? "d MMM" : "d"
            return f.string(from: date)
        }
        let last = thisWeekStart.addingTimeInterval(-1)
        let sameMonth = Calendar.current.component(.month, from: assumedStart)
            == Calendar.current.component(.month, from: last)
        let dates = "\(day(assumedStart, month: !sameMonth))–\(day(last, month: true))"
        XCTAssertEqual(shownTitle, "USAGE BREAKDOWN · LAST WEEK · \(dates.uppercased())")

        viewModel.selectPeriod(.thisWeek, tool: .codex)
        coordinator.refreshPeriodReport(.codex, .thisWeek, reason: "test")
        let thisWeek = await until { self.shownWeekProjects == ["/this-week"] }
        XCTAssertTrue(thisWeek, "\(shownWeekProjects)")
    }

    /// The assumed week is read and held; the next window's poll then records the previous
    /// window, which ran elsewhere. The held assumed-week report is never drawn under the
    /// recorded week: loading until the recorded week's own read lands, and the title drops the
    /// dates of a full recorded week.
    func testAHeldAssumedWeekIsNotDrawnUnderADifferentRecordedWeek() async throws {
        let clock = TestClock()
        coordinator.clock = { clock.now }
        let base = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        clock.now = base
        let resetA = base.addingTimeInterval(2 * 86_400)
        // Assumed under A: [resetA − 14 d, resetA − 7 d). Recorded under B: [resetA − 7 d, resetA).
        try await session("assumed", project: "/assumed", tokens: 500,
                          at: resetA.addingTimeInterval(-10 * 86_400))
        try await session("recorded", project: "/recorded", tokens: 300,
                          at: resetA.addingTimeInterval(-3 * 86_400))
        await poll(reading(personal, used: 9, plan: "prolite", email: "name@example.com",
                           weekly: 20, resetsAt: base.addingTimeInterval(3 * 3600),
                           weeklyResetsAt: resetA))
        viewModel.selectPeriod(.lastWeek, tool: .codex)
        coordinator.refreshPeriodReport(.codex, .lastWeek, reason: "test")
        let assumed = await until { self.shownWeekProjects == ["/assumed"] }
        XCTAssertTrue(assumed, "\(shownWeekProjects)")

        let gate = Gate()
        coordinator.beforePeriodFinishForTesting = {
            gate.held += 1
            while !gate.release { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        clock.now = resetA.addingTimeInterval(3600)
        await poll(reading(personal, used: 4, plan: "prolite", email: "name@example.com",
                           weekly: 2, resetsAt: clock.now.addingTimeInterval(3 * 3600),
                           weeklyResetsAt: resetA.addingTimeInterval(604_800)))
        coordinator.refreshPeriodReport(.codex, .lastWeek, reason: "test")
        let pending = await until { gate.held >= 1 }
        XCTAssertTrue(pending, "the recorded week's read is pending")
        XCTAssertFalse(shownWeekProjects.contains("/assumed"), "\(shownWeekProjects)")
        XCTAssertEqual(viewModel.codexState.localActivity?.availability, .loading)
        XCTAssertEqual(shownTitle, "USAGE BREAKDOWN · LAST WEEK", "a full recorded week")
        gate.release = true
        let recorded = await until { self.shownWeekProjects == ["/recorded"] }
        XCTAssertTrue(recorded, "\(shownWeekProjects)")
        coordinator.beforePeriodFinishForTesting = nil
    }

    /// The previous window's record appears with exactly the assumed bounds: both spans name the
    /// same window, so the held report stays drawn while the next read is still pending, and the
    /// title drops the dates of a full recorded week.
    func testAHeldAssumedWeekStaysDrawnUnderARecordedWeekWithTheSameBounds() async throws {
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let reset = now.addingTimeInterval(3 * 86_400)
        let thisWeekStart = reset.addingTimeInterval(-604_800)
        try await session("assumed", project: "/assumed", tokens: 500,
                          at: thisWeekStart.addingTimeInterval(-2 * 86_400))
        let reading = reading(personal, used: 9, plan: "prolite", email: "name@example.com",
                              weekly: 20, weeklyResetsAt: reset)
        await poll(reading)
        viewModel.selectPeriod(.lastWeek, tool: .codex)
        coordinator.refreshPeriodReport(.codex, .lastWeek, reason: "test")
        let assumed = await until { self.shownWeekProjects == ["/assumed"] }
        XCTAssertTrue(assumed, "\(shownWeekProjects)")
        XCTAssertNotEqual(shownTitle, "USAGE BREAKDOWN · LAST WEEK", "an assumed week's dates")

        // The previous window, polled in its own week, adjoins the current one.
        let previous = QuotaSnapshot(
            tool: .codex, primaryUsedPct: 5, primaryResetsAt: nil, primaryWindowSeconds: 18_000,
            secondaryUsedPct: 10, secondaryResetsAt: thisWeekStart,
            secondaryWindowSeconds: 604_800, rateLimitReached: false, source: .appServerRPC,
            email: "name@example.com", planType: "prolite", accountKey: personal)
        _ = try await store.writePoll(snapshot: previous,
                                      now: thisWeekStart.addingTimeInterval(-3 * 86_400))
        let gate = Gate()
        coordinator.beforePeriodFinishForTesting = {
            gate.held += 1
            while !gate.release { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        await poll(reading)
        coordinator.refreshPeriodReport(.codex, .lastWeek, reason: "test")
        let pending = await until { gate.held >= 1 }
        XCTAssertTrue(pending, "the next read is pending")
        let recordedTitle = await until { self.shownTitle == "USAGE BREAKDOWN · LAST WEEK" }
        XCTAssertTrue(recordedTitle, "\(shownTitle ?? "nil")")
        XCTAssertEqual(shownWeekProjects, ["/assumed"], "the same window: still drawn")
        gate.release = true
        coordinator.beforePeriodFinishForTesting = nil
    }

    // MARK: No reader

    /// The store could not be opened, so there is no reader. An unidentified Codex account with a
    /// weekly reset still has an assumed Last week: it is handed over as unavailable with its
    /// span, so the title keeps its dates and the status says the figures are unavailable, never
    /// a loading line no read will end. Today is unavailable too.
    func testWithNoStoreAKnownPeriodIsUnavailableNotLoading() async throws {
        let sessions = directory.appendingPathComponent("sessions")
        let noStoreModel = AppViewModel()
        let noStore = PollCoordinator(
            viewModel: noStoreModel, store: nil, notificationPresenter: presenter,
            claude: ScriptedAdapter(), codex: codex, codexRPC: CodexRPCClient(),
            claudeLocal: ClaudeLocalAdapter(root: sessions),
            codexLocal: CodexLocalAdapter(
                roots: [sessions],
                metadataReader: CodexSQLiteMetadataReader(
                    statePath: directory.appendingPathComponent("state.sqlite"),
                    goalsPath: directory.appendingPathComponent("goals.sqlite"))))
        noStoreModel.onReadingSpansExpired = { [weak noStore] tool, reading in
            noStore?.refreshReadingSpans(tool, reading: reading)
        }
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let reset = now.addingTimeInterval(3 * 86_400)
        await codex.enqueue(reading(.unidentified, used: 9, plan: "prolite", email: nil,
                                    weekly: 20, weeklyResetsAt: reset))
        _ = await noStore.pollOnceForTesting(tool: .codex)
        var section: LocalActivitySection? { noStoreModel.codexState.localActivity }

        let today = await until { section?.availability == .unavailable }
        XCTAssertTrue(today, "\(String(describing: section?.availability))")
        XCTAssertEqual(section?.statusCopy, "Local activity unavailable")

        noStoreModel.selectPeriod(.lastWeek, tool: .codex)
        noStore.refreshPeriodReport(.codex, .lastWeek, reason: "test")
        let lastWeek = await until {
            section?.period == .lastWeek && section?.availability == .unavailable
        }
        XCTAssertTrue(lastWeek, "\(String(describing: section?.availability))")
        XCTAssertEqual(section?.statusCopy, "Local activity unavailable")
        XCTAssertEqual(section?.titleName, "USAGE BREAKDOWN · LAST WEEK")
        XCTAssertNotNil(section?.titleDates, "an assumed week keeps its dates")
        XCTAssertTrue(section?.projects.isEmpty ?? false)
    }
}
