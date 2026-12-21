import Foundation

/// One tool's limit facts for a date range (docs/spec/history-v2.md, "One record, many dates"):
/// how often access closed, how each limit's windows ended, and the dated changes. The range only
/// selects: a stop counts by a closing that starts in it, a window by its actual end, and both are
/// read whole. The open window is never counted. Nothing here decides a stop, a window or a hit:
/// `StopReader` and `QuotaWindowOutcomes` do, as they do for the plan check and today's History.
///
/// Pure: no store, no clock of its own, no copy.
public struct HistoryLimitFacts: Sendable, Equatable {

    /// Stops in which access closed. A stop with several closings in the range counts once.
    public struct Closed: Sendable, Equatable {
        public let stops: Int
        /// The start of the newest closing in the range.
        public let lastAt: Date?
        /// The time access was closed, only when every closing in the range has a known length.
        public let closedSeconds: Int?
        /// The stops with a closing whose length is not known, one still closed among them.
        public let withoutLength: Int
        public let stillClosed: Bool

        public init(stops: Int, lastAt: Date?, closedSeconds: Int?, withoutLength: Int,
                    stillClosed: Bool) {
            self.stops = stops
            self.lastAt = lastAt
            self.closedSeconds = closedSeconds
            self.withoutLength = withoutLength
            self.stillClosed = stillClosed
        }
    }

    /// What the stop record says of access when a limit was reached.
    public enum Access: Sendable, Equatable {
        /// The stop holding the reading closed access.
        case closed
        /// Access stayed open and credit spending rose while the stop held.
        case creditsSpent
        /// Access stayed open; no rise in credit spending was read inside the stop.
        case creditsAvailable
        /// No recorded stop holds the reading: the stop record says nothing.
        case unknown
    }

    /// One window that reached its limit.
    public struct Reached: Sendable, Equatable {
        /// The first reading at 100 %.
        public let at: Date
        /// When the window actually ended.
        public let windowEnd: Date
        public let access: Access
        /// Known only from a reading a tool kept before Kvotar watched the account.
        public let fromEarlierReading: Bool

        public init(at: Date, windowEnd: Date, access: Access, fromEarlierReading: Bool = false) {
            self.at = at
            self.windowEnd = windowEnd
            self.access = access
            self.fromEarlierReading = fromEarlierReading
        }
    }

    /// The newest window seen to its end.
    public struct Latest: Sendable, Equatable {
        public let endedAt: Date
        public let highWaterPct: Double
        public let reached: Bool

        public init(endedAt: Date, highWaterPct: Double, reached: Bool) {
            self.endedAt = endedAt
            self.highWaterPct = highWaterPct
            self.reached = reached
        }
    }

    /// One limit's windows that ended in the range.
    public struct Windows: Sendable, Equatable {
        /// Seen to the end: the last reading close to the end, or a reading at 100 %.
        public let seen: Int
        /// Ended in the range with the last reading well before the end. Counted apart.
        public let partlySeen: Int
        /// Oldest first. Every one is among `seen`.
        public let reached: [Reached]
        /// The highest reading of a window that did not reach its limit, partly seen ones too.
        public let highestOther: Double?
        public let latest: Latest?
        /// The windows' width, when they all share one.
        public let widthSeconds: Int?

        public init(seen: Int, partlySeen: Int, reached: [Reached], highestOther: Double?,
                    latest: Latest?, widthSeconds: Int?) {
            self.seen = seen
            self.partlySeen = partlySeen
            self.reached = reached
            self.highestOther = highestOther
            self.latest = latest
            self.widthSeconds = widthSeconds
        }
    }

    /// One model's weekly limit.
    public struct ModelLimit: Sendable, Equatable {
        public let key: String
        public let name: String?
        public let windows: Windows

        public init(key: String, name: String?, windows: Windows) {
            self.key = key
            self.name = name
            self.windows = windows
        }
    }

    /// Readings of the weekly limit a tool kept before Kvotar watched the account that name no
    /// reset, so they belong to no window (the Claude desktop app's). They prove a high reading
    /// on a date and nothing else: no week is counted from them.
    public struct Unplaced: Sendable, Equatable {
        public let highestPct: Double
        public let highestAt: Date
        /// The first of them at 100 % or more.
        public let reachedAt: Date?

        public init(highestPct: Double, highestAt: Date, reachedAt: Date?) {
            self.highestPct = highestPct
            self.highestAt = highestAt
            self.reachedAt = reachedAt
        }
    }

    /// Where each kind of record starts for the account, whatever the range. Nil: none at all.
    public struct Coverage: Sendable, Equatable {
        /// The stop record's first run.
        public let stopsFrom: Date?
        /// Kvotar's own limit readings.
        public let ownReadingsFrom: Date?
        /// The readings a tool kept before Kvotar watched the account.
        public let earlierReadingsFrom: Date?

        public init(stopsFrom: Date?, ownReadingsFrom: Date?, earlierReadingsFrom: Date?) {
            self.stopsFrom = stopsFrom
            self.ownReadingsFrom = ownReadingsFrom
            self.earlierReadingsFrom = earlierReadingsFrom
        }

        /// The earliest limit reading of either kind.
        public var readingsFrom: Date? {
            [ownReadingsFrom, earlierReadingsFrom].compactMap { $0 }.min()
        }
    }

    public let tool: Tool
    public let start: Date
    public let end: Date
    /// Nil where the stop record does not reach the range: nothing was watched, so nothing is
    /// said. Zero stops is a watched range with none.
    public let closed: Closed?
    /// The account's weekly limit. Nil when no window of it ended in the range.
    public let weekly: Windows?
    /// Each model's weekly limit with a window that ended in the range, by key.
    public let models: [ModelLimit]
    /// The main window where it is not a week wide (the 5-hour limit). Nil when none ended in
    /// the range.
    public let short: Windows?
    public let unplacedWeekly: Unplaced?
    /// The dated changes in the range, oldest first.
    public let changes: [HistoryReport.AccountChange]
    public let coverage: Coverage

    /// Nothing at all for these dates.
    public var isEmpty: Bool {
        closed == nil && weekly == nil && models.isEmpty && short == nil
            && unplacedWeekly == nil && changes.isEmpty
    }

    /// How far before a range the readings and runs are read, so a window or a stop that ends in
    /// the range is read whole: the widest window counted, and a day.
    public static let readAheadSeconds: TimeInterval = 8 * 86_400

    // MARK: - Building

    /// - Parameters:
    ///   - stops: the account's stops, from runs read from `readAheadSeconds` before `start`.
    ///   - blocks: the same stops cut to the range (`HistoryReportReader.recordedBlocks`).
    ///   - quotaWindows, weeklyLimits, past: the folds, over readings read from the same point.
    ///   - changes: already cut to the range.
    public static func build(tool: Tool, from start: Date, until end: Date,
                             stops: [StopReader.Stop], blocks: [HistoryReport.LimitBlock],
                             quotaWindows: [QuotaWindowOutcome],
                             weeklyLimits: [WeeklyLimitOutcome], past: PastLimitHistory,
                             changes: [HistoryReport.AccountChange],
                             coverage: Coverage) -> HistoryLimitFacts {
        let weekly = QuotaWindowOutcomes.weeklyContractSeconds
        let ended = { (o: QuotaWindowOutcome) in
            o.completion != .current && o.endedAt >= start && o.endedAt <= end
        }
        let access = { (at: Date) -> Access in
            let t = Int(at.timeIntervalSince1970)
            guard let stop = stops.first(where: { $0.startAt <= t && t <= $0.lastBlockedAt }) else {
                return .unknown
            }
            if !stop.closings.isEmpty { return .closed }
            return stop.creditsRose ? .creditsSpent : .creditsAvailable
        }
        func windows(_ own: [QuotaWindowOutcome], _ earlier: [QuotaWindowOutcome]) -> Windows? {
            var seen = 0, partly = 0
            var reached: [Reached] = []
            var other: Double?
            var latest: Latest?
            var widths = Set<Int>()
            let all = own.filter(ended).map { ($0, false) } + earlier.filter(ended).map { ($0, true) }
            for (outcome, isEarlier) in all.sorted(by: { $0.0.endedAt < $1.0.endedAt }) {
                // An earlier reading of an own window can carry a run-out and a higher figure.
                let before = isEarlier ? nil : past.earlier(for: outcome.id)
                let hitAt = [outcome.hitLimitAt, before?.hitLimitAt].compactMap { $0 }.min()
                let high = max(outcome.highWaterPct, before?.readings.map(\.usedPct).max() ?? 0)
                if let width = outcome.windowSeconds { widths.insert(width) }
                if let hitAt {
                    seen += 1
                    reached.append(Reached(
                        at: hitAt, windowEnd: outcome.endedAt,
                        access: isEarlier ? .unknown : outcome.hitLimitAt.map(access) ?? .unknown,
                        fromEarlierReading: isEarlier || outcome.hitLimitAt.map { hitAt < $0 } ?? true))
                    latest = Latest(endedAt: outcome.endedAt, highWaterPct: high, reached: true)
                } else {
                    other = max(other ?? high, high)
                    if outcome.completion == .completedFull {
                        seen += 1
                        latest = Latest(endedAt: outcome.endedAt, highWaterPct: high, reached: false)
                    } else {
                        partly += 1
                    }
                }
            }
            guard seen + partly > 0 else { return nil }
            return Windows(seen: seen, partlySeen: partly, reached: reached, highestOther: other,
                           latest: latest, widthSeconds: widths.count == 1 ? widths.first : nil)
        }

        let pastWeekly = past.windows.filter(\.isWeekly).map(\.outcome)
        let pastShort = past.windows.filter { !$0.isWeekly && $0.outcome.windowSeconds != nil }
            .map(\.outcome)
        let overall = weeklyLimits.filter { $0.limit == .overall }.map(\.outcome)
        var modelOrder: [String] = []
        var modelWindows: [String: (name: String?, outcomes: [QuotaWindowOutcome])] = [:]
        for limit in weeklyLimits {
            guard case .model(let key, let name) = limit.limit else { continue }
            if modelWindows[key] == nil { modelOrder.append(key) }
            let kept = modelWindows[key]
            modelWindows[key] = (name ?? kept?.name, (kept?.outcomes ?? []) + [limit.outcome])
        }
        let models = modelOrder.sorted().compactMap { key -> ModelLimit? in
            guard let entry = modelWindows[key], let found = windows(entry.outcomes, []) else {
                return nil
            }
            return ModelLimit(key: key, name: entry.name, windows: found)
        }

        // The stop record: only where it reaches the range.
        var closed: Closed?
        if let from = coverage.stopsFrom, from < end {
            let counted = blocks.filter { $0.isRecorded && !$0.closings.isEmpty }
            let lengths = counted.map(\.closedSeconds)
            closed = Closed(
                stops: counted.count, lastAt: counted.map(\.lastAt).max(),
                closedSeconds: counted.isEmpty || lengths.contains(nil)
                    ? nil : lengths.compactMap { $0 }.reduce(0, +),
                withoutLength: lengths.filter { $0 == nil }.count,
                stillClosed: counted.contains(where: \.isStillClosed))
        }

        let dots = past.dots.filter { $0.isWeekly && $0.at >= start && $0.at <= end }
        let unplaced = dots.max { ($0.usedPct, $1.at) < ($1.usedPct, $0.at) }.map { top in
            Unplaced(highestPct: top.usedPct, highestAt: top.at,
                     reachedAt: dots.first { $0.usedPct >= 100 }?.at)
        }

        return HistoryLimitFacts(
            tool: tool, start: start, end: end, closed: closed,
            weekly: windows(overall, pastWeekly), models: models,
            short: windows(quotaWindows.filter { $0.windowSeconds != nil && $0.windowSeconds != weekly },
                           pastShort),
            unplacedWeekly: unplaced, changes: changes, coverage: coverage)
    }
}
