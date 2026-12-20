import XCTest
import KvotarCore
@testable import KvotarUI

/// Ruling 28 c: "How did you adjust your work?", shown only after Once, A few times or Often;
/// stored with the answer; one list of choices, which the admin request uses and starts from.
final class PlanCheckFollowUpTests: XCTestCase {

    typealias F = PlanCheckFixtures

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private func panel(_ name: String, _ choices: [PlanCheckChoice]) throws -> PlanCheckPanel {
        try XCTUnwrap(F.fixture(name, table: try PlanCheckTestTable.load(), choices: choices)).panel
    }

    func testShownOnlyAfterAnAnswerThatAsksIt() throws {
        XCTAssertNil(try panel("fits", []).question.followUp)
        XCTAssertNil(try panel("fits", [.answer(.never)]).question.followUp)
        XCTAssertNil(try panel("fits", [.answer(.notSure)]).question.followUp)
        for answer in [WorkAnswer.once, .aFewTimes, .often] {
            let f = try XCTUnwrap(try panel("fits", [.answer(answer)]).question.followUp, "\(answer)")
            XCTAssertEqual(f.title, "How did you adjust your work?")
            XCTAssertEqual(f.hint, "Select all that apply")
            XCTAssertEqual(f.options.map(\.label), ["Waited for a reset", "Switched models", "Switched to another provider",
                                                    "Bought extra credits", "Postponed work",
                                                    "Used less AI to stay within limits"])
            XCTAssertEqual(f.options.map(\.adjustment), WorkAdjustment.allCases)
            XCTAssertEqual(f.chosen, [])
        }
        let chosen = try panel("fits", [.answer(.once), .adjustments([.usedLessAI, .switchedModels])]).question.followUp
        XCTAssertEqual(chosen?.chosen, [.switchedModels, .usedLessAI])
    }

    /// The request offers the same list; the answers given are remembered, not shared: every box
    /// starts unticked, and ticking includes it.
    func testTheRequestUsesTheSameListAndStartsUnticked() throws {
        let p = try panel("company-paid", [.answer(.often), .adjustments([.postponedWork, .waitedForReset])])
        let facts = try XCTUnwrap(p.request?.facts)
        XCTAssertEqual(facts.adjustments, [.waitedForReset, .postponedWork])
        var draft = PlanCheckDraft(facts: facts)
        XCTAssertEqual(draft.adjustments, [])
        XCTAssertFalse(PlanCheckDisplay.message(facts, draft: draft).contains("Because of usage limits"))
        draft.set(.postponedWork, true)
        draft.set(.waitedForReset, true)
        XCTAssertEqual(PlanCheckDisplay.adjustmentOptions.map(\.label), p.question.followUp?.options.map(\.label))
        draft.includeReadings = false
        var message = PlanCheckDisplay.message(facts, draft: draft)
        XCTAssertTrue(message.hasSuffix("Because of usage limits, I waited for a reset and postponed work."), message)
        draft.adjustments = [.switchedProvider, .boughtCredits, .usedLessAI]
        message = PlanCheckDisplay.message(facts, draft: draft)
        XCTAssertTrue(message.hasSuffix(
            "Because of usage limits, I switched to another provider, bought extra credits and used less AI to stay within limits."),
                      message)
        // With no answers, the request starts with none chosen.
        let none = try XCTUnwrap(try panel("company-paid", []).request?.facts)
        XCTAssertEqual(PlanCheckDraft(facts: none).adjustments, [])
    }

    /// Pressing a choice saves it with the answer; pressing it again takes it away.
    @MainActor func testTheChoicesRoundTrip() async throws {
        let table = try PlanCheckTestTable.load()
        let saved = SavedChoices()
        let start = try XCTUnwrap(F.fixture("fits", table: table)).context.now
        let clock = PlanCheckManualClock(start)
        let vm = PlanCheckViewModel(
            tools: [.codex], selected: .codex,
            load: { _, _ in
                let choices = await saved.all
                return .panel(F.fixture("fits", table: table, choices: choices)!.panel)
            },
            save: { _, _, choice in await saved.add(choice) },
            copy: { _ in true }, clock: clock.clock)
        vm.accountChanged(.codex, to: AccountKey(rawValue: "codex:synthetic-window"))
        await vm.idle(.codex)
        XCTAssertNil(vm.panel?.question.followUp)
        await vm.perform(.answer(.aFewTimes))
        await vm.idle(.codex)
        XCTAssertNotNil(vm.panel?.question.followUp)
        for adjustment in [WorkAdjustment.postponedWork, .switchedModels] {
            await vm.perform(.adjustment(adjustment))
            await vm.idle(.codex)
        }
        XCTAssertEqual(vm.panel?.question.followUp?.chosen, [.switchedModels, .postponedWork])
        await vm.perform(.adjustment(.postponedWork))
        await vm.idle(.codex)
        XCTAssertEqual(vm.panel?.question.followUp?.chosen, [.switchedModels])
        await vm.perform(.answer(.aFewTimes))
        await vm.idle(.codex)
        XCTAssertNil(vm.panel?.question.followUp, "cleared with the answer")
        await vm.perform(.answer(.once))
        await vm.idle(.codex)
        XCTAssertEqual(vm.panel?.question.followUp?.chosen, [], "cleared, not kept for the next answer")
        withExtendedLifetime(clock) {}
    }

    /// Two quick presses, the second before the first is saved or read back, keep both.
    @MainActor func testTwoQuickPressesKeepBoth() async throws {
        let table = try PlanCheckTestTable.load()
        let saved = SavedChoices()
        let start = try XCTUnwrap(F.fixture("fits", table: table)).context.now
        let clock = PlanCheckManualClock(start)
        let vm = PlanCheckViewModel(
            tools: [.codex], selected: .codex,
            load: { _, _ in
                let choices = await saved.all
                return .panel(F.fixture("fits", table: table, choices: choices)!.panel)
            },
            save: { _, _, choice in
                try? await Task.sleep(nanoseconds: 50_000_000)
                await saved.add(choice)
            },
            copy: { _ in true }, clock: clock.clock)
        vm.accountChanged(.codex, to: AccountKey(rawValue: "codex:synthetic-window"))
        await vm.idle(.codex)
        await vm.perform(.answer(.once))
        await vm.idle(.codex)
        let first = Task { await vm.perform(.adjustment(.postponedWork)) }
        await Task.yield()
        let second = Task { await vm.perform(.adjustment(.switchedModels)) }
        await first.value
        await second.value
        await vm.idle(.codex)
        XCTAssertEqual(vm.panel?.question.followUp?.chosen, [.switchedModels, .postponedWork])
        // A third press after both are read back takes one away.
        await vm.perform(.adjustment(.postponedWork))
        await vm.idle(.codex)
        XCTAssertEqual(vm.panel?.question.followUp?.chosen, [.switchedModels])
        withExtendedLifetime(clock) {}
    }

    /// A choice, a correction of the answer to one that still asks the follow-up, then another
    /// choice, each before the one before is saved or read back: both choices are kept, as the
    /// stored ones are.
    @MainActor func testAnAnswerPressBetweenTwoChoicesKeepsBoth() async throws {
        let table = try PlanCheckTestTable.load()
        let saved = SavedChoices()
        let start = try XCTUnwrap(F.fixture("fits", table: table)).context.now
        let clock = PlanCheckManualClock(start)
        let vm = PlanCheckViewModel(
            tools: [.codex], selected: .codex,
            load: { _, _ in
                let choices = await saved.all
                return .panel(F.fixture("fits", table: table, choices: choices)!.panel)
            },
            save: { _, _, choice in
                try? await Task.sleep(nanoseconds: 350_000_000)
                await saved.add(choice)
            },
            copy: { _ in true }, clock: clock.clock)
        vm.accountChanged(.codex, to: AccountKey(rawValue: "codex:synthetic-window"))
        await vm.idle(.codex)
        await vm.perform(.answer(.once))
        await vm.idle(.codex)
        let first = Task { await vm.perform(.adjustment(.postponedWork)) }
        try await Task.sleep(nanoseconds: 150_000_000)
        let second = Task { await vm.perform(.answer(.often)) }
        try await Task.sleep(nanoseconds: 150_000_000)
        let third = Task { await vm.perform(.adjustment(.switchedModels)) }
        await first.value
        await second.value
        await third.value
        await vm.idle(.codex)
        XCTAssertEqual(vm.panel?.question.chosen, .often)
        XCTAssertEqual(vm.panel?.question.followUp?.chosen, [.switchedModels, .postponedWork])
        withExtendedLifetime(clock) {}
    }
}
