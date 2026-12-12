import XCTest
@testable import KvotarCore

/// One weekly rule in the state (owner ruling 2026-12-08): a seven-day primary is ranked by the
/// weekly tiers like the secondary weekly, and a weekly that has lost its warning lets go of the
/// colour at once instead of after the three-poll hold.
final class WeeklyRuleStateTests: XCTestCase {

    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let week = 7.0 * 86_400

    private func calm(_ tool: Tool) -> Forecast {
        Forecast(tool: tool, tier: .fullRunway, runwayMinutes: 600, burnRatePerMin: 0.05,
                 isEstimate: false, pollCount: 10)
    }

    private func poll(_ snapshot: QuotaSnapshot, at now: Date,
                      forecast: Forecast? = nil) -> StateInputs {
        StateInputs(tool: snapshot.tool, snapshot: snapshot, health: .healthy,
                    forecast: forecast ?? calm(snapshot.tool), trigger: .poll, now: now)
    }

    /// A five-hour window with room over a weekly at `used`, resetting at `reset`.
    private func secondary(_ tool: Tool, used: Double, reset: Date, at now: Date,
                           monthlyUsed: Double? = nil) -> QuotaSnapshot {
        QuotaSnapshot(
            tool: tool, primaryUsedPct: 20, primaryResetsAt: now.addingTimeInterval(3600),
            primaryWindowSeconds: 18_000, secondaryUsedPct: used, secondaryResetsAt: reset,
            secondaryWindowSeconds: tool == .codex ? Int(week) : nil,
            rateLimitReached: false, extraUsage: .disabled,
            monthlyLimit: monthlyUsed.map {
                MonthlyLimit(limitAmount: 100, usedAmount: $0, remainingPercent: Int(100 - $0),
                             resetsAt: base.addingTimeInterval(15 * 86_400))
            })
    }

    /// A Codex weekly-only plan: one seven-day window.
    private func weeklyOnly(used: Double, reset: Date) -> QuotaSnapshot {
        QuotaSnapshot(
            tool: .codex, primaryUsedPct: used, primaryResetsAt: reset,
            primaryWindowSeconds: QuotaSnapshot.weeklyPrimarySeconds,
            secondaryUsedPct: nil, secondaryResetsAt: nil,
            rateLimitReached: used >= 100, extraUsage: .disabled, planType: "pro")
    }

    // MARK: A seven-day primary is ranked by the weekly tiers

    func testASevenDayPrimaryAtEightyFiveWithThirtyNineHoursLeftIsAmber() {
        let reset = base.addingTimeInterval(39 * 3600)
        let snapshot = weeklyOnly(used: 85, reset: reset)
        XCTAssertEqual(StateEngine.classify(poll(snapshot, at: base), isStale: false),
                       .limitAheadOfPace, "projection 110.70 %: amber, not red")
    }

    func testASevenDayPrimaryIsRedOnlyWhileThePaceRunsOut() {
        let fourDays = weeklyOnly(used: 91, reset: base.addingTimeInterval(4 * 86_400))
        XCTAssertEqual(StateEngine.classify(poll(fourDays, at: base), isStale: false),
                       .limitNearlySpent)
        let threeHours = weeklyOnly(used: 91, reset: base.addingTimeInterval(3 * 3600))
        XCTAssertEqual(StateEngine.classify(poll(threeHours, at: base), isStale: false), .healthy)
    }

    func testAtRiskStaysOnASevenDayPrimary() {
        let snapshot = weeklyOnly(used: 91, reset: base.addingTimeInterval(4 * 86_400))
        let short = Forecast(tool: .codex, tier: .fullRunway, runwayMinutes: 12,
                             burnRatePerMin: 0.7, isEstimate: false, pollCount: 10)
        XCTAssertEqual(StateEngine.classify(poll(snapshot, at: base, forecast: short),
                                            isStale: false), .atRisk)
    }

    func testTheTransitionCarriesTheSevenDayPrimary() async {
        let engine = StateEngine()
        let reset = base.addingTimeInterval(4 * 86_400)
        _ = await engine.evaluate(poll(weeklyOnly(used: 60, reset: reset), at: base))
        let red = await engine.evaluate(poll(weeklyOnly(used: 91, reset: reset),
                                             at: base.addingTimeInterval(120)))
        XCTAssertEqual(red.change?.new, .limitNearlySpent)
        XCTAssertEqual(red.change?.longLimit?.limit, .primary)
    }

    // MARK: A weekly that loses its warning clears at once

    /// Red weekly, then the calendar catches up with the same usage: the first calmer poll
    /// clears it, with the transition, on both tools and in both slots.
    func testARedWeeklyClearsOnTheFirstCalmerPoll() async {
        for tool in Tool.allCases {
            let engine = StateEngine()
            let reset = base.addingTimeInterval(4 * 86_400)
            let red = await engine.evaluate(poll(secondary(tool, used: 91, reset: reset, at: base),
                                                 at: base))
            XCTAssertEqual(red.state, .limitNearlySpent, "\(tool)")
            let late = reset.addingTimeInterval(-3 * 3600)
            let calmed = await engine.evaluate(poll(secondary(tool, used: 91, reset: reset,
                                                              at: late), at: late))
            XCTAssertEqual(calmed.state, .healthy, "\(tool)")
            XCTAssertEqual(calmed.change?.previous, .limitNearlySpent, "\(tool)")
        }
        let engine = StateEngine()
        let reset = base.addingTimeInterval(4 * 86_400)
        _ = await engine.evaluate(poll(weeklyOnly(used: 91, reset: reset), at: base))
        let late = reset.addingTimeInterval(-3 * 3600)
        let calmed = await engine.evaluate(poll(weeklyOnly(used: 91, reset: reset), at: late))
        XCTAssertEqual(calmed.state, .healthy, "seven-day primary")
    }

    func testAnAmberWeeklyClearsOnTheFirstCalmerPoll() async {
        let engine = StateEngine()
        let reset = base.addingTimeInterval(4 * 86_400)
        // 70 % used at 3/7 of the week: amber.
        let amber = await engine.evaluate(poll(secondary(.claude, used: 70, reset: reset, at: base),
                                               at: base))
        XCTAssertEqual(amber.state, .limitAheadOfPace)
        // Two days later, same usage: on pace.
        let later = base.addingTimeInterval(2 * 86_400)
        let calmed = await engine.evaluate(poll(secondary(.claude, used: 70, reset: reset,
                                                          at: later), at: later))
        XCTAssertEqual(calmed.state, .healthy)
    }

    func testRedToAmberIsImmediateToo() async {
        let engine = StateEngine()
        let reset = base.addingTimeInterval(4 * 86_400)
        _ = await engine.evaluate(poll(weeklyOnly(used: 92, reset: reset), at: base))
        // The provider corrects the reading down to 85 %: amber now, at once.
        let next = base.addingTimeInterval(120)
        let amber = await engine.evaluate(poll(weeklyOnly(used: 85, reset: reset), at: next))
        XCTAssertEqual(amber.state, .limitAheadOfPace)
    }

    /// A weekly that calms beside a monthly still ahead of its month: the monthly's warning is
    /// what shows next, at once.
    func testAStillWarningMonthlyTakesOverAtOnce() async {
        let engine = StateEngine()
        let reset = base.addingTimeInterval(4 * 86_400)
        // Monthly 80 % used half-way through: amber.
        let red = await engine.evaluate(poll(secondary(.claude, used: 91, reset: reset, at: base,
                                                       monthlyUsed: 80), at: base))
        XCTAssertEqual(red.state, .limitNearlySpent)
        let late = reset.addingTimeInterval(-3 * 3600)
        let next = await engine.evaluate(poll(secondary(.claude, used: 91, reset: reset, at: late,
                                                        monthlyUsed: 80), at: late))
        XCTAssertEqual(next.state, .limitAheadOfPace)
    }

    /// A monthly that loses its warning keeps today's three-poll hold.
    func testAMonthlyKeepsTheHold() async {
        let engine = StateEngine()
        func reading(_ used: Double) -> QuotaSnapshot {
            QuotaSnapshot(
                tool: .claude, primaryUsedPct: 20, primaryResetsAt: base.addingTimeInterval(3600),
                primaryWindowSeconds: 18_000, secondaryUsedPct: nil, secondaryResetsAt: nil,
                rateLimitReached: false, extraUsage: .disabled,
                monthlyLimit: MonthlyLimit(limitAmount: 100, usedAmount: used,
                                           remainingPercent: Int(100 - used),
                                           resetsAt: base.addingTimeInterval(15 * 86_400)))
        }
        let red = await engine.evaluate(poll(reading(92), at: base))
        XCTAssertEqual(red.state, .limitNearlySpent)
        for i in 1...2 {
            let held = await engine.evaluate(poll(reading(20), at: base.addingTimeInterval(Double(i) * 120)))
            XCTAssertEqual(held.state, .limitNearlySpent, "calm poll \(i) holds")
        }
        let released = await engine.evaluate(poll(reading(20), at: base.addingTimeInterval(360)))
        XCTAssertEqual(released.state, .healthy)
    }

    /// A five-hour warning keeps its hold whatever the weekly is doing.
    func testAFiveHourWarningKeepsTheHold() async {
        let engine = StateEngine()
        let reset = base.addingTimeInterval(4 * 86_400)
        func reading(runway: Double, at now: Date) -> StateInputs {
            let snapshot = QuotaSnapshot(
                tool: .claude, primaryUsedPct: 68, primaryResetsAt: base.addingTimeInterval(7200),
                primaryWindowSeconds: 18_000, secondaryUsedPct: 30, secondaryResetsAt: reset,
                rateLimitReached: false, extraUsage: .disabled)
            return poll(snapshot, at: now, forecast: Forecast(
                tool: .claude, tier: .fullRunway, runwayMinutes: runway, burnRatePerMin: 1,
                isEstimate: false, pollCount: 10))
        }
        let elevated = await engine.evaluate(reading(runway: 38, at: base))
        XCTAssertEqual(elevated.state, .elevated)
        let held = await engine.evaluate(reading(runway: 400, at: base.addingTimeInterval(120)))
        XCTAssertEqual(held.state, .elevated)
    }
}
