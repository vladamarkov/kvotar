import XCTest
import KvotarCore
@testable import KvotarUI

/// The words for a Codex account switch (decision record 0006): the popover line, the History
/// row and its hover. They name the account arrived at, or stay neutral, and never use a
/// polling word.
final class CodexAccountChangedCopyTests: XCTestCase {

    private func switched(email: String?, plan: String?) -> HistoryReport.AccountChange {
        HistoryReport.AccountChange(
            at: Date(timeIntervalSince1970: 1_796_385_600),   // 4 Dec 2026, midday UTC
            kind: .accountSwitched, oldValue: "old-key-digest", newValue: "new-key-digest",
            email: email, planType: plan)
    }

    func testCodexAccountChangedLines() {
        XCTAssertEqual(DeltaLine.accountChangedLine(tool: .codex, email: "name@example.com", planType: "prolite"),
                       "Codex account changed · name@example.com · Pro")
        XCTAssertEqual(DeltaLine.accountChangedLine(tool: .codex, email: nil, planType: "plus"),
                       "Codex account changed · Plus")
        XCTAssertEqual(DeltaLine.accountChangedLine(tool: .codex, email: "name@example.com", planType: nil),
                       "Codex account changed · name@example.com")
        XCTAssertEqual(DeltaLine.accountChangedLine(tool: .codex, email: nil, planType: nil),
                       "Codex account changed")
    }

    func testHistoryRowNamesTheAccountArrivedAt() {
        let named = HistoryDisplay.changeParts(.single(switched(email: "name@example.com",
                                                               plan: "prolite")), tool: .codex)
        XCTAssertEqual(named.lead, "Codex account changed")
        XCTAssertEqual(named.value, "name@example.com · Pro")

        let planOnly = HistoryDisplay.changeParts(.single(switched(email: nil, plan: "prolite")), tool: .codex)
        XCTAssertEqual(planOnly.value, "Pro")

        let bare = HistoryDisplay.changeParts(.single(switched(email: nil, plan: nil)), tool: .codex)
        XCTAssertEqual(bare.value, "—")

        let row = HistoryDisplay.accountChangeRow(.single(switched(email: "name@example.com",
                                                                   plan: "prolite")), tool: .codex)
        XCTAssertTrue(row.label.hasPrefix("Codex account changed · "), row.label)
        XCTAssertEqual(row.value, "name@example.com · Pro")
    }

    func testHoverLineIsTheLeadAlone() {
        let line = HistoryDisplay.changeHoverLine(
            .single(switched(email: "name@example.com", plan: "prolite")), tool: .codex,
            named: false)
        XCTAssertTrue(line.contains("Codex account changed"), line)
        XCTAssertFalse(line.contains("name@example.com"), line)
    }

    /// The stored account keys are never words on screen, and a switch is one entry of its own.
    func testKeysAreNeverShownAndTheSwitchIsItsOwnEntry() {
        let change = switched(email: "name@example.com", plan: "prolite")
        let entries = HistoryDisplay.changeEntries([change])
        XCTAssertEqual(entries, [.single(change)])
        let parts = HistoryDisplay.changeParts(.single(change), tool: .codex)
        for text in [parts.lead, parts.value,
                     HistoryDisplay.changeHoverLine(.single(change), tool: .codex, named: true)] {
            XCTAssertFalse(text.contains("digest"), text)
        }
    }

    func testNoPollingWordInAnyForm() {
        var copy = [
            DeltaLine.accountChangedLine(tool: .codex, email: "name@example.com", planType: "team"),
            DeltaLine.accountChangedLine(tool: .codex, email: nil, planType: nil),
        ]
        for change in [switched(email: "name@example.com", plan: "team"),
                       switched(email: nil, plan: nil)] {
            let parts = HistoryDisplay.changeParts(.single(change), tool: .codex)
            copy += [parts.lead, parts.value,
                     HistoryDisplay.changeHoverLine(.single(change), tool: .codex, named: false)]
        }
        for text in copy {
            for word in UserCopyRules.pollingWords {
                XCTAssertFalse(text.lowercased().contains(word.lowercased()), "\(word) in \(text)")
            }
        }
    }
}
