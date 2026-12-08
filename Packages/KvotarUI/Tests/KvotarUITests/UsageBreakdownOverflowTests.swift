import XCTest
import KvotarCore
@testable import KvotarUI

/// What a click on `N more projects` does (docs/spec/usage-breakdown.md, "By project"): on
/// `Today` it opens that day's History; on any other period it opens the list in place, and the
/// expansion closes once the period changes.
@MainActor
final class UsageBreakdownOverflowTests: XCTestCase {

    private func section(_ period: LocalReportPeriod,
                         overflow: LocalActivitySection.Overflow?) -> LocalActivitySection {
        LocalActivitySection(period: period, availability: .available, statusCopy: nil,
                             summary: nil, recentRate: "—", cacheHit: "—", projects: [],
                             moreCount: 2, overflow: overflow, valueRows: [], valueNote: "",
                             lastEventAt: nil, readAt: nil)
    }

    private let hidden = [LocalActivitySection.ProjectRow(name: "p6", fullName: "/u/p6",
                                                          tokens: "1k", isMostRecent: false,
                                                          models: [])]

    func testTodayOpensHistoryAndNothingInPlace() {
        let today = section(.today, overflow: .opensHistory(label: "2 more projects"))
        var opened = 0, expanded = 0
        LocalActivitySectionView.overflowTapped(section: today, expand: { expanded += 1 },
                                                openHistory: { opened += 1 })
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(expanded, 0)
        XCTAssertTrue(today.visibleRows(projectsExpanded: true).contains(.overflow("2 more projects")),
                      "Today never opens in place")
    }

    func testAnotherPeriodOpensInPlaceAndOpensNothing() {
        let week = section(.thisWeek, overflow: .expands(label: "1 more project", hidden: hidden))
        var opened = 0, expanded = 0
        LocalActivitySectionView.overflowTapped(section: week, expand: { expanded += 1 },
                                                openHistory: { opened += 1 })
        XCTAssertEqual(opened, 0)
        XCTAssertEqual(expanded, 1)
        let open = week.visibleRows(projectsExpanded: true)
        XCTAssertTrue(open.contains(.project(hidden[0])))
        XCTAssertFalse(open.contains(.overflow("1 more project")), "the link goes once open")
        XCTAssertTrue(week.visibleRows(projectsExpanded: false).contains(.overflow("1 more project")))
    }

    // MARK: Through the view model, whose state decides the rows drawn

    private let now = Date(timeIntervalSince1970: 1_789_048_800)

    private func weekWithSevenProjects() -> DailyLocalReport {
        let projects = (1...7).map { n in
            DailyLocalReport.Project(name: "/u/p\(n)", tokens: 1_000 * (8 - n), models: [],
                                     latestEventAt: now.addingTimeInterval(-Double(n) * 600),
                                     value: 0)
        }
        return DailyLocalReport(tool: .claude, dayStart: now.addingTimeInterval(-2 * 86_400),
                                readUntil: now, totalTokens: projects.reduce(0) { $0 + $1.tokens },
                                sessionCount: 7, cacheHitRatio: nil, projects: projects,
                                lastEventAt: now.addingTimeInterval(-600), value: 0)
    }

    /// Expanded on `This week`, a visit to `Today`, then back: the rows drawn are the five
    /// projects and the link again, not the hidden ones.
    func testAReturnToThePeriodFindsTheListClosed() throws {
        let reading = QuotaSnapshot(tool: .claude, primaryUsedPct: 38,
                                    primaryResetsAt: now.addingTimeInterval(2 * 3600),
                                    primaryWindowSeconds: 18_000, secondaryUsedPct: 14,
                                    secondaryResetsAt: now.addingTimeInterval(3 * 86_400),
                                    rateLimitReached: false, extraUsage: .disabled,
                                    planType: "pro")
        let vm = AppViewModel()
        vm.apply(tool: .claude, snapshot: reading,
                 forecast: Forecast(tool: .claude, tier: .fullRunway, runwayMinutes: nil,
                                    burnRatePerMin: nil, isEstimate: false, pollCount: 3),
                 state: .healthy, now: now)
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        vm.deliverPeriodReport(tool: .claude, period: .thisWeek,
                               .held(.read(.available(weekWithSevenProjects())), .thisWeek,
                                     for: reading, now: now), now: now)
        func rows() throws -> [LocalActivitySection.VisibleRow] {
            try XCTUnwrap(vm.claudeState.localActivity)
                .visibleRows(projectsExpanded: vm.projectsExpanded(.claude))
        }
        func names(_ rows: [LocalActivitySection.VisibleRow]) -> [String] {
            rows.compactMap { if case .project(let p) = $0 { return p.name } else { return nil } }
        }
        XCTAssertEqual(names(try rows()), ["p1", "p2", "p3", "p4", "p5"])
        vm.expandProjects(tool: .claude)
        XCTAssertEqual(names(try rows()), ["p1", "p2", "p3", "p4", "p5", "p6", "p7"])

        vm.selectPeriod(.today, tool: .claude, now: now)
        vm.selectPeriod(.thisWeek, tool: .claude, now: now)
        XCTAssertFalse(vm.projectsExpanded(.claude))
        XCTAssertEqual(names(try rows()), ["p1", "p2", "p3", "p4", "p5"])
        XCTAssertTrue(try rows().contains(.overflow("2 more projects")))
    }
}
