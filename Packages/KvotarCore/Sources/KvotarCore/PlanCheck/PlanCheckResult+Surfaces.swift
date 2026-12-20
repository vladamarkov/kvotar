import Foundation

/// What each surface of the window needs, as values without words (docs/spec/plan-check-v2.md,
/// "The user journey"): every limit's facts, one week's details, and the facts a request may
/// carry per limit. All read from the one record; nothing is worked out a second time.
extension PlanCheckResult {

    /// One limit at a glance: its window, its busiest reading, how often it filled and out of how
    /// many weeks, and the open period apart.
    public struct LimitFacts: Sendable, Equatable {
        public let limit: PlanCheckLimit
        /// The busiest completed week's highest reading of the plan now, new or counted older, and
        /// that week.
        public let busiest: (percent: Double, period: LimitWeeks.Week)?
        /// Completed weeks of the eight whose hit counts, or a rescue kept open.
        public let filledWeeks: Int
        /// Completed weeks of the eight with a figure: the denominator shown with `filledWeeks`.
        public let weeksWithFigure: Int
        public let weeks: Int
        /// Weeks of the eight with no figure, and why: a missing limit is not an unused one.
        public let missing: [PlanCheckHistory.Missing]
        public let open: PlanCheckHistory.Week?

        public static func == (a: Self, b: Self) -> Bool {
            a.limit == b.limit && a.busiest?.percent == b.busiest?.percent
                && a.busiest?.period == b.busiest?.period && a.filledWeeks == b.filledWeeks
                && a.weeksWithFigure == b.weeksWithFigure && a.weeks == b.weeks
                && a.missing == b.missing && a.open == b.open
        }
    }

    /// Every limit read, new or older, the account's first.
    public var limitFacts: [LimitFacts] {
        weeklyHistory.limits.map { record in
            let eight = Array(record.assessment)
            var busiest: (Double, LimitWeeks.Week)?
            for row in eight {
                // The new reading or the highest counted older one, whichever is higher.
                let value = [row.observed, row.countedPeak].compactMap { $0 }.max()
                if let value, value > (busiest?.0 ?? -1) { busiest = (value, row.period) }
            }
            return LimitFacts(
                limit: record.limit, busiest: busiest.map { (percent: $0.0, period: $0.1) },
                filledWeeks: eight.filter { $0.hit?.claim.counts == true || $0.rescued }.count,
                weeksWithFigure: eight.filter { $0.missing == nil }.count, weeks: eight.count,
                missing: eight.compactMap(\.missing), open: record.open)
        }
    }

    /// One limit in one week: its row, its readings, new and older, and its resets with the
    /// question each asks.
    public struct WeekDetail: Sendable, Equatable {
        public let row: PlanCheckHistory.Week
        /// The new readings: each run's first and last, in time order.
        public let readings: [LimitWeeks.Point]
        /// The older readings of the limit in the week, of whatever plan, in time order.
        public let older: [EarlyLook.Older.Reading]
        public let resets: [ResetEvent]
    }

    public func weekDetail(limit: PlanCheckLimit, period: LimitWeeks.Week) -> WeekDetail? {
        guard let record = weeklyHistory.record(limit),
              let row = ([record.open].compactMap { $0 } + record.completed).first(where: { $0.period == period })
        else { return nil }
        let inside = period.holds
        return WeekDetail(
            row: row,
            readings: evidence.weeks.limit(limit)?.points.filter { inside($0.at) } ?? [],
            older: (older?.readings ?? []).filter { $0.limit == limit && inside($0.at) }
                .sorted { $0.at < $1.at },
            // A reset that ended a Codex window belongs to the window it ended.
            resets: resets.filter { $0.reset.limit == limit && inside($0.reset.markAt) })
    }

    /// What a request may say of one limit: the weeks it filled, with closed access apart, and
    /// its busiest week, over the eight. Only limits with something to say.
    public struct RequestFacts: Sendable, Equatable {
        public let limit: PlanCheckLimit
        public let filled: [LimitWeeks.Week]
        public let closedAccess: [LimitWeeks.Week]
        public let onCredits: [LimitWeeks.Week]
        public let weeks: Int
    }

    public var requestFacts: [RequestFacts] {
        weeklyHistory.limits.compactMap { record in
            let eight = Array(record.assessment)
            let filled = eight.filter { $0.hit?.claim.counts == true || $0.rescued }.map(\.period)
            let closed = eight.filter(\.closedAccess).map(\.period)
            guard !filled.isEmpty || !closed.isEmpty else { return nil }
            return RequestFacts(limit: record.limit, filled: filled, closedAccess: closed,
                                onCredits: eight.filter(\.onCredits).map(\.period), weeks: eight.count)
        }
    }
}
