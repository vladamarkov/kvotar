import XCTest
import SwiftUI
import AppKit
import KvotarCore
@testable import KvotarUI

/// The Plan check's recommendation in the popover's plan row and the footer (docs/spec/
/// plan-check-v2.md, "The popover row"; ruling 29 c): its words, its place in the drawn popover,
/// and when it is not drawn. The popover is
/// drawn offscreen through `NSHostingView` and read back through its accessibility elements.
@MainActor
final class PlanCheckLineViewTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_789_000_000)
    private let claudeKey = AccountKey(rawValue: "claude:synthetic-line")
    private let codexKey = AccountKey(rawValue: "codex:synthetic-line")

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    // MARK: Words

    /// The recommendation (ruling 28 a), a Keep too (ruling 29 c), with no icon; during a block
    /// `Review access options` with the warning triangle (ruling 34). Set aside, the row
    /// shows the plan alone.
    func testTheWords() throws {
        let table = try PlanCheckTestTable.load()
        func line(_ name: String) throws -> PlanCheckPanel.Line? {
            try XCTUnwrap(PlanCheckFixtures.fixture(name, table: table), name).panel.line
        }
        XCTAssertEqual(try line("five-hour-you-pay"),
                       .init(text: "Keep Plus for now", spoken: "Keep Plus for now"))
        XCTAssertEqual(try line("monthly-company")?.text, "Keep your plan for now")
        XCTAssertEqual(try line("model")?.text, "Keep Plus for now")
        for blocked in ["weekly-company-blocked", "blocked-now", "blocked-credit-limit"] {
            XCTAssertEqual(try line(blocked), .init(text: "Review access options", spoken: "Review access options",
                                                    icon: .blocked), blocked)
        }
        XCTAssertEqual(try line("fits"), .init(text: "Keep Plus", spoken: "Keep Plus"))
        for name in ["too-early", "one-long", "no-pattern"] {
            XCTAssertEqual(try line(name)?.text, "Keep Plus for now", name)
        }
        XCTAssertEqual(try line("early-look-claude")?.text, "Keep Pro for now")
        XCTAssertNil(try line("set-aside"), "set aside: the plan alone")
    }

    /// An active `Not now` hides the row's recommendation under every answer, Never included;
    /// Undo brings it back, Never's own recommendation alone.
    func testNotNowHidesTheRowUnderEveryAnswer() throws {
        let table = try PlanCheckTestTable.load()
        let set = try XCTUnwrap(PlanCheckFixtures.fixture("set-aside", table: table))
        XCTAssertNotNil(set.result.state.heldNotNow)
        for answer in WorkAnswer.allCases {
            let f = try XCTUnwrap(PlanCheckFixtures.fixture("set-aside", table: table, choices: [.answer(answer)]))
            XCTAssertNotNil(f.result.state.heldNotNow, "\(answer): still set aside")
            XCTAssertNil(f.panel.line, "\(answer): the plan alone")
        }
        let undone = try XCTUnwrap(PlanCheckFixtures.fixture("set-aside", table: table,
                                                             choices: [.answer(.never), .undoNotNow]))
        let never = try XCTUnwrap(PlanCheckFixtures.fixture("five-hour-you-pay", table: table,
                                                            choices: [.answer(.never)]))
        XCTAssertNotNil(undone.panel.line, "Undo brings it back")
        XCTAssertEqual(undone.panel.line, never.panel.line, "Never's recommendation alone")
    }

    // MARK: The drawn popover

    private func claudeState(recommendation: Bool) -> ClaudeDisplayState {
        let snapshot = QuotaSnapshot(
            tool: .claude, primaryUsedPct: recommendation ? 100 : 45,
            primaryResetsAt: now.addingTimeInterval(2 * 3600), primaryWindowSeconds: 18_000,
            secondaryUsedPct: 20, secondaryResetsAt: now.addingTimeInterval(5 * 86_400),
            rateLimitReached: recommendation, extraUsage: .disabled, source: .oauth, planType: "pro")
        let forecast = Forecast(tool: .claude, tier: .fullRunway, runwayMinutes: 400,
                                burnRatePerMin: 0.04, isEstimate: false, pollCount: 10)
        let base = DisplayFormatter.claude(
            state: recommendation ? .overQuota : .healthy, snapshot: snapshot, forecast: forecast,
            pollAsOf: now.addingTimeInterval(-35), now: now)
        return ClaudeDisplayState(
            dot: base.dot, phase: .content, header: base.header,
            recommendation: base.recommendation, recommendationSeverity: base.recommendationSeverity,
            otherLimits: base.otherLimits, localActivity: Stub.local(tool: .claude, tokens: "1.2M", sessions: "3 sessions"))
    }

    private func model(recommendation: Bool = true, line: Bool = true) -> AppViewModel {
        let vm = AppViewModel()
        vm.forcedFixtures = [:]
        vm.setAccount(tool: .claude, account: claudeKey)
        vm.setAccount(tool: .codex, account: codexKey)
        vm.claudeState = claudeState(recommendation: recommendation)
        vm.activeTab = .claude
        if line { vm.setPlanCheckLines([.claude: self.line]) }
        return vm
    }

    /// A view drawn offscreen at the popover's width and its own height, as rows of pixels.
    private func rows<V: View>(_ view: V, vm: AppViewModel) throws -> [Data] {
        let hosting = NSHostingView(rootView: AnyView(view.environmentObject(vm)
            .frame(width: PopoverView.width).fixedSize(horizontal: false, vertical: true)))
        hosting.frame = NSRect(x: 0, y: 0, width: PopoverView.width, height: 10)
        hosting.frame.size.height = max(1, hosting.fittingSize.height)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = hosting
        window.layoutIfNeeded()
        defer { window.contentView = nil }
        let rep = try PlanCheckSnapshots.settled(hosting)
        let data = try XCTUnwrap(rep.bitmapData)
        return (0..<rep.pixelsHigh).map { Data(bytes: data + $0 * rep.bytesPerRow, count: rep.bytesPerRow) }
    }

    /// Two rows look the same: text drawn a moved distance down can antialias a little
    /// differently, so a row may differ by a shade on average and still be the same row.
    private func same(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var total = 0
        for i in a.indices { total += abs(Int(a[i]) - Int(b[i])) }
        return Double(total) / Double(a.count) < 3
    }

    /// The first row where two drawings differ.
    private func firstDifference(_ a: [Data], _ b: [Data]) -> Int {
        (0..<min(a.count, b.count)).first { !same(a[$0], b[$0]) } ?? min(a.count, b.count)
    }

    private func claude(_ state: ClaudeDisplayState, line: PlanCheckPopoverLine?) -> ClaudePopoverContent {
        ClaudePopoverContent(state: state, planCheckLine: line)
    }

    private var line: PlanCheckPopoverLine {
        .init(tool: .claude, account: claudeKey, text: "Consider upgrading", spoken: "Consider upgrading")
    }

    private func without(recommendation state: ClaudeDisplayState, local: Bool = true) -> ClaudeDisplayState {
        ClaudeDisplayState(dot: state.dot, phase: state.phase, header: state.header,
                           otherLimits: state.otherLimits, localActivity: local ? state.localActivity : nil)
    }

    /// Where the plan row is, in points from the top of the drawn view: the first and last height
    /// at which a click at `x` opens Plan Check (the row is the only thing that does), and the
    /// view's own height.
    private func rowSpan(vm: AppViewModel, x: CGFloat = 60,
                         _ make: (@escaping () -> Void) -> some View) throws -> (top: CGFloat, bottom: CGFloat, height: CGFloat) {
        var opened = 0
        let hosting = NSHostingView(rootView: AnyView(make({ opened += 1 })
            .environmentObject(vm).frame(width: PopoverView.width).fixedSize(horizontal: false, vertical: true)))
        hosting.frame = NSRect(x: 0, y: 0, width: PopoverView.width, height: 10)
        let points = max(1, hosting.fittingSize.height)
        hosting.frame.size.height = points
        let window = NSWindow(contentRect: hosting.frame.offsetBy(dx: -20_000, dy: -20_000),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        _ = NSApplication.shared
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        var hits: [CGFloat] = []
        for top in stride(from: CGFloat(1), through: points - 1, by: 2) {
            let before = opened
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: points - top), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            if opened > before { hits.append(top) }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        let first = try XCTUnwrap(hits.first, "no plan row")
        let last = try XCTUnwrap(hits.last)
        XCTAssertEqual(CGFloat(hits.count), (last - first) / 2 + 1, "one unbroken row")
        return (first, last, points)
    }

    /// Ruling 37: the plan row sits below the limits and above `Forecast details` / `Reading
    /// details`, inside the overview, with advice and without, with a recommendation section or
    /// without one. With the limits left out it moves up by their height and still sits above the
    /// details; while the tab loads or idles there is nothing above it, and it is first.
    func testItsPlaceIsBelowTheLimits() throws {
        let vm = AppViewModel()
        let full = claudeState(recommendation: true)
        XCTAssertFalse(full.otherLimits?.isEmpty ?? true, "the fixture has limit rows")
        for advice in [line, nil] as [PlanCheckPopoverLine?] {
            for state in [full, without(recommendation: full)] {
                let name = "advice \(advice != nil), recommendation \(state.recommendation != nil)"
                let limited = try rowSpan(vm: vm) { ClaudePopoverContent(state: state, planCheckLine: advice, onOpenPlanCheck: $0) }
                let bare = try rowSpan(vm: vm) {
                    ClaudePopoverContent(state: ClaudeDisplayState(dot: state.dot, phase: .content, header: state.header,
                                                                   recommendation: state.recommendation,
                                                                   localActivity: state.localActivity),
                                         planCheckLine: advice, onOpenPlanCheck: $0)
                }
                let limitsHeight = limited.height - bare.height
                XCTAssertGreaterThan(limitsHeight, 20, name)
                XCTAssertEqual(limited.top - bare.top, limitsHeight, accuracy: 3, "\(name): right under the limits")
                XCTAssertGreaterThan(bare.top, 90, "\(name): under the hero and its lines")
                // The header alone: the same distance down to its end, where the details are.
                let header = ClaudeDisplayState(dot: state.dot, phase: .content, header: state.header,
                                                otherLimits: state.otherLimits)
                let alone = try rowSpan(vm: vm) { ClaudePopoverContent(state: header, planCheckLine: advice, onOpenPlanCheck: $0) }
                XCTAssertEqual(alone.top, limited.top, accuracy: 1, name)
                XCTAssertGreaterThan(alone.height - alone.bottom, 24, "\(name): the details row under it")
                XCTAssertLessThan(alone.height - alone.bottom, 50, "\(name): only the details row under it")
            }
        }
        for phase in [PopoverPhase.loading, .idle] {
            for (tool, span) in [("Claude", try rowSpan(vm: vm) {
                                    ClaudePopoverContent(state: ClaudeDisplayState(dot: .grey, phase: phase),
                                                         planCheckLine: line, onOpenPlanCheck: $0) }),
                                 ("Codex", try rowSpan(vm: vm) {
                                    CodexPopoverContent(state: CodexDisplayState(dot: .grey, phase: phase),
                                                        planCheckLine: line, onOpenPlanCheck: $0) })] {
                XCTAssertLessThan(span.top, 8, "\(tool) \(phase): first")
            }
        }
        // Without the plan row (previews and pictures) it is not drawn.
        XCTAssertEqual(try rows(ClaudePopoverContent(state: full), vm: vm),
                       try rows(ClaudePopoverContent(state: full, planCheckLine: line), vm: vm))
    }

    /// Ruling 37: with advice the plan is a badge on the quota title's line; without advice that
    /// line names no plan (the row does). The drawings differ first on the title line.
    func testThePlanBadgeBesideTheTitle() throws {
        let vm = AppViewModel()
        let state = without(recommendation: claudeState(recommendation: false), local: false)
        let keep = PlanCheckPopoverLine(tool: .claude, account: claudeKey, text: "Keep Pro", spoken: "Keep Pro")
        let quiet = try rows(ClaudePopoverContent(state: state, onOpenPlanCheck: {}), vm: vm)
        let badged = try rows(ClaudePopoverContent(state: state, planCheckLine: keep, onOpenPlanCheck: {}), vm: vm)
        let preview = try rows(ClaudePopoverContent(state: state), vm: vm)
        let scale = CGFloat(quiet.count) / NSHostingView(rootView: AnyView(ClaudePopoverContent(state: state, onOpenPlanCheck: {})
            .environmentObject(vm).frame(width: PopoverView.width).fixedSize(horizontal: false, vertical: true))).fittingSize.height
        XCTAssertLessThan(CGFloat(firstDifference(quiet, badged)) / scale, 34, "the badge on the title line")
        XCTAssertLessThan(CGFloat(firstDifference(preview, quiet)) / scale, 34, "no plan beside the title without advice")
    }

    /// Codex's tab puts it in the same place: below its limits, above the details.
    func testItsPlaceOnCodex() throws {
        let vm = AppViewModel()
        let snapshot = QuotaSnapshot(
            tool: .codex, primaryUsedPct: 25, primaryResetsAt: now.addingTimeInterval(2 * 3600),
            primaryWindowSeconds: 18_000, secondaryUsedPct: 15,
            secondaryResetsAt: now.addingTimeInterval(5 * 86_400), rateLimitReached: false,
            source: .appServerRPC, planType: "plus")
        let forecast = Forecast(tool: .codex, tier: .fullRunway, runwayMinutes: 7_500, burnRatePerMin: 0.01,
                                isEstimate: false, pollCount: 10)
        let base = DisplayFormatter.codex(state: .healthy, snapshot: snapshot, forecast: forecast,
                                          pollAsOf: now.addingTimeInterval(-35), now: now)
        XCTAssertFalse(base.otherLimits?.isEmpty ?? true, "the fixture has limit rows")
        let codexLine = PlanCheckPopoverLine(tool: .codex, account: codexKey, text: "Consider upgrading",
                                             spoken: "Consider upgrading", reason: "Your weekly limit ran out in 2 of the last 4 weeks.")
        for advice in [codexLine, nil] as [PlanCheckPopoverLine?] {
            let limited = try rowSpan(vm: vm) {
                CodexPopoverContent(state: CodexDisplayState(dot: base.dot, phase: .content, header: base.header,
                                                             windowGrain: base.windowGrain, otherLimits: base.otherLimits),
                                    planCheckLine: advice, onOpenPlanCheck: $0)
            }
            let bare = try rowSpan(vm: vm) {
                CodexPopoverContent(state: CodexDisplayState(dot: base.dot, phase: .content, header: base.header,
                                                             windowGrain: base.windowGrain),
                                    planCheckLine: advice, onOpenPlanCheck: $0)
            }
            let limitsHeight = limited.height - bare.height
            XCTAssertGreaterThan(limitsHeight, 20)
            XCTAssertEqual(limited.top - bare.top, limitsHeight, accuracy: 3, "right under the limits")
            XCTAssertGreaterThan(limited.height - limited.bottom, 24, "the details row under it")
            XCTAssertLessThan(limited.height - limited.bottom, 50, "only the details row under it")
        }
    }

    /// Not for another account, nor under a forced menu-bar fixture; not in setup, which has no
    /// plan row.
    func testWhenItIsNotDrawn() throws {
        let vm = AppViewModel()
        let setup = ClaudeDisplayState(dot: .grey, phase: .firstRun)
        XCTAssertEqual(try rows(ClaudePopoverContent(state: setup, onOpenPlanCheck: {}), vm: vm),
                       try rows(ClaudePopoverContent(state: setup, planCheckLine: line, onOpenPlanCheck: {}), vm: vm))

        var model = self.model()
        XCTAssertEqual(model.planCheckLine(.claude), line)
        XCTAssertNil(model.planCheckLine(.codex), "a line for one tool only")
        model.resetAccountDisplay(tool: .claude, account: AccountKey(rawValue: "claude:synthetic-other"))
        XCTAssertNil(model.planCheckLine(.claude), "read for the account before")

        model = self.model()
        model.forcedFixtures = [.claude: try XCTUnwrap(LongLimitFixture.forced("claude-limit-nearly-spent")[.claude])]
        XCTAssertNil(model.planCheckLine(.claude), "a forced menu-bar fixture")
    }

    /// After a switch to B, B's line waits for B's quota, like the day report: A's quota, live or
    /// kept from before, never has B's advice under it.
    func testTheLineWaitsForItsQuota() {
        let a = AccountKey(rawValue: "claude:synthetic-a")
        let b = AccountKey(rawValue: "claude:synthetic-b")
        func keyed(_ key: AccountKey) -> QuotaSnapshot {
            QuotaSnapshot(tool: .claude, primaryUsedPct: 11, primaryResetsAt: now.addingTimeInterval(2 * 3600),
                          primaryWindowSeconds: 18_000, secondaryUsedPct: 40,
                          secondaryResetsAt: now.addingTimeInterval(5 * 86_400), rateLimitReached: false,
                          extraUsage: .disabled, source: .oauth, planType: "max", accountKey: key)
        }
        let forecast = Forecast(tool: .claude, tier: .fullRunway, runwayMinutes: 400, burnRatePerMin: 0.04,
                                isEstimate: false, pollCount: 10)
        let bLine = PlanCheckPopoverLine(tool: .claude, account: b, text: line.text, spoken: line.spoken)
        for cached in [false, true] {
            let vm = AppViewModel()
            vm.forcedFixtures = [:]
            vm.setAccount(tool: .claude, account: a)
            if cached {
                vm.applyCached(tool: .claude, state: .healthy, snapshot: keyed(a), asOf: now.addingTimeInterval(-600),
                               now: now)
            } else {
                vm.apply(tool: .claude, snapshot: keyed(a), forecast: forecast, state: .healthy, now: now)
            }
            vm.resetAccountDisplay(tool: .claude, account: b)
            vm.setPlanCheckLines([.claude: bLine])
            XCTAssertNil(vm.planCheckLine(.claude), "A's quota is on screen (cached: \(cached))")
            vm.apply(tool: .claude, snapshot: keyed(b), forecast: forecast, state: .healthy, now: now)
            XCTAssertEqual(vm.planCheckLine(.claude), bLine, "under B's own quota (cached: \(cached))")
        }
    }

    /// The line is not tagged for explanations: what the popover explains is the same with it,
    /// and after an answer takes it away.
    func testExplanationsAreUnchanged() throws {
        func rendered(line: Bool) -> AppViewModel {
            let vm = AppViewModel()
            vm.forcedFixtures = [:]
            vm.setAccount(tool: .claude, account: claudeKey)
            let snapshot = QuotaSnapshot(
                tool: .claude, primaryUsedPct: 40, primaryResetsAt: now.addingTimeInterval(2 * 3600),
                primaryWindowSeconds: 18_000, secondaryUsedPct: 14,
                secondaryResetsAt: now.addingTimeInterval(4 * 86_400), rateLimitReached: false,
                extraUsage: .disabled, planType: "Pro", accountKey: claudeKey)
            vm.apply(tool: .claude, snapshot: snapshot,
                     forecast: Forecast(tool: .claude, tier: .fullRunway, runwayMinutes: 150, burnRatePerMin: 0.4,
                                        isEstimate: false, pollCount: 5),
                     state: .healthy, localAttribution: nil, now: now)
            if line { vm.setPlanCheckLines([.claude: self.line]) }
            return vm
        }
        let without = rendered(line: false).explanationSnapshot(now: now)
        let with = rendered(line: true)
        XCTAssertNotNil(with.planCheckLine(.claude))
        XCTAssertNotNil(without)
        XCTAssertEqual(with.explanationSnapshot(now: now), without)
        with.setPlanCheckLines([:])   // an answer of `Never` takes the line away
        XCTAssertEqual(with.explanationSnapshot(now: now), without)
    }

    // MARK: The footer

    /// `Plan check ›` sits beside History in one band at the foot of the popover, in idle and
    /// loading too; never in setup or welcome.
    func testFooter() throws {
        let footer = try rows(PopoverFooterView(), vm: AppViewModel())
        /// The popover's last rows are the footer, a row either way for fractional heights.
        func endsWithFooter(_ vm: AppViewModel) throws -> Bool {
            let drawn = try rows(PopoverView(), vm: vm)
            return (-1...1).contains { d in
                let start = drawn.count - footer.count + d
                guard start >= 0, start + footer.count <= drawn.count else { return false }
                return footer.indices.allSatisfy { same(footer[$0], drawn[start + $0]) }
            }
        }
        for phase in [PopoverPhase.loading, .idle] {
            let vm = model()
            vm.claudeState = ClaudeDisplayState(dot: .grey, phase: phase)
            XCTAssertTrue(try endsWithFooter(vm), "\(phase)")
        }
        let setup = model()
        setup.openSetup(.claude)
        XCTAssertFalse(try endsWithFooter(setup), "setup")
        let welcome = model()
        for tool in Tool.allCases { welcome.applyUndetected(tool: tool, now: now) }
        XCTAssertFalse(try endsWithFooter(welcome), "welcome")
    }

    /// The footer is History alone (ruling 28 g): a click anywhere on it opens History, never
    /// Plan Check.
    func testTheFooterIsHistoryAlone() throws {
        func clicks(_ x: CGFloat) throws -> (history: Int, plan: [Tool?]) {
            let vm = model()
            vm.activeTab = .codex
            vm.codexState = CodexDisplayState(dot: .grey, phase: .idle)
            var history = 0
            var plan: [Tool?] = []
            vm.onOpenHistory = { _ in history += 1 }
            vm.onOpenPlanCheck = { plan.append($0) }
            let hosting = NSHostingView(rootView: PopoverFooterView().environmentObject(vm)
                .frame(width: PopoverView.width))
            hosting.frame = NSRect(x: 0, y: 0, width: PopoverView.width, height: 40)
            // Ordered in, so it takes clicks, but far off every screen.
            let window = NSWindow(contentRect: hosting.frame.offsetBy(dx: -20_000, dy: -20_000),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = hosting
            _ = NSApplication.shared
            window.orderFrontRegardless()
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            defer { window.orderOut(nil) }
            let point = NSPoint(x: x, y: 20)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                window.sendEvent(event)
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            window.contentView = nil
            return (history, plan)
        }
        for x in [40, PopoverView.width - 40] {
            let c = try clicks(x)
            XCTAssertEqual(c.history, 1, "History at \(x)")
            XCTAssertEqual(c.plan, [], "no Plan Check in the footer")
        }
    }

    /// The plan row's words: the tool and the plan the header names.
    func testThePlanRowWords() {
        XCTAssertEqual(PlanCheckDisplay.popoverRowTitle(.claude, plan: "Max"), "Claude · Max")
        XCTAssertEqual(PlanCheckDisplay.popoverRowTitle(.codex, plan: "Pro 100"), "Codex · Pro 100")
        XCTAssertEqual(PlanCheckDisplay.popoverRowTitle(.codex, plan: ""), "Codex")
        XCTAssertEqual(PlanCheckDisplay.popoverRowTitle(.claude, plan: nil), "Claude")
    }

    /// Ruling 32: the whole plan row is the one way into Plan Check per tool. Across the advice,
    /// the reason under it and `Plan Check ›`, every click in the row opens it once; card and quiet row.
    func testTheWholeRowOpens() throws {
        let vm = AppViewModel()
        let state = without(recommendation: claudeState(recommendation: true))
        let reasoned = PlanCheckPopoverLine(tool: .claude, account: claudeKey, text: "Consider upgrading",
                                            spoken: "Consider upgrading",
                                            reason: "Your weekly limit ran out in 2 of the last 4 weeks.")
        for advice in [reasoned, nil] as [PlanCheckPopoverLine?] {
            let span = try rowSpan(vm: vm) { ClaudePopoverContent(state: state, planCheckLine: advice, onOpenPlanCheck: $0) }
            var opened = 0
            let hosting = NSHostingView(rootView: AnyView(ClaudePopoverContent(state: state, planCheckLine: advice,
                                                                               onOpenPlanCheck: { opened += 1 })
                .environmentObject(vm).frame(width: PopoverView.width).fixedSize(horizontal: false, vertical: true)))
            hosting.frame = NSRect(x: 0, y: 0, width: PopoverView.width, height: span.height)
            let window = NSWindow(contentRect: hosting.frame.offsetBy(dx: -20_000, dy: -20_000),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = hosting
            _ = NSApplication.shared
            window.orderFrontRegardless()
            defer { window.orderOut(nil); window.contentView = nil }
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            var clicks = 0
            for y in stride(from: span.top + 1, through: span.bottom - 1, by: 4) {
                for x in stride(from: CGFloat(20), through: PopoverView.width - 20, by: 40) {
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        let event = try XCTUnwrap(NSEvent.mouseEvent(
                            with: type, location: NSPoint(x: x, y: span.height - y), modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                        window.sendEvent(event)
                    }
                    clicks += 1
                }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            XCTAssertGreaterThan(clicks, 10)
            XCTAssertEqual(opened, clicks, "every click in the row opens Plan Check once, advice \(advice != nil)")
        }
    }

    /// The plan row, below the limits, opens that tool's tab (ruling 31), on each tab.
    func testThePlanRowButtonOpensThatToolsTab() throws {
        func press(_ tab: Tool) throws -> [Tool?] {
            let vm = model()
            vm.codexState = CodexDisplayState(dot: vm.claudeState.dot, phase: .content, header: vm.claudeState.header)
            vm.activeTab = tab
            var plan: [Tool?] = []
            vm.onOpenPlanCheck = { plan.append($0) }
            let hosting = NSHostingView(rootView: PopoverView().environmentObject(vm))
            hosting.frame = NSRect(x: 0, y: 0, width: PopoverView.width, height: 700)
            // Ordered in, so it takes clicks, but far off every screen.
            let window = NSWindow(contentRect: hosting.frame.offsetBy(dx: -20_000, dy: -20_000),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = hosting
            _ = NSApplication.shared
            window.orderFrontRegardless()
            defer { window.orderOut(nil); window.contentView = nil }
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            // The plan row is below the limits; the whole row is the button. Clicks down the
            // popover at `Plan Check ›` until one lands on it.
            search: for top in stride(from: CGFloat(36), through: 660, by: 3) {
                for x in [PopoverView.width - 50] {
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        let event = try XCTUnwrap(NSEvent.mouseEvent(
                            with: type, location: NSPoint(x: x, y: 700 - top), modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                        window.sendEvent(event)
                    }
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                    if !plan.isEmpty { break search }
                }
            }
            return plan
        }
        XCTAssertEqual(try press(.claude), [.claude])
        XCTAssertEqual(try press(.codex), [.codex])
    }

    /// In a popover too short for its content, the footer is at the end of the scroll: scrolled
    /// there, it is drawn and takes the click, and it opens History.
    func testTheFooterAfterScrolling() throws {
        let vm = model()
        vm.popoverMaxHeight = 300
        var plan: [Tool?] = []
        var history = 0
        vm.onOpenPlanCheck = { plan.append($0) }
        vm.onOpenHistory = { _ in history += 1 }
        let hosting = NSHostingView(rootView: PopoverView().environmentObject(vm))
        hosting.frame = NSRect(x: -20_000, y: -20_000, width: PopoverView.width, height: 300)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        _ = NSApplication.shared
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        func scrollViews(_ view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
        }
        let scroll = try XCTUnwrap(scrollViews(hosting).first, "one scroll body")
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertGreaterThan(document.frame.height, scroll.contentView.bounds.height, "too short for it")
        let end = document.isFlipped ? document.frame.height - scroll.contentView.bounds.height : 0
        scroll.contentView.scroll(to: NSPoint(x: 0, y: end))
        scroll.reflectScrolledClipView(scroll.contentView)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: PopoverView.width - 40, y: 12), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(history, 1, "the last rows are the footer, and it is History")
        XCTAssertEqual(plan, [])
    }

    /// The plan row is the way in while the tab loads or idles too; not before the tool
    /// is found.
    func testThePlanRowInLoadingAndIdle() throws {
        let vm = AppViewModel()
        let open = {}
        for phase in [PopoverPhase.loading, .idle] {
            let plainClaude = try rows(ClaudePopoverContent(state: ClaudeDisplayState(dot: .grey, phase: phase)), vm: vm)
            let rowClaude = try rows(ClaudePopoverContent(state: ClaudeDisplayState(dot: .grey, phase: phase),
                                                          onOpenPlanCheck: open), vm: vm)
            XCTAssertGreaterThan(rowClaude.count, plainClaude.count, "Claude \(phase)")
            let plainCodex = try rows(CodexPopoverContent(state: CodexDisplayState(dot: .grey, phase: phase)), vm: vm)
            let rowCodex = try rows(CodexPopoverContent(state: CodexDisplayState(dot: .grey, phase: phase),
                                                        onOpenPlanCheck: open), vm: vm)
            XCTAssertGreaterThan(rowCodex.count, plainCodex.count, "Codex \(phase)")
        }
        let first = try rows(ClaudePopoverContent(state: ClaudeDisplayState(dot: .grey, phase: .firstRun)), vm: vm)
        let firstRow = try rows(ClaudePopoverContent(state: ClaudeDisplayState(dot: .grey, phase: .firstRun),
                                                     onOpenPlanCheck: open), vm: vm)
        XCTAssertEqual(first.count, firstRow.count)
    }
}
