import XCTest
import GRDB
@testable import KvotarCore

/// Which span each Usage breakdown period reads, from the reading on screen and the record of
/// weekly windows in a real store (docs/spec/usage-breakdown.md, "The section", "By project" and
/// "Weeks and their two ends"). Every figure, date and key here is invented.
final class LocalPeriodSpanTests: XCTestCase {

    private var dbPath: String!
    private var store: SQLiteStore!

    override func setUpWithError() throws {
        dbPath = NSTemporaryDirectory().appending("kvotar-span-\(UUID().uuidString).db")
        store = try SQLiteStore(path: dbPath)
    }

    override func tearDown() {
        store = nil
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + s) }
    }

    private let alice = AccountKey(rawValue: String(repeating: "a1", count: 32))
    private let week: TimeInterval = 604_800
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func d(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
    private var resetA: Date { d("2026-11-10T09:00:00Z") }
    private var resetB: Date { resetA.addingTimeInterval(week) }

    private func claude(_ account: AccountKey?, reset: Date?, fiveHourUsed: Double? = 12,
                        fiveHourReset: Date? = nil) -> QuotaSnapshot {
        QuotaSnapshot(tool: .claude, primaryUsedPct: fiveHourUsed,
                      primaryResetsAt: fiveHourReset,
                      primaryWindowSeconds: 18_000,
                      secondaryUsedPct: 30, secondaryResetsAt: reset,
                      rateLimitReached: false, accountKey: account)
    }

    private func span(_ period: LocalReportPeriod, _ snapshot: QuotaSnapshot?, now: Date,
                      polledAt: Date? = nil, restored: Bool = false) async -> LocalPeriodSpan {
        await period.span(snapshot: snapshot, polledAt: polledAt ?? now, restored: restored,
                          account: snapshot?.accountKey, store: store, now: now,
                          calendar: calendar)
    }

    // MARK: - Five hours and today

    func testFiveHourRunsFromTheWindowsStart() async {
        let now = d("2026-11-06T13:00:00Z")
        let s = claude(alice, reset: resetA, fiveHourReset: d("2026-11-06T15:00:00Z"))
        let result = await span(.fiveHour, s, now: now)
        XCTAssertEqual(result.interval?.start, d("2026-11-06T10:00:00Z"))
        XCTAssertEqual(result.interval?.end, now)
    }

    func testAnUnstartedFiveHourHasNoSpanAndAnUnknownOneHasNoBounds() async {
        let now = d("2026-11-06T13:00:00Z")
        let notStarted = await span(.fiveHour, claude(alice, reset: resetA, fiveHourUsed: 0),
                                    now: now)
        XCTAssertEqual(notStarted, .notStarted)
        let unknown = await span(.fiveHour, claude(alice, reset: resetA, fiveHourUsed: 40),
                                 now: now)
        XCTAssertEqual(unknown, .unknownBounds)
    }

    func testTodayIsTheLocalDay() async {
        let now = d("2026-11-06T13:00:00Z")
        let result = await span(.today, nil, now: now)
        XCTAssertEqual(result.interval?.start, d("2026-11-06T00:00:00Z"))
    }

    // MARK: - Weeks

    func testThisWeekStartsAtTheLiveReadingsRecord() async throws {
        let polled = d("2026-11-06T12:00:00Z")
        try await store.writePoll(snapshot: claude(alice, reset: resetA), now: polled)
        let result = await span(.thisWeek, claude(alice, reset: resetA), now: polled)
        XCTAssertEqual(result.interval?.start, resetA.addingTimeInterval(-week))
        XCTAssertEqual(result.interval?.end, polled)
    }

    func testLastWeekIsTheAdjoiningRecordAndNoRecordWithoutOne() async throws {
        let first = d("2026-11-06T12:00:00Z")
        try await store.writePoll(snapshot: claude(alice, reset: resetA), now: first)
        let alone = await span(.lastWeek, claude(alice, reset: resetA), now: first)
        XCTAssertEqual(alone, .noRecord)

        let second = d("2026-11-12T12:00:00Z")
        try await store.writePoll(snapshot: claude(alice, reset: resetB), now: second)
        let result = await span(.lastWeek, claude(alice, reset: resetB), now: second)
        XCTAssertEqual(result.interval?.start, resetA.addingTimeInterval(-week))
        XCTAssertEqual(result.interval?.end, resetA)
    }

    /// A restored reading carries only the steadied reset, so it follows the latest poll's link;
    /// the same reset read live finds no record and falls back to the reading's own start.
    func testARestoredReadingFollowsTheLatestPollsLink() async throws {
        let polled = d("2026-11-06T12:00:00Z")
        try await store.writePoll(snapshot: claude(alice, reset: resetA), now: polled)
        let steadied = claude(alice, reset: resetA.addingTimeInterval(3 * 3600))
        let restored = await span(.lastWeek, steadied, now: polled, restored: true)
        XCTAssertEqual(restored, .noRecord, "the record is found, and it has no predecessor")
        let restoredWeek = await span(.thisWeek, steadied, now: polled, restored: true)
        XCTAssertEqual(restoredWeek.interval?.start, resetA.addingTimeInterval(-week))
        let live = await span(.thisWeek, steadied, now: polled)
        XCTAssertEqual(live.interval?.start, resetA.addingTimeInterval(3 * 3600 - week))
    }

    func testAFailedLookupIsUnknownBoundsNeverNothingRecorded() async throws {
        let polled = d("2026-11-06T12:00:00Z")
        try await store.writePoll(snapshot: claude(alice, reset: resetA), now: polled)
        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: "DROP TABLE weekly_window_polls") }
            try pool.write { db in try db.execute(sql: "DROP TABLE weekly_windows") }
        }
        let thisWeek = await span(.thisWeek, claude(alice, reset: resetA), now: polled)
        XCTAssertEqual(thisWeek, .unknownBounds)
        let lastWeek = await span(.lastWeek, claude(alice, reset: resetA), now: polled)
        XCTAssertEqual(lastWeek, .unknownBounds)
    }

    func testAnUnidentifiedAccountUsesTheReadingAndHasNoLastWeek() async {
        let now = d("2026-11-06T12:00:00Z")
        let s = claude(.unidentified, reset: resetA)
        let thisWeek = await span(.thisWeek, s, now: now)
        XCTAssertEqual(thisWeek.interval?.start, resetA.addingTimeInterval(-week))
        let lastWeek = await span(.lastWeek, s, now: now)
        XCTAssertEqual(lastWeek, .noRecord)
    }

    /// A week-wide primary at zero with no reset and no started weekly beside it: the week has not
    /// started.
    func testAnUnstartedWeekWidePrimary() async {
        let now = d("2026-11-06T12:00:00Z")
        let s = QuotaSnapshot(tool: .codex, primaryUsedPct: 0, primaryResetsAt: nil,
                              primaryWindowSeconds: 604_800, secondaryUsedPct: nil,
                              secondaryResetsAt: nil, rateLimitReached: false)
        let thisWeek = await span(.thisWeek, s, now: now)
        XCTAssertEqual(thisWeek, .notStarted)
        let lastWeek = await span(.lastWeek, s, now: now)
        XCTAssertEqual(lastWeek, .noRecord)
    }
}
