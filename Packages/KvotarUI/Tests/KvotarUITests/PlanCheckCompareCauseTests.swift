import XCTest
import KvotarCore
@testable import KvotarUI

/// Review 1, findings 1–4: what keeps a fit from being whole stays in view, and the cause line
/// counts each limit and each kind of reset apart.
final class PlanCheckCompareCauseTests: XCTestCase {
    typealias F = PlanCheckFixtures

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private func sheet(_ f: F.Fixture, _ target: PlanComparison.Target?,
                       _ range: PlanComparison.Range = .eight) -> PlanCheckCompareSheet {
        PlanCheckDisplay.compareSheet(f.panel.plans, target: target, range: range)
    }

    /// Every line of the verdict, the lead first.
    private func said(_ s: PlanCheckCompareSheet) -> [String] { [s.lead].compactMap { $0 } + s.details }

    /// Finding 1: eight light weeks, this week already at 95%, 50% selected. A partial fit leads
    /// with the warning, and the busiest week goes to Details.
    func testANearlyFullOpenWeekLeadsAPartialFit() throws {
        let f = try PlanCheckCompareTests.max(weekly: { $0 >= 59 * F.day ? 95 : 10 }, five: 5)
        let s = sheet(f, .custom(percent: 50))
        XCTAssertEqual(s.summaryTitle, "Your weekly use would fit.")
        XCTAssertEqual(s.lead, "This week your weekly limit already reached 95%.")
        XCTAssertEqual(s.details.first, "Your busiest week, the week to Mar 15, would use about 20% of the weekly allowance.")
        XCTAssertEqual(said(s).filter { $0.contains("95%") }.count, 1)
    }

    /// Finding 1: two weeks with no reading at 150%: the gap line, combined for both limits,
    /// leads the partial fit; the busiest week is in Details.
    func testMissingWeeksLeadAPartialFit() throws {
        let s = sheet(try gapped(), .custom(percent: 150))
        XCTAssertEqual(s.summaryTitle, "Your weekly use would fit.")
        XCTAssertEqual(s.lead, "2 of the 8 weeks have no reading.")
        XCTAssertTrue(s.details.contains("Your busiest week, the week to Mar 15, would use about 9% of the weekly allowance."), "\(s.details)")
        XCTAssertFalse(s.details.contains(s.lead ?? ""))
    }

    /// Finding 2: a proven saved reset and a window cut short on the same limit are counted
    /// apart; neither is credited to the other. The rows say the same.
    func testASavedResetAndAWindowResetEarlyAreCountedApart() throws {
        let s = sheet(try mixed(), .custom(percent: 150))
        XCTAssertEqual(s.lead, "A saved reset kept your weekly limit open in 1 week and its window was reset early in 1 week, so how much more you’d have used isn’t known.")
        let notes = try XCTUnwrap(s.limits.first { $0.name == "Weekly" }).rows.flatMap(\.notes)
        XCTAssertEqual(notes.filter { $0 == "Saved reset used" }.count, 1, "\(notes)")
        XCTAssertEqual(notes.filter { $0 == "Reset early" }.count, 1, "\(notes)")
        XCTAssertFalse(said(s).contains { $0.contains("in 2 weeks") }, "\(said(s))")
    }

    /// Finding 3: two hits in the open week, the weekly limit and Fable: one leads, the other
    /// stays in Details; each said once.
    func testTwoOpenHitsAreEachSaidOnce() throws {
        let f = try PlanCheckCompareTests.max(weekly: { $0 >= 59 * F.day ? 100 : 10 }, five: 5,
                                              fable: { $0 >= 59 * F.day ? 100 : 10 })
        for target in [PlanComparison.Target.custom(percent: 150), nil] {
            let lines = said(sheet(f, target))
            XCTAssertEqual(lines.first, "Your weekly limit already reached 100% this week, so actual demand is unknown.")
            XCTAssertEqual(lines.filter { $0.contains("Fable weekly limit already reached 100% this week") }.count, 1, "\(lines)")
            XCTAssertEqual(lines.filter { $0.contains("Your weekly limit already reached 100%") }.count, 1, "\(lines)")
        }
    }

    /// Finding 3: a saved refill and a hit in the open week, each said once.
    func testAnOpenRefillKeepsTheOtherHit() throws {
        let lines = said(sheet(try openRefill(), .custom(percent: 150)))
        XCTAssertEqual(lines.first, "This week a saved reset already refilled your weekly limit, so actual demand is unknown.")
        XCTAssertEqual(lines.filter { $0.contains("refilled your weekly limit") }.count, 1, "\(lines)")
        XCTAssertEqual(lines.filter { $0 == "Your Fable weekly limit already reached 100% this week." }.count, 1, "\(lines)")
    }

    /// Finding 4: one model with a 5-hour and a weekly limit: each named with its window, in the
    /// title and the lead. One model with one limit keeps its bare name
    /// (PlanCheckCompareTests.testCantTellLeadsWithTheFigure).
    func testOneModelsTwoLimitsAreNamedByWindow() throws {
        let f = try meters()
        let s = sheet(f, .custom(percent: 150))
        XCTAssertEqual(s.summaryTitle, "M 5-hour use at 150% of your allowance, week to Feb 5: at least 66%.")
        XCTAssertEqual(s.lead, "M 5-hour hit its limit in 1 week and m weekly hit its limit in 2 weeks, so actual demand is unknown.")
        XCTAssertEqual(sheet(f, nil).summaryTitle, "M 5-hour use on Plus, week to Feb 5: at least 100%.")
    }

    /// Finding 6: Claude Max after its ratios expired keeps the marks' own fallback: no end
    /// labels, the plain hint; Codex Pro 100 names its neighbours.
    func testNeighbourLabelsAreCodexOnly() throws {
        let stale = try PlanCheckTestTable.fixture("max")
        let lookup = try XCTUnwrap(stale.panel.plans.table)
            .ratio(from: "claude-max", to: "claude-pro", limit: "weekly", asOf: stale.result.asOf)
        XCTAssertEqual(lookup, .none(.stale), "the ratios are too old to use")
        let max = sheet(stale, nil)
        XCTAssertEqual(max.marks.map(\.name), ["Max"])
        XCTAssertNil(max.smallerEnd)
        XCTAssertNil(max.largerEnd)
        XCTAssertEqual(max.hint, "Drag to try a different allowance. Plan sizes aren’t verified.")
        let pro100 = sheet(try codex(), nil)
        XCTAssertEqual(pro100.smallerEnd, "Smaller: Plus · $20/mo")
        XCTAssertEqual(pro100.largerEnd, "Larger: Pro 200 · $200/mo")
    }

    /// Codex Pro 100 read every four hours for three weeks.
    private func codex() throws -> F.Fixture {
        let d = F.day
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        var t = 0.0
        while t < 21 * d {
            let due = (t / (7 * d)).rounded(.down) * 7 * d + 7 * d
            r.write(r.codex(five: F.L(4, t + 5 * F.hour), weekly: F.L(30, due), plan: "prolite", at: t), at: t)
            t += 4 * F.hour
        }
        let result = r.evaluate(asOf: 21 * d, table: table)
        return .init(name: "pro100", result: result, context: .init(email: nil, table: table, now: F.base + 21 * d))
    }

    /// Claude Max, light weeks, no reading at all from day 24 to day 38: two weeks with none.
    private func gapped() throws -> F.Fixture {
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .claude, account: AccountKey(rawValue: "claude:synthetic-gaps"))
        var at: TimeInterval = 0
        let asOf = 59.5 * F.day
        while at <= asOf - F.hour {
            if at < 24 * F.day || at >= 38 * F.day {
                r.write(r.claude(five: .init(5, at + 5 * F.hour), weekly: .init(14, r.weeklyReset(at)), credential: "max",
                                 tier: "default_claude_max_5x", at: at), at: at)
            }
            at += 4 * F.hour
        }
        let result = r.evaluate(asOf: asOf, table: table)
        return .init(name: "gapped", result: result, context: .init(email: nil, table: table, now: F.base + asOf))
    }

    /// Codex windows, each `(from, due, end, weekly)`: readings every four hours from `from` to
    /// `end` (the window's last reading two hours before it; nil: open to `to`), at 10% until the
    /// last day, then `weekly`.
    typealias Window = (from: TimeInterval, due: TimeInterval, end: TimeInterval?, weekly: Double)

    private func windows(_ list: [Window], to: TimeInterval,
                 models: ((TimeInterval, TimeInterval) -> [(String, F.L)])? = nil,
                 extra: (F.Recorder) -> Void = { _ in }) throws -> F.Fixture {
        let (d, h) = (F.day, F.hour)
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        for (from, due, end, weekly) in list {
            var t = from
            let last = end.map { $0 - 2 * h } ?? to
            while t <= last {
                let late = end.map { t >= $0 - d } ?? false
                r.write(r.codex(five: F.L(4, t + 5 * h), weekly: F.L(late ? weekly : min(weekly, 10), due),
                                models: models?(t, due) ?? [], at: t), at: t)
                t += 4 * h
            }
        }
        extra(r)
        let result = r.evaluate(asOf: to, table: table)
        return .init(name: "windows", result: result, context: .init(email: nil, table: table, now: F.base + to))
    }

    /// One weekly limit: a saved reset with its count drop in the window to day 18, and another
    /// window cut short at 94% on day 29 with no such drop.
    private func mixed() throws -> F.Fixture {
        let d = F.day
        return try windows([(4 * d, 11 * d, 11 * d, 20), (11 * d, 18 * d, 18 * d, 20), (18 * d, 25 * d, 25 * d, 20),
                            (25 * d, 32 * d, 29 * d, 94), (29 * d, 36 * d, 36 * d, 20), (36 * d, 43 * d, 43 * d, 20),
                            (43 * d, 50 * d, nil, 20)], to: 47 * d, extra: { r in
            let a = 15 * d + 2 * F.hour
            r.write(r.codex(five: F.L(5, a + 5 * F.hour), weekly: F.L(92, 18 * d),
                            saved: SavedResets(count: 3, complete: true), at: a), at: a)
            r.write(r.codex(five: F.L(5, a + 5 * F.hour), weekly: F.L(0, 18 * d),
                            saved: SavedResets(count: 2, complete: true), at: a + 2 * F.minute), at: a + 2 * F.minute)
        })
    }

    /// Model `m` with a 5-hour and a weekly limit: the 5-hour one full in one week, the weekly
    /// one in two.
    private func meters() throws -> F.Fixture {
        let (d, h) = (F.day, F.hour)
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        var t = 0.0
        let end = 49 * d
        while t < end {
            let due = (t / (7 * d)).rounded(.down) * 7 * d + 7 * d
            let fiveFull = (16 * d..<16 * d + 4 * h).contains(t)
            let weekFull = (due == 35 * d || due == 42 * d) && t >= due - d
            let base = r.codex(five: F.L(4, t + 5 * h), weekly: F.L(20, due), at: t)
            let fiveUsed: Double = fiveFull ? 100 : 5
            let weekUsed: Double = weekFull ? 100 : 20
            let fiveReset: Date = F.base + t + 5 * h
            let weekReset: Date = F.base + due
            let window = AdditionalRateLimit.Window(usedPercent: weekUsed, resetsAt: weekReset, windowSeconds: 604_800)
            let m = AdditionalRateLimit(id: "m", name: "m", usedPercent: fiveUsed, resetsAt: fiveReset,
                                        primaryWindowSeconds: 18_000, secondary: window)
            let reached: Bool = fiveFull || weekFull
            let snapshot = QuotaSnapshot(tool: .codex, primaryUsedPct: base.primaryUsedPct,
                                         primaryResetsAt: base.primaryResetsAt, primaryWindowSeconds: 18_000,
                                         secondaryUsedPct: base.secondaryUsedPct,
                                         secondaryResetsAt: base.secondaryResetsAt, secondaryWindowSeconds: 604_800,
                                         rateLimitReached: reached, additionalRateLimits: [m],
                                         accountKey: base.accountKey, provenance: base.provenance)
            r.write(snapshot, at: t)
            t += 4 * h
        }
        let result = r.evaluate(asOf: end, table: table)
        return .init(name: "meters", result: result, context: .init(email: nil, table: table, now: F.base + end))
    }

    /// Quiet weeks; in the open week a saved reset refilled the weekly limit and Fable reached 100%.
    private func openRefill() throws -> F.Fixture {
        let d = F.day
        return try windows([(0, 7 * d, 7 * d, 20), (7 * d, 14 * d, 14 * d, 20), (14 * d, 21 * d, 21 * d, 20),
                            (21 * d, 28 * d, 28 * d, 20), (28 * d, 35 * d, nil, 20)], to: 33 * d,
                           models: { t, due in [("Fable", F.L(t >= 31 * d ? 100 : 10, due))] }, extra: { r in
            let a = 30 * d + 2 * F.hour
            r.write(r.codex(five: F.L(5, a + 5 * F.hour), weekly: F.L(92, 35 * d),
                            saved: SavedResets(count: 3, complete: true), at: a), at: a)
            r.write(r.codex(five: F.L(5, a + 5 * F.hour), weekly: F.L(0, 35 * d),
                            saved: SavedResets(count: 2, complete: true), at: a + 2 * F.minute), at: a + 2 * F.minute)
        })
    }
}
