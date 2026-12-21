import XCTest
import GRDB
@testable import KvotarCore

/// The record of runs (docs/spec/stops-and-plan-check.md, "The stop record"): each fresh poll
/// extends its account's latest run or starts one by the eight rules, written by `writePoll` in a
/// savepoint of its own. Synthetic readings only.
final class ReadingRunsTests: XCTestCase {

    /// The start of a UTC hour.
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let account = AccountKey(rawValue: "codex:synthetic-a")
    private let other = AccountKey(rawValue: "codex:synthetic-b")

    private var dbPath: String!
    private var store: SQLiteStore!

    override func setUpWithError() throws {
        dbPath = NSTemporaryDirectory().appending("kvotar-runs-\(UUID().uuidString).db")
        store = try SQLiteStore(path: dbPath)
    }

    override func tearDown() {
        store = nil
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + s) }
    }

    // MARK: Helpers

    /// A reading; resets are seconds after `base`, so they stay put as polls go by.
    private func reading(
        tool: Tool = .codex, account: AccountKey? = nil,
        primary: Double? = 10, primaryReset: TimeInterval? = 9_000,
        primaryWidth: Int? = 18_000,
        secondary: Double? = nil, secondaryReset: TimeInterval? = 400_000,
        secondaryWidth: Int? = 604_800,
        flag: Bool? = false, spend: Bool? = nil,
        extra: ExtraUsage? = nil, monthly: MonthlyLimit? = nil,
        models: [AdditionalRateLimit] = [],
        provenance: ReadingProvenance = ReadingProvenance()
    ) -> QuotaSnapshot {
        QuotaSnapshot(
            tool: tool, primaryUsedPct: primary,
            primaryResetsAt: primaryReset.map { base + $0 }, primaryWindowSeconds: primaryWidth,
            secondaryUsedPct: secondary,
            secondaryResetsAt: secondary == nil ? nil : secondaryReset.map { base + $0 },
            secondaryWindowSeconds: secondary == nil ? nil : secondaryWidth,
            rateLimitReached: flag, extraUsage: extra, spendControlReached: spend,
            additionalRateLimits: models, monthlyLimit: monthly,
            accountKey: account ?? self.account, provenance: provenance)
    }

    private func write(_ snapshot: QuotaSnapshot, at offset: TimeInterval) async throws {
        try await store.writePoll(snapshot: snapshot, now: base + offset)
    }

    private func runs(_ key: AccountKey? = nil, tool: Tool = .codex) async throws -> [ReadingRun] {
        try await store.readReadingRuns(tool: tool, account: key ?? account)
    }

    private func count(_ sql: String) async throws -> Int {
        try await store.withPool { pool in
            try pool.read { db in try Int.fetchOne(db, sql: sql) ?? 0 }
        }
    }

    private func execute(_ sql: String) async throws {
        try await store.withPool { pool in try pool.write { db in try db.execute(sql: sql) } }
    }

    private func credits(_ amount: String?, cap: Int? = 5_000, enabled: Bool = true,
                         cached: Bool = false, org: Bool = false,
                         currency: String? = "USD") -> ExtraUsage {
        ExtraUsage(isEnabled: enabled, monthlyLimit: cap,
                   usedCredits: amount.flatMap { Decimal(string: $0) }, currency: currency,
                   usedCreditsIsCached: cached, managedByOrganization: org,
                   currencyExponent: 2)
    }

    private func claude(primary: Double? = 10, extra: ExtraUsage?) -> QuotaSnapshot {
        reading(tool: .claude, account: AccountKey(rawValue: "claude:synthetic"),
                primary: primary, extra: extra)
    }

    private func claudeRuns() async throws -> [ReadingRun] {
        try await runs(AccountKey(rawValue: "claude:synthetic"), tool: .claude)
    }

    // MARK: What starts no run

    func testARiseBelowTheLimitAddsNoRun() async throws {
        for (i, used) in [10.0, 20, 35, 99].enumerated() {
            try await write(reading(primary: used), at: TimeInterval(i * 120))
        }
        let stored = try await runs()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored[0].firstAt, Int(base.timeIntervalSince1970))
        XCTAssertEqual(stored[0].lastAt, Int(base.timeIntervalSince1970) + 360)
        XCTAssertEqual(stored[0].limits.first?.first, .init(percent: 10, reset: Int(base.timeIntervalSince1970) + 9_000))
        XCTAssertEqual(stored[0].limits.first?.last.percent, 99)
        XCTAssertFalse(stored[0].blocked)
    }

    func testAPositiveBalanceFallingToAnotherAddsNoRun() async throws {
        for (i, balance) in [12.5, 9.0, 3.25].enumerated() {
            try await write(reading(provenance: .init(balance: balance)), at: TimeInterval(i * 120))
        }
        let stored = try await runs()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored[0].balanceFirst, 12.5)
        XCTAssertEqual(stored[0].balanceLast, 3.25)
    }

    /// The adapter removes a sliding placeholder reset, so what reaches the store is a 0 % with no
    /// reset each time: one run.
    func testAPlaceholderWindowAddsNoRun() async throws {
        for i in 0..<4 {
            try await write(reading(primary: 0, primaryReset: nil), at: TimeInterval(i * 120))
        }
        let awaited1 = try await runs().count
        XCTAssertEqual(awaited1, 1)
    }

    func testModelOrderChangedAddsNoRun() async throws {
        let a = AdditionalRateLimit(id: "a", name: "A", usedPercent: 5, resetsAt: base + 9_000,
                                    primaryWindowSeconds: 18_000)
        let b = AdditionalRateLimit(id: "b", name: "B", usedPercent: 7, resetsAt: base + 9_000,
                                    primaryWindowSeconds: 18_000)
        try await write(reading(models: [a, b]), at: 0)
        try await write(reading(models: [b, a]), at: 120)
        let stored = try await runs()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored[0].limits.map { [$0.slot, $0.model ?? "-"] },
                       [["primary", "-"], ["primary", "a"], ["primary", "b"]])
    }

    // MARK: The eight rules, each on its own

    func testRuleOneAGapOrAClockGoingBack() async throws {
        try await write(reading(), at: 0)
        try await write(reading(), at: 600)        // exactly ten minutes: same run
        try await write(reading(), at: 1_201)      // more than ten: new run
        try await write(reading(), at: 1_100)      // the clock went back: new run
        let stored = try await runs()
        XCTAssertEqual(stored.count, 3)
        XCTAssertEqual(stored.map { $0.firstAt - Int(base.timeIntervalSince1970) }, [0, 1_201, 1_100])
        XCTAssertEqual(stored.map(\.id), stored.map(\.id).sorted(by: { ($0 ?? 0) < ($1 ?? 0) }))
    }

    func testRuleTwoBlockedOrASignal() async throws {
        try await write(reading(primary: 90), at: 0)
        try await write(reading(primary: 100, flag: true), at: 120)
        // Still blocked, and the goal database now agrees with the provider: a signal changed.
        try await write(reading(primary: 100, flag: true,
                                provenance: .init(reachedSignals: [.provider])), at: 240)
        try await write(reading(primary: 100, flag: true,
                                provenance: .init(reachedSignals: [.provider, .goalDatabase])),
                        at: 360)
        let stored = try await runs()
        XCTAssertEqual(stored.map(\.blocked), [false, true, true, true])
        XCTAssertEqual(stored.map(\.signals), [[], [], [.provider], [.goal, .provider]])
        let text = try await store.withPool { pool in
            try pool.read { db in
                try String.fetchOne(db, sql: "SELECT signals FROM reading_runs ORDER BY id DESC LIMIT 1")
            }
        }
        XCTAssertEqual(text, #"["goal","provider"]"#)
    }

    func testRuleThreeTheSetOfLimitsAWidthOrWhichAreAt100() async throws {
        try await write(reading(), at: 0)
        try await write(reading(secondary: 20), at: 120)                       // a limit came
        try await write(reading(secondary: 20, secondaryWidth: 2_592_000), at: 240) // a width
        let model = AdditionalRateLimit(id: "m", name: "M", usedPercent: 100,
                                        resetsAt: base + 9_000, primaryWindowSeconds: 18_000)
        try await write(reading(secondary: 20, secondaryWidth: 2_592_000, models: [model]),
                        at: 360)                                                // a model came
        let full = AdditionalRateLimit(id: "m", name: "M", usedPercent: 100,
                                       resetsAt: base + 9_000, primaryWindowSeconds: 18_000)
        try await write(reading(secondary: 20, secondaryWidth: 2_592_000, models: [full]),
                        at: 480)                                                // same: no run
        let stored = try await runs()
        XCTAssertEqual(stored.count, 4)
        XCTAssertFalse(stored[3].blocked, "a model's limit never decides blocked")
    }

    func testAModelReachingItsLimitStartsARun() async throws {
        let filling = AdditionalRateLimit(id: "m", name: "M", usedPercent: 95,
                                          resetsAt: base + 9_000, primaryWindowSeconds: 18_000)
        let full = AdditionalRateLimit(id: "m", name: "M", usedPercent: 100,
                                       resetsAt: base + 9_000, primaryWindowSeconds: 18_000)
        try await write(reading(models: [filling]), at: 0)
        try await write(reading(models: [full]), at: 120)
        let stored = try await runs()
        XCTAssertEqual(stored.count, 2)
        XCTAssertEqual(stored.map(\.blocked), [false, false])
    }

    /// Two model entries with the same key and window: each keeps its own facts, in provider order,
    /// the second with an occurrence number. Encoded, reread and extended, in both orders; a swap of
    /// the two starts a run.
    func testTwoModelEntriesWithTheSameKeyKeepTheirOwnFacts() async throws {
        let entry = { (used: Double) in
            AdditionalRateLimit(id: nil, name: "M", usedPercent: used, resetsAt: self.base + 9_000,
                                primaryWindowSeconds: 18_000)
        }
        let t = Int(base.timeIntervalSince1970)
        for (name, order) in [("low-first", [10.0, 100.0]), ("full-first", [100.0, 10.0])] {
            let key = AccountKey(rawValue: "codex:twins-\(name)")
            try await write(reading(account: key, models: order.map(entry)), at: 0)
            try await write(reading(account: key, models: order.map(entry)), at: 120)
            var stored = try await runs(key)
            XCTAssertEqual(stored.count, 1, name)
            let models = try XCTUnwrap(stored.first?.limits.filter(\.isModel))
            XCTAssertEqual(models.map(\.occurrence), [nil, 2], name)
            XCTAssertEqual(models.map(\.first.percent), order.map { Optional($0) }, name)
            XCTAssertEqual(models.map(\.last.percent), order.map { Optional($0) }, name)
            XCTAssertEqual(models.map(\.spent), order.map { $0 >= 100 }, name)
            XCTAssertEqual(stored.first?.blocked, false, name)
            let text = try await store.withPool { pool in
                try pool.read { db in
                    try String.fetchOne(db, sql: "SELECT limits FROM reading_runs WHERE account_key = ?",
                                        arguments: [key.rawValue]) ?? ""
                }
            }
            XCTAssertTrue(text.contains(#""model":"M","occurrence":2,"#), name)
            XCTAssertEqual(text.components(separatedBy: "\"occurrence\"").count - 1, 1, name)
            XCTAssertTrue(text.contains("[\(order[1] == 100 ? 100 : 10),\(t + 9_000)]"), name)

            // The provider swaps the two: the spent one moved, so a new run starts.
            try await write(reading(account: key, models: order.reversed().map(entry)), at: 240)
            stored = try await runs(key)
            XCTAssertEqual(stored.count, 2, name)
            XCTAssertEqual(stored.last?.limits.filter(\.isModel).map(\.first.percent),
                           order.reversed().map { Optional($0) }, name)
        }
    }

    /// A second `M` and an entry literally named `M#2` are two limits: the key is the model, its
    /// occurrence and the slot, never a joined string, so neither overwrites the other.
    func testASecondOccurrenceAndANameThatLooksLikeItStayApart() async throws {
        let entry = { (name: String, used: Double) in
            AdditionalRateLimit(id: nil, name: name, usedPercent: used, resetsAt: self.base + 9_000,
                                primaryWindowSeconds: 18_000)
        }
        let key = AccountKey(rawValue: "codex:look-alike")
        let models = [entry("M", 10), entry("M", 100), entry("M#2", 20)]
        try await write(reading(account: key, models: models), at: 0)
        try await write(reading(account: key, models: models), at: 120)
        let stored = try await runs(key)
        XCTAssertEqual(stored.count, 1)
        let read = try XCTUnwrap(stored.first?.limits.filter(\.isModel))
        XCTAssertEqual(read.map(\.model), ["M", "M", "M#2"])
        XCTAssertEqual(read.map(\.occurrence), [nil, 2, nil])
        XCTAssertEqual(read.map(\.first.percent), [10, 100, 20])
        XCTAssertEqual(read.map(\.last.percent), [10, 100, 20])
        XCTAssertEqual(read.map(\.spent), [false, true, false])
    }

    /// A model's window past its reset is not spent, also while the provider still sends 100.
    func testAModelPastItsResetIsNotSpent() async throws {
        let full = AdditionalRateLimit(id: "m", name: "M", usedPercent: 100,
                                       resetsAt: base + 300, primaryWindowSeconds: 18_000)
        try await write(reading(models: [full]), at: 0)
        try await write(reading(models: [full]), at: 420)                        // reset + 120 s
        let stored = try await runs()
        XCTAssertEqual(stored.count, 2)
        XCTAssertEqual(stored.map { $0.limits.filter(\.isModel).map(\.spent) }, [[true], [false]])
        XCTAssertEqual(stored.last?.limits.last?.first.percent, 100, "the percent stays as sent")
    }

    func testRuleFourAResetAppearsGoesOrMovesFromTheRunsFirstReading() async throws {
        // Drift of 30 s at a time: the third step is 90 s from the run's first reading.
        try await write(reading(primaryReset: 9_000), at: 0)
        try await write(reading(primaryReset: 9_030), at: 120)
        try await write(reading(primaryReset: 9_060), at: 240)
        try await write(reading(primaryReset: 9_090), at: 360)
        try await write(reading(primaryReset: nil), at: 480)                     // went
        try await write(reading(primaryReset: 9_090), at: 600)                   // came back
        let stored = try await runs()
        XCTAssertEqual(stored.count, 4)
        XCTAssertEqual(stored[0].limits[0].last.reset, Int(base.timeIntervalSince1970) + 9_060)
    }

    func testRuleFiveAFall() async throws {
        try await write(reading(primary: 30), at: 0)
        try await write(reading(primary: 20), at: 120)                           // percent fell
        let monthly = { (used: Double) in
            MonthlyLimit(limitAmount: 100, usedAmount: used, remainingPercent: Int(100 - used),
                         resetsAt: self.base + 900_000)
        }
        try await write(reading(primary: 20, monthly: monthly(40)), at: 240)     // a limit came
        try await write(reading(primary: 20, monthly: monthly(41)), at: 360)     // rise: same
        try await write(reading(primary: 20, monthly: monthly(10)), at: 480)     // amount fell
        let stored = try await runs()
        XCTAssertEqual(stored.count, 4)
        XCTAssertEqual(stored[2].monthlyUsedFirst, 40)
        XCTAssertEqual(stored[2].monthlyUsedLast, 41)
    }

    /// A percent that went missing and came back hides any fall between the two readings, so it
    /// starts a run on each side.
    func testAPercentGoingMissingOrComingBackStartsARun() async throws {
        try await write(reading(primary: 30), at: 0)
        try await write(reading(primary: nil), at: 120)
        try await write(reading(primary: 10), at: 240)
        let awaited2 = try await runs().count
        XCTAssertEqual(awaited2, 3)
    }

    func testCreditsFallStartsARun() async throws {
        try await write(claude(extra: credits("7.50")), at: 0)
        try await write(claude(extra: credits("2.00")), at: 120)
        let awaited3 = try await claudeRuns().count
        XCTAssertEqual(awaited3, 2)
    }

    func testRuleSixMoney() async throws {
        // Paying ↔ not paying: Claude charges once a window is spent.
        try await write(claude(primary: 50, extra: credits("1")), at: 0)
        try await write(claude(primary: 100, extra: credits("1")), at: 120)
        // The cap changed.
        try await write(claude(primary: 100, extra: credits("1", cap: 9_000)), at: 240)
        // The same amounts under another manager.
        try await write(claude(primary: 100, extra: credits("1", cap: 9_000, org: true)), at: 360)
        // Unchanged.
        try await write(claude(primary: 100, extra: credits("1", cap: 9_000, org: true)), at: 480)
        let stored = try await claudeRuns()
        XCTAssertEqual(stored.count, 4)
        XCTAssertEqual(stored.map(\.creditsPaying), [false, true, true, true])
        XCTAssertEqual(stored.map(\.creditsManagedByOrganization), [false, false, false, true])
    }

    /// Credits stop paying while the limit stays spent: the block holds and nothing else of the
    /// reading changes but the figure rising to its cap.
    func testCreditsStoppingInsideABlockStartsARun() async throws {
        try await write(claude(primary: 100, extra: credits("49", cap: 5_000)), at: 0)
        try await write(claude(primary: 100, extra: credits("50", cap: 5_000)), at: 120)
        let stored = try await claudeRuns()
        XCTAssertEqual(stored.map(\.blocked), [true, true])
        XCTAssertEqual(stored.map(\.creditsPaying), [true, false])
    }

    func testRuleSixTheBalanceClass() async throws {
        try await write(reading(), at: 0)                                        // not reported
        try await write(reading(provenance: .init(balance: 0)), at: 120)         // zero
        try await write(reading(provenance: .init(balance: 5)), at: 240)         // above zero
        try await write(reading(provenance: .init(balance: 3)), at: 360)         // still above
        try await write(reading(provenance: .init(balance: 0)), at: 480)         // zero again
        let awaited4 = try await runs().map(\.balanceLast)
        XCTAssertEqual(awaited4, [nil, 0, 3, 0])
    }

    func testRuleSixTheMonthlyCapOrUnit() async throws {
        let cap = { (limit: Double, unit: QuotaUnit) in
            MonthlyLimit(limitAmount: limit, usedAmount: 10, remainingPercent: 90,
                         resetsAt: self.base + 900_000, unit: unit)
        }
        try await write(reading(monthly: cap(100, .credits)), at: 0)
        try await write(reading(monthly: cap(200, .credits)), at: 120)
        try await write(reading(monthly: cap(200, .money(currency: "USD", exponent: 2))), at: 240)
        let stored = try await runs()
        XCTAssertEqual(stored.count, 3)
        XCTAssertEqual(stored[2].monthlyCurrency, "USD")
        XCTAssertEqual(stored[2].monthlyExponent, 2)
    }

    func testRuleSevenAPlanReadingsFieldsButNotItsTime() async throws {
        let plan = { (word: String, at: TimeInterval) in
            ReadingProvenance(plans: [PlanReading(source: .codexAccount, readAt: self.base + at,
                                                  word: word)])
        }
        try await write(reading(provenance: plan("plus", 0)), at: 0)
        try await write(reading(provenance: plan("plus", 120)), at: 120)
        try await write(reading(provenance: plan("pro", 240)), at: 240)
        let stored = try await runs()
        XCTAssertEqual(stored.count, 2)
        let t = Int(base.timeIntervalSince1970)
        XCTAssertEqual(stored[0].plans.map { [$0.firstReadAt, $0.lastReadAt] }, [[t, t + 120]])
        XCTAssertEqual(stored[1].plans.first?.fields.word, "pro")
    }

    /// A profile reused from memory keeps the time it was read; a fresh identical one moves `last`.
    func testAProfileReusedAcrossAnHourAgainstAFreshOne() async throws {
        let profile = { (at: TimeInterval) in
            ReadingProvenance(plans: [PlanReading(source: .claudeProfile, readAt: self.base + at,
                                                  max: true, tier: "synthetic_tier")])
        }
        let key = AccountKey(rawValue: "claude:synthetic")
        try await write(reading(tool: .claude, account: key, provenance: profile(-7_200)), at: 0)
        try await write(reading(tool: .claude, account: key, provenance: profile(-7_200)), at: 120)
        try await write(reading(tool: .claude, account: key, provenance: profile(240)), at: 240)
        let stored = try await claudeRuns()
        XCTAssertEqual(stored.count, 1)
        let t = Int(base.timeIntervalSince1970)
        XCTAssertEqual(stored[0].plans.map { [$0.firstReadAt, $0.lastReadAt] }, [[t - 7_200, t + 240]])
    }

    func testRuleEightANewUTCHour() async throws {
        try await write(claude(extra: credits("1.00")), at: 3_300)
        try await write(claude(extra: credits("1.50")), at: 3_540)
        try await write(claude(extra: credits("2.25")), at: 3_660)
        let stored = try await claudeRuns()
        XCTAssertEqual(stored.count, 2)
        XCTAssertEqual(stored.map(\.creditsLast), ["1.5", "2.25"],
                       "each hour keeps its last live credits figure")
    }

    func testTwoChangesInOneSecond() async throws {
        try await write(reading(primary: 99), at: 0)
        try await write(reading(primary: 100, flag: true), at: 0)
        let stored = try await runs()
        XCTAssertEqual(stored.count, 2)
        XCTAssertEqual(stored.map(\.blocked), [false, true])
        XCTAssertLessThan(stored[0].id ?? 0, stored[1].id ?? 0)
    }

    func testProviderAndGoalTogether() async throws {
        try await write(reading(primary: 40, flag: true,
                                provenance: .init(reachedSignals: [.goalDatabase, .provider])),
                        at: 0)
        let stored = try await runs()
        XCTAssertEqual(stored.first?.signals, [.goal, .provider])
        XCTAssertEqual(stored.first?.blocked, true)
    }

    func testALimitPastItsResetIsNotSpent() async throws {
        // The provider still says 100 a minute and a half after its reset.
        try await write(reading(primary: 100, primaryReset: -90, flag: true), at: 0)
        let stored = try await runs()
        XCTAssertEqual(stored.first?.blocked, false)
        XCTAssertEqual(stored.first?.limits.first?.first.percent, 100, "the percent stays as sent")
        XCTAssertTrue(stored.first?.spentAccountLimits.isEmpty ?? false)
    }

    /// Claude's weekly reset is steadied at 10:20 while the reply reports 10:20:50. At 10:21:20 the
    /// state has dropped the weekly (80 s past the anchor) and the five-hour still holds the block:
    /// which limits are spent changed, so a run starts, and only the five-hour is spent in it.
    func testSpentComesFromTheDegradedReadingNotTheStoredReset() async throws {
        let key = AccountKey(rawValue: "claude:synthetic")
        let anchor = base + 1_200
        let both = { (at: Date) -> QuotaSnapshot in
            QuotaSnapshot(tool: .claude, primaryUsedPct: 100, primaryResetsAt: self.base + 9_000,
                          primaryWindowSeconds: 18_000, secondaryUsedPct: 100,
                          secondaryResetsAt: anchor, rateLimitReached: true, accountKey: key,
                          reportedSecondaryResetsAt: anchor + 50)
        }
        try await write(both(base + 1_140), at: 1_140)     // 10:19
        try await write(both(base + 1_280), at: 1_280)     // 10:21:20
        let stored = try await claudeRuns()
        XCTAssertEqual(stored.count, 2)
        XCTAssertEqual(stored.map(\.blocked), [true, true])
        XCTAssertEqual(stored.last?.spentAccountLimits.map(\.slot), ["primary"])
        XCTAssertEqual(stored.last?.limits.last?.first.reset, Int(anchor.timeIntervalSince1970) + 50,
                       "the reported reset stays as sent")
    }

    /// At its reset + 60.5 s the limit is past its reset for the state; whole seconds must not
    /// make it spent again in the record.
    func testHalfASecondPastTheToleranceIsNotSpent() async throws {
        let reset = base + 600
        try await write(reading(primary: 100, primaryReset: 600, flag: true), at: 480)
        try await store.writePoll(snapshot: reading(primary: 100, primaryReset: 600, flag: true),
                                  now: reset + 60.5)
        let stored = try await runs()
        XCTAssertEqual(stored.map(\.blocked), [true, false])
        XCTAssertEqual(stored.last?.spentAccountLimits.isEmpty, true)
    }

    // MARK: Credits

    func testLiveZeroAndExactDecimals() async throws {
        try await write(claude(extra: credits("0")), at: 0)
        try await write(claude(extra: credits("12.345")), at: 120)
        let stored = try await claudeRuns()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored[0].creditsFirst, "0")
        XCTAssertEqual(stored[0].creditsLast, "12.345")
        XCTAssertEqual(stored[0].creditsCap, "50")
        XCTAssertEqual(stored[0].creditsCurrency, "USD")
        XCTAssertEqual(stored[0].creditsExponent, 2)
    }

    func testACachedFigureLeavesTheLiveOnesAlone() async throws {
        // Cached first in the run: nothing of the amounts is set, and credits are not paying.
        try await write(claude(primary: 100, extra: credits("3", enabled: false, cached: true)), at: 0)
        var stored = try await claudeRuns()
        XCTAssertEqual(stored.count, 1)
        XCTAssertNil(stored[0].creditsFirst)
        XCTAssertNil(stored[0].creditsCap)
        XCTAssertEqual(stored[0].creditsPaying, false)

        // Cached later in a run: the live figure and its time stay.
        try await write(claude(extra: credits("4", enabled: false)), at: 600)
        try await write(claude(extra: credits("4", enabled: false, cached: true)), at: 720)
        stored = try await claudeRuns()
        XCTAssertEqual(stored.count, 2)
        XCTAssertEqual(stored[1].creditsLast, "4")
        XCTAssertEqual(stored[1].creditsLastAt, Int(base.timeIntervalSince1970) + 600)
        XCTAssertEqual(stored[1].lastAt, Int(base.timeIntervalSince1970) + 720)
    }

    func testFirstAndLastFiguresEachWithTheirTime() async throws {
        try await write(claude(extra: credits("2")), at: 0)
        try await write(claude(extra: credits("7")), at: 120)
        let key = AccountKey(rawValue: "claude:synthetic-2")
        try await write(reading(tool: .claude, account: key, extra: credits("5")), at: 0)
        try await write(reading(tool: .claude, account: key, extra: credits("7")), at: 120)
        let one = try await claudeRuns()
        let two = try await runs(key, tool: .claude)
        XCTAssertEqual(one.map(\.creditsFirst), ["2"])
        XCTAssertEqual(two.map(\.creditsFirst), ["5"])
        XCTAssertEqual(one.map(\.creditsLast), ["7"])
        XCTAssertEqual(two.map(\.creditsLast), ["7"])
        XCTAssertEqual(one[0].creditsFirstAt, Int(base.timeIntervalSince1970))
        XCTAssertEqual(one[0].creditsLastAt, Int(base.timeIntervalSince1970) + 120)
    }

    func testCodexCreditsAreNotReported() async throws {
        try await write(reading(extra: .disabled), at: 0)
        let awaited5 = try await runs().first?.creditsPaying
        XCTAssertNil(awaited5)
        try await write(claude(extra: nil), at: 0)
        let awaited6 = try await claudeRuns().first?.creditsPaying
        XCTAssertNil(awaited6)
    }

    // MARK: The stored text

    func testTheLimitsAndPlansText() async throws {
        let long = String(repeating: "x", count: 1_001)
        try await write(reading(
            primary: 41, secondary: 7, secondaryWidth: nil,
            models: [AdditionalRateLimit(id: nil, name: "Model N", usedPercent: 3,
                                         resetsAt: base + 9_000, primaryWindowSeconds: 18_000)],
            provenance: .init(plans: [
                PlanReading(source: .codexWeb, readAt: base, word: "pro"),
                PlanReading(source: .codexAccount, readAt: base, word: long),
            ])), at: 0)
        let row = try await store.withPool { pool in
            try pool.read { db -> [String: String] in
                let row = try Row.fetchOne(db, sql: "SELECT limits, plans FROM reading_runs")
                return ["limits": row?["limits"] ?? "", "plans": row?["plans"] ?? ""]
            }
        }
        let t = Int(base.timeIntervalSince1970)
        XCTAssertEqual(row["limits"], """
            [{"first":[41,\(t + 9_000)],"last":[41,\(t + 9_000)],"seconds":18000,"slot":"primary","spent":false},\
            {"first":[7,\(t + 400_000)],"last":[7,\(t + 400_000)],"slot":"secondary","spent":false},\
            {"first":[3,\(t + 9_000)],"last":[3,\(t + 9_000)],"model":"Model N","seconds":18000,"slot":"primary","spent":false}]
            """)
        XCTAssertEqual(row["plans"], """
            [{"at":[\(t),\(t)],"omitted":["word"],"source":"codex_account"},\
            {"at":[\(t),\(t)],"source":"codex_web","word":"pro"}]
            """)
    }

    func testNoPlanReadIsRecordedAsNone() async throws {
        try await write(reading(), at: 0)
        let plans = try await store.withPool { pool in
            try pool.read { db in try String.fetchOne(db, sql: "SELECT plans FROM reading_runs") }
        }
        XCTAssertEqual(plans, "[]")
    }

    // MARK: Accounts

    func testAReadingWithNoAccountWritesNeitherTable() async throws {
        let snapshot = QuotaSnapshot(tool: .codex, primaryUsedPct: nil, primaryResetsAt: nil,
                                     secondaryUsedPct: 20, secondaryResetsAt: base + 400_000,
                                     rateLimitReached: false)
        try await store.writePoll(snapshot: snapshot, now: base)
        let awaited7 = try await count("SELECT COUNT(*) FROM reading_runs")
        XCTAssertEqual(awaited7, 0)
        let awaited8 = try await count("SELECT COUNT(*) FROM weekly_series")
        XCTAssertEqual(awaited8, 0)
        let awaited9 = try await count("SELECT COUNT(*) FROM poll_snapshots")
        XCTAssertEqual(awaited9, 1)
    }

    func testEachAccountHasItsOwnRuns() async throws {
        try await write(reading(), at: 0)
        try await write(reading(account: other, primary: 100, flag: true), at: 60)
        try await write(reading(), at: 120)
        let awaited10 = try await runs().count
        XCTAssertEqual(awaited10, 1)
        let awaited11 = try await runs(other).count
        XCTAssertEqual(awaited11, 1)
    }

    // MARK: Writing

    func testARunFailureKeepsThePollAndTheWeeklyRowAndTheNextPollRecovers() async throws {
        try await execute("""
            CREATE TRIGGER fail_runs BEFORE INSERT ON reading_runs
            BEGIN SELECT RAISE(ABORT, 'forced'); END
            """)
        try await write(reading(primary: nil, primaryReset: nil, secondary: 20), at: 0)
        let awaited12 = try await count("SELECT COUNT(*) FROM poll_snapshots")
        XCTAssertEqual(awaited12, 1)
        let awaited13 = try await count("SELECT COUNT(*) FROM weekly_series")
        XCTAssertEqual(awaited13, 1)
        let awaited14 = try await count("SELECT COUNT(*) FROM reading_runs")
        XCTAssertEqual(awaited14, 0)

        try await execute("DROP TRIGGER fail_runs")
        try await write(reading(primary: nil, primaryReset: nil, secondary: 20), at: 120)
        let awaited15 = try await runs().count
        XCTAssertEqual(awaited15, 1)
    }

    func testAWeeklyFailureKeepsThePollAndTheRun() async throws {
        try await execute("""
            CREATE TRIGGER fail_weekly BEFORE INSERT ON weekly_series
            BEGIN SELECT RAISE(ABORT, 'forced'); END
            """)
        try await write(reading(primary: nil, primaryReset: nil, secondary: 20), at: 0)
        let awaited16 = try await count("SELECT COUNT(*) FROM poll_snapshots")
        XCTAssertEqual(awaited16, 1)
        let awaited17 = try await count("SELECT COUNT(*) FROM weekly_series")
        XCTAssertEqual(awaited17, 0)
        let awaited18 = try await runs().count
        XCTAssertEqual(awaited18, 1)
    }

    func testAnUpdateFailureKeepsThePollAndTheRunAsItWas() async throws {
        try await write(reading(primary: 10), at: 0)
        try await execute("""
            CREATE TRIGGER fail_update BEFORE UPDATE ON reading_runs
            BEGIN SELECT RAISE(ABORT, 'forced'); END
            """)
        try await write(reading(primary: 20), at: 120)
        let awaited19 = try await count("SELECT COUNT(*) FROM poll_snapshots")
        XCTAssertEqual(awaited19, 2)
        let awaited20 = try await runs().first?.limits.first?.last.percent
        XCTAssertEqual(awaited20, 10)
    }

    /// Every column of the latest run holding a value of the wrong type: the poll goes on, the bad
    /// row stays as it is, a new run starts, and the next poll extends that one. The reader skips
    /// the bad row. Nothing traps.
    func testADamagedColumnOfTheLatestRunNeverStopsAPoll() async throws {
        let wrong = [
            "first_at", "last_at", "blocked", "credits_paying", "credits_first_at",
            "credits_last_at", "credits_exponent", "credits_managed_by_org", "monthly_exponent",
            "balance_first", "balance_last", "monthly_used_first", "monthly_used_last", "monthly_cap",
        ].map { ($0, "'oops'") } + [
            "signals", "limits", "plans", "credits_first", "credits_last", "credits_cap",
            "credits_currency", "monthly_currency",
        ].map { ($0, "X'FF'") }
        let t = Int(base.timeIntervalSince1970)
        for (column, value) in wrong {
            let key = AccountKey(rawValue: "codex:damaged-\(column)")
            try await write(reading(account: key), at: 0)
            try await execute(
                "UPDATE reading_runs SET \(column) = \(value) WHERE account_key = '\(key.rawValue)'")
            try await write(reading(account: key), at: 120)
            try await write(reading(account: key), at: 240)
            let total = try await count(
                "SELECT COUNT(*) FROM reading_runs WHERE account_key = '\(key.rawValue)'")
            XCTAssertEqual(total, 2, column)
            let readable = try await runs(key)
            XCTAssertEqual(readable.map(\.firstAt), [t + 120], column)
            XCTAssertEqual(readable.map(\.lastAt), [t + 240], column)
        }
    }

    /// Numbers of the right type but outside any sane range, in the latest run: the row is
    /// rejected on decode, so no arithmetic meets them. The next poll starts a healthy run and the
    /// one after extends it.
    func testAnOutOfRangeNumberInTheLatestRunNeverStopsAPoll() async throws {
        let damage = [
            ("last-min", "UPDATE reading_runs SET last_at = -9223372036854775808"),
            ("last-max", "UPDATE reading_runs SET last_at = 9223372036854775807"),
            ("first-after-last", "UPDATE reading_runs SET first_at = last_at + 1"),
            ("after-2200", "UPDATE reading_runs SET first_at = 7258118401, last_at = 7258118401"),
            ("credits-time", "UPDATE reading_runs SET credits_last_at = -9223372036854775808"),
            ("reset", #"UPDATE reading_runs SET limits = '[{"first":[10,9223372036854775807],"last":[10,9223372036854775807],"seconds":18000,"slot":"primary","spent":false}]'"#),
            ("negative-reset", #"UPDATE reading_runs SET limits = '[{"first":[10,-9223372036854775808],"last":[10,1800009000],"seconds":18000,"slot":"primary","spent":false}]'"#),
            ("width", #"UPDATE reading_runs SET limits = '[{"first":[10,1800009000],"last":[10,1800009000],"seconds":9223372036854775807,"slot":"primary","spent":false}]'"#),
            ("occurrence", #"UPDATE reading_runs SET limits = '[{"first":[10,1800009000],"last":[10,1800009000],"model":"M","occurrence":1,"seconds":18000,"slot":"primary","spent":false}]'"#),
            ("plan-time", #"UPDATE reading_runs SET plans = '[{"at":[9223372036854775807,9223372036854775807],"source":"codex_account","word":"x"}]'"#),
        ]
        let t = Int(base.timeIntervalSince1970)
        for (name, sql) in damage {
            let key = AccountKey(rawValue: "codex:range-\(name)")
            try await write(reading(account: key), at: 0)
            try await execute(sql + " WHERE account_key = '\(key.rawValue)'")
            try await write(reading(account: key), at: 120)
            try await write(reading(account: key), at: 240)
            let total = try await count(
                "SELECT COUNT(*) FROM reading_runs WHERE account_key = '\(key.rawValue)'")
            XCTAssertEqual(total, 2, name)
            let readable = try await runs(key)
            XCTAssertEqual(readable.map(\.firstAt), [t + 120], name)
            XCTAssertEqual(readable.map(\.lastAt), [t + 240], name)
        }
    }

    /// A reading's reset or width outside the sane range is stored as missing, so the writer never
    /// writes a row it would reject.
    func testAnOutOfRangeResetOrWidthInAReadingIsStoredAsMissing() async throws {
        let far = Date(timeIntervalSince1970: 9e18)
        let snapshot = QuotaSnapshot(
            tool: .codex, primaryUsedPct: 10, primaryResetsAt: far,
            primaryWindowSeconds: Int.max, secondaryUsedPct: 20,
            secondaryResetsAt: Date(timeIntervalSince1970: -5), secondaryWindowSeconds: -1,
            rateLimitReached: false, accountKey: account)
        try await write(snapshot, at: 0)
        try await write(snapshot, at: 120)
        let stored = try await runs()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.lastAt, Int(base.timeIntervalSince1970) + 120)
        XCTAssertEqual(stored.first?.limits.map(\.first.reset), [nil, nil])
        XCTAssertEqual(stored.first?.limits.map(\.seconds), [nil, nil])
        XCTAssertEqual(stored.first?.limits.map(\.first.percent), [10, 20])
    }

    func testAnUndecodableLatestRunIsLeftAndANewOneStarts() async throws {
        try await write(reading(), at: 0)
        try await execute("UPDATE reading_runs SET limits = 'not json'")
        try await write(reading(), at: 120)
        let awaited21 = try await count("SELECT COUNT(*) FROM reading_runs")
        XCTAssertEqual(awaited21, 2)
        let awaited22 = try await count("SELECT COUNT(*) FROM reading_runs WHERE limits = 'not json'")
        XCTAssertEqual(awaited22, 1)
        let awaited23 = try await runs().count
        XCTAssertEqual(awaited23, 1, "the reader skips the row it cannot decode")
        try await write(reading(), at: 240)
        let awaited24 = try await count("SELECT COUNT(*) FROM reading_runs")
        XCTAssertEqual(awaited24, 2)
    }

    // MARK: Saved resets and monthly units at both ends

    private func saved(_ count: Int, complete: Bool = false,
                       expiry: Int? = nil) -> ReadingProvenance {
        ReadingProvenance(savedResets: SavedResets(count: count, complete: complete,
                                                   nextExpiry: expiry))
    }

    private func column(_ name: String) async throws -> [String?] {
        try await store.withPool { pool in
            try pool.read { db in
                try String?.fetchAll(db, sql: "SELECT \(name) FROM reading_runs ORDER BY id")
            }
        }
    }

    /// Each end alone: the first only from the run's first reading, the last from every reading
    /// and cleared by one with no count. A change of count starts no run.
    func testSavedResetsAtEachEndAndNoNewRunOnAChange() async throws {
        let t = Int(base.timeIntervalSince1970)
        try await write(reading(provenance: saved(3, complete: true, expiry: t + 50_000)), at: 0)
        try await write(reading(provenance: saved(2)), at: 120)
        var stored = try await runs()
        XCTAssertEqual(stored.count, 1, "a change of count starts no run")
        XCTAssertEqual(stored[0].savedResetsFirst,
                       .init(at: t, count: 3, complete: true, nextExpiry: t + 50_000))
        XCTAssertEqual(stored[0].savedResetsLast,
                       .init(at: t + 120, count: 2, complete: false, nextExpiry: nil))

        try await write(reading(), at: 240)
        stored = try await runs()
        XCTAssertEqual(stored.count, 1)
        XCTAssertNotNil(stored[0].savedResetsFirst)
        XCTAssertNil(stored[0].savedResetsLast, "a reading with no count clears the last end")
        let text = try await column("saved_resets")
        XCTAssertEqual(text, [#"{"first":{"at":\#(t),"complete":true,"count":3,"next_expiry":\#(t + 50_000)}}"#])

        try await write(reading(provenance: saved(1)), at: 360)
        stored = try await runs()
        XCTAssertEqual(stored[0].savedResetsLast?.count, 1)
        XCTAssertEqual(stored[0].savedResetsLast?.at, t + 360)

        // A run that starts with no count has no first end, whatever comes later.
        try await write(reading(primary: 5), at: 480)
        try await write(reading(primary: 6, provenance: saved(1)), at: 600)
        stored = try await runs()
        XCTAssertEqual(stored.count, 2)
        XCTAssertNil(stored[1].savedResetsFirst)
        XCTAssertEqual(stored[1].savedResetsLast?.at, t + 600)
    }

    func testNoCountAtAllLeavesTheColumnNull() async throws {
        try await write(reading(), at: 0)
        try await write(reading(), at: 120)
        let text = try await column("saved_resets")
        XCTAssertEqual(text, [nil])
        let units = try await column("monthly_units_sent")
        XCTAssertEqual(units, [nil])
    }

    private let claudeKey = AccountKey(rawValue: "claude:synthetic")

    private func claudeMonthly(units: MonthlyUnitsSent?, used: Double = 1_000) -> QuotaSnapshot {
        reading(tool: .claude, account: claudeKey, primary: nil, primaryReset: nil,
                primaryWidth: nil,
                monthly: MonthlyLimit(limitAmount: 50_000, usedAmount: used,
                                      remainingPercent: Int(100 - used / 500),
                                      resetsAt: base + 900_000,
                                      unit: .money(currency: "USD", exponent: 2)),
                provenance: ReadingProvenance(monthlyUnitsSent: units))
    }

    /// Neither, only one, or both sent: each end keeps what was sent, never the default the
    /// adapter filled in. The `v32` columns keep the unit the limit was counted in.
    func testMonthlyUnitsAsSent() async throws {
        let t = Int(base.timeIntervalSince1970)
        try await write(claudeMonthly(units: nil), at: 0)
        try await write(claudeMonthly(units: .init(currency: nil, exponent: 2)), at: 120)
        var stored = try await claudeRuns()
        XCTAssertEqual(stored.count, 1)
        XCTAssertNil(stored[0].monthlyUnitsFirst, "neither sent: no end")
        XCTAssertEqual(stored[0].monthlyUnitsLast, .init(at: t + 120, currency: nil, exponent: 2))
        XCTAssertEqual(stored[0].monthlyCurrency, "USD")
        XCTAssertEqual(stored[0].monthlyExponent, 2)

        try await write(claudeMonthly(units: .init(currency: "USD", exponent: 2)), at: 240)
        stored = try await claudeRuns()
        XCTAssertEqual(stored[0].monthlyUnitsLast, .init(at: t + 240, currency: "USD", exponent: 2))
        let text = try await column("monthly_units_sent")
        XCTAssertEqual(text, [#"{"last":{"at":\#(t + 240),"currency":"USD","exponent":2}}"#])

        try await write(claudeMonthly(units: nil), at: 360)
        stored = try await claudeRuns()
        XCTAssertNil(stored[0].monthlyUnitsLast, "a reading that sent neither clears the last end")

        // A reading with no monthly limit keeps no units, whatever its provenance says.
        let noLimit = reading(account: AccountKey(rawValue: "codex:units"),
                              provenance: ReadingProvenance(
                                  monthlyUnitsSent: .init(currency: "USD", exponent: 2)))
        try await write(noLimit, at: 0)
        let codex = try await runs(AccountKey(rawValue: "codex:units"))
        XCTAssertNil(codex.first?.monthlyUnitsFirst)
    }

    /// A row an older build wrote and this build extends: the new columns were NULL, so only the
    /// last end is known. Units of a monthly reach work the same way.
    func testARowFromAnOlderBuildExtendedByThisOne() async throws {
        let t = Int(base.timeIntervalSince1970)
        try await write(claudeMonthly(units: .init(currency: "USD", exponent: 2)), at: 0)
        try await execute("UPDATE reading_runs SET saved_resets = NULL, monthly_units_sent = NULL")
        try await write(claudeMonthly(units: .init(currency: "USD", exponent: 2)), at: 120)
        let stored = try await claudeRuns()
        XCTAssertEqual(stored.count, 1)
        XCTAssertNil(stored[0].monthlyUnitsFirst)
        XCTAssertEqual(stored[0].monthlyUnitsLast?.at, t + 120)
    }

    /// A monthly reach a `v33` build wrote, extended by this one: the run is blocked on the
    /// monthly limit, its first units stay unknown, and only the last end is this build's.
    func testAMonthlyReachFromAnOlderBuildExtendedByThisOne() async throws {
        let t = Int(base.timeIntervalSince1970)
        let reach = claudeMonthly(units: .init(currency: "USD", exponent: 2), used: 50_000)
        try await write(reach, at: 0)
        try await execute("UPDATE reading_runs SET saved_resets = NULL, monthly_units_sent = NULL")
        try await write(reach, at: 120)
        let stored = try await claudeRuns()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored[0].spentAccountLimits.map(\.slot), ["monthly"])
        XCTAssertNil(stored[0].monthlyUnitsFirst, "the older build's first reading sent nothing kept")
        XCTAssertEqual(stored[0].monthlyUnitsLast, .init(at: t + 120, currency: "USD", exponent: 2))
    }

    /// Two readings in one second that extend one run: the second clears the last end and leaves
    /// the first, for the saved resets and the monthly units alike.
    func testASameSecondExtensionClearsTheLastEndAndKeepsTheFirst() async throws {
        let t = Int(base.timeIntervalSince1970)
        try await write(reading(provenance: saved(3)), at: 0)
        try await write(reading(), at: 0)
        var stored = try await runs()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored[0].savedResetsFirst, .init(at: t, count: 3, complete: false,
                                                         nextExpiry: nil))
        XCTAssertNil(stored[0].savedResetsLast)

        try await write(claudeMonthly(units: .init(currency: "USD", exponent: 2)), at: 0)
        try await write(claudeMonthly(units: nil), at: 0)
        let claude = try await claudeRuns()
        XCTAssertEqual(claude.count, 1)
        XCTAssertEqual(claude[0].monthlyUnitsFirst?.at, t)
        XCTAssertNil(claude[0].monthlyUnitsLast)
        stored = try await runs()
        XCTAssertEqual(stored.count, 1)
    }

    /// After a downgrade an older build extends the run by column name and moves `last_at`
    /// without touching the new columns: the stale last end no longer matches and is dropped,
    /// the first still counts, and this build's next reading sets the last again.
    func testAWriteAfterADowngrade() async throws {
        let t = Int(base.timeIntervalSince1970)
        try await write(reading(provenance: saved(4)), at: 0)
        try await write(reading(provenance: saved(3)), at: 120)
        try await execute("UPDATE reading_runs SET last_at = \(t + 240)")
        var stored = try await runs()
        XCTAssertEqual(stored[0].savedResetsFirst?.count, 4)
        XCTAssertNil(stored[0].savedResetsLast, "an end dated at another reading proves nothing")

        try await write(reading(provenance: saved(2)), at: 360)
        stored = try await runs()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored[0].savedResetsLast, .init(at: t + 360, count: 2, complete: false,
                                                        nextExpiry: nil))
    }

    /// Text that cannot be decoded rejects the row, as for every other column.
    func testUndecodableEndsRejectTheRow() async throws {
        let t = Int(base.timeIntervalSince1970)
        let damage = [
            ("saved-junk", "UPDATE reading_runs SET saved_resets = 'junk'"),
            ("saved-count", #"UPDATE reading_runs SET saved_resets = '{"first":{"at":\#(t)}}'"#),
            ("saved-negative", #"UPDATE reading_runs SET saved_resets = '{"first":{"at":\#(t),"count":-1}}'"#),
            ("saved-expiry", #"UPDATE reading_runs SET saved_resets = '{"first":{"at":\#(t),"count":1,"complete":true,"next_expiry":9223372036854775807}}'"#),
            ("units-junk", "UPDATE reading_runs SET monthly_units_sent = X'FF'"),
            ("units-type", #"UPDATE reading_runs SET monthly_units_sent = '{"last":{"at":\#(t),"exponent":"two"}}'"#),
        ]
        for (name, sql) in damage {
            let key = AccountKey(rawValue: "codex:ends-\(name)")
            try await write(reading(account: key, provenance: saved(1)), at: 0)
            try await execute(sql + " WHERE account_key = '\(key.rawValue)'")
            let readable = try await runs(key)
            XCTAssertEqual(readable, [], name)
        }
    }
}
