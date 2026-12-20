import XCTest
import KvotarCore
@testable import KvotarUI

/// Ruling 35 as narrowed: older readings taken as the plan now no longer hold back an upgrade, the
/// ask or credits, but still hold back a downgrade. A bare `max` fits Max and Ultra alike, so the
/// weeks it marks may have needed a larger allowance than the plan now gives, and a smaller plan
/// that looks safe on them may not be.
final class PlanCheckAssumedDowngradeTests: XCTestCase {

    typealias F = PlanCheckFixtures
    typealias L = F.L

    static let tier = "default_claude_max_5x"
    static let note = "Some of the weeks this rests on come from earlier readings."

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    /// The weekly peak of the judged weeks: 15% in the four oldest, 10% in the four newest.
    private static func weekly(_ t: TimeInterval) -> Double { t < 31 * F.day ? 15 : 10 }

    /// A personal Claude account, no answer, eight fully covered weeks read every hour with the
    /// 5-hour limit at 5%. `assumed`: before the open week the readings are older ones that carry
    /// only the plan word `max`, and the tier is confirmed only in the open week; otherwise every
    /// reading confirms Max.
    private func fixture(assumed: Bool) throws -> F.Fixture {
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .claude, account: F.claudeKey)
        // Read on day 60.5: a day into the open week, so the popover row shows, while the table's
        // ratios are still current.
        let open = 59 * F.day, now = 60.5 * F.day
        var older: [EarlyLook.Older.Reading] = []
        var t = 2 * F.day
        while t <= now {
            defer { t += F.hour }
            if assumed && t < open {
                let at = Int(F.base.timeIntervalSince1970 + t)
                let unix = { (offset: TimeInterval) in Int(F.base.timeIntervalSince1970 + offset) }
                older.append(.init(at: at, percent: Self.weekly(t), reset: unix(r.weeklyReset(t)), source: .kvotar))
                older.append(.init(at: at, percent: 5, reset: unix(t + 5 * F.hour), source: .kvotar,
                                   limit: .accountFiveHour))
            } else {
                r.write(r.claude(five: L(5, t + 5 * F.hour), weekly: L(Self.weekly(t), r.weeklyReset(t)),
                                 credential: "max", tier: Self.tier, at: t), at: t)
            }
        }
        let words = assumed ? EarlyLook.Older(readings: older, words: [F.word(1, "max")], planNow: "max") : nil
        let prepared = r.prepare(asOf: now, table: table, older: words)
        let result = try XCTUnwrap(prepared.result(state: .init()))
        return F.Fixture(name: assumed ? "assumed-max" : "confirmed-max", result: result,
                         context: .init(email: nil, identified: true, planBadge: nil, table: table,
                                        now: F.base + now),
                         prepared: prepared)
    }

    private func card(_ f: F.Fixture) -> PlanCheckOverview.Card {
        PlanCheckDisplay.overview([.init(tool: f.result.tool, panel: f.panel, payer: nil, quiet: "",
                                         readAt: nil)]).cards[0]
    }

    /// Only `max` in the older weeks, Max confirmed in the open week: the first four weeks may have
    /// been on Ultra, so no downgrade, in the panel, the popover row and the Overview card.
    func testAnAssumedPlanHoldsBackADowngrade() throws {
        let f = try fixture(assumed: true)
        XCTAssertNotNil(f.result.weeklyHistory.assumedPlan)
        XCTAssertNil(f.result.answer)
        let rec = f.result.recommendation(table: f.context.table, identified: f.context.identified)
        XCTAssertEqual(rec.heading, .keepForNow, "\(f.result.conclusion)")
        XCTAssertEqual(rec.note, .caution(.assumedPlan))
        XCTAssertNil(rec.downgrade)
        XCTAssertEqual(f.panel.recommendation.heading, "Keep Max for now")
        XCTAssertTrue(f.panel.recommendation.notes.contains(Self.note), "\(f.panel.recommendation.notes)")
        XCTAssertEqual(f.panel.assumes, "Assumes you were on Claude Max the whole time.")
        XCTAssertEqual(f.panel.line?.text, "Keep Max for now")
        XCTAssertEqual(card(f).heading, "Keep Max for now")
        for text in [f.panel.recommendation.heading, f.panel.line?.text ?? "", card(f).heading] {
            XCTAssertFalse(text.contains("Consider downgrading"), text)
        }
    }

    /// The same weeks with Max confirmed throughout: the downgrade.
    func testAConfirmedPlanStillDowngrades() throws {
        let f = try fixture(assumed: false)
        XCTAssertNil(f.result.weeklyHistory.assumedPlan)
        let rec = f.result.recommendation(table: f.context.table, identified: f.context.identified)
        XCTAssertEqual(rec.heading, .downgrade, "\(f.result.conclusion)")
        XCTAssertEqual(f.panel.recommendation.heading, "Consider downgrading")
        XCTAssertFalse(f.panel.recommendation.notes.contains(Self.note))
        XCTAssertEqual(f.panel.line?.text, "Consider downgrading")
        XCTAssertEqual(card(f).heading, "Consider downgrading")
    }
}
