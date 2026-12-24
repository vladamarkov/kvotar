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
        // c6-2: the difference is said once, by the price beside the selection. Item 58: one line
        // under the title, the estimate and the verified-account condition under Details.
        XCTAssertEqual(s.summary, [
            "Even your busiest week, the week to Mar 15, would use about 7% of it. Your current plan already covered every week shown.",
            "Estimated: Ultra has about twice Max’s weekly allowance, worked out from two published figures.",
            "Ultra has no 5-hour limit for a verified account.",
        ])
        XCTAssertEqual(s.lead,
            "Even your busiest week, the week to Mar 15, would use about 7% of it. Your current plan already covered every week shown.")
        XCTAssertEqual(s.details, [
            "Estimated: Ultra has about twice Max’s weekly allowance, worked out from two published figures.",
            "Ultra has no 5-hour limit for a verified account.",
        ])
        XCTAssertEqual(try rows(s, "Weekly").first?.notes, ["Estimated"])
        let five = try XCTUnwrap(s.limits.first { $0.name == "5-hour" })
        XCTAssertEqual(five.note, "Ultra has no 5-hour limit for a verified account.")
        XCTAssertEqual(five.rows.first?.spoken, "Week to Mar 15: not projected.")
        XCTAssertNil(five.rows.first?.fill)
        XCTAssertNil(five.rows.first?.track)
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
        XCTAssertTrue(s.details.contains(
            "Estimated: Ultra has about twice Max’s weekly allowance and twice Max’s Fable weekly allowance, worked out from two published figures."),
            s.details.description)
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
        // Item 58: "can't tell" leads with the figure, then the cause on its own limit.
        XCTAssertEqual(current.summaryTitle, "Weekly use on Max, week to Mar 15: at least 100%.")
        XCTAssertEqual(current.lead, "Your weekly limit was full in 2 weeks, so actual demand is unknown.")
        XCTAssertEqual(try rows(current, "Weekly").first?.spoken, "Week to Mar 15: at least 100%, full on your plan.",
                       "a bound is never called exactly full")
    }

    /// No week with a reading: no maximum, no share, no hit rate.
    func testNoUsablePeriods() throws {
        let s = sheet(try PlanCheckTestTable.fixture("nothing-read"), nil)
        XCTAssertEqual(s.summaryTitle, "No week in the last 8 has a reading to compare.")
        XCTAssertEqual(s.summary, ["Kvotar compares plans from completed weeks with readings, and none of these has one yet."])
        XCTAssertTrue(s.limits.flatMap(\.rows).allSatisfy { $0.value.isEmpty && $0.fill == nil && $0.track == nil })
        XCTAssertEqual(s.account, "Codex")
        XCTAssertNil(s.availability.shared)
        XCTAssertTrue(s.availability.byLimit.isEmpty)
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
            XCTAssertNil(s.availability.shared, "Claude keeps all dated slots, including unread ones")
            XCTAssertTrue(s.availability.byLimit.isEmpty)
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
        // Item 58: the cause line under the title says it, on its limit; Details doesn't repeat it.
        XCTAssertEqual(s.lead, "Your weekly limit was full in 2 weeks, so actual demand is unknown.")
        XCTAssertFalse(s.details.contains { $0.contains("full on your plan") }, "\(s.details)")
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
        XCTAssertEqual(s.lead, "Your weekly limit was full in 1 week, so actual demand is unknown.")
        XCTAssertTrue(s.details.contains("In 1 week a saved reset kept the limit open, so how much more you’d have used isn’t known."), "\(s.details)")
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
        XCTAssertEqual(s.lead, "Your weekly limit already reached 100% this week, so actual demand is unknown.")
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
        let said = [s.summaryTitle] + s.summary
        XCTAssertFalse(said.contains { $0.contains("<0.1%") || $0.contains("at least 0.1%") }, "\(said)")
        XCTAssertEqual(s.summaryTitle, "Monthly use at 200% of your allowance, week to Feb 10: at least 0.05%.")
        XCTAssertEqual(s.lead, "Use beyond what Kvotar recorded isn’t known.")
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
                texts += [s.lead, s.hint, s.smallerEnd, s.largerEnd, s.detailsLabel, s.hideDetailsLabel].compactMap { $0 }
                texts += [s.availability.shared].compactMap { $0 } + s.availability.byLimit.values
                texts += s.details + s.legend
                texts += s.limits.flatMap { [$0.name] + [$0.note].compactMap { $0 } + $0.rows.flatMap { [$0.label, $0.spoken] + $0.notes } }
            }
        }
        // Item 58: the Codex neighbour labels and their hint.
        for codex in [try PlanCheckTestTable.fixture("five-hour-you-pay"), try PlanCheckTestTable.fixture("company-paid")] {
            let s = sheet(codex, nil)
            texts += [s.hint, s.smallerEnd, s.largerEnd].compactMap { $0 }
        }
        XCTAssertGreaterThan(texts.count, 300)
        for text in texts { XCTAssertNil(UserCopyRules.pollingWord(in: text), text) }
    }

    // MARK: Item 58: the verdict, the bars, Codex labels

    /// Fable full in two weeks on Max, the weekly limit in another: compared with Ultra, demand
    /// is unknown. The title leads with Fable's figure, the line under it names each limit with
    /// its own count, Fable's rows come first, the rest keep their order, and Details holds every
    /// other fact once.
    func testCantTellLeadsWithTheFigure() throws {
        let day = 86_400.0
        let f = try Self.max(weekly: { t in (51 * day..<52 * day).contains(t) ? 100 : 14 }, five: 12, fable: { t in
            switch t {
            case 40 * day..<41 * day, 54 * day..<55 * day: return 100
            default: return 30
            }
        })
        let s = sheet(f, Self.ultra)
        // The weekly limit decides (its week is the latest at the top figure): its figure and its
        // count first, then Fable's own; the account's rows keep their order.
        XCTAssertEqual(s.summaryTitle, "Estimated weekly use on Ultra, week to Mar 8: at least 50%.")
        XCTAssertEqual(s.lead, "Your weekly limit was full in 1 week and Fable hit its limit in 2 weeks, so actual demand is unknown.")
        XCTAssertEqual(s.limits.map(\.name), ["Weekly", "5-hour", "Fable weekly"])
        XCTAssertFalse(s.details.contains { $0.contains("full on your plan") }, "the lead said it: \(s.details)")
        XCTAssertEqual(Set(s.details).count, s.details.count, "each once")
        XCTAssertFalse(s.details.contains { $0 == s.lead })
        XCTAssertTrue(s.details.contains { $0.hasPrefix("Estimated: Ultra has about twice") }, "\(s.details)")
        // Fable alone: the cause names it with its own count, never the total.
        let fableOnly = try Self.max(weekly: { _ in 14 }, five: 12, fable: { t in
            (40 * day..<41 * day).contains(t) || (54 * day..<55 * day).contains(t) ? 100 : 30
        })
        let fable = sheet(fableOnly, Self.ultra)
        XCTAssertEqual(fable.summaryTitle, "Estimated Fable use on Ultra, week to Mar 15: at least 50%.")
        XCTAssertEqual(fable.lead, "Fable hit its limit in 2 weeks, so actual demand is unknown.")
        XCTAssertEqual(fableOnly.result.compare(target: Self.ultra, range: .eight, table: fableOnly.panel.plans.table).deciding?.model, "Fable")
        XCTAssertEqual(fable.limits.map(\.name), ["Fable weekly", "Weekly", "5-hour"], "the deciding model first")
        // The current plan selected: no estimate, the plan's own name.
        XCTAssertEqual(sheet(fableOnly, nil).summaryTitle, "Fable use on Max, week to Mar 15: at least 100%.")
    }

    /// The assumption stays outside Details; Details holds the rest once.
    func testTheAssumptionIsOutsideDetails() throws {
        let s = sheet(try PlanCheckTestTable.fixture("claude-max-model"), nil)
        let assumes = try XCTUnwrap(s.assumes)
        XCTAssertFalse(s.details.contains(assumes))
        XCTAssertFalse(s.summary.contains(assumes))
        XCTAssertEqual(s.detailsLabel, "Details ›")
        XCTAssertEqual(s.hideDetailsLabel, "Hide details")
        XCTAssertEqual(Set(s.details).count, s.details.count)
        XCTAssertEqual(Set(s.summary), Set([s.lead].compactMap { $0 } + s.details))
    }

    /// A8: a week's fill is its recorded use on one fixed rail, the same whatever the target;
    /// the track is the selected allowance on the same rail; use past it is over.
    func testTheFillStaysAndTheTrackMoves() throws {
        let f = try Self.max(weekly: { _ in 14 }, five: 12, fable: { _ in 30 })
        let targets: [PlanComparison.Target?] = [nil, .custom(percent: 140), .custom(percent: 200), Self.pro,
                                                  Self.ultra, .custom(percent: 5)]
        let sheets = targets.map { sheet(f, $0) }
        let rail = 200.0
        for (target, s) in zip(targets, sheets) {
            let weekly = try XCTUnwrap(try rows(s, "Weekly").first)
            XCTAssertEqual(try XCTUnwrap(weekly.fill), 14 / rail, accuracy: 1e-9, "\(String(describing: target))")
            let percent: Double = { switch target {
            case nil: return 100
            case .custom(let p)?: return p
            case .plan(let id)?: return id == "claude-pro" ? 20 : 200
            } }()
            XCTAssertEqual(try XCTUnwrap(weekly.track), percent / rail, accuracy: 1e-9, "\(String(describing: target))")
            XCTAssertEqual(weekly.over, 14 > percent, "\(String(describing: target))")
            // The model row keeps its fill where it is projected, and has no bar where it isn't.
            let fable = try XCTUnwrap(try rows(s, "Fable weekly").first)
            if target == Self.pro { XCTAssertNil(fable.fill); XCTAssertNil(fable.track) }
            else { XCTAssertEqual(try XCTUnwrap(fable.fill), 30 / rail, accuracy: 1e-9) }
            for row in s.limits.flatMap(\.rows) {
                XCTAssertLessThanOrEqual(row.fill ?? 0, 1, "on the rail")
                XCTAssertLessThanOrEqual(row.track ?? 0, 1, "on the rail")
            }
        }
        // Ultra's Fable allowance is twice Max's: its track ends at 200% of today's.
        XCTAssertEqual(try XCTUnwrap(try rows(sheets[4], "Fable weekly").first?.track), 1, accuracy: 1e-9)
        // Exactly full, just over, zero, a gap.
        let at14 = try XCTUnwrap(try rows(sheet(f, .custom(percent: 14)), "Weekly").first)
        XCTAssertTrue(at14.full)
        XCTAssertFalse(at14.over)
        XCTAssertEqual(at14.fill, at14.track)
        let at13 = try XCTUnwrap(try rows(sheet(f, .custom(percent: 13)), "Weekly").first)
        XCTAssertTrue(at13.over)
        XCTAssertGreaterThan(try XCTUnwrap(at13.fill), try XCTUnwrap(at13.track))
        let zero = try XCTUnwrap(try rows(sheet(try Self.max(weekly: { _ in 0 }, five: 0), nil), "Weekly").first)
        XCTAssertEqual(zero.fill, 0, "no minimum length")
        let gap = try XCTUnwrap(try rows(sheet(try PlanCheckTestTable.fixture("claude-max-model"), nil), "Weekly").last)
        XCTAssertNil(gap.fill)
        XCTAssertNil(gap.track)
    }

    /// A8, review 1 finding 7: a Fable week at 300% of today's allowance (three refills) widens
    /// the rail to 300% for every target, Pro included, where Fable has no bar: the weekly row
    /// stays at 14/300 and each track is its allowance over 300; the Fable row runs past its track.
    func testABusyModelWeekWidensTheRailForEveryTarget() throws {
        let day = 86_400.0
        let f = try Self.max(weekly: { _ in 14 }, five: 12, fable: { t in
            switch t {
            case 52 * day..<53 * day, 53.5 * day..<55 * day, 55.5 * day..<58.5 * day: return 100
            case 53 * day..<53.5 * day, 55 * day..<55.5 * day: return 0
            default: return 10
            }
        })
        let rail = 300.0
        let targets: [(PlanComparison.Target?, Double)] = [(nil, 100), (Self.pro, 20), (Self.ultra, 200), (.custom(percent: 50), 50)]
        for (target, allowance) in targets {
            let s = sheet(f, target)
            let label = String(describing: target)
            let weekly = try XCTUnwrap(try rows(s, "Weekly").first)
            XCTAssertEqual(try XCTUnwrap(weekly.fill), 14 / rail, accuracy: 1e-9, label)
            XCTAssertEqual(try XCTUnwrap(weekly.track), allowance / rail, accuracy: 1e-9, label)
            XCTAssertFalse(weekly.over, label)
            let fable = try XCTUnwrap(try rows(s, "Fable weekly").first)
            if target == Self.pro {
                XCTAssertNil(fable.fill, "no Fable ratio to Pro: no bar")
                continue
            }
            XCTAssertEqual(try XCTUnwrap(fable.fill), 1, accuracy: 1e-9, "300% fills the widened rail: \(label)")
            XCTAssertTrue(fable.over, label)
            XCTAssertEqual(try XCTUnwrap(fable.track), (target == Self.ultra ? 200 : allowance) / rail, accuracy: 1e-9, label)
        }
        XCTAssertEqual(try rows(sheet(f, nil), "Fable weekly").first?.value, "≥300%")
    }

    /// Claude Pro: the scale reaches the largest named plan (Ultra, 1000%), and the rail with it.
    func testProReachesTheLargestMark() throws {
        let f = try Self.max(weekly: { _ in 40 }, five: 12, credential: "pro")
        let s = sheet(f, nil)
        XCTAssertEqual(s.maximum, try XCTUnwrap(s.marks.map(\.percent).max()).rounded(.up))
        XCTAssertGreaterThan(s.maximum, 200, "\(s.marks.map(\.percent))")
        let row = try XCTUnwrap(try rows(s, "Weekly").first)
        XCTAssertEqual(try XCTUnwrap(row.fill), 40 / s.maximum, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(row.track), 100 / s.maximum, accuracy: 1e-9)
        // M3: 5% on the wide rail is 5 ÷ the rail's maximum, however short.
        let five = sheet(f, .custom(percent: 5))
        XCTAssertEqual(try XCTUnwrap(try rows(five, "Weekly").first?.track), 5 / s.maximum, accuracy: 1e-9)
        XCTAssertTrue(try XCTUnwrap(try rows(five, "Weekly").first?.over))
        let top = sheet(f, .custom(percent: s.maximum))
        XCTAssertEqual(try XCTUnwrap(try rows(top, "Weekly").first?.track), 1, accuracy: 1e-9, "the track's end at the slider's")
    }

    // MARK: Codex

    /// Codex readings every 4 hours for `weeks` weeks on `plan`; `lastPlan` read in the last day
    /// (a change, pending); `disputed` read in the same hour as the last reading (contested).
    private func codex(plan: String?, state: PlanCheckState = .init(), weeks: Int = 3,
                       lastPlan: String? = nil, disputed: String? = nil) throws -> PlanCheckFixtures.Fixture {
        typealias F = PlanCheckFixtures
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        let end = Double(weeks) * 7 * F.day
        var t = 0.0
        while t < end {
            let due = (t / (7 * F.day)).rounded(.down) * 7 * F.day + 7 * F.day
            let word = t > end - F.day ? (lastPlan ?? plan) : plan
            r.write(r.codex(five: F.L(4, t + 5 * F.hour), weekly: F.L(30, due), plan: word, at: t), at: t)
            t += 4 * F.hour
        }
        if let disputed {
            let last = t - 4 * F.hour + 60
            let due = (last / (7 * F.day)).rounded(.down) * 7 * F.day + 7 * F.day
            r.write(r.codex(five: F.L(4, last + 5 * F.hour), weekly: F.L(30, due), plan: disputed, at: last), at: last)
        }
        let result = r.evaluate(asOf: end, table: table, state: state)
        return .init(name: "codex", result: result, context: .init(email: nil, table: table, now: F.base + end))
    }

    /// A9, R8: the neighbouring plans are plain labels under the slider's ends only on a
    /// settled, single plan row (the payer switch: testAPayerSwitchKeepsTheNamesAndDropsThePrices).
    func testCodexNeighboursOnlyOnASettledPlan() throws {
        let pro100 = sheet(try codex(plan: "prolite"), nil)
        XCTAssertEqual(pro100.smallerEnd, "Smaller: Plus · $20/mo")
        XCTAssertEqual(pro100.largerEnd, "Larger: Pro 200 · $200/mo")
        XCTAssertEqual(pro100.hint, "Drag to try a different allowance. Kvotar doesn’t know how much usage Plus or Pro 200 include, so they have no place on the scale.")
        XCTAssertEqual(pro100.marks.map(\.name), ["Pro 100"], "no mark added")
        let free = sheet(try codex(plan: "free"), nil)
        XCTAssertNil(free.smallerEnd)
        XCTAssertEqual(free.largerEnd, "Larger: Go · $8/mo")
        XCTAssertEqual(free.hint, "Drag to try a different allowance. Kvotar doesn’t know how much usage Go includes, so it has no place on the scale.")
        // The Business seat: smaller unknown, the larger only on a confirmed seat.
        let business = sheet(try codex(plan: "team"), nil)
        XCTAssertNil(business.smallerEnd)
        XCTAssertNil(business.largerEnd)
        XCTAssertEqual(business.hint, "Drag to try a different allowance. Plan sizes aren’t verified.")
        // No plan read: nothing to name.
        let unknown = try codex(plan: nil)
        XCTAssertNil(unknown.result.plan.row)
        XCTAssertNil(sheet(unknown, nil).smallerEnd)
        XCTAssertNil(sheet(unknown, nil).largerEnd)
        // Two plans read at once: contested, nothing named.
        let both = try codex(plan: "plus", disputed: "prolite")
        XCTAssertNotNil(both.result.plan.contested, "\(both.result.plan)")
        XCTAssertNil(sheet(both, nil).smallerEnd)
        XCTAssertNil(sheet(both, nil).largerEnd)
        // A plan that just changed: pending, nothing named.
        let changing = try codex(plan: "plus", lastPlan: "prolite")
        XCTAssertTrue(changing.result.plan.pending != nil || changing.result.plan.contested != nil, "\(changing.result.plan)")
        XCTAssertNil(sheet(changing, nil).smallerEnd)
        XCTAssertNil(sheet(changing, nil).largerEnd)
    }

    /// M4, review 1 G4, review 2: on one Pro 100 account, open in the window, clicking the payer
    /// to the company and back keeps both neighbours' names and drops, then restores, their
    /// prices, in the click's own frame and after the save and read.
    @MainActor
    func testAPayerSwitchKeepsTheNamesAndDropsThePrices() async throws {
        typealias F = PlanCheckFixtures
        let developer = try codex(plan: "prolite")
        let company = try codex(plan: "prolite", state: .init(payer: .init(.company, at: 0)))
        @MainActor final class Saved { var payer: PlanTable.Payer? }
        let saved = Saved()
        let panels: [PlanTable.Payer: PlanCheckPanel] = [.developer: developer.panel, .company: company.panel]
        let vm = PlanCheckViewModel(
            tools: [.codex], selected: .codex,
            load: { _, _ in
                let payer = await saved.payer ?? .developer
                return .panels(panels[payer]!, byPayer: panels.filter { $0.key != payer })
            },
            save: { _, _, choice in
                if case .payer(let p) = choice { await MainActor.run { saved.payer = p } }
            },
            copy: { _ in true }, clock: .fixed(developer.context.now))
        vm.accountChanged(.codex, to: F.codexKey)
        await vm.idle(.codex)
        vm.select(.codex)
        vm.open(.comparison)
        func ends() -> [String?] { [vm.compareSheet?.smallerEnd, vm.compareSheet?.largerEnd] }
        XCTAssertEqual(ends(), ["Smaller: Plus · $20/mo", "Larger: Pro 200 · $200/mo"])
        vm.clickPayer(.company)
        // No await between the click and these: the same frame, before the save or a read.
        XCTAssertEqual(vm.compareSheet?.smallerEnd, "Smaller: Plus", "at once")
        XCTAssertEqual(vm.compareSheet?.largerEnd, "Larger: Pro 200", "at once")
        XCTAssertNil(saved.payer, "not saved yet")
        for _ in 0..<1_000 where saved.payer != .company { await Task.yield() }
        await vm.idle(.codex)
        XCTAssertEqual(saved.payer, .company)
        XCTAssertEqual(vm.sheet, .comparison, "Compare plans stays open")
        XCTAssertEqual(ends(), ["Smaller: Plus", "Larger: Pro 200"], "after the read")
        XCTAssertEqual(vm.compareSheet?.hint, "Drag to try a different allowance. Kvotar doesn’t know how much usage Plus or Pro 200 include, so they have no place on the scale.")
        vm.clickPayer(.developer)
        XCTAssertEqual(vm.compareSheet?.smallerEnd, "Smaller: Plus · $20/mo", "at once")
        XCTAssertEqual(vm.compareSheet?.largerEnd, "Larger: Pro 200 · $200/mo", "at once")
        for _ in 0..<1_000 where saved.payer != .developer { await Task.yield() }
        await vm.idle(.codex)
        XCTAssertEqual(saved.payer, .developer)
        XCTAssertEqual(ends(), ["Smaller: Plus · $20/mo", "Larger: Pro 200 · $200/mo"])
    }

    /// R8: rows whose windows end on one day are told apart by their ranges, with the time where
    /// two meet on that day; the same words in the visible row, the spoken row and the verdict.
    /// The no-reading count is of the rows shown.
    func testCodexWindowsEndingOnOneDayAreLabelledByRange() throws {
        typealias F = PlanCheckFixtures
        let (d, h) = (F.day, F.hour)
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        func window(from: TimeInterval, due: TimeInterval, end: TimeInterval?, to: TimeInterval = 0, weekly: Double) {
            var t = from
            let last = end.map { $0 - 2 * h } ?? to
            while t <= last {
                let late = end.map { t >= $0 - d } ?? false
                r.write(r.codex(five: F.L(4, t + 5 * h), weekly: F.L(late ? weekly : min(weekly, 10), due), at: t), at: t)
                t += 4 * h
            }
        }
        window(from: 25 * d, due: 32 * d, end: 32 * d, weekly: 20)
        window(from: 32 * d, due: 39 * d, end: 36 * d, weekly: 94)
        window(from: 36 * d, due: 43 * d, end: 41 * d, weekly: 97)
        window(from: 41 * d, due: 48 * d, end: 41 * d + 8 * h, weekly: 97)
        window(from: 41 * d + 8 * h, due: 48 * d + 8 * h, end: nil, to: 47 * d, weekly: 20)
        let f = PlanCheckFixtures.Fixture(name: "same-day", result: r.evaluate(asOf: 47 * d, table: table),
                                          context: .init(email: nil, table: table, now: F.base + 47 * d))
        let s = sheet(f, nil)
        let weekly = try rows(s, "Weekly")
        let labels = weekly.map(\.label)
        XCTAssertEqual(Set(labels).count, labels.count, "\(labels)")
        let ranged = labels.filter { !$0.hasPrefix("Week to ") }
        XCTAssertEqual(ranged.count, 2, "the two windows that end on one day: \(labels)")
        XCTAssertTrue(ranged.allSatisfy { $0.contains(" – ") && ($0.contains("am") || $0.contains("pm")) }, "\(ranged)")
        XCTAssertTrue(s.rangeLabels)
        for row in weekly { XCTAssertTrue(row.spoken.hasPrefix(row.label + ":"), row.spoken) }
        // At 90% a same-day window decides: the verdict names it by its row's words and counts
        // the rows shown, as windows.
        let decided = sheet(f, .custom(percent: 90))
        let decidedRows = try rows(decided, "Weekly")
        XCTAssertEqual(decided.summaryTitle, "This allowance looks too small.")
        let shown = decidedRows.filter { $0.fill != nil }.count
        let over = decidedRows.filter(\.over).count
        XCTAssertLessThan(shown, 8, "a short denominator")
        XCTAssertGreaterThan(over, 0)
        let leads = ranged.compactMap { label in decidedRows.first { $0.label == label }.map { row in
            "Your weekly use would have been over it in \(over) of \(shown) windows. The busiest was the window \(label), at \(row.value)."
        } }
        XCTAssertTrue(leads.contains(decided.lead ?? ""), "\(decided.lead ?? "-") not one of \(leads)")
    }
}




extension PlanCheckCompareTests {
    static func codexPeriods(_ count: Int, unread: Int? = nil) throws -> PlanCheckFixtures.Fixture {
        typealias F = PlanCheckFixtures
        let table = try PlanCheckTestTable.load()
        let recorder = F.Recorder(tool: .codex, account: F.codexKey)
        let start = 3 * F.day
        let now = start + Double(count) * F.week + F.day
        var windows: [LimitWeeks.WindowSource] = []
        if let unread {
            let at = Int((F.base + start + Double(unread) * F.week).timeIntervalSince1970)
            windows.append(.init(start: at, scheduledEnd: at + Int(F.week), end: nil, width: Int(F.week)))
        }
        recorder.history(from: start, to: now, skip: { Int(($0 - start) / F.week) == unread })
        let result = recorder.evaluate(asOf: now, table: table, windows: windows)
        return .init(name: "codex", result: result, context: .init(email: nil, table: table, now: F.base + now))
    }

    func testAvailabilityCountsCompletedPeriodsIncludingUnreadOnes() throws {
        for count in [0, 1, 4, 12] {
            let f = try Self.codexPeriods(count, unread: count == 4 ? 1 : nil)
            XCTAssertNotNil(f.result.weeklyHistory.open)
            for range in PlanComparison.Range.allCases {
                let s = sheet(f, nil, range)
                let expected = min(count, range.rawValue)
                XCTAssertEqual(s.limits.first?.rows.count ?? 0, expected)
                let line = count == 1 ? "1 completed period available" : "4 completed periods available"
                XCTAssertEqual(s.availability.shared, count > 0 && count < range.rawValue ? line : nil)
                XCTAssertTrue(s.availability.byLimit.isEmpty)
                if count == 4 {
                    XCTAssertEqual(s.limits.count, 2)
                    XCTAssertEqual(try rows(s, "Weekly").filter { $0.notes == ["No reading"] }.count, 1)
                }
            }
        }
    }

    func testAvailabilityByLimitWhenTheRowsDiffer() throws {
        let one = try XCTUnwrap(sheet(Self.codexPeriods(1), nil).limits.first { $0.limit == .accountWeekly })
        let four = try XCTUnwrap(sheet(Self.codexPeriods(4), nil).limits.first { $0.limit == .accountFiveHour })
        let short = PlanCheckCompareSheet.Availability([one, four], range: .eight)
        XCTAssertNil(short.shared)
        XCTAssertEqual(short.byLimit, [.accountWeekly: "1 completed period available",
                                       .accountFiveHour: "4 completed periods available"])
        let mixed = PlanCheckCompareSheet.Availability([one, four], range: .four)
        XCTAssertNil(mixed.shared)
        XCTAssertEqual(mixed.byLimit, [.accountWeekly: "1 completed period available"])
    }
}
