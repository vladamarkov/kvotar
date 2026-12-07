import Foundation
import KvotarCore

extension PeriodReportEntry {
    /// A held report bound to the window `snapshot` names for `period` at `now`, as the
    /// coordinator binds one it reads for that reading.
    static func held(_ state: LocalPeriodReportState, _ period: LocalReportPeriod,
                     for snapshot: QuotaSnapshot?, now: Date,
                     span: DateInterval? = nil) -> PeriodReportEntry {
        PeriodReportEntry(state: state,
                          anchor: period.windowAnchor(snapshot: snapshot, now: now,
                                                      calendar: .current),
                          span: span)
    }
}
