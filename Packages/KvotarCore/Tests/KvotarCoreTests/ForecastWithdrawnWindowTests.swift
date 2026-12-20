import XCTest
@testable import KvotarCore

/// Records delivered decisions; a lock-guarded class so counts read synchronously in asserts.
private final class RecordingPresenter: NotificationPresenter, @unchecked Sendable {
    private let lock = NSLock()
    private var _decisions: [NotificationDecision] = []
    func present(_ decision: NotificationDecision) async {
        lock.withLock { _decisions.append(decision) }
    }
    func windowDidReset(_ tool: Tool, account: AccountKey?, endedResetsAt: Date?) async {}
    func count(_ type: NotificationEventType) -> Int {
        lock.withLock { _decisions.filter { $0.eventType == type }.count }
    }
}

/// A weekly window withdrawn while still open and then brought back (seen 2026-12-19 on Codex:
/// 46 % dated, 0 % with no reset, 46 % with the old reset again). The withdrawn zero must not be
/// the baseline for the return, or the 0 → 46 pair reads as a 46-point rise in two minutes. An
/// ordinary start — the known reset already past, or none known — keeps its zero as a baseline.
/// All readings are synthetic.
final class ForecastWithdrawnWindowTests: XCTestCase {

    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let weekly = 604_800
    private let fiveHours = 18_000
    private let step: TimeInterval = 120
    /// The open weekly's reset, three days out.
    private var openReset: Date { base.addingTimeInterval(3 * 86_400) }

    private func codex(_ used: Double, reset: Date?) -> QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: used, primaryResetsAt: reset,
                      primaryWindowSeconds: weekly, secondaryUsedPct: nil,
                      secondaryResetsAt: nil, rateLimitReached: false)
    }

    private func claude(_ used: Double, reset: Date?) -> QuotaSnapshot {
        QuotaSnapshot(tool: .claude, primaryUsedPct: used, primaryResetsAt: reset,
                      primaryWindowSeconds: fiveHours, secondaryUsedPct: 10,
                      secondaryResetsAt: nil, rateLimitReached: false)
    }

    private func at(_ i: Int) -> Date { base.addingTimeInterval(Double(i) * step) }

    /// The poll driver's order, as `PollCoordinator` runs it: ask the state engine whether the
    /// reading is a withdrawal, record it with that answer, then evaluate the state with the
    /// bounded delta the forecast measured.
    private struct Live {
        let forecast = ForecastEngine()
        let state = StateEngine()

        @discardableResult
        func record(_ snap: QuotaSnapshot, at now: Date) async -> Forecast {
            await step(snap, at: now).forecast
        }

        func step(_ snap: QuotaSnapshot, at now: Date)
            async -> (forecast: Forecast, evaluation: StateEvaluation, delta: Double?) {
            let withdrawn = await state.withdrawnReset(tool: snap.tool, snapshot: snap, now: now)
            let f = await forecast.record(snapshot: snap, at: now, withdrawnReset: withdrawn)
            let delta = await forecast.utilDeltaLast2Polls(
                for: snap.tool, withinSeconds: ForecastEngine.fastBurnMaxPollGap, now: now)
            let evaluation = await state.evaluate(StateInputs(
                tool: snap.tool, snapshot: snap, health: .healthy, forecast: f,
                trigger: .poll, now: now, fastBurnDelta: delta))
            return (f, evaluation, delta)
        }
    }

    private func boundedDelta(_ engine: ForecastEngine, _ tool: Tool, at now: Date) async -> Double? {
        await engine.utilDeltaLast2Polls(for: tool, withinSeconds: ForecastEngine.fastBurnMaxPollGap,
                                         now: now)
    }

    // MARK: Criterion 1 — the live sequence

    func testWithdrawnWindowReturningIsNotARise() async {
        let live = Live()
        let engine = live.forecast
        _ = await live.record(codex(46, reset: openReset), at: at(0))
        _ = await live.record(codex(0, reset: nil), at: at(1))

        let back = await live.record(codex(46, reset: openReset), at: at(2))
        var raw = await engine.rawSampleCount(for: .codex)
        var delta = await boundedDelta(engine, .codex, at: at(2))
        XCTAssertEqual(back.pollCount, 1, "the return starts fresh")
        XCTAssertEqual(raw, 1, "both rings start fresh together")
        XCTAssertNil(delta, "nothing was measured from the withdrawn zero")
        XCTAssertNil(back.burnRatePerMin)
        XCTAssertNil(back.runwayMinutes)

        let repeatF = await live.record(codex(46, reset: openReset), at: at(3))
        raw = await engine.rawSampleCount(for: .codex)
        delta = await boundedDelta(engine, .codex, at: at(3))
        XCTAssertEqual(repeatF.pollCount, 2)
        XCTAssertEqual(raw, 2)
        XCTAssertEqual(delta ?? -1, 0, accuracy: 0.001)
    }

    // MARK: Criterion 2 — the return arrives with no reset first

    func testWithdrawnWindowReturningWithoutAResetLive() async {
        let live = Live()
        let engine = live.forecast
        _ = await live.record(codex(46, reset: openReset), at: at(0))
        _ = await live.record(codex(0, reset: nil), at: at(1))

        let third = await live.record(codex(46, reset: nil), at: at(2))
        var raw = await engine.rawSampleCount(for: .codex)
        var delta = await boundedDelta(engine, .codex, at: at(2))
        XCTAssertEqual(third.pollCount, 1)
        XCTAssertEqual(raw, 1)
        XCTAssertNil(delta)
        XCTAssertNil(third.runwayMinutes)

        let fourth = await live.record(codex(46, reset: openReset), at: at(3))
        raw = await engine.rawSampleCount(for: .codex)
        delta = await boundedDelta(engine, .codex, at: at(3))
        XCTAssertEqual(fourth.pollCount, 2)
        XCTAssertEqual(raw, 2)
        XCTAssertEqual(delta ?? -1, 0, accuracy: 0.001)
        XCTAssertNil(fourth.runwayMinutes, "no runway from a zero baseline")
    }

    func testWithdrawnWindowReturningWithoutAResetSeed() async {
        let engine = ForecastEngine()
        let rows = [
            ForecastEngine.SeedSample(usedPct: 46, polledAt: at(0), resetsAt: openReset,
                                      windowSeconds: weekly),
            ForecastEngine.SeedSample(usedPct: 0, polledAt: at(1), resetsAt: nil,
                                      windowSeconds: weekly),
            ForecastEngine.SeedSample(usedPct: 46, polledAt: at(2), resetsAt: nil,
                                      windowSeconds: weekly),
            ForecastEngine.SeedSample(usedPct: 46, polledAt: at(3), resetsAt: openReset,
                                      windowSeconds: weekly),
        ]
        await engine.seed(tool: .codex, samples: rows, now: at(3))
        let f = await engine.forecast(for: codex(46, reset: openReset), now: at(3))
        let raw = await engine.rawSampleCount(for: .codex)
        let delta = await boundedDelta(engine, .codex, at: at(3))
        XCTAssertEqual(f.pollCount, 2, "the buffer restarts on the 46 with no reset")
        XCTAssertEqual(raw, 2)
        XCTAssertEqual(delta ?? -1, 0, accuracy: 0.001)
        XCTAssertNil(f.runwayMinutes)
    }

    // MARK: Criterion 2b — ordinary starts are unchanged (today's behaviour, pinned)

    /// The known reset has passed, so the not-started zero is a real start and stays a baseline.
    private func assertOrdinaryStart(_ make: (Double, Date?) -> QuotaSnapshot, tool: Tool,
                                     nextReset: Date?,
                                     line: UInt = #line) async {
        let live = Live()
        let engine = live.forecast
        // An earlier window whose reset is behind the zero by more than the jitter tolerance, so
        // the state engine reads the zero as an expiry, not a withdrawal.
        let pastReset = at(1).addingTimeInterval(-90)
        _ = await live.record(make(46, pastReset), at: at(0))
        _ = await live.record(make(0, nil), at: at(1))
        let f = await live.record(make(25, nextReset), at: at(2))
        let delta = await boundedDelta(engine, tool, at: at(2))
        let raw = await engine.rawSampleCount(for: tool)
        if nextReset == nil {
            XCTAssertEqual(f.pollCount, 2, line: line)
            XCTAssertEqual(raw, 2, line: line)
            XCTAssertEqual(delta ?? -1, 25, accuracy: 0.001, "a spike can fire", line: line)
            XCTAssertTrue(StateEngine.isFastBurnJump(delta ?? 0), line: line)
        } else {
            // A later reset than the one known clears the buffer today, as before this change.
            XCTAssertEqual(f.pollCount, 1, line: line)
            XCTAssertNil(delta, line: line)
        }
    }

    func testOrdinaryStartAfterThePastResetIsUnchanged() async {
        for (tool, width) in [(Tool.claude, TimeInterval(fiveHours)), (.codex, TimeInterval(weekly))] {
            let make: (Double, Date?) -> QuotaSnapshot = tool == .claude
                ? { self.claude($0, reset: $1) } : { self.codex($0, reset: $1) }
            await assertOrdinaryStart(make, tool: tool,
                                      nextReset: at(2).addingTimeInterval(width))
            await assertOrdinaryStart(make, tool: tool, nextReset: nil)
        }
    }

    func testOrdinaryStartWithNoKnownResetIsUnchanged() async {
        for tool in [Tool.claude, .codex] {
            let make: (Double, Date?) -> QuotaSnapshot = tool == .claude
                ? { self.claude($0, reset: $1) } : { self.codex($0, reset: $1) }
            let live = Live()
            let engine = live.forecast
            _ = await live.record(make(0, nil), at: at(0))
            _ = await live.record(make(25, nil), at: at(1))
            let delta = await boundedDelta(engine, tool, at: at(1))
            XCTAssertEqual(delta ?? -1, 25, accuracy: 0.001, "\(tool)")
        }
    }

    // MARK: Criterion 3 — the seed

    func testSeedKeepsOnlyTheSegmentAfterAWithdrawnZero() async {
        let engine = ForecastEngine()
        let rows = [
            ForecastEngine.SeedSample(usedPct: 46, polledAt: at(0), resetsAt: openReset,
                                      windowSeconds: weekly),
            ForecastEngine.SeedSample(usedPct: 0, polledAt: at(1), resetsAt: nil,
                                      windowSeconds: weekly),
            ForecastEngine.SeedSample(usedPct: 46, polledAt: at(2), resetsAt: openReset,
                                      windowSeconds: weekly),
        ]
        await engine.seed(tool: .codex, samples: rows, now: at(2))
        let f = await engine.forecast(for: codex(46, reset: openReset), now: at(2))
        let raw = await engine.rawSampleCount(for: .codex)
        XCTAssertEqual(f.pollCount, 1)
        XCTAssertEqual(raw, 1)
    }

    func testSeedEndingOnAWithdrawnZeroThenALiveReturn() async {
        let live = Live()
        let engine = live.forecast
        let rows = [
            ForecastEngine.SeedSample(usedPct: 46, polledAt: at(0), resetsAt: openReset,
                                      windowSeconds: weekly),
            ForecastEngine.SeedSample(usedPct: 0, polledAt: at(1), resetsAt: nil,
                                      windowSeconds: weekly),
        ]
        await engine.seed(tool: .codex, samples: rows, now: at(1))
        let f = await live.record(codex(46, reset: openReset), at: at(2))
        let raw = await engine.rawSampleCount(for: .codex)
        let delta = await boundedDelta(engine, .codex, at: at(2))
        XCTAssertEqual(f.pollCount, 1)
        XCTAssertEqual(raw, 1)
        XCTAssertNil(delta)
    }

    // MARK: Criterion 4 — positive controls

    func testRealRisesStillMeasure() async {
        let live = Live()
        let engine = live.forecast
        _ = await live.record(codex(20, reset: openReset), at: at(0))
        _ = await live.record(codex(46, reset: openReset), at: at(1))
        let rise = await boundedDelta(engine, .codex, at: at(1))
        XCTAssertEqual(rise ?? -1, 26, accuracy: 0.001)

        let fromDatedZero = Live()
        await fromDatedZero.record(codex(0, reset: openReset), at: at(0))
        await fromDatedZero.record(codex(46, reset: openReset), at: at(1))
        let zeroRise = await boundedDelta(fromDatedZero.forecast, .codex, at: at(1))
        XCTAssertEqual(zeroRise ?? -1, 46, accuracy: 0.001, "a dated zero is a real baseline")
    }

    // MARK: Criteria 5 and 6 — state and notification, from the deltas actually measured

    private struct Outcome {
        var states: [AppState] = []
        var fastBurnNotifications = 0
    }

    private func drive(_ readings: [QuotaSnapshot], at times: [Date]? = nil) async throws -> Outcome {
        let path = NSTemporaryDirectory().appending("kvotar-withdrawn-\(UUID().uuidString).db")
        defer {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        }
        let store = try SQLiteStore(path: path)
        let presenter = RecordingPresenter()
        let notifications = NotificationEngine(store: store, presenter: presenter)
        let live = Live()
        var outcome = Outcome()
        for (i, snap) in readings.enumerated() {
            let now = times?[i] ?? at(i)
            let (forecast, evaluation, delta) = await live.step(snap, at: now)
            outcome.states.append(evaluation.state)
            await notifications.evaluateCycle(
                change: evaluation.change,
                signal: NotificationSignal(
                    tool: snap.tool, state: evaluation.state,
                    utilizationPct: snap.primaryUsedPct, runwayMinutes: forecast.runwayMinutes,
                    resetsAt: snap.primaryResetsAt, primaryWindowSeconds: snap.primaryWindowSeconds,
                    utilDeltaShortWindow: delta, fastBurnDelta: delta, now: now),
                now: now)
        }
        outcome.fastBurnNotifications = presenter.count(.fastBurnSpike)
        return outcome
    }

    func testWithdrawalAndReturnRaisesNoSpikeAndSendsNoNotification() async throws {
        let outcome = try await drive([
            codex(46, reset: openReset), codex(0, reset: nil),
            codex(46, reset: openReset), codex(46, reset: openReset),
            codex(46, reset: openReset),
        ])
        XCTAssertFalse(outcome.states.contains(.fastBurnSpike), "\(outcome.states)")
        XCTAssertEqual(outcome.fastBurnNotifications, 0)
    }

    func testARealJumpIsRaisedHeldAndReleased() async throws {
        let outcome = try await drive([
            codex(20, reset: openReset), codex(46, reset: openReset),
            codex(46, reset: openReset), codex(46, reset: openReset),
            codex(46, reset: openReset),
        ])
        XCTAssertEqual(outcome.states[1], .fastBurnSpike, "the jump raises it")
        XCTAssertEqual(outcome.states[2], .fastBurnSpike, "held on calm poll one")
        XCTAssertEqual(outcome.states[3], .fastBurnSpike, "held on calm poll two")
        XCTAssertNotEqual(outcome.states[4], .fastBurnSpike,
                          "released on calm poll \(StateEngine.deEscalationCalmPolls)")
        XCTAssertEqual(outcome.fastBurnNotifications, 1)
    }

    // MARK: A withdrawal after a measured zero hides no fall

    /// Dated 0 %, the same window with an unreadable reset, then dated 25 % for the same reset:
    /// the two zeros are the same evidence, and the 25-point rise is real.
    func testAWithdrawalAfterAMeasuredZeroKeepsTheRiseLive() async throws {
        let reset = base.addingTimeInterval(3 * 3600)
        let outcome = try await drive([claude(0, reset: reset), claude(0, reset: nil),
                                       claude(25, reset: reset)])
        XCTAssertEqual(outcome.states[2], .fastBurnSpike, "\(outcome.states)")
        XCTAssertEqual(outcome.fastBurnNotifications, 1)

        let live = Live()
        await live.record(claude(0, reset: reset), at: at(0))
        await live.record(claude(0, reset: nil), at: at(1))
        let f = await live.record(claude(25, reset: reset), at: at(2))
        let raw = await live.forecast.rawSampleCount(for: .claude)
        let delta = await boundedDelta(live.forecast, .claude, at: at(2))
        XCTAssertEqual(f.pollCount, 3)
        XCTAssertEqual(raw, 3)
        XCTAssertEqual(delta ?? -1, 25, accuracy: 0.001)
    }

    func testAWithdrawalAfterAMeasuredZeroKeepsTheRiseSeed() async {
        let reset = base.addingTimeInterval(3 * 3600)
        let engine = ForecastEngine()
        await engine.seed(tool: .claude, samples: [
            ForecastEngine.SeedSample(usedPct: 0, polledAt: at(0), resetsAt: reset,
                                      windowSeconds: fiveHours),
            ForecastEngine.SeedSample(usedPct: 0, polledAt: at(1), resetsAt: nil,
                                      windowSeconds: fiveHours),
            ForecastEngine.SeedSample(usedPct: 25, polledAt: at(2), resetsAt: reset,
                                      windowSeconds: fiveHours),
        ], now: at(2))
        let f = await engine.forecast(for: claude(25, reset: reset), now: at(2))
        let raw = await engine.rawSampleCount(for: .claude)
        let delta = await boundedDelta(engine, .claude, at: at(2))
        XCTAssertEqual(f.pollCount, 3)
        XCTAssertEqual(raw, 3)
        XCTAssertEqual(delta ?? -1, 25, accuracy: 0.001)
        XCTAssertTrue(StateEngine.isFastBurnJump(delta ?? 0))
    }

    // MARK: The reset boundary

    /// 46 % just before reset R, an undated zero 30 s after R (inside the tolerance, so the state
    /// engine calls it a withdrawal), then the expired window again, 46 % dated R. The return
    /// starts fresh: no +46.
    func testAnExpiredWindowReturningAtTheBoundaryIsNotARise() async throws {
        let reset = base.addingTimeInterval(30)
        let times = [reset.addingTimeInterval(-30), reset.addingTimeInterval(30),
                     reset.addingTimeInterval(150)]
        let outcome = try await drive([codex(46, reset: reset), codex(0, reset: nil),
                                       codex(46, reset: reset)], at: times)
        XCTAssertFalse(outcome.states.contains(.fastBurnSpike), "\(outcome.states)")
        XCTAssertEqual(outcome.fastBurnNotifications, 0)

        let live = Live()
        for (snap, time) in zip([codex(46, reset: reset), codex(0, reset: nil),
                                 codex(46, reset: reset)], times) {
            await live.record(snap, at: time)
        }
        let raw = await live.forecast.rawSampleCount(for: .codex)
        let delta = await boundedDelta(live.forecast, .codex, at: times[2])
        XCTAssertEqual(raw, 1)
        XCTAssertNil(delta)
    }

    // MARK: The withdrawn deadline

    private func seedRows(_ rows: [(Double, Date?, Date)]) -> [ForecastEngine.SeedSample] {
        rows.map { ForecastEngine.SeedSample(usedPct: $0.0, polledAt: $0.2, resetsAt: $0.1,
                                             windowSeconds: weekly) }
    }

    /// A second withdrawal before the window is dated again: the state engine's anchor went with
    /// the first, but the deadline still names R, so the second zero is no baseline either.
    func testASecondWithdrawalBeforeTheReturnIsNotARise() async throws {
        let readings = [codex(46, reset: openReset), codex(0, reset: nil), codex(46, reset: nil),
                        codex(0, reset: nil), codex(46, reset: openReset)]
        let outcome = try await drive(readings)
        XCTAssertFalse(outcome.states.contains(.fastBurnSpike), "\(outcome.states)")
        XCTAssertEqual(outcome.fastBurnNotifications, 0)

        let live = Live()
        var last: Forecast?
        for (i, snap) in readings.enumerated() { last = await live.record(snap, at: at(i)) }
        var raw = await live.forecast.rawSampleCount(for: .codex)
        var delta = await boundedDelta(live.forecast, .codex, at: at(4))
        XCTAssertEqual(last?.pollCount, 1)
        XCTAssertEqual(raw, 1)
        XCTAssertNil(delta)
        XCTAssertNil(last?.runwayMinutes)

        let seeded = ForecastEngine()
        await seeded.seed(tool: .codex, samples: seedRows(
            readings.enumerated().map { ($1.primaryUsedPct ?? 0, $1.primaryResetsAt, at($0)) }),
            now: at(4))
        let f = await seeded.forecast(for: readings[4], now: at(4))
        raw = await seeded.rawSampleCount(for: .codex)
        delta = await boundedDelta(seeded, .codex, at: at(4))
        XCTAssertEqual(f.pollCount, 1)
        XCTAssertEqual(raw, 1)
        XCTAssertNil(delta)
    }

    /// A rise between two positive readings while the withdrawal is unresolved is measured.
    func testARiseBetweenUndatedPositiveReadingsIsMeasured() async throws {
        let readings = [codex(46, reset: openReset), codex(0, reset: nil), codex(46, reset: nil),
                        codex(70, reset: nil)]
        let outcome = try await drive(readings)
        XCTAssertEqual(outcome.states[3], .fastBurnSpike, "\(outcome.states)")
        XCTAssertEqual(outcome.fastBurnNotifications, 1)

        let live = Live()
        for (i, snap) in readings.enumerated() { await live.record(snap, at: at(i)) }
        var raw = await live.forecast.rawSampleCount(for: .codex)
        var delta = await boundedDelta(live.forecast, .codex, at: at(3))
        XCTAssertEqual(raw, 2)
        XCTAssertEqual(delta ?? -1, 24, accuracy: 0.001)

        let seeded = ForecastEngine()
        await seeded.seed(tool: .codex, samples: seedRows(
            readings.enumerated().map { ($1.primaryUsedPct ?? 0, $1.primaryResetsAt, at($0)) }),
            now: at(3))
        raw = await seeded.rawSampleCount(for: .codex)
        delta = await boundedDelta(seeded, .codex, at: at(3))
        XCTAssertEqual(raw, 2)
        XCTAssertEqual(delta ?? -1, 24, accuracy: 0.001)
    }

    /// Past R by more than the tolerance the deadline is forgotten: the second zero is an
    /// ordinary start, and the 25-point rise from it is reported.
    func testAZeroPastTheDeadlineIsAnOrdinaryStart() async throws {
        let reset = base.addingTimeInterval(30)
        let readings = [codex(46, reset: reset), codex(0, reset: nil), codex(0, reset: nil),
                        codex(25, reset: nil)]
        let times = [-30.0, 30, 150, 270].map { reset.addingTimeInterval($0) }
        let outcome = try await drive(readings, at: times)
        XCTAssertEqual(outcome.states[3], .fastBurnSpike, "\(outcome.states)")
        XCTAssertEqual(outcome.fastBurnNotifications, 1)

        let live = Live()
        for (snap, time) in zip(readings, times) { await live.record(snap, at: time) }
        var delta = await boundedDelta(live.forecast, .codex, at: times[3])
        var raw = await live.forecast.rawSampleCount(for: .codex)
        XCTAssertEqual(delta ?? -1, 25, accuracy: 0.001)
        XCTAssertEqual(raw, 3, "46 went with the fall; both zeros and the 25 stay")

        let seeded = ForecastEngine()
        await seeded.seed(tool: .codex, samples: seedRows(
            zip(readings, times).map { ($0.primaryUsedPct ?? 0, $0.primaryResetsAt, $1) }),
            now: times[3])
        delta = await boundedDelta(seeded, .codex, at: times[3])
        raw = await seeded.rawSampleCount(for: .codex)
        XCTAssertEqual(delta ?? -1, 25, accuracy: 0.001)
        XCTAssertEqual(raw, 3)
    }

    /// A stale recovery clears the samples and keeps the deadline; an account change clears both.
    func testStaleRecoveryKeepsTheDeadlineAndAnAccountChangeDoesNot() async {
        let stale = Live()
        await stale.record(codex(46, reset: openReset), at: at(0))
        await stale.record(codex(0, reset: nil), at: at(1))
        await stale.forecast.reset(tool: .codex, keepingWithdrawnDeadline: true)
        await stale.record(codex(0, reset: nil), at: at(2))
        let back = await stale.record(codex(46, reset: openReset), at: at(3))
        let staleDelta = await boundedDelta(stale.forecast, .codex, at: at(3))
        let staleRaw = await stale.forecast.rawSampleCount(for: .codex)
        XCTAssertEqual(back.pollCount, 1)
        XCTAssertEqual(staleRaw, 1)
        XCTAssertNil(staleDelta)
        XCTAssertNil(back.runwayMinutes)

        let switched = Live()
        await switched.record(codex(46, reset: openReset), at: at(0))
        await switched.record(codex(0, reset: nil), at: at(1))
        await switched.forecast.reset(tool: .codex)
        await switched.record(codex(0, reset: nil), at: at(2))
        await switched.record(codex(46, reset: nil), at: at(3))
        let switchedDelta = await boundedDelta(switched.forecast, .codex, at: at(3))
        XCTAssertEqual(switchedDelta ?? -1, 46, accuracy: 0.001,
                       "after an account change the zero is an ordinary start")
    }

    /// Two zeros in a row while the deadline is live and nothing was cleared in between: the
    /// second zero follows a withdrawn zero, so it hides the same fall and is no baseline either.
    func testTwoWithdrawnZerosInARowThenTheReturnIsNotARise() async throws {
        let readings = [codex(46, reset: openReset), codex(0, reset: nil), codex(0, reset: nil),
                        codex(46, reset: openReset)]
        let outcome = try await drive(readings)
        XCTAssertFalse(outcome.states.contains(.fastBurnSpike), "\(outcome.states)")
        XCTAssertEqual(outcome.fastBurnNotifications, 0)

        let live = Live()
        var last: Forecast?
        for (i, snap) in readings.enumerated() { last = await live.record(snap, at: at(i)) }
        var raw = await live.forecast.rawSampleCount(for: .codex)
        var delta = await boundedDelta(live.forecast, .codex, at: at(3))
        XCTAssertEqual(last?.pollCount, 1, "only the return")
        XCTAssertEqual(raw, 1)
        XCTAssertNil(delta)
        XCTAssertNil(last?.runwayMinutes)

        let seeded = ForecastEngine()
        await seeded.seed(tool: .codex, samples: seedRows(
            readings.enumerated().map { ($1.primaryUsedPct ?? 0, $1.primaryResetsAt, at($0)) }),
            now: at(3))
        let f = await seeded.forecast(for: readings[3], now: at(3))
        raw = await seeded.rawSampleCount(for: .codex)
        delta = await boundedDelta(seeded, .codex, at: at(3))
        XCTAssertEqual(f.pollCount, 1)
        XCTAssertEqual(raw, 1)
        XCTAssertNil(delta)
        XCTAssertNil(f.runwayMinutes)
    }
}
