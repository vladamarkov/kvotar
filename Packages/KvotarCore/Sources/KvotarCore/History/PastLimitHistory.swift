import Foundation

/// What Explore quota shows of the limit readings a tool recorded before Kvotar watched the
/// account (docs/spec/stops-and-plan-check.md, "What it feeds"; docs/spec/history.md). Kept apart
/// from `quotaWindows` and `weeklyLimits`, which stay Kvotar's own: nothing here changes an own
/// window, a recap figure, a link or a block.
///
/// - **Past windows** (Codex): the account's own limit, folded by `QuotaWindowOutcomes.compute`
///   one width at a time. A seven-day window goes to the weekly chart, a main window of another
///   width to the strip, anything else is not shown.
/// - **Earlier readings** of an own window: a past reading the fold would have put in that window
///   (same width, within the anchor jitter of one of its recorded resets, the group still at most
///   twice that wide). It extends a weekly curve to the left and can carry an earlier run-out.
/// - **Dots** (the Claude desktop app): its readings name no reset, so they are placed in no
///   window; the highest of each clock hour stands alone on each chart.
///
/// Pure, like the fold: no store, no clock of its own, no copy.
public struct PastLimitHistory: Sendable, Equatable {

    /// One window folded from past readings alone.
    public struct Window: Sendable, Equatable {
        /// The fold's outcome. Its id starts with `past-`, so it is never an own window's. A
        /// window still open when Kvotar began watching is `completedPartial`: what was read
        /// is a floor, never an ending and never the open window's figure.
        public let outcome: QuotaWindowOutcome
        public let source: PastLimitReading.Source
        /// Its reset is later than the account's first own record: Kvotar began watching while
        /// it was open, with no own window to join. It stands at its last reading.
        public let openWhenWatchingBegan: Bool

        public init(outcome: QuotaWindowOutcome, source: PastLimitReading.Source,
                    openWhenWatchingBegan: Bool) {
            self.outcome = outcome
            self.source = source
            self.openWhenWatchingBegan = openWhenWatchingBegan
        }

        /// Seven days wide: drawn on the weekly chart.
        public var isWeekly: Bool { outcome.windowSeconds == QuotaWindowOutcomes.weeklyContractSeconds }
    }

    /// The past readings that joined one of Kvotar's own windows.
    public struct EarlierReadings: Sendable, Equatable {
        /// The own window's `QuotaWindowOutcome.id`.
        public let windowID: String
        public let source: PastLimitReading.Source
        /// Oldest first.
        public let readings: [QuotaWindowOutcome.Reading]

        public init(windowID: String, source: PastLimitReading.Source,
                    readings: [QuotaWindowOutcome.Reading]) {
            self.windowID = windowID
            self.source = source
            self.readings = readings
        }

        /// The first earlier reading at or above 100 %: a run-out before Kvotar was watching,
        /// a fact of its own. The own window's figure, mark and label do not change for it.
        public var hitLimitAt: Date? { readings.first { $0.usedPct >= 100 }?.at }
    }

    /// One reading placed in no window: the highest of its clock hour on its chart.
    public struct Dot: Sendable, Equatable {
        public let at: Date
        /// As read, with no upper cap.
        public let usedPct: Double
        /// The weekly limit's reading, for the weekly chart; else the five-hour one, for the strip.
        public let isWeekly: Bool
        public let source: PastLimitReading.Source

        public init(at: Date, usedPct: Double, isWeekly: Bool, source: PastLimitReading.Source) {
            self.at = at
            self.usedPct = usedPct
            self.isWeekly = isWeekly
            self.source = source
        }
    }

    /// Past windows with no own window to join, oldest reset first.
    public let windows: [Window]
    /// By own window, in the order of the own windows' resets.
    public let earlier: [EarlierReadings]
    /// Oldest first.
    public let dots: [Dot]
    /// Where Claude's limit history starts when Kvotar's own record is all there is and the
    /// period reaches back before it (`claudeHistoryStart`); nil otherwise.
    public let historyStartsAt: Date?

    public init(windows: [Window] = [], earlier: [EarlierReadings] = [], dots: [Dot] = [],
                historyStartsAt: Date? = nil) {
        self.windows = windows
        self.earlier = earlier
        self.dots = dots
        self.historyStartsAt = historyStartsAt
    }

    public static let empty = PastLimitHistory()

    public var isEmpty: Bool {
        windows.isEmpty && earlier.isEmpty && dots.isEmpty && historyStartsAt == nil
    }

    /// The earlier readings of one own window, where it has any.
    public func earlier(for windowID: String) -> EarlierReadings? {
        earlier.first { $0.windowID == windowID }
    }

    // MARK: - Building

    /// An own window and the resets it was folded from.
    public struct OwnWindow: Sendable, Equatable {
        public let outcome: QuotaWindowOutcome
        /// Ascending; the last is `outcome.resetsAt`.
        public let anchors: [Date]

        public init(outcome: QuotaWindowOutcome, anchors: [Date]) {
            self.outcome = outcome
            self.anchors = anchors
        }
    }

    /// Kvotar's own windows with their anchors: the main windows from `mainPoints`, and the
    /// overall weekly windows folded from `secondaryPoints`. A main window a week wide is listed
    /// once.
    public static func ownWindows(mainPoints: [QuotaSeriesPoint],
                                  mainWindows: [QuotaWindowOutcome],
                                  secondaryPoints: [QuotaSeriesPoint],
                                  weeklyLimits: [WeeklyLimitOutcome]) -> [OwnWindow] {
        func pair(_ groups: [[Date]], _ outcomes: [QuotaWindowOutcome]) -> [OwnWindow] {
            groups.compactMap { anchors in
                guard let last = anchors.last,
                      let outcome = outcomes.first(where: { $0.resetsAt == last }) else { return nil }
                return OwnWindow(outcome: outcome, anchors: anchors)
            }
        }
        let main = pair(QuotaWindowOutcomes.anchorGroups(mainPoints), mainWindows)
        let mainIDs = Set(main.map(\.outcome.id))
        let weekly = weeklyLimits.filter { $0.limit == .overall }.map(\.outcome)
            .filter { !mainIDs.contains($0.id) }
        return main + pair(QuotaWindowOutcomes.anchorGroups(secondaryPoints), weekly)
    }

    /// The past side of Explore quota for one account.
    ///
    /// - Parameters:
    ///   - readings: the account's stored past readings, any order.
    ///   - firstOwnRecord: the account's first own record (`PastLimitCutoffs`), unix seconds; a
    ///     reading at or after it is left out, the import's own cut applied again. Nil: none yet.
    ///   - own: Kvotar's own windows (`ownWindows`).
    ///   - start, end: the period shown; `end` is the report clock.
    ///   - calendar: where a clock hour begins, for the dots.
    public static func build(tool: Tool, readings: [PastLimitReading], firstOwnRecord: Int?,
                             own: [OwnWindow], from start: Date, until end: Date,
                             calendar: Calendar,
                             historyStartsAt: Date? = nil) -> PastLimitHistory {
        let shown = readings.filter { reading in
            let at = Date(timeIntervalSince1970: TimeInterval(reading.readAt))
            return reading.tool == tool
                && reading.limitKey == PastLimitReading.accountLimit
                && at >= start && at <= end
                && firstOwnRecord.map { reading.readAt < $0 } ?? true
        }.sorted()

        let dots = hourlyDots(shown.filter { $0.source == .claudeApp }, calendar: calendar)

        let weekly = QuotaWindowOutcomes.weeklyContractSeconds
        let placeable = shown.filter { reading in
            guard reading.source == .codexLog, let reset = reading.resetsAt,
                  let width = reading.windowSeconds, reading.readAt <= reset else { return false }
            return width == weekly || reading.slot == .primary
        }

        // Joining. The past resets of each width are grouped first, by the fold's own rule, so a
        // group is what the fold would make of them; a group then joins an own window of its
        // width when one of its resets is within 60 s of one of the window's recorded resets and
        // the two together stay within 120 s. A group that fits two own windows is left out
        // whole. Groups join in reset order and a window's span grows with each, so together they
        // never pass 120 s. Own windows are never regrouped.
        var joined = Array(repeating: [PastLimitReading](), count: own.count)
        var spans = own.map { ($0.anchors.first, $0.anchors.last) }
        var unjoined: [PastLimitReading] = []
        let jitter = QuotaWindowOutcomes.anchorJitterTolerance
        for (width, readings) in Dictionary(grouping: placeable, by: { $0.windowSeconds ?? 0 }) {
            let byReset = Dictionary(grouping: readings, by: { $0.resetsAt ?? 0 })
            let resets = byReset.keys.map { Date(timeIntervalSince1970: TimeInterval($0)) }
            for group in QuotaWindowOutcomes.grouped(resets) {
                guard let low = group.first, let high = group.last else { continue }
                let fits = own.indices.filter { index in
                    guard own[index].outcome.windowSeconds == width,
                          let ownLow = spans[index].0, let ownHigh = spans[index].1 else {
                        return false
                    }
                    let near = group.contains { reset in
                        own[index].anchors.contains { abs($0.timeIntervalSince(reset)) <= jitter }
                    }
                    return near && max(high, ownHigh).timeIntervalSince(min(low, ownLow)) <= jitter * 2
                }
                let members = group.flatMap { byReset[Int($0.timeIntervalSince1970)] ?? [] }
                switch fits.count {
                case 0: unjoined += members
                case 1:
                    joined[fits[0]] += members
                    spans[fits[0]] = (min(low, spans[fits[0]].0 ?? low),
                                      max(high, spans[fits[0]].1 ?? high))
                default: continue
                }
            }
        }
        joined = joined.map { $0.sorted() }
        let earlier = own.indices.filter { !joined[$0].isEmpty }
            .sorted { own[$0].outcome.resetsAt < own[$1].outcome.resetsAt }
            .map { index in
                EarlierReadings(
                    windowID: own[index].outcome.id, source: .codexLog,
                    readings: joined[index].map {
                        QuotaWindowOutcome.Reading(
                            at: Date(timeIntervalSince1970: TimeInterval($0.readAt)),
                            usedPct: $0.usedPct)
                    })
            }

        // The rest folded by width; the fold never sees two widths at once.
        let watchingBegan = firstOwnRecord.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? end
        var windows: [Window] = []
        for (width, group) in Dictionary(grouping: unjoined, by: { $0.windowSeconds ?? 0 }) {
            let points = group.compactMap { reading in
                reading.resetsAt.map {
                    QuotaSeriesPoint(polledAt: Date(timeIntervalSince1970: TimeInterval(reading.readAt)),
                                     usedPct: reading.usedPct,
                                     resetsAt: Date(timeIntervalSince1970: TimeInterval($0)),
                                     windowSeconds: width)
                }
            }
            for outcome in QuotaWindowOutcomes.compute(tool: tool, points: points, now: end,
                                                       providerContractSeconds: width) {
                let open = outcome.resetsAt > watchingBegan
                windows.append(Window(outcome: pastCopy(outcome, open: open), source: .codexLog,
                                      openWhenWatchingBegan: open))
            }
        }
        windows.sort {
            ($0.outcome.resetsAt, $0.outcome.windowSeconds ?? 0)
                < ($1.outcome.resetsAt, $1.outcome.windowSeconds ?? 0)
        }
        return PastLimitHistory(windows: windows, earlier: earlier, dots: dots,
                                historyStartsAt: historyStartsAt)
    }

    /// The outcome under a `past-` id; a window open when watching began becomes partly seen.
    private static func pastCopy(_ o: QuotaWindowOutcome, open: Bool) -> QuotaWindowOutcome {
        QuotaWindowOutcome(
            id: "past-\(o.id)", tool: o.tool, resetsAt: o.resetsAt, windowSeconds: o.windowSeconds,
            widthEvidence: o.widthEvidence, start: o.start, firstObservedAt: o.firstObservedAt,
            lastObservedAt: o.lastObservedAt, observationCount: o.observationCount,
            highWaterPct: o.highWaterPct, hitLimitAt: o.hitLimitAt,
            completion: open ? .completedPartial : o.completion, ending: o.ending,
            endedAt: o.endedAt, readings: o.readings)
    }

    /// The highest reading of each clock hour, per chart, oldest first. A tie keeps the earlier.
    static func hourlyDots(_ readings: [PastLimitReading], calendar: Calendar) -> [Dot] {
        var best: [String: PastLimitReading] = [:]
        for reading in readings {
            let at = Date(timeIntervalSince1970: TimeInterval(reading.readAt))
            guard let hour = calendar.dateInterval(of: .hour, for: at)?.start else { continue }
            let key = "\(reading.slot.rawValue)-\(Int(hour.timeIntervalSince1970))"
            if let kept = best[key], kept.usedPct >= reading.usedPct { continue }
            best[key] = reading
        }
        return best.values.sorted().map {
            Dot(at: Date(timeIntervalSince1970: TimeInterval($0.readAt)), usedPct: $0.usedPct,
                isWeekly: $0.slot == .secondary, source: $0.source)
        }
    }

    /// Where Claude's limit history starts, for the sentence that says so: the account's first
    /// own record, when its import is done, it has no past rows, its token history starts
    /// before that record and so does the period shown. Nil when any of those is not so, or
    /// could not be read (a nil argument).
    public static func claudeHistoryStart(importDone: Bool?, hasPastRows: Bool?,
                                          tokenHistoryFrom: Date?, firstOwnRecord: Int?,
                                          periodStart: Date) -> Date? {
        guard importDone == true, hasPastRows == false, let tokenHistoryFrom,
              let firstOwnRecord else { return nil }
        let first = Date(timeIntervalSince1970: TimeInterval(firstOwnRecord))
        guard tokenHistoryFrom < first, periodStart < first else { return nil }
        return first
    }
}
