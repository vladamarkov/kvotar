import XCTest
import GRDB
@testable import KvotarCore

/// The consent text and when a save asks for it again (docs/spec/diagnostics.md).
final class DiagnosticsConsentTests: XCTestCase {

    func testTheText() {
        XCTAssertEqual(DiagnosticsCapture.consentText, """
            Kvotar will temporarily retain safety-filtered quota and account response details. \
            A diagnostics bundle saved while it is on also includes an unredacted copy of \
            Kvotar's database, with your account email, your project folder names, the record of \
            each time a limit stopped a tool, the count of your saved resets, and what you told \
            the plan check: your answer about work, who pays and the price you entered. It never \
            retains prompts, code, transcripts, tool \
            output, credentials, or local session files. Only the retained responses are deleted \
            when the window expires, or immediately if you turn it off. Kvotar keeps its own \
            database.
            """)
        for word in UserCopyRules.pollingWords {
            XCTAssertFalse(DiagnosticsCapture.consentText.lowercased().contains(word), word)
        }
        // The text and its version move together: this test pins both, so a new text needs a
        // new version here, and a permission from the older text asks again at the next save.
        XCTAssertEqual(DiagnosticsCapture.consentVersion, 2)
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let active = "1800086400"
    private let later = "1800172800"
    private var receipt: String { DiagnosticsCapture.consentReceipt(forExpiry: active) }

    private func decide(_ enabled: Bool, _ permission: DiagnosticsCapture.SettingRead,
                        _ consent: DiagnosticsCapture.SettingRead) -> DiagnosticsCapture.SaveDecision {
        DiagnosticsCapture.saveDecision(captureEnabled: enabled, permissionExpiry: permission,
                                        consentExpiry: consent, now: now)
    }

    func testASaveAsksAgainForAPermissionThatDidNotSeeTheText() {
        // A permission from before the update (a restored v31 permission): no consent stored.
        XCTAssertEqual(decide(true, .value(active), .value(nil)), .askFirst(bindTo: active))
        // A permission given later in an older build: a new expiry, the consent left behind.
        XCTAssertEqual(decide(true, .value(later), .value(receipt)), .askFirst(bindTo: later))
        // Agreed to under the older text: the expiry alone, no version.
        XCTAssertEqual(decide(true, .value(active), .value(active)), .askFirst(bindTo: active))
        // Given with this text, still active.
        XCTAssertEqual(decide(true, .value(active), .value(receipt)), .extended(permission: active))
        XCTAssertEqual(receipt, "1800086400|2")
        // Capture off: nothing extended is saved, nothing to ask.
        XCTAssertEqual(decide(false, .value(active), .value(receipt)), .ordinary)
    }

    /// A read that failed is not an absent value: it never lets a save through unasked.
    func testAnUnreadableOrMissingExpiryAsksAgain() {
        XCTAssertEqual(decide(true, .value(active), .unreadable), .askFirst(bindTo: active),
                       "the consent could not be read")
        XCTAssertEqual(decide(true, .unreadable, .value(receipt)), .askFirst(bindTo: nil),
                       "the permission could not be read")
        XCTAssertEqual(decide(true, .value(nil), .value(nil)), .askFirst(bindTo: nil),
                       "no expiry stored")
        XCTAssertEqual(decide(true, .value("junk"), .value("junk")), .askFirst(bindTo: nil),
                       "an expiry that is not a time")
    }

    /// An expired permission extends nothing: the save is ordinary.
    func testAnExpiredPermissionSavesAnOrdinaryBundle() {
        XCTAssertEqual(decide(true, .value("1799999999"), .value("1799999999")), .ordinary)
    }

    /// Save binds the consent to the permission it was asked for; Cancel saves nothing.
    func testSaveAndCancel() {
        typealias Plan = DiagnosticsCapture.SavePlan
        XCTAssertEqual(Plan(.askFirst(bindTo: active), confirmed: true),
                       Plan(save: true, extended: true, consentToStore: receipt, permission: active))
        // With no expiry to bind to, Save alone extends nothing: `rebound(after:now:)` reads it
        // once more first.
        XCTAssertEqual(Plan(.askFirst(bindTo: nil), confirmed: true),
                       Plan(save: true, extended: false, consentToStore: nil, permission: nil))
        XCTAssertEqual(Plan(.askFirst(bindTo: active), confirmed: false),
                       Plan(save: false, extended: false, consentToStore: nil, permission: nil))
        XCTAssertEqual(Plan(.extended(permission: active), confirmed: nil),
                       Plan(save: true, extended: true, consentToStore: nil, permission: active))
        XCTAssertEqual(Plan(.ordinary, confirmed: nil),
                       Plan(save: true, extended: false, consentToStore: nil, permission: nil))
    }

    /// Still authorized: the same permission, not expired, not turned off.
    func testStillAuthorizedIsTheSamePermissionActiveAndOn() {
        func check(bound: String?, stored: String?, expiry: String?, live: Bool) -> Bool {
            DiagnosticsCapture.isStillAuthorized(boundTo: bound, storedValue: stored,
                                                 expiresAtValue: expiry, liveFlag: live, now: now)
        }
        XCTAssertTrue(check(bound: active, stored: "1", expiry: active, live: true))
        XCTAssertFalse(check(bound: active, stored: "1", expiry: active, live: false), "off")
        XCTAssertFalse(check(bound: active, stored: "0", expiry: active, live: true), "off")
        XCTAssertFalse(check(bound: active, stored: "1", expiry: later, live: true),
                       "another permission")
        XCTAssertFalse(check(bound: "1799999999", stored: "1", expiry: "1799999999", live: true),
                       "expired")
        XCTAssertFalse(check(bound: nil, stored: "1", expiry: active, live: true),
                       "bound to no permission: never authorized")
    }

    /// After Save, an expiry that could not be read is read once more and the save is bound to
    /// it; still unreadable, missing, not a time or expired, the save is ordinary.
    func testSaveRebindsToTheExpiryReadAfterTheAnswer() {
        typealias Plan = DiagnosticsCapture.SavePlan
        let unbound = DiagnosticsCapture.SaveDecision.askFirst(bindTo: nil)
        func plan(_ reread: DiagnosticsCapture.SettingRead) -> Plan {
            Plan(unbound.rebound(after: reread, now: now), confirmed: true)
        }
        XCTAssertEqual(plan(.value(later)),
                       Plan(save: true, extended: true,
                            consentToStore: DiagnosticsCapture.consentReceipt(forExpiry: later),
                            permission: later))
        let ordinary = Plan(save: true, extended: false, consentToStore: nil, permission: nil)
        XCTAssertEqual(plan(.unreadable), ordinary, "still unreadable")
        XCTAssertEqual(plan(.value(nil)), ordinary, "none stored")
        XCTAssertEqual(plan(.value("junk")), ordinary, "not a time")
        XCTAssertEqual(plan(.value("1799999999")), ordinary, "expired")
        // A decision already bound keeps its permission.
        XCTAssertEqual(DiagnosticsCapture.SaveDecision.askFirst(bindTo: active)
                        .rebound(after: .value(later), now: now), .askFirst(bindTo: active))
    }
}
