import XCTest
@testable import KvotarCore

/// The downgrade advice (docs/spec/plan-check-v2.md, "Decision rules" 3): at least 20 % spare on
/// every applicable limit of the target, unrounded (80 % passes, 80.01 % does not), in all eight
/// weeks and the open one. A Claude Max account, its tier confirmed, against Pro.
final class DowngradeAdviceTests: PlanCheckRuleTestCase {

    func maxHistory(weekly: @escaping (TimeInterval) -> Double, five: Double = 10) async throws -> PlanCheckResult {
        var at = 0.0
        while at <= 60 * day {
            let profile = self.profile(pro: false, max: true, tier: "default_claude_max_5x", readAt: at)
            try await write(claude(five: L(five, at + 5 * hour), weekly: L(weekly(at), weeklyReset(at)),
                                   profile: profile, credential: nil, at: at), at: at)
            at += 4 * hour
        }
        return try await check(tool: .claude, asOf: 60 * day)
    }

    func testEightyPercentPassesEightyPointZeroOneDoesNot() async throws {
        var found = try await maxHistory(weekly: { _ in 16 })
        XCTAssertEqual(found.plan.row?.id, "claude-max")
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
        XCTAssertEqual(found.downgradeFit(to: "claude-pro", in: table),
                       .enoughRoom(weekly: 5, fiveHour: 5, estimated: false))

        try await reset()
        found = try await maxHistory(weekly: { _ in 16.01 })
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
        XCTAssertEqual(found.downgradeFit(to: "claude-pro", in: table), .insufficientMargin)
    }

    /// Final review 3: both limits at 10 %, read every four hours; the 5-hour limit's windows
    /// renew on fixed five-hour edges, eight weeks and into the open one. Windows renewed on schedule are never added up, in the
    /// open week either: each is 50 % of Pro's.
    func testScheduledShortRenewalsAreNotAddedInTheOpenWeek() async throws {
        var at = 0.0
        while at <= 60 * day {
            let profile = self.profile(pro: false, max: true, tier: "default_claude_max_5x", readAt: at)
            let window = ((at / (5 * hour)).rounded(.down) + 1) * 5 * hour
            try await write(claude(five: L(10, window), weekly: L(10, weeklyReset(at)),
                                   profile: profile, credential: nil, at: at), at: at)
            at += 4 * hour
        }
        let found = try await check(tool: .claude, asOf: 60 * day)
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
        XCTAssertEqual(found.downgradeFit(to: "claude-pro", in: table),
                       .enoughRoom(weekly: 5, fiveHour: 5, estimated: false))
    }

    /// Every applicable limit: the 5-hour limit at 16.01 % blocks it with the weekly at 10 %.
    func testEveryLimitNeedsTheRoom() async throws {
        let found = try await maxHistory(weekly: { _ in 10 }, five: 16.01)
        XCTAssertEqual(found.downgradeFit(to: "claude-pro", in: table), .insufficientMargin)
    }

    /// The open week vetoes: busy now, after quiet weeks, no downgrade.
    func testTheOpenWeekVetoes() async throws {
        let found = try await maxHistory(weekly: { $0 >= 59 * self.day ? 17 : 10 })
        XCTAssertNotEqual(found.downgradeFit(to: "claude-pro", in: table),
                          .enoughRoom(weekly: 5, fiveHour: 5, estimated: false))
    }

    /// Only the oldest of the eight weeks over 80 % of Pro: every week counts, not the newest.
    func testTheEighthWeekAloneBlocks() async throws {
        let eighth = (3 * day)..<(10 * day)
        var found = try await maxHistory(weekly: { eighth.contains($0) ? 16.01 : 10 })
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
        XCTAssertEqual(found.downgradeFit(to: "claude-pro", in: table), .insufficientMargin)
        try await reset()
        found = try await maxHistory(weekly: { eighth.contains($0) ? 16 : 10 })
        XCTAssertEqual(found.downgradeFit(to: "claude-pro", in: table),
                       .enoughRoom(weekly: 5, fiveHour: 5, estimated: false))
    }

    /// Review c2-2: one week at 16.01 % blocks in every one of the eight positions.
    func testAnyOneWeekBlocksInEveryPosition() async throws {
        for k in 0..<8 {
            let busy = (TimeInterval(3 + 7 * k) * day)..<(TimeInterval(10 + 7 * k) * day)
            let found = try await maxHistory(weekly: { busy.contains($0) ? 16.01 : 10 })
            XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare), "position \(k)")
            XCTAssertEqual(found.downgradeFit(to: "claude-pro", in: table), .insufficientMargin, "position \(k)")
            try await reset()
        }
    }

    /// A drop nothing proves: 12 → 2 → 12 in one week. Both peaks are 60 % of Pro, but the most
    /// the week could have used is 24 %, 120 % of Pro: the upper sum blocks it.
    func testTheUpperSumBlocksWhereThePeaksPass() async throws {
        let found = try await maxHistory(weekly: { t in
            switch t {
            case (45 * self.day)..<(48 * self.day): return 12
            case (48 * self.day)..<(49 * self.day): return 2
            case (49 * self.day)..<(52 * self.day): return 12
            default: return 10
            }
        })
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
        XCTAssertEqual(found.downgradeFit(to: "claude-pro", in: table), .insufficientMargin)
    }

    private func reset() async throws {
        try await flush()
        held = []
        try await store.withPool { pool in try pool.write { db in
            for t in ["reading_runs", "quota_series", "poll_snapshots", "model_limit_series"] {
                try db.execute(sql: "DELETE FROM \(t)")
            }
        } }
    }
}
