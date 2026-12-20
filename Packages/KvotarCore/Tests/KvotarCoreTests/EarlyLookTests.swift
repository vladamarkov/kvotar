import XCTest
@testable import KvotarCore

/// The early look (docs/spec/stops-and-plan-check.md, "The first weeks, and thin records"): older
/// readings of the weekly limit, behind rule 8. Synthetic runs through the real writer; the older
/// evidence as the store hands it over.
///
/// The ground: Codex readings every 4 hours from day 50 to day 60, asked at day 60, so one week
/// is watched. Codex's weeks are its weekly windows, from the readings' own resets (new and
/// older), as Kvotar's record would hold them: weekly resets fall on days 31, 38, 45, 52 and 59,
/// so the open window runs from day 59 and the finished ones before it end on those days.
final class EarlyLookTests: PlanCheckRuleTestCase {

    typealias R = EarlyLook.Older.Reading

    /// An older reading at `d` days, its weekly reset at `reset` days.
    func old(_ d: Double, _ used: Double = 100, reset: Double?, source: EarlyLook.Source = .kvotar,
             noAccount: Bool = false) -> R {
        R(at: time(d * day), percent: used, reset: reset.map { time($0 * day) }, source: source,
          noAccount: noAccount)
    }

    /// Unless `words` is given, one plan word of this account, the plan now, on day 0.
    func look(_ readings: [R], words: [(Double, String)]? = nil, planNow: String? = "plus",
              tool: Tool = .codex, account: AccountKey? = nil, asOf: TimeInterval? = nil,
              answer: WorkAnswer? = nil, payer: PlanTable.Payer? = nil,
              windows: [LimitWeeks.WindowSource]? = nil) async throws -> PlanCheckResult {
        try await flush()
        held = []
        let key = account ?? (tool == .claude ? claudeKey : codexKey)
        let at = time(asOf ?? 60 * day)
        var state = PlanCheckState()
        state.answer = answer.map { .init($0, at: at) }
        state.payer = payer.map { .init($0, at: at) }
        let older = EarlyLook.Older(readings: readings,
                                    words: (words ?? planNow.map { [(0, $0)] } ?? [])
                                        .map { .init(at: time($0.0 * day), word: $0.1) },
                                    planNow: planNow)
        return PlanCheck.evaluate(.init(
            tool: tool, account: key, runs: try await runs(tool, key), table: table,
            asOf: date(asOf ?? 60 * day), calendar: utcCalendar, state: state, older: older,
            windows: windows ?? []))
    }

    func ground() async throws { try await history(from: 50 * day, to: 60 * day) }

    /// Kvotar's record of a Codex window every 7 days, resets on days 3 to 66, as steady use
    /// leaves it: where a test's own readings carry no window dates, these are its weeks.
    var steadyWindows: [LimitWeeks.WindowSource] {
        (0...9).map { k in
            .init(start: nil, scheduledEnd: time(Double(3 + 7 * k) * day), end: nil, width: 604_800)
        }
    }

    /// Codex's weeks are the windows the readings name, older ones included, each on its own
    /// dates; the time between two windows is no week, and was not watched here.
    func testWindowsKeepTheirDatesGapsAndEarlierPeaks() async throws {
        try await ground()
        let found = try await look([old(6, 88, reset: 10), old(6, 88, reset: 10),
                                    old(2, 99, reset: 3), old(34, 93, reset: 38)])
        let history = found.weeklyHistory
        XCTAssertEqual(history.completed.map(\.period.start), [52, 45, 31, 3, -4].map { time(Double($0) * day) })
        XCTAssertEqual(history.completed.map(\.period.end), [59, 52, 38, 10, 3].map { time(Double($0) * day) })
        XCTAssertEqual(history.completed[3].earlierPeak?.percent, 88)
        XCTAssertEqual(history.completed[4].earlierPeak?.percent, 99)
        XCTAssertNil(history.completed[2].observed)
        XCTAssertEqual(history.completed[2].earlierPeak?.percent, 93)
        XCTAssertFalse(history.completed[2].covered)
        XCTAssertEqual(history.completed[1].period.gapBefore, .init(seconds: Int(7 * day), watched: false))
        XCTAssertEqual(history.open?.period.start, time(59 * day))
        XCTAssertEqual(found.evidence.watchedWeeks.count, 1)
    }

    func testOlderFactsStaySeparateFromCurrentTierAndExcludeInvalidReadings() async throws {
        try await ground()
        let found = try await look([old(41, 76, reset: 45), old(42, 100, reset: 40),
                                    old(43, .nan, reset: 45), old(55, 99, reset: 59)],
                                   words: [(41, "pro")])
        let history = found.weeklyHistory
        XCTAssertEqual(history.assessment.compactMap { $0.earlierPeak?.percent }, [76])
        XCTAssertNil(history.assessment[2].observed)
        XCTAssertFalse(history.assessment[2].covered)
        let unknown = try await look([old(41, reset: 45)], account: .unidentified)
        XCTAssertTrue(unknown.weeklyHistory.completed.allSatisfy { $0.earlierPeak == nil })
    }

    func testCurrentClaudeWeekIsSeparateEvenWhenFull() async throws {
        try await history(.claude, from: 60 * day, to: 62 * day, plan: "pro")
        let found = try await look([old(59.5, reset: 66), old(50, reset: 52)], planNow: "pro",
                                   tool: .claude, asOf: 62 * day)
        XCTAssertEqual(found.weeklyHistory.open?.earlierPeak?.percent, 100)
        XCTAssertEqual(found.weeklyHistory.assessment.count, 8)
        XCTAssertTrue(found.weeklyHistory.assessment.allSatisfy { !$0.period.isOpen })
    }

    // MARK: Older hits drive the rules (ruling 5)

    func testTwoCountedOlderHitsMakeRuleThree() async throws {
        try await ground()
        let found = try await look([old(34, reset: 38), old(41, reset: 45)])
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
        XCTAssertNotEqual(found.action, .none(nil), "the action rests on the same count")
        XCTAssertEqual(found.weeklyHistory.recentCountedHits, 2)
    }

    /// Dated facts only: another plan's readings, or Claude readings with no window.
    func testDatedFactsNeverMakeRuleThree() async throws {
        try await ground()
        var found = try await look([old(34, reset: 38), old(41, reset: 45)], words: [(30, "pro")])
        XCTAssertEqual(found.conclusion.rule, 8)
        try await history(.claude, from: 50 * day, to: 60 * day, plan: "pro")
        found = try await look([old(34, reset: nil, source: .claudeApp), old(41, reset: nil, source: .claudeApp)],
                               planNow: "pro", tool: .claude)
        XCTAssertNotEqual(found.conclusion.rule, 3)
    }

    /// One older hit and one new hit: two weeks, one count, whichever reading shows each.
    func testOlderAndNewHitsShareOneCount() async throws {
        try await ground()
        try await weeklyRunOut(before: 59 * day)
        let found = try await look([old(41, reset: 45)])
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
    }

    // MARK: Review c1, cases 4 to 7 (rulings 7 and 8)

    /// Case 4: full on day 52, a proven saved reset to zero two minutes later, full again on day
    /// 55, one deadline: two events, in one Codex window. The same with a drop nothing proves: one.
    /// Review c2, gap 3: the proven refill also counts where the first reading after it is not
    /// zero, so the provider's proof alone makes the second event.
    func testAProvenResetBetweenTwoFullReadingsMakesTwoEvents() async throws {
        for (proven, after) in [(true, 0.0), (true, 30), (false, 40)] {
            let account = AccountKey(rawValue: "codex:synthetic-case4-\(proven)-\(Int(after))")
            let deadline = 57 * day
            var steps: [(TimeInterval, Double, SavedResets?)] = [
                (51 * day, 60, nil), (52 * day, 100, proven ? SavedResets(count: 2, complete: true) : nil),
                (52 * day + 2 * minute, after, proven ? SavedResets(count: 1, complete: true) : nil),
                (54 * day, 70, nil), (55 * day, 100, nil)]
            steps.append((56 * day, 100, nil))
            for (at, used, saved) in steps {
                try await write(codex(five: L(5, at + 5 * hour), weekly: L(used, deadline), account: account,
                                      saved: saved, at: at), at: at)
            }
            // The next window from day 57.
            try await history(from: 57.2 * day, to: 60 * day, shift: 5 * day, account: account)
            let found = try await look([], account: account)
            let events = found.weeklyHistory.completed.flatMap(\.datedHits).filter { $0.claim.counts }
            XCTAssertEqual(events.count, proven ? 2 : 1, "proven: \(proven), after \(after)")
            XCTAssertEqual(found.weeklyHistory.recentCountedHits, 1, "one window")
        }
    }

    /// Case 5: Pro now; full on Plus on day 40, on Pro on days 44 and 51. Each event is classified
    /// before the slot's first is chosen: the Pro dates are 51 and 44, day 40 stays context.
    func testASlotTakesItsOwnPlansFirstHit() async throws {
        try await history(from: 52 * day, to: 60 * day, plan: "pro")
        let found = try await look([old(40, reset: 45), old(44, reset: 45), old(51, reset: 52)],
                                   words: [(39, "plus"), (43, "pro")], planNow: "pro")
        let counted = found.weeklyHistory.completed.compactMap(\.hit).filter { $0.claim == .counted }
        XCTAssertEqual(counted.map(\.at), [time(51 * day), time(44 * day)])
        let slot = try XCTUnwrap(found.weeklyHistory.completed.first { $0.hit?.at == time(44 * day) })
        XCTAssertEqual(slot.datedHits.map(\.at), [time(40 * day), time(44 * day)])
        XCTAssertEqual(slot.datedHits.first?.claim, .otherTier)
    }

    /// Case 6: Plus at 5 on day 42, Pro full on days 44 and 46, Pro settled from day 44; a Plus
    /// import full on day 41 with the same deadline. The day-44 hit stays, the day-41 one is
    /// another plan's.
    func testAnOlderPlansImportNeverErasesACurrentHit() async throws {
        try await write(codex(five: L(5, 42 * day + 5 * hour), weekly: L(5, 48 * day), plan: "plus",
                              at: 42 * day), at: 42 * day)
        for at in [44 * day, 46 * day] {
            try await write(codex(five: L(5, at + 5 * hour), weekly: L(100, 48 * day), plan: "pro", at: at), at: at)
        }
        try await history(from: 48.2 * day, to: 60 * day, plan: "pro")
        let found = try await look([old(41, reset: 48)], words: [(40, "plus")], planNow: "pro")
        let slot = try XCTUnwrap(found.weeklyHistory.completed.first { $0.period.start <= time(44 * day) && time(44 * day) < $0.period.end })
        XCTAssertEqual(slot.hit?.at, time(44 * day))
        XCTAssertEqual(slot.hit?.claim, .counted)
        XCTAssertEqual(slot.datedHits.map(\.claim), [.otherTier, .counted])
    }

    /// Case 6, closed access: Plus blocked on day 40, Pro from day 42 at 7 %. The closure is the
    /// earlier plan's: kept apart, never the Pro week's.
    func testAClosureOnAnEarlierPlanStaysApart() async throws {
        try await weeklyRunOut(before: 40 * day + hour, plan: "plus")
        try await history(from: 42 * day, to: 60 * day, plan: "pro", weekly: { _ in 7 })
        let found = try await look([], planNow: "pro")
        let slot = try XCTUnwrap(found.weeklyHistory.completed.first { $0.period.start <= time(40 * day) && time(40 * day) < $0.period.end })
        XCTAssertFalse(slot.closedAccess)
        XCTAssertTrue(slot.earlierClosedAccess)
    }

    /// Case 7, ruling 8: a reading counts only with a plan word of this account at or before it,
    /// none contradicting since, naming one plan. No word, or a word that fits two plans: the
    /// hit is uncertain, shown but never counted.
    func testPlanSupportNeedsAWordNamingOnePlan() async throws {
        try await history(from: 52 * day, to: 60 * day, plan: "pro")
        var found = try await look([old(44, reset: 48), old(51, reset: 55)], words: [], planNow: "pro")
        XCTAssertEqual(found.weeklyHistory.recentCountedHits, 0, "no word")
        XCTAssertEqual(found.weeklyHistory.completed.compactMap(\.hit).map(\.claim), [.uncertain, .uncertain])
        XCTAssertNotEqual(found.conclusion.rule, 3)

        try await history(.claude, from: 52 * day, to: 60 * day, plan: "max")
        found = try await look([old(44, reset: 48), old(51, reset: 55)], words: [(40, "max")],
                               planNow: "max", tool: .claude)
        XCTAssertEqual(found.weeklyHistory.recentCountedHits, 0, "a bare max, the tier unknown now (ruling 13)")
        XCTAssertTrue(found.weeklyHistory.completed.compactMap(\.hit).allSatisfy { $0.claim == .uncertain })
        XCTAssertNotEqual(found.conclusion.rule, 3)
    }

    // MARK: Every limit's record (c2, item 1)

    /// Ruling 5 for a model: two older hits of its own limit, counted in their periods, are rule
    /// 5 like new ones. Another plan's are not.
    func testOlderModelHitsMakeRuleFive() async throws {
        try await history(from: 50 * day, to: 60 * day, models: { t in [M(key: "m1", used: 10, reset: self.weeklyReset(t))] })
        let m1 = PlanCheckLimit(slot: "secondary", model: "m1", seconds: 604_800)
        let readings = [34.0, 41].map { d in
            R(at: time(d * day), percent: 100, reset: time((d + 4) * day), source: .kvotar, limit: m1)
        }
        // The account's windows are on record: a model's readings carry no account window.
        var found = try await look(readings, windows: steadyWindows)
        XCTAssertEqual(found.conclusion, .modelKeepsRunningOut(model: "m1", weeks: 2))
        let record = try XCTUnwrap(found.weeklyHistory.record(m1))
        XCTAssertEqual(record.completed.compactMap(\.hit).filter { $0.claim == .counted }.count, 2)
        found = try await look(readings, words: [(30, "pro")], windows: steadyWindows)
        XCTAssertNotEqual(found.conclusion.rule, 5)
    }

    /// One row shape for every limit: an older 5-hour reading is the 5-hour limit's, never the
    /// weekly's; a slot with other limits read and this one not says so; a slot before every
    /// reading is no slot at all on Codex (ruling 23a).
    func testEveryLimitHasRowsAndAMissingReason() async throws {
        try await ground()
        let five = R(at: time(41 * day), percent: 70, reset: time(41 * day + 5 * hour), source: .kvotar,
                     limit: .accountFiveHour)
        let found = try await look([old(41, 40, reset: 45), five], windows: steadyWindows)
        let weekly = found.weeklyHistory
        let slot = try XCTUnwrap(weekly.completed.first { $0.period.start <= time(41 * day) && time(41 * day) < $0.period.end })
        XCTAssertEqual(slot.earlierPeak?.percent, 40)
        let fiveRows = try XCTUnwrap(weekly.record(.accountFiveHour))
        XCTAssertEqual(fiveRows.completed.first { $0.period == slot.period }?.earlierPeak?.percent, 70)
        // Ruling 23a (c7): no Codex window before the first one holding a reading is a period.
        XCTAssertEqual(weekly.completed.last?.period, slot.period)
        XCTAssertFalse(weekly.completed.contains { $0.missing == .beforeRecord })
        let models = weekly.limits.filter { !$0.limit.isAccount }
        XCTAssertTrue(models.isEmpty, "no model was ever read")
    }

    // MARK: Ruling 13: a bare word that fits the plan now, its tier known

    /// Claude readings every 4 hours from day 52 to 60, the tier confirmed as Max 5x.
    func confirmedMax(account: AccountKey? = nil) async throws {
        var at = 52 * day
        while at <= 60 * day {
            let profile = self.profile(pro: false, max: true, tier: "default_claude_max_5x", readAt: at)
            try await write(claude(five: L(5, at + 5 * hour), weekly: L(10, weeklyReset(at)), profile: profile,
                                   credential: nil, account: account, at: at), at: at)
            at += 4 * hour
        }
    }

    /// A bare `max` with Max confirmed now: the older run-outs count, recurring pressure and its
    /// advice follow, and the record says what it assumes.
    func testABareWordCountsOnTheKnownPlanFlagged() async throws {
        try await confirmedMax()
        let found = try await look([old(44, reset: 45), old(51, reset: 52)], words: [(40, "max")],
                                   planNow: "max", tool: .claude)
        XCTAssertEqual(found.plan.row?.id, "claude-max")
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
        XCTAssertNotEqual(found.action, .none(nil))
        XCTAssertTrue(found.weeklyHistory.completed.compactMap(\.hit).allSatisfy { $0.claim == .assumedCurrentPlan })
        XCTAssertEqual(found.weeklyHistory.assumedPlan, "claude-max")
        XCTAssertEqual(found.compare(target: .custom(percent: 50), table: table).assumedPlan, "claude-max")
    }

    /// Review c2-2: a quiet older week under the bare word is flagged too: no hit is needed.
    func testAQuietAssumedWeekIsFlagged() async throws {
        try await confirmedMax()
        let found = try await look([old(44, 10, reset: 45)], words: [(40, "max")], planNow: "max", tool: .claude)
        XCTAssertTrue(found.weeklyHistory.completed.allSatisfy { $0.hit == nil })
        XCTAssertEqual(found.weeklyHistory.completed.first { $0.earlierPeak != nil }?.earlierClaim, .assumedCurrentPlan)
        XCTAssertEqual(found.weeklyHistory.assumedPlan, "claude-max")
    }

    /// The same with another plan's word recorded between: dated context only.
    func testABareWordBeforeAnotherPlansWordIsContext() async throws {
        try await confirmedMax()
        let found = try await look([old(44, reset: 45), old(51, reset: 52)], words: [(40, "max"), (51.5, "pro")],
                                   planNow: "max", tool: .claude)
        XCTAssertNotEqual(found.conclusion.rule, 3)
        XCTAssertNil(found.weeklyHistory.assumedPlan)
    }

    /// Pro is never assumed from `max`.
    func testProIsNeverAssumedFromMax() async throws {
        try await history(.claude, from: 52 * day, to: 60 * day, plan: "pro")
        let found = try await look([old(44, reset: 45), old(51, reset: 52)], words: [(40, "max")],
                                   planNow: "pro", tool: .claude)
        XCTAssertNotEqual(found.conclusion.rule, 3)
        XCTAssertTrue(found.weeklyHistory.completed.compactMap(\.hit).allSatisfy { $0.claim == .otherTier })
    }

    /// Review c2-2, case 2: confirmed Max, seven older weeks under a bare `max` with both limits
    /// read every 4 hours at 10 %, then new readings from day 52. The eight comparable rows reach
    /// rule 11 and the margin check, flagged; one older week alone at 16 % passes, at 16.01 % not.
    func testAssumedOlderWeeksReachDowngradeAdvice() async throws {
        try await confirmedMax()
        let busy = (24 * day)..<(31 * day)
        for (peak, fit) in [(10.0, true), (16, true), (16.01, false)] {
            let readings = olderEvery4h(from: 0, to: 51.9, used: { busy.contains($0 * self.day) ? peak : 10 })
                + olderEvery4h(from: 0, to: 51.9, limit: .accountFiveHour)
            let found = try await look(readings, words: [(0, "max")], planNow: "max", tool: .claude)
            XCTAssertEqual(found.plan.row?.id, "claude-max")
            XCTAssertEqual(found.weeklyHistory.assessment.filter(\.covered).count, 8, "\(peak)")
            XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare), "\(peak)")
            XCTAssertEqual(found.weeklyHistory.assumedPlan, "claude-max", "the flag is kept")
            XCTAssertEqual(found.downgradeFit(to: "claude-pro", in: table),
                           fit ? .enoughRoom(weekly: 5, fiveHour: 5, estimated: false) : .insufficientMargin,
                           "\(peak)")
        }
    }

    /// Review c2-2, case 1: Pro read only by older readings until the first run on day 59; the
    /// covered week ending that day goes 8 → 84 → 0 → 46, 130 % proven. Never "fits".
    func testAnOlderCoveredWeekOverTheAllowanceIsNoFit() async throws {
        try await history(.claude, from: 59 * day, to: 60 * day, plan: "pro")
        let used = { (d: Double) -> Double in
            switch d {
            case 53..<54: return 84
            case 54..<55: return 0
            case 55..<59: return 46
            default: return 8
            }
        }
        let readings = olderEvery4h(from: 0, to: 58.9, used: used)
            + olderEvery4h(from: 0, to: 58.9, limit: .accountFiveHour, used: { _ in 5 })
        let found = try await look(readings, words: [(0, "pro")], planNow: "pro", tool: .claude)
        let week = try XCTUnwrap(found.weeklyHistory.completed.first)
        XCTAssertTrue(week.covered)
        XCTAssertEqual(week.atLeast ?? 0, 130, accuracy: 1e-9)
        XCTAssertNotEqual(found.conclusion, .fits)
    }

    /// Case 1: confirmed Max, an older covered week 84 → 35 → 46: at least 95, at most 130.
    /// The upper bound withholds the fit, as it does for new weeks.
    func testAnOlderCoveredWeeksUpperBoundWithholdsTheFit() async throws {
        try await confirmedMax()
        let used = { (d: Double) -> Double in
            switch d {
            case 46..<47: return 84
            case 47..<48: return 35
            case 48..<52: return 46
            default: return 10
            }
        }
        let readings = olderEvery4h(from: 0, to: 51.9, used: used)
            + olderEvery4h(from: 0, to: 51.9, limit: .accountFiveHour)
        let found = try await look(readings, words: [(0, "max")], planNow: "max", tool: .claude)
        let week = try XCTUnwrap(found.weeklyHistory.completed.first { $0.period.end == time(52 * day) })
        XCTAssertTrue(week.covered)
        XCTAssertEqual(week.atMost ?? 0, 130, accuracy: 1e-9)
        XCTAssertNotEqual(found.conclusion, .fits)
    }

    /// Case 1: a counted older hit on day 41 and a new week at 95 % with days to go: the hit is
    /// a hit, so the weeks are not only tight.
    func testACountedOlderHitKeepsATightWeekFromRuleThirteen() async throws {
        try await history(from: 45.9 * day, to: 60 * day, weekly: { (54 * self.day..<59 * self.day).contains($0) ? 95 : 10 })
        let found = try await look([old(41, reset: 45)])
        if case .fitsButTight = found.conclusion { XCTFail("tight only, beside a counted hit") }
        XCTAssertNotEqual(found.conclusion, .fits)
    }

    /// Final review 4: Plus on record from day 0, a comparable 5-hour reading at 100 % on day
    /// 41, new readings every four hours from day 46 and one week at 95 %: the short hit counts,
    /// so the plan neither fits nor is only tight.
    func testACountedOlderShortHitKeepsTheFitAway() async throws {
        try await history(from: 46 * day, to: 60 * day, weekly: { (54 * self.day..<59 * self.day).contains($0) ? 95 : 10 })
        let short = R(at: time(41 * day), percent: 100, reset: time(41 * day + 3 * hour), source: .kvotar,
                      limit: .accountFiveHour)
        let found = try await look([short], windows: steadyWindows)
        let row = found.weeklyHistory.record(.accountFiveHour)?.completed.first { $0.hit?.claim.counts == true }
        XCTAssertNotNil(row, "the short row counts the hit")
        if case .fitsButTight = found.conclusion { XCTFail("tight only, beside a counted short hit") }
        XCTAssertNotEqual(found.conclusion, .fits)
    }

    // MARK: Review c2 (ruling 9)

    let m1 = PlanCheckLimit(slot: "secondary", model: "m1", seconds: 604_800)

    func olderEvery4h(from: Double, to: Double, limit: PlanCheckLimit = .accountWeekly,
                      used: @escaping (Double) -> Double = { _ in 10 }) -> [R] {
        var out: [R] = []
        var d = from
        while d <= to {
            let t = d * day
            let reset = limit.isFiveHour ? t + 5 * hour : weeklyReset(t)
            out.append(R(at: time(t), percent: used(d), reset: time(reset), source: .kvotar, limit: limit))
            d += 4.0 / 24
        }
        return out
    }

    /// The busiest week of a limit's facts keeps a counted older peak beside the new readings of
    /// its slot: the window's row and its bar say the same number.
    func testTheBusiestWeekKeepsACountedOlderPeak() async throws {
        try await history(from: 52.2 * day, to: 60 * day)
        let found = try await look([old(50, 90, reset: 52)])
        XCTAssertEqual(found.limitFacts.first { $0.limit == .accountWeekly }?.busiest?.percent, 90)
    }

    /// Review c2-2, case 7 (the summary): the first plan word on day 50, a counted 90 % then, and
    /// an uncertain 95 % on day 49 with the same deadline: the busiest reading shown is the
    /// highest eligible one, 90 %, never the new 10 %, and never the uncertain 95 %.
    func testTheBusiestReadingShownIsTheHighestEligibleOne() async throws {
        try await history(from: 52.2 * day, to: 60 * day)
        for extra in [false, true] {
            let readings = (extra ? [old(49, 95, reset: 52)] : []) + [old(50, 90, reset: 52)]
            let found = try await look(readings, words: [(50, "plus")])
            XCTAssertEqual(found.limitFacts.first { $0.limit == .accountWeekly }?.busiest?.percent, 90,
                           "with the uncertain reading: \(extra)")
        }
    }

    /// Case 4: a counted 90 % on day 50 (due 52), then new readings at 10 % from day 52.2, in one
    /// slot: at least 90 % was used there, 120 % of a custom 75 %; never 13.33 % and a fit.
    func testTheMinimumKeepsACountedOlderPeakAcrossTheSourceChange() async throws {
        try await history(from: 52.2 * day, to: 60 * day)
        let found = try await look([old(50, 90, reset: 52)])
        let slot = try XCTUnwrap(found.weeklyHistory.completed.first { $0.period.start <= time(50 * day) && time(50 * day) < $0.period.end })
        XCTAssertEqual(slot.earlierClaim, .counted)
        let r = PlanComparison.compare(history: found.weeklyHistory, current: table.row("codex-plus"),
                                       target: .custom(percent: 75), range: .eight, table: table, asOf: date(60 * day))
        guard case .tooSmall(_, _, let worst) = r.outcome else { return XCTFail("\(r.outcome)") }
        XCTAssertGreaterThanOrEqual(worst.share?.value ?? 0, 120)
    }

    /// Case 4: a Claude week from day 52, first read at 84 % four hours in, then 35 → 46: the
    /// provider's week began at zero, so at least 95 %, over a 90 % target.
    /// Review c2-2: also where no run came before, so the 84 % is the series' very first reading.
    func testAKnownProviderWeekCountsItsFirstReadingFromZero() async throws {
        for preceded in [true, false] {
            let account = AccountKey(rawValue: "claude:synthetic-first-\(preceded)")
            if preceded { try await history(.claude, from: 40 * day, to: 51.9 * day, plan: "pro", account: account) }
            for (at, used) in [(52 * day + 4 * hour, 84.0), (55 * day, 35), (56 * day, 46)] {
                try await write(claude(five: L(5, at + 5 * hour), weekly: L(used, 59 * day), account: account, at: at), at: at)
            }
            try await history(.claude, from: 59.1 * day, to: 60 * day, plan: "pro", account: account)
            let found = try await look([], planNow: "pro", tool: .claude, account: account)
            let slot = try XCTUnwrap(found.weeklyHistory.completed.first { $0.period.start == time(52 * day) })
            XCTAssertEqual(slot.atLeast, 95, "preceded: \(preceded)")
            let r = PlanComparison.compare(history: found.weeklyHistory, current: table.row("claude-pro"),
                                           target: .custom(percent: 90), range: .eight, table: table, asOf: date(60 * day))
            guard case .tooSmall = r.outcome else { return XCTFail("preceded: \(preceded): \(r.outcome)") }
        }
    }

    /// Case 5: an older model hit on day 45.5, still full at the first run on day 47, both due day
    /// 52: one event, one week, never two in the heading.
    func testAModelHitFullAcrossTheSourceChangeIsOneWeek() async throws {
        try await history(from: 47 * day, to: 60 * day, models: { t in
            [M(key: "m1", used: t < 52 * self.day ? 100 : 10, reset: self.weeklyReset(t))] })
        let found = try await look([R(at: time(45.5 * day), percent: 100, reset: time(52 * day), source: .kvotar, limit: m1)])
        let record = try XCTUnwrap(found.weeklyHistory.record(m1))
        XCTAssertEqual(record.completed.compactMap(\.hit).filter { $0.claim == .counted }.count, 1)
        XCTAssertNotEqual(found.conclusion.rule, 5)
    }

    /// Case 5: m1 full in an older reading on day 41, absent from day 46, back on day 50 and full
    /// on day 55. The model's own restart cuts the older hit off: one week, no rule 5.
    func testAModelsOwnRestartCutsOffItsOlderHits() async throws {
        try await history(from: 45 * day, to: 60 * day, skip: { _ in false }, models: { t in
            if t >= 46 * self.day && t < 50 * self.day { return [] }
            let full = t >= 55 * self.day && t < 59 * self.day
            return [M(key: "m1", used: full ? 100 : 10, reset: self.weeklyReset(t))]
        })
        let found = try await look([R(at: time(41 * day), percent: 100, reset: time(45 * day), source: .kvotar, limit: m1)])
        XCTAssertNotNil(found.plan.modelStarts[m1], "the model restarted")
        XCTAssertNotEqual(found.conclusion.rule, 5)
    }

    /// Case 6: on day 41 m1 and the account weekly limit both read 100 % in older data; on day 55
    /// only m1 was full. Other limits did not have room both times.
    func testOtherLimitsHadRoomNeedsEveryHit() async throws {
        try await history(from: 50 * day, to: 60 * day, models: { t in
            let full = t >= 55 * self.day && t < 59 * self.day
            return [M(key: "m1", used: full ? 100 : 10, reset: self.weeklyReset(t))] })
        let found = try await look([old(41, reset: 45),
                                    R(at: time(41 * day), percent: 100, reset: time(45 * day), source: .kvotar, limit: m1)])
        XCTAssertEqual(found.conclusion, .modelKeepsRunningOut(model: "m1", weeks: 2))
        XCTAssertEqual(found.evidence.otherLimitsHadRoom, false)
        if case .compare(let comparison) = found.action {
            XCTAssertFalse(comparison.options.contains { if case .otherModel = $0 { return true }; return false },
                           "another model is not offered on room nobody saw")
        }
    }

    /// Case 7: full on days 33 and 55 is rule 3. A day-31.5 full reading of the same window with
    /// no plan word yet is context: the counted event is dated from its first counted reading.
    func testAnUncertainEarlierReadingNeverMovesACountedHit() async throws {
        try await ground()
        try await weeklyRunOut(before: 56 * day)
        var found = try await look([old(33, reset: 38)], words: [(33, "plus")])
        XCTAssertEqual(found.conclusion.rule, 3)
        found = try await look([old(31.5, reset: 38), old(33, reset: 38)], words: [(33, "plus")])
        XCTAssertEqual(found.conclusion.rule, 3)
        XCTAssertTrue(found.weeklyHistory.completed.contains { $0.hit?.at == time(33 * day) && $0.hit?.claim == .counted })
    }

    /// Case 8: two older weeks watched on both account limits by exact readings of the plan now,
    /// and one watched new week: three watched weeks, not too early.
    func testOlderCoveredWeeksCountAsWatched() async throws {
        try await history(from: 52 * day, to: 60 * day)
        let older = olderEvery4h(from: 31, to: 46.5) + olderEvery4h(from: 31, to: 46.5, limit: .accountFiveHour)
        let found = try await look(older)
        XCTAssertEqual(found.weeklyHistory.completed.filter(\.covered).count, 3)
        XCTAssertNotEqual(found.conclusion.rule, 8)
    }

    /// Case 8: a model first read on day 50 is not covered in the weeks before it, whatever the
    /// account's limits were.
    func testAModelIsNeverCoveredWhereItWasNotRead() async throws {
        try await history(from: 50 * day, to: 60 * day, models: { t in [M(key: "m1", used: 10, reset: self.weeklyReset(t))] })
        let older = olderEvery4h(from: 31, to: 46.5) + olderEvery4h(from: 31, to: 46.5, limit: .accountFiveHour)
        let found = try await look(older)
        let model = try XCTUnwrap(found.weeklyHistory.record(m1))
        let unread = model.completed.filter { $0.missing != nil }
        XCTAssertFalse(unread.isEmpty)
        XCTAssertTrue(unread.allSatisfy { !$0.covered })
    }

    /// Case 8: a Claude model read every 4 hours, its resets two days after the account's: its own
    /// weeks are covered on its own dates.
    func testAModelIsCoveredOnItsOwnDates() async throws {
        try await history(.claude, from: 0, to: 60 * day, plan: "pro", models: { t in
            [M(key: "m1", used: 10, reset: self.weeklyReset(t, shift: 2 * self.day))] })
        let found = try await look([], planNow: "pro", tool: .claude)
        let model = try XCTUnwrap(found.weeklyHistory.limits.first { $0.limit.model == "m1" })
        XCTAssertGreaterThanOrEqual(model.assessment.filter(\.covered).count, 7)
    }

    /// Case 8: an older 10 % on day 39.1 and a zero on day 44.8, both due day 45: the fall lies in
    /// nearly six unseen days, so the week is not covered and its upper bound is unknown.
    /// Review c2-2: a fall to 4 %, not to zero, leaves the same gap.
    func testAnOlderEarlyFallLeavesItsGapUnwatched() async throws {
        try await history(from: 53 * day, to: 60 * day)
        for after in [0.0, 4] {
            let weekly = olderEvery4h(from: 32, to: 39.1) + [old(44.8, after, reset: 45)]
                + olderEvery4h(from: 45.1, to: 52.9, used: { _ in after })
            let five = olderEvery4h(from: 32, to: 52.9, limit: .accountFiveHour, used: { _ in 5 })
            let found = try await look(weekly + five)
            let slot = try XCTUnwrap(found.weeklyHistory.completed.first { $0.period.start <= time(44.8 * day) && time(44.8 * day) < $0.period.end })
            XCTAssertFalse(slot.covered, "fall to \(after)")
            XCTAssertNil(slot.atMost, "fall to \(after)")
        }
    }

    /// Gap 1: one counted older weekly hit on day 41 and quiet new readings from day 43: not a fit.
    func testACountedOlderHitIsNoFit() async throws {
        try await history(from: 43 * day, to: 60 * day)
        let found = try await look([old(41, reset: 45)])
        XCTAssertNotEqual(found.conclusion, .fits)
    }

    // MARK: One timeline, claim by claim

    /// Full in an older reading on day 49 and still full, same window, at the first new readings
    /// on day 50: one event, dated day 49, seen by both sources and counted once.
    func testAnEventFullWhenNewReadingsTakeOverCountsOnce() async throws {
        for at in [50 * day, 50 * day + 4 * hour] {
            try await write(codex(five: L(5, at + 5 * hour), weekly: L(100, 52 * day), at: at), at: at)
        }
        try await history(from: 52.2 * day, to: 60 * day)
        let found = try await look([old(49, reset: 52)])
        let hits = found.weeklyHistory.completed.compactMap(\.hit)
        XCTAssertEqual(hits.map(\.at), [time(49 * day)], "not new again at day 50")
        XCTAssertEqual(hits.first?.claim, .counted)
        XCTAssertEqual(hits.first?.newReading, true)
        XCTAssertEqual(hits.first?.sources, [.kvotar])
        XCTAssertEqual(found.weeklyHistory.recentCountedHits, 1)
        XCTAssertNil(found.olderPattern, "one week is no pattern")
        // The new full readings closed access: a fact of its own beside the hit.
        let week = try XCTUnwrap(found.weeklyHistory.completed.first { $0.hit != nil })
        XCTAssertTrue(week.closedAccess)
        XCTAssertFalse(week.onCredits)
        XCTAssertFalse(week.rescued)
    }

    /// A Claude reading with no reset proves a dated hit but is in no provider week; the work
    /// answer stays on the record apart from every reading.
    func testAClaudeReadingWithNoResetIsADatedFactOnly() async throws {
        try await history(.claude, from: 50 * day, to: 60 * day, plan: "pro")
        let found = try await look([old(41, reset: nil, source: .claudeApp),
                                    old(45, reset: nil, source: .claudeApp)],
                                   planNow: "pro", tool: .claude, answer: .often)
        let hits = found.weeklyHistory.completed.compactMap(\.hit)
        XCTAssertFalse(hits.isEmpty)
        XCTAssertTrue(hits.allSatisfy { $0.claim == .noInterval })
        XCTAssertEqual(found.weeklyHistory.recentCountedHits, 0)
        XCTAssertNil(found.olderPattern)
        XCTAssertEqual(found.weeklyHistory.answer, .often)
        XCTAssertTrue(found.weeklyHistory.completed.allSatisfy { !$0.closedAccess && !$0.onCredits && !$0.rescued })
    }

    // MARK: The pattern

    func testThePattern() async throws {
        try await ground()
        var found = try await look([old(34, reset: 38), old(41, reset: 45)])
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
        let weeks = try XCTUnwrap(found.olderPattern).weeks
        XCTAssertEqual(weeks.map(\.at), [time(41 * day), time(34 * day)], "newest first")
        XCTAssertTrue(weeks.allSatisfy { $0.isOlderOnly && $0.sources == [.kvotar] })

        found = try await look([old(34, reset: 38), old(41, 99.9, reset: 45)])
        XCTAssertNil(found.olderPattern)
    }

    func testHowRecent() async throws {
        try await ground()
        // The fourth finished window runs from day 31; nothing names the window before it.
        var found = try await look([old(31, reset: 38), old(41, reset: 45)])
        XCTAssertEqual(found.olderPattern?.weeks.count, 2, "the fourth window's first second")
        found = try await look([old(31, reset: 38).moved(by: -1), old(41, reset: 45)])
        XCTAssertNil(found.olderPattern, "one second earlier: in no window")
    }

    /// An old and a new run-out in one window count once; with another window, two.
    func testOneWeekTwoSources() async throws {
        held = []
        try await ground()
        // A new run-out later in the old one's window.
        var t = 50.5 * day
        while t < 50.5 * day + 30 * minute {
            try await write(codex(five: L(5, t + 5 * hour), weekly: L(100, 52 * day), at: t), at: t)
            t += 5 * minute
        }
        var found = try await look([old(47, reset: 52), old(41, reset: 45)])
        let weeks = try XCTUnwrap(found.olderPattern).weeks
        XCTAssertEqual(weeks.count, 2)
        XCTAssertEqual(weeks[0].at, time(47 * day))
        XCTAssertEqual(weeks[0].sources, [.kvotar])
        let slot = try XCTUnwrap(found.weeklyHistory.completed.first { $0.hit?.at == time(47 * day) })
        XCTAssertEqual(slot.datedHits.map(\.newReading), [true],
                       "one deadline and no proven refill: the new run-out joins the older one")
        XCTAssertTrue(weeks[1].isOlderOnly)

        found = try await look([old(47, reset: 52)])
        XCTAssertNil(found.olderPattern, "without the other week")
    }

    /// One full meter across the edge of two Codex weeks is one run-out; two windows are two.
    func testOneFullMeterAcrossAWeeksEdge() async throws {
        try await ground()
        var found = try await look([old(37.9, reset: 38), old(39.2, reset: 45)])
        XCTAssertEqual(found.olderPattern?.weeks.count, 2)
        found = try await look([old(38.9, reset: 45), old(39.2, reset: 45)])
        XCTAssertNil(found.olderPattern)
    }

    func testFullSinceBeforeTheFourWeeks() async throws {
        try await ground()
        // Readings with no reset fall in the windows Kvotar recorded.
        var found = try await look([old(30, reset: nil), old(34, 3, reset: nil), old(35, reset: nil),
                                    old(40, 3, reset: nil), old(41, reset: nil)], windows: steadyWindows)
        XCTAssertEqual(found.olderPattern?.weeks.map(\.at), [time(41 * day), time(35 * day)])
        found = try await look([old(30, reset: nil), old(35, reset: nil), old(41, reset: nil)],
                               windows: steadyWindows)
        XCTAssertNil(found.olderPattern, "still full since day 30")
        // Age alone does not drop a reading: full since day 17.9, the run-out is not new on day 34.
        found = try await look([old(17.9, reset: nil), old(34, reset: nil), old(37, 3, reset: nil),
                                old(41, reset: nil)], windows: steadyWindows)
        XCTAssertNil(found.olderPattern)
        // With no window on record they fall in no week at all.
        found = try await look([old(30, reset: nil), old(34, 3, reset: nil), old(35, reset: nil),
                                old(40, 3, reset: nil), old(41, reset: nil)])
        XCTAssertNil(found.olderPattern, "no window dates")
    }

    /// A log that repeats an old figure: two resets a week apart are two run-outs; 100, 80, 100
    /// with one reset across an edge is one.
    func testARepeatedOldLogFigure() async throws {
        try await ground()
        var found = try await look([old(37, reset: 38), old(44, reset: 45)])
        XCTAssertEqual(found.olderPattern?.weeks.count, 2)
        found = try await look([old(38.5, reset: 45), old(38.8, 80, reset: 45), old(39.5, reset: 45)])
        XCTAssertNil(found.olderPattern)
    }

    func testAnExpiredReading() async throws {
        try await ground()
        var found = try await look([old(34, reset: 38), old(41, reset: 45)])
        XCTAssertEqual(found.olderPattern?.weeks.count, 2)
        found = try await look([old(38, reset: 38).moved(by: 90), old(41, reset: 45)])
        XCTAssertNil(found.olderPattern, "read 90 seconds after its weekly reset")
    }

    func testNoResetTime() async throws {
        try await ground()
        var found = try await look([old(34, reset: nil), old(37, 3, reset: nil), old(41, reset: nil)],
                                   windows: steadyWindows)
        XCTAssertEqual(found.olderPattern?.weeks.count, 2)
        found = try await look([old(34, reset: nil), old(41, reset: nil)], windows: steadyWindows)
        XCTAssertNil(found.olderPattern, "no reading between")
    }

    /// New readings alone are rule 3 as before; an older week of its own joins the same count.
    func testNewReadingsAlone() async throws {
        try await ground()
        try await weeklyRunOut(before: 52 * day)
        try await weeklyRunOut(before: 59 * day)
        var found = try await look([old(30, 20, reset: 31)])
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
        XCTAssertNil(found.olderPattern)
        found = try await look([old(41, reset: 45)])
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 3, ranOutWeeks: 3))
    }

    // MARK: The open Claude week

    /// An open hit can warn immediately but cannot establish recurring pressure.
    func testAnOpenWeekFullByAnOlderReading() async throws {
        try await history(.claude, from: 60 * day, to: 62 * day, plan: "pro")
        let found = try await look([old(59.5, reset: 66), old(50, reset: 52)], planNow: "pro",
                                   tool: .claude, asOf: 62 * day)
        XCTAssertNil(found.olderPattern)
        XCTAssertEqual(found.weeklyHistory.open?.earlierPeak?.percent, 100)
    }

    /// A marked open week leaves all four completed weeks in the recurrence test.
    func testAMarkedOpenWeekCannotDisplaceTheFourthClosedWeek() async throws {
        let open = 59 * day
        for (n, openUsed) in [89.0, 92.0].enumerated() {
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
            XCTAssertEqual(found.conclusion.rule, 3, "\(openUsed): the older and the new hit, one count")
            XCTAssertEqual(found.olderPattern?.weeks.map(\.isOlderOnly), [false, true])
        }
    }

    // MARK: Whose plan

    /// A keyed import showing Plus 23 days ago, two weeks full 17 and 9 days ago with no plan
    /// word, and the first Pro reading today: the person may have upgraded yesterday.
    func testAnUpgradeWhileClosed() async throws {
        try await history(from: 59.5 * day, to: 60 * day, plan: "pro")
        let full = [old(43, reset: 45), old(51, reset: 52)]
        var found = try await look(full, words: [(37, "plus")], planNow: "pro")
        XCTAssertNil(found.olderPattern)
        // Claim by claim: both readings come after a Pro word, with nothing else since.
        found = try await look(full, words: [(37, "plus"), (42, "pro")], planNow: "pro")
        XCTAssertEqual(found.olderPattern?.weeks.count, 2, "read after the Pro word")
        found = try await look(full, words: [(42, "pro")], planNow: "pro")
        XCTAssertEqual(found.olderPattern?.weeks.count, 2, "Pro throughout")
        found = try await look(full, words: [(42, "PRO")], planNow: "pro")
        XCTAssertEqual(found.olderPattern?.weeks.count, 2, "another spelling of the same row")
        // Age neither qualifies nor disqualifies: the last word before them is still Plus.
        found = try await look(full, words: [(15, "plus")], planNow: "pro")
        XCTAssertNil(found.olderPattern, "the last word before them names another plan")
        XCTAssertEqual(found.weeklyHistory.completed.compactMap(\.hit?.claim), [.otherTier, .otherTier],
                       "kept as dated facts of the earlier plan")
    }

    func testTradedNames() async throws {
        try await ground()
        let found = try await look([old(34, reset: 38), old(41, reset: 45)],
                                   words: [(33, "plus"), (36, "pro"), (40, "plus")])
        XCTAssertNil(found.olderPattern)
    }

    /// A settled change in the runs cuts off everything before it.
    func testASettledChangeCutsOff() async throws {
        try await history(from: 50 * day, to: 60 * day,
                          five: { $0 < 52 * day ? 5 : nil })
        let found = try await look([old(34, reset: 38), old(41, reset: 45)])
        XCTAssertFalse(found.plan.settled.isEmpty)
        XCTAssertNil(found.olderPattern)
    }

    // MARK: A clean current reading

    func testACleanCurrentReading() async throws {
        let full = [old(34, reset: 38), old(41, reset: 45)]
        var found = try await look(full)
        XCTAssertNil(found.olderPattern, "no run")

        try await ground()
        found = try await look(full)
        XCTAssertNotNil(found.olderPattern)
        found = try await look(full, planNow: nil)
        XCTAssertNil(found.olderPattern, "no plan word")

        let unidentified = AccountKey.unidentified
        try await history(from: 50 * day, to: 60 * day, account: unidentified)
        found = try await look(full, account: unidentified)
        XCTAssertNil(found.olderPattern, "account not identified")
    }

    func testADisputedLatestHour() async throws {
        try await ground()
        let other = PlanReading(source: .codexRateLimits, readAt: base + 60 * day + hour, word: "pro")
        try await write(codex(five: L(5, 61 * day), weekly: L(10, 66 * day), otherPlans: [other],
                              at: 60 * day + hour), at: 60 * day + hour)
        let found = try await look([old(34, reset: 38), old(41, reset: 45)], asOf: 60 * day + hour)
        XCTAssertEqual(found.conclusion.rule, 8)
        XCTAssertNil(found.olderPattern)
    }

    func testAMonthlyOnlyLatestReading() async throws {
        try await ground()
        let limit = MonthlyLimit(limitAmount: 1_000, usedAmount: 10, remainingPercent: 99,
                                 resetsAt: base + 70 * day)
        try await write(codex(monthly: limit, at: 60 * day + hour), at: 60 * day + hour)
        let found = try await look([old(34, reset: 38), old(41, reset: 45)], asOf: 60 * day + hour)
        XCTAssertNil(found.olderPattern)
    }

    func testAnOpenChange() async throws {
        try await ground()
        try await write(codex(five: L(5, 61 * day), weekly: L(10, 66 * day), plan: "prolite",
                              at: 60 * day + hour), at: 60 * day + hour)
        let found = try await look([old(34, reset: 38), old(41, reset: 45)], asOf: 60 * day + hour)
        XCTAssertNotNil(found.plan.pending)
        XCTAssertNil(found.olderPattern)
    }

    // MARK: Rules first, and the end

    /// A block ending within a day, in the open window, and two older hits: rule 3.
    func testABlockEndingWithinADay() async throws {
        // Windows reset on days 46.5, 53.5 and 60.5.
        try await history(from: 50 * day, to: 60 * day, shift: 1.5 * day)
        var t = 60 * day + 5 * minute
        while t <= 60 * day + 30 * minute {
            try await write(codex(five: L(20, 61 * day), weekly: L(100, 60 * day + 12 * hour), at: t), at: t)
            t += 5 * minute
        }
        let found = try await look([old(41, reset: 46.5), old(48, reset: 53.5)], asOf: 60 * day + 30 * minute)
        XCTAssertNotNil(found.block)
        XCTAssertEqual(found.conclusion.rule, 3)
        XCTAssertEqual(found.olderPattern?.weeks.count, 2)
    }

    /// Older hits are rule 3, which comes before a block days away and a tight answer.
    func testRuleThreeComesBeforeSixAndSeven() async throws {
        try await ground()
        var found = try await look([old(34, reset: 38), old(41, reset: 45)], answer: .often)
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))

        var t = 60 * day + 5 * minute
        while t <= 60 * day + 30 * minute {
            try await write(codex(five: L(20, 61 * day), weekly: L(100, 66 * day), at: t), at: t)
            t += 5 * minute
        }
        // The new run-out is in the open window: a warning of its own, not a third finished week.
        found = try await look([old(34, reset: 38), old(41, reset: 45)], asOf: 60 * day + 30 * minute)
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
        XCTAssertNotNil(found.block, "the block is still shown")
    }

    /// Two watched weeks change nothing: the older hits are still counted, once.
    func testTwoWatchedWeeksKeepTheCount() async throws {
        try await history(from: 43 * day, to: 60 * day)
        let found = try await look([old(34, reset: 38), old(41, reset: 45)].filter { $0.at < time(43 * day) })
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
    }
}

private extension EarlyLook.Older.Reading {
    func moved(by seconds: Int) -> Self {
        .init(at: at + seconds, percent: percent, reset: reset, source: source, noAccount: noAccount)
    }
}
