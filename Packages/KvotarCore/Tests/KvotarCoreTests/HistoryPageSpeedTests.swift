import GRDB
import XCTest
@testable import KvotarCore

/// How long the History page's two reads take for each period (docs/spec/history-v2.md, Known
/// gaps, "Speed"). Runs only when `KVOTAR_HISTORY_TIMING` is set, and is otherwise an ordinary
/// test that does nothing: `make test` never seeds the year. Meant for a release build:
///
///     KVOTAR_HISTORY_TIMING=1 swift test -c release -Xswiftc -enable-testing \
///         --package-path Packages/KvotarCore --filter HistoryPageSpeedTests
///
/// One synthetic year per tool, as a Mac in daily use leaves it: awake 07:00–23:00, polled every
/// two minutes in the working hours and every five outside them, asleep at night. Each 5-hour
/// window and each week keeps one reset; a few windows and weeks reach 100 %, a few weeks end
/// early, and the plan changes twice. About 200,000 local requests over 2,000 sessions. Every
/// reading, request, folder and account is invented.
final class HistoryPageSpeedTests: PlanCheckTestCase {

    private var enabled: Bool { ProcessInfo.processInfo.environment["KVOTAR_HISTORY_TIMING"] != nil }
    private let days = 365
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    /// One line on stderr, unbuffered, so a stopped run keeps what it printed.
    private func say(_ line: String) {
        FileHandle.standardError.write(Data(("HISTORY-TIMING " + line + "\n").utf8))
    }

    func testOrdinaryYear() async throws {
        guard enabled else { return }
        try await seed()
        try await counts()
        try await measure()
    }

    // MARK: Seeding

    /// The poll times of one day: 07:00–09:00 and 17:00–23:00 every five minutes, 09:00–17:00
    /// every two.
    private func pollTimes(day d: Int) -> [TimeInterval] {
        let start = Double(d) * day
        var out: [TimeInterval] = []
        var t = start + 7 * hour
        while t < start + 23 * hour {
            out.append(t)
            let h = (t - start) / hour
            t += (h >= 9 && h < 17) ? 120 : 300
        }
        return out
    }

    /// Windows that reach 100 % (index of the 5-hour window), weeks that do (index of the week),
    /// and weeks the provider ends early, half way through.
    private let fullFive: Set<Int> = [40, 300, 610, 900, 1_200, 1_500]
    private let fullWeeks: Set<Int> = [8, 23, 41]
    private let earlyWeeks: Set<Int> = [12, 30, 47]

    private func plan(_ tool: Tool, _ t: TimeInterval) -> String {
        let higher = t >= 120 * day && t < 250 * day
        switch tool {
        case .claude: return higher ? "max" : "pro"
        case .codex: return higher ? "pro" : "plus"
        }
    }

    /// The limits at `t`: the 5-hour window's percent and reset, the week's.
    private func limits(_ t: TimeInterval) -> (five: L, weekly: L) {
        let fiveIndex = Int(t / (5 * hour))
        let fiveStart = Double(fiveIndex) * 5 * hour
        let fiveFraction = (t - fiveStart) / (5 * hour)
        let five = fullFive.contains(fiveIndex)
            ? min(100, (fiveFraction * 130).rounded(.down))
            : (fiveFraction * 35).rounded(.down)

        var reset = weeklyReset(t)
        var weekStart = reset - week
        let weekIndex = Int((reset - 3 * day) / week)
        if earlyWeeks.contains(weekIndex) {
            // Ended at the middle of the week; the next week runs from there.
            let early = weekStart + 3.5 * day
            if t < early { reset = early } else { weekStart = early }
        }
        let weekFraction = (t - weekStart) / (reset - weekStart)
        let weekly = fullWeeks.contains(weekIndex)
            ? min(100, (weekFraction * 125).rounded(.down))
            : (weekFraction * 60).rounded(.down)
        return (L(five, fiveStart + 5 * hour), L(weekly, reset))
    }

    private func seed() async throws {
        let started = ContinuousClock.now
        for tool in Tool.allCases {
            var polls = 0
            for d in 0..<days {
                for t in pollTimes(day: d) {
                    let (five, weekly) = limits(t)
                    let snapshot = tool == .claude
                        ? claude(five: five, weekly: weekly, credential: plan(tool, t), at: t)
                        : codex(five: five, weekly: weekly, plan: plan(tool, t), at: t)
                    try await store.writePoll(snapshot: snapshot, now: base + t)
                    polls += 1
                }
            }
            say("seed \(tool.rawValue) polls \(polls), \(ContinuousClock.now - started)")
            try await work(tool, account: tool == .claude ? claudeKey : codexKey)
            say("seed \(tool.rawValue) work, \(ContinuousClock.now - started)")
            try await store.writeSetting(key: SQLiteStore.sessionOwnerPassKey(tool: tool), value: "1")
        }
    }

    /// 548 requests a day (200,020 a year) over five or six sessions a day (2,000 a year), twenty
    /// folders and three models.
    private func work(_ tool: Tool, account: AccountKey) async throws {
        var events: [TokenEvent] = []
        var n = 0
        let perDay = 548
        for d in 0..<days {
            let sessions = d % 2 == 0 ? 5 : 6
            for i in 0..<perDay {
                n += 1
                let session = (d * 11) / 2 + i * sessions / perDay
                let at = base + Double(d) * day + 7 * hour + Double(i) * (16 * hour / Double(perDay))
                var event = TokenEvent(
                    tool: tool, sessionId: "\(tool.rawValue)-session-\(session)",
                    project: "/work/synthetic-\(session % 20)",
                    model: ["model-a", "model-b", "model-c"][i % 3],
                    surfaceBucket: "CLI", startedAt: at, inputTokens: 1_000 + i, outputTokens: 200,
                    cacheCreationTokens: 50, cacheReadTokens: 5_000, recordedAt: at,
                    dedupKey: "\(tool.rawValue)-request-\(n)")
                event.accountKey = account
                events.append(event)
            }
            if events.count >= 5_000 {
                try await store.writeTokenEvents(events)
                events = []
            }
        }
        if !events.isEmpty { try await store.writeTokenEvents(events) }
    }

    private func counts() async throws {
        let tables = ["quota_series", "weekly_series", "reading_runs", "model_limit_series",
                      "discontinuity_events", "limit_hits", "stop_records",
                      "local_usage_events", "local_sessions", "history_rollups"]
        let lines = try await store.withPool { pool in
            try pool.read { db -> [String] in
                try tables.map { table in
                    guard try db.tableExists(table) else { return "\(table) (no table)" }
                    let columns = try db.columns(in: table).map(\.name)
                    guard columns.contains("tool") else {
                        return "\(table) all=\(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? -1)"
                    }
                    return "\(table) " + (try Tool.allCases.map { tool in
                        "\(tool.rawValue)=\(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table) WHERE tool = ?", arguments: [tool.rawValue]) ?? -1)"
                    }.joined(separator: " "))
                }
            }
        }
        for line in lines { say("rows \(line)") }
    }

    private func engine() async throws -> EstimatedValueEngine {
        let price = ModelPricing(inputPerMtok: 2, outputPerMtok: 8, cacheCreationPerMtok: 1, cacheReadPerMtok: 1)
        let table = PricingTable(version: "1.0.0", updated: "2026-06-08",
                                 models: ["model-a": price, "model-b": price, "model-c": price],
                                 fallback: ["claude": price, "codex": price])
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("history-timing-pricing-\(UUID().uuidString).bundle")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: dir.appendingPathComponent("pricing.json"))
        let engine = EstimatedValueEngine(store: store, bundle: try XCTUnwrap(Bundle(url: dir)))
        await engine.loadPricingTable()
        return engine
    }

    // MARK: Timing

    private enum Period: String, CaseIterable { case sevenDays = "7 days", thirtyDays = "30 days", twelveMonths = "12 months" }

    private func start(_ period: Period, now: Date) -> Date {
        let today = utc.startOfDay(for: now)
        switch period {
        case .sevenDays: return utc.date(byAdding: .day, value: -6, to: today)!
        case .thirtyDays: return utc.date(byAdding: .day, value: -29, to: today)!
        case .twelveMonths: return HistoryLimitFacts.longestRangeStart(until: now, calendar: utc)
        }
    }

    private static func seconds(_ d: Duration) -> Double {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }
    private static func f(_ d: Duration) -> String { String(format: "%.3f", seconds(d)) }

    /// Per period: one warm-up, five timed runs of one `limitFacts` and one `workFacts` call (each
    /// over both tools); the median gates: 0.7 s for 7 and 30 days, 1.2 s for 12 months, the
    /// engineering thresholds the coordinator set. Then one split run per tool.
    private func measure() async throws {
        let reader = HistoryReportReader(store: store, valueEngine: try await engine())
        let now = base + Double(days) * day + 20 * hour
        for period in Period.allCases {
            let from = start(period, now: now)
            var runs: [Double] = []
            for run in 0..<6 {
                let began = ContinuousClock.now
                let limits = await reader.limitFacts(from: from, until: now, calendar: utc)
                let work = await reader.workFacts(from: from, until: now, calendar: utc)
                let took = ContinuousClock.now - began
                if run == 0 {
                    for facts in limits {
                        XCTAssertFalse(facts.windows.isEmpty, "\(period.rawValue) \(facts.tool): windows read")
                        XCTAssertTrue(facts.unread.isEmpty, "\(period.rawValue) \(facts.tool): \(facts.unread)")
                        say("check \(period.rawValue) \(facts.tool.rawValue): \(facts.windows.count) windows, "
                            + "closed \(String(describing: facts.closed)), changes \(facts.changes.count)")
                    }
                    for facts in work {
                        XCTAssertFalse(facts.isUnread)
                        XCTAssertGreaterThan(facts.work?.tokens ?? 0, 0, "\(period.rawValue) \(facts.tool)")
                    }
                    continue
                }
                runs.append(Self.seconds(took))
                say("\(period.rawValue) run \(run): \(String(format: "%.3f", Self.seconds(took)))")
            }
            runs.sort()
            let line = "\(period.rawValue): median \(String(format: "%.3f", runs[2])) s, runs "
                + runs.map { String(format: "%.3f", $0) }.joined(separator: " ")
            say(line)
            XCTAssertLessThanOrEqual(runs[2], period == .twelveMonths ? 1.2 : 0.7, line)

            for tool in Tool.allCases {
                let clock = Int(now.timeIntervalSince1970), fromInt = Int(from.timeIntervalSince1970)
                let settledFrom = min(from, HistoryLimitFacts.longestRangeStart(until: now, calendar: utc))
                var began = ContinuousClock.now
                _ = try await store.readHistoryEvidence(
                    tool: tool, since: fromInt - HistoryLimitFacts.readAheadSeconds,
                    changesSince: Int(settledFrom.timeIntervalSince1970) - HistoryLimitFacts.readAheadSeconds,
                    clock: clock)
                let evidenceRead = ContinuousClock.now - began
                began = ContinuousClock.now
                _ = await reader.limitFacts(tool: tool, from: from, until: now, calendar: utc)
                let limits = ContinuousClock.now - began
                let spans = HistoryWorkFacts.Spans(from: from, until: now, calendar: utc)
                began = ContinuousClock.now
                _ = try await store.readHistoryWork(tool: tool, period: spans.period, days: spans.days,
                                                    previous: spans.previous)
                let workRead = ContinuousClock.now - began
                began = ContinuousClock.now
                _ = await reader.workFacts(tool: tool, from: from, until: now, calendar: utc)
                let work = ContinuousClock.now - began
                say("split \(period.rawValue) \(tool.rawValue): limitFacts \(Self.f(limits)) "
                    + "(store read \(Self.f(evidenceRead))), workFacts \(Self.f(work)) (store read \(Self.f(workRead)))")
            }
        }
    }
}
