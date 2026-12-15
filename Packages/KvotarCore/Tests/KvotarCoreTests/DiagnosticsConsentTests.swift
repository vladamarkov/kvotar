import XCTest
import GRDB
@testable import KvotarCore

/// The consent text and when a save asks for it again (docs/spec/diagnostics.md).
final class DiagnosticsConsentTests: XCTestCase {

    func testTheText() {
        XCTAssertEqual(DiagnosticsCapture.consentText, """
            Kvotar will temporarily retain safety-filtered quota and account response details. \
            A diagnostics bundle saved while it is on also includes an unredacted copy of \
            Kvotar's database, with your account email, your project folder names and the record \
            of each time a limit stopped a tool. It never retains prompts, code, transcripts, tool \
            output, credentials, or local session files. Only the retained responses are deleted \
            when the window expires, or immediately if you turn it off. Kvotar keeps its own \
            database.
            """)
        for word in UserCopyRules.pollingWords {
            XCTAssertFalse(DiagnosticsCapture.consentText.lowercased().contains(word), word)
        }
    }

    func testASaveAsksAgainForAPermissionThatDidNotSeeTheText() {
        // A permission from before the update: no consent stored.
        XCTAssertTrue(DiagnosticsCapture.asksForConsentAgain(
            captureEnabled: true, permissionExpiry: "1800086400", consentExpiry: nil))
        // A permission given later in an older build: a new expiry, the consent left behind.
        XCTAssertTrue(DiagnosticsCapture.asksForConsentAgain(
            captureEnabled: true, permissionExpiry: "1800172800", consentExpiry: "1800086400"))
        // Given with this text.
        XCTAssertFalse(DiagnosticsCapture.asksForConsentAgain(
            captureEnabled: true, permissionExpiry: "1800086400", consentExpiry: "1800086400"))
        // Capture off: nothing extended is saved, nothing to ask.
        XCTAssertFalse(DiagnosticsCapture.asksForConsentAgain(
            captureEnabled: false, permissionExpiry: nil, consentExpiry: nil))
    }
}
