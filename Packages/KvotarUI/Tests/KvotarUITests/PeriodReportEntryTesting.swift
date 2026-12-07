import Foundation
import KvotarCore
@testable import KvotarUI

extension PeriodReportEntry {
    /// A held report read for the reading `snapshot` at `now`, with the key the coordinator
    /// binds to it. `span` defaults to the report's own interval, else the state's no-span
    /// reason, else unknown bounds.
    static func held(_ state: LocalPeriodReportState, _ period: LocalReportPeriod,
                     for snapshot: QuotaSnapshot?, now: Date,
                     span: DateInterval? = nil) -> PeriodReportEntry {
        let read: LocalPeriodSpan
        if let span {
            read = .interval(span)
        } else if let report = state.report {
            read = .interval(DateInterval(start: report.dayStart,
                                          end: max(report.dayStart, report.readUntil)))
        } else if case .noSpan(let reason) = state {
            read = reason
        } else {
            read = .unknownBounds
        }
        return PeriodReportEntry(state: state,
                                 key: period.spanKey(snapshot: snapshot, now: now,
                                                     calendar: .current),
                                 span: read)
    }
}


extension AppViewModel {
    /// What the coordinator hands over at the end of a read: the span resolved for the reading
    /// the report was read for, then the report.
    @MainActor
    func deliverPeriodReport(tool: Tool, period: LocalReportPeriod, _ entry: PeriodReportEntry,
                             now: Date) {
        applyPeriodSpan(tool: tool, period: period,
                        ResolvedPeriodSpan(span: entry.span, key: entry.key), now: now)
        applyPeriodReport(tool: tool, period: period, entry, now: now)
    }
}
