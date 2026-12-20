import XCTest
@testable import KvotarCore

/// Ruling 28 c: "How did you adjust your work?" is stored with the impact answer in the account's
/// `plan_check` value, categories only, with the same lifetime, and cleared with it.
final class WorkAdjustmentTests: XCTestCase {

    func testTheChoicesAndTheirOrder() {
        XCTAssertEqual(WorkAdjustment.allCases, [.waitedForReset, .switchedModels, .switchedProvider,
                                                 .boughtCredits, .postponedWork, .usedLessAI])
        XCTAssertEqual(WorkAdjustment.allCases.map(\.rawValue),
                       ["waited_for_reset", "switched_models", "switched_provider", "bought_credits",
                        "postponed_work", "used_less_ai"])
        XCTAssertEqual(Set(WorkAdjustment.allCases.filter(\.blocksDowngrade)), [.postponedWork, .usedLessAI])
    }

    /// A value saved before the follow-up existed decodes without it; a new one round-trips.
    func testAnOlderValueDecodesWithoutIt() throws {
        let old = try PlanCheckState.decoded(#"{"answer":{"value":"often","at":5,"ended":false}}"#)
        XCTAssertNil(old.adjustments)
        XCTAssertEqual(old.heldAnswer, .often)
        XCTAssertEqual(old.heldAdjustments, [])
        let state = old.applying(.adjustments([.postponedWork, .waitedForReset]), at: 9)
        let round = try PlanCheckState.decoded(try state.encoded())
        XCTAssertEqual(round, state)
        // Kept in the order of the list, whatever order they were chosen in.
        XCTAssertEqual(round.heldAdjustments, [.waitedForReset, .postponedWork])
        XCTAssertTrue(try state.encoded().contains("postponed_work"))
    }

    /// Held only beside an answer of Once, A few times or Often; another answer, or none, clears
    /// it; an answer that ends ends it.
    func testItLivesAndEndsWithTheAnswer() throws {
        var state = PlanCheckState().applying(.answer(.once), at: 10).applying(.adjustments([.usedLessAI]), at: 11)
        XCTAssertEqual(state.heldAdjustments, [.usedLessAI])
        state = state.applying(.answer(.often), at: 12)
        XCTAssertEqual(state.heldAdjustments, [.usedLessAI], "another answer that still asks keeps it")
        XCTAssertNil(state.applying(.answer(.never), at: 13).adjustments)
        XCTAssertNil(state.applying(.answer(.notSure), at: 13).adjustments)
        XCTAssertNil(state.applying(.answer(nil), at: 13).adjustments)
        XCTAssertNil(state.applying(.adjustments([]), at: 13).adjustments)

        let record = PlanOnRecord.read(runs: [], tool: .claude, table: nil, asOf: Date(timeIntervalSince1970: 0))
        let later = state.endingAnswer(asOf: 12 + PlanCheckRules.answerSeconds, record: record)
        XCTAssertEqual(later.answer?.ended, true)
        XCTAssertEqual(later.adjustments?.ended, true)
        XCTAssertEqual(later.heldAdjustments, [])
    }

    /// No follow-up list is written without an answer that asks it in the same state: with no
    /// answer, an answer that doesn't ask it, or one that ended, the list is left as it was.
    func testNoListIsWrittenWithoutAnAnswerThatAsksIt() throws {
        XCTAssertNil(PlanCheckState().applying(.adjustments([.postponedWork]), at: 5).adjustments)
        for answer in [WorkAnswer.never, .notSure] {
            let state = PlanCheckState().applying(.answer(answer), at: 5)
            XCTAssertNil(state.applying(.adjustments([.postponedWork]), at: 6).adjustments, "\(answer)")
        }
        let record = PlanOnRecord.read(runs: [], tool: .claude, table: nil, asOf: Date(timeIntervalSince1970: 0))
        let ended = PlanCheckState().applying(.answer(.often), at: 5)
            .endingAnswer(asOf: 5 + PlanCheckRules.answerSeconds, record: record)
        XCTAssertNil(ended.applying(.adjustments([.postponedWork]), at: 6).adjustments, "an ended answer")
        let held = PlanCheckState().applying(.answer(.once), at: 5).applying(.adjustments([.postponedWork]), at: 6)
        XCTAssertEqual(held.heldAdjustments, [.postponedWork])
    }
    /// One pressed choice flips in the list as it is held when written, the rest left as they
    /// are; without an answer that asks it, nothing is written.
    func testAToggledChoiceFlipsInTheListHeld() {
        let held = PlanCheckState().applying(.answer(.once), at: 5).applying(.adjustments([.postponedWork]), at: 6)
        XCTAssertEqual(held.applying(.toggledAdjustment(.switchedModels), at: 7).heldAdjustments,
                       [.switchedModels, .postponedWork])
        XCTAssertEqual(held.applying(.toggledAdjustment(.postponedWork), at: 7).heldAdjustments, [])
        XCTAssertNil(held.applying(.toggledAdjustment(.postponedWork), at: 7).adjustments)
        XCTAssertNil(PlanCheckState().applying(.answer(.never), at: 5)
            .applying(.toggledAdjustment(.postponedWork), at: 6).adjustments)
    }
}
