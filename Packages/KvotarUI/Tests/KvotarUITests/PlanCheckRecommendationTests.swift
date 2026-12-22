import XCTest
import KvotarCore
@testable import KvotarUI

/// Ruling 28: one recommendation per account from the conclusion and the work-impact answer, worked
/// out in Core; its words in the display model. One test per cell of the table in 28 b.
final class PlanCheckRecommendationTests: XCTestCase {

    typealias F = PlanCheckFixtures
    typealias L = F.L
    typealias Heading = PlanCheckResult.Recommendation.Heading

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private func fixture(_ name: String, _ answer: WorkAnswer?, more: [PlanCheckChoice] = []) throws -> F.Fixture {
        try XCTUnwrap(F.fixture(name, table: try PlanCheckTestTable.load(),
                                choices: (answer.map { [.answer($0)] } ?? []) + more), name)
    }

    /// Core's heading and the panel's words for it agree.
    private func check(_ name: String, _ answer: WorkAnswer?, _ heading: Heading, _ text: String,
                       more: [PlanCheckChoice] = [], file: StaticString = #filePath, line: UInt = #line) throws {
        let f = try fixture(name, answer, more: more)
        let rec = f.result.recommendation(table: f.context.table, identified: f.context.identified)
        XCTAssertEqual(rec.heading, heading, "\(name), \(String(describing: answer)): \(f.result.conclusion)", file: file, line: line)
        XCTAssertEqual(f.panel.recommendation.heading, text, "\(name), \(String(describing: answer))", file: file, line: line)
    }

    private func evaluate(_ r: F.Recorder, asOf: TimeInterval = F.end, state: PlanCheckState = .init(),
                          identified: Bool = true) throws -> (PlanCheckResult, PlanCheckPanel) {
        let table = try PlanCheckTestTable.load()
        let result = r.evaluate(asOf: asOf, table: table, state: state)
        return (result, PlanCheckDisplay.panel(result, context: .init(email: nil, identified: identified, planBadge: nil,
                                                                      table: table, now: F.base + asOf)))
    }

    private func at(_ t: TimeInterval = F.end) -> Int { Int(F.base.timeIntervalSince1970 + t) }

    /// A fixture of the window's list under no answer or one answer, and its panel.
    private struct Answered: Sendable {
        let fixture: F.Fixture
        let panel: PlanCheckPanel
    }

    /// Every fixture of the window's list under no answer and each answer, worked out once on
    /// all cores for the tests that read them all: each is a value no test changes. Keyed by
    /// `key(name, answer)`; a fixture the list can't make has none.
    private static let answered: [String: Answered]? = {
        // First read by a test, after its setUp pinned the fixtures' time zone, as every test here does.
        guard let table = try? PlanCheckTestTable.load() else { return nil }
        let work = F.names.flatMap { name in ([nil] + WorkAnswer.allCases.map(Optional.some)).map { (name, $0) } }
        let made = Concurrently.map(work) { name, answer -> (String, Answered)? in
            guard let f = F.fixture(name, table: table, choices: answer.map { [.answer($0)] } ?? []) else { return nil }
            return (key(name, answer), Answered(fixture: f, panel: f.panel))
        }
        return Dictionary(uniqueKeysWithValues: made.compactMap { $0 })
    }()

    private static func key(_ name: String, _ answer: WorkAnswer?) -> String { "\(name) \(String(describing: answer))" }

    private func answered(_ name: String, _ answer: WorkAnswer?) throws -> Answered? {
        try XCTUnwrap(Self.answered)[Self.key(name, answer)]
    }

    // MARK: Downgrade test passes (Max, eight light weeks)

    func testDowngradePassesNever() throws {
        try check("compare-max", .never, .downgrade, "Consider downgrading")
        let p = try fixture("compare-max", .never).panel.recommendation
        XCTAssertEqual(p.kind, .change)
        XCTAssertEqual(p.whatToDo,
                       "Pro costs $80 less a month. Your busiest week would have used about 70% of its weekly allowance. Check that it includes the features you use.")
    }

    func testDowngradePassesOnceOrAFewTimes() throws {
        try check("compare-max", .once, .keep, "Keep Max")
        try check("compare-max", .aFewTimes, .keep, "Keep Max")
    }

    func testDowngradePassesOften() throws {
        try check("compare-max", .often, .keep, "Keep Max")
    }

    func testDowngradePassesNoAnswerOrNotSure() throws {
        try check("compare-max", nil, .downgrade, "Consider downgrading")
        try check("compare-max", .notSure, .downgrade, "Consider downgrading")
    }

    // MARK: Fits (Codex Plus at 30%)

    func testFitsNever() throws { try check("fits", .never, .keep, "Keep Plus") }

    func testFitsOnceOrAFewTimes() throws {
        try check("fits", .once, .keep, "Keep Plus")
        try check("fits", .aFewTimes, .keep, "Keep Plus")
    }

    func testFitsOftenSaysNoLimitIsInTheWay() throws {
        try check("fits", .often, .keep, "Keep Plus")
        XCTAssertTrue(try fixture("fits", .often).panel.recommendation.notes.contains("Your readings show no limit in the way."))
    }

    func testFitsNoAnswerOrNotSure() throws {
        try check("fits", nil, .keep, "Keep Plus")
        try check("fits", .notSure, .keep, "Keep Plus")
    }

    // MARK: Thin (Claude Pro, one run-out; Codex with one week)

    func testThinNever() throws { try check("ran-out-once", .never, .keepForNow, "Keep Pro for now") }

    func testThinOnceOrAFewTimes() throws {
        try check("ran-out-once", .once, .keepForNow, "Keep Pro for now")
        try check("codex-two-weeks", .aFewTimes, .keepForNow, "Keep Plus for now")
    }

    func testThinOftenSameNote() throws {
        try check("codex-two-weeks", .often, .keepForNow, "Keep Plus for now")
        XCTAssertTrue(try fixture("codex-two-weeks", .often).panel.recommendation.notes
            .contains("Your readings show no limit in the way."))
    }

    func testThinNoAnswerOrNotSure() throws {
        try check("ran-out-once", nil, .keepForNow, "Keep Pro for now")
        try check("too-early", .notSure, .keepForNow, "Keep Plus for now")
    }

    // MARK: A limit keeps running out

    /// Max, the weekly limit out in 2 of 4 weeks.
    func testKeepsRunningOutNever() throws {
        try check("max", .never, .keep, "Keep Max")
        let firm = try fixture("max", .never).panel
        XCTAssertTrue(firm.recommendation.notes.contains("You said limits didn’t hold up your work."))
        // Ruling 29 f: no Keep names a larger plan under What to do; Compare plans holds it.
        XCTAssertNil(firm.recommendation.whatToDo)
        XCTAssertNotNil(firm.compare)
        for answer in [WorkAnswer.once, .aFewTimes] {
            let wait = try fixture("max", answer).panel
            XCTAssertNil(wait.recommendation.whatToDo, "\(answer)")
            XCTAssertFalse(wait.whatToDoShown(current: true), "\(answer)")
            XCTAssertEqual(wait.compare, PlanCheckDisplay.comparePlans, "\(answer)")
            for line in wait.reasonLines(showFinding: true) + [wait.recommendation.reason] {
                XCTAssertFalse(line.contains("Ultra") || line.contains("$100"), "\(answer): \(line)")
            }
        }
        // Consider upgrading keeps the sentence.
        XCTAssertEqual(try fixture("max", .often).panel.recommendation.whatToDo, "Ultra costs $100 more a month.")
    }

    /// Once or A few times: Keep for now, unless recorded credit spending is below the larger
    /// plan's price difference; credits first in the options is no evidence (the 5-hour limit's).
    func testKeepsRunningOutOnceOrAFewTimes() throws {
        try check("max", .once, .keepForNow, "Keep Max for now")
        try check("max", .aFewTimes, .keepForNow, "Keep Max for now")
        try check("five-hour-you-pay", .once, .keepForNow, "Keep Plus for now")
        try check("credits-spend", .once, .buyCredits, "Consider buying extra credits")
    }

    static let noLostWork = "You didn’t report postponing work or using less AI."

    /// Why Keep … for now wins (ruling 29 b, Q1): a limit that keeps running out, Once or A few
    /// times, no work held back. Last among the reason lines; with got-through choices they are
    /// named, joined with "and"; with none chosen, that no work was lost.
    func testWhyKeepWinsWhenNoWorkWasLost() throws {
        let cases: [(WorkAnswer, [WorkAdjustment], String)] = [
            (.once, [], Self.noLostWork),
            (.aFewTimes, [], Self.noLostWork),
            (.aFewTimes, [.waitedForReset], "You got through by waiting for a reset."),
            (.once, [.waitedForReset, .switchedModels], "You got through by waiting for a reset and switching models."),
            (.aFewTimes, [.waitedForReset, .switchedModels, .switchedProvider, .boughtCredits],
             "You got through by waiting for a reset, switching models, switching to another provider and buying extra credits."),
        ]
        for (answer, list, line) in cases {
            let label = "\(answer) \(list)"
            let f = try fixture("max", answer, more: list.isEmpty ? [] : [.adjustments(list)])
            XCTAssertEqual(f.panel.recommendation.heading, "Keep Max for now", label)
            XCTAssertEqual(f.panel.recommendation.notes.last, line, label)
            XCTAssertEqual(f.panel.reasonLines(showFinding: true).last, line, label)
            XCTAssertEqual(f.panel.reasonLines(showFinding: true).filter { $0 == line }.count, 1, label)
            // A14: both wordings of the sentence are free of polling words.
            XCTAssertNil(UserCopyRules.pollingWord(in: line), label)
        }
    }

    /// No why-Keep sentence where the final heading is not Keep … for now on a limit that keeps
    /// running out with nothing held back: work lost (mixed answers too), credits recommended,
    /// thin evidence, a plan that fits, Often, Never, no answer, or a company's Keep … for now
    /// whose answer held work back.
    func testNoWhyKeepSentenceElsewhere() throws {
        let gotThrough = { (p: PlanCheckPanel) in
            p.reasonLines(showFinding: true).contains { $0 == Self.noLostWork || $0.hasPrefix("You got through by") }
        }
        let cases: [(String, WorkAnswer?, [WorkAdjustment])] = [
            ("max", .once, [.postponedWork]),
            ("max", .aFewTimes, [.waitedForReset, .usedLessAI]),
            ("credits-spend", .once, []),
            ("credits-spend", .aFewTimes, [.waitedForReset]),
            ("ran-out-once", .once, []),
            ("codex-two-weeks", .aFewTimes, []),
            ("fits", .once, []),
            ("max", .often, []),
            ("max", .never, []),
            ("max", nil, []),
            ("max", .notSure, []),
        ]
        for (name, answer, list) in cases {
            let f = try fixture(name, answer, more: list.isEmpty ? [] : [.adjustments(list)])
            XCTAssertFalse(gotThrough(f.panel), "\(name) \(String(describing: answer)) \(list): \(f.panel.recommendation.heading)")
        }
        // The gate is the final heading: credits-spend with Once is Consider buying extra credits.
        XCTAssertEqual(try fixture("credits-spend", .once).panel.recommendation.heading, "Consider buying extra credits")
    }

    /// Review 1, finding 5: a caution that turns Consider buying extra credits into Keep … for now
    /// (the provider didn't identify the account) keeps the why-Keep sentence, with the caution
    /// and the spending; the identified account stays Consider buying extra credits without it.
    func testACautionThatMakesKeepForNowKeepsWhyKeep() throws {
        for (list, line) in [([WorkAdjustment](), Self.noLostWork),
                             ([.waitedForReset], "You got through by waiting for a reset.")] {
            let f = try fixture("credits-spend", .once, more: list.isEmpty ? [] : [.adjustments(list)])
            let hidden = PlanCheckFixtures.Fixture(
                name: f.name, result: f.result,
                context: .init(email: f.context.email, identified: false, table: f.context.table, now: f.context.now),
                prepared: f.prepared)
            let rec = hidden.result.recommendation(table: hidden.context.table, identified: false)
            XCTAssertEqual(rec.heading, .keepForNow, "\(list)")
            XCTAssertEqual(rec.note, .caution(.notIdentified), "\(list)")
            XCTAssertEqual(rec.gotThrough, list, "\(list)")
            let panel = hidden.panel
            XCTAssertEqual(panel.recommendation.heading, "Keep Pro for now", "\(list)")
            let lines = panel.reasonLines(showFinding: true)
            XCTAssertEqual(lines.last, line, "\(list): \(lines)")
            XCTAssertEqual(lines.filter { $0 == line }.count, 1)
            XCTAssertTrue(lines.contains("Claude didn’t say whose readings these are."), "the caution stays: \(lines)")
            XCTAssertTrue(lines.contains { $0.hasPrefix("You spent $") && $0.contains("on credits") }, "the spending stays: \(lines)")
            // Identified: Consider buying extra credits, no why-Keep (M2).
            let identified = f.result.recommendation(table: f.context.table, identified: true)
            XCTAssertEqual(identified.heading, .buyCredits)
            XCTAssertNil(identified.gotThrough)
            XCTAssertFalse(f.panel.reasonLines(showFinding: true).contains(line))
        }
    }

    func testKeepsRunningOutOften() throws {
        try check("max", .often, .upgrade, "Consider upgrading")
        // Read 93 days after the ratio's page: too old to use, so the plan and price alone.
        XCTAssertEqual(try fixture("max", .often).panel.recommendation.whatToDo, "Ultra costs $100 more a month.")
        // Read while the ratio is current: the deciding limit's ratio, an estimate.
        let r = F.Recorder(tool: .claude, account: F.claudeKey)
        r.history(to: 59.5 * F.day, plan: "max", tier: "default_claude_max_5x")
        r.weeklyRunOut(before: F.deadline(week: 0), plan: "max", tier: "default_claude_max_5x")
        r.weeklyRunOut(before: F.deadline(week: 2), plan: "max", tier: "default_claude_max_5x")
        let (_, panel) = try evaluate(r, asOf: 59.5 * F.day, state: .init(answer: .init(.often, at: at(59.5 * F.day))))
        XCTAssertEqual(panel.recommendation.heading, "Consider upgrading")
        XCTAssertEqual(panel.recommendation.whatToDo, "Ultra has about twice the weekly allowance, for $100 more a month.")
    }

    /// A model decides it: its own ratio (ruling 28 e), an estimate.
    func testAFableUpgradeGivesTheFableRatio() throws {
        let r = F.Recorder(tool: .claude, account: F.claudeKey)
        let tier = "default_claude_max_5x"
        let full = { (t: TimeInterval) in
            [F.deadline(week: 0), F.deadline(week: 1), F.deadline(week: 2)].contains { $0 - t > 0 && $0 - t <= F.day }
        }
        r.history(to: 59.5 * F.day, plan: "max", tier: tier, weekly: { _ in 40 },
                  models: { t in [("Fable", L(full(t) ? 100 : 20, r.weeklyReset(t)))] })
        let (result, panel) = try evaluate(r, asOf: 59.5 * F.day)
        guard case .modelKeepsRunningOut("Fable", _) = result.conclusion else { return XCTFail("\(result.conclusion)") }
        XCTAssertEqual(panel.recommendation.heading, "Consider upgrading")
        XCTAssertEqual(panel.recommendation.whatToDo, "Ultra has about twice the Fable weekly allowance, for $100 more a month.")
    }

    /// No answer: more than half of the weeks counted (3 of 3) upgrades; 2 of 4 is Keep for now
    /// with the condition.
    func testKeepsRunningOutNoAnswerOrNotSure() throws {
        try check("early-look", nil, .upgrade, "Consider upgrading")
        try check("early-look", .notSure, .upgrade, "Consider upgrading")
        try check("max", nil, .keepForNow, "Keep Max for now")
        XCTAssertTrue(try fixture("max", nil).panel.recommendation.notes
            .contains("Consider upgrading if this regularly delays your work."))
    }

    // MARK: Beyond the table

    /// The largest plan: credits where the plan has them.
    func testTheTopPlanConsidersCredits() throws {
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(plan: "promax")
        r.weeklyRunOut(before: F.deadline(week: 0), plan: "promax")
        r.weeklyRunOut(before: F.deadline(week: 2), plan: "promax")
        let (result, panel) = try evaluate(r, state: .init(answer: .init(.often, at: at())))
        XCTAssertEqual(result.recommendation(table: try PlanCheckTestTable.load()).heading, .buyCredits)
        XCTAssertEqual(panel.recommendation.heading, "Consider buying extra credits")
    }

    /// No larger plan and no credits known, but the table doesn't say it is the largest (Business
    /// Premium's larger plan is unknown): Keep for now, and nothing about the largest plan.
    func testTheTopPlanWithoutCreditsKeeps() throws {
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(plan: "self_serve_business_prolite")
        r.weeklyRunOut(before: F.deadline(week: 0), plan: "self_serve_business_prolite")
        r.weeklyRunOut(before: F.deadline(week: 2), plan: "self_serve_business_prolite")
        let (result, panel) = try evaluate(r, state: .init(answer: .init(.often, at: at()), payer: .init(.developer, at: at())))
        XCTAssertEqual(result.recommendation(table: try PlanCheckTestTable.load()).heading, .keepForNow, "\(result.action)")
        XCTAssertEqual(panel.recommendation.heading, "Keep Business Premium for now")
        XCTAssertFalse(panel.reasonLines(showFinding: true).contains { $0.contains("largest plan") })
    }

    /// Company pays: the asking headings in place of upgrading, never downgrading.
    func testCompanyPaid() throws {
        try check("company-paid", .often, .askHigherLimit, "Consider asking for a higher limit")
        try check("weekly-company-blocked", .often, .askLargerSeat, "Consider asking for a larger seat")
        try check("company-quiet", nil, .keep, "Keep Plus")
        XCTAssertTrue(try fixture("company-paid", nil).panel.recommendation.notes
            .contains("Consider asking your admin for more if this regularly delays your work."))
        try check("compare-max", nil, .keep, "Keep Max", more: [.payer(.company)])
    }

    /// Every caution falls back to Keep … for now.
    func testEachCautionKeepsForNow() throws {
        // Ownership.
        try check("not-identified", .often, .keepForNow, "Keep Plus for now")
        XCTAssertTrue(try fixture("not-identified", .often).panel.recommendation.notes
            .contains("Codex didn’t say whose readings these are."))
        // Which plan: Max or Ultra.
        try check("max-or-ultra", .often, .keepForNow, "Keep your plan for now")
        // An unsettled plan change.
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(to: F.end - 3 * F.hour)
        r.weeklyRunOut(before: F.deadline(week: 0))
        r.weeklyRunOut(before: F.deadline(week: 2))
        r.history(from: F.end - 2 * F.hour, plan: "prolite")
        let (changing, panel) = try evaluate(r, state: .init(answer: .init(.often, at: at())))
        let rec = changing.recommendation(table: try PlanCheckTestTable.load())
        XCTAssertEqual(rec.heading, .keepForNow, "\(changing.conclusion) \(changing.action)")
        XCTAssertEqual(rec.note, .caution(.planChanging))
        XCTAssertTrue(panel.recommendation.heading.hasSuffix(" for now"), panel.recommendation.heading)
        // The weeks rest on older readings taken as the plan now: no longer a caution (ruling 35).
        try check("claude-max-model", .often, .upgrade, "Consider upgrading")
        // Coverage: rule 11 already needs every limit watched, so the downgrade test's own
        // coverage outcomes are tested in Core (RecommendationCoverageTests); here, its words.
        let compare = try fixture("compare-max", nil)
        let p = PlanCheckDisplay.Parts(result: compare.result, context: compare.context)
        XCTAssertEqual(p.noteSentence(.caution(.coverage(.accountFiveHour, read: false))),
                       "Kvotar has no reading of your 5-hour limit, so it can’t check the room left on it.")
        XCTAssertEqual(PlanCheckDisplay.recommendationHeading(.keepForNow, plan: "Max"), "Keep Max for now")
    }

    /// Codex has no ratio: What to do names the plan and the price only.
    func testACodexUpgradeNamesThePlanAndPriceOnly() throws {
        let p = try fixture("early-look", nil).panel.recommendation
        XCTAssertEqual(p.whatToDo, "Pro 100 costs $80 more a month.")
    }

    /// The follow-up's Postponed work or Used less AI blocks a downgrade and adds a reason line.
    func testHeldBackWorkBlocksADowngrade() throws {
        // A follow-up stored beside an answer that no longer asks it is not held.
        try check("compare-max", .never, .downgrade, "Consider downgrading", more: [.adjustments([.postponedWork])])
        let f = try fixture("compare-max", nil, more: [.answer(.once), .adjustments([.postponedWork]), .answer(.notSure)])
        XCTAssertEqual(f.panel.recommendation.heading, "Consider downgrading")
        // Held: the downgrade cell is Keep, with the line.
        var state = f.result.state
        state.answer = .init(.once, at: at(59.5 * F.day))
        state.adjustments = .init([.usedLessAI], at: at(59.5 * F.day))
        XCTAssertEqual(state.heldAdjustments, [.usedLessAI])
        let held = try fixture("compare-max", .once, more: [.adjustments([.postponedWork])])
        XCTAssertEqual(held.panel.recommendation.heading, "Keep Max")
        XCTAssertTrue(held.panel.recommendation.notes.contains("You postponed work because of limits."))
    }

    /// The heading and the card's sentence never name another plan, and never say "too early",
    /// "needs" or "may not", in any fixture with any answer.
    func testNoHeadingOrCardSentenceNamesAnotherPlanOrHedges() throws {
        let table = try PlanCheckTestTable.load()
        let names = Set(table.plans.compactMap(\.name))
        for name in F.names {
            for answer in [nil] + WorkAnswer.allCases.map(Optional.some) {
                guard let made = try answered(name, answer) else { continue }
                let rec = made.panel.recommendation
                // The account's own plan as the window names it, with or without a table.
                let title = made.panel.identity.title.components(separatedBy: " · ")
                let own = title.count > 1 ? title[1] : nil
                // Never a hedge, in the heading, the card or any reason line, the answer's line
                // (ruling 29 b) and the line under the question included; never a polling word.
                let lines = made.panel.reasonLines(showFinding: true) + [rec.whatToDo, made.panel.question.effect].compactMap({ $0 })
                for text in lines {
                    for banned in ["too early", "needs", "may not", "still learning", "would show whether"]
                        + UserCopyRules.pollingWords {
                        XCTAssertFalse(text.lowercased().contains(banned), "\(name) \(String(describing: answer)): “\(text)”")
                    }
                }
                for text in [rec.heading, rec.reason] {
                    var rest = text
                    if let own { rest = rest.replacingOccurrences(of: own, with: "") }
                    for other in names where other != own {
                        let found = rest.range(of: "\\b\(NSRegularExpression.escapedPattern(for: other))\\b",
                                               options: .regularExpression)
                        XCTAssertNil(found, "\(name) \(String(describing: answer)): “\(text)” names \(other)")
                    }
                    for banned in ["too early", "needs", "may not", "still learning", "would show whether"] {
                        XCTAssertFalse(text.lowercased().contains(banned), "\(name) \(String(describing: answer)): “\(text)”")
                    }
                }
            }
        }
    }

    /// Ruling 29 b: before an answer the question says what an answer does; after one, a reason
    /// line says what it did, in every cell of 28 b: every fixture, all five answers.
    func testEveryCellSaysWhatTheAnswerDid() throws {
        let said: [WorkAnswer: String] = [
            .never: "You said limits didn’t hold up your work.",
            .once: "You said this happened once.",
            .aFewTimes: "You said limits changed or delayed your work a few times.",
            .often: "You said limits often changed or delayed your work.",
            .notSure: "You weren’t sure how often limits delayed your work.",
        ]
        let affected = "You said limits affected your work, so a smaller plan isn’t suggested."
        var cells: Set<String> = []
        for name in F.names {
            guard let bare = try answered(name, nil) else { continue }
            if bare.fixture.result.answer == nil {
                XCTAssertEqual(bare.panel.question.effect, "Your answer changes what Kvotar recommends.", name)
                XCTAssertFalse(bare.panel.reasonLines(showFinding: true).contains { $0.hasPrefix("You said") }, name)
            }
            for answer in WorkAnswer.allCases {
                let made = try XCTUnwrap(try answered(name, answer), name)
                let f = made.fixture
                let rec = f.result.recommendation(table: f.context.table, identified: f.context.identified)
                guard f.result.answer == answer else { continue }
                cells.insert("\(rec.evidence) \(answer)")
                XCTAssertEqual(made.panel.question.effect,
                               PlanCheckDisplay.answerRule(answer, company: f.result.payer.value == .company), "\(name) \(answer)")
                // The complete paragraph shown: the reason lines, then What to do. The answer is
                // said once in it: the dated line where there is one, else the generic line.
                let paragraph = (made.panel.reasonLines(showFinding: true) + made.panel.whatToDoSentences(current: true))
                    .joined(separator: " ")
                let dated = paragraph.ranges(of: #/On [A-Z][a-z]{2} \d{1,2} you said limits made you change or delay work/#).count
                let generic = [said[answer]!, affected, "Your answer tells us limits affected your work."]
                    .map { paragraph.ranges(of: $0).count }.reduce(0, +)
                XCTAssertEqual(dated + generic, 1, "\(name) \(answer), \(rec.evidence) \(rec.heading): \(paragraph)")
                if answer.saysTight, case .tightForYou = f.result.conclusion {
                    XCTAssertEqual(dated, 1, "\(name) \(answer): the dated line, \(paragraph)")
                }
            }
        }
        // Every row of the table under every answer; a plan that passes the downgrade test is the
        // fits row once A few times or Often rules the downgrade out.
        var expected = Set(["fits", "thin", "keepsRunningOut"].flatMap { e in WorkAnswer.allCases.map { "\(e) \($0)" } })
        expected.formUnion([WorkAnswer.never, .once, .notSure].map { "downgradePasses \($0)" })
        XCTAssertEqual(cells, expected)
    }

    /// The popover line is the recommendation, one line.
    func testThePopoverLineIsTheRecommendation() throws {
        let p = try fixture("max", .often).panel
        XCTAssertEqual(p.line?.text, "Consider upgrading")
    }

    // MARK: Cards name one confirmed plan only

    private func card(_ f: F.Fixture) -> PlanCheckOverview.Card {
        PlanCheckDisplay.overview([.init(tool: f.result.tool, panel: f.panel, payer: nil, quiet: "", readAt: nil)]).cards[0]
    }

    /// Max or Ultra: the card is the tool alone and "Keep your plan for now"; which plan it may be
    /// is said in the tab only.
    func testAnUnclearPlanCardNamesTheToolAlone() throws {
        for answer in [nil] + WorkAnswer.allCases.map(Optional.some) {
            let f = try fixture("max-or-ultra", answer)
            let c = card(f)
            let label = "\(String(describing: answer))"
            XCTAssertEqual(c.title, "Claude", label)
            XCTAssertTrue(["Keep your plan", "Keep your plan for now"].contains(c.heading), "\(label): \(c.heading)")
            XCTAssertFalse(c.reason?.contains("can’t tell") == true, "\(label): \(c.reason ?? "")")
            XCTAssertFalse(c.reason?.contains("Ultra") == true, "\(label): \(c.reason ?? "")")
        }
        let tab = try fixture("max-or-ultra", .often).panel
        XCTAssertTrue(tab.reasonLines(showFinding: true).contains("Kvotar can’t tell which plan you have."))
        // One confirmed row: the card names it.
        XCTAssertEqual(card(try fixture("max", .often)).title, "Claude · Max")
    }

    /// "The largest plan" only where the table establishes it.
    func testTheLargestPlanOnlyWhereTheTableSaysSo() throws {
        let f = try fixture("monthly-company", .often, more: [.payer(.developer)])
        let all = f.panel.reasonLines(showFinding: true) + [f.panel.recommendation.reason]
        XCTAssertFalse(all.contains { $0.contains("largest plan") }, "\(all)")
        XCTAssertNotEqual(f.result.recommendation(table: f.context.table).note, .largestPlan)
    }

    // MARK: A Not now stored before Hide was removed

    /// The same record with and without a `Not now` an older build stored, under no answer and
    /// every answer, Never included: the tab (heading, reason lines, What to do, advice), the
    /// Overview card (heading, icon, reason) and the popover row agree, as if it were never there.
    func testAnOldNotNowIsIgnoredOnEverySurface() throws {
        for answer in [nil] + WorkAnswer.allCases.map(Optional.some) {
            let label = "\(String(describing: answer))"
            let old = try fixture("old-not-now", answer)
            let plain = try fixture("five-hour-you-pay", answer)
            XCTAssertEqual(old.panel.recommendation, plain.panel.recommendation, label)
            XCTAssertEqual(old.panel.reasonLines(showFinding: true), plain.panel.reasonLines(showFinding: true), label)
            XCTAssertEqual(old.panel.advice, plain.panel.advice, label)
            XCTAssertEqual(old.panel.compare, plain.panel.compare, label)
            XCTAssertEqual(old.panel.line, plain.panel.line, label)
            XCTAssertNotNil(old.panel.line, label)
            let (a, b) = (card(old), card(plain))
            XCTAssertEqual(a.heading, b.heading, label)
            XCTAssertEqual(a.kind, b.kind, label)
            XCTAssertNotNil(a.kind, label)
            XCTAssertEqual(a.reason, b.reason, label)
            XCTAssertEqual(old.result.hidden, plain.result.hidden, label)
        }
        // An expired tab shows no recommendation.
        let first = try fixture("max", .often)
        XCTAssertTrue(first.panel.recommendationShown(current: true))
        XCTAssertFalse(first.panel.recommendationShown(current: false))
    }

    // MARK: No larger plan under Keep for now

    /// Personal Claude Max, Fable out in 2 of the last 4 weeks, no answer: Keep Max for now with
    /// the condition, no What to do, and Ultra's figure and price only in Compare plans.
    func testKeepForNowNamesNoLargerPlan() throws {
        let r = F.Recorder(tool: .claude, account: F.claudeKey)
        let tier = "default_claude_max_5x"
        let full = { (t: TimeInterval) in
            [F.deadline(week: 0), F.deadline(week: 2)].contains { $0 - t > 0 && $0 - t <= F.day }
        }
        r.history(to: 59.5 * F.day, plan: "max", tier: tier, weekly: { _ in 40 },
                  models: { t in [("Fable", L(full(t) ? 100 : 20, r.weeklyReset(t)))] })
        let (result, panel) = try evaluate(r, asOf: 59.5 * F.day,
                                           state: .init(payer: .init(.developer, at: at(59.5 * F.day))))
        guard case .modelKeepsRunningOut("Fable", 2) = result.conclusion else { return XCTFail("\(result.conclusion)") }
        XCTAssertEqual(panel.recommendation.heading, "Keep Max for now")
        XCTAssertTrue(panel.recommendation.notes.contains("Consider upgrading if this regularly delays your work."))
        XCTAssertNil(panel.recommendation.whatToDo)
        XCTAssertFalse(panel.whatToDoShown(current: true))
        XCTAssertEqual(panel.compare, PlanCheckDisplay.comparePlans)
        XCTAssertEqual(panel.advice, .none)
        for line in panel.reasonLines(showFinding: true) {
            XCTAssertFalse(line.contains("Ultra") || line.contains("$100"), line)
        }
    }

    /// The box is never a title over buttons alone: no sentence, no title.
    func testNoWhatToDoTitleWithoutASentence() throws {
        for name in F.names {
            for answer in [nil] + WorkAnswer.allCases.map(Optional.some) {
                guard let p = try answered(name, answer)?.panel else { continue }
                if p.whatToDoShown(current: true) {
                    XCTAssertFalse(p.whatToDoSentences(current: true).isEmpty, "\(name) \(String(describing: answer))")
                }
            }
        }
    }
}
