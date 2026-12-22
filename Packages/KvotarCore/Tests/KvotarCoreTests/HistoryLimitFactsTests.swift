import XCTest
@testable import KvotarCore

/// The limit facts for a date range (docs/spec/history-v2.md, "One record, many dates").
/// Synthetic readings go through the real poll writer, then the real History reader: the stops
/// are `StopReader`'s and the windows the fold's, and the range only selects. Every reading is
/// invented. The window ends, the earlier readings, the months and the plans are in
/// `HistoryLimitWindowsTests`.
final class HistoryLimitFactsTests: XCTestCase {

    /// Wednesday 2027-01-20 12:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_800_144_000 + 3.5 * 86_400)
    private let minute: TimeInterval = 60
    private let hour: TimeInterval = 3_600
    private let day: TimeInterval = 86_400
    private let claudeKey = AccountKey(rawValue: "claude:synthetic-a")

    private var dbPath: String!
    private var store: SQLiteStore!

    override func setUpWithError() throws {
        dbPath = NSTemporaryDirectory().appending("kvotar-limit-facts-\(UUID().uuidString).db")
        store = try SQLiteStore(path: dbPath)
    }

    override func tearDown() {
        store = nil
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + s) }
    }

    private func facts(days: Double, tool: Tool = .claude) async throws -> HistoryLimitFacts {
        try await store.limitFactsForTesting(tool, from: now.addingTimeInterval(-days * day), until: now)
    }

    // MARK: Readings

    private enum Credits { case on, off, spent(Decimal) }

    /// A Claude reading at `at`: the weekly limit at `weekly` % with its reset, the 5-hour limit
    /// at `five` % in the 5-hour stretch `at` falls in.
    private func reading(at: Date, weekly: Double, reset: Date?, five: Double = 10,
                         credits: Credits = .off, account: AccountKey? = nil) -> QuotaSnapshot {
        let extra: ExtraUsage
        switch credits {
        case .on: extra = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 10,
                                     currency: "USD", currencyExponent: 2)
        case .spent(let spent): extra = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: spent,
                                                   currency: "USD", currencyExponent: 2)
        case .off: extra = ExtraUsage(isEnabled: false, currency: "USD", currencyExponent: 2)
        }
        let fiveReset = Date(timeIntervalSince1970:
            (at.timeIntervalSince1970 / 18_000).rounded(.down) * 18_000 + 18_000)
        return QuotaSnapshot(
            tool: .claude, primaryUsedPct: five, primaryResetsAt: fiveReset,
            primaryWindowSeconds: 18_000, secondaryUsedPct: weekly, secondaryResetsAt: reset,
            secondaryWindowSeconds: nil, rateLimitReached: weekly >= 100 || five >= 100,
            extraUsage: extra, accountKey: account ?? claudeKey)
    }

    /// Polls every two minutes from `from` up to and including `to`.
    private func poll(from: Date, to: Date, weekly: Double, reset: Date, five: Double = 10,
                      credits: Credits = .off, account: AccountKey? = nil) async throws {
        var at = from
        while at <= to {
            try await store.writePoll(
                snapshot: reading(at: at, weekly: weekly, reset: reset, five: five, credits: credits,
                                  account: account), now: at)
            at = at.addingTimeInterval(120)
        }
    }

    /// A week watched to its end: the last half hour before `reset`, at `percent`.
    private func week(endingAgo days: Double, percent: Double, credits: Credits = .off) async throws {
        let reset = now.addingTimeInterval(-days * day)
        try await poll(from: reset.addingTimeInterval(-30 * minute), to: reset.addingTimeInterval(-minute),
                       weekly: percent, reset: reset, credits: credits)
    }

    /// One timeline, oldest first: a week that ran out 200 days ago and closed access for half
    /// an hour, a week at 74 %, a week last read two days before its end, a week at 81 %, and
    /// the open week.
    private func timeline() async throws {
        try await week(endingAgo: 200, percent: 100)
        // The first reading with access, in the week after.
        let after = now.addingTimeInterval(-200 * day + 2 * minute)
        try await poll(from: after, to: after, weekly: 1, reset: now.addingTimeInterval(-193 * day))
        try await week(endingAgo: 20, percent: 74)
        let partlySeen = now.addingTimeInterval(-10 * day)
        try await poll(from: partlySeen.addingTimeInterval(-2 * day),
                       to: partlySeen.addingTimeInterval(-2 * day + 10 * minute),
                       weekly: 60, reset: partlySeen)
        try await week(endingAgo: 3, percent: 81)
        try await poll(from: now.addingTimeInterval(-20 * minute), to: now, weekly: 30,
                       reset: now.addingTimeInterval(4 * day))
    }

    // MARK: The range only selects

    func testOneTimelineGivesTheSameWeekTheSameFigureInEveryRange() async throws {
        try await timeline()
        let seven = try await facts(days: 7)
        let thirty = try await facts(days: 30)
        let year = try await facts(days: 365)

        let newest = HistoryLimitFacts.Latest(endedAt: now.addingTimeInterval(-3 * day),
                                              highWaterPct: 81, reached: false)
        XCTAssertEqual(seven.weekly?.latest, newest)
        XCTAssertEqual(thirty.weekly?.latest, newest)
        XCTAssertEqual(year.weekly?.latest, newest)

        XCTAssertEqual(seven.weekly?.seen, 1)
        XCTAssertEqual(seven.weekly?.partlySeen, 0)
        XCTAssertEqual(seven.weekly?.highestOther, 81)

        XCTAssertEqual(thirty.weekly?.seen, 2, "the weeks at 74 % and 81 %")
        XCTAssertEqual(thirty.weekly?.partlySeen, 1, "a week last read two days before its end is counted apart")
        XCTAssertEqual(thirty.weekly?.reached, [])
        XCTAssertEqual(thirty.weekly?.highestOther, 81)
    }

    /// The provider takes the weekly reading away for a few polls (0 %, no reset time) and
    /// gives it back at the same figure and the same reset. One week, read at 46 %: the gap is
    /// no second week and nothing is added up (the 46 → 0 → 46 case).
    func testAWithdrawnWeeklyReadingNeitherSplitsNorDoublesTheWeek() async throws {
        let reset = now.addingTimeInterval(-3 * day)
        let gap = reset.addingTimeInterval(-2 * hour)
        try await poll(from: reset.addingTimeInterval(-4 * hour), to: gap.addingTimeInterval(-2 * minute),
                       weekly: 46, reset: reset)
        for step in 0..<3 {
            let at = gap.addingTimeInterval(Double(step) * 120)
            try await store.writePoll(snapshot: reading(at: at, weekly: 0, reset: nil), now: at)
        }
        try await poll(from: gap.addingTimeInterval(6 * minute), to: reset.addingTimeInterval(-minute),
                       weekly: 46, reset: reset)

        let thirty = try await facts(days: 30)
        XCTAssertEqual(thirty.weekly?.seen, 1)
        XCTAssertEqual(thirty.weekly?.partlySeen, 0)
        XCTAssertEqual(thirty.weekly?.highestOther, 46)
        XCTAssertEqual(thirty.weekly?.latest, .init(endedAt: reset, highWaterPct: 46, reached: false))
        XCTAssertEqual(thirty.weekly?.reached, [])
        XCTAssertNil(thirty.unplacedWeekly)
    }

    /// The same withdrawal, but the reading comes back as a genuinely different week (a later
    /// reset). Two weeks, each with its own highest reading; neither figure is a sum.
    func testAWithdrawalFollowedByADifferentWeekGivesTwoWeeksAndNoSum() async throws {
        let first = now.addingTimeInterval(-3 * day)
        let gap = first.addingTimeInterval(-2 * day)
        try await poll(from: gap.addingTimeInterval(-hour), to: gap.addingTimeInterval(-2 * minute),
                       weekly: 46, reset: first)
        try await store.writePoll(snapshot: reading(at: gap, weekly: 0, reset: nil), now: gap)
        let second = now.addingTimeInterval(-day)
        try await poll(from: gap.addingTimeInterval(2 * minute), to: gap.addingTimeInterval(hour),
                       weekly: 46, reset: second)
        try await poll(from: second.addingTimeInterval(-30 * minute), to: second.addingTimeInterval(-minute),
                       weekly: 52, reset: second)

        let thirty = try await facts(days: 30)
        XCTAssertEqual(thirty.weekly?.seen, 1, "the second week, watched to its end")
        XCTAssertEqual(thirty.weekly?.partlySeen, 1, "the first week, last read two days before its end")
        XCTAssertEqual(thirty.weekly?.highestOther, 52)
        XCTAssertEqual(thirty.weekly?.latest, .init(endedAt: second, highWaterPct: 52, reached: false))
    }

    func testTheOpenWeekAndTheOpenWindowAreNotCounted() async throws {
        try await poll(from: now.addingTimeInterval(-20 * minute), to: now, weekly: 30,
                       reset: now.addingTimeInterval(4 * day), five: 100)
        let thirty = try await facts(days: 30)
        XCTAssertNil(thirty.weekly, "only the open week was read")
        XCTAssertNil(thirty.fiveHour, "only the open 5-hour window was read")
    }

    func testAYearReadsPastThePlanChecksNinetyThreeDays() async throws {
        try await timeline()
        let year = try await facts(days: 365)
        let ranOut = now.addingTimeInterval(-200 * day)
        XCTAssertEqual(year.weekly?.seen, 3)
        XCTAssertEqual(year.weekly?.partlySeen, 2, "the week after the run-out was read once")
        XCTAssertEqual(year.weekly?.reached, [
            .init(at: ranOut.addingTimeInterval(-30 * minute), windowEnd: ranOut, access: .closed),
        ])
        XCTAssertEqual(year.closed?.stops, 1)
        XCTAssertEqual(year.closed?.lastAt, ranOut.addingTimeInterval(-30 * minute))
        XCTAssertEqual(year.closed?.closedSeconds, 32 * 60, "to the first reading with access")
        XCTAssertEqual(year.closed?.withoutLength, 0)
        XCTAssertEqual(year.coverage.stopsFrom, ranOut.addingTimeInterval(-30 * minute))
    }

    // MARK: Stops

    func testAClosingCountsWhereItStarts() async throws {
        try await timeline()
        let thirty = try await facts(days: 30)
        XCTAssertEqual(thirty.closed, .init(stops: 0, lastAt: nil, closedSeconds: nil, withoutLength: 0,
                                            stillClosed: false),
                       "the stop record reaches the range and holds no closing that starts in it")
    }

    func testAStopFromBeforeTheRangeCountsByItsClosingInsideIt() async throws {
        // The weekly limit at 100 % on usage credits from before the range, then credits are
        // switched off inside it and access closes for ten minutes.
        let reset = now.addingTimeInterval(2 * day)
        let edge = now.addingTimeInterval(-7 * day)
        try await poll(from: edge.addingTimeInterval(-hour), to: edge.addingTimeInterval(hour - 2 * minute),
                       weekly: 100, reset: reset, credits: .on)
        try await poll(from: edge.addingTimeInterval(hour), to: edge.addingTimeInterval(hour + 8 * minute),
                       weekly: 100, reset: reset, credits: .off)
        try await poll(from: edge.addingTimeInterval(hour + 10 * minute),
                       to: edge.addingTimeInterval(hour + 20 * minute), weekly: 100, reset: reset, credits: .on)
        let seven = try await facts(days: 7)
        XCTAssertEqual(seven.closed?.stops, 1)
        XCTAssertEqual(seven.closed?.lastAt, edge.addingTimeInterval(hour))
        XCTAssertEqual(seven.closed?.closedSeconds, 600)
    }

    func testAStopStillClosedWithholdsTheTotal() async throws {
        try await poll(from: now.addingTimeInterval(-hour), to: now, weekly: 100,
                       reset: now.addingTimeInterval(2 * day))
        let seven = try await facts(days: 7)
        XCTAssertEqual(seven.closed, .init(stops: 1, lastAt: now.addingTimeInterval(-hour),
                                           closedSeconds: nil, withoutLength: 1, stillClosed: true))
    }

    // MARK: A limit reached while access stayed open

    func testAWeekThatRanOutOnCreditsIsReachedAndNotClosed() async throws {
        try await week(endingAgo: 3, percent: 100, credits: .on)
        let seven = try await facts(days: 7)
        let end = now.addingTimeInterval(-3 * day)
        XCTAssertEqual(seven.closed?.stops, 0, "a stop that continued on credits is no closing")
        XCTAssertEqual(seven.weekly?.seen, 1)
        XCTAssertEqual(seven.weekly?.reached, [
            .init(at: end.addingTimeInterval(-30 * minute), windowEnd: end, access: .creditsAvailable),
        ])
        XCTAssertNil(seven.weekly?.highestOther)
    }

    func testCreditsSpentOnlyWhereSpendingRoseInsideTheStop() async throws {
        let end = now.addingTimeInterval(-3 * day)
        try await poll(from: end.addingTimeInterval(-30 * minute), to: end.addingTimeInterval(-16 * minute),
                       weekly: 100, reset: end, credits: .spent(10))
        try await poll(from: end.addingTimeInterval(-14 * minute), to: end.addingTimeInterval(-minute),
                       weekly: 100, reset: end, credits: .spent(14))
        let seven = try await facts(days: 7)
        XCTAssertEqual(seven.weekly?.reached.map(\.access), [.creditsSpent])
        XCTAssertEqual(seven.closed?.stops, 0)
    }

    // MARK: The 5-hour limit

    func testFiveHourWindowsSeenToTheEndAreTheDenominator() async throws {
        // Three 5-hour windows on one day: one at 100 % on credits, one seen to its end at 40 %,
        // one last read two hours before its end.
        let reset = now.addingTimeInterval(4 * day)
        let first = Date(timeIntervalSince1970:
            ((now.timeIntervalSince1970 - 2 * day) / 18_000).rounded(.down) * 18_000)
        try await poll(from: first.addingTimeInterval(-20 * minute), to: first.addingTimeInterval(-minute),
                       weekly: 20, reset: reset, five: 100, credits: .on)
        let second = first.addingTimeInterval(18_000)
        try await poll(from: second.addingTimeInterval(-20 * minute), to: second.addingTimeInterval(-minute),
                       weekly: 22, reset: reset, five: 40)
        let third = second.addingTimeInterval(18_000)
        try await poll(from: third.addingTimeInterval(-3 * hour), to: third.addingTimeInterval(-2 * hour),
                       weekly: 24, reset: reset, five: 55)
        let seven = try await facts(days: 7)
        XCTAssertEqual(seven.fiveHour?.seen, 2)
        XCTAssertEqual(seven.fiveHour?.partlySeen, 1)
        XCTAssertEqual(seven.fiveHour?.reached.count, 1)
        XCTAssertEqual(seven.fiveHour?.reached.first?.access, .creditsAvailable)
        XCTAssertEqual(seven.fiveHour?.highestOther, 55)
        XCTAssertNil(seven.weekly, "the week is still open")
    }

    // MARK: Nothing invented

    func testAnAccountWithNoRecordsGivesNoFactsAndNoZeros() async throws {
        for tool in Tool.allCases {
            let year = try await facts(days: 365, tool: tool)
            XCTAssertTrue(year.isEmpty)
            XCTAssertNil(year.closed)
            XCTAssertEqual(year.coverage, .init(stopsFrom: nil, ownReadingsFrom: nil,
                                                earlierReadingsFrom: nil))
        }
    }

    func testAnotherAccountsRecordsNeverAppear() async throws {
        let other = AccountKey(rawValue: "claude:synthetic-b")
        let ended = now.addingTimeInterval(-3 * day)
        try await poll(from: ended.addingTimeInterval(-30 * minute), to: ended.addingTimeInterval(-minute),
                       weekly: 100, reset: ended, account: other)
        // The live account is the last one polled.
        try await poll(from: now.addingTimeInterval(-10 * minute), to: now, weekly: 20,
                       reset: now.addingTimeInterval(4 * day))
        let seven = try await facts(days: 7)
        XCTAssertNil(seven.weekly)
        XCTAssertEqual(seven.closed?.stops, 0)
        XCTAssertEqual(seven.coverage.stopsFrom, now.addingTimeInterval(-10 * minute))
    }

    /// The import cutoff is worked out once per read of one tool's evidence: the readings and
    /// the plan words both need it, and it groups whole tables.
    func testTheImportCutoffIsWorkedOutOncePerRead() async throws {
        try await timeline()
        let counted = ToolCallCounter()
        SQLiteStore.pastLimitCutoffsHookForTesting = { counted.add($0) }
        defer { SQLiteStore.pastLimitCutoffsHookForTesting = nil }
        for days in [7.0, 30, 365] {
            counted.reset()
            let found = try await facts(days: days)
            XCTAssertNotNil(found.weekly, "\(days) days: the evidence was read")
            XCTAssertEqual(counted.count(.claude), 1, "\(days) days")
        }
    }
}

/// Counts calls from a store hook.
private final class ToolCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [Tool: Int] = [:]
    func add(_ tool: Tool) { lock.lock(); counts[tool, default: 0] += 1; lock.unlock() }
    func reset() { lock.lock(); counts = [:]; lock.unlock() }
    func count(_ tool: Tool) -> Int { lock.lock(); defer { lock.unlock() }; return counts[tool] ?? 0 }
}

extension SQLiteStore {
    /// `HistoryReportReader.limitFacts` for one tool, with an empty price table.
    func limitFactsForTesting(_ tool: Tool, from start: Date, until end: Date,
                              calendar: Calendar = .current) async throws -> HistoryLimitFacts {
        let table = PricingTable(version: "1.0.0", updated: "2026-06-08", models: [:], fallback: [:])
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("limit-facts-pricing-\(UUID().uuidString).bundle")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: dir.appendingPathComponent("pricing.json"))
        let engine = EstimatedValueEngine(store: self, bundle: try XCTUnwrap(Bundle(url: dir)))
        let all = await HistoryReportReader(store: self, valueEngine: engine)
            .limitFacts(from: start, until: end, calendar: calendar)
        return try XCTUnwrap(all.first { $0.tool == tool })
    }
}
