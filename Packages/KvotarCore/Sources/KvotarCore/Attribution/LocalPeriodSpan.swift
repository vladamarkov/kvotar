import Foundation

/// What a period of the Usage breakdown section reads, once the reading on screen and the record
/// of weekly windows have been consulted (docs/spec/usage-breakdown.md, "The section", "By
/// project" and "Weeks and their two ends"). Either a span to query, or the reason there is none,
/// so the section can say which: a window that has not started recorded nothing, and bounds that
/// cannot be known are unavailable figures, never "nothing recorded".
public enum LocalPeriodSpan: Sendable, Equatable {
    case interval(DateInterval)
    /// `Last week` with no adjoining record of the previous window: the seven days that end where
    /// `This week` starts. Read like any span; the title always shows its dates, because nothing
    /// recorded says the provider's window ran exactly there.
    case assumed(DateInterval)
    /// The period's window has not started: nothing is queried and nothing was recorded.
    case notStarted
    /// The bounds cannot be known: no usable reset or no monthly cycle.
    case unknownBounds
    /// The record lookup the bounds depend on failed; figures are unavailable, and the span is
    /// resolved again on the next read.
    case lookupFailed

    public var interval: DateInterval? {
        switch self {
        case .interval(let span), .assumed(let span): return span
        default: return nil
        }
    }

    /// Whether this is an assumed `Last week` (`assumed`), not a recorded window.
    public var isAssumed: Bool {
        if case .assumed = self { return true }
        return false
    }

    /// Whether two resolutions of one period name the same window: the same start (and, for a
    /// finished week, the same end), or the same reason for having none. The end of an open
    /// period is the read instant, so it is not compared. An assumed week and a recorded one
    /// with the same bounds read the same requests, so they name the same window.
    public func sameWindow(as other: LocalPeriodSpan, period: LocalReportPeriod) -> Bool {
        switch (interval, other.interval) {
        case let (a?, b?):
            return a.start == b.start && (period != .lastWeek || a.end == b.end)
        case (nil, nil):
            return self == other
        default:
            return false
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

/// One period's report as the display holds it: the state and the span it was read for (its
/// population: the start, and the end for `Last week`).
public struct PeriodReportEntry: Sendable, Equatable {
    public let state: LocalPeriodReportState
    public let span: LocalPeriodSpan

    public init(state: LocalPeriodReportState, span: LocalPeriodSpan) {
        self.state = state
        self.span = span
    }

    /// The interval read, when there was one.
    public var interval: DateInterval? { span.interval }
}

/// The spans one reading resolves its periods to (every period but `Today`), resolved by the
/// coordinator for that reading alone: with its own poll time and the store as it is after that
/// poll's write attempt. `reading` is the coordinator's number for the reading; spans of another
/// reading, even one with identical values, are never used for it. `validUntil` is the first
/// instant one of the reading's windows expires (its reset plus the jitter tolerance), after
/// which the effective windows change and the spans must be resolved again.
public struct ReadingSpans: Sendable, Equatable {
    public let reading: Int
    public let spans: [LocalReportPeriod: LocalPeriodSpan]
    public let validUntil: Date?
    /// Which split each week (`thisWeek`, `lastWeek`) has, resolved for this same reading from
    /// the same store read as its week spans (`ProductSplit.resolve`). A week with no entry has
    /// no products until it is resolved again: the project view, with no switch and no line.
    public var products: [LocalReportPeriod: ProductResult]

    public init(reading: Int, spans: [LocalReportPeriod: LocalPeriodSpan], validUntil: Date?,
                products: [LocalReportPeriod: ProductResult] = [:]) {
        self.reading = reading
        self.spans = spans
        self.validUntil = validUntil
        self.products = products
    }

    /// Whether these spans still describe the reading's effective windows at `now`.
    public func isValid(at now: Date) -> Bool { validUntil.map { now <= $0 } ?? true }

    /// The span `period` resolved to, while still valid at `now`.
    public func span(_ period: LocalReportPeriod, at now: Date) -> LocalPeriodSpan? {
        isValid(at: now) ? spans[period] : nil
    }
}

/// The period reports a display holds, and the spans of the reading on screen.
///
/// A held report is drawn only when the span it was read for names the same window as the span
/// the reading on screen resolved to (`drawable`): the same start, and for `Last week` the same
/// end; an open period's end may advance. Until the reading's spans are known (or once they have
/// expired) nothing held is drawn and the step shows loading.
public struct PeriodReports: Sendable, Equatable, ExpressibleByDictionaryLiteral {
    public var entries: [LocalReportPeriod: PeriodReportEntry]
    public var reading: ReadingSpans?

    public init(entries: [LocalReportPeriod: PeriodReportEntry] = [:],
                reading: ReadingSpans? = nil) {
        self.entries = entries
        self.reading = reading
    }

    /// Entries whose spans are taken as the spans of the reading drawn: a display handed reports
    /// read for that same reading.
    public init(dictionaryLiteral elements: (LocalReportPeriod, PeriodReportEntry)...) {
        let entries = Dictionary(elements, uniquingKeysWith: { _, last in last })
        self.init(entries: entries,
                  reading: ReadingSpans(reading: 0, spans: entries.mapValues(\.span),
                                        validUntil: nil))
    }

    public static let empty = PeriodReports(entries: [:], reading: nil)

    /// The span `period` resolves to for the reading on screen, `nil` while unknown.
    public func currentSpan(_ period: LocalReportPeriod, at now: Date) -> LocalPeriodSpan? {
        reading?.span(period, at: now)
    }

    /// The split `period` has for the reading on screen, `nil` while the spans are unknown or
    /// expired, for a period that cannot have one, and for a week not resolved yet.
    public func currentProducts(_ period: LocalReportPeriod, at now: Date) -> ProductSplit? {
        guard let reading, reading.isValid(at: now) else { return nil }
        return reading.products[period]?.split
    }

    /// The entry to draw for `period` at `now`, or `nil`.
    public func drawable(_ period: LocalReportPeriod, at now: Date) -> PeriodReportEntry? {
        guard let current = currentSpan(period, at: now), let entry = entries[period],
              entry.span.sameWindow(as: current, period: period) else { return nil }
        return entry
    }
}

extension LocalReportPeriod {
    /// The five-hour width a primary must report to be read as a five-hour window.
    public static let fiveHourSeconds = 18_000

    /// The periods whose spans a reading resolves: every period but `Today`.
    public static let resolvedPeriods: [LocalReportPeriod] = [.fiveHour, .thisWeek, .lastWeek,
                                                               .thisMonth]

    /// Every period's span for one reading (`ReadingSpans`), resolved at `now`.
    public static func spans(snapshot: QuotaSnapshot?, polledAt: Date?, restored: Bool,
                             store: SQLiteStore?, now: Date,
                             calendar: Calendar) async -> [LocalReportPeriod: LocalPeriodSpan] {
        var spans: [LocalReportPeriod: LocalPeriodSpan] = [:]
        for period in resolvedPeriods {
            spans[period] = await period.span(snapshot: snapshot, polledAt: polledAt,
                                              restored: restored,
                                              account: snapshot?.accountKey, store: store,
                                              now: now, calendar: calendar)
        }
        return spans
    }

    /// One reading's spans and the products of its two weeks, from **one** store read for both
    /// weeks (`SQLiteStore.weeklyProductEvidence`): the week spans and the products rest on the
    /// same record results. With `includeRows: false` no split row is read, and a week whose
    /// products need its rows has no entry (`ProductSplit.resolve`); `evidence` still names
    /// what each week rests on, so a refresh can tell whether products it holds still fit.
    public static func resolveReading(snapshot rawSnapshot: QuotaSnapshot?, polledAt: Date?,
                                      restored: Bool, store: SQLiteStore?, now: Date,
                                      calendar: Calendar, includeRows: Bool = true,
                                      codexBound: Bool = false) async
        -> (spans: [LocalReportPeriod: LocalPeriodSpan],
            products: [LocalReportPeriod: ProductResult],
            evidence: [LocalReportPeriod: ProductEvidence]) {
        let snapshot = rawSnapshot?.degradingExpiredWindows(now: now)
        var spans: [LocalReportPeriod: LocalPeriodSpan] = [:]
        for period in resolvedPeriods where period != .thisWeek && period != .lastWeek {
            spans[period] = await period.span(snapshot: snapshot, polledAt: polledAt,
                                              restored: restored, account: snapshot?.accountKey,
                                              store: store, now: now, calendar: calendar)
        }
        let read = await ProductSplit.readEvidence(snapshot: snapshot, polledAt: polledAt,
                                                   restored: restored, store: store,
                                                   includeRows: includeRows)
        let records: WeekRecords
        switch read {
        case .unidentified: records = .none
        case .noStore:
            let identified = snapshot?.accountKey.map { !$0.isUnidentified } ?? false
            records = identified ? .noStore : .none
        case .failed: records = .failed
        case .read(let evidence):
            records = .read(current: evidence?.current.record, previous: evidence?.previous,
                            previousFailed: evidence?.previousLookupFailed ?? false,
                            splitRejected: evidence?.readingSplitRejected ?? false)
        }
        var products: [LocalReportPeriod: ProductResult] = [:]
        var evidence: [LocalReportPeriod: ProductEvidence] = [:]
        for period in [LocalReportPeriod.thisWeek, .lastWeek] {
            spans[period] = period.weekSpan(snapshot: snapshot, polledAt: polledAt,
                                            records: records, now: now, calendar: calendar)
            products[period] = ProductSplit.resolve(period, snapshot: snapshot,
                                                    polledAt: polledAt, read: read,
                                                    codexBound: codexBound)
            evidence[period] = ProductSplit.evidence(period, snapshot: snapshot, read: read)
        }
        return (spans, products, evidence)
    }

    /// What a week's span rests on: the records one lookup found.
    enum WeekRecords {
        /// No lookup was made: an account that is not identified, or no account.
        case none
        /// An identified account with no store: an adjoining record may exist where it cannot
        /// be read.
        case noStore
        /// The lookup failed.
        case failed
        /// The current record (none when there is none or the reset is ambiguous) and the
        /// adjoining previous one; `previousFailed` when the query for that one failed, which
        /// leaves `This week` standing and makes `Last week` a failed lookup. `splitRejected`
        /// when the same read judged the reading's own split and did not accept it (or could
        /// not judge it): that split's start then never bounds a week.
        case read(current: SQLiteStore.WeeklyWindowRecord?,
                  previous: SQLiteStore.WeeklyWindowRecord?, previousFailed: Bool,
                  splitRejected: Bool)
    }

    /// `This week` or `Last week` from records already read, `snapshot` degraded at `now`. The
    /// rule of `span(snapshot:…)`, which reads its records one lookup at a time.
    func weekSpan(snapshot: QuotaSnapshot?, polledAt: Date?, records: WeekRecords, now: Date,
                  calendar: Calendar) -> LocalPeriodSpan {
        func wrap(_ interval: DateInterval?) -> LocalPeriodSpan {
            interval.map(LocalPeriodSpan.interval) ?? .unknownBounds
        }
        guard let snapshot, snapshot.weeklyWindow != nil else { return .unknownBounds }
        let record: SQLiteStore.WeeklyWindowRecord?
        let previous: SQLiteStore.WeeklyWindowRecord?
        var splitRejected = false
        switch records {
        case .failed: return .lookupFailed
        case .noStore:
            if self == .lastWeek { return .unknownBounds }
            record = nil; previous = nil
        case .none: record = nil; previous = nil
        case .read(let current, let adjoining, let previousFailed, let rejected):
            if self == .lastWeek, previousFailed { return .lookupFailed }
            record = current; previous = adjoining; splitRejected = rejected
        }
        // A split the store refused (one naming another recorded week's start, say) is refused
        // here too: the week starts at its reset less its width, as the product view reads it.
        let start = record?.periodStart ?? (splitRejected
            ? snapshot.weeklyWindow.map {
                $0.resetsAt.addingTimeInterval(
                    -TimeInterval($0.windowSeconds ?? QuotaSnapshot.weeklyWindowSeconds))
            }
            : polledAt.flatMap { snapshot.liveWeeklyStart(polledAt: $0) })
        if self == .thisWeek {
            return wrap(interval(now: now, calendar: calendar, currentWeekStart: start))
        }
        guard let previous else {
            guard let start else { return .unknownBounds }
            return .assumed(DateInterval(
                start: start.addingTimeInterval(-TimeInterval(QuotaSnapshot.weeklyWindowSeconds)),
                end: start))
        }
        return wrap(interval(now: now, calendar: calendar,
                             previousWeek: (previous.periodStart, previous.periodEnd)))
    }

    /// The interval a read of `span` covers at `now`: an open period runs to `now`, a finished
    /// week keeps its end.
    public func readInterval(_ span: LocalPeriodSpan, now: Date) -> DateInterval? {
        guard let interval = span.interval else { return nil }
        if self == .lastWeek { return interval }
        return DateInterval(start: interval.start, end: max(interval.start, now))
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
    /// - `lastWeek`: the record adjoining the current one, from its start to its end. A
    ///   successful lookup that finds no current record or no adjoining one (and an account that
    ///   is not identified, which never has one) assumes the week: the seven days (7 × 86,400 s,
    ///   a window's width) that end where `This week` starts (`assumed`). A failed lookup is
    ///   `lookupFailed`, and an identified account with no store unknown bounds, never assumed. A weekly window with no usable reset gives both weeks
    ///   unknown bounds.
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
                    return .lookupFailed
                }
            } else if self == .lastWeek, store == nil, let account, !account.isUnidentified {
                // An identified account whose store is unavailable: an adjoining record may
                // exist where it cannot be read, so the week is not assumed.
                return .unknownBounds
            } else {
                record = nil
            }
            let start = record?.periodStart ?? polledAt.flatMap {
                snapshot.liveWeeklyStart(polledAt: $0)
            }
            if self == .thisWeek {
                return wrap(interval(now: now, calendar: calendar, currentWeekStart: start))
            }
            // No adjoining record: the seven days before `This week` starts.
            var assumed: LocalPeriodSpan {
                guard let start else { return .unknownBounds }
                return .assumed(DateInterval(
                    start: start.addingTimeInterval(-TimeInterval(QuotaSnapshot.weeklyWindowSeconds)),
                    end: start))
            }
            guard let record, let store, let account else { return assumed }
            do {
                guard let previous = try await store.previousWeeklyWindow(
                    tool: snapshot.tool, account: account, before: record) else { return assumed }
                return wrap(interval(now: now, calendar: calendar,
                                     previousWeek: (previous.periodStart, previous.periodEnd)))
            } catch {
                return .lookupFailed
            }
        }
    }
}

extension QuotaSnapshot {
    /// The first instant after `now` at which one of this reading's windows expires (its reset
    /// plus the jitter tolerance, as `degradingExpiredWindows` reads it), `nil` when none will.
    public func windowsValidUntil(after now: Date) -> Date? {
        let tolerance = Self.resetJitterTolerance
        let ends = [primaryResetsAt, secondaryResetsAt, monthlyLimit?.resetsAt]
            .compactMap { $0?.addingTimeInterval(tolerance) }
            .filter { $0 >= now }
        return ends.min()
    }
}

extension SQLiteStore.WeeklyProductEvidence {
    /// Whether this read judged the reading's own split and did not accept it, or could not
    /// judge it. Such a split shows no products and supplies no week start.
    public var readingSplitRejected: Bool {
        readingSplitFailed || (readingSplit.map { $0 != .fits } ?? false)
    }
}
