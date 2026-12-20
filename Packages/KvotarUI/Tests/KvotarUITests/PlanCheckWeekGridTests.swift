import XCTest
import AppKit
import KvotarCore
@testable import KvotarUI

/// The weeks of every limit share one grid (review c6-1, must fix 1): eight equal columns, the
/// newest week at the right, the open week's column after a rule, reserved whether or not a week
/// is open. Leading gaps take their own columns, never the readings' room, and every value and
/// date fits its column at the window's two widths.
@MainActor
final class PlanCheckWeekGridTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    /// The limits' width at a window width: the window less its side margins.
    private func inner(_ window: CGFloat) -> CGFloat { window - 2 * (window < 540 ? 16 : 24) }

    private func width(_ text: String, size: CGFloat, digits: Bool) -> CGFloat {
        let font = digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular) : NSFont.systemFont(ofSize: size)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    func testEightEqualColumnsAndTheOpenOneAtBothWidths() {
        for window: CGFloat in [640, 460] {
            let w = inner(window)
            let columns = (0..<8).map { PlanCheckWeekGrid.column($0, in: w) }
            for c in columns { XCTAssertEqual(c.width, columns[0].width, accuracy: 0.01, "\(window)") }
            for (a, b) in zip(columns, columns.dropFirst()) {
                XCTAssertEqual(b.x - (a.x + a.width), PlanCheckWeekGrid.spacing, accuracy: 0.01)
            }
            let open = PlanCheckWeekGrid.openColumn(in: w)
            XCTAssertEqual(open.width, 56)
            XCTAssertEqual(open.x + open.width, w, accuracy: 0.01, "the open week ends the row")
            XCTAssertGreaterThan(open.x, columns[7].x + columns[7].width)
            // A caption over the six oldest weeks covers exactly their columns.
            let span = PlanCheckWeekGrid.column(0, span: 6, in: w)
            XCTAssertEqual(span.x, columns[0].x)
            XCTAssertEqual(span.x + span.width, columns[5].x + columns[5].width, accuracy: 0.01)
        }
    }

    /// Codex's few windows sit at the right, newest last, in the same columns as eight weeks:
    /// one or two windows never stretch across the plot.
    func testFewWindowsAreRightAligned() {
        XCTAssertEqual(PlanCheckWeekGrid.firstColumn(bars: 2), 6)
        XCTAssertEqual(PlanCheckWeekGrid.firstColumn(bars: 1), 7)
        XCTAssertEqual(PlanCheckWeekGrid.firstColumn(bars: 8), 0)
        XCTAssertEqual(PlanCheckWeekGrid.firstColumn(bars: 0), 8)
    }

    /// The real weeks of `claude-max-model` (six leading gaps, two weeks at 100 %), the Codex
    /// states with one or two windows, and the rest: every value and every date fits its column,
    /// at 640 and at 460, with at most the 0.85 scale the labels allow.
    func testEveryLabelFitsItsColumn() throws {
        let table = try PlanCheckTestTable.load()
        for picture in ["claude-max-model", "codex-over-allowance", "codex-two-weeks", "early-look-claude",
                        "five-hour-you-pay", "weekly-saved-reset", "older-peak"] {
            let panel = try XCTUnwrap(PlanCheckPreviews.state(picture, table: table)?.viewModel.panel, picture)
            for window: CGFloat in [640, 460] {
                let column = PlanCheckWeekGrid.column(0, in: inner(window)).width
                for row in panel.limits {
                    XCTAssertLessThanOrEqual(row.bars.count, 8, "\(picture) \(row.title)")
                    for bar in row.bars {
                        XCTAssertLessThanOrEqual(width(bar.short, size: 12, digits: true) * 0.85, column,
                                                 "\(picture) \(row.title) at \(window): \(bar.short)")
                        XCTAssertLessThanOrEqual(width(bar.label, size: 11, digits: false) * 0.85, column,
                                                 "\(picture) \(row.title) at \(window): \(bar.label)")
                    }
                    if let open = row.open {
                        XCTAssertLessThanOrEqual(width(open.label, size: 11, digits: false), 56, "\(picture): \(open.label)")
                    }
                }
            }
        }
    }

    /// The `claude-max-model` rows: both 100 % weeks keep their whole value and date at 460 pt.
    func testTheFullWeeksOfClaudeMaxModelReadWhole() throws {
        let panel = try XCTUnwrap(PlanCheckPreviews.state("claude-max-model", table: PlanCheckTestTable.load())?.viewModel.panel)
        let fable = try XCTUnwrap(panel.limits.first { $0.limit.model == "Fable" })
        let full = fable.bars.filter { ($0.percent ?? 0) >= 100 }
        XCTAssertEqual(full.count, 2, "\(fable.bars.map(\.short))")
        XCTAssertEqual(fable.leadingGaps, 6)
        let column = PlanCheckWeekGrid.column(0, in: inner(460)).width
        for bar in full {
            XCTAssertEqual(bar.short, "100%")
            XCTAssertLessThanOrEqual(width(bar.short, size: 12, digits: true), column, "no scaling needed")
            XCTAssertLessThanOrEqual(width(bar.label, size: 11, digits: false), column, bar.label)
        }
    }
}

/// Review c6-1, must fix 7: the row's highest single reading is one of the readings its bars
/// show, says where it is when that is this week or an earlier reading, and never takes a figure
/// counted across a reset. A block's limit comes first.
@MainActor
final class PlanCheckHighestReadingTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private func panel(_ name: String) throws -> PlanCheckPanel {
        try XCTUnwrap(PlanCheckFixtures.fixture(name, table: PlanCheckTestTable.load())?.panel, name)
    }

    /// Every row without a `≥` bar: the highest bar is the figure said.
    func testTheHighestReadingIsTheHighestBar() throws {
        let table = try PlanCheckTestTable.load()
        for picture in PlanCheckPreviews.pictures {
            guard let p = PlanCheckPreviews.state(picture, table: table)?.viewModel.panel else { continue }
            for row in p.limits {
                let bars = row.bars + [row.open].compactMap { $0 }
                guard !bars.contains(where: { $0.short.hasPrefix("≥") }),
                      let top = bars.compactMap(\.percent).max(), let busiest = row.busiest else { continue }
                XCTAssertTrue(busiest.contains("· \(PlanCheckDisplay.floorPercent(top))% ·"), "\(picture) \(row.title): \(busiest)")
            }
        }
    }

    func testAnEarlierReadingIsSaidAsOne() throws {
        let weekly = try XCTUnwrap(panel("early-look-claude").limits.first { $0.limit == .accountWeekly })
        let busiest = try XCTUnwrap(weekly.busiest)
        XCTAssertTrue(busiest.hasPrefix("Highest single reading · 100% · week ending "), busiest)
        XCTAssertTrue(busiest.hasSuffix(" · earlier reading"), busiest)
    }

    func testThisWeeksReadingIsSaidAsThisWeek() throws {
        let p = try panel("blocked-now")
        let weekly = try XCTUnwrap(p.limits.first { $0.limit == .accountWeekly })
        XCTAssertEqual(weekly.busiest, "Highest single reading · 100% · this week")
    }

    /// The limit that holds the block leads the rows, not the 5-hour limit.
    func testTheBlockingLimitComesFirst() throws {
        let f = try XCTUnwrap(PlanCheckFixtures.fixture("blocked-now", table: PlanCheckTestTable.load()))
        let block = try XCTUnwrap(f.result.block)
        let holder = try XCTUnwrap(block.returnsWith ?? block.holding.first)
        XCTAssertEqual(f.panel.limits.first?.limit, holder)
    }

    /// The genuine 90 % peak, not the ≥120 % across a reset.
    func testAPeakIsNotASumAcrossAReset() throws {
        let weekly = try XCTUnwrap(panel("codex-over-allowance").limits.first { $0.limit == .accountWeekly })
        XCTAssertTrue(weekly.bars.contains { $0.short == "≥120%" })
        XCTAssertTrue(weekly.busiest?.contains("· 90% ·") == true, weekly.busiest ?? "nil")
    }
}
