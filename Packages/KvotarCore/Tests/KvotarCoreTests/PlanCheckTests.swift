import XCTest
@testable import KvotarCore

/// The ground the conclusion tests share: nine weeks of quiet Codex readings every 4 hours, and
/// the events each test adds. Readings are held and written in time order when the check runs.
class PlanCheckRuleTestCase: PlanCheckTestCase {

    let end = 63 * 86_400.0
    let minute = 60.0
    var utcCalendar: Calendar { MonthlyRecord.utc }

    override func setUpWithError() throws {
        try super.setUpWithError()
        held = []
    }

    func check(_ account: AccountKey? = nil, tool: Tool = .codex, asOf: TimeInterval? = nil,
               answer: WorkAnswer? = nil, payer: PlanTable.Payer? = nil,
               shared: Bool = false, state given: PlanCheckState? = nil) async throws -> PlanCheckResult {
        try await flush()
        held = []
        let key = account ?? (tool == .claude ? claudeKey : codexKey)
        let at = time(asOf ?? end)
        var state = given ?? PlanCheckState()
        if given == nil {
            state.answer = answer.map { .init($0, at: at) }
            state.payer = payer.map { .init($0, at: at) }
            state.shared = shared ? .init(true, at: at) : nil
        }
        return PlanCheck.evaluate(.init(
            tool: tool, account: key, runs: try await runs(tool, key), table: table,
            asOf: date(asOf ?? end), calendar: utcCalendar, state: state))
    }

    /// The 5-hour limit full from `at` for `minutes`, read every 5 minutes, then a clear reading a
    /// minute after its reset.
    func fiveHourStop(at: TimeInterval, minutes: Int, account: AccountKey? = nil,
                      plan: String = "plus") async throws {
        let reset = at + TimeInterval(minutes) * minute
        var t = at
        while t < reset {
            try await write(codex(five: L(100, reset), weekly: L(10, weeklyReset(t)), plan: plan,
                                  account: account, at: t), at: t)
            t += 5 * minute
        }
        try await write(codex(five: L(0, reset + minute + 5 * hour), weekly: L(10, weeklyReset(t)),
                              plan: plan, account: account, at: reset + minute), at: reset + minute)
    }

    /// The weekly limit full for the last 30 minutes before the deadline `deadline`.
    func weeklyRunOut(before deadline: TimeInterval, account: AccountKey? = nil,
                      plan: String = "plus") async throws {
        var t = deadline - 30 * minute
        while t < deadline {
            try await write(codex(five: L(5, t + 5 * hour), weekly: L(100, deadline), plan: plan,
                                  account: account, at: t), at: t)
            t += 5 * minute
        }
    }

    /// The deadlines that fall in the Codex weeks counted back from `end`: week 0 holds day 59.
    func deadline(week k: Int) -> TimeInterval { (59 - 7 * TimeInterval(k)) * day }

    func offset(_ month: Int, _ day: Int) -> TimeInterval {
        MonthlyRecord.utc.date(from: DateComponents(year: 2027, month: month, day: day))!
            .timeIntervalSince(base)
    }

    /// A monthly-only account read every 4 hours from 15 January to `until`, reaching its limit on
    /// the 25th of each month whose start `reaches` accepts. `caps` gives the limit at each time.
    func monthlyAccount(_ name: String, caps: @escaping (TimeInterval) -> Double,
                        until: TimeInterval,
                        reaches: (TimeInterval) -> Bool = { _ in true }) async throws -> AccountKey {
        let account = AccountKey(rawValue: "codex:synthetic-\(name)")
        let feb1 = offset(2, 1), mar1 = offset(3, 1), apr1 = offset(4, 1)
        var at: TimeInterval = 0
        while at <= until {
            let reset = at < feb1 ? feb1 : at < mar1 ? mar1 : apr1
            let monthStart = reset == feb1 ? offset(1, 1) : reset == mar1 ? feb1 : mar1
            let cap = caps(at)
            let reachDay = monthStart + 24 * day
            let used = at >= reachDay && reaches(monthStart) ? cap
                : cap * 0.9 * min(1, (at - monthStart) / (24 * day))
            let limit = MonthlyLimit(limitAmount: cap, usedAmount: used, remainingPercent: 0,
                                     resetsAt: base + reset)
            try await write(codex(plan: "business", account: account, monthly: limit, at: at), at: at)
            at += 4 * hour
        }
        return account
    }
}

/// The conclusion, rule by rule (docs/spec/stops-and-plan-check.md, "The conclusion"): each one
/// matching, and just missing. Through the real run writer.
final class PlanCheckTests: PlanCheckRuleTestCase {

    // MARK: 1

    func testRule01() async throws {
        try await history(to: end)
        try await write(codex(five: L(20, end + 6 * hour), weekly: L(30, 66 * day), flag: true,
                              signals: [.provider], balance: 5, at: end + hour), at: end + hour)
        var found = try await check(asOf: end + hour + minute)
        XCTAssertEqual(found.conclusion, .stoppedWithCreditsLeft)
        XCTAssertEqual(found.evidence.creditsLeft, .init(at: time(end + hour), proof: .balance))

        // Just missing: no balance. The block stands, with no limit to name.
        let other = AccountKey(rawValue: "codex:synthetic-rule1")
        try await history(to: end, account: other)
        try await write(codex(five: L(20, end + 6 * hour), weekly: L(30, 66 * day), account: other,
                              flag: true, signals: [.provider], balance: 0, at: end + hour),
                        at: end + hour)
        found = try await check(other, asOf: end + hour + minute)
        XCTAssertEqual(found.conclusion, .blocking)
        XCTAssertEqual(found.block?.holding, [])
    }

    /// A block that reports only some of the account's limits proves nothing about the rest;
    /// one from before a plan change that settled is not on this plan.
    func testRule01NeedsEveryLimitOnThisPlan() async throws {
        try await history(to: end)
        try await write(codex(five: L(20, end + 6 * hour), weekly: L(100, 66 * day), at: end + hour),
                        at: end + hour)
        try await write(codex(five: L(80, end + 6 * hour), flag: true, signals: [.provider],
                              balance: 5, at: end + hour + 2 * minute), at: end + hour + 2 * minute)
        var found = try await check(asOf: end + hour + 3 * minute)
        XCTAssertNotEqual(found.conclusion, .stoppedWithCreditsLeft, "the weekly was not read")
        XCTAssertNil(found.evidence.creditsLeft)

        // The weekly back two minutes later: no open change, and the block still lacked it.
        let back = AccountKey(rawValue: "codex:synthetic-rule1-back")
        try await history(to: end, account: back)
        try await write(codex(five: L(80, end + 6 * hour), account: back, flag: true, signals: [.provider],
                              balance: 5, at: end + hour), at: end + hour)
        try await write(codex(five: L(80, end + 6 * hour), weekly: L(30, 66 * day), account: back,
                              at: end + hour + 2 * minute), at: end + hour + 2 * minute)
        found = try await check(back, asOf: end + hour + 3 * minute)
        XCTAssertNil(found.plan.pending)
        XCTAssertTrue(found.plan.counts(time(end + hour)))
        XCTAssertNotEqual(found.conclusion, .stoppedWithCreditsLeft)

        // Blocked with a balance on Plus; Pro 100 from an hour later, confirmed a day after.
        let changed = AccountKey(rawValue: "codex:synthetic-rule1-changed")
        let block = end - 4 * day
        try await history(to: block - 4 * hour, account: changed)
        try await write(codex(five: L(20, block + 6 * hour), weekly: L(30, weeklyReset(block)),
                              account: changed, flag: true, signals: [.provider], balance: 5,
                              at: block), at: block)
        try await history(from: block + hour, to: end, plan: "prolite", account: changed)
        found = try await check(changed)
        XCTAssertEqual(found.plan.countingStart, time(block + hour))
        XCTAssertNotEqual(found.conclusion, .stoppedWithCreditsLeft)
    }

    /// One blocked run: monthly room at its first reading, its reset passed at its last. Seven
    /// days on, only the first end had room, and it is too old.
    func testRule01EachEndWithinSevenDays() async throws {
        let monthly = MonthlyLimit(limitAmount: 100, usedAmount: 50, remainingPercent: 50,
                                   resetsAt: base + end + 4 * minute)
        try await poll(from: 0, to: end - 4 * hour, every: 4 * hour) { at in
            self.codex(five: L(5, at + 5 * self.hour), weekly: L(10, self.weeklyReset(at)),
                       monthly: MonthlyLimit(limitAmount: 100, usedAmount: 50, remainingPercent: 50,
                                             resetsAt: self.base + self.end + 4 * self.minute), at: at)
        }
        for at in [end, end + 5 * minute] {
            try await write(codex(five: L(20, end + 6 * hour), weekly: L(30, 66 * day), flag: true,
                                  signals: [.provider], monthly: monthly, at: at), at: at)
        }
        var found = try await check(asOf: end + 6 * minute)
        XCTAssertEqual(found.evidence.creditsLeft, .init(at: time(end), proof: .monthlyRoom))
        found = try await check(asOf: end + 7 * day + 3 * minute)
        XCTAssertNotEqual(found.conclusion, .stoppedWithCreditsLeft)
    }

    func testRule01WithAStaleMonthlyMeter() async throws {
        let monthly = { (reset: TimeInterval) in
            MonthlyLimit(limitAmount: 100, usedAmount: 50, remainingPercent: 50,
                         resetsAt: self.base + reset)
        }
        // At the reading's own second the reading is still usable, but the month has no room.
        for (name, reset, expected) in [("fresh", end + 10 * day, true), ("stale", end, false),
                                        ("at-the-reset", end + hour, false)] {
            let account = AccountKey(rawValue: "codex:synthetic-\(name)")
            // The monthly limit is read throughout: one new in the block would be a change.
            try await poll(from: 0, to: end, every: 4 * hour) { at in
                self.codex(five: L(5, at + 5 * self.hour), weekly: L(10, self.weeklyReset(at)),
                           account: account, monthly: monthly(end + 10 * self.day), at: at)
            }
            try await write(codex(five: L(20, end + 6 * hour), weekly: L(30, 66 * day),
                                  account: account, flag: true, signals: [.provider],
                                  monthly: monthly(reset), at: end + hour), at: end + hour)
            let found = try await check(account, asOf: end + hour + minute)
            XCTAssertEqual(found.conclusion == .stoppedWithCreditsLeft, expected, name)
        }
    }

    // MARK: 2 and 9

    func testRule02AndRule09() async throws {
        let feb1 = offset(2, 1), mar1 = offset(3, 1)
        let until = mar1 + 9 * day
        // A rise of 100 on 1 February and 200 on 1 March: no schedule.
        let uneven = try await monthlyAccount("uneven", caps: { $0 < feb1 ? 1_000 : $0 < mar1 ? 1_100 : 1_300 },
                                              until: until)
        var found = try await check(uneven, asOf: until)
        XCTAssertEqual(found.conclusion, .monthlyKeepsRunningOut(shared: false))
        found = try await check(uneven, asOf: until, shared: true)
        XCTAssertEqual(found.conclusion, .monthlyKeepsRunningOut(shared: true))

        // 100 each time: a schedule, rule 9.
        let even = try await monthlyAccount("even", caps: { $0 < feb1 ? 1_000 : $0 < mar1 ? 1_100 : 1_200 },
                                            until: until)
        found = try await check(even, asOf: until)
        XCTAssertEqual(found.conclusion, .monthlyOnSchedule)

        // Just missing: reached in one month only.
        let once = try await monthlyAccount("once", caps: { $0 < feb1 ? 1_000 : 1_100 }, until: until,
                                            reaches: { $0 >= feb1 })
        found = try await check(once, asOf: until)
        XCTAssertNotEqual(found.conclusion.rule, 2)
        XCTAssertNotEqual(found.conclusion.rule, 9)
    }

    // MARK: 3

    func testRule03() async throws {
        try await history(to: end)
        try await weeklyRunOut(before: deadline(week: 0))
        try await weeklyRunOut(before: deadline(week: 2))
        var found = try await check()
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))

        // One run-out and one rescued week: two weeks, one real run-out.
        let rescued = AccountKey(rawValue: "codex:synthetic-rule3-rescued")
        let d = deadline(week: 2)
        let at = d - 3 * day + 2 * hour
        try await history(to: end, account: rescued, weekly: { t in t > at && t < d ? 5 : 10 })
        try await write(codex(five: L(5, at + 5 * hour), weekly: L(92, d), account: rescued,
                              saved: SavedResets(count: 3, complete: true), at: at), at: at)
        try await write(codex(five: L(5, at + 5 * hour), weekly: L(0, d), account: rescued,
                              saved: SavedResets(count: 2, complete: true), at: at + 2 * minute),
                        at: at + 2 * minute)
        try await weeklyRunOut(before: deadline(week: 0), account: rescued)
        found = try await check(rescued)
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 1))

        // Just missing: one run-out. A weekly run-out that closed access is named by rule 16.
        let other = AccountKey(rawValue: "codex:synthetic-rule3")
        try await history(to: end, account: other)
        try await weeklyRunOut(before: deadline(week: 1), account: other)
        found = try await check(other)
        XCTAssertEqual(found.conclusion, .noPattern(seen: [.stops(1), .weeklyRunOutWeeks(1)]))
    }

    // MARK: 4

    func testRule04() async throws {
        try await history(to: end)
        for d in [50.0, 53, 56] { try await fiveHourStop(at: d * day + 9 * hour, minutes: 30) }
        var found = try await check()
        XCTAssertEqual(found.conclusion, .fiveHourKeepsRunningOut(days: 3))
        XCTAssertEqual(found.evidence.otherLimitsHadRoom, true)
        XCTAssertEqual(found.evidence.held, .held)

        // No reading in the 13 hours before each weekly deadline: rule 4 still, but the weeks are
        // not watched, so the allowance is not said to have held.
        let sparse = AccountKey(rawValue: "codex:synthetic-rule4-sparse")
        let deadlines = (0..<4).map { deadline(week: $0) }
        try await history(to: end, account: sparse,
                          skip: { t in deadlines.contains { t >= $0 - 13 * self.hour && t < $0 } })
        for d in [50.0, 53, 56] { try await fiveHourStop(at: d * day + 9 * hour, minutes: 30, account: sparse) }
        found = try await check(sparse)
        XCTAssertEqual(found.conclusion, .fiveHourKeepsRunningOut(days: 3))
        XCTAssertNil(found.evidence.held)

        // Just missing: three closings on two days.
        let other = AccountKey(rawValue: "codex:synthetic-rule4")
        try await history(to: end, account: other)
        for at in [50 * day + 9 * hour, 50 * day + 13 * hour, 53 * day + 9 * hour] {
            try await fiveHourStop(at: at, minutes: 30, account: other)
        }
        found = try await check(other)
        XCTAssertEqual(found.evidence.fiveHourDays, 2)
        XCTAssertEqual(found.conclusion, .noPattern(seen: [.stops(3), .fiveHourDays(2)]))
    }

    // MARK: 5 and 12

    private func modelHistory(_ account: AccountKey? = nil, fullBefore: [TimeInterval],
                              second: Bool = false, secondFull: Bool = false,
                              secondMissingAtRunOut: Bool = false) async throws {
        try await history(to: end, account: account, models: { t in
            let reset = self.weeklyReset(t)
            var models = [M(key: "m1", used: 10, reset: reset)]
            if second { models.append(M(key: "m2", used: 10, reset: reset)) }
            return models
        })
        for deadline in fullBefore {
            let at = deadline - hour
            var models = [M(key: "m1", used: 100, reset: deadline)]
            if second, !secondMissingAtRunOut {
                models.append(M(key: "m2", used: secondFull ? 100 : 10, reset: deadline))
            }
            try await write(codex(five: L(5, at + 5 * hour), weekly: L(10, deadline), models: models,
                                  account: account, at: at), at: at)
        }
    }

    func testRule05() async throws {
        try await modelHistory(fullBefore: [deadline(week: 0), deadline(week: 1)])
        var found = try await check()
        XCTAssertEqual(found.conclusion, .modelKeepsRunningOut(model: "m1", weeks: 2))
        XCTAssertEqual(found.evidence.otherLimitsHadRoom, true)

        // Just missing: one week is rule 12.
        let once = AccountKey(rawValue: "codex:synthetic-rule5-once")
        try await modelHistory(once, fullBefore: [deadline(week: 1)])
        found = try await check(once)
        XCTAssertEqual(found.conclusion, .modelReachedOnce(model: "m1", times: 1))
    }

    func testRule05WithTwoFullModelsAndWithOneMissing() async throws {
        let both = AccountKey(rawValue: "codex:synthetic-two-full")
        try await modelHistory(both, fullBefore: [deadline(week: 0), deadline(week: 1)], second: true,
                               secondFull: true)
        var found = try await check(both)
        XCTAssertEqual(found.conclusion, .modelKeepsRunningOut(model: "m1", weeks: 2))
        XCTAssertEqual(found.evidence.otherLimitsHadRoom, false, "a second full model is no room")

        let missing = AccountKey(rawValue: "codex:synthetic-one-missing")
        try await modelHistory(missing, fullBefore: [deadline(week: 0), deadline(week: 1)],
                               second: true, secondMissingAtRunOut: true)
        found = try await check(missing)
        XCTAssertEqual(found.evidence.otherLimitsHadRoom, false, "a missing reading is not room")
    }

    func testRule12() async throws {
        try await modelHistory(fullBefore: [deadline(week: 2)])
        var found = try await check()
        XCTAssertEqual(found.conclusion, .modelReachedOnce(model: "m1", times: 1))

        // Just missing: two models, each out in one week; neither is named alone.
        let two = AccountKey(rawValue: "codex:synthetic-rule12-two")
        try await history(to: end, account: two, models: { t in
            [M(key: "m1", used: 10, reset: self.weeklyReset(t)),
             M(key: "m2", used: 10, reset: self.weeklyReset(t))]
        })
        for (key, d) in [("m1", deadline(week: 1)), ("m2", deadline(week: 2))] {
            let at = d - hour
            let models = [M(key: "m1", used: key == "m1" ? 100 : 10, reset: d),
                          M(key: "m2", used: key == "m2" ? 100 : 10, reset: d)]
            try await write(codex(five: L(5, at + 5 * hour), weekly: L(10, d), models: models,
                                  account: two, at: at), at: at)
        }
        found = try await check(two)
        XCTAssertEqual(found.conclusion, .noPattern(seen: [.modelRunOuts(model: "m1", weeks: 1),
                                                           .modelRunOuts(model: "m2", weeks: 1)]))

        // Just missing: a stop as well.
        let other = AccountKey(rawValue: "codex:synthetic-rule12")
        try await modelHistory(other, fullBefore: [deadline(week: 2)])
        try await fiveHourStop(at: 50 * day + 9 * hour, minutes: 30, account: other)
        found = try await check(other)
        XCTAssertNotEqual(found.conclusion.rule, 12)
    }

    // MARK: 6

    func testRule06() async throws {
        try await history(to: end)
        let start = end + hour
        var t = start
        while t <= start + 30 * minute {
            try await write(codex(five: L(100, start + 32 * minute), weekly: L(100, 66 * day),
                                  models: [M(key: "m1", used: 100, reset: 66 * day)], at: t), at: t)
            t += 5 * minute
        }
        var found = try await check(asOf: start + 35 * minute)
        XCTAssertEqual(found.conclusion, .blocking)
        // The 5-hour reset passed after the last reading: only the weekly holds it; a model never
        // does.
        XCTAssertEqual(found.block?.holding, [PlanCheckLimit(slot: "secondary", seconds: 604_800)])
        XCTAssertEqual(found.block?.returnsAt, time(66 * day))
        XCTAssertEqual(found.block?.closedProvenUntil, time(start + 30 * minute + 10 * minute))

        // Just missing: the 5-hour limit holds it, and its reset is two hours away.
        let other = AccountKey(rawValue: "codex:synthetic-rule6")
        try await history(to: end, account: other)
        t = start
        while t <= start + 30 * minute {
            try await write(codex(five: L(100, start + 2 * hour), weekly: L(20, 66 * day),
                                  account: other, at: t), at: t)
            t += 5 * minute
        }
        found = try await check(other, asOf: start + 30 * minute)
        XCTAssertNotEqual(found.conclusion, .blocking)
        XCTAssertEqual(found.block?.returnsAt, time(start + 2 * hour))
        XCTAssertEqual(found.block?.closedProvenUntil, time(start + 40 * minute))

        // A reset two minutes after the last reading ends the proof 60 s after it, before the
        // 10 minutes run out.
        let soon = AccountKey(rawValue: "codex:synthetic-rule6-soon")
        try await history(to: end, account: soon)
        t = start
        while t <= start + 30 * minute {
            try await write(codex(five: L(100, start + 32 * minute), weekly: L(20, 66 * day),
                                  account: soon, at: t), at: t)
            t += 5 * minute
        }
        found = try await check(soon, asOf: start + 31 * minute)
        XCTAssertEqual(found.block?.closedProvenUntil, time(start + 33 * minute))
    }

    /// The holding set changes at its earliest reset: the 5-hour limit's, three minutes after the
    /// last reading, is when to look again, not the weekly's days away.
    func testRule06LooksAgainWhenTheFirstHoldingLimitResets() async throws {
        try await history(to: end)
        let start = end + hour
        var t = start
        while t <= start + 30 * minute {
            try await write(codex(five: L(100, start + 33 * minute), weekly: L(100, 66 * day), at: t), at: t)
            t += 5 * minute
        }
        let found = try await check(asOf: start + 31 * minute)
        XCTAssertEqual(found.block?.holding.count, 2)
        XCTAssertEqual(found.block?.returnsAt, time(66 * day))
        XCTAssertEqual(found.recheckAt, date(start + 33 * minute + 61))
    }

    // MARK: 7

    func testRule07() async throws {
        try await history(to: end)
        var found = try await check(answer: .often)
        XCTAssertEqual(found.conclusion, .tightForYou)
        found = try await check(answer: .aFewTimes)
        XCTAssertEqual(found.conclusion, .tightForYou)
        found = try await check(answer: .notSure)
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
    }

    // MARK: 8

    func testRule08() async throws {
        try await history(to: 10 * day)
        var found = try await check(asOf: 10 * day)
        XCTAssertEqual(found.conclusion, .tooEarly(tooFewReadings: false))

        // Nine weeks of readings 13 hours apart: running long enough, watched never.
        let sparse = AccountKey(rawValue: "codex:synthetic-sparse")
        try await history(to: end, every: 13 * hour, account: sparse)
        found = try await check(sparse)
        XCTAssertEqual(found.conclusion, .tooEarly(tooFewReadings: true))

        // Two watched windows, from day 45 and day 52: not rule 8. One: rule 8.
        let two = AccountKey(rawValue: "codex:synthetic-two-weeks")
        try await history(from: 45 * day, to: end, account: two)
        found = try await check(two)
        XCTAssertEqual(found.evidence.watchedWeeks.count, 2)
        XCTAssertNotEqual(found.conclusion.rule, 8)
        let one = AccountKey(rawValue: "codex:synthetic-one-week")
        try await history(from: 50 * day, to: end, account: one)
        found = try await check(one)
        XCTAssertEqual(found.conclusion, .tooEarly(tooFewReadings: false))
    }

    // MARK: 10 and 15

    func testRule10() async throws {
        try await history(to: end)
        try await fiveHourStop(at: 50 * day + 9 * hour, minutes: 120)
        var found = try await check()
        XCTAssertEqual(found.conclusion, .oneLongInterruption(seconds: 121 * 60))

        // Just missing: 59 minutes is rule 15.
        let other = AccountKey(rawValue: "codex:synthetic-rule10")
        try await history(to: end, account: other)
        try await fiveHourStop(at: 50 * day + 9 * hour, minutes: 58, account: other)
        found = try await check(other)
        XCTAssertEqual(found.conclusion, .fits)
    }

    func testRule15() async throws {
        try await history(to: end)
        try await fiveHourStop(at: 50 * day + 9 * hour, minutes: 30)
        var found = try await check()
        XCTAssertEqual(found.conclusion, .fits)

        // Just missing: an hour.
        let other = AccountKey(rawValue: "codex:synthetic-rule15")
        try await history(to: end, account: other)
        try await fiveHourStop(at: 50 * day + 9 * hour, minutes: 59, account: other)
        found = try await check(other)
        XCTAssertEqual(found.conclusion, .oneLongInterruption(seconds: 3_600))
    }

    // MARK: 11

    func testRule11() async throws {
        try await history(to: end)
        var found = try await check()
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
        found = try await check(answer: .once)
        XCTAssertEqual(found.conclusion, .roomToSpare(.hadRoomButOnce))
        found = try await check(payer: .company)
        XCTAssertEqual(found.conclusion, .roomToSpare(.companySeat))

        let go = AccountKey(rawValue: "codex:synthetic-go")
        try await history(to: end, plan: "go", account: go)
        found = try await check(go)
        XCTAssertEqual(found.conclusion, .roomToSpare(.fits), "Go has no smaller plan")

        // Just missing: the 5-hour limit at 30 %, its highest reading.
        let fiveBusy = AccountKey(rawValue: "codex:synthetic-five-30")
        try await history(to: end, account: fiveBusy, five: { _ in 30 })
        found = try await check(fiveBusy)
        XCTAssertEqual(found.conclusion, .fits)

        // Just missing: the weekly at 25 %.
        let busy = AccountKey(rawValue: "codex:synthetic-25")
        try await history(to: end, account: busy, weekly: { _ in 25 })
        found = try await check(busy)
        XCTAssertEqual(found.conclusion, .fits)
        let under = AccountKey(rawValue: "codex:synthetic-24")
        try await history(to: end, account: under, weekly: { _ in 24.9 })
        found = try await check(under)
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
    }

    // MARK: 13 and often tight

    /// The weekly at 95 % for the last three days before each of `deadlines`, from the first
    /// reading after the week's start, so each tight week is the week of its deadline.
    private func tightHistory(_ account: AccountKey? = nil, deadlines: [TimeInterval]) async throws {
        try await history(to: end, account: account, weekly: { t in
            deadlines.contains { t > $0 - 3 * self.day && t < $0 } ? 95 : 10
        })
    }

    func testRule13() async throws {
        try await tightHistory(deadlines: [deadline(week: 1)])
        var found = try await check()
        XCTAssertEqual(found.conclusion, .fitsButTight(weeks: 1))

        // Just missing: another week only possibly tight. Deadlines 30 minutes past the whole
        // day let one run, inside one hour, go from 80 % with over a day to go to 95 % with less.
        let other = AccountKey(rawValue: "codex:synthetic-rule13")
        let shift = 30 * minute
        let tightDeadline = deadline(week: 1) + shift
        let possibleDeadline = deadline(week: 2) + shift
        let crossing = possibleDeadline - day
        try await history(to: end, shift: shift, account: other,
                          skip: { t in t >= crossing - 2 * self.hour && t < crossing + self.hour },
                          weekly: { t in
                              let d = self.weeklyReset(t, shift: shift)
                              if d == tightDeadline, t >= d - 3 * self.day { return 95 }
                              if d == possibleDeadline, t >= crossing { return 95 }
                              return 10
                          })
        try await poll(from: crossing - 20 * minute, to: crossing + 20 * minute, every: 5 * minute) { t in
            let used = 80 + 15 * (t - (crossing - 20 * self.minute)) / (40 * self.minute)
            return self.codex(five: L(5, crossing + 5 * self.hour), weekly: L(used, possibleDeadline),
                              account: other, at: t)
        }
        found = try await check(other)
        let weekly = found.evidence.weeks.limits.first { $0.id.isWeekly }!
        // Each window ends at its own deadline.
        let tight = try XCTUnwrap(weekly.weeks.first { $0.week.end == time(tightDeadline) })
        let possible = try XCTUnwrap(weekly.weeks.first { $0.week.end == time(possibleDeadline) })
        XCTAssertEqual(tight.mark, .tight)
        XCTAssertEqual(possible.mark, nil)
        XCTAssertTrue(possible.possiblyTight)
        XCTAssertFalse(possible.possiblyRescued)
        XCTAssertEqual(found.conclusion, .noPattern(seen: [.tightWeeks(1), .possibleMarks]))
    }

    func testOftenTight() async throws {
        try await tightHistory(deadlines: [deadline(week: 0), deadline(week: 1), deadline(week: 3)])
        var found = try await check()
        XCTAssertEqual(found.conclusion, .oftenTight(weeks: 3))

        let two = AccountKey(rawValue: "codex:synthetic-two-tight")
        try await tightHistory(two, deadlines: [deadline(week: 0), deadline(week: 1)])
        found = try await check(two)
        XCTAssertEqual(found.conclusion, .fitsButTight(weeks: 2))
    }

    // MARK: 14

    /// A saved reset used at `used` %, then `after` % until the old deadline.
    private func rescueHistory(_ account: AccountKey? = nil, used: Double, after: Double,
                               twice: Bool = false) async throws {
        let d = deadline(week: 1)
        let at = d - 3 * day + 2 * hour
        let at2 = at + day
        try await history(to: end, account: account, skip: { t in t > at && t < d },
                          weekly: { _ in 10 })
        func pair(_ t: TimeInterval, count: Int) async throws {
            try await write(codex(five: L(5, t + 5 * hour), weekly: L(used, d), account: account,
                                  saved: SavedResets(count: count, complete: true), at: t), at: t)
            try await write(codex(five: L(5, t + 5 * hour), weekly: L(0, d),
                                  account: account, saved: SavedResets(count: count - 1, complete: true),
                                  at: t + 2 * minute), at: t + 2 * minute)
        }
        try await pair(at, count: 3)
        var t = at + 4 * hour
        if twice {
            try await write(codex(five: L(5, at2 - hour + 5 * hour), weekly: L(used, d),
                                  account: account, at: at2 - hour), at: at2 - hour)
            try await pair(at2, count: 2)
            t = at2 + 4 * hour
        }
        while t < d {
            try await write(codex(five: L(5, t + 5 * hour), weekly: L(after, d), account: account,
                                  at: t), at: t)
            t += 4 * hour
        }
    }

    func testRule14() async throws {
        try await rescueHistory(used: 92, after: 5)
        var found = try await check()
        XCTAssertEqual(found.conclusion, .weeklyOnce(.nearlyRanOut))

        let below = AccountKey(rawValue: "codex:synthetic-below-90")
        try await rescueHistory(below, used: 60, after: 45)
        found = try await check(below)
        XCTAssertEqual(found.conclusion, .weeklyOnce(.savedResetExtraRoom))

        // Just missing: two in that week go to 16.
        let twice = AccountKey(rawValue: "codex:synthetic-twice")
        try await rescueHistory(twice, used: 92, after: 5, twice: true)
        found = try await check(twice)
        XCTAssertEqual(found.conclusion.rule, 16)
    }

    func testRule14RanOutOnCredits() async throws {
        let on = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 10, currency: "USD",
                            currencyExponent: 2)
        try await history(.claude, to: end, plan: "pro", extra: on)
        let d = deadline(week: 1) + 4 * hour
        var t = d - 30 * minute
        while t < d {
            try await write(claude(five: L(5, t + 5 * hour), weekly: L(100, d), credential: "pro",
                                   extra: on, at: t), at: t)
            t += 5 * minute
        }
        let found = try await check(tool: .claude)
        XCTAssertEqual(found.evidence.onCredits.count, 1)
        XCTAssertEqual(found.conclusion, .weeklyOnce(.ranOut))
    }

    // MARK: 16

    func testRule16() async throws {
        try await history(to: end)
        try await fiveHourStop(at: 50 * day + 9 * hour, minutes: 30)
        try await fiveHourStop(at: 53 * day + 9 * hour, minutes: 30)
        var found = try await check()
        XCTAssertEqual(found.conclusion, .noPattern(seen: [.stops(2), .fiveHourDays(2)]))

        // Just missing: one of them, and it fits.
        let other = AccountKey(rawValue: "codex:synthetic-rule16")
        try await history(to: end, account: other)
        try await fiveHourStop(at: 53 * day + 9 * hour, minutes: 30, account: other)
        found = try await check(other)
        XCTAssertEqual(found.conclusion, .fits)
    }
}
