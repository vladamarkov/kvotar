import XCTest
import KvotarCore
@testable import CodexAdapter

/// The main secondary window (the weekly on Plus / Pro / Business) gets the primary's placeholder
/// rule: while it sits at 0 % and has not started, the provider can send `reset = asked + width`,
/// recomputed on every request, and that reset is dropped. The captured fixtures carry no
/// not-started main secondary, so these payloads simulate the reported shape on both transports.
final class CodexSecondaryPlaceholderTests: XCTestCase {

    private static let isolatedMetadataReader = CodexSQLiteMetadataReader(
        statePath: URL(fileURLWithPath: "/nonexistent/state_5.sqlite"),
        goalsPath: URL(fileURLWithPath: "/nonexistent/goals_1.sqlite")
    )

    private static let week = 604_800
    private static let fiveHours = 18_000
    private static let t0 = 1_890_000_000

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

    /// One window: `used`, `reset` (epoch seconds), width in seconds.
    private typealias W = (used: Double, reset: Int, width: Int)

    private func rpc(primary: W, secondary: W) throws -> CodexRateLimits {
        try JSONDecoder().decode(CodexRateLimits.self, from: Data("""
        {"rateLimits": {"limitId": "codex", "planType": "plus",
          "primary": {"windowDurationMins": \(primary.width / 60), "usedPercent": \(primary.used),
                      "resetsAt": \(primary.reset)},
          "secondary": {"windowDurationMins": \(secondary.width / 60),
                        "usedPercent": \(secondary.used), "resetsAt": \(secondary.reset)}}}
        """.utf8))
    }

    private func wham(primary: W, secondary: W) throws -> CodexWhamUsage {
        try CodexWhamUsage.decode(from: Data("""
        {"plan_type": "plus", "rate_limit": {"allowed": true, "limit_reached": false,
          "primary_window": {"limit_window_seconds": \(primary.width),
                             "used_percent": \(primary.used), "reset_at": \(primary.reset)},
          "secondary_window": {"limit_window_seconds": \(secondary.width),
                               "used_percent": \(secondary.used), "reset_at": \(secondary.reset)}}}
        """.utf8))
    }

    private func date(_ epoch: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(epoch)) }

    /// A live five-hour primary that started an hour before `t0`.
    private func livePrimary() -> W { (12, Self.t0 + Self.fiveHours - 3_600, Self.fiveHours) }

    // MARK: B1 / B2 — the sliding weekly placeholder, both transports

    func testRPCSecondaryPlaceholderDropsResetEveryPoll() async throws {
        let adapter = makeAdapter()
        for asked in [Self.t0, Self.t0 + 60, Self.t0 + 125] {
            let snap = await adapter.normalize(
                account: try accountRead(),
                rateLimits: try rpc(primary: livePrimary(),
                                    secondary: (0, asked + Self.week, Self.week)),
                now: date(asked))
            XCTAssertNil(snap.secondaryResetsAt, "a weekly that has not started has no reset")
            XCTAssertEqual(snap.secondaryUsedPct, 0, "0 % is true and kept")
            XCTAssertEqual(snap.secondaryWindowSeconds, Self.week, "the width is kept")
            XCTAssertTrue(snap.secondaryWindowIsUnanchored)
            XCTAssertEqual(snap.primaryResetsAt, date(livePrimary().reset),
                           "the live primary keeps its own reset")
        }
    }

    func testWhamSecondaryPlaceholderDropsResetEveryPoll() async throws {
        let adapter = makeAdapter()
        for asked in [Self.t0, Self.t0 + 60, Self.t0 + 125] {
            let snap = await adapter.normalize(
                wham: try wham(primary: livePrimary(),
                               secondary: (0, asked + Self.week, Self.week)),
                now: date(asked))
            XCTAssertNil(snap.secondaryResetsAt)
            XCTAssertEqual(snap.secondaryUsedPct, 0)
            XCTAssertEqual(snap.secondaryWindowSeconds, Self.week)
            XCTAssertTrue(snap.secondaryWindowIsUnanchored)
            XCTAssertNil(snap.longLimit(.secondary, now: date(asked)),
                         "no reset, so no pace claim on the weekly")
        }
    }

    // MARK: B3 — a genuine weekly start after a placeholder poll keeps its reset

    func testGenuineWeeklyStartAfterAPlaceholderKeepsItsReset() async throws {
        let adapter = makeAdapter()
        let first = await adapter.normalize(
            account: try accountRead(),
            rateLimits: try rpc(primary: livePrimary(),
                                secondary: (0, Self.t0 + Self.week, Self.week)),
            now: date(Self.t0))
        XCTAssertNil(first.secondaryResetsAt)

        // The week opened 20 s before this poll: its reset is fixed, so `reset − asked` shrank
        // by 20 s against the placeholder before it.
        let asked = Self.t0 + 60
        let start = asked - 20
        let second = await adapter.normalize(
            account: try accountRead(),
            rateLimits: try rpc(primary: livePrimary(),
                                secondary: (0, start + Self.week, Self.week)),
            now: date(asked))
        XCTAssertEqual(second.secondaryResetsAt, date(start + Self.week),
                       "the drift tells a genuine start from the placeholder")
        XCTAssertFalse(second.secondaryWindowIsUnanchored)
    }

    // MARK: B4 — what is not placeholder-shaped keeps its reset

    func testUsedOrNotOneWidthOutKeepsTheReset() async throws {
        let adapter = makeAdapter()
        let used = await adapter.normalize(
            account: try accountRead(),
            rateLimits: try rpc(primary: livePrimary(),
                                secondary: (3, Self.t0 + Self.week, Self.week)),
            now: date(Self.t0))
        XCTAssertEqual(used.secondaryResetsAt, date(Self.t0 + Self.week), "3 % used is a live week")

        let midWeek = await adapter.normalize(
            wham: try wham(primary: livePrimary(),
                           secondary: (0, Self.t0 + 3 * 86_400, Self.week)),
            now: date(Self.t0 + 60))
        XCTAssertEqual(midWeek.secondaryResetsAt, date(Self.t0 + 3 * 86_400),
                       "a reset three days out is a real week, even at 0 %")
        XCTAssertFalse(midWeek.secondaryWindowIsUnanchored)
    }

    // MARK: B5 — the two windows keep separate evidence

    /// A placeholder primary and a placeholder secondary, then a poll where only the secondary
    /// starts (20 s drift) and the primary stays a placeholder: each is judged on its own pair.
    func testPrimaryAndSecondaryAnchorsAreIndependent() async throws {
        let adapter = makeAdapter()
        _ = await adapter.normalize(
            account: try accountRead(),
            rateLimits: try rpc(primary: (0, Self.t0 + Self.fiveHours, Self.fiveHours),
                                secondary: (0, Self.t0 + Self.week, Self.week)),
            now: date(Self.t0))
        let asked = Self.t0 + 60
        let snap = await adapter.normalize(
            account: try accountRead(),
            rateLimits: try rpc(primary: (0, asked + Self.fiveHours, Self.fiveHours),
                                secondary: (0, asked - 20 + Self.week, Self.week)),
            now: date(asked))
        XCTAssertTrue(snap.primaryWindowIsUnanchored, "the primary is still a placeholder")
        XCTAssertEqual(snap.secondaryResetsAt, date(asked - 20 + Self.week),
                       "the secondary started, judged against its own predecessor")

        // And the other way round: the primary starts while the weekly stays a placeholder.
        let other = makeAdapter()
        _ = await other.normalize(
            wham: try wham(primary: (0, Self.t0 + Self.fiveHours, Self.fiveHours),
                           secondary: (0, Self.t0 + Self.week, Self.week)),
            now: date(Self.t0))
        let flipped = await other.normalize(
            wham: try wham(primary: (0, asked - 20 + Self.fiveHours, Self.fiveHours),
                           secondary: (0, asked + Self.week, Self.week)),
            now: date(asked))
        XCTAssertEqual(flipped.primaryResetsAt, date(asked - 20 + Self.fiveHours))
        XCTAssertTrue(flipped.secondaryWindowIsUnanchored)
    }

    /// A live primary between two placeholder secondaries does not clear the secondary's pair:
    /// one slot per window, so a primary that is not a candidate leaves the weekly's evidence.
    func testLivePrimaryDoesNotClearTheSecondaryPair() async throws {
        let adapter = makeAdapter()
        _ = await adapter.normalize(
            account: try accountRead(),
            rateLimits: try rpc(primary: livePrimary(),
                                secondary: (0, Self.t0 + Self.week, Self.week)),
            now: date(Self.t0))
        let asked = Self.t0 + 60
        let snap = await adapter.normalize(
            account: try accountRead(),
            rateLimits: try rpc(primary: livePrimary(),
                                secondary: (0, asked - 20 + Self.week, Self.week)),
            now: date(asked))
        XCTAssertEqual(snap.secondaryResetsAt, date(asked - 20 + Self.week))
    }

    // MARK: B5b — same owner, RPC then wham: one pair for both transports

    /// A 20 s drift inside the 60 s band: retained, the wham reading is a genuine start; a fresh
    /// adapter with no predecessor would drop it.
    func testSameOwnerRPCThenWhamKeepsTheSecondaryPair() async throws {
        let adapter = makeAdapter()
        _ = await adapter.normalize(
            account: try accountRead(),
            rateLimits: try rpc(primary: livePrimary(),
                                secondary: (0, Self.t0 + Self.week, Self.week)),
            now: date(Self.t0))
        let asked = Self.t0 + 60
        let payload = try wham(primary: livePrimary(),
                               secondary: (0, asked - 20 + Self.week, Self.week))
        let retained = await adapter.normalize(wham: payload, now: date(asked))
        XCTAssertEqual(retained.secondaryResetsAt, date(asked - 20 + Self.week),
                       "the RPC poll's pair is compared on the wham poll")

        let fresh = await makeAdapter().normalize(wham: payload, now: date(asked))
        XCTAssertNil(fresh.secondaryResetsAt,
                     "with no predecessor the two-clause rule drops it: the contrast case")
    }

    // MARK: A slow reply is no evidence of a start

    /// Two placeholders generated 60 s apart; the second reply arrives 8 s after it was sent.
    /// Judged from the time the request was sent, both are the placeholder — whether the provider
    /// computed it as the request arrived or as the reply left.
    func testDelayedReplyOfTwoPlaceholdersStaysUnanchored() async throws {
        for generatedLate in [false, true] {
            let adapter = makeAdapter()
            _ = await adapter.normalize(
                wham: try wham(primary: livePrimary(),
                               secondary: (0, Self.t0 + Self.week, Self.week)),
                now: date(Self.t0), requestedAt: date(Self.t0))
            let sent = Self.t0 + 60
            let received = sent + 8
            let generated = generatedLate ? received : sent
            let snap = await adapter.normalize(
                wham: try wham(primary: livePrimary(),
                               secondary: (0, generated + Self.week, Self.week)),
                now: date(received), requestedAt: date(sent))
            XCTAssertNil(snap.secondaryResetsAt, "generated late: \(generatedLate)")
            XCTAssertTrue(snap.secondaryWindowIsUnanchored)
        }
    }

    /// The provider computes its placeholder at an unknown instant between the request sent and
    /// the reply read, on a clock that may be off. The matrix: its clock 55 s behind or ahead ×
    /// the reset computed as the request arrives or as the 8 s reply leaves; two polls 60 s apart,
    /// the first answered at once. Every case stays unanchored, on the primary and the weekly.
    func testSkewedClockAndSlowReplyMatrixStaysUnanchored() async throws {
        for skew in [-55, 55] {
            for generatedLate in [false, true] {
                let label = "skew \(skew) s, generated \(generatedLate ? "at reply" : "at send")"
                let adapter = makeAdapter()
                let first = await adapter.normalize(
                    wham: try wham(primary: (0, Self.t0 + skew + Self.fiveHours, Self.fiveHours),
                                   secondary: (0, Self.t0 + skew + Self.week, Self.week)),
                    now: date(Self.t0), requestedAt: date(Self.t0))
                XCTAssertTrue(first.primaryWindowIsUnanchored, label)
                XCTAssertTrue(first.secondaryWindowIsUnanchored, label)
                let sent = Self.t0 + 60
                let received = sent + 8
                let generated = (generatedLate ? received : sent) + skew
                let second = await adapter.normalize(
                    wham: try wham(primary: (0, generated + Self.fiveHours, Self.fiveHours),
                                   secondary: (0, generated + Self.week, Self.week)),
                    now: date(received), requestedAt: date(sent))
                XCTAssertTrue(second.primaryWindowIsUnanchored, label)
                XCTAssertNil(second.primaryResetsAt, label)
                XCTAssertNil(second.secondaryResetsAt, label)
                XCTAssertTrue(second.secondaryWindowIsUnanchored, label)
            }
        }
    }

    /// The same 8 s delay on the primary, through the shared classify step.
    func testDelayedReplyKeepsThePrimaryPlaceholderUnanchored() async throws {
        let adapter = makeAdapter()
        _ = await adapter.normalize(
            account: try accountRead(),
            rateLimits: try rpc(primary: (0, Self.t0 + Self.fiveHours, Self.fiveHours),
                                secondary: (3, Self.t0 + 86_400, Self.week)),
            now: date(Self.t0), requestedAt: date(Self.t0))
        let sent = Self.t0 + 60
        let snap = await adapter.normalize(
            account: try accountRead(),
            rateLimits: try rpc(primary: (0, sent + Self.fiveHours, Self.fiveHours),
                                secondary: (3, Self.t0 + 86_400, Self.week)),
            now: date(sent + 8), requestedAt: date(sent))
        XCTAssertTrue(snap.primaryWindowIsUnanchored)
    }

    /// A genuine 20 s-old start still keeps its date with a fast reply, and with an 8 s reply too:
    /// 20 s of drift is more than the delay can explain.
    func testGenuineStartKeepsItsDateWithAFastOrSlowReply() async throws {
        for delay in [0, 8] {
            let adapter = makeAdapter()
            _ = await adapter.normalize(
                wham: try wham(primary: livePrimary(),
                               secondary: (0, Self.t0 + Self.week, Self.week)),
                now: date(Self.t0), requestedAt: date(Self.t0))
            let sent = Self.t0 + 60
            let start = sent - 20
            let snap = await adapter.normalize(
                wham: try wham(primary: livePrimary(),
                               secondary: (0, start + Self.week, Self.week)),
                now: date(sent + delay), requestedAt: date(sent))
            XCTAssertEqual(snap.secondaryResetsAt, date(start + Self.week), "delay \(delay) s")
        }
    }

    // MARK: A change of width is a different window

    func testWidthChangeIsNoPredecessor() async throws {
        let adapter = makeAdapter()
        let twoWeeks = 2 * Self.week
        let first = await adapter.normalize(
            account: try accountRead(),
            rateLimits: try rpc(primary: livePrimary(),
                                secondary: (0, Self.t0 + twoWeeks, twoWeeks)),
            now: date(Self.t0))
        let asked = Self.t0 + 60
        let second = await adapter.normalize(
            account: try accountRead(),
            rateLimits: try rpc(primary: livePrimary(),
                                secondary: (0, asked + Self.week, Self.week)),
            now: date(asked))
        XCTAssertNil(first.secondaryResetsAt)
        XCTAssertNil(second.secondaryResetsAt,
                     "a seven-day width after a 14-day one is a first observation, not drift")
    }

    // MARK: The classify step itself

    func testClassifyRecordsOnlyAfterAPlaceholderShapedReading() {
        var slot: CodexAccountAdapter.AnchorSlot?
        let now = date(Self.t0)
        XCTAssertTrue(CodexAccountAdapter.classifyWindow(
            usedPct: 0, resetsAt: date(Self.t0 + Self.week), windowSeconds: Self.week,
            now: now, slot: &slot))
        XCTAssertEqual(slot?.resetsAt, date(Self.t0 + Self.week))

        XCTAssertFalse(CodexAccountAdapter.classifyWindow(
            usedPct: 4, resetsAt: date(Self.t0 + Self.week), windowSeconds: Self.week,
            now: now, slot: &slot))
        XCTAssertNil(slot, "a live reading clears the pair")

        _ = CodexAccountAdapter.classifyWindow(
            usedPct: 0, resetsAt: date(Self.t0 + Self.week), windowSeconds: Self.week,
            now: now, slot: &slot)
        XCTAssertFalse(CodexAccountAdapter.classifyWindow(
            usedPct: nil, resetsAt: nil, windowSeconds: nil, now: now, slot: &slot))
        XCTAssertNil(slot, "a window the provider did not send clears the pair")
    }
}
