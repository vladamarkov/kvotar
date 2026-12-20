import XCTest
@testable import KvotarCore

/// Who reset a limit, kept apart from how much came back (docs/spec/plan-check-v2.md, "Early
/// resets", "Usage across a reset"). The user's word names who acted; it never supplies a reading,
/// a zero baseline or a rescue.
final class ResetAnswerTests: PlanCheckRuleTestCase {

    private let weekly = PlanCheckLimit(slot: "secondary", seconds: 604_800)
    private let fiveHour = PlanCheckLimit(slot: "primary", seconds: 18_000)

    /// A quiet history to day 55, then 0 → 84 → 35 → 46 in the newest week, with no saved-reset
    /// count. `five` makes the 5-hour limit fall at the same moment.
    private func dropHistory(_ account: AccountKey = AccountKey(rawValue: "codex:synthetic-a"),
                             five: Bool = false) async throws {
        try await history(to: 55 * day, account: account)
        let fall = 58 * day + 2 * minute
        for (at, used, reset) in [(56 * day, 0.0, 60 * day), (58 * day, 84, 60 * day),
                                  (fall, 35, fall + 7 * day), (59 * day, 46, fall + 7 * day)] {
            let fiveHourLimit = five ? L(at == fall ? 0 : 60, at < fall ? 58 * day + hour : fall + 5 * hour) : nil
            try await write(codex(five: fiveHourLimit, weekly: L(used, reset), account: account, at: at), at: at)
        }
    }

    /// On Codex the drop moved the deadline: the window ended early (docs/spec/plan-check-v2.md,
    /// "Weeks"). With 84 % just before it and no count, the answer decides whether it was pressure:
    /// Yes is, No and Not sure are not. It never says how much came back.
    func testAConfirmationChangesWhoNotHowMuch() async throws {
        try await dropHistory()
        let before = try await check(asOf: 60 * day)
        let event = try XCTUnwrap(before.resets.first { $0.reset.limit == weekly })
        XCTAssertNil(event.answer)
        XCTAssertTrue(event.asks, "nothing proves who reset it")
        XCTAssertNil(event.reset.rescue, "an early end at 84 %: neither way")
        XCTAssertEqual(event.reset.windowEnd?.percent, 84)

        for value in [PlanCheckState.ResetAnswer.Value.confirmed, .denied, .notSure] {
            let state = PlanCheckState().answeringReset(event.reset, value: value, at: time(60 * day))
            let after = try await check(asOf: 60 * day, state: state)
            if value == .notSure {
                XCTAssertEqual(after.evidence.weeks.limits, before.evidence.weeks.limits, "\(value)")
                XCTAssertEqual(after.conclusion, before.conclusion, "\(value)")
            }
            if value == .denied {
                // Ruling 23c: No means the provider reset it, so nothing in that window is
                // pressure, not even a possibly tight sum.
                let window = after.evidence.weeks.limit(weekly)?.weeks.first { $0.week.endedEarly }
                XCTAssertEqual(window?.possiblyTight, false)
                XCTAssertNil(window?.mark)
            }
            let answered = try XCTUnwrap(after.resets.first { $0.reset.limit == weekly })
            XCTAssertEqual(answered.answer, value)
            XCTAssertFalse(answered.asks, "every answer closes the question, Not sure too")
            XCTAssertEqual(answered.reset.rescue, value == .confirmed ? .proven : nil, "\(value)")
            XCTAssertEqual(answered.reset.refillProven, false, "no zero baseline either")
            XCTAssertEqual(answered.reset.afterProven, event.reset.afterProven, "nor how much came back")
        }
    }

    /// One answer is for one limit of one event: the 5-hour limit that fell with it is asked
    /// about on its own.
    func testAnAnswerIsForOneLimit() async throws {
        try await dropHistory(five: true)
        let before = try await check(asOf: 60 * day)
        let weeklyEvent = try XCTUnwrap(before.resets.first { $0.reset.limit == weekly })
        XCTAssertNotNil(before.resets.first { $0.reset.limit == fiveHour })
        let state = PlanCheckState().answeringReset(weeklyEvent.reset, value: .confirmed, at: time(60 * day))
        let after = try await check(asOf: 60 * day, state: state)
        XCTAssertEqual(after.resets.first { $0.reset.limit == weekly }?.answer, .confirmed)
        XCTAssertNil(after.resets.first { $0.reset.limit == fiveHour }?.answer)
        // Answering again replaces the answer, never adds a second.
        let again = state.answeringReset(weeklyEvent.reset, value: .denied, at: time(60 * day + hour))
        XCTAssertEqual(again.resetAnswers?.count, 1)
        XCTAssertEqual(again.resetAnswers?.first?.value, .denied)
    }

    /// The window's Yes / No / Not sure is one saved choice, written through the reader for that
    /// account alone, and changeable afterwards.
    func testTheWindowsChoiceSavesTheAnswer() async throws {
        let a = AccountKey(rawValue: "codex:synthetic-a")
        try await dropHistory(a)
        try await flush()
        let reader = PlanCheckReader(store: store, table: table)
        let first = try await reader.read(tool: .codex, account: a, asOf: date(60 * day), calendar: utcCalendar)
        let event = try XCTUnwrap(first.resets.first { $0.reset.limit == weekly })
        try await reader.save(.resetAnswer(.notSure, event.reset), tool: .codex, account: a, asOf: date(60 * day))
        var read = try await reader.read(tool: .codex, account: a, asOf: date(60 * day), calendar: utcCalendar)
        XCTAssertEqual(read.resets.first { $0.reset.limit == weekly }?.answer, .notSure)
        try await reader.save(.resetAnswer(.confirmed, event.reset), tool: .codex, account: a, asOf: date(60 * day))
        read = try await reader.read(tool: .codex, account: a, asOf: date(60 * day), calendar: utcCalendar)
        XCTAssertEqual(read.resets.first { $0.reset.limit == weekly }?.answer, .confirmed)
        XCTAssertEqual(read.state.resetAnswers?.count, 1)
    }

    /// An answer belongs to its account (review c1, gap 3): saved for A through the reader, both
    /// accounts read back through it with identical event times; only A sees it, and A's answer
    /// about work, saved before, survives.
    func testAnAnswerStaysWithItsAccount() async throws {
        let a = AccountKey(rawValue: "codex:synthetic-a")
        let other = AccountKey(rawValue: "codex:synthetic-other")
        try await dropHistory(a)
        try await dropHistory(other)
        try await flush()
        let reader = PlanCheckReader(store: store, table: table)
        try await reader.saveAnswer(.often, tool: .codex, account: a, asOf: date(59 * day))
        let first = try await reader.read(tool: .codex, account: a, asOf: date(60 * day), calendar: utcCalendar)
        let event = try XCTUnwrap(first.resets.first { $0.reset.limit == weekly })
        try await reader.saveResetAnswer(.confirmed, for: event.reset, tool: .codex, account: a,
                                         asOf: date(60 * day))
        let mine = try await reader.read(tool: .codex, account: a, asOf: date(60 * day), calendar: utcCalendar)
        let theirs = try await reader.read(tool: .codex, account: other, asOf: date(60 * day), calendar: utcCalendar)
        let their = try XCTUnwrap(theirs.resets.first { $0.reset.limit == weekly })
        XCTAssertEqual(their.reset.at, event.reset.at, "identical event times")
        XCTAssertNil(their.answer)
        XCTAssertTrue(their.asks)
        XCTAssertEqual(mine.resets.first { $0.reset.limit == weekly }?.answer, .confirmed)
        XCTAssertEqual(mine.answer, .often, "the answer about work survives")
    }

    /// Questions only inside the weeks shown (review c1, gap 1): an event on day 3, asked at day
    /// 95, lies before every week shown and is not returned, answered or not.
    func testNoQuestionOutsideTheWeeksShown() async throws {
        try await history(to: 2 * day)
        for (at, used, reset) in [(2.5 * day, 84.0, 6 * day), (3 * day, 35, 10 * day)] {
            try await write(codex(five: L(5, at + 5 * hour), weekly: L(used, reset), at: at), at: at)
        }
        try await history(from: 3.2 * day, to: 95 * day)
        let early = try await check(asOf: 4 * day)
        let event = try XCTUnwrap(early.resets.first { $0.reset.limit == weekly })
        let state = PlanCheckState().answeringReset(event.reset, value: .confirmed, at: time(4 * day))
        let late = try await check(asOf: 95 * day, state: state)
        let oldest = try XCTUnwrap(late.weeklyHistory.completed.last).period.start
        XCTAssertTrue(late.resets.allSatisfy { $0.reset.at >= oldest }, "\(late.resets.map(\.reset.at))")
        XCTAssertNil(late.resets.first { $0.reset.at == event.reset.at })
    }

    /// A saved reset the provider's count proves needs no question.
    func testAProvenSavedResetIsNotAsked() async throws {
        try await history(to: 55 * day)
        let fall = 58 * day + 2 * minute
        for (at, used, reset, count) in [(56 * day, 0.0, 60 * day, 2), (58 * day, 84, 60 * day, 2),
                                         (fall, 35, fall + 7 * day, 1), (59 * day, 46, fall + 7 * day, 1)] {
            try await write(codex(weekly: L(used, reset), saved: SavedResets(count: count, complete: true),
                                  at: at), at: at)
        }
        let found = try await check(asOf: 60 * day)
        let event = try XCTUnwrap(found.resets.first { $0.reset.limit == weekly })
        XCTAssertEqual(event.reset.savedReset, .proven)
        XCTAssertFalse(event.asks)
    }

    /// The answer ends when its event leaves the weeks read, and a value saved before answers
    /// existed still reads.
    func testWhenAnAnswerEnds() throws {
        let reset = LimitWeeks.EarlyReset(
            limit: weekly, fellWith: [weekly], before: 1_000, at: 1_120, oldDeadline: 500_000,
            usedAt: 84, afterLow: 46, afterHigh: 46, refillProven: false, afterProven: 11,
            savedReset: .unknown, rescue: .possible, crossing: nil)
        let state = PlanCheckState().answeringReset(reset, value: .confirmed, at: 2_000)
        let ends = 1_120 + LimitWeeks.weeksRead * PlanCheckRules.weekSeconds
        XCTAssertEqual(state.nextEnding(), ends)
        XCTAssertEqual(state.endingResetAnswers(asOf: ends - 1).resetAnswers?.first?.ended, false)
        XCTAssertEqual(state.endingResetAnswers(asOf: ends).resetAnswers?.first?.ended, true)
        XCTAssertNil(state.endingResetAnswers(asOf: ends).answer(for: reset))

        let old = try PlanCheckState.decoded(#"{"answer":{"value":"often","at":5,"ended":false}}"#)
        XCTAssertNil(old.resetAnswers)
        XCTAssertEqual(old.heldAnswer, .often)
        let round = try PlanCheckState.decoded(try state.encoded())
        XCTAssertEqual(round, state)
    }
}
