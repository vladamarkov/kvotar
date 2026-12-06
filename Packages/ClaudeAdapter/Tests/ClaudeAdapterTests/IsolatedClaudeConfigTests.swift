import Foundation
import XCTest

/// Every account adapter a test builds is given its own `~/.claude.json` stand-in: the default
/// path is the real file. Only the live diagnostics, which run on request alone, read the real one.
final class IsolatedClaudeConfigTests: XCTestCase {

    func testNoTestBuildsTheAccountAdapterWithTheDefaultConfigPath() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".swift") && $0 != "LiveDiagnostics.swift" }
        var offenders: [String] = []
        let call = "ClaudeAccountAdapter" + "("
        for name in files {
            let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            var rest = text[...]
            while let start = rest.range(of: call) {
                var depth = 0
                var end = start.lowerBound
                for index in rest[start.lowerBound...].indices {
                    let character = rest[index]
                    if character == "(" { depth += 1 }
                    if character == ")" { depth -= 1; if depth == 0 { end = index; break } }
                }
                let arguments = rest[start.lowerBound...end]
                if arguments.contains("tokenProvider:"), !arguments.contains("localConfigURL:") {
                    offenders.append("\(name): \(arguments.prefix(80))")
                }
                rest = rest[rest.index(after: end)...]
            }
        }
        XCTAssertTrue(offenders.isEmpty, offenders.joined(separator: "\n"))
    }
}
