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

        let armed = try XCTUnwrap(claude(claudeReading(
            primary: 60, extra: ExtraUsage(isEnabled: true, monthlyLimit: 2000, usedCredits: 0,
                                           currency: "usd"))).creditsCard)
        XCTAssertTrue(armed.startsExpanded)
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
