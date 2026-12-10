import XCTest
import KvotarCore
@testable import CodexAdapter

/// A sliding not-started weekly replayed end to end: adapter-normalized readings of an
/// identified synthetic account, written through `writePoll`, read by the weekly record, the
/// weekly pace, the discontinuity facts and the notification engine. Every key and figure here
/// is invented.
final class CodexSecondaryPlaceholderStoreTests: XCTestCase {

    private static let isolatedMetadataReader = CodexSQLiteMetadataReader(
        statePath: URL(fileURLWithPath: "/nonexistent/state_5.sqlite"),
        goalsPath: URL(fileURLWithPath: "/nonexistent/goals_1.sqlite")
    )

    private static let week = 604_800
    private static let fiveHours = 18_000
    private static let t0 = 1_890_000_000
    private static let account = AccountKey.identified(
        tool: .codex, userId: "user-synthetic-3b", workspaceId: "ws-synthetic-3b")

    private var dbPath: String!
    private var store: SQLiteStore!

    override func setUpWithError() throws {
        dbPath = NSTemporaryDirectory().appending("kvotar-3b-\(UUID().uuidString).db")
        store = try SQLiteStore(path: dbPath)
    }

    override func tearDown() {
        store = nil
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + s) }
    }

    private func makeAdapter() -> CodexAccountAdapter {
        CodexAccountAdapter(rpc: FakeCodexRPC.failing(),
                            wham: FakeWhamClient.failing(AccountAdapterError.reauthRequired),
                            metadataReader: Self.isolatedMetadataReader)
    }

    private func accountRead() throws -> CodexAccountRead {
        try JSONDecoder().decode(CodexAccountRead.self, from: Data("""
        {"account": {"type": "chatgpt", "email": "user@domain.com", "planType": "plus"}}
        """.utf8))
    }

    /// A stable live five-hour primary and a weekly `(used, reset)`.
    private func rpc(weeklyUsed: Double, weeklyReset: Int) throws -> CodexRateLimits {
        try JSONDecoder().decode(CodexRateLimits.self, from: Data("""
        {"rateLimits": {"limitId": "codex", "planType": "plus",
          "primary": {"windowDurationMins": 300, "usedPercent": 12,
                      "resetsAt": \(Self.t0 + Self.fiveHours - 600)},
          "secondary": {"windowDurationMins": 10080, "usedPercent": \(weeklyUsed),
                        "resetsAt": \(weeklyReset)}}}
        """.utf8))
    }

    private func date(_ epoch: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(epoch)) }

    /// Sliding placeholder weekly for three polls: no weekly record, no weekly pace, no
    /// notification (Window reset on). Then the week genuinely starts with a fixed reset: the
    /// date is kept across polls and exactly one weekly record is written.
    func testSlidingWeeklyRecordsNothingUntilTheWeekReallyStarts() async throws {
        let adapter = makeAdapter()
        try await store.writeSetting(key: NotificationGroup.windowReset.settingsKey, value: "1")
        let presenter = RecordingPresenter()
        let engine = NotificationEngine(store: store, presenter: presenter)

        func poll(_ asked: Int, used: Double, reset: Int) async throws -> QuotaSnapshot {
            let now = date(asked)
            let snap = await adapter.normalize(
                account: try accountRead(),
                rateLimits: try rpc(weeklyUsed: used, weeklyReset: reset),
                now: now, accountKey: Self.account)
            try await store.writePoll(snapshot: snap, now: now)
            let signal = NotificationSignal(
                tool: .codex, state: .healthy, utilizationPct: snap.primaryUsedPct,
                runwayMinutes: nil, resetsAt: snap.primaryResetsAt,
                primaryWindowSeconds: snap.primaryWindowSeconds,
                longLimit: snap.longLimit(now: now),
                weekly: snap.weeklyAssessment(now: now), now: now)
            await engine.evaluateCycle(change: nil, signal: signal, now: now)
            return snap
        }

        for asked in [Self.t0, Self.t0 + 60, Self.t0 + 120] {
            let snap = try await poll(asked, used: 0, reset: asked + Self.week)
            XCTAssertNil(snap.secondaryResetsAt)
            XCTAssertNil(snap.weeklyWindow, "a not-started weekly is no weekly window")
            XCTAssertNil(snap.weeklyAssessment(now: date(asked)), "no weekly pace claim")
            let lookup = try await store.weeklyWindowLookup(
                tool: .codex, account: Self.account, resetNear: date(asked + Self.week))
            XCTAssertEqual(lookup, .none, "the placeholder date wrote no weekly record")
        }
        let afterSliding = try await store.weeklyWindowOfLatestPoll(tool: .codex,
                                                                     account: Self.account)
        XCTAssertNil(afterSliding)

        // The week opens 20 s before this poll; its reset then stands still.
        let start = Self.t0 + 160
        let fixed = start + Self.week
        let opened = try await poll(Self.t0 + 180, used: 0, reset: fixed)
        let openedRecord = try await store.weeklyWindowOfLatestPoll(tool: .codex,
                                                                     account: Self.account)
        let tracked = try await poll(Self.t0 + 240, used: 1, reset: fixed)
        let trackedRecord = try await store.weeklyWindowOfLatestPoll(tool: .codex,
                                                                      account: Self.account)
        XCTAssertEqual(opened.secondaryResetsAt, date(fixed))
        XCTAssertEqual(tracked.secondaryResetsAt, date(fixed), "the genuine date is kept")
        XCTAssertNotNil(openedRecord, "the week that started is recorded")
        XCTAssertEqual(openedRecord?.id, trackedRecord?.id, "one record for both polls")
        XCTAssertEqual(openedRecord?.scheduledResetAt, date(fixed))
        let lookup = try await store.weeklyWindowLookup(tool: .codex, account: Self.account,
                                                        resetNear: date(fixed))
        XCTAssertEqual(lookup.record?.id, openedRecord?.id, "exactly one record matches")

        XCTAssertTrue(presenter.decisions.isEmpty,
                      "nothing is announced — the reset events follow the primary, which held")
    }

    /// A 14-day placeholder, then a seven-day one on the next poll: the width changed, so the
    /// second is judged with no predecessor. Neither poll keeps a date or starts a week.
    func testWidthChangeBetweenPlaceholdersRecordsNoWeek() async throws {
        let adapter = makeAdapter()
        let twoWeeks = 2 * Self.week
        let polls: [(asked: Int, width: Int)] = [(Self.t0, twoWeeks), (Self.t0 + 60, Self.week)]
        for poll in polls {
            let limits = try JSONDecoder().decode(CodexRateLimits.self, from: Data("""
            {"rateLimits": {"limitId": "codex", "planType": "plus",
              "primary": {"windowDurationMins": 300, "usedPercent": 12,
                          "resetsAt": \(Self.t0 + Self.fiveHours - 600)},
              "secondary": {"windowDurationMins": \(poll.width / 60), "usedPercent": 0,
                            "resetsAt": \(poll.asked + poll.width)}}}
            """.utf8))
            let snap = await adapter.normalize(account: try accountRead(), rateLimits: limits,
                                               now: date(poll.asked), accountKey: Self.account)
            try await store.writePoll(snapshot: snap, now: date(poll.asked))
            XCTAssertNil(snap.secondaryResetsAt, "width \(poll.width)")
            XCTAssertNil(snap.weeklyWindow)
        }
        let recorded = try await store.weeklyWindowOfLatestPoll(tool: .codex, account: Self.account)
        XCTAssertNil(recorded, "no week was recorded")
        let lookup = try await store.weeklyWindowLookup(tool: .codex, account: Self.account,
                                                        resetNear: date(Self.t0 + 60 + Self.week))
        XCTAssertEqual(lookup, .none)
    }

    /// The skew × slow-reply matrix through the store: the provider clock 55 s behind or ahead,
    /// the reset computed at send or at the 8 s reply, two polls 60 s apart. No weekly date is
    /// kept and no week is recorded in any case; a genuine 20 s-old start after them is.
    func testSkewedSlowReplyMatrixRecordsNoWeekButAGenuineStartDoes() async throws {
        for skew in [-55, 55] {
            for generatedLate in [false, true] {
                let label = "skew \(skew) s, generated \(generatedLate ? "at reply" : "at send")"
                let dbPath = NSTemporaryDirectory().appending("kvotar-3b-m-\(UUID().uuidString).db")
                defer {
                    for s in ["", "-wal", "-shm"] {
                        try? FileManager.default.removeItem(atPath: dbPath + s)
                    }
                }
                let store = try SQLiteStore(path: dbPath)
                let adapter = makeAdapter()
                let polls: [(sent: Int, received: Int)] = [(Self.t0, Self.t0),
                                                           (Self.t0 + 60, Self.t0 + 68)]
                for poll in polls {
                    let generated = (generatedLate ? poll.received : poll.sent) + skew
                    let snap = await adapter.normalize(
                        account: try accountRead(),
                        rateLimits: try rpc(weeklyUsed: 0, weeklyReset: generated + Self.week),
                        now: date(poll.received), requestedAt: date(poll.sent),
                        accountKey: Self.account)
                    try await store.writePoll(snapshot: snap, now: date(poll.received))
                    XCTAssertNil(snap.secondaryResetsAt, "\(label), sent \(poll.sent)")
                }
                let none = try await store.weeklyWindowOfLatestPoll(tool: .codex,
                                                                    account: Self.account)
                XCTAssertNil(none, "\(label): no week from a sliding placeholder")

                // Positive control: the week opened 20 s before the next request (fast reply).
                let sent = Self.t0 + 120
                let start = sent - 20
                let opened = await adapter.normalize(
                    account: try accountRead(),
                    rateLimits: try rpc(weeklyUsed: 0, weeklyReset: start + Self.week),
                    now: date(sent), requestedAt: date(sent), accountKey: Self.account)
                try await store.writePoll(snapshot: opened, now: date(sent))
                XCTAssertEqual(opened.secondaryResetsAt, date(start + Self.week), label)
                let recorded = try await store.weeklyWindowOfLatestPoll(tool: .codex,
                                                                        account: Self.account)
                XCTAssertNotNil(recorded, "\(label): the genuine start is recorded")
            }
        }
    }

    /// A used live week followed by a sliding zero: the zero carries no reset, so no wrong
    /// `early_reset` is logged against the old week.
    func testUsedWeekThenSlidingZeroLogsNoEarlyReset() async throws {
        let adapter = makeAdapter()
        let liveReset = Self.t0 + 3 * 86_400
        let live = await adapter.normalize(
            account: try accountRead(),
            rateLimits: try rpc(weeklyUsed: 40, weeklyReset: liveReset),
            now: date(Self.t0), accountKey: Self.account)
        let asked = Self.t0 + 60
        let sliding = await adapter.normalize(
            account: try accountRead(),
            rateLimits: try rpc(weeklyUsed: 0, weeklyReset: asked + Self.week),
            now: date(asked), accountKey: Self.account)
        XCTAssertEqual(live.secondaryResetsAt, date(liveReset))
        XCTAssertNil(sliding.secondaryResetsAt)

        let facts = DiscontinuityDetector.detect(previous: live, current: sliding, now: date(asked))
        XCTAssertFalse(facts.contains { $0.eventType == .earlyReset },
                       "a placeholder date must not read as the week resetting early")
    }

    /// Restore before the first poll (accepted gap): `poll_snapshots` keeps no secondary width,
    /// so a restored not-started weekly reads as an unknown reset, not as not started, until the
    /// first successful poll. With both windows not started, the primary keeps its width and
    /// still reads as not started.
    func testRestoreOfANotStartedWeeklyLosesItsWidth() async throws {
        let adapter = makeAdapter()
        let now = date(Self.t0)
        let bothIdle = try JSONDecoder().decode(CodexRateLimits.self, from: Data("""
        {"rateLimits": {"limitId": "codex", "planType": "plus",
          "primary": {"windowDurationMins": 300, "usedPercent": 0,
                      "resetsAt": \(Self.t0 + Self.fiveHours)},
          "secondary": {"windowDurationMins": 10080, "usedPercent": 0,
                        "resetsAt": \(Self.t0 + Self.week)}}}
        """.utf8))
        let live = await adapter.normalize(account: try accountRead(), rateLimits: bothIdle,
                                           now: now, accountKey: Self.account)
        XCTAssertTrue(live.primaryWindowIsUnanchored)
        XCTAssertTrue(live.secondaryWindowIsUnanchored)
        try await store.writePoll(snapshot: live, now: now)

        let read = try await store.readLatestPollSnapshot(tool: .codex, account: Self.account)
        let restored = try XCTUnwrap(read).snapshot
        XCTAssertTrue(restored.primaryWindowIsUnanchored, "the primary width is stored")
        XCTAssertEqual(restored.secondaryUsedPct, 0)
        XCTAssertNil(restored.secondaryResetsAt)
        XCTAssertNil(restored.secondaryWindowSeconds, "no secondary width is stored")
        XCTAssertFalse(restored.secondaryWindowIsUnanchored,
                       "never inferred from a zero: an unknown reset until the first poll")
    }
}

/// Collects delivered notifications for assertion (the Core suite's presenter is not reachable).
private final class RecordingPresenter: NotificationPresenter, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [NotificationDecision] = []
    func present(_ decision: NotificationDecision) async {
        lock.withLock { stored.append(decision) }
    }
    var decisions: [NotificationDecision] { lock.withLock { stored } }
}
