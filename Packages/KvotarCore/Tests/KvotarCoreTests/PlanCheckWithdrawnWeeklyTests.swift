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

    // MARK: A different window after a withdrawal (review c26, 1)

    /// The old window, withdrawn zeros, then a replacement with its own deadline: each window is
    /// its own, so the replacement starts from its own first reading and the old window takes
    /// nothing of it. Higher (full), equal, slightly lower and lower, beside the same deadline
    /// coming back, and beside a direct change of window with no zero.
    func testAReplacementWindowStartsFromItsOwnFirstReading() async throws {
        let t = 5 * day, R = 7 * day, n = t + hour, R2 = n + 7 * day
        struct Case { let name: String; let old: Double; let new: [Double]; let sums: (old: Double, new: Double) }
        let cases = [Case(name: "full", old: 100, new: [100], sums: (100, 100)),
                     Case(name: "equal", old: 46, new: [46, 50], sums: (46, 50)),
                     Case(name: "slightly", old: 46, new: [43, 45], sums: (46, 45)),
                     Case(name: "lower", old: 10, new: [20, 23], sums: (10, 23))]
        for c in cases {
            for zeros in [false, true] {
                let a = key("\(c.name)-\(zeros)")
                var seq: [R] = [(hour, 10, R), (t, c.old, R)]
                if zeros { seq += [(t + 2 * m, 0, nil), (t + 4 * m, 0, nil)] }
                for (k, used) in c.new.enumerated() { seq.append((n + TimeInterval(k) * hour, used, R2)) }
                try await codexWeeklyOnly(a, seq)
                for recorded in [false, true] {
                    let w = try await weeks(.codex, a, asOf: 6 * day, recorded: recorded)
                    let label = "\(c.name) zeros \(zeros) recorded \(recorded)"
                    let old = try week(w, codexWeekly, at: t), new = try week(w, codexWeekly, at: n)
                    XCTAssertNotEqual(old.week, new.week, label)
                    XCTAssertEqual([old.lowSum, old.highSum], [c.sums.old, c.sums.old], label)
                    XCTAssertEqual([new.lowSum, new.highSum], [c.sums.new, c.sums.new], label)
                    XCTAssertEqual(new.highestUsable, c.new.max(), label)
                    if c.name == "full" {
                        XCTAssertEqual(w.limit(codexWeekly)?.runOuts.count, 2, label)
                        XCTAssertEqual([old.runOuts, new.runOuts], [1, 1], label)
                        XCTAssertEqual(new.hits, 1, label)
                    }
                    XCTAssertEqual(w.earlyResets.filter { $0.windowEnd != nil }.map(\.usedAt), [c.old], "\(label) \(keys(w))")
                }
                if c.name == "full" {
                    let result = try await read(a, 6 * day)
                    XCTAssertEqual(try row(result, at: t).datedHits.count, 1, "\(c.name) zeros \(zeros)")
                    XCTAssertEqual(try row(result, at: n).datedHits.count, 1, "\(c.name) zeros \(zeros)")
                }
            }
        }
        // The same deadline back after the zeros stays one window.
        let same = key("same")
        try await codexWeeklyOnly(same, [(hour, 10, R), (t, 46, R), (t + 2 * m, 0, nil), (n, 46, R), (n + hour, 50, R)])
        for recorded in [false, true] {
            let w = try await weeks(.codex, same, asOf: 6 * day, recorded: recorded)
            let one = try week(w, codexWeekly, at: t)
            XCTAssertEqual(one.week, try week(w, codexWeekly, at: n + hour).week)
            XCTAssertEqual([one.lowSum, one.highSum], [50, 50], "recorded \(recorded)")
            XCTAssertEqual(keys(w), [])
        }
    }

    func testMovingTheDeadlineAloneCannotAddUseOrRunOutAgain() async throws {
        let t = 5 * day
        for shift in [-300.0, -90, 90, 300] {
            for pct in [46.0, 100] {
                let a = key("slip-\(shift)-\(pct)")
                let moved = week + shift
                try await codexWeeklyOnly(a, [(t, pct, week), (t + hour, pct, moved),
                                              (t + 2 * hour, pct, week), (t + 3 * hour, pct, moved)])
                let polls = try await runs(.codex, a)
                let report = LimitWeeks.WindowSource(start: time(shift), scheduledEnd: time(moved),
                                                     end: nil, width: 604_800)
                let saved = try await store.readPlanCheckRecord(tool: .codex, account: a, since: base).windows
                for windows in [[], saved, [report], saved + [report]] {
                    let result = PlanCheck.evaluate(.init(tool: .codex, account: a, runs: polls, table: table,
                                                          asOf: date(week + day), windows: windows))
                    let rows = result.weeklyHistory.completed
                    // Without a recorded end the later start can put part of the original use
                    // outside this week. That portion is unknown on the lower bound.
                    let lower = windows.contains(where: \.recorded) || shift < 0 ? pct : 0
                    XCTAssertEqual(rows.compactMap(\.atLeast).reduce(0, +), lower)
                    let pair = PlanCheck.evaluate(.init(tool: .codex, account: a, runs: Array(polls.prefix(2)),
                                                        table: table, asOf: date(week + day), windows: windows))
                    XCTAssertEqual(pair.weeklyHistory.completed.flatMap(\.datedHits).count, pct == 100 ? 1 : 0)
                    XCTAssertEqual(pair.weeklyHistory.completed.compactMap(\.atLeast).reduce(0, +), lower)
                    if case .weeklyKeepsRunningOut = pair.conclusion { XCTFail("Only the deadline moved") }
                    XCTAssertEqual(rows.flatMap(\.datedHits).count, pct == 100 ? 1 : 0)
                    XCTAssertEqual(result.evidence.weeks.limit(codexWeekly)?.runOuts.count, pct == 100 ? 1 : 0)
                    XCTAssertTrue(result.evidence.weeks.limit(codexWeekly)?.weeks.allSatisfy { $0.highSum <= pct } == true)
                    if case .weeklyKeepsRunningOut = result.conclusion { XCTFail("Only the deadline moved") }
                }
            }
        }
    }

    func testOverlappingStartsNeedEvidenceOfAReplacement() async throws {
        let t = 5 * day, n = t + hour
        for (offset, used, withdrawn, split) in [(-30.0, 46.0, false, true), (-300, 46, false, false),
                                                (-300, 35, false, true), (-300, 46, true, true)] {
            let a = key("overlap-\(offset)-\(used)-\(withdrawn)")
            var seq: [R] = [(t, 46, week)]
            if withdrawn { seq.append((t + 2 * m, 0, nil)) }
            seq.append((n, used, t + offset + week))
            try await codexWeeklyOnly(a, seq)
            let recorded = try await weeks(.codex, a, asOf: week + day, recorded: true)
            XCTAssertEqual(try week(recorded, codexWeekly, at: n).lowSum, split ? used : 0)
            if split { XCTAssertEqual(try week(recorded, codexWeekly, at: t).highSum, 46) }
            if offset == -30 {
                // With no observed end the old figure is inside the new week by time.
                let raw = try await weeks(.codex, a, asOf: week + day)
                let w = try week(raw, codexWeekly, at: n)
                XCTAssertTrue(w.week.holds(time(t)))
                XCTAssertEqual([w.lowSum, w.highSum], [0, 46])
            }
        }
    }

    // MARK: A withdrawal with nothing after it yet (review c26, 2)

    /// 93, then a withdrawn zero, and nothing since: the window is still open, nothing ended, no
    /// pressure and no question. The same window back changes nothing; a replacement ends the old
    /// window at its first withdrawn zero, with the 93 % and its key.
    func testATrailingWithdrawalStaysProvisional() async throws {
        let t = 5 * day, R = 7 * day, R2 = t + hour + 7 * day
        let head: [R] = [(hour, 10, R), (t, 93, R), (t + 2 * m, 0, nil)]
        try await codexWeeklyOnly(key("trailing"), head)
        try await codexWeeklyOnly(key("back"), head + [(t + 4 * m, 93, R)])
        try await codexWeeklyOnly(key("replaced"), head + [(t + 3 * m, 0, nil), (t + hour, 5, R2)])
        for recorded in [false, true] {
            for (name, asOf) in [("trailing", t + 3 * m), ("back", t + 5 * m)] {
                let w = try await weeks(.codex, key(name), asOf: asOf, recorded: recorded)
                let label = "\(name) recorded \(recorded)"
                XCTAssertEqual(keys(w), [], label)
                let open = try week(w, codexWeekly, at: t)
                XCTAssertTrue(open.week.isOpen, label)
                XCTAssertEqual(open.mark, .tight, "93 % with two days to go, never a rescue: \(label)")
                XCTAssertEqual(open.lowSum, 93, label)
            }
            let w = try await weeks(.codex, key("replaced"), asOf: t + 2 * hour, recorded: recorded)
            let end = try XCTUnwrap(w.earlyResets.first { $0.windowEnd != nil }, "recorded \(recorded)")
            XCTAssertEqual(w.earlyResets.count, 1, "\(keys(w))")
            XCTAssertEqual(end.before, time(t), "keyed on the last usable reading")
            XCTAssertEqual(end.windowEnd?.percent, 93)
            XCTAssertEqual(end.windowEnd?.pressure, true)
            if !recorded { XCTAssertEqual(try week(w, codexWeekly, at: t).week.end, time(t + 2 * m)) }
        }
        for (name, asOf) in [("trailing", t + 3 * m), ("back", t + 5 * m)] {
            let result = try await read(key(name), asOf)
            XCTAssertEqual(result.resets.count, 0, name)
        }
    }

    /// The earliest withdrawn zero after the window's last sighting, by time, where the readings
    /// are not in time order.
    func testTheEndIsTheEarliestWithdrawnZeroByTime() {
        let t = time(5 * day), R = time(7 * day), R2 = t + 3_600 + 7 * 86_400
        let p = { (at: Int, used: Double, reset: Int?, run: Int) in
            LimitWeeks.Point(at: at, percent: used, reset: reset, spent: false, run: run)
        }
        let points = [p(t - 86_400, 10, R, 0), p(t, 93, R, 1), p(t + 600, 0, nil, 3), p(t + 120, 0, nil, 2),
                      p(t + 3_600, 5, R2, 4)]
        let weeks = LimitWeeks.codexWindows(sources: [], weekly: LimitWeeks.Series(id: codexWeekly, points: points),
                                            runs: [], now: t + 7_200)
        XCTAssertEqual(weeks.last?.end, t + 120, "\(weeks)")
    }

    /// A not-started reading (no window running, not withdrawn: the last dated window before it
    /// had passed) ends the window seen before it at once, the earliest by time.
    func testANotStartedReadingEndsItsWindowByTime() {
        let t = time(5 * day)
        let p = { (at: Int, used: Double, reset: Int?, run: Int) in
            LimitWeeks.Point(at: at, percent: used, reset: reset, spent: false, run: run)
        }
        // Window A due in three days; window B, read after it, due two hours on; then 0 % with
        // no reset at +5 h and at +3 h, after B's deadline.
        let points = [p(t, 10, t + 3 * 86_400, 0), p(t + 3_600, 10, t + 7_200, 1),
                      p(t + 5 * 3_600, 0, nil, 3), p(t + 3 * 3_600, 0, nil, 2)]
        let series = LimitWeeks.Series(id: codexWeekly, points: points)
        XCTAssertEqual(LimitWeeks.withdrawn(points, limit: codexWeekly), [])
        let weeks = LimitWeeks.codexWindows(sources: [], weekly: series, runs: [], now: t + 6 * 3_600)
        XCTAssertEqual(weeks.first?.scheduledEnd, t + 3 * 86_400, "\(weeks)")
        XCTAssertEqual(weeks.first?.end, t + 3 * 3_600, "\(weeks)")
    }

    // MARK: Regression cases (review c26, known gaps)

    /// The zeros found in time order whatever order they come in; the tolerance's edge; the last
    /// dated reading decides, not an earlier deadline.
    func testWhichZerosAreWithdrawn() {
        let R = time(7 * day)
        let p = { (at: Int, used: Double, reset: Int?) in
            LimitWeeks.Point(at: at, percent: used, reset: reset, spent: false, run: at)
        }
        let shuffled = [p(R - 300, 0, nil), p(R - 900, 46, R), p(R - 100, 46, R), p(R - 600, 0, nil), p(R - 2_000, 0, nil)]
        XCTAssertEqual(LimitWeeks.withdrawn(shuffled, limit: codexWeekly), [0, 3], "the first zero precedes any dated reading")
        XCTAssertEqual(LimitWeeks.withdrawn([p(R - 900, 46, R), p(R + 60, 0, nil)], limit: codexWeekly), [1])
        XCTAssertEqual(LimitWeeks.withdrawn([p(R - 900, 46, R), p(R + 61, 0, nil)], limit: codexWeekly), [])
        let short = R - 3_600, long = R + 86_400
        XCTAssertEqual(LimitWeeks.withdrawn([p(short - 900, 46, long), p(short - 600, 20, short), p(R, 0, nil)],
                                            limit: codexWeekly), [], "the last dated deadline has passed")
        XCTAssertEqual(LimitWeeks.withdrawn([p(short - 900, 20, short), p(short - 600, 46, long), p(R, 0, nil)],
                                            limit: codexWeekly), [2], "the last dated deadline is still open")
        XCTAssertEqual(LimitWeeks.withdrawn([p(R - 900, 46, R), p(R - 600, 0, nil)], limit: PlanCheckLimit.accountFiveHour), [],
                       "a weekly limit only")
    }

    /// Equal dated weekly readings around a six-hour gap of the 5-hour limit, a withdrawn zero
    /// between them: the gap is proven idle, as without the zero.
    func testASixHourGapAroundAWithdrawalIsProvenIdle() async throws {
        let t = 2 * day, R = 6 * day
        for (name, zero) in [("gap", true), ("control", false)] {
            try await write(codex(five: L(5, t + 5 * hour), weekly: L(46, R), account: key(name), at: t), at: t)
            if zero { try await write(codex(weekly: L(0), account: key(name), at: t + 3 * hour), at: t + 3 * hour) }
            try await write(codex(five: L(5, t + 11 * hour), weekly: L(46, R), account: key(name), at: t + 6 * hour),
                            at: t + 6 * hour)
        }
        let five = PlanCheckLimit.accountFiveHour
        let gap = try await weeks(.codex, key("gap"), asOf: t + 7 * hour)
        let control = try await weeks(.codex, key("control"), asOf: t + 7 * hour)
        let w = try week(gap, five, at: t)
        XCTAssertFalse(w.gaps.contains { $0.kind == .unprovenIdle && $0.at == time(t + 6 * hour) }, "\(w.gaps)")
        XCTAssertEqual(w.gaps, try week(control, five, at: t).gaps)
    }

    /// The oldest window held by a withdrawn zero alone is kept: the zero is a reading in it.
    func testTheOldestWindowHeldByAWithdrawnZeroIsKept() async throws {
        let a0 = 2 * day, sA = a0 + 7 * day, a1 = 4 * day, sB = a1 + 7 * day
        try await codexWeeklyOnly(key("oldest"), [(a0 - hour, 46, sA), (a0 + hour, 0, nil), (a1 + hour, 10, sB)])
        let r = try await runs(.codex, key("oldest"))
        let record = PlanOnRecord.read(runs: r, tool: .codex, table: table, asOf: date(5 * day))
        let windows = [LimitWeeks.WindowSource(start: time(a0), scheduledEnd: time(sA), end: time(a1), width: 604_800, recorded: true),
                       LimitWeeks.WindowSource(start: time(a1), scheduledEnd: time(sB), end: nil, width: 604_800, recorded: true)]
        let w = LimitWeeks.read(runs: r, record: record, table: table, tool: .codex, asOf: date(5 * day), windows: windows)
        XCTAssertEqual(w.accountWeeks.map(\.start), [time(a1), time(a0)])
        XCTAssertNil(w.noWeeklyBefore)
    }

    /// The older line and new points out of time order around a zero: the joined line gives way
    /// to the series of them all, which reads the zero as withdrawn.
    func testTheJoinedLineOutOfOrderFallsBackToTheWholeSeries() {
        let R = time(7 * day), t = time(2 * day)
        let older = [LimitWeeks.Point(at: t, percent: 10, reset: R, spent: false, run: -1),
                     LimitWeeks.Point(at: t + 3_600, percent: 46, reset: R, spent: false, run: -2)]
        let new = [LimitWeeks.Point(at: t + 7_200, percent: 0, reset: nil, spent: false, run: 0),
                   LimitWeeks.Point(at: t + 7_000, percent: 46, reset: R, spent: false, run: 1),
                   LimitWeeks.Point(at: t + 9_000, percent: 50, reset: R, spent: false, run: 2)]
        let line = LimitWeeks.Series(id: codexWeekly, points: older).low
        XCTAssertNil(line.appending(new))
        let week = LimitWeeks.Week(start: R - 604_800, end: R, isOpen: false)
        XCTAssertEqual(LimitWeeks.Series(id: codexWeekly, points: older + new).low.lowSum(week, early: []), 50)
    }

    // MARK: A return whose deadline moved within the window's own span (review c26-2, 1)

    /// The window comes back after a withdrawal with its deadline 50 s from the window's latest,
    /// 100 s from the last one read: one window, as the window boundaries (`codexWindows`) and the
    /// store read it, not a new one. 10 → 46 → [0] → 46 → 50 is 50, with no reset; 10 → 100 → [0]
    /// → 100 → 100 is one run-out and one dated hit. Each beside the same polls without the zero,
    /// with and without the recorded windows.
    func testAReturnWithAShiftedDeadlineStaysTheWindow() async throws {
        let D = 7 * day, t = 5 * day
        for (name, old, new) in [("shifted", 46.0, [46.0, 50]), ("shifted-full", 100, [100, 100])] {
            let seq: [R] = [(day, 10, D + 50), (t, old, D), (t + 2 * m, 0, nil),
                            (t + hour, new[0], D + 100), (t + hour + 10 * m, new[1], D + 100)]
            try await codexWeeklyOnly(key(name), seq)
            try await codexWeeklyOnly(key("\(name)-control"), withoutZeros(seq))
            for recorded in [false, true] {
                let w = try await weeks(.codex, key(name), asOf: 6 * day, recorded: recorded)
                let control = try await weeks(.codex, key("\(name)-control"), asOf: 6 * day, recorded: recorded)
                let label = "\(name) recorded \(recorded)"
                let one = try week(w, codexWeekly, at: t)
                XCTAssertEqual(one.week, try week(w, codexWeekly, at: day).week, label)
                XCTAssertEqual(one.week, try week(w, codexWeekly, at: t + hour).week, label)
                XCTAssertEqual([one.lowSum, one.highSum], [new[1], new[1]], label)
                XCTAssertEqual(one, try week(control, codexWeekly, at: t), label)
                XCTAssertEqual(keys(w), [], label)
                XCTAssertEqual(keys(w), keys(control), label)
                XCTAssertEqual(w.limit(codexWeekly)?.runOuts.count, control.limit(codexWeekly)?.runOuts.count, label)
                if name == "shifted-full" {
                    XCTAssertEqual(w.limit(codexWeekly)?.runOuts.count, 1, label)
                    XCTAssertEqual(one.hits, 1, label)
                }
            }
            if name == "shifted-full" {
                let result = try await read(key(name), 6 * day)
                let controlResult = try await read(key("\(name)-control"), 6 * day)
                XCTAssertEqual(try row(result, at: t).datedHits.count, 1)
                XCTAssertEqual(try row(controlResult, at: t).datedHits.count, 1)
            }
        }
    }

    /// The same, older readings and new ones joined across the withdrawal: 10 (due D + 50), 46
    /// (due D) older; [0], 46, 50 (due D + 100) new. One window, 50, with no reset.
    func testOlderAndNewReadingsJoinedAcrossAShiftedReturn() async throws {
        try await olderPlan()
        let D = 7 * day
        try await older(day, 10, D + 50)
        try await older(2 * day, 46, D)
        for (t, used, reset) in [(3 * day, 0.0, nil), (3 * day + 4 * m, 46, D + 100), (4 * day, 50, D + 100)] as [R] {
            try await write(codex(five: L(5, t + 5 * hour), weekly: L(used, reset), at: t), at: t)
        }
        try await sql("UPDATE known_accounts SET plan_type = 'plus' WHERE account_key = ?", [codexKey.rawValue])
        let result = try await read(codexKey, 5 * day)
        XCTAssertEqual(try row(result, at: 2 * day).atLeast, 50)
        XCTAssertEqual(result.resets.map(\.reset.limit), [])
    }

    /// Which return opens a window: the window's deadlines so far against the return's, by the
    /// rule of the window boundaries: within 60 s of one of them, the whole span within 120 s. A
    /// 61 s change with no deadline between is still another window; a return 120 s from the
    /// window's earliest deadline joins it, 121 s does not. The order of the readings, the series'
    /// steps and the joined line all take the same decision.
    func testWhichReturnOpensAWindow() {
        let D = time(7 * day), t = time(5 * day)
        let p = { (at: Int, used: Double, reset: Int?, run: Int) in
            LimitWeeks.Point(at: at, percent: used, reset: reset, spent: false, run: run)
        }
        /// The window read at `deadlines`, a withdrawn zero, then 46 % due `back`.
        func history(_ deadlines: [Int], back: Int) -> [LimitWeeks.Point] {
            var out = deadlines.enumerated().map { k, d in p(t + k * 600, 40, d, k) }
            out.append(p(t + 3_600, 0, nil, out.count))
            out.append(p(t + 7_200, 46, back, out.count))
            return out
        }
        let cases: [(name: String, deadlines: [Int], back: Int, opens: Bool)] = [
            ("the review's: 50 s from the latest, 100 s from the last", [D + 50, D], D + 100, false),
            ("61 s, no deadline between", [D], D + 61, true),
            ("60 s", [D], D + 60, false),
            ("61 s below", [D], D - 61, true),
            ("the span's edge, 120 s in", [D, D + 60, D + 70], D + 120, false),
            ("the span's edge, 121 s out", [D, D + 60, D + 70], D + 121, true),
            ("from the earliest", [D + 60, D], D + 120, false)]
        for c in cases {
            let points = history(c.deadlines, back: c.back)
            let returned = points.count - 1
            XCTAssertEqual(LimitWeeks.withdrawals(points, limit: codexWeekly).opens, c.opens ? [returned] : [], c.name)
            XCTAssertEqual(LimitWeeks.withdrawals(points.reversed(), limit: codexWeekly).opens, c.opens ? [0] : [],
                           "\(c.name), reversed")
            let series = LimitWeeks.Series(id: codexWeekly, points: points)
            XCTAssertEqual(series.kinds.last, c.opens ? .reset : .rise, c.name)
            let older = points.dropLast(2).map { q in
                LimitWeeks.Point(at: q.at, percent: q.percent, reset: q.reset, spent: false, run: -1 - q.run)
            }
            let joined = LimitWeeks.Series(id: codexWeekly, points: older).low.appending(Array(points.suffix(2)))
            XCTAssertEqual(joined?.kinds.last, c.opens ? .reset : .rise, "\(c.name), joined")
        }
    }
}
