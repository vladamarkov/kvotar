import XCTest
@testable import KvotarCore

/// Ruling 28 b: every caution as built holds a change back. Rule 11 already needs every limit
/// watched, so the downgrade test's own coverage outcomes (a limit not read, or not watched
/// through all eight weeks) are supplied here to the decision itself.
final class RecommendationCoverageTests: PlanCheckRuleTestCase {

    func testADowngradeTheCoverageCanNotCheckIsKeepForNow() async throws {
        try await history(.claude, from: 0, to: 59.5 * day, plan: "max", five: { _ in 12 }, weekly: { _ in 14 })
        let found = try await check(tool: .claude, asOf: 59.5 * day)
        guard case .roomToSpare(.toSpare) = found.conclusion else { return XCTFail("\(found.conclusion)") }
        let passes = PlanCheckResult.DowngradeFit.enoughRoom(weekly: 5, fiveHour: 5, estimated: false)
        XCTAssertEqual(Recommending(result: found, table: table, identified: true, fit: passes).decide().heading, .downgrade)
        for (fit, read) in [(PlanCheckResult.DowngradeFit.notRead(.accountFiveHour), false),
                            (.notWatched(.accountWeekly), true)] {
            let rec = Recommending(result: found, table: table, identified: true, fit: fit).decide()
            XCTAssertEqual(rec.heading, .keepForNow)
            if case .notRead(let limit) = fit { XCTAssertEqual(rec.note, .caution(.coverage(limit, read: read))) }
            if case .notWatched(let limit) = fit { XCTAssertEqual(rec.note, .caution(.coverage(limit, read: read))) }
        }
        // Not identified, the same.
        let anon = Recommending(result: found, table: table, identified: false, fit: passes).decide()
        XCTAssertEqual(anon.heading, .keepForNow)
        XCTAssertEqual(anon.note, .caution(.notIdentified))
    }
}
