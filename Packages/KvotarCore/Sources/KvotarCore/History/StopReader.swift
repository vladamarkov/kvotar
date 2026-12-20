import Foundation

/// Works out an account's stops from its runs (docs/spec/stops-and-plan-check.md, "The reader").
/// Pure: one account's runs in id order, and the time of asking. Nothing it decides is stored, so a
/// wrong rule here is a code fix and not wrong data. Both History and the plan check read it.
///
/// - **A stop** is an unbroken series of blocked runs, whichever limit holds it. A clear run ends it
///   for good. Two blocked runs side by side are two stops only when a reopening is proven
///   (`reopeningIsProven`), however long or short the time between them.
/// - **A closing** is a stretch of closed access inside a stop. Its cause, its start, whether it was
///   already under way and its length are read from the runs; the length is never the reset.
public enum StopReader {

    // MARK: What it gives

    public enum Kind: String, Sendable, Equatable {
        case overQuota = "over_quota"
        case spendControl = "spend_control"
    }

    /// Access in one run.
    public enum Access: Sendable, Equatable {
        case open
        case openOnCredits
        case closed
    }

    /// One limit at 100 % in a closing's first reading.
    public struct Limit: Sendable, Equatable {
        public let slot: String
        /// The width as read; nil when the provider sent none.
        public let seconds: Int?
        /// Unix seconds; nil when the reading had none.
        public let reset: Int?

        public init(slot: String, seconds: Int?, reset: Int?) {
            self.slot = slot
            self.seconds = seconds
            self.reset = reset
        }

        /// The width to reason with: a secondary with none is seven days (Claude states none). A
        /// primary with none stays unknown, and the monthly limit has no width.
        public var effectiveSeconds: Int? { StopReader.effectiveWidth(slot: slot, seconds: seconds) }
        /// The five-hour limit: a primary of 18 000 s.
        public var isFiveHour: Bool { slot == "primary" && seconds == 18_000 }
        /// The seven-day limit, in either slot.
        public var isSevenDay: Bool { slot != "monthly" && effectiveSeconds == 604_800 }
    }

    public enum Length: Sendable, Equatable {
        /// Seconds from the closing's first reading to the first reading with access.
        case known(seconds: Int)
        /// The last reading is in it, at most 10 minutes old, and not every limit holding it has
        /// passed its reset.
        case stillClosed
        case unknown
    }

    public struct Closing: Sendable, Equatable {
        /// Unix seconds: the first reading of closed access.
        public let startAt: Int
        /// No reading showed access open in the 10 minutes before it.
        public let alreadyUnderWay: Bool
        /// The account limits at 100 % in its first reading, with their resets. Never changes.
        public let cause: [Limit]
        /// The limit the row names: the latest reset among the cause's limits read inside their
        /// own window; none where every one was read after its reset. With no limit at 100 % (a
        /// flag or a goal alone), the monthly limit on a Spend control stop that has one, else the primary
        /// window by its width; `namedFromSignal` is then true, and it counts as no 5-hour day.
        public let named: Limit?
        public let namedFromSignal: Bool
        /// Unix seconds: the first reading with access, when one ended it.
        public let endedAt: Int?
        public let length: Length
        /// Unix seconds, only while `.stillClosed`: until when the readings prove access closed.
        /// The earlier of 10 minutes after the older of its two proofs (the last reading showing
        /// it closed, and the last reading) and, when every limit holding it has a reset, 60 s
        /// after the latest of those.
        public let closedProvenUntil: Int?

        /// The cause's limits read inside their own window: a first reading taken after a limit's
        /// reset proves nothing of that limit, even where the live state still held it spent.
        public var readCause: [Limit] { cause.filter { $0.reset.map { startAt <= $0 } ?? true } }
        /// A day the five-hour limit closed access: the five-hour limit is in its read cause.
        public var isFiveHourClosing: Bool { readCause.contains(where: \.isFiveHour) }
        /// The seven-day limit closed access: it is in the read cause.
        public var isSevenDayClosing: Bool { readCause.contains(where: \.isSevenDay) }
    }

    public struct Stop: Sendable, Equatable {
        public let kind: Kind
        /// Unix seconds: the first and the last blocked reading.
        public let startAt: Int
        public let lastBlockedAt: Int
        /// Unix seconds: the first clear reading after it, when one ended it.
        public let endedAt: Int?
        /// It ended where a proven reopening started the next stop, with no reading in between.
        public let endedByReopening: Bool
        /// The ids of its runs, in order.
        public let runIDs: [Int64]
        public let closings: [Closing]
        /// Credit spending rose while it held (ruling 29 d), worked out once from its own readings
        /// (`StopReader.creditsRose(in:)`).
        public let creditsRose: Bool

        /// A stop whose access never closed: the limit was spent and work went on, paid for.
        public var continuedOnCreditsThroughout: Bool { closings.isEmpty }
    }

    /// Credit spending rose while a stop held (ruling 29 d), from its own readings only: a live
    /// credits figure read inside the stop above an earlier one read inside it, in one currency.
    /// A rise the readings can't place inside the stop (from a figure read before it, or one first
    /// seen at the clear reading after it) is none: credits were only available. Credits merely
    /// switched on, or a figure that never moved, show no rise; a figure below the one before it
    /// begins a new month and is no rise either.
    static func creditsRose(in stopRuns: ArraySlice<ReadingRun>, from start: Int, to end: Int) -> Bool {
        var figures: [(at: Int, amount: Decimal, currency: String)] = []
        for run in stopRuns {
            for (text, at) in [(run.creditsFirst, run.creditsFirstAt), (run.creditsLast, run.creditsLastAt)] {
                guard let text, let at, at >= start, at <= end,
                      let amount = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else { continue }
                figures.append((at, amount, run.creditsCurrency ?? ""))
            }
        }
        var before: [String: Decimal] = [:]
        for figure in figures.sorted(by: { $0.at < $1.at }) {
            if let last = before[figure.currency], figure.amount > last { return true }
            before[figure.currency] = figure.amount
        }
        return false
    }

    /// Ten minutes: the state's own TTL for a cached reading.
    public static let freshSeconds = 600
    static let tolerance = Int(QuotaSnapshot.resetJitterTolerance)

    // MARK: Reading

    public static func stops(runs: [ReadingRun], now: Date) -> [Stop] {
        let nowSeconds = Int(now.timeIntervalSince1970)
        // Stops as ranges of run indices, each with what ended it.
        var groups: [(range: ClosedRange<Int>, clearEnd: Int?, byReopening: Bool)] = []
        var start: Int?
        for (index, run) in runs.enumerated() {
            if !run.blocked {
                if let s = start {
                    groups.append((s...(index - 1), index, false))
                    start = nil
                }
                continue
            }
            if let s = start, reopeningIsProven(before: runs[index - 1], after: run) {
                groups.append((s...(index - 1), nil, true))
                start = index
            } else if start == nil {
                start = index
            }
        }
        if let s = start { groups.append((s...(runs.count - 1), nil, false)) }

        // Access per run, in order: not reported takes the run before it in the same stop.
        var access = runs.map { $0.blocked ? Access.closed : Access.open }
        for group in groups {
            var previous: Access?
            for index in group.range {
                let run = runs[index]
                let own: Access?
                switch run.creditsPaying {
                case true?: own = .openOnCredits
                case false?: own = .closed
                case nil: own = nil
                }
                access[index] = own ?? previous ?? .closed
                previous = access[index]
            }
        }

        return groups.map { group in
            let stopRuns = group.range.map { runs[$0] }
            let spendControl = stopRuns.contains { run in
                run.signals.contains(.spendControl)
                    || run.limits.contains { $0.slot == "monthly" && $0.spent }
            }
            let isLastStop = group.range.upperBound == runs.count - 1
            var closings: [Closing] = []
            var index = group.range.lowerBound
            while index <= group.range.upperBound {
                guard access[index] == .closed else { index += 1; continue }
                let first = index
                var last = index
                while last + 1 <= group.range.upperBound, access[last + 1] == .closed { last += 1 }
                // The run that ended it: the next in the stop (open on credits), or the clear run.
                let end: Int? = last + 1 <= group.range.upperBound ? last + 1 : group.clearEnd
                closings.append(closing(
                    runs: runs, access: access, first: first, last: last, end: end,
                    stillOpenAtEnd: isLastStop && end == nil && !group.byReopening,
                    spendControl: spendControl, now: nowSeconds))
                index = last + 1
            }
            let startAt = stopRuns[0].firstAt, lastBlockedAt = stopRuns.last!.lastAt
            return Stop(
                kind: spendControl ? .spendControl : .overQuota,
                startAt: startAt,
                lastBlockedAt: lastBlockedAt,
                endedAt: group.clearEnd.map { runs[$0].firstAt },
                endedByReopening: group.byReopening,
                runIDs: stopRuns.compactMap(\.id),
                closings: closings,
                creditsRose: creditsRose(in: runs[group.range], from: startAt, to: lastBlockedAt))
        }
    }

    // MARK: One closing

    private static func closing(runs: [ReadingRun], access: [Access], first: Int, last: Int,
                                end: Int?, stillOpenAtEnd: Bool, spendControl: Bool,
                                now: Int) -> Closing {
        let start = runs[first]
        // Already under way: no reading showed access open in the 10 minutes before it.
        var underWay = true
        if first > 0, access[first - 1] != .closed {
            let gap = start.firstAt - runs[first - 1].lastAt
            underWay = !isFresh(gap)
        }

        let cause = start.limits
            .filter { !$0.isModel && $0.spent }
            .map { Limit(slot: $0.slot, seconds: $0.seconds, reset: $0.first.reset) }
        // The row names only a limit its first reading proves: one read inside its own window. A
        // closing whose every limit at 100 % was read after its reset stays a closing (access was
        // closed) and names none.
        var named = latestReset(cause.filter { $0.reset.map { start.firstAt <= $0 } ?? true })
        var fromSignal = false
        if named == nil, cause.isEmpty {
            fromSignal = true
            let account = start.limits.filter { !$0.isModel }
            let pick = (spendControl ? account.first { $0.slot == "monthly" } : nil)
                ?? account.first { $0.slot == "primary" }
            named = pick.map { Limit(slot: $0.slot, seconds: $0.seconds, reset: $0.first.reset) }
        }

        let closed = Array(runs[first...last])
        let length: Length
        var provenUntil: Int?
        if let end {
            length = lengthOfEnded(runs: runs, closed: closed, first: first, end: end)
        } else if stillOpenAtEnd {
            let still = isStillClosed(closed: closed, now: now)
            length = still ? .stillClosed : .unknown
            if still { provenUntil = closedProvenUntil(closed: closed) }
        } else {
            // Ended by a proven reopening that nobody read.
            length = .unknown
        }
        return Closing(startAt: start.firstAt, alreadyUnderWay: underWay, cause: cause,
                       named: named, namedFromSignal: fromSignal,
                       endedAt: end.map { runs[$0].firstAt }, length: length,
                       closedProvenUntil: provenUntil)
    }

    /// See `Closing.closedProvenUntil`. Called only for a closing `isStillClosed` accepted.
    private static func closedProvenUntil(closed: [ReadingRun]) -> Int? {
        guard let lastShown = showingClosed(closed, endedByClear: nil).last,
              let lastRun = closed.last else { return nil }
        var until = min(lastShown.lastAt, lastRun.lastAt) + freshSeconds
        let resets = lastRun.spentAccountLimits.map(\.last.reset)
        if !resets.isEmpty, let latest = resets.compactMap({ $0 }).max(),
           !resets.contains(where: { $0 == nil }) {
            until = min(until, latest + tolerance)
        }
        return until
    }

    /// The readings that show access closed: a blocked reading with credits not paying. Where no
    /// reading of the closing reported credits, any blocked reading will do if a clear one ends it,
    /// and none if paying does.
    private static func showingClosed(_ closed: [ReadingRun], endedByClear: Bool?) -> [ReadingRun] {
        if closed.contains(where: { $0.creditsPaying != nil }) {
            return closed.filter { $0.creditsPaying == false }
        }
        return endedByClear == false ? [] : closed
    }

    private static func lengthOfEnded(runs: [ReadingRun], closed: [ReadingRun], first: Int,
                                      end: Int) -> Length {
        let ending = runs[end]
        // A clock that went back anywhere from the run before it to the reading that ends it.
        for index in max(first, 1)...end where runs[index].firstAt < runs[index - 1].lastAt {
            return .unknown
        }
        guard let lastShown = showingClosed(closed, endedByClear: !ending.blocked).last,
              isFresh(ending.firstAt - lastShown.lastAt) else { return .unknown }
        // Every longer gap inside it has one limit at 100 % in the same window on both sides.
        for (a, b) in zip(closed, closed.dropFirst()) where b.firstAt - a.lastAt > freshSeconds {
            guard heldAcross(a, b) else { return .unknown }
        }
        return .known(seconds: ending.firstAt - closed[0].firstAt)
    }

    /// Still closed: such a reading is at most 10 minutes old, and the resets of the limits spent
    /// in the last reading (not those of its cause) have not all passed. With no limit spent there,
    /// the flag or the goal in that reading holds it.
    /// An age is fresh only when it is not negative: a reading from the future, or one read before
    /// the clock went back, is not evidence of now.
    private static func isStillClosed(closed: [ReadingRun], now: Int) -> Bool {
        guard let lastShown = showingClosed(closed, endedByClear: nil).last,
              let shownIndex = closed.lastIndex(of: lastShown),
              isFresh(now - lastShown.lastAt),
              let lastRun = closed.last, lastRun.blocked,
              isFresh(now - lastRun.lastAt) else { return false }
        // No clock that went back between the evidence relied on and the last reading.
        for index in closed.indices.dropFirst() where index > shownIndex
            && closed[index].firstAt < closed[index - 1].lastAt {
            return false
        }
        let holding = lastRun.spentAccountLimits
        if holding.isEmpty { return true }
        return holding.contains { limit in
            guard let reset = limit.last.reset else { return true }
            return now - reset <= tolerance
        }
    }

    // MARK: Windows

    /// At most 10 minutes, and never negative.
    static func isFresh(_ age: Int) -> Bool { age >= 0 && age <= freshSeconds }

    static func effectiveWidth(slot: String, seconds: Int?) -> Int? {
        if slot == "monthly" { return nil }
        if let seconds { return seconds }
        return slot == "secondary" ? 604_800 : nil
    }

    /// How a limit's later reading stands to its earlier one.
    enum WindowRelation: Equatable { case same, new, unknown }

    /// The later reading's window against the earlier one's, by the later reading's own width,
    /// never one borrowed from the earlier reading. The same deadline, give or take 60 s, is the
    /// same window. Otherwise a known width decides: the later window starts (its reset less its
    /// width) no earlier than the old reset, give or take 60 s, and it is new; earlier, and it is
    /// the same window with a moved deadline. The monthly limit has no width: a later reset, once
    /// the old one passed, is a new window. A missing reset, or a primary with no width, leaves it
    /// unknown: that proves no reopening and bridges no long gap.
    static func relation(slot: String, laterSeconds: Int?, old: Int?, new: Int?,
                         at: Int) -> WindowRelation {
        guard let old, let new else { return .unknown }
        if abs(new - old) <= tolerance { return .same }
        if slot == "monthly" {
            return new > old + tolerance && at > old + tolerance ? .new : .unknown
        }
        guard let width = effectiveWidth(slot: slot, seconds: laterSeconds) else { return .unknown }
        return new - width >= old - tolerance ? .new : .same
    }

    /// One account limit spent in the same window, proven, at the end of `a` and the start of `b`.
    static func heldAcross(_ a: ReadingRun, _ b: ReadingRun) -> Bool {
        let after = Dictionary(b.limits.filter { !$0.isModel }.map { ($0.key, $0) },
                               uniquingKeysWith: { x, _ in x })
        return a.spentAccountLimits.contains { limit in
            guard let later = after[limit.key], later.spent else { return false }
            return relation(slot: limit.slot, laterSeconds: later.seconds,
                            old: limit.last.reset, new: later.first.reset, at: b.firstAt) == .same
        }
    }

    /// Two blocked runs side by side are two stops only when a reopening is proven: every account
    /// limit at 100 % before has passed its reset and is not still at 100 % in the same window;
    /// and at least one limit is at 100 % after, each of them below 100 % before or in a new
    /// window. A block known only from a signal proves nothing.
    static func reopeningIsProven(before a: ReadingRun, after b: ReadingRun) -> Bool {
        let spent = a.spentAccountLimits
        let now = b.spentAccountLimits
        guard !spent.isEmpty, !now.isEmpty else { return false }
        let earlier = Dictionary(a.limits.filter { !$0.isModel }.map { ($0.key, $0) },
                                 uniquingKeysWith: { x, _ in x })
        let later = Dictionary(b.limits.filter { !$0.isModel }.map { ($0.key, $0) },
                               uniquingKeysWith: { x, _ in x })
        for limit in spent {
            guard let reset = limit.last.reset, b.firstAt > reset + tolerance else { return false }
            if let same = later[limit.key], same.spent,
               relation(slot: limit.slot, laterSeconds: same.seconds, old: reset,
                        new: same.first.reset, at: b.firstAt) != .new {
                return false
            }
        }
        for limit in now {
            guard let before = earlier[limit.key] else { return false }
            let wasBelow = before.last.percent.map { $0 < StateEngine.overQuotaUtil } ?? false
            let newWindow = relation(slot: limit.slot, laterSeconds: limit.seconds,
                                     old: before.last.reset, new: limit.first.reset,
                                     at: b.firstAt) == .new
            guard wasBelow || newWindow else { return false }
        }
        return true
    }

    /// The limit with the latest reset; limits without one come after those with one, the monthly
    /// limit first, then the weekly, then the primary.
    static func latestReset(_ limits: [Limit]) -> Limit? {
        let order = ["monthly": 0, "secondary": 1, "primary": 2]
        return limits.min { x, y in
            switch (x.reset, y.reset) {
            case let (a?, b?): return a != b ? a > b : (order[x.slot] ?? 3) < (order[y.slot] ?? 3)
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return (order[x.slot] ?? 3) < (order[y.slot] ?? 3)
            }
        }
    }
}
