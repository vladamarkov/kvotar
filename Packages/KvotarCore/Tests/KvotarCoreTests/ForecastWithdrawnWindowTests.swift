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

    private func boundedDelta(_ engine: ForecastEngine, _ tool: Tool, at now: Date) async -> Double? {
        await engine.utilDeltaLast2Polls(for: tool, withinSeconds: ForecastEngine.fastBurnMaxPollGap,
                                         now: now)
    }

    // MARK: Criterion 1 — the live sequence

    func testWithdrawnWindowReturningIsNotARise() async {
        let engine = ForecastEngine()
        _ = await engine.record(snapshot: codex(46, reset: openReset), at: at(0))
        _ = await engine.record(snapshot: codex(0, reset: nil), at: at(1))

        let back = await engine.record(snapshot: codex(46, reset: openReset), at: at(2))
        var raw = await engine.rawSampleCount(for: .codex)
        var delta = await boundedDelta(engine, .codex, at: at(2))
        XCTAssertEqual(back.pollCount, 1, "the return starts fresh")
        XCTAssertEqual(raw, 1, "both rings start fresh together")
        XCTAssertNil(delta, "nothing was measured from the withdrawn zero")
        XCTAssertNil(back.burnRatePerMin)
        XCTAssertNil(back.runwayMinutes)

        let repeatF = await engine.record(snapshot: codex(46, reset: openReset), at: at(3))
        raw = await engine.rawSampleCount(for: .codex)
        delta = await boundedDelta(engine, .codex, at: at(3))
        XCTAssertEqual(repeatF.pollCount, 2)
        XCTAssertEqual(raw, 2)
        XCTAssertEqual(delta ?? -1, 0, accuracy: 0.001)
    }

    // MARK: Criterion 2 — the return arrives with no reset first

    func testWithdrawnWindowReturningWithoutAResetLive() async {
        let engine = ForecastEngine()
        _ = await engine.record(snapshot: codex(46, reset: openReset), at: at(0))
        _ = await engine.record(snapshot: codex(0, reset: nil), at: at(1))

        let third = await engine.record(snapshot: codex(46, reset: nil), at: at(2))
        var raw = await engine.rawSampleCount(for: .codex)
        var delta = await boundedDelta(engine, .codex, at: at(2))
        XCTAssertEqual(third.pollCount, 1)
        XCTAssertEqual(raw, 1)
        XCTAssertNil(delta)
        XCTAssertNil(third.runwayMinutes)

        let fourth = await engine.record(snapshot: codex(46, reset: openReset), at: at(3))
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
        let engine = ForecastEngine()
        // An earlier window whose reset is already behind the readings below.
        let pastReset = at(1).addingTimeInterval(-1)
        _ = await engine.record(snapshot: make(46, pastReset), at: at(0))
        _ = await engine.record(snapshot: make(0, nil), at: at(1))
        let f = await engine.record(snapshot: make(25, nextReset), at: at(2))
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
            let engine = ForecastEngine()
            _ = await engine.record(snapshot: make(0, nil), at: at(0))
            _ = await engine.record(snapshot: make(25, nil), at: at(1))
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
        let engine = ForecastEngine()
        let rows = [
            ForecastEngine.SeedSample(usedPct: 46, polledAt: at(0), resetsAt: openReset,
                                      windowSeconds: weekly),
            ForecastEngine.SeedSample(usedPct: 0, polledAt: at(1), resetsAt: nil,
                                      windowSeconds: weekly),
        ]
        await engine.seed(tool: .codex, samples: rows, now: at(1))
        let f = await engine.record(snapshot: codex(46, reset: openReset), at: at(2))
        let raw = await engine.rawSampleCount(for: .codex)
        let delta = await boundedDelta(engine, .codex, at: at(2))
        XCTAssertEqual(f.pollCount, 1)
        XCTAssertEqual(raw, 1)
        XCTAssertNil(delta)
    }

    // MARK: Criterion 4 — positive controls

    func testRealRisesStillMeasure() async {
        let engine = ForecastEngine()
        _ = await engine.record(snapshot: codex(20, reset: openReset), at: at(0))
        _ = await engine.record(snapshot: codex(46, reset: openReset), at: at(1))
        let rise = await boundedDelta(engine, .codex, at: at(1))
        XCTAssertEqual(rise ?? -1, 26, accuracy: 0.001)

        let fromDatedZero = ForecastEngine()
        _ = await fromDatedZero.record(snapshot: codex(0, reset: openReset), at: at(0))
        _ = await fromDatedZero.record(snapshot: codex(46, reset: openReset), at: at(1))
        let zeroRise = await boundedDelta(fromDatedZero, .codex, at: at(1))
        XCTAssertEqual(zeroRise ?? -1, 46, accuracy: 0.001, "a dated zero is a real baseline")
    }

    // MARK: Criteria 5 and 6 — state and notification, from the deltas actually measured

    private struct Outcome {
        var states: [AppState] = []
        var fastBurnNotifications = 0
    }

    private func drive(_ readings: [QuotaSnapshot]) async throws -> Outcome {
        let path = NSTemporaryDirectory().appending("kvotar-withdrawn-\(UUID().uuidString).db")
        defer {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        }
        let store = try SQLiteStore(path: path)
        let presenter = RecordingPresenter()
        let notifications = NotificationEngine(store: store, presenter: presenter)
        let forecasts = ForecastEngine()
        let states = StateEngine()
        var outcome = Outcome()
        for (i, snap) in readings.enumerated() {
            let now = at(i)
            let forecast = await forecasts.record(snapshot: snap, at: now)
            let delta = await boundedDelta(forecasts, snap.tool, at: now)
            let evaluation = await states.evaluate(StateInputs(
                tool: snap.tool, snapshot: snap, health: .healthy, forecast: forecast,
                trigger: .poll, now: now, fastBurnDelta: delta))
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
}
