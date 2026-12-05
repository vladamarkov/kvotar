import Foundation
import XCTest
@testable import CodexAdapter

extension CodexSQLiteMetadataReader {
    /// A reader whose two databases are paths in a new temporary folder that holds nothing, so a
    /// test never opens the real Codex databases in the home folder, which the default reader
    /// reads when they exist.
    static func isolated() -> CodexSQLiteMetadataReader {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-codex-metadata-\(UUID().uuidString)")
        return CodexSQLiteMetadataReader(
            statePath: folder.appendingPathComponent("state_5.sqlite"),
            goalsPath: folder.appendingPathComponent("goals_1.sqlite"))
    }
}

/// Every local adapter a test builds is given a reader: the default one reads the real Codex
/// databases. Only the live diagnostics, which run on request alone, read the real ones.
final class IsolatedMetadataReaderTests: XCTestCase {

    func testNoTestBuildsTheLocalAdapterWithTheDefaultReader() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".swift") && $0 != "LiveDiagnostics.swift" }
        var offenders: [String] = []
        let call = "CodexLocalAdapter" + "("
        for name in files {
            let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            var rest = text[...]
            while let start = rest.range(of: call) {
                // The call's arguments, up to the parenthesis that closes it.
                var depth = 0
                var end = start.lowerBound
                for index in rest[start.lowerBound...].indices {
                    let character = rest[index]
                    if character == "(" { depth += 1 }
                    if character == ")" { depth -= 1; if depth == 0 { end = index; break } }
                }
                let arguments = rest[start.lowerBound...end]
                if !arguments.contains("metadataReader:") {
                    offenders.append("\(name): \(arguments.prefix(80))")
                }
                rest = rest[rest.index(after: end)...]
            }
        }
        XCTAssertTrue(offenders.isEmpty, offenders.joined(separator: "\n"))
    }
}
