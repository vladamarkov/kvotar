import Foundation
import XCTest
import KvotarCore
@testable import KvotarUI

/// Lines the History page could print falsely (code review 4 of the look round, findings 6–12 and
/// its known gaps): each case builds the facts that led to a false line and checks what the page
/// says instead.
final class HistoryPageTruthTests: HistoryPageTestCase {

    // MARK: Finding 6: a reading is a reading

    /// A first-day user: work today and a weekly reading today, no window ended yet. The page does
    /// not say there are no limit readings; it keeps the active-day lead and the table's neutral
    /// line.
    func testAFirstDayReadingIsNotNoReadings() {
        let p = page([limits(.claude, closed: closed(0), stops: "2026-12-19 09:00", readings: "2026-12-19 09:00")],
                     [work(.claude, activeDays: 1, recordsFrom: "2026-12-19", on: ["2026-12-19"])])
        XCTAssertEqual(p.headline, "1 active day")
        XCTAssertNil(p.supporting)
        XCTAssertEqual(p.limitsEmptyLine, "No completed limit windows to show")
    }

    /// A fresh install with no limit record at all: then, and only then, the stronger sentence.
    func testAFreshInstallHasNoReadings() {
        let none = { (tool: Tool) in self.limits(tool, closed: nil, stops: nil, readings: nil) }
        let p = page([none(.claude), none(.codex)], [work(.claude)])
        XCTAssertEqual(p.supporting, "Kvotar has no limit readings for these dates.")
        let unread = page([limits(.claude, closed: nil, stops: nil, readings: nil, unread: [.readings]), none(.codex)],
                          [work(.claude)])
        XCTAssertNotEqual(unread.supporting, "Kvotar has no limit readings for these dates.", "a failed read proves nothing")
        let unknown = page([none(.claude)], [work(.claude)])
        XCTAssertNil(unknown.supporting, "a tool whose record was not read at all proves nothing")
    }

    /// Review 5, finding 4: Codex has a weekly reading today, no window ended, no closing, no
    /// change and no work, so it has no column. Its reading is still a reading.
    func testAnotherToolsReadingWithNoColumnIsNotNoReadings() {
        let p = page([limits(.claude, closed: nil, stops: nil, readings: nil),
                      limits(.codex, closed: closed(0), stops: "2026-12-19 08:00", readings: "2026-12-19 08:00")],
                     [work(.claude)])
        XCTAssertEqual(p.tools, [.claude], "Codex has no column")
        XCTAssertNil(p.supporting)
        XCTAssertEqual(p.limitsEmptyLine, "No completed limit windows to show")
    }

    /// Review 6, finding 2: Codex's only reading is an open calendar month, from its runs: no
    /// window, no coverage date, no column. The page keeps the neutral line; with both sources
    /// truly empty it says the stronger sentence.
    func testAnOpenCalendarMonthIsNotNoReadings() {
        let empty = limits(.claude, closed: nil, stops: nil, readings: nil)
        let month = page([empty, limits(.codex, closed: closed(0), stops: "2026-12-19 08:00", readings: nil, recorded: true)],
                         [work(.claude)])
        XCTAssertEqual(month.tools, [.claude])
        XCTAssertNil(month.supporting)
        XCTAssertEqual(month.limitsEmptyLine, "No completed limit windows to show")
        let none = page([empty, limits(.codex, closed: nil, stops: nil, readings: nil)], [work(.claude)])
        XCTAssertEqual(none.supporting, "Kvotar has no limit readings for these dates.")
    }

    /// Review 5, finding 4: a 5-hour reading in an open window starts no coverage date, and a
    /// failed run can leave no stop record; the readings still hold it, so no claim of none.
    func testAReadingNoCoverageDateNamesIsNotNoReadings() {
        let p = page([limits(.claude, closed: nil, stops: nil, readings: nil, recorded: true),
                      limits(.codex, closed: nil, stops: nil, readings: nil)],
                     [work(.claude)])
        XCTAssertNil(p.supporting)
    }

    // MARK: Finding 7: a column of work alone keeps its access facts

    func testAWorkOnlyColumnSaysWhatItsAccessRecordAllows() {
        let claude = limits(.claude, closed: closed(2, last: "2026-12-10", seconds: 600), windows: weeks([40]))
        let since = page([claude, limits(.codex, closed: closed(0), stops: "2026-12-16 09:00")], [work(.codex)])
        XCTAssertEqual(cell(since, "Unavailable", .codex), ["None recorded since Dec 16"])
        XCTAssertEqual(since.coverage[.codex], ["Access records since Dec 16"])
        XCTAssertTrue(since.limits.contains { $0.cells[1].texts == ["No completed limit windows to show"] })
        let none = page([claude, limits(.codex, closed: nil, stops: nil)], [work(.codex)])
        XCTAssertEqual(cell(none, "Unavailable", .codex), ["No access records for these dates"])
    }

    /// The neutral line never takes another tool's model row: that blank is the model's.
    func testTheNeutralLineStaysOutOfAnotherToolsModelRow() {
        let fable = window(.model(key: "f", name: "Fable"), end: "2026-12-10", peak: 40)
        let p = page([limits(.claude, closed: closed(0), windows: [fable]), limits(.codex, closed: closed(0))],
                     [work(.claude), work(.codex)])
        XCTAssertEqual(cell(p, "Fable weekly limit", .codex), [], "blank: Fable is Claude's")
        let neutral = p.limits.filter { $0.cells[1].texts == ["No completed limit windows to show"] }
        XCTAssertEqual(neutral.count, 1)
        XCTAssertNotEqual(neutral.first?.label, "Fable weekly limit")
        XCTAssertEqual(neutral.first?.cells[0].texts, [])
    }

    /// A change the page leaves out does not make a column on its own.
    func testAHiddenChangeAloneMakesNoColumn() {
        let p = page([limits(.claude, closed: closed(0), windows: weeks([40])),
                      limits(.codex, closed: closed(0), changes: [change(.accountRebound, "2026-12-10")])], [])
        XCTAssertEqual(p.tools, [.claude])
    }

    // MARK: Finding 8: no closing, no Unavailable row

    /// With no positive count, the row is not shown, even where a stop record could not be read.
    /// The failure stays visible under that tool's name.
    func testAnUnreadStopRecordAloneMakesNoRow() {
        let p = page([limits(.claude, closed: nil, windows: weeks([40]), unread: [.stops]),
                      limits(.codex, closed: closed(0), windows: weeks([40]))], [])
        XCTAssertFalse(labels(p).contains("Unavailable"))
        XCTAssertEqual(p.coverage[.claude], ["Access records couldn’t be read just now"])
        XCTAssertNil(p.coverage[.codex])
        // With the row, the failure is in its cell, not repeated under the name.
        let row = page([limits(.claude, closed: nil, windows: weeks([40]), unread: [.stops]),
                        limits(.codex, closed: closed(1, last: "2026-12-10", seconds: 60), windows: weeks([40]))], [])
        XCTAssertEqual(cell(row, "Unavailable"), ["Kvotar couldn’t read its records just now"])
        XCTAssertNil(row.coverage[.claude])
    }

    // MARK: Finding 9: a monthly high the cell does not show does not lead

    func testAHiddenCalendarMonthHighDoesNotLead() {
        let pool = window(.monthPool, end: "2026-12-01", peak: 73)
        let p = page([limits(.claude, closed: closed(0), windows: [pool], unread: [.readings])], [work(.claude)])
        XCTAssertEqual(cell(p, "Monthly limit"), ["Kvotar couldn’t read its records just now"])
        XCTAssertFalse(p.headline.contains("73%"), p.headline)
        XCTAssertFalse((p.supporting ?? "").contains("73%"))
        XCTAssertNil(p.limitsCaution)
    }

    // MARK: Finding 10: the other tool's hit of another kind

    func testTheOtherToolsHitOfAnotherKindIsNamed() {
        let claude = limits(.claude, closed: closed(0), windows: [
            window(end: "2026-12-17", hit: "2026-12-16", access: .creditsSpent)])
        let codex = limits(.codex, closed: closed(0), windows: [
            window(.fiveHour, end: "2026-12-12 10:00", hit: "2026-12-12 09:00")])
        let p = page([claude, codex], [])
        XCTAssertEqual(p.headline, "Claude reached its weekly limit once")
        XCTAssertEqual(p.supporting, "Codex reached its 5-hour limit once.")
        let alone = page([claude, limits(.codex, closed: closed(0), windows: weeks([40]))], [])
        XCTAssertEqual(alone.supporting, "Work continued on usage credits.", "the other reached nothing")
    }

    // MARK: Finding 11: which change a week spanned

    /// Dec 13–19: a week ending Dec 14 spans a change made Dec 11, before the period. The only
    /// change listed is Dec 18's: the week spanned `a plan change`, not `the change`.
    func testAWeekSpanningAnEarlierChangeIsNotTheNamedOne() {
        let early = window(end: "2026-12-14", plans: ("pro", "max"), changedInside: true)
        let p = page([limits(.claude, period: .sevenDays, closed: closed(0), windows: [early],
                             changes: [change(.planChanged, "2026-12-18", old: "max", new: "pro")])], [],
                     period: .sevenDays)
        XCTAssertTrue(cell(p, "Changes").contains("1 week spanned a plan change"), "\(cell(p, "Changes"))")
        let named = window(end: "2026-12-17", plans: ("max", "pro"), changedInside: true)
        let q = page([limits(.claude, period: .sevenDays, closed: closed(0), windows: [named],
                             changes: [change(.planChanged, "2026-12-15", old: "max", new: "pro")])], [],
                     period: .sevenDays)
        XCTAssertTrue(cell(q, "Changes").contains("1 week spanned the change"), "\(cell(q, "Changes"))")
    }

    // MARK: Finding 12: the Work table

    /// A year with limits and no readable work: no Active days row and no bare tool names.
    func testAWorklessYearPrintsNoEmptyBlocks() {
        let p = page([limits(.claude, period: .twelveMonths, closed: closed(0), windows: weeks([40])),
                      limits(.codex, period: .twelveMonths, closed: closed(0), windows: weeks([40]))],
                     [noWork(.claude, period: .twelveMonths), noWork(.codex, period: .twelveMonths)], period: .twelveMonths)
        XCTAssertEqual(p.work.map(\.label), ["Tokens"])
        XCTAssertNil(p.squaresKey)
    }

    /// Only Codex has work in the year: one block, Codex's, read aloud as Codex's cell.
    func testOneToolsYearBlockSpeaksForItsOwnColumn() {
        let p = page([limits(.claude, period: .twelveMonths, closed: closed(0), windows: weeks([40]))],
                     [noWork(.claude, period: .twelveMonths), work(.codex, period: .twelveMonths)], period: .twelveMonths)
        let days = try? XCTUnwrap(row(p, "Active days"))
        XCTAssertEqual(days?.across.map(\.tool), [.codex])
        guard let days, let block = days.across.first else { return XCTFail("no block") }
        XCTAssertTrue(p.spokenBlock(days, block).contains("Codex"), p.spokenBlock(days, block))
    }

    /// Work no rate priced shows no value beside priced work: never `$0.00`. The date stays once.
    func testUnpricedWorkShowsNoValue() {
        let p = page([], [work(.claude, value: 50), work(.codex, value: 0)])
        XCTAssertEqual(cell(p, "Est. token value", .claude), ["$50", "at API rates · not a bill"])
        XCTAssertEqual(cell(p, "Est. token value", .codex), [])
        XCTAssertEqual(p.footerNotes, ["Est. token value uses API rates checked Dec 1."])
    }

    // MARK: Known gaps: a model's ordinal

    /// Two models of one tool share a name: the headline names the one it counts as its row does.
    func testTheHeadlineKeepsAModelsOrdinal() {
        let a = window(.model(key: "a", name: "Fable"), end: "2026-12-10", peak: 40)
        let b = window(.model(key: "b", name: "Fable"), end: "2026-12-10", hit: "2026-12-09")
        let p = page([limits(.claude, closed: closed(0), windows: [a, b])], [])
        XCTAssertTrue(labels(p).contains("Fable 2 weekly limit"))
        XCTAssertEqual(p.headline, "Claude reached its Fable 2 weekly limit once")
        let high = page([limits(.claude, closed: closed(0), windows: [
            a, window(.model(key: "b", name: "Fable"), end: "2026-12-10", peak: 70)])], [])
        XCTAssertEqual(high.headline, "Claude’s highest Fable 2 weekly reading was 70%")
    }

    /// Review 5, finding 5: two unnamed models are numbered in their rows, and the headline says
    /// the same; one unnamed model keeps the generic words.
    func testTheHeadlineNumbersUnnamedModelsAsTheRowsDo() {
        let first = window(.model(key: "m1", name: nil), end: "2026-12-10", peak: 40)
        let reached = page([limits(.claude, closed: closed(0), windows: [
            first, window(.model(key: "m2", name: nil), end: "2026-12-10", hit: "2026-12-09")])], [])
        XCTAssertTrue(labels(reached).contains("Unnamed model 2 weekly limit"))
        XCTAssertEqual(reached.headline, "Claude reached its Unnamed model 2 weekly limit once")
        let high = page([limits(.claude, closed: closed(0), windows: [
            first, window(.model(key: "m2", name: nil), end: "2026-12-10", peak: 75)])], [])
        XCTAssertEqual(high.headline, "Claude’s highest Unnamed model 2 weekly reading was 75%")
        let single = page([limits(.claude, closed: closed(0), windows: [
            window(.model(key: "m2", name: nil), end: "2026-12-10", hit: "2026-12-09")])], [])
        XCTAssertTrue(labels(single).contains("Unnamed model weekly limit"))
        XCTAssertEqual(single.headline, "Claude reached one of its model limits once")
        let singleHigh = page([limits(.claude, closed: closed(0), windows: [
            window(.model(key: "m2", name: nil), end: "2026-12-10", peak: 75)])], [])
        XCTAssertEqual(singleHigh.headline, "Claude’s highest model weekly reading was 75%")
    }
}
