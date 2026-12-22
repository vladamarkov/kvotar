import Foundation

/// One tool's work on this Mac for a date range (docs/spec/history-v2.md, "The Work table"), and
/// where its local records start. The tokens, projects, models, sessions and value are the
/// popover's own report of the same dates (`DailyLocalReport`), so the two agree; the days and the
/// range before are of the same read.
///
/// One value per tool. Nothing here adds two tools up: they count tokens differently.
///
/// Pure: no store, no clock of its own, no copy.
public struct HistoryWorkFacts: Sendable, Equatable {

    /// A local calendar day with work.
    public struct Day: Sendable, Equatable {
        /// Its first instant; the period's start where that is later.
        public let start: Date
        /// Displayed tokens, more than zero.
        public let tokens: Int

        public init(start: Date, tokens: Int) {
            self.start = start
            self.tokens = tokens
        }
    }

    public struct Project: Sendable, Equatable {
        /// The project's path as the popover groups it; nil is `(no project)`.
        public let name: String?
        public let tokens: Int

        public init(name: String?, tokens: Int) {
            self.name = name
            self.tokens = tokens
        }
    }

    public struct Model: Sendable, Equatable {
        /// Nil: the model is not known.
        public let name: String?
        public let tokens: Int

        public init(name: String?, tokens: Int) {
            self.name = name
            self.tokens = tokens
        }
    }

    /// The range of the same length right before the period.
    public struct Comparison: Sendable, Equatable {
        public let start: Date
        /// Displayed tokens. Zero is a covered range with no work in it.
        public let previousTokens: Int

        public init(start: Date, previousTokens: Int) {
            self.start = start
            self.previousTokens = previousTokens
        }
    }

    public struct Work: Sendable, Equatable {
        /// Displayed tokens (`DisplayedTokens`).
        public let tokens: Int
        /// Nil: the two ranges may not be compared. Only where the records cover both and both
        /// are known to be one account's.
        public let comparison: Comparison?
        /// The days with work, oldest first; their tokens add up to `tokens`.
        public let days: [Day]
        /// The first three by tokens.
        public let topProjects: [Project]
        /// The first two by tokens, over all projects.
        public let topModels: [Model]
        /// Sessions (Claude) or threads (Codex) with a token-bearing request in the period.
        public let sessions: Int
        /// Est. token value in USD.
        public let value: Double
        /// A model of the period, listed or not, is priced at the fallback rate.
        public let valueIsApproximate: Bool

        public init(tokens: Int, comparison: Comparison?, days: [Day], topProjects: [Project],
                    topModels: [Model], sessions: Int, value: Double, valueIsApproximate: Bool) {
            self.tokens = tokens
            self.comparison = comparison
            self.days = days
            self.topProjects = topProjects
            self.topModels = topModels
            self.sessions = sessions
            self.value = value
            self.valueIsApproximate = valueIsApproximate
        }

        public var activeDays: Int { days.count }
        /// The day with the most tokens; of equal ones the most recent.
        public var busiestDay: Day? {
            days.max { ($0.tokens, $0.start) < ($1.tokens, $1.start) }
        }
    }

    public let tool: Tool
    public let start: Date
    public let end: Date
    /// The local dates the period selects, the report clock's own included.
    public let daysInRange: Int
    /// Nil: no work in the period, or not read (`isUnread`).
    public let work: Work?
    /// The local day the tool's records start on, whatever the period. Nil: not established, or
    /// not read.
    public let recordsFrom: Date?
    /// The records reach the period's start. Also for a period of up to 30 days whose records'
    /// start is not established.
    public let isCovered: Bool
    /// The read failed: nothing is known, and a reader must not say "none".
    public let isUnread: Bool
    /// The work is one known account's. False with no account proven, in the "account not
    /// identified" mode (every session of the tool is read), and for an unread tool.
    public let ownerKnown: Bool

    public init(tool: Tool, start: Date, end: Date, daysInRange: Int, work: Work?,
                recordsFrom: Date?, isCovered: Bool, isUnread: Bool, ownerKnown: Bool) {
        self.tool = tool
        self.start = start
        self.end = end
        self.daysInRange = daysInRange
        self.work = work
        self.recordsFrom = recordsFrom
        self.isCovered = isCovered
        self.isUnread = isUnread
        self.ownerKnown = ownerKnown
    }
}

extension HistoryWorkFacts {

    typealias Bounds = (since: Date, until: Date)

    static let topProjectLimit = 3
    static let topModelLimit = 2
    /// The longest period that counts as covered while the records' start is not established.
    static let assumedCoveredDays = 30
    /// How far back a tool's first sweep of its session files reaches (the launch backfill).
    static let firstSweepReach: TimeInterval = 90 * 86_400

    /// The spans one period asks the store for.
    struct Spans {
        let period: Bounds
        /// Each local day the period selects, cut to it; oldest first. The report clock's own day
        /// is one of them also at its very midnight, when it holds nothing yet.
        let days: [Bounds]
        let previous: Bounds

        /// `start` is a local midnight, `end` the report clock. The range before has as many
        /// local days as the period; before `12 months`, the twelve months.
        init(from start: Date, until end: Date, calendar: Calendar) {
            let period = DailyLocalReportReader.wholeSecondBounds(
                DateInterval(start: start, end: max(start, end)))
            var days: [Bounds] = []
            var from = period.since
            while from <= end {
                let midnight = calendar.startOfDay(for: from)
                // A day is a calendar day, of 23 or 25 hours where the clocks change.
                guard let next = calendar.date(byAdding: .day, value: 1, to: midnight)
                    .map({ calendar.startOfDay(for: $0) }), next > from else { break }
                days.append((from, min(next, period.until)))
                from = next
            }
            let isYear = start == HistoryLimitFacts.longestRangeStart(until: end, calendar: calendar)
            let before = (isYear ? calendar.date(byAdding: .year, value: -1, to: start)
                                 : calendar.date(byAdding: .day, value: -days.count, to: start)) ?? start
            self.period = period
            self.days = days
            self.previous = (calendar.startOfDay(for: before), period.since)
        }
    }

    /// Where a tool's local records start: the local day of the oldest request, but no earlier
    /// than the day 90 days before Kvotar first watched the tool. The first sweep reads the files
    /// changed in those 90 days, and an old request inside such a file can lie months before the
    /// next one. Nil where either is not known.
    static func recordsStart(oldestRequest: Int?, firstWatched: Int?, calendar: Calendar) -> Date? {
        guard let oldestRequest, let firstWatched else { return nil }
        let oldest = Date(timeIntervalSince1970: TimeInterval(oldestRequest))
        let reach = Date(timeIntervalSince1970: TimeInterval(firstWatched) - firstSweepReach)
        return calendar.startOfDay(for: max(oldest, reach))
    }

    /// `report`: the fold of `read.cells`. `approximate`: whether one of its models is priced at
    /// the fallback.
    static func build(tool: Tool, from start: Date, until end: Date, spans: Spans, calendar: Calendar,
                      read: SQLiteStore.HistoryWorkRead, report: DailyLocalReport,
                      approximate: Bool) -> HistoryWorkFacts {
        let recordsFrom = recordsStart(oldestRequest: read.oldestRequest, firstWatched: read.firstWatched,
                                       calendar: calendar)
        var work: Work?
        if report.totalTokens > 0 {
            // With no account known every session is read, so the two ranges can be two accounts'.
            let comparable = read.owner != nil && recordsFrom.map { $0 <= spans.previous.since } ?? false
            var models: [String?: Int] = [:]
            for row in report.projects.flatMap(\.models) { models[row.model, default: 0] += row.tokens }
            typealias Key = DailyLocalReportReader
            let ranked = models.sorted { a, b in
                a.value == b.value ? Key.modelSortKey(a.key) < Key.modelSortKey(b.key) : a.value > b.value
            }
            work = Work(
                tokens: report.totalTokens,
                comparison: comparable ? Comparison(
                    start: spans.previous.since,
                    previousTokens: DisplayedTokens.sum(read.previous, tool: tool)) : nil,
                days: zip(spans.days, read.days).map { day, totals in
                    Day(start: day.since, tokens: DisplayedTokens.sum(totals, tool: tool))
                }.filter { $0.tokens > 0 },
                topProjects: report.projects.prefix(topProjectLimit).map { Project(name: $0.name, tokens: $0.tokens) },
                topModels: ranked.prefix(topModelLimit).map { Model(name: $0.key, tokens: $0.value) },
                sessions: report.sessionCount, value: report.value, valueIsApproximate: approximate)
        }
        return HistoryWorkFacts(
            tool: tool, start: start, end: end, daysInRange: spans.days.count, work: work,
            recordsFrom: recordsFrom,
            isCovered: recordsFrom.map { $0 <= start } ?? (spans.days.count <= assumedCoveredDays),
            isUnread: false, ownerKnown: read.owner != nil)
    }
}

/// What the History page is built from: every tool's limit and work facts for one period, read
/// for one account per tool, and the price table's `yyyy-MM-dd` stamp (nil with no table).
public struct HistoryPageFacts: Sendable, Equatable {
    public let limits: [Tool: HistoryLimitFacts]
    public let work: [Tool: HistoryWorkFacts]
    public let pricesCheckedOn: String?

    public init(limits: [Tool: HistoryLimitFacts], work: [Tool: HistoryWorkFacts], pricesCheckedOn: String?) {
        self.limits = limits
        self.work = work
        self.pricesCheckedOn = pricesCheckedOn
    }
}
