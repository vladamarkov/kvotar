import XCTest
@testable import KvotarCore

/// The popover line (docs/spec/stops-and-plan-check.md, "The popover line"): when it shows, and
/// when its close mark ends. Synthetic runs through the real writer.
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

    /// No suggestion, no line: a company seat with room, `Never`, `Not now`, a plain link.
    func testNoLineWithoutASuggestion() async throws {
        let room = account("room")
        try await history(to: end, plan: "team", account: room)
        var found = try await check(room)
        XCTAssertEqual(found.conclusion, .roomToSpare(.companySeat))
        XCTAssertFalse(PlanCheckLine.visible(found, now: date(end)))

        let dev = account("dev")
        try await weeklyTwice(dev)
        found = try await check(dev)
        XCTAssertTrue(PlanCheckLine.visible(found, now: date(end)), "a comparison")
        found = try await check(dev, answer: .never)
        XCTAssertEqual(found.hidden, .never)
        XCTAssertFalse(PlanCheckLine.visible(found, now: date(end)), "Never")
        found = try await check(dev, answer: .once)
        XCTAssertTrue(PlanCheckLine.visible(found, now: date(end)), "Once changes nothing here")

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

    // MARK: The close mark

    /// Closed, it stays hidden for seven days: a minute short, still hidden; a minute past, back.
    func testSevenDays() async throws {
        let dev = account("seven")
        try await weeklyTwice(dev)
        let open = try await check(dev)
        let stop = open.lineKey.stopRunID
        XCTAssertNotNil(stop)
        var found = try await check(dev, state: closed(stop, at: end - 7 * day + minute))
        XCTAssertFalse(PlanCheckLine.visible(found, now: date(end)), "a minute short of seven days")
        XCTAssertEqual(found.state.lineClosed?.ended, false)
        XCTAssertLessThanOrEqual(found.recheckAt, date(end + minute), "read again when it ends")
        found = try await check(dev, state: closed(stop, at: end - 7 * day - minute))
        XCTAssertTrue(PlanCheckLine.visible(found, now: date(end)), "a minute past")
        XCTAssertEqual(found.state.lineClosed?.ended, true)
    }

    /// A stop recorded after the one the line knew brings it back; the same stop doesn't.
    func testALaterStop() async throws {
        let dev = account("later")
        try await weeklyTwice(dev)
        let open = try await check(dev)
        let ids = open.evidence.stops.compactMap(\.runIDs.first)
        XCTAssertEqual(ids.count, 2)
        var found = try await check(dev, state: closed(ids.max(), at: end - hour))
        XCTAssertFalse(PlanCheckLine.visible(found, now: date(end)), "the latest stop, known")
        found = try await check(dev, state: closed(ids.min(), at: end - hour))
        XCTAssertTrue(PlanCheckLine.visible(found, now: date(end)), "a stop after the one it knew")
        XCTAssertEqual(found.state.lineClosed?.ended, true)
    }

    /// Closed before any stop, the first one brings it back.
    func testTheFirstStop() async throws {
        let seat = account("first")
        try await history(to: end, plan: "team", account: seat)
        var found = try await check(seat, answer: .aFewTimes)
        XCTAssertNil(found.lineKey.stopRunID)
        guard case .request = found.action else { return XCTFail("\(found.action)") }
        var state = PlanCheckState(answer: .init(.aFewTimes, at: time(end - hour)))
        state.lineClosed = .init(stopRunID: nil, at: time(end - hour))
        found = try await check(seat, state: state)
        XCTAssertFalse(PlanCheckLine.visible(found, now: date(end)), "no stop yet")

        try await fiveHourStop(at: end + hour, minutes: 30, account: seat, plan: "team")
        let after = end + 2 * hour
        found = try await check(seat, asOf: after, state: state)
        XCTAssertNotNil(found.lineKey.stopRunID)
        XCTAssertEqual(found.state.lineClosed?.ended, true, "the first stop ends the close mark")
        guard case .request = found.action else { return XCTFail("\(found.action)") }
        XCTAssertTrue(PlanCheckLine.visible(found, now: date(after)))
    }

    /// The same stop going on, and then finishing, keeps the line closed: its first run is the same.
    func testTheSameStopFinishing() async throws {
        let seat = account("finishing")
        try await history(to: end, plan: "team", account: seat)
        try await blocked(seat, from: end + hour, to: end + hour + 10 * minute)
        let during = try await check(seat, asOf: end + hour + 10 * minute)
        let stop = try XCTUnwrap(during.lineKey.stopRunID)
        let state = PlanCheckState(lineClosed: .init(stopRunID: stop, at: time(end + hour + 10 * minute)))

        try await blocked(seat, from: end + hour + 11 * minute, to: end + hour + 40 * minute)
        var found = try await check(seat, asOf: end + hour + 40 * minute, state: state)
        XCTAssertEqual(found.lineKey.stopRunID, stop, "the same stop, longer")
        XCTAssertEqual(found.state.lineClosed?.ended, false)
        XCTAssertFalse(PlanCheckLine.visible(found, now: date(end + hour + 40 * minute)))

        let clear = end + hour + 41 * minute
        try await write(codex(five: L(20, clear + 5 * hour), weekly: L(0, clear + 7 * day), plan: "team",
                              account: seat, at: clear), at: clear)
        found = try await check(seat, asOf: clear, state: state)
        XCTAssertEqual(found.lineKey.stopRunID, stop, "the same stop, finished")
        XCTAssertEqual(found.state.lineClosed?.ended, false)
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

    /// An account with no weekly limit is closed and comes back the same way.
    func testNoWeeklyLimit() async throws {
        let a = account("no-weekly")
        var t = 0.0
        while t <= end {
            try await write(codex(five: L(5, t + 5 * hour), weekly: nil, plan: "team", account: a, at: t), at: t)
            t += 4 * hour
        }
        for d in [50.0, 53, 56] {
            var s = d * day + 9 * hour
            let reset = s + 30 * minute
            while s < reset {
                try await write(codex(five: L(100, reset), weekly: nil, plan: "team", account: a, at: s), at: s)
                s += 5 * minute
            }
            try await write(codex(five: L(0, reset + minute + 5 * hour), weekly: nil, plan: "team",
                                  account: a, at: reset + minute), at: reset + minute)
        }
        let open = try await check(a)
        guard case .request = open.action else { return XCTFail("\(open.conclusion) \(open.action)") }
        XCTAssertTrue(PlanCheckLine.visible(open, now: date(end)))
        var found = try await check(a, state: closed(open.lineKey.stopRunID, at: end - hour))
        XCTAssertFalse(PlanCheckLine.visible(found, now: date(end)))
        found = try await check(a, asOf: end + 7 * day - hour + minute,
                                state: closed(open.lineKey.stopRunID, at: end - hour))
        XCTAssertEqual(found.state.lineClosed?.ended, true)
    }

    /// A close mark dated after now, by a clock set back, hides nothing.
    func testAClockSetBack() async throws {
        let dev = account("clock")
        try await weeklyTwice(dev)
        let open = try await check(dev)
        let found = try await check(dev, state: closed(open.lineKey.stopRunID, at: end + hour))
        XCTAssertEqual(found.state.lineClosed?.ended, false)
        XCTAssertTrue(PlanCheckLine.visible(found, now: date(end)))
    }

    /// Saved through the real writer, the close mark holds across a relaunch: a new store on the
    /// same file reads it, and the line stays hidden. Step 2's values, with no close mark, decode.
    func testTheCloseMarkIsKept() async throws {
        let dev = account("kept")
        try await weeklyTwice(dev)
        let open = try await check(dev)
        try await reader.save(.closeLine(stopRunID: open.lineKey.stopRunID), tool: .codex, account: dev,
                              asOf: date(end))
        store = nil
        store = try SQLiteStore(path: dbPath)
        let found = try await reader.read(tool: .codex, account: dev, asOf: date(end + hour),
                                          calendar: utcCalendar)
        XCTAssertEqual(found.state.lineClosed, .init(stopRunID: open.lineKey.stopRunID, at: time(end)))
        XCTAssertFalse(PlanCheckLine.visible(found, now: date(end + hour)))

        let older = try PlanCheckState.decoded(#"{"notNow":{"at":5,"conclusion":"rule_4","ended":false}}"#)
        XCTAssertNil(older.lineClosed)
    }
}
