import Foundation

/// Which saved Codex week belongs to a recorded weekly window, and whether the history request
/// still has something to ask for (docs/spec/usage-breakdown.md, "Weeks and their two ends",
/// "When it is asked"). Pure over what one store read returned: the account's saved weeks and
/// its recorded windows. The screen and the schedule both go through here.
public enum CodexWeekMatch {

    /// What the saved weeks say about one recorded window.
    public enum Result: Sendable, Equatable {
        case matched(CodexWeekReport)
        /// No saved week matches the window.
        case noReport
        /// A saved week's end is within 60 seconds of more than one recorded window, or two
        /// saved weeks match the same window: nothing is claimed.
        case ambiguous
    }

    /// The tolerance on a reset (quota readings, "Resets").
    static let tolerance = QuotaSnapshot.resetJitterTolerance

    /// The saved week of `window`. A week matches when it is week-wide, its width is the
    /// record's (seven days when the record reports none), and its scheduled end (its start
    /// plus its width; its own end only when it sends no start) is within 60 seconds, inclusive,
    /// of `window`'s scheduled reset and of no other record in `records`. The match uses the
    /// scheduled end, so a week cut short is matched by the end it was scheduled to have.
    public static func report(for window: SQLiteStore.WeeklyWindowRecord,
                              among reports: [CodexWeekReport],
                              records: [SQLiteStore.WeeklyWindowRecord]) -> Result {
        var matched: [CodexWeekReport] = []
        var ambiguous = false
        for report in reports where report.isWeekWide {
            guard let end = report.scheduledEnd else { continue }
            let close = records.filter { isNear(end, $0) }
            guard close.contains(where: { $0.id == window.id }) else { continue }
            guard close.count == 1 else { ambiguous = true; continue }
            guard (window.windowSeconds ?? QuotaSnapshot.weeklyWindowSeconds) == report.width
            else { continue }
            matched.append(report)
        }
        if matched.count == 1 { return .matched(matched[0]) }
        if matched.count > 1 || ambiguous { return .ambiguous }
        return .noReport
    }

    private static func isNear(_ end: Date, _ record: SQLiteStore.WeeklyWindowRecord) -> Bool {
        let reset = record.scheduledResetExact ?? record.scheduledResetAt
        return abs(end.timeIntervalSince(reset)) <= tolerance
    }

    /// The previous Codex week as OpenAI defines it (Decided 32): the newest finished week Kvotar
    /// knows of, from its record of weekly windows or OpenAI's saved weeks, whatever the gap
    /// before `This week`. Returned with its bounds and its saved week together, so the screen
    /// and the history gate rest on the same choice.
    public struct LastWeek: Sendable, Equatable {
        public enum Bounds: Sendable, Equatable {
            /// The week's own dates.
            case interval(DateInterval)
            /// No usable dates (a saved week with no start, or dates that do not fit before
            /// `This week`): the seven days before `This week`, with no products.
            case assumed
        }
        public let bounds: Bounds
        /// The recorded window, when the week is one.
        public let record: SQLiteStore.WeeklyWindowRecord?
        /// The saved week that is this week's report, when there is one.
        public let report: CodexWeekReport?
        /// The end the week was ranked by, and the one its age is counted from.
        public let end: Date

        public init(bounds: Bounds, record: SQLiteStore.WeeklyWindowRecord?,
                    report: CodexWeekReport?, end: Date) {
            self.bounds = bounds
            self.record = record
            self.report = report
            self.end = end
        }
    }

    /// Which week `Last week` is: one week, none known, or two weeks that could each be it.
    public enum LastWeekChoice: Sendable, Equatable {
        case week(LastWeek)
        case none
        case ambiguous
    }

    /// Picks Codex's `Last week` from one store read.
    ///
    /// 1. Candidates. A record other than `current` that has finished (an observed end, or a
    ///    scheduled reset at or before both `now` and `thisWeekStart`)
    ///    and whose scheduled reset is more than 60 s before the current window's (`current`'s,
    ///    else `readingReset`). A saved week that is week-wide, has an end at most 60 s past
    ///    `thisWeekStart`, and matches no record, or only a non-current record that is not a
    ///    candidate and belongs to an earlier week (its reset more than 60 s before
    ///    `readingReset`); one that matches a candidate record is that record's week. With no
    ///    `thisWeekStart`, records only.
    /// 2. The newest by end wins: a record's end (observed, else scheduled), a saved week's
    ///    `ends_at`.
    /// 3. Another candidate ending within 60 s of the winner, or two saved weeks matching the
    ///    winning record (or the unfinished record a winning saved week matches), make the
    ///    choice ambiguous. An older tie does not matter.
    /// 4. A record's bounds are its own, with its matched saved week. A saved week's are its
    ///    start to its end, the end clamped to `thisWeekStart` so no request counts in both
    ///    weeks; with no start, or a start not before that end, they are assumed.
    public static func lastWeek(current: SQLiteStore.WeeklyWindowRecord?, readingReset: Date,
                                records: [SQLiteStore.WeeklyWindowRecord],
                                reports: [CodexWeekReport], thisWeekStart: Date?,
                                now: Date) -> LastWeekChoice {
        enum Candidate {
            case record(SQLiteStore.WeeklyWindowRecord)
            /// `of`: the unfinished record of an earlier week the report alone matches.
            case report(CodexWeekReport, end: Date, of: SQLiteStore.WeeklyWindowRecord?)
            var end: Date {
                switch self {
                case .record(let record): return record.end
                case .report(_, let end, _): return end
                }
            }
        }
        let currentReset = current.map { $0.scheduledResetExact ?? $0.scheduledResetAt }
            ?? readingReset
        var candidates: [Candidate] = records.compactMap { record in
            guard record.id != current?.id else { return nil }
            let reset = record.scheduledResetExact ?? record.scheduledResetAt
            guard reset < currentReset.addingTimeInterval(-tolerance) else { return nil }
            // A scheduled end counts only on the previous side of the boundary (exact
            // adjacency included), so the record's end never runs into `This week`.
            let finished = record.observedEndAt != nil
                || (reset <= now && thisWeekStart.map { reset <= $0 } ?? true)
            return finished ? .record(record) : nil
        }
        if let thisWeekStart {
            let eligible = Set(candidates.compactMap { candidate -> Int64? in
                if case .record(let record) = candidate { return record.id }
                return nil
            })
            for report in reports where report.isWeekWide {
                guard let end = report.endsAt,
                      end <= thisWeekStart.addingTimeInterval(tolerance),
                      let scheduled = report.scheduledEnd else { continue }
                let close = records.filter { isNear(scheduled, $0) }
                // A report matching an eligible record is that record's week; one matching the
                // current record, or any record within 60 s of the reading's own reset (a
                // restored poll finds no linked current record), is this week's; one near two records claims nothing.
                // One whose only match is an earlier week's record that has not finished (its
                // replacement's write was lost) is taken on its own dates, so that record never
                // hides it; it keeps that record, so two such reports stay ambiguous.
                if let only = close.first {
                    let onlyReset = only.scheduledResetExact ?? only.scheduledResetAt
                    guard close.count == 1, only.id != current?.id,
                          onlyReset < readingReset.addingTimeInterval(-tolerance),
                          !eligible.contains(only.id) else { continue }
                }
                candidates.append(.report(report, end: end, of: close.first))
            }
        }
        guard let winner = candidates.max(by: { $0.end < $1.end }) else { return .none }
        let ties = candidates.filter {
            abs($0.end.timeIntervalSince(winner.end)) <= tolerance
        }
        guard ties.count == 1 else { return .ambiguous }
        switch winner {
        case .record(let record):
            let report: CodexWeekReport?
            switch self.report(for: record, among: reports, records: records) {
            case .matched(let matched): report = matched
            case .noReport: report = nil
            case .ambiguous: return .ambiguous
            }
            return .week(LastWeek(bounds: .interval(DateInterval(
                                      start: record.periodStart,
                                      end: max(record.periodStart, record.periodEnd))),
                                  record: record, report: report, end: record.end))
        case .report(let report, let end, let record):
            if let record, case .ambiguous = self.report(for: record, among: reports,
                                                         records: records) {
                return .ambiguous
            }
            var bounds = LastWeek.Bounds.assumed
            if let start = report.startsAt, let thisWeekStart {
                let clamped = min(end, thisWeekStart)
                if start < clamped { bounds = .interval(DateInterval(start: start, end: clamped)) }
            }
            return .week(LastWeek(bounds: bounds, record: nil, report: report, end: end))
        }
    }

    /// Why the history request has, or has not, something to ask for.
    public enum Need: Sendable, Equatable {
        /// Something is missing: ask.
        case missing
        /// `Last week`'s saved week is complete and nothing else awaits revision.
        case nothingMissing
        /// A match or the choice of `Last week` is ambiguous: nothing is claimed or asked.
        case ambiguous
        /// `Last week` ended more than seven days ago without a complete report.
        case agedOut

        /// The reason the log names when nothing is asked; `nil` when something is missing.
        public var logReason: String? {
            switch self {
            case .missing: return nil
            case .nothingMissing: return "nothing_missing"
            case .ambiguous: return "ambiguous"
            case .agedOut: return "aged_out"
            }
        }
    }

    /// Whether the history request has something to ask for, from the same choice the screen
    /// uses (`lastWeek`), in this order: an unfinished saved week ended at most seven days before
    /// `now` whose scheduled end is near two records vetoes; an ambiguous choice asks for
    /// nothing; any other unfinished saved week ended at most seven days ago asks; then `Last
    /// week` itself: a complete report closes the gate, a missing or unfinished one asks until
    /// seven days after the week's chosen end. Nothing known at all asks. A failed or ambiguous
    /// lookup never reaches here.
    public static func need(choice: LastWeekChoice, reports: [CodexWeekReport],
                            records: [SQLiteStore.WeeklyWindowRecord], now: Date) -> Need {
        let week = 7 * 86_400.0
        let awaiting = reports.filter { report in
            guard !report.isComplete, let end = report.endsAt else { return false }
            return now.timeIntervalSince(end) <= week
        }
        let awaitingAmbiguous = awaiting.contains { report in
            guard report.isWeekWide, let end = report.scheduledEnd else { return false }
            return records.filter { isNear(end, $0) }.count > 1
        }
        if awaitingAmbiguous { return .ambiguous }
        switch choice {
        case .ambiguous:
            return .ambiguous
        case .none:
            return .missing
        case .week(let last):
            // The selected week's own report is judged once below, by the week's chosen end.
            if awaiting.contains(where: { $0.periodId != last.report?.periodId }) {
                return .missing
            }
            if last.report?.isComplete == true { return .nothingMissing }
            return now.timeIntervalSince(last.end) <= week ? .missing : .agedOut
        }
    }

    /// `need(…) == .missing`.
    public static func missing(choice: LastWeekChoice, reports: [CodexWeekReport],
                               records: [SQLiteStore.WeeklyWindowRecord], now: Date) -> Bool {
        need(choice: choice, reports: reports, records: records, now: now) == .missing
    }
}

/// The parts of the history gate the coordinator samples (docs/spec/usage-breakdown.md, "When
/// it is asked"). Pure; the setting and the per-account record are checked again by
/// `SQLiteStore.beginHistoryAttempt`, in the transaction that reserves the attempt.
public struct CodexHistoryGate: Sendable, Equatable {
    /// The live reading's account is identified.
    public var identified: Bool
    /// The adapter holds a binding for that reading: a proven reading of a sign-in file that
    /// names a workspace.
    public var bound: Bool
    /// The cycle's ordinary poll succeeded.
    public var pollSucceeded: Bool
    /// A hold was pending before the cycle's poll.
    public var holdPending: Bool
    /// Polls were refused recently, sampled before the cycle's poll.
    public var refusedRecently: Bool
    /// The first successful poll of a launch, a poll that activated an account, or a poll whose
    /// wait was replaced by a reset-boundary check.
    public var busy: Bool
    /// A store exists.
    public var hasStore: Bool

    public init(identified: Bool, bound: Bool, pollSucceeded: Bool, holdPending: Bool,
                refusedRecently: Bool, busy: Bool, hasStore: Bool) {
        self.identified = identified
        self.bound = bound
        self.pollSucceeded = pollSucceeded
        self.holdPending = holdPending
        self.refusedRecently = refusedRecently
        self.busy = busy
        self.hasStore = hasStore
    }

    /// Whether the cycle may go on to look for something missing.
    public var open: Bool {
        identified && bound && pollSucceeded && !holdPending && !refusedRecently && !busy
            && hasStore
    }

    /// The first closed reason, for the log; `nil` when open.
    public var closedReason: String? {
        if !hasStore { return "no_store" }
        if !identified { return "not_identified" }
        if !bound { return "no_binding" }
        if !pollSucceeded { return "poll_failed" }
        if holdPending { return "hold" }
        if refusedRecently { return "refused_recently" }
        if busy { return "busy" }
        return nil
    }
}
