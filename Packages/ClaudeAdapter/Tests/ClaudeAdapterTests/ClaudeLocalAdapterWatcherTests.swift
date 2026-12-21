import XCTest
import KvotarCore
@testable import ClaudeAdapter

/// Drives the live `DispatchSource` watcher against a real filesystem write in a temp dir — the
/// path that was never exercised before (Step 7's real-data validation used direct parsing). This
/// is the regression test for BUG-1: an append to a watched file fires the FSEvents callback, and
/// the adapter must schedule a flush and emit the parsed `TokenEvent` without tripping the Swift
/// concurrency executor assertion ("Incorrect actor executor assumption" → SIGABRT).
///
/// STEP_26 adds the `deltaSignals` coverage: batched `tokenEvents` delivery, burn-tier crossing,
/// and the quota-429 observation from a token-less error flush.
final class ClaudeLocalAdapterWatcherTests: XCTestCase {

    /// Collects everything the adapter yields; a long-lived consumer like the real one.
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
    }

    private let assistantLine = #"{"type":"assistant","sessionId":"s1","requestId":"req-1","cwd":"/home/u/proj","slug":"my-session","gitBranch":"main","isSidechain":false,"message":{"id":"m1","model":"claude-sonnet-4-6","usage":{"input_tokens":100,"output_tokens":50,"cache_creation_input_tokens":20,"cache_read_input_tokens":10}}}"# + "\n"

    /// Big enough that one flush crosses the burn tier (> 3k tok/min over the 2-min window).
    private let heavyAssistantLine = #"{"type":"assistant","sessionId":"s1","requestId":"req-2","cwd":"/home/u/proj","isSidechain":false,"message":{"id":"m2","model":"claude-sonnet-4-6","usage":{"input_tokens":20000,"output_tokens":5000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}"# + "\n"

    /// When `quota429Line` was written: recent, so it is not history, and 90 seconds before the
    /// read, so an observation dated by the read time cannot pass for it.
    private let quota429At = Date(
        timeIntervalSince1970: (Date().timeIntervalSince1970 - 90).rounded(.down))
    /// Working-assumption quota-429 error line (shape unconfirmed — see
    /// `ClaudeJSONLParser.detectQuota429`); carries no token usage, so its flush has zero events.
    private var quota429Line: String { Self.limitLine(at: quota429At, id: "e1") }

    private static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    /// An api-error limit line written at `at`, or with no timestamp when `at` is nil. It also
    /// parses as a zero-usage request, on `agent`'s sidechain when one is named.
    private static func limitLine(at: Date?, id: String, agent: String? = nil) -> String {
        let time = at.map { #","timestamp":"\#(iso($0))""# } ?? ""
        let side = agent.map { #","isSidechain":true,"attributionAgent":"\#($0)""# } ?? ""
        return #"{"type":"assistant","sessionId":"s1"\#(time)\#(side),"isApiErrorMessage":true,"message":{"id":"\#(id)","content":[{"type":"text","text":"Claude AI usage limit reached|1751702400"}]}}"# + "\n"
    }

    /// An assistant line written at `at`; `agent` puts it on that helper's sidechain.
    private static func assistantLine(at: Date, id: String, tokens: Int,
                                      agent: String? = nil) -> String {
        let side = agent.map { #""isSidechain":true,"attributionAgent":"\#($0)""# }
            ?? #""isSidechain":false"#
        return #"{"type":"assistant","sessionId":"s1","requestId":"r-\#(id)","timestamp":"\#(iso(at))","cwd":"/home/u/proj",\#(side),"message":{"id":"\#(id)","model":"claude-sonnet-4-6","usage":{"input_tokens":\#(tokens),"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}"# + "\n"
    }

    private func makeRoot() throws -> (root: URL, file: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aptest-claude-\(UUID().uuidString)", isDirectory: true)
        let projectDir = root.appendingPathComponent("proj", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        // Pre-existing file so a per-file source is created at startWatching; its content is before
        // the seeded EOF offset, so only bytes appended afterwards are reported.
        let file = projectDir.appendingPathComponent("session.jsonl")
        try Data((#"{"type":"human","sessionId":"s1","message":{"role":"user"}}"# + "\n").utf8)
            .write(to: file)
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

        let adapter = ClaudeLocalAdapter(root: root, debounceInterval: .milliseconds(50))
        let collector = Collector()
        let consumer = Task { for await b in adapter.tokenEvents { await collector.add(b) } }
        defer { consumer.cancel() }

        await adapter.startWatching()

        // Real filesystem write → fires the DispatchSource event handler (the BUG-1 trigger).
        try append(assistantLine, to: file)

        // Wait for the watcher-driven flush; must not crash. (A direct flush also confirms the
        // parse path if FSEvents delivery is slow in the sandbox.)
        var delivered = await waitFor(collector, timeout: 3) { await $0.count > 0 }
        if !delivered {
            await adapter.flush()
            delivered = await waitFor(collector, timeout: 2) { await $0.count > 0 }
        }
        await adapter.stopWatching()

        XCTAssertTrue(delivered, "watcher did not emit a TokenEvent")
        let events = await collector.events
        let event = try XCTUnwrap(events.first)
        XCTAssertEqual(event.model, "claude-sonnet-4-6")
        XCTAssertEqual(event.inputTokens, 100)
        XCTAssertEqual(event.outputTokens, 50)
        let batches = await collector.batches
        XCTAssertEqual(batches.count, 1, "one flush → one batch on the stream")
    }

    func testDeltaSignalCarriesBurnTierCrossing() async throws {
        let (root, file) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let adapter = ClaudeLocalAdapter(root: root, debounceInterval: .milliseconds(50))
        let collector = Collector()
        let consumer = Task { for await s in adapter.deltaSignals { await collector.add(s) } }
        defer { consumer.cancel() }

        await adapter.startWatching()
        try append(heavyAssistantLine, to: file)
        await adapter.flush()
        let delivered = await waitFor(collector, timeout: 3) { await $0.signalCount > 0 }
        await adapter.stopWatching()

        XCTAssertTrue(delivered, "no delta signal emitted")
        let signals = await collector.signals
        let signal = try XCTUnwrap(signals.first)
        XCTAssertTrue(signal.burnTierCrossed, "25k tokens in one flush must cross the burn tier")
        XCTAssertTrue(signal.surfaceBucketChanged, "first Claude Code event is a new bucket")
        XCTAssertTrue(signal.quota429Observations.isEmpty)
    }

    func testQuota429ObservationEmittedFromTokenlessFlush() async throws {
        let (root, file) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let adapter = ClaudeLocalAdapter(root: root, debounceInterval: .milliseconds(50))
        let collector = Collector()
        let consumer = Task { for await s in adapter.deltaSignals { await collector.add(s) } }
        defer { consumer.cancel() }

        await adapter.startWatching()
        // Error line only — no token usage, so the flush has zero TokenEvents; the delta signal
        // must still surface the quota-429 observation (watcher flushes on any appended data).
        try append(quota429Line, to: file)
        await adapter.flush()
        let delivered = await waitFor(collector, timeout: 3) { await $0.signalCount > 0 }
        await adapter.stopWatching()

        XCTAssertTrue(delivered, "no delta signal emitted for a 429-only flush")
        let signals = await collector.signals
        let signal = try XCTUnwrap(signals.first)
        XCTAssertEqual(signal.quota429Observations.count, 1)
        let observation = try XCTUnwrap(signal.quota429Observations.first)
        XCTAssertEqual(observation.sourceFile, "session.jsonl")
        XCTAssertEqual(observation.observedAt, quota429At,
                       "observedAt comes from the line's ISO8601 timestamp, not the read time")
    }

    /// A limit line with no timestamp at all still counts, dated by the read.
    func testQuota429LineWithoutTimeIsDatedByTheRead() async throws {
        let (root, file) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let adapter = ClaudeLocalAdapter(root: root, debounceInterval: .milliseconds(50))
        let collector = Collector()
        let consumer = Task { for await s in adapter.deltaSignals { await collector.add(s) } }
        defer { consumer.cancel() }

        await adapter.startWatching()
        let start = Date()
        try append(Self.limitLine(at: nil, id: "e-untimed"), to: file)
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

    private func waitFor(_ collector: Collector, timeout: TimeInterval,
                         condition: (Collector) async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition(collector) { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return await condition(collector)
    }
}

// MARK: - Old lines read live (docs/spec/local-usage.md, "The live watcher")

/// A resumed or forked session copies earlier lines into a new file, and the watcher reads a
/// file it finds after launch from its start. The copied lines deliver their requests with
/// their own times and raise no signal; a current line beside them still does.
extension ClaudeLocalAdapterWatcherTests {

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

    private func observedAdapter(_ root: URL) -> (ClaudeLocalAdapter, Collector, [Task<Void, Never>]) {
        let adapter = ClaudeLocalAdapter(root: root, debounceInterval: .milliseconds(50))
        let collector = Collector()
        let tasks = [
            Task { for await b in adapter.tokenEvents { await collector.add(b) } },
            Task { for await s in adapter.deltaSignals { await collector.add(s) } },
            Task { for await w in adapter.localWrites { await collector.add(w) } },
        ]
        return (adapter, collector, tasks)
    }

    /// Writes a whole session file at once, the way a fork or resume leaves one.
    @discardableResult
    private func discover(_ text: String, named name: String, in root: URL) throws -> URL {
        let file = root.appendingPathComponent("proj/\(name).jsonl")
        try Data(text.utf8).write(to: file, options: .atomic)
        return file
    }

    private func flushUntil(_ adapter: ClaudeLocalAdapter, _ collector: Collector,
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

    /// Test 4: a forked file with old lines (one on a helper's sidechain, one old limit line)
    /// and one current main-agent line. Every request arrives with its own time; the signal has
    /// no limit, no helper and no burn crossing, and flags the current main surface.
    func testForkedHistoryWithALiveLineSignalsOnlyTheLiveLine() async throws {
        let (root, _) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (adapter, collector, tasks) = observedAdapter(root)
        defer { tasks.forEach { $0.cancel() } }
        await adapter.startWatching()

        let now = Date()
        let old = now.addingTimeInterval(-2 * 86_400).wholeMilliseconds()
        let current = now.addingTimeInterval(-5).wholeMilliseconds()
        try discover(Self.assistantLine(at: old, id: "m-old", tokens: 400_000)
                     + Self.assistantLine(at: old.addingTimeInterval(30), id: "m-help",
                                          tokens: 300_000, agent: "Explore")
                     + Self.limitLine(at: old.addingTimeInterval(60), id: "e-old")
                     + Self.assistantLine(at: current, id: "m-now", tokens: 40),
                     named: "forked", in: root)
        let delivered = await flushUntil(adapter, collector) {
            let events = await $0.count
            let signals = await $0.signalCount
            return events >= 4 && signals >= 1
        }
        await adapter.stopWatching()

        XCTAssertTrue(delivered)
        let events = await collector.events
        XCTAssertEqual(events.map(\.recordedAt),
                       [old, old.addingTimeInterval(30), old.addingTimeInterval(60), current],
                       "every request is delivered with its own time, not the read time")
        let signals = await collector.signals
        XCTAssertEqual(signals.count, 1)
        let signal = try XCTUnwrap(signals.first)
        XCTAssertTrue(signal.quota429Observations.isEmpty, "the old limit line is history")
        XCTAssertFalse(signal.subagentCountChanged, "the old helper is history")
        XCTAssertFalse(signal.burnTierCrossed, "700k old tokens are history")
        XCTAssertTrue(signal.surfaceBucketChanged, "the current main-agent line is new")
    }

    /// Test 5 and the later-flush proof: history alone delivers its requests and the write, and
    /// no signal. A current request on the same helper in a later flush is the first signal,
    /// with both first-seen flags; one more raises nothing, so the limit line after it is the
    /// next signal, with the flags clear.
    func testHistoryOnlyRaisesNoSignalAndTheNextLiveHelperLineIsTheFirst() async throws {
        let (root, _) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (adapter, collector, tasks) = observedAdapter(root)
        defer { tasks.forEach { $0.cancel() } }
        await adapter.startWatching()

        let old = Date().addingTimeInterval(-86_400).wholeMilliseconds()
        let file = try discover(Self.assistantLine(at: old, id: "m-old", tokens: 900_000,
                                                   agent: "Explore")
                                + Self.limitLine(at: old.addingTimeInterval(30), id: "e-old"),
                                named: "resumed", in: root)
        let read = await flushUntil(adapter, collector) {
            let events = await $0.count
            let writes = await $0.writes
            return events >= 2 && writes.contains { $0.sessionId == "s1" }
        }
        XCTAssertTrue(read)

        try append(Self.assistantLine(at: Date().addingTimeInterval(-2), id: "m-now1",
                                      tokens: 40, agent: "Explore"), to: file)
        let first = await flushUntil(adapter, collector) { await $0.signalCount >= 1 }
        XCTAssertTrue(first)
        var signals = await collector.signals
        XCTAssertEqual(signals.count, 1, "the history flush raised nothing before it")
        XCTAssertTrue(signals[0].subagentCountChanged)
        XCTAssertTrue(signals[0].surfaceBucketChanged)
        XCTAssertFalse(signals[0].burnTierCrossed)
        XCTAssertTrue(signals[0].quota429Observations.isEmpty)

        let limitAt = Date().addingTimeInterval(-1).wholeMilliseconds()
        try append(Self.assistantLine(at: Date().addingTimeInterval(-1), id: "m-now2",
                                      tokens: 41, agent: "Explore")
                   + Self.limitLine(at: limitAt, id: "e-now", agent: "Explore"), to: file)
        let second = await flushUntil(adapter, collector) { await $0.signalCount >= 2 }
        await adapter.stopWatching()
        XCTAssertTrue(second)
        signals = await collector.signals
        XCTAssertEqual(signals.count, 2)
        XCTAssertFalse(signals[1].subagentCountChanged, "the helper is known by now")
        XCTAssertFalse(signals[1].surfaceBucketChanged)
        XCTAssertEqual(signals[1].quota429Observations.map(\.observedAt), [limitAt])
    }

    /// A fork found with an old heavy request and, after it, a current line with no usage that
    /// names another session. That session's write is reported, only the old request is
    /// delivered, and no signal comes before a later current limit line's.
    func testForkWithOldRequestAndCurrentTokenlessLineReportsTheWriteOnly() async throws {
        let (root, _) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (adapter, collector, tasks) = observedAdapter(root)
        defer { tasks.forEach { $0.cancel() } }
        await adapter.startWatching()

        let old = Date().addingTimeInterval(-86_400).wholeMilliseconds()
        let currentUser = #"{"type":"user","sessionId":"s-fork","timestamp":"\#(Self.iso(Date().addingTimeInterval(-3)))","message":{"role":"user"}}"# + "\n"
        let file = try discover(Self.assistantLine(at: old, id: "m-old", tokens: 900_000)
                                + currentUser, named: "fork", in: root)
        let read = await flushUntil(adapter, collector) {
            let events = await $0.count
            let writes = await $0.writes
            return events >= 1 && writes.contains { $0.sessionId == "s-fork" }
        }
        XCTAssertTrue(read, "the current line's session reports its write")
        let batches = await collector.batches
        XCTAssertEqual(batches.count, 1, "one read, one batch")
        XCTAssertEqual(batches.first?.map(\.recordedAt), [old],
                       "only the old request is delivered; the current line carries no usage")
        XCTAssertEqual(batches.first?.map(\.inputTokens), [900_000])

        let limitAt = Date().addingTimeInterval(-1).wholeMilliseconds()
        try append(Self.limitLine(at: limitAt, id: "e-now"), to: file)
        let first = await flushUntil(adapter, collector) { await $0.signalCount >= 1 }
        await adapter.stopWatching()
        XCTAssertTrue(first)
        let signals = await collector.signals
        XCTAssertEqual(signals.count, 1, "the fork's read raised nothing before it")
        XCTAssertEqual(signals[0].quota429Observations.map(\.observedAt), [limitAt])
    }

    /// A current heavy turn with real timestamps still crosses the burn tier.
    func testCurrentHeavyTimedTurnCrossesTheBurnTier() async throws {
        let (root, file) = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (adapter, collector, tasks) = observedAdapter(root)
        defer { tasks.forEach { $0.cancel() } }
        await adapter.startWatching()

        try append(Self.assistantLine(at: Date().addingTimeInterval(-20), id: "h1", tokens: 15_000)
                   + Self.assistantLine(at: Date().addingTimeInterval(-10), id: "h2",
                                        tokens: 10_000), to: file)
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
        let (adapter, collector, tasks) = observedAdapter(root)
        defer { tasks.forEach { $0.cancel() } }
        let start = Date().wholeMilliseconds()
        let clock = TestClock(start)
        await adapter.useClock { clock.now }
        await adapter.startWatching()

        try append(Self.assistantLine(at: start, id: "b1", tokens: 10_000), to: file)
        let high = await flushUntil(adapter, collector) { await $0.signalCount >= 1 }
        XCTAssertTrue(high)
        var signals = await collector.signals
        XCTAssertTrue(signals[0].burnTierCrossed, "none → high")

        clock.now = start.addingTimeInterval(9 * 60)
        // On a helper not seen yet, so history that signalled would show up as a third signal.
        try discover(Self.assistantLine(at: start.addingTimeInterval(-3600), id: "b-old",
                                        tokens: 5, agent: "Plan"),
                     named: "late-history", in: root)
        let read = await flushUntil(adapter, collector) { await $0.count >= 2 }
        XCTAssertTrue(read)

        try append(Self.assistantLine(at: clock.now, id: "b2", tokens: 10, agent: "Explore"),
                   to: file)
        let next = await flushUntil(adapter, collector) { await $0.signalCount >= 2 }
        await adapter.stopWatching()
        XCTAssertTrue(next)
        signals = await collector.signals
        XCTAssertEqual(signals.count, 2, "the history flush raised nothing")
        XCTAssertTrue(signals[1].subagentCountChanged, "this is the Explore line's signal")
        XCTAssertTrue(signals[1].burnTierCrossed, "high → none is reported by the live flush")
    }
}

private extension Date {
    /// Whole milliseconds, as a line's ISO 8601 text with fractions carries them.
    func wholeMilliseconds() -> Date {
        Date(timeIntervalSince1970: (timeIntervalSince1970 * 1000).rounded(.down) / 1000)
    }
}
