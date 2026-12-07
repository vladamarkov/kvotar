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

/// What a period's span is resolved from in the reading, known without the store, compared
/// exactly: the anchoring reset (`LocalReportPeriod.windowAnchor`) and the anchoring window's
/// width, for the weeks the start the reading's split supplies and whether the reading's own
/// checks accept it (it names a product, it is before the reset, its `as_of` is not stale), and
/// the account. A reading whose key differs in any of these may resolve to another population,
/// so nothing resolved or read for the old key is drawn or published for it. The reset jitter
/// tolerance groups windows (`sameAnchor`, retention); it never makes two keys equal.
public struct PeriodSpanKey: Sendable, Equatable {
    public let anchor: Date?
    public let width: Int?
    public let suppliedStart: Date?
    public let suppliedStartUsable: Bool
    public let account: AccountKey?

    public init(anchor: Date?, width: Int? = nil, suppliedStart: Date?,
                suppliedStartUsable: Bool = false, account: AccountKey?) {
        self.anchor = anchor
        self.width = width
        self.suppliedStart = suppliedStart
        self.suppliedStartUsable = suppliedStartUsable
        self.account = account
    }
}

/// The span a period resolved to, and the key of the reading it was resolved for.
public struct ResolvedPeriodSpan: Sendable, Equatable {
    public let span: LocalPeriodSpan
    public let key: PeriodSpanKey

    public init(span: LocalPeriodSpan, key: PeriodSpanKey) {
        self.span = span
        self.key = key
    }
}

/// One period's report as the display holds it: the state, the key of the reading it was read
/// for and the span it read (its population: the start, and the end for `Last week`).
public struct PeriodReportEntry: Sendable, Equatable {
    public let state: LocalPeriodReportState
    public let key: PeriodSpanKey
    public let span: LocalPeriodSpan

    public init(state: LocalPeriodReportState, key: PeriodSpanKey, span: LocalPeriodSpan) {
        self.state = state
        self.key = key
        self.span = span
    }

    /// The interval read, when there was one: it dates a short week even when the read failed.
    public var interval: DateInterval? { span.interval }
}

/// The period reports a display holds, with the span each period last resolved to.
///
/// A report is drawn only when its population matches the span the reading on screen resolves
/// to (`drawable`): the latest resolution must be for the reading's own key, and the report's
/// span must name the same window as it (`LocalPeriodSpan.sameWindow`). Until that span is known,
/// nothing held is drawn and the step shows loading; so a report of an ended window, or of the
/// same reset with another start, never stands in for the current one.
public struct PeriodReports: Sendable, Equatable, ExpressibleByDictionaryLiteral {
    public var entries: [LocalReportPeriod: PeriodReportEntry]
    public var spans: [LocalReportPeriod: ResolvedPeriodSpan]

    public init(entries: [LocalReportPeriod: PeriodReportEntry] = [:],
                spans: [LocalReportPeriod: ResolvedPeriodSpan] = [:]) {
        self.entries = entries
        self.spans = spans
    }

    /// Entries whose spans are taken as resolved for their own keys: a display handed reports
    /// that were read for the reading it draws.
    public init(dictionaryLiteral elements: (LocalReportPeriod, PeriodReportEntry)...) {
        let entries = Dictionary(elements, uniquingKeysWith: { _, last in last })
        self.init(entries: entries,
                  spans: entries.mapValues { ResolvedPeriodSpan(span: $0.span, key: $0.key) })
    }

    public static let empty = PeriodReports(entries: [:], spans: [:])

    /// The entry to draw for `period` under a reading whose key is `key`, or `nil`.
    public func drawable(_ period: LocalReportPeriod, key: PeriodSpanKey) -> PeriodReportEntry? {
        guard let entry = entries[period], let resolved = spans[period],
              resolved.key == key, entry.key == key,
              entry.span.sameWindow(as: resolved.span, period: period) else { return nil }
        return entry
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

    /// The key of `snapshot` for this period (`PeriodSpanKey`), after expired windows are
    /// degraded, as `span` and the header read them.
    public func spanKey(snapshot: QuotaSnapshot?, now: Date, calendar: Calendar) -> PeriodSpanKey {
        let effective = snapshot?.degradingExpiredWindows(now: now)
        let anchor = windowAnchor(snapshot: snapshot, now: now, calendar: calendar)
        switch self {
        case .thisWeek, .lastWeek:
            let weekly = effective?.weeklyWindow
            let split = effective?.weeklySplit
            var usable = false
            if let weekly, let split, !split.namedRows.isEmpty, let start = split.windowStartedAt {
                func seconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }
                usable = seconds(start) < seconds(weekly.resetsAt)
                    && !(split.asOf.map {
                        WeeklySplit.isStale(asOf: seconds($0), windowStart: seconds(start))
                    } ?? false)
            }
            return PeriodSpanKey(anchor: anchor, width: weekly?.windowSeconds,
                                 suppliedStart: split?.windowStartedAt,
                                 suppliedStartUsable: usable, account: effective?.accountKey)
        case .fiveHour:
            return PeriodSpanKey(anchor: anchor, width: effective?.primaryWindowSeconds,
                                 suppliedStart: nil, account: effective?.accountKey)
        case .today, .thisMonth:
            return PeriodSpanKey(anchor: anchor, suppliedStart: nil,
                                 account: effective?.accountKey)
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
