import XCTest
import KvotarCore
@testable import KvotarUI

/// The words for a Claude account switch (decision record 0006): the same line and History row as
/// Codex, named for Claude, with Claude's own plan names. A Claude `team` stays `Team`.
final class ClaudeAccountChangedCopyTests: XCTestCase {

    private func switched(email: String?, plan: String?) -> HistoryReport.AccountChange {
        HistoryReport.AccountChange(
            at: Date(timeIntervalSince1970: 1_796_385_600),
            kind: .accountSwitched, oldValue: "old-key-digest", newValue: "new-key-digest",
            email: email, planType: plan)
    }

    func testClaudeAccountChangedLines() {
        XCTAssertEqual(DeltaLine.accountChangedLine(tool: .claude, email: "name@example.com",
                                                    planType: "max"),
                       "Claude account changed · name@example.com · Max")
        XCTAssertEqual(DeltaLine.accountChangedLine(tool: .claude, email: nil, planType: "team"),
                       "Claude account changed · Team")
        XCTAssertEqual(DeltaLine.accountChangedLine(tool: .claude, email: nil, planType: nil),
                       "Claude account changed")
    }

    func testHistoryRowAndPopoverFactNameClaude() {
        let change = switched(email: "name@example.com", plan: "team")
        let parts = HistoryDisplay.changeParts(.single(change), tool: .claude)
        XCTAssertEqual(parts.lead, "Claude account changed")
        XCTAssertEqual(parts.value, "name@example.com · Team")
        XCTAssertEqual(DeltaLine.windowFactTokens([change], tool: .claude),
                       ["Claude account changed · name@example.com · Team"])
        let hover = HistoryDisplay.changeHoverLine(.single(change), tool: .claude, named: false)
        XCTAssertEqual(hover, "Claude account changed")
    }

    /// The Claude app's own step keeps its words.
    func testClaudeAppReboundIsUnchanged() {
        let rebound = HistoryReport.AccountChange(
            at: Date(timeIntervalSince1970: 1_796_385_600), kind: .accountRebound,
            windowType: nil, oldValue: nil, newValue: nil)
        let parts = HistoryDisplay.changeParts(.single(rebound), tool: .claude)
        XCTAssertEqual(parts.lead, "Claude account changed")
        XCTAssertEqual(parts.value, "Connected again to the Claude app")
    }

    func testNoPollingWordInAnyForm() {
        var copy = [DeltaLine.accountChangedLine(tool: .claude, email: "name@example.com",
                                                 planType: "team")]
        let parts = HistoryDisplay.changeParts(.single(switched(email: nil, plan: "pro")),
                                               tool: .claude)
        copy += [parts.lead, parts.value]
        for text in copy {
            for word in UserCopyRules.pollingWords {
                XCTAssertFalse(text.lowercased().contains(word.lowercased()), "\(word) in \(text)")
            }
        }
    }
}
