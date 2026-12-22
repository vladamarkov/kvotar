import Foundation

/// One tool's limit facts for a date range (docs/spec/history-v2.md, "One record, many dates"):
/// how often access closed, how each limit's windows ended, and the dated changes. The record is
/// one `Window` per limit and window, with its own dates, peak, first hit and plans; every count is
/// a view over those the range holds. The range only selects: a stop counts by a closing that
/// starts in `[start, end)`, a window by its actual end in `[start, end)`, and both are read whole,
/// so a window is the same in every range. Nothing read at or after `end`, the report clock,
/// counts, and an open window is never here.
///
/// Pure: no store, no clock of its own, no copy. The windows are worked out in
/// `HistoryLimitWindows`.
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

    /// Which limit a window belongs to. The two monthly shapes are two limits, never added up.
    public enum Limit: Sendable, Hashable {
        /// The account's weekly limit, in whichever slot the provider sent it.
        case accountWeekly
        /// A model's own weekly limit.
        case model(key: String, name: String?)
        /// The 5-hour limit: 18,000 seconds wide and nothing else.
        case fiveHour
        /// A provider window about a month long (28 to 31 days), on its own dates.
        case monthWindow
        /// The amount for each calendar month (`MonthlyLimit`).
        case monthPool
    }

    /// Whether the window was watched to its end.
    public enum Completeness: Sendable, Equatable {
        /// Last read close to its end, or read at 100 % however early.
        case seen
        /// Last read well before its end: its peak is a floor.
        case partlySeen
    }

    /// One limit's one finished window.
    public struct Window: Sendable, Equatable {
        public let limit: Limit
        public let start: Date
        /// The reset the provider gave.
        public let scheduledEnd: Date
        /// When it ended, however that was established: a recorded replacement, OpenAI's report, a
        /// change row or the readings; else the scheduled reset.
        public let actualEnd: Date
        /// It ended more than a minute before its scheduled reset (`LimitWeeks.endedEarly`).
        public let endedEarly: Bool
        /// The highest reading.
        public let peak: Double
        /// The first reading at 100 %, also where it predates the range.
        public let firstHitAt: Date?
        /// The first hit was read by the tool before Kvotar watched the account.
        public let hitFromEarlierReading: Bool
        /// What the stop record says of access at the first hit; `.unknown` where there is none,
        /// and for an earlier reading, which proves no stop.
        public let access: Access
        public let completeness: Completeness
        public let lastReadAt: Date
        /// The provider's plan names, as the `plan_changed` rows spell them. Nil: not known.
        /// `planAtEnd` is the plan the window ended on, also where a plan change ended it.
        public let planAtStart: String?
        public let planAtEnd: String?
        public let planAtHit: String?
        /// The plan changed inside the window, also where it came back to the first one. A change
        /// that ended the window or began it is not inside it. Nil: the names read cannot tell.
        public let planChangedInside: Bool?

        public init(limit: Limit, start: Date, scheduledEnd: Date, actualEnd: Date, endedEarly: Bool,
                    peak: Double, firstHitAt: Date?, hitFromEarlierReading: Bool, access: Access,
                    completeness: Completeness, lastReadAt: Date, planAtStart: String?,
                    planAtEnd: String?, planAtHit: String?, planChangedInside: Bool?) {
            self.limit = limit
            self.start = start
            self.scheduledEnd = scheduledEnd
            self.actualEnd = actualEnd
            self.endedEarly = endedEarly
            self.peak = peak
            self.firstHitAt = firstHitAt
            self.hitFromEarlierReading = hitFromEarlierReading
            self.access = access
            self.completeness = completeness
            self.lastReadAt = lastReadAt
            self.planAtStart = planAtStart
            self.planAtEnd = planAtEnd
            self.planAtHit = planAtHit
            self.planChangedInside = planChangedInside
        }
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

    /// One limit's windows that ended in the range, counted: a view over their records.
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
        /// How many ended early, seen and partly seen.
        public let endedEarly: Int

        /// Nil for no window at all.
        public init?(_ windows: [Window]) {
            guard !windows.isEmpty else { return nil }
            let ordered = windows.sorted { $0.actualEnd < $1.actualEnd }
            seen = ordered.filter { $0.completeness == .seen }.count
            partlySeen = ordered.count - seen
            reached = ordered.compactMap { w in
                w.firstHitAt.map {
                    Reached(at: $0, windowEnd: w.actualEnd, access: w.access,
                            fromEarlierReading: w.hitFromEarlierReading)
                }
            }
            highestOther = ordered.filter { $0.firstHitAt == nil }.map(\.peak).max()
            latest = ordered.last { $0.completeness == .seen }.map {
                Latest(endedAt: $0.actualEnd, highWaterPct: $0.peak, reached: $0.firstHitAt != nil)
            }
            endedEarly = ordered.filter(\.endedEarly).count
        }
    }

    /// One model's weekly limit.
    public struct ModelLimit: Sendable, Equatable {
        public let key: String
        public let name: String?
        public let windows: Windows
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

    /// Where each kind of record starts for the account, whatever the range: the first reading that
    /// could count in the row it covers. Nil: none at all, or not read (`unread`).
    public struct Coverage: Sendable, Equatable {
        /// The stop record's first run.
        public let stopsFrom: Date?
        /// Kvotar's own readings of the account's weekly limit.
        public let ownReadingsFrom: Date?
        /// The weekly readings a tool kept before Kvotar watched the account.
        public let earlierReadingsFrom: Date?

        public init(stopsFrom: Date?, ownReadingsFrom: Date?, earlierReadingsFrom: Date?) {
            self.stopsFrom = stopsFrom
            self.ownReadingsFrom = ownReadingsFrom
            self.earlierReadingsFrom = earlierReadingsFrom
        }

        /// The earliest weekly reading of either kind.
        public var readingsFrom: Date? {
            [ownReadingsFrom, earlierReadingsFrom].compactMap { $0 }.min()
        }
    }

    /// A part of the record that could not be read. What rests on it is missing, not absent:
    /// a reader must not say "none" of it.
    public enum Unread: Sendable, Hashable, CaseIterable {
        /// The stop record: no closings, every hit's access unknown, no calendar-month limit.
        case stops
        /// The limit readings: no window but the calendar month's, and no reading date.
        case readings
        /// Codex's recorded week ends: no week of any limit, as one may have ended before its reset,
        /// and no weekly reading date.
        case weekEnds
        /// The dated changes and the plan names.
        case changes
    }

    public let tool: Tool
    public let start: Date
    public let end: Date
    /// Nil where the stop record does not reach the range, or was not read: nothing was watched,
    /// so nothing is said. Zero stops is a watched range with none.
    public let closed: Closed?
    /// Every window that ended in the range, by its end, then its limit.
    public let windows: [Window]
    public let unplacedWeekly: Unplaced?
    /// The dated changes in the range, oldest first.
    public let changes: [HistoryReport.AccountChange]
    public let coverage: Coverage
    public let unread: Set<Unread>
    /// The account's limit readings, of any limit and any time, were read: true where they hold
    /// one, false only where they hold none. Nil: not read, or not known. The coverage dates are
    /// no proof either way: they start at a reading a week counted, and a 5-hour reading in an
    /// open window starts none.
    public let readingsRecorded: Bool?

    public init(tool: Tool, start: Date, end: Date, closed: Closed?, windows: [Window],
                unplacedWeekly: Unplaced?, changes: [HistoryReport.AccountChange], coverage: Coverage,
                unread: Set<Unread>, readingsRecorded: Bool? = nil) {
        self.tool = tool
        self.start = start
        self.end = end
        self.closed = closed
        self.windows = windows
        self.unplacedWeekly = unplacedWeekly
        self.changes = changes
        self.coverage = coverage
        self.unread = unread
        self.readingsRecorded = readingsRecorded
    }

    /// The windows of one limit, counted. Nil when none ended in the range.
    private func counted(_ limit: Limit) -> Windows? { Windows(windows.filter { $0.limit == limit }) }
    /// The account's weekly limit.
    public var weekly: Windows? { counted(.accountWeekly) }
    public var fiveHour: Windows? { counted(.fiveHour) }
    public var monthWindow: Windows? { counted(.monthWindow) }
    public var monthPool: Windows? { counted(.monthPool) }
    /// Each model's weekly limit with a window that ended in the range, by key.
    public var models: [ModelLimit] {
        var byKey: [String: (name: String?, windows: [Window])] = [:]
        for window in windows {
            guard case .model(let key, let name) = window.limit else { continue }
            byKey[key, default: (name, [])].windows.append(window)
        }
        return byKey.keys.sorted().compactMap { key in
            byKey[key].flatMap { entry in
                Windows(entry.windows).map { ModelLimit(key: key, name: entry.name, windows: $0) }
            }
        }
    }

    /// Nothing at all for these dates, and every part was read.
    public var isEmpty: Bool {
        closed == nil && windows.isEmpty && unplacedWeekly == nil && changes.isEmpty && unread.isEmpty
    }
}
