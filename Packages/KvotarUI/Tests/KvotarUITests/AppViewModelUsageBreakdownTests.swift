import XCTest
import KvotarCore
@testable import KvotarUI

/// The Usage breakdown period in the view model (docs/spec/usage-breakdown.md, "The section"):
/// remembered per tab for the session, giving way when the reading no longer offers it, and
/// changing only the section.
@MainActor
final class AppViewModelUsageBreakdownTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_789_048_800)

    private func snapshot(_ tool: Tool, account: AccountKey? = nil,
                          weekly: Bool = true) -> QuotaSnapshot {
        QuotaSnapshot(tool: tool, primaryUsedPct: 38,
                      primaryResetsAt: now.addingTimeInterval(2 * 3600),
                      primaryWindowSeconds: 18_000,
                      secondaryUsedPct: weekly ? 14 : nil,
                      secondaryResetsAt: weekly ? now.addingTimeInterval(3 * 86_400) : nil,
                      rateLimitReached: false, extraUsage: .disabled, planType: "pro",
                      accountKey: account)
    }

    private func forecast(_ tool: Tool) -> Forecast {
        Forecast(tool: tool, tier: .fullRunway, runwayMinutes: nil,
                 burnRatePerMin: 0.4, isEstimate: false, pollCount: 5)
    }

    private func rendered() -> AppViewModel {
        let vm = AppViewModel()
        for tool in Tool.allCases {
            vm.apply(tool: tool, snapshot: snapshot(tool), forecast: forecast(tool),
                     state: .healthy, now: now)
        }
        return vm
    }

    private func report(_ tool: Tool) -> DailyLocalReport {
        DailyLocalReport(
            tool: tool, dayStart: now.addingTimeInterval(-2 * 86_400), readUntil: now,
            totalTokens: 900, sessionCount: 2, cacheHitRatio: nil,
            projects: [DailyLocalReport.Project(name: "/u/p", tokens: 900, models: [],
                                                latestEventAt: now, value: 0.1)],
            lastEventAt: now, value: 0.1)
    }

    func testANewViewModelOpensOnTheHeroPeriod() {
        let vm = rendered()
        XCTAssertEqual(vm.shownPeriod(.claude), .fiveHour)
        XCTAssertEqual(vm.shownPeriod(.codex), .fiveHour)
    }

    func testThePickIsRememberedPerTab() {
        let vm = rendered()
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        XCTAssertEqual(vm.shownPeriod(.claude), .thisWeek)
        XCTAssertEqual(vm.shownPeriod(.codex), .fiveHour, "the other tab keeps its own")
        vm.apply(tool: .claude, snapshot: snapshot(.claude), forecast: forecast(.claude),
                 state: .healthy, now: now)
        XCTAssertEqual(vm.shownPeriod(.claude), .thisWeek, "a new poll keeps the pick")
    }

    func testAPickGivesWayWhenTheReadingStopsOfferingIt() {
        let vm = rendered()
        vm.selectPeriod(.lastWeek, tool: .claude, now: now)
        vm.apply(tool: .claude, snapshot: snapshot(.claude, weekly: false),
                 forecast: forecast(.claude), state: .healthy, now: now)
        XCTAssertEqual(vm.shownPeriod(.claude), .fiveHour)
    }

    /// Picking a period asks for its report once, and never for `Today`'s, which has its own read.
    func testPickingAPeriodAsksForItsReport() {
        let vm = rendered()
        var asked: [String] = []
        vm.onRequestPeriodReport = { tool, period in asked.append("\(tool) \(period)") }
        vm.selectPeriod(.thisWeek, tool: .codex, now: now)
        vm.selectPeriod(.today, tool: .codex, now: now)
        XCTAssertEqual(asked, ["codex thisWeek"])
    }

    /// Only the section follows the pick: the header and the value rows are the same.
    func testSelectingAPeriodChangesOnlyTheSection() {
        let vm = rendered()
        vm.applyDailyReport(tool: .claude, .available(report(.claude)), now: now)
        let before = vm.claudeState
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        vm.applyPeriodReport(tool: .claude, period: .thisWeek, .read(.available(report(.claude))),
                             now: now)
        let after = vm.claudeState
        XCTAssertEqual(after.header?.heroText, before.header?.heroText)
        XCTAssertEqual(after.header?.verdict, before.header?.verdict)
        XCTAssertEqual(after.header?.accountBurn, before.header?.accountBurn)
        XCTAssertEqual(after.recommendation, before.recommendation)
        XCTAssertEqual(after.otherLimits, before.otherLimits)
        XCTAssertEqual(after.localActivity?.valueRows, before.localActivity?.valueRows)
        XCTAssertEqual(after.localActivity?.title, "USAGE BREAKDOWN · THIS WEEK")
        XCTAssertEqual(after.localActivity?.summary?.value, "900 tokens · 2 sessions")
    }

    /// The outgoing account's period reports are never drawn under the incoming one.
    func testAnAccountChangeDropsThePeriodReports() {
        let a = AccountKey.identified(tool: .codex, userId: "user-synthetic-0001",
                                      workspaceId: "workspace-synthetic-a")
        let b = AccountKey.identified(tool: .codex, userId: "user-synthetic-0001",
                                      workspaceId: "workspace-synthetic-b")
        let vm = AppViewModel()
        vm.setAccount(tool: .codex, account: a)
        vm.apply(tool: .codex, snapshot: snapshot(.codex, account: a), forecast: forecast(.codex),
                 state: .healthy, now: now)
        vm.selectPeriod(.thisWeek, tool: .codex, now: now)
        vm.applyPeriodReport(tool: .codex, period: .thisWeek, .read(.available(report(.codex))),
                             now: now)
        XCTAssertNotNil(vm.periodReport(for: .codex, period: .thisWeek))
        vm.resetAccountDisplay(tool: .codex, account: b)
        XCTAssertNil(vm.periodReport(for: .codex, period: .thisWeek))
    }
}
