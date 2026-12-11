import Foundation
import libzstd

/// Decodes a zstd file as a stream, a fixed amount at a time: the compressed Codex session logs
/// (`.jsonl.zst`, docs/spec/local-usage.md). The only file that imports the zstd library, and it
/// calls the decoder alone; a unit test keeps every other zstd name out of the app's sources.
///
/// No buffer grows with the file or with what it decodes to: input is read `inputSize` bytes at
/// a time, and each call to `next()` hands back at most `outputSize` decoded bytes. Nothing is
/// written to disk. The largest window a frame may ask for is set explicitly to the library's
/// own default, so a damaged or hostile header cannot make the decoder reserve more.
final class ZstdStreamReader {

    /// How the stream ended. Bytes decoded before a failure were already handed out.
    enum End: Equatable, Sendable {
        /// Every frame was complete and the input is exhausted.
        case finished
        /// The bytes are not valid zstd: a decode error, a frame cut short, an empty file, or
        /// something after the last frame that is not one.
        case malformed
        /// Reading the file failed: what it holds is not known.
        case readFailed
    }

    /// The library's default largest window (`ZSTD_WINDOWLOG_LIMIT_DEFAULT`, 1 << 27 bytes),
    /// written out because the constant sits in the library's unstable section.
    static let windowLogMax: Int32 = 27

    private let handle: FileHandle
    private let read: (FileHandle, Int) throws -> Data?
    private let inputSize: Int
    private let outputSize: Int
    private let context: OpaquePointer

    private var input = Data()
    private var inputPos = 0
    private var inputEnded = false
    private var sawInput = false
    /// The last call finished a frame and has nothing more to give.
    private var frameComplete = false
    /// The last call filled its output: the decoder may still hold bytes for the next call.
    private var outputWasFull = false

    /// How the stream ended; nil while it can still give bytes.
    private(set) var end: End?

    /// `read` is the one read call, replaceable by tests to make a read fail part way.
    init?(handle: FileHandle,
          inputSize: Int = 128 * 1024,
          outputSize: Int = 256 * 1024,
          read: @escaping (FileHandle, Int) throws -> Data? = { try $0.read(upToCount: $1) }) {
        guard let context = ZSTD_createDCtx() else { return nil }
        if ZSTD_isError(ZSTD_DCtx_setParameter(context, ZSTD_d_windowLogMax,
                                               Self.windowLogMax)) != 0 {
            ZSTD_freeDCtx(context)
            return nil
        }
        self.context = context
        self.handle = handle
        self.read = read
        self.inputSize = max(1, inputSize)
        self.outputSize = max(1, outputSize)
    }

    deinit { ZSTD_freeDCtx(context) }

    /// The next decoded bytes, never more than `outputSize`; nil once the stream has ended
    /// (`end` then says how).
    func next() -> Data? {
        guard end == nil else { return nil }
        while true {
            if inputPos == input.count && !outputWasFull {
                if inputEnded {
                    end = sawInput && frameComplete ? .finished : .malformed
                    return nil
                }
                let chunk: Data?
                do { chunk = try read(handle, inputSize) } catch {
                    end = .readFailed
                    return nil
                }
                guard let chunk, !chunk.isEmpty else {
                    inputEnded = true
                    continue
                }
                sawInput = true
                input = chunk
                inputPos = 0
            }
            let flushing = outputWasFull
            var output = Data(count: outputSize)
            let result: (code: Int, consumed: Int, produced: Int) = output.withUnsafeMutableBytes { out in
                input.withUnsafeBytes { inBytes in
                    var inBuffer = ZSTD_inBuffer(src: inBytes.baseAddress, size: inBytes.count,
                                                 pos: inputPos)
                    var outBuffer = ZSTD_outBuffer(dst: out.baseAddress, size: out.count, pos: 0)
                    let code = ZSTD_decompressStream(context, &outBuffer, &inBuffer)
                    return (ZSTD_isError(code) != 0 ? -1 : Int(code), inBuffer.pos, outBuffer.pos)
                }
            }
            guard result.code >= 0 else {
                end = .malformed
                return nil
            }
            // The decoder always takes input or gives output, except when a call made only to
            // empty its buffer finds nothing left; any other call that did neither would
            // repeat forever, so it is read as damage.
            let progressed = result.consumed != inputPos || result.produced > 0
                || result.code == 0
            inputPos = result.consumed
            frameComplete = result.code == 0
            outputWasFull = result.produced == outputSize
            if result.produced > 0 {
                output.count = result.produced
                return output
            }
            if !progressed && !flushing {
                end = .malformed
                return nil
            }
        }
    }
}
