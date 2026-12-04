import Foundation

/// Production `CodexProcessTransport` — wraps `Foundation.Process` + `Pipe` for the persistent
/// `codex ... app-server` subprocess (Baseline §8.1, §8.7). NDJSON stdout is split on newlines
/// (no Content-Length framing) and yielded as complete lines.
///
/// `@unchecked Sendable`: mutable process/stream state is confined behind `lock`; the stdout
/// `readabilityHandler` runs on a private `DispatchQueue`, not in an async context — this is the
/// reason `CodexRPCClient` is a `final class` rather than an actor (PATTERNS.md §Codex RPC client).
public final class CodexProcessTransportLive: CodexProcessTransport, @unchecked Sendable {

    /// Launch arguments locked by Baseline §8.1: read-only sandbox, never ask for approval.
    ///
    /// **`-a` was `untrusted` until 2026-09-09 and that value no longer exists.** codex 0.153.4
    /// answers it with `error: invalid value 'untrusted' for '--ask-for-approval'
    /// [possible values: on-request, never]` and exits before reading a byte of stdin. `never` is
    /// accepted by both 0.153.4 and the older 0.145.0, so it is the compatible choice; paired with
    /// `-s read-only` it also cannot escalate. Approval policy is close to moot for us either way —
    /// we send only `account/*` reads and never ask the child to run anything.
    static let launchArguments = ["-s", "read-only", "-a", "never", "app-server"]

    /// Cap on the retained stderr tail. We want the first error line, not a transcript.
    private static let stderrTailLimit = 2048

    /// One started child and everything that belongs to it. The stdout, stderr and exit callbacks
    /// of a child act on its own `Child` and on nothing else, so a child that exits or writes
    /// after its replacement started cannot close the new child's stream or reach its buffer.
    /// Before this, those callbacks acted on whatever was installed at the time they ran. All
    /// fields are guarded by the transport's `lock`, which is what `@unchecked Sendable` rests on.
    final class Child: @unchecked Sendable {
        let process: Process
        let stdin: FileHandle
        var continuation: AsyncStream<String>.Continuation?
        var buffer = Data()
        var stderrTail = Data()
        /// Retained so `finish` can detach both readability handlers. Left attached, they keep the
        /// descriptors alive across every crash-recovery restart — the REV-71 leak class.
        var readHandles: [FileHandle]

        init(process: Process, stdin: FileHandle,
             continuation: AsyncStream<String>.Continuation, readHandles: [FileHandle]) {
            self.process = process
            self.stdin = stdin
            self.continuation = continuation
            self.readHandles = readHandles
        }
    }

    private let lock = NSLock()
    /// The child started last. It stays here after it finished, because the failure path reads its
    /// stderr tail after the stream has ended.
    private var current: Child?

    /// Test-facing: the child started last.
    var currentChild: Child? { lock.withLock { current } }

    public init() {}

    public var isRunning: Bool {
        lock.withLock { current?.process.isRunning ?? false }
    }

    public func start(binary: URL) throws -> AsyncStream<String> {
        let process = Process()
        process.executableURL = binary
        process.arguments = Self.launchArguments

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        // stderr was inherited until 2026-09-09, which is why an argument-parse failure produced a
        // bare initialize timeout and the message naming the bad flag went nowhere. It must be
        // *drained*, not merely piped: an undrained pipe stalls the child once its 64 KB buffer
        // fills, which would be strictly worse than inheriting.
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        let child = Child(
            process: process, stdin: stdinPipe.fileHandleForWriting, continuation: continuation,
            readHandles: [stdoutPipe.fileHandleForReading, stderrPipe.fileHandleForReading])
        let previous = lock.withLock { () -> Child? in
            let existing = current
            current = child
            return existing
        }
        // The caller terminates before it restarts; this covers a start without one, so a replaced
        // child is never left running with its handlers attached.
        if let previous {
            if previous.process.isRunning { previous.process.terminate() }
            finish(previous)
        }

        // Weak on the child as well: once it is replaced and finished nothing else holds it, and a
        // callback that arrives later finds nothing to act on.
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self, weak child] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty, let child else { return }
            self?.ingest(chunk, from: child)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self, weak child] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty, let child else { return }
            self?.appendStderr(chunk, from: child)
        }
        process.terminationHandler = { [weak self, weak child] _ in
            guard let child else { return }
            self?.finish(child)
        }

        try process.run()
        return stream
    }

    public func send(_ line: String) throws {
        let handle = lock.withLock { current?.stdin }
        guard let handle else { throw CocoaError(.fileWriteUnknown) }
        try handle.write(contentsOf: Data((line + "\n").utf8))
    }

    public func terminate() {
        guard let child = lock.withLock({ current }) else { return }
        if child.process.isRunning { child.process.terminate() }
        finish(child)
    }

    // MARK: - stdout framing

    /// Appends bytes to the child's own buffer and yields any complete newline-delimited lines to
    /// its own stream. Runs on the pipe's `DispatchQueue`; buffer access is locked so partial
    /// frames survive across chunks. Bytes from a child that has finished are dropped.
    func ingest(_ chunk: Data, from child: Child) {
        let (lines, continuation) = lock.withLock {
            () -> ([String], AsyncStream<String>.Continuation?) in
            guard let continuation = child.continuation else { return ([], nil) }
            child.buffer.append(chunk)
            var out: [String] = []
            while let newline = child.buffer.firstIndex(of: 0x0A) {
                let lineData = child.buffer[child.buffer.startIndex..<newline]
                child.buffer.removeSubrange(child.buffer.startIndex...newline)
                if let text = String(data: lineData, encoding: .utf8) {
                    let trimmed = text.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { out.append(trimmed) }
                }
            }
            return (out, continuation)
        }
        for line in lines { continuation?.yield(line) }
    }

    /// Keeps the last `stderrTailLimit` bytes the child wrote. Runs on the stderr pipe's own queue,
    /// which is not stdout's — so the critical section is an append and a trim and nothing else. It
    /// must never touch `continuation`: stderr bytes are diagnostics, and yielding them would feed
    /// non-NDJSON garbage into the client's line handler.
    private func appendStderr(_ chunk: Data, from child: Child) {
        lock.withLock {
            child.stderrTail.append(chunk)
            if child.stderrTail.count > Self.stderrTailLimit {
                child.stderrTail.removeFirst(child.stderrTail.count - Self.stderrTailLimit)
            }
        }
    }

    /// First non-empty stderr line of the child started last, capped. Read by `CodexRPCClient` on
    /// the start/initialize failure path so a future argument break names itself.
    public var recentStderr: String? {
        let data = lock.withLock { current?.stderrTail ?? Data() }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let first = text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        guard let first, !first.isEmpty else { return nil }
        return String(first.prefix(300))
    }

    /// Ends one child's stream and detaches its handlers. Safe to call more than once.
    private func finish(_ child: Child) {
        let (continuation, handles) = lock.withLock {
            () -> (AsyncStream<String>.Continuation?, [FileHandle]) in
            let existing = child.continuation
            child.continuation = nil
            let open = child.readHandles
            child.readHandles = []
            return (existing, open)
        }
        for handle in handles { handle.readabilityHandler = nil }
        continuation?.finish()
    }
}
