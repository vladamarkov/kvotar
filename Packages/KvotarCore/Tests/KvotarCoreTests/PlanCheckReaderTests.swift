import XCTest
import GRDB
@testable import KvotarCore

/// The reader and the early sign (docs/spec/stops-and-plan-check.md, "The first weeks, and thin
/// records"): one account, one transaction, past readings for the early sign only.
final class PlanCheckReaderTests: PlanCheckRuleTestCase {

    var reader: PlanCheckReader { PlanCheckReader(store: store, table: table) }

    func past(_ account: AccountKey?, at: TimeInterval, used: Double = 100, key: String = "",
              width: Int? = 604_800, tool: Tool = .codex) async throws {
        let arguments: StatementArguments = [
            tool.rawValue, tool == .codex ? "codex_log" : "claude_app", account?.rawValue, time(at),
            key, used, width]
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO past_limit_readings (tool, source, account_key, read_at, limit_key,
                        slot, used_pct, window_seconds)
                    VALUES (?, ?, ?, ?, ?, 'secondary', ?, ?)
                    """, arguments: arguments)
            }
        }
    }

    func read(_ account: AccountKey? = nil, asOf: TimeInterval) async throws -> PlanCheckResult {
        try await flush()
        held = []
        return try await reader.read(tool: .codex, account: account ?? codexKey, asOf: date(asOf),
                                     calendar: utcCalendar)
    }

    /// Days 0, 6, 7 and 12 at 100 % are two weeks; 7 days and one second apart are two.
    func testDays0_6_7And12() async throws {
        try await history(from: 100 * day, to: 110 * day)
        for d in [0.0, 6, 7, 12] { try await past(codexKey, at: d * day) }
        var found = try await read(asOf: 110 * day)
        XCTAssertEqual(found.conclusion, .tooEarly(tooFewReadings: false))
        XCTAssertEqual(found.earlySign, .init(weeks: 2))

        let b = AccountKey(rawValue: "codex:synthetic-past-b")
        try await history(from: 100 * day, to: 110 * day, account: b)
        try await past(b, at: 0)
        try await past(b, at: 7 * day)
        found = try await read(b, asOf: 110 * day)
        XCTAssertEqual(found.earlySign, .init(weeks: 1))
        try await past(b, at: 14 * day + 1)
        found = try await read(b, asOf: 110 * day)
        XCTAssertEqual(found.earlySign, .init(weeks: 2))
    }

    /// A model's limit, a reading with no owner, another width and another account count nothing.
    func testModelOnlyNoOwnerAnotherWidthAnotherAccount() async throws {
        try await history(from: 100 * day, to: 110 * day)
        try await past(codexKey, at: 0, key: "m1")
        try await past(nil, at: 10 * day)
        try await past(codexKey, at: 20 * day, width: 18_000)
        try await past(AccountKey(rawValue: "codex:synthetic-other"), at: 30 * day)
        try await past(codexKey, at: 40 * day, used: 99.9)
        let found = try await read(asOf: 110 * day)
        XCTAssertEqual(found.conclusion, .tooEarly(tooFewReadings: false))
        XCTAssertNil(found.earlySign)
    }

    /// Past readings at 100 % change nothing but the early sign, and none past rule 8.
    func testPastReadingsChangeNothingElse() async throws {
        try await history(to: end)
        let before = try await read(asOf: end)
        for d in stride(from: 0.0, through: 60, by: 5) { try await past(codexKey, at: d * day) }
        let after = try await read(asOf: end)
        XCTAssertEqual(after.conclusion, before.conclusion)
        XCTAssertEqual(after.evidence, before.evidence)
        XCTAssertEqual(after.action, before.action)
        XCTAssertNil(after.earlySign, "not under rule 8")
    }

    /// Only the account asked about: another account's runs do not enter.
    func testOneAccountOnly() async throws {
        try await history(to: end)
        let other = AccountKey(rawValue: "codex:synthetic-noisy")
        try await history(to: end, account: other)
        for d in [50.0, 53, 56] { try await fiveHourStop(at: d * day + 9 * hour, minutes: 30, account: other) }
        let found = try await read(asOf: end)
        XCTAssertTrue(found.evidence.stops.isEmpty)
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
        let theirs = try await read(other, asOf: end)
        XCTAssertEqual(theirs.conclusion, .fiveHourKeepsRunningOut(days: 3))

        // Each account keeps its own answer, read in the order A, B, A.
        try await store.writePlanCheckState(.init(answer: .init(.often, at: time(end) - 60)),
                                            tool: .codex, account: codexKey)
        try await store.writePlanCheckState(.init(answer: .init(.never, at: time(end) - 60)),
                                            tool: .codex, account: other)
        var answers: [WorkAnswer?] = []
        for account in [codexKey, other, codexKey] {
            answers.append(try await read(account, asOf: end).answer)
        }
        XCTAssertEqual(answers, [.often, .never, .often])
    }

    /// A failed read is an error, not a quiet account.
    func testAFailedReadIsAnError() async throws {
        try await history(to: end)
        try await flush()
        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: "DROP TABLE past_limit_readings") }
        }
        do {
            _ = try await reader.read(tool: .codex, account: codexKey, asOf: date(end))
            XCTFail("the read should fail")
        } catch {}
    }

    /// What ended is stored, so `Not now` on rule 3 does not come back with rule 3.
    func testTheReaderStoresWhatEnded() async throws {
        try await history(to: end)
        let notNow = PlanCheckState(notNow: .init(conclusion: "rule_3", stopRunID: nil, at: time(end) - 60))
        try await store.writePlanCheckState(notNow, tool: .codex, account: codexKey)
        let found = try await read(asOf: end)
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
        let stored = try await store.readPlanCheckState(tool: .codex, account: codexKey)
        XCTAssertEqual(stored.notNow?.ended, true)
        // Unchanged: no second write, and no write asked for.
        var quiet = reader
        let asked = Counter()
        quiet.beforeWrite = { await asked.add() }
        _ = try await quiet.read(tool: .codex, account: codexKey, asOf: date(end + 60),
                                 calendar: utcCalendar)
        let askedCount = await asked.value
        XCTAssertEqual(askedCount, 0)
        let writes = try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM settings_changes WHERE key LIKE 'plan_check.%'")
            }
        }
        XCTAssertEqual(writes, 2)
    }

    /// The first own reading is the account's first run, not the start of the 93 days read.
    func testTheFirstOwnReadingIsNotTheCutoff() async throws {
        try await history(to: 110 * day, every: 13 * hour)
        let found = try await read(asOf: 110 * day)
        XCTAssertEqual(found.plan.firstOwnReading, t0)
    }

    /// A save between the read and the write wins: the reader reads again, so a cleared answer
    /// or a new price is never overwritten by the snapshot it started from.
    func testASaveDuringTheReadWins() async throws {
        try await history(to: end)
        try await flush()
        held = []
        let started = PlanCheckState(
            answer: .init(.never, at: time(end) - 60),
            notNow: .init(conclusion: "rule_3", stopRunID: nil, at: time(end) - 60))
        let price = PlanCheckState.EnteredPrice(amount: "18", currency: "USD", rows: ["codex-plus"],
                                                at: time(end) - 30)
        var edited = started
        edited.enteredPrice = price
        let store = self.store!
        let key = codexKey
        for (name, intervening) in [("clear", PlanCheckState()), ("price", edited)] {
            try await store.writePlanCheckState(started, tool: .codex, account: key)
            var reader = self.reader
            let once = Once()
            reader.beforeWrite = {
                guard await once.first() else { return }
                try await store.writePlanCheckState(intervening, tool: .codex, account: key)
            }
            let found = try await reader.read(tool: .codex, account: key, asOf: date(end),
                                              calendar: utcCalendar)
            let stored = try await store.readPlanCheckState(tool: .codex, account: key)
            if name == "clear" {
                XCTAssertTrue(stored.isEmpty, "the cleared answer stays cleared")
                XCTAssertNil(found.answer)
            } else {
                XCTAssertEqual(stored.enteredPrice, price, "the new price is kept")
                XCTAssertEqual(stored.answer?.value, .never)
                XCTAssertEqual(stored.notNow?.ended, true, "what ended is still stored")
            }
        }
    }

    /// The whole read on about 6,500 runs over 93 days, with three model limits and 2,000 past
    /// readings: a generous bound here; the release figure is measured separately.
    /// An answer given just after a change was confirmed holds when the next unchanged poll
    /// extends the run that confirmed it: for a limit gone a day, and for a new plan whose run
    /// crossed the day.
    func testAnAnswerAfterTheConfirmationHolds() async throws {
        let gone = end + hour + 30 * minute
        let confirmed = gone + day
        for (name, plan, first) in [("limit", "plus", confirmed), ("plan", "prolite", confirmed - 2 * minute)] {
            let a = AccountKey(rawValue: "codex:synthetic-answer-\(name)")
            try await history(to: end, account: a)
            let reading = { (t: TimeInterval) in
                name == "limit"
                    ? self.codex(weekly: L(10, self.weeklyReset(t)), account: a, at: t)
                    : self.codex(five: L(5, (t >= first ? first : t) + 5 * self.hour),
                                 weekly: L(10, self.weeklyReset(t)),
                                 plan: plan, account: a, at: t)
            }
            try await write(reading(gone), at: gone)
            try await write(reading(first), at: first)
            if first < confirmed { try await write(reading(confirmed), at: confirmed) }
            _ = try await read(a, asOf: confirmed)
            let given = confirmed + minute
            try await reader.saveAnswer(.often, tool: .codex, account: a, asOf: date(given))
            var found = try await read(a, asOf: given)
            XCTAssertEqual(found.conclusion, .tightForYou, name)
            try await write(reading(confirmed + 2 * minute), at: confirmed + 2 * minute)
            found = try await read(a, asOf: confirmed + 3 * minute)
            if name == "limit" {
                // The run's first reading confirmed it; the poll that extended it moves nothing.
                XCTAssertEqual(found.plan.settled.first { $0.field == .limits }?.confirmedAt, time(confirmed))
            }
            XCTAssertEqual(found.answer, .often, name)
            XCTAssertEqual(found.conclusion, .tightForYou, name)
        }
    }

    /// An answer saved while a change was still open ends once the change is confirmed.
    func testAnAnswerSavedWhileAChangeIsOpenEnds() async throws {
        try await history(to: end)
        let since = end + hour + 30 * minute
        for t in [since, since + day] {
            try await write(codex(five: L(5, t + 5 * hour), weekly: L(10, weeklyReset(t)), plan: "prolite",
                                  at: t), at: t)
        }
        try await flush()
        held = []
        try await reader.saveAnswer(.often, tool: .codex, account: codexKey, asOf: date(since + hour))
        let found = try await read(asOf: since + day + minute)
        XCTAssertNotNil(found.plan.settled.first { $0.field == .plan })
        XCTAssertNil(found.answer)
        XCTAssertEqual(found.state.answer?.ended, true)
    }

    /// An old gap that the moving cutoff turns into a confirmed change ends no later answer.
    func testAnOldGapEndsNoLaterAnswer() async throws {
        try await history(to: 101 * day, five: { t in
            t > 7 * self.day + 2 * self.hour && t < 7 * self.day + 10 * self.hour ? nil : 5
        })
        try await flush()
        held = []
        try await reader.saveAnswer(.once, tool: .codex, account: codexKey, asOf: date(99 * day))
        for asOf in [99 * day + minute, 100 * day + 6 * hour, 101 * day] {
            let found = try await read(asOf: asOf)
            XCTAssertEqual(found.answer, .once, "\(asOf / day)")
            XCTAssertEqual(found.state.answer?.ended, false)
            XCTAssertEqual(found.conclusion, .roomToSpare(.hadRoomButOnce))
        }
    }

    func testTheCostOfAFullRead() async throws {
        held = nil
        let from = end - 93 * day
        var at = from
        var count = 0
        while at <= end {
            let models = ["m-alpha", "m-beta", "m-gamma"].map { M(key: $0, used: 10, reset: weeklyReset(at)) }
            try await write(codex(five: L(5 + Double(count % 7), at + 5 * hour),
                                  weekly: L(10, weeklyReset(at)), models: models, at: at), at: at)
            at += 20 * minute
            count += 1
        }
        let past = (0..<2_000).map { k in (time(from - 90 * day + Double(k) * 3_600), Double(k % 120)) }
        let key = codexKey.rawValue
        try await store.withPool { pool in
            try pool.write { db in
                for (readAt, used) in past {
                    try db.execute(sql: """
                        INSERT INTO past_limit_readings (tool, source, account_key, read_at,
                            limit_key, slot, used_pct, window_seconds)
                        VALUES ('codex', 'codex_log', ?, ?, '', 'secondary', ?, 604800)
                        """, arguments: [key, readAt, used])
                }
            }
        }
        held = []
        let started = Date()
        let found = try await read(asOf: end)
        let seconds = Date().timeIntervalSince(started)
        XCTAssertGreaterThan(found.evidence.weeks.limits.count, 4)
        let stored = try await runs(.codex, codexKey).count
        XCTAssertGreaterThanOrEqual(stored, 6_500)
        print("PLAN-CHECK-COST runs=\(count) read=\(String(format: "%.3f", seconds))s")
        XCTAssertLessThan(seconds, 20)
    }
}

/// The first call only.
actor Once {
    private var done = false
    func first() -> Bool {
        defer { done = true }
        return !done
    }
}

actor Counter {
    private(set) var value = 0
    func add() { value += 1 }
}
