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
        XCTAssertEqual(unknownOwner.footerNotes.first,
                       "Work is everything on this Mac for Claude: its account is not identified.")
        let notCovered = page([], [work(recordsFrom: "2026-11-01")])
        XCTAssertEqual(cell(notCovered, "Tokens"), ["1.2M"])
        XCTAssertEqual(notCovered.footerNotes.first, "Work is your current account’s on this Mac.")
    }

    func testActiveDays() {
        XCTAssertEqual(cell(page([], [work(busiest: "2026-12-09")]), "Active days"), ["24 of 30 days", "Busiest Wed Dec 9"])
        XCTAssertEqual(cell(page([], [work(period: .sevenDays, activeDays: 1, busiest: "2026-12-18")], period: .sevenDays),
                            "Active days"), ["1 of 7 days", "Busiest Fri Dec 18"])
        XCTAssertEqual(cell(page([], [work(period: .twelveMonths, activeDays: 81, recordsFrom: "2026-09-20")],
                                 period: .twelveMonths), "Active days"), ["81 days"])
        XCTAssertEqual(cell(page([], [work(period: .twelveMonths, activeDays: 1, recordsFrom: "2026-09-20")],
                                 period: .twelveMonths), "Active days"), ["1 day"])
        XCTAssertEqual(cell(page([], [work(period: .twelveMonths, activeDays: 200)], period: .twelveMonths), "Active days"),
                       ["200 of 365 days"], "no busiest day on 12 months")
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

    func testSessionsAndValue() {
        XCTAssertEqual(cell(page([], [work()]), "Sessions and est. value"), ["164 sessions · est. token value $1,460"])
        XCTAssertEqual(cell(page([], [work(.codex, sessions: 1, value: 12.34)]), "Sessions and est. value", .codex),
                       ["1 thread · est. token value $12"])
        XCTAssertEqual(cell(page([], [work(.codex, sessions: 3, value: 4.2)]), "Sessions and est. value", .codex),
                       ["3 threads · est. token value $4.20"])
        XCTAssertEqual(cell(page([], [work(sessions: 1, approximate: true)]), "Sessions and est. value"),
                       ["1 session · est. token value ≈ $1,460"])
        let unpriced = page([], [work(approximate: true)], prices: nil)
        XCTAssertEqual(cell(unpriced, "Sessions and est. value"), ["164 sessions"])
        XCTAssertEqual(cell(page([], [work(sessions: 1_164, value: 12_480)]), "Sessions and est. value"),
                       ["1,164 sessions · est. token value $12,480"], "a count over a thousand is grouped")
        XCTAssertEqual(cell(page([], [work(.codex, sessions: 25_000)], prices: nil), "Sessions and est. value", .codex),
                       ["25,000 threads"])
        XCTAssertEqual(unpriced.footerNotes, ["Work is your current account’s on this Mac."])
    }

    /// A tool with limit facts and no local work keeps its column; work that could not be read is
    /// never "no work".
    func testNoLocalWorkAndUnreadWork() {
        let p = page([limits(.codex, closed: closed(2, last: "2026-12-10", seconds: 60))], [work(.claude), noWork(.codex)])
        XCTAssertEqual(p.tools, [.claude, .codex])
        XCTAssertEqual(cell(p, "Tokens", .codex), ["No local work"])
        for label in ["Active days", "Top projects by tokens", "Top models by tokens", "Sessions and est. value"] {
            XCTAssertEqual(cell(p, label, .codex), [], label)
        }
        let unread = page([limits(.codex, closed: closed(0))], [unreadWork(.codex)])
        XCTAssertEqual(cell(unread, "Tokens", .codex), ["Kvotar couldn’t read its records just now"])
        XCTAssertEqual(unread.work.map(\.label), ["Tokens", "Active days", "Top projects by tokens",
                                                  "Top models by tokens", "Sessions and est. value"])
    }

    // MARK: Footer

    func testFooterNotes() {
        let both = page([], [work(.claude, approximate: true), work(.codex)])
        XCTAssertEqual(both.footerNotes, [
            "Work is your current accounts’ on this Mac.",
            "Est. token value is this work at API rates checked Dec 1. Not a bill, and not what you paid.",
            "≈ includes models priced at a fallback rate."])
        XCTAssertEqual(both.planCheckLink, "Is your plan right? Plan Check ›")
        XCTAssertEqual(page([], [work(.codex)]).footerNotes, [
            "Work is your current account’s on this Mac.",
            "Est. token value is this work at API rates checked Dec 1. Not a bill, and not what you paid."])
    }

    /// A stamp that is no date is no price table: no value, no value note.
    func testAStampThatIsNoDateIsNoPriceTable() {
        for stamp in ["2026-02-30", "2026-13-01", "2026-12", "checked", "2026-extra-12-01", "2026-12-01-"] {
            let p = page([], [work()], prices: stamp)
            XCTAssertEqual(cell(p, "Sessions and est. value"), ["164 sessions"], stamp)
            XCTAssertEqual(p.footerNotes, ["Work is your current account’s on this Mac."], stamp)
        }
    }

    /// The price table's own date, whatever the page's time zone.
    func testThePriceDateIsTheTablesOwn() {
        calendar.timeZone = TimeZone(identifier: "Pacific/Honolulu")!
        now = d("2026-12-19 15:00")
        XCTAssertEqual(page([], [work()], prices: "2026-12-01").footerNotes[1],
                       "Est. token value is this work at API rates checked Dec 1. Not a bill, and not what you paid.")
    }

    /// Whose work: one note for every tool whose work was read and holds work.
    func testWhoseWork() {
        XCTAssertEqual(page([], [work(.claude), work(.codex, ownerKnown: false)]).footerNotes.first,
                       "Claude’s work is your current account’s. Work is everything on this Mac for Codex: its account is not identified.")
        XCTAssertEqual(page([], [work(.claude, ownerKnown: false), work(.codex, ownerKnown: false)]).footerNotes.first,
                       "Work is everything on this Mac for Claude and Codex: their accounts are not identified.")
        XCTAssertEqual(page([], [work(.claude, ownerKnown: false), unreadWork(.codex)]).footerNotes.first,
                       "Work is everything on this Mac for Claude: its account is not identified.", "unknown + unread")
        let codexIdle = Work(tool: .codex, start: start(), end: now, daysInRange: 30, work: nil, recordsFrom: nil,
                             isCovered: true, isUnread: false, ownerKnown: false)
        XCTAssertEqual(page([limits(.codex, closed: closed(0))], [work(.claude), codexIdle]).footerNotes.first,
                       "Work is your current account’s on this Mac.", "unknown + no work")
        XCTAssertEqual(page([limits(.claude, closed: closed(0)), limits(.codex, closed: closed(0))],
                            [noWork(.claude), unreadWork(.codex)]).footerNotes, [], "no work on either")
        XCTAssertEqual(page([limits(.codex, closed: closed(0))], [work(.claude, ownerKnown: false), noWork(.codex)])
                        .footerNotes.first,
                       "Work is everything on this Mac for Claude: its account is not identified.",
                       "unidentified work beside a tool read with none")
        let idle = page([limits(.claude, closed: closed(0)), limits(.codex, closed: closed(0))],
                        [noWork(.claude), noWork(.codex)])
        XCTAssertEqual(idle.tools, [.claude, .codex])
        XCTAssertEqual(idle.footerNotes, [], "two tools read, neither with work")
        XCTAssertEqual(cell(idle, "Tokens", .claude), ["No local work"])
        XCTAssertEqual(cell(idle, "Tokens", .codex), ["No local work"])
    }
}
