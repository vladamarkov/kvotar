import XCTest
import GRDB
@testable import KvotarCore

/// One weekly from the fleet's stored history, hour by hour — the data is generated into
/// `WeeklyLadderReplayFixtures.swift` by `scripts/long_limit_replay.py --ladder-fixture`.
struct WeeklyLadderReplayWeek {
    /// The ladder's four rungs: event 10's two steps, then events 9 and 3.
    enum Rung: Equatable { case half, quarter, nearlySpent, spent }

    let name: String
    let tool: Tool
    let limit: BlockEpisode.Limit
    let resetsAt: Int
    let periodSeconds: Int
    /// The hour the replay script fires each rung, ascending.
    let expected: [(Rung, Int)]
    /// `(hour_start, used %)`, ascending.
    let hours: [(Int, Double)]

    /// `expected` under the shipped rule. The generated fixtures predate the 2026-12-08 rulings
    /// that a weekly is nearly spent only at 90 % used **and** a pace projecting past 100 % by
    /// the reset — the secondary and the seven-day primary alike — and the replay script (kept
    /// with the private corpus) still models the old lines: 90 % whatever the pace on a
    /// secondary, 85 % on a primary. Until it is regenerated, a week's nearly-spent hour is moved
    /// here to the first hour that passes both tests, and dropped where none does. The
    /// replay test does not trust this either: it runs the readings through the production
    /// classifier and engine and compares the two.
    ///
    /// It moved on two weeks: `testerClaude15Sep` read 91 % at 92 % of its week, on pace, and
    /// 94 % an hour later; `ownerCodex20Aug` peaked at 87 %, short of the red line, and keeps the
    /// quarter step alone.
    var shipped: [(Rung, Int)] {
        let hour = hours.first(where: { at, used in
            let elapsed = (Double(periodSeconds) - Double(resetsAt - at))
                / Double(periodSeconds) * 100
            return used >= 90 && used < 100 && (elapsed <= 0 || used > elapsed)
        })?.0
        let moved: [(Rung, Int)] = expected.compactMap { rung, at in
            guard rung == .nearlySpent else { return (rung, at) }
            return hour.map { (rung, $0) }
        }
        // A week the old lines never reached cannot reach the new one (90 % is past both), so
        // nothing is ever added here — and the replay test would catch it if it were.
        return moved
    }
}

private final class LadderPresenter: NotificationPresenter, @unchecked Sendable {
    private let lock = NSLock()
    private var _decisions: [NotificationDecision] = []
    func present(_ decision: NotificationDecision) async {
        lock.withLock { _decisions.append(decision) }
    }
    var decisions: [NotificationDecision] { lock.withLock { _decisions } }
    var kinds: [NotificationEventType] { decisions.map(\.eventType) }
    var steps: [String?] { decisions.filter { $0.eventType == .limitAheadOfPace }.map(\.copyVariant) }
}

/// STEP_232 — REV-106: every weekly warns on the way down, 50 → 25 → 10 → 0 % left — the
/// secondary weekly and a seven-day primary alike since the one weekly rule (owner ruling
/// 2026-12-08; the primary's third mark had been 15, where Bad timing turned its tab red).
///
/// The ladder is decided behind `WeeklyLadder.isEnabled` — off in STEP_232, **on since
/// STEP_233**. Every behavioural test here builds its engine with the switch stated rather
/// than inherited, and the last section runs the same inputs with it off and asserts that
/// nothing at all changes: that is what the revert would restore.
final class WeeklyLadderTests: XCTestCase {

    private var dbPath: String!
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let week = 7.0 * 86_400

    override func setUp() {
        super.setUp()
        dbPath = NSTemporaryDirectory().appending("kvotar-ladder-\(UUID().uuidString).db")
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbPath + suffix)
        }
        dbPath = nil
        super.tearDown()
    }

    // MARK: Builders

    private func makeEngine(_ store: SQLiteStore, ladder: Bool = true)
        -> (NotificationEngine, LadderPresenter) {
        let presenter = LadderPresenter()
        return (NotificationEngine(store: store, presenter: presenter,
                                   weeklyLadderEnabled: ladder), presenter)
    }

    /// A Claude-shaped account: a calm five-hour window over a weekly with no reported width.
    private func secondaryWeekly(tool: Tool = .claude, used: Double, elapsedFraction: Double,
                                 resetsAt: Date? = nil, now: Date? = nil,
                                 primaryUsed: Double = 20) -> QuotaSnapshot {
        let now = now ?? base
        return QuotaSnapshot(
            tool: tool, primaryUsedPct: primaryUsed,
            primaryResetsAt: now.addingTimeInterval(3600), primaryWindowSeconds: 18_000,
            secondaryUsedPct: used,
            secondaryResetsAt: resetsAt ?? now.addingTimeInterval(week * (1 - elapsedFraction)),
            rateLimitReached: false, extraUsage: .disabled)
    }

    /// The owner's shape: Codex Pro, one seven-day window and nothing else.
    private func primaryWeekly(used: Double, elapsedFraction: Double, resetsAt: Date? = nil,
                               now: Date? = nil) -> QuotaSnapshot {
        let now = now ?? base
        return QuotaSnapshot(
            tool: .codex, primaryUsedPct: used,
            primaryResetsAt: resetsAt ?? now.addingTimeInterval(week * (1 - elapsedFraction)),
            primaryWindowSeconds: QuotaSnapshot.weeklyPrimarySeconds,
            secondaryUsedPct: nil, secondaryResetsAt: nil,
            rateLimitReached: used >= 100, extraUsage: .disabled, planType: "pro")
    }

    /// What `PollCoordinator` builds from a fresh poll — the only thing that carries a weekly.
    private func signal(_ snapshot: QuotaSnapshot, state: AppState = .healthy,
                        now: Date? = nil) -> NotificationSignal {
        let now = now ?? base
        return NotificationSignal(
            tool: snapshot.tool, state: state, utilizationPct: snapshot.primaryUsedPct,
            runwayMinutes: nil, resetsAt: snapshot.primaryResetsAt,
            primaryWindowSeconds: snapshot.primaryWindowSeconds,
            isLowAllowanceShape: snapshot.isLowAllowanceShape,
            blockEpisode: snapshot.blockEpisode,
            longLimit: snapshot.longLimit(now: now),
            weekly: snapshot.weeklyAssessment(now: now), now: now)
    }

    private func change(_ snapshot: QuotaSnapshot, from: AppState, to: AppState,
                        runway: Double? = nil, now: Date? = nil) -> StateChange {
        StateChange(tool: snapshot.tool, previous: from, new: to,
                    utilizationPct: snapshot.primaryUsedPct, runwayMinutes: runway,
                    resetsAt: snapshot.primaryResetsAt,
                    primaryWindowSeconds: snapshot.primaryWindowSeconds,
                    isLowAllowanceShape: snapshot.isLowAllowanceShape,
                    blockEpisode: snapshot.blockEpisode,
                    longLimit: snapshot.rankedLongLimit(now: now ?? base))
    }

    /// One fresh poll with no state change.
    private func poll(_ engine: NotificationEngine, _ snapshot: QuotaSnapshot,
                      state: AppState = .healthy, now: Date? = nil) async {
        await engine.evaluateCycle(change: nil, signal: signal(snapshot, state: state, now: now),
                                   now: now ?? base)
    }

    private func ladderKey(_ store: SQLiteStore, _ tool: Tool,
                           _ limit: BlockEpisode.Limit) async throws -> String? {
        try await store.readSetting(key: WeeklyLadder.settingsKey(tool: tool, limit: limit))
    }

    // MARK: Which window is the weekly (REV-106 §2.3)

    func testTheSecondaryIsTheWeeklyExactlyAsTheLongLimitAssessesIt() {
        let snapshot = secondaryWeekly(used: 60, elapsedFraction: 0.4)
        XCTAssertEqual(snapshot.weeklyAssessment(now: base),
                       snapshot.longLimit(.secondary, now: base))
        XCTAssertEqual(snapshot.weeklyAssessment(now: base)?.tier, .aheadOfPace)
    }

    func testASevenDayPrimaryIsTheWeekly() throws {
        let weekly = try XCTUnwrap(primaryWeekly(used: 50, elapsedFraction: 0.42)
            .weeklyAssessment(now: base))
        XCTAssertEqual(weekly.limit, .primary)
        XCTAssertEqual(weekly.tier, .aheadOfPace)
        XCTAssertEqual(weekly.elapsedPct, 42, accuracy: 0.001)
        XCTAssertEqual(weekly.periodSeconds, 7 * 86_400)
    }

    /// The strip, the reminder and every row read these three, and none of them may start
    /// seeing the primary: on a weekly-only plan the weekly is the hero. The state reads it
    /// through `rankedLongLimit`, which is the one place the primary joins the long limits.
    func testTheLongLimitReadersStillExcludeThePrimary() {
        let snapshot = primaryWeekly(used: 95, elapsedFraction: 0.42)
        XCTAssertEqual(snapshot.longLimitAssessments(now: base), [])
        XCTAssertEqual(snapshot.longLimitsRanked(now: base), [])
        XCTAssertNil(snapshot.longLimit(now: base))
        XCTAssertEqual(snapshot.rankedLongLimit(now: base)?.limit, .primary)
        XCTAssertEqual(snapshot.rankedLongLimit(now: base)?.tier, .nearlySpent)
    }

    func testOutOfScopeStaysOut() {
        // A monthly limit and no weekly at all.
        let monthly = QuotaSnapshot(
            tool: .claude, primaryUsedPct: nil, primaryResetsAt: nil,
            secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: false,
            monthlyLimit: MonthlyLimit(limitAmount: 100, usedAmount: 80, remainingPercent: 20,
                                       resetsAt: base.addingTimeInterval(20 * 86_400)))
        XCTAssertNil(monthly.weeklyAssessment(now: base))

        // The 30-day low-allowance primary (REV-59): only Over quota fires there.
        let thirtyDay = QuotaSnapshot(
            tool: .codex, primaryUsedPct: 80,
            primaryResetsAt: base.addingTimeInterval(20 * 86_400),
            primaryWindowSeconds: 30 * 86_400,
            secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: false,
            extraUsage: .disabled, planType: "go")
        XCTAssertNil(thirtyDay.weeklyAssessment(now: base))
        // …and a seven-day window on a low-allowance plan name is out by the same gate.
        let sevenDayGo = QuotaSnapshot(
            tool: .codex, primaryUsedPct: 80,
            primaryResetsAt: base.addingTimeInterval(4 * 86_400),
            primaryWindowSeconds: 7 * 86_400,
            secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: false,
            extraUsage: .disabled, planType: "go")
        XCTAssertNil(sevenDayGo.weeklyAssessment(now: base))

        // An unanchored weekly: no reset, so no pace and no instance.
        let unanchored = QuotaSnapshot(
            tool: .codex, primaryUsedPct: 0, primaryResetsAt: nil,
            primaryWindowSeconds: 7 * 86_400,
            secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: false,
            extraUsage: .disabled, planType: "pro")
        XCTAssertNil(unanchored.weeklyAssessment(now: base))

        // A per-model weekly allowance stops a model, not the account.
        let modelOnly = QuotaSnapshot(
            tool: .claude, primaryUsedPct: 20, primaryResetsAt: base.addingTimeInterval(3600),
            primaryWindowSeconds: 18_000, secondaryUsedPct: nil, secondaryResetsAt: nil,
            rateLimitReached: false,
            additionalRateLimits: [AdditionalRateLimit(
                id: nil, name: "Fable", usedPercent: 80,
                resetsAt: base.addingTimeInterval(4 * 86_400))])
        XCTAssertNil(modelOnly.weeklyAssessment(now: base))

        // A five-hour primary with no secondary is not a weekly either.
        let fiveHourOnly = QuotaSnapshot(
            tool: .codex, primaryUsedPct: 80, primaryResetsAt: base.addingTimeInterval(3600),
            primaryWindowSeconds: 18_000, secondaryUsedPct: nil, secondaryResetsAt: nil,
            rateLimitReached: false)
        XCTAssertNil(fiveHourOnly.weeklyAssessment(now: base))
    }

    // MARK: The step (REV-106 §2.1)

    func testTheStepIsHalfBelowTheSecondMarkAndQuarterFromIt() throws {
        func step(used: Double, elapsed: Double) -> WeeklyLadder.Step? {
            secondaryWeekly(used: used, elapsedFraction: elapsed)
                .weeklyAssessment(now: base).flatMap(WeeklyLadder.step(for:))
        }
        XCTAssertEqual(step(used: 50, elapsed: 0.42), .half)
        XCTAssertEqual(step(used: 74.9, elapsed: 0.42), .half)
        XCTAssertEqual(step(used: 75, elapsed: 0.42), .quarter)
        XCTAssertEqual(step(used: 89.9, elapsed: 0.42), .quarter)
        XCTAssertNil(step(used: 90, elapsed: 0.42), "the red line is event 9's, not a step")
        XCTAssertNil(step(used: 49, elapsed: 0.2), "under the floor")
        XCTAssertEqual(StateEngine.weeklySecondNoticePct, 75)
    }

    /// One weekly rule (owner ruling 2026-12-08): a seven-day primary is tiered exactly like
    /// the secondary weekly — amber past 50 % used and a 110 % projection, red at 90 % used with
    /// a pace past 100 %, spent at 100 %. The 85 % line it used to turn red at is gone.
    func testASevenDayPrimaryIsTieredExactlyLikeTheSecondaryWeekly() throws {
        XCTAssertEqual(StateEngine.longLimitNearlySpentPct, 90)
        func primary(_ used: Double, elapsed: Double = 0.42) -> LongLimitAssessment? {
            primaryWeekly(used: used, elapsedFraction: elapsed).weeklyAssessment(now: base)
        }
        func secondary(_ used: Double, elapsed: Double = 0.42) -> LongLimitAssessment? {
            secondaryWeekly(used: used, elapsedFraction: elapsed).weeklyAssessment(now: base)
        }
        // 85 % used with 39 hours left: projection 110.70 % — amber, not red.
        let thirtyNineHoursLeft = 1 - 39.0 * 3600 / week
        XCTAssertEqual(primary(85, elapsed: thirtyNineHoursLeft)?.tier, .aheadOfPace)
        XCTAssertEqual(primary(85, elapsed: thirtyNineHoursLeft).flatMap(WeeklyLadder.step(for:)),
                       .quarter)
        XCTAssertEqual(primary(89.9)?.tier, .aheadOfPace)
        XCTAssertEqual(primary(89.9).flatMap(WeeklyLadder.step(for:)), .quarter)
        // 91 % with four days left: red. With three hours left: calm.
        XCTAssertEqual(primary(91, elapsed: 3.0 / 7)?.tier, .nearlySpent)
        XCTAssertNil(primary(91, elapsed: 3.0 / 7).flatMap(WeeklyLadder.step(for:)),
                     "the red line is event 9's")
        XCTAssertEqual(primary(91, elapsed: 1 - 3.0 / 168)?.tier, .onPace)
        XCTAssertEqual(primary(100)?.tier, .spent)
        // The same readings give the same tier in either slot.
        for (used, elapsed) in [(85.0, thirtyNineHoursLeft), (91, 3.0 / 7), (91, 1 - 3.0 / 168),
                                (55, 0.4), (49, 0.2), (100, 0.5)] {
            XCTAssertEqual(primary(used, elapsed: elapsed)?.tier,
                           secondary(used, elapsed: elapsed)?.tier, "\(used)% at \(elapsed)")
        }
    }

    /// The tester's 15 Sep week between 80 % and the red line: back on pace, so nothing.
    func testOnPaceAtSeventyFiveSendsNothing() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store)
        await poll(engine, secondaryWeekly(used: 75, elapsedFraction: 0.70))
        await poll(engine, secondaryWeekly(used: 80, elapsedFraction: 0.75))
        XCTAssertEqual(presenter.kinds, [])
        let stored = try await ladderKey(store, .claude, .secondary)
        XCTAssertNil(stored)
    }

    // MARK: Priority, group, key shape

    func testEventTenSitsBelowBadTimingAndAboveFastBurnInTheAtRiskGroup() {
        XCTAssertGreaterThan(NotificationEventType.limitAheadOfPace.arbitrationPriority,
                             NotificationEventType.badTiming.arbitrationPriority)
        XCTAssertLessThan(NotificationEventType.limitAheadOfPace.arbitrationPriority,
                          NotificationEventType.fastBurnSpike.arbitrationPriority)
        XCTAssertEqual(NotificationEventType.limitAheadOfPace.group, .atRisk)
        XCTAssertTrue(NotificationGroup.atRisk.events.contains(.limitAheadOfPace))
        XCTAssertEqual(NotificationEventType.limitAheadOfPace.rawValue, "limit_ahead_of_pace")
    }

    func testTheKeyIsTheInstanceAndTheLowestStep() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store)
        let snapshot = secondaryWeekly(used: 55, elapsedFraction: 0.40)
        await poll(engine, snapshot)

        XCTAssertEqual(presenter.steps, ["half"])
        XCTAssertEqual(presenter.decisions.first?.longLimit,
                       snapshot.weeklyAssessment(now: base))
        let reset = Int(snapshot.secondaryResetsAt!.timeIntervalSince1970)
        let stored = try await ladderKey(store, .claude, .secondary)
        XCTAssertEqual(stored, "\(reset)|half")
    }

    func testEventTenFollowsTheAtRiskSwitch() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await store.writeSetting(key: NotificationGroup.atRisk.settingsKey, value: "false")
        let (engine, presenter) = makeEngine(store)
        await poll(engine, secondaryWeekly(used: 55, elapsedFraction: 0.40))
        XCTAssertEqual(presenter.kinds, [])
        let stored = try await ladderKey(store, .claude, .secondary)
        XCTAssertNil(stored, "a dropped group consumes nothing — re-enabling starts clean")
    }

    // MARK: Never overtaken (REV-106 §2.2)

    func testADeeperStepFollowsAndAShallowerOneNeverDoes() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store)
        let reset = base.addingTimeInterval(week * 0.6)
        await poll(engine, secondaryWeekly(used: 55, elapsedFraction: 0.40, resetsAt: reset))
        await poll(engine, secondaryWeekly(used: 78, elapsedFraction: 0.40, resetsAt: reset))
        XCTAssertEqual(presenter.steps, ["half", "quarter"])
        // The reading falls back under the second mark, still off pace: nothing to catch up.
        await poll(engine, secondaryWeekly(used: 60, elapsedFraction: 0.40, resetsAt: reset))
        XCTAssertEqual(presenter.steps, ["half", "quarter"])
    }

    /// A first reading at 23 % left sends the quarter step alone.
    func testAFirstReadingPastTheSecondMarkSendsOnlyThatStep() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store)
        let reset = base.addingTimeInterval(week * 0.6)
        await poll(engine, secondaryWeekly(used: 77, elapsedFraction: 0.40, resetsAt: reset))
        await poll(engine, secondaryWeekly(used: 60, elapsedFraction: 0.40, resetsAt: reset))
        XCTAssertEqual(presenter.steps, ["quarter"])
    }

    /// First reading at 92 %: nearly spent alone — and neither early step can follow it, on
    /// the persisted key (a relaunch) as well as in the process that saw it.
    func testAFirstReadingAtNinetyTwoSendsNearlySpentAlone() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store)
        let reset = base.addingTimeInterval(week * 0.5)
        let red = secondaryWeekly(used: 92, elapsedFraction: 0.5, resetsAt: reset)
        await engine.evaluateCycle(
            change: change(red, from: .idleFallback, to: .limitNearlySpent),
            signal: signal(red, state: .limitNearlySpent), now: base)
        XCTAssertEqual(presenter.kinds, [.limitNearlySpent])

        // The provider lowers the reading inside the same week, still off pace.
        let lowered = secondaryWeekly(used: 80, elapsedFraction: 0.5, resetsAt: reset)
        await poll(engine, lowered)
        let (relaunched, relaunchedPresenter) = makeEngine(store)
        await poll(relaunched, lowered)
        XCTAssertEqual(presenter.kinds, [.limitNearlySpent])
        XCTAssertEqual(relaunchedPresenter.kinds, [])
    }

    /// The red line reached but not announced (the group was off) still closes the early steps
    /// for the process that saw it.
    func testTheRedLineReachedUnannouncedStillClosesTheEarlySteps() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await store.writeSetting(key: NotificationGroup.atRisk.settingsKey, value: "false")
        let (engine, presenter) = makeEngine(store)
        let reset = base.addingTimeInterval(week * 0.5)
        await poll(engine, secondaryWeekly(used: 92, elapsedFraction: 0.5, resetsAt: reset),
                   state: .limitNearlySpent)
        try await store.writeSetting(key: NotificationGroup.atRisk.settingsKey, value: "true")
        await poll(engine, secondaryWeekly(used: 80, elapsedFraction: 0.5, resetsAt: reset))
        XCTAssertEqual(presenter.kinds, [])
    }

    // MARK: No repeat (REV-106 §2.2)

    func testARelaunchInsideASentStepSendsNothing() async throws {
        let store = try SQLiteStore(path: dbPath)
        let snapshot = secondaryWeekly(used: 55, elapsedFraction: 0.40)
        let (first, firstPresenter) = makeEngine(store)
        await poll(first, snapshot)
        XCTAssertEqual(firstPresenter.steps, ["half"])

        let (second, secondPresenter) = makeEngine(store)
        await poll(second, snapshot)
        XCTAssertEqual(secondPresenter.kinds, [])
    }

    func testAOneSecondResetWobbleIsTheSameWeek() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store)
        let reset = base.addingTimeInterval(week * 0.6)
        await poll(engine, secondaryWeekly(used: 55, elapsedFraction: 0.40, resetsAt: reset))
        await poll(engine, secondaryWeekly(used: 56, elapsedFraction: 0.40,
                                           resetsAt: reset.addingTimeInterval(1)))
        XCTAssertEqual(presenter.steps, ["half"])
    }

    func testPaceRecoveringAndSlippingAgainSendsNothingNew() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store)
        let reset = base.addingTimeInterval(week * 0.6)
        await poll(engine, secondaryWeekly(used: 55, elapsedFraction: 0.40, resetsAt: reset))
        // A day and a half on: 56 % used at 61 % of the week is on pace.
        let later = base.addingTimeInterval(week * 0.21)
        await poll(engine, secondaryWeekly(used: 56, elapsedFraction: 0, resetsAt: reset,
                                           now: later), now: later)
        // …and off pace again before the second mark.
        let slipped = base.addingTimeInterval(week * 0.22)
        await poll(engine, secondaryWeekly(used: 72, elapsedFraction: 0, resetsAt: reset,
                                           now: slipped), now: slipped)
        XCTAssertEqual(presenter.steps, ["half"])
    }

    /// A five-hour reset under the weekly changes `window_start` and nothing about the week.
    func testAFiveHourResetUnderTheWeeklySendsNothingNew() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store)
        let reset = base.addingTimeInterval(week * 0.6)
        await poll(engine, secondaryWeekly(used: 55, elapsedFraction: 0.40, resetsAt: reset))
        let afterRollover = base.addingTimeInterval(5 * 3600)
        await poll(engine, secondaryWeekly(used: 56, elapsedFraction: 0, resetsAt: reset,
                                           now: afterRollover, primaryUsed: 2),
                   now: afterRollover)
        XCTAssertEqual(presenter.steps, ["half"])
    }

    /// A restored reading, a staleness evaluation and a JSONL delta all arrive with no signal —
    /// and only a signal carries a weekly.
    func testACycleWithoutAPollSignalNeverSendsAStep() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store)
        let snapshot = secondaryWeekly(used: 55, elapsedFraction: 0.40)
        await engine.evaluateCycle(
            change: change(snapshot, from: .healthy, to: .limitAheadOfPace),
            signal: nil, now: base)
        await engine.evaluateCycle(change: nil, signal: nil, now: base)
        XCTAssertEqual(presenter.kinds, [])
        let stored = try await ladderKey(store, .claude, .secondary)
        XCTAssertNil(stored)
    }

    // MARK: Re-arm (REV-106 §2.2)

    func testANewInstanceStartsTheLadderAgain() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store)
        let reset = base.addingTimeInterval(week * 0.6)
        await poll(engine, secondaryWeekly(used: 78, elapsedFraction: 0.40, resetsAt: reset))

        // The week resets; the old row is retired on the first poll past its reset.
        let nextWeek = reset.addingTimeInterval(3600)
        await poll(engine, secondaryWeekly(used: 1, elapsedFraction: 0, resetsAt:
                                            reset.addingTimeInterval(week), now: nextWeek),
                   now: nextWeek)
        let retired = try await ladderKey(store, .claude, .secondary)
        XCTAssertNil(retired, "a row about a week that has reset is retired")

        let midWeek = reset.addingTimeInterval(week * 0.4)
        await poll(engine, secondaryWeekly(used: 55, elapsedFraction: 0, resetsAt:
                                            reset.addingTimeInterval(week), now: midWeek),
                   now: midWeek)
        XCTAssertEqual(presenter.steps, ["quarter", "half"])
    }

    /// The provider ends the week early: a different anchor appears before the old one's reset
    /// (17 of the 23 Codex weeklies in the corpus ended this way).
    func testAnEarlyResetRearmsTheLadder() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store)
        let reset = base.addingTimeInterval(week * 0.6)
        await poll(engine, secondaryWeekly(tool: .codex, used: 78, elapsedFraction: 0.40,
                                           resetsAt: reset))
        // Two days later, three days before the old reset, a new week is half spent already.
        let later = base.addingTimeInterval(2 * 86_400)
        let newReset = later.addingTimeInterval(week * 0.7)
        await poll(engine, secondaryWeekly(tool: .codex, used: 52, elapsedFraction: 0,
                                           resetsAt: newReset, now: later), now: later)
        XCTAssertEqual(presenter.steps, ["quarter", "half"])
        let stored = try await ladderKey(store, .codex, .secondary)
        XCTAssertEqual(stored, "\(Int(newReset.timeIntervalSince1970))|half")
    }

    // MARK: Arbitration (REV-106 §2.2, §2.7)

    /// A step that loses to a higher-priority event writes nothing and goes on the next poll.
    func testAStepThatLosesArbitrationIsSentOnTheNextPollAndNotBefore() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store)
        let snapshot = secondaryWeekly(used: 55, elapsedFraction: 0.40, primaryUsed: 92)
        await engine.evaluateCycle(
            change: change(snapshot, from: .healthy, to: .atRisk, runway: 12),
            signal: signal(snapshot, state: .atRisk), now: base)
        XCTAssertEqual(presenter.kinds, [.atRisk])
        let afterLoss = try await ladderKey(store, .claude, .secondary)
        XCTAssertNil(afterLoss, "the loser wrote nothing")

        // The five-hour window is still At risk — the ladder reads the assessment, not the rank.
        let next = base.addingTimeInterval(120)
        await poll(engine, secondaryWeekly(used: 55, elapsedFraction: 0.40,
                                           resetsAt: snapshot.secondaryResetsAt, now: next,
                                           primaryUsed: 92),
                   state: .atRisk, now: next)
        XCTAssertEqual(presenter.kinds, [.atRisk, .limitAheadOfPace])
    }

    /// At risk is untouched on a seven-day primary: state, notification, priority.
    func testAtRiskStillFiresOnASevenDayPrimary() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store)
        let snapshot = primaryWeekly(used: 80, elapsedFraction: 0.5)
        await engine.evaluateCycle(
            change: change(snapshot, from: .healthy, to: .atRisk, runway: 12),
            signal: signal(snapshot, state: .atRisk), now: base)
        XCTAssertEqual(presenter.kinds, [.atRisk])
    }

    // MARK: A seven-day primary (REV-106 §2.4)

    /// Bad timing is not a state on a seven-day primary (owner ruling 2026-12-08), whatever the
    /// pace: the classifier gives the weekly tier instead, and so event 2 has nothing to ride on.
    func testBadTimingIsNotAStateOnASevenDayPrimary() {
        // 86 % at 80 % of the week: on pace, so calm. 86 % at 60 %: amber. 92 % at 60 %: red.
        XCTAssertEqual(classified(primaryWeekly(used: 86, elapsedFraction: 0.80), at: base), .healthy)
        XCTAssertEqual(classified(primaryWeekly(used: 86, elapsedFraction: 0.60), at: base),
                       .limitAheadOfPace)
        XCTAssertEqual(classified(primaryWeekly(used: 92, elapsedFraction: 0.60), at: base),
                       .limitNearlySpent)
        // The same 86 % on a five-hour primary three hours from its reset is still Bad timing.
        let fiveHour = QuotaSnapshot(
            tool: .codex, primaryUsedPct: 86, primaryResetsAt: base.addingTimeInterval(3 * 3600),
            primaryWindowSeconds: 18_000, secondaryUsedPct: 30,
            secondaryResetsAt: base.addingTimeInterval(week / 2), secondaryWindowSeconds: Int(week),
            rateLimitReached: false, extraUsage: .disabled)
        XCTAssertEqual(classified(fiveHour, at: base), .badTiming)
    }

    /// Event 9 on a seven-day primary has **one owner**, the ladder: a rank-5b transition that
    /// arrives without a poll signal (a local evaluation before the next poll) sends nothing,
    /// and the next fresh poll sends it once.
    func testNearlySpentOnASevenDayPrimaryWaitsForAFreshPoll() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store)
        let snapshot = primaryWeekly(used: 92, elapsedFraction: 0.60)
        await engine.evaluateCycle(
            change: change(snapshot, from: .healthy, to: .limitNearlySpent), signal: nil, now: base)
        XCTAssertEqual(presenter.kinds, [])
        // The poll that carries the same transition: the transition path declines, the ladder
        // sends — exactly one notice.
        await engine.evaluateCycle(
            change: change(snapshot, from: .healthy, to: .limitNearlySpent),
            signal: signal(snapshot, state: .limitNearlySpent), now: base)
        XCTAssertEqual(presenter.kinds, [.limitNearlySpent])
        XCTAssertEqual(presenter.decisions.first?.longLimit?.limit, .primary)
        await poll(engine, snapshot, state: .limitNearlySpent, now: base.addingTimeInterval(120))
        XCTAssertEqual(presenter.kinds, [.limitNearlySpent])
    }

    /// At risk wins a poll the red week also qualifies on; event 9 follows on a later poll while
    /// the week still qualifies, exactly once.
    func testNearlySpentOnASevenDayPrimaryFollowsALostArbitrationOnce() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store)
        let snapshot = primaryWeekly(used: 92, elapsedFraction: 0.60)
        await engine.evaluateCycle(
            change: change(snapshot, from: .healthy, to: .atRisk, runway: 12),
            signal: signal(snapshot, state: .atRisk), now: base)
        XCTAssertEqual(presenter.kinds, [.atRisk])
        let later = base.addingTimeInterval(120)
        let still = primaryWeekly(used: 93, elapsedFraction: 0.60, now: later)
        await engine.evaluateCycle(
            change: change(still, from: .atRisk, to: .limitNearlySpent, now: later),
            signal: signal(still, state: .limitNearlySpent, now: later), now: later)
        await poll(engine, still, state: .limitNearlySpent, now: later.addingTimeInterval(120))
        XCTAssertEqual(presenter.kinds, [.atRisk, .limitNearlySpent])
    }

    /// An upgrade: a week already announced at the old 85 % line (its key stored, account
    /// scoped, before this build) is not announced again at the new red line in the same week.
    func testAWeekAnnouncedAtTheOldLineIsNotAnnouncedAgain() async throws {
        let reset = base.addingTimeInterval(week * 0.4)
        do {
            let store = try SQLiteStore(path: dbPath)
            try await store.writeSetting(
                key: LongLimitAssessment.nearlySpentSettingsKey(tool: .codex, limit: .primary),
                value: String(Int(reset.timeIntervalSince1970)))
        }
        let reopened = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(reopened)
        await poll(engine, primaryWeekly(used: 92, elapsedFraction: 0, resetsAt: reset),
                   state: .limitNearlySpent)
        XCTAssertEqual(presenter.kinds, [])
        // The next week is its own instance.
        let nextWeek = reset.addingTimeInterval(week * 0.6)
        await poll(engine, primaryWeekly(used: 92, elapsedFraction: 0,
                                         resetsAt: reset.addingTimeInterval(week), now: nextWeek),
                   state: .limitNearlySpent, now: nextWeek)
        XCTAssertEqual(presenter.kinds, [.limitNearlySpent])
    }

    /// A red seven-day primary arms the reset-soon notice, as Bad timing did there.
    func testARedSevenDayPrimaryArmsTheResetSoonNotice() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await store.writeSetting(key: NotificationGroup.windowReset.settingsKey, value: "true")
        let (engine, presenter) = makeEngine(store)
        let reset = base.addingTimeInterval(4 * 86_400)
        await poll(engine, primaryWeekly(used: 92, elapsedFraction: 0, resetsAt: reset),
                   state: .limitNearlySpent)
        XCTAssertEqual(presenter.kinds, [.limitNearlySpent])
        let soon = reset.addingTimeInterval(-15 * 60)
        await poll(engine, primaryWeekly(used: 99, elapsedFraction: 0, resetsAt: reset, now: soon),
                   state: .healthy, now: soon)
        XCTAssertEqual(presenter.kinds, [.limitNearlySpent, .windowResetPre])
    }

    /// A seven-day primary that was only amber does not arm it.
    func testAnAmberSevenDayPrimaryDoesNotArmTheResetSoonNotice() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await store.writeSetting(key: NotificationGroup.windowReset.settingsKey, value: "true")
        let (engine, presenter) = makeEngine(store)
        let reset = base.addingTimeInterval(4 * 86_400)
        await poll(engine, primaryWeekly(used: 60, elapsedFraction: 0, resetsAt: reset),
                   state: .limitAheadOfPace)
        let soon = reset.addingTimeInterval(-15 * 60)
        await poll(engine, primaryWeekly(used: 99, elapsedFraction: 0, resetsAt: reset, now: soon),
                   state: .healthy, now: soon)
        XCTAssertFalse(presenter.kinds.contains(.windowResetPre))
    }

    func testBadTimingStillFiresOnAFiveHourPrimary() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store)
        let snapshot = secondaryWeekly(used: 30, elapsedFraction: 0.5, primaryUsed: 88)
        await engine.evaluateCycle(
            change: change(snapshot, from: .healthy, to: .badTiming),
            signal: signal(snapshot, state: .badTiming), now: base)
        XCTAssertEqual(presenter.kinds, [.badTiming])
    }

    /// Event 9 on a seven-day primary: decided on the signal path, once per instance, under
    /// the `nearly_spent.*` family with the primary as the limit.
    func testNearlySpentOnASevenDayPrimaryFiresOncePerInstance() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store)
        let reset = base.addingTimeInterval(week * 0.2)
        // Under the line nothing is sent (on pace at 80 % of the week, so no early step either).
        await poll(engine, primaryWeekly(used: 84, elapsedFraction: 0, resetsAt: reset))
        XCTAssertEqual(presenter.kinds, [])
        // At it — 90 % used and ahead of the calendar — the notice goes once, and 94 % adds
        // nothing.
        let snapshot = primaryWeekly(used: 91, elapsedFraction: 0, resetsAt: reset)
        await poll(engine, snapshot, state: .limitNearlySpent)
        await poll(engine, snapshot, state: .limitNearlySpent)
        await poll(engine, primaryWeekly(used: 94, elapsedFraction: 0, resetsAt: reset),
                   state: .limitNearlySpent)
        XCTAssertEqual(presenter.kinds, [.limitNearlySpent])
        XCTAssertEqual(presenter.decisions.first?.longLimit?.limit, .primary)
        let stored = try await store.readSetting(
            key: LongLimitAssessment.nearlySpentSettingsKey(tool: .codex, limit: .primary))
        XCTAssertEqual(stored, String(Int(reset.timeIntervalSince1970)))

        let (relaunched, relaunchedPresenter) = makeEngine(store)
        await poll(relaunched, snapshot, state: .limitNearlySpent)
        XCTAssertEqual(relaunchedPresenter.kinds, [])

        // The next week is its own instance.
        let nextWeek = reset.addingTimeInterval(week * 0.8)
        await poll(engine, primaryWeekly(used: 93, elapsedFraction: 0,
                                         resetsAt: reset.addingTimeInterval(week), now: nextWeek),
                   state: .limitNearlySpent, now: nextWeek)
        XCTAssertEqual(presenter.kinds, [.limitNearlySpent, .limitNearlySpent])
    }

    // MARK: The weekly's red line reads the pace (owner ruling 2026-12-08)

    /// The state the real classifier gives a poll of `snapshot` under a calm forecast — fresh
    /// unless `isStale` says the reading has aged.
    private func classified(_ snapshot: QuotaSnapshot, at now: Date,
                            isStale: Bool = false) -> AppState {
        StateEngine.classify(
            StateInputs(tool: snapshot.tool, snapshot: snapshot, health: .healthy,
                        forecast: Forecast(tool: snapshot.tool, tier: .fullRunway,
                                           runwayMinutes: 600, burnRatePerMin: 0.05,
                                           isEstimate: false, pollCount: 10),
                        trigger: .poll, now: now),
            isStale: isStale)
    }

    /// One poll through the classifier and the engine, carrying the transition.
    private func classifiedPoll(_ engine: NotificationEngine, _ snapshot: QuotaSnapshot,
                                at now: Date, previous: inout AppState,
                                isStale: Bool = false) async {
        let current = classified(snapshot, at: now, isStale: isStale)
        await engine.evaluateCycle(
            change: current == previous ? nil
                : change(snapshot, from: previous, to: current, now: now),
            signal: signal(snapshot, state: current, now: now), now: now)
        previous = current
    }

    private func weeklyReading(_ tool: Tool, used: Double, reset: Date, at now: Date)
        -> QuotaSnapshot {
        QuotaSnapshot(tool: tool, primaryUsedPct: 20,
                      primaryResetsAt: now.addingTimeInterval(3600), primaryWindowSeconds: 18_000,
                      secondaryUsedPct: used, secondaryResetsAt: reset,
                      secondaryWindowSeconds: tool == .codex ? Int(week) : nil,
                      rateLimitReached: false, extraUsage: .disabled)
    }

    /// 9 % left with four days to go: red, and *Limit nearly spent* once. The week then catches
    /// up with its usage (9 % left, three hours to go: calm, at unchanged utilization) and runs
    /// ahead again before the same reset — red again, and no second notification.
    func testNearlySpentOnceThroughRecoveryAndReEntryInOneWeek() async throws {
        for tool in Tool.allCases {
            let path = dbPath + "-pace-" + tool.rawValue
            defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }
            let (engine, presenter) = makeEngine(try SQLiteStore(path: path))
            let reset = base.addingTimeInterval(4 * 86_400)
            var previous = AppState.healthy
            let readings: [(Double, Date, AppState)] = [
                (91, base, .limitNearlySpent),
                (91, reset.addingTimeInterval(-3 * 3600), .healthy),
                (99, reset.addingTimeInterval(-2 * 3600), .limitNearlySpent),
            ]
            for (used, at, expected) in readings {
                let snapshot = weeklyReading(tool, used: used, reset: reset, at: at)
                XCTAssertEqual(classified(snapshot, at: at), expected, "\(tool) \(used)% at \(at)")
                await classifiedPoll(engine, snapshot, at: at, previous: &previous)
            }
            XCTAssertEqual(presenter.kinds.filter { $0 == .limitNearlySpent }.count, 1, "\(tool)")
        }
    }

    /// **No second alert going stale and back.** A red
    /// weekly notifies once; the reading then ages through a gap and comes back fresh, still red
    /// on its pace, in the same week — and nothing more is sent.
    func testAStaleGapAndAFreshReturnSendNoSecondAlert() async throws {
        for tool in Tool.allCases {
            let path = dbPath + "-stale-" + tool.rawValue
            defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }
            let (engine, presenter) = makeEngine(try SQLiteStore(path: path))
            let reset = base.addingTimeInterval(4 * 86_400)
            var previous = AppState.healthy
            await classifiedPoll(engine, weeklyReading(tool, used: 91, reset: reset, at: base),
                                 at: base, previous: &previous)
            XCTAssertEqual(previous, .limitNearlySpent, "\(tool)")
            let gap = base.addingTimeInterval(40 * 60)
            await classifiedPoll(engine, weeklyReading(tool, used: 91, reset: reset, at: base),
                                 at: gap, previous: &previous, isStale: true)
            let back = base.addingTimeInterval(80 * 60)
            await classifiedPoll(engine, weeklyReading(tool, used: 92, reset: reset, at: back),
                                 at: back, previous: &previous)
            XCTAssertEqual(previous, .limitNearlySpent, "\(tool)")
            XCTAssertEqual(presenter.kinds.filter { $0 == .limitNearlySpent }.count, 1, "\(tool)")
        }
    }

    /// 9 % left with three hours to go is not nearly spent: nothing is sent, on either tool.
    func testNineLeftWithThreeHoursToGoSendsNothing() async throws {
        for tool in Tool.allCases {
            let path = dbPath + "-calm-" + tool.rawValue
            defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }
            let (engine, presenter) = makeEngine(try SQLiteStore(path: path))
            let reset = base.addingTimeInterval(3 * 3600)
            var previous = AppState.healthy
            await classifiedPoll(engine, weeklyReading(tool, used: 91, reset: reset, at: base),
                                 at: base, previous: &previous)
            await classifiedPoll(engine, weeklyReading(tool, used: 91, reset: reset,
                                                       at: base.addingTimeInterval(120)),
                                 at: base.addingTimeInterval(120), previous: &previous)
            XCTAssertEqual(previous, .healthy, "\(tool)")
            XCTAssertEqual(presenter.kinds, [], "\(tool)")
        }
    }

    /// A weekly calm on the account's arrival (on pace at 91 %) that later runs past its pace is
    /// news: the arrival baseline counted only what the arrival showed.
    func testAWeeklyCalmOnArrivalThatQualifiesLaterNotifies() async throws {
        for tool in Tool.allCases {
            let path = dbPath + "-arrival-" + tool.rawValue
            defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }
            let (engine, presenter) = makeEngine(try SQLiteStore(path: path))
            let reset = base.addingTimeInterval(4 * 3600)
            let arrival = weeklyReading(tool, used: 91, reset: reset, at: base)
            var previous = classified(arrival, at: base)
            XCTAssertEqual(previous, .healthy)
            await engine.resetAccount(tool: tool, account: nil)
            await engine.establishBaseline(signal: signal(arrival, state: previous, now: base))
            let later = base.addingTimeInterval(3600)
            await classifiedPoll(engine, weeklyReading(tool, used: 99, reset: reset, at: later),
                                 at: later, previous: &previous)
            XCTAssertEqual(previous, .limitNearlySpent)
            XCTAssertEqual(presenter.kinds.filter { $0 == .limitNearlySpent }.count, 1, "\(tool)")
        }
    }

    // MARK: The replayed weeks (REV-106 §4.3, §4.5)

    /// A week's reading at one of its recorded hours, in the account shape it came from. On a
    /// secondary weekly the five-hour window underneath is calm and rolls every five hours.
    private func snapshot(_ w: WeeklyLadderReplayWeek, hour: Int, used: Double) -> QuotaSnapshot {
        let reset = Date(timeIntervalSince1970: TimeInterval(w.resetsAt))
        if w.limit == .primary {
            return primaryWeekly(used: used, elapsedFraction: 0, resetsAt: reset)
        }
        return QuotaSnapshot(
            tool: w.tool, primaryUsedPct: 10,
            primaryResetsAt: Date(timeIntervalSince1970: TimeInterval((hour / 18_000 + 1) * 18_000)),
            primaryWindowSeconds: 18_000,
            secondaryUsedPct: used, secondaryResetsAt: reset,
            secondaryWindowSeconds: w.tool == .codex ? w.periodSeconds : nil,
            rateLimitReached: used >= 100, extraUsage: .disabled)
    }

    /// Every recorded hour of a week through the **production** classifier and engine together
    /// — `StateEngine.evaluate` on a fresh poll each hour, its transition and the poll signal
    /// handed to `NotificationEngine` the way `PollCoordinator` hands them — returning what was
    /// delivered and the hour it was delivered in. No state is supplied by hand.
    private func replay(_ w: WeeklyLadderReplayWeek, _ engine: NotificationEngine,
                        _ presenter: LadderPresenter) async -> [(NotificationDecision, Int)] {
        var delivered: [(NotificationDecision, Int)] = []
        let states = StateEngine()
        for (hour, used) in w.hours {
            let now = Date(timeIntervalSince1970: TimeInterval(hour))
            let snapshot = snapshot(w, hour: hour, used: used)
            let evaluation = await states.evaluate(StateInputs(
                tool: w.tool, snapshot: snapshot, health: .healthy,
                forecast: Forecast(tool: w.tool, tier: .fullRunway, runwayMinutes: 600,
                                   burnRatePerMin: 0.05, isEstimate: false, pollCount: 10),
                trigger: .poll, now: now))
            let seen = presenter.decisions.count
            await engine.evaluateCycle(
                change: evaluation.change,
                signal: signal(snapshot, state: evaluation.state, now: now), now: now)
            delivered += presenter.decisions.dropFirst(seen).map { ($0, hour) }
        }
        return delivered
    }

    private func rung(_ d: NotificationDecision) -> WeeklyLadderReplayWeek.Rung? {
        switch (d.eventType, d.copyVariant) {
        case (.limitAheadOfPace, "half"): return .half
        case (.limitAheadOfPace, "quarter"): return .quarter
        case (.limitNearlySpent, _): return .nearlySpent
        case (.overQuota, _): return .spent
        default: return nil
        }
    }

    /// Every named week: each rung once, at the hour the replay script names — which makes
    /// this a check of the script's transcription against the shipped rule, both ways.
    func testEveryReplayedWeekFiresEachRungOnceAtTheReplaysHour() async throws {
        for w in WeeklyLadderReplayWeek.all {
            let path = dbPath + "-" + w.name
            defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }
            let (engine, presenter) = makeEngine(try SQLiteStore(path: path))
            let delivered = await replay(w, engine, presenter)

            XCTAssertEqual(delivered.count, w.shipped.count,
                           "\(w.name): \(delivered.map { "\($0.0.eventType.rawValue)@\($0.1)" })")
            for (got, want) in zip(delivered, w.shipped) {
                XCTAssertEqual(rung(got.0), want.0, w.name)
                XCTAssertEqual(got.1, want.1, "\(w.name) \(want.0)")
            }
        }
    }

    /// REV-106 §4.3's table, as numbers: hours from each early step to the first 100 % reading
    /// on the three weeks that ran out. Today's first notice came 6, 24 and 8 hours before it.
    func testTheThreeExhaustedWeeksLeadTheStopByDays() {
        func lead(_ w: WeeklyLadderReplayWeek, _ r: WeeklyLadderReplayWeek.Rung) -> Int? {
            guard let stop = w.shipped.first(where: { $0.0 == .spent })?.1,
                  let at = w.shipped.first(where: { $0.0 == r })?.1 else { return nil }
            return (stop - at) / 3600
        }
        let weeks: [WeeklyLadderReplayWeek] = [.testerClaude15Sep, .testerClaude22Sep, .testerCodex7Sep]
        XCTAssertEqual(weeks.map { lead($0, .half) }, [108, 64, 49])
        XCTAssertEqual(weeks.map { lead($0, .quarter) }, [84, 45, 25])
        // 6 before the weekly's red line read the pace; the 15 Sep week was on pace at 91 %.
        XCTAssertEqual(weeks.map { lead($0, .nearlySpent) }, [5, 24, 8])
        for w in weeks {
            XCTAssertEqual(w.expected.map(\.0), [.half, .quarter, .nearlySpent, .spent], w.name)
        }
    }

    /// 20 Aug: 4 → 77 % inside the week's first four hours. Step 1's hour fell inside the
    /// grace, so the quarter step is sent without it. The week went on to 87 % — short of the
    /// one weekly red line — so nothing follows: the quarter notice alone. (Under the old 85 %
    /// line on a seven-day primary a nearly-spent notice followed 25 hours later.)
    func testTheTwentiethOfAugustJumpSendsTheQuarterStepAlone() async throws {
        let w = WeeklyLadderReplayWeek.ownerCodex20Aug
        let peak = w.hours.map(\.1).max() ?? 0
        XCTAssertGreaterThanOrEqual(peak, 85)
        XCTAssertLessThan(peak, 90)
        let (engine, presenter) = makeEngine(try SQLiteStore(path: dbPath))
        let delivered = await replay(w, engine, presenter)
        XCTAssertEqual(delivered.map { $0.0.eventType }, [.limitAheadOfPace])
        XCTAssertEqual(presenter.steps, ["quarter"])
    }

    /// The owner's open week, the notice whose absence started REV-106: half at 50 % used with
    /// 42 % of the week gone. Then the week is carried on by hand, as it went on 1–2 Oct: to
    /// 75 %, the quarter step; to 85 %, which is still amber and adds nothing; to 91 % ahead of
    /// the calendar, where the tab turns red and nearly spent speaks with it; and to 95 %, which
    /// adds nothing.
    func testTheOwnersOpenWeek() async throws {
        let w = WeeklyLadderReplayWeek.ownerCodexOpenWeek
        let (engine, presenter) = makeEngine(try SQLiteStore(path: dbPath))
        let delivered = await replay(w, engine, presenter)
        XCTAssertEqual(presenter.steps, ["half"])
        let half = try XCTUnwrap(delivered.first)
        XCTAssertEqual(half.1, 1_790_787_600, "17:00 UTC on 30 Sep — 19:00 CEST")
        XCTAssertEqual(half.0.longLimit?.usedPct, 50)
        XCTAssertEqual(half.0.longLimit?.elapsedPct ?? 0, 41.8, accuracy: 0.05)

        let reset = Date(timeIntervalSince1970: TimeInterval(w.resetsAt))
        let later = reset.addingTimeInterval(-week * 0.42)
        await poll(engine, primaryWeekly(used: 75, elapsedFraction: 0, resetsAt: reset),
                   now: later)
        XCTAssertEqual(presenter.steps, ["half", "quarter"])

        let atEightyFive = primaryWeekly(used: 85, elapsedFraction: 0, resetsAt: reset)
        let amberAt = reset.addingTimeInterval(-week * 0.38)
        XCTAssertEqual(classified(atEightyFive, at: amberAt), .limitAheadOfPace)
        await poll(engine, atEightyFive, state: .limitAheadOfPace, now: amberAt)
        XCTAssertEqual(presenter.kinds, [.limitAheadOfPace, .limitAheadOfPace])

        let atNinetyOne = primaryWeekly(used: 91, elapsedFraction: 0, resetsAt: reset)
        let redAt = reset.addingTimeInterval(-week * 0.35)
        XCTAssertEqual(classified(atNinetyOne, at: redAt), .limitNearlySpent)
        await engine.evaluateCycle(
            change: change(atNinetyOne, from: .limitAheadOfPace, to: .limitNearlySpent, now: redAt),
            signal: signal(atNinetyOne, state: .limitNearlySpent, now: redAt), now: redAt)
        XCTAssertEqual(presenter.kinds, [.limitAheadOfPace, .limitAheadOfPace, .limitNearlySpent])

        let atNinetyFive = primaryWeekly(used: 95, elapsedFraction: 0, resetsAt: reset)
        let laterStill = redAt.addingTimeInterval(3600)
        await poll(engine, atNinetyFive, state: .limitNearlySpent, now: laterStill)
        await poll(engine, atNinetyFive, state: .limitNearlySpent,
                   now: laterStill.addingTimeInterval(120))
        XCTAssertEqual(presenter.kinds, [.limitAheadOfPace, .limitAheadOfPace, .limitNearlySpent])
        XCTAssertEqual(presenter.steps, ["half", "quarter"])
    }

    // MARK: The switch (off in STEP_232, on since STEP_233)

    func testTheShippedSwitchIsOn() {
        XCTAssertTrue(WeeklyLadder.isEnabled)
    }

    /// Every replayed week with the switch off: no event 10, no key, and events 3 and 9 exactly
    /// as before on the secondaries, at the same hours. A seven-day primary sends nothing: its
    /// event 9 is the ladder's alone, and Bad timing is not a state there any more.
    func testWithTheSwitchOffNothingChanges() async throws {
        for w in WeeklyLadderReplayWeek.all {
            let path = dbPath + "-off-" + w.name
            defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }
            let store = try SQLiteStore(path: path)
            let presenter = LadderPresenter()
            let engine = NotificationEngine(store: store, presenter: presenter,
                                            weeklyLadderEnabled: false)
            let delivered = await replay(w, engine, presenter)

            XCTAssertFalse(presenter.kinds.contains(.limitAheadOfPace), w.name)
            for limit in BlockEpisode.Limit.allCases {
                let stored = try await ladderKey(store, w.tool, limit)
                XCTAssertNil(stored, w.name)
            }
            if w.limit == .primary {
                XCTAssertEqual(presenter.kinds, [], w.name)
                let nearlySpent = try await store.readSetting(
                    key: LongLimitAssessment.nearlySpentSettingsKey(tool: w.tool, limit: .primary))
                XCTAssertNil(nearlySpent, w.name)
            } else {
                let shipped = w.shipped.filter { $0.0 == .nearlySpent || $0.0 == .spent }
                XCTAssertEqual(delivered.compactMap { rung($0.0) }, shipped.map(\.0), w.name)
                XCTAssertEqual(delivered.map(\.1), shipped.map(\.1), w.name)
            }
        }
    }

    /// The hand-built cases with the switch off: nothing fires and nothing is written.
    func testWithTheSwitchOffTheLadderWritesAndSendsNothing() async throws {
        let store = try SQLiteStore(path: dbPath)
        let (engine, presenter) = makeEngine(store, ladder: false)
        let reset = base.addingTimeInterval(week * 0.6)
        await poll(engine, secondaryWeekly(used: 55, elapsedFraction: 0.40, resetsAt: reset))
        await poll(engine, secondaryWeekly(used: 78, elapsedFraction: 0.40, resetsAt: reset))
        await poll(engine, primaryWeekly(used: 60, elapsedFraction: 0.40))
        await poll(engine, primaryWeekly(used: 92, elapsedFraction: 0.40),
                   state: .limitNearlySpent)
        XCTAssertEqual(presenter.kinds, [])
        for tool in [Tool.claude, .codex] {
            for limit in BlockEpisode.Limit.allCases {
                let ladder = try await ladderKey(store, tool, limit)
                XCTAssertNil(ladder)
                let nearlySpent = try await store.readSetting(
                    key: LongLimitAssessment.nearlySpentSettingsKey(tool: tool, limit: limit))
                XCTAssertNil(nearlySpent)
            }
        }
        // Bad timing on a five-hour primary is still sent, as shipped.
        let snapshot = secondaryWeekly(used: 30, elapsedFraction: 0.5, primaryUsed: 88)
        await engine.evaluateCycle(
            change: change(snapshot, from: .healthy, to: .badTiming),
            signal: signal(snapshot, state: .badTiming), now: base)
        XCTAssertEqual(presenter.kinds, [.badTiming])
    }
}
