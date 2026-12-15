import Foundation

/// The one rule for what a session file is, shared by the watcher, the backfill reader, the
/// owner pass and the owner reads, so the token readers and the owner readers always see the
/// same files: a regular file, links resolved, whose resolved path lies under one of the resolved
/// roots. A linked root and links that stay inside a root work; a special file, or a link that
/// leaves every root, is not a session file.
public enum SessionFile {

    /// `path` with every link resolved; nil when it cannot be resolved (gone, unreadable folder).
    static func resolved(_ path: String) -> String? {
        guard let raw = realpath(path, nil) else { return nil }
        defer { free(raw) }
        return String(cString: raw)
    }

    /// The resolved path of the session file at `path`, or nil when it is not one. With `roots`
    /// nil only the regular-file rule applies (a caller that reads a path it was handed by
    /// another store, not one found under a watched root).
    public static func resolve(_ path: String, roots: [URL]?) -> String? {
        guard let target = resolved(path) else { return nil }
        var info = stat()
        guard stat(target, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        guard let roots else { return target }
        let inside = roots.contains { root in
            guard let base = resolved(root.path) else { return false }
            return target.hasPrefix(base.hasSuffix("/") ? base : base + "/")
        }
        return inside ? target : nil
    }

    /// The folder to walk for `root`: the root with its links resolved, so a linked root is
    /// listed, and every reader that walks it names a file the same way. The root unchanged when
    /// it cannot be resolved.
    public static func walkRoot(_ root: URL) -> URL {
        resolved(root.path).map { URL(fileURLWithPath: $0, isDirectory: true) } ?? root
    }

    /// What a listed path is: a session file, plainly not one (a special file, a link leaving the
    /// roots, a link to nothing or in a loop, or gone), or not known because looking it up
    /// failed. Opening (`openChecked`) gives the same answer: what is not a session file here is
    /// gone there, so a listing and a read never disagree about one name.
    public enum Kind: Equatable, Sendable { case session, notSession, unknown }

    public static func kind(_ path: String, roots: [URL]?) -> Kind {
        kind(path, roots: roots, resolving: resolvedChecked)
    }

    /// `kind` in one lookup of the path: every answer comes from the same resolution, so a
    /// failed lookup stays unknown and a regular file found under a root is a session file.
    /// `resolving` is replaceable by tests, to make the lookup fail the way a folder that cannot
    /// be entered does.
    static func kind(_ path: String, roots: [URL]?,
                     resolving: (String) -> Result<String, LookupError>) -> Kind {
        var link = stat()
        guard lstat(path, &link) == 0 else { return isMissing(errno) ? .notSession : .unknown }
        let target: String
        switch resolving(path) {
        case .success(let found): target = found
        case .failure(let error): return isMissing(error.code) ? .notSession : .unknown
        }
        var info = stat()
        guard stat(target, &info) == 0 else { return isMissing(errno) ? .notSession : .unknown }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return .notSession }
        switch inside(target, roots: roots) {
        case .failure: return .unknown
        case .success(true): return .session
        case .success(false): return .notSession
        }
    }

    /// The `errno` a path lookup stopped with.
    struct LookupError: Error, Equatable { let code: Int32 }

    /// `resolved`, with the error that stopped it.
    static func resolvedChecked(_ path: String) -> Result<String, LookupError> {
        if let target = resolved(path) { return .success(target) }
        return .failure(LookupError(code: errno))
    }

    /// Whether the resolved `target` lies under one of the resolved roots; a failure when a
    /// root could not be resolved for a reason other than its absence (permission, an I/O
    /// error), so the answer is not known.
    private static func inside(_ target: String, roots: [URL]?) -> Result<Bool, OpenFailure> {
        guard let roots else { return .success(true) }
        var unknown = false
        for root in roots {
            guard let base = resolved(root.path) else {
                if !isMissing(errno) { unknown = true }
                continue
            }
            if target.hasPrefix(base.hasSuffix("/") ? base : base + "/") { return .success(true) }
        }
        return unknown ? .failure(.failed) : .success(false)
    }

    /// True when `path` is a session file under `roots`.
    public static func isSessionFile(_ path: String, roots: [URL]?) -> Bool {
        resolve(path, roots: roots) != nil
    }

    /// Opens the session file at `path` for reading, or nil when it is not one or cannot be
    /// opened. The resolved path is opened without following a link, never blocking on a special
    /// file, and the opened file is checked to be a regular file, so a swap in between is not
    /// read.
    public static func open(_ path: String, roots: [URL]?) -> FileHandle? {
        guard let target = resolve(path, roots: roots) else { return nil }
        let descriptor = Darwin.open(target, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            close(descriptor)
            return nil
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    // MARK: - Compressed session logs

    /// Codex compresses a session log that has not changed for a week: `x.jsonl` becomes
    /// `x.jsonl.zst` in the same folder, and resuming the session writes `x.jsonl` back. Both
    /// names are one session; these are the names in one place.
    public static let compressedSuffix = ".zst"

    /// True when the name ends in `.jsonl`.
    public static func isPlainName(_ path: String) -> Bool { path.hasSuffix(".jsonl") }

    /// True when the name ends in `.jsonl.zst`.
    public static func isCompressedName(_ path: String) -> Bool {
        path.hasSuffix(".jsonl" + compressedSuffix)
    }

    /// The plain name of either form: `x.jsonl.zst` gives `x.jsonl`; anything else is returned
    /// unchanged.
    public static func plainPath(_ path: String) -> String {
        isCompressedName(path) ? String(path.dropLast(compressedSuffix.count)) : path
    }

    /// The other form's name: `x.jsonl` gives `x.jsonl.zst` and the other way round; nil for a
    /// name that is neither.
    public static func siblingPath(_ path: String) -> String? {
        if isCompressedName(path) { return plainPath(path) }
        if isPlainName(path) { return path + compressedSuffix }
        return nil
    }

    /// The physical first line of a session file is its header only when it ends within this
    /// many bytes (decoded bytes for a compressed file). One rule for every reader that takes an
    /// owner from a header, so a session's owner does not depend on which reader saw it first.
    public static let headerLimit = 1 << 20

    /// Why a session file could not be opened.
    public enum OpenFailure: Error, Equatable, Sendable {
        /// Not there, or not a session file (a special file, a link leaving the roots): there
        /// is nothing to read, and asking again will not change that.
        case gone
        /// It could not be looked up or opened (permission, an I/O error): what it holds is not
        /// known.
        case failed
    }

    /// Errors that say there is no file to read here, now or later: absent, a folder in the path
    /// that is not one, or a link loop (a link that can never name a regular file).
    private static func isMissing(_ code: Int32) -> Bool {
        code == ENOENT || code == ENOTDIR || code == ELOOP
    }

    /// `open`, saying why when it fails, so a gone file and an unreadable one are not one nil.
    /// Every lookup keeps its own cause: only an absent file, a link loop or a file that is not a
    /// session file is gone; a lookup that failed for permission or I/O is a failed open.
    static func openChecked(_ path: String, roots: [URL]?) -> Result<FileHandle, OpenFailure> {
        var link = stat()
        guard lstat(path, &link) == 0 else { return .failure(isMissing(errno) ? .gone : .failed) }
        guard let target = resolved(path) else {
            return .failure(isMissing(errno) ? .gone : .failed)
        }
        var info = stat()
        guard stat(target, &info) == 0 else { return .failure(isMissing(errno) ? .gone : .failed) }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return .failure(.gone) }
        switch inside(target, roots: roots) {
        case .failure(let failure): return .failure(failure)
        case .success(false): return .failure(.gone)
        case .success(true): break
        }
        let descriptor = Darwin.open(target, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return .failure(isMissing(errno) ? .gone : .failed) }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0 else {
            close(descriptor)
            return .failure(.failed)
        }
        guard (opened.st_mode & S_IFMT) == S_IFREG else {
            close(descriptor)
            return .failure(.gone)
        }
        return .success(FileHandle(fileDescriptor: descriptor, closeOnDealloc: true))
    }

    /// How reading a session file through a `Reader` ended.
    public enum ReadEnd: Equatable, Sendable {
        /// The end of a plain file, or a complete zstd frame with nothing after it.
        case clean
        /// The compressed bytes are not valid zstd (a decode error, a frame cut short, an empty
        /// file, trailing bytes): permanent.
        case malformed
        /// A read failed: what the rest holds is not known.
        case failed
    }

    /// Reads one session file in chunks, plain or compressed alike: `next()` gives at most
    /// `chunkSize` bytes of the file's text each time, and `end` then says how it ended. A
    /// compressed file is decoded in memory, a chunk at a time, and never written anywhere.
    public final class Reader {
        /// The file being read (either name).
        public let path: String
        private let handle: FileHandle
        private let chunkSize: Int
        private let read: (FileHandle, Int) throws -> Data?
        private let zstd: ZstdStreamReader?
        public private(set) var end: ReadEnd?

        init?(path: String, handle: FileHandle, chunkSize: Int,
              read: @escaping (FileHandle, Int) throws -> Data?) {
            self.path = path
            self.handle = handle
            self.chunkSize = max(1, chunkSize)
            self.read = read
            if SessionFile.isCompressedName(path) {
                guard let zstd = ZstdStreamReader(handle: handle, outputSize: self.chunkSize,
                                                  read: read) else { return nil }
                self.zstd = zstd
            } else {
                self.zstd = nil
            }
        }

        deinit { try? handle.close() }

        public func next() -> Data? {
            guard end == nil else { return nil }
            if let zstd {
                if let chunk = zstd.next() { return chunk }
                switch zstd.end {
                case .finished?: end = .clean
                case .malformed?: end = .malformed
                case .readFailed?, nil: end = .failed
                }
                return nil
            }
            do {
                guard let chunk = try read(handle, chunkSize), !chunk.isEmpty else {
                    end = .clean
                    return nil
                }
                return chunk
            } catch {
                end = .failed
                return nil
            }
        }
    }

    /// Opens one session for reading. `path` is the listed name; when it is gone (or is no
    /// longer a session file) and `compressed` is true, the other form of the same session is
    /// opened instead, so a file compressed or restored between a listing and this read is
    /// still read. With `compressed` false only a plain `.jsonl` is ever opened.
    public static func openSession(
        _ path: String, roots: [URL]?, compressed: Bool, chunkSize: Int = 1 << 20,
        read: @escaping (FileHandle, Int) throws -> Data? = { try $0.read(upToCount: $1) }
    ) -> Result<Reader, OpenFailure> {
        guard compressed || !isCompressedName(path) else { return .failure(.gone) }
        var names = [path]
        if compressed, let sibling = siblingPath(path) { names.append(sibling) }
        for name in names {
            switch openChecked(name, roots: roots) {
            case .success(let handle):
                guard let reader = Reader(path: name, handle: handle, chunkSize: chunkSize,
                                          read: read) else { return .failure(.failed) }
                return .success(reader)
            case .failure(.failed): return .failure(.failed)
            case .failure(.gone): continue
            }
        }
        return .failure(.gone)
    }

    /// What reading a session file's header line found.
    public enum FirstLineRead: Equatable, Sendable {
        /// The physical first line, complete within `headerLimit` bytes.
        case line(Data)
        /// No complete first line within `headerLimit` bytes: empty, still being written, or a
        /// first line too long to be a header. The file has no header.
        case noLine
        /// The compressed bytes are damaged before the first line ends: no header, for good.
        case malformed
        /// Neither form of the session is there.
        case gone
        /// It could not be opened or read: not known.
        case failed
    }

    /// The header line of the session at `path`, read the way every local-usage reader reads
    /// it (`headerLimit`). With `compressed` true a `.jsonl.zst` is read too, and either form
    /// stands in for the other when one is gone.
    public static func readFirstLine(
        ofSessionAt path: String, roots: [URL]?, compressed: Bool,
        read: @escaping (FileHandle, Int) throws -> Data? = { try $0.read(upToCount: $1) }
    ) -> FirstLineRead {
        let reader: Reader
        switch openSession(path, roots: roots, compressed: compressed, chunkSize: 64 * 1024,
                           read: read) {
        case .success(let opened): reader = opened
        case .failure(.gone): return .gone
        case .failure(.failed): return .failed
        }
        var buffer = Data()
        while buffer.count < headerLimit, let chunk = reader.next() {
            let scanFrom = buffer.count
            buffer.append(chunk)
            if let newline = buffer[scanFrom...].firstIndex(of: 0x0A) {
                return newline < headerLimit ? .line(Data(buffer[..<newline])) : .noLine
            }
        }
        if buffer.count >= headerLimit { return .noLine }
        switch reader.end {
        case .malformed?: return .malformed
        case .failed?: return .failed
        case .clean?, nil: return .noLine
        }
    }
}

/// What a session file's header line says, read from the same bytes the file's tokens come
/// from: who started the session, from where, and whether it is a fork. Codex writes it on the
/// first line (`session_meta`); a file without one has no header.
public struct SessionHeader: Equatable, Sendable {
    public var originator: String
    public var surfaceBucket: String
    /// The header's own time when it carries a fork marker; nil otherwise.
    public var forkMarkerAt: Date?
    public var account: AccountKey?
    public var threadId: String?

    public init(originator: String, surfaceBucket: String, forkMarkerAt: Date?,
                account: AccountKey?, threadId: String?) {
        self.originator = originator
        self.surfaceBucket = surfaceBucket
        self.forkMarkerAt = forkMarkerAt
        self.account = account
        self.threadId = threadId
    }
}
