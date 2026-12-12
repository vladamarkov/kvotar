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
    /// A not-started Codex weekly (0 %, a week wide, the placeholder reset dropped) still offers
    /// both weekly steps; a real seven-day primary still counts beside it.
    func testANotStartedWeeklySecondaryStillOffersTheWeeks() {
        let s = snap(secondary: 0, secondaryReset: nil, secondaryWidth: week)
        XCTAssertTrue(s.secondaryWindowIsUnanchored)
        XCTAssertEqual(UsageBreakdownPeriods.steps(snapshot: s),
                       [.fiveHour, .today, .thisWeek, .lastWeek])
        let weekly = snap(primary: 20, primaryReset: 3 * 86_400, primaryWidth: week,
                          secondary: 0, secondaryReset: nil, secondaryWidth: week)
        XCTAssertEqual(UsageBreakdownPeriods.steps(snapshot: weekly),
                       [.today, .thisWeek, .lastWeek])
        XCTAssertEqual(weekly.weeklyWindow?.slot, .primary, "the real seven-day primary counts")
    }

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

    /// Through the real Claude header: the five-hour object is absent (no value, no reset, the
    /// adapter's 18,000-second width still there) and the empty primary still leads. The section
    /// opens `Today`, never the weekly the header did not choose, and offers no `5-hour`.
    func testAnAbsentFiveHourWithTheEmptyPrimaryLeadingOpensTodayThroughTheHeader() {
        let s = snap(primary: nil, primaryReset: nil)
        let claude = DisplayFormatter.claude(state: .healthy, snapshot: s, forecast: nil, now: now)
        XCTAssertEqual(claude.header?.limit?.id, .primaryWindow, "the empty primary leads")
        XCTAssertNil(claude.header?.limit?.usedPercent)
        XCTAssertEqual(claude.localActivity?.steps.map(\.period), [.today, .thisWeek, .lastWeek])
        XCTAssertEqual(claude.localActivity?.period, .today)
    }

    /// Through the real Codex header: a primary window reported 30 days wide is named by its own
    /// width and opens `Today`; no window step is offered for it.
    func testAReportedWindowOfAnotherWidthOpensTodayThroughTheHeader() {
        let month = QuotaSnapshot(tool: .codex, primaryUsedPct: 22,
                                  primaryResetsAt: now.addingTimeInterval(12 * 86_400),
                                  primaryWindowSeconds: 30 * 86_400, secondaryUsedPct: nil,
                                  secondaryResetsAt: nil, rateLimitReached: false,
                                  source: .appServerRPC, planType: "go")
        let cx = DisplayFormatter.codex(state: .healthy, snapshot: month, forecast: nil, now: now)
        XCTAssertEqual(cx.header?.limit?.id, .primaryWindow)
        XCTAssertEqual(cx.header?.limit?.usedPercent, 22)
        XCTAssertNotEqual(cx.header?.limitCaption, "5-hour quota left")
        XCTAssertEqual(cx.localActivity?.steps.map(\.period), [.today])
        XCTAssertEqual(cx.localActivity?.period, .today)
    }

    /// The other opening rules, through the real headers too: a five-hour window with a value
    /// opens `5-hour`; a spent weekly that leads opens `This week`; a monthly limit that leads
    /// opens `This month`.
    func testTheOtherOpeningsThroughTheHeader() {
        let fiveHour = DisplayFormatter.claude(state: .healthy, snapshot: snap(), forecast: nil,
                                               now: now)
        XCTAssertEqual(fiveHour.header?.limit?.id, .primaryWindow)
        XCTAssertEqual(fiveHour.localActivity?.period, .fiveHour)

        let spent = DisplayFormatter.claude(state: .overQuota,
                                            snapshot: snap(primary: 20, secondary: 100),
                                            forecast: nil, now: now)
        XCTAssertEqual(spent.header?.limit?.id, .secondaryWindow, "the weekly that stopped you")
        XCTAssertEqual(spent.localActivity?.period, .thisWeek)

        let monthlyOnly = QuotaSnapshot(tool: .codex, primaryUsedPct: nil, primaryResetsAt: nil,
                                        secondaryUsedPct: nil, secondaryResetsAt: nil,
                                        rateLimitReached: nil, monthlyLimit: monthly,
                                        source: .appServerRPC, planType: "enterprise")
        let cx = DisplayFormatter.codex(state: .nullWindow, snapshot: monthlyOnly, forecast: nil,
                                        now: now)
        XCTAssertEqual(cx.header?.limit?.id, .monthly)
        XCTAssertEqual(cx.localActivity?.period, .thisMonth)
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

    // MARK: Through the real header

    /// A Team seat's spend cap is the organisation's usage credits, not a monthly limit: no
    /// `This month` step on any Team frame, and the section opens on the header's own period.
    func testTeamSpendCapFramesOfferNoThisMonth() {
        for f in LongLimitFixture.teamCredits {
            let section = f.claude.localActivity
            XCTAssertFalse(section?.steps.contains { $0.period == .thisMonth } ?? true, f.name)
            let expected: LocalReportPeriod = f.header?.limit?.id == .secondaryWindow
                ? .thisWeek : .fiveHour
            XCTAssertEqual(section?.period, expected, f.name)
        }
    }

    /// A Codex account whose only window is weekly: the weekly is the primary, and the section
    /// opens on `This week` from the header's real selection.
    func testWeeklyOnlyCodexOpensThisWeek() {
        let weeklyOnly = QuotaSnapshot(tool: .codex, primaryUsedPct: 4,
                                       primaryResetsAt: now.addingTimeInterval(6 * 86_400),
                                       primaryWindowSeconds: week, secondaryUsedPct: nil,
                                       secondaryResetsAt: nil, rateLimitReached: false,
                                       source: .appServerRPC, planType: "plus")
        let cx = DisplayFormatter.codex(state: .healthy, snapshot: weeklyOnly, forecast: nil,
                                        now: now)
        XCTAssertEqual(cx.header?.limit?.id, .primaryWindow)
        XCTAssertEqual(cx.localActivity?.steps.map(\.period), [.today, .thisWeek, .lastWeek])
        XCTAssertEqual(cx.localActivity?.period, .thisWeek)
    }

    /// A Codex primary with no reported width is `Window` in the header: no `5-hour` step, and
    /// no estimate presented as a share of the five-hour limit.
    func testAWidthlessCodexPrimaryHasNoFiveHourStep() {
        let widthless = QuotaSnapshot(tool: .codex, primaryUsedPct: 40,
                                      primaryResetsAt: now.addingTimeInterval(3600),
                                      secondaryUsedPct: nil, secondaryResetsAt: nil,
                                      rateLimitReached: false, source: .appServerRPC,
                                      planType: "plus")
        let split = WindowAttribution(offMachinePct: 6, localPct: 20, unattributedPct: 0,
                                      totalUsedPct: 26)
        let cx = DisplayFormatter.codex(state: .healthy, snapshot: widthless, forecast: nil,
                                        offMachine: split, now: now)
        XCTAssertEqual(cx.header?.limitCaption, "Window quota left")
        XCTAssertEqual(cx.localActivity?.steps.map(\.period), [.today])
        XCTAssertEqual(cx.localActivity?.period, .today)
        XCTAssertNil(cx.localActivity?.elsewhere)
        XCTAssertEqual(cx.localActivity?.visibleRows(projectsExpanded: false).prefix(2),
                       [.title, .periodSwitch], "the single step is still drawn")
        let picked = DisplayFormatter.codex(state: .healthy, snapshot: widthless, forecast: nil,
                                            offMachine: split, period: .fiveHour, now: now)
        XCTAssertEqual(picked.localActivity?.period, .today)
    }
}
