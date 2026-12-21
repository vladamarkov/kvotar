import Foundation
import XCTest
import KvotarCore
@testable import KvotarUI

/// The History page's headline and supporting line (docs/spec/history-v2.md, "The headline"):
/// the first rule that applies, over what was read.
final class HistoryPageHeadlineTests: HistoryPageTestCase {

    private func lead(_ page: Page) -> [String?] { [page.headline, page.supporting] }

    // MARK: 1 and 2: access closed

    func testOneToolClosedWithKnownLengthsAndTheOtherWatched() {
        let page = page([limits(.claude, closed: closed(4, last: "2026-12-10 09:00", seconds: 13_200)),
                         limits(.codex, closed: closed(0))], [work(.claude), work(.codex)])
        XCTAssertEqual(lead(page), ["Claude access closed 4 times",
                                    "Last on Dec 10. About 3h 40m unavailable in total. Codex: no stop recorded."])
    }

    func testOnceAndAnUnknownLengthSayNoTotal() {
        let page = page([limits(.claude, closed: closed(1, last: "2026-12-10", withoutLength: 1, stillClosed: true))],
                        [work(.claude)])
        XCTAssertEqual(lead(page), ["Claude access closed once", "Last on Dec 10."])
    }

    /// `Codex: no stop recorded.` only for stops read and watched for the whole period.
    func testTheOtherToolIsNamedOnlyWhenWatchedForTheWholePeriod() {
        let claude = limits(.claude, closed: closed(2, last: "2026-12-10", seconds: 600))
        for codex in [limits(.codex, closed: closed(0), stops: "2026-12-01"),
                      limits(.codex, closed: nil, windows: weeks([40])),
                      limits(.codex, closed: nil, windows: weeks([40]), unread: [.stops])] {
            let page = page([claude, codex], [work(.claude), work(.codex)])
            XCTAssertEqual(lead(page), ["Claude access closed twice", "Last on Dec 10. About 10m unavailable in total."])
        }
        let fromStart = page([claude, limits(.codex, closed: closed(0), stops: "2026-11-20")], [work(.claude)])
        XCTAssertEqual(fromStart.supporting, "Last on Dec 10. About 10m unavailable in total. Codex: no stop recorded.")
        // Watched from 23:00 of the first day: its first 23 hours were not watched.
        let lateFirstDay = page([claude, limits(.codex, closed: closed(0), stops: "2026-11-20 23:00")], [work(.claude)])
        XCTAssertEqual(lateFirstDay.supporting, "Last on Dec 10. About 10m unavailable in total.")
    }

    func testBothToolsClosed() {
        let page = page([limits(.claude, closed: closed(4, last: "2026-12-10", seconds: 100)),
                         limits(.codex, closed: closed(1, last: "2026-12-12", seconds: 100))], [])
        XCTAssertEqual(lead(page), ["Access closed 5 times", "Claude 4 times, Codex once. Last on Dec 12."])
    }

    /// A closing that was read stands beside a part that was not.
    func testAClosingStandsBesideAnUnreadPart() {
        let page = page([limits(.claude, closed: closed(3, last: "2026-12-01", seconds: 7_200), unread: [.readings]),
                         limits(.codex, unread: [.stops, .readings])], [work(.claude), unreadWork(.codex)])
        XCTAssertEqual(lead(page), ["Claude access closed 3 times", "Last on Dec 1. About 2h unavailable in total."])
    }

    // MARK: 3: a limit reached

    func testEachKindOfLimitReached() {
        let cases: [(Facts, String)] = [
            (limits(.claude, closed: closed(0), windows: [
                window(end: "2026-12-03", hit: "2026-12-01", access: .creditsSpent),
                window(end: "2026-12-10", hit: "2026-12-09", access: .creditsSpent)]),
             "Claude’s weekly limit was reached twice"),
            (limits(.codex, closed: closed(0), windows: [window(.monthWindow, end: "2026-12-05", hit: "2026-12-01")]),
             "Codex’s monthly limit was reached once"),
            (limits(.claude, closed: closed(0), windows: [window(.monthPool, end: "2026-12-01", hit: "2026-11-28")]),
             "Claude’s calendar-month limit was reached once"),
            (limits(.claude, closed: closed(0), windows: [
                window(.model(key: "fable", name: "Fable"), end: "2026-12-10", hit: "2026-12-08")]),
             "Claude’s Fable weekly limit was reached once"),
            (limits(.claude, closed: closed(0), windows: [
                window(.model(key: "m-1", name: nil), end: "2026-12-10", hit: "2026-12-08")]),
             "One of Claude’s model limits was reached once"),
            (limits(.claude, closed: closed(0), windows: [
                window(.fiveHour, end: "2026-12-10 05:00", hit: "2026-12-10 04:00"),
                window(.fiveHour, end: "2026-12-11 05:00", hit: "2026-12-11 04:00"),
                window(.fiveHour, end: "2026-12-12 05:00", hit: "2026-12-12 04:00")]),
             "Claude’s 5-hour limit was reached 3 times"),
        ]
        for (facts, headline) in cases {
            XCTAssertEqual(page([facts], []).headline, headline)
        }
    }

    /// The longest kind any shown tool reached is named: weekly before monthly, monthly before a
    /// model's, a model's before 5-hour; the provider's month before the calendar month.
    func testTheLongestKindReachedIsNamed() {
        let five = window(.fiveHour, end: "2026-12-10 05:00", hit: "2026-12-10 04:00")
        let model = window(.model(key: "fable", name: "Fable"), end: "2026-12-10", hit: "2026-12-08")
        let pool = window(.monthPool, end: "2026-12-01", hit: "2026-11-28")
        let month = window(.monthWindow, end: "2026-12-05", hit: "2026-12-01")
        let week = window(end: "2026-12-17", hit: "2026-12-16")
        XCTAssertEqual(page([limits(.claude, windows: [five, five, model])], []).headline,
                       "Claude’s Fable weekly limit was reached once")
        XCTAssertEqual(page([limits(.claude, windows: [model]), limits(.codex, windows: [pool])], []).headline,
                       "Codex’s calendar-month limit was reached once")
        XCTAssertEqual(page([limits(.codex, windows: [pool, month])], []).headline,
                       "Codex’s monthly limit was reached once")
        XCTAssertEqual(page([limits(.claude, windows: [month]), limits(.codex, windows: [week])], []).headline,
                       "Codex’s weekly limit was reached once")
    }

    func testWhatTheStopRecordSaysOfTheHits() {
        func supporting(_ accesses: [Facts.Access], unread: Set<Facts.Unread> = []) -> String? {
            let windows = accesses.enumerated().map { i, a in
                window(end: iso(d("2026-12-03") + Double(i) * 7 * day), hit: iso(d("2026-12-02") + Double(i) * 7 * day),
                       access: a)
            }
            return page([limits(.claude, closed: unread.isEmpty ? closed(0) : nil, windows: windows, unread: unread)],
                        []).supporting
        }
        XCTAssertEqual(supporting([.creditsSpent, .creditsSpent]), "Work went on with usage credits.")
        XCTAssertEqual(supporting([.creditsSpent, .creditsAvailable]), "Access stayed open.")
        XCTAssertEqual(supporting([.creditsAvailable]), "Access stayed open.")
        XCTAssertNil(supporting([.creditsSpent, .unknown]), "the stop record says nothing of one")
        XCTAssertNil(supporting([.creditsSpent, .closed]), "a closing before the period")
        XCTAssertNil(supporting([.creditsSpent], unread: [.stops]), "the stop record was not read")
    }

    /// One tool is named: the one with more hits of the kind, Claude on a tie. The other's own count
    /// follows; nothing is added across them.
    func testOneToolIsNamedAndTheOthersCountFollows() {
        let two = [window(end: "2026-12-03", hit: "2026-12-02", access: .creditsSpent),
                   window(end: "2026-12-10", hit: "2026-12-09", access: .creditsSpent)]
        let one = [window(end: "2026-12-10", hit: "2026-12-09", access: .creditsSpent)]
        var p = page([limits(.claude, windows: one), limits(.codex, windows: two)], [])
        XCTAssertEqual(lead(p), ["Codex’s weekly limit was reached twice",
                                 "Claude’s once. Work went on with usage credits."])
        p = page([limits(.claude, windows: one), limits(.codex, windows: one)], [])
        XCTAssertEqual(lead(p), ["Claude’s weekly limit was reached once",
                                 "Codex’s once. Work went on with usage credits."])
        XCTAssertFalse(p.allStrings.contains { $0.contains("limits were reached") })
    }

    /// The access words are proved for the named tool's hits; beside the other tool's they carry
    /// the name unless they hold for every hit mentioned.
    func testTheAccessWordsBelongToTheNamedToolsHits() {
        let spent = [window(end: "2026-12-03", hit: "2026-12-02", access: .creditsSpent),
                     window(end: "2026-12-10", hit: "2026-12-09", access: .creditsSpent)]
        let open = [window(end: "2026-12-03", hit: "2026-12-02", access: .creditsAvailable),
                    window(end: "2026-12-10", hit: "2026-12-09", access: .creditsAvailable)]
        for other in [Facts.Access.unknown, .closed, .creditsAvailable] {
            let p = page([limits(.claude, windows: spent),
                          limits(.codex, windows: [window(end: "2026-12-10", hit: "2026-12-09", access: other)])], [])
            XCTAssertEqual(p.supporting, "Codex’s once. Claude’s work went on with usage credits.", "\(other)")
        }
        let openBeside = page([limits(.claude, windows: open),
                               limits(.codex, windows: [window(end: "2026-12-10", hit: "2026-12-09", access: .unknown)])], [])
        XCTAssertEqual(openBeside.supporting, "Codex’s once. Claude’s access stayed open.")
        let both = page([limits(.claude, windows: open),
                         limits(.codex, windows: [window(end: "2026-12-10", hit: "2026-12-09", access: .creditsSpent)])], [])
        XCTAssertEqual(both.supporting, "Codex’s once. Access stayed open.")
    }

    /// The tool with more model hits is named, then its model with the most; the other tool names
    /// its own model.
    func testModelsNameTheirOwnModel() {
        let claude = [window(.model(key: "fable", name: "Fable"), end: "2026-12-03", hit: "2026-12-02"),
                      window(.model(key: "fable", name: "Fable"), end: "2026-12-10", hit: "2026-12-09"),
                      window(.model(key: "opus", name: "Opus"), end: "2026-12-10", hit: "2026-12-09")]
        let codex = [window(.model(key: "gpt-6", name: "GPT-6"), end: "2026-12-10", hit: "2026-12-09")]
        let p = page([limits(.claude, windows: claude), limits(.codex, windows: codex)], [])
        XCTAssertEqual(lead(p), ["Claude’s Fable weekly limit was reached twice", "Codex’s GPT-6 weekly limit once."])
        let unnamed = page([limits(.codex, windows: codex + [
            window(.model(key: "x", name: nil), end: "2026-12-03", hit: "2026-12-02"),
            window(.model(key: "a", name: "Alpha"), end: "2026-12-03", hit: "2026-12-02")]),
                            limits(.claude, windows: [window(.model(key: "y", name: nil), end: "2026-12-10",
                                                             hit: "2026-12-09")])], [])
        XCTAssertEqual(lead(unnamed), ["Codex’s Alpha weekly limit was reached once",
                                       "One of Claude’s model limits once."], "tie: by name, the unnamed last")
    }

    /// An earlier reading that names no reset counts no week, even at 100 %.
    func testAnEarlierReadingWithNoResetNeverReachesALimit() {
        let p = page([limits(.claude, closed: closed(0), windows: weeks([40]),
                             unplaced: .init(highestPct: 100, highestAt: d("2026-12-05"), reachedAt: d("2026-12-05")))],
                     [])
        XCTAssertEqual(lead(p), ["No stop recorded", "Claude’s weekly limit ended at 40% on Dec 17."])
    }

    // MARK: 4: watched, nothing reached

    func testNoStopRecordedWithEachToolsNewestWeek() {
        var p = page([limits(.claude, closed: closed(0), windows: weeks([60, 81])),
                      limits(.codex, closed: closed(0), windows: weeks([55]))], [])
        XCTAssertEqual(lead(p), ["No stop recorded", "Claude’s weekly limit ended at 81% on Dec 17, Codex’s at 55%."])
        p = page([limits(.claude, closed: closed(0), windows: weeks([81])),
                  limits(.codex, closed: closed(0), windows: weeks([55], last: "2026-12-15"))], [])
        XCTAssertEqual(p.supporting, "Claude’s weekly limit ended at 81% on Dec 17, Codex’s at 55% on Dec 15.")
        p = page([limits(.claude, closed: closed(0))], [work(.claude)])
        XCTAssertEqual(lead(p), ["No stop recorded", nil])
    }

    /// Below 100 a reading never prints `100%`.
    func testAReadingJustBelowTheLimitReadsNinetyNine() {
        let p = page([limits(.claude, closed: closed(0), windows: weeks([99.6]))], [])
        XCTAssertEqual(p.supporting, "Claude’s weekly limit ended at 99% on Dec 17.")
    }

    /// `No stop recorded` is page-wide only when every shown tool's stops were read and watched.
    func testOneToolWatchedIsNamed() {
        for codex in [limits(.codex, windows: weeks([30]), unread: [.stops]), limits(.codex, windows: weeks([30]))] {
            let p = page([limits(.claude, closed: closed(0), windows: weeks([70])), codex], [])
            XCTAssertEqual(lead(p), ["Claude: no stop recorded",
                                     "Claude’s weekly limit ended at 70% on Dec 17, Codex’s at 30%."])
        }
        let weeksUnread = page([limits(.claude, closed: closed(0), windows: weeks([70])),
                                limits(.codex, closed: closed(0), unread: [.weekEnds])], [])
        XCTAssertEqual(lead(weeksUnread), ["No stop recorded", "Claude’s weekly limit ended at 70% on Dec 17."])
    }

    // MARK: 5: the work

    func testWorkWithNoLimitRecords() {
        let claude = work(.claude, activeDays: 20)
        let codex = work(.codex, activeDays: 25)
        var p = page([], [claude, codex])
        XCTAssertEqual(lead(p), ["25 active days out of 30", "Kvotar has no limit readings for these dates."],
                       "days on which either tool worked")
        p = page([], [work(.claude, on: ["2026-12-01", "2026-12-02", "2026-12-03"]),
                      work(.codex, on: ["2026-12-03", "2026-12-04"])])
        XCTAssertEqual(p.headline, "4 active days out of 30", "a union of the days, not the larger count")
        p = page([], [work(.claude, activeDays: 1)])
        XCTAssertEqual(p.headline, "1 active day out of 30")
        p = page([], [work(.claude, period: .twelveMonths, activeDays: 81, recordsFrom: "2026-09-20")],
                 period: .twelveMonths)
        XCTAssertEqual(lead(p), ["81 active days", "Kvotar has no limit readings for these dates."])
    }

    /// Limit windows with no stop record watched: the work leads, with the newest week; and never
    /// `no limit readings` beside readings or an unread part.
    func testWorkLeadsWhereNoStopWasWatched() {
        var p = page([limits(.claude, windows: weeks([30, 64]))], [work(.claude, activeDays: 12)])
        XCTAssertEqual(lead(p), ["12 active days out of 30", "Claude’s weekly limit ended at 64% on Dec 17."])
        p = page([limits(.claude, unread: [.readings])], [work(.claude, activeDays: 12)])
        XCTAssertEqual(lead(p), ["12 active days out of 30", nil])
    }

    func testUnreadWorkNamesTheToolThatWasRead() {
        let p = page([], [work(.claude, activeDays: 5), unreadWork(.codex)])
        XCTAssertEqual(lead(p), ["Claude: 5 active days out of 30", nil])
        let uncovered = page([], [work(.claude, period: .twelveMonths, activeDays: 81, recordsFrom: "2026-09-20"),
                                  unreadWork(.codex, period: .twelveMonths)], period: .twelveMonths)
        XCTAssertEqual(uncovered.headline, "Claude: 81 active days")
    }

    func testNoWorkEither() {
        var p = page([limits(.claude, unread: [.stops])], [unreadWork(.claude)])
        XCTAssertEqual(lead(p), ["Kvotar couldn’t read its records just now", nil])
        p = page([limits(.claude, windows: weeks([20, 45]))], [noWork(.claude)])
        XCTAssertEqual(lead(p), ["No stop records for these dates", "Claude’s weekly limit ended at 45% on Dec 17."])
    }

    // MARK: 6: nothing

    func testNothingIsTheEmptyLineOfThePeriod() {
        for (period, words) in [(HistoryPeriod.sevenDays, "7 days"), (.thirtyDays, "30 days"), (.twelveMonths, "12 months")] {
            let p = page([limits(.claude, period: period, stops: nil, readings: nil)], [noWork(.claude, period: period)],
                         period: period)
            XCTAssertTrue(p.isEmpty)
            XCTAssertEqual(p.headline, "No local Claude Code or Codex activity in the last \(words) yet.")
            XCTAssertEqual(p.emptyLine, p.headline)
            XCTAssertNil(p.supporting)
            XCTAssertEqual(p.limits, [])
            XCTAssertEqual(p.work, [])
        }
        XCTAssertEqual(HistoryDisplay.emptyReportMessage,
                       "No local Claude Code or Codex activity in the last \(HistoryReport.periodDays) days yet.",
                       "the old modes' sentence stays as it is")
    }
}
