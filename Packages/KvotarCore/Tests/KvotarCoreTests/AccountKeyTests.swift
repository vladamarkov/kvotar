import XCTest
@testable import KvotarCore

/// The account marker (decision record 0006). The ids are made-up strings.
final class AccountKeyTests: XCTestCase {

    private let user = "user-synthetic-0001"
    private let personal = "workspace-synthetic-personal"
    private let business = "workspace-synthetic-business"

    func testKeyIsStableAndHoldsNoRawId() {
        let first = AccountKey.identified(tool: .codex, userId: user, workspaceId: personal)
        let second = AccountKey.identified(tool: .codex, userId: user, workspaceId: personal)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.rawValue.count, 64)
        XCTAssertTrue(first.rawValue.allSatisfy { $0.isHexDigit })
        XCTAssertFalse(first.rawValue.contains(user))
        XCTAssertFalse(first.rawValue.contains(personal))
        // Pinned, so a change of the method cannot pass unnoticed: it would orphan every stored row.
        XCTAssertEqual(
            first.rawValue, "e7a3496f4b1ed84b29163d3a1d172c612290817c616bef3b9362feed87041388")
        XCTAssertNotEqual(
            first, AccountKey.identified(tool: .claude, userId: user, workspaceId: personal))
    }

    func testTwoWorkspacesOfOneUserGiveTwoKeys() {
        XCTAssertNotEqual(
            AccountKey.identified(tool: .codex, userId: user, workspaceId: personal),
            AccountKey.identified(tool: .codex, userId: user, workspaceId: business))
    }

    func testTwoUsersInOneWorkspaceGiveTwoKeys() {
        XCTAssertNotEqual(
            AccountKey.identified(tool: .codex, userId: user, workspaceId: business),
            AccountKey.identified(tool: .codex, userId: "user-synthetic-0002", workspaceId: business))
    }

    func testUnidentifiedIsNeverADigest() {
        XCTAssertTrue(AccountKey.unidentified.isUnidentified)
        XCTAssertNotEqual(AccountKey.unidentified.rawValue.count, 64)
        XCTAssertFalse(
            AccountKey.identified(tool: .codex, userId: user, workspaceId: personal).isUnidentified)
    }
}
