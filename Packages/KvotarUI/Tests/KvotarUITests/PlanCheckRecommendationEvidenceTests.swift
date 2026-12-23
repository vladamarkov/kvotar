import XCTest
import KvotarCore
@testable import KvotarUI

/// The recommendation rests on evidence, not on reassurance or option order: no "no limit in the
/// way" over a known block; run-outs alone decide "more than half"; the reason starts with the
/// counted fact; credits only where recorded spending is below the larger plan's price
/// difference; work details in the admin request start unticked.
final class PlanCheckRecommendationEvidenceTests: XCTestCase {

    typealias F = PlanCheckFixtures
    typealias L = F.L
    typealias Heading = PlanCheckResult.Recommendation.Heading

    static let noLimit = "Your readings show no limit in the way."

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private func fixture(_ name: String, _ answer: WorkAnswer?, more: [PlanCheckChoice] = []) throws -> F.Fixture {
        try XCTUnwrap(F.fixture(name, table: try PlanCheckTestTable.load(),
                                choices: (answer.map { [.answer($0)] } ?? []) + more), name)
    }

    private func evaluate(_ r: F.Recorder, asOf: TimeInterval = F.end,
                          state: PlanCheckState = .init()) throws -> (PlanCheckResult, PlanCheckPanel) {
        let table = try PlanCheckTestTable.load()
        let result = r.evaluate(asOf: asOf, table: table, state: state)
        return (result, PlanCheckDisplay.panel(result, context: .init(email: nil, identified: true, planBadge: nil,
                                                                      table: table, now: F.base + asOf)))
    }

    private func at(_ t: TimeInterval = F.end) -> Int { Int(F.base.timeIntervalSince1970 + t) }

    private func heading(_ result: PlanCheckResult) throws -> Heading {
        result.recommendation(table: try PlanCheckTestTable.load()).heading
    }

    /// Every sentence the recommendation says: the tab's reason lines, the card's, What to do.
    private func everything(_ p: PlanCheckPanel) -> [String] {
        p.reasonLines(showFinding: true) + [p.recommendation.reason] + [p.recommendation.whatToDo].compactMap { $0 }
    }

    // MARK: 1. No reassurance over a known block

    func testNoReassuranceWhileBlockedOrStoppedWithCredits() throws {
        for name in ["blocked-now", "stopped-with-credits"] {
            let f = try fixture(name, .often)
            let rec = f.result.recommendation(table: f.context.table)
            XCTAssertEqual(rec.heading, .keepForNow, name)
            XCTAssertNotEqual(rec.note, .noLimitInTheWay, name)
            XCTAssertFalse(everything(f.panel).contains(Self.noLimit), "\(name): \(everything(f.panel))")
        }
    }

    /// Nor where a block, closing or interruption is known in a result that is otherwise quiet.
    func testNoReassuranceOverAKnownInterruption() throws {
        for name in ["one-long", "no-pattern"] {
            let f = try fixture(name, .often)
            XCTAssertFalse(everything(f.panel).contains(Self.noLimit), "\(name): \(everything(f.panel))")
        }
        // Quiet readings still say it.
        XCTAssertTrue(try fixture("codex-two-weeks", .often).panel.recommendation.notes.contains(Self.noLimit))
    }

    // MARK: 2. More than half counts real run-outs only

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

    func testThreeRescuesOfFourKeepForNow() throws {
        let (result, panel) = try evaluate(rescues([1, 2, 3]))
        guard case .weeklyKeepsRunningOut(3, 0) = result.conclusion else { return XCTFail("\(result.conclusion)") }
        for answer in [nil, WorkAnswer.notSure] {
            let (r, p) = try evaluate(rescues([1, 2, 3]),
                                      state: .init(answer: answer.map { .init($0, at: at()) }))
            XCTAssertEqual(try heading(r), .keepForNow, "\(String(describing: answer))")
            XCTAssertEqual(p.recommendation.heading, "Keep Plus for now")
            XCTAssertTrue(p.recommendation.notes.contains("Consider upgrading if this regularly delays your work."))
        }
        let lines = panel.reasonLines(showFinding: true)
        XCTAssertEqual(lines.first, "A reset got you through 3 of the last 4 weeks.", "\(lines)")
        XCTAssertEqual(panel.recommendation.reason,
                       "A reset got you through 3 of the last 4 weeks. Consider upgrading if this regularly delays your work.")
    }

    func testTwoRescuesAndOneRunOutKeepForNow() throws {
        let (result, panel) = try evaluate(rescues([1, 2], runOut: [0]))
        guard case .weeklyKeepsRunningOut(3, 1) = result.conclusion else { return XCTFail("\(result.conclusion)") }
        XCTAssertEqual(try heading(result), .keepForNow)
        let lines = panel.reasonLines(showFinding: true)
        XCTAssertEqual(Array(lines.prefix(2)), ["Your weekly limit ran out in 1 of the last 4 weeks.",
                                                "A reset got you through 2 of the last 4 weeks."], "\(lines)")
        XCTAssertTrue(lines.contains("Consider upgrading if this regularly delays your work."))
        XCTAssertEqual(panel.recommendation.reason,
                       "Your weekly limit ran out in 1 of the last 4 weeks. A reset got you through 2 of the last 4 weeks.")
    }

    // MARK: 3. Remembering an answer is not sharing it

    func testTheRequestStartsWithNoWorkDetail() throws {
        let p = try fixture("company-paid", .once, more: [.adjustments([.boughtCredits])]).panel
        let facts = try XCTUnwrap(p.request?.facts)
        var draft = PlanCheckDraft(facts: facts)
        XCTAssertFalse(draft.includeAnswer)
        XCTAssertEqual(draft.adjustments, [])
        XCTAssertTrue(draft.includeReadings, "readings keep their start state")
        var message = PlanCheckDisplay.message(facts, draft: draft)
        XCTAssertFalse(message.contains("I reported"), message)
        XCTAssertFalse(message.contains("Because of usage limits"), message)
        draft.set(.boughtCredits, true)
        message = PlanCheckDisplay.message(facts, draft: draft)
        XCTAssertTrue(message.hasSuffix("Because of usage limits, I bought extra credits."), message)
        draft.includeAnswer = true
        message = PlanCheckDisplay.message(facts, draft: draft)
        XCTAssertTrue(message.contains("I reported that limits made me change or delay work once"), message)
    }

    // MARK: 5. The reason is a fact

    func testAWeeklyRunOutLeadsWithItsCount() throws {
        for answer in [nil, WorkAnswer.often, .never] {
            let p = try fixture("max", answer).panel
            XCTAssertEqual(p.reasonLines(showFinding: true).first, "Your weekly limit ran out in 2 of the last 4 weeks.")
            XCTAssertTrue(p.recommendation.reason.hasPrefix("Your weekly limit ran out in 2 of the last 4 weeks."),
                          p.recommendation.reason)
        }
        // The condition comes second, never first.
        XCTAssertEqual(try fixture("max", nil).panel.recommendation.reason,
                       "Your weekly limit ran out in 2 of the last 4 weeks. Consider upgrading if this regularly delays your work.")
        // The count is said once.
        let lines = try fixture("max", .often).panel.reasonLines(showFinding: true)
        XCTAssertEqual(lines.filter { $0.contains("2 of the last 4") }.count, 1, "\(lines)")
    }

    func testAModelRunOutLeadsWithTheModel() throws {
        let p = try fixture("model", .often).panel
        XCTAssertEqual(p.reasonLines(showFinding: true).first, "Fable ran out in 2 of the last 4 weeks.")
        XCTAssertTrue(p.recommendation.reason.hasPrefix("Fable ran out in 2 of the last 4 weeks."), p.recommendation.reason)
    }

    func testFiveHourClosingsLeadWithTheirDays() throws {
        let p = try fixture("five-hour-you-pay", nil).panel
        XCTAssertTrue(p.recommendation.reason.hasPrefix("Your 5-hour limit closed Codex on 4 of the last 30 days"),
                      p.recommendation.reason)
    }

    func testFitsAndRoomToSpareLeadWithTheBusiestWeek() throws {
        let fits = try fixture("fits", nil).panel
        XCTAssertEqual(fits.reasonLines(showFinding: true).first, "Your busiest week used 30% of the weekly limit.")
        XCTAssertTrue(fits.recommendation.reason.hasPrefix("Your busiest week used 30% of the weekly limit."))
        let room = try fixture("compare-max", nil).panel
        XCTAssertEqual(room.reasonLines(showFinding: true).first, "Your busiest week used 14% of the weekly limit.")
        XCTAssertTrue(room.recommendation.reason.hasPrefix("Your busiest week used 14% of the weekly limit."))
        // Said once.
        XCTAssertFalse(room.reasonLines(showFinding: true).contains { $0.hasPrefix("The highest recorded use") })
    }

    /// Thin evidence keeps its finding, which already counts: "ran out once".
    func testThinEvidenceKeepsItsCountedFinding() throws {
        let p = try fixture("ran-out-once", nil).panel
        XCTAssertEqual(p.recommendation.reason, "Your weekly limit ran out once.")
        XCTAssertEqual(p.reasonLines(showFinding: true).first, "Your weekly limit ran out once.")
    }

    // MARK: 6. Credits need recorded spending below the price difference

    /// Credits first in the options (the 5-hour limit's), no spending recorded: Keep for now.
    func testCreditsFirstWithoutSpendingKeepsForNow() throws {
        for answer in [WorkAnswer.once, .aFewTimes] {
            let f = try fixture("five-hour-you-pay", answer)
            XCTAssertEqual(f.result.recommendation(table: f.context.table).heading, .keepForNow, "\(answer)")
            XCTAssertEqual(f.panel.recommendation.heading, "Keep Plus for now")
            for text in everything(f.panel) {
                for claim in ["instead of upgrading", "without raising", "cheaper", "costs less"] {
                    XCTAssertFalse(text.contains(claim), "“\(text)”")
                }
            }
        }
    }

    /// Claude Pro, the weekly limit out in two weeks; the credit meter at `meter(t)`, by default
    /// $0 until day 40 and `spent` from then: spending inside the four weeks judged.
    private func spending(_ spent: Decimal, meter: ((TimeInterval) -> Decimal)? = nil) -> F.Recorder {
        let r = F.Recorder(tool: .claude, account: F.claudeKey)
        let meter = meter ?? { t in t < 40 * F.day ? 0 : spent }
        let extra = F.creditsSpent(spent)
        r.history(plan: "pro", extra: extra, credits: { F.creditsSpent(meter($0)) })
        for d in [F.deadline(week: 0), F.deadline(week: 2)] {
            var t = d - 30 * F.minute
            while t < d {
                r.write(r.claude(five: L(5, t + 5 * F.hour), weekly: L(100, d), extra: F.creditsSpent(meter(t)), at: t), at: t)
                t += 5 * F.minute
            }
        }
        return r
    }

    func testSpendingBelowTheDifferenceConsidersCredits() throws {
        let (result, panel) = try evaluate(spending(10), state: .init(answer: .init(.once, at: at())))
        XCTAssertEqual(try heading(result), .buyCredits, "\(result.conclusion) \(result.action)")
        XCTAssertEqual(panel.recommendation.heading, "Consider buying extra credits")
        XCTAssertEqual(panel.recommendation.whatToDo,
                       "You spent $10 on credits in the last 4 weeks. Max costs $80 more a month than Pro.")
        // Spending above the difference: not credits.
        let (above, _) = try evaluate(spending(90), state: .init(answer: .init(.once, at: at())))
        XCTAssertEqual(try heading(above), .keepForNow)
        // No spending recorded: not credits.
        let r = F.Recorder(tool: .claude, account: F.claudeKey)
        r.history(plan: "pro")
        r.weeklyRunOut(before: F.deadline(week: 0), plan: "pro")
        r.weeklyRunOut(before: F.deadline(week: 2), plan: "pro")
        let (none, _) = try evaluate(r, state: .init(answer: .init(.once, at: at())))
        XCTAssertEqual(try heading(none), .keepForNow)
    }

    /// Only spending above zero recorded inside the weeks judged, compared over those weeks.
    func testCreditsNeedSpendingInsideTheWeeksJudged() throws {
        let once = PlanCheckState(answer: .init(.once, at: at()))
        // A live meter at $0.
        let (zero, zeroPanel) = try evaluate(spending(0), state: once)
        XCTAssertEqual(try heading(zero), .keepForNow)
        XCTAssertFalse(everything(zeroPanel).contains { $0.contains("You spent") }, "\(everything(zeroPanel))")
        // $10 on the meter since before the weeks judged: nothing spent inside them.
        let (before, _) = try evaluate(spending(10, meter: { _ in 10 }), state: once)
        XCTAssertEqual(try heading(before), .keepForNow)
        // $120 in the weeks judged, then a new month with $1: the new month's dollar is not the
        // spending, and $121 is above Max's difference over four weeks.
        let (newMonth, _) = try evaluate(spending(1, meter: { t in t < 35 * F.day ? 0 : t < 52 * F.day ? 120 : 1 }),
                                         state: once)
        XCTAssertEqual(try heading(newMonth), .keepForNow)
        // $75 in four weeks is below $80 a month, but not below its four weeks' share.
        let (share, _) = try evaluate(spending(75), state: once)
        XCTAssertEqual(try heading(share), .keepForNow)
        // The figures miss a stretch of the weeks judged: unknown, not zero.
        let r = F.Recorder(tool: .claude, account: F.claudeKey)
        r.history(plan: "pro", credits: { t in F.creditsSpent(t < 40 * F.day ? 0 : 10) },
                  skip: { $0 > 33 * F.day && $0 < 38 * F.day })
        for d in [F.deadline(week: 0), F.deadline(week: 2)] { r.weeklyRunOut(before: d, plan: "pro") }
        let (gap, _) = try evaluate(r, state: once)
        XCTAssertEqual(try heading(gap), .keepForNow, "\(gap.conclusion)")
    }

    /// The four weeks judged, cut at their own start and end from the timestamped readings, not
    /// at a day's last figure: a rise just before the start is outside, one just before the end is
    /// inside, and one the readings can't place on either side is unknown, with no figure.
    func testCreditsAreCutAtTheWeeksJudgedOwnBounds() throws {
        let once = PlanCheckState(answer: .init(.once, at: at()))
        let (probe, _) = try evaluate(spending(0), state: once)
        let weekly = try XCTUnwrap(probe.evidence.weeks.limits.first { $0.id.isAccount && $0.id.isWeekly })
        let weeks = LimitWeeks.recentCompleted(weekly.weeks)
        let start = TimeInterval(try XCTUnwrap(weeks.last).week.start) - F.base.timeIntervalSince1970
        let end = TimeInterval(try XCTUnwrap(weeks.first).week.end) - F.base.timeIntervalSince1970
        XCTAssertEqual(weeks.count, 4)
        for answer in [WorkAnswer.once, .aFewTimes] {
            let state = PlanCheckState(answer: .init(answer, at: at()))
            // $70 inside, then $5 more four hours before the end: $75, above the four weeks' share
            // of Max's $80 difference.
            let (late, latePanel) = try evaluate(
                spending(75, meter: { t in t < start + 4 * F.day ? 0 : t < end - 4 * F.hour ? 70 : 75 }), state: state)
            XCTAssertEqual(try heading(late), .keepForNow, "\(answer)")
            // Ruling 29 e as amended: under Keep … for now the spending stays said, with its
            // period, as a reason line; the larger plan's price is not said on the tab.
            XCTAssertNil(latePanel.recommendation.whatToDo, "\(answer)")
            let lateLines = latePanel.reasonLines(showFinding: true)
            XCTAssertEqual(lateLines.filter { $0 == "You spent $75 on credits in the last 4 weeks." }.count, 1,
                           "\(answer): \(lateLines)")
            XCTAssertFalse(everything(latePanel).contains { $0.contains("$80") || $0.contains("more a month") },
                           "\(answer): \(everything(latePanel))")
            // Under Consider upgrading too, never as a claim that the larger plan covers it.
            let often = PlanCheckState(answer: .init(.often, at: at()))
            let (_, upgradePanel) = try evaluate(
                spending(75, meter: { t in t < start + 4 * F.day ? 0 : t < end - 4 * F.hour ? 70 : 75 }), state: often)
            XCTAssertEqual(upgradePanel.recommendation.heading, "Consider upgrading")
            XCTAssertEqual(upgradePanel.recommendation.whatToDo,
                           "You spent $75 on credits in the last 4 weeks. Max costs $80 more a month.")
            // The only $10 came four hours before the start: nothing inside.
            let (early, earlyPanel) = try evaluate(
                spending(10, meter: { t in t < start - 4 * F.hour ? 0 : 10 }), state: state)
            XCTAssertEqual(try heading(early), .keepForNow, "\(answer)")
            XCTAssertFalse(everything(earlyPanel).contains { $0.contains("You spent") }, "\(everything(earlyPanel))")
            // A $10 rise between a reading before the start and one after it: not established.
            let r = F.Recorder(tool: .claude, account: F.claudeKey)
            r.history(plan: "pro", credits: { t in F.creditsSpent(t < start + 2 * F.hour ? 0 : 10) },
                      skip: { $0 > start - 4 * F.hour && $0 < start + 4 * F.hour })
            for d in [F.deadline(week: 0), F.deadline(week: 2)] { r.weeklyRunOut(before: d, plan: "pro") }
            let (straddle, straddlePanel) = try evaluate(r, state: state)
            XCTAssertEqual(try heading(straddle), .keepForNow, "\(answer)")
            XCTAssertFalse(everything(straddlePanel).contains { $0.contains("You spent") },
                           "\(everything(straddlePanel))")
            // The same $10 well inside: credits, with its figure.
            let (inside, insidePanel) = try evaluate(
                spending(10, meter: { t in t < start + 4 * F.day ? 0 : 10 }), state: state)
            XCTAssertEqual(try heading(inside), .buyCredits, "\(answer)")
            XCTAssertTrue(everything(insidePanel).contains { $0.contains("You spent $10") }, "\(everything(insidePanel))")
        }
    }

    /// Bought extra credits, no spending recorded: one line to check the cost against a larger plan.
    func testBoughtCreditsWithoutSpendingAsksToCompare() throws {
        let check = "Check what the credits cost you against the price of a larger plan."
        let f = try fixture("max", .once, more: [.adjustments([.boughtCredits])])
        XCTAssertNil(f.result.evidence.monthly.creditsThisMonth)
        XCTAssertEqual(f.panel.recommendation.notes.filter { $0 == check }.count, 1, "\(f.panel.recommendation.notes)")
        XCTAssertFalse(try fixture("max", .once).panel.recommendation.notes.contains(check))
        // With spending recorded, the figures say it instead.
        var state = PlanCheckState(answer: .init(.once, at: at()))
        state.adjustments = .init([.boughtCredits], at: at())
        let (_, spent) = try evaluate(spending(10), state: state)
        XCTAssertFalse(spent.recommendation.notes.contains(check))
    }

    // MARK: One answer never upgrades the evidence

    /// A one-off hit stays "Keep … for now" under every answer, leads with the hit and never
    /// carries the reassurance: the same history, each answer.
    func testAOneOffHitKeepsForNowUnderEveryAnswer() throws {
        let cases: [(String, String, String)] = [
            ("model-once", "Keep Plus for now", "Fable"),
            ("ran-out-once", "Keep Pro for now", "Your weekly limit ran out once."),
        ]
        for (name, text, lead) in cases {
            for answer in [nil] + WorkAnswer.allCases.map(Optional.some) {
                let f = try fixture(name, answer)
                let rec = f.result.recommendation(table: f.context.table)
                let label = "\(name) \(String(describing: answer)): \(f.result.conclusion)"
                XCTAssertEqual(rec.heading, .keepForNow, label)
                XCTAssertEqual(rec.evidence, .thin, label)
                XCTAssertEqual(f.panel.recommendation.heading, text, label)
                XCTAssertFalse(everything(f.panel).contains(Self.noLimit), "\(label): \(everything(f.panel))")
                XCTAssertTrue(f.panel.recommendation.reason.hasPrefix(lead), "\(label): \(f.panel.recommendation.reason)")
                XCTAssertTrue(f.panel.reasonLines(showFinding: true).first?.hasPrefix(lead) == true,
                              "\(label): \(f.panel.reasonLines(showFinding: true))")
                // The hit is said once.
                let lines = f.panel.reasonLines(showFinding: true)
                XCTAssertLessThanOrEqual(lines.filter { $0.contains("1 of the last") || $0.contains("ran out once in") }.count
                                         + lines.filter { $0.hasPrefix(lead) }.count, 1, "\(label): \(lines)")
            }
        }
    }

    /// Before two watched weeks the same: a counted model hit leads the card and the tab under
    /// every answer, and no reassurance is said beside it. The history starts on day 50 or 55.
    func testAOneOffHitBeforeTwoWatchedWeeksLeadsUnderEveryAnswer() throws {
        let model = "GPT-5.3-Codex-Spark"
        for from in [50.0, 55] {
            let r = F.Recorder(tool: .codex, account: F.codexKey)
            r.history(from: from * F.day, weekly: { _ in 25 }, models: { t in [(model, L(10, r.weeklyReset(t)))] })
            let d = F.deadline(week: 0)
            r.write(r.codex(five: L(5, d), weekly: L(25, d), models: [(model, L(100, d))], at: d - F.hour), at: d - F.hour)
            for answer in [nil] + WorkAnswer.allCases.map(Optional.some) {
                let state = answer.map { PlanCheckState(answer: .init($0, at: at())) } ?? .init()
                let (result, panel) = try evaluate(r, state: state)
                let label = "day \(from) \(String(describing: answer)): \(result.conclusion)"
                let rec = result.recommendation(table: try PlanCheckTestTable.load())
                XCTAssertEqual(rec.heading, .keepForNow, label)
                XCTAssertNotEqual(rec.note, .noLimitInTheWay, label)
                XCTAssertFalse(everything(panel).contains(Self.noLimit), "\(label): \(everything(panel))")
                let first = panel.recommendation.reason.components(separatedBy: ". ").first ?? ""
                XCTAssertTrue(first.contains(model), "\(label): \(panel.recommendation.reason)")
                XCTAssertTrue(panel.reasonLines(showFinding: true).first?.contains(model) == true,
                              "\(label): \(panel.reasonLines(showFinding: true))")
            }
        }
    }

    // MARK: The facts under a recommendation: one list, whatever the answer

    /// Every answer state: none, then each answer.
    static let answers: [WorkAnswer?] = [nil] + WorkAnswer.allCases.map(Optional.some)

    /// The card's first sentence.
    private func cardFirst(_ p: PlanCheckPanel) -> String {
        p.recommendation.reason.components(separatedBy: ". ").first ?? ""
    }

    /// The words that name a limit in a fact line.
    private func names(_ limit: PlanCheckLimit) -> String {
        if let model = limit.model { return model }
        if limit.isMonthly { return "monthly limit" }
        if limit.isFiveHour { return "5-hour limit" }
        return "weekly limit"
    }

    /// A counted model hit with the open week at 92 %: the hit leads the card and the tab, the
    /// open week's warning follows it, and nothing says no limit was in the way. History from day
    /// 50 or 55, every answer.
    func testACountedHitLeadsAndTheOpenWeeksWarningFollows() throws {
        let model = "GPT-5.3-Codex-Spark"
        for from in [50.0, 55] {
            let r = F.Recorder(tool: .codex, account: F.codexKey)
            r.history(from: from * F.day, weekly: { t in t >= 62 * F.day ? 92 : 25 },
                      models: { t in [(model, L(10, r.weeklyReset(t)))] })
            let d = F.deadline(week: 0)
            r.write(r.codex(five: L(5, d), weekly: L(25, d), models: [(model, L(100, d))], at: d - F.hour), at: d - F.hour)
            for answer in Self.answers {
                let state = answer.map { PlanCheckState(answer: .init($0, at: at())) } ?? .init()
                let (result, panel) = try evaluate(r, state: state)
                let label = "day \(from) \(String(describing: answer)): \(result.conclusion)"
                let tab = panel.reasonLines(showFinding: true)
                XCTAssertTrue(cardFirst(panel).contains(model), "\(label): \(panel.recommendation.reason)")
                XCTAssertTrue(tab.first?.contains(model) == true, "\(label): \(tab)")
                let warning = try XCTUnwrap(tab.firstIndex(of: "Your weekly limit is tight this week."), "\(label): \(tab)")
                XCTAssertGreaterThan(warning, 0, "\(label): \(tab)")
                XCTAssertFalse(everything(panel).contains(Self.noLimit), "\(label): \(everything(panel))")
                XCTAssertEqual(tab.count, Set(tab).count, "\(label): \(tab)")
            }
        }
    }

    /// A full Plus history at 25 % with one 30-minute weekly block before the reset: the weekly
    /// limit's hit leads the card and the tab, under every answer, Often included.
    func testOneShortWeeklyBlockLeadsUnderEveryAnswer() throws {
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(weekly: { _ in 25 })
        r.weeklyRunOut(before: F.deadline(week: 0))
        for answer in Self.answers {
            let state = answer.map { PlanCheckState(answer: .init($0, at: at())) } ?? .init()
            let (result, panel) = try evaluate(r, state: state)
            let label = "\(String(describing: answer)): \(result.conclusion)"
            XCTAssertTrue(result.recommendation(table: try PlanCheckTestTable.load()).countedHit, label)
            XCTAssertTrue(cardFirst(panel).hasPrefix("Your weekly limit ran out"), "\(label): \(panel.recommendation.reason)")
            XCTAssertTrue(panel.reasonLines(showFinding: true).first?.hasPrefix("Your weekly limit ran out") == true,
                          "\(label): \(panel.reasonLines(showFinding: true))")
            XCTAssertFalse(everything(panel).contains(Self.noLimit), "\(label): \(everything(panel))")
            // Said once.
            let tab = panel.reasonLines(showFinding: true)
            XCTAssertEqual(tab.filter { $0.contains("weekly limit ran out") }.count, 1, "\(label): \(tab)")
        }
    }

    /// The open week is its own fact: Plus at 25 %, Spark full on two completed weeks' last days
    /// and again from day 62, in the open week (or at 92 % there). Whatever the answer, the
    /// completed weeks' count stays and the tab says the open week too, once.
    func testTheOpenWeekIsSaidBesideTheSameLimitsCount() throws {
        let model = "GPT-5.3-Codex-Spark"
        for open in [100.0, 92] {
            let r = F.Recorder(tool: .codex, account: F.codexKey)
            r.history(weekly: { _ in 25 }, models: { t in
                let high = (44 * F.day..<45 * F.day).contains(t) || (58 * F.day..<59 * F.day).contains(t)
                return [(model, L(high ? 100 : t >= 62 * F.day ? open : 10, r.weeklyReset(t)))]
            })
            for answer in Self.answers {
                let state = answer.map { PlanCheckState(answer: .init($0, at: at())) } ?? .init()
                let (result, panel) = try evaluate(r, state: state)
                let label = "\(open)% \(String(describing: answer)): \(result.conclusion)"
                let tab = panel.reasonLines(showFinding: true)
                XCTAssertTrue(tab.contains { $0.contains(model) && $0.contains("2 of the last 4 weeks") }, "\(label): \(tab)")
                let thisWeek = tab.filter { $0.contains("this week") }
                XCTAssertEqual(thisWeek.count, 1, "\(label): \(tab)")
                XCTAssertTrue(thisWeek.first?.contains(model) == true, "\(label): \(tab)")
                if open < 100 {
                    XCTAssertTrue(thisWeek.first?.contains("tight") == true, "\(label): \(tab)")
                } else {
                    XCTAssertTrue(thisWeek.first.map { $0.contains("reached") || $0.contains("ran out") } == true,
                                  "\(label): \(tab)")
                }
                XCTAssertFalse(everything(panel).contains(Self.noLimit), "\(label): \(everything(panel))")
                XCTAssertEqual(tab.count, Set(tab).count, "\(label): \(tab)")
            }
        }
    }

    /// Every fixture with a counted hit, under every answer state: the card names one of the
    /// limits that ran out, the tab names each, and neither says no limit was in the way.
    func testEveryCountedHitIsNamedOnTheCardAndTheTab() throws {
        let table = try PlanCheckTestTable.load()
        // Each fixture and its panel worked out on any core; checked in order below.
        let work = (F.names + ["one-window-90"]).flatMap { name in Self.answers.map { (name, $0) } }
        let made = Concurrently.map(work) { name, answer -> (F.Fixture, PlanCheckPanel)? in
            F.fixture(name, table: table, choices: answer.map { [.answer($0)] } ?? []).map { ($0, $0.panel) }
        }
        var checked = 0
        for ((name, answer), made) in zip(work, made) {
            let (f, p) = try XCTUnwrap(made, name)
            let rec = f.result.recommendation(table: f.context.table, identified: f.context.identified)
            guard rec.countedHit else { continue }
            checked += 1
            let label = "\(name) \(String(describing: answer)): \(f.result.conclusion)"
            let tab = p.reasonLines(showFinding: true).joined(separator: " ")
            // While blocked the finding stays first (ruling 28 b), and the hit follows it.
            let card = p.recommendation.urgent ? p.recommendation.reason : cardFirst(p)
            XCTAssertTrue(rec.hits.contains { card.contains(names($0.limit)) }, "\(label): card \(p.recommendation.reason)")
            for hit in rec.hits {
                XCTAssertTrue(tab.contains(names(hit.limit)), "\(label): \(hit.limit) not in \(tab)")
            }
            XCTAssertFalse(everything(p).contains(Self.noLimit), "\(label): \(everything(p))")
        }
        XCTAssertGreaterThan(checked, 30)
    }

    /// The reminder looks for a next plan in the plan table, not among the action's options:
    /// Plus that fits, or Pro in its first days, with Once and no spending.
    func testBoughtCreditsReminderReadsThePlanTable() throws {
        let check = "Check what the credits cost you against the price of a larger plan."
        for name in ["fits", "first-days"] {
            let f = try fixture(name, .once, more: [.adjustments([.boughtCredits])])
            XCTAssertTrue(f.panel.recommendation.notes.contains(check), "\(name): \(f.panel.recommendation.notes)")
        }
    }
}
