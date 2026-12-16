import XCTest
import KvotarCore
@testable import KvotarUI

/// The early look in the window (docs/spec/stops-and-plan-check.md, "The first weeks, and thin
/// records"): its exact words, under the block box, under `Why this conclusion?`, and nothing else
/// moved by the older evidence.
final class PlanCheckEarlyLookDisplayTests: XCTestCase {
    typealias F = PlanCheckFixtures

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    func testTheHeadingAndSentences() throws {
        let look = try PlanCheckTestTable.fixture("early-look").panel
        XCTAssertEqual([look.heading] + look.sentences,
                       ["Early look: your weekly limit may run out often.",
                        "It reached 100% in 3 of the last 4 weeks.",
                        "This is based on older readings, so it may change."])
        XCTAssertNil(look.chart)
        XCTAssertEqual(look.advice, .none)
        XCTAssertNil(look.comparison)
        XCTAssertNil(look.request)
        XCTAssertNil(look.blockBox)

        let claude = try PlanCheckTestTable.fixture("early-look-claude").panel
        XCTAssertEqual(claude.sentences.first, "It reached 100% in 2 of the last 4 weeks.")
    }

    /// Under the block box, one sentence says both, and nothing says the person was blocked by
    /// the older readings.
    func testUnderTheBlockBox() throws {
        let look = try PlanCheckTestTable.fixture("early-look-blocked").panel
        XCTAssertNotNil(look.blockBox)
        XCTAssertEqual([look.heading] + look.sentences,
                       ["Early look: your weekly limit may run out often.",
                        "It reached 100% in 3 of the last 4 weeks, going by older readings."])
        XCTAssertEqual(look.advice, .none)
    }

    /// Only what the early look rests on, in this order; no coverage, how a week passes, what a
    /// Codex week is, or plan prices.
    func testWhyThisConclusion() throws {
        let why = try PlanCheckTestTable.fixture("early-look-why").panel.why
        XCTAssertEqual(why.rule, "An early look needs a weekly limit at 100% in 2 or more of the last 4 weeks.")
        XCTAssertEqual(why.facts,
                       ["To say this plan fits, Kvotar needs two weeks that pass the coverage check.",
                        "Kvotar started checking coverage on Mar 6."])
        XCTAssertTrue(why.stops.isEmpty)
        XCTAssertEqual(why.dated.map { "\($0.label) = \($0.value)" },
                       ["Feb 25 · Weekly = 100% used · older reading",
                        "Feb 18 · Weekly = 100% used · older reading"])
        XCTAssertEqual(why.coverage, [])
        XCTAssertNil(why.prices)
        XCTAssertEqual(why.notes,
                       ["Older readings can’t show whether you were blocked, and don’t show every plan change.",
                        "Some readings are from before this version of Kvotar, some from Codex’s own records on this Mac.",
                        "Some are from before Kvotar told accounts apart. They are counted as this account’s."])

        // Kvotar's own readings, keyed: one source line, and no note about accounts.
        XCTAssertEqual(try PlanCheckTestTable.fixture("early-look").panel.why.notes,
                       ["Older readings can’t show whether you were blocked, and don’t show every plan change.",
                        "Some readings are from before this version of Kvotar."])
        XCTAssertEqual(try PlanCheckTestTable.fixture("early-look-claude").panel.why.notes,
                       ["Older readings can’t show whether you were blocked, and don’t show every plan change.",
                        "Some readings are from the Claude desktop app’s records on this Mac, matched by organization only."])
    }

    /// Updated on the first run's day with older rows four and eleven days before: the only line
    /// with that day dates Kvotar's checking, never the readings.
    func testNoLineDatesTheReadingsStart() throws {
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(from: 50 * F.day, to: 60 * F.day)
        let result = r.evaluate(asOf: 60 * F.day, table: try PlanCheckTestTable.load(),
                                older: .init(readings: [F.old(46.5, reset: 52), F.old(39.5, reset: 45)],
                                             planNow: "plus"))
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: try PlanCheckTestTable.load(),
                                                                  now: F.base + 60 * F.day))
        let why = panel.why
        var lines: [String] = [panel.heading, why.rule]
        lines += panel.sentences
        lines += why.facts
        lines += why.dated.map { "\($0.label) \($0.value)" }
        lines += why.coverage
        lines += why.notes
        XCTAssertEqual(lines.filter { $0.contains("Mar 6") }, ["Kvotar started checking coverage on Mar 6."])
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
                                             planNow: "plus"))
        XCTAssertEqual(result.conclusion.rule, 8)
        let look = try XCTUnwrap(result.earlyLook)
        XCTAssertEqual(look.weeks.count, 2)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table,
                                                                  now: F.base + 60 * F.day))
        XCTAssertEqual(panel.sentences.first, "It reached 100% in 2 of the last 4 weeks.")
        XCTAssertEqual(panel.why.dated.map(\.label), ["Mar 8 · Weekly", "Mar 1 · Weekly"])
        var lines = panel.why.facts
        lines += panel.why.notes
        lines += panel.why.coverage
        XCTAssertFalse(lines.contains { $0.contains("ran out") || $0.contains("block") && !$0.hasPrefix("Older") },
                       "\(lines)")
        XCTAssertTrue(panel.why.stops.isEmpty)
    }

    /// Nothing else moves: with older evidence added to every fixture, everything but the early
    /// look is as before.
    func testNothingElseMoves() throws {
        let table = try PlanCheckTestTable.load()
        let readings = stride(from: 0.0, through: 70, by: 2).map { F.old($0, reset: nil) }
        for name in F.names {
            let plain = try XCTUnwrap(F.fixture(name, table: table, older: .init(planNow: nil)), name).result
            let added = try XCTUnwrap(F.fixture(name, table: table, older: .init(readings: readings, planNow: "plus")),
                                      name).result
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
