import XCTest
import GRDB
@testable import KvotarCore

/// What the Plan check window reads from step 2's result, beyond the rules themselves
/// (docs/spec/stops-and-plan-check.md, "What the window shows"): whether a poll wrote a run, the
/// monthly meter, the credit cap that holds a block, the reading that made a week tight, and the
/// sensitive settings history.
final class PlanCheckWindowNeedsTests: PlanCheckRuleTestCase {

    /// A reading that names an account starts, then extends, a run; one that names none writes
    /// nothing. The refresher reads again only after a run was written.
    func testAPollWriteSaysWhetherARunWasWritten() async throws {
        held = nil
        let first = try await store.writePoll(
            snapshot: codex(five: L(5, 5 * hour), weekly: L(10, 3 * day), at: 0), now: base)
        XCTAssertTrue(first.runWritten)
        let second = try await store.writePoll(
            snapshot: codex(five: L(6, 5 * hour), weekly: L(10, 3 * day), at: 120),
            now: base + 120)
        XCTAssertTrue(second.runWritten)
        var nobody = codex(five: L(6, 5 * hour), weekly: L(10, 3 * day), at: 240)
        nobody = QuotaSnapshot(
            tool: .codex, primaryUsedPct: nobody.primaryUsedPct,
            primaryResetsAt: nobody.primaryResetsAt,
            primaryWindowSeconds: nobody.primaryWindowSeconds,
            secondaryUsedPct: nil, secondaryResetsAt: nil,
            rateLimitReached: false, accountKey: nil)
        let third = try await store.writePoll(snapshot: nobody, now: base + 240)
        XCTAssertFalse(third.runWritten)
    }

    /// The monthly meter is the latest reading's, as sent: Codex's credits have no currency.
    func testTheMonthlyMeter() async throws {
        let reset = 40 * day
        try await poll(from: 0, to: end, every: 4 * hour) { at in
            let limit = MonthlyLimit(limitAmount: 300, usedAmount: 262,
                                     remainingPercent: 13, resetsAt: self.base + reset)
            return self.codex(five: L(5, at + 5 * self.hour), weekly: L(10, self.weeklyReset(at)),
                              plan: "business", monthly: limit, at: at)
        }
        let found = try await check()
        let meter = try XCTUnwrap(found.evidence.monthlyMeter)
        XCTAssertEqual(meter.used, 262)
        XCTAssertEqual(meter.cap, 300)
        XCTAssertNil(meter.currency)
        XCTAssertEqual(meter.at, time(end))

        // No monthly limit: no meter.
        let plain = AccountKey(rawValue: "codex:synthetic-no-monthly")
        try await history(to: end, account: plain)
        let none = try await check(plain)
        XCTAssertNil(none.evidence.monthlyMeter)
    }

    /// A block with the credit meter at its cap carries the cap as sent.
    func testTheBlocksCreditCap() async throws {
        let capped = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 50,
                                currency: "USD", usedCreditsIsCached: false,
                                managedByOrganization: true, currencyExponent: 2)
        var t: TimeInterval = 0
        while t <= end {
            try await write(claude(five: L(5, t + 5 * hour), weekly: L(10, weeklyReset(t)),
                                   extra: capped, at: t), at: t)
            t += 4 * hour
        }
        var b = end + hour
        while b <= end + hour + 30 * minute {
            try await write(claude(five: L(5, end + 5 * hour), weekly: L(100, 66 * day),
                                   extra: capped, at: b), at: b)
            b += 5 * minute
        }
        let found = try await check(tool: .claude, asOf: end + hour + 30 * minute)
        XCTAssertEqual(found.block?.creditMeterFull, true)
        XCTAssertEqual(found.block?.creditCap,
                       .init(amount: 50, currency: "USD", exponent: 2))

        // No credit meter: no cap is named.
        let plain = AccountKey(rawValue: "codex:synthetic-no-meter")
        b = end + hour
        while b <= end + hour + 30 * minute {
            try await write(codex(five: L(20, end + 5 * hour), weekly: L(100, 66 * day),
                                  account: plain, at: b), at: b)
            b += 5 * minute
        }
        let other = try await check(plain, asOf: end + hour + 30 * minute)
        XCTAssertNotNil(other.block)
        XCTAssertNil(other.block?.creditCap)
    }

    /// A tight week keeps its first proven tight reading: the time and the percent the window
    /// names.
    func testATightWeekKeepsItsReading() async throws {
        let deadline = weeklyReset(end - 3 * week)
        try await history(to: end, weekly: { t in
            t > deadline - 3 * self.day && t < deadline ? 95 : 10
        })
        let found = try await check()
        let weekly = try XCTUnwrap(found.evidence.weeks.limits.first { $0.id.isAccount && $0.id.isWeekly })
        let tight = try XCTUnwrap(weekly.weeks.first { $0.mark == .tight })
        let at = try XCTUnwrap(tight.tightAt)
        XCTAssertEqual(tight.tightPercent, 95)
        XCTAssertGreaterThan(at, time(deadline - 3 * day))
        XCTAssertLessThan(at, time(deadline - day))
        XCTAssertTrue(weekly.weeks.filter { $0.mark != .tight }.allSatisfy { $0.tightAt == nil })
    }

    /// A cleared answer, a changed and a cleared price, an ended answer and a closed line leave
    /// no value in `settings_changes`; an ended answer is kept, a cleared one is gone.
    func testNoValueInTheHistory() async throws {
        let account = codexKey
        var state = PlanCheckState(answer: .init(.often, at: 100))
        try await store.writePlanCheckState(state, tool: .codex, account: account)
        state.enteredPrice = .init(amount: "17", currency: "USD", rows: ["codex-plus"], at: 110)
        try await store.writePlanCheckState(state, tool: .codex, account: account)
        state.enteredPrice?.amount = "18"
        try await store.writePlanCheckState(state, tool: .codex, account: account)
        state.enteredPrice = nil
        try await store.writePlanCheckState(state, tool: .codex, account: account)
        state.lineClosed = .init(stopRunID: 4, at: 120)
        try await store.writePlanCheckState(state, tool: .codex, account: account)
        state.answer?.ended = true
        try await store.writePlanCheckState(state, tool: .codex, account: account)
        var read = try await store.readPlanCheckState(tool: .codex, account: account)
        XCTAssertEqual(read.answer?.ended, true)
        XCTAssertEqual(read.answer?.value, .often)
        state.answer = nil
        try await store.writePlanCheckState(state, tool: .codex, account: account)
        read = try await store.readPlanCheckState(tool: .codex, account: account)
        XCTAssertNil(read.answer)

        let rows = try await store.withPool { pool in
            try pool.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT old_value, new_value FROM settings_changes
                    WHERE key LIKE 'plan_check.%' ORDER BY id
                    """).map { (old: $0["old_value"] as String?, new: $0["new_value"] as String?) }
            }
        }
        XCTAssertEqual(rows.count, 7)
        XCTAssertTrue(rows.allSatisfy { $0.old == nil && $0.new == nil })
    }
}
