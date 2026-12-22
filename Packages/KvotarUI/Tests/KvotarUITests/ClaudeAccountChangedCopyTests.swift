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

    func testPopoverFactNamesClaude() {
        let change = switched(email: "name@example.com", plan: "team")
        XCTAssertEqual(DeltaLine.windowFactTokens([change], tool: .claude),
                       ["Claude account changed · name@example.com · Team"])
    }

    func testNoPollingWordInAnyForm() {
        var copy = [DeltaLine.accountChangedLine(tool: .claude, email: "name@example.com",
                                                 planType: "team")]
        copy += DeltaLine.windowFactTokens([switched(email: nil, plan: "pro")], tool: .claude)
        for text in copy {
            for word in UserCopyRules.pollingWords {
                XCTAssertFalse(text.lowercased().contains(word.lowercased()), "\(word) in \(text)")
            }
        }
    }
}
