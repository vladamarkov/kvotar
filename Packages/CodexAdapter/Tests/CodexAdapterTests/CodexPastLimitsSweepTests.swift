import XCTest
import KvotarCore
@testable import CodexAdapter

/// The sweep for past limit readings through the real adapter and reader: plain and compressed
/// files, both folders, a file with no header, and sessions the caller skips. Every file is
/// synthetic; nothing under the real `~/.codex` is read.
final class CodexPastLimitsSweepTests: XCTestCase {

    private var root: URL!
    private var sessions: URL { root.appendingPathComponent("sessions") }
    private var archived: URL { root.appendingPathComponent("archived_sessions") }

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aptest-codex-past-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        root = nil
        super.tearDown()
    }

    private let owner = AccountKey.identified(
        tool: .codex, userId: "user-synthetic-0001",
        workspaceId: "00000000-0000-4000-8000-0000000000a1")

    private func header(owner: Bool = true, padding: Int = 0) -> String {
        let tag = owner
            ? #","creator_user_id":"user-synthetic-0001","creator_account_id":"00000000-0000-4000-8000-0000000000a1""#
            : ""
        let pad = padding > 0 ? #","instructions":"\#(String(repeating: "i", count: padding))""# : ""
        return #"{"timestamp":"2026-07-01T10:00:00.000Z","type":"session_meta","payload":{"originator":"codex_cli_rs"\#(tag)\#(pad)}}"# + "\n"
    }

    private func limitLine(minute: Int, pct: Double) -> String {
        let at = String(format: "2026-07-01T10:%02d:00.000Z", minute)
        return #"{"timestamp":"\#(at)","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","limit_name":null,"primary":{"used_percent":\#(pct),"window_minutes":300,"resets_at":1782910000},"secondary":null,"plan_type":"synthplan"}}}"# + "\n"
    }

    private func adapter(lineLimit: Int = JSONLBackfillReader.codexLineLimit) -> CodexLocalAdapter {
        CodexLocalAdapter(roots: [sessions, archived], metadataReader: .isolated(),
                          backfillLineLimit: lineLimit)
    }

    private func sweep(_ adapter: CodexLocalAdapter, skip: Set<String> = [])
        async -> CodexLocalAdapter.PastLimitSweep {
        await adapter.pastLimitReadings(after: .distantPast, skip: { skip.contains($0) })
    }

    private func write(_ text: String, _ name: String, in folder: URL? = nil,
                       compressed: Bool = false) throws {
        let url = (folder ?? sessions).appendingPathComponent(name + (compressed ? ".jsonl.zst" : ".jsonl"))
        try (compressed ? ZstdTestFrame.make(text) : Data(text.utf8)).write(to: url)
    }

    private func times(_ sweep: CodexLocalAdapter.PastLimitSweep) -> [Double] {
        sweep.candidates.map(\.reading.usedPct).sorted()
    }

    func testCompressedReadsLikePlain() async throws {
        let text = header() + limitLine(minute: 1, pct: 10) + limitLine(minute: 2, pct: 20)
        try write(text, "rollout-plain")
        try write(text, "rollout-packed", in: archived, compressed: true)
        let result = await sweep(adapter())
        let plain = result.candidates.filter { $0.sessionId == "rollout-plain" }
        let packed = result.candidates.filter { $0.sessionId == "rollout-packed" }
        XCTAssertEqual(plain.map(\.reading).sorted(), packed.map(\.reading).sorted())
        XCTAssertEqual(plain.count, 2)
        XCTAssertEqual(Set(result.candidates.map(\.headerAccount)), [owner])
    }

    func testLogAndArchiveAreOneFile() async throws {
        let text = header() + limitLine(minute: 1, pct: 10)
        try write(text, "rollout-both")
        try write(text, "rollout-both", compressed: true)
        let result = await sweep(adapter())
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.summary.filesScanned, 1)
    }

    func testAFileWithNoHeaderStillCounts() async throws {
        try write(limitLine(minute: 1, pct: 10), "rollout-headless")
        let result = await sweep(adapter())
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertNil(result.candidates.first?.headerAccount)
        XCTAssertEqual(result.candidates.first?.sessionId, "rollout-headless")
    }

    func testATooLongFirstLineIsNoHeader() async throws {
        let long = header(padding: SessionFile.headerLimit + 10)
        try write(long + limitLine(minute: 1, pct: 10), "rollout-long")
        let result = await sweep(adapter())
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertNil(result.candidates.first?.headerAccount)
    }

    func testAnUnfinishedLastLineIsNotRead() async throws {
        let text = header() + limitLine(minute: 1, pct: 10) + String(limitLine(minute: 2, pct: 20).dropLast())
        try write(text, "rollout-open")
        let result = await sweep(adapter())
        XCTAssertEqual(times(result), [10])
    }

    func testASkippedSessionIsNotRead() async throws {
        try write(header() + limitLine(minute: 1, pct: 10), "rollout-watched")
        try write(header() + limitLine(minute: 1, pct: 20), "rollout-new")
        let result = await sweep(adapter(), skip: ["rollout-watched"])
        XCTAssertEqual(times(result), [20])
        XCTAssertEqual(result.summary.filesSkipped, 1)
    }

    func testAForkWithNoTimeIsSkippedWhole() async throws {
        let fork = #"{"timestamp":"later","type":"session_meta","payload":{"forked_from_id":"f"}}"# + "\n"
        try write(fork + limitLine(minute: 1, pct: 10), "rollout-fork")
        let result = await sweep(adapter())
        XCTAssertTrue(result.candidates.isEmpty)
        XCTAssertEqual(result.counts.forksWithoutTime, 1)
    }

    func testTheHeaderHoldsAcrossChunks() async throws {
        // Enough lines that the reader hands the file over in more than one slice.
        var text = header()
        for minute in 0..<59 { text += limitLine(minute: minute, pct: Double(minute)) }
        let filler = String(repeating: #"{"type":"response_item","payload":{"type":"reasoning"},"pad":"\#(String(repeating: "f", count: 4_000))"}"# + "\n", count: 400)
        try write(header() + filler + String(text.dropFirst(header().count)), "rollout-long-file")
        let result = await sweep(adapter())
        XCTAssertEqual(result.candidates.count, 59)
        XCTAssertEqual(Set(result.candidates.map(\.headerAccount)), [owner])
    }
}
