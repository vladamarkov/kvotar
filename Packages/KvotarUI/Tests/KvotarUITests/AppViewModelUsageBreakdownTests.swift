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
        vm.deliverPeriodReport(tool: .claude, period: .thisWeek,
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
        vm.deliverPeriodReport(tool: .codex, period: .thisWeek,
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
        vm.deliverPeriodReport(tool: .claude, period: .thisWeek,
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

        vm.deliverPeriodReport(tool: .claude, period: .thisWeek,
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

    /// An unidentified Claude account reads `This week` before the provider supplies a start
    /// (the fallback week, with a project from its first day), then a reply keeps the reset and
    /// supplies a start two days later. Back on `This week`, the old project is not drawn: the
    /// step shows loading until the span for the new reading is known, still loading when that
    /// span is another population, and draws only the new report.
    func testTheSameResetWithALaterStartNeverDrawsTheFallbackWeek() {
        let reset = now.addingTimeInterval(3 * 86_400)
        let fallbackStart = reset.addingTimeInterval(-604_800)
        let laterStart = fallbackStart.addingTimeInterval(2 * 86_400)
        func reading(start: Date?) -> QuotaSnapshot {
            QuotaSnapshot(tool: .claude, primaryUsedPct: 38,
                          primaryResetsAt: now.addingTimeInterval(2 * 3600),
                          primaryWindowSeconds: 18_000, secondaryUsedPct: 14,
                          secondaryResetsAt: reset, rateLimitReached: false,
                          extraUsage: .disabled, planType: "pro", accountKey: .unidentified,
                          weeklySplit: start.map {
                              WeeklySplit(rows: [WeeklySplit.Row(
                                  key: "claude_code", displayName: "Claude Code",
                                  percentOfLimit: 10, percentOfUsage: 100)!],
                                          windowStartedAt: $0, asOf: nil)
                          })
        }
        func report(_ project: String, from start: Date) -> DailyLocalReport {
            DailyLocalReport(
                tool: .claude, dayStart: start, readUntil: now, totalTokens: 500,
                sessionCount: 1, cacheHitRatio: nil,
                projects: [DailyLocalReport.Project(name: "/u/\(project)", tokens: 500,
                                                    models: [], latestEventAt: now, value: 0)],
                lastEventAt: now, value: 0)
        }
        let vm = AppViewModel()
        vm.setAccount(tool: .claude, account: .unidentified)
        let first = reading(start: nil)
        vm.apply(tool: .claude, snapshot: first, forecast: forecast(.claude), state: .healthy,
                 now: now)
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        vm.deliverPeriodReport(tool: .claude, period: .thisWeek,
                               .held(.read(.available(report("first-day", from: fallbackStart))),
                                     .thisWeek, for: first, now: now), now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.projects.map(\.name), ["first-day"])
        vm.selectPeriod(.today, tool: .claude, now: now)

        let second = reading(start: laterStart)
        vm.apply(tool: .claude, snapshot: second, forecast: forecast(.claude), state: .healthy,
                 now: now)
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.availability, .loading, "span not known yet")
        XCTAssertEqual(vm.claudeState.localActivity?.projects.map(\.name), [])

        let key = LocalReportPeriod.thisWeek.spanKey(snapshot: second, now: now, calendar: .current)
        vm.applyPeriodSpan(tool: .claude, period: .thisWeek,
                           ResolvedPeriodSpan(span: .interval(DateInterval(start: laterStart,
                                                                           end: now)),
                                              key: key), now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.availability, .loading,
                       "the span is known and the held report is another population")
        XCTAssertEqual(vm.claudeState.localActivity?.projects.map(\.name), [])

        vm.deliverPeriodReport(tool: .claude, period: .thisWeek,
                               .held(.read(.available(report("later", from: laterStart))),
                                     .thisWeek, for: second, now: now), now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.projects.map(\.name), ["later"])
    }

    /// A Codex five-hour window whose reset moves forward 30 s: within the reset jitter, so the
    /// same window for grouping, but its start moved too, and a project whose only request was
    /// ten seconds after the old start is outside the new window. The report read for the old
    /// reading is not drawn under the new one, nor under a later reading that repeats the old
    /// values before its span is resolved again.
    func testAResetMovedWithinTheJitterNeverDrawsTheOldWindowsReport() {
        let reset = now.addingTimeInterval(2 * 3600)
        func reading(_ reset: Date) -> QuotaSnapshot {
            QuotaSnapshot(tool: .codex, primaryUsedPct: 38, primaryResetsAt: reset,
                          primaryWindowSeconds: 18_000, secondaryUsedPct: nil,
                          secondaryResetsAt: nil, rateLimitReached: false,
                          source: .appServerRPC, planType: "plus", accountKey: .unidentified)
        }
        func report(_ project: String, from start: Date) -> DailyLocalReport {
            DailyLocalReport(
                tool: .codex, dayStart: start, readUntil: now, totalTokens: 500,
                sessionCount: 1, cacheHitRatio: nil,
                projects: [DailyLocalReport.Project(name: "/u/\(project)", tokens: 500,
                                                    models: [],
                                                    latestEventAt: start.addingTimeInterval(10),
                                                    value: 0)],
                lastEventAt: start.addingTimeInterval(10), value: 0)
        }
        let vm = AppViewModel()
        vm.setAccount(tool: .codex, account: .unidentified)
        let first = reading(reset)
        vm.apply(tool: .codex, snapshot: first, forecast: forecast(.codex), state: .healthy,
                 now: now)
        XCTAssertEqual(vm.shownPeriod(.codex), .fiveHour)
        vm.deliverPeriodReport(tool: .codex, period: .fiveHour,
                               .held(.read(.available(report("edge", from: reset - 18_000))),
                                     .fiveHour, for: first, now: now), now: now)
        XCTAssertEqual(vm.codexState.localActivity?.projects.map(\.name), ["edge"])

        let moved = reading(reset.addingTimeInterval(30))
        vm.apply(tool: .codex, snapshot: moved, forecast: forecast(.codex), state: .healthy,
                 now: now)
        XCTAssertEqual(vm.codexState.localActivity?.availability, .loading)
        XCTAssertEqual(vm.codexState.localActivity?.projects.map(\.name), [])

        // The old values again, before anything is resolved for them: still not drawn.
        vm.apply(tool: .codex, snapshot: first, forecast: forecast(.codex), state: .healthy,
                 now: now)
        XCTAssertEqual(vm.codexState.localActivity?.projects.map(\.name), [],
                       "a span resolved before the reading changed is not reused")

        vm.apply(tool: .codex, snapshot: moved, forecast: forecast(.codex), state: .healthy,
                 now: now)
        vm.deliverPeriodReport(tool: .codex, period: .fiveHour,
                               .held(.read(.available(report("inside", from: reset + 30 - 18_000))),
                                     .fiveHour, for: moved, now: now), now: now)
        XCTAssertEqual(vm.codexState.localActivity?.projects.map(\.name), ["inside"])
    }

    /// An unidentified Claude account: the split's start is the same in both readings, but the
    /// first one's `as_of` is stale, so its week is the fallback; the second one's is fresh, so
    /// the supplied start counts. The fallback week's report is not drawn under the second.
    func testAnAsOfThatMakesTheSuppliedStartCountNeverDrawsTheFallbackWeek() {
        let reset = now.addingTimeInterval(3 * 86_400)
        let fallbackStart = reset.addingTimeInterval(-604_800)
        let laterStart = fallbackStart.addingTimeInterval(2 * 86_400)
        func reading(asOf: Date) -> QuotaSnapshot {
            QuotaSnapshot(tool: .claude, primaryUsedPct: 38,
                          primaryResetsAt: now.addingTimeInterval(2 * 3600),
                          primaryWindowSeconds: 18_000, secondaryUsedPct: 14,
                          secondaryResetsAt: reset, rateLimitReached: false,
                          extraUsage: .disabled, planType: "pro", accountKey: .unidentified,
                          weeklySplit: WeeklySplit(rows: [WeeklySplit.Row(
                              key: "claude_code", displayName: "Claude Code",
                              percentOfLimit: 10, percentOfUsage: 100)!],
                                                   windowStartedAt: laterStart, asOf: asOf))
        }
        let stale = reading(asOf: laterStart.addingTimeInterval(-3600))
        let fresh = reading(asOf: laterStart.addingTimeInterval(3600))
        XCTAssertEqual(stale.liveWeeklyStart(polledAt: now), fallbackStart)
        XCTAssertEqual(fresh.liveWeeklyStart(polledAt: now), laterStart)
        let firstDay = DailyLocalReport(
            tool: .claude, dayStart: fallbackStart, readUntil: now, totalTokens: 500,
            sessionCount: 1, cacheHitRatio: nil,
            projects: [DailyLocalReport.Project(name: "/u/first-day", tokens: 500, models: [],
                                                latestEventAt: fallbackStart + 3600, value: 0)],
            lastEventAt: fallbackStart + 3600, value: 0)
        let vm = AppViewModel()
        vm.setAccount(tool: .claude, account: .unidentified)
        vm.apply(tool: .claude, snapshot: stale, forecast: forecast(.claude), state: .healthy,
                 now: now)
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        vm.deliverPeriodReport(tool: .claude, period: .thisWeek,
                               .held(.read(.available(firstDay)), .thisWeek, for: stale, now: now),
                               now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.projects.map(\.name), ["first-day"])

        vm.apply(tool: .claude, snapshot: fresh, forecast: forecast(.claude), state: .healthy,
                 now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.availability, .loading)
        XCTAssertEqual(vm.claudeState.localActivity?.projects.map(\.name), [])
    }
}
