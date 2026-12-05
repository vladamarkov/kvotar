import XCTest
import KvotarCore
@testable import KvotarUI

/// History under accounts (decision record 0006): rows recorded before accounts were tracked,
/// shown under the account that adopted them with no mark, the Codex `team` plan name, and the
/// "Account not identified" caption.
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

    /// The rows from before accounts were tracked are shown under the account that adopted
    /// them like any of its own: the strip and the weekly curve run straight through the
    /// moment of adoption, and no note names it (decided on 2026-12-05).
    func testAdoptedHistoryIsDrawnThroughWithNoMark() throws {
        let end = adoption.addingTimeInterval(2 * 6 * 3600)
        let readings = HXFix.readings(endingAt: end.addingTimeInterval(6 * 3600),
                                      pcts: [10, 10, 10, 10, 20])
        let week = HXFix.weeklyLimit(.codex, endedAt: HXFix.now.addingTimeInterval(86_400),
                                     used: 20, readings: readings)
        let block = HXFix.block(at: adoption.addingTimeInterval(-3_600))
        let codex = HXFix.tool(.codex, limitBlocks: [block], quotaWindows: contiguous,
                               weeklyLimits: [week], assumedBefore: adoption)
        let section = try XCTUnwrap(quota([codex]).sections.first)
        XCTAssertEqual(section.segments.map(\.pointIDs.count), [4])
        XCTAssertEqual(section.segments.first?.joinedIDs.count, 4)

        let plain = try XCTUnwrap(quota([HXFix.tool(
            .codex, limitBlocks: [block], quotaWindows: contiguous,
            weeklyLimits: [week])]).sections.first)
        XCTAssertEqual(section.curves, plain.curves, "the weekly curve is not broken")

        let experience = HXFix.experience([codex])
        let strings = HXFix.allStrings(of: experience.recap)
            + HXFix.allStrings(of: HXFix.pages([codex], .tool(.codex)).hardBlocks)
        XCTAssertFalse(strings.contains { $0.contains("Recorded before") }, "\(strings)")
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
        let named = try XCTUnwrap(quota([HXFix.tool(.codex, quotaWindows: contiguous)])
            .sections.first)
        XCTAssertNil(named.caption)
    }
}
