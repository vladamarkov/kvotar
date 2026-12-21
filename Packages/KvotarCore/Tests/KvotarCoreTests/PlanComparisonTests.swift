import XCTest
@testable import KvotarCore

/// Compare plans (docs/spec/plan-check-v2.md, "Compare plans", "Example decisions to test"): the
/// record of a synthetic Claude Max account, compared with Pro, a fifth of its weekly and 5-hour
/// allowances at a lower price; and custom targets on both tools.
final class PlanComparisonTests: PlanCheckRuleTestCase {

    /// Claude readings every 4 hours from day 0 to day 60 on `plan`, asked at day 60.
    func record(plan: String = "max", weekly: @escaping (TimeInterval) -> Double = { _ in 14 },
                five: @escaping (TimeInterval) -> Double? = { _ in 12 },
                skip: @escaping (TimeInterval) -> Bool = { _ in false }) async throws -> PlanCheckResult {
        try await history(.claude, from: 0, to: 60 * day, plan: plan, skip: skip, five: five, weekly: weekly)
        return try await check(tool: .claude, asOf: 60 * day)
    }

    func compare(_ result: PlanCheckResult, _ target: PlanComparison.Target, current: String? = "claude-max",
                 range: PlanComparison.Range = .eight) -> PlanComparison.Result {
        PlanComparison.compare(history: result.weeklyHistory, current: current.flatMap(table.row),
                               target: target, range: range, table: table, asOf: date(60 * day))
    }

    func shares(_ r: PlanComparison.Result, _ limit: PlanCheckLimit) -> [Double] {
        r.weeks.filter { $0.limit == limit }.compactMap { $0.share?.value }
    }

    // MARK: Example decisions

    /// Eight weeks at 14 % weekly and 12 % on the short limit: about 70 % and 60 % of Pro's.
    func testExampleCheaperPlanFits() async throws {
        let r = compare(try await record(), .plan("claude-pro"))
        XCTAssertEqual(Set(shares(r, .accountWeekly)), [70])
        XCTAssertEqual(Set(shares(r, .accountFiveHour)), [60])
        guard case .fits = r.outcome else { return XCTFail("\(r.outcome)") }
        XCTAssertEqual(r.deciding, .accountWeekly)
        XCTAssertEqual(r.priceDifference, -80)
    }

    /// Weekly maximum 22 %: every week 110 % of Pro's; too small, eight weeks, the weekly limit.
    func testExampleWeeklyTwentyTwoIsTooSmall() async throws {
        let r = compare(try await record(weekly: { _ in 22 }), .plan("claude-pro"))
        guard case .tooSmall(let limit, let weeks, let worst) = r.outcome else { return XCTFail("\(r.outcome)") }
        XCTAssertEqual(limit, .accountWeekly)
        XCTAssertEqual(weeks, 8)
        XCTAssertEqual(worst.share?.value ?? 0, 110, accuracy: 1e-9)
        XCTAssertEqual(r.affected.count, 8)
    }

    /// Weekly 16 %: exactly 80 %, unrounded. 16.01 %: 80.05 %, before any rounding.
    func testExampleSixteenAndSixteenPointZeroOne() async throws {
        var r = compare(try await record(weekly: { _ in 16 }), .plan("claude-pro"))
        XCTAssertEqual(Set(shares(r, .accountWeekly)), [80])
        try await flush()
        held = []
        try await store.withPool { pool in try pool.write { db in
            try db.execute(sql: "DELETE FROM reading_runs"); try db.execute(sql: "DELETE FROM quota_series")
            try db.execute(sql: "DELETE FROM poll_snapshots")
        } }
        r = compare(try await record(weekly: { _ in 16.01 }), .plan("claude-pro"))
        XCTAssertEqual(shares(r, .accountWeekly).max() ?? 0, 80.05, accuracy: 1e-9)
        XCTAssertGreaterThan(shares(r, .accountWeekly).max() ?? 0, 80)
    }

    /// Two weeks missing: six weeks fit, two are gaps that stay gaps.
    func testExampleTwoWeeksMissing() async throws {
        let missing = { (t: TimeInterval) in (31 * self.day..<45 * self.day).contains(t) }
        let r = compare(try await record(skip: missing), .plan("claude-pro"))
        XCTAssertEqual(r.weeks.filter { $0.limit == .accountWeekly && $0.share == nil }.count, 2)
        XCTAssertTrue(r.unknowns.contains(.gaps(limit: .accountWeekly, 2)), "\(r.unknowns)")
        XCTAssertTrue(r.unknowns.contains(.gaps(limit: .accountFiveHour, 2)), "each limit on its own: \(r.unknowns)")
        guard case .fits = r.outcome else { return XCTFail("\(r.outcome)") }
        XCTAssertFalse(r.fitsEveryLimit, "the gaps are unresolved")
    }

    /// One required model costs extra on the smaller plan: Fable on Pro is paid with credits.
    func testExampleAModelCostsExtra() async throws {
        let r = compare(try await record(), .plan("claude-pro"))
        XCTAssertTrue(r.unknowns.contains(.creditOnlyModel("Fable")))
    }

    // MARK: Custom targets, ratios, prices

    /// A custom 75 %: 60 % of today's allowance is 80 % of it; 75 % is full; 90 % is over.
    func testCustomTarget() async throws {
        let result = try await record(weekly: { _ in 60 })
        XCTAssertEqual(Set(shares(compare(result, .custom(percent: 75)), .accountWeekly)), [80])
    }

    func testCustomFullAndOver() async throws {
        var r = compare(try await record(weekly: { _ in 75 }), .custom(percent: 75))
        guard case .full(let limit, _) = r.outcome else { return XCTFail("\(r.outcome)") }
        XCTAssertEqual(limit, .accountWeekly)
        r = compare(try await check(tool: .claude, asOf: 60 * day), .custom(percent: 62.5))
        guard case .tooSmall = r.outcome else { return XCTFail("\(r.outcome)") }
        XCTAssertEqual(Set(shares(r, .accountWeekly)), [120])
    }

    /// Near misses at the edge of the target: 75.01 % of today against 75 % is over, not full.
    func testJustOverTheTargetIsTooSmall() async throws {
        let r = compare(try await record(weekly: { _ in 75.01 }), .custom(percent: 75))
        guard case .tooSmall(_, let weeks, let worst) = r.outcome else { return XCTFail("\(r.outcome)") }
        XCTAssertEqual(weeks, 8)
        XCTAssertGreaterThan(worst.share?.value ?? 0, 100)
        XCTAssertLessThan(worst.share?.value ?? 0, 100.02, "unrounded")
    }

    /// Ultra: the weekly ratio from Max is derived, an estimate; it has no 5-hour limit for a
    /// verified account, said as that.
    func testUltraIsEstimatedAndHasNoFiveHourLimitForAVerifiedAccount() async throws {
        let r = compare(try await record(), .plan("claude-ultra"))
        XCTAssertTrue(r.unknowns.contains(.estimatedRatio(limit: "weekly")))
        XCTAssertTrue(r.unknowns.contains(.absentLimit(limit: "five_hour", condition: "verified_account")))
        XCTAssertEqual(Set(shares(r, .accountWeekly)), [7])
        XCTAssertTrue(r.weeks.allSatisfy { $0.share?.estimated ?? true })
        XCTAssertTrue(shares(r, .accountFiveHour).isEmpty)
    }

    /// An oversized upgrade: Pro at 8 % weekly and 6 % short, eight watched weeks: Max would be
    /// 1.6 % busy at most; under half, the current plan already enough. $80 more a month.
    func testOversizedUpgrade() async throws {
        let r = compare(try await record(plan: "pro", weekly: { _ in 8 }, five: { _ in 6 }),
                        .plan("claude-max"), current: "claude-pro")
        guard case .oversized(let busiest) = r.outcome else { return XCTFail("\(r.outcome) \(r.unknowns)") }
        XCTAssertEqual(busiest.share?.value ?? 0, 1.6, accuracy: 1e-9)
        XCTAssertEqual(r.priceDifference, 80)
    }

    /// Codex has no ratio: a named plan gets no number, the custom comparison still works.
    func testCodexIsCustomOnly() async throws {
        try await history(from: 0, to: 60 * day, weekly: { _ in 40 })
        let result = try await check(asOf: 60 * day)
        var r = PlanComparison.compare(history: result.weeklyHistory, current: table.row("codex-plus"),
                                       target: .plan("codex-pro-100"), range: .eight, table: table,
                                       asOf: date(60 * day))
        XCTAssertFalse(r.weeks.isEmpty, "the weeks are still returned")
        XCTAssertTrue(r.weeks.allSatisfy { !$0.projected && $0.share == nil }, "with no projection")
        XCTAssertTrue(r.unknowns.contains(.noRatio(limit: "weekly", .missing)))
        XCTAssertEqual(r.outcome, .noUsablePeriods)
        r = PlanComparison.compare(history: result.weeklyHistory, current: table.row("codex-plus"),
                                   target: .custom(percent: 50), range: .eight, table: table, asOf: date(60 * day))
        XCTAssertEqual(Set(shares(r, .accountWeekly)), [80])
    }

    /// The range chooses the weeks shown and nothing else.
    func testTheRangeChangesNothingElse() async throws {
        let result = try await record()
        for range in PlanComparison.Range.allCases {
            let r = compare(result, .plan("claude-pro"), range: range)
            XCTAssertEqual(r.weeks.filter { $0.limit == .accountWeekly }.count, range.rawValue)
        }
        let again = try await check(tool: .claude, asOf: 60 * day)
        XCTAssertEqual(again.conclusion, result.conclusion)
        XCTAssertEqual(again.action, result.action)
    }

    // MARK: Review c2 (ruling 9)

    /// Max 5x, its tier confirmed by the profile, at `weekly` and `five` throughout.
    func confirmedMax(weekly: @escaping (TimeInterval) -> Double = { _ in 14 }, five: Double = 12,
                      state: PlanCheckState? = nil) async throws -> PlanCheckResult {
        if state == nil {
            var at = 0.0
            while at <= 60 * day {
                let profile = self.profile(pro: false, max: true, tier: "default_claude_max_5x", readAt: at)
                try await write(claude(five: L(five, at + 5 * hour), weekly: L(weekly(at), weeklyReset(at)),
                                       profile: profile, credential: nil, at: at), at: at)
                at += 4 * hour
            }
        }
        return try await check(tool: .claude, asOf: 60 * day, state: state)
    }

    /// Case 1: Max at an entered $15 a month against Pro at $20: $5 more, never $80 less.
    func testTheDifferenceUsesTheEnteredPrice() async throws {
        let plain = try await confirmedMax()
        guard case .rows(let ids)? = plain.plan.identity else { return XCTFail("no rows") }
        var state = PlanCheckState()
        state.enteredPrice = .init(amount: "15", currency: "USD", rows: ids, tier: plain.plan.tier,
                                   at: time(60 * day))
        let found = try await confirmedMax(state: state)
        XCTAssertEqual(found.action, .none(.smallerNotCheaperAtYourPrice))
        var r = found.compare(target: .plan("claude-pro"), table: table)
        XCTAssertEqual(r.priceDifference, 5)
        // Another currency, or a company paying: no difference, and the reason.
        state.enteredPrice?.currency = "EUR"
        r = try await confirmedMax(state: state).compare(target: .plan("claude-pro"), table: table)
        XCTAssertNil(r.priceDifference)
        XCTAssertTrue(r.unknowns.contains(.priceNotComparable))
        state.enteredPrice?.currency = "USD"
        state.payer = .init(.company, at: time(60 * day))
        r = try await confirmedMax(state: state).compare(target: .plan("claude-pro"), table: table)
        XCTAssertNil(r.priceDifference)
    }

    /// Final review 1: a price entered while a company paid belongs to that payer. After "I pay"
    /// no difference rests on it; the list price is used until a personal price is entered.
    func testAnEnteredPriceBelongsToItsPayer() async throws {
        let plain = try await confirmedMax()
        guard case .rows(let ids)? = plain.plan.identity else { return XCTFail("no rows") }
        let at = time(60 * day)
        var state = PlanCheckState().applying(.payer(.company), at: at)
        state = state.applying(.price(amount: "15", currency: "USD", rows: ids, word: nil, tier: plain.plan.tier,
                                      payer: .company), at: at)
        state = state.applying(.payer(.developer), at: at)
        let found = try await confirmedMax(state: state)
        XCTAssertEqual(found.payer.value, .developer)
        XCTAssertFalse(try XCTUnwrap(found.state.enteredPrice).belongs(to: found.plan, payer: .developer))
        XCTAssertEqual(found.compare(target: .plan("claude-pro"), table: table).priceDifference, -80,
                       "the list price, not the company's")
        XCTAssertNotEqual(found.action, .none(.smallerNotCheaperAtYourPrice))
    }

    /// Case 2: eight quiet Pro weeks and an open week at 100 %: access is blocked, so Max is
    /// never called more than needed, nor a fit.
    func testAnUpgradeIsNeverOversizedWhileBlocked() async throws {
        let found = try await record(plan: "pro", weekly: { $0 >= 59.5 * self.day ? 100 : 10 }, five: { _ in 5 })
        XCTAssertEqual(found.conclusion, .blocking)
        let r = compare(found, .plan("claude-max"), current: "claude-pro")
        if case .oversized = r.outcome { XCTFail("oversized while blocked") }
        if case .fits = r.outcome { XCTFail("a fit while blocked") }
    }

    /// Case 2: the 5-hour field absent throughout: eight weekly rows cannot establish eight weeks
    /// on both limits.
    func testAnUpgradeIsNeverOversizedWithAnUnreadLimit() async throws {
        let found = try await record(plan: "pro", weekly: { _ in 8 }, five: { _ in nil })
        let r = compare(found, .plan("claude-max"), current: "claude-pro")
        if case .oversized = r.outcome { XCTFail("oversized with the 5-hour limit unread") }
    }

    /// Case 2 and ruling 10: a model full in each of the four recent weeks, taken from the
    /// record: never oversized, never a fit.
    func testAnUpgradeIsNeverOversizedWhileAModelRunsOut() async throws {
        try await history(.claude, from: 0, to: 60 * day, plan: "pro", five: { _ in 6 }, weekly: { _ in 8 },
                          models: { t in
            let full = t >= 31 * self.day && self.weeklyReset(t) - t <= self.day
            return [M(key: "m1", used: full ? 100 : 10, reset: self.weeklyReset(t))]
        })
        let found = try await check(tool: .claude, asOf: 60 * day)
        let r = compare(found, .plan("claude-max"), current: "claude-pro")
        if case .oversized = r.outcome { XCTFail("oversized while a model runs out") }
        if case .fits = r.outcome { XCTFail("a fit while a model runs out") }
        XCTAssertTrue(r.unknowns.contains(.modelLimit("m1")), "\(r.unknowns)")
    }

    /// Ruling 28 e: Max → Ultra projects the Fable weekly limit, always as an estimate; any
    /// other model limit stays unprojected.
    func testMaxToUltraProjectsFableAsAnEstimate() async throws {
        try await history(.claude, from: 0, to: 60 * day, plan: "max", five: { _ in 6 }, weekly: { _ in 40 },
                          models: { t in [M(key: "Fable", used: 60, reset: self.weeklyReset(t)),
                                          M(key: "m1", used: 20, reset: self.weeklyReset(t))] })
        let found = try await check(tool: .claude, asOf: 60 * day)
        let r = compare(found, .plan("claude-ultra"))
        let fable = r.weeks.filter { $0.limit.model == "Fable" }
        XCTAssertFalse(fable.isEmpty)
        XCTAssertTrue(fable.allSatisfy(\.projected), "\(fable)")
        XCTAssertEqual(fable.compactMap { $0.share?.value }.max() ?? 0, 30, accuracy: 1e-9)
        XCTAssertTrue(fable.compactMap(\.share).allSatisfy(\.estimated))
        XCTAssertFalse(r.unknowns.contains(.modelLimit("Fable")), "\(r.unknowns)")
        XCTAssertTrue(r.unknowns.contains(.modelLimit("m1")), "\(r.unknowns)")
        // Pro has no pair: Fable stays unprojected there.
        let pro = compare(found, .plan("claude-pro"))
        XCTAssertTrue(pro.unknowns.contains(.modelLimit("Fable")), "\(pro.unknowns)")
        // Only in the listed direction. From Ultra as the current row, Max gets no Fable
        // projection; the account's weekly ratio still works both ways.
        let down = compare(found, .plan("claude-max"), current: "claude-ultra")
        XCTAssertTrue(down.unknowns.contains(.modelLimit("Fable")), "\(down.unknowns)")
        XCTAssertTrue(down.weeks.filter { $0.limit.model == "Fable" }.allSatisfy { !$0.projected })
        XCTAssertTrue(down.weeks.contains { $0.limit == .accountWeekly && $0.projected })
    }

    /// Case 3: seven light weeks, then 0 → 84 → 35 → 46: at least 95, at most 130. Against a
    /// custom 100 % no reassurance; against 90 % too small.
    func testAnUpperBoundOverTheTargetWithholdsTheFit() async throws {
        let found = try await record(weekly: { t in
            switch t {
            case 52 * self.day..<53 * self.day: return 0
            case 53 * self.day..<55 * self.day: return 84
            case 55 * self.day..<56 * self.day: return 35
            case 56 * self.day..<59 * self.day: return 46
            default: return 10
            }
        })
        var r = compare(found, .custom(percent: 100))
        guard case .demandUnknown = r.outcome else { return XCTFail("\(r.outcome)") }
        r = compare(found, .custom(percent: 90))
        guard case .tooSmall(_, _, let worst) = r.outcome else { return XCTFail("\(r.outcome)") }
        XCTAssertEqual(worst.share?.value ?? 0, 95 * 100 / 90, accuracy: 1e-9)
    }

    /// Case 3: full at 100 % with the last 48 hours unread: the reading is a minimum, never an
    /// exact full allowance.
    func testACappedWeekWithAGapIsNeverExactlyFull() async throws {
        let found = try await record(weekly: { (55 * self.day..<57 * self.day).contains($0) ? 100 : 10 },
                                     skip: { (57 * self.day..<59 * self.day).contains($0) })
        let r = compare(found, .custom(percent: 100))
        if case .full = r.outcome { XCTFail("full from a capped minimum") }
        guard case .demandUnknown = r.outcome else { return XCTFail("\(r.outcome)") }
    }

    /// Case 9: use equal to a custom target is exactly full, whichever way the division rounds;
    /// a hair over the target is a fit, a hair under it too small.
    func testExactlyTheCustomTargetIsFull() async throws {
        for use in [78.0, 97] {
            try await clear()
            let found = try await record(weekly: { _ in use })
            var r = compare(found, .custom(percent: use))
            guard case .full(_, let worst) = r.outcome else { return XCTFail("\(use): \(r.outcome)") }
            XCTAssertEqual(worst.share?.value, 100, "\(use)")
            r = compare(found, .custom(percent: use + 0.01))
            guard case .fits = r.outcome else { return XCTFail("\(use) + 0.01: \(r.outcome)") }
            r = compare(found, .custom(percent: use - 0.01))
            guard case .tooSmall(_, let weeks, _) = r.outcome else { return XCTFail("\(use) - 0.01: \(r.outcome)") }
            XCTAssertEqual(weeks, 8)
        }
    }

    /// Ruling 10: a model limit is compared from the record: a custom share applies to it; a
    /// named plan returns its weeks with no projection, and the reason.
    func testModelLimitsAreComparedFromTheRecord() async throws {
        try await history(.claude, from: 0, to: 60 * day, plan: "max", five: { _ in 12 }, weekly: { _ in 14 },
                          models: { t in [M(key: "m1", used: 30, reset: self.weeklyReset(t))] })
        let found = try await check(tool: .claude, asOf: 60 * day)
        let m1 = try XCTUnwrap(found.weeklyHistory.limits.first { $0.limit.model == "m1" }?.limit)
        var r = compare(found, .custom(percent: 50))
        XCTAssertEqual(Set(shares(r, m1)), [60])
        r = compare(found, .plan("claude-pro"))
        XCTAssertFalse(r.weeks.filter { $0.limit == m1 }.isEmpty, "its weeks are returned")
        XCTAssertTrue(shares(r, m1).isEmpty, "no ratio projects a model limit")
        XCTAssertTrue(r.unknowns.contains(.modelLimit("m1")))
    }

    // MARK: Review c2-2 (ruling 14)

    /// Case 3: on Pro, 8 → 84 → 0 → 46 in one watched week proves 130 % of today's allowance.
    /// The current plan is not enough, so Max is never more than needed, nor any target a fit.
    func testAProvenExcessOverTodaysAllowanceVetoesOversizedAndAWholePlanFit() async throws {
        let found = try await record(plan: "pro", weekly: { t in
            switch t {
            case 53 * self.day..<54 * self.day: return 84
            case 54 * self.day..<55 * self.day: return 0
            case 55 * self.day..<59 * self.day: return 46
            default: return 8
            }
        }, five: { _ in 6 })
        var r = compare(found, .plan("claude-max"), current: "claude-pro")
        XCTAssertEqual(shares(r, .accountWeekly).max() ?? 0, 26, accuracy: 1e-9)
        if case .oversized = r.outcome { XCTFail("oversized while today's allowance was exceeded") }
        XCTAssertTrue(r.unknowns.contains(.currentExceeded(1)), "\(r.unknowns)")
        r = compare(found, .custom(percent: 200))
        XCTAssertFalse(r.fitsEveryLimit, "\(r.outcome) \(r.unknowns)")
    }

    /// Case 3: eight light weeks and an open week already at 95 % with six days left: neither
    /// oversized nor a whole-plan fit. Kept apart from the completed counts.
    func testANearlyFullOpenWeekVetoesOversizedAndAWholePlanFit() async throws {
        let found = try await record(plan: "pro", weekly: { $0 >= 59 * self.day ? 95 : 10 }, five: { _ in 5 })
        var r = compare(found, .plan("claude-max"), current: "claude-pro")
        if case .oversized = r.outcome { XCTFail("oversized with the open week nearly full") }
        XCTAssertTrue(r.unknowns.contains(.openWeekNearlyFull(.accountWeekly, percent: 95, acrossResets: false)), "\(r.unknowns)")
        XCTAssertFalse(r.unknowns.contains { if case .gaps = $0 { true } else { false } }, "the open week is no completed week")
        r = compare(found, .custom(percent: 50))
        guard case .fits = r.outcome else { return XCTFail("\(r.outcome)") }
        XCTAssertFalse(r.fitsEveryLimit, "\(r.unknowns)")
    }

    /// Case 3: disruption reported as `Often` keeps an upgrade from being called more than needed.
    func testDisruptionReportedOftenVetoesOversized() async throws {
        try await history(.claude, from: 0, to: 60 * day, plan: "pro", five: { _ in 6 }, weekly: { _ in 8 })
        let found = try await check(tool: .claude, asOf: 60 * day, answer: .often)
        let r = compare(found, .plan("claude-max"), current: "claude-pro")
        if case .oversized = r.outcome { XCTFail("oversized while work is often disrupted") }
        XCTAssertTrue(r.unknowns.contains(.disruptionReported), "\(r.unknowns)")
        XCTAssertFalse(compare(found, .custom(percent: 50)).fitsEveryLimit)
    }

    /// Case 4: Pro through day 59.6, then `max` and 100 % from day 59.7: the change is pending,
    /// so no claim rests on today's tier or price.
    func testAnUnsettledPlanChangeReachesCompare() async throws {
        try await history(.claude, from: 0, to: 59.6 * day, plan: "pro", five: { _ in 6 }, weekly: { _ in 8 })
        try await history(.claude, from: 59.7 * day, to: 60 * day, every: 2 * hour, plan: "max",
                          five: { _ in 6 }, weekly: { _ in 100 })
        let found = try await check(tool: .claude, asOf: 60 * day)
        XCTAssertNotNil(found.plan.pending, "the change is pending")
        let r = found.compare(target: .plan("claude-max"), table: table)
        if case .oversized = r.outcome { XCTFail("oversized against a tier nobody knows now") }
        XCTAssertNil(r.priceDifference, "no price for a plan not settled")
        XCTAssertTrue(r.unknowns.contains(.planChanging), "\(r.unknowns)")
        XCTAssertFalse(found.compare(target: .custom(percent: 50), table: table).fitsEveryLimit)
    }

    /// Case 5: eight Pro weeks at 10 % with no 5-hour field: the short limit is unread for a
    /// custom target and for Ultra, which has none of its own; the weekly estimate stays.
    func testAnUnreadShortLimitCountsForCustomTargetsAndTheCurrentPlan() async throws {
        let found = try await record(plan: "pro", weekly: { _ in 10 }, five: { _ in nil })
        var r = compare(found, .custom(percent: 75), current: "claude-pro")
        XCTAssertTrue(r.unknowns.contains(.notRead(limit: "five_hour")), "\(r.unknowns)")
        XCTAssertFalse(r.fitsEveryLimit)
        XCTAssertEqual(Set(shares(r, .accountWeekly)), [10 * 100 / 75.0], "the weekly estimate stays")
        r = compare(found, .plan("claude-ultra"), current: "claude-pro")
        if case .oversized = r.outcome { XCTFail("oversized with today's short limit unread") }
        XCTAssertTrue(r.unknowns.contains(.notRead(limit: "five_hour")), "\(r.unknowns)")
        if case .roomToSpare = found.conclusion { XCTFail("room to spare with the short limit unread") }
    }

    /// Case 8: a Codex model on deadlines two days after the account's, full from day 54 until its
    /// renewal on day 61, across the edge of the account's windows on day 59: one event, but its
    /// cap holds in both windows, so neither is an exact full week.
    func testACapIsCarriedIntoEverySlotItTouches() async throws {
        let m1 = PlanCheckLimit(slot: "secondary", model: "m1", seconds: 604_800)
        try await history(from: 0, to: 67 * day, models: { t in
            [M(key: "m1", used: (54 * self.day..<61 * self.day).contains(t) ? 100 : 10,
               reset: self.weeklyReset(t, shift: 2 * self.day))]
        })
        let found = try await check(asOf: 67 * day)
        let r = compare(found, .custom(percent: 100), current: "codex-plus")
        if case .full = r.outcome { XCTFail("full from a capped week") }
        guard case .demandUnknown = r.outcome else { return XCTFail("\(r.outcome)") }
        XCTAssertTrue(r.unknowns.contains(.capped(2)), "\(r.unknowns)")
        XCTAssertEqual(r.weeks.filter { $0.limit == m1 && $0.capped }.count, 2)
    }

    // MARK: Review c2-2, stronger tests

    /// A whole-plan fit: Max at 14 % weekly and 12 % short against a custom half: every limit read,
    /// covered and bounded.
    func testAWholePlanFit() async throws {
        let r = compare(try await record(), .custom(percent: 50))
        guard case .fits = r.outcome else { return XCTFail("\(r.outcome)") }
        XCTAssertTrue(r.fitsEveryLimit, "\(r.unknowns)")
    }

    /// Derived Max → Ultra: a week at exactly 100 % of today's allowance across a refill (60 → 0 →
    /// 40) is 50 % of Ultra: not under half, so not oversized; without that week, oversized.
    func testExactlyHalfOfUltraIsNotOversized() async throws {
        let busy = { (t: TimeInterval) -> Double? in
            switch t {
            case 45 * self.day..<47 * self.day: return 60
            case 47 * self.day..<48 * self.day: return 0
            case 48 * self.day..<52 * self.day: return 40
            default: return nil
            }
        }
        var found = try await record(weekly: { busy($0) ?? 14 })
        var r = compare(found, .plan("claude-ultra"))
        XCTAssertEqual(r.worst?.share?.value, 50)
        XCTAssertFalse(r.unknowns.contains { if case .currentExceeded = $0 { true } else { false } })
        if case .oversized = r.outcome { XCTFail("oversized at exactly half") }
        try await clear()
        found = try await record()
        r = compare(found, .plan("claude-ultra"))
        guard case .oversized(let busiest) = r.outcome else { return XCTFail("\(r.outcome) \(r.unknowns)") }
        XCTAssertEqual(busiest.share?.value ?? 0, 7, accuracy: 1e-9)
    }

    /// A quiet model limit a named plan cannot project keeps an upgrade from being oversized.
    func testAQuietUnprojectedModelKeepsAnUpgradeFromOversized() async throws {
        try await history(.claude, from: 0, to: 60 * day, plan: "pro", five: { _ in 6 }, weekly: { _ in 8 },
                          models: { t in [M(key: "m1", used: 0, reset: self.weeklyReset(t))] })
        let found = try await check(tool: .claude, asOf: 60 * day)
        let r = compare(found, .plan("claude-max"), current: "claude-pro")
        XCTAssertTrue(r.unknowns.contains(.modelLimit("m1")), "\(r.unknowns)")
        XCTAssertFalse(r.unknowns.contains { if case .notRead = $0 { true } else { false } })
        if case .oversized = r.outcome { XCTFail("oversized beside an unprojected model") }
        XCTAssertFalse(r.fitsEveryLimit)
    }

    // MARK: Final review (ruling 19)

    /// Final review 2: eight light Pro weeks, then 84 → 0 → 46 in the open week: at least 130 %
    /// of today's allowance this week. Max is never oversized, a custom 200 % never a whole-plan fit.
    func testAnOpenWeekOverTodaysAllowanceVetoesReassurance() async throws {
        let found = try await record(plan: "pro", weekly: { t in
            switch t {
            case 59.1 * self.day..<59.4 * self.day: return 84
            case 59.4 * self.day..<59.6 * self.day: return 0
            case 59.6 * self.day..<70 * self.day: return 46
            default: return 8
            }
        }, five: { _ in 6 })
        XCTAssertEqual(found.weeklyHistory.open?.atLeast ?? 0, 130, accuracy: 1e-9)
        var r = compare(found, .plan("claude-max"), current: "claude-pro")
        if case .oversized = r.outcome { XCTFail("oversized while this week passed today's allowance") }
        XCTAssertTrue(r.unknowns.contains(.openWeekExceeded(.accountWeekly)), "\(r.unknowns)")
        r = compare(found, .custom(percent: 200), current: "claude-pro")
        XCTAssertFalse(r.fitsEveryLimit, "\(r.outcome) \(r.unknowns)")
    }

    /// Final review 2: eight 10 % Pro weeks with one 5-hour reading. Ultra has no 5-hour limit,
    /// but today's plan has one nobody watched: never "your current plan already covered every week".
    func testAnUnwatchedCurrentLimitKeepsAnUpgradeFromOversized() async throws {
        let found = try await record(plan: "pro", weekly: { _ in 10 }, five: { $0 == 58 * self.day ? 6 : nil })
        let r = compare(found, .plan("claude-ultra"), current: "claude-pro")
        if case .oversized = r.outcome { XCTFail("oversized with today's 5-hour limit unwatched: \(r.unknowns)") }
        XCTAssertTrue(r.unknowns.contains(.notWatched(limit: .accountFiveHour, weeks: 8)), "\(r.unknowns)")
        XCTAssertFalse(r.fitsEveryLimit)
    }

    /// Final review 6: one completed week of Pro readings, a model whose week ends three days
    /// after the overall one. Gaps are counted for each limit on its own dates, never added up.
    func testGapsAreCountedForEachLimitOnItsOwnDates() async throws {
        try await history(.claude, from: 52 * day, to: 60 * day, plan: "pro", five: { _ in 6 }, weekly: { _ in 10 },
                          models: { t in [M(key: "m1", used: 20, reset: self.weeklyReset(t, shift: 3 * self.day))] })
        let found = try await check(tool: .claude, asOf: 60 * day)
        let m1 = try XCTUnwrap(found.weeklyHistory.limits.first { $0.limit.model == "m1" }?.limit)
        let r = compare(found, .custom(percent: 100), current: "claude-pro")
        let gaps = r.unknowns.compactMap { u -> (PlanCheckLimit, Int)? in
            if case .gaps(let limit, let k) = u { (limit, k) } else { nil }
        }
        XCTAssertTrue(gaps.allSatisfy { $0.1 <= 8 }, "\(gaps)")
        XCTAssertEqual(gaps.first { $0.0 == .accountWeekly }?.1, 7, "\(gaps)")
        XCTAssertEqual(gaps.first { $0.0 == m1 }?.1, 7, "\(gaps)")
    }

    /// Final review 6: a monthly-only account reports no weekly limit: it isn't compared as eight
    /// missing weeks beside eight monthly figures.
    func testALimitNeverReportedIsNotCountedAsGaps() async throws {
        let account = try await monthlyAccount("compare", caps: { _ in 1_000 }, until: offset(3, 10))
        let found = try await check(account, asOf: offset(3, 10))
        let r = PlanComparison.compare(history: found.weeklyHistory, current: nil, target: .custom(percent: 100),
                                       range: .eight, table: table, asOf: date(offset(3, 10)))
        XCTAssertFalse(r.weeks.contains { $0.limit == .accountWeekly }, "\(r.weeks.map(\.limit))")
        XCTAssertFalse(r.unknowns.contains { if case .gaps(.accountWeekly, _) = $0 { true } else { false } }, "\(r.unknowns)")
    }

    /// Final review 7: a saved reset the provider proves kept the week open: demand is unknown,
    /// but the limit wasn't full. Kept apart from a week that ran out.
    func testASavedResetIsNotAFullLimit() async throws {
        try await history(from: 0, to: 63 * day)
        let d = deadline(week: 2), a = d - 3 * day + 2 * hour
        try await flush()
        held = []
        // 92 % and three saved resets, then 0 % and two: a refill the provider's count proves.
        try await write(codex(five: L(5, a + 5 * hour), weekly: L(92, d), saved: SavedResets(count: 3, complete: true),
                              at: a), at: a)
        try await write(codex(five: L(5, a + 5 * hour), weekly: L(0, d), saved: SavedResets(count: 2, complete: true),
                              at: a + 2 * minute), at: a + 2 * minute)
        let found = try await check()
        XCTAssertTrue(found.weeklyHistory.completed.contains(where: \.rescued), "the fixture proves a rescue")
        let r = PlanComparison.compare(history: found.weeklyHistory, current: table.row("codex-plus"),
                                       target: .custom(percent: 100), range: .eight, table: table, asOf: date(end))
        let saved = try XCTUnwrap(r.weeks.first { $0.rescued })
        XCTAssertFalse(saved.capped, "a saved reset is not a full limit")
        XCTAssertTrue(r.unknowns.contains(.rescued(1)), "\(r.unknowns)")
        XCTAssertFalse(r.unknowns.contains { if case .capped = $0 { true } else { false } }, "\(r.unknowns)")
        guard case .demandUnknown = r.outcome else { return XCTFail("\(r.outcome)") }
    }

    func clear() async throws {
        try await flush()
        held = []
        try await store.withPool { pool in try pool.write { db in
            for t in ["reading_runs", "quota_series", "poll_snapshots", "model_limit_series"] {
                try db.execute(sql: "DELETE FROM \(t)")
            }
        } }
    }

    /// A price difference only in one currency, interval and payer: Team seats have no list
    /// price for one person.
    func testPriceOnlyWhenComparable() throws {
        XCTAssertNil(PlanComparison.priceDifference(current: table.row("claude-team-standard"),
                                                    target: table.row("claude-team-premium")))
        XCTAssertEqual(PlanComparison.priceDifference(current: table.row("claude-max"),
                                                      target: table.row("claude-pro")), -80)
        // With prices on both sides: only one currency and the same payer give a difference.
        let pro = table.row("claude-pro")
        let usd = PlanTable.Price(amount: "100", currency: "USD", from: "2026-12-16", until: nil)
        let eur = PlanTable.Price(amount: "100", currency: "EUR", from: "2026-12-16", until: nil)
        XCTAssertEqual(PlanComparison.priceDifference(price: usd, payer: .developer, target: pro), -80)
        XCTAssertNil(PlanComparison.priceDifference(price: eur, payer: .developer, target: pro), "currency")
        XCTAssertNil(PlanComparison.priceDifference(price: usd, payer: .company, target: pro), "payer")
        XCTAssertNil(PlanComparison.priceDifference(price: usd, payer: .unknown, target: pro), "payer unknown")
        XCTAssertNil(PlanComparison.priceDifference(price: nil, payer: .developer, target: pro), "no price")
    }

    /// A week that hit its limit is capped: demand above it is unknown, even far under the target.
    func testACappedWeekWithholdsReassurance() async throws {
        let found = try await record(weekly: { (55 * self.day..<56 * self.day).contains($0) ? 100 : 10 })
        let r = compare(found, .custom(percent: 200))
        XCTAssertTrue(r.unknowns.contains(.capped(1)), "\(r.unknowns)")
        guard case .demandUnknown = r.outcome else { return XCTFail("\(r.outcome)") }
    }

    /// Ruling 8 through to the outcome: older weeks under a bare `max` at 90 % are shown as
    /// assumed estimates over a 75 % target, but the outcome rests on the weeks of the plan now.
    func testAssumedWeeksNeverDecideTheOutcome() async throws {
        try await history(.claude, from: 45 * day, to: 60 * day, plan: "max", five: { _ in 12 }, weekly: { _ in 14 })
        try await flush()
        held = []
        let older = stride(from: 31.1, to: 44.9, by: 1.0).map { d in
            EarlyLook.Older.Reading(at: time(d * day), percent: 90, reset: time(weeklyReset(d * day)), source: .kvotar)
        }
        let found = PlanCheck.evaluate(.init(
            tool: .claude, account: claudeKey, runs: try await runs(.claude), table: table, asOf: date(60 * day),
            calendar: utcCalendar, state: .init(),
            older: .init(readings: older, words: [.init(at: time(0), word: "max")], planNow: "max")))
        let r = compare(found, .custom(percent: 75))
        let assumed = r.weeks.filter { $0.share?.assumed == true }
        XCTAssertFalse(assumed.isEmpty)
        XCTAssertTrue(assumed.allSatisfy { $0.share?.versusTarget == .above && $0.share?.estimated == true })
        XCTAssertTrue(r.unknowns.contains(.assumedPlan(assumed.count)), "\(r.unknowns)")
        if case .tooSmall = r.outcome { XCTFail("an assumed week decided the outcome") }
        XCTAssertFalse(r.fitsEveryLimit)
    }
}

/// Ruling 8: an older week whose plan is uncertain is still compared, as an estimate on the
/// assumption that the allowance then was today's; it never decides the outcome.
final class PlanComparisonOlderWeekTests: XCTestCase {

    func row(_ percent: Double, claim: EarlyLook.Hit.Claim, start: Int) -> PlanCheckHistory.Week {
        let reading = EarlyLook.Older.Reading(at: start + 3_600, percent: percent, reset: start + 604_800,
                                              source: .kvotar)
        return .init(limit: .accountWeekly, period: .init(start: start, end: start + 604_800, isOpen: false),
                     observed: nil, earlierPeak: reading, earlierClaim: claim,
                     countedPeak: claim.counts ? percent : nil, countedReading: claim.counts ? reading : nil, atLeast: nil, atMost: nil, highPeak: nil,
                     tight: false, possiblyTight: false,
                     covered: false, hit: nil, datedHits: [], rescued: false, possiblyRescued: false,
                     onCredits: false, closedAccess: false, earlierClosedAccess: false, earlierClosedWhy: nil, missing: nil)
    }

    func testAnUncertainOlderWeekIsAnAssumedEstimate() {
        let scale = PlanComparison.Scale(percent: nil, ratio: 5, estimated: false)
        let week = PlanComparison.week(row(30, claim: .uncertain, start: 0), limit: .accountWeekly, scale: scale)
        XCTAssertEqual(week.share, .init(value: 150, atLeast: true, estimated: true, assumed: true,
                                         versusTarget: .above, mostVersusTarget: nil))
        let other = PlanComparison.week(row(30, claim: .otherTier, start: 0), limit: .accountWeekly, scale: scale)
        XCTAssertNil(other.share, "another plan's reading is not this plan's use")
    }
}
