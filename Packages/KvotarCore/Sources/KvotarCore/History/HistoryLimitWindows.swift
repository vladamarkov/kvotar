import Foundation

// How the evidence of `SQLiteStore.readHistoryEvidence` becomes the facts of a date range
// (docs/spec/history-v2.md, "One record, many dates"). Each window's actual end is worked out
// first; only then is it decided which readings are its own, whether it finished and how close to
// its end it was last read. Nothing here has its own rule for a stop or a window: `StopReader`, the
// window fold (`QuotaWindowOutcomes`), the plan check's window ends (`LimitWeeks.windowSpans`) and
// its months (`MonthlyRecord`) decide.
extension HistoryLimitFacts {

    typealias Evidence = SQLiteStore.HistoryEvidence
    typealias Reading = SQLiteStore.HistoryEvidence.Reading

    /// How far before a range the readings and runs are read, so a window or a stop that ends in
    /// it is read whole: the widest window counted (31 days), and nine days before it.
    static let readAheadSeconds = 40 * 86_400
    /// The longest range a reader can choose, 12 months: which plan names count as settled is
    /// decided over this interval for every range.
    static let longestRangeSeconds = 366 * 86_400
    /// The widths of a provider window that counts as a month.
    static let monthWidths = 28 * 86_400 ... 31 * 86_400

    static func build(tool: Tool, from start: Date, until end: Date,
                      evidence: Evidence) -> HistoryLimitFacts {
        let clock = Int(end.timeIntervalSince1970)
        let date = { (t: Int) in Date(timeIntervalSince1970: TimeInterval(t)) }
        let stops = Stops(evidence.runs, clock: clock)
        let plans = Plans(evidence.changes)

        var spans: [Span] = []
        if let readings = evidence.readings {
            spans = Self.spans(tool: tool, readings: readings, sources: evidence.windowSources, clock: clock)
        }
        spans += monthPools(stops.runs)
        let windows = spans.compactMap { span -> Window? in
            guard date(span.end) >= start, span.end < clock, let last = span.readings.last,
                  let peak = span.readings.map(\.percent).max() else { return nil }
            let hit = span.readings.first { $0.percent >= 100 }
            let nearEnd = span.end - last.at <= Int(QuotaWindowOutcomes.fullObservationTolerance)
            return Window(
                limit: span.limit, start: date(span.start), scheduledEnd: date(span.scheduled),
                actualEnd: date(span.end),
                endedEarly: LimitWeeks.endedEarly(span.end, scheduled: span.scheduled),
                peak: peak, firstHitAt: hit.map { date($0.at) },
                hitFromEarlierReading: hit?.isEarlier ?? false,
                access: hit.map { $0.isEarlier ? .unknown : stops.access(at: $0.at) } ?? .unknown,
                completeness: hit != nil || nearEnd ? .seen : .partlySeen,
                lastReadAt: date(last.at), planAtStart: plans.atStart(span.start),
                planAtEnd: plans.atEnd(span.end), planAtHit: hit.flatMap { plans.at($0.at) })
        }.sorted { ($0.actualEnd, $0.limit.order) < ($1.actualEnd, $1.limit.order) }

        // The Claude app's weekly readings, which name no reset.
        let unplaced = tool != .claude ? [] : (evidence.readings?.account ?? []).filter {
            $0.isEarlier && $0.isWeekly && $0.reset == nil && date($0.at) >= start && $0.at < clock
        }
        var highest = unplaced.first
        for r in unplaced where r.percent > highest?.percent ?? 0 { highest = r }

        var unread: Set<Unread> = []
        if evidence.runs == nil { unread.insert(.stops) }
        if evidence.readings == nil { unread.insert(.readings) }
        if evidence.windowSources == nil, tool == .codex { unread.insert(.weekEnds) }
        if evidence.changes == nil { unread.insert(.changes) }

        return HistoryLimitFacts(
            tool: tool, start: start, end: end,
            closed: stops.closed(from: start, until: end, recordedFrom: evidence.firstRunAt),
            windows: windows,
            unplacedWeekly: highest.map { top in
                Unplaced(highestPct: top.percent, highestAt: date(top.at),
                         reachedAt: unplaced.first { $0.percent >= 100 }.map { date($0.at) })
            },
            changes: plans.changes.filter { $0.at >= start },
            coverage: Coverage(stopsFrom: evidence.firstRunAt.map(date),
                               ownReadingsFrom: evidence.readings?.ownWeeklyFrom.map(date),
                               earlierReadingsFrom: evidence.readings?.earlierWeeklyFrom.map(date)),
            unread: unread)
    }

    // MARK: - Windows

    /// One window with its dates settled, unix seconds, and the readings that are its own.
    private struct Span {
        let limit: Limit
        let start: Int
        let scheduled: Int
        let end: Int
        /// Oldest first.
        let readings: [Reading]
    }

    private static func spans(tool: Tool, readings: Evidence.Readings, sources: [LimitWeeks.WindowSource]?,
                              clock: Int) -> [Span] {
        // The main window, whatever its width: the fold reads each window's width from its own
        // readings, or from the recorded width changes. The other slot's weekly readings stay out:
        // a week and a 5-hour window can share a reset.
        let main = readings.account.filter { $0.slot == "primary" || !$0.isWeekly }
        let folded = fold(tool: tool, main, events: readings.events, contract: nil, clock: clock)
        var out: [Span] = []
        for (outcome, own) in folded {
            guard let width = outcome.windowSeconds else { continue }
            let limit: Limit
            if width == QuotaWindowOutcomes.primaryContractSeconds {
                limit = .fiveHour
            } else if monthWidths.contains(width) {
                limit = .monthWindow
            } else { continue }
            out.append(span(outcome, own, limit: limit, width: width, tool: tool, among: main))
        }

        var accountWeeks: [Span] = []
        if tool == .codex {
            // Every reading as read, those with no reset among them: they can end a window. An
            // earlier reading gives its window's dates alone, as in the plan check, so one with no
            // reset is left out.
            var widths: [Int: Int] = [:]
            for (outcome, own) in folded {
                for r in own where r.seconds == nil { widths[r.at] = outcome.windowSeconds }
            }
            if let sources {
                let week = QuotaWindowOutcomes.weeklyContractSeconds
                let weekly = readings.account.filter { r in
                    (r.width ?? (r.slot == "primary" ? widths[r.at] : nil)) == week
                        && !(r.isEarlier && r.reset == nil)
                }
                accountWeeks = codexWeeks(weekly, limit: .accountWeekly, identity: .accountWeekly,
                                          sources: sources, clock: clock)
                out += accountWeeks
            }
        } else {
            let weekly = readings.account.filter { $0.slot == "secondary" && $0.isWeekly }
            out += fold(tool: tool, weekly, events: readings.events.filter { $0.windowType == "weekly" },
                        contract: QuotaWindowOutcomes.weeklyContractSeconds, clock: clock)
                .map { span($0, $1, limit: .accountWeekly, width: QuotaWindowOutcomes.weeklyContractSeconds,
                            tool: tool, among: weekly) }
        }

        // Each model's weekly limit on its own readings alone, Kvotar's and the earlier ones.
        for (key, own) in Dictionary(grouping: readings.models.filter(\.isWeekly), by: { $0.model ?? "" }) {
            let limit = Limit.model(key: key, name: own.last { $0.name != nil }?.name)
            if tool == .codex {
                // One window holds every weekly limit of a Codex account, as in the plan check:
                // where the account's week has the model's reset, its dates are the model's. With
                // no recorded ends read, those dates are not known.
                guard sources != nil else { continue }
                let shared = accountWeeks.filter { week in
                    let deadlines = LimitWeeks.Deadlines(earliest: week.scheduled, latest: week.scheduled)
                    return own.contains { $0.reset.map(deadlines.admits) ?? false }
                }.map { week in
                    LimitWeeks.WindowSource(start: week.start, scheduledEnd: week.scheduled,
                                            end: week.end < week.scheduled ? week.end : nil,
                                            width: QuotaWindowOutcomes.weeklyContractSeconds, recorded: true)
                }
                let identity = PlanCheckLimit(slot: "secondary", model: key,
                                              seconds: QuotaWindowOutcomes.weeklyContractSeconds)
                out += codexWeeks(own.filter { !($0.isEarlier && $0.reset == nil) }, limit: limit,
                                  identity: identity, sources: shared, clock: clock)
            } else {
                // No change row is kept for a model's limit, so none ends its window early.
                out += fold(tool: tool, own, events: [], contract: QuotaWindowOutcomes.weeklyContractSeconds,
                            clock: clock)
                    .map { span($0, $1, limit: limit, width: QuotaWindowOutcomes.weeklyContractSeconds,
                                tool: tool, among: own) }
            }
        }
        return out
    }

    /// The window fold, each window with the readings it was folded from.
    private static func fold(tool: Tool, _ readings: [Reading], events: [SQLiteStore.DiscontinuityRow],
                             contract: Int?, clock: Int) -> [(QuotaWindowOutcome, [Reading])] {
        let date = { (t: Int) in Date(timeIntervalSince1970: TimeInterval(t)) }
        var byTime: [Int: Reading] = [:]
        let points = readings.compactMap { r -> QuotaSeriesPoint? in
            guard let reset = r.reset else { return nil }
            byTime[r.at] = byTime[r.at].map { $0.percent >= r.percent ? $0 : r } ?? r
            return QuotaSeriesPoint(polledAt: date(r.at), usedPct: r.percent, resetsAt: date(reset),
                                    windowSeconds: r.seconds)
        }
        return QuotaWindowOutcomes.compute(
            tool: tool, points: points, discontinuities: events, now: date(clock),
            providerContractSeconds: contract ?? QuotaWindowOutcomes.primaryContractSeconds)
            .map { outcome in
                (outcome, outcome.readings.map { reading in
                    let at = Int(reading.at.timeIntervalSince1970)
                    var own = byTime[at] ?? Reading(at: at, percent: reading.usedPct, slot: "primary")
                    own.percent = reading.usedPct
                    return own
                })
            }
    }

    /// A folded window's span. On Codex a window the provider took back ends there only once a
    /// later reading names another one, as for its weeks (`LimitWeeks.windowSpans`): until then
    /// it may come back, and it keeps its scheduled reset.
    private static func span(_ outcome: QuotaWindowOutcome, _ readings: [Reading], limit: Limit, width: Int,
                             tool: Tool, among all: [Reading]) -> Span {
        let scheduled = Int(outcome.resetsAt.timeIntervalSince1970)
        var end = Int(outcome.endedAt.timeIntervalSince1970)
        if tool == .codex, outcome.ending == .withdrawn,
           !all.contains(where: { $0.at >= end && $0.reset != nil }) {
            end = scheduled
        }
        return Span(limit: limit, start: scheduled - width, scheduled: scheduled, end: end,
                    readings: readings)
    }

    /// A Codex weekly limit's windows, by the plan check's window ends. A reading is its window's
    /// by the reset it names, and only before the window's end.
    private static func codexWeeks(_ all: [Reading], limit: Limit, identity: PlanCheckLimit,
                                   sources: [LimitWeeks.WindowSource], clock: Int) -> [Span] {
        let readings = condensed(all)
        let points = readings.enumerated().map { index, r in
            LimitWeeks.Point(at: r.at, percent: r.percent, reset: r.reset, spent: r.percent >= 100, run: index)
        }
        return LimitWeeks.windowSpans(sources: sources, points: points, limit: identity, now: clock)
            .map { w in
                Span(limit: limit, start: w.start, scheduled: w.scheduledEnd, end: w.end,
                     readings: w.points.map { readings[$0] }.filter { $0.at < w.end })
            }
    }

    /// The first and the last of each stretch of equal readings: a year of polls says no more.
    private static func condensed(_ readings: [Reading]) -> [Reading] {
        func same(_ a: Reading, _ b: Reading) -> Bool {
            a.percent == b.percent && a.reset == b.reset && a.isEarlier == b.isEarlier
        }
        return readings.indices.filter { i in
            i == 0 || i == readings.count - 1 || !same(readings[i - 1], readings[i])
                || !same(readings[i], readings[i + 1])
        }.map { readings[$0] }
    }

    /// The calendar months of the account's monthly limit, by the reset read with them, whatever
    /// plan held it. A month ends at its reset, or where another month's readings took its place
    /// before that: at that month's start, or at its first reading where its start is no later
    /// than this month's last.
    private static func monthPools(_ runs: [ReadingRun]) -> [Span] {
        let months = MonthlyRecord.byMonth(MonthlyRecord.readings(of: runs)).map { reset, readings in
            (reset: reset, readings: readings.compactMap { r -> Reading? in
                guard let percent = r.percent, r.at <= reset else { return nil }
                return Reading(at: r.at, percent: r.spent ? max(percent, 100) : percent, reset: reset,
                               slot: "monthly")
            }.sorted { $0.at < $1.at })
        }
        return months.compactMap { month in
            guard let last = month.readings.last else { return nil }
            var end = month.reset
            let next = months.filter { $0.reset != month.reset }
                .compactMap { other in other.readings.first.map { (first: $0.at, reset: other.reset) } }
                .filter { $0.first > last.at && $0.first < month.reset }
                .min { $0.first < $1.first }
            if let next {
                let start = MonthlyRecord.addingMonths(-1, to: next.reset)
                end = min(month.reset, start > last.at && start <= next.first ? start : next.first)
            }
            return Span(limit: .monthPool, start: MonthlyRecord.addingMonths(-1, to: month.reset),
                        scheduled: month.reset, end: end, readings: month.readings)
        }
    }

    // MARK: - Stops

    /// The account's stops as the runs before the clock tell them.
    private struct Stops {
        let runs: [ReadingRun]
        private let isRead: Bool
        private let stops: [StopReader.Stop]
        /// Runs read on past the clock whose credit figure rose by an unknown moment.
        private let creditsUnknown: Set<Int64>

        init(_ all: [ReadingRun]?, clock: Int) {
            isRead = all != nil
            var unknown = Set<Int64>()
            runs = (all ?? []).filter { $0.firstAt < clock }.map { run in
                guard run.lastAt >= clock else { return run }
                if let last = run.creditsLastAt, last >= clock, run.creditsLast != run.creditsFirst,
                   let id = run.id { unknown.insert(id) }
                return run.cut(before: clock)
            }
            creditsUnknown = unknown
            stops = StopReader.stops(runs: runs, now: Date(timeIntervalSince1970: TimeInterval(clock)))
        }

        func access(at t: Int) -> Access {
            guard let stop = stops.first(where: { $0.startAt <= t && t <= $0.lastBlockedAt }) else {
                return .unknown
            }
            if !stop.closings.isEmpty { return .closed }
            if stop.creditsRose { return .creditsSpent }
            return creditsUnknown.isDisjoint(with: stop.runIDs) ? .creditsAvailable : .unknown
        }

        /// Only where the stop record was read and reaches the range.
        func closed(from start: Date, until end: Date, recordedFrom: Int?) -> Closed? {
            guard isRead, let recordedFrom,
                  TimeInterval(recordedFrom) < end.timeIntervalSince1970 else { return nil }
            let counted = HistoryReportReader.recordedBlocks(stops: stops, runs: runs, from: start, until: end)
                .filter { $0.isRecorded && !$0.closings.isEmpty }
            let lengths = counted.map(\.closedSeconds)
            return Closed(
                stops: counted.count, lastAt: counted.map(\.lastAt).max(),
                closedSeconds: counted.isEmpty || lengths.contains(nil)
                    ? nil : lengths.compactMap { $0 }.reduce(0, +),
                withoutLength: lengths.filter { $0 == nil }.count,
                stillClosed: counted.contains(where: \.isStillClosed))
        }
    }

    // MARK: - Plans

    /// Which plan the account held at a moment, by the names read around it.
    private struct Plans {
        let changes: [HistoryReport.AccountChange]
        private let words: [Evidence.PlanWord]
        private let transitions: [PlanTransition]

        init(_ read: Evidence.Changes?) {
            let read = read ?? .init()
            changes = HistoryReportReader.accountChanges(owned: read.owned, toolWide: read.toolWide,
                                                         known: read.known)
            words = read.words
            transitions = read.owned
                .filter { $0.eventType == HistoryReport.AccountChange.Kind.planChanged.rawValue }
                .map { PlanTransition(at: $0.at, from: $0.oldValue, to: $0.newValue) }
        }

        /// The plan a window started on: where the plan changed around that moment, the new one.
        func atStart(_ t: Int) -> String? { word(split: words.partitioned { $0.at <= t }, at: t, later: true) }
        /// The plan a window ended on: the one held just before its end.
        func atEnd(_ t: Int) -> String? { word(split: words.partitioned { $0.at < t }, at: t, later: false) }
        /// The plan held at a reading.
        func at(_ t: Int) -> String? { word(split: words.partitioned { $0.at <= t }, at: t, later: false) }

        /// `split`: the first word after the moment. The names on both sides agree, or nothing was
        /// read after it: that name. They differ: known only where the two were read together, at
        /// most ten minutes apart. A name trading places with another is no answer.
        private func word(split: Int, at t: Int, later: Bool) -> String? {
            guard split > 0 else { return nil }
            let before = words[split - 1]
            var found = before.word
            if split < words.count, words[split].word != before.word {
                guard StopReader.isFresh(words[split].at - before.at) else { return nil }
                if later { found = words[split].word }
            }
            guard let found, !PlanChangeStability.isUncertain(
                found, at: Date(timeIntervalSince1970: TimeInterval(t)), among: transitions) else { return nil }
            return found
        }
    }
}

extension HistoryLimitFacts.Limit {
    /// The order windows that end together are listed in.
    fileprivate var order: String {
        switch self {
        case .accountWeekly: "0"
        case .model(let key, _): "1\(key)"
        case .fiveHour: "2"
        case .monthWindow: "3"
        case .monthPool: "4"
        }
    }
}

extension Array {
    /// The index of the first element that is not `inFirst`, in an array ordered by it.
    fileprivate func partitioned(_ inFirst: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if inFirst(self[middle]) { low = middle + 1 } else { high = middle }
        }
        return low
    }
}

extension ReadingRun {
    /// A run that was read on past `clock`, cut to what it still proves of the time before: its
    /// first reading. The readings between were not kept, so nothing is said of them.
    func cut(before clock: Int) -> ReadingRun {
        var run = self
        run.lastAt = firstAt
        run.limits = limits.map {
            var limit = $0
            limit.last = limit.first
            return limit
        }
        run.plans = plans.filter { $0.firstReadAt < clock }.map {
            var plan = $0
            plan.lastReadAt = min(plan.lastReadAt, max(plan.firstReadAt, firstAt))
            return plan
        }
        if let at = creditsFirstAt, at >= clock { run.creditsFirst = nil; run.creditsFirstAt = nil }
        if let at = creditsLastAt, at >= clock { run.creditsLast = nil; run.creditsLastAt = nil }
        run.balanceLast = balanceFirst
        run.monthlyUsedLast = monthlyUsedFirst
        run.savedResetsLast = nil
        run.monthlyUnitsLast = nil
        return run
    }
}
