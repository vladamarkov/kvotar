import Foundation

/// One step of the Usage breakdown section's period switch, and the rule that turns it into the
/// span a local report reads (docs/spec/usage-breakdown.md, "The section" and "By project").
///
/// The rule is pure over explicit dates, never over a stored record or the reading itself: the
/// caller supplies the window starts it knows, and a missing one means the period has no span.
public enum LocalReportPeriod: Sendable, Hashable, CaseIterable {
    case fiveHour
    case today
    case thisWeek
    case lastWeek
    case thisMonth

    /// The half-open span `[start, end)` the period reads, or `nil` when nothing is queried.
    ///
    /// - `today`: local midnight to `now` (`LocalDayPolicy.population`).
    /// - `fiveHour`: `fiveHourStart` to `now`; `nil` while the window has not started.
    /// - `thisWeek`: `currentWeekStart` to `now`; `nil` without a weekly window. The start is the
    ///   stored record's when the account has one, otherwise
    ///   `QuotaSnapshot.liveWeeklyStart(polledAt:)`.
    /// - `lastWeek`: `previousWeek`, from its start to its end (observed when cut short,
    ///   scheduled otherwise); `nil` without an adjoining record
    ///   (`SQLiteStore.previousWeeklyWindow`), where the resolver assumes the seven days before
    ///   `This week` instead (`LocalPeriodSpan.assumed`).
    /// - `thisMonth`: `monthStart` to `now`; `nil` without a monthly limit.
    ///
    /// An end before its start (an open period whose start is slightly ahead of `now`, or a
    /// previous week whose observed end precedes the provider's start) gives an empty span,
    /// which counts nothing.
    public func interval(now: Date, calendar: Calendar,
                         fiveHourStart: Date? = nil,
                         currentWeekStart: Date? = nil,
                         previousWeek: (start: Date, end: Date)? = nil,
                         monthStart: Date? = nil) -> DateInterval? {
        func span(_ start: Date?, _ end: Date) -> DateInterval? {
            start.map { DateInterval(start: $0, end: max($0, end)) }
        }
        switch self {
        case .today: return LocalDayPolicy.population(now: now, calendar: calendar)
        case .fiveHour: return span(fiveHourStart, now)
        case .thisWeek: return span(currentWeekStart, now)
        case .lastWeek: return previousWeek.flatMap { span($0.start, $0.end) }
        case .thisMonth: return span(monthStart, now)
        }
    }
}
