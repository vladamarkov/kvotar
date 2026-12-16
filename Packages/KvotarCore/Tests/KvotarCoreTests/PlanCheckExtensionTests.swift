import XCTest
@testable import KvotarCore

/// A run extended, not started, still changes what the plan check concludes: the writer says it
/// wrote (so the window reads again), and the next read sees the extension. Each case is one more
/// reading, two minutes on in the same hour, through the real writer.
final class PlanCheckExtensionTests: PlanCheckRuleTestCase {

    private func runCount(_ tool: Tool) async throws -> Int {
        try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM reading_runs WHERE tool = ?",
                                 arguments: [tool.rawValue]) ?? 0
            }
        }
    }

    /// Writes one reading straight through `writePoll` and returns whether a run was written.
    private func extend(_ snapshot: QuotaSnapshot, at offset: TimeInterval) async throws -> Bool {
        try await flush()
        held = nil
        return try await store.writePoll(snapshot: snapshot, now: base + offset).runWritten
    }

    private func comparison(_ result: PlanCheckResult) throws -> PlanCheckResult.Comparison {
        guard case .compare(let comparison) = result.action else {
            XCTFail("no comparison: \(result.action)")
            throw XCTSkip()
        }
        return comparison
    }

    func testAnExtensionChangesTheResult() async throws {
        // A week passing 25 %: eight quiet weeks are room to spare until the last reading.
        try await history(to: end)
        var found = try await check()
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
        var runs = try await runCount(.codex)
        let latest = end - end.truncatingRemainder(dividingBy: 4 * hour)
        var wrote = try await extend(codex(five: L(5, latest + 5 * hour), weekly: L(26, weeklyReset(latest)),
                                           at: latest + 2 * minute), at: latest + 2 * minute)
        XCTAssertTrue(wrote)
        var after = try await runCount(.codex)
        XCTAssertEqual(after, runs, "extended, not started")
        found = try await check(asOf: latest + 3 * minute)
        XCTAssertNotEqual(found.conclusion, .roomToSpare(.toSpare), "a week at 26 % is no room to spare")

        // Monthly use from 262 to 298 credits of 1,000.
        let business = AccountKey(rawValue: "codex:synthetic-monthly")
        let reset = base + 70 * day
        func monthly(_ used: Double) -> MonthlyLimit {
            MonthlyLimit(limitAmount: 1_000, usedAmount: used, remainingPercent: Int(100 - used / 10),
                         resetsAt: reset)
        }
        try await write(codex(five: L(5, end + 5 * hour), weekly: L(10, weeklyReset(end)), plan: "business",
                              account: business, monthly: monthly(262), at: end), at: end)
        found = try await check(business, asOf: end + minute)
        XCTAssertEqual(found.evidence.monthlyMeter?.used, 262)
        runs = try await runCount(.codex)
        wrote = try await extend(codex(five: L(5, end + 5 * hour), weekly: L(10, weeklyReset(end)), plan: "business",
                                       account: business, monthly: monthly(298), at: end + 2 * minute),
                                 at: end + 2 * minute)
        XCTAssertTrue(wrote)
        after = try await runCount(.codex)
        XCTAssertEqual(after, runs)
        found = try await check(business, asOf: end + 3 * minute)
        XCTAssertEqual(found.evidence.monthlyMeter?.used, 298)
    }

    /// Credit spend from $79 to $81, across the $80 difference to the larger plan, in one run.
    func testAnExtendedSpendCrossesThePriceDifference() async throws {
        func extra(_ used: Decimal) -> ExtraUsage {
            ExtraUsage(isEnabled: true, monthlyLimit: 20_000, usedCredits: used, currency: "USD",
                       usedCreditsIsCached: false, managedByOrganization: false, currencyExponent: 2)
        }
        try await history(.claude, to: end, plan: "pro", extra: extra(79))
        for d in [deadline(week: 0), deadline(week: 1)] {
            var t = d - 30 * minute
            while t < d {
                try await write(claude(five: L(5, t + 5 * hour), weekly: L(100, d), credential: "pro",
                                       extra: extra(79), at: t), at: t)
                t += 5 * minute
            }
        }
        var found = try await check(tool: .claude)
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
        XCTAssertNil(try comparison(found).spend, "$79 is below the $80 difference")

        let runs = try await runCount(.claude)
        let latest = end - end.truncatingRemainder(dividingBy: 4 * hour)
        let wrote = try await extend(claude(five: L(5, latest + 5 * hour), weekly: L(10, weeklyReset(latest)),
                                            credential: "pro", extra: extra(81), at: latest + 2 * minute),
                                     at: latest + 2 * minute)
        XCTAssertTrue(wrote)
        let after = try await runCount(.claude)
        XCTAssertEqual(after, runs, "extended, not started")
        found = try await check(tool: .claude, asOf: latest + 3 * minute)
        XCTAssertEqual(try comparison(found).spend?.amount, 81)
    }
}
