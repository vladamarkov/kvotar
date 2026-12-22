import Foundation
import KvotarCore

/// A recorded stop as one row, the grammar Plan Check's stop list prints
/// (`PlanCheckDisplay.stopRows`). Kept from the old History modes, which printed the same rows.
extension HistoryDisplay {

    /// One block as its row: `Dec 14 · 5-hour · 3:34 pm` → what Kvotar saw (ruled
    /// 2026-12-15). A recorded stop says `closed about 1h 26m` when every closing in the slice has
    /// a known length (summed), `still closed` while its last one is, and `length unknown`
    /// otherwise; one that never closed says `limit spent · continued on usage credits` where credit
    /// spending rose, else `limit spent · usage credits were available`. A row
    /// whose closing had begun before Kvotar saw access open reads `already under way at 9:05 am`
    /// in place of the time. An old notification row keeps its REV-73 grammar: `locked out 3h 25m`,
    /// or `—`, the window and the duration dropping out together.
    static func blockRow(_ block: HistoryReport.LimitBlock) -> LabeledRow {
        var parts = [Fmt.monthDay(block.firedAt)]
        if let grain = blockGrain(block) { parts.append(grain) }
        parts.append(blockClock(block))
        return LabeledRow(label: parts.joined(separator: " · "), value: blockValue(block))
    }

    /// The window a row names: `Monthly` for the monthly limit, else the width's grain.
    static func blockGrain(_ block: HistoryReport.LimitBlock) -> String? {
        block.isMonthly ? monthlyGrain : DisplayFormatter.windowGrain(seconds: block.windowSeconds)
    }

    static let monthlyGrain = "Monthly"

    /// `3:34 pm`, or `already under way at 9:05 am` for a closing Kvotar did not see begin.
    static func blockClock(_ block: HistoryReport.LimitBlock) -> String {
        block.alreadyUnderWay
            ? "already under way at \(Fmt.clock(block.firedAt))"
            : Fmt.clock(block.firedAt)
    }

    static func blockValue(_ block: HistoryReport.LimitBlock) -> String {
        guard block.isRecorded else {
            return block.lockoutSeconds.map { "locked out \(Fmt.span(seconds: $0))" } ?? "—"
        }
        if block.continuedOnCredits { return block.creditsRose ? continuedOnCreditsValue : creditsAvailableValue }
        if block.isStillClosed { return stillClosedValue }
        if let seconds = block.closedSeconds { return "closed about \(Fmt.span(seconds: seconds))" }
        return lengthUnknownValue
    }

    static let continuedOnCreditsValue = "limit spent · continued on usage credits"
    /// Access stayed open but no credit spending rose (ruling 29 d).
    static let creditsAvailableValue = "limit spent · usage credits were available"
    /// The consequence card's figure while the latest block is still closed and no length is known.
    static let stillClosedFigure = "Still closed"
    static let stillClosedValue = "still closed"
    static let lengthUnknownValue = "length unknown"
}
