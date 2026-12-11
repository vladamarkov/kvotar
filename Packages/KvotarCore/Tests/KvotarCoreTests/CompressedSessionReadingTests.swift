import XCTest
@testable import KvotarCore

/// Compressed session logs (`.jsonl.zst`) through the shared reading machinery: the stream
/// decoder, the session-file reader and its choice between the two names, the backfill sweep's
/// selection, its per-file results and its line limit. Every file is synthetic; the parse closure
/// turns each line into one event keyed by the line, so what was read is what was handed over.
final class CompressedSessionReadingTests: XCTestCase {

    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aptest-zst-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        root = nil
        super.tearDown()
    }

    // MARK: Helpers

    @discardableResult
    private func write(_ name: String, _ data: Data, mtime: Date? = nil) throws -> URL {
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        if let mtime {
            try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
        }
        return url
    }

    private static func text(_ lines: [String]) -> String {
        lines.map { $0 + "\n" }.joined()
    }

    private static func lineEvents(_ chunk: JSONLBackfillReader.Chunk) -> [TokenEvent] {
        String(decoding: chunk.data, as: UTF8.self)
            .split(separator: "\n")
            .map { line in
                TokenEvent(tool: .codex, sessionId: (chunk.path as NSString).lastPathComponent,
                           surfaceBucket: "CLI", inputTokens: 1, outputTokens: 0,
                           cacheCreationTokens: 0, cacheReadTokens: 0,
                           recordedAt: Date(timeIntervalSince1970: 1_800_000_000),
                           dedupKey: String(line))
            }
    }

    private actor Collector {
        private(set) var events: [TokenEvent] = []
        private(set) var chunkSizes: [Int] = []
        var failNext = false
        func add(_ batch: [TokenEvent]) -> JSONLBackfillReader.WriteCounts? {
            if failNext { failNext = false; return nil }
            events.append(contentsOf: batch)
            return .init(inserted: batch.count, insertedTokens: batch.count)
        }
        func noteChunk(_ size: Int) { chunkSizes.append(size) }
        func failNextWrite() { failNext = true }
        var keys: [String] { events.map(\.dedupKey) }
    }

    private func sweep(
        _ reader: JSONLBackfillReader, cutoff: Date = .distantPast, compressedCutoff: Date? = nil,
        collector: Collector
    ) async -> JSONLBackfillReader.Summary {
        await reader.run(
            cutoff: cutoff, compressedCutoff: compressedCutoff,
            parse: { chunk in
                await collector.noteChunk(chunk.data.count)
                return Self.lineEvents(chunk)
            },
            write: { await collector.add($0) })
    }

    private func codexReader(chunkSize: Int = 1 << 20, lineLimit: Int? = nil,
                             read: (@Sendable (FileHandle, Int) throws -> Data?)? = nil)
        -> JSONLBackfillReader {
        if let read {
            return JSONLBackfillReader(roots: [root], chunkSize: chunkSize, includesCompressed: true,
                                       lineLimit: lineLimit, read: read)
        }
        return JSONLBackfillReader(roots: [root], chunkSize: chunkSize, includesCompressed: true,
                                   lineLimit: lineLimit)
    }

    // MARK: Format parity

    /// The same lines read from a `.jsonl` and from a `.jsonl.zst` give the same events.
    func testCompressedFileYieldsTheSameEventsAsThePlainFile() async throws {
        let lines = (0..<500).map { #"{"n":\#($0),"pad":"\#(String(repeating: "x", count: 300))"}"# }
        let plainRoot = root.appendingPathComponent("plain", isDirectory: true)
        let zstRoot = root.appendingPathComponent("zst", isDirectory: true)
        try FileManager.default.createDirectory(at: plainRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: zstRoot, withIntermediateDirectories: true)
        try Data(Self.text(lines).utf8).write(to: plainRoot.appendingPathComponent("s.jsonl"))
        try ZstdTestFrame.make(Self.text(lines))
            .write(to: zstRoot.appendingPathComponent("s.jsonl.zst"))

        let plain = Collector()
        let compressed = Collector()
        let plainSummary = await sweep(
            JSONLBackfillReader(roots: [plainRoot], chunkSize: 4096, includesCompressed: true),
            collector: plain)
        let zstSummary = await sweep(
            JSONLBackfillReader(roots: [zstRoot], chunkSize: 4096, includesCompressed: true),
            collector: compressed)

        let plainKeys = await plain.keys
        let zstKeys = await compressed.keys
        XCTAssertEqual(plainKeys.count, 500)
        XCTAssertEqual(zstKeys, plainKeys)
        XCTAssertEqual(zstSummary.files.map(\.end), [.clean])
        XCTAssertTrue(zstSummary.complete)
        XCTAssertTrue(plainSummary.complete)
        let sizes = await compressed.chunkSizes
        XCTAssertLessThanOrEqual(sizes.max() ?? 0, 4096 + 400,
                                 "a slice is at most one chunk plus the line it completes")
    }

    /// Without `includesCompressed` (Claude) a `.jsonl.zst` is never read, and a missing
    /// `.jsonl` does not fall back to it.
    func testReaderWithoutCompressedIgnoresArchives() async throws {
        try write("s.jsonl.zst", ZstdTestFrame.make(Self.text(["a", "b"])))
        let collector = Collector()
        let summary = await sweep(JSONLBackfillReader(root: root), collector: collector)
        XCTAssertEqual(summary.filesScanned, 0)
        let keys = await collector.keys
        XCTAssertTrue(keys.isEmpty)
        if case .success = SessionFile.openSession(
            root.appendingPathComponent("s.jsonl").path, roots: [root], compressed: false) {
            XCTFail("a plain-only open must not fall back to the archive")
        }
    }

    // MARK: Which name is read

    /// Both names present: the session is read once, from the plain file.
    func testBothPresentReadsThePlainFileOnly() async throws {
        try write("s.jsonl", Data(Self.text(["plain-1", "plain-2"]).utf8))
        try write("s.jsonl.zst", ZstdTestFrame.make(Self.text(["zst-1"])))
        let collector = Collector()
        let summary = await sweep(codexReader(), collector: collector)
        XCTAssertEqual(summary.filesScanned, 1)
        let keys = await collector.keys
        XCTAssertEqual(keys, ["plain-1", "plain-2"])
    }

    /// A directory, a FIFO or a link leaving the root named like the plain file is not opened
    /// and does not hide the archive.
    func testSpecialFileNamedLikeThePlainFileDoesNotHideTheArchive() async throws {
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("d.jsonl"), withIntermediateDirectories: true)
        try write("d.jsonl.zst", ZstdTestFrame.make(Self.text(["from-d"])))
        XCTAssertEqual(mkfifo(root.appendingPathComponent("f.jsonl").path, 0o600), 0)
        try write("f.jsonl.zst", ZstdTestFrame.make(Self.text(["from-f"])))
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("aptest-zst-outside-\(UUID().uuidString).jsonl")
        try Data("outside\n".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("l.jsonl"), withDestinationURL: outside)
        try write("l.jsonl.zst", ZstdTestFrame.make(Self.text(["from-l"])))

        let collector = Collector()
        let summary = await sweep(codexReader(), collector: collector)
        let keys = await collector.keys
        XCTAssertEqual(Set(keys), ["from-d", "from-f", "from-l"])
        XCTAssertEqual(summary.filesScanned, 3)
        XCTAssertTrue(summary.complete)
    }

    /// The chosen name gone between the listing and the open: the other form is read, both
    /// ways round.
    func testOpenFallsBackToTheOtherForm() throws {
        let archiveOnly = try write("a.jsonl.zst", ZstdTestFrame.make(Self.text(["za"])))
        let plainOnly = try write("b.jsonl", Data("pb\n".utf8))
        for (listed, expected) in [
            (root.appendingPathComponent("a.jsonl").path, archiveOnly.path),
            (root.appendingPathComponent("b.jsonl.zst").path, plainOnly.path),
        ] {
            guard case .success(let reader) = SessionFile.openSession(
                listed, roots: [root], compressed: true) else {
                return XCTFail("the other form of \(listed) must be opened")
            }
            XCTAssertEqual(reader.path, expected)
            XCTAssertNotNil(reader.next())
        }
        if case .failure(let failure) = SessionFile.openSession(
            root.appendingPathComponent("c.jsonl").path, roots: [root], compressed: true) {
            XCTAssertEqual(failure, .gone)
        } else {
            XCTFail("neither form exists")
        }
    }

    /// While catching up, an archive newer than the catch-up bound is a candidate even when
    /// its plain sibling is older than the routine cutoff: the session is read once, from the
    /// plain file.
    func testCatchUpReadsASessionWhosePlainFileIsOlderThanTheWatermark() async throws {
        let watermark = Date(timeIntervalSinceNow: -86_400)
        let old = Date(timeIntervalSinceNow: -20 * 86_400)
        try write("s.jsonl", Data("plain\n".utf8), mtime: old)
        try write("s.jsonl.zst", ZstdTestFrame.make("zst\n"), mtime: old)
        try write("t.jsonl.zst", ZstdTestFrame.make("archive-only\n"), mtime: old)

        let routine = Collector()
        _ = await sweep(codexReader(), cutoff: watermark, collector: routine)
        let routineKeys = await routine.keys
        XCTAssertTrue(routineKeys.isEmpty, "the routine sweep does not reach old archives")

        let catchUp = Collector()
        let summary = await sweep(codexReader(), cutoff: watermark,
                                  compressedCutoff: Date(timeIntervalSinceNow: -90 * 86_400),
                                  collector: catchUp)
        let keys = await catchUp.keys
        XCTAssertEqual(Set(keys), ["plain", "archive-only"])
        XCTAssertEqual(keys.count, 2, "each session read once")
        XCTAssertEqual(summary.filesScanned, 2)
    }

    // MARK: Damage

    private func bigLines(_ count: Int) -> [String] {
        (0..<count).map { "line-\($0)-" + String(repeating: "y", count: 100) }
    }

    private func sweepOne(_ data: Data) async throws
        -> (summary: JSONLBackfillReader.Summary, keys: [String]) {
        try write("s.jsonl.zst", data)
        let collector = Collector()
        let summary = await sweep(codexReader(chunkSize: 8192), collector: collector)
        return (summary, await collector.keys)
    }

    /// A frame cut short: the whole lines before the cut are kept, the file is counted as
    /// undecodable, and the sweep is still complete (the damage is permanent).
    func testTruncatedFrameKeepsTheLinesBeforeTheCut() async throws {
        let lines = bigLines(3000)
        let frame = ZstdTestFrame.make(Self.text(lines))
        let (summary, keys) = try await sweepOne(frame.prefix(frame.count - 1000))
        XCTAssertGreaterThan(keys.count, 1000)
        XCTAssertLessThan(keys.count, lines.count)
        XCTAssertEqual(keys, Array(lines.prefix(keys.count)), "only whole lines, in order")
        XCTAssertEqual(summary.filesUndecodable, 1)
        XCTAssertEqual(summary.files.map(\.end), [.malformed])
        XCTAssertTrue(summary.complete)
    }

    /// A corrupt block header: what the decoder gave before it found the damage is kept; the
    /// rest is abandoned. With a small valid first block and the damage in the next block's
    /// header, both in one input read, the pinned decoder refuses the whole call: nothing of the
    /// first block is given, so nothing is kept. The promise is only "lines decoded before the
    /// damage was detected" (docs/spec/local-usage.md, Known gaps).
    func testCorruptFrameKeepsWhatCameBefore() async throws {
        let first = Data(Self.text(["header", "turn-1"]).utf8)
        var frame = Data([0x28, 0xB5, 0x2F, 0xFD, 0xE0])
        var size = UInt64(first.count + 10).littleEndian
        withUnsafeBytes(of: &size) { frame.append(contentsOf: $0) }
        // A raw first block, not the last; then a block header of the reserved type 3.
        let header = UInt32(first.count) << 3
        frame.append(contentsOf: [UInt8(header & 0xFF), UInt8((header >> 8) & 0xFF),
                                  UInt8((header >> 16) & 0xFF)])
        frame.append(first)
        let damaged = UInt32(10) << 3 | 0b110 | 1
        frame.append(contentsOf: [UInt8(damaged & 0xFF), UInt8((damaged >> 8) & 0xFF),
                                  UInt8((damaged >> 16) & 0xFF)])
        frame.append(Data(repeating: 0x41, count: 10))
        let (summary, keys) = try await sweepOne(frame)
        XCTAssertEqual(keys, [], "nothing of the first block is given")
        XCTAssertEqual(summary.files.map(\.end), [.malformed])
        XCTAssertTrue(summary.complete)
    }

    /// The same damage after a large valid prefix spread over several input reads: what was
    /// decoded in the reads before the damaged one is kept, in order.
    func testCorruptFrameAfterALargePrefixKeepsTheEarlierReads() async throws {
        let lines = bigLines(3000)
        var frame = ZstdTestFrame.make(Self.text(lines))
        // The second block's header: type 3 is reserved and must be refused.
        let second = 4 + 1 + 8 + 3 + 128 * 1024
        frame[second] |= 0b110
        let (summary, keys) = try await sweepOne(frame)
        XCTAssertGreaterThan(keys.count, 0)
        XCTAssertLessThan(keys.count, lines.count)
        XCTAssertEqual(keys, Array(lines.prefix(keys.count)))
        XCTAssertEqual(summary.files.map(\.end), [.malformed])
    }

    /// Bytes after the frame that are not a frame: everything in the frame is read, and the
    /// file is still counted as damaged.
    func testTrailingGarbageAfterACompleteFrame() async throws {
        var frame = ZstdTestFrame.make(Self.text(["a", "b"]))
        frame.append(Data("not a frame at all".utf8))
        let (summary, keys) = try await sweepOne(frame)
        XCTAssertEqual(keys, ["a", "b"])
        XCTAssertEqual(summary.filesUndecodable, 1)
        XCTAssertTrue(summary.complete)
    }

    func testEmptyFileAndNotZstdAtAll() async throws {
        for data in [Data(), Data("plain text named like an archive\n".utf8)] {
            try? FileManager.default.removeItem(at: root.appendingPathComponent("s.jsonl.zst"))
            let (summary, keys) = try await sweepOne(data)
            XCTAssertTrue(keys.isEmpty)
            XCTAssertEqual(summary.filesUndecodable, 1)
            XCTAssertEqual(summary.files.map(\.end), [.malformed])
            XCTAssertTrue(summary.complete)
        }
    }

    /// A read that fails part way through an archive is transient: the lines before it are
    /// written, and the sweep is not complete, so the catch-up runs again.
    func testReadErrorPartWayIsTransient() async throws {
        try write("s.jsonl.zst", ZstdTestFrame.make(Self.text(bigLines(3000))))
        final class Calls: @unchecked Sendable { var count = 0 }
        let calls = Calls()
        let reader = codexReader(chunkSize: 8192, read: { handle, size in
            calls.count += 1
            if calls.count == 3 { throw CocoaError(.fileReadUnknown) }
            return try handle.read(upToCount: min(size, 64 * 1024))
        })
        let collector = Collector()
        let summary = await sweep(reader, collector: collector)
        let keys = await collector.keys
        XCTAssertGreaterThan(keys.count, 0, "the valid batch before the error is kept")
        XCTAssertEqual(summary.filesUnreadable, 1)
        XCTAssertEqual(summary.files.map(\.end), [.failed])
        XCTAssertFalse(summary.complete)
    }

    /// A failed write leaves the sweep incomplete.
    func testFailedWriteLeavesTheSweepIncomplete() async throws {
        try write("s.jsonl.zst", ZstdTestFrame.make(Self.text(["a"])))
        let collector = Collector()
        await collector.failNextWrite()
        let summary = await sweep(codexReader(), collector: collector)
        XCTAssertEqual(summary.writesFailed, 1)
        XCTAssertFalse(summary.complete)
    }

    /// An unreadable archive is transient, not gone.
    func testUnreadableArchiveIsTransient() async throws {
        let url = try write("s.jsonl.zst", ZstdTestFrame.make(Self.text(["a"])))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        }
        let summary = await sweep(codexReader(), collector: Collector())
        XCTAssertEqual(summary.filesUnreadable, 1)
        XCTAssertEqual(summary.filesVanished, 0)
        XCTAssertFalse(summary.complete)
    }

    // MARK: Memory and long lines

    /// Tens of MiB of decoded text with ordinary lines: every slice handed over stays bounded.
    func testLargeDecodedStreamIsHandedOverInBoundedSlices() async throws {
        let line = String(repeating: "z", count: 199)
        let text = String(repeating: line + "\n", count: 160_000)   // 32 MB decoded
        try write("s.jsonl.zst", ZstdTestFrame.make(text))
        let collector = Collector()
        let summary = await JSONLBackfillReader(roots: [root], chunkSize: 1 << 20,
                                                includesCompressed: true,
                                                lineLimit: JSONLBackfillReader.codexLineLimit)
            .run(cutoff: .distantPast, compressedCutoff: nil,
                 parse: { chunk in
                     await collector.noteChunk(chunk.data.count)
                     return []
                 },
                 write: { await collector.add($0) })
        let sizes = await collector.chunkSizes
        XCTAssertEqual(sizes.reduce(0, +), text.utf8.count)
        XCTAssertLessThanOrEqual(sizes.max() ?? 0, (1 << 20) + 200)
        XCTAssertEqual(summary.files.map(\.end), [.clean])
    }

    /// A line longer than the limit never holds more than the limit in memory; it is skipped
    /// up to its newline and counted, and the next line is read.
    func testGiantLineIsSkippedWithBoundedMemory() throws {
        var splitter = LineSplitter(lineLimit: 4096, headerLimit: SessionFile.headerLimit)
        var handed = Data()
        if let complete = splitter.feed(Data("first\n".utf8)) { handed.append(complete) }
        for _ in 0..<100 {
            if let complete = splitter.feed(Data(repeating: 0x61, count: 1000)) {
                handed.append(complete)
            }
            XCTAssertLessThanOrEqual(splitter.waitingBytes, 4096)
        }
        if let complete = splitter.feed(Data("aaa\nnext\npartial".utf8)) { handed.append(complete) }
        XCTAssertEqual(String(decoding: handed, as: UTF8.self), "first\nnext\n")
        XCTAssertEqual(splitter.linesOverLimit, 1)
        XCTAssertTrue(splitter.hasUnfinishedRecord)
    }

    /// A line over the limit that ends inside one slice is dropped too, whatever its position.
    func testOverLimitLineInsideASliceIsDropped() async throws {
        let long = String(repeating: "q", count: 3000)
        try write("s.jsonl.zst", ZstdTestFrame.make(Self.text(["a", long, "b"])))
        let collector = Collector()
        let summary = await sweep(codexReader(chunkSize: 1 << 16, lineLimit: 1024),
                                  collector: collector)
        let keys = await collector.keys
        XCTAssertEqual(keys, ["a", "b"])
        XCTAssertEqual(summary.linesOverLimit, 1)
        XCTAssertEqual(summary.files.first?.linesOverLimit, 1)
        XCTAssertEqual(summary.files.first?.readWhole, false)
        XCTAssertEqual(summary.files.first?.end, .clean)
    }

    /// With no limit (Claude) a long line is handed over whole.
    func testNoLimitKeepsALongLine() async throws {
        let long = String(repeating: "w", count: 3 << 20)
        try write("s.jsonl", Data(Self.text(["a", long, "b"]).utf8))
        let collector = Collector()
        let summary = await sweep(JSONLBackfillReader(roots: [root], chunkSize: 1 << 16),
                                  collector: collector)
        let keys = await collector.keys
        XCTAssertEqual(keys, ["a", long, "b"])
        XCTAssertEqual(summary.linesOverLimit, 0)
    }

    /// Lines crossing slice boundaries, the header among them, arrive whole.
    func testLinesCrossingSliceBoundariesArriveWhole() async throws {
        let lines = ["header-" + String(repeating: "h", count: 50)] + (0..<40).map { "token-\($0)" }
        try write("s.jsonl.zst", ZstdTestFrame.make(Self.text(lines)))
        let headers = HeaderLog()
        let summary = await JSONLBackfillReader(
            roots: [root], chunkSize: 7, includesCompressed: true,
            header: { line in
                SessionHeader(originator: String(decoding: line, as: UTF8.self),
                              surfaceBucket: "CLI", forkMarkerAt: nil, account: nil, threadId: nil)
            })
            .run(cutoff: .distantPast, compressedCutoff: nil,
                 parse: { chunk in
                     await headers.add(chunk.header?.originator)
                     return Self.lineEvents(chunk)
                 },
                 write: { _ in .init(inserted: 0, insertedTokens: 0) })
        XCTAssertEqual(summary.eventsParsed, lines.count)
        XCTAssertEqual(summary.files.first?.header?.originator, lines[0])
        let seen = await headers.values
        XCTAssertTrue(seen.allSatisfy { $0 == lines[0] }, "every slice carries the header")
    }

    private actor HeaderLog {
        private(set) var values: [String?] = []
        func add(_ value: String?) { values.append(value) }
    }

    /// The header is the physical first line only when it ends within the header limit, and a
    /// later header-looking line is never taken instead.
    func testHeaderMustEndWithinTheLimit() throws {
        var short = LineSplitter(lineLimit: nil, headerLimit: 16)
        _ = short.feed(Data("0123456789\nsecond\n".utf8))
        XCTAssertEqual(short.takeFirstLine(), .line(Data("0123456789".utf8)))

        var long = LineSplitter(lineLimit: nil, headerLimit: 16)
        _ = long.feed(Data("0123456789ABCDEFGH\nheader\n".utf8))
        XCTAssertEqual(long.takeFirstLine(), LineSplitter.FirstLine.none)

        var dropped = LineSplitter(lineLimit: 8, headerLimit: 16)
        _ = dropped.feed(Data("0123456789AB".utf8))
        _ = dropped.feed(Data("\nheader\n".utf8))
        XCTAssertEqual(dropped.takeFirstLine(), LineSplitter.FirstLine.none)
    }

    /// `readFirstLine` applies the same limit to a compressed file and reports damage before
    /// the first line ends as damage, not as an unreadable file.
    func testFirstLineReadOfAnArchive() throws {
        let path = root.appendingPathComponent("s.jsonl.zst").path
        try ZstdTestFrame.make("head\nrest\n").write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(SessionFile.readFirstLine(ofSessionAt: path, roots: [root], compressed: true),
                       .line(Data("head".utf8)))

        let over = String(repeating: "h", count: SessionFile.headerLimit) + "\n"
        try ZstdTestFrame.make(over).write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(SessionFile.readFirstLine(ofSessionAt: path, roots: [root], compressed: true),
                       .noLine)

        let frame = ZstdTestFrame.make(String(repeating: "h", count: 300_000) + "\n")
        try frame.prefix(200_000).write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(SessionFile.readFirstLine(ofSessionAt: path, roots: [root], compressed: true),
                       .malformed)
    }

    // MARK: Interop and the decoder

    /// A frame of several blocks read through small input and output buffers, and a second
    /// frame after it, decode in full.
    func testStreamDecoderReadsEveryFrame() throws {
        let one = ZstdTestFrame.make(String(repeating: "abc\n", count: 50_000))
        let two = ZstdTestFrame.make("tail\n")
        let url = try write("x.jsonl.zst", one + two)
        let handle = try FileHandle(forReadingFrom: url)
        let decoder = try XCTUnwrap(ZstdStreamReader(handle: handle, inputSize: 1000,
                                                     outputSize: 4096))
        var out = Data()
        while let chunk = decoder.next() {
            XCTAssertLessThanOrEqual(chunk.count, 4096)
            out.append(chunk)
        }
        XCTAssertEqual(decoder.end, .finished)
        XCTAssertEqual(out.count, 200_000 + 5)
    }

    /// A frame whose content ends exactly on the output buffer's edge is a clean end, alone,
    /// at the end of the file, and with a real frame after it.
    func testFrameEndingOnTheOutputBoundaryIsClean() throws {
        let exact = ZstdTestFrame.make(Data(repeating: 0x61, count: 3 * 4096))
        let tail = ZstdTestFrame.make("tail\n")
        for (name, bytes, total) in [("one", exact, 3 * 4096), ("two", exact + tail, 3 * 4096 + 5)] {
            let url = try write("\(name).jsonl.zst", bytes)
            let decoder = try XCTUnwrap(ZstdStreamReader(handle: try FileHandle(forReadingFrom: url),
                                                         outputSize: 4096))
            var out = 0
            while let chunk = decoder.next() { out += chunk.count }
            XCTAssertEqual(decoder.end, .finished, name)
            XCTAssertEqual(out, total, name)
        }
        // Through the session reader at its production slice size: 1 MiB decoded exactly.
        let mib = Data((0..<(1 << 14)).map { _ in String(repeating: "m", count: 63) + "\n" }
            .joined().utf8)
        XCTAssertEqual(mib.count, 1 << 20)
        try write("mib.jsonl.zst", ZstdTestFrame.make(mib))
        guard case .success(let reader) = SessionFile.openSession(
            root.appendingPathComponent("mib.jsonl.zst").path, roots: [root], compressed: true)
        else { return XCTFail("opens") }
        var read = 0
        while let chunk = reader.next() { read += chunk.count }
        XCTAssertEqual(read, 1 << 20)
        XCTAssertEqual(reader.end, .clean)
    }

    /// The decoder running out of memory is transient, not damage; any other decoder error is
    /// damage. Errors come back as the negated zstd error code (64: memory allocation, 20:
    /// corruption detected).
    func testDecoderOutOfMemoryIsAFailedReadNotDamage() {
        XCTAssertEqual(ZstdStreamReader.end(afterError: -64), .readFailed)
        XCTAssertEqual(ZstdStreamReader.end(afterError: -20), .malformed)
    }

    /// A slice that is not valid UTF-8 text takes away a read's standing as whole: the parser
    /// gets nothing from it, so its other lines were not seen.
    func testSliceThatIsNotTextIsNotAWholeRead() async throws {
        var bytes = Data(Self.text(["good"]).utf8)
        bytes.append(contentsOf: [0x62, 0xFF, 0x0A])
        try write("s.jsonl.zst", ZstdTestFrame.make(bytes))
        let checking = JSONLBackfillReader(roots: [root], includesCompressed: true,
                                           checksSlicesAreText: true)
        let summary = await sweep(checking, collector: Collector())
        XCTAssertEqual(summary.files.map(\.end), [.clean])
        XCTAssertEqual(summary.files.first?.slicesNotText, 1)
        XCTAssertEqual(summary.files.first?.readWhole, false)
        XCTAssertEqual(summary.slicesNotText, 1)
        // A reader that does not ask (Claude's) pays for no check and counts nothing.
        let unchecked = await sweep(codexReader(), collector: Collector())
        XCTAssertEqual(unchecked.slicesNotText, 0)
    }

    /// Cancelled during the last file's write: the sweep is not reported complete. Nor is a
    /// sweep cancelled before it starts with nothing to read.
    func testCancellationDuringTheLastWriteIsNotComplete() async throws {
        try write("s.jsonl.zst", ZstdTestFrame.make(Self.text(["only"])))
        let roots: [URL] = [root]
        // A child task, so the cancellation stays inside it.
        async let cancelling = Self.sweepCancellingAtEachWrite(roots: roots)
        let summary = await cancelling
        XCTAssertEqual(summary.eventsInserted, 1, "every write finished")
        XCTAssertTrue(summary.cancelled)
        XCTAssertFalse(summary.complete)

        try FileManager.default.removeItem(at: root.appendingPathComponent("s.jsonl.zst"))
        async let empty = Self.sweepCancelledBeforeItStarts(roots: roots)
        let none = await empty
        XCTAssertEqual(none.files.count, 0)
        XCTAssertFalse(none.complete)
    }

    private static func sweepCancellingAtEachWrite(roots: [URL]) async -> JSONLBackfillReader.Summary {
        let reader = JSONLBackfillReader(roots: roots, includesCompressed: true)
        return await reader.run(
            cutoff: .distantPast, compressedCutoff: nil,
            parse: { lineEvents($0) },
            write: { batch in
                withUnsafeCurrentTask { $0?.cancel() }
                return .init(inserted: batch.count, insertedTokens: batch.count)
            })
    }

    private static func sweepCancelledBeforeItStarts(roots: [URL]) async -> JSONLBackfillReader.Summary {
        withUnsafeCurrentTask { $0?.cancel() }
        let reader = JSONLBackfillReader(roots: roots, includesCompressed: true)
        return await reader.run(cutoff: .distantPast, compressedCutoff: nil,
                                parse: { _ in [] }, write: { _ in nil })
    }

    /// A link that can never name a regular file (a loop) is not a session file, in the listing
    /// and when opened, under either name; it does not hide the readable form, and the sweep
    /// stays complete.
    func testLinkLoopIsNotASessionFileEitherWay() async throws {
        for name in ["loop.jsonl.zst", "pair.jsonl"] {
            try FileManager.default.createSymbolicLink(
                atPath: root.appendingPathComponent(name).path,
                withDestinationPath: root.appendingPathComponent(name).path)
        }
        try write("pair.jsonl.zst", ZstdTestFrame.make(Self.text(["from-pair"])))
        for name in ["loop.jsonl.zst", "pair.jsonl"] {
            let path = root.appendingPathComponent(name).path
            XCTAssertEqual(SessionFile.kind(path, roots: [root]), .notSession, name)
            if case .failure(let failure) = SessionFile.openChecked(path, roots: [root]) {
                XCTAssertEqual(failure, .gone, name)
            } else {
                XCTFail("\(name) must not open")
            }
        }
        let collector = Collector()
        let summary = await sweep(codexReader(), collector: collector)
        let keys = await collector.keys
        XCTAssertEqual(keys, ["from-pair"])
        XCTAssertFalse(summary.listingFailed)
        XCTAssertTrue(summary.complete)
    }

    /// The listing classifies a path in one lookup. A healthy archive is a session file; when
    /// that lookup fails for a reason other than absence, the answer is unknown (the sweep is
    /// then incomplete), never "not a session file", even if a second lookup would succeed.
    func testKindDecidesFromOneLookup() throws {
        let url = try write("s.jsonl.zst", ZstdTestFrame.make(Self.text(["a"])))
        XCTAssertEqual(SessionFile.kind(url.path, roots: [root]), .session)
        final class Calls: @unchecked Sendable { var count = 0 }
        let calls = Calls()
        let failsOnce: (String) -> Result<String, SessionFile.LookupError> = { path in
            calls.count += 1
            return calls.count == 1 ? .failure(.init(code: EACCES)) : SessionFile.resolvedChecked(path)
        }
        XCTAssertEqual(SessionFile.kind(url.path, roots: [root], resolving: failsOnce), .unknown)
        XCTAssertEqual(calls.count, 1, "one lookup")
        XCTAssertEqual(SessionFile.kind(url.path, roots: [root], resolving: failsOnce), .session)
        XCTAssertEqual(
            SessionFile.kind(url.path, roots: [root], resolving: { _ in .failure(.init(code: ELOOP)) }),
            .notSession)
    }

    /// A root that cannot be looked up for a reason other than its absence (a folder on its path
    /// that cannot be entered) makes a file outside the other roots a failed open, not a gone
    /// one, and an unknown kind.
    func testRootLookupFailureIsNotGone() throws {
        let real = root.appendingPathComponent("real", isDirectory: true)
        let locked = root.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: locked.appendingPathComponent("root"), withDestinationURL: real)
        let file = real.appendingPathComponent("s.jsonl")
        try Data("a\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                   ofItemAtPath: locked.path)
        }
        let roots = [locked.appendingPathComponent("root")]
        if case .failure(let failure) = SessionFile.openChecked(file.path, roots: roots) {
            XCTAssertEqual(failure, .failed)
        } else {
            XCTFail("the root's lookup failed: not known to be inside it")
        }
        XCTAssertEqual(SessionFile.kind(file.path, roots: roots), .unknown)
    }

    // MARK: The decoder-only rule

    /// The zstd library is imported in exactly one app source file, and every zstd name the
    /// app's sources use is one of the decoder calls on this list: no encoder call can slip in.
    func testOnlyTheDecoderIsUsed() throws {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let allowed: Set<String> = [
            "ZSTD_createDCtx", "ZSTD_freeDCtx", "ZSTD_DCtx_setParameter", "ZSTD_d_windowLogMax",
            "ZSTD_decompressStream", "ZSTD_isError", "ZSTD_inBuffer", "ZSTD_outBuffer",
            "ZSTD_WINDOWLOG_LIMIT_DEFAULT", "ZSTD_getErrorCode", "ZSTD_error_memory_allocation",
        ]
        var sources: [URL] = []
        for folder in ["App", "Packages"] {
            guard let enumerator = FileManager.default.enumerator(
                at: repo.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            else { continue }
            for case let url as URL in enumerator
            where url.pathExtension == "swift" && !url.path.contains("/Tests/")
                && !url.path.contains("/.build/") {
                sources.append(url)
            }
        }
        XCTAssertGreaterThan(sources.count, 50, "the app's sources were found")
        let pattern = try NSRegularExpression(pattern: "ZSTD_[A-Za-z0-9_]+")
        var importers: [String] = []
        for url in sources {
            let text = try String(contentsOf: url, encoding: .utf8)
            if text.range(of: #"(?m)^\s*import\s+libzstd\b"#, options: .regularExpression) != nil {
                importers.append(url.lastPathComponent)
            }
            let range = NSRange(text.startIndex..., in: text)
            for match in pattern.matches(in: text, range: range) {
                let name = String(text[Range(match.range, in: text)!])
                XCTAssertTrue(allowed.contains(name),
                              "\(name) in \(url.lastPathComponent) is not a decoder call")
            }
        }
        XCTAssertEqual(importers, ["ZstdStreamReader.swift"])
    }
}
