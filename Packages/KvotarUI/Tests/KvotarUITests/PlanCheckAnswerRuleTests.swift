import XCTest
import KvotarCore
@testable import KvotarUI

/// Ruling 33 a–c: the line under the answers states the rule for the answer held, and the rule as
/// built never contradicts it, in any fixture, for either payer, with any follow-up.
final class PlanCheckAnswerRuleTests: XCTestCase {

    typealias F = PlanCheckFixtures
    typealias Heading = PlanCheckResult.Recommendation.Heading

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private static let follow: [[WorkAdjustment]] = [[], [.postponedWork], [.usedLessAI], [.waitedForReset],
                                                     [.switchedModels, .switchedProvider], [.boughtCredits]]

    /// Every fixture: the window's list and the ones single tests build.
    private static let every = Array(Set(F.names + ["blocked-credit-limit", "blocked-now", "claude-max-model", "codex-over-allowance", "codex-two-weeks", "company-paid", "company-quiet", "compare-max", "compare-own-price", "credits-spend", "fable-twice", "first-days", "max", "max-or-ultra", "model-long-name", "not-identified", "nothing-read", "one-window-90", "request-amount", "request-amount-raised", "request-shared", "rescues", "rescues-run-out", "reset-question", "set-aside"])).sorted()

    /// A larger plan, or for a company an ask: what the Once and A few times lines rule out.
    private static func largerOrAsk(_ h: Heading) -> Bool {
        h == .upgrade || h == .askLargerSeat || h == .askHigherLimit
    }

    /// Paying more or asking for more: a larger plan, credits, a larger seat or limit.
    private static func asksForMore(_ h: Heading) -> Bool { largerOrAsk(h) || h == .buyCredits }

    /// Each line as shown, checked against the rule as built (ruling 33 a, c, h). Never: nothing
    /// asks to pay or ask for more. Once: no larger plan, and a company is not asked. A few times:
    /// a larger plan or an ask only with Postponed work or Used less AI held. Often: only where a
    /// limit keeps running out. Not sure: the same as no answer.
    func testNoResultContradictsTheLineShown() throws {
        let table = try PlanCheckTestTable.load()
        /// One answer's line and the rule as built, worked out on any core; asserted in order below.
        struct Case: Sendable {
            let label: String
            let effect: String
            let rule: String
            let failure: String?
        }
        let work = Self.every.flatMap { name in [nil, PlanTable.Payer.developer, .company].map { (name, $0) } }
        let cases = Concurrently.map(work) { name, payer -> [Case] in
            var cases: [Case] = []
            let paying = payer.map { [PlanCheckChoice.payer($0)] } ?? []
            guard let bare = F.fixture(name, table: table, choices: paying) else { return [] }
            let unanswered = bare.result.recommendation(table: bare.context.table, identified: bare.context.identified)
            for answer in WorkAnswer.allCases {
                for adjusted in answer.asksHowAdjusted ? Self.follow : [[]] {
                    let choices = paying + [.answer(answer)] + (adjusted.isEmpty ? [] : [.adjustments(adjusted)])
                    guard let f = F.fixture(name, table: table, choices: choices), f.result.answer == answer else { continue }
                    let rec = f.result.recommendation(table: f.context.table, identified: f.context.identified)
                    let label = "\(name) payer \(payer.map { "\($0)" } ?? "assumed") \(answer) \(adjusted): \(rec.heading) (\(rec.evidence), \(f.result.conclusion))"
                    let company = f.result.payer.value == .company
                    var failure: String?
                    switch answer {
                    case .never:
                        if Self.asksForMore(rec.heading) { failure = label }
                    case .once:
                        // Credits are not a larger plan (33 h); a company is never asked.
                        if Self.largerOrAsk(rec.heading) || (company && Self.asksForMore(rec.heading)) {
                            failure = label
                        }
                    case .aFewTimes:
                        let lost = adjusted.contains(where: \.blocksDowngrade)
                        if !lost, Self.largerOrAsk(rec.heading) || (company && Self.asksForMore(rec.heading)) {
                            failure = label
                        }
                    case .often:
                        if Self.asksForMore(rec.heading), rec.evidence != .keepsRunningOut { failure = label }
                    case .notSure:
                        if rec.heading != unanswered.heading || rec.upgrade != unanswered.upgrade
                            || rec.downgrade != unanswered.downgrade || rec.credits != unanswered.credits {
                            failure = label + " vs unanswered \(unanswered.heading)"
                        }
                    }
                    cases.append(Case(label: label, effect: f.panel.question.effect,
                                      rule: PlanCheckDisplay.answerRule(answer, company: company), failure: failure))
                }
            }
            return cases
        }.flatMap { $0 }
        var failures: [String] = []
        var checked = 0
        for c in cases {
            checked += 1
            XCTAssertEqual(c.effect, c.rule, c.label)
            if let failure = c.failure { failures.append(failure) }
        }
        XCTAssertGreaterThan(checked, 500)
        XCTAssertEqual(failures, [], failures.joined(separator: "\n"))
    }

    /// The positive direction on the assumed-plan shape (ruling 35): with no other caution, Often,
    /// or A few times with Postponed work or Used less AI, give the larger plan or the ask, for
    /// either payer; the other answers never do.
    func testTheAssumedPlanShapeUpgradesWhereTheLineSays() throws {
        let table = try PlanCheckTestTable.load()
        for payer in [nil, PlanTable.Payer.developer, .company] {
            let paying = payer.map { [PlanCheckChoice.payer($0)] } ?? []
            for answer in WorkAnswer.allCases {
                for adjusted in answer.asksHowAdjusted ? Self.follow : [[]] {
                    let choices = paying + [.answer(answer)] + (adjusted.isEmpty ? [] : [.adjustments(adjusted)])
                    let f = try XCTUnwrap(F.fixture("claude-max-model", table: table, choices: choices))
                    XCTAssertNotNil(f.result.weeklyHistory.assumedPlan)
                    let rec = f.result.recommendation(table: f.context.table, identified: f.context.identified)
                    let label = "payer \(payer.map { "\($0)" } ?? "assumed") \(answer) \(adjusted): \(rec.heading) \(rec.note)"
                    let lost = adjusted.contains(where: \.blocksDowngrade)
                    let more = answer == .often || (answer == .aFewTimes && lost)
                    XCTAssertEqual(Self.largerOrAsk(rec.heading), more, label)
                    if case .caution = rec.note { XCTFail(label) }
                }
            }
        }
    }
}
