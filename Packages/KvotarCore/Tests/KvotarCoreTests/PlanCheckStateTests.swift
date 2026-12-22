import XCTest
import GRDB
@testable import KvotarCore

/// What the developer said, and how each part ends (docs/spec/stops-and-plan-check.md, "The
/// question about work"; docs/spec/storage.md, the sensitive-key rule).
final class PlanCheckStateTests: PlanCheckRuleTestCase {

    let key = PlanCheckResult.LineKey.init(stopRunID:)

    // MARK: Ending

    /// A stop recorded after the one the close mark knew ends it, the same day; with no stop
    /// known, the first stop ends it.
    func testANewStopTheSameDay() {
        let state = PlanCheckState(lineClosed: .init(stopRunID: 5, at: 0))
        var next = state.endingLineClosed(asOf: 3_600, lineKey: key(5))
        XCTAssertEqual(next, state)
        next = state.endingLineClosed(asOf: 3_600, lineKey: key(7))
        XCTAssertEqual(next.lineClosed?.ended, true)
        let none = PlanCheckState(lineClosed: .init(stopRunID: nil, at: 0))
        XCTAssertEqual(none.endingLineClosed(asOf: 60, lineKey: key(1)).lineClosed?.ended, true)
        XCTAssertEqual(none.endingLineClosed(asOf: 60, lineKey: key(nil)).lineClosed?.ended, false)
    }

    /// 30 days by the clock alone end an answer; 7 days end the close mark.
    func testThirtyDaysByTheClockAlone() async throws {
        try await history(to: end)
        let record = try await check().plan
        let at = 1_000
        let state = PlanCheckState(answer: .init(.often, at: at),
                                   lineClosed: .init(stopRunID: nil, at: at))
        let month = 30 * 86_400
        var next = state.endingAnswer(asOf: at + month - 1, record: record)
            .endingLineClosed(asOf: at + month - 1, lineKey: key(nil))
        XCTAssertEqual(next.heldAnswer, .often)
        XCTAssertEqual(next.lineClosed?.ended, true, "7 days")
        next = state.endingAnswer(asOf: at + month, record: record)
            .endingLineClosed(asOf: at + month, lineKey: key(nil))
        XCTAssertNil(next.heldAnswer)
        XCTAssertEqual(state.nextEnding(), at + 7 * 86_400)
    }

    // MARK: A value saved before "Hide this suggestion" was removed

    /// The same state with an active `notNow`, an ended one, or none decodes to one value with
    /// the same deadline: the old key is ignored and schedules nothing.
    func testAnOldNotNowKeyIsIgnored() throws {
        let rest = #""answer":{"at":1000,"ended":false,"value":"a_few_times"},"#
            + #""lineClosed":{"at":2000,"ended":false,"stopRunID":4},"#
            + #""payer":{"at":1000,"ended":false,"value":"company"}"#
        let absent = try PlanCheckState.decoded("{\(rest)}")
        let active = try PlanCheckState.decoded(
            #"{"notNow":{"at":1500,"conclusion":"rule_3","ended":false,"stopRunID":4},"# + rest + "}")
        let ended = try PlanCheckState.decoded(
            #"{"notNow":{"at":10,"conclusion":"rule_4","ended":true},"# + rest + "}")
        XCTAssertEqual(active, absent)
        XCTAssertEqual(ended, absent)
        XCTAssertEqual(active.nextEnding(), 2000 + 7 * 86_400)
        XCTAssertEqual(ended.nextEnding(), absent.nextEnding())
        XCTAssertFalse(try active.encoded().contains("notNow"))
    }

    /// A settled plan change after the answer ends it; one before it does not.
    func testASettledChangeEndsTheAnswer() async throws {
        try await history(to: 40 * day)
        try await history(from: 40 * day + 4 * hour, to: end, plan: "prolite")
        var found = try await check(state: .init(answer: .init(.often, at: time(39 * day))))
        XCTAssertTrue(found.plan.settled.contains { $0.since == time(40 * day + 4 * hour) })
        XCTAssertNil(found.answer)
        XCTAssertEqual(found.state.answer?.ended, true)
        XCTAssertNotEqual(found.conclusion, .tightForYou)

        found = try await check(state: .init(answer: .init(.often, at: time(42 * day))))
        XCTAssertEqual(found.answer, .often)
        XCTAssertEqual(found.conclusion, .tightForYou)
    }

    /// The answer ends at the change's confirmation, not 24 hours after its first answer: Plus,
    /// then Pro 100 on day 1, not confirmed until day 3; `Often` given on day 2 ends.
    func testAnAnswerBeforeTheConfirmationEnds() async throws {
        try await history(to: 40 * day)
        try await write(codex(five: L(5, 41 * day + 5 * hour), weekly: L(10, weeklyReset(41 * day)),
                              plan: "prolite", at: 41 * day), at: 41 * day)
        try await history(from: 43 * day, to: end, plan: "prolite")
        let given = time(42 * day + hour)
        let found = try await check(state: .init(answer: .init(.often, at: given)))
        let change = try XCTUnwrap(found.plan.settled.first { $0.field == .plan })
        XCTAssertEqual(change.since, time(41 * day))
        XCTAssertEqual(change.confirmedAt, time(43 * day))
        XCTAssertNil(found.answer)
        XCTAssertNotEqual(found.conclusion, .tightForYou)
    }

    /// A block with no known reset is proven only while its last reading is 10 minutes old.
    func testABlockWithAnUnknownResetAfter600Seconds() async throws {
        try await history(to: end)
        let last = end + hour
        try await write(codex(five: L(20, end + 6 * hour), weekly: L(30, 66 * day), flag: true,
                              signals: [.provider], at: last), at: last)
        var found = try await check(asOf: last + 300)
        XCTAssertEqual(found.recheckAt, date(last + 601))
        found = try await check(asOf: last + 600)
        XCTAssertEqual(found.block?.closedProvenUntil, time(last + 600))
        XCTAssertEqual(found.block?.returnsAt, nil)
        XCTAssertEqual(found.conclusion, .blocking)
        XCTAssertEqual(found.recheckAt, date(last + 601))
        found = try await check(asOf: last + 601)
        XCTAssertNil(found.block)
        XCTAssertNotEqual(found.conclusion, .blocking)
    }

    // MARK: The setting

    func auditRows() async throws -> [(key: String, old: String?, new: String?)] {
        try await store.withPool { pool in
            try pool.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT key, old_value, new_value FROM settings_changes
                    WHERE key LIKE 'plan_check.%' ORDER BY id
                    """).map { ($0["key"], $0["old_value"], $0["new_value"]) }
            }
        }
    }

    /// Write, change, clear, expiry and a close mark through the real writer: each is kept as an
    /// event with both values NULL, and the state reads back as written.
    func testTheSettingRoundTrip() async throws {
        let account = codexKey
        let given = PlanCheckState(
            answer: .init(.aFewTimes, at: 100), payer: .init(.company, at: 100),
            shared: .init(true, at: 100),
            enteredPrice: .init(amount: "17.50", currency: "USD", rows: ["codex-plus"], at: 100))
        try await store.writePlanCheckState(given, tool: .codex, account: account)
        var read = try await store.readPlanCheckState(tool: .codex, account: account)
        XCTAssertEqual(read, given)

        var changed = given
        changed.answer = .init(.often, at: 200)
        try await store.writePlanCheckState(changed, tool: .codex, account: account)
        var expired = changed
        expired.answer?.ended = true
        try await store.writePlanCheckState(expired, tool: .codex, account: account)
        var dismissed = expired
        dismissed.lineClosed = .init(stopRunID: 9, at: 300)
        try await store.writePlanCheckState(dismissed, tool: .codex, account: account)
        read = try await store.readPlanCheckState(tool: .codex, account: account)
        XCTAssertEqual(read, dismissed)
        try await store.writePlanCheckState(.init(), tool: .codex, account: account)
        read = try await store.readPlanCheckState(tool: .codex, account: account)
        XCTAssertEqual(read, .init())

        let rows = try await auditRows()
        XCTAssertEqual(rows.count, 5)
        let expectedKey = "plan_check.codex.\(account.rawValue)"
        for row in rows {
            XCTAssertEqual(row.key, expectedKey)
            XCTAssertNil(row.old)
            XCTAssertNil(row.new)
        }
        // Another key keeps its values.
        try await store.writeSetting(key: "debug_mode_enabled", value: "1")
        let other = try await store.withPool { pool in
            try pool.read { db in
                try String.fetchOne(db, sql: """
                    SELECT new_value FROM settings_changes WHERE key = 'debug_mode_enabled'
                    """)
            }
        }
        XCTAssertEqual(other, "1")
    }

    /// A failed write logs the key's family and the kind of error, never the value or the
    /// database's own text.
    func testAFailedWriteLogsNoValue() async throws {
        let basename = "plan-check-\(UUID().uuidString.prefix(8))"
        Logger.useLogFile(basename: basename)
        defer {
            Logger.useLogFile(basename: ProductIdentity.logBasename)
            try? FileManager.default.removeItem(at: Logger.logFileURL(basename: basename))
        }
        let marker = "PLAN-CHECK-MARKER-\(UUID().uuidString.prefix(6))"
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    CREATE TRIGGER refuse_all BEFORE INSERT ON settings
                    BEGIN SELECT RAISE(ABORT, '\(marker)'); END
                    """)
            }
        }
        let state = PlanCheckState(enteredPrice: .init(amount: "12", currency: "USD", rows: [],
                                                       word: "\(marker)-value", at: 0))
        do {
            try await store.writePlanCheckState(state, tool: .codex, account: codexKey)
            XCTFail("the write should fail")
        } catch {}
        let url = Logger.logFileURL(basename: basename)
        let sentinel = "plan-check-probe-\(UUID().uuidString)"
        Logger.error(sentinel, component: .sqliteStore)
        var log = ""
        for _ in 0..<100 {
            log = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            if log.contains(sentinel) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(log.contains("Setting write failed"))
        XCTAssertTrue(log.contains("plan_check"))
        XCTAssertFalse(log.contains(marker))
        XCTAssertFalse(log.contains(codexKey.rawValue))
    }
}
