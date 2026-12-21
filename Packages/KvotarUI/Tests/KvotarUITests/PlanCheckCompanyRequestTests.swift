import XCTest
import KvotarCore
@testable import KvotarUI

/// The company request (docs/spec/plan-check-v2.md, "Who can act"): a short ask the developer can
/// edit, only the selected evidence for that issue and account, empty fields left out, a neutral
/// question where nothing supports an ask, copied and never sent.
final class PlanCheckCompanyRequestTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private func panel(_ name: String, _ choices: [PlanCheckChoice] = []) throws -> PlanCheckPanel {
        try XCTUnwrap(PlanCheckFixtures.fixture(name, table: PlanCheckTestTable.load(), choices: choices), name).panel
    }

    static let neutralAsk = "Could you tell me which usage limits apply to my Codex account, and what options there are if I need more?"
    static let neutralMessage = "Hi,\n\n\(neutralAsk)\n\nThanks!"

    /// A company pays and no limit gave a reason: no inferred need, a neutral question behind a
    /// plain link, with no readings.
    func testACompanyAccountWithNoHitsGetsANeutralQuestion() throws {
        let p = try panel("fits", [.payer(.company)])
        XCTAssertEqual(p.advice, .link(note: nil, label: "Write to your admin", opens: .request))
        let request = try XCTUnwrap(p.request)
        XCTAssertTrue(request.neutral)
        XCTAssertEqual(request.facts.asks, [Self.neutralAsk])
        XCTAssertEqual(request.facts.readings, [])
        XCTAssertNil(request.facts.amount)
        let draft = PlanCheckDraft(facts: request.facts)
        XCTAssertEqual(PlanCheckDisplay.message(request.facts, draft: draft), Self.neutralMessage)
        // The developer pays: nothing to ask anyone.
        let mine = try panel("fits")
        XCTAssertNil(mine.request)
        XCTAssertEqual(mine.advice, .none)
        // Evidence supports an ask: the ask, never the neutral question.
        XCTAssertEqual(try panel("company-paid").request?.neutral, false)
    }

    /// The ask can be edited; the readings follow only while ticked; an empty ask or an empty
    /// part is left out, never a blank paragraph.
    func testTheAskIsEditableAndEmptyPartsAreLeftOut() throws {
        let facts = try XCTUnwrap(try panel("weekly-company-blocked").request?.facts)
        var draft = PlanCheckDraft(facts: facts)
        XCTAssertEqual(PlanCheckDisplay.writtenAsk(facts, draft: draft), """
            Hi,

            My Claude weekly limit ran out in 2 of the last 4 completed weeks and again on Mar 19. \
            Could you check which Claude seat I have, and whether a larger one is available?

            Thanks!
            """)
        draft.editedAsk = "  Could we talk about the Claude seat?  "
        let readings = ([facts.readingsHeading] + facts.readings).joined(separator: "\n")
        XCTAssertEqual(PlanCheckDisplay.message(facts, draft: draft),
                       "Could we talk about the Claude seat?\n\n" + readings)
        draft.includeReadings = false
        XCTAssertEqual(PlanCheckDisplay.message(facts, draft: draft), "Could we talk about the Claude seat?")
        draft.editedAsk = " \n "
        draft.includeReadings = true
        XCTAssertEqual(PlanCheckDisplay.message(facts, draft: draft), readings, "no empty first paragraph")
        draft.includeReadings = false
        XCTAssertEqual(PlanCheckDisplay.message(facts, draft: draft), "")
    }
}
