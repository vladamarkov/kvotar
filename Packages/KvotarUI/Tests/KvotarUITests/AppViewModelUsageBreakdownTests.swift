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
        vm.applyPeriodReport(tool: .claude, period: .thisWeek,
                             .held(.read(.available(report(.claude))), .thisWeek,
                                   for: snapshot(.claude), now: now), now: now)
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
        vm.applyPeriodReport(tool: .codex, period: .thisWeek,
                             .held(.read(.available(report(.codex))), .thisWeek,
                                   for: snapshot(.codex, account: a), now: now), now: now)
        XCTAssertNotNil(vm.periodReport(for: .codex, period: .thisWeek))
        vm.resetAccountDisplay(tool: .codex, account: b)
        XCTAssertNil(vm.periodReport(for: .codex, period: .thisWeek))
    }

    // MARK: Windows that end

    private func weekly(_ tool: Tool, resetIn: TimeInterval) -> QuotaSnapshot {
        QuotaSnapshot(tool: tool, primaryUsedPct: 38,
                      primaryResetsAt: now.addingTimeInterval(2 * 3600),
                      primaryWindowSeconds: 18_000, secondaryUsedPct: 14,
                      secondaryResetsAt: now.addingTimeInterval(resetIn),
                      rateLimitReached: false, extraUsage: .disabled, planType: "pro")
    }

    private func weekReport(_ tool: Tool, project: String) -> DailyLocalReport {
        DailyLocalReport(
            tool: tool, dayStart: now.addingTimeInterval(-2 * 86_400), readUntil: now,
            totalTokens: 500, sessionCount: 1, cacheHitRatio: nil,
            projects: [DailyLocalReport.Project(name: "/u/\(project)", tokens: 500, models: [],
                                                latestEventAt: now, value: 0)],
            lastEventAt: now, value: 0)
    }

    /// A week's report held from week A is never drawn once the reading is in week B: the step
    /// reads as loading until week B's own report arrives.
    func testAnEndedWeeksReportIsNotDrawnUnderTheNextWeek() {
        let vm = AppViewModel()
        let weekA = weekly(.claude, resetIn: 3 * 86_400)
        vm.apply(tool: .claude, snapshot: weekA, forecast: forecast(.claude), state: .healthy,
                 now: now)
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        vm.applyPeriodReport(tool: .claude, period: .thisWeek,
                             .held(.read(.available(weekReport(.claude, project: "alpha"))),
                                   .thisWeek, for: weekA, now: now), now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.projects.map(\.name), ["alpha"])
        vm.selectPeriod(.today, tool: .claude, now: now)

        let weekB = weekly(.claude, resetIn: 10 * 86_400)
        vm.apply(tool: .claude, snapshot: weekB, forecast: forecast(.claude), state: .healthy,
                 now: now)
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.availability, .loading, "before")
        XCTAssertTrue(vm.claudeState.localActivity?.projects.isEmpty ?? false)

        vm.applyPeriodReport(tool: .claude, period: .thisWeek,
                             .held(.read(.available(weekReport(.claude, project: "beta"))),
                                   .thisWeek, for: weekB, now: now), now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.projects.map(\.name), ["beta"], "after")
    }

    /// Past the primary's reset the header drops the window's value; the switch drops `5-hour`
    /// with it, on a freshness tick and on a click, on both tabs.
    func testAFiveHourWindowPastItsResetLeavesTheSwitch() {
        for tool in Tool.allCases {
            let vm = AppViewModel()
            let ending = QuotaSnapshot(tool: tool, primaryUsedPct: 38,
                                       primaryResetsAt: now.addingTimeInterval(30),
                                       primaryWindowSeconds: 18_000, secondaryUsedPct: 14,
                                       secondaryResetsAt: now.addingTimeInterval(3 * 86_400),
                                       rateLimitReached: false, extraUsage: .disabled,
                                       planType: "pro")
            vm.apply(tool: tool, snapshot: ending, forecast: forecast(tool), state: .healthy,
                     now: now)
            XCTAssertEqual(vm.shownPeriod(tool), .fiveHour, "\(tool)")
            let later = now.addingTimeInterval(30 + 120)
            vm.refreshFreshness(now: later)
            let state = tool == .claude ? vm.claudeState.localActivity : vm.codexState.localActivity
            XCTAssertFalse(state?.steps.contains { $0.period == .fiveHour } ?? true, "\(tool)")
            XCTAssertNotEqual(vm.shownPeriod(tool), .fiveHour, "\(tool)")
            vm.selectPeriod(.fiveHour, tool: tool, now: later)
            XCTAssertNotEqual(vm.shownPeriod(tool), .fiveHour, "\(tool): a click cannot pick it")
        }
    }

    /// A pick the reading stops offering is dropped: when the step comes back the section opens
    /// on the opening rule, not on the old pick.
    func testADroppedPickDoesNotComeBack() {
        let vm = rendered()
        vm.selectPeriod(.lastWeek, tool: .claude, now: now)
        vm.apply(tool: .claude, snapshot: snapshot(.claude, weekly: false),
                 forecast: forecast(.claude), state: .healthy, now: now)
        XCTAssertEqual(vm.shownPeriod(.claude), .fiveHour)
        vm.apply(tool: .claude, snapshot: snapshot(.claude), forecast: forecast(.claude),
                 state: .healthy, now: now)
        XCTAssertEqual(vm.shownPeriod(.claude), .fiveHour)
    }
}
