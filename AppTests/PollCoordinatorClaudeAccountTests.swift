import XCTest
@testable import KvotarCore
import ClaudeAdapter
import CodexAdapter
import KvotarUI

/// The coordinator across a Claude account switch (decision record 0006): the shared account
/// path, now fed by Claude readings. Everything is synthetic: scripted readings, a recording
/// presenter, a database in a temporary folder, and local adapters rooted in that same folder.
@MainActor
final class PollCoordinatorClaudeAccountTests: XCTestCase {

    private actor ScriptedAdapter: AccountAdapter {
        private var script: [Result<QuotaSnapshot, Error>] = []
        func enqueue(_ snapshot: QuotaSnapshot) { script.append(.success(snapshot)) }
        func enqueue(error: Error) { script.append(.failure(error)) }
        func fetchQuotaSnapshot() async throws -> QuotaSnapshot {
            guard !script.isEmpty else { throw AccountAdapterError.setupRequired }
            return try script.removeFirst().get()
        }
        /// `holdNextHealthRead()` makes the next read of `health` wait for `release()`.
        private var armed = false
        private var gate: CheckedContinuation<Void, Never>?
        private(set) var isHeld = false
        func holdNextHealthRead() { armed = true }
        func release() { gate?.resume(); gate = nil }
        var health: AdapterHealth {
            get async {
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
        private var connection: ClaudeAppConnection?
        var claudeAppConnection: ClaudeAppConnection? { connection }
        func connectClaudeApp() async {
            connection = ClaudeAppConnection(state: .connected, gate: true, appPresent: true,
                                             codeAbsent: true, usingApp: true)
        }
    }

    private final class RecordingPresenter: NotificationPresenter, @unchecked Sendable {
        private let lock = NSLock()
        private var decisions: [NotificationDecision] = []
        func present(_ decision: NotificationDecision) async {
            lock.withLock { decisions.append(decision) }
        }
        var presented: [NotificationEventType] { lock.withLock { decisions.map(\.eventType) } }
    }

    private var directory: URL!
    private var store: SQLiteStore!
    private var presenter: RecordingPresenter!
    private var claude: ScriptedAdapter!
    private var viewModel: AppViewModel!
    private var coordinator: PollCoordinator!

    private let accountA = AccountKey.identified(
        tool: .claude, userId: "aaaaaaaa-1111-4111-8111-111111111111",
        workspaceId: "cccccccc-3333-4333-8333-333333333333")
    private let accountB = AccountKey.identified(
        tool: .claude, userId: "bbbbbbbb-2222-4222-8222-222222222222",
        workspaceId: "cccccccc-3333-4333-8333-333333333333")

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-claude-switch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try SQLiteStore(path: directory.appendingPathComponent("kvotar.sqlite").path)
        presenter = RecordingPresenter()
        claude = ScriptedAdapter()
        viewModel = AppViewModel()
        coordinator = makeCoordinator(viewModel: viewModel)
    }

    override func tearDown() async throws {
        coordinator = nil
        store = nil
        Self.used.append(directory)
    }

    private static var used: [URL] = []

    override class func tearDown() {
        MainActor.assumeIsolated {
            for directory in used { try? FileManager.default.removeItem(at: directory) }
            used.removeAll()
        }
        super.tearDown()
    }

    private func makeCoordinator(viewModel: AppViewModel) -> PollCoordinator {
        let sessions = directory.appendingPathComponent("sessions")
        return PollCoordinator(
            viewModel: viewModel, store: store, notificationPresenter: presenter,
            claude: claude, codex: ScriptedAdapter(), codexRPC: CodexRPCClient(),
            claudeLocal: ClaudeLocalAdapter(root: sessions),
            codexLocal: CodexLocalAdapter(
                roots: [sessions],
                metadataReader: CodexSQLiteMetadataReader(
                    statePath: directory.appendingPathComponent("state.sqlite"),
                    goalsPath: directory.appendingPathComponent("goals.sqlite"))))
    }

    private func reading(_ account: AccountKey?, used: Double, plan: String?, email: String?,
                         blocked: Bool = false, weekly: Double? = nil,
                         resetsAt: Date? = nil) -> QuotaSnapshot {
        QuotaSnapshot(
            tool: .claude, primaryUsedPct: used,
            primaryResetsAt: resetsAt ?? Date().addingTimeInterval(3 * 3600),
            primaryWindowSeconds: 18_000,
            secondaryUsedPct: weekly,
            secondaryResetsAt: weekly == nil ? nil : Date().addingTimeInterval(4 * 86_400),
            rateLimitReached: blocked, source: .oauth, email: email, planType: plan,
            accountKey: account)
    }

    @discardableResult
    private func poll(_ snapshot: QuotaSnapshot) async -> Bool {
        await claude.enqueue(snapshot)
        return await coordinator.pollOnceForTesting(tool: .claude)
    }

    private func events() async throws -> [SQLiteStore.DiscontinuityRow] {
        try await store.discontinuityEvents(
            tool: .claude, since: .distantPast, until: Date().addingTimeInterval(60),
            types: ["account_switched", "plan_changed", "window_added", "window_removed",
                    "window_width_changed", "early_reset"])
    }

    private func count(_ sql: String) async throws -> Int {
        try await store.withPool { pool in try pool.read { db in try Int.fetchOne(db, sql: sql) ?? 0 } }
    }

    /// The first identification after the update: the database holds Claude readings with no
    /// owner and no live Claude account. The first proven reading is not a switch: no event, no
    /// line, nothing sent for it that a first reading would not send.
    func testFirstIdentificationAfterTheUpdateIsNotASwitch() async throws {
        try await store.writePoll(snapshot: reading(nil, used: 20, plan: "max",
                                                    email: "a@example.com"),
                                  lastLocalActivityAt: nil, now: Date().addingTimeInterval(-600))
        await coordinator.restoreForTesting()
        XCTAssertNil(coordinator.liveAccount[.claude])

        let ok = await poll(reading(accountA, used: 21, plan: "max", email: "a@example.com"))

        XCTAssertTrue(ok)
        XCTAssertEqual(coordinator.liveAccount[.claude], accountA)
        let rows = try await events()
        XCTAssertTrue(rows.isEmpty, "\(rows.map(\.eventType))")
        viewModel.selectTab(.codex)
        viewModel.selectTab(.claude)
        XCTAssertNotEqual(viewModel.deltaLines[.claude]?.hasPrefix("Claude account changed"), true)
        XCTAssertTrue(presenter.presented.isEmpty, "\(presenter.presented)")
        let live = try await store.liveAccountKey(tool: .claude)
        XCTAssertEqual(live, accountA)
        XCTAssertNil(coordinator.liveAccount[.codex], "Codex is untouched")
    }

    /// Every existing Claude user goes through the update: a block already told before it is
    /// held under the plain per-tool key. The first identified account takes that state over,
    /// so the block is not told again; the first identification still sends nothing of its own.
    func testBlockToldBeforeTheUpdateIsNotToldAgainAtFirstIdentification() async throws {
        let resets = Date().addingTimeInterval(3 * 3600)
        try await store.writePoll(snapshot: reading(nil, used: 100, plan: "max",
                                                    email: "a@example.com", blocked: true,
                                                    resetsAt: resets),
                                  lastLocalActivityAt: nil, now: Date().addingTimeInterval(-600))
        try await store.writeSetting(key: BlockEpisode.settingsKey(for: .claude),
                                     value: "primary|\(Int(resets.timeIntervalSince1970))")
        await coordinator.restoreForTesting()

        await poll(reading(accountA, used: 100, plan: "max", email: "a@example.com",
                           blocked: true, resetsAt: resets))
        await poll(reading(accountA, used: 100, plan: "max", email: "a@example.com",
                           blocked: true, resetsAt: resets))

        XCTAssertTrue(presenter.presented.isEmpty, "\(presenter.presented)")
        let own = try await store.readSetting(
            key: AccountKey.settingsKey(BlockEpisode.settingsKey(for: .claude), account: accountA))
        XCTAssertEqual(own, "primary|\(Int(resets.timeIntervalSince1970))")
    }

    /// Without anything told before the update, the first identified reading that is blocked
    /// is told as any first reading is: the carry adds no silence of its own.
    func testBlockNotToldBeforeTheUpdateIsToldAtFirstIdentification() async throws {
        try await store.writePoll(snapshot: reading(nil, used: 40, plan: "max",
                                                    email: "a@example.com"),
                                  lastLocalActivityAt: nil, now: Date().addingTimeInterval(-600))
        await coordinator.restoreForTesting()

        await poll(reading(accountA, used: 100, plan: "max", email: "a@example.com",
                           blocked: true))

        XCTAssertEqual(presenter.presented, [.overQuota])
    }

    /// Old Claude rows with no owner restore nothing as live, but their poll time still holds the
    /// first poll back: a relaunch seconds after the previous poll does not poll at once.
    func testUnownedRowsStillSetThePollClock() async throws {
        try await store.writePoll(snapshot: reading(nil, used: 20, plan: "max",
                                                    email: "a@example.com"),
                                  lastLocalActivityAt: nil, now: Date().addingTimeInterval(-10))
        await coordinator.restoreForTesting()

        XCTAssertNil(viewModel.claudeState.header, "no card from a reading with no owner")
        let delay = coordinator.firstPollDelayForTesting(tool: .claude)
        XCTAssertGreaterThan(delay, 100)
        XCTAssertLessThanOrEqual(delay, 120)
    }

    /// The same stored poll time holds back every automatic trigger, not only the first poll: a
    /// wake or a session starting seconds after the previous process's poll does not poll.
    func testUnownedRowsPollClockHoldsWakeAndTripwire() async throws {
        try await store.writePoll(snapshot: reading(nil, used: 20, plan: "max",
                                                    email: "a@example.com"),
                                  lastLocalActivityAt: nil, now: Date().addingTimeInterval(-10))
        await coordinator.restoreForTesting()

        coordinator.armSleeperForTesting(tool: .claude)
        coordinator.wakeRefresh()
        XCTAssertFalse(coordinator.isSleeperCutForTesting(tool: .claude), "wake waits the floor")
        await coordinator.handleLocalDeltaForTesting(
            LocalDeltaSignal(tool: .claude, subagentCountChanged: false, surfaceBucketChanged: true))
        XCTAssertFalse(coordinator.isSleeperCutForTesting(tool: .claude),
                       "the tripwire waits the floor")
    }

    /// A → B → A: each real switch writes one event, sends nothing, compares nothing across
    /// accounts, and shows the Claude line naming the account arrived at. Claude `team` stays
    /// `Team`.
    func testSwitchABAIsOneEventEachAndSilent() async throws {
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com", weekly: 20))
        let afterFirstProof = presenter.presented.count

        await poll(reading(accountB, used: 100, plan: "team", email: "b@example.com",
                           blocked: true))
        XCTAssertEqual(coordinator.liveAccount[.claude], accountB)
        viewModel.selectTab(.codex)
        viewModel.selectTab(.claude)
        XCTAssertEqual(viewModel.deltaLines[.claude],
                       "Claude account changed · b@example.com · Team")
        await poll(reading(accountB, used: 100, plan: "team", email: "b@example.com",
                           blocked: true))

        await poll(reading(accountA, used: 12, plan: "max", email: "a@example.com", weekly: 21))
        XCTAssertEqual(coordinator.liveAccount[.claude], accountA)
        XCTAssertEqual(viewModel.claudeState.header?.email, "a@example.com")

        let rows = try await events()
        XCTAssertEqual(rows.map(\.eventType), ["account_switched", "account_switched"])
        XCTAssertEqual(rows.first?.oldValue, accountA.rawValue)
        XCTAssertEqual(rows.first?.newValue, accountB.rawValue)
        XCTAssertEqual(presenter.presented.count, afterFirstProof, "\(presenter.presented)")
        let notified = try await count("SELECT COUNT(*) FROM notification_events")
        XCTAssertEqual(notified, 0)
        let known = try await store.knownAccounts(tool: .claude)
        XCTAssertEqual(Set(known.map(\.key)), [accountA, accountB])
        let aReadings = try await count(
            "SELECT COUNT(*) FROM poll_snapshots WHERE account_key = '\(accountA.rawValue)'")
        XCTAssertEqual(aReadings, 2)
    }

    /// A relaunch restores the Claude account Kvotar was last on, with its own card.
    func testRelaunchRestoresTheLiveClaudeAccount() async throws {
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        await poll(reading(accountB, used: 40, plan: "pro", email: "b@example.com"))

        viewModel = AppViewModel()
        coordinator = makeCoordinator(viewModel: viewModel)
        await coordinator.restoreForTesting()

        XCTAssertEqual(coordinator.liveAccount[.claude], accountB)
        XCTAssertEqual(viewModel.accountKeys[.claude], accountB)
        XCTAssertEqual(viewModel.claudeState.header?.email, "b@example.com")
    }

    /// A poll whose owner is not established keeps the account and its last reading.
    func testUnprovenPollKeepsTheAccount() async throws {
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        await claude.enqueue(error: AccountAdapterError.ownerNotEstablished("fixture"))
        let ok = await coordinator.pollOnceForTesting(tool: .claude)

        XCTAssertFalse(ok)
        XCTAssertEqual(coordinator.liveAccount[.claude], accountA)
        XCTAssertEqual(viewModel.claudeState.header?.email, "a@example.com")
        let rows = try await events()
        XCTAssertTrue(rows.isEmpty)
    }

    /// A profile 429 holds polling for its `Retry-After`, keeps the deadline for the next
    /// process, and records the profile as the endpoint.
    func testProfile429HoldsForItsWaitAndRecordsTheProfile() async throws {
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        let details = RateLimit429Details(statusCode: 429, headers: ["Retry-After": "600"],
                                          body: nil, category: "rate_pressure",
                                          endpoint: .claudeProfile)
        await claude.enqueue(error: AccountAdapterError.rateLimited(retryAfter: 600,
                                                                    details: details))
        let wait = await coordinator.pollThenRateLimitStepForTesting(tool: .claude)

        XCTAssertGreaterThanOrEqual(wait ?? 0, 590)
        XCTAssertGreaterThan(coordinator.holdRemainingForTesting(tool: .claude), 590)
        let stored = try await store.readSetting(key: "poll_cooldown_until.claude")
        XCTAssertNotNil(stored, "the deadline outlives the process")
        let rows = try await count(
            "SELECT COUNT(*) FROM poll_health_events WHERE tool = 'claude' AND endpoint = 'claude_profile'")
        XCTAssertEqual(rows, 1)
        XCTAssertEqual(coordinator.liveAccount[.claude], accountA)
    }

    /// A profile 429 with no header (mapped to `Retry-After: 0`) sets no hold and stores no
    /// deadline; a repeated profile countdown holds for its stated wait, not the burst floor.
    func testProfile429HoldsNoLongerThanItStated() async throws {
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        func profile429(_ retryAfter: Int) -> AccountAdapterError {
            .rateLimited(retryAfter: retryAfter, details: RateLimit429Details(
                statusCode: 429, headers: [:], body: nil, category: "unknown",
                endpoint: .claudeProfile))
        }
        await claude.enqueue(error: profile429(0))
        _ = await coordinator.pollThenRateLimitStepForTesting(tool: .claude)
        XCTAssertEqual(coordinator.holdRemainingForTesting(tool: .claude), 0)
        var stored = try await store.readSetting(key: "poll_cooldown_until.claude")
        XCTAssertNil(stored, "no stated wait, nothing that outlives the process")

        await claude.enqueue(error: profile429(30))
        _ = await coordinator.pollThenRateLimitStepForTesting(tool: .claude)
        await claude.enqueue(error: profile429(30))
        let wait = await coordinator.pollThenRateLimitStepForTesting(tool: .claude)
        XCTAssertEqual(wait ?? 0, 30, accuracy: 1)
        XCTAssertLessThanOrEqual(coordinator.holdRemainingForTesting(tool: .claude), 30)
        stored = try await store.readSetting(key: "poll_cooldown_until.claude")
        XCTAssertNotNil(stored)
    }

    /// Claude Code's credential, and every request the source and the adapter send. The profile
    /// answers 429 with `Retry-After: 600`.
    private final class Profile429Fixture: ClaudeTokenProvider, HTTPFetcher, @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        var requested: [String] { lock.withLock { paths } }
        func credential() throws -> ClaudeCredential? { ClaudeCredential(accessToken: "synthetic-code") }
        func readOutcome() throws -> ClaudeCodeCredentialRead {
            .available(ClaudeCredential(accessToken: "synthetic-code"))
        }
        func get(_ url: URL, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
            lock.withLock { paths.append(url.path) }
            let status = url.path.hasSuffix("profile") ? 429 : 200
            return (Data(), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                            headerFields: ["Retry-After": "600"])!)
        }
    }

    /// With the Claude app bound, a profile 429 the production source meets on Claude Code's
    /// credential ends the poll as that wait: the coordinator holds for it and stores the
    /// deadline, and nothing else is asked in that poll.
    func testProfile429InTheSourceEndsThePollAsItsWait() async throws {
        let fixture = Profile429Fixture()
        let empty = directory.appendingPathComponent("no-claude-app")
        let resolver = ClaudeSourceResolver(
            code: fixture, fetcher: fixture,
            detector: ClaudeAppDetector(applicationURL: empty.appendingPathComponent("Claude.app"),
                                        supportURL: empty.appendingPathComponent("Claude")),
            load: { ClaudeAppBinding(identityDigest: "bound-app-account", connectionRequested: true) },
            save: { _, _ in })
        let adapter = ClaudeAccountAdapter(
            tokenProvider: fixture, fetcher: fixture, sourceResolver: resolver,
            localConfigURL: directory.appendingPathComponent("claude.json"))
        let sessions = directory.appendingPathComponent("sessions")
        let real = PollCoordinator(
            viewModel: AppViewModel(), store: store, notificationPresenter: presenter,
            claude: adapter, codex: ScriptedAdapter(), codexRPC: CodexRPCClient(),
            claudeLocal: ClaudeLocalAdapter(root: sessions),
            codexLocal: CodexLocalAdapter(
                roots: [sessions],
                metadataReader: CodexSQLiteMetadataReader(
                    statePath: directory.appendingPathComponent("state.sqlite"),
                    goalsPath: directory.appendingPathComponent("goals.sqlite"))))

        let wait = await real.pollThenRateLimitStepForTesting(tool: .claude)

        XCTAssertGreaterThanOrEqual(wait ?? 0, 590, "the poll ends as the profile's wait")
        XCTAssertGreaterThan(real.holdRemainingForTesting(tool: .claude), 590)
        let stored = try await store.readSetting(key: "poll_cooldown_until.claude")
        XCTAssertNotNil(stored)
        XCTAssertEqual(fixture.requested, ["/api/oauth/profile"])
    }

    /// A Claude app reconnect drops a local evaluation that began on the previous account:
    /// resumed after the reconnect, before the new account's first poll, it draws, records and
    /// sends nothing.
    func testReconnectDropsWorkInFlightForThePreviousAccount() async throws {
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))

        await claude.holdNextHealthRead()
        let late = Task { [coordinator] in
            await coordinator!.handleLocalDeltaForTesting(
                LocalDeltaSignal(tool: .claude, subagentCountChanged: false,
                                 surfaceBucketChanged: true))
        }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if await claude.isHeld { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let held = await claude.isHeld
        XCTAssertTrue(held, "the evaluation is suspended mid-way")

        await coordinator.connectClaudeApp()
        let logged = try await count("SELECT COUNT(*) FROM forecast_log")
        let sent = presenter.presented.count

        await claude.release()
        await late.value

        XCTAssertNotEqual(viewModel.claudeState.header?.email, "a@example.com",
                          "A is not drawn again after the reconnect")
        let loggedAfter = try await count("SELECT COUNT(*) FROM forecast_log")
        XCTAssertEqual(loggedAfter, logged)
        XCTAssertEqual(presenter.presented.count, sent)
    }

    /// A notice chosen for A and suspended just before delivery while the Claude app reconnect
    /// succeeds is not shown: the new source's account is not known yet, and A's notice is not
    /// its notice.
    func testReconnectDropsANoticeAboutToBeDelivered() async throws {
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        let engine = coordinator.notificationEngineForTesting
        await engine.setBeforeDeliveryForTesting { [coordinator] in
            await coordinator!.connectClaudeApp()
        }
        let resetsAt = Date().addingTimeInterval(3 * 3600)
        let episode = BlockEpisode(tool: .claude, limit: .primary, limitResetsAt: resetsAt)
        let now = Date()
        await engine.evaluateCycle(
            change: StateChange(tool: .claude, previous: .healthy, new: .overQuota,
                                utilizationPct: 100, runwayMinutes: nil, resetsAt: resetsAt,
                                extraUsageEnabled: nil, extraUsageUsedCredits: nil,
                                extraUsageMonthlyLimit: nil, extraUsageIsCached: false,
                                blockEpisode: episode, longLimit: nil),
            signal: NotificationSignal(tool: .claude, state: .overQuota, utilizationPct: 100,
                                       runwayMinutes: nil, resetsAt: resetsAt,
                                       primaryWindowSeconds: 18_000, blockEpisode: episode,
                                       longLimit: nil, weekly: nil, now: now),
            now: now)
        await engine.setBeforeDeliveryForTesting(nil)

        XCTAssertEqual(presenter.presented, [], "A's notice is not shown after the reconnect")
        let written = try await count(
            "SELECT COUNT(*) FROM notification_events WHERE tool = 'claude'")
        XCTAssertEqual(written, 0)
    }

    /// The "account not identified" mode (a refused profile) is an account of its own: arriving
    /// at a named account from it is a switch, and their histories stay apart.
    func testUnidentifiedThenNamedIsASwitch() async throws {
        await poll(reading(.unidentified, used: 9, plan: "max", email: nil))
        await poll(reading(accountA, used: 10, plan: "max", email: "a@example.com"))

        let rows = try await events()
        XCTAssertEqual(rows.map(\.eventType), ["account_switched"])
        XCTAssertEqual(coordinator.liveAccount[.claude], accountA)
    }
    // MARK: Quota history, forecast and notifications per account

    /// Every row a Claude poll writes names the account it was read for.
    func testNewClaudeRowsCarryTheirAccount() async throws {
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        await poll(reading(accountA, used: 100, plan: "max", email: "a@example.com",
                           blocked: true))
        for table in ["forecast_log", "state_transitions", "poll_snapshots", "quota_series",
                      "notification_events"] {
            let all = try await count("SELECT COUNT(*) FROM \(table) WHERE tool = 'claude'")
            let owned = try await count("""
                SELECT COUNT(*) FROM \(table)
                WHERE tool = 'claude' AND account_key = '\(accountA.rawValue)'
                """)
            XCTAssertGreaterThan(all, 0, table)
            XCTAssertEqual(owned, all, table)
        }
    }

    /// A returning Claude account resumes its own forecast, compared with its own last reading
    /// only, and its own notification state: a block it already told is not told again on the
    /// return, while what changed while it was away sends nothing.
    func testReturningAccountResumesItsOwnForecastAndNotifications() async throws {
        let resets = Date().addingTimeInterval(3 * 3600)
        await poll(reading(accountA, used: 90, plan: "max", email: "a@example.com",
                           resetsAt: resets))
        await poll(reading(accountA, used: 100, plan: "max", email: "a@example.com",
                           blocked: true, resetsAt: resets))
        XCTAssertEqual(presenter.presented, [.overQuota])

        await poll(reading(accountB, used: 30, plan: "pro", email: "b@example.com"))
        await poll(reading(accountB, used: 31, plan: "pro", email: "b@example.com"))
        await poll(reading(accountA, used: 100, plan: "max", email: "a@example.com",
                           blocked: true, resetsAt: resets))
        await poll(reading(accountA, used: 100, plan: "max", email: "a@example.com",
                           blocked: true, resetsAt: resets))

        XCTAssertEqual(presenter.presented, [.overQuota], "A's block was told once, as A's")
        let delta = await coordinator.lastTwoPollDeltaForTesting(tool: .claude)
        XCTAssertEqual(delta, 0, "from A's own 100, not from B's 31")
        let rowsA = try await count("""
            SELECT COUNT(*) FROM notification_events WHERE account_key = '\(accountA.rawValue)'
            """)
        XCTAssertEqual(rowsA, 1)
        let rowsB = try await count("""
            SELECT COUNT(*) FROM notification_events WHERE account_key = '\(accountB.rawValue)'
            """)
        XCTAssertEqual(rowsB, 0)
    }

    /// After a relaunch the live Claude account's forecast is seeded from its own readings
    /// only, not from another account's or from the rows recorded before accounts were tracked.
    func testRelaunchSeedsTheForecastFromTheLiveAccountsOwnReadings() async throws {
        try await store.writePoll(snapshot: reading(nil, used: 70, plan: "max",
                                                    email: "a@example.com"),
                                  lastLocalActivityAt: nil, now: Date().addingTimeInterval(-900))
        await poll(reading(accountB, used: 50, plan: "pro", email: "b@example.com"))
        await poll(reading(accountA, used: 10, plan: "max", email: "a@example.com"))
        await poll(reading(accountA, used: 12, plan: "max", email: "a@example.com"))

        viewModel = AppViewModel()
        coordinator = makeCoordinator(viewModel: viewModel)
        await coordinator.restoreForTesting()

        XCTAssertEqual(coordinator.liveAccount[.claude], accountA)
        let delta = await coordinator.lastTwoPollDeltaForTesting(tool: .claude)
        XCTAssertEqual(delta, 2, "seeded from A's own 10 and 12")
    }
    /// Claude's session lines name no account yet, so a limit event seen in them is kept for the
    /// identified live Claude account and written under its key; it is not dropped as another
    /// account's.
    func testClaudeLimitEventsAreKeptWhileItsSessionsNameNoAccount() async throws {
        let untagged = Quota429Observation(sourceFile: "s.jsonl", observedAt: Date())
        XCTAssertEqual(PollCoordinator.limitEvents([untagged], tool: .claude, live: accountA),
                       [untagged])

        await poll(reading(accountA, used: 100, plan: "max", email: "a@example.com",
                           blocked: true))
        await coordinator.handleLocalDeltaForTesting(LocalDeltaSignal(
            tool: .claude, subagentCountChanged: false, surfaceBucketChanged: false,
            quota429Observations: [untagged]))
        let rows = try await count("""
            SELECT COUNT(*) FROM quota_limit_events
            WHERE tool = 'claude' AND account_key = '\(accountA.rawValue)'
            """)
        XCTAssertEqual(rows, 1)
    }
}
