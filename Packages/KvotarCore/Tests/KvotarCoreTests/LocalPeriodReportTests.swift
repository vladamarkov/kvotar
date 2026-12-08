import XCTest
@testable import KvotarCore

/// The local report for any period (docs/spec/usage-breakdown.md, "By project" and "Weeks and
/// their two ends"): one half-open read from the period's start to its end, the weeks from the
/// record of weekly windows or the live reading, five project rows and the newest project's true
/// rank. Every figure, date and folder here is invented.
final class LocalPeriodReportTests: XCTestCase {

    private var dbPath: String!

    override func setUp() {
        super.setUp()
        dbPath = NSTemporaryDirectory().appending("kvotar-period-test-\(UUID().uuidString).db")
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbPath + suffix)
        }
        dbPath = nil
        super.tearDown()
    }

    // MARK: - Fixtures

    private let week: TimeInterval = 604_800
    private let alice = AccountKey(rawValue: String(repeating: "a1", count: 32))
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func d(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    /// Week A ends on Tue 10 Nov at 09:00; its fallback start is Tue 3 Nov at 09:00.
    private var resetA: Date { d("2026-11-10T09:00:00Z") }

    private func pricingBundle() throws -> Bundle {
        let table = PricingTable(
            version: "1.0.0", updated: "2026-11-01",
            models: ["claude-fable-5-1": ModelPricing(inputPerMtok: 5.00, outputPerMtok: 25.00,
                                                      cacheCreationPerMtok: 6.25,
                                                      cacheReadPerMtok: 0.125)],
            fallback: ["claude": ModelPricing(inputPerMtok: 3.00, outputPerMtok: 15.00,
                                              cacheCreationPerMtok: 3.75, cacheReadPerMtok: 0.30)]
        )
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("period-pricing-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: dir.appendingPathComponent("pricing.json"))
        return try XCTUnwrap(Bundle(url: dir))
    }

    private func request(_ key: String, at: Date, project: String? = "/u/proj-a",
                         session: String? = nil, input: Int = 1_000, output: Int = 100,
                         account: AccountKey? = nil) -> TokenEvent {
        var event = TokenEvent(tool: .claude, sessionId: session ?? key, project: project,
                               model: "claude-fable-5-1", surfaceBucket: "Claude Code",
                               startedAt: at, inputTokens: input, outputTokens: output,
                               cacheCreationTokens: 0, cacheReadTokens: 0, recordedAt: at,
                               dedupKey: key)
        event.accountKey = account
        return event
    }

    private func makeStore(_ events: [TokenEvent]) async throws -> SQLiteStore {
        let store = try SQLiteStore(path: dbPath)
        if !events.isEmpty { try await store.writeTokenEvents(events) }
        return store
    }

    private func reader(_ store: SQLiteStore) async throws -> DailyLocalReportReader {
        let value = EstimatedValueEngine(store: store, bundle: try pricingBundle())
        await value.loadPricingTable()
        return DailyLocalReportReader(store: store, valueEngine: value)
    }

    private func read(_ store: SQLiteStore, period: LocalReportPeriod, interval: DateInterval,
                      readAt: Date? = nil) async throws -> DailyLocalReport {
        try await reader(store).report(tool: .claude, period: period, interval: interval,
                                       readAt: readAt ?? interval.end, account: nil, owner: nil)
    }

    /// A Claude reading as the adapter builds it: a weekly secondary with no width.
    private func claude(_ account: AccountKey?, reset: Date,
                        split: WeeklySplit? = nil) -> QuotaSnapshot {
        QuotaSnapshot(tool: .claude, primaryUsedPct: 12,
                      primaryResetsAt: reset.addingTimeInterval(-6 * 86_400),
                      primaryWindowSeconds: 18_000, secondaryUsedPct: 30,
                      secondaryResetsAt: reset, rateLimitReached: false, accountKey: account,
                      weeklySplit: split)
    }

    private func split(start: Date?, asOf: Date? = nil) -> WeeklySplit {
        WeeklySplit(rows: [WeeklySplit.Row(key: "claude_code", displayName: "Claude Code",
                                           percentOfLimit: 31, percentOfUsage: 74)!],
                    windowStartedAt: start, asOf: asOf)
    }

    /// The previous week of Alice's latest poll, as step D's caller will find it.
    private func lastWeek(_ store: SQLiteStore) async throws -> (start: Date, end: Date)? {
        guard let current = try await store.weeklyWindowOfLatestPoll(tool: .claude,
                                                                     account: alice),
              let previous = try await store.previousWeeklyWindow(tool: .claude, account: alice,
                                                                  before: current)
        else { return nil }
        return (previous.start, previous.end)
    }

    /// Four requests around `[start, end)`: one second before the start, at it, one second
    /// before the end, at it.
    private func edges(start: Date, end: Date) -> [TokenEvent] {
        [request("before-start", at: start.addingTimeInterval(-1), input: 1),
         request("at-start", at: start, input: 10),
         request("before-end", at: end.addingTimeInterval(-1), input: 100),
         request("at-end", at: end, input: 1_000)]
    }

    // MARK: - The two ends of a period

    func testRequestAtStartCountsAndAtEndDoesNot() async throws {
        let start = d("2026-11-04T07:30:00Z"), end = d("2026-11-06T19:45:00Z")
        let store = try await makeStore(edges(start: start, end: end))
        let r = try await read(store, period: .thisWeek,
                               interval: DateInterval(start: start, end: end))
        XCTAssertEqual(r.totalTokens, (10 + 100) + 2 * 100, "input + output of the middle two")
        XCTAssertEqual(r.sessionCount, 2)
        XCTAssertEqual(r.lastEventAt, end.addingTimeInterval(-1))
        XCTAssertEqual(r.dayStart, start)
        XCTAssertEqual(r.readUntil, end)
    }

    /// Requests are stored to the whole second. A period whose bounds carry a fraction,
    /// `[T + 0.5, T + 1.5)`, holds the request at second T + 1 and not the one at T.
    func testFractionalBoundsCountTheSecondInsideAndNotTheOneBefore() async throws {
        let t = d("2026-11-04T07:30:00Z")
        let store = try await makeStore([
            request("at-t", at: t, project: "/u/before", input: 10, output: 0),
            request("at-t-plus-1", at: t.addingTimeInterval(1), project: "/u/inside",
                    input: 90, output: 0)])
        let r = try await read(store, period: .thisWeek,
                               interval: DateInterval(start: t.addingTimeInterval(0.5),
                                                      end: t.addingTimeInterval(1.5)))
        XCTAssertEqual(r.projects.map(\.name), ["/u/inside"])
        XCTAssertEqual(r.totalTokens, 90)
        XCTAssertEqual(r.sessionCount, 1)
        XCTAssertEqual(r.dayStart, t.addingTimeInterval(0.5), "the report keeps the bounds asked for")
    }

    // MARK: - Last week

    func testLastWeekEndsAtScheduledEndOtherwise() async throws {
        let startA = resetA.addingTimeInterval(-week)
        let store = try await makeStore(edges(start: startA, end: resetA))
        _ = try await store.writePoll(snapshot: claude(alice, reset: resetA),
                                      now: d("2026-11-05T10:00:00Z"))
        _ = try await store.writePoll(snapshot: claude(alice, reset: resetA + week),
                                      now: d("2026-11-11T10:00:00Z"))
        let previous = try await lastWeek(store)
        let interval = try XCTUnwrap(LocalReportPeriod.lastWeek.interval(
            now: d("2026-11-11T10:00:00Z"), calendar: utc, previousWeek: previous))
        XCTAssertEqual(interval, DateInterval(start: startA, end: resetA))
        let r = try await read(store, period: .lastWeek, interval: interval)
        XCTAssertEqual(r.totalTokens, 110 + 200)
    }

    func testLastWeekEndsAtObservedEndWhenCutShort() async throws {
        let startA = resetA.addingTimeInterval(-week)
        let replacedAt = d("2026-11-06T10:00:00Z")
        let store = try await makeStore(edges(start: startA, end: replacedAt) + [
            request("between-ends", at: d("2026-11-08T12:00:00Z"), input: 10_000)])
        _ = try await store.writePoll(snapshot: claude(alice, reset: resetA),
                                      now: d("2026-11-05T10:00:00Z"))
        // A new window three days early: week A ends at this poll.
        _ = try await store.writePoll(snapshot: claude(alice, reset: d("2026-11-13T09:00:00Z")),
                                      now: replacedAt)
        let found = try await lastWeek(store)
        let previous = try XCTUnwrap(found)
        XCTAssertEqual(previous.end, replacedAt)
        let interval = try XCTUnwrap(LocalReportPeriod.lastWeek.interval(
            now: d("2026-11-07T10:00:00Z"), calendar: utc, previousWeek: previous))
        XCTAssertEqual(interval, DateInterval(start: startA, end: replacedAt))
        let r = try await read(store, period: .lastWeek, interval: interval)
        XCTAssertEqual(r.totalTokens, 110 + 200,
                       "nothing at or after the observed end, nor before the scheduled one")
    }

    func testLastWeekStartsAtTheProvidersOwnStart() async throws {
        let ownStart = d("2026-11-04T12:00:00Z")   // reset less a week is 3 Nov 09:00
        let store = try await makeStore(edges(start: ownStart, end: resetA))
        _ = try await store.writePoll(snapshot: claude(alice, reset: resetA,
                                                       split: split(start: ownStart)),
                                      now: d("2026-11-05T10:00:00Z"))
        _ = try await store.writePoll(snapshot: claude(alice, reset: resetA + week),
                                      now: d("2026-11-11T10:00:00Z"))
        let found = try await lastWeek(store)
        let previous = try XCTUnwrap(found)
        XCTAssertEqual(previous.start, ownStart)
        let interval = try XCTUnwrap(LocalReportPeriod.lastWeek.interval(
            now: d("2026-11-11T10:00:00Z"), calendar: utc, previousWeek: previous))
        let r = try await read(store, period: .lastWeek, interval: interval)
        XCTAssertEqual(r.totalTokens, 110 + 200, "the request a second before the provider's start is out")
    }

    func testLastWeekWithEndBeforeStartCountsNothing() async throws {
        let polledAt = d("2026-11-05T10:00:00Z")
        let store = try await makeStore([
            request("between", at: polledAt.addingTimeInterval(20)),
            request("after", at: polledAt.addingTimeInterval(40))])
        // The provider says the window starts 30 s after the poll (within the 60 s allowed),
        // and a new window replaces it 10 s after the poll.
        _ = try await store.writePoll(
            snapshot: claude(alice, reset: resetA,
                             split: split(start: polledAt.addingTimeInterval(30))),
            now: polledAt)
        _ = try await store.writePoll(snapshot: claude(alice, reset: resetA + week),
                                      now: polledAt.addingTimeInterval(10))
        let found = try await lastWeek(store)
        let previous = try XCTUnwrap(found)
        XCTAssertLessThan(previous.end, previous.start)
        let interval = try XCTUnwrap(LocalReportPeriod.lastWeek.interval(
            now: polledAt.addingTimeInterval(60), calendar: utc, previousWeek: previous))
        XCTAssertEqual(interval.duration, 0)
        let r = try await read(store, period: .lastWeek, interval: interval)
        XCTAssertTrue(r.isEmpty)
    }

    func testLastWeekHasNoIntervalWithoutAnAdjoiningRecord() async throws {
        let store = try await makeStore([])
        _ = try await store.writePoll(snapshot: claude(alice, reset: resetA),
                                      now: d("2026-11-05T10:00:00Z"))
        // Three weeks later: the window before the current one was never seen.
        _ = try await store.writePoll(snapshot: claude(alice, reset: resetA + 3 * week),
                                      now: d("2026-11-26T10:00:00Z"))
        let previous = try await lastWeek(store)
        XCTAssertNil(previous)
        XCTAssertNil(LocalReportPeriod.lastWeek.interval(
            now: d("2026-11-26T10:00:00Z"), calendar: utc, previousWeek: previous))
    }

    /// Codex (Decided 32): OpenAI's week reported to end 40 s into this week is clamped to
    /// this week's start, so a request in that overlap counts in `This week` only.
    func testACodexReportEndingInsideThisWeekIsClampedSoARequestCountsOnce() async throws {
        let account = AccountKey.identified(tool: .codex, userId: "user-synthetic-0001",
                                            workspaceId: "00000000-0000-4000-8000-0000000000a1")
        let thisStart = d("2026-12-03T08:52:00Z"), reportEnd = d("2026-12-03T08:52:40Z")
        let reportStart = reportEnd.addingTimeInterval(-week)
        var overlap = TokenEvent(tool: .codex, sessionId: "s-overlap", project: "/u/proj-a",
                                 model: "gpt-synthetic", surfaceBucket: "cli",
                                 startedAt: d("2026-12-03T08:52:20Z"), inputTokens: 1_000,
                                 outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0,
                                 recordedAt: d("2026-12-03T08:52:20Z"), dedupKey: "overlap")
        overlap.accountKey = account
        let store = try await makeStore([overlap])
        let reading = QuotaSnapshot(tool: .codex, primaryUsedPct: 12,
                                    primaryResetsAt: d("2026-12-08T14:00:00Z"),
                                    primaryWindowSeconds: 18_000, secondaryUsedPct: 30,
                                    secondaryResetsAt: thisStart.addingTimeInterval(week),
                                    secondaryWindowSeconds: 604_800, rateLimitReached: false,
                                    accountKey: account)
        _ = try await store.writePoll(snapshot: reading, now: d("2026-12-03T09:00:00Z"))
        let saved = CodexWeekReport(
            periodId: "period-w2", plan: "plus", startsAt: reportStart, endsAt: reportEnd,
            windowSeconds: 604_800, usedBasisPoints: 2_000, hasSurfaceGroup: true,
            rows: [.init(key: "cli", basisPoints: 2_000)], accountingComplete: true,
            dataAsOf: reportEnd, approximate: true, coverageComplete: true,
            readAt: d("2026-12-03T09:10:00Z"))
        let reserved = await store.beginHistoryAttempt(account: account,
                                                       now: d("2026-12-03T09:10:00Z"))
        let ticket = try XCTUnwrap(reserved)
        _ = await store.acceptHistory(ticket: ticket,
                                      outcome: .reply(CodexHistoryReply(periods: [saved],
                                                                        dropped: 0)),
                                      readAt: d("2026-12-03T09:10:00Z"), stillValid: { true })
        let now = d("2026-12-08T12:00:00Z")
        let spans = await LocalReportPeriod.resolveReading(
            snapshot: reading, polledAt: now, restored: false, store: store, now: now,
            calendar: utc).spans
        let last = try XCTUnwrap(spans[.lastWeek]?.interval)
        XCTAssertEqual(last, DateInterval(start: reportStart, end: thisStart))
        let this = try XCTUnwrap(LocalReportPeriod.thisWeek.readInterval(
            try XCTUnwrap(spans[.thisWeek]), now: now))
        func tokens(_ period: LocalReportPeriod, _ interval: DateInterval) async throws -> Int {
            try await reader(store).report(tool: .codex, period: period, interval: interval,
                                           readAt: now, account: nil, owner: nil).totalTokens
        }
        let lastTokens = try await tokens(.lastWeek, last)
        let thisTokens = try await tokens(.thisWeek, this)
        XCTAssertEqual(lastTokens, 0)
        XCTAssertEqual(thisTokens, 1_000)
    }

    /// The recorded counterpart: a previous record whose scheduled reset (no observed end) is
    /// 40 s after this week's start has not finished on the previous side of the boundary, so
    /// it is not `Last week`; a request in that overlap counts once, in `This week`.
    func testACodexRecordEndingInsideThisWeekNeverCountsARequestTwice() async throws {
        let account = AccountKey.identified(tool: .codex, userId: "user-synthetic-0001",
                                            workspaceId: "00000000-0000-4000-8000-0000000000a1")
        let thisStart = d("2026-12-03T08:52:00Z")
        var overlap = TokenEvent(tool: .codex, sessionId: "s-overlap", project: "/u/proj-a",
                                 model: "gpt-synthetic", surfaceBucket: "cli",
                                 startedAt: d("2026-12-03T08:52:20Z"), inputTokens: 1_000,
                                 outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0,
                                 recordedAt: d("2026-12-03T08:52:20Z"), dedupKey: "overlap")
        overlap.accountKey = account
        let store = try await makeStore([overlap])
        func reading(reset: Date) -> QuotaSnapshot {
            QuotaSnapshot(tool: .codex, primaryUsedPct: 12,
                          primaryResetsAt: d("2026-12-08T14:00:00Z"),
                          primaryWindowSeconds: 18_000, secondaryUsedPct: 30,
                          secondaryResetsAt: reset, secondaryWindowSeconds: 604_800,
                          rateLimitReached: false, accountKey: account)
        }
        _ = try await store.writePoll(snapshot: reading(reset: d("2026-12-03T08:52:40Z")),
                                      now: d("2026-11-28T12:00:00Z"))
        let current = reading(reset: thisStart.addingTimeInterval(week))
        _ = try await store.writePoll(snapshot: current, now: d("2026-12-03T09:00:00Z"))
        let now = d("2026-12-08T12:00:00Z")
        let spans = await LocalReportPeriod.resolveReading(
            snapshot: current, polledAt: now, restored: false, store: store, now: now,
            calendar: utc).spans
        let last = try XCTUnwrap(spans[.lastWeek]?.interval)
        let this = try XCTUnwrap(LocalReportPeriod.thisWeek.readInterval(
            try XCTUnwrap(spans[.thisWeek]), now: now))
        func tokens(_ period: LocalReportPeriod, _ interval: DateInterval) async throws -> Int {
            try await reader(store).report(tool: .codex, period: period, interval: interval,
                                           readAt: now, account: nil, owner: nil).totalTokens
        }
        let lastTokens = try await tokens(.lastWeek, last)
        let thisTokens = try await tokens(.thisWeek, this)
        XCTAssertEqual(lastTokens + thisTokens, 1_000, "counted once")
        XCTAssertEqual(thisTokens, 1_000)
    }

    // MARK: - This week from the live reading

    /// Reset on Mon 16 Nov 09:00, so the reset less seven days is Mon 9 Nov 09:00.
    private var liveReset: Date { d("2026-11-16T09:00:00Z") }
    private var tuesday: Date { d("2026-11-10T12:00:00Z") }
    private var wednesday: Date { d("2026-11-11T09:00:00Z") }
    private var livePoll: Date { d("2026-11-12T10:00:00Z") }
    private var liveNow: Date { d("2026-11-12T12:00:00Z") }

    /// An unidentified account's `This week`: no record is kept for it, so the start comes from
    /// the live reading at its own poll time.
    private func unidentifiedThisWeek(split weeklySplit: WeeklySplit?) async throws
        -> DailyLocalReport {
        let store = try await makeStore([request("tue", at: tuesday, input: 1),
                                         request("wed", at: wednesday, input: 10)])
        let reading = claude(.unidentified, reset: liveReset, split: weeklySplit)
        _ = try await store.writePoll(snapshot: reading, now: livePoll)
        let recorded = try await store.weeklyWindowOfLatestPoll(tool: .claude,
                                                                account: .unidentified)
        XCTAssertNil(recorded, "the unidentified account has no record")
        XCTAssertNil(LocalReportPeriod.lastWeek.interval(now: liveNow, calendar: utc,
                                                         previousWeek: nil))
        let interval = try XCTUnwrap(LocalReportPeriod.thisWeek.interval(
            now: liveNow, calendar: utc,
            currentWeekStart: reading.liveWeeklyStart(polledAt: livePoll)))
        return try await read(store, period: .thisWeek, interval: interval)
    }

    func testThisWeekOfAnUnidentifiedAccountUsesTheProvidersStart() async throws {
        let r = try await unidentifiedThisWeek(split: split(start: wednesday))
        XCTAssertEqual(r.dayStart, wednesday)
        XCTAssertEqual(r.totalTokens, 10 + 100, "Tuesday is before the provider's start")
    }

    func testThisWeekWithoutAProvidersStartFallsBackToResetLessWidth() async throws {
        let r = try await unidentifiedThisWeek(split: split(start: nil))
        XCTAssertEqual(r.dayStart, d("2026-11-09T09:00:00Z"))
        XCTAssertEqual(r.totalTokens, (1 + 100) + (10 + 100))
    }

    func testThisWeekWithAStaleSplitFallsBackAndCountsTuesday() async throws {
        let r = try await unidentifiedThisWeek(split: split(start: wednesday, asOf: tuesday))
        XCTAssertEqual(r.dayStart, d("2026-11-09T09:00:00Z"))
        XCTAssertEqual(r.totalTokens, (1 + 100) + (10 + 100))
    }

    private func thisWeekThroughTheRecord(_ store: SQLiteStore,
                                          _ reading: QuotaSnapshot) async throws -> DateInterval {
        let span = await LocalReportPeriod.thisWeek.span(
            snapshot: reading, polledAt: livePoll, restored: false, account: alice,
            store: store, now: liveNow, calendar: utc)
        return try XCTUnwrap(span.interval)
    }

    /// The whole path the coordinator takes for an identified account: the provider supplies a
    /// start with a fraction, the record keeps it exact beside its whole second, `LocalPeriodSpan`
    /// resolves `This week` from the exact value, and the reader counts the request in the second
    /// after the start and not the one in the second it falls in, exactly as a read from the
    /// reading's own start does.
    func testAFractionalProviderStartCountsFromTheNextWholeSecond() async throws {
        let start = wednesday.addingTimeInterval(0.4)
        let store = try await makeStore([
            request("boundary-second", at: wednesday, project: "/u/before", input: 10, output: 0),
            request("next-second", at: wednesday.addingTimeInterval(1), project: "/u/inside",
                    input: 90, output: 0)])
        let reading = claude(alice, reset: liveReset, split: split(start: start))
        _ = try await store.writePoll(snapshot: reading, now: livePoll)
        let interval = try await thisWeekThroughTheRecord(store, reading)
        XCTAssertEqual(interval.start.timeIntervalSince1970, start.timeIntervalSince1970,
                       accuracy: 0.001, "the record's exact start")
        let r = try await read(store, period: .thisWeek, interval: interval)
        let fallback = try XCTUnwrap(reading.liveWeeklyStart(polledAt: livePoll))
        let fromReading = try await read(store, period: .thisWeek,
                                         interval: DateInterval(start: fallback, end: liveNow))
        XCTAssertEqual(r.projects.map(\.name), ["/u/inside"])
        XCTAssertEqual(r.totalTokens, 90)
        XCTAssertEqual(fromReading.projects.map(\.name), ["/u/inside"])
    }

    /// No supplied start and a provider reset with a fraction: the record's start is the exact
    /// reset less the week, the same as the live reading's fallback, so the request in the
    /// boundary second is left out both ways.
    func testAMissingStartWithAFractionalResetCountsTheSameThroughRecordAndReading() async throws {
        let reset = liveReset.addingTimeInterval(0.4)
        let w = liveReset.addingTimeInterval(-week)
        let store = try await makeStore([
            request("boundary-second", at: w, project: "/u/before", input: 10, output: 0),
            request("next-second", at: w.addingTimeInterval(1), project: "/u/inside",
                    input: 90, output: 0)])
        let reading = claude(alice, reset: reset)
        _ = try await store.writePoll(snapshot: reading, now: livePoll)
        let interval = try await thisWeekThroughTheRecord(store, reading)
        let fallback = try XCTUnwrap(reading.liveWeeklyStart(polledAt: livePoll))
        XCTAssertEqual(interval.start.timeIntervalSince1970, fallback.timeIntervalSince1970,
                       accuracy: 0.001, "record and reading agree to the fraction")
        let record = try await read(store, period: .thisWeek, interval: interval)
        let live = try await read(store, period: .thisWeek,
                                  interval: DateInterval(start: fallback, end: liveNow))
        XCTAssertEqual(record.projects.map(\.name), ["/u/inside"])
        XCTAssertEqual(live.projects.map(\.name), ["/u/inside"])
    }

    /// Two readings of one reset in the same whole second, the later one without the fraction:
    /// the record keeps the larger exact reset, so the open week still starts at the fraction
    /// and leaves out the request in the boundary second.
    func testASameSecondResetWithoutTheFractionKeepsTheOpenWeeksStart() async throws {
        let w = liveReset.addingTimeInterval(-week)
        let store = try await makeStore([
            request("boundary-second", at: w, project: "/u/before", input: 10, output: 0),
            request("next-second", at: w.addingTimeInterval(1), project: "/u/inside",
                    input: 90, output: 0)])
        _ = try await store.writePoll(snapshot: claude(alice, reset: liveReset.addingTimeInterval(0.7)),
                                      now: livePoll.addingTimeInterval(-3600))
        let later = claude(alice, reset: liveReset)
        _ = try await store.writePoll(snapshot: later, now: livePoll)
        let interval = try await thisWeekThroughTheRecord(store, later)
        XCTAssertEqual(interval.start.timeIntervalSince1970,
                       w.timeIntervalSince1970 + 0.7, accuracy: 0.001)
        let r = try await read(store, period: .thisWeek, interval: interval)
        XCTAssertEqual(r.projects.map(\.name), ["/u/inside"])
    }

    /// The same two readings, then the next week: the finished week ends at the larger exact
    /// reset, so the request in its last second is still counted.
    func testASameSecondResetWithoutTheFractionKeepsTheFinishedWeeksEnd() async throws {
        let store = try await makeStore([
            request("last-second", at: liveReset, project: "/u/last", input: 10, output: 0),
            request("after", at: liveReset.addingTimeInterval(1), project: "/u/next",
                    input: 90, output: 0)])
        _ = try await store.writePoll(snapshot: claude(alice, reset: liveReset.addingTimeInterval(0.7)),
                                      now: livePoll.addingTimeInterval(-3600))
        _ = try await store.writePoll(snapshot: claude(alice, reset: liveReset), now: livePoll)
        let next = claude(alice, reset: liveReset.addingTimeInterval(week))
        let nextPoll = liveReset.addingTimeInterval(3600)
        _ = try await store.writePoll(snapshot: next, now: nextPoll)
        let span = await LocalReportPeriod.lastWeek.span(
            snapshot: next, polledAt: nextPoll, restored: false, account: alice, store: store,
            now: nextPoll.addingTimeInterval(60), calendar: utc)
        let interval = try XCTUnwrap(span.interval)
        XCTAssertEqual(interval.end.timeIntervalSince1970,
                       liveReset.timeIntervalSince1970 + 0.7, accuracy: 0.001)
        let r = try await read(store, period: .lastWeek, interval: interval)
        XCTAssertEqual(r.projects.map(\.name), ["/u/last"])
    }

    /// A row written before the exact values were kept has only the whole second. Its known
    /// start is kept as it is, not moved: an exact start at second S still counts the request at
    /// S. (Had the provider's start carried a fraction, that row reads from up to one second
    /// earlier than the provider's own.)
    func testAnExactLegacyStartKeepsTheRequestAtItsSecond() async throws {
        let store = try await makeStore([
            request("at-start", at: wednesday, project: "/u/at-start", input: 10, output: 0),
            request("before", at: wednesday.addingTimeInterval(-1), project: "/u/before",
                    input: 1, output: 0)])
        let reading = claude(alice, reset: liveReset, split: split(start: wednesday))
        _ = try await store.writePoll(snapshot: reading, now: livePoll)
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    UPDATE weekly_windows
                    SET provider_started_at_exact = NULL, scheduled_reset_at_exact = NULL
                    """)
            }
        }
        let interval = try await thisWeekThroughTheRecord(store, reading)
        XCTAssertEqual(interval.start, wednesday)
        let r = try await read(store, period: .thisWeek, interval: interval)
        XCTAssertEqual(r.projects.map(\.name), ["/u/at-start"])
    }

    // MARK: - Projects

    func testProjectsGroupByCanonicalFolderAndNoFolderIsOneGroup() async throws {
        let start = d("2026-11-03T09:00:00Z"), end = d("2026-11-10T09:00:00Z")
        let store = try await makeStore([
            request("a", at: d("2026-11-03T10:00:00Z"), project: "/u/one/kvotar", input: 5_000),
            request("b", at: d("2026-11-05T10:00:00Z"), project: "/u/two/kvotar", input: 4_000),
            request("c", at: d("2026-11-06T10:00:00Z"), project: "/u/one/./kvotar",
                    input: 1_000),
            request("t", at: d("2026-11-07T10:00:00Z"), project: "/private/tmp/scratch", input: 1),
            request("h", at: d("2026-11-08T10:00:00Z"), project: "/Users/someone", input: 2),
            request("n", at: d("2026-11-09T10:00:00Z"), project: nil, input: 3),
        ])
        let r = try await read(store, period: .lastWeek,
                               interval: DateInterval(start: start, end: end))
        XCTAssertEqual(r.projects.map(\.name), ["/u/one/kvotar", "/u/two/kvotar", nil])
        XCTAssertEqual(r.projects.map(\.tokens), [6_200, 4_100, 306])
        XCTAssertEqual(r.sessionCount, 6)
    }

    private func project(_ name: String?, tokens: Int, at: TimeInterval) -> DailyLocalReport.Project {
        DailyLocalReport.Project(name: name, tokens: tokens,
                                 models: [.init(model: "m", tokens: tokens, value: 0)],
                                 latestEventAt: resetA.addingTimeInterval(at), value: 0)
    }

    private func synthetic(_ projects: [DailyLocalReport.Project]) -> DailyLocalReport {
        DailyLocalReport(tool: .claude, dayStart: resetA - week, readUntil: resetA,
                         totalTokens: projects.reduce(0) { $0 + $1.tokens },
                         sessionCount: projects.count, cacheHitRatio: nil, projects: projects,
                         lastEventAt: projects.map(\.latestEventAt).max(), value: 0)
    }

    func testNewestProjectKeepsItsTrueRankWhenSixth() {
        let ranked = (0..<7).map { project("/p\($0)", tokens: 700 - $0 * 10, at: Double($0)) }
        var projects = ranked
        projects[5] = project("/p5", tokens: 650, at: 9_999)   // sixth by tokens, newest
        let sel = synthetic(projects).periodSelection()
        XCTAssertEqual(sel.rows.map(\.name), ["/p0", "/p1", "/p2", "/p3", "/p4"])
        XCTAssertEqual(sel.newest?.name, "/p5")
        XCTAssertEqual(sel.newestRank, 5)
        XCTAssertNil(sel.newestIndexInRows, "the marker never moves to another project")
        XCTAssertEqual(sel.moreCount, 2, "the newest sixth project counts in the rest")
    }

    func testNewestAmongTopFiveIsMarkedInRows() {
        let projects = [project("/a", tokens: 500, at: 1), project("/b", tokens: 400, at: 2),
                        project("/c", tokens: 300, at: 900), project("/d", tokens: 200, at: 3),
                        project(nil, tokens: 100, at: 4), project("/f", tokens: 50, at: 5)]
        let sel = synthetic(projects).periodSelection()
        XCTAssertEqual(sel.rows.map(\.name), ["/a", "/b", "/c", "/d", nil])
        XCTAssertEqual(sel.newestRank, 2)
        XCTAssertEqual(sel.newestIndexInRows, 2)
        XCTAssertEqual(sel.moreCount, 1)

        let empty = synthetic([]).periodSelection()
        XCTAssertTrue(empty.rows.isEmpty)
        XCTAssertNil(empty.newest)
        XCTAssertNil(empty.newestRank)
        XCTAssertEqual(empty.moreCount, 0)
    }

    func testEqualRecencyGoesToTheHigherRank() {
        let projects = (0..<7).map { project("/p\($0)", tokens: 700 - $0 * 10, at: 50) }
        let sel = synthetic(projects).periodSelection()
        XCTAssertEqual(sel.newestRank, 0)
        XCTAssertEqual(sel.newestIndexInRows, 0)
        let below = synthetic(projects.enumerated().map { index, p in
            index >= 5 ? project(p.name, tokens: p.tokens, at: 80) : p
        }).periodSelection()
        XCTAssertEqual(below.newestRank, 5, "the higher of the two equally newest, sixth and seventh")
    }

    // MARK: - Today through the period path

    func testTodayThroughThePeriodPathEqualsTodaysReport() async throws {
        let now = d("2026-11-05T14:00:00Z")
        let store = try await makeStore([
            request("y", at: d("2026-11-04T23:59:59Z"), project: "/u/a"),
            request("m", at: d("2026-11-05T00:00:00Z"), project: "/u/a", input: 7_000),
            request("x", at: d("2026-11-05T09:00:00Z"), project: "/u/b", input: 3_000),
            request("n", at: now, project: "/u/c"),
        ])
        let r = try await reader(store)
        let today = try await r.report(tool: .claude, now: now, calendar: utc)
        let viaPeriod = try await r.report(
            tool: .claude, period: .today,
            interval: try XCTUnwrap(LocalReportPeriod.today.interval(now: now, calendar: utc)),
            readAt: now, account: nil, owner: nil)
        XCTAssertEqual(viaPeriod, today)
        XCTAssertEqual(today.readAt, today.readUntil, "today's stamp is unchanged")
        XCTAssertEqual(today.identity?.period, .today)
        XCTAssertEqual(today.totalTokens, 7_100 + 3_100)

        // A read half a second into the second that holds a request: today's cutoff leaves that
        // request out, through either entry point, the reader's and the engine's alike.
        let fractional = now.addingTimeInterval(0.5)
        let readerToday = try await r.report(tool: .claude, now: fractional, calendar: utc)
        let readerPeriod = try await r.report(
            tool: .claude, period: .today,
            interval: try XCTUnwrap(LocalReportPeriod.today.interval(now: fractional,
                                                                     calendar: utc)),
            readAt: fractional, account: nil, owner: nil)
        XCTAssertEqual(readerPeriod, readerToday)
        XCTAssertEqual(readerToday.totalTokens, 7_100 + 3_100,
                       "the request at the read's own second stays out, as it always has")
        XCTAssertEqual(readerToday.projects.map(\.name), ["/u/a", "/u/b"])

        let engine = AttributionEngine(store: store, claude: NoopLocal(), codex: NoopLocal(),
                                       bundle: try pricingBundle())
        await engine.start()
        let engineToday = try await engine.dailyReport(for: .claude, now: fractional,
                                                       calendar: utc)
        let enginePeriod = try await engine.periodReport(
            for: .claude, period: .today,
            interval: try XCTUnwrap(LocalReportPeriod.today.interval(now: fractional,
                                                                     calendar: utc)),
            now: fractional)
        XCTAssertEqual(enginePeriod, engineToday)
        XCTAssertEqual(engineToday, readerToday)
        await engine.stop()
    }

    private struct NoopLocal: LocalAdapter {
        let tokenEvents = AsyncStream<[TokenEvent]> { $0.finish() }
        let deltaSignals = AsyncStream<LocalDeltaSignal> { $0.finish() }
        let localWrites = AsyncStream<LocalWrite> { $0.finish() }
        func startWatching() async {}
        func stopWatching() async {}
    }

    /// The bounds each period hands the store: today's as they are, every other period's rounded
    /// up to the whole second.
    func testOnlyTodayKeepsItsBoundsAsTheyAre() {
        let interval = DateInterval(start: d("2026-11-05T00:00:00Z").addingTimeInterval(0.25),
                                    end: d("2026-11-05T14:00:00Z").addingTimeInterval(0.5))
        let today = DailyLocalReportReader.storeBounds(period: .today, interval: interval)
        XCTAssertEqual(today.since, interval.start)
        XCTAssertEqual(today.until, interval.end)
        for period in [LocalReportPeriod.fiveHour, .thisWeek, .lastWeek, .thisMonth] {
            let bounds = DailyLocalReportReader.storeBounds(period: period, interval: interval)
            XCTAssertEqual(bounds.since, d("2026-11-05T00:00:01Z"), "\(period)")
            XCTAssertEqual(bounds.until, d("2026-11-05T14:00:01Z"), "\(period)")
        }
    }
}
