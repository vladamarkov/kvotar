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

    /// How far before a range the runs and the models' readings are read, so a window or a stop that
    /// ends in it is read whole: the widest window counted (31 days), and nine days before it.
    static let readAheadSeconds = 40 * 86_400
    /// Where the longest period a reader can choose starts: local midnight of the day after the
    /// same date last year. Which plan names count as settled is decided from here to the clock
    /// for every range, so a change outside every period never decides one inside.
    public static func longestRangeStart(until end: Date, calendar: Calendar) -> Date {
        let lastYear = calendar.date(byAdding: .year, value: -1, to: end) ?? end
        return calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: lastYear) ?? lastYear)
    }
    /// The widths of a provider window that counts as a month.
    static let monthWidths = 28 * 86_400 ... 31 * 86_400

    static func build(tool: Tool, from start: Date, until end: Date, settledFrom: Date,
                      evidence: Evidence) -> HistoryLimitFacts {
        let clock = Int(end.timeIntervalSince1970)
        let date = { (t: Int) in Date(timeIntervalSince1970: TimeInterval(t)) }
        let stops = Stops(evidence.runs, clock: clock)
        let plans = Plans(evidence.changes, settledFrom: settledFrom)

        var spans: [Span] = []
        if let readings = evidence.readings {
            spans = Self.spans(tool: tool, readings: readings, sources: evidence.windowSources, clock: clock)
        }
        spans += monthPools(stops.runs)
        // Readings from before the limit's last window ended were read in that one, though the next
        // one's calculated start can lie earlier: its plans are read from there.
        var planFrom: [Limit: [Int: Int]] = [:]
        for (limit, own) in Dictionary(grouping: spans, by: \.limit) {
            let ordered = own.sorted { $0.start < $1.start }
            for (before, next) in zip(ordered, ordered.dropFirst()) where before.end < next.end {
                planFrom[limit, default: [:]][next.start] = max(before.end, next.start)
            }
        }
        let windows = spans.compactMap { span -> Window? in
            guard date(span.end) >= start, span.end < clock, let last = span.readings.last,
                  let peak = span.readings.map(\.percent).max() else { return nil }
            let hit = span.readings.first { $0.percent >= 100 }
            let opened = planFrom[span.limit]?[span.start] ?? span.start
            let nearEnd = span.end - last.at <= Int(QuotaWindowOutcomes.fullObservationTolerance)
            return Window(
                limit: span.limit, start: date(span.start), scheduledEnd: date(span.scheduled),
                actualEnd: date(span.end),
                endedEarly: LimitWeeks.endedEarly(span.end, scheduled: span.scheduled),
                peak: peak, firstHitAt: hit.map { date($0.at) },
                hitFromEarlierReading: hit?.isEarlier ?? false,
                access: hit.map { $0.isEarlier ? .unknown : stops.access(at: $0.at) } ?? .unknown,
                completeness: hit != nil || nearEnd ? .seen : .partlySeen,
                lastReadAt: date(last.at), planAtStart: plans.atStart(opened),
                planAtEnd: plans.atEnd(span.end), planAtHit: hit.flatMap { plans.at($0.at) },
                planChangedInside: plans.changed(from: opened, until: span.end))
        }.sorted { ($0.actualEnd, $0.limit.order) < ($1.actualEnd, $1.limit.order) }

        // The Claude app's weekly readings, which name no reset.
        let undated = tool != .claude ? [] : (evidence.readings?.account ?? []).filter {
            $0.isEarlier && $0.isWeekly && $0.reset == nil
        }
        let unplaced = undated.filter { date($0.at) >= start }
        // The weekly readings start at the first one that counts: one a week above holds, the open
        // week too, or one of the undated ones. Nothing else decides it, so no date starts after a
        // hit that is shown, or on a reading no week took.
        let weekly = spans.filter { $0.limit == .accountWeekly }.flatMap(\.readings) + undated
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
                               ownReadingsFrom: weekly.filter { !$0.isEarlier }.map(\.at).min().map(date),
                               earlierReadingsFrom: weekly.filter(\.isEarlier).map(\.at).min().map(date)),
            unread: unread,
            readingsRecorded: readingsRecorded(evidence, monthly: spans.contains { $0.limit == .monthPool }))
    }

    /// A reading of any limit is held: the account's and the models' readings, and the calendar
    /// month's, which the runs carry, counted before any window is kept or dropped (an open month
    /// is a reading too). False only where both sources were read and hold none.
    static func readingsRecorded(_ evidence: Evidence, monthly: Bool) -> Bool? {
        if monthly { return true }
        guard let readings = evidence.readings else { return nil }
        if !readings.account.isEmpty || !readings.models.isEmpty { return true }
        return evidence.runs == nil ? nil : false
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
        /// A Codex week: every reset read with it.
        var deadlines: LimitWeeks.Deadlines?
    }

    private static func spans(tool: Tool, readings: Evidence.Readings, sources: [LimitWeeks.WindowSource]?,
                              clock: Int) -> [Span] {
        // The main window's readings, each with its own width. Two widths are two limits, also on
        // one reset: each is folded alone, with the changes that name it. The other slot's weekly
        // readings are the weekly limit's.
        let (account, refused) = accountReadings(readings, tool: tool)
        let main = account.filter { $0.slot == "primary" || !$0.isWeekly }
        let fiveHours = QuotaWindowOutcomes.primaryContractSeconds
        var out: [Span] = []
        for width in Set(main.compactMap(\.seconds)).sorted() where width == fiveHours || monthWidths.contains(width) {
            let own = main.filter { $0.seconds == width }
            let events = Self.events(readings.events, of: width, main: main)
            out += fold(tool: tool, own, events: events, contract: width, clock: clock).map {
                span($0, $1, limit: width == fiveHours ? .fiveHour : .monthWindow, width: width, tool: tool,
                     among: main)
            }
        }

        let accountWeeks = weeks(tool: tool, account, refused: refused, events: readings.events,
                                 sources: sources, clock: clock)
        out += accountWeeks

        // Each model's weekly limit on its own readings alone, Kvotar's and the earlier ones.
        for (key, own) in Dictionary(grouping: readings.models.filter { $0.isWeekly && fits($0) }, by: { $0.model ?? "" }) {
            // Its newest name over the whole record, so every range calls it the same.
            let limit = Limit.model(key: key, name: readings.modelNames[key])
            if tool == .codex {
                // One window holds every weekly limit of a Codex account, as in the plan check:
                // where the account's week has the model's reset, its dates are the model's. With
                // no recorded ends read, those dates are not known.
                guard sources != nil else { continue }
                let shared = accountWeeks.filter { week in
                    own.contains { r in r.reset.map { week.deadlines?.admits($0) ?? false } ?? false }
                }.map { week in
                    LimitWeeks.WindowSource(start: week.start, scheduledEnd: week.scheduled,
                                            end: week.end < week.scheduled ? week.end : nil,
                                            width: QuotaWindowOutcomes.weeklyContractSeconds, recorded: true,
                                            earliest: week.deadlines?.earliest)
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

    /// The account's weekly limit's windows. `account`, `refused`: as `accountReadings` gives them.
    /// None on Codex where the recorded week ends were not read.
    private static func weeks(tool: Tool, _ account: [Reading], refused: [Reading],
                              events: [SQLiteStore.DiscontinuityRow],
                              sources: [LimitWeeks.WindowSource]?, clock: Int) -> [Span] {
        let week = QuotaWindowOutcomes.weeklyContractSeconds
        if tool == .codex {
            guard let sources else { return [] }
            // Every reading as read, those with no reset among them: they can end a window. An
            // earlier reading gives its window's dates alone, as in the plan check, so one with no
            // reset is left out.
            let weekly = account.filter { $0.isWeekly && !($0.isEarlier && $0.reset == nil) }
            // A recorded week that only refused readings name was no week either.
            let kept = Set(weekly.compactMap(\.reset))
            let not = Set(refused.filter(\.isWeekly).compactMap(\.reset)).subtracting(kept)
            let real = sources.filter { source in
                let named = LimitWeeks.Deadlines(earliest: source.earliest ?? source.scheduledEnd,
                                                 latest: source.scheduledEnd).admits
                return !source.recorded || !not.contains(where: named) || kept.contains(where: named)
            }
            return codexWeeks(weekly, limit: .accountWeekly, identity: .accountWeekly, sources: real, clock: clock)
        }
        let weekly = account.filter { $0.slot == "secondary" && $0.isWeekly }
        return fold(tool: tool, weekly, events: events.filter { $0.windowType == "weekly" }, contract: week,
                    clock: clock)
            .map { span($0, $1, limit: .accountWeekly, width: week, tool: tool, among: weekly) }
    }

    /// Whether a reading can be of a window of its width: its reset lies no further ahead.
    private static func fits(_ r: Reading) -> Bool {
        guard let reset = r.reset, let width = r.width else { return true }
        return reset - r.at <= width + jitter
    }

    private static let jitter = Int(QuotaWindowOutcomes.anchorJitterTolerance)

    /// The account's readings that can count, widths known (`withWidths`), and those refused: a
    /// reading its window cannot hold (`fits`), and Codex's main window before it has started. That
    /// one stays among the readings with no reset, as the plan check has a not-started weekly: it
    /// shows that no window runs.
    private static func accountReadings(_ readings: Evidence.Readings,
                                        tool: Tool) -> (counted: [Reading], refused: [Reading]) {
        let rolling = tool == .codex ? notStarted(readings.account) : []
        var counted: [Reading] = [], refused: [Reading] = []
        for (i, r) in withWidths(readings.account, rolling: rolling, tool: tool,
                                 events: readings.events).enumerated() {
            let fits = fits(r), rolls = rolling.contains(i)
            if !fits || rolls { refused.append(r) }
            guard fits else { continue }
            var own = r
            if rolls { own.reset = nil }
            counted.append(own)
        }
        return (counted, refused)
    }

    /// The main window's readings, as indices, taken before it started: runs of 0 % whose reset
    /// moves on with the polls instead of standing still. A step from one zero to the next, before
    /// the first one's reset, moves where the reset keeps its distance from the poll and went on by
    /// more than half the time between them, so the gap between polls does not matter. Both ends of
    /// such a step belong to the run, and so does a zero that it leads past, or one read within a
    /// minute of an end with the same reset, give or take a minute.
    private static func notStarted(_ all: [Reading]) -> Set<Int> {
        let dated = all.indices.filter { all[$0].slot == "primary" && all[$0].reset != nil }
        func reset(_ k: Int) -> Int { all[dated[k]].reset ?? 0 }
        func at(_ k: Int) -> Int { all[dated[k]].at }
        func isZero(_ k: Int) -> Bool { dated.indices.contains(k) && all[dated[k]].percent == 0 }
        func moves(_ a: Int, _ b: Int) -> Bool {
            let on = reset(b) - reset(a), time = at(b) - at(a)
            return at(b) < reset(a) && abs(on - time) <= jitter && 2 * on > time
        }
        var ends = Set<Int>(), out = Set<Int>()
        for k in dated.indices where isZero(k) && isZero(k + 1) {
            if moves(k, k + 1) { ends.formUnion([k, k + 1]) }
            if isZero(k + 2), moves(k, k + 2) {
                ends.formUnion([k, k + 2])
                out.insert(dated[k + 1])
            }
        }
        for k in ends {
            out.insert(dated[k])
            for step in [-1, 1] {
                var near = k + step
                while isZero(near), abs(at(near) - at(k)) <= jitter {
                    if abs(reset(near) - reset(k)) <= jitter { out.insert(dated[near]) }
                    near += step
                }
            }
        }
        return out
    }

    /// The account's readings with every width of the main window that is known. A Codex reading
    /// stored with none takes the width the recorded changes give its moment: the new one from the
    /// change on, the old one before it. With none recorded there, it takes the one width its reset
    /// was read with between the same two changes. Where these disagree the width stays unknown, and
    /// where a reading of that reset lies outside such a window. `rolling`: the readings taken before
    /// a window started, whose resets are no window's and so say nothing of another reading's.
    private static func withWidths(_ all: [Reading], rolling: Set<Int>, tool: Tool,
                                   events: [SQLiteStore.DiscontinuityRow]) -> [Reading] {
        guard tool == .codex else {
            return all.map {
                guard $0.slot == "primary", $0.seconds == nil else { return $0 }
                var own = $0
                own.seconds = QuotaWindowOutcomes.primaryContractSeconds
                return own
            }
        }
        guard all.contains(where: { $0.slot == "primary" && $0.seconds == nil && $0.reset != nil }) else {
            return all
        }
        let changes = events.filter {
            $0.eventType == DiscontinuityObservation.EventType.windowWidthChanged.rawValue
        }.sorted { $0.at < $1.at }
        /// How many changes had been recorded by `t`: no width is taken across one.
        func stretch(_ t: Int) -> Int { changes.partitioned { Int($0.at.timeIntervalSince1970) <= t } }

        struct Key: Hashable { let stretch: Int; let reset: Int }
        var read: [Key: Set<Int>] = [:]
        /// How far ahead each reset was first read.
        var ahead: [Key: Int] = [:]
        for (i, r) in all.enumerated() where r.slot == "primary" && !rolling.contains(i) {
            guard let reset = r.reset else { continue }
            let key = Key(stretch: stretch(r.at), reset: reset)
            ahead[key] = max(ahead[key] ?? 0, reset - r.at)
            if let seconds = r.seconds { read[key, default: []].insert(seconds) }
        }
        var known: [Key: Int?] = [:]
        func width(_ key: Key) -> Int? {
            if let width = known[key] { return width }
            var said = Set<Int?>()
            if key.stretch > 0 { said.insert(changes[key.stretch - 1].newValue.flatMap(Int.init)) }
            if key.stretch < changes.count { said.insert(changes[key.stretch].oldValue.flatMap(Int.init)) }
            var farthest = 0
            for reset in key.reset - jitter ... key.reset + jitter {
                let near = Key(stretch: key.stretch, reset: reset)
                for seconds in read[near] ?? [] { said.insert(seconds) }
                farthest = max(farthest, ahead[near] ?? 0)
            }
            var width = said.count == 1 ? said.first ?? nil : nil
            if let known = width, farthest > known + jitter { width = nil }
            known[key] = .some(width)
            return width
        }
        return all.map {
            guard $0.slot == "primary", $0.seconds == nil, let reset = $0.reset else { return $0 }
            var own = $0
            own.seconds = width(Key(stretch: stretch($0.at), reset: reset))
            return own
        }
    }

    /// The change rows of the main limit of one width. A removal and an early reset name the ended
    /// window's own width. A withdrawal is named after the snapshot that came in its place, which
    /// can be of another width: it is of the main window read last before it, whose reset it holds.
    private static func events(_ all: [SQLiteStore.DiscontinuityRow], of width: Int,
                               main: [Reading]) -> [SQLiteStore.DiscontinuityRow] {
        typealias Kind = DiscontinuityObservation.EventType
        let name = DiscontinuityObservation.windowTypeName(seconds: width)
        let dated = main.filter { $0.slot == "primary" && $0.reset != nil }
        return all.filter { row in
            switch row.eventType {
            case Kind.windowRemoved.rawValue:
                return row.oldValue.flatMap(Int.init) == width
            case Kind.windowDemolished.rawValue:
                let next = dated.partitioned { $0.at < Int(row.at.timeIntervalSince1970) }
                return next > 0 && dated[next - 1].seconds == width
            default:
                return row.windowType == name
            }
        }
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
        // Equal readings in a row say no more of where a window ended than their first and last. The
        // window then takes every reading of the stretch before its end, not only those two.
        let stretches = stretches(all)
        let kept = stretches.flatMap { $0.count == 1 ? [($0.lowerBound, $0)] : [($0.lowerBound, $0), ($0.upperBound - 1, $0)] }
        let points = kept.enumerated().map { index, entry in
            let r = all[entry.0]
            return LimitWeeks.Point(at: r.at, percent: r.percent, reset: r.reset, spent: r.percent >= 100, run: index)
        }
        return LimitWeeks.windowSpans(sources: sources, points: points, limit: identity, now: clock)
            .map { w in
                Span(limit: limit, start: w.start, scheduled: w.scheduledEnd, end: w.end,
                     readings: Set(w.points.map { kept[$0].1 }).sorted { $0.lowerBound < $1.lowerBound }
                         .flatMap { all[$0] }.filter { $0.at < w.end },
                     deadlines: w.deadlines)
            }
    }

    /// Each stretch of equal readings, as indices.
    private static func stretches(_ readings: [Reading]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for i in readings.indices {
            if let last = out.last, readings[i - 1].percent == readings[i].percent,
               readings[i - 1].reset == readings[i].reset, readings[i - 1].isEarlier == readings[i].isEarlier {
                out[out.count - 1] = last.lowerBound..<(i + 1)
            } else {
                out.append(i..<(i + 1))
            }
        }
        return out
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

        init(_ read: Evidence.Changes?, settledFrom: Date) {
            let read = read ?? .init()
            changes = HistoryReportReader.accountChanges(
                owned: read.owned.filter { $0.at >= settledFrom },
                toolWide: read.toolWide.filter { $0.at >= settledFrom }, known: read.known)
            words = read.words
            transitions = read.owned.filter { $0.at >= settledFrom }
                .filter { $0.eventType == HistoryReport.AccountChange.Kind.planChanged.rawValue }
                .map { PlanTransition(at: $0.at, from: $0.oldValue, to: $0.newValue) }
        }

        /// The plan a window started on: the one read at that second; else, where the plan changed
        /// around it, the new one.
        func atStart(_ t: Int) -> String? { word(split: words.partitioned { $0.at <= t }, at: t, later: true) }
        /// The plan a window ended on: the one held just before its end.
        func atEnd(_ t: Int) -> String? { word(split: words.partitioned { $0.at < t }, at: t, later: false) }
        /// Whether the plan changed in `[start, end)`. Two names read inside it prove it. A change
        /// between a reading outside and one inside is the start's or the end's where the two were
        /// at most ten minutes apart, and may be either where they were not.
        func changed(from start: Int, until end: Int) -> Bool? {
            guard let first = words.first else { return nil }
            // With no name read by the start a change can be told, never that there was none.
            var unknown = first.at > start
            let lower = max(1, words.partitioned { $0.at < start })
            let upper = min(words.count - 1, words.partitioned { $0.at < end })
            guard lower <= upper else { return unknown ? nil : false }
            for i in lower...upper {
                let old = words[i - 1], new = words[i]
                guard old.word != new.word else { continue }
                let at = Date(timeIntervalSince1970: TimeInterval(new.at))
                guard let from = old.word, let to = new.word,
                      !PlanChangeStability.isUncertain(from: from, to: to, at: at, among: transitions) else {
                    unknown = true
                    continue
                }
                if old.at >= start, new.at < end { return true }
                if !StopReader.isFresh(new.at - old.at) { unknown = true }
            }
            return unknown ? nil : false
        }

        /// The plan held at a reading: the one read with it, if any.
        func at(_ t: Int) -> String? { word(split: words.partitioned { $0.at <= t }, at: t, later: false) }

        /// `split`: the first word after the moment. A name read at that very second is the answer.
        /// Otherwise: the names on both sides agree, or nothing was read after it: that name. They differ: known only where the two were read together, at
        /// most ten minutes apart. A name trading places with another is no answer.
        private func word(split: Int, at t: Int, later: Bool) -> String? {
            guard split > 0 else { return nil }
            let before = words[split - 1]
            var found = before.word
            if before.at != t, split < words.count, words[split].word != before.word {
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
