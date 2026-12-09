import Foundation

/// What one read of a worktree's `.git` pointer file found
/// ([local usage](docs/spec/local-usage.md#worktrees)): the repository folder it names, as text,
/// and the pointer file's own modification and status-change times. A root is given only to a
/// request made at or after both times, so a worktree created later at a reused temp path cannot
/// claim work done before it existed.
public struct WorktreePointerObservation: Sendable, Equatable {
    /// The folder before `/.git/worktrees/<id>`. Never opened, checked or listed.
    public let root: String
    public let modifiedAt: Date
    public let changedAt: Date

    public init(root: String, modifiedAt: Date, changedAt: Date) {
        self.root = root
        self.modifiedAt = modifiedAt
        self.changedAt = changedAt
    }

    /// True when the pointer file was last written no later than `requestAt`.
    public func predates(_ requestAt: Date) -> Bool {
        modifiedAt <= requestAt && changedAt <= requestAt
    }
}

/// The few file calls the pointer reader makes, so a test can record every one of them. The real
/// one wraps the system calls; nothing else in Kvotar uses it.
public protocol WorktreePointerFileSystem: Sendable {
    /// Opens a directory by absolute path without following a final symbolic link.
    func openDirectory(_ path: String) -> Int32?
    /// Opens `name`, one path component, relative to the directory `directory`.
    func openAt(_ directory: Int32, _ name: String, flags: Int32) -> Int32?
    func status(_ descriptor: Int32) -> WorktreePointerFileStatus?
    /// One read of at most `maxBytes`.
    func read(_ descriptor: Int32, maxBytes: Int) -> Data?
    func close(_ descriptor: Int32)
}

/// The parts of `fstat` the reader checks.
public struct WorktreePointerFileStatus: Sendable, Equatable {
    public let isRegularFile: Bool
    public let ownerId: UInt32
    public let linkCount: Int
    public let size: Int
    public let modifiedAt: Date
    public let changedAt: Date

    public init(isRegularFile: Bool, ownerId: UInt32, linkCount: Int, size: Int,
                modifiedAt: Date, changedAt: Date) {
        self.isRegularFile = isRegularFile
        self.ownerId = ownerId
        self.linkCount = linkCount
        self.size = size
        self.modifiedAt = modifiedAt
        self.changedAt = changedAt
    }
}

/// The system calls behind `WorktreePointerFileSystem`. Every open is read-only and never follows
/// a symbolic link in the component it opens.
public struct SystemWorktreePointerFileSystem: WorktreePointerFileSystem {
    public init() {}

    public func openDirectory(_ path: String) -> Int32? {
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        return fd >= 0 ? fd : nil
    }

    public func openAt(_ directory: Int32, _ name: String, flags: Int32) -> Int32? {
        let fd = Darwin.openat(directory, name, flags | O_CLOEXEC)
        return fd >= 0 ? fd : nil
    }

    public func status(_ descriptor: Int32) -> WorktreePointerFileStatus? {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return nil }
        func date(_ t: timespec) -> Date {
            Date(timeIntervalSince1970: TimeInterval(t.tv_sec) + TimeInterval(t.tv_nsec) / 1e9)
        }
        return WorktreePointerFileStatus(
            isRegularFile: (info.st_mode & S_IFMT) == S_IFREG,
            ownerId: info.st_uid,
            linkCount: Int(info.st_nlink),
            size: Int(info.st_size),
            modifiedAt: date(info.st_mtimespec),
            changedAt: date(info.st_ctimespec))
    }

    public func read(_ descriptor: Int32, maxBytes: Int) -> Data? {
        var buffer = [UInt8](repeating: 0, count: maxBytes)
        let count = Darwin.read(descriptor, &buffer, maxBytes)
        guard count >= 0 else { return nil }
        return Data(buffer[0..<count])
    }

    public func close(_ descriptor: Int32) {
        _ = Darwin.close(descriptor)
    }
}

/// Reads the `.git` file at the top of one worktree folder inside the temp tree, and nothing else
/// ([local usage](docs/spec/local-usage.md#worktrees)).
///
/// The folder is checked as text before any file call: absolute, already normalised, strictly
/// inside the allowed root (`/private/tmp`; `/tmp/…` is the same folder spelt through its link),
/// no empty, `.` or `..` component, no NUL. Then the allowed root is opened as a directory, each
/// component below it is opened as a directory without following a link, and `.git` is opened in
/// the last one without following a link and without blocking. The file must be a regular file of
/// this user with one link and at most 4096 bytes. It is read once and must be exactly one line,
/// `gitdir: <abs>/.git/worktrees/<id>`; the answer is `<abs>`, as text. That folder (usually under
/// `~/Documents`, where any access raises a macOS prompt) is never opened, checked or listed, and
/// no path is logged.
public struct WorktreePointer: Sendable {
    public static let maxPointerBytes = 4096

    let allowedRoot: String
    let aliases: [String]
    let fileSystem: any WorktreePointerFileSystem
    let userId: UInt32

    /// `allowedRoot` and `aliases` exist for tests; the app uses the defaults.
    public init(allowedRoot: String = "/private/tmp", aliases: [String] = ["/tmp"],
                fileSystem: any WorktreePointerFileSystem = SystemWorktreePointerFileSystem(),
                userId: UInt32 = getuid()) {
        self.allowedRoot = allowedRoot
        self.aliases = aliases
        self.fileSystem = fileSystem
        self.userId = userId
    }

    /// The components of `folder` below the allowed root when the folder passes the text checks;
    /// nil otherwise. Makes no file call.
    public func components(of folder: String) -> [String]? {
        guard !folder.utf8.contains(0), folder.hasPrefix("/") else { return nil }
        var path = folder
        for alias in aliases where path.hasPrefix(alias + "/") {
            path = allowedRoot + path.dropFirst(alias.count)
            break
        }
        guard path.hasPrefix(allowedRoot + "/") else { return nil }
        let rest = path.dropFirst(allowedRoot.count + 1)
        let parts = rest.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty,
              !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return parts
    }

    /// True when `folder` is one the reader would look in.
    public func accepts(_ folder: String) -> Bool { components(of: folder) != nil }

    /// The repository named by `folder/.git`, with the pointer file's times; nil for anything
    /// that is not exactly a linked-worktree pointer.
    public func read(folder: String) -> WorktreePointerObservation? {
        guard let parts = components(of: folder) else { return nil }
        guard var directory = fileSystem.openDirectory(allowedRoot) else { return nil }
        defer { fileSystem.close(directory) }
        for part in parts {
            guard let next = fileSystem.openAt(directory, part,
                                               flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            else { return nil }
            fileSystem.close(directory)
            directory = next
        }
        guard let file = fileSystem.openAt(directory, ".git",
                                           flags: O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        else { return nil }
        defer { fileSystem.close(file) }
        guard let info = fileSystem.status(file), info.isRegularFile, info.ownerId == userId,
              info.linkCount == 1, info.size <= Self.maxPointerBytes,
              let data = fileSystem.read(file, maxBytes: Self.maxPointerBytes + 1),
              data.count <= Self.maxPointerBytes,
              let root = Self.repositoryRoot(fromPointer: data) else { return nil }
        return WorktreePointerObservation(root: root, modifiedAt: info.modifiedAt,
                                          changedAt: info.changedAt)
    }

    /// The repository folder a pointer file's bytes name, or nil. Accepts exactly one line
    /// `gitdir: <abs>` with at most one trailing newline, where `<abs>` is absolute, normalised and
    /// ends in `/.git/worktrees/<id>`; a submodule (`/modules/`), a bare repository, a relative
    /// path or a result that is not a project is refused.
    static func repositoryRoot(fromPointer data: Data) -> String? {
        guard !data.contains(0), var text = String(data: data, encoding: .utf8) else { return nil }
        if text.hasSuffix("\n") { text.removeLast() }
        let prefix = "gitdir: "
        guard text.hasPrefix(prefix), !text.contains(where: \.isNewline) else { return nil }
        let target = String(text.dropFirst(prefix.count))
        guard target.hasPrefix("/") else { return nil }
        let parts = target.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 4,
              !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0 == "modules" }),
              parts[parts.count - 3] == ".git", parts[parts.count - 2] == "worktrees"
        else { return nil }
        let root = "/" + parts.dropLast(3).joined(separator: "/")
        guard !ProjectGrouping.isNonProject(root) else { return nil }
        return root
    }
}

/// The one rule both local adapters use to give a live request its repository
/// ([local usage](docs/spec/local-usage.md#worktrees)). Each adapter owns its own copy; nothing is
/// shared between the two.
///
/// A request is live when it carries its own time `t` and `now − 15 min ≤ t ≤ now`. Only a live
/// request in a folder the reader accepts can cause a read, and only one read per
/// (session, folder) per app run: the answer, nil included, is kept with the pointer's times.
/// The root is given when the pointer predates the request.
public struct WorktreeRootCache: Sendable {
    public static let liveWindow: TimeInterval = 15 * 60

    private struct Key: Hashable {
        let session: String
        let folder: String
    }

    private let pointer: WorktreePointer
    private let readPointer: @Sendable (String) -> WorktreePointerObservation?
    private var answers: [Key: WorktreePointerObservation?] = [:]

    public init(pointer: WorktreePointer = WorktreePointer()) {
        self.pointer = pointer
        self.readPointer = { [pointer] in pointer.read(folder: $0) }
    }

    /// For tests: `read` stands in for the pointer read; `pointer` still decides which folders
    /// are looked in.
    public init(pointer: WorktreePointer = WorktreePointer(),
                read: @escaping @Sendable (String) -> WorktreePointerObservation?) {
        self.pointer = pointer
        self.readPointer = read
    }

    /// True when `t` is a live request time at `now`.
    public static func isLive(_ t: Date?, now: Date) -> Bool {
        guard let t else { return false }
        return t <= now && now.timeIntervalSince(t) <= liveWindow
    }

    /// The repository for one request, or nil. `mayRead` is asked only when a read would happen;
    /// returning false skips the read without remembering an answer.
    public mutating func root(session: String, folder: String?, requestAt: Date?, now: Date,
                              mayRead: () -> Bool = { true }) -> String? {
        guard let folder, let requestAt, Self.isLive(requestAt, now: now),
              pointer.accepts(folder) else { return nil }
        let key = Key(session: session, folder: folder)
        let observation: WorktreePointerObservation?
        if let known = answers[key] {
            observation = known
        } else {
            guard mayRead() else { return nil }
            observation = readPointer(folder)
            answers[key] = .some(observation)
        }
        guard let observation, observation.predates(requestAt) else { return nil }
        return observation.root
    }

    /// Forgets every answer kept for `session`, for a session file that started again.
    public mutating func forget(session: String) {
        answers = answers.filter { $0.key.session != session }
    }
}
