import Foundation

/// Each limit's weeks, worked out from the runs alone (docs/spec/stops-and-plan-check.md, "What is
/// counted", "What counts as watched", "Resets before the deadline"). Pure.
///
/// A run splits at a fall, a gap, a UTC hour and a moved reset, but not when a deadline passes or
/// 90 % is crossed. So each limit gives two **points** per run, its first and its last reading.
/// Where they don't settle a question the answer is a bound, used one way only:
///
/// - **it was high** (run out, tight, rescued, a sum) is claimed from **usable** points only: a
///   percent was read and its deadline had not passed. That is the low bound.
/// - **it stayed low** (room to spare, held) uses the last percent of every run that touches the
///   time and has a usable point: the high bound, for a peak and for a sum.
///
/// Only runs that count on the plan on record are read: after counting starts, before a pending
/// change, and not in a disputed hour. That one record is what every rule reads; a model's own
/// restart (after its limit settled new or gone, or while that change is open) applies only to
/// counting that model's own weeks and hits, in `counting`.
public struct LimitWeeks: Sendable, Equatable {

    /// One end of one run, for one limit.
    public struct Point: Sendable, Equatable {
        /// Unix seconds.
        public let at: Int
        public let percent: Double?
        public let reset: Int?
        /// The stored `spent` mark: the run's readings were at 100 % as the state judged them.
        public let spent: Bool
        /// The run's index in the runs read.
        public let run: Int
        /// A replacement after a withdrawal or the first figure of a distinct Codex week.
        /// The step into it is a reset, and nothing of it belongs to the window before; how much
        /// came back stays unproven.
        public var opensWindow = false

        /// A percent was read and its deadline had not passed.
        public var isUsable: Bool {
            guard percent != nil else { return false }
            guard let reset else { return true }
            return at <= reset
        }
    }

    /// A withdrawn weekly reading (docs/spec/plan-check-v2.md, "A withdrawn weekly reading"): a
    /// weekly limit's 0 % with no reset time while the window of the last dated reading before it
    /// is still open, its reset not past by more than the 60 s tolerance (`StopReader.tolerance`,
    /// as `StateEngine.withdrawnReset` judges it live). The provider took the window away; it is no
    /// use, no reset, no proof of a refill and no window's last reading, so nothing that reads a
    /// series sees it. The window comes back as it was, or a new window starts with a dated
    /// reading. Every series, line and timeline asks here; only the window boundaries
    /// (`codexWindows`) keep the raw readings.
    static func isWithdrawn(_ p: Point, limit: PlanCheckLimit, lastDatedReset: Int?) -> Bool {
        guard limit.isWeekly, p.percent == 0, p.reset == nil, let reset = lastDatedReset else { return false }
        return p.at <= reset + StopReader.tolerance
    }

    /// One window's deadlines as its readings gave them, the earliest and the latest: Codex moves
    /// a window's reset time by a few seconds from reading to reading. The one rule for whether a
    /// deadline is the same window's, for the window boundaries (`codexWindows`) and for a window
    /// come back after a withdrawal (`Withdrawal`).
    struct Deadlines: Sendable, Equatable {
        var earliest: Int
        var latest: Int

        init(_ reset: Int) {
            earliest = reset
            latest = reset
        }

        init(earliest: Int, latest: Int) {
            self.earliest = earliest
            self.latest = latest
        }

        /// `reset` is this window's: within 60 s (`StopReader.tolerance`) of one of its deadlines,
        /// the whole span staying within 120 s. Not a flat 120 s from any one of them: a 61 s
        /// change with no deadline between is another window.
        func admits(_ reset: Int) -> Bool {
            let tolerance = StopReader.tolerance
            return max(latest, reset) - min(earliest, reset) <= 2 * tolerance
                && min(abs(reset - latest), abs(reset - earliest)) <= tolerance
        }

        mutating func widen(_ reset: Int) {
            earliest = min(earliest, reset)
            latest = max(latest, reset)
        }
    }

    /// The one decision, reading by reading in time order: a withdrawn reading is dropped, and
    /// the first reading with a percent after a withdrawal opens a window where its deadline is
    /// not the hidden window's (`Deadlines.admits`): the replacement, not the window come back.
    struct Withdrawal: Sendable {
        let limit: PlanCheckLimit
        /// The reset of the last dated reading.
        var dated: Int?
        /// The deadlines of the window the last dated reading belongs to.
        var window: Deadlines?
        /// The window the withdrawals since the last reading with a percent hid.
        var hidden: Deadlines?

        init(limit: PlanCheckLimit) {
            self.limit = limit
        }

        /// The decision as it stands after `points`, read in their order: points a series kept,
        /// so none of them withdrawn.
        init(limit: PlanCheckLimit, after points: [Point]) {
            self.limit = limit
            for p in points where p.percent != nil {
                if let reset = p.reset { see(reset) }
            }
        }

        /// Nil for a withdrawn reading; else `p`, marked where it opens a window.
        mutating func read(_ p: Point) -> Point? {
            if LimitWeeks.isWithdrawn(p, limit: limit, lastDatedReset: dated) {
                hidden = hidden ?? window
                return nil
            }
            guard p.percent != nil else { return p }
            var p = p
            if let hidden, let reset = p.reset, !hidden.admits(reset) { p.opensWindow = true }
            hidden = nil
            if let reset = p.reset { see(reset) }
            return p
        }

        /// A dated reading: its window's deadlines widen, or another window's start.
        private mutating func see(_ reset: Int) {
            dated = reset
            if window?.admits(reset) == true { window?.widen(reset) } else { window = Deadlines(reset) }
        }
    }

    /// The indices of `points` that are withdrawn readings, and of those that open a window after
    /// one (`Withdrawal`), judged in time order (an equal time in the order given).
    static func withdrawals(_ points: [Point], limit: PlanCheckLimit) -> (withdrawn: Set<Int>, opens: Set<Int>) {
        guard limit.isWeekly, points.contains(where: { $0.percent == 0 && $0.reset == nil }) else { return ([], []) }
        var inOrder = true
        eachIndex(points.count) { k in
            if k > 0, points[k].at < points[k - 1].at { inOrder = false }
        }
        let order = inOrder ? Array(points.indices)
            : points.indices.sorted { (points[$0].at, $0) < (points[$1].at, $1) }
        var withdrawn = Set<Int>()
        var opens = Set<Int>()
        var judge = Withdrawal(limit: limit)
        for k in order {
            guard let p = judge.read(points[k]) else {
                withdrawn.insert(k)
                continue
            }
            if p.opensWindow, !points[k].opensWindow { opens.insert(k) }
        }
        return (withdrawn, opens)
    }

    /// The indices of `points` that are withdrawn readings.
    static func withdrawn(_ points: [Point], limit: PlanCheckLimit) -> Set<Int> {
        withdrawals(points, limit: limit).withdrawn
    }

    /// `points` without the withdrawn readings, each that opens a window after one marked: the
    /// same array where there is none.
    static func withoutWithdrawn(_ points: [Point], limit: PlanCheckLimit) -> [Point] {
        let (gone, opens) = withdrawals(points, limit: limit)
        guard !gone.isEmpty else { return points }
        var out: [Point] = []
        out.reserveCapacity(points.count - gone.count)
        eachIndex(points.count) { k in
            guard !gone.contains(k) else { return }
            var p = points[k]
            if opens.contains(k) { p.opensWindow = true }
            out.append(p)
        }
        return out
    }

    /// The one decision for each step between two readings, made once, before weeks are cut.
    public enum Step: Sendable, Equatable {
        /// The same window, the percent the same or higher.
        case rise
        /// A proven new window, or a fall of 5 points or more.
        case reset
        /// A smaller fall in the same window: the provider correcting itself.
        case correction
        /// The clock went back between the two: nothing is claimed across it.
        case unknown
    }

    /// A week: `[start, end)`, unix seconds. A Claude week is the weekly limit's provider week; a
    /// Codex week is one of the account's weekly windows, with its own start and end.
    public struct Week: Sendable, Equatable, Hashable {
        public let start: Int
        public let end: Int
        /// A week still running at the time of asking: Claude's provider week, Codex's open window.
        public let isOpen: Bool
        /// A Codex window's scheduled reset; nil for a Claude week. A window that ended before it
        /// ended early.
        public let scheduledEnd: Int?
        /// The time between the window before and this one, when there was any: Codex only.
        public let gapBefore: GapBefore?
        /// Where this week's readings and ends begin. A Codex window starts where the popover
        /// starts it, which can be minutes before the window before it was seen to end; a reading
        /// in that overlap still showed the old window's deadline, so it and the old window's end
        /// belong to the old window alone. Equal to `start` everywhere else.
        public let readsFrom: Int

        public init(start: Int, end: Int, isOpen: Bool, scheduledEnd: Int? = nil,
                    gapBefore: GapBefore? = nil, readsFrom: Int? = nil) {
            self.start = start
            self.end = end
            self.isOpen = isOpen
            self.scheduledEnd = scheduledEnd
            self.gapBefore = gapBefore
            self.readsFrom = max(start, min(readsFrom ?? start, end))
        }

        /// A reading, a run-out or a window's end at `t` belongs to this week: each to one week
        /// only, also where two Codex windows' dates overlap.
        public func holds(_ t: Int) -> Bool { t >= readsFrom && t < end }

        /// A Codex window that finished before its scheduled reset.
        public var endedEarly: Bool {
            guard !isOpen, let scheduledEnd else { return false }
            return LimitWeeks.endedEarly(end, scheduled: scheduledEnd)
        }
        /// A week that ran its full scheduled length: the only kind "fits", room to spare and a
        /// cheaper plan may rest on.
        public var isFull: Bool { !endedEarly }
    }

    /// More than a minute before its scheduled reset: the one test for an early end, for these
    /// weeks and for History's windows.
    static func endedEarly(_ end: Int, scheduled: Int) -> Bool { end < scheduled - StopReader.tolerance }

    /// One weekly window with its ends worked out (`windowSpans`), before any reader's own cut.
    struct WindowSpan: Sendable, Equatable {
        let start: Int
        /// Where it ended, or its scheduled reset where nothing ended it before.
        let end: Int
        let scheduledEnd: Int
        /// Every deadline read with it, the scheduled reset the latest.
        let deadlines: Deadlines
        /// The points with its deadline, as indices: the readings that are its own by their reset.
        let points: [Int]
    }

    /// The stretch between two Codex windows. Codex starts a window at the first use after the
    /// last one ended, so a stretch Kvotar watched throughout had no use; one it didn't watch could
    /// hide a whole window, so nothing is known of it.
    public struct GapBefore: Sendable, Equatable, Hashable {
        public let seconds: Int
        /// Readings throughout, none more than 12 hours from the next.
        public let watched: Bool

        public init(seconds: Int, watched: Bool) {
            self.seconds = seconds
            self.watched = watched
        }
    }

    /// A Codex weekly window as one source knows it: Kvotar's record of weekly windows, OpenAI's
    /// saved report of a week, or an older reading's reset. The readings of the runs give the rest.
    public struct WindowSource: Sendable, Equatable {
        /// Unix seconds; nil: the scheduled reset less the width.
        public let start: Int?
        public let scheduledEnd: Int
        /// Where the window was seen to end before its scheduled reset.
        public let end: Int?
        public let width: Int?
        /// One of Kvotar's records of weekly windows: a window of its own, with the popover's
        /// bounds (its start, and its observed end where it was replaced), never merged with
        /// another record. Its earliest reset bounds what joins it.
        public let recorded: Bool
        public let earliest: Int?

        public init(start: Int?, scheduledEnd: Int, end: Int?, width: Int?, recorded: Bool = false,
                    earliest: Int? = nil) {
            self.start = start
            self.scheduledEnd = scheduledEnd
            self.end = end
            self.width = width
            self.recorded = recorded
            self.earliest = earliest
        }
    }

    /// The first mark that fits a limit's week, from what a reading proves.
    public enum Mark: Int, Sendable, Equatable, Comparable {
        case ranOut = 1, rescued, tight
        public static func < (a: Mark, b: Mark) -> Bool { a.rawValue < b.rawValue }
    }

    /// The gap before one of a week's resets, or before its end: the time from the last usable
    /// reading to it, nil when there was none. For a 5-hour limit, a gap of 5 hours or more that
    /// a weekly reading on both sides did not prove idle.
    public struct Gap: Sendable, Equatable {
        public enum Before: Sendable, Equatable { case reset, end, unprovenIdle }
        public let kind: Before
        /// Unix seconds: the reset or the end; for an unproven idle stretch, its end.
        public let at: Int
        public let seconds: Int?
        /// Short enough: at most 12 hours before a reset or the end.
        public let isWatched: Bool
    }

    /// One limit in one week.
    public struct LimitWeek: Sendable, Equatable {
        public let week: Week
        /// Proven: the first that fits.
        public let mark: Mark?
        /// Possible marks: they only withhold a claim, and are never shown as use.
        public let possiblyTight: Bool
        public let possiblyRescued: Bool
        /// Run-outs and proven rescues that began in it.
        public let hits: Int
        public let runOuts: Int
        /// The percent at which the week's first proven rescue was used.
        public let rescueUsedAt: Double?
        /// The first proven tight reading inside the week (90 % or more with more than a day to
        /// go): its time and percent. Nil where the week is tight by its sum alone, or not tight.
        public let tightAt: Int?
        public let tightPercent: Double?
        /// The highest usable reading inside the week: what the window may show.
        public let highestUsable: Double?
        /// The high bounds: they only qualify a rule.
        public let highPeak: Double?
        public let lowSum: Double
        public let highSum: Double
        /// A usable reading of the limit inside the week.
        public let isRead: Bool
        /// Read, and every gap short enough.
        public let isWatched: Bool
        public let gaps: [Gap]

        /// A possible mark that no proven mark already covers: possibly tight where nothing is
        /// proven, possibly rescued where nothing worse than tight is.
        public var isPossible: Bool {
            (possiblyTight && mark == nil) || (possiblyRescued && (mark == nil || mark == .tight))
        }
        /// Low, on the high bounds.
        public func isLow(below percent: Double) -> Bool {
            (highPeak ?? 0) < percent && highSum < percent
        }
    }

    public struct Limit: Sendable, Equatable {
        public let id: PlanCheckLimit
        /// Newest first, on the limit's own weeks (a Claude weekly limit's provider weeks); a
        /// Claude week still open comes first.
        public let weeks: [LimitWeek]
        /// The same limit on the account's weeks, for coverage: equal to `weeks` where the two
        /// agree.
        public let onAccountWeeks: [LimitWeek]
        /// Each run-out's first reading: its run and its time.
        public let runOutPoints: [Point]
        /// Unix seconds: when each run-out began.
        public var runOuts: [Int] { runOutPoints.map(\.at) }
        /// The limit's points, in run order, without the withdrawn readings.
        public let points: [Point]
        /// Unix seconds: the limit's latest reading, a withdrawn one included. A withdrawn reading
        /// is no figure, but it was read then.
        public let lastReadAt: Int?
    }

    public enum SavedResetUse: Sendable, Equatable {
        /// All four needs met: neighbouring runs, a lower count, nothing expiring between, and
        /// every limit that fell covered.
        case proven
        /// Both counts were read and none was used.
        case ruledOut
        /// Neither proven nor ruled out.
        case unknown
    }

    public enum Rescue: Sendable, Equatable { case proven, possible }

    /// Where the reconstruction of proven use passed 100 % of one allowance: between two
    /// readings, unix seconds. Never a time between them.
    public struct Crossing: Sendable, Equatable {
        public let after: Int
        public let by: Int
    }

    /// A reset whose first reading after came before the old deadline.
    public struct EarlyReset: Sendable, Equatable {
        public let limit: PlanCheckLimit
        /// Every limit that fell between the same two readings.
        public let fellWith: [PlanCheckLimit]
        /// Unix seconds: the last reading before and the first after; for a Codex window's end,
        /// the end as recorded where a later poll first saw it.
        public let before: Int
        public var at: Int
        public let oldDeadline: Int
        /// The percent at the last reading before.
        public let usedAt: Double
        /// The highest reading from the reset to the old deadline, and the most it could have
        /// been.
        public let afterLow: Double
        public let afterHigh: Double
        /// The meter went back to zero: the first reading after it was 0 %, or a saved reset the
        /// count proves, on a limit the plan table says it restores to 100 % on this plan. A count
        /// on any other limit, or the user's word, does not say how much came back.
        public let refillProven: Bool
        /// The use from the reset to the old deadline that is proven: `afterLow` where the
        /// refill is proven, else only the rise above the first reading after it.
        public let afterProven: Double
        public let savedReset: SavedResetUse
        /// Weekly limits only. The test uses proven use only, apart from a reset used at 90 %. On
        /// Codex, only a window's end gives one: `.proven` where that end was pressure.
        public var rescue: Rescue?
        /// `usedAt` and the proven use after it passed 100 %; nil where they did not.
        public let crossing: Crossing?
        /// Codex: the account's weekly window this reset cut short, with what decides whether it
        /// was pressure. Nil on Claude and for any other limit.
        public var windowEnd: WindowEnd? = nil

        /// The time that places it in a week: on Codex the last reading of the window it ended,
        /// since the first reading after belongs to the next window; elsewhere the reset itself.
        public var markAt: Int { windowEnd == nil ? at : before }
    }

    /// A Codex weekly window that ended before its scheduled reset (docs/spec/plan-check-v2.md,
    /// "Weeks"). It is pressure when, at the last reading before the end, the weekly limit or any
    /// model limit read 90 % or more, or when the developer said a saved reset was used. A No
    /// means the provider reset it: never pressure, whatever was read. The provider's saved-reset
    /// count is kept on the event (`savedReset`) as proof of use, never as pressure. Otherwise it
    /// is only an early end, counted neither way.
    public struct WindowEnd: Sendable, Equatable {
        /// The highest of the weekly limit and the model limits at the last reading before the end.
        public let limit: PlanCheckLimit
        public let percent: Double
        public let answer: PlanCheckState.ResetAnswer.Value?
        public let pressure: Bool
        /// The previous answer key for this very end, reconstructed only in memory.
        var formerEnd: FormerEnd?
    }

    /// Every limit read on the counted plan: falls, coverage and the other limits' room.
    public let limits: [Limit]
    /// The model limits for counting their own weeks and hits: from their own start, before
    /// their own open change. Equal to the entry in `limits` where nothing restarted.
    public let counting: [Limit]
    public let earlyResets: [EarlyReset]
    /// The account's weeks: Claude's provider weeks of the weekly limit, else 7-day stretches back
    /// from the time of asking. Newest first.
    public let accountWeeks: [Week]
    /// Codex: where windows known before it held no weekly reading and were left out (ruling
    /// 23a), the start of the first window that holds one. Nil where nothing was left out.
    public var noWeeklyBefore: Int? = nil

    public func limit(_ id: PlanCheckLimit) -> Limit? { limits.first { $0.id == id } }

    /// Recurrence has a fixed denominator. A problem in an open week is a warning of its own.
    public static func recentCompleted(_ weeks: [LimitWeek]) -> [LimitWeek] {
        Array(weeks.lazy.filter { !$0.week.isOpen }.prefix(PlanCheckRules.recentWeeks))
    }

    /// The account weeks a rule may count: complete, seven full days on the counted plan.
    public func countedWeeks(record: PlanOnRecord, asOf: Date) -> [Week] {
        let now = Int(asOf.timeIntervalSince1970)
        return accountWeeks.filter { Self.counts($0, record: record, now: now) }
    }

    /// A week a rule may count, on any limit's own dates: complete, seven full days on the
    /// counted plan.
    static func counts(_ week: Week, record: PlanOnRecord, now: Int) -> Bool {
        guard let start = record.countingStart, !week.isOpen, week.end <= now + 1,
              week.start >= start else { return false }
        if let pending = record.pending, week.end > pending.since { return false }
        return true
    }

    /// Rule 8's weeks: counted weeks in which every account limit on record was watched, and at
    /// least one was read. No limit read means not watched. Only weeks that ran their full length:
    /// a Codex window cut short is no reason to say a plan fits (ruling 23d).
    public func watchedWeeks(record: PlanOnRecord, asOf: Date) -> [Week] {
        let ids = record.accountLimits
        guard !ids.isEmpty else { return [] }
        return countedWeeks(record: record, asOf: asOf).filter { week in
            week.isFull && ids.allSatisfy { id in
                limit(id)?.onAccountWeeks.first { $0.week == week }?.isWatched == true
            }
        }
    }

    /// Complete weeks (and a Claude week still open) going back this far.
    public static let weeksRead = 13

    // MARK: - Reading

    /// `windows`: what Kvotar's record and OpenAI's reports say of the account's Codex weekly
    /// windows; the runs' own resets are read with them. `answers`: what the developer said of each
    /// reset, which on Codex decides an early end with nothing high read.
    public static func read(runs: [ReadingRun], record: PlanOnRecord, table: PlanTable?,
                            tool: Tool, asOf: Date, windows: [WindowSource] = [],
                            answers: [PlanCheckState.ResetAnswer] = [], olderWeekly: [Int] = []) -> LimitWeeks {
        read(runs: runs, record: record, table: table, tool: tool, asOf: asOf, windows: windows,
             answers: answers, olderWeekly: olderWeekly, givenWeeks: nil)
    }

    /// `givenWeeks`: tests of the week mechanics (sums, corrections, gaps) hand the account's weeks
    /// over instead of reading Codex's windows. Nothing else passes it.
    static func read(runs: [ReadingRun], record: PlanOnRecord, table: PlanTable?,
                     tool: Tool, asOf: Date, windows: [WindowSource] = [],
                     answers: [PlanCheckState.ResetAnswer] = [], olderWeekly: [Int] = [],
                     givenWeeks: [Week]?) -> LimitWeeks {
        let now = Int(asOf.timeIntervalSince1970)
        let readings = Readings(runs: runs, record: record, tool: tool, now: now, sources: windows)
        return evaluate(readings, runs: runs, record: record, table: table, tool: tool, now: now,
                        answers: answers, olderWeekly: olderWeekly, older: nil, givenWeeks: givenWeeks).weeks
    }

    static func evaluate(_ readings: Readings, runs: [ReadingRun], record: PlanOnRecord, table: PlanTable?,
                         tool: Tool, now: Int, answers: [PlanCheckState.ResetAnswer], olderWeekly: [Int],
                         older: PlanCheckMemo.Older?, givenWeeks: [Week]? = nil)
        -> (weeks: LimitWeeks, olderResets: [EarlyReset]) {
        let order = readings.order
        let pointsOf = readings.points
        let series = Dictionary(uniqueKeysWithValues: order.map {
            ($0, Series(id: $0, points: pointsOf[$0] ?? [],
                        classified: $0 == .accountWeekly ? readings.weeklyFigures : nil))
        })
        let weeklyAccount = order.first { $0.isAccount && $0.isWeekly }
        let weeklySeries = weeklyAccount.flatMap { series[$0] }
        // A Codex account reads its weekly windows; with none known there is no week, never a
        // made-up rolling one. Only an account with a monthly limit and no weekly one (Go) keeps
        // 7-day stretches back from the time of asking, for the monthly limit's coverage alone:
        // nothing there is a weekly window.
        let monthlyOnly = weeklySeries == nil && !readings.hasSources && order.contains(where: \.isMonthly)
        var accountWeeks = givenWeeks ?? (tool == .codex && !monthlyOnly
            ? readings.windows
            : grid(series: weeklySeries, tool: tool, now: now))
        // Ruling 23a: before the first window that holds a weekly reading (the account's or a
        // model's) or an older reading of any limit there are no periods. Windows a report or
        // Kvotar's record names with neither in them would be dated empty slots.
        var noWeeklyBefore: Int?
        if tool == .codex, !monthlyOnly, givenWeeks == nil {
            let read = (order.filter(\.isWeekly).flatMap { id in
                (series[id]?.observed ?? []).filter { $0.percent != nil }.map(\.at)
            } + olderWeekly + readings.earlierSightings).sorted()
            let held = { (w: Week) in read.contains(where: w.holds) }
            if let oldest = accountWeeks.lastIndex(where: held) {
                if oldest < accountWeeks.count - 1 {
                    noWeeklyBefore = accountWeeks[oldest].start
                    accountWeeks = Array(accountWeeks.prefix(oldest + 1))
                }
            } else {
                // No window holds one: report dates alone are no watched week.
                accountWeeks = []
            }
        }

        var early = earlyResets(series: series, order: order, runs: runs, record: record,
                                table: table, tool: tool)
        let olderSeries = older?.olderSeries ?? [:]
        var past = olderSeries.keys.sorted().flatMap { id in
            earlyResets(series: olderSeries, order: [id], runs: runs, record: record, table: table, tool: tool)
        }
        if tool == .codex {
            // Judge each end once. Falls retain their own source and run indices.
            let events = withWindowEnds(past + early, weeks: accountWeeks, series: series, older: olderSeries,
                                        runs: runs, record: record, table: table, answers: answers,
                                        legacy: readings.legacy)
            let first = record.firstOwnReading ?? Int.min
            past = events.filter { $0.before < first }
            early = events.filter { $0.before >= first }
        }
        // A No clears every limit in the window, across the change of source too.
        let denied = (early + past).filter { $0.windowEnd?.answer == .denied }
        let build = { (id: PlanCheckLimit, s: Series) -> Limit in
            let own = id.isWeekly && tool == .claude ? grid(series: s, tool: tool, now: now)
                : accountWeeks
            let ownEarly = early.filter { $0.limit == id }
            let possible = s.possiblyTightRuns(runs: runs)
            let cut = { (grid: [Week]) in
                grid.map { week in
                    s.week(week, runs: runs, now: now, early: ownEarly, possiblyTightRuns: possible,
                           weekly: id.isLong ? nil : weeklySeries, deniedEnds: denied)
                }
            }
            let weeks = cut(own)
            return Limit(id: id, weeks: weeks,
                         onAccountWeeks: own == accountWeeks ? weeks : cut(accountWeeks),
                         runOutPoints: s.runOuts, points: s.points, lastReadAt: s.observed.map(\.at).max())
        }
        let limits = order.sorted().map { build($0, series[$0]!) }
        let counting = limits.compactMap { limit -> Limit? in
            guard !limit.id.isAccount else { return nil }
            let own = limit.points.filter { record.counts(runs[$0.run].firstAt, limit: limit.id) }
            if own.count == limit.points.count { return limit }
            return own.isEmpty ? nil : build(limit.id, Series(id: limit.id, points: own))
        }
        return (LimitWeeks(limits: limits, counting: counting, earlyResets: early,
                           accountWeeks: accountWeeks, noWeeklyBefore: noWeeklyBefore), past)
    }

    /// Claude's provider weeks for a weekly limit: its last known reset, moved on by 7 days past
    /// any missed weeks, gives the week still open; the rest go back from it. Without one, and for
    /// a Codex account with no weekly limit, 7-day stretches back from the time of asking. Codex
    /// otherwise reads its own windows (`codexWindows`).
    static func grid(series: Series?, tool: Tool, now: Int) -> [Week] {
        let w = PlanCheckRules.weekSeconds
        if tool == .claude, let reset = series?.points.last(where: { $0.reset != nil })?.reset,
           reset - now <= w {
            var end = reset
            while end <= now { end += w }
            return (0...weeksRead).map { k in
                Week(start: end - w * (k + 1), end: end - w * k, isOpen: k == 0)
            }
        }
        let edge = now + 1
        return (0..<weeksRead).map { k in
            Week(start: edge - w * (k + 1), end: edge - w * k, isOpen: false)
        }
    }

    // MARK: - Early resets and saved resets

    static func earlyResets(series: [PlanCheckLimit: Series], order: [PlanCheckLimit],
                            runs: [ReadingRun], record: PlanOnRecord,
                            table: PlanTable?, tool: Tool = .claude) -> [EarlyReset] {
        // Every reset step, by the two runs it lies between.
        struct Fall { let id: PlanCheckLimit; let a: Point; let b: Point; let index: Int }
        var byPair: [[Int]: [Fall]] = [:]
        var pairs: [[Int]] = []
        for id in order {
            guard let s = series[id] else { continue }
            for (i, kind) in s.kinds.enumerated() where kind == .reset {
                let a = s.withPercent[i - 1], b = s.withPercent[i]
                // A distinct week owns its first figure even on a rise. Only a real fall
                // or a recorded zero can supply refill evidence here. The end itself and
                // any provider count are judged separately in withWindowEnds.
                if tool == .codex, id == .accountWeekly, b.opensWindow, b.percent != 0,
                   let p = a.percent, let q = b.percent, p - q < PlanCheckRules.resetFallPoints { continue }
                let pair = [a.run, b.run]
                if byPair[pair] == nil { pairs.append(pair) }
                byPair[pair, default: []].append(
                    Fall(id: id, a: a, b: b, index: i))
            }
        }
        // First every refill that is proven, so that use after one reset can be added up through
        // the later resets before the same deadline.
        var uses: [[Int]: SavedResetUse] = [:]
        var refills: [PlanCheckLimit: Set<Int>] = [:]
        for pair in pairs {
            let falls = byPair[pair] ?? []
            let use = savedResetUse(runs: runs, a: pair[0], b: pair[1], fell: falls.map(\.id).sorted(),
                                    record: record, table: table)
            uses[pair] = use
            for fall in falls {
                guard let s = series[fall.id] else { continue }
                if s.renewsOrZero(fall.index) || fullRefill(fall.id, use: use, record: record, table: table) {
                    refills[fall.id, default: []].insert(fall.index)
                }
            }
        }
        var out: [EarlyReset] = []
        for pair in pairs {
            let falls = byPair[pair] ?? []
            let fell = falls.map(\.id).sorted()
            let use = uses[pair] ?? .unknown
            for fall in falls {
                guard let deadline = fall.a.reset, let before = fall.a.percent,
                      fall.b.at < deadline - StopReader.tolerance,
                      let s = series[fall.id] else { continue }
                let filled = refills[fall.id] ?? []
                let after = s.useAfter(index: fall.index, until: deadline, from: before, runs: runs,
                                       refills: filled)
                let refilled = filled.contains(fall.index)
                let (low, high, proven) = (after.low, after.high, after.low)
                var rescue: Rescue?
                if fall.id.isWeekly, use != .ruledOut {
                    let full = PlanCheckRules.fullPercent
                    let provenTest = before >= PlanCheckRules.tightPercent || before + proven > full
                    let possibleTest = before >= PlanCheckRules.tightPercent || before + high > full
                    if use == .proven && provenTest {
                        rescue = .proven
                    } else if provenTest || possibleTest {
                        rescue = .possible
                    }
                }
                // Codex: a fall that moved the deadline cut its window short, and the window's
                // end decides (`withWindowEnds`); a model has no saved reset of its own. A refill
                // that keeps the deadline stays inside the one window.
                let newWindow = fall.b.reset.map { abs($0 - deadline) > StopReader.tolerance } ?? true
                if tool == .codex, !fall.id.isAccount || (fall.id.isWeekly && newWindow) {
                    rescue = nil
                }
                out.append(EarlyReset(
                    limit: fall.id, fellWith: fell, before: fall.a.at, at: fall.b.at,
                    oldDeadline: deadline, usedAt: before, afterLow: low, afterHigh: high,
                    refillProven: refilled, afterProven: proven, savedReset: use, rescue: rescue,
                    crossing: after.crossing))
            }
        }
        return out.sorted { ($0.at, $0.limit) < ($1.at, $1.limit) }
    }

    /// Codex: one event for each finished window that ended before its scheduled reset, however
    /// its end is known (a fall, a record, a report, the next window, a reading with no window),
    /// classified from the last usable readings before the end: the highest of the account weekly
    /// limit and every model limit at that reading, and the developer's answer (ruling 23c). It
    /// takes the place of a fall between the same readings, keeping what the fall proved; a window
    /// with no usable weekly reading inside it has no event. The same for older readings
    /// (`PlanCheckHistory`), whose readings stand in no run.
    static func withWindowEnds(_ falls: [EarlyReset], weeks: [Week], series: [PlanCheckLimit: Series],
                               older: [PlanCheckLimit: Series], runs: [ReadingRun], record: PlanOnRecord,
                               table: PlanTable?, answers: [PlanCheckState.ResetAnswer],
                               legacy: [Week: FormerEnd]) -> [EarlyReset] {
        let id = PlanCheckLimit.accountWeekly
        let order = Set(series.keys).union(older.keys).sorted()
        func lastReading(_ limit: PlanCheckLimit, in week: Week) -> Point? {
            let usable = { (p: Point) in p.isUsable && week.holds(p.at) }
            return series[limit]?.withPercent.last(where: usable) ?? older[limit]?.withPercent.last(where: usable)
        }
        var out = falls
        for week in weeks where week.endedEarly {
            guard let scheduled = week.scheduledEnd,
                  let last = lastReading(id, in: week),
                  let percent = last.percent else { continue }
            let next = older[id]?.withPercent.first { $0.at >= week.end }
                ?? series[id]?.withPercent.first { $0.at >= week.end }
            // Each limit's own last usable reading in the window: a model read after the weekly's
            // last percent still speaks for the window's last hours.
            var top = (limit: id, percent: percent)
            for other in order where other != id && (other.isWeekly || !other.isAccount) {
                guard let p = lastReading(other, in: week),
                      let q = p.percent, q > top.percent else { continue }
                top = (other, q)
            }
            let fall = out.firstIndex { $0.limit == id && $0.before == last.at }
            // The end as recorded: a poll that comes later says when it was seen, not when it
            // ended, and must not move the event, its date or its answer.
            let at = fall.map { min(out[$0].at, week.end) } ?? week.end
            let use: SavedResetUse = fall.map { out[$0].savedReset }
                ?? (next.map { n in
                    savedResetUse(runs: runs, a: last.run, b: n.run, fell: [id], record: record, table: table)
                } ?? .unknown)
            // The window's last weekly reading names its end, whenever the end was seen.
            let former = last.run < 0 ? legacy[week] : nil
            let answer = PlanCheckState.ResetAnswer.value(in: answers, limit: id.key, before: last.at,
                                                          at: at, window: true, former: former)
            // No always wins; Yes or a reading of 90 % or more is pressure. The provider's count
            // proves use, never pressure on its own.
            let pressure = answer == .denied ? false
                : answer == .confirmed || top.percent >= PlanCheckRules.tightPercent
            let end = WindowEnd(limit: top.limit, percent: top.percent, answer: answer, pressure: pressure,
                                formerEnd: former)
            if let fall {
                var event = out[fall]
                event.at = at
                event.windowEnd = end
                event.rescue = pressure ? .proven : nil
                out[fall] = event
            } else {
                out.append(EarlyReset(
                    limit: id, fellWith: [id], before: last.at, at: at, oldDeadline: scheduled,
                    usedAt: percent, afterLow: 0, afterHigh: 0, refillProven: false, afterProven: 0,
                    savedReset: use, rescue: pressure ? .proven : nil, crossing: nil, windowEnd: end))
            }
        }
        // A weekly fall in a window no longer read leaves with it: it is asked nowhere, also not
        // in the window after.
        out.removeAll { e in e.limit == id && e.windowEnd == nil && !weeks.contains { $0.holds(e.before) } }
        return out.sorted { ($0.at, $0.limit) < ($1.at, $1.limit) }
    }

    /// A Codex weekly limit's windows with their two ends, oldest first: the one calculation for
    /// the plan check's weeks (`codexWindows`) and History's (`HistoryLimitFacts`). It knows no
    /// plan, no horizon and no number of weeks; each reader cuts for itself. The popover's rules
    /// (docs/spec/usage-breakdown.md, "Weeks and their two ends"): each of Kvotar's records is one window, with its own start and, where it was
    /// replaced, its observed end; OpenAI's saved report, an older reading's reset or a reading of
    /// the runs joins the window whose resets it lies within 60 s of, the whole span staying within
    /// 120 s, and otherwise starts one of its own. A window without an observed end ends at its
    /// scheduled reset, or earlier where it was seen to end: a report's end, a reading that shows no
    /// window running, the next window's start.
    ///
    /// `points`: every reading of `limit` as read, the withdrawn ones included.
    static func windowSpans(sources: [WindowSource], points: [Point], limit: PlanCheckLimit?,
                            now: Int, withdrawnIndices: Set<Int>? = nil) -> [WindowSpan] {
        let width = PlanCheckRules.weekSeconds
        struct Found {
            var start: Int?; var earliest: Int; var scheduled: Int; var end: Int?; var observed: Int?
            var width: Int; var lastSeen: Int?; let recorded: Bool
            var points: [Int] = []
            // Keep the whole group for containment. Its earliest end alone decides display.
            var reports: [WindowSource] = []
        }
        var found = sources.filter(\.recorded).map {
            Found(start: $0.start, earliest: min($0.earliest ?? $0.scheduledEnd, $0.scheduledEnd),
                  scheduled: $0.scheduledEnd, end: nil, observed: $0.end, width: $0.width ?? width,
                  lastSeen: nil, recorded: true)
        }
        /// The window a reset joins, if any: the nearest that admits it (`Deadlines.admits`).
        func joining(_ reset: Int) -> Int? {
            found.indices.filter { i in
                Deadlines(earliest: found[i].earliest, latest: found[i].scheduled).admits(reset)
            }.min { abs(found[$0].scheduled - reset) < abs(found[$1].scheduled - reset) }
        }
        func widen(_ i: Int, _ reset: Int) {
            guard !found[i].recorded else { return }
            found[i].earliest = min(found[i].earliest, reset)
            found[i].scheduled = max(found[i].scheduled, reset)
        }
        let reports = sources.filter { !$0.recorded }.sorted {
            ($0.scheduledEnd, $0.start ?? Int.max) < ($1.scheduledEnd, $1.start ?? Int.max)
        }
        for source in reports {
            let i: Int
            if let joined = joining(source.scheduledEnd) {
                i = joined
                widen(i, source.scheduledEnd)
                found[i].start = found[i].start ?? source.start
                if let end = source.end { found[i].end = min(found[i].end ?? end, end) }
            } else {
                i = found.count
                found.append(Found(start: source.start, earliest: source.scheduledEnd,
                                   scheduled: source.scheduledEnd, end: source.end, observed: nil,
                                   width: source.width ?? width, lastSeen: nil, recorded: false))
            }
            found[i].reports.append(source)
        }
        // The latest dated reading of each window found.
        var latestIn: [Int: Int] = [:]
        eachIndex(points.count) { k in
            let p = points[k]
            guard let reset = p.reset, p.at < reset else { return }
            let i: Int
            if let joined = joining(reset) {
                i = joined
                widen(i, reset)
                found[i].lastSeen = max(found[i].lastSeen ?? p.at, p.at)
            } else {
                i = found.count
                found.append(Found(start: nil, earliest: reset, scheduled: reset, end: nil, observed: nil,
                                   width: limit?.seconds ?? width, lastSeen: p.at, recorded: false))
            }
            found[i].points.append(k)
            latestIn[i] = max(latestIn[i] ?? p.at, p.at)
        }
        // Readings of the weekly limit that show no window running: Codex's not-started weekly,
        // and a withdrawn window. A withdrawal ends its window only once a dated reading of
        // another window follows it; until then the window may come back.
        let gone = withdrawnIndices ?? limit.map { withdrawn(points, limit: $0) } ?? []
        var idle: [Int] = []
        var withdrawals: [Int] = []
        eachIndex(points.count) { k in
            guard points[k].reset == nil, points[k].percent != nil else { return }
            // A positive older figure with no deadline still belongs in the usage series.
            // Unlike an idle zero it says nothing about the window ending.
            guard points[k].run >= 0 || points[k].percent == 0 else { return }
            if gone.contains(k) { withdrawals.append(points[k].at) } else { idle.append(points[k].at) }
        }
        var windows: [(start: Int, end: Int, found: Found, observed: Bool)] = found.indices.compactMap { i in
            let f = found[i]
            let start = f.start ?? f.scheduled - f.width
            guard start <= now else { return nil }
            if let observed = f.observed { return (start, min(f.scheduled, observed), f, true) }
            var end = min(f.scheduled, f.end ?? f.scheduled)
            if let seen = f.lastSeen {
                let replaced = latestIn.filter { $0.key != i }.values.max() ?? Int.min
                // The earliest, by time.
                let ends = idle.filter { $0 > seen && $0 < end }
                    + withdrawals.filter { $0 > seen && $0 < end && $0 < replaced }
                if let first = ends.min() { end = first }
            }
            return (start, end, f, false)
        }.sorted { $0.start < $1.start }
        // A saved report cannot add an allowance wholly inside one we saw continue. Decide
        // before clipping: a neighbour must never make a partial overlap look contained.
        if !reports.isEmpty {
            let records = windows.filter { $0.found.recorded }
            windows.removeAll { window in
                let group = window.found.reports
                guard !window.found.recorded, window.found.points.isEmpty,
                      group.allSatisfy({ $0.start != nil }),
                      let start = group.compactMap(\.start).min(),
                      let end = group.map({ min($0.end ?? $0.scheduledEnd, $0.scheduledEnd) }).max(),
                      start < end else { return false }
                return records.contains { record in
                    guard record.start <= start, end <= record.end else { return false }
                    // The Mac could have slept through a replacement. Only this record's own
                    // dated readings prove continuity. Without an observed end, require one
                    // at or beyond the report's end, even when the last few hours were watched.
                    return record.found.points.contains { index in
                        let at = points[index].at
                        guard at < record.end, at <= now else { return false }
                        return at >= end || (record.observed && at > start + StopReader.tolerance
                            && end - at <= PlanCheckRules.watchedResetSeconds)
                    }
                }
            }
        }
        // A window ends where the next one starts, at the latest; an observed end stays where the
        // popover has it.
        for i in windows.indices.dropLast() where !windows[i].observed && windows[i + 1].start < windows[i].end {
            windows[i].end = max(windows[i].start, windows[i + 1].start)
        }
        return windows.filter { $0.end > $0.start }.map {
            WindowSpan(start: $0.start, end: $0.end, scheduledEnd: $0.found.scheduled,
                       deadlines: Deadlines(earliest: $0.found.earliest, latest: $0.found.scheduled),
                       points: $0.found.points)
        }
    }

    /// Codex's weeks: one per weekly window (`windowSpans`), newest first, with its own start and
    /// end, the open one still running. No window known: no week; readings with no window dates
    /// fall in no week. Only windows that start at or after `horizon` are read: the reader reads
    /// the runs from there, so an older window would be shown without part of its readings.
    static func codexWindows(sources: [WindowSource], weekly: Series?, runs: [ReadingRun],
                             now: Int, horizon: Int? = nil) -> [Week] {
        // Every reading as read: a withdrawn one still says no window was running then.
        let windows = windowSpans(sources: sources, points: weekly?.observed ?? [], limit: weekly?.id, now: now)
            .filter { w in horizon.map { w.start < $0 } != true }
        return codexWindows(windows, runs: runs, now: now)
    }

    static func codexWindows(_ windows: [WindowSpan], runs: [ReadingRun], now: Int) -> [Week] {
        let tolerance = StopReader.tolerance
        let spans = runs.map { ($0.firstAt, $0.lastAt) }.sorted { $0.0 < $1.0 }
        var weeks: [Week] = []
        for (i, w) in windows.enumerated() {
            var gap: GapBefore?
            if i > 0, w.start - windows[i - 1].end > tolerance {
                let from = windows[i - 1].end
                gap = GapBefore(seconds: w.start - from,
                                watched: watched(from: from, to: w.start, spans: spans))
            }
            let open = w.end > now
            // The window before was seen to end after this one began: what was read up to its end
            // was read in it.
            let readsFrom = i > 0 ? max(w.start, windows[i - 1].end) : w.start
            weeks.append(Week(start: w.start, end: open ? w.scheduledEnd : w.end, isOpen: open,
                              scheduledEnd: w.scheduledEnd, gapBefore: gap, readsFrom: readsFrom))
        }
        // Only the newest can still be running; twelve finished ones before it are enough.
        return Array(weeks.reversed().enumerated().filter { k, week in k == 0 || !week.isOpen }
            .map(\.element).prefix(weeksRead + 1))
    }

    /// Readings throughout `[from, to]`: one at or before `from`, one at or after `to`, and none
    /// more than 12 hours from the next between them. A run is read throughout.
    static func watched(from: Int, to: Int, spans: [(Int, Int)]) -> Bool {
        var cursor: Int?
        for (first, last) in spans {
            if last <= from {
                cursor = max(cursor ?? last, last)
                continue
            }
            guard let reached = cursor ?? (first <= from ? first : nil),
                  first - reached <= PlanCheckRules.watchedResetSeconds else { return false }
            cursor = max(reached, last)
            if last >= to { return true }
        }
        return false
    }

    /// `A saved reset was used`: neighbouring runs at most 10 minutes apart, the clock not back; a
    /// lower count after; both ends dated at those readings; and before it a complete list whose
    /// earliest expiry is after the second reading, or none. Every limit that fell covered: the
    /// weekly limit alone, or the set the plan table states for the plan. A model never is, and
    /// a 5-hour fall without the weekly claims nothing.
    static func savedResetUse(runs: [ReadingRun], a: Int, b: Int, fell: [PlanCheckLimit],
                              record: PlanOnRecord, table: PlanTable?) -> SavedResetUse {
        guard a >= 0, b >= 0 else { return .unknown }
        let before = runs[a]
        let after = runs[b]
        let endA = before.savedResetsLast.flatMap { $0.at == before.lastAt ? $0 : nil }
        let endB = after.savedResetsFirst.flatMap { $0.at == after.firstAt ? $0 : nil }
        guard let endA, let endB else { return .unknown }
        if endB.count >= endA.count { return .ruledOut }
        let gap = after.firstAt - before.lastAt
        guard b == a + 1, gap >= 0, gap <= PlanCheckRules.savedResetGapSeconds,
              endA.complete else { return .unknown }
        if let expiry = endA.nextExpiry, expiry <= after.firstAt { return .unknown }
        guard !fell.contains(where: { !$0.isAccount }) else { return .unknown }
        // Saved resets of the 5-hour limit are not counted: a fall without the weekly limit
        // claims none.
        guard fell.contains(where: \.isWeekly) else { return .unknown }
        if fell.count == 1 { return .proven }
        guard let row = record.row,
              let statement = table?.savedResets.first(where: { $0.plan == row.id }) else {
            return .unknown
        }
        let covered = fell.allSatisfy { limit in
            limit.tableName.map(statement.limits.contains) ?? false
        }
        return covered ? .proven : .unknown
    }

    /// A saved reset the provider's count proves, on a limit the plan table says a saved reset
    /// restores to 100 % on this plan: the refill is from zero. A model limit never is, nor a
    /// monthly one: what Go's monthly meter reports is not known yet, so the table's statement for
    /// it proves nothing until it is.
    static func fullRefill(_ limit: PlanCheckLimit, use: SavedResetUse, record: PlanOnRecord,
                           table: PlanTable?) -> Bool {
        guard use == .proven, !limit.isMonthly, let name = limit.tableName, let row = record.row else { return false }
        return table?.savedResets.contains { $0.plan == row.id && $0.limits.contains(name) } ?? false
    }

    // MARK: - One limit's readings

    /// What a series' low sum reads: its points with a percent in order, the step into each and
    /// the wait after a correction before each, and its usable points' times. Built with a series,
    /// or from one by taking points after its last (`appending`): an older series and the new
    /// points after it then cost the new points alone.
    final class LowLine: Sendable {
        let id: PlanCheckLimit
        let withPercent: [Point]
        let kinds: [Step?]
        let percentTimes: [Int]
        /// The low sum's wait after a correction, as it stands before each point of `withPercent`:
        /// it does not depend on the week, so a week can start its pass at its own first point.
        let waitBefore: [Double?]
        /// And after the last.
        let waitAfter: Double?
        let usableTimes: [Int]
        /// As the series' `ordered`.
        let ordered: Bool
        /// The time of the series' last point, with a percent or not.
        let lastTime: Int?
        /// A weekly limit's withdrawal decision as it stands after `withPercent`, for the points
        /// `appending` takes.
        let judge: Withdrawal?

        init(id: PlanCheckLimit, withPercent: [Point], kinds: [Step?], usableTimes: [Int], ordered: Bool,
             lastTime: Int?, judge: Withdrawal? = nil, from previous: LowLine? = nil) {
            self.id = id
            self.judge = id.isWeekly ? judge ?? Withdrawal(limit: id, after: withPercent) : nil
            self.withPercent = withPercent
            self.kinds = kinds
            self.usableTimes = usableTimes
            self.ordered = ordered
            self.lastTime = lastTime
            var percentTimes = previous?.percentTimes ?? []
            var waits = previous?.waitBefore ?? []
            percentTimes.reserveCapacity(withPercent.count)
            waits.reserveCapacity(withPercent.count)
            var wait = previous?.waitAfter
            let from = percentTimes.count
            eachIndex(withPercent.count - from) { k in
                let i = from + k
                let b = withPercent[i]
                percentTimes.append(b.at)
                waits.append(wait)
                guard i > 0, let p = withPercent[i - 1].percent, let q = b.percent else { return }
                switch kinds[i] {
                case .rise?: if let w = wait, q >= w { wait = nil }
                case .reset?: wait = nil
                case .correction?: wait = max(wait ?? p, p)
                case .unknown?, nil: wait = nil
                }
            }
            self.percentTimes = percentTimes
            waitBefore = waits
            waitAfter = wait
        }

        /// The line of this series' points and then `points`, as a series of them all would give
        /// it; nil where one of `points` is an older reading (a run of its own), which the series
        /// orders by its own index.
        func appending(_ points: [Point]) -> LowLine? {
            guard points.allSatisfy({ $0.run >= 0 }) else { return nil }
            // A withdrawn reading is judged against the last dated reading before it in time,
            // older or new: where that order is not this line's then the points', the series of
            // them all decides.
            if id.isWeekly, points.contains(where: { $0.percent == 0 && $0.reset == nil }) {
                var t = lastTime ?? Int.min
                for p in points {
                    guard ordered, p.at >= t else { return nil }
                    t = p.at
                }
            }
            var judge = self.judge ?? Withdrawal(limit: id)
            var withPercent = self.withPercent
            var kinds = self.kinds
            var usableTimes = self.usableTimes
            var ordered = self.ordered
            var last = lastTime
            for point in points {
                guard let p = id.isWeekly ? judge.read(point) : point else { continue }
                if let last, p.at < last { ordered = false }
                last = p.at
                if p.percent != nil {
                    kinds.append(withPercent.last.map { Series.step(id: id, from: $0, to: p) })
                    withPercent.append(p)
                }
                if p.isUsable { usableTimes.append(p.at) }
            }
            return LowLine(id: id, withPercent: withPercent, kinds: kinds, usableTimes: usableTimes,
                           ordered: ordered, lastTime: last, judge: judge, from: self)
        }

        /// The indices of `withPercent` from `from` up to `to`: all of them out of order.
        func percentRange(from: Int, to: Int) -> Range<Int> {
            guard ordered else { return withPercent.indices }
            let low = Series.first(percentTimes, atOrAfter: from)
            return low..<max(low, Series.first(percentTimes, atOrAfter: to))
        }

        /// The week's proven use, from its own points: what `week` gives as `lowSum`, and nil
        /// where no usable point lies in the week (`isRead` false).
        func provenUse(_ week: Week, early: [EarlyReset]) -> Double? {
            let read: Bool
            if ordered {
                let low = Series.first(usableTimes, atOrAfter: week.readsFrom)
                read = low < usableTimes.count && usableTimes[low] < week.end
            } else {
                read = usableTimes.contains { week.holds($0) }
            }
            return read ? lowSum(week, early: early) : nil
        }

        func lowSum(_ week: Week, early: [EarlyReset]) -> Double {
            let s = week.readsFrom
            let e = week.end
            let inside = week.holds
            // The low sum, in one pass over the whole series in time order: rises between usable
            // points inside the week; after a reset the first point from zero; after a correction
            // it waits until the old figure is passed, wherever the correction was, through
            // unchanged readings and across the week's edges. A step that crosses an edge adds
            // nothing, also when a reset lies in it, except the first reading of a window that
            // began inside the week: all of its use is the week's.
            var lowSum = 0.0
            var waitAbove: Double?
            let length = id.seconds ?? (id.isWeekly ? PlanCheckRules.weekSeconds : nil)
            // Only a point inside the week adds anything: the pass starts at the week's first.
            let lowRange = percentRange(from: s, to: e)
            if lowRange.lowerBound < waitBefore.count { waitAbove = waitBefore[lowRange.lowerBound] }
            eachIndex(lowRange.count) { n in
                let i = lowRange.lowerBound + n
                let b = withPercent[i]
                guard let q = b.percent else { return }
                guard i > 0, let p = withPercent[i - 1].percent else {
                    if inside(b.at), b.isUsable, startsInside(b, length: length, from: week.start) { lowSum += q }
                    return
                }
                let a = withPercent[i - 1]
                let within = a.at >= s && b.at < e
                switch kinds[i] {
                case .rise?:
                    if within, a.isUsable, b.isUsable {
                        let from = max(p, waitAbove ?? p)
                        if q > from { lowSum += q - from }
                    }
                    if let w = waitAbove, q >= w { waitAbove = nil }
                case .reset?:
                    // From zero only where the refill is proven: a scheduled renewal, a recorded
                    // zero, or a full refill the table states.
                    if within, b.isUsable, refilled(i, early: early) {
                        lowSum += q
                    } else if !within, inside(b.at), b.isUsable,
                              b.opensWindow || startsInside(b, length: length, from: week.start) {
                        lowSum += q
                    }
                    waitAbove = nil
                case .correction?:
                    waitAbove = max(waitAbove ?? p, p)
                case .unknown?, nil:
                    waitAbove = nil
                }
            }
            return lowSum
        }

        /// The reading's own window began at or after `from` (within the tolerance): its reset
        /// less the window's length. Then everything it shows was used from `from` on.
        func startsInside(_ p: Point, length: Int?, from: Int) -> Bool {
            guard let length, let reset = p.reset else { return false }
            return reset - length >= from - StopReader.tolerance
        }

        /// The reset into `withPercent[i]` began a period from zero: the old deadline had passed
        /// (a renewal), the reading after it is a usable 0 %, or its early reset's refill is proven.
        func refilled(_ i: Int, early: [EarlyReset]) -> Bool {
            if renewsOrZero(i) { return true }
            let a = withPercent[i - 1]
            let b = withPercent[i]
            return early.contains { $0.at == b.at && $0.before == a.at && $0.refillProven }
        }

        /// The reset into `withPercent[i]` began a period from zero on its own evidence: a usable
        /// reading of 0 %, or a usable reading before it whose deadline had passed (a renewal).
        func renewsOrZero(_ i: Int) -> Bool {
            let a = withPercent[i - 1]
            let b = withPercent[i]
            if b.percent == 0, b.isUsable { return true }
            if a.isUsable, let deadline = a.reset, b.at >= deadline - StopReader.tolerance { return true }
            return false
        }
    }

    /// Immutable, and passed around often: a class, so a copy is one reference.
    final class Series: Sendable {
        let id: PlanCheckLimit
        /// The points, without the withdrawn readings (`withoutWithdrawn`): all that is read of
        /// the series.
        let points: [Point]
        /// Every point as read, withdrawn readings included: only for where a window begins and
        /// ends (`codexWindows`).
        let observed: [Point]
        /// The points with a percent, and the step into each (nil for the first).
        let withPercent: [Point]
        let kinds: [Step?]

        init(id: PlanCheckLimit, points observed: [Point], classified: [Point]? = nil) {
            self.id = id
            self.observed = observed
            let points = classified ?? LimitWeeks.withoutWithdrawn(observed, limit: id)
            self.points = points
            // One pass over the points, one over those with a percent: thousands of older
            // readings can make one series.
            var withPercent: [Point] = []
            var pointTimes: [Int] = []
            var usablePoints: [Point] = []
            var usableRuns = Set<Int>()
            var olderAt: [Int: Int] = [:]
            // The older readings in point order, each a run of its own.
            var olderRuns: [Int] = []
            var olderTimes: [Int] = []
            var olderUsable: [Bool] = []
            var resets = Set<Int>()
            var olderCount = 0
            var ordered = true
            var usableTimes: [Int] = []
            // A reset repeats from reading to reading: one of each in a row is kept for the set.
            var lastReset: Int?
            pointTimes.reserveCapacity(points.count)
            withPercent.reserveCapacity(points.count)
            eachIndex(points.count) { k in
                let p = points[k]
                if k > 0, p.at < points[k - 1].at { ordered = false }
                pointTimes.append(p.at)
                if p.percent != nil { withPercent.append(p) }
                if p.isUsable {
                    usablePoints.append(p)
                    usableTimes.append(p.at)
                    if p.run >= 0 { usableRuns.insert(p.run) }
                }
                if p.run < 0 {
                    olderCount += 1
                    olderRuns.append(p.run)
                    olderTimes.append(p.at)
                    olderUsable.append(p.isUsable)
                }
                if let reset = p.reset, reset != lastReset {
                    resets.insert(reset)
                    lastReset = reset
                }
            }
            let kinds = Self.kinds(id: id, withPercent)
            var ownIndices: [Int] = []
            eachIndex(withPercent.count) { i in
                if withPercent[i].run >= 0 { ownIndices.append(i) }
            }
            // Where the older runs fall in point order, each is there once and a search finds it;
            // otherwise a table, the first point of each run giving its time.
            var falling = true
            eachIndex(olderRuns.count) { k in
                if k > 0, olderRuns[k] >= olderRuns[k - 1] { falling = false }
            }
            if !falling {
                eachIndex(olderRuns.count) { k in
                    if olderAt[olderRuns[k]] == nil { olderAt[olderRuns[k]] = olderTimes[k] }
                    if olderUsable[k] { usableRuns.insert(olderRuns[k]) }
                }
            }
            olderFalling = falling
            self.olderRuns = olderRuns
            self.olderTimes = olderTimes
            self.olderUsable = olderUsable
            let inOrder = ordered && (falling || olderAt.count == olderCount)
            low = LowLine(id: id, withPercent: withPercent, kinds: kinds, usableTimes: usableTimes,
                          ordered: inOrder, lastTime: pointTimes.last)
            self.withPercent = withPercent
            self.kinds = kinds
            usable = usableRuns
            self.olderAt = olderAt
            let periods = Self.periods(kinds: kinds, count: withPercent.count)
            self.periods = periods
            var periodOf: [Int] = []
            periodOf.reserveCapacity(withPercent.count)
            eachIndex(periods.count) { k in
                eachIndex(periods[k].count) { _ in periodOf.append(k) }
            }
            self.periodOf = periodOf
            runOuts = Self.runOuts(withPercent, kinds: kinds)
            tightEvents = id.isWeekly ? Self.tightEvents(withPercent, periods: periods) : []
            self.pointTimes = pointTimes
            percentTimes = low.percentTimes
            self.ordered = inOrder
            self.ownIndices = ownIndices
            self.usablePoints = usablePoints
            self.usableTimes = usableTimes
            resetTimes = resets.sorted()
        }

        /// The step into each point with a percent (nil for the first).
        static func kinds(id: PlanCheckLimit, _ withPercent: [Point]) -> [Step?] {
            var kinds: [Step?] = []
            kinds.reserveCapacity(withPercent.count)
            eachIndex(withPercent.count) { i in
                kinds.append(i > 0 ? step(id: id, from: withPercent[i - 1], to: withPercent[i]) : nil)
            }
            return kinds
        }

        /// Each run-out's first point, without the rest of a series: what a timeline reads.
        static func runOuts(id: PlanCheckLimit, points: [Point]) -> [Point] {
            var withPercent: [Point] = []
            withPercent.reserveCapacity(points.count)
            eachIndex(points.count) { k in
                if points[k].percent != nil { withPercent.append(points[k]) }
            }
            return runOuts(withPercent, kinds: kinds(id: id, withPercent))
        }

        // A week reads only its own stretch of the series where the series is in time order;
        // otherwise every point, as before.

        /// The points in time order, and every older reading a run of its own: a week then finds
        /// its points by search. False: every week reads every point.
        let ordered: Bool
        let pointTimes: [Int]
        let percentTimes: [Int]
        /// The indices of `withPercent` read in runs (not older readings): a run's span, not the
        /// point's time, says whether it touches a week.
        let ownIndices: [Int]
        let usablePoints: [Point]
        let usableTimes: [Int]
        /// Every reset read, once each, in time order.
        let resetTimes: [Int]
        /// What the low sum reads, the same points.
        let low: LowLine
        /// The period of `periods` each point of `withPercent` lies in.
        let periodOf: [Int]

        /// The last of `list` taken before `t` that `matches`, `times` being its times: searched
        /// back from `t` where the series is in order, else through the whole list.
        func lastPoint(_ list: [Point], times: [Int], before t: Int, where matches: (Point) -> Bool) -> Point? {
            guard ordered else { return list.last { $0.at < t && matches($0) } }
            return list[..<Self.first(times, atOrAfter: t)].last(where: matches)
        }

        /// The first index of `times` (in order) at or after `t`.
        static func first(_ times: [Int], atOrAfter t: Int) -> Int {
            var low = 0, high = times.count
            while low < high {
                let mid = (low + high) / 2
                if times[mid] < t { low = mid + 1 } else { high = mid }
            }
            return low
        }

        /// The indices of `withPercent` from `from` up to `to`: all of them out of order.
        func percentRange(from: Int, to: Int) -> Range<Int> { low.percentRange(from: from, to: to) }

        /// The indices of `withPercent` that can touch the week from `from` to `to`, in order:
        /// the older readings inside it and every run's points.
        func touching(from: Int, to: Int) -> [Int] {
            guard ordered else { return Array(withPercent.indices) }
            let inside = percentRange(from: from, to: to)
            var out: [Int] = []
            out.reserveCapacity(inside.count + ownIndices.count)
            var k = 0
            eachIndex(inside.count) { n in
                let i = inside.lowerBound + n
                while k < ownIndices.count, ownIndices[k] < i { out.append(ownIndices[k]); k += 1 }
                if k < ownIndices.count, ownIndices[k] == i { k += 1 }
                out.append(i)
            }
            out.append(contentsOf: ownIndices[k...])
            return out
        }

        /// Runs in which this limit has a usable point; an older one's only where `olderFalling`
        /// is false.
        let usable: Set<Int>
        /// The older readings' runs fall in point order, each once: `olderRuns`, `olderTimes` and
        /// `olderUsable` say an older run's time and whether it is usable, by search.
        let olderFalling: Bool
        let olderRuns: [Int]
        let olderTimes: [Int]
        let olderUsable: [Bool]

        /// The index of the older run `run` in `olderRuns` (falling), by search.
        func olderIndex(_ run: Int) -> Int? {
            var low = 0, high = olderRuns.count
            while low < high {
                let mid = (low + high) / 2
                if olderRuns[mid] > run { low = mid + 1 } else { high = mid }
            }
            return low < olderRuns.count && olderRuns[low] == run ? low : nil
        }

        /// The limit has a usable point in `run`.
        func isUsable(run: Int) -> Bool {
            guard run < 0, olderFalling else { return usable.contains(run) }
            return olderIndex(run).map { olderUsable[$0] } ?? false
        }

        /// A run's first and last time. An older reading is a run of its own, with a negative
        /// index no run has: its own time at both ends.
        func span(_ run: Int, _ runs: [ReadingRun]) -> (first: Int, last: Int) {
            if run >= 0 { return (runs[run].firstAt, runs[run].lastAt) }
            let at = (olderFalling ? olderIndex(run).map { olderTimes[$0] } : olderAt[run]) ?? Int.min
            return (at, at)
        }
        /// `span` of the run of `p`, a point of the series: where the older runs fall in order, an
        /// older point is its run.
        func span(of p: Point, _ runs: [ReadingRun]) -> (first: Int, last: Int) {
            if p.run < 0, olderFalling { return (p.at, p.at) }
            return span(p.run, runs)
        }

        /// `isUsable(run:)` of the run of `p`, a point of the series.
        func isUsable(_ p: Point) -> Bool {
            p.run < 0 && olderFalling ? p.isUsable : isUsable(run: p.run)
        }

        /// An older reading's time, by its negative run index, where `olderFalling` is false.
        let olderAt: [Int: Int]
        /// The periods between resets, as ranges of `withPercent`.
        let periods: [Range<Int>]
        /// Each run-out's first point.
        let runOuts: [Point]
        /// Each tight window's first proven reading.
        let tightEvents: [Int]

        static func step(id: PlanCheckLimit, from a: Point, to b: Point) -> Step {
            guard let p = a.percent, let q = b.percent else { return .unknown }
            if a.run == b.run { return .rise }
            if b.at < a.at { return .unknown }
            if b.opensWindow { return .reset }
            let relation = StopReader.relation(
                slot: id.isMonthly ? "monthly" : (id.slot ?? "primary"), laterSeconds: id.seconds,
                old: a.reset, new: b.reset, at: b.at)
            if relation == .new { return .reset }
            if p - q >= PlanCheckRules.resetFallPoints { return .reset }
            if q < p { return .correction }
            return .rise
        }

        /// Each run-out's first point: a full meter stays one event until a reset, or a reading
        /// below 100 % that is not a correction, whatever its slot and also without a reset time.
        /// A reading unchanged after a correction is still the corrected one, so 100, 99, 99, 100
        /// is one event; a rise below 100 % is a reading of its own. A full reading taken after
        /// its own reset is no run-out, whatever the live state judged within its tolerance: it
        /// neither starts an event nor ends one.
        static func runOuts(_ withPercent: [Point], kinds: [Step?]) -> [Point] {
            var events: [Point] = []
            var ongoing = false
            var corrected = false
            eachIndex(withPercent.count) { i in
                let p = withPercent[i]
                let kind = kinds[i]
                if kind == .reset || kind == .unknown { ongoing = false }
                if p.spent, !p.isUsable { return }
                if p.spent {
                    if !ongoing { events.append(p) }
                    ongoing = true
                    corrected = false
                } else if kind == .correction {
                    corrected = ongoing
                } else if corrected, kind == .rise, p.percent == withPercent[i - 1].percent {
                    return
                } else {
                    ongoing = false
                    corrected = false
                }
            }
            return events
        }

        static func periods(kinds: [Step?], count: Int) -> [Range<Int>] {
            var out: [Range<Int>] = []
            var start = 0
            eachIndex(kinds.count) { i in
                guard i > 0, kinds[i] == .reset || kinds[i] == .unknown else { return }
                out.append(start..<i)
                start = i
            }
            if start < count { out.append(start..<count) }
            return out
        }

        /// Tight, proven: the first usable reading of a window at 90 % or more with more than a
        /// day to go. Once for each window.
        static func tightEvents(_ withPercent: [Point], periods: [Range<Int>]) -> [Int] {
            var out: [Int] = []
            eachIndex(periods.count) { k in
                var i = periods[k].lowerBound
                while i < periods[k].upperBound {
                    let p = withPercent[i]
                    i += 1
                    guard p.isUsable, let percent = p.percent, let reset = p.reset,
                          percent >= PlanCheckRules.tightPercent,
                          reset - p.at > PlanCheckRules.dayToGoSeconds else { continue }
                    out.append(p.at)
                    break
                }
            }
            return out
        }

        /// Possibly tight: a run that began with over a day to go and ended at 90 % or more. Not
        /// in a window already proven tight: that window is one event, marking the week it began.
        func possiblyTightRuns(runs: [ReadingRun]) -> [Int] {
            guard id.isWeekly else { return [] }
            var covered = Set<Int>()
            for range in periods
            where withPercent[range].contains(where: { tightEvents.contains($0.at) }) {
                covered.formUnion(withPercent[range].map(\.run))
            }
            var out: [Int] = []
            var byRun: [Int: [Point]] = [:]
            for p in points { byRun[p.run, default: []].append(p) }
            for (run, ends) in byRun where !covered.contains(run) {
                guard let first = ends.first, let last = ends.last, first.isUsable,
                      let reset = first.reset, reset - first.at > PlanCheckRules.dayToGoSeconds,
                      (last.percent ?? 0) >= PlanCheckRules.tightPercent else { continue }
                out.append(span(run, runs).first)
            }
            return out.sorted()
        }

        /// The reset into `withPercent[i]` began a period from zero on its own evidence: a usable
        /// reading of 0 %, or a usable reading before it whose deadline had passed (a renewal).
        func renewsOrZero(_ i: Int) -> Bool { low.renewsOrZero(i) }

        /// The use from the reset at `index` to its old deadline, added up period by period through
        /// every later reset before that deadline, each rise once. Proven: in each period the highest
        /// usable reading by the deadline less its base, which is zero where the refill is proven
        /// (`refills`) and otherwise the period's first usable reading. The most it could have been:
        /// each period's highest percent of the runs that began by then and have a usable point.
        /// The crossing: the first usable reading at which `from` and the proven use since reached
        /// 100 %, only when `from` was below it, with the usable reading before.
        func useAfter(index: Int, until deadline: Int, from: Double, runs: [ReadingRun],
                      refills: Set<Int>) -> (low: Double, high: Double, crossing: Crossing?) {
            var low = 0.0
            var high = 0.0
            var base: Double? = refills.contains(index) ? 0 : nil
            var top: Double?
            var highTop: Double?
            var crossing: Crossing?
            var previous = withPercent[index - 1].at
            func close() {
                if let top, let base { low += max(0, top - base) }
                high += highTop ?? 0
            }
            for j in index..<withPercent.count {
                let p = withPercent[j]
                guard span(of: p, runs).first <= deadline else { break }
                if j > index, kinds[j] == .reset || kinds[j] == .unknown {
                    close()
                    base = kinds[j] == .reset && refills.contains(j) ? 0 : nil
                    top = nil
                    highTop = nil
                }
                guard let percent = p.percent else { continue }
                if isUsable(p) { highTop = max(highTop ?? percent, percent) }
                guard p.isUsable, p.at <= deadline else { continue }
                if base == nil { base = percent }
                top = max(top ?? percent, percent)
                if crossing == nil, from < PlanCheckRules.fullPercent, let top, let base,
                   from + low + max(0, top - base) >= PlanCheckRules.fullPercent {
                    crossing = Crossing(after: previous, by: p.at)
                }
                previous = p.at
            }
            close()
            return (low, high, crossing)
        }

        // MARK: One week

        /// `deniedEnds`: Codex window ends the developer said the provider made, of any limit of
        /// the account; nothing in their window is pressure, a model's reading included.
        func week(_ week: Week, runs: [ReadingRun], now: Int, early: [EarlyReset],
                  possiblyTightRuns: [Int], weekly: Series?, deniedEnds: [EarlyReset] = []) -> LimitWeek {
            let s = week.readsFrom
            let e = week.end
            let inside = week.holds
            let touches = { [self] (p: Point) in
                let (first, last) = span(of: p, runs)
                return first < e && last >= s && isUsable(p)
            }

            let lowSum = low.lowSum(week, early: early)

            // The high sum: for each reset period that touches the week, its highest percent less
            // the last point before the week's start, plus every correction. A run or a step
            // that crosses an edge counts whole: at the far end, the first point after it, whose
            // rise may all lie inside, also when a reset lies in the step; but not where the old
            // window's deadline is the week's end, so the new window began after it.
            var highSum = 0.0
            var highPeak: Double?
            let firstAfter: Int? = ordered
                ? { let i = Self.first(percentTimes, atOrAfter: e); return i > 0 && i < withPercent.count ? i : nil }()
                : withPercent.indices.dropFirst().first { i in withPercent[i].at >= e && withPercent[i - 1].at < e }
            // Nor where the first point after is another window's first: the window before ended
            // without it.
            let beyond = firstAfter.flatMap { i -> Int? in
                guard kinds[i] == .reset else { return i }
                if withPercent[i].opensWindow { return nil }
                guard let deadline = withPercent[i - 1].reset,
                      abs(deadline - e) <= StopReader.tolerance else { return i }
                return nil
            }
            // Only these points can touch the week; each period takes its own, in order, and a
            // period with none adds nothing.
            let candidates = touching(from: s, to: e)
            let beforeStart = ordered ? Self.first(percentTimes, atOrAfter: s) : 0
            var next = 0
            var periodsHere: [Int] = []
            eachIndex(candidates.count) { k in
                let i = candidates[k]
                if touches(withPercent[i]), periodsHere.last != periodOf[i] { periodsHere.append(periodOf[i]) }
            }
            if let beyond, !periodsHere.contains(periodOf[beyond]) {
                periodsHere.append(periodOf[beyond])
                periodsHere.sort()
            }
            for k in periodsHere {
                let range = periods[k]
                // The highest percent of the points that touch the week, and the first after it.
                var highest: Double?
                func take(_ p: Point) {
                    if let percent = p.percent { highest = max(highest ?? percent, percent) }
                }
                while next < candidates.count, candidates[next] < range.lowerBound { next += 1 }
                while next < candidates.count, candidates[next] < range.upperBound {
                    let i = candidates[next]
                    next += 1
                    if touches(withPercent[i]) { take(withPercent[i]) }
                }
                if let beyond, range.contains(beyond) { take(withPercent[beyond]) }
                guard let top = highest else { continue }
                // The last point before the week: one taken at its first second is inside it.
                let baseline: Double
                if ordered {
                    let j = min(range.upperBound, beforeStart) - 1
                    baseline = j >= range.lowerBound ? withPercent[j].percent ?? 0 : 0
                } else {
                    baseline = withPercent[range].last { $0.at < s }?.percent ?? 0
                }
                highSum += max(0, top - baseline)
                highPeak = max(highPeak ?? top, top)
            }
            eachIndex(candidates.count) { k in
                let i = candidates[k]
                guard i > 0, kinds[i] == .correction else { return }
                let a = withPercent[i - 1]
                let b = withPercent[i]
                if touches(b) || inside(b.at), let p = a.percent, let q = b.percent {
                    highSum += p - q
                }
            }

            // The usable points inside the week: whether there are any, and their highest percent.
            var isRead = false
            var highestUsable: Double?
            func use(_ p: Point) {
                isRead = true
                if let percent = p.percent { highestUsable = max(highestUsable ?? percent, percent) }
            }
            if ordered {
                let low = Self.first(usableTimes, atOrAfter: s)
                let high = max(low, Self.first(usableTimes, atOrAfter: e))
                eachIndex(high - low) { k in use(usablePoints[low + k]) }
            } else {
                for p in points where p.isUsable && inside(p.at) { use(p) }
            }

            // Marks: one event marks one week, the one where it began.
            let runOutCount = runOuts.filter { inside($0.at) }.count
            let ownEarly = early.filter { inside($0.markAt) }
            let provenRescues = ownEarly.filter { $0.rescue == .proven }
            // A Codex window whose early end the developer said the provider made: nothing in it
            // is pressure (ruling 23c), so no tight reading either, on any limit of the account.
            let providerEnded = (ownEarly + deniedEnds).contains {
                $0.windowEnd?.answer == .denied && inside($0.markAt)
            }
            var mark: Mark?
            if runOutCount > 0 {
                mark = .ranOut
            } else if !provenRescues.isEmpty {
                mark = .rescued
            } else if id.isWeekly, !providerEnded,
                      tightEvents.contains(where: inside) || lowSum > PlanCheckRules.fullPercent {
                mark = .tight
            }
            let tightEvent = id.isWeekly && !providerEnded
                ? tightEvents.first(where: inside).flatMap { at in
                    guard ordered else { return withPercent.first { $0.at == at } }
                    let j = Self.first(percentTimes, atOrAfter: at)
                    return j < withPercent.count && percentTimes[j] == at ? withPercent[j] : nil
                }
                : nil
            let possiblyTight = id.isWeekly && !providerEnded
                && (possiblyTightRuns.contains(where: inside)
                    || highSum > PlanCheckRules.fullPercent)
            let possiblyRescued = ownEarly.contains { $0.rescue == .possible }

            let gaps = id.isLong
                ? longGaps(week: week, now: now)
                : idleGaps(week: week, weekly: weekly)
            return LimitWeek(
                week: week, mark: mark, possiblyTight: possiblyTight,
                possiblyRescued: possiblyRescued, hits: runOutCount + provenRescues.count,
                runOuts: runOutCount,
                rescueUsedAt: provenRescues.first.map { $0.windowEnd?.percent ?? $0.usedAt },
                tightAt: tightEvent?.at, tightPercent: tightEvent?.percent,
                highestUsable: highestUsable, highPeak: highPeak, lowSum: lowSum, highSum: highSum,
                isRead: isRead, isWatched: isRead && gaps.allSatisfy(\.isWatched), gaps: gaps)
        }

        /// The week's proven use, from its own points: what `week` gives as `lowSum`, and nil
        /// where no usable point lies in the week (`isRead` false).
        func provenUse(_ week: Week, early: [EarlyReset]) -> Double? { low.provenUse(week, early: early) }

        /// A limit longer than a day: a usable reading at most 12 hours before each reset in the
        /// week and before its end. The actual gap is kept for each.
        func longGaps(week: Week, now: Int) -> [Gap] {
            let end = min(week.end, now)
            var deadlines: [Int] = []
            // A reset on the week's start ends the window before it: it is that week's end gap.
            // A Codex week is one account window: the account limits' only deadline in it is its
            // own end, and the old deadline of a window cut short bounds nothing. A model keeps its
            // own deadlines inside it, except one its own earlier reset superseded: the last
            // reading before it already showed another window.
            let own = week.scheduledEnd == nil || !id.isAccount
            let fromReset = Self.first(resetTimes, atOrAfter: week.start + StopReader.tolerance + 1)
            for reset in resetTimes[fromReset...]
            where own && reset > week.start + StopReader.tolerance && reset < end {
                if let last = deadlines.last, reset - last <= StopReader.tolerance { continue }
                if week.scheduledEnd != nil,
                   let before = lastPoint(points, times: pointTimes, before: reset - StopReader.tolerance,
                                     where: { $0.reset != nil }),
                   let shown = before.reset, abs(shown - reset) > StopReader.tolerance { continue }
                deadlines.append(reset)
            }
            var gaps: [Gap] = []
            // Before a reset, only a reading of the window that ends there: one taken at the
            // deadline in the next window says nothing about the old window's last hours. Before
            // the end, only a reading inside the week: a poll at a Claude week's reset is the next
            // week's.
            func gap(_ kind: Gap.Before, _ at: Int) -> Gap {
                let last = lastPoint(usablePoints, times: usableTimes, before: at + 1) { p in
                    kind == .end ? p.at < week.end
                        : p.reset.map { abs($0 - at) <= StopReader.tolerance } ?? true
                }
                let seconds = last.map { at - $0.at }
                return Gap(kind: kind, at: at, seconds: seconds,
                           isWatched: seconds.map { $0 <= PlanCheckRules.watchedResetSeconds } ?? false)
            }
            for deadline in deadlines { gaps.append(gap(.reset, deadline)) }
            // Each early fall of the series itself, older readings included: the time between
            // the two readings that bracket it.
            for i in percentRange(from: week.start, to: end) where i > 0 && kinds[i] == .reset {
                let a = withPercent[i - 1]
                let b = withPercent[i]
                guard let deadline = a.reset, b.at < deadline - StopReader.tolerance,
                      b.at >= week.start, b.at < end else { continue }
                gaps.append(Gap(kind: .reset, at: b.at, seconds: b.at - a.at,
                                isWatched: b.at - a.at <= PlanCheckRules.watchedResetSeconds))
            }
            gaps.sort { $0.at < $1.at }
            gaps.append(gap(.end, end))
            return gaps
        }

        /// A 5-hour limit: each gap of 5 hours or more between its usable readings, from the
        /// week's start to its end, needs a weekly reading on both sides, in the same window, with
        /// an equal percent. With no weekly limit, such a gap leaves the week unwatched.
        func idleGaps(week: Week, weekly: Series?) -> [Gap] {
            let times = usableTimes
            let edges: [Int]
            if ordered {
                let afterStart = Self.first(times, atOrAfter: week.start + 1)
                let atEnd = max(afterStart, Self.first(times, atOrAfter: week.end))
                edges = [afterStart > 0 ? times[afterStart - 1] : week.start] + times[afterStart..<atEnd]
                    + [atEnd < times.count ? times[atEnd] : week.end]
            } else {
                let before = times.last { $0 <= week.start } ?? week.start
                let after = times.first { $0 >= week.end } ?? week.end
                edges = [before] + times.filter { $0 > week.start && $0 < week.end } + [after]
            }
            var gaps: [Gap] = []
            for (t1, t2) in zip(edges, edges.dropFirst()) where t2 - t1 >= PlanCheckRules.fiveHourGapSeconds {
                if weekly?.provesIdle(from: t1, to: t2) == true { continue }
                gaps.append(Gap(kind: .unprovenIdle, at: t2, seconds: t2 - t1, isWatched: false))
            }
            return gaps
        }

        /// A usable reading at or before `from` and one at or after `to`, in the same window, with
        /// an equal percent: nothing was used between.
        func provesIdle(from: Int, to: Int) -> Bool {
            let i: Int?, j: Int?
            if ordered {
                let upTo = Self.first(percentTimes, atOrAfter: from + 1)
                i = withPercent[..<upTo].lastIndex(where: \.isUsable)
                j = withPercent[Self.first(percentTimes, atOrAfter: to)...].firstIndex(where: \.isUsable)
            } else {
                i = withPercent.lastIndex(where: { $0.isUsable && $0.at <= from })
                j = withPercent.firstIndex(where: { $0.isUsable && $0.at >= to })
            }
            guard let i, let j, i < j else { return false }
            let a = withPercent[i]
            let b = withPercent[j]
            guard a.percent == b.percent else { return false }
            if kinds[(i + 1)...j].contains(where: { $0 != .rise }) { return false }
            guard let r1 = a.reset, let r2 = b.reset else { return false }
            return abs(r1 - r2) <= StopReader.tolerance
        }
    }
}

/// Calls `body` with each index below `count`, in order. The passes over thousands of older
/// readings go through it: a loop without an iterator stays quick in a Debug build too.
func eachIndex(_ count: Int, _ body: (Int) -> Void) {
    var i = 0
    while i < count {
        body(i)
        i += 1
    }
}
