import Foundation

// Codex's finished weeks by product (docs/spec/usage-breakdown.md, "Codex's weekly history"):
// what one history reply carries after decoding, one saved week, and how one request ended.
// Every figure is OpenAI's, in basis points of the weekly limit; nothing here names a user, a
// workspace or a token.

/// One finished weekly period as OpenAI reported it, and as Kvotar saves it.
public struct CodexWeekReport: Sendable, Equatable {

    /// One row of the `surface` group, in OpenAI's order.
    public struct Row: Sendable, Equatable {
        public let key: String
        /// Basis points of the weekly limit; `nil` when OpenAI sent no figure for the row.
        public let basisPoints: Double?

        public init(key: String, basisPoints: Double?) {
            self.key = key
            self.basisPoints = basisPoints
        }
    }

    /// OpenAI's own id for the period: with the account, what makes one saved period.
    public let periodId: String
    public let plan: String?
    public let startsAt: Date?
    public let endsAt: Date?
    /// The window's length in seconds, `nil` when the reply gave none.
    public let windowSeconds: Int?
    /// The period's total; `nil` when OpenAI sent none ("unavailable", never zero).
    public let usedBasisPoints: Double?
    /// Whether a `surface` group came at all. A missing group is "unavailable", not an empty list.
    public let hasSurfaceGroup: Bool
    public let rows: [Row]
    /// `accounting_complete` of this period: `true` means final, anything else awaits revision.
    public let accountingComplete: Bool?
    /// The reply's own `data_as_of`, `approximate` and `coverage_complete`.
    public let dataAsOf: Date?
    public let approximate: Bool?
    public let coverageComplete: Bool?
    /// When Kvotar read the reply.
    public let readAt: Date

    public init(periodId: String, plan: String?, startsAt: Date?, endsAt: Date?,
                windowSeconds: Int?, usedBasisPoints: Double?, hasSurfaceGroup: Bool,
                rows: [Row], accountingComplete: Bool?, dataAsOf: Date?, approximate: Bool?,
                coverageComplete: Bool?, readAt: Date) {
        self.periodId = periodId
        self.plan = plan
        self.startsAt = startsAt
        self.endsAt = endsAt
        self.windowSeconds = windowSeconds
        self.usedBasisPoints = usedBasisPoints
        self.hasSurfaceGroup = hasSurfaceGroup
        self.rows = rows
        self.accountingComplete = accountingComplete
        self.dataAsOf = dataAsOf
        self.approximate = approximate
        self.coverageComplete = coverageComplete
        self.readAt = readAt
    }

    /// A week has a product view only with a total and a `surface` group.
    public var hasProductView: Bool { usedBasisPoints != nil && hasSurfaceGroup }

    /// Final: OpenAI said its accounting is complete. Never replaced once saved.
    public var isComplete: Bool { accountingComplete == true }

    /// The period's length, seven days when the reply names none.
    public var width: Int { windowSeconds ?? QuotaSnapshot.weeklyWindowSeconds }

    /// Whether the period is a week wide by the length it reports.
    public var isWeekWide: Bool { windowSeconds == QuotaSnapshot.weeklyWindowSeconds }

    /// The end the period was scheduled to have: its start plus its width, or its own end only
    /// when it sends no start. A week cut short keeps its scheduled end, which is what matches it
    /// to a recorded window.
    public var scheduledEnd: Date? {
        if let startsAt { return startsAt.addingTimeInterval(TimeInterval(width)) }
        return endsAt
    }

    /// The rows as the product view draws them, a percent of the limit each: basis points over
    /// 100, converted once here. The display name comes from the formatter, so the key is kept.
    public var splitRows: [WeeklySplit.Row] {
        rows.compactMap {
            WeeklySplit.Row(key: $0.key, displayName: nil,
                            percentOfLimit: $0.basisPoints.map { $0 / 100 },
                            percentOfUsage: nil)
        }
    }

    /// The total as a percent of the limit, `nil` when OpenAI sent none.
    public var usedPercent: Double? { usedBasisPoints.map { $0 / 100 } }

    /// Whether this revision may replace `saved`, a saved revision of the same period: never a
    /// complete one; otherwise only newer data, a later `data_as_of` or the same one read later.
    /// With no `data_as_of` on either side the later read wins; a revision with none never
    /// replaces one that has it.
    public func replaces(_ saved: CodexWeekReport) -> Bool {
        guard !saved.isComplete else { return false }
        switch (dataAsOf, saved.dataAsOf) {
        case (let new?, let old?):
            if new != old { return new > old }
            return readAt > saved.readAt
        case (nil, .some):
            return false
        case (.some, nil):
            return true
        case (nil, nil):
            return readAt > saved.readAt
        }
    }
}

/// One decoded history reply: its periods (each decoded on its own; a bad one is dropped, not
/// the list) and the counts the log records.
public struct CodexHistoryReply: Sendable, Equatable {
    public let periods: [CodexWeekReport]
    /// Periods the reply listed that did not decode or had no usable id.
    public let dropped: Int

    public init(periods: [CodexWeekReport], dropped: Int) {
        self.periods = periods
        self.dropped = dropped
    }
}

/// How one history request ended, before anything is saved.
public enum CodexHistoryOutcome: Sendable, Equatable {
    /// A 2xx that decoded.
    case reply(CodexHistoryReply)
    /// 404: "no report for this account".
    case noReport
    /// 401 or 403: the read stops for this sign-in.
    case refused(status: Int)
    /// 429, with `Retry-After` as sent (`nil` when absent).
    case rateLimited(retryAfter: Int?)
    /// A timeout, a 3xx, a 5xx, any other status, or a body that does not decode. A fixed
    /// category for the log; the last good saved report stays.
    case failed(category: String)
    /// Nothing may be acted on: the sign-in changed before the request or while it ran, or the
    /// request was abandoned. Nothing is saved and no wait is installed.
    case discarded(reason: String)

    /// The fixed category the log line names, never an id or a figure.
    public var logCategory: String {
        switch self {
        case .reply: return "reply"
        case .noReport: return "no_report"
        case .refused: return "refused"
        case .rateLimited: return "rate_limited"
        case .failed(let category): return category
        case .discarded(let reason): return "discarded_\(reason)"
        }
    }
}
