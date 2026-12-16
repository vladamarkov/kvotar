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

        /// A percent was read and its deadline had not passed.
        public var isUsable: Bool {
            guard percent != nil else { return false }
            guard let reset else { return true }
            return at <= reset
        }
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

    /// A week: `[start, end)`, unix seconds. Weeks counted back from the time of asking end one
    /// second after it, so a reading taken at that second counts, in the newest week.
    public struct Week: Sendable, Equatable, Hashable {
        public let start: Int
        public let end: Int
        /// A Claude week still running at the time of asking.
        public let isOpen: Bool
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
        /// The limit's points, in run order.
        public let points: [Point]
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

    /// A reset whose first reading after came before the old deadline.
    public struct EarlyReset: Sendable, Equatable {
        public let limit: PlanCheckLimit
        /// Every limit that fell between the same two readings.
        public let fellWith: [PlanCheckLimit]
        /// Unix seconds: the last reading before and the first after.
        public let before: Int
        public let at: Int
        public let oldDeadline: Int
        /// The percent at the last reading before.
        public let usedAt: Double
        /// The use from the reset to the old deadline: proven, and the most it could have been.
        public let afterLow: Double
        public let afterHigh: Double
        public let savedReset: SavedResetUse
        /// Weekly limits only.
        public let rescue: Rescue?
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

    public func limit(_ id: PlanCheckLimit) -> Limit? { limits.first { $0.id == id } }

    /// The account weeks a rule may count: complete, seven full days on the counted plan.
    public func countedWeeks(record: PlanOnRecord, asOf: Date) -> [Week] {
        let now = Int(asOf.timeIntervalSince1970)
        guard let start = record.countingStart else { return [] }
        return accountWeeks.filter { week in
            guard !week.isOpen, week.end <= now + 1, week.start >= start else { return false }
            if let pending = record.pending, week.end > pending.since { return false }
            return true
        }
    }

    /// Rule 8's weeks: counted weeks in which every account limit on record was watched, and at
    /// least one was read. No limit read means not watched.
    public func watchedWeeks(record: PlanOnRecord, asOf: Date) -> [Week] {
        let ids = record.accountLimits
        guard !ids.isEmpty else { return [] }
        return countedWeeks(record: record, asOf: asOf).filter { week in
            ids.allSatisfy { id in
                limit(id)?.onAccountWeeks.first { $0.week == week }?.isWatched == true
            }
        }
    }

    /// Complete weeks (and a Claude week still open) going back this far.
    public static let weeksRead = 13

    // MARK: - Reading

    public static func read(runs: [ReadingRun], record: PlanOnRecord, table: PlanTable?,
                            tool: Tool, asOf: Date) -> LimitWeeks {
        let now = Int(asOf.timeIntervalSince1970)
        var order: [PlanCheckLimit] = []
        var pointsOf: [PlanCheckLimit: [Point]] = [:]
        for (index, run) in runs.enumerated()
        where run.firstAt <= now && record.counts(run.firstAt) {
            var here = Set<PlanCheckLimit>()
            for limit in run.limits {
                let id = PlanCheckLimit(limit)
                guard here.insert(id).inserted else { continue }
                if pointsOf[id] == nil { order.append(id) }
                pointsOf[id, default: []].append(Point(
                    at: run.firstAt, percent: limit.first.percent, reset: limit.first.reset,
                    spent: limit.spent, run: index))
                if run.lastAt != run.firstAt {
                    pointsOf[id, default: []].append(Point(
                        at: run.lastAt, percent: limit.last.percent, reset: limit.last.reset,
                        spent: limit.spent, run: index))
                }
            }
        }
        let series = Dictionary(uniqueKeysWithValues: order.map {
            ($0, Series(id: $0, points: pointsOf[$0] ?? []))
        })
        let weeklyAccount = order.first { $0.isAccount && $0.isWeekly }
        let accountWeeks = grid(series: weeklyAccount.flatMap { series[$0] }, tool: tool, now: now)
        let weeklySeries = weeklyAccount.flatMap { series[$0] }

        let early = earlyResets(series: series, order: order, runs: runs, record: record,
                                table: table)
        let build = { (id: PlanCheckLimit, s: Series) -> Limit in
            let own = id.isWeekly && tool == .claude ? grid(series: s, tool: tool, now: now)
                : accountWeeks
            let ownEarly = early.filter { $0.limit == id }
            let possible = s.possiblyTightRuns(runs: runs)
            let cut = { (grid: [Week]) in
                grid.map { week in
                    s.week(week, runs: runs, now: now, early: ownEarly, possiblyTightRuns: possible,
                           weekly: id.isLong ? nil : weeklySeries)
                }
            }
            let weeks = cut(own)
            return Limit(id: id, weeks: weeks,
                         onAccountWeeks: own == accountWeeks ? weeks : cut(accountWeeks),
                         runOutPoints: s.runOuts, points: s.points)
        }
        let limits = order.sorted().map { build($0, series[$0]!) }
        let counting = limits.compactMap { limit -> Limit? in
            guard !limit.id.isAccount else { return nil }
            let own = limit.points.filter { record.counts(runs[$0.run].firstAt, limit: limit.id) }
            if own.count == limit.points.count { return limit }
            return own.isEmpty ? nil : build(limit.id, Series(id: limit.id, points: own))
        }
        return LimitWeeks(limits: limits, counting: counting, earlyResets: early,
                          accountWeeks: accountWeeks)
    }

    /// Claude's provider weeks for a weekly limit: its last known reset, moved on by 7 days past
    /// any missed weeks, gives the week still open; the rest go back from it. Without one, and on
    /// Codex, 7-day stretches back from the time of asking.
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
                            table: PlanTable?) -> [EarlyReset] {
        // Every reset step, by the two runs it lies between.
        struct Fall { let id: PlanCheckLimit; let a: Point; let b: Point; let index: Int }
        var byPair: [[Int]: [Fall]] = [:]
        var pairs: [[Int]] = []
        for id in order {
            guard let s = series[id] else { continue }
            for (i, kind) in s.kinds.enumerated() where kind == .reset {
                let pair = [s.withPercent[i - 1].run, s.withPercent[i].run]
                if byPair[pair] == nil { pairs.append(pair) }
                byPair[pair, default: []].append(
                    Fall(id: id, a: s.withPercent[i - 1], b: s.withPercent[i], index: i))
            }
        }
        var out: [EarlyReset] = []
        for pair in pairs {
            let falls = byPair[pair] ?? []
            let fell = falls.map(\.id).sorted()
            let use = savedResetUse(runs: runs, a: pair[0], b: pair[1], fell: fell,
                                    record: record, table: table)
            for fall in falls {
                guard let deadline = fall.a.reset, let before = fall.a.percent,
                      fall.b.at < deadline - StopReader.tolerance,
                      let s = series[fall.id] else { continue }
                let (low, high) = s.useAfter(index: fall.index, until: deadline, runs: runs)
                var rescue: Rescue?
                if fall.id.isWeekly, use != .ruledOut {
                    let full = PlanCheckRules.fullPercent
                    let provenTest = before >= PlanCheckRules.tightPercent || before + low > full
                    let possibleTest = before >= PlanCheckRules.tightPercent || before + high > full
                    if use == .proven && provenTest {
                        rescue = .proven
                    } else if provenTest || possibleTest {
                        rescue = .possible
                    }
                }
                out.append(EarlyReset(
                    limit: fall.id, fellWith: fell, before: fall.a.at, at: fall.b.at,
                    oldDeadline: deadline, usedAt: before, afterLow: low, afterHigh: high,
                    savedReset: use, rescue: rescue))
            }
        }
        return out.sorted { ($0.at, $0.limit) < ($1.at, $1.limit) }
    }

    /// `A saved reset was used`: neighbouring runs at most 10 minutes apart, the clock not back; a
    /// lower count after; both ends dated at those readings; and before it a complete list whose
    /// earliest expiry is after the second reading, or none. Every limit that fell covered: the
    /// weekly limit alone, or the set the plan table states for the plan. A model never is, and
    /// a 5-hour fall without the weekly claims nothing.
    static func savedResetUse(runs: [ReadingRun], a: Int, b: Int, fell: [PlanCheckLimit],
                              record: PlanOnRecord, table: PlanTable?) -> SavedResetUse {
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

    // MARK: - One limit's readings

    struct Series {
        let id: PlanCheckLimit
        let points: [Point]
        /// The points with a percent, and the step into each (nil for the first).
        let withPercent: [Point]
        let kinds: [Step?]

        init(id: PlanCheckLimit, points: [Point]) {
            self.id = id
            self.points = points
            withPercent = points.filter { $0.percent != nil }
            var kinds: [Step?] = []
            for (i, b) in withPercent.enumerated() {
                guard i > 0 else { kinds.append(nil); continue }
                kinds.append(Self.step(id: id, from: withPercent[i - 1], to: b))
            }
            self.kinds = kinds
            usable = Set(points.filter(\.isUsable).map(\.run))
            periods = Self.periods(kinds: kinds, count: withPercent.count)
            runOuts = Self.runOuts(withPercent, kinds: kinds)
            tightEvents = id.isWeekly ? Self.tightEvents(withPercent, periods: periods) : []
        }

        /// Runs in which this limit has a usable point.
        let usable: Set<Int>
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
            for (i, p) in withPercent.enumerated() {
                let kind = kinds[i]
                if kind == .reset || kind == .unknown { ongoing = false }
                if p.spent, !p.isUsable { continue }
                if p.spent {
                    if !ongoing { events.append(p) }
                    ongoing = true
                    corrected = false
                } else if kind == .correction {
                    corrected = ongoing
                } else if corrected, kind == .rise, p.percent == withPercent[i - 1].percent {
                    continue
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
            for (i, kind) in kinds.enumerated() where i > 0 && (kind == .reset || kind == .unknown) {
                out.append(start..<i)
                start = i
            }
            if start < count { out.append(start..<count) }
            return out
        }

        /// Tight, proven: the first usable reading of a window at 90 % or more with more than a
        /// day to go. Once for each window.
        static func tightEvents(_ withPercent: [Point], periods: [Range<Int>]) -> [Int] {
            periods.compactMap { range in
                withPercent[range].first { p in
                    guard p.isUsable, let percent = p.percent, let reset = p.reset else { return false }
                    return percent >= PlanCheckRules.tightPercent
                        && reset - p.at > PlanCheckRules.dayToGoSeconds
                }?.at
            }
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
                out.append(runs[run].firstAt)
            }
            return out.sorted()
        }

        /// The use from a reset to the old deadline, in the reset's own period: proven (usable
        /// readings at or before the deadline) and the most it could have been (the last percent of
        /// every run that began by then and has a usable point).
        func useAfter(index: Int, until deadline: Int, runs: [ReadingRun]) -> (Double, Double) {
            let range = periods.first { $0.contains(index) } ?? index..<(index + 1)
            var low = 0.0
            var high = 0.0
            for p in withPercent[range] {
                guard let percent = p.percent else { continue }
                if p.isUsable, p.at <= deadline { low = max(low, percent) }
                if runs[p.run].firstAt <= deadline, usable.contains(p.run) { high = max(high, percent) }
            }
            return (low, high)
        }

        // MARK: One week

        func week(_ week: Week, runs: [ReadingRun], now: Int, early: [EarlyReset],
                  possiblyTightRuns: [Int], weekly: Series?) -> LimitWeek {
            let s = week.start
            let e = week.end
            let inside = { (t: Int) in t >= s && t < e }
            let touches = { (run: Int) in
                runs[run].firstAt < e && runs[run].lastAt >= s && usable.contains(run)
            }

            // The low sum: rises between usable points inside the week; after a reset the first
            // point from zero; after a correction it waits until the old figure is passed. A step
            // that crosses an edge adds nothing, also when a reset lies in it.
            var lowSum = 0.0
            var waitAbove: Double?
            for i in withPercent.indices.dropFirst() {
                let a = withPercent[i - 1]
                let b = withPercent[i]
                guard a.at >= s, b.at < e, let p = a.percent, let q = b.percent else {
                    waitAbove = nil
                    continue
                }
                switch kinds[i] {
                case .rise?:
                    guard a.isUsable, b.isUsable else { continue }
                    let from = max(p, waitAbove ?? p)
                    if q > from { lowSum += q - from }
                    if let w = waitAbove, q >= w { waitAbove = nil }
                case .reset?:
                    if b.isUsable { lowSum += q }
                    waitAbove = nil
                case .correction?:
                    waitAbove = max(waitAbove ?? p, p)
                case .unknown?, nil:
                    waitAbove = nil
                }
            }

            // The high sum: for each reset period that touches the week, its highest percent less
            // the last point at or before the week's start, plus every correction. A run or a step
            // that crosses an edge counts whole: at the far end, the first point after it, whose
            // rise may all lie inside, also when a reset lies in the step; but not where the old
            // window's deadline is the week's end, so the new window began after it.
            var highSum = 0.0
            var highPeak: Double?
            let beyond = withPercent.indices.dropFirst().first { i in
                withPercent[i].at >= e && withPercent[i - 1].at < e
            }.flatMap { i -> Int? in
                guard kinds[i] == .reset, let deadline = withPercent[i - 1].reset,
                      abs(deadline - e) <= StopReader.tolerance else { return i }
                return nil
            }
            for range in periods {
                let period = withPercent[range]
                let relevant = period.filter { touches($0.run) }
                    + (beyond.map { range.contains($0) ? [withPercent[$0]] : [] } ?? [])
                guard let top = relevant.compactMap(\.percent).max() else { continue }
                let baseline = period.last { $0.at <= s }?.percent ?? 0
                highSum += max(0, top - baseline)
                highPeak = max(highPeak ?? top, top)
            }
            for i in withPercent.indices.dropFirst() where kinds[i] == .correction {
                let a = withPercent[i - 1]
                let b = withPercent[i]
                if touches(b.run) || inside(b.at), let p = a.percent, let q = b.percent {
                    highSum += p - q
                }
            }

            let usableInside = points.filter { $0.isUsable && inside($0.at) }
            let highestUsable = usableInside.compactMap(\.percent).max()

            // Marks: one event marks one week, the one where it began.
            let runOutCount = runOuts.filter { inside($0.at) }.count
            let ownEarly = early.filter { inside($0.at) }
            let provenRescues = ownEarly.filter { $0.rescue == .proven }
            var mark: Mark?
            if runOutCount > 0 {
                mark = .ranOut
            } else if !provenRescues.isEmpty {
                mark = .rescued
            } else if id.isWeekly,
                      tightEvents.contains(where: inside) || lowSum > PlanCheckRules.fullPercent {
                mark = .tight
            }
            let tightEvent = id.isWeekly
                ? tightEvents.first(where: inside).flatMap { at in withPercent.first { $0.at == at } }
                : nil
            let possiblyTight = id.isWeekly
                && (possiblyTightRuns.contains(where: inside)
                    || highSum > PlanCheckRules.fullPercent)
            let possiblyRescued = ownEarly.contains { $0.rescue == .possible }

            let gaps = id.isLong
                ? longGaps(week: week, now: now, early: early)
                : idleGaps(week: week, weekly: weekly)
            let isRead = !usableInside.isEmpty
            return LimitWeek(
                week: week, mark: mark, possiblyTight: possiblyTight,
                possiblyRescued: possiblyRescued, hits: runOutCount + provenRescues.count,
                runOuts: runOutCount, rescueUsedAt: provenRescues.first?.usedAt,
                tightAt: tightEvent?.at, tightPercent: tightEvent?.percent,
                highestUsable: highestUsable, highPeak: highPeak, lowSum: lowSum, highSum: highSum,
                isRead: isRead, isWatched: isRead && gaps.allSatisfy(\.isWatched), gaps: gaps)
        }

        /// A limit longer than a day: a usable reading at most 12 hours before each reset in the
        /// week and before its end. The actual gap is kept for each.
        func longGaps(week: Week, now: Int, early: [EarlyReset]) -> [Gap] {
            let end = min(week.end, now)
            var deadlines: [Int] = []
            // A reset on the week's start ends the window before it: it is that week's end gap.
        for reset in Set(points.compactMap(\.reset)).sorted()
            where reset > week.start + StopReader.tolerance && reset < end {
                if let last = deadlines.last, reset - last <= StopReader.tolerance { continue }
                deadlines.append(reset)
            }
            var gaps: [Gap] = []
            let usable = points.filter(\.isUsable)
            // Before a reset, only a reading of the window that ends there: one taken at the
            // deadline in the next window says nothing about the old window's last hours. Before
            // the end, only a reading inside the week: a poll at a Claude week's reset is the next
            // week's.
            func gap(_ kind: Gap.Before, _ at: Int) -> Gap {
                let last = usable.last { p in
                    p.at <= at && (kind == .end ? p.at < week.end
                        : p.reset.map { abs($0 - at) <= StopReader.tolerance } ?? true)
                }
                let seconds = last.map { at - $0.at }
                return Gap(kind: kind, at: at, seconds: seconds,
                           isWatched: seconds.map { $0 <= PlanCheckRules.watchedResetSeconds } ?? false)
            }
            for deadline in deadlines { gaps.append(gap(.reset, deadline)) }
            for reset in early where reset.at >= week.start && reset.at < end {
                gaps.append(Gap(kind: .reset, at: reset.at, seconds: reset.at - reset.before,
                                isWatched: reset.at - reset.before <= PlanCheckRules.watchedResetSeconds))
            }
            gaps.sort { $0.at < $1.at }
            gaps.append(gap(.end, end))
            return gaps
        }

        /// A 5-hour limit: each gap of 5 hours or more between its usable readings, from the
        /// week's start to its end, needs a weekly reading on both sides, in the same window, with
        /// an equal percent. With no weekly limit, such a gap leaves the week unwatched.
        func idleGaps(week: Week, weekly: Series?) -> [Gap] {
            let times = points.filter(\.isUsable).map(\.at)
            let before = times.last { $0 <= week.start } ?? week.start
            let after = times.first { $0 >= week.end } ?? week.end
            let edges = [before] + times.filter { $0 > week.start && $0 < week.end } + [after]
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
            guard let i = withPercent.lastIndex(where: { $0.isUsable && $0.at <= from }),
                  let j = withPercent.firstIndex(where: { $0.isUsable && $0.at >= to }),
                  i < j else { return false }
            let a = withPercent[i]
            let b = withPercent[j]
            guard a.percent == b.percent else { return false }
            if kinds[(i + 1)...j].contains(where: { $0 != .rise }) { return false }
            guard let r1 = a.reset, let r2 = b.reset else { return false }
            return abs(r1 - r2) <= StopReader.tolerance
        }
    }
}
