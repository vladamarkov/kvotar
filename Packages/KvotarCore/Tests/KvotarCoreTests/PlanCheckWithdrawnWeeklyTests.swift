import XCTest
import GRDB
@testable import KvotarCore

/// A weekly limit the provider withdraws and brings back (docs/spec/plan-check-v2.md, "A withdrawn
/// weekly reading"): a dated reading, then 0 % with no reset time while that window is still open,
/// once or several times, then the same window again. That is one window with one total: the
/// withdrawn zeros are not use, not a reset, not proof of a refill and not the window's last
/// reading. Each case beside the same history without the zeros, which it must equal. Every
/// history goes through the real run writer; the app's path reads the store's recorded windows.
final class PlanCheckWithdrawnWeeklyTests: PlanCheckTestCase {

    private let m: TimeInterval = 60
    private let codexWeekly = PlanCheckLimit(slot: "primary", seconds: 604_800)
    private let claudeWeekly = PlanCheckLimit.accountWeekly
    private let model = PlanCheckLimit(slot: "secondary", model: "m", seconds: 604_800)
    var reader: PlanCheckReader { PlanCheckReader(store: store, table: table) }

    private func key(_ name: String) -> AccountKey { AccountKey(rawValue: "codex:synthetic-\(name)") }
    private func claudeKey(_ name: String) -> AccountKey { AccountKey(rawValue: "claude:synthetic-\(name)") }

    /// One reading: the time, the percent and its reset (nil: none sent).
    typealias R = (at: TimeInterval, used: Double, reset: TimeInterval?)

    /// Codex readings of the weekly alone, in the primary slot, as a weekly-only plan sends it.
    private func codexWeeklyOnly(_ a: AccountKey, _ readings: [R], saved: SavedResets? = nil) async throws {
        for r in readings {
            try await write(codex(weekly: L(r.used, r.reset), weeklyInPrimary: true, plan: "prolite",
                                  account: a, saved: saved, at: r.at), at: r.at)
        }
    }

    /// `readings` without the undated zeros: the history the withdrawn one must equal.
    private func withoutZeros(_ readings: [R]) -> [R] {
        readings.filter { !($0.used == 0 && $0.reset == nil) }
    }

    /// The weeks as the plan check reads them; `recorded`: with Kvotar's record of weekly windows,
    /// as the app passes it.
    private func weeks(_ tool: Tool, _ a: AccountKey, asOf: TimeInterval,
                       recorded: Bool = false) async throws -> LimitWeeks {
        let r = try await runs(tool, a)
        let record = PlanOnRecord.read(runs: r, tool: tool, table: table, asOf: date(asOf))
        let windows = recorded
            ? try await store.readPlanCheckRecord(tool: tool, account: a, since: base - 90 * day,
                                                  olderAsOf: nil).windows
            : []
        return LimitWeeks.read(runs: r, record: record, table: table, tool: tool, asOf: date(asOf),
                               windows: windows)
    }

    private func week(_ w: LimitWeeks, _ id: PlanCheckLimit, at t: TimeInterval,
                      file: StaticString = #filePath, line: UInt = #line) throws -> LimitWeeks.LimitWeek {
        try XCTUnwrap(w.limit(id)?.weeks.first { $0.week.holds(time(t)) },
                      "no week of \(id.key) holds \(t / m) minutes", file: file, line: line)
    }

    /// What identifies an early reset to the developer and the stored answer, with what it
    /// proved. A window's end is named by the window's last weekly reading alone
    /// (`ResetAnswer.isFor`): when the end was seen is left out for it, as the window's dates are
    /// the window boundaries' own (`codexWindows`), which keep every reading as read.
    private func keys(_ w: LimitWeeks) -> [String] {
        w.earlyResets.map { e in
            "\(e.limit.key) before=\(e.before - t0) at=\(e.windowEnd == nil ? e.at - t0 : -1) used=\(e.usedAt) refill=\(e.refillProven) "
                + "end=\(e.windowEnd.map { "\($0.percent)/\($0.pressure)" } ?? "-") rescue=\(String(describing: e.rescue))"
        }
    }

    // MARK: The sums

    /// 10, 46, [0 undated], 46, 50 on one deadline: 50, as without the zero, on both sums, with no
    /// early reset. It read 96 before.
    func testAWithdrawnZeroAndTheSameWindowBackIsOneTotal() async throws {
        let R = 6 * day
        let seq: [R] = [(day, 10, R), (day + hour, 46, R), (day + hour + 2 * m, 0, nil),
                        (day + hour + 4 * m, 46, R), (day + 2 * hour, 50, R)]
        try await codexWeeklyOnly(key("a"), seq)
        try await codexWeeklyOnly(key("control"), withoutZeros(seq))
        for recorded in [false, true] {
            let a = try await weeks(.codex, key("a"), asOf: R + hour, recorded: recorded)
            let control = try await weeks(.codex, key("control"), asOf: R + hour, recorded: recorded)
            let w = try week(a, codexWeekly, at: day)
            XCTAssertEqual(w.lowSum, 50, "recorded \(recorded)")
            XCTAssertEqual(w.highSum, 50, "recorded \(recorded)")
            XCTAssertEqual(w.highestUsable, 50)
            XCTAssertEqual(w, try week(control, codexWeekly, at: day))
            XCTAssertEqual(keys(a), [])
        }
    }

    /// The case behind it: 46, [0], 46, [0], [0], then 0 with a new deadline two days early, 2.
    /// The old window is 46 and ends at 46; the new one is 2. On the app's path the recorded end
    /// lies after the zeros: still one end, at 46, keyed as without the zeros.
    func testRepeatedWithdrawalsThenANewWindow() async throws {
        let t = 5 * day, R = 7 * day, R2 = t + 16 * m + 7 * day
        let seq: [R] = [(hour, 10, R), (t, 46, R), (t + 2 * m, 0, nil), (t + 4 * m, 46, R),
                        (t + 8 * m, 46, R), (t + 10 * m, 0, nil), (t + 13 * m, 0, nil),
                        (t + 16 * m, 0, R2), (t + hour, 2, R2)]
        try await codexWeeklyOnly(key("b"), seq)
        try await codexWeeklyOnly(key("control"), withoutZeros(seq))
        for recorded in [false, true] {
            let b = try await weeks(.codex, key("b"), asOf: 6 * day, recorded: recorded)
            let control = try await weeks(.codex, key("control"), asOf: 6 * day, recorded: recorded)
            let old = try week(b, codexWeekly, at: t)
            XCTAssertEqual(old.lowSum, 46, "recorded \(recorded)")
            XCTAssertEqual(old.highSum, 46, "recorded \(recorded)")
            XCTAssertEqual(try week(b, codexWeekly, at: t + hour).lowSum, 2)
            let same = try week(control, codexWeekly, at: t)
            if recorded {
                XCTAssertEqual(old, same)
            } else {
                // From the readings alone the old window ends at the first withdrawn zero, where
                // no window was running: the same figures and marks.
                XCTAssertEqual(old.week.end, time(t + 10 * m))
                XCTAssertEqual([old.lowSum, old.highSum, old.highestUsable], [same.lowSum, same.highSum, same.highestUsable])
                XCTAssertEqual([old.mark, old.hits, old.isRead] as [AnyHashable?], [same.mark, same.hits, same.isRead])
            }
            XCTAssertEqual(keys(b), keys(control), "recorded \(recorded)")
            let end = try XCTUnwrap(b.earlyResets.first, "recorded \(recorded)")
            XCTAssertEqual(b.earlyResets.count, 1, "\(keys(b))")
            XCTAssertEqual(end.windowEnd?.percent, 46)
            XCTAssertEqual(end.before, time(t + 8 * m), "the last dated reading names the end")
        }
        let later = try await weeks(.codex, key("b"), asOf: 9 * day, recorded: true)
        XCTAssertEqual(try week(later, codexWeekly, at: t).lowSum, 46)
    }

    /// Withdrawn at 93: the window that ended keeps its end pressure.
    func testAWindowWithdrawnAt93KeepsItsEndPressure() async throws {
        let t = 5 * day, R = 7 * day, R2 = t + 16 * m + 7 * day
        let seq: [R] = [(hour, 10, R), (t, 93, R), (t + 2 * m, 0, nil), (t + 4 * m, 93, R),
                        (t + 10 * m, 0, nil), (t + 13 * m, 0, nil), (t + 16 * m, 0, R2), (t + hour, 2, R2)]
        try await codexWeeklyOnly(key("c"), seq)
        let w = try await weeks(.codex, key("c"), asOf: 6 * day, recorded: true)
        let end = try XCTUnwrap(w.earlyResets.first { $0.windowEnd != nil })
        XCTAssertEqual(end.windowEnd?.percent, 93)
        XCTAssertEqual(end.windowEnd?.pressure, true)
        XCTAssertEqual(w.earlyResets.count, 1, "\(keys(w))")
        let old = try week(w, codexWeekly, at: t)
        XCTAssertEqual(old.mark, .rescued)
        XCTAssertEqual(old.lowSum, 93)
    }

    /// The replacement window's first reading is not zero: 46, [0], [0], 5 with a new deadline, 8.
    func testANonzeroFirstReadingOfTheReplacement() async throws {
        let t = 5 * day, R = 7 * day, R2 = t + 16 * m + 7 * day
        let seq: [R] = [(hour, 10, R), (t, 46, R), (t + 10 * m, 0, nil), (t + 13 * m, 0, nil),
                        (t + 16 * m, 5, R2), (t + hour, 8, R2)]
        try await codexWeeklyOnly(key("d"), seq)
        try await codexWeeklyOnly(key("control"), withoutZeros(seq))
        for recorded in [false, true] {
            let d = try await weeks(.codex, key("d"), asOf: 6 * day, recorded: recorded)
            let control = try await weeks(.codex, key("control"), asOf: 6 * day, recorded: recorded)
            XCTAssertEqual(try week(d, codexWeekly, at: t).lowSum, 46, "recorded \(recorded)")
            XCTAssertEqual(try week(d, codexWeekly, at: t + hour).lowSum, 8, "recorded \(recorded)")
            XCTAssertEqual(d.earlyResets.first?.windowEnd?.percent, 46, "recorded \(recorded)")
            XCTAssertEqual(keys(d), keys(control), "recorded \(recorded)")
        }
    }

    /// The return lower than before: 46, [0], 30 on one deadline reads as 46 → 30 with the zero
    /// absent: a fall in the same window.
    func testAReturnBelowTheWithdrawnFigureIsReadAsWithoutTheZero() async throws {
        let R = 6 * day
        let seq: [R] = [(day, 46, R), (day + 2 * m, 0, nil), (day + 4 * m, 30, R), (day + hour, 35, R)]
        try await codexWeeklyOnly(key("e"), seq)
        try await codexWeeklyOnly(key("control"), withoutZeros(seq))
        let e = try await weeks(.codex, key("e"), asOf: R + hour)
        let control = try await weeks(.codex, key("control"), asOf: R + hour)
        XCTAssertEqual(try week(e, codexWeekly, at: day), try week(control, codexWeekly, at: day))
        XCTAssertEqual(keys(e), keys(control))
    }

    // MARK: Run-outs

    /// 100, [0 undated], 100: one run-out, not two.
    func testAFullWindowWithdrawnAndBackIsOneHit() async throws {
        let R = 6 * day
        let seq: [R] = [(day, 80, R), (day + hour, 100, R), (day + hour + 2 * m, 0, nil),
                        (day + hour + 4 * m, 100, R), (day + hour + 10 * m, 100, R)]
        try await codexWeeklyOnly(key("f"), seq)
        let w = try await weeks(.codex, key("f"), asOf: R + hour)
        XCTAssertEqual(w.limit(codexWeekly)?.runOuts.count, 1)
        XCTAssertEqual(try week(w, codexWeekly, at: day).hits, 1)
        XCTAssertEqual(keys(w), [])
    }

    // MARK: Claude's weekly, and a model's

    /// Claude's weekly in its own slot: the same sum, and one hit for 100, [0], 100.
    func testClaudesWeekly() async throws {
        let R = 6 * day
        func cw(_ a: AccountKey, _ readings: [R]) async throws {
            for r in readings {
                try await write(claude(weekly: L(r.used, r.reset), credential: "max", account: a, at: r.at), at: r.at)
            }
        }
        let sums: [R] = [(day, 10, R), (day + hour, 46, R), (day + hour + 2 * m, 0, nil),
                         (day + hour + 4 * m, 46, R), (day + 2 * hour, 50, R)]
        try await cw(claudeKey("g"), sums)
        try await cw(claudeKey("control"), withoutZeros(sums))
        let g = try await weeks(.claude, claudeKey("g"), asOf: R - hour)
        let control = try await weeks(.claude, claudeKey("control"), asOf: R - hour)
        XCTAssertEqual(try week(g, claudeWeekly, at: day).lowSum, 50)
        XCTAssertEqual(try week(g, claudeWeekly, at: day).highSum, 50)
        XCTAssertEqual(try week(g, claudeWeekly, at: day), try week(control, claudeWeekly, at: day))
        XCTAssertEqual(keys(g), [])

        try await cw(claudeKey("h"), [(day, 80, R), (day + hour, 100, R), (day + hour + 2 * m, 0, nil),
                                      (day + hour + 4 * m, 100, R)])
        let h = try await weeks(.claude, claudeKey("h"), asOf: R - hour)
        XCTAssertEqual(h.limit(claudeWeekly)?.runOuts.count, 1)
        XCTAssertEqual(keys(h), [])
    }

    /// A model's weekly limit withdrawn and back, the account's weekly steady.
    func testAModelsWeekly() async throws {
        let R = 6 * day
        let seq: [R] = [(day, 10, R), (day + hour, 46, R), (day + hour + 2 * m, 0, nil),
                        (day + hour + 4 * m, 46, R), (day + 2 * hour, 50, R)]
        for (name, readings) in [("i", seq), ("control", withoutZeros(seq))] {
            for r in readings {
                try await write(codex(weekly: L(10, R), weeklyInPrimary: true,
                                      models: [M(key: "m", used: r.used, reset: r.reset)],
                                      account: key(name), at: r.at), at: r.at)
            }
        }
        let i = try await weeks(.codex, key("i"), asOf: R + hour)
        let control = try await weeks(.codex, key("control"), asOf: R + hour)
        XCTAssertEqual(try week(i, model, at: day).lowSum, 50)
        XCTAssertEqual(try week(i, model, at: day), try week(control, model, at: day))
        XCTAssertEqual(keys(i), keys(control))
    }

    // MARK: Through the reader: the questions, the answer's identity, older readings

    private func sql(_ text: String, _ arguments: StatementArguments = []) async throws {
        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: text, arguments: arguments) }
        }
    }

    private func read(_ a: AccountKey, _ t: TimeInterval) async throws -> PlanCheckResult {
        try await reader.read(tool: .codex, account: a, asOf: date(t), calendar: MonthlyRecord.utc)
    }

    private func row(_ result: PlanCheckResult, at t: TimeInterval) throws -> PlanCheckHistory.Week {
        try XCTUnwrap((result.weeklyHistory.completed + [result.weeklyHistory.open].compactMap { $0 })
            .first { $0.period.holds(time(t)) }, "no window holds \(t / m) minutes")
    }

    /// With saved resets read throughout: no question from a withdrawal, the window's end asked
    /// once, keyed as without the zeros, and the week's figure the window's own.
    func testNoQuestionFromAWithdrawalAndTheSameKey() async throws {
        let saved = SavedResets(count: 1, complete: true)
        let t = 5 * day, R = 7 * day, R2 = t + 16 * m + 7 * day
        let seq: [R] = [(hour, 10, R), (t, 46, R), (t + 2 * m, 0, nil), (t + 4 * m, 46, R),
                        (t + 8 * m, 46, R), (t + 10 * m, 0, nil), (t + 13 * m, 0, nil),
                        (t + 16 * m, 0, R2), (t + hour, 2, R2)]
        try await codexWeeklyOnly(key("j"), seq, saved: saved)
        try await codexWeeklyOnly(key("control"), withoutZeros(seq), saved: saved)
        let j = try await read(key("j"), 6 * day)
        let control = try await read(key("control"), 6 * day)
        let identity = { (r: PlanCheckResult) in
            r.resets.map { "\($0.reset.limit.key) \($0.reset.before) \($0.reset.at) asks=\($0.asks)" }
        }
        XCTAssertEqual(identity(j), identity(control))
        XCTAssertEqual(j.resets.count, 1, "\(identity(j))")
        XCTAssertEqual(try row(j, at: t).atLeast, 46)
        XCTAssertEqual(try row(j, at: t).atLeast, try row(control, at: t).atLeast)

        // A same-deadline withdrawal alone asks nothing.
        let R3 = 6 * day
        try await codexWeeklyOnly(key("k"), [(day, 10, R3), (day + hour, 46, R3), (day + hour + 2 * m, 0, nil),
                                             (day + hour + 4 * m, 46, R3), (day + 2 * hour, 50, R3)], saved: saved)
        let k = try await read(key("k"), R3 + hour)
        XCTAssertEqual(identity(k), [])
        XCTAssertEqual(try row(k, at: day).atLeast, 50)
    }

    /// 100 in an older reading, then [0] and 100 in new ones: the week's dated hits, from the
    /// timeline of older and new readings, are one, not two around a refill.
    func testTheTimelineCountsOneHitAcrossOlderAndNew() async throws {
        let R = 7 * day
        try await olderPlan()
        for (t, used) in [(day, 80.0), (2 * day, 100.0)] { try await older(t, used, R) }
        for (t, used, reset) in [(2 * day + 2 * m, 0.0, nil), (2 * day + 4 * m, 100, R), (3 * day, 100, R)] as [R] {
            try await write(codex(five: L(5, t + 5 * hour), weekly: L(used, reset), at: t), at: t)
        }
        try await sql("UPDATE known_accounts SET plan_type = 'plus' WHERE account_key = ?", [codexKey.rawValue])
        let result = try await read(codexKey, 4 * day)
        XCTAssertEqual(try row(result, at: 2 * day).datedHits.count, 1)
    }

    private func olderPlan() async throws {
        let rollup = time(0.5 * day)
        try await sql("""
            INSERT INTO history_rollups (tool, hour_start, snapshot_count, plan_type, last_polled_at,
                account_key) VALUES ('codex', ?, 1, 'plus', ?, ?)
            """, [rollup - rollup % 3_600, rollup, codexKey.rawValue])
    }

    /// An older reading of the account's Codex weekly, as an older Kvotar left it.
    private func older(_ t: TimeInterval, _ used: Double, _ reset: TimeInterval) async throws {
        try await sql("""
            INSERT INTO quota_series (tool, polled_at, primary_used_pct, primary_resets_at,
                primary_window_seconds, secondary_used_pct, secondary_resets_at,
                secondary_window_seconds, account_key) VALUES ('codex', ?, 5, ?, 18000, ?, ?, 604800, ?)
            """, [time(t), time(t + 5 * hour), used, time(reset), codexKey.rawValue])
    }

    /// Older readings of the window (from before Kvotar's first run) and new ones joined across
    /// the withdrawal: 10, 46 older; [0], 46, 50 new. One window, 50.
    func testOlderAndNewReadingsJoinedAcrossTheWithdrawal() async throws {
        try await olderPlan()
        let R = 7 * day
        for (t, used) in [(day, 10.0), (2 * day, 46.0)] { try await older(t, used, R) }
        for (t, used, reset) in [(3 * day, 0.0, nil), (3 * day + 4 * m, 46, R), (4 * day, 50, R)] as [R] {
            try await write(codex(five: L(5, t + 5 * hour), weekly: L(used, reset), at: t), at: t)
        }
        try await sql("UPDATE known_accounts SET plan_type = 'plus' WHERE account_key = ?", [codexKey.rawValue])
        let result = try await read(codexKey, 5 * day)
        XCTAssertEqual(try row(result, at: 2 * day).atLeast, 50)
        XCTAssertEqual(result.resets.map(\.reset.limit), [])
    }

    // MARK: Unchanged

    /// Codex's weekly not started (0 % with no reset before any dated reading of the window), a
    /// dated zero, an expired window, a reading whose reset is unreadable and is not 0 %, a real
    /// early reset (a dated fall, or a new deadline): each as before.
    func testShapesThatAreNoWithdrawal() async throws {
        let R = 8 * day
        // Not started, then the window's first dated reading.
        try await codexWeeklyOnly(key("idle"), [(day, 0, nil), (day + 4 * hour, 0, nil), (2 * day, 20, R)])
        let idle = try await weeks(.codex, key("idle"), asOf: 3 * day)
        XCTAssertEqual(idle.limit(codexWeekly)?.points.filter { $0.reset == nil }.count, 2,
                       "the idle readings stay")
        XCTAssertEqual(try week(idle, codexWeekly, at: 2 * day).lowSum, 20)

        // A dated zero inside the window: a refill from zero.
        try await codexWeeklyOnly(key("dated"), [(2 * day, 46, R), (2 * day + 2 * m, 0, R), (3 * day, 30, R)])
        let dated = try await weeks(.codex, key("dated"), asOf: 4 * day)
        XCTAssertEqual(dated.earlyResets.map(\.refillProven), [true])
        XCTAssertEqual(try week(dated, codexWeekly, at: 2 * day).lowSum, 76)

        // An expired window: a zero more than a minute after the deadline is the window not started.
        let R1 = 3 * day
        try await codexWeeklyOnly(key("expired"), [(2 * day, 46, R1), (R1 + 2 * m, 0, nil), (R1 + hour, 10, R1 + 7 * day)])
        let expired = try await weeks(.codex, key("expired"), asOf: 4 * day)
        XCTAssertEqual(expired.limit(codexWeekly)?.points.filter { $0.percent == 0 }.count, 1)

        // Unreadable, not 0 %: keeps its use.
        try await codexWeeklyOnly(key("unreadable"), [(2 * day, 10, R), (2 * day + hour, 46, nil), (3 * day, 50, R)])
        let unreadable = try await weeks(.codex, key("unreadable"), asOf: 4 * day)
        XCTAssertEqual(unreadable.limit(codexWeekly)?.points.filter { $0.reset == nil }.map(\.percent), [46])

        // A dated fall on one deadline, and a new deadline: one early reset each, from 46.
        try await codexWeeklyOnly(key("fall"), [(2 * day, 46, R), (2 * day + 2 * m, 10, R), (3 * day, 12, R)])
        let fall = try await weeks(.codex, key("fall"), asOf: 4 * day)
        XCTAssertEqual(fall.earlyResets.map(\.usedAt), [46])
        XCTAssertEqual(fall.earlyResets.map(\.refillProven), [false])
        try await codexWeeklyOnly(key("new"), [(2 * day, 46, R), (2 * day + 2 * m, 0, 9 * day), (3 * day, 12, 9 * day)])
        let new = try await weeks(.codex, key("new"), asOf: 4 * day)
        XCTAssertEqual(new.earlyResets.map(\.usedAt), [46])
        XCTAssertEqual(new.earlyResets.map(\.refillProven), [true])
    }
}
