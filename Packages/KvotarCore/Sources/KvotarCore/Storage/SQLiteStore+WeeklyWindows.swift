import Foundation
import GRDB

// The record of weekly windows and Claude's saved split (docs/spec/usage-breakdown.md, "Weeks and
// their two ends" and "Claude's saved split"; tables from migration `v29`).
//
// Written only from inside `writePoll`'s transaction, after the ordinary poll writes, so no reader
// sees a window without the reading that recorded it. The write never throws on odd data: it
// checks everything before it changes a row, and when something does not fit it logs and leaves
// both tables as they were. A genuine database error still fails the whole poll write, as any
// other part of the transaction does.
//
// Every reader is an exact-owner read: it takes the tool and a non-optional account and its SQL
// constrains both, so one account's weeks are never returned for another, and the unidentified
// account, which several unnamed sign-ins share, has no record at all.
extension SQLiteStore {

    /// One recorded weekly window of one account.
    public struct WeeklyWindowRecord: Sendable, Equatable {
        public let id: Int64
        public let tool: Tool
        public let account: AccountKey
        /// The provider's reset for this window: the latest it reported.
        public let scheduledResetAt: Date
        /// The earliest reset it reported for this window; with the one above it bounds the
        /// window's jitter.
        public let earliestResetAt: Date
        /// The start a valid split of this window supplied, the latest one accepted.
        public let providerStartedAt: Date?
        /// `nil` when the provider reports no width.
        public let windowSeconds: Int?
        public let firstSeenAt: Date
        public let lastSeenAt: Date
        /// The last weekly meter reading and its poll time; `nil` until a reading had a percent.
        public let lastUsedPct: Double?
        public let lastUsedAt: Date?
        /// Set only when Kvotar saw the window replaced before its scheduled reset.
        public let observedEndAt: Date?
        /// `providerStartedAt` with the fraction the provider sent; `nil` on a row written before
        /// the exact value was kept.
        public var providerStartedExact: Date? = nil
        /// `scheduledResetAt` with the fraction the provider sent, likewise.
        public var scheduledResetExact: Date? = nil

        /// The observed end when the window was cut short, the scheduled reset otherwise.
        public var end: Date { observedEndAt ?? scheduledResetAt }

        /// The provider's own start where it sent one, otherwise the scheduled reset less the
        /// width, with seven days when the provider reports none.
        public var start: Date {
            providerStartedAt ?? scheduledResetAt.addingTimeInterval(
                -TimeInterval(windowSeconds ?? QuotaSnapshot.weeklyWindowSeconds))
        }

        /// The start a report of this week reads from: `start` computed from the exact values the
        /// provider sent, so it matches a read from the live reading to the fraction (the reader
        /// then rounds it up, as every period bound). Belonging and freshness keep the
        /// whole-second `start`. A row with no exact value keeps its whole-second start, which
        /// can be up to one second earlier than the provider's own when that carried a fraction.
        public var periodStart: Date {
            if let providerStartedAt { return providerStartedExact ?? providerStartedAt }
            return (scheduledResetExact ?? scheduledResetAt).addingTimeInterval(
                -TimeInterval(windowSeconds ?? QuotaSnapshot.weeklyWindowSeconds))
        }

        /// The end a report of this week reads to: the observed end, else the exact reset.
        public var periodEnd: Date { observedEndAt ?? scheduledResetExact ?? scheduledResetAt }
    }

    /// The saved split of one weekly window.
    public struct SavedWeeklySplit: Sendable, Equatable {
        /// In the provider's order.
        public let rows: [WeeklySplit.Row]
        public let windowStartedAt: Date?
        public let asOf: Date?
        /// When Kvotar read the reply that carried the split.
        public let readAt: Date
        /// The weekly used percent from the same reply; `nil` when it had none.
        public let weeklyUsedPct: Double?

        public init(rows: [WeeklySplit.Row], windowStartedAt: Date?, asOf: Date?, readAt: Date,
                    weeklyUsedPct: Double?) {
            self.rows = rows
            self.windowStartedAt = windowStartedAt
            self.asOf = asOf
            self.readAt = readAt
            self.weeklyUsedPct = weeklyUsedPct
        }
    }

    /// What a lookup of the window a reset belongs to found: one record, none, or more than one
    /// (the case the writer refuses to record).
    public enum WeeklyWindowLookup: Sendable, Equatable {
        case found(WeeklyWindowRecord)
        case none
        case ambiguous

        public var record: WeeklyWindowRecord? {
            if case .found(let record) = self { return record }
            return nil
        }
    }

    /// A week's saved split as one read found it: not read, the rows query failed, or read
    /// (`nil` when nothing is saved).
    public enum SavedSplitRead: Sendable, Equatable {
        case notRead
        case failed
        case read(SavedWeeklySplit?)
    }

    /// Codex's saved weeks and the account's recorded windows, as the evidence read found them:
    /// not read (another tool, or a read without rows), the query failed, or read.
    public enum CodexReportsRead: Sendable, Equatable {
        case notRead
        case failed
        case read(reports: [CodexWeekReport], records: [WeeklyWindowRecord])
    }

    /// Everything the product view of one reading rests on, from one read transaction
    /// (`weeklyProductEvidence`): the current window, the adjoining previous one, each one's
    /// saved split (each read on its own, so one failing leaves the other), the account's other
    /// recorded starts, and whether the reading's own split fits its window.
    public struct WeeklyProductEvidence: Sendable, Equatable {
        public let current: WeeklyWindowLookup
        /// The record adjoining the current one (`Last week`), only when the current one was found.
        public let previous: WeeklyWindowRecord?
        public let currentSplit: SavedSplitRead
        public let previousSplit: SavedSplitRead
        /// `WeeklySplit.validity` of the reading's own split against what is recorded; `nil`
        /// when the reading carries no split, its reset is ambiguous, or the read of the other
        /// recorded starts failed (`readingSplitFailed`).
        public let readingSplit: WeeklySplit.Validity?
        /// The query for the adjoining previous record failed. The current record still
        /// stands, so `This week` keeps its bounds; only `Last week` cannot be resolved.
        public let previousLookupFailed: Bool
        /// The query for the account's other recorded starts failed, so the reading's own
        /// split could not be judged. Only `This week`'s products depend on it.
        public let readingSplitFailed: Bool
        /// Codex only, read with rows: the account's saved weeks and all its recorded windows,
        /// so a saved week is matched to `previous` against every record (`CodexWeekMatch`).
        public let codexReports: CodexReportsRead

        public init(current: WeeklyWindowLookup, previous: WeeklyWindowRecord?,
                    currentSplit: SavedSplitRead, previousSplit: SavedSplitRead,
                    readingSplit: WeeklySplit.Validity?, previousLookupFailed: Bool = false,
                    readingSplitFailed: Bool = false, codexReports: CodexReportsRead = .notRead) {
            self.codexReports = codexReports
            self.current = current
            self.previous = previous
            self.currentSplit = currentSplit
            self.previousSplit = previousSplit
            self.readingSplit = readingSplit
            self.previousLookupFailed = previousLookupFailed
            self.readingSplitFailed = readingSplitFailed
        }
    }

    /// Two resets of one window may differ by this much, the reset tolerance on quota readings.
    static let weeklyResetTolerance = Int(QuotaSnapshot.resetJitterTolerance)

    // MARK: - Readers (exact owner)

    /// The account's record of the window whose reset is `resetNear`, found with the lookup the
    /// writer uses: within 60 s of the record's resets with the whole span kept within 120 s.
    /// `nil` when none matches, when more than one does, and for the unidentified account.
    public func weeklyWindow(tool: Tool, account: AccountKey,
                             resetNear reset: Date) throws -> WeeklyWindowRecord? {
        guard !account.isUnidentified else { return nil }
        return try withPool { pool in
            try pool.read { db in
                let matches = try Self.weeklyWindowMatches(
                    db, tool: tool, account: account, reset: Self.epoch(reset))
                return matches.count == 1 ? matches[0].record : nil
            }
        }
    }

    /// The account's record of the window whose reset is `resetNear`, with the lookup the writer
    /// uses, telling an ambiguous reset (two records match) from none. `none` for the
    /// unidentified account.
    public func weeklyWindowLookup(tool: Tool, account: AccountKey,
                                   resetNear reset: Date) throws -> WeeklyWindowLookup {
        guard !account.isUnidentified else { return .none }
        return try withPool { pool in
            try pool.read { db in
                Self.lookup(try Self.weeklyWindowMatches(db, tool: tool, account: account,
                                                         reset: Self.epoch(reset)))
            }
        }
    }

    /// The evidence for one reading's product view, in **one** read transaction, so a write that
    /// lands between the record and its rows cannot be observed. `reading` is the reading on
    /// screen; `restored` finds its window through the latest poll's link (as the spans do), a
    /// live reading by its own reset. `polledAt` is when the reading was polled. With
    /// `includeRows: false` no split row is read: a refresh of the spans compares windows only.
    ///
    /// Each week's rows are read on their own: when one week's query throws, the other week's
    /// result is still returned. So are the adjoining previous record and the account's other
    /// recorded starts: a failure of either is recorded in the result, and the current record
    /// still stands. Only a failure to find the current record throws.
    /// Tests only: runs inside the evidence read, after the records and before their rows.
    nonisolated(unsafe) static var afterEvidenceRecordsForTesting: (() -> Void)?

    /// One query inside the evidence read that a test can make fail on its own.
    public enum EvidenceQuery: Sendable, Equatable {
        case previousRecord
        case otherStarts
        /// The split rows of one window, by its record's id.
        case splitRows(Int64)
    }
    /// Tests only: called before each query `EvidenceQuery` names, in the evidence read and (for
    /// `otherStarts`) in the writer; a throw fails that query alone.
    nonisolated(unsafe) public static var faultForTesting: ((EvidenceQuery) throws -> Void)?

    public func weeklyProductEvidence(tool: Tool, account: AccountKey, reading: QuotaSnapshot,
                                      restored: Bool, polledAt: Date?,
                                      includeRows: Bool = true) throws -> WeeklyProductEvidence? {
        guard !account.isUnidentified, let weekly = reading.weeklyWindow else { return nil }
        return try withPool { pool in
            try pool.read { db in
                try Self.productEvidence(db, tool: tool, account: account, reading: reading,
                                         weekly: weekly, restored: restored, polledAt: polledAt,
                                         includeRows: includeRows)
            }
        }
    }

    private static func productEvidence(_ db: Database, tool: Tool, account: AccountKey,
                                        reading: QuotaSnapshot, weekly: WeeklyWindowReading,
                                        restored: Bool, polledAt: Date?,
                                        includeRows: Bool) throws -> WeeklyProductEvidence {
        let byReset = lookup(try weeklyWindowMatches(db, tool: tool, account: account,
                                                     reset: epoch(weekly.resetsAt)))
        let current: WeeklyWindowLookup
        if restored {
            // The restored reading carries only the steadied reset: its window is the one the
            // latest poll was linked to. With no link, a reset that matches two records is still
            // ambiguous.
            if let linked = try latestPollWindow(db, tool: tool, account: account) {
                current = .found(linked)
            } else {
                current = byReset == .ambiguous ? .ambiguous : .none
            }
        } else {
            current = byReset
        }
        var previous: WeeklyWindowRecord?
        var previousLookupFailed = false
        if let record = current.record {
            do {
                try faultForTesting?(.previousRecord)
                previous = try adjoiningPrevious(db, tool: tool, account: account, before: record)
            } catch { previousLookupFailed = true }
        }
        afterEvidenceRecordsForTesting?()
        func rows(_ record: WeeklyWindowRecord?) -> SavedSplitRead {
            guard includeRows, let record else { return .notRead }
            do {
                try faultForTesting?(.splitRows(record.id))
                return .read(try savedSplit(db, tool: tool, account: account, window: record))
            } catch { return .failed }
        }
        var readingSplit: WeeklySplit.Validity?
        var readingSplitFailed = false
        if let split = reading.weeklySplit, let polledAt {
            let polled = epoch(polledAt)
            // The other recorded starts are read only when the rule uses them: for a split
            // that supplies its own start.
            func others(excluding excluded: Int64?) throws -> [Int] {
                split.judgedAgainstOtherStarts
                    ? try otherStartsQuery(db, tool: tool, account: account, excluding: excluded)
                    : []
            }
            do {
                switch current {
                case .found(let record):
                    readingSplit = splitValidity(
                        split, window: record, otherStarts: try others(excluding: record.id),
                        polledAt: polled)
                case .none:
                    // A first sighting: judged against every recorded start of the account.
                    let reset = epoch(weekly.resetsAt)
                    readingSplit = split.validity(
                        reset: reset, acceptedStart: nil,
                        fallbackStart: reset - (weekly.windowSeconds ?? QuotaSnapshot.weeklyWindowSeconds),
                        otherStarts: try others(excluding: nil),
                        polledAt: polled)
                case .ambiguous:
                    readingSplit = nil
                }
            } catch { readingSplit = nil; readingSplitFailed = true }
        }
        var codexReports = CodexReportsRead.notRead
        if tool == .codex, includeRows {
            do {
                codexReports = .read(
                    reports: try reports(db, account: account),
                    records: try fetchWeeklyWindows(db, sql: """
                        SELECT * FROM weekly_windows WHERE tool = ? AND account_key = ?
                        """, arguments: [tool.rawValue, account.rawValue]).map(\.record))
            } catch { codexReports = .failed }
        }
        return WeeklyProductEvidence(current: current, previous: previous,
                                     currentSplit: rows(current.record),
                                     previousSplit: rows(previous),
                                     readingSplit: readingSplit,
                                     previousLookupFailed: previousLookupFailed,
                                     readingSplitFailed: readingSplitFailed,
                                     codexReports: codexReports)
    }

    /// `Last week`: the account's newest record with an earlier scheduled reset than `window`,
    /// only when the two adjoin, meaning its scheduled reset is not earlier than `window`'s start
    /// by more than 60 s. `nil` otherwise, for the unidentified account, and when `window` is not
    /// this tool's and account's.
    public func previousWeeklyWindow(tool: Tool, account: AccountKey,
                                     before window: WeeklyWindowRecord) throws -> WeeklyWindowRecord? {
        guard !account.isUnidentified, window.tool == tool, window.account == account else {
            return nil
        }
        return try withPool { pool in
            try pool.read { db in
                try Self.adjoiningPrevious(db, tool: tool, account: account, before: window)
            }
        }
    }

    /// The record the account's latest poll resolved to, through that poll's own link; the poll
    /// is the row `readLatestPollSnapshot(tool:account:)` restores, by the same order. `nil` when that
    /// poll resolved to none (no weekly window, no reset, an ambiguous reset), when the account
    /// has no poll, and for the unidentified account. Use it after a relaunch: the restored
    /// reading carries only the steadied weekly reset, and a lookup by that reset can pick
    /// another window than the one the poll was written to.
    public func weeklyWindowOfLatestPoll(tool: Tool,
                                         account: AccountKey) throws -> WeeklyWindowRecord? {
        guard !account.isUnidentified else { return nil }
        return try withPool { pool in
            try pool.read { db in try Self.latestPollWindow(db, tool: tool, account: account) }
        }
    }

    /// The saved split of `window`, only when that window is this tool's and account's own;
    /// `nil` when nothing is saved, for another account's window and for the unidentified account.
    public func savedWeeklySplit(tool: Tool, account: AccountKey,
                                 window: WeeklyWindowRecord) throws -> SavedWeeklySplit? {
        guard !account.isUnidentified else { return nil }
        return try withPool { pool in
            try pool.read { db in
                try Self.savedSplit(db, tool: tool, account: account, window: window)
            }
        }
    }

    // MARK: - The write, inside `writePoll`'s transaction

    /// Records the reading's weekly window, ends the window it replaced early, and saves its
    /// split when the split is valid for that window. Does nothing for a reading with no account,
    /// the unidentified account, or no weekly window with a reset.
    /// `pollID` is the `poll_snapshots` row this poll just wrote; it is linked to the resolved
    /// record.
    static func writeWeeklyWindow(_ db: Database, snapshot: QuotaSnapshot, pollID: Int64,
                                  now: Int) throws {
        guard let account = snapshot.accountKey, !account.isUnidentified,
              let weekly = snapshot.weeklyWindow else { return }
        let tool = snapshot.tool.rawValue
        let reset = epoch(weekly.resetsAt)
        // Kept beside the whole second, for the period bound only; matching uses `reset`.
        let exactReset = weekly.resetsAt.timeIntervalSince1970
        let tolerance = weeklyResetTolerance

        // The account's previous sighting, before this one changes anything.
        let previous = try fetchWeeklyWindows(db, sql: """
            SELECT * FROM weekly_windows WHERE tool = ? AND account_key = ?
            ORDER BY last_sighting_seq DESC LIMIT 1
            """, arguments: [tool, account.rawValue]).first
        let sighting = (previous?.sightingSeq ?? 0) + 1

        // 1. Resolve the window from the ordinary weekly reading alone, never from the split.
        let matches = try weeklyWindowMatches(db, tool: snapshot.tool, account: account,
                                              reset: reset)
        guard matches.count <= 1 else {
            Logger.info("Weekly window left unrecorded — the reset matches more than one window",
                        component: .sqliteStore, metadata: ["tool": tool])
            return
        }
        let usedAt: Int? = weekly.usedPct == nil ? nil : now
        let windowID: Int64
        // The resolved window's latest reset once this reading has joined it.
        let resolvedReset = max(matches.first.map { epoch($0.record.scheduledResetAt) } ?? reset,
                                reset)
        if let match = matches.first {
            // 2. A sighting of a window means it has not ended: any observed end is cleared.
            try db.execute(sql: """
                UPDATE weekly_windows SET
                    last_seen_at = ?,
                    last_sighting_seq = ?,
                    earliest_reset_at = MIN(earliest_reset_at, ?),
                    scheduled_reset_at_exact = CASE
                        WHEN ? > scheduled_reset_at THEN ?
                        WHEN ? = scheduled_reset_at
                            THEN MAX(COALESCE(scheduled_reset_at_exact, ?), ?)
                        ELSE scheduled_reset_at_exact END,
                    scheduled_reset_at = MAX(scheduled_reset_at, ?),
                    last_used_pct = COALESCE(?, last_used_pct),
                    last_used_at = COALESCE(?, last_used_at),
                    window_seconds = COALESCE(window_seconds, ?),
                    observed_end_at = NULL
                WHERE id = ?
                """, arguments: [now, sighting, reset, reset, exactReset, reset, exactReset,
                                 exactReset, reset, weekly.usedPct,
                                 usedAt, weekly.windowSeconds, match.record.id])
            windowID = match.record.id
        } else {
            try db.execute(sql: """
                INSERT INTO weekly_windows
                    (tool, account_key, scheduled_reset_at, earliest_reset_at, window_seconds,
                     first_seen_at, last_seen_at, last_sighting_seq, last_used_pct, last_used_at,
                     scheduled_reset_at_exact)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [tool, account.rawValue, reset, reset, weekly.windowSeconds,
                                 now, now, sighting, weekly.usedPct, usedAt, exactReset])
            windowID = db.lastInsertedRowID
        }
        try db.execute(sql: "INSERT INTO weekly_window_polls (poll_id, window_id) VALUES (?, ?)",
                       arguments: [pollID, windowID])

        // 3. The window this one replaced: ended at this poll when the resolved window's latest
        // reset is more than 60 s past the previous window's, and the poll was more than 60 s
        // before the previous window's scheduled reset and not before its last sighting. A reset
        // that moved backwards, or a window first seen after the old one's scheduled reset, ends
        // nothing. The resolved window's latest reset is compared, not this reading's: a reading
        // can rejoin a window below that window's maximum.
        if let previous, previous.record.id != windowID {
            let old = epoch(previous.record.scheduledResetAt)
            if resolvedReset > old + tolerance,
               now >= epoch(previous.record.lastSeenAt),
               now < old - tolerance {
                try db.execute(sql: "UPDATE weekly_windows SET observed_end_at = ? WHERE id = ?",
                               arguments: [now, previous.record.id])
            }
        }

        // 4. The split, only when it is valid for this window.
        guard let split = snapshot.weeklySplit else { return }
        guard let window = try fetchWeeklyWindows(
            db, sql: "SELECT * FROM weekly_windows WHERE id = ?", arguments: [windowID]).first
        else { return }
        guard let products = try validSplitRows(db, split: split, window: window.record, now: now)
        else { return }
        let start = split.windowStartedAt.map(epoch)
        try db.execute(sql: "DELETE FROM claude_weekly_split_rows WHERE window_id = ?",
                       arguments: [windowID])
        for (position, product) in products.enumerated() {
            try db.execute(sql: """
                INSERT INTO claude_weekly_split_rows
                    (window_id, position, product_key, display_name, percent_of_limit,
                     percent_of_usage, window_started_at, as_of, read_at, weekly_used_pct)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [windowID, position, product.key, product.displayName,
                                 product.percentOfLimit, product.percentOfUsage, start,
                                 split.asOf.map(epoch), now, weekly.usedPct])
        }
        // The whole-second start serves belonging and freshness; the exact one, beside it, only
        // the period bound (`WeeklyWindowRecord.periodStart`).
        if let start {
            try db.execute(sql: """
                UPDATE weekly_windows SET provider_started_at = ?, provider_started_at_exact = ?
                WHERE id = ?
                """, arguments: [start, split.windowStartedAt?.timeIntervalSince1970, windowID])
        }
    }

    /// The split's rows when the split is valid for `window`, otherwise `nil` with a log line.
    ///
    /// The split arrives in the same reply as the weekly window, under the same proven account,
    /// so it belongs to that window unless the reply itself shows otherwise. The rule is
    /// `WeeklySplit.validity`, the one the display applies to a live split, so what is saved and
    /// what is drawn cannot differ.
    private static func validSplitRows(_ db: Database, split: WeeklySplit,
                                       window: WeeklyWindowRecord, now: Int) throws
        -> [WeeklySplit.Row]? {
        // Read only for a supplied start, as before the shared rule: a split with no start never
        // depends on reading the account's other windows.
        let others = split.judgedAgainstOtherStarts
            ? try otherStartsQuery(db, tool: window.tool, account: window.account,
                                   excluding: window.id)
            : []
        let validity = splitValidity(split, window: window, otherStarts: others, polledAt: now)
        guard validity == .fits else {
            Logger.info("Weekly split not saved", component: .sqliteStore,
                        metadata: ["tool": window.tool.rawValue, "reason": validity.rawValue])
            return nil
        }
        return split.namedRows
    }

    /// `split` judged against the recorded `window`: its accepted start, its reset less the
    /// width as the fallback, and the account's other recorded starts.
    static func splitValidity(_ split: WeeklySplit, window: WeeklyWindowRecord,
                              otherStarts: [Int], polledAt: Int) -> WeeklySplit.Validity {
        split.validity(reset: epoch(window.scheduledResetAt),
                       acceptedStart: window.providerStartedAt.map(epoch),
                       fallbackStart: epoch(window.scheduledResetAt.addingTimeInterval(
                           -TimeInterval(window.windowSeconds ?? QuotaSnapshot.weeklyWindowSeconds))),
                       otherStarts: otherStarts, polledAt: polledAt)
    }

    /// `otherWindowStarts`, behind the test fault for that one query.
    private static func otherStartsQuery(_ db: Database, tool: Tool, account: AccountKey,
                                         excluding excluded: Int64?) throws -> [Int] {
        try faultForTesting?(.otherStarts)
        return try otherWindowStarts(db, tool: tool, account: account, excluding: excluded)
    }

    /// The whole-second starts of the account's recorded windows, all but `excluded`.
    private static func otherWindowStarts(_ db: Database, tool: Tool, account: AccountKey,
                                          excluding excluded: Int64?) throws -> [Int] {
        try fetchWeeklyWindows(db, sql: """
            SELECT * FROM weekly_windows WHERE tool = ? AND account_key = ? AND id != ?
            """, arguments: [tool.rawValue, account.rawValue, excluded ?? -1])
            .map { epoch($0.record.start) }
    }

    // MARK: - Shared lookups

    private static func lookup(_ matches: [StoredWindow]) -> WeeklyWindowLookup {
        switch matches.count {
        case 0: return .none
        case 1: return .found(matches[0].record)
        default: return .ambiguous
        }
    }

    private static func adjoiningPrevious(_ db: Database, tool: Tool, account: AccountKey,
                                          before window: WeeklyWindowRecord) throws
        -> WeeklyWindowRecord? {
        guard let previous = try fetchWeeklyWindows(db, sql: """
            SELECT * FROM weekly_windows
            WHERE tool = ? AND account_key = ? AND scheduled_reset_at < ? AND id != ?
            ORDER BY scheduled_reset_at DESC, id DESC LIMIT 1
            """, arguments: [tool.rawValue, account.rawValue,
                             epoch(window.scheduledResetAt), window.id]).first
        else { return nil }
        let gap = window.start.timeIntervalSince(previous.record.scheduledResetAt)
        return gap <= TimeInterval(weeklyResetTolerance) ? previous.record : nil
    }

    private static func latestPollWindow(_ db: Database, tool: Tool,
                                         account: AccountKey) throws -> WeeklyWindowRecord? {
        guard let pollID = try Int64.fetchOne(db, sql: """
            SELECT id FROM poll_snapshots WHERE tool = ? AND account_key = ?
            ORDER BY polled_at DESC, id DESC LIMIT 1
            """, arguments: [tool.rawValue, account.rawValue]) else { return nil }
        return try fetchWeeklyWindows(db, sql: """
            SELECT w.* FROM weekly_windows w
            JOIN weekly_window_polls l ON l.window_id = w.id
            WHERE w.tool = ? AND w.account_key = ? AND l.poll_id = ?
            """, arguments: [tool.rawValue, account.rawValue, pollID]).first?.record
    }

    private static func savedSplit(_ db: Database, tool: Tool, account: AccountKey,
                                   window: WeeklyWindowRecord) throws -> SavedWeeklySplit? {
        let rows = try Row.fetchAll(db, sql: """
            SELECT s.* FROM claude_weekly_split_rows s
            JOIN weekly_windows w ON w.id = s.window_id
            WHERE s.window_id = ? AND w.tool = ? AND w.account_key = ?
            ORDER BY s.position
            """, arguments: [window.id, tool.rawValue, account.rawValue])
        guard let first = rows.first else { return nil }
        let products = rows.compactMap { row in
            WeeklySplit.Row(key: row["product_key"], displayName: row["display_name"],
                            percentOfLimit: row["percent_of_limit"],
                            percentOfUsage: row["percent_of_usage"])
        }
        return SavedWeeklySplit(
            rows: products,
            windowStartedAt: date(first["window_started_at"]),
            asOf: date(first["as_of"]),
            readAt: requiredDate(first["read_at"]),
            weeklyUsedPct: first["weekly_used_pct"])
    }

    private struct StoredWindow {
        let record: WeeklyWindowRecord
        let sightingSeq: Int
    }

    /// The account's records `reset` joins: within 60 s of a record's resets, with the record's
    /// whole span, from its earliest to its latest reset, staying within 120 s. The same grouping
    /// History's window fold applies (`QuotaWindowOutcomes.groupedByAnchor`), so resets drifting
    /// 0, +50, +100, +150 s do not chain into one window.
    private static func weeklyWindowMatches(_ db: Database, tool: Tool, account: AccountKey,
                                            reset: Int) throws -> [StoredWindow] {
        let tolerance = weeklyResetTolerance
        return try fetchWeeklyWindows(db, sql: """
            SELECT * FROM weekly_windows
            WHERE tool = ? AND account_key = ?
              AND earliest_reset_at <= ? AND scheduled_reset_at >= ?
            """, arguments: [tool.rawValue, account.rawValue, reset + tolerance, reset - tolerance])
            .filter { stored in
                let earliest = epoch(stored.record.earliestResetAt)
                let latest = epoch(stored.record.scheduledResetAt)
                return max(latest, reset) - min(earliest, reset) <= tolerance * 2
            }
    }

    /// Every recorded weekly window of one account, in no particular order.
    static func weeklyWindowRecords(_ db: Database, tool: Tool,
                                    account: AccountKey) throws -> [WeeklyWindowRecord] {
        try fetchWeeklyWindows(db, sql: """
            SELECT * FROM weekly_windows WHERE tool = ? AND account_key = ?
            """, arguments: [tool.rawValue, account.rawValue]).map(\.record)
    }

    private static func fetchWeeklyWindows(_ db: Database, sql: String,
                                           arguments: StatementArguments) throws -> [StoredWindow] {
        try Row.fetchAll(db, sql: sql, arguments: arguments).compactMap { row in
            guard let tool = Tool(rawValue: row["tool"]) else { return nil }
            let record = WeeklyWindowRecord(
                id: row["id"],
                tool: tool,
                account: AccountKey(rawValue: row["account_key"]),
                scheduledResetAt: requiredDate(row["scheduled_reset_at"]),
                earliestResetAt: requiredDate(row["earliest_reset_at"]),
                providerStartedAt: date(row["provider_started_at"]),
                windowSeconds: row["window_seconds"],
                firstSeenAt: requiredDate(row["first_seen_at"]),
                lastSeenAt: requiredDate(row["last_seen_at"]),
                lastUsedPct: row["last_used_pct"],
                lastUsedAt: date(row["last_used_at"]),
                observedEndAt: date(row["observed_end_at"]),
                providerStartedExact: exact(row["provider_started_at_exact"]),
                scheduledResetExact: exact(row["scheduled_reset_at_exact"]))
            return StoredWindow(record: record, sightingSeq: row["last_sighting_seq"])
        }
    }

    private static func epoch(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }

    private static func requiredDate(_ seconds: Int) -> Date {
        Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    private static func date(_ seconds: Int?) -> Date? {
        seconds.map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }

    private static func exact(_ seconds: Double?) -> Date? {
        seconds.map { Date(timeIntervalSince1970: $0) }
    }
}
