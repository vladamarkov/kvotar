import XCTest
@testable import KvotarCore

/// The plan on record (docs/spec/stops-and-plan-check.md, "The plan on record"), from synthetic
/// plan readings written through the real run writer.
final class PlanOnRecordTests: PlanCheckTestCase {

    private func record(_ tool: Tool, asOf: TimeInterval, table: PlanTable? = nil,
                        noTable: Bool = false) async throws -> PlanOnRecord {
        PlanOnRecord.read(runs: try await runs(tool), tool: tool,
                          table: noTable ? nil : (table ?? self.table), asOf: date(asOf))
    }

    // MARK: Rows that fit

    func testTheFourProfileFixturesFitTheirRows() async throws {
        // Pro: the flag, a negative Max flag and a personal organization.
        try await write(claude(profile: profile(pro: true, max: false, tier: "default",
                                                organizationType: "personal", readAt: 0),
                               credential: nil, at: 0), at: 0)
        var found = try await record(.claude, asOf: 60)
        XCTAssertEqual(found.rows.map(\.id), ["claude-pro"])
        XCTAssertEqual(found.price?.amount, "20")
        XCTAssertEqual(found.payer, .developer)

        // Max: both Max and Ultra fit, so the account has no price of its own.
        let maxKey = AccountKey(rawValue: "claude:synthetic-max")
        try await write(claude(profile: profile(pro: false, max: true, tier: "default_claude_max",
                                                readAt: 0),
                               credential: nil, account: maxKey, at: 0), at: 0)
        found = PlanOnRecord.read(runs: try await runs(.claude, maxKey), tool: .claude,
                                  table: table, asOf: date(60))
        XCTAssertEqual(found.rows.map(\.id), ["claude-max", "claude-ultra"])
        XCTAssertNil(found.price)
        XCTAssertNil(found.row)

        // Team: both seats fit; the company pays.
        let teamKey = AccountKey(rawValue: "claude:synthetic-team")
        try await write(claude(profile: profile(pro: false, max: false, tier: "default_raven",
                                                organizationType: "claude_team", readAt: 0),
                               credential: nil, account: teamKey, at: 0), at: 0)
        found = PlanOnRecord.read(runs: try await runs(.claude, teamKey), tool: .claude,
                                  table: table, asOf: date(60))
        XCTAssertEqual(found.rows.map(\.id), ["claude-team-standard", "claude-team-premium"])
        XCTAssertEqual(found.payer, .company)
        XCTAssertEqual(found.chosenBy, .administrator)

        // Enterprise, by its organization type and its usage-based seat together.
        let enterpriseKey = AccountKey(rawValue: "claude:synthetic-enterprise")
        try await write(claude(profile: profile(pro: false, max: false, tier: "default_claude_zero",
                                                seat: "enterprise_usage_based",
                                                organizationType: "claude_enterprise", readAt: 0),
                               credential: nil, account: enterpriseKey, at: 0), at: 0)
        found = PlanOnRecord.read(runs: try await runs(.claude, enterpriseKey), tool: .claude,
                                  table: table, asOf: date(60))
        XCTAssertEqual(found.rows.map(\.id), ["claude-enterprise"])
        XCTAssertTrue(found.disputedHours.isEmpty)
    }

    func testMaxWithItsCredentialAgrees() async throws {
        try await write(claude(profile: profile(pro: false, max: true, readAt: 0),
                               credential: "max", at: 0), at: 0)
        let found = try await record(.claude, asOf: 60)
        XCTAssertEqual(found.identity, .rows(["claude-max", "claude-ultra"]))
        XCTAssertTrue(found.disputedHours.isEmpty)
        XCTAssertEqual(found.providerWord, "max")
    }

    func testContradictoryFlagsDisputeTheirHour() async throws {
        try await write(claude(profile: profile(pro: false, max: true, readAt: 0),
                               credential: "max", at: 0), at: 0)
        // One answer that says both Pro and Max: no single row holds both.
        try await write(claude(profile: profile(pro: true, max: true, readAt: 2 * hour),
                               credential: nil, at: 2 * hour), at: 2 * hour)
        // A credential that names Pro beside a Max profile in one hour.
        try await write(claude(profile: profile(pro: false, max: true, readAt: 4 * hour),
                               credential: "pro", at: 4 * hour), at: 4 * hour)
        let found = try await record(.claude, asOf: 5 * hour)
        XCTAssertEqual(found.disputedHours, [PlanOnRecord.hour(time(2 * hour)),
                                             PlanOnRecord.hour(time(4 * hour))])
        XCTAssertFalse(found.counts(time(2 * hour)))
        XCTAssertTrue(found.counts(time(3 * hour)))
        XCTAssertEqual(found.identity, .rows(["claude-max", "claude-ultra"]))
        XCTAssertNil(found.pending)
    }

    func testProHasItsPriceWhateverItsTier() async throws {
        try await write(claude(profile: profile(pro: true, max: false, tier: "some_new_tier",
                                                readAt: 0),
                               credential: "pro", at: 0), at: 0)
        let found = try await record(.claude, asOf: 60)
        XCTAssertEqual(found.row?.id, "claude-pro")
        XCTAssertEqual(found.price?.amount, "20")
        XCTAssertEqual(found.tier, "some_new_tier")
    }

    func testAnUnfamiliarWordIsNoDispute() async throws {
        try await write(codex(five: L(10, 5 * hour), plan: "newplan", at: 0), at: 0)
        let found = try await record(.codex, asOf: 60)
        XCTAssertEqual(found.identity, .unfamiliar("newplan"))
        XCTAssertTrue(found.rows.isEmpty)
        XCTAssertTrue(found.disputedHours.isEmpty)
        XCTAssertEqual(found.payer, .unknown)

        // Without a table, the provider's own word.
        let bare = try await record(.codex, asOf: 60, noTable: true)
        XCTAssertEqual(bare.identity, .unfamiliar("newplan"))
        XCTAssertNil(bare.price)
    }

    /// A profile that says neither Pro nor Max, beside a credential that says Pro: the hour is
    /// disputed, so nothing is priced or suggested from it.
    func testFalseFlagsRuleOutTheirRows() async throws {
        try await write(claude(profile: profile(pro: false, max: false, readAt: 0),
                               credential: "pro", at: 0), at: 0)
        let found = try await record(.claude, asOf: 60)
        XCTAssertEqual(found.disputedHours, [PlanOnRecord.hour(t0)])
        XCTAssertNil(found.identity)
        XCTAssertNil(found.price)
    }

    /// A word no row knows, read in the hour a profile names Pro, stands for Pro, also in the
    /// hour before the profile came: the credential repeated alone later does not displace it.
    /// The same for a Team seat.
    func testAnUnfamiliarWordBesideARowStandsForIt() async throws {
        let at = 2 * hour
        for (name, word, profile, rows) in [
            ("pro", "claude_pro_monthly", profile(pro: true, max: false, readAt: at), ["claude-pro"]),
            ("team", "team", profile(pro: false, max: false, organizationType: "claude_team", readAt: at),
             ["claude-team-premium", "claude-team-standard"]),
        ] {
            let account = AccountKey(rawValue: "claude:synthetic-\(name)")
            try await write(claude(credential: word, account: account, at: 0), at: 0)
            try await write(claude(profile: profile, credential: word, account: account, at: at), at: at)
            try await poll(from: 3 * hour, to: 3 * day, every: 3 * hour) {
                self.claude(profile: profile, credential: word, account: account, at: $0)
            }
            let found = PlanOnRecord.read(runs: try await runs(.claude, account), tool: .claude,
                                          table: table, asOf: date(3 * day))
            XCTAssertEqual(found.identity, .rows(rows), name)
            XCTAssertNil(found.pending, name)
            XCTAssertTrue(found.settled.isEmpty, name)
            XCTAssertEqual(found.payer, name == "pro" ? .developer : .company, name)
            if name == "pro" { XCTAssertEqual(found.price?.amount, "20") }
        }
    }

    /// A word no row knows, never read beside a row, does not displace the plan the table
    /// identifies.
    func testAnUnfamiliarWordNeverDisplacesAnIdentifiedPlan() async throws {
        try await write(codex(five: L(10, 5 * hour), plan: "plus", at: 0), at: 0)
        try await poll(from: day, to: 3 * day, every: 6 * hour) {
            self.codex(five: L(10, $0 + 5 * self.hour), plan: "plus_new_name", at: $0)
        }
        let found = try await record(.codex, asOf: 3 * day)
        XCTAssertEqual(found.identity, .rows(["codex-plus"]))
        XCTAssertNil(found.pending)
        XCTAssertTrue(found.settled.isEmpty)
    }

    /// Two names in one catch-all row are two plans: `business` to `enterprise` for a day settles.
    func testTwoNamesInOneRowAreTwoPlans() async throws {
        try await write(codex(five: L(10, 5 * hour), plan: "business", at: 0), at: 0)
        try await write(codex(five: L(10, 5 * hour), plan: "enterprise", at: day), at: day)
        try await write(codex(five: L(10, 5 * hour), plan: "enterprise", at: 2 * day), at: 2 * day)
        let found = try await record(.codex, asOf: 2 * day)
        XCTAssertEqual(found.identity, .rows(["codex-workspace"]))
        XCTAssertEqual(found.name, "enterprise")
        XCTAssertEqual(found.settled, [.init(field: .plan, since: time(day), confirmedAt: time(2 * day))])
        XCTAssertEqual(found.countingStart, time(day))
    }

    /// Two names of one catch-all row in one hour are two plans at once: the hour is disputed,
    /// whichever source names which.
    func testTwoNamesInOneHourDisputeIt() async throws {
        for (k, (first, second)) in [("business", "enterprise"), ("enterprise", "business")].enumerated() {
            let a = AccountKey(rawValue: "codex:synthetic-two-names-\(k)")
            try await write(codex(five: L(10, 5 * hour), plan: "enterprise", account: a, at: 0), at: 0)
            let other = PlanReading(source: .codexRateLimits, readAt: base + day, word: second)
            try await write(codex(five: L(10, day + 5 * hour), plan: first, otherPlans: [other],
                                  account: a, at: day), at: day)
            let found = PlanOnRecord.read(runs: try await runs(.codex, a), tool: .codex, table: table,
                                          asOf: date(day + hour))
            XCTAssertTrue(found.isDisputed(time(day)), "\(first), \(second)")
            XCTAssertEqual(found.name, "enterprise")
            XCTAssertFalse(found.counts(time(day)))
        }
    }

    // MARK: Changes

    func testTheAppServerThenTheWebOnlyChangeNothing() async throws {
        try await poll(from: 0, to: 6 * hour, every: 3 * hour) {
            self.codex(five: L(10, 5 * self.hour), at: $0)
        }
        // Three days with only the web reply naming the same plan.
        try await poll(from: 7 * hour, to: 3 * day, every: 6 * hour) {
            self.codex(five: L(10, $0 + 5 * self.hour), planSource: .codexWeb, at: $0)
        }
        let found = try await record(.codex, asOf: 3 * day)
        XCTAssertEqual(found.identity, .rows(["codex-plus"]))
        XCTAssertTrue(found.settled.isEmpty)
        XCTAssertNil(found.pending)
        XCTAssertEqual(found.countingStart, t0)
        XCTAssertEqual(found.firstOwnReading, t0)
    }

    func testAChangeSettlesAfterTwentyFourHoursNotTwentyThree() async throws {
        try await write(codex(five: L(10, 5 * hour), plan: "plus", at: 0), at: 0)
        try await write(codex(five: L(10, 5 * hour), plan: "pro", at: day), at: day)
        try await write(codex(five: L(10, 5 * hour), plan: "pro", at: day + 23 * hour),
                        at: day + 23 * hour)
        var found = try await record(.codex, asOf: day + 23 * hour)
        XCTAssertEqual(found.identity, .rows(["codex-plus"]))
        XCTAssertEqual(found.pending, .init(field: .plan, since: time(day)))
        XCTAssertFalse(found.counts(time(day + hour)), "the new readings are left out")
        XCTAssertTrue(found.counts(time(day - hour)))

        try await write(codex(five: L(10, 5 * hour), plan: "pro", at: 2 * day), at: 2 * day)
        found = try await record(.codex, asOf: 2 * day)
        XCTAssertEqual(found.identity, .rows(["codex-pro-200"]))
        XCTAssertNil(found.pending)
        XCTAssertEqual(found.settled, [.init(field: .plan, since: time(day), confirmedAt: time(2 * day))])
        XCTAssertEqual(found.countingStart, time(day), "counting starts at the first changed answer")
        XCTAssertEqual(found.price?.amount, "200")
    }

    func testAnAnswerWithTheSettledValueCancelsAChange() async throws {
        try await write(codex(five: L(10, 5 * hour), plan: "plus", at: 0), at: 0)
        try await write(codex(five: L(10, 5 * hour), plan: "pro", at: day), at: day)
        try await write(codex(five: L(10, 5 * hour), plan: "plus", at: day + hour), at: day + hour)
        try await write(codex(five: L(10, 5 * hour), plan: "pro", at: 2 * day + 2 * hour),
                        at: 2 * day + 2 * hour)
        let found = try await record(.codex, asOf: 2 * day + 2 * hour)
        XCTAssertEqual(found.identity, .rows(["codex-plus"]))
        XCTAssertEqual(found.pending?.since, time(2 * day + 2 * hour))
        XCTAssertTrue(found.settled.isEmpty)
    }

    func testATierSeenOnceStillDescribesThePlan() async throws {
        try await write(claude(profile: profile(pro: false, max: true, tier: "tier_a", readAt: 0),
                               credential: "max", at: 0), at: 0)
        // A day of the credential alone; the profile is reused from memory, read at 0.
        try await poll(from: hour, to: day + hour, every: 3 * hour) {
            self.claude(profile: self.profile(pro: false, max: true, tier: "tier_a", readAt: 0),
                        credential: "max", at: $0)
        }
        try await poll(from: day + 2 * hour, to: 2 * day, every: 3 * hour) {
            self.claude(credential: "max", at: $0)
        }
        let found = try await record(.claude, asOf: 2 * day)
        XCTAssertEqual(found.tier, "tier_a")
        XCTAssertNil(found.pending)
        XCTAssertTrue(found.settled.isEmpty)
    }

    func testATierSeenTwiceADayApartSettles() async throws {
        try await write(claude(profile: profile(pro: false, max: true, tier: "tier_a", readAt: 0),
                               credential: "max", at: 0), at: 0)
        try await write(claude(profile: profile(pro: false, max: true, tier: "tier_b",
                                                readAt: day),
                               credential: "max", at: day), at: day)
        // The same answer, reused from memory a day later, is not a second answer.
        try await write(claude(profile: profile(pro: false, max: true, tier: "tier_b",
                                                readAt: day),
                               credential: "max", at: 2 * day + hour), at: 2 * day + hour)
        var found = try await record(.claude, asOf: 2 * day + hour)
        XCTAssertEqual(found.tier, "tier_a")
        XCTAssertEqual(found.pending, .init(field: .tier, since: time(day)))

        try await write(claude(profile: profile(pro: false, max: true, tier: "tier_b",
                                                readAt: 2 * day + 2 * hour),
                               credential: "max", at: 2 * day + 2 * hour), at: 2 * day + 2 * hour)
        found = try await record(.claude, asOf: 2 * day + 2 * hour)
        XCTAssertEqual(found.tier, "tier_b")
        XCTAssertEqual(found.settled, [.init(field: .tier, since: time(day),
                                             confirmedAt: time(2 * day + 2 * hour))])
        XCTAssertEqual(found.countingStart, time(day))
    }

    func testADisputedHourThenTheSettledNameAgain() async throws {
        try await write(codex(five: L(10, 5 * hour), plan: "plus", at: 0), at: 0)
        let other = PlanReading(source: .codexRateLimits, readAt: base + 2 * hour, word: "pro")
        try await write(codex(five: L(10, 5 * hour), plan: "plus", otherPlans: [other],
                              at: 2 * hour), at: 2 * hour)
        try await write(codex(five: L(10, 5 * hour), plan: "plus", at: 3 * hour), at: 3 * hour)
        let found = try await record(.codex, asOf: 3 * hour)
        XCTAssertEqual(found.disputedHours, [PlanOnRecord.hour(time(2 * hour))])
        XCTAssertEqual(found.identity, .rows(["codex-plus"]))
        XCTAssertNil(found.pending)
        XCTAssertTrue(found.settled.isEmpty)
        XCTAssertEqual(found.countingStart, t0)
    }

    func testNamesTradingPlacesChangeNothing() async throws {
        try await write(codex(five: L(10, 5 * hour), plan: "plus", at: 0), at: 0)
        for (n, (a, b)) in [("plus", "pro"), ("pro", "plus"), ("plus", "pro")].enumerated() {
            let at = TimeInterval(n + 1) * day
            let other = PlanReading(source: .codexRateLimits, readAt: base + at, word: b)
            try await write(codex(five: L(10, at + 5 * hour), plan: a, otherPlans: [other], at: at),
                            at: at)
        }
        let found = try await record(.codex, asOf: 4 * day)
        XCTAssertEqual(found.identity, .rows(["codex-plus"]))
        XCTAssertNil(found.pending)
        XCTAssertTrue(found.settled.isEmpty)
        XCTAssertEqual(found.disputedHours.count, 3)
    }

    // MARK: Limits

    func testLimitsAreKnownByWidthNotSlot() async throws {
        try await write(codex(weekly: L(10, 6 * day), at: 0), at: 0)
        // The weekly moves into the primary slot for two days.
        try await poll(from: hour, to: 2 * day, every: 4 * hour) {
            self.codex(weekly: L(10, 6 * self.day), weeklyInPrimary: true, at: $0)
        }
        let found = try await record(.codex, asOf: 2 * day)
        XCTAssertEqual(found.accountLimits, [PlanCheckLimit(slot: "secondary", seconds: 604_800)])
        XCTAssertTrue(found.settled.isEmpty)
    }

    func testAReadingWithNoWindowSaysNothing() async throws {
        try await write(codex(five: L(10, 5 * hour), weekly: L(10, 6 * day), at: 0), at: 0)
        // Two idle days with neither window.
        try await poll(from: hour, to: 2 * day, every: 4 * hour) { self.codex(at: $0) }
        let found = try await record(.codex, asOf: 2 * day)
        XCTAssertEqual(found.accountLimits.count, 2)
        XCTAssertTrue(found.settled.isEmpty)
        XCTAssertEqual(found.countingStart, t0)
    }

    func testALimitGoneForADayRestartsTheCount() async throws {
        try await write(codex(five: L(10, 5 * hour), weekly: L(10, 6 * day), at: 0), at: 0)
        // Missing from a few readings only: no change.
        try await write(codex(weekly: L(10, 6 * day), at: hour), at: hour)
        try await write(codex(five: L(10, 7 * hour), weekly: L(10, 6 * day), at: 3 * hour),
                        at: 3 * hour)
        var found = try await record(.codex, asOf: 3 * hour)
        XCTAssertEqual(found.accountLimits.count, 2)

        // Gone from every reading for 23 hours: not yet.
        try await poll(from: 4 * hour, to: 27 * hour, every: hour) {
            self.codex(weekly: L(10, 6 * self.day), at: $0)
        }
        found = try await record(.codex, asOf: 27 * hour)
        XCTAssertEqual(found.accountLimits.count, 2)
        XCTAssertEqual(found.countingStart, t0)

        try await write(codex(weekly: L(10, 6 * day), at: 28 * hour), at: 28 * hour)
        found = try await record(.codex, asOf: 28 * hour)
        XCTAssertEqual(found.accountLimits, [PlanCheckLimit(slot: "secondary", seconds: 604_800)])
        XCTAssertEqual(found.countingStart, time(4 * hour))
    }

    func testANewModelRestartsNothingOnTheAccount() async throws {
        try await write(codex(weekly: L(10, 6 * day), at: 0), at: 0)
        try await poll(from: hour, to: 2 * day, every: 4 * hour) {
            self.codex(weekly: L(10, 6 * self.day), models: [M(key: "m1", used: 5, reset: 6 * self.day)],
                       at: $0)
        }
        let found = try await record(.codex, asOf: 2 * day)
        XCTAssertEqual(found.countingStart, t0)
        XCTAssertEqual(found.accountLimits.count, 1)
        XCTAssertTrue(found.settled.isEmpty)
        let model = PlanCheckLimit(slot: "secondary", model: "m1", seconds: 604_800)
        XCTAssertEqual(found.modelStarts, [model: time(hour)], "the model starts when it came")
    }

    /// A limit gone for six hours is a change not yet settled: from its first reading nothing
    /// counts, until it is back or a day has passed.
    func testALimitGoneForSixHoursIsPending() async throws {
        try await write(codex(five: L(10, 5 * hour), weekly: L(10, 6 * day), at: 0), at: 0)
        try await poll(from: hour, to: 6 * hour, every: hour) {
            self.codex(weekly: L(10, 6 * self.day), at: $0)
        }
        var found = try await record(.codex, asOf: 6 * hour)
        XCTAssertEqual(found.pending, .init(field: .limits, since: time(hour)))
        XCTAssertFalse(found.counts(time(2 * hour)))
        try await write(codex(five: L(10, 12 * hour), weekly: L(10, 6 * day), at: 7 * hour), at: 7 * hour)
        found = try await record(.codex, asOf: 7 * hour)
        XCTAssertNil(found.pending, "back: the change is cancelled")
        XCTAssertTrue(found.counts(time(2 * hour)))
    }

    /// A model's limit gone from every reading the account sent: open for six hours, settled
    /// after a day, and then that model alone starts again.
    func testAModelGoneRestartsThatModelOnly() async throws {
        let model = PlanCheckLimit(slot: "secondary", model: "m1", seconds: 604_800)
        try await poll(from: 0, to: 2 * day, every: 4 * hour) {
            self.codex(weekly: L(10, 6 * self.day), models: [M(key: "m1", used: 5, reset: 6 * self.day)],
                       at: $0)
        }
        try await poll(from: 2 * day + hour, to: 2 * day + 6 * hour, every: hour) {
            self.codex(weekly: L(10, 6 * self.day), at: $0)
        }
        var found = try await record(.codex, asOf: 2 * day + 6 * hour)
        XCTAssertEqual(found.modelPending, [model: time(2 * day + hour)])
        XCTAssertNil(found.pending, "the account goes on")
        XCTAssertTrue(found.counts(time(day), limit: model), "before it went")
        XCTAssertFalse(found.counts(time(2 * day + hour), limit: model), "from the first reading without it")
        try await poll(from: 2 * day + 10 * hour, to: 4 * day, every: 4 * hour) {
            self.codex(weekly: L(10, 6 * self.day), at: $0)
        }
        found = try await record(.codex, asOf: 4 * day)
        XCTAssertTrue(found.modelPending.isEmpty)
        XCTAssertEqual(found.modelStarts, [model: time(2 * day + hour)])
        XCTAssertFalse(found.counts(time(day), limit: model), "its old readings no longer count")
        XCTAssertTrue(found.counts(time(day)))
        XCTAssertEqual(found.countingStart, t0)
    }
}

/// Max told apart by its tier (docs/spec/stops-and-plan-check.md, "The plan table"): the one
/// confirmed tier narrows Max and Ultra to Max; any other tier, or none, leaves both.
final class PlanOnRecordTierTests: PlanCheckTestCase {

    let maxTier = "default_claude_max_5x"

    private func maxProfile(_ tier: String?, at: TimeInterval) -> QuotaSnapshot {
        claude(profile: profile(pro: false, max: true, tier: tier, readAt: at), credential: nil, at: at)
    }

    private func record(asOf: TimeInterval) async throws -> PlanOnRecord {
        PlanOnRecord.read(runs: try await runs(.claude), tool: .claude, table: table, asOf: date(asOf))
    }

    func testTheConfirmedTierIsMax() async throws {
        try await write(maxProfile(maxTier, at: 0), at: 0)
        var found = try await record(asOf: 60)
        XCTAssertEqual(found.rows.map(\.id), ["claude-max"])
        XCTAssertEqual(found.price?.amount, "100")
        XCTAssertEqual(found.identity, .rows(["claude-max", "claude-ultra"]), "the answers voted as before")

        for (name, tier) in [("other", "tier_other"), ("none", nil)] as [(String, String?)] {
            let key = AccountKey(rawValue: "claude:synthetic-\(name)")
            try await write(claude(profile: profile(pro: false, max: true, tier: tier, readAt: 0),
                                   credential: nil, account: key, at: 0), at: 0)
            found = PlanOnRecord.read(runs: try await runs(.claude, key), tool: .claude, table: table,
                                      asOf: date(60))
            XCTAssertEqual(found.rows.map(\.id), ["claude-max", "claude-ultra"], name)
            XCTAssertNil(found.price, name)
        }
    }

    /// Sent, missing for a while, sent again: one name, and the count does not restart.
    func testAMissingTierChangesNothing() async throws {
        try await write(maxProfile(maxTier, at: 0), at: 0)
        for at in [day, 2 * day + hour] { try await write(maxProfile(nil, at: at), at: at) }
        try await write(maxProfile(maxTier, at: 3 * day), at: 3 * day)
        for asOf in [2 * day + hour, 3 * day] {
            let found = try await record(asOf: asOf)
            XCTAssertEqual(found.rows.map(\.id), ["claude-max"])
            XCTAssertEqual(found.tier, maxTier)
            XCTAssertNil(found.pending)
            XCTAssertTrue(found.settled.isEmpty)
            XCTAssertEqual(found.countingStart, t0)
        }
    }

    /// None, then the tier: not a change.
    func testAFirstTierIsNotAChange() async throws {
        try await write(maxProfile(nil, at: 0), at: 0)
        try await write(maxProfile(maxTier, at: 2 * day), at: 2 * day)
        let found = try await record(asOf: 2 * day)
        XCTAssertEqual(found.rows.map(\.id), ["claude-max"])
        XCTAssertNil(found.pending)
        XCTAssertTrue(found.settled.isEmpty)
        XCTAssertEqual(found.countingStart, t0)
    }

    /// Max to another tier: pending, then Max or Ultra, and the count restarts.
    func testMaxToAnotherTier() async throws {
        try await write(maxProfile(maxTier, at: 0), at: 0)
        try await write(maxProfile("tier_other", at: day), at: day)
        var found = try await record(asOf: day)
        XCTAssertEqual(found.pending, .init(field: .tier, since: time(day)))
        XCTAssertEqual(found.rows.map(\.id), ["claude-max"])
        try await write(maxProfile("tier_other", at: 2 * day + hour), at: 2 * day + hour)
        found = try await record(asOf: 2 * day + hour)
        XCTAssertNil(found.pending)
        XCTAssertEqual(found.rows.map(\.id), ["claude-max", "claude-ultra"])
        XCTAssertNil(found.price)
        XCTAssertEqual(found.countingStart, time(day))
    }

    /// Max with the tier, then Pro, then the Max family, all without a tier, then a first
    /// unfamiliar tier: the old tier was read before the plan changed, so it names nothing, also
    /// while the new one is pending.
    func testATierFromBeforeAPlanChangeNamesNothing() async throws {
        try await write(maxProfile(maxTier, at: 0), at: 0)
        for at in [day, 2 * day + hour] {
            try await write(claude(profile: profile(pro: true, max: false, readAt: at), credential: nil,
                                   at: at), at: at)
        }
        for at in [3 * day, 4 * day + hour] { try await write(maxProfile(nil, at: at), at: at) }
        var found = try await record(asOf: 4 * day + hour)
        XCTAssertEqual(found.rows.map(\.id), ["claude-max", "claude-ultra"])
        try await write(maxProfile("tier_other", at: 5 * day), at: 5 * day)
        found = try await record(asOf: 5 * day)
        XCTAssertEqual(found.rows.map(\.id), ["claude-max", "claude-ultra"])
        XCTAssertNil(found.price)
    }

    // MARK: A price the developer entered

    private func read(asOf: TimeInterval) async throws -> PlanCheckResult {
        try await PlanCheckReader(store: store, table: table).read(tool: .claude, account: claudeKey,
                                                                   asOf: date(asOf))
    }

    private func enter(_ amount: String, tier: String?, at: TimeInterval) async throws -> PlanCheckState.EnteredPrice {
        let price = PlanCheckState.EnteredPrice(amount: amount, currency: "USD",
                                                rows: ["claude-max", "claude-ultra"], tier: tier, at: time(at))
        try await store.writePlanCheckState(.init(enteredPrice: price), tool: .claude, account: claudeKey)
        return price
    }

    /// Entered with no tier known: a first tier, and answers without one, keep it.
    func testAPriceWithNoTierHolds() async throws {
        try await write(maxProfile(nil, at: 0), at: 0)
        let price = try await enter("200", tier: nil, at: hour)
        try await write(maxProfile(maxTier, at: 2 * day), at: 2 * day)
        try await write(maxProfile(nil, at: 3 * day), at: 3 * day)
        let found = try await read(asOf: 3 * day)
        XCTAssertEqual(found.plan.rows.map(\.id), ["claude-max"])
        XCTAssertTrue(price.belongs(to: found.plan))
        let stored = try await store.readPlanCheckState(tool: .claude, account: claudeKey)
        XCTAssertEqual(stored.enteredPrice, price)
    }

    /// Entered on one tier, then a settled switch to another, with no read between: months later
    /// only the new tier is in the reader's history, and the price does not apply. It is kept, so
    /// back on its own tier it applies again; with the tier unknown it applies too.
    func testAPriceAppliesOnlyOnItsOwnTier() async throws {
        for (from, to) in [("tier_other", maxTier), (maxTier, "tier_other")] {
            let key = AccountKey(rawValue: "claude:synthetic-\(from)")
            try await write(claude(profile: profile(pro: false, max: true, tier: from, readAt: 0),
                                   credential: nil, account: key, at: 0), at: 0)
            let price = PlanCheckState.EnteredPrice(amount: "200", currency: "USD",
                                                    rows: ["claude-max", "claude-ultra"], tier: from, at: time(hour))
            try await store.writePlanCheckState(.init(enteredPrice: price), tool: .claude, account: key)
            for at in [day, 2 * day + hour, 120 * day] {
                try await write(claude(profile: profile(pro: false, max: true, tier: to, readAt: at),
                                       credential: nil, account: key, at: at), at: at)
            }
            let reader = PlanCheckReader(store: store, table: table)
            var found = try await reader.read(tool: .claude, account: key, asOf: date(120 * day))
            XCTAssertEqual(found.plan.tier, to, from)
            XCTAssertFalse(price.belongs(to: found.plan), from)
            XCTAssertNil(found.state.enteredPrice.flatMap { $0.belongs(to: found.plan) ? $0 : nil }, from)
            let stored = try await store.readPlanCheckState(tool: .claude, account: key)
            XCTAssertEqual(stored.enteredPrice, price, "\(from): kept, not applied")

            for at in [121 * day, 122 * day + hour] {
                try await write(claude(profile: profile(pro: false, max: true, tier: from, readAt: at),
                                       credential: nil, account: key, at: at), at: at)
            }
            found = try await reader.read(tool: .claude, account: key, asOf: date(122 * day + hour))
            XCTAssertEqual(found.plan.tier, from, from)
            XCTAssertTrue(price.belongs(to: found.plan), "\(from): back on its own tier")
        }
    }

    /// Max with the tier, then Pro, then the Max family without a tier: a price entered then has
    /// no tier, so a first unfamiliar tier, sent again the next day, leaves it in use.
    func testAPriceAfterAPlanChangeSurvivesItsFirstTier() async throws {
        try await write(maxProfile(maxTier, at: 0), at: 0)
        for at in [day, 2 * day + hour] {
            try await write(claude(profile: profile(pro: true, max: false, readAt: at), credential: nil,
                                   at: at), at: at)
        }
        for at in [3 * day, 4 * day + hour] { try await write(maxProfile(nil, at: at), at: at) }
        var found = try await read(asOf: 4 * day + hour)
        XCTAssertNil(found.plan.tier)
        let price = try await enter("200", tier: found.plan.tier, at: 4 * day + 2 * hour)
        for at in [5 * day, 6 * day + hour] { try await write(maxProfile("tier_other", at: at), at: at) }
        found = try await read(asOf: 6 * day + hour)
        XCTAssertEqual(found.plan.tier, "tier_other")
        XCTAssertTrue(price.belongs(to: found.plan))
        let stored = try await store.readPlanCheckState(tool: .claude, account: claudeKey)
        XCTAssertEqual(stored.enteredPrice, price)
    }

    /// A price stored before the tier was kept reads as entered with no known tier.
    func testAStoredPriceWithoutTheTier() throws {
        let json = #"{"amount":"200","currency":"USD","rows":["claude-max","claude-ultra"],"at":5}"#
        let price = try JSONDecoder().decode(PlanCheckState.EnteredPrice.self, from: Data(json.utf8))
        XCTAssertNil(price.tier)
        XCTAssertEqual(price.amount, "200")
    }
}
