import XCTest
@testable import KvotarCore

/// Loading the plan table from a bundle: a missing or broken file gives no table and one log line,
/// and a good one decodes. Synthetic bundles only.
final class PlanTableTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-plan-table-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private var bundle: Bundle { Bundle(url: directory)! }

    /// The lines `body` wrote to a private log file.
    private func logged(_ body: () -> Void) throws -> [String] {
        let basename = "plan-table-\(UUID().uuidString.prefix(8))"
        let url = Logger.logFileURL(basename: basename)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        Logger.useLogFile(basename: basename)
        defer { Logger.useLogFile(basename: ProductIdentity.logBasename) }
        body()
        let drained = expectation(description: "log write drained")
        Logger.currentFileWriterForTesting.drainForTesting { drained.fulfill() }
        wait(for: [drained], timeout: 5)
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    func testAMissingFileGivesNoTableAndOneLine() throws {
        let lines = try logged { XCTAssertNil(PlanTable.load(bundle: bundle)) }
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines.first?.contains("plans.json not found") == true, "\(lines)")
    }

    func testABrokenFileGivesNoTableAndOneLineWithoutItsText() throws {
        let marker = "BROKEN-PLAN-MARKER"
        try Data("{\"version\": \"\(marker)\"}".utf8)
            .write(to: directory.appendingPathComponent("plans.json"))
        let lines = try logged { XCTAssertNil(PlanTable.load(bundle: bundle)) }
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines.first?.contains("plans.json decode failed") == true, "\(lines)")
        XCTAssertFalse(lines.joined().contains(marker), "the file's text reached the log")
    }

    func testAGoodFileLoads() throws {
        let json = """
            {"version": "0.0.1", "checked": "2026-12-16",
             "plans": [{"id": "a", "tool": "codex", "name": "A",
                        "match": [{"plan_type": "a"}, {"has_claude_pro": true}],
                        "tier_decides_price": false,
                        "price": {"amount": "12.5", "currency": "USD", "from": "2026-12-16",
                                  "until": null},
                        "payer": "developer", "chosen_by": "developer",
                        "smaller": "none", "larger": "unknown",
                        "credits": {"value": "unknown"}, "sources": []}],
             "larger_limits": [], "saved_resets": []}
            """
        try Data(json.utf8).write(to: directory.appendingPathComponent("plans.json"))
        let table = try XCTUnwrap(PlanTable.load(bundle: bundle))
        let row = try XCTUnwrap(table.row("a"))
        XCTAssertEqual(row.match, [["plan_type": .text("a")], ["has_claude_pro": .flag(true)]])
        XCTAssertEqual(row.price?.value, Decimal(string: "12.5"))
        XCTAssertEqual(row.smaller, PlanTable.Neighbour.none)
        XCTAssertEqual(row.larger, PlanTable.Neighbour.unknown)
        XCTAssertFalse(row.largerIfSeatConfirmed)
    }
}
