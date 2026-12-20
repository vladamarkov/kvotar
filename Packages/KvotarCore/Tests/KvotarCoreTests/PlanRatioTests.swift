import XCTest
@testable import KvotarCore

/// Plan ratios (ruling 3; docs/spec/plan-check-v2.md, "Compare plans"): one per directed pair and
/// limit, stated or derived, with its source and date. Stale, conflicting or missing gives no
/// number, and every pair not listed gets the custom comparison only.
final class PlanRatioTests: XCTestCase {

    func shipped() throws -> PlanTable {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/plans.json")
        return try JSONDecoder().decode(PlanTable.self, from: Data(contentsOf: url))
    }

    let asOf = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!

    /// Exactly the ratios that may ship, each from its page.
    func testOnlyTheRulingsRatiosShip() throws {
        let table = try shipped()
        let found = Set(table.planRatios.map {
            "\($0.from)>\($0.to):\($0.model.map { "\($0) " } ?? "")\($0.limit)=\($0.ratio):\($0.basis.rawValue)"
        })
        XCTAssertEqual(found, [
            "claude-pro>claude-max:weekly=5.0:stated",
            "claude-pro>claude-max:five_hour=5.0:stated",
            "claude-pro>claude-ultra:weekly=10.0:stated",
            "claude-max>claude-ultra:weekly=2.0:derived",
            // Ruling 28 e: both plans let Fable use up to half the weekly limit, and Ultra's
            // weekly limit is twice Max's. Always an estimate; Pro has no pair.
            "claude-max>claude-ultra:Fable weekly=2.0:derived",
            "claude-team-standard>claude-team-premium:five_hour=5.0:derived",
        ])
        for ratio in table.planRatios {
            XCTAssertNotNil(table.row(ratio.from))
            XCTAssertNotNil(table.row(ratio.to))
            XCTAssertTrue(ratio.source.supports.contains("plan_ratios"))
            XCTAssertEqual(ratio.source.readOn, ratio.model == nil ? "2026-12-16" : "2026-12-19")
        }
        let fable = try XCTUnwrap(table.planRatios.first { $0.model == "Fable" })
        XCTAssertEqual(fable.source.url, "https://support.claude.com/en/articles/15424964-claude-fable-models-on-your-plan")
        XCTAssertTrue(fable.source.note?.contains("https://claude.com/pricing") == true)
        XCTAssertTrue(table.planRatios.allSatisfy { !$0.from.hasPrefix("codex") }, "Codex: custom only")
        XCTAssertNil(table.planRatios.first { $0.from == "claude-team-standard" && $0.limit == "weekly" })
        // Ultra has no 5-hour limit for a verified account: stated, never "unlimited".
        XCTAssertEqual(table.absentLimits.map { "\($0.plan):\($0.limit):\($0.condition)" },
                       ["claude-ultra:five_hour:verified_account"])
        XCTAssertEqual(table.creditOnlyModels.map { "\($0.plan):\($0.model)" }, ["claude-pro:Fable"])
        // larger_limits states order only: no entry carries a figure.
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/plans.json")
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let larger = try XCTUnwrap(raw["larger_limits"] as? [[String: Any]])
        XCTAssertFalse(larger.isEmpty)
        for entry in larger {
            XCTAssertTrue(Set(entry.keys).isDisjoint(with: ["ratio", "multiple", "factor"]), "\(entry)")
        }
    }

    /// Either direction, with its basis; stale, conflicting or missing: no number.
    func testTheLookup() throws {
        let table = try shipped()
        XCTAssertEqual(table.ratio(from: "claude-pro", to: "claude-max", limit: "weekly", asOf: asOf),
                       .value(5, basis: .stated))
        XCTAssertEqual(table.ratio(from: "claude-max", to: "claude-pro", limit: "five_hour", asOf: asOf),
                       .value(0.2, basis: .stated))
        XCTAssertEqual(table.ratio(from: "claude-ultra", to: "claude-max", limit: "weekly", asOf: asOf),
                       .value(0.5, basis: .derived))
        XCTAssertEqual(table.ratio(from: "claude-pro", to: "claude-ultra", limit: "five_hour", asOf: asOf),
                       .none(.missing))
        // A model's own ratio is looked up by its name, and never stands for the account's. Read
        // on 2026-12-19: asked from that day on.
        let read = ISO8601DateFormatter().date(from: "2026-12-19T12:00:00Z")!
        XCTAssertEqual(table.ratio(from: "claude-max", to: "claude-ultra", limit: "weekly", model: "Fable", asOf: read),
                       .value(2, basis: .derived))
        XCTAssertEqual(table.ratio(from: "claude-max", to: "claude-ultra", limit: "weekly", asOf: read),
                       .value(2, basis: .derived))
        XCTAssertEqual(table.ratio(from: "claude-pro", to: "claude-max", limit: "weekly", model: "Fable", asOf: asOf),
                       .none(.missing))
        // A model's ratio holds in the listed direction only.
        XCTAssertEqual(table.modelRatio(current: "claude-max", target: "claude-ultra", model: "Fable", asOf: read),
                       .value(2, basis: .derived))
        XCTAssertEqual(table.modelRatio(current: "claude-ultra", target: "claude-max", model: "Fable", asOf: read),
                       .none(.missing))
        XCTAssertEqual(table.ratio(from: "claude-ultra", to: "claude-max", limit: "weekly", model: "Fable", asOf: read),
                       .none(.missing))
        XCTAssertEqual(table.ratio(from: "claude-max", to: "claude-ultra", limit: "weekly", model: "m1", asOf: asOf),
                       .none(.missing))
        XCTAssertEqual(table.ratio(from: "codex-plus", to: "codex-pro-100", limit: "weekly", asOf: asOf),
                       .none(.missing))
        // Read on 2026-12-16: day 90 still holds, day 91 is stale.
        let day90 = ISO8601DateFormatter().date(from: "2027-03-16T12:00:00Z")!
        XCTAssertEqual(table.ratio(from: "claude-pro", to: "claude-max", limit: "weekly", asOf: day90),
                       .value(5, basis: .stated))
        let late = ISO8601DateFormatter().date(from: "2027-03-17T12:00:00Z")!
        XCTAssertEqual(table.ratio(from: "claude-pro", to: "claude-max", limit: "weekly", asOf: late),
                       .none(.stale))

        let json = """
            {"version": "t", "checked": "2026-12-16", "plans": [], "larger_limits": [], "saved_resets": [],
             "plan_ratios": [
              {"from": "a", "to": "b", "limit": "weekly", "ratio": 5, "basis": "stated",
               "source": {"url": "u", "read_on": "2026-12-16", "supports": ["plan_ratios"]}},
              {"from": "b", "to": "a", "limit": "weekly", "ratio": 0.25, "basis": "stated",
               "source": {"url": "u", "read_on": "2026-12-16", "supports": ["plan_ratios"]}}]}
            """
        let conflicting = try JSONDecoder().decode(PlanTable.self, from: Data(json.utf8))
        XCTAssertEqual(conflicting.ratio(from: "a", to: "b", limit: "weekly", asOf: asOf), .none(.conflicting))
        XCTAssertTrue(conflicting.absentLimits.isEmpty, "older tables decode without the new lists")
    }
}
