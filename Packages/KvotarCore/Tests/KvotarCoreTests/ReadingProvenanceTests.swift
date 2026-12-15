import XCTest
@testable import KvotarCore

/// A reading's provenance survives every rebuild of the snapshot, and its reached signals expire
/// with the flag they raised (docs/spec/stops-and-plan-check.md). Synthetic values only.
final class ReadingProvenanceTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private var provenance: ReadingProvenance {
        ReadingProvenance(
            plans: [PlanReading(source: .codexAccount, readAt: now - 30, word: "plus"),
                    PlanReading(source: .codexWeb, readAt: now - 10, word: "pro")],
            reachedSignals: [.provider, .goalDatabase], balance: 12.5)
    }

    private func snapshot(primaryReset: Date, secondaryPct: Double = 40,
                          secondaryReset: Date? = nil,
                          split: WeeklySplit? = nil) -> QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: 100, primaryResetsAt: primaryReset,
                      primaryWindowSeconds: 18_000, secondaryUsedPct: secondaryPct,
                      secondaryResetsAt: secondaryReset ?? now + 3 * 86_400,
                      secondaryWindowSeconds: 7 * 86_400, rateLimitReached: true,
                      accountKey: .unidentified, weeklySplit: split,
                      provenance: provenance)
    }

    func testProvenanceSurvivesAWindowThatDidNotExpire() {
        let live = snapshot(primaryReset: now + 600)
        XCTAssertEqual(live.degradingExpiredWindows(now: now).provenance, provenance)
    }

    /// Another window expiring (here a model's) rebuilds the snapshot; the provenance is kept.
    func testProvenanceSurvivesARebuildForAnotherWindow() {
        var live = snapshot(primaryReset: now + 600)
        live = QuotaSnapshot(
            tool: live.tool, primaryUsedPct: live.primaryUsedPct,
            primaryResetsAt: live.primaryResetsAt, primaryWindowSeconds: 18_000,
            secondaryUsedPct: 40, secondaryResetsAt: live.secondaryResetsAt,
            secondaryWindowSeconds: 7 * 86_400, rateLimitReached: true,
            additionalRateLimits: [AdditionalRateLimit(id: "m", name: "M", usedPercent: 50,
                                                       resetsAt: now - 3_600,
                                                       primaryWindowSeconds: 18_000)],
            accountKey: .unidentified, provenance: provenance)
        let degraded = live.degradingExpiredWindows(now: now)
        XCTAssertNotEqual(degraded.additionalRateLimits, live.additionalRateLimits)
        XCTAssertEqual(degraded.provenance, provenance)
    }

    /// The flag's window expired while the weekly is still spent: the flag goes, and the provider
    /// and goal signals with it; the plans and the balance stay.
    func testAnExpiredFlagWindowTakesTheSignalsWithIt() {
        let expired = snapshot(primaryReset: now - 3_600, secondaryPct: 100)
        let degraded = expired.degradingExpiredWindows(now: now)
        XCTAssertNil(degraded.rateLimitReached)
        XCTAssertEqual(degraded.secondaryUsedPct, 100, "the weekly is still spent")
        XCTAssertEqual(degraded.provenance.reachedSignals, [])
        XCTAssertEqual(degraded.provenance.plans, provenance.plans)
        XCTAssertEqual(degraded.provenance.balance, 12.5)
    }

    func testProvenanceSurvivesTheSplitCarryAndTheWithdrawal() throws {
        let split = WeeklySplit(
            rows: [try XCTUnwrap(WeeklySplit.Row(key: "code", displayName: nil,
                                                 percentOfLimit: 10, percentOfUsage: 50))],
            windowStartedAt: nil, asOf: nil)
        let withSplit = snapshot(primaryReset: now - 3_600, split: split)
        let degraded = withSplit.degradingExpiredWindows(now: now)
        XCTAssertNotNil(degraded.weeklySplit, "the split was carried by the second rebuild")
        XCTAssertEqual(degraded.provenance.plans, provenance.plans)

        let withdrawn = snapshot(primaryReset: now + 600).withdrawingPrimaryWindow()
        XCTAssertNil(withdrawn.rateLimitReached)
        XCTAssertEqual(withdrawn.provenance.plans, provenance.plans)
        XCTAssertEqual(withdrawn.provenance.balance, 12.5)
        XCTAssertEqual(withdrawn.provenance.reachedSignals, [], "the flag went with the window")
    }

    func testAPlanReadingWithNoFieldIsNotKept() {
        XCTAssertFalse(PlanReading(source: .claudeProfile, readAt: now).hasFields)
        XCTAssertTrue(PlanReading(source: .claudeProfile, readAt: now, max: false).hasFields)
    }
}
