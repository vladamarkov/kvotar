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
    /// The sessions written since the last flush, each with its file's owner, so the reader can
    /// take the owner the store keeps for the session.
    private var pendingWrites: [(session: String, owner: AccountKey?)] = []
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
    /// The backfill's own `turn_context` model carry, reset at each file's first chunk like the
    /// cumulative carry, so a re-read from byte 0 does not start with the model a previous read
    /// ended on.
    private var backfillTurnContextModel: [String: String] = [:]
    /// The most bytes the backfill keeps waiting for a newline (`JSONLBackfillReader`).
    private let backfillLineLimit: Int
    /// The one read call of the backfill and the owner pass; tests replace it to make a read
    /// fail the way an I/O error or the decoder running out of memory does.
    private let fileRead: @Sendable (FileHandle, Int) throws -> Data?

    // Delta tracking (cumulative for the adapter's lifetime).
    private var seenSurfaceBuckets: Set<String> = []
    private var burnTier = BurnTierTracker()
    /// Quota-429 observations collected during `parse` (per path), drained by the flush's delta.
    private var pendingQuota429s: [Quota429Observation] = []
    /// The time the flush's signal is judged at; tests move it.
    private var clock: @Sendable () -> Date = { Date() }

    /// The repository of a live request in a linked worktree under `/private/tmp`, one pointer
    /// read per (session, folder) per run (docs/spec/local-usage.md, "Worktrees"). Asked only by
    /// the live path, never by the backfill. Keyed by session, not by file, so a rollout that
    /// moves or is dropped from the per-file caches does not earn a second read.
    private var worktreeRoots: WorktreeRootCache
    /// The thread id each file's header names, for the pointer's thread check.
    private var fileHeaderThreadIds: [String: String] = [:]
    /// The thread id last seen in each session's header. A different one means the rollout
    /// started again as another thread, and the session's kept pointer answers are forgotten; an
    /// archived copy of the same thread keeps them.
    private var sessionThreadIds: [String: String] = [:]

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
        diagnostics: DiagnosticsSink? = nil,
        worktreeRoots: WorktreeRootCache = WorktreeRootCache(),
        backfillLineLimit: Int = JSONLBackfillReader.codexLineLimit,
        fileRead: @escaping @Sendable (FileHandle, Int) throws -> Data? = {
            try $0.read(upToCount: $1)
        }
    ) {
        self.metadataReader = metadataReader
        self.backfillLineLimit = backfillLineLimit
        self.fileRead = fileRead
        self.worktreeRoots = worktreeRoots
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

    /// For tests: the time the delta signal is judged at, history and burn tier alike.
    func useClock(_ clock: @escaping @Sendable () -> Date) {
        self.clock = clock
    }

    /// Forces a synchronous flush. Public for tests.
    public func flush() async {
        await watcher.flushNow()
    }

    // MARK: - Launch backfill (STEP_95)

    /// One-shot sweep over the bytes the watcher's end-of-file seed skips — see the Claude twin
    /// and `JSONLBackfillReader` for the full contract (token events only; no 429 replay, no
    /// delta emission; `write` persists and reports inserts).
    ///
    /// Compressed sessions (`.jsonl.zst`) are read too, decoded in memory: a session is swept
    /// when its `.jsonl` changed after `cutoff` or its `.jsonl.zst` after `compressedSince`
    /// (nil: `cutoff`), and read once, from the plain file when there is one. Each file's header
    /// comes from its own first line in the same read, and the summary lists every file's read
    /// (`JSONLBackfillReader.FileRead`) for the one-time repairs.
    public nonisolated func backfillEvents(
        since cutoff: Date,
        compressedSince: Date? = nil,
        write: @escaping @Sendable ([TokenEvent]) async -> JSONLBackfillReader.WriteCounts?
    ) async -> JSONLBackfillReader.Summary {
        let reader = JSONLBackfillReader(
            roots: jsonlRoots, includesCompressed: true,
            lineLimit: JSONLBackfillReader.lineLimit(for: .codex, cap: backfillLineLimit),
            checksSlicesAreText: true,
            header: { line in CodexJSONLParser().sessionHeader(line) }, read: fileRead)
        return await reader.run(
            cutoff: cutoff,
            compressedCutoff: compressedSince,
            parse: { [weak self] chunk in await self?.backfillParse(chunk) ?? [] },
            write: write
        )
    }

    // MARK: - Past limit readings (docs/spec/stops-and-plan-check.md, "Past limit readings")

    /// What one sweep for past limit readings found.
    public struct PastLimitSweep: Sendable {
        /// Every reading, with the session it came from and the owner its file's first line
        /// names. Readings of a file whose read failed are left out.
        public var candidates: [SQLiteStore.PastLimitImport.Candidate]
        /// The reader's summary: which files were read, skipped, gone, damaged or unreadable.
        public var summary: JSONLBackfillReader.Summary
        public var counts: CodexPastLimits.Counts
    }

    /// One sweep over every session file, plain or compressed, changed after `lower`, for the limit
    /// readings on its token lines. A session `skip` names is not read. Each file's first line is
    /// the one this same read took; a file with none still counts. Nothing is written: the readings
    /// are collected in memory, for the import's one write.
    public nonisolated func pastLimitReadings(
        after lower: Date,
        skip: @escaping @Sendable (_ sessionId: String) -> Bool
    ) async -> PastLimitSweep {
        let reader = JSONLBackfillReader(
            roots: jsonlRoots, includesCompressed: true,
            lineLimit: JSONLBackfillReader.lineLimit(for: .codex, cap: backfillLineLimit),
            read: fileRead)
        let collector = PastLimitCollector()
        let summary = await reader.run(
            cutoff: lower, compressedCutoff: lower,
            skip: { path in skip(Self.sessionId(forFilePath: path)) },
            parse: { chunk in await collector.parse(chunk) },
            write: { batch in await collector.keep(batch) })
        let failed = Set(summary.files.filter { $0.end == .failed }.map(\.path))
        return PastLimitSweep(candidates: await collector.candidates(leavingOut: failed),
                              summary: summary, counts: await collector.counts)
    }

    /// Gathers a sweep's readings by file.
    private actor PastLimitCollector {
        typealias Candidate = SQLiteStore.PastLimitImport.Candidate
        private(set) var counts = CodexPastLimits.Counts()
        private var byPath: [String: [Candidate]] = [:]
        private var headers: [String: CodexPastLimits.Header?] = [:]

        func parse(_ chunk: JSONLBackfillReader.Chunk) -> [(path: String, candidate: Candidate)] {
            let header: CodexPastLimits.Header?
            if chunk.isFirstChunk || headers[chunk.path] == nil {
                header = chunk.firstLine.flatMap(CodexPastLimits.header)
                headers[chunk.path] = .some(header)
                if chunk.isFirstChunk, header?.skipsFile == true { counts.forksWithoutTime += 1 }
            } else {
                header = headers[chunk.path] ?? nil
            }
            var chunkCounts = CodexPastLimits.Counts()
            let readings = CodexPastLimits.readings(in: chunk.data, header: header,
                                                    counts: &chunkCounts)
            counts.add(chunkCounts)
            let session = CodexLocalAdapter.sessionId(forFilePath: chunk.path)
            return readings.map {
                (chunk.path, Candidate(sessionId: session, headerAccount: header?.account,
                                       reading: $0))
            }
        }

        func keep(_ batch: [(path: String, candidate: Candidate)])
            -> JSONLBackfillReader.WriteCounts {
            for item in batch { byPath[item.path, default: []].append(item.candidate) }
            return JSONLBackfillReader.WriteCounts(inserted: batch.count, insertedTokens: 0)
        }

        func candidates(leavingOut paths: Set<String>) -> [Candidate] {
            byPath.filter { !paths.contains($0.key) }.flatMap(\.value)
        }
    }

    // MARK: - Session owners (decision record 0006)

    /// The account of every session file under the roots, for the one-time pass that gives past
    /// sessions their owner (`SessionOwnerPass`, shared with Claude). Only each file's first line
    /// (`session_meta`) is read; owners are keyed by session id (`sessionId(forFilePath:)`). A file
    /// with no tag yields nothing: its session stays unassigned. Compressed sessions are read
    /// too; one whose bytes are damaged before its first line ends has no header, like a plain
    /// file whose first line carries no tag.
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
        let fileRead = fileRead
        return await SessionOwnerPass.run(
            roots: jsonlRoots, batchSize: batchSize, refindsByName: true, compressed: true,
            beforeRead: beforeRead,
            read: { path in
                switch CodexJSONLParser.readLocalFirstLine(ofSessionAt: path, roots: jsonlRoots,
                                                           read: fileRead) {
                case .line(let line):
                    guard let account = parser.parseSessionMeta(line)?.account else {
                        return .owners([:])
                    }
                    return .owners([Self.sessionId(forFilePath: path): account])
                case .noLine: return .nothing
                case .malformed: return .owners([:])
                case .gone: return .notOpened
                case .failed: return .readFailed
                }
            },
            write: write)
    }

    /// Token events only — no 429 detection, no delta bookkeeping. The header (owner, surface,
    /// fork marker) is the one the reader took from this same read's first line, never a second
    /// open of the path, which may by now be another file or none. Metadata resolution degrades
    /// to a null model exactly as live parsing does when `state_5.sqlite` no longer holds the
    /// thread row. A compressed file is the same session as its plain file: same id, same
    /// source name, so the same dedup keys.
    private func backfillParse(_ chunk: JSONLBackfillReader.Chunk) -> [TokenEvent] {
        let path = chunk.path
        if chunk.isFirstChunk {
            backfillCumulativeTotal[path] = nil
            backfillTurnContextModel[path] = nil
        }
        let header = chunk.header
        let metadata = resolveMetadata(filePath: path)
        let batch = parser.parseTokenEvents(
            chunk.data,
            sessionId: Self.sessionId(forFilePath: path),
            surfaceBucket: header?.surfaceBucket ?? CodexJSONLParser.surfaceUnknown,
            originator: Self.known(header?.originator),
            sessionModel: metadata?.model,
            carriedModel: backfillTurnContextModel[path],
            carriedCumulativeTotal: backfillCumulativeTotal[path],
            forkMarkerAt: header?.forkMarkerAt,
            project: metadata?.cwd,
            sourceFile: (SessionFile.plainPath(path) as NSString).lastPathComponent
        )
        if let model = batch.lastTurnContextModel {
            backfillTurnContextModel[path] = model
            // The live watcher reads plain files only; it continues from the model the file
            // ended on.
            if !SessionFile.isCompressedName(path) { fileTurnContextModel[path] = model }
        }
        backfillCumulativeTotal[path] = batch.lastCumulativeTotal
        return Self.stamped(batch.events, account: header?.account)
    }

    // MARK: - Parsing + emission (Codex-specific)

    /// Internal, not private, so the worktree tests can drive the live path without a watcher.
    func parseEvents(_ data: Data, path: String) -> [TokenEvent] {
        let sessionId = Self.sessionId(forFilePath: path)
        // A file first seen empty, or with half a header, had nothing to read then. Its header
        // is read again now that a complete line has arrived, so the session is not left
        // without its surface and its owner for good.
        if fileOriginators[path] == nil { captureOriginator(path) }
        // Bytes that begin with a session header come from the start of the file: a new file,
        // or one that was cut back and written again, which may now be another account's
        // session under the same path. The header in hand replaces whatever was remembered.
        if let first = data.firstIndex(of: 0x0A).map({ Data(data[data.startIndex..<$0]) }) {
            // Which thread the file now is, whatever else the header names.
            if let identity = parser.sessionMetaIdentity(first) {
                noteHeaderThread(identity.threadId, path: path, session: sessionId)
            }
            if let header = parser.parseSessionMeta(first) {
                fileOriginators[path] = header
            }
        }
        let resolved = fileOriginators[path]
        if !pendingWrites.contains(where: { $0.session == sessionId }) {
            pendingWrites.append((sessionId, resolved?.account))
        }
        pendingQuota429s.append(contentsOf: parser.detectQuota429(
            data, sourceFile: (path as NSString).lastPathComponent, account: resolved?.account,
            sessionId: sessionId))
        let lookup = metadataReader.threadMetadata(rolloutPath: path)
        if let lookup { fileMetadata[path] = lookup }
        let metadata = lookup ?? fileMetadata[path]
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
        let events = withWorktreeRoots(batch, session: sessionId, path: path,
                                       folder: lookup?.cwd)
        return Self.stamped(events, account: resolved?.account)
    }

    /// The batch's events, each live request given its repository when the thread's folder is a
    /// linked worktree. The folder is this flush's own thread-row answer, never the remembered
    /// fallback. Before any root is used, kept or newly read, the flush must also find exactly one
    /// row at this rollout path whose id is the thread the file's header names and whose folder
    /// is this one, both stored as clean text. Checked at most once per flush, and only when a
    /// live request in an accepted folder asks.
    private func withWorktreeRoots(_ batch: CodexJSONLParser.ParsedTokenBatch, session: String,
                                   path: String, folder: String?) -> [TokenEvent] {
        guard let folder else { return batch.events }
        let now = Date()
        var threadMatches: Bool?
        return batch.events.enumerated().map { index, event in
            guard event.project == folder else { return event }
            let sourceTime = index < batch.sourceTimes.count ? batch.sourceTimes[index] : nil
            var event = event
            event.projectRoot = worktreeRoots.root(
                session: session, folder: folder, requestAt: sourceTime, now: now,
                mayUse: {
                    if let threadMatches { return threadMatches }
                    let matches = pointerThreadMatches(path: path, folder: folder)
                    threadMatches = matches
                    return matches
                })
            return event
        }
    }

    private func pointerThreadMatches(path: String, folder: String) -> Bool {
        guard let header = fileHeaderThreadIds[path],
              let candidate = metadataReader.pointerCandidate(rolloutPath: path) else { return false }
        return candidate.threadId == header && candidate.cwd == folder
    }

    /// Records the thread a file's header names, forgetting the session's kept pointer answers
    /// when the session's rollout now names another thread.
    private func noteHeaderThread(_ threadId: String?, path: String, session: String) {
        fileHeaderThreadIds[path] = threadId
        guard let threadId else { return }
        if let known = sessionThreadIds[session], known != threadId {
            worktreeRoots.forget(session: session)
        }
        sessionThreadIds[session] = threadId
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
        // One write per session that grew; the reader decides whose liveness it is.
        let at = Date()
        let writes = pendingWrites
        pendingWrites.removeAll()
        if writes.isEmpty { writeContinuation.yield(LocalWrite(at: at)) }
        for write in writes {
            writeContinuation.yield(LocalWrite(at: at, accountKey: write.owner,
                                               sessionId: write.session))
        }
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
        guard let firstLine = CodexJSONLParser.firstLine(ofFileAtPath: path, roots: jsonlRoots)
        else { return }
        if let identity = parser.sessionMetaIdentity(firstLine) {
            noteHeaderThread(identity.threadId, path: path,
                             session: Self.sessionId(forFilePath: path))
        }
        guard let resolved = parser.parseSessionMeta(firstLine) else { return }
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
        backfillTurnContextModel[path] = nil
        fileHeaderThreadIds[path] = nil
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
    ///
    /// A compressed file is looked up by its plain path first, the name Codex recorded while the
    /// session ran, then by the path as given.
    private func resolveMetadata(filePath: String) -> CodexSQLiteMetadataReader.ThreadMetadata? {
        let plain = SessionFile.plainPath(filePath)
        if let metadata = metadataReader.threadMetadata(rolloutPath: plain)
            ?? (plain == filePath ? nil : metadataReader.threadMetadata(rolloutPath: filePath)) {
            fileMetadata[filePath] = metadata
            return metadata
        }
        return fileMetadata[filePath]
    }

    // MARK: - Delta detection (Baseline §13.1 — no subagent concept on Codex; the rest fire)

    /// Only lines that are not history feed the signal (`LiveFlush`): a resumed or restored
    /// session read from its start delivers its old requests, and they raise nothing.
    private func emitDelta(for batch: [TokenEvent]) {
        let now = clock()
        let flush = LiveFlush(events: batch, observations: pendingQuota429s, now: now)
        pendingQuota429s.removeAll()
        let beforeSurfaces = seenSurfaceBuckets.count
        for event in flush.liveEvents {
            seenSurfaceBuckets.insert(event.surfaceBucket)
        }
        let burnCrossed = flush.burnTokens.map { burnTier.record(tokens: $0, at: now) } ?? false
        let signal = LocalDeltaSignal(
            tool: .codex,
            subagentCountChanged: false,
            surfaceBucketChanged: seenSurfaceBuckets.count != beforeSurfaces,
            burnTierCrossed: burnCrossed,
            quota429Observations: flush.liveObservations
        )
        guard signal.isMeaningful else { return }
        deltaContinuation.yield(signal)
    }

    // MARK: - Session identity

    /// Session identity: file basename without extension (§17.1: "file basename for Codex" — not
    /// `session_meta.payload.id`, which is the `state_5.sqlite.threads.id` FK target for Step 12's
    /// SQLite join, out of scope here).
    ///
    /// A compressed file (`x.jsonl.zst`) has the id of its plain file: one trailing `.zst` is
    /// removed and the rule above applied unchanged, so every id and dedup key already stored
    /// stays the same.
    public static func sessionId(forFilePath path: String) -> String {
        (SessionFile.plainPath(path) as NSString).lastPathComponent
            .replacingOccurrences(of: ".jsonl", with: "")
    }

    deinit {
        tokenContinuation.finish()
        deltaContinuation.finish()
        writeContinuation.finish()
    }
}
