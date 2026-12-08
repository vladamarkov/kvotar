import XCTest
import KvotarCore
@testable import KvotarUI

/// **The `5-hour` row and the weekly banner give one answer** (owner ruling 2026-12-08). Both
/// read one `FiveHourAssessment` of the same reading: the row's colour in the popover a red
/// weekly leads, and the banner's "Your 5-hour window is fine." Each case drives the real
/// formatter and the real presenter from one snapshot and one forecast.
final class FiveHourRowAndBannerTests: XCTestCase {

    private let now = Date()

    private func reading(used: Double, resetMinutes: Double) -> QuotaSnapshot {
        QuotaSnapshot(tool: .claude, primaryUsedPct: used,
                      primaryResetsAt: now.addingTimeInterval(resetMinutes * 60),
                      primaryWindowSeconds: 18_000,
                      secondaryUsedPct: 91, secondaryResetsAt: now.addingTimeInterval(4 * 86_400),
                      rateLimitReached: false, extraUsage: .disabled, planType: "max")
    }

    private func forecast(runway: Double, burn: Double) -> Forecast {
        Forecast(tool: .claude, tier: .fullRunway, runwayMinutes: runway, burnRatePerMin: burn,
                 isEstimate: false, pollCount: 10)
    }

    /// The row's colour and the banner's body for one reading.
    private func both(_ s: QuotaSnapshot, _ f: Forecast?) -> (row: StatusDot?, banner: String) {
        let display = DisplayFormatter.claude(state: .limitNearlySpent, snapshot: s, forecast: f,
                                              now: now)
        XCTAssertEqual(display.header?.limit?.id, .secondaryWindow, "the red weekly leads")
        let row = display.otherLimits?.rows.first { $0.id == .primaryWindow }
        let d = NotificationDecision(
            tool: .claude, eventType: .limitNearlySpent, windowStart: 1_756_000_000,
            copyVariant: "secondary", utilizationPct: s.primaryUsedPct, runwayMinutes: nil,
            resetsAt: s.secondaryResetsAt, primaryWindowSeconds: nil, deltaPct: nil,
            model: nil, project: nil, surfaces: [],
            extraUsageUsedCredits: nil, extraUsageMonthlyLimit: nil, extraUsageCurrency: nil,
            blockEpisode: nil, longLimit: s.longLimit(.secondary, now: now),
            fiveHour: FiveHourAssessment.assess(snapshot: s, forecast: f, now: now))
        return (row?.cue, UserNotificationPresenter.body(for: d, includeProject: false))
    }

    /// 88 % used, thirty minutes to the reset, two hours of measured runway: the reset comes
    /// first. The row is green and the banner says the window is fine — not a red row under a
    /// "fine" banner, which the threshold alone produced.
    func testAWindowThatReachesItsResetIsGreenAndFine() {
        let x = both(reading(used: 88, resetMinutes: 30), forecast(runway: 120, burn: 0.1))
        XCTAssertEqual(x.row, .green)
        XCTAssertTrue(x.banner.hasSuffix("Your 5-hour window is fine."), x.banner)
    }

    /// The same 88 % and thirty minutes with no measured runway: the outlook is unknown, so the
    /// row is neutral grey — never the threshold's red — and the banner says nothing.
    func testAnUnmeasuredWindowAtEightyEightIsNeutralNotRed() {
        let x = both(reading(used: 88, resetMinutes: 30), nil)
        XCTAssertEqual(x.row, .grey)
        XCTAssertFalse(x.banner.contains("5-hour"), x.banner)
    }

    /// 40 % used and no forecast yet: nothing says the window has room. The row is neutral, not
    /// green, and the banner says nothing about the five-hour window.
    func testAnUnknownOutlookIsNeutralAndSilent() {
        let x = both(reading(used: 40, resetMinutes: 120), nil)
        XCTAssertEqual(x.row, .grey)
        XCTAssertFalse(x.banner.contains("5-hour"), x.banner)
    }

    /// 70 % used, its reset 120 minutes out, a ten-minute runway: it runs out first. The row is
    /// amber and the banner has no reassurance.
    func testAWindowThatRunsOutFirstIsAmberAndSilent() {
        let x = both(reading(used: 70, resetMinutes: 120), forecast(runway: 10, burn: 3))
        XCTAssertEqual(x.row, .amber)
        XCTAssertFalse(x.banner.contains("5-hour window is fine"), x.banner)
    }
}
