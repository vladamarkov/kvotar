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

    /// The gate's answer through the same choice the screen makes, with no current record and
    /// this week starting at `thisWeekStart`.
    private func missing(reports: [CodexWeekReport], records: [SQLiteStore.WeeklyWindowRecord],
                         thisWeekStart: Date, now: Date) -> Bool {
        let choice = CodexWeekMatch.lastWeek(
            current: nil, readingReset: thisWeekStart.addingTimeInterval(week), records: records,
            reports: reports, thisWeekStart: thisWeekStart, now: now)
        return CodexWeekMatch.missing(choice: choice, reports: reports, records: records, now: now)
    }

    /// What is missing: no matching report; a matched unfinished one; with no record, no saved
    /// week at all; an unfinished report that ended at most seven days ago is still asked for.
    func testWhatIsMissing() {
        let previous = record(1, reset: reset)
        let now = reset.addingTimeInterval(2 * 86_400)
        let complete = report(start: reset.addingTimeInterval(-week), end: reset)
        let unfinished = report(start: reset.addingTimeInterval(-week), end: reset, complete: false)
        XCTAssertTrue(missing(reports: [], records: [previous], thisWeekStart: reset, now: now))
        XCTAssertFalse(missing(reports: [complete], records: [previous], thisWeekStart: reset,
                               now: now))
        XCTAssertTrue(missing(reports: [unfinished], records: [previous], thisWeekStart: reset,
                              now: now))
        // An unfinished week stays asked for until seven days after its end.
        XCTAssertTrue(missing(reports: [unfinished], records: [], thisWeekStart: reset,
                              now: reset.addingTimeInterval(6 * 86_400)))
        XCTAssertFalse(missing(reports: [unfinished], records: [], thisWeekStart: reset,
                               now: reset.addingTimeInterval(7 * 86_400 + 1)))

        // No record: nothing saved asks; a complete saved week closes it.
        XCTAssertTrue(missing(reports: [], records: [], thisWeekStart: reset, now: now))
        XCTAssertFalse(missing(reports: [complete], records: [], thisWeekStart: reset, now: now))
        // A week cut short: the only saved report started on the 4th, is seven days wide and
        // reports its end on the 8th (its scheduled end is the 11th); this week starts on the
        // 11th. It is the newest week OpenAI knows of, and complete, so nothing is missing.
        let fourth = reset.addingTimeInterval(-week)
        let cutShort = report("older", start: fourth, end: fourth.addingTimeInterval(4 * 86_400))
        XCTAssertFalse(missing(reports: [cutShort], records: [], thisWeekStart: reset, now: now),
                       "the newest known week, complete, closes the gate")
        let eleventh = report("newer", start: fourth.addingTimeInterval(4 * 86_400), end: reset)
        XCTAssertFalse(missing(reports: [cutShort, eleventh], records: [], thisWeekStart: reset,
                               now: now))
    }

    /// An ambiguous match closes the gate before anything else, also when the week it would
    /// match is unfinished and recent.
    func testAnAmbiguousMatchAsksForNothingEvenWhenUnfinished() {
        let previous = record(1, reset: reset)
        let twin = record(2, reset: reset.addingTimeInterval(30))
        let now = reset.addingTimeInterval(2 * 86_400)
        let unfinished = report(start: reset.addingTimeInterval(-week), end: reset, complete: false)
        XCTAssertFalse(missing(reports: [unfinished], records: [previous, twin],
                               thisWeekStart: reset, now: now))
        let choice = CodexWeekMatch.lastWeek(
            current: nil, readingReset: reset.addingTimeInterval(week),
            records: [previous, twin], reports: [unfinished], thisWeekStart: reset, now: now)
        XCTAssertEqual(CodexWeekMatch.need(choice: choice, reports: [unfinished],
                                           records: [previous, twin], now: now), .ambiguous)
    }

    // MARK: - Codex's `Last week` across a gap (Decided 32)

    // A synthetic account with the real shape of gapped weeks: W1 18 Nov 09:43 → 25 Nov 09:43,
    // W2 25 Nov 15:41 → 2 Dec 15:41, this week 3 Dec 08:52 → 10 Dec 08:52.
    private func d(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
    private var w1Start: Date { d("2026-11-18T09:43:00Z") }
    private var w1End: Date { d("2026-11-25T09:43:00Z") }
    private var w2Start: Date { d("2026-11-25T15:41:00Z") }
    private var w2End: Date { d("2026-12-02T15:41:00Z") }
    private var thisStart: Date { d("2026-12-03T08:52:00Z") }
    private var thisReset: Date { d("2026-12-10T08:52:00Z") }
    private var gapNow: Date { d("2026-12-08T12:00:00Z") }

    private func choose(current: SQLiteStore.WeeklyWindowRecord? = nil,
                        records: [SQLiteStore.WeeklyWindowRecord] = [],
                        reports: [CodexWeekReport] = [], now: Date? = nil)
        -> CodexWeekMatch.LastWeekChoice {
        CodexWeekMatch.lastWeek(current: current, readingReset: thisReset, records: records,
                                reports: reports, thisWeekStart: thisStart, now: now ?? gapNow)
    }

    private func need(records: [SQLiteStore.WeeklyWindowRecord] = [],
                      reports: [CodexWeekReport] = [], now: Date) -> CodexWeekMatch.Need {
        CodexWeekMatch.need(choice: choose(records: records, reports: reports, now: now),
                            reports: reports, records: records, now: now)
    }

    private func dated(_ choice: CodexWeekMatch.LastWeekChoice) -> DateInterval? {
        guard case .week(let week) = choice, case .interval(let dates) = week.bounds else {
            return nil
        }
        return dates
    }

    private func picked(_ choice: CodexWeekMatch.LastWeekChoice) -> CodexWeekMatch.LastWeek? {
        if case .week(let week) = choice { return week }
        return nil
    }

    /// The choice picks OpenAI's previous week across the gap, from a report alone or a record.
    func testLastWeekIsTheNewestFinishedWeek() {
        let r1 = report("w1", start: w1Start, end: w1End)
        let r2 = report("w2", start: w2Start, end: w2End)
        let rec1 = record(11, reset: w1End)
        let rec2 = record(12, reset: w2End)

        // No record: OpenAI's report alone names the week, with its own dates.
        let reportOnly = choose(reports: [r1, r2])
        XCTAssertEqual(dated(reportOnly), DateInterval(start: w2Start, end: w2End))
        XCTAssertEqual(picked(reportOnly)?.report, r2)
        XCTAssertNil(picked(reportOnly)?.record)
        // A record of W2 and its report: the record's bounds, with the report.
        let recorded = choose(records: [rec2], reports: [r2])
        XCTAssertEqual(dated(recorded), DateInterval(start: w2Start, end: w2End))
        XCTAssertEqual(picked(recorded)?.record, rec2)
        XCTAssertEqual(picked(recorded)?.report, r2)
        // A record of W1 and a report of W2: the newer week, from the report.
        let newerReport = choose(records: [rec1], reports: [r2])
        XCTAssertEqual(picked(newerReport)?.report, r2)
        XCTAssertNil(picked(newerReport)?.record)
        // A record of W2 and a report of W1 only: the record, with no report.
        let newerRecord = choose(records: [rec2], reports: [r1])
        XCTAssertEqual(picked(newerRecord)?.record, rec2)
        XCTAssertNil(picked(newerRecord)?.report)
        // Nothing known.
        XCTAssertEqual(choose(), .none)
        // A report ending more than 60 s into this week is not a previous week.
        let late = report("late", start: d("2026-11-26T08:53:01Z"),
                          end: d("2026-12-03T08:53:01Z"))
        XCTAssertEqual(choose(reports: [late]), .none)
        // A report that matches the current record is this week's, not a previous one.
        let current = record(13, reset: thisReset)
        let thisWeeks = report("now", start: thisStart, end: d("2026-12-03T08:52:30Z"),
                               complete: false)
        XCTAssertEqual(choose(current: current, records: [current], reports: [thisWeeks]), .none)
    }

    /// A record counts only once it has finished: an old record whose scheduled reset is still
    /// ahead (its replacement's write failed, so no end was observed) never displaces an older,
    /// finished week.
    func testAnUnfinishedRecordIsNotAPreviousWeek() {
        let rec2 = record(12, reset: w2End)
        let r2 = report("w2", start: w2Start, end: w2End)
        let replaced = record(14, reset: d("2026-12-09T08:00:00Z"))
        let early = d("2026-12-04T12:00:00Z")
        let choice = choose(records: [rec2, replaced], reports: [r2], now: early)
        XCTAssertEqual(picked(choice)?.record, rec2)
        XCTAssertEqual(picked(choice)?.report, r2)
        XCTAssertEqual(CodexWeekMatch.need(choice: choice, reports: [r2],
                                           records: [rec2, replaced], now: early),
                       .nothingMissing)
        // Once it has an observed end it has finished, and it is the newest.
        let ended = SQLiteStore.WeeklyWindowRecord(
            id: 14, tool: .codex, account: account, scheduledResetAt: replaced.scheduledResetAt,
            earliestResetAt: replaced.earliestResetAt, providerStartedAt: nil,
            windowSeconds: 604_800, firstSeenAt: replaced.firstSeenAt,
            lastSeenAt: replaced.lastSeenAt, lastUsedPct: 40, lastUsedAt: replaced.lastSeenAt,
            observedEndAt: thisStart)
        XCTAssertEqual(picked(choose(records: [rec2, ended], reports: [r2], now: early))?.record,
                       ended)
    }

    /// The record of the current week, found by its reset but not linked to a restored poll
    /// (the store's lookup then gives no current record): a report that starts 30 s before this
    /// week and ends 20 s into it matches that record. The record is this week's, not an older
    /// one whose write was lost, so the report is not taken as `Last week`.
    func testAReportMatchingTheCurrentResetIsNeverLastWeekEvenUnlinked() {
        let currentRecord = record(20, reset: thisReset)
        let straddling = report("this", start: thisStart.addingTimeInterval(-30),
                                end: thisStart.addingTimeInterval(20))
        let choice = choose(current: nil, records: [currentRecord], reports: [straddling])
        XCTAssertEqual(choice, .none)
        // With the current record found: the poll reports 08:52:00, the current record keeps
        // 08:52:55, and the report's only matching record ends at 08:51:20 with no observed end.
        // Measured from the reading, that record is 40 s away, so it is this week's too.
        let found = record(21, reset: thisReset.addingTimeInterval(55))
        let near = record(22, reset: thisReset.addingTimeInterval(-40))
        let oneMinute = report("near", start: thisStart.addingTimeInterval(-40),
                               end: thisStart.addingTimeInterval(20))
        XCTAssertEqual(choose(current: found, records: [found, near], reports: [oneMinute]),
                       .none)
        // Days apart, the lost write's record does not hide the report (the failed-write case).
        let replaced = record(14, reset: d("2026-12-09T16:00:00Z"))
        let early = report("replaced", start: d("2026-12-02T16:00:00Z"),
                           end: d("2026-12-03T08:00:00Z"))
        XCTAssertEqual(dated(choose(records: [replaced], reports: [early],
                                    now: d("2026-12-04T13:00:00Z"))),
                       DateInterval(start: d("2026-12-02T16:00:00Z"),
                                    end: d("2026-12-03T08:00:00Z")))
    }

    /// Two reports that match the same unfinished record are two accounts of one week: neither
    /// is taken, though their ends are more than 60 s apart.
    func testTwoReportsOfOneUnfinishedRecordAreAmbiguous() {
        let replaced = record(14, reset: d("2026-12-09T16:00:00Z"))
        let first = report("replaced-a", start: d("2026-12-02T16:00:00Z"),
                           end: d("2026-12-03T07:00:00Z"), complete: false)
        let second = report("replaced-b", start: d("2026-12-02T16:00:00Z"),
                            end: d("2026-12-03T08:00:00Z"))
        let now = d("2026-12-04T13:00:00Z")
        let choice = choose(records: [replaced], reports: [first, second], now: now)
        XCTAssertEqual(choice, .ambiguous)
        XCTAssertEqual(CodexWeekMatch.need(choice: choice, reports: [first, second],
                                           records: [replaced], now: now), .ambiguous)
    }

    /// Ambiguity counts only at the winner: an older tie under a clear winner does not matter;
    /// two weeks ending within 60 s at the top, or two reports matching the winning record, do.
    func testAmbiguityCountsOnlyAtTheWinner() {
        let r2 = report("w2", start: w2Start, end: w2End)
        let oldA = report("old-a", start: w1Start, end: w1End)
        let oldB = report("old-b", start: w1Start.addingTimeInterval(30),
                          end: w1End.addingTimeInterval(30))
        XCTAssertEqual(picked(choose(reports: [oldA, oldB, r2]))?.report, r2)

        let twin = report("w2-twin", start: w2Start.addingTimeInterval(30),
                          end: w2End.addingTimeInterval(30))
        XCTAssertEqual(choose(reports: [r2, twin]), .ambiguous)

        let rec2 = record(12, reset: w2End)
        let other = report("w2-other", start: w2Start.addingTimeInterval(20),
                           end: w2End.addingTimeInterval(20))
        XCTAssertEqual(choose(records: [rec2], reports: [r2, other]), .ambiguous)
    }

    /// A newest report with no start has no dates of its own: the assumed week, with no
    /// products, but it is known, so a complete one closes the gate.
    func testANewestReportWithNoStartIsAssumedButKnown() {
        let r1 = report("w1", start: w1Start, end: w1End)
        let startless = report("w2", start: nil, end: w2End)
        let choice = choose(reports: [r1, startless])
        XCTAssertEqual(picked(choice)?.bounds, .assumed)
        XCTAssertEqual(picked(choice)?.report, startless)
        XCTAssertEqual(need(reports: [r1, startless], now: gapNow), .nothingMissing)
        XCTAssertEqual(need(reports: [startless], now: gapNow), .nothingMissing)
    }

    /// A report's dates are used only when they still run forward once the end is clamped to
    /// this week's start; otherwise they are assumed, and completion still counts.
    func testAReportsDatesMustFitAfterClamping() {
        let backwards = report("w2", start: d("2026-12-02T16:00:00Z"), end: w2End)
        XCTAssertEqual(picked(choose(reports: [backwards]))?.bounds, .assumed)
        XCTAssertEqual(need(reports: [backwards], now: gapNow), .nothingMissing)
        let inOverlap = report("w2", start: d("2026-12-03T08:52:10Z"),
                               end: d("2026-12-03T08:52:40Z"))
        XCTAssertEqual(picked(choose(reports: [inOverlap]))?.bounds, .assumed)
        // An ordinary end 40 s into this week is clamped to its start.
        let overlapping = report("w2", start: w2Start, end: d("2026-12-03T08:52:40Z"))
        XCTAssertEqual(dated(choose(reports: [overlapping])),
                       DateInterval(start: w2Start, end: thisStart))
    }

    /// What is missing across a gap, in the gate's order, with the one age rule.
    func testWhatIsMissingAcrossAGap() {
        let r2 = report("w2", start: w2Start, end: w2End)
        let r2Unfinished = report("w2", start: w2Start, end: w2End, complete: false)
        let rec2 = record(12, reset: w2End)
        let sevenDays = w2End.addingTimeInterval(week)
        let pastSeven = sevenDays.addingTimeInterval(1)

        XCTAssertEqual(need(reports: [r2], now: gapNow), .nothingMissing)
        XCTAssertEqual(need(now: gapNow), .missing)
        // A recorded week with no report: asked until seven days after its end.
        XCTAssertEqual(need(records: [rec2], now: sevenDays), .missing)
        XCTAssertEqual(need(records: [rec2], now: pastSeven), .agedOut)
        // A week known from an unfinished report alone: the same rule.
        XCTAssertEqual(need(reports: [r2Unfinished], now: sevenDays), .missing)
        XCTAssertEqual(need(reports: [r2Unfinished], now: pastSeven), .agedOut)
        // A recorded week whose matched report is unfinished.
        XCTAssertEqual(need(records: [rec2], reports: [r2Unfinished], now: pastSeven), .agedOut)
        // The week's age is counted once, from its chosen end: the record's, here 30 s before
        // the end OpenAI reported.
        let reportedLater = report("w2", start: w2Start, end: w2End.addingTimeInterval(30),
                                   complete: false)
        XCTAssertEqual(need(records: [rec2], reports: [reportedLater],
                            now: sevenDays.addingTimeInterval(10)), .agedOut)
        // An ambiguous winner with a recent unfinished report asks for nothing.
        let twin = report("w2-twin", start: w2Start.addingTimeInterval(30),
                          end: w2End.addingTimeInterval(30), complete: false)
        XCTAssertEqual(need(reports: [r2Unfinished, twin], now: gapNow), .ambiguous)
        // The veto stays: an unfinished report near two records.
        let rec2Twin = record(15, reset: w2End.addingTimeInterval(30))
        XCTAssertEqual(need(records: [rec2, rec2Twin], reports: [r2Unfinished], now: gapNow),
                       .ambiguous)
        // Another week still awaiting revision asks, even with `Last week` complete.
        let olderUnfinished = report("mid", start: d("2026-11-24T00:00:00Z"),
                                     end: d("2026-12-01T00:00:00Z"), complete: false)
        XCTAssertEqual(need(reports: [olderUnfinished, r2], now: d("2026-12-05T12:00:00Z")),
                       .missing)
        // The log reason of each.
        XCTAssertEqual(CodexWeekMatch.Need.nothingMissing.logReason, "nothing_missing")
        XCTAssertEqual(CodexWeekMatch.Need.agedOut.logReason, "aged_out")
        XCTAssertNil(CodexWeekMatch.Need.missing.logReason)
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
