import Foundation

/// Which split a week of the Usage breakdown section has, resolved once for the reading being
/// published, from one consistent store read (docs/spec/usage-breakdown.md, "Two views", "By
/// product", "When there is no split"). It stays with that reading until the next one; nothing
/// about products is looked up at render time.
public enum ProductSplit: Sendable, Equatable {
    /// The reading's own split, which fits its window.
    case live(Live)
    /// The split saved for the week's window: `This week` when the reading carries none that
    /// fits, `Last week` always.
    case saved(Saved)
    /// Codex's `Last week`: the saved finished week of the week `Last week` names (Decided 32),
    /// with figures (a total and a `surface` group).
    case codexWeek(CodexWeek)
    /// The week is known and has no split: nothing in the reading and nothing saved.
    case none
    /// `Last week` assumed with no adjoining record: projects only, nothing about products.
    case assumedWeek
    /// Nothing can be said about products; the project view is drawn as it is.
    case unavailable(Reason)

    public enum Reason: Sendable, Equatable {
        /// The store read failed. The only reason that is retried, at the next read request.
        case readFailed
        /// The reading's reset matches two recorded windows.
        case ambiguousReset
        /// No weekly window with a usable reset.
        case unknownBounds
        /// An identified account whose store is unavailable.
        case noStore
        /// Codex: the reading on screen is not bound to a proven sign-in (a reading restored at
        /// launch, or one whose sign-in file names no workspace), so nothing saved is shown.
        case notBound
        /// Codex: saved weeks match the window ambiguously.
        case ambiguousReport
    }

    public struct CodexWeek: Sendable, Equatable {
        public let report: CodexWeekReport

        public init(report: CodexWeekReport) {
            self.report = report
        }
    }

    public struct Live: Sendable, Equatable {
        /// In the provider's order.
        public let rows: [WeeklySplit.Row]
        /// The reading's weekly used percent, when it has one.
        public let weeklyUsedPct: Double?
        /// When the reading was polled.
        public let polledAt: Date?
        /// The provider's own time for the split.
        public let asOf: Date?

        public init(rows: [WeeklySplit.Row], weeklyUsedPct: Double?, polledAt: Date?,
                    asOf: Date?) {
            self.rows = rows
            self.weeklyUsedPct = weeklyUsedPct
            self.polledAt = polledAt
            self.asOf = asOf
        }
    }

    public struct Saved: Sendable, Equatable {
        public let split: SQLiteStore.SavedWeeklySplit
        /// The week has closed (`Last week`).
        public let closed: Bool
        /// For a closed week: the record's last weekly meter reading and its time, `nil` when
        /// none is known.
        public let lastMeterPct: Double?
        public let lastMeterAt: Date?

        public init(split: SQLiteStore.SavedWeeklySplit, closed: Bool, lastMeterPct: Double?,
                    lastMeterAt: Date?) {
            self.split = split
            self.closed = closed
            self.lastMeterPct = lastMeterPct
            self.lastMeterAt = lastMeterAt
        }
    }

    /// The rows a product view draws, `nil` when the week has no split to draw.
    public var rows: [WeeklySplit.Row]? {
        switch self {
        case .live(let live): return live.rows
        case .saved(let saved): return saved.split.rows
        case .codexWeek(let week): return week.report.splitRows
        default: return nil
        }
    }

    /// Whether the week has a split to draw.
    public var hasSplit: Bool { rows != nil }

    /// Whether this result, found by a later resolution of the same reading, replaces whatever
    /// that reading's week held, even with equal evidence: a failed lookup or an ambiguous
    /// reset says nothing about products can be claimed now, so no earlier split or no-split
    /// line may stay on screen.
    public var overridesHeld: Bool {
        switch self {
        case .unavailable(.readFailed), .unavailable(.ambiguousReset): return true
        default: return false
        }
    }
}

/// What a week's product result was resolved for: the account, the window and whether the week
/// is recorded or assumed. A refresh of the spans keeps a week's products only while this still
/// fits; equal bounds alone are not enough.
public struct ProductEvidence: Sendable, Equatable {
    public enum Window: Sendable, Equatable {
        /// A recorded window, by its record's id.
        case record(Int64)
        /// Codex: a week known only from OpenAI's saved week, by OpenAI's period id.
        case report(String)
        /// No record: the reading's own weekly reset.
        case reading(Date)
        /// No weekly window at all.
        case none
    }

    public let account: AccountKey?
    public let window: Window
    public let recorded: Bool

    public init(account: AccountKey?, window: Window, recorded: Bool) {
        self.account = account
        self.window = window
        self.recorded = recorded
    }
}

/// One week's product split with the evidence it was resolved for.
public struct ProductResult: Sendable, Equatable {
    public let split: ProductSplit
    public let evidence: ProductEvidence

    public init(split: ProductSplit, evidence: ProductEvidence) {
        self.split = split
        self.evidence = evidence
    }
}

/// How the store read behind one reading's weeks went.
public enum WeeklyEvidenceRead: Sendable, Equatable {
    /// An account that is not identified: it has no record, so nothing was read.
    case unidentified
    /// No store to read; with no account either, nothing to read.
    case noStore
    /// The read failed.
    case failed
    /// The read succeeded; `nil` when the reading has no weekly window with a reset.
    case read(SQLiteStore.WeeklyProductEvidence?)
}

extension ProductSplit {
    /// The two weeks that can have a split.
    public static let weeks: [LocalReportPeriod] = [.thisWeek, .lastWeek]

    /// Reads the evidence for `snapshot` (the reading on screen, its expired windows already
    /// degraded) in one read. `includeRows: false` reads the windows only.
    public static func readEvidence(snapshot: QuotaSnapshot?, polledAt: Date?, restored: Bool,
                                    store: SQLiteStore?,
                                    includeRows: Bool = true) async -> WeeklyEvidenceRead {
        guard let snapshot, let account = snapshot.accountKey else { return .noStore }
        if account.isUnidentified { return .unidentified }
        guard let store else { return .noStore }
        do {
            return .read(try await store.weeklyProductEvidence(
                tool: snapshot.tool, account: account, reading: snapshot, restored: restored,
                polledAt: polledAt, includeRows: includeRows))
        } catch {
            return .failed
        }
    }

    /// The products of `period` (`This week` or `Last week`) for `snapshot`, the reading on screen
    /// with its expired windows degraded, from `read`. `nil` for any other period, and when
    /// `read` was made without rows and the week needs them.
    ///
    /// Rules. `This week`: the reading's own split when it fits its window; else the saved split
    /// of the found record; else `none`. A first sighting with no record is judged by the same
    /// validity rule against the account's other recorded starts; an unidentified account's
    /// split against no history. An ambiguous reset is unavailable, never a live split.
    /// `Last week`: the saved split of the adjoining record, closed; `none` when it has none;
    /// `assumedWeek` for an assumed week. Codex has no split in this version: its recorded
    /// weeks are `none`, so it gets its line.
    ///
    /// Codex: `This week` is `none` (no product line, Decided 28). `Last week` is the week
    /// `codexLast` chose (Decided 32). No known week, an ambiguous choice, or a week with no
    /// dates of its own is `assumedWeek`, whatever the binding. Otherwise it shows a saved
    /// finished week only for a reading bound to a proven sign-in (`codexBound`); unbound, it is
    /// `unavailable(.notBound)`: projects, no switch, no line. Bound: the week's saved report
    /// with figures; `none` (its line) when it has none or the report has no total or no
    /// `surface` group. Saved weeks that could not be read are a failed read; `nil` when the
    /// read was made without rows.
    public static func resolve(_ period: LocalReportPeriod, snapshot: QuotaSnapshot?,
                               polledAt: Date?, read: WeeklyEvidenceRead,
                               codexBound: Bool = false,
                               codexLast: CodexLastWeekRead? = nil) -> ProductResult? {
        guard weeks.contains(period) else { return nil }
        let account = snapshot?.accountKey
        func result(_ split: ProductSplit, _ window: ProductEvidence.Window,
                    recorded: Bool) -> ProductResult {
            ProductResult(split: split, evidence: ProductEvidence(account: account, window: window,
                                                                  recorded: recorded))
        }
        guard let snapshot, let weekly = snapshot.weeklyWindow else {
            return result(.unavailable(.unknownBounds), .none, recorded: false)
        }
        let readingWindow = ProductEvidence.Window.reading(weekly.resetsAt)
        let claude = snapshot.tool == .claude
        switch read {
        case .unidentified:
            guard period == .thisWeek else { return result(.assumedWeek, readingWindow, recorded: false) }
            // No history to judge against: the reading's own split, by the same rule.
            if claude, let polledAt, let split = snapshot.weeklySplit {
                let reset = Int(weekly.resetsAt.timeIntervalSince1970)
                let validity = split.validity(
                    reset: reset, acceptedStart: nil,
                    fallbackStart: reset - (weekly.windowSeconds ?? QuotaSnapshot.weeklyWindowSeconds),
                    otherStarts: [], polledAt: Int(polledAt.timeIntervalSince1970))
                if validity == .fits {
                    return result(.live(live(split, weekly: weekly, polledAt: polledAt)),
                                  readingWindow, recorded: false)
                }
            }
            return result(.none, readingWindow, recorded: false)
        case .noStore:
            return result(.unavailable(.noStore), readingWindow, recorded: false)
        case .failed:
            return result(.unavailable(.readFailed), readingWindow, recorded: false)
        case .read(nil):
            return result(.unavailable(.unknownBounds), .none, recorded: false)
        case .read(let evidence?):
            if period == .lastWeek, !claude, let codexLast {
                switch codexLast {
                case .notRead: return nil
                case .failed: return result(.unavailable(.readFailed), readingWindow, recorded: false)
                case .chosen(let choice):
                    guard case .week(let week) = choice, case .interval = week.bounds else {
                        return result(.assumedWeek, readingWindow, recorded: false)
                    }
                    let window = codexWindow(week) ?? readingWindow
                    guard codexBound else {
                        return result(.unavailable(.notBound), window, recorded: true)
                    }
                    return result(codexLastWeek(week.report.map { .matched($0) } ?? .noReport),
                                  window, recorded: true)
                }
            }
            switch (period, evidence.current) {
            case (.thisWeek, .ambiguous):
                return result(.unavailable(.ambiguousReset), readingWindow, recorded: false)
            case (.lastWeek, .ambiguous), (.lastWeek, .none):
                return result(.assumedWeek, readingWindow, recorded: false)
            case (.thisWeek, _) where claude && evidence.readingSplitFailed:
                // The reading's own split could not be judged: nothing is claimed.
                return result(.unavailable(.readFailed),
                              evidence.current.record.map { .record($0.id) } ?? readingWindow,
                              recorded: evidence.current.record != nil)
            case (.thisWeek, .none):
                if claude, evidence.readingSplit == .fits, let split = snapshot.weeklySplit {
                    return result(.live(live(split, weekly: weekly, polledAt: polledAt)),
                                  readingWindow, recorded: false)
                }
                return result(.none, readingWindow, recorded: false)
            case (.thisWeek, .found(let record)):
                let window = ProductEvidence.Window.record(record.id)
                guard claude else { return result(.none, window, recorded: true) }
                if evidence.readingSplit == .fits, let split = snapshot.weeklySplit {
                    return result(.live(live(split, weekly: weekly, polledAt: polledAt)),
                                  window, recorded: true)
                }
                switch evidence.currentSplit {
                case .notRead: return nil
                case .failed: return result(.unavailable(.readFailed), window, recorded: true)
                case .read(nil): return result(.none, window, recorded: true)
                case .read(let saved?):
                    return result(.saved(Saved(split: saved, closed: false, lastMeterPct: nil,
                                               lastMeterAt: nil)), window, recorded: true)
                }
            case (.lastWeek, .found) where evidence.previousLookupFailed:
                return result(.unavailable(.readFailed), readingWindow, recorded: false)
            case (.lastWeek, .found):
                guard let previous = evidence.previous else {
                    return result(.assumedWeek, readingWindow, recorded: false)
                }
                let window = ProductEvidence.Window.record(previous.id)
                guard claude else {
                    guard codexBound else {
                        return result(.unavailable(.notBound), window, recorded: true)
                    }
                    switch evidence.codexReports {
                    case .notRead: return nil
                    case .failed: return result(.unavailable(.readFailed), window, recorded: true)
                    case .read(let reports, let records):
                        let match = CodexWeekMatch.report(for: previous, among: reports,
                                                          records: records)
                        return result(codexLastWeek(match), window, recorded: true)
                    }
                }
                switch evidence.previousSplit {
                case .notRead: return nil
                case .failed: return result(.unavailable(.readFailed), window, recorded: true)
                case .read(nil): return result(.none, window, recorded: true)
                case .read(let saved?):
                    return result(.saved(Saved(split: saved, closed: true,
                                               lastMeterPct: previous.lastUsedPct,
                                               lastMeterAt: previous.lastUsedAt)),
                                  window, recorded: true)
                }
            default:
                return nil
            }
        }
    }

    /// The evidence `resolve` gives `period`'s result, worked out from the windows alone, so a
    /// refresh that read no split row can tell whether a week's products still fit.
    public static func evidence(_ period: LocalReportPeriod, snapshot: QuotaSnapshot?,
                                read: WeeklyEvidenceRead,
                                codexLast: CodexLastWeekRead? = nil) -> ProductEvidence? {
        guard weeks.contains(period) else { return nil }
        let account = snapshot?.accountKey
        guard let weekly = snapshot?.weeklyWindow else {
            return ProductEvidence(account: account, window: .none, recorded: false)
        }
        let readingWindow = ProductEvidence(account: account, window: .reading(weekly.resetsAt),
                                            recorded: false)
        guard case .read(let evidence) = read else { return readingWindow }
        guard let evidence else {
            return ProductEvidence(account: account, window: .none, recorded: false)
        }
        if period == .lastWeek, let codexLast {
            guard case .chosen(.week(let week)) = codexLast, case .interval = week.bounds,
                  let window = codexWindow(week) else { return readingWindow }
            return ProductEvidence(account: account, window: window, recorded: true)
        }
        let record = period == .thisWeek ? evidence.current.record
            : (evidence.current.record == nil ? nil : evidence.previous)
        return record.map { ProductEvidence(account: account, window: .record($0.id),
                                            recorded: true) } ?? readingWindow
    }

    /// The window a chosen Codex week names: its record, else OpenAI's period.
    private static func codexWindow(_ week: CodexWeekMatch.LastWeek) -> ProductEvidence.Window? {
        if let record = week.record { return .record(record.id) }
        return week.report.map { .report($0.periodId) }
    }

    private static func live(_ split: WeeklySplit, weekly: WeeklyWindowReading,
                             polledAt: Date?) -> Live {
        Live(rows: split.namedRows, weeklyUsedPct: weekly.usedPct, polledAt: polledAt,
             asOf: split.asOf)
    }

    /// Whether a later resolution needs this week resolved again: a failed read, or no result.
    /// What Codex's recorded `Last week` shows for the match of its saved weeks: the week's
    /// products only when it has a total and a `surface` group; the line for a week without
    /// them or with no match; unavailable when the match is ambiguous.
    public static func codexLastWeek(_ match: CodexWeekMatch.Result) -> ProductSplit {
        switch match {
        case .matched(let report) where report.hasProductView:
            return .codexWeek(CodexWeek(report: report))
        case .matched, .noReport:
            return .none
        case .ambiguous:
            return .unavailable(.ambiguousReport)
        }
    }

    public static func needsRetry(_ result: ProductResult?) -> Bool {
        guard let result else { return true }
        return result.split == .unavailable(.readFailed)
    }
}
