import XCTest
import KvotarCore
@testable import KvotarUI

/// **The gauge styles** (`MenuBarStyle.paceBars` / `.paceRings`, issue #41) draw the same reading
/// as the text row: the quota left in the limit the text shows, against the time left before that
/// limit resets, in the row's own colour, with a word whenever the row is not calm. These pin the
/// numbers, frames and words the formatter hands the view, on synthetic readings.
@MainActor
final class MenuBarGaugeTests: XCTestCase {

    private let now = LongLimitFixture.now
    private let day: TimeInterval = 86_400

    private func reading(primaryUsed: Double?, resetMinutes: Double? = 112,
                         weeklyUsed: Double = 20, weekLeft: TimeInterval = 5 * 86_400,
                         primaryWindow: Int = 18_000) -> QuotaSnapshot {
        QuotaSnapshot(tool: .claude, primaryUsedPct: primaryUsed,
                      primaryResetsAt: resetMinutes.map { now.addingTimeInterval($0 * 60) },
                      primaryWindowSeconds: primaryWindow,
                      secondaryUsedPct: weeklyUsed,
                      secondaryResetsAt: now.addingTimeInterval(weekLeft),
                      rateLimitReached: false, extraUsage: .disabled,
                      source: .oauth, planType: "max")
    }

    private var calmForecast: Forecast {
        Forecast(tool: .claude, tier: .fullRunway, runwayMinutes: 600, burnRatePerMin: 0.05,
                 isEstimate: false, pollCount: 10)
    }

    /// Through the real classifier and formatter.
    private func menu(_ snapshot: QuotaSnapshot) -> ToolMenuBarDisplay {
        let state = StateEngine.classify(
            StateInputs(tool: .claude, snapshot: snapshot, health: .healthy,
                        forecast: calmForecast, trigger: .poll, now: now),
            isStale: false)
        return DisplayFormatter.toolMenuBar(tool: .claude, state: state, snapshot: snapshot,
                                            forecast: calmForecast, now: now)
    }

    /// The builder on a text row shaped as the formatter shapes it.
    private func gauge(_ dot: StatusDot, _ percent: String, _ slot: String?,
                       tone: MenuBarSlotTone = .plain, snapshot: QuotaSnapshot? = nil,
                       blocked: Bool = false, stale: Bool = false) -> MenuBarGauge {
        let display = ToolMenuBarDisplay(prefix: "CL", dot: dot, percentText: percent,
                                         timeSlot: slot, timeSlotTone: tone)
        return DisplayFormatter.menuBarGauge(
            display: display, snapshot: snapshot ?? reading(primaryUsed: 38), decision: nil,
            blocked: blocked, stale: stale, now: now)
    }

    // MARK: Everyday

    func testCalmIsTheFiveHourQuotaAgainstItsTimeWithNoWord() throws {
        let g = try XCTUnwrap(menu(reading(primaryUsed: 38)).gauge)
        XCTAssertEqual(try XCTUnwrap(g.left), 0.62, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(g.timeLeft), 112.0 / 300.0, accuracy: 0.0001)
        XCTAssertEqual(g.tone, .calm)
        XCTAssertEqual(g.frame, .plain)
        XCTAssertNil(g.word, "a calm row carries no word")
    }

    func testAnAmberFiveHourSaysItsReset() {
        let g = gauge(.amber, "30%", "↻3h10m")
        XCTAssertEqual(g.tone, .ahead)
        XCTAssertEqual(g.word, "↻3h", "not calm, no runway shown: the reset, to the hour")
        XCTAssertEqual(gauge(.amber, "30%", "↻1h17m").word, "↻1h17m", "under two hours, minutes")
    }

    func testTheRunwayIsTheWordWhenTheTextShowsOne() {
        let g = gauge(.red, "4%", "◔~11m", tone: .runway)
        XCTAssertEqual(g.tone, .critical)
        XCTAssertEqual(g.word, "~11m")
    }

    func testAWindowNotStartedIsFullWithNoTick() throws {
        let g = try XCTUnwrap(menu(reading(primaryUsed: 0, resetMinutes: nil)).gauge)
        XCTAssertEqual(g.left, 1)
        XCTAssertNil(g.timeLeft)
    }

    // MARK: Weekly

    func testAWeeklyAheadOfPaceTakesTheGaugeAndSaysWk() throws {
        let display = menu(reading(primaryUsed: 29, resetMinutes: 226, weeklyUsed: 70,
                                   weekLeft: 4 * day))
        XCTAssertEqual(display.timeSlotTone, .weekly, "precondition: the weekly owns the slot")
        let g = try XCTUnwrap(display.gauge)
        XCTAssertEqual(try XCTUnwrap(g.left), 0.30, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(g.timeLeft), 4.0 / 7.0, accuracy: 0.001)
        XCTAssertEqual(g.tone, .ahead)
        XCTAssertEqual(g.word, "wk")
    }

    func testARedWeeklySaysWkWithItsReset() throws {
        let g = gauge(.red, "⚠wk 9%", "↻4d",
                      snapshot: reading(primaryUsed: 20, weeklyUsed: 91, weekLeft: 4 * day))
        XCTAssertEqual(g.frame, .plain)
        XCTAssertEqual(g.tone, .critical)
        XCTAssertEqual(try XCTUnwrap(g.left), 0.09, accuracy: 0.0001)
        XCTAssertEqual(g.word, "wk ↻4d")
    }

    func testAWeeklyOnlyPlanSaysItsResetWithoutWk() {
        let weekly = reading(primaryUsed: 85, resetMinutes: 39 * 60, primaryWindow: 7 * 86_400)
        let g = gauge(.amber, "15%", "↻39h00m", snapshot: weekly)
        XCTAssertEqual(g.word, "↻39h", "the week is already the main window, and 00m drops")
    }

    // MARK: Blocks and money

    func testABlockIsAnEmptyRedOutlineWithItsReset() {
        let fiveHour = gauge(.red, "0%", "↻48m", snapshot: reading(primaryUsed: 100), blocked: true)
        XCTAssertEqual(fiveHour.frame, .blocked)
        XCTAssertEqual(fiveHour.left, 0)
        XCTAssertEqual(fiveHour.word, "↻48m")

        let weekly = gauge(.red, "⚠wk 0%", "↻3d",
                           snapshot: reading(primaryUsed: 20, weeklyUsed: 100, weekLeft: 3 * day),
                           blocked: true)
        XCTAssertEqual(weekly.frame, .blocked)
        XCTAssertEqual(weekly.left, 0)
        XCTAssertEqual(weekly.word, "wk ↻3d")
        XCTAssertNotNil(weekly.timeLeft, "the tick stays")
    }

    func testPayingWithCreditsIsAnOrdinaryTrackWithARedWord() {
        let spent = gauge(.red, "0%", "↻38h00m", snapshot: reading(primaryUsed: 100), blocked: true)
        let paying = spent.paying(word: "€ ↻38h")
        XCTAssertEqual(paying.frame, .plain, "it must not look blocked: the user can still work")
        XCTAssertEqual(paying.tone, .calm)
        XCTAssertEqual(paying.wordTone, .critical)
        XCTAssertEqual(paying.timeLeft, spent.timeLeft)
        XCTAssertEqual(paying.word, "€ ↻38h")
    }

    func testTakingTheChargingReplacementBackKeepsTheQuotaGauge() {
        let quota = gauge(.red, "0%", "↻48m", snapshot: reading(primaryUsed: 100), blocked: true)
        var charged = ToolMenuBarDisplay(prefix: "CL", dot: .red, percentText: "€",
                                         timeSlot: "↻48m", percentTone: .money)
            .with(gauge: quota.paying(word: "€ ↻48m"))
        charged.chargingUnderlay = .init(percentText: "0%", glyph: .none, percentTone: .plain,
                                         gauge: quota)
        XCTAssertEqual(charged.withoutChargingReplacement().gauge, quota)
    }

    // MARK: Reading quality

    func testAKnownMissingWindowIsASolidInkOutline() throws {
        let live = try XCTUnwrap(DisplayFormatter.toolMenuBar(
            tool: .codex, state: .nullWindow, snapshot: missingWindow(.codex),
            forecast: calmForecast, now: now).gauge)
        XCTAssertEqual(live.frame, .noWindow)
        XCTAssertEqual(live.word, "—")
        XCTAssertEqual(live.outlineInk, .ink, "no window is drawn in the menu bar's ink, not blue")
        XCTAssertEqual(live.wordInk, .ink)
        XCTAssertNil(live.left)
        XCTAssertNil(live.timeLeft)
        // A cached reading whose window has ended is no reading: nobody knows it is missing now.
        let stale = try XCTUnwrap(DisplayFormatter.staleMenuBar(
            tool: .claude, snapshot: reading(primaryUsed: 38, resetMinutes: -30), now: now).gauge)
        XCTAssertEqual(stale.frame, .noReading, "a stale session that ended is no reading")
        XCTAssertEqual(stale.word, "––")
        XCTAssertEqual(stale.outlineInk, .grey)
    }

    func testNoReadingAndLoadingAreDashed() throws {
        let idle = try XCTUnwrap(DisplayFormatter.toolMenuBar(
            tool: .codex, state: .idleFallback, snapshot: nil, forecast: nil, now: now).gauge)
        XCTAssertEqual(idle.frame, .noReading)
        XCTAssertEqual(idle.word, "––")
        XCTAssertEqual(idle.outlineInk, .grey)
        XCTAssertEqual(idle.wordInk, .grey)
        let loading = try XCTUnwrap(DisplayFormatter.loadingMenuBar(.codex).gauge)
        XCTAssertEqual(loading.frame, .noReading)
        XCTAssertEqual(loading.word, "…")
        XCTAssertEqual(loading.outlineInk, .grey)
        XCTAssertNil(loading.left)
        XCTAssertNil(loading.timeLeft)
    }

    func testAStaleReadingIsGreyAtTheTextsLevelWithNoTick() throws {
        let display = DisplayFormatter.staleMenuBar(tool: .claude,
                                                    snapshot: reading(primaryUsed: 38), now: now)
        let g = try XCTUnwrap(display.gauge)
        XCTAssertEqual(try XCTUnwrap(g.left), 0.62, accuracy: 0.0001)
        XCTAssertNil(g.timeLeft, "a cached countdown would lie")
        XCTAssertEqual(g.tone, .stale)
        XCTAssertNil(g.word)
    }

    func testAStaleConfirmedBlockStaysRedWithItsName() {
        let g = gauge(.red, "⚠wk 0%", nil,
                      snapshot: reading(primaryUsed: 20, weeklyUsed: 100, weekLeft: 3 * day),
                      blocked: true, stale: true)
        XCTAssertEqual(g.frame, .blocked)
        XCTAssertEqual(g.word, "wk")
        XCTAssertNil(g.timeLeft)
    }

    // MARK: Monthly

    func testAMonthlyWarningSaysMoWithItsRunwayOrReset() {
        let monthly = LongLimitFixture.monthlySnapshot(usedAmount: 3_000, monthElapsed: 0.4,
                                                       primaryUsed: nil)
        XCTAssertEqual(gauge(.amber, "40%", "◔~4d", snapshot: monthly).word, "mo ~4d")
        XCTAssertEqual(gauge(.amber, "40%", "↻17d", snapshot: monthly).word, "mo ↻17d")
        XCTAssertNil(gauge(.green, "40%", "↻17d", snapshot: monthly).word, "on pace: no word")
    }

    func testAStaleMonthlyKeepsItsResetAsAGreyWord() {
        let monthly = LongLimitFixture.monthlySnapshot(usedAmount: 3_000, monthElapsed: 0.4,
                                                       primaryUsed: nil)
        let g = gauge(.grey, "40%", "↻17d", snapshot: monthly, stale: true)
        XCTAssertEqual(g.word, "↻17d")
        XCTAssertEqual(g.wordTone, .stale)
        XCTAssertNil(g.timeLeft)
    }

    // MARK: The review on #44

    private func classified(_ snapshot: QuotaSnapshot) -> AppState {
        StateEngine.classify(
            StateInputs(tool: snapshot.tool, snapshot: snapshot, health: .healthy,
                        forecast: calmForecast, trigger: .poll, now: now),
            isStale: false)
    }

    /// A five-hour window that has not started: `utilization: 0`, no reset.
    private func notStarted(_ tool: Tool) -> QuotaSnapshot {
        QuotaSnapshot(tool: tool, primaryUsedPct: 0, primaryResetsAt: nil,
                      primaryWindowSeconds: 18_000, secondaryUsedPct: 14,
                      secondaryResetsAt: now.addingTimeInterval(5 * day),
                      rateLimitReached: false, extraUsage: tool == .claude ? .disabled : nil,
                      source: tool == .claude ? .oauth : .appServerRPC,
                      planType: tool == .claude ? "max" : "plus")
    }

    /// No five-hour window at all, under a live weekly: a window known to be missing.
    private func missingWindow(_ tool: Tool) -> QuotaSnapshot {
        QuotaSnapshot(tool: tool, primaryUsedPct: nil, primaryResetsAt: nil,
                      primaryWindowSeconds: 18_000, secondaryUsedPct: 14,
                      secondaryResetsAt: now.addingTimeInterval(5 * day),
                      rateLimitReached: false, extraUsage: tool == .claude ? .disabled : nil,
                      source: tool == .claude ? .oauth : .appServerRPC,
                      planType: tool == .claude ? "max" : "plus")
    }

    private func activity(at date: Date) -> LocalAttribution {
        LocalAttribution(project: "/p", model: nil, surfaceBucket: nil, subagentCount: 0,
                         cacheHitRatio: nil,
                         estValue: EstimatedValueEngine.WindowValue(weekly: 0, thirtyDay: 0),
                         surfaceShares: [], tokensPerMinute: nil, lastActivityAt: date)
    }

    /// **A withdrawn not-started claim is unknown, not a missing window.** Claude's window has
    /// not started (a full gauge, no tick); newer local activity then arrives without a new poll,
    /// and the claim is withdrawn (D-26). Text reads no reading, `CL ––`, and the gauge draws the
    /// dashed grey of no reading — while Codex's genuinely missing window beside it reads `CX —`
    /// with the solid outline in ink. Both styles.
    func testAWithdrawnNotStartedWindowIsDashedGreyBesideAGenuineMissingOne() throws {
        for style in [MenuBarStyle.paceBars, .paceRings] {
            let vm = AppViewModel()
            vm.clock = { [now] in now }
            vm.setMenuBarStyle(style)
            let polled = now.addingTimeInterval(-10 * 60)
            vm.apply(tool: .claude, snapshot: notStarted(.claude), forecast: calmForecast,
                     state: classified(notStarted(.claude)), now: polled)
            vm.apply(tool: .codex, snapshot: missingWindow(.codex), forecast: calmForecast,
                     state: classified(missingWindow(.codex)), now: polled)
            func row(_ tool: Tool) throws -> MenuBarRender.TextLine {
                try XCTUnwrap(vm.menuBarRender.lines.first { $0.steady.hasPrefix(tool.menuBarPrefix) })
            }
            XCTAssertTrue(vm.menuBarRender.drawsGauges, "\(style)")
            let before = try XCTUnwrap(try row(.claude).gauge)
            XCTAssertEqual(before.frame, .plain, "\(style): not started, full")
            XCTAssertEqual(before.left, 1)
            XCTAssertNil(before.timeLeft)

            // Newer local activity, applied to the cached poll without a new one.
            vm.apply(tool: .claude, snapshot: notStarted(.claude), forecast: calmForecast,
                     state: classified(notStarted(.claude)),
                     localAttribution: activity(at: now.addingTimeInterval(-60)), now: now,
                     recordsPoll: false)
            XCTAssertEqual(try row(.claude).text, "CL ––", "\(style): Text withdraws the claim")
            XCTAssertEqual(try row(.claude).dot, .grey, "\(style): the ring, never the healthy dot")
            let withdrawn = try XCTUnwrap(try row(.claude).gauge)
            XCTAssertEqual(withdrawn.frame, .noReading, "\(style): unknown, dashed")
            XCTAssertEqual(withdrawn.tone, .stale, "\(style): grey")
            XCTAssertEqual(withdrawn.word, "––")
            XCTAssertNil(withdrawn.left)

            XCTAssertEqual(try row(.codex).text, "CX —", "\(style): no window open")
            let genuine = try XCTUnwrap(try row(.codex).gauge)
            XCTAssertEqual(genuine.frame, .noWindow, "\(style): a known missing window, solid")
            XCTAssertEqual(genuine.outlineInk, .ink)
            XCTAssertEqual(genuine.word, "—")
        }
    }

    /// **A monthly that owns the warning takes the gauge** (`DisplayDecision`). Text reminds
    /// `⚠mo 37%` over `CL 84% ↻2h44m`; the gauge used to fall through to the five-hour 84% with
    /// an amber `↻2h44m`, as if the warning cleared in a few hours. It draws the monthly balance
    /// against the month, says `mo`, and a weekly that owns the warning keeps the weekly gauge.
    func testTheMonthlyThatOwnsTheWarningTakesTheGauge() throws {
        let m = LongLimitFixture.claudeMonthlyAheadOfPace
        let display = DisplayFormatter.toolMenuBar(tool: .claude, state: m.state,
                                                   snapshot: m.snapshot, forecast: m.forecast,
                                                   now: now)
        let monthly = try XCTUnwrap(DisplayFormatter.displayDecision(
            state: m.state, snapshot: m.snapshot, forecast: m.forecast, now: now).monthly)
        XCTAssertEqual(display.percentText, "84%", "precondition: Text keeps the five-hour string")
        XCTAssertEqual(display.timeSlot, "↻2h44m")
        let g = try XCTUnwrap(display.gauge)
        XCTAssertEqual(try XCTUnwrap(g.left), 0.37, accuracy: 0.005, "the monthly balance")
        XCTAssertEqual(try XCTUnwrap(g.left), monthly.remainingPct / 100, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(g.timeLeft), 1 - monthly.elapsedPct / 100, accuracy: 0.0001,
                       "the month, not the five-hour window")
        XCTAssertEqual(g.tone, .ahead)
        XCTAssertEqual(g.word, "mo", "never the five-hour reset")

        // The weekly owns it instead: the weekly gauge, as before.
        let weekly = menu(reading(primaryUsed: 29, resetMinutes: 226, weeklyUsed: 70,
                                  weekLeft: 4 * day))
        XCTAssertEqual(weekly.gauge?.word, "wk")
        XCTAssertEqual(try XCTUnwrap(weekly.gauge?.left), 0.30, accuracy: 0.0001)

        // Stale, the gauge follows the stale text's level and says nothing.
        let stale = try XCTUnwrap(DisplayFormatter.staleMenuBar(tool: .claude, state: m.state,
                                                                snapshot: m.snapshot, now: now).gauge)
        XCTAssertEqual(stale.tone, .stale)
        XCTAssertNil(stale.word)
    }

    /// **The gauges skip the Text reminder phase.** One tool with both limits amber: the weekly
    /// owns the slot (`wk30%`) and the monthly reminds. In Text the reminder takes the row for its
    /// first seven seconds, which hid the gauge's pulsing `wk` and faded the whole item at both
    /// edges. Drawing gauges, the row stays steady at onset and at seven seconds, with the pulse
    /// running from onset; switching back to Text shows the reminder the episode still owes.
    func testTheGaugesSkipTheReminderPhaseAndKeepTheWeeklyPulse() throws {
        let m = LongLimitFixture.claudeMonthlyAheadOfPace
        let both = QuotaSnapshot(tool: .claude, primaryUsedPct: 29,
                                 primaryResetsAt: now.addingTimeInterval(226 * 60),
                                 primaryWindowSeconds: 18_000, secondaryUsedPct: 70,
                                 secondaryResetsAt: now.addingTimeInterval(4 * day),
                                 rateLimitReached: false, extraUsage: .disabled,
                                 monthlyLimit: m.snapshot.monthlyLimit, source: .oauth,
                                 planType: "max")
        let end = now.addingTimeInterval(MenuBarReminder.weeklyPulseSeconds)
        for style in [MenuBarStyle.paceBars, .paceRings] {
            let vm = AppViewModel()
            vm.clock = { [now] in now }
            vm.setMenuBarStyle(style)
            vm.reminderEpisodesSeeded(tool: .claude)
            vm.apply(tool: .claude, snapshot: both, forecast: calmForecast,
                     state: classified(both), now: now)
            func claude() throws -> MenuBarRender.TextLine {
                try XCTUnwrap(vm.menuBarRender.lines.first { $0.steady.hasPrefix("CL") })
            }
            XCTAssertTrue(try claude().reminders.contains { $0.contains("⚠mo") },
                          "\(style): precondition, the monthly reminds in Text")
            for offset in [0.0, 7] {
                vm.advanceReminderPhase(now: now.addingTimeInterval(offset))
                let line = try claude()
                XCTAssertNil(line.reminderIndex, "\(style) +\(offset)s: no reminder phase, no fade")
                XCTAssertTrue(line.showsWeeklySlot, "\(style) +\(offset)s")
                XCTAssertEqual(line.pulseUntil, end, "\(style) +\(offset)s: wk pulses from onset")
                XCTAssertEqual(line.gauge?.word, "wk", "\(style) +\(offset)s: the weekly's gauge")
            }

            // Back to Text at onset: the reminder the episode owes, then the edge at seven.
            vm.setMenuBarStyle(.classic)
            vm.advanceReminderPhase(now: now)
            let reminding = try claude().text
            XCTAssertTrue(reminding.contains("⚠mo"), "\(style) → Text: \(reminding)")
            vm.advanceReminderPhase(now: now.addingTimeInterval(7))
            XCTAssertEqual(try claude().text, "CL 71% wk30%", "\(style) → Text at seven")
            XCTAssertEqual(try claude().pulseUntil, end, "\(style) → Text: the same pulse")

            // And to the gauge again mid-episode: steady at once.
            vm.setMenuBarStyle(style)
            vm.advanceReminderPhase(now: now)
            XCTAssertNil(try claude().reminderIndex, "\(style) again: no phase")
        }
    }

    // MARK: Words and the render

    func testWholeHoursDropTheirMinutes() {
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻38h00m"), "↻38h")
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻10h00m"), "↻10h")
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻1h00m"), "↻1h")
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻48m"), "↻48m")
        XCTAssertEqual(DisplayFormatter.gaugeWord("◔~11m"), "~11m")
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻3d"), "↻3d")
    }

    /// **A reset two hours or more away is said to the nearest whole hour** (review on #44), to
    /// save width; under two hours the minutes stay, days stay days, and nothing but a reset is
    /// ever rounded. Text keeps its minutes.
    func testResetsOfTwoHoursOrMoreRoundToTheNearestHour() {
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻25h17m"), "↻25h")
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻25h48m"), "↻26h")
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻2h30m"), "↻3h", "half an hour rounds up")
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻2h29m"), "↻2h")
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻2h00m"), "↻2h")
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻47h45m"), "↻48h")
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻1h59m"), "↻1h59m", "under two hours")
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻1h17m"), "↻1h17m")
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻48m"), "↻48m")
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻4d"), "↻4d", "days stay days")
        XCTAssertEqual(DisplayFormatter.gaugeWord("◔~2h10m"), "~2h10m", "a runway is never rounded")

        // Through the formatter: the held weekly and the charging word round; Text does not.
        let weekly = reading(primaryUsed: 20, weeklyUsed: 92, weekLeft: 30 * 3600 + 12 * 60)
        XCTAssertEqual(gauge(.red, "⚠wk 8%", "↻30h12m", snapshot: weekly).word, "wk ↻30h")
        let display = menu(reading(primaryUsed: 70, resetMinutes: 4 * 60 + 44))
        XCTAssertEqual(display.timeSlot, "↻4h44m", "Text keeps the minutes")
    }

    func testValuesAreClampedToTheGauge() {
        let g = MenuBarGauge(left: 1.2, timeLeft: -0.1, tone: .calm, word: nil)
        XCTAssertEqual(g.left, 1)
        XCTAssertEqual(g.timeLeft, 0)
    }

    func testTheRenderCarriesTheStyleAndDrawsGaugesOnlyWithTheirNumbers() {
        let display = menu(reading(primaryUsed: 38))
        let bars = DisplayFormatter.menuBarRender(mode: .bothStacked, style: .paceBars,
                                                  claude: display, codex: nil)
        XCTAssertEqual(bars.style, .paceBars)
        XCTAssertTrue(bars.drawsGauges)

        let text = DisplayFormatter.menuBarRender(mode: .bothStacked, claude: display, codex: nil)
        XCTAssertEqual(text.style, .classic)
        XCTAssertFalse(text.drawsGauges)

        let handBuilt = ToolMenuBarDisplay(prefix: "CL", dot: .green, percentText: "62%",
                                           timeSlot: "↻1h52m")
        let fallback = DisplayFormatter.menuBarRender(mode: .bothStacked, style: .paceRings,
                                                      claude: handBuilt, codex: nil)
        XCTAssertFalse(fallback.drawsGauges, "a line without numbers falls back to text")
    }

    func testThePhasesKeepTheStyle() {
        let render = DisplayFormatter.menuBarRender(mode: .bothStacked, style: .paceRings,
                                                    claude: menu(reading(primaryUsed: 38)),
                                                    codex: nil)
            .pulsing(until: now.addingTimeInterval(5), on: 0)
        XCTAssertEqual(MenuBarWidth.steadyForm(render).style, .paceRings)
        XCTAssertEqual(render.showingReminder(nil, on: 0).style, .paceRings)
    }

    func testSettingsStringsAndLabels() {
        XCTAssertEqual(MenuBarStyle.allCases.map(\.rawValue), ["classic", "pace_bars", "pace_rings"])
        XCTAssertEqual(MenuBarStyle.settingsKey, "menu_bar_style")
        XCTAssertEqual(MenuBarStyle.allCases.map(\.label), ["Text", "Pace Bars", "Pace Rings"])
        XCTAssertEqual(MenuBarDisplayMode.bothStacked.label, "Both")
    }
}
