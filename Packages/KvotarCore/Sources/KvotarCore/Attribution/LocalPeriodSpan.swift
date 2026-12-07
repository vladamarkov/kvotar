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

    /// Whether two resolutions of one period name the same window: the same start (and, for a
    /// finished week, the same end), or the same reason for having none. The end of an open
    /// period is the read instant, so it is not compared.
    public func sameWindow(as other: LocalPeriodSpan, period: LocalReportPeriod) -> Bool {
        switch (self, other) {
        case let (.interval(a), .interval(b)):
            return a.start == b.start && (period != .lastWeek || a.end == b.end)
        default:
            return self == other
        }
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

/// One period's report as the display holds it, bound to the window it was read for: the
/// reading's window anchor at the read (`LocalReportPeriod.windowAnchor`) and the span read. A
/// display draws it only while the reading on screen has the same anchor, so a report of a window
/// that has ended never appears under the next window's title.
public struct PeriodReportEntry: Sendable, Equatable {
    public let state: LocalPeriodReportState
    public let anchor: Date?
    /// The interval read, when there was one: it dates a short week even when the read failed.
    public let span: DateInterval?

    public init(state: LocalPeriodReportState, anchor: Date?, span: DateInterval?) {
        self.state = state
        self.anchor = anchor
        self.span = span
    }
}

extension LocalReportPeriod {
    /// The five-hour width a primary must report to be read as a five-hour window.
    public static let fiveHourSeconds = 18_000

    /// The reset that anchors this period's window on `snapshot` (the day's start for `today`),
    /// after expired windows are degraded. Two readings name the same window when their anchors
    /// are within the reset jitter (`sameAnchor`). `nil` when the reading has no such window.
    public func windowAnchor(snapshot: QuotaSnapshot?, now: Date, calendar: Calendar) -> Date? {
        let snapshot = snapshot?.degradingExpiredWindows(now: now)
        switch self {
        case .today: return LocalDayPolicy.dayStart(now: now, calendar: calendar)
        case .fiveHour: return snapshot?.primaryResetsAt
        case .thisWeek, .lastWeek: return snapshot?.weeklyWindow?.resetsAt
        case .thisMonth: return snapshot?.monthlyLimit?.resetsAt
        }
    }

    /// Whether two anchors name one window: both absent, or within the reset jitter.
    public static func sameAnchor(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return abs(a.timeIntervalSince(b)) <= QuotaSnapshot.resetJitterTolerance
        default: return false
        }
    }

    /// The span this period reads for `snapshot`, the reading on screen. Windows whose reset has
    /// passed are read as the header reads them (`QuotaSnapshot.degradingExpiredWindows`), so a
    /// window that ended is never read past its end.
    ///
    /// - `fiveHour`: from the window's start (its reset less its width) to `now`, only for a
    ///   primary that reports a five-hour width. A five-hour window at zero with no reset has not
    ///   started; any other five-hour window with no reset has bounds nobody can know.
    /// - `thisWeek`: from the current record's start (`periodStart`, exact where the provider's
    ///   value was kept), else
    ///   `QuotaSnapshot.liveWeeklyStart(polledAt:)`. A live reading finds its record by its own
    ///   reported weekly reset; a restored reading (`restored`) through the latest poll's link,
    ///   because it carries only the steadied reset. A failed lookup is unknown bounds.
    /// - `lastWeek`: the record adjoining the current one, from its start to its end; no current
    ///   record or no adjoining one is `noRecord`, a failed lookup unknown bounds. A weekly
    ///   window with no usable reset gives both weeks unknown bounds.
    /// - `thisMonth`: from the monthly limit's cycle start to `now`.
    ///
    /// `account` is the reading's own owner; an account that is not identified has no record.
    public func span(snapshot: QuotaSnapshot?, polledAt: Date?, restored: Bool,
                     account: AccountKey?, store: SQLiteStore?, now: Date,
                     calendar: Calendar) async -> LocalPeriodSpan {
        let snapshot = snapshot?.degradingExpiredWindows(now: now)
        func wrap(_ interval: DateInterval?) -> LocalPeriodSpan {
            interval.map(LocalPeriodSpan.interval) ?? .unknownBounds
        }
        switch self {
        case .today:
            return wrap(interval(now: now, calendar: calendar))
        case .fiveHour:
            guard let snapshot, snapshot.primaryUsedPct != nil,
                  snapshot.primaryWindowSeconds == Self.fiveHourSeconds else { return .unknownBounds }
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
            // No weekly window with a usable reset: nothing establishes either week's bounds,
            // and no lookup has shown that the previous week is missing.
            guard let weekly = snapshot.weeklyWindow else { return .unknownBounds }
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
                let start = record?.periodStart ?? polledAt.flatMap {
                    snapshot.liveWeeklyStart(polledAt: $0)
                }
                return wrap(interval(now: now, calendar: calendar, currentWeekStart: start))
            }
            guard let record, let store, let account else { return .noRecord }
            do {
                guard let previous = try await store.previousWeeklyWindow(
                    tool: snapshot.tool, account: account, before: record) else { return .noRecord }
                return wrap(interval(now: now, calendar: calendar,
                                     previousWeek: (previous.periodStart, previous.periodEnd)))
            } catch {
                return .unknownBounds
            }
        }
    }
}
