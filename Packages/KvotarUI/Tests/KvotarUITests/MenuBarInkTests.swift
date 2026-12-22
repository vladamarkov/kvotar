import XCTest
import SwiftUI
import AppKit
import Combine
import KvotarCore
@testable import KvotarUI

/// The menu bar says "all fine" in plain ink, and each empty state has one mark that means one
/// thing in Text, Pace Bars and Pace Rings: `—` no window open, `––` no reading, `…` loading.
/// Colour is left for amber and red. The popover keeps green.
///
/// Every row here goes through the formatter, most through the classifier too, so a test cannot
/// pass on a hand-written dash the formatter would never draw.
@MainActor
final class MenuBarInkTests: XCTestCase {

    private let now = LongLimitFixture.now
    private let day: TimeInterval = 86_400

    private var calmForecast: Forecast {
        Forecast(tool: .claude, tier: .fullRunway, runwayMinutes: 420, burnRatePerMin: 0.2,
                 isEstimate: false, pollCount: 10)
    }

    private func classified(_ snapshot: QuotaSnapshot, at time: Date? = nil) -> AppState {
        StateEngine.classify(
            StateInputs(tool: snapshot.tool, snapshot: snapshot, health: .healthy,
                        forecast: calmForecast, trigger: .poll, now: time ?? now),
            isStale: false)
    }

    private func live(_ snapshot: QuotaSnapshot) -> (state: AppState, menu: ToolMenuBarDisplay) {
        let state = classified(snapshot)
        return (state, DisplayFormatter.toolMenuBar(tool: snapshot.tool, state: state,
                                                    snapshot: snapshot, forecast: calmForecast,
                                                    now: now))
    }

    private func claude(primaryUsed: Double?, primaryReset: Date?, weeklyUsed: Double? = 20,
                        weeklyReset: Date? = nil, reached: Bool = false,
                        primarySeconds: Int? = 18_000) -> QuotaSnapshot {
        QuotaSnapshot(tool: .claude, primaryUsedPct: primaryUsed, primaryResetsAt: primaryReset,
                      primaryWindowSeconds: primarySeconds, secondaryUsedPct: weeklyUsed,
                      secondaryResetsAt: weeklyUsed == nil
                        ? nil : (weeklyReset ?? now.addingTimeInterval(4 * day)),
                      rateLimitReached: reached, extraUsage: .disabled, source: .oauth,
                      email: "owner@example.com", planType: "max")
    }

    /// A Claude five-hour window that has not started: 0 %, no reset, width known.
    private func notStarted(weeklyUsed: Double = 20, weeklyReset: Date? = nil) -> QuotaSnapshot {
        claude(primaryUsed: 0, primaryReset: nil, weeklyUsed: weeklyUsed, weeklyReset: weeklyReset)
    }

    private func codex(primaryUsed: Double? = nil, primaryReset: Date? = nil,
                       spendControl: Bool? = nil, monthly: MonthlyLimit? = nil,
                       reached: Bool = false) -> QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: primaryUsed, primaryResetsAt: primaryReset,
                      primaryWindowSeconds: primaryUsed == nil ? nil : 18_000,
                      secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: reached,
                      spendControlReached: spendControl, monthlyLimit: monthly,
                      source: .appServerRPC, planType: "plus")
    }

    private func monthly(used: Double, resetsIn days: Double) -> MonthlyLimit {
        MonthlyLimit(limitAmount: 5000, usedAmount: used,
                     remainingPercent: Int(((5000 - used) / 50).rounded()),
                     resetsAt: now.addingTimeInterval(days * day),
                     source: "group_based_spend_controls")
    }

    /// The engine's verdict on `snapshot`, live or stale, with `surfaces` active Codex buckets.
    private func classified(_ snapshot: QuotaSnapshot, stale: Bool, surfaces: Int = 0) -> AppState {
        StateEngine.classify(
            StateInputs(tool: snapshot.tool, snapshot: snapshot, health: .healthy,
                        forecast: calmForecast, trigger: .poll, now: now,
                        activeSurfaceBucketCount: surfaces),
            isStale: stale)
    }

    /// The row's spoken label as the bar builds it in `style`.
    private func label(_ m: ToolMenuBarDisplay, style: MenuBarStyle) -> String? {
        DisplayFormatter.menuBarRender(mode: .bothStacked, style: style,
                                       claude: m.prefix == "CL" ? m : nil,
                                       codex: m.prefix == "CX" ? m : nil)
            .lines.first?.accessibilityLabel
    }

    /// Local activity with the named surfaces' newest token events at `at`.
    private func surfaces(_ labels: [String], at date: Date) -> LocalAttribution {
        LocalAttribution(project: "/p", model: nil, surfaceBucket: nil, subagentCount: 0,
                         cacheHitRatio: nil,
                         estValue: EstimatedValueEngine.WindowValue(weekly: 0, thirtyDay: 0),
                         surfaceShares: labels.map {
                             SurfaceShare(label: $0, fraction: 1 / Double(labels.count),
                                          lastEventAt: date)
                         },
                         tokensPerMinute: nil, lastActivityAt: date)
    }

    private func activity(at date: Date) -> LocalAttribution {
        LocalAttribution(project: "/p", model: nil, surfaceBucket: nil, subagentCount: 0,
                         cacheHitRatio: nil,
                         estValue: EstimatedValueEngine.WindowValue(weekly: 0, thirtyDay: 0),
                         surfaceShares: [], tokensPerMinute: nil, lastActivityAt: date)
    }

    // MARK: B1 — colour mapping

    func testHealthyAndNoWindowDrawInTheMenuBarsInkAndThePopoverKeepsItsColours() {
        XCTAssertEqual(Theme.menuBarStatus(.green), Color.primary)
        XCTAssertEqual(Theme.menuBarStatus(.neutral), Color.primary)
        XCTAssertEqual(Theme.menuBarStatus(.amber), Color(nsColor: .systemOrange))
        XCTAssertEqual(Theme.menuBarStatus(.red), Color(nsColor: .systemRed))
        XCTAssertEqual(Theme.menuBarStatus(.grey), Color(nsColor: .secondaryLabelColor))
        // The popover and the semantic dot are untouched.
        XCTAssertEqual(Theme.status(.green), Theme.green)
        XCTAssertEqual(Theme.status(.neutral), Theme.blue)
        XCTAssertEqual(StatusDot.green.color, Theme.green)
        XCTAssertEqual(DisplayFormatter.dot(for: .healthy), .green)
        XCTAssertEqual(DisplayFormatter.dot(for: .nullWindow), .neutral)
    }

    // MARK: B2 — the ring

    /// The dot as the Text row draws it, sampled at its centre and on its edge, on a plain
    /// background of the appearance.
    private func sample(_ dot: StatusDot, diameter: CGFloat, dark: Bool)
        throws -> (centre: NSColor, edge: NSColor, background: NSColor) {
        let box: CGFloat = 16
        let view = MenuBarDot(dot: dot, diameter: diameter)
            .frame(width: box, height: box)
            .background(dark ? Color.black : Color.white)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: box, height: box)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / box
        func at(_ x: CGFloat, _ y: CGFloat) throws -> NSColor {
            try XCTUnwrap(rep.colorAt(x: Int(x * scale), y: Int(y * scale))?
                .usingColorSpace(.sRGB))
        }
        let left = (box - diameter) / 2
        return (try at(box / 2, box / 2), try at(left + 0.5, box / 2), try at(1, 1))
    }

    private func brightness(_ c: NSColor) -> CGFloat {
        (c.redComponent + c.greenComponent + c.blueComponent) / 3
    }

    func testGreyIsAnOpenRingAndHealthyIsFilledWithTheRowsInk() throws {
        for dark in [false, true] {
            for diameter in [CGFloat(5), 6] {
                let ring = try sample(.grey, diameter: diameter, dark: dark)
                XCTAssertEqual(brightness(ring.centre), brightness(ring.background), accuracy: 0.05,
                               "dark \(dark) \(diameter): the ring's centre is open")
                XCTAssertGreaterThan(abs(brightness(ring.edge) - brightness(ring.background)), 0.15,
                                     "dark \(dark) \(diameter): the ring is drawn")
                let healthy = try sample(.green, diameter: diameter, dark: dark)
                XCTAssertEqual(brightness(healthy.centre), dark ? 1 : 0, accuracy: 0.3,
                               "dark \(dark) \(diameter): filled with the ink")
                XCTAssertLessThan(abs(healthy.centre.redComponent - healthy.centre.greenComponent),
                                  0.1, "ink, not green")
                let noWindow = try sample(.neutral, diameter: diameter, dark: dark)
                XCTAssertEqual(brightness(noWindow.centre), dark ? 1 : 0, accuracy: 0.3,
                               "dark \(dark) \(diameter): no window is solid ink, not blue")
                let red = try sample(.red, diameter: diameter, dark: dark)
                XCTAssertGreaterThan(red.centre.redComponent, red.centre.greenComponent + 0.3,
                                     "dark \(dark) \(diameter): red stays filled red")
            }
        }
    }

    // MARK: B4–B5 — which placeholder, which dot

    func testALiveNullWindowIsNoWindowInInkWithNoSlot() {
        let (state, m) = live(claude(primaryUsed: nil, primaryReset: nil))
        XCTAssertEqual(state, .nullWindow)
        XCTAssertEqual(m.fullString, "CL —")
        XCTAssertEqual(m.kind, .noWindow)
        XCTAssertEqual(m.dot, .neutral)
        XCTAssertNil(m.timeSlot)
    }

    func testIdleIsNoReadingWithTheRing() {
        let m = DisplayFormatter.toolMenuBar(tool: .claude, state: .idleFallback, snapshot: nil,
                                             forecast: nil, now: now)
        XCTAssertEqual(m.fullString, "CL ––")
        XCTAssertEqual(m.kind, .noReading)
        XCTAssertEqual(m.dot, .grey)
        XCTAssertNil(m.timeSlot)
    }

    func testAWithdrawnNotStartedReadingIsNoReadingNeverHealthy() {
        let raw = notStarted()
        let state = classified(raw)
        let m = DisplayFormatter.toolMenuBar(tool: .claude, state: state,
                                             snapshot: raw.withdrawingPrimaryWindow(),
                                             forecast: calmForecast, windowWithdrawn: true,
                                             now: now)
        XCTAssertEqual(m.fullString, "CL ––")
        XCTAssertEqual(m.kind, .noReading)
        XCTAssertEqual(m.dot, .grey, "never the healthy dot")
        XCTAssertNil(m.timeSlot)
    }

    func testAStaleReadingWhoseWindowEndedIsNoReading() {
        let m = DisplayFormatter.staleMenuBar(
            tool: .claude, state: .healthy,
            snapshot: claude(primaryUsed: 38, primaryReset: now.addingTimeInterval(-120)),
            now: now)
        XCTAssertEqual(m.fullString, "CL ––")
        XCTAssertEqual(m.kind, .noReading)
        XCTAssertEqual(m.dot, .grey)
    }

    func testLoadingIsTheEllipsisWithTheRing() {
        let m = DisplayFormatter.loadingMenuBar(.codex)
        XCTAssertEqual(m.fullString, "CX …")
        XCTAssertEqual(m.kind, .loading)
        XCTAssertEqual(m.dot, .grey)
        XCTAssertNil(m.timeSlot)
    }

    /// Values, held shapes, blocks and stale percentages come before any placeholder.
    func testValuesAndHeldShapesAreUnchanged() {
        // A real not-started window: `100%`, no reset, the healthy dot.
        let notStartedRow = live(notStarted()).menu
        XCTAssertEqual(notStartedRow.fullString, "CL 100%")
        XCTAssertEqual(notStartedRow.kind, .value)
        XCTAssertEqual(notStartedRow.dot, .green)
        // A live monthly balance with its day slot.
        let monthlyRow = DisplayFormatter.toolMenuBar(
            tool: .codex, state: .nullWindow,
            snapshot: codex(monthly: monthly(used: 2000, resetsIn: 10)), forecast: nil, now: now)
        XCTAssertEqual(monthlyRow.kind, .value)
        XCTAssertEqual(monthlyRow.percentText, "60%")
        XCTAssertEqual(monthlyRow.timeSlot, "↻10d")
        // A held weekly block over no five-hour reading, live and stale.
        let blocked = claude(primaryUsed: nil, primaryReset: nil, weeklyUsed: 100,
                             weeklyReset: now.addingTimeInterval(3 * day), reached: true)
        let liveBlock = DisplayFormatter.toolMenuBar(tool: .claude, state: .overQuota,
                                                     snapshot: blocked, forecast: nil, now: now)
        XCTAssertEqual(liveBlock.fullString, "CL ⚠wk 0% ↻3d")
        XCTAssertEqual(liveBlock.dot, .red)
        XCTAssertEqual(liveBlock.kind, .value)
        let staleBlock = DisplayFormatter.staleMenuBar(tool: .claude, state: .overQuota,
                                                       snapshot: blocked, now: now)
        XCTAssertEqual(staleBlock.fullString, "CL ⚠wk 0%")
        XCTAssertEqual(staleBlock.dot, .red, "a confirmed block stays red while stale")
        XCTAssertEqual(staleBlock.gauge?.frame, .blocked)
        // A stale percentage: grey ring, no slot.
        let stalePercent = DisplayFormatter.staleMenuBar(
            tool: .claude, state: .healthy,
            snapshot: claude(primaryUsed: 38, primaryReset: now.addingTimeInterval(3600)), now: now)
        XCTAssertEqual(stalePercent.fullString, "CL 62%")
        XCTAssertEqual(stalePercent.dot, .grey)
        XCTAssertEqual(stalePercent.kind, .value)
    }

    // MARK: A2 — a block expires with its window

    /// A spent primary beside a healthy monthly pool: once the primary passes its reset the
    /// monthly balance is what remains, grey with its `↻Nd` — not red, not a blocked gauge.
    func testASurvivingMonthlyBalanceUnderAnExpiredSpentPrimaryIsGrey() throws {
        let s = codex(primaryUsed: 100, primaryReset: now.addingTimeInterval(-120),
                      monthly: monthly(used: 2000, resetsIn: 10), reached: true)
        let m = DisplayFormatter.staleMenuBar(tool: .codex, state: .overQuota, snapshot: s,
                                              now: now)
        XCTAssertEqual(m.fullString, "CX 60% ↻10d")
        XCTAssertEqual(m.dot, .grey)
        let gauge = try XCTUnwrap(m.gauge)
        XCTAssertNotEqual(gauge.frame, .blocked)
        XCTAssertEqual(gauge.tone, .stale)
    }

    /// The reverse: a spent weekly expires above a usable primary. The block is gone with it.
    func testASpentWeeklyThatExpiresAboveAUsablePrimaryIsGrey() throws {
        // The weekly alone is spent: the provider's flag would anchor on the five-hour window.
        let s = claude(primaryUsed: 40, primaryReset: now.addingTimeInterval(2 * 3600),
                       weeklyUsed: 100, weeklyReset: now.addingTimeInterval(-120))
        let m = DisplayFormatter.staleMenuBar(tool: .claude, state: .overQuota, snapshot: s,
                                              now: now)
        XCTAssertEqual(m.fullString, "CL 60%")
        XCTAssertEqual(m.dot, .grey)
        XCTAssertEqual(m.percentTone, .plain)
        XCTAssertNotEqual(try XCTUnwrap(m.gauge).frame, .blocked)
    }

    /// A monthly-only plan whose spent month rolled over unseen: nothing usable is left.
    func testAMonthlyOnlyRolloverIsNoReading() {
        let s = codex(spendControl: true, monthly: monthly(used: 5000, resetsIn: -0.01))
        let m = DisplayFormatter.staleMenuBar(tool: .codex, state: .spendControl, snapshot: s,
                                              now: now)
        XCTAssertEqual(m.fullString, "CX ––")
        XCTAssertEqual(m.kind, .noReading)
        XCTAssertEqual(m.dot, .grey)
    }

    /// A still-spent weekly outlives the five-hour window under it: red, held, no slot.
    func testAStillSpentWeeklySurvivesThePrimarysExpiry() throws {
        let s = claude(primaryUsed: 30, primaryReset: now.addingTimeInterval(-120),
                       weeklyUsed: 100, weeklyReset: now.addingTimeInterval(3 * day),
                       reached: true)
        let m = DisplayFormatter.staleMenuBar(tool: .claude, state: .overQuota, snapshot: s,
                                              now: now)
        XCTAssertEqual(m.fullString, "CL ⚠wk 0%")
        XCTAssertEqual(m.dot, .red)
        XCTAssertEqual(try XCTUnwrap(m.gauge).frame, .blocked)
    }

    /// An ordinary stale warning greys, whatever colour the retained state carried.
    func testAnOrdinaryStaleWarningStaysGrey() {
        let m = DisplayFormatter.staleMenuBar(
            tool: .claude, state: .atRisk,
            snapshot: claude(primaryUsed: 87, primaryReset: now.addingTimeInterval(3600)), now: now)
        XCTAssertEqual(m.fullString, "CL 13%")
        XCTAssertEqual(m.dot, .grey)
    }

    // MARK: A3 — a warning on a row with no number

    private func assertPlaceholder(_ m: ToolMenuBarDisplay, _ text: String,
                                   kind: MenuBarReadingKind, dot: StatusDot,
                                   frame: MenuBarGauge.Frame, ink: MenuBarGauge.Ink,
                                   file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(m.fullString, text, file: file, line: line)
        XCTAssertEqual(m.kind, kind, file: file, line: line)
        XCTAssertEqual(m.dot, dot, file: file, line: line)
        XCTAssertNil(m.timeSlot, file: file, line: line)
        let gauge = try XCTUnwrap(m.gauge, file: file, line: line)
        XCTAssertEqual(gauge.frame, frame, file: file, line: line)
        XCTAssertNil(gauge.left, "no fill", file: file, line: line)
        XCTAssertNil(gauge.timeLeft, "no tick", file: file, line: line)
        XCTAssertEqual(gauge.word, kind.mark, file: file, line: line)
        XCTAssertEqual(gauge.outlineInk, ink, file: file, line: line)
        XCTAssertEqual(gauge.wordInk, ink, file: file, line: line)
    }

    /// The spend-control flag with no primary, no monthly and no reset, classified by Core
    /// live and stale: live it is red `CX —`; stale the engine has nothing anchoring the block
    /// and falls back, so the row is the grey `CX ––` with no warning.
    func testASpendControlWithNoNumberIsRedLiveAndGreyStale() throws {
        let s = codex(spendControl: true)
        let liveState = classified(s, stale: false)
        XCTAssertEqual(liveState, .spendControl)
        let m = DisplayFormatter.toolMenuBar(tool: .codex, state: liveState, snapshot: s,
                                             forecast: calmForecast, now: now)
        try assertPlaceholder(m, "CX —", kind: .noWindow, dot: .red, frame: .noWindow, ink: .red)
        let staleState = classified(s, stale: true)
        XCTAssertEqual(staleState, .idleFallback)
        let stale = DisplayFormatter.staleMenuBar(tool: .codex, state: staleState, snapshot: s,
                                                  now: now)
        try assertPlaceholder(stale, "CX ––", kind: .noReading, dot: .grey, frame: .noReading,
                              ink: .grey)
        for style in MenuBarStyle.allCases {
            XCTAssertEqual(label(m, style: style), "Codex, no active window, critical", "\(style)")
            XCTAssertEqual(label(stale, style: style), "Codex, no reading", "\(style)")
        }
    }

    /// Codex with no window and two surfaces working, classified by Core: amber, its own mark.
    /// One surface is the control: no warning, the calm no-window row.
    func testAnAmberCodexOnSeveralSurfacesWithNoWindowKeepsItsMarkInAmber() throws {
        let s = codex()
        let state = classified(s, stale: false, surfaces: 2)
        XCTAssertEqual(state, .multiSurface)
        let m = DisplayFormatter.toolMenuBar(tool: .codex, state: state, snapshot: s,
                                             forecast: calmForecast, now: now)
        try assertPlaceholder(m, "CX —", kind: .noWindow, dot: .amber, frame: .noWindow,
                              ink: .amber)
        let one = DisplayFormatter.toolMenuBar(tool: .codex,
                                               state: classified(s, stale: false, surfaces: 1),
                                               snapshot: s, forecast: calmForecast, now: now)
        try assertPlaceholder(one, "CX —", kind: .noWindow, dot: .neutral, frame: .noWindow,
                              ink: .ink)
        for style in MenuBarStyle.allCases {
            XCTAssertEqual(label(m, style: style), "Codex, no active window, needs attention",
                           "\(style)")
            XCTAssertEqual(label(one, style: style), "Codex, no active window", "\(style)")
        }
    }

    func testAWithdrawnClaudePrimaryUnderAnAmberWeeklyKeepsTheAmber() throws {
        let raw = notStarted(weeklyUsed: 70)
        let state = classified(raw)
        XCTAssertEqual(DisplayFormatter.dot(for: state), .amber)
        let m = DisplayFormatter.toolMenuBar(tool: .claude, state: state,
                                             snapshot: raw.withdrawingPrimaryWindow(),
                                             forecast: calmForecast, windowWithdrawn: true,
                                             now: now)
        try assertPlaceholder(m, "CL ––", kind: .noReading, dot: .amber, frame: .noReading,
                              ink: .amber)
        for style in MenuBarStyle.allCases {
            XCTAssertEqual(label(m, style: style), "Claude, no reading, needs attention",
                           "\(style)")
        }
    }

    func testARealHeldWeeklyBlockKeepsTheBlockedFrame() throws {
        let s = claude(primaryUsed: 30, primaryReset: now.addingTimeInterval(3600),
                       weeklyUsed: 100, weeklyReset: now.addingTimeInterval(3 * day),
                       reached: true)
        let (state, m) = live(s)
        XCTAssertEqual(state, .overQuota)
        XCTAssertEqual(m.fullString, "CL ⚠wk 0% ↻3d")
        let gauge = try XCTUnwrap(m.gauge)
        XCTAssertEqual(gauge.frame, .blocked)
        XCTAssertEqual(gauge.outlineInk, .red)
        XCTAssertEqual(gauge.left, 0)
    }

    // MARK: A4, B8 — withdrawal survives every rebuild

    private func row(_ vm: AppViewModel) -> MenuBarRender.TextLine? {
        vm.menuBarRender.lines.first { $0.steady.hasPrefix("CL") }
    }

    private func assertNoReading(_ vm: AppViewModel, _ why: String,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let r = row(vm)
        XCTAssertEqual(r?.text, "CL ––", why, file: file, line: line)
        XCTAssertEqual(r?.dot, .grey, why, file: file, line: line)
        XCTAssertNil(r?.fields?.slot, why, file: file, line: line)
        XCTAssertNil(r?.gauge?.left, "\(why): no fill", file: file, line: line)
        XCTAssertEqual(r?.accessibilityLabel, "Claude, no reading", why, file: file, line: line)
    }

    /// **A withdrawn not-started reading stays withdrawn when the bar is rebuilt between polls
    /// because another limit expired.** The rebuild used to start again from the raw snapshot,
    /// and `100%` came back.
    func testALiveWithdrawalSurvivesARebuildForAnotherLimitsExpiry() {
        let weeklyReset = now.addingTimeInterval(30)
        let polled = now.addingTimeInterval(-10 * 60)
        for withdraws in [true, false] {
            let vm = AppViewModel()
            vm.forcedFixtures = [:]
            vm.clock = { [now] in now }
            let s = notStarted(weeklyReset: weeklyReset)
            vm.apply(tool: .claude, snapshot: s, forecast: calmForecast, state: classified(s),
                     now: polled)
            XCTAssertEqual(row(vm)?.text, "CL 100%")
            // Newer local activity, through a real re-apply that records no poll.
            if withdraws {
                vm.apply(tool: .claude, snapshot: s, forecast: calmForecast, state: classified(s),
                         localAttribution: activity(at: now.addingTimeInterval(-60)), now: now,
                         recordsPoll: false)
                assertNoReading(vm, "withdrawn")
            }
            // The weekly passes its reset: the bar is rebuilt from the windows in force.
            vm.refreshFreshness(now: weeklyReset.addingTimeInterval(61))
            if withdraws {
                assertNoReading(vm, "still withdrawn after the rebuild")
            } else {
                XCTAssertEqual(row(vm)?.text, "CL 100%", "the unwithdrawn control")
            }
        }
    }

    /// A cached not-started reading under a refused poll or an expired credential is withdrawn
    /// with no local activity at all, and stays so when another limit expires.
    func testBothCachedFreezeReasonsWithdrawAcrossASecondaryExpiry() {
        let weeklyReset = now.addingTimeInterval(30)
        for reason in [AdapterHealth.rateLimited(retryAfter: 600), .credentialExpired] {
            let vm = AppViewModel()
            vm.forcedFixtures = [:]
            vm.clock = { [now] in now }
            vm.applyCached(tool: .claude, state: .idleFallback,
                           snapshot: notStarted(weeklyReset: weeklyReset),
                           asOf: now.addingTimeInterval(-15 * 60), freezeReason: reason, now: now)
            assertNoReading(vm, "\(reason)")
            vm.refreshFreshness(now: weeklyReset.addingTimeInterval(61))
            assertNoReading(vm, "\(reason) after the weekly expired")
            XCTAssertEqual(row(vm)?.accessibilityLabel
                            .components(separatedBy: "no reading").count, 2, "said once")
        }
        // The control: no freeze, no activity — the claim stands, as `100%`.
        let vm = AppViewModel()
        vm.forcedFixtures = [:]
        vm.clock = { [now] in now }
        vm.applyCached(tool: .claude, state: .idleFallback,
                       snapshot: notStarted(weeklyReset: weeklyReset),
                       asOf: now.addingTimeInterval(-15 * 60), now: now)
        XCTAssertEqual(row(vm)?.text, "CL 100%")
        vm.refreshFreshness(now: weeklyReset.addingTimeInterval(61))
        XCTAssertEqual(row(vm)?.text, "CL 100%")
    }

    /// A reading already null at restore is no reading, and stays so.
    func testAStaleReadingAlreadyNullAtRestoreIsNoReading() {
        let vm = AppViewModel()
        vm.forcedFixtures = [:]
        vm.clock = { [now] in now }
        vm.applyCached(tool: .claude, state: .idleFallback,
                       snapshot: claude(primaryUsed: nil, primaryReset: nil),
                       asOf: now.addingTimeInterval(-15 * 60), now: now)
        assertNoReading(vm, "restored null")
    }

    // MARK: A1′ — an unexpired live row is the poll's own row

    /// A render later than the poll, with every window still in force, keeps the row the poll
    /// decided: it is not formatted again at the later time.
    func testAnUnexpiredLiveRowIsKeptAsPolled() {
        let vm = AppViewModel()
        vm.forcedFixtures = [:]
        let polledAt = now
        vm.clock = { polledAt }
        let s = claude(primaryUsed: 38, primaryReset: now.addingTimeInterval(3600))
        vm.apply(tool: .claude, snapshot: s, forecast: calmForecast, state: classified(s),
                 now: polledAt)
        let polled = vm.toolMenuBar(.claude)
        XCTAssertEqual(polled?.fullString, "CL 62% ↻1h00m")
        vm.refreshFreshness(now: polledAt.addingTimeInterval(4 * 60))
        XCTAssertEqual(vm.toolMenuBar(.claude), polled, "the same row, not one formatted 4 min on")
    }

    // MARK: A live window past its own reset is a null window

    /// A live primary that passes its own reset, under a calm weekly, before the next poll: an
    /// expired window is a null window, decided once in Core, so the bar draws the solid
    /// `CL —` the popover reads from the same state. (A cached reading whose window ends is
    /// no reading instead: `testACachedRowIsRebuiltAtItsWindowsExpiryAndPublished`.)
    func testALiveWindowPastItsOwnResetIsNoActiveWindow() throws {
        let reset = now.addingTimeInterval(10)
        let vm = AppViewModel()
        vm.forcedFixtures = [:]
        vm.clock = { [now] in now }
        let s = claude(primaryUsed: 38, primaryReset: reset)
        vm.apply(tool: .claude, snapshot: s, forecast: calmForecast, state: classified(s),
                 now: now)
        XCTAssertEqual(row(vm)?.text, "CL 62% ↻0m")
        vm.refreshFreshness(now: reset.addingTimeInterval(60))
        XCTAssertEqual(row(vm)?.text, "CL 62% ↻0m", "not at reset + 60 s")
        vm.refreshFreshness(now: reset.addingTimeInterval(61))
        let r = try XCTUnwrap(row(vm))
        XCTAssertEqual(r.text, "CL —")
        XCTAssertEqual(r.kind, .noWindow)
        XCTAssertEqual(r.dot, .neutral)
        XCTAssertNil(r.fields?.slot)
        XCTAssertEqual(r.accessibilityLabel, "Claude, no active window")
    }

    // MARK: A live Codex warning survives an unrelated expiry

    /// Codex with no primary or monthly, two surfaces working just now, and a calm weekly that
    /// resets in ten seconds: amber `CX —`. 71 s later the weekly has expired, both surfaces
    /// are still inside the idle gap, and the rebuilt row keeps the amber, its gauge ink and
    /// its spoken warning. One surface is the control.
    func testAnUnrelatedExpiryKeepsALiveMultiSurfaceWarning() throws {
        let weeklyReset = now.addingTimeInterval(10)
        let s = QuotaSnapshot(tool: .codex, primaryUsedPct: nil, primaryResetsAt: nil,
                              secondaryUsedPct: 20, secondaryResetsAt: weeklyReset,
                              rateLimitReached: false, source: .appServerRPC, planType: "plus")
        for count in [2, 1] {
            let vm = AppViewModel()
            vm.forcedFixtures = [:]
            vm.clock = { [now] in now }
            let labels = ["Desktop", "CLI"].prefix(count).map { $0 }
            let state = classified(s, stale: false, surfaces: count)
            XCTAssertEqual(state, count == 2 ? .multiSurface : .nullWindow)
            vm.apply(tool: .codex, snapshot: s, forecast: calmForecast, state: state,
                     localAttribution: surfaces(labels, at: now), now: now)
            let expectedDot: StatusDot = count == 2 ? .amber : .neutral
            let expectedInk: MenuBarGauge.Ink = count == 2 ? .amber : .ink
            let expectedLabel = count == 2
                ? "Codex, no active window, needs attention" : "Codex, no active window"
            for phase in ["before", "after"] {
                if phase == "after" {
                    vm.refreshFreshness(now: weeklyReset.addingTimeInterval(61))
                }
                let m = try XCTUnwrap(vm.toolMenuBar(.codex))
                try assertPlaceholder(m, "CX —", kind: .noWindow, dot: expectedDot,
                                      frame: .noWindow, ink: expectedInk)
                for style in MenuBarStyle.allCases {
                    XCTAssertEqual(label(m, style: style), expectedLabel, "\(count) \(phase) \(style)")
                }
            }
        }
    }

    // MARK: B9 — a cached row is rebuilt when its window expires

    func testACachedRowIsRebuiltAtItsWindowsExpiryAndPublished() {
        let reset = now.addingTimeInterval(30)
        let vm = AppViewModel()
        vm.forcedFixtures = [:]
        vm.clock = { [now] in now }
        var published: [String] = []
        let sink = vm.$menuBarRender.sink { published.append($0.lines.first?.text ?? "") }
        defer { sink.cancel() }
        vm.applyCached(tool: .claude, state: .healthy,
                       snapshot: claude(primaryUsed: 38, primaryReset: reset),
                       asOf: now.addingTimeInterval(-15 * 60), now: now)
        XCTAssertEqual(row(vm)?.text, "CL 62%")
        vm.refreshFreshness(now: reset.addingTimeInterval(60))
        XCTAssertEqual(row(vm)?.text, "CL 62%", "not at reset + 60 s")
        vm.refreshFreshness(now: reset.addingTimeInterval(61))
        assertNoReading(vm, "at reset + 61 s")
        XCTAssertEqual(published, ["CL …", "CL 62%", "CL ––"],
                       "each row published once, nothing in between")
    }

    /// `applyCached` installs its own row before it publishes: no older row is published on
    /// the way, even when the cached reading has already ended.
    func testApplyCachedPublishesOnlyItsOwnRow() {
        let vm = AppViewModel()
        vm.forcedFixtures = [:]
        vm.clock = { [now] in now }
        let s = claude(primaryUsed: 38, primaryReset: now.addingTimeInterval(3600))
        vm.apply(tool: .claude, snapshot: s, forecast: calmForecast, state: classified(s), now: now)
        var published: [String] = []
        let sink = vm.$menuBarRender.sink { published.append($0.lines.first?.text ?? "") }
        defer { sink.cancel() }
        vm.applyCached(tool: .claude, state: .healthy,
                       snapshot: claude(primaryUsed: 38, primaryReset: now.addingTimeInterval(-120)),
                       asOf: now.addingTimeInterval(-15 * 60), now: now)
        XCTAssertEqual(published, ["CL 62% ↻1h00m", "CL ––"])
    }

    // MARK: A6′ — onboarding screen 2

    func testOnboardingDetailFollowsTheRowsKind() {
        typealias D = DisplayFormatter
        XCTAssertEqual(D.onboardingDetail(menu: D.loadingMenuBar(.claude), hasSucceeded: false,
                                          isLive: false, reset: nil), .reading)
        XCTAssertEqual(D.onboardingDetail(menu: nil, hasSucceeded: false, isLive: false,
                                          reset: nil), .reading)
        let value = live(claude(primaryUsed: 38, primaryReset: now.addingTimeInterval(3600))).menu
        XCTAssertEqual(D.onboardingDetail(menu: value, hasSucceeded: true,
                                          isLive: true, reset: "resets in 1h 0m"),
                       .line("62% left · resets in 1h 0m"))
        XCTAssertEqual(D.onboardingDetail(menu: value, hasSucceeded: true, isLive: true, reset: nil),
                       .line("62% left"))
        // A placeholder after a success: no line, never `— left`, not reading for ever.
        let noWindow = live(claude(primaryUsed: nil, primaryReset: nil)).menu
        XCTAssertEqual(D.onboardingDetail(menu: noWindow, hasSucceeded: true, isLive: true, reset: nil), .none)
        let idle = D.toolMenuBar(tool: .claude, state: .idleFallback, snapshot: nil,
                                 forecast: nil, now: now)
        XCTAssertEqual(D.onboardingDetail(menu: idle, hasSucceeded: true, isLive: true, reset: nil), .none)
        // Charging: never `€ left`.
        var charging = ToolMenuBarDisplay(prefix: "CL", dot: .red, percentText: "€",
                                          timeSlot: "↻38h00m", percentTone: .money)
        charging.chargingUnderlay = .init(percentText: "0%", glyph: .none, percentTone: .plain)
        XCTAssertEqual(D.onboardingDetail(menu: charging, hasSucceeded: true, isLive: true, reset: nil), .none)
    }

    /// The pill draws the tool's actual row whatever the first poll did: a failed first poll's
    /// `––` and a restored block both stay visible, and neither says it is still reading.
    func testOnboardingKeepsTheActualRowBeforeTheFirstSuccess() {
        let failed = AppViewModel()
        failed.forcedFixtures = [:]
        failed.applyUnavailable(tool: .claude, now: now)
        XCTAssertFalse(failed.hasSucceeded(.claude))
        XCTAssertEqual(failed.toolMenuBar(.claude)?.fullString, "CL ––")
        XCTAssertEqual(failed.onboardingDetail(.claude, reset: nil), .none)

        let restored = AppViewModel()
        restored.forcedFixtures = [:]
        restored.applyCached(tool: .claude, state: .overQuota,
                             snapshot: claude(primaryUsed: 100,
                                              primaryReset: now.addingTimeInterval(3600),
                                              reached: true),
                             asOf: now.addingTimeInterval(-60), now: now)
        XCTAssertFalse(restored.hasSucceeded(.claude))
        XCTAssertEqual(restored.toolMenuBar(.claude)?.fullString, "CL 0%")
        XCTAssertEqual(restored.toolMenuBar(.claude)?.dot, .red)
        XCTAssertEqual(restored.onboardingDetail(.claude, reset: nil), .none)

        // Before anything: the loading row, and "Reading your quota…".
        let fresh = AppViewModel()
        XCTAssertEqual(fresh.toolMenuBar(.codex)?.fullString, "CX …")
        XCTAssertEqual(fresh.onboardingDetail(.codex, reset: nil), .reading)
        XCTAssertEqual(DisplayFormatter.onboardingReadingText, "Reading your quota…")
    }

    /// A success, then a failed poll that freezes the last value, then a recovery: the pill
    /// keeps the actual row throughout, and only a live reading says what is left. Through the
    /// view model's `onboardingDetail`, the call the first-run row makes.
    func testOnboardingSaysWhatIsLeftOnlyForALiveReading() {
        let vm = AppViewModel()
        vm.forcedFixtures = [:]
        vm.clock = { [now] in now }
        let s = codex(primaryUsed: 38, primaryReset: now.addingTimeInterval(3600))
        vm.apply(tool: .codex, snapshot: s, forecast: calmForecast, state: classified(s),
                 now: now)
        XCTAssertEqual(vm.onboardingDetail(.codex, reset: nil), .line("62% left"))
        // The next poll fails 11 minutes later: the cached value, grey, and no line.
        let later = now.addingTimeInterval(11 * 60)
        vm.applyCached(tool: .codex, state: .healthy, snapshot: s, asOf: now,
                       freezeReason: .unknown, now: later)
        XCTAssertTrue(vm.hasSucceeded(.codex), "the success flag stays")
        XCTAssertEqual(vm.toolMenuBar(.codex)?.fullString, "CX 62%")
        XCTAssertEqual(vm.toolMenuBar(.codex)?.dot, .grey)
        XCTAssertEqual(vm.onboardingDetail(.codex, reset: nil), .none)
        // Recovery: live again, the line comes back.
        let fresh = codex(primaryUsed: 10, primaryReset: later.addingTimeInterval(4 * 3600))
        vm.apply(tool: .codex, snapshot: fresh, forecast: calmForecast,
                 state: classified(fresh, at: later), now: later)
        XCTAssertEqual(vm.onboardingDetail(.codex, reset: nil), .line("90% left"))
    }

    /// A historical Claude reading (the source stopped) keeps its row but says nothing.
    func testOnboardingSaysNothingForAHistoricalClaudeReading() {
        let vm = AppViewModel()
        vm.forcedFixtures = [:]
        vm.clock = { [now] in now }
        let s = claude(primaryUsed: 38, primaryReset: now.addingTimeInterval(3600))
        vm.apply(tool: .claude, snapshot: s, forecast: calmForecast, state: classified(s),
                 now: now)
        XCTAssertEqual(vm.onboardingDetail(.claude, reset: nil), .line("62% left"))
        vm.applyClaudeAppConnection(.init(state: .accountChanged, gate: true, appPresent: true,
                                          codeAbsent: true, usingApp: true))
        XCTAssertEqual(vm.toolMenuBar(.claude)?.percentText, "62%")
        XCTAssertEqual(vm.onboardingDetail(.claude, reset: nil), .none)
    }

    // MARK: A7 — the idle card mirrors the bar

    func testTheIdleCardShowsTheBarsNoReadingMark() {
        let idle = DisplayFormatter.toolMenuBar(tool: .codex, state: .idleFallback, snapshot: nil,
                                                forecast: nil, now: now)
        XCTAssertEqual(DisplayFormatter.idleCardMark, idle.percentText)
        XCTAssertEqual(DisplayFormatter.idleCardMark, "––")
    }

    // MARK: B11 — previews and stubs

    func testTheStubsDrawTheNewRows() {
        XCTAssertEqual(MenuBarRender.stackedPlaceholders.lines.map(\.text), ["CL ––", "CX —"])
        XCTAssertEqual(MenuBarRender.stackedPlaceholders.lines.map(\.dot), [.grey, .neutral])
        XCTAssertEqual(MenuBarRender.loading.lines.map(\.text), ["CL …", "CX …"])
        for line in MenuBarRender.stackedPlaceholders.lines + MenuBarRender.loading.lines {
            XCTAssertNil(line.fields?.slot, line.text)
            XCTAssertFalse(line.text.contains("est"), line.text)
        }
    }
}
