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
        private var connectWait: Date?
        func setConnectWait(_ until: Date?) { connectWait = until }
        var connectWaitUntil: Date? { connectWait }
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
        await SyntheticDatabaseTeardown.finish(coordinator: coordinator, store: store,
                                               directory: directory)
        coordinator = nil
        store = nil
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

    /// A profile 429 read as the token's expiry is recorded for the profile endpoint.
    func testProfileExpiryRecordsTheProfile() async throws {
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        let details = RateLimit429Details(statusCode: 429, headers: ["Retry-After": "600"],
                                          body: nil, category: "credential_expired",
                                          endpoint: .claudeProfile)
        await claude.enqueue(error: AccountAdapterError.credentialExpired(details: details))
        let expired = await coordinator.pollThenCredentialExpiredStepForTesting(tool: .claude)
        XCTAssertTrue(expired)
        let rows = try await count("""
            SELECT COUNT(*) FROM poll_health_events
            WHERE tool = 'claude' AND endpoint = 'claude_profile'
            """)
        XCTAssertEqual(rows, 1)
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

    /// A profile 429 met during Connect is held and its deadline stored as Connect returns,
    /// before any poll, so a relaunch in between keeps it.
    func testConnectWaitIsStoredAtConnect() async throws {
        let until = Date().addingTimeInterval(600)
        await claude.setConnectWait(until)
        await coordinator.connectClaudeApp()
        XCTAssertGreaterThan(coordinator.holdRemainingForTesting(tool: .claude), 590)
        let stored = try await store.readSetting(key: "poll_cooldown_until.claude")
        XCTAssertEqual(stored, String(Int(until.timeIntervalSince1970)))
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
    /// A Claude session's limit event counts for the live account only when the session's own
    /// owner names it: one from another account's session, or from a session with no owner, is
    /// not joined to the live reading. With no account identified, or in the "account not
    /// identified" mode, every event is kept, as before accounts were tracked.
    func testClaudeLimitEventNeedsItsSessionsOwnerToNameTheLiveAccount() async throws {
        let at = Date()
        let mine = Quota429Observation(sourceFile: "a.jsonl", observedAt: at, accountKey: accountA)
        let theirs = Quota429Observation(sourceFile: "b.jsonl", observedAt: at, accountKey: accountB)
        let untagged = Quota429Observation(sourceFile: "c.jsonl", observedAt: at)
        let all = [mine, theirs, untagged]
        XCTAssertEqual(PollCoordinator.limitEvents(all, live: accountA), [mine])
        XCTAssertEqual(PollCoordinator.limitEvents(all, live: nil), all)
        XCTAssertEqual(PollCoordinator.limitEvents(all, live: .unidentified), all)

        await poll(reading(accountA, used: 100, plan: "max", email: "a@example.com",
                           blocked: true))
        await coordinator.handleLocalDeltaForTesting(LocalDeltaSignal(
            tool: .claude, subagentCountChanged: false, surfaceBucketChanged: false,
            quota429Observations: all))
        let rows = try await count("""
            SELECT COUNT(*) FROM quota_limit_events
            WHERE tool = 'claude' AND account_key = '\(accountA.rawValue)'
            """)
        XCTAssertEqual(rows, 1)
        let allRows = try await count("SELECT COUNT(*) FROM quota_limit_events")
        XCTAssertEqual(allRows, 1, "only the live account's own session's event is written")
    }

    /// A session stored as A's whose file now names B: its limit line is A's, not B's. The
    /// store's owner wins over the one the file names.
    func testClaudeLimitEventTakesTheStoredOwnerOfItsSession() async throws {
        try await todaysSession("s1", account: accountA, tokens: 1)
        let line = Quota429Observation(sourceFile: "s1.jsonl", observedAt: Date(),
                                       accountKey: accountB, sessionId: "s1")
        await poll(reading(accountB, used: 100, plan: "pro", email: "b@example.com",
                           blocked: true))
        await coordinator.handleLocalDeltaForTesting(LocalDeltaSignal(
            tool: .claude, subagentCountChanged: false, surfaceBucketChanged: false,
            quota429Observations: [line]))
        var rows = try await count("SELECT COUNT(*) FROM quota_limit_events")
        XCTAssertEqual(rows, 0, "A's session's limit is not joined to B's reading")

        await poll(reading(accountA, used: 100, plan: "max", email: "a@example.com",
                           blocked: true))
        await coordinator.handleLocalDeltaForTesting(LocalDeltaSignal(
            tool: .claude, subagentCountChanged: false, surfaceBucketChanged: false,
            quota429Observations: [line]))
        rows = try await count("""
            SELECT COUNT(*) FROM quota_limit_events
            WHERE tool = 'claude' AND account_key = '\(accountA.rawValue)'
            """)
        XCTAssertEqual(rows, 1)
    }

    /// A stored-owner lookup that fails leaves out the limit events of known sessions this
    /// round; an event naming no session is kept by its own owner.
    func testClaudeLimitEventIsLeftOutWhenTheOwnerLookupFails() async throws {
        await poll(reading(accountA, used: 100, plan: "max", email: "a@example.com",
                           blocked: true))
        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: "ALTER TABLE local_sessions RENAME TO hidden") }
        }
        let known = Quota429Observation(sourceFile: "s1.jsonl", observedAt: Date(),
                                        accountKey: accountA, sessionId: "s1")
        let loose = Quota429Observation(sourceFile: "s2.jsonl", observedAt: Date(),
                                        accountKey: accountA)
        await coordinator.handleLocalDeltaForTesting(LocalDeltaSignal(
            tool: .claude, subagentCountChanged: false, surfaceBucketChanged: false,
            quota429Observations: [known, loose]))
        let rows = try await count("SELECT COUNT(*) FROM quota_limit_events")
        XCTAssertEqual(rows, 1, "only the event naming no session")
    }

    /// An account switch landing while a limit event's owner lookup runs: the event is
    /// dropped, never written with the previous account's reading.
    func testLimitEventIsDroppedWhenTheAccountChangesDuringItsLookup() async throws {
        try await todaysSession("s-b", account: accountB, tokens: 1)
        await poll(reading(accountA, used: 100, plan: "max", email: "a@example.com",
                           blocked: true))
        coordinator.afterQuota429LookupForTesting = { [unowned self] in
            self.coordinator.afterQuota429LookupForTesting = nil
            _ = await self.poll(self.reading(accountB, used: 100, plan: "pro",
                                             email: "b@example.com", blocked: true))
        }
        let line = Quota429Observation(sourceFile: "s-b.jsonl", observedAt: Date(),
                                       accountKey: accountB, sessionId: "s-b")
        await coordinator.handleLocalDeltaForTesting(LocalDeltaSignal(
            tool: .claude, subagentCountChanged: false, surfaceBucketChanged: false,
            quota429Observations: [line]))
        let rows = try await count("SELECT COUNT(*) FROM quota_limit_events")
        XCTAssertEqual(rows, 0, "not written with A's reading")
    }

    // MARK: Local activity per account

    /// One of today's events of Claude session `name`, stored with `account` (nil: none).
    private func todaysSession(_ name: String, account: AccountKey?, tokens: Int) async throws {
        let at = Date().addingTimeInterval(-60)
        var event = TokenEvent(
            tool: .claude, sessionId: name, project: "/synthetic", model: "claude-synthetic",
            surfaceBucket: "Claude Code", slug: nil, startedAt: at, inputTokens: tokens,
            outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0, recordedAt: at,
            dedupKey: "\(name)_1", legacyDedupKey: nil, originator: nil)
        event.accountKey = account
        try await store.writeTokenEvents([event])
    }

    /// A session stored by a build from before owners were read (no owner in the database),
    /// whose file names `account` in an owner line after its first lines (nil: no owner line).
    private func legacyTodaysSession(_ name: String, account: String?, tokens: Int) async throws {
        let sessions = directory.appendingPathComponent("sessions/proj")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        var text = #"{"type":"user","sessionId":"\#(name)","message":{"role":"user"}}"# + "\n"
        if let account {
            text += #"{"type":"session-owner","accountUuid":"\#(account)","organizationUuid":"\#(organization)","sessionId":"\#(name)"}"# + "\n"
        }
        try Data(text.utf8).write(to: sessions.appendingPathComponent("\(name).jsonl"))
        try await todaysSession(name, account: nil, tokens: tokens)
    }

    private let userA = "aaaaaaaa-1111-4111-8111-111111111111"
    private let userB = "bbbbbbbb-2222-4222-8222-222222222222"
    private let organization = "cccccccc-3333-4333-8333-333333333333"

    private func owner(_ session: String) async throws -> String? {
        try await store.withPool { pool in
            try pool.read { db in
                try String.fetchOne(db, sql: """
                    SELECT account_key FROM local_sessions WHERE session_id = ? AND tool = 'claude'
                    """, arguments: [session])
            }
        }
    }

    private func until(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private var shownTokens: Int? { viewModel.dailyReport(for: .claude)?.report?.totalTokens }

    /// Shows the day report read now and returns its tokens.
    private func freshDayTokens() async -> Int? {
        var applied: Int??
        coordinator.onDailyReportAppliedForTesting = { _, state in applied = state.report?.totalTokens }
        coordinator.refreshDailyReport(.claude, reason: "test")
        _ = await until { applied != nil }
        coordinator.onDailyReportAppliedForTesting = nil
        return applied ?? nil
    }

    /// The Claude pass runs with no live account, gives past sessions the owner their files
    /// name, leaves a session with no owner line unassigned, and records its own completion
    /// only: Codex's pass is its own.
    func testClaudePassRunsWithNoLiveAccount() async throws {
        try await legacyTodaysSession("s-a", account: userA, tokens: 1)
        try await legacyTodaysSession("s-b", account: userB, tokens: 1)
        try await legacyTodaysSession("s-u", account: nil, tokens: 1)
        var refreshes = 0
        coordinator.onSessionOwnersAssigned = { refreshes += 1 }
        XCTAssertNil(coordinator.liveAccount[.claude])

        await coordinator.runSessionOwnerPass(tool: .claude)

        let ownerA = try await owner("s-a")
        let ownerB = try await owner("s-b")
        let ownerU = try await owner("s-u")
        XCTAssertEqual(ownerA, accountA.rawValue)
        XCTAssertEqual(ownerB, accountB.rawValue)
        XCTAssertNil(ownerU)
        let claudeStamp = try await store.readSetting(key: "jsonl_account_tag_done_claude")
        let codexStamp = try await store.readSetting(key: "jsonl_account_tag_done_codex_v2")
        XCTAssertNotNil(claudeStamp)
        XCTAssertNil(codexStamp)
        XCTAssertEqual(refreshes, 1)
    }

    /// Before the Claude pass is complete the first account reads its own sessions only: a
    /// session with no owner may be one whose file names another account. A pass stopped by a
    /// file that cannot be read records nothing; run again, it completes, and the first account
    /// reads the unassigned session beside its own while B's session is B's.
    func testFirstClaudeAccountReadsNoUnownedSessionBeforeThePassCompletes() async throws {
        try await todaysSession("s-a", account: accountA, tokens: 700)
        try await legacyTodaysSession("s-b", account: userB, tokens: 40)
        try await legacyTodaysSession("s-u", account: nil, tokens: 7)
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        var tokens = await freshDayTokens()
        XCTAssertEqual(tokens, 700, "before the pass: its own only")

        let file = directory.appendingPathComponent("sessions/proj/s-b.jsonl")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        await coordinator.runSessionOwnerPass(tool: .claude)
        var stamp = try await store.readSetting(key: SQLiteStore.sessionOwnerPassKey(tool: .claude))
        XCTAssertNil(stamp, "the pass could not complete")
        tokens = await freshDayTokens()
        XCTAssertEqual(tokens, 700)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        await coordinator.runSessionOwnerPass(tool: .claude)
        stamp = try await store.readSetting(key: SQLiteStore.sessionOwnerPassKey(tool: .claude))
        XCTAssertNotNil(stamp, "it ran again and completed")
        let shown = await until { self.shownTokens == 707 }
        XCTAssertTrue(shown, "after the pass: its own and the unassigned session")
        let history = try await store.historyOwner(tool: .claude)
        XCTAssertEqual(history.localOwner, .withUnowned(accountA))
        let ownerB = try await owner("s-b")
        XCTAssertEqual(ownerB, accountB.rawValue)
    }

    /// An existing user whose stored sessions all have no owner: while the pass runs, the first
    /// account's local section shows the loading state, not an empty day; a History load waits
    /// for the pass; the poll stores no local activity time. When the pass ends the day holds
    /// the sessions.
    func testFirstAccountShowsLoadingWhileThePassRuns() async throws {
        try await legacyTodaysSession("s-1", account: userA, tokens: 30)
        try await legacyTodaysSession("s-2", account: nil, tokens: 7)
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        _ = await coordinator.historyReport()   // the window's first load, before the pass
        let before = await freshDayTokens()
        XCTAssertNotNil(before, "a day report is on screen before the pass")
        var holdStarted = 0
        coordinator.onOwnerPassHoldStarted = { holdStarted += 1 }

        var duringPass: DailyLocalReportState?
        var historyBeforeEnd = false
        final class Flag: @unchecked Sendable { var value = false }
        let historyDone = Flag()
        var storedActivity: Double?? = .none
        coordinator.whileOwnerPassRunsForTesting = { [unowned self] _ in
            XCTAssertTrue(self.coordinator.holdsLocalRead(.claude))
            // Nothing asks for a read: the pass's own start puts the section into loading.
            duringPass = self.viewModel.dailyReport(for: .claude)
            // A read begun before the pass started lands now: it is not published.
            let early = DailyLocalReport(
                tool: .claude, dayStart: Calendar.current.startOfDay(for: Date()),
                readUntil: Date(), totalTokens: 999, sessionCount: 1, cacheHitRatio: nil,
                projects: [], lastEventAt: nil, value: 0, surfaces: [])
            self.coordinator.finishDailyRefresh(
                tool: .claude, reason: "test", result: .success(early), now: Date(),
                startedUnder: self.coordinator.activation[.claude], epoch: 0)
            XCTAssertNotEqual(self.shownTokens, 999, "a read from before the pass is dropped")
            let history = Task { [coordinator = self.coordinator!] in
                _ = await coordinator.historyReport()
                historyDone.value = true
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
            historyBeforeEnd = historyDone.value
            _ = await self.poll(self.reading(accountA, used: 10, plan: "max",
                                             email: "a@example.com"))
            storedActivity = try? await self.store.withPool { pool in
                try pool.read { db in
                    try Double?.fetchOne(db, sql: """
                        SELECT last_local_activity_at FROM quota_series
                        WHERE tool = 'claude' ORDER BY polled_at DESC LIMIT 1
                        """)
                }
            }
            _ = history
        }
        await coordinator.runSessionOwnerPass(tool: .claude)
        coordinator.whileOwnerPassRunsForTesting = nil

        XCTAssertEqual(duringPass, .loading, "the loading state, not an empty day")
        XCTAssertEqual(holdStarted, 1, "an open History is told at the pass's start")
        XCTAssertFalse(historyBeforeEnd, "History waits for the pass")
        let historyRead = await until { historyDone.value }
        XCTAssertTrue(historyRead, "and reads once it has ended")
        XCTAssertEqual(storedActivity, .some(nil), "no local activity time from a partial read")
        XCTAssertFalse(coordinator.holdsLocalRead(.claude))
        let shown = await until { self.shownTokens == 37 }
        XCTAssertTrue(shown, "after the pass: every session of the day")
    }

    /// A pass that starts and ends while a History report is read makes it read again; a
    /// History load cancelled while it waits for a pass returns nothing and reads nothing.
    func testHistoryReadsAgainAcrossAPassAndStopsWhenCancelled() async throws {
        try await legacyTodaysSession("s-1", account: userA, tokens: 30)
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        var reads = 0
        coordinator.afterHistoryReadForTesting = { [unowned self] in
            reads += 1
            if reads == 1 { await self.coordinator.runSessionOwnerPass(tool: .claude) }
        }
        let report = await coordinator.historyReport()
        XCTAssertNotNil(report)
        XCTAssertEqual(reads, 2, "the read across the pass is not published")
        coordinator.afterHistoryReadForTesting = nil

        try await store.writeSetting(key: SQLiteStore.sessionOwnerPassKey(tool: .claude), value: nil)
        var cancelled: HistoryReport??
        var readWhileHeld = 0
        coordinator.whileOwnerPassRunsForTesting = { [unowned self] _ in
            self.coordinator.afterHistoryReadForTesting = { readWhileHeld += 1 }
            let load = Task { [coordinator = self.coordinator!] in await coordinator.historyReport() }
            try? await Task.sleep(nanoseconds: 300_000_000)
            load.cancel()
            cancelled = await load.value
        }
        await coordinator.runSessionOwnerPass(tool: .claude)
        coordinator.whileOwnerPassRunsForTesting = nil
        coordinator.afterHistoryReadForTesting = nil
        XCTAssertEqual(cancelled, .some(nil), "a cancelled wait returns nothing")
        XCTAssertEqual(readWhileHeld, 0, "and reads nothing")
    }

    // MARK: The History page

    /// The Claude token figure of a page, as printed.
    private func claudeTokens(_ page: HistoryPage?) -> String? {
        guard let page, let column = page.tools.firstIndex(of: .claude),
              let row = page.work.first(where: { $0.label == "Tokens" }) else { return nil }
        return row.cells[column].lines.first?.text
    }

    /// The page reads the live account's work only, and moves to the other account's after a
    /// switch; its dates are the coordinator's one `now`, for the period asked.
    func testTheHistoryPageIsTheLiveAccountsOnTheCoordinatorsClock() async throws {
        try await todaysSession("s-a", account: accountA, tokens: 30)
        try await todaysSession("s-b", account: accountB, tokens: 7_000)
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        let now = Date()
        coordinator.clock = { now }
        let a = await coordinator.historyPage(period: .sevenDays)
        XCTAssertEqual(a?.period, .sevenDays)
        XCTAssertEqual(claudeTokens(a), "30", "A's work only")
        let expected = HistoryDisplay.page(limits: [:], work: [:], period: .sevenDays, now: now,
                                           calendar: .current, pricesCheckedOn: nil)
        XCTAssertEqual(a?.eyebrow, expected.eyebrow, "the period ends at the coordinator's now")

        await poll(reading(accountB, used: 12, plan: "max", email: "b@example.com"))
        let b = await coordinator.historyPage(period: .thirtyDays)
        XCTAssertEqual(b?.period, .thirtyDays)
        XCTAssertEqual(claudeTokens(b), "7k", "B's work only, never A's beside it")
    }

    /// The page waits for an owner pass like the report: a pass that starts and ends during a
    /// read makes it read again, and a load cancelled while held returns nothing, reading nothing.
    func testTheHistoryPageReadsAgainAcrossAPassAndStopsWhenCancelled() async throws {
        try await legacyTodaysSession("s-1", account: userA, tokens: 30)
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        var reads = 0
        coordinator.afterHistoryReadForTesting = { [unowned self] in
            reads += 1
            if reads == 1 { await self.coordinator.runSessionOwnerPass(tool: .claude) }
        }
        let page = await coordinator.historyPage(period: .thirtyDays)
        XCTAssertNotNil(page)
        XCTAssertEqual(reads, 2, "the read across the pass is not published")
        coordinator.afterHistoryReadForTesting = nil

        try await store.writeSetting(key: SQLiteStore.sessionOwnerPassKey(tool: .claude), value: nil)
        var cancelled: HistoryPage??
        var readWhileHeld = 0
        var heldAtStart = false
        coordinator.whileOwnerPassRunsForTesting = { [unowned self] _ in
            heldAtStart = self.coordinator.holdsLocalRead(.claude)
            self.coordinator.afterHistoryReadForTesting = { readWhileHeld += 1 }
            let load = Task { [coordinator = self.coordinator!] in await coordinator.historyPage(period: .twelveMonths) }
            try? await Task.sleep(nanoseconds: 300_000_000)
            load.cancel()
            cancelled = await load.value
        }
        await coordinator.runSessionOwnerPass(tool: .claude)
        coordinator.whileOwnerPassRunsForTesting = nil
        coordinator.afterHistoryReadForTesting = nil
        XCTAssertTrue(heldAtStart)
        XCTAssertEqual(cancelled, .some(nil), "a cancelled wait returns nothing")
        XCTAssertEqual(readWhileHeld, 0, "and reads nothing")
    }

    /// The window picks its period only once the owner pass has cleared, just before the read,
    /// and once: a read repeated across a pass reads the same period. A pick of nothing reads
    /// nothing.
    func testTheHistoryPagePicksItsPeriodWhenTheReadCanStart() async throws {
        try await legacyTodaysSession("s-1", account: userA, tokens: 30)
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        try await store.writeSetting(key: SQLiteStore.sessionOwnerPassKey(tool: .claude), value: nil)
        var picks: [Bool] = []
        var page: HistoryPage?
        var loadTask: Task<HistoryPage?, Never>?
        coordinator.whileOwnerPassRunsForTesting = { [unowned self] _ in
            let load = Task { [coordinator = self.coordinator!] in
                await coordinator.historyPage(pick: {
                    picks.append(coordinator.holdsLocalRead(.claude))
                    return .sevenDays
                })
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
            XCTAssertEqual(picks, [], "nothing is picked while the pass holds the store")
            loadTask = load
        }
        await coordinator.runSessionOwnerPass(tool: .claude)
        coordinator.whileOwnerPassRunsForTesting = nil
        page = await loadTask?.value
        XCTAssertEqual(picks, [false], "picked once, after the pass")
        XCTAssertEqual(page?.period, .sevenDays)

        try await store.writeSetting(key: SQLiteStore.sessionOwnerPassKey(tool: .claude), value: nil)
        var reads = 0
        picks = []
        coordinator.afterHistoryReadForTesting = { [unowned self] in
            reads += 1
            if reads == 1 { await self.coordinator.runSessionOwnerPass(tool: .claude) }
        }
        page = await coordinator.historyPage(pick: { picks.append(false); return .twelveMonths })
        coordinator.afterHistoryReadForTesting = nil
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(picks.count, 1, "the read across the pass is repeated, not picked again")
        XCTAssertEqual(page?.period, .twelveMonths)

        reads = 0
        coordinator.afterHistoryReadForTesting = { reads += 1 }
        let nothing = await coordinator.historyPage(pick: { nil })
        coordinator.afterHistoryReadForTesting = nil
        XCTAssertNil(nothing)
    }

    private func waitFor(seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    /// The History window as the app wires it, on this coordinator, never put on screen.
    private func historyWindow(coalesce: Duration = .milliseconds(1_500),
                               picked: @escaping (HistoryPeriod) -> Void = { _ in }) -> HistoryWindowController {
        let window = HistoryWindowController(load: { [coordinator] pick in
            await coordinator!.historyPage(pick: {
                let period = pick()
                if let period { picked(period) }
                return period
            })
        }, coalesce: coalesce, present: { _ in })
        window.listen(to: coordinator)
        return window
    }

    /// Review 4 of the History window, finding 2: an ordinary turn, in a session already seen,
    /// with no new surface, helper or burn tier, is written by the watcher and an open History
    /// window reads it, with no poll after it.
    func testAnOrdinaryTurnReachesAnOpenHistoryWithNoPoll() async throws {
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        let folder = directory.appendingPathComponent("sessions/proj")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("turns.jsonl")
        let head = #"{"type":"user","sessionId":"turns","message":{"role":"user"}}"# + "\n"
            + #"{"type":"session-owner","accountUuid":"\#(userA)","organizationUuid":"\#(organization)","sessionId":"turns"}"# + "\n"
        try Data(head.utf8).write(to: file)
        await coordinator.runSessionOwnerPass(tool: .claude)
        await coordinator.startLocalWatchersForTesting()
        func append(_ id: String, tokens: Int) throws {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let line = #"{"type":"assistant","sessionId":"turns","requestId":"r-\#(id)","timestamp":"\#(formatter.string(from: Date()))","cwd":"/synthetic/proj","isSidechain":false,"message":{"id":"\#(id)","model":"claude-sonnet-4-6","usage":{"input_tokens":\#(tokens),"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}"# + "\n"
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(line.utf8))
            try handle.close()
        }
        var picks: [HistoryPeriod] = []
        let window = historyWindow(coalesce: .milliseconds(200)) { picks.append($0) }
        defer { window.windowForTesting?.close() }
        window.show()
        var settled = await waitFor(seconds: 10) { window.viewModel.held.count == 3 && !window.viewModel.isLoading }
        XCTAssertTrue(settled)
        // The session's first turn: its new surface may also count as a meaningful delta.
        try append("m1", tokens: 1_000)
        settled = await waitFor(seconds: 10) { picks.count >= 6 && !window.viewModel.isLoading }
        XCTAssertTrue(settled, "the first turn was read: \(picks)")
        try await Task.sleep(nanoseconds: 500_000_000)
        let before = window.viewModel.page
        let picksBefore = picks.count
        // An ordinary turn in the same session.
        try append("m2", tokens: 2_000)
        settled = await waitFor(seconds: 10) { picks.count >= picksBefore + 3 && !window.viewModel.isLoading }
        XCTAssertTrue(settled, "the ordinary turn reached the window: \(picks)")
        XCTAssertNotEqual(window.viewModel.page, before, "the page shows it")
    }

    /// Review 4 of the History window, finding 3: the window opens while an owner pass holds the
    /// store, and the year is chosen. The pass ends; its owners are a change counted before the
    /// worker picks, so the controller's timer, when it fires, asks for nothing more. One read
    /// per period, the year first.
    func testAnOwnerPassEndingWhileTheWindowWaitsCostsOneReadPerPeriod() async throws {
        try await legacyTodaysSession("s-1", account: userA, tokens: 30)
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        try await store.writeSetting(key: SQLiteStore.sessionOwnerPassKey(tool: .claude), value: nil)
        var picks: [HistoryPeriod] = []
        let window = historyWindow { picks.append($0) }
        defer { window.windowForTesting?.close() }
        coordinator.whileOwnerPassRunsForTesting = { _ in
            window.show()
            window.viewModel.select(.twelveMonths)
            try? await Task.sleep(nanoseconds: 300_000_000)
            XCTAssertEqual(picks, [], "nothing is picked while the pass holds the store")
        }
        await coordinator.runSessionOwnerPass(tool: .claude)
        coordinator.whileOwnerPassRunsForTesting = nil
        // The timer (1.5 s) fires after the reads began; give it time and the reads after it.
        try await Task.sleep(nanoseconds: 2_500_000_000)
        let settled = await waitFor(seconds: 10) { !window.viewModel.isLoading }
        XCTAssertTrue(settled)
        XCTAssertEqual(picks, [.twelveMonths, .thirtyDays, .sevenDays], "one read per period")
        XCTAssertEqual(window.viewModel.stale, [])

        // A later write, released by the timer, reads each page once more.
        picks = []
        window.recordsChanged()
        try await Task.sleep(nanoseconds: 2_000_000_000)
        _ = await waitFor(seconds: 10) { !window.viewModel.isLoading }
        XCTAssertEqual(picks.count, 3, "a released change reads each page once: \(picks)")
    }

    /// A committed write tells the History window its pages are stale; a turn of the clock that
    /// the day may have changed. Reads that write nothing say neither.
    func testWritesAndTurnsOfTheClockReachTheHistoryWindow() async throws {
        var changed = 0, days = 0
        coordinator.onHistoryRecordsChanged = { changed += 1 }
        coordinator.onHistoryDayMayHaveChanged = { days += 1 }
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        XCTAssertGreaterThanOrEqual(changed, 1, "a poll")
        XCTAssertEqual(days, 0)
        changed = 0
        for reason in ["jsonl", "backfill", "backfill-repairs", "session-owners"] {
            coordinator.refreshDailyReport(.claude, reason: reason)
        }
        XCTAssertEqual(changed, 4)
        for reason in ["midnight", "calendar", "wake", "day"] {
            coordinator.refreshDailyReport(.claude, reason: reason)
        }
        XCTAssertEqual(days, 4)
        changed = 0
        days = 0
        for reason in ["open", "launch", "account", "coalesced"] {
            coordinator.refreshDailyReport(.claude, reason: reason)
        }
        XCTAssertEqual(changed, 0)
        XCTAssertEqual(days, 0)
        coordinator.onHistoryRecordsChanged = nil
        coordinator.onHistoryDayMayHaveChanged = nil
    }

    /// A monthly reading of the first account taken with the meter.
    private func monthlyReading(used: Double) -> QuotaSnapshot {
        QuotaSnapshot(
            tool: .claude, primaryUsedPct: 9, primaryResetsAt: nil, primaryWindowSeconds: nil,
            secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: false,
            monthlyLimit: MonthlyLimit(limitAmount: 1000, usedAmount: used, remainingPercent: 50,
                                       resetsAt: Date().addingTimeInterval(10 * 86_400),
                                       unit: .money(currency: "USD", exponent: 2)),
            source: .oauth, email: "a@example.com", planType: "max", accountKey: accountA)
    }

    /// A rise in the monthly meter over intervals a running owner pass spans stays
    /// unattributed, local burn or not: the poll during the pass and the first one after it.
    /// The next interval is classified again.
    func testMonthlyRiseAcrossThePassStaysUnattributed() async throws {
        try await todaysSession("s-a", account: accountA, tokens: 50_000)
        await poll(monthlyReading(used: 100))
        coordinator.whileOwnerPassRunsForTesting = { [unowned self] _ in
            _ = await self.poll(self.monthlyReading(used: 200))
        }
        await coordinator.runSessionOwnerPass(tool: .claude)
        coordinator.whileOwnerPassRunsForTesting = nil
        await poll(monthlyReading(used: 300))

        func split() async throws -> (local: Double, off: Double) {
            let raw = try await store.readSetting(
                key: AccountKey.settingsKey("monthly_attrib_accum_claude", account: accountA))
            let json = try XCTUnwrap(raw.flatMap { $0.data(using: .utf8) })
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
            return ((object["localCumAmount"] as? Double) ?? -1,
                    (object["offCumAmount"] as? Double) ?? -1)
        }
        var shares = try await split()
        XCTAssertEqual(shares.local, 0, "nothing classified across the pass")
        XCTAssertEqual(shares.off, 0)

        await poll(monthlyReading(used: 350))
        shares = try await split()
        XCTAssertEqual(shares.local + shares.off, 50, "the next interval is classified")
    }

    /// While the pass runs, a poll for the first account hands the state engine no local
    /// input: no active surface, no subagent, no activity time, no recent tokens. After the pass
    /// the same work counts.
    func testPollUsesNoLocalInputWhileThePassRuns() async throws {
        try await todaysSession("s-a", account: accountA, tokens: 30)
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        var during: StateInputs?
        coordinator.whileOwnerPassRunsForTesting = { [unowned self] _ in
            self.coordinator.onStateInputsForTesting = { during = $0 }
            _ = await self.poll(self.reading(accountA, used: 10, plan: "max",
                                             email: "a@example.com"))
            self.coordinator.onStateInputsForTesting = nil
        }
        await coordinator.runSessionOwnerPass(tool: .claude)
        coordinator.whileOwnerPassRunsForTesting = nil
        let held = try XCTUnwrap(during)
        XCTAssertEqual(held.activeSurfaceBucketCount, 0)
        XCTAssertEqual(held.subagentCount, 0)
        XCTAssertNil(held.lastLocalActivityAt)
        XCTAssertNil(held.localTokensLast2Min)

        var after: StateInputs?
        coordinator.onStateInputsForTesting = { after = $0 }
        await poll(reading(accountA, used: 11, plan: "max", email: "a@example.com"))
        XCTAssertEqual(after?.activeSurfaceBucketCount, 1, "the same work counts after the pass")
    }

    /// A second account's local read is partial too while the pass runs (its own sessions may
    /// have no owner yet): its poll takes no local input, so missing local work cannot raise an
    /// Elsewhere notice or show as Elsewhere. After the pass its work counts.
    func testSecondAccountTakesNoLocalInputWhileThePassRuns() async throws {
        try await todaysSession("s-b", account: accountB, tokens: 30)
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        await poll(reading(accountB, used: 9, plan: "pro", email: "b@example.com"))
        var during: StateInputs?
        coordinator.whileOwnerPassRunsForTesting = { [unowned self] _ in
            XCTAssertFalse(self.coordinator.holdsLocalRead(.claude), "B is not the first account")
            XCTAssertTrue(self.coordinator.localReadPartial(.claude))
            self.coordinator.onStateInputsForTesting = { during = $0 }
            _ = await self.poll(self.reading(accountB, used: 10, plan: "pro",
                                             email: "b@example.com"))
            self.coordinator.onStateInputsForTesting = nil
        }
        await coordinator.runSessionOwnerPass(tool: .claude)
        coordinator.whileOwnerPassRunsForTesting = nil
        let held = try XCTUnwrap(during)
        XCTAssertEqual(held.activeSurfaceBucketCount, 0)
        XCTAssertNil(held.lastLocalActivityAt, "an idle-looking machine cannot raise Elsewhere")
        XCTAssertNil(held.localTokensLast2Min)
        XCTAssertFalse(coordinator.localReadPartial(.claude))

        var after: StateInputs?
        coordinator.onStateInputsForTesting = { after = $0 }
        await poll(reading(accountB, used: 11, plan: "pro", email: "b@example.com"))
        XCTAssertEqual(after?.activeSurfaceBucketCount, 1, "B's work counts after the pass")
        XCTAssertNotNil(after?.lastLocalActivityAt)
    }

    /// The first Claude account's day holds the sessions with no owner, at first proof, after
    /// A → B → A and after a relaunch; the second account's day holds its own only.
    func testFirstClaudeAccountDayHoldsSessionsWithNoOwner() async throws {
        try await todaysSession("s-a", account: accountA, tokens: 700)
        try await todaysSession("s-b", account: accountB, tokens: 40)
        try await todaysSession("s-u", account: nil, tokens: 7)
        await coordinator.runSessionOwnerPass(tool: .claude)
        await poll(reading(accountA, used: 9, plan: "max", email: "a@example.com"))
        var shown = await until { self.shownTokens == 707 }
        XCTAssertTrue(shown, "A, the first account: its own and the unowned session")
        await poll(reading(accountB, used: 40, plan: "pro", email: "b@example.com"))
        shown = await until { self.shownTokens == 40 }
        XCTAssertTrue(shown, "B: its own only")
        await poll(reading(accountA, used: 12, plan: "max", email: "a@example.com"))
        shown = await until { self.shownTokens == 707 }
        XCTAssertTrue(shown, "A again")

        viewModel = AppViewModel()
        coordinator = makeCoordinator(viewModel: viewModel)
        await coordinator.restoreForTesting()
        shown = await until { self.shownTokens == 707 }
        XCTAssertTrue(shown, "A after a relaunch")
    }
}
