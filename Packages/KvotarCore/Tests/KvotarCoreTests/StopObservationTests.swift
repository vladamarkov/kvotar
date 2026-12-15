import XCTest
@testable import KvotarCore

/// The one blocked test the state engine and the record of runs share
/// (docs/spec/stops-and-plan-check.md). Synthetic values only.
final class StopObservationTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(primary: Double? = 10, primaryReset: TimeInterval? = 3_600,
                         secondary: Double? = nil, secondaryReset: TimeInterval = 86_400,
                         flag: Bool? = false, spend: Bool? = nil,
                         monthly: MonthlyLimit? = nil,
                         models: [AdditionalRateLimit] = []) -> QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: primary,
                      primaryResetsAt: primaryReset.map { now + $0 },
                      primaryWindowSeconds: 18_000, secondaryUsedPct: secondary,
                      secondaryResetsAt: secondary == nil ? nil : now + secondaryReset,
                      rateLimitReached: flag, spendControlReached: spend,
                      additionalRateLimits: models, monthlyLimit: monthly)
    }

    func testEachBlockAndItsOrder() {
        XCTAssertNil(StopObservation.hardBlock(of: reading(), at: now))
        XCTAssertEqual(StopObservation.hardBlock(of: reading(primary: 100), at: now), .overQuota)
        XCTAssertEqual(StopObservation.hardBlock(of: reading(secondary: 100), at: now), .overQuota)
        XCTAssertEqual(StopObservation.hardBlock(of: reading(flag: true), at: now), .overQuota)
        let atCap = MonthlyLimit(limitAmount: 100, usedAmount: 100, remainingPercent: 0,
                                 resetsAt: now + 10 * 86_400)
        XCTAssertEqual(StopObservation.hardBlock(of: reading(primary: 100, monthly: atCap),
                                                 at: now), .spendControl,
                       "Spend control is ranked before Over quota, as in the state")
        XCTAssertEqual(StopObservation.hardBlock(of: reading(spend: true), at: now), .spendControl)
    }

    /// A limit whose reset has passed is not spent, also when the provider still sends 100; the
    /// stored percent is not the test.
    func testALimitPastItsResetIsNotSpent() {
        XCTAssertNil(StopObservation.hardBlock(
            of: reading(primary: 100, primaryReset: -3_600, flag: true), at: now))
        XCTAssertEqual(StopObservation.hardBlock(
            of: reading(primary: 100, primaryReset: 30, flag: true), at: now), .overQuota,
                       "within the 60 s tolerance the window still stands")
    }

    func testAModelLimitNeverDecidesIt() {
        let model = AdditionalRateLimit(id: "m", name: "M", usedPercent: 100,
                                        resetsAt: now + 3_600, primaryWindowSeconds: 604_800)
        XCTAssertNil(StopObservation.hardBlock(of: reading(models: [model]), at: now))
    }

    /// The state's ranks 2 and 3 are this test, for every reading that reaches them.
    func testTheStateAgreesWithTheTest() {
        let cases: [QuotaSnapshot] = [
            reading(), reading(primary: 100), reading(secondary: 100), reading(flag: true),
            reading(spend: true), reading(primary: 100, primaryReset: -3_600, flag: true),
        ]
        for snapshot in cases {
            let inputs = StateInputs(tool: .codex, snapshot: snapshot, health: .healthy,
                                     forecast: Forecast(tool: .codex, tier: .unknown, runwayMinutes: nil,
                                                       burnRatePerMin: nil, isEstimate: false,
                                                       pollCount: 3),
                                     trigger: .poll, now: now)
            let state = StateEngine.classify(inputs, isStale: false)
            switch StopObservation.hardBlock(of: snapshot, at: now) {
            case .spendControl: XCTAssertEqual(state, .spendControl)
            case .overQuota: XCTAssertEqual(state, .overQuota)
            case nil: XCTAssertFalse(state == .spendControl || state == .overQuota)
            }
        }
    }
}
