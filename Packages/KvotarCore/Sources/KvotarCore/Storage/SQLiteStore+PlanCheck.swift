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
    /// clear run before `since`, what the developer said, when its first run was and, when asked,
    /// the early look's older evidence.
    public struct PlanCheckRecord: Sendable {
        public let runs: [ReadingRun]
        /// Nil: nothing stored. An unreadable value reads as nothing said.
        public let state: PlanCheckState?
        /// The stored text, as read: a later write goes through only while it is unchanged.
        public let stateText: String?
        /// Unix seconds: the account's first run ever, which the runs read may start well after.
        public let firstOwnReading: Int?
        /// The older readings and plan words for the early look: read only when asked, and only
        /// while the first run is under 91 days old.
        public let older: EarlyLook.Older?
        /// Codex: the account's weekly windows from Kvotar's record and OpenAI's saved reports.
        public var windows: [LimitWeeks.WindowSource] = []
    }

    /// A failed read throws: an empty record would read as a quiet account.
    public func readPlanCheckRecord(tool: Tool, account: AccountKey, since: Date,
                                    olderAsOf: Date? = nil) throws -> PlanCheckRecord {
        let start = Int(since.timeIntervalSince1970)
        let (runs, text, first, older, windows) = try withPool { pool in
            try pool.read { db in
                let runs = try Self.stopRecordRuns(db, tool: tool, account: account.rawValue,
                                                   start: start)
                let text = try String.fetchOne(
                    db, sql: "SELECT value FROM settings WHERE key = ?",
                    arguments: [Self.planCheckKey(tool: tool, account: account)])
                let first = try Self.firstRunAt(db, tool: tool, account: account.rawValue)
                let older = try olderAsOf.flatMap {
                    try Self.olderEvidence(db, tool: tool, account: account, firstRun: first,
                                           asOf: Int($0.timeIntervalSince1970))
                }
                let windows = tool == .codex
                    ? try Self.codexWindowSources(db, account: account) : []
                return (runs, text, first, older, windows)
            }
        }
        var state: PlanCheckState?
        if let text {
            state = try? PlanCheckState.decoded(text)
            if state == nil { Logger.warning("Plan check state unreadable", component: .sqliteStore) }
        }
        return .init(runs: runs, state: state, stateText: text, firstOwnReading: first,
                     older: older, windows: windows)
    }

    /// Codex's weekly windows as Kvotar recorded them and OpenAI reported them, for the plan
    /// check's weeks (docs/spec/plan-check-v2.md, "Weeks"): the same sources the popover's
    /// `This week` and `Last week` read. A report with no start names no window here.
    /// `clock` given (unix seconds): only what was known before it.
    static func codexWindowSources(_ db: Database, account: AccountKey,
                                   before clock: Int = .max) throws -> [LimitWeeks.WindowSource] {
        guard !account.isUnidentified else { return [] }
        let seconds = { (d: Date) in Int(d.timeIntervalSince1970) }
        let records = try Self.weeklyWindowRecords(db, tool: .codex, account: account)
            .filter { seconds($0.firstSeenAt) < clock }.map { r in
            // The popover's bounds: the record's start and, where it was replaced, its observed end.
            LimitWeeks.WindowSource(start: seconds(r.start),
                                    scheduledEnd: seconds(r.scheduledResetAt),
                                    end: r.observedEndAt.map(seconds).flatMap { $0 < clock ? $0 : nil },
                                    width: r.windowSeconds,
                                    recorded: true, earliest: seconds(r.earliestResetAt))
        }
        let reports = try Self.reports(db, account: account, faultable: false).compactMap { report -> LimitWeeks.WindowSource? in
            guard let start = report.startsAt.map(seconds), seconds(report.readAt) < clock else { return nil }
            let width = report.windowSeconds ?? QuotaSnapshot.weeklyWindowSeconds
            let scheduled = start + width
            let end = report.endsAt.map(seconds).flatMap { $0 < scheduled ? $0 : nil }
            return LimitWeeks.WindowSource(start: start, scheduledEnd: scheduled, end: end, width: width)
        }
        return records + reports
    }

    /// The older evidence (docs/spec/plan-check-v2.md, "Older records"): this account's own limits
    /// from before its first run, at most 91 days old, and every plan word read for it in those
    /// 91 days. Each limit as the runs place it: by its width (a Claude secondary with none is the
    /// weekly limit), a model by its key. Claude's hourly maxima are dated highs of the hour,
    /// without the last poll's time or reset, and only where no exact reading of that hour
    /// already shows as much; a Codex hour carries no widths and is left out. Rows with no account count only where this account adopted them,
    /// from before the adoption, and no other account of the tool is known: in `known_accounts`
    /// (the unidentified one included), as a stored session's owner, or in the imports. Nil when
    /// there is no first run, or it is 91 days old or more.
    static func olderEvidence(_ db: Database, tool: Tool, account: AccountKey, firstRun: Int?,
                              asOf: Int) throws -> EarlyLook.Older? {
        let back = PlanCheckRules.historicalDays * 86_400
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
        let five = 18_000
        // Read by position: thousands of rows can lie in the 91 days.
        let rows = try Row.fetchCursor(db, sql: """
            SELECT polled_at, account_key IS NULL, primary_used_pct, primary_resets_at,
                   primary_window_seconds, secondary_used_pct, secondary_resets_at,
                   secondary_window_seconds
            FROM quota_series
            WHERE tool = ? AND polled_at >= ? AND polled_at < ?
              AND (account_key = ? OR (account_key IS NULL AND polled_at < ?))
            """, arguments: [t, from, firstRun, key, before])
        while let row = try rows.next() {
            let at: Int = row[0]
            let noAccount: Bool = row[1]
            func read(used: Int, reset: Int, width: Int, secondary: Bool) {
                guard let percent: Double = row[used] else { return }
                let seconds: Int? = row[width]
                // A Codex window with no width is left out; Claude's secondary is the weekly one.
                let limit: PlanCheckLimit
                if seconds == week || (seconds == nil && secondary && tool == .claude) {
                    limit = .accountWeekly
                } else if seconds == five {
                    limit = .accountFiveHour
                } else { return }
                readings.append(.init(at: at, percent: percent, reset: row[reset], source: .kvotar,
                                      noAccount: noAccount, limit: limit))
            }
            read(used: 2, reset: 3, width: 4, secondary: false)
            read(used: 5, reset: 6, width: 7, secondary: true)
        }
        // The models' own limits, keyed as the runs key them.
        let models = try Row.fetchCursor(db, sql: """
            SELECT polled_at, account_key IS NULL, limit_key, window_slot, used_pct, resets_at,
                   window_seconds
            FROM model_limit_series
            WHERE tool = ? AND polled_at >= ? AND polled_at < ? AND used_pct IS NOT NULL
              AND (account_key = ? OR (account_key IS NULL AND polled_at < ?))
            """, arguments: [t, from, firstRun, key, before])
        while let row = try models.next() {
            let seconds: Int? = row[6]
            let slot: String = row[3]
            guard seconds != nil || (slot == "secondary" && tool == .claude) else { continue }
            readings.append(.init(at: row[0], percent: row[4], reset: row[5], source: .kvotar,
                                  noAccount: row[1],
                                  limit: PlanCheckLimit(slot: slot, model: row[2], seconds: seconds)))
        }
        for row in try Row.fetchAll(db, sql: """
            SELECT read_at, source, used_pct, resets_at, limit_key, slot, window_seconds
            FROM past_limit_readings
            WHERE tool = ? AND account_key = ? AND read_at >= ? AND read_at < ?
            """, arguments: [t, key, from, firstRun]) {
            guard let source = EarlyLook.Source(rawValue: row["source"]), source != .kvotar else { continue }
            let limitKey: String = row["limit_key"]
            let slot: String = row["slot"]
            let seconds: Int? = row["window_seconds"]
            let limit: PlanCheckLimit
            if limitKey == PastLimitReading.accountLimit {
                guard seconds == week || seconds == five else { continue }
                limit = seconds == week ? .accountWeekly : .accountFiveHour
            } else {
                guard seconds != nil || (slot == "secondary" && tool == .claude) else { continue }
                limit = PlanCheckLimit(slot: slot, model: limitKey, seconds: seconds)
            }
            readings.append(.init(at: row["read_at"], percent: row["used_pct"], reset: row["resets_at"],
                                  source: source, limit: limit))
        }
        if tool == .claude {
            // The hour's highest, where no exact reading of the hour shows as much: the weekly
            // limit's alone, the only one with hours' highest.
            var exactTop: [PlanCheckLimit: [Int: Double]] = [:]
            var weeklyTop: [Int: Double] = [:]
            for r in readings where r.limit == .accountWeekly {
                let hour = r.at - r.at % 3_600
                weeklyTop[hour] = max(weeklyTop[hour] ?? -1, r.percent)
            }
            exactTop[.accountWeekly] = weeklyTop
            for row in try Row.fetchAll(db, sql: """
                SELECT hour_start, account_key IS NULL, primary_used_pct_max, secondary_used_pct_max
                FROM history_rollups
                WHERE tool = ? AND hour_start >= ? AND hour_start < ?
                  AND (account_key = ? OR (account_key IS NULL AND hour_start < ?))
                """, arguments: [t, from - from % 3_600, firstRun, key, before]) {
                let hour: Int = row[0]
                guard hour >= from else { continue }
                for (column, limit) in [(3, PlanCheckLimit.accountWeekly)] {
                    guard let top: Double = row[column], top > (exactTop[limit]?[hour] ?? -1) else { continue }
                    readings.append(.init(at: hour, percent: top, reset: nil, source: .kvotar,
                                          noAccount: row[1], limit: limit, hourly: true))
                }
            }
        }

        // Every plan word read for the account in the 91 days.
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
