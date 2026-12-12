import XCTest
@testable import KvotarCore

/// The short window's own assessment (owner ruling 2026-12-08): one derivation behind the
/// popover's `5-hour` row and the weekly notice's "Your 5-hour window is fine".
final class FiveHourAssessmentTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(used: Double, resetMinutes: Double, width: Int? = 18_000)
        -> QuotaSnapshot {
        QuotaSnapshot(tool: .claude, primaryUsedPct: used,
                      primaryResetsAt: now.addingTimeInterval(resetMinutes * 60),
                      primaryWindowSeconds: width, secondaryUsedPct: 91,
                      secondaryResetsAt: now.addingTimeInterval(4 * 86_400),
                      rateLimitReached: false, extraUsage: .disabled)
    }

    private func forecast(runway: Double?, burn: Double? = 1) -> Forecast {
        Forecast(tool: .claude, tier: .fullRunway, runwayMinutes: runway, burnRatePerMin: burn,
                 isEstimate: false, pollCount: 10)
    }

    /// The colour review's case: 70 % used, its reset 120 minutes out, a ten-minute runway.
    func testSeventyUsedWithATenMinuteRunwayRunsOutFirst() throws {
        let a = try XCTUnwrap(FiveHourAssessment.assess(
            snapshot: reading(used: 70, resetMinutes: 120), forecast: forecast(runway: 10),
            now: now))
        XCTAssertEqual(a.outlook, .runsOutFirst)
        XCTAssertEqual(a.runwayMinutes, 10)
        XCTAssertFalse(a.isFine)
        XCTAssertEqual(a.usedPct, 70)
        XCTAssertEqual(a.resetsAt, now.addingTimeInterval(120 * 60))
    }

    func testAMeasuredRunwayPastTheResetIsFine() throws {
        let a = try XCTUnwrap(FiveHourAssessment.assess(
            snapshot: reading(used: 40, resetMinutes: 120), forecast: forecast(runway: 400),
            now: now))
        XCTAssertEqual(a.outlook, .resetComesFirst)
        XCTAssertTrue(a.isFine)
        let flat = try XCTUnwrap(FiveHourAssessment.assess(
            snapshot: reading(used: 40, resetMinutes: 120),
            forecast: forecast(runway: nil, burn: 0), now: now))
        XCTAssertTrue(flat.isFine, "a measured zero burn")
    }

    func testNoForecastEvidenceIsNotFine() throws {
        let a = try XCTUnwrap(FiveHourAssessment.assess(
            snapshot: reading(used: 40, resetMinutes: 120),
            forecast: forecast(runway: nil, burn: nil), now: now))
        XCTAssertEqual(a.outlook, .unknown)
        XCTAssertFalse(a.isFine)
        XCTAssertFalse(try XCTUnwrap(FiveHourAssessment.assess(
            snapshot: reading(used: 40, resetMinutes: 120), forecast: nil, now: now)).isFine)
    }

    /// A runway shorter than the reset that the pace clock does not confirm is not "fine"
    /// either — it is simply not known.
    func testAnUnconfirmedShortRunwayIsUnknown() throws {
        // 10 % used two hours into five: under pace.
        let a = try XCTUnwrap(FiveHourAssessment.assess(
            snapshot: reading(used: 10, resetMinutes: 180), forecast: forecast(runway: 60),
            now: now))
        XCTAssertEqual(a.outlook, .unknown)
    }

    func testASpentWindowIsNotFine() throws {
        let a = try XCTUnwrap(FiveHourAssessment.assess(
            snapshot: reading(used: 100, resetMinutes: 60), forecast: forecast(runway: 400),
            now: now))
        XCTAssertFalse(a.isFine)
    }

    func testAWeeklyOnlyPlanHasNoFiveHourWindow() {
        XCTAssertNil(FiveHourAssessment.assess(
            snapshot: reading(used: 40, resetMinutes: 3 * 86_400 / 60,
                              width: QuotaSnapshot.weeklyPrimarySeconds),
            forecast: forecast(runway: 400), now: now))
    }

    /// The state engine computes the same assessment for the transition that carries it.
    func testTheTransitionCarriesIt() async {
        let engine = StateEngine()
        let calm = reading(used: 20, resetMinutes: 120)
        let quiet = QuotaSnapshot(tool: .claude, primaryUsedPct: 20,
                                  primaryResetsAt: now.addingTimeInterval(7200),
                                  primaryWindowSeconds: 18_000, secondaryUsedPct: 30,
                                  secondaryResetsAt: now.addingTimeInterval(4 * 86_400),
                                  rateLimitReached: false, extraUsage: .disabled)
        _ = await engine.evaluate(StateInputs(tool: .claude, snapshot: quiet, health: .healthy,
                                              forecast: forecast(runway: 400), trigger: .poll,
                                              now: now))
        let red = await engine.evaluate(StateInputs(tool: .claude, snapshot: calm,
                                                    health: .healthy,
                                                    forecast: forecast(runway: 400),
                                                    trigger: .poll, now: now))
        XCTAssertEqual(red.change?.new, .limitNearlySpent)
        XCTAssertEqual(red.change?.fiveHour,
                       FiveHourAssessment.assess(snapshot: calm, forecast: forecast(runway: 400),
                                                 now: now))
        XCTAssertEqual(red.change?.fiveHour?.isFine, true)
    }
}
