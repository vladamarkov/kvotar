import Foundation
import KvotarCore

/// Codex local JSONL adapter (Baseline §8.4, §8.5, task Step 11).
///
/// Watches Codex's session-log trees for new/appended logs, parses `payload.type == "token_count"`
/// events via `CodexJSONLParser`, and emits normalized `TokenEvent`s on `tokenEvents`. It is a
/// pure reporter: it never writes to `SQLiteStore` (ARCHITECTURE.md §Adapter protocols) — a
/// future consumer persists the stream via `SQLiteStore.writeTokenEvents(_:)`.
///
/// The shared filesystem plumbing (recursive directory watching, per-file `DispatchSource`s, offset
/// tracking, partial-line carry, fd bound, debounce) lives in `JSONLDirectoryWatcher` (STEP_24);
/// this adapter injects only its Codex-specific behavior.
///
/// **Differences from Claude:** originator/source live only on line 1 of each file
/// (`session_meta`, §8.4), not on every event — `fileOriginators` caches the resolved
/// `(originator, surfaceBucket)` pair per file, populated once via the watcher's `onNewFile` hook.
/// `fileMetadata` caches the `state_5.sqlite` model/cwd lookup (§8.5). Both are cleared via the
/// watcher's `onEvict` hook when a file is deleted/renamed. Codex has no subagent concept, so the
/// subagent-count delta never fires; surface-bucket change, burn-tier crossing, and quota-429
/// observation (working-assumption shape — see `CodexJSONLParser.detectQuota429`) all do.
///
/// `actor` because it owns the delta state, the per-file caches, and the stream continuations
/// touched from the watcher's callbacks.
public actor CodexLocalAdapter: LocalAdapter {

    /// Default JSONL roots (Baseline §5.3). Overridable for tests.
    ///
    /// **Two roots, not `~/.codex` itself (STEP_117 / REV-71 §3.1).** Watching the whole state
    /// folder cost one file handle per directory in it, including trees that can never hold a
    /// session log: on 2026-08-17 that was 2,551 directories, 2,056 of them a `node_modules` tree
    /// a Codex session had scaffolded inside `~/.codex/visualizations` that morning. It exhausted
    /// the process's ≈2,560-handle table, and every subsequent failure to open *anything* — both
    /// credential reads, the `which codex` lookup, Claude's own watcher — was then reported to the
    /// user as "this tool is not set up". Walking only the two trees that hold rollout files takes
    /// the count to ~51.
    ///
    /// **`archived_sessions` is load-bearing and nearly got dropped.** It holds three rollout
    /// files on the dogfood machine, one of which (`rollout-2026-06-03T18-04-22-…`) has 6 stored
    /// usage rows. Narrowing to `sessions/` alone would have silently amputated a real source.
    public static func defaultRoots() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appendingPathComponent(".codex/sessions", isDirectory: true),
            home.appendingPathComponent(".codex/archived_sessions", isDirectory: true),
        ]
    }

    private let parser: CodexJSONLParser
    private let metadataReader: CodexSQLiteMetadataReader
    private let watcher: JSONLDirectoryWatcher
    /// The watched roots, kept for the STEP_95 backfill sweep (the watcher holds its copy
    /// privately). Immutable and Sendable, so the nonisolated sweep can read them.
    private let jsonlRoots: [URL]

    /// Per-file resolved origination, captured once from line 1 (see type doc). `forkMarkerAt`
    /// is the `session_meta` line's own timestamp when it carries a fork marker (STEP_103) —
    /// the anchor for the parser's inherited-history drop window — and `nil` otherwise.
    private var fileOriginators:
        [String: (originator: String, surfaceBucket: String, forkMarkerAt: Date?,
                  account: AccountKey?)] = [:]
    /// The owners of the files written since the last flush (decision record 0006); nil stands
    /// for a file with no tag. One write is reported per owner.
    private var pendingWriteOwners: [AccountKey?] = []
    /// Per-file `state_5.sqlite` lookup (task Step 12, §8.5). Refreshed on every flush — `threads.model`
    /// changes when the user switches model mid-session, so this holds the *last resolved* value only
    /// as a fallback for a transient miss (the row can be briefly absent/locked while Codex writes),
    /// not as a permanent cache.
    private var fileMetadata: [String: CodexSQLiteMetadataReader.ThreadMetadata] = [:]

    /// Last `turn_context` model seen per file (STEP_93). Codex writes the per-turn model on
    /// `turn_context` lines; a debounced flush (or 1 MiB backfill chunk) may contain token events
    /// whose `turn_context` arrived in an earlier read of the same file, so the parser's
    /// last-seen model is carried here across reads. Cleared on evict with the other caches.
    private var fileTurnContextModel: [String: String] = [:]

    /// Highest cumulative `total_token_usage.total_tokens` seen per file — the STEP_94
    /// re-emission guard's carry across debounced flushes. The live watcher only ever reads
    /// forward from its stored offset, so this value never regresses for a live path.
    private var fileCumulativeTotal: [String: Int] = [:]

    /// The backfill's own cumulative carry, deliberately **separate** from the live one: a
    /// backfill re-reads files from byte 0, and judging those bytes against a live carry
    /// already at end-of-file would drop every event as "not advanced". Reset at each file's
    /// first chunk (`isFirstChunk`) so consecutive sweeps over the same file start clean.
    private var backfillCumulativeTotal: [String: Int] = [:]

    // Delta tracking (cumulative for the adapter's lifetime).
    private var seenSurfaceBuckets: Set<String> = []
    private var burnTier = BurnTierTracker()
    /// Quota-429 observations collected during `parse` (per path), drained by the flush's delta.
    private var pendingQuota429s: [Quota429Observation] = []

    // Streams.
    public nonisolated let tokenEvents: AsyncStream<[TokenEvent]>
    private let tokenContinuation: AsyncStream<[TokenEvent]>.Continuation
    public nonisolated let deltaSignals: AsyncStream<LocalDeltaSignal>
    private let deltaContinuation: AsyncStream<LocalDeltaSignal>.Continuation
    public nonisolated let localWrites: AsyncStream<LocalWrite>
    private let writeContinuation: AsyncStream<LocalWrite>.Continuation

    public init(
        roots: [URL]? = nil,
        metadataReader: CodexSQLiteMetadataReader = CodexSQLiteMetadataReader(),
        debounceInterval: DispatchTimeInterval = .seconds(5),
        diagnostics: DiagnosticsSink? = nil
    ) {
        self.metadataReader = metadataReader
        // Nil sink ⇒ the parser behaves exactly as it did before STEP_72 (every existing test).
        self.parser = CodexJSONLParser(
            onAnomaly: diagnostics.map { sink in { sink.recordAnomaly($0) } })
        let resolvedRoots = roots ?? Self.defaultRoots()
        self.jsonlRoots = resolvedRoots
        self.watcher = JSONLDirectoryWatcher(
            roots: resolvedRoots,
            component: .codexLocalAdapter,
            debounceInterval: debounceInterval)
        (tokenEvents, tokenContinuation) = AsyncStream.makeStream(of: [TokenEvent].self)
        (deltaSignals, deltaContinuation) = AsyncStream.makeStream(of: LocalDeltaSignal.self)
        (localWrites, writeContinuation) = AsyncStream.makeStream(of: LocalWrite.self)
    }

    // MARK: - LocalAdapter

    public func startWatching() async {
        await watcher.start(
            onNewFile: { [weak self] path in await self?.captureOriginator(path) },
            onEvict: { [weak self] path in await self?.dropCaches(path) },
            parse: { [weak self] data, path in await self?.parseEvents(data, path: path) ?? [] },
            onFlush: { [weak self] batch in await self?.emit(batch) }
        )
    }

    public func stopWatching() async {
        await watcher.stop()
    }

    /// Forces a synchronous flush. Public for tests.
    public func flush() async {
        await watcher.flushNow()
    }

    // MARK: - Launch backfill (STEP_95)

    /// One-shot sweep over the bytes the watcher's end-of-file seed skips — see the Claude twin
    /// and `JSONLBackfillReader` for the full contract (token events only; no 429 replay, no
    /// delta emission; `write` persists and reports inserts).
    public nonisolated func backfillEvents(
        since cutoff: Date,
        write: @escaping @Sendable ([TokenEvent]) async -> JSONLBackfillReader.WriteCounts?
    ) async -> JSONLBackfillReader.Summary {
        let reader = JSONLBackfillReader(roots: jsonlRoots)
        return await reader.run(
            cutoff: cutoff,
            parse: { [weak self] data, path, isFirstChunk in
                await self?.backfillParse(data, path: path, isFirstChunk: isFirstChunk) ?? []
            },
            write: write
        )
    }

    // MARK: - Session owners (decision record 0006)

    /// What one pass over the session files found.
    public struct SessionOwnerSummary: Sendable {
        /// Session files found under the roots.
        public var filesScanned = 0
        /// Files that still exist and could not be opened, looked for again under both roots.
        public var filesUnreadable = 0
        /// Files that were opened and have no complete first line: nothing to read, skipped.
        public var filesWithoutFirstLine = 0
        /// Files that were listed and then were under neither root: their sessions stay
        /// unassigned.
        public var filesGone = 0
        /// Readable files whose first line names an account.
        public var filesTagged = 0
        /// False when any `write` call failed.
        public var allWritten = true
        /// True when a root that exists could not be listed in full. A root that does not exist
        /// holds nothing and is fine.
        public var listingFailed = false
        public init() {}

        /// Every file was read or is gone, every root was listed and every owner was stored:
        /// only then is the pass done. Otherwise it runs again at the next launch.
        public var complete: Bool { allWritten && !listingFailed && filesUnreadable == 0 }
    }

    /// The account of every session file under the roots, for the one-time pass that gives past
    /// sessions their owner. Every file is visited, whatever its modification time and whatever
    /// the backfill watermark says, and only its first line (`session_meta`) is read. Owners are
    /// handed to `write` in batches of up to `batchSize`, keyed by session id
    /// (`sessionId(forFilePath:)`); `write` returns false when it could not store a batch. A file
    /// with no tag yields nothing: its session stays unassigned. Touches no adapter state, so it
    /// can run beside the live watcher, and it can be stopped and run again.
    ///
    /// A file that cannot be opened may have moved between the listing and the read (a rollout
    /// archived meanwhile): the roots are listed again and the same file name is read wherever it
    /// now is. See `SessionOwnerSummary.complete` for when the pass counts as done.
    public nonisolated func sessionOwners(
        batchSize: Int = 500,
        write: @Sendable ([String: AccountKey]) async -> Bool
    ) async -> SessionOwnerSummary {
        await sessionOwners(batchSize: batchSize, beforeRead: nil, write: write)
    }

    /// `beforeRead`, for tests only, runs before each file's first listed read.
    nonisolated func sessionOwners(
        batchSize: Int = 500,
        beforeRead: (@Sendable (String) -> Void)?,
        write: @Sendable ([String: AccountKey]) async -> Bool
    ) async -> SessionOwnerSummary {
        let parser = CodexJSONLParser()
        var summary = SessionOwnerSummary()
        var pending: [String: AccountKey] = [:]
        var notOpened: [String] = []
        func take(_ line: Data, path: String) async {
            guard let account = parser.parseSessionMeta(line)?.account else { return }
            summary.filesTagged += 1
            pending[Self.sessionId(forFilePath: path)] = account
            if pending.count >= batchSize {
                if !(await write(pending)) { summary.allWritten = false }
                pending.removeAll()
            }
        }
        let listing = Self.sessionFiles(under: jsonlRoots)
        summary.listingFailed = listing.failed
        for path in listing.paths {
            summary.filesScanned += 1
            beforeRead?(path)
            switch CodexJSONLParser.readFirstLine(ofFileAtPath: path) {
            case .line(let line): await take(line, path: path)
            case .noLine: summary.filesWithoutFirstLine += 1
            case .notOpened: notOpened.append(path)
            case .readFailed: summary.filesUnreadable += 1
            }
        }
        if !notOpened.isEmpty {
            // Where each of those file names is now, under either root.
            let again = Self.sessionFiles(under: jsonlRoots)
            if again.failed { summary.listingFailed = true }
            let byName = Dictionary(grouping: again.paths) { ($0 as NSString).lastPathComponent }
            for path in notOpened {
                let candidates = byName[(path as NSString).lastPathComponent] ?? []
                var outcome: CodexJSONLParser.FirstLine = .notOpened
                var readFrom = path
                for candidate in candidates {
                    outcome = CodexJSONLParser.readFirstLine(ofFileAtPath: candidate)
                    readFrom = candidate
                    if outcome != .notOpened { break }
                }
                switch outcome {
                case .line(let line): await take(line, path: readFrom)
                case .noLine: summary.filesWithoutFirstLine += 1
                case .readFailed: summary.filesUnreadable += 1
                case .notOpened:
                    let stillThere = candidates.contains {
                        FileManager.default.fileExists(atPath: $0)
                    }
                    if stillThere { summary.filesUnreadable += 1 } else { summary.filesGone += 1 }
                }
            }
        }
        if !pending.isEmpty, !(await write(pending)) { summary.allWritten = false }
        return summary
    }

    /// Every `.jsonl` path under the roots, whatever its modification time. A root that does not
    /// exist contributes nothing. Any other answer that leaves the root unlisted — it cannot be
    /// looked up (a parent that cannot be entered), it is not a folder, or it cannot be listed in
    /// full — sets `failed`.
    private static func sessionFiles(under roots: [URL]) -> (paths: [String], failed: Bool) {
        final class Failure: @unchecked Sendable { var seen = false }
        let failure = Failure()
        var paths: [String] = []
        for root in roots {
            var info = stat()
            guard stat(root.path, &info) == 0 else {
                // Only "no such file" (or a path component that is not a folder) means absent.
                if errno != ENOENT && errno != ENOTDIR { failure.seen = true }
                continue
            }
            guard (info.st_mode & S_IFMT) == S_IFDIR,
                  let enumerator = FileManager.default.enumerator(
                    at: root, includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles],
                    errorHandler: { _, _ in failure.seen = true; return true })
            else {
                failure.seen = true
                continue
            }
            for case let url as URL in enumerator where url.pathExtension == "jsonl" {
                paths.append(url.path)
            }
        }
        return (paths, failure.seen)
    }

    /// Session ids (rollout-file basenames) of every file whose `session_meta` carries a fork
    /// marker with a usable timestamp (STEP_103). Read by the one-shot forked-history cleanup
    /// **after** a `backfillEvents` run has visited every file (each visit runs
    /// `captureOriginator`, populating the cache): the sweep must be seeded with these ids
    /// rather than deriving them from parsed events, because a 100%-phantom fork yields *zero*
    /// events under the drop rule — an event-driven collection would never even name it, and
    /// its stored rows would survive.
    public func forkMarkedSessionIds() -> [String] {
        fileOriginators.compactMap { path, resolved in
            resolved.forkMarkerAt != nil ? Self.sessionId(forFilePath: path) : nil
        }
    }

    /// Token events only — no 429 detection, no delta bookkeeping. `captureOriginator` runs
    /// per file (idempotent, cached) because a backfilled file can predate the live watcher's
    /// discovery pass; metadata resolution degrades to a null model exactly as live parsing does
    /// when `state_5.sqlite` no longer holds the thread row.
    private func backfillParse(_ data: Data, path: String, isFirstChunk: Bool) -> [TokenEvent] {
        captureOriginator(path)
        if isFirstChunk { backfillCumulativeTotal[path] = nil }
        let resolved = fileOriginators[path]
        let metadata = resolveMetadata(filePath: path)
        let batch = parser.parseTokenEvents(
            data,
            sessionId: Self.sessionId(forFilePath: path),
            surfaceBucket: resolved?.surfaceBucket ?? CodexJSONLParser.surfaceUnknown,
            originator: Self.known(resolved?.originator),
            sessionModel: metadata?.model,
            carriedModel: fileTurnContextModel[path],
            carriedCumulativeTotal: backfillCumulativeTotal[path],
            forkMarkerAt: resolved?.forkMarkerAt,
            project: metadata?.cwd,
            sourceFile: (path as NSString).lastPathComponent
        )
        if let model = batch.lastTurnContextModel { fileTurnContextModel[path] = model }
        backfillCumulativeTotal[path] = batch.lastCumulativeTotal
        return Self.stamped(batch.events, account: resolved?.account)
    }

    // MARK: - Parsing + emission (Codex-specific)

    private func parseEvents(_ data: Data, path: String) -> [TokenEvent] {
        let sessionId = Self.sessionId(forFilePath: path)
        // A file first seen empty, or with half a header, had nothing to read then. Its header
        // is read again now that a complete line has arrived, so the session is not left
        // without its surface and its owner for good.
        if fileOriginators[path] == nil { captureOriginator(path) }
        // Bytes that begin with a session header come from the start of the file: a new file,
        // or one that was cut back and written again, which may now be another account's
        // session under the same path. The header in hand replaces whatever was remembered.
        if let first = data.firstIndex(of: 0x0A).map({ Data(data[data.startIndex..<$0]) }),
           let header = parser.parseSessionMeta(first) {
            fileOriginators[path] = header
        }
        let resolved = fileOriginators[path]
        if !pendingWriteOwners.contains(where: { $0 == resolved?.account }) {
            pendingWriteOwners.append(resolved?.account)
        }
        pendingQuota429s.append(contentsOf: parser.detectQuota429(
            data, sourceFile: (path as NSString).lastPathComponent, account: resolved?.account))
        let metadata = resolveMetadata(filePath: path)
        let batch = parser.parseTokenEvents(
            data,
            sessionId: sessionId,
            surfaceBucket: resolved?.surfaceBucket ?? CodexJSONLParser.surfaceUnknown,
            originator: Self.known(resolved?.originator),
            sessionModel: metadata?.model,
            carriedModel: fileTurnContextModel[path],
            carriedCumulativeTotal: fileCumulativeTotal[path],
            forkMarkerAt: resolved?.forkMarkerAt,
            project: metadata?.cwd,
            sourceFile: (path as NSString).lastPathComponent
        )
        if let model = batch.lastTurnContextModel { fileTurnContextModel[path] = model }
        fileCumulativeTotal[path] = batch.lastCumulativeTotal
        return Self.stamped(batch.events, account: resolved?.account)
    }

    /// The events with their session's owner on them.
    private static func stamped(_ events: [TokenEvent], account: AccountKey?) -> [TokenEvent] {
        guard let account else { return events }
        return events.map { var event = $0; event.accountKey = account; return event }
    }

    private func emit(_ batch: [TokenEvent]) {
        // The watcher calls this only when a watched file gained completed lines (`sawData`), so
        // reaching here *is* the local-write fact — token-bearing or not (STEP_170). Liveness
        // only: no tokens, no tripwire, no turn-boundary hook.
        // One write per owner of the files that grew; the reader decides whose liveness it is.
        let at = Date()
        let owners = pendingWriteOwners.isEmpty ? [nil] : pendingWriteOwners
        pendingWriteOwners.removeAll()
        for owner in owners { writeContinuation.yield(LocalWrite(at: at, accountKey: owner)) }
        if !batch.isEmpty { tokenContinuation.yield(batch) }
        emitDelta(for: batch)
    }

    // MARK: - Origination capture (line 1 only, §8.4)

    /// Reads a file's first line directly (independent of append-offset tracking) and caches its
    /// resolved origination. A malformed/missing first line leaves the file uncached — later events
    /// from it fall back to the `Unknown` bucket rather than being dropped. Invoked once per file via
    /// the watcher's `onNewFile` hook.
    /// A header that named an owner and no originator is kept with an empty one; an event's
    /// originator is then unknown, as before.
    private static func known(_ originator: String?) -> String? {
        guard let originator, !originator.isEmpty else { return nil }
        return originator
    }

    private func captureOriginator(_ path: String) {
        guard fileOriginators[path] == nil else { return }
        guard let firstLine = CodexJSONLParser.firstLine(ofFileAtPath: path),
              let resolved = parser.parseSessionMeta(firstLine) else { return }
        fileOriginators[path] = resolved
    }

    /// Clears per-path caches for a deleted/renamed file (watcher `onEvict` hook) so a path that is
    /// later recreated re-resolves its origination and metadata instead of reusing stale values.
    private func dropCaches(_ path: String) {
        fileOriginators[path] = nil
        fileMetadata[path] = nil
        fileTurnContextModel[path] = nil
        fileCumulativeTotal[path] = nil
        backfillCumulativeTotal[path] = nil
    }

    // MARK: - SQLite metadata resolution (`state_5.sqlite`, §8.5, task Step 12)

    /// Looks up `model`/`cwd` for `filePath` from `state_5.sqlite` via `rollout_path` (§8.5 — the
    /// JSONL file basename used as `sessionId` doesn't match `threads.id`, a bare ULID; see
    /// `CodexSQLiteMetadataReader.threadMetadata(rolloutPath:)`). Re-queried on every flush rather
    /// than cached-once: `threads.model` is updated by Codex when the user switches model mid-session,
    /// and a permanently-cached first value leaves the session pinned to the stale model (gpt-5.4
    /// shown after a switch to gpt-5.5, observed on real data). The last resolved value is kept only
    /// as a fallback for a transient miss — the `threads` row may not exist yet, or be momentarily
    /// locked while Codex writes.
    ///
    /// **`state_5.sqlite` is no longer under a watched root** *(corrected STEP_117 — this comment
    /// used to argue that watching it was unnecessary because writes to it triggered the directory
    /// watcher's flush).* It sits at `~/.codex/state_5.sqlite`, outside both narrowed roots. Nothing
    /// is lost: the lookup is re-run on every flush, and flushes are driven by writes to the rollout
    /// files themselves plus the REV-20 45-second rescan.
    private func resolveMetadata(filePath: String) -> CodexSQLiteMetadataReader.ThreadMetadata? {
        if let metadata = metadataReader.threadMetadata(rolloutPath: filePath) {
            fileMetadata[filePath] = metadata
            return metadata
        }
        return fileMetadata[filePath]
    }

    // MARK: - Delta detection (Baseline §13.1 — no subagent concept on Codex; the rest fire)

    private func emitDelta(for batch: [TokenEvent]) {
        let beforeSurfaces = seenSurfaceBuckets.count
        for event in batch {
            seenSurfaceBuckets.insert(event.surfaceBucket)
        }
        let burnCrossed = burnTier.record(
            tokens: batch.reduce(0) { $0 + $1.inputTokens + $1.outputTokens })
        let quota429s = pendingQuota429s
        pendingQuota429s.removeAll()
        let signal = LocalDeltaSignal(
            tool: .codex,
            subagentCountChanged: false,
            surfaceBucketChanged: seenSurfaceBuckets.count != beforeSurfaces,
            burnTierCrossed: burnCrossed,
            quota429Observations: quota429s
        )
        guard signal.isMeaningful else { return }
        deltaContinuation.yield(signal)
    }

    // MARK: - Session identity

    /// Session identity: file basename without extension (§17.1: "file basename for Codex" — not
    /// `session_meta.payload.id`, which is the `state_5.sqlite.threads.id` FK target for Step 12's
    /// SQLite join, out of scope here).
    static func sessionId(forFilePath path: String) -> String {
        (path as NSString).lastPathComponent.replacingOccurrences(of: ".jsonl", with: "")
    }

    deinit {
        tokenContinuation.finish()
        deltaContinuation.finish()
        writeContinuation.finish()
    }
}
