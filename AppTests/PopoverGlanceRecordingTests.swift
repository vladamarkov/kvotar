import XCTest
import KvotarCore
@testable import KvotarUI

/// **A forced diagnostics frame records no `popover_opens` glance.** The open hook reads the
/// glance from the view model's retained live values; with a fixture on screen those values are
/// not what the reader saw, so the row would put a glance at a healthy reading into the real
/// database while the popover showed a synthetic red weekly. Driven through the shared open
/// lifecycle, wired as `AppDelegate` wires it, with a recorder in place of the store write.
@MainActor
final class PopoverGlanceRecordingTests: XCTestCase {

    // The open hook reads the glance on the wall clock, so the reading is anchored to it.
    private let now = Date()

    private func opened(forced: [Tool: LongLimitFixture]) -> [PopoverGlance] {
        let viewModel = AppViewModel()
        viewModel.apply(
            tool: .claude,
            snapshot: QuotaSnapshot(tool: .claude, primaryUsedPct: 38,
                                    primaryResetsAt: now.addingTimeInterval(7_200),
                                    secondaryUsedPct: 14,
                                    secondaryResetsAt: now.addingTimeInterval(4 * 86_400),
                                    rateLimitReached: false, extraUsage: .disabled,
                                    planType: "max"),
            forecast: Forecast(tool: .claude, tier: .fullRunway, runwayMinutes: nil,
                               burnRatePerMin: 0.4, isEstimate: false, pollCount: 5),
            state: .healthy, now: now)
        viewModel.forcedFixtures = forced
        let lifecycle = QuotaSurfaceLifecycle(viewModel: viewModel)
        var rows: [PopoverGlance] = []
        lifecycle.onOpen = { [weak viewModel] in
            guard let glance = viewModel?.glance() else { return }
            rows.append(glance)
        }
        lifecycle.willOpen(.popover, destination: .defaultTab)
        return rows
    }

    func testAnOrdinaryOpenRecordsItsGlance() {
        let rows = opened(forced: [:])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.claudeState, "healthy")
        XCTAssertEqual(rows.first?.claudeUsedPct, 38)
    }

    func testAForcedFrameOpenRecordsNothing() {
        XCTAssertEqual(opened(forced: [.claude: .claudeNearlySpent]), [])
        XCTAssertEqual(opened(forced: [.claude: .claudeAheadOfPace,
                                       .codex: .codexCalmFiveHour]), [])
    }
}
