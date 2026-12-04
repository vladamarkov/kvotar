import XCTest
@testable import CodexAdapter

/// The live transport with real child processes: small shell scripts stand in for the Codex
/// binary, so these tests run below the fake transport the client tests use.
final class CodexProcessTransportLiveTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-transport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Writes an executable script. It ignores the launch arguments the transport always passes.
    private func script(_ name: String, _ body: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    /// The next line of the stream, or nil when it ended or nothing came in time.
    private func nextLine(_ stream: AsyncStream<String>,
                          within timeout: Duration = .seconds(5)) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask {
                for await line in stream { return line }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    /// An old child that takes a moment to exit after it was told to must not end the stream of
    /// the child that replaced it.
    func testOldChildExitDoesNotCloseNewChildStream() async throws {
        let slowToExit = try script(
            "slow", "trap 'sleep 0.4; exit 0' TERM\nwhile :; do sleep 0.05; done")
        let echo = try script("echo", "cat")
        let transport = CodexProcessTransportLive()

        _ = try transport.start(binary: slowToExit)
        let old = try XCTUnwrap(transport.currentChild)
        // Let the shell install its trap before it is signalled.
        try await Task.sleep(for: .milliseconds(300))
        transport.terminate()
        let stream = try transport.start(binary: echo)

        // Wait until the old child has really exited, so its exit callback has run.
        let deadline = Date().addingTimeInterval(5)
        while old.process.isRunning, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(old.process.isRunning)
        try await Task.sleep(for: .milliseconds(200))

        try transport.send("still open")
        let line = await nextLine(stream)
        XCTAssertEqual(line, "still open")
        XCTAssertTrue(transport.isRunning)
        transport.terminate()
    }

    /// Bytes an old child wrote that arrive after its replacement started stay out of the new
    /// child's buffer, so they cannot be glued to the front of its first line.
    func testLateOldStdoutDoesNotReachNewBuffer() async throws {
        let echo = try script("echo", "cat")
        let transport = CodexProcessTransportLive()

        _ = try transport.start(binary: echo)
        let old = try XCTUnwrap(transport.currentChild)
        transport.terminate()
        let stream = try transport.start(binary: echo)

        // A late callback of the old child: half a line, then a whole one.
        transport.ingest(Data("{\"stale\":".utf8), from: old)
        transport.ingest(Data("true}\n".utf8), from: old)

        try transport.send("fresh")
        let line = await nextLine(stream)
        XCTAssertEqual(line, "fresh")
        transport.terminate()
    }
}
