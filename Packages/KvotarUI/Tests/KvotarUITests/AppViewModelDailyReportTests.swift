import XCTest
import KvotarCore
@testable import KvotarUI

/// STEP_177 — the daily report is retained per tool out of band from the poll paths: it survives
/// a cached render, an unavailable state and a freshness tick, and never needs a poll to land.
/// These shapes open the Usage breakdown on `5-hour`, so each test picks `Today` first: the
/// section then draws the day report itself.
@MainActor
final class AppViewModelDailyReportTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_789_048_800)

    private func snapshot(_ tool: Tool = .claude) -> QuotaSnapshot {
        QuotaSnapshot(tool: tool, primaryUsedPct: 38,
                      primaryResetsAt: now.addingTimeInterval(2 * 3600),
                      secondaryUsedPct: 14, secondaryResetsAt: nil,
                      rateLimitReached: false, extraUsage: .disabled, planType: "pro")
    }

    private func forecast(_ tool: Tool = .claude) -> Forecast {
        Forecast(tool: tool, tier: .fullRunway, runwayMinutes: nil,
                 burnRatePerMin: 0.4, isEstimate: false, pollCount: 5)
    }

    private func report(tool: Tool = .claude) -> DailyLocalReport {
        let p = DailyLocalReport.Project(
            name: "/u/kvotar", tokens: 500,
            models: [.init(model: "claude-fable-5-1", tokens: 500, value: 0.01)],
            latestEventAt: now, value: 0.01)
        return DailyLocalReport(tool: tool, dayStart: Calendar.current.startOfDay(for: now),
                                readUntil: now, totalTokens: 500, sessionCount: 1,
                                cacheHitRatio: nil, projects: [p], lastEventAt: now, value: 0.01)
    }

    /// A view model with `Today` picked on both tabs. Picking before any poll renders nothing.
    private func todayViewModel() -> AppViewModel {
        let vm = AppViewModel()
        vm.selectPeriod(.today, tool: .claude, now: now)
        vm.selectPeriod(.today, tool: .codex, now: now)
        return vm
    }

    func testReportAppliedBeforeAnyPollWaitsForTheRender() {
        let vm = todayViewModel()
        vm.applyDailyReport(tool: .claude, .available(report()), now: now)
        XCTAssertEqual(vm.claudeState.phase, .loading, "no poll yet — nothing to render into")
        XCTAssertEqual(vm.dailyReport(for: .claude), .available(report()))
        vm.apply(tool: .claude, snapshot: snapshot(), forecast: forecast(), state: .healthy, now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.availability, .available)
        XCTAssertEqual(vm.claudeState.localActivity?.summary?.value, "500 tokens · 1 session")
    }

    func testReportAppliedAfterAPollReRendersAtOnce() {
        let vm = todayViewModel()
        vm.apply(tool: .claude, snapshot: snapshot(), forecast: forecast(), state: .healthy, now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.availability, .loading)
        vm.applyDailyReport(tool: .claude, .available(report()), now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.availability, .available)
        XCTAssertEqual(vm.codexState.localActivity, nil, "the other tool is untouched")
    }

    func testCachedRenderKeepsTheReport() {
        let vm = todayViewModel()
        vm.apply(tool: .codex, snapshot: snapshot(.codex), forecast: forecast(.codex), state: .healthy, now: now)
        vm.applyDailyReport(tool: .codex, .available(report(tool: .codex)), now: now)
        vm.applyCached(tool: .codex, state: .idleFallback, snapshot: snapshot(.codex),
                       asOf: now.addingTimeInterval(-20 * 60), now: now)
        XCTAssertEqual(vm.codexState.dot, .grey)
        XCTAssertEqual(vm.codexState.localActivity?.availability, .available,
                       "a stale account reading does not stale local evidence")
    }

    func testUnavailableAccountDoesNotDiscardTheReport() {
        let vm = todayViewModel()
        vm.apply(tool: .claude, snapshot: snapshot(), forecast: forecast(), state: .healthy, now: now)
        vm.applyDailyReport(tool: .claude, .available(report()), now: now)
        vm.applyUnavailable(tool: .claude, now: now)
        XCTAssertEqual(vm.dailyReport(for: .claude), .available(report()))
        vm.apply(tool: .claude, snapshot: snapshot(), forecast: forecast(), state: .healthy, now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.availability, .available)
    }

    func testFreshnessTickReRendersWithTheReport() {
        let vm = todayViewModel()
        vm.apply(tool: .claude, snapshot: snapshot(), forecast: forecast(), state: .healthy, now: now)
        vm.applyDailyReport(tool: .claude, .unavailable(retained: report(), failedAt: now), now: now)
        vm.refreshFreshness(now: now.addingTimeInterval(600))
        XCTAssertEqual(vm.claudeState.localActivity?.availability, .staleRetained(asOf: now))
        XCTAssertEqual(vm.claudeState.localActivity?.statusCopy?.hasPrefix("As of "), true)
    }

    /// **B's projects never sit beside A's quota** (decision record 0006). After a switch the
    /// tab still draws A's reading until B's first reading arrives; B's day report can land in
    /// between. It is kept, not drawn, until the quota beside it is B's own.
    func testBsDayReportWaitsForBsQuota() {
        let a = AccountKey.identified(tool: .codex, userId: "user-synthetic-0001",
                                      workspaceId: "workspace-synthetic-a")
        let b = AccountKey.identified(tool: .codex, userId: "user-synthetic-0001",
                                      workspaceId: "workspace-synthetic-b")
        func keyed(_ key: AccountKey, used: Double) -> QuotaSnapshot {
            QuotaSnapshot(tool: .codex, primaryUsedPct: used,
                          primaryResetsAt: now.addingTimeInterval(2 * 3600),
                          secondaryUsedPct: 14, secondaryResetsAt: nil,
                          rateLimitReached: false, planType: "pro", accountKey: key)
        }
        let vm = todayViewModel()
        vm.setAccount(tool: .codex, account: a)
        vm.apply(tool: .codex, snapshot: keyed(a, used: 9), forecast: forecast(.codex),
                 state: .healthy, now: now)

        vm.resetAccountDisplay(tool: .codex, account: b)
        vm.applyDailyReport(tool: .codex, .available(report(tool: .codex)), now: now)
        XCTAssertEqual(vm.dailyReport(for: .codex), .available(report(tool: .codex)), "kept")
        XCTAssertNotEqual(vm.codexState.localActivity?.availability, .available,
                          "A's quota is on screen: B's projects are not drawn beside it")
        XCTAssertEqual(vm.codexState.localActivity?.projects.isEmpty ?? true, true)

        vm.apply(tool: .codex, snapshot: keyed(b, used: 40), forecast: forecast(.codex),
                 state: .healthy, now: now)
        XCTAssertEqual(vm.codexState.localActivity?.availability, .available)
        XCTAssertEqual(vm.codexState.localActivity?.projects.count, 1, "now beside B's own quota")
    }
}
