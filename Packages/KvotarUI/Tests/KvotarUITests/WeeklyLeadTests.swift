import XCTest
import KvotarCore
@testable import KvotarUI

/// The owner ruling of 2026-12-08, end to end on the display: the popover leads with the limit
/// that owns the menu-bar warning, the hero's colour is the hero limit's, the five-hour stays a
/// row with its own assessment, the held weekly text is red, stale weekly rows are grey and
/// dated, and one assessment time feeds the bar and a popover that ticks between polls. Each
/// case checks the bar, the hero's subject, the verdict and the hover together.
final class WeeklyLeadTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    private func reading(tool: Tool = .claude, primaryUsed: Double? = 40,
                         primaryResetMinutes: Double? = 120, weeklyUsed: Double? = 30,
                         weekLeft: TimeInterval = 4 * 86_400, rateLimited: Bool = false,
                         monthly: Bool = false) -> QuotaSnapshot {
        QuotaSnapshot(
            tool: tool, primaryUsedPct: primaryUsed,
            primaryResetsAt: primaryResetMinutes.map { now.addingTimeInterval($0 * 60) },
            primaryWindowSeconds: primaryUsed == nil ? nil : 18_000,
            secondaryUsedPct: weeklyUsed,
            secondaryResetsAt: weeklyUsed == nil ? nil : now.addingTimeInterval(weekLeft),
            rateLimitReached: rateLimited, extraUsage: tool == .claude ? .disabled : nil,
            monthlyLimit: monthly
                ? MonthlyLimit(limitAmount: 40_000, usedAmount: 9_000, remainingPercent: 78,
                               resetsAt: now.addingTimeInterval(10 * day),
                               unit: .money(currency: "USD", exponent: 2))
                : nil,
            planType: tool == .claude ? "max" : "pro")
    }

    /// A seven-day primary and nothing else — the weekly-only Codex plan.
    private func weeklyOnly(used: Double, left: TimeInterval) -> QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: used,
                      primaryResetsAt: now.addingTimeInterval(left),
                      primaryWindowSeconds: QuotaSnapshot.weeklyPrimarySeconds,
                      secondaryUsedPct: nil, secondaryResetsAt: nil,
                      rateLimitReached: false, extraUsage: nil, planType: "pro")
    }

    private func forecast(_ tool: Tool = .claude, runway: Double? = 400,
                          burn: Double? = 0.1) -> Forecast {
        Forecast(tool: tool, tier: .fullRunway, runwayMinutes: runway, burnRatePerMin: burn,
                 isEstimate: false, pollCount: 10)
    }

    private struct Surfaces {
        let bar: ToolMenuBarDisplay
        let header: HeaderSection?
        let rows: [OtherLimitRow]
        func row(_ id: AccountLimitID) -> OtherLimitRow? { rows.first { $0.id == id } }
    }

    private func surfaces(_ s: QuotaSnapshot, state: AppState, forecast f: Forecast? = nil,
                          staleAsOf: Date? = nil, pollAsOf: Date? = nil,
                          freezeReason: AdapterHealth? = nil)
        -> Surfaces {
        let fc = f ?? forecast(s.tool)
        let bar = staleAsOf == nil
            ? DisplayFormatter.toolMenuBar(tool: s.tool, state: state, snapshot: s, forecast: fc,
                                           now: now)
            : DisplayFormatter.staleMenuBar(tool: s.tool, state: state, snapshot: s, now: now)
        switch s.tool {
        case .claude:
            let c = DisplayFormatter.claude(state: state, snapshot: s,
                                            forecast: staleAsOf == nil ? fc : nil,
                                            staleAsOf: staleAsOf, pollAsOf: pollAsOf,
                                            freezeReason: freezeReason, now: now)
            return Surfaces(bar: bar, header: c.header, rows: c.otherLimits?.rows ?? [])
        case .codex:
            let c = DisplayFormatter.codex(state: state, snapshot: s,
                                           forecast: staleAsOf == nil ? fc : nil,
                                           staleAsOf: staleAsOf, pollAsOf: pollAsOf,
                                           freezeReason: freezeReason, now: now)
            return Surfaces(bar: bar, header: c.header, rows: c.otherLimits?.rows ?? [])
        }
    }

    // MARK: The weekly leads (R4–R7)

    /// Amber, over a populated five-hour window: the bar's slot is `wk30%`, the popover leads
    /// with the weekly in amber, no strip, and the five-hour stays a row with its reset.
    func testAnAmberWeeklyLeadsOverAPopulatedFiveHourWindow() {
        for tool in Tool.allCases {
            let s = reading(tool: tool, weeklyUsed: 70)
            let x = surfaces(s, state: .limitAheadOfPace)
            XCTAssertEqual(x.bar.timeSlot, "wk30%", "\(tool)")
            XCTAssertEqual(x.bar.percentTone, .plain, "\(tool): the amber slot keeps its own ink")
            XCTAssertEqual(x.header?.limit?.id, .secondaryWindow, "\(tool)")
            XCTAssertEqual(x.header?.limitCaption, "Weekly quota left", "\(tool)")
            XCTAssertEqual(x.header?.heroText, "30%", "\(tool)")
            XCTAssertEqual(x.header?.verdict?.line1,
                           "At this week’s pace, it will run out before reset.", "\(tool)")
            XCTAssertTrue(x.header?.verdict?.line2?.hasPrefix("Resets ") == true
            && x.header?.verdict?.line2?.hasSuffix(" · in 4 days") == true, "\(tool)")
            XCTAssertEqual(x.header?.verdict?.colour, .amber, "\(tool)")
            XCTAssertEqual(x.header?.heroCue, .amber, "\(tool)")
            XCTAssertNil(x.header?.longLimitStrip, "\(tool)")
            XCTAssertEqual(x.header?.heroLive?.text?.contains("of the week used"), true, "\(tool)")
            let five = x.row(.primaryWindow)
            XCTAssertEqual(five?.value, "60% left", "\(tool)")
            XCTAssertEqual(five?.cue, .green, "\(tool): a measured reset-first window")
            XCTAssertEqual(five?.reset,
                           "resets \(Fmt.clockDay(s.primaryResetsAt!, from: now))", "\(tool)")
        }
    }

    /// No five-hour reading means no `wk30%` slot to own, so an amber weekly does not lead —
    /// and an absent five-hour reading creates no row.
    func testAnAmberWeeklyDoesNotLeadWithoutAFiveHourReading() {
        let s = reading(primaryUsed: nil, primaryResetMinutes: nil, weeklyUsed: 70)
        let x = surfaces(s, state: .nullWindow)
        XCTAssertNotEqual(x.header?.selection.heroReason, .weeklyLead(.aheadOfPace))
        XCTAssertNil(x.row(.primaryWindow))
    }

    /// Red, over a missing five-hour window, with and without a monthly pool: the bar holds
    /// `⚠wk 9%` in red and the popover leads with the weekly — never `No active session` and
    /// never the monthly balance. No `5-hour` row appears for the absent reading.
    func testARedWeeklyLeadsOverAMissingFiveHourWithAndWithoutAMonthlyPool() {
        for monthly in [false, true] {
            let s = reading(primaryUsed: nil, primaryResetMinutes: nil, weeklyUsed: 91,
                            monthly: monthly)
            let x = surfaces(s, state: .limitNearlySpent)
            XCTAssertEqual(x.bar.fullString, "CL ⚠wk 9% ↻4d", "monthly \(monthly)")
            XCTAssertEqual(x.bar.percentTone, .alert, "monthly \(monthly)")
            XCTAssertEqual(x.header?.limit?.id, .secondaryWindow, "monthly \(monthly)")
            XCTAssertEqual(x.header?.verdict?.line1,
                           "Nearly spent. At this week’s pace, it will run out early.",
                           "monthly \(monthly)")
            XCTAssertEqual(x.header?.verdict?.colour, .red, "monthly \(monthly)")
            XCTAssertNil(x.row(.primaryWindow), "monthly \(monthly)")
            XCTAssertNil(x.row(.secondaryWindow), "monthly \(monthly)")
        }
    }

    /// Blocked, with and without a monthly pool and a five-hour window: `⚠wk 0%` in red, the
    /// weekly hero, `Weekly quota exhausted.` over `Resets in 3 days`. A reported five-hour
    /// window stays as the muted row blocked by the weekly, with its figure and its reset, and its
    /// hover carries the definition and figures only.
    func testABlockedWeeklyLeadsAndTheFiveHourIsTheMutedBlockedRow() {
        for (primary, monthly) in [(false, false), (false, true), (true, false)] {
            let s = reading(primaryUsed: primary ? 70 : nil,
                            primaryResetMinutes: primary ? 120 : nil,
                            weeklyUsed: 100, weekLeft: 3 * day, rateLimited: true,
                            monthly: monthly)
            let readAt = now.addingTimeInterval(-90)
            let x = surfaces(s, state: .overQuota, pollAsOf: readAt)
            let label = "primary \(primary), monthly \(monthly)"
            XCTAssertEqual(x.bar.fullString, "CL ⚠wk 0% ↻3d", label)
            XCTAssertEqual(x.bar.percentTone, .alert, label)
            XCTAssertEqual(x.header?.limit?.id, .secondaryWindow, label)
            XCTAssertEqual(x.header?.verdict?.line1, "Weekly quota exhausted.", label)
            XCTAssertEqual(x.header?.verdict?.line2, "Resets in 3 days", label)
            XCTAssertEqual(x.header?.heroCue, .red, label)
            let five = x.row(.primaryWindow)
            if primary {
                XCTAssertEqual(five?.isBlocked, true, label)
                XCTAssertEqual(five?.value, "30% left · blocked by the weekly", label)
                XCTAssertNil(five?.cue, label)
                XCTAssertNotNil(five?.reset, label)
                XCTAssertNil(five?.explanationLive, "\(label): no present-tense claim")
                XCTAssertEqual(five?.explanationBridge?.text,
                               "*30% left · 70% used* · at \(Fmt.clockPastInSentence(readAt, from: now))",
                               label)
            } else {
                XCTAssertNil(five, label)
            }
        }
    }

    /// The confirmed weekly block survives a stale reading, and so does its effect on the
    /// five-hour row: still muted and marked blocked by the weekly, with its figure and reset,
    /// never a green `60%` — and its hover dated from the reading.
    func testAStaleWeeklyBlockKeepsTheFiveHourRowBlocked() {
        let s = reading(primaryUsed: 40, primaryResetMinutes: 200, weeklyUsed: 100,
                        weekLeft: 3 * day, rateLimited: true)
        let asOf = now.addingTimeInterval(-40 * 60)
        let x = surfaces(s, state: .overQuota, staleAsOf: asOf)
        XCTAssertEqual(x.header?.verdict?.line1, "Weekly quota exhausted.")
        let five = x.row(.primaryWindow)
        XCTAssertEqual(five?.isBlocked, true)
        XCTAssertEqual(five?.value, "60% left · blocked by the weekly")
        XCTAssertNil(five?.cue)
        XCTAssertNotNil(five?.reset)
        XCTAssertNil(five?.explanationLive)
        XCTAssertEqual(five?.explanationBridge?.text,
                       "*60% left · 40% used* · at \(Fmt.clockPastInSentence(asOf, from: now))")
    }

    /// The five-hour's red keeps it on top: At risk takes the slot back with its runway, and
    /// the red weekly is a red row underneath, not a strip.
    func testAFiveHourRedKeepsTheFiveHourOverARedWeekly() {
        for tool in Tool.allCases {
            let s = reading(tool: tool, primaryUsed: 80, weeklyUsed: 91)
            let x = surfaces(s, state: .atRisk, forecast: forecast(tool, runway: 20, burn: 1))
            XCTAssertEqual(x.bar.timeSlot, "◔~20m", "\(tool)")
            XCTAssertEqual(x.bar.timeSlotTone, .runway, "\(tool)")
            XCTAssertEqual(x.bar.percentTone, .plain, "\(tool)")
            XCTAssertEqual(x.header?.limit?.id, .primaryWindow, "\(tool)")
            XCTAssertTrue(x.header?.verdict?.line1.hasPrefix("Won't make it") == true,
                          x.header?.verdict?.line1 ?? "—")
            XCTAssertNil(x.header?.longLimitStrip, "\(tool)")
            let weekly = x.row(.secondaryWindow)
            XCTAssertEqual(weekly?.cue, .red, "\(tool)")
            // The weekly's hover must not claim it leads while the five-hour does: the card
            // names the five-hour's priority.
            XCTAssertEqual(weekly?.explanation, .secondaryWindow, "\(tool)")
            let card = ExplanationRegistry.card(.secondaryWindow, tool: tool) ?? ""
            XCTAssertTrue(card.contains("it leads while the menu bar shows it"), card)
        }
    }

    /// An urgent runway beside an amber weekly: the runway takes the slot, and with it the
    /// popover — the five-hour stays the hero, the weekly an amber row.
    func testAnUrgentRunwayKeepsTheFiveHourOverAnAmberWeekly() {
        let s = reading(primaryUsed: 80, weeklyUsed: 70)
        let x = surfaces(s, state: .elevated, forecast: forecast(runway: 39, burn: 1))
        XCTAssertEqual(x.bar.timeSlot, "◔~39m")
        XCTAssertEqual(x.bar.timeSlotTone, .runway)
        XCTAssertEqual(x.bar.dot, .amber, "the runway's ink is this dot's colour")
        XCTAssertEqual(x.header?.limit?.id, .primaryWindow)
        XCTAssertEqual(x.row(.secondaryWindow)?.cue, .amber)
        assertWeeklyHoverTiesTheLeadToTheBar(x, tool: .claude)
    }

    /// The weekly row's hover under another warning owner: the card says the weekly leads while
    /// the menu bar shows it — true here, where the bar shows something else — and makes no
    /// claim about the five-hour being urgent.
    private func assertWeeklyHoverTiesTheLeadToTheBar(_ x: Surfaces, tool: Tool,
                                                      file: StaticString = #filePath,
                                                      line: UInt = #line) {
        XCTAssertFalse(x.bar.fullString.contains("wk"), x.bar.fullString, file: file, line: line)
        XCTAssertEqual(x.row(.secondaryWindow)?.explanation, .secondaryWindow,
                       file: file, line: line)
        let card = ExplanationRegistry.card(.secondaryWindow, tool: tool) ?? ""
        XCTAssertTrue(card.contains("it leads while the menu bar shows it"), card,
                      file: file, line: line)
        XCTAssertFalse(card.contains("urgent"), card, file: file, line: line)
    }

    /// The colour review's case: 70 % used, its reset 120 minutes out, a ten-minute runway,
    /// under a red weekly. The weekly leads; the five-hour row is amber, with its reset — not
    /// green, which the threshold alone would have said.
    func testTheFiveHourRowIsAmberWhenItRunsOutBeforeItsReset() {
        let s = reading(primaryUsed: 70, weeklyUsed: 91)
        let x = surfaces(s, state: .limitNearlySpent, forecast: forecast(runway: 10, burn: 3))
        XCTAssertEqual(x.header?.limit?.id, .secondaryWindow)
        let five = x.row(.primaryWindow)
        XCTAssertEqual(five?.cue, .amber)
        XCTAssertEqual(five?.reset, "resets \(Fmt.clockDay(s.primaryResetsAt!, from: now))")
        // Where the threshold alone says green, the assessment still says amber: 55 % used
        // with three hours to go, ahead of the window's pace, and ten minutes of runway.
        XCTAssertEqual(Fmt.thresholdDot(55), .green, "the threshold rule's own reading")
        let quiet = surfaces(reading(primaryUsed: 55, primaryResetMinutes: 180, weeklyUsed: 91),
                             state: .limitNearlySpent, forecast: forecast(runway: 10, burn: 3))
        XCTAssertEqual(quiet.row(.primaryWindow)?.cue, .amber)
        // The reset comes first on measured evidence: green, whatever the threshold says —
        // 88 % used, thirty minutes to go, two hours of runway. The banner says "fine" too.
        XCTAssertEqual(Fmt.thresholdDot(88), .red, "the threshold rule's own reading")
        let late = surfaces(reading(primaryUsed: 88, primaryResetMinutes: 30, weeklyUsed: 91),
                            state: .limitNearlySpent, forecast: forecast(runway: 120, burn: 0.1))
        XCTAssertEqual(late.row(.primaryWindow)?.cue, .green)
        // The same 88 % with no measured runway: the outlook is unknown, so the row is
        // neutral grey — not the threshold's red.
        let lateUnmeasured = surfaces(reading(primaryUsed: 88, primaryResetMinutes: 30,
                                              weeklyUsed: 91),
                                      state: .limitNearlySpent,
                                      forecast: forecast(runway: nil, burn: nil))
        XCTAssertEqual(lateUnmeasured.row(.primaryWindow)?.cue, .grey)
        // No burn measured yet: nothing says it has room, so no green.
        let unmeasured = surfaces(reading(primaryUsed: 40, weeklyUsed: 91),
                                  state: .limitNearlySpent,
                                  forecast: forecast(runway: nil, burn: nil))
        XCTAssertEqual(unmeasured.row(.primaryWindow)?.cue, .grey)
    }

    // MARK: The weekly-only plan (D1, M4, M5)

    /// The weekly-only plan keeps its ordinary string in ordinary ink: `CX 9% ↻4d`, never the
    /// `⚠wk` prefix, with the dot following the weekly tier — red past the line, amber ahead
    /// of the week.
    func testAWeeklyOnlyPlanKeepsItsOrdinaryStringAndInk() {
        let red = surfaces(weeklyOnly(used: 91, left: 4 * day), state: .limitNearlySpent)
        XCTAssertEqual(red.bar.fullString, "CX 9% ↻4d")
        XCTAssertEqual(red.bar.percentTone, .plain)
        XCTAssertEqual(red.bar.timeSlotTone, .plain)
        XCTAssertEqual(red.bar.dot, .red)
        XCTAssertEqual(red.header?.limit?.id, .primaryWindow)

        let amber = surfaces(weeklyOnly(used: 85, left: 39 * 3600), state: .limitAheadOfPace)
        XCTAssertTrue(amber.bar.fullString.hasPrefix("CX 15% ↻39h"), amber.bar.fullString)
        XCTAssertEqual(amber.bar.percentTone, .plain)
        XCTAssertEqual(amber.bar.dot, .amber)
    }

    /// The weekly-only popover speaks about the week in the week's own colour: the number, the
    /// meter and the verdict follow the primary weekly's tier, and the verdict's line 2 is the
    /// time to its reset — never a green five-hour sentence under a red tab.
    func testAWeeklyOnlyPopoverTakesTheWeeksColourVerdictAndReset() {
        let red = surfaces(weeklyOnly(used: 91, left: 4 * day), state: .limitNearlySpent)
        XCTAssertEqual(red.header?.limit?.id, .primaryWindow)
        XCTAssertEqual(red.header?.selection.heroReason, .weeklyLead(.nearlySpent))
        XCTAssertEqual(red.header?.heroCue, .red)
        XCTAssertEqual(red.header?.verdict?.line1,
                       "Nearly spent. At this week’s pace, it will run out early.")
        XCTAssertEqual(red.header?.verdict?.colour, .red)
        XCTAssertTrue(red.header?.verdict?.line2?.hasPrefix("Resets ") == true
            && red.header?.verdict?.line2?.hasSuffix(" · in 4 days") == true)
        XCTAssertFalse(red.header?.heroDetails.contains { $0.text.hasPrefix("resets in") } ?? true,
                       "the reset is stated once")

        let amber = surfaces(weeklyOnly(used: 85, left: 39 * 3600), state: .limitAheadOfPace)
        XCTAssertEqual(amber.header?.selection.heroReason, .weeklyLead(.aheadOfPace))
        XCTAssertEqual(amber.header?.heroCue, .amber)
        XCTAssertEqual(amber.header?.verdict?.line1,
                       "At this week’s pace, it will run out before reset.")
        XCTAssertEqual(amber.header?.verdict?.colour, .amber)
        XCTAssertTrue(amber.header?.verdict?.line2?.hasPrefix("Resets ") == true
            && amber.header?.verdict?.line2?.hasSuffix(" · in 39h 0m") == true)
    }

    /// At risk is not a long-limit rank, so on a weekly-only plan its runway verdict still
    /// leads, and the bar keeps its runway.
    func testAWeeklyOnlyAtRiskKeepsItsRunwayVerdict() {
        let x = surfaces(weeklyOnly(used: 91, left: 4 * day), state: .atRisk,
                         forecast: forecast(.codex, runway: 20, burn: 1))
        XCTAssertEqual(x.bar.timeSlot, "◔~20m")
        XCTAssertEqual(x.header?.selection.heroReason, .stateWarning)
        XCTAssertTrue(x.header?.verdict?.line1.hasPrefix("Won't make it") == true,
                      x.header?.verdict?.line1 ?? "—")
    }

    // MARK: One warning owner

    /// A Codex seven-day primary and a monthly pool, both red: the bar and the popover name
    /// the same limit whichever reset is nearer. The weekly winning keeps its ordinary
    /// `CX 9% ↻4d` and leads the popover with no strip; the monthly winning holds `⚠mo` and
    /// takes the strip, while the week keeps its own red on the hero.
    /// A Codex weekly-only plan's week at 91 % used beside a red monthly pool at 95 %.
    private func codex(weekLeft: TimeInterval, monthLeft: TimeInterval) -> QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: 91,
                      primaryResetsAt: now.addingTimeInterval(weekLeft),
                      primaryWindowSeconds: QuotaSnapshot.weeklyPrimarySeconds,
                      secondaryUsedPct: nil, secondaryResetsAt: nil,
                      rateLimitReached: false, extraUsage: nil,
                      monthlyLimit: MonthlyLimit(limitAmount: 1_000, usedAmount: 950,
                                                 remainingPercent: 5,
                                                 resetsAt: now.addingTimeInterval(monthLeft),
                                                 unit: .credits),
                      planType: "pro")
    }

    func testABarAndPopoverNameOneRedLimitWhicheverResetIsNearer() {
        let weekFirst = codex(weekLeft: 4 * day, monthLeft: 15 * day)
        XCTAssertEqual(weekFirst.rankedLongLimit(now: now)?.limit, .primary)
        let a = surfaces(weekFirst, state: .limitNearlySpent)
        XCTAssertEqual(a.bar.fullString, "CX 9% ↻4d")
        XCTAssertEqual(a.bar.percentTone, .plain)
        XCTAssertEqual(a.header?.selection.heroReason, .weeklyLead(.nearlySpent))
        XCTAssertEqual(a.header?.heroCue, .red)
        XCTAssertNil(a.header?.longLimitStrip)
        XCTAssertTrue(a.row(.monthly)?.value.contains("nearly reached") == true,
                      a.row(.monthly)?.value ?? "—")

        let monthFirst = codex(weekLeft: 6 * day, monthLeft: 3 * day)
        XCTAssertEqual(monthFirst.rankedLongLimit(now: now)?.limit, .monthly)
        XCTAssertEqual(monthFirst.primaryWeeklyAssessment(now: now)?.tier, .nearlySpent)
        let b = surfaces(monthFirst, state: .limitNearlySpent)
        XCTAssertTrue(b.bar.fullString.hasPrefix("CX ⚠mo 5%"), b.bar.fullString)
        XCTAssertEqual(b.header?.longLimitStrip?.limitID, .monthly)
        XCTAssertNotEqual(b.header?.selection.heroReason, .weeklyLead(.nearlySpent))
        XCTAssertEqual(b.header?.heroCue, .red, "the week in the hero keeps its own red")
        // Its verdict is its **current** tier — never the held row's "safe if this pace holds"
        // for a week that is nearly spent now.
        XCTAssertEqual(b.header?.verdict?.line1,
                       "Nearly spent. At this week’s pace, it will run out early.")
        XCTAssertEqual(b.header?.verdict?.colour, .red)
        XCTAssertTrue(b.header?.verdict?.line2?.hasPrefix("Resets ") == true
            && b.header?.verdict?.line2?.hasSuffix(" · in 6 days") == true)
        XCTAssertFalse(b.header?.verdict?.line1.contains("safe") == true)
        // The reset is stated once: the verdict's, with no second line under it.
        let details = b.header?.heroDetails.map(\.text) ?? []
        XCTAssertFalse(details.contains { $0.localizedCaseInsensitiveContains("reset") },
                       "\(details)")
    }

    /// The winning week holds its ordinary `CX 9% ↻4d`, and the **published** menu keeps it
    /// through every reminder phase: no seven-second `CX ⚠mo 5%` in its place while the popover
    /// leads with the week.
    @MainActor
    func testTheWinningWeekStaysInThePublishedMenuThroughTheReminderPhase() {
        let s = codex(weekLeft: 4 * day, monthLeft: 15 * day)
        let menu = DisplayFormatter.toolMenuBar(tool: .codex, state: .limitNearlySpent,
                                                snapshot: s, forecast: forecast(.codex), now: now)
        XCTAssertEqual(menu.fullString, "CX 9% ↻4d")
        XCTAssertTrue(menu.reminders.isEmpty, "\(menu.reminders)")
        let vm = AppViewModel()
        var clock = now
        vm.clock = { clock }
        vm.reminderEpisodesSeeded(tool: .codex)
        vm.apply(tool: .codex, snapshot: s, forecast: forecast(.codex), state: .limitNearlySpent,
                 now: now)
        for second in stride(from: 0, through: 3600, by: 5) {
            clock = now.addingTimeInterval(Double(second))
            vm.advanceReminderPhase(now: clock)
            let text = vm.menuBarRender.lines.first { $0.steady.hasPrefix("CX") }?.text ?? ""
            XCTAssertEqual(text, "CX 9% ↻4d", "at \(second)s")
            if text != "CX 9% ↻4d" { break }
        }
        XCTAssertEqual(vm.codexState.header?.selection.heroReason, .weeklyLead(.nearlySpent))
    }

    // MARK: Runway priority

    /// A seven-day primary at 80 % used with four days left, its calendar tier amber, and a
    /// 20-minute runway: the engine selects At risk and the bar shows red `◔~20m`. The popover's
    /// number, meter and runway verdict are the same red — not the weekly's amber.
    func testAnAtRiskRunwayOnASevenDayPrimaryIsRedLikeTheBar() {
        let s = weeklyOnly(used: 80, left: 4 * day)
        XCTAssertEqual(s.primaryWeeklyAssessment(now: now)?.tier, .aheadOfPace)
        let x = surfaces(s, state: .atRisk, forecast: forecast(.codex, runway: 20, burn: 1))
        XCTAssertEqual(x.bar.timeSlot, "◔~20m")
        XCTAssertEqual(x.bar.dot, .red)
        XCTAssertEqual(x.header?.selection.heroReason, .stateWarning)
        XCTAssertEqual(x.header?.heroCue, .red)
        XCTAssertEqual(x.header?.verdict?.colour, .red)
        XCTAssertTrue(x.header?.verdict?.line1.hasPrefix("Won't make it") == true,
                      x.header?.verdict?.line1 ?? "—")
        assertWeekPaceHover(x, elapsed: "43", pace: "over pace")
    }

    /// The hero hover on a seven-day primary keeps the long-window pace wording, from the
    /// decision's calendar position: three days into a seven-day week is 43 % gone.
    private func assertWeekPaceHover(_ x: Surfaces, elapsed: String, pace: String,
                                     file: StaticString = #filePath, line: UInt = #line) {
        let hover = x.header?.heroLive?.text ?? "—"
        XCTAssertTrue(hover.contains("\(elapsed)%"), hover, file: file, line: line)
        XCTAssertTrue(hover.contains("week"), hover, file: file, line: line)
        XCTAssertTrue(hover.contains(pace), hover, file: file, line: line)
    }

    /// The same plan at 70 % with a fast-burn spike and a 20-minute runway: the bar shows the
    /// runway, and the popover keeps the 20-minute estimate rather than the weekly pace sentence.
    func testAFastBurnRunwayOnASevenDayPrimaryKeepsItsEstimate() {
        let s = weeklyOnly(used: 70, left: 4 * day)
        XCTAssertEqual(s.primaryWeeklyAssessment(now: now)?.tier, .aheadOfPace)
        let x = surfaces(s, state: .fastBurnSpike, forecast: forecast(.codex, runway: 20, burn: 1))
        XCTAssertEqual(x.bar.timeSlot, "◔~20m")
        XCTAssertNotEqual(x.header?.selection.heroReason, .weeklyLead(.aheadOfPace))
        let line1 = x.header?.verdict?.line1 ?? "—"
        XCTAssertTrue(line1.hasPrefix("Won't make it"), line1)
        XCTAssertTrue(line1.contains("20m"), line1)
        XCTAssertFalse(line1.contains("week"), line1)
        XCTAssertEqual(x.header?.heroCue, x.bar.dot, "the hero's colour is the bar's")
        assertWeekPaceHover(x, elapsed: "43", pace: "over pace")
    }

    /// The hover reads the decision's calendar position, not the render's clock: a popover
    /// re-rendered later under the same assessment time states the same pace.
    func testTheWeekPaceHoverReadsTheReadingsAssessmentTime() {
        let s = weeklyOnly(used: 80, left: 4 * day)
        let f = forecast(.codex, runway: 20, burn: 1)
        let decision = DisplayFormatter.displayDecision(state: .atRisk, snapshot: s, forecast: f,
                                                        now: now)
        let later = now.addingTimeInterval(day)
        let c = DisplayFormatter.$assessmentTime.withValue(now) {
            DisplayFormatter.codex(state: .atRisk, snapshot: s, forecast: f, decision: decision,
                                   now: later)
        }
        let hover = c.header?.heroLive?.text ?? "—"
        XCTAssertTrue(hover.contains("43%"), hover)
        XCTAssertFalse(hover.contains("57%"), hover)
    }

    /// A monthly that resets between the poll and a reopen: the popover drops its row **and**
    /// the strip the retained decision was drawn with, and nothing else names the old month.
    @MainActor
    func testAMonthlyThatResetBeforeTheReopenLeavesNoStrip() {
        let s = QuotaSnapshot(tool: .codex, primaryUsedPct: 30,
                              primaryResetsAt: now.addingTimeInterval(7200),
                              primaryWindowSeconds: 18_000, secondaryUsedPct: 20,
                              secondaryResetsAt: now.addingTimeInterval(4 * day),
                              rateLimitReached: false, extraUsage: nil,
                              monthlyLimit: MonthlyLimit(limitAmount: 1_000, usedAmount: 950,
                                                         remainingPercent: 5,
                                                         resetsAt: now.addingTimeInterval(20),
                                                         unit: .credits),
                              planType: "pro")
        let vm = AppViewModel()
        vm.clock = { self.now }
        vm.apply(tool: .codex, snapshot: s, forecast: forecast(.codex), state: .limitNearlySpent,
                 now: now)
        XCTAssertEqual(vm.codexState.header?.longLimitStrip?.limitID, .monthly, "before the reset")
        XCTAssertNotNil(vm.codexState.otherLimits?.rows.first { $0.id == .monthly })

        vm.refreshFreshness(now: now.addingTimeInterval(90))
        XCTAssertNil(vm.codexState.otherLimits?.rows.first { $0.id == .monthly }, "the row goes")
        XCTAssertNil(vm.codexState.header?.longLimitStrip, "and the strip with it")
        XCTAssertNil(vm.codexState.header?.selection.decision?.monthly)
        XCTAssertNil(vm.codexState.header?.selection.decision?.rankedWarning)
    }

    /// The reminder entries are the decision's own assessments: an amber weekly beside an
    /// amber monthly reminds with exactly the monthly the decision ranked.
    func testTheReminderEntriesAreTheDecisionsAssessments() {
        let s = QuotaSnapshot(tool: .claude, primaryUsedPct: 30,
                              primaryResetsAt: now.addingTimeInterval(7200),
                              primaryWindowSeconds: 18_000, secondaryUsedPct: 70,
                              secondaryResetsAt: now.addingTimeInterval(4 * day),
                              rateLimitReached: false, extraUsage: .disabled,
                              monthlyLimit: MonthlyLimit(limitAmount: 40_000, usedAmount: 30_000,
                                                         remainingPercent: 25,
                                                         resetsAt: now.addingTimeInterval(15 * day),
                                                         unit: .money(currency: "USD", exponent: 2)),
                              planType: "max")
        let decision = DisplayFormatter.displayDecision(state: .limitAheadOfPace, snapshot: s,
                                                        forecast: forecast(), now: now)
        XCTAssertTrue(decision.monthlyMayRemind)
        let bar = DisplayFormatter.toolMenuBar(tool: .claude, state: .limitAheadOfPace,
                                               snapshot: s, forecast: forecast(),
                                               decision: decision, now: now)
        guard case let .live(statuses) = bar.longLimits else {
            return XCTFail("\(bar.longLimits)")
        }
        XCTAssertEqual(statuses.map(\.limit), decision.elevatedLongLimits.map(\.limit))
        XCTAssertEqual(statuses.map(\.tier), decision.elevatedLongLimits.map(\.tier))
        XCTAssertEqual(statuses.compactMap(\.reminderText).count, 1)
        XCTAssertTrue(statuses.first { $0.limit == .monthly }?.reminderText?.contains("⚠mo") == true)
    }

    // MARK: One decision, every surface

    /// Every collision this round found, built from **one** decision handed to the bar and the
    /// popover alike: the bar, the hero, its verdict, the strip, the rows and the hover all name
    /// the same winning limit.
    func testEveryCollisionNamesOneWinnerOnEverySurface() {
        let monthlyAmber = MonthlyLimit(limitAmount: 40_000, usedAmount: 30_000,
                                        remainingPercent: 25,
                                        resetsAt: now.addingTimeInterval(15 * day),
                                        unit: .money(currency: "USD", exponent: 2))
        let monthlyRed = MonthlyLimit(limitAmount: 40_000, usedAmount: 38_000,
                                      remainingPercent: 5,
                                      resetsAt: now.addingTimeInterval(15 * day),
                                      unit: .money(currency: "USD", exponent: 2))
        func claude(weekly: Double, monthly: MonthlyLimit?, primary: Double = 30) -> QuotaSnapshot {
            QuotaSnapshot(tool: .claude, primaryUsedPct: primary,
                          primaryResetsAt: now.addingTimeInterval(7200),
                          primaryWindowSeconds: 18_000, secondaryUsedPct: weekly,
                          secondaryResetsAt: now.addingTimeInterval(4 * day),
                          rateLimitReached: false, extraUsage: .disabled,
                          monthlyLimit: monthly, planType: "max")
        }
        enum Winner { case fiveHour, weekly, primaryWeek, monthly }
        let cases: [(String, QuotaSnapshot, AppState, Forecast, Winner)] = [
            ("weekly-only red week, nearer reset", codex(weekLeft: 4 * day, monthLeft: 15 * day),
             .limitNearlySpent, forecast(.codex), .primaryWeek),
            ("weekly-only red week, monthly nearer", codex(weekLeft: 6 * day, monthLeft: 3 * day),
             .limitNearlySpent, forecast(.codex), .monthly),
            ("red weekly, amber monthly", claude(weekly: 91, monthly: monthlyAmber),
             .limitNearlySpent, forecast(), .weekly),
            ("red monthly, amber weekly", claude(weekly: 70, monthly: monthlyRed),
             .limitNearlySpent, forecast(), .monthly),
            ("urgent runway, amber weekly", claude(weekly: 70, monthly: nil, primary: 80),
             .elevated, forecast(runway: 39, burn: 1), .fiveHour),
            ("At risk, red weekly", claude(weekly: 91, monthly: nil, primary: 80),
             .atRisk, forecast(runway: 20, burn: 1), .fiveHour),
            ("At risk on a seven-day primary", weeklyOnly(used: 80, left: 4 * day),
             .atRisk, forecast(.codex, runway: 20, burn: 1), .fiveHour),
            ("fast burn on a seven-day primary", weeklyOnly(used: 70, left: 4 * day),
             .fastBurnSpike, forecast(.codex, runway: 20, burn: 1), .fiveHour),
        ]
        for (name, s, state, f, winner) in cases {
            let decision = DisplayFormatter.displayDecision(state: state, snapshot: s, forecast: f,
                                                            now: now)
            let bar = DisplayFormatter.toolMenuBar(tool: s.tool, state: state, snapshot: s,
                                                   forecast: f, decision: decision, now: now)
            let header: HeaderSection?
            let rows: [OtherLimitRow]
            switch s.tool {
            case .claude:
                let c = DisplayFormatter.claude(state: state, snapshot: s, forecast: f,
                                                decision: decision, now: now)
                (header, rows) = (c.header, c.otherLimits?.rows ?? [])
            case .codex:
                let c = DisplayFormatter.codex(state: state, snapshot: s, forecast: f,
                                               decision: decision, now: now)
                (header, rows) = (c.header, c.otherLimits?.rows ?? [])
            }
            XCTAssertEqual(header?.selection.decision, decision, "\(name): the same value")
            let reasonIsLead: Bool = {
                if case .weeklyLead = header?.selection.heroReason { return true }
                return false
            }()
            switch winner {
            case .fiveHour:
                XCTAssertEqual(decision.owner, .fiveHour, name)
                XCTAssertTrue(bar.timeSlot?.hasPrefix("◔") == true, "\(name): \(bar.fullString)")
                XCTAssertEqual(header?.limit?.id, .primaryWindow, name)
                XCTAssertFalse(reasonIsLead, name)
                XCTAssertEqual(header?.heroCue, bar.dot, "\(name): the hero wears the bar's colour")
                XCTAssertTrue(header?.verdict?.line1.hasPrefix("Won't make it") == true,
                              "\(name): \(header?.verdict?.line1 ?? "—")")
                XCTAssertTrue(bar.reminders.isEmpty, "\(name): \(bar.reminders)")
                if s.primaryIsWeekly {
                    let hover = header?.heroLive?.text ?? "—"
                    XCTAssertTrue(hover.contains("43%") && hover.contains("over pace"),
                                  "\(name): \(hover)")
                }
            case .weekly:
                XCTAssertTrue(bar.percentText.hasPrefix("⚠wk"), "\(name): \(bar.fullString)")
                XCTAssertEqual(header?.limit?.id, .secondaryWindow, name)
                XCTAssertEqual(header?.heroExplanation, .secondaryWindow, "\(name): the hover")
                XCTAssertNil(header?.longLimitStrip, name)
                XCTAssertNil(rows.first { $0.id == .secondaryWindow }, name)
                XCTAssertTrue(bar.reminders.isEmpty, "\(name): \(bar.reminders)")
            case .primaryWeek:
                XCTAssertFalse(bar.percentText.contains("⚠"), "\(name): \(bar.fullString)")
                XCTAssertEqual(header?.limit?.id, .primaryWindow, name)
                XCTAssertTrue(reasonIsLead, name)
                XCTAssertNil(header?.longLimitStrip, name)
                XCTAssertTrue(bar.reminders.isEmpty, "\(name): \(bar.reminders)")
            case .monthly:
                XCTAssertTrue(bar.percentText.hasPrefix("⚠mo"), "\(name): \(bar.fullString)")
                XCTAssertEqual(header?.longLimitStrip?.limitID, .monthly, name)
                XCTAssertEqual(rows.first { $0.id == .monthly }?.isHighlighted, true, name)
                XCTAssertFalse(reasonIsLead, name)
                if let weekly = rows.first(where: { $0.id == .secondaryWindow }) {
                    // The weekly row's hover ties its lead to the bar, which shows the monthly.
                    XCTAssertEqual(weekly.explanation, .secondaryWindow, name)
                    XCTAssertTrue((ExplanationRegistry.card(.secondaryWindow, tool: s.tool) ?? "")
                        .contains("while the menu bar shows it"), name)
                }
            }
        }
    }

    /// A monthly rollover under a held red: a seven-day primary at 20 % used with three days
    /// left, beside a monthly pool at 95 % that refills. The production state engine holds the
    /// monthly's red for its calmer polls, but every current limit is on pace — so nothing owns
    /// a warning, and the popover never claims the on-pace week will run out.
    func testAMonthlyRolloverHoldClaimsNoWeeklyWarning() async {
        let engine = StateEngine()
        let fc = forecast(.codex, runway: 600, burn: 0.05)
        func frame(monthlyUsed: Double, monthLeft: TimeInterval, at t: Date) -> QuotaSnapshot {
            QuotaSnapshot(tool: .codex, primaryUsedPct: 20,
                          primaryResetsAt: now.addingTimeInterval(3 * day),
                          primaryWindowSeconds: QuotaSnapshot.weeklyPrimarySeconds,
                          secondaryUsedPct: nil, secondaryResetsAt: nil,
                          rateLimitReached: false, extraUsage: nil,
                          monthlyLimit: MonthlyLimit(
                            limitAmount: 1_000, usedAmount: 10 * monthlyUsed,
                            remainingPercent: Int(100 - monthlyUsed),
                            resetsAt: now.addingTimeInterval(monthLeft), unit: .credits),
                          planType: "pro")
        }
        let frames = [frame(monthlyUsed: 95, monthLeft: 2 * 3600, at: now)]
            + (1...3).map { _ in frame(monthlyUsed: 1, monthLeft: 30 * day, at: now) }
        var held = 0
        for (i, s) in frames.enumerated() {
            let t = now.addingTimeInterval(Double(i) * 60)
            let state = await engine.evaluate(StateInputs(
                tool: .codex, snapshot: s, health: .healthy, forecast: fc,
                trigger: .poll, now: t)).state
            if i == 0 {
                XCTAssertEqual(state, .limitNearlySpent, "the monthly is red")
                continue
            }
            if state == .limitNearlySpent { held += 1 }
            XCTAssertEqual(s.primaryWeeklyAssessment(now: t)?.tier, .onPace)
            XCTAssertNil(DisplayFormatter.displayDecision(state: state, snapshot: s, forecast: fc,
                                                          now: t).owner,
                         "frame \(i): a held state alone owns nothing")
            let c = DisplayFormatter.codex(state: state, snapshot: s, forecast: fc, now: t)
            XCTAssertNotEqual(c.header?.verdict?.family, .weeklyWarning, "frame \(i)")
            XCTAssertFalse(c.header?.verdict?.line1.contains("run out") == true,
                           c.header?.verdict?.line1 ?? "—")
            let bar = DisplayFormatter.toolMenuBar(tool: .codex, state: state, snapshot: s,
                                                   forecast: fc, now: t)
            XCTAssertFalse(bar.fullString.contains("⚠"), bar.fullString)
        }
        XCTAssertGreaterThan(held, 0, "the engine's hold is intact for this sequence")
    }

    // MARK: Blocks named by the identified limit

    /// Two exhausted limits: a monthly pool spent (reset tomorrow) and the weekly spent (reset
    /// in three days). The engine names Spend control, but the weekly frees the account last,
    /// so the bar holds `⚠wk 0%` and the popover's verdict follows the weekly — with and without
    /// a five-hour reading — never `Spend limit reached` or the monthly's recovery tomorrow.
    func testSpendControlOverASpentWeeklyNamesTheWeeklysRecovery() {
        for primary in [true, false] {
            let s = QuotaSnapshot(
                tool: .claude, primaryUsedPct: primary ? 30 : nil,
                primaryResetsAt: primary ? now.addingTimeInterval(7200) : nil,
                primaryWindowSeconds: primary ? 18_000 : nil,
                secondaryUsedPct: 100, secondaryResetsAt: now.addingTimeInterval(3 * day),
                rateLimitReached: false, extraUsage: .disabled,
                monthlyLimit: MonthlyLimit(limitAmount: 40_000, usedAmount: 40_000,
                                           remainingPercent: 0,
                                           resetsAt: now.addingTimeInterval(day),
                                           unit: .money(currency: "USD", exponent: 2)),
                planType: "max")
            XCTAssertEqual(s.blockEpisode?.limit, .secondary)
            let label = primary ? "with a five-hour reading" : "without one"
            let x = surfaces(s, state: .spendControl)
            XCTAssertTrue(x.bar.fullString.contains("⚠wk 0%"), "\(label): \(x.bar.fullString)")
            XCTAssertEqual(x.header?.limit?.id, .secondaryWindow, label)
            XCTAssertEqual(x.header?.verdict?.line1, "Weekly quota exhausted.", label)
            XCTAssertEqual(x.header?.verdict?.line2, "Resets in 3 days", label)
            XCTAssertEqual(x.header?.heroCue, .red, label)
        }
    }

    // MARK: Two warning limits

    /// A red weekly leads and an amber monthly beside it keeps its tier word in its row — no
    /// strip under the weekly verdict. The other order keeps the monthly strip: a red monthly
    /// with an amber weekly leaves the five-hour hero and the monthly speaks in its strip.
    func testASecondWarningLimitIsARowUnderALeadingWeeklyAndTheMonthlyStripStays() {
        func pool(used: Double) -> MonthlyLimit {
            MonthlyLimit(limitAmount: 40_000, usedAmount: 40_000 * used / 100,
                         remainingPercent: Int(100 - used),
                         resetsAt: now.addingTimeInterval(15 * day),
                         unit: .money(currency: "USD", exponent: 2))
        }
        func snapshot(weekly: Double, weekLeft: TimeInterval, monthly: Double) -> QuotaSnapshot {
            QuotaSnapshot(tool: .claude, primaryUsedPct: 30,
                          primaryResetsAt: now.addingTimeInterval(7200),
                          primaryWindowSeconds: 18_000, secondaryUsedPct: weekly,
                          secondaryResetsAt: now.addingTimeInterval(weekLeft),
                          rateLimitReached: false, extraUsage: .disabled,
                          monthlyLimit: pool(used: monthly), planType: "max")
        }
        let weeklyFirst = snapshot(weekly: 91, weekLeft: 4 * day, monthly: 75)
        XCTAssertEqual(weeklyFirst.longLimit(.monthly, now: now)?.tier, .aheadOfPace,
                       "the fixture's monthly is amber")
        let a = surfaces(weeklyFirst, state: .limitNearlySpent)
        XCTAssertEqual(a.header?.selection.heroReason, .weeklyLead(.nearlySpent))
        XCTAssertNil(a.header?.longLimitStrip, "no strip under the weekly verdict")
        XCTAssertEqual(a.row(.monthly)?.cue, .amber)
        XCTAssertTrue(a.row(.monthly)?.value.contains("· runs out early") == true,
                      a.row(.monthly)?.value ?? "—")

        let monthlyFirst = snapshot(weekly: 70, weekLeft: 4 * day, monthly: 95)
        XCTAssertEqual(monthlyFirst.rankedLongLimit(now: now)?.limit, .monthly)
        let b = surfaces(monthlyFirst, state: .limitNearlySpent)
        XCTAssertEqual(b.header?.limit?.id, .primaryWindow)
        XCTAssertEqual(b.header?.longLimitStrip?.limitID, .monthly)
        assertWeeklyHoverTiesTheLeadToTheBar(b, tool: .claude)
    }

    /// At risk stays on a weekly-only plan, and its runway is drawn in the dot's red; no
    /// two-window wording reaches a plan with one window.
    func testAWeeklyOnlyAtRiskShowsItsRunwayAndNoTwoWindowWording() {
        let s = weeklyOnly(used: 95, left: 2 * day)
        let x = surfaces(s, state: .atRisk, forecast: forecast(.codex, runway: 20, burn: 0.25))
        XCTAssertEqual(x.bar.timeSlot, "◔~20m")
        XCTAssertEqual(x.bar.timeSlotTone, .runway)
        XCTAssertEqual(x.bar.dot, .red)
        XCTAssertEqual(x.header?.limit?.id, .primaryWindow)
        XCTAssertTrue(x.header?.verdict?.line1.hasPrefix("Won't make it") == true,
                      x.header?.verdict?.line1 ?? "—")
        XCTAssertTrue(x.rows.isEmpty, "no second window, so no weekly row and no E-02 card")
        let text = [x.header?.verdict?.line1, x.header?.verdict?.line2,
                    x.header?.heroLive?.text].compactMap { $0 }.joined(separator: " ")
        XCTAssertFalse(text.contains("both"), text)
        XCTAssertFalse(text.contains("5-hour"), text)
    }

    // MARK: Ink (R8 / M5)

    /// Red text belongs to the weekly's held shapes alone; the monthly's `⚠mo` keeps ordinary
    /// ink, and the render carries the tone to the view.
    func testRedInkIsTheHeldWeeklysAlone() {
        let monthly = QuotaSnapshot(
            tool: .claude, primaryUsedPct: 30, primaryResetsAt: now.addingTimeInterval(7200),
            primaryWindowSeconds: 18_000, secondaryUsedPct: 20,
            secondaryResetsAt: now.addingTimeInterval(4 * day), rateLimitReached: false,
            extraUsage: .disabled,
            monthlyLimit: MonthlyLimit(limitAmount: 7_000, usedAmount: 6_650,
                                       remainingPercent: 5,
                                       resetsAt: now.addingTimeInterval(5 * day),
                                       unit: .money(currency: "EUR", exponent: 2)),
            planType: "team")
        let mo = DisplayFormatter.toolMenuBar(tool: .claude, state: .limitNearlySpent,
                                              snapshot: monthly, forecast: forecast(), now: now)
        XCTAssertTrue(mo.percentText.hasPrefix("⚠mo"), mo.fullString)
        XCTAssertEqual(mo.percentTone, .plain)

        let wk = DisplayFormatter.toolMenuBar(tool: .claude, state: .limitNearlySpent,
                                              snapshot: reading(weeklyUsed: 91),
                                              forecast: forecast(), now: now)
        let render = DisplayFormatter.menuBarRender(mode: .claudeOnly, claude: wk, codex: nil)
        XCTAssertEqual(render.lines.first?.fields?.percentTone, .alert)
    }

    // MARK: Stale (R9)

    /// A stale reading: the weekly row is grey, dated and tierless, its hover has no
    /// present-tense line and dated figures; the hero is `Last known 5-hour quota`, with
    /// `Last reading at …` over `Waiting for a fresh reading`, in neutral ink.
    func testAStaleReadingIsGreyDatedAndTierless() {
        let asOf = now.addingTimeInterval(-40 * 60)
        let s = reading(primaryUsed: 40, weeklyUsed: 91)
        let x = surfaces(s, state: .limitNearlySpent, staleAsOf: asOf)
        let clock = Fmt.clockPastInSentence(asOf, from: now)
        XCTAssertEqual(x.header?.limitCaption, "Last known 5-hour quota")
        XCTAssertEqual(x.header?.verdict?.line1, "Last reading at \(clock).")
        XCTAssertEqual(x.header?.verdict?.line2, "Waiting for a fresh reading")
        XCTAssertEqual(x.header?.verdict?.colour, .grey)
        XCTAssertEqual(x.header?.heroCue, .grey)
        let weekly = x.row(.secondaryWindow)
        XCTAssertEqual(weekly?.isStale, true)
        XCTAssertEqual(weekly?.cue, .grey)
        XCTAssertEqual(weekly?.value, "9% left · at \(clock)")
        XCTAssertNil(weekly?.explanationLive)
        XCTAssertEqual(weekly?.explanationBridge?.text, "*9% left · 91% used* · at \(clock)")
    }

    /// The more specific conditions keep their lines: a reconnecting source and an expired
    /// sign-in say what is wrong, and a confirmed weekly block stays ahead of both.
    func testStaleKeepsReconnectingAndExpiredAndAConfirmedBlockStaysAhead() {
        let asOf = now.addingTimeInterval(-40 * 60)
        let s = reading(primaryUsed: 40, weeklyUsed: 50)
        let reconnecting = surfaces(s, state: .healthy, staleAsOf: asOf,
                                    freezeReason: .rateLimited(retryAfter: 0))
        XCTAssertEqual(reconnecting.header?.verdict?.line1, "Reconnecting…")
        let expired = surfaces(s, state: .healthy, staleAsOf: asOf,
                               freezeReason: .credentialExpired)
        XCTAssertEqual(expired.header?.verdict?.family, .signInExpired)

        let blocked = reading(primaryUsed: 40, weeklyUsed: 100, weekLeft: 3 * day,
                              rateLimited: true)
        let held = surfaces(blocked, state: .overQuota, staleAsOf: asOf,
                            freezeReason: .rateLimited(retryAfter: 0))
        XCTAssertEqual(held.header?.verdict?.line1, "Weekly quota exhausted.")
        XCTAssertEqual(held.header?.heroCue, .red)
        XCTAssertEqual(held.bar.dot, .red)
    }

    // MARK: Hover (R10)

    /// The weekly card states the two-window rule and nothing the code no longer does.
    func testTheWeeklyCardDescribesTheTwoWindowRule() {
        for tool in Tool.allCases {
            let card = ExplanationRegistry.card(.secondaryWindow, tool: tool) ?? ""
            XCTAssertTrue(card.contains("both need room"), card)
            XCTAssertTrue(card.contains("Running ahead or nearly spent, it leads while the menu bar shows it"),
                          card)
            XCTAssertTrue(card.contains("spent, it blocks"), card)
            XCTAssertFalse(card.contains("tighter one sets"), card)
            XCTAssertFalse(card.contains("whatever the pace"), card)
        }
    }

    // MARK: One assessment time (R11)

    /// The popover ticks between polls with a later `now`, and assesses at the evaluation's
    /// time: a weekly that was amber at the poll leads until the next poll says otherwise, as
    /// the bar beside it does. Without the evaluation time the same render would have calmed.
    @MainActor
    func testThePopoverAssessesAtTheEvaluationTime() {
        // 52 % used with 4.3 days left is ahead of the week; thirty hours later, unchanged, the
        // week has caught up.
        let polledAt = now
        let later = now.addingTimeInterval(30 * 3600)
        let s = QuotaSnapshot(tool: .claude, primaryUsedPct: 40,
                              primaryResetsAt: later.addingTimeInterval(3600),
                              primaryWindowSeconds: 18_000, secondaryUsedPct: 52,
                              secondaryResetsAt: now.addingTimeInterval(4.3 * day),
                              rateLimitReached: false, extraUsage: .disabled, planType: "max")
        XCTAssertEqual(s.longLimit(.secondary, now: polledAt)?.tier, .aheadOfPace)
        XCTAssertEqual(s.longLimit(.secondary, now: later)?.tier, .onPace)

        let ticked = DisplayFormatter.$assessmentTime.withValue(polledAt) {
            DisplayFormatter.header(tool: .claude, state: .limitAheadOfPace, snapshot: s,
                                    forecast: forecast(), now: later)
        }
        XCTAssertEqual(ticked.limit?.id, .secondaryWindow, "the bar still shows `wk48%`")
        let unpinned = DisplayFormatter.header(tool: .claude, state: .limitAheadOfPace,
                                               snapshot: s, forecast: forecast(), now: later)
        XCTAssertEqual(unpinned.limit?.id, .primaryWindow)

        // And through the view model: a freshness tick after the poll keeps the lead.
        let vm = AppViewModel()
        vm.apply(tool: .claude, snapshot: s, forecast: forecast(), state: .limitAheadOfPace,
                 now: polledAt)
        XCTAssertEqual(vm.claudeState.header?.limit?.id, .secondaryWindow)
        vm.refreshFreshness(now: later)
        XCTAssertEqual(vm.claudeState.header?.limit?.id, .secondaryWindow)
        XCTAssertEqual(vm.menuBarRender.lines.first?.fields?.slot, "wk48%")
    }
}
