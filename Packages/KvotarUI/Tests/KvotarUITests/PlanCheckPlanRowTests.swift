import XCTest
import SwiftUI
import AppKit
import KvotarCore
@testable import KvotarUI

/// Rulings 32 and 37: the popover's plan row is one button below the limits, the advice first. Its
/// words come from one display model (`PlanCheckDisplay.popoverRow`); the drawn row is one button,
/// one hover highlight and one focus ring, opened by a click anywhere on it, Return or Space.
@MainActor
final class PlanCheckPlanRowTests: XCTestCase {

    private let account = AccountKey(rawValue: "claude:synthetic-row")

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    // MARK: The display model

    private func panel(_ fixture: String, _ choices: [PlanCheckChoice] = []) throws -> PlanCheckPanel {
        let table = try PlanCheckTestTable.load()
        return try XCTUnwrap(PlanCheckFixtures.fixture(fixture, table: table, choices: choices), fixture).panel
    }

    private func line(_ fixture: String, _ choices: [PlanCheckChoice] = []) throws -> PlanCheckPopoverLine? {
        let p = try panel(fixture, choices)
        return p.line.map {
            PlanCheckPopoverLine(tool: .claude, account: account, text: $0.text, spoken: $0.spoken, icon: $0.icon,
                                 reason: p.popoverReason)
        }
    }

    private func row(_ line: PlanCheckPopoverLine?, plan: String? = "Max") -> PlanCheckPopoverRow {
        PlanCheckDisplay.popoverRow(.claude, plan: plan, line: line)
    }

    /// With advice: the advice is the title, `Plan Check ›` the destination, one button named
    /// `Open Plan Check` whose value is the advice and the plan, and the plan as the quota title's
    /// badge (ruling 37). No icon but the warning triangle during a block (ruling 34). Keep, Keep
    /// for now and a block have no reason line.
    func testWithAdvice() throws {
        let cases: [(String, [PlanCheckChoice], String, PlanCheckPopoverRow.Icon?)] = [
            ("fits", [], "Keep Plus", nil),
            ("max", [], "Keep Max for now", nil),
            // During a block the row says what to do about it, as before.
            ("blocked-now", [], "Review access options", .blocked),
        ]
        for (fixture, choices, title, icon) in cases {
            let r = row(try XCTUnwrap(try line(fixture, choices), fixture))
            XCTAssertEqual(r, PlanCheckPopoverRow(
                title: title, reason: nil, badge: "Max", icon: icon, destination: "Plan Check ›",
                accessibilityLabel: "Open Plan Check", accessibilityValue: "\(title), Claude · Max",
                help: PlanCheckDisplay.windowHelp, tooltip: PlanCheckDisplay.windowHelp, hasAdvice: true), fixture)
        }
    }

    /// Under a `Consider …` heading one reason line: the first reason line the tab shows under its
    /// heading, word for word. The spoken value is the advice, the reason in full and the plan;
    /// the tooltip has the reason in full too.
    func testTheReasonUnderConsider() throws {
        let cases: [(String, [PlanCheckChoice], String)] = [
            ("max", [.answer(.often)], "Consider upgrading"),
            ("compare-max", [.answer(.never)], "Consider downgrading"),
            ("credits-spend", [.answer(.once)], "Consider buying extra credits"),
            ("company-paid", [.answer(.often)], "Consider asking for a higher limit"),
        ]
        for (fixture, choices, title) in cases {
            let p = try panel(fixture, choices)
            let tab = p.reasonLines(showFinding: !(p.blockBox != nil || p.recommendation.urgent))
            let reason = try XCTUnwrap(tab.first, fixture)
            XCTAssertEqual(p.popoverReason, reason, fixture)
            let r = row(try XCTUnwrap(try line(fixture, choices), fixture))
            XCTAssertEqual(r.title, title, fixture)
            XCTAssertEqual(r.reason, reason, fixture)
            XCTAssertEqual(r.badge, "Max", fixture)
            XCTAssertNil(r.icon, fixture)
            XCTAssertTrue(r.hasAdvice, fixture)
            XCTAssertEqual(r.accessibilityValue, "\(title), \(reason.dropLast(reason.hasSuffix(".") ? 1 : 0)), Claude · Max",
                           fixture)
            XCTAssertEqual(r.tooltip, "\(reason)\n\(PlanCheckDisplay.windowHelp)", fixture)
            XCTAssertEqual(r.help, PlanCheckDisplay.windowHelp, fixture)
        }
        // Keep, Keep for now and a block: none.
        for (fixture, choices) in [("fits", []), ("max", []), ("blocked-now", []),
                                   ("weekly-company-blocked", [PlanCheckChoice.answer(.often)])] {
            XCTAssertNil(try panel(fixture, choices).popoverReason, fixture)
        }
    }

    /// Both company headings. The larger seat is asked for only where the weekly limit closed
    /// access, so its fixture is blocked and its row says `Review access options`; the heading's
    /// own row is built from the heading.
    func testTheCompanyHeadings() throws {
        let blocked = try XCTUnwrap(try line("weekly-company-blocked", [.answer(.often)]))
        XCTAssertEqual(row(blocked).title, "Review access options")
        for (heading, words) in [(PlanCheckResult.Recommendation.Heading.askLargerSeat, "Consider asking for a larger seat"),
                                 (.askHigherLimit, "Consider asking for a higher limit")] {
            let text = PlanCheckDisplay.recommendationHeading(heading, plan: "Team")
            XCTAssertEqual(text, words)
            let r = PlanCheckDisplay.popoverRow(.claude, plan: "Team", line: .init(
                tool: .claude, account: account, text: text, spoken: text))
            XCTAssertEqual(r.title, words)
            XCTAssertEqual(r.badge, "Team")
            XCTAssertNil(r.reason)
            XCTAssertNil(r.icon)
            XCTAssertEqual(r.accessibilityValue, "\(words), Claude · Team")
        }
        // Advice without a plan name: no badge, and the value still names the tool.
        let noPlan = PlanCheckDisplay.popoverRow(.codex, plan: nil, line: .init(
            tool: .codex, account: account, text: "Keep your plan", spoken: "Keep your plan"))
        XCTAssertNil(noPlan.badge)
        XCTAssertEqual(noPlan.accessibilityValue, "Keep your plan, Codex")
    }

    /// Without advice, the plan alone on one line, still the button, and no badge: the first 24
    /// hours, expired, or no plan check at all. A `Not now` an older build stored is no such case:
    /// the row carries the recommendation.
    func testWithoutAdvice() throws {
        XCTAssertEqual(try line("old-not-now")?.text, "Keep Plus for now", "an old Not now")
        XCTAssertNil(try panel("old-not-now").popoverReason, "Keep: no reason line")
        // An account first read 12 hours ago.
        typealias F = PlanCheckFixtures
        let table = try PlanCheckTestTable.load()
        let recent = F.Recorder(tool: .claude, account: F.claudeKey)
        recent.history(from: F.end - 12 * F.hour, plan: "pro")
        let result = recent.evaluate(table: table)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, identified: true, planBadge: nil,
                                                                  table: table, now: F.base + F.end))
        XCTAssertNil(panel.line, "the first 24 hours")
        let expired = try XCTUnwrap(PlanCheckPreviews.state("kept-and-expired", table: PlanCheckTestTable.load()))
        XCTAssertTrue(expired.viewModel.lines.isEmpty, "expired")
        let plain = PlanCheckPopoverRow(
            title: "Claude · Max", reason: nil, badge: nil, icon: nil, destination: "Plan Check ›",
            accessibilityLabel: "Open Plan Check", accessibilityValue: "Claude · Max", help: PlanCheckDisplay.windowHelp,
            tooltip: PlanCheckDisplay.windowHelp, hasAdvice: false)
        XCTAssertEqual(row(nil), plain)
        XCTAssertEqual(PlanCheckDisplay.popoverRow(.codex, plan: nil, line: nil).title, "Codex")
        XCTAssertEqual(PlanCheckDisplay.popoverRow(.codex, plan: nil, line: nil).accessibilityValue, "Codex")
    }

    // MARK: The drawn row

    private func state() -> ClaudeDisplayState {
        let now = Date(timeIntervalSince1970: 1_789_000_000)
        let snapshot = QuotaSnapshot(
            tool: .claude, primaryUsedPct: 45, primaryResetsAt: now.addingTimeInterval(2 * 3600),
            primaryWindowSeconds: 18_000, secondaryUsedPct: 20, secondaryResetsAt: now.addingTimeInterval(5 * 86_400),
            rateLimitReached: false, extraUsage: .disabled, source: .oauth, planType: "max")
        let forecast = Forecast(tool: .claude, tier: .fullRunway, runwayMinutes: 400,
                                burnRatePerMin: 0.04, isEstimate: false, pollCount: 10)
        let base = DisplayFormatter.claude(state: .healthy, snapshot: snapshot, forecast: forecast,
                                           pollAsOf: now.addingTimeInterval(-35), now: now)
        return ClaudeDisplayState(dot: base.dot, phase: .content, header: base.header, otherLimits: base.otherLimits,
                                  localActivity: Stub.local(tool: .claude, tokens: "1.2M", sessions: "3 sessions"))
    }

    private func advice(_ text: String, icon: PlanCheckPopoverRow.Icon? = nil, reason: String? = nil) -> PlanCheckPopoverLine {
        .init(tool: .claude, account: account, text: text, spoken: text, icon: icon, reason: reason)
    }

    private let reason = "Your weekly limit ran out in 2 of the last 4 weeks."

    /// The row alone, as the popover draws it, at the popover's width and its own height.
    private func rowHeight(_ line: PlanCheckPopoverLine?, plan: String? = "Max",
                           size: DynamicTypeSize = .large) -> CGFloat {
        let row = PlanCheckEntryRow(row: PlanCheckDisplay.popoverRow(.claude, plan: plan, line: line), onOpen: {})
            .environment(\.dynamicTypeSize, size)
            .frame(width: PopoverView.width)
        return NSHostingView(rootView: row).fittingSize.height
    }

    /// Ruling 37: the quiet row is one line (the old row's 33 pt at most at its first place's
    /// padding); the card with Keep is one line too, a little taller for its padding; under
    /// `Consider …` the reason is a line of its own. A long reason is one line, cut at its end.
    func testHeights() {
        let quiet = rowHeight(nil)
        let keep = rowHeight(advice("Keep Max for now"))
        let consider = rowHeight(advice("Consider upgrading", reason: reason))
        XCTAssertLessThanOrEqual(quiet, 33)
        XCTAssertLessThanOrEqual(keep, 44)
        XCTAssertGreaterThan(keep, quiet, "the card's padding")
        XCTAssertGreaterThan(consider - keep, 10, "the reason is a line of its own")
        XCTAssertLessThanOrEqual(consider, 60)
        let long = advice("Consider upgrading", reason: String(repeating: reason + " ", count: 4))
        XCTAssertEqual(rowHeight(long), consider, accuracy: 0.5, "one line, cut at its end")
    }

    /// The longest heading (a company's), with a long plan name, keeps the card at one line; words
    /// that need more than the width wrap and nothing is cut. The popover's fonts are fixed point
    /// sizes, so a larger text setting draws the same row.
    func testALongHeading() {
        let long = advice("Consider asking for a larger seat")
        let keep = rowHeight(advice("Keep Max"))
        for size in [DynamicTypeSize.large, .xxxLarge, .accessibility3] {
            XCTAssertEqual(rowHeight(long, plan: "Business Premium", size: size), keep, accuracy: 0.5, "\(size)")
        }
        let longer = advice("Consider asking for a larger seat, or for a higher limit on this seat")
        XCTAssertGreaterThan(rowHeight(longer), rowHeight(long))
    }

    /// The text of a row drawn alone in light or dark mode: for each band of its height (top
    /// half, bottom half) the leftmost column of text in points, and the most saturated text
    /// pixel left of `Plan Check ›`. Text is told from the card's fill and border by its contrast.
    private func ink(_ line: PlanCheckPopoverLine?, dark: Bool) throws -> (left: [CGFloat], saturation: [CGFloat]) {
        let row = PlanCheckEntryRow(row: PlanCheckDisplay.popoverRow(.claude, plan: "Max", line: line), onOpen: {})
        let hosting = NSHostingView(rootView: row.frame(width: PopoverView.width))
        hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        hosting.frame = NSRect(x: 0, y: 0, width: PopoverView.width, height: hosting.fittingSize.height)
        hosting.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / hosting.bounds.width
        let bands = [0..<rep.pixelsHigh / 2, rep.pixelsHigh / 2..<rep.pixelsHigh]
        var left: [CGFloat] = [], saturation: [CGFloat] = []
        for band in bands {
            var first = rep.pixelsWide, most: CGFloat = 0
            for y in band {
                for x in 0..<Int(CGFloat(rep.pixelsWide) * 0.6) {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.6 else { continue }
                    let high = max(c.redComponent, c.greenComponent, c.blueComponent)
                    let low = min(c.redComponent, c.greenComponent, c.blueComponent)
                    // Light: text is dark on a near-white card; dark: text is light on a dark one.
                    guard dark ? high > 0.5 : low < 0.55 else { continue }
                    first = min(first, x)
                    most = max(most, high - low)
                }
            }
            left.append(CGFloat(first) / scale)
            saturation.append(most)
        }
        return (left, saturation)
    }

    /// Rulings 34 and 37: every advice title in the primary text colour (no green, no amber), both
    /// lines of the card at one left edge, the card's text a little in from the quiet row's;
    /// light and dark. During a block the red triangle leads the title at that edge.
    func testOneColourAtTheLeftMargin() throws {
        for dark in [false, true] {
            let quiet = try ink(nil, dark: dark).left[0]
            let edge = quiet + PlanCheckEntryRow.cardReach
            for (title, reason) in [("Keep Max", nil), ("Keep Max for now", nil), ("Consider upgrading", reason),
                                    ("Consider downgrading", "Your busiest week used 14% of the weekly limit."),
                                    ("Consider buying extra credits", reason), ("Consider asking for a larger seat", nil)] {
                let drawn = try ink(advice(title, reason: reason), dark: dark)
                XCTAssertLessThan(drawn.saturation[0], 0.1, "\(title): a neutral title, dark \(dark)")
                XCTAssertEqual(drawn.left[0], edge, accuracy: 2, "\(title): the title at the card's edge, dark \(dark)")
                if reason != nil {
                    XCTAssertEqual(drawn.left[1], edge, accuracy: 2, "\(title): the reason under it, dark \(dark)")
                    XCTAssertLessThan(drawn.saturation[1], 0.1, "\(title): a neutral reason, dark \(dark)")
                }
            }
            let blocked = try ink(advice("Review access options", icon: .blocked), dark: dark)
            XCTAssertGreaterThan(blocked.saturation[0], 0.4, "the red triangle, dark \(dark)")
            // The triangle's slanted side, blended into the fill, reads as text a few points in.
            XCTAssertEqual(blocked.left[0], edge, accuracy: 4, "the triangle at the card's edge, dark \(dark)")
        }
    }

    private struct Shown {
        let window: NSWindow
        let hosting: NSView
        var height: CGFloat { hosting.frame.height }
    }

    private func show<V: View>(_ view: V, titled: Bool = false) -> Shown {
        let hosting = NSHostingView(rootView: AnyView(view.frame(width: PopoverView.width)
            .fixedSize(horizontal: false, vertical: true)))
        hosting.frame = NSRect(x: 0, y: 0, width: PopoverView.width, height: max(1, hosting.fittingSize.height))
        let window = NSWindow(contentRect: hosting.frame.offsetBy(dx: -20_000, dy: -20_000),
                              styleMask: titled ? [.titled] : [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        _ = NSApplication.shared
        window.orderFrontRegardless()
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        return Shown(window: window, hosting: hosting)
    }

    private func click(_ shown: Shown, x: CGFloat, top: CGFloat) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: shown.height - top), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: shown.window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            shown.window.sendEvent(event)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }

    /// A click anywhere on the row opens Plan Check once: on the advice, on the plan under it, in
    /// the gap between them and the label, and on `Plan Check ›`; with advice and without.
    func testAClickAnywhereOpens() throws {
        for line in [advice("Keep Max for now"), nil] {
            var opened = 0
            let row = PlanCheckEntryRow(row: PlanCheckDisplay.popoverRow(.claude, plan: "Max", line: line),
                                        onOpen: { opened += 1 })
            let shown = show(row)
            defer { shown.window.orderOut(nil); shown.window.contentView = nil }
            // Inside the row's highlight: a few points in from its edges.
            let tops = line == nil ? [shown.height / 2] : [14, shown.height / 2, shown.height - 12]
            var clicks = 0
            for top in tops {
                for x in [CGFloat(20), 120, 220, PopoverView.width - 40] {
                    try click(shown, x: x, top: top)
                    clicks += 1
                    XCTAssertEqual(opened, clicks, "x \(x), top \(top), advice: \(line != nil)")
                }
            }
        }
    }

    /// The row takes keyboard focus by Tab and opens on Return and on Space.
    func testTheKeyboard() throws {
        for key in [(code: UInt16(36), chars: "\r"), (code: UInt16(49), chars: " ")] {
            var opened = 0
            let row = PlanCheckEntryRow(row: PlanCheckDisplay.popoverRow(.claude, plan: "Max", line: advice("Keep Max")),
                                        onOpen: { opened += 1 })
            let shown = show(row, titled: true)
            defer { shown.window.orderOut(nil); shown.window.contentView = nil }
            shown.window.makeKey()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            try TestEvents.tab(shown.window)
            XCTAssertEqual(opened, 0, "Tab only moves focus")
            try TestEvents.press(key.code, key.chars, in: shown.window)
            XCTAssertEqual(opened, 1, "key \(key.code)")
        }
    }

    /// The row never takes focus by itself: not when its window opens, not after a click on it.
    /// Space then opens nothing; Tab still reaches it.
    func testTheRowNeverTakesFocusByItself() throws {
        var opened = 0
        let row = PlanCheckEntryRow(row: PlanCheckDisplay.popoverRow(.claude, plan: "Max", line: advice("Keep Max")),
                                    onOpen: { opened += 1 })
        try TestEvents.opening()
        let shown = show(row, titled: true)
        defer { shown.window.orderOut(nil); shown.window.contentView = nil }
        shown.window.makeKey()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(shown.window.firstResponder === shown.window, "nothing focused on open")
        try TestEvents.space(shown.window)
        XCTAssertEqual(opened, 0, "no focus on open")
        try TestEvents.click(NSPoint(x: 40, y: shown.height / 2), in: shown.window)
        XCTAssertEqual(opened, 1, "the click opens")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        try TestEvents.space(shown.window)
        XCTAssertEqual(opened, 1, "no focus after the click")
        try TestEvents.tab(shown.window)
        try TestEvents.space(shown.window)
        XCTAssertEqual(opened, 2, "Tab reaches it")
    }

    /// The row drawn as it is now.
    private func drawn(_ shown: Shown) throws -> Data {
        shown.hosting.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(shown.hosting.bitmapImageRepForCachingDisplay(in: shown.hosting.bounds))
        shown.hosting.cacheDisplay(in: shown.hosting.bounds, to: rep)
        return try XCTUnwrap(rep.tiffRepresentation)
    }

    /// The ring is drawn only for focus from the keyboard: the row opens and stays after a click
    /// as it is drawn at rest, and Tab draws the ring; it goes when the window stops being key.
    func testTheRingOnlyForTheKeyboard() throws {
        var opened = 0
        let row = PlanCheckEntryRow(row: PlanCheckDisplay.popoverRow(.claude, plan: "Max", line: advice("Keep Max")),
                                    onOpen: { opened += 1 })
        try TestEvents.opening()
        let shown = show(row, titled: true)
        defer { shown.window.orderOut(nil); shown.window.contentView = nil }
        let rest = try drawn(shown)
        shown.window.makeKey()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(try drawn(shown), rest, "no ring on open")
        try TestEvents.click(NSPoint(x: 40, y: shown.height / 2), in: shown.window)
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(try drawn(shown), rest, "no ring after a click")
        try TestEvents.tab(shown.window)
        XCTAssertNotEqual(try drawn(shown), rest, "the ring after Tab")
    }

    /// In the popover: nothing has focus when it opens, nor after a tool-tab switch and back, as
    /// before the row was focusable; Tab still reaches the row, and Return opens that tool's tab.
    func testThePopoverOpensWithNothingFocused() throws {
        let vm = AppViewModel()
        vm.forcedFixtures = [:]
        vm.setAccount(tool: .claude, account: account)
        vm.setAccount(tool: .codex, account: AccountKey(rawValue: "codex:synthetic-row"))
        vm.claudeState = state()
        vm.codexState = CodexDisplayState(dot: vm.claudeState.dot, phase: .content, header: vm.claudeState.header)
        vm.activeTab = .claude
        var plan: [Tool?] = []
        vm.onOpenPlanCheck = { plan.append($0) }
        try TestEvents.opening()
        let hosting = NSHostingView(rootView: PopoverView().environmentObject(vm))
        hosting.frame = NSRect(x: 0, y: 0, width: PopoverView.width, height: 700)
        let window = NSWindow(contentRect: hosting.frame.offsetBy(dx: -20_000, dy: -20_000),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        _ = NSApplication.shared
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        window.makeKey()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertTrue(window.firstResponder === window, "nothing focused on open")
        try TestEvents.space(window)
        XCTAssertEqual(plan, [], "on open")
        vm.activeTab = .codex
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        vm.activeTab = .claude
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(window.firstResponder === window, "nothing focused after a tab switch")
        try TestEvents.space(window)
        XCTAssertEqual(plan, [], "after a tab switch")
        try TestEvents.tab(window)
        try TestEvents.returnKey(window)
        XCTAssertEqual(plan, [.claude], "Tab reaches the row")
    }
}
