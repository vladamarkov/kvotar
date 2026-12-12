import XCTest
@testable import KvotarCore

final class AttributionEngineTests: XCTestCase {

    /// Test double: emits a controlled sequence of `TokenEvent` batches on demand.
    private final class FakeLocalAdapter: LocalAdapter, @unchecked Sendable {
        let tokenEvents: AsyncStream<[TokenEvent]>
        let deltaSignals: AsyncStream<LocalDeltaSignal>
        let localWrites: AsyncStream<LocalWrite>
        private let continuation: AsyncStream<[TokenEvent]>.Continuation
        private let writeContinuation: AsyncStream<LocalWrite>.Continuation
        init() {
            (tokenEvents, continuation) = AsyncStream.makeStream(of: [TokenEvent].self)
            (deltaSignals, _) = AsyncStream.makeStream(of: LocalDeltaSignal.self)
            (localWrites, writeContinuation) = AsyncStream.makeStream(of: LocalWrite.self)
        }
        func startWatching() async {}
        func stopWatching() async {}
        func emit(_ events: [TokenEvent]) { continuation.yield(events) }
        /// A flush that appended completed lines carrying no token accounting (STEP_170).
        func emitWrite(at: Date, account: AccountKey? = nil, sessionId: String? = nil) {
            writeContinuation.yield(LocalWrite(at: at, accountKey: account, sessionId: sessionId))
        }
    }

    private var dbPath: String!

    override func setUp() {
        super.setUp()
        dbPath = NSTemporaryDirectory().appending("kvotar-attribution-\(UUID().uuidString).db")
    }

    override func tearDown() {
        for tool in ["", ".claude", ".codex"] {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: dbPath + tool + suffix)
            }
        }
        dbPath = nil
        super.tearDown()
    }

    private func pricingBundle() throws -> Bundle {
        let table = PricingTable(
            version: "1.0.0", updated: "2026-06-08",
            models: ["claude-sonnet-4-6": ModelPricing(
                inputPerMtok: 3.00, outputPerMtok: 15.00,
                cacheCreationPerMtok: 3.75, cacheReadPerMtok: 0.30)],
            fallback: ["codex": ModelPricing(inputPerMtok: 2.00, outputPerMtok: 8.00)]
        )
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("attribution-pricing-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: dir.appendingPathComponent("pricing.json"))
        return try XCTUnwrap(Bundle(url: dir))
    }

    /// The same helper with STEP_96's cache-write tiers priced — 1.25× input for a 5-minute
    /// write, 2× for a 1-hour one.
    private func tieredPricingBundle() throws -> Bundle {
        let table = PricingTable(
            version: "1.2.0", updated: "2026-08-12",
            models: ["claude-sonnet-4-6": ModelPricing(
                inputPerMtok: 3.00, outputPerMtok: 15.00,
                cacheWrite5mPerMtok: 3.75, cacheWrite1hPerMtok: 6.00,
                cacheReadPerMtok: 0.30)],
            fallback: ["codex": ModelPricing(inputPerMtok: 2.00, outputPerMtok: 8.00)]
        )
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("attribution-pricing-tiered-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: dir.appendingPathComponent("pricing.json"))
        return try XCTUnwrap(Bundle(url: dir))
    }

    /// STEP_96's whole safety claim, end to end: knowing that a cache write was the expensive
    /// 1-hour kind must move the **money** and nothing else. Same events, same totals; the only
    /// difference is whether the tier split was recorded.
    func testCacheWriteTierRaisesValueWithoutMovingAnyCount() async throws {
        func run(oneHour: Int?, bundle: Bundle) async throws -> LocalAttribution {
            let path = NSTemporaryDirectory() + "tier-\(UUID().uuidString).sqlite"
            defer { try? FileManager.default.removeItem(atPath: path) }
            let store = try SQLiteStore(path: path)
            let claude = FakeLocalAdapter()
            let engine = AttributionEngine(store: store, claude: claude,
                                           codex: FakeLocalAdapter(), bundle: bundle)
            await engine.start()
            let at = Date()
            claude.emit([
                TokenEvent(tool: .claude, sessionId: "s1", project: "/home/u/proj",
                           model: "claude-sonnet-4-6", surfaceBucket: "Claude Code", startedAt: at,
                           inputTokens: 100, outputTokens: 50,
                           cacheCreationTokens: 1_000_000, cacheCreation1hTokens: oneHour,
                           cacheReadTokens: 10, recordedAt: at, dedupKey: "a"),
            ])
            let result = await waitForAttribution(engine, tool: .claude)
            let attr = try XCTUnwrap(result)
            await engine.stop()
            return attr
        }

        // Before: the split was never recorded, so the whole write prices at the 5-minute rate —
        // what every row written before migration v17 still does.
        let flat = try await run(oneHour: nil, bundle: try tieredPricingBundle())
        // After: the same million tokens, now known to have been written at the 1-hour tier.
        let tiered = try await run(oneHour: 1_000_000, bundle: try tieredPricingBundle())

        // The money rises by exactly the extra 0.75× of input the 1-hour tier costs.
        XCTAssertGreaterThan(tiered.estValue.thirtyDay, flat.estValue.thirtyDay)
        XCTAssertEqual(tiered.estValue.thirtyDay - flat.estValue.thirtyDay,
                       1_000_000 * (6.00 - 3.75) / 1_000_000, accuracy: 0.000_001)

        // Nothing a user counts moves: the cache-hit ratio keeps `cache_creation` whole in its
        // denominator, and the token rate is untouched. This is what makes the subset column safe.
        XCTAssertEqual(try XCTUnwrap(tiered.cacheHitRatio),
                       try XCTUnwrap(flat.cacheHitRatio), accuracy: 0.000_000_1)
        XCTAssertEqual(try XCTUnwrap(tiered.tokensPerMinute),
                       try XCTUnwrap(flat.tokensPerMinute), accuracy: 0.000_1)
        XCTAssertEqual(tiered.subagentCount, flat.subagentCount)
    }

    private func claudeEvent(session: String, dedup: String, surface: String = "Claude Code",
                             input: Int = 100, cacheRead: Int = 10,
                             at recordedAt: Date = Date()) -> TokenEvent {
        TokenEvent(tool: .claude, sessionId: session, project: "/home/u/proj",
                   model: "claude-sonnet-4-6", surfaceBucket: surface, startedAt: recordedAt,
                   inputTokens: input, outputTokens: 50, cacheCreationTokens: 20,
                   cacheReadTokens: cacheRead, recordedAt: recordedAt, dedupKey: dedup)
    }

    /// One event of `tool`'s session, for the account tests that run once for each tool: the
    /// owner rule is shared code keyed by `Tool`. Input and output only, so both tools count it
    /// alike.
    private func localEvent(_ tool: Tool, session: String, dedup: String, surface: String,
                            tokens: Int, output: Int = 0, at: Date = Date()) -> TokenEvent {
        TokenEvent(tool: tool, sessionId: session, project: "/repo",
                   model: tool == .codex ? "gpt-5.5" : "claude-sonnet-4-6",
                   surfaceBucket: surface, startedAt: at, inputTokens: tokens,
                   outputTokens: output, cacheCreationTokens: 0, cacheReadTokens: 0,
                   recordedAt: at, dedupKey: dedup)
    }

    /// `tokens` is the event's **whole** `input_tokens`, of which `cached` is the re-sent prefix —
    /// Codex reports cached as a *subset of* input, never in addition to it (Baseline §8.4), so a
    /// fixture with `cached > tokens` describes a payload that has never been observed and cannot
    /// occur. `readEra` puts the cached count in `cache_read_tokens` instead of
    /// `cache_creation_tokens`, reproducing rows written before the 2026-07-13 convention change.
    private func codexEvent(session: String, dedup: String, surface: String, tokens: Int,
                            cached: Int = 0, output: Int = 0,
                            readEra: Bool = false) -> TokenEvent {
        TokenEvent(tool: .codex, sessionId: session, project: "/repo", model: "gpt-5.5",
                   surfaceBucket: surface, startedAt: Date(), inputTokens: tokens,
                   outputTokens: output,
                   cacheCreationTokens: readEra ? 0 : cached,
                   cacheReadTokens: readEra ? cached : 0, recordedAt: Date(),
                   dedupKey: dedup, originator: "codex_cli_rs")
    }

    /// Poll until the engine reports attribution for `tool` (ingestion is async).
    private func waitForAttribution(_ engine: AttributionEngine, tool: Tool,
                                    timeout: TimeInterval = 3) async -> LocalAttribution? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            // Require project (the session row) so we don't observe a mid-ingest read where
            // surface totals are visible but the session upsert hasn't landed yet.
            if let a = await engine.attribution(for: tool), a.project != nil {
                return a
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        return await engine.attribution(for: tool)
    }

    func testClaudeAttributionFromStream() async throws {
        let store = try SQLiteStore(path: dbPath)
        let claude = FakeLocalAdapter()
        let codex = FakeLocalAdapter()
        let engine = AttributionEngine(store: store, claude: claude, codex: codex,
                                       bundle: try pricingBundle())
        await engine.start()

        claude.emit([
            claudeEvent(session: "s1", dedup: "a"),
            claudeEvent(session: "s1", dedup: "b", surface: "Subagent · reviewer"),
        ])

        let result = await waitForAttribution(engine, tool: .claude)
        let attr = try XCTUnwrap(result)
        XCTAssertEqual(attr.project, "/home/u/proj")
        XCTAssertEqual(attr.model, "claude-sonnet-4-6")
        XCTAssertEqual(attr.subagentCount, 1)
        // cache-hit = cacheRead / (input + cacheRead + cacheCreation) = 20 / (200 + 20 + 40)
        // over both events — cacheCreation (misses written to cache) is in the denominator (REV-21).
        XCTAssertEqual(try XCTUnwrap(attr.cacheHitRatio), 20.0 / 260.0, accuracy: 0.0001)
        XCTAssertGreaterThan(attr.estValue.thirtyDay, 0)
        XCTAssertEqual(try XCTUnwrap(attr.tokensPerMinute), Double(2 * 150) / 2, accuracy: 0.001)

        await engine.stop()
    }

    /// REV-20/STEP_32: a catch-up burst of honestly-backdated events (the parser now stamps the
    /// line's own timestamp) must not inflate the 2-min rate — old events fall outside the window.
    func testBackdatedCatchUpBurstDoesNotInflateRate() async throws {
        let store = try SQLiteStore(path: dbPath)
        let claude = FakeLocalAdapter()
        let codex = FakeLocalAdapter()
        let engine = AttributionEngine(store: store, claude: claude, codex: codex,
                                       bundle: try pricingBundle())
        await engine.start()

        let tenMinAgo = Date().addingTimeInterval(-600)
        claude.emit([
            claudeEvent(session: "s1", dedup: "old-1", at: tenMinAgo),
            claudeEvent(session: "s1", dedup: "old-2", at: tenMinAgo.addingTimeInterval(30)),
        ])

        let result = await waitForAttribution(engine, tool: .claude)
        let attr = try XCTUnwrap(result)
        XCTAssertNil(attr.tokensPerMinute,
                     "backfilled events outside the 2-min window must read as no live rate")

        await engine.stop()
    }

    func testCodexSurfaceSharesAndCacheHit() async throws {
        let store = try SQLiteStore(path: dbPath)
        let claude = FakeLocalAdapter()
        let codex = FakeLocalAdapter()
        let engine = AttributionEngine(store: store, claude: claude, codex: codex,
                                       bundle: try pricingBundle())
        await engine.start()

        // Fixture rebuilt in STEP_91. It previously read input 80 / cached 240 — cached three times
        // larger than the input it is a subset of, a payload the provider cannot emit. Now: a
        // Desktop thread whose 800-token prompt is 600 tokens of re-sent transcript, and a CLI
        // one-shot whose 200-token prompt is 100 cached.
        codex.emit([
            codexEvent(session: "d1", dedup: "d", surface: "Desktop",
                       tokens: 800, cached: 600, output: 200),
            codexEvent(session: "c1", dedup: "c", surface: "CLI",
                       tokens: 200, cached: 100, output: 50),
        ])

        let result = await waitForAttribution(engine, tool: .codex)
        let attr = try XCTUnwrap(result)
        // Codex cache hit = cached ÷ input (STEP_91): cached is *inside* input, so input is already
        // the whole prompt. 700 cached against 1,000 input.
        XCTAssertEqual(try XCTUnwrap(attr.cacheHitRatio), 700.0 / 1000.0, accuracy: 0.0001)
        // Surface shares count `input + output` on Codex (STEP_91) — adding the cache columns would
        // count the cached slice twice, and it tilts the bar toward whichever surface cached most.
        // Desktop 1,000 vs CLI 250.
        let shares = Dictionary(uniqueKeysWithValues: attr.surfaceShares.map { ($0.label, $0.fraction) })
        XCTAssertEqual(try XCTUnwrap(shares["Desktop"]), 0.8, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(shares["CLI"]), 0.2, accuracy: 0.0001)

        await engine.stop()
    }

    /// The convention-union rule at engine level (STEP_91): an old-era row that stores the cached
    /// count in `cache_read_tokens` must produce the same cache-hit ratio as a new-era row that
    /// stores it in `cache_creation_tokens`. Reading one column alone rendered `Cache hit 0%` for
    /// any window containing rows from the other era — 88% of this machine's stored Codex corpus.
    func testCodexCacheHitIsIdenticalAcrossBothStorageConventions() async throws {
        let store = try SQLiteStore(path: dbPath)
        let claude = FakeLocalAdapter()
        let codex = FakeLocalAdapter()
        let engine = AttributionEngine(store: store, claude: claude, codex: codex,
                                       bundle: try pricingBundle())
        await engine.start()

        // Same usage, both conventions, one window: 500 cached of 1,000 input in each era.
        codex.emit([
            codexEvent(session: "new", dedup: "n", surface: "CLI",
                       tokens: 1_000, cached: 500, output: 100),
            codexEvent(session: "old", dedup: "o", surface: "CLI",
                       tokens: 1_000, cached: 500, output: 100, readEra: true),
        ])

        let result = await waitForAttribution(engine, tool: .codex)
        let attr = try XCTUnwrap(result)
        XCTAssertEqual(try XCTUnwrap(attr.cacheHitRatio), 1000.0 / 2000.0, accuracy: 0.0001,
                       "an era's cached tokens must count wherever that era stored them")

        await engine.stop()
    }

    /// The two rate signals `recentTokens` feeds — `tokensPerMinute` (the §2.5a local rate) and
    /// `localTokensLast2Min` (the off-machine idle floor, state-engine rule 7) — count
    /// `input + output` and **never** the cache columns. This was always the code's behaviour and
    /// was never stated; STEP_91 makes it explicit, because the parser fix moves both numbers on
    /// Codex (reasoning no longer inflates `output`, so the rate falls by roughly a third) and a
    /// reader seeing that drop needs to know which quantity is supposed to have changed.
    func testCodexRateSignalsCountInputPlusOutputOnly() async throws {
        let store = try SQLiteStore(path: dbPath)
        let claude = FakeLocalAdapter()
        let codex = FakeLocalAdapter()
        let engine = AttributionEngine(store: store, claude: claude, codex: codex,
                                       bundle: try pricingBundle())
        await engine.start()

        // 1,000 input (600 of it cached) + 200 output in the last two minutes.
        codex.emit([codexEvent(session: "r1", dedup: "r", surface: "CLI",
                               tokens: 1_000, cached: 600, output: 200)])

        let result = await waitForAttribution(engine, tool: .codex)
        let attr = try XCTUnwrap(result)
        let idleFloor = await engine.localTokensLast2Min(for: .codex)
        XCTAssertEqual(idleFloor, 1_200,
                       "the idle floor counts input + output, not the cached slice again")
        // rateWindow is 2 minutes, so the per-minute figure is half the window's tokens.
        XCTAssertEqual(try XCTUnwrap(attr.tokensPerMinute), 600, accuracy: 0.001)

        await engine.stop()
    }

    func testCodexCacheHitNilWhenNoCachedTokens() async throws {
        let store = try SQLiteStore(path: dbPath)
        let claude = FakeLocalAdapter()
        let codex = FakeLocalAdapter()
        let engine = AttributionEngine(store: store, claude: claude, codex: codex,
                                       bundle: try pricingBundle())
        await engine.start()

        codex.emit([codexEvent(session: "z1", dedup: "z", surface: "CLI", tokens: 0, cached: 0)])

        let result = await waitForAttribution(engine, tool: .codex)
        let attr = try XCTUnwrap(result)
        XCTAssertNil(attr.cacheHitRatio, "zero denominator must stay nil, never fabricate 0%")

        await engine.stop()
    }

    // MARK: STEP_26 — window alignment, batch ingest, recency

    func testWindowStartAlignsAttributionWindow() async throws {
        let store = try SQLiteStore(path: dbPath)
        let claude = FakeLocalAdapter()
        let codex = FakeLocalAdapter()
        let engine = AttributionEngine(store: store, claude: claude, codex: codex,
                                       bundle: try pricingBundle())
        await engine.start()

        claude.emit([claudeEvent(session: "s1", dedup: "a")])
        _ = await waitForAttribution(engine, tool: .claude)

        // Window starting before the event includes it; a window starting after excludes it —
        // the §3.3 real-quota-window alignment (vs the old sliding now−5h).
        let before = await engine.attribution(for: .claude,
                                              windowStart: Date().addingTimeInterval(-60))
        XCTAssertFalse(try XCTUnwrap(before).surfaceShares.isEmpty)
        let after = await engine.attribution(for: .claude,
                                             windowStart: Date().addingTimeInterval(60))
        XCTAssertEqual(after?.surfaceShares ?? [], [], "event before window start must not count")

        await engine.stop()
    }

    func testBatchIngestPersistsWholeFlushAndTracksRecency() async throws {
        let store = try SQLiteStore(path: dbPath)
        let claude = FakeLocalAdapter()
        let codex = FakeLocalAdapter()
        let engine = AttributionEngine(store: store, claude: claude, codex: codex,
                                       bundle: try pricingBundle())
        await engine.start()

        // One flush = one batch = one transaction (STEP_26); all events must land.
        claude.emit([
            claudeEvent(session: "s1", dedup: "a"),
            claudeEvent(session: "s1", dedup: "b"),
            claudeEvent(session: "s2", dedup: "c"),
        ])
        let result = await waitForAttribution(engine, tool: .claude)
        let attr = try XCTUnwrap(result)
        XCTAssertEqual(try XCTUnwrap(attr.tokensPerMinute), Double(3 * 150) / 2, accuracy: 0.001,
                       "all three batched events must be ingested")

        // Recency (§15.1 tie-break input) reflects the newest event in the batch.
        let claudeActivity = await engine.lastActivityAt(for: .claude)
        let activity = try XCTUnwrap(claudeActivity)
        XCTAssertEqual(activity.timeIntervalSinceNow, 0, accuracy: 5)
        XCTAssertEqual(attr.lastActivityAt, activity)
        let codexActivity = await engine.lastActivityAt(for: .codex)
        XCTAssertNil(codexActivity, "no Codex activity observed")

        await engine.stop()
    }

    // MARK: REV-30 — liveness gap survives a restart

    /// A fresh engine (nothing ingested in-memory this launch, mirroring a restart mid-session)
    /// must seed the burn-card liveness timestamp from the persisted most-recent event, so the
    /// first render reads active instead of a false "Claude Code idle" until the first poll.
    func testLivenessSeededFromStoreSurvivesRestart() async throws {
        let store = try SQLiteStore(path: dbPath)
        let recent = Date().addingTimeInterval(-60)
        try await store.writeTokenEvents([claudeEvent(session: "s1", dedup: "a", at: recent)])

        let engine = AttributionEngine(store: store, claude: FakeLocalAdapter(),
                                       codex: FakeLocalAdapter(), bundle: try pricingBundle())
        await engine.start()   // fakes emit nothing → lastEventAt stays nil this launch

        let result = await engine.attribution(for: .claude)
        let attr = try XCTUnwrap(result)
        XCTAssertEqual(try XCTUnwrap(attr.lastActivityAt).timeIntervalSince1970,
                       recent.timeIntervalSince1970, accuracy: 1,
                       "burn-card liveness must be seeded from the persisted event")
        XCTAssertTrue(attr.isActive(now: Date()), "recent stored activity reads live after restart")
        // The since-launch detection / §15.1 tie-break signal must NOT be seeded by the store.
        let inMemory = await engine.lastActivityAt(for: .claude)
        XCTAssertNil(inMemory, "store seed must not leak into the since-launch detection signal")

        await engine.stop()
    }

    /// The store seed still honours the gap: a persisted event older than `idleGap` stays idle.
    func testLivenessStoreSeedIdleWhenStoredEventOlderThanGap() async throws {
        let store = try SQLiteStore(path: dbPath)
        let old = Date().addingTimeInterval(-LocalAttribution.idleGap - 120)
        try await store.writeTokenEvents([claudeEvent(session: "s1", dedup: "a", at: old)])

        let engine = AttributionEngine(store: store, claude: FakeLocalAdapter(),
                                       codex: FakeLocalAdapter(), bundle: try pricingBundle())
        await engine.start()

        let result = await engine.attribution(for: .claude)
        let attr = try XCTUnwrap(result)
        XCTAssertFalse(attr.isActive(now: Date()),
                       "a stored event older than idleGap must not read as a live session")

        await engine.stop()
    }

    // MARK: STEP_170 — a growing rollout file is local activity

    /// The tester's 2026-09-03 case, in miniature. The last *token* line is well past `idleGap`,
    /// but the rollout file is still gaining lines — Codex writes a turn's `token_count` twenty to
    /// thirty minutes after the work starts. Token-only liveness calls that idle and the Elsewhere
    /// notification fires at a machine that is working.
    func testFileGrowthKeepsTheToolLiveWithoutTokenLines() async throws {
        let store = try SQLiteStore(path: dbPath)
        let stale = Date().addingTimeInterval(-LocalAttribution.idleGap - 600)
        try await store.writeTokenEvents([TokenEvent(
            tool: .codex, sessionId: "s1", project: "/repo", model: "gpt-5.5",
            surfaceBucket: "IDE extension", startedAt: stale, inputTokens: 100, outputTokens: 20,
            cacheCreationTokens: 0, cacheReadTokens: 0, recordedAt: stale, dedupKey: "a",
            originator: "codex_vscode")])

        let codex = FakeLocalAdapter()
        let engine = AttributionEngine(store: store, claude: FakeLocalAdapter(),
                                       codex: codex, bundle: try pricingBundle())
        await engine.start()

        let beforeResult = await engine.attribution(for: .codex)
        let before = try XCTUnwrap(beforeResult)
        XCTAssertFalse(before.isActive(now: Date()),
                       "precondition: with only a stale token line the tool reads idle")

        codex.emitWrite(at: Date())

        var attr: LocalAttribution?
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            attr = await engine.attribution(for: .codex)
            if attr?.isActive(now: Date()) == true { break }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        let after = try XCTUnwrap(attr)
        XCTAssertTrue(after.isActive(now: Date()),
                      "a watched file gaining lines is evidence a local surface is alive")
        XCTAssertFalse(LocalAttribution.isConfirmedIdle(lastActivityAt: after.lastActivityAt,
                                                        now: Date()),
                       "the Elsewhere notification's idle test must not fire while a file grows")

        // Liveness only: a write is never evidence of an amount.
        XCTAssertEqual(after.modelTotals.reduce(0) { $0 + $1.inputTokens },
                       before.modelTotals.reduce(0) { $0 + $1.inputTokens },
                       "a token-less append must add no tokens")
        XCTAssertEqual(after.estValue.thirtyDay, before.estValue.thirtyDay,
                       "a token-less append must move no est. token value")
        let inMemory = await engine.lastActivityAt(for: .codex)
        XCTAssertNil(inMemory,
                     "file growth must not leak into the since-launch detection / tie-break signal")

        await engine.stop()
    }

    func testCurrentSessionExcludesStaleSessions() async throws {
        let store = try SQLiteStore(path: dbPath)
        // A session last seen 6 hours ago must not count as the current session (5-hour window).
        let old = Date().addingTimeInterval(-6 * 3_600)
        try await store.writeTokenEvents([TokenEvent(
            tool: .claude, sessionId: "old", project: "/old", model: "m", surfaceBucket: "Claude Code",
            startedAt: old, inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0, cacheReadTokens: 0,
            recordedAt: old, dedupKey: "old")])

        let recent = try await store.currentSession(tool: .claude, since: Date().addingTimeInterval(-18_000))
        XCTAssertNil(recent)
    }

    // MARK: Span-aligned local value (REV-18 — off-machine estimator input)

    func testLocalValuePerMinValuesOnlyTheSpan() async throws {
        let store = try SQLiteStore(path: dbPath)
        let engine = AttributionEngine(store: store, claude: FakeLocalAdapter(),
                                       codex: FakeLocalAdapter(), bundle: try pricingBundle())
        await engine.start()   // loads the pricing table

        let start = Date().addingTimeInterval(-600)
        let end = start.addingTimeInterval(120)
        try await store.writeTokenEvents([
            // 1M input at 3.00 $/Mtok inside the span → $3.00 over 2 minutes → 1.50 $/min.
            TokenEvent(tool: .claude, sessionId: "s1", project: "/p", model: "claude-sonnet-4-6",
                       surfaceBucket: "Claude Code", startedAt: start,
                       inputTokens: 1_000_000, outputTokens: 0,
                       cacheCreationTokens: 0, cacheReadTokens: 0,
                       recordedAt: start.addingTimeInterval(60), dedupKey: "in-span"),
            // After the span — must not leak into the valuation.
            TokenEvent(tool: .claude, sessionId: "s1", project: "/p", model: "claude-sonnet-4-6",
                       surfaceBucket: "Claude Code", startedAt: start,
                       inputTokens: 5_000_000, outputTokens: 0,
                       cacheCreationTokens: 0, cacheReadTokens: 0,
                       recordedAt: end.addingTimeInterval(60), dedupKey: "after-span"),
        ])

        let rate = await engine.localValuePerMin(for: .claude, from: start, until: end)

        XCTAssertEqual(try XCTUnwrap(rate), 1.50, accuracy: 0.0001)
    }

    func testLocalValuePerMinNilOnEmptySpan() async throws {
        let store = try SQLiteStore(path: dbPath)
        let engine = AttributionEngine(store: store, claude: FakeLocalAdapter(),
                                       codex: FakeLocalAdapter(), bundle: try pricingBundle())
        let at = Date()
        let rate = await engine.localValuePerMin(for: .claude, from: at, until: at)
        XCTAssertNil(rate, "zero-length span has no rate")
    }

    // MARK: Local signals belong to an account (decision record 0006)

    /// For an identified account only its own sessions' signals are its activity. Another
    /// account's event or write, and one with no tag, are stored but move neither liveness, the
    /// token rate nor which surfaces are active, also when they were queued before the switch.
    func testOtherAccountsSessionDoesNotKeepLiveAccountActive() async throws {
        for tool in Tool.allCases {
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let (local, idle) = (FakeLocalAdapter(), FakeLocalAdapter())
            let engine = AttributionEngine(store: store, claude: tool == .claude ? local : idle,
                                           codex: tool == .codex ? local : idle,
                                           bundle: try pricingBundle())
            await engine.start()
            let accountA = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                                 workspaceId: "00000000-0000-4000-8000-0000000000a1")
            let accountB = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                                 workspaceId: "00000000-0000-4000-8000-0000000000b2")

            // A is live and works on two surfaces.
            await engine.setLiveAccount(tool: tool, account: accountA, firstAccount: false)
            var cli = localEvent(tool, session: "a-cli", dedup: "x", surface: "Codex CLI", tokens: 500)
            cli.accountKey = accountA
            var desktop = localEvent(tool, session: "a-app", dedup: "y", surface: "Codex Desktop", tokens: 400)
            desktop.accountKey = accountA
            local.emit([cli, desktop])
            let underA = await waitForAttribution(engine, tool: tool)
            let activeA = SurfaceWorkSplit(underA?.surfaceShares ?? []).activeSurfaces(now: Date())
            XCTAssertEqual(activeA.count, 2)
            XCTAssertNotNil(underA?.lastActivityAt)

            // The switch to B. A write of A's file that was queued, and one with no tag, arrive after.
            await engine.setLiveAccount(tool: tool, account: accountB, firstAccount: false)
            local.emitWrite(at: Date(), account: accountA)
            local.emitWrite(at: Date(), account: nil)
            var lateA = localEvent(tool, session: "a-cli", dedup: "z", surface: "Codex CLI", tokens: 100)
            lateA.accountKey = accountA
            local.emit([lateA])
            try await Task.sleep(nanoseconds: 300_000_000)

            // A's sessions are recorded, and none of them is B's: no totals, no surfaces, no
            // liveness.
            let underB = await engine.attribution(for: tool)
            XCTAssertNil(underB, "A's sessions add nothing to B")
            var inMemory = await engine.lastActivityAt(for: tool)
            XCTAssertNil(inMemory)
            let recent = await engine.localTokensLast2Min(for: tool)
            XCTAssertEqual(recent, 0)
            let signal = await engine.lastLocalSignalAt(for: tool)
            XCTAssertNil(signal)

            // B's own write is B's liveness.
            local.emitWrite(at: Date(), account: accountB)
            var live: Date?
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                live = await engine.lastLocalSignalAt(for: tool)
                if live != nil { break }
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            XCTAssertNotNil(live)
            inMemory = await engine.lastActivityAt(for: tool)
            XCTAssertNil(inMemory, "a write is liveness, not a token event")
            await engine.stop()
        }
    }

    /// After a relaunch a session file can name another account than the one stored for its
    /// session. The store's owner wins: the session's write and tokens are A's, not B's.
    func testStoredOwnerWinsOverTheSignalsOwner() async throws {
        for tool in Tool.allCases {
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let (local, idle) = (FakeLocalAdapter(), FakeLocalAdapter())
            let engine = AttributionEngine(store: store, claude: tool == .claude ? local : idle,
                                           codex: tool == .codex ? local : idle,
                                           bundle: try pricingBundle())
            await engine.start()
            let accountA = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                                 workspaceId: "00000000-0000-4000-8000-0000000000a1")
            let accountB = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                                 workspaceId: "00000000-0000-4000-8000-0000000000b2")
            var stored = localEvent(tool, session: "s1", dedup: "a1", surface: "CLI", tokens: 5,
                                    at: Date().addingTimeInterval(-7200))
            stored.accountKey = accountA
            try await store.writeTokenEvents([stored])

            await engine.setLiveAccount(tool: tool, account: accountB, firstAccount: false)
            local.emitWrite(at: Date(), account: accountB, sessionId: "s1")
            var later = localEvent(tool, session: "s1", dedup: "a2", surface: "CLI", tokens: 500)
            later.accountKey = accountB
            local.emit([later])
            try await Task.sleep(nanoseconds: 300_000_000)
            let signal = await engine.lastLocalSignalAt(for: tool)
            XCTAssertNil(signal, "\(tool): A's session is not B's liveness")
            let recent = await engine.localTokensLast2Min(for: tool)
            XCTAssertEqual(recent, 0, "\(tool): A's session's tokens are not B's")

            await engine.setLiveAccount(tool: tool, account: accountA, firstAccount: false)
            let at = Date()
            local.emitWrite(at: at, account: accountB, sessionId: "s1")
            var live: Date?
            for _ in 0..<75 where live == nil {
                live = await engine.lastLocalSignalAt(for: tool)
                if live == nil { try? await Task.sleep(nanoseconds: 40_000_000) }
            }
            XCTAssertEqual(live, at, "\(tool): the stored owner's liveness")
            await engine.stop()
        }
    }

    /// A stored-owner lookup that fails says nothing about the session's owner: its write is
    /// left out this round, not counted under the account its file names. A write that names
    /// no session still counts by its own owner.
    func testFailedOwnerLookupLeavesTheSignalOut() async throws {
        for tool in Tool.allCases {
            let store = try SQLiteStore(path: dbPath + ".lookup.\(tool.rawValue)")
            let (local, idle) = (FakeLocalAdapter(), FakeLocalAdapter())
            let engine = AttributionEngine(store: store, claude: tool == .claude ? local : idle,
                                           codex: tool == .codex ? local : idle,
                                           bundle: try pricingBundle())
            await engine.start()
            let account = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                                workspaceId: "00000000-0000-4000-8000-0000000000a1")
            await engine.setLiveAccount(tool: tool, account: account, firstAccount: false)
            try await store.withPool { pool in
                try pool.write { db in try db.execute(sql: "ALTER TABLE local_sessions RENAME TO hidden") }
            }
            local.emitWrite(at: Date(), account: account, sessionId: "s1")
            try await Task.sleep(nanoseconds: 300_000_000)
            let left = await engine.lastLocalSignalAt(for: tool)
            XCTAssertNil(left, "\(tool): left out while the lookup fails")
            let at = Date()
            local.emitWrite(at: at, account: account)
            var counted: Date?
            for _ in 0..<75 where counted == nil {
                counted = await engine.lastLocalSignalAt(for: tool)
                if counted == nil { try? await Task.sleep(nanoseconds: 40_000_000) }
            }
            XCTAssertEqual(counted, at, "\(tool): no session, no lookup")
            await engine.stop()
        }
    }

    /// A session of the live account that has written lines and no token count yet: there are
    /// no rows to attribute, and the write still shows as local work. Another account's write
    /// does not.
    func testMatchedWriteWithNoTokenRowsIsLocalWork() async throws {
        for tool in Tool.allCases {
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let (local, idle) = (FakeLocalAdapter(), FakeLocalAdapter())
            let engine = AttributionEngine(store: store, claude: tool == .claude ? local : idle,
                                           codex: tool == .codex ? local : idle,
                                           bundle: try pricingBundle())
            await engine.start()
            let mine = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                             workspaceId: "00000000-0000-4000-8000-0000000000a1")
            let theirs = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                               workspaceId: "00000000-0000-4000-8000-0000000000b2")
            await engine.setLiveAccount(tool: tool, account: mine, firstAccount: false)

            local.emitWrite(at: Date(), account: theirs)
            try await Task.sleep(nanoseconds: 300_000_000)
            var signal = await engine.lastLocalSignalAt(for: tool)
            XCTAssertNil(signal, "another account's write is not this account's work")

            let at = Date()
            local.emitWrite(at: at, account: mine)
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                signal = await engine.lastLocalSignalAt(for: tool)
                if signal != nil { break }
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            XCTAssertEqual(signal, at)
            let attribution = await engine.attribution(for: tool)
            XCTAssertNil(attribution, "there is still nothing stored to attribute")
        }
    }

    /// The popover totals and the daily report of the live account: a session of another
    /// account, stored beside its own, adds no token, session, project, surface or dollar.
    func testOtherAccountsSessionAddsNothingToPopoverOrDailyReport() async throws {
        for tool in Tool.allCases {
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let engine = AttributionEngine(store: store, claude: FakeLocalAdapter(),
                                           codex: FakeLocalAdapter(), bundle: try pricingBundle())
            await engine.start()
            let accountA = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                                 workspaceId: "00000000-0000-4000-8000-0000000000a1")
            let accountB = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                                 workspaceId: "00000000-0000-4000-8000-0000000000b2")
            await engine.setLiveAccount(tool: tool, account: accountA, firstAccount: false)
            var own = localEvent(tool, session: "a-cli", dedup: "a1", surface: "Codex CLI", tokens: 500)
            own.accountKey = accountA
            try await store.writeTokenEvents([own])
            let windowStart = Date().addingTimeInterval(-3600)
            let alone = await engine.attribution(for: tool, windowStart: windowStart)
            // A moment ahead, so the day's half-open read includes events of this very second.
            let dayEnd = Date().addingTimeInterval(5)
            let aloneDay = try await engine.dailyReport(for: tool, now: dayEnd)
            XCTAssertEqual(aloneDay.sessionCount, 1)

            var other = localEvent(tool, session: "b-app", dedup: "b1", surface: "Codex Desktop", tokens: 90_000, output: 9_000)
            other.accountKey = accountB
            let untagged = localEvent(tool, session: "u-ide", dedup: "u1", surface: "IDE extension", tokens: 7_000)
            try await store.writeTokenEvents([other, untagged])
            let beside = await engine.attribution(for: tool, windowStart: windowStart)
            let besideDay = try await engine.dailyReport(for: tool, now: dayEnd)

            XCTAssertEqual(beside?.modelTotals, alone?.modelTotals)
            XCTAssertEqual(beside?.sessionCount, 1)
            XCTAssertEqual(beside?.surfaceShares.map(\.label), ["Codex CLI"])
            XCTAssertEqual(beside?.windowValue, alone?.windowValue)
            XCTAssertEqual(beside?.estValue.thirtyDay, alone?.estValue.thirtyDay)
            XCTAssertEqual(besideDay.totalTokens, aloneDay.totalTokens)
            XCTAssertEqual(besideDay.sessionCount, 1)
            XCTAssertEqual(besideDay.value, aloneDay.value)
            XCTAssertEqual(besideDay.surfaces.map(\.bucket), aloneDay.surfaces.map(\.bucket))
            await engine.stop()
        }
    }

    /// A request of `account` in `project` on `model`, `daysAgo` days before `end`.
    private func periodEvent(_ tool: Tool, session: String, project: String, model: String,
                             tokens: Int, account: AccountKey?, daysAgo: Double,
                             end: Date) -> TokenEvent {
        let at = end.addingTimeInterval(-daysAgo * 86_400)
        var event = TokenEvent(tool: tool, sessionId: session, project: project, model: model,
                               surfaceBucket: session.hasPrefix("b") ? "Codex Desktop" : "Codex CLI",
                               startedAt: at, inputTokens: tokens, outputTokens: 0,
                               cacheCreationTokens: 0, cacheReadTokens: 0, recordedAt: at,
                               dedupKey: session)
        event.accountKey = account
        return event
    }

    /// A week-long period through the engine reads only the live account's sessions: another
    /// account's session, with its own tokens, project and model, changes no total, row, model
    /// row, session count or surface.
    func testPeriodReportReadsOnlyTheLiveAccountsSessions() async throws {
        for tool in Tool.allCases {
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let engine = AttributionEngine(store: store, claude: FakeLocalAdapter(),
                                           codex: FakeLocalAdapter(), bundle: try pricingBundle())
            await engine.start()
            let accountA = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                                 workspaceId: "00000000-0000-4000-8000-0000000000a1")
            let accountB = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                                 workspaceId: "00000000-0000-4000-8000-0000000000b2")
            let end = Date(timeIntervalSince1970: 1_794_304_800)   // invented, mid-November 2026
            let week = DateInterval(start: end.addingTimeInterval(-7 * 86_400), end: end)
            try await store.writeTokenEvents([
                periodEvent(tool, session: "a-1", project: "/u/mine", model: "claude-sonnet-4-6",
                            tokens: 500, account: accountA, daysAgo: 5, end: end),
                periodEvent(tool, session: "a-2", project: "/u/mine", model: "claude-sonnet-4-6",
                            tokens: 300, account: accountA, daysAgo: 1, end: end),
                periodEvent(tool, session: "b-1", project: "/u/theirs", model: "gpt-5.5",
                            tokens: 90_000, account: accountB, daysAgo: 3, end: end),
                periodEvent(tool, session: "u-1", project: "/u/untagged", model: "gpt-5.5",
                            tokens: 7_000, account: nil, daysAgo: 2, end: end),
            ])

            await engine.setLiveAccount(tool: tool, account: accountA, firstAccount: false)
            let r = try await engine.periodReport(for: tool, period: .thisWeek, interval: week,
                                                  now: end)
            XCTAssertEqual(r.totalTokens, 800)
            XCTAssertEqual(r.sessionCount, 2)
            XCTAssertEqual(r.projects.map(\.name), ["/u/mine"])
            XCTAssertEqual(r.projects.first?.models.map(\.model), ["claude-sonnet-4-6"],
                           "model rows are returned outside today too")
            XCTAssertEqual(r.projects.first?.models.map(\.tokens), [800])
            XCTAssertEqual(r.surfaces.map(\.bucket), ["Codex CLI"])
            XCTAssertEqual(r.identity, LocalReportIdentity(tool: tool, account: accountA,
                                                           owner: .only(accountA),
                                                           period: .thisWeek, start: week.start))

            // The first account, with the past sessions' owners assigned, also reads the
            // sessions that name no account, and still never B's.
            await engine.setSessionOwnersAssigned(tool: tool)
            await engine.setLiveAccount(tool: tool, account: accountA, firstAccount: true)
            let withUnowned = try await engine.periodReport(for: tool, period: .thisWeek,
                                                            interval: week, now: end)
            XCTAssertEqual(withUnowned.totalTokens, 7_800)
            XCTAssertEqual(withUnowned.sessionCount, 3)
            XCTAssertEqual(withUnowned.projects.map(\.name), ["/u/untagged", "/u/mine"])
            XCTAssertEqual(withUnowned.identity?.owner, .withUnowned(accountA))
            await engine.stop()
        }
    }

    /// The first identified account: a session with no tag is its own in the popover totals,
    /// the estimated value, the daily report and liveness; another account's is not. The second
    /// account reads its own only, and the first again after A → B → A.
    func testFirstAccountReadsSessionsWithNoAccount() async throws {
        for tool in Tool.allCases {
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let (local, idle) = (FakeLocalAdapter(), FakeLocalAdapter())
            let engine = AttributionEngine(store: store, claude: tool == .claude ? local : idle,
                                           codex: tool == .codex ? local : idle,
                                           bundle: try pricingBundle())
            await engine.start()
            await engine.setSessionOwnersAssigned(tool: tool)
            let accountA = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                                 workspaceId: "00000000-0000-4000-8000-0000000000a1")
            let accountB = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                                 workspaceId: "00000000-0000-4000-8000-0000000000b2")
            var own = localEvent(tool, session: "a-cli", dedup: "a1", surface: "Codex CLI", tokens: 500)
            own.accountKey = accountA
            var other = localEvent(tool, session: "b-app", dedup: "b1", surface: "Codex Desktop", tokens: 90_000)
            other.accountKey = accountB
            let untagged = localEvent(tool, session: "u-ide", dedup: "u1", surface: "IDE extension", tokens: 7_000)
            try await store.writeTokenEvents([own, other, untagged])
            let windowStart = Date().addingTimeInterval(-3600)
            let dayEnd = Date().addingTimeInterval(5)

            await engine.setLiveAccount(tool: tool, account: accountA, firstAccount: true)
            let underA = await engine.attribution(for: tool, windowStart: windowStart)
            let dayA = try await engine.dailyReport(for: tool, now: dayEnd)
            XCTAssertEqual(underA?.sessionCount, 2)
            XCTAssertEqual(Set(underA?.surfaceShares.map(\.label) ?? []),
                           ["Codex CLI", "IDE extension"])
            XCTAssertEqual(dayA.totalTokens, 7_500)
            XCTAssertEqual(dayA.sessionCount, 2)
            XCTAssertGreaterThan(dayA.value, 0)

            await engine.setLiveAccount(tool: tool, account: accountB, firstAccount: false)
            let dayB = try await engine.dailyReport(for: tool, now: dayEnd)
            XCTAssertEqual(dayB.totalTokens, 90_000)
            XCTAssertEqual(dayB.sessionCount, 1)
            local.emitWrite(at: Date(), account: nil)
            try await Task.sleep(nanoseconds: 300_000_000)
            let signalB = await engine.lastLocalSignalAt(for: tool)
            XCTAssertNil(signalB, "a write with no tag is not B's work")

            await engine.setLiveAccount(tool: tool, account: accountA, firstAccount: true)
            let dayAgain = try await engine.dailyReport(for: tool, now: dayEnd)
            XCTAssertEqual(dayAgain.totalTokens, dayA.totalTokens)
            XCTAssertEqual(dayAgain.value, dayA.value)
            let at = Date()
            local.emitWrite(at: at, account: nil)
            var signal: Date?
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                signal = await engine.lastLocalSignalAt(for: tool)
                if signal != nil { break }
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            XCTAssertEqual(signal, at, "a write with no tag is the first account's work")
            await engine.stop()
        }
    }

    /// After a relaunch nothing is held in memory yet. The live account's own stored event is
    /// its liveness and makes its surface active; a newer stored event of another account is
    /// neither.
    func testLivenessOfLiveAccountSurvivesRelaunch() async throws {
        for tool in Tool.allCases {
            let store = try SQLiteStore(path: dbPath + ".\(tool.rawValue)")
            let accountA = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                                 workspaceId: "00000000-0000-4000-8000-0000000000a1")
            let accountB = AccountKey.identified(tool: tool, userId: "user-synthetic-0001",
                                                 workspaceId: "00000000-0000-4000-8000-0000000000b2")
            let ownAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 120)
            var own = TokenEvent(tool: tool, sessionId: "a-cli", project: "/repo",
                                 model: "gpt-5.5", surfaceBucket: "Codex CLI", startedAt: ownAt,
                                 inputTokens: 500, outputTokens: 0, cacheCreationTokens: 0,
                                 cacheReadTokens: 0, recordedAt: ownAt, dedupKey: "a1")
            own.accountKey = accountA
            var other = TokenEvent(tool: tool, sessionId: "b-app", project: "/repo",
                                   model: "gpt-5.5", surfaceBucket: "Codex Desktop",
                                   startedAt: ownAt.addingTimeInterval(60), inputTokens: 900,
                                   outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0,
                                   recordedAt: ownAt.addingTimeInterval(60), dedupKey: "b1")
            other.accountKey = accountB
            try await store.writeTokenEvents([own, other])

            // The relaunched engine: no flush seen, the live account restored.
            let engine = AttributionEngine(store: store, claude: FakeLocalAdapter(),
                                           codex: FakeLocalAdapter(), bundle: try pricingBundle())
            await engine.setLiveAccount(tool: tool, account: accountA, firstAccount: false)
            let attribution = await engine.attribution(
                for: tool, windowStart: ownAt.addingTimeInterval(-3600))
            XCTAssertEqual(attribution?.lastActivityAt, ownAt)
            XCTAssertEqual(attribution?.surfaceShares.map(\.label), ["Codex CLI"])
            XCTAssertEqual(attribution?.surfaceShares.first?.lastEventAt, ownAt)
            let active = SurfaceWorkSplit(attribution?.surfaceShares ?? [])
                .activeSurfaces(now: ownAt.addingTimeInterval(60))
            XCTAssertEqual(active.count, 1)
        }
    }
}
