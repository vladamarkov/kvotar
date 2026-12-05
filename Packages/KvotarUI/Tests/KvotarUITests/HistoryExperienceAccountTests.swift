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
        // Adopted on Aug 5. A Codex block on Aug 4 is from before; the week holding it is marked.
        // Earlier weeks with only Claude activity show no adopted evidence and are not.
        let adopted = HXFix.utcMidnight.addingTimeInterval(-11 * 86_400)
        let blockAt = adopted.addingTimeInterval(-86_400 + 3_600)
        let experience = HXFix.experience([
            HXFix.tool(.claude, days: HXFix.days(Array(repeating: 1_000, count: 31))),
            HXFix.tool(.codex, limitBlocks: [HXFix.block(at: blockAt)], assumedBefore: adopted),
        ])
        let weeks = experience.recap.weeks
        XCTAssertGreaterThan(weeks.count, 1)
        for week in weeks {
            let holdsBlock = week.id <= blockAt && blockAt < week.end
            XCTAssertEqual(week.assumedNote,
                           holdsBlock ? "Recorded before Kvotar tracked accounts" : nil,
                           "week of \(week.span)")
        }
        XCTAssertTrue(weeks.contains { $0.assumedNote != nil })

        // Activity alone, even in a week before the moment, is not adopted evidence.
        let activityOnly = HXFix.experience([
            HXFix.tool(.claude, days: HXFix.days(Array(repeating: 1_000, count: 31))),
            HXFix.tool(.codex, assumedBefore: adopted),
        ])
        XCTAssertTrue(activityOnly.recap.weeks.allSatisfy { $0.assumedNote == nil })
    }

    func testDayDetailAndHardBlocksMarkEventsFromBeforeTracking() throws {
        let days = HXFix.days([0, 900_000, 400_000])
        let adopted = days[2].start
        let old = HXFix.block(at: days[1].start.addingTimeInterval(3_600))
        let own = HXFix.block(at: days[2].start.addingTimeInterval(3_600))
        let codex = HXFix.tool(.codex, limitBlocks: [old, own], days: days,
                               assumedBefore: adopted)
        let heading = "Recorded before Kvotar tracked accounts"

        let before = HistoryDisplay.dayDetail(column: 1, axis: days, scope: [codex],
                                              tagged: false, periodEnd: HXFix.now)
        XCTAssertEqual(before.blocks.count, 1)
        XCTAssertEqual(before.assumedNote, heading)
        let after = HistoryDisplay.dayDetail(column: 2, axis: days, scope: [codex],
                                             tagged: false, periodEnd: HXFix.now)
        XCTAssertEqual(after.blocks.count, 1)
        XCTAssertNil(after.assumedNote)

        XCTAssertEqual(HXFix.pages([codex], .tool(.codex)).hardBlocks.assumedNote, heading)
        let ownOnly = HXFix.tool(.codex, limitBlocks: [own], days: days, assumedBefore: adopted)
        XCTAssertNil(HXFix.pages([ownOnly], .tool(.codex)).hardBlocks.assumedNote)
        let plain = HXFix.tool(.codex, limitBlocks: [old, own], days: days)
        XCTAssertNil(HXFix.pages([plain], .tool(.codex)).hardBlocks.assumedNote)
    }

    /// One weekly reading on each side of the moment: two runs of one, and both are drawn.
    func testAReadingAloneOnEachSideIsDrawn() throws {
        let samples = [HistoryExperience.QuotaSample(x: 0.2, fraction: 0.1, hoverBody: ""),
                       HistoryExperience.QuotaSample(x: 0.8, fraction: 0.3, hoverBody: "")]
        let curve = HistoryExperience.QuotaCurve(id: "w", pointID: "p", samples: samples,
                                                 faded: false, endLabel: nil, boundaryX: nil,
                                                 markIndex: 1, breakIndex: 1)
        XCTAssertEqual(curve.isolatedSamples, samples)
        let whole = HistoryExperience.QuotaCurve(id: "w", pointID: "p", samples: samples,
                                                 faded: false, endLabel: nil, boundaryX: nil,
                                                 markIndex: 1)
        XCTAssertTrue(whole.isolatedSamples.isEmpty, "a line runs through both")
    }

    /// The heading is never cut to a few letters: near the start of the axis it starts at the
    /// plot's edge, whole; with room it ends just before the line.
    func testHeadingKeepsItsRoom() {
        let near = HistoryExperience.QuotaBoundary(x: 0.05, heading: "h")
            .headingPlacement(plotWidth: 600)
        XCTAssertEqual(near.leading, 0)
        XCTAssertFalse(near.endsAtLine)
        let far = HistoryExperience.QuotaBoundary(x: 0.8, heading: "h")
            .headingPlacement(plotWidth: 600)
        XCTAssertTrue(far.endsAtLine)
        XCTAssertEqual(far.leading + HistoryExperience.QuotaBoundary.headingWidth,
                       480 - HistoryExperience.QuotaBoundary.headingGap)
    }

    /// History's "Plan changed" row keeps the provider's plan names, except that a Codex
    /// `team` reads `Business`, in the row, the day hover and the recap. Claude `team` stays.
    func testCodexTeamReadsBusinessInPlanChangedRows() throws {
        // Aug 5, inside the last completed week, so the recap tells it.
        let at = HXFix.utcMidnight.addingTimeInterval(-11 * 86_400 + 3_600)
        let codexChange = HXFix.change(at: at, old: "plus", new: "team")
        let claudeChange = HXFix.change(at: at, old: "pro", new: "team")
        let goPlus = HXFix.change(at: at, old: "go", new: "plus")

        XCTAssertEqual(HistoryDisplay.changeParts(.single(codexChange), tool: .codex).value,
                       "plus → Business")
        XCTAssertEqual(HistoryDisplay.changeParts(.single(claudeChange), tool: .claude).value,
                       "pro → team")
        XCTAssertEqual(HistoryDisplay.changeParts(.single(goPlus), tool: .codex).value,
                       "go → plus", "raw names stay as they are")
        XCTAssertEqual(HistoryDisplay.accountChangeRow(.single(codexChange), tool: .codex).value,
                       "plus → Business")
        XCTAssertEqual(HistoryDisplay.changeHoverLine(.single(codexChange), tool: .codex,
                                                      named: false),
                       "Plan changed plus → Business")
        XCTAssertEqual(HistoryDisplay.changeHoverLine(.single(claudeChange), tool: .claude,
                                                      named: false),
                       "Plan changed pro → team")

        let codex = HXFix.experience([HXFix.tool(.codex, accountChanges: [codexChange])])
        let recap = HXFix.allStrings(of: codex.recap)
        XCTAssertTrue(recap.contains { $0.contains("plus → Business") }, "\(recap)")
        XCTAssertFalse(recap.contains { $0.contains("plus → team") })
        let claude = HXFix.experience([HXFix.tool(.claude, accountChanges: [claudeChange])])
        XCTAssertTrue(HXFix.allStrings(of: claude.recap).contains { $0.contains("pro → team") })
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
