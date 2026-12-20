import XCTest
@testable import KvotarCore

/// The plan table the app ships, `Resources/plans.json` (docs/spec/stops-and-plan-check.md, "The
/// plan table"). A change to a price or a neighbour fails here until the test is moved with it,
/// and a table left unread for 90 days fails too: re-read the pages and re-stamp `checked`.
final class ShippedPlanTableTests: XCTestCase {

    private func shipped() throws -> PlanTable {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }  // …/KvotarCoreTests/Tests/KvotarCore/Packages/<repo root>
        let file = url.appendingPathComponent("Resources/plans.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path),
                      "Resources/plans.json is missing at \(file.path)")
        return try JSONDecoder().decode(PlanTable.self, from: try Data(contentsOf: file))
    }

    func testIdsAreUniqueAndEveryNeighbourIsARealRow() throws {
        let table = try shipped()
        let ids = table.plans.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "duplicate ids")
        for row in table.plans {
            XCTAssertTrue(["claude", "codex"].contains(row.tool), row.id)
            XCTAssertFalse(row.match.isEmpty, "\(row.id) matches nothing")
            XCTAssertFalse(row.match.contains { $0.isEmpty }, "\(row.id) has an empty field set")
            for neighbour in [row.smaller, row.larger] {
                if let id = neighbour.planId {
                    let other = try XCTUnwrap(table.row(id), "\(row.id) names \(id)")
                    XCTAssertEqual(other.tool, row.tool, "\(row.id) → \(id) crosses tools")
                    XCTAssertNotEqual(id, row.id)
                }
            }
            // Neighbours agree both ways. The one exception: Go's smaller plan is `none`, as
            // Free is never advised.
            if let larger = row.larger.planId {
                let back = table.row(larger)?.smaller
                if row.id == "codex-free" {
                    XCTAssertEqual(back, PlanTable.Neighbour.none, "Free is never advised")
                } else {
                    XCTAssertEqual(back, .plan(row.id), "\(row.id) ↔ \(larger)")
                }
            }
        }
        for statement in table.largerLimits {
            XCTAssertNotNil(table.row(statement.from), statement.from)
            XCTAssertNotNil(table.row(statement.to), statement.to)
        }
        for statement in table.savedResets {
            XCTAssertNotNil(table.row(statement.plan), statement.plan)
        }
    }

    /// Only Max with Ultra, and the two Team seats, share an identical field set: the tier tells
    /// them apart, and one value is confirmed, for Max alone. This compares field sets as written; an
    /// answer whose fields contradict each other is resolved by the plan on record, not here.
    func testOnlyTheTwoKnownPairsOverlap() throws {
        let table = try shipped()
        var pairs: Set<[String]> = []
        for a in table.plans {
            for b in table.plans where a.id < b.id && a.overlaps(b) {
                pairs.insert([a.id, b.id])
            }
        }
        XCTAssertEqual(pairs, [["claude-max", "claude-ultra"],
                               ["claude-team-premium", "claude-team-standard"]])
        for id in ["claude-max", "claude-ultra", "claude-team-standard", "claude-team-premium"] {
            let row = try XCTUnwrap(table.row(id))
            XCTAssertTrue(row.tierDecidesPrice, id)
            XCTAssertEqual(row.tiers, id == "claude-max" ? ["default_claude_max_5x"] : [],
                           "\(id): only Max's one tier is confirmed")
        }
        let note = try XCTUnwrap(table.row("claude-max")?.sources.first { $0.supports.contains("tiers") })
        XCTAssertEqual(note.note, "Confirmed on a Max account. The page says five times Pro.")
    }

    func testEverySourceHasAnAddressAndADateAndTheTableIsAtMost90DaysOld() throws {
        let table = try shipped()
        func fresh(_ stamp: String, _ what: String) {
            guard let age = PlanTable.ageInDays(of: stamp) else {
                return XCTFail("\(what): '\(stamp)' is not a day")
            }
            XCTAssertTrue((0...PlanTable.stalenessLimitDays).contains(age),
                          "\(what) read on \(stamp), \(age) days ago: read the pages again")
        }
        fresh(table.checked, "the plan table")
        var sources = table.plans.flatMap { $0.sources + [$0.credits.source].compactMap { $0 } }
        sources += table.largerLimits.map(\.source) + table.savedResets.map(\.source)
        for source in sources {
            XCTAssertTrue(source.url.hasPrefix("https://"), source.url)
            XCTAssertNotNil(URL(string: source.url), source.url)
            fresh(source.readOn, source.url)
            XCTAssertFalse(source.supports.isEmpty, source.url)
        }
        for row in table.plans {
            XCTAssertFalse(row.sources.isEmpty, "\(row.id) has no source")
            if let price = row.price {
                fresh(price.from, "\(row.id)'s price")
                XCTAssertTrue(row.sources.contains { $0.supports.contains("price") },
                              "\(row.id) has a price and no page for it")
            }
            if row.credits.value != .unknown {
                XCTAssertNotNil(row.credits.source, "\(row.id): credits without a page")
            }
        }
    }

    /// The monthly list prices as published on 2026-12-16, in USD.
    func testPricesAsPublished() throws {
        let table = try shipped()
        let expected: [String: String?] = [
            "codex-free": "0", "codex-go": "8", "codex-plus": "20",
            "codex-pro-100": "100", "codex-pro-200": "200", "codex-pro-500": "500",
            "codex-business": nil, "codex-business-premium": nil, "codex-workspace": nil,
            "claude-pro": "20", "claude-max": "100", "claude-ultra": "200",
            "claude-team-standard": nil, "claude-team-premium": nil, "claude-enterprise": nil,
        ]
        XCTAssertEqual(Set(table.plans.map(\.id)), Set(expected.keys))
        for row in table.plans {
            XCTAssertEqual(row.price?.amount, expected[row.id] ?? nil, row.id)
            if let price = row.price {
                XCTAssertEqual(price.currency, "USD", row.id)
                XCTAssertNotNil(price.value, row.id)
            }
        }
    }

    func testTheWireValuesAndTheNeighbours() throws {
        let table = try shipped()
        func plan(_ value: String) -> String? {
            table.plans.first { $0.match.contains(["plan_type": .text(value)]) }?.id
        }
        XCTAssertEqual(plan("prolite"), "codex-pro-100")
        XCTAssertEqual(plan("pro"), "codex-pro-200")
        XCTAssertEqual(plan("promax"), "codex-pro-500")
        XCTAssertEqual(plan("team"), "codex-business")
        XCTAssertEqual(plan("self_serve_business_prolite"), "codex-business-premium")
        XCTAssertEqual(plan("business"), "codex-workspace", "never matched by its label")
        XCTAssertNil(table.row("codex-workspace")?.name, "the popover badge names it")
        XCTAssertEqual(table.row("codex-go")?.smaller, PlanTable.Neighbour.none,
                       "Free is never advised")
        XCTAssertEqual(table.row("claude-pro")?.smaller, PlanTable.Neighbour.none)
        XCTAssertEqual(table.row("codex-business")?.largerIfSeatConfirmed, true)
        XCTAssertEqual(table.row("claude-team-standard")?.largerIfSeatConfirmed, true)
        XCTAssertEqual(table.row("codex-business")?.smaller, PlanTable.Neighbour.unknown)
        XCTAssertEqual(table.row("codex-plus")?.credits.value, .yes)
        XCTAssertEqual(table.row("codex-go")?.credits.value, .unknown, "no page says")
    }

    /// Exact pairs only. OpenAI compares Plus with Pro only as a family, so that pair is out.
    func testOnlyTheStatedLargerLimitPairs() throws {
        let table = try shipped()
        let pairs = table.largerLimits.map { "\($0.from)>\($0.to):\($0.limits.joined(separator: "+"))" }
        XCTAssertEqual(Set(pairs), [
            "claude-pro>claude-max:five_hour+weekly",
            "claude-pro>claude-ultra:weekly",
            "codex-pro-100>codex-pro-200:weekly",
            "codex-pro-200>codex-pro-500:weekly",
        ])
    }

    /// What a saved reset restores to 100 %, per plan, as the provider's page lists it. One saved
    /// reset renews several limits only for Plus. `team` does not say its seat type, so the
    /// statement for Business Standard is not applied to it. No model limit is ever named.
    func testSavedResetsCoverWhatThePageLists() throws {
        let table = try shipped()
        let covered = Dictionary(uniqueKeysWithValues: table.savedResets.map { ($0.plan, $0.limits) })
        XCTAssertEqual(covered, [
            "codex-go": ["monthly"],
            "codex-plus": ["five_hour", "weekly"],
            "codex-pro-100": ["weekly"],
            "codex-pro-200": ["weekly"],
            "codex-pro-500": ["weekly"],
            "codex-business-premium": ["weekly"],
        ])
        XCTAssertFalse(table.savedResets.contains { $0.plan == "codex-business" })
    }

    /// Whole UTC days, 0 to 90: a stamp in the future fails, day 90 passes to its last second,
    /// day 91 fails from its first.
    func testTheAgeRuleCountsWholeUTCDays() throws {
        let stamp = "2026-12-16"
        func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
        XCTAssertEqual(PlanTable.ageInDays(of: stamp, asOf: at("2026-12-15T23:59:59Z")), -1)
        XCTAssertEqual(PlanTable.ageInDays(of: stamp, asOf: at("2026-12-16T00:00:00Z")), 0)
        XCTAssertEqual(PlanTable.ageInDays(of: stamp, asOf: at("2027-03-16T00:00:01Z")), 90)
        XCTAssertEqual(PlanTable.ageInDays(of: stamp, asOf: at("2027-03-16T23:59:59Z")), 90)
        XCTAssertEqual(PlanTable.ageInDays(of: stamp, asOf: at("2027-03-17T00:00:00Z")), 91)
        for bad in ["2026-13-40", "2026-12", "16-12-2026x", "", "2026--16"] {
            XCTAssertNil(PlanTable.ageInDays(of: bad), bad)
        }
    }
}
