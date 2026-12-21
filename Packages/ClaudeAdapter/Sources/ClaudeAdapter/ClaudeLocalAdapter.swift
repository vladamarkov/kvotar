import Foundation
import KvotarCore

/// Claude Code local JSONL adapter (Baseline §7.2, task Step 7).
///
/// Watches `~/.claude/projects/` for new/appended session logs, parses `type == "assistant"`
/// events via `ClaudeJSONLParser`, and emits normalized `TokenEvent`s on `tokenEvents`. It is a
/// pure reporter: it never writes to `SQLiteStore` (ARCHITECTURE.md §Adapter protocols) — a
/// future consumer persists the stream via `SQLiteStore.writeTokenEvents(_:)`.
///
/// A companion `deltaSignals` stream carries the "meaningful JSONL delta" trigger (Baseline §13.1):
/// subagent-count change, surface-bucket change, burn-tier crossing (`BurnTierTracker`), and
/// quota-429 observation (working-assumption shape — see `ClaudeJSONLParser.detectQuota429`).
///
/// The shared filesystem plumbing (recursive directory watching, per-file `DispatchSource`s, offset
/// tracking, partial-line carry, fd bound, debounce) lives in `JSONLDirectoryWatcher` (STEP_24);
/// this adapter injects only its Claude-specific parsing and delta rule. `actor` because it owns the
/// delta state and stream continuations touched from the watcher's callbacks.
public actor ClaudeLocalAdapter: LocalAdapter {

    /// Default JSONL root (Baseline §5.3). Overridable for tests.
    public static func defaultRoot() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects", isDirectory: true)
    }

    private let parser: ClaudeJSONLParser
    private let watcher: JSONLDirectoryWatcher
    /// The watched root, kept for the STEP_95 backfill sweep (the watcher holds its copy
    /// privately). Immutable and Sendable, so the nonisolated sweep can read it.
    private let jsonlRoot: URL
    /// The cap handed to the backfill's line-limit rule (`JSONLBackfillReader.lineLimit`).
    private let backfillLineLimit: Int

    /// The owner of each session id seen so far (decision record 0006), from its `session-owner`
    /// lines; the first account named for a session is kept, a later line naming another changes
    /// nothing. Shared by the live path and the backfill: a session's lines can sit in several
    /// files (a subagent's file carries its parent's session id).
    private var sessionOwners: [String: AccountKey] = [:]
    /// Files whose owner lines were read in the whole file, once each: the live watcher starts
    /// reading a file at its end, past the owner lines already in it. A file whose read failed
    /// is not in it, so it is tried again at its next write. Cleared on evict.
    private var ownerScannedPaths: Set<String> = []
    /// The session ids each file was seen to hold: named by its lines or its owner lines, or, for
    /// a subagent's file, its parent session's folder. A line naming no session is taken as the
    /// file's when the file holds exactly one. Cleared on evict.
    private var fileSessions: [String: Set<String>] = [:]
    /// The sessions written since the last flush, with the owner known for each (nil: none
    /// known); a nil session stands for lines whose session is not known. One write is
    /// reported per session, so the reader can take the owner the store keeps for it.
    private var pendingWrites: [(session: String?, owner: AccountKey?)] = []

    // Delta tracking (cumulative for the adapter's lifetime).
    private var seenSurfaceBuckets: Set<String> = []
    private var seenSubagentBuckets: Set<String> = []
    private var burnTier = BurnTierTracker()
    /// Quota-429 observations collected during `parse` (per path), drained by the flush's delta.
    private var pendingQuota429s: [Quota429Observation] = []
    /// The time the flush's signal is judged at; tests move it.
    private var clock: @Sendable () -> Date = { Date() }
    /// The repository of a live request in a linked worktree under `/private/tmp`, one pointer
    /// read per (session, folder) per run (docs/spec/local-usage.md, "Worktrees"). Asked only by
    /// the live path, never by the backfill.
    private var worktreeRoots: WorktreeRootCache

    // Streams.
    public nonisolated let tokenEvents: AsyncStream<[TokenEvent]>
    private let tokenContinuation: AsyncStream<[TokenEvent]>.Continuation
    public nonisolated let deltaSignals: AsyncStream<LocalDeltaSignal>
    private let deltaContinuation: AsyncStream<LocalDeltaSignal>.Continuation
    public nonisolated let localWrites: AsyncStream<LocalWrite>
    private let writeContinuation: AsyncStream<LocalWrite>.Continuation

    /// `backfillLineLimit` is the cap the tool rule is given (`JSONLBackfillReader.lineLimit`),
    /// lowered only by tests; for Claude the rule applies no limit at any cap.
    public init(root: URL? = nil, debounceInterval: DispatchTimeInterval = .seconds(5),
                diagnostics: DiagnosticsSink? = nil,
                worktreeRoots: WorktreeRootCache = WorktreeRootCache(),
                backfillLineLimit: Int = JSONLBackfillReader.codexLineLimit) {
        self.backfillLineLimit = backfillLineLimit
        self.worktreeRoots = worktreeRoots
        // Nil sink ⇒ the parser behaves exactly as it did before STEP_72 (every existing test).
        self.parser = ClaudeJSONLParser(
            onAnomaly: diagnostics.map { sink in { sink.recordAnomaly($0) } })
        let resolvedRoot = root ?? Self.defaultRoot()
        self.jsonlRoot = resolvedRoot
        self.watcher = JSONLDirectoryWatcher(
            root: resolvedRoot,
            component: .claudeLocalAdapter,
            debounceInterval: debounceInterval)
        (tokenEvents, tokenContinuation) = AsyncStream.makeStream(of: [TokenEvent].self)
        (deltaSignals, deltaContinuation) = AsyncStream.makeStream(of: LocalDeltaSignal.self)
        (localWrites, writeContinuation) = AsyncStream.makeStream(of: LocalWrite.self)
    }

    // MARK: - LocalAdapter

    public func startWatching() async {
        await watcher.start(
            onNewFile: { _ in },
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

    /// One-shot sweep over the bytes the watcher's end-of-file seed skips: every file touched
    /// after `cutoff` is re-read from byte 0 and parsed for **token events only**. `write`
    /// persists a batch and reports what it actually inserted (`SQLiteStore.backfillTokenEvents`
    /// — the adapter stays a pure reporter and never writes the store itself).
    ///
    /// `nonisolated` so the sweep runs on the caller's `.utility` task, not this actor — only
    /// `backfillParse` hops on, one chunk at a time, so live flushes interleave freely.
    ///
    /// Deliberately absent (see `JSONLBackfillReader`): `detectQuota429` (a historic 429 would
    /// pair with *today's* utilization in `quota_limit_events` and pollute the §9.4 self-learning
    /// ceiling) and the `emit`/delta path (a historic burst must not fire the JSONL tripwire,
    /// cross burn tiers, or arm the STEP_77 alignment timer).
    public nonisolated func backfillEvents(
        since cutoff: Date,
        write: @escaping @Sendable ([TokenEvent]) async -> JSONLBackfillReader.WriteCounts?
    ) async -> JSONLBackfillReader.Summary {
        let reader = JSONLBackfillReader(
            roots: [jsonlRoot],
            lineLimit: JSONLBackfillReader.lineLimit(for: .claude, cap: backfillLineLimit))
        return await reader.run(
            cutoff: cutoff,
            // The first-chunk flag serves per-file carry state; Claude parsing has none.
            parse: { [weak self] data, path, _ in await self?.backfillParse(data, path: path) ?? [] },
            write: write
        )
    }

    /// Token events only — no 429 detection, no `pendingQuota429s`, no delta bookkeeping. The
    /// file is read from its start, in order, so its owner lines tag the token lines after them.
    /// A subagent's file holds no owner line, and its parent's file may be older than the sweep's
    /// cutoff and not read by it: the parent's owner lines are read first, so the subagent's
    /// session is stored with its owner.
    private func backfillParse(_ data: Data, path: String) -> [TokenEvent] {
        if let parent = Self.parentSessionFile(ofSubagentFile: path, root: jsonlRoot) {
            scanOwners(parent)
        }
        return parser.parse(data, sourceFile: (path as NSString).lastPathComponent,
                     owners: &sessionOwners).events
    }

    // MARK: - Session owners (decision record 0006)

    /// The account of every session named in a session file under the root, for the one-time
    /// pass that gives past sessions their owner (`SessionOwnerPass`, shared with Codex). The
    /// whole file is searched for `session-owner` lines, and only those lines are decoded. A
    /// file with no owner line yields nothing: its sessions stay unassigned. Touches no adapter
    /// state, so it can run beside the live watcher, and it can be stopped and run again.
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
        await SessionOwnerPass.run(
            roots: [jsonlRoot], batchSize: batchSize, beforeRead: beforeRead,
            read: { [jsonlRoot] in
                ClaudeJSONLParser.sessionOwners(inFileAtPath: $0, roots: [jsonlRoot])
            }, write: write)
    }

    /// Looks for owner lines in the whole file at `path`, once per file, so a session written
    /// before launch is known by its owner when the live watcher reads its new lines. A
    /// subagent's file holds no owner line: its parent session's file is searched too, with a
    /// state of its own. A file is recorded as read only when its read succeeded, so one that
    /// could not be read for a moment is tried again.
    private func scanOwners(_ path: String) {
        var paths = [path]
        if let parent = Self.parentSessionFile(ofSubagentFile: path, root: jsonlRoot) {
            paths.append(parent)
        }
        for candidate in paths where !ownerScannedPaths.contains(candidate) {
            guard case .owners(let found) = ClaudeJSONLParser.sessionOwners(
                inFileAtPath: candidate, roots: [jsonlRoot]) else { continue }
            ownerScannedPaths.insert(candidate)
            sessionOwners.merge(found) { first, _ in first }
            // The file's own sessions, whichever file asked: a parent scanned for its child is
            // not scanned again for its own lines.
            fileSessions[candidate, default: []].formUnion(found.keys)
        }
    }

    /// The parent session's file of a subagent file in the expected layout under `root`,
    /// `<root>/<project>/<session>/subagents/<name>.jsonl` → `<root>/<project>/<session>.jsonl`;
    /// nil for any other path. The layout is checked with links resolved, so a linked folder
    /// cannot lead outside the root; the parent is named with the same prefix as `path`, the way
    /// the watcher and the pass name it, so one file has one name. Reading it still goes through
    /// the session-file rule.
    static func parentSessionFile(ofSubagentFile path: String, root: URL) -> String? {
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        let folder = URL(fileURLWithPath: path).standardizedFileURL.deletingLastPathComponent()
            .resolvingSymlinksInPath().path
        guard folder.hasPrefix(rootPath + "/") else { return nil }
        let parts = folder.dropFirst(rootPath.count + 1).split(separator: "/").map(String.init)
        guard parts.count == 3, parts[2] == "subagents",
              !parts.contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        let sessionFolder = ((path as NSString).deletingLastPathComponent as NSString)
            .deletingLastPathComponent
        guard (sessionFolder as NSString).lastPathComponent == parts[1] else { return nil }
        return sessionFolder + ".jsonl"
    }

    private func dropCaches(_ path: String) {
        ownerScannedPaths.remove(path)
        fileSessions[path] = nil
    }

    /// The sessions a blob of the file at `path` wrote to: those its lines name, or else the
    /// file's one known session; none when the file holds no session or several.
    private func writtenSessions(_ blob: ClaudeJSONLParser.ParsedBlob, path: String) -> [String] {
        if let parent = Self.parentSessionFile(ofSubagentFile: path, root: jsonlRoot) {
            let session = ((parent as NSString).lastPathComponent as NSString).deletingPathExtension
            fileSessions[path, default: []].insert(session)
        }
        fileSessions[path, default: []].formUnion(blob.sessionIds)
        if !blob.sessionIds.isEmpty { return blob.sessionIds }
        guard let known = fileSessions[path], known.count == 1 else { return [] }
        return Array(known)
    }

    // MARK: - Parsing + emission (Claude-specific)

    /// Internal, not private, so the worktree tests can drive the live path without a watcher.
    func parseEvents(_ data: Data, path: String) -> [TokenEvent] {
        let sourceFile = (path as NSString).lastPathComponent
        scanOwners(path)
        let blob = parser.parse(data, sourceFile: sourceFile, owners: &sessionOwners)
        let sessions: [String?] = writtenSessions(blob, path: path)
        for session in sessions.isEmpty ? [nil] : sessions
        where !pendingWrites.contains(where: { $0.session == session }) {
            pendingWrites.append((session, session.flatMap { sessionOwners[$0] }))
        }
        pendingQuota429s.append(contentsOf: parser.detectQuota429(
            data, sourceFile: sourceFile, owners: sessionOwners))
        return withWorktreeRoots(blob)
    }

    /// The blob's events, each live request in a worktree folder given its repository. A newly
    /// discovered file is read from its start, so its old requests are not live and cause no read.
    private func withWorktreeRoots(_ blob: ClaudeJSONLParser.ParsedBlob) -> [TokenEvent] {
        let now = Date()
        return blob.events.enumerated().map { index, event in
            let sourceTime = index < blob.sourceTimes.count ? blob.sourceTimes[index] : nil
            var event = event
            event.projectRoot = worktreeRoots.root(session: event.sessionId,
                                                   folder: event.project,
                                                   requestAt: sourceTime, now: now)
            return event
        }
    }

    private func emit(_ batch: [TokenEvent]) {
        // The watcher calls this only when a watched file gained completed lines (`sawData`), so
        // reaching here *is* the local-write fact — token-bearing or not (STEP_170). Liveness
        // only: no tokens, no tripwire, no turn-boundary hook.
        // One write per session that grew; the reader decides whose liveness it is.
        let at = Date()
        let writes = pendingWrites.isEmpty ? [(session: nil, owner: nil)] : pendingWrites
        pendingWrites.removeAll()
        for write in writes {
            writeContinuation.yield(LocalWrite(at: at, accountKey: write.owner,
                                               sessionId: write.session))
        }
        if !batch.isEmpty { tokenContinuation.yield(batch) }
        emitDelta(for: batch)
    }

    // MARK: - Delta detection (Baseline §13.1 — all four signal kinds as of STEP_26)

    /// Only lines that are not history feed the signal (`LiveFlush`): a resumed or forked
    /// session's copied lines deliver their requests, and they raise nothing.
    private func emitDelta(for batch: [TokenEvent]) {
        let now = clock()
        let flush = LiveFlush(events: batch, observations: pendingQuota429s, now: now)
        pendingQuota429s.removeAll()
        let beforeSurfaces = seenSurfaceBuckets.count
        let beforeSubagents = seenSubagentBuckets.count
        for event in flush.liveEvents {
            seenSurfaceBuckets.insert(event.surfaceBucket)
            if event.surfaceBucket.hasPrefix("Subagent") {
                seenSubagentBuckets.insert(event.surfaceBucket)
            }
        }
        let surfaceChanged = seenSurfaceBuckets.count != beforeSurfaces
        let subagentChanged = seenSubagentBuckets.count != beforeSubagents
        let burnCrossed = flush.burnTokens.map { burnTier.record(tokens: $0, at: now) } ?? false
        let signal = LocalDeltaSignal(
            tool: .claude,
            subagentCountChanged: subagentChanged,
            surfaceBucketChanged: surfaceChanged,
            burnTierCrossed: burnCrossed,
            quota429Observations: flush.liveObservations
        )
        guard signal.isMeaningful else { return }
        deltaContinuation.yield(signal)
    }

    deinit {
        tokenContinuation.finish()
        deltaContinuation.finish()
        writeContinuation.finish()
    }
}
