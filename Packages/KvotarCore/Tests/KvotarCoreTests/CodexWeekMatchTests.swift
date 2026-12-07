import XCTest
@testable import KvotarCore

/// Matching a saved Codex week to a recorded weekly window, and what the history request still
/// asks for (docs/spec/usage-breakdown.md, "Weeks and their two ends", "When it is asked"). Pure;
/// every id and date is invented.
final class CodexWeekMatchTests: XCTestCase {

    private let account = AccountKey.identified(tool: .codex, userId: "user-synthetic-0001",
                                                workspaceId: "00000000-0000-4000-8000-0000000000a1")
    private let week: TimeInterval = 604_800
    private let reset = Date(timeIntervalSince1970: 1_794_387_600)   // a Wednesday, 09:00 UTC

    private func record(_ id: Int64, reset: Date, width: Int? = 604_800,
                        observedEnd: Date? = nil) -> SQLiteStore.WeeklyWindowRecord {
        SQLiteStore.WeeklyWindowRecord(
            id: id, tool: .codex, account: account, scheduledResetAt: reset,
            earliestResetAt: reset, providerStartedAt: nil, windowSeconds: width,
            firstSeenAt: reset.addingTimeInterval(-week), lastSeenAt: reset.addingTimeInterval(-60),
            lastUsedPct: 40, lastUsedAt: reset.addingTimeInterval(-60), observedEndAt: observedEnd)
    }

    private func report(_ id: String = "p1", start: Date?, end: Date?, width: Int? = 604_800,
                        complete: Bool? = true) -> CodexWeekReport {
        CodexWeekReport(periodId: id, plan: "plus", startsAt: start, endsAt: end,
                        windowSeconds: width, usedBasisPoints: 2_212.4, hasSurfaceGroup: true,
                        rows: [.init(key: "cli", basisPoints: 2_212.4)],
                        accountingComplete: complete, dataAsOf: end, approximate: true,
                        coverageComplete: true, readAt: (end ?? reset).addingTimeInterval(86_400))
    }

    /// 60 seconds matches, 61 does not.
    func testSixtySecondsMatchesAndSixtyOneDoesNot() {
        let window = record(1, reset: reset)
        let at60 = report(start: reset.addingTimeInterval(-week + 60), end: reset)
        let at61 = report(start: reset.addingTimeInterval(-week + 61), end: reset)
        XCTAssertEqual(CodexWeekMatch.report(for: window, among: [at60], records: [window]),
                       .matched(at60))
        XCTAssertEqual(CodexWeekMatch.report(for: window, among: [at61], records: [window]),
                       .noReport)
    }

    /// A second record within 60 seconds, outside the adjoining pair, makes it ambiguous.
    func testASecondRecordWithinTheToleranceIsAmbiguous() {
        let window = record(1, reset: reset)
        let other = record(2, reset: reset.addingTimeInterval(45))
        let r = report(start: reset.addingTimeInterval(-week), end: reset)
        XCTAssertEqual(CodexWeekMatch.report(for: window, among: [r], records: [window, other]),
                       .ambiguous)
    }

    /// Another width does not match, nor a period that is not week-wide, nor a record that is.
    func testAnotherWidthDoesNotMatch() {
        let window = record(1, reset: reset, width: 18_000)
        let r = report(start: reset.addingTimeInterval(-week), end: reset)
        XCTAssertEqual(CodexWeekMatch.report(for: window, among: [r], records: [window]), .noReport)
        let weekly = record(2, reset: reset)
        let short = report(start: reset.addingTimeInterval(-18_000), end: reset, width: 18_000)
        XCTAssertEqual(CodexWeekMatch.report(for: weekly, among: [short], records: [weekly]),
                       .noReport)
        // A record that reports no width counts as a week.
        let noWidth = record(3, reset: reset, width: nil)
        XCTAssertEqual(CodexWeekMatch.report(for: noWidth, among: [r], records: [noWidth]),
                       .matched(r))
    }

    /// Another account's record is never in the list the store reads, so the week is not found.
    func testAnotherAccountsRecordsAreNotConsidered() {
        let window = record(1, reset: reset)
        let r = report(start: reset.addingTimeInterval(-week), end: reset)
        XCTAssertEqual(CodexWeekMatch.report(for: window, among: [r], records: []), .noReport)
    }

    /// A week cut short (Wednesday's early reset) is matched by its scheduled end: start plus
    /// width, not the end OpenAI reported.
    func testAWeekCutShortIsMatchedByItsScheduledEnd() {
        let earlyEnd = reset.addingTimeInterval(-4 * 86_400)
        let window = record(1, reset: reset, observedEnd: earlyEnd)
        let r = report(start: reset.addingTimeInterval(-week), end: earlyEnd)
        XCTAssertEqual(CodexWeekMatch.report(for: window, among: [r], records: [window]),
                       .matched(r))
        // With no start, its own end is used, which then names the early end.
        let noStart = report(start: nil, end: earlyEnd)
        XCTAssertEqual(CodexWeekMatch.report(for: window, among: [noStart], records: [window]),
                       .noReport)
    }

    /// What is missing: no matching report; a matched unfinished one; with no adjoining record,
    /// no report ending at this week's start; an older report does not count; an unfinished
    /// report that ended at most seven days ago is still asked for.
    func testWhatIsMissing() {
        let previous = record(1, reset: reset)
        let now = reset.addingTimeInterval(2 * 86_400)
        let complete = report(start: reset.addingTimeInterval(-week), end: reset)
        let unfinished = report(start: reset.addingTimeInterval(-week), end: reset, complete: false)
        XCTAssertTrue(CodexWeekMatch.missing(previous: previous, reports: [], records: [previous],
                                             thisWeekStart: reset, now: now))
        XCTAssertFalse(CodexWeekMatch.missing(previous: previous, reports: [complete],
                                              records: [previous], thisWeekStart: reset, now: now))
        XCTAssertTrue(CodexWeekMatch.missing(previous: previous, reports: [unfinished],
                                             records: [previous], thisWeekStart: reset, now: now))
        // An unfinished week stays asked for until seven days after its end.
        XCTAssertTrue(CodexWeekMatch.missing(previous: nil, reports: [unfinished], records: [],
                                             thisWeekStart: reset,
                                             now: reset.addingTimeInterval(6 * 86_400)))
        XCTAssertFalse(CodexWeekMatch.missing(previous: nil, reports: [unfinished], records: [],
                                              thisWeekStart: reset,
                                              now: reset.addingTimeInterval(7 * 86_400 + 1)))

        // No adjoining record: only a report whose reported end is this week's start closes it.
        XCTAssertTrue(CodexWeekMatch.missing(previous: nil, reports: [], records: [],
                                             thisWeekStart: reset, now: now))
        XCTAssertFalse(CodexWeekMatch.missing(previous: nil, reports: [complete], records: [],
                                              thisWeekStart: reset, now: now))
        // The two-report case: the only saved report started on the 4th, is seven days wide and
        // reports its end on the 8th (its scheduled end is the 11th); this week starts on the 11th.
        let fourth = reset.addingTimeInterval(-week)
        let cutShort = report("older", start: fourth, end: fourth.addingTimeInterval(4 * 86_400))
        XCTAssertTrue(CodexWeekMatch.missing(previous: nil, reports: [cutShort], records: [],
                                             thisWeekStart: reset, now: now),
                      "an older report does not close the gate")
        let eleventh = report("newer", start: fourth.addingTimeInterval(4 * 86_400), end: reset)
        XCTAssertFalse(CodexWeekMatch.missing(previous: nil, reports: [cutShort, eleventh],
                                              records: [], thisWeekStart: reset, now: now))
    }

    /// An ambiguous match closes the gate before anything else, also when the week it would
    /// match is unfinished and recent.
    func testAnAmbiguousMatchAsksForNothingEvenWhenUnfinished() {
        let previous = record(1, reset: reset)
        let twin = record(2, reset: reset.addingTimeInterval(30))
        let now = reset.addingTimeInterval(2 * 86_400)
        let unfinished = report(start: reset.addingTimeInterval(-week), end: reset, complete: false)
        XCTAssertFalse(CodexWeekMatch.missing(previous: previous, reports: [unfinished],
                                              records: [previous, twin], thisWeekStart: reset,
                                              now: now))
        XCTAssertFalse(CodexWeekMatch.missing(previous: nil, reports: [unfinished],
                                              records: [previous, twin], thisWeekStart: reset,
                                              now: now))
    }

    /// The gate's sampled parts: open only when every one allows it.
    func testTheGate() {
        let open = CodexHistoryGate(identified: true, bound: true, pollSucceeded: true,
                                    holdPending: false, refusedRecently: false, busy: false,
                                    hasStore: true)
        XCTAssertTrue(open.open)
        XCTAssertNil(open.closedReason)
        let closers: [WritableKeyPath<CodexHistoryGate, Bool>: Bool] = [
            \.identified: false, \.bound: false, \.pollSucceeded: false, \.holdPending: true,
            \.refusedRecently: true, \.busy: true, \.hasStore: false,
        ]
        for (path, value) in closers {
            var gate = open
            gate[keyPath: path] = value
            XCTAssertFalse(gate.open)
            XCTAssertNotNil(gate.closedReason)
        }
    }
}
