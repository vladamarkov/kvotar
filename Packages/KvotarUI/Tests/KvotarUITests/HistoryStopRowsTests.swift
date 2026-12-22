import XCTest
import KvotarCore
@testable import KvotarUI

/// The row grammar of a recorded stop (`HistoryDisplay.blockRow`), as Plan Check's stop list
/// prints it (`PlanCheckDisplay.stopRows`): a row says only what Kvotar saw, totals add known
/// lengths only, and a stop that continued on usage credits says so. Carried over from the old
/// History modes' Hard blocks tests, which printed the same rows.
final class HistoryStopRowsTests: XCTestCase {

    /// 2026-08-16 00:00 UTC.
    private let utcMidnight = Date(timeIntervalSince1970: 1_786_838_400)
    private let fiveHour = StopReader.Limit(slot: "primary", seconds: 18_000, reset: nil)
    private let weekly = StopReader.Limit(slot: "secondary", seconds: nil, reset: nil)
    private let monthly = StopReader.Limit(slot: "monthly", seconds: nil, reset: nil)

    private func at(daysBack: Double, hour: Int, minute: Int = 0) -> Date {
        utcMidnight.addingTimeInterval(-daysBack * 86_400 + Double(hour) * 3600 + Double(minute) * 60)
    }

    private func closing(at start: Date, length: StopReader.Length = .known(seconds: 3600),
                         underWay: Bool = false, limit: StopReader.Limit? = nil,
                         fromSignal: Bool = false) -> HistoryReport.LimitBlock.Closing {
        HistoryReport.LimitBlock.Closing(startAt: start, alreadyUnderWay: underWay,
                                         limit: limit ?? fiveHour, namedFromSignal: fromSignal,
                                         length: length)
    }

    private func recorded(_ closings: [HistoryReport.LimitBlock.Closing], startedAt: Date? = nil,
                          creditsRose: Bool = false) -> HistoryReport.LimitBlock {
        HistoryReport.LimitBlock(stopStartedAt: startedAt ?? closings.first?.startAt ?? utcMidnight,
                                 closings: closings, limitWhenOpen: fiveHour, creditsRose: creditsRose)
    }

    /// A 5-hour block of 1h 26m, a 5-hour stop on usage credits whose spending rose, a weekly
    /// block already under way and a monthly block, both of unknown length.
    func testEachKindOfStopAsItsRow() {
        let d14 = at(daysBack: 2, hour: 15, minute: 34)
        let d12 = at(daysBack: 4, hour: 11, minute: 2)
        let d10 = at(daysBack: 6, hour: 9, minute: 5)
        let d03 = at(daysBack: 13, hour: 16, minute: 40)
        let rows = [
            recorded([closing(at: d14, length: .known(seconds: 5_160))]),
            recorded([], startedAt: d12, creditsRose: true),
            recorded([closing(at: d10, length: .unknown, underWay: true, limit: weekly)]),
            recorded([closing(at: d03, length: .unknown, limit: monthly)]),
        ].map(HistoryDisplay.blockRow)
        XCTAssertEqual(rows.map(\.label), [
            "\(Fmt.monthDay(d14)) · 5-hour · \(Fmt.clock(d14))",
            "\(Fmt.monthDay(d12)) · 5-hour · \(Fmt.clock(d12))",
            "\(Fmt.monthDay(d10)) · Weekly · already under way at \(Fmt.clock(d10))",
            "\(Fmt.monthDay(d03)) · Monthly · \(Fmt.clock(d03))",
        ])
        XCTAssertEqual(rows.map(\.value), [
            "closed about 1h 26m", "limit spent · continued on usage credits",
            "length unknown", "length unknown",
        ])
    }

    func testStillClosedAndSummedClosings() {
        let first = at(daysBack: 3, hour: 23, minute: 30)
        let open = recorded([
            closing(at: first, length: .known(seconds: 1_200)),
            closing(at: first.addingTimeInterval(5_400), length: .stillClosed),
        ])
        let summed = recorded([
            closing(at: first.addingTimeInterval(-86_400), length: .known(seconds: 1_200)),
            closing(at: first.addingTimeInterval(-80_000), length: .known(seconds: 2_400)),
        ])
        XCTAssertEqual(HistoryDisplay.blockRow(open).value, "still closed")
        XCTAssertEqual(HistoryDisplay.blockRow(summed).value, "closed about 1h")
    }

    /// Access stayed open and no credit spending rose: credits were only available.
    func testAStopOnUsageCreditsWithNoRiseSaysCreditsWereAvailable() {
        let row = HistoryDisplay.blockRow(recorded([], startedAt: at(daysBack: 1, hour: 8)))
        XCTAssertEqual(row.value, "limit spent · usage credits were available")
    }

    /// A block known only from a flag or a goal is named by its fallback limit, and its row
    /// claims nothing more than the time.
    func testABlockKnownOnlyFromASignalIsNamedByItsLimit() {
        let instant = at(daysBack: 2, hour: 14)
        let block = recorded([closing(at: instant, length: .unknown, limit: monthly, fromSignal: true)])
        XCTAssertFalse(block.limitReached)
        XCTAssertEqual(HistoryDisplay.blockRow(block).label,
                       "\(Fmt.monthDay(instant)) · Monthly · \(Fmt.clock(instant))")
        XCTAssertEqual(HistoryDisplay.blockRow(block).value, "length unknown")
    }
}
