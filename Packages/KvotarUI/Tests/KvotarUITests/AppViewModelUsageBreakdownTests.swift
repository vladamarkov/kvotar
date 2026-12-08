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

    /// Two readings with identical values that resolve `This week` to different spans (the
    /// coordinator resolves each reading on its own, with its poll time and the store after its
    /// write): the report read for the first reading's span is never drawn for the second one.
    /// A new poll handed over without its spans draws no period report either.
    func testIdenticalReadingsWithDifferentSpansNeverShareADrawnReport() {
        let reset = now.addingTimeInterval(3 * 86_400)
        let fallbackStart = reset.addingTimeInterval(-604_800)
        let laterStart = fallbackStart.addingTimeInterval(2 * 86_400)
        let reading = QuotaSnapshot(tool: .claude, primaryUsedPct: 38,
                                    primaryResetsAt: now.addingTimeInterval(2 * 3600),
                                    primaryWindowSeconds: 18_000, secondaryUsedPct: 14,
                                    secondaryResetsAt: reset, rateLimitReached: false,
                                    extraUsage: .disabled, planType: "pro",
                                    accountKey: .unidentified)
        func spans(_ serial: Int, week start: Date) -> ReadingSpans {
            ReadingSpans(reading: serial,
                         spans: [.thisWeek: .interval(DateInterval(start: start, end: now))],
                         validUntil: nil)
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
        vm.apply(tool: .claude, snapshot: reading, forecast: forecast(.claude), state: .healthy,
                 now: now, readingSpans: spans(1, week: fallbackStart))
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        vm.applyPeriodReport(tool: .claude, period: .thisWeek,
                             .held(.read(.available(report("first-day", from: fallbackStart))),
                                   .thisWeek, for: reading, now: now), now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.projects.map(\.name), ["first-day"])

        vm.apply(tool: .claude, snapshot: reading, forecast: forecast(.claude), state: .healthy,
                 now: now, readingSpans: spans(2, week: laterStart))
        XCTAssertEqual(vm.claudeState.localActivity?.availability, .loading)
        XCTAssertEqual(vm.claudeState.localActivity?.projects.map(\.name), [])

        vm.applyPeriodReport(tool: .claude, period: .thisWeek,
                             .held(.read(.available(report("later", from: laterStart))),
                                   .thisWeek, for: reading, now: now), now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.projects.map(\.name), ["later"])

        // The same values polled again, its spans not handed over: nothing held is drawn.
        vm.apply(tool: .claude, snapshot: reading, forecast: forecast(.claude), state: .healthy,
                 now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.availability, .loading)
        XCTAssertEqual(vm.claudeState.localActivity?.projects.map(\.name), [])
        // Older spans arriving late are ignored.
        vm.applyReadingSpans(tool: .claude, spans(1, week: fallbackStart), now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.projects.map(\.name), [])
    }

    /// The spans of the reading on screen expire with its windows: past the five-hour reset the
    /// held report is not drawn and the coordinator is asked, once, to resolve them again.
    func testExpiredSpansDrawNothingAndAreAskedForAgainOnce() {
        let reset = now.addingTimeInterval(600)
        let reading = QuotaSnapshot(tool: .codex, primaryUsedPct: 38, primaryResetsAt: reset,
                                    primaryWindowSeconds: 18_000, secondaryUsedPct: 14,
                                    secondaryResetsAt: now.addingTimeInterval(3 * 86_400),
                                    secondaryWindowSeconds: 604_800, rateLimitReached: false,
                                    source: .appServerRPC, planType: "plus")
        let start = reset.addingTimeInterval(-18_000)
        let vm = AppViewModel()
        var asked: [Int] = []
        vm.onReadingSpansExpired = { _, reading in asked.append(reading) }
        vm.apply(tool: .codex, snapshot: reading, forecast: forecast(.codex), state: .healthy,
                 now: now, readingSpans: ReadingSpans(
                    reading: 1, spans: [.fiveHour: .interval(DateInterval(start: start, end: now)),
                                        .thisWeek: .interval(DateInterval(start: start, end: now))],
                    validUntil: reading.windowsValidUntil(after: now)))
        vm.selectPeriod(.thisWeek, tool: .codex, now: now)
        vm.applyPeriodReport(tool: .codex, period: .thisWeek,
                             .held(.read(.available(weekReport(.codex, project: "p"))), .thisWeek,
                                   for: reading, now: now,
                                   span: DateInterval(start: start, end: now)), now: now)
        XCTAssertEqual(vm.codexState.localActivity?.projects.map(\.name), ["p"])
        let later = reset.addingTimeInterval(61)
        vm.refreshFreshness(now: later)
        XCTAssertEqual(vm.codexState.localActivity?.availability, .loading)
        XCTAssertEqual(vm.codexState.localActivity?.projects.map(\.name), [])
        vm.refreshFreshness(now: later.addingTimeInterval(1))
        XCTAssertEqual(asked, [1], "asked once, for the reading whose spans expired")
    }

    // MARK: The product view

    private func split(_ name: String = "Chats", limit: Double = 5) -> ProductSplit {
        .live(.init(rows: [WeeklySplit.Row(key: nil, displayName: name, percentOfLimit: limit,
                                           percentOfUsage: nil)!],
                    weeklyUsedPct: 14, polledAt: now, asOf: now.addingTimeInterval(-60)))
    }

    private func visible(_ vm: AppViewModel, _ tool: Tool) -> [LocalActivitySection.VisibleRow] {
        let section = tool == .claude ? vm.claudeState.localActivity : vm.codexState.localActivity
        return section?.visibleRows(projectsExpanded: false) ?? []
    }

    /// The pick is one value for the session: kept across weeks, a period with no split and a
    /// visit to the other tab; a new view model opens on products again.
    func testTheViewChoiceIsRememberedForTheSession() {
        let vm = rendered()
        vm.resolveProducts(tool: .claude, [.thisWeek: split("A"), .lastWeek: split("B")], now: now)
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.view, .product, "opens on products")
        vm.selectView(.project, now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.view, .project)
        XCTAssertEqual(vm.claudeState.localActivity?.viewSwitch, .project)
        vm.selectPeriod(.lastWeek, tool: .claude, now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.view, .project, "kept on the other week")
        vm.selectPeriod(.today, tool: .claude, now: now)
        XCTAssertNil(vm.claudeState.localActivity?.viewSwitch, "Today has no split")
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        // A real visit to the other tab and back.
        vm.selectTab(.codex, now: now)
        XCTAssertEqual(vm.activeTab, .codex)
        vm.selectPeriod(.thisWeek, tool: .codex, now: now)
        vm.selectTab(.claude, now: now)
        XCTAssertEqual(vm.activeTab, .claude)
        XCTAssertEqual(vm.claudeState.localActivity?.period, .thisWeek)
        XCTAssertEqual(vm.claudeState.localActivity?.view, .project, "kept after the other tab")
        XCTAssertFalse(visible(vm, .claude).contains(.productBar), "the week still shows projects")
        vm.selectView(.product, now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.view, .product)

        let fresh = rendered()
        fresh.resolveProducts(tool: .claude, [.thisWeek: split("A")], now: now)
        fresh.selectPeriod(.thisWeek, tool: .claude, now: now)
        XCTAssertEqual(fresh.claudeState.localActivity?.view, .product, "not persisted")
    }

    /// A segment's click has one job, switching the view: `By project` and `By product` select
    /// and pin nothing. The `By project` card, E-26, still peeks on hover at the button's own
    /// site, a separate site from the heading.
    func testAViewSwitchClickSelectsWithoutPinningAndByProjectStillPeeks() async {
        let vm = rendered()
        let clock = ManualClock()
        vm.hoverPeekDelay = .milliseconds(20)
        vm.hoverClock = clock
        vm.hoverSettle = 0
        vm.resolveProducts(tool: .claude, [.thisWeek: split()], now: now)
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        vm.selectView(.project, now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.view, .project)
        XCTAssertNil(vm.pinnedCard, "a click on By project only selects")
        XCTAssertNil(vm.activeCard)
        let button = ExplanationTarget(.byProject, site: "view switch by project")
        XCTAssertEqual(LocalActivitySection.byProjectButtonSite, button.site)
        XCTAssertNotEqual(LocalActivitySection.byProjectButtonSite, LocalActivitySection.projectsSite,
                          "the button and the heading are two sites")
        XCTAssertEqual(vm.claudeState.localActivity?.byProjectCard,
                       ExplanationRegistry.card(.byProject, tool: .claude), "the hover content is E-26")
        XCTAssertNotNil(vm.claudeState.localActivity?.byProjectCard)
        vm.explanationHover(button, hovering: true)
        await clock.advance(60)
        XCTAssertEqual(vm.peekedCard, button, "resting on By project peeks its card")
        XCTAssertNil(vm.pinnedCard)
        vm.explanationHover(button, hovering: false)
        vm.selectView(.product, now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.view, .product)
        XCTAssertNil(vm.pinnedCard, "a click on By product only selects")
    }

    /// A pin lives only while its target is drawn: the product total pinned, then the setting
    /// turned off with the popover open, releases the pin; so does a new reading without the
    /// pinned row. A render that keeps the target keeps the pin.
    func testAPinnedProductTargetThatLeavesTheRenderReleasesItsPin() {
        let vm = rendered()
        vm.selectTab(.claude, now: now)
        vm.resolveProducts(tool: .claude, [.thisWeek: split("Claude Code")], now: now)
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        let total = ExplanationTarget(.productTotal, site: LocalActivitySection.productTotalSite)
        XCTAssertNotNil(vm.claudeState.localActivity?.productView?.totalCard)
        vm.togglePinnedCard(total)
        vm.refreshFreshness(now: now)
        XCTAssertEqual(vm.pinnedCard, total, "still drawn: kept")
        vm.setProductsEnabled(false, now: now)
        XCTAssertNil(vm.pinnedCard, "the setting turned off removed the total")

        vm.setProductsEnabled(true, now: now)
        let row = ExplanationTarget(.productAgent, site: LocalActivitySection.productRowSite(0))
        vm.togglePinnedCard(row)
        XCTAssertEqual(vm.pinnedCard, row)
        vm.resolveProducts(tool: .claude, [.thisWeek: split("Chats")], now: now)
        XCTAssertNil(vm.pinnedCard, "a new reading without the pinned row")

        // Any other target: released when the overlay no longer lays it out.
        let other = ExplanationTarget(.breakdownTitle, site: LocalActivitySection.titleSite)
        vm.togglePinnedCard(other)
        vm.pinnedTargetLeftRender(drawn: [other, total])
        XCTAssertEqual(vm.pinnedCard, other)
        vm.pinnedTargetLeftRender(drawn: [total])
        XCTAssertNil(vm.pinnedCard)
    }

    /// A pin belongs to the product that was pinned. The not-reported card of the first row,
    /// Atlas, is pinned; a new reading with Atlas still first keeps it; a new reading where Birch,
    /// also without a figure, takes the first place releases it, though the element and the
    /// place are the same. Diagnostics keep the place, never the name.
    func testAPinnedRowIsReleasedWhenAnotherProductTakesItsPlace() {
        func notReported(_ names: [String], key: String? = nil) -> ProductSplit {
            .live(.init(rows: names.map {
                WeeklySplit.Row(key: key, displayName: $0, percentOfLimit: nil, percentOfUsage: nil)!
            }, weeklyUsedPct: 14, polledAt: now, asOf: now.addingTimeInterval(-60)))
        }
        let vm = rendered()
        vm.selectTab(.claude, now: now)
        vm.resolveProducts(tool: .claude, [.thisWeek: notReported(["Atlas", "Chats"])], now: now)
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        let first = ExplanationTarget(.productNotReported, site: LocalActivitySection.productRowSite(0))
        vm.togglePinnedCard(first)
        XCTAssertEqual(vm.pinnedCard, first)
        vm.resolveProducts(tool: .claude, [.thisWeek: notReported(["Atlas", "Birch"])], now: now)
        XCTAssertEqual(vm.pinnedCard, first, "the same product in its place: kept")
        vm.resolveProducts(tool: .claude, [.thisWeek: notReported(["Birch", "Chats"])], now: now)
        XCTAssertNil(vm.pinnedCard, "Birch took Atlas's place")
        let snapshot = vm.explanationSnapshot(now: now)
        let sites = snapshot?.tools.flatMap { $0.entries.map(\.site) } ?? []
        XCTAssertTrue(sites.contains("product row 1"), "\(sites)")
        let json = String(decoding: try! JSONEncoder().encode(snapshot), as: UTF8.self)
        XCTAssertFalse(json.contains("Birch") || json.contains("Atlas"), "no name in diagnostics")
    }

    /// A provider key and a shown name are different identities even when they are the same
    /// text: Atlas (key `Studio`) and Studio (no key) swap places, and the pin on the first row,
    /// Atlas, is released. Diagnostics keep the place only.
    func testAKeyAndANameWithTheSameTextAreDifferentProducts() {
        let atlas = WeeklySplit.Row(key: "Studio", displayName: "Atlas", percentOfLimit: nil,
                                    percentOfUsage: nil)!
        let studio = WeeklySplit.Row(key: nil, displayName: "Studio", percentOfLimit: nil,
                                     percentOfUsage: nil)!
        func split(_ rows: [WeeklySplit.Row]) -> ProductSplit {
            .live(.init(rows: rows, weeklyUsedPct: 14, polledAt: now,
                        asOf: now.addingTimeInterval(-60)))
        }
        let vm = rendered()
        vm.selectTab(.claude, now: now)
        vm.resolveProducts(tool: .claude, [.thisWeek: split([atlas, studio])], now: now)
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        let first = ExplanationTarget(.productNotReported, site: LocalActivitySection.productRowSite(0))
        vm.togglePinnedCard(first)
        XCTAssertEqual(vm.pinnedCard, first)
        vm.resolveProducts(tool: .claude, [.thisWeek: split([atlas, studio])], now: now)
        XCTAssertEqual(vm.pinnedCard, first, "the same order: kept")
        vm.resolveProducts(tool: .claude, [.thisWeek: split([studio, atlas])], now: now)
        XCTAssertNil(vm.pinnedCard, "Studio took Atlas's place")
        let snapshot = vm.explanationSnapshot(now: now)
        let sites = snapshot?.tools.flatMap { $0.entries.map(\.site) } ?? []
        XCTAssertTrue(sites.contains("product row 1"), "\(sites)")
        let json = String(decoding: try! JSONEncoder().encode(snapshot), as: UTF8.self)
        XCTAssertFalse(json.contains("Atlas") || json.contains("Studio"), "no name in diagnostics")
    }

    /// One switch for both tabs: turning the setting off hides Claude's products and Codex's
    /// `Last week` no-split line in the same step, and turning it on brings both back with no
    /// new reading. Codex's `This week` has no line either way.
    func testOneSwitchForBothTabs() {
        let vm = rendered()
        vm.resolveProducts(tool: .claude, [.thisWeek: split()], now: now)
        vm.resolveProducts(tool: .codex, [.thisWeek: ProductSplit.none,
                                          .lastWeek: ProductSplit.none], now: now)
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        vm.selectPeriod(.thisWeek, tool: .codex, now: now)
        XCTAssertFalse(visible(vm, .codex).contains { if case .noSplit = $0 { return true } else { return false } },
                       "Codex's current week has no product line")
        vm.selectPeriod(.lastWeek, tool: .codex, now: now)
        XCTAssertTrue(visible(vm, .claude).contains(.productBar))
        XCTAssertTrue(visible(vm, .codex).contains(.noSplit("No breakdown for last week.")))
        vm.setProductsEnabled(false, now: now)
        XCTAssertFalse(visible(vm, .claude).contains(.productBar))
        XCTAssertFalse(visible(vm, .claude).contains(.viewSwitch))
        XCTAssertFalse(visible(vm, .codex).contains { if case .noSplit = $0 { return true } else { return false } })
        vm.setProductsEnabled(true, now: now)
        XCTAssertTrue(visible(vm, .claude).contains(.productBar))
        XCTAssertTrue(visible(vm, .codex).contains(.noSplit("No breakdown for last week.")))
    }

    /// A retry's products are handed over only to the reading they were resolved for.
    func testRetriedProductsLandOnlyOnTheirReading() {
        let vm = rendered()
        vm.applyReadingSpans(tool: .claude, ReadingSpans(reading: 4, spans: [:], validUntil: nil),
                             now: now)
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        let evidence = ProductEvidence(account: nil, window: .none, recorded: false)
        vm.applyProducts(tool: .claude, reading: 3,
                         [.thisWeek: ProductResult(split: split(), evidence: evidence)], now: now)
        XCTAssertNil(vm.claudeState.localActivity?.productView, "an older reading's retry")
        vm.applyProducts(tool: .claude, reading: 4,
                         [.thisWeek: ProductResult(split: split(), evidence: evidence)], now: now)
        XCTAssertEqual(vm.claudeState.localActivity?.productView?.rows.map(\.name), ["Chats"])
    }

    /// The outgoing account's products are never drawn under the incoming one.
    func testAnAccountChangeDrawsNoProductsOfThePreviousAccount() {
        let a = AccountKey.identified(tool: .claude, userId: "user-synthetic-0001",
                                      workspaceId: "org-synthetic-a")
        let b = AccountKey.identified(tool: .claude, userId: "user-synthetic-0002",
                                      workspaceId: "org-synthetic-b")
        let vm = AppViewModel()
        vm.setAccount(tool: .claude, account: a)
        vm.apply(tool: .claude, snapshot: snapshot(.claude, account: a),
                 forecast: forecast(.claude), state: .healthy, now: now)
        vm.resolveProducts(tool: .claude, [.thisWeek: split()], account: a, now: now)
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        XCTAssertNotNil(vm.claudeState.localActivity?.productView)
        vm.setAccount(tool: .claude, account: b)
        vm.refreshFreshness(now: now)
        XCTAssertNil(vm.claudeState.localActivity?.productView)
        XCTAssertNil(vm.claudeState.localActivity?.viewSwitch)
    }
}
