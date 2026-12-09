import XCTest
@testable import KvotarCore

/// The worktree pointer reader and the shared live rule
/// ([local usage](docs/spec/local-usage.md#worktrees)). The recording fake proves which file calls
/// are made; the real-file tests build fixtures in a private temp folder that stands in for
/// `/private/tmp`.
final class WorktreePointerTests: XCTestCase {

    // MARK: - Recording fake

    /// Records every call; serves directories for the names in `directories` and one `.git` file.
    final class RecordingFileSystem: WorktreePointerFileSystem, @unchecked Sendable {
        private let lock = NSLock()
        private var _calls: [String] = []
        var calls: [String] { lock.withLock { _calls } }
        let pointer: Data
        let status: WorktreePointerFileStatus
        private var next: Int32 = 10

        init(pointer: String, status: WorktreePointerFileStatus? = nil) {
            self.pointer = Data(pointer.utf8)
            self.status = status ?? WorktreePointerFileStatus(
                isRegularFile: true, ownerId: 501, linkCount: 1, size: pointer.utf8.count,
                modifiedAt: Date(timeIntervalSince1970: 1_000),
                changedAt: Date(timeIntervalSince1970: 1_000))
        }

        private func record(_ call: String) -> Int32 {
            lock.withLock { _calls.append(call); next += 1; return next }
        }

        func openDirectory(_ path: String) -> Int32? { record("openDirectory \(path)") }
        func openAt(_ directory: Int32, _ name: String, flags: Int32) -> Int32? {
            record("openAt \(name)")
        }
        func status(_ descriptor: Int32) -> WorktreePointerFileStatus? {
            _ = record("status"); return status
        }
        func read(_ descriptor: Int32, maxBytes: Int) -> Data? {
            _ = record("read \(maxBytes)"); return pointer
        }
        func close(_ descriptor: Int32) { _ = record("close") }
    }

    private func pointer(_ fs: RecordingFileSystem) -> WorktreePointer {
        WorktreePointer(fileSystem: fs, userId: 501)
    }

    func testTheReaderTouchesOnlyTheRootEachFolderComponentAndGit() {
        // The target is spelt under ~/Documents: it is returned as text and never touched.
        let fs = RecordingFileSystem(
            pointer: "gitdir: /Users/x/Documents/repo/.git/worktrees/item-12\n")
        let found = pointer(fs).read(folder: "/private/tmp/kvotar-factory/item-12")
        XCTAssertEqual(found?.root, "/Users/x/Documents/repo")
        XCTAssertEqual(fs.calls, [
            "openDirectory /private/tmp",
            "openAt kvotar-factory", "close",
            "openAt item-12", "close",
            "openAt .git", "status", "read 4097", "close", "close",
        ])
        XCTAssertFalse(fs.calls.contains(where: { $0.contains("Users") || $0.contains("Documents") }))
    }

    func testSlashTmpIsReadThroughPrivateTmp() {
        let fs = RecordingFileSystem(pointer: "gitdir: /Users/x/r/.git/worktrees/a")
        XCTAssertEqual(pointer(fs).read(folder: "/tmp/a")?.root, "/Users/x/r")
        XCTAssertEqual(fs.calls.first, "openDirectory /private/tmp")
    }

    func testUnsafeFoldersAreRejectedBeforeAnyFileCall() {
        for folder in ["/Users/x/Documents/repo", "/tmp/../Users/x", "/private/tmp/a/../../Users",
                       "/private/tmp//a", "/private/tmp/a/", "/private/tmp/./a", "relative/a",
                       "tmp/a", "/private/tmp", "/private/tmpx/a", "/tmpx/a", "/private/tmp/a\0b",
                       "/var/folders/ab/T/a", ""] {
            let fs = RecordingFileSystem(pointer: "gitdir: /Users/x/r/.git/worktrees/a")
            XCTAssertNil(pointer(fs).read(folder: folder), folder)
            XCTAssertEqual(fs.calls, [], folder)
        }
    }

    func testThePointerFileMustBeThisUsersSingleLinkedSmallRegularFile() {
        let text = "gitdir: /Users/x/r/.git/worktrees/a\n"
        func status(regular: Bool = true, owner: UInt32 = 501, links: Int = 1,
                    size: Int = 40) -> WorktreePointerFileStatus {
            WorktreePointerFileStatus(isRegularFile: regular, ownerId: owner, linkCount: links,
                                      size: size, modifiedAt: .distantPast, changedAt: .distantPast)
        }
        for (name, bad) in [("other owner", status(owner: 502)), ("hard link", status(links: 2)),
                            ("not regular", status(regular: false)), ("too big", status(size: 4097))] {
            let fs = RecordingFileSystem(pointer: text, status: bad)
            XCTAssertNil(pointer(fs).read(folder: "/private/tmp/a"), name)
            XCTAssertFalse(fs.calls.contains(where: { $0.hasPrefix("read") }), name)
        }
    }

    func testOnlyAnExactLinkedWorktreeLineIsAccepted() {
        let good = "gitdir: /Users/x/r/.git/worktrees/a"
        XCTAssertEqual(WorktreePointer.repositoryRoot(fromPointer: Data(good.utf8)), "/Users/x/r")
        XCTAssertEqual(WorktreePointer.repositoryRoot(fromPointer: Data((good + "\n").utf8)),
                       "/Users/x/r")
        for bad in [good + "\n\n", good + "\nsecond line", "gitdir: ../r/.git/worktrees/a",
                    "gitdir: r/.git/worktrees/a",
                    "gitdir: /Users/x/r/.git/modules/sub",
                    "gitdir: /Users/x/r/.git/modules/sub/.git/worktrees/a",
                    "gitdir: /Users/x/r.git/worktrees/a",
                    "gitdir: /Users/x/r/worktrees/a",
                    "gitdir: /Users/x/r/.git/worktrees/",
                    "gitdir: /Users/x/r/.git/worktrees/a/b",
                    "gitdir: /Users/x/r//.git/worktrees/a",
                    "gitdir: /Users/x/../r/.git/worktrees/a",
                    "gitdir:/Users/x/r/.git/worktrees/a", "GITDIR: /Users/x/r/.git/worktrees/a",
                    "gitdir: /private/tmp/r/.git/worktrees/a", "gitdir: /Users/x/.git/worktrees/a",
                    "gitdir: /Users/x/r/.git/worktrees/a\r", "", "garbage"] {
            XCTAssertNil(WorktreePointer.repositoryRoot(fromPointer: Data(bad.utf8)), bad)
        }
        XCTAssertNil(WorktreePointer.repositoryRoot(fromPointer: Data([0x67, 0x00, 0x0A])))
        XCTAssertNil(WorktreePointer.repositoryRoot(fromPointer: Data([0xFF, 0xFE])))
    }

    // MARK: - Real files

    private var base: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("wt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    private var realPointer: WorktreePointer {
        WorktreePointer(allowedRoot: base.path, aliases: [])
    }

    private func makeWorktree(_ name: String, pointer: String) throws -> String {
        let folder = base.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(pointer.utf8).write(to: folder.appendingPathComponent(".git"))
        return folder.path
    }

    func testARealPointerFileIsRead() throws {
        let folder = try makeWorktree("item", pointer: "gitdir: /Users/x/r/.git/worktrees/item\n")
        let found = try XCTUnwrap(realPointer.read(folder: folder))
        XCTAssertEqual(found.root, "/Users/x/r")
        XCTAssertLessThanOrEqual(found.modifiedAt, Date())
        // A nested folder is reached component by component.
        let nested = try makeWorktree("a/b", pointer: "gitdir: /Users/x/s/.git/worktrees/b")
        XCTAssertEqual(realPointer.read(folder: nested)?.root, "/Users/x/s")
    }

    func testAGitDirectoryIsRefused() throws {
        let folder = base.appendingPathComponent("plain/.git", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertNil(realPointer.read(folder: base.appendingPathComponent("plain").path))
    }

    func testAnOversizedPointerIsRefused() throws {
        let folder = try makeWorktree(
            "big", pointer: "gitdir: /Users/x/r/.git/worktrees/" + String(repeating: "a", count: 5000))
        XCTAssertNil(realPointer.read(folder: folder))
    }

    func testAHardLinkedPointerIsRefused() throws {
        let folder = try makeWorktree("linked", pointer: "gitdir: /Users/x/r/.git/worktrees/l")
        try FileManager.default.linkItem(atPath: folder + "/.git", toPath: base.path + "/other-link")
        XCTAssertNil(realPointer.read(folder: folder))
    }

    func testASymlinkedGitFileIsRefused() throws {
        let target = try makeWorktree("target", pointer: "gitdir: /Users/x/r/.git/worktrees/t")
        let folder = base.appendingPathComponent("viaLink", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: folder.path + "/.git",
                                                   withDestinationPath: target + "/.git")
        XCTAssertNil(realPointer.read(folder: folder.path))
    }

    func testASymlinkedIntermediateFolderIsRefused() throws {
        _ = try makeWorktree("real/wt", pointer: "gitdir: /Users/x/r/.git/worktrees/wt")
        try FileManager.default.createSymbolicLink(atPath: base.path + "/alias",
                                                   withDestinationPath: base.path + "/real")
        XCTAssertNil(realPointer.read(folder: base.path + "/alias/wt"))
        XCTAssertEqual(realPointer.read(folder: base.path + "/real/wt")?.root, "/Users/x/r")
    }

    func testAFIFOIsRefusedPromptly() throws {
        let folder = base.appendingPathComponent("fifo", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertEqual(mkfifo(folder.path + "/.git", 0o600), 0)
        let started = Date()
        XCTAssertNil(realPointer.read(folder: folder.path))
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
    }

    func testAMissingFolderIsNil() {
        XCTAssertNil(realPointer.read(folder: base.path + "/nope"))
    }

    // MARK: - The shared live rule

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var _value = 0
        var value: Int { lock.withLock { _value } }
        func bump() { lock.withLock { _value += 1 } }
    }

    private let now = Date(timeIntervalSince1970: 2_000_000)
    private static func observation(at t: Date) -> WorktreePointerObservation {
        WorktreePointerObservation(root: "/Users/x/r", modifiedAt: t, changedAt: t)
    }

    func testTheLiveWindowHasInclusiveEdges() {
        let counter = Counter()
        let made = now.addingTimeInterval(-3_600)
        var cache = WorktreeRootCache(read: { _ in counter.bump(); return Self.observation(at: made) })
        XCTAssertEqual(cache.root(session: "s", folder: "/private/tmp/a",
                                  requestAt: now.addingTimeInterval(-900), now: now), "/Users/x/r")
        XCTAssertEqual(cache.root(session: "s", folder: "/private/tmp/a", requestAt: now, now: now),
                       "/Users/x/r")
        XCTAssertNil(cache.root(session: "t", folder: "/private/tmp/a",
                                requestAt: now.addingTimeInterval(-900.001), now: now))
        XCTAssertNil(cache.root(session: "t", folder: "/private/tmp/a",
                                requestAt: now.addingTimeInterval(0.001), now: now))
        XCTAssertNil(cache.root(session: "t", folder: "/private/tmp/a", requestAt: nil, now: now))
        XCTAssertEqual(counter.value, 1, "only session s was read")
    }

    func testAFolderOutsideTheTempTreeIsNeverRead() {
        let counter = Counter()
        var cache = WorktreeRootCache(read: { _ in counter.bump(); return nil })
        XCTAssertNil(cache.root(session: "s", folder: "/Users/x/Documents/r", requestAt: now, now: now))
        XCTAssertNil(cache.root(session: "s", folder: nil, requestAt: now, now: now))
        XCTAssertEqual(counter.value, 0)
    }

    func testANilAnswerIsKeptAndTheKeyIsSessionAndFolder() {
        let counter = Counter()
        var cache = WorktreeRootCache(read: { _ in counter.bump(); return nil })
        for _ in 0..<3 {
            XCTAssertNil(cache.root(session: "s", folder: "/private/tmp/a", requestAt: now, now: now))
        }
        XCTAssertEqual(counter.value, 1)
        _ = cache.root(session: "s", folder: "/private/tmp/b", requestAt: now, now: now)
        _ = cache.root(session: "t", folder: "/private/tmp/a", requestAt: now, now: now)
        XCTAssertEqual(counter.value, 3)
        cache.forget(session: "s")
        _ = cache.root(session: "s", folder: "/private/tmp/a", requestAt: now, now: now)
        _ = cache.root(session: "t", folder: "/private/tmp/a", requestAt: now, now: now)
        XCTAssertEqual(counter.value, 4)
    }

    func testAPointerNewerThanTheRequestGivesNoRootButIsKept() {
        let counter = Counter()
        let made = now.addingTimeInterval(-60)
        var cache = WorktreeRootCache(read: { _ in counter.bump(); return Self.observation(at: made) })
        // A request a moment before the pointer was written: no root.
        XCTAssertNil(cache.root(session: "s", folder: "/private/tmp/a",
                                requestAt: made.addingTimeInterval(-0.001), now: now))
        // A later request uses the kept observation without another read.
        XCTAssertEqual(cache.root(session: "s", folder: "/private/tmp/a", requestAt: made, now: now),
                       "/Users/x/r")
        XCTAssertEqual(counter.value, 1)
    }

    func testMayReadFalseSkipsTheReadWithoutKeepingAnAnswer() {
        let counter = Counter()
        var cache = WorktreeRootCache(read: { _ in counter.bump(); return Self.observation(at: .distantPast) })
        XCTAssertNil(cache.root(session: "s", folder: "/private/tmp/a", requestAt: now, now: now,
                                mayRead: { false }))
        XCTAssertEqual(counter.value, 0)
        XCTAssertEqual(cache.root(session: "s", folder: "/private/tmp/a", requestAt: now, now: now),
                       "/Users/x/r")
        XCTAssertEqual(counter.value, 1)
    }
}
