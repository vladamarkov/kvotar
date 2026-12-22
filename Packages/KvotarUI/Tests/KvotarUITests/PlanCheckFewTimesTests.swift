import XCTest
import KvotarCore
@testable import KvotarUI

/// Ruling 30: in the row "a limit keeps running out", A few times plus Postponed work or Used less
/// AI gives Often's cell, only where the deciding limit really ran out in at least two completed
/// weeks (a week a reset rescued is not a run-out); the 5-hour and monthly limits keep their own
/// recurrence tests. Credit spending never vetoes it; every caution still gates it.
final class PlanCheckFewTimesTests: XCTestCase {

    typealias F = PlanCheckFixtures
    typealias L = F.L
    typealias Heading = PlanCheckResult.Recommendation.Heading

    static let lost: [WorkAdjustment] = [.postponedWork, .usedLessAI]
    static let others: [WorkAdjustment] = [.waitedForReset, .switchedModels, .switchedProvider, .boughtCredits]

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private func fixture(_ name: String, _ answer: WorkAnswer?, more: [PlanCheckChoice] = []) throws -> F.Fixture {
        try XCTUnwrap(F.fixture(name, table: try PlanCheckTestTable.load(),
                                choices: (answer.map { [.answer($0)] } ?? []) + more), name)
    }

    private func heading(_ f: F.Fixture) -> Heading {
        f.result.recommendation(table: f.context.table, identified: f.context.identified).heading
    }

    private func at(_ t: TimeInterval = F.end) -> Int { Int(F.base.timeIntervalSince1970 + t) }

    private func evaluate(_ r: F.Recorder, adjustments: [WorkAdjustment] = [],
                          answer: WorkAnswer = .aFewTimes) throws -> (PlanCheckResult, PlanCheckPanel) {
        let table = try PlanCheckTestTable.load()
        var state = PlanCheckState(answer: .init(answer, at: at()))
        if !adjustments.isEmpty { state.adjustments = .init(adjustments, at: at()) }
        let result = r.evaluate(asOf: F.end, table: table, state: state)
        return (result, PlanCheckDisplay.panel(result, context: .init(email: nil, identified: true, planBadge: nil,
                                                                      table: table, now: F.base + F.end)))
    }

    /// The paragraph shown: the reason lines and What to do.
    private func paragraph(_ p: PlanCheckPanel) -> [String] {
        p.reasonLines(showFinding: true) + p.whatToDoSentences(current: true)
    }

    // MARK: The cell

    /// Max, the weekly limit out in 2 of 4 weeks: each of the two choices upgrades, like Often.
    func testEachLostWorkChoiceGivesOftensCell() throws {
        for choice in Self.lost {
            let f = try fixture("max", .aFewTimes, more: [.adjustments([choice])])
            XCTAssertEqual(heading(f), .upgrade, "\(choice)")
            XCTAssertEqual(f.panel.recommendation.heading, "Consider upgrading", "\(choice)")
            XCTAssertEqual(f.panel.recommendation.whatToDo, try fixture("max", .often).panel.recommendation.whatToDo)
            let line = choice == .postponedWork ? "You postponed work because of limits."
                : "You used less AI to stay within limits."
            XCTAssertTrue(f.panel.recommendation.notes.contains(line), "\(f.panel.recommendation.notes)")
            XCTAssertTrue(f.panel.recommendation.notes.contains("You said limits changed or delayed your work a few times."))
            // Nothing says work was postponed more than the answer says, nor claims a saving.
            for text in paragraph(f.panel) {
                for claim in ["often", "every week", "save", "would have covered"] {
                    XCTAssertFalse(text.lowercased().contains(claim), "“\(text)”")
                }
            }
        }
        let both = try fixture("max", .aFewTimes, more: [.adjustments(Self.lost + Self.others)])
        XCTAssertEqual(heading(both), .upgrade)
    }

    /// The other four choices, alone or together, or none: unchanged, Keep … for now.
    func testTheOtherChoicesLeaveTheCell() throws {
        for adjustments in Self.others.map({ [$0] }) + [Self.others, []] {
            let f = try fixture("max", .aFewTimes, more: adjustments.isEmpty ? [] : [.adjustments(adjustments)])
            XCTAssertEqual(heading(f), .keepForNow, "\(adjustments)")
            XCTAssertEqual(f.panel.recommendation.heading, "Keep Max for now", "\(adjustments)")
        }
    }

    /// Once is unchanged, whatever the follow-up.
    func testOnceIsUnchanged() throws {
        for choice in Self.lost {
            XCTAssertEqual(heading(try fixture("max", .once, more: [.adjustments([choice])])), .keepForNow, "\(choice)")
        }
    }

    // MARK: Two real run-outs

    /// A saved reset used in week `k`: the weekly limit at 92 % three days before its deadline,
    /// then back to 0 with one saved reset fewer.
    private func rescue(_ r: F.Recorder, week k: Int, count: Int) {
        let d = F.deadline(week: k)
        let a = d - 3 * F.day + 2 * F.hour
        r.write(r.codex(five: L(5, a + 5 * F.hour), weekly: L(92, d),
                        saved: SavedResets(count: count, complete: true), at: a), at: a)
        r.write(r.codex(five: L(5, a + 5 * F.hour), weekly: L(0, d),
                        saved: SavedResets(count: count - 1, complete: true), at: a + 2 * F.minute),
                at: a + 2 * F.minute)
    }

    private func rescues(_ weeks: [Int], runOut: [Int] = []) -> F.Recorder {
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        let starts = weeks.map { F.deadline(week: $0) - 3 * F.day + 2 * F.hour }
        r.history(weekly: { t in zip(starts, weeks).contains { t > $0.0 && t < F.deadline(week: $0.1) } ? 5 : 10 })
        for (i, k) in weeks.enumerated() { rescue(r, week: k, count: 4 - i) }
        for k in runOut { r.weeklyRunOut(before: F.deadline(week: k)) }
        return r
    }

    func testTwoRescuesStayKeepForNow() throws {
        for choice in Self.lost {
            let (result, panel) = try evaluate(rescues([1, 2]), adjustments: [choice])
            guard case .weeklyKeepsRunningOut(2, 0) = result.conclusion else { return XCTFail("\(result.conclusion)") }
            XCTAssertEqual(result.recommendation(table: try PlanCheckTestTable.load()).heading, .keepForNow, "\(choice)")
            XCTAssertEqual(panel.recommendation.heading, "Keep Plus for now")
        }
    }

    func testOneRunOutAndOneRescueStayKeepForNow() throws {
        for choice in Self.lost {
            let (result, _) = try evaluate(rescues([1], runOut: [0]), adjustments: [choice])
            guard case .weeklyKeepsRunningOut(2, 1) = result.conclusion else { return XCTFail("\(result.conclusion)") }
            XCTAssertEqual(result.recommendation(table: try PlanCheckTestTable.load()).heading, .keepForNow, "\(choice)")
        }
        // Two real run-outs beside a rescue: the cell.
        let (two, _) = try evaluate(rescues([1], runOut: [0, 2]), adjustments: [.postponedWork])
        guard case .weeklyKeepsRunningOut(3, 2) = two.conclusion else { return XCTFail("\(two.conclusion)") }
        XCTAssertEqual(two.recommendation(table: try PlanCheckTestTable.load()).heading, .upgrade)
    }

    /// Claude Pro, two real run-outs, $10 of credits recorded: below Max's difference, which makes
    /// Once Consider buying extra credits; here the spending never vetoes the cell, and both costs
    /// are said with their periods.
    func testLowCreditSpendingNeverVetoes() throws {
        XCTAssertEqual(heading(try fixture("credits-spend", .aFewTimes)), .buyCredits)
        for choice in Self.lost {
            let f = try fixture("credits-spend", .aFewTimes, more: [.adjustments([choice])])
            XCTAssertEqual(heading(f), .upgrade, "\(choice)")
            XCTAssertEqual(f.panel.recommendation.heading, "Consider upgrading")
            XCTAssertEqual(f.panel.recommendation.whatToDo,
                           "You spent $10 on credits in the last 4 weeks. Max costs $80 more a month.")
        }
    }

    // MARK: Beyond the table, as Often

    func testCompanyPaidAsksTheAdmin() throws {
        for choice in Self.lost {
            let f = try fixture("weekly-company-blocked", .aFewTimes, more: [.adjustments([choice])])
            XCTAssertEqual(heading(f), .askLargerSeat, "\(choice)")
            XCTAssertEqual(f.panel.recommendation.heading, "Consider asking for a larger seat")
        }
    }

    /// The largest plan: credits where offered, else as Often.
    func testTheTopPlan() throws {
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(plan: "promax")
        r.weeklyRunOut(before: F.deadline(week: 0), plan: "promax")
        r.weeklyRunOut(before: F.deadline(week: 2), plan: "promax")
        let (result, panel) = try evaluate(r, adjustments: [.usedLessAI])
        XCTAssertEqual(result.recommendation(table: try PlanCheckTestTable.load()).heading, .buyCredits)
        XCTAssertEqual(panel.recommendation.heading, "Consider buying extra credits")
        let (none, _) = try evaluate(r)
        XCTAssertEqual(none.recommendation(table: try PlanCheckTestTable.load()).heading, .keepForNow)
        // A plan with no larger plan or credits known: the same as Often.
        let m = try fixture("monthly-company", .aFewTimes, more: [.payer(.developer), .adjustments([.postponedWork])])
        XCTAssertEqual(heading(m), heading(try fixture("monthly-company", .often, more: [.payer(.developer)])))
    }

    func testEachCautionKeepsForNow() throws {
        let more: [PlanCheckChoice] = [.adjustments([.postponedWork])]
        // Ownership.
        XCTAssertEqual(heading(try fixture("not-identified", .aFewTimes, more: more)), .keepForNow)
        // Which plan: Max or Ultra.
        let unclear = try fixture("max-or-ultra", .aFewTimes, more: more)
        XCTAssertEqual(heading(unclear), .keepForNow)
        XCTAssertEqual(unclear.panel.recommendation.heading, "Keep your plan for now")
        // The weeks rest on older readings taken as the plan now: no longer a caution (ruling 35).
        let assumed = try fixture("claude-max-model", .aFewTimes, more: more)
        XCTAssertEqual(heading(assumed), .upgrade, "\(assumed.result.conclusion)")
        // An unsettled plan change.
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(to: F.end - 3 * F.hour)
        r.weeklyRunOut(before: F.deadline(week: 0))
        r.weeklyRunOut(before: F.deadline(week: 2))
        r.history(from: F.end - 2 * F.hour, plan: "prolite")
        let (changing, _) = try evaluate(r, adjustments: [.postponedWork])
        let rec = changing.recommendation(table: try PlanCheckTestTable.load())
        XCTAssertEqual(rec.heading, .keepForNow, "\(changing.conclusion) \(changing.action)")
        XCTAssertEqual(rec.note, .caution(.planChanging))
    }

    /// Ruling 35: a personal Max account whose older readings carry the plan word without its
    /// tier, one model's weekly limit out in 2 of the last 4 weeks. Often, and A few times with
    /// lost work, give Consider upgrading; the assumption is still said under the heading, and
    /// What to do, the popover row and the Overview card follow.
    func testTheAssumedPlanNoLongerHoldsBack() throws {
        let often = try fixture("claude-max-model", .often)
        guard case .modelKeepsRunningOut = often.result.conclusion else { return XCTFail("\(often.result.conclusion)") }
        XCTAssertNotNil(often.result.weeklyHistory.assumedPlan)
        let cases = [often] + (try Self.lost.map { try fixture("claude-max-model", .aFewTimes, more: [.adjustments([$0])]) })
        for f in cases {
            let label = "\(String(describing: f.result.answer)) \(f.result.state.heldAdjustments)"
            let rec = f.result.recommendation(table: f.context.table, identified: f.context.identified)
            XCTAssertEqual(rec.heading, .upgrade, label)
            XCTAssertNotNil(rec.upgrade, label)
            XCTAssertEqual(f.panel.recommendation.heading, "Consider upgrading", label)
            XCTAssertEqual(f.panel.assumes, "Assumes you were on Claude Max the whole time.", label)
            XCTAssertFalse(f.panel.recommendation.notes.contains("Some of the weeks this rests on come from earlier readings."), label)
            let whatToDo = try XCTUnwrap(f.panel.recommendation.whatToDo, label)
            XCTAssertEqual(whatToDo, often.panel.recommendation.whatToDo, label)
            XCTAssertEqual(f.panel.line?.text, "Consider upgrading", label)
            let card = PlanCheckDisplay.overview([.init(tool: f.result.tool, panel: f.panel, payer: nil, quiet: "",
                                                        readAt: nil)]).cards[0]
            XCTAssertEqual(card.heading, "Consider upgrading", label)
            XCTAssertEqual(card.assumes, f.panel.assumes, label)
        }
        // Without lost work, and Once: still Keep … for now, by the table, not a caution.
        for f in [try fixture("claude-max-model", .aFewTimes), try fixture("claude-max-model", .once)] {
            let rec = f.result.recommendation(table: f.context.table, identified: f.context.identified)
            XCTAssertEqual(rec.heading, .keepForNow, "\(String(describing: f.result.answer))")
            if case .caution = rec.note { XCTFail("\(rec.note)") }
        }
    }

    // MARK: The 5-hour and monthly limits keep their own recurrence tests

    func testAFiveHourLimitUpgrades() throws {
        let f = try fixture("five-hour-you-pay", .aFewTimes, more: [.adjustments([.postponedWork])])
        guard case .fiveHourKeepsRunningOut = f.result.conclusion else { return XCTFail("\(f.result.conclusion)") }
        XCTAssertEqual(heading(f), .upgrade)
        XCTAssertEqual(heading(f), heading(try fixture("five-hour-you-pay", .often)))
        XCTAssertEqual(heading(try fixture("five-hour-you-pay", .aFewTimes)), .keepForNow)
    }

    func testAMonthlyLimitAsksTheAdmin() throws {
        let f = try fixture("monthly-company", .aFewTimes, more: [.adjustments([.usedLessAI])])
        guard case .monthlyKeepsRunningOut = f.result.conclusion else { return XCTFail("\(f.result.conclusion)") }
        XCTAssertEqual(heading(f), heading(try fixture("monthly-company", .often)))
        XCTAssertTrue(heading(f).isChange, "\(heading(f))")
        XCTAssertFalse(heading(try fixture("monthly-company", .aFewTimes)).isChange)
    }
}
