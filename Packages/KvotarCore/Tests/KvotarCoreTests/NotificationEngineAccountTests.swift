import XCTest
import GRDB
@testable import KvotarCore

private final class AccountPresenter: NotificationPresenter, @unchecked Sendable {
    private let lock = NSLock()
    private var _decisions: [NotificationDecision] = []
    func present(_ decision: NotificationDecision) async {
        lock.withLock { _decisions.append(decision) }
    }
    private var _resets: [AccountKey?] = []
    private var _ended: [Date?] = []
    func windowDidReset(_ tool: Tool, account: AccountKey?, endedResetsAt: Date?) async {
        lock.withLock { _resets.append(account); _ended.append(endedResetsAt) }
    }
    var endedWindows: [Date?] { lock.withLock { _ended } }
    var resets: [AccountKey?] { lock.withLock { _resets } }
    var requestIDs: [String] { lock.withLock { _decisions.map(\.stableRequestID) } }
    var kinds: [NotificationEventType] { lock.withLock { _decisions.map(\.eventType) } }
    var variants: [String?] { lock.withLock { _decisions.map(\.copyVariant) } }
}

/// Notification state belongs to an account (decision record 0006): arriving on an account
/// sends nothing, what the arrival showed counts as seen, and each account keeps and resumes
/// its own episodes. The account keys are digests of made-up ids.
final class NotificationEngineAccountTests: XCTestCase {

    private var dbPath: String!
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    /// The tool under test: every test runs once for each tool, on a database of its own,
    /// since the account boundary is shared code keyed by `Tool`.
    private var tool: Tool = .codex
    private var accountA: AccountKey {
        .identified(tool: tool, userId: "user-synthetic-0001",
                    workspaceId: "00000000-0000-4000-8000-0000000000a1")
    }
    private var accountB: AccountKey {
        .identified(tool: tool, userId: "user-synthetic-0001",
                    workspaceId: "00000000-0000-4000-8000-0000000000b2")
    }

    override func setUp() {
        super.setUp()
        dbPath = NSTemporaryDirectory().appending("kvotar-notif-account-\(UUID().uuidString).db")
    }

    override func tearDown() {
        for tool in ["", ".claude", ".codex"] {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: dbPath + tool + suffix)
            }
        }
        dbPath = nil
        super.tearDown()
    }

    private func makeEngine(_ store: SQLiteStore) -> (NotificationEngine, AccountPresenter) {
        let presenter = AccountPresenter()
        return (NotificationEngine(store: store, presenter: presenter,
                                   weeklyLadderEnabled: true), presenter)
    }

    private var resetsAt: Date { base.addingTimeInterval(3 * 3600) }

    private func weekly(tier: LongLimitAssessment.Tier, used: Double,
                        limit: BlockEpisode.Limit = .secondary) -> LongLimitAssessment {
        LongLimitAssessment(limit: limit, tier: tier, usedPct: used, elapsedPct: 30,
                            resetsAt: base.addingTimeInterval(4 * 86_400),
                            periodSeconds: 7 * 86_400)
    }

    private func signal(state: AppState, util: Double, episode: BlockEpisode? = nil,
                        longLimit: LongLimitAssessment? = nil,
                        weekly: LongLimitAssessment? = nil) -> NotificationSignal {
        NotificationSignal(
            tool: tool, state: state, utilizationPct: util, runwayMinutes: nil,
            resetsAt: resetsAt, primaryWindowSeconds: 18_000, blockEpisode: episode,
            longLimit: longLimit, weekly: weekly, now: base)
    }

    private func change(to: AppState, from: AppState = .idleFallback, util: Double,
                        episode: BlockEpisode? = nil,
                        longLimit: LongLimitAssessment? = nil) -> StateChange {
        StateChange(tool: tool, previous: from, new: to, utilizationPct: util,
                    runwayMinutes: nil, resetsAt: resetsAt, extraUsageEnabled: nil,
                    extraUsageUsedCredits: nil, extraUsageMonthlyLimit: nil,
                    extraUsageIsCached: false, blockEpisode: episode, longLimit: longLimit)
    }

    private func rows(_ store: SQLiteStore, _ sql: String) async throws -> Int {
        try await store.withPool { pool in try pool.read { db in try Int.fetchOne(db, sql: sql) ?? 0 } }
    }

    // MARK: The silent baseline

    func testArrivalBlockedStaysSilentAndNextUnchangedPollToo() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let (engine, presenter) = makeEngine(store)
            let episode = BlockEpisode(tool: tool, limit: .secondary,
                                       limitResetsAt: base.addingTimeInterval(2 * 86_400))
            let blocked = signal(state: .overQuota, util: 100, episode: episode)

            await engine.resetAccount(tool: tool, account: accountB)
            await engine.establishBaseline(signal: blocked)
            // The next poll: unchanged, and the state engine now reports its first block transition.
            await engine.evaluateCycle(change: change(to: .overQuota, util: 100, episode: episode),
                                       signal: blocked, now: base.addingTimeInterval(120))

            XCTAssertEqual(presenter.kinds, [])
            let written = try await rows(store, "SELECT COUNT(*) FROM notification_events")
            XCTAssertEqual(written, 0, "the baseline writes no notification row")

            // A later, different block on this account is news.
            let next = BlockEpisode(tool: tool, limit: .primary,
                                    limitResetsAt: base.addingTimeInterval(9 * 86_400))
            await engine.evaluateCycle(
                change: change(to: .overQuota, from: .healthy, util: 100, episode: next),
                signal: signal(state: .overQuota, util: 100, episode: next),
                now: base.addingTimeInterval(240))
            XCTAssertEqual(presenter.kinds, [.overQuota])
        }
    }

    func testArrivalNearlySpentOnSecondaryIsSilent() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let (engine, presenter) = makeEngine(store)
            let spent = weekly(tier: .nearlySpent, used: 93)

            await engine.resetAccount(tool: tool, account: accountB)
            await engine.establishBaseline(
                signal: signal(state: .limitNearlySpent, util: 40, longLimit: spent, weekly: spent))
            await engine.evaluateCycle(
                change: change(to: .limitNearlySpent, util: 40, longLimit: spent),
                signal: signal(state: .limitNearlySpent, util: 40, longLimit: spent, weekly: spent),
                now: base.addingTimeInterval(120))

            XCTAssertEqual(presenter.kinds, [])
        }
    }

    func testArrivalPastWeeklyStepIsSilentThenLaterCrossingNotifies() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let (engine, presenter) = makeEngine(store)
            let half = weekly(tier: .aheadOfPace, used: 55)
            XCTAssertEqual(WeeklyLadder.step(for: half), .half)

            await engine.resetAccount(tool: tool, account: accountB)
            await engine.establishBaseline(
                signal: signal(state: .limitAheadOfPace, util: 20, longLimit: half, weekly: half))
            await engine.evaluateCycle(
                change: nil,
                signal: signal(state: .limitAheadOfPace, util: 20, longLimit: half, weekly: half),
                now: base.addingTimeInterval(120))
            XCTAssertEqual(presenter.kinds, [], "the step the arrival showed counts as seen")

            // The account goes on to the next step: that one is its own news.
            let quarter = weekly(tier: .aheadOfPace, used: StateEngine.weeklySecondNoticePct + 2)
            XCTAssertEqual(WeeklyLadder.step(for: quarter), .quarter)
            await engine.evaluateCycle(
                change: nil,
                signal: signal(state: .limitAheadOfPace, util: 20, longLimit: quarter,
                               weekly: quarter),
                now: base.addingTimeInterval(240))
            XCTAssertEqual(presenter.kinds, [.limitAheadOfPace])
            XCTAssertEqual(presenter.variants, [WeeklyLadder.Step.quarter.rawValue])
        }
    }

    /// Two engines over one store are two launches.
    func testBaselineSurvivesRelaunch() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let episode = BlockEpisode(tool: tool, limit: .secondary,
                                       limitResetsAt: base.addingTimeInterval(2 * 86_400))
            let blocked = signal(state: .overQuota, util: 100, episode: episode)
            let (first, _) = makeEngine(store)
            await first.resetAccount(tool: tool, account: accountB)
            await first.establishBaseline(signal: blocked)

            let (second, presenter) = makeEngine(store)
            await second.resetAccount(tool: tool, account: accountB)
            await second.evaluateCycle(change: change(to: .overQuota, util: 100, episode: episode),
                                       signal: blocked, now: base.addingTimeInterval(600))

            XCTAssertEqual(presenter.kinds, [])
        }
    }

    // MARK: Each account has its own state

    /// What one account announced is not announced for another, and is still remembered when
    /// the first returns.
    func testEachAccountKeepsAndResumesItsOwnEpisode() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let (engine, presenter) = makeEngine(store)
            let episode = BlockEpisode(tool: tool, limit: .secondary,
                                       limitResetsAt: base.addingTimeInterval(2 * 86_400))
            let blocked = signal(state: .overQuota, util: 100, episode: episode)

            await engine.resetAccount(tool: tool, account: accountA)
            await engine.evaluateCycle(
                change: change(to: .overQuota, from: .healthy, util: 100, episode: episode),
                signal: blocked, now: base)
            XCTAssertEqual(presenter.kinds, [.overQuota])
            let owned = try await rows(
                store, "SELECT COUNT(*) FROM notification_events WHERE account_key = '\(accountA.rawValue)'")
            XCTAssertEqual(owned, 1, "the row carries the account it fired for")

            // On B nothing of A's is stored under B's keys.
            await engine.resetAccount(tool: tool, account: accountB)
            let underB = try await store.readSetting(
                key: AccountKey.settingsKey(BlockEpisode.settingsKey(for: tool), account: accountB))
            XCTAssertNil(underB)

            // Back on A: the same block is the same episode.
            await engine.resetAccount(tool: tool, account: accountA)
            await engine.evaluateCycle(change: change(to: .overQuota, util: 100, episode: episode),
                                       signal: blocked, now: base.addingTimeInterval(600))
            XCTAssertEqual(presenter.kinds, [.overQuota], "A resumes its own episode")
        }
    }

    /// A dismissal reaches only a notice of the live account, in its own window.
    func testDismissingPreviousAccountsNoticeLeavesNewAccountsAlone() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let (engine, _) = makeEngine(store)
            let episode = BlockEpisode(tool: tool, limit: .primary, limitResetsAt: resetsAt)
            let blocked = signal(state: .overQuota, util: 100, episode: episode)

            // Both accounts fire a block inside windows that share one start.
            for account in [accountA, accountB] {
                await engine.resetAccount(tool: tool, account: account)
                await engine.evaluateCycle(
                    change: change(to: .overQuota, from: .healthy, util: 100, episode: episode),
                    signal: blocked, now: base)
            }
            // B is live. The dismissal of a notice is recorded on B's row only.
            await engine.markDismissed(tool: tool, eventType: .overQuota,
                                       now: base.addingTimeInterval(60))

            let dismissedA = try await rows(store, """
                SELECT COUNT(*) FROM notification_events
                WHERE account_key = '\(accountA.rawValue)' AND dismissed_at IS NOT NULL
                """)
            let dismissedB = try await rows(store, """
                SELECT COUNT(*) FROM notification_events
                WHERE account_key = '\(accountB.rawValue)' AND dismissed_at IS NOT NULL
                """)
            XCTAssertEqual(dismissedA, 0)
            XCTAssertEqual(dismissedB, 1)
        }
    }

    /// An engine not pointed at any account (no account proven yet, or a store from before
    /// accounts were tracked) keeps the plain per-tool keys, for either tool. These are the keys
    /// the update carries to the first identified account.
    func testToolWithoutAccountKeepsPlainSettingsKeys() async throws {
        for tool in Tool.allCases {
            let path = dbPath + ".\(tool.rawValue)"
            defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }
            let store = try SQLiteStore(path: path)
            let (engine, presenter) = makeEngine(store)
            let episode = BlockEpisode(tool: tool, limit: .secondary,
                                       limitResetsAt: base.addingTimeInterval(2 * 86_400))
            let blocked = StateChange(
                tool: tool, previous: .healthy, new: .overQuota, utilizationPct: 100,
                runwayMinutes: nil, resetsAt: resetsAt, extraUsageEnabled: nil,
                extraUsageUsedCredits: nil, extraUsageMonthlyLimit: nil, extraUsageIsCached: false,
                blockEpisode: episode, longLimit: nil)

            await engine.evaluateCycle(change: blocked, signal: nil, now: base)

            XCTAssertEqual(presenter.kinds, [.overQuota], "\(tool)")
            let stored = try await store.readSetting(key: BlockEpisode.settingsKey(for: tool))
            XCTAssertEqual(stored, episode.key, "\(tool)")
        }
    }

    // MARK: Review fixes: crash recovery, pre-reset, the notice's own account

    private func reading(_ account: AccountKey, used: Double, blocked: Bool = false,
                         resetsAt: Date? = nil) -> QuotaSnapshot {
        QuotaSnapshot(tool: tool, primaryUsedPct: used,
                      primaryResetsAt: resetsAt ?? self.resetsAt, primaryWindowSeconds: 18_000,
                      secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: blocked,
                      email: "name@example.com", planType: "prolite", accountKey: account)
    }

    /// The switch is on disk, and the process ended before the arrival's first evaluation. The
    /// next launch still owes the baseline: nothing is sent from the restore or from the first
    /// reading, and later news notifies as usual.
    func testSwitchWithoutBaselineIsRecoveredSilentlyAtNextLaunch() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            try await store.writePoll(snapshot: reading(accountA, used: 10), now: base)
            try await store.writePoll(snapshot: reading(accountB, used: 100, blocked: true),
                                      now: base.addingTimeInterval(60))
            var pending = try await store.isBaselinePending(tool: tool, account: accountB)
            XCTAssertTrue(pending, "the mark is written with the switch")
            let firstProof = try await store.isBaselinePending(tool: tool, account: accountA)
            XCTAssertFalse(firstProof, "the first proven account owes none")

            let (engine, presenter) = makeEngine(store)
            await engine.resetAccount(tool: tool, account: accountB)
            let episode = BlockEpisode(tool: tool, limit: .secondary,
                                       limitResetsAt: base.addingTimeInterval(2 * 86_400))
            let blocked = signal(state: .overQuota, util: 100, episode: episode)
            // The launch restore: a transition and no reading.
            await engine.evaluateCycle(change: change(to: .overQuota, util: 100, episode: episode),
                                       signal: nil, now: base.addingTimeInterval(120))
            // The first reading, then an unchanged one.
            await engine.evaluateCycle(change: change(to: .overQuota, util: 100, episode: episode),
                                       signal: blocked, now: base.addingTimeInterval(180))
            await engine.evaluateCycle(change: nil, signal: blocked,
                                       now: base.addingTimeInterval(300))

            XCTAssertEqual(presenter.kinds, [])
            pending = try await store.isBaselinePending(tool: tool, account: accountB)
            XCTAssertFalse(pending, "consumed by the first reading")

            let next = BlockEpisode(tool: tool, limit: .primary,
                                    limitResetsAt: base.addingTimeInterval(9 * 86_400))
            await engine.evaluateCycle(
                change: change(to: .overQuota, from: .healthy, util: 100, episode: next),
                signal: signal(state: .overQuota, util: 100, episode: next),
                now: base.addingTimeInterval(420))
            XCTAssertEqual(presenter.kinds, [.overQuota])
        }
    }

    private func nearReset(minutes: Double, now: Date, wobble: TimeInterval = 0,
                           width: Int = 18_000) -> NotificationSignal {
        NotificationSignal(
            tool: tool, state: .atRisk, utilizationPct: 90, runwayMinutes: nil,
            resetsAt: base.addingTimeInterval(minutes * 60 + wobble),
            primaryWindowSeconds: width, now: now)
    }

    /// Arriving on an account that is in a warning state minutes before its reset: the
    /// "resets soon" notice counts as sent for that window. Without the baseline the same two
    /// polls do send it, which is what makes this test mean something.
    func testArrivalShortlyBeforeResetDoesNotSendResetsSoonOnTheNextPoll() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            try await store.writeSetting(key: NotificationGroup.windowReset.settingsKey, value: "true")

            let (control, controlPresenter) = makeEngine(store)
            await control.resetAccount(tool: tool, account: accountA)
            await control.evaluateCycle(change: nil, signal: nearReset(minutes: 12, now: base), now: base)
            let later = base.addingTimeInterval(120)
            await control.evaluateCycle(change: nil, signal: nearReset(minutes: 12, now: later),
                                        now: later)
            XCTAssertEqual(controlPresenter.kinds, [.windowResetPre], "the control does send it")

            let (engine, presenter) = makeEngine(store)
            await engine.resetAccount(tool: tool, account: accountB)
            await engine.establishBaseline(signal: nearReset(minutes: 12, now: base))
            // The provider reports the same reset a second off: it is the same window.
            await engine.evaluateCycle(change: nil,
                                       signal: nearReset(minutes: 12, now: later, wobble: 1),
                                       now: later)
            XCTAssertEqual(presenter.kinds, [])

            // And it survives a relaunch inside the same window.
            let (relaunched, relaunchedPresenter) = makeEngine(store)
            await relaunched.resetAccount(tool: tool, account: accountB)
            let evenLater = base.addingTimeInterval(240)
            await relaunched.evaluateCycle(change: nil, signal: nearReset(minutes: 12, now: evenLater),
                                           now: evenLater)
            await relaunched.evaluateCycle(
                change: nil, signal: nearReset(minutes: 12, now: evenLater.addingTimeInterval(60)),
                now: evenLater.addingTimeInterval(60))
            XCTAssertEqual(relaunchedPresenter.kinds, [])
        }
    }

    /// A delivered notice names its account and window. Dismissing A's notice while B is live
    /// marks A's row, and the two accounts' notices never share an identifier.
    func testDismissingAsDeliveredNoticeWhileBIsLiveMarksAsRow() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let (engine, presenter) = makeEngine(store)
            let episode = BlockEpisode(tool: tool, limit: .primary, limitResetsAt: resetsAt)
            let blocked = signal(state: .overQuota, util: 100, episode: episode)
            for account in [accountA, accountB] {
                await engine.resetAccount(tool: tool, account: account)
                await engine.evaluateCycle(
                    change: change(to: .overQuota, from: .healthy, util: 100, episode: episode),
                    signal: blocked, now: base)
            }
            XCTAssertEqual(presenter.requestIDs.count, 2)
            XCTAssertEqual(Set(presenter.requestIDs).count, 2,
                           "same tool, event and window, two accounts: two identifiers")

            let window = try await rows(store, "SELECT window_start FROM notification_events LIMIT 1")
            await engine.markDismissed(tool: tool, eventType: .overQuota, account: accountA,
                                       windowStart: window, now: base.addingTimeInterval(60))

            let dismissedA = try await rows(store, """
                SELECT COUNT(*) FROM notification_events
                WHERE account_key = '\(accountA.rawValue)' AND dismissed_at IS NOT NULL
                """)
            let dismissedB = try await rows(store, """
                SELECT COUNT(*) FROM notification_events
                WHERE account_key = '\(accountB.rawValue)' AND dismissed_at IS NOT NULL
                """)
            XCTAssertEqual(dismissedA, 1)
            XCTAssertEqual(dismissedB, 0)
        }
    }

    /// A window reset seen on A's reading and still queued when B became live is dropped; B's
    /// own reset withdraws B's notices only.
    func testQueuedResetOfPreviousAccountIsDropped() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let (engine, presenter) = makeEngine(store)
            await engine.resetAccount(tool: tool, account: accountB)

            await engine.handleWindowReset(WindowReset(tool: tool, account: accountA))
            XCTAssertEqual(presenter.resets, [])

            await engine.handleWindowReset(WindowReset(tool: tool, account: accountB))
            XCTAssertEqual(presenter.resets, [accountB])
        }
    }

    /// A window reset and a state transition are stored with the account whose reading showed
    /// them, and the reset on the bus names it too.
    func testResetAndTransitionRowsCarryTheirAccount() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let state = StateEngine(store: store)
            func inputs(_ snapshot: QuotaSnapshot, at now: Date) -> StateInputs {
                StateInputs(tool: tool, snapshot: snapshot, health: .healthy,
                            forecast: Forecast(tool: tool, tier: .unknown, runwayMinutes: nil,
                                               burnRatePerMin: nil, isEstimate: false, pollCount: 0),
                            trigger: .poll, now: now)
            }
            _ = await state.evaluate(inputs(
                reading(accountB, used: 90, resetsAt: base.addingTimeInterval(1800)), at: base))
            let after = base.addingTimeInterval(120)
            _ = await state.evaluate(inputs(
                reading(accountB, used: 2, resetsAt: after.addingTimeInterval(5 * 3600)), at: after))

            // A block is a transition whatever came before it.
            let blockedAt = after.addingTimeInterval(120)
            _ = await state.evaluate(inputs(
                reading(accountB, used: 100, blocked: true,
                        resetsAt: after.addingTimeInterval(5 * 3600)), at: blockedAt))

            var iterator = state.windowResets.makeAsyncIterator()
            let reset = await iterator.next()
            XCTAssertEqual(reset, WindowReset(tool: tool, account: accountB,
                                              endedResetsAt: base.addingTimeInterval(1800)),
                           "the reset names its account and the window that ended")
            let resetRows = try await rows(store, """
                SELECT COUNT(*) FROM discontinuity_events
                WHERE event_type = 'window_reset' AND account_key = '\(accountB.rawValue)'
                """)
            XCTAssertEqual(resetRows, 1)
            let unowned = try await rows(
                store, "SELECT COUNT(*) FROM state_transitions WHERE account_key IS NULL")
            let owned = try await rows(store, """
                SELECT COUNT(*) FROM state_transitions WHERE account_key = '\(accountB.rawValue)'
                """)
            XCTAssertEqual(unowned, 0)
            XCTAssertGreaterThan(owned, 0)
        }
    }

    // MARK: Fresh state and caps per account

    /// The "no sign-in file" account takes nothing from what was recorded before accounts were
    /// tracked: an episode stored under the plain key does not count as already told for it.
    func testUnidentifiedStartsWithFreshSettingsState() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let episode = BlockEpisode(tool: tool, limit: .secondary,
                                       limitResetsAt: base.addingTimeInterval(2 * 86_400))
            let blocked = signal(state: .overQuota, util: 100, episode: episode)
            let blockChange = change(to: .overQuota, from: .healthy, util: 100, episode: episode)

            // Before accounts were tracked: told once, then quiet.
            let (before, beforePresenter) = makeEngine(store)
            await before.evaluateCycle(change: blockChange, signal: blocked, now: base)
            await before.evaluateCycle(change: nil, signal: blocked, now: base.addingTimeInterval(60))
            XCTAssertEqual(beforePresenter.kinds, [.overQuota])

            let (engine, presenter) = makeEngine(store)
            await engine.resetAccount(tool: tool, account: .unidentified)
            await engine.evaluateCycle(change: blockChange, signal: blocked,
                                       now: base.addingTimeInterval(120))
            XCTAssertEqual(presenter.kinds, [.overQuota], "its own first block is news")
            let own = try await rows(store, """
                SELECT COUNT(*) FROM notification_events WHERE account_key = 'unidentified'
                """)
            XCTAssertEqual(own, 1)
        }
    }

    /// The per-window cap is counted per account: A's notice does not use up B's, and A is
    /// still capped when it returns in the same window.
    func testNotificationCapsAreCountedPerAccount() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let (engine, presenter) = makeEngine(store)
            // A block with no episode is held to one notice per window.
            let blocked = signal(state: .overQuota, util: 100)
            let blockChange = change(to: .overQuota, from: .healthy, util: 100)

            await engine.resetAccount(tool: tool, account: accountA)
            await engine.evaluateCycle(change: blockChange, signal: blocked, now: base)
            await engine.evaluateCycle(change: blockChange, signal: blocked,
                                       now: base.addingTimeInterval(60))
            XCTAssertEqual(presenter.kinds, [.overQuota], "A is capped at one")

            await engine.resetAccount(tool: tool, account: accountB)
            await engine.evaluateCycle(change: blockChange, signal: blocked,
                                       now: base.addingTimeInterval(120))
            XCTAssertEqual(presenter.kinds, [.overQuota, .overQuota], "B has its own count")

            await engine.resetAccount(tool: tool, account: accountA)
            await engine.evaluateCycle(change: blockChange, signal: blocked,
                                       now: base.addingTimeInterval(180))
            XCTAssertEqual(presenter.kinds, [.overQuota, .overQuota], "A is still capped")
        }
    }

    // MARK: Second review: recovery, failed writes, a late reset, a suspended cycle

    /// B arrives at 40%, the switch is on disk, and the process ends before the baseline. At
    /// launch the baseline is taken from the stored arrival reading. A block the first poll
    /// then finds began after the arrival, and is told.
    func testRecoveredBaselineComesFromTheArrivalReadingSoALaterBlockIsTold() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            try await store.writePoll(snapshot: reading(accountA, used: 10), now: base)
            try await store.writePoll(snapshot: reading(accountB, used: 40),
                                      now: base.addingTimeInterval(60))

            let (engine, presenter) = makeEngine(store)
            await engine.resetAccount(tool: tool, account: accountB)
            // Launch: the stored arrival reading, at 40% and not blocked.
            await engine.recoverBaseline(signal: signal(state: .healthy, util: 40))
            let pending = try await store.isBaselinePending(tool: tool, account: accountB)
            XCTAssertFalse(pending)
            XCTAssertEqual(presenter.kinds, [])

            let episode = BlockEpisode(tool: tool, limit: .primary, limitResetsAt: resetsAt)
            await engine.evaluateCycle(
                change: change(to: .overQuota, from: .healthy, util: 100, episode: episode),
                signal: signal(state: .overQuota, util: 100, episode: episode),
                now: base.addingTimeInterval(180))
            XCTAssertEqual(presenter.kinds, [.overQuota])

            // With no baseline owed, recovery does nothing: an ordinary launch is not silenced.
            let (ordinary, ordinaryPresenter) = makeEngine(store)
            await ordinary.resetAccount(tool: tool, account: accountA)
            await ordinary.recoverBaseline(signal: signal(state: .overQuota, util: 100,
                                                          episode: episode))
            await ordinary.evaluateCycle(
                change: change(to: .overQuota, from: .healthy, util: 100, episode: episode),
                signal: signal(state: .overQuota, util: 100, episode: episode),
                now: base.addingTimeInterval(240))
            XCTAssertEqual(ordinaryPresenter.kinds, [.overQuota])
        }
    }

    /// The baseline's values and the end of its mark are one write. When it fails, nothing is
    /// recorded, the mark stays, and the account stays silent until a later write succeeds.
    func testFailedBaselineWriteKeepsTheMarkAndTheSilence() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            try await store.writePoll(snapshot: reading(accountA, used: 10), now: base)
            try await store.writePoll(snapshot: reading(accountB, used: 100, blocked: true),
                                      now: base.addingTimeInterval(60))
            try await store.withPool { pool in
                try pool.write { db in
                    try db.execute(sql: """
                        CREATE TRIGGER fail_settings BEFORE INSERT ON settings
                        BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END
                        """)
                }
            }
            let (engine, presenter) = makeEngine(store)
            await engine.resetAccount(tool: tool, account: accountB)
            let episode = BlockEpisode(tool: tool, limit: .secondary,
                                       limitResetsAt: base.addingTimeInterval(2 * 86_400))
            let blocked = signal(state: .overQuota, util: 100, episode: episode)
            let blockChange = change(to: .overQuota, util: 100, episode: episode)

            await engine.establishBaseline(signal: blocked)
            var pending = try await store.isBaselinePending(tool: tool, account: accountB)
            XCTAssertTrue(pending, "the mark is not cleared when the values were not written")
            await engine.evaluateCycle(change: blockChange, signal: blocked,
                                       now: base.addingTimeInterval(120))
            XCTAssertEqual(presenter.kinds, [], "still silent, and still owed")

            // A relaunch in that state is silent too.
            let (relaunched, relaunchedPresenter) = makeEngine(store)
            await relaunched.resetAccount(tool: tool, account: accountB)
            await relaunched.evaluateCycle(change: blockChange, signal: nil,
                                           now: base.addingTimeInterval(150))
            XCTAssertEqual(relaunchedPresenter.kinds, [])

            try await store.withPool { pool in
                try pool.write { db in try db.execute(sql: "DROP TRIGGER fail_settings") }
            }
            await engine.evaluateCycle(change: blockChange, signal: blocked,
                                       now: base.addingTimeInterval(180))
            await engine.evaluateCycle(change: blockChange, signal: blocked,
                                       now: base.addingTimeInterval(240))
            pending = try await store.isBaselinePending(tool: tool, account: accountB)
            XCTAssertFalse(pending)
            XCTAssertEqual(presenter.kinds, [])
        }
    }

    /// A mark that cannot be read counts as owed: nothing is sent, and it is asked again.
    func testUnreadableMarkKeepsTheCycleSilent() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            try await store.writePoll(snapshot: reading(accountA, used: 10), now: base)
            let (engine, presenter) = makeEngine(store)
            await engine.resetAccount(tool: tool, account: accountA)
            try await store.withPool { pool in
                try pool.write { db in
                    try db.execute(sql: "ALTER TABLE known_accounts RENAME TO known_accounts_away")
                }
            }
            let episode = BlockEpisode(tool: tool, limit: .primary, limitResetsAt: resetsAt)
            let blockChange = change(to: .overQuota, from: .healthy, util: 100, episode: episode)
            await engine.evaluateCycle(change: blockChange, signal: nil, now: base)
            XCTAssertEqual(presenter.kinds, [])

            try await store.withPool { pool in
                try pool.write { db in
                    try db.execute(sql: "ALTER TABLE known_accounts_away RENAME TO known_accounts")
                }
            }
            // Readable again, and nothing was owed: the block is told.
            await engine.evaluateCycle(change: blockChange,
                                       signal: signal(state: .overQuota, util: 100, episode: episode),
                                       now: base.addingTimeInterval(60))
            XCTAssertEqual(presenter.kinds, [.overQuota])
        }
    }

    /// A window of another width is another window, even near the same reset: the arrival's
    /// mark does not cover it.
    func testPreResetMarkDoesNotCoverAWindowOfAnotherWidth() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            try await store.writeSetting(key: NotificationGroup.windowReset.settingsKey, value: "true")
            let (engine, presenter) = makeEngine(store)
            await engine.resetAccount(tool: tool, account: accountB)
            await engine.establishBaseline(signal: nearReset(minutes: 12, now: base))

            let later = base.addingTimeInterval(120)
            await engine.evaluateCycle(
                change: nil, signal: nearReset(minutes: 12, now: later, width: 604_800), now: later)
            await engine.evaluateCycle(
                change: nil,
                signal: nearReset(minutes: 12, now: later.addingTimeInterval(60), width: 604_800),
                now: later.addingTimeInterval(60))
            XCTAssertEqual(presenter.kinds, [.windowResetPre])
        }
    }

    /// The reset tells the presenter which window ended, so a reset handled late leaves a
    /// notice of the next window alone.
    func testResetNamesTheWindowThatEnded() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let (engine, presenter) = makeEngine(store)
            await engine.resetAccount(tool: tool, account: accountA)
            let ended = base.addingTimeInterval(1_800)
            await engine.handleWindowReset(
                WindowReset(tool: tool, account: accountA, endedResetsAt: ended))
            XCTAssertEqual(presenter.endedWindows, [ended])
        }
    }

    /// A cycle that chose a notice for A and was suspended while the tool went to B sends
    /// nothing: no banner, and no row under either account.
    func testCycleSuspendedAcrossASwitchSendsNothing() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let (engine, presenter) = makeEngine(store)
            await engine.resetAccount(tool: tool, account: accountA)
            let accountB = self.accountB
            await engine.setBeforeDeliveryForTesting { [engine] in
                await engine.resetAccount(tool: tool, account: accountB)
            }
            let episode = BlockEpisode(tool: tool, limit: .primary, limitResetsAt: resetsAt)
            await engine.evaluateCycle(
                change: change(to: .overQuota, from: .healthy, util: 100, episode: episode),
                signal: signal(state: .overQuota, util: 100, episode: episode), now: base)

            XCTAssertEqual(presenter.kinds, [])
            let written = try await rows(store, "SELECT COUNT(*) FROM notification_events")
            XCTAssertEqual(written, 0)

            // Without a switch in between, the same cycle does send.
            await engine.setBeforeDeliveryForTesting(nil)
            await engine.resetAccount(tool: tool, account: accountA)
            await engine.evaluateCycle(
                change: change(to: .overQuota, from: .healthy, util: 100, episode: episode),
                signal: signal(state: .overQuota, util: 100, episode: episode), now: base)
            XCTAssertEqual(presenter.kinds, [.overQuota])
        }
    }

    /// A notice in flight while the account changes: what was decided for A is stored under A's
    /// keys and never under B's, and A's notice is not shown once B is live. B's own block
    /// still notifies.
    func testNoticeInFlightAcrossASwitchStaysAsAndIsNotShown() async throws {
        for tool in Tool.allCases {
            self.tool = tool
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let (engine, presenter) = makeEngine(store)
            await engine.resetAccount(tool: tool, account: accountA)
            let accountB = self.accountB
            await engine.setDuringFireForTesting { [engine] in
                await engine.resetAccount(tool: tool, account: accountB)
            }
            let episode = BlockEpisode(tool: tool, limit: .primary, limitResetsAt: resetsAt)
            await engine.evaluateCycle(
                change: change(to: .overQuota, from: .healthy, util: 100, episode: episode),
                signal: signal(state: .overQuota, util: 100, episode: episode), now: base)

            XCTAssertEqual(presenter.kinds, [], "A's notice is not shown under B")
            let episodeKey = BlockEpisode.settingsKey(for: tool)
            let underA = try await store.readSetting(
                key: AccountKey.settingsKey(episodeKey, account: accountA))
            let underB = try await store.readSetting(
                key: AccountKey.settingsKey(episodeKey, account: accountB))
            XCTAssertEqual(underA, episode.key, "the episode is A's")
            XCTAssertNil(underB, "nothing of A's is written under B's keys")

            await engine.setDuringFireForTesting(nil)
            await engine.evaluateCycle(
                change: change(to: .overQuota, from: .healthy, util: 100, episode: episode),
                signal: signal(state: .overQuota, util: 100, episode: episode), now: base)
            XCTAssertEqual(presenter.kinds, [.overQuota], "B's own block is told")
        }
    }
}
