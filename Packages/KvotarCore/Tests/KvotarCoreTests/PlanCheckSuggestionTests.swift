import XCTest
@testable import KvotarCore

/// The one action per result (docs/spec/stops-and-plan-check.md, "Who pays, and who can act" and
/// the two suggestion tables), over the shipped plan table and the real run writer.
final class PlanCheckSuggestionTests: PlanCheckRuleTestCase {

    // MARK: Histories

    func account(_ name: String, _ tool: Tool = .codex) -> AccountKey {
        AccountKey(rawValue: "\(tool.rawValue):synthetic-\(name)")
    }

    func weeklyTwice(_ a: AccountKey, plan: String) async throws {
        try await history(to: end, plan: plan, account: a)
        try await weeklyRunOut(before: deadline(week: 0), account: a, plan: plan)
        try await weeklyRunOut(before: deadline(week: 2), account: a, plan: plan)
    }

    func fiveHourThrice(_ a: AccountKey, plan: String) async throws {
        try await history(to: end, plan: plan, account: a)
        for d in [50.0, 53, 56] {
            try await fiveHourStop(at: d * day + 9 * hour, minutes: 30, account: a, plan: plan)
        }
    }

    /// Blocked now by the weekly limit, its reset three days away.
    func blockedNow(_ a: AccountKey, plan: String) async throws -> TimeInterval {
        try await history(to: end, plan: plan, account: a)
        var t = end + hour
        while t <= end + hour + 30 * minute {
            try await write(codex(five: L(20, end + 5 * hour), weekly: L(100, 66 * day), plan: plan,
                                  account: a, at: t), at: t)
            t += 5 * minute
        }
        return end + hour + 30 * minute
    }

    func stoppedWithCredits(_ a: AccountKey, plan: String) async throws -> TimeInterval {
        try await history(to: end, plan: plan, account: a)
        try await write(codex(five: L(20, end + 6 * hour), weekly: L(30, 66 * day), plan: plan,
                              account: a, flag: true, signals: [.provider], balance: 5,
                              at: end + hour), at: end + hour)
        return end + hour + minute
    }

    func compare(_ result: PlanCheckResult, file: StaticString = #filePath,
                 line: UInt = #line) throws -> PlanCheckResult.Comparison {
        guard case .compare(let comparison) = result.action else {
            XCTFail("no comparison: \(result.action)", file: file, line: line)
            throw XCTSkip()
        }
        return comparison
    }

    func plan(_ id: String) -> PlanCheckResult.PlanChoice {
        .init(rowID: id, price: table.row(id)?.price, entered: nil)
    }

    // MARK: The developer pays

    func testTheDeveloperTable() async throws {
        let plus = plan("codex-plus")
        let larger = PlanCheckResult.Option.larger(plan("codex-pro-100"), statedLarger: [], ifOn: nil)

        let weekly = account("dev-weekly")
        try await weeklyTwice(weekly, plan: "plus")
        var found = try await check(weekly)
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
        XCTAssertEqual(try compare(found), .init(options: [larger, .credits, .keep(plus)], ranked: true,
                                                 stronger: false, spend: nil))

        let five = account("dev-five")
        try await fiveHourThrice(five, plan: "plus")
        found = try await check(five)
        XCTAssertEqual(found.conclusion, .fiveHourKeepsRunningOut(days: 3))
        XCTAssertEqual(try compare(found).options, [.credits, larger, .keep(plus)])

        let blocked = account("dev-blocked")
        var asOf = try await blockedNow(blocked, plan: "plus")
        found = try await check(blocked, asOf: asOf)
        XCTAssertEqual(found.conclusion, .blocking)
        XCTAssertEqual(try compare(found).options,
                       [.credits, larger, .waitForReset(at: time(66 * day)), .keep(plus)])

        let tight = account("dev-tight")
        try await history(to: end, account: tight)
        found = try await check(tight, answer: .often)
        XCTAssertEqual(try compare(found), .init(options: [larger, .credits, .keep(plus)], ranked: false,
                                                 stronger: true, spend: nil))

        let room = account("dev-room")
        try await history(to: end, account: room)
        found = try await check(room)
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
        XCTAssertEqual(try compare(found).options,
                       [.smaller(plan("codex-go"), difference: 12), .keep(plus)])

        let credits = account("dev-credits")
        asOf = try await stoppedWithCredits(credits, plan: "plus")
        found = try await check(credits, asOf: asOf)
        XCTAssertEqual(found.conclusion, .stoppedWithCreditsLeft)
        XCTAssertEqual(found.action, .none(nil))

        // 8 to 10 and 12 to 16: nothing.
        let early = account("dev-early")
        try await history(to: 10 * day, account: early)
        found = try await check(early, asOf: 10 * day)
        XCTAssertEqual(found.action, .none(nil))
        let fits = account("dev-fits")
        try await history(to: end, account: fits)
        try await fiveHourStop(at: 55 * day, minutes: 20, account: fits)
        found = try await check(fits)
        XCTAssertEqual(found.conclusion, .fits)
        XCTAssertEqual(found.action, .none(nil))
    }

    /// One model's limit: another model only where the other limits had room.
    func testAModelsLimit() async throws {
        for (name, otherFull) in [("room", false), ("no-room", true)] {
            let a = account("model-\(name)")
            try await history(to: end, account: a, models: { t in
                [M(key: "m1", used: 10, reset: self.weeklyReset(t)),
                 M(key: "m2", used: 10, reset: self.weeklyReset(t))]
            })
            for d in [deadline(week: 0), deadline(week: 1)] {
                let at = d - hour
                try await write(codex(five: L(5, at + 5 * hour), weekly: L(10, d),
                                      models: [M(key: "m1", used: 100, reset: d),
                                               M(key: "m2", used: otherFull ? 100 : 10, reset: d)],
                                      account: a, at: at), at: at)
            }
            let found = try await check(a)
            // Another model, credits, a larger plan: only the options there are.
            let larger = PlanCheckResult.Option.larger(plan("codex-pro-100"), statedLarger: [], ifOn: nil)
            XCTAssertEqual(try compare(found).options,
                           (otherFull ? [] : [.otherModel("m1")]) + [.credits, larger, .keep(plan("codex-plus"))],
                           name)
        }
    }

    /// Blocked with no limit named, so no reset known: no waiting is offered.
    func testNoWaitWithoutAKnownReset() async throws {
        let a = account("signal-only")
        try await history(to: end, account: a)
        try await write(codex(five: L(20, end + 6 * hour), weekly: L(30, 66 * day), account: a,
                              flag: true, signals: [.provider], balance: 0, at: end + hour),
                        at: end + hour)
        let found = try await check(a, asOf: end + hour + minute)
        XCTAssertEqual(found.conclusion, .blocking)
        XCTAssertNil(found.block?.returnsAt)
        let larger = PlanCheckResult.Option.larger(plan("codex-pro-100"), statedLarger: [], ifOn: nil)
        XCTAssertEqual(try compare(found).options, [.credits, larger, .keep(plan("codex-plus"))])
    }

    /// Max and Ultra can't be told apart: Ultra, unpriced, if on Max. A Team seat: Premium, if on
    /// Standard. A company paying for an individual Plus: a larger plan or credits, no seat.
    func testOptionsWhenTheRowsAreTwo() async throws {
        func claudeTwice(_ a: AccountKey, credential: String?,
                         profile: ((TimeInterval) -> PlanReading)? = nil) async throws {
            var t: TimeInterval = 0
            while t <= end {
                try await write(claude(five: L(5, t + 5 * hour), weekly: L(10, weeklyReset(t)),
                                       profile: profile?(t), credential: credential, account: a, at: t),
                                at: t)
                t += 4 * hour
            }
            for d in [deadline(week: 0), deadline(week: 2)] {
                var r = d - 30 * minute
                while r < d {
                    try await write(claude(five: L(5, r + 5 * hour), weekly: L(100, d), profile: profile?(r),
                                           credential: credential, account: a, at: r), at: r)
                    r += 5 * minute
                }
            }
        }
        let max = account("max-or-ultra", .claude)
        try await claudeTwice(max, credential: "max")
        var found = try await check(max, tool: .claude)
        XCTAssertEqual(found.conclusion.rule, 3)
        XCTAssertEqual(try compare(found).options,
                       [.larger(.init(rowID: "claude-ultra", price: nil, entered: nil), statedLarger: [],
                                ifOn: "claude-max"),
                        .credits, .keep(.init(rowID: nil, price: nil, entered: nil))])

        let team = account("team-pair", .claude)
        try await claudeTwice(team, credential: nil, profile: { t in
            self.profile(pro: false, max: false, organizationType: "claude_team", readAt: t)
        })
        found = try await check(team, tool: .claude)
        XCTAssertEqual(found.conclusion.rule, 3)
        XCTAssertEqual(found.action, .request(.init(
            asks: [.largerSeat(rowID: "claude-team-premium", ifOnRowID: "claude-team-standard")],
            amount: nil, noAmount: nil, assumedAlone: false)))

        let plus = account("company-plus")
        try await weeklyTwice(plus, plan: "plus")
        found = try await check(plus, payer: .company)
        XCTAssertEqual(found.action, .request(.init(asks: [.compareLargerPlanWithCredits], amount: nil,
                                                    noAmount: nil, assumedAlone: false)))
    }

    /// A provider's dated statement for exactly this pair and limit names it; credit spend above
    /// the price difference is compared, and changes no order.
    func testAStatedLargerLimitAndCreditSpend() async throws {
        let personal = ExtraUsage(isEnabled: true, monthlyLimit: 20_000, usedCredits: 90,
                                  currency: "USD", usedCreditsIsCached: false,
                                  managedByOrganization: false, currencyExponent: 2)
        try await history(.claude, to: end, plan: "pro", extra: personal)
        for d in [deadline(week: 0), deadline(week: 1)] {
            var t = d - 30 * minute
            while t < d {
                try await write(claude(five: L(5, t + 5 * hour), weekly: L(100, d), credential: "pro",
                                       extra: personal, at: t), at: t)
                t += 5 * minute
            }
        }
        let found = try await check(tool: .claude)
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
        let comparison = try compare(found)
        XCTAssertEqual(comparison.options,
                       [.larger(plan("claude-max"), statedLarger: ["weekly"], ifOn: nil), .credits,
                        .keep(plan("claude-pro"))])
        XCTAssertEqual(comparison.spend, .init(amount: 90, currency: "USD", difference: 80,
                                               largerRowID: "claude-max"))
    }

    /// Credit spend never creates advice.
    func testSpendNeverCreatesAdvice() async throws {
        let personal = ExtraUsage(isEnabled: true, monthlyLimit: 20_000, usedCredits: 90,
                                  currency: "USD", usedCreditsIsCached: false,
                                  managedByOrganization: false, currencyExponent: 2)
        try await history(.claude, to: end, plan: "pro", extra: personal)
        let found = try await check(tool: .claude)
        XCTAssertNotNil(found.evidence.monthly.creditsThisMonth)
        XCTAssertEqual(found.conclusion, .roomToSpare(.fits))
        XCTAssertEqual(found.action, .none(nil))
    }

    // MARK: Ordinary accounts

    /// Nine weeks read every 4 hours, quiet and then with weekly hits just before days 45 and
    /// 59: Plus, Pro with its own word beside the profile, Max by its flag, and a Team seat.
    func testFourOrdinaryAccounts() async throws {
        func ordinary(_ name: String, _ tool: Tool, credential: String?,
                      profile: ((TimeInterval) -> PlanReading)?, hits: Bool) async throws -> PlanCheckResult {
            let a = account("ordinary-\(name)-\(hits)", tool)
            var t: TimeInterval = 0
            while t <= end {
                let snapshot = tool == .codex
                    ? codex(five: L(5, t + 5 * hour), weekly: L(10, weeklyReset(t)), account: a, at: t)
                    : claude(five: L(5, t + 5 * hour), weekly: L(10, weeklyReset(t)), profile: profile?(t),
                             credential: credential, account: a, at: t)
                try await write(snapshot, at: t)
                t += 4 * hour
            }
            if hits {
                for d in [45 * day, 59 * day] {
                    var r = d - 30 * minute
                    while r < d {
                        let snapshot = tool == .codex
                            ? codex(five: L(5, r + 5 * hour), weekly: L(100, d), account: a, at: r)
                            : claude(five: L(5, r + 5 * hour), weekly: L(100, d), profile: profile?(r),
                                     credential: credential, account: a, at: r)
                        try await write(snapshot, at: r)
                        r += 5 * minute
                    }
                }
            }
            return try await check(a, tool: tool)
        }
        let pro = { (t: TimeInterval) in self.profile(pro: true, max: false, organizationType: "personal", readAt: t) }
        let max = { (t: TimeInterval) in self.profile(pro: false, max: true, readAt: t) }
        let team = { (t: TimeInterval) in
            self.profile(pro: false, max: false, organizationType: "claude_team", readAt: t)
        }

        // Quiet.
        var found = try await ordinary("plus", .codex, credential: nil, profile: nil, hits: false)
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
        XCTAssertEqual(try compare(found).options, [.smaller(plan("codex-go"), difference: 12), .keep(plan("codex-plus"))])
        found = try await ordinary("pro", .claude, credential: "claude_pro_monthly", profile: pro, hits: false)
        XCTAssertEqual(found.plan.rows.map(\.id), ["claude-pro"])
        XCTAssertEqual(found.conclusion, .roomToSpare(.fits))
        XCTAssertEqual(found.action, .none(nil))
        found = try await ordinary("max", .claude, credential: nil, profile: max, hits: false)
        XCTAssertEqual(found.conclusion.rule, 11)
        XCTAssertEqual(found.action, .none(nil))
        found = try await ordinary("team", .claude, credential: "team", profile: team, hits: false)
        XCTAssertEqual(found.conclusion, .roomToSpare(.companySeat))
        XCTAssertEqual(found.action, .none(nil))

        // Two weekly hits.
        found = try await ordinary("plus", .codex, credential: nil, profile: nil, hits: true)
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
        XCTAssertEqual(try compare(found).options,
                       [.larger(plan("codex-pro-100"), statedLarger: [], ifOn: nil), .credits, .keep(plan("codex-plus"))])
        found = try await ordinary("pro", .claude, credential: "claude_pro_monthly", profile: pro, hits: true)
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
        XCTAssertEqual(try compare(found).options,
                       [.larger(plan("claude-max"), statedLarger: ["weekly"], ifOn: nil), .credits,
                        .keep(plan("claude-pro"))])
        found = try await ordinary("max", .claude, credential: nil, profile: max, hits: true)
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
        XCTAssertEqual(try compare(found).options,
                       [.larger(.init(rowID: "claude-ultra", price: nil, entered: nil), statedLarger: [],
                                ifOn: "claude-max"),
                        .credits, .keep(.init(rowID: nil, price: nil, entered: nil))])
        found = try await ordinary("team", .claude, credential: "team", profile: team, hits: true)
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
        XCTAssertEqual(found.action, .request(.init(
            asks: [.largerSeat(rowID: "claude-team-premium", ifOnRowID: "claude-team-standard")],
            amount: nil, noAmount: nil, assumedAlone: false)))
    }

    /// Pro read every 4 hours for nine weeks, the Mac asleep for the 16 hours before every other
    /// reset and polling again at it: the weeks between are watched, and the check answers.
    func testAMacAsleepBeforeEveryOtherReset() async throws {
        let a = account("asleep", .claude)
        try await history(.claude, to: end, plan: "pro", account: a, skip: { t in
            (0...8).contains { k in
                let reset = 3 * self.day + TimeInterval(k) * 7 * self.day
                return k % 2 == 0 && t > reset - 16 * self.hour && t < reset
            }
        })
        let found = try await check(a, tool: .claude)
        XCTAssertEqual(found.evidence.watchedWeeks.count, 4)
        XCTAssertEqual(found.conclusion, .fits)
        XCTAssertEqual(found.action, .none(nil))
    }

    // MARK: A company pays

    func testTheCompanyTable() async throws {
        let weekly = account("co-weekly")
        try await weeklyTwice(weekly, plan: "team")
        var found = try await check(weekly)
        XCTAssertEqual(found.payer, .init(value: .company, told: false))
        XCTAssertEqual(found.action, .request(.init(
            asks: [.largerSeat(rowID: "codex-business-premium", ifOnRowID: "codex-business")],
            amount: nil, noAmount: nil, assumedAlone: false)))

        let five = account("co-five")
        try await fiveHourThrice(five, plan: "team")
        found = try await check(five)
        XCTAssertEqual(found.action, .request(.init(asks: [.creditsForBusyHours], amount: nil,
                                                    noAmount: nil, assumedAlone: false)))

        let blocked = account("co-blocked")
        var asOf = try await blockedNow(blocked, plan: "team")
        found = try await check(blocked, asOf: asOf)
        XCTAssertEqual(found.action, .request(.init(asks: [.optionsUntilReset], amount: nil,
                                                    noAmount: nil, assumedAlone: false)))

        let credits = account("co-credits")
        asOf = try await stoppedWithCredits(credits, plan: "team")
        found = try await check(credits, asOf: asOf)
        XCTAssertEqual(found.action, .request(.init(asks: [.whatStoppedAccess], amount: nil,
                                                    noAmount: nil, assumedAlone: false)))

        let tight = account("co-tight")
        try await history(to: end, plan: "team", account: tight)
        found = try await check(tight, answer: .aFewTimes)
        XCTAssertEqual(found.action, .request(.init(asks: [.whichLimitsApply], amount: nil,
                                                    noAmount: nil, assumedAlone: false)))

        // Room to spare on a seat: a fact, nothing asked.
        let room = account("co-room")
        try await history(to: end, plan: "team", account: room)
        found = try await check(room)
        XCTAssertEqual(found.conclusion, .roomToSpare(.companySeat))
        XCTAssertEqual(found.action, .none(nil))
    }

    /// A seat whose developer says they pay follows the developer's table.
    func testASeatChangedToDeveloperPays() async throws {
        try await weeklyTwice(codexKey, plan: "team")
        let found = try await check(payer: .developer)
        XCTAssertEqual(found.payer, .init(value: .developer, told: true))
        XCTAssertEqual(try compare(found).options,
                       [.larger(plan("codex-business-premium"), statedLarger: [], ifOn: "codex-business"),
                        .keep(.init(rowID: "codex-business", price: nil, entered: nil))])
    }

    /// A limit an administrator sets leads to a request whoever pays.
    func testAnAdministratorsLimit() async throws {
        let feb1 = offset(2, 1)
        let until = offset(3, 1) + 9 * day
        let a = try await monthlyAccount("admin", caps: { $0 < feb1 ? 1_000 : 1_100 }, until: until)
        var found = try await check(a, asOf: until, payer: .developer)
        XCTAssertEqual(found.conclusion, .monthlyKeepsRunningOut(shared: false))
        guard case .request(let request) = found.action else { return XCTFail("\(found.action)") }
        XCTAssertEqual(request.asks, [.higherMonthlyLimit])
        XCTAssertTrue(request.assumedAlone)
        // The higher pace: 1,100 in 24 days of February's 28 is 1,283.3, rounded up to 1,300.
        XCTAssertEqual(request.amount?.value, 1_300)

        // Shared: which limit applies, and no amount.
        found = try await check(a, asOf: until, shared: true)
        XCTAssertEqual(found.action, .request(.init(asks: [.whichMonthlyLimitApplies], amount: nil,
                                                    noAmount: .shared, assumedAlone: false)))

        // Blocked now by that monthly limit, the developer paying: options while blocked.
        let blocked = account("admin-blocked")
        let reset = offset(4, 1)
        try await poll(from: 0, to: end, every: 4 * hour) { at in
            let limit = MonthlyLimit(limitAmount: 1_000, usedAmount: 500, remainingPercent: 50,
                                     resetsAt: self.base + reset)
            return self.codex(five: L(5, at + 5 * self.hour), weekly: L(10, self.weeklyReset(at)),
                              plan: "business", account: blocked, monthly: limit, at: at)
        }
        var t = end + hour
        while t <= end + hour + 30 * minute {
            let limit = MonthlyLimit(limitAmount: 1_000, usedAmount: 1_000, remainingPercent: 0,
                                     resetsAt: base + reset)
            try await write(codex(five: L(20, end + 5 * hour), weekly: L(30, 66 * day), plan: "business",
                                  account: blocked, monthly: limit, at: t), at: t)
            t += 5 * minute
        }
        found = try await check(blocked, asOf: end + hour + 30 * minute, payer: .developer)
        XCTAssertEqual(found.conclusion, .blocking)
        XCTAssertEqual(found.action, .request(.init(asks: [.optionsUntilReset], amount: nil,
                                                    noAmount: nil, assumedAlone: false)))

        // A monthly limit seen for the first time in the block is a change not yet settled: the
        // block stands, and nothing is suggested.
        let new = account("admin-new-limit")
        try await history(to: end, plan: "business", account: new)
        t = end + hour
        while t <= end + hour + 30 * minute {
            let limit = MonthlyLimit(limitAmount: 1_000, usedAmount: 1_000, remainingPercent: 0,
                                     resetsAt: base + reset)
            try await write(codex(five: L(20, end + 5 * hour), weekly: L(30, 66 * day), plan: "business",
                                  account: new, monthly: limit, at: t), at: t)
            t += 5 * minute
        }
        found = try await check(new, asOf: end + hour + 30 * minute, payer: .developer)
        XCTAssertEqual(found.conclusion, .blocking)
        XCTAssertEqual(found.block?.holding.contains(where: \.isMonthly), true)
        XCTAssertEqual(found.plan.pending?.field, .limits)
        XCTAssertEqual(found.action, .none(.pendingChange))
    }

    /// The credits an organization manages, at their cap while blocked: which credit limit
    /// applies (rule 6), or, under rule 3 on a seat, the plan ask first and the credit limit as a
    /// separate ask.
    func testAnAdministratorsCreditLimit() async throws {
        let capped = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 50,
                                currency: "USD", usedCreditsIsCached: false,
                                managedByOrganization: true, currencyExponent: 2)
        let team = { (t: TimeInterval) in
            self.profile(organizationType: "claude_team", readAt: t)
        }
        func seat(_ a: AccountKey, runOuts: [TimeInterval]) async throws -> TimeInterval {
            var t: TimeInterval = 0
            while t <= end {
                try await write(claude(five: L(5, t + 5 * hour), weekly: L(10, weeklyReset(t)),
                                       profile: team(t), credential: nil, extra: capped, account: a,
                                       at: t), at: t)
                t += 4 * hour
            }
            for d in runOuts {
                var r = d - 30 * minute
                while r < d {
                    try await write(claude(five: L(5, d + 5 * hour), weekly: L(100, d), profile: team(r),
                                           credential: nil, extra: capped, account: a, at: r), at: r)
                    r += 5 * minute
                }
            }
            var b = end + hour
            while b <= end + hour + 30 * minute {
                try await write(claude(five: L(5, end + 5 * hour), weekly: L(100, 66 * day),
                                       profile: team(b), credential: nil, extra: capped, account: a,
                                       at: b), at: b)
                b += 5 * minute
            }
            return end + hour + 30 * minute
        }
        let blocked = account("credit-cap", .claude)
        var asOf = try await seat(blocked, runOuts: [])
        var found = try await check(blocked, tool: .claude, asOf: asOf, payer: .developer)
        XCTAssertEqual(found.conclusion, .blocking)
        XCTAssertEqual(found.block?.creditMeterFull, true)
        XCTAssertEqual(found.action, .request(.init(asks: [.whichCreditLimitApplies], amount: nil,
                                                    noAmount: nil, assumedAlone: false)))

        let weekly = account("credit-cap-weekly", .claude)
        asOf = try await seat(weekly, runOuts: [deadline(week: 1), deadline(week: 2)])
        found = try await check(weekly, tool: .claude, asOf: asOf)
        // Two completed weeks establish recurrence. The third hit is in the open week.
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
        XCTAssertEqual(found.weeklyHistory.open?.observed, 100)
        XCTAssertEqual(found.block?.creditMeterFull, true)
        XCTAssertEqual(found.action, .request(.init(
            asks: [.largerSeat(rowID: "claude-team-premium", ifOnRowID: "claude-team-standard"), .creditLimit],
            amount: nil, noAmount: nil, assumedAlone: false)))
    }

    // MARK: Answers

    /// `Once` and `Never` on both kinds of room.
    func testOnceAndNeverOnBothKindsOfRoom() async throws {
        let dev = account("room-dev")
        try await history(to: end, account: dev)
        var found = try await check(dev, answer: .once)
        XCTAssertEqual(found.conclusion, .roomToSpare(.hadRoomButOnce))
        XCTAssertEqual(found.action, .none(nil))
        found = try await check(dev, answer: .never)
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
        XCTAssertNil(found.hidden, "Never agrees with room to spare")
        XCTAssertEqual(try compare(found).options.count, 2)

        let seat = account("room-seat")
        try await history(to: end, plan: "team", account: seat)
        found = try await check(seat, answer: .once)
        XCTAssertEqual(found.conclusion, .roomToSpare(.companySeat))
        XCTAssertEqual(found.action, .none(nil))
        found = try await check(seat, answer: .never)
        XCTAssertEqual(found.conclusion, .roomToSpare(.companySeat))
        XCTAssertNil(found.hidden)
    }

    /// `Never` and `Not now` hide advice, and a request stays in the result.
    func testNeverAndNotNowKeepTheRequest() async throws {
        try await weeklyTwice(codexKey, plan: "plus")
        var found = try await check(answer: .never)
        XCTAssertEqual(found.hidden, .never)
        XCTAssertNotNil(try compare(found))

        let seat = account("hidden-seat")
        try await weeklyTwice(seat, plan: "team")
        found = try await check(seat)
        let notNow = PlanCheckState.NotNow(conclusion: found.conclusion.key,
                                           stopRunID: found.lineKey.stopRunID, at: time(end) - 60)
        found = try await check(seat, state: .init(notNow: notNow))
        XCTAssertEqual(found.hidden, .notNow)
        guard case .request = found.action else { return XCTFail("\(found.action)") }
    }

    // MARK: The smaller plan

    func testTheSmallerPlan() async throws {
        // None: Go fits.
        let go = account("smaller-go")
        try await history(to: end, plan: "go", account: go)
        var found = try await check(go)
        XCTAssertEqual(found.conclusion, .roomToSpare(.fits))
        XCTAssertEqual(found.action, .none(nil))

        // Unknown: a workspace the developer pays for has no named smaller plan.
        let workspace = account("smaller-unknown")
        try await history(to: end, plan: "business", account: workspace)
        found = try await check(workspace, payer: .developer)
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
        XCTAssertEqual(found.action, .none(nil))

        // Dearer than an entered price: nothing, and the plain link.
        let plus = account("smaller-entered")
        try await history(to: end, account: plus)
        let entered = { (amount: String, rows: [String]) in
            PlanCheckState(enteredPrice: .init(amount: amount, currency: "USD", rows: rows,
                                               at: self.time(0)))
        }
        found = try await check(plus, state: entered("5", ["codex-plus"]))
        XCTAssertEqual(found.action, .none(.smallerNotCheaperAtYourPrice))
        found = try await check(plus, state: entered("15", ["codex-plus"]))
        let price = PlanCheckState.EnteredPrice(amount: "15", currency: "USD", rows: ["codex-plus"],
                                                at: time(0))
        XCTAssertEqual(try compare(found).options,
                       [.smaller(plan("codex-go"), difference: nil),
                        .keep(.init(rowID: "codex-plus", price: table.row("codex-plus")?.price,
                                    entered: price))])
        // A price entered for another plan is not this plan's.
        found = try await check(plus, state: entered("5", ["codex-pro-100"]))
        XCTAssertEqual(try compare(found).options.first,
                       .smaller(plan("codex-go"), difference: 12))
    }

    /// A plan change not yet settled gives no action.
    func testAPendingChangeGivesNoAction() async throws {
        try await weeklyTwice(codexKey, plan: "plus")
        try await write(codex(five: L(5, end + 6 * hour), weekly: L(10, 66 * day), plan: "prolite",
                              at: end + hour), at: end + hour)
        let found = try await check(asOf: end + hour + minute)
        XCTAssertNotNil(found.plan.pending)
        XCTAssertEqual(found.action, .none(.pendingChange))
    }
}
