import XCTest
@testable import KvotarCore

/// Points, weeks, marks, sums, early and saved resets, and coverage
/// (docs/spec/stops-and-plan-check.md, "What is counted", "What counts as watched", "Resets before
/// the deadline"). Every history goes through the real run writer.
final class LimitWeeksTests: PlanCheckTestCase {

    private let weekly = PlanCheckLimit(slot: "secondary", seconds: 604_800)
    private let fiveHour = PlanCheckLimit(slot: "primary", seconds: 18_000)
    private let minute: TimeInterval = 60

    /// `windows`: read Codex's own windows, as the plan check does, for a test of how a window's
    /// early end is classified.
    private func read(_ tool: Tool = .codex, _ account: AccountKey? = nil,
                      asOf: TimeInterval, windows: Bool = false) async throws -> (PlanOnRecord, LimitWeeks) {
        let r = try await runs(tool, account)
        let record = PlanOnRecord.read(runs: r, tool: tool, table: table, asOf: date(asOf))
        // The mechanics on 7-day weeks counted back from the time of asking; which weeks Codex
        // reads is CodexWindowWeeksTests' subject.
        let now = Int(date(asOf).timeIntervalSince1970)
        return (record, LimitWeeks.read(runs: r, record: record, table: table, tool: tool,
                                        asOf: date(asOf),
                                        givenWeeks: tool == .codex && !windows ? rolling(now) : nil))
    }

    /// Seven-day weeks back from `now`, the newest ending one second after it.
    private func rolling(_ now: Int) -> [LimitWeeks.Week] {
        let w = PlanCheckRules.weekSeconds
        return (0..<LimitWeeks.weeksRead).map { k in
            LimitWeeks.Week(start: now + 1 - w * (k + 1), end: now + 1 - w * k, isOpen: false)
        }
    }

    private func key(_ name: String) -> AccountKey { AccountKey(rawValue: "codex:synthetic-\(name)") }

    // MARK: Bounds

    /// The four histories from the review: a middle reading the runs keep no trace of changes
    /// nothing. 90 % with over a day to go in the middle is not proven, only possible.
    func testBothHistoriesComeOutTheSame() async throws {
        let reset = day + 30 * minute
        for (name, middle) in [("a", 90.0), ("b", 89.0)] {
            for (at, used) in [(24.0, 89.0), (28.0, middle), (32.0, 91.0)] {
                try await write(codex(weekly: L(used, reset), account: key(name), at: at * minute),
                                at: at * minute)
                try await write(codex(weekly: L(10, 6 * day),
                                      models: [M(key: "m", used: used, reset: reset)],
                                      account: key("model-" + name), at: at * minute),
                                at: at * minute)
            }
        }
        for prefix in ["", "model-"] {
            let id = prefix.isEmpty ? weekly : PlanCheckLimit(slot: "secondary", model: "m",
                                                              seconds: 604_800)
            let (_, a) = try await read(.codex, key(prefix + "a"), asOf: 2 * hour)
            let (_, b) = try await read(.codex, key(prefix + "b"), asOf: 2 * hour)
            XCTAssertEqual(a.limit(id)?.weeks, b.limit(id)?.weeks)
            let week = try XCTUnwrap(a.limit(id)?.weeks.first)
            XCTAssertNil(week.mark, "not proven tight")
            XCTAssertTrue(week.possiblyTight, "but possible")
            XCTAssertEqual(week.highestUsable, 91)
        }

        // Reset at 10:30: 10 % at 10:26, 24 % or 10 % at 10:29, 24 % at 10:34.
        for (name, middle) in [("c", 24.0), ("d", 10.0)] {
            for (at, used) in [(26.0, 10.0), (29.0, middle), (34.0, 24.0)] {
                try await write(codex(weekly: L(used, 30 * minute), account: key(name),
                                      at: at * minute), at: at * minute)
            }
        }
        let (_, c) = try await read(.codex, key("c"), asOf: 2 * hour)
        let (_, d) = try await read(.codex, key("d"), asOf: 2 * hour)
        XCTAssertEqual(c.limit(weekly)?.weeks, d.limit(weekly)?.weeks)
        let week = try XCTUnwrap(c.limit(weekly)?.weeks.first)
        XCTAssertEqual(week.highestUsable, 10, "counted as 10 % for got high")
        XCTAssertEqual(week.highPeak, 24, "and as 24 % for stayed low")
    }

    // MARK: Marks and sums

    func testTheFourMarksInOrder() async throws {
        let full = SavedResets(count: 3, complete: true)
        // Week 3: tight, then run out: run out is the first mark that fits.
        try await write(codex(weekly: L(50, 7 * day), at: day), at: day)
        try await write(codex(weekly: L(95, 7 * day), at: 2 * day), at: 2 * day)
        try await write(codex(weekly: L(100, 7 * day), at: 3 * day), at: 3 * day)
        // Week 2: a saved reset used at 60 %, then 45 % before the old deadline.
        try await write(codex(weekly: L(10, 14 * day), at: 7 * day + hour), at: 7 * day + hour)
        try await write(codex(weekly: L(60, 14 * day), saved: full, at: 8 * day), at: 8 * day)
        try await write(codex(weekly: L(0, 15 * day + 2 * minute),
                              saved: SavedResets(count: 2, complete: true),
                              at: 8 * day + 2 * minute), at: 8 * day + 2 * minute)
        try await write(codex(weekly: L(45, 15 * day + 2 * minute), at: 13 * day), at: 13 * day)
        // Week 1: 95 % with six days to go.
        try await write(codex(weekly: L(5, 22 * day), at: 15 * day + hour), at: 15 * day + hour)
        try await write(codex(weekly: L(95, 22 * day), at: 16 * day), at: 16 * day)
        // Week 0: nothing.
        try await write(codex(weekly: L(10, 29 * day), at: 23 * day), at: 23 * day)
        try await write(codex(weekly: L(20, 29 * day), at: 27 * day), at: 27 * day)

        let (_, found) = try await read(asOf: 28 * day)
        let weeks = try XCTUnwrap(found.limit(weekly)?.weeks)
        // Ruling 23c: the provider's count proves the saved reset was used, never pressure on its
        // own; week 2 is tight by its proven sum, 60 and 45 from zero.
        XCTAssertEqual(weeks.prefix(4).map(\.mark), [nil, .tight, .tight, .ranOut])
        XCTAssertEqual(weeks[3].hits, 1)
        XCTAssertNil(weeks[2].rescueUsedAt)
        XCTAssertEqual(found.earlyResets.map(\.savedReset), [.proven])
        XCTAssertEqual(found.earlyResets.first?.afterLow, 45)
    }

    func testSumsOverResetsEdgesAndCorrections() async throws {
        // A correction: 10, 50, 48, 55 in one window that began inside the week, so the 10 is
        // the week's too. The low sum waits until 50 is passed.
        let a = key("correction")
        for (n, used) in [10.0, 50, 48, 55].enumerated() {
            let at = 22 * day + TimeInterval(n) * day
            try await write(codex(weekly: L(used, 28 * day + hour), account: a, at: at), at: at)
        }
        var (_, found) = try await read(.codex, a, asOf: 28 * day)
        var week = try XCTUnwrap(found.limit(weekly)?.weeks.first)
        XCTAssertEqual(week.lowSum, 55)
        XCTAssertEqual(week.highSum, 57)

        // Over a reset: 30, 80, then a new window from 20 to 35.
        let b = key("reset")
        for (at, used, reset) in [(15 * day, 30.0, 16 * day), (15 * day + 12 * hour, 80, 16 * day),
                                  (16 * day + hour, 20, 23 * day), (17 * day, 35, 23 * day)] {
            try await write(codex(weekly: L(used, reset), account: b, at: at), at: at)
        }
        (_, found) = try await read(.codex, b, asOf: 21 * day)
        week = try XCTUnwrap(found.limit(weekly)?.weeks.first)
        XCTAssertEqual(week.lowSum, 85)
        XCTAssertEqual(week.highSum, 115)
        XCTAssertNil(week.mark, "the low sum proves nothing above 100")
        XCTAssertTrue(week.possiblyTight, "the high sum is above 100")

        // 0 → 14 % over the week's start, then a new window to 14 %: low 14, high 28, no room.
        let c = key("edge")
        let asOf = 28 * day + 30 * minute
        let edge = asOf - 7 * day
        try await write(codex(weekly: L(0, edge + hour), account: c, at: edge - 2 * minute),
                        at: edge - 2 * minute)
        try await write(codex(weekly: L(14, edge + hour), account: c, at: edge + 10 * minute),
                        at: edge + 10 * minute)
        try await write(codex(weekly: L(14, edge + hour + 7 * day), account: c, at: edge + 2 * hour),
                        at: edge + 2 * hour)
        (_, found) = try await read(.codex, c, asOf: asOf)
        week = try XCTUnwrap(found.limit(weekly)?.weeks.first)
        XCTAssertEqual(week.lowSum, 14)
        XCTAssertEqual(week.highSum, 28)
        XCTAssertFalse(week.isLow(below: PlanCheckRules.roomPercent))
    }

    /// A rise that crosses the far end of a week, between two runs, may lie wholly inside it: the
    /// high sum takes it; the low sum does not.
    func testARiseAcrossTheFarEndCountsInTheHighSum() async throws {
        let asOf = 28 * day + 30 * minute
        let edge = asOf - 7 * day
        let start = edge - 7 * day
        let firstReset = edge - 3 * hour
        let secondReset = firstReset + 7 * day
        // 0 → 14 % in the first window, then 0 % in a new one two hours before the edge, and
        // 14 % two hours after it; low readings every two hours in between.
        var readings: [(TimeInterval, Double, TimeInterval)] = [(start + hour, 0, firstReset),
                                                               (start + 3 * hour, 14, firstReset)]
        var at = start + 5 * hour
        while at < firstReset { readings.append((at, 14, firstReset)); at += 2 * hour }
        readings += [(edge - 2 * hour, 0, secondReset), (edge + 2 * hour, 14, secondReset)]
        for (at, used, reset) in readings {
            try await write(codex(weekly: L(used, reset), at: at), at: at)
        }
        let (_, found) = try await read(asOf: asOf)
        let week = try XCTUnwrap(found.limit(weekly)?.weeks[1])
        XCTAssertEqual(week.lowSum, 14)
        XCTAssertEqual(week.highSum, 28, "the second rise may all lie before the edge")
        XCTAssertEqual(week.highPeak, 14)
    }

    /// 100, 99, 99, 100 with one deadline, cut between the two 99s: one run-out. The flat step
    /// keeps the correction.
    func testACorrectionHeldFlatAcrossAnEdgeIsOneRunOut() async throws {
        let asOf = 28 * day + 30 * minute
        let edge = asOf - 7 * day
        let deadline = edge + 3 * day
        for (at, used) in [(edge - 3 * minute, 100.0), (edge - minute, 99), (edge + minute, 99),
                           (edge + 3 * minute, 100)] {
            try await write(codex(weekly: L(used, deadline), at: at), at: at)
        }
        let (_, found) = try await read(asOf: asOf)
        XCTAssertEqual(found.limit(weekly)?.runOuts, [time(edge - 3 * minute)])
        let weeks = try XCTUnwrap(found.limit(weekly)?.weeks)
        XCTAssertEqual(weeks.prefix(2).map(\.runOuts), [0, 1])

        // A rise below 100 % after the correction is a reading of its own: a second run-out.
        let a = key("rose")
        for (at, used) in [(edge - 3 * minute, 100.0), (edge - minute, 97), (edge + minute, 98),
                           (edge + 3 * minute, 100)] {
            try await write(codex(weekly: L(used, deadline), account: a, at: at), at: at)
        }
        let (_, rose) = try await read(.codex, a, asOf: asOf)
        XCTAssertEqual(rose.limit(weekly)?.runOuts.count, 2)
    }

    /// A window proven tight in one week is one event: its later runs at 90 % with over a day to
    /// go, in the next week, are no possible mark there.
    func testAWindowProvenTightIsNoPossibleMarkInTheNextWeek() async throws {
        let asOf = 28 * day + 30 * minute
        let edge = asOf - 7 * day
        let deadline = edge + 2 * day
        for at in [edge - day, edge + 2 * hour] {
            try await write(codex(weekly: L(95, deadline), at: at), at: at)
        }
        let (_, found) = try await read(asOf: asOf)
        let weeks = try XCTUnwrap(found.limit(weekly)?.weeks)
        XCTAssertEqual(weeks[1].mark, .tight)
        XCTAssertNil(weeks[0].mark)
        XCTAssertFalse(weeks[0].possiblyTight)
    }

    /// A poll exactly at a Claude reset reads the new window: the week that ended there was last
    /// read 16 hours before its end, not at it.
    /// A Claude week ends at its reset: what the first poll after it reads is the new window's
    /// use, not the old week's. 15 % an hour in, then 88 %, every week: 88, not 103.
    func testUseReadInTheNextWindowIsNotTheOldWeeks() async throws {
        for k in 0..<3 {
            let start = TimeInterval(7 * k) * day
            var at = start + hour
            while at < start + 7 * day {
                try await write(claude(weekly: L(at == start + hour ? 15 : 88, start + 7 * day), at: at), at: at)
                at += 4 * hour
            }
        }
        let (_, found) = try await read(.claude, asOf: 14 * day + 2 * hour)
        let week = try XCTUnwrap(found.limit(weekly)?.weeks.first { $0.week.end == time(14 * day) })
        XCTAssertEqual(week.highSum, 88)
        XCTAssertFalse(week.possiblyTight)
    }

    func testAPollAtTheResetBelongsToTheNewWeek() async throws {
        let reset = 10 * day
        var at = 3 * day
        while at <= reset - 16 * hour {
            try await write(claude(weekly: L(10, reset), at: at), at: at)
            at += 2 * hour
        }
        try await write(claude(weekly: L(0, reset + 7 * day), at: reset), at: reset)
        var (_, found) = try await read(.claude, asOf: reset + hour)
        let week = try XCTUnwrap(found.limit(weekly)?.weeks.first { !$0.week.isOpen })
        XCTAssertEqual(week.week.end, time(reset))
        XCTAssertEqual(week.gaps.last?.seconds, Int(16 * hour))
        XCTAssertFalse(week.isWatched)

        // The next week, read every 2 hours from the reset to its end, is watched: the 16 hours
        // count once, against the week that ended.
        at = reset + 2 * hour
        while at <= reset + 7 * day {
            let next = at < reset + 7 * day ? reset + 7 * day : reset + 14 * day
            try await write(claude(weekly: L(at < reset + 7 * day ? 10 : 0, next), at: at), at: at)
            at += 2 * hour
        }
        (_, found) = try await read(.claude, asOf: reset + 7 * day + hour)
        let weeks = try XCTUnwrap(found.limit(weekly)?.weeks.filter { !$0.week.isOpen })
        XCTAssertEqual(weeks[0].week.start, time(reset))
        XCTAssertTrue(weeks[0].isWatched)
        XCTAssertFalse(weeks[1].isWatched)
    }

    func testOneRunOutAcrossAnEdgeMarksOneWeek() async throws {
        // 100, 99, 100: the 99 is a correction, so the run-out is one event, in the week it began.
        try await write(codex(weekly: L(100, 25 * day), at: 20 * day), at: 20 * day)
        try await write(codex(weekly: L(99, 25 * day), at: 22 * day), at: 22 * day)
        try await write(codex(weekly: L(100, 25 * day), at: 23 * day), at: 23 * day)
        var (_, found) = try await read(asOf: 28 * day)
        var weeks = try XCTUnwrap(found.limit(weekly)?.weeks)
        XCTAssertEqual(weeks[1].mark, .ranOut)
        XCTAssertEqual(weeks[0].runOuts, 0)
        XCTAssertNil(weeks[0].mark)

        // Over an edge, with a slot move and no reset time: still one.
        let a = key("undated")
        try await write(codex(weekly: L(100, nil), account: a, at: 20 * day), at: 20 * day)
        try await write(codex(weekly: L(100, nil), weeklyInPrimary: true, account: a, at: 22 * day),
                        at: 22 * day)
        (_, found) = try await read(.codex, a, asOf: 28 * day)
        weeks = try XCTUnwrap(found.limit(weekly)?.weeks)
        XCTAssertEqual(weeks.prefix(2).map(\.runOuts), [0, 1])
        XCTAssertEqual(found.limit(weekly)?.runOuts, [time(20 * day)])
    }

    func testASmallFallIntoANewWindowIsAReset() async throws {
        try await write(codex(weekly: L(100, 2 * day), at: day), at: day)
        // 98 % in a new window: a reset, so a second run-out after it is a second event.
        try await write(codex(weekly: L(98, 9 * day + hour), at: 2 * day + hour), at: 2 * day + hour)
        try await write(codex(weekly: L(100, 9 * day + hour), at: 3 * day), at: 3 * day)
        let (_, found) = try await read(asOf: 7 * day)
        XCTAssertEqual(found.limit(weekly)?.runOuts.count, 2)
        XCTAssertEqual(found.limit(weekly)?.weeks.first?.hits, 2)
    }

    func testARunOutFifteenMinutesAgo() async throws {
        try await write(codex(weekly: L(80, 3 * day), at: day), at: day)
        try await write(codex(weekly: L(100, 3 * day), at: 2 * day - 15 * minute),
                        at: 2 * day - 15 * minute)
        let (_, found) = try await read(asOf: 2 * day)
        XCTAssertEqual(found.limit(weekly)?.weeks.first?.mark, .ranOut)
    }

    func testMissedClaudeWeeks() async throws {
        try await write(claude(weekly: L(30, 7 * day), at: day), at: day)
        try await write(claude(weekly: L(40, 7 * day), at: 2 * day), at: 2 * day)
        let (_, found) = try await read(.claude, asOf: 30 * day)
        XCTAssertEqual(found.accountWeeks.first,
                       LimitWeeks.Week(start: time(28 * day), end: time(35 * day), isOpen: true))
        XCTAssertEqual(found.accountWeeks[1],
                       LimitWeeks.Week(start: time(21 * day), end: time(28 * day), isOpen: false))
        let claudeWeekly = PlanCheckLimit(slot: "secondary", seconds: nil)
        XCTAssertEqual(found.limit(claudeWeekly)?.weeks[4].highestUsable, 40)
    }

    func testATightModelBesideAnAccountRunOut() async throws {
        let model = PlanCheckLimit(slot: "secondary", model: "m", seconds: 604_800)
        try await write(codex(weekly: L(100, 27 * day), models: [M(key: "m", used: 95, reset: 27 * day)],
                              at: 22 * day), at: 22 * day)
        let (_, found) = try await read(asOf: 28 * day)
        XCTAssertEqual(found.limit(weekly)?.weeks.first?.mark, .ranOut)
        XCTAssertEqual(found.limit(model)?.weeks.first?.mark, .tight)
    }

    // MARK: Early and saved resets

    /// A at 5 days, B two minutes later in a new window; the old deadline is day 10, 00:30.
    private func pair(_ name: String, before: Double = 60, after: [(TimeInterval, Double)] = [],
                      savedBefore: SavedResets? = SavedResets(count: 2, complete: true),
                      savedAfter: SavedResets? = SavedResets(count: 1, complete: true),
                      gap: TimeInterval = 120, bAt: TimeInterval? = nil, plan: String = "plus",
                      five: Bool = false, model: Bool = false,
                      windows: Bool = false) async throws -> [LimitWeeks.EarlyReset] {
        let account = key(name)
        let at = bAt ?? 5 * day + gap
        try await write(codex(five: five ? L(50, 5 * day + hour) : nil,
                              weekly: L(before, 10 * day + 30 * minute),
                              models: model ? [M(key: "m", used: 50, reset: 10 * day)] : [],
                              plan: plan, account: account, saved: savedBefore, at: 5 * day),
                        at: 5 * day)
        try await write(codex(five: five ? L(0, at + 5 * hour) : nil, weekly: L(0, at + 7 * day),
                              models: model ? [M(key: "m", used: 0, reset: at + 7 * day)] : [],
                              plan: plan, account: account, saved: savedAfter, at: at), at: at)
        for (t, used) in after {
            try await write(codex(weekly: L(used, at + 7 * day), plan: plan, account: account, at: t),
                            at: t)
        }
        return try await read(.codex, account, asOf: 14 * day, windows: windows).1.earlyResets
            .filter { $0.limit == weekly }
    }

    func testEachNeedOfASavedResetInTurn() async throws {
        var found = try await pair("proven")
        XCTAssertEqual(found.map(\.savedReset), [.proven])
        found = try await pair("gap", gap: 11 * minute)
        XCTAssertEqual(found.map(\.savedReset), [.unknown], "more than 10 minutes apart")
        found = try await pair("same-count", savedAfter: SavedResets(count: 2, complete: true))
        XCTAssertEqual(found.map(\.savedReset), [.ruledOut])
        found = try await pair("no-count-after", savedAfter: nil)
        XCTAssertEqual(found.map(\.savedReset), [.unknown])
        found = try await pair("incomplete", savedBefore: SavedResets(count: 2))
        XCTAssertEqual(found.map(\.savedReset), [.unknown], "without a complete list")
        found = try await pair("expiring", savedBefore: SavedResets(
            count: 2, complete: true, nextExpiry: time(5 * day + minute)))
        XCTAssertEqual(found.map(\.savedReset), [.unknown], "one expired between the readings")
        found = try await pair("expired", savedBefore: SavedResets(
            count: 2, complete: true, nextExpiry: time(4 * day)))
        XCTAssertEqual(found.map(\.savedReset), [.unknown], "an entry already expired")
        found = try await pair("later-expiry", savedBefore: SavedResets(
            count: 2, complete: true, nextExpiry: time(6 * day)))
        XCTAssertEqual(found.map(\.savedReset), [.proven])
    }

    func testEveryLimitThatFellMustBeCovered() async throws {
        var found = try await pair("model", model: true)
        XCTAssertEqual(found.map(\.savedReset), [.unknown], "a model fell too")
        found = try await pair("plus-both", five: true)
        XCTAssertEqual(found.map(\.savedReset), [.proven], "the table states it for Plus")
        XCTAssertEqual(found.first?.fellWith.count, 2)
        found = try await pair("pro-both", plan: "pro", five: true)
        XCTAssertEqual(found.map(\.savedReset), [.unknown], "no statement for Pro 200")
    }

    /// Saved resets of the 5-hour limit are not counted: a 5-hour fall alone, with the count
    /// down by one, claims no saved reset.
    func testAFiveHourFallAloneClaimsNoSavedReset() async throws {
        let account = key("five-alone")
        try await write(codex(five: L(50, 5 * day + 3 * hour), weekly: L(30, 10 * day), account: account,
                              saved: SavedResets(count: 2, complete: true), at: 5 * day), at: 5 * day)
        try await write(codex(five: L(0, 5 * day + 5 * hour), weekly: L(30, 10 * day), account: account,
                              saved: SavedResets(count: 1, complete: true), at: 5 * day + 2 * minute),
                        at: 5 * day + 2 * minute)
        let early = try await read(.codex, account, asOf: 14 * day).1.earlyResets
        XCTAssertEqual(early.map(\.limit), [fiveHour])
        XCTAssertEqual(early.map(\.savedReset), [.unknown])
        XCTAssertEqual(early.map(\.rescue), [nil])
    }

    /// A model that fell with the weekly limit rules out proof, also once the model is gone
    /// for good and starts again.
    func testAModelFallStillCountsAfterTheModelIsGone() async throws {
        let found = try await pair("model-gone", after: [(8 * day, 5), (9 * day + hour, 6)], model: true)
        XCTAssertEqual(found.map(\.savedReset), [.unknown])
        XCTAssertEqual(found.first?.fellWith.count, 2)
    }

    /// A Codex window cut short (docs/spec/plan-check-v2.md, "Weeks"), on Codex's own windows:
    /// pressure at 90 % or more just before the end, whatever was used after it. The provider's
    /// count proves a saved reset was used, never pressure on its own (ruling 23c).
    func testTheRescueTest() async throws {
        var found = try await pair("at-90", before: 90, windows: true)
        XCTAssertEqual(found.map(\.rescue), [.proven])
        found = try await pair("60-41", after: [(7 * day, 41)], windows: true)
        XCTAssertEqual(found.map(\.rescue), [nil], "the count proves use, not pressure")
        XCTAssertEqual(found.map(\.savedReset), [.proven])
        found = try await pair("60-40", after: [(7 * day, 40)], windows: true)
        XCTAssertEqual(found.map(\.rescue), [nil], "the count proves use, not pressure")
        // 40 % at 00:24 before the old deadline, 42 % at 00:32 after it, in one run.
        let deadline = 10 * day + 30 * minute
        found = try await pair("60-40-42", after: [(deadline - 6 * minute, 40),
                                                   (deadline + 2 * minute, 42)], windows: true)
        XCTAssertEqual(found.map(\.rescue), [nil], "the count proves use, not pressure")
        XCTAssertEqual(found.first?.afterLow, 40)
        XCTAssertEqual(found.first?.afterHigh, 42)
        // No count at all: 95 % just before the end is pressure on its own.
        found = try await pair("no-counts", before: 95, savedBefore: nil, savedAfter: nil, windows: true)
        XCTAssertEqual(found.map(\.rescue), [.proven])
        XCTAssertEqual(found.first?.windowEnd?.percent, 95)
        // 60 % and no count: an early end, counted neither way.
        found = try await pair("no-counts-60", before: 60, savedBefore: nil, savedAfter: nil, windows: true)
        XCTAssertEqual(found.map(\.rescue), [nil])
        XCTAssertEqual(found.first?.windowEnd?.pressure, false)
        // Across the deadline: a plain renewal.
        found = try await pair("renewal", before: 95, bAt: 10 * day + hour, windows: true)
        XCTAssertEqual(found, [])
    }

    // MARK: Usage across a reset (docs/spec/plan-check-v2.md, "Usage across a reset")

    /// 0 → 84 → `after` → 46 in one week, the fall two minutes after the 84 and long before the old
    /// deadline. `saved`: the provider's count proves a saved reset was used; `plan` its plan.
    private func acrossReset(_ name: String, after: Double, saved: Bool = false,
                             plan: String = "plus") async throws -> (LimitWeeks.LimitWeek, LimitWeeks.EarlyReset) {
        let account = key(name)
        let fall = 9 * day + 2 * minute
        for (at, used, reset, count) in [(8 * day, 0.0, 12 * day, 2), (9 * day, 84, 12 * day, 2),
                                         (fall, after, fall + 7 * day, 1), (10 * day, 46, fall + 7 * day, 1)] {
            try await write(codex(weekly: L(used, reset), plan: plan, account: account,
                                  saved: saved ? SavedResets(count: count, complete: true) : nil, at: at),
                            at: at)
        }
        let (_, found) = try await read(.codex, account, asOf: 14 * day)
        let week = try XCTUnwrap(found.limit(weekly)?.weeks.first)
        let early = try XCTUnwrap(found.earlyResets.first { $0.limit == weekly })
        return (week, early)
    }

    /// 84 → 35 → 46 with nothing proving where the refill started: at least 95 (84 and the later
    /// 11), at most 130.
    func testAnUnprovenRefillProvesOnlyTheLowerTotal() async throws {
        let (week, early) = try await acrossReset("unproven", after: 35)
        XCTAssertEqual(week.lowSum, 95)
        XCTAssertEqual(week.highSum, 130, "the upper bound only")
        XCTAssertNil(week.mark, "no tight mark from an unproven refill")
        XCTAssertTrue(week.possiblyTight, "the upper bound withholds reassurance")
        XCTAssertFalse(week.isLow(below: PlanCheckRules.roomPercent))
        XCTAssertEqual(early.savedReset, .unknown)
        XCTAssertFalse(early.refillProven)
        XCTAssertEqual(early.afterProven, 11)
        XCTAssertNil(early.rescue, "84 % before the window ended, nothing proven: an early end only")
        XCTAssertNil(early.crossing, "no projected crossing without one in the reconstruction")
    }

    /// A saved reset the provider's count proves, on a limit the plan table says it restores to
    /// 100 %, refills from zero: 84 → 35 → 46 is 130. On a plan the table names for the weekly
    /// limit alone, the same; on one it names for nothing, only the bounds.
    func testAProvenSavedResetOnACoveredLimitRefillsFully() async throws {
        for plan in ["plus", "pro"] {
            let (week, early) = try await acrossReset("covered-" + plan, after: 35, saved: true, plan: plan)
            XCTAssertEqual(early.savedReset, .proven, plan)
            XCTAssertTrue(early.refillProven, plan)
            XCTAssertEqual(week.lowSum, 130, plan)
            // Ruling 23c: the count proves use, never pressure on its own; the sum makes it tight.
            XCTAssertEqual(week.mark, .tight, plan)
            XCTAssertNil(early.rescue, plan)
            // From zero, 35 already used two minutes later: 84 and 35 pass 100 there.
            XCTAssertEqual(early.crossing, .init(after: time(9 * day), by: time(9 * day + 2 * minute)), plan)
        }
        let (week, early) = try await acrossReset("not-covered", after: 35, saved: true, plan: "team")
        XCTAssertEqual(early.savedReset, .proven, "one limit fell, so the count alone proves it")
        XCTAssertFalse(early.refillProven, "but nothing says how much came back")
        XCTAssertEqual(week.lowSum, 95)
        XCTAssertNil(early.rescue, "the count proves a saved reset was used, never pressure on its own")
    }

    /// 84 → 0 → 46: the recorded zero proves the refill, so 130 is proven before the old
    /// deadline, and the crossing lies between the 0 and the 46. Who reset it stays unknown.
    func testARecordedZeroProvesTheWholeTotal() async throws {
        let (week, early) = try await acrossReset("zero", after: 0)
        XCTAssertEqual(week.lowSum, 130)
        XCTAssertEqual(week.mark, .tight, "a proven sum above 100, and no proven saved reset")
        XCTAssertTrue(early.refillProven)
        XCTAssertEqual(early.afterProven, 46)
        XCTAssertNil(early.rescue, "84 % before the window ended, nothing proven: an early end only")
        XCTAssertEqual(early.crossing, .init(after: time(9 * day + 2 * minute), by: time(10 * day)))
    }

    // Review c1, case 1: two proven saved resets before one deadline add up through it.
    /// Pro weekly 0 → 60 → 0 → 30 → 0 → 20 before one deadline, each fall a proven saved reset:
    /// 110 proven before the deadline, so one rescued week, the crossing between the last 0 and
    /// the 20. With the 20 past the deadline, 90: no rescue and no crossing.
    func testProvenUseAddsUpThroughTheOriginalDeadline() async throws {
        for (name, last) in [("through", 57 * day), ("past", 58 * day + hour)] {
            let account = key("two-saved-" + name)
            let deadline = 58 * day
            for (at, used, count, reset) in [(54 * day, 0.0, 2, deadline), (55 * day, 60, 2, deadline),
                                             (55 * day + 2 * minute, 0, 1, deadline), (56 * day, 30, 1, deadline),
                                             (56 * day + 2 * minute, 0, 0, deadline),
                                             (last, 20, 0, last > deadline ? 65 * day : deadline)] {
                try await write(codex(weekly: L(used, reset), plan: "pro", account: account,
                                      saved: SavedResets(count: count, complete: true), at: at), at: at)
            }
            let (_, found) = try await read(.codex, account, asOf: 60 * day)
            let first = try XCTUnwrap(found.earlyResets.first { $0.limit == weekly })
            let week = try XCTUnwrap(found.limit(weekly)?.weeks.first)
            if last < deadline {
                XCTAssertEqual(first.afterProven, 50, name)
                XCTAssertEqual(first.rescue, .proven, name)
                XCTAssertEqual(first.crossing, .init(after: time(56 * day + 2 * minute), by: time(57 * day)), name)
                XCTAssertEqual(week.mark, .rescued, name)
                XCTAssertEqual(week.hits, 1, "one rescued week")
            } else {
                XCTAssertEqual(first.afterProven, 30, name)
                XCTAssertNil(first.rescue, name)
                XCTAssertNil(first.crossing, name)
            }
        }
    }

    // Review c1, case 2: no crossing without one.
    /// A zero read after its own reported deadline proves nothing; and a meter already at 100
    /// before the reset has no crossing after it.
    func testACrossingNeedsAUsableBaselineAndARiseFromBelowFull() async throws {
        let late = key("late-zero")
        for (at, used, reset) in [(54 * day, 0.0, 59 * day), (55 * day - hour, 84, 59 * day),
                                  (55 * day, 0, 55 * day - 2 * minute), (56 * day, 46, 59 * day)] {
            try await write(codex(weekly: L(used, reset), account: late, at: at), at: at)
        }
        var (_, found) = try await read(.codex, late, asOf: 60 * day)
        let early = try XCTUnwrap(found.earlyResets.first { $0.limit == weekly })
        XCTAssertFalse(early.refillProven)
        XCTAssertEqual(early.afterProven, 0)
        XCTAssertNil(early.crossing)
        XCTAssertEqual(found.limit(weekly)?.weeks.first?.lowSum, 84)

        let full = key("full-then-zero")
        for (at, used) in [(54 * day, 0.0), (55 * day, 100), (55 * day + 2 * minute, 0)] {
            try await write(codex(weekly: L(used, 59 * day), account: full, at: at), at: at)
        }
        (_, found) = try await read(.codex, full, asOf: 60 * day)
        XCTAssertNil(found.earlyResets.first { $0.limit == weekly }?.crossing,
                     "the hit was already seen before the reset")
    }

    // Review c1, case 3: a correction across a rolling edge.
    /// 84 before the edge, 82 after it, 84, a recorded zero, 99 an hour before the deadline: the
    /// recovery from 82 is the correction's, so only 99 is proven this week, and it is not tight.
    func testACorrectionAcrossAnEdgeKeepsItsThreshold() async throws {
        for (at, used) in [(53 * day - 2 * minute, 84.0), (53 * day + 2 * minute, 82), (54 * day, 84),
                           (55 * day, 0), (58 * day - hour, 99)] {
            try await write(codex(weekly: L(used, 58 * day), at: at), at: at)
        }
        let (_, found) = try await read(asOf: 60 * day)
        let week = try XCTUnwrap(found.limit(weekly)?.weeks.first)
        XCTAssertEqual(week.lowSum, 99)
        XCTAssertNil(week.mark)
    }

    // Review c2, case 10: the fall before the edge, the unchanged reading across it.
    /// 84 and 82 four and two minutes before the edge, 82 again two minutes after, 84, a recorded
    /// zero, 99 an hour before the deadline: the recovery to 84 is the correction's, so only 99
    /// is proven this week, and it is not tight.
    func testACorrectionBeforeTheEdgeKeepsItsThresholdThroughAnUnchangedReading() async throws {
        for (at, used) in [(53 * day - 4 * minute, 84.0), (53 * day - 2 * minute, 82), (53 * day + 2 * minute, 82),
                           (54 * day, 84), (55 * day, 0), (58 * day - hour, 99)] {
            try await write(codex(weekly: L(used, 58 * day), at: at), at: at)
        }
        let (_, found) = try await read(asOf: 60 * day)
        let week = try XCTUnwrap(found.limit(weekly)?.weeks.first)
        XCTAssertEqual(week.lowSum, 99)
        XCTAssertNil(week.mark)
    }

    // Review c1, gap 2 (ruling 7): Go's monthly limit is left out of proven refills until its
    // meter is known; the table's statement for it proves nothing yet.
    /// Go, monthly 0 → 84 → 35 → 46 with a clean count 2 → 1: bounds, never a full refill.
    func testGoMonthlyIsNoProvenRefill() async throws {
        let account = key("go-monthly")
        let reset = 80 * day
        for (at, used, count) in [(54 * day, 0.0, 2), (55 * day, 84, 2), (55 * day + 2 * minute, 35, 1),
                                  (56 * day, 46, 1)] {
            let monthly = MonthlyLimit(limitAmount: 1_000, usedAmount: used * 10,
                                       remainingPercent: Int(100 - used), resetsAt: base + reset)
            try await write(codex(five: L(5, at + 5 * hour), weekly: L(10, 59 * day), plan: "go",
                                  account: account, monthly: monthly,
                                  saved: SavedResets(count: count, complete: true), at: at), at: at)
        }
        let (_, found) = try await read(.codex, account, asOf: 60 * day)
        XCTAssertFalse(found.earlyResets.contains { $0.limit.isMonthly && $0.refillProven })
        if let month = found.limits.first(where: { $0.id.isMonthly })?.weeks.first {
            XCTAssertEqual(month.lowSum, 95)
            XCTAssertEqual(month.highSum, 130)
        }
    }

    /// A scheduled renewal starts a new period: the old one ends at its deadline with what it
    /// had, and the new one counts from zero.
    func testAScheduledRenewalStartsANewPeriod() async throws {
        for (at, used, reset) in [(8 * day, 0.0, 9 * day), (9 * day - hour, 84, 9 * day),
                                  (9 * day + hour, 20, 16 * day)] {
            try await write(codex(weekly: L(used, reset), at: at), at: at)
        }
        let (_, found) = try await read(asOf: 14 * day)
        XCTAssertEqual(found.earlyResets, [])
        XCTAssertEqual(found.limit(weekly)?.weeks.first?.lowSum, 104)
    }

    /// A model-only reset leaves the account's weekly limit as it was, and each limit keeps its
    /// own deadline and weeks.
    func testAModelResetNeverAddsToTheAccountLimit() async throws {
        let fable = PlanCheckLimit(slot: "secondary", model: "fable", seconds: 604_800)
        let account = AccountKey(rawValue: "claude:synthetic-fable")
        let overall = 12 * day
        for (at, used, model, modelReset) in [(8 * day, 10.0, 80.0, 11 * day), (9 * day, 30, 80, 11 * day),
                                              (9 * day + 2 * minute, 30, 0, 16 * day),
                                              (10 * day, 40, 20, 16 * day)] {
            try await write(claude(weekly: L(used, overall),
                                   models: [M(key: "fable", used: model, reset: modelReset)],
                                   account: account, at: at), at: at)
        }
        let (_, found) = try await read(.claude, account, asOf: 10 * day + hour)
        let claudeWeekly = PlanCheckLimit(slot: "secondary", seconds: nil)
        XCTAssertEqual(found.earlyResets.map(\.limit), [fable])
        XCTAssertEqual(found.earlyResets.first?.fellWith, [fable])
        let account0 = try XCTUnwrap(found.limit(claudeWeekly)?.weeks.first)
        XCTAssertEqual(account0.lowSum, 40, "0 at the week's start → 40, nothing from the model's reset")
        XCTAssertEqual(account0.week.end, time(overall))
        let model0 = try XCTUnwrap(found.limit(fable)?.weeks.first)
        XCTAssertEqual(model0.week.end, time(16 * day), "the model's own deadline")
    }

    /// Claude's Fable reset gives back only Fable's share, so the overall reading can fall part
    /// of the way. That fall is no refill from zero: it adds nothing to overall use.
    func testAPartialFallWithAModelResetAddsNothingOverall() async throws {
        let account = AccountKey(rawValue: "claude:synthetic-partial")
        for (at, used, model, modelReset) in [(8 * day, 10.0, 60.0, 11 * day), (9 * day, 50, 80, 11 * day),
                                              (9 * day + 2 * minute, 40, 0, 16 * day),
                                              (10 * day, 45, 5, 16 * day)] {
            try await write(claude(weekly: L(used, 12 * day),
                                   models: [M(key: "fable", used: model, reset: modelReset)],
                                   account: account, at: at), at: at)
        }
        let (_, found) = try await read(.claude, account, asOf: 10 * day + hour)
        let overall = try XCTUnwrap(found.limit(PlanCheckLimit(slot: "secondary", seconds: nil))?.weeks.first)
        XCTAssertEqual(overall.lowSum, 55, "0 at the week's start → 50, then only the rise from 40 to 45")
        XCTAssertEqual(overall.highSum, 95, "the upper bound reads the fall as a refill")
        XCTAssertTrue(found.earlyResets.allSatisfy { !$0.refillProven || $0.limit.model != nil })
    }

    // MARK: Watched

    func testTwelveHoursAndTwelveHoursOneSecond() async throws {
        for (name, last) in [("12h", 12 * hour), ("12h1s", 12 * hour + 1)] {
            try await write(codex(weekly: L(10, 30 * day), account: key(name), at: 21 * day + hour),
                            at: 21 * day + hour)
            try await write(codex(weekly: L(20, 30 * day), account: key(name), at: 28 * day - last),
                            at: 28 * day - last)
        }
        var (_, found) = try await read(.codex, key("12h"), asOf: 28 * day)
        var week = try XCTUnwrap(found.limit(weekly)?.weeks.first)
        XCTAssertTrue(week.isWatched)
        XCTAssertEqual(week.gaps.last, .init(kind: .end, at: time(28 * day), seconds: 43_200,
                                             isWatched: true))
        (_, found) = try await read(.codex, key("12h1s"), asOf: 28 * day)
        week = try XCTUnwrap(found.limit(weekly)?.weeks.first)
        XCTAssertFalse(week.isWatched)
        XCTAssertEqual(week.gaps.last?.seconds, 43_201)
    }

    /// A reading taken at the deadline already belongs to the next window: the old window's
    /// last reading, 13 hours before, leaves its last hours unseen.
    func testAReadingAtTheDeadlineIsNotTheOldWindowsLast() async throws {
        for (at, used, reset) in [(21 * day + hour, 10.0, 25 * day), (25 * day - 13 * hour, 20, 25 * day),
                                  (25 * day, 0, 32 * day), (28 * day - hour, 10, 32 * day)] {
            try await write(codex(weekly: L(used, reset), at: at), at: at)
        }
        let (_, found) = try await read(.codex, asOf: 28 * day)
        let week = try XCTUnwrap(found.limit(weekly)?.weeks.first)
        XCTAssertEqual(week.gaps.first, .init(kind: .reset, at: time(25 * day), seconds: 13 * 3_600,
                                              isWatched: false))
        XCTAssertFalse(week.isWatched)
    }

    func testTwoResetsInAWeek() async throws {
        for (at, used, reset) in [(21 * day + hour, 10.0, 23 * day), (23 * day - hour, 20, 23 * day),
                                  (23 * day + hour, 5, 30 * day), (25 * day, 50, 30 * day),
                                  (25 * day + 2 * minute, 0, 32 * day), (28 * day - hour, 10, 32 * day)] {
            try await write(codex(weekly: L(used, reset), at: at), at: at)
        }
        let (_, found) = try await read(asOf: 28 * day)
        let week = try XCTUnwrap(found.limit(weekly)?.weeks.first)
        XCTAssertEqual(week.gaps.map(\.kind), [.reset, .reset, .end])
        XCTAssertEqual(week.gaps.map(\.seconds), [3_600, 120, 3_600])
        XCTAssertTrue(week.isWatched)
    }

    /// Readings every 4 hours through the last week, each with a fresh 5-hour window; `skip`
    /// leaves the 5-hour limit out; `gapFrom` and `gap` put readings at both ends of a stretch with
    /// none; `weeklyAt` sets the weekly percent.
    private func fourHourly(_ account: AccountKey, skip: ClosedRange<TimeInterval>? = nil,
                            gapFrom: TimeInterval? = nil, gap: TimeInterval = 0,
                            weeklyAt: (TimeInterval) -> Double = { _ in 30 }) async throws {
        var times = Array(stride(from: 21 * day - 2 * hour, through: 28 * day + 2 * hour, by: 4 * hour))
        if let from = gapFrom {
            times = (times.filter { $0 <= from || $0 >= from + gap } + [from, from + gap])
            times = Array(Set(times)).sorted()
        }
        for at in times {
            let five = skip?.contains(at) == true ? nil : L(10, at + 5 * hour)
            try await write(codex(five: five, weekly: L(weeklyAt(at), 30 * day), account: account,
                                  at: at), at: at)
        }
    }

    func testAFiveHourFieldAbsentForEightHours() async throws {
        let skip = (24 * day + 2 * hour)...(24 * day + 6 * hour)
        try await fourHourly(key("idle"), skip: skip)
        try await fourHourly(key("busy"), skip: skip, weeklyAt: { $0 < 24 * day + 4 * hour ? 30 : 31 })
        var (_, found) = try await read(.codex, key("idle"), asOf: 28 * day)
        XCTAssertEqual(found.limit(fiveHour)?.weeks.first?.isWatched, true,
                       "the weekly percent did not move")
        (_, found) = try await read(.codex, key("busy"), asOf: 28 * day)
        let week = try XCTUnwrap(found.limit(fiveHour)?.weeks.first)
        XCTAssertFalse(week.isWatched)
        XCTAssertEqual(week.gaps.map(\.kind), [.unprovenIdle])
    }

    func testExactlyFiveHours() async throws {
        let rising = { (t: TimeInterval) -> Double in 20 + (t - 21 * self.day) / self.day }
        try await fourHourly(key("five"), gapFrom: 24 * day, gap: 5 * hour, weeklyAt: rising)
        try await fourHourly(key("under"), gapFrom: 24 * day, gap: 5 * hour - 1, weeklyAt: rising)
        var (_, found) = try await read(.codex, key("five"), asOf: 28 * day)
        XCTAssertEqual(found.limit(fiveHour)?.weeks.first?.isWatched, false)
        (_, found) = try await read(.codex, key("under"), asOf: 28 * day)
        XCTAssertEqual(found.limit(fiveHour)?.weeks.first?.isWatched, true)
    }

    func testAnEqualPercentAcrossAResetProvesNothing() async throws {
        let a = key("across-reset")
        try await write(codex(five: L(10, 22 * day), weekly: L(0, 23 * day), account: a,
                              at: 21 * day + hour), at: 21 * day + hour)
        try await write(codex(five: L(10, 24 * day), weekly: L(0, 30 * day), account: a,
                              at: 23 * day + hour), at: 23 * day + hour)
        let (_, found) = try await read(.codex, a, asOf: 28 * day)
        XCTAssertEqual(found.limit(fiveHour)?.weeks.first?.gaps.first?.kind, .unprovenIdle)
    }

    func testTimeOnAnotherAccountIsAGap() async throws {
        let a = key("a")
        let b = key("b")
        try await fourHourly(a, gapFrom: 24 * day, gap: 8 * hour)
        try await poll(from: 24 * day + hour, to: 24 * day + 7 * hour, every: hour) {
            self.codex(five: L(50, $0 + 5 * self.hour), weekly: L(60, 30 * self.day), account: b, at: $0)
        }
        var (_, found) = try await read(.codex, a, asOf: 28 * day)
        XCTAssertEqual(found.limit(fiveHour)?.weeks.first?.isWatched, true,
                       "account A's weekly did not move while B was read")
        // The same, with A's weekly risen on its return.
        let c = key("c")
        try await fourHourly(c, gapFrom: 24 * day, gap: 8 * hour,
                             weeklyAt: { $0 <= 24 * day ? 30 : 35 })
        (_, found) = try await read(.codex, c, asOf: 28 * day)
        XCTAssertEqual(found.limit(fiveHour)?.weeks.first?.isWatched, false)
    }

    func testAWeeklyOnlyAccountWithAModelThatHasBoth() async throws {
        let model5 = PlanCheckLimit(slot: "primary", model: "m", seconds: 18_000)
        let model7 = PlanCheckLimit(slot: "secondary", model: "m", seconds: 604_800)
        var at = 21 * day - 2 * hour
        while at <= 28 * day + 2 * hour {
            // An eight-hour pause on day 24 with the weekly unchanged.
            if at > 24 * day, at < 24 * day + 8 * hour { at += 4 * hour; continue }
            try await write(codex(weekly: L(30, 30 * day),
                                  models: [M(key: "m", used: 20, reset: 30 * day,
                                             five: L(5, at + 5 * hour))],
                                  at: at), at: at)
            at += 4 * hour
        }
        let (record, found) = try await read(asOf: 28 * day)
        XCTAssertEqual(record.accountLimits, [weekly])
        XCTAssertEqual(found.limit(model5)?.weeks.first?.isWatched, true)
        XCTAssertEqual(found.limit(model7)?.weeks.first?.isWatched, true)
        XCTAssertEqual(found.watchedWeeks(record: record, asOf: date(28 * day)).count, 1)
    }

    func testAMonthlyOnlyAccountCanBeWatched() async throws {
        let monthly = { (used: Double) in
            MonthlyLimit(limitAmount: 1_000, usedAmount: used, remainingPercent: 0,
                         resetsAt: self.base + 40 * self.day)
        }
        try await write(codex(plan: "business", monthly: monthly(100), at: 13 * day + hour),
                        at: 13 * day + hour)
        try await write(codex(plan: "business", monthly: monthly(150), at: 21 * day - 6 * hour),
                        at: 21 * day - 6 * hour)
        try await write(codex(plan: "business", monthly: monthly(200), at: 28 * day - 6 * hour),
                        at: 28 * day - 6 * hour)
        let (record, found) = try await read(asOf: 28 * day)
        XCTAssertEqual(record.accountLimits, [PlanCheckLimit(slot: "monthly", seconds: nil)])
        XCTAssertEqual(found.watchedWeeks(record: record, asOf: date(28 * day)).count, 2,
                       "a reading 6 hours before each week's end")
    }

    func testNoLimitsAtAllIsNeverWatched() async throws {
        for n in 0..<30 {
            let at = TimeInterval(n) * day
            try await write(codex(at: at), at: at)
        }
        let (record, found) = try await read(asOf: 28 * day)
        XCTAssertTrue(found.limits.isEmpty)
        XCTAssertTrue(found.watchedWeeks(record: record, asOf: date(28 * day)).isEmpty)
    }

    func testAnUpgradeInMidWeekIsNotAWatchedWeek() async throws {
        var at = hour
        while at <= 28 * day {
            let plan = at >= 24 * day ? "pro" : "plus"
            try await write(codex(weekly: L(10, 7 * day * (floor(at / (7 * day)) + 1)), plan: plan,
                                  at: at), at: at)
            at += 6 * hour
        }
        let (record, found) = try await read(asOf: 28 * day)
        XCTAssertEqual(record.countingStart, time(24 * day + hour), "the first answer naming Pro")
        XCTAssertEqual(found.watchedWeeks(record: record, asOf: date(28 * day)), [])
        // The same history without the upgrade has four watched weeks.
        let (plain, plainWeeks) = try await read(asOf: 24 * day - hour)
        XCTAssertEqual(plainWeeks.watchedWeeks(record: plain, asOf: date(24 * day - hour)).count, 3)
    }
}
