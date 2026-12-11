import Foundation

/// Makes valid zstd frames for tests without an encoder: the content is stored in raw blocks,
/// which every decoder reads, with the content size in the frame header as Codex writes it. The
/// app never encodes; a test that needs real compressed blocks uses a committed fixture made with
/// the stock `zstd` tool. Repeated in each test target that needs it: targets cannot share code.
enum ZstdTestFrame {
    static func make(_ content: Data) -> Data {
        var out = Data([0x28, 0xB5, 0x2F, 0xFD])
        // Frame header: an 8-byte content size, a single segment (the window is the content).
        out.append(0xE0)
        var size = UInt64(content.count).littleEndian
        withUnsafeBytes(of: &size) { out.append(contentsOf: $0) }
        let maxBlock = 128 * 1024
        var offset = 0
        repeat {
            let length = min(maxBlock, content.count - offset)
            let last = offset + length == content.count
            // Block header: last-block bit, type 0 (raw), then the size.
            let header = UInt32(length) << 3 | (last ? 1 : 0)
            out.append(contentsOf: [UInt8(header & 0xFF), UInt8((header >> 8) & 0xFF),
                                    UInt8((header >> 16) & 0xFF)])
            out.append(content[content.startIndex + offset ..< content.startIndex + offset + length])
            offset += length
        } while offset < content.count
        return out
    }

    static func make(_ text: String) -> Data { make(Data(text.utf8)) }
}
