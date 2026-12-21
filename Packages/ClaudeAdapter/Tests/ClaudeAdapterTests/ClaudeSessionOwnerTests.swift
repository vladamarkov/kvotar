import XCTest
import SQLite3
import KvotarCore
@testable import ClaudeAdapter

/// The owner of a Claude session (decision record 0006), from its file's `session-owner` lines:
/// the parser, the live and backfill paths of the adapter, and the one-time pass over past
/// files, each against a real store on temporary paths. Every id is made up.
final class ClaudeSessionOwnerTests: XCTestCase {

    private let accountA = "1a1a1a1a-0000-4000-8000-00000000a001"
    private let accountB = "2b2b2b2b-0000-4000-8000-00000000b002"
    private let organization = "0c0c0c0c-0000-4000-8000-00000000c003"
    private let parser = ClaudeJSONLParser()

    private var root: URL!
    private var dbPath: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-claude-owners-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("projects/proj", isDirectory: true),
            withIntermediateDirectories: true)
        dbPath = root.appendingPathComponent("kvotar.db").path
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var projects: URL { root.appendingPathComponent("projects") }

    private func key(_ account: String) -> AccountKey {
        ClaudeAccountAdapter.accountKey(accountUuid: account, organizationUuid: organization)!
    }

    private func ownerLine(_ account: String, session: String = "s1") -> String {
        #"{"type":"session-owner","accountUuid":"\#(account)","organizationUuid":"\#(organization)","sessionId":"\#(session)","via":"login"}"# + "\n"
    }

    private func tokenLine(_ request: String, session: String = "s1",
                           sidechain: Bool = false) -> String {
        #"{"type":"assistant","sessionId":"\#(session)","requestId":"\#(request)","timestamp":"2026-12-01T08:00:00.000Z","cwd":"/tmp/proj","isSidechain":\#(sidechain),"message":{"id":"m-\#(request)","model":"claude-sonnet-4-6","usage":{"input_tokens":100,"output_tokens":50,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}"# + "\n"
    }

    @discardableResult
    private func write(_ text: String, to relative: String) throws -> URL {
        let url = projects.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    // MARK: - Parser

    func testOwnerLineGivesTheKeyOfItsIds() throws {
        let owner = try XCTUnwrap(parser.parseSessionOwner(Data(ownerLine(accountA).utf8)))
        XCTAssertEqual(owner.sessionId, "s1")
        XCTAssertEqual(owner.account, key(accountA))
        let upper = #"{"type":"session-owner","accountUuid":"\#(accountA.uppercased())","organizationUuid":"\#(organization.uppercased())","sessionId":"s1"}"#
        XCTAssertEqual(parser.parseSessionOwner(Data(upper.utf8))?.account, key(accountA),
                       "the same account whichever case its ids are written in")
    }

    /// A missing, odd or non-UUID owner line is "no owner": nothing is returned and nothing
    /// fails; the token lines around it are read as before, untagged.
    func testOddOwnerLinesAreNoOwner() {
        let odd = [
            #"{"type":"session-owner","accountUuid":"\#(accountA)","sessionId":"s1"}"#,
            #"{"type":"session-owner","organizationUuid":"\#(organization)","sessionId":"s1"}"#,
            #"{"type":"session-owner","accountUuid":"not-a-uuid","organizationUuid":"\#(organization)","sessionId":"s1"}"#,
            #"{"type":"session-owner","accountUuid":"\#(accountA)","organizationUuid":"\#(organization)"}"#,
            #"{"type":"session-owner","accountUuid":"\#(accountA)","organizationUuid":"\#(organization)","sessionId":"  "}"#,
            #"{"type":"session-owner","accountUuid":7,"organizationUuid":{"id":1},"sessionId":"s1"}"#,
            #"{"type":"user","accountUuid":"\#(accountA)","organizationUuid":"\#(organization)","sessionId":"s1"}"#,
            #"{"type":"session-owner","#,
        ]
        for line in odd {
            XCTAssertNil(parser.parseSessionOwner(Data(line.utf8)), line)
        }
        var owners: [String: AccountKey] = [:]
        let blob = parser.parse(Data((odd.joined(separator: "\n") + "\n" + tokenLine("r1")).utf8),
                                owners: &owners)
        XCTAssertTrue(owners.isEmpty)
        XCTAssertEqual(blob.events.count, 1)
        XCTAssertNil(blob.events.first?.accountKey)
    }

    /// The owner line is decoded on its own shape: a field it does not use, of any type, does not
    /// reject it, and an owner field of the wrong type on a token line does not drop that line.
    func testOwnerLineAndTokenLineAreDecodedApart() {
        let owner = #"{"type":"session-owner","accountUuid":"\#(accountA)","organizationUuid":"\#(organization)","sessionId":"s1","isSidechain":"odd","message":7,"timestamp":{"x":1}}"#
        XCTAssertEqual(parser.parseSessionOwner(Data(owner.utf8))?.account, key(accountA))
        let token = #"{"type":"assistant","sessionId":"s1","requestId":"r1","accountUuid":7,"organizationUuid":{"id":1},"message":{"id":"m1","model":"claude-sonnet-4-6","usage":{"input_tokens":1,"output_tokens":1}}}"#
        var owners: [String: AccountKey] = [:]
        let blob = parser.parse(Data((owner + "\n" + token + "\n").utf8), owners: &owners)
        XCTAssertEqual(owners, ["s1": key(accountA)])
        XCTAssertEqual(blob.events.count, 1, "the token line is kept")
        XCTAssertEqual(blob.events.first?.accountKey, key(accountA))
    }

    /// Token lines before the first owner line stay untagged; those after it carry the owner.
    func testOwnerLineAfterTheFirstTokenLine() {
        var owners: [String: AccountKey] = [:]
        let blob = parser.parse(Data((tokenLine("r1") + ownerLine(accountA) + tokenLine("r2")).utf8),
                                owners: &owners)
        XCTAssertEqual(blob.events.map(\.accountKey), [nil, key(accountA)])
        XCTAssertEqual(owners, ["s1": key(accountA)])
    }

    /// A later owner line naming another account changes nothing: the session keeps its first.
    func testSecondOwnerLineNamingAnotherAccountKeepsTheFirst() {
        var owners: [String: AccountKey] = [:]
        let text = ownerLine(accountA) + tokenLine("r1") + ownerLine(accountB) + tokenLine("r2")
        let blob = parser.parse(Data(text.utf8), owners: &owners)
        XCTAssertEqual(blob.events.map(\.accountKey), [key(accountA), key(accountA)])
        XCTAssertEqual(owners, ["s1": key(accountA)])
    }

    /// The whole file is searched, past a line longer than the scan keeps whole; a transcript
    /// line that merely mentions the marker is not an owner line.
    func testWholeFileScanFindsOwnerLinesAnywhere() throws {
        let long = #"{"type":"user","sessionId":"s1","message":{"content":""#
            + String(repeating: "x", count: ClaudeJSONLParser.longLineLimit + 10) + #""}}"# + "\n"
        let mention = #"{"type":"user","sessionId":"s2","message":{"content":"session-owner \#(accountB)"}}"# + "\n"
        let file = try write(tokenLine("r1") + long + mention + ownerLine(accountA)
                             + ownerLine(accountB) + ownerLine(accountB, session: "s2"),
                             to: "proj/s1.jsonl")
        XCTAssertEqual(ClaudeJSONLParser.sessionOwners(inFileAtPath: file.path, roots: [projects]),
                       .owners(["s1": key(accountA), "s2": key(accountB)]))

        let none = try write(tokenLine("r9"), to: "proj/none.jsonl")
        XCTAssertEqual(ClaudeJSONLParser.sessionOwners(inFileAtPath: none.path, roots: [projects]), .owners([:]))
        XCTAssertEqual(ClaudeJSONLParser.sessionOwners(
            inFileAtPath: projects.appendingPathComponent("proj/gone.jsonl").path, roots: [projects]), .notOpened)
        struct ReadFailure: Error {}
        XCTAssertEqual(ClaudeJSONLParser.sessionOwners(
            inFileAtPath: file.path, roots: [projects], read: { _, _ in throw ReadFailure() }), .readFailed)
    }

    // MARK: - Reads stay under the root

    /// A subagent's parent is looked for only in the expected layout under the root, never
    /// outside it.
    func testSubagentParentIsOnlyTakenFromTheExpectedLayout() throws {
        XCTAssertEqual(ClaudeLocalAdapter.parentSessionFile(
            ofSubagentFile: projects.appendingPathComponent("proj/s1/subagents/a.jsonl").path,
            root: projects), projects.appendingPathComponent("proj/s1.jsonl").path,
            "named with the subagent file's own prefix")
        for odd in ["subagents/a.jsonl", "s1/subagents/a.jsonl", "proj/s1/other/a.jsonl",
                    "a/proj/s1/subagents/a.jsonl"] {
            XCTAssertNil(ClaudeLocalAdapter.parentSessionFile(
                ofSubagentFile: projects.appendingPathComponent(odd).path, root: projects), odd)
        }
        // A project folder that is a link to somewhere outside the root.
        let outside = root.appendingPathComponent("outside/s1/subagents", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: projects.appendingPathComponent("linked"),
            withDestinationURL: root.appendingPathComponent("outside"))
        XCTAssertNil(ClaudeLocalAdapter.parentSessionFile(
            ofSubagentFile: projects.appendingPathComponent("linked/s1/subagents/a.jsonl").path,
            root: projects))
    }

    /// One rule for a session file: a linked root and a link that stays inside the root are
    /// read by the watcher, the backfill, the pass and the owner scan alike, so the tokens they
    /// count have their owner; a link leaving the root and a special file are read by none.
    func testLinkedRootAndInsideLinksAreSessionFiles() async throws {
        try write(ownerLine(accountA) + tokenLine("r1"), to: "proj/s1.jsonl")
        try FileManager.default.createDirectory(
            at: projects.appendingPathComponent("other"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: projects.appendingPathComponent("other/s2.jsonl"),
            withDestinationURL: projects.appendingPathComponent("proj/s1.jsonl"))
        let outsideFile = root.appendingPathComponent("outside.jsonl")
        try Data((ownerLine(accountB, session: "s-out") + tokenLine("r9", session: "s-out")).utf8)
            .write(to: outsideFile)
        try FileManager.default.createSymbolicLink(
            at: projects.appendingPathComponent("proj/out.jsonl"), withDestinationURL: outsideFile)
        XCTAssertEqual(mkfifo(projects.appendingPathComponent("proj/fifo.jsonl").path, 0o600), 0)
        let linkedRoot = root.appendingPathComponent("linked-root")
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: projects)

        let store = try SQLiteStore(path: dbPath)
        let adapter = ClaudeLocalAdapter(root: linkedRoot)
        let backfill = await adapter.backfillEvents(since: .distantPast) {
            try? await store.backfillTokenEvents($0)
        }
        XCTAssertEqual(backfill.filesScanned, 2, "the file and the inside link")
        let found = OwnerBox()
        let summary = await adapter.sessionOwners { await found.add($0); return true }
        XCTAssertEqual(summary.filesScanned, 2)
        XCTAssertTrue(summary.complete)
        let owners = await found.owners
        XCTAssertEqual(owners, ["s1": key(accountA)], "nothing from outside the root")
        XCTAssertEqual(try sessionOwners(), ["s1": key(accountA).rawValue])
    }

    /// The pass and the scan read regular files only: a link to a file outside the root and a
    /// special file named like a session file are neither listed nor read.
    func testOnlyRegularFilesUnderTheRootAreRead() async throws {
        let outsideFile = root.appendingPathComponent("outside.jsonl")
        try Data(ownerLine(accountB, session: "s-out").utf8).write(to: outsideFile)
        let link = projects.appendingPathComponent("proj/link.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outsideFile)
        XCTAssertEqual(mkfifo(projects.appendingPathComponent("proj/fifo.jsonl").path, 0o600), 0)
        try write(ownerLine(accountA), to: "proj/s1.jsonl")

        XCTAssertEqual(ClaudeJSONLParser.sessionOwners(inFileAtPath: link.path, roots: [projects]),
                       .notOpened)
        let adapter = ClaudeLocalAdapter(root: projects)
        let found = OwnerBox()
        let summary = await adapter.sessionOwners { await found.add($0); return true }
        XCTAssertEqual(summary.filesScanned, 1, "only the regular file is listed")
        XCTAssertTrue(summary.complete)
        let owners = await found.owners
        XCTAssertEqual(owners, ["s1": key(accountA)])
    }

    /// A Claude file that cannot be read is not replaced by a readable file of the same name in
    /// another project: the pass stays open, and that other file gives only its own sessions.
    func testUnreadableFileIsNotReplacedBySameNameElsewhere() async throws {
        let locked = try write(ownerLine(accountA, session: "s1"), to: "proj/agent-x.jsonl")
        try write(ownerLine(accountB, session: "s2"), to: "other/agent-x.jsonl")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644],
                                                   ofItemAtPath: locked.path)
        }
        let adapter = ClaudeLocalAdapter(root: projects)
        let found = OwnerBox()
        let summary = await adapter.sessionOwners { await found.add($0); return true }
        XCTAssertEqual(summary.filesUnreadable, 1)
        XCTAssertFalse(summary.complete)
        XCTAssertEqual(summary.filesTagged, 1, "the other file is read once, as itself")
        let owners = await found.owners
        XCTAssertEqual(owners, ["s2": key(accountB)])
    }

    private actor OwnerBox {
        private(set) var owners: [String: AccountKey] = [:]
        func add(_ batch: [String: AccountKey]) { owners.merge(batch) { first, _ in first } }
    }

    // MARK: - Adapter and store

    /// The session gets its owner when the first tagged event arrives; its untagged events
    /// count under it too, once each.
    func testSessionGetsItsOwnerFromTheFirstTaggedEvent() async throws {
        try write(tokenLine("r1") + ownerLine(accountA) + tokenLine("r2"), to: "proj/s1.jsonl")
        let store = try SQLiteStore(path: dbPath)
        let adapter = ClaudeLocalAdapter(root: projects)
        _ = await adapter.backfillEvents(since: .distantPast) { try? await store.backfillTokenEvents($0) }
        XCTAssertEqual(try sessionOwners(), ["s1": key(accountA).rawValue])
        XCTAssertEqual(try eventCount(), 2)
    }

    /// A later owner line naming another account leaves the stored owner as it is.
    func testSecondOwnerLineLeavesTheStoredOwner() async throws {
        try write(ownerLine(accountA) + tokenLine("r1") + ownerLine(accountB) + tokenLine("r2"),
                  to: "proj/s1.jsonl")
        let store = try SQLiteStore(path: dbPath)
        let adapter = ClaudeLocalAdapter(root: projects)
        _ = await adapter.backfillEvents(since: .distantPast) { try? await store.backfillTokenEvents($0) }
        _ = await adapter.sessionOwners { (try? await store.setSessionOwners(tool: .claude, owners: $0)) != nil }
        XCTAssertEqual(try sessionOwners(), ["s1": key(accountA).rawValue])
    }

    /// A subagent's file has no owner line and its token lines carry the parent's session id,
    /// so its work falls under the parent session's stored owner: one session row, both events.
    /// On the live path its events carry the parent's owner, found in the parent's file.
    func testSubagentFileFallsUnderItsParentsOwner() async throws {
        try write(ownerLine(accountA) + tokenLine("r1"), to: "proj/s1.jsonl")
        let subagent = try write(tokenLine("r2", sidechain: true), to: "proj/s1/subagents/agent-a1.jsonl")
        let store = try SQLiteStore(path: dbPath)
        let adapter = ClaudeLocalAdapter(root: projects, debounceInterval: .milliseconds(50))
        _ = await adapter.backfillEvents(since: .distantPast) { try? await store.backfillTokenEvents($0) }
        XCTAssertEqual(try sessionOwners(), ["s1": key(accountA).rawValue])
        XCTAssertEqual(try eventCount(), 2)

        // Live, from a fresh adapter that has read neither file.
        let live = ClaudeLocalAdapter(root: projects, debounceInterval: .milliseconds(50))
        let collector = Collector()
        let events = Task { for await batch in live.tokenEvents { await collector.add(batch) } }
        defer { events.cancel() }
        await live.startWatching()
        try append(tokenLine("r3", sidechain: true), to: subagent)
        await live.flush()
        let delivered = await waitFor { await collector.events.count >= 1 }
        await live.stopWatching()
        XCTAssertTrue(delivered)
        let tagged = await collector.events.map(\.accountKey)
        XCTAssertEqual(tagged, [key(accountA)])
    }

    /// A subagent's new work found by the backfill, whose parent file is older than the sweep's
    /// cutoff and so not read by it: the session is stored with the parent's owner.
    func testBackfilledSubagentOfAnOldParentGetsTheParentsOwner() async throws {
        let parent = try write(ownerLine(accountB) + tokenLine("r1"), to: "proj/s1.jsonl")
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: parent.path)
        try write(tokenLine("r2", sidechain: true), to: "proj/s1/subagents/agent-a1.jsonl")
        let store = try SQLiteStore(path: dbPath)
        let adapter = ClaudeLocalAdapter(root: projects)
        let summary = await adapter.backfillEvents(since: Date(timeIntervalSince1970: 2_000_000)) {
            try? await store.backfillTokenEvents($0)
        }
        XCTAssertEqual(summary.filesScanned, 1, "only the subagent's file is new")
        XCTAssertEqual(try sessionOwners(), ["s1": key(accountB).rawValue])
    }

    /// A parent file that could not be read when its subagent was first written is read again
    /// at the subagent's next write, though the subagent's own file was read already.
    func testParentThatCouldNotBeReadIsTriedAgain() async throws {
        let parent = try write(ownerLine(accountA) + tokenLine("r1"), to: "proj/s1.jsonl")
        let subagent = try write(tokenLine("r2", sidechain: true),
                                 to: "proj/s1/subagents/agent-a1.jsonl")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: parent.path)
        let adapter = ClaudeLocalAdapter(root: projects, debounceInterval: .milliseconds(50))
        let collector = Collector()
        let events = Task { for await batch in adapter.tokenEvents { await collector.add(batch) } }
        defer { events.cancel() }
        await adapter.startWatching()
        try append(tokenLine("r3", sidechain: true), to: subagent)
        await adapter.flush()
        var delivered = await waitFor { await collector.events.count >= 1 }
        XCTAssertTrue(delivered)
        var tagged = await collector.events.map(\.accountKey)
        XCTAssertEqual(tagged, [nil], "the parent could not be read")

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: parent.path)
        try append(tokenLine("r4", sidechain: true), to: subagent)
        await adapter.flush()
        delivered = await waitFor { await collector.events.count >= 2 }
        await adapter.stopWatching()
        XCTAssertTrue(delivered)
        tagged = await collector.events.map(\.accountKey)
        XCTAssertEqual(tagged.last, key(accountA), "read again at the next write")
    }

    /// An appended line that names no session, in a file known to hold one session of B, is a
    /// write of B, not a write with no owner.
    func testLineWithNoSessionInAFileOfOneSessionIsThatSessionsWrite() async throws {
        let file = try write(ownerLine(accountB) + tokenLine("r1"), to: "proj/s1.jsonl")
        let adapter = ClaudeLocalAdapter(root: projects, debounceInterval: .milliseconds(50))
        let collector = Collector()
        let writes = Task { for await write in adapter.localWrites { await collector.add(write) } }
        defer { writes.cancel() }
        await adapter.startWatching()
        try append(#"{"type":"summary","summary":"x"}"# + "\n", to: file)
        await adapter.flush()
        let delivered = await waitFor { await collector.writes.count >= 1 }
        await adapter.stopWatching()
        XCTAssertTrue(delivered)
        let owners = await collector.writes.map(\.accountKey)
        XCTAssertEqual(owners, [key(accountB)])
    }

    /// A pass whose task is cancelled stops between files and is not complete.
    func testCancelledPassStopsBetweenFiles() async throws {
        try write(ownerLine(accountA), to: "proj/s1.jsonl")
        try write(ownerLine(accountB, session: "s2"), to: "proj/s2.jsonl")
        let adapter = ClaudeLocalAdapter(root: projects)
        final class Holder: @unchecked Sendable { var task: Task<SessionOwnerSummary, Never>? }
        let holder = Holder()
        holder.task = Task {
            // Let the handle be stored before the first file is read.
            try? await Task.sleep(nanoseconds: 50_000_000)
            return await adapter.sessionOwners(batchSize: 500, beforeRead: { _ in
                holder.task?.cancel()
            }) { _ in true }
        }
        let summary = await holder.task!.value
        XCTAssertTrue(summary.stopped)
        XCTAssertFalse(summary.complete)
        XCTAssertEqual(summary.filesScanned, 1, "stopped before the second file")
    }

    /// A file renamed inside the root while the pass runs was not read under its new name: the
    /// pass is not complete. A listed path that cannot be looked up keeps it open too.
    func testDoubtLeavesThePassIncomplete() async throws {
        try write(ownerLine(accountA), to: "proj/s1.jsonl")
        let adapter = ClaudeLocalAdapter(root: projects)
        let renamed = projects.appendingPathComponent("proj/s9.jsonl")
        let summary = await adapter.sessionOwners(batchSize: 500, beforeRead: { path in
            try? FileManager.default.moveItem(atPath: path, toPath: renamed.path)
        }) { _ in true }
        XCTAssertFalse(summary.complete, "renamed during the pass")

        try FileManager.default.removeItem(at: renamed)
        let locked = root.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data(ownerLine(accountB).utf8).write(to: locked.appendingPathComponent("x.jsonl"))
        try FileManager.default.createSymbolicLink(
            at: projects.appendingPathComponent("proj/l.jsonl"),
            withDestinationURL: locked.appendingPathComponent("x.jsonl"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                   ofItemAtPath: locked.path)
        }
        let lookup = await adapter.sessionOwners { _ in true }
        XCTAssertFalse(lookup.complete, "a path that could not be looked up")
    }

    /// A parent scanned first for its subagent keeps its own session: a later line with no
    /// session id in the parent is that session's write, its owner B.
    func testParentScannedForItsChildKeepsItsSession() async throws {
        let parent = try write(ownerLine(accountB) + tokenLine("r1"), to: "proj/s1.jsonl")
        let child = try write(tokenLine("r2", sidechain: true), to: "proj/s1/subagents/agent-a.jsonl")
        let adapter = ClaudeLocalAdapter(root: projects, debounceInterval: .milliseconds(50))
        let collector = Collector()
        let writes = Task { for await write in adapter.localWrites { await collector.add(write) } }
        defer { writes.cancel() }
        await adapter.startWatching()
        try append(tokenLine("r3", sidechain: true), to: child)
        await adapter.flush()
        var delivered = await waitFor { await collector.writes.count >= 1 }
        XCTAssertTrue(delivered)
        try append(#"{"type":"summary","summary":"x"}"# + "\n", to: parent)
        await adapter.flush()
        delivered = await waitFor { await collector.writes.count >= 2 }
        await adapter.stopWatching()
        XCTAssertTrue(delivered)
        let owners = await collector.writes.map(\.accountKey)
        XCTAssertEqual(owners.last, key(accountB))
    }

    /// A file with no owner line leaves its session unassigned, and the pass is still complete.
    func testFileWithNoOwnerLineStaysUnassigned() async throws {
        try write(tokenLine("r1"), to: "proj/s1.jsonl")
        let store = try SQLiteStore(path: dbPath)
        let adapter = ClaudeLocalAdapter(root: projects)
        _ = await adapter.backfillEvents(since: .distantPast) { try? await store.backfillTokenEvents($0) }
        let summary = await adapter.sessionOwners {
            (try? await store.setSessionOwners(tool: .claude, owners: $0)) != nil
        }
        XCTAssertEqual(summary.filesScanned, 1)
        XCTAssertEqual(summary.filesTagged, 0)
        XCTAssertTrue(summary.complete)
        XCTAssertEqual(try sessionOwners(), ["s1": nil])
    }

    /// Sessions stored before owners were read get them from the pass. A pass stopped by a failed
    /// write is not complete; run again, it gives every owner and no token is counted twice.
    func testPassInterruptedAndRunAgain() async throws {
        try write(tokenLine("r1") + ownerLine(accountA) + tokenLine("r2"), to: "proj/s1.jsonl")
        try write(ownerLine(accountB, session: "s2") + tokenLine("r3", session: "s2"),
                  to: "proj/s2.jsonl")
        let store = try SQLiteStore(path: dbPath)
        let adapter = ClaudeLocalAdapter(root: projects)
        // As a build from before owners were read left it: events without their account.
        _ = await adapter.backfillEvents(since: .distantPast) { events in
            let untagged = events.map { var event = $0; event.accountKey = nil; return event }
            return try? await store.backfillTokenEvents(untagged)
        }
        XCTAssertEqual(try sessionOwners(), ["s1": nil, "s2": nil])
        let tokensBefore = try tokenTotal()

        let calls = Counter()
        let stopped = await adapter.sessionOwners(batchSize: 1) { owners in
            guard await calls.next() > 1 else { return false }
            return (try? await store.setSessionOwners(tool: .claude, owners: owners)) != nil
        }
        XCTAssertFalse(stopped.complete)

        let again = await adapter.sessionOwners(batchSize: 1) {
            (try? await store.setSessionOwners(tool: .claude, owners: $0)) != nil
        }
        XCTAssertTrue(again.complete)
        XCTAssertEqual(again.filesTagged, 2)
        XCTAssertEqual(try sessionOwners(), ["s1": key(accountA).rawValue,
                                             "s2": key(accountB).rawValue])
        XCTAssertEqual(try tokenTotal(), tokensBefore, "no token count moves")
        XCTAssertEqual(try eventCount(), 3)
    }

    /// A session file written before launch: the live watcher starts at its end, past its owner
    /// line, and still tags the new token line, its write and its limit line with that owner.
    func testLiveReadKnowsTheOwnerWrittenBeforeLaunch() async throws {
        let file = try write(ownerLine(accountB) + tokenLine("r1"), to: "proj/s1.jsonl")
        let adapter = ClaudeLocalAdapter(root: projects, debounceInterval: .milliseconds(50))
        let collector = Collector()
        let events = Task { for await batch in adapter.tokenEvents { await collector.add(batch) } }
        let writes = Task { for await write in adapter.localWrites { await collector.add(write) } }
        let signals = Task { for await signal in adapter.deltaSignals { await collector.add(signal) } }
        defer { events.cancel(); writes.cancel(); signals.cancel() }
        await adapter.startWatching()
        // Recent, so the limit line is not history; 90 seconds before the read, so its own time
        // is what is checked.
        let limitAt = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 90).rounded(.down))
        let limitTime = ISO8601DateFormatter().string(from: limitAt)
        let limit = #"{"type":"assistant","sessionId":"s1","timestamp":"\#(limitTime)","isApiErrorMessage":true,"message":{"id":"e1","content":[{"type":"text","text":"Claude AI usage limit reached|1751702400"}]}}"# + "\n"
        try append(tokenLine("r2") + limit, to: file)
        await adapter.flush()
        let delivered = await waitFor {
            let events = await collector.events.count
            let signals = await collector.signals.count
            return events >= 1 && signals >= 1
        }
        await adapter.stopWatching()
        XCTAssertTrue(delivered)
        let tagged = await collector.events.map(\.accountKey)
        XCTAssertFalse(tagged.isEmpty)
        XCTAssertEqual(Set(tagged), [key(accountB)])
        let writeOwners = await collector.writes.map(\.accountKey)
        XCTAssertEqual(writeOwners, [key(accountB)])
        let observations = await collector.signals.flatMap(\.quota429Observations)
        XCTAssertEqual(observations.map(\.accountKey), [key(accountB)])
        XCTAssertEqual(observations.map(\.observedAt), [limitAt])
    }

    /// No raw account or organisation id reaches any table or the log (debug on), across the
    /// backfill, the pass and the live path.
    func testNoRawIdInAnyTableOrTheLog() async throws {
        let logBasename = "claude-session-owner-\(UUID().uuidString.prefix(8))"
        Logger.useLogFile(basename: logBasename)
        Logger.setDebugModeEnabled(true)
        defer {
            Logger.setDebugModeEnabled(false)
            Logger.useLogFile(basename: ProductIdentity.logBasename)
            try? FileManager.default.removeItem(at: Logger.logFileURL(basename: logBasename))
        }
        let file = try write(tokenLine("r1") + ownerLine(accountA) + tokenLine("r2")
                             + ownerLine(accountB), to: "proj/s1.jsonl")
        try write(tokenLine("r3", session: "s2") + ownerLine("bad-id", session: "s2"),
                  to: "proj/s2.jsonl")
        let store = try SQLiteStore(path: dbPath)
        let adapter = ClaudeLocalAdapter(root: projects, debounceInterval: .milliseconds(50))
        _ = await adapter.backfillEvents(since: .distantPast) { try? await store.backfillTokenEvents($0) }
        _ = await adapter.sessionOwners { (try? await store.setSessionOwners(tool: .claude, owners: $0)) != nil }
        let consumer = Task {
            for await batch in adapter.tokenEvents { try? await store.writeTokenEvents(batch) }
        }
        defer { consumer.cancel() }
        await adapter.startWatching()
        try append(ownerLine(accountB) + tokenLine("r4"), to: file)
        await adapter.flush()
        for _ in 0..<100 where (try? eventCount()) ?? 0 < 4 {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        await adapter.stopWatching()
        XCTAssertEqual(try eventCount(), 4)

        let logURL = Logger.logFileURL(basename: logBasename)
        let sentinel = "session-owner-probe-\(UUID().uuidString)"
        Logger.info(sentinel, component: .claudeLocalAdapter)
        for _ in 0..<100 where !(((try? String(contentsOf: logURL, encoding: .utf8)) ?? "")
            .contains(sentinel)) {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let log = try String(contentsOf: logURL, encoding: .utf8)
        let cells = try query("SELECT name FROM sqlite_master WHERE type = 'table'")
            .compactMap { $0[0] }
            .flatMap { try query("SELECT * FROM \"\($0)\"").flatMap { $0.compactMap { $0 } } }
            .joined(separator: "\n")
        XCTAssertTrue(cells.contains(key(accountA).rawValue), "the digest is stored")
        for id in [accountA, accountB, organization, "bad-id"] {
            for spelling in [id, id.uppercased()] {
                XCTAssertFalse(log.contains(spelling), "raw id in the log")
                XCTAssertFalse(cells.contains(spelling), "raw id in a table")
            }
        }
    }

    // MARK: - Helpers

    private actor Collector {
        private(set) var events: [TokenEvent] = []
        private(set) var writes: [LocalWrite] = []
        private(set) var signals: [LocalDeltaSignal] = []
        func add(_ batch: [TokenEvent]) { events.append(contentsOf: batch) }
        func add(_ write: LocalWrite) { writes.append(write) }
        func add(_ signal: LocalDeltaSignal) { signals.append(signal) }
    }

    private actor Counter {
        private var value = 0
        func next() -> Int { value += 1; return value }
    }

    private func append(_ text: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    private func waitFor(_ condition: @escaping () async -> Bool) async -> Bool {
        for _ in 0..<60 {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return await condition()
    }

    private func sessionOwners() throws -> [String: String?] {
        var result: [String: String?] = [:]
        for row in try query("SELECT session_id, account_key FROM local_sessions WHERE tool = 'claude'") {
            result[row[0] ?? ""] = .some(row[1])
        }
        return result
    }

    private func eventCount() throws -> Int {
        Int(try query("SELECT COUNT(*) FROM local_usage_events").first?[0] ?? "0") ?? 0
    }

    private func tokenTotal() throws -> Int {
        Int(try query("SELECT SUM(input_tokens + output_tokens) FROM local_usage_events")
            .first?[0] ?? "0") ?? 0
    }

    /// Rows of a read-only query, every value as text.
    private func query(_ sql: String) throws -> [[String?]] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            throw NSError(domain: "sqlite", code: 1)
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw NSError(domain: "sqlite", code: 2)
        }
        defer { sqlite3_finalize(statement) }
        var rows: [[String?]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append((0..<sqlite3_column_count(statement)).map { i in
                sqlite3_column_text(statement, i).map { String(cString: $0) }
            })
        }
        return rows
    }
}
