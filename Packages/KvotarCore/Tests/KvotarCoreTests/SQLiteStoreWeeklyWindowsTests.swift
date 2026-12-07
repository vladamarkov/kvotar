import XCTest
import GRDB
@testable import KvotarCore

/// The record of weekly windows and Claude's saved split (migration `v29`), written inside
/// `writePoll` and read by exact owner (docs/spec/usage-breakdown.md, "Weeks and their two ends"
/// and "Claude's saved split"). Every figure, date and key here is invented.
final class SQLiteStoreWeeklyWindowsTests: XCTestCase {

    private var dbPath: String!
    private var store: SQLiteStore!

    override func setUpWithError() throws {
        dbPath = NSTemporaryDirectory().appending("kvotar-weekly-\(UUID().uuidString).db")
        store = try SQLiteStore(path: dbPath)
    }

    override func tearDown() {
        store = nil
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + s) }
    }

    // MARK: - Fixtures

    private let alice = AccountKey(rawValue: String(repeating: "a1", count: 32))
    private let bob = AccountKey(rawValue: String(repeating: "b2", count: 32))
    private let week: TimeInterval = 604_800

    private func d(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    /// Week A ends on 10 Nov at 09:00; its fallback start is 3 Nov at 09:00.
    private var resetA: Date { d("2026-11-10T09:00:00Z") }
    private var resetB: Date { resetA.addingTimeInterval(week) }

    /// A Claude reading as the adapter builds it: a five-hour primary (optional) and a weekly
    /// secondary with no width.
    private func claude(_ account: AccountKey?, reset: Date?, used: Double? = 30,
                        fiveHour: Bool = true, split: WeeklySplit? = nil) -> QuotaSnapshot {
        QuotaSnapshot(tool: .claude,
                      primaryUsedPct: fiveHour ? 12 : nil,
                      primaryResetsAt: fiveHour ? d("2026-11-06T15:00:00Z") : nil,
                      primaryWindowSeconds: 18_000,
                      secondaryUsedPct: used, secondaryResetsAt: reset,
                      rateLimitReached: fiveHour ? false : nil,
                      accountKey: account, weeklySplit: split)
    }

    private func row(_ key: String?, _ name: String?, limit: Double?, usage: Double?)
        -> WeeklySplit.Row {
        WeeklySplit.Row(key: key, displayName: name, percentOfLimit: limit, percentOfUsage: usage)!
    }

    private var twoProducts: [WeeklySplit.Row] {
        [row("claude_code", "Claude Code", limit: 31, usage: 74),
         row("chats", "Chats", limit: 11, usage: 26)]
    }

    private func split(_ rows: [WeeklySplit.Row]? = nil, start: Date? = nil,
                       asOf: Date? = nil) -> WeeklySplit {
        WeeklySplit(rows: rows ?? twoProducts, windowStartedAt: start, asOf: asOf)
    }

    @discardableResult
    private func write(_ snapshot: QuotaSnapshot, at iso: String) async throws -> SQLiteStore.PollWrite {
        try await store.writePoll(snapshot: snapshot, now: d(iso))
    }

    private func window(_ account: AccountKey, _ reset: Date,
                        tool: Tool = .claude) async throws -> SQLiteStore.WeeklyWindowRecord {
        let found = try await store.weeklyWindow(tool: tool, account: account, resetNear: reset)
        return try XCTUnwrap(found)
    }

    private func saved(_ account: AccountKey, _ reset: Date) async throws
        -> SQLiteStore.SavedWeeklySplit? {
        let record = try await window(account, reset)
        return try await store.savedWeeklySplit(tool: .claude, account: account, window: record)
    }

    private func count(_ table: String) async throws -> Int {
        try await store.withPool { pool in
            try pool.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0 }
        }
    }

    private func rawRows(_ table: String) async throws -> [String] {
        try await store.withPool { pool in
            try pool.read { db in
                try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY rowid").map(\.description)
            }
        }
    }

    // MARK: - What is saved

    func testSplitSavesBothPercentagesWithItsHeaderReadTimeAndWeeklyTotal() async throws {
        try await write(claude(alice, reset: resetA, used: 42,
                               split: split(start: d("2026-11-03T09:00:00Z"),
                                            asOf: d("2026-11-06T11:58:00Z"))),
                        at: "2026-11-06T12:00:00Z")
        let saved = try await saved(alice, resetA)
        XCTAssertEqual(saved, SQLiteStore.SavedWeeklySplit(
            rows: twoProducts, windowStartedAt: d("2026-11-03T09:00:00Z"),
            asOf: d("2026-11-06T11:58:00Z"), readAt: d("2026-11-06T12:00:00Z"),
            weeklyUsedPct: 42))
    }

    func testShareOnlySplitSavesNoFigureForTheLimit() async throws {
        let shareOnly = [row("claude_code", "Claude Code", limit: nil, usage: 80),
                         row("chats", "Chats", limit: nil, usage: 20)]
        try await write(claude(alice, reset: resetA, split: split(shareOnly)),
                        at: "2026-11-06T12:00:00Z")
        let saved = try await saved(alice, resetA)
        XCTAssertEqual(saved?.rows.map(\.percentOfLimit), [nil, nil])
        XCTAssertEqual(saved?.rows.map(\.percentOfUsage), [80, 20])
        let nulls = try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: """
                    SELECT COUNT(*) FROM claude_weekly_split_rows WHERE percent_of_limit IS NULL
                    """)
            }
        }
        XCTAssertEqual(nulls, 2)
    }

    // MARK: - A later reply that must not change the saved split

    private func saveFirstSplit() async throws -> SQLiteStore.SavedWeeklySplit {
        try await write(claude(alice, reset: resetA, used: 40, split: split()),
                        at: "2026-11-06T12:00:00Z")
        let saved = try await saved(alice, resetA)
        return try XCTUnwrap(saved)
    }

    func testReplyWithNoSplitKeepsTheSavedOne() async throws {
        let first = try await saveFirstSplit()
        try await write(claude(alice, reset: resetA, used: 44), at: "2026-11-06T14:00:00Z")
        let after = try await saved(alice, resetA)
        XCTAssertEqual(after, first)
    }

    func testEmptySplitKeepsTheSavedOne() async throws {
        let first = try await saveFirstSplit()
        try await write(claude(alice, reset: resetA, used: 44, split: split([])),
                        at: "2026-11-06T14:00:00Z")
        let after = try await saved(alice, resetA)
        XCTAssertEqual(after, first)
    }

    func testSplitForAnotherWindowKeepsTheSavedOne() async throws {
        // Week A is recorded with its start; week B saves its own split; a later B reply carries
        // a split whose start is A's.
        try await write(claude(alice, reset: resetA, split: split(start: d("2026-11-03T09:00:00Z"))),
                        at: "2026-11-06T12:00:00Z")
        try await write(claude(alice, reset: resetB, split: split(start: resetA)),
                        at: "2026-11-11T12:00:00Z")
        let first = try await saved(alice, resetB)
        let other = [row("cowork", "Cowork", limit: 5, usage: 100)]
        try await write(claude(alice, reset: resetB,
                               split: split(other, start: d("2026-11-03T09:00:00Z"))),
                        at: "2026-11-11T14:00:00Z")
        let after = try await saved(alice, resetB)
        XCTAssertNotNil(first)
        XCTAssertEqual(after, first)
    }

    func testSplitIsNeverCarriedIntoTheNextWindow() async throws {
        let first = try await saveFirstSplit()
        try await write(claude(alice, reset: resetB, used: 2), at: "2026-11-10T12:00:00Z")
        let next = try await saved(alice, resetB)
        XCTAssertNil(next)
        let kept = try await saved(alice, resetA)
        XCTAssertEqual(kept, first)
    }

    // MARK: - Owners

    func testEachAccountReadsOnlyItsOwnRecordAndSplit() async throws {
        let bobsRows = [row("cowork", "Cowork", limit: 9, usage: 100)]
        try await write(claude(alice, reset: resetA, used: 40, split: split()),
                        at: "2026-11-06T12:00:00Z")
        try await write(claude(bob, reset: resetA, used: 9, split: split(bobsRows)),
                        at: "2026-11-06T12:02:00Z")
        let a = try await window(alice, resetA)
        let b = try await window(bob, resetA)
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertEqual(a.lastUsedPct, 40)
        XCTAssertEqual(b.lastUsedPct, 9)
        let aliceSplit = try await saved(alice, resetA)
        let bobSplit = try await saved(bob, resetA)
        XCTAssertEqual(aliceSplit?.rows, twoProducts)
        XCTAssertEqual(bobSplit?.rows, bobsRows)
    }

    func testReadingWithNoAccountWritesNoRecord() async throws {
        try await write(claude(nil, reset: resetA, split: split()), at: "2026-11-06T12:00:00Z")
        let windows = try await count("weekly_windows")
        let splits = try await count("claude_weekly_split_rows")
        let polls = try await count("poll_snapshots")
        XCTAssertEqual([windows, splits, polls], [0, 0, 1])
    }

    func testUnidentifiedAccountGetsNoRecordAndNoSplit() async throws {
        try await write(claude(.unidentified, reset: resetA, split: split()),
                        at: "2026-11-06T12:00:00Z")
        let windows = try await count("weekly_windows")
        let splits = try await count("claude_weekly_split_rows")
        XCTAssertEqual([windows, splits], [0, 0])
        let found = try await store.weeklyWindow(tool: .claude, account: .unidentified,
                                                 resetNear: resetA)
        XCTAssertNil(found)
    }

    func testReadersEnforceTheOwner() async throws {
        try await write(claude(alice, reset: resetA, split: split()), at: "2026-11-06T12:00:00Z")
        try await write(claude(alice, reset: resetB, split: split()), at: "2026-11-10T12:00:00Z")
        let a = try await window(alice, resetB)
        let asBob = try await store.savedWeeklySplit(tool: .claude, account: bob, window: a)
        let asNobody = try await store.savedWeeklySplit(tool: .claude, account: .unidentified,
                                                        window: a)
        let asCodex = try await store.savedWeeklySplit(tool: .codex, account: alice, window: a)
        let previousAsBob = try await store.previousWeeklyWindow(tool: .claude, account: bob,
                                                                 before: a)
        let windowAsBob = try await store.weeklyWindow(tool: .claude, account: bob,
                                                       resetNear: resetB)
        XCTAssertNil(asBob)
        XCTAssertNil(asNobody)
        XCTAssertNil(asCodex)
        XCTAssertNil(previousAsBob)
        XCTAssertNil(windowAsBob)
        // Bob's own current window, whose only adjoining predecessor is Alice's: still none.
        try await write(claude(bob, reset: resetB), at: "2026-11-10T12:00:00Z")
        let bobsWindow = try await window(bob, resetB)
        let bobsPrevious = try await store.previousWeeklyWindow(tool: .claude, account: bob,
                                                                before: bobsWindow)
        XCTAssertNil(bobsPrevious)
        let own = try await store.savedWeeklySplit(tool: .claude, account: alice, window: a)
        XCTAssertNotNil(own, "the owner still reads it")
    }

    // MARK: - Which readings record a window

    func testClaudeWithNoFiveHourWindowStillRecordsItsWeek() async throws {
        try await write(claude(alice, reset: resetA, used: 55, fiveHour: false),
                        at: "2026-11-06T12:00:00Z")
        let record = try await window(alice, resetA)
        XCTAssertEqual(record.lastUsedPct, 55)
        XCTAssertNil(record.windowSeconds)
        let windows = try await count("weekly_windows")
        let series = try await count("quota_series")
        XCTAssertEqual(windows, 1)
        XCTAssertEqual(series, 0, "the permanent series is unchanged: still no row without a primary")
    }

    func testCodexWeeklyPrimaryIsRecordedWithItsWidth() async throws {
        let reading = QuotaSnapshot(tool: .codex, primaryUsedPct: 20, primaryResetsAt: resetA,
                                    primaryWindowSeconds: 604_800, secondaryUsedPct: nil,
                                    secondaryResetsAt: nil, rateLimitReached: false,
                                    accountKey: alice)
        try await write(reading, at: "2026-11-06T12:00:00Z")
        let record = try await window(alice, resetA, tool: .codex)
        XCTAssertEqual(record.windowSeconds, 604_800)
        XCTAssertEqual(record.lastUsedPct, 20)
        let count = try await count("weekly_windows")
        XCTAssertEqual(count, 1)
    }

    func testCodexWeeklySecondaryIsRecordedWithItsWidth() async throws {
        let reading = QuotaSnapshot(tool: .codex, primaryUsedPct: 4,
                                    primaryResetsAt: d("2026-11-06T15:00:00Z"),
                                    primaryWindowSeconds: 18_000, secondaryUsedPct: 33,
                                    secondaryResetsAt: resetA, secondaryWindowSeconds: 604_800,
                                    rateLimitReached: false, accountKey: alice)
        try await write(reading, at: "2026-11-06T12:00:00Z")
        let record = try await window(alice, resetA, tool: .codex)
        XCTAssertEqual(record.windowSeconds, 604_800)
        XCTAssertEqual(record.lastUsedPct, 33)
        let count = try await count("weekly_windows")
        XCTAssertEqual(count, 1)
    }

    func testSecondaryOfAnotherWidthIsNotWeekly() async throws {
        let fortnight = QuotaSnapshot(tool: .codex, primaryUsedPct: 4,
                                      primaryResetsAt: d("2026-11-06T15:00:00Z"),
                                      primaryWindowSeconds: 18_000, secondaryUsedPct: 33,
                                      secondaryResetsAt: resetA, secondaryWindowSeconds: 1_209_600,
                                      rateLimitReached: false, accountKey: alice)
        XCTAssertNil(fortnight.weeklyWindow)
        try await write(fortnight, at: "2026-11-06T12:00:00Z")
        let count = try await count("weekly_windows")
        XCTAssertEqual(count, 0)
    }

    func testWeeklyWithNoResetIsNotRecorded() async throws {
        try await write(claude(alice, reset: nil, used: 0, split: split()),
                        at: "2026-11-06T12:00:00Z")
        let windows = try await count("weekly_windows")
        let splits = try await count("claude_weekly_split_rows")
        XCTAssertEqual([windows, splits], [0, 0])
    }

    // MARK: - Two ends

    func testEarlyResetGivesTheOldWindowAnObservedEnd() async throws {
        try await write(claude(alice, reset: resetA), at: "2026-11-06T12:00:00Z")
        try await write(claude(alice, reset: d("2026-11-15T10:00:00Z"), used: 1),
                        at: "2026-11-08T10:00:00Z")
        let old = try await window(alice, resetA)
        XCTAssertEqual(old.observedEndAt, d("2026-11-08T10:00:00Z"))
        XCTAssertEqual(old.end, d("2026-11-08T10:00:00Z"))
        XCTAssertLessThan(old.end, old.scheduledResetAt)
    }

    func testOrdinaryResetFirstSeenDaysLaterLeavesNoObservedEnd() async throws {
        // A Mac that slept through the reset.
        try await write(claude(alice, reset: resetA), at: "2026-11-09T20:00:00Z")
        try await write(claude(alice, reset: resetB, used: 3), at: "2026-11-13T08:00:00Z")
        let old = try await window(alice, resetA)
        XCTAssertNil(old.observedEndAt)
        XCTAssertEqual(old.end, resetA)
    }

    func testWindowThatDropsOutAndReturnsIsNotEnded() async throws {
        try await write(claude(alice, reset: resetA), at: "2026-11-06T12:00:00Z")
        try await write(claude(alice, reset: nil, used: nil), at: "2026-11-06T13:00:00Z")
        try await write(claude(alice, reset: resetA, used: 31), at: "2026-11-06T14:00:00Z")
        let record = try await window(alice, resetA)
        XCTAssertNil(record.observedEndAt)
        XCTAssertEqual(record.lastSeenAt, d("2026-11-06T14:00:00Z"))
        let count = try await count("weekly_windows")
        XCTAssertEqual(count, 1)
    }

    func testObservedEndFollowsTheSightingsAcrossABAB() async throws {
        let resetLater = resetA.addingTimeInterval(3 * 86_400)
        try await write(claude(alice, reset: resetA), at: "2026-11-06T12:00:00Z")
        try await write(claude(alice, reset: resetLater), at: "2026-11-06T13:00:00Z")
        let afterSecond = try await window(alice, resetA)
        XCTAssertEqual(afterSecond.observedEndAt, d("2026-11-06T13:00:00Z"))
        try await write(claude(alice, reset: resetA), at: "2026-11-06T14:00:00Z")
        let afterThird = try await window(alice, resetA)
        XCTAssertNil(afterThird.observedEndAt, "a sighting of a window means it has not ended")
        XCTAssertEqual(afterThird.end, resetA)
        try await write(claude(alice, reset: resetLater), at: "2026-11-06T15:00:00Z")
        let afterFourth = try await window(alice, resetA)
        XCTAssertEqual(afterFourth.observedEndAt, d("2026-11-06T15:00:00Z"))
        XCTAssertEqual(afterFourth.end, d("2026-11-06T15:00:00Z"))
        let later = try await window(alice, resetLater)
        XCTAssertNil(later.observedEndAt, "a reset that moved backwards ended nothing")
    }

    func testBackwardsResetWithAnOlderRecordPresentEndsNothing() async throws {
        let older = resetA.addingTimeInterval(-week)
        try await write(claude(alice, reset: older), at: "2026-10-30T12:00:00Z")
        try await write(claude(alice, reset: resetA), at: "2026-11-04T12:00:00Z")
        try await write(claude(alice, reset: resetA.addingTimeInterval(-2 * 86_400)),
                        at: "2026-11-05T12:00:00Z")
        let a = try await window(alice, resetA)
        let o = try await window(alice, older)
        XCTAssertNil(a.observedEndAt)
        XCTAssertEqual(a.end, resetA)
        XCTAssertNil(o.observedEndAt, "first seen after its reset: no observed end")
        XCTAssertEqual(o.end, older)
    }

    func testReplacementSixtySecondsBeforeTheResetIsNotAnEarlyEndButSixtyOneIs() async throws {
        try await write(claude(alice, reset: resetA), at: "2026-11-09T12:00:00Z")
        try await write(claude(bob, reset: resetA), at: "2026-11-09T12:00:00Z")
        try await write(claude(alice, reset: resetB), at: "2026-11-10T08:59:00Z")
        try await write(claude(bob, reset: resetB), at: "2026-11-10T08:58:59Z")
        let a = try await window(alice, resetA)
        let b = try await window(bob, resetA)
        XCTAssertNil(a.observedEndAt)
        XCTAssertEqual(a.end, resetA)
        XCTAssertEqual(b.observedEndAt, d("2026-11-10T08:58:59Z"))
        XCTAssertEqual(b.end, d("2026-11-10T08:58:59Z"))
    }

    func testDescendingJitterAtTheCutoffCountsAgainstTheLatestReset() async throws {
        try await write(claude(alice, reset: d("2026-11-10T12:00:01Z")), at: "2026-11-10T11:00:00Z")
        try await write(claude(alice, reset: d("2026-11-10T12:00:00Z")), at: "2026-11-10T11:30:00Z")
        try await write(claude(alice, reset: d("2026-11-17T11:59:00Z")), at: "2026-11-10T11:59:00Z")
        let a = try await window(alice, d("2026-11-10T12:00:00Z"))
        XCTAssertEqual(a.scheduledResetAt, d("2026-11-10T12:00:01Z"))
        XCTAssertEqual(a.earliestResetAt, d("2026-11-10T12:00:00Z"))
        XCTAssertEqual(a.observedEndAt, d("2026-11-10T11:59:00Z"))
        XCTAssertEqual(a.end, d("2026-11-10T11:59:00Z"))
    }

    func testDriftingResetsDoNotChainIntoOneWindow() async throws {
        for (offset, poll) in [(0, "12:00"), (50, "12:10"), (100, "12:20"), (150, "12:30")] {
            try await write(claude(alice, reset: resetA.addingTimeInterval(TimeInterval(offset))),
                            at: "2026-11-06T\(poll):00Z")
        }
        let count = try await count("weekly_windows")
        XCTAssertEqual(count, 2, "the span cap of 120 s opens a second record at +150 s")
        let first = try await window(alice, resetA)
        XCTAssertEqual(first.earliestResetAt, resetA)
        XCTAssertEqual(first.scheduledResetAt, resetA.addingTimeInterval(100))
        XCTAssertNil(first.observedEndAt, "+150 s is not more than 60 s past +100 s")
        XCTAssertEqual(first.end, resetA.addingTimeInterval(100))
    }

    func testSameSecondSightingsThenRelaunchThenANewWindowEndsOnlyTheLatestSighting() async throws {
        // A is created first, so neither creation order nor time can tell the two sightings in
        // one second apart: only the sighting number can.
        let resetLater = resetA.addingTimeInterval(86_400)
        try await write(claude(alice, reset: resetA), at: "2026-11-06T11:00:00Z")
        try await write(claude(alice, reset: resetLater), at: "2026-11-06T12:00:00Z")
        try await write(claude(alice, reset: resetA), at: "2026-11-06T12:00:00Z")
        store = try SQLiteStore(path: dbPath)
        let resetC = resetLater.addingTimeInterval(week)
        try await write(claude(alice, reset: resetC), at: "2026-11-07T12:00:00Z")
        let a = try await window(alice, resetA)
        let b = try await window(alice, resetLater)
        XCTAssertEqual(a.observedEndAt, d("2026-11-07T12:00:00Z"))
        XCTAssertEqual(a.end, d("2026-11-07T12:00:00Z"))
        XCTAssertNil(b.observedEndAt)
        XCTAssertEqual(b.end, resetLater)
    }

    func testReplacementIsJudgedByTheResolvedWindowsLatestReset() async throws {
        // One Codex owner, resets at +200, 0, +60, +120, +170 s: B opens at +200, A groups 0 to
        // +120, and +170 can only rejoin B (A would exceed the 120 s span). B's latest reset,
        // +200, is 80 s past A's, so A was replaced at the fifth poll.
        func codex(_ offset: TimeInterval) -> QuotaSnapshot {
            QuotaSnapshot(tool: .codex, primaryUsedPct: 10,
                          primaryResetsAt: resetA.addingTimeInterval(offset),
                          primaryWindowSeconds: 604_800, secondaryUsedPct: nil,
                          secondaryResetsAt: nil, rateLimitReached: false, accountKey: alice)
        }
        for (offset, poll) in [(200.0, "12:00"), (0, "12:10"), (60, "12:20"), (120, "12:30"),
                               (170, "12:40")] {
            try await write(codex(offset), at: "2026-11-06T\(poll):00Z")
        }
        let a = try await window(alice, resetA, tool: .codex)
        let b = try await window(alice, resetA.addingTimeInterval(200), tool: .codex)
        XCTAssertEqual(a.scheduledResetAt, resetA.addingTimeInterval(120))
        XCTAssertEqual(b.earliestResetAt, resetA.addingTimeInterval(170))
        XCTAssertEqual(a.observedEndAt, d("2026-11-06T12:40:00Z"))
        XCTAssertEqual(a.end, d("2026-11-06T12:40:00Z"))
        XCTAssertNil(b.observedEndAt)
        XCTAssertEqual(b.end, resetA.addingTimeInterval(200))
    }

    func testUnstartedWeeklyPrimaryDoesNotHideAStartedWeeklySecondary() async throws {
        for (account, width) in [(alice, 604_800 as Int?), (bob, nil)] {
            let reading = QuotaSnapshot(tool: .codex, primaryUsedPct: 0, primaryResetsAt: nil,
                                        primaryWindowSeconds: 604_800, secondaryUsedPct: 33,
                                        secondaryResetsAt: resetA, secondaryWindowSeconds: width,
                                        rateLimitReached: false, accountKey: account)
            try await write(reading, at: "2026-11-06T12:00:00Z")
            let record = try await window(account, resetA, tool: .codex)
            XCTAssertEqual(record.lastUsedPct, 33)
            XCTAssertEqual(record.windowSeconds, width)
        }
        let count = try await count("weekly_windows")
        XCTAssertEqual(count, 2)
    }

    func testAmbiguousMatchChangesNothingAndThePollStillCommits() async throws {
        try await write(claude(alice, reset: resetA), at: "2026-11-06T12:00:00Z")
        try await write(claude(alice, reset: resetA.addingTimeInterval(100)),
                        at: "2026-11-06T12:10:00Z")
        let before = try await rawRows("weekly_windows")
        try await write(claude(alice, reset: resetA.addingTimeInterval(50), used: 77,
                               split: split()),
                        at: "2026-11-06T12:20:00Z")
        let after = try await rawRows("weekly_windows")
        XCTAssertEqual(after, before)
        let splits = try await count("claude_weekly_split_rows")
        let polls = try await count("poll_snapshots")
        XCTAssertEqual([splits, polls], [0, 3])
    }

    // MARK: - Last week

    func testLastWeekWhenThePreviousRecordAdjoins() async throws {
        try await write(claude(alice, reset: resetA), at: "2026-11-06T12:00:00Z")
        try await write(claude(alice, reset: resetB), at: "2026-11-11T12:00:00Z")
        let current = try await window(alice, resetB)
        let previous = try await store.previousWeeklyWindow(tool: .claude, account: alice,
                                                            before: current)
        XCTAssertEqual(previous?.scheduledResetAt, resetA)
    }

    func testNoLastWeekAfterAGapOfWeeks() async throws {
        try await write(claude(alice, reset: resetA), at: "2026-11-06T12:00:00Z")
        let later = resetA.addingTimeInterval(3 * week)
        try await write(claude(alice, reset: later), at: "2026-11-27T12:00:00Z")
        let current = try await window(alice, later)
        let previous = try await store.previousWeeklyWindow(tool: .claude, account: alice,
                                                            before: current)
        XCTAssertNil(previous)
    }

    func testAdjacencyThresholdIsSixtySeconds() async throws {
        try await write(claude(alice, reset: resetA), at: "2026-11-06T12:00:00Z")
        try await write(claude(bob, reset: resetA), at: "2026-11-06T12:00:00Z")
        let alicesNext = resetA.addingTimeInterval(week + 60)
        let bobsNext = resetA.addingTimeInterval(week + 61)
        try await write(claude(alice, reset: alicesNext), at: "2026-11-11T12:00:00Z")
        try await write(claude(bob, reset: bobsNext), at: "2026-11-11T12:00:00Z")
        let aliceCurrent = try await window(alice, alicesNext)
        let bobCurrent = try await window(bob, bobsNext)
        let alicePrevious = try await store.previousWeeklyWindow(tool: .claude, account: alice,
                                                                 before: aliceCurrent)
        let bobPrevious = try await store.previousWeeklyWindow(tool: .claude, account: bob,
                                                               before: bobCurrent)
        XCTAssertEqual(alicePrevious?.scheduledResetAt, resetA, "a 60 s gap adjoins")
        XCTAssertNil(bobPrevious, "a 61 s gap does not")
    }

    // MARK: - Lasting

    func testRecordAndLastMeterReadingSurviveARelaunch() async throws {
        try await write(claude(alice, reset: resetA, used: 37), at: "2026-11-06T12:00:00Z")
        store = try SQLiteStore(path: dbPath)
        let record = try await window(alice, resetA)
        XCTAssertEqual(record.lastUsedPct, 37)
        XCTAssertEqual(record.lastUsedAt, d("2026-11-06T12:00:00Z"))
        XCTAssertEqual(record.firstSeenAt, d("2026-11-06T12:00:00Z"))
        XCTAssertEqual(record.scheduledResetAt, resetA)
        XCTAssertEqual(record.start, resetA.addingTimeInterval(-week))
    }

    func testLatestPollsWindowIsRecoveredExactlyIncludingNone() async throws {
        try await write(claude(alice, reset: resetA, used: 40), at: "2026-11-06T12:00:00Z")
        // Another account's later poll does not move Alice's latest poll.
        try await write(claude(bob, reset: resetB, used: 5), at: "2026-11-06T12:05:00Z")
        store = try SQLiteStore(path: dbPath)
        let a = try await window(alice, resetA)
        let found = try await store.weeklyWindowOfLatestPoll(tool: .claude, account: alice)
        XCTAssertEqual(found?.id, a.id)

        // A poll with no weekly window in the very same second resolved to none.
        try await write(claude(alice, reset: nil, used: nil), at: "2026-11-06T12:00:00Z")
        store = try SQLiteStore(path: dbPath)
        let none = try await store.weeklyWindowOfLatestPoll(tool: .claude, account: alice)
        XCTAssertNil(none)

        // An ambiguous reset resolved to none too.
        try await write(claude(alice, reset: resetA.addingTimeInterval(100)),
                        at: "2026-11-06T13:00:00Z")
        let second = try await window(alice, resetA.addingTimeInterval(100))
        let latest = try await store.weeklyWindowOfLatestPoll(tool: .claude, account: alice)
        XCTAssertEqual(latest?.id, second.id)
        try await write(claude(alice, reset: resetA.addingTimeInterval(50)),
                        at: "2026-11-06T14:00:00Z")
        store = try SQLiteStore(path: dbPath)
        let ambiguous = try await store.weeklyWindowOfLatestPoll(tool: .claude, account: alice)
        XCTAssertNil(ambiguous)
        let nobody = try await store.weeklyWindowOfLatestPoll(tool: .claude, account: .unidentified)
        XCTAssertNil(nobody)
    }

    /// The clock moved back between two sightings of one window: the earlier-numbered poll has
    /// the later time, so the launch restore picks it, and after retention only the later-numbered
    /// one survives. Either way the window it resolved to is found, with its saved products.
    func testLatestPollsWindowSurvivesABackwardClockAndRetention() async throws {
        try await write(claude(alice, reset: resetA, used: 40, split: split()),
                        at: "2026-11-06T12:01:00Z")
        try await write(claude(alice, reset: resetA, used: 41), at: "2026-11-06T12:00:00Z")
        let w = try await window(alice, resetA)
        for step in ["reopened", "after retention"] {
            if step == "after retention" { try await store.runRetentionCleanup() }
            store = try SQLiteStore(path: dbPath)
            let restored = try await store.readLatestPollSnapshot(tool: .claude, account: alice)
            XCTAssertEqual(restored?.polledAt,
                           d(step == "reopened" ? "2026-11-06T12:01:00Z" : "2026-11-06T12:00:00Z"),
                           step)
            let found = try await store.weeklyWindowOfLatestPoll(tool: .claude, account: alice)
            let record = try XCTUnwrap(found, step)
            XCTAssertEqual(record.id, w.id, step)
            let products = try await store.savedWeeklySplit(tool: .claude, account: alice,
                                                            window: record)
            XCTAssertEqual(products?.rows, twoProducts, step)
        }
        // Retention took the older poll's link with its row.
        let links = try await count("weekly_window_polls")
        XCTAssertEqual(links, 1)
    }

    func testSplitKeepsItsOwnTotalAndTime() async throws {
        try await write(claude(alice, reset: resetA, used: 40, split: split()),
                        at: "2026-11-06T12:00:00Z")
        try await write(claude(alice, reset: resetA, used: 45), at: "2026-11-06T13:00:00Z")
        try await write(claude(alice, reset: resetA, used: nil), at: "2026-11-06T14:00:00Z")
        store = try SQLiteStore(path: dbPath)
        let saved = try await saved(alice, resetA)
        XCTAssertEqual(saved?.weeklyUsedPct, 40)
        XCTAssertEqual(saved?.readAt, d("2026-11-06T12:00:00Z"))
        let record = try await window(alice, resetA)
        XCTAssertEqual(record.lastUsedPct, 45)
        XCTAssertEqual(record.lastUsedAt, d("2026-11-06T13:00:00Z"))
        XCTAssertEqual(record.lastSeenAt, d("2026-11-06T14:00:00Z"))
    }

    /// A database written by a `v28` build keeps its rows and gains three empty tables.
    func testV29MigrationIsAdditive() throws {
        let path = NSTemporaryDirectory().appending("kvotar-weekly-v29-\(UUID().uuidString).db")
        defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }

        var migrator = DatabaseMigrator()
        SQLiteStore.registerMigrations(&migrator)
        let pool = try DatabasePool(path: path)
        try migrator.migrate(pool, upTo: "v28_local_session_account")
        let tables = ["poll_snapshots", "quota_series", "known_accounts"]
        try pool.write { db in
            try db.execute(sql: """
                INSERT INTO poll_snapshots (tool, polled_at, secondary_used_pct, secondary_resets_at,
                                            account_key, plan_type)
                VALUES ('claude', 1793000000, 41.0, 1793300000, 'acct-one', 'max')
                """)
            try db.execute(sql: """
                INSERT INTO quota_series (tool, polled_at, primary_used_pct, primary_resets_at,
                                          secondary_used_pct, secondary_resets_at, account_key)
                VALUES ('claude', 1793000000, 12.0, 1793018000, 41.0, 1793300000, 'acct-one')
                """)
            try db.execute(sql: """
                INSERT INTO known_accounts (tool, account_key, kind, email, plan_type,
                                            first_seen_at, last_seen_at)
                VALUES ('claude', 'acct-one', 'identified', NULL, 'max', 1792000000, 1793000000)
                """)
        }
        func dump() throws -> [String] {
            try pool.read { db in
                try tables.flatMap { table in
                    try Row.fetchAll(db, sql: "SELECT * FROM \(table)").map { "\(table) \($0)" }
                }
            }
        }
        let before = try dump()

        try migrator.migrate(pool)

        XCTAssertEqual(try dump(), before)
        try pool.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM weekly_windows"), 0)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM weekly_window_polls"), 0)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM claude_weekly_split_rows"), 0)
            XCTAssertEqual(try String.fetchOne(
                db, sql: "SELECT value FROM settings WHERE key = 'schema_version'"), "29")
        }
    }

    // MARK: - When a split belongs to the window

    func testForeignSplitCannotTouchTheNewWindow() async throws {
        let startA = d("2026-11-03T09:00:00Z")
        try await write(claude(alice, reset: resetA, split: split(start: startA,
                                                                   asOf: d("2026-11-06T11:00:00Z"))),
                        at: "2026-11-06T12:00:00Z")
        let splitA = try await saved(alice, resetA)
        // Week B's first reply still carries week A's split.
        try await write(claude(alice, reset: resetB, used: 1,
                               split: split(start: startA, asOf: d("2026-11-06T11:00:00Z"))),
                        at: "2026-11-11T12:00:00Z")
        let bAfterTwo = try await window(alice, resetB)
        let bSplitAfterTwo = try await saved(alice, resetB)
        let aAfterTwo = try await saved(alice, resetA)
        XCTAssertNil(bSplitAfterTwo)
        XCTAssertNil(bAfterTwo.providerStartedAt)
        XCTAssertEqual(aAfterTwo, splitA)
        // Then B's own.
        let ownRows = [row("claude_code", "Claude Code", limit: 1, usage: 100)]
        try await write(claude(alice, reset: resetB, used: 1,
                               split: split(ownRows, start: resetA, asOf: d("2026-11-11T13:58:00Z"))),
                        at: "2026-11-11T14:00:00Z")
        let bAfterThree = try await window(alice, resetB)
        let bSplitAfterThree = try await saved(alice, resetB)
        let aAfterThree = try await saved(alice, resetA)
        XCTAssertEqual(bSplitAfterThree?.rows, ownRows)
        XCTAssertEqual(bAfterThree.providerStartedAt, resetA)
        XCTAssertEqual(aAfterThree, splitA)
    }

    // A start with a fraction: belonging and freshness compare the whole second the writer has
    // always compared (step B's rule); the fraction is kept beside it for a report's bound only.

    /// Week A's start is S + 0.4 s. Week B's first reply carries a start exactly 60 s earlier,
    /// at S − 60 + 0.4 s, with no start accepted for B yet: within 60 s of A's start, so it is
    /// A's split, and B saves nothing.
    func testAForeignSplitSixtySecondsBeforeAFractionalStartIsRejected() async throws {
        let s = d("2026-11-05T09:00:00Z")
        try await write(claude(alice, reset: resetA,
                               split: split(start: s.addingTimeInterval(0.4),
                                            asOf: d("2026-11-06T11:00:00Z"))),
                        at: "2026-11-06T12:00:00Z")
        let splitA = try await saved(alice, resetA)
        let recordA = try await window(alice, resetA)
        XCTAssertEqual(recordA.providerStartedAt, s, "the whole second, as step B keeps it")
        XCTAssertEqual(try XCTUnwrap(recordA.providerStartedExact).timeIntervalSince1970,
                       s.timeIntervalSince1970 + 0.4, accuracy: 0.001)
        XCTAssertEqual(splitA?.windowStartedAt, s, "the saved split keeps its start")

        let foreign = [row("cowork", "Cowork", limit: 2, usage: 100)]
        try await write(claude(alice, reset: resetB, used: 1,
                               split: split(foreign, start: s.addingTimeInterval(-60 + 0.4))),
                        at: "2026-11-11T12:00:00Z")
        let splitB = try await saved(alice, resetB)
        let recordB = try await window(alice, resetB)
        let splitAAfter = try await saved(alice, resetA)
        XCTAssertNil(splitB, "no product rows saved for B")
        XCTAssertNil(recordB.providerStartedAt)
        XCTAssertNil(recordB.providerStartedExact)
        XCTAssertEqual(splitAAfter, splitA)
    }

    /// A later reply for week A omits its start and carries new rows with an as-of exactly 60 s
    /// before the accepted start: not stale, so the new rows replace the old.
    func testAStartlessUpdateSixtySecondsBeforeAFractionalStartIsSaved() async throws {
        let s = d("2026-11-05T09:00:00Z")
        try await write(claude(alice, reset: resetA,
                               split: split(start: s.addingTimeInterval(0.4),
                                            asOf: d("2026-11-06T11:00:00Z"))),
                        at: "2026-11-06T12:00:00Z")
        let updated = [row("claude_code", "Claude Code", limit: 40, usage: 90),
                       row("chats", "Chats", limit: 4, usage: 10)]
        try await write(claude(alice, reset: resetA, used: 44,
                               split: split(updated, asOf: s.addingTimeInterval(-60 + 0.4))),
                        at: "2026-11-06T13:00:00Z")
        let after = try await saved(alice, resetA)
        XCTAssertEqual(after?.rows, updated)
        XCTAssertNil(after?.windowStartedAt)
        let record = try await window(alice, resetA)
        XCTAssertEqual(record.providerStartedAt, s)
        XCTAssertEqual(try XCTUnwrap(record.providerStartedExact).timeIntervalSince1970,
                       s.timeIntervalSince1970 + 0.4, accuracy: 0.001)
    }

    /// The latest reported reset is kept exact beside its whole second; matching uses the whole
    /// second, and an earlier jitter never replaces the exact latest.
    func testTheLatestResetIsKeptExact() async throws {
        try await write(claude(alice, reset: resetA.addingTimeInterval(0.7)),
                        at: "2026-11-06T12:00:00Z")
        try await write(claude(alice, reset: resetA.addingTimeInterval(-20.3)),
                        at: "2026-11-06T13:00:00Z")
        let record = try await window(alice, resetA)
        XCTAssertEqual(record.scheduledResetAt, resetA)
        XCTAssertEqual(try XCTUnwrap(record.scheduledResetExact).timeIntervalSince1970,
                       resetA.timeIntervalSince1970 + 0.7, accuracy: 0.001)
        XCTAssertEqual(record.periodStart.timeIntervalSince1970,
                       resetA.timeIntervalSince1970 + 0.7 - week, accuracy: 0.001)
        XCTAssertEqual(record.start, resetA.addingTimeInterval(-week))
    }

    /// A later reading of the same whole second with a smaller fraction never moves the exact
    /// reset back; a larger one moves it forward.
    func testASameSecondResetKeepsTheLargerExactValue() async throws {
        try await write(claude(alice, reset: resetA.addingTimeInterval(0.7)),
                        at: "2026-11-06T12:00:00Z")
        try await write(claude(alice, reset: resetA), at: "2026-11-06T13:00:00Z")
        var record = try await window(alice, resetA)
        XCTAssertEqual(try XCTUnwrap(record.scheduledResetExact).timeIntervalSince1970,
                       resetA.timeIntervalSince1970 + 0.7, accuracy: 0.001)
        try await write(claude(alice, reset: resetA.addingTimeInterval(0.9)),
                        at: "2026-11-06T14:00:00Z")
        record = try await window(alice, resetA)
        XCTAssertEqual(try XCTUnwrap(record.scheduledResetExact).timeIntervalSince1970,
                       resetA.timeIntervalSince1970 + 0.9, accuracy: 0.001)
        XCTAssertEqual(record.scheduledResetAt, resetA)
    }

    func testSplitWithNoStartIsSaved() async throws {
        try await write(claude(alice, reset: resetA, split: split(asOf: d("2026-11-06T11:00:00Z"))),
                        at: "2026-11-06T12:00:00Z")
        let saved = try await saved(alice, resetA)
        XCTAssertEqual(saved?.rows, twoProducts)
        XCTAssertNil(saved?.windowStartedAt)
        let record = try await window(alice, resetA)
        XCTAssertNil(record.providerStartedAt)
    }

    func testStartLaterThanTheFallbackIsSavedAndKept() async throws {
        let start = d("2026-11-04T15:00:00Z")
        try await write(claude(alice, reset: resetA, split: split(start: start)),
                        at: "2026-11-06T12:00:00Z")
        let saved = try await saved(alice, resetA)
        XCTAssertEqual(saved?.windowStartedAt, start)
        let record = try await window(alice, resetA)
        XCTAssertEqual(record.providerStartedAt, start)
        XCTAssertEqual(record.start, start)
    }

    func testStartTwoMinutesEarlierThanTheFallbackIsSavedAndKept() async throws {
        let start = d("2026-11-03T08:58:00Z")
        try await write(claude(alice, reset: resetA, split: split(start: start)),
                        at: "2026-11-06T12:00:00Z")
        let saved = try await saved(alice, resetA)
        XCTAssertEqual(saved?.rows, twoProducts)
        let record = try await window(alice, resetA)
        XCTAssertEqual(record.start, start)
    }

    func testStartOfAnotherRecordedWindowIsNotSaved() async throws {
        let older = resetA.addingTimeInterval(-week)
        try await write(claude(alice, reset: older), at: "2026-10-30T12:00:00Z")
        try await write(claude(alice, reset: resetA, split: split(start: older.addingTimeInterval(-week))),
                        at: "2026-11-04T12:00:00Z")
        let saved = try await saved(alice, resetA)
        XCTAssertNil(saved)
        let record = try await window(alice, resetA)
        XCTAssertNil(record.providerStartedAt)
    }

    func testAsOfBeforeTheWindowStartIsNotSaved() async throws {
        try await write(claude(alice, reset: resetA,
                               split: split(start: d("2026-11-03T09:00:00Z"),
                                            asOf: d("2026-11-02T20:00:00Z"))),
                        at: "2026-11-06T12:00:00Z")
        let saved = try await saved(alice, resetA)
        XCTAssertNil(saved)
        let record = try await window(alice, resetA)
        XCTAssertNil(record.providerStartedAt)
    }

    func testStartInTheFutureOrAtTheResetIsNotSaved() async throws {
        try await write(claude(alice, reset: resetA, split: split(start: d("2026-11-06T12:02:00Z"))),
                        at: "2026-11-06T12:00:00Z")
        // 59 s before the reset, so only the reset bound can refuse this start, not the future one.
        try await write(claude(bob, reset: resetA, split: split(start: resetA)),
                        at: "2026-11-10T08:59:01Z")
        let aliceSplit = try await saved(alice, resetA)
        let bobSplit = try await saved(bob, resetA)
        XCTAssertNil(aliceSplit)
        XCTAssertNil(bobSplit)
    }

    func testStaleSplitAgainstAKnownStartKeepsTheSavedOne() async throws {
        let start = d("2026-11-05T09:00:00Z")
        try await write(claude(alice, reset: resetA, used: 20,
                               split: split(start: start, asOf: d("2026-11-06T11:00:00Z"))),
                        at: "2026-11-06T12:00:00Z")
        let first = try await saved(alice, resetA)
        // No start, and an as-of between the fallback (3 Nov) and the known start (5 Nov).
        let stale = [row("cowork", "Cowork", limit: 3, usage: 100)]
        try await write(claude(alice, reset: resetA, used: 50,
                               split: split(stale, asOf: d("2026-11-04T09:00:00Z"))),
                        at: "2026-11-06T13:00:00Z")
        let after = try await saved(alice, resetA)
        XCTAssertEqual(after, first)
        let record = try await window(alice, resetA)
        XCTAssertEqual(record.providerStartedAt, start)
        XCTAssertEqual(record.lastUsedPct, 50)
        XCTAssertEqual(record.lastUsedAt, d("2026-11-06T13:00:00Z"))
    }

    func testBadSplitOnAnAccountSwitchStillCommitsTheNewOwner() async throws {
        try await write(claude(alice, reset: resetA, split: split()), at: "2026-11-06T12:00:00Z")
        let first = try await saved(alice, resetA)
        let outcome = try await write(claude(bob, reset: resetA, used: 9, split: split([])),
                                      at: "2026-11-06T12:02:00Z")
        XCTAssertEqual(outcome.change, .switched)
        let bobs = try await window(bob, resetA)
        XCTAssertEqual(bobs.lastUsedPct, 9)
        let bobSplit = try await saved(bob, resetA)
        let aliceSplit = try await saved(alice, resetA)
        XCTAssertNil(bobSplit)
        XCTAssertEqual(aliceSplit, first)
    }

    // MARK: - Replacement

    func testReplacementIsWhole() async throws {
        let three = [row("claude_code", "Claude Code", limit: 20, usage: 50),
                     row("chats", "Chats", limit: 12, usage: 30),
                     row("cowork", "Cowork", limit: 8, usage: 20)]
        try await write(claude(alice, reset: resetA, used: 40,
                               split: split(three, start: d("2026-11-03T09:00:00Z"),
                                            asOf: d("2026-11-06T11:00:00Z"))),
                        at: "2026-11-06T12:00:00Z")
        let two = [row("chats", "Chats", limit: 15, usage: 35),
                   row("claude_code", "Claude Code", limit: 28, usage: 65)]
        try await write(claude(alice, reset: resetA, used: 43,
                               split: split(two, start: d("2026-11-03T09:01:00Z"),
                                            asOf: d("2026-11-06T13:00:00Z"))),
                        at: "2026-11-06T13:02:00Z")
        let saved = try await saved(alice, resetA)
        XCTAssertEqual(saved, SQLiteStore.SavedWeeklySplit(
            rows: two, windowStartedAt: d("2026-11-03T09:01:00Z"),
            asOf: d("2026-11-06T13:00:00Z"), readAt: d("2026-11-06T13:02:00Z"), weeklyUsedPct: 43))
        let stored = try await count("claude_weekly_split_rows")
        XCTAssertEqual(stored, 2)
    }

    func testTwoWritesInOneSecondAndARepeatedKey() async throws {
        try await write(claude(alice, reset: resetA, used: 40, split: split()),
                        at: "2026-11-06T12:00:00Z")
        let repeated = [row("claude_code", "Claude Code", limit: 10, usage: 50),
                        row("claude_code", "Claude Code", limit: 12, usage: 50)]
        try await write(claude(alice, reset: resetA, used: 41, split: split(repeated)),
                        at: "2026-11-06T12:00:00Z")
        let saved = try await saved(alice, resetA)
        XCTAssertEqual(saved?.rows, repeated)
        XCTAssertEqual(saved?.weeklyUsedPct, 41)
    }
}
