import XCTest
import KvotarCore
@testable import ClaudeAdapter

/// The Claude desktop app's file of past limit readings, read on its own
/// (docs/spec/stops-and-plan-check.md, "What is imported from the Claude desktop app"). Every
/// file is synthetic.
final class ClaudePastLimitsTests: XCTestCase {

    private let live = UUID(uuidString: "cccccccc-3333-4333-8333-333333333333")!
    private let other = "dddddddd-4444-4444-8444-444444444444"
    private let account = AccountKey(rawValue: "claude:synthetic")

    private func file(version: String = "2", _ samples: [String]) -> Data {
        Data(#"{"version":\#(version),"samples":[\#(samples.joined(separator: ","))]}"#.utf8)
    }

    private func sample(t: String = "1780000000185", org: String? = nil, fh: String = "12",
                        sd: String = "40") -> String {
        let organization = org.map { #""\#($0)""# } ?? #""\#(live.uuidString.lowercased())""#
        return #"{"t":\#(t),"org":\#(organization),"u":{"fh":\#(fh),"sd":\#(sd),"xu":3}}"#
    }

    private func read(_ data: Data) -> PastLimitFileRead {
        ClaudePastLimits.readings(in: data, organization: live, account: account)
    }

    private func readings(_ data: Data) -> [PastLimitReading] {
        guard case .read(let found) = read(data) else {
            XCTFail("not read")
            return []
        }
        return found
    }

    func testKeepsOnlyTheLiveOrganization() {
        let found = readings(file([
            sample(),
            sample(t: "1780000900000", org: live.uuidString.uppercased()),
            sample(t: "1780001800000", org: other),
            #"{"t":1780002700000,"u":{"fh":1,"sd":2}}"#,
            sample(t: "1780003600000", org: "not-a-uuid"),
        ]))
        XCTAssertEqual(Set(found.map(\.readAt)), [1_780_000_000, 1_780_000_900],
                       "the same organization in either spelling, and nothing else")
        XCTAssertTrue(found.allSatisfy { $0.account == account })
    }

    func testRowsHaveFixedWidthsAndNoResetOrPlan() {
        XCTAssertEqual(readings(file([sample()])), [
            PastLimitReading(tool: .claude, source: .claudeApp, account: account,
                             readAt: 1_780_000_000, slot: .primary, usedPct: 12,
                             windowSeconds: 18_000),
            PastLimitReading(tool: .claude, source: .claudeApp, account: account,
                             readAt: 1_780_000_000, slot: .secondary, usedPct: 40,
                             windowSeconds: 604_800),
        ])
    }

    func testABadSampleLosesThatSample() {
        let found = readings(file([
            "7", #""text""#, sample(t: #""soon""#), sample(t: "null"),
            sample(fh: "-1", sd: #""40""#), sample(fh: "null", sd: "105"),
            sample(t: "1e300"),
        ]))
        XCTAssertEqual(found.map(\.usedPct), [105])
        XCTAssertEqual(found.map(\.slot), [.secondary])
    }

    func testEachFileShape() {
        XCTAssertEqual(read(Data("not json".utf8)), .notRead(.notJSON))
        XCTAssertEqual(read(Data("[1,2]".utf8)), .notRead(.notJSON))
        XCTAssertEqual(read(file(version: "3", [sample()])), .notRead(.unknownVersion))
        XCTAssertEqual(read(file(version: "true", [sample()])), .notRead(.unknownVersion))
        XCTAssertEqual(read(Data(#"{"samples":[]}"#.utf8)), .notRead(.unknownVersion))
        XCTAssertEqual(read(Data(#"{"version":2}"#.utf8)), .notRead(.notJSON))
        XCTAssertEqual(read(file([])), .read([]))
        // Version 1 names no organization: read to its end, and nothing kept.
        XCTAssertEqual(read(file(version: "1", [#"{"t":1780000000000,"u":{"fh":1,"sd":2}}"#])),
                       .read([]))
    }
}
