import CryptoKit
import Foundation
import KvotarCore

/// The Codex OAuth credential read from `~/.codex/auth.json` (Baseline §8.2, §5.2).
public struct CodexCredential: Sendable, Equatable {
    public let accessToken: String
    /// `tokens.account_id` — sent as `ChatGPT-Account-Id` when present (Baseline §8.2).
    public let accountId: String?

    public init(accessToken: String, accountId: String? = nil) {
        self.accessToken = accessToken
        self.accountId = accountId
    }
}

/// What the Codex sign-in file looks like right now (decision record 0006). The adapter reads it
/// around every poll to decide whether the app-server child is out of date. Nothing here is
/// stored or logged.
public struct CodexSignInFile: Sendable, Equatable {

    public enum Status: Sendable, Equatable {
        /// No file. With an answering app-server this is the "account not identified" mode: Codex
        /// keeps its sign-in somewhere Kvotar does not read.
        case absent
        /// The file is there and could not be opened.
        case unreadable
        /// The file was read and is not a sign-in file Kvotar understands.
        case malformed
        /// A readable sign-in file. `workspaceId` is `tokens.account_id`, nil when the file has
        /// none (for example a file that holds no ChatGPT sign-in).
        case present(workspaceId: String?)
    }

    /// Whether two reads saw the same file. A hash of the bytes, because a replacement can keep
    /// the size and the modification time. Held in memory only; it is not the account key.
    public enum Fingerprint: Sendable, Equatable {
        case absent
        case unreadable
        case contents(Data)
    }

    public let status: Status
    public let fingerprint: Fingerprint

    public init(status: Status, fingerprint: Fingerprint) {
        self.status = status
        self.fingerprint = fingerprint
    }

    public static let absent = CodexSignInFile(status: .absent, fingerprint: .absent)
    public static let unreadable = CodexSignInFile(status: .unreadable, fingerprint: .unreadable)
}

/// Where the sign-in file is on disk, as `stat` sees it. There is one only when the sign-in path
/// is a regular file (`lstat`: not a link) inside a Codex home folder that is not a link either;
/// otherwise there is no identity, so the reading gets no binding and no history request is
/// made. The identity is the file's device, inode, size, `mtime` and `ctime` (by `fstat` of the
/// descriptor its bytes were read from, and by `lstat` of the path, which must agree), plus the
/// home folder's device and inode only. The home folder's timestamps are not compared: Codex
/// writes other files there all the time. Taken from the read that supplies the history
/// request's token, compared again inside the write that accepts a reply; any difference, or an
/// identity that cannot be read at either end, discards the reply. `ctime` is set by the system
/// on every change and cannot be set back by user tools, so a rewrite in place, or a rename away
/// and back, is seen. Memory only: never stored, never logged.
public struct CodexSignInIdentity: Sendable, Equatable {
    public struct Node: Sendable, Equatable {
        let device: UInt64
        let inode: UInt64
        let size: Int64
        let modified: timespec
        let changed: timespec

        public static func == (a: Node, b: Node) -> Bool {
            a.device == b.device && a.inode == b.inode && a.size == b.size
                && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
                && a.changed.tv_sec == b.changed.tv_sec && a.changed.tv_nsec == b.changed.tv_nsec
        }

        init(_ s: stat) {
            device = UInt64(bitPattern: Int64(s.st_dev))
            inode = UInt64(s.st_ino)
            size = Int64(s.st_size)
            modified = s.st_mtimespec
            changed = s.st_ctimespec
        }
    }

    /// The Codex home folder's device and inode (`lstat`).
    let homeDevice: UInt64
    let homeInode: UInt64
    /// The sign-in file (`fstat` at the read, `lstat` of the path at the check).
    let file: Node

    /// The identity from the home folder's and the path's `lstat`, and the file's own `stat`
    /// (the descriptor's at a read, the path's at a check); `nil` unless the home folder is a
    /// folder, the path a regular file, and the path the very file described.
    static func make(home: stat, path: stat, file: stat) -> CodexSignInIdentity? {
        guard home.st_mode & S_IFMT == S_IFDIR, path.st_mode & S_IFMT == S_IFREG,
              file.st_mode & S_IFMT == S_IFREG else { return nil }
        let pathNode = Node(path), fileNode = Node(file)
        guard pathNode == fileNode else { return nil }
        return CodexSignInIdentity(homeDevice: UInt64(bitPattern: Int64(home.st_dev)),
                                   homeInode: UInt64(home.st_ino), file: fileNode)
    }
}

/// One read of the sign-in file: its state, the credential it holds and where it was on disk,
/// all from the same bytes and the same descriptor.
public struct CodexSignInRead: Sendable {
    public let file: CodexSignInFile
    public let credential: CodexCredential?
    /// `nil` when the file is absent or its identity could not be read.
    public let identity: CodexSignInIdentity?

    public init(file: CodexSignInFile, credential: CodexCredential?,
                identity: CodexSignInIdentity? = nil) {
        self.file = file
        self.credential = credential
        self.identity = identity
    }
}

/// Supplies the current Codex OAuth credential. Injected so tests can feed a fixed value (or nil)
/// without touching the filesystem (PATTERNS.md §Testing — inject mock conformances).
///
/// Read-only posture: an implementation must never write `auth.json` or attempt to refresh (§5.2,
/// CLAUDE.md absolute rules).
public protocol CodexTokenProvider: Sendable {
    /// Returns the current credential, or `nil` when the credential is genuinely **not there**.
    /// A failure to *attempt* the read must throw `AccountAdapterError.credentialUnreadable`
    /// instead of returning `nil` (STEP_117 / REV-71 §3.2) — `nil` is what the caller turns into
    /// `setupRequired`, which the app reads as "this tool was never set up". A file that was read
    /// and makes no sense throws the same error: it is there, so it is not "never set up".
    /// Must fail silently — never present a dialog.
    func credential() throws -> CodexCredential?

    /// The sign-in file's state and fingerprint. A passive read, like `credential()`; never throws.
    func signInFile() -> CodexSignInFile

    /// The state, the credential and the identity from one read. Never throws.
    func signInRead() -> CodexSignInRead

    /// The identity as it is now, by `lstat` alone, with no read of the file; `nil` when it
    /// cannot be read (an absent file included) or the path or the home folder is a link.
    func identityNow() -> CodexSignInIdentity?
}

extension CodexTokenProvider {
    /// For providers with no file on disk (test doubles): the state and the credential, and no
    /// identity, so nothing that needs one is ever accepted.
    public func signInRead() -> CodexSignInRead {
        let file = signInFile()
        return CodexSignInRead(file: file, credential: try? credential(), identity: nil)
    }

    public func identityNow() -> CodexSignInIdentity? { nil }
}

/// Production `CodexTokenProvider`: a passive read of `~/.codex/auth.json` (Baseline §8.2).
///
/// Reads only `tokens.access_token` and `tokens.account_id`. `tokens.refresh_token` is
/// deliberately not modeled in the decoded shape — this type never refreshes and never writes the
/// file (CLAUDE.md absolute rules).
///
/// **Absent is not the same as unreadable (STEP_117 / REV-71 §3.2).** `Data(contentsOf:)` used to
/// swallow every failure into `nil`, so on 2026-08-17 — when the process had no free file
/// descriptors left — "I could not open this file" was reported as "Codex is not signed in" on a
/// machine where it was. Only `NSFileNoSuchFileError` now means absent; every other read failure
/// (permissions, `EMFILE`, I/O) throws `credentialUnreadable` and lands on the idle path.
///
/// **Malformed is not absent either.** A file that is not JSON, or whose `tokens` object has no
/// access token, used to read as "not signed in". It now reads as a file Kvotar could not use:
/// with a working app-server that must be a failed poll, not the "account not identified" mode,
/// because without the file the child's workspace cannot be checked. A file with no `tokens`
/// object at all is a valid file that holds no ChatGPT sign-in, and still means "not there".
public struct CodexAuthFileReader: CodexTokenProvider {

    /// Default path (Baseline §5.3). Overridable for tests.
    public static func defaultPath() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/auth.json", isDirectory: false)
    }

    private let path: URL

    public init(path: URL? = nil) {
        self.path = path ?? Self.defaultPath()
    }

    public func credential() throws -> CodexCredential? {
        let read = read()
        switch read.file.status {
        case .absent:
            Logger.info("Codex auth.json not present", component: .codexAccountAdapter)
            return nil
        case .unreadable:
            throw AccountAdapterError.credentialUnreadable("auth.json unreadable")
        case .malformed:
            throw AccountAdapterError.credentialUnreadable("auth.json malformed")
        case .present:
            return read.credential
        }
    }

    public func signInFile() -> CodexSignInFile {
        read().file
    }

    public func signInRead() -> CodexSignInRead {
        let result = read()
        return CodexSignInRead(file: result.file, credential: result.credential,
                               identity: result.identity)
    }

    public func identityNow() -> CodexSignInIdentity? {
        var home = stat(), link = stat()
        guard lstat(path.deletingLastPathComponent().path, &home) == 0,
              lstat(path.path, &link) == 0 else { return nil }
        return CodexSignInIdentity.make(home: home, path: link, file: link)
    }

    /// One read of the file gives every answer, so the state, the credential and the identity
    /// always describe the same bytes. The file is opened once; its descriptor's `fstat` is the
    /// identity of the bytes read, and the home folder and the path are `lstat`ed beside it.
    private func read() -> (file: CodexSignInFile, credential: CodexCredential?,
                            identity: CodexSignInIdentity?) {
        let descriptor = open(path.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR { return (.absent, nil, nil) }
            Logger.warning("Codex auth.json could not be read",
                           component: .codexAccountAdapter, metadata: ["errno": "\(code)"])
            return (.unreadable, nil, nil)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var opened = stat()
        let described = fstat(descriptor, &opened) == 0
        let data: Data
        do {
            data = try handle.readToEnd() ?? Data()
        } catch {
            Logger.warning("Codex auth.json could not be read",
                           component: .codexAccountAdapter, metadata: ["error": "\(error)"])
            return (.unreadable, nil, nil)
        }
        var home = stat(), link = stat()
        let identity: CodexSignInIdentity? =
            described && lstat(path.deletingLastPathComponent().path, &home) == 0
                && lstat(path.path, &link) == 0
            ? CodexSignInIdentity.make(home: home, path: link, file: opened)
            : nil
        let (file, credential) = Self.parse(data)
        return (file, credential, identity)
    }

    private static func parse(_ data: Data) -> (CodexSignInFile, CodexCredential?) {
        let fingerprint = CodexSignInFile.Fingerprint.contents(Data(SHA256.hash(data: data)))

        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            Logger.warning("Codex auth.json is not a JSON object", component: .codexAccountAdapter)
            return (CodexSignInFile(status: .malformed, fingerprint: fingerprint), nil)
        }
        // No `tokens` object: a valid file with no ChatGPT sign-in in it.
        guard let rawTokens = object["tokens"], !(rawTokens is NSNull) else {
            return (CodexSignInFile(status: .present(workspaceId: nil), fingerprint: fingerprint), nil)
        }
        guard let tokens = rawTokens as? [String: Any],
              let accessToken = tokens["access_token"] as? String else {
            Logger.warning("Codex auth.json has no usable access token",
                           component: .codexAccountAdapter)
            return (CodexSignInFile(status: .malformed, fingerprint: fingerprint), nil)
        }
        let accountId = tokens["account_id"] as? String
        return (CodexSignInFile(status: .present(workspaceId: accountId), fingerprint: fingerprint),
                CodexCredential(accessToken: accessToken, accountId: accountId))
    }
}
