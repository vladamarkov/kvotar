import XCTest
import GRDB
@testable import KvotarCore

/// What Explore quota reads of the past limit readings (docs/spec/stops-and-plan-check.md, "What it
/// feeds"): past windows, earlier readings of Kvotar's own windows, the Claude app's dots and the
/// sentence on where Claude's limit history starts. Everything is synthetic.
final class PastLimitHistoryTests: XCTestCase {

    /// 2026-08-16 12:00:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_786_881_600)
    private var periodStart: Date { now.addingTimeInterval(-30 * 86_400) }
    /// A reset well inside the period.
    private var r: Int { Int(now.timeIntervalSince1970) - 10 * 86_400 }
    private let fiveHours = 18_000
    private let week = 604_800

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ unix: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(unix)) }

    private func past(_ at: Int, pct: Double = 40, reset: Int?, width: Int? = 18_000,
                      slot: PastLimitReading.Slot = .primary,
                      limit: String = PastLimitReading.accountLimit,
                      source: PastLimitReading.Source = .codexLog, tool: Tool = .codex,
                      account: AccountKey? = nil) -> PastLimitReading {
        PastLimitReading(tool: tool, source: source, account: account, readAt: at,
                         limitKey: limit, slot: slot, usedPct: pct, resetsAt: reset,
                         windowSeconds: width)
    }

    /// An own window of `width` folded from one reading at each anchor.
    private func own(_ anchors: [Int], width: Int = 18_000, pct: Double = 30) -> PastLimitHistory.OwnWindow {
        let points = anchors.map {
            QuotaSeriesPoint(polledAt: date($0 - 600), usedPct: pct, resetsAt: date($0),
                             windowSeconds: width)
        }
        let outcome = QuotaWindowOutcomes.compute(tool: .codex, points: points, now: now,
                                                  providerContractSeconds: width)
        XCTAssertEqual(outcome.count, 1, "the anchors fold to one window")
        return .init(outcome: outcome[0], anchors: anchors.map(date).sorted())
    }

    private func build(_ readings: [PastLimitReading], own: [PastLimitHistory.OwnWindow] = [],
                       firstOwnRecord: Int? = nil, tool: Tool = .codex) -> PastLimitHistory {
        PastLimitHistory.build(tool: tool, readings: readings,
                               firstOwnRecord: firstOwnRecord ?? Int(now.timeIntervalSince1970),
                               own: own, from: periodStart, until: now, calendar: utc)
    }

    // MARK: Joining

    /// The fold's own rule: within 60 s of one of the window's recorded resets and the group at
    /// most 120 s wide. R−20 joins own R and R+50; R does not join own R+90; R+90 between own R
    /// and R+180 joins neither; R+50 between own R and R+100 fits both and is left out.
    func testJoiningFollowsTheFold() {
        let joins = build([past(r - 3_000, reset: r - 20)], own: [own([r, r + 50])])
        XCTAssertEqual(joins.earlier.map(\.windowID), [own([r, r + 50]).outcome.id])
        XCTAssertEqual(joins.earlier.first?.readings.map(\.at), [date(r - 3_000)])
        XCTAssertTrue(joins.windows.isEmpty)

        let tooFar = build([past(r - 3_000, reset: r)], own: [own([r + 90])])
        XCTAssertTrue(tooFar.earlier.isEmpty)
        XCTAssertEqual(tooFar.windows.map(\.outcome.resetsAt), [date(r)])

        let between = build([past(r - 3_000, reset: r + 90)], own: [own([r]), own([r + 180])])
        XCTAssertTrue(between.earlier.isEmpty)
        XCTAssertEqual(between.windows.map(\.outcome.resetsAt), [date(r + 90)])

        let both = build([past(r - 3_000, reset: r + 50)], own: [own([r]), own([r + 100])])
        XCTAssertTrue(both.earlier.isEmpty, "a reading that fits two windows joins neither")
        XCTAssertTrue(both.windows.isEmpty, "and is left out")

        // The group stays at most 120 s wide: R−50 is within 60 s of R but the group R−50…R+120
        // would be 170 s.
        let wide = build([past(r - 3_000, reset: r - 50)], own: [own([r, r + 60, r + 120])])
        XCTAssertTrue(wide.earlier.isEmpty)

        // Another width never joins.
        let weekly = build([past(r - 3_000, reset: r)], own: [own([r], width: week)])
        XCTAssertTrue(weekly.earlier.isEmpty)
        XCTAssertEqual(weekly.windows.map(\.outcome.windowSeconds), [fiveHours])
    }

    /// The past resets are grouped first, by the fold's own rule, and then each group joins as
    /// one: readings with resets R−100, R−50 and R−100 are one window with own R, as the fold of
    /// all four would make them, in whatever order they were read.
    func testResetsAreGroupedBeforeReadingsJoin() {
        let window = own([r])
        for resets in [[r - 100, r - 50, r - 100], [r - 50, r - 100, r - 100]] {
            let readings = zip([r - 4_000, r - 3_000, r - 2_000], resets).enumerated().map {
                past($0.element.0, pct: [40, 50, 100][$0.offset], reset: $0.element.1)
            }
            let history = build(readings, own: [window])
            XCTAssertTrue(history.windows.isEmpty, "no reading split off: \(resets)")
            XCTAssertEqual(history.earlier(for: window.outcome.id)?.readings.map(\.usedPct),
                           [40, 50, 100], "\(resets)")
        }
        // The fold of all four agrees: one window.
        let all = [r - 4_000, r - 3_000, r - 2_000, r - 600].enumerated().map { index, at in
            QuotaSeriesPoint(polledAt: date(at), usedPct: 30,
                             resetsAt: date([r - 100, r - 50, r - 100, r][index]),
                             windowSeconds: fiveHours)
        }
        XCTAssertEqual(QuotaWindowOutcomes.compute(tool: .codex, points: all, now: now,
                                                   providerContractSeconds: fiveHours).count, 1)

        // A group that fits two own windows is left out whole.
        let split = build([past(r - 3_000, reset: r + 40), past(r - 2_000, reset: r + 70)],
                          own: [own([r]), own([r + 110])])
        XCTAssertTrue(split.earlier.isEmpty)
        XCTAssertTrue(split.windows.isEmpty)
    }

    /// An earlier 100 % is its own fact: its time and source, on the own window it joined.
    func testAnEarlierHitIsItsOwnFact() {
        let window = own([r])
        let history = build([past(r - 9_000, pct: 60, reset: r),
                             past(r - 5_000, pct: 100, reset: r),
                             past(r - 4_000, pct: 1e30, reset: r)], own: [window])
        let earlier = try! XCTUnwrap(history.earlier(for: window.outcome.id))
        XCTAssertEqual(earlier.hitLimitAt, date(r - 5_000))
        XCTAssertEqual(earlier.source, .codexLog)
        XCTAssertEqual(earlier.readings.map(\.usedPct), [60, 100, 1e30], "kept as read")
    }

    // MARK: Past windows

    /// A past window still open when Kvotar began watching, with no own window to join, is
    /// partly seen at its last reading, never open and never ended, and keeps a run-out.
    func testAnOpenPastWindowIsPartlySeen() {
        let first = r - 1_000
        let history = build([past(r - 6_000, pct: 50, reset: r),
                             past(r - 3_000, pct: 100, reset: r)], firstOwnRecord: first)
        let window = try! XCTUnwrap(history.windows.first)
        XCTAssertTrue(window.openWhenWatchingBegan)
        XCTAssertEqual(window.outcome.completion, .completedPartial)
        XCTAssertEqual(window.outcome.lastObservedAt, date(r - 3_000))
        XCTAssertEqual(window.outcome.hitLimitAt, date(r - 3_000))
        XCTAssertTrue(window.outcome.id.hasPrefix("past-"))

        // Its reset after now: the fold alone would call it open.
        let late = Int(now.timeIntervalSince1970) + 600
        let open = build([past(late - 6_000, reset: late)], firstOwnRecord: late - 3_000)
        XCTAssertEqual(open.windows.first?.outcome.completion, .completedPartial)

        // A window that ended before watching began keeps the fold's own completion.
        let ended = build([past(r - 30, pct: 70, reset: r)], firstOwnRecord: r + 60)
        XCTAssertFalse(try! XCTUnwrap(ended.windows.first).openWhenWatchingBegan)
        XCTAssertEqual(ended.windows.first?.outcome.completion, .completedFull)
    }

    /// Weekly to the weekly chart, a five-hour primary to the strip; a second window of another
    /// width, a model's limit, no reset, no width, or a reading after its own reset: none shown.
    func testOnlyPlaceableReadingsMakeWindows() {
        let history = build([
            past(r - 3_000, reset: r, width: week, slot: .secondary),
            past(r - 3_000, reset: r + 7_200),
            past(r - 3_000, reset: r + 20_000, width: 3_600, slot: .secondary),
            past(r - 3_000, reset: r + 30_000, limit: "model-synthetic"),
            past(r - 3_000, reset: nil),
            past(r - 3_000, reset: r + 40_000, width: nil),
            past(r + 50_100, reset: r + 50_000),
        ])
        XCTAssertEqual(history.windows.map(\.isWeekly), [true, false])
        XCTAssertEqual(history.windows.map(\.outcome.resetsAt), [date(r), date(r + 7_200)])
        XCTAssertTrue(history.dots.isEmpty, "a Codex reading is never a dot")
    }

    // MARK: Dots

    /// The Claude app's readings stand alone: the highest of each clock hour, on each chart.
    func testDotsAreTheHighestOfEachHour() {
        let hour = (r / 3_600) * 3_600
        let history = build([
            past(hour + 60, pct: 10, reset: nil, width: nil, source: .claudeApp, tool: .claude),
            past(hour + 900, pct: 30, reset: nil, width: nil, source: .claudeApp, tool: .claude),
            past(hour + 1_800, pct: 20, reset: nil, width: nil, source: .claudeApp, tool: .claude),
            past(hour + 3_700, pct: 25, reset: nil, width: nil, source: .claudeApp, tool: .claude),
            past(hour + 900, pct: 5, reset: nil, width: nil, slot: .secondary,
                 source: .claudeApp, tool: .claude),
        ], tool: .claude)
        XCTAssertEqual(history.dots.map(\.at), [date(hour + 900), date(hour + 900), date(hour + 3_700)])
        XCTAssertEqual(history.dots.map(\.usedPct), [5, 30, 25])
        XCTAssertEqual(history.dots.map(\.isWeekly), [true, false, false])
        XCTAssertTrue(history.windows.isEmpty, "a Claude reading is placed in no window")
        XCTAssertTrue(history.earlier.isEmpty)
    }

    // MARK: The Claude sentence

    func testTheClaudeStartSentence() {
        let first = Int(now.timeIntervalSince1970) - 5 * 86_400
        let tokens = now.addingTimeInterval(-20 * 86_400)
        func start(done: Bool? = true, rows: Bool? = false, tokens: Date?,
                   first: Int? , period: Date? = nil) -> Date? {
            PastLimitHistory.claudeHistoryStart(importDone: done, hasPastRows: rows,
                                                tokenHistoryFrom: tokens, firstOwnRecord: first,
                                                periodStart: period ?? periodStart)
        }
        XCTAssertEqual(start(tokens: tokens, first: first), date(first))
        XCTAssertNil(start(done: false, tokens: tokens, first: first), "the import is not done")
        XCTAssertNil(start(done: nil, tokens: tokens, first: first), "done could not be read")
        XCTAssertNil(start(rows: true, tokens: tokens, first: first), "past rows were found")
        XCTAssertNil(start(rows: nil, tokens: tokens, first: first), "rows could not be read")
        XCTAssertNil(start(tokens: nil, first: first), "no token history")
        XCTAssertNil(start(tokens: date(first + 60), first: first), "tokens start later")
        XCTAssertNil(start(tokens: tokens, first: nil), "no own record")
        XCTAssertNil(start(tokens: tokens, first: first, period: date(first + 1)),
                     "the period shown starts after it")
    }

    // MARK: Through the reader

    private var dbPath: String!

    override func setUp() {
        super.setUp()
        dbPath = NSTemporaryDirectory().appending("kvotar-past-history-\(UUID().uuidString).db")
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + suffix) }
        super.tearDown()
    }

    private let alice = AccountKey.identified(tool: .codex, userId: "user-synthetic-0001",
                                              workspaceId: "workspace-synthetic-a")
    private let bob = AccountKey.identified(tool: .codex, userId: "user-synthetic-0001",
                                            workspaceId: "workspace-synthetic-b")

    private func reader(_ store: SQLiteStore) async throws -> HistoryReportReader {
        let table = PricingTable(
            version: "1.0.0", updated: "2026-06-08", models: [:],
            fallback: Dictionary(uniqueKeysWithValues: Tool.allCases.map {
                ($0.rawValue, ModelPricing(inputPerMtok: 2.00, outputPerMtok: 8.00,
                                           cacheCreationPerMtok: 0.50, cacheReadPerMtok: 0.50))
            }))
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("past-history-pricing-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: dir.appendingPathComponent("pricing.json"))
        let engine = EstimatedValueEngine(store: store, bundle: try XCTUnwrap(Bundle(url: dir)))
        await engine.loadPricingTable()
        return HistoryReportReader(store: store, valueEngine: engine)
    }

    private func poll(_ store: SQLiteStore, _ account: AccountKey, at: Int, pct: Double = 10,
                      reset: Int? = nil) async throws {
        try await store.writePoll(snapshot: QuotaSnapshot(
            tool: .codex, primaryUsedPct: pct,
            primaryResetsAt: date(reset ?? at + 3_600), primaryWindowSeconds: fiveHours,
            secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: false,
            accountKey: account), now: date(at))
    }

    private func insert(_ store: SQLiteStore, _ readings: [PastLimitReading]) async throws {
        try await store.withPool { pool in
            try pool.write { db in
                for row in readings {
                    try db.execute(sql: """
                        INSERT INTO past_limit_readings
                            (tool, source, account_key, read_at, limit_key, limit_name, slot,
                             used_pct, resets_at, window_seconds, plan_type)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """, arguments: [row.tool.rawValue, row.source.rawValue,
                                         row.account?.rawValue, row.readAt, row.limitKey,
                                         row.limitName, row.slot.rawValue, row.usedPct,
                                         row.resetsAt, row.windowSeconds, row.planType])
                }
            }
        }
    }

    private func codexReport(_ store: SQLiteStore) async throws -> HistoryReport.ToolReport {
        let report = try await reader(store).report(now: now, calendar: utc)
        return try XCTUnwrap(report.tools.first { $0.tool == .codex })
    }

    /// Groups join in reset order and an own window's span grows with each: own R and R+1 take
    /// a group at R−60, and then one at R+61 would make 121 s, so it stays a past window, as the
    /// fold of all four makes it; at R+60 the span is 120 s and it joins.
    func testAWindowsSpanGrowsAsGroupsJoin() {
        func history(_ late: Int) -> PastLimitHistory {
            build([past(r - 4_000, pct: 40, reset: r - 60), past(r - 2_000, pct: 100, reset: late)],
                  own: [own([r, r + 1])])
        }
        let apart = history(r + 61)
        XCTAssertEqual(apart.earlier.first?.readings.map(\.usedPct), [40])
        XCTAssertNil(apart.earlier.first?.hitLimitAt, "the 100 % is not this window's")
        XCTAssertEqual(apart.windows.map(\.outcome.resetsAt), [date(r + 61)])
        XCTAssertEqual(QuotaWindowOutcomes.grouped([r - 60, r, r + 1, r + 61].map(date)).count, 2)

        let inside = history(r + 60)
        XCTAssertEqual(inside.earlier.first?.readings.map(\.usedPct), [40, 100])
        XCTAssertTrue(inside.windows.isEmpty)
        XCTAssertEqual(QuotaWindowOutcomes.grouped([r - 60, r, r + 1, r + 60].map(date)).count, 1)
    }

    /// Joining touches nothing of the own window: read before and after an earlier 100 % joins
    /// it, its outcome — id, figure, mark, ending, completion — is what Kvotar's readings say.
    func testOwnWindowsNeverChange() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await poll(store, alice, at: r - 600, pct: 30, reset: r)
        let before = try await codexReport(store)
        try await insert(store, [past(r - 4_000, pct: 100, reset: r, account: alice)])
        let after = try await codexReport(store)
        XCTAssertEqual(after.quotaWindows, before.quotaWindows)
        let window = try XCTUnwrap(after.quotaWindows.first)
        XCTAssertNil(window.hitLimitAt)
        XCTAssertEqual(window.highWaterPct, 30)
        XCTAssertEqual(after.pastLimits.earlier(for: window.id)?.hitLimitAt, date(r - 4_000))
        XCTAssertTrue(after.pastLimits.windows.isEmpty)
    }

    /// The rows and the import's done mark are read together: an import that commits both
    /// between History's reads never makes History say Claude's limit history starts when
    /// Kvotar began, with older readings stored.
    func testAnImportBetweenReadsShowsNoFalseStart() async throws {
        let store = try SQLiteStore(path: dbPath)
        let claude = AccountKey.identified(tool: .claude, userId: "user-synthetic-0002",
                                           workspaceId: "org-synthetic-c")
        let first = Int(now.timeIntervalSince1970) - 5 * 86_400
        var work = TokenEvent(
            tool: .claude, sessionId: "s1", project: "/u/p", model: "claude-synthetic",
            surfaceBucket: "Claude Code", startedAt: date(first - 15 * 86_400), inputTokens: 1_000,
            outputTokens: 100, cacheCreationTokens: 0, cacheReadTokens: 0,
            recordedAt: date(first - 15 * 86_400), dedupKey: "k1")
        work.accountKey = claude
        try await store.writeTokenEvents([work])
        try await store.writePoll(snapshot: QuotaSnapshot(
            tool: .claude, primaryUsedPct: 10, primaryResetsAt: date(first + 3_600),
            primaryWindowSeconds: fiveHours, secondaryUsedPct: nil, secondaryResetsAt: nil,
            rateLimitReached: false, accountKey: claude), now: date(first))
        let row = past(first - 86_400, pct: 44, reset: nil, width: nil, source: .claudeApp,
                       tool: .claude, account: claude)
        let doneKey = SQLiteStore.pastLimitsDoneKey(.claudeApp)
        // The import's commit: its rows and its done mark in one transaction.
        let importer: @Sendable () async -> Void = {
            try? await store.withPool { pool in
                try pool.write { db in
                    try db.execute(sql: """
                        INSERT INTO past_limit_readings
                            (tool, source, account_key, read_at, limit_key, slot, used_pct)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """, arguments: [row.tool.rawValue, row.source.rawValue,
                                         row.account?.rawValue, row.readAt, row.limitKey,
                                         row.slot.rawValue, row.usedPct])
                    try SQLiteStore.writeSetting(db, key: doneKey, value: "1")
                }
            }
        }
        var racing = try await reader(store)
        racing.afterPastLimitsReadForTesting = importer
        func claudeReport(_ reader: HistoryReportReader) async throws -> PastLimitHistory {
            let report = try await reader.report(now: now, calendar: utc)
            return try XCTUnwrap(report.tools.first { $0.tool == .claude }).pastLimits
        }
        let during = try await claudeReport(racing)
        XCTAssertNil(during.historyStartsAt, "read before the import: not done, no sentence")
        let after = try await claudeReport(try await reader(store))
        XCTAssertNil(after.historyStartsAt)
        XCTAssertEqual(after.dots.map(\.usedPct), [44])

        // Without the rows, the done mark gives the sentence: the test can see it.
        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: "DELETE FROM past_limit_readings") }
        }
        let none = try await claudeReport(try await reader(store))
        XCTAssertEqual(none.historyStartsAt, date(first))
    }

    /// Only the live account's readings are shown: another account's and those with no account
    /// never are.
    func testOnlyTheShownAccount() async throws {
        let store = try SQLiteStore(path: dbPath)
        let first = r + 86_400
        try await poll(store, alice, at: first)
        try await insert(store, [
            past(r - 3_000, pct: 41, reset: r, account: alice),
            past(r - 3_000, pct: 42, reset: r + 7_200, account: bob),
            past(r - 3_000, pct: 43, reset: r + 14_400, account: nil),
        ])
        let shown = try await codexReport(store).pastLimits
        XCTAssertEqual(shown.windows.map(\.outcome.highWaterPct), [41])

        try await poll(store, bob, at: first + 3_600)
        let other = try await codexReport(store).pastLimits
        XCTAssertEqual(other.windows.map(\.outcome.highWaterPct), [42])
    }

    /// History cuts again with today's cutoff: a reading at or after the account's first own
    /// record is not shown, though the import kept it before that record existed.
    func testALaterFirstReadingCuts() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await insert(store, [
            past(r - 3_000, pct: 41, reset: r, account: alice),
            past(r + 10_000, pct: 42, reset: r + 12_000, account: alice),
        ])
        try await poll(store, alice, at: r + 5_000, reset: r + 30_000)
        let shown = try await codexReport(store).pastLimits
        XCTAssertEqual(shown.windows.map(\.outcome.highWaterPct), [41])
    }
}
