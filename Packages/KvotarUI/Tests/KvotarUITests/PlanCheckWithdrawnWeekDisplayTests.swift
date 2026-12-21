import XCTest
import KvotarCore
@testable import KvotarUI

/// A weekly window withdrawn and brought back, as the window draws its week (docs/spec/
/// plan-check-v2.md, "A withdrawn weekly reading"): 10, 46, [0 with no reset], 46, 50 in one week is
/// a 50% bar with nothing said about a reset, the same bar as without the zero.
final class PlanCheckWithdrawnWeekDisplayTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    typealias F = PlanCheckFixtures

    /// A quiet Pro history, and in the week to day 52: 10 until day 47, 46 from day 47, the zero
    /// two minutes later (`withdrawn`) and 46 two minutes after it, then 50 from day 48.
    private func panel(withdrawn: Bool) throws -> PlanCheckPanel {
        let r = F.Recorder(tool: .claude, account: F.claudeKey)
        let d = F.deadline(week: 1), from = d - 5 * F.day
        r.history(plan: "pro", weekly: { t in t > d - F.week && t < d ? (t < from ? 10 : t < from + F.day ? 46 : 50) : 10 })
        if withdrawn {
            r.write(r.claude(five: F.L(5, from + 5 * F.hour), weekly: F.L(0), credential: "pro", at: from + 2 * F.minute),
                    at: from + 2 * F.minute)
        }
        r.write(r.claude(five: F.L(5, from + 5 * F.hour), weekly: F.L(46, d), credential: "pro", at: from + 4 * F.minute),
                at: from + 4 * F.minute)
        let table = try PlanCheckTestTable.load()
        let result = r.evaluate(table: table)
        return PlanCheckDisplay.panel(result, context: .init(email: "ana@example.com", identified: true,
                                                             planBadge: nil, table: table, now: F.base + F.end))
    }

    private func bar(_ p: PlanCheckPanel) throws -> PlanCheckPanel.Bar {
        let at = Int(F.base.timeIntervalSince1970 + F.deadline(week: 1) - 3 * F.day)
        let row = try XCTUnwrap(p.limits.first { $0.name == "Weekly" }, "\(p.limits.map(\.name))")
        return try XCTUnwrap((row.bars + [row.open].compactMap { $0 }).first { $0.period.holds(at) },
                             "\(row.bars.map(\.label))")
    }

    func testAWithdrawnWeekIsDrawnAsTheWindowsOwnUse() throws {
        let shown = try bar(panel(withdrawn: true))
        XCTAssertEqual(shown.short, "50%")
        let lines = try XCTUnwrap(shown.detail?.lines)
        XCTAssertFalse(lines.contains { $0.hasPrefix("Without the reset") }, "\(lines)")
        XCTAssertEqual(shown.detail?.resets, [])
        XCTAssertEqual(shown, try bar(panel(withdrawn: false)))
    }

    // MARK: The Overview's latest readings (review c26, 4)

    /// A weekly-only Codex account read 46 % yesterday, due later this week; today's only reading
    /// is a withdrawn zero. The 46 % is yesterday's: dated, never shown as today's.
    func testYesterdaysReadingBeforeAWithdrawalTodayIsDated() throws {
        let table = try PlanCheckTestTable.load()
        let d = F.day, h = F.hour
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        var t = 40 * d
        while t <= 44 * d {
            r.write(r.codex(weekly: F.L(46, 46 * d), at: t), at: t)
            t += 4 * h
        }
        r.write(r.codex(weekly: F.L(0), at: 45 * d), at: 45 * d)
        let result = r.evaluate(asOf: 45 * d + F.minute, table: table)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + 45 * d + F.minute))
        let weekly = try XCTUnwrap(panel.latest.first { $0.limit == .accountWeekly }, "\(panel.latest.map(\.title))")
        XCTAssertEqual(weekly.value, "46%")
        XCTAssertEqual(weekly.when, "Last read \(Fmt.monthDay(F.base + 44 * d))")
    }

    /// A model read only in older readings, the last of them a withdrawn zero after 46 %, and only
    /// the weekly limit read now: the card shows the 46 %, dated.
    func testAnOlderMeterEndingInAWithdrawalShowsItsLastDatedReading() throws {
        let table = try PlanCheckTestTable.load()
        let d = F.day, h = F.hour
        let at = { (t: TimeInterval) in Int(F.base.timeIntervalSince1970 + t) }
        let m1 = PlanCheckLimit(slot: "secondary", model: "m1", seconds: 604_800)
        var older: [EarlyLook.Older.Reading] = []
        var t = 40 * d
        while t <= 43 * d - 2 * h {
            older.append(.init(at: at(t), percent: 10, reset: at(47 * d), source: .codexLog))
            older.append(.init(at: at(t), percent: 46, reset: at(47 * d), source: .codexLog, limit: m1))
            t += 4 * h
        }
        older.append(.init(at: at(43 * d - h), percent: 0, reset: nil, source: .codexLog, limit: m1))
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        t = 43 * d
        while t <= 45 * d {
            r.write(r.codex(five: F.L(4, t + 5 * h), weekly: F.L(10, 50 * d), at: t), at: t)
            t += 4 * h
        }
        let result = r.evaluate(asOf: 45 * d, table: table,
                                older: .init(readings: older, words: [F.word(30, "plus")], planNow: "plus"))
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + 45 * d))
        let model = try XCTUnwrap(panel.latest.first { $0.limit.model == "m1" }, "\(panel.latest.map(\.title))")
        XCTAssertEqual(model.value, "46%")
        XCTAssertEqual(model.when, "Last read \(Fmt.monthDay(F.base + 43 * d - 4 * h))")
    }
}
