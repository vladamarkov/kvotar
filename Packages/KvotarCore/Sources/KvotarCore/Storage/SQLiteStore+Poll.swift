import Foundation
import GRDB

// Typed poll persistence for account adapters (§17, task line 16).
//
// A single poll updates `accounts` (identity), `poll_snapshots` (quota windows + rate-limit
// headers), `model_limit_series` (every model allowance's reported windows, STEP_209) and —
// when the poll carried an active 5-hour window — `quota_series` (the permanent slim series the
// off-machine recompute walks, REV-53) in one transaction so no reader ever
// sees one table newer than another (ARCHITECTURE.md §SQLite access). Called by `PollEngine`;
// adapters never call it.
//
// Timestamps are written as `Int` unix seconds (PATTERNS.md §SQLite rule) — SQLite would
// silently store a `Double` as REAL and break `Int` decoders otherwise.
extension SQLiteStore {

    /// Persists one account-quota poll: upserts `accounts`, appends a `poll_snapshots` row and
    /// (window polls only) a `quota_series` row in a single transaction. Identity columns are
    /// only touched when the snapshot carries a non-nil `email`/`planType` (a poll may succeed
    /// before the startup profile fetch lands). `now` is injectable so the caller's poll clock
    /// and the series row agree to the second (the recompute's newest-pair settlement check
    /// compares them — REV-53/STEP_76). `lastLocalActivityAt` is the §12 liveness timestamp the
    /// caller already holds for this tool; it rides onto the series row so the §12.2 walk and the
    /// `Local source` row read one clock (STEP_173).
    ///
    /// **The account boundary (decision record 0006).** A snapshot that names its account is
    /// stored under it, and this same transaction moves the tool's live account when the
    /// snapshot's account is not the one stored: the live pointer, the account's own row in
    /// `known_accounts`, the reading and the `account_switched` event are written together or not
    /// at all. So a crash or a failed write leaves either the previous account or the complete
    /// switch, and a retry gives exactly one event. The first account ever proven for a tool moves
    /// the pointer without an event. The returned value says which of these happened.
    @discardableResult
    public func writePoll(snapshot: QuotaSnapshot, lastLocalActivityAt: Date? = nil,
                          now nowDate: Date = Date()) throws -> PollWrite {
        let tool = snapshot.tool.rawValue
        let now = Int(nowDate.timeIntervalSince1970)
        let accountKey = snapshot.accountKey?.rawValue
        do {
            return try withPool { pool in
            try pool.write { db in
                var outcome = PollWrite(account: snapshot.accountKey, previousAccount: nil,
                                        change: .none)
                if let accountKey {
                    outcome = try Self.writeAccount(
                        db, snapshot: snapshot, accountKey: accountKey, now: now)
                } else if snapshot.email != nil || snapshot.planType != nil {
                    // No account named (rows from before accounts, or a test reader): identity is upserted only
                    // when the poll has it, and the live pointer is left alone.
                    try db.execute(sql: """
                        INSERT INTO accounts (tool, email, plan_type, updated_at)
                        VALUES (?, ?, ?, ?)
                        ON CONFLICT(tool) DO UPDATE SET
                            email = COALESCE(excluded.email, accounts.email),
                            plan_type = COALESCE(excluded.plan_type, accounts.plan_type),
                            updated_at = excluded.updated_at
                        """, arguments: [tool, snapshot.email, snapshot.planType, now])
                }

                // poll_snapshots — one row per poll. Window + reached columns are nullable:
                // Codex healthy-idle leaves them NULL (§13 Null-window, §17.3 D1). Timestamps
                // written as Int (PATTERNS.md §SQLite rule).
                try db.execute(sql: """
                    INSERT INTO poll_snapshots (
                        tool, polled_at,
                        primary_used_pct, primary_resets_at,
                        secondary_used_pct, secondary_resets_at,
                        rate_limit_reached, extra_usage_is_enabled,
                        spend_control_reached, rate_limit_reset_credits_count,
                        ratelimit_limit, ratelimit_remaining, ratelimit_reset,
                        monthly_limit, monthly_used, monthly_remaining_pct, monthly_resets_at,
                        monthly_currency, monthly_exponent,
                        primary_window_seconds,
                        account_key, plan_type
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [
                        tool,
                        now,
                        snapshot.primaryUsedPct,
                        snapshot.primaryResetsAt.map { Int($0.timeIntervalSince1970) },
                        snapshot.secondaryUsedPct,
                        snapshot.secondaryResetsAt.map { Int($0.timeIntervalSince1970) },
                        snapshot.rateLimitReached.map { $0 ? 1 : 0 },
                        snapshot.extraUsage?.isEnabled == true ? 1 : 0,
                        snapshot.spendControlReached.map { $0 ? 1 : 0 },
                        snapshot.rateLimitResetCreditsCount,
                        snapshot.rateLimitLimit,
                        snapshot.rateLimitRemaining,
                        snapshot.rateLimitReset.map { Int($0.timeIntervalSince1970) },
                        snapshot.monthlyLimit?.limitAmount,
                        snapshot.monthlyLimit?.usedAmount,
                        snapshot.monthlyLimit?.remainingPercent,
                        snapshot.monthlyLimit.map { Int($0.resetsAt.timeIntervalSince1970) },
                        // Unit pair (REV-40): written only for `.money`; NULL,NULL ⇒ `.credits`.
                        snapshot.monthlyLimit.flatMap { limit -> String? in
                            if case .money(let currency, _) = limit.unit { return currency }
                            return nil
                        },
                        snapshot.monthlyLimit.flatMap { limit -> Int? in
                            if case .money(_, let exponent) = limit.unit { return exponent }
                            return nil
                        },
                        // The provider-reported window width (P1-28 — STEP_101). NULL on Claude,
                        // which reports none, and on any Codex payload that omits it.
                        snapshot.primaryWindowSeconds,
                        // Whose reading this is, and the plan it was read under (decision record
                        // 0006). Both NULL on rows recorded before accounts were tracked.
                        accountKey,
                        snapshot.planType,
                    ])
                let pollID = db.lastInsertedRowID

                // quota_series — the permanent off-machine recompute substrate (REV-53). Only
                // window polls land here: a pct without a resets_at can't be attributed to a
                // window. Two polls can share a second (tripwire + scheduled) and a PK conflict
                // must not roll back the whole poll write, so the later one replaces the earlier
                // — **when both belong to the same account.** A row of another account at that
                // second is left untouched and this reading adds no sample to the series for that
                // second (decision record 0006): the key allows one row per tool and second, and
                // one account's sample must never be overwritten by another's. `poll_snapshots`
                // still holds the reading.
                //
                // `last_local_activity_at` (STEP_173) is the §12 liveness timestamp as of this
                // poll — the same value the burn card renders `Local source` from — so the §12.2
                // walk can tell a stretch the user worked through from one they were away for,
                // even when the turn's `token_count` is still twenty minutes from being written
                // (§8.4). Evidence a surface was alive, never an amount: it adds no tokens and
                // moves no rate. Nil is honest and common (nothing observed yet, or a row written
                // before v22) and the walk reads it as no evidence.
                //
                // `primary_window_seconds` (STEP_181) is the provider's own width for this window,
                // the same expression `poll_snapshots` is given above. It is written here because
                // that table is purged at two hours, so a finished window's shape survives nowhere
                // else — and a thirty-day outcome chart that cannot name a width would have to
                // borrow today's, which REV-93 §4 forbids. Nil where the provider reported none
                // (a Codex payload that omits the duration); never invented.
                //
                // The three `secondary_*` columns (STEP_188 — REV-95 §3.1) ride the same row:
                // the weekly window as this poll saw it. The row is still selected by the
                // **primary** window — a poll with no primary anchor writes nothing here, as
                // before — so the weekly is recorded beside its primary, never on its own. Its
                // width is nil on Claude, whose `seven_day` object states none; nothing supplies
                // a constant in its place (REV-93 §4).
                var leftQuotaSeriesRow = false
                if let usedPct = snapshot.primaryUsedPct,
                   let resetsAt = snapshot.primaryResetsAt {
                    try db.execute(sql: """
                        INSERT INTO quota_series
                            (tool, polled_at, primary_used_pct, primary_resets_at,
                             last_local_activity_at, primary_window_seconds,
                             secondary_used_pct, secondary_resets_at, secondary_window_seconds,
                             account_key)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(tool, polled_at) DO UPDATE SET
                            primary_used_pct = excluded.primary_used_pct,
                            primary_resets_at = excluded.primary_resets_at,
                            last_local_activity_at = excluded.last_local_activity_at,
                            primary_window_seconds = excluded.primary_window_seconds,
                            secondary_used_pct = excluded.secondary_used_pct,
                            secondary_resets_at = excluded.secondary_resets_at,
                            secondary_window_seconds = excluded.secondary_window_seconds
                        WHERE quota_series.account_key IS excluded.account_key
                        """, arguments: [
                            tool, now, usedPct, Int(resetsAt.timeIntervalSince1970),
                            lastLocalActivityAt.map { Int($0.timeIntervalSince1970) },
                            snapshot.primaryWindowSeconds,
                            snapshot.secondaryUsedPct,
                            snapshot.secondaryResetsAt.map { Int($0.timeIntervalSince1970) },
                            snapshot.secondaryWindowSeconds,
                            accountKey,
                        ])
                    leftQuotaSeriesRow = db.changesCount > 0
                    if !leftQuotaSeriesRow {
                        Logger.info("quota_series sample left out — another account holds this second",
                                    component: .sqliteStore, metadata: ["tool": tool])
                    }
                }

                // model_limit_series — every model allowance this poll reported, one row per
                // reported window (STEP_209). Not gated on the main primary window: an allowance is
                // reported whether or not a five-hour window is running. A window with nothing in
                // it writes no row, and an allowance with neither an id nor a name has no key and
                // writes none (the Claude adapter already drops those). The same shared-second
                // rule as `quota_series` above: the same account replaces, another account's row
                // is left untouched.
                for limit in snapshot.additionalRateLimits {
                    guard let key = limit.id ?? limit.name else { continue }
                    let windows: [(slot: String, window: AdditionalRateLimit.Window?)] = [
                        ("primary", limit.primary), ("secondary", limit.secondary),
                    ]
                    for (slot, window) in windows {
                        guard let window, !window.isEmpty else { continue }
                        try db.execute(sql: """
                            INSERT INTO model_limit_series
                                (tool, polled_at, limit_key, limit_id, limit_name, window_slot,
                                 used_pct, resets_at, window_seconds, account_key)
                            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                            ON CONFLICT(tool, polled_at, limit_key, window_slot) DO UPDATE SET
                                limit_id = excluded.limit_id,
                                limit_name = excluded.limit_name,
                                used_pct = excluded.used_pct,
                                resets_at = excluded.resets_at,
                                window_seconds = excluded.window_seconds
                            WHERE model_limit_series.account_key IS excluded.account_key
                            """, arguments: [
                                tool, now, key, limit.id, limit.name, slot,
                                window.usedPercent,
                                window.resetsAt.map { Int($0.timeIntervalSince1970) },
                                window.windowSeconds,
                                accountKey,
                            ])
                        if db.changesCount == 0 {
                            Logger.info(
                                "model_limit_series sample left out — another account holds this second",
                                component: .sqliteStore, metadata: ["tool": tool])
                        }
                    }
                }

                // The record of weekly windows and the saved split (usage breakdown), after the
                // ordinary writes, which it does not change. It skips odd data instead of
                // throwing, so only a database error can fail the poll here.
                try Self.writeWeeklyWindow(db, snapshot: snapshot, pollID: pollID, now: now)

                // The weekly readings `quota_series` has no row for, and the record of runs, with
                // the poll's own instant (docs/spec/stops-and-plan-check.md). Each in a savepoint
                // of its own: a failure there is logged and rolls back only its own part.
                Self.writeWeeklySeries(db, snapshot: snapshot, now: now,
                                       leftQuotaSeriesRow: leftQuotaSeriesRow)
                outcome.runWritten = Self.writeReadingRun(db, snapshot: snapshot, now: nowDate)
                return outcome
            }
            }
        } catch {
            Logger.error("Poll write failed", component: .sqliteStore,
                         metadata: ["tool": tool, "error": "\(error)"])
            throw error
        }
    }

    /// The most recent persisted poll for `tool`, restored as a `QuotaSnapshot` + its poll time —
    /// the launch-restore input for the STEP_32 stale-keep display (§9.3). Lossy by design:
    /// columns `poll_snapshots` doesn't carry come back nil/empty (`extraUsage` amounts —
    /// only `extra_usage_is_enabled` is persisted — `source`, `creditsBalance`,
    /// `additionalRateLimits`), which is acceptable for a stale placeholder render.
    ///
    /// **`primaryWindowSeconds` is no longer among the losses** (P1-28 — STEP_101, migration
    /// `v18`). It used to be, and the cost was paid on every launch: with no width,
    /// `primaryWindowLength` falls back to five hours, so the restored card anchored attribution
    /// against a window 144x too short on a 30-day plan, labelled its quota row `Used` instead of
    /// `Weekly used`, and could not evaluate the §11.3 shape backstop at all. Rows written before
    /// `v18` still read NULL and behave as before; Claude rows are NULL permanently.
    /// Returns nil when no poll has ever been persisted.
    ///
    /// **An exact-owner read (decision record 0006).** It returns the newest row of `account` and
    /// of nothing else; `nil` means the rows with no account: what either tool recorded before
    /// accounts were tracked. The email comes from that account's
    /// own row and the plan from the reading itself, never from another account. The restored
    /// snapshot carries `account` as its key.
    public func readLatestPollSnapshot(
        tool: Tool, account: AccountKey? = nil
    ) throws -> (snapshot: QuotaSnapshot, polledAt: Date)? {
        try withPool { pool in
            try pool.read { db in try Self.latestPollSnapshot(db, tool: tool, account: account) }
        }
    }

    /// When the tool was last polled, whatever account the reading belongs to: the poll clock a
    /// relaunch respects. Nothing else of the row is read.
    public func readLatestPollTime(tool: Tool) throws -> Date? {
        try withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: "SELECT MAX(polled_at) FROM poll_snapshots WHERE tool = ?",
                                 arguments: [tool.rawValue])
                    .map { Date(timeIntervalSince1970: TimeInterval($0)) }
            }
        }
    }

    /// The tool's live account and that account's newest reading, in one database read, so a
    /// first proof landing between two reads cannot pair the reading of one account with the
    /// live pointer of another. On a database from before accounts were tracked the account is
    /// nil and the reading is the tool's newest.
    public func readLiveAccountsLatestPollSnapshot(
        tool: Tool
    ) throws -> (account: AccountKey?, latest: (snapshot: QuotaSnapshot, polledAt: Date)?) {
        try withPool { pool in
            try pool.read { db in
                let account = try Self.tracksAccounts(db) ? try String.fetchOne(
                    db, sql: "SELECT account_key FROM accounts WHERE tool = ?",
                    arguments: [tool.rawValue]).map(AccountKey.init(rawValue:)) : nil
                return (account, try Self.latestPollSnapshot(db, tool: tool, account: account))
            }
        }
    }

    private static func latestPollSnapshot(
        _ db: Database, tool: Tool, account: AccountKey?
    ) throws -> (snapshot: QuotaSnapshot, polledAt: Date)? {
        // A database from before accounts were tracked has neither the owner column nor
        // the remembered accounts. Every row there is the tool's one history, and its
        // email and plan are the tool's. Only the command-line tool meets one: it reads
        // without migrating.
        let tracked = try Self.tracksAccounts(db)
        let identity = tracked ? """
            CASE WHEN ps.account_key IS NULL THEN a.email ELSE k.email END AS email,
            CASE WHEN ps.account_key IS NULL THEN a.plan_type
                 ELSE COALESCE(ps.plan_type, k.plan_type) END AS plan_type
            """ : "a.email AS email, a.plan_type AS plan_type"
        let known = tracked ? """
            LEFT JOIN known_accounts k
                ON k.tool = ps.tool AND k.account_key = ps.account_key
            """ : ""
        var arguments: StatementArguments = [tool.rawValue]
        if tracked { arguments += [account?.rawValue] }
        guard let row = try Row.fetchOne(db, sql: """
            SELECT ps.polled_at, ps.primary_used_pct, ps.primary_resets_at,
                   ps.secondary_used_pct, ps.secondary_resets_at,
                   ps.rate_limit_reached, ps.extra_usage_is_enabled,
                   ps.spend_control_reached, ps.rate_limit_reset_credits_count,
                   ps.monthly_limit, ps.monthly_used, ps.monthly_remaining_pct,
                   ps.monthly_resets_at, ps.monthly_currency, ps.monthly_exponent,
                   ps.primary_window_seconds,
                   \(identity)
            FROM poll_snapshots ps
            LEFT JOIN accounts a ON a.tool = ps.tool
            \(known)
            WHERE ps.tool = ? \(tracked ? "AND ps.account_key IS ?" : "")
            ORDER BY ps.polled_at DESC, ps.id DESC
            LIMIT 1
            """, arguments: arguments) else { return nil }
        // Monthly limit restores only when all four columns are present (they are written
        // together or not at all); `source` is not persisted — nil by design (REV-38).
        var monthlyLimit: MonthlyLimit?
        if let limit = row["monthly_limit"] as Double?,
           let used = row["monthly_used"] as Double?,
           let remainingPct = row["monthly_remaining_pct"] as Int?,
           let resetsAt = row["monthly_resets_at"] as Int? {
            // Unit pair (REV-40): `.money` iff both columns are present; both NULL is
            // every Codex/pre-migration row ⇒ `.credits`.
            let unit: QuotaUnit
            if let currency = row["monthly_currency"] as String?,
               let exponent = row["monthly_exponent"] as Int? {
                unit = .money(currency: currency, exponent: exponent)
            } else {
                unit = .credits
            }
            monthlyLimit = MonthlyLimit(
                limitAmount: limit,
                usedAmount: used,
                remainingPercent: remainingPct,
                resetsAt: Date(timeIntervalSince1970: TimeInterval(resetsAt)),
                unit: unit)
        }
        let snapshot = QuotaSnapshot(
            tool: tool,
            primaryUsedPct: row["primary_used_pct"],
            primaryResetsAt: (row["primary_resets_at"] as Int?)
                .map { Date(timeIntervalSince1970: TimeInterval($0)) },
            primaryWindowSeconds: row["primary_window_seconds"],
            secondaryUsedPct: row["secondary_used_pct"],
            secondaryResetsAt: (row["secondary_resets_at"] as Int?)
                .map { Date(timeIntervalSince1970: TimeInterval($0)) },
            rateLimitReached: (row["rate_limit_reached"] as Int?).map { $0 != 0 },
            extraUsage: ExtraUsage(isEnabled: (row["extra_usage_is_enabled"] as Int? ?? 0) != 0),
            spendControlReached: (row["spend_control_reached"] as Int?).map { $0 != 0 },
            rateLimitResetCreditsCount: row["rate_limit_reset_credits_count"],
            monthlyLimit: monthlyLimit,
            email: row["email"],
            planType: row["plan_type"],
            accountKey: account)
        let polledAt = Date(timeIntervalSince1970: TimeInterval(row["polled_at"] as Int? ?? 0))
        return (snapshot, polledAt)
    }

    /// Recent primary-window observations used to rehydrate `ForecastEngine` after relaunch.
    /// Returns raw, oldest-first evidence; reset/drop validation and width-aware trimming remain
    /// the engine's responsibility so persistence cannot define forecast behaviour.
    ///
    /// An exact-owner read, like `readLatestPollSnapshot`: only `account`'s own samples, so one
    /// account's burn rate is never seeded from another's readings.
    public func readForecastSeedSamples(
        tool: Tool, since: Date, account: AccountKey? = nil
    ) throws -> [ForecastEngine.SeedSample] {
        try withPool { pool in
            try pool.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT polled_at, primary_used_pct, primary_resets_at, primary_window_seconds
                    FROM poll_snapshots
                    WHERE tool = ? AND account_key IS ?
                      AND primary_used_pct IS NOT NULL AND polled_at >= ?
                    ORDER BY polled_at ASC, id ASC
                    """, arguments: [tool.rawValue, account?.rawValue,
                                     Int(since.timeIntervalSince1970)])
                .compactMap { row in
                    guard let usedPct = row["primary_used_pct"] as Double?,
                          let polledAt = row["polled_at"] as Int? else { return nil }
                    return ForecastEngine.SeedSample(
                        usedPct: usedPct,
                        polledAt: Date(timeIntervalSince1970: TimeInterval(polledAt)),
                        resetsAt: (row["primary_resets_at"] as Int?)
                            .map { Date(timeIntervalSince1970: TimeInterval($0)) },
                        windowSeconds: row["primary_window_seconds"] as Int?)
                }
            }
        }
    }

    /// Recent monthly-meter readings for the trailing spend rate (REV-47 §2.2 — STEP_65): every
    /// persisted poll since `since` that carried a `monthly_used` value, oldest first. Read-only —
    /// a passive read of already-persisted polls (the ~65-min lookback sits comfortably inside
    /// the 2h `poll_snapshots` retention). Cycle filtering and the rate math live in
    /// `MonthlySpendRate.compute` — this returns raw samples.
    public func readMonthlyUsedSamples(tool: Tool, since: Date,
                                       owner: AccountKey?? = nil) throws -> [MonthlyUsedSample] {
        var filter = ""
        var arguments: StatementArguments = [tool.rawValue, Int(since.timeIntervalSince1970)]
        if let owner {
            filter = "AND account_key IS ?"
            arguments += [owner?.rawValue]
        }
        return
        try withPool { pool in
            try pool.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT polled_at, monthly_used, monthly_resets_at FROM poll_snapshots
                    WHERE tool = ? AND monthly_used IS NOT NULL AND polled_at >= ? \(filter)
                    ORDER BY polled_at ASC, id ASC
                    """, arguments: arguments)
                .map { row in
                    MonthlyUsedSample(
                        polledAt: Date(timeIntervalSince1970: TimeInterval(row["polled_at"] as Int? ?? 0)),
                        usedAmount: row["monthly_used"] as Double? ?? 0,
                        resetsAt: (row["monthly_resets_at"] as Int?)
                            .map { Date(timeIntervalSince1970: TimeInterval($0)) })
                }
            }
        }
    }
}
