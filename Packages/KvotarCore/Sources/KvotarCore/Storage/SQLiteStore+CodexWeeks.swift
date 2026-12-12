import Foundation
import GRDB

// Codex's saved finished weeks and the per-account record of the history request
// (docs/spec/usage-breakdown.md, "Codex's weekly history"; tables from migration `v30`).
//
// Two writes, each one transaction. `beginHistoryAttempt` reserves the day's attempt before the
// request is sent, and only while the hidden setting is on. `acceptHistory` is the one place a
// reply is accepted: it checks, inside its own transaction, that the ticket was not revoked,
// that the setting is still on with no change logged since the ticket, and that the caller's
// sign-in check still passes; only then does it save. Every reader is an exact-owner read, and
// the unidentified account has no rows at all.
extension SQLiteStore {

    /// A revocation flag the coordinator sets on Re-check, a stop or an account switch. It is read
    /// inside the accepting transaction, so a revocation that arrives while that write is queued
    /// makes it change nothing.
    public final class CodexHistoryRevocation: @unchecked Sendable {
        private let lock = NSLock()
        private var revoked = false
        public init() {}
        public func revoke() { lock.lock(); revoked = true; lock.unlock() }
        public var isRevoked: Bool { lock.lock(); defer { lock.unlock() }; return revoked }
    }

    /// The reservation of one history attempt.
    public struct CodexHistoryTicket: Sendable {
        public let account: AccountKey
        public let reservedAt: Date
        /// The newest `settings_changes` id of the off switch when the attempt was reserved;
        /// `nil` when it has none. A later one means the setting changed during the request.
        public let settingChangeId: Int64?
        public let revocation: CodexHistoryRevocation
    }

    /// The per-account record of the request.
    public struct CodexHistoryAccountState: Sendable, Equatable {
        public let lastAttemptAt: Date?
        public let noReportUntil: Date?
        public let refused: Bool

        public init(lastAttemptAt: Date? = nil, noReportUntil: Date? = nil, refused: Bool = false) {
            self.lastAttemptAt = lastAttemptAt
            self.noReportUntil = noReportUntil
            self.refused = refused
        }
    }

    /// What the accepting transaction did. Only `evidenceChanged` moves the coordinator's history
    /// number: an accepted 429 is accepted and changes no saved field.
    public struct CodexHistoryAcceptance: Sendable, Equatable {
        public let accepted: Bool
        public let evidenceChanged: Bool
        /// Periods saved or replaced, and periods dropped (not week-wide, no end, not yet ended,
        /// or no newer than the saved one). Counts only, for the log.
        public let saved: Int
        public let skipped: Int

        public static let refused = CodexHistoryAcceptance(accepted: false, evidenceChanged: false,
                                                           saved: 0, skipped: 0)
    }

    /// How long "no report" is remembered.
    public static let codexNoReportHold: TimeInterval = 7 * 86_400
    /// At most one attempt per account in this span.
    public static let codexAttemptSpacing: TimeInterval = 86_400

    // MARK: - The attempt

    /// Reserves the day's attempt for `account`, in one transaction that reads the hidden
    /// setting: when it is on, and the account's record allows an attempt (none in the last 24
    /// hours or in the future, not refused, no "no report" still in force), the attempt time is
    /// written and a ticket returned. Otherwise, or when anything fails, nothing is written and
    /// no ticket is returned, so nothing is sent.
    ///
    /// `signInStillPlain` runs inside the transaction, before the attempt is written: the
    /// sign-in file is still a regular file in a Codex home that is not a link. When it fails,
    /// nothing is written.
    public func beginHistoryAttempt(account: AccountKey, now: Date,
                                    signInStillPlain: @Sendable () -> Bool = { true })
        -> CodexHistoryTicket? {
        guard !account.isUnidentified else { return nil }
        do {
            return try withPool { pool in
                try pool.write { db -> CodexHistoryTicket? in
                    let setting = try String.fetchOne(
                        db, sql: "SELECT value FROM settings WHERE key = ?",
                        arguments: [UsageBreakdownSettings.productsEnabledKey])
                    guard UsageBreakdownSettings.isEnabled(setting) else { return nil }
                    let state = try Self.historyState(db, account: account)
                    guard Self.attemptAllowed(state, now: now), signInStillPlain() else {
                        return nil
                    }
                    try db.execute(sql: """
                        INSERT INTO codex_history_accounts (account_key, last_attempt_at)
                        VALUES (?, ?)
                        ON CONFLICT(account_key) DO UPDATE SET last_attempt_at = excluded.last_attempt_at
                        """, arguments: [account.rawValue, Self.secondUp(now)])
                    return CodexHistoryTicket(
                        account: account, reservedAt: now,
                        settingChangeId: try Self.latestSettingChange(db),
                        revocation: CodexHistoryRevocation())
                }
            }
        } catch {
            Logger.warning("Codex history attempt not reserved", component: .sqliteStore,
                           metadata: ["error": "\(error)"])
            return nil
        }
    }

    /// A limit's time as stored: whole seconds, rounded **up**, so a stored attempt or "no
    /// report" never ends earlier than the moment it was taken from.
    static func secondUp(_ date: Date) -> Int { Int(date.timeIntervalSince1970.rounded(.up)) }

    /// Whether the account's record allows an attempt at `now`: no attempt within 24 hours (one
    /// in the future, a clock set back, counts as within), not refused, and no "no report" still
    /// in force.
    public static func attemptAllowed(_ state: CodexHistoryAccountState, now: Date) -> Bool {
        if state.refused { return false }
        if let until = state.noReportUntil, until > now { return false }
        if let last = state.lastAttemptAt,
           now.timeIntervalSince(last) < codexAttemptSpacing { return false }
        return true
    }

    /// The account's record, `nil`-fielded when it has none.
    public func codexHistoryState(account: AccountKey) throws -> CodexHistoryAccountState {
        guard !account.isUnidentified else { return CodexHistoryAccountState() }
        return try withPool { pool in
            try pool.read { db in try Self.historyState(db, account: account) }
        }
    }

    /// Clears the refusal marker: the sign-in changed while Kvotar ran and the account was then
    /// proven again.
    public func clearHistoryRefusal(account: AccountKey) throws {
        try withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    UPDATE codex_history_accounts SET refused = 0 WHERE account_key = ?
                    """, arguments: [account.rawValue])
            }
        }
    }

    // MARK: - The accepting write

    private struct CodexHistoryTooLate: Error {}

    /// Accepts `outcome` for the ticket's account, in one transaction, only when the ticket was
    /// not revoked, the setting is on with no change logged after the ticket, and `stillValid`
    /// (the caller's check of the sign-in, run inside the transaction) passes. Then, by outcome:
    /// a reply's periods are saved (whole-period replacement, a complete period never
    /// replaced); a 404 writes "no report" for seven days; a 401 or 403 writes the refusal
    /// marker; a 429 is accepted and saves nothing but `rateLimitedSetting`, the advertised
    /// hold's deadline, so an accepted hold outlives the process in the same commit. Any other
    /// outcome is never accepted.
    ///
    /// `deadline` is the absolute time the history step must end by (the next ordinary poll's,
    /// on the wall clock). The transaction refuses to start after it, and rolls back when it
    /// would commit after it, as for a revoked ticket. The attempt reserved earlier stays.
    public func acceptHistory(ticket: CodexHistoryTicket, outcome: CodexHistoryOutcome,
                              readAt: Date, deadline: Date? = nil,
                              rateLimitedSetting: (key: String, value: String)? = nil,
                              stillValid: @Sendable () -> Bool) -> CodexHistoryAcceptance {
        func inTime() -> Bool { deadline.map { Date() <= $0 } ?? true }
        switch outcome {
        case .failed, .discarded: return .refused
        default: break
        }
        do {
            return try withPool { pool in
                try pool.write { db -> CodexHistoryAcceptance in
                    guard !ticket.revocation.isRevoked, inTime() else { return .refused }
                    let result = try { () throws -> CodexHistoryAcceptance in
                    let setting = try String.fetchOne(
                        db, sql: "SELECT value FROM settings WHERE key = ?",
                        arguments: [UsageBreakdownSettings.productsEnabledKey])
                    guard UsageBreakdownSettings.isEnabled(setting),
                          try Self.latestSettingChange(db) == ticket.settingChangeId,
                          stillValid() else { return .refused }
                    let account = ticket.account
                    switch outcome {
                    case .reply(let reply):
                        var saved = 0
                        var skipped = reply.dropped
                        for period in reply.periods {
                            if try Self.save(db, period: period, account: account) {
                                saved += 1
                            } else {
                                skipped += 1
                            }
                        }
                        return CodexHistoryAcceptance(accepted: true, evidenceChanged: saved > 0,
                                                      saved: saved, skipped: skipped)
                    case .noReport:
                        try db.execute(sql: """
                            UPDATE codex_history_accounts SET no_report_until = ?
                            WHERE account_key = ?
                            """, arguments: [Self.secondUp(readAt.addingTimeInterval(
                                Self.codexNoReportHold)), account.rawValue])
                        return CodexHistoryAcceptance(accepted: true, evidenceChanged: false,
                                                      saved: 0, skipped: 0)
                    case .refused:
                        try db.execute(sql: """
                            UPDATE codex_history_accounts SET refused = 1 WHERE account_key = ?
                            """, arguments: [account.rawValue])
                        return CodexHistoryAcceptance(accepted: true, evidenceChanged: false,
                                                      saved: 0, skipped: 0)
                    case .rateLimited:
                        if let setting = rateLimitedSetting {
                            try Self.writeSetting(db, key: setting.key, value: setting.value)
                        }
                        return CodexHistoryAcceptance(accepted: true, evidenceChanged: false,
                                                      saved: 0, skipped: 0)
                    case .failed, .discarded:
                        return .refused
                    }
                    }()
                    // Too late to commit: roll the whole transaction back.
                    if result.accepted, !inTime() || ticket.revocation.isRevoked {
                        throw CodexHistoryTooLate()
                    }
                    return result
                }
            }
        } catch is CodexHistoryTooLate {
            Logger.info("Codex history not accepted — past its deadline",
                        component: .sqliteStore)
            return .refused
        } catch {
            Logger.warning("Codex history not accepted", component: .sqliteStore,
                           metadata: ["error": "\(error)"])
            return .refused
        }
    }

    // MARK: - Readers (exact owner)

    /// Every saved week of the account, newest end first, with its rows in OpenAI's order.
    public func codexWeekReports(account: AccountKey) throws -> [CodexWeekReport] {
        guard !account.isUnidentified else { return [] }
        return try withPool { pool in
            try pool.read { db in try Self.reports(db, account: account) }
        }
    }

    /// Tests only: called before the reports query of the evidence read; a throw fails it alone.
    nonisolated(unsafe) public static var codexReportsFaultForTesting: (() throws -> Void)?

    static func reports(_ db: Database, account: AccountKey,
                        faultable: Bool = true) throws -> [CodexWeekReport] {
        if faultable { try codexReportsFaultForTesting?() }
        let rows = try Row.fetchAll(db, sql: """
            SELECT * FROM codex_week_report_rows WHERE account_key = ?
            ORDER BY period_id, position
            """, arguments: [account.rawValue])
        var byPeriod: [String: [CodexWeekReport.Row]] = [:]
        for row in rows {
            byPeriod[row["period_id"], default: []].append(
                CodexWeekReport.Row(key: row["product_key"], basisPoints: row["basis_points"]))
        }
        return try Row.fetchAll(db, sql: """
            SELECT * FROM codex_week_reports WHERE account_key = ?
            ORDER BY ends_at DESC, period_id
            """, arguments: [account.rawValue]).map { row in
            let id: String = row["period_id"]
            return CodexWeekReport(
                periodId: id, plan: row["plan"],
                startsAt: date(row["starts_at"]), endsAt: date(row["ends_at"]),
                windowSeconds: row["window_seconds"],
                usedBasisPoints: row["used_basis_points"],
                hasSurfaceGroup: (row["has_surface_group"] as Int) != 0,
                rows: byPeriod[id] ?? [],
                accountingComplete: flag(row["accounting_complete"]),
                dataAsOf: date(row["data_as_of"]),
                approximate: flag(row["approximate"]),
                coverageComplete: flag(row["coverage_complete"]),
                readAt: Date(timeIntervalSince1970: row["read_at"]))
        }
    }

    // MARK: - Helpers

    private static func historyState(_ db: Database,
                                     account: AccountKey) throws -> CodexHistoryAccountState {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT last_attempt_at, no_report_until, refused FROM codex_history_accounts
            WHERE account_key = ?
            """, arguments: [account.rawValue]) else { return CodexHistoryAccountState() }
        let last: Int? = row["last_attempt_at"]
        let until: Int? = row["no_report_until"]
        let refused: Int = row["refused"]
        return CodexHistoryAccountState(
            lastAttemptAt: last.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            noReportUntil: until.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            refused: refused != 0)
    }

    private static func latestSettingChange(_ db: Database) throws -> Int64? {
        try Int64.fetchOne(db, sql: "SELECT MAX(id) FROM settings_changes WHERE key = ?",
                           arguments: [UsageBreakdownSettings.productsEnabledKey])
    }

    /// Saves one period when it qualifies: week-wide, with an id and an end, already ended at
    /// the read, and either new or newer than the saved revision (`CodexWeekReport.replaces`).
    /// A replacement is whole: the week's old rows go with it. Returns whether it wrote.
    private static func save(_ db: Database, period: CodexWeekReport,
                             account: AccountKey) throws -> Bool {
        guard period.isWeekWide, !period.periodId.isEmpty, let end = period.endsAt,
              end <= period.readAt else { return false }
        if let saved = try savedReport(db, account: account, periodId: period.periodId),
           !period.replaces(saved) {
            return false
        }
        try db.execute(sql: "DELETE FROM codex_week_reports WHERE account_key = ? AND period_id = ?",
                       arguments: [account.rawValue, period.periodId])
        try db.execute(sql: """
            INSERT INTO codex_week_reports (account_key, period_id, plan, starts_at, ends_at,
                window_seconds, used_basis_points, has_surface_group, accounting_complete,
                data_as_of, approximate, coverage_complete, read_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [
                account.rawValue, period.periodId, period.plan,
                period.startsAt?.timeIntervalSince1970, end.timeIntervalSince1970,
                period.windowSeconds, period.usedBasisPoints, period.hasSurfaceGroup ? 1 : 0,
                period.accountingComplete.map { $0 ? 1 : 0 },
                period.dataAsOf?.timeIntervalSince1970,
                period.approximate.map { $0 ? 1 : 0 },
                period.coverageComplete.map { $0 ? 1 : 0 },
                period.readAt.timeIntervalSince1970,
            ])
        for (position, row) in period.rows.enumerated() {
            try db.execute(sql: """
                INSERT INTO codex_week_report_rows (account_key, period_id, position, product_key,
                    basis_points) VALUES (?, ?, ?, ?, ?)
                """, arguments: [account.rawValue, period.periodId, position, row.key,
                                 row.basisPoints])
        }
        return true
    }

    private static func savedReport(_ db: Database, account: AccountKey,
                                    periodId: String) throws -> CodexWeekReport? {
        try reports(db, account: account, faultable: false).first { $0.periodId == periodId }
    }

    private static func date(_ seconds: Double?) -> Date? {
        seconds.map { Date(timeIntervalSince1970: $0) }
    }

    private static func flag(_ value: Int?) -> Bool? { value.map { $0 != 0 } }
}
