import XCTest
@testable import KvotarCore

/// A reading's weekly window and its split (docs/spec/usage-breakdown.md): which slot is weekly,
/// and the split riding through the two rebuilds of a reading only while its window survives.
/// Every figure and date here is invented.
final class QuotaSnapshotWeeklySplitTests: XCTestCase {

    private let resetA = Date(timeIntervalSince1970: 1_794_301_200)  // 10 Nov 2026, 09:00 UTC
    private let now = Date(timeIntervalSince1970: 1_794_052_800)     // 7 Nov 2026, 12:00 UTC

    private var split: WeeklySplit {
        WeeklySplit(rows: [WeeklySplit.Row(key: "claude_code", displayName: "Claude Code",
                                           percentOfLimit: 31, percentOfUsage: 74)!],
                    windowStartedAt: nil, asOf: nil)
    }

    private func reading(fiveHourReset: Date?, weeklyReset: Date) -> QuotaSnapshot {
        QuotaSnapshot(tool: .claude, primaryUsedPct: 0, primaryResetsAt: fiveHourReset,
                      primaryWindowSeconds: 18_000, secondaryUsedPct: 30,
                      secondaryResetsAt: weeklyReset, rateLimitReached: false,
                      weeklySplit: split)
    }

    func testSplitSurvivesAWithdrawnFiveHourWindow() {
        let withdrawn = reading(fiveHourReset: nil, weeklyReset: resetA).withdrawingPrimaryWindow()
        XCTAssertNil(withdrawn.primaryUsedPct)
        XCTAssertEqual(withdrawn.weeklySplit, split)
    }

    func testSplitSurvivesAnExpiredFiveHourWindow() {
        let degraded = reading(fiveHourReset: now.addingTimeInterval(-7_200), weeklyReset: resetA)
            .degradingExpiredWindows(now: now)
        XCTAssertNil(degraded.primaryResetsAt)
        XCTAssertEqual(degraded.weeklySplit, split)
    }

    func testSplitIsDroppedWithAnExpiredWeek() {
        let later = resetA.addingTimeInterval(7_200)
        let degraded = reading(fiveHourReset: later.addingTimeInterval(3_600), weeklyReset: resetA)
            .degradingExpiredWindows(now: later)
        XCTAssertNil(degraded.secondaryResetsAt)
        XCTAssertNil(degraded.weeklySplit)
    }

    func testWeeklyWindowSlotFollowsTheReportedWidth() {
        let claude = reading(fiveHourReset: nil, weeklyReset: resetA)
        XCTAssertEqual(claude.weeklyWindow?.slot, .secondary, "a secondary with no width is a week")
        let codexWeekPrimary = QuotaSnapshot(
            tool: .codex, primaryUsedPct: 20, primaryResetsAt: resetA,
            primaryWindowSeconds: 604_800, secondaryUsedPct: nil, secondaryResetsAt: nil,
            rateLimitReached: false)
        XCTAssertEqual(codexWeekPrimary.weeklyWindow?.slot, .primary)
        let monthly = QuotaSnapshot(
            tool: .codex, primaryUsedPct: 20, primaryResetsAt: resetA,
            primaryWindowSeconds: 2_592_000, secondaryUsedPct: nil, secondaryResetsAt: nil,
            rateLimitReached: false)
        XCTAssertNil(monthly.weeklyWindow, "a 30-day primary is not weekly")
        let unstarted = QuotaSnapshot(
            tool: .claude, primaryUsedPct: nil, primaryResetsAt: nil, primaryWindowSeconds: 18_000,
            secondaryUsedPct: 0, secondaryResetsAt: nil, rateLimitReached: nil)
        XCTAssertNil(unstarted.weeklyWindow, "a weekly with no reset is not returned")
    }

    func testARowWithNeitherKeyNorNameIsNoRow() {
        XCTAssertNil(WeeklySplit.Row(key: nil, displayName: nil, percentOfLimit: 1,
                                     percentOfUsage: 2))
        XCTAssertNil(WeeklySplit.Row(key: "", displayName: "", percentOfLimit: 1,
                                     percentOfUsage: 2))
        XCTAssertNotNil(WeeklySplit.Row(key: nil, displayName: "Chats", percentOfLimit: nil,
                                        percentOfUsage: nil))
    }
}
