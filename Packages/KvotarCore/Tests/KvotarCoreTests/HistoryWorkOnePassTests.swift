import XCTest
@testable import KvotarCore

/// History's work read in one pass (`SQLiteStore.readHistoryWork`) gives what the step B read,
/// one query per day and the popover's four passes (`readHistoryWorkByDays`), gives: the same
/// read and the same `HistoryWorkFacts`, for every period, owner and zone below. Every request,
/// folder and account is invented.
final class HistoryWorkOnePassTests: XCTestCase {

    private var dbPath: String!
    private var store: SQLiteStore!
    private var requests = 0

    override func setUpWithError() throws {
        dbPath = NSTemporaryDirectory().appending("kvotar-work-one-pass-\(UUID().uuidString).db")
        store = try SQLiteStore(path: dbPath)
    }

    override func tearDown() {
        SQLiteStore.localEventQueryHookForTesting = nil
        store = nil
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + s) }
    }

    private func startOver() throws {
        tearDown()
        try setUpWithError()
    }

    // MARK: Fixtures

    private static func calendar(_ zone: String) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }
    private func d(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    /// Five days after the clocks went forward in Belgrade.
    private var now: Date { d("2026-04-02T12:00:00Z") }

    private func account(_ name: String) -> AccountKey {
        .identified(tool: .claude, userId: "user-synthetic-\(name)", workspaceId: "workspace-synthetic-\(name)")
    }

    private func request(_ at: Date, input: Int = 100, output: Int = 10, read: Int = 0,
                         model: String? = "exact-model", project: String? = "/work/a", root: String? = nil,
                         session: String, account: AccountKey?) async throws {
        requests += 1
        var event = TokenEvent(tool: .claude, sessionId: session, project: project, model: model,
                               surfaceBucket: "CLI", startedAt: at, inputTokens: input, outputTokens: output,
                               cacheCreationTokens: 0, cacheReadTokens: read, recordedAt: at,
                               dedupKey: "request-\(requests)")
        event.accountKey = account
        event.projectRoot = root
        try await store.writeTokenEvents([event])
    }

    private func poll(_ at: Date, account: AccountKey?) async throws {
        try await store.writePoll(snapshot: QuotaSnapshot(
            tool: .claude, primaryUsedPct: 10, primaryResetsAt: at.addingTimeInterval(3_600),
            primaryWindowSeconds: 18_000, secondaryUsedPct: nil, secondaryResetsAt: nil,
            rateLimitReached: false, accountKey: account), now: at)
    }

    /// Requests of two accounts and of none, over a year: a session across a midnight, one over
    /// three days, days with nothing, a request with no tokens, a model priced at the fallback, a
    /// worktree folder, and a request on each side of Belgrade's clock change.
    private func seed() async throws {
        let mine = account("personal"), other = account("business")
        // Across midnight in UTC and in Belgrade.
        try await request(d("2026-03-31T21:30:00Z"), input: 7, session: "s-night", account: mine)
        try await request(d("2026-03-31T22:30:00Z"), input: 11, session: "s-night", account: mine)
        try await request(d("2026-04-01T00:30:00Z"), input: 13, session: "s-night", account: mine)
        // One session over three days, two models, one priced at the fallback.
        for (i, at) in ["2026-03-20T09:00:00Z", "2026-03-21T09:00:00Z", "2026-03-22T09:00:00Z"].enumerated() {
            try await request(d(at), input: 1_000 + i, read: 50, model: i == 1 ? "unpriced-model" : "exact-model",
                              project: "/work/b", session: "s-long", account: mine)
        }
        // Both sides of the clock change (Belgrade 2026-03-29 02:00 → 03:00).
        try await request(d("2026-03-28T23:30:00Z"), input: 17, session: "s-change", account: mine)
        try await request(d("2026-03-29T00:30:00Z"), input: 19, session: "s-change", account: mine)
        try await request(d("2026-03-29T22:30:00Z"), input: 23, session: "s-change", account: mine)
        // A worktree session.
        try await request(d("2026-03-25T10:00:00Z"), input: 29, project: "/work/a-worktree", root: "/work/a",
                          session: "s-worktree", account: mine)
        // A request with no tokens in a session of its own.
        try await request(d("2026-03-26T10:00:00Z"), input: 0, output: 0, session: "s-empty", account: mine)
        // No account named.
        try await request(d("2026-03-27T10:00:00Z"), input: 31, session: "s-unowned", account: nil)
        try await request(d("2025-12-01T10:00:00Z"), input: 37, session: "s-unowned-old", account: nil)
        // The other account.
        try await request(d("2026-03-30T10:00:00Z"), input: 41, session: "s-other", account: other)
        try await request(d("2025-09-10T10:00:00Z"), input: 43, session: "s-other-old", account: other)
        // Older work of mine, for 12 months and the range before.
        for month in 1...11 {
            let at = d("2025-04-15T10:00:00Z").addingTimeInterval(Double(month) * 30 * 86_400)
            try await request(at, input: 100 * month, model: month % 2 == 0 ? nil : "exact-model",
                              project: month % 3 == 0 ? nil : "/work/c", session: "s-month-\(month)", account: mine)
        }
        try await request(d("2025-03-01T10:00:00Z"), input: 47, session: "s-before", account: mine)
    }

    private func engine() async throws -> EstimatedValueEngine {
        let price = ModelPricing(inputPerMtok: 2, outputPerMtok: 8, cacheCreationPerMtok: 1, cacheReadPerMtok: 1)
        let table = PricingTable(version: "1.0.0", updated: "2026-06-08", models: ["exact-model": price],
                                 fallback: ["claude": ModelPricing(inputPerMtok: 3, outputPerMtok: 9,
                                                                   cacheCreationPerMtok: 1, cacheReadPerMtok: 1)])
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("work-one-pass-pricing-\(UUID().uuidString).bundle")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: dir.appendingPathComponent("pricing.json"))
        let engine = EstimatedValueEngine(store: store, bundle: try XCTUnwrap(Bundle(url: dir)))
        await engine.loadPricingTable()
        return engine
    }

    /// The facts of `read`, as `HistoryReportReader.workFacts` builds them.
    private func facts(_ read: SQLiteStore.HistoryWorkRead, from start: Date, spans: HistoryWorkFacts.Spans,
                       calendar: Calendar, engine: EstimatedValueEngine) async -> HistoryWorkFacts {
        let report = await DailyLocalReportReader.fold(
            tool: .claude, read: read.cells, population: DateInterval(start: start, end: max(start, now)),
            valueEngine: engine)
        var approximate = false
        for model in Set(report.projects.flatMap(\.models).map(\.model)) where !approximate {
            approximate = await engine.isPricedAtFallback(model: model, tool: .claude)
        }
        return HistoryWorkFacts.build(tool: .claude, from: start, until: now, spans: spans, calendar: calendar,
                                      read: read, report: report, approximate: approximate)
    }

    private func sorted(_ rows: [SQLiteStore.DailyProjectModelRow]) -> [SQLiteStore.DailyProjectModelRow] {
        rows.sorted { ($0.project ?? "", $0.totals.model ?? "") < ($1.project ?? "", $1.totals.model ?? "") }
    }

    private func start(days: Int?, calendar: Calendar) -> Date {
        guard let days else { return HistoryLimitFacts.longestRangeStart(until: now, calendar: calendar) }
        return calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: now))!
    }

    // MARK: The two reads agree

    func testTheOnePassReadGivesTheStepBReadForEveryPeriodOwnerAndZone() async throws {
        let mine = account("personal"), other = account("business")
        // No account known; the first account with its owner pass done (sessions with no account
        // too); the second account (its own sessions only).
        let owners: [(String, (SQLiteStore) async throws -> Void)] = [
            ("no account", { _ in }),
            ("first account, pass done", { store in
                try await self.poll(self.d("2026-03-01T10:00:00Z"), account: mine)
                try await store.writeSetting(key: SQLiteStore.sessionOwnerPassKey(tool: .claude), value: "1")
            }),
            ("second account", { _ in
                try await self.poll(self.d("2026-03-01T10:00:00Z"), account: mine)
                try await self.poll(self.d("2026-03-02T10:00:00Z"), account: other)
            }),
            ("first account again, pass not done", { _ in
                try await self.poll(self.d("2026-03-01T10:00:00Z"), account: other)
                try await self.poll(self.d("2026-03-02T10:00:00Z"), account: mine)
            }),
        ]
        var compared = 0
        for (name, setUp) in owners {
            try startOver()
            try await seed()
            try await setUp(store)
            let engine = try await engine()
            for zone in ["UTC", "Europe/Belgrade"] {
                let calendar = Self.calendar(zone)
                for days in [7, 30, nil] as [Int?] {
                    let from = start(days: days, calendar: calendar)
                    let spans = HistoryWorkFacts.Spans(from: from, until: now, calendar: calendar)
                    let note = "\(name), \(zone), \(days.map { "\($0) days" } ?? "12 months")"
                    let one = try await store.readHistoryWork(tool: .claude, period: spans.period, days: spans.days,
                                                              previous: spans.previous)
                    let byDays = try await store.readHistoryWorkByDays(tool: .claude, period: spans.period,
                                                                       days: spans.days, previous: spans.previous)
                    XCTAssertEqual(one.owner, byDays.owner, note)
                    XCTAssertEqual(one.oldestRequest, byDays.oldestRequest, note)
                    XCTAssertEqual(one.firstWatched, byDays.firstWatched, note)
                    XCTAssertEqual(sorted(one.cells.rows), sorted(byDays.cells.rows), note)
                    XCTAssertEqual(one.cells.sessionCount, byDays.cells.sessionCount, note)
                    XCTAssertEqual(one.days, byDays.days, note)
                    XCTAssertEqual(one.previous, byDays.previous, note)
                    XCTAssertTrue(one.cells.surfaces.isEmpty, "History reads no surface split")

                    let oneFacts = await facts(one, from: from, spans: spans, calendar: calendar, engine: engine)
                    let byDaysFacts = await facts(byDays, from: from, spans: spans, calendar: calendar, engine: engine)
                    XCTAssertEqual(oneFacts, byDaysFacts, note)
                    let shipped = await HistoryReportReader(store: store, valueEngine: engine)
                        .workFacts(tool: .claude, from: from, until: now, calendar: calendar)
                    XCTAssertEqual(shipped, oneFacts, note)
                    XCTAssertGreaterThan(oneFacts.work?.tokens ?? 0, 0, note)
                    compared += 1
                }
            }
        }
        XCTAssertEqual(compared, 24)
    }

    /// The fixture holds what it says: a day with nothing, a session across midnight counted once,
    /// a fallback price, and the request with no tokens counted in no session.
    func testTheFixtureHoldsItsCases() async throws {
        try await seed()
        let engine = try await engine()
        let calendar = Self.calendar("Europe/Belgrade")
        let from = start(days: 30, calendar: calendar)
        let spans = HistoryWorkFacts.Spans(from: from, until: now, calendar: calendar)
        let read = try await store.readHistoryWork(tool: .claude, period: spans.period, days: spans.days,
                                                   previous: spans.previous)
        let found = await facts(read, from: from, spans: spans, calendar: calendar, engine: engine)
        let work = try XCTUnwrap(found.work)
        XCTAssertLessThan(work.days.count, found.daysInRange, "days with nothing")
        XCTAssertTrue(work.valueIsApproximate)
        XCTAssertEqual(work.sessions, 7, "night, long, change, worktree, unowned, other, month-11; not the empty one")
        XCTAssertEqual(read.days.count, found.daysInRange)
    }

    // MARK: One pass

    /// Codex's requests, and Claude's with part of their cache writes kept for an hour: the one
    /// pass gives what the step B read gives, the one-hour amounts included, for every period and
    /// zone. No account is known, as on a fresh install.
    func testTheOnePassReadAgreesForCodexAndOneHourCacheWrites() async throws {
        var n = 0
        func event(_ tool: Tool, _ iso: String, input: Int, write: Int = 0, hour: Int? = nil,
                   model: String, session: String) -> TokenEvent {
            n += 1
            return TokenEvent(tool: tool, sessionId: session, project: "/work/\(tool.rawValue)", model: model,
                              surfaceBucket: "CLI", startedAt: d(iso), inputTokens: input, outputTokens: 5,
                              cacheCreationTokens: write, cacheCreation1hTokens: hour, cacheReadTokens: 3,
                              recordedAt: d(iso), dedupKey: "mixed-\(n)")
        }
        var events: [TokenEvent] = []
        for (i, iso) in ["2026-03-28T23:30:00Z", "2026-03-29T00:30:00Z", "2026-03-31T21:30:00Z",
                         "2026-04-01T09:00:00Z", "2026-02-10T10:00:00Z", "2025-08-01T10:00:00Z",
                         "2025-03-01T10:00:00Z"].enumerated() {
            events.append(event(.codex, iso, input: 200 + i, model: i % 2 == 0 ? "codex-model-a" : "codex-model-b",
                                session: "codex-\(i / 2)"))
            events.append(event(.claude, iso, input: 300 + i, write: 1_000 + i, hour: i % 3 == 0 ? nil : 400 + i,
                                model: "exact-model", session: "claude-\(i / 2)"))
        }
        try await store.writeTokenEvents(events)
        var compared = 0
        for tool in [Tool.codex, .claude] {
            for zone in ["UTC", "Europe/Belgrade"] {
                let calendar = Self.calendar(zone)
                for days in [7, 30, nil] as [Int?] {
                    let spans = HistoryWorkFacts.Spans(from: start(days: days, calendar: calendar), until: now,
                                                       calendar: calendar)
                    let note = "\(tool.rawValue), \(zone), \(days.map { "\($0) days" } ?? "12 months")"
                    let one = try await store.readHistoryWork(tool: tool, period: spans.period, days: spans.days,
                                                              previous: spans.previous)
                    let byDays = try await store.readHistoryWorkByDays(tool: tool, period: spans.period,
                                                                       days: spans.days, previous: spans.previous)
                    XCTAssertEqual(one.oldestRequest, byDays.oldestRequest, note)
                    XCTAssertEqual(sorted(one.cells.rows), sorted(byDays.cells.rows), note)
                    XCTAssertEqual(one.cells.sessionCount, byDays.cells.sessionCount, note)
                    XCTAssertEqual(one.days, byDays.days, note)
                    XCTAssertEqual(one.previous, byDays.previous, note)
                    XCTAssertGreaterThan(one.cells.rows.count, 0, note)
                    if tool == .claude {
                        let hour = one.cells.rows.map(\.totals.cacheCreation1hTokens).reduce(0, +)
                        XCTAssertGreaterThan(hour, 0, "\(note): one-hour writes are read")
                        XCTAssertEqual(one.days.map(\.cacheCreation1hTokens).reduce(0, +), hour, note)
                    }
                    compared += 1
                }
            }
        }
        XCTAssertEqual(compared, 12)
    }

    /// The queries over the stored requests, counted where they run: one for where the records
    /// start, one grouped pass over the period, and one sum of the range before it; never one per
    /// day, whatever the period's length.
    func testTheWorkReadRunsOneGroupedQueryPerPeriod() async throws {
        try await seed()
        let calendar = Self.calendar("UTC")
        for days in [7, 30, nil] as [Int?] {
            let from = start(days: days, calendar: calendar)
            let spans = HistoryWorkFacts.Spans(from: from, until: now, calendar: calendar)
            let queries = Queries()
            SQLiteStore.localEventQueryHookForTesting = { queries.add($0) }
            _ = try await store.readHistoryWork(tool: .claude, period: spans.period, days: spans.days,
                                                previous: spans.previous)
            SQLiteStore.localEventQueryHookForTesting = nil
            let seconds = { (date: Date) in Int(date.timeIntervalSince1970) }
            XCTAssertEqual(queries.all.map(\.kind), [.oldest, .grouped, .sum], "\(days ?? 365) days")
            XCTAssertEqual(queries.all.dropFirst().first, .init(kind: .grouped, since: seconds(spans.period.since),
                                                                until: seconds(spans.period.until)))
            XCTAssertEqual(queries.all.last, .init(kind: .sum, since: seconds(spans.previous.since),
                                                   until: seconds(spans.previous.until)), "the range before")
        }
    }
}

private final class Queries: @unchecked Sendable {
    private let lock = NSLock()
    private var queries: [SQLiteStore.LocalEventQuery] = []
    func add(_ query: SQLiteStore.LocalEventQuery) { lock.lock(); queries.append(query); lock.unlock() }
    var all: [SQLiteStore.LocalEventQuery] { lock.lock(); defer { lock.unlock() }; return queries }
}
