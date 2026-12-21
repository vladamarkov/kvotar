import XCTest
@testable import KvotarCore

/// The popover line (docs/spec/plan-check-v2.md, "The popover row"; ruling 29 c): when it shows.
/// Synthetic runs through the real writer.
final class PlanCheckLineTests: PlanCheckRuleTestCase {

    var reader: PlanCheckReader { PlanCheckReader(store: store, table: table) }

    func account(_ name: String) -> AccountKey { AccountKey(rawValue: "codex:synthetic-line-\(name)") }

    func weeklyTwice(_ a: AccountKey, plan: String = "plus") async throws {
        try await history(to: end, plan: plan, account: a)
        try await weeklyRunOut(before: deadline(week: 0), account: a, plan: plan)
        try await weeklyRunOut(before: deadline(week: 2), account: a, plan: plan)
    }

    /// The weekly limit full, its reset three days away, read every minute from `from` to `to`.
    func blocked(_ a: AccountKey, from: TimeInterval, to: TimeInterval, plan: String = "team") async throws {
        var t = from
        while t <= to {
            try await write(codex(five: L(20, t + 5 * hour), weekly: L(100, 66 * day), plan: plan,
                                  account: a, at: t), at: t)
            t += minute
        }
    }

    func closed(_ stop: Int64?, at offset: TimeInterval) -> PlanCheckState {
        .init(lineClosed: .init(stopRunID: stop, at: time(offset)))
    }

    // MARK: When it shows

    /// From 24 hours after the account's first own reading: not a minute before.
    func testTwentyFourHoursAfterTheFirstReading() async throws {
        let seat = account("new")
        let first = end - 22 * hour
        try await history(from: first, to: end, plan: "team", account: seat)
        let edge = first + 24 * hour
        try await blocked(seat, from: end + hour, to: edge - minute)
        var found = try await check(seat, asOf: edge - minute)
        XCTAssertEqual(found.plan.firstOwnReading, time(first))
        guard case .request = found.action else { return XCTFail("\(found.conclusion) \(found.action)") }
        XCTAssertFalse(PlanCheckLine.visible(found, now: date(edge - minute)), "a minute short of 24 hours")

        try await blocked(seat, from: edge, to: edge + minute)
        found = try await check(seat, asOf: edge + minute)
        guard case .request = found.action else { return XCTFail("\(found.conclusion) \(found.action)") }
        XCTAssertTrue(PlanCheckLine.visible(found, now: date(edge + minute)), "a minute past")
    }

    /// The reader looks again when the 24 hours are up, so the line needs no other clock. Nothing
    /// is blocked, so that deadline is the first-day one and no other.
    func testTheReadLooksAgainAtTwentyFourHours() async throws {
        let seat = account("again")
        let first = end - 22 * hour
        try await history(from: first, to: end, plan: "team", account: seat)
        // Ten minutes short, so the hourly look comes after the edge.
        let asked = first + 24 * hour - 10 * minute
        var found = try await check(seat, asOf: asked, answer: .often)
        XCTAssertEqual(found.conclusion, .tightForYou)
        guard case .request = found.action else { return XCTFail("\(found.action)") }
        XCTAssertNil(found.block)
        XCTAssertFalse(PlanCheckLine.visible(found, now: date(asked)))
        XCTAssertEqual(found.recheckAt, date(first + 24 * hour))
        found = try await check(seat, asOf: first + 24 * hour, answer: .often)
        XCTAssertTrue(PlanCheckLine.visible(found, now: date(first + 24 * hour)))
    }

    /// Every account has its line once the 24 hours are up (ruling 29 c), a Keep too: a company
    /// seat with room, `Never`, `Once`, a request. Only `Not now` takes it away.
    func testEveryAccountHasALineButNotNow() async throws {
        let room = account("room")
        try await history(to: end, plan: "team", account: room)
        var found = try await check(room)
        XCTAssertEqual(found.conclusion, .roomToSpare(.companySeat))
        guard case .none = found.action else { return XCTFail("\(found.action)") }
        XCTAssertTrue(PlanCheckLine.visible(found, now: date(end)), "no suggestion, still a recommendation")

        let dev = account("dev")
        try await weeklyTwice(dev)
        found = try await check(dev)
        XCTAssertTrue(PlanCheckLine.visible(found, now: date(end)), "a comparison")
        found = try await check(dev, answer: .never)
        XCTAssertEqual(found.hidden, .never)
        XCTAssertTrue(PlanCheckLine.visible(found, now: date(end)), "Never: Keep")
        found = try await check(dev, answer: .once)
        XCTAssertTrue(PlanCheckLine.visible(found, now: date(end)))

        let seat = account("seat")
        try await weeklyTwice(seat, plan: "team")
        found = try await check(seat)
        guard case .request = found.action else { return XCTFail("\(found.action)") }
        XCTAssertTrue(PlanCheckLine.visible(found, now: date(end)), "a request")
        let notNow = PlanCheckState.NotNow(conclusion: found.conclusion.key,
                                           stopRunID: found.lineKey.stopRunID, at: time(end) - 60)
        found = try await check(seat, state: .init(notNow: notNow))
        XCTAssertEqual(found.hidden, .notNow)
        XCTAssertFalse(PlanCheckLine.visible(found, now: date(end)), "Not now")
    }

    /// Room to spare where the developer pays has a comparison, and so a line; `Never` agrees with
    /// it and leaves it.
    func testRoomToSpareForTheDeveloper() async throws {
        let dev = account("room-dev")
        try await history(to: end, account: dev)
        let found = try await check(dev, answer: .never)
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
        XCTAssertTrue(PlanCheckLine.visible(found, now: date(end)))
    }

    // MARK: The close mark, as stored before ruling 29 c

    /// A close mark stored before the line lost its ×, a minute old or six days, hides nothing; a
    /// stored one still decodes.
    func testAStoredCloseMarkHidesNothing() async throws {
        let dev = account("seven")
        try await weeklyTwice(dev)
        let open = try await check(dev)
        let stop = open.lineKey.stopRunID
        XCTAssertNotNil(stop)
        for age in [minute, 6 * day] {
            let found = try await check(dev, state: closed(stop, at: end - age))
            XCTAssertTrue(PlanCheckLine.visible(found, now: date(end)), "\(age)")
        }
        try await reader.save(.closeLine(stopRunID: stop), tool: .codex, account: dev, asOf: date(end))
        let found = try await reader.read(tool: .codex, account: dev, asOf: date(end + hour), calendar: utcCalendar)
        XCTAssertEqual(found.state.lineClosed, .init(stopRunID: stop, at: time(end)))
        XCTAssertTrue(PlanCheckLine.visible(found, now: date(end + hour)))
    }

    /// Run ids give the order of recording: two stops in one second, or a clock set back between
    /// them, can't confuse it. Another conclusion, and back, with no stop, leaves it closed.
    func testOnlyARunIDOrTheClockEndsIt() {
        let at = 1_000_000
        let state = PlanCheckState(lineClosed: .init(stopRunID: 10, at: at))
        XCTAssertTrue(state.endingSetAsides(asOf: at, conclusion: "rule_4", lineKey: .init(stopRunID: 11))
            .lineClosed!.ended, "a later stop in the same second")
        XCTAssertFalse(state.endingSetAsides(asOf: at, conclusion: "rule_4", lineKey: .init(stopRunID: 10))
            .lineClosed!.ended, "the same stop")
        XCTAssertFalse(state.endingSetAsides(asOf: at, conclusion: "rule_4", lineKey: .init(stopRunID: 9))
            .lineClosed!.ended, "an earlier run, read later")
        var next = state
        for key in ["rule_4", "rule_5", "rule_4"] {
            next = next.endingSetAsides(asOf: at + 3_600, conclusion: key, lineKey: .init(stopRunID: 10))
        }
        XCTAssertFalse(next.lineClosed!.ended, "4 → 5 → 4 with no stop stays closed")
    }
}
