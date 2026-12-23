import Foundation

extension LimitWeeks {
    /// Keep the runs' indices for coverage and saved resets. Only the dates of excluded runs
    /// can help identify a withdrawal. They never supply a figure on the current plan.
    struct Readings {
        var order: [PlanCheckLimit] = []
        var points: [PlanCheckLimit: [Point]] = [:]
        var older: EarlyLook.Older?
        let hasSources: Bool
        var windows: [Week] = []
        var olderOpenings = Set<EarlyLook.Older.Reading>()
        var weeklyFigures: [Point]?
        var legacy: [Week: FormerEnd] = [:]
        /// A withdrawal can be the first counted run, exactly on the old end. Keep the
        /// dated sighting that explains it when deciding which windows have been seen.
        var earlierSightings: [Int] = []

        init(runs: [ReadingRun], record: PlanOnRecord, tool: Tool, now: Int,
             sources: [WindowSource], older: EarlyLook.Older? = nil) {
            self.older = older
            hasSources = !sources.isEmpty
            var weekly: [Point] = []
            if tool == .codex, let first = record.firstOwnReading, let older {
                for (i, r) in older.readings.enumerated()
                where r.limit == .accountWeekly && r.at < first && r.at <= now && !r.hourly
                    && r.percent.isFinite && r.percent >= 0 && (r.reset.map { $0 > r.at } ?? true) {
                    weekly.append(Point(at: r.at, percent: r.percent, reset: r.reset,
                                        spent: r.percent >= PlanCheckRules.fullPercent, run: -1 - i))
                }
                weekly = weekly.inOrder { ($0.at, $0.percent ?? 0) < ($1.at, $1.percent ?? 0) }
            }
            for (index, run) in runs.enumerated() where run.firstAt <= now {
                let counts = record.counts(run.firstAt)
                guard counts || tool == .codex else { continue }
                var here = Set<PlanCheckLimit>()
                for limit in run.limits {
                    let id = PlanCheckLimit(limit)
                    guard here.insert(id).inserted else { continue }
                    let accountWeek = tool == .codex && id == .accountWeekly
                    guard counts || accountWeek else { continue }
                    if counts && points[id] == nil { order.append(id) }
                    func add(_ p: Point) {
                        if counts { points[id, default: []].append(p) }
                        if accountWeek { weekly.append(p) }
                    }
                    add(Point(at: run.firstAt, percent: limit.first.percent, reset: limit.first.reset,
                              spent: limit.spent, run: index))
                    if run.lastAt != run.firstAt {
                        add(Point(at: run.lastAt, percent: limit.last.percent, reset: limit.last.reset,
                                  spent: limit.spent, run: index))
                    }
                }
            }
            guard tool == .codex else { return }
            resolve(weekly, sources: sources, runs: runs, record: record, now: now)
        }

        private mutating func resolve(_ all: [Point], sources: [WindowSource], runs: [ReadingRun],
                                      record: PlanOnRecord, now: Int) {
            let id = PlanCheckLimit.accountWeekly
            let horizon = now - PlanCheckRules.lookBackDays * 86_400
            let (omitted, replacements) = withdrawals(all, limit: id)
            let spans = windowSpans(sources: sources, points: all, limit: id, now: now, withdrawnIndices: omitted)
                .filter { $0.start >= horizon }
            let weeks = codexWindows(spans, runs: runs, now: now)
            windows = weeks

            // A change of deadline can just be a correction. Count the incoming figure on its
            // own only when its resolved window also owns it by time, excludes the preceding
            // figure and starts no earlier than that sighting (within the usual tolerance).
            var owner = [Int?](repeating: nil, count: all.count)
            for (i, span) in spans.enumerated() {
                for k in span.points { owner[k] = i }
            }
            var previous: Int?
            var openings = replacements
            // Judge withdrawals in time order. Keep the runs in their original order for
            // steps and coverage, including when the clock went backwards.
            let chronological = Array(all.indices).inOrder { all[$0].at < all[$1].at }
            for k in chronological where all[k].isUsable {
                if omitted.contains(k) {
                    if let j = previous, all[j].run >= 0, all[j].reset != nil,
                       !record.counts(runs[all[j].run].firstAt), earlierSightings.last != all[j].at {
                        earlierSightings.append(all[j].at)
                    }
                    continue
                }
                defer { previous = k }
                let p = all[k]
                guard let j = previous, let i = owner[k], owner[j] != i,
                      let reset = p.reset, let week = weeks.first(where: { $0.holds(p.at) }),
                      week.start == spans[i].start, week.scheduledEnd == spans[i].scheduledEnd,
                      !week.holds(all[j].at) else { continue }
                let old = all[j]
                // The ordinary renewal rule already handles disjoint deadlines.
                if let deadline = old.reset, reset - PlanCheckRules.weekSeconds >= deadline - StopReader.tolerance {
                    continue
                }
                let near = week.start >= old.at - StopReader.tolerance
                if let deadline = old.reset, reset > deadline, owner[j] != nil {
                    // A real fall already separates periods, even with an earlier start.
                    // Mark its ownership too so it cannot raise the old upper bound.
                    if near || Series.step(id: id, from: old, to: p) == .reset { openings.insert(k) }
                } else if old.reset == nil, old.percent == 0, near {
                    openings.insert(k)
                }
            }
            if omitted.isEmpty && openings.isEmpty {
                weeklyFigures = points[id]
                return
            }
            var withdrawnRuns = Set<Int>()
            var removed = Set<Int>()
            var counted: [Point] = []
            for (k, raw) in all.enumerated() {
                if raw.run < 0 {
                    let i = -1 - raw.run
                    if omitted.contains(k) { removed.insert(i) }
                    if openings.contains(k), let reading = older?.readings[i] { olderOpenings.insert(reading) }
                } else if record.counts(runs[raw.run].firstAt) {
                    if omitted.contains(k) {
                        withdrawnRuns.insert(raw.at)
                    } else {
                        var point = raw
                        point.opensWindow = openings.contains(k)
                        counted.append(point)
                    }
                }
            }
            if !removed.isEmpty, let readings = older?.readings {
                older?.readings = readings.indices.compactMap { removed.contains($0) ? nil : readings[$0] }
            }
            weeklyFigures = counted
            if let raw = points[id], !withdrawnRuns.isEmpty, (all.first?.run ?? 0) < 0 {
                legacy = formerEnds(raw, withdrawn: withdrawnRuns, weeks: weeks, sources: sources,
                                    runs: runs, now: now, horizon: horizon)
            }
        }

        /// Before older and new readings were joined, an imported window could be named by
        /// the last zero in the runs alone. Keep that exact zero. If the replacement's
        /// start set the end, its deadline can still move within the same window.
        private func formerEnds(_ raw: [Point], withdrawn: Set<Int>, weeks: [Week],
                                sources: [WindowSource], runs: [ReadingRun], now: Int,
                                horizon: Int) -> [Week: FormerEnd] {
            let series = Series(id: .accountWeekly, points: raw)
            let spans = windowSpans(sources: sources, points: raw, limit: .accountWeekly, now: now)
                .filter { $0.start >= horizon }
            let former = codexWindows(spans, runs: runs, now: now)
            var matches: [Week: FormerEnd] = [:]
            for week in weeks where week.endedEarly {
                let candidates = former.filter {
                    $0.endedEarly && $0.start == week.start && $0.scheduledEnd == week.scheduledEnd
                        && $0.end >= week.end
                }
                guard candidates.count == 1, let prior = candidates.first,
                      let last = series.withPercent.last(where: { $0.isUsable && prior.holds($0.at) }),
                      last.reset == nil, last.percent == 0, withdrawn.contains(last.at) else { continue }
                let replacement = spans.first { $0.start == prior.end }
                let starts = replacement.map {
                    Deadlines(earliest: $0.start - ($0.deadlines.latest - $0.deadlines.earliest), latest: $0.start)
                }
                matches[week] = FormerEnd(before: last.at, resetAt: prior.end, starts: starts)
            }
            return matches
        }
    }

    struct FormerEnd: Sendable, Equatable {
        let before: Int
        let resetAt: Int
        let starts: Deadlines?
    }
}
