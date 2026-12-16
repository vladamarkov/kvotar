import XCTest
import SwiftUI
import AppKit
import KvotarCore
@testable import KvotarUI

/// The Plan check's popover line and footer link (docs/spec/stops-and-plan-check.md, "The popover
/// line"): its words, its place in the drawn popover, and when it is not drawn. The popover is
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

    /// The heading without its full stop, and ` ›`; during a block `Review access options ›`.
    /// Spoken without the arrow. No line without a suggestion, under an early look, or set aside.
    func testTheWords() throws {
        let table = try PlanCheckTestTable.load()
        func line(_ name: String) throws -> PlanCheckPanel.Line? {
            try XCTUnwrap(PlanCheckFixtures.fixture(name, table: table), name).panel.line
        }
        XCTAssertEqual(try line("five-hour-you-pay"),
                       .init(text: "Your 5-hour limit keeps running out ›", spoken: "Your 5-hour limit keeps running out"))
        XCTAssertEqual(try line("monthly-company")?.text, "Your monthly limit keeps running out ›")
        XCTAssertEqual(try line("model")?.text, "Your Fable weekly limit keeps running out ›")
        for blocked in ["weekly-company-blocked", "blocked-now", "blocked-credit-limit"] {
            XCTAssertEqual(try line(blocked), .init(text: "Review access options ›", spoken: "Review access options"),
                           blocked)
        }
        for none in ["too-early", "fits", "one-long", "no-pattern", "set-aside",
                     "early-look", "early-look-claude", "early-look-blocked", "early-look-why"] {
            XCTAssertNil(try line(none), none)
        }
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
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        defer { window.contentView = nil }
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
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
        .init(tool: .claude, account: claudeKey, text: "Your 5-hour limit keeps running out ›",
              spoken: "Your 5-hour limit keeps running out")
    }

    private func without(recommendation state: ClaudeDisplayState, local: Bool = true) -> ClaudeDisplayState {
        ClaudeDisplayState(dot: state.dot, phase: state.phase, header: state.header,
                           otherLimits: state.otherLimits, localActivity: local ? state.localActivity : nil)
    }

    /// Where the line went into `plain`: the first row that differs, provided every row from
    /// there on reappears in `lined` moved down by the line's height. Heights are fractional, so
    /// a row may land one row either side. Nil when the drawings differ in any other way.
    private func insertion(_ plain: [Data], _ lined: [Data]) -> Int? {
        let height = lined.count - plain.count
        guard height > 0 else { return nil }
        let top = firstDifference(plain, lined)
        let moved = (top..<plain.count).filter { y in
            (-1...1).contains { d in
                let i = y + height + d
                return i >= 0 && i < lined.count && same(plain[y], lined[i])
            }
        }
        return Double(moved.count) >= Double(plain.count - top) * 0.98 ? top : nil
    }

    /// Drawn with and without the line, the line is a band put in whole: below the recommendation,
    /// with the whole usage breakdown after it. With no recommendation, the same.
    func testItsPlace() throws {
        let vm = AppViewModel()
        let full = claudeState(recommendation: true)
        XCTAssertNotNil(full.recommendation)
        let bare = without(recommendation: full)
        func noUsage(_ state: ClaudeDisplayState) -> ClaudeDisplayState {
            ClaudeDisplayState(dot: state.dot, phase: state.phase, header: state.header,
                               recommendation: state.recommendation,
                               recommendationSeverity: state.recommendationSeverity,
                               otherLimits: state.otherLimits)
        }
        // A section's own spacing, in rows, which the measures below may count on either side.
        let spacing = 24

        for (name, state) in [("with a recommendation", full), ("without one", bare)] {
            let plain = try rows(claude(state, line: nil), vm: vm)
            let lined = try rows(claude(state, line: line), vm: vm)
            let at = try XCTUnwrap(insertion(plain, lined), "\(name): the line is one band put in")
            let usageHeight = plain.count - (try rows(claude(noUsage(state), line: nil), vm: vm)).count
            XCTAssertGreaterThan(usageHeight, 100, name)
            XCTAssertLessThanOrEqual(at, plain.count - usageHeight + spacing, "\(name): above the usage breakdown")
            if state.recommendation != nil {
                let noRec = try rows(claude(bare, line: nil), vm: vm)
                let recStart = firstDifference(noRec, plain)
                let recHeight = plain.count - noRec.count
                XCTAssertGreaterThan(recHeight, 100)
                XCTAssertGreaterThanOrEqual(at, recStart + recHeight - spacing, "below the whole recommendation")
            } else {
                let rec = try rows(claude(full, line: nil), vm: vm)
                XCTAssertLessThanOrEqual(abs(at - firstDifference(plain, rec)), spacing,
                                         "where a recommendation would start")
            }
        }
    }

    /// Codex's tab puts it in the same place: one band, above the usage breakdown.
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
        let state = CodexDisplayState(dot: base.dot, phase: .content, header: base.header,
                                      windowGrain: base.windowGrain, otherLimits: base.otherLimits,
                                      localActivity: Stub.local(tool: .codex, tokens: "1.2M", sessions: "4 threads"))
        let codexLine = PlanCheckPopoverLine(tool: .codex, account: codexKey, text: "Your weekly limit keeps running out ›",
                                             spoken: "Your weekly limit keeps running out")
        let plain = try rows(CodexPopoverContent(state: state), vm: vm)
        let lined = try rows(CodexPopoverContent(state: state, planCheckLine: codexLine), vm: vm)
        let noUsage = try rows(CodexPopoverContent(state: CodexDisplayState(
            dot: base.dot, phase: .content, header: base.header, windowGrain: base.windowGrain,
            otherLimits: base.otherLimits)), vm: vm)
        let at = try XCTUnwrap(insertion(plain, lined))
        XCTAssertLessThanOrEqual(at, noUsage.count + 24, "above the usage breakdown")
    }

    /// Not while loading, idle or setting up: the drawing is the same with the line given.
    /// Not for another account, nor under a forced menu-bar fixture.
    func testWhenItIsNotDrawn() throws {
        let vm = AppViewModel()
        for phase in [PopoverPhase.loading, .idle, .firstRun] {
            let state = ClaudeDisplayState(dot: .grey, phase: phase)
            XCTAssertEqual(try rows(claude(state, line: nil), vm: vm), try rows(claude(state, line: line), vm: vm),
                           "\(phase)")
        }

        var model = self.model()
        XCTAssertEqual(model.planCheckLine(.claude), line)
        XCTAssertNil(model.planCheckLine(.codex), "a line for one tool only")
        model.resetAccountDisplay(tool: .claude, account: AccountKey(rawValue: "claude:synthetic-other"))
        XCTAssertNil(model.planCheckLine(.claude), "read for the account before")

        model = self.model()
        model.forcedFixtures = [.claude: try XCTUnwrap(LongLimitFixture.forced("claude-limit-nearly-spent")[.claude])]
        XCTAssertNil(model.planCheckLine(.claude), "a forced menu-bar fixture")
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
                extraUsage: .disabled, planType: "Pro")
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
}
