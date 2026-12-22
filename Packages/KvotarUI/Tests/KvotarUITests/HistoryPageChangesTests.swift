import Foundation
import XCTest
import KvotarCore
@testable import KvotarUI

/// The History page's Changes cell (docs/spec/history-v2.md, "The Limits table"): at most two
/// summaries per tool, the plan's and the account's, and under the plan's how many finished weeks
/// were on the plan left.
final class HistoryPageChangesTests: HistoryPageTestCase {

    private func changesCell(_ changes: [HistoryReport.AccountChange], tool: Tool = .claude,
                             windows: [Facts.Window] = [], period: HistoryPeriod = .thirtyDays) -> [String] {
        cell(page([limits(tool, period: period, closed: closed(0), windows: windows, changes: changes)], [],
                  period: period), "Changes", tool)
    }

    func testOneOfEach() {
        XCTAssertEqual(changesCell([change(.planChanged, "2026-12-14", old: "pro", new: "max")]),
                       ["Plan changed Pro → Max on Dec 14"])
        XCTAssertEqual(changesCell([change(.planChanged, "2026-12-14", old: "plus", new: "team")], tool: .codex),
                       ["Plan changed Plus → Business on Dec 14"])
        XCTAssertEqual(changesCell([HistoryReport.AccountChange(at: d("2026-12-02"), kind: .accountSwitched,
                                                                 oldValue: "codex:synthetic-a", newValue: "codex:synthetic-b",
                                                                 email: "someone@example.invalid", planType: "plus")],
                                   tool: .codex),
                       ["Account changed on Dec 2"], "no email, no key")
    }

    /// Several of a kind: the count and the newest.
    func testSeveral() {
        XCTAssertEqual(changesCell([change(.planChanged, "2026-11-30", old: "pro", new: "max"),
                                    change(.planChanged, "2026-12-10", old: "max", new: "pro")]),
                       ["Plan changed twice · last Max → Pro on Dec 10"])
        XCTAssertEqual(changesCell(["2026-11-25", "2026-12-02", "2026-12-08"].map { change(.accountSwitched, $0) }),
                       ["Account changed 3 times · last Dec 8"])
        XCTAssertEqual(changesCell([change(.accountSwitched, "2026-12-08"),
                                    change(.planChanged, "2026-12-14", old: "pro", new: "max")]),
                       ["Plan changed Pro → Max on Dec 14", "Account changed on Dec 8"], "the plan's first")
    }

    /// Early resets, window changes and a reconnect leave the page; with nothing else, no row.
    func testWhatLeavesThePage() {
        let others = [change(.earlyReset, "2026-11-29", type: "weekly"), change(.accountRebound, "2026-12-02"),
                      change(.windowWidthChanged, "2026-12-03", type: "weekly", old: "604800", new: "1209600"),
                      change(.windowAdded, "2026-12-03", type: "weekly", new: "604800"),
                      change(.windowRemoved, "2026-12-04", type: "five_hour", old: "18000")]
        let p = page([limits(.codex, closed: closed(0), windows: weeks([40]), changes: others)], [])
        XCTAssertNil(row(p, "Changes"))
        XCTAssertEqual(changesCell(others + [change(.accountSwitched, "2026-12-01")], tool: .codex),
                       ["Account changed on Dec 1"])
    }

    // MARK: Weeks on each plan

    /// Weeks back from Dec 17, oldest first, each with its plans.
    private func planWeeks(_ plans: [(String?, String?, Bool?)], last: String = "2026-12-17") -> [Facts.Window] {
        plans.enumerated().map { i, p in
            let end = d(last) - Double(plans.count - 1 - i) * 7 * day
            return window(end: iso(end), peak: 40, plans: (p.0, p.1), changedInside: p.2)
        }
    }

    /// The change falls inside the fourth week (Oct 15–22), the one that spanned it.
    func testWeeksOnTheEarlierPlanAndTheWeekThatSpannedIt() {
        let weeks = planWeeks(Array(repeating: ("pro", "pro", false), count: 3) + [("pro", "max", true)]
                              + Array(repeating: ("max", "max", false), count: 8))
        XCTAssertEqual(changesCell([change(.planChanged, "2026-10-18", old: "pro", new: "max")], windows: weeks,
                                   period: .twelveMonths),
                       ["Plan changed Pro → Max on Oct 18", "3 of the 12 finished weeks were on Pro", "1 week spanned the change"])
    }

    /// A switch after the last finished week: every week was on the plan left.
    func testASwitchAfterTheLastFinishedWeek() {
        XCTAssertEqual(changesCell([change(.planChanged, "2026-12-18", old: "pro", new: "max")],
                                   windows: planWeeks(Array(repeating: ("pro", "pro", false), count: 4))),
                       ["Plan changed Pro → Max on Dec 18", "4 of the 4 finished weeks were on Pro"])
        XCTAssertEqual(changesCell([change(.planChanged, "2026-12-18", old: "pro", new: "max")],
                                   windows: planWeeks([("pro", "pro", false)])),
                       ["Plan changed Pro → Max on Dec 18", "The 1 finished week was on Pro"])
    }

    /// A plan not known at a week's end, and a span whose start is not known: each week in one
    /// bucket, a proved change over a missing name.
    func testWeeksWhosePlanIsNotKnown() {
        let weeks = planWeeks([("pro", "pro", false), (nil, "max", true), ("max", nil, nil), ("max", "max", nil)])
        XCTAssertEqual(changesCell([change(.planChanged, "2026-12-01", old: "pro", new: "max")], windows: weeks),
                       ["Plan changed Pro → Max on Dec 1", "1 of the 4 finished weeks was on Pro", "1 week spanned the change",
                        "Plan not known for 2 finished weeks"])
    }

    /// Back to the first plan: each plan left is counted once, oldest change first; the counts sit
    /// under the newest plan change.
    func testAReturnToTheFirstPlan() {
        let weeks = planWeeks([("pro", "pro", false), ("pro", "pro", false), ("max", "max", false), ("pro", "pro", false)])
        XCTAssertEqual(changesCell([change(.planChanged, "2026-11-28", old: "pro", new: "max"),
                                    change(.planChanged, "2026-12-08", old: "max", new: "pro")], windows: weeks),
                       ["Plan changed twice · last Max → Pro on Dec 8", "3 of the 4 finished weeks were on Pro",
                        "1 of the 4 finished weeks was on Max"])
    }

    /// Two plans with one display name are written as the provider wrote them, in the change and
    /// in the counts.
    func testPlansThatReadAlikeKeepTheirOwnWords() {
        let weeks = planWeeks([("prolite", "prolite", false), ("prolite", "prolite", false), ("pro", "pro", false),
                               ("pro", "pro", false)])
        XCTAssertEqual(changesCell([change(.planChanged, "2026-12-02", old: "prolite", new: "pro")], tool: .codex,
                                   windows: weeks),
                       ["Plan changed prolite → pro on Dec 2", "2 of the 4 finished weeks were on prolite"])
        let back = changesCell([change(.planChanged, "2026-12-03", old: "prolite", new: "pro"),
                                change(.planChanged, "2026-12-10", old: "pro", new: "prolite")], tool: .codex,
                               windows: planWeeks([("prolite", "prolite", false), ("prolite", "prolite", false),
                                                   ("pro", "pro", false), ("prolite", "prolite", false)]))
        XCTAssertEqual(back, ["Plan changed twice · last pro → prolite on Dec 10", "3 of the 4 finished weeks were on prolite",
                              "1 of the 4 finished weeks was on pro"])
    }

    /// Two plans that read alike, never side by side in the newest change: a week counted on one
    /// of them still makes the whole cell keep every plan's own word.
    func testPlansThatReadAlikeAcrossTwoChanges() {
        let weeks = planWeeks([("prolite", "prolite", false), ("plus", "plus", false), ("pro", "pro", false)])
        XCTAssertEqual(changesCell([change(.planChanged, "2026-12-03", old: "prolite", new: "plus"),
                                    change(.planChanged, "2026-12-10", old: "plus", new: "pro")], tool: .codex,
                                   windows: weeks),
                       ["Plan changed twice · last plus → pro on Dec 10", "1 of the 3 finished weeks was on prolite",
                        "1 of the 3 finished weeks was on plus"])
        XCTAssertEqual(changesCell([change(.planChanged, "2026-12-03", old: "pro", new: "plus"),
                                    change(.planChanged, "2026-12-10", old: "plus", new: "prolite")], tool: .codex),
                       ["Plan changed twice · last Plus → Pro on Dec 10"],
                       "an older change names nothing: only the newest one's plans are taken together")
    }

    /// With several plan changes, a week that spanned one is not tied to the newest.
    func testAWeekThatSpannedOneOfSeveralChanges() {
        let weeks = planWeeks([("pro", "pro", false), ("pro", "max", true), ("max", "max", false), ("pro", "pro", false)])
        XCTAssertEqual(changesCell([change(.planChanged, "2026-11-30", old: "pro", new: "max"),
                                    change(.planChanged, "2026-12-08", old: "max", new: "pro")], windows: weeks),
                       ["Plan changed twice · last Max → Pro on Dec 8", "2 of the 4 finished weeks were on Pro",
                        "1 of the 4 finished weeks was on Max", "1 week spanned a plan change"])
    }

    /// The counts sit under the plan summary and outside the two-summary cap.
    func testThePlanCountsSitOutsideTheCap() {
        let weeks = planWeeks([("pro", "pro", false), ("pro", "max", true), ("max", "max", false)])
        XCTAssertEqual(changesCell([change(.planChanged, "2026-12-05", old: "pro", new: "max"),
                                    change(.accountSwitched, "2026-12-15")], windows: weeks),
                       ["Plan changed Pro → Max on Dec 5", "1 of the 3 finished weeks was on Pro", "1 week spanned the change",
                        "Account changed on Dec 15"])
    }
}
