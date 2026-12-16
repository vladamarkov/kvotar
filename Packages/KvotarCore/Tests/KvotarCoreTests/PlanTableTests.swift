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

    func testAMissingFileGivesNoTable() {
        XCTAssertNil(PlanTable.load(bundle: bundle))
    }

    func testABrokenFileGivesNoTable() throws {
        try Data("{\"version\": 1}".utf8).write(to: directory.appendingPathComponent("plans.json"))
        XCTAssertNil(PlanTable.load(bundle: bundle))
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
