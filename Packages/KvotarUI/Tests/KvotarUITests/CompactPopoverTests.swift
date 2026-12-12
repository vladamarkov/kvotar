import XCTest
import KvotarCore
@testable import KvotarUI

/// The compact popover (item 14), through the production formatter entry points: model rows'
/// tone, wording and freshness; the confirmed-charging lead and its absence gates; the menu bar's
/// currency replacement; the `Forecast details` / `Reading details` evidence gates; and the
/// disclosure defaults. Every reading is synthetic.
final class CompactPopoverTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_789_000_000)
    private let day: TimeInterval = 86_400

    private func forecast(runway: Double? = 400, burn: Double? = 0.04) -> Forecast {
        Forecast(tool: .claude, tier: .fullRunway, runwayMinutes: runway, burnRatePerMin: burn,
                 isEstimate: false, pollCount: 10)
    }

    private func fable(used: Double?) -> AdditionalRateLimit {
        AdditionalRateLimit(id: "fable", name: "Fable", usedPercent: used,
                            resetsAt: now.addingTimeInterval(5 * day),
                            primaryWindowSeconds: 604_800)
    }

    private func claudeReading(primary: Double? = 8, weekly: Double? = 20,
                               weekLeft: TimeInterval = 5 * 86_400,
                               models: [AdditionalRateLimit] = [],
                               extra: ExtraUsage? = .disabled,
                               prepaid: PrepaidCredits? = nil) -> QuotaSnapshot {
        QuotaSnapshot(
            tool: .claude, primaryUsedPct: primary,
            primaryResetsAt: primary.map { _ in now.addingTimeInterval(2 * 3600) },
            primaryWindowSeconds: primary == nil ? nil : 18_000,
            secondaryUsedPct: weekly,
            secondaryResetsAt: weekly.map { _ in now.addingTimeInterval(weekLeft) },
            rateLimitReached: false, extraUsage: extra, prepaid: prepaid,
            additionalRateLimits: models, source: .oauth, planType: "max")
    }

    private func claude(_ s: QuotaSnapshot, state: AppState = .healthy,
                        forecast f: Forecast? = nil,
                        staleAsOf: Date? = nil) -> ClaudeDisplayState {
        DisplayFormatter.claude(state: state, snapshot: s,
                                forecast: staleAsOf == nil ? (f ?? forecast()) : nil,
                                staleAsOf: staleAsOf,
                                pollAsOf: staleAsOf ?? now.addingTimeInterval(-35), now: now)
    }

    private func fableRow(_ c: ClaudeDisplayState) -> OtherLimitRow? {
        c.otherLimits?.modelGroups.first { $0.name == "Fable" }?.rows.first
    }

    // MARK: Model rows

    /// 84 / 85 / 99 / 100 % used → quiet / amber / amber / red, on the model's own boundaries
    /// (warning from 85 % used, exhaustion at 100 %), each named and saying `left`.
    func testFableToneFollowsTheModelsOwnBoundaries() throws {
        let expected: [(Double, StatusDot?, String?, String)] = [
            (84, nil, nil, "16% left"),
            (85, .amber, "Running low · only this model", "15% left"),
            (99, .amber, "Running low · only this model", "1% left"),
            (100, .red, "Used up · only this model", "0% left"),
        ]
        for (used, cue, note, value) in expected {
            let row = try XCTUnwrap(fableRow(claude(claudeReading(models: [fable(used: used)]))),
                                    "\(used)")
            XCTAssertEqual(row.label, "Fable weekly quota", "\(used)")
            XCTAssertEqual(row.value, value, "\(used)")
            XCTAssertEqual(row.cue, cue, "\(used)")
            XCTAssertEqual(row.note, note, "\(used)")
            XCTAssertEqual(row.isModelWarning, cue != nil, "\(used)")
            XCTAssertEqual(row.reset, "resets \(Fmt.monthDay(now.addingTimeInterval(5 * day)))")
            XCTAssertFalse(row.isBlocked, "a model's state implies nothing about the account")
        }
    }

    /// The model never takes the account's headline, whatever its tone.
    func testAnExhaustedFableLeavesTheAccountHeadline() {
        let c = claude(claudeReading(models: [fable(used: 100)]))
        XCTAssertEqual(c.header?.limit?.id, .primaryWindow)
        XCTAssertEqual(c.header?.heroText, "92%")
    }

    /// A stale model reading is the dated last-known figure, muted and toneless; a model the
    /// provider did not report has no row at all.
    func testStaleAndAbsentModelReadings() throws {
        let asOf = now.addingTimeInterval(-3600)
        let stale = try XCTUnwrap(fableRow(claude(claudeReading(models: [fable(used: 90)]),
                                                  staleAsOf: asOf)))
        XCTAssertTrue(stale.isStale)
        XCTAssertEqual(stale.cue, .grey)
        XCTAssertNil(stale.note)
        XCTAssertFalse(stale.isModelWarning)
        XCTAssertEqual(stale.value,
                       "10% left · at \(Fmt.clockPastInSentence(asOf, from: now))")

        XCTAssertNil(claude(claudeReading(models: [])).otherLimits?.modelGroups.first)
        // A reset-only window stays a window with no invented balance.
        let resetOnly = try XCTUnwrap(fableRow(claude(claudeReading(models: [fable(used: nil)]))))
        XCTAssertEqual(resetOnly.value, "—")
        XCTAssertNil(resetOnly.cue)
    }

    /// A known weekly block survives staleness for the account — but a model's balance is its
    /// own figure: last-known, dated and toneless while the block holds.
    func testAModelBalanceIsDatedDuringAStaleWeeklyBlock() throws {
        let t = LongLimitFixture.now
        let asOf = t.addingTimeInterval(-40 * 60)
        let s = QuotaSnapshot(tool: .claude, primaryUsedPct: 0,
                              primaryResetsAt: t.addingTimeInterval(200 * 60),
                              primaryWindowSeconds: 18_000, secondaryUsedPct: 100,
                              secondaryResetsAt: t.addingTimeInterval(1.4 * day),
                              rateLimitReached: false, extraUsage: .disabled,
                              additionalRateLimits: [
                                  AdditionalRateLimit(id: "fable", name: "Fable", usedPercent: 95,
                                                      resetsAt: t.addingTimeInterval(1.4 * day),
                                                      primaryWindowSeconds: 604_800)],
                              source: .oauth, planType: "max")
        XCTAssertEqual(s.blockEpisode?.limit, .secondary, "fixture: a known weekly block")
        let c = DisplayFormatter.claude(state: .overQuota, snapshot: s, forecast: nil,
                                        staleAsOf: asOf, pollAsOf: asOf, now: t)
        let weekly = c.header?.limit
        XCTAssertEqual(weekly?.id, .secondaryWindow, "the block keeps the lead")
        let row = try XCTUnwrap(fableRow(c))
        XCTAssertTrue(row.isStale)
        // Dated, and still marked by the account block (existing block policy, no tone).
        XCTAssertEqual(row.value, "5% left · at \(Fmt.clockPastInSentence(asOf, from: t))"
                       + " · blocked by the weekly")
        XCTAssertNil(row.cue)
        XCTAssertFalse(row.isModelWarning)
    }

    /// Two reported windows of one model: the window at its warning line reads first.
    func testTheWarnedSparkWindowReadsBeforeItsHealthyCompanion() throws {
        let spark = AdditionalRateLimit(
            id: "spark", name: "GPT-5.3-Codex-Spark", usedPercent: 10,
            resetsAt: now.addingTimeInterval(2 * 3600), primaryWindowSeconds: 18_000,
            secondary: .init(usedPercent: 97, resetsAt: now.addingTimeInterval(5 * day),
                             windowSeconds: 604_800))
        let s = QuotaSnapshot(tool: .codex, primaryUsedPct: 2,
                              primaryResetsAt: now.addingTimeInterval(5 * day),
                              primaryWindowSeconds: 604_800, secondaryUsedPct: nil,
                              secondaryResetsAt: nil, rateLimitReached: false,
                              additionalRateLimits: [spark], source: .appServerRPC,
                              planType: "pro")
        let c = DisplayFormatter.codex(state: .healthy, snapshot: s,
                                       forecast: Forecast(tool: .codex, tier: .fullRunway,
                                                          runwayMinutes: 1_000,
                                                          burnRatePerMin: 0.005,
                                                          isEstimate: false, pollCount: 10),
                                       pollAsOf: now.addingTimeInterval(-35), now: now)
        let group = try XCTUnwrap(c.otherLimits?.modelGroups.first)
        XCTAssertEqual(group.rows.map(\.label), ["Weekly quota", "5-hour quota"])
        XCTAssertEqual(group.rows.map(\.value), ["3% left", "90% left"])
        XCTAssertEqual(group.rows.map(\.cue), [.amber, nil])
    }

    // MARK: The charging lead

    private var teamCharging: LongLimitFixture { .claudeTeamWeeklySpentCharging }

    /// Credits confirmed paying: the lead names money used, cap and payer; the spent weekly and
    /// the five-hour stay as rows, and nothing says the service is blocked.
    func testChargingLeadsWithTheMoneyAndKeepsTheQuotaRows() throws {
        let c = teamCharging.claude
        let lead = try XCTUnwrap(c.header?.chargingLead)
        XCTAssertEqual(lead.caption, "Usage credits · Charging now")
        XCTAssertEqual(lead.heroText, "€29.96")
        XCTAssertEqual(lead.progress ?? 0, 29.96 / 70, accuracy: 0.001)
        XCTAssertEqual(c.header?.detailsTitle, "Reading details")
        XCTAssertNil(c.header?.detailsBurn)
        let five = try XCTUnwrap(c.otherLimits?.rows.first { $0.id == .primaryWindow })
        XCTAssertFalse(five.value.contains("blocked"), five.value)
        XCTAssertFalse(five.isBlocked)
        XCTAssertEqual(five.note, "Included usage resumes at the weekly reset")
        // The collapsed credits row keeps the card's own controls without repeating the lead.
        XCTAssertEqual(c.creditsCard?.summaryTitle, "Usage credit details")
        XCTAssertEqual(c.creditsCard?.startsExpanded, false)
    }

    /// A model allowance stays visible, neutral and unblocked while credits pay.
    func testAHealthyFableStaysNeutralWhileCreditsPay() throws {
        let base = teamCharging.snapshot
        let s = QuotaSnapshot(
            tool: .claude, primaryUsedPct: base.primaryUsedPct,
            primaryResetsAt: base.primaryResetsAt,
            primaryWindowSeconds: base.primaryWindowSeconds,
            secondaryUsedPct: base.secondaryUsedPct, secondaryResetsAt: base.secondaryResetsAt,
            rateLimitReached: base.rateLimitReached, extraUsage: base.extraUsage,
            additionalRateLimits: [fable(used: 10)], source: base.source,
            email: base.email, planType: base.planType)
        var f = teamCharging
        f = LongLimitFixture(name: f.name, tool: .claude, state: f.state, snapshot: s,
                             forecast: nil, staleAsOf: nil, expectedTier: f.expectedTier)
        XCTAssertNotNil(f.claude.header?.chargingLead)
        let row = try XCTUnwrap(fableRow(f.claude))
        XCTAssertEqual(row.value, "90% left")
        XCTAssertNil(row.cue)
        XCTAssertFalse(row.isBlocked)
    }

    /// The gates: a spent cap, credits off at a block, armed credits, a prepaid balance alone and
    /// a stale charging reading never produce the lead.
    func testTheChargingLeadNeedsConfirmedFreshCharging() {
        XCTAssertNil(LongLimitFixture.claudeTeamWeeklySpentCapReached.claude.header?.chargingLead)
        XCTAssertNil(LongLimitFixture.claudeTeamWeeklySpentCreditsSwitchedOff
            .claude.header?.chargingLead)
        let armed = claudeReading(primary: 90,
                                  extra: ExtraUsage(isEnabled: true, monthlyLimit: 2000,
                                                    usedCredits: 0, currency: "usd"))
        XCTAssertNil(claude(armed).header?.chargingLead)
        let walletOnly = claudeReading(primary: 40,
                                       prepaid: PrepaidCredits(amountCents: 3024,
                                                               autoReloadOn: false, asOf: now))
        XCTAssertNil(claude(walletOnly).header?.chargingLead)
        let paying = claudeReading(primary: 100,
                                   extra: ExtraUsage(isEnabled: true, monthlyLimit: 2000,
                                                     usedCredits: 3.2, currency: "usd"))
        XCTAssertNotNil(claude(paying, state: .overQuota).header?.chargingLead)
        XCTAssertNil(claude(paying, state: .overQuota,
                            staleAsOf: now.addingTimeInterval(-600)).header?.chargingLead)
    }

    /// Absent amounts are left out, never invented.
    func testAChargingLeadWithoutReportedAmountsSaysSo() throws {
        let s = claudeReading(primary: 100,
                              extra: ExtraUsage(isEnabled: true, monthlyLimit: nil,
                                                usedCredits: nil, currency: "usd"))
        let lead = try XCTUnwrap(claude(s, state: .overQuota).header?.chargingLead)
        XCTAssertNil(lead.amount)
        XCTAssertEqual(lead.amountLine, "Amount not reported")
        XCTAssertNil(lead.progress)
        XCTAssertEqual(lead.heroText, "Charging now")
        // Opening the credit details keeps it unknown too — never a measured-looking zero.
        let month = claude(s, state: .overQuota).creditsCard?.rows.first { $0.label == "This month" }
        XCTAssertEqual(month?.value, "Amount not reported")
    }

    /// A reported cap with no reported amount keeps the cap on both surfaces; a reported zero
    /// stays a measured zero.
    func testAMissingAmountKeepsTheCapAndAZeroStaysZero() throws {
        let missing = claudeReading(primary: 100,
                                    extra: ExtraUsage(isEnabled: true, monthlyLimit: 2000,
                                                      usedCredits: nil, currency: "usd"))
        let c = claude(missing, state: .overQuota)
        XCTAssertEqual(c.header?.chargingLead?.amountLine, "Amount not reported · $20.00 cap")
        XCTAssertEqual(c.creditsCard?.rows.first { $0.label == "This month" }?.value,
                       "Amount not reported · $20.00 cap")
        let zero = claudeReading(primary: 100,
                                 extra: ExtraUsage(isEnabled: true, monthlyLimit: 2000,
                                                   usedCredits: 0, currency: "usd"))
        XCTAssertEqual(claude(zero, state: .overQuota).creditsCard?.rows
            .first { $0.label == "This month" }?.value, "$0.00 of $20.00")
    }

    // MARK: The menu bar

    /// Paying → the currency symbol in the percentage slot, never a trailing duplicate, never
    /// wider than the quota string it replaces, and spoken as charging.
    func testTheMenuBarShowsTheCurrencyOnlyWhileCreditsPay() throws {
        let bar = teamCharging.menuBar
        XCTAssertEqual(bar.percentText, "€")
        XCTAssertEqual(bar.percentTone, .money)
        XCTAssertEqual(bar.glyph, MoneyGlyph.none)
        XCTAssertLessThanOrEqual(bar.fullString.count, "CL ⚠wk 0% ↻38h00m".count)
        let line = try XCTUnwrap(DisplayFormatter.menuBarRender(mode: .claudeOnly,
                                                                claude: bar, codex: nil)
            .lines.first)
        XCTAssertTrue(line.accessibilityLabel.contains("extra usage charging"),
                      line.accessibilityLabel)
    }

    /// Charging → cap reached while the glyph's two-poll hold still says charging: the
    /// percentage returns at once and the held glyph is drawn (and spoken) as before.
    func testThePercentageReturnsTheMomentChargingStops() throws {
        let f = LongLimitFixture.claudeTeamWeeklySpentCapReached
        let bar = DisplayFormatter.toolMenuBar(tool: .claude, state: f.state,
                                               snapshot: f.snapshot, forecast: nil,
                                               glyph: .charging, now: LongLimitFixture.now)
        XCTAssertEqual(bar.percentText, "⚠wk 0%")
        XCTAssertNotEqual(bar.percentTone, .money)
        XCTAssertEqual(bar.glyph, .charging)
        let line = try XCTUnwrap(DisplayFormatter.menuBarRender(mode: .claudeOnly,
                                                                claude: bar, codex: nil)
            .lines.first)
        XCTAssertTrue(line.accessibilityLabel.contains("extra usage charging"))
    }

    // MARK: Charging evidence through the view model

    private func payingReading(at t: Date, resetIn: TimeInterval = 3 * 3600) -> QuotaSnapshot {
        QuotaSnapshot(tool: .claude, primaryUsedPct: 100,
                      primaryResetsAt: t.addingTimeInterval(resetIn),
                      primaryWindowSeconds: 18_000, secondaryUsedPct: 40,
                      secondaryResetsAt: t.addingTimeInterval(4 * day),
                      rateLimitReached: false,
                      extraUsage: ExtraUsage(isEnabled: true, monthlyLimit: 2000,
                                             usedCredits: 3.2, currency: "eur"),
                      source: .claudeApp, planType: "max")
    }

    @MainActor private func barLine(_ vm: AppViewModel) -> MenuBarRender.TextLine? {
        vm.menuBarRender.lines.first { $0.fields?.prefix == "CL" }
    }

    /// Paying, then the Claude app source stops: the popover turns historical and the bar's
    /// currency slot goes with it, at once, with no new poll.
    @MainActor
    func testAStoppedSourceTakesTheChargingSlotBack() throws {
        let vm = AppViewModel()
        let t = Date()
        vm.clock = { t }
        vm.apply(tool: .claude, snapshot: payingReading(at: t), forecast: forecast(),
                 state: .overQuota, moneyGlyph: .charging, now: t)
        XCTAssertNotNil(vm.claudeState.header?.chargingLead)
        XCTAssertEqual(vm.toolMenuBar(.claude)?.percentText, "€")
        XCTAssertEqual(barLine(vm)?.fields?.percent, "€")

        vm.applyClaudeAppConnection(.init(state: .accountChanged, gate: true, appPresent: true,
                                          codeAbsent: true, usingApp: true))
        XCTAssertNil(vm.claudeState.header?.chargingLead)
        let bar = try XCTUnwrap(vm.toolMenuBar(.claude))
        XCTAssertNotEqual(bar.percentTone, .money)
        XCTAssertNotEqual(bar.percentText, "€")
        let line = try XCTUnwrap(barLine(vm))
        XCTAssertNotEqual(line.fields?.percent, "€")
        XCTAssertEqual(line.glyph, .charging, "the held trailing glyph is the quota reading's")
    }

    /// Paying, then the only spent window passes its reset before the next poll: the lead and
    /// the slot both stand down on the next render, keyed on the effective reading.
    @MainActor
    func testAPastResetTakesTheChargingLeadAndSlotBack() throws {
        let vm = AppViewModel()
        let t = Date()
        vm.clock = { t }
        vm.apply(tool: .claude, snapshot: payingReading(at: t, resetIn: 600),
                 forecast: forecast(), state: .overQuota, moneyGlyph: .charging, now: t)
        XCTAssertNotNil(vm.claudeState.header?.chargingLead)
        XCTAssertEqual(barLine(vm)?.fields?.percent, "€")

        let later = t.addingTimeInterval(600 + QuotaSnapshot.resetJitterTolerance + 60)
        vm.clock = { later }
        vm.renderDisplay(tool: .claude, now: later)
        XCTAssertNil(vm.claudeState.header?.chargingLead)
        XCTAssertNotEqual(vm.toolMenuBar(.claude)?.percentTone, .money)
        XCTAssertNotEqual(barLine(vm)?.fields?.percent, "€")
        // Review round 2: the whole live presentation speaks from the windows still in force —
        // no restored spent percentage, no held charging glyph, nothing spoken about charging,
        // and no popover copy saying credits are accruing.
        let bar = try XCTUnwrap(vm.toolMenuBar(.claude))
        XCTAssertNotEqual(bar.glyph, .charging, "the reset bypasses the glyph's hold")
        XCTAssertNotEqual(bar.percentText, "0%")
        let line = try XCTUnwrap(barLine(vm))
        XCTAssertNotEqual(line.glyph, .charging)
        XCTAssertFalse(line.accessibilityLabel.contains("extra usage charging"),
                       line.accessibilityLabel)
        XCTAssertFalse(vm.claudeState.recommendation?.contains("usage credits") ?? false,
                       vm.claudeState.recommendation ?? "—")
        XCTAssertNotEqual(vm.claudeState.creditsCard?.status.value, "On · charging")
        XCTAssertFalse(vm.claudeState.header?.verdict?.line1.contains("credits") ?? false,
                       vm.claudeState.header?.verdict?.line1 ?? "—")
        XCTAssertNotEqual(vm.claudeState.header?.verdictFamily, .overQuota)
    }

    /// The source-stop policy is unchanged by the reset rule: a historical reading keeps its
    /// bar (charging slot taken back) and its stale-path popover.
    @MainActor
    func testAHistoricalReadingKeepsItsPolicyPastAReset() throws {
        let vm = AppViewModel()
        let t = Date()
        vm.clock = { t }
        vm.apply(tool: .claude, snapshot: payingReading(at: t, resetIn: 600),
                 forecast: forecast(), state: .overQuota, moneyGlyph: .charging, now: t)
        vm.applyClaudeAppConnection(.init(state: .accountChanged, gate: true, appPresent: true,
                                          codeAbsent: true, usingApp: true))
        let held = try XCTUnwrap(vm.toolMenuBar(.claude))
        let later = t.addingTimeInterval(600 + QuotaSnapshot.resetJitterTolerance + 60)
        vm.clock = { later }
        vm.renderDisplay(tool: .claude, now: later)
        XCTAssertEqual(vm.toolMenuBar(.claude), held, "historical: the bar is not re-derived")
        XCTAssertTrue(vm.claudeState.header?.sourceTag?.base.contains("historical") == true)
    }

    /// The stale path never replaces the percentage.
    func testAStaleChargingReadingKeepsItsPercentage() {
        let f = teamCharging
        let bar = DisplayFormatter.staleMenuBar(tool: .claude, state: f.state,
                                                snapshot: f.snapshot, now: LongLimitFixture.now)
        XCTAssertNotEqual(bar.percentTone, .money)
        XCTAssertFalse(bar.percentText.contains("€"))
    }

    // MARK: Forecast / Reading details

    /// 27 % weekly left with four days to go leads with its warning; its evidence is the
    /// weekly's used share against the week elapsed, never the five-hour burn.
    func testTheWeeklyWarningShowsItsOwnEvidence() throws {
        let s = claudeReading(primary: 8, weekly: 73, weekLeft: 4 * day)
        let c = claude(s, state: .limitAheadOfPace)
        let header = try XCTUnwrap(c.header)
        XCTAssertEqual(header.limit?.id, .secondaryWindow)
        XCTAssertEqual(header.heroText, "27%")
        XCTAssertEqual(header.verdict?.line2,
                       "Resets \(Fmt.monthDay(now.addingTimeInterval(4 * day))) · in 4 days")
        XCTAssertEqual(header.detailsTitle, "Forecast details")
        XCTAssertNil(header.detailsBurn, "the five-hour burn is not this warning's evidence")
        let labels = try XCTUnwrap(header.verdict?.anatomy).rows.map(\.label)
        XCTAssertTrue(labels.contains("Weekly used"), "\(labels)")
        XCTAssertTrue(labels.contains("Week elapsed"), "\(labels)")
        // The five-hour balance keeps its own reset below.
        let five = try XCTUnwrap(c.otherLimits?.rows.first { $0.id == .primaryWindow })
        XCTAssertEqual(five.value, "92% left")
        XCTAssertEqual(five.label, "5-hour quota")
        XCTAssertNotNil(five.reset)
    }

    /// An urgent five-hour runway publishes its own measured burn with its unit; the overview's
    /// line keeps the stop and reset clocks and leaves the raw runway to the details.
    func testAnUrgentFiveHourPublishesItsOwnBurn() throws {
        let s = claudeReading(primary: 80, weekly: 30)
        let c = claude(s, state: .atRisk, forecast: forecast(runway: 20, burn: 1.0))
        let header = try XCTUnwrap(c.header)
        XCTAssertEqual(header.verdict?.family, .exhaustion)
        XCTAssertFalse(header.verdict?.line2?.contains("runway") ?? true)
        XCTAssertEqual(header.detailsTitle, "Forecast details")
        let burn = try XCTUnwrap(header.detailsBurn)
        XCTAssertEqual(burn.limitID, .primaryWindow)
        XCTAssertTrue(burn.value.contains("/"), burn.value)
        XCTAssertEqual(c.recommendation, "Finish your current task and pause new prompts.")
    }

    /// A block is a fact: `Reading details`, no published burn, and the banner names the
    /// recovery and the in-flight nuance once while the verdict times it.
    func testABlockReadsAsReadingDetails() throws {
        let f = LongLimitFixture.claudeWeeklySpent
        let header = try XCTUnwrap(f.header)
        XCTAssertEqual(header.detailsTitle, "Reading details")
        XCTAssertNil(header.detailsBurn)
        XCTAssertEqual(f.claude.recommendation,
                       "New requests are blocked until the weekly resets. "
                       + "Any task currently running can complete.")
        XCTAssertEqual(header.verdict?.line2, "Resets in 3 days")
    }

    // MARK: Details evidence (review round 1)

    private func codexMonthly(used: Double = 1_500, reached: Bool? = nil) -> QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: nil, primaryResetsAt: nil,
                      secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: false,
                      spendControlReached: reached,
                      monthlyLimit: MonthlyLimit(limitAmount: 5_000, usedAmount: used,
                                                 remainingPercent: Int(100 - used / 50),
                                                 resetsAt: now.addingTimeInterval(21 * day),
                                                 unit: .credits),
                      source: .appServerRPC, planType: "enterprise")
    }

    /// A fresh monthly forecast shows its own evidence: daily pace, amount of cap, time to
    /// reset — and a separately measured hourly rate in its own units.
    func testAMonthlyForecastShowsItsOwnEvidence() throws {
        let c = DisplayFormatter.codex(state: .healthy, snapshot: codexMonthly(), forecast: nil,
                                       pollAsOf: now.addingTimeInterval(-35),
                                       monthlyRatePerHour: 14, now: now)
        let d = try XCTUnwrap(c.header?.details)
        XCTAssertEqual(d.title, "Forecast details")
        XCTAssertEqual(d.facts.map(\.label), ["Daily pace", "Used", "Resets"])
        XCTAssertTrue(d.facts[0].value.hasSuffix("credits/day"), d.facts[0].value)
        XCTAssertTrue(d.facts[1].value.contains("of"), d.facts[1].value)
        XCTAssertEqual(d.facts[2].value,
                       "\(Fmt.monthDay(now.addingTimeInterval(21 * day))) · in 21 days")
        XCTAssertEqual(d.burn?.limitID, .monthly)
        XCTAssertTrue(d.burn?.value.contains("/hr") == true, d.burn?.value ?? "—")
        XCTAssertNil(d.anatomy)
    }

    /// Two hours into a fresh cycle a daily average needs a full day, but a measured hourly
    /// rate is publishable: it stands alone, and the missing daily figure is omitted.
    func testAnEarlyCycleMonthlyShowsItsHourlyRateAlone() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let resets = try XCTUnwrap(utc.date(byAdding: .month, value: 1,
                                            to: now.addingTimeInterval(-2 * 3600)))
        let s = QuotaSnapshot(tool: .codex, primaryUsedPct: nil, primaryResetsAt: nil,
                              secondaryUsedPct: nil, secondaryResetsAt: nil,
                              rateLimitReached: false,
                              monthlyLimit: MonthlyLimit(limitAmount: 5_000, usedAmount: 60,
                                                         remainingPercent: 99,
                                                         resetsAt: resets, unit: .credits),
                              source: .appServerRPC, planType: "enterprise")
        let c = DisplayFormatter.codex(state: .healthy, snapshot: s, forecast: nil,
                                       pollAsOf: now.addingTimeInterval(-35),
                                       monthlyRatePerHour: 30, now: now)
        let d = try XCTUnwrap(c.header?.details)
        XCTAssertEqual(d.title, "Forecast details")
        XCTAssertFalse(d.facts.contains { $0.label == "Daily pace" })
        XCTAssertEqual(d.facts.map(\.label), ["Used", "Resets"])
        XCTAssertEqual(d.burn?.limitID, .monthly)
        XCTAssertTrue(d.burn?.value.contains("/hr") == true, d.burn?.value ?? "—")
    }

    /// A reached monthly is a fact: Reading details, no pace, no rate, even with one measured.
    func testAReachedMonthlyIsReadingDetails() throws {
        let c = DisplayFormatter.codex(state: .spendControl,
                                       snapshot: codexMonthly(used: 5_000, reached: true),
                                       forecast: nil, pollAsOf: now.addingTimeInterval(-35),
                                       monthlyRatePerHour: 14, now: now)
        let d = try XCTUnwrap(c.header?.details)
        XCTAssertEqual(d.title, "Reading details")
        XCTAssertNil(d.burn)
        XCTAssertFalse(d.facts.contains { $0.label == "Daily pace" })
    }

    /// Fresh: the closed row states the age once. Stale with the hero already saying when it
    /// last knew: no closed summary; the source is revealed only when open.
    func testTheReadingAgeIsStatedOnce() throws {
        let fresh = try XCTUnwrap(claude(claudeReading()).header?.details)
        XCTAssertEqual(fresh.closedSummary, "35s ago")
        XCTAssertNotNil(fresh.source)
        let asOf = now.addingTimeInterval(-3600)
        let staleHeader = try XCTUnwrap(claude(claudeReading(models: [fable(used: 95)]),
                                               staleAsOf: asOf).header)
        XCTAssertTrue(staleHeader.verdict?.line1.hasPrefix("Last reading at") == true)
        let stale = try XCTUnwrap(staleHeader.details)
        XCTAssertEqual(stale.title, "Reading details")
        XCTAssertNil(stale.closedSummary, "the stamp is already in the verdict above")
        XCTAssertNotNil(stale.source)
        XCTAssertEqual(CompactSpoken.age("35s ago"), "Read 35s ago")
    }

    /// The evidence gate: a short sample publishes no rate anywhere in the disclosure, while
    /// the consequence (runway, stop, shortfall) stays; a qualifying rate prints once.
    func testTheDisclosurePublishesARateOnceAndOnlyWhenGated() throws {
        let s = claudeReading(primary: 80, weekly: 30)
        func details(span: Double) throws -> DetailsDisclosure {
            let f = Forecast(tool: .claude, tier: .fullRunway, runwayMinutes: 20,
                             burnRatePerMin: 1.0, isEstimate: false, pollCount: 10,
                             burnSpanMinutes: span)
            return try XCTUnwrap(claude(s, state: .atRisk, forecast: f).header?.details)
        }
        let short = try details(span: 1)
        XCTAssertEqual(short.title, "Forecast details")
        XCTAssertNil(short.burn)
        let shortRows = try XCTUnwrap(short.anatomy).rows.map(\.label)
        XCTAssertFalse(shortRows.contains { $0.hasPrefix("Burn") }, "\(shortRows)")
        XCTAssertTrue(shortRows.contains("Runway at this burn"))
        let gap = try XCTUnwrap(short.anatomy?.rows.first { $0.label == "Short of the reset by" })
        XCTAssertEqual(gap.value, "~1h40m")

        let full = try details(span: 15)
        XCTAssertNotNil(full.burn)
        XCTAssertFalse(try XCTUnwrap(full.anatomy).rows.contains { $0.label.hasPrefix("Burn") })
    }

    /// The weekly anatomy reads the assessment the headline was chosen from, not one recomputed
    /// at display time.
    func testTheWeeklyAnatomyUsesTheHeadlinesAssessment() throws {
        let t0 = now
        let t1 = t0.addingTimeInterval(day)
        let s = QuotaSnapshot(tool: .claude, primaryUsedPct: 8,
                              primaryResetsAt: t0.addingTimeInterval(26 * 3600),
                              primaryWindowSeconds: 18_000, secondaryUsedPct: 73,
                              secondaryResetsAt: t0.addingTimeInterval(4 * day),
                              rateLimitReached: false, extraUsage: .disabled, source: .oauth,
                              planType: "max")
        let f = forecast()
        let decision = DisplayFormatter.displayDecision(state: .limitAheadOfPace, snapshot: s,
                                                        forecast: f, now: t0)
        let c = DisplayFormatter.claude(state: .limitAheadOfPace, snapshot: s, forecast: f,
                                        pollAsOf: t0, decision: decision, now: t1)
        let elapsed = try XCTUnwrap(c.header?.verdict?.anatomy?.rows
            .first { $0.label == "Week elapsed" })
        XCTAssertEqual(elapsed.value, "43% · day 4 of 7", "read at the headline's assessment")
    }

    /// Both allowances exhausted, the weekly resetting later: the explanation says the 5-hour
    /// window is used up too and that the weekly reset is when requests resume — never that
    /// the 5-hour window isn't what stops you.
    func testBothExhaustedWindowsAreBothExplained() throws {
        let s = QuotaSnapshot(tool: .claude, primaryUsedPct: 100,
                              primaryResetsAt: now.addingTimeInterval(2 * 3600),
                              primaryWindowSeconds: 18_000, secondaryUsedPct: 100,
                              secondaryResetsAt: now.addingTimeInterval(3 * day),
                              rateLimitReached: true, extraUsage: .disabled, source: .oauth,
                              planType: "max")
        XCTAssertEqual(s.blockEpisode?.limit, .secondary, "fixture: the weekly frees it last")
        let c = DisplayFormatter.claude(state: .overQuota, snapshot: s, forecast: nil,
                                        pollAsOf: now.addingTimeInterval(-35), now: now)
        let anatomy = try XCTUnwrap(c.header?.verdict?.anatomy)
        XCTAssertFalse(anatomy.comparison.contains("isn't what stops you"), anatomy.comparison)
        XCTAssertTrue(anatomy.comparison.contains("used up too"), anatomy.comparison)
        XCTAssertEqual(anatomy.rows.first { $0.label == "5-hour" }?.value, "100% — also used up")
        XCTAssertEqual(c.header?.detailsTitle, "Reading details")
    }

    /// An organization's credits about to pay open their card, as a self-serve account's do.
    func testOrganizationCreditsAboutToPayOpen() throws {
        let org = ExtraUsage(isEnabled: true, monthlyLimit: 7000, usedCredits: 10,
                             currency: "eur", managedByOrganization: true)
        let imminent = try XCTUnwrap(claude(claudeReading(primary: 99, extra: org),
                                            state: .atRisk,
                                            forecast: forecast(runway: 5, burn: 0.2)).creditsCard)
        XCTAssertEqual(imminent.title, "Usage credits · set by your organization")
        XCTAssertEqual(imminent.attribution, "Usage credits · set by your organization")
        XCTAssertTrue(imminent.startsExpanded)
        let calm = try XCTUnwrap(claude(claudeReading(primary: 40, extra: org)).creditsCard)
        XCTAssertFalse(calm.startsExpanded)
    }

    /// The open card's attribution line is content the formatter supplies: an organization's
    /// card names who set it, a self-serve card has none, whatever either title says.
    func testCreditsAttributionComesFromTheFormatter() throws {
        let org = ExtraUsage(isEnabled: true, monthlyLimit: 7000, usedCredits: 10,
                             currency: "eur", managedByOrganization: true)
        let orgCard = try XCTUnwrap(claude(claudeReading(primary: 40, extra: org)).creditsCard)
        XCTAssertEqual(orgCard.attribution, "Usage credits · set by your organization")
        let own = ExtraUsage(isEnabled: true, monthlyLimit: 2000, usedCredits: 320,
                             currency: "usd")
        let ownCard = try XCTUnwrap(claude(claudeReading(primary: 40, extra: own)).creditsCard)
        XCTAssertNil(ownCard.attribution)
        XCTAssertNotNil(ownCard.manageURL, "the self-serve card keeps its Manage link")
        // A preview card built without one draws no attribution, even under another title.
        let renamed = CreditsCardSection(title: "Credits", moneyState: .armed,
                                         status: LabeledRow(label: "Usage credits", value: "On"),
                                         sourceTag: "Credits: Claude account · exact")
        XCTAssertNil(renamed.attribution)
    }

    /// The Codex block banner names the recovery once; its time is on the verdict.
    func testTheCodexBlockBannerDoesNotRepeatTheRecoveryTime() {
        let s = QuotaSnapshot(tool: .codex, primaryUsedPct: 100,
                              primaryResetsAt: now.addingTimeInterval(7 * 3600),
                              primaryWindowSeconds: 18_000, secondaryUsedPct: 40,
                              secondaryResetsAt: now.addingTimeInterval(4 * day),
                              rateLimitReached: true, source: .appServerRPC, planType: "pro")
        let c = DisplayFormatter.codex(state: .overQuota, snapshot: s, forecast: nil,
                                       pollAsOf: now.addingTimeInterval(-35), now: now)
        XCTAssertEqual(c.recommendation, "New Codex requests are blocked until the 5-hour window resets.")
        XCTAssertEqual(c.header?.details?.title, "Reading details")
        XCTAssertTrue(c.header?.verdict?.line2?.contains("in 7h") == true,
                      c.header?.verdict?.line2 ?? "—")
    }

    // MARK: Disclosures

    /// Inactive credits start closed and keep a reported prepaid balance in the closed row; armed
    /// credits open; an imminent off-state block is the verdict's consequence, not the card's.
    func testCreditsDisclosureDefaults() throws {
        let off = try XCTUnwrap(claude(claudeReading(
            primary: 40, prepaid: PrepaidCredits(amountCents: 3024, autoReloadOn: false,
                                                 asOf: now))).creditsCard)
        XCTAssertFalse(off.startsExpanded)
        XCTAssertEqual(off.summaryTitle, "Usage credits · Off")
        XCTAssertEqual(off.summaryDetail, "Prepaid $30.24")

        let imminent = try XCTUnwrap(claude(claudeReading(primary: 99),
                                            state: .atRisk,
                                            forecast: forecast(runway: 5, burn: 0.2)).creditsCard)
        XCTAssertEqual(imminent.subLineSeverity, .warning)
        XCTAssertFalse(imminent.startsExpanded)

        // A calm enabled meter at 60% used is not about to pay: closed, status kept.
        let calm = try XCTUnwrap(claude(claudeReading(
            primary: 60, extra: ExtraUsage(isEnabled: true, monthlyLimit: 2000, usedCredits: 0,
                                           currency: "usd"))).creditsCard)
        XCTAssertFalse(calm.startsExpanded)
        XCTAssertEqual(calm.summaryTitle, "Usage credits · On · not charging")
        // Enabled with a crossing forecast before the reset: about to pay, so it opens.
        let armed = try XCTUnwrap(claude(claudeReading(
            primary: 90, extra: ExtraUsage(isEnabled: true, monthlyLimit: 2000, usedCredits: 0,
                                           currency: "usd")),
            state: .atRisk, forecast: forecast(runway: 20, burn: 0.5)).creditsCard)
        XCTAssertTrue(armed.startsExpanded)
        // A stale armed reading claims nothing about to happen.
        let staleArmed = try XCTUnwrap(claude(claudeReading(
            primary: 99, extra: ExtraUsage(isEnabled: true, monthlyLimit: 2000, usedCredits: 0,
                                           currency: "usd")),
            staleAsOf: now.addingTimeInterval(-900)).creditsCard)
        XCTAssertFalse(staleArmed.startsExpanded)
    }

    /// A project with one model whose amount is the project's own keeps the model name and drops
    /// the repeated figure; two models, or a differing amount, keep every figure.
    func testASingleModelDoesNotRepeatTheProjectAmount() {
        typealias P = LocalActivitySection.ProjectRow
        let one = P(name: "kvotar", fullName: nil, tokens: "1.2M", isMostRecent: false,
                    models: [.init(name: "Fable", tokens: "1.2M")])
        XCTAssertTrue(one.modelRepeatsProjectAmount)
        let two = P(name: "kvotar", fullName: nil, tokens: "1.2M", isMostRecent: false,
                    models: [.init(name: "Fable", tokens: "1.0M"),
                             .init(name: "Opus", tokens: "0.2M")])
        XCTAssertFalse(two.modelRepeatsProjectAmount)
    }

    /// The approved copy.
    func testCompactCopy() {
        XCTAssertEqual(LocalActivitySection.valueTitle, "Estimated token value")
        XCTAssertEqual(LocalActivitySection.valueSubtitle,
                       "Local usage at published API rates · USD")
        XCTAssertEqual(LocalActivitySection.disclosureTitle, "Usage breakdown")
        XCTAssertEqual(LocalActivitySection.tokenDetailsTitle, "Token details")
    }
}
