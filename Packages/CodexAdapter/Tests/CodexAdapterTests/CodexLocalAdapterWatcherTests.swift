import XCTest
import KvotarCore
@testable import CodexAdapter

/// Regression test for BUG-1 on the Codex watcher: an append to a watched rollout file fires the
/// `DispatchSource` handler, which must schedule a flush and emit the parsed `TokenEvent` without
/// tripping the concurrency executor assertion ("Incorrect actor executor assumption" → SIGABRT).
/// Mirrors `ClaudeLocalAdapterWatcherTests`; drives a real filesystem write in a temp dir.
///
/// STEP_26 adds the `deltaSignals` coverage: batched `tokenEvents` delivery and the quota-429
/// observation from a token-less error flush (Codex burn-tier crossing is covered by the shared
/// `BurnTierTracker` tests in KvotarCore plus the Claude watcher test).
final class CodexLocalAdapterWatcherTests: XCTestCase {

    private actor Collector {
        private(set) var batches: [[TokenEvent]] = []
        private(set) var signals: [LocalDeltaSignal] = []
        private(set) var writes: [LocalWrite] = []
        func add(_ b: [TokenEvent]) { batches.append(b) }
        func add(_ s: LocalDeltaSignal) { signals.append(s) }
        func add(_ w: LocalWrite) { writes.append(w) }
        var events: [TokenEvent] { batches.flatMap { $0 } }
        var count: Int { batches.reduce(0) { $0 + $1.count } }
        var signalCount: Int { signals.count }
        var writeCount: Int { writes.count }
    }

    private let sessionMeta =
        #"{"type":"session_meta","payload":{"originator":"codex_cli_rs","source":"cli"}}"# + "\n"
    private let tokenCountLine =
        #"{"type":"response_item","timestamp":"2026-07-01T10:05:00Z","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":30,"output_tokens":10,"cached_input_tokens":0,"reasoning_output_tokens":0,"total_tokens":40}}}}"# + "\n"
    /// When `quota429Line` was written: recent, so it is not history, and 90 seconds before the
    /// read, so an observation dated by the read time cannot pass for it. Whole seconds, as the
    /// line's text carries them.
    private let quota429At = Date(
        timeIntervalSince1970: (Date().timeIntervalSince1970 - 90).rounded(.down))
    /// Working-assumption quota-429 error line (D1 — shape unconfirmed; see
    /// `CodexJSONLParser.detectQuota429`). No token usage → its flush has zero events.
    private var quota429Line: String { Self.limitLine(at: quota429At) }

    private static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        return formatter.string(from: date)
    }

    /// A limit line written at `at`, or with no timestamp at all when `at` is nil.
    private static func limitLine(at: Date?) -> String {
        let time = at.map { #","timestamp":"\#(iso($0))""# } ?? ""
        return #"{"type":"event_msg"\#(time),"payload":{"type":"error","message":"Rate limit exceeded (429): usage_limit_reached"}}"# + "\n"
    }

    /// A token line written at `at` carrying `tokens` input tokens.
    private static func tokenLine(at: Date, tokens: Int) -> String {
        #"{"type":"response_item","timestamp":"\#(iso(at))","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":\#(tokens),"output_tokens":0,"cached_input_tokens":0,"reasoning_output_tokens":0,"total_tokens":\#(tokens)}}}}"# + "\n"
    }

    /// An ordinary mid-turn line: real rollouts are mostly `item_completed` / `message` /
    /// `reasoning` / `custom_tool_call`, and the turn's `token_count` lands only at the end.
    /// Carries no usage and nothing that looks like a quota 429.
    private let midTurnLine =
        #"{"type":"response_item","timestamp":"2026-07-01T10:05:30Z","payload":{"type":"reasoning","summary":[]}}"# + "\n"

    private func makeRoot() throws -> (root: URL, file: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aptest-codex-\(UUID().uuidString)", isDirectory: true)
        let sessionsDir = root.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        // Pre-existing file whose line 1 is the session_meta (originator/surface), read at
        // startWatching; the offset is seeded past it, so only appended events are reported.
        let file = sessionsDir.appendingPathComponent("rollout.jsonl")
        try Data(sessionMeta.utf8).write(to: file)
        return (root, file)
    }

    private func append(_ line: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line.utf8))
        try handle.close()
    }

    func testWatcherEmitsEventOnRealFileAppend() async throws {
        let (root, file) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let adapter = CodexLocalAdapter(roots: [root], metadataReader: .isolated(), debounceInterval: .milliseconds(50))
        let collector = Collector()
        let consumer = Task { for await b in adapter.tokenEvents { await collector.add(b) } }
        defer { consumer.cancel() }

        await adapter.startWatching()

        try append(tokenCountLine, to: file)

        var delivered = await waitFor(collector, timeout: 3) { await $0.count > 0 }
        if !delivered {
            await adapter.flush()
            delivered = await waitFor(collector, timeout: 2) { await $0.count > 0 }
        }
        await adapter.stopWatching()

        XCTAssertTrue(delivered, "watcher did not emit a TokenEvent")
        let events = await collector.events
        let event = try XCTUnwrap(events.first)
        XCTAssertEqual(event.tool, .codex)
        XCTAssertEqual(event.surfaceBucket, "CLI")   // codex_cli_rs → CLI (§8.4)
        XCTAssertEqual(event.inputTokens, 30)
        XCTAssertEqual(event.outputTokens, 10)
        let batches = await collector.batches
        XCTAssertEqual(batches.count, 1, "one flush → one batch on the stream")
    }

    func testQuota429ObservationEmittedFromTokenlessFlush() async throws {
        let (root, file) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let adapter = CodexLocalAdapter(roots: [root], metadataReader: .isolated(), debounceInterval: .milliseconds(50))
        let collector = Collector()
        let consumer = Task { for await s in adapter.deltaSignals { await collector.add(s) } }
        defer { consumer.cancel() }

        await adapter.startWatching()
        try append(quota429Line, to: file)
        await adapter.flush()
        let delivered = await waitFor(collector, timeout: 3) { await $0.signalCount > 0 }
        await adapter.stopWatching()

        XCTAssertTrue(delivered, "no delta signal emitted for a 429-only flush")
        let signals = await collector.signals
        let signal = try XCTUnwrap(signals.first)
        XCTAssertEqual(signal.tool, .codex)
        XCTAssertFalse(signal.subagentCountChanged, "Codex has no subagent concept")
        XCTAssertEqual(signal.quota429Observations.count, 1)
        XCTAssertEqual(signal.quota429Observations.first?.sourceFile, "rollout.jsonl")
        XCTAssertEqual(signal.quota429Observations.first?.observedAt, quota429At,
                       "a live limit line is dated by its own time, not the read time")
    }

    /// A limit line with no timestamp at all still counts, dated by the read.
    func testQuota429LineWithoutTimeIsDatedByTheRead() async throws {
        let (root, file) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let adapter = CodexLocalAdapter(roots: [root], metadataReader: .isolated(), debounceInterval: .milliseconds(50))
        let collector = Collector()
        let consumer = Task { for await s in adapter.deltaSignals { await collector.add(s) } }
        defer { consumer.cancel() }

        await adapter.startWatching()
        let start = Date()
        try append(Self.limitLine(at: nil), to: file)
        await adapter.flush()
        let delivered = await waitFor(collector, timeout: 3) { await $0.signalCount > 0 }
        let end = Date()
        await adapter.stopWatching()

        XCTAssertTrue(delivered)
        let first = await collector.signals.first
        let observed = try XCTUnwrap(first?.quota429Observations.first)
        XCTAssertGreaterThanOrEqual(observed.observedAt, start)
        XCTAssertLessThanOrEqual(observed.observedAt, end)
    }

    /// STEP_170 — the tester's 2026-09-03 case at the adapter seam. Codex appends a whole turn's
    /// worth of lines before it writes any `token_count`, so a flush reports `events=0` while the
    /// surface is plainly working. That flush must still report a **local write**: the liveness
    /// timestamp the Elsewhere notification's idle test reads.
    func testTokenlessAppendEmitsLocalWriteButNoTokenEvent() async throws {
        let (root, file) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let adapter = CodexLocalAdapter(roots: [root], metadataReader: .isolated(), debounceInterval: .milliseconds(50))
        let collector = Collector()
        let writes = Task { for await w in adapter.localWrites { await collector.add(w) } }
        let tokens = Task { for await b in adapter.tokenEvents { await collector.add(b) } }
        let deltas = Task { for await s in adapter.deltaSignals { await collector.add(s) } }
        defer { writes.cancel(); tokens.cancel(); deltas.cancel() }

        await adapter.startWatching()
        try append(midTurnLine, to: file)
        await adapter.flush()
        let delivered = await waitFor(collector, timeout: 3) { await $0.writeCount > 0 }
        await adapter.stopWatching()

        XCTAssertTrue(delivered, "a token-less append must report a local write")
        let count = await collector.count
        XCTAssertEqual(count, 0, "a mid-turn line carries no usage — it must add no TokenEvent")
        let signals = await collector.signalCount
        XCTAssertEqual(signals, 0, "liveness must not travel as a meaningful delta (no tripwire)")
    }

    /// The whole 2026-09-03 turn, appended the way Codex writes one: ten token-less lines over the
    /// working span, then the `token_count` half an hour later. Every append reports a local write,
    /// none of the first ten adds a `TokenEvent`, and the last one adds exactly one — the seam the
    /// tester's "idle here, working elsewhere" complaint turned on, driven from a committed fixture
    /// rather than a one-off harness (STEP_173).
    func testWholeLateTokenTurnReportsWritesThroughoutAndOneEventAtTheEnd() async throws {
        let (root, file) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let fixture = try XCTUnwrap(Bundle.module.url(
            forResource: "codex_local_late_token_count", withExtension: "jsonl"))
        // Line 1 is the session_meta the temp file already carries; replay the rest as appends.
        let body = try String(contentsOf: fixture, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true).dropFirst()

        let adapter = CodexLocalAdapter(roots: [root], metadataReader: .isolated(), debounceInterval: .milliseconds(50))
        let collector = Collector()
        let writes = Task { for await w in adapter.localWrites { await collector.add(w) } }
        let tokens = Task { for await b in adapter.tokenEvents { await collector.add(b) } }
        defer { writes.cancel(); tokens.cancel() }

        await adapter.startWatching()
        for (index, line) in body.enumerated() {
            try append(String(line) + "\n", to: file)
            await adapter.flush()
            let delivered = await waitFor(collector, timeout: 3) { await $0.writeCount > index }
            XCTAssertTrue(delivered, "append \(index + 1) must report a local write")
            if index < body.count - 1 {
                let count = await collector.count
                XCTAssertEqual(count, 0,
                               "line \(index + 1) carries no token accounting — it must add no event")
            }
        }
        await adapter.stopWatching()

        let count = await collector.count
        XCTAssertEqual(count, 1, "only the closing token_count is usage")
    }

    /// Regression: a `session_meta` line longer than the old bounded 8192-byte first-line read
    /// (real Codex Desktop sessions embed instructions and run ~20 KB). The originator must still
    /// resolve — otherwise events fall back to the `Unknown` surface bucket even though line 1
    /// names the surface (dogfood: active session showed "Active surface: Unknown").
    func testLargeSessionMetaResolvesOriginator() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aptest-codex-\(UUID().uuidString)", isDirectory: true)
        let sessionsDir = root.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Inflate line 1 past 8192 bytes with a large (ignored) instructions field, exactly as a
        // real Codex Desktop session_meta does; originator/source still name the IDE-extension surface.
        let filler = String(repeating: "x", count: 16_000)
        let bigMeta = #"{"type":"session_meta","payload":{"originator":"codex_vscode","source":"vscode","instructions":"\#(filler)"}}"# + "\n"
        XCTAssertGreaterThan(bigMeta.utf8.count, 8192, "meta line must exceed the old read bound")
        let file = sessionsDir.appendingPathComponent("rollout.jsonl")
        try Data(bigMeta.utf8).write(to: file)

        let adapter = CodexLocalAdapter(roots: [root], metadataReader: .isolated(), debounceInterval: .milliseconds(50))
        let collector = Collector()
        let consumer = Task { for await b in adapter.tokenEvents { await collector.add(b) } }
        defer { consumer.cancel() }

        await adapter.startWatching()
        try append(tokenCountLine, to: file)
        var delivered = await waitFor(collector, timeout: 3) { await $0.count > 0 }
        if !delivered {
            await adapter.flush()
            delivered = await waitFor(collector, timeout: 2) { await $0.count > 0 }
        }
        await adapter.stopWatching()

        XCTAssertTrue(delivered, "watcher did not emit a TokenEvent")
        let events = await collector.events
        let event = try XCTUnwrap(events.first)
        XCTAssertEqual(event.surfaceBucket, "IDE extension",
                       "large session_meta line 1 must still resolve the surface, not fall back to Unknown")
        XCTAssertEqual(event.originator, "codex_vscode")
    }

    private func waitFor(_ collector: Collector, timeout: TimeInterval,
                         condition: (Collector) async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition(collector) { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return await condition(collector)
    }

    // MARK: The session's owner on every local signal (decision record 0006)

    /// A session file that is first seen empty gets its header later. The header is read then:
    /// the events, the limit event and the write that follow all carry the session's owner.
    func testHeaderArrivingAfterDiscoveryStillTagsTheSession() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aptest-codex-\(UUID().uuidString)", isDirectory: true)
        let sessionsDir = root.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = sessionsDir.appendingPathComponent("rollout.jsonl")
        try Data().write(to: file)

        let adapter = CodexLocalAdapter(roots: [root], metadataReader: .isolated(), debounceInterval: .milliseconds(50))
        let collector = Collector()
        let writes = Task { for await w in adapter.localWrites { await collector.add(w) } }
        let tokens = Task { for await b in adapter.tokenEvents { await collector.add(b) } }
        let deltas = Task { for await s in adapter.deltaSignals { await collector.add(s) } }
        defer { writes.cancel(); tokens.cancel(); deltas.cancel() }

        await adapter.startWatching()
        let taggedMeta = #"{"type":"session_meta","payload":{"originator":"codex_cli_rs","source":"cli","creator_user_id":"\#(SyntheticAccount.user)","creator_account_id":"\#(SyntheticAccount.business)"}}"# + "\n"
        try append(taggedMeta + tokenCountLine + quota429Line, to: file)
        await adapter.flush()
        let delivered = await waitFor(collector, timeout: 3) {
            let hasEvent = await $0.count > 0
            let hasSignal = await $0.signalCount > 0
            let hasWrite = await $0.writeCount > 0
            return hasEvent && hasSignal && hasWrite
        }
        await adapter.stopWatching()

        XCTAssertTrue(delivered)
        let event = await collector.events.first
        XCTAssertEqual(event?.accountKey, SyntheticAccount.businessKey)
        XCTAssertEqual(event?.surfaceBucket, "CLI", "the surface is resolved from the late header too")
        let observed = await collector.signals.flatMap(\.quota429Observations)
        XCTAssertEqual(observed.map(\.accountKey), [SyntheticAccount.businessKey])
        let written = await collector.writes
        XCTAssertEqual(written.map(\.accountKey), [SyntheticAccount.businessKey])
    }

    /// A session file cut back and written again under the same path may be another account's
    /// session. Its new header replaces the remembered one, so what follows carries the new
    /// owner and not the old.
    func testFileRewrittenUnderTheSamePathTakesItsNewOwner() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aptest-codex-\(UUID().uuidString)", isDirectory: true)
        let sessionsDir = root.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = sessionsDir.appendingPathComponent("rollout.jsonl")
        func header(_ workspace: String) -> String {
            #"{"type":"session_meta","payload":{"originator":"codex_cli_rs","source":"cli","creator_user_id":"\#(SyntheticAccount.user)","creator_account_id":"\#(workspace)"}}"# + "\n"
        }
        let longer = header(SyntheticAccount.personal)
            + String(repeating: midTurnLine, count: 8)
        try Data(longer.utf8).write(to: file)

        let adapter = CodexLocalAdapter(roots: [root], metadataReader: .isolated(), debounceInterval: .milliseconds(50))
        let collector = Collector()
        let tokens = Task { for await b in adapter.tokenEvents { await collector.add(b) } }
        let writes = Task { for await w in adapter.localWrites { await collector.add(w) } }
        defer { tokens.cancel(); writes.cancel() }

        await adapter.startWatching()
        try Data((header(SyntheticAccount.business) + tokenCountLine).utf8).write(to: file)
        await adapter.flush()
        let delivered = await waitFor(collector, timeout: 3) {
            let hasEvent = await $0.count > 0
            let hasWrite = await $0.writeCount > 0
            return hasEvent && hasWrite
        }
        await adapter.stopWatching()

        XCTAssertTrue(delivered)
        let events = await collector.events
        XCTAssertEqual(events.map(\.accountKey), [SyntheticAccount.businessKey])
        let written = await collector.writes
        XCTAssertEqual(Set(written.map(\.accountKey)), [SyntheticAccount.businessKey])
    }

    /// A file with no tag reports its write with no owner; the reader decides what that proves.
    func testUntaggedFileWriteCarriesNoOwner() async throws {
        let (root, file) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let adapter = CodexLocalAdapter(roots: [root], metadataReader: .isolated(), debounceInterval: .milliseconds(50))
        let collector = Collector()
        let writes = Task { for await w in adapter.localWrites { await collector.add(w) } }
        defer { writes.cancel() }

        await adapter.startWatching()
        try append(midTurnLine, to: file)
        await adapter.flush()
        let delivered = await waitFor(collector, timeout: 3) { await $0.writeCount > 0 }
        await adapter.stopWatching()

        XCTAssertTrue(delivered)
        let written = await collector.writes
        XCTAssertEqual(written.map(\.accountKey), [nil])
        XCTAssertEqual(written.map(\.sessionId), [CodexLocalAdapter.sessionId(forFilePath: file.path)],
                       "the write names its session, so the reader can take the stored owner")
    }
}

// MARK: - Old lines read live (docs/spec/local-usage.md, "The live watcher")

/// A file found after launch is read from its start: a restored compressed session, a resumed
/// one, a file that shrank. Its old lines deliver their requests with their own times and raise
/// no signal; a current line beside them still does.
extension CodexLocalAdapterWatcherTests {

    /// A clock the test moves; the adapter judges its signal by it.
    private final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ value: Date) { self.value = value }
        var now: Date {
            get { lock.lock(); defer { lock.unlock() }; return value }
            set { lock.lock(); value = newValue; lock.unlock() }
        }
    }

    private func observedAdapter(_ root: URL) -> (CodexLocalAdapter, Collector, [Task<Void, Never>]) {
        let adapter = CodexLocalAdapter(roots: [root], metadataReader: .isolated(),
                                        debounceInterval: .milliseconds(50))
        let collector = Collector()
        let tasks = [
            Task { for await b in adapter.tokenEvents { await collector.add(b) } },
            Task { for await s in adapter.deltaSignals { await collector.add(s) } },
            Task { for await w in adapter.localWrites { await collector.add(w) } },
        ]
        return (adapter, collector, tasks)
    }

    /// Writes a whole file at once under the sessions folder, the way a restore leaves one.
    @discardableResult
    private func discover(_ text: String, named name: String, in root: URL) throws -> URL {
        let file = root.appendingPathComponent("sessions/\(name).jsonl")
        try Data(text.utf8).write(to: file, options: .atomic)
        return file
    }

    /// Flushes until `condition` holds or the time runs out.
    private func flushUntil(_ adapter: CodexLocalAdapter, _ collector: Collector,
                            timeout: TimeInterval = 5,
                            _ condition: (Collector) async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            await adapter.flush()
            if await condition(collector) { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return await condition(collector)
    }

    private var cliHeader: String { sessionMeta }
    private var vscodeHeader: String {
        #"{"type":"session_meta","payload":{"originator":"codex_vscode","source":"vscode"}}"# + "\n"
    }

    /// Test 1: restored history plus one real turn before the first read. Every request arrives
    /// with its own time; the signal carries no limit and no burn crossing, and is meaningful
    /// only through the current line's surface.
    func testRestoredHistoryWithALiveLineSignalsOnlyTheLiveLine() async throws {
        let (root, _) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (adapter, collector, tasks) = observedAdapter(root)
        defer { tasks.forEach { $0.cancel() } }
        await adapter.startWatching()

        let now = Date()
        let old = now.addingTimeInterval(-3 * 86_400).rounded()
        let current = now.addingTimeInterval(-5).rounded()
        try discover(cliHeader
                     + Self.tokenLine(at: old, tokens: 400_000)
                     + Self.tokenLine(at: old.addingTimeInterval(60), tokens: 300_000)
                     + Self.limitLine(at: old.addingTimeInterval(120))
                     + Self.tokenLine(at: current, tokens: 40),
                     named: "rollout-restored", in: root)
        let delivered = await flushUntil(adapter, collector) {
            let events = await $0.count
            let signals = await $0.signalCount
            return events >= 3 && signals >= 1
        }
        await adapter.stopWatching()

        XCTAssertTrue(delivered)
        let events = await collector.events
        XCTAssertEqual(events.map(\.recordedAt), [old, old.addingTimeInterval(60), current],
                       "every request is delivered with its own time, not the read time")
        let signals = await collector.signals
        XCTAssertEqual(signals.count, 1)
        let signal = try XCTUnwrap(signals.first)
        XCTAssertTrue(signal.quota429Observations.isEmpty, "the old limit line is history")
        XCTAssertFalse(signal.burnTierCrossed, "700k old tokens are history")
        XCTAssertTrue(signal.surfaceBucketChanged, "the current line's surface is new")
    }

    /// Test 2 and the later-flush proof: history alone delivers its requests and the session's
    /// write, and no signal. The next current request on the same surface is the first signal,
    /// with the first-seen flag; one more on that surface raises nothing, so the limit line
    /// after it is the next signal, with the flag clear.
    func testHistoryOnlyRaisesNoSignalAndTheNextLiveLineIsTheFirst() async throws {
        let (root, _) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (adapter, collector, tasks) = observedAdapter(root)
        defer { tasks.forEach { $0.cancel() } }
        await adapter.startWatching()

        let old = Date().addingTimeInterval(-86_400).rounded()
        let file = try discover(cliHeader
                                + Self.tokenLine(at: old, tokens: 900_000)
                                + Self.limitLine(at: old.addingTimeInterval(30)),
                                named: "rollout-history", in: root)
        let read = await flushUntil(adapter, collector) {
            let events = await $0.count
            let writes = await $0.writes
            return events >= 1 && writes.contains { $0.sessionId == "rollout-history" }
        }
        XCTAssertTrue(read)
        let events = await collector.events
        XCTAssertEqual(events.map(\.recordedAt), [old])

        try append(Self.tokenLine(at: Date().addingTimeInterval(-2), tokens: 40), to: file)
        let first = await flushUntil(adapter, collector) { await $0.signalCount >= 1 }
        XCTAssertTrue(first)
        var signals = await collector.signals
        XCTAssertEqual(signals.count, 1, "the history flush raised nothing before it")
        XCTAssertTrue(signals[0].surfaceBucketChanged)
        XCTAssertFalse(signals[0].burnTierCrossed)
        XCTAssertTrue(signals[0].quota429Observations.isEmpty)

        let limitAt = Date().addingTimeInterval(-1).rounded()
        try append(Self.tokenLine(at: Date().addingTimeInterval(-1), tokens: 41)
                   + Self.limitLine(at: limitAt), to: file)
        let second = await flushUntil(adapter, collector) { await $0.signalCount >= 2 }
        await adapter.stopWatching()
        XCTAssertTrue(second)
        signals = await collector.signals
        XCTAssertEqual(signals.count, 2)
        XCTAssertFalse(signals[1].surfaceBucketChanged, "the surface is known by now")
        XCTAssertEqual(signals[1].quota429Observations.map(\.observedAt), [limitAt])
    }

    /// A restored prefix and a current line with no usage, both before the file is found: the
    /// session's write is reported, and no signal; a current limit line after it is the first.
    func testRestoredPrefixWithATokenlessAppendReportsTheWriteOnly() async throws {
        let (root, _) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (adapter, collector, tasks) = observedAdapter(root)
        defer { tasks.forEach { $0.cancel() } }
        await adapter.startWatching()

        let old = Date().addingTimeInterval(-86_400).rounded()
        // The suffix is current: a mid-turn line with no usage, written seconds ago.
        let currentMidTurn =
            #"{"type":"response_item","timestamp":"\#(Self.iso(Date().addingTimeInterval(-3)))","payload":{"type":"reasoning","summary":[]}}"# + "\n"
        let file = try discover(cliHeader + Self.tokenLine(at: old, tokens: 900_000)
                                + currentMidTurn, named: "rollout-prefix", in: root)
        let read = await flushUntil(adapter, collector) {
            let events = await $0.count
            let writes = await $0.writes
            return events >= 1 && writes.contains { $0.sessionId == "rollout-prefix" }
        }
        XCTAssertTrue(read)
        let batches = await collector.batches
        XCTAssertEqual(batches.count, 1, "one read, one batch")
        XCTAssertEqual(batches.first?.map(\.recordedAt), [old],
                       "only the old request is delivered; the current line carries no usage")
        XCTAssertEqual(batches.first?.map(\.inputTokens), [900_000])
        XCTAssertEqual(batches.first?.map(\.sessionId), ["rollout-prefix"])

        try append(quota429Line, to: file)
        let first = await flushUntil(adapter, collector) { await $0.signalCount >= 1 }
        await adapter.stopWatching()
        XCTAssertTrue(first)
        let signals = await collector.signals
        XCTAssertEqual(signals.count, 1)
        XCTAssertEqual(signals[0].quota429Observations.map(\.observedAt), [quota429At])
    }

    /// A current heavy turn with real timestamps still crosses the burn tier.
    func testCurrentHeavyTurnCrossesTheBurnTier() async throws {
        let (root, file) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (adapter, collector, tasks) = observedAdapter(root)
        defer { tasks.forEach { $0.cancel() } }
        await adapter.startWatching()

        try append(Self.tokenLine(at: Date().addingTimeInterval(-20), tokens: 15_000)
                   + Self.tokenLine(at: Date().addingTimeInterval(-10), tokens: 10_000), to: file)
        let delivered = await flushUntil(adapter, collector) { await $0.signalCount >= 1 }
        await adapter.stopWatching()
        XCTAssertTrue(delivered)
        let first = await collector.signals.first
        let signal = try XCTUnwrap(first)
        XCTAssertTrue(signal.burnTierCrossed)
    }

    /// High with current tokens; nine minutes later history alone is read. It must not report
    /// the drop the burst's expiry would show; the next current line does.
    func testHistoryOnlyFlushAfterTheBurnWindowLeavesTheTierAlone() async throws {
        let (root, file) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let other = root.appendingPathComponent("sessions/rollout-ide.jsonl")
        try Data(vscodeHeader.utf8).write(to: other)
        let (adapter, collector, tasks) = observedAdapter(root)
        defer { tasks.forEach { $0.cancel() } }
        let start = Date().rounded()
        let clock = TestClock(start)
        await adapter.useClock { clock.now }
        await adapter.startWatching()

        try append(Self.tokenLine(at: start, tokens: 10_000), to: file)
        let high = await flushUntil(adapter, collector) { await $0.signalCount >= 1 }
        XCTAssertTrue(high)
        var signals = await collector.signals
        XCTAssertTrue(signals[0].burnTierCrossed, "none → high")

        clock.now = start.addingTimeInterval(9 * 60)
        // On a surface not seen yet, so history that signalled would show up as a third signal.
        let otherHeader =
            #"{"type":"session_meta","payload":{"originator":"some_other_tool","source":"x"}}"# + "\n"
        try discover(otherHeader + Self.tokenLine(at: start.addingTimeInterval(-3600), tokens: 5),
                     named: "rollout-late-history", in: root)
        let read = await flushUntil(adapter, collector) { await $0.count >= 2 }
        XCTAssertTrue(read)

        try append(Self.tokenLine(at: clock.now, tokens: 10), to: other)
        let next = await flushUntil(adapter, collector) { await $0.signalCount >= 2 }
        await adapter.stopWatching()
        XCTAssertTrue(next)
        signals = await collector.signals
        XCTAssertEqual(signals.count, 2, "the history flush raised nothing")
        XCTAssertTrue(signals[1].surfaceBucketChanged, "this is the IDE line's signal")
        XCTAssertTrue(signals[1].burnTierCrossed, "high → none is reported by the live flush")
    }
}

private extension Date {
    /// Whole seconds, as a line's ISO 8601 text without fractions carries them.
    func rounded() -> Date { Date(timeIntervalSince1970: timeIntervalSince1970.rounded(.down)) }
}
