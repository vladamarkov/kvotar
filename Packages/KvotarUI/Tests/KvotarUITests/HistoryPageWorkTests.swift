import Foundation
import XCTest
import KvotarCore
@testable import KvotarUI

/// The History page's Work table and footer (docs/spec/history-v2.md, "The Work table", "Footer").
final class HistoryPageWorkTests: HistoryPageTestCase {

    func testTokensAndTheChange() {
        func tokens(_ now: Int, before: Int?, period: HistoryPeriod = .thirtyDays) -> [String] {
            cell(page([], [work(period: period, tokens: now, previous: before)], period: period), "Tokens")
        }
        XCTAssertEqual(tokens(1_120_000, before: 1_000_000), ["1.1M", "↑ 12% vs the 30 days before"])
        XCTAssertEqual(tokens(950_000, before: 1_000_000), ["950k", "↓ 5% vs the 30 days before"])
        XCTAssertEqual(tokens(1_006_000, before: 1_000_000), ["1.0M", "About the same as the 30 days before"])
        XCTAssertEqual(tokens(1_009_999, before: 1_000_000).last, "About the same as the 30 days before",
                       "under 1 % before rounding")
        XCTAssertEqual(tokens(1_010_000, before: 1_000_000).last, "↑ 1% vs the 30 days before")
        XCTAssertEqual(tokens(11_000_000, before: 1_000_000).last, "↑ over 999% vs the 30 days before")
        XCTAssertEqual(tokens(10_980_000, before: 1_000_000).last, "↑ 998% vs the 30 days before")
        XCTAssertEqual(tokens(500, before: 0), ["500"], "no work before: no line")
        XCTAssertEqual(tokens(1_145_000, before: 1_000_000).last, "↑ 15% vs the 30 days before", "half-way rounds up")
        XCTAssertEqual(tokens(855_000, before: 1_000_000).last, "↓ 15% vs the 30 days before")
        XCTAssertEqual(tokens(1_144_999, before: 1_000_000).last, "↑ 14% vs the 30 days before")
        XCTAssertEqual(tokens(10_994_000, before: 1_000_000).last, "↑ over 999% vs the 30 days before",
                       "999.4 % is over 999 %")
        XCTAssertEqual(tokens(10_990_000, before: 1_000_000).last, "↑ 999% vs the 30 days before")
        XCTAssertEqual(tokens(990_001, before: 1_000_000).last, "About the same as the 30 days before")
        XCTAssertEqual(tokens(990_000, before: 1_000_000).last, "↓ 1% vs the 30 days before")
        XCTAssertEqual(tokens(500, before: nil), ["500"])
        XCTAssertEqual(tokens(1_120_000, before: 1_000_000, period: .sevenDays).last, "↑ 12% vs the 7 days before")
        XCTAssertEqual(tokens(1_120_000, before: 1_000_000, period: .twelveMonths).last,
                       "↑ 12% vs the 12 months before")
        let p = page([], [work(tokens: 1_200_000, previous: 1_000_000)])
        XCTAssertEqual(p.work[0].cells[0].lines.map(\.role), [.figure, .detail])
    }

    /// Any two positive counts: the figure is exact and nothing traps, however large they are.
    func testTheChangeHoldsForEveryCount() {
        func change(_ now: Int, before: Int) -> String? {
            HistoryDisplay.changeLine(now: now, comparison: .init(start: d("2026-10-21"), previousTokens: before),
                                      period: .thirtyDays)
        }
        let base = 100_000_000_000_000_000
        XCTAssertEqual(change(192_000_000_000_000_000, before: base), "↑ 92% vs the 30 days before")
        XCTAssertEqual(change(200_000_000_000_000_000, before: base), "↑ 100% vs the 30 days before")
        XCTAssertEqual(change(Int.max, before: Int.max), "About the same as the 30 days before")
        XCTAssertEqual(change(Int.max, before: 1), "↑ over 999% vs the 30 days before")
        XCTAssertEqual(change(1, before: Int.max), "↓ 100% vs the 30 days before")
        XCTAssertEqual(change(Int.max - Int.max / 100, before: Int.max), "About the same as the 30 days before")
        XCTAssertEqual(change(Int.max - (Int.max / 100 + 1), before: Int.max), "↓ 1% vs the 30 days before")
        XCTAssertEqual(change(1_145_000, before: 1_000_000), "↑ 15% vs the 30 days before")
        XCTAssertEqual(change(10_994_000, before: 1_000_000), "↑ over 999% vs the 30 days before")
        XCTAssertEqual(change(10_990_000, before: 1_000_000), "↑ 999% vs the 30 days before")
    }

    /// No change line while the account is not known, nor where the range before is not covered;
    /// the totals stay.
    func testNoChangeLineWithoutAFairComparison() {
        let unknownOwner = page([], [work(ownerKnown: false)])
        XCTAssertEqual(cell(unknownOwner, "Tokens"), ["1.2M"])
        XCTAssertEqual(unknownOwner.workScope[.claude], "All work on this Mac · account not identified")
        let notCovered = page([], [work(recordsFrom: "2026-11-01")])
        XCTAssertEqual(cell(notCovered, "Tokens"), ["1.2M"])
        XCTAssertEqual(notCovered.workScope[.claude], "Current account · this Mac")
    }

    /// The busiest day on `7 days` and `30 days`; on `12 months`, the busiest month and week.
    func testActiveDays() {
        XCTAssertEqual(cell(page([], [work(busiest: "2026-12-09")]), "Active days"), ["24 of 30 days", "Busiest Wed Dec 9"])
        XCTAssertEqual(cell(page([], [work(period: .sevenDays, activeDays: 1, busiest: "2026-12-18")], period: .sevenDays),
                            "Active days"), ["1 of 7 days", "Busiest Fri Dec 18"])
        XCTAssertEqual(cell(page([], [work(period: .twelveMonths, activeDays: 81, busiest: "2026-12-09",
                                           recordsFrom: "2026-09-20")], period: .twelveMonths), "Active days"),
                       ["81 days", "Busiest month Oct · busiest week Dec 6 – 12"])
        XCTAssertEqual(cell(page([], [work(period: .twelveMonths, activeDays: 1, recordsFrom: "2026-09-20", on: ["2026-12-01"])],
                                 period: .twelveMonths), "Active days"), ["1 day", "Busiest month Dec 2026 · busiest week Nov 29 – Dec 5"])
    }

    /// `12 months`, the maintainer's rule: the line beside the count names the busiest calendar
    /// month and the busiest Sunday-to-Saturday column of the grid.
    private func busiest(_ daily: [(String, Int)]) -> String? {
        cell(page([], [work(period: .twelveMonths, daily: daily)], period: .twelveMonths), "Active days").last
    }

    func testTheBusiestMonthAndWeek() {
        // Oct 12 and 14 share the column Sun Oct 11 – Sat Oct 17; Nov 3 alone is more than either.
        XCTAssertEqual(busiest([("2026-10-12", 500), ("2026-10-14", 300), ("2026-11-03", 600)]),
                       "Busiest month Oct · busiest week Oct 11 – 17")
        // A week across two months is written with both.
        XCTAssertEqual(busiest([("2026-09-30", 500), ("2026-10-02", 500), ("2026-06-10", 900)]),
                       "Busiest month Jun · busiest week Sep 27 – Oct 3")
    }

    /// A week across the new year, a month the period holds twice, and the period's own edge:
    /// the week is written as its days inside the period, one day where it holds one.
    func testTheBusiestWeekAcrossYearsAndEdges() {
        XCTAssertEqual(busiest([("2025-12-30", 500), ("2026-01-01", 500)]),
                       "Busiest month Jan · busiest week Dec 28 – Jan 3")
        XCTAssertEqual(busiest([("2025-12-21", 900), ("2026-01-05", 100)]),
                       "Busiest month Dec 2025 · busiest week Dec 21 – 27")
        // The period starts on Saturday Dec 20, 2025: its column holds that one day.
        XCTAssertEqual(busiest([("2025-12-20", 1_000)]), "Busiest month Dec 2025 · busiest week Dec 20")
    }

    /// Ties go to the most recent month and week; nothing else changes the rule.
    func testTheBusiestTiesGoToTheMostRecent() {
        XCTAssertEqual(busiest([("2026-03-04", 400), ("2026-05-06", 400)]),
                       "Busiest month May · busiest week May 3 – 9")
        let partial = cell(page([], [work(period: .twelveMonths, recordsFrom: "2026-09-20", covered: false,
                                          daily: [("2026-10-12", 500), ("2026-11-03", 400)])], period: .twelveMonths),
                           "Active days")
        XCTAssertEqual(partial.last, "Busiest month Oct · busiest week Oct 11 – 17", "partial history changes nothing")
    }

    /// The spoken block says the same line.
    func testTheSpokenYearBlockNamesTheBusiestMonthAndWeek() {
        let p = page([], [work(period: .twelveMonths, daily: [("2026-10-12", 500)])], period: .twelveMonths)
        let row = try! XCTUnwrap(row(p, "Active days"))
        XCTAssertTrue(p.spokenBlock(row, row.across[0]).hasSuffix("Busiest month Oct · busiest week Oct 11 – 17"),
                      p.spokenBlock(row, row.across[0]))
    }

    func testTopProjectsAndModels() {
        let p = page([], [work(tokens: 1_300_000, projects: [("/Users/someone/work/kvotar", 900_000), ("/work/site", 200_000), (nil, 100_000),
                                          ("/work/fourth", 50_000)],
                               models: [("claude-fable-5", 1_000_000), (nil, 200_000), ("other", 10)])])
        XCTAssertEqual(cell(p, "Top projects by tokens"), ["kvotar 900k", "site 200k", "(no project) 100k"])
        XCTAssertEqual(row(p, "Top projects by tokens")?.cells[0].lines.map(\.role),
                       [.ranked(name: "kvotar", value: "900k"), .ranked(name: "site", value: "200k"),
                        .ranked(name: "(no project)", value: "100k")])
        XCTAssertEqual(cell(p, "Top models by tokens"), ["fable-5 1.0M", "Unknown model 200k"])
    }

    /// The value has its own row, second, in the large figure type, and never an `≈`.
    func testTheValueRow() {
        let p = page([], [work(), work(.codex, value: 12.34, approximate: true)])
        XCTAssertEqual(p.work.map(\.label), ["Tokens", "Est. token value", "Active days", "Top projects by tokens",
                                              "Top models by tokens", "Sessions"])
        XCTAssertEqual(cell(p, "Est. token value"), ["$1,460", "at API rates · not a bill"])
        XCTAssertEqual(cell(p, "Est. token value", .codex), ["$12", "at API rates · not a bill"])
        XCTAssertEqual(row(p, "Est. token value")?.cells[0].lines.map(\.role), [.figure, .small])
        XCTAssertEqual(cell(page([], [work(.codex, value: 4.2)]), "Est. token value", .codex), ["$4.20", "at API rates · not a bill"])
        XCTAssertFalse(p.allStrings.contains { $0.contains("≈") || $0.lowercased().contains("fallback") })
    }

    /// No row and no price date without a price table, or with no value to show.
    func testNoValueRowWithoutPrices() {
        let unpriced = page([], [work()], prices: nil)
        XCTAssertNil(row(unpriced, "Est. token value"))
        XCTAssertEqual(unpriced.footerNotes, [])
        let noValue = page([], [work(value: 0)])
        XCTAssertNil(row(noValue, "Est. token value"))
        XCTAssertEqual(noValue.footerNotes, [])
    }

    func testSessions() {
        XCTAssertEqual(cell(page([], [work()]), "Sessions"), ["164 sessions"])
        XCTAssertEqual(cell(page([], [work(.codex, sessions: 1)]), "Sessions", .codex), ["1 thread"])
        XCTAssertEqual(cell(page([], [work(sessions: 1_164)]), "Sessions"), ["1,164 sessions"], "grouped")
        XCTAssertEqual(cell(page([], [work(.codex, sessions: 25_000)], prices: nil), "Sessions", .codex), ["25,000 threads"])
        XCTAssertEqual(row(page([], [work()]), "Sessions")?.cells[0].lines.map(\.role), [.small])
    }

    /// A tool with limit facts and no local work keeps its column; work that could not be read is
    /// never "no work".
    func testNoLocalWorkAndUnreadWork() {
        let p = page([limits(.codex, closed: closed(2, last: "2026-12-10", seconds: 60))], [work(.claude), noWork(.codex)])
        XCTAssertEqual(p.tools, [.claude, .codex])
        XCTAssertEqual(cell(p, "Tokens", .codex), ["No local work"])
        for label in ["Est. token value", "Active days", "Top projects by tokens", "Top models by tokens", "Sessions"] {
            XCTAssertEqual(cell(p, label, .codex), [], label)
        }
        XCTAssertNil(p.workScope[.codex])
        let unread = page([limits(.codex, closed: closed(1, last: "2026-12-10", seconds: 60))], [unreadWork(.codex)])
        XCTAssertEqual(cell(unread, "Tokens", .codex), ["Kvotar couldn’t read its records just now"])
        XCTAssertEqual(unread.work.map(\.label), ["Tokens"], "rows with nothing in any column leave")
        let beside = page([], [work(.claude), unreadWork(.codex)])
        XCTAssertEqual(beside.work.map(\.label), ["Tokens", "Est. token value", "Active days", "Top projects by tokens",
                                                  "Top models by tokens", "Sessions"], "one column's work keeps them")
        XCTAssertEqual(unread.workScope, [:], "an unread tool claims no scope")
    }

    // MARK: Scope and footer

    /// Whose work each column shows: only for a tool whose work was read and has work.
    func testTheScopeLine() {
        let p = page([], [work(.claude), work(.codex, ownerKnown: false)])
        XCTAssertEqual(p.workScope, [.claude: "Current account · this Mac",
                                     .codex: "All work on this Mac · account not identified"])
        XCTAssertEqual(page([limits(.codex, closed: closed(1, last: "2026-12-10", seconds: 60))],
                            [work(.claude, ownerKnown: false), noWork(.codex)]).workScope,
                       [.claude: "All work on this Mac · account not identified"])
    }

    /// The footer keeps the price date, once, and the link.
    func testFooterNotes() {
        let both = page([], [work(.claude, approximate: true), work(.codex)])
        XCTAssertEqual(both.footerNotes, ["Est. token value uses API rates checked Dec 1."])
        XCTAssertEqual(both.planCheckLink, "Is your plan right? Plan Check ›")
        XCTAssertEqual(page([limits(.claude, closed: closed(1, last: "2026-12-10", seconds: 60))], [noWork(.claude)]).footerNotes,
                       [], "no work, no value")
    }

    /// A stamp that is no date is no price table: no value row, no date.
    func testAStampThatIsNoDateIsNoPriceTable() {
        for stamp in ["2026-02-30", "2026-13-01", "2026-12", "checked", "2026-extra-12-01", "2026-12-01-"] {
            let p = page([], [work()], prices: stamp)
            XCTAssertNil(row(p, "Est. token value"), stamp)
            XCTAssertEqual(p.footerNotes, [], stamp)
        }
    }

    /// The price table's own date, whatever the page's time zone.
    func testThePriceDateIsTheTablesOwn() {
        calendar.timeZone = TimeZone(identifier: "Pacific/Honolulu")!
        now = d("2026-12-19 15:00")
        XCTAssertEqual(page([], [work()], prices: "2026-12-01").footerNotes, ["Est. token value uses API rates checked Dec 1."])
    }
}
