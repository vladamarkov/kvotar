import XCTest
@testable import KvotarCore

/// One account per History page (docs/spec/history.md, "Opening and living"): the limit read and the
/// work read each look the owner up in their own transaction, and the page is returned only when
/// both agree with a look taken after them. Switches are committed between the two reads, after
/// both, and on an account's first proof. Every reading, request and account is invented.
final class HistoryPageFactsTests: XCTestCase {

    /// Wednesday 2027-01-20 12:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_800_144_000 + 3.5 * 86_400)
    private let minute: TimeInterval = 60
    private let day: TimeInterval = 86_400
    private let accountA = AccountKey.identified(tool: .claude, userId: "user-synthetic-a", workspaceId: "ws-a")
    private let accountB = AccountKey.identified(tool: .claude, userId: "user-synthetic-b", workspaceId: "ws-b")

    private var dbPath: String!
    private var store: SQLiteStore!
    private var requests = 0

    override func setUpWithError() throws {
        dbPath = NSTemporaryDirectory().appending("kvotar-page-facts-\(UUID().uuidString).db")
        store = try SQLiteStore(path: dbPath)
    }

    override func tearDown() {
        SQLiteStore.historyWorkHookForTesting = nil
        SQLiteStore.historyEvidenceFaultForTesting = nil
        store = nil
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + s) }
    }

    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    // MARK: Fixtures

    private func reading(at: Date, weekly: Double, reset: Date, account: AccountKey) -> QuotaSnapshot {
        let fiveReset = Date(timeIntervalSince1970:
            (at.timeIntervalSince1970 / 18_000).rounded(.down) * 18_000 + 18_000)
        return QuotaSnapshot(
            tool: .claude, primaryUsedPct: 10, primaryResetsAt: fiveReset, primaryWindowSeconds: 18_000,
            secondaryUsedPct: weekly, secondaryResetsAt: reset, secondaryWindowSeconds: nil,
            rateLimitReached: false, extraUsage: ExtraUsage(isEnabled: false, currency: "USD", currencyExponent: 2),
            accountKey: account)
    }

    private func poll(from: Date, to: Date, weekly: Double, reset: Date, account: AccountKey) async throws {
        var at = from
        while at <= to {
            try await store.writePoll(snapshot: reading(at: at, weekly: weekly, reset: reset, account: account), now: at)
            at = at.addingTimeInterval(120)
        }
    }

    private func request(_ at: Date, input: Int, account: AccountKey) async throws {
        requests += 1
        var event = TokenEvent(tool: .claude, sessionId: "session-\(requests)", project: "/work/a",
                               model: "exact-model", surfaceBucket: "CLI", startedAt: at, inputTokens: input,
                               outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0, recordedAt: at,
                               dedupKey: "request-\(requests)")
        event.accountKey = account
        try await store.writeTokenEvents([event])
    }

    /// A's week ended ten days ago at 74 %, B's five days ago at 81 %; A worked 100 tokens and B
    /// 7,000. A is polled last, so A is live.
    private func twoAccounts() async throws {
        let endA = now.addingTimeInterval(-10 * day), endB = now.addingTimeInterval(-5 * day)
        try await poll(from: endA.addingTimeInterval(-30 * minute), to: endA.addingTimeInterval(-minute),
                       weekly: 74, reset: endA, account: accountA)
        try await poll(from: endB.addingTimeInterval(-30 * minute), to: endB.addingTimeInterval(-minute),
                       weekly: 81, reset: endB, account: accountB)
        try await request(now.addingTimeInterval(-2 * day), input: 100, account: accountA)
        try await request(now.addingTimeInterval(-2 * day), input: 7_000, account: accountB)
        try await poll(from: now.addingTimeInterval(-10 * minute), to: now.addingTimeInterval(-10 * minute),
                       weekly: 20, reset: now.addingTimeInterval(4 * day), account: accountA)
    }

    /// Makes an account live, as a poll of it does: callable from a reader's hook.
    private struct Switcher: Sendable {
        let store: SQLiteStore
        let now: Date
        func to(_ account: AccountKey, minutesAgo: Double) async {
            let at = now.addingTimeInterval(-minutesAgo * 60)
            let fiveReset = Date(timeIntervalSince1970: (at.timeIntervalSince1970 / 18_000).rounded(.down) * 18_000 + 18_000)
            try? await store.writePoll(snapshot: QuotaSnapshot(
                tool: .claude, primaryUsedPct: 10, primaryResetsAt: fiveReset, primaryWindowSeconds: 18_000,
                secondaryUsedPct: 20, secondaryResetsAt: now.addingTimeInterval(4 * 86_400),
                secondaryWindowSeconds: nil, rateLimitReached: false,
                extraUsage: ExtraUsage(isEnabled: false, currency: "USD", currencyExponent: 2),
                accountKey: account), now: at)
        }
    }
    private var switcher: Switcher { Switcher(store: store, now: now) }

    private func reader() async throws -> HistoryReportReader {
        let table = PricingTable(version: "1.0.0", updated: "2026-06-08", models: [:], fallback: [:])
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("page-facts-pricing-\(UUID().uuidString).bundle")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: dir.appendingPathComponent("pricing.json"))
        let engine = EstimatedValueEngine(store: store, bundle: try XCTUnwrap(Bundle(url: dir)))
        await engine.loadPricingTable()
        return HistoryReportReader(store: store, valueEngine: engine)
    }

    private func page(_ reader: HistoryReportReader) async -> HistoryPageFacts? {
        await reader.pageFacts(from: now.addingTimeInterval(-29 * day), until: now, calendar: utc)
    }

    private func peak(_ facts: HistoryPageFacts?) -> Double? { facts?.limits[.claude]?.weekly?.latest?.highWaterPct }
    private func tokens(_ facts: HistoryPageFacts?) -> Int? { facts?.work[.claude]?.work?.tokens }

    /// Runs `body` once, on its first call only.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func first() -> Bool { lock.lock(); defer { lock.unlock() }; let was = done; done = true; return !was }
    }

    // MARK: Tests

    func testOneAccountIsReadWhenNothingChanges() async throws {
        try await twoAccounts()
        let found = await page(try await reader())
        XCTAssertEqual(peak(found), 74)
        XCTAssertEqual(tokens(found), 100)
        XCTAssertEqual(found?.pricesCheckedOn, "2026-06-08")
    }

    /// A switch committed between the limit read and the work read never gives A's limits with
    /// B's work: the attempt is read again, all of it B's.
    func testASwitchBetweenTheReadsIsReadAgain() async throws {
        try await twoAccounts()
        var reader = try await reader()
        let once = Once()
        let switcher = switcher, b = accountB
        reader.betweenPageReadsForTesting = {
            if once.first() { await switcher.to(b, minutesAgo: 5) }
        }
        let found = await page(reader)
        XCTAssertEqual(peak(found), 81, "B's limits")
        XCTAssertEqual(tokens(found), 7_000, "with B's work")
    }

    /// A switch committed after both reads: the look after them finds another owner, and the
    /// page is read again.
    func testASwitchAfterBothReadsIsReadAgain() async throws {
        try await twoAccounts()
        var reader = try await reader()
        let once = Once()
        let switcher = switcher, b = accountB
        reader.afterPageReadsForTesting = {
            if once.first() { await switcher.to(b, minutesAgo: 5) }
        }
        let found = await page(reader)
        XCTAssertEqual(peak(found), 81)
        XCTAssertEqual(tokens(found), 7_000)
    }

    /// An account's first proof between the reads: no account was known for the limit read, one
    /// is for the work read. Read again, under the proven account.
    func testAFirstProofBetweenTheReadsIsReadAgain() async throws {
        try await request(now.addingTimeInterval(-2 * day), input: 300, account: accountA)
        var reader = try await reader()
        let once = Once()
        let before = try await store.historyOwner(tool: .claude)
        XCTAssertNil(before.live, "no account yet")
        let reads = PageReadCounter()
        let switcher = switcher, a = accountA
        reader.betweenPageReadsForTesting = {
            reads.add()
            if once.first() { await switcher.to(a, minutesAgo: 5) }
        }
        let found = await page(reader)
        XCTAssertEqual(reads.count, 2, "the first attempt was thrown away")
        XCTAssertEqual(tokens(found), 300)
        XCTAssertNotNil(found?.limits[.claude]?.coverage.stopsFrom, "the limits are the proven account's")
    }

    /// An owner that keeps changing: out of attempts, no page at all, never a mixed one.
    // MARK: Each read resolves an owner (round 3)

    private struct Refused: Error {}

    /// The work read's owner lookup fails once: that attempt resolved no owner for the work and
    /// is read again, never published as unread work.
    func testAFailedOwnerLookupIsReadAgain() async throws {
        try await twoAccounts()
        var reader = try await reader()
        let attempts = PageReadCounter(), failures = PageReadCounter()
        reader.betweenPageReadsForTesting = { attempts.add() }
        SQLiteStore.historyWorkHookForTesting = { part in
            if part == .owner, failures.count == 0 { failures.add(); throw Refused() }
        }
        let found = await page(reader)
        XCTAssertEqual(attempts.count, 2, "the attempt without an owner is thrown away")
        XCTAssertEqual(found?.work[.claude]?.isUnread, false)
        XCTAssertEqual(tokens(found), 100)
    }

    /// An owner that can never be looked up: out of attempts, no page.
    func testAnOwnerThatCannotBeLookedUpGivesNoPage() async throws {
        try await twoAccounts()
        let reader = try await reader()
        SQLiteStore.historyWorkHookForTesting = { part in if part == .owner { throw Refused() } }
        let found = await page(reader)
        XCTAssertNil(found)
    }

    /// A source that fails after the owner was looked up keeps that owner: the page is published
    /// on the first attempt, its work said to be unread.
    func testASourceFailureAfterTheOwnerIsPublishedAsUnread() async throws {
        try await twoAccounts()
        var reader = try await reader()
        let attempts = PageReadCounter()
        reader.betweenPageReadsForTesting = { attempts.add() }
        SQLiteStore.historyWorkHookForTesting = { part in if part == .cells { throw Refused() } }
        let found = await page(reader)
        XCTAssertEqual(attempts.count, 1)
        XCTAssertEqual(found?.work[.claude]?.isUnread, true, "the unread wording stays")
        XCTAssertEqual(peak(found), 74, "the limits are still A's")
    }

    /// The limits read's first-run lookup fails after the owner was resolved: the page is
    /// published on the first attempt, the stops said to be unread and the rest read; never
    /// thrown away until nothing is shown.
    func testAFailedFirstRunLookupIsPublishedWithStopsUnread() async throws {
        try await twoAccounts()
        var reader = try await reader()
        let attempts = PageReadCounter()
        reader.betweenPageReadsForTesting = { attempts.add() }
        SQLiteStore.historyEvidenceFaultForTesting = { part in if part == .firstRun { throw Refused() } }
        let found = await page(reader)
        XCTAssertEqual(attempts.count, 1, "published on the first attempt")
        XCTAssertEqual(found?.limits[.claude]?.unread, [.stops])
        XCTAssertNil(found?.limits[.claude]?.closed, "not a watched range with no stop")
        XCTAssertEqual(peak(found), 74, "the readings are still A's")
        XCTAssertEqual(found?.work[.claude]?.isUnread, false)
        XCTAssertEqual(tokens(found), 100)
    }

    /// Cancelled during the first tool's limits read (the window closed): the attempt stops at
    /// the next read, so no other limits read, no work read and no pricing follow.
    func testACancelledAttemptStopsAtTheNextRead() async throws {
        try await twoAccounts()
        let reader = try await reader()
        let limitReads = PageReadCounter(), workReads = PageReadCounter()
        SQLiteStore.historyEvidenceFaultForTesting = { part in
            guard part == .firstRun else { return }
            limitReads.add()
            withUnsafeCurrentTask { $0?.cancel() }
        }
        SQLiteStore.historyWorkHookForTesting = { part in if part == .owner { workReads.add() } }
        let found = await page(reader)
        XCTAssertNil(found)
        XCTAssertEqual(limitReads.count, 1, "the other tool's limits are not read")
        XCTAssertEqual(workReads.count, 0, "no work is read")
    }

    /// A read nobody waits for is not repeated: cancelled during an attempt that must be read
    /// again, it returns nothing after that attempt.
    func testACancelledReadIsNotRepeated() async throws {
        try await twoAccounts()
        var reader = try await reader()
        let attempts = PageReadCounter()
        let switcher = switcher, b = accountB, a = accountA
        reader.betweenPageReadsForTesting = {
            attempts.add()
            await switcher.to(attempts.count % 2 == 1 ? b : a, minutesAgo: 9 - Double(attempts.count))
            withUnsafeCurrentTask { $0?.cancel() }
        }
        let found = await page(reader)
        XCTAssertNil(found)
        XCTAssertEqual(attempts.count, 1)
    }

    func testAnOwnerThatKeepsChangingGivesNoPage() async throws {
        try await twoAccounts()
        var reader = try await reader()
        let flip = PageReadCounter()
        let switcher = switcher, a = accountA, b = accountB
        reader.betweenPageReadsForTesting = {
            flip.add()
            await switcher.to(flip.count % 2 == 1 ? b : a, minutesAgo: 9 - Double(flip.count))
        }
        let found = await page(reader)
        XCTAssertNil(found)
        XCTAssertEqual(flip.count, HistoryReportReader.pageAttempts)
    }
}

private final class PageReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}
