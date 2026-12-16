import Foundation
import GRDB

// What the developer told the plan check about one account: one JSON value per account in
// `settings`, key `plan_check.<tool>.<account key>` (docs/spec/storage.md). A sensitive key: its
// changes are audited with both values NULL, and a failed write logs only the kind of error.
extension SQLiteStore {

    public static func planCheckKey(tool: Tool, account: AccountKey) -> String {
        "plan_check.\(tool.rawValue).\(account.rawValue)"
    }

    /// The stored state; empty when nothing was ever said, or the value no longer reads.
    public func readPlanCheckState(tool: Tool, account: AccountKey) throws -> PlanCheckState {
        guard let text = try readSetting(key: Self.planCheckKey(tool: tool, account: account)) else {
            return .init()
        }
        guard let state = try? PlanCheckState.decoded(text) else {
            Logger.warning("Plan check state unreadable", component: .sqliteStore)
            return .init()
        }
        return state
    }

    /// Stores `state`; an empty state clears the key's value.
    public func writePlanCheckState(_ state: PlanCheckState, tool: Tool, account: AccountKey) throws {
        try writeSetting(key: Self.planCheckKey(tool: tool, account: account),
                         value: state.isEmpty ? nil : try state.encoded())
    }

    /// Stores `state` only while the stored value is still `expected`, the text the caller read,
    /// in one transaction. False: something was saved in between, and nothing is written.
    public func replacePlanCheckState(_ state: PlanCheckState, tool: Tool, account: AccountKey,
                                      expected: String?) throws -> Bool {
        let key = Self.planCheckKey(tool: tool, account: account)
        let value = state.isEmpty ? nil : try state.encoded()
        do {
            return try withPool { pool in
                try pool.write { db in
                    let now = try String.fetchOne(
                        db, sql: "SELECT value FROM settings WHERE key = ?", arguments: [key])
                    guard now == expected else { return false }
                    try Self.writeSetting(db, key: key, value: value)
                    return true
                }
            }
        } catch {
            Self.logSettingWriteFailure(key: key, error: error)
            throw error
        }
    }
}

extension SQLiteStore {

    /// Everything the plan check reads for one account, in one transaction: its runs back to the
    /// clear run before `since`, what the developer said, its imported past readings, and when its
    /// first run was.
    public struct PlanCheckRecord: Sendable {
        public let runs: [ReadingRun]
        /// Nil: nothing stored. An unreadable value reads as nothing said.
        public let state: PlanCheckState?
        /// The stored text, as read: a later write goes through only while it is unchanged.
        public let stateText: String?
        public let pastReadings: [PastLimitReading]
        /// Unix seconds: the account's first run ever, which the runs read may start well after.
        public let firstOwnReading: Int?
        /// The older readings and plan words for the early look: read only when asked, and only
        /// while the first run is under 42 days old.
        public let older: EarlyLook.Older?
    }

    /// A failed read throws: an empty record would read as a quiet account.
    public func readPlanCheckRecord(tool: Tool, account: AccountKey, since: Date,
                                    olderAsOf: Date? = nil) throws -> PlanCheckRecord {
        let start = Int(since.timeIntervalSince1970)
        let (runs, text, past, first, older) = try withPool { pool in
            try pool.read { db in
                let runs = try Self.stopRecordRuns(db, tool: tool, account: account.rawValue,
                                                   start: start)
                let text = try String.fetchOne(
                    db, sql: "SELECT value FROM settings WHERE key = ?",
                    arguments: [Self.planCheckKey(tool: tool, account: account)])
                let past = try Row.fetchAll(db, sql: """
                    SELECT * FROM past_limit_readings WHERE tool = ? AND account_key = ?
                    """, arguments: [tool.rawValue, account.rawValue])
                    .compactMap(Self.pastLimitReading(row:)).sorted()
                let first = try Self.firstRunAt(db, tool: tool, account: account.rawValue)
                let older = try olderAsOf.flatMap {
                    try Self.olderEvidence(db, tool: tool, account: account, firstRun: first,
                                           asOf: Int($0.timeIntervalSince1970))
                }
                return (runs, text, past, first, older)
            }
        }
        var state: PlanCheckState?
        if let text {
            state = try? PlanCheckState.decoded(text)
            if state == nil { Logger.warning("Plan check state unreadable", component: .sqliteStore) }
        }
        return .init(runs: runs, state: state, stateText: text, pastReadings: past,
                     firstOwnReading: first, older: older)
    }

    /// The older evidence (docs/spec/stops-and-plan-check.md, "The early look"): this account's
    /// own weekly limit from before its first run, at most 42 days old, and every plan word read
    /// for it in those 42 days. Rows with no account count only where this account adopted them,
    /// from before the adoption, and no other account of the tool is known: in `known_accounts`
    /// (the unidentified one included), as a stored session's owner, or in the imports. Nil when
    /// there is no first run, or it is 42 days old or more.
    static func olderEvidence(_ db: Database, tool: Tool, account: AccountKey, firstRun: Int?,
                              asOf: Int) throws -> EarlyLook.Older? {
        let back = PlanCheckRules.earlyLookBackDays * 86_400
        guard let firstRun, asOf - firstRun < back else { return nil }
        let from = asOf - back
        let t = tool.rawValue
        let key = account.rawValue
        let own = try Row.fetchOne(db, sql: """
            SELECT plan_type, adopted_history_before FROM known_accounts
            WHERE tool = ? AND account_key = ?
            """, arguments: [t, key])
        let planNow: String? = own?["plan_type"]
        // Rows with no account are read only before this moment; nil reads none.
        var noAccountBefore: Int?
        if let adopted: Int = own?["adopted_history_before"], !account.isUnidentified {
            let other = try Bool.fetchOne(db, sql: """
                SELECT EXISTS(SELECT 1 FROM known_accounts WHERE tool = ? AND account_key != ?)
                    OR EXISTS(SELECT 1 FROM local_sessions
                              WHERE tool = ? AND account_key IS NOT NULL AND account_key != ?)
                    OR EXISTS(SELECT 1 FROM past_limit_readings
                              WHERE tool = ? AND account_key IS NOT NULL AND account_key != ?)
                """, arguments: [t, key, t, key, t, key]) ?? true
            if !other { noAccountBefore = adopted }
        }
        let before = noAccountBefore ?? Int.min
        func owner(_ time: String) -> String {
            "(account_key = ? OR (account_key IS NULL AND \(time) < ?))"
        }

        var readings: [EarlyLook.Older.Reading] = []
        let week = PlanCheckRules.weekSeconds
        // The weekly limit: a primary 7 days wide, else a secondary 7 days wide; Claude's
        // secondary comes with no width and is the weekly limit. A Codex window with no width is
        // left out. Its own reset decides, never the 5-hour one. Picked in the query, read by
        // position: thousands of rows can lie in the 42 days.
        let claudeSecondary = tool == .claude ? 1 : 0
        let rows = try Row.fetchCursor(db, sql: """
            SELECT polled_at, account_key IS NULL, used, reset FROM (
                SELECT polled_at, account_key,
                    CASE WHEN primary_window_seconds = ?1 THEN primary_used_pct
                         WHEN secondary_window_seconds = ?1
                              OR (secondary_window_seconds IS NULL AND ?2) THEN secondary_used_pct
                    END AS used,
                    CASE WHEN primary_window_seconds = ?1 THEN primary_resets_at
                         ELSE secondary_resets_at END AS reset
                FROM quota_series
                WHERE tool = ?3 AND polled_at >= ?4 AND polled_at < ?5
                  AND (account_key = ?6 OR (account_key IS NULL AND polled_at < ?7)))
            WHERE used IS NOT NULL
            """, arguments: [week, claudeSecondary, t, from, firstRun, key, before])
        while let row = try rows.next() {
            readings.append(.init(at: row[0], percent: row[2], reset: row[3], source: .kvotar,
                                  noAccount: row[1]))
        }
        for row in try Row.fetchAll(db, sql: """
            SELECT read_at, source, used_pct, resets_at FROM past_limit_readings
            WHERE tool = ? AND account_key = ? AND limit_key = ? AND window_seconds = ?
              AND read_at >= ? AND read_at < ?
            """, arguments: [t, key, PastLimitReading.accountLimit, week, from, firstRun]) {
            guard let source = EarlyLook.Source(rawValue: row["source"]), source != .kvotar else { continue }
            readings.append(.init(at: row["read_at"], percent: row["used_pct"], reset: row["resets_at"],
                                  source: source))
        }

        // Every plan word read for the account in the 42 days.
        var words: [EarlyLook.Older.Word] = []
        func collect(_ sql: String, _ arguments: StatementArguments) throws {
            for row in try Row.fetchAll(db, sql: sql, arguments: arguments) {
                if let word: String = row[1] { words.append(.init(at: row[0], word: word)) }
            }
        }
        try collect("""
            SELECT polled_at, plan_type FROM poll_snapshots
            WHERE tool = ? AND polled_at >= ? AND plan_type IS NOT NULL AND \(owner("polled_at"))
            """, [t, from, key, before])
        try collect("""
            SELECT last_polled_at, plan_type FROM history_rollups
            WHERE tool = ? AND last_polled_at >= ? AND plan_type IS NOT NULL
              AND \(owner("last_polled_at"))
            """, [t, from, key, before])
        // Both sides of a plan change: the old word held until it.
        for row in try Row.fetchAll(db, sql: """
            SELECT observed_at, old_value, new_value FROM discontinuity_events
            WHERE tool = ? AND event_type = 'plan_changed' AND observed_at >= ?
              AND \(owner("observed_at"))
            """, arguments: [t, from, key, before]) {
            for column in ["old_value", "new_value"] {
                if let word: String = row[column] { words.append(.init(at: row["observed_at"], word: word)) }
            }
        }
        try collect("""
            SELECT read_at, plan_type FROM past_limit_readings
            WHERE tool = ? AND account_key = ? AND read_at >= ? AND plan_type IS NOT NULL
            """, [t, key, from])
        return .init(readings: readings, words: words, planNow: planNow)
    }
}
