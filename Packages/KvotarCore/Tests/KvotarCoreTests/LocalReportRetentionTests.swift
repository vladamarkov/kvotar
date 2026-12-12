import XCTest
import GRDB
@testable import KvotarCore

/// A failed read keeps earlier numbers only for the same account and the same period
/// (docs/spec/usage-breakdown.md, "By project"). Each case starts from a successful read through
/// the engine, makes the next read fail, and applies the rule to the identity the engine names
/// for the read it was asked for. Every figure, date and key here is invented.
final class LocalReportRetentionTests: XCTestCase {

    private var dbPath: String!

    override func setUp() {
        super.setUp()
        dbPath = NSTemporaryDirectory().appending("kvotar-retention-test-\(UUID().uuidString).db")
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbPath + suffix)
        }
        dbPath = nil
        super.tearDown()
    }

    private struct NoopLocal: LocalAdapter {
        let tokenEvents = AsyncStream<[TokenEvent]> { $0.finish() }
        let deltaSignals = AsyncStream<LocalDeltaSignal> { $0.finish() }
        let localWrites = AsyncStream<LocalWrite> { $0.finish() }
        func startWatching() async {}
        func stopWatching() async {}
    }

    private func d(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    private let alice = AccountKey(rawValue: String(repeating: "a1", count: 32))
    private let bob = AccountKey(rawValue: String(repeating: "b2", count: 32))
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    /// This week runs from Mon 9 Nov 09:00; the first read is on Thu 12 Nov at noon.
    private var weekStart: Date { d("2026-11-09T09:00:00Z") }
    private var firstRead: Date { d("2026-11-12T12:00:00Z") }

    private func pricingBundle() throws -> Bundle {
        let table = PricingTable(
            version: "1.0.0", updated: "2026-11-01", models: [:],
            fallback: ["claude": ModelPricing(inputPerMtok: 3.00, outputPerMtok: 15.00),
                       "codex": ModelPricing(inputPerMtok: 2.00, outputPerMtok: 8.00)])
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("retention-pricing-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: dir.appendingPathComponent("pricing.json"))
        return try XCTUnwrap(Bundle(url: dir))
    }

    /// An engine with Alice live and one request of hers on Tuesday, plus the successful report
    /// of `This week` read at `firstRead`.
    private func engineWithReport() async throws
        -> (AttributionEngine, SQLiteStore, DailyLocalReport) {
        let store = try SQLiteStore(path: dbPath)
        let at = d("2026-11-10T12:00:00Z")
        var event = TokenEvent(tool: .claude, sessionId: "s1", project: "/u/proj",
                               model: "claude-fable-5-1", surfaceBucket: "Claude Code",
                               startedAt: at, inputTokens: 1_000, outputTokens: 100,
                               cacheCreationTokens: 0, cacheReadTokens: 0, recordedAt: at,
                               dedupKey: "k1")
        event.accountKey = alice
        try await store.writeTokenEvents([event])
        let engine = AttributionEngine(store: store, claude: NoopLocal(), codex: NoopLocal(),
                                       bundle: try pricingBundle())
        await engine.start()
        await engine.setLiveAccount(tool: .claude, account: alice, firstAccount: false)
        let report = try await engine.periodReport(
            for: .claude, period: .thisWeek,
            interval: DateInterval(start: weekStart, end: firstRead), now: firstRead)
        XCTAssertEqual(report.totalTokens, 1_100)
        return (engine, store, report)
    }

    private func breakReads(_ store: SQLiteStore) async throws {
        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: "DROP TABLE local_usage_events") }
        }
    }

    func testFailedPeriodReadThrows() async throws {
        let (engine, store, _) = try await engineWithReport()
        try await breakReads(store)
        do {
            _ = try await engine.periodReport(
                for: .claude, period: .thisWeek,
                interval: DateInterval(start: weekStart, end: firstRead + 3600),
                now: firstRead + 3600)
            XCTFail("a failed read must throw")
        } catch {
            // expected
        }
        await engine.stop()
    }

    func testSamePeriodWithALaterEndKeepsTheEarlierReport() async throws {
        let (engine, store, earlier) = try await engineWithReport()
        try await breakReads(store)
        let laterEnd = firstRead + 3600
        let failed = try? await engine.periodReport(
            for: .claude, period: .thisWeek,
            interval: DateInterval(start: weekStart, end: laterEnd), now: laterEnd)
        XCTAssertNil(failed)
        let requested = await engine.periodIdentity(for: .claude, period: .thisWeek,
                                                    start: weekStart)
        let kept = LocalReportRetention.retained(earlier, for: requested)
        XCTAssertEqual(kept, earlier)
        XCTAssertEqual(kept?.readAt, firstRead, "the kept report carries its own read time")
        await engine.stop()
    }

    func testANewWeekWindowOrCycleKeepsNothing() async throws {
        let (engine, store, earlier) = try await engineWithReport()
        try await breakReads(store)
        let nextWeek = await engine.periodIdentity(for: .claude, period: .thisWeek,
                                                   start: weekStart + 604_800)
        XCTAssertNil(LocalReportRetention.retained(earlier, for: nextWeek))

        // A five-hour window and a billing cycle: the later start is another report.
        for period in [LocalReportPeriod.fiveHour, .thisMonth] {
            let first = DailyLocalReport(
                tool: .claude, dayStart: weekStart, readUntil: firstRead, totalTokens: 1,
                sessionCount: 1, cacheHitRatio: nil, projects: [], lastEventAt: nil, value: 0,
                identity: await engine.periodIdentity(for: .claude, period: period,
                                                      start: weekStart))
            let same = await engine.periodIdentity(for: .claude, period: period,
                                                   start: weekStart)
            let next = await engine.periodIdentity(for: .claude, period: period,
                                                   start: weekStart + 18_000)
            XCTAssertEqual(LocalReportRetention.retained(first, for: same), first, "\(period)")
            XCTAssertNil(LocalReportRetention.retained(first, for: next), "\(period)")
        }
        await engine.stop()
    }

    func testTodayAfterMidnightKeepsNothing() async throws {
        let (engine, _, _) = try await engineWithReport()
        let thursday = try await engine.dailyReport(for: .claude, now: firstRead, calendar: utc)
        let sameDay = await engine.periodIdentity(for: .claude, period: .today,
                                                  start: d("2026-11-12T00:00:00Z"))
        XCTAssertEqual(LocalReportRetention.retained(thursday, for: sameDay), thursday)
        let friday = await engine.periodIdentity(for: .claude, period: .today,
                                                 start: d("2026-11-13T00:00:00Z"))
        XCTAssertNil(LocalReportRetention.retained(thursday, for: friday))
        await engine.stop()
    }

    func testAnotherPeriodWithTheSameStartKeepsNothing() async throws {
        let (engine, store, earlier) = try await engineWithReport()
        try await breakReads(store)
        for period in [LocalReportPeriod.fiveHour, .today, .lastWeek, .thisMonth] {
            let requested = await engine.periodIdentity(for: .claude, period: period,
                                                        start: weekStart)
            XCTAssertNil(LocalReportRetention.retained(earlier, for: requested), "\(period)")
        }
        await engine.stop()
    }

    func testAnotherAccountOwnerOrToolKeepsNothing() async throws {
        let (engine, store, earlier) = try await engineWithReport()
        try await breakReads(store)

        let otherTool = await engine.periodIdentity(for: .codex, period: .thisWeek,
                                                    start: weekStart)
        XCTAssertNil(LocalReportRetention.retained(earlier, for: otherTool))

        // Alice again, now read with the sessions that name no account: another owner filter.
        await engine.setSessionOwnersAssigned(tool: .claude)
        await engine.setLiveAccount(tool: .claude, account: alice, firstAccount: true)
        let widerOwner = await engine.periodIdentity(for: .claude, period: .thisWeek,
                                                     start: weekStart)
        XCTAssertEqual(widerOwner.account, alice)
        XCTAssertEqual(widerOwner.owner, .withUnowned(alice))
        XCTAssertNil(LocalReportRetention.retained(earlier, for: widerOwner))

        await engine.setLiveAccount(tool: .claude, account: bob, firstAccount: false)
        let otherAccount = await engine.periodIdentity(for: .claude, period: .thisWeek,
                                                       start: weekStart)
        XCTAssertNil(LocalReportRetention.retained(earlier, for: otherAccount))
        await engine.stop()
    }

    /// An engine with no account proven for either tool and a successful Claude report of
    /// `This week`: both owner filters are nil, so only the field under test differs.
    private func unprovenEngineWithReport() async throws
        -> (AttributionEngine, SQLiteStore, DailyLocalReport) {
        let store = try SQLiteStore(path: dbPath)
        let engine = AttributionEngine(store: store, claude: NoopLocal(), codex: NoopLocal(),
                                       bundle: try pricingBundle())
        await engine.start()
        let report = try await engine.periodReport(
            for: .claude, period: .thisWeek,
            interval: DateInterval(start: weekStart, end: firstRead), now: firstRead)
        XCTAssertNil(report.identity?.account)
        XCTAssertNil(report.identity?.owner)
        return (engine, store, report)
    }

    func testOnlyTheLiveAccountContextChangedKeepsNothing() async throws {
        let (engine, store, unproven) = try await unprovenEngineWithReport()
        try await breakReads(store)
        await engine.setLiveAccount(tool: .claude, account: .unidentified, firstAccount: false)
        let unidentified = await engine.periodIdentity(for: .claude, period: .thisWeek,
                                                       start: weekStart)
        XCTAssertNil(unidentified.owner, "the unidentified mode reads every session too")
        XCTAssertEqual(unidentified.account, .unidentified)
        XCTAssertEqual(unidentified.tool, unproven.identity?.tool)
        XCTAssertEqual(unidentified.period, unproven.identity?.period)
        XCTAssertEqual(unidentified.start, unproven.identity?.start)
        XCTAssertNil(LocalReportRetention.retained(unproven, for: unidentified))
        await engine.stop()
    }

    func testOnlyTheToolChangedKeepsNothing() async throws {
        let (engine, store, claude) = try await unprovenEngineWithReport()
        try await breakReads(store)
        let codex = await engine.periodIdentity(for: .codex, period: .thisWeek, start: weekStart)
        XCTAssertEqual(codex, LocalReportIdentity(tool: .codex, account: nil, owner: nil,
                                                  period: .thisWeek, start: weekStart))
        XCTAssertNil(LocalReportRetention.retained(claude, for: codex))
        let sameTool = await engine.periodIdentity(for: .claude, period: .thisWeek,
                                                   start: weekStart)
        XCTAssertEqual(LocalReportRetention.retained(claude, for: sameTool), claude)
        await engine.stop()
    }

    func testAReportWithNoIdentityIsNeverKept() {
        let bare = DailyLocalReport(tool: .claude, dayStart: weekStart, readUntil: firstRead,
                                    totalTokens: 1, sessionCount: 1, cacheHitRatio: nil,
                                    projects: [], lastEventAt: nil, value: 0)
        let requested = LocalReportIdentity(tool: .claude, account: nil, owner: nil,
                                            period: .thisWeek, start: weekStart)
        XCTAssertNil(LocalReportRetention.retained(bare, for: requested))
        XCTAssertNil(LocalReportRetention.retained(nil, for: requested))
    }

    func testAFinishedWeekReadLaterEndsAtTheWeekAndStampsTheRead() async throws {
        let (engine, store, _) = try await engineWithReport()
        let weekEnd = d("2026-11-16T09:00:00Z")
        let readOnTuesday = d("2026-11-17T08:00:00Z")
        let finished = try await engine.periodReport(
            for: .claude, period: .lastWeek,
            interval: DateInterval(start: weekStart, end: weekEnd), now: readOnTuesday)
        XCTAssertEqual(finished.readUntil, weekEnd)
        XCTAssertEqual(finished.readAt, readOnTuesday)
        XCTAssertEqual(finished.identity?.period, .lastWeek)

        try await breakReads(store)
        let requested = await engine.periodIdentity(for: .claude, period: .lastWeek,
                                                    start: weekStart)
        let kept = LocalReportRetention.retained(finished, for: requested)
        XCTAssertEqual(kept?.readUntil, weekEnd)
        XCTAssertEqual(kept?.readAt, readOnTuesday)
        await engine.stop()
    }
}
