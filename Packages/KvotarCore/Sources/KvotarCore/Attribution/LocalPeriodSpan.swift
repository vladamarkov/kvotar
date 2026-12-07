import Foundation

/// What a period of the Usage breakdown section reads, once the reading on screen and the record
/// of weekly windows have been consulted (docs/spec/usage-breakdown.md, "The section", "By
/// project" and "Weeks and their two ends"). Either a span to query, or the reason there is none,
/// so the section can say which: a window that has not started recorded nothing, a missing
/// previous week has no record, and bounds that cannot be known are unavailable figures, never
/// "nothing recorded".
public enum LocalPeriodSpan: Sendable, Equatable {
    case interval(DateInterval)
    /// The period's window has not started: nothing is queried and nothing was recorded.
    case notStarted
    /// `Last week` with no adjoining record of the previous window.
    case noRecord
    /// The bounds cannot be known: no usable reset, no monthly cycle, or a record lookup failed.
    case unknownBounds

    public var interval: DateInterval? {
        if case .interval(let span) = self { return span }
        return nil
    }
}

/// A period's local report as the section holds it: a read with its availability, or a period
/// that has no span to read.
public enum LocalPeriodReportState: Sendable, Equatable {
    case read(DailyLocalReportState)
    case noSpan(LocalPeriodSpan)

    /// The report a display may draw numbers from, current or retained.
    public var report: DailyLocalReport? {
        if case .read(let state) = self { return state.report }
        return nil
    }
}

extension LocalReportPeriod {
    /// The span this period reads for `snapshot`, the reading on screen.
    ///
    /// - `fiveHour`: from the window's start (its reset less its width) to `now`. A five-hour
    ///   window at zero with no reset has not started; any other five-hour window with no reset
    ///   has bounds nobody can know.
    /// - `thisWeek`: from the current record's start, else
    ///   `QuotaSnapshot.liveWeeklyStart(polledAt:)`. A live reading finds its record by its own
    ///   reported weekly reset; a restored reading (`restored`) through the latest poll's link,
    ///   because it carries only the steadied reset. A failed lookup is unknown bounds.
    /// - `lastWeek`: the record adjoining the current one, from its start to its end; no current
    ///   record or no adjoining one is `noRecord`, a failed lookup unknown bounds.
    /// - `thisMonth`: from the monthly limit's cycle start to `now`.
    ///
    /// `account` is the reading's own owner; an account that is not identified has no record.
    public func span(snapshot: QuotaSnapshot?, polledAt: Date?, restored: Bool,
                     account: AccountKey?, store: SQLiteStore?, now: Date,
                     calendar: Calendar) async -> LocalPeriodSpan {
        func wrap(_ interval: DateInterval?) -> LocalPeriodSpan {
            interval.map(LocalPeriodSpan.interval) ?? .unknownBounds
        }
        switch self {
        case .today:
            return wrap(interval(now: now, calendar: calendar))
        case .fiveHour:
            guard let snapshot, snapshot.primaryUsedPct != nil else { return .unknownBounds }
            if let reset = snapshot.primaryResetsAt {
                return wrap(interval(now: now, calendar: calendar,
                                     fiveHourStart: reset.addingTimeInterval(
                                        -snapshot.primaryWindowLength)))
            }
            return snapshot.primaryWindowIsUnanchored ? .notStarted : .unknownBounds
        case .thisMonth:
            return wrap(interval(now: now, calendar: calendar,
                                 monthStart: snapshot?.monthlyLimit?.cycleStart()))
        case .thisWeek, .lastWeek:
            guard let snapshot else { return .unknownBounds }
            guard let weekly = snapshot.weeklyWindow else {
                // A week-wide primary at zero with no reset, and no started secondary beside it:
                // the week has not started.
                let unstartedWeek = snapshot.primaryWindowSeconds == QuotaSnapshot.weeklyWindowSeconds
                    && snapshot.primaryWindowIsUnanchored
                return unstartedWeek ? (self == .thisWeek ? .notStarted : .noRecord)
                                     : .unknownBounds
            }
            let record: SQLiteStore.WeeklyWindowRecord?
            if let store, let account, !account.isUnidentified {
                do {
                    record = restored
                        ? try await store.weeklyWindowOfLatestPoll(tool: snapshot.tool,
                                                                   account: account)
                        : try await store.weeklyWindow(tool: snapshot.tool, account: account,
                                                       resetNear: weekly.resetsAt)
                } catch {
                    return .unknownBounds
                }
            } else {
                record = nil
            }
            if self == .thisWeek {
                let start = record?.start ?? polledAt.flatMap {
                    snapshot.liveWeeklyStart(polledAt: $0)
                }
                return wrap(interval(now: now, calendar: calendar, currentWeekStart: start))
            }
            guard let record, let store, let account else { return .noRecord }
            do {
                guard let previous = try await store.previousWeeklyWindow(
                    tool: snapshot.tool, account: account, before: record) else { return .noRecord }
                return wrap(interval(now: now, calendar: calendar,
                                     previousWeek: (previous.start, previous.end)))
            } catch {
                return .unknownBounds
            }
        }
    }
}
