import GRDB
import XCTest
@testable import KvotarCore

/// The work facts for a date range (docs/spec/history-v2.md, "The Work table" and "Coverage").
/// Requests and polls go through the real writers, then the real History reader. Every request,
/// folder, account and date is invented.
final class HistoryWorkFactsTests: XCTestCase {

    private typealias Facts = HistoryWorkFacts

    private var dbPath: String!
    private var store: SQLiteStore!
    private var requests = 0

    override func setUpWithError() throws {
        dbPath = NSTemporaryDirectory().appending("kvotar-work-facts-\(UUID().uuidString).db")
        store = try SQLiteStore(path: dbPath)
    }

    override func tearDown() {
        SQLiteStore.historyWorkHookForTesting = nil
        store = nil
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + s) }
    }

    /// An empty store, for the next of several cases in one test.
    private func startOver() throws {
        tearDown()
        try setUpWithError()
    }

    // MARK: Fixtures

    private let utc = HistoryWorkFactsTests.calendar("UTC")
    private static func calendar(_ zone: String) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }
    private func d(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    /// The report clock most tests ask at.
    private var now: Date { d("2026-06-30T12:00:00Z") }

    private func account(_ name: String, _ tool: Tool = .claude) -> AccountKey {
        .identified(tool: tool, userId: "user-synthetic-\(name)", workspaceId: "workspace-synthetic-\(name)")
    }

    @discardableResult
    private func request(_ at: Date, _ tool: Tool = .claude, input: Int = 100, output: Int = 0,
                         write: Int = 0, read: Int = 0, model: String? = "exact-model",
                         project: String? = "/work/a", root: String? = nil, session: String? = nil,
                         account: AccountKey? = nil) async throws -> String {
        requests += 1
        let id = session ?? "session-\(requests)"
        var event = TokenEvent(tool: tool, sessionId: id, project: project, model: model,
                               surfaceBucket: "CLI", startedAt: at, inputTokens: input, outputTokens: output,
                               cacheCreationTokens: write, cacheReadTokens: read, recordedAt: at,
                               dedupKey: "request-\(requests)")
        event.accountKey = account
        event.projectRoot = root
        try await store.writeTokenEvents([event])
        return id
    }

    private func poll(_ at: Date, _ tool: Tool = .claude, account: AccountKey?) async throws {
        try await store.writePoll(snapshot: QuotaSnapshot(
            tool: tool, primaryUsedPct: 10, primaryResetsAt: at.addingTimeInterval(3_600),
            primaryWindowSeconds: 18_000, secondaryUsedPct: nil, secondaryResetsAt: nil,
            rateLimitReached: false, accountKey: account), now: at)
    }

    private func ownerPassDone(_ tool: Tool = .claude) async throws {
        try await store.writeSetting(key: SQLiteStore.sessionOwnerPassKey(tool: tool), value: "1")
    }

    private func engine() async throws -> EstimatedValueEngine {
        let price = ModelPricing(inputPerMtok: 2, outputPerMtok: 8, cacheCreationPerMtok: 1, cacheReadPerMtok: 1)
        let table = PricingTable(version: "1.0.0", updated: "2026-06-08",
                                 models: ["exact-model": price, "exact-second": price],
                                 fallback: ["claude": price, "codex": price])
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("work-facts-pricing-\(UUID().uuidString).bundle")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: dir.appendingPathComponent("pricing.json"))
        let engine = EstimatedValueEngine(store: store, bundle: try XCTUnwrap(Bundle(url: dir)))
        await engine.loadPricingTable()
        return engine
    }

    private func all(from start: Date, until end: Date, calendar: Calendar? = nil) async throws -> [Facts] {
        await HistoryReportReader(store: store, valueEngine: try await engine())
            .workFacts(from: start, until: end, calendar: calendar ?? utc)
    }

    private func facts(_ tool: Tool = .claude, from start: Date, until end: Date,
                       calendar: Calendar? = nil) async throws -> Facts {
        let found = try await all(from: start, until: end, calendar: calendar)
        return try XCTUnwrap(found.first { $0.tool == tool })
    }

    /// The period of `days` local days ending at `end`.
    private func facts(_ tool: Tool = .claude, days: Int, until end: Date? = nil,
                       calendar: Calendar? = nil) async throws -> Facts {
        let end = end ?? now, calendar = calendar ?? utc
        let start = calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: end))!
        return try await facts(tool, from: start, until: end, calendar: calendar)
    }

    private func year(_ tool: Tool = .claude, until end: Date? = nil) async throws -> Facts {
        let end = end ?? now
        return try await facts(tool, from: HistoryLimitFacts.longestRangeStart(until: end, calendar: utc), until: end)
    }

    // MARK: Days

    private func assertDays(_ zone: String, from start: String, until end: String,
                            _ work: [(String, Int)], _ expected: [(String, Int)], inRange: Int,
                            line: UInt = #line) async throws {
        try startOver()
        for (at, tokens) in work { try await request(d(at), input: tokens) }
        let found = try await facts(from: d(start), until: d(end), calendar: Self.calendar(zone))
        let days = try XCTUnwrap(found.work).days
        XCTAssertEqual(days, expected.map { .init(start: d($0.0), tokens: $0.1) }, zone, line: line)
        XCTAssertEqual(days.reduce(0) { $0 + $1.tokens }, found.work?.tokens, "the days are the period", line: line)
        XCTAssertEqual(found.daysInRange, inRange, line: line)
    }

    /// Half an hour each side of both midnights of the short day and of the long one.
    func testDaysFollowLocalMidnightsAcrossClockChanges() async throws {
        try await assertDays(
            "Europe/Belgrade", from: "2026-03-27T23:00:00Z", until: "2026-03-30T10:00:00Z",
            [("2026-03-28T22:30:00Z", 1), ("2026-03-28T23:30:00Z", 10),
             ("2026-03-29T21:30:00Z", 100), ("2026-03-29T22:30:00Z", 1_000)],
            [("2026-03-27T23:00:00Z", 1), ("2026-03-28T23:00:00Z", 110), ("2026-03-29T22:00:00Z", 1_000)],
            inRange: 3)
        try await assertDays(
            "Europe/Belgrade", from: "2026-10-23T22:00:00Z", until: "2026-10-26T10:00:00Z",
            [("2026-10-24T21:30:00Z", 1), ("2026-10-24T22:30:00Z", 10),
             ("2026-10-25T22:30:00Z", 100), ("2026-10-25T23:30:00Z", 1_000)],
            [("2026-10-23T22:00:00Z", 1), ("2026-10-24T22:00:00Z", 110), ("2026-10-25T23:00:00Z", 1_000)],
            inRange: 3)
    }

    func testDaysFollowMidnightInAZoneOffTheWholeHour() async throws {
        try await assertDays(
            "Asia/Kolkata", from: "2026-06-08T18:30:00Z", until: "2026-06-11T06:00:00Z",
            [("2026-06-09T18:29:59Z", 1), ("2026-06-09T18:30:00Z", 10)],
            [("2026-06-08T18:30:00Z", 1), ("2026-06-09T18:30:00Z", 10)], inRange: 3)
    }

    func testOfTwoEqualDaysTheMoreRecentIsTheBusiest() async throws {
        for (at, tokens) in [("2026-06-26T09:00:00Z", 500), ("2026-06-27T09:00:00Z", 300),
                             ("2026-06-27T10:00:00Z", 200), ("2026-06-28T09:00:00Z", 499)] {
            try await request(d(at), input: tokens)
        }
        let work = try await facts(days: 7).work
        XCTAssertEqual(work?.busiestDay, .init(start: d("2026-06-27T00:00:00Z"), tokens: 500))
        XCTAssertEqual(work?.activeDays, 3)
    }

    /// A line that carries no tokens is no work; a session of two dates is one session.
    func testAZeroOnlyDayIsNotActiveAndASessionCountsOnce() async throws {
        try await request(d("2026-06-26T23:50:00Z"), input: 10, session: "long")
        try await request(d("2026-06-27T00:10:00Z"), input: 20, session: "long")
        try await request(d("2026-06-28T09:00:00Z"), input: 0, session: "empty")
        let work = try await facts(days: 7).work
        XCTAssertEqual(work?.days.map(\.tokens), [10, 20])
        XCTAssertEqual(work?.sessions, 1)
    }

    // MARK: The period's two ends

    func testARequestAtTheStartCountsAndAtTheEndOrAfterDoesNot() async throws {
        let start = d("2026-06-24T00:00:00Z")
        try await request(start.addingTimeInterval(-1), input: 1)
        try await request(start, input: 10)
        try await request(now.addingTimeInterval(-1), input: 100)
        try await request(now, input: 1_000)
        try await request(now.addingTimeInterval(86_400), input: 10_000)
        let work = try await facts(from: start, until: now).work
        XCTAssertEqual(work?.tokens, 110)
        XCTAssertEqual(work?.days.map(\.tokens), [10, 100])
        XCTAssertEqual(work?.sessions, 2)
    }

    /// Read half a second after a request: it is in the day and in the period. The same just
    /// after midnight, where that request is the new day's first.
    func testAnEndInsideASecondCountsThatSecondInTheDayAndThePeriod() async throws {
        for second in [now, d("2026-06-30T00:00:00Z")] {
            try startOver()
            try await request(second, input: 7)
            let found = try await facts(from: d("2026-06-24T00:00:00Z"), until: second.addingTimeInterval(0.5))
            XCTAssertEqual(found.work?.tokens, 7)
            XCTAssertEqual(found.work?.days, [.init(start: d("2026-06-30T00:00:00Z"), tokens: 7)])
            XCTAssertEqual(found.daysInRange, 7)
        }
    }

    /// At a local midnight the new day is already one of the period's, with nothing in it yet: the
    /// day count and the range before are those of half a second later.
    func testTheReportAtMidnightHasAsManyDaysAsJustAfterIt() async throws {
        let mine = account("personal"), midnight = d("2026-06-30T00:00:00Z")
        for (days, previousStart) in [(7, d("2026-06-17T00:00:00Z")), (30, d("2026-05-02T00:00:00Z"))] {
            for (missing, compared) in [(0.0, true), (1, false)] {
                try startOver()
                try await poll(d("2026-06-29T11:00:00Z"), account: mine)
                try await request(previousStart.addingTimeInterval(missing * 86_400), input: 3, account: mine)
                try await request(d("2026-06-25T09:00:00Z"), input: 50, account: mine)
                try await request(midnight, input: 700, account: mine)
                let at = try await facts(days: days, until: midnight)
                let after = try await facts(days: days, until: midnight.addingTimeInterval(0.5))
                XCTAssertEqual([at.daysInRange, after.daysInRange], [days, days])
                XCTAssertEqual([at.work?.tokens, after.work?.tokens], [50, 750], "the clock's own second is out")
                XCTAssertEqual(at.work?.activeDays, 1)
                let expected = compared ? Facts.Comparison(start: previousStart, previousTokens: 3) : nil
                XCTAssertEqual(at.work?.comparison, expected, "\(days) days, \(missing) missing")
                XCTAssertEqual(after.work?.comparison, expected, "\(days) days, \(missing) missing")
            }
        }
        // The last half second of a day selects no day more.
        let late = try await facts(from: d("2026-06-24T00:00:00Z"), until: midnight.addingTimeInterval(-0.5))
        XCTAssertEqual(late.daysInRange, 6)
    }

    // MARK: The range before

    /// Personal is live and Business worked too: Personal's own figures on both sides, and only
    /// where its records reach the start of the range before.
    func testTheRangeBeforeIsComparedOnlyWhereItIsCovered() async throws {
        let mine = account("personal"), other = account("business")
        let previousStart = d("2026-06-17T00:00:00Z")
        for (oldest, compared) in [(previousStart.addingTimeInterval(9 * 3_600), true),
                                   (previousStart.addingTimeInterval(86_400), false)] {
            try startOver()
            try await poll(d("2026-06-29T10:00:00Z"), account: other)
            try await poll(d("2026-06-29T11:00:00Z"), account: mine)
            try await request(oldest, input: 30, account: mine)
            try await request(d("2026-06-23T23:59:59Z"), input: 4, account: mine)
            try await request(d("2026-06-24T00:00:00Z"), input: 500, account: mine)
            try await request(d("2026-06-10T00:00:00Z"), input: 9_000, account: other)
            try await request(d("2026-06-20T00:00:00Z"), input: 70_000, account: other)
            try await request(d("2026-06-25T00:00:00Z"), input: 80_000, account: other)
            let found = try await facts(days: 7)
            XCTAssertEqual(found.work?.tokens, 500, "Business adds nothing")
            XCTAssertEqual(found.work?.sessions, 1)
            XCTAssertEqual(found.work?.comparison,
                           compared ? .init(start: previousStart, previousTokens: 34) : nil)
            XCTAssertEqual(found.recordsFrom, utc.startOfDay(for: oldest), "nor to where the records start")
        }
    }

    /// With no account known the two ranges can be two accounts'. The totals stay.
    func testNoComparisonWhenTheAccountIsNotKnown() async throws {
        for live in [nil, AccountKey.unidentified] {
            try startOver()
            try await poll(d("2026-06-01T10:00:00Z"), account: live)
            try await request(d("2026-06-02T09:00:00Z"), input: 1, account: account("a"))
            try await request(d("2026-06-18T09:00:00Z"), input: 40, account: account("a"))
            try await request(d("2026-06-25T09:00:00Z"), input: 300, account: account("b"))
            try await request(d("2026-06-26T09:00:00Z"), input: 5)
            let found = try await facts(days: 7)
            XCTAssertEqual(found.recordsFrom, d("2026-06-02T00:00:00Z"), "both ranges are covered")
            XCTAssertEqual(found.work?.tokens, 305)
            XCTAssertNotNil(found.work)
            XCTAssertNil(found.work?.comparison)
        }
    }

    /// Whose work it is: one proven account's, or every session of the tool.
    func testTheWorkSaysWhetherItsAccountIsKnown() async throws {
        for (live, known) in [(nil, false), (AccountKey.unidentified, false), (account("a"), true)] {
            try startOver()
            try await poll(d("2026-06-01T10:00:00Z"), account: live)
            try await request(d("2026-06-25T09:00:00Z"), input: 5, account: live)
            let found = try await facts(days: 7)
            XCTAssertEqual(found.work?.tokens, 5, "\(String(describing: live))")
            XCTAssertEqual(found.ownerKnown, known, "\(String(describing: live))")
        }
        struct Refused: Error {}
        SQLiteStore.historyWorkHookForTesting = { _ in throw Refused() }
        defer { SQLiteStore.historyWorkHookForTesting = nil }
        let unread = try await facts(days: 7)
        XCTAssertTrue(unread.isUnread)
        XCTAssertFalse(unread.ownerKnown)
    }

    func testNoComparisonWhileTheRecordsStartIsNotEstablished() async throws {
        let mine = account("personal")
        try await poll(d("2026-06-29T11:00:00Z"), account: mine)
        try await request(d("2026-04-01T09:00:00Z"), input: 1, account: mine)
        try await request(d("2026-06-25T09:00:00Z"), input: 5, account: mine)
        let known = try await facts(days: 7)
        XCTAssertEqual(known.work?.comparison?.previousTokens, 0, "covered, and no work in it")
        // The same requests and account, with no moment left at which the tool was watched.
        let clock = Int(now.timeIntervalSince1970)
        try await store.withPool { pool in
            try pool.write { db in
                for table in ["quota_series", "weekly_series", "poll_snapshots", "reading_runs"] {
                    try db.execute(sql: "DELETE FROM \(table)")
                }
                try db.execute(sql: "UPDATE known_accounts SET first_seen_at = ?",
                               arguments: [clock])
            }
        }
        let unknown = try await facts(days: 7)
        XCTAssertNil(unknown.recordsFrom)
        XCTAssertEqual(unknown.work?.tokens, 5)
        XCTAssertNil(unknown.work?.comparison)
    }

    /// `12 months` compares with the twelve months before, a day more in a leap year; a number of
    /// days with as many local days, also where a clock change makes them an hour shorter.
    func testTheRangeBeforeIsAsLongAsThePeriod() async throws {
        func previous(from start: String, until end: String, _ zone: String = "UTC") -> Date {
            Facts.Spans(from: d(start), until: d(end), calendar: Self.calendar(zone)).previous.since
        }
        XCTAssertEqual(previous(from: "2025-07-01T00:00:00Z", until: "2026-06-30T12:00:00Z"), d("2024-07-01T00:00:00Z"))
        XCTAssertEqual(previous(from: "2024-07-01T00:00:00Z", until: "2025-06-30T12:00:00Z"), d("2023-07-01T00:00:00Z"))
        XCTAssertEqual(previous(from: "2026-06-24T00:00:00Z", until: "2026-06-30T12:00:00Z"), d("2026-06-17T00:00:00Z"))
        XCTAssertEqual(previous(from: "2026-03-29T22:00:00Z", until: "2026-04-05T10:00:00Z", "Europe/Belgrade"),
                       d("2026-03-22T23:00:00Z"))

        // Watched for two years, so that a year and the one before it are covered.
        let mine = account("personal")
        try await poll(d("2024-06-01T00:00:00Z"), account: mine)
        try await request(d("2024-06-30T23:59:59Z"), input: 1, account: mine)
        try await request(d("2024-07-01T00:00:00Z"), input: 20, account: mine)
        try await request(d("2025-06-30T23:59:59Z"), input: 300, account: mine)
        try await request(d("2025-07-01T00:00:00Z"), input: 4_000, account: mine)
        let found = try await year()
        XCTAssertEqual(found.work?.tokens, 4_000)
        XCTAssertEqual(found.work?.comparison, .init(start: d("2024-07-01T00:00:00Z"), previousTokens: 320))
        XCTAssertTrue(found.isCovered)
    }

    // MARK: Where the records start

    private func assertRecordsStart(_ expected: String?, _ message: String, line: UInt = #line) async throws {
        let periods = [try await facts(days: 7), try await facts(days: 30), try await year()]
        XCTAssertEqual(periods.map(\.recordsFrom), Array(repeating: expected.map(d), count: 3), message, line: line)
    }

    func testRecordsStartAtTheOldestRequestButNoEarlierThanTheFirstSweepReaches() async throws {
        let mine = account("personal")
        try await poll(d("2026-06-20T15:00:00Z"), account: mine)
        try await request(d("2026-04-02T18:00:00Z"), input: 0, account: mine)
        try await assertRecordsStart("2026-04-02T00:00:00Z", "the oldest request's day")
        // 90 days before the first poll: 22 March, 15:00.
        try await request(d("2025-11-05T18:00:00Z"), account: mine)
        try await assertRecordsStart("2026-03-22T00:00:00Z", "the sweep's reach")
    }

    /// Requests at and after the report time start nothing.
    func testARequestAfterTheClockStartsNoRecords() async throws {
        let mine = account("personal")
        try await poll(d("2026-06-20T15:00:00Z"), account: mine)
        try await request(now, account: mine)
        try await assertRecordsStart(nil, "nothing before the clock")
    }

    /// Another account's older session does not move the date, nor its first poll. Sessions that
    /// name no account move it for the first identified account, once its owner pass is done.
    func testRecordsStartIsOfTheSessionsShown() async throws {
        let first = account("first"), second = account("second")
        try await poll(d("2026-06-01T10:00:00Z"), account: first)
        try await poll(d("2026-06-15T10:00:00Z"), account: second)
        try await request(d("2026-04-10T10:00:00Z"))
        try await request(d("2026-04-20T10:00:00Z"), account: first)
        try await request(d("2026-05-20T10:00:00Z"), account: second)
        try await assertRecordsStart("2026-05-20T00:00:00Z", "the second account's own")
        try await poll(d("2026-06-16T10:00:00Z"), account: first)
        try await assertRecordsStart("2026-04-20T00:00:00Z", "before the owner pass, its own")
        try await ownerPassDone()
        try await assertRecordsStart("2026-04-10T00:00:00Z", "with the sessions that name no account")
        try await poll(d("2026-06-17T10:00:00Z"), account: second)
        try await assertRecordsStart("2026-05-20T00:00:00Z", "never the second's")
    }

    /// The reach is the tool's: a first poll on another account counts. It does not count for the
    /// other tool.
    func testTheReachIsFromTheToolsFirstWatchingOnAnyAccount() async throws {
        let first = account("first"), second = account("second")
        try await poll(d("2026-02-01T10:00:00Z"), .codex, account: account("first", .codex))
        try await poll(d("2026-06-10T10:00:00Z"), account: first)
        try await poll(d("2026-06-28T10:00:00Z"), account: second)
        try await request(d("2025-11-05T18:00:00Z"), account: second)
        try await assertRecordsStart("2026-03-12T00:00:00Z", "90 days before the first account's poll")
    }

    private func count(_ table: String) async throws -> Int {
        try await store.withPool { pool in
            try pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)") ?? 0 }
        }
    }

    /// Two first polls at 00:10 and 00:20 local time, in a zone where the hour that holds them
    /// begins on the day before. The date is the same from the one poll, with the second, and once
    /// the cleanup has folded both into that hour; also where they named no account.
    func testTheFirstWatchedDaySurvivesTheCleanup() async throws {
        let kolkata = Self.calendar("Asia/Kolkata")
        for owner in [account("personal"), nil] {
            try startOver()
            func recordsFrom() async throws -> Date? {
                try await facts(days: 7, calendar: kolkata).recordsFrom
            }
            // 90 days before 11 June, 00:10 in Kolkata: 13 March there, which begins 18:30 UTC.
            let expected = d("2026-03-12T18:30:00Z")
            try await request(d("2025-11-05T18:00:00Z"), account: owner)
            try await poll(d("2026-06-10T18:40:00Z"), account: owner)
            let one = try await recordsFrom()
            XCTAssertEqual(one, expected, "one poll, no cleanup")
            try await poll(d("2026-06-10T18:50:00Z"), account: owner)
            try await poll(d("2026-06-28T10:00:00Z"), account: account("personal"))
            try await ownerPassDone()
            try await store.runRetentionCleanup()
            let left = try await count("poll_snapshots"), hours = try await count("history_rollups")
            XCTAssertEqual([left, hours], [1, 1], "both first polls are in one hour")
            let after = try await recordsFrom()
            XCTAssertEqual(after, expected, "after the cleanup")
        }
    }

    /// Two first polls at 23:50 and 00:10 in Kolkata, of one UTC hour. The first had a model's
    /// limit and no main window, so once the hour is folded only the model's row has its time.
    func testAFirstPollWithOnlyAModelsLimitKeepsItsDayThroughTheCleanup() async throws {
        let kolkata = Self.calendar("Asia/Kolkata"), first = d("2026-06-10T18:20:00Z")
        try await request(d("2025-11-05T18:00:00Z"))
        try await store.writePoll(snapshot: QuotaSnapshot(
            tool: .claude, primaryUsedPct: nil, primaryResetsAt: nil, primaryWindowSeconds: nil,
            secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: false,
            additionalRateLimits: [AdditionalRateLimit(
                id: "model-a", name: "model-a", usedPercent: 5, resetsAt: first.addingTimeInterval(3_600),
                primaryWindowSeconds: 18_000)],
            accountKey: nil), now: first)
        try await poll(d("2026-06-10T18:40:00Z"), account: nil)
        try await poll(d("2026-06-28T10:00:00Z"), account: account("personal"))
        try await ownerPassDone()
        // 90 days before 10 June in Kolkata: 12 March there.
        let expected = d("2026-03-11T18:30:00Z")
        let before = try await facts(days: 7, calendar: kolkata).recordsFrom
        XCTAssertEqual(before, expected)
        try await store.runRetentionCleanup()
        let left = try await count("poll_snapshots"), hours = try await count("history_rollups")
        XCTAssertEqual([left, hours], [1, 1], "both first polls are in one hour")
        let after = try await facts(days: 7, calendar: kolkata).recordsFrom
        XCTAssertEqual(after, expected, "after the cleanup")
    }

    /// An hour's summary alone, from before the other records existed: its last poll counts.
    func testAnHourAloneCountsByItsLastPoll() async throws {
        let hour = Int(d("2026-06-10T18:00:00Z").timeIntervalSince1970)
        try await store.withPool { pool in
            try pool.write {
                try $0.execute(sql: """
                    INSERT INTO history_rollups (tool, hour_start, snapshot_count, last_polled_at, account_key)
                    VALUES ('claude', ?, 2, ?, NULL)
                    """, arguments: [hour, hour + 50 * 60])
            }
        }
        try await request(d("2025-11-05T18:00:00Z"))
        let found = try await facts(days: 7, calendar: Self.calendar("Asia/Kolkata"))
        XCTAssertEqual(found.recordsFrom, d("2026-03-12T18:30:00Z"))
    }

    func testCoveredFollowsTheRecordsStart() async throws {
        try await request(d("2026-06-01T10:00:00Z"))
        for (found, covered) in [(try await facts(days: 7), true), (try await facts(days: 30), true),
                                 (try await facts(days: 31), false), (try await year(), false)] {
            XCTAssertNil(found.recordsFrom, "the tool was never watched")
            XCTAssertEqual(found.isCovered, covered, "\(found.daysInRange) days")
        }
        // Watched: the records start on 1 June, the first day of the 30.
        try await poll(d("2026-06-20T10:00:00Z"), account: nil)
        for (found, covered) in [(try await facts(days: 30), true), (try await facts(days: 31), false)] {
            XCTAssertEqual(found.recordsFrom, d("2026-06-01T00:00:00Z"))
            XCTAssertEqual(found.isCovered, covered, "\(found.daysInRange) days")
        }
    }

    // MARK: Projects, models, value

    private func worked() async throws {
        let day = d("2026-06-25T09:00:00Z")
        // Alone, the repository and its worktree are the smallest rows; together the largest.
        try await request(day, input: 260, project: "/work/repo")
        try await request(day, input: 250, model: "model-b", project: "/private/tmp/tree", root: "/work/repo")
        try await request(day, input: 400, model: nil, project: nil)
        try await request(day, input: 300, model: "model-b", project: "/work/b")
        try await request(day, input: 270, model: "model-c", project: "/work/c")
    }

    func testTopRowsAreRankedAfterGrouping() async throws {
        try await worked()
        let found = try await facts(days: 7)
        let work = try XCTUnwrap(found.work)
        XCTAssertEqual(work.topProjects, [.init(name: "/work/repo", tokens: 510), .init(name: nil, tokens: 400),
                                          .init(name: "/work/b", tokens: 300)])
        XCTAssertEqual(work.topModels, [.init(name: "model-b", tokens: 550), .init(name: nil, tokens: 400)])
    }

    func testEqualModelsAreRankedByNameWithTheUnknownOneLast() async throws {
        for model in [nil, "model-b", "model-a"] {
            try await request(d("2026-06-25T09:00:00Z"), model: model)
        }
        let work = try await facts(days: 7).work
        XCTAssertEqual(work?.topModels.map(\.name), ["model-a", "model-b"])
    }

    /// The popover's report of the same dates and sessions says the same.
    func testTheFiguresAreThePopoversOwn() async throws {
        let mine = account("personal")
        try await poll(d("2026-06-20T10:00:00Z"), account: mine)
        try await ownerPassDone()
        try await worked()
        try await request(d("2026-06-26T09:00:00Z"), input: 11, output: 7, write: 5, read: 3, account: mine)
        try await request(d("2026-06-26T09:00:00Z"), input: 9_999, account: account("business"))
        let start = d("2026-06-24T00:00:00Z")
        let found = try await facts(from: start, until: now)
        let work = try XCTUnwrap(found.work)
        let report = try await DailyLocalReportReader(store: store, valueEngine: try await engine()).report(
            tool: .claude, period: .thisWeek, interval: DateInterval(start: start, end: now), readAt: now,
            account: mine, owner: .withUnowned(mine))
        XCTAssertEqual(work.tokens, 1_506)
        XCTAssertEqual(work.tokens, report.totalTokens)
        XCTAssertEqual(work.sessions, report.sessionCount)
        XCTAssertEqual(work.value, report.value)
        XCTAssertEqual(work.topProjects, report.projects.prefix(3).map { .init(name: $0.name, tokens: $0.tokens) })
    }

    /// One small model with no price of its own marks the whole value, though neither list names it.
    func testAFallbackPriceMarksTheValue() async throws {
        let day = d("2026-06-25T09:00:00Z")
        try await request(day, input: 1_000_000)
        let exact = try await facts(days: 7).work
        XCTAssertEqual(exact?.value ?? 0, 2, accuracy: 1e-9)
        XCTAssertEqual(exact?.valueIsApproximate, false)
        // A line with no tokens of an unknown model is no part of the value.
        try await request(day, input: 0, model: "model-zero")
        let still = try await facts(days: 7).work
        XCTAssertEqual(still?.valueIsApproximate, false)

        // Two priced models hold both rows; then a small unpriced one, third in its list and
        // fourth in the projects', turns the mark on and moves nothing else.
        try startOver()
        for i in 0..<3 { try await request(day, input: 1_000, project: "/work/\(i)") }
        try await request(day, input: 500, model: "exact-second")
        let priced = try await facts(days: 7)
        XCTAssertEqual(priced.work?.valueIsApproximate, false)
        XCTAssertEqual(priced.work?.topModels.map(\.name), ["exact-model", "exact-second"])
        try await request(day, input: 10, model: "model-hidden", project: "/work/small")
        let hidden = try await facts(days: 7)
        XCTAssertEqual(hidden.work?.valueIsApproximate, true)
        XCTAssertEqual(hidden.work?.topModels, priced.work?.topModels)
        XCTAssertEqual(hidden.work?.topProjects, priced.work?.topProjects)
    }

    // MARK: Two tools, no work, a failed read

    /// Each tool's own count: Claude's cache columns are tokens beside the input, Codex's cached
    /// ones a part of it. Nothing adds the two up.
    func testEachToolHasItsOwnFigures() async throws {
        try await request(d("2026-06-25T09:00:00Z"), .claude, input: 1, output: 2, write: 30, read: 400)
        try await request(d("2026-06-26T09:00:00Z"), .claude, input: 1)
        try await request(d("2026-06-26T09:00:00Z"), .codex, input: 5_000, output: 60, read: 4_000)
        let found = try await all(from: d("2026-06-24T00:00:00Z"), until: now)
        XCTAssertEqual(found.map(\.tool), Tool.allCases)
        let claude = try XCTUnwrap(found.first { $0.tool == .claude }?.work)
        let codex = try XCTUnwrap(found.first { $0.tool == .codex }?.work)
        XCTAssertEqual(claude.tokens, 434)
        XCTAssertEqual(codex.tokens, 5_060)
        XCTAssertEqual(claude.days, [.init(start: d("2026-06-25T00:00:00Z"), tokens: 433),
                                     .init(start: d("2026-06-26T00:00:00Z"), tokens: 1)])
        XCTAssertEqual(codex.days, [.init(start: d("2026-06-26T00:00:00Z"), tokens: 5_060)])
        XCTAssertEqual([claude.sessions, codex.sessions], [2, 1])
    }

    /// The range before counts by the same rule.
    func testTheRangeBeforeCountsByTheToolsRule() async throws {
        for (tool, tokens) in [(Tool.claude, 433), (.codex, 3)] {
            let mine = account("personal", tool)
            try await poll(d("2026-06-01T10:00:00Z"), tool, account: mine)
            try await request(d("2026-06-01T09:00:00Z"), tool, account: mine)
            try await request(d("2026-06-18T09:00:00Z"), tool, input: 1, output: 2, write: 30, read: 400, account: mine)
            try await request(d("2026-06-25T09:00:00Z"), tool, account: mine)
            let found = try await facts(tool, days: 7)
            XCTAssertEqual(found.work?.comparison?.previousTokens, tokens, "\(tool)")
        }
    }

    func testAToolWithNoWorkHasNoRowAndKeepsItsRecordsStart() async throws {
        let mine = account("personal")
        try await poll(d("2026-06-01T10:00:00Z"), account: mine)
        try await request(d("2026-06-02T09:00:00Z"), account: mine)
        let quiet = try await facts(days: 7)
        XCTAssertNil(quiet.work)
        XCTAssertEqual(quiet.recordsFrom, d("2026-06-02T00:00:00Z"))
        XCTAssertFalse(quiet.isUnread)
        let never = try await facts(.codex, days: 7)
        XCTAssertNil(never.work)
        XCTAssertNil(never.recordsFrom)
        XCTAssertFalse(never.isUnread)
    }

    /// Whichever part fails, nothing of the tool is said, and it is not "none".
    func testAFailedReadIsUnread() async throws {
        struct Refused: Error {}
        try await request(d("2026-06-25T09:00:00Z"))
        for part in SQLiteStore.HistoryWorkPart.allCases {
            SQLiteStore.historyWorkHookForTesting = { if $0 == part { throw Refused() } }
            let found = try await facts(days: 7)
            XCTAssertTrue(found.isUnread, "\(part)")
            XCTAssertNil(found.work, "\(part)")
            XCTAssertNil(found.recordsFrom, "\(part)")
            XCTAssertFalse(found.isCovered, "\(part)")
        }
        SQLiteStore.historyWorkHookForTesting = nil
        let read = try await facts(days: 7)
        XCTAssertFalse(read.isUnread)
        XCTAssertEqual(read.work?.tokens, 100)
    }

    // MARK: One moment

    /// The backfill stores old requests while the facts are being read: before each part in turn
    /// another connection adds one to a day of the period, one to the range before and one older
    /// than all. Every figure is still of the moment the read began.
    func testEveryFigureIsOfOneMoment() async throws {
        let mine = account("personal")
        try await poll(d("2026-06-01T10:00:00Z"), account: mine)
        try await request(d("2026-06-10T09:00:00Z"), input: 1, account: mine)
        try await request(d("2026-06-18T09:00:00Z"), input: 20, account: mine)
        let session = try await request(d("2026-06-25T09:00:00Z"), input: 300, account: mine)
        // One tool alone: the hook writes once, and no other tool's read can meet it.
        let reader = HistoryReportReader(store: store, valueEngine: try await engine())
        let start = d("2026-06-24T00:00:00Z"), end = now, calendar = utc
        func read() async -> Facts { await reader.workFacts(tool: .claude, from: start, until: end, calendar: calendar) }
        let before = await read()
        XCTAssertEqual(before.work?.tokens, 300)
        XCTAssertEqual(before.work?.comparison?.previousTokens, 20)

        let backfill = try DatabaseQueue(path: dbPath)
        let times = ["2026-05-01T09:00:00Z", "2026-06-19T09:00:00Z", "2026-06-25T10:00:00Z"]
            .map { Int(d($0).timeIntervalSince1970) }
        // The first part's own read opens the snapshot, so the writes start with the second.
        for part in SQLiteStore.HistoryWorkPart.allCases where part != .owner {
            let known = await read()
            SQLiteStore.historyWorkHookForTesting = { reached in
                guard reached == part else { return }
                try backfill.write { db in
                    for time in times {
                        try db.execute(sql: """
                            INSERT INTO local_usage_events
                                (session_id, tool, dedup_key, recorded_at, input_tokens, output_tokens,
                                 cache_creation_tokens, cache_read_tokens)
                            VALUES (?, 'claude', ?, ?, 5000, 0, 0, 0)
                            """, arguments: [session, "late-\(part)-\(time)", time])
                    }
                }
            }
            let during = await read()
            XCTAssertFalse(during.isUnread, "\(part)")
            XCTAssertEqual(during, known, "written before \(part)")
            SQLiteStore.historyWorkHookForTesting = nil
        }
        let after = await read()
        XCTAssertEqual(after.work?.tokens, 300 + 4 * 5_000)
        XCTAssertEqual(after.work?.busiestDay?.tokens, 300 + 4 * 5_000)
        XCTAssertEqual(after.work?.comparison?.previousTokens, 20 + 4 * 5_000)
        XCTAssertEqual(after.recordsFrom, d("2026-05-01T00:00:00Z"))
    }
}
