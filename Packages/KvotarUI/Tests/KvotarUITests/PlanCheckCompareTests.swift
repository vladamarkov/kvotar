import XCTest
import KvotarCore
@testable import KvotarUI

/// Compare plans (docs/spec/plan-check-v2.md, "Compare plans"): every sentence of the sheet, from
/// synthetic histories run through the real rules and `PlanCheckResult.compare`.
final class PlanCheckCompareTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    /// Claude Max confirmed, read every four hours for eight weeks and more, the weekly and
    /// 5-hour readings given by `weekly` and `five`; evaluated on day 59.5, while the table's ratios
    /// are current. Fable readings where `fable` gives one.
    /// `credential` "pro" reads Claude Pro instead; `fiveAt` says when a 5-hour reading is written.
    static func max(weekly: @escaping (TimeInterval) -> Double, five: Double = 5,
                    fable: ((TimeInterval) -> Double)? = nil, state: PlanCheckState = .init(),
                    asOf: TimeInterval = 59.5, credential: String = "max",
                    fiveAt: (TimeInterval) -> Bool = { _ in true }) throws -> PlanCheckFixtures.Fixture {
        let table = try PlanCheckTestTable.load()
        let r = PlanCheckFixtures.Recorder(tool: .claude, account: AccountKey(rawValue: "claude:synthetic-compare"))
        var at: TimeInterval = 0
        while at <= asOf * 86_400 - 3_600 {
            let reset = r.weeklyReset(at)
            r.write(r.claude(five: fiveAt(at) ? .init(five, at + 5 * 3_600) : nil, weekly: .init(weekly(at), reset),
                             models: fable.map { [("Fable", .init($0(at), reset))] } ?? [], credential: credential,
                             tier: credential == "max" ? "default_claude_max_5x" : nil, at: at), at: at)
            at += 4 * 3_600
        }
        let result = r.evaluate(asOf: asOf * 86_400, table: table, state: state)
        return .init(name: "compare-max", result: result,
                     context: .init(email: "ana@example.com", table: table,
                                    now: PlanCheckFixtures.base + asOf * 86_400))
    }

    private func sheet(_ f: PlanCheckFixtures.Fixture, _ target: PlanComparison.Target?,
                       _ range: PlanComparison.Range = .eight) -> PlanCheckCompareSheet {
        PlanCheckDisplay.compareSheet(f.panel.plans, target: target, range: range)
    }

    private func rows(_ s: PlanCheckCompareSheet, _ name: String) throws -> [PlanCheckCompareSheet.Row] {
        try XCTUnwrap(s.limits.first { $0.name == name }, "\(s.limits.map(\.name))").rows
    }

    private static let pro = PlanComparison.Target.plan("claude-pro")
    private static let ultra = PlanComparison.Target.plan("claude-ultra")

    // MARK: The scale

    /// The current plan at 100%, named plans where a weekly ratio places them, prices where the
    /// developer pays; any other position is a custom share.
    func testTheScaleNamesPlansWhereAWeeklyRatioExists() throws {
        let f = try Self.max(weekly: { _ in 14 }, five: 12)
        let s = sheet(f, nil)
        XCTAssertEqual(s.marks.map(\.name), ["Pro", "Max", "Ultra"])
        XCTAssertEqual(s.marks.map(\.percent), [20, 100, 200])
        XCTAssertEqual(s.marks.map(\.price), ["$20/mo", nil, "$200/mo"])
        XCTAssertEqual(s.marks.map(\.spoken), ["Pro, 20% of your current weekly allowance", "Max, current plan",
                                              "Ultra, 200% of your current weekly allowance"])
        XCTAssertEqual([s.minimum, s.maximum], [5, 200])
        XCTAssertEqual([s.value, s.caption, s.selected], ["100%", "of your current weekly allowance", "Current plan"])
        XCTAssertEqual(s.sliderValueSpoken, "100% of your current weekly allowance, Current plan")
        XCTAssertNil(s.price, "no difference beside the current plan")
        XCTAssertEqual(PlanCheckDisplay.target(at: 20, in: f.panel.plans), Self.pro)
        XCTAssertEqual(PlanCheckDisplay.target(at: 199.6, in: f.panel.plans), Self.ultra)
        XCTAssertNil(PlanCheckDisplay.target(at: 100, in: f.panel.plans))
        XCTAssertEqual(PlanCheckDisplay.target(at: 73.4, in: f.panel.plans), .custom(percent: 73))
        let custom = sheet(f, .custom(percent: 73))
        XCTAssertEqual([custom.value, custom.selected], ["73%", "Custom allowance"])
        XCTAssertEqual(custom.sliderValueSpoken, "73% of your current weekly allowance")
        XCTAssertEqual(custom.rowsTitle, "Usage at 73% of your current allowance")
        // A company pays: no list prices on the scale.
        let company = try Self.max(weekly: { _ in 14 }, state: .init(payer: .init(.company, at: 0)))
        XCTAssertEqual(sheet(company, nil).marks.map(\.price), [nil, nil, nil])
        // No ratio for any Codex pair: the current plan alone, and the custom share.
        let codex = try PlanCheckTestTable.fixture("fits")
        XCTAssertEqual(sheet(codex, nil).marks.map(\.name), ["Plus"])
        XCTAssertEqual(sheet(codex, nil).ranges.map(\.label), ["4 weeks", "8 weeks", "12 weeks"])
    }

    // MARK: The spec's example decisions

    /// 14% weekly and 12% on the 5-hour limit, a fifth of each: 70% and 60%; the subscription
    /// costs $80 less; the credit-paid model is named at once.
    func testTheSmallerPlanAtFourteenPercent() throws {
        let s = sheet(try Self.max(weekly: { _ in 14 }, five: 12), Self.pro)
        XCTAssertEqual(s.selected, "Pro")
        XCTAssertEqual(s.value, "20%")
        XCTAssertEqual(s.price, "$80 less per month")
        XCTAssertEqual(s.summaryTitle, "Your weekly use would fit.")
        XCTAssertEqual(s.summary, [
            "Your busiest week, the week to Mar 15, would use about 70% of the weekly allowance.",
            "On the 5-hour limit, your busiest week would use about 60% of it.",
            "Pro has about a fifth of Max’s weekly allowance and a fifth of Max’s 5-hour allowance, as the provider states.",
            "On Pro, Fable is paid with credits, so what it would cost isn’t known.",
        ])
        XCTAssertEqual(s.rowsTitle, "Usage on Pro")
        XCTAssertEqual(s.limits.map(\.name), ["Weekly", "5-hour"])
        XCTAssertEqual(try rows(s, "Weekly").map(\.value), Array(repeating: "70%", count: 8))
        XCTAssertEqual(try rows(s, "5-hour").map(\.value), Array(repeating: "60%", count: 8))
        XCTAssertEqual(try rows(s, "Weekly").first?.spoken, "Week to Mar 15: 70%.")
        XCTAssertEqual(try rows(s, "Weekly").map(\.label).last, "Week to Jan 25")
    }

    /// The main advice for the same histories (decision rule 3): 14% and exactly 16% suggest the
    /// cheaper plan with the estimate said; 22% and 16.01% keep the plan, the option left here:
    /// under that Keep heading the tab offers Compare plans alone.
    func testTheMainAdviceFollowsDecisionRuleThree() throws {
        for (weekly, keep) in [(14.0, false), (16, false), (16.01, true), (22, true)] {
            let f = try Self.max(weekly: { _ in weekly }, five: 12)
            let p = f.panel
            if keep {
                XCTAssertEqual(p.advice, .none, "\(weekly)")
                XCTAssertEqual(p.compare, PlanCheckDisplay.comparePlans, "\(weekly)")
            } else if case .shown = p.advice {} else { XCTFail("\(weekly): \(p.advice)") }
            let s = try XCTUnwrap(PlanCheckTestTable.suggestion(f.result, context: f.context), "\(weekly)")
            XCTAssertEqual(s.opens, .comparison)
            XCTAssertEqual(s.title, keep ? "Keep Max for now." : "Consider Pro if it includes the features you use.", "\(weekly)")
            XCTAssertEqual(s.line, keep ? "Your readings don’t establish 20% spare capacity on every limit of Pro."
                           : "Estimated room left on both weekly and 5-hour limits was at least 20%.", "\(weekly)")
            XCTAssertFalse((s.line ?? "").contains("$"), "no price difference on the main screen")
        }
    }

    /// 22%: over a fifth in every week, by about 10%.
    func testTwentyTwoPercentIsTooSmall() throws {
        let s = sheet(try Self.max(weekly: { _ in 22 }, five: 12), Self.pro)
        XCTAssertEqual(s.summaryTitle, "Pro looks too small.")
        XCTAssertEqual(s.summary.first,
                       "Your weekly use would have been over it in 8 of 8 weeks. The busiest was the week to Mar 15, at 110%.")
        let first = try XCTUnwrap(try rows(s, "Weekly").first)
        XCTAssertEqual(first.value, "110%")
        XCTAssertTrue(first.over)
        XCTAssertEqual(first.spoken, "Week to Mar 15: 110%, over the allowance.")
    }

    /// 16% is exactly 80% of a fifth; 16.01% is over it before rounding but still written 80%,
    /// and neither is over the allowance.
    func testSixteenPercentAndJustAbove() throws {
        for weekly in [16.0, 16.01] {
            let s = sheet(try Self.max(weekly: { _ in weekly }, five: 12), Self.pro)
            XCTAssertEqual(s.summaryTitle, "Your weekly use would fit.", "\(weekly)")
            XCTAssertEqual(s.summary.first, "Your busiest week, the week to Mar 15, would use about 80% of the weekly allowance.")
            XCTAssertEqual(try rows(s, "Weekly").map(\.value), Array(repeating: "80%", count: 8))
            XCTAssertFalse(try rows(s, "Weekly").contains(where: \.over))
        }
    }

    /// A custom 75% is three quarters of today's allowance: 60% of today is 80% of it, 75% is
    /// exactly full, 90% is over.
    func testACustomShareOfTodaysAllowance() throws {
        let sixty = sheet(try Self.max(weekly: { _ in 60 }), .custom(percent: 75), .four)
        XCTAssertEqual(try rows(sixty, "Weekly").map(\.value), ["80%", "80%", "80%", "80%"])
        let full = sheet(try Self.max(weekly: { _ in 75 }), .custom(percent: 75), .four)
        XCTAssertEqual(full.summaryTitle, "Your busiest week would use the full allowance.")
        XCTAssertEqual(full.summary.first, "Your weekly use in the week to Mar 15 would fill it exactly, with no room to spare.")
        XCTAssertEqual(try rows(full, "Weekly").first?.spoken, "Week to Mar 15: 100%, exactly full.")
        let over = sheet(try Self.max(weekly: { _ in 90 }), .custom(percent: 75), .four)
        XCTAssertEqual(over.summaryTitle, "This allowance looks too small.")
        XCTAssertEqual(try rows(over, "Weekly").first?.value, "120%")
    }

    /// A larger plan the busiest week would use under half of: oversized, with its price, the
    /// derived ratio said as an estimate, and no 5-hour limit said as that.
    func testAnOversizedUpgrade() throws {
        let s = sheet(try Self.max(weekly: { _ in 14 }, five: 12), Self.ultra)
        XCTAssertEqual(s.price, "$100 more per month")
        XCTAssertEqual(s.summaryTitle, "Ultra looks larger than you need.")
        // c6-2: the difference is said once, by the price beside the selection; the estimate and
        // the verified-account condition are pinned with the verdict.
        XCTAssertEqual(s.summary, [
            "Even your busiest week, the week to Mar 15, would use about 7% of it. Your current plan already covered every week shown.",
            "Estimated: Ultra has about twice Max’s weekly allowance, worked out from two published figures.",
            "Ultra has no 5-hour limit for a verified account.",
        ])
        XCTAssertEqual(s.pinned, [
            "Estimated: Ultra has about twice Max’s weekly allowance, worked out from two published figures.",
            "Ultra has no 5-hour limit for a verified account.",
        ])
        XCTAssertEqual(s.details, [
            "Even your busiest week, the week to Mar 15, would use about 7% of it. Your current plan already covered every week shown.",
        ])
        XCTAssertEqual(try rows(s, "Weekly").first?.notes, ["Estimated"])
        let five = try XCTUnwrap(s.limits.first { $0.name == "5-hour" })
        XCTAssertEqual(five.note, "Ultra has no 5-hour limit for a verified account.")
        XCTAssertEqual(five.rows.first?.spoken, "Week to Mar 15: not projected.")
        XCTAssertNil(five.rows.first?.fraction)
    }

    // MARK: Model limits, gaps and caps

    /// Ruling 28 e: Max → Ultra projects Fable at twice Max's allowance, always as an estimate,
    /// said in the multiplier line.
    func testUltraProjectsFableAsAnEstimate() throws {
        let f = try Self.max(weekly: { _ in 14 }, five: 12, fable: { _ in 30 })
        let s = sheet(f, Self.ultra, .four)
        let fable = try XCTUnwrap(s.limits.first { $0.name == "Fable weekly" })
        XCTAssertNil(fable.note)
        XCTAssertEqual(fable.rows.map(\.value), ["15%", "15%", "15%", "15%"])
        XCTAssertTrue(fable.rows.allSatisfy { $0.notes.contains("Estimated") }, "\(fable.rows.map(\.notes))")
        XCTAssertTrue(s.pinned.contains(
            "Estimated: Ultra has about twice Max’s weekly allowance and twice Max’s Fable weekly allowance, worked out from two published figures."),
            s.pinned.description)
    }

    /// A model limit no ratio projects keeps its weeks and says why; a custom share applies to it.
    func testAModelLimitWithoutARatioSaysWhy() throws {
        let f = try Self.max(weekly: { _ in 14 }, five: 12, fable: { _ in 30 })
        let s = sheet(f, Self.pro, .four)
        let fable = try XCTUnwrap(s.limits.first { $0.name == "Fable weekly" })
        XCTAssertEqual(fable.note, "No published figure says how much Fable use Pro includes, so these weeks aren’t projected. A custom allowance applies to it.")
        XCTAssertEqual(fable.rows.count, 4)
        XCTAssertTrue(s.summary.contains("Fable has its own limit, and no published figure says how much Pro includes."))
        let custom = sheet(f, .custom(percent: 50), .four)
        XCTAssertNil(custom.limits.first { $0.name == "Fable weekly" }?.note)
        XCTAssertEqual(try rows(custom, "Fable weekly").map(\.value), ["60%", "60%", "60%", "60%"])
    }

    /// Weeks that hit the limit on the current plan are only a lower bound against a smaller
    /// allowance, and the summary says use beyond it isn't known.
    func testCappedWeeksAreAtLeast() throws {
        let s = sheet(try PlanCheckTestTable.fixture("max"), .custom(percent: 75), .four)
        let hit = try XCTUnwrap(try rows(s, "Weekly").first)
        XCTAssertEqual(hit.value, "≥133%")
        XCTAssertEqual(hit.notes, ["Full on your plan"], "the ≥ says it is a minimum")
        XCTAssertEqual(hit.spoken, "Week to Mar 15: at least 133%, over the allowance, full on your plan.")
        XCTAssertFalse(s.summary.contains("In 2 weeks a limit was full on your plan, so use beyond it isn’t known."),
                       "too small on a recorded minimum: caps can't reverse it (ruling 18a)")
        let current = sheet(try PlanCheckTestTable.fixture("max"), nil)
        XCTAssertEqual(current.summaryTitle, "Kvotar can’t tell whether this would be enough.")
        XCTAssertEqual(try rows(current, "Weekly").first?.spoken, "Week to Mar 15: at least 100%, full on your plan.",
                       "a bound is never called exactly full")
    }

    /// No week with a reading: no maximum, no share, no hit rate.
    func testNoUsablePeriods() throws {
        let s = sheet(try PlanCheckTestTable.fixture("nothing-read"), nil)
        XCTAssertEqual(s.summaryTitle, "No week in the last 8 has a reading to compare.")
        XCTAssertEqual(s.summary, ["Kvotar compares plans from completed weeks with readings, and none of these has one yet."])
        XCTAssertTrue(s.limits.flatMap(\.rows).allSatisfy { $0.value.isEmpty && $0.fraction == nil })
        XCTAssertEqual(s.account, "Codex")
    }

    /// Gaps stay gaps, and the assumption is said beside the result.
    func testGapsAndTheAssumedPlan() throws {
        let s = sheet(try PlanCheckTestTable.fixture("claude-max-model"), nil)
        XCTAssertEqual(s.assumes, "Assumes you were on Claude Max the whole time.")
        XCTAssertTrue(s.summary.contains("6 of the 8 weeks have no reading."), "\(s.summary)")
        let gap = try XCTUnwrap(try rows(s, "Weekly").last)
        XCTAssertEqual(gap.value, "")
        XCTAssertEqual(gap.notes, ["No reading"])
        XCTAssertEqual(gap.spoken, "Week to Jan 25: no reading.")
        XCTAssertNil(sheet(try PlanCheckTestTable.fixture("company-paid"), nil).assumes)
    }

    /// The range chooses the weeks, newest first, and nothing else.
    func testTheRangeChoosesTheWeeks() throws {
        let f = try Self.max(weekly: { _ in 14 }, five: 12, asOf: 59.5)
        for range in PlanComparison.Range.allCases {
            let s = sheet(f, Self.pro, range)
            let weekly = try rows(s, "Weekly")
            XCTAssertEqual(weekly.count, range.rawValue, "\(range): a week before the record keeps its place")
            // Readings start on day 0: eight whole weeks, and the three days before the first.
            XCTAssertEqual(weekly.filter { !$0.value.isEmpty }.count, [4: 4, 8: 8, 12: 9][range.rawValue], "\(range)")
            XCTAssertEqual(s.range, range)
            XCTAssertEqual(s.marks, sheet(f, Self.pro).marks)
        }
    }

    // MARK: Final review and ruling 18

    /// Ruling 18: Fable 84 → 30 → 67 in one week on Max is at least 121% of today's allowance.
    /// With the current plan selected the title names the limit; the summary lists only what
    /// could reverse "too small"; the row says "≥" and not "At least" beside it.
    func testAProvenExcessOnTheCurrentPlanNamesTheLimit() throws {
        let day = 86_400.0
        let f = try Self.max(weekly: { _ in 14 }, five: 12, fable: { t in
            switch t {
            case 53 * day..<55 * day: return 84
            case 55 * day..<55.5 * day: return 30
            case 55.5 * day..<59 * day: return 67
            default: return 10
            }
        })
        let s = sheet(f, nil)
        XCTAssertEqual(s.summaryTitle, "Your Fable weekly limit is too small on Max.")
        XCTAssertEqual(s.summary, ["Your Fable weekly use would have been over it in 1 of 8 weeks. The busiest was the week to Mar 15, at ≥121%."])
        let row = try XCTUnwrap(try rows(s, "Fable weekly").first { $0.value.hasPrefix("≥") })
        XCTAssertEqual(row.value, "≥121%")
        XCTAssertFalse(row.notes.contains("At least"), "\(row.notes)")
        XCTAssertEqual(row.spoken, "Week to Mar 15: at least 121%, over the allowance.")
        // A smaller plan named on the scale keeps the generic title.
        XCTAssertEqual(sheet(f, .custom(percent: 50)).summaryTitle, "This allowance looks too small.")
    }

    /// Ruling 18a: a fit still lists what could reverse it, each fact once: a full week is not
    /// also a week whose most is unknown.
    func testAFullWeekIsSaidOnce() throws {
        let s = sheet(try PlanCheckTestTable.fixture("max"), .custom(percent: 200))
        XCTAssertTrue(s.summary.contains("In 2 weeks a limit was full on your plan, so use beyond it isn’t known."), "\(s.summary)")
        XCTAssertFalse(s.summary.contains { $0.hasPrefix("For 2 weeks") || $0.hasPrefix("2 weeks were only partly") }, "\(s.summary)")
    }

    /// Final review 6: a monthly-only account is compared on its monthly limit; no weekly limit
    /// shows as eight missing weeks beside eight monthly figures.
    func testAMonthlyOnlyAccountHasNoMissingWeeklyLimit() throws {
        let s = sheet(try PlanCheckTestTable.fixture("monthly-company"), nil)
        XCTAssertEqual(s.limits.map(\.name), ["Monthly"])
        XCTAssertFalse(s.summary.contains { $0.contains("no reading") }, "\(s.summary)")
    }

    /// Final review 7: a saved reset that kept the week open is not a full week, in the row and
    /// in the summary.
    func testASavedResetIsNotAFullWeek() throws {
        let s = sheet(try PlanCheckTestTable.fixture("weekly-saved-reset"), nil)
        // The saved reset kept its deadline: one window, to Mar 1.
        let saved = try XCTUnwrap(try rows(s, "Weekly").first { $0.label == "Week to Mar 1" })
        XCTAssertEqual(saved.value, "≥97%", "92 %, then 5 after the refill, in one window")
        XCTAssertEqual(saved.notes, ["Saved reset used"])
        XCTAssertEqual(saved.spoken, "Week to Mar 1: at least 97%, saved reset used.")
        XCTAssertTrue(s.summary.contains("In 1 week a limit was full on your plan, so use beyond it isn’t known."), "\(s.summary)")
        XCTAssertTrue(s.summary.contains("In 1 week a saved reset kept the limit open, so how much more you’d have used isn’t known."), "\(s.summary)")
    }

    /// Final review gap: one partial reading at 1% against 200% is "≥0.5%", never "≥<1%".
    func testAShareUnderOnePercent() {
        let half = PlanComparison.Share(value: 0.5, atLeast: true, estimated: false, assumed: false,
                                        versusTarget: .below, mostVersusTarget: nil)
        XCTAssertEqual(PlanCheckDisplay.shareText(half), "≥0.5%")
        let tiny = PlanComparison.Share(value: 0.04, atLeast: false, estimated: false, assumed: false,
                                        versusTarget: .below, mostVersusTarget: .below)
        XCTAssertEqual(PlanCheckDisplay.shareText(tiny), "<0.1%")
    }

    /// The new lines of the summary, word for word.
    func testTheOpenWeekAndUnwatchedLines() throws {
        let c = PlanComparison.compare(history: try PlanCheckTestTable.fixture("fits").result.weeklyHistory,
                                       current: nil, target: .custom(percent: 100), range: .eight, table: nil,
                                       asOf: PlanCheckFixtures.base)
        func line(_ u: PlanComparison.Unknown) -> String? {
            PlanCheckDisplay.unknownLine(u, c: c, targetName: "Ultra", outcomeHasNoFigures: false)
        }
        XCTAssertEqual(line(.openWeekRescued(.accountWeekly)), "This week a saved reset already refilled your weekly limit.")
        XCTAssertEqual(line(.openWeekExceeded(.accountWeekly)), "This week your use across resets has already gone past your weekly allowance.")
        XCTAssertEqual(line(.notWatched(limit: .accountFiveHour, weeks: 7)),
                       "Your 5-hour limit wasn’t watched throughout 7 of the 8 weeks, so Kvotar can’t tell whether your current plan was enough on it.")
        // Gaps on different dates are said for each limit, on its own weeks (final review 6).
        XCTAssertEqual(line(.gaps(limit: .accountWeekly, 2)), "Your weekly limit has no reading in 2 of its 8 weeks.")
    }

    /// Final review 2, Must 1: 84 → 35 → 46 in the open week on Max is a peak of 84%, a reading
    /// now of 46% and at least 95% across the reset; 100 → 0 → 5 is a past hit with 5% now. The
    /// veto stays, and neither is said as where the meter stands now.
    func testTheOpenWeekIsNotSaidAsTheReadingNow() throws {
        func open(_ a: Double, _ b: Double, _ c: Double) -> (TimeInterval) -> Double {
            { t in t < 59 * 86_400 ? 8 : t < 59.1 * 86_400 ? a : t < 59.25 * 86_400 ? b : c }
        }
        var s = sheet(try Self.max(weekly: open(84, 35, 46)), .custom(percent: 150))
        XCTAssertFalse(s.summary.contains { $0.contains("already at 90% or more") }, "\(s.summary)")
        XCTAssertTrue(s.summary.contains("This week your use across resets has already reached at least 95% of your weekly allowance."),
                      "\(s.summary)")
        s = sheet(try Self.max(weekly: open(100, 0, 5)), .custom(percent: 150))
        XCTAssertFalse(s.summary.contains { $0.contains("already full") }, "\(s.summary)")
        XCTAssertTrue(s.summary.contains("Your weekly limit already reached 100% this week."), "\(s.summary)")
    }

    /// Final review 2, Must 3: eight Pro weeks at 10% and one 5-hour reading, on day 58. Only the
    /// 5-hour limit misses its weeks: never "7 of the 8 weeks have no reading" beside
    /// eight weekly figures, on the current plan or on Max.
    func testOnlyTheLimitWithGapsIsNamed() throws {
        let f = try Self.max(weekly: { _ in 10 }, asOf: 60, credential: "pro", fiveAt: { $0 == 58 * 86_400 })
        XCTAssertNil(f.result.plan.pending)
        for target in [nil, PlanComparison.Target.plan("claude-max")] {
            let s = sheet(f, target)
            XCTAssertEqual(try rows(s, "Weekly").filter { !$0.value.isEmpty }.count, 8, "\(target as Any)")
            XCTAssertFalse(s.summary.contains { $0.contains("of the 8 weeks have no reading") }, "\(s.summary)")
            XCTAssertTrue(s.summary.contains("Your 5-hour limit has no reading in 7 of its 8 weeks."), "\(s.summary)")
            XCTAssertFalse(s.summary.contains { $0.hasPrefix("Your weekly limit has no reading") }, "\(s.summary)")
        }
    }

    /// Final review 2, Must 5: one partial Codex monthly reading of 1 credit out of 1,000 at a
    /// custom 200% proves at least 0.05%: the row, its spoken label and the summary say the same
    /// lower bound, never "<0.1%" beside "at least 0.1%".
    func testATinyLowerBoundKeepsItsPrecision() throws {
        let table = try PlanCheckTestTable.load()
        let r = PlanCheckFixtures.Recorder(tool: .codex, account: AccountKey(rawValue: "codex:synthetic-tiny"))
        let feb10 = PlanCheckFixtures.offset(2, 10), mar1 = PlanCheckFixtures.offset(3, 1)
        let limit = MonthlyLimit(limitAmount: 1_000, usedAmount: 1, remainingPercent: 99,
                                 resetsAt: PlanCheckFixtures.base + mar1)
        r.write(r.codex(plan: "business", monthly: limit, at: feb10), at: feb10)
        let asOf = PlanCheckFixtures.offset(3, 10)
        r.write(r.codex(plan: "business", monthly: MonthlyLimit(limitAmount: 1_000, usedAmount: 0, remainingPercent: 100,
                                                                resetsAt: PlanCheckFixtures.base + PlanCheckFixtures.offset(4, 1)),
                        at: asOf - 3_600), at: asOf - 3_600)
        let f = PlanCheckFixtures.Fixture(name: "tiny", result: r.evaluate(asOf: asOf, table: table),
                                          context: .init(email: "ana@example.com", table: table,
                                                         now: PlanCheckFixtures.base + asOf))
        let s = sheet(f, .custom(percent: 200))
        let row = try XCTUnwrap(s.limits.flatMap(\.rows).first { $0.label == "Week to Feb 10" }, "\(s.limits)")
        XCTAssertEqual(row.value, "≥0.05%")
        XCTAssertTrue(row.spoken.contains("at least 0.05%"), row.spoken)
        XCTAssertFalse(s.summary.contains { $0.contains("<0.1%") || $0.contains("at least 0.1%") }, "\(s.summary)")
        XCTAssertTrue(s.summary.contains { $0.contains("at least 0.05%") }, "\(s.summary)")
    }

    /// Start review gap 2: where the ratio is stated, a switch that can't be checked gives the
    /// limit's own reason, not the ratio's.
    func testADowngradeThatCantBeCheckedSaysWhy() {
        XCTAssertEqual(PlanCheckDisplay.downgradeNotRead(.accountFiveHour),
                       "Kvotar has no reading of your 5-hour limit, so it can’t check the room left on it.")
        XCTAssertEqual(PlanCheckDisplay.downgradeNotWatched(.accountWeekly),
                       "Kvotar didn’t watch your weekly limit through all eight weeks, so it can’t check the room left on it.")
    }

    /// Every sentence the sheet can show is free of polling words.
    func testNoSheetSentenceNamesPolling() throws {
        var texts: [String] = []
        for f in [try Self.max(weekly: { _ in 14 }, five: 12, fable: { _ in 30 }),
                  try PlanCheckTestTable.fixture("max"), try PlanCheckTestTable.fixture("claude-max-model"),
                  try PlanCheckTestTable.fixture("nothing-read"), try PlanCheckTestTable.fixture("five-hour-you-pay")] {
            for target in [nil, Self.pro, Self.ultra, .custom(percent: 40)] as [PlanComparison.Target?] {
                let s = sheet(f, target)
                texts += [s.title, s.account, s.value, s.caption, s.selected, s.sliderSpoken, s.sliderValueSpoken,
                          s.summaryTitle, s.rowsTitle, s.rangeSpoken, s.done] + s.summary + s.foot
                texts += s.marks.map(\.spoken) + s.ranges.map(\.label) + [s.price, s.assumes, s.priceLink].compactMap { $0 }
                texts += s.limits.flatMap { [$0.name] + [$0.note].compactMap { $0 } + $0.rows.flatMap { [$0.label, $0.spoken] + $0.notes } }
            }
        }
        XCTAssertGreaterThan(texts.count, 300)
        for text in texts { XCTAssertNil(UserCopyRules.pollingWord(in: text), text) }
    }
}



