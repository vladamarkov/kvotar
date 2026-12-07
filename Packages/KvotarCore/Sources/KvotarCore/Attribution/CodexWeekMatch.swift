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

    /// Whether the history request has something to ask for, from the reading's weekly
    /// evidence. With an adjoining previous record: no saved week matches it, or the matched one
    /// is unfinished. With none: no saved week whose end, as OpenAI reported it, is within 60
    /// seconds of `thisWeekStart`. In both cases, also any saved week that is unfinished and
    /// ended at most seven days before `now`. An ambiguous match asks for nothing, checked
    /// first: the previous record's match, and any such unfinished week whose scheduled end is
    /// within 60 seconds of more than one recorded window. A failed or ambiguous lookup never
    /// reaches here. `thisWeekStart` is the boundary the screen uses: the current record's own
    /// start first, the live reading's otherwise.
    public static func missing(previous: SQLiteStore.WeeklyWindowRecord?,
                               reports: [CodexWeekReport],
                               records: [SQLiteStore.WeeklyWindowRecord],
                               thisWeekStart: Date?, now: Date) -> Bool {
        let previousMatch = previous.map { report(for: $0, among: reports, records: records) }
        if previousMatch == .ambiguous { return false }
        let awaiting = reports.filter { report in
            guard !report.isComplete, let end = report.endsAt else { return false }
            return now.timeIntervalSince(end) <= 7 * 86_400
        }
        let awaitingAmbiguous = awaiting.contains { report in
            guard report.isWeekWide, let end = report.scheduledEnd else { return false }
            return records.filter { isNear(end, $0) }.count > 1
        }
        if awaitingAmbiguous { return false }
        if !awaiting.isEmpty { return true }
        if let previousMatch {
            switch previousMatch {
            case .noReport: return true
            case .ambiguous: return false
            case .matched(let report): return !report.isComplete
            }
        }
        guard let thisWeekStart else { return false }
        return !reports.contains { report in
            guard let end = report.endsAt else { return false }
            return abs(end.timeIntervalSince(thisWeekStart)) <= tolerance
        }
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
