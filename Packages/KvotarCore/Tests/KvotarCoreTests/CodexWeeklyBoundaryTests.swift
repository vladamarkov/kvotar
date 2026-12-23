import GRDB
import XCTest
@testable import KvotarCore

/// The first and last figures of a Codex week, through the poll writer and the account reader.
final class CodexWeeklyBoundaryTests: PlanCheckTestCase {
    private var last: TimeInterval { 5 * day }
    private var zero: TimeInterval { last + 120 }
    private var next: TimeInterval { last + 600 }
    private var now: TimeInterval { next + week + hour }

    private func sample(_ at: TimeInterval, _ used: Double?, _ reset: TimeInterval?,
                        plan: String = "plus", models: [M] = []) async throws {
        try await write(codex(five: L(5, at + 5 * hour), weekly: L(used, reset),
                              models: models, plan: plan, at: at), at: at)
    }

    private func importWeekly(_ percent: Double, plan: String? = "plus") async throws {
        let reading = PastLimitReading(tool: .codex, source: .codexLog, account: nil, readAt: time(last),
                                       limitKey: "", limitName: nil, slot: .secondary, usedPct: percent,
                                       resetsAt: time(week), windowSeconds: 604_800, planType: plan)
        let written = try await store.importPastLimitReadings(
            .init(source: .codexLog, start: time(zero), candidates: [
                .init(sessionId: nil, headerAccount: codexKey, reading: reading)
            ], expectedLiveAccount: nil), isCancelled: { false })
        XCTAssertEqual(written, .written(rows: 1))
        let key = codexKey.rawValue
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: "UPDATE known_accounts SET plan_type = 'plus' WHERE account_key = ?",
                               arguments: [key])
            }
        }
    }

    private func reopen() throws -> PlanCheckReader {
        store = nil
        store = try SQLiteStore(path: dbPath)
        return PlanCheckReader(store: store, table: table)
    }

    private func read(_ reader: PlanCheckReader, at: TimeInterval? = nil) async throws -> PlanCheckResult {
        try await reader.read(tool: .codex, account: codexKey, asOf: date(at ?? now), calendar: MonthlyRecord.utc)
    }

    func testCoveredReplacementKeepsItsFirstReadingOutOfTheOldUpperBound() async throws {
        try await poll(from: 0, to: last, every: 4 * hour) { t in
            codex(five: L(5, t + 5 * hour), weekly: L(46, week), at: t)
        }
        try await sample(next, 52, next + week)
        try await sample(next + 120, 60, next + week)
        let result = try await read(reopen())
        let rows = result.weeklyHistory.completed
        XCTAssertEqual(rows.map(\.atLeast), [60, 46])
        XCTAssertEqual(rows.last?.covered, true)
        XCTAssertEqual(rows.last?.atMost, 46)
        XCTAssertEqual(rows.first?.covered, false)
        XCTAssertNil(rows.first?.atMost)
        let comparison = result.compare(target: .custom(percent: 50), table: table)
        let weekly = comparison.weeks.filter { $0.limit == .accountWeekly }
        XCTAssertEqual(weekly.last?.share?.mostVersusTarget, .below)
        XCTAssertEqual(weekly.first?.use, 60)
        let end = try XCTUnwrap(result.resets.first?.reset)
        XCTAssertFalse(end.refillProven)
        XCTAssertEqual(end.afterHigh, 0, "the replacement gives no evidence of a fall within the old week")
        XCTAssertNil(end.crossing)
    }

    func testTwoFullWeeksGiveTwoDatedHits() async throws {
        try await sample(last, 100, week)
        try await sample(next, 100, next + week)
        let result = try await read(reopen())
        XCTAssertEqual(result.weeklyHistory.completed.map(\.datedHits.count), [1, 1])
        XCTAssertEqual(result.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
    }

    func testIdleBeforeFirstWindowDoesNotHideUse() async throws {
        try await sample(zero, 0, nil)
        try await sample(next, 52, next + week)
        let result = try await read(reopen())
        XCTAssertEqual(result.weeklyHistory.completed.map(\.atLeast), [52])
        XCTAssertTrue(result.resets.isEmpty)
    }

    func testImportedPressureAndNextHitSurviveReopening() async throws {
        try await sample(zero, 0, nil)
        try await sample(zero + 120, 0, nil)
        try await sample(next, 100, next + week)
        try await importWeekly(93)
        let before = try await runs(.codex)
        let result = try await read(reopen())
        let rows = result.weeklyHistory.completed
        XCTAssertEqual(rows.map(\.atLeast), [100, 93])
        XCTAssertEqual(rows.map(\.rescued), [false, true])
        XCTAssertEqual(rows.last?.period.end, time(zero))
        XCTAssertEqual(result.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 1))
        XCTAssertEqual(result.resets.map(\.reset.before), [time(last)])
        let event = try XCTUnwrap(result.resets.first?.reset)
        XCTAssertEqual(event.at, time(zero))
        XCTAssertEqual(event.usedAt, 93)
        XCTAssertEqual(event.windowEnd?.pressure, true)
        XCTAssertFalse(event.refillProven)
        XCTAssertEqual(event.savedReset, .unknown)
        let facts = try await store.limitFactsForTesting(.codex, from: base, until: date(now),
                                                         calendar: MonthlyRecord.utc)
        let history = facts.windows.filter { $0.limit == .accountWeekly }.sorted { $0.start > $1.start }
        XCTAssertEqual(history.map(\.peak), [100, 93])
        XCTAssertEqual(history.map(\.actualEnd), [date(next + week), date(zero)])
        let after = try await runs(.codex)
        XCTAssertEqual(before, after)
    }

    func testPendingWithdrawalExpiresOrReturnsWithoutAnEnd() async throws {
        try await sample(zero, 0, nil)
        try await importWeekly(46)
        let reader = try reopen()
        let pending = try await read(reader, at: next)
        XCTAssertEqual(pending.weeklyHistory.open?.atLeast, 46)
        XCTAssertNil(pending.weeklyHistory.open?.observed)
        XCTAssertTrue(pending.resets.isEmpty)
        let expired = try await read(reader, at: week + hour)
        XCTAssertEqual(expired.weeklyHistory.completed.map(\.atLeast), [46])
        XCTAssertTrue(expired.resets.isEmpty)
        try await sample(next, 46, week)
        let back = try await read(reader, at: week + hour)
        XCTAssertEqual(back.weeklyHistory.completed.map(\.atLeast), [46])
        XCTAssertTrue(back.resets.isEmpty)
        try await sample(next + 60, 0, nil)
        try await sample(next + hour, 52, next + hour + week)
        let replaced = try await read(reader, at: now + hour)
        XCTAssertEqual(replaced.weeklyHistory.completed.map(\.atLeast), [52, 46])
        XCTAssertEqual(replaced.resets.map(\.reset.before), [time(next)])
        let cold = try await read(reopen(), at: now + hour)
        XCTAssertEqual(replaced, cold)
    }

    func testEarlierRunAndLaterModelReadingDecideOneEnd() async throws {
        try await sample(last + 60, nil, week, models: [M(key: "m", used: 93, reset: week)])
        try await sample(zero, 0, nil)
        try await sample(next, 5, next + week)
        try await importWeekly(40)
        let result = try await read(reopen())
        XCTAssertEqual(result.resets.map(\.reset.before), [time(last)])
        let reset = try XCTUnwrap(result.resets.first?.reset)
        XCTAssertEqual(reset.limit, .accountWeekly)
        XCTAssertEqual(reset.usedAt, 40)
        // The poll with a deadline but no figure created a record. Its observed end wins.
        XCTAssertEqual(reset.at, time(next))
        let raw = PlanCheck.evaluate(.init(tool: .codex, account: codexKey, runs: try await runs(.codex),
                                           table: table, asOf: date(now), older: result.older))
        XCTAssertEqual(raw.resets.map(\.reset.at), [time(zero)])
        XCTAssertEqual(raw.resets.map(\.reset.before), [time(last)])
        XCTAssertEqual(reset.windowEnd?.limit.model, "m")
        XCTAssertEqual(reset.windowEnd?.percent, 93)
        XCTAssertEqual(reset.windowEnd?.pressure, true)
        XCTAssertEqual(result.weeklyHistory.completed.map(\.atLeast), [5, 40])
    }

    func testOnlyTheFormerLastZeroForThisEndCanAnswerIt() async throws {
        try await sample(zero, 0, nil)
        try await sample(zero + 120, 0, nil)
        try await sample(next, 5, next + week)
        try await importWeekly(93)
        let reader = try reopen()
        let first = try await read(reader)
        let end = try XCTUnwrap(first.resets.first?.reset)
        XCTAssertEqual(end.before, time(last))
        XCTAssertEqual(end.at, time(zero))
        typealias Answer = PlanCheckState.ResetAnswer
        let key = PlanCheckLimit.accountWeekly.key
        let old = time(zero + 120)
        var state = PlanCheckState()
        let unrelated = [
            Answer(limit: key, before: time(zero), resetAt: time(next), value: .denied, at: time(now)),
            Answer(limit: key, before: old, resetAt: time(next + hour), value: .denied, at: time(now)),
            Answer(limit: PlanCheckLimit.accountFiveHour.key, before: old, resetAt: time(next),
                   value: .denied, at: time(now)),
            Answer(limit: key, before: old, resetAt: time(next), value: .denied, at: time(now), ended: true)
        ]
        state.resetAnswers = unrelated
        XCTAssertNil(state.answer(for: end))
        for value in Answer.Value.allCases {
            let legacy = Answer(limit: key, before: old, resetAt: time(next), value: value, at: time(now))
            let current = Answer(limit: key, before: time(last), resetAt: time(zero), value: value, at: time(now))
            for answer in [legacy, current] {
                state.resetAnswers = unrelated + [answer]
                try await store.writePlanCheckState(state, tool: .codex, account: codexKey)
                let result = try await reader.reevaluate(tool: .codex, account: codexKey, asOf: date(now),
                                                         calendar: MonthlyRecord.utc)
                XCTAssertEqual(result.resets.map(\.answer), [value])
                XCTAssertEqual(result.resets.map(\.reset.windowEnd?.answer), [value])
                XCTAssertEqual(result.weeklyHistory.completed.last?.rescued, value != .denied)
                XCTAssertEqual(result.resets.map(\.asks), [false])
                XCTAssertEqual(result.state, state)
            }
        }
        let no = Answer(limit: key, before: old, resetAt: time(next), value: .denied, at: time(now))
        state.resetAnswers = unrelated + [no]
        XCTAssertNil(state.endingResetAnswers(before: time(next)).answer(for: end))
        try await store.writePlanCheckState(state, tool: .codex, account: codexKey)
        try await reader.saveResetAnswer(.confirmed, for: end, tool: .codex, account: codexKey, asOf: date(now))
        let edited = try await read(reopen())
        XCTAssertEqual(edited.resets.map(\.answer), [.confirmed])
        XCTAssertEqual(edited.state.resetAnswers?.last?.before, time(last))
        XCTAssertEqual(edited.state.resetAnswers.map { Array($0.dropLast()) }, unrelated)
        state.resetAnswers = (edited.state.resetAnswers ?? []) + [no]
        XCTAssertEqual(state.answer(for: end), .confirmed)
        try await store.writePlanCheckState(state, tool: .codex, account: codexKey)
        let both = try await read(reader)
        XCTAssertEqual(both.resets.map(\.reset.windowEnd?.answer), [.confirmed])
        let other = try await reader.read(tool: .codex, account: AccountKey(rawValue: "codex:synthetic-b"),
                                          asOf: date(now), calendar: MonthlyRecord.utc)
        XCTAssertNil(other.state.answer(for: end))
        let expired = try await read(reader, at: now + 100 * day)
        XCTAssertNil(expired.state.answer(for: end))
        XCTAssertTrue(expired.state.resetAnswers?.allSatisfy(\.ended) == true)
    }

    func testExcludedPlanDatesTheWithdrawalButCannotSupplyAPercentage() async throws {
        try await sample(zero, 0, nil)
        try await sample(next, 52, next + week)
        try await importWeekly(93, plan: "prolite")
        let result = try await read(reopen())
        XCTAssertEqual(result.weeklyHistory.completed.last?.earlierClaim, .otherTier)
        XCTAssertEqual(result.weeklyHistory.completed.last?.period.end, time(zero))
        XCTAssertEqual(result.weeklyHistory.completed.map(\.atLeast), [52, nil])
        XCTAssertTrue(result.resets.isEmpty)
    }

    func testLocalChangeUsesTheEarlierDeadlineOnly() async throws {
        try await sample(day, 93, week, plan: "prolite")
        try await sample(zero, 0, nil)
        try await sample(next, 52, next + week)
        try await sample(next + day, 52, next + week)
        let result = try await read(reopen())
        XCTAssertFalse(result.plan.counts(time(day)))
        XCTAssertTrue(result.plan.counts(time(zero)))
        let raw = PlanCheck.evaluate(.init(tool: .codex, account: codexKey, runs: try await runs(.codex),
                                           table: table, asOf: date(now)))
        for (evaluated, end) in [(raw, zero), (result, next)] {
            XCTAssertEqual(evaluated.weeklyHistory.completed.map(\.atLeast), [52, nil])
            XCTAssertEqual(evaluated.weeklyHistory.completed.last?.period.end, time(end))
            XCTAssertTrue(evaluated.resets.isEmpty)
            XCTAssertNil(evaluated.evidence.weeks.limit(.accountWeekly)?.points.first { $0.at == time(zero) })
        }
    }

    func testImportedZeroAfterAnUncountedReadingIsNoPeak() async throws {
        try await sample(next, 52, next + week)
        let ownRuns = try await runs(.codex)
        for word in [nil, "prolite"] as [String?] {
            let older = EarlyLook.Older(readings: [
                .init(at: time(last), percent: 93, reset: time(week), source: .codexLog),
                .init(at: time(zero), percent: 0, reset: nil, source: .codexLog)
            ], words: (word.map { [.init(at: time(day), word: $0)] } ?? [])
                + [.init(at: time(zero), word: "plus")], planNow: "plus")
            let result = PlanCheck.evaluate(.init(tool: .codex, account: codexKey, runs: ownRuns,
                                                  table: table, asOf: date(now), older: older))
            let prior = try XCTUnwrap(result.weeklyHistory.completed.last)
            XCTAssertEqual(prior.earlierClaim, word == nil ? .uncertain : .otherTier)
            XCTAssertNil(prior.countedPeak)
            XCTAssertNil(result.weeklyHistory.latestOlder[.accountWeekly])
            XCTAssertEqual(prior.period.end, time(zero))
            XCTAssertTrue(result.resets.isEmpty)
            XCTAssertEqual(result.weeklyHistory.completed.first?.atLeast, 52)
        }
    }

    func testImportedModelAndAccountHaveTheSamePressureAsLocalReadings() async throws {
        try await sample(zero, 0, nil)
        try await sample(next, 5, next + week)
        try await importWeekly(40)
        let key = codexKey.rawValue, at = time(last), due = time(week)
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO model_limit_series (tool, polled_at, limit_key, window_slot, used_pct,
                        resets_at, window_seconds, account_key) VALUES ('codex', ?, 'm', 'secondary', 93, ?, 604800, ?)
                    """, arguments: [at, due, key])
            }
        }
        let imported = try await read(reopen())
        let twin = AccountKey(rawValue: "codex:synthetic-local")
        let localReadings: [(TimeInterval, Double, TimeInterval?)] = [
            (last, 40, week), (zero, 0, nil), (next, 5, next + week)
        ]
        for (t, value, reset) in localReadings {
            let models = t == last ? [M(key: "m", used: 93, reset: week)] : []
            try await write(codex(five: L(5, t + 5 * hour), weekly: L(value, reset), models: models,
                                  account: twin, at: t), at: t)
        }
        let local = try await reopen().read(tool: .codex, account: twin, asOf: date(now), calendar: MonthlyRecord.utc)
        let old = try XCTUnwrap(imported.resets.first?.reset)
        XCTAssertEqual(old.usedAt, 40)
        XCTAssertEqual(old.windowEnd?.limit.model, "m")
        XCTAssertEqual(old.windowEnd?.percent, 93)
        XCTAssertEqual(old.windowEnd?.pressure, true)
        let localEnd = try XCTUnwrap(local.resets.first?.reset.windowEnd)
        XCTAssertEqual(old.windowEnd?.limit, localEnd.limit)
        XCTAssertEqual(old.windowEnd?.percent, localEnd.percent)
        XCTAssertEqual(old.windowEnd?.pressure, localEnd.pressure)
        XCTAssertEqual(old.windowEnd?.answer, localEnd.answer)
        XCTAssertEqual(imported.resets.map(\.reset.before), local.resets.map(\.reset.before))
        XCTAssertEqual(imported.weeklyHistory.completed.map(\.rescued), local.weeklyHistory.completed.map(\.rescued))
    }

    func testUncertainSightingDatesANewWithdrawalWithoutPressure() async throws {
        try await sample(zero, 0, nil)
        try await sample(next, 52, next + week)
        try await importWeekly(93, plan: nil)
        let result = try await read(reopen())
        XCTAssertEqual(result.weeklyHistory.completed.last?.earlierClaim, .uncertain)
        XCTAssertEqual(result.weeklyHistory.completed.last?.period.end, time(zero))
        XCTAssertTrue(result.resets.isEmpty)
        XCTAssertEqual(result.weeklyHistory.completed.map(\.atLeast), [52, nil])
    }

    func testOnlyWindowEvidenceChangesBetweenReadsOfOlderHits() async throws {
        try await sample(next + day, 100, last - 30 + week)
        let ownRuns = try await runs(.codex)
        let older = EarlyLook.Older(readings: [
            .init(at: time(last), percent: 100, reset: time(week), source: .codexLog),
            .init(at: time(next), percent: 100, reset: time(last - 30 + week), source: .codexLog)
        ], words: [.init(at: time(day), word: "plus")], planNow: "plus")
        func input(_ windows: [LimitWeeks.WindowSource]) -> PlanCheck.Input {
            .init(tool: .codex, account: codexKey, runs: ownRuns, table: table, asOf: date(now),
                  older: older, windows: windows)
        }
        // Raw dates put both readings in one week. An observed end keeps the first in its own week.
        let raw = PlanCheck.prepare(input([]))
        XCTAssertEqual(raw.history.completed.flatMap(\.datedHits).count, 1)
        let recorded = input([.init(start: time(0), scheduledEnd: time(week), end: time(next),
                                    width: 604_800, recorded: true)])
        let warm = PlanCheck.prepare(recorded, reusing: raw)
        XCTAssertEqual(warm.result(state: .init()), PlanCheck.evaluate(recorded))
        XCTAssertEqual(warm.history.completed.map(\.atLeast), [100, 100])
        XCTAssertEqual(warm.history.completed.map(\.datedHits.count), [1, 1])
        XCTAssertEqual(warm.result(state: .init())?.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
    }
}
