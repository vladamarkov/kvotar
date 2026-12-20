import XCTest
import GRDB
@testable import KvotarCore

/// The cost of reading an account whose own runs start recently, so the early look reads many
/// older readings: about 90,000 in the 91 days on three limits (the weekly with a few hundred
/// hours' highest, the 5-hour, one model's weekly). A read and a reevaluate are judged in a Debug
/// build like the repaint test: by the median of several, with no single one far over.
final class PlanCheckOlderRecordCostTests: PlanCheckRuleTestCase {

    let asOf = 100 * 86_400.0

    /// Runs `statements` in one write: each SQL text with its arguments.
    func write(_ statements: [(String, StatementArguments)]) async throws {
        try await store.withPool { pool in
            try pool.write { db in
                for (text, arguments) in statements { try db.execute(sql: text, arguments: arguments) }
            }
        }
    }

    /// Older Kvotar readings of one Claude account from 91 days before `asOf` to `firstRun`: a
    /// poll every `every` seconds with both account limits, a model's weekly reading between each
    /// two polls, and every seventh hour's highest weekly reading above its exact ones.
    func older(every: Int, until firstRun: TimeInterval) async throws {
        let from = time(asOf - 91 * day) + 60
        let last = time(firstRun) - 60
        let key = claudeKey.rawValue
        var statements: [(String, StatementArguments)] = []
        var at = from
        var k = 0
        while at < last {
            defer { at += every; k += 1 }
            let weeklyEnd = time(weeklyReset(TimeInterval(at - t0)))
            let intoWeek = Double(PlanCheckRules.weekSeconds - (weeklyEnd - at)) / Double(PlanCheckRules.weekSeconds)
            let weekly = (intoWeek * 70 + Double(k % 5)).rounded()
            let fiveReset = at - at % 18_000 + 18_000
            let five = (Double(18_000 - (fiveReset - at)) / 18_000 * 85).rounded()
            statements.append(("""
                INSERT INTO quota_series (tool, polled_at, primary_used_pct, primary_resets_at,
                    primary_window_seconds, secondary_used_pct, secondary_resets_at,
                    secondary_window_seconds, account_key)
                VALUES ('claude', ?, ?, ?, 18000, ?, ?, 604800, ?)
                """, [at, five, fiveReset, weekly, weeklyEnd, key]))
            let modelAt = at + every / 2
            if modelAt < last {
                statements.append(("""
                    INSERT INTO model_limit_series (tool, polled_at, limit_key, window_slot,
                        used_pct, resets_at, account_key)
                    VALUES ('claude', ?, 'm-synthetic', 'secondary', ?, ?, ?)
                    """, [modelAt, (weekly / 2).rounded(), weeklyEnd, key]))
            }
            // A higher reading between two polls, every seventh hour, once.
            let hour = at - at % 3_600
            if hour >= from, (hour / 3_600) % 7 == 0, at - hour < every {
                statements.append(("""
                    INSERT OR IGNORE INTO history_rollups (tool, hour_start, snapshot_count,
                        secondary_used_pct_max, plan_type, last_polled_at, account_key)
                    VALUES ('claude', ?, 4, ?, 'pro', ?, ?)
                    """, [hour, min(100, weekly + 6), hour + 3_000, key]))
            }
        }
        try await write(statements)
    }

    /// The account's own runs from `firstRun` to `asOf`, the weekly rising, Claude Pro, and the
    /// older readings below them.
    func ground(every: Int) async throws -> PlanCheckReader {
        let firstRun = asOf - 2 * day
        try await history(.claude, from: firstRun, to: asOf, every: 35 * minute, plan: "pro",
                          weekly: { t in 20 + ((t - firstRun) / (35 * self.minute)).rounded(.down) / 3 })
        try await flush()
        held = []
        try await older(every: every, until: firstRun)
        try await write([("UPDATE known_accounts SET plan_type = 'pro' WHERE account_key = ?", [claudeKey.rawValue])])
        return PlanCheckReader(store: store, table: table)
    }

    struct Times { var first: [Double] = []; var later: [Double] = []; var reevaluate: [Double] = [] }

    func ms(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    /// `count` of each, timed: a first read by a reader that has read nothing yet; a later read by
    /// one reader, each after a new reading of the account came in and was written to the store
    /// (the record the app reads after every poll); a reevaluate of that reader's record.
    func measure(count: Int) async throws -> (Times, PlanCheckResult, PlanCheckReader) {
        var times = Times()
        for _ in 0..<count {
            let fresh = PlanCheckReader(store: store, table: table)
            let start = ContinuousClock.now
            _ = try await fresh.read(tool: .claude, account: claudeKey, asOf: date(asOf), calendar: utcCalendar)
            times.first.append(ms(start.duration(to: .now)))
        }
        let reader = PlanCheckReader(store: store, table: table)
        var now = asOf
        var result = try await reader.read(tool: .claude, account: claudeKey, asOf: date(now), calendar: utcCalendar)
        // The ground's last weekly figure, rising by one with each new reading.
        let weekly = 20 + ((asOf - (asOf - 2 * day)) / (35 * minute)).rounded(.down) / 3
        let runsBefore = try await runs(.claude).count
        for k in 0..<count {
            now += 5 * minute
            try await history(.claude, from: now, to: now, every: 5 * minute, plan: "pro",
                              weekly: { _ in weekly + Double(k + 1) })
            try await flush()
            let start = ContinuousClock.now
            result = try await reader.read(tool: .claude, account: claudeKey, asOf: date(now), calendar: utcCalendar)
            times.later.append(ms(start.duration(to: .now)))
        }
        let runsAfter = try await runs(.claude).count
        XCTAssertGreaterThan(runsAfter, runsBefore, "the later reads had new readings to read")
        for _ in 0..<count {
            let start = ContinuousClock.now
            _ = try await reader.reevaluate(tool: .claude, account: claudeKey, asOf: date(now), calendar: utcCalendar)
            times.reevaluate.append(ms(start.duration(to: .now)))
        }
        return (times, result, reader)
    }

    func line(_ older: Int, _ times: Times) -> String {
        func list(_ v: [Double]) -> String { v.map { String(format: "%.0f", $0) }.joined(separator: ",") }
        return "PLAN-CHECK-OLDER-COST older=\(older) first=\(list(times.first)) later=\(list(times.later)) reevaluate=\(list(times.reevaluate))"
    }

    func median(_ values: [Double]) -> Double {
        let s = values.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    func olderCount(_ reader: PlanCheckReader) -> Int {
        reader.prepared(tool: .claude, account: claudeKey)?.input.older?.readings.count ?? 0
    }

    /// About 90,000 older readings: a full read within 400 ms, a first one and a later one alike,
    /// and a reevaluate within 150 ms, by the median of five; none over two and a half times that.
    func testAReadOfManyOlderReadingsIsQuick() async throws {
        _ = try await ground(every: 262)
        let (times, result, reader) = try await measure(count: 5)
        let older = olderCount(reader)
        XCTAssertGreaterThan(older, 85_000)
        let own = try await runs(.claude).count
        XCTAssertLessThan(own, 120)
        XCTAssertNotNil(result.weeklyHistory.record(.accountFiveHour))
        print(line(older, times) + " runs=\(own)")
        XCTAssertLessThan(median(times.first), 400, "a first full read, median ms")
        XCTAssertLessThan(median(times.later), 400, "a later full read, median ms")
        XCTAssertLessThan(median(times.reevaluate), 150, "a reevaluate, median ms")
        XCTAssertLessThan((times.first + times.later).max() ?? 0, 1_000, "no full read over 1 s")
        XCTAssertLessThan(times.reevaluate.max() ?? 0, 375, "no reevaluate over 375 ms")
    }

    /// The times at about 2,000 and 20,000 older readings, printed for the record.
    func testTheCostAtSmallerRecords() async throws {
        let firstRun = asOf - 2 * day
        _ = try await ground(every: 12_200)
        for every in [12_200, 1_230] {
            if every != 12_200 {
                try await write([
                    ("DELETE FROM quota_series WHERE polled_at < ?", [time(firstRun)]),
                    ("DELETE FROM model_limit_series WHERE polled_at < ?", [time(firstRun)]),
                    ("DELETE FROM history_rollups WHERE hour_start < ?", [time(firstRun) - 3_600]),
                    // The later reads' new readings, so each size starts from the same runs.
                    ("DELETE FROM quota_series WHERE polled_at > ?", [time(asOf)]),
                ])
                try await older(every: every, until: firstRun)
            }
            let (times, _, reader) = try await measure(count: 3)
            print(line(olderCount(reader), times))
        }
    }
    /// With nothing new, a read each minute for 100 minutes keeps only what its own evaluation
    /// used: the older weeks and slots it keeps do not grow with the time.
    func testWhatIsKeptDoesNotGrowWithTheTime() async throws {
        let reader = try await ground(every: 12_200)
        func kept(_ minutes: Int) async throws -> (weeks: Int, slots: Int) {
            _ = try await reader.read(tool: .claude, account: claudeKey, asOf: date(asOf + Double(minutes) * minute),
                                      calendar: utcCalendar)
            let memo = try XCTUnwrap(reader.prepared(tool: .claude, account: claudeKey)?.memo)
            return (memo.olderWeeks.count, memo.olderSlots.count)
        }
        let first = try await kept(0)
        XCTAssertGreaterThan(first.weeks, 0)
        var last = first
        for k in 1...100 { last = try await kept(k) }
        XCTAssertLessThanOrEqual(last.weeks, first.weeks, "older weeks kept")
        XCTAssertLessThanOrEqual(last.slots, first.slots, "older slots kept")
    }
}
