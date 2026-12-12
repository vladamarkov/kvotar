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
    /// roots, a link to nothing, or gone), or not known because looking it up failed.
    public enum Kind: Equatable, Sendable { case session, notSession, unknown }

    public static func kind(_ path: String, roots: [URL]?) -> Kind {
        var link = stat()
        guard lstat(path, &link) == 0 else {
            return errno == ENOENT || errno == ENOTDIR ? .notSession : .unknown
        }
        if resolve(path, roots: roots) != nil { return .session }
        // The entry exists but did not resolve to a session file: plainly not one when its
        // target is gone or is not a regular file under the roots; unknown when the lookup
        // itself failed.
        guard let target = resolved(path) else {
            return errno == ENOENT || errno == ENOTDIR ? .notSession : .unknown
        }
        var info = stat()
        guard stat(target, &info) == 0 else {
            return errno == ENOENT || errno == ENOTDIR ? .notSession : .unknown
        }
        return .notSession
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
}
