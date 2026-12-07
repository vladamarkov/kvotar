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
        var expanded: LocalReportPeriod?
        var opened = 0
        LocalActivitySectionView.overflowTapped(section: today, expandedPeriod: &expanded) {
            opened += 1
        }
        XCTAssertEqual(opened, 1)
        XCTAssertNil(expanded)
        XCTAssertFalse(LocalActivitySectionView.isExpanded(expanded, section: today))
    }

    func testALongPeriodExpandsInPlaceAndOpensNothing() {
        let week = section(.thisWeek, overflow: .expands(label: "1 more project", hidden: hidden))
        var expanded: LocalReportPeriod?
        var opened = 0
        LocalActivitySectionView.overflowTapped(section: week, expandedPeriod: &expanded) {
            opened += 1
        }
        XCTAssertEqual(opened, 0)
        XCTAssertTrue(LocalActivitySectionView.isExpanded(expanded, section: week))
        let lastWeek = section(.lastWeek,
                               overflow: .expands(label: "1 more project", hidden: hidden))
        XCTAssertFalse(LocalActivitySectionView.isExpanded(expanded, section: lastWeek),
                       "the expansion closes when the period changes")
    }

    /// Expanded on `This week`, a visit to `Today`, then back: the list is closed again.
    func testAReturnToThePeriodFindsTheListClosed() {
        let week = section(.thisWeek, overflow: .expands(label: "1 more project", hidden: hidden))
        var expanded: LocalReportPeriod?
        LocalActivitySectionView.overflowTapped(section: week, expandedPeriod: &expanded) {}
        XCTAssertTrue(LocalActivitySectionView.isExpanded(expanded, section: week))
        expanded = LocalActivitySectionView.expansionAfterPeriodChange(expanded)   // to Today
        expanded = LocalActivitySectionView.expansionAfterPeriodChange(expanded)   // back
        XCTAssertFalse(LocalActivitySectionView.isExpanded(expanded, section: week))
    }
}
