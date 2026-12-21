import Foundation
import XCTest
import KvotarCore
@testable import KvotarUI

/// The History page's Changes cell (docs/spec/history-v2.md, "The Limits table"): the dated
/// changes, newest first, at most three lines, and how many weeks were on the plan left.
final class HistoryPageChangesTests: HistoryPageTestCase {

    private func changesCell(_ changes: [HistoryReport.AccountChange], tool: Tool = .claude,
                             windows: [Facts.Window] = [], period: HistoryPeriod = .thirtyDays) -> [String] {
        cell(page([limits(tool, period: period, closed: closed(0), windows: windows, changes: changes)], [],
                  period: period), "Changes", tool)
    }

    func testOneOfEachKind() {
        XCTAssertEqual(changesCell([change(.planChanged, "2026-12-14", old: "pro", new: "max")]),
                       ["Plan changed Pro → Max on Dec 14"])
        XCTAssertEqual(changesCell([change(.planChanged, "2026-12-14", old: "plus", new: "team")], tool: .codex),
                       ["Plan changed Plus → Business on Dec 14"])
        XCTAssertEqual(changesCell([change(.earlyReset, "2026-11-29", type: "weekly")]), ["Week reset early on Nov 29"])
        XCTAssertEqual(changesCell([change(.earlyReset, "2026-12-01", type: "five_hour")]),
                       ["5-hour window reset early on Dec 1"])
        XCTAssertEqual(changesCell([change(.earlyReset, "2026-12-01", type: "monthly")]),
                       ["Monthly window reset early on Dec 1"])
        XCTAssertEqual(changesCell([change(.earlyReset, "2026-12-01")]), ["Window reset early on Dec 1"])
        XCTAssertEqual(changesCell([HistoryReport.AccountChange(at: d("2026-12-02"), kind: .accountSwitched,
                                                                 oldValue: "codex:synthetic-a", newValue: "codex:synthetic-b",
                                                                 email: "someone@example.invalid", planType: "plus")],
                                   tool: .codex),
                       ["Account changed on Dec 2"], "no email, no key")
        XCTAssertEqual(changesCell([change(.accountRebound, "2026-12-02")]),
                       ["Connected again to the Claude app on Dec 2"])
        XCTAssertEqual(changesCell([change(.windowWidthChanged, "2026-12-03", type: "weekly", old: "604800", new: "1209600")],
                                   tool: .codex),
                       ["Window changed weekly → 14-day on Dec 3"])
        XCTAssertEqual(changesCell([change(.windowAdded, "2026-12-03", type: "weekly", new: "604800"),
                                    change(.windowWidthChanged, "2026-12-03", type: "five_hour", old: "604800", new: "18000")],
                                   tool: .codex),
                       ["Windows changed weekly → 5-hour + weekly on Dec 3"])
        XCTAssertEqual(changesCell([change(.windowAdded, "2026-12-03", type: "weekly", new: "604800")], tool: .codex),
                       ["Weekly window added on Dec 3"])
        XCTAssertEqual(changesCell([change(.windowRemoved, "2026-12-03", type: "five_hour", old: "18000")], tool: .codex),
                       ["5-hour window removed on Dec 3"])
    }

    func testTwoAndManyOfAKind() {
        XCTAssertEqual(changesCell([change(.earlyReset, "2026-11-29", type: "weekly"),
                                    change(.earlyReset, "2026-12-06", type: "weekly")]),
                       ["Week reset early on Nov 29 and Dec 6"])
        XCTAssertEqual(changesCell(["2026-11-22", "2026-11-25", "2026-11-29", "2026-12-02", "2026-12-06"].map {
            change(.earlyReset, $0, type: "weekly")
        }), ["Week reset early 5 times · last Dec 6"])
        XCTAssertEqual(changesCell([change(.planChanged, "2026-11-30", old: "pro", new: "max"),
                                    change(.planChanged, "2026-12-10", old: "max", new: "pro")]),
                       ["Plan changed Max → Pro on Dec 10", "Plan changed Pro → Max on Nov 30"],
                       "a return: one line each, newest first")
    }

    /// Three lines, newest first; the rest counted. The newest plan change is always shown.
    func testTheCapAndTheRestCounted() {
        let many = [change(.accountSwitched, "2026-11-21"),
                    change(.earlyReset, "2026-11-25", type: "five_hour"),
                    change(.earlyReset, "2026-11-29", type: "weekly"), change(.earlyReset, "2026-12-06", type: "weekly"),
                    change(.windowAdded, "2026-12-08", type: "weekly", new: "604800"),
                    change(.accountRebound, "2026-12-12")]
        XCTAssertEqual(changesCell(many, tool: .codex),
                       ["Connected again to the Claude app on Dec 12", "Weekly window added on Dec 8",
                        "Week reset early on Nov 29 and Dec 6", "2 more changes"])
        let withPlan = many + [change(.planChanged, "2026-11-23", old: "plus", new: "pro")]
        XCTAssertEqual(changesCell(withPlan, tool: .codex),
                       ["Connected again to the Claude app on Dec 12", "Weekly window added on Dec 8",
                        "Plan changed Plus → Pro on Nov 23", "4 more changes"])
        XCTAssertEqual(changesCell(Array(many.prefix(4)) + [change(.earlyReset, "2026-12-07", type: "five_hour")],
                                   tool: .codex),
                       ["5-hour window reset early on Nov 25 and Dec 7", "Week reset early on Nov 29 and Dec 6",
                        "Account changed on Nov 21"], "no more line when every change is shown")
    }

    // MARK: Weeks on each plan

    /// Weeks back from Dec 17, oldest first, each with its plans.
    private func planWeeks(_ plans: [(String?, String?, Bool?)], last: String = "2026-12-17") -> [Facts.Window] {
        plans.enumerated().map { i, p in
            let end = d(last) - Double(plans.count - 1 - i) * 7 * day
            return window(end: iso(end), peak: 40, plans: (p.0, p.1), changedInside: p.2)
        }
    }

    func testWeeksOnTheEarlierPlanAndTheWeekThatSpannedIt() {
        let weeks = planWeeks(Array(repeating: ("pro", "pro", false), count: 3) + [("pro", "max", true)]
                              + Array(repeating: ("max", "max", false), count: 8))
        XCTAssertEqual(changesCell([change(.planChanged, "2026-10-01", old: "pro", new: "max")], windows: weeks,
                                   period: .twelveMonths),
                       ["Plan changed Pro → Max on Oct 1", "3 of the 12 weeks were on Pro", "1 week spanned the change"])
    }

    /// A switch after the last finished week: every week was on the plan left.
    func testASwitchAfterTheLastFinishedWeek() {
        XCTAssertEqual(changesCell([change(.planChanged, "2026-12-18", old: "pro", new: "max")],
                                   windows: planWeeks(Array(repeating: ("pro", "pro", false), count: 4))),
                       ["Plan changed Pro → Max on Dec 18", "4 of the 4 weeks were on Pro"])
        XCTAssertEqual(changesCell([change(.planChanged, "2026-12-18", old: "pro", new: "max")],
                                   windows: planWeeks([("pro", "pro", false)])),
                       ["Plan changed Pro → Max on Dec 18", "The 1 finished week was on Pro"])
    }

    /// A plan not known at a week's end, and a span whose start is not known: each week in one
    /// bucket, a proved change over a missing name.
    func testWeeksWhosePlanIsNotKnown() {
        let weeks = planWeeks([("pro", "pro", false), (nil, "max", true), ("max", nil, nil), ("max", "max", nil)])
        XCTAssertEqual(changesCell([change(.planChanged, "2026-12-01", old: "pro", new: "max")], windows: weeks),
                       ["Plan changed Pro → Max on Dec 1", "1 of the 4 weeks was on Pro", "1 week spanned the change",
                        "Plan not known for 2 weeks"])
    }

    /// Back to the first plan: each plan left is counted once, oldest change first; the counts sit
    /// under the newest plan change.
    func testAReturnToTheFirstPlan() {
        let weeks = planWeeks([("pro", "pro", false), ("pro", "pro", false), ("max", "max", false), ("pro", "pro", false)])
        XCTAssertEqual(changesCell([change(.planChanged, "2026-11-28", old: "pro", new: "max"),
                                    change(.planChanged, "2026-12-08", old: "max", new: "pro")], windows: weeks),
                       ["Plan changed Max → Pro on Dec 8", "3 of the 4 weeks were on Pro", "1 of the 4 weeks was on Max",
                        "Plan changed Pro → Max on Nov 28"])
    }

    /// Two plans with one display name are written as the provider wrote them, in the change and
    /// in the counts.
    func testPlansThatReadAlikeKeepTheirOwnWords() {
        let weeks = planWeeks([("prolite", "prolite", false), ("prolite", "prolite", false), ("pro", "pro", false),
                               ("pro", "pro", false)])
        XCTAssertEqual(changesCell([change(.planChanged, "2026-12-02", old: "prolite", new: "pro")], tool: .codex,
                                   windows: weeks),
                       ["Plan changed prolite → pro on Dec 2", "2 of the 4 weeks were on prolite"])
        let back = changesCell([change(.planChanged, "2026-12-03", old: "prolite", new: "pro"),
                                change(.planChanged, "2026-12-10", old: "pro", new: "prolite")], tool: .codex,
                               windows: planWeeks([("prolite", "prolite", false), ("prolite", "prolite", false),
                                                   ("pro", "pro", false), ("prolite", "prolite", false)]))
        XCTAssertEqual(back, ["Plan changed pro → prolite on Dec 10", "3 of the 4 weeks were on prolite",
                              "1 of the 4 weeks was on pro", "Plan changed prolite → pro on Dec 3"])
    }

    /// Two plans that read alike, never side by side in one change: one cell still keeps every
    /// plan's own word, in the lines and the counts.
    func testPlansThatReadAlikeAcrossTwoChanges() {
        let weeks = planWeeks([("prolite", "prolite", false), ("plus", "plus", false), ("pro", "pro", false)])
        XCTAssertEqual(changesCell([change(.planChanged, "2026-12-03", old: "prolite", new: "plus"),
                                    change(.planChanged, "2026-12-10", old: "plus", new: "pro")], tool: .codex,
                                   windows: weeks),
                       ["Plan changed plus → pro on Dec 10", "1 of the 3 weeks was on prolite",
                        "1 of the 3 weeks was on plus", "Plan changed prolite → plus on Dec 3"])
    }

    /// Only what the cell shows names the plans: a change the cap hides never renames a plan a
    /// line shows, but a week counted on a plan does.
    func testAHiddenChangeRenamesNoPlan() {
        let changes = [change(.planChanged, "2026-11-26", old: "pro", new: "plus"),
                       change(.planChanged, "2026-12-03", old: "plus", new: "prolite"),
                       change(.earlyReset, "2026-12-12", type: "weekly"),
                       change(.earlyReset, "2026-12-15", type: "five_hour")]
        XCTAssertEqual(changesCell(changes, tool: .codex),
                       ["5-hour window reset early on Dec 15", "Week reset early on Dec 12",
                        "Plan changed Plus → Pro on Dec 3", "1 more change"],
                       "the hidden pro is the only plan that reads like prolite")
        let weeks = planWeeks([("pro", "pro", false), ("plus", "plus", false), ("prolite", "prolite", false),
                               ("prolite", "prolite", false)])
        XCTAssertEqual(changesCell(changes, tool: .codex, windows: weeks),
                       ["5-hour window reset early on Dec 15", "Week reset early on Dec 12",
                        "Plan changed plus → prolite on Dec 3", "1 of the 4 weeks was on pro",
                        "1 of the 4 weeks was on plus", "1 more change"],
                       "a week counted on pro beside the shown prolite")
    }
}
