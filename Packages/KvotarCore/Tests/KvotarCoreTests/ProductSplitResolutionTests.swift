import XCTest
import GRDB
@testable import KvotarCore

/// Which split each week of a published reading resolves to, from the reading and the record of
/// weekly windows in a real store written through `writePoll` (docs/spec/usage-breakdown.md,
/// "By product", "Claude's saved split", "When there is no split"). Every figure, date and key
/// here is invented.
final class ProductSplitResolutionTests: XCTestCase {

    private var dbPath: String!
    private var store: SQLiteStore!

    override func setUpWithError() throws {
        dbPath = NSTemporaryDirectory().appending("kvotar-products-\(UUID().uuidString).db")
        store = try SQLiteStore(path: dbPath)
    }

    override func tearDown() {
        SQLiteStore.afterEvidenceRecordsForTesting = nil
        SQLiteStore.faultForTesting = nil
        store = nil
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + s) }
    }

    // MARK: Fixtures

    private let alice = AccountKey(rawValue: String(repeating: "a1", count: 32))
    private let week: TimeInterval = 604_800
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func d(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
    /// Week A ends on 10 Nov at 09:00; its fallback start is 3 Nov at 09:00.
    private var resetA: Date { d("2026-11-10T09:00:00Z") }
    private var resetB: Date { resetA.addingTimeInterval(week) }

    private func claude(_ account: AccountKey?, reset: Date, used: Double? = 30,
                        split: WeeklySplit? = nil, tool: Tool = .claude) -> QuotaSnapshot {
        QuotaSnapshot(tool: tool, primaryUsedPct: 12,
                      primaryResetsAt: reset.addingTimeInterval(-2 * 86_400),
                      primaryWindowSeconds: 18_000,
                      secondaryUsedPct: used, secondaryResetsAt: reset,
                      secondaryWindowSeconds: tool == .codex ? 604_800 : nil,
                      rateLimitReached: false, accountKey: account, weeklySplit: split)
    }

    private func split(_ names: [String] = ["Claude Code", "Chats"], start: Date? = nil,
                       asOf: Date? = nil) -> WeeklySplit {
        WeeklySplit(rows: names.enumerated().map { index, name in
            WeeklySplit.Row(key: nil, displayName: name, percentOfLimit: Double(10 + index),
                            percentOfUsage: Double(50 - index))!
        }, windowStartedAt: start, asOf: asOf)
    }

    private func write(_ snapshot: QuotaSnapshot, at iso: String) async throws {
        try await store.writePoll(snapshot: snapshot, now: d(iso))
    }

    private func resolve(_ snapshot: QuotaSnapshot, polledAt iso: String, restored: Bool = false,
                         store: SQLiteStore? = nil)
        async -> [LocalReportPeriod: ProductResult] {
        await LocalReportPeriod.resolveReading(
            snapshot: snapshot, polledAt: d(iso), restored: restored, store: store ?? self.store,
            now: d(iso), calendar: calendar).products
    }

    private func names(_ result: ProductResult?) -> [String] {
        result?.split.rows?.compactMap(\.displayName) ?? []
    }

    // MARK: One query failing on its own

    struct InjectedFault: Error {}

    /// Week A saved, then week B's reading with its own split, both through `writePoll`.
    private func twoRecordedWeeks() async throws -> QuotaSnapshot {
        try await write(claude(alice, reset: resetA, split: split(["Week A Product"],
                                                                   asOf: d("2026-11-06T11:58:00Z"))),
                        at: "2026-11-06T12:00:00Z")
        let b = claude(alice, reset: resetB, split: split(["Week B Product"],
                                                          asOf: d("2026-11-12T11:58:00Z")))
        try await write(b, at: "2026-11-12T12:00:00Z")
        return b
    }

    /// The query for the previous record fails and nothing else does: `This week` keeps its
    /// bounds and its split, only `Last week` is a failed lookup with no products, retried at
    /// the next request.
    func testAFailedPreviousRecordQueryLeavesThisWeekStanding() async throws {
        let b = try await twoRecordedWeeks()
        SQLiteStore.faultForTesting = { if $0 == .previousRecord { throw InjectedFault() } }
        let resolved = await LocalReportPeriod.resolveReading(
            snapshot: b, polledAt: d("2026-11-12T12:00:00Z"), restored: false, store: store,
            now: d("2026-11-12T12:00:00Z"), calendar: calendar)
        XCTAssertEqual(resolved.spans[.thisWeek]?.interval?.start, resetA)
        XCTAssertEqual(names(resolved.products[.thisWeek]), ["Week B Product"])
        XCTAssertEqual(resolved.spans[.lastWeek], .lookupFailed)
        XCTAssertEqual(resolved.products[.lastWeek]?.split, .unavailable(.readFailed))
        XCTAssertTrue(ProductSplit.needsRetry(resolved.products[.lastWeek]))
        SQLiteStore.faultForTesting = nil
        let again = await resolve(b, polledAt: "2026-11-12T12:00:00Z")
        XCTAssertEqual(names(again[.lastWeek]), ["Week A Product"], "the next read recovers")
    }

    /// The query for the account's other recorded starts fails while week B's split supplies its
    /// own start, the one case the rule reads them: the split cannot be judged, so `This week`
    /// claims no products, while both weeks keep their bounds and `Last week` its saved split.
    func testAFailedOtherStartsQueryClaimsNoLiveSplitWithASuppliedStart() async throws {
        try await write(claude(alice, reset: resetA, split: split(["Week A Product"],
                                                                   asOf: d("2026-11-06T11:58:00Z"))),
                        at: "2026-11-06T12:00:00Z")
        let b = claude(alice, reset: resetB, split: split(["Week B Product"], start: resetA,
                                                          asOf: d("2026-11-12T11:58:00Z")))
        try await write(b, at: "2026-11-12T12:00:00Z")
        SQLiteStore.faultForTesting = { if $0 == .otherStarts { throw InjectedFault() } }
        let resolved = await LocalReportPeriod.resolveReading(
            snapshot: b, polledAt: d("2026-11-12T12:00:00Z"), restored: false, store: store,
            now: d("2026-11-12T12:00:00Z"), calendar: calendar)
        XCTAssertEqual(resolved.spans[.thisWeek]?.interval?.start, resetA)
        XCTAssertEqual(resolved.products[.thisWeek]?.split, .unavailable(.readFailed))
        XCTAssertEqual(resolved.spans[.lastWeek]?.interval?.end, resetA)
        XCTAssertEqual(names(resolved.products[.lastWeek]), ["Week A Product"])
    }

    /// A split with no supplied start never reads the other recorded starts, so a failure of that
    /// query changes nothing: the writer still saves it with the poll, and the display still draws
    /// it, live and saved.
    func testASplitWithNoStartNeverReadsTheOtherStarts() async throws {
        try await write(claude(alice, reset: resetA, split: split(["Week A Product"],
                                                                   asOf: d("2026-11-06T11:58:00Z"))),
                        at: "2026-11-06T12:00:00Z")
        SQLiteStore.faultForTesting = { if $0 == .otherStarts { throw InjectedFault() } }
        let b = claude(alice, reset: resetB, split: split(["Week B Product"],
                                                          asOf: d("2026-11-12T11:58:00Z")))
        try await write(b, at: "2026-11-12T12:00:00Z")
        let live = await resolve(b, polledAt: "2026-11-12T12:00:00Z")
        XCTAssertEqual(names(live[.thisWeek]), ["Week B Product"], "drawn live")
        let later = await resolve(claude(alice, reset: resetB, used: 33), polledAt: "2026-11-12T13:00:00Z")
        XCTAssertEqual(names(later[.thisWeek]), ["Week B Product"], "saved by the writer")
        XCTAssertEqual(names(later[.lastWeek]), ["Week A Product"])
    }

    /// The writer reads the other starts for a supplied start, as it always did: when that query
    /// fails, the poll write fails with it, exactly as before the shared rule.
    func testTheWriterStillReadsTheOtherStartsForASuppliedStart() async throws {
        try await write(claude(alice, reset: resetA), at: "2026-11-06T12:00:00Z")
        SQLiteStore.faultForTesting = { if $0 == .otherStarts { throw InjectedFault() } }
        let b = claude(alice, reset: resetB, split: split(["Week B Product"], start: resetA,
                                                          asOf: d("2026-11-12T11:58:00Z")))
        do {
            try await write(b, at: "2026-11-12T12:00:00Z")
            XCTFail("the write reads the other starts and fails with them")
        } catch {}
    }

    // MARK: One read

    /// A write between the record read and its rows read cannot be observed: the evidence is
    /// one read transaction.
    func testEvidenceIsReadInOneTransaction() async throws {
        let first = claude(alice, reset: resetA, split: split(asOf: d("2026-11-06T11:58:00Z")))
        try await write(first, at: "2026-11-06T12:00:00Z")
        let path = dbPath!
        var wrote = false
        SQLiteStore.afterEvidenceRecordsForTesting = {
            guard !wrote else { return }
            wrote = true
            // Another connection empties the saved split between the two reads.
            let other = try! DatabaseQueue(path: path)
            try! other.write { db in try db.execute(sql: "DELETE FROM claude_weekly_split_rows") }
        }
        let later = claude(alice, reset: resetA, used: 33)
        let products = await resolve(later, polledAt: "2026-11-06T13:00:00Z")
        XCTAssertTrue(wrote)
        XCTAssertEqual(names(products[.thisWeek]), ["Claude Code", "Chats"],
                       "the rows of the same snapshot as the record")
        if case .saved = products[.thisWeek]?.split {} else {
            XCTFail("\(String(describing: products[.thisWeek]))")
        }
    }

    // MARK: Display and saving agree

    /// Two records match the reset: the writer refuses it, and the display draws no live split.
    func testAnAmbiguousResetDrawsNoLiveSplit() async throws {
        try await write(claude(alice, reset: resetA), at: "2026-11-06T12:00:00Z")
        try await write(claude(alice, reset: resetA.addingTimeInterval(100)),
                        at: "2026-11-06T12:10:00Z")
        let reading = claude(alice, reset: resetA.addingTimeInterval(50),
                             split: split(asOf: d("2026-11-06T12:19:00Z")))
        let products = await resolve(reading, polledAt: "2026-11-06T12:20:00Z")
        XCTAssertEqual(products[.thisWeek]?.split, .unavailable(.ambiguousReset))
    }

    /// No start supplied, an unidentified account, `as_of` 61 s before the fallback start: the
    /// split describes an earlier window and is refused; 60 s is still this window.
    func testAMissingStartWithAStaleAsOfIsRefused() async throws {
        let fallbackStart = resetA.addingTimeInterval(-week)
        let stale = claude(.unidentified, reset: resetA,
                           split: split(asOf: fallbackStart.addingTimeInterval(-61)))
        let refused = await resolve(stale, polledAt: "2026-11-06T12:00:00Z")
        XCTAssertEqual(refused[.thisWeek]?.split, ProductSplit.none)
        let edge = claude(.unidentified, reset: resetA,
                          split: split(asOf: fallbackStart.addingTimeInterval(-60)))
        let kept = await resolve(edge, polledAt: "2026-11-06T12:00:00Z")
        XCTAssertEqual(names(kept[.thisWeek]), ["Claude Code", "Chats"])
    }

    /// The poll's write failed, so the window has no record yet: the reading's own split still
    /// shows when it fits.
    func testAFirstSightingWhosePollWriteFailedStillShowsItsSplit() async throws {
        let reading = claude(alice, reset: resetA, split: split(asOf: d("2026-11-06T11:58:00Z")))
        let products = await resolve(reading, polledAt: "2026-11-06T12:00:00Z")
        guard case .live(let live) = products[.thisWeek]?.split else {
            return XCTFail("\(String(describing: products[.thisWeek]))")
        }
        XCTAssertEqual(live.weeklyUsedPct, 30)
        XCTAssertEqual(products[.thisWeek]?.evidence.recorded, false)
    }

    /// Week A is stored; B's write failed; B's split names A's start: refused, as the writer
    /// refuses it, and the week spans refuse it too.
    func testAFailedFirstWriteStillRefusesAStoredWeeksStart() async throws {
        let startA = resetA.addingTimeInterval(-week + 1800)
        try await write(claude(alice, reset: resetA,
                               split: split(start: startA, asOf: d("2026-11-06T11:58:00Z"))),
                        at: "2026-11-06T12:00:00Z")
        let b = claude(alice, reset: resetB, split: split(start: startA,
                                                          asOf: d("2026-11-12T11:58:00Z")))
        let products = await resolve(b, polledAt: "2026-11-12T12:00:00Z")
        XCTAssertEqual(products[.thisWeek]?.split, ProductSplit.none)

        // The project view reads the same verdict: the refused split's start bounds nothing.
        // B starts at its reset less its width, and the assumed `Last week` ends there.
        let spans = await LocalReportPeriod.resolveReading(
            snapshot: b, polledAt: d("2026-11-12T12:00:00Z"), restored: false, store: store,
            now: d("2026-11-12T12:00:00Z"), calendar: calendar).spans
        let thisWeek = try XCTUnwrap(spans[.thisWeek]?.interval)
        XCTAssertEqual(thisWeek.start, d("2026-11-10T09:00:00Z"))
        XCTAssertEqual(thisWeek.end, d("2026-11-12T12:00:00Z"))
        guard case .assumed(let lastWeek) = spans[.lastWeek] else {
            return XCTFail("\(String(describing: spans[.lastWeek]))")
        }
        XCTAssertEqual(lastWeek.start, d("2026-11-03T09:00:00Z"))
        XCTAssertEqual(lastWeek.end, d("2026-11-10T09:00:00Z"))

        // A project used only on 6 November is last week's, not this week's.
        var event = TokenEvent(tool: .claude, sessionId: "s-6nov", project: "/u/proj-6nov",
                               model: "claude-fable-5-1", surfaceBucket: "Claude Code",
                               startedAt: d("2026-11-06T15:00:00Z"), inputTokens: 1_000,
                               outputTokens: 100, cacheCreationTokens: 0, cacheReadTokens: 0,
                               recordedAt: d("2026-11-06T15:00:00Z"), dedupKey: "req-6nov")
        event.accountKey = alice
        try await store.writeTokenEvents([event])
        let reader = DailyLocalReportReader(store: store,
                                            valueEngine: EstimatedValueEngine(store: store))
        let shownThisWeek = try await reader.report(
            tool: .claude, period: .thisWeek, interval: thisWeek,
            readAt: d("2026-11-12T12:00:00Z"), account: nil, owner: nil)
        XCTAssertEqual(shownThisWeek.projects.map(\.name), [])
        let shownLastWeek = try await reader.report(
            tool: .claude, period: .lastWeek, interval: lastWeek,
            readAt: d("2026-11-12T12:00:00Z"), account: nil, owner: nil)
        XCTAssertEqual(shownLastWeek.projects.map(\.name), ["/u/proj-6nov"])
    }

    /// The reading's split is refused (stale) while an older valid split is saved for the same
    /// window: the saved one shows.
    func testARefusedLiveSplitShowsTheOlderSavedOne() async throws {
        try await write(claude(alice, reset: resetA, used: 31,
                               split: split(["Saved Product"], asOf: d("2026-11-06T11:58:00Z"))),
                        at: "2026-11-06T12:00:00Z")
        let stale = claude(alice, reset: resetA, used: 40,
                           split: split(["Stale Product"],
                                        asOf: resetA.addingTimeInterval(-week - 3600)))
        let products = await resolve(stale, polledAt: "2026-11-06T13:00:00Z")
        guard case .saved(let saved) = products[.thisWeek]?.split else {
            return XCTFail("\(String(describing: products[.thisWeek]))")
        }
        XCTAssertEqual(saved.split.rows.compactMap(\.displayName), ["Saved Product"])
        XCTAssertEqual(saved.split.weeklyUsedPct, 31)
        XCTAssertFalse(saved.closed)
    }

    /// An unidentified account with a known week and no split resolves `This week` to no split
    /// and `Last week` to the assumed week, on both tools. What each tab draws from that is the
    /// formatter's (Codex's `This week` draws no line).
    func testAnUnidentifiedAccountWithNoSplitResolvesToNoSplit() async throws {
        for tool in [Tool.claude, .codex] {
            let products = await resolve(claude(.unidentified, reset: resetA, tool: tool),
                                         polledAt: "2026-11-06T12:00:00Z")
            XCTAssertEqual(products[.thisWeek]?.split, ProductSplit.none, "\(tool)")
            XCTAssertEqual(products[.lastWeek]?.split, .assumedWeek, "\(tool)")
        }
    }

    // MARK: Weeks with no split

    /// A recorded week with no split is `none`, for `This week` and for an adjoining `Last week`.
    func testARecordedWeekWithNoSplitSaysSo() async throws {
        try await write(claude(alice, reset: resetA), at: "2026-11-06T12:00:00Z")
        try await write(claude(alice, reset: resetB), at: "2026-11-11T12:00:00Z")
        let products = await resolve(claude(alice, reset: resetB),
                                     polledAt: "2026-11-11T12:00:00Z")
        XCTAssertEqual(products[.thisWeek]?.split, ProductSplit.none)
        XCTAssertEqual(products[.lastWeek]?.split, ProductSplit.none)
        XCTAssertEqual(products[.lastWeek]?.evidence.recorded, true)
    }

    /// A week with no adjoining record is assumed: no line, no split.
    func testAnAssumedLastWeekIsTheDatedProjectViewOnBothTabs() async throws {
        for (tool, account) in [(Tool.claude, alice),
                                (.codex, AccountKey(rawValue: String(repeating: "c3", count: 32)))] {
            try await write(claude(account, reset: resetB, tool: tool), at: "2026-11-11T12:00:00Z")
            let products = await resolve(claude(account, reset: resetB, tool: tool),
                                         polledAt: "2026-11-11T12:00:00Z")
            XCTAssertEqual(products[.lastWeek]?.split, .assumedWeek, "\(tool)")
            XCTAssertEqual(products[.lastWeek]?.evidence.recorded, false, "\(tool)")
        }
    }

    /// `Last week` shows the previous record's saved split, closed, with its last meter reading;
    /// a split never crosses a reset into `This week`.
    func testLastWeekShowsTheSavedSplitClosedAndNeverCrossesTheReset() async throws {
        try await write(claude(alice, reset: resetA, used: 31,
                               split: split(asOf: d("2026-11-06T11:58:00Z"))),
                        at: "2026-11-06T12:00:00Z")
        try await write(claude(alice, reset: resetA, used: 48), at: "2026-11-10T08:30:00Z")
        try await write(claude(alice, reset: resetB, used: 2), at: "2026-11-10T09:30:00Z")
        let products = await resolve(claude(alice, reset: resetB, used: 2),
                                     polledAt: "2026-11-10T09:30:00Z")
        XCTAssertEqual(products[.thisWeek]?.split, ProductSplit.none)
        guard case .saved(let saved) = products[.lastWeek]?.split else {
            return XCTFail("\(String(describing: products[.lastWeek]))")
        }
        XCTAssertTrue(saved.closed)
        XCTAssertEqual(saved.split.weeklyUsedPct, 31)
        XCTAssertEqual(saved.lastMeterPct, 48)
        XCTAssertEqual(saved.lastMeterAt, d("2026-11-10T08:30:00Z"))
    }

    /// An assumed week and a recorded one with the same bounds carry different evidence, so a
    /// refresh never moves products from one to the other.
    func testAnAssumedWeekAndARecordedOneWithTheSameBoundsDiffer() async throws {
        let reading = claude(alice, reset: resetB)
        let before = await LocalReportPeriod.resolveReading(
            snapshot: reading, polledAt: d("2026-11-11T12:00:00Z"), restored: false, store: store,
            now: d("2026-11-11T12:00:00Z"), calendar: calendar)
        try await write(claude(alice, reset: resetA), at: "2026-11-06T12:00:00Z")
        try await write(reading, at: "2026-11-11T12:00:00Z")
        let after = await LocalReportPeriod.resolveReading(
            snapshot: reading, polledAt: d("2026-11-11T12:00:00Z"), restored: false, store: store,
            now: d("2026-11-11T12:00:00Z"), calendar: calendar, includeRows: false)
        XCTAssertEqual(before.spans[.lastWeek]?.interval, after.spans[.lastWeek]?.interval,
                       "the same bounds")
        XCTAssertNotEqual(before.evidence[.lastWeek], after.evidence[.lastWeek])
        XCTAssertEqual(before.evidence[.lastWeek]?.recorded, false)
        XCTAssertEqual(after.evidence[.lastWeek]?.recorded, true)
        XCTAssertNil(after.products[.lastWeek], "a refresh without rows resolves no recorded week")
    }

    /// One week's rows read failing leaves its result unavailable with that reason, the only
    /// one retried; no store and unknown bounds are never retried.
    func testAFailedRowsReadIsUnavailableAndRetryable() async throws {
        try await write(claude(alice, reset: resetA, split: split(asOf: d("2026-11-06T11:58:00Z"))),
                        at: "2026-11-06T12:00:00Z")
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: "ALTER TABLE claude_weekly_split_rows RENAME TO away")
            }
        }
        let products = await resolve(claude(alice, reset: resetA), polledAt: "2026-11-06T13:00:00Z")
        XCTAssertEqual(products[.thisWeek]?.split, .unavailable(.readFailed))
        XCTAssertTrue(ProductSplit.needsRetry(products[.thisWeek]))
        XCTAssertFalse(ProductSplit.needsRetry(ProductResult(
            split: .unavailable(.ambiguousReset),
            evidence: ProductEvidence(account: alice, window: .none, recorded: false))))
        XCTAssertFalse(ProductSplit.needsRetry(ProductResult(
            split: .unavailable(.noStore),
            evidence: ProductEvidence(account: alice, window: .none, recorded: false))))
    }

    // MARK: The setting

    /// Absent is on, the literal `false` is off, every other value is on.
    func testTheSettingsValues() {
        XCTAssertTrue(UsageBreakdownSettings.isEnabled(nil))
        XCTAssertFalse(UsageBreakdownSettings.isEnabled("false"))
        for other in ["FALSE", "0", "", "true", "no"] {
            XCTAssertTrue(UsageBreakdownSettings.isEnabled(other), other)
        }
    }

    /// The two `sqlite3` lines exactly as the usage breakdown page prints them, run on a
    /// synthetic database: off, off again, on, on again. Each leaves the `settings` row and the
    /// `settings_changes` rows the page promises, and the app's reader gives off, off, on, on.
    func testTheDocumentedOffAndOnLinesWork() async throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let page = try String(contentsOf: root.appendingPathComponent(
            "docs/spec/usage-breakdown.md"), encoding: .utf8)
        let prefix = "sqlite3 ~/Library/Application\\ Support/Kvotar/kvotar.db \""
        let lines = page.split(separator: "\n").map(String.init).filter { $0.hasPrefix(prefix) }
        XCTAssertEqual(lines.count, 2, "the off line and the on line")
        guard lines.count == 2 else { return }
        let off = lines.first { $0.contains("'false'") }, on = lines.first { $0.contains("'true'") }
        let sql = { (line: String) -> String in
            XCTAssertTrue(line.hasSuffix("\""))
            return String(line.dropFirst(prefix.count).dropLast())
        }
        func run(_ line: String?) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
            process.arguments = [dbPath, sql(try XCTUnwrap(line))]
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
        }
        func state() async throws -> (String?, [[String?]]) {
            let value = try await store.readSetting(key: UsageBreakdownSettings.productsEnabledKey)
            let changes = try await store.withPool { pool in
                try pool.read { db in
                    try Row.fetchAll(db, sql: """
                        SELECT old_value, new_value FROM settings_changes
                        WHERE key = 'usage_breakdown_products_enabled' ORDER BY id
                        """).map { [$0["old_value"] as String?, $0["new_value"] as String?] }
                }
            }
            return (value, changes)
        }
        try run(off)
        var (value, changes) = try await state()
        XCTAssertEqual(value, "false")
        XCTAssertFalse(UsageBreakdownSettings.isEnabled(value))
        XCTAssertEqual(changes, [[nil, "false"]])
        try run(off)
        (value, changes) = try await state()
        XCTAssertFalse(UsageBreakdownSettings.isEnabled(value))
        XCTAssertEqual(changes, [[nil, "false"]], "a repeat writes no audit row, as the app's write")
        try run(on)
        (value, changes) = try await state()
        XCTAssertEqual(value, "true")
        XCTAssertTrue(UsageBreakdownSettings.isEnabled(value))
        XCTAssertEqual(changes, [[nil, "false"], ["false", "true"]])
        try run(on)
        (value, changes) = try await state()
        XCTAssertTrue(UsageBreakdownSettings.isEnabled(value))
        XCTAssertEqual(changes, [[nil, "false"], ["false", "true"]])
        let updatedAt = try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: """
                    SELECT updated_at FROM settings WHERE key = 'usage_breakdown_products_enabled'
                    """)
            }
        }
        XCTAssertNotNil(updatedAt)
    }

    // MARK: Codex's finished week (step F)

    private let codexAccount = AccountKey.identified(
        tool: .codex, userId: "user-synthetic-0001",
        workspaceId: "00000000-0000-4000-8000-0000000000a1")

    private func codexWeek(_ id: String = "period-synthetic-1", start: Date, total: Double? = 2_212.4,
                           surface: Bool = true, readAt: Date) -> CodexWeekReport {
        CodexWeekReport(periodId: id, plan: "plus", startsAt: start,
                        endsAt: start.addingTimeInterval(week), windowSeconds: 604_800,
                        usedBasisPoints: total, hasSurfaceGroup: surface,
                        rows: surface ? [.init(key: "cli", basisPoints: 1_530.6),
                                         .init(key: "work_web", basisPoints: 681.8)] : [],
                        accountingComplete: true, dataAsOf: readAt, approximate: true,
                        coverageComplete: true, readAt: readAt)
    }

    private func saveCodex(_ reports: [CodexWeekReport], at now: Date) async throws {
        let reserved = await store.beginHistoryAttempt(account: codexAccount, now: now)
        let ticket = try XCTUnwrap(reserved)
        let accepted = await store.acceptHistory(
            ticket: ticket, outcome: .reply(CodexHistoryReply(periods: reports, dropped: 0)),
            readAt: now, stillValid: { true })
        XCTAssertTrue(accepted.accepted)
    }

    private func resolveCodex(_ snapshot: QuotaSnapshot, polledAt iso: String, bound: Bool,
                              includeRows: Bool = true) async -> [LocalReportPeriod: ProductResult] {
        await LocalReportPeriod.resolveReading(
            snapshot: snapshot, polledAt: d(iso), restored: false, store: store, now: d(iso),
            calendar: calendar, includeRows: includeRows, codexBound: bound).products
    }

    /// A bound reading's `Last week` shows the saved week that matches the adjoining record; its
    /// `This week` has none. Unbound, the same week is hidden: no product view and no line.
    func testCodexLastWeekShowsTheMatchedWeekOnlyForABoundReading() async throws {
        try await write(claude(codexAccount, reset: resetA, tool: .codex), at: "2026-11-06T12:00:00Z")
        try await write(claude(codexAccount, reset: resetB, tool: .codex), at: "2026-11-11T12:00:00Z")
        let report = codexWeek(start: resetA.addingTimeInterval(-week), readAt: d("2026-11-11T12:00:00Z"))
        try await saveCodex([report], at: d("2026-11-11T12:00:00Z"))
        let reading = claude(codexAccount, reset: resetB, tool: .codex)

        let bound = await resolveCodex(reading, polledAt: "2026-11-11T12:00:00Z", bound: true)
        XCTAssertEqual(bound[.lastWeek]?.split, .codexWeek(.init(report: report)))
        XCTAssertEqual(bound[.lastWeek]?.split.rows?.map(\.percentOfLimit), [15.306, 6.818])
        XCTAssertEqual(bound[.thisWeek]?.split, ProductSplit.none)

        let unbound = await resolveCodex(reading, polledAt: "2026-11-11T12:00:00Z", bound: false)
        XCTAssertEqual(unbound[.lastWeek]?.split, .unavailable(.notBound))
        XCTAssertFalse(ProductSplit.needsRetry(unbound[.lastWeek]), "never retried on its own")

        // A read without rows cannot resolve a bound week: it has no entry.
        let refresh = await resolveCodex(reading, polledAt: "2026-11-11T12:00:00Z", bound: true,
                                         includeRows: false)
        XCTAssertNil(refresh[.lastWeek])
    }

    /// A matched week with no total or no `surface` group gets the line, never zeros; a recorded
    /// week with no matching report gets the line; a failed reports read is retried.
    func testCodexLastWeekWithoutFiguresOrMatchGetsTheLine() async throws {
        // The older week is recorded too, so its report matches a real window of its own.
        try await write(claude(codexAccount, reset: resetA.addingTimeInterval(-week), tool: .codex),
                        at: "2026-10-30T12:00:00Z")
        try await write(claude(codexAccount, reset: resetA, tool: .codex), at: "2026-11-06T12:00:00Z")
        try await write(claude(codexAccount, reset: resetB, tool: .codex), at: "2026-11-11T12:00:00Z")
        let reading = claude(codexAccount, reset: resetB, tool: .codex)
        var products = await resolveCodex(reading, polledAt: "2026-11-11T12:00:00Z", bound: true)
        XCTAssertEqual(products[.lastWeek]?.split, ProductSplit.none, "no report matches")

        // An older recorded week's report, while the actual previous window has none.
        try await saveCodex([codexWeek("older", start: resetA.addingTimeInterval(-2 * week),
                                       readAt: d("2026-11-11T12:00:00Z"))],
                            at: d("2026-11-11T12:00:00Z"))
        products = await resolveCodex(reading, polledAt: "2026-11-11T12:00:00Z", bound: true)
        XCTAssertEqual(products[.lastWeek]?.split, ProductSplit.none)

        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: "DELETE FROM codex_history_accounts") }
        }
        try await saveCodex([codexWeek(start: resetA.addingTimeInterval(-week), total: nil,
                                       readAt: d("2026-11-11T13:00:00Z"))],
                            at: d("2026-11-11T13:00:00Z"))
        products = await resolveCodex(reading, polledAt: "2026-11-11T12:00:00Z", bound: true)
        XCTAssertEqual(products[.lastWeek]?.split, ProductSplit.none, "no total: unavailable, not zero")
        XCTAssertNil(products[.lastWeek]?.split.rows)

        SQLiteStore.codexReportsFaultForTesting = { throw InjectedFault() }
        defer { SQLiteStore.codexReportsFaultForTesting = nil }
        products = await resolveCodex(reading, polledAt: "2026-11-11T12:00:00Z", bound: true)
        XCTAssertEqual(products[.lastWeek]?.split, .unavailable(.readFailed))
        XCTAssertTrue(ProductSplit.needsRetry(products[.lastWeek]))
    }

    // MARK: Codex's `Last week` across a gap (Decided 32)

    // The real shape on a synthetic account: W1 18 Nov 09:43 → 25 Nov 09:43, W2 25 Nov 15:41 →
    // 2 Dec 15:41, this week 3 Dec 08:52 → 10 Dec 08:52. Codex's weeks start at the first use
    // after the previous one ends, so they leave gaps.
    private var w1Start: Date { d("2026-11-18T09:43:00Z") }
    private var w2Start: Date { d("2026-11-25T15:41:00Z") }
    private var w2End: Date { d("2026-12-02T15:41:00Z") }
    private var thisReset: Date { d("2026-12-10T08:52:00Z") }

    private func codexReading(reset: Date) -> QuotaSnapshot {
        claude(codexAccount, reset: reset, tool: .codex)
    }

    private func resolveCodexReading(_ snapshot: QuotaSnapshot, polledAt iso: String,
                                     bound: Bool)
        async -> (spans: [LocalReportPeriod: LocalPeriodSpan],
                  products: [LocalReportPeriod: ProductResult]) {
        let resolved = await LocalReportPeriod.resolveReading(
            snapshot: snapshot, polledAt: d(iso), restored: false, store: store, now: d(iso),
            calendar: calendar, codexBound: bound)
        return (resolved.spans, resolved.products)
    }

    /// With the current window recorded and OpenAI's W1 and W2 saved, `Last week` is W2, its
    /// own dates and its products, though no record of W2 exists and a gap precedes this week.
    /// Unbound: the same dates, no products.
    func testAGappedCodexWeekIsOpenAIsWeek() async throws {
        try await write(codexReading(reset: thisReset), at: "2026-12-03T09:00:00Z")
        let w1 = codexWeek("period-w1", start: w1Start, readAt: d("2026-12-03T09:10:00Z"))
        let w2 = codexWeek("period-w2", start: w2Start, readAt: d("2026-12-03T09:10:00Z"))
        try await saveCodex([w1, w2], at: d("2026-12-03T09:10:00Z"))
        let reading = codexReading(reset: thisReset)

        let bound = await resolveCodexReading(reading, polledAt: "2026-12-08T12:00:00Z",
                                              bound: true)
        XCTAssertEqual(bound.spans[.lastWeek], .interval(DateInterval(start: w2Start, end: w2End)))
        XCTAssertEqual(bound.products[.lastWeek]?.split, .codexWeek(.init(report: w2)))
        XCTAssertEqual(bound.products[.lastWeek]?.evidence.window, .report("period-w2"))
        let unbound = await resolveCodexReading(reading, polledAt: "2026-12-08T12:00:00Z",
                                                bound: false)
        XCTAssertEqual(unbound.spans[.lastWeek], bound.spans[.lastWeek])
        XCTAssertEqual(unbound.products[.lastWeek]?.split, .unavailable(.notBound))
    }

    /// W2's window is recorded and the current window is not (its write failed, so the lookup
    /// finds none): `Last week` is still W2, with its report or, without one, its line.
    func testAGappedCodexWeekNeedsNoCurrentRecord() async throws {
        try await write(codexReading(reset: w2End), at: "2026-11-26T12:00:00Z")
        let reading = codexReading(reset: thisReset)
        var resolved = await resolveCodexReading(reading, polledAt: "2026-12-08T12:00:00Z",
                                                 bound: true)
        XCTAssertEqual(resolved.spans[.lastWeek],
                       .interval(DateInterval(start: w2Start, end: w2End)))
        XCTAssertEqual(resolved.products[.lastWeek]?.split, ProductSplit.none,
                       "a recorded week with no report gets its line")

        let w2 = codexWeek("period-w2", start: w2Start, readAt: d("2026-12-03T09:10:00Z"))
        try await saveCodex([w2], at: d("2026-12-03T09:10:00Z"))
        resolved = await resolveCodexReading(reading, polledAt: "2026-12-08T12:00:00Z",
                                             bound: true)
        XCTAssertEqual(resolved.spans[.lastWeek],
                       .interval(DateInterval(start: w2Start, end: w2End)))
        XCTAssertEqual(resolved.products[.lastWeek]?.split, .codexWeek(.init(report: w2)))
        guard case .record = resolved.products[.lastWeek]?.evidence.window else {
            return XCTFail("the recorded week is named by its record")
        }
    }

    /// An early replacement whose write failed: the old record, scheduled for 9 Dec, has no
    /// observed end and has not finished on 4 Dec, so the older finished W2 stays `Last week`.
    func testAnUnfinishedRecordNeverDisplacesAFinishedWeek() async throws {
        try await write(codexReading(reset: w2End), at: "2026-11-26T12:00:00Z")
        try await write(codexReading(reset: d("2026-12-09T16:00:00Z")), at: "2026-12-03T12:00:00Z")
        let w2 = codexWeek("period-w2", start: w2Start, readAt: d("2026-12-03T12:10:00Z"))
        try await saveCodex([w2], at: d("2026-12-03T12:10:00Z"))
        // The reading of the replacement, whose own write is taken to have failed: not written.
        let resolved = await resolveCodexReading(codexReading(reset: thisReset),
                                                 polledAt: "2026-12-04T12:00:00Z", bound: true)
        XCTAssertEqual(resolved.spans[.lastWeek],
                       .interval(DateInterval(start: w2Start, end: w2End)))
        XCTAssertEqual(resolved.products[.lastWeek]?.split, .codexWeek(.init(report: w2)))

        // OpenAI then reports the replaced period, started 2 Dec 16:00 and ended early on 3 Dec
        // at 08:00. Its scheduled end matches only the unfinished record, so it is taken on its
        // own dates: it is the previous week, with its products, and nothing more is asked.
        let replaced = CodexWeekReport(
            periodId: "period-replaced", plan: "plus", startsAt: d("2026-12-02T16:00:00Z"),
            endsAt: d("2026-12-03T08:00:00Z"), windowSeconds: 604_800, usedBasisPoints: 800,
            hasSurfaceGroup: true, rows: [.init(key: "cli", basisPoints: 800)],
            accountingComplete: true, dataAsOf: d("2026-12-04T12:30:00Z"), approximate: true,
            coverageComplete: true, readAt: d("2026-12-04T12:30:00Z"))
        try await saveCodex([replaced], at: d("2026-12-04T12:30:00Z"))
        let later = await resolveCodexReading(codexReading(reset: thisReset),
                                              polledAt: "2026-12-04T13:00:00Z", bound: true)
        XCTAssertEqual(later.spans[.lastWeek],
                       .interval(DateInterval(start: d("2026-12-02T16:00:00Z"),
                                              end: d("2026-12-03T08:00:00Z"))))
        XCTAssertEqual(later.products[.lastWeek]?.split, .codexWeek(.init(report: replaced)))
        let need = try await codexNeed(codexReading(reset: thisReset),
                                       polledAt: "2026-12-04T13:00:00Z")
        XCTAssertEqual(need, .nothingMissing, "no request")
    }

    /// The lost-write shape with no older week saved: OpenAI's single report of the replaced
    /// period is `Last week` by itself, with its products, and nothing more is asked.
    func testAReplacedPeriodsSingleReportIsLastWeekWithNoOlderWeek() async throws {
        try await write(codexReading(reset: d("2026-12-09T16:00:00Z")), at: "2026-12-03T12:00:00Z")
        let replaced = replacedReport("period-replaced", end: d("2026-12-03T08:00:00Z"))
        try await saveCodex([replaced], at: d("2026-12-04T12:30:00Z"))
        let resolved = await resolveCodexReading(codexReading(reset: thisReset),
                                                 polledAt: "2026-12-04T13:00:00Z", bound: true)
        XCTAssertEqual(resolved.spans[.lastWeek],
                       .interval(DateInterval(start: d("2026-12-02T16:00:00Z"),
                                              end: d("2026-12-03T08:00:00Z"))))
        XCTAssertEqual(resolved.products[.lastWeek]?.split, .codexWeek(.init(report: replaced)))
        let need = try await codexNeed(codexReading(reset: thisReset),
                                       polledAt: "2026-12-04T13:00:00Z")
        XCTAssertEqual(need, .nothingMissing)
    }

    /// Two reports of the replaced period (distinct ids, ends 07:00 and 08:00, the earlier
    /// unfinished) match the same unfinished record: an ambiguous week, with assumed dates, no
    /// products and nothing asked.
    func testTwoReportsOfAReplacedPeriodAreAmbiguous() async throws {
        try await write(codexReading(reset: w2End), at: "2026-11-26T12:00:00Z")
        try await write(codexReading(reset: d("2026-12-09T16:00:00Z")), at: "2026-12-03T12:00:00Z")
        let first = replacedReport("period-replaced-a", end: d("2026-12-03T07:00:00Z"),
                                   complete: false)
        let second = replacedReport("period-replaced-b", end: d("2026-12-03T08:00:00Z"))
        try await saveCodex([first, second], at: d("2026-12-04T12:30:00Z"))
        let resolved = await resolveCodexReading(codexReading(reset: thisReset),
                                                 polledAt: "2026-12-04T13:00:00Z", bound: true)
        let thisStart = thisReset.addingTimeInterval(-week)
        XCTAssertEqual(resolved.spans[.lastWeek],
                       .assumed(DateInterval(start: thisStart.addingTimeInterval(-week),
                                             end: thisStart)))
        XCTAssertEqual(resolved.products[.lastWeek]?.split, .assumedWeek)
        let need = try await codexNeed(codexReading(reset: thisReset),
                                       polledAt: "2026-12-04T13:00:00Z")
        XCTAssertEqual(need, .ambiguous, "no reservation")
    }

    private func replacedReport(_ id: String, end: Date,
                                complete: Bool = true) -> CodexWeekReport {
        CodexWeekReport(
            periodId: id, plan: "plus", startsAt: d("2026-12-02T16:00:00Z"), endsAt: end,
            windowSeconds: 604_800, usedBasisPoints: 800, hasSurfaceGroup: true,
            rows: [.init(key: "cli", basisPoints: 800)], accountingComplete: complete,
            dataAsOf: d("2026-12-04T12:30:00Z"), approximate: true, coverageComplete: true,
            readAt: d("2026-12-04T12:30:00Z"))
    }

    /// What the history gate decides for `snapshot`, through the same evidence read and choice.
    private func codexNeed(_ snapshot: QuotaSnapshot,
                           polledAt iso: String) async throws -> CodexWeekMatch.Need {
        let found = try await store.weeklyProductEvidence(
            tool: .codex, account: codexAccount, reading: snapshot, restored: false,
            polledAt: d(iso))
        let evidence = try XCTUnwrap(found)
        guard case .chosen(let choice)? = LocalReportPeriod.codexLastWeek(
                  snapshot: snapshot, polledAt: d(iso), evidence: evidence, now: d(iso)),
              case .read(let reports, let records) = evidence.codexReports else {
            XCTFail("no choice")
            return .ambiguous
        }
        return CodexWeekMatch.need(choice: choice, reports: reports, records: records, now: d(iso))
    }

    /// The two malformed saved shapes, saved through the store with the current window
    /// recorded. A report whose dates run backwards is a known week with no usable dates: the
    /// assumed seven days, no products, and, being complete, nothing more asked.
    func testASavedReportWhoseDatesRunBackwardsIsKnownButAssumed() async throws {
        try await write(codexReading(reset: thisReset), at: "2026-12-03T09:00:00Z")
        let backwards = malformed("period-backwards", start: d("2026-12-02T16:00:00Z"),
                                  end: w2End)
        try await saveCodex([backwards], at: d("2026-12-03T09:10:00Z"))
        let resolved = await resolveCodexReading(codexReading(reset: thisReset),
                                                 polledAt: "2026-12-04T12:00:00Z", bound: true)
        let thisStart = thisReset.addingTimeInterval(-week)
        XCTAssertEqual(resolved.spans[.lastWeek],
                       .assumed(DateInterval(start: thisStart.addingTimeInterval(-week),
                                             end: thisStart)))
        XCTAssertEqual(resolved.products[.lastWeek]?.split, .assumedWeek)
        let need = try await codexNeed(codexReading(reset: thisReset),
                                       polledAt: "2026-12-04T12:00:00Z")
        XCTAssertEqual(need, .nothingMissing)
    }

    /// A report that starts and ends inside this week's first minute (08:52:10 to 08:52:40) is
    /// scheduled to end 10 s after the current window's reset, so it matches the current record:
    /// it is this week's report, not a previous week, and claims nothing for `Last week`. With
    /// no other week known, `Last week` is assumed and the gate asks, as it does with nothing
    /// known.
    func testASavedReportInsideThisWeeksFirstMinuteIsThisWeeks() async throws {
        try await write(codexReading(reset: thisReset), at: "2026-12-03T09:00:00Z")
        let inside = malformed("period-inside", start: d("2026-12-03T08:52:10Z"),
                               end: d("2026-12-03T08:52:40Z"))
        try await saveCodex([inside], at: d("2026-12-03T09:10:00Z"))
        let resolved = await resolveCodexReading(codexReading(reset: thisReset),
                                                 polledAt: "2026-12-04T12:00:00Z", bound: true)
        let thisStart = thisReset.addingTimeInterval(-week)
        XCTAssertEqual(resolved.spans[.lastWeek],
                       .assumed(DateInterval(start: thisStart.addingTimeInterval(-week),
                                             end: thisStart)))
        XCTAssertEqual(resolved.products[.lastWeek]?.split, .assumedWeek)
        let need = try await codexNeed(codexReading(reset: thisReset),
                                       polledAt: "2026-12-04T12:00:00Z")
        XCTAssertEqual(need, .missing)
    }

    private func malformed(_ id: String, start: Date, end: Date) -> CodexWeekReport {
        CodexWeekReport(periodId: id, plan: "plus", startsAt: start, endsAt: end,
                        windowSeconds: 604_800, usedBasisPoints: 500, hasSurfaceGroup: true,
                        rows: [.init(key: "cli", basisPoints: 500)], accountingComplete: true,
                        dataAsOf: d("2026-12-03T09:10:00Z"), approximate: true,
                        coverageComplete: true, readAt: d("2026-12-03T09:10:00Z"))
    }

    /// A week cut short ends where OpenAI says it ended.
    func testACodexWeekCutShortEndsAtOpenAIsEnd() async throws {
        try await write(codexReading(reset: thisReset), at: "2026-12-03T09:00:00Z")
        let cut = d("2026-11-30T10:00:00Z")
        let full = codexWeek("period-w2", start: w2Start, readAt: d("2026-12-03T09:10:00Z"))
        let short = CodexWeekReport(
            periodId: full.periodId, plan: full.plan, startsAt: w2Start, endsAt: cut,
            windowSeconds: 604_800, usedBasisPoints: full.usedBasisPoints, hasSurfaceGroup: true,
            rows: full.rows, accountingComplete: true, dataAsOf: full.dataAsOf, approximate: true,
            coverageComplete: true, readAt: full.readAt)
        try await saveCodex([short], at: d("2026-12-03T09:10:00Z"))
        let resolved = await resolveCodexReading(codexReading(reset: thisReset),
                                                 polledAt: "2026-12-08T12:00:00Z", bound: true)
        XCTAssertEqual(resolved.spans[.lastWeek], .interval(DateInterval(start: w2Start, end: cut)))
        XCTAssertEqual(resolved.products[.lastWeek]?.split, .codexWeek(.init(report: short)))
    }

    /// Claude is unchanged: a previous record 61 s short of adjoining is not `Last week`.
    func testAGappedClaudeWeekStaysAssumed() async throws {
        let firstReset = resetA
        let secondReset = resetA.addingTimeInterval(61 + week)
        try await write(claude(alice, reset: firstReset), at: "2026-11-06T12:00:00Z")
        try await write(claude(alice, reset: secondReset), at: "2026-11-11T12:00:00Z")
        let resolved = await LocalReportPeriod.resolveReading(
            snapshot: claude(alice, reset: secondReset), polledAt: d("2026-11-11T12:00:00Z"),
            restored: false, store: store, now: d("2026-11-11T12:00:00Z"), calendar: calendar)
        XCTAssertEqual(resolved.spans[.lastWeek],
                       .assumed(DateInterval(start: firstReset.addingTimeInterval(61 - week),
                                             end: firstReset.addingTimeInterval(61))))
        XCTAssertEqual(resolved.products[.lastWeek]?.split, .assumedWeek)
    }
}
