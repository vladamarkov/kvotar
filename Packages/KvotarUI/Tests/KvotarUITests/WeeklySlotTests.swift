import XCTest
import SwiftUI
import AppKit
import KvotarCore
@testable import KvotarUI

/// **The steady weekly slot** (owner ruling 2026-12-08): an amber secondary weekly shows
/// `wk[left]%` in the reset slot, beside the five-hour percentage, for as long as it is amber.
/// An urgent runway and a five-hour red take the slot back; a red weekly and a weekly block hold
/// their own shape; the countdown returns when the warning clears. The text pulses once, for
/// about ten seconds, when an episode known to be new begins.
///
/// Every reading here goes through the real classifier where the state is the question, so a
/// slot that only appears under a hand-picked state would fail here rather than in the field.
@MainActor
final class WeeklySlotTests: XCTestCase {

    private let now = LongLimitFixture.now
    private let day: TimeInterval = 86_400

    // MARK: Readings

    /// A five-hour window at `primaryUsed`, under a weekly at `weeklyUsed` that resets in
    /// `weekLeft` — both tools in their ordinary 5h + weekly shape.
    private func reading(_ tool: Tool, primaryUsed: Double? = 29, weeklyUsed: Double,
                         weekLeft: TimeInterval, primaryResetMinutes: Double = 226)
        -> QuotaSnapshot {
        QuotaSnapshot(tool: tool, primaryUsedPct: primaryUsed,
                      primaryResetsAt: primaryUsed == nil
                        ? nil : now.addingTimeInterval(primaryResetMinutes * 60),
                      primaryWindowSeconds: 18_000,
                      secondaryUsedPct: weeklyUsed,
                      secondaryResetsAt: now.addingTimeInterval(weekLeft),
                      secondaryWindowSeconds: tool == .codex ? Int(7 * day) : nil,
                      rateLimitReached: false,
                      extraUsage: tool == .claude ? .disabled : nil,
                      source: tool == .claude ? .oauth : .appServerRPC,
                      planType: tool == .claude ? "max" : "plus")
    }

    /// `reading` with a monthly pool beside it, or none — the Claude Enterprise spend meter and
    /// the Codex individual limit ride the same field.
    private func reading(_ tool: Tool, primaryUsed: Double?, weeklyUsed: Double,
                         weekLeft: TimeInterval, monthly: Bool,
                         primaryResetsAt: Date? = nil) -> QuotaSnapshot {
        let base = reading(tool, primaryUsed: primaryUsed, weeklyUsed: weeklyUsed,
                           weekLeft: weekLeft)
        return QuotaSnapshot(tool: tool, primaryUsedPct: primaryUsed,
                             primaryResetsAt: primaryResetsAt ?? base.primaryResetsAt,
                             primaryWindowSeconds: 18_000,
                             secondaryUsedPct: weeklyUsed,
                             secondaryResetsAt: base.secondaryResetsAt,
                             secondaryWindowSeconds: base.secondaryWindowSeconds,
                             rateLimitReached: false, extraUsage: base.extraUsage,
                             monthlyLimit: monthly
                                ? LongLimitFixture.monthlySnapshot(usedAmount: 1_000,
                                                                   monthElapsed: 0.4).monthlyLimit
                                : nil,
                             source: base.source, planType: base.planType)
    }

    private var calmForecast: Forecast {
        Forecast(tool: .claude, tier: .fullRunway, runwayMinutes: 600, burnRatePerMin: 0.05,
                 isEstimate: false, pollCount: 10)
    }

    private func classified(_ snapshot: QuotaSnapshot, forecast: Forecast? = nil) -> AppState {
        StateEngine.classify(
            StateInputs(tool: snapshot.tool, snapshot: snapshot, health: .healthy,
                        forecast: forecast ?? calmForecast, trigger: .poll, now: now),
            isStale: false)
    }

    private func bar(_ snapshot: QuotaSnapshot, forecast: Forecast? = nil)
        -> (state: AppState, menu: ToolMenuBarDisplay) {
        let state = classified(snapshot, forecast: forecast)
        return (state, DisplayFormatter.toolMenuBar(tool: snapshot.tool, state: state,
                                                    snapshot: snapshot,
                                                    forecast: forecast ?? calmForecast, now: now))
    }

    // MARK: When the slot shows

    /// **30 % left with four days to go is amber: the slot reads the weekly.** 30 % left with two
    /// days to go is on its pace: the countdown. Both tools, on the classifier's own state.
    func testThirtyLeftShowsTheWeeklyWithFourDaysToGoAndTheCountdownWithTwo() {
        for tool in Tool.allCases {
            let prefix = tool.menuBarPrefix
            let amber = bar(reading(tool, weeklyUsed: 70, weekLeft: 4 * day))
            XCTAssertEqual(amber.state, .limitAheadOfPace, "\(tool)")
            XCTAssertEqual(amber.menu.fullString, "\(prefix) 71% wk30%", "\(tool)")
            XCTAssertEqual(amber.menu.timeSlotTone, MenuBarSlotTone.weekly, "\(tool)")
            XCTAssertEqual(amber.menu.timeSlotReserve, ["↻4h59m", "wk50%", "↻3h46m"], "\(tool)")
            XCTAssertEqual(amber.menu.dot, .amber, "\(tool)")
            XCTAssertTrue(amber.menu.reminders.isEmpty, "\(tool): the weekly reminds no more")

            let calm = bar(reading(tool, weeklyUsed: 70, weekLeft: 2 * day))
            XCTAssertEqual(calm.state, .healthy, "\(tool)")
            XCTAssertEqual(calm.menu.fullString, "\(prefix) 71% ↻3h46m", "\(tool)")
            XCTAssertEqual(calm.menu.timeSlotTone, MenuBarSlotTone.plain, "\(tool)")
            XCTAssertEqual(calm.menu.timeSlotReserve, amber.menu.timeSlotReserve,
                           "\(tool): the same reserve on both sides")
        }
    }

    /// **The red line reads the pace**: 9 % left with four days to go is red and holds the
    /// weekly's own shape; 9 % left with three hours to go is calm and shows the countdown —
    /// not the weekly slot either, because the week has caught up with it.
    func testNineLeftIsRedWithFourDaysToGoAndCalmWithThreeHours() {
        for tool in Tool.allCases {
            let prefix = tool.menuBarPrefix
            let red = bar(reading(tool, weeklyUsed: 91, weekLeft: 4 * day))
            XCTAssertEqual(red.state, .limitNearlySpent, "\(tool)")
            XCTAssertEqual(red.menu.fullString, "\(prefix) ⚠wk 9% ↻4d", "\(tool)")
            XCTAssertEqual(red.menu.dot, .red, "\(tool)")

            let calm = bar(reading(tool, weeklyUsed: 91, weekLeft: 3 * 3600))
            XCTAssertEqual(calm.state, .healthy, "\(tool)")
            XCTAssertEqual(calm.menu.fullString, "\(prefix) 71% ↻3h46m", "\(tool)")
            XCTAssertEqual(calm.menu.dot, .green, "\(tool)")
        }
    }

    /// **A Codex weekly-only plan is untouched**: its weekly is the primary window, so it
    /// has no secondary to put in a slot and keeps the ordinary string.
    func testACodexWeeklyOnlyPrimaryIsUntouched() {
        let weeklyOnly = QuotaSnapshot(tool: .codex, primaryUsedPct: 70,
                                       primaryResetsAt: now.addingTimeInterval(4 * day),
                                       primaryWindowSeconds: Int(7 * day),
                                       secondaryUsedPct: nil, secondaryResetsAt: nil,
                                       rateLimitReached: false, source: .appServerRPC,
                                       planType: "free")
        let (_, menu) = bar(weeklyOnly)
        XCTAssertFalse(menu.fullString.contains("wk"), menu.fullString)
        XCTAssertEqual(menu.timeSlotTone, MenuBarSlotTone.plain)
        XCTAssertEqual(menu.timeSlotReserve, [])
    }

    // MARK: What takes the slot back

    /// **An urgent runway takes the slot** (`◔~20m`, under an hour), and the weekly comes back
    /// once the runway is no longer urgent. Through the classifier: whatever state a five-hour
    /// window that runs out in twenty minutes earns, the runway must reach the bar.
    func testAnUrgentRunwayTakesTheSlotAndTheWeeklyReturns() {
        for tool in Tool.allCases {
            let hot = reading(tool, primaryUsed: 80, weeklyUsed: 70, weekLeft: 4 * day,
                              primaryResetMinutes: 120)
            let urgent = Forecast(tool: tool, tier: .fullRunway, runwayMinutes: 20,
                                  burnRatePerMin: 1, isEstimate: false, pollCount: 10)
            let racing = bar(hot, forecast: urgent)
            XCTAssertEqual(racing.menu.timeSlot, "◔~20m",
                           "\(tool) in \(racing.state): \(racing.menu.fullString)")
            XCTAssertEqual(racing.menu.timeSlotTone, MenuBarSlotTone.runway,
                           "\(tool): the runway is drawn in its dot's colour")

            XCTAssertEqual(racing.state, .atRisk, "\(tool)")
            XCTAssertEqual(racing.menu.dot, .red, "\(tool)")

            let cooled = bar(reading(tool, weeklyUsed: 70, weekLeft: 4 * day))
            XCTAssertEqual(cooled.menu.timeSlot, "wk30%", "\(tool)")
        }
    }

    /// **The runway decision is the existing one**: a short estimate whose reset comes
    /// first is not a runway, and a non-urgent five-hour amber is not either — both keep the
    /// weekly slot, on the state the classifier gives them, and the popover agrees on the dot.
    func testANonUrgentFiveHourKeepsTheWeeklySlot() {
        for tool in Tool.allCases {
            let cases: [(String, Double, Double, Double, AppState)] = [
                ("the reset comes first", 90, 30, 45, .limitAheadOfPace),
                ("a five-hour amber", 80, 200, 90, .elevated),
            ]
            for (label, used, resetMinutes, runway, expected) in cases {
                let s = reading(tool, primaryUsed: used, weeklyUsed: 70, weekLeft: 4 * day,
                                primaryResetMinutes: resetMinutes)
                let f = Forecast(tool: tool, tier: .fullRunway, runwayMinutes: runway,
                                 burnRatePerMin: 0.5, isEstimate: false, pollCount: 10)
                let (state, menu) = bar(s, forecast: f)
                XCTAssertEqual(state, expected, "\(tool): \(label)")
                XCTAssertEqual(menu.fullString,
                               "\(tool.menuBarPrefix) \(Fmt.percentLeft(used)) wk30%",
                               "\(tool): \(label)")
                XCTAssertEqual(menu.dot, .amber, "\(tool): \(label)")
                let popoverDot = tool == .claude
                    ? DisplayFormatter.claude(state: state, snapshot: s, forecast: f, now: now).dot
                    : DisplayFormatter.codex(state: state, snapshot: s, forecast: f, now: now).dot
                XCTAssertEqual(popoverDot, menu.dot, "\(tool): \(label)")
            }
        }
    }

    /// **A five-hour red takes priority**: At risk and Bad timing are about the five-hour
    /// window, and their countdown is the number that matters.
    func testAFiveHourRedKeepsItsOwnSlot() {
        for tool in Tool.allCases {
            let s = reading(tool, weeklyUsed: 70, weekLeft: 4 * day)
            for state in [AppState.atRisk, .badTiming] {
                let menu = DisplayFormatter.toolMenuBar(tool: tool, state: state, snapshot: s,
                                                        forecast: calmForecast, now: now)
                XCTAssertNotEqual(menu.timeSlotTone, .weekly, "\(tool) \(state)")
                XCTAssertFalse(menu.timeSlot?.hasPrefix("wk") == true, "\(tool) \(state)")
            }
        }
    }

    /// **A five-hour amber still shows the weekly slot**: an elevated five-hour window
    /// with no urgent runway changes the dot, not the slot.
    func testAFiveHourAmberStillShowsTheWeeklySlot() {
        for tool in Tool.allCases {
            let s = reading(tool, weeklyUsed: 70, weekLeft: 4 * day)
            for state in [AppState.elevated, .fastBurnSpike, .offMachineBurn, .multiSurface] {
                let menu = DisplayFormatter.toolMenuBar(tool: tool, state: state, snapshot: s,
                                                        forecast: calmForecast, now: now)
                XCTAssertEqual(menu.timeSlot, "wk30%", "\(tool) \(state)")
            }
        }
    }

    // MARK: A weekly block

    /// **A weekly block holds `⚠wk 0%` and the weekly's reset**, before anything looks at the
    /// five-hour window — with one, with none (Claude's ordinary overnight reading), and on a
    /// stale render, where the countdown is withheld like every other stale-keep.
    func testAWeeklyBlockHoldsWithOrWithoutAFiveHourWindow() {
        for tool in Tool.allCases {
            let prefix = tool.menuBarPrefix
            for primary in [Double?(12), nil] {
                let s = reading(tool, primaryUsed: primary, weeklyUsed: 100, weekLeft: 3 * day)
                XCTAssertEqual(s.blockEpisode?.limit, .secondary)
                let live = DisplayFormatter.toolMenuBar(tool: tool, state: .overQuota,
                                                        snapshot: s, forecast: nil, now: now)
                XCTAssertEqual(live.fullString, "\(prefix) ⚠wk 0% ↻3d",
                               "\(tool) primary \(String(describing: primary))")
                XCTAssertEqual(live.dot, .red)
                let stale = DisplayFormatter.staleMenuBar(tool: tool, state: .overQuota,
                                                          snapshot: s, now: now)
                XCTAssertEqual(stale.fullString, "\(prefix) ⚠wk 0%",
                               "\(tool) stale, primary \(String(describing: primary))")
            }
            // The block clears at the weekly reset: the next reading is ordinary again.
            let after = bar(reading(tool, weeklyUsed: 2, weekLeft: 7 * day - 600))
            XCTAssertEqual(after.menu.fullString, "\(prefix) 71% ↻3h46m", "\(tool)")
        }
    }

    // MARK: Accessibility

    /// VoiceOver hears the slot as the weekly limit, not as "wk".
    func testTheLabelSaysWeekly() {
        let menu = bar(reading(.claude, weeklyUsed: 70, weekLeft: 4 * day)).menu
        let line = DisplayFormatter.menuBarRender(mode: .claudeOnly, claude: menu, codex: nil)
            .lines[0]
        XCTAssertEqual(line.accessibilityLabel, "Claude 71% weekly limit 30%, needs attention")
    }

    // MARK: The onset pulse

    private func pulseUntil(_ vm: AppViewModel, _ tool: Tool = .claude) -> Date? {
        vm.menuBarRender.lines.first { $0.text.hasPrefix(tool.menuBarPrefix) }?.pulseUntil
    }

    private func applyAmber(_ vm: AppViewModel, reset: TimeInterval = 4 * 86_400,
                            tool: Tool = .claude) {
        let s = reading(tool, weeklyUsed: 70, weekLeft: reset)
        vm.apply(tool: tool, snapshot: s, forecast: calmForecast, state: classified(s), now: now)
    }

    private func storedEpisode(enteredAt: Date, reset: TimeInterval = 4 * 86_400,
                               acknowledgedAt: Date? = nil, tool: Tool = .claude) -> String {
        ReminderEpisode(tool: tool, limit: .secondary, tier: .aheadOfPace,
                        enteredAt: enteredAt, tierAt: enteredAt,
                        resetsAt: now.addingTimeInterval(reset),
                        acknowledgedAt: acknowledgedAt).storedValue
    }

    /// **Seed before poll**: the stored rows were read and held nothing for this week, so the
    /// first amber reading opens an episode known to be new and the slot pulses for ten
    /// seconds from it — an absolute end that a later poll does not move.
    func testANewEpisodeAfterTheReadPulsesToAnAbsoluteEnd() {
        let vm = AppViewModel()
        var clock = now
        vm.clock = { clock }
        vm.reminderEpisodesSeeded(tool: .claude)
        applyAmber(vm)
        let end = now.addingTimeInterval(MenuBarReminder.weeklyPulseSeconds)
        XCTAssertEqual(pulseUntil(vm), end)
        XCTAssertEqual(vm.menuBarRender.lines[0].text, "CL 71% wk30%")

        clock = now.addingTimeInterval(5)
        applyAmber(vm)
        XCTAssertEqual(pulseUntil(vm), end, "a poll mid-pulse does not restart it")

        clock = now.addingTimeInterval(11)
        applyAmber(vm)
        XCTAssertNil(pulseUntil(vm), "after its end the slot is still")
        XCTAssertEqual(vm.menuBarRender.lines[0].text, "CL 71% wk30%", "and stays")
    }

    /// **Poll before seed**: the poll opens an episode, but until the stored rows are read it
    /// may be one the read replaces with an older one — no pulse yet. The read finds nothing,
    /// and the pulse starts for what is left of the ten seconds.
    func testAPollBeforeTheReadWaitsForIt() {
        let vm = AppViewModel()
        var clock = now
        vm.clock = { clock }
        applyAmber(vm)
        XCTAssertNil(pulseUntil(vm), "not known to be new yet")
        clock = now.addingTimeInterval(3)
        vm.reminderEpisodesSeeded(tool: .claude)
        XCTAssertEqual(pulseUntil(vm), now.addingTimeInterval(MenuBarReminder.weeklyPulseSeconds))
    }

    /// **A relaunch within ten seconds does not replay the pulse**: the stored row is this
    /// same episode, opened by the last run, so it is not new — whichever of the read and the
    /// poll lands first.
    func testARelaunchWithinTenSecondsDoesNotPulse() {
        let stored = storedEpisode(enteredAt: now.addingTimeInterval(-3))
        // The read first…
        let readFirst = AppViewModel()
        readFirst.clock = { [now] in now }
        readFirst.seedReminderEpisode(tool: .claude, limit: .secondary, storedValue: stored)
        readFirst.reminderEpisodesSeeded(tool: .claude)
        applyAmber(readFirst)
        XCTAssertNil(pulseUntil(readFirst))
        // …or the poll first.
        let pollFirst = AppViewModel()
        pollFirst.clock = { [now] in now }
        applyAmber(pollFirst)
        pollFirst.seedReminderEpisode(tool: .claude, limit: .secondary, storedValue: stored)
        pollFirst.reminderEpisodesSeeded(tool: .claude)
        XCTAssertNil(pulseUntil(pollFirst))
        XCTAssertEqual(pollFirst.menuBarRender.lines[0].text, "CL 71% wk30%", "the slot holds")
    }

    /// **An acknowledged stored row stays still**, and a look mid-pulse stops the pulse and
    /// leaves the slot.
    func testALookStopsThePulseAndLeavesTheSlot() {
        let seeded = AppViewModel()
        seeded.clock = { [now] in now }
        seeded.seedReminderEpisode(
            tool: .claude, limit: .secondary,
            storedValue: storedEpisode(enteredAt: now.addingTimeInterval(-2),
                                       acknowledgedAt: now.addingTimeInterval(-1)))
        seeded.reminderEpisodesSeeded(tool: .claude)
        applyAmber(seeded)
        XCTAssertNil(pulseUntil(seeded))

        let vm = AppViewModel()
        vm.clock = { [now] in now.addingTimeInterval(2) }
        vm.reminderEpisodesSeeded(tool: .claude)
        applyAmber(vm)
        XCTAssertNotNil(pulseUntil(vm))
        vm.acknowledgeReminders()
        XCTAssertNil(pulseUntil(vm), "the look stops the pulse")
        XCTAssertEqual(vm.menuBarRender.lines[0].text, "CL 71% wk30%", "the slot stays")
        XCTAssertEqual(vm.menuBarRender.lines[0].fields?.slotTone, .weekly)
    }

    /// **An account switch to an account whose weekly resets at the same instant** is not a
    /// new episode for that account until its own stored rows say so: the switch forgets the
    /// read, the incoming reading waits for it, and its stored row — the same week, opened
    /// earlier — keeps it still.
    func testAnAccountSwitchWithAMatchingResetDoesNotPulse() {
        let a = AccountKey.identified(tool: .codex, userId: "user-synthetic-0001",
                                      workspaceId: "workspace-synthetic-a")
        let b = AccountKey.identified(tool: .codex, userId: "user-synthetic-0001",
                                      workspaceId: "workspace-synthetic-b")
        let vm = AppViewModel()
        vm.clock = { [now] in now }
        vm.setAccount(tool: .codex, account: a)
        vm.reminderEpisodesSeeded(tool: .codex)
        func keyed(_ key: AccountKey) -> QuotaSnapshot {
            let s = reading(.codex, weeklyUsed: 70, weekLeft: 4 * day)
            return QuotaSnapshot(tool: .codex, primaryUsedPct: s.primaryUsedPct,
                                 primaryResetsAt: s.primaryResetsAt,
                                 primaryWindowSeconds: s.primaryWindowSeconds,
                                 secondaryUsedPct: s.secondaryUsedPct,
                                 secondaryResetsAt: s.secondaryResetsAt,
                                 secondaryWindowSeconds: s.secondaryWindowSeconds,
                                 rateLimitReached: false, source: .appServerRPC,
                                 planType: "plus", accountKey: key)
        }
        let aReading = keyed(a)
        vm.apply(tool: .codex, snapshot: aReading, forecast: calmForecast,
                 state: classified(aReading), now: now)
        XCTAssertNotNil(pulseUntil(vm, .codex), "A's new episode pulses")

        vm.resetAccountDisplay(tool: .codex, account: b)
        let bReading = keyed(b)
        vm.apply(tool: .codex, snapshot: bReading, forecast: calmForecast,
                 state: classified(bReading), now: now)
        XCTAssertNil(pulseUntil(vm, .codex), "B's stored rows are not read yet")
        vm.seedReminderEpisode(tool: .codex, limit: .secondary,
                               storedValue: storedEpisode(enteredAt: now.addingTimeInterval(-3_600),
                                                          tool: .codex))
        vm.reminderEpisodesSeeded(tool: .codex)
        XCTAssertNil(pulseUntil(vm, .codex), "B's episode is an hour old")
        XCTAssertEqual(vm.menuBarRender.lines.first { $0.text.hasPrefix("CX") }?.text,
                       "CX 71% wk30%")
    }

    /// **Reduce Motion drops the pulse** and keeps the slot and its colour: the opacity is
    /// full at every instant of what would have been the pulse.
    func testReduceMotionDropsThePulse() {
        let until = now.addingTimeInterval(MenuBarReminder.weeklyPulseSeconds)
        var dimmest = 1.0
        for tenth in 0...100 {
            let at = now.addingTimeInterval(Double(tenth) / 10)
            XCTAssertEqual(MenuBarReminder.weeklyPulseOpacity(at: at, until: until,
                                                               reduceMotion: true), 1)
            dimmest = min(dimmest, MenuBarReminder.weeklyPulseOpacity(at: at, until: until,
                                                                      reduceMotion: false))
        }
        XCTAssertLessThan(dimmest, 0.7, "without Reduce Motion it does pulse")
        XCTAssertEqual(MenuBarReminder.weeklyPulseOpacity(at: until, until: until,
                                                           reduceMotion: false), 1,
                       "and ends at full opacity")
    }

    /// The monthly reminder is unchanged: on the same tool it takes the row for its seven
    /// seconds, and the steady weekly slot is what the row returns to.
    func testAMonthlyReminderOverTheWeeklySlotReturnsToIt() {
        let monthly = LongLimitFixture.monthlySnapshot(usedAmount: 3_150, monthElapsed: 0.4,
                                                       primaryUsed: 29, weeklyUsed: 70)
        let both = QuotaSnapshot(tool: .claude, primaryUsedPct: 29,
                                 primaryResetsAt: now.addingTimeInterval(226 * 60),
                                 primaryWindowSeconds: 18_000, secondaryUsedPct: 70,
                                 secondaryResetsAt: now.addingTimeInterval(4 * day),
                                 rateLimitReached: false, extraUsage: .disabled,
                                 monthlyLimit: monthly.monthlyLimit, source: .oauth,
                                 planType: "max")
        let state = classified(both)
        let menu = DisplayFormatter.toolMenuBar(tool: .claude, state: state, snapshot: both,
                                                forecast: calmForecast, now: now)
        XCTAssertEqual(menu.timeSlot, "wk30%", menu.fullString)
        XCTAssertEqual(menu.reminders.count, 1, "the monthly still reminds")
        XCTAssertTrue(menu.reminders[0].contains("⚠mo"), menu.reminders[0])
        let render = DisplayFormatter.menuBarRender(mode: .claudeOnly, claude: menu, codex: nil)
        XCTAssertTrue(render.showingReminder(0, on: 0).lines[0].text.contains("⚠mo"))
        XCTAssertEqual(render.showingReminder(nil, on: 0).lines[0].text, "CL 71% wk30%")
    }

    // MARK: Width and columns

    private func width<V: View>(_ view: V) -> CGFloat {
        ceil(NSHostingView(rootView: view).fittingSize.width)
    }

    private func reserved(_ render: MenuBarRender) -> CGFloat {
        MenuBarWidth.phaseRenders(render).map { width(MenuBarItemView(render: $0)) }.max() ?? 0
    }

    /// **The pulse is a phase, not a state**: the steady form and the reserved width are the
    /// same with it and without it, so its end does not move the item.
    func testThePulseLeavesTheWidthAlone() {
        let menu = bar(reading(.claude, weeklyUsed: 70, weekLeft: 4 * day)).menu
        let render = DisplayFormatter.menuBarRender(mode: .bothStacked, claude: menu,
                                                    codex: bar(reading(.codex, weeklyUsed: 10,
                                                                       weekLeft: 4 * day)).menu)
        let pulsing = render.pulsing(until: now.addingTimeInterval(9), on: 0)
        XCTAssertEqual(MenuBarWidth.steadyForm(pulsing), MenuBarWidth.steadyForm(render))
        XCTAssertEqual(reserved(pulsing), reserved(render))
    }

    /// **The item is one width from the countdown to the weekly slot and back** (the
    /// maintainer's width rule), in the single-tool row and in the stacked pair: a short
    /// countdown before the warning, the weekly slot during it, and a long countdown after it.
    func testTheItemKeepsOneWidthAcrossTheWeeklySlot() {
        for tool in Tool.allCases {
            let before = bar(reading(tool, weeklyUsed: 70, weekLeft: 2 * day,
                                     primaryResetMinutes: 5)).menu
            let during = bar(reading(tool, weeklyUsed: 70, weekLeft: 4 * day,
                                     primaryResetMinutes: 5)).menu
            let after = bar(reading(tool, weeklyUsed: 72, weekLeft: 2 * day,
                                    primaryResetMinutes: 250)).menu
            XCTAssertEqual([before.timeSlot, during.timeSlot, after.timeSlot],
                           ["↻5m", "wk30%", "↻4h10m"], "\(tool)")
            let peer = bar(reading(tool == .claude ? .codex : .claude, weeklyUsed: 10,
                                   weekLeft: 4 * day)).menu
            for mode in ["single", "stacked"] {
                let widths = [before, during, after].map { m -> CGFloat in
                    let render = mode == "single"
                        ? DisplayFormatter.menuBarRender(
                            mode: tool == .claude ? .claudeOnly : .codexOnly,
                            claude: tool == .claude ? m : nil, codex: tool == .codex ? m : nil)
                        : DisplayFormatter.menuBarRender(
                            mode: .bothStacked, claude: tool == .claude ? m : peer,
                            codex: tool == .codex ? m : peer)
                    return reserved(render)
                }
                XCTAssertEqual(Set(widths).count, 1, "\(tool) \(mode): \(widths)")
            }
        }
    }

    /// **Both rows start their percentages and their slots at the same x** for one-, two- and
    /// three-digit percentages and either prefix: the row without its slot is the same width in
    /// every case, so the slot column — which starts where that row ends — starts at one x.
    func testColumnsLineUpForOneTwoAndThreeDigitPercentages() {
        for size: CGFloat in [9, 11] {
            var starts: Set<CGFloat> = []
            var slotEnds: Set<CGFloat> = []
            for prefix in ["CL", "CX"] {
                for percent in ["5%", "58%", "100%"] {
                    let bare = MenuBarRender.TextLine(
                        steady: "\(prefix) \(percent)", dot: .green,
                        fields: .init(prefix: prefix, percent: percent, slot: nil))
                    starts.insert(width(MenuBarLineView(line: bare, size: size, dotDiameter: 5)))
                    for slot in ["↻2h04m", "wk30%", "◔~20m"] {
                        let full = MenuBarRender.TextLine(
                            steady: "\(prefix) \(percent) \(slot)", dot: .green,
                            fields: .init(prefix: prefix, percent: percent, slot: slot,
                                          slotTone: slot.hasPrefix("wk") ? .weekly : .plain,
                                          slotReserve: slot.hasPrefix("wk") ? ["↻2h04m"] : []))
                        if slot.hasPrefix("↻") {
                            slotEnds.insert(width(MenuBarLineView(line: full, size: size,
                                                                  dotDiameter: 5)))
                        }
                    }
                }
            }
            XCTAssertEqual(starts.count, 1, "\(size)pt: the slot column starts at \(starts)")
            XCTAssertEqual(slotEnds.count, 1, "\(size)pt: the same slot ends at \(slotEnds)")
        }
    }

    // MARK: The paired fixtures

    /// Every frame the pairs use states the rank and the tier its own numbers produce, through
    /// the classifier — a fixture cannot describe a state its inputs would never reach.
    func testEveryPairFrameStatesWhatItsNumbersClassifyAs() {
        for f in LongLimitFixture.pairFrames {
            // The ranked assessment, which counts a weekly-only plan's seven-day primary too.
            XCTAssertEqual(f.snapshot.rankedLongLimit(now: now)?.tier, f.expectedTier, f.name)
            let state = StateEngine.classify(
                StateInputs(tool: f.tool, snapshot: f.snapshot, health: .healthy,
                            forecast: f.forecast ?? calmForecast, trigger: .poll, now: now),
                isStale: false)
            XCTAssertEqual(state, f.state, f.name)
        }
    }

    /// The live placeholder frames classify as they say, through the classifier; the stale and
    /// loading ones have no live rank and are checked by what they draw.
    func testEveryLivePlaceholderFrameStatesWhatItsNumbersClassifyAs() {
        for f in LongLimitFixture.placeholderFrames where f.staleAsOf == nil && !f.loading {
            XCTAssertEqual(f.snapshot.rankedLongLimit(now: now)?.tier, f.expectedTier, f.name)
            let state = StateEngine.classify(
                StateInputs(tool: f.tool, snapshot: f.snapshot, health: .healthy,
                            forecast: f.forecast ?? calmForecast, trigger: .poll, now: now),
                isStale: false)
            XCTAssertEqual(state, f.state, f.name)
        }
    }

    /// **Every pair name forces both rows**, so a visual check of a pair never silently draws
    /// one real row (an unknown name forces nothing); and in the gauge styles every pair is
    /// drawn as gauges, never quietly as text.
    func testEveryPairForcesBothRowsAndDrawsAsGauges() {
        XCTAssertTrue(LongLimitFixture.forced("no-such-fixture").isEmpty)
        for pair in LongLimitFixture.pairs {
            XCTAssertEqual(Set(LongLimitFixture.forced(pair.name).keys), [.claude, .codex],
                           pair.name)
            for style in [MenuBarStyle.paceBars, .paceRings] {
                let render = DisplayFormatter.menuBarRender(mode: .bothStacked, style: style,
                                                            claude: pair.claude.menuBar,
                                                            codex: pair.codex.menuBar)
                XCTAssertTrue(render.drawsGauges, "\(pair.name) \(style)")
            }
        }
        let loading = LongLimitFixture.claudeLoading
        XCTAssertEqual(loading.menuBar, DisplayFormatter.loadingMenuBar(.claude))
        XCTAssertEqual(loading.claude.phase, .loading)
    }

    /// **Each pair draws the strings the visual check is for**, and the popover each row sits
    /// over agrees with it on the dot.
    func testThePairsDrawTheirCases() {
        let expected: [String: [String]] = [
            "pair-claude-amber-over-codex-five-hour": ["CL 71% wk30%", "CX 7% ↻8m"],
            "pair-codex-amber-under-claude": ["CL 62% ↻1h52m", "CX 76% wk30%"],
            "pair-claude-amber-over-codex-weekly-only": ["CL 71% wk30%", "CX 100% ↻4d"],
            "pair-claude-nine-left-four-days": ["CL ⚠wk 9% ↻4d", "CX 7% ↻8m"],
            "pair-claude-nine-left-three-hours": ["CL 71% ↻3h46m", "CX 7% ↻8m"],
            "pair-claude-urgent-runway": ["CL 20% ◔~20m", "CX 76% wk30%"],
            "pair-claude-weekly-block-no-five-hour": ["CL ⚠wk 0% ↻3d", "CX 7% ↻8m"],
            "pair-codex-weekly-only-amber": ["CL 62% ↻1h52m", "CX 15% ↻39h00m"],
            "pair-codex-weekly-only-red": ["CL 62% ↻1h52m", "CX 9% ↻4d"],
            "pair-claude-stale-reading": ["CL 62%", "CX 7% ↻8m"],
            "pair-no-window-and-no-reading": ["CL —", "CX ––"],
            "pair-loading-and-healthy": ["CL …", "CX 7% ↻8m"],
            "pair-both-no-window": ["CL —", "CX —"],
            "pair-codex-red-placeholder": ["CL 62% ↻1h52m", "CX —"],
        ]
        XCTAssertEqual(Set(expected.keys), Set(LongLimitFixture.pairs.map(\.name)))
        for pair in LongLimitFixture.pairs {
            let render = DisplayFormatter.menuBarRender(mode: .bothStacked,
                                                        claude: pair.claude.menuBar,
                                                        codex: pair.codex.menuBar)
            XCTAssertEqual(render.lines.map(\.text), expected[pair.name], pair.name)
            XCTAssertEqual(render.lines.map(\.dot),
                           [pair.claude.displayDot, pair.codex.displayDot], pair.name)
            XCTAssertTrue(render.lines.allSatisfy { $0.fields != nil }, pair.name)
        }
    }

    /// In every pair, the held red pair included, the two rows' slot columns start at one x:
    /// each row without its slot, laid out with the percentages both rows show, measures the
    /// same — which is how the stacked view lays them out.
    func testThePairsRowsLineUp() {
        for pair in LongLimitFixture.pairs {
            let render = DisplayFormatter.menuBarRender(mode: .bothStacked,
                                                        claude: pair.claude.menuBar,
                                                        codex: pair.codex.menuBar)
            let fields = render.lines.compactMap(\.fields)
            XCTAssertEqual(fields.count, 2, pair.name)
            let shared = fields.map(\.percent)
            let starts = Set(fields.map { f in
                width(MenuBarLineView(
                    line: MenuBarRender.TextLine(
                        steady: "\(f.prefix) \(f.percent)", dot: .green,
                        fields: .init(prefix: f.prefix, percent: f.percent, slot: nil)),
                    size: 9, dotDiameter: 5, percentTemplates: shared))
            })
            XCTAssertEqual(starts.count, 1, "\(pair.name): \(starts)")
        }
    }

    // MARK: The weekly owns the bar without a five-hour window

    /// **A red weekly holds the bar with no five-hour window** — Claude's ordinary reading after
    /// five idle hours — with and without a monthly pool beside it, on both tools: not `—— est`
    /// and not the monthly's balance.
    func testARedWeeklyHoldsWithNoFiveHourWindowAndBesideAMonthlyPool() {
        for tool in Tool.allCases {
            for monthly in [false, true] {
                let s = reading(tool, primaryUsed: nil, weeklyUsed: 91, weekLeft: 4 * day,
                                monthly: monthly)
                let (state, menu) = bar(s)
                XCTAssertEqual(state, .limitNearlySpent, "\(tool) monthly \(monthly)")
                XCTAssertEqual(menu.fullString, "\(tool.menuBarPrefix) ⚠wk 9% ↻4d",
                               "\(tool) monthly \(monthly)")
                XCTAssertEqual(menu.dot, .red)
            }
        }
    }

    /// **A weekly block keeps `⚠wk 0%` across the five-hour expiry**, beside a monthly pool,
    /// fresh and stale, on both tools: a five-hour window that ended under it, and the stale
    /// render after it, still name the weekly — never the monthly's `80%`.
    func testAWeeklyBlockHoldsAcrossTheFiveHourExpiryBesideAMonthlyPool() {
        for tool in Tool.allCases {
            let prefix = tool.menuBarPrefix
            for monthly in [false, true] {
                let live = reading(tool, primaryUsed: 12, weeklyUsed: 100, weekLeft: 3 * day,
                                   monthly: monthly)
                XCTAssertEqual(DisplayFormatter.toolMenuBar(tool: tool, state: .overQuota,
                                                            snapshot: live, forecast: nil,
                                                            now: now).fullString,
                               "\(prefix) ⚠wk 0% ↻3d", "\(tool) monthly \(monthly)")
                // The five-hour window ended an hour ago: the live engine degrades it away…
                let expired = reading(tool, primaryUsed: 12, weeklyUsed: 100, weekLeft: 3 * day,
                                      monthly: monthly,
                                      primaryResetsAt: now.addingTimeInterval(-3600))
                let degraded = try! XCTUnwrap(expired.degradingExpiredWindows(now: now))
                XCTAssertEqual(DisplayFormatter.toolMenuBar(tool: tool, state: .overQuota,
                                                            snapshot: degraded, forecast: nil,
                                                            now: now).fullString,
                               "\(prefix) ⚠wk 0% ↻3d", "\(tool) expired, monthly \(monthly)")
                // …and the stale render keeps the name without the countdown.
                let stale = DisplayFormatter.staleMenuBar(tool: tool, state: .overQuota,
                                                          snapshot: expired, now: now)
                XCTAssertEqual(stale.fullString, "\(prefix) ⚠wk 0%",
                               "\(tool) stale, monthly \(monthly)")
                XCTAssertEqual(stale.dot, .red)
            }
        }
    }

    // MARK: The surfaces at 9 % left

    /// **The popover agrees with the bar at 9 % left** on both tools. Four days to go: the bar
    /// holds the red weekly, and the popover leads with it (owner ruling 2026-12-08) — the hero
    /// is the weekly in red, its hover says it is past the line *and* ahead of the week, and the
    /// five-hour is a row with its own figure and reset. Three hours to go: the bar shows the countdown, no
    /// strip, the weekly row reads `on pace`, and nothing says nearly spent.
    func testThePopoverAgreesWithTheBarAtNineLeft() {
        for tool in Tool.allCases {
            func surfaces(_ weekLeft: TimeInterval)
                -> (ToolMenuBarDisplay, HeaderSection?, OtherLimitRow?) {
                let s = reading(tool, weeklyUsed: 91, weekLeft: weekLeft)
                let (state, menu) = bar(s)
                let header: HeaderSection?
                let rows: [OtherLimitRow]
                if tool == .claude {
                    let c = DisplayFormatter.claude(state: state, snapshot: s,
                                                    forecast: calmForecast, now: now)
                    header = c.header; rows = c.otherLimits?.rows ?? []
                } else {
                    let c = DisplayFormatter.codex(state: state, snapshot: s,
                                                   forecast: calmForecast, now: now)
                    header = c.header; rows = c.otherLimits?.rows ?? []
                }
                return (menu, header, rows.first { $0.label == "Weekly quota" }
                    ?? rows.first { $0.id == .primaryWindow })
            }
            let (redBar, redHeader, redRow) = surfaces(4 * day)
            XCTAssertEqual(redBar.fullString, "\(tool.menuBarPrefix) ⚠wk 9% ↻4d", "\(tool)")
            XCTAssertEqual(redHeader?.heroText, "9%", "\(tool): the weekly leads")
            XCTAssertEqual(redHeader?.limitCaption, "Weekly quota left", "\(tool)")
            XCTAssertEqual(redHeader?.verdict?.colour, .red, "\(tool)")
            XCTAssertTrue(redHeader?.verdict?.line2?.hasPrefix("Resets ") == true
            && redHeader?.verdict?.line2?.hasSuffix(" · in 4 days") == true, "\(tool)")
            XCTAssertNil(redHeader?.longLimitStrip, "\(tool)")
            XCTAssertEqual(redHeader?.heroLive?.text,
                           "*At 91%, past the 90% line and ahead of the week — 43% of it gone.*",
                           "\(tool)")
            XCTAssertEqual(redRow?.id, .primaryWindow, "\(tool)")
            XCTAssertEqual(redRow?.value, "71% left", "\(tool)")
            XCTAssertTrue(redRow?.reset?.contains("resets") == true,
                          "\(tool): the five-hour reset is still reachable")

            let (calmBar, calmHeader, calmRow) = surfaces(3 * 3600)
            XCTAssertEqual(calmBar.fullString, "\(tool.menuBarPrefix) 71% ↻3h46m", "\(tool)")
            XCTAssertEqual(calmBar.dot, .green, "\(tool)")
            XCTAssertEqual(calmHeader?.heroText, "71%", "\(tool)")
            XCTAssertEqual(calmHeader?.verdict?.colour, .green, "\(tool)")
            XCTAssertTrue(calmHeader?.verdict?.line2?.contains("3h46m") == true, "\(tool)")
            XCTAssertNil(calmHeader?.longLimitStrip, "\(tool): no red strip")
            XCTAssertEqual(calmRow?.value, "9% left · on pace", "\(tool)")
            XCTAssertFalse(calmRow?.explanationLive?.text?.contains("past the") ?? false,
                           "\(tool): \(calmRow?.explanationLive?.text ?? "-")")
        }
    }

    // MARK: A monthly reminder beside a pulsing weekly, on the real clock

    /// **The monthly reminder over a pulsing weekly, on the view model's own clock.** Claude's
    /// monthly reminds while Codex's weekly slot is pulsing: the Codex row keeps its slot and its
    /// original deadline through Claude's reminder and its seven-second edge. Then on one tool:
    /// the monthly reminder takes the row, and at its edge the weekly slot returns with the
    /// pulse deadline it started with.
    func testAMonthlyReminderBesideAPulsingWeeklyKeepsTheWeeklysDeadline() {
        let vm = AppViewModel()
        vm.clock = { [now] in now }
        vm.reminderEpisodesSeeded(tool: .claude)
        vm.reminderEpisodesSeeded(tool: .codex)
        applyAmber(vm, tool: .codex)
        let m = LongLimitFixture.claudeMonthlyAheadOfPace
        vm.apply(tool: .claude, snapshot: m.snapshot, forecast: m.forecast!, state: m.state,
                 now: now)
        let end = now.addingTimeInterval(MenuBarReminder.weeklyPulseSeconds)
        func row(_ tool: Tool) -> MenuBarRender.TextLine? {
            vm.menuBarRender.lines.first { $0.steady.hasPrefix(tool.menuBarPrefix) }
        }
        vm.advanceReminderPhase(now: now)
        XCTAssertEqual(row(.claude)?.text, "CL ⚠mo 37%", "Claude's monthly reminds")
        XCTAssertEqual(row(.codex)?.steady, "CX 71% wk30%")
        XCTAssertEqual(row(.codex)?.pulseUntil, end)
        vm.advanceReminderPhase(now: now.addingTimeInterval(7))
        XCTAssertEqual(row(.claude)?.text, "CL 84% ↻2h44m", "the edge")
        XCTAssertEqual(row(.codex)?.text, "CX 71% wk30%")
        XCTAssertEqual(row(.codex)?.pulseUntil, end, "the edge did not restart the pulse")

        // One tool, both limits amber.
        let one = AppViewModel()
        one.clock = { [now] in now }
        one.reminderEpisodesSeeded(tool: .claude)
        let both = QuotaSnapshot(tool: .claude, primaryUsedPct: 29,
                                 primaryResetsAt: now.addingTimeInterval(226 * 60),
                                 primaryWindowSeconds: 18_000, secondaryUsedPct: 70,
                                 secondaryResetsAt: now.addingTimeInterval(4 * day),
                                 rateLimitReached: false, extraUsage: .disabled,
                                 monthlyLimit: m.snapshot.monthlyLimit, source: .oauth,
                                 planType: "max")
        one.apply(tool: .claude, snapshot: both, forecast: calmForecast,
                  state: classified(both), now: now)
        one.advanceReminderPhase(now: now)
        XCTAssertTrue(one.menuBarRender.lines[0].text.contains("⚠mo"),
                      one.menuBarRender.lines[0].text)
        one.advanceReminderPhase(now: now.addingTimeInterval(7))
        XCTAssertEqual(one.menuBarRender.lines[0].text, "CL 71% wk30%")
        XCTAssertEqual(one.menuBarRender.lines[0].pulseUntil, end)
    }

    // MARK: The diagnostics override is not a look

    /// **A forced frame saves no last look.** Opening a tab the fixture draws keeps the
    /// account's saved comparison exactly as it was, for either tool.
    func testAForcedFrameSavesNoLastLook() {
        for tool in Tool.allCases {
            let vm = AppViewModel()
            vm.clock = { [now] in now }
            var persisted: [Tool] = []
            vm.onPersistLastOpenSnapshot = { t, _ in persisted.append(t) }
            let real = reading(tool, weeklyUsed: 20, weekLeft: 4 * day)
            vm.apply(tool: tool, snapshot: real, forecast: calmForecast, state: .healthy,
                     now: now)
            let saved = LastOpenSnapshot(takenAt: Int(now.timeIntervalSince1970) - 3_600,
                                         windowResetsAt: nil, usedPct: 10,
                                         verdictFamily: "safe", burnTier: "—", agentCount: 0,
                                         pctVisibleInMenuBar: true, offMachinePct: nil)
            vm.seedLastOpenSnapshot(tool: tool, json: saved.encoded())
            let before = vm.lastOpenSnapshot[tool]
            vm.forcedFixtures = [.claude: .claudeUrgentRunway, .codex: .codexAheadOfPace]
            vm.selectTab(tool, now: now)
            vm.selectDefaultTab(now: now)
            XCTAssertEqual(persisted, [], "\(tool)")
            XCTAssertEqual(vm.lastOpenSnapshot[tool], before, "\(tool)")
            XCTAssertNil(vm.deltaLines[tool], "\(tool)")
        }
    }

    // MARK: Stale red is not a block

    /// **A failed poll, then local activity over the cached reading:** at 9 % left the weekly is
    /// red on its pace but not spent, so the stale render greys like every other non-block state
    /// and red does not come back; at 0 % left it is a confirmed block and keeps `⚠wk 0%` in red.
    /// Both tools, through the view model's cached path with the state the classifier gives.
    func testAStaleRedWeeklyGreysAndAStaleBlockHolds() {
        for tool in Tool.allCases {
            let prefix = tool.menuBarPrefix
            let cases: [(Double, AppState, String, StatusDot)] = [
                (91, .limitNearlySpent, "\(prefix) 71%", .grey),
                (100, .overQuota, "\(prefix) ⚠wk 0%", .red),
            ]
            for (used, expectedState, text, dot) in cases {
                let cached = reading(tool, weeklyUsed: used, weekLeft: 4 * day)
                let state = classified(cached)
                XCTAssertEqual(state, expectedState, "\(tool) \(used)%")
                let vm = AppViewModel()
                vm.clock = { [now] in now }
                vm.applyCached(tool: tool, state: state, snapshot: cached,
                               asOf: now.addingTimeInterval(-15 * 60), now: now)
                let line = vm.menuBarRender.lines.first { $0.steady.hasPrefix(prefix) }
                XCTAssertEqual(line?.text, text, "\(tool) \(used)%")
                XCTAssertEqual(line?.dot, dot, "\(tool) \(used)%")
            }
        }
    }

    // MARK: A five-hour window with no reset

    /// **A five-hour window with no reset drops the slot column when the weekly slot clears**
    /// (issue #41): `CL 100% wk30%` → `CL 100%` has no countdown to fall back to, so with no row
    /// drawing a slot the empty column goes and the item narrows — single, and stacked beside a
    /// peer that has none either. Beside a peer with a countdown the column stays, at one width.
    func testAResetLessFiveHourDropsTheSlotColumnWhenTheWeeklySlotClears() {
        for tool in Tool.allCases {
            func notStarted(weekLeft: TimeInterval) -> ToolMenuBarDisplay {
                let base = reading(tool, primaryUsed: 0, weeklyUsed: 70, weekLeft: weekLeft)
                let s = QuotaSnapshot(tool: tool, primaryUsedPct: 0, primaryResetsAt: nil,
                                      primaryWindowSeconds: 18_000, secondaryUsedPct: 70,
                                      secondaryResetsAt: base.secondaryResetsAt,
                                      secondaryWindowSeconds: base.secondaryWindowSeconds,
                                      rateLimitReached: false, extraUsage: base.extraUsage,
                                      source: base.source, planType: base.planType)
                return DisplayFormatter.toolMenuBar(
                    tool: tool, state: weekLeft > 3 * day ? .limitAheadOfPace : .healthy,
                    snapshot: s, forecast: nil, now: now)
            }
            let during = notStarted(weekLeft: 4 * day)
            let after = notStarted(weekLeft: 2 * day)
            XCTAssertEqual(during.fullString, "\(tool.menuBarPrefix) 100% wk30%", "\(tool)")
            XCTAssertEqual(after.fullString, "\(tool.menuBarPrefix) 100%", "\(tool)")
            XCTAssertEqual(after.timeSlotReserve, during.timeSlotReserve, "\(tool)")
            let other: Tool = tool == .claude ? .codex : .claude
            let counting = bar(reading(other, weeklyUsed: 10, weekLeft: 4 * day)).menu
            let idlePeer = DisplayFormatter.toolMenuBar(
                tool: other, state: .healthy,
                snapshot: QuotaSnapshot(tool: other, primaryUsedPct: 0, primaryResetsAt: nil,
                                        primaryWindowSeconds: 18_000, secondaryUsedPct: 10,
                                        secondaryResetsAt: now.addingTimeInterval(4 * day),
                                        rateLimitReached: false,
                                        extraUsage: other == .claude ? .disabled : nil,
                                        source: other == .claude ? .oauth : .appServerRPC,
                                        planType: other == .claude ? "max" : "plus"),
                forecast: nil, now: now)
            func width(_ m: ToolMenuBarDisplay, peer: ToolMenuBarDisplay?) -> CGFloat {
                reserved(peer == nil
                    ? DisplayFormatter.menuBarRender(
                        mode: tool == .claude ? .claudeOnly : .codexOnly,
                        claude: tool == .claude ? m : nil, codex: tool == .codex ? m : nil)
                    : DisplayFormatter.menuBarRender(
                        mode: .bothStacked, claude: tool == .claude ? m : peer,
                        codex: tool == .codex ? m : peer))
            }
            XCTAssertGreaterThan(width(during, peer: nil), width(after, peer: nil),
                                 "\(tool) single: no slot on any row, so no empty column")
            XCTAssertGreaterThan(width(during, peer: idlePeer), width(after, peer: idlePeer),
                                 "\(tool) stacked beside a peer with no countdown either")
            XCTAssertEqual(width(during, peer: counting), width(after, peer: counting),
                           "\(tool) stacked beside a peer with a countdown: the column stays")
        }
    }

    /// **A placeholder has no slot, so it never draws an empty slot column**: alone, or
    /// stacked with the other placeholder, it is as wide as a slotless reading; beside a peer
    /// with a countdown the column is the peer's, and the item is as wide as a slotless reading
    /// beside that countdown.
    func testPlaceholdersCollapseTheSlotColumn() {
        let noWindow = DisplayFormatter.toolMenuBar(
            tool: .claude, state: .nullWindow,
            snapshot: reading(.claude, primaryUsed: nil, weeklyUsed: 20, weekLeft: 4 * day),
            forecast: nil, now: now)
        let noReading = DisplayFormatter.toolMenuBar(tool: .codex, state: .idleFallback,
                                                     snapshot: nil, forecast: nil, now: now)
        let loading = DisplayFormatter.loadingMenuBar(.claude)
        XCTAssertEqual([noWindow.fullString, noReading.fullString, loading.fullString],
                       ["CL —", "CX ––", "CL …"])
        let slotlessClaude = ToolMenuBarDisplay(prefix: "CL", dot: .grey, percentText: "62%",
                                                timeSlot: nil)
        let slotlessCodex = ToolMenuBarDisplay(prefix: "CX", dot: .grey, percentText: "62%",
                                               timeSlot: nil)
        func single(_ m: ToolMenuBarDisplay) -> CGFloat {
            reserved(DisplayFormatter.menuBarRender(
                mode: m.prefix == "CL" ? .claudeOnly : .codexOnly,
                claude: m.prefix == "CL" ? m : nil, codex: m.prefix == "CX" ? m : nil))
        }
        func stacked(_ claude: ToolMenuBarDisplay, _ codex: ToolMenuBarDisplay) -> CGFloat {
            reserved(DisplayFormatter.menuBarRender(mode: .bothStacked, claude: claude,
                                                    codex: codex))
        }
        for placeholder in [noWindow, loading] {
            XCTAssertEqual(single(placeholder), single(slotlessClaude), placeholder.fullString)
        }
        XCTAssertEqual(single(noReading), single(slotlessCodex))
        XCTAssertEqual(stacked(noWindow, noReading), stacked(slotlessClaude, slotlessCodex),
                       "both placeholders: no empty column")
        let counting = bar(reading(.codex, weeklyUsed: 10, weekLeft: 4 * day)).menu
        XCTAssertNotNil(counting.timeSlot)
        XCTAssertEqual(stacked(noWindow, counting), stacked(slotlessClaude, counting),
                       "beside a countdown: the peer's column, nothing more")
        XCTAssertGreaterThan(stacked(noWindow, counting), stacked(noWindow, noReading))
    }

    /// **The column returns at its reserved width when a countdown appears**, so the width
    /// changes only when a slot appears or disappears, never as the countdown runs.
    func testACountdownBringsTheSlotColumnBackAtItsReservedWidth() {
        for tool in Tool.allCases {
            func single(_ m: ToolMenuBarDisplay) -> CGFloat {
                reserved(DisplayFormatter.menuBarRender(
                    mode: tool == .claude ? .claudeOnly : .codexOnly,
                    claude: tool == .claude ? m : nil, codex: tool == .codex ? m : nil))
            }
            let short = bar(reading(tool, weeklyUsed: 10, weekLeft: 4 * day,
                                    primaryResetMinutes: 5)).menu
            let long = bar(reading(tool, weeklyUsed: 10, weekLeft: 4 * day,
                                   primaryResetMinutes: 250)).menu
            XCTAssertEqual([short.timeSlot, long.timeSlot], ["↻5m", "↻4h10m"], "\(tool)")
            XCTAssertEqual(single(short), single(long), "\(tool): one width as it counts down")
        }
    }
}
