import XCTest
@testable import KvotarCore

/// The history rule for old lines read live (`LiveFlush`, docs/spec/local-usage.md, "The live
/// watcher"): a line whose own time is more than 15 minutes before the flush raises no signal.
final class LiveFlushTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(_ tokens: Int, at: Date, surface: String = "CLI") -> TokenEvent {
        TokenEvent(tool: .codex, sessionId: "s", project: nil, model: "gpt-5.5",
                   surfaceBucket: surface, startedAt: at, inputTokens: tokens, outputTokens: 0,
                   cacheCreationTokens: 0, cacheReadTokens: 0, recordedAt: at,
                   dedupKey: "s_\(at.timeIntervalSince1970)_\(tokens)")
    }

    private func limit(at: Date) -> Quota429Observation {
        Quota429Observation(sourceFile: "rollout.jsonl", observedAt: at)
    }

    // MARK: The boundary

    func testExactlyFifteenMinutesOldIsNotHistory() {
        XCTAssertFalse(LiveFlush.isHistory(now.addingTimeInterval(-15 * 60), now: now))
    }

    func testOneSecondMoreIsHistory() {
        XCTAssertTrue(LiveFlush.isHistory(now.addingTimeInterval(-15 * 60 - 1), now: now))
    }

    func testNoTimeIsNotHistory() {
        XCTAssertFalse(LiveFlush.isHistory(nil, now: now))
    }

    func testFutureTimeIsNotHistory() {
        XCTAssertFalse(LiveFlush.isHistory(now.addingTimeInterval(3600), now: now))
    }

    func testWindowIsTheWorktreeLiveWindow() {
        XCTAssertEqual(LiveFlush.window, WorktreeRootCache.liveWindow)
    }

    // MARK: Folding one flush

    func testHistoryIsDroppedFromSignalsAndLiveIsKept() {
        let old = now.addingTimeInterval(-3600)
        let flush = LiveFlush(
            events: [event(50_000, at: old), event(40, at: now.addingTimeInterval(-5))],
            observations: [limit(at: old), limit(at: now.addingTimeInterval(-90))], now: now)
        XCTAssertEqual(flush.liveEvents.map(\.inputTokens), [40])
        XCTAssertEqual(flush.liveObservations.map(\.observedAt), [now.addingTimeInterval(-90)])
        XCTAssertEqual(flush.burnTokens, 40)
    }

    func testHistoryOnlyLeavesTheBurnTrackerAlone() {
        let old = now.addingTimeInterval(-3600)
        XCTAssertNil(LiveFlush(events: [event(50_000, at: old)], observations: [], now: now)
            .burnTokens)
        XCTAssertNil(LiveFlush(events: [], observations: [limit(at: old)], now: now).burnTokens,
                     "a discarded limit line alone is history too")
    }

    func testEmptyFlushStillRecordsZero() {
        XCTAssertEqual(LiveFlush(events: [], observations: [], now: now).burnTokens, 0,
                       "a write with no usage and no limit line records zero, as before")
    }

    func testHistoryRequestsWithALiveLimitRecordZero() {
        let flush = LiveFlush(events: [event(50_000, at: now.addingTimeInterval(-3600))],
                              observations: [limit(at: now)], now: now)
        XCTAssertEqual(flush.burnTokens, 0)
        XCTAssertEqual(flush.liveObservations.count, 1)
    }

    /// A copied or re-read line younger than 15 minutes still counts as live (accepted
    /// trade-off, Known gaps): its tokens feed the burn tier and its limit line is kept.
    func testCopiedLineYoungerThanFifteenMinutesStillSignals() {
        let tenMinutesAgo = now.addingTimeInterval(-10 * 60)
        let flush = LiveFlush(events: [event(25_000, at: tenMinutesAgo)],
                              observations: [limit(at: tenMinutesAgo)], now: now)
        XCTAssertEqual(flush.burnTokens, 25_000)
        XCTAssertEqual(flush.liveObservations.count, 1)
    }

    /// A late genuine limit line is not recorded (accepted trade-off, Known gaps).
    func testLimitLineReadMoreThanFifteenMinutesLateIsDropped() {
        let flush = LiveFlush(events: [],
                              observations: [limit(at: now.addingTimeInterval(-16 * 60))],
                              now: now)
        XCTAssertTrue(flush.liveObservations.isEmpty)
    }

    /// The transition the fold exists for: high with live tokens, then a history-only flush after
    /// the burst has left the window must not report the drop; the next live flush does.
    func testHistoryOnlyFlushAfterTheBurnWindowReportsNoCrossing() {
        var tracker = BurnTierTracker()
        XCTAssertTrue(tracker.record(tokens: 10_000, at: now), "none → high")

        let later = now.addingTimeInterval(9 * 60)
        let history = LiveFlush(events: [event(80_000, at: now.addingTimeInterval(-3600))],
                                observations: [], now: later)
        let crossed = history.burnTokens.map { tracker.record(tokens: $0, at: later) } ?? false
        XCTAssertFalse(crossed, "history must not expire the burst and wake a poll")

        var control = BurnTierTracker()
        _ = control.record(tokens: 10_000, at: now)
        XCTAssertTrue(control.record(tokens: 0, at: later),
                      "control: recording zero there is what would have crossed")

        let live = LiveFlush(events: [event(10, at: later)], observations: [], now: later)
        XCTAssertTrue(live.burnTokens.map { tracker.record(tokens: $0, at: later) } ?? false,
                      "the next live flush reports high → none as usual")
    }
}
