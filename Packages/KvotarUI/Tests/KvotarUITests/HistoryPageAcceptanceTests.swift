import Foundation
import XCTest
import KvotarCore
@testable import KvotarUI

/// The spec's acceptance cases as whole pages (docs/spec/history-v2.md, "Acceptance cases"), one
/// column only, and the copy sweep proved to catch what it is for. `30 days` unless said.
final class HistoryPageAcceptanceTests: HistoryPageTestCase {

    /// 1. Claude unavailable 4 times with known lengths; Codex watched, none.
    func testClaudeUnavailableFourTimesAndCodexWatched() {
        let p = page([limits(.claude, closed: closed(4, last: "2026-12-10 14:00", seconds: 4 * 3_600 + 5 * 60),
                             windows: weeks([60, 70, 80, 90])),
                      limits(.codex, closed: closed(0), windows: weeks([40, 50, 55, 45]))],
                     [work(.claude), work(.codex)])
        XCTAssertEqual(p.headline, "Claude was unavailable 4 times")
        XCTAssertEqual(p.supporting, "Last on Dec 10 · about 4h 5m in total.")
        XCTAssertEqual(cell(p, "Unavailable", .claude), ["4 times · last Dec 10", "About 4h 5m in total"])
        XCTAssertEqual(cell(p, "Unavailable", .codex), ["None recorded"])
        XCTAssertEqual(labels(p), ["Weekly limit", "Unavailable"])
    }

    /// What VoiceOver reads for a cell is built in the model, so the copy sweep reads it too:
    /// the row, the tool, then the cell's lines.
    func testASpokenCellIsTheRowTheToolAndItsLines() {
        let p = page([limits(.claude, closed: closed(4, last: "2026-12-10 14:00", seconds: 4 * 3_600 + 5 * 60)),
                      limits(.codex, closed: closed(0), windows: weeks([40]))], [work(.claude), work(.codex)])
        let row = try! XCTUnwrap(row(p, "Unavailable"))
        XCTAssertEqual(p.spokenCell(row, column: 0), "Unavailable, Claude, 4 times · last Dec 10, About 4h 5m in total")
        XCTAssertEqual(p.spokenCell(row, column: 1), "Unavailable, Codex, None recorded")
        XCTAssertTrue(p.allStrings.contains(p.spokenCell(row, column: 1)))
    }

    /// 2. Claude unavailable twice, one still under way.
    func testClaudeUnavailableTwiceOneStillUnderWay() {
        let p = page([limits(.claude, closed: closed(2, last: "2026-12-18 22:00", withoutLength: 1, stillClosed: true))],
                     [work(.claude)])
        XCTAssertEqual(p.headline, "Claude was unavailable twice")
        XCTAssertEqual(p.supporting, "Last on Dec 18.")
        XCTAssertEqual(cell(p, "Unavailable"), ["Twice · last Dec 18", "Total duration unknown"])
    }

    /// 3. The weekly limit reached twice, work continued on credits both times, no closing.
    func testWeeklyReachedTwiceOnCredits() {
        let p = page([limits(.claude, closed: closed(0), windows: [
            window(end: "2026-11-26", peak: 70), window(end: "2026-12-03", hit: "2026-12-02 10:00", access: .creditsSpent),
            window(end: "2026-12-10", peak: 81), window(end: "2026-12-17", hit: "2026-12-16 11:00", access: .creditsSpent)])],
                     [work(.claude)])
        XCTAssertEqual(p.headline, "Claude reached its weekly limit twice")
        XCTAssertEqual(p.supporting, "Work continued on usage credits.")
        XCTAssertNil(row(p, "Unavailable"))
        XCTAssertEqual(cell(p, "Weekly limit"), ["Reached in 2 of 4 weeks", "Highest other reading 81%"])
    }

    /// 4. Both tools watched, nothing reached: the highest reading leads.
    func testBothWatchedNothingReached() {
        let p = page([limits(.claude, closed: closed(0), windows: weeks([70, 60, 75, 81])),
                      limits(.codex, closed: closed(0), windows: weeks([40, 50, 45, 55]))],
                     [work(.claude), work(.codex)])
        XCTAssertEqual(p.headline, "Claude’s highest weekly reading was 81%")
        XCTAssertEqual(p.supporting, "Codex’s highest weekly reading was 55%.")
        XCTAssertEqual(cell(p, "Weekly limit"), ["Highest reading 81%", "in 4 weeks"])
    }

    /// 5. A fresh install today, 30 days of local work, no limit records.
    func testFreshInstallWithLocalWork() {
        let p = page([limits(.claude, stops: nil, readings: nil), limits(.codex, stops: nil, readings: nil)],
                     [work(.claude, activeDays: 22), work(.codex, activeDays: 25)])
        XCTAssertEqual(p.headline, "25 active days out of 30")
        XCTAssertEqual(p.supporting, "Kvotar has no limit readings for these dates.")
        XCTAssertEqual(p.limits, [])
        XCTAssertEqual(p.limitsEmptyLine, "No completed limit windows to show")
        XCTAssertEqual(p.coverage, [:])
    }

    /// 6. `12 months` on a Mac watched for three months.
    func testTwelveMonthsOnAMacWatchedForThreeMonths() {
        let weekly = weeks(Array(repeating: 50, count: 12) + [64])
        let p = page([limits(.claude, period: .twelveMonths, closed: closed(0), windows: weekly,
                             stops: "2026-09-20 10:00", readings: "2026-09-20 09:00")],
                     [work(.claude, period: .twelveMonths, activeDays: 81, recordsFrom: "2026-09-20",
                           covered: false)], period: .twelveMonths)
        XCTAssertEqual(p.eyebrow, "Last 12 months · Dec 20, 2025 – Dec 19, 2026")
        XCTAssertEqual(p.headline, "Claude’s highest weekly reading was 64%")
        XCTAssertEqual(p.partialMark, "Partial history · records on this Mac start Sep 20, 2026")
        XCTAssertEqual(p.coverage[.claude], ["Weekly readings since Sep 20", "Access records since Sep 20"])
        XCTAssertEqual(cell(p, "Weekly limit"), ["Highest reading 64%", "in 13 weeks"])
        XCTAssertEqual(cell(p, "Tokens"), ["1.2M"], "no change line where the period is partly covered")
        XCTAssertEqual(cell(p, "Active days").first, "81 days")
    }

    /// 7. Only Claude installed: one column, and no Codex name anywhere.
    func testOnlyClaude() {
        let pages = [
            page([limits(.claude, closed: closed(2, last: "2026-12-10", seconds: 600), windows: weeks([90, 100]))],
                 [work(.claude)]),
            page([limits(.claude, closed: closed(0), windows: [window(end: "2026-12-17", hit: "2026-12-16",
                                                                       access: .creditsSpent)])], [work(.claude)]),
            page([limits(.claude, closed: closed(0), windows: weeks([60]))], [work(.claude, ownerKnown: false)]),
            page([], [work(.claude)]),
            page([], [work(.claude, period: .twelveMonths)], period: .twelveMonths),
        ]
        for p in pages {
            XCTAssertEqual(p.tools, [.claude])
            XCTAssertEqual(p.toolNames, ["Claude"])
            XCTAssertTrue(p.limits.allSatisfy { $0.cells.count == 1 })
            XCTAssertTrue(p.work.allSatisfy { $0.cells.count == 1 })
            XCTAssertFalse(p.allStrings.contains { $0.contains("Codex") }, p.headline)
        }
    }

    /// 8. Codex was unavailable and has no local work.
    func testCodexUnavailableWithNoLocalWork() {
        let p = page([limits(.claude, closed: closed(0), windows: weeks([40])),
                      limits(.codex, closed: closed(1, last: "2026-12-12", seconds: 3_600))],
                     [work(.claude), noWork(.codex)])
        XCTAssertEqual(p.tools, [.claude, .codex])
        XCTAssertEqual(p.headline, "Codex was unavailable once")
        XCTAssertEqual(cell(p, "Unavailable", .codex), ["Once · Dec 12", "About 1h in total"])
        XCTAssertEqual(cell(p, "Unavailable", .claude), ["None recorded"])
        XCTAssertEqual(cell(p, "Tokens", .codex), ["No local work"])
        XCTAssertEqual(cell(p, "Active days", .codex), [])
        XCTAssertEqual(cell(p, "Weekly limit", .codex), ["No weekly window ended in this period"])
    }

    /// 9. A plan change inside the period.
    func testAPlanChangeInsideThePeriod() {
        let weekly = [window(end: "2026-11-26", plans: ("pro", "pro")), window(end: "2026-12-03", plans: ("pro", "pro")),
                      window(end: "2026-12-10", plans: ("pro", "max"), changedInside: true),
                      window(end: "2026-12-17", plans: ("max", "max"))]
        let p = page([limits(.claude, closed: closed(0), windows: weekly,
                             changes: [change(.planChanged, "2026-12-06 13:00", old: "pro", new: "max")])],
                     [work(.claude)])
        XCTAssertEqual(cell(p, "Changes"), ["Plan changed Pro → Max on Dec 6", "2 of the 4 finished weeks were on Pro",
                                            "1 week spanned the change"])
    }

    /// 10. One timeline at `7 days`, `30 days` and `12 months`: the week ending on one date shows one
    /// figure in all three; only the count of weeks differs.
    func testTheSameWeekInEveryPeriod() {
        let timeline = weeks(Array(repeating: 40, count: 19) + [81])
        var leads: [String] = []
        var cells: [[String]] = []
        for period in HistoryPeriod.allCases {
            let p = page([limits(.claude, period: period, closed: closed(0), windows: timeline)],
                         [work(.claude, period: period)], period: period)
            leads.append(p.headline)
            cells.append(cell(p, "Weekly limit"))
        }
        XCTAssertEqual(Set(leads), ["Claude’s highest weekly reading was 81%"])
        XCTAssertEqual(cells, [["Highest reading 81%", "Week ending Dec 17"],
                               ["Highest reading 81%", "in 4 weeks"],
                               ["Highest reading 81%", "in 20 weeks"]])
    }

    // MARK: The sweep

    /// The sweep catches each thing it is for, and passes the page's own forms.
    func testTheSweepRejectsABadExampleOfEach() {
        for bad in ["Access lost twice", "Locked out for 3h", "Your favourite model", "Throttled by the provider",
                    "Rate limited on Dec 10", "Next in 5m", "Access closed 4 times", "No stop recorded",
                    "Claude ran out twice", "2 more were only partly seen", "Priced at a fallback rate",
                    "Claude’s weekly limit peaked at 95%", "est. token value ≈ $1,460", "Stops since Sep 20"] {
            XCTAssertNotNil(Self.bannedWord(in: bad), bad)
        }
        for bad in ["Used 1.2M of the allowance", "980k left", "$20 left", "1,000 credits", "45.5 used",
                    "500 credits a week", "2000 tokens",
                    "Reached at 2,000", "1,164 sessions of 2,000 credits", "1,164 left"] {
            XCTAssertNotNil(Self.sizeToken(in: bad), bad)
        }
        for good in ["Reached in 2 of 4 weeks", "Highest other reading 81%", "Week ending Dec 17",
                     "About 3h 40m in total", "About 2d 4h in total", "Claude was unavailable 4 times",
                     "Codex reached its GPT-6 weekly limit once.", "Last window at 100% ended Dec 10",
                     "Plan changed 3 times · last Pro → Max on Dec 18", "3 of the 12 finished weeks were on Pro",
                     "1,164 sessions", "25,000 threads", "Access records since Dec 16", "None recorded since Dec 16",
                     "Brighter squares mean more tokens for that tool.", "at API rates · not a bill"] {
            XCTAssertNil(Self.sizeToken(in: good), good)
            XCTAssertNil(Self.bannedWord(in: good), good)
        }
        // Each bad page fails on its own, wherever the bad words stand.
        let p = page([limits(.claude, closed: closed(0), windows: weeks([40]))], [work(.claude)])
        XCTAssertEqual(Self.copyProblems(p), [])
        func variant(headline: String? = nil, supporting: String? = nil, limits: [HistoryPage.Row]? = nil,
                     work: [HistoryPage.Row]? = nil) -> HistoryPage {
            HistoryPage(
                title: p.title, periodLabels: p.periodLabels, period: p.period, limitsHeading: p.limitsHeading,
                workHeading: p.workHeading, loadingText: p.loadingText, noReportText: p.noReportText,
                eyebrow: p.eyebrow, headline: headline ?? p.headline, supporting: supporting ?? p.supporting,
                partialMark: p.partialMark, tools: p.tools, toolNames: p.toolNames, coverage: p.coverage,
                limits: limits ?? p.limits, limitsEmptyLine: p.limitsEmptyLine, limitsCaution: p.limitsCaution,
                workScope: p.workScope, work: work ?? p.work, squaresNote: p.squaresNote, squaresKey: p.squaresKey,
                footerNotes: p.footerNotes, planCheckLink: p.planCheckLink, emptyLine: nil)
        }
        let relabelled = p.limits.map { $0.label == "Weekly limit" ? HistoryPage.Row(label: "Weekly limit 1.2M tokens",
                                                                                    cells: $0.cells) : $0 }
        let underTokens = p.work.map { row -> HistoryPage.Row in
            guard row.label == "Tokens" else { return row }
            return HistoryPage.Row(label: row.label, cells: row.cells.map {
                HistoryPage.Cell($0.lines + [.init("Weekly allowance 500 credits", .detail)])
            })
        }
        // A Limits line that reads exactly like a Work figure is still checked: exemption by place.
        let figure = p.work.first { $0.label == "Tokens" }?.cells.first?.lines.first?.text ?? "?"
        let bad = [
            variant(limits: p.limits + [HistoryPage.Row(label: "Weekly limit", cells: [.init([.init(figure, .value)])])]),
            variant(work: underTokens),
            variant(supporting: "Weekly allowance 500 usage credits"),
            variant(supporting: "Weekly allowance 500 credits"),
            variant(limits: relabelled),
            variant(headline: "Claude’s plan gives $200 of usage"),
            variant(limits: p.limits + [HistoryPage.Row(label: "Allowance",
                                                        cells: [.init([.init("1.2M tokens a week", .value)])])]),
        ]
        for page in bad {
            XCTAssertFalse(Self.copyProblems(page).isEmpty, "\(page.supporting ?? "") \(page.limits.map(\.label))")
        }
        XCTAssertNotNil(Self.sizeToken(in: "Weekly allowance 500 credits"))
        XCTAssertNotNil(Self.sizeToken(in: "Weekly allowance 500 usage credits"))
        XCTAssertNil(Self.sizeToken(in: "Claude reached its weekly limit once. Work continued on usage credits."))
        XCTAssertNil(Self.sizeToken(in: "Work continued on usage credits."))
        XCTAssertNil(Self.sizeToken(in: "Est. token value uses API rates checked Dec 1."))
        // A square's tokens on hover are the Work table's own figure, set apart by place.
        let squares = page([], [work(.claude)])
        XCTAssertFalse(squares.squareTips.isEmpty)
        XCTAssertFalse(Self.sizeChecked(squares).contains { squares.squareTips.contains($0) })
    }
}
