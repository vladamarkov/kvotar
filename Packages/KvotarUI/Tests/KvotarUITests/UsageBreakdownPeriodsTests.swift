import XCTest
import KvotarCore
@testable import KvotarUI

/// Which steps the Usage breakdown switch offers and which one it opens on, for every account
/// shape (docs/spec/usage-breakdown.md, "The section").
final class UsageBreakdownPeriodsTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_789_048_800)
    private let week = QuotaSnapshot.weeklyWindowSeconds

    private func snap(primary: Double? = 38, primaryReset: TimeInterval? = 3600,
                      primaryWidth: Int? = 18_000,
                      secondary: Double? = 14, secondaryReset: TimeInterval? = 86_400,
                      secondaryWidth: Int? = nil,
                      monthly: MonthlyLimit? = nil) -> QuotaSnapshot {
        QuotaSnapshot(tool: .claude, primaryUsedPct: primary,
                      primaryResetsAt: primaryReset.map { now.addingTimeInterval($0) },
                      primaryWindowSeconds: primaryWidth,
                      secondaryUsedPct: secondary,
                      secondaryResetsAt: secondaryReset.map { now.addingTimeInterval($0) },
                      secondaryWindowSeconds: secondaryWidth,
                      rateLimitReached: false, extraUsage: .disabled,
                      monthlyLimit: monthly, planType: "pro")
    }

    private var monthly: MonthlyLimit {
        MonthlyLimit(limitAmount: 120, usedAmount: 40, remainingPercent: 67,
                     resetsAt: now.addingTimeInterval(10 * 86_400),
                     unit: .money(currency: "USD", exponent: 2))
    }

    private func hero(_ id: AccountLimitID, used: Double? = 38) -> AccountLimitSelection {
        AccountLimitSelection(hero: Stub.candidate(id, used: used), heroReason: .primaryDefault,
                              others: [])
    }

    func testFiveHourAndWeeklyOpenOnFiveHour() {
        let s = snap()
        XCTAssertEqual(UsageBreakdownPeriods.steps(snapshot: s), [.fiveHour, .today, .thisWeek, .lastWeek])
        XCTAssertEqual(UsageBreakdownPeriods.openingStep(selection: hero(.primaryWindow), snapshot: s),
                       .fiveHour)
    }

    func testABlockingWeeklyOpensThisWeek() {
        XCTAssertEqual(UsageBreakdownPeriods.openingStep(selection: hero(.secondaryWindow),
                                                         snapshot: snap(secondary: 100)), .thisWeek)
    }

    /// A five-hour object absent: the width alone is no window, so no `5-hour` step.
    func testAnAbsentFiveHourOffersNoFiveHourStep() {
        let s = snap(primary: nil, primaryReset: nil)
        XCTAssertEqual(UsageBreakdownPeriods.steps(snapshot: s), [.today, .thisWeek, .lastWeek])
        XCTAssertEqual(UsageBreakdownPeriods.openingStep(selection: hero(.primaryWindow, used: nil),
                                                         snapshot: s), .today)
    }

    /// An unstarted five-hour window (zero, no reset) is still offered.
    func testAnUnstartedFiveHourIsOffered() {
        let s = snap(primary: 0, primaryReset: nil)
        XCTAssertTrue(UsageBreakdownPeriods.steps(snapshot: s).contains(.fiveHour))
    }

    /// A week-wide primary opens `This week`; a reset-less one beside a started weekly secondary
    /// is still a weekly window.
    func testWeekWidePrimaryOpensThisWeek() {
        let s = snap(primaryWidth: week, secondary: nil, secondaryReset: nil)
        XCTAssertEqual(UsageBreakdownPeriods.steps(snapshot: s), [.today, .thisWeek, .lastWeek])
        XCTAssertEqual(UsageBreakdownPeriods.openingStep(selection: hero(.primaryWindow), snapshot: s),
                       .thisWeek)
        let resetless = snap(primary: 0, primaryReset: nil, primaryWidth: week,
                             secondary: 10, secondaryReset: 86_400, secondaryWidth: week)
        XCTAssertTrue(UsageBreakdownPeriods.hasWeeklyWindow(resetless))
    }

    func testMonthlyHeroOpensThisMonth() {
        let s = snap(primary: nil, primaryReset: nil, primaryWidth: nil, secondary: nil,
                     secondaryReset: nil, monthly: monthly)
        XCTAssertEqual(UsageBreakdownPeriods.steps(snapshot: s), [.today, .thisMonth])
        XCTAssertEqual(UsageBreakdownPeriods.openingStep(selection: hero(.monthly), snapshot: s),
                       .thisMonth)
    }

    /// A window of another width (a month-long `go` window) opens `Today` and offers no window
    /// step of its own.
    func testAnotherWidthOpensToday() {
        let s = snap(primaryWidth: 30 * 86_400, secondary: nil, secondaryReset: nil)
        XCTAssertEqual(UsageBreakdownPeriods.steps(snapshot: s), [.today])
        XCTAssertEqual(UsageBreakdownPeriods.openingStep(selection: hero(.primaryWindow), snapshot: s),
                       .today)
    }

    func testNoReadingOffersTodayOnly() {
        XCTAssertEqual(UsageBreakdownPeriods.steps(snapshot: nil), [.today])
        XCTAssertEqual(UsageBreakdownPeriods.openingStep(selection: .empty, snapshot: nil), .today)
    }

    func testAPickIsKeptWhileOfferedAndGivesWayOtherwise() {
        let s = snap()
        XCTAssertEqual(UsageBreakdownPeriods.selectedStep(picked: .lastWeek,
                                                          selection: hero(.primaryWindow),
                                                          snapshot: s), .lastWeek)
        XCTAssertEqual(UsageBreakdownPeriods.selectedStep(picked: .thisMonth,
                                                          selection: hero(.primaryWindow),
                                                          snapshot: s), .fiveHour)
    }
}
