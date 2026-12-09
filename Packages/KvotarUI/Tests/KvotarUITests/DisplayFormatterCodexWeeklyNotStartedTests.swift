import XCTest
import KvotarCore
@testable import KvotarUI

/// A not-started Codex weekly — the adapter dropped its placeholder reset and kept the 0 % and
/// the width — reads as a not-started five-hour does: inline `not started`, no date, no pace
/// suffix, and no reset card that would call a missing date exact. The live primary beside it
/// keeps its own reset and verdict.
final class DisplayFormatterCodexWeeklyNotStartedTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var primaryReset: Date { now.addingTimeInterval(2 * 3_600) }

    private func snapshot(secondaryReset: Date? = nil, secondaryWidth: Int? = 604_800,
                          primaryUsed: Double = 30) -> QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: primaryUsed, primaryResetsAt: primaryReset,
                      primaryWindowSeconds: 18_000,
                      secondaryUsedPct: 0, secondaryResetsAt: secondaryReset,
                      secondaryWindowSeconds: secondaryWidth,
                      rateLimitReached: false, source: .appServerRPC,
                      email: "user@example.com", planType: "plus")
    }

    private func forecast() -> Forecast {
        Forecast(tool: .codex, tier: .fullRunway, runwayMinutes: nil, burnRatePerMin: 0.1,
                 isEstimate: false, pollCount: 5)
    }

    private func weeklyRow(_ s: QuotaSnapshot) -> OtherLimitRow? {
        DisplayFormatter.codex(state: .healthy, snapshot: s, forecast: forecast(), now: now)
            .otherLimits?.rows.first { $0.id == .secondaryWindow }
    }

    func testTheNotStartedWeeklyRowSaysNotStartedWithNoDateOrPace() throws {
        let s = snapshot()
        XCTAssertTrue(s.secondaryWindowIsUnanchored)
        let row = try XCTUnwrap(weeklyRow(s))
        XCTAssertEqual(row.value, "100% left", "no pace suffix on a week with no calendar")
        XCTAssertEqual(row.reset, "not started")
        XCTAssertNil(row.resetAccessibilityText)
        XCTAssertNil(row.resetExplanation,
                     "the weekly reset card says the date is exact; this row has no date")
    }

    func testTheLivePrimaryKeepsItsOwnResetAndVerdict() throws {
        let c = DisplayFormatter.codex(state: .healthy, snapshot: snapshot(), forecast: forecast(),
                                       now: now)
        let selection = DisplayFormatter.selectLimit(
            tool: .codex, state: .healthy, snapshot: snapshot(), forecast: forecast(), now: now)
        XCTAssertEqual(selection.hero?.id, .primaryWindow)
        XCTAssertEqual(selection.hero?.resetsAt, primaryReset)
        XCTAssertNotEqual(selection.hero?.availability, .unanchored)
        XCTAssertNotNil(c.header?.verdict, "the five-hour verdict still speaks")
        let weekly = selection.others.first { $0.id == .secondaryWindow }
        XCTAssertEqual(weekly?.status, .notStarted)
        XCTAssertEqual(weekly?.availability, .unanchored)
    }

    /// A started weekly keeps its date and its reset card — the rule is the shape, not the 0 %.
    func testAStartedWeeklyAtZeroKeepsItsDateAndCard() throws {
        let row = try XCTUnwrap(weeklyRow(snapshot(secondaryReset: now.addingTimeInterval(
            7 * 86_400 - 20))))
        XCTAssertTrue(row.reset?.hasPrefix("resets ") == true)
        XCTAssertEqual(row.resetExplanation, .weeklyReset)
    }

    /// Restore before the first poll (accepted gap): no stored width, so the restored weekly
    /// reads `reset unknown` rather than `not started` until the first successful poll.
    func testARestoredWeeklyWithoutItsWidthReadsResetUnknown() throws {
        let row = try XCTUnwrap(weeklyRow(snapshot(secondaryWidth: nil)))
        XCTAssertEqual(row.reset, "reset unknown")
    }

    /// The labelled reset row (the shared quota rows) says why it has no date, as the primary's
    /// does, and opens no reset card.
    func testTheLabelledWeeklyResetRowSaysNoWindowOpen() throws {
        let rows = DisplayFormatter.quotaRows(state: .healthy, snapshot: snapshot(), now: now)
        let reset = try XCTUnwrap(rows.first { $0.label == "Weekly resets" })
        XCTAssertEqual(reset.value, "— (no window open)")
        XCTAssertNil(reset.explanation)
    }
}
