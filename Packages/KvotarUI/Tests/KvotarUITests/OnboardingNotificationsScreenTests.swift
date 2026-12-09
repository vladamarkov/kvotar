import XCTest
import KvotarCore
@testable import KvotarUI

/// First-run Screen 4 ("When should Kvotar interrupt you?"): each row's one-line body is the
/// string `OnboardingNotificationsScreen.body(of:)` returns for its group, and each line says
/// only what the notification engine does.
final class OnboardingNotificationsScreenTests: XCTestCase {

    /// The Over quota row: a notice when a limit is hit, naming the reset. It does not promise
    /// that the tool stopped (Claude can carry on on credits) or a notice when it comes back.
    func testOverQuotaRowLine() {
        XCTAssertEqual(OnboardingNotificationsScreen.body(of: .overQuota),
                       "When you hit a limit. Says when it resets.")
    }

    /// The Window reset row: both notices follow the main window, and the heads-up needs a
    /// warning state in that window, not a sent warning.
    func testWindowResetRowLine() {
        XCTAssertEqual(
            OnboardingNotificationsScreen.body(of: .windowReset),
            "When the main window resets. A heads-up shortly before if it turned amber or red.")
    }

    /// The two rows this change leaves alone, and no polling words anywhere on the screen.
    func testOtherRowsAndTheCopyRule() {
        XCTAssertEqual(OnboardingNotificationsScreen.body(of: .atRisk),
                       "At this pace you run out before the window resets.")
        XCTAssertEqual(OnboardingNotificationsScreen.body(of: .fastBurn),
                       "A big jump in a couple of minutes — a runaway agent or a loop.")
        for group in NotificationGroup.allCases {
            let line = OnboardingNotificationsScreen.body(of: group).lowercased()
            for word in UserCopyRules.pollingWords {
                XCTAssertFalse(line.contains(word.lowercased()), "\(group): \(word)")
            }
        }
    }
}
