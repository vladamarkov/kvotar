import Foundation
import GRDB

// The account boundary in storage (decision record 0006): which account is live per tool, and
// the accounts Kvotar remembers. Keys are digests (`AccountKey`); no raw id is stored.
extension SQLiteStore {

    /// What `writePoll` did about the tool's live account.
    public struct PollWrite: Sendable, Equatable {
        public enum Change: Sendable, Equatable {
            /// The reading belongs to the account that was already live, or names no account.
            case none
            /// The first account ever proven for this tool. The pointer moved; there is no event.
            case firstProof
            /// Another account became live. The `account_switched` event was written in the same
            /// transaction as the reading.
            case switched
        }

        /// The account the reading was stored under; nil when it named none.
        public let account: AccountKey?
        /// The account that was live before this write; nil when there was none.
        public let previousAccount: AccountKey?
        public let change: Change
        /// The reading started or extended a run of the record of runs: the plan check reads
        /// again after it.
        public var runWritten: Bool

        public init(account: AccountKey?, previousAccount: AccountKey?, change: Change,
                    runWritten: Bool = false) {
            self.account = account
            self.previousAccount = previousAccount
            self.change = change
            self.runWritten = runWritten
        }
    }

    /// One remembered account.
    public struct KnownAccount: Sendable, Equatable {
        public let key: AccountKey
        public let email: String?
        public let planType: String?
        public let firstSeenAt: Date
        public let lastSeenAt: Date
        /// Set on the one account that shows the rows recorded before accounts were tracked.
        public let adoptedHistoryBefore: Date?
    }

    /// The tool's live account, as last committed. Nil before any account was proven.
    ///
    /// Also nil on a database from before accounts were tracked, which the command-line tool can
    /// meet: it reads without migrating, and may run before the updated app's first launch.
    public func liveAccountKey(tool: Tool) throws -> AccountKey? {
        try withPool { pool in
            try pool.read { db in
                guard try Self.tracksAccounts(db) else { return nil }
                return try String.fetchOne(
                    db, sql: "SELECT account_key FROM accounts WHERE tool = ?",
                    arguments: [tool.rawValue]).map(AccountKey.init(rawValue:))
            }
        }
    }

    /// Whether `account` is the tool's first identified account, the one whose local side also
    /// reads the sessions that name no account (decision record 0006). Not the adoption mark:
    /// it holds whether or not there were quota rows to adopt. The first account stays the
    /// first, so a caller reads it where it learns the live account, not per query.
    public func isFirstIdentifiedAccount(tool: Tool, account: AccountKey) throws -> Bool {
        try withPool { pool in
            try pool.read { db in
                guard try Self.tracksAccounts(db) else { return false }
                return try Self.firstIdentifiedAccount(db, tool: tool) == account
            }
        }
    }

    /// The `settings` key the tool's one-time pass over its past session files writes when it
    /// is complete (`jsonl_account_tag_done_codex_v2`, `jsonl_account_tag_done_claude`). Before
    /// it, a session with no owner may still be another account's.
    ///
    /// Codex's key has a second version: the pass first ran over plain `.jsonl` files only, and
    /// sessions Codex had already compressed (`.jsonl.zst`) were never read for their owner. The
    /// new key makes the pass run once more on upgrade, now reading those files too; the first
    /// key stays behind in `settings`, unused.
    public static func sessionOwnerPassKey(tool: Tool) -> String {
        switch tool {
        case .codex: "jsonl_account_tag_done_codex_v2"
        case .claude: "jsonl_account_tag_done_claude"
        }
    }

    /// The tool's first identified account: the `known_accounts` row of kind `identified` written
    /// first (the smallest rowid). Not by `first_seen_at`, a wall-clock time: a clock set back
    /// would make a later account first. Nil before one is proven.
    static func firstIdentifiedAccount(_ db: Database, tool: Tool) throws -> AccountKey? {
        try String.fetchOne(db, sql: """
            SELECT account_key FROM known_accounts
            WHERE tool = ? AND kind = 'identified'
            ORDER BY rowid ASC LIMIT 1
            """, arguments: [tool.rawValue]).map(AccountKey.init(rawValue:))
    }

    /// Whether this database has the account columns (migration `v26_account_boundary`).
    static func tracksAccounts(_ db: Database) throws -> Bool {
        try db.columns(in: "poll_snapshots").contains { $0.name == "account_key" }
    }

    /// Whether `account` arrived by a switch and its silent notification baseline has not been
    /// recorded yet.
    public func isBaselinePending(tool: Tool, account: AccountKey) throws -> Bool {
        try withPool { pool in
            try pool.read { db in
                try Bool.fetchOne(db, sql: """
                    SELECT baseline_pending FROM known_accounts WHERE tool = ? AND account_key = ?
                    """, arguments: [tool.rawValue, account.rawValue]) ?? false
            }
        }
    }

    /// Records an arrival's silent baseline: the `settings` values that say "already seen" and
    /// the end of the "baseline owed" mark, in one transaction. Either all of it is on disk or
    /// none, so the mark can never be gone while a value it stands for is missing.
    public func commitBaseline(tool: Tool, account: AccountKey?,
                               settings: [(key: String, value: String?)]) throws {
        let now = Int(Date().timeIntervalSince1970)
        do {
            try withPool { pool in
                try pool.write { db in
                    for entry in settings {
                        let existing = try Row.fetchOne(
                            db, sql: "SELECT value FROM settings WHERE key = ?",
                            arguments: [entry.key])
                        let oldValue: String? = existing?["value"]
                        if existing != nil, oldValue == entry.value { continue }
                        try db.execute(sql: """
                            INSERT OR REPLACE INTO settings (key, value, updated_at)
                            VALUES (?, ?, ?)
                            """, arguments: [entry.key, entry.value, now])
                        try db.execute(sql: """
                            INSERT INTO settings_changes (changed_at, key, old_value, new_value)
                            VALUES (?, ?, ?, ?)
                            """, arguments: [now, entry.key, oldValue, entry.value])
                    }
                    if let account {
                        try db.execute(sql: """
                            UPDATE known_accounts SET baseline_pending = 0
                            WHERE tool = ? AND account_key = ?
                            """, arguments: [tool.rawValue, account.rawValue])
                    }
                }
            }
        } catch {
            // Nothing was written and the mark stays, so the account's next evaluation is
            // silent once more. Never the other way round.
            Logger.error("Notification baseline not written", component: .sqliteStore,
                         metadata: ["tool": tool.rawValue, "error": "\(error)"])
            throw error
        }
    }

    public func clearBaselinePending(tool: Tool, account: AccountKey) throws {
        do {
            try withPool { pool in
                try pool.write { db in
                    try db.execute(sql: """
                        UPDATE known_accounts SET baseline_pending = 0
                        WHERE tool = ? AND account_key = ?
                        """, arguments: [tool.rawValue, account.rawValue])
                }
            }
        } catch {
            // The mark stays, so the account's next evaluation is silent once more. Never the
            // other way round.
            Logger.error("Baseline mark not cleared", component: .sqliteStore,
                         metadata: ["tool": tool.rawValue, "error": "\(error)"])
            throw error
        }
    }

    /// The remembered accounts of a tool, oldest first.
    public func knownAccounts(tool: Tool) throws -> [KnownAccount] {
        try withPool { pool in try pool.read { db in try Self.knownAccounts(db, tool: tool) } }
    }

    /// The same, inside a transaction the caller holds.
    static func knownAccounts(_ db: Database, tool: Tool) throws -> [KnownAccount] {
        try Row.fetchAll(db, sql: """
            SELECT account_key, email, plan_type, first_seen_at, last_seen_at,
                   adopted_history_before
            FROM known_accounts WHERE tool = ?
            ORDER BY first_seen_at ASC, account_key ASC
            """, arguments: [tool.rawValue]).map { row in
            KnownAccount(
                key: AccountKey(rawValue: row["account_key"]),
                email: row["email"], planType: row["plan_type"],
                firstSeenAt: Date(timeIntervalSince1970: TimeInterval(row["first_seen_at"] as Int)),
                lastSeenAt: Date(timeIntervalSince1970: TimeInterval(row["last_seen_at"] as Int)),
                adoptedHistoryBefore: (row["adopted_history_before"] as Int?)
                    .map { Date(timeIntervalSince1970: TimeInterval($0)) })
        }
    }

    /// The account part of one poll write. Runs inside `writePoll`'s transaction.
    static func writeAccount(_ db: Database, snapshot: QuotaSnapshot, accountKey: String,
                             now: Int) throws -> PollWrite {
        let tool = snapshot.tool.rawValue
        let previous = try String.fetchOne(
            db, sql: "SELECT account_key FROM accounts WHERE tool = ?", arguments: [tool])
        let isUnidentified = snapshot.accountKey?.isUnidentified == true

        // Adoption: the first identified account of a tool shows the rows recorded before
        // accounts were tracked, for display only. Decided before this account's row exists. The
        // unidentified account never adopts, and at most one account per tool carries the mark.
        var adoptedBefore: Int?
        if !isUnidentified {
            let identifiedBefore = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM known_accounts WHERE tool = ? AND kind = 'identified'
                """, arguments: [tool]) ?? 0
            if identifiedBefore == 0 {
                if try Self.hasRowsWithNoAccount(db, tool: tool) { adoptedBefore = now }
                try Self.carryPlainNotificationState(db, snapshot: snapshot,
                                                     to: accountKey, now: now)
            }
        }

        // The account's own row. Its email and plan are only ever its own: a later poll that
        // omits one keeps what this account had, never what another account has.
        try db.execute(sql: """
            INSERT INTO known_accounts
                (tool, account_key, kind, email, plan_type, first_seen_at, last_seen_at,
                 adopted_history_before)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(tool, account_key) DO UPDATE SET
                email = COALESCE(excluded.email, known_accounts.email),
                plan_type = COALESCE(excluded.plan_type, known_accounts.plan_type),
                last_seen_at = excluded.last_seen_at
            """, arguments: [
                tool, accountKey, isUnidentified ? "unidentified" : "identified",
                snapshot.email, snapshot.planType, now, now, adoptedBefore,
            ])

        // The live pointer. `accounts` keeps showing the live account's email and plan: while the
        // account is the same a missing value keeps the stored one, and when the account differs
        // both are replaced, also by nothing, so the previous account's label is never borrowed.
        try db.execute(sql: """
            INSERT INTO accounts (tool, email, plan_type, updated_at, account_key)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(tool) DO UPDATE SET
                email = CASE WHEN accounts.account_key IS excluded.account_key
                             THEN COALESCE(excluded.email, accounts.email)
                             ELSE excluded.email END,
                plan_type = CASE WHEN accounts.account_key IS excluded.account_key
                                 THEN COALESCE(excluded.plan_type, accounts.plan_type)
                                 ELSE excluded.plan_type END,
                updated_at = excluded.updated_at,
                account_key = excluded.account_key
            """, arguments: [tool, snapshot.email, snapshot.planType, now, accountKey])

        guard previous != accountKey else {
            return PollWrite(account: snapshot.accountKey,
                             previousAccount: snapshot.accountKey, change: .none)
        }
        guard let previous else {
            return PollWrite(account: snapshot.accountKey, previousAccount: nil,
                             change: .firstProof)
        }
        // The arrival owes a silent notification baseline. The mark is part of this transaction,
        // so a switch can never be on disk without it.
        try db.execute(sql: """
            UPDATE known_accounts SET baseline_pending = 1 WHERE tool = ? AND account_key = ?
            """, arguments: [tool, accountKey])
        try db.execute(sql: """
            INSERT INTO discontinuity_events
                (tool, event_type, observed_at, window_type, old_value, new_value,
                 utilization_pct, account_key)
            VALUES (?, ?, ?, NULL, ?, ?, ?, ?)
            """, arguments: [
                tool, DiscontinuityObservation.EventType.accountSwitched.rawValue, now,
                previous, accountKey, snapshot.primaryUsedPct, accountKey,
            ])
        return PollWrite(account: snapshot.accountKey,
                         previousAccount: AccountKey(rawValue: previous), change: .switched)
    }

    /// The update's one carry of notification state: what the plain per-tool keys say was
    /// already sent (a block, a nearly-spent warning, a weekly step, a pre-reset notice) becomes
    /// the first identified account's own, so it is not sent again after the update. Runs only
    /// in the transaction that writes the tool's first identified account, so it happens once
    /// and never for the unidentified account or a later one. A value the account already has
    /// is kept, and the plain keys stay as they are.
    private static func carryPlainNotificationState(_ db: Database, snapshot: QuotaSnapshot,
                                                    to accountKey: String, now: Int) throws {
        let tool = snapshot.tool
        let account = AccountKey(rawValue: accountKey)
        func insertOwn(_ key: String, _ value: String) throws {
            let own = AccountKey.settingsKey(key, account: account)
            try db.execute(sql: """
                INSERT INTO settings (key, value, updated_at) VALUES (?, ?, ?)
                ON CONFLICT(key) DO NOTHING
                """, arguments: [own, value, now])
            guard db.changesCount > 0 else { return }
            try db.execute(sql: """
                INSERT INTO settings_changes (changed_at, key, old_value, new_value)
                VALUES (?, ?, NULL, ?)
                """, arguments: [now, own, value])
        }
        for key in NotificationEngine.accountSettingsKeys(for: tool) {
            guard let value = try String.fetchOne(
                db, sql: "SELECT value FROM settings WHERE key = ?", arguments: [key]) else {
                continue
            }
            try insertOwn(key, value)
        }
        // A "resets soon" notice sent in this window before accounts were tracked is capped by a
        // row that names no account, which the account's own cap does not count: the window is
        // marked as past its pre-reset notice for the account instead.
        guard let resetsAt = snapshot.primaryResetsAt else { return }
        let mark = NotificationEngine.PreResetMark(resetsAt: resetsAt,
                                                   windowSeconds: snapshot.primaryWindowSeconds)
        let start = mark.resetsAt - mark.windowSeconds
        let jitter = Int(QuotaSnapshot.resetJitterTolerance)
        guard try Bool.fetchOne(db, sql: """
            SELECT EXISTS(SELECT 1 FROM notification_events
                          WHERE tool = ? AND event_type = ? AND account_key IS NULL
                            AND window_start BETWEEN ? AND ?)
            """, arguments: [tool.rawValue, NotificationEventType.windowResetPre.rawValue,
                             start - jitter, start + jitter]) == true else { return }
        try insertOwn(NotificationEngine.preResetSeenKey(tool), mark.stored)
    }

    /// Whether the tool has quota history that names no account: anything recorded before
    /// accounts were tracked.
    private static func hasRowsWithNoAccount(_ db: Database, tool: String) throws -> Bool {
        for table in ["quota_series", "poll_snapshots", "history_rollups"] {
            if try Bool.fetchOne(db, sql: """
                SELECT EXISTS(SELECT 1 FROM \(table) WHERE tool = ? AND account_key IS NULL)
                """, arguments: [tool]) == true { return true }
        }
        return false
    }
}
