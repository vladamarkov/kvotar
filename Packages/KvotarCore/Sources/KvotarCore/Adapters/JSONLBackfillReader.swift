import Foundation

/// One-shot launch backfill sweep over a tool's JSONL trees (STEP_95, REV-62 §4.2).
///
/// `JSONLDirectoryWatcher` seeds every file's read offset to end-of-file at launch, so anything
/// written while the app was not running was lost permanently — 204 Claude events (37.4M tokens)
/// and 822 Codex events (93.7M tokens) on the dogfood machine at measurement time, 97 of the
/// Claude gaps sitting *mid-stream* in sessions the app otherwise tracked. This reader covers the
/// bytes the watcher's seed skips: it re-reads candidate files **from byte 0 to their current
/// end** and hands the parsed events to a write closure whose dedup makes re-reading free.
///
/// Candidates are files whose modification time is newer than `cutoff` — the per-tool watermark
/// (`jsonl_backfill_watermark_<tool>`, sweep-start unix seconds) on a routine relaunch, or
/// `now − 90 days` when no watermark exists (first run; 90 days is the app's standing retention
/// horizon, user decision 2026-08-12). Newest-first, so the display-relevant 30-day window fills
/// soonest.
///
/// Deliberately a plain `struct` driven by the caller's task, not an actor: the sweep runs on one
/// background `.utility` task and must not occupy the adapters' actors — only the injected `parse`
/// closure hops onto an adapter, one chunk at a time, so live flushes interleave freely.
///
/// What the sweep does **not** do (both deliberate, both load-bearing):
/// - **No delta signals.** Events bypass the adapters' `emit`/`emitDelta` path — historic bursts
///   must not fire the JSONL tripwire, cross burn tiers, or arm the STEP_77 alignment timer.
/// - **No quota-429 replay.** `writeQuota429Events` pairs an observation with the *current*
///   snapshot's utilization; replaying historic 429s would pollute the §9.4 self-learning ceiling.
public struct JSONLBackfillReader: Sendable {

    /// What one write call actually inserted (dedup drops the rest).
    public struct WriteCounts: Sendable {
        public let inserted: Int
        /// Displayed-count tokens of the inserted rows (Baseline §4 per-tool fork).
        public let insertedTokens: Int
        public init(inserted: Int, insertedTokens: Int) {
            self.inserted = inserted
            self.insertedTokens = insertedTokens
        }
    }

    /// How reading one file in a sweep ended (docs/spec/local-usage.md, "The launch backfill").
    public enum FileEnd: Equatable, Sendable {
        /// Read to its end: plain end of file, or a complete zstd frame with nothing after it.
        case clean
        /// Read to its end, but the last record has no newline yet: a write in progress.
        case unfinishedLastRecord
        /// The compressed bytes are damaged. Whole lines the decoder gave before it found the
        /// damage were read (valid bytes in the same input read as the damage can be lost with
        /// it); the rest is lost for good.
        case malformed
        /// Neither form of the session is there any more.
        case gone
        /// It could not be opened or read: transient, the next sweep tries again.
        case failed
    }

    /// One file's read, from the same bytes as its events: its header, how the read ended, and
    /// how many lines over the line limit it skipped. The one-time repairs decide from this
    /// whether a session was read whole.
    public struct FileRead: Sendable {
        /// The file read, or the listed name when it could not be opened.
        public let path: String
        /// The file's header (`SessionHeader`), nil when it has none or none was asked for.
        public let header: SessionHeader?
        public let end: FileEnd
        public let linesOverLimit: Int
        /// Slices handed to `parse` that are not valid UTF-8 text. A parser that reads a slice
        /// as text gets nothing from such a slice, so one bad byte hides every other line in it.
        public let slicesNotText: Int

        public init(path: String, header: SessionHeader?, end: FileEnd, linesOverLimit: Int,
                    slicesNotText: Int = 0) {
            self.path = path
            self.header = header
            self.end = end
            self.linesOverLimit = linesOverLimit
            self.slicesNotText = slicesNotText
        }

        /// Read from its first byte to a clean end with no line skipped and every slice text:
        /// every request the file holds reached the parser whole.
        public var readWhole: Bool { end == .clean && linesOverLimit == 0 && slicesNotText == 0 }
    }

    /// One slice of a file handed to `parse`: whole lines only.
    public struct Chunk: Sendable {
        public let data: Data
        /// The file being read (either name of a session).
        public let path: String
        /// True for the first slice handed over for this file in this sweep.
        public let isFirstChunk: Bool
        /// The file's header, taken from its first line in this same read; nil when it has none.
        public let header: SessionHeader?
        /// The file's first line as read, when it ended within `SessionFile.headerLimit` bytes;
        /// nil before it is known, and when it is longer.
        public let firstLine: Data?
    }

    /// One sweep's outcome — the coordinator logs this so the one-off jump in the 30-day
    /// figures is explainable rather than alarming (STEP_95 task 4).
    public struct Summary: Sendable {
        public var filesScanned = 0
        /// Candidates the caller's `skip` test left unread.
        public var filesSkipped = 0
        /// Candidates that disappeared between discovery and read (Codex deletes old rollout
        /// files; 39 DB rows already reference such files). Skipped, never fatal (task 3).
        public var filesVanished = 0
        /// Candidates that could not be opened or read to their end (permission, an I/O error).
        public var filesUnreadable = 0
        /// Compressed files whose bytes are damaged; the lines before the damage were read.
        public var filesUndecodable = 0
        /// Lines longer than the reader's line limit, skipped.
        public var linesOverLimit = 0
        /// Slices that are not valid UTF-8 text (`FileRead.slicesNotText`).
        public var slicesNotText = 0
        /// `write` calls that failed.
        public var writesFailed = 0
        /// A root that exists could not be listed in full, or a listed file could not be looked
        /// up.
        public var listingFailed = false
        /// The task was cancelled: the sweep stopped between files, or was cancelled by the time
        /// it ended. Either way it is not known to be whole.
        public var cancelled = false
        public var eventsParsed = 0
        public var eventsInserted = 0
        public var insertedTokens = 0
        /// Every file read or tried, in sweep order.
        public var files: [FileRead] = []
        public init() {}

        /// Nothing transient happened: every root was listed, every candidate ended clean, with
        /// an unfinished last record, damaged or gone, and every write succeeded. A damaged
        /// archive is permanent and does not count against this.
        public var complete: Bool {
            writesFailed == 0 && !listingFailed && !cancelled && filesUnreadable == 0
        }
    }

    /// Every tree swept — the same set the watcher watches. Codex has two since STEP_117
    /// (`~/.codex/sessions` and `~/.codex/archived_sessions`); Claude has one. These **must** stay
    /// in step with `JSONLDirectoryWatcher`'s roots: a sweep narrower than the watcher would leave
    /// a tree whose pre-launch bytes are never recovered (the archived Codex tree holds a session
    /// with 6 stored rows), and a sweep wider than the watcher would ingest files the app has
    /// deliberately stopped looking at.
    private let roots: [URL]
    /// Read granularity. Bounds memory per file — no buffer scales with file size (task 2).
    private let chunkSize: Int
    /// Ceiling on events handed to one `write` call, so no transaction scales with file size.
    private let maxBatchEvents: Int
    /// Also read `.jsonl.zst` files (Codex only): see `run`.
    private let includesCompressed: Bool
    /// The most bytes kept waiting for a newline; a longer line is skipped up to its newline and
    /// counted. Nil means no limit (Claude, whose countable line is a whole assistant message).
    private let lineLimit: Int?
    /// Reads a header line into a `SessionHeader` (Codex); nil when the tool has none.
    private let header: (@Sendable (Data) -> SessionHeader?)?
    /// The one read call, replaceable by tests to make a read fail part way.
    private let read: @Sendable (FileHandle, Int) throws -> Data?
    /// Count slices that are not valid UTF-8 text (`FileRead.slicesNotText`). Only Codex's
    /// one-time repairs use the count, so only Codex pays for the check.
    private let checksSlicesAreText: Bool

    public init(roots: [URL], chunkSize: Int = 1 << 20, maxBatchEvents: Int = 2000,
                includesCompressed: Bool = false, lineLimit: Int? = nil,
                checksSlicesAreText: Bool = false,
                header: (@Sendable (Data) -> SessionHeader?)? = nil,
                read: @escaping @Sendable (FileHandle, Int) throws -> Data? = {
                    try $0.read(upToCount: $1)
                }) {
        self.roots = roots
        self.chunkSize = chunkSize
        self.maxBatchEvents = maxBatchEvents
        self.includesCompressed = includesCompressed
        self.lineLimit = lineLimit
        self.checksSlicesAreText = checksSlicesAreText
        self.header = header
        self.read = read
    }

    /// Single-root convenience — Claude sweeps exactly one tree.
    public init(root: URL, chunkSize: Int = 1 << 20, maxBatchEvents: Int = 2000) {
        self.init(roots: [root], chunkSize: chunkSize, maxBatchEvents: maxBatchEvents)
    }

    /// The Codex line limit: 64 MiB waiting for a newline. A token line is a few hundred bytes;
    /// this is a guard against a decoded stream with no newline, accepted as such — a token line
    /// longer than this would be skipped and counted, not stored.
    public static let codexLineLimit = 64 << 20

    /// The line limit each tool's backfill applies, the one rule both adapters use: Codex skips a
    /// line longer than `cap` (`codexLineLimit` unless a test lowers it); Claude has none, at any
    /// cap, because its countable line is a whole assistant message.
    public static func lineLimit(for tool: Tool, cap: Int = codexLineLimit) -> Int? {
        switch tool {
        case .codex: return cap
        case .claude: return nil
        }
    }

    /// Runs the sweep: every `.jsonl` under any root with mtime > `cutoff`, newest first, read
    /// whole in `chunkSize` slices split at line boundaries. `parse` converts newline-complete
    /// bytes for a path into events (the adapters' backfill parse — token events only, no 429
    /// detection); its third argument is true for the first parsed chunk of each file, so an
    /// adapter keeping per-file carry state (the Codex cumulative-total re-emission guard,
    /// STEP_94) can reset it at byte 0 — a re-read against a carry left at end-of-file would
    /// classify every event as already counted. `write` persists a batch and reports what it
    /// actually inserted (nil on a write error — the sweep continues; dedup makes the next
    /// launch's retry free).
    public func run(
        cutoff: Date,
        parse: @Sendable (Data, String, _ isFirstChunk: Bool) async -> [TokenEvent],
        write: @Sendable ([TokenEvent]) async -> WriteCounts?
    ) async -> Summary {
        await run(cutoff: cutoff, compressedCutoff: nil,
                  parse: { chunk in await parse(chunk.data, chunk.path, chunk.isFirstChunk) },
                  write: write)
    }

    /// The sweep, with each slice's header. With `includesCompressed`, a session is a
    /// candidate when its `.jsonl` is newer than `cutoff` **or** its `.jsonl.zst` is newer than
    /// `compressedCutoff` (nil: `cutoff`), and it is read once: from the `.jsonl` when that is a
    /// session file, else from the `.jsonl.zst`. Codex gives an archive the plain file's
    /// modification time, so an earlier `compressedCutoff` is how archives the watermark has
    /// already passed are reached.
    public func run(
        cutoff: Date,
        compressedCutoff: Date?,
        parse: @Sendable (Chunk) async -> [TokenEvent],
        write: @Sendable ([TokenEvent]) async -> WriteCounts?
    ) async -> Summary {
        await run(cutoff: cutoff, compressedCutoff: compressedCutoff, skip: nil, parse: parse,
                  write: write)
    }

    /// The same sweep over any kind of item a slice gives (the import of past limit readings
    /// collects readings, not token events). `skip`, given the path chosen for a candidate session,
    /// leaves that session unread; it is counted in `filesSkipped`. `eventsParsed` and
    /// `eventsInserted` count items.
    public func run<Item: Sendable>(
        cutoff: Date,
        compressedCutoff: Date?,
        skip: (@Sendable (String) -> Bool)?,
        parse: @Sendable (Chunk) async -> [Item],
        write: @Sendable ([Item]) async -> WriteCounts?
    ) async -> Summary {
        var summary = Summary()
        for path in candidates(cutoff: cutoff, compressedCutoff: compressedCutoff ?? cutoff,
                               into: &summary) {
            if Task.isCancelled { summary.cancelled = true; break }
            if let skip, skip(path) {
                summary.filesSkipped += 1
                continue
            }
            await sweepFile(path, parse: parse, write: write, into: &summary)
        }
        // Sampled again at the end: a cancellation during the last file's writes, or before a
        // sweep with nothing to read, must not report the sweep complete.
        if Task.isCancelled { summary.cancelled = true }
        return summary
    }

    // MARK: - Discovery

    /// One listed name of a session.
    private struct Listed {
        var path: String
        var kind: SessionFile.Kind
        var mtime: Date
    }

    /// The path to read for each candidate session under **any** root, newest first across the
    /// combined set — the ordering rationale (display-relevant 30 days fill soonest) is global, so
    /// the sort happens once over every root's candidates, not per root. A root that does not
    /// exist contributes nothing and is not an error (the watcher owns that report); a root that
    /// exists and cannot be listed, a name that cannot be looked up and a modification time that
    /// cannot be read set `listingFailed`.
    private func candidates(cutoff: Date, compressedCutoff: Date,
                            into summary: inout Summary) -> [String] {
        final class Failure: @unchecked Sendable { var seen = false }
        let failure = Failure()
        var found: [(String, Date)] = []
        for root in roots {
            var info = stat()
            guard stat(root.path, &info) == 0 else {
                if errno != ENOENT && errno != ENOTDIR { failure.seen = true }
                continue
            }
            guard (info.st_mode & S_IFMT) == S_IFDIR,
                  let enumerator = FileManager.default.enumerator(
                    at: SessionFile.walkRoot(root),
                    includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles],
                    errorHandler: { _, _ in failure.seen = true; return true })
            else {
                failure.seen = true
                continue
            }
            // Both names of a session, keyed by the plain name.
            var plain: [String: Listed] = [:]
            var compressed: [String: Listed] = [:]
            for case let url as URL in enumerator {
                let path = url.path
                let isPlain = SessionFile.isPlainName(path)
                guard isPlain || (includesCompressed && SessionFile.isCompressedName(path))
                else { continue }
                let kind = SessionFile.kind(path, roots: [root])
                if kind == .unknown { failure.seen = true; continue }
                guard kind == .session else { continue }
                guard let mtime = try? url.resourceValues(
                    forKeys: [.contentModificationDateKey]).contentModificationDate else {
                    // Not knowing when it changed is not knowing whether it is a candidate.
                    failure.seen = true
                    continue
                }
                let listed = Listed(path: path, kind: kind, mtime: mtime)
                if isPlain { plain[path] = listed } else {
                    compressed[SessionFile.plainPath(path)] = listed
                }
            }
            for key in Set(plain.keys).union(compressed.keys) {
                let plainName = plain[key]
                let archive = compressed[key]
                var newest: Date?
                if let plainName, plainName.mtime > cutoff { newest = plainName.mtime }
                if let archive, archive.mtime > compressedCutoff {
                    newest = max(newest ?? archive.mtime, archive.mtime)
                }
                guard let newest, let chosen = plainName ?? archive else { continue }
                found.append((chosen.path, newest))
            }
        }
        if failure.seen { summary.listingFailed = true }
        return found.sorted { $0.1 > $1.1 }.map { $0.0 }
    }

    // MARK: - Per-file sweep

    private func sweepFile<Item: Sendable>(
        _ path: String,
        parse: @Sendable (Chunk) async -> [Item],
        write: @Sendable ([Item]) async -> WriteCounts?,
        into summary: inout Summary
    ) async {
        let reader: SessionFile.Reader
        switch SessionFile.openSession(path, roots: roots, compressed: includesCompressed,
                                       chunkSize: chunkSize, read: read) {
        case .success(let opened): reader = opened
        case .failure(.gone):
            summary.filesVanished += 1
            summary.files.append(FileRead(path: path, header: nil, end: .gone, linesOverLimit: 0))
            return
        case .failure(.failed):
            summary.filesUnreadable += 1
            summary.files.append(FileRead(path: path, header: nil, end: .failed,
                                          linesOverLimit: 0))
            return
        }
        summary.filesScanned += 1

        // Partial-line carry across chunks, local to this file (same approach as the watcher's
        // `readAppended`). An unterminated final line is a write in progress — the live watcher
        // owns it; a mid-file read error abandons the remainder (next touched-file sweep retries).
        var lines = LineSplitter(lineLimit: lineLimit, headerLimit: SessionFile.headerLimit)
        var fileHeader: SessionHeader?
        var firstLine: Data?
        var pending: [Item] = []
        var isFirstChunk = true
        var slicesNotText = 0
        while let chunk = reader.next() {
            let complete = lines.feed(chunk)
            if case .line(let line)? = lines.takeFirstLine() {
                firstLine = line
                fileHeader = header?(line)
            }
            guard let complete else { continue }
            if checksSlicesAreText, String(data: complete, encoding: .utf8) == nil {
                slicesNotText += 1
            }
            let events = await parse(Chunk(data: complete, path: reader.path,
                                           isFirstChunk: isFirstChunk, header: fileHeader,
                                           firstLine: firstLine))
            isFirstChunk = false
            summary.eventsParsed += events.count
            pending.append(contentsOf: events)
            while pending.count >= maxBatchEvents {
                let batch = Array(pending.prefix(maxBatchEvents))
                pending.removeFirst(batch.count)
                await flush(batch, write: write, into: &summary)
            }
        }
        await flush(pending, write: write, into: &summary)
        summary.linesOverLimit += lines.linesOverLimit
        summary.slicesNotText += slicesNotText
        let end: FileEnd
        switch reader.end {
        case .clean?, nil: end = lines.hasUnfinishedRecord ? .unfinishedLastRecord : .clean
        case .malformed?:
            end = .malformed
            summary.filesUndecodable += 1
        case .failed?:
            end = .failed
            summary.filesUnreadable += 1
        }
        summary.files.append(FileRead(path: reader.path, header: fileHeader, end: end,
                                      linesOverLimit: lines.linesOverLimit,
                                      slicesNotText: slicesNotText))
    }

    private func flush<Item: Sendable>(
        _ batch: [Item],
        write: @Sendable ([Item]) async -> WriteCounts?,
        into summary: inout Summary
    ) async {
        guard !batch.isEmpty else { return }
        guard let counts = await write(batch) else {
            summary.writesFailed += 1
            return
        }
        summary.eventsInserted += counts.inserted
        summary.insertedTokens += counts.insertedTokens
    }
}

/// Splits a file's bytes into whole lines as they arrive, keeping at most `lineLimit` bytes
/// waiting for a newline: a longer line is dropped up to its newline and counted. It also notes
/// the file's physical first line when it ends within `headerLimit` bytes.
struct LineSplitter {
    enum FirstLine: Equatable { case line(Data), none }

    let lineLimit: Int?
    let headerLimit: Int
    private(set) var linesOverLimit = 0
    private var residual = Data()
    private var discarding = false
    /// Nil until the first line is known; taken once by `takeFirstLine`.
    private var firstLine: FirstLine?
    private var firstLineDecided = false
    private var firstLineTaken = false

    init(lineLimit: Int?, headerLimit: Int) {
        self.lineLimit = lineLimit
        self.headerLimit = headerLimit
    }

    /// The bytes held for a line with no newline yet (for tests).
    var waitingBytes: Int { residual.count }

    /// True when the bytes ended inside a line.
    var hasUnfinishedRecord: Bool { !residual.isEmpty || discarding }

    /// The first line, once it is known; nil before that and after it was taken.
    mutating func takeFirstLine() -> FirstLine? {
        guard firstLineDecided, !firstLineTaken else { return nil }
        firstLineTaken = true
        return firstLine
    }

    private mutating func decideFirstLine(_ line: FirstLine) {
        guard !firstLineDecided else { return }
        firstLineDecided = true
        firstLine = line
    }

    /// Takes the next bytes; returns the whole lines they complete (newline-terminated), or nil
    /// when none is complete yet.
    mutating func feed(_ chunk: Data) -> Data? {
        var body = chunk[chunk.startIndex...]
        if discarding {
            guard let newline = body.firstIndex(of: 0x0A) else { return nil }
            discarding = false
            body = body[body.index(after: newline)...]
        }
        guard let lastNewline = body.lastIndex(of: 0x0A) else {
            residual.append(contentsOf: body)
            if residual.count >= headerLimit { decideFirstLine(.none) }
            if let lineLimit, residual.count > lineLimit {
                residual = Data()
                discarding = true
                linesOverLimit += 1
                decideFirstLine(.none)
            }
            return nil
        }
        var complete = residual
        complete.append(contentsOf: body[...lastNewline])
        let tailStart = body.index(after: lastNewline)
        residual = tailStart < body.endIndex ? Data(body[tailStart...]) : Data()
        if !firstLineDecided, let newline = complete.firstIndex(of: 0x0A) {
            // Nothing was handed over or dropped before: `complete` starts at the file's byte 0.
            decideFirstLine(newline - complete.startIndex < headerLimit
                ? .line(Data(complete[complete.startIndex..<newline])) : .none)
        }
        if let lineLimit, complete.count > lineLimit {
            complete = dropLines(longerThan: lineLimit, in: complete)
        }
        return complete.isEmpty ? nil : complete
    }

    /// `data` without its lines longer than `limit` bytes (newline not counted).
    private mutating func dropLines(longerThan limit: Int, in data: Data) -> Data {
        var kept = Data()
        var start = data.startIndex
        while start < data.endIndex {
            let newline = data[start...].firstIndex(of: 0x0A) ?? data.endIndex
            if newline - start > limit {
                linesOverLimit += 1
            } else {
                kept.append(contentsOf: data[start..<min(newline + 1, data.endIndex)])
            }
            start = newline + 1
        }
        return kept
    }
}
