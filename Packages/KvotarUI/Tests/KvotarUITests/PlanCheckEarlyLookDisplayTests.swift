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

    func testWhyThisConclusion() throws {
        let why = try PlanCheckTestTable.fixture("early-look-why").panel.why
        XCTAssertEqual(why.rule, "An early look needs a weekly limit at 100% in 2 or more of the last 4 weeks.")
        XCTAssertEqual(Array(why.facts.prefix(2)),
                       ["To say this plan fits, Kvotar needs two weeks that pass the coverage check.",
                        "Kvotar started checking coverage on Mar 6."])
        XCTAssertFalse(why.facts.contains("Kvotar needs two weeks of readings to tell whether this plan fits."))
        XCTAssertEqual(why.dated.map { "\($0.label) = \($0.value)" },
                       ["Feb 25 · Weekly = 100% used · older reading",
                        "Feb 18 · Weekly = 100% used · older reading"])
        XCTAssertEqual(why.coverage.first,
                       "New readings only: 1 week met the coverage check, 1 was partly covered and 2 had no readings.")
        XCTAssertEqual(Array(why.notes.prefix(4)),
                       ["Older readings can’t show whether you were blocked, and don’t show every plan change.",
                        "Some readings are from before this version of Kvotar.",
                        "Some are from before Kvotar told accounts apart. They are counted as this account’s.",
                        "From Codex's own records on this Mac."])

        // Kvotar's own readings, keyed: no note about accounts, and none about the imports.
        let own = try PlanCheckTestTable.fixture("early-look").panel.why
        XCTAssertEqual(Array(own.notes.prefix(2)),
                       ["Older readings can’t show whether you were blocked, and don’t show every plan change.",
                        "Some readings are from before this version of Kvotar."])
        XCTAssertFalse(own.notes.contains { $0.hasPrefix("Some are from before") || $0.hasPrefix("From ") })
        let claude = try PlanCheckTestTable.fixture("early-look-claude").panel.why
        XCTAssertEqual(Array(claude.notes.prefix(2)),
                       ["Older readings can’t show whether you were blocked, and don’t show every plan change.",
                        "From the Claude desktop app's records on this Mac, matched by organization only."])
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

    /// Updated during an open Claude week that read 100 % with credits keeping access open, and
    /// one older full week: the open week counts, so the new readings' total names the completed
    /// weeks it is about.
    func testAnOpenWeekRenamesTheCoverageTotal() throws {
        let on = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 10, currency: "USD",
                            currencyExponent: 2)
        let r = F.Recorder(tool: .claude, account: F.claudeKey)
        r.history(from: 60 * F.day, to: 61 * F.day, plan: "pro", extra: on)
        var t = 61 * F.day + F.hour
        while t <= 61 * F.day + 2 * F.hour {
            r.write(r.claude(five: F.L(5, t + 5 * F.hour), weekly: F.L(100, 66 * F.day), extra: on, at: t), at: t)
            t += 10 * F.minute
        }
        let table = try PlanCheckTestTable.load()
        let asOf = 61 * F.day + 2 * F.hour
        let result = r.evaluate(asOf: asOf, table: table,
                                older: .init(readings: [F.old(50, reset: 52)], planNow: "pro"))
        XCTAssertEqual(result.conclusion.rule, 8)
        let look = try XCTUnwrap(result.earlyLook)
        XCTAssertTrue(look.openWeekCounts)
        XCTAssertEqual(look.weeks.map(\.week.isOpen), [true, false])
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + asOf))
        XCTAssertEqual(panel.why.coverage.first,
                       "New readings in the last 4 completed weeks: 0 weeks met the coverage check and 4 had no readings.")
        XCTAssertEqual(panel.why.dated.map(\.value), ["100% used", "100% used · older reading"])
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
