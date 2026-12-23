import XCTest
import SwiftUI
import KvotarCore
@testable import KvotarUI

/// The window's parts beside the conclusion (docs/spec/plan-check-v2.md, "The user journey"): the
/// dates, the assumption, who pays, every limit with its weeks, a week's details and the question
/// about resets, from synthetic histories run through the real rules.
final class PlanCheckWindowDisplayTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private func fixture(_ name: String, choices: [PlanCheckChoice] = []) throws -> PlanCheckFixtures.Fixture {
        try XCTUnwrap(PlanCheckFixtures.fixture(name, table: PlanCheckTestTable.load(), choices: choices), name)
    }

    private func day(_ t: Int) -> String { Fmt.monthDay(Date(timeIntervalSince1970: TimeInterval(t))) }

    private func row(_ panel: PlanCheckPanel, _ name: String) throws -> PlanCheckPanel.LimitRow {
        try XCTUnwrap(panel.limits.first { $0.name == name }, "\(panel.limits.map(\.name))")
    }

    // MARK: 1. The opening view

    /// Ruling 13: older readings under a bare `max`, Max confirmed now, are counted and said once.
    func testTheAssumedPlanIsSaidOnceBesideTheResult() throws {
        let f = try fixture("claude-max-model")
        XCTAssertEqual(f.panel.heading, "Your Fable weekly limit keeps running out.")
        XCTAssertEqual(f.panel.assumes, "Assumes you were on Claude Max the whole time.")
        XCTAssertEqual(try row(f.panel, "Fable weekly").filled,
                       "Reached 100% in 2 of 2 weeks with readings; 6 of the 8 had none.")
        XCTAssertNil(try fixture("company-paid").panel.assumes)
        XCTAssertNil(try fixture("max").panel.assumes, "Max confirmed, nothing older assumed")
    }

    /// The dates the conclusion rests on: the eight weeks with the count that has readings, or a
    /// 5-hour rule's 30 days; none where the sentences give them.
    func testTheDatesTheConclusionRestsOn() throws {
        for (name, all) in [("company-paid", "All 8 weeks"), ("codex-two-weeks", "Both weeks")] {
            let f = try fixture(name)
            let weeks = f.result.weeklyHistory.assessment
            let span = "\(day(weeks.last!.period.start))–\(day(weeks.first!.period.end - 1))"
            XCTAssertEqual(f.panel.basis, "Weekly readings · \(all) · \(span)", name)
        }
        let five = try fixture("five-hour-you-pay")
        let now = Int(five.result.asOf.timeIntervalSince1970)
        XCTAssertEqual(five.panel.basis, "5-hour readings · Last 30 days · \(day(now - 30 * 86_400))–\(day(now))")
        XCTAssertNil(try fixture("blocked-now").panel.basis)
        let first = try fixture("first-days").panel
        XCTAssertEqual(first.heading, "This week’s highest reading was 12%.")
        XCTAssertEqual(first.basis, "Weekly readings · This week so far · from \(day(at(59)))", "no completed week has readings, so none is named")
    }

    /// A recorded history run through the real rules, at `asOf` days.
    private func recorded(_ tool: Tool = .claude, asOf: Double = 63, state: PlanCheckState = .init(),
                          older: EarlyLook.Older? = nil,
                          _ write: (PlanCheckFixtures.Recorder) -> Void) throws -> PlanCheckFixtures.Fixture {
        let table = try PlanCheckTestTable.load()
        let r = PlanCheckFixtures.Recorder(tool: tool, account: AccountKey(rawValue: "\(tool.rawValue):synthetic-c32"))
        write(r)
        let result = r.evaluate(asOf: asOf * 86_400, table: table, state: state, older: older)
        return .init(name: "recorded", result: result,
                     context: .init(email: "ana@example.com", identified: true, planBadge: nil, table: table,
                                    now: PlanCheckFixtures.base + asOf * 86_400))
    }

    private func at(_ days: Double) -> Int { Int(PlanCheckFixtures.base.timeIntervalSince1970 + days * 86_400) }

    /// Final review 5: Max confirmed and read from day 38 at 10% weekly and 5% short; older
    /// weeks under a bare `max` reached 16% and 10%. The heading and Why give the same highs as
    /// the rows, on the assumption, which stays said.
    func testTheHighestUseIsTheRowsHighest() throws {
        var readings: [EarlyLook.Older.Reading] = []
        var d = 0.0
        while d < 38 {
            let t = d * 86_400
            let r = PlanCheckFixtures.Recorder(tool: .claude, account: AccountKey(rawValue: "claude:synthetic-c32"))
            readings.append(.init(at: at(d), percent: 16, reset: at(r.weeklyReset(t) / 86_400), source: .kvotar))
            readings.append(.init(at: at(d), percent: 10, reset: at(d + 5.0 / 24), source: .kvotar,
                                  limit: .accountFiveHour))
            d += 4.0 / 24
        }
        let f = try recorded(older: .init(readings: readings, words: [PlanCheckFixtures.word(0, "max")], planNow: "max")) { r in
            r.history(from: 38 * 86_400, plan: "max", tier: "default_claude_max_5x")
        }
        guard case .roomToSpare = f.result.conclusion else { return XCTFail("\(f.result.conclusion)") }
        XCTAssertEqual(try row(f.panel, "Weekly").busiest?.hasPrefix("Highest single reading · 16% · "), true)
        XCTAssertTrue(f.panel.sentences.contains("The highest recorded use was 16% of the weekly limit."), "\(f.panel.sentences)")
        XCTAssertTrue(f.panel.why.facts.contains("Weekly limit: at most 16% used."), "\(f.panel.why.facts)")
        XCTAssertTrue(f.panel.why.facts.contains("5-hour limit: at most 10% used."), "\(f.panel.why.facts)")
        XCTAssertEqual(f.panel.assumes, "Assumes you were on Claude Max the whole time.")
    }

    /// A model's rule rests on that model's own weeks. Fable first reported on day
    /// 39, its deadline three days after the account's, full on days 42 and 49; the account's
    /// weekly limit read in all eight weeks.
    func testTheDatesAreTheDecidingLimits() throws {
        let fable = PlanCheckLimit(slot: "secondary", model: "Fable", seconds: 604_800)
        let f = try recorded { r in
            r.history(plan: "max", tier: "default_claude_max_5x", models: { t in
                guard t >= 39 * 86_400 else { return [] }
                let full = (42 * 86_400..<(42 * 86_400 + 3_600)).contains(t) || (49 * 86_400..<(49 * 86_400 + 3_600)).contains(t)
                return [("Fable", .init(full ? 100 : 20, r.weeklyReset(t - 3 * 86_400) + 3 * 86_400))]
            })
        }
        XCTAssertEqual(f.panel.heading, "Your Fable weekly limit keeps running out.")
        let weeks = try XCTUnwrap(f.result.weeklyHistory.record(fable)).assessment
        XCTAssertEqual(weeks.first?.period.end, at(62), "Fable's own weeks end three days after the account's")
        XCTAssertEqual(f.panel.basis, "Fable weekly readings · 4 of 8 weeks · \(day(at(6)))–\(day(at(62) - 1))")
    }

    /// A heading about the week still open rests on that week, and the completed
    /// weeks before it are named apart.
    func testTheOpenWeeksHeadingRestsOnThatWeek() throws {
        let f = try recorded { r in
            r.history(from: 49 * 86_400, plan: "pro", weekly: { $0 >= 60 * 86_400 ? 96 : 10 })
        }
        XCTAssertEqual(f.panel.heading, "Your weekly limit is tight this week.")
        XCTAssertEqual(f.panel.basis, "Weekly readings · This week so far · from \(day(at(59))) · "
                       + "Earlier weeks: 2 of 8 with readings, \(day(at(3)))–\(day(at(59) - 1))")
    }

    /// `Compare plans` beside the suggestion, unless the suggestion's own button opens it.
    func testComparePlansIsOfferedOnce() throws {
        XCTAssertNil(try fixture("compare-max").panel.compare, "Consider downgrading: the suggestion's button opens it")
        XCTAssertEqual(try fixture("room-to-spare").panel.compare, "Compare plans", "under Keep, the one button")
        let aside = try fixture("old-not-now").panel
        XCTAssertNotNil(aside.comparison)
        XCTAssertEqual(aside.compare, "Compare plans")
    }

    // MARK: 2. Who pays

    func testThePayerIsVisibleAndEditable() throws {
        let company = try fixture("company-paid").panel.identity.payerChoice
        XCTAssertEqual(company.prompt, "Who pays for this plan?")
        XCTAssertEqual(company.options.map(\.label), ["I pay", "My company"])
        XCTAssertEqual(company.chosen, .company)
        let assumed = try fixture("room-to-spare").panel.identity.payerChoice
        XCTAssertEqual(assumed.options.map(\.label), ["I pay", "My company"])
        XCTAssertEqual(assumed.assumed, "Assumed from plan")
        XCTAssertEqual(assumed.chosen, .developer)
    }

    /// Changing who pays reads again and changes the advice; the limits, weeks and dates stay.
    func testChangingThePayerChangesOnlyWhatDependsOnIt() throws {
        let company = try fixture("company-paid").panel
        let mine = try fixture("company-paid", choices: [.payer(.developer)]).panel
        XCTAssertEqual(mine.limits, company.limits)
        XCTAssertEqual(mine.basis, company.basis)
        XCTAssertEqual(mine.heading, company.heading)
        XCTAssertNotEqual(mine.advice, company.advice)
        XCTAssertEqual(mine.identity.payerChoice.chosen, .developer)
    }

    // MARK: 3. Limits and weeks

    /// Every reported limit has a row, quiet ones included, each with the eight weeks and the open
    /// one apart; a tool with nothing read has none, and no bars.
    func testEveryReportedLimitHasARow() throws {
        let claude = try fixture("claude-max-model").panel
        XCTAssertEqual(claude.limits.map(\.name), ["Fable weekly", "5-hour", "Weekly"], "the deciding limit first")
        for r in claude.limits {
            XCTAssertEqual(r.bars.count, 8, r.name)
            XCTAssertEqual(r.open?.label, "This week", r.name)
        }
        XCTAssertEqual(try row(claude, "Weekly").window, "7-day window")
        XCTAssertEqual(try row(claude, "5-hour").window, "5-hour window")
        XCTAssertEqual(try row(fixture("company-paid").panel, "Weekly").open?.label, "This week",
                       "the Codex window open now, as in the menu bar")
        XCTAssertTrue(try fixture("nothing-read").panel.limits.isEmpty)
        let quiet = try row(fixture("company-paid").panel, "5-hour")
        XCTAssertEqual(quiet.busiest, "Highest single reading · 5% · week ending \(quiet.bars.last!.label)")
        XCTAssertEqual(quiet.filled, "Didn’t reach 100% in any of the 8 weeks.")
        let full = try row(fixture("company-paid").panel, "Weekly")
        XCTAssertEqual(full.filled, "Reached 100% in 2 of 8 weeks.")
        XCTAssertEqual(full.bars.filter(\.ranOut).count, 2)
    }

    /// A missing week keeps its place, has no percentage and can't be opened, and says why. Codex
    /// has no window before its first reading, so only the windows read are shown.
    func testAMissingWeekIsAGap() throws {
        let two = try row(fixture("codex-two-weeks").panel, "Weekly")
        XCTAssertEqual(two.filled, "Kvotar recorded no reading at 100% in the 2 weeks.",
                       "one of the two is partly covered")
        XCTAssertEqual(two.coverage, "1 week partly covered.")
        XCTAssertEqual(two.bars.count, 2)
        for bar in try row(fixture("claude-max-model").panel, "Weekly").bars.prefix(5) {
            XCTAssertNil(bar.percent)
            XCTAssertNil(bar.detail)
            XCTAssertEqual(bar.short, "")
            XCTAssertEqual(bar.spoken, "Week to \(bar.label): before Kvotar’s records.")
        }
        XCTAssertEqual(try row(fixture("first-days").panel, "Weekly").filled,
                       "No completed week since Kvotar’s first reading.")
        let other = try fixture("older-peak-other-plan").panel
        XCTAssertTrue(try row(other, "5-hour").bars.contains { $0.spoken.hasSuffix(": not reported.") })
        // Codex: the unread weeks between the older window and the readings are no window, but a
        // gap said in the week after it.
        let otherWeekly = try row(other, "Weekly")
        XCTAssertTrue(otherWeekly.bars.contains { bar in
            bar.detail?.lines.contains { $0.hasPrefix("No reading in the ") && $0.hasSuffix(" before this window.") } == true
        }, "\(otherWeekly.bars.map { $0.detail?.lines ?? [] })")
    }

    /// An older reading's bar is drawn as earlier, and its week says whose plan it was.
    func testEarlierBarsAreMarked() throws {
        let fable = try row(fixture("claude-max-model").panel, "Fable weekly")
        let earlier = try XCTUnwrap(fable.bars.first(where: \.earlier))
        XCTAssertTrue(earlier.ranOut)
        XCTAssertEqual(fable.key, "Lighter bars are earlier readings.")
        XCTAssertTrue(try XCTUnwrap(earlier.detail).lines.contains("Kvotar assumes it was on your current plan."))
        let other = try row(fixture("older-peak-other-plan").panel, "Weekly")
        let otherBar = try XCTUnwrap(other.bars.first(where: \.earlier))
        XCTAssertTrue(try XCTUnwrap(otherBar.detail).lines.contains("That reading was on another plan."))
        XCTAssertNil(try row(fixture("company-paid").panel, "Weekly").key)
    }

    /// Use proven across resets above the highest reading is a lower bound, `at least`, and only
    /// of a weekly allowance: never a sum of 5-hour windows.
    func testALowerBoundSaysAtLeast() throws {
        let panel = try fixture("ran-out-once").panel
        let weekly = try XCTUnwrap(try row(panel, "Weekly").bars.last)
        XCTAssertTrue(weekly.short.hasPrefix("≥"), weekly.short)
        XCTAssertTrue(weekly.spoken.contains(": at least "), weekly.spoken)
        XCTAssertTrue(try XCTUnwrap(weekly.detail).lines.contains {
            $0.hasPrefix("Without the reset, this week would have needed at least ")
        })
        let five = try XCTUnwrap(try row(panel, "5-hour").bars.last)
        XCTAssertFalse(five.short.hasPrefix("≥"))
    }

    // MARK: 4. A week's details

    func testAWeeksDetails() throws {
        let full = try row(fixture("company-paid").panel, "Weekly")
        let newest = try XCTUnwrap(full.bars.last?.detail)
        XCTAssertEqual(newest.title, "Weekly · week to \(full.bars.last!.label)")
        XCTAssertTrue(newest.lines.contains { $0.hasPrefix("Highest reading: 100% on ") })
        XCTAssertTrue(newest.lines.contains { $0.hasPrefix("It reached 100% on ") })
        XCTAssertEqual(newest.lines.last, "Readings cover the whole week.")
        let open = try XCTUnwrap(try row(fixture("first-days").panel, "Weekly").open?.detail)
        XCTAssertEqual(open.title, "Weekly · this week")
        XCTAssertEqual(open.lines.last, "This week is still in progress.")
        let partly = try XCTUnwrap(try row(fixture("codex-two-weeks").panel, "Weekly").bars.first { $0.detail != nil }?.detail)
        XCTAssertEqual(partly.lines.last, "Readings don’t cover the whole week, so use may have been higher.")
    }

    private func dateTime(_ t: Int) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(t))
        return "\(Fmt.monthDay(d)), \(Fmt.clock(d))"
    }

    /// A reading taken past its own deadline is never the highest or the last.
    /// Claude Pro read 98 % two minutes before a weekly reset, then 100 % with that old reset 30
    /// seconds after it, then 2 % in the new week.
    func testAReadingPastItsDeadlineIsNotTheHighest() throws {
        let b = PlanCheckFixtures.deadline(week: 1)
        let f = try recorded { r in
            r.history(plan: "pro", skip: { t in t > b - 300 && t < b + 3_600 })
            r.write(r.claude(five: .init(5, b + 18_000), weekly: .init(98, b), at: b - 120), at: b - 120)
            r.write(r.claude(five: .init(5, b + 18_000), weekly: .init(100, b), at: b + 30), at: b + 30)
            r.write(r.claude(five: .init(5, b + 18_000), weekly: .init(2, b + 7 * 86_400), at: b + 600), at: b + 600)
        }
        let weekly = try row(f.panel, "Weekly")
        let bar = try XCTUnwrap(weekly.bars.first { $0.period.start <= at(b / 86_400) + 30 && at(b / 86_400) + 30 < $0.period.end })
        XCTAssertEqual(bar.short, "10%")
        let lines = try XCTUnwrap(bar.detail).lines
        XCTAssertTrue(lines.first?.hasPrefix("Highest reading: 10% on ") == true, "\(lines)")
        XCTAssertFalse(lines.contains { $0.contains("100%") }, "\(lines)")
    }

    /// A counted older reading above every new one is the week's highest, at its
    /// own time; the last reading is the last usable new one. Fable full on day 47 under a bare
    /// `max`, Max confirmed now, the new Fable readings at 20 %.
    func testACountedOlderPeakIsTheHighestReading() throws {
        let f = try fixture("claude-max-model")
        let fable = try row(f.panel, "Fable weekly")
        let bar = try XCTUnwrap(fable.bars.first { $0.earlier })
        XCTAssertEqual(bar.short, "100%")
        let lines = try XCTUnwrap(bar.detail).lines
        XCTAssertEqual(lines.first, "Highest reading: 100% on \(dateTime(at(47))), an earlier reading.")
        XCTAssertTrue(lines.contains("Kvotar assumes it was on your current plan."), "\(lines)")
        XCTAssertFalse(lines.contains { $0.hasPrefix("An earlier reading reached") }, "said once: \(lines)")
        XCTAssertTrue(lines.contains { $0.hasPrefix("Last reading: 20% on ") }, "\(lines)")
    }

    /// Why counts and dates the same model weeks as the heading, the counted
    /// older hit included (ruling 13).
    func testWhyCountsTheModelWeeksTheHeadingCounts() throws {
        let f = try fixture("claude-max-model")
        XCTAssertEqual(f.panel.heading, "Your Fable weekly limit keeps running out.")
        XCTAssertEqual(f.panel.sentences.first, "It reached 100% in 2 of the last 4 weeks.")
        let why = f.panel.why
        XCTAssertTrue(why.facts.contains("Fable reached its weekly limit in 2 of the last 4 weeks."), "\(why.facts)")
        XCTAssertFalse(why.facts.contains { $0.contains("in 1 of the last 4") }, "\(why.facts)")
        let fableRows = why.dated.filter { $0.label.hasSuffix("Fable weekly") }
        XCTAssertEqual(fableRows.map(\.label).last, "\(day(at(47))) · Fable weekly", "newest first")
        XCTAssertEqual(fableRows.map(\.value), ["100% used", "100% used · older reading"])
    }

    /// A closure left out because its hour's plan answers disagree is said so,
    /// never as one on an earlier plan. Plus throughout, with one `pro` answer in the hour of a
    /// weekly block.
    func testAClosureInAnUnclearHourIsNotAnEarlierPlans() throws {
        let d = PlanCheckFixtures.deadline(week: 1)
        let f = try recorded(.codex) { r in
            r.history(skip: { t in t > d - 3_600 && t < d })
            var t = d - 30 * 60
            while t < d {
                r.write(r.codex(five: .init(5, t + 18_000), weekly: .init(100, d), plan: t == d - 15 * 60 ? "pro" : "plus",
                                at: t), at: t)
                t += 300
            }
        }
        let week = try XCTUnwrap(f.result.weeklyHistory.completed.first { $0.period.start <= Int(PlanCheckFixtures.base.timeIntervalSince1970 + d) - 60 && Int(PlanCheckFixtures.base.timeIntervalSince1970 + d) - 60 < $0.period.end })
        XCTAssertTrue(week.earlierClosedAccess)
        XCTAssertEqual(week.earlierClosedWhy, .planUnclear)
        let bar = try XCTUnwrap(try row(f.panel, "Weekly").bar(week.period))
        let lines = try XCTUnwrap(bar.detail).lines
        XCTAssertTrue(lines.contains("Access closed while the plan was unclear."), "\(lines)")
        XCTAssertFalse(lines.contains { $0.contains("earlier plan") }, "\(lines)")
        XCTAssertTrue(f.panel.why.stops.allSatisfy { !$0.value.contains("earlier plan") }, "\(f.panel.why.stops)")
    }

    /// Readings matched to the account by organization alone say so where the
    /// result rests on them, on their bars, spoken, and in their week; so do readings recorded
    /// without an account and taken as this one's.
    func testOwnershipOfOlderReadingsIsSaid() throws {
        let f = try fixture("early-look-claude")
        XCTAssertEqual(f.panel.heading, "An earlier weekly reading reached 100%.")
        XCTAssertEqual(f.panel.sentences.count, 2)
        // The count of weeks is the evidence line's (ui-review step 3): the ownership comes first.
        XCTAssertEqual(f.panel.sentences.first, "That reading was matched to this account by organization only.")
        let weekly = try row(f.panel, "Weekly")
        // Ruling 17 b: said once for the window, not on every row.
        XCTAssertEqual(weekly.key, "Lighter bars are earlier readings.")
        XCTAssertEqual(f.panel.limitsNote, "* Some were matched to this account by organization only.")
        let bar = try XCTUnwrap(weekly.bars.first { $0.earlier && $0.percent == 100 })
        // c6-2: the bar carries the note's mark, so its ownership is told apart from its age.
        XCTAssertEqual(bar.short, "100%*")
        XCTAssertFalse(weekly.bars.contains { !$0.earlier && $0.short.hasSuffix("*") })
        XCTAssertTrue(bar.spoken.contains(", earlier reading, matched by organization only"), bar.spoken)
        XCTAssertTrue(try XCTUnwrap(bar.detail).lines.contains("Kvotar matched it to this account by organization only."))

        let legacy = try recorded(.codex, asOf: 60, older: .init(
            readings: [PlanCheckFixtures.old(46.5, reset: 52, noAccount: true)],
            words: [PlanCheckFixtures.word(0, "plus")], planNow: "plus")) { r in
            r.history(from: 50 * 86_400, to: 60 * 86_400)
        }
        let row = try row(legacy.panel, "Weekly")
        let old = try XCTUnwrap(row.bars.first { $0.earlier })
        XCTAssertTrue(old.spoken.hasSuffix(", earlier reading, recorded without an account."), old.spoken)
        XCTAssertEqual(row.key, "Lighter bars are earlier readings.")
        XCTAssertEqual(legacy.panel.limitsNote, "* Some were recorded before Kvotar told accounts apart.")
        XCTAssertTrue(try XCTUnwrap(old.detail).lines.contains(
            "It was recorded before Kvotar told accounts apart, and is counted as this account’s."), "\(old.detail?.lines ?? [])")
    }

    /// One 5 % reading a week leaves almost every window unseen, so nothing
    /// says the limit never reached 100 %: only that Kvotar recorded no reading at 100 %.
    func testSparseReadingsClaimNoCertainty() throws {
        let f = try recorded(.codex) { r in r.history(every: 7 * 86_400) }
        for name in ["5-hour", "Weekly"] {
            let line = try row(f.panel, name)
            XCTAssertEqual(line.filled, "Kvotar recorded no reading at 100% in the 8 weeks.", name)
            XCTAssertFalse(line.spoken.contains("Didn’t reach"), name)
        }
        let watched = try row(fixture("company-paid").panel, "Weekly")
        XCTAssertEqual(watched.filled, "Reached 100% in 2 of 8 weeks.", "a watched row still counts its hits")
    }

    /// A slot is "not reported" only where something else was read inside it.
    /// Fable's deadline three days after the account's; nothing read at all from day 48 to 55.
    func testAWeekWithNothingReadIsNotUnreported() throws {
        let fable = PlanCheckLimit(slot: "secondary", model: "Fable", seconds: 604_800)
        let f = try recorded { r in
            r.history(plan: "max", tier: "default_claude_max_5x",
                      models: { t in [("Fable", .init(20, r.weeklyReset(t - 3 * 86_400) + 3 * 86_400))] },
                      skip: { t in t >= 48 * 86_400 && t < 55 * 86_400 })
        }
        let week = try XCTUnwrap(f.result.weeklyHistory.record(fable)?.completed.first { $0.period.start == at(48) })
        XCTAssertEqual(week.missing, .notRead)
        let bar = try XCTUnwrap(try row(f.panel, "Fable weekly").bar(week.period))
        XCTAssertEqual(bar.spoken, "Week to \(day(at(55) - 1)): no readings.")
    }

    /// Codex readings 0 → 99.9 → 0 → 0.5 in one window, the refill keeping its deadline, prove
    /// 100.4 %: compared unrounded, the bar says at least 100 %, apart from the 99 % peak.
    func testAProvenExcessIsNeverShownAsThePeak() throws {
        let f = try recorded(.codex) { r in
            // Every 4 hours: 0, then 99.9 on day 57, back to 0 on day 58, 0.5 from midday; the
            // next window from day 59.
            var t = 50.0 * 86_400
            while t <= 63 * 86_400 {
                let used = t < 57 * 86_400 ? 0 : t < 58 * 86_400 ? 99.9 : t < 58.5 * 86_400 ? 0 : t < 59 * 86_400 ? 0.5 : 1
                let reset = (t < 59 * 86_400 ? 59.0 : 66.0) * 86_400
                r.write(r.codex(five: .init(5, t + 18_000), weekly: .init(used, reset), at: t), at: t)
                t += 4 * 3_600
            }
        }
        let newest = try XCTUnwrap(f.result.weeklyHistory.completed.first)
        XCTAssertEqual(try XCTUnwrap(newest.atLeast), 100.4, accuracy: 0.001)
        let bar = try XCTUnwrap(try row(f.panel, "Weekly").bars.last)
        XCTAssertEqual(bar.short, "≥100%")
        XCTAssertTrue(bar.spoken.hasPrefix("Week to \(bar.label): at least 100%"), bar.spoken)
        let lines = try XCTUnwrap(bar.detail).lines
        XCTAssertEqual(lines.first, "Highest reading: 99% on \(dateTime(at(57))).", "\(lines)")
        XCTAssertTrue(lines.contains("Without the reset, this week would have needed at least 100% of the allowance."), "\(lines)")
    }

    /// Exact values, so a changed figure, a hidden closure or credit line, or a figure swapped for
    /// another fails: the week's every line in order, the bar's figure and the group's short label.
    func testExactWeekValues() throws {
        let company = try row(fixture("company-paid").panel, "Weekly")
        XCTAssertEqual(company.spoken, "Weekly limit, 7-day window. Highest single reading · 100% · week ending Mar 15 Reached 100% in 2 of 8 weeks.")
        XCTAssertEqual(company.bars.last?.detail?.lines, [
            "Highest reading: 100% on Mar 15, 8:30 am.", "Last reading: 100% on Mar 15, 8:55 am.",
            "It reached 100% on Mar 15.", "This limit closed access.", "Readings cover the whole week."])

        let credits = try row(fixture("ran-out-once").panel, "Weekly")
        let week = try XCTUnwrap(credits.bars.last)
        XCTAssertEqual(week.short, "≥110%")
        XCTAssertEqual(week.spoken, "Week to Mar 15: at least 110%, ran out.")
        XCTAssertEqual(week.detail?.lines, [
            "Highest reading: 100% on Mar 8, 12:30 pm.", "Last reading: 10% on Mar 15, 5:00 am.",
            "It reached 100% on Mar 8.",
            "Without the reset, this week would have needed at least 110% of the allowance.",
            // Ruling 29 d: credits on at a flat $10, so they were available, not spent.
            "Usage credits were available.", "Readings cover the whole week."])

        let reset = try XCTUnwrap(try row(fixture("reset-question").panel, "Weekly").bars.last)
        // The drop moved the deadline: the window ended early at 84 %; 35 → 46 is the next one.
        XCTAssertEqual(reset.short, "84%")
        XCTAssertEqual(reset.spoken, "Week to Mar 14: 84%.")

        let blocked = try row(fixture("weekly-company-blocked").panel, "Weekly")
        XCTAssertEqual(blocked.open?.detail?.lines, [
            "Highest reading: 100% on Mar 19, 10:00 am.", "Last reading: 100% on Mar 19, 10:30 am.",
            "It reached 100% on Mar 19.", "This limit closed access.", "This week is still in progress."])
        for row in [company, credits, blocked] {
            for bar in row.bars + [row.open].compactMap({ $0 }) {
                XCTAssertFalse(row.spoken.contains(bar.spoken), "the group label names no week: \(row.spoken)")
            }
        }
    }

    /// The open week's label is drawn whole at the narrowest window: its column takes the width
    /// "This week" needs.
    @MainActor
    func testThisWeekFitsAtTheNarrowestWidth() throws {
        let panel = try fixture("weekly-company-blocked").panel
        let row = try self.row(panel, "Weekly")
        XCTAssertEqual(row.open?.label, "This week")
        // The bars' width inside a 460 pt window: 16 pt margins, the rows on the plain base
        // (ui-review step 6: the plot uses the full 428 pt column).
        let width: CGFloat = 460 - 32
        let renderer = ImageRenderer(content: PlanCheckLimitBars(row: row, opened: nil, enabled: { _ in true }, select: { _ in }))
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        let size = try XCTUnwrap(renderer.nsImage?.size)
        XCTAssertLessThanOrEqual(size.width, width + 0.5, "the bars fit the row")
        let label = ImageRenderer(content: Text("This week").font(.system(size: 11)).fixedSize())
        let need = try XCTUnwrap(label.nsImage?.size.width)
        XCTAssertLessThanOrEqual(need, 56, "the open week's 56 pt column holds its label")
        // Eight dated columns may shrink to their scaled labels (never below 85%); what is left
        // holds the 56 pt open week, its rule and nine 4 pt gaps.
        let dated = ImageRenderer(content: Text(row.bars.map(\.label).max { $0.count < $1.count } ?? "")
            .font(.system(size: 11)).fixedSize())
        let datedNeed = (try XCTUnwrap(dated.nsImage?.size.width)) * 0.85
        XCTAssertLessThanOrEqual(8 * datedNeed + 9 * 4 + 1 + 56, width, "room for every label")
    }

    /// An hour's highest reading keeps its precision: an hour, not a moment. With no reset its
    /// week isn't known, so it is never the week's highest.
    func testAnHourlyPeakIsAnHour() throws {
        let f = try recorded(older: .init(
            readings: [.init(at: at(41), percent: 100, reset: nil, source: .kvotar, hourly: true)],
            words: [PlanCheckFixtures.word(30, "pro")], planNow: "pro")) { r in
            r.history(from: 50 * 86_400, plan: "pro")
        }
        let bar = try XCTUnwrap(try row(f.panel, "Weekly").bars.first { $0.earlier })
        XCTAssertEqual(bar.detail?.lines.first, "An earlier reading reached 100% in the hour from \(dateTime(at(41))).",
                       "\(bar.detail?.lines ?? [])")
    }

    /// An early reset nothing proves asks who made it: Yes, No, Not sure; the answer holds and can
    /// be changed. One the provider's count proves asks nothing.
    func testTheResetQuestion() throws {
        let weekly = try row(fixture("reset-question").panel, "Weekly")
        let reset = try XCTUnwrap(weekly.bars.last?.detail?.resets.first)
        XCTAssertTrue(reset.text.hasPrefix("Fell from 84% on "), reset.text)
        XCTAssertEqual(reset.question, "Did you use a saved reset?")
        XCTAssertEqual(reset.options.map(\.label), ["Yes", "No", "Not sure"])
        XCTAssertNil(reset.chosen)
        let answered = try row(fixture("reset-question", choices: [.resetAnswer(.notSure, reset.reset)]).panel, "Weekly")
        let again = try XCTUnwrap(answered.bars.last?.detail?.resets.first)
        XCTAssertEqual(again.chosen, .notSure)
        XCTAssertEqual(again.question, "Did you use a saved reset?", "still changeable")
        XCTAssertEqual(answered.bars.last?.percent, weekly.bars.last?.percent, "an answer changes no figure")

        let proven = try row(fixture("weekly-saved-reset").panel, "Weekly")
        let saved = try XCTUnwrap(proven.bars.compactMap { $0.detail?.resets.first }.first)
        XCTAssertNil(saved.question)
        XCTAssertTrue(saved.text.hasSuffix(" The provider’s count shows a saved reset was used."))
        XCTAssertTrue(proven.filled.hasSuffix(" A saved reset kept it open in 1."))
    }

    // MARK: Ruling 15: seen in a real-shaped record

    private typealias F = PlanCheckFixtures

    /// (a) The bars, the line and the heading count the same hits: Codex full from day 52 to its
    /// renewal on day 59, in the window that ends then, is one run-out, marked on its one bar.
    func testTheBarsAndTheLineCountTheSameHits() throws {
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(from: 0, to: 60 * F.day, weekly: { (52 * F.day..<59 * F.day).contains($0) ? 100 : 10 })
        let table = try PlanCheckTestTable.load()
        let result = r.evaluate(asOf: 60 * F.day, table: table)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + 60 * F.day))
        let weekly = try row(panel, "Weekly")
        XCTAssertEqual(weekly.bars.filter { $0.percent ?? 0 >= 100 }.count, 1, "one window read 100%")
        XCTAssertEqual(weekly.bars.filter(\.ranOut).count, 1)
        XCTAssertEqual(weekly.filled, "Reached 100% in 1 of 8 weeks.")
        XCTAssertEqual(result.weeklyHistory.recentCountedHits, 1, "the heading's count")
    }

    /// Claude Max, its tier confirmed: in the week from day 52 the overall weekly limit goes
    /// 10 → 70, Fable's 20 → 60; then a Fable reset gives Fable usage back (60 → 0) and lowers the
    /// overall reading to 45; then 80 and 30.
    private func fableReset() throws -> (PlanCheckResult, PlanCheckPanel) {
        let r = F.Recorder(tool: .claude, account: F.claudeKey)
        let tier = "default_claude_max_5x"
        func phase(_ t: TimeInterval) -> Int {
            switch t {
            case 53 * F.day..<55 * F.day: return 1
            case 55 * F.day..<57 * F.day: return 2
            case 57 * F.day..<59 * F.day: return 3
            default: return 0
            }
        }
        r.history(from: 0, plan: "max", tier: tier, weekly: { [10, 70, 45, 80][phase($0)] },
                  models: { t in [("Fable", F.L([20, 60, 0, 30][phase(t)], r.weeklyReset(t)))] })
        let table = try PlanCheckTestTable.load()
        let result = r.evaluate(table: table)
        return (result, PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: result.asOf)))
    }

    /// (b) A figure that counts use across a reset says so once on its row; the week's detail
    /// names the reset's date and what it did. (d) It says what that means in plain words.
    /// (c) A model's name keeps its capital.
    func testAFigureAcrossAResetIsExplained() throws {
        let (result, panel) = try fableReset()
        let weekly = try row(panel, "Weekly")
        let bar = try XCTUnwrap(weekly.bars.last)
        XCTAssertEqual(bar.short, "≥105%")
        XCTAssertEqual(weekly.resetNote, "Higher figures count use before and after a reset.")
        XCTAssertTrue(weekly.spoken.contains("Higher figures count use before and after a reset."))
        let detail = try XCTUnwrap(bar.detail)
        let given = "Fable usage was given back on \(day(result.resets.first { $0.reset.limit == .accountWeekly }!.reset.at))."
        XCTAssertTrue(detail.resets.contains { $0.text.hasPrefix(given) }, "\(detail.resets.map(\.text))")
        XCTAssertTrue(detail.lines.contains("Without the reset, this week would have needed at least 105% of the allowance."),
                      "\(detail.lines)")
        let fable = try XCTUnwrap(try row(panel, "Fable weekly").bars.last?.detail)
        XCTAssertTrue(fable.lines.contains("Without the reset, this week would have needed at least 90% of the allowance."),
                      "\(fable.lines)")
        XCTAssertNil(try row(fixture("company-paid").panel, "Weekly").resetNote)
    }

    /// (b) An older reading's early reset is listed in its week too, with the same question.
    func testAnOlderReadingsResetIsListed() throws {
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(from: 50 * F.day, to: 60 * F.day)
        let table = try PlanCheckTestTable.load()
        let result = r.evaluate(asOf: 60 * F.day, table: table,
                                older: .init(readings: [F.old(40, 84, reset: 45), F.old(41, 35, reset: 48)],
                                             words: [F.word(0, "plus")], planNow: "plus"))
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + 60 * F.day))
        let weekly = try row(panel, "Weekly")
        let reset = try XCTUnwrap(weekly.bars.compactMap { $0.detail?.resets.first }.first)
        XCTAssertTrue(reset.text.hasPrefix("Fell from 84% on "), reset.text)
        XCTAssertEqual(reset.question, "Did you use a saved reset?")
    }

    // MARK: 5. The question about work

    func testTheImpactQuestionBesideItsAnswers() throws {
        let q = try fixture("company-paid").panel.question
        XCTAssertEqual(q.prompt, "How often did limits change or delay your work?")
        XCTAssertEqual(q.options.map(\.label), ["Never", "Once", "A few times", "Often", "Not sure"])
        // The answer is read as covering the last 30 days, so the question says
        // so before it is answered.
        XCTAssertNil(q.chosen)
        XCTAssertEqual(q.span, "In the last 30 days · Optional")
        XCTAssertEqual(q.spoken, "How often did limits change or delay your work? In the last 30 days · Optional")
    }

    /// An answer may change the action; it never adds a hit, a closure or a week to any limit.
    func testAnAnswerNeverChangesTheLimits() throws {
        let quiet = try fixture("room-to-spare")
        let often = try fixture("room-to-spare", choices: [.answer(.often)])
        XCTAssertEqual(often.panel.limits, quiet.panel.limits)
        XCTAssertNotEqual(often.result.conclusion, quiet.result.conclusion)
        XCTAssertNil(often.result.block)
    }

    // MARK: Codex weekly windows (docs/spec/plan-check-v2.md, "Weeks")

    /// Codex quiet at 10% on its windows to day 59, nothing read from day 24 to day 31, and the
    /// window from day 52 cut short on day 55 with model m1 at 97%. Its week says it ended early
    /// and names the limit; the window after the unread days says so; the notes no longer speak
    /// of 7 days counted back.
    func testACodexWindowEndedEarlyAndAGapAreSaid() throws {
        let d = 86_400.0
        let cut = 55 * d + 120
        let f = try recorded(.codex, asOf: 60) { r in
            r.history(to: cut - 60, models: { t in [("m1", .init(t >= 54 * d ? 97 : 10, r.weeklyReset(t)))] },
                      skip: { t in t >= 24 * d && t < 31 * d })
            var t = cut
            while t <= 60 * d {
                r.write(r.codex(five: .init(5, t + 18_000), weekly: .init(5, cut + 7 * d),
                                models: [("m1", .init(0, cut + 7 * d))], at: t), at: t)
                t += 4 * 3_600
            }
        }
        let weekly = try row(f.panel, "Weekly")
        XCTAssertEqual(weekly.filled, "Kvotar recorded no reading at 100% in the 8 weeks. 1 ended early; it counted as pressure.",
                       "the unread days leave a window partly covered")
        let ended = try XCTUnwrap(f.result.weeklyHistory.completed.first)
        XCTAssertTrue(ended.period.endedEarly)
        let lines = try XCTUnwrap(weekly.bar(ended.period)?.detail).lines
        XCTAssertTrue(lines.contains("Ended early on \(dateTime(at(55) + 120)), before its reset due \(day(at(59)))."),
                      "\(lines)")
        XCTAssertTrue(lines.contains("m1 was at 97% when this window was reset."), "\(lines)")
        XCTAssertFalse(lines.contains("A saved reset kept it open."), "nothing proves a saved reset: \(lines)")
        let after = try XCTUnwrap(f.result.weeklyHistory.completed.first { $0.period.start == at(31) })
        XCTAssertEqual(after.period.gapBefore, .init(seconds: 7 * 86_400, watched: false))
        let afterLines = try XCTUnwrap(weekly.bar(after.period)?.detail).lines
        XCTAssertTrue(afterLines.contains("No reading in the 7d before this window."), "\(afterLines)")
        XCTAssertFalse(f.panel.why.notes.contains { $0.contains("counted back") }, "\(f.panel.why.notes)")
        XCTAssertTrue(f.panel.why.notes.contains("A Codex week here is one of its weekly windows, with the same dates as in the menu bar."),
                      "\(f.panel.why.notes)")
    }
}
