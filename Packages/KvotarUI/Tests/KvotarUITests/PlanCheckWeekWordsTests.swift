import XCTest
import KvotarCore
@testable import KvotarUI

/// Ruling 17: what the window drawn from a real-shaped record said twice, or left unexplained.
/// Each fact of a week once; the ownership of older readings once for the window; a 100% bar that
/// doesn't count says why.
final class PlanCheckWeekWordsTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    typealias F = PlanCheckFixtures
    private let fable = PlanCheckLimit(slot: "secondary", model: "Fable", seconds: 604_800)

    /// `claude-max-model` with its older Fable readings replaced: `minutes` after day 47, each at
    /// 100%, the plan word `words` gives.
    private func maxModel(fableAt minutes: [Double], words: [EarlyLook.Older.Word]) throws -> PlanCheckPanel {
        let base = F.base.timeIntervalSince1970
        let readings = minutes.map { m in
            EarlyLook.Older.Reading(at: Int(base + 47 * F.day + m * 60), percent: 100,
                                    reset: Int(base + 52 * F.day), source: .kvotar, limit: fable)
        } + [F.old(47, 70, reset: 52)]
        let older = EarlyLook.Older(readings: readings, words: words, planNow: "max")
        return try XCTUnwrap(F.fixture("claude-max-model", table: PlanCheckTestTable.load(), older: older)).panel
    }

    private func bar(_ panel: PlanCheckPanel, _ row: String, _ label: String) throws -> PlanCheckPanel.Bar {
        let r = try XCTUnwrap(panel.limits.first { $0.name == row }, "\(panel.limits.map(\.name))")
        return try XCTUnwrap((r.bars + [r.open].compactMap { $0 }).first { $0.label == label },
                             "\((r.bars).map(\.label))")
    }

    /// a. Two older readings at 100% in one week: one highest-reading line, not a second line
    /// about an earlier reading.
    func testAWeekSaysItsHighestReadingOnce() throws {
        let p = try maxModel(fableAt: [0, 11], words: [F.word(30, "max")])
        let lines = try XCTUnwrap(try bar(p, "Fable weekly", "Mar 8").detail?.lines)
        XCTAssertEqual(lines.filter { $0.hasPrefix("Highest reading:") }.count, 1, "\(lines)")
        XCTAssertFalse(lines.contains { $0.hasPrefix("An earlier reading reached") }, "\(lines)")
    }

    /// a. Use across resets is said once, in plain words.
    func testUseAcrossResetsIsOneSentence() throws {
        let p = try XCTUnwrap(F.fixture("ran-out-once", table: PlanCheckTestTable.load())).panel
        let lines = try XCTUnwrap(try bar(p, "Weekly", "Mar 15").detail?.lines)
        XCTAssertTrue(lines.contains("Without the reset, this week would have needed at least 110% of the allowance."))
        XCTAssertFalse(lines.contains { $0.contains("across resets") }, "\(lines)")
    }

    /// b. How older readings were matched to the account is said once, under Limits and weeks.
    func testOwnershipIsSaidOnceForTheWindow() throws {
        let table = try PlanCheckTestTable.load()
        let why = try XCTUnwrap(F.fixture("early-look-why", table: table)).panel
        XCTAssertEqual(why.limitsNote, "* Some were recorded before Kvotar told accounts apart.")
        XCTAssertEqual(why.limits.compactMap(\.key), ["Lighter bars are earlier readings."])
        let claude = try XCTUnwrap(F.fixture("early-look-claude", table: table)).panel
        XCTAssertEqual(claude.limitsNote, "* Some were matched to this account by organization only.")
        XCTAssertFalse(claude.limits.contains { ($0.key ?? "").contains("organization") })
        XCTAssertNil(try XCTUnwrap(F.fixture("max", table: table)).panel.limitsNote)
    }

    /// c. A 100% bar that doesn't count as a run-out says why, in its detail and its label.
    func testAnUncountedFullBarSaysWhy() throws {
        let table = try PlanCheckTestTable.load()
        let claude = try XCTUnwrap(F.fixture("early-look-claude", table: table)).panel
        let week = try bar(claude, "Weekly", "Mar 1")
        XCTAssertEqual(week.spoken, "Week to Mar 1: 100%, earlier reading, matched by organization only, not counted: its week isn’t known.")
        XCTAssertTrue(week.detail?.lines.contains("Not counted: its week isn’t known.") == true, "\(week.detail?.lines ?? [])")
        XCTAssertFalse(week.detail?.lines.contains("Its week isn’t known, so it isn’t counted.") == true)

        // Final review 8: the row never denies the readings its bars show.
        let row = try XCTUnwrap(claude.limits.first { $0.name == "Weekly" })
        XCTAssertFalse(row.filled.contains("no reading at 100%"), row.filled)
        XCTAssertEqual(row.filled, "Read 100% in 2 of the 3 weeks with readings, but no run-out could be counted; 5 of the 8 had none.")

        // No plan word for the older reading: the plan is unclear.
        let unclear = try bar(try maxModel(fableAt: [0], words: []), "Fable weekly", "Mar 8")
        XCTAssertFalse(unclear.ranOut)
        XCTAssertTrue(unclear.spoken.hasSuffix("not counted: the plan for this reading is unclear."), unclear.spoken)
        XCTAssertTrue(unclear.detail?.lines.contains("Not counted: the plan for this reading is unclear.") == true,
                      "\(unclear.detail?.lines ?? [])")

        // A monthly limit full in a week: its run-out is counted by month.
        let monthly = try bar(try XCTUnwrap(F.fixture("monthly-company", table: table)).panel, "Monthly", "Feb 3")
        XCTAssertTrue(monthly.spoken.hasSuffix("not counted: a monthly limit’s run-outs are counted by month."), monthly.spoken)

        // Every full bar of every fixture either ran out or says why.
        for f in F.all(table: table) {
            for row in f.panel.limits {
                // A `≥` figure is use across a reset, not a reading at 100%: the key explains it.
                for b in row.bars + [row.open].compactMap({ $0 })
                where (b.percent ?? 0) >= 100 && !b.ranOut && !b.short.hasPrefix("≥") {
                    XCTAssertTrue(b.spoken.contains("not counted: "), "\(f.name) \(row.name) \(b.label): \(b.spoken)")
                }
            }
        }
    }
}
