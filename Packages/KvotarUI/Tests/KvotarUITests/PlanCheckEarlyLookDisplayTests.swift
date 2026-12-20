import XCTest
import KvotarCore
@testable import KvotarUI

/// Older readings in the window (docs/spec/plan-check-v2.md, "Older records"): counted hits are
/// rule 3 with what older readings are named, and dated facts move nothing.
final class PlanCheckEarlyLookDisplayTests: XCTestCase {
    typealias F = PlanCheckFixtures

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    func testBusyOpenWeekDoesNotDisappearBehindAQuietHistory() throws {
        let recorder = F.Recorder(tool: .claude, account: F.claudeKey)
        recorder.history(plan: "pro", weekly: { $0 >= 59 * F.day ? 95 : 10 })
        let table = try PlanCheckTestTable.load()
        let result = recorder.evaluate(table: table)
        XCTAssertEqual(result.conclusion.rule, 16)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: result.asOf))
        XCTAssertEqual(panel.heading, "Your weekly limit is tight this week.")
        XCTAssertTrue(panel.sentences.first?.contains("95%") == true)
        XCTAssertNil(panel.request)
    }

    /// Review c2-2, known gap: an imported Plus hit on day 29 and quiet runs from day 32 is
    /// earlier pressure, with its date, never "This plan fits."
    func testAnImportedEarlierHitIsEarlierPressure() throws {
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(from: 32 * F.day, to: 60 * F.day)
        let table = try PlanCheckTestTable.load()
        let result = r.evaluate(asOf: 60 * F.day, table: table,
                                older: .init(readings: [F.old(29, reset: 31, source: .codexLog)],
                                             words: [F.word(0, "plus")], planNow: "plus"))
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + 60 * F.day))
        XCTAssertNotEqual(panel.heading, "This plan fits.")
        XCTAssertTrue(["No recent weekly pressure.", "No recent weekly hits recorded."].contains(panel.heading), panel.heading)
        XCTAssertTrue(panel.sentences.first?.hasPrefix("You reached the weekly limit on ") == true, panel.sentences.description)
    }

    func testShortLimitIsUsefulWithoutAnyWeeklyReadings() throws {
        let recorder = F.Recorder(tool: .codex, account: F.codexKey)
        recorder.write(recorder.codex(five: F.L(74, F.end + F.hour), at: F.end), at: F.end)
        let table = try PlanCheckTestTable.load()
        let result = recorder.evaluate(table: table)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: result.asOf))
        XCTAssertEqual(panel.heading, "Your highest 5-hour reading was 74%.")
        XCTAssertNil(panel.chart)
    }

    func testEarlierRunOutsStayVisibleAfterFourQuietWeeks() throws {
        let recorder = F.Recorder(tool: .codex, account: F.codexKey)
        recorder.history()
        recorder.weeklyRunOut(before: F.deadline(week: 5))
        recorder.weeklyRunOut(before: F.deadline(week: 6))
        let table = try PlanCheckTestTable.load()
        let result = recorder.evaluate(table: table)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: result.asOf))
        XCTAssertEqual(panel.heading, "No recent weekly pressure.")
        XCTAssertTrue(panel.sentences.first?.contains("Feb 1 and Feb 8") == true, panel.sentences.description)
        let rows = try XCTUnwrap(panel.limits.first { $0.limit == .accountWeekly }).bars
        XCTAssertEqual(rows.count, 8)
        XCTAssertEqual(rows.filter(\.ranOut).count, 2)
        XCTAssertNil(panel.request)
    }

    /// Start review 1: one short block beside weekly hits in weeks five to eight. The older hit
    /// dates replace the rule 15 heading, and the block stays as a second fact.
    func testAShortBlockKeepsTheEarlierHitDates() throws {
        let recorder = F.Recorder(tool: .codex, account: F.codexKey)
        recorder.history()
        recorder.weeklyRunOut(before: F.deadline(week: 5))
        recorder.weeklyRunOut(before: F.deadline(week: 6))
        recorder.fiveHourStop(at: F.end - 10 * F.day, minutes: 30)
        let table = try PlanCheckTestTable.load()
        let result = recorder.evaluate(table: table)
        XCTAssertEqual(result.conclusion, .fits)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: result.asOf))
        XCTAssertEqual(panel.heading, "No recent weekly pressure.")
        XCTAssertEqual(panel.sentences, ["You reached the weekly limit on Feb 1 and Feb 8.",
                                         "Kvotar also recorded one short block."])
    }

    /// Start review 2: a model limit that ran out in weeks five to eight is a comparable hit:
    /// never "This plan fits. Kvotar recorded no blocks or tight weeks."
    func testAnEarlierModelRunOutIsNamedWithItsDates() throws {
        let recorder = F.Recorder(tool: .codex, account: F.codexKey)
        let deadlines = [F.deadline(week: 5), F.deadline(week: 6)]
        recorder.history(every: F.hour, models: { t in
            let full = deadlines.contains { $0 - 9 * F.hour <= t && t < $0 }
            return [("Fable", F.L(full ? 100 : 10, recorder.weeklyReset(t)))]
        })
        let table = try PlanCheckTestTable.load()
        let result = recorder.evaluate(table: table)
        XCTAssertEqual(result.conclusion, .fits)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: result.asOf))
        XCTAssertEqual(panel.heading, "No recent pressure.")
        XCTAssertEqual(panel.sentences, ["You reached the Fable weekly limit on Feb 1 and Feb 8.",
                                         "The last 4 weeks stayed below every limit."])
    }

    /// Every sentence of the panel, Why's facts included.
    private func said(_ panel: PlanCheckPanel) -> [String] { [panel.heading] + panel.sentences + panel.why.facts }

    /// Final review 2, Must 2: Fable hits on Feb 1 and Feb 8 and a 30-minute block ten days ago.
    /// The 5-hour bar shows 100%, so nothing says every limit stayed below; the dates and the
    /// block are kept.
    func testARecentBlockIsNeverEveryLimitStayingBelow() throws {
        let recorder = F.Recorder(tool: .codex, account: F.codexKey)
        let deadlines = [F.deadline(week: 5), F.deadline(week: 6)]
        recorder.history(every: F.hour, models: { t in
            let full = deadlines.contains { $0 - 9 * F.hour <= t && t < $0 }
            return [("Fable", F.L(full ? 100 : 10, recorder.weeklyReset(t)))]
        })
        recorder.fiveHourStop(at: F.end - 10 * F.day, minutes: 30)
        let table = try PlanCheckTestTable.load()
        let result = recorder.evaluate(table: table)
        XCTAssertEqual(result.conclusion, .fits)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: result.asOf))
        XCTAssertTrue(panel.limits.first { $0.limit == .accountFiveHour }?.bars.contains(where: \.ranOut) == true)
        XCTAssertNotEqual(panel.heading, "No recent pressure.")
        XCTAssertFalse(said(panel).contains { $0.contains("stayed below every limit") }, "\(said(panel))")
        XCTAssertEqual(panel.sentences.first, "You reached the Fable weekly limit on Feb 1 and Feb 8.")
        XCTAssertTrue(said(panel).contains("Kvotar also recorded one short block."), "\(said(panel))")
    }

    /// Final review 2, Must 2: the same Fable hits, and a 16-hour gap in Fable's readings alone
    /// up to a weekly reset in the recent weeks. Fable's own coverage is checked: the gap is
    /// named, nothing stayed below.
    func testAGapInOneLimitIsNamed() throws {
        let recorder = F.Recorder(tool: .codex, account: F.codexKey)
        let deadlines = [F.deadline(week: 5), F.deadline(week: 6)]
        let gap = F.deadline(week: 2) - 16 * F.hour
        recorder.history(every: F.hour, models: { t in
            if gap <= t && t < gap + 16 * F.hour { return [] }
            let full = deadlines.contains { $0 - 9 * F.hour <= t && t < $0 }
            return [("Fable", F.L(full ? 100 : 10, recorder.weeklyReset(t)))]
        })
        let table = try PlanCheckTestTable.load()
        let result = recorder.evaluate(table: table)
        XCTAssertEqual(result.conclusion, .fits)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: result.asOf))
        XCTAssertEqual(panel.heading, "No recent hits recorded.")
        XCTAssertFalse(said(panel).contains { $0.contains("stayed below") }, "\(said(panel))")
        XCTAssertEqual(panel.sentences, ["You reached the Fable weekly limit on Feb 1 and Feb 8.",
                                         "Gaps in your Fable weekly limit’s last 4 weeks could hide higher usage."])
    }

    /// Final review 2, Must 4: quiet Codex Plus weeks and one 30-minute 5-hour stop 36 days ago.
    /// A counted short hit in weeks five to eight gives its date: never "This plan fits." or "no blocks".
    func testAnEarlierShortHitGivesItsDate() throws {
        let recorder = F.Recorder(tool: .codex, account: F.codexKey)
        recorder.history()
        recorder.fiveHourStop(at: F.end - 36 * F.day, minutes: 30)
        let table = try PlanCheckTestTable.load()
        let result = recorder.evaluate(table: table)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: result.asOf))
        XCTAssertNotEqual(panel.heading, "This plan fits.")
        XCTAssertFalse(said(panel).contains { $0.contains("no blocks") }, "\(said(panel))")
        XCTAssertTrue(panel.sentences.first?.hasPrefix("You reached the 5-hour limit on ") == true, panel.sentences.description)
    }

    /// Ruling 20: Kvotar’s first readings on day 53 at 0%; 90% on day 54, a refill to 0 on day 55
    /// that keeps the window's deadline, then 30%. The window's bar is "≥120%", so the heading
    /// says that figure and why, not only the highest reading. (A reset that moves the deadline
    /// ends the Codex window instead: docs/spec/plan-check-v2.md, "Weeks".)
    func testUseAcrossAResetIsTheHeadingsFigure() throws {
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        var t = 53 * F.day
        while t <= 60 * F.day {
            let used = t < 54 * F.day ? 0.0 : t < 55 * F.day ? 90 : t < 56 * F.day ? 0 : t < 59 * F.day ? 30 : 5
            let reset = t < 59 * F.day ? 59 * F.day : 66 * F.day
            r.write(r.codex(five: F.L(5, t + 5 * F.hour), weekly: F.L(used, reset), at: t), at: t)
            t += 4 * F.hour
        }
        let table = try PlanCheckTestTable.load()
        let result = r.evaluate(asOf: 60 * F.day, table: table)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + 60 * F.day))
        let bars = try XCTUnwrap(panel.limits.first { $0.limit == .accountWeekly }).bars
        XCTAssertTrue(bars.contains { $0.short == "≥120%" }, "\(bars.map(\.short))")
        XCTAssertFalse(panel.heading.contains("reading"), panel.heading)
        // Ruling 24: the figure moves to the line below the heading.
        XCTAssertEqual(panel.heading, "One weekly allowance wasn’t enough.")
        let first = try XCTUnwrap(panel.sentences.first)
        XCTAssertTrue(first.hasPrefix("In the week ending ") && first.hasSuffix(
            ", you used at least 120% of one weekly allowance across a reset."), first)
        // c6-2: the advice stands apart from the evidence, beside Compare plans.
        XCTAssertEqual(panel.sentences.count, 1, "\(panel.sentences)")
        XCTAssertEqual(panel.compareLead, "If limits delayed your work, try a larger allowance in Compare plans.")
        XCTAssertFalse(panel.sentences.contains { $0.hasPrefix("You have readings in") }, "the evidence line says it")
    }

    /// Ruling 24: a minimum shown as 100% never carries "wasn’t enough": 70%, a refill to 0 that
    /// keeps the deadline, then 30.4% is at least 100.4%, shown as 100%.
    func testAMinimumShownAsOneHundredIsNotCalledTooLittle() throws {
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        var t = 53 * F.day
        while t <= 60 * F.day {
            let used = t < 54 * F.day ? 0.0 : t < 55 * F.day ? 70 : t < 56 * F.day ? 0 : t < 59 * F.day ? 30.4 : 5
            let reset = t < 59 * F.day ? 59 * F.day : 66 * F.day
            r.write(r.codex(five: F.L(5, t + 5 * F.hour), weekly: F.L(used, reset), at: t), at: t)
            t += 4 * F.hour
        }
        let table = try PlanCheckTestTable.load()
        let result = r.evaluate(asOf: 60 * F.day, table: table)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + 60 * F.day))
        let bars = try XCTUnwrap(panel.limits.first { $0.limit == .accountWeekly }).bars
        XCTAssertTrue(bars.contains { $0.short == "≥100%" }, "\(bars.map(\.short))")
        XCTAssertNotEqual(panel.heading, "One weekly allowance wasn’t enough.")
    }

    /// Older hits counted in their period are rule 3 (ruling 5): its heading, with what older
    /// readings are under `How Kvotar decided this`.
    func testOlderHitsMakeRuleThree() throws {
        let look = try PlanCheckTestTable.fixture("early-look").panel
        XCTAssertEqual(look.heading, "Your weekly limit keeps running out.")
        XCTAssertEqual(look.sentences.first, "It ran out in 3 of the last 4 weeks.")
        XCTAssertTrue(look.why.notes.contains(
            "Older readings can’t show whether you were blocked, and don’t show every plan change."), "\(look.why.notes)")
        XCTAssertTrue(look.why.dated.contains { $0.value == "100% used · older reading" })

        // The Claude desktop app's readings carry no reset: dated facts only, in no provider week
        // (docs/spec/plan-check-v2.md, "Older records"), so no rule 3 and no note about them.
        let claude = try PlanCheckTestTable.fixture("early-look-claude").panel
        XCTAssertNotEqual(claude.heading, "Your weekly limit keeps running out.")
        XCTAssertFalse(claude.why.notes.contains { $0.contains("Claude desktop app") })
    }

    /// Where readings came from, and rows with no account, are named.
    func testWhyNamesTheSources() throws {
        let why = try PlanCheckTestTable.fixture("early-look-why").panel.why
        XCTAssertEqual(why.dated.filter { $0.value.hasSuffix("older reading") }.map(\.label),
                       ["Feb 25 · Weekly", "Feb 18 · Weekly"])
        XCTAssertTrue(why.notes.contains("Some readings are from before this version of Kvotar, some from Codex’s own records on this Mac."))
        XCTAssertTrue(why.notes.contains("Some are from before Kvotar told accounts apart. They are counted as this account’s."))
    }

    /// Updated on the first run's day with older rows four and eleven days before: the only line
    /// with that day dates Kvotar's checking, never the readings.
    func testNoLineDatesTheReadingsStart() throws {
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(from: 50 * F.day, to: 60 * F.day)
        let result = r.evaluate(asOf: 60 * F.day, table: try PlanCheckTestTable.load(),
                                older: .init(readings: [F.old(46.5, reset: 52), F.old(39.5, reset: 45)],
                                             words: [F.word(0, "plus")], planNow: "plus"))
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: try PlanCheckTestTable.load(),
                                                                  now: F.base + 60 * F.day))
        let why = panel.why
        var lines: [String] = [panel.heading, why.rule]
        lines += panel.sentences
        lines += why.facts
        lines += why.dated.map { "\($0.label) \($0.value)" }
        lines += why.coverage
        lines += why.notes
        XCTAssertTrue(lines.filter { $0.contains("Mar 6") }.allSatisfy { $0 == "Kvotar started checking coverage on Mar 6." },
                      "\(lines)")
        XCTAssertEqual(why.dated.map(\.label), ["Mar 2 · Weekly", "Feb 23 · Weekly"])
        XCTAssertFalse(lines.contains { $0.contains("start on") || $0.contains("readings start") })
    }

    /// Codex full from day 45 (reset 47) and day 52 (reset 54); Kvotar updated at day 53.25 while
    /// the second meter is still full, below 100 % after the reset. The new runs alone start a
    /// run-out in the latest week; Why names only the two weeks the combined readings give, and
    /// says nothing else of the new readings' run-outs.
    func testARunOutAcrossTheUpdateIsCountedOnce() throws {
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        var t = 53.25 * F.day
        while t < 54 * F.day {
            r.write(r.codex(five: F.L(20, t + 5 * F.hour), weekly: F.L(100, 54 * F.day), at: t), at: t)
            t += 30 * F.minute
        }
        r.history(from: 54 * F.day + F.hour, to: 60 * F.day)
        let table = try PlanCheckTestTable.load()
        let result = r.evaluate(asOf: 60 * F.day, table: table,
                                older: .init(readings: [F.old(45, reset: 47), F.old(52, reset: 54)],
                                             words: [F.word(0, "plus")], planNow: "plus"))
        XCTAssertEqual(result.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table,
                                                                  now: F.base + 60 * F.day))
        // Out of the weeks counted, as the evidence line says (`2 of 3 weeks`), never a fixed four.
        XCTAssertEqual(panel.basis, "Weekly readings · 2 of 3 weeks · Feb 24–Mar 15")
        XCTAssertEqual(panel.sentences.first, "It ran out in 2 of the last 3 weeks.")
        XCTAssertEqual(panel.why.dated.filter { $0.value.hasSuffix("older reading") }.map(\.label),
                       ["Mar 1 · Weekly"], "the meter still full at the update is the older event, once")
    }

    /// Dated facts move nothing: older readings of another plan, added to every fixture, leave
    /// every result as it was.
    func testNothingElseMoves() throws {
        let table = try PlanCheckTestTable.load()
        let readings = stride(from: 0.0, through: 70, by: 2).map { F.old($0, reset: nil) }
        for name in F.names {
            let plain = try XCTUnwrap(F.fixture(name, table: table, older: .init(planNow: nil)), name).result
            let other = EarlyLook.Older(readings: readings, words: [.init(at: Int((F.base + 71 * F.day).timeIntervalSince1970), word: "pro")],
                                        planNow: "plus")
            let added = try XCTUnwrap(F.fixture(name, table: table, older: other), name).result
            XCTAssertEqual(added.conclusion, plain.conclusion, name)
            XCTAssertEqual(added.evidence, plain.evidence, name)
            XCTAssertEqual(added.action, plain.action, name)
            XCTAssertEqual(added.lineKey, plain.lineKey, name)
            XCTAssertEqual(added.state, plain.state, name)
            XCTAssertEqual(added.recheckAt, plain.recheckAt, name)
            XCTAssertEqual(added.hidden, plain.hidden, name)
        }
    }
}
