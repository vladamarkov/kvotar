import Foundation

/// What reading one session file for its owners found (decision record 0006).
public enum SessionOwnerRead: Equatable, Sendable {
    /// The file was read: the owner of each session it names, keyed by session id. Empty when
    /// it names none; those sessions stay unassigned.
    case owners([String: AccountKey])
    /// The file was opened and holds nothing to read yet (no complete line).
    case nothing
    /// The file could not be opened: gone, moved, or not readable.
    case notOpened
    /// The file was opened and a read failed: what it holds is not known.
    case readFailed
}

/// What one pass over a tool's session files found.
public struct SessionOwnerSummary: Sendable {
    /// Session files found under the roots.
    public var filesScanned = 0
    /// Files that still exist and could not be read, looked for again under every root.
    public var filesUnreadable = 0
    /// Files that were opened and held nothing to read: skipped.
    public var filesEmpty = 0
    /// Files that were listed and then were under no root: their sessions stay unassigned.
    public var filesGone = 0
    /// Readable files that name the account of at least one session.
    public var filesTagged = 0
    /// False when any `write` call failed.
    public var allWritten = true
    /// True when a root that exists could not be listed in full, a listed path could not be
    /// looked up, or a file gone from its place may have come back under a name the pass did not
    /// read. A root that does not exist holds nothing and is fine.
    public var listingFailed = false
    /// True when the task running the pass was cancelled and the pass stopped between files.
    public var stopped = false
    public init() {}

    /// Every file was read or is gone, every root was listed and every owner was stored: only
    /// then is the pass done. Otherwise it runs again at the next launch.
    public var complete: Bool {
        allWritten && !listingFailed && !stopped && filesUnreadable == 0
    }
}

/// The one-time pass that gives past local sessions their account (decision record 0006),
/// shared by both tools: each supplies how one file is read for its owners.
///
/// Every `.jsonl` file under the roots is visited, whatever its modification time and whatever
/// the backfill watermark says. With `compressed` (Codex) a `.jsonl.zst` is a session file too:
/// one path per session is listed, the `.jsonl` when it is a session file, else the
/// `.jsonl.zst`, and `read` is expected to open the other form when the listed one is gone. Owners are handed to `write` in batches of up to `batchSize`;
/// `write` returns false when it could not store a batch. Where two files name the same session,
/// the first file read gives its owner (the store never replaces a stored owner either). Touches
/// no token count, so it can run beside the live watcher, and it can be stopped and run again.
///
/// A file that cannot be opened and is still in its place is unreadable, and the pass stays open.
/// One that is gone may have moved between the listing and the read: with `refindsByName` (a
/// Codex rollout archived meanwhile, whose name is unique) the roots are listed again and the
/// same file name is read wherever it now is; without it (a Claude file, where the same name in
/// another folder is another file) it is gone. See `SessionOwnerSummary.complete` for when the
/// pass counts as done.
public enum SessionOwnerPass {

    /// `beforeRead`, for tests only, runs before each file's first listed read.
    public static func run(
        roots: [URL],
        batchSize: Int = 500,
        refindsByName: Bool = false,
        compressed: Bool = false,
        beforeRead: (@Sendable (String) -> Void)? = nil,
        read: (String) -> SessionOwnerRead,
        write: @Sendable ([String: AccountKey]) async -> Bool
    ) async -> SessionOwnerSummary {
        var summary = SessionOwnerSummary()
        var pending: [String: AccountKey] = [:]
        var written: Set<String> = []
        var notOpened: [String] = []
        func take(_ owners: [String: AccountKey]) async {
            guard !owners.isEmpty else { return }
            summary.filesTagged += 1
            for (session, account) in owners where !written.contains(session) {
                if pending[session] == nil { pending[session] = account }
            }
            if pending.count >= batchSize {
                if !(await write(pending)) { summary.allWritten = false }
                written.formUnion(pending.keys)
                pending.removeAll()
            }
        }
        let listing = sessionFiles(under: roots, compressed: compressed)
        summary.listingFailed = listing.failed
        for path in listing.paths {
            // A cancelled task stops between files, so whoever waits for the pass is released.
            if Task.isCancelled { summary.stopped = true; break }
            summary.filesScanned += 1
            beforeRead?(path)
            switch read(path) {
            case .owners(let owners): await take(owners)
            case .nothing: summary.filesEmpty += 1
            case .notOpened: notOpened.append(path)
            case .readFailed: summary.filesUnreadable += 1
            }
        }
        if !notOpened.isEmpty, !summary.stopped {
            // Where each of those file names is now, under any root.
            let again = sessionFiles(under: roots, compressed: compressed)
            if again.failed { summary.listingFailed = true }
            // By the plain name, so a session found again under either form is the same one.
            let byName = Dictionary(grouping: again.paths) {
                SessionFile.plainPath(($0 as NSString).lastPathComponent)
            }
            // A file gone from its place may be a new name in the second listing (a rename
            // inside the root). Unless it is found again by its name, a path the first listing
            // did not have was not read: the pass is not known to be whole.
            let listed = Set(listing.paths)
            var unseen = Set(again.paths.filter { !listed.contains($0) })
            for path in notOpened {
                // Still in its place: this very file could not be read.
                if Self.stillThere(path, compressed: compressed) {
                    summary.filesUnreadable += 1
                    continue
                }
                let candidates = refindsByName
                    ? byName[SessionFile.plainPath((path as NSString).lastPathComponent)] ?? []
                    : []
                var outcome: SessionOwnerRead = .notOpened
                for candidate in candidates {
                    unseen.remove(candidate)
                    outcome = read(candidate)
                    if outcome != .notOpened { break }
                }
                switch outcome {
                case .owners(let owners): await take(owners)
                case .nothing: summary.filesEmpty += 1
                case .readFailed: summary.filesUnreadable += 1
                case .notOpened:
                    let stillThere = candidates.contains {
                        Self.stillThere($0, compressed: compressed)
                    }
                    if stillThere { summary.filesUnreadable += 1 } else { summary.filesGone += 1 }
                }
            }
            if !unseen.isEmpty { summary.listingFailed = true }
        }
        if !pending.isEmpty, !(await write(pending)) { summary.allWritten = false }
        return summary
    }

    /// True when `path`, or with `compressed` its other form, still has an entry in its folder.
    private static func stillThere(_ path: String, compressed: Bool) -> Bool {
        var names = [path]
        if compressed, let sibling = SessionFile.siblingPath(path) { names.append(sibling) }
        return names.contains { name in
            var info = stat()
            return lstat(name, &info) == 0 || (errno != ENOENT && errno != ENOTDIR)
        }
    }

    /// Every `.jsonl` path under the roots, whatever its modification time; hidden files and
    /// folders are skipped, as the watcher skips them, and so is anything that is not a session
    /// file (`SessionFile`): a special file, or a link that leaves the root. A root that does not exist contributes
    /// nothing. Any other answer that leaves the root unlisted — it cannot be looked up (a parent
    /// that cannot be entered), it is not a folder, or it cannot be listed in full — sets `failed`.
    /// With `compressed`, one path per session across its two forms: the `.jsonl` when it is a
    /// session file, else the `.jsonl.zst`.
    static func sessionFiles(under roots: [URL],
                             compressed: Bool = false) -> (paths: [String], failed: Bool) {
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
                    at: SessionFile.walkRoot(root), includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles],
                    errorHandler: { _, _ in failure.seen = true; return true })
            else {
                failure.seen = true
                continue
            }
            var archives: [String] = []
            var plain: Set<String> = []
            for case let url as URL in enumerator {
                let isPlain = url.pathExtension == "jsonl"
                guard isPlain || (compressed && SessionFile.isCompressedName(url.path))
                else { continue }
                switch SessionFile.kind(url.path, roots: [root]) {
                case .session:
                    if isPlain {
                        paths.append(url.path)
                        plain.insert(url.path)
                    } else {
                        archives.append(url.path)
                    }
                case .notSession: continue
                // A path that could not be looked up may be a session file: the listing is
                // not known to be whole.
                case .unknown: failure.seen = true
                }
            }
            // An archive stands for its session only when the plain file is not a session file.
            paths += archives.filter { !plain.contains(SessionFile.plainPath($0)) }
        }
        return (paths, failure.seen)
    }
}
