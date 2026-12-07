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

    /// A failed lookup is its own outcome (unavailable figures, resolved again on the next read),
    /// never "nothing recorded" and never confused with bounds nobody can know.
    func testAFailedLookupIsLookupFailedNeverNothingRecorded() async throws {
        let polled = d("2026-11-06T12:00:00Z")
        try await store.writePoll(snapshot: claude(alice, reset: resetA), now: polled)
        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: "DROP TABLE weekly_window_polls") }
            try pool.write { db in try db.execute(sql: "DROP TABLE weekly_windows") }
        }
        let thisWeek = await span(.thisWeek, claude(alice, reset: resetA), now: polled)
        XCTAssertEqual(thisWeek, .lookupFailed)
        let lastWeek = await span(.lastWeek, claude(alice, reset: resetA), now: polled)
        XCTAssertEqual(lastWeek, .lookupFailed)
    }

    func testAnUnidentifiedAccountUsesTheReadingAndHasNoLastWeek() async {
        let now = d("2026-11-06T12:00:00Z")
        let s = claude(.unidentified, reset: resetA)
        let thisWeek = await span(.thisWeek, s, now: now)
        XCTAssertEqual(thisWeek.interval?.start, resetA.addingTimeInterval(-week))
        let lastWeek = await span(.lastWeek, s, now: now)
        XCTAssertEqual(lastWeek, .noRecord)
    }

    /// A week-wide primary with no usable reset and no started weekly beside it: no lookup has
    /// shown either week's bounds, so both are unknown, never "nothing recorded" or "No record".
    func testAWeekWidePrimaryWithoutAResetHasUnknownBounds() async {
        let now = d("2026-11-06T12:00:00Z")
        for used in [0.0, 40.0] {
            let s = QuotaSnapshot(tool: .codex, primaryUsedPct: used, primaryResetsAt: nil,
                                  primaryWindowSeconds: 604_800, secondaryUsedPct: nil,
                                  secondaryResetsAt: nil, rateLimitReached: false)
            let thisWeek = await span(.thisWeek, s, now: now)
            XCTAssertEqual(thisWeek, .unknownBounds, "\(used)")
            let lastWeek = await span(.lastWeek, s, now: now)
            XCTAssertEqual(lastWeek, .unknownBounds, "\(used)")
        }
    }

    /// A reset-less weekly primary beside a started weekly secondary: the secondary supplies the
    /// bounds.
    func testAStartedWeeklySecondaryStillBoundsTheWeek() async {
        let now = d("2026-11-06T12:00:00Z")
        let s = QuotaSnapshot(tool: .codex, primaryUsedPct: 0, primaryResetsAt: nil,
                              primaryWindowSeconds: 604_800, secondaryUsedPct: 20,
                              secondaryResetsAt: resetA, secondaryWindowSeconds: 604_800,
                              rateLimitReached: false)
        let thisWeek = await span(.thisWeek, s, now: now)
        XCTAssertEqual(thisWeek.interval?.start, resetA.addingTimeInterval(-week))
    }

    /// A primary with no reported width is not a five-hour window: no five-hour span is read.
    func testAWidthlessPrimaryHasNoFiveHourSpan() async {
        let now = d("2026-11-06T13:00:00Z")
        let s = QuotaSnapshot(tool: .codex, primaryUsedPct: 40,
                              primaryResetsAt: d("2026-11-06T15:00:00Z"),
                              secondaryUsedPct: nil, secondaryResetsAt: nil,
                              rateLimitReached: false)
        let result = await span(.fiveHour, s, now: now)
        XCTAssertEqual(result, .unknownBounds)
    }

    /// Past its reset the window is read as the header reads it: dropped, so no span runs past
    /// the window's end into the next one.
    func testAFiveHourWindowPastItsResetIsNotRead() async {
        let reset = d("2026-11-06T15:00:00Z")
        let s = claude(alice, reset: resetA, fiveHourReset: reset)
        let inside = await span(.fiveHour, s, now: reset.addingTimeInterval(-60))
        XCTAssertNotNil(inside.interval)
        let after = await span(.fiveHour, s, now: reset.addingTimeInterval(120))
        XCTAssertNil(after.interval)
    }

    /// Two resolutions of one period name the same window by their start (and a finished week's
    /// end); the open end moves with the read.
    func testSameWindowComparesStartsAndAFinishedWeeksEnd() {
        let a = LocalPeriodSpan.interval(DateInterval(start: resetA, end: resetB))
        let laterEnd = LocalPeriodSpan.interval(
            DateInterval(start: resetA, end: resetB.addingTimeInterval(60)))
        let nextWeek = LocalPeriodSpan.interval(
            DateInterval(start: resetB, end: resetB.addingTimeInterval(60)))
        XCTAssertTrue(a.sameWindow(as: laterEnd, period: .thisWeek))
        XCTAssertFalse(a.sameWindow(as: laterEnd, period: .lastWeek))
        XCTAssertFalse(a.sameWindow(as: nextWeek, period: .thisWeek))
        XCTAssertTrue(LocalPeriodSpan.noRecord.sameWindow(as: .noRecord, period: .lastWeek))
        XCTAssertFalse(LocalPeriodSpan.noRecord.sameWindow(as: a, period: .lastWeek))
    }
}
