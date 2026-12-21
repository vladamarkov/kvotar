import Foundation

/// Each limit's record, newest first: one row per slot, worked out once for every surface
/// (docs/spec/plan-check-v2.md, "Build one evidence record"). Every limit and week has the same
/// row shape. Five facts stay apart: a reading at 100 % (`hit`), a rescue, use paid by credits,
/// closed access, and what the developer said about their work (`answer`). An earlier reading is
/// a dated fact about its own allowance; without a comparable tier it never fills a gap in the
/// current plan's coverage, and a missing limit is never an unused one.
public struct PlanCheckHistory: Equatable, Sendable {

    /// Why a row has no figure.
    public enum Missing: Equatable, Sendable {
        /// Before any reading of the account, from any source.
        case beforeRecord
        /// Other limits were read in the slot; this one was not reported.
        case notReported
        /// Nothing at all was read in the slot.
        case notRead
    }

    /// One limit in one slot.
    public struct Week: Equatable, Sendable {
        public let limit: PlanCheckLimit
        public let period: LimitWeeks.Week
        /// The highest usable new reading.
        public let observed: Double?
        /// The highest older reading, exact or an hour's highest (`hourly`), of whatever plan:
        /// `earlierClaim` says whose.
        public let earlierPeak: EarlyLook.Older.Reading?
        public let earlierClaim: EarlyLook.Hit.Claim?
        /// The highest older reading counted on the plan now (`Claim.counts`): the highest
        /// eligible one, which an uncertain or another plan's higher reading never hides.
        public let countedPeak: Double?
        /// That reading, with its time and whether it is an hour's highest.
        public let countedReading: EarlyLook.Older.Reading?
        /// Proven use against one allowance, across resets: the lower bound. Nil with no exact
        /// reading of the plan now.
        public let atLeast: Double?
        /// The most it could have been: only where every gap was watched, else unknown (nil).
        public let atMost: Double?
        /// The highest it could have read, on the same terms as `atMost`.
        public let highPeak: Double?
        /// Proven tight on the readings of the plan now: 90 % or more with over a day to go, or a
        /// proven sum over 100 %; and possibly so, on the upper bounds alone.
        public let tight: Bool
        public let possiblyTight: Bool
        /// Watched throughout on the plan now, every account limit on record with it.
        public let covered: Bool
        /// The slot's best run-out on the one timeline of older and new readings, and what it
        /// proves there.
        public let hit: EarlyLook.Hit?
        /// Every run-out that began in the slot, earliest first: another plan's stays as context.
        public let datedHits: [EarlyLook.Hit]
        /// A saved reset proven by the provider kept the limit open: proven use only.
        public let rescued: Bool
        /// A rescue the readings allow but don't prove: it only withholds reassurance.
        public let possiblyRescued: Bool
        /// A weekly run-out in the slot went on with credits throughout.
        public let onCredits: Bool
        /// And credit spending rose while it held (ruling 29 d): `Work went on with usage
        /// credits.`; otherwise only `Usage credits were available.`
        public var creditsSpent = false
        /// Access closed with this limit among the limits at 100 %, on the plan counted now and
        /// not in a disputed hour.
        public let closedAccess: Bool
        /// Access closed so on another plan, or in a disputed hour: a dated fact, kept apart.
        public let earlierClosedAccess: Bool
        /// Why the first such closure isn't counted: never an earlier plan unless one is established.
        public let earlierClosedWhy: PlanOnRecord.Exclusion?
        /// Why there is no figure; nil when there is one.
        public let missing: Missing?
    }

    /// One limit's rows.
    public struct LimitRecord: Equatable, Sendable {
        public let limit: PlanCheckLimit
        public let open: Week?
        /// Newest first, at most twelve.
        public let completed: [Week]
        public var assessment: ArraySlice<Week> { completed.prefix(PlanCheckRules.assessmentWeeks) }
    }

    /// Every limit read, new or older: the account's first, then each model's.
    public let limits: [LimitRecord]
    /// The account weekly limit's rows.
    public let open: Week?
    public let completed: [Week]
    /// What the developer said about their work, never a reading. Set again where the same record
    /// is evaluated with another answer (`PlanCheck.Prepared`).
    public internal(set) var answer: WorkAnswer?
    /// The plan table row assumed for older readings (ruling 13) where anything in the record
    /// rests on one; nil where nothing does.
    public let assumedPlan: String?
    public var assessment: ArraySlice<Week> { completed.prefix(PlanCheckRules.assessmentWeeks) }
    /// The account limits the plan now has, read or not: those on record and on Claude the 5-hour limit unless the plan table says the plan has none. A limit here with
    /// no record is missing, never unused.
    public let applicableLimits: Set<PlanCheckLimit>
    /// Early resets among the older readings of the plan now, each limit on its own: listed in
    /// their week with the same question as a new one. No saved-reset count was read for them.
    public let olderResets: [LimitWeeks.EarlyReset]
    /// Each limit's latest exact older reading counted on the plan now: a limit known only from
    /// older readings still has a latest reading.
    public let latestOlder: [PlanCheckLimit: EarlyLook.Older.Reading]
    /// Completed slots among the latest four whose run-out counts in its period.
    public var recentCountedHits: Int {
        completed.prefix(PlanCheckRules.recentWeeks).filter { $0.hit?.claim.counts == true }.count
    }
    public func record(_ limit: PlanCheckLimit) -> LimitRecord? { limits.first { $0.limit == limit } }

    init(weeks: LimitWeeks, runs: [ReadingRun], account: AccountKey, tool: Tool, plan: PlanOnRecord, asOf: Date,
         older: EarlyLook.Older?, timelines: [PlanCheckLimit: EarlyLook.Timeline], table: PlanTable?,
         stops: [StopReader.Stop], onCredits: [Int], spendingCredits: [Int] = [], answer: WorkAnswer?,
         resetAnswers: [PlanCheckState.ResetAnswer] = [], memo: PlanCheckMemo = PlanCheckMemo(),
         reusing previous: PlanCheckMemo? = nil) {
        let now = Int(asOf.timeIntervalSince1970)
        let first = plan.firstOwnReading
        let cut = plan.settled.map(\.since).max() ?? Int.min
        let own = account.isUnidentified ? nil : older
        let planNow = EarlyLook.planNow(own, record: plan)

        // The older readings, each with its standing, by limit; before the first run only. Taken
        // from the last evaluation where they and what judges them are the same.
        let olderKey = first.flatMap { first in own.map { own in
            PlanCheckMemo.OlderKey(readings: own.readings, words: own.words, first: first,
                                   before: min(first, now + 1), planNow: planNow, cut: cut, tool: tool,
                                   table: table, current: plan.row?.id)
        } }
        let olderReused = olderKey != nil && previous?.older?.key == olderKey
        let analysis = olderReused ? previous!.older!.value
            : Self.olderAnalysis(olderKey, tool: tool, table: table)
        if let olderKey { memo.older = (olderKey, analysis) }
        let olderOf = analysis.olderOf
        latestOlder = analysis.latestOlder
        /// The readings of `list` (in time order) inside `period`.
        func within<T>(_ list: [T], _ period: LimitWeeks.Week, at: (T) -> Int) -> ArraySlice<T> {
            func first(_ t: Int) -> Int {
                var low = 0, high = list.count
                while low < high { let mid = (low + high) / 2; if at(list[mid]) < t { low = mid + 1 } else { high = mid } }
                return low
            }
            return list[first(period.readsFrom)..<first(period.end)]
        }
        // The earliest reading of the account, from any source.
        let earliest = [analysis.earliestOlder, first].compactMap { $0 }.min()

        // Each limit in order: the account's, then the models'; new limits first by key.
        var ids = weeks.limits.map(\.id)
        for id in olderOf.keys.sorted() + [.accountWeekly] where !ids.contains(id) { ids.append(id) }
        ids.sort { ($0.isAccount ? 0 : 1, $0) < ($1.isAccount ? 0 : 1, $1) }

        let olderExact = analysis.olderExact
        let olderSeries = analysis.olderSeries
        var older = olderExact.keys.sorted().flatMap { id in
            LimitWeeks.earlyResets(series: [id: olderSeries[id]!],
                                   order: [id], runs: runs, record: plan, table: table, tool: tool)
        }
        // Codex: a window that ended early before the first run is classified as a new one is,
        // from the older readings of the weekly limit and every model at the last reading before
        // its end, with the developer's answer.
        if tool == .codex, let first {
            older = LimitWeeks.withWindowEnds(
                older, weeks: weeks.accountWeeks.filter { $0.end <= first }, retained: weeks.accountWeeks,
                series: olderSeries,
                order: olderExact.keys.sorted(), runs: runs, record: plan, table: table, answers: resetAnswers)
        }
        olderResets = older
        // Only a window's end counts among older resets: another older drop proves no rescue.
        let olderEnds = older.filter { $0.windowEnd != nil }
        let olderEndsOf = Dictionary(grouping: olderEnds, by: \.limit)
        let newEarlyOf = Dictionary(grouping: weeks.earlyResets, by: \.limit)
        let deniedEnds = olderEnds.filter { $0.windowEnd?.answer == .denied }
        let olderWeekly = olderSeries[.accountWeekly]
        // What older weeks are worked out with besides the older readings: the last evaluation's
        // weeks hold where these are the same. Only what this evaluation asks for is kept again,
        // so a week read to an earlier time is not carried on.
        let endsKey = PlanCheckMemo.EndsKey(ends: olderEndsOf, denied: deniedEnds)
        let keptSlots = olderReused ? previous?.olderSlots ?? [:] : [:]
        let keptWeeks = olderReused && previous?.olderWeeksEnds == endsKey ? previous?.olderWeeks ?? [:] : [:]
        memo.olderWeeksEnds = endsKey
        let accountLimits = plan.accountLimits

        /// One limit's older readings in one slot, read once.
        func olderSlot(_ id: PlanCheckLimit, _ period: LimitWeeks.Week) -> PlanCheckMemo.OlderSlot {
            let key = PlanCheckMemo.Slot(id: id, period: period)
            if let known = memo.olderSlots[key] { return known }
            if let known = keptSlots[key] {
                memo.olderSlots[key] = known
                return known
            }
            var slot = PlanCheckMemo.OlderSlot()
            let here = within(olderOf[id] ?? [], period, at: { $0.reading.at })
            eachIndex(here.count) { k in
                let e = here[here.startIndex + k]
                // As `max(by:)` keeps them: a later one replaces only a strictly lower one.
                if let p = slot.peak {
                    if (p.reading.percent, p.reading.at) < (e.reading.percent, e.reading.at) { slot.peak = e }
                } else {
                    slot.peak = e
                }
                if e.claim.counts {
                    if let c = slot.counted {
                        if (c.percent, -c.at) < (e.reading.percent, -e.reading.at) { slot.counted = e.reading }
                    } else {
                        slot.counted = e.reading
                    }
                }
                if slot.clean, !e.claim.counts || e.reading.hourly { slot.clean = false }
            }
            memo.olderSlots[key] = slot
            return slot
        }
        /// One limit's older week: what its exact readings of the plan now prove, and whether
        /// every reading of it in the slot is one of them.
        func olderWeek(_ id: PlanCheckLimit, _ period: LimitWeeks.Week) -> (week: LimitWeeks.LimitWeek, clean: Bool)? {
            let key = PlanCheckMemo.OlderWeekKey(slot: .init(id: id, period: period), readTo: min(period.end, now))
            if let known = memo.olderWeeks[key] { return known }
            if let known = keptWeeks[key] {
                memo.olderWeeks[key] = known
                return known
            }
            let found: (week: LimitWeeks.LimitWeek, clean: Bool)? = {
                guard let series = olderSeries[id] else { return nil }
                let w = series.week(period, runs: [], now: now, early: olderEndsOf[id] ?? [],
                                    possiblyTightRuns: [],
                                    weekly: id.isLong ? nil : olderWeekly,
                                    deniedEnds: deniedEnds)
                guard w.isRead else { return nil }
                return (w, olderSlot(id, period).clean)
            }()
            memo.olderWeeks[key] = .some(found)
            return found
        }
        /// The proven use of one limit in one slot on its one series, those older readings and its
        /// new points in time order, so a slot's proven use is added up once across the change of
        /// source; nil with no older reading.
        func provenUse(_ id: PlanCheckLimit, _ period: LimitWeeks.Week) -> Double? {
            guard let exact = olderExact[id] else { return nil }
            let points = weeks.limit(id)?.points ?? []
            if memo.combined[id] == nil {
                if olderReused, let kept = previous?.combined[id], kept.points == points {
                    memo.combined[id] = kept
                } else {
                    // The older series' line and the new points after it: what a series of them
                    // all gives, without reading the older readings again.
                    let line = olderSeries[id]?.low.appending(points)
                        ?? LimitWeeks.Series(id: id, points: exact + points).low
                    memo.combined[id] = (points, line)
                }
            }
            let key = PlanCheckMemo.Slot(id: id, period: period)
            let early = newEarlyOf[id] ?? []
            if let known = memo.provenUse[key], known.early == early { return known.value }
            if olderReused, let kept = previous?.combined[id], kept.series === memo.combined[id]?.series,
               let known = previous?.provenUse[key], known.early == early {
                memo.provenUse[key] = known
                return known.value
            }
            let value = memo.combined[id]!.series.provenUse(period, early: early)
            memo.provenUse[key] = (early, value)
            return value
        }

        let closings = stops.flatMap(\.closings)
        var records: [LimitRecord] = []
        for id in ids {
            let limitWeeks = weeks.limit(id)
            let grid = limitWeeks?.weeks.map(\.week) ?? weeks.accountWeeks
            let observed = Dictionary(uniqueKeysWithValues: (limitWeeks?.weeks ?? []).map { ($0.week, $0) })
            let timeline = timelines[id]
            let earlyHere = (newEarlyOf[id] ?? []) + (olderEndsOf[id] ?? [])
            let mine = closings.filter { closing in
                closing.readCause.contains { PlanCheckLimit(slot: $0.slot, seconds: $0.seconds) == id }
            }
            let rows = grid.map { period -> Week in
                let inside = period.holds
                let new = observed[period].flatMap { $0.isRead ? $0 : nil }
                let old = olderWeek(id, period)
                // The highest older reading of the slot, of whatever plan.
                let slot = olderSlot(id, period)
                let peak = slot.peak
                // Older coverage, on the limit's own dates: the slot wholly before the first run,
                // the limit itself watched by exact readings of the plan now and nothing else, and
                // for an account limit every account limit on record so.
                let olderWatched = { (limit: PlanCheckLimit) -> Bool in
                    guard let w = olderWeek(limit, period) else { return false }
                    return w.clean && w.week.isWatched
                }
                let olderCovered = !period.isOpen && first.map { period.end <= $0 } == true
                    && olderWatched(id)
                    && (!id.isAccount || (!accountLimits.isEmpty && accountLimits.allSatisfy(olderWatched)))
                // New coverage: a week a rule may count on the limit's own dates, watched.
                let newCovered = LimitWeeks.counts(period, record: plan, now: now) && new?.isWatched == true
                // One series where there are older readings: proven use once, in time order.
                let atLeast: Double? = provenUse(id, period) ?? new?.lowSum
                // The most, only where the slot is covered on its own readings: a partial first
                // window says nothing of the part before it.
                let (atMost, highPeak): (Double?, Double?) = switch (new, old) {
                case let (n?, nil): newCovered ? (n.highSum, n.highPeak) : (nil, nil)
                case let (nil, o?): o.clean && o.week.isWatched ? (o.week.highSum, o.week.highPeak) : (nil, nil)
                default: (nil, nil)
                }
                // Something was read inside the slot itself: a run with readings in it, or an
                // older reading. A week of another limit that merely overlaps proves nothing.
                let anyRead = runs.contains { $0.firstAt < period.end && $0.lastAt >= period.start }
                    || olderOf.values.contains { !within($0, period, at: { $0.reading.at }).isEmpty }
                let missing: Missing? = new != nil || peak != nil ? nil
                    : (earliest.map { period.end <= $0 } ?? true) ? .beforeRecord
                    : anyRead ? .notReported : .notRead
                let early = earlyHere.filter { inside($0.markAt) }
                let counted = slot.counted
                var week = Week(
                    limit: id, period: period, observed: new?.highestUsable,
                    earlierPeak: peak?.reading, earlierClaim: peak?.claim,
                    countedPeak: counted?.percent, countedReading: counted,
                    atLeast: atLeast, atMost: atMost, highPeak: highPeak,
                    tight: new?.mark == .tight || old?.week.mark == .tight,
                    possiblyTight: [new, old?.week].contains { $0.map { $0.possiblyTight && $0.mark == nil } ?? false },
                    covered: newCovered || olderCovered,
                    hit: timeline?.hit(in: period), datedHits: timeline?.hits(in: period) ?? [],
                    rescued: early.contains { $0.rescue == .proven },
                    possiblyRescued: early.contains { $0.rescue == .possible },
                    onCredits: id == .accountWeekly && onCredits.contains(where: inside),
                    closedAccess: mine.contains { inside($0.startAt) && plan.counts($0.startAt) },
                    earlierClosedAccess: mine.contains { inside($0.startAt) && !plan.counts($0.startAt) },
                    earlierClosedWhy: mine.lazy.filter { inside($0.startAt) }.compactMap { plan.exclusion($0.startAt) }.first,
                    missing: missing)
                week.creditsSpent = week.onCredits && spendingCredits.contains(where: inside)
                return week
            }
            records.append(LimitRecord(
                limit: id, open: rows.first { $0.period.isOpen },
                completed: Array(rows.lazy.filter { !$0.period.isOpen }.prefix(PlanCheckRules.comparisonWeeks))))
        }
        limits = records
        var applicable = plan.accountLimits
        let fiveAbsent = table?.absentLimits.contains { $0.plan == plan.row?.id && $0.limit == "five_hour" } ?? false
        if tool == .claude, !fiveAbsent { applicable.insert(.accountFiveHour) }
        applicableLimits = applicable
        // Ruling 13: where an older reading taken as the plan on record lies in a week shown.
        let shown = records.flatMap { [$0.open].compactMap { $0 } + $0.completed }.map(\.period)
        let assumes = analysis.assumedAt.contains { at in
            shown.contains { $0.start <= at && at < $0.end }
        }
        assumedPlan = assumes ? plan.row?.id : nil
        let weekly = records.first { $0.limit == .accountWeekly }
        open = weekly?.open
        completed = weekly?.completed ?? []
        self.answer = answer
    }

    /// The older readings by limit, each with its standing, and what is built from them alone.
    static func olderAnalysis(_ key: PlanCheckMemo.OlderKey?, tool: Tool, table: PlanTable?) -> PlanCheckMemo.Older {
        var out = PlanCheckMemo.Older()
        guard let key else { return out }
        // By limit, then each limit in time order: each limit's readings in the order a sort of
        // them all gives them (a stable sort keeps equals as they came), and a reading's claim
        // rests on itself and the words before it alone.
        let (limits, lists) = EarlyLook.Older.byLimit(key.readings) { r in
            r.at < key.before && r.percent.isFinite && r.percent >= 0 && (r.reset.map { $0 > r.at } ?? true)
        }
        for (limit, list) in zip(limits, lists) {
            let readings = list.inOrder { ($0.at, $0.percent) < ($1.at, $1.percent) }
            let claims = EarlyLook.claims(readings, words: key.words, planNow: key.planNow, cut: key.cut,
                                          tool: tool, table: table, current: key.current)
            // One pass: each reading with its claim, the latest exact one of the plan now, and
            // those as the limit's own series, which covers an older week and bounds it. The
            // series is built once: every slot reads it.
            var pairs: [(reading: EarlyLook.Older.Reading, claim: EarlyLook.Hit.Claim)] = []
            var exact: [LimitWeeks.Point] = []
            var exactReadings: [EarlyLook.Older.Reading] = []
            pairs.reserveCapacity(readings.count)
            eachIndex(readings.count) { i in
                let r = readings[i]
                let claim = claims[i]
                pairs.append((r, claim))
                if claim == .assumedCurrentPlan { out.assumedAt.append(r.at) }
                guard claim.counts, !r.hourly else { return }
                exactReadings.append(r)
                exact.append(.init(at: r.at, percent: r.percent, reset: r.reset,
                                   spent: r.percent >= PlanCheckRules.fullPercent, run: -1 - i))
            }
            out.olderOf[limit] = pairs
            // The latest exact reading that is a figure: a withdrawn one is none.
            let withdrawn = LimitWeeks.withdrawn(exact, limit: limit)
            if let k = exact.indices.last(where: { !withdrawn.contains($0) }) {
                out.latestOlder[limit] = exactReadings[k]
            }
            if let first = readings.first?.at { out.earliestOlder = min(out.earliestOlder ?? first, first) }
            guard !exact.isEmpty else { continue }
            out.olderExact[limit] = exact
            out.olderSeries[limit] = LimitWeeks.Series(id: limit, points: exact)
        }
        return out
    }

}
