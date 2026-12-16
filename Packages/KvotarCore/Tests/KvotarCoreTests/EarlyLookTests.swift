import XCTest
@testable import KvotarCore

/// The early look (docs/spec/stops-and-plan-check.md, "The first weeks, and thin records"): older
/// readings of the weekly limit, behind rule 8. Synthetic runs through the real writer; the older
/// evidence as the store hands it over.
///
/// The ground: Codex readings every 4 hours from day 50 to day 60, asked at day 60, so one week
/// is watched. The four weeks start at days 32, 39, 46 and 53, one second after the whole day;
/// weekly resets fall on days 31, 38, 45, 52 and 59.
final class EarlyLookTests: PlanCheckRuleTestCase {

    typealias R = EarlyLook.Older.Reading

    /// An older reading at `d` days, its weekly reset at `reset` days.
    func old(_ d: Double, _ used: Double = 100, reset: Double?, source: EarlyLook.Source = .kvotar,
             noAccount: Bool = false) -> R {
        R(at: time(d * day), percent: used, reset: reset.map { time($0 * day) }, source: source,
          noAccount: noAccount)
    }

    func look(_ readings: [R], words: [(Double, String)] = [], planNow: String? = "plus",
              tool: Tool = .codex, account: AccountKey? = nil, asOf: TimeInterval? = nil,
              answer: WorkAnswer? = nil, payer: PlanTable.Payer? = nil) async throws -> PlanCheckResult {
        try await flush()
        held = []
        let key = account ?? (tool == .claude ? claudeKey : codexKey)
        let at = time(asOf ?? 60 * day)
        var state = PlanCheckState()
        state.answer = answer.map { .init($0, at: at) }
        state.payer = payer.map { .init($0, at: at) }
        let older = EarlyLook.Older(readings: readings,
                                    words: words.map { .init(at: time($0.0 * day), word: $0.1) },
                                    planNow: planNow)
        return PlanCheck.evaluate(.init(
            tool: tool, account: key, runs: try await runs(tool, key), table: table,
            asOf: date(asOf ?? 60 * day), calendar: utcCalendar, state: state, older: older))
    }

    func ground() async throws { try await history(from: 50 * day, to: 60 * day) }

    // MARK: The pattern

    func testThePattern() async throws {
        try await ground()
        var found = try await look([old(34, reset: 38), old(41, reset: 45)])
        XCTAssertEqual(found.conclusion, .tooEarly(tooFewReadings: false))
        let weeks = try XCTUnwrap(found.earlyLook).weeks
        XCTAssertEqual(weeks.map(\.at), [time(41 * day), time(34 * day)], "newest first")
        XCTAssertTrue(weeks.allSatisfy { $0.isOlderOnly && $0.sources == [.kvotar] })
        XCTAssertEqual(found.action, .none(nil))

        found = try await look([old(34, reset: 38), old(41, 99.9, reset: 45)])
        XCTAssertNil(found.earlyLook)
    }

    /// An early look gives no popover line, whatever its count, and whoever pays.
    func testAnEarlyLookHasNoPopoverLine() async throws {
        try await ground()
        let weeks = [old(34, reset: 38), old(41, reset: 45), old(48, reset: 52)]
        for count in [2, 3] {
            for payer in [PlanTable.Payer.developer, .company] {
                let found = try await look(Array(weeks.prefix(count)), payer: payer)
                XCTAssertEqual(found.earlyLook?.weeks.count, count)
                XCTAssertFalse(PlanCheckLine.visible(found, now: date(60 * day)), "\(count) \(payer)")
            }
        }
    }

    func testHowRecent() async throws {
        try await ground()
        var found = try await look([old(32, reset: 38).moved(by: 1), old(41, reset: 45)])
        XCTAssertEqual(found.earlyLook?.weeks.count, 2, "just inside the fourth week")
        found = try await look([old(32, reset: 38), old(41, reset: 45)])
        XCTAssertNil(found.earlyLook, "one second earlier")
    }

    /// An old and a new run-out in one week count once; with another week, two.
    func testOneWeekTwoSources() async throws {
        try await ground()
        // A new run-out in the next window, still in the week of the old one.
        var t = 52.5 * day
        while t < 52.5 * day + 30 * minute {
            try await write(codex(five: L(5, t + 5 * hour), weekly: L(100, 59 * day), at: t), at: t)
            t += 5 * minute
        }
        var found = try await look([old(47, reset: 52), old(41, reset: 45)])
        let weeks = try XCTUnwrap(found.earlyLook).weeks
        XCTAssertEqual(weeks.count, 2)
        XCTAssertEqual(weeks[0].at, time(47 * day))
        XCTAssertTrue(weeks[0].newReading)
        XCTAssertEqual(weeks[0].sources, [.kvotar])
        XCTAssertTrue(weeks[1].isOlderOnly)

        found = try await look([old(47, reset: 52)])
        XCTAssertNil(found.earlyLook, "without the other week")
    }

    /// One full meter across the edge of two Codex weeks is one run-out; two windows are two.
    func testOneFullMeterAcrossAWeeksEdge() async throws {
        try await ground()
        var found = try await look([old(37.9, reset: 38), old(39.2, reset: 45)])
        XCTAssertEqual(found.earlyLook?.weeks.count, 2)
        found = try await look([old(38.9, reset: 45), old(39.2, reset: 45)])
        XCTAssertNil(found.earlyLook)
    }

    func testFullSinceBeforeTheFourWeeks() async throws {
        try await ground()
        var found = try await look([old(30, reset: nil), old(34, 3, reset: nil), old(35, reset: nil),
                                    old(40, 3, reset: nil), old(41, reset: nil)])
        XCTAssertEqual(found.earlyLook?.weeks.map(\.at), [time(41 * day), time(35 * day)])
        found = try await look([old(30, reset: nil), old(35, reset: nil), old(41, reset: nil)])
        XCTAssertNil(found.earlyLook, "still full since day 30")
        // A reading more than 42 days old is not read: the meter's run-out on day 34 is new.
        found = try await look([old(17.9, reset: nil), old(34, reset: nil), old(37, 3, reset: nil),
                                old(41, reset: nil)])
        XCTAssertEqual(found.earlyLook?.weeks.map(\.at), [time(41 * day), time(34 * day)])
    }

    /// A log that repeats an old figure: two resets a week apart are two run-outs; 100, 80, 100
    /// with one reset across an edge is one.
    func testARepeatedOldLogFigure() async throws {
        try await ground()
        var found = try await look([old(37, reset: 38), old(44, reset: 45)])
        XCTAssertEqual(found.earlyLook?.weeks.count, 2)
        found = try await look([old(38.5, reset: 45), old(38.8, 80, reset: 45), old(39.5, reset: 45)])
        XCTAssertNil(found.earlyLook)
    }

    func testAnExpiredReading() async throws {
        try await ground()
        var found = try await look([old(34, reset: 38), old(41, reset: 45)])
        XCTAssertEqual(found.earlyLook?.weeks.count, 2)
        found = try await look([old(38, reset: 38).moved(by: 90), old(41, reset: 45)])
        XCTAssertNil(found.earlyLook, "read 90 seconds after its weekly reset")
    }

    func testNoResetTime() async throws {
        try await ground()
        var found = try await look([old(34, reset: nil), old(37, 3, reset: nil), old(41, reset: nil)])
        XCTAssertEqual(found.earlyLook?.weeks.count, 2)
        found = try await look([old(34, reset: nil), old(41, reset: nil)])
        XCTAssertNil(found.earlyLook, "no reading between")
    }

    /// New readings alone never give an early look: the helper itself, asked where the rules
    /// would have answered with rule 3.
    func testNewReadingsAlone() async throws {
        try await ground()
        try await weeklyRunOut(before: 52 * day)
        try await weeklyRunOut(before: 59 * day)
        try await flush()
        held = []
        let runs = try await runs(.codex)
        let record = PlanOnRecord.read(runs: runs, tool: .codex, table: table, asOf: date(60 * day))
        let weeks = LimitWeeks.read(runs: runs, record: record, table: table, tool: .codex,
                                    asOf: date(60 * day))
        func read(_ readings: [R]) -> EarlyLook.Result? {
            EarlyLook.read(account: codexKey, tool: .codex, runs: runs, record: record, weeks: weeks,
                           older: .init(readings: readings, planNow: "plus"), table: table,
                           asOf: date(60 * day))
        }
        XCTAssertNil(read([old(30, 20, reset: 31)]))
        // An older week of its own makes three.
        XCTAssertEqual(read([old(41, reset: 45)])?.weeks.count, 3)
    }

    // MARK: The open Claude week

    /// Updated during an open Claude week: an older reading that shows it ran out takes a place.
    func testAnOpenWeekFullByAnOlderReading() async throws {
        try await history(.claude, from: 60 * day, to: 62 * day, plan: "pro")
        let found = try await look([old(59.5, reset: 66), old(50, reset: 52)], planNow: "pro",
                                   tool: .claude, asOf: 62 * day)
        let look = try XCTUnwrap(found.earlyLook)
        XCTAssertEqual(look.weeks.map(\.week.isOpen), [true, false])
    }

    /// An older run-out in the fourth closed week and a new one in the latest, with sparse
    /// readings: at 89 % the open week takes no place, so the two make an early look; at 92 % it
    /// is marked and takes a place, the fourth week falls out, and nothing comes of it.
    func testAMarkedOpenWeekTakesAPlace() async throws {
        let open = 59 * day
        for (n, (openUsed, expected)) in [(89.0, 2), (92.0, 0)].enumerated() {
            let key = AccountKey(rawValue: "claude:synthetic-open-\(n)")
            try await history(.claude, from: 35 * day, to: 62 * day, every: 13 * hour, plan: "pro",
                              account: key, weekly: { $0 >= open ? openUsed : 10 })
            var t = open - 30 * minute
            while t < open {
                try await write(claude(five: L(5, t + 5 * hour), weekly: L(100, open), account: key, at: t), at: t)
                t += 5 * minute
            }
            let found = try await look([old(34, reset: 38)], planNow: "pro", tool: .claude, account: key,
                                       asOf: 62 * day)
            XCTAssertEqual(found.conclusion.rule, 8, "\(openUsed)")
            XCTAssertEqual(found.earlyLook?.weeks.count ?? 0, expected, "\(openUsed)")
            if expected > 0 {
                XCTAssertEqual(found.earlyLook?.weeks.map(\.isOlderOnly), [false, true])
            }
        }
    }

    // MARK: Whose plan

    /// A keyed import showing Plus 23 days ago, two weeks full 17 and 9 days ago with no plan
    /// word, and the first Pro reading today: the person may have upgraded yesterday.
    func testAnUpgradeWhileClosed() async throws {
        try await history(from: 59.5 * day, to: 60 * day, plan: "pro")
        let full = [old(43, reset: 45), old(51, reset: 52)]
        var found = try await look(full, words: [(37, "plus")], planNow: "pro")
        XCTAssertNil(found.earlyLook)
        found = try await look(full, words: [(37, "plus"), (42, "pro")], planNow: "pro")
        XCTAssertNil(found.earlyLook, "no boundary is worked out")
        found = try await look(full, words: [(42, "pro")], planNow: "pro")
        XCTAssertEqual(found.earlyLook?.weeks.count, 2, "Pro throughout")
        found = try await look(full, words: [(42, "PRO")], planNow: "pro")
        XCTAssertEqual(found.earlyLook?.weeks.count, 2, "another spelling of the same row")
        found = try await look(full, words: [(15, "plus")], planNow: "pro")
        XCTAssertEqual(found.earlyLook?.weeks.count, 2, "a word older than 42 days")
    }

    func testTradedNames() async throws {
        try await ground()
        let found = try await look([old(34, reset: 38), old(41, reset: 45)],
                                   words: [(33, "plus"), (36, "pro"), (40, "plus")])
        XCTAssertNil(found.earlyLook)
    }

    /// A settled change in the runs cuts off everything before it.
    func testASettledChangeCutsOff() async throws {
        try await history(from: 50 * day, to: 60 * day,
                          five: { $0 < 52 * day ? 5 : nil })
        let found = try await look([old(34, reset: 38), old(41, reset: 45)])
        XCTAssertFalse(found.plan.settled.isEmpty)
        XCTAssertNil(found.earlyLook)
    }

    // MARK: A clean current reading

    func testACleanCurrentReading() async throws {
        let full = [old(34, reset: 38), old(41, reset: 45)]
        var found = try await look(full)
        XCTAssertNil(found.earlyLook, "no run")

        try await ground()
        found = try await look(full)
        XCTAssertNotNil(found.earlyLook)
        found = try await look(full, planNow: nil)
        XCTAssertNil(found.earlyLook, "no plan word")

        let unidentified = AccountKey.unidentified
        try await history(from: 50 * day, to: 60 * day, account: unidentified)
        found = try await look(full, account: unidentified)
        XCTAssertNil(found.earlyLook, "account not identified")
    }

    func testADisputedLatestHour() async throws {
        try await ground()
        let other = PlanReading(source: .codexRateLimits, readAt: base + 60 * day + hour, word: "pro")
        try await write(codex(five: L(5, 61 * day), weekly: L(10, 66 * day), otherPlans: [other],
                              at: 60 * day + hour), at: 60 * day + hour)
        let found = try await look([old(34, reset: 38), old(41, reset: 45)], asOf: 60 * day + hour)
        XCTAssertEqual(found.conclusion.rule, 8)
        XCTAssertNil(found.earlyLook)
    }

    func testAMonthlyOnlyLatestReading() async throws {
        try await ground()
        let limit = MonthlyLimit(limitAmount: 1_000, usedAmount: 10, remainingPercent: 99,
                                 resetsAt: base + 70 * day)
        try await write(codex(monthly: limit, at: 60 * day + hour), at: 60 * day + hour)
        let found = try await look([old(34, reset: 38), old(41, reset: 45)], asOf: 60 * day + hour)
        XCTAssertNil(found.earlyLook)
    }

    func testAnOpenChange() async throws {
        try await ground()
        try await write(codex(five: L(5, 61 * day), weekly: L(10, 66 * day), plan: "prolite",
                              at: 60 * day + hour), at: 60 * day + hour)
        let found = try await look([old(34, reset: 38), old(41, reset: 45)], asOf: 60 * day + hour)
        XCTAssertNotNil(found.plan.pending)
        XCTAssertNil(found.earlyLook)
    }

    // MARK: Rules first, and the end

    /// Rule 8 with a block ending within a day: the early look still shows.
    func testABlockEndingWithinADay() async throws {
        try await ground()
        var t = 60 * day + 5 * minute
        while t <= 60 * day + 30 * minute {
            try await write(codex(five: L(20, 61 * day), weekly: L(100, 60 * day + 12 * hour), at: t), at: t)
            t += 5 * minute
        }
        let found = try await look([old(41, reset: 45)], asOf: 60 * day + 30 * minute)
        XCTAssertNotNil(found.block)
        XCTAssertEqual(found.conclusion.rule, 8)
        XCTAssertEqual(found.earlyLook?.weeks.count, 2)
        XCTAssertEqual(found.action, .none(nil))
    }

    /// Rules 1 to 7 come first: blocked with the reset days away, and a tight answer.
    func testRulesOneToSevenComeFirst() async throws {
        try await ground()
        var found = try await look([old(34, reset: 38), old(41, reset: 45)], answer: .often)
        XCTAssertEqual(found.conclusion, .tightForYou)
        XCTAssertNil(found.earlyLook)

        var t = 60 * day + 5 * minute
        while t <= 60 * day + 30 * minute {
            try await write(codex(five: L(20, 61 * day), weekly: L(100, 66 * day), at: t), at: t)
            t += 5 * minute
        }
        found = try await look([old(34, reset: 38), old(41, reset: 45)], asOf: 60 * day + 30 * minute)
        XCTAssertEqual(found.conclusion, .blocking)
        XCTAssertNil(found.earlyLook)
    }

    /// No action under an early look, whoever pays and whatever was answered.
    func testNoActionUnderAnEarlyLook() async throws {
        try await ground()
        for payer in [nil, PlanTable.Payer.developer, .company] {
            for answer in [nil, WorkAnswer.never, .once, .notSure] {
                let found = try await look([old(34, reset: 38), old(41, reset: 45)], answer: answer,
                                           payer: payer)
                XCTAssertNotNil(found.earlyLook)
                XCTAssertEqual(found.action, .none(nil))
            }
        }
    }

    /// One watched week: the early look. Two: the normal answer.
    func testTheEnd() async throws {
        try await history(from: 43 * day, to: 60 * day)
        let found = try await look([old(34, reset: 38), old(41, reset: 45)].filter { $0.at < time(43 * day) })
        XCTAssertNotEqual(found.conclusion.rule, 8)
        XCTAssertNil(found.earlyLook)
    }
}

private extension EarlyLook.Older.Reading {
    func moved(by seconds: Int) -> Self {
        .init(at: at + seconds, percent: percent, reset: reset, source: source, noAccount: noAccount)
    }
}
