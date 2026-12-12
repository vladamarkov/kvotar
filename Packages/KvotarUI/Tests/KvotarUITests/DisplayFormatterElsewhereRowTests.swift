import XCTest
import KvotarCore
@testable import KvotarUI

/// The `Elsewhere` row (docs/spec/usage-breakdown.md, "The Elsewhere row"): the retired
/// `Not seen locally` header fact's rules, now drawn only in the period of the window or month
/// the estimate measures.
final class DisplayFormatterElsewhereRowTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_789_048_800)
    private let split = WindowAttribution(offMachinePct: 6, localPct: 20, unattributedPct: 0,
                                          totalUsedPct: 26)

    private func window(width: Int? = 18_000, plan: String = "pro",
                        tool: Tool = .claude) -> QuotaSnapshot {
        QuotaSnapshot(tool: tool, primaryUsedPct: 26,
                      primaryResetsAt: now.addingTimeInterval(3600),
                      primaryWindowSeconds: width,
                      secondaryUsedPct: 14, secondaryResetsAt: now.addingTimeInterval(86_400),
                      rateLimitReached: false, extraUsage: .disabled, planType: plan)
    }

    private func row(_ period: LocalReportPeriod, _ snap: QuotaSnapshot,
                     offMachine: WindowAttribution? = nil, monthly: MonthlyAttribution? = nil,
                     stale: Bool = false, retrospective: Bool = false,
                     tool: Tool = .claude) -> LocalActivitySection.ElsewhereRow? {
        DisplayFormatter.elsewhereRow(tool: tool, period: period, snapshot: snap,
                                      offMachine: offMachine, monthlyAttribution: monthly,
                                      stale: stale, retrospective: retrospective)
    }

    func testFiveHourEstimateShowsUnderFiveHourOnly() {
        let snap = window()
        XCTAssertEqual(row(.fiveHour, snap, offMachine: split)?.value, "≈6% of limit (est.)")
        XCTAssertEqual(row(.fiveHour, snap, offMachine: split)?.live,
                       "*Estimate · of the 5-hour limit*")
        for period in [LocalReportPeriod.today, .thisWeek, .lastWeek, .thisMonth] {
            XCTAssertNil(row(period, snap, offMachine: split), "\(period)")
        }
    }

    func testWeekWideEstimateShowsUnderThisWeek() {
        let snap = window(width: QuotaSnapshot.weeklyWindowSeconds)
        XCTAssertEqual(row(.thisWeek, snap, offMachine: split)?.live,
                       "*Estimate · of the weekly limit*")
        XCTAssertNil(row(.fiveHour, snap, offMachine: split))
    }

    func testStaleOrMissingSplitIsADashWithTheWholeCard() {
        let unknownCard = "**Elsewhere.** Kvotar doesn't have a current estimate for this window."
        for r in [row(.fiveHour, window(), offMachine: split, stale: true),
                  row(.fiveHour, window(), offMachine: nil)] {
            XCTAssertEqual(r?.value, "—")
            XCTAssertEqual(r?.card, unknownCard)
            XCTAssertNil(r?.live)
        }
    }

    func testZeroOrNoUsageHidesTheRow() {
        let zero = WindowAttribution(offMachinePct: 0, localPct: 4, unattributedPct: 0, totalUsedPct: 4)
        XCTAssertNil(row(.fiveHour, window(), offMachine: zero))
    }

    func testTinyShareIsBoundedNotRoundedAway() {
        let tiny = WindowAttribution(offMachinePct: 0.3, localPct: 4, unattributedPct: 0,
                                     totalUsedPct: 4.3)
        XCTAssertEqual(row(.fiveHour, window(), offMachine: tiny)?.value, "<1% of limit (est.)")
    }

    func testRetrospectiveWindowHasNoRow() {
        XCTAssertNil(row(.fiveHour, window(), offMachine: split, retrospective: true))
    }

    func testLowAllowanceShapeHasNoRow() {
        let go = QuotaSnapshot(tool: .codex, primaryUsedPct: 40,
                               primaryResetsAt: now.addingTimeInterval(20 * 86_400),
                               primaryWindowSeconds: 30 * 86_400, secondaryUsedPct: nil,
                               secondaryResetsAt: nil, rateLimitReached: false,
                               extraUsage: .disabled, source: .appServerRPC, email: nil,
                               planType: "go")
        for period in LocalReportPeriod.allCases {
            XCTAssertNil(row(period, go, offMachine: split, tool: .codex), "\(period)")
        }
    }

    private func monthlySnap(unit: QuotaUnit, window: Bool = false) -> QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: window ? 26 : nil,
                      primaryResetsAt: window ? now.addingTimeInterval(3600) : nil,
                      primaryWindowSeconds: window ? 18_000 : nil,
                      secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: false,
                      extraUsage: .disabled,
                      monthlyLimit: MonthlyLimit(limitAmount: 40_000, usedAmount: 9_000,
                                                 remainingPercent: 78,
                                                 resetsAt: now.addingTimeInterval(10 * 86_400),
                                                 unit: unit),
                      planType: "enterprise")
    }

    func testMonthlyAmountInDollarsAndCredits() {
        // Amounts in the unit's minor units, like the meter.
        let money = MonthlyAttribution(localAmount: 7_760, offMachineAmount: 1_240,
                                       unattributedAmount: 0, usedAmount: 9_000)
        let dollars = row(.thisMonth, monthlySnap(unit: .money(currency: "USD", exponent: 2)),
                          monthly: money, tool: .codex)
        XCTAssertEqual(dollars?.value, "≈$12.40 (est.)")
        XCTAssertEqual(dollars?.explanation, .monthlyOffMachine)
        let credits = row(.thisMonth, monthlySnap(unit: .credits),
                          monthly: MonthlyAttribution(localAmount: 80, offMachineAmount: 10,
                                                      unattributedAmount: 0, usedAmount: 90),
                          tool: .codex)
        XCTAssertEqual(credits?.value, "≈10 credits (est.)")
        XCTAssertEqual(DisplayFormatter.elsewhereAmount(1, unit: .credits), "1 credit")
        let unknown = row(.thisMonth, monthlySnap(unit: .credits), monthly: nil, tool: .codex)
        XCTAssertEqual(unknown?.value, "—")
        XCTAssertEqual(unknown?.card, ExplanationRegistry.card(.monthlyOffMachine, tool: .codex))
    }

    /// A monthly limit beside a five-hour window: each estimate in its own period, never both
    /// in one.
    func testMixedMonthlyAndWindowKeepsEachInItsPeriod() {
        let snap = monthlySnap(unit: .credits, window: true)
        let month = MonthlyAttribution(localAmount: 80, offMachineAmount: 10,
                                       unattributedAmount: 0, usedAmount: 90)
        XCTAssertEqual(row(.fiveHour, snap, offMachine: split, monthly: month, tool: .codex)?
            .explanation, .offMachine)
        XCTAssertEqual(row(.thisMonth, snap, offMachine: split, monthly: month, tool: .codex)?
            .explanation, .monthlyOffMachine)
        XCTAssertNil(row(.today, snap, offMachine: split, monthly: month, tool: .codex))
    }

    /// The row stands even when the period recorded no project here.
    func testEstimateShowsOverAnEmptyProjectList() {
        let empty = DailyLocalReport(tool: .claude, dayStart: now.addingTimeInterval(-3600),
                                     readUntil: now, totalTokens: 0, sessionCount: 0,
                                     cacheHitRatio: nil, projects: [], lastEventAt: nil, value: 0)
        let s = DisplayFormatter.localActivitySection(
            tool: .claude, report: .available(empty), attribution: nil, snapshot: window(),
            period: .fiveHour, periodReports: [.fiveHour: .held(.read(.available(empty)), .fiveHour, for: window(),
                                              now: now)],
            offMachine: split, now: now)
        XCTAssertTrue(s.projects.isEmpty)
        XCTAssertEqual(s.elsewhere?.value, "≈6% of limit (est.)")
    }
}
