import XCTest
@testable import KvotarCore

/// The History reader's work-per-1% series, its pricing and the store queries under them, over a
/// real temp `SQLiteStore` and a fixture pricing bundle (the `EstimatedValueEngineTests` idiom).
/// The page's facts are tested in `HistoryLimitFactsTests`, `HistoryWorkFactsTests` and
/// `HistoryPageFactsTests`.
final class HistoryReportReaderTests: XCTestCase {

    private var dbPath: String!
    /// A fixed "now" so bucket boundaries are deterministic: 2026-08-16 12:00:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_786_881_600)

    override func setUp() {
        super.setUp()
        dbPath = NSTemporaryDirectory().appending("kvotar-history-test-\(UUID().uuidString).db")
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbPath + suffix)
        }
        dbPath = nil
        super.tearDown()
    }

    // MARK: - Fixtures

    private func pricingBundle() throws -> Bundle {
        let table = PricingTable(
            version: "1.0.0", updated: "2026-06-08",
            models: [
                "claude-sonnet-4-6": ModelPricing(inputPerMtok: 3.00, outputPerMtok: 15.00,
                                                  cacheCreationPerMtok: 3.75, cacheReadPerMtok: 0.30),
                "claude-opus-4-8": ModelPricing(inputPerMtok: 15.00, outputPerMtok: 75.00,
                                                cacheCreationPerMtok: 18.75, cacheReadPerMtok: 1.50),
            ],
            fallback: ["codex": ModelPricing(inputPerMtok: 2.00, outputPerMtok: 8.00,
                                             cacheCreationPerMtok: 0.50, cacheReadPerMtok: 0.50)]
        )
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("history-pricing-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: dir.appendingPathComponent("pricing.json"))
        return try XCTUnwrap(Bundle(url: dir))
    }

    private func event(tool: Tool = .claude, session: String = "s1", key: String,
                       project: String? = "/u/proj-a", model: String? = "claude-sonnet-4-6",
                       now base: Date? = nil,
                       daysAgo: Double, input: Int = 1_000, output: Int = 100,
                       cacheCreation: Int = 0, cacheRead: Int = 0) -> TokenEvent {
        let anchor = base ?? now
        return TokenEvent(tool: tool, sessionId: session, project: project, model: model,
                          surfaceBucket: tool == .claude ? "Claude Code" : "Desktop",
                          startedAt: anchor.addingTimeInterval(-daysAgo * 86_400),
                          inputTokens: input, outputTokens: output,
                          cacheCreationTokens: cacheCreation, cacheReadTokens: cacheRead,
                          recordedAt: anchor.addingTimeInterval(-daysAgo * 86_400), dedupKey: key)
    }

    private func makeReader(_ events: [TokenEvent]) async throws -> (HistoryReportReader, SQLiteStore) {
        let store = try SQLiteStore(path: dbPath)
        if !events.isEmpty { try await store.writeTokenEvents(events) }
        let engine = EstimatedValueEngine(store: store, bundle: try pricingBundle())
        await engine.loadPricingTable()
        return (HistoryReportReader(store: store, valueEngine: engine), store)
    }

    // MARK: - Project grouping (pure rules, dogfood-shaped paths)

    func testNonProjectDirectoriesAreRecognised() {
        for p in [nil, "", "/", "/tmp", "/private/tmp", "/tmp/kvotar-cli",
                  "/private/tmp/claude-501/-Users-x-kvotar/abc/scratchpad",
                  "/var/folders/ab/T/x", "/private/var/folders/ab/T/x",
                  "/Users/alice", "/home/alice"] {
            XCTAssertTrue(ProjectGrouping.isNonProject(p), "\(p ?? "nil") should be non-project")
        }
        for p in ["/Users/alice/Documents/programming/kvotar", "/Users/alice/.buzz",
                  "/Users/alice/tmp/thing", "/opt/work"] {
            XCTAssertFalse(ProjectGrouping.isNonProject(p), "\(p) is a project")
        }
    }

    func testEveryStoredFolderIsItsOwnProjectRow() {
        let repo = "/Users/v/Documents/programming/kvotar"
        // A sub-folder is its own row, never rolled into the repo above it.
        XCTAssertEqual(ProjectGrouping.canonical(repo + "/dist"), repo + "/dist")
        XCTAssertEqual(ProjectGrouping.canonical(repo + "/Packages/KvotarCore"), repo + "/Packages/KvotarCore")
        XCTAssertEqual(ProjectGrouping.canonical(repo), repo)
        // Siblings that merely share a name prefix stay separate.
        XCTAssertEqual(ProjectGrouping.canonical("/Users/v/Documents/programming/kvotar-sentinel"),
                       "/Users/v/Documents/programming/kvotar-sentinel")
        XCTAssertEqual(ProjectGrouping.canonical("/Users/v/Documents/programming/kvotar copy"),
                       "/Users/v/Documents/programming/kvotar copy")
        // The path is standardised, so one folder spelt two ways is one row.
        XCTAssertEqual(ProjectGrouping.canonical(repo + "/dist/../dist/"), repo + "/dist")
        // Non-projects → nil.
        XCTAssertNil(ProjectGrouping.canonical("/private/tmp"))
        XCTAssertNil(ProjectGrouping.canonical("/Users/v"))
        XCTAssertNil(ProjectGrouping.canonical(nil))
    }

    // MARK: - Store queries directly

    func testSessionTotalsLastSeenIsInsidePeriodAndOldestEventDateIsGlobal() async throws {
        let (_, store) = try await makeReader([
            event(session: "s1", key: "old", daysAgo: 40),   // outside the 30-day period
            event(session: "s1", key: "in", daysAgo: 5),
        ])
        let start = now.addingTimeInterval(-30 * 86_400)
        let rows = try await store.sessionTotals(tool: .claude, since: start, until: now)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.lastSeenAt, now.addingTimeInterval(-5 * 86_400))
        XCTAssertEqual(rows.first?.totals.inputTokens, 1_000, "the 40-day-old row is excluded")

        let oldestClaude = try await store.oldestEventDate(tool: .claude)
        XCTAssertEqual(oldestClaude, now.addingTimeInterval(-40 * 86_400))
        let oldestCodex = try await store.oldestEventDate(tool: .codex)
        XCTAssertNil(oldestCodex)
    }

    // MARK: - Store queries at hour and session grain

    /// The strip's axis is the calendar, so every test here pins a zone explicitly — `.current`
    /// would make these pass or fail depending on where the machine is.
    private func calendar(_ zone: String) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: zone)!
        return cal
    }

    func testTokenTotalsByModelSessionFilterScopesToOneSession() async throws {
        let (_, store) = try await makeReader([
            event(session: "s1", key: "a", daysAgo: 1),
            event(session: "s2", key: "b", daysAgo: 1, input: 5),
        ])
        let start = now.addingTimeInterval(-30 * 86_400)
        let all = try await store.tokenTotalsByModel(tool: .claude, since: start, until: now)
        let s2 = try await store.tokenTotalsByModel(tool: .claude, since: start, until: now, sessionId: "s2")
        XCTAssertEqual(all.reduce(0) { $0 + $1.inputTokens }, 1_005)
        XCTAssertEqual(s2.reduce(0) { $0 + $1.inputTokens }, 5)
    }

    // MARK: - STEP_114 — hourly totals and the work-per-1 % series

    func testHourlyTokenTotalsByModelBucketByUTCHourAndSumToPeriodTotal() async throws {
        // Two events 30 min apart inside one UTC hour, one more the next hour, another model.
        let (_, store) = try await makeReader([
            event(key: "a", daysAgo: 1.0),                                   // now − 24h
            event(key: "b", daysAgo: 1.0 - 1800.0 / 86_400),                 // + 30 min
            event(key: "c", model: "claude-opus-4-8", daysAgo: 1.0 - 3600.0 / 86_400,
                  input: 10, output: 1),
        ])
        let since = now.addingTimeInterval(-2 * 86_400)
        let hourly = try await store.hourlyTokenTotalsByModel(tool: .claude, since: since, until: now)
        let firstHour = Int(now.addingTimeInterval(-86_400).timeIntervalSince1970)
        XCTAssertEqual(hourly.count, 2)
        XCTAssertEqual(hourly[0].hourStart, Date(timeIntervalSince1970: TimeInterval(firstHour - firstHour % 3600)))
        XCTAssertEqual(hourly[0].totals.model, "claude-sonnet-4-6")
        XCTAssertEqual(hourly[0].totals.inputTokens, 2_000, "both events in the hour fold together")
        XCTAssertEqual(hourly[1].totals.model, "claude-opus-4-8")
        let whole = try await store.tokenTotalsByModel(tool: .claude, since: since, until: now)
        XCTAssertEqual(hourly.map(\.totals.inputTokens).reduce(0, +),
                       whole.map(\.inputTokens).reduce(0, +))
    }

    func testWorkPerPercentSeriesIsPopulatedFromRollupsLocalWorkAndMarkers() async throws {
        // A weekly window climbing 10 → 20 → 30 across three hours a day ago; sonnet events in the
        // second and third hours; one plan change inside the span and one window fact.
        let h0 = Int(now.addingTimeInterval(-86_400).timeIntervalSince1970)
        let hourStart = h0 - h0 % 3600
        let (reader, store) = try await makeReader([
            event(key: "a", daysAgo: Double(Int(now.timeIntervalSince1970) - (hourStart + 3600 + 60)) / 86_400,
                  input: 1_000_000, output: 0),
            event(key: "b", daysAgo: Double(Int(now.timeIntervalSince1970) - (hourStart + 7200 + 60)) / 86_400,
                  input: 1_000_000, output: 0),
        ])
        let anchor = hourStart + 5 * 86_400
        try await store.withPool { pool in
            try pool.write { db in
                for (i, pct) in [10.0, 20.0, 30.0].enumerated() {
                    try db.execute(sql: """
                        INSERT INTO poll_snapshots (tool, polled_at, primary_used_pct,
                            secondary_used_pct, secondary_resets_at)
                        VALUES ('claude', ?, NULL, ?, ?)
                        """, arguments: [hourStart + i * 3600 + 120, pct, anchor])
                }
                // The latest row per tool is retention-exempt (never rolled up) — give the
                // cleanup a newer one to hold so the three above all reach `history_rollups`.
                try db.execute(sql: """
                    INSERT INTO poll_snapshots (tool, polled_at, primary_used_pct,
                        secondary_used_pct, secondary_resets_at)
                    VALUES ('claude', ?, NULL, 31, ?)
                    """, arguments: [Int(Date().timeIntervalSince1970), anchor])
            }
        }
        try await store.runRetentionCleanup()
        try await store.writeDiscontinuityEvents(
            tool: .claude, observedAt: Date(timeIntervalSince1970: TimeInterval(hourStart + 4000)),
            events: [DiscontinuityObservation(eventType: .planChanged, oldValue: "pro", newValue: "max"),
                     DiscontinuityObservation(eventType: .windowRemoved, windowType: "five_hour",
                                              oldValue: "18000", newValue: nil, utilizationPct: 40)])

        let start = now.addingTimeInterval(-30 * 86_400)
        let owner = try await store.historyOwner(tool: .claude)
        let series = await reader.workPerPercentSeries(tool: .claude, from: start, until: now,
                                                       owner: owner, local: owner.localOwner)
        XCTAssertEqual(series.slots.count, 1)
        let weekly = series.slots[0]
        XCTAssertFalse(weekly.isPrimary)
        XCTAssertEqual(weekly.windowSeconds, 604_800)
        XCTAssertEqual(weekly.points.count, 1)
        let point = weekly.points[0]
        XCTAssertEqual(point.deltaPct, 20)
        // 2 M input tokens of sonnet at $3/Mtok = $6 → $0.30 per 1 %.
        XCTAssertEqual(point.dollars, 6, accuracy: 1e-9)
        XCTAssertEqual(point.dollarsPerPct!, 0.3, accuracy: 1e-9)
        XCTAssertEqual(point.tokens, 2_000_000)
        XCTAssertEqual(point.perModel.map(\.model), ["claude-sonnet-4-6"])
        XCTAssertFalse(point.isComplete)
        XCTAssertEqual(series.markers.map(\.eventType), ["plan_changed", "window_removed"])
        let codexOwner = try await store.historyOwner(tool: .codex)
        let codex = await reader.workPerPercentSeries(tool: .codex, from: start, until: now,
                                                      owner: codexOwner, local: codexOwner.localOwner)
        XCTAssertTrue(codex.isEmpty)
    }

    // MARK: - Account changes

    /// The page's changes: window facts are carried, a flapping pair of plan names collapses, and
    /// nothing stored is deleted.
    func testAccountChangesCarryWindowFactsAndCollapseAFlappingPlanPair() async throws {
        let (reader, store) = try await makeReader([event(key: "a", daysAgo: 1)])
        let day = 86_400.0
        for i in 0..<6 {
            try await store.writeDiscontinuityEvents(
                tool: .codex, observedAt: now.addingTimeInterval(-20 * day + Double(i) * 70),
                events: [.init(eventType: .planChanged,
                               oldValue: i.isMultiple(of: 2) ? "enterprise" : "business",
                               newValue: i.isMultiple(of: 2) ? "business" : "enterprise")])
        }
        try await store.writeDiscontinuityEvents(
            tool: .codex, observedAt: now.addingTimeInterval(-10 * day),
            events: [.init(eventType: .windowWidthChanged, windowType: "5_day",
                           oldValue: "604800", newValue: "432000")])
        try await store.writeDiscontinuityEvents(
            tool: .codex, observedAt: now.addingTimeInterval(-2 * day),
            events: [.init(eventType: .planChanged, oldValue: "business", newValue: "free")])

        let facts = await reader.limitFacts(from: now.addingTimeInterval(-30 * day), until: now)
        let codex = try XCTUnwrap(facts.first { $0.tool == .codex })
        XCTAssertEqual(codex.changes.map(\.kind), [.windowWidthChanged, .planChanged])
        XCTAssertEqual(codex.changes.last?.newValue, "free")
        // Nothing was deleted: the substrate still holds every row the detector wrote.
        let stored = try await store.discontinuityEvents(
            tool: .codex, since: now.addingTimeInterval(-30 * day), until: now,
            types: ["plan_changed"])
        XCTAssertEqual(stored.count, 7)
    }

    // MARK: - The page's pricing

    /// The History page reads periods the user never chose, in the background. Its pricing
    /// uses the same rates and arithmetic, but an unknown model it meets is neither logged nor
    /// handed to the collector that the next poll writes into `unpriced_models`.
    func testThePagesPricingLeavesNoTrace() async throws {
        let (reader, _) = try await makeReader([
            event(key: "a", daysAgo: 1, input: 1_000, output: 100),
            event(key: "b", model: "claude-page-only-model", daysAgo: 2, input: 2_000, output: 200),
        ])
        UnpricedModelCollector.shared.reset()
        PricingWarningLog.shared.reset()
        defer { UnpricedModelCollector.shared.reset(); PricingWarningLog.shared.reset() }
        let facts = await reader.workFacts(from: now.addingTimeInterval(-6 * 86_400), until: now,
                                           calendar: calendar("UTC"))
        let claude = try XCTUnwrap(facts.first { $0.tool == .claude }?.work)
        XCTAssertGreaterThan(claude.value, 0, "still priced, the unknown model at the fallback")
        XCTAssertTrue(UnpricedModelCollector.shared.drain().isEmpty, "nothing queued for unpriced_models")
        XCTAssertTrue(PricingWarningLog.shared.shouldWarn(provider: "claude", model: "claude-page-only-model"),
                      "nothing logged")
    }
}
