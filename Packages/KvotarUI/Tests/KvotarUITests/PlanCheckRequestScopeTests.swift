import XCTest
import KvotarCore
@testable import KvotarUI

/// review-c10's three Must fixes: what the request and the panel say of a limit is scoped to that
/// limit and counted from the same weeks.
final class PlanCheckRequestScopeTests: XCTestCase {

    typealias F = PlanCheckFixtures
    typealias L = F.L

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private func panel(_ result: PlanCheckResult, table: PlanTable, asOf: TimeInterval) -> PlanCheckPanel {
        PlanCheckDisplay.panel(result, context: .init(email: nil, identified: true, planBadge: nil,
                                                      table: table, now: F.base + asOf))
    }

    /// Must fix 1: the answer "It's shared" is about the monthly limit. A later 5-hour request on
    /// the same account is "my" 5-hour limit, and the note about sharing is not said of it.
    func testASharedMonthlyAnswerStaysWithTheMonthlyLimit() throws {
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        let feb1 = F.offset(2, 1), mar1 = F.offset(3, 1), apr1 = F.offset(4, 1), may1 = F.offset(5, 1)
        let stops = [F.offset(4, 4), F.offset(4, 8), F.offset(4, 11)].map { $0 + 9 * F.hour }
        let first = F.offset(1, 2), asOf = F.offset(4, 20)
        func month(_ t: TimeInterval) -> (start: TimeInterval, reset: TimeInterval) {
            t < feb1 ? (F.offset(1, 1), feb1) : t < mar1 ? (feb1, mar1) : t < apr1 ? (mar1, apr1) : (apr1, may1)
        }
        var t = first
        while t <= asOf {
            defer { t += 4 * F.hour }
            let (start, reset) = month(t)
            // The cap is reached in January and February, never after.
            let reached = t < mar1 && t >= start + 24 * F.day
            let used = reached ? 1_000 : 900 * min(1, (t - start) / (24 * F.day))
            let limit = MonthlyLimit(limitAmount: 1_000, usedAmount: used, remainingPercent: 0, resetsAt: F.base + reset)
            r.write(r.codex(five: L(5, t + 5 * F.hour), plan: "business", monthly: limit, at: t), at: t)
            if let stop = stops.first(where: { $0 >= t && $0 < t + 4 * F.hour }) {
                var s = stop
                let back = stop + 58 * F.minute
                while s < back {
                    r.write(r.codex(five: L(100, back), plan: "business", monthly: limit, at: s), at: s)
                    s += 5 * F.minute
                }
                r.write(r.codex(five: L(0, back + 5 * F.hour), plan: "business", monthly: limit, at: back + F.minute),
                        at: back + F.minute)
            }
        }
        let said = Int(F.base.timeIntervalSince1970 + F.offset(3, 5))
        let state = PlanCheckState(payer: .init(.company, at: said), shared: .init(true, at: said))
        let result = r.evaluate(asOf: asOf, table: table, state: state)
        guard case .fiveHourKeepsRunningOut = result.conclusion else { return XCTFail("\(result.conclusion)") }
        let p = panel(result, table: table, asOf: asOf)
        let happened = try XCTUnwrap(p.request?.facts.happened)
        XCTAssertTrue(happened.hasPrefix("My Codex 5-hour limit closed access on 3 of the last 30 days"), happened)
        XCTAssertFalse(p.why.notes.contains("You told us this limit is shared."), p.why.notes.description)

        // The monthly request on the same answer is still the shared one.
        let monthly = try XCTUnwrap(try PlanCheckTestTable.fixture("request-shared").panel)
        XCTAssertEqual(monthly.request?.facts.happened, "The shared Codex monthly limit was reached in January and February.")
        XCTAssertTrue(monthly.why.notes.contains("You told us this limit is shared."))
    }

    /// Must fix 2: the weeks the sentence counts are the weeks the lines list, older hits
    /// included.
    func testTheRequestAttachesEveryWeekItCounts() throws {
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(from: 52 * F.day, to: 60 * F.day)
        r.weeklyRunOut(before: F.deadline(week: 0))
        let older = EarlyLook.Older(readings: [F.old(35, 15, reset: 38), F.old(40, 20, reset: 45),
                                               F.old(42, 100, reset: 45), F.old(49, 100, reset: 52)],
                                    words: [F.word(0, "plus")], planNow: "plus")
        let at = Int(F.base.timeIntervalSince1970 + 60 * F.day)
        let result = r.evaluate(asOf: 60 * F.day, table: table, state: .init(payer: .init(.company, at: at)), older: older)
        guard case .weeklyKeepsRunningOut(_, let ranOut) = result.conclusion else { return XCTFail("\(result.conclusion)") }
        XCTAssertEqual(ranOut, 3)
        let facts = try XCTUnwrap(panel(result, table: table, asOf: 60 * F.day).request?.facts)
        let happened = try XCTUnwrap(facts.happened)
        XCTAssertTrue(happened.contains("3 of the last 4 completed weeks"), happened)
        let lines = facts.readings.joined(separator: "\n")
        for day in ["Feb 26", "Mar 5", "Mar 15"] {
            XCTAssertTrue(lines.contains("reached 100% on \(day)"), "\(day): \(lines)")
        }
        XCTAssertEqual(facts.readings.filter { $0.hasPrefix("Week to") }.count, 3, lines)
        var draft = PlanCheckDraft(facts: facts)
        draft.includeReadings = true
        let message = PlanCheckDisplay.message(facts, draft: draft)
        for day in ["Feb 26", "Mar 5", "Mar 15"] { XCTAssertTrue(message.contains(day), message) }
    }

    /// Must fix 3: with two completed weeks of Spark readings, the panel, How Kvotar decided this
    /// and the request all count out of those two.
    func testAModelHitEveryWeekIsCountedOutOfItsOwnWeeksEverywhere() throws {
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(from: 45 * F.day, models: { t in [("Spark", L(10, r.weeklyReset(t)))] })
        for d in [F.deadline(week: 0), F.deadline(week: 1)] {
            let t = d - F.hour
            r.write(r.codex(five: L(5, t + 5 * F.hour), weekly: L(10, d), models: [("Spark", L(100, d))], at: t), at: t)
        }
        let result = r.evaluate(table: table, state: .init(payer: .init(.company, at: Int(F.base.timeIntervalSince1970 + F.end))))
        guard case .modelKeepsRunningOut("Spark", 2) = result.conclusion else { return XCTFail("\(result.conclusion)") }
        let p = panel(result, table: table, asOf: F.end)
        let surfaces = p.sentences + p.why.facts + [p.request?.facts.happened ?? ""]
        for text in surfaces { XCTAssertFalse(text.contains("of the last 4"), text) }
        XCTAssertTrue(p.sentences.contains { $0.contains("both of the last 2 weeks") }, p.sentences.description)
        XCTAssertTrue(p.why.facts.contains { $0.contains("both of the last 2 weeks") }, p.why.facts.description)
        XCTAssertTrue(p.request?.facts.happened?.contains("both of the last 2 completed weeks") == true)
    }
}
