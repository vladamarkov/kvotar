import Foundation
import XCTest
import KvotarCore
@testable import KvotarUI

/// The History page's headline and supporting line (docs/spec/history-v2.md, "The headline"):
/// the first rule that applies, over what was read.
final class HistoryPageHeadlineTests: HistoryPageTestCase {

    private func lead(_ page: Page) -> [String?] { [page.headline, page.supporting] }

    // MARK: 1: unavailable

    func testOneToolUnavailable() {
        let page = page([limits(.claude, closed: closed(4, last: "2026-12-10 09:00", seconds: 4 * 3_600 + 5 * 60)),
                         limits(.codex, closed: closed(0))], [work(.claude), work(.codex)])
        XCTAssertEqual(lead(page), ["Claude was unavailable 4 times", "Last on Dec 10 · about 4h 5m in total."])
    }

    /// A total only where every length is known; under a minute stays `Under 1m`.
    func testTheTotalInTheLead() {
        XCTAssertEqual(lead(page([limits(closed: closed(1, last: "2026-12-10", withoutLength: 1, stillClosed: true))], [])),
                       ["Claude was unavailable once", "Last on Dec 10."])
        XCTAssertEqual(lead(page([limits(closed: closed(1, last: "2026-12-10", seconds: 30))], [])),
                       ["Claude was unavailable once", "Last on Dec 10 · Under 1m in total."])
        XCTAssertEqual(lead(page([limits(closed: closed(2, seconds: 7_200))], [])),
                       ["Claude was unavailable twice", "About 2h in total."])
    }

    /// The tool with more closings is named, Claude on a tie; the other's own count follows, and
    /// nothing is added across tools.
    func testBothToolsUnavailable() {
        let more = page([limits(.claude, closed: closed(1, last: "2026-12-12", seconds: 60)),
                         limits(.codex, closed: closed(4, last: "2026-12-10", seconds: 3_600))], [])
        XCTAssertEqual(lead(more), ["Codex was unavailable 4 times",
                                    "Last on Dec 10 · about 1h in total. Claude was unavailable once."])
        let tie = page([limits(.claude, closed: closed(2, last: "2026-12-12", seconds: 60)),
                        limits(.codex, closed: closed(2, last: "2026-12-10", seconds: 3_600))], [])
        XCTAssertEqual(tie.headline, "Claude was unavailable twice")
        XCTAssertFalse((tie.supporting ?? "").contains("4"), "never a sum")
    }

    /// One record of a stop counts once however many closings it holds: the count is the facts'.
    func testTheCountIsTheStopsCount() {
        XCTAssertEqual(page([limits(closed: closed(3, last: "2026-12-10", seconds: 60))], []).headline,
                       "Claude was unavailable 3 times")
    }

    func testAClosingStandsBesideAnUnreadPart() {
        let page = page([limits(.claude, closed: closed(3, last: "2026-12-01", seconds: 7_200), unread: [.readings]),
                         limits(.codex, unread: [.stops, .readings])], [work(.claude), unreadWork(.codex)])
        XCTAssertEqual(lead(page), ["Claude was unavailable 3 times", "Last on Dec 1 · about 2h in total."])
    }

    // MARK: 2: a limit reached

    func testEachKindOfLimitReached() {
        let cases: [(Facts, String)] = [
            (limits(closed: closed(0), windows: weeks([60, 100, 100])), "Claude reached its weekly limit twice"),
            (limits(closed: closed(0), windows: [window(.monthWindow, end: "2026-12-10", hit: "2026-12-01")]),
             "Claude reached its monthly limit once"),
            (limits(closed: closed(0), windows: [window(.monthPool, end: "2026-12-01", hit: "2026-11-28")]),
             "Claude reached its calendar-month limit once"),
            (limits(closed: closed(0), windows: [window(.model(key: "f", name: "Fable"), end: "2026-12-10", hit: "2026-12-09")]),
             "Claude reached its Fable weekly limit once"),
            (limits(closed: closed(0), windows: [window(.model(key: "m", name: nil), end: "2026-12-10", hit: "2026-12-09")]),
             "Claude reached one of its model limits once"),
            (limits(closed: closed(0), windows: (0..<3).map { i in
                window(.fiveHour, end: iso(d("2026-12-01 05:00") + Double(i) * day), hit: iso(d("2026-12-01 04:00") + Double(i) * day))
            }), "Claude reached its 5-hour limit 3 times"),
        ]
        for (facts, headline) in cases {
            XCTAssertEqual(page([facts], []).headline, headline)
        }
    }

    /// The longest kind any tool reached, and the tool with more of it (Claude on a tie).
    func testTheLongestKindAndTheToolWithMore() {
        let p = page([limits(.claude, closed: closed(0), windows: weeks([100]) + [
                        window(.fiveHour, end: "2026-12-01 05:00", hit: "2026-12-01 04:00")]),
                      limits(.codex, closed: closed(0), windows: weeks([100, 100]))], [])
        XCTAssertEqual(lead(p), ["Codex reached its weekly limit twice", "Claude reached its weekly limit once."])
    }

    /// The supporting line: the other tool's own hits of the kind where it has any, else what the
    /// stop record proves of every named hit. Spending must be proven at every hit; credits only
    /// available prove no continued work.
    func testTheSupportingLine() {
        let spent = page([limits(closed: closed(0), windows: [
            window(end: "2026-12-03", hit: "2026-12-02", access: .creditsSpent),
            window(end: "2026-12-10", hit: "2026-12-09", access: .creditsSpent)])], [])
        XCTAssertEqual(lead(spent), ["Claude reached its weekly limit twice", "Work continued on usage credits."])
        let mixed = page([limits(closed: closed(0), windows: [
            window(end: "2026-12-03", hit: "2026-12-02", access: .creditsSpent),
            window(end: "2026-12-10", hit: "2026-12-09", access: .creditsAvailable)])], [])
        XCTAssertEqual(mixed.supporting, "Access stayed open.")
        let unknown = page([limits(closed: closed(0), windows: [
            window(end: "2026-12-03", hit: "2026-12-02", access: .creditsSpent),
            window(end: "2026-12-10", hit: "2026-12-09", access: .unknown)])], [])
        XCTAssertNil(unknown.supporting)
        let unread = page([limits(closed: nil, windows: [window(end: "2026-12-03", hit: "2026-12-02", access: .creditsSpent)],
                                  unread: [.stops])], [])
        XCTAssertNil(unread.supporting)
        let other = page([limits(.claude, closed: closed(0), windows: [window(end: "2026-12-03", hit: "2026-12-02",
                                                                                access: .creditsSpent)]),
                          limits(.codex, closed: closed(0), windows: weeks([100]))], [])
        XCTAssertEqual(other.supporting, "Codex reached its weekly limit once.", "the other tool's hit first")
    }

    /// A model is named by the model its tool reached most often; the other tool names its own.
    func testModelsNameTheirOwnModel() {
        let p = page([limits(.claude, closed: closed(0), windows: [
                        window(.model(key: "f", name: "Fable"), end: "2026-12-03", hit: "2026-12-02"),
                        window(.model(key: "f", name: "Fable"), end: "2026-12-10", hit: "2026-12-09")]),
                      limits(.codex, closed: closed(0), windows: [
                        window(.model(key: "g", name: "GPT-6"), end: "2026-12-10", hit: "2026-12-09")])], [])
        XCTAssertEqual(lead(p), ["Claude reached its Fable weekly limit twice", "Codex reached its GPT-6 weekly limit once."])
    }

    /// An earlier reading that names no reset never makes this rule, even at 100 %.
    func testAnEarlierReadingNeverReachesALimit() {
        let p = page([limits(closed: closed(0), windows: weeks([40]),
                             unplaced: .init(highestPct: 100, highestAt: d("2026-12-04"), reachedAt: d("2026-12-04")))], [])
        XCTAssertEqual(lead(p), ["Claude’s highest weekly reading was 100% on Dec 4", nil])
    }

    // MARK: 3: the highest reading

    func testTheHighestReading() {
        let p = page([limits(.claude, closed: closed(0), windows: weeks([60, 95])),
                      limits(.codex, closed: closed(0), windows: weeks([81, 40]))], [])
        XCTAssertEqual(lead(p), ["Claude’s highest weekly reading was 95%", "Codex’s highest weekly reading was 81%."])
        let one = page([limits(.claude, closed: closed(0), windows: weeks([60, 95]))], [])
        XCTAssertEqual(lead(one), ["Claude’s highest weekly reading was 95%", nil], "no runner-up, none said")
        XCTAssertEqual(page([limits(closed: closed(0), windows: weeks([99.7]))], []).headline,
                       "Claude’s highest weekly reading was 99%")
    }

    /// Raw readings over every limit a row shows decide; the real limit is named on each side.
    func testTheHighestReadingOfAnyLimit() {
        let p = page([limits(.claude, closed: closed(0), windows: weeks([70]) + [
                        window(.model(key: "f", name: "Fable"), end: "2026-12-10", peak: 93)]),
                      limits(.codex, closed: closed(0), windows: weeks([60]) + [
                        window(.fiveHour, end: "2026-12-12 05:00", peak: 98)])], [])
        XCTAssertEqual(lead(p), ["Codex’s highest 5-hour reading was 98%", "Claude’s highest Fable weekly reading was 93%."])
        let month = page([limits(closed: closed(0), windows: [window(.monthWindow, end: "2026-12-10", peak: 60)])], [])
        XCTAssertEqual(month.headline, "Claude’s highest monthly reading was 60%")
        let pool = page([limits(closed: closed(0), windows: [window(.monthPool, end: "2026-12-01", peak: 60)])], [])
        XCTAssertEqual(pool.headline, "Claude’s highest calendar-month reading was 60%")
        let unnamed = page([limits(closed: closed(0), windows: [window(.model(key: "m", name: nil), end: "2026-12-10", peak: 50)])],
                           [])
        XCTAssertEqual(unnamed.headline, "Claude’s highest model weekly reading was 50%")
    }

    /// A calendar month the row hides never leads.
    func testAHiddenCalendarMonthNeverLeads() {
        let p = page([limits(closed: closed(0), windows: [window(.monthWindow, end: "2026-12-10", peak: 60),
                                                           window(.monthPool, end: "2026-12-01", peak: 98)])], [])
        XCTAssertEqual(p.headline, "Claude’s highest monthly reading was 60%")
    }

    /// Ties: the later end, then the limit's priority, then Claude.
    func testTies() {
        let later = page([limits(.claude, closed: closed(0), windows: [window(end: "2026-12-10", peak: 80)]),
                          limits(.codex, closed: closed(0), windows: [window(end: "2026-12-17", peak: 80)])], [])
        XCTAssertEqual(later.headline, "Codex’s highest weekly reading was 80%")
        let priority = page([limits(.claude, closed: closed(0), windows: [window(.fiveHour, end: "2026-12-10", peak: 80)]),
                             limits(.codex, closed: closed(0), windows: [window(end: "2026-12-10", peak: 80)])], [])
        XCTAssertEqual(priority.headline, "Codex’s highest weekly reading was 80%")
        let claude = page([limits(.claude, closed: closed(0), windows: [window(end: "2026-12-10", peak: 80)]),
                           limits(.codex, closed: closed(0), windows: [window(end: "2026-12-10", peak: 80)])], [])
        XCTAssertEqual(claude.headline, "Claude’s highest weekly reading was 80%")
    }

    /// The Claude app's undated reading: a dated headline, no week count.
    func testAnEarlierReadingLeadsWithItsDate() {
        let p = page([limits(closed: closed(0), windows: weeks([40]),
                             unplaced: .init(highestPct: 93, highestAt: d("2026-12-04"), reachedAt: nil))], [])
        XCTAssertEqual(p.headline, "Claude’s highest weekly reading was 93% on Dec 4")
    }

    // MARK: 4: work and the rest

    func testWorkWithNoLimitRecords() {
        let p = page([limits(.claude, stops: nil, readings: nil), limits(.codex, stops: nil, readings: nil)],
                     [work(.claude, activeDays: 22), work(.codex, activeDays: 25)])
        XCTAssertEqual(lead(p), ["25 active days out of 30", "Kvotar has no limit readings for these dates."])
        let partly = page([], [work(.claude, period: .twelveMonths, activeDays: 81, recordsFrom: "2026-09-20")],
                          period: .twelveMonths)
        XCTAssertEqual(partly.headline, "81 active days")
    }

    func testUnreadWorkNamesTheToolThatWasRead() {
        let p = page([], [work(.claude, activeDays: 5), unreadWork(.codex)])
        XCTAssertEqual(lead(p), ["Claude: 5 active days out of 30", nil])
    }

    /// No work and nothing reached: a dated change, else what was not read.
    func testNoWorkEither() {
        let plan = page([limits(closed: closed(0), changes: [change(.planChanged, "2026-12-14", old: "pro", new: "max")])],
                        [noWork()])
        XCTAssertEqual(lead(plan), ["Claude’s plan changed Pro → Max on Dec 14", nil])
        let account = page([limits(.codex, closed: closed(0), changes: [change(.accountSwitched, "2026-12-08")])], [])
        XCTAssertEqual(account.headline, "Codex’s account changed on Dec 8")
        let unread = page([limits(unread: [.readings])], [unreadWork()])
        XCTAssertEqual(lead(unread), ["Kvotar couldn’t read its records just now", nil])
        let quiet = page([limits(.claude, closed: closed(0))], [noWork(.claude)])
        XCTAssertTrue(quiet.isEmpty, "a zero count alone and no work is the empty page, never `No stop records`")
    }

    func testNothingIsTheEmptyLineOfThePeriod() {
        XCTAssertEqual(page([], []).headline, "No local Claude Code or Codex activity in the last 30 days yet.")
        XCTAssertEqual(page([], [], period: .twelveMonths).emptyLine,
                       "No local Claude Code or Codex activity in the last 12 months yet.")
    }
}
