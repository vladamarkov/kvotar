import XCTest
import KvotarCore
@testable import KvotarUI

/// History recorded before Kvotar tracked accounts, shown under the account that adopted it
/// (decision record 0006): the heading, the break in the charts at that moment, the recap's
/// mark, and the "Account not identified" caption.
final class HistoryExperienceAccountTests: XCTestCase {

    private func quota(_ tools: [HistoryReport.ToolReport]) -> HistoryExperience.QuotaPage {
        HXFix.pages(tools, .all).quota
    }

    /// Four back-to-back five-hour Codex windows three days ago, resets at 5, 10, 15 and 20.
    private var contiguous: [QuotaWindowOutcome] {
        [5, 10, 15, 20].map { HXFix.quotaWindow(.codex, daysBack: 3, hour: $0) }
    }

    /// Three days ago at noon: between the second and the third window's reset.
    private var adoption: Date {
        var components = HXFix.utcCalendar.dateComponents(
            [.year, .month, .day], from: HXFix.now.addingTimeInterval(-3 * 86_400))
        components.hour = 12
        return HXFix.utcCalendar.date(from: components)!
    }

    func testStripBreaksAtTheMomentAccountsWereTracked() throws {
        let plain = try XCTUnwrap(quota([HXFix.tool(.codex, quotaWindows: contiguous)])
            .sections.first)
        XCTAssertEqual(plain.segments.count, 1)
        XCTAssertNil(plain.assumedBoundary)

        let section = try XCTUnwrap(quota([HXFix.tool(.codex, quotaWindows: contiguous,
                                                      assumedBefore: adoption)]).sections.first)
        XCTAssertEqual(section.segments.map(\.pointIDs.count), [2, 2])
        XCTAssertEqual(section.segments.map(\.joinedIDs.count), [2, 2],
                       "no line joins an assumed window to the account's own")
        XCTAssertNil(section.segments[1].boundaryNote)
        let boundary = try XCTUnwrap(section.assumedBoundary)
        XCTAssertEqual(boundary.heading, "Recorded before Kvotar tracked accounts")
        let before = section.points[1].x, after = section.points[2].x
        XCTAssertTrue(before < boundary.x && boundary.x < after)
    }

    func testWeeklyCurveIsTwoRunsAcrossTheMoment() throws {
        let end = adoption.addingTimeInterval(2 * 6 * 3600)
        // Readings every six hours: 10, 10 before the moment; 10, 10, 20 after it.
        let readings = HXFix.readings(endingAt: end.addingTimeInterval(6 * 3600),
                                      pcts: [10, 10, 10, 10, 20])
        let week = HXFix.weeklyLimit(.codex, endedAt: HXFix.now.addingTimeInterval(86_400),
                                     used: 20, readings: readings)
        let section = try XCTUnwrap(quota([HXFix.tool(
            .codex, quotaWindows: contiguous, weeklyLimits: [week],
            assumedBefore: adoption)]).sections.first)
        let curve = try XCTUnwrap(section.curves.first)
        let breakIndex = try XCTUnwrap(curve.breakIndex)
        XCTAssertEqual(curve.runs.count, 2)
        XCTAssertEqual(curve.runs.map(\.count).reduce(0, +), curve.samples.count)
        let boundary = try XCTUnwrap(section.assumedBoundary).x
        XCTAssertLessThan(curve.samples[breakIndex - 1].x, boundary,
                          "the reading before the moment is kept as the first run's end")
        XCTAssertGreaterThanOrEqual(curve.samples[breakIndex].x, boundary)

        let unbroken = try XCTUnwrap(quota([HXFix.tool(
            .codex, quotaWindows: contiguous, weeklyLimits: [week])]).sections.first?.curves.first)
        XCTAssertNil(unbroken.breakIndex)
        XCTAssertEqual(unbroken.runs.count, 1)
    }

    func testRecapOfAWeekBeforeAdoptionShowsOldRowsMarked() throws {
        // Adopted on Aug 5: the week of Aug 3 holds rows from before, and so does every older
        // week. A week that starts after the moment holds none.
        let adopted = HXFix.utcMidnight.addingTimeInterval(-11 * 86_400)
        let experience = HXFix.experience([
            HXFix.tool(.claude, days: HXFix.days(Array(repeating: 1_000, count: 31))),
            HXFix.tool(.codex, assumedBefore: adopted),
        ])
        let weeks = experience.recap.weeks
        XCTAssertGreaterThan(weeks.count, 1)
        for week in weeks {
            let expected = week.id < adopted ? "Recorded before Kvotar tracked accounts" : nil
            XCTAssertEqual(week.assumedNote, expected, "week of \(week.span)")
        }
        XCTAssertTrue(weeks.contains { $0.assumedNote != nil })

        let plain = HXFix.experience([HXFix.tool(.codex)])
        XCTAssertTrue(plain.recap.weeks.allSatisfy { $0.assumedNote == nil })
    }

    func testUnidentifiedModeIsCaptioned() throws {
        let section = try XCTUnwrap(quota([HXFix.tool(.codex, quotaWindows: contiguous,
                                                      accountIdentified: false)]).sections.first)
        XCTAssertEqual(section.caption, "Account not identified")
        XCTAssertNil(section.assumedBoundary)
        let named = try XCTUnwrap(quota([HXFix.tool(.codex, quotaWindows: contiguous)])
            .sections.first)
        XCTAssertNil(named.caption)
    }
}
