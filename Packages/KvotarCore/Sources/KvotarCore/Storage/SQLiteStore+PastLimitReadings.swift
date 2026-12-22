import Foundation
import GRDB

// The limit readings a tool recorded before Kvotar watched it (docs/spec/stops-and-plan-check.md,
// "Past limit readings"; docs/spec/storage.md). Each source is imported once: its checked readings
// are collected in memory, then its rows and its done mark are written in one transaction, so there
// is never a half import and a retry starts clean. The table is permanent and is never written
// anywhere else.
extension SQLiteStore {

    /// The settings key set when a source's import is done.
    public static func pastLimitsDoneKey(_ source: PastLimitReading.Source) -> String {
        "past_limits_done_\(source.tool.rawValue)"
    }

    /// The settings key holding a source's import start, stored before its first attempt and used
    /// by every retry: the import covers the 90 days before it.
    public static func pastLimitsStartedKey(_ source: PastLimitReading.Source) -> String {
        "past_limits_started_\(source.tool.rawValue)"
    }

    /// The settings key holding, per session id, how many imports met that session's file
    /// unreadable. Saved only with an import that returns for another try; cleared when done.
    public static func pastLimitsUnreadableKey(_ source: PastLimitReading.Source) -> String {
        "past_limits_unreadable_\(source.tool.rawValue)"
    }

    /// After this many imports that met it unreadable, a file is left out and the import finishes.
    public static let pastLimitsAttemptsBeforeLeavingOut = 3

    /// A fixed kind for a failed write, for a log line: an SQLite result code or an error type,
    /// never the error's text.
    public static func errorKindForLog(_ error: Error) -> String { errorKind(error) }

    /// How far back an import reaches from its start.
    public static let pastLimitsReach = 90 * 86_400

    /// One source's import, ready to be written.
    public struct PastLimitImport: Sendable {
        /// One checked reading and what is known of its owner before the store is asked. The
        /// owner is, in this order: the session's owner as stored, `headerAccount`, none.
        public struct Candidate: Sendable, Hashable {
            /// The session the reading came from; nil for a file that belongs to no session.
            public var sessionId: String?
            public var headerAccount: AccountKey?
            /// The reading, with `account` nil: it is set by the write.
            public var reading: PastLimitReading

            public init(sessionId: String?, headerAccount: AccountKey?,
                        reading: PastLimitReading) {
                self.sessionId = sessionId
                self.headerAccount = headerAccount
                self.reading = reading
            }
        }

        public var source: PastLimitReading.Source
        /// The import's start (`pastLimitsStartedKey`), unix seconds. Readings after it, or not
        /// after `start − pastLimitsReach`, are left out.
        public var start: Int
        public var candidates: [Candidate]
        /// Set for a source that belongs to a proven account: nothing is written unless it is
        /// still the tool's live account.
        public var expectedLiveAccount: AccountKey?
        /// The sessions whose files could not be read in this attempt.
        public var unreadableSessions: Set<String>

        public init(source: PastLimitReading.Source, start: Int, candidates: [Candidate],
                    expectedLiveAccount: AccountKey? = nil, unreadableSessions: Set<String> = []) {
            self.source = source
            self.start = start
            self.candidates = candidates
            self.expectedLiveAccount = expectedLiveAccount
            self.unreadableSessions = unreadableSessions
        }
    }

    /// What `importPastLimitReadings` did.
    public enum PastLimitImportResult: Sendable, Equatable {
        /// The rows and the done mark were written.
        case written(rows: Int)
        /// The done mark was already set: nothing was written.
        case alreadyDone
        /// The expected account is no longer the live one: nothing was written.
        case ownerChanged
        /// A file could not be read and has not yet been met unreadable often enough to be left
        /// out: one attempt was counted for it, and nothing else was written.
        case tryAgain
        /// The import was cancelled before it committed: nothing was written.
        case cancelled
    }

    private struct ImportCancelled: Error {}

    /// The stored start of a source's import, or `now` stored as its start the first time; nil
    /// when the import is done. A failure logs a fixed kind and throws.
    public func pastLimitStart(source: PastLimitReading.Source, now: Int) throws -> Int? {
        do {
            return try withPool { pool in
                try pool.write { db -> Int? in
                    if try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = ?",
                                           arguments: [Self.pastLimitsDoneKey(source)]) != nil {
                        return nil
                    }
                    let key = Self.pastLimitsStartedKey(source)
                    if let stored = try String.fetchOne(
                        db, sql: "SELECT value FROM settings WHERE key = ?", arguments: [key]) {
                        guard let start = Int(stored) else { throw PastLimitStartUnreadable() }
                        return start
                    }
                    try Self.writeSetting(db, key: key, value: String(now))
                    return now
                }
            }
        } catch {
            Logger.error("Past limit start write failed", component: .sqliteStore,
                         metadata: ["tool": source.tool.rawValue,
                                    "error": Self.errorKind(error)])
            throw error
        }
    }

    /// How many candidates or rows an import handles between two cancellation checks: often
    /// enough that a quit during a large import is seen well inside the quit's two seconds.
    static let pastLimitsCancelCheckEvery = 1_000

    /// Throws when cancelled, checked at every `pastLimitsCancelCheckEvery`-th index after the
    /// first.
    private static func checkEvery(_ index: Int, _ isCancelled: () -> Bool) throws {
        guard index > 0, index % pastLimitsCancelCheckEvery == 0 else { return }
        guard !isCancelled() else { throw ImportCancelled() }
    }

    /// The stored start is not a number.
    public struct PastLimitStartUnreadable: Error {}

    /// Writes one source's import in one transaction: stop if it is cancelled or already done;
    /// check the live account where one is expected; when a file could not be read, count one
    /// attempt for its session and, unless every such file has been met often enough to be left
    /// out, save the counts and return for another try; otherwise give each reading its owner,
    /// keep the readings inside the range and older than their owner's first own record, collapse
    /// exact repeats, write the rows in order, the done mark, and clear the counts. Cancellation
    /// is checked every thousand candidates and rows, around the sort, and again just before
    /// either outcome commits. Any failure writes nothing, and logs
    /// a fixed kind.
    public func importPastLimitReadings(
        _ batch: PastLimitImport,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> PastLimitImportResult {
        let tool = batch.source.tool
        do {
            return try withPool { pool in
                try pool.write { db in
                    guard !isCancelled() else { throw ImportCancelled() }
                    let doneKey = Self.pastLimitsDoneKey(batch.source)
                    if try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = ?",
                                           arguments: [doneKey]) != nil {
                        return .alreadyDone
                    }
                    if let expected = batch.expectedLiveAccount {
                        let live = try String.fetchOne(
                            db, sql: "SELECT account_key FROM accounts WHERE tool = ?",
                            arguments: [tool.rawValue])
                        guard live == expected.rawValue else { return .ownerChanged }
                    }
                    let attemptsKey = Self.pastLimitsUnreadableKey(batch.source)
                    let storedAttempts = try String.fetchOne(
                        db, sql: "SELECT value FROM settings WHERE key = ?",
                        arguments: [attemptsKey])
                    if !batch.unreadableSessions.isEmpty {
                        var attempts = storedAttempts.flatMap {
                            try? JSONDecoder().decode([String: Int].self, from: Data($0.utf8))
                        } ?? [:]
                        for session in batch.unreadableSessions {
                            attempts[session, default: 0] += 1
                        }
                        let leftOut = batch.unreadableSessions.allSatisfy {
                            attempts[$0, default: 0] >= Self.pastLimitsAttemptsBeforeLeavingOut
                        }
                        if !leftOut {
                            let encoder = JSONEncoder()
                            encoder.outputFormatting = [.sortedKeys]
                            try Self.writeSetting(
                                db, key: attemptsKey,
                                value: String(decoding: try encoder.encode(attempts),
                                              as: UTF8.self))
                            guard !isCancelled() else { throw ImportCancelled() }
                            return .tryAgain
                        }
                    }
                    let owners = try Self.storedSessionOwners(db, tool: tool)
                    let cutoffs = try Self.pastLimitCutoffs(db, tool: tool)
                    let lower = batch.start - Self.pastLimitsReach
                    var kept = Set<PastLimitReading>()
                    for (index, candidate) in batch.candidates.enumerated() {
                        try Self.checkEvery(index, isCancelled)
                        var reading = candidate.reading
                        reading.tool = tool
                        reading.source = batch.source
                        reading.account = candidate.sessionId.flatMap { owners[$0] }
                            ?? candidate.headerAccount
                        guard reading.readAt > lower, reading.readAt <= batch.start else {
                            continue
                        }
                        if let cutoff = cutoffs.cutoff(for: reading.account),
                           reading.readAt >= cutoff { continue }
                        kept.insert(reading)
                    }
                    guard !isCancelled() else { throw ImportCancelled() }
                    let rows = kept.sorted()
                    guard !isCancelled() else { throw ImportCancelled() }
                    for (index, row) in rows.enumerated() {
                        try Self.checkEvery(index, isCancelled)
                        try db.execute(sql: """
                            INSERT INTO past_limit_readings
                                (tool, source, account_key, read_at, limit_key, limit_name, slot,
                                 used_pct, resets_at, window_seconds, plan_type)
                            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                            """, arguments: [row.tool.rawValue, row.source.rawValue,
                                             row.account?.rawValue, row.readAt, row.limitKey,
                                             row.limitName, row.slot.rawValue, row.usedPct,
                                             row.resetsAt, row.windowSeconds, row.planType])
                    }
                    try Self.writeSetting(db, key: doneKey, value: String(batch.start))
                    // Cleared as other settings are, with an audit row; never added when absent.
                    if storedAttempts != nil {
                        try Self.writeSetting(db, key: attemptsKey, value: nil)
                    }
                    guard !isCancelled() else { throw ImportCancelled() }
                    return .written(rows: rows.count)
                }
            }
        } catch is ImportCancelled {
            return .cancelled
        } catch {
            Logger.error("Past limit import write failed", component: .sqliteStore,
                         metadata: ["tool": tool.rawValue, "error": Self.errorKind(error)])
            throw error
        }
    }

    /// One account's past readings and whether the source's import is done, read in one
    /// transaction, so an import committing its rows and its done mark together is seen whole or
    /// not at all.
    public func readPastLimitState(tool: Tool, account: AccountKey?,
                                   source: PastLimitReading.Source) throws
        -> (readings: [PastLimitReading], importDone: Bool) {
        try withPool { pool in
            try pool.read { db in
                let readings = try Row.fetchAll(db, sql: """
                    SELECT * FROM past_limit_readings
                    WHERE tool = ? AND account_key IS ?
                    """, arguments: [tool.rawValue, account?.rawValue])
                    .compactMap(Self.pastLimitReading(row:)).sorted()
                let done = try String.fetchOne(
                    db, sql: "SELECT value FROM settings WHERE key = ?",
                    arguments: [Self.pastLimitsDoneKey(source)])
                return (readings, done != nil)
            }
        }
    }

    /// The tool's past readings of one account (nil: those with no account), in the order they
    /// were written: `read_at`, `resets_at`, `used_pct`, then the rest.
    public func readPastLimitReadings(tool: Tool, account: AccountKey?) throws
        -> [PastLimitReading] {
        try withPool { pool in
            try pool.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT * FROM past_limit_readings
                    WHERE tool = ? AND account_key IS ?
                    """, arguments: [tool.rawValue, account?.rawValue])
                    .compactMap(Self.pastLimitReading(row:)).sorted()
            }
        }
    }

    static func pastLimitReading(row: Row) -> PastLimitReading? {
        guard let tool = (row["tool"] as String?).flatMap(Tool.init(rawValue:)),
              let source = (row["source"] as String?).flatMap(PastLimitReading.Source.init),
              let slot = (row["slot"] as String?).flatMap(PastLimitReading.Slot.init),
              let readAt = row["read_at"] as Int?, let usedPct = row["used_pct"] as Double?,
              let limitKey = row["limit_key"] as String? else { return nil }
        return PastLimitReading(
            tool: tool, source: source,
            account: (row["account_key"] as String?).map(AccountKey.init(rawValue:)),
            readAt: readAt, limitKey: limitKey, limitName: row["limit_name"], slot: slot,
            usedPct: usedPct, resetsAt: row["resets_at"], windowSeconds: row["window_seconds"],
            planType: row["plan_type"])
    }

    // MARK: - Owners and cutoffs

    /// The first own record of each account of a tool, by which a past reading is kept only when
    /// it is older (`cutoff(for:)`).
    public struct PastLimitCutoffs: Sendable, Equatable {
        /// Accounts with at least one own record.
        public var byAccount: [AccountKey: Int]
        /// The tool's first record of any account, or none: the cutoff of a reading with no
        /// account.
        public var tool: Int?

        /// Nil: no own record yet, so every reading up to the import's start is kept.
        public func cutoff(for account: AccountKey?) -> Int? {
            guard let account else { return tool }
            return byAccount[account]
        }
    }

    /// The tool's cutoffs (`PastLimitCutoffs`).
    public func pastLimitCutoffs(tool: Tool) throws -> PastLimitCutoffs {
        try withPool { pool in try pool.read { db in try Self.pastLimitCutoffs(db, tool: tool) } }
    }

    /// The sessions a past-limit sweep need not read: their stored owner was already watched at
    /// `lowerBound`, so none of their readings after it can be kept. A session with no stored
    /// owner, or whose owner has no record yet, is not in the set.
    public func pastLimitSessionsWatchedBefore(tool: Tool, lowerBound: Int) throws -> Set<String> {
        try withPool { pool in
            try pool.read { db in
                let cutoffs = try Self.pastLimitCutoffs(db, tool: tool)
                var sessions = Set<String>()
                for (session, owner) in try Self.storedSessionOwners(db, tool: tool) {
                    if let cutoff = cutoffs.byAccount[owner], cutoff <= lowerBound {
                        sessions.insert(session)
                    }
                }
                return sessions
            }
        }
    }

    /// Every session of the tool whose owner is stored.
    private static func storedSessionOwners(_ db: Database, tool: Tool) throws
        -> [String: AccountKey] {
        var owners: [String: AccountKey] = [:]
        let rows = try Row.fetchCursor(db, sql: """
            SELECT session_id, account_key FROM local_sessions
            WHERE tool = ? AND account_key IS NOT NULL
            """, arguments: [tool.rawValue])
        while let row = try rows.next() {
            if let session = row["session_id"] as String?, let key = row["account_key"] as String? {
                owners[session] = AccountKey(rawValue: key)
            }
        }
        return owners
    }

    /// Tests only: called each time the cutoffs are worked out.
    nonisolated(unsafe) static var pastLimitCutoffsHookForTesting: ((Tool) -> Void)?

    /// Exact records: the account's first sighting, its first polled reading, weekly reading and
    /// run. The earliest wins. An account's hourly summary counts, by its hour's start, only when
    /// its hour is earlier than the hour of every exact record of that account: a summary of the
    /// first polled hour would otherwise move the cutoff back to the start of that hour, into time
    /// Kvotar was watching, and the account's exact records are permanent.
    ///
    /// The rows recorded before accounts were tracked (no account) are resolved apart, because
    /// their exact record can be a snapshot the cleanup later folds into an hour: the earliest of
    /// their exact records and their earliest hour, taken at its one poll's time when it holds one
    /// poll, else from its start. That legacy cutoff is the adopter's as well as its own, and the
    /// tool's cutoff is the earliest of every account's and the legacy one.
    static func pastLimitCutoffs(_ db: Database, tool: Tool) throws -> PastLimitCutoffs {
        pastLimitCutoffsHookForTesting?(tool)
        let name = tool.rawValue
        var exact: [String: Int] = [:]
        var hourly: [String: Int] = [:]
        var legacy: Int?
        func lower(_ value: Int?) { if let value { legacy = min(legacy ?? value, value) } }
        func take(_ sql: String, into map: inout [String: Int]) throws {
            for row in try Row.fetchAll(db, sql: sql, arguments: [name]) {
                guard let at = row[1] as Int? else { continue }
                guard let key = row[0] as String? else { lower(at); continue }
                map[key] = min(map[key] ?? at, at)
            }
        }
        try take("""
            SELECT account_key, MIN(first_seen_at) FROM known_accounts WHERE tool = ?
            GROUP BY account_key
            """, into: &exact)
        for (table, column) in [("quota_series", "polled_at"), ("weekly_series", "polled_at"),
                                ("poll_snapshots", "polled_at"), ("reading_runs", "first_at")] {
            try take("""
                SELECT account_key, MIN(\(column)) FROM \(table) WHERE tool = ?
                GROUP BY account_key
                """, into: &exact)
        }
        try take("""
            SELECT account_key, MIN(hour_start) FROM history_rollups
            WHERE tool = ? AND account_key IS NOT NULL
            GROUP BY account_key
            """, into: &hourly)
        if let hour = try Row.fetchOne(db, sql: """
            SELECT hour_start, snapshot_count, last_polled_at FROM history_rollups
            WHERE tool = ? AND account_key IS NULL
            ORDER BY hour_start ASC LIMIT 1
            """, arguments: [name]) {
            let start: Int = hour["hour_start"]
            let count: Int = hour["snapshot_count"]
            let last: Int = hour["last_polled_at"]
            lower(count == 1 ? last : start)
        }

        var byAccount: [AccountKey: Int] = [:]
        for key in Set(exact.keys).union(hourly.keys) {
            if let cutoff = combinedCutoff(exact: exact[key], hourly: hourly[key]) {
                byAccount[AccountKey(rawValue: key)] = cutoff
            }
        }
        if let legacy, let adopter = try String.fetchOne(db, sql: """
            SELECT account_key FROM known_accounts
            WHERE tool = ? AND adopted_history_before IS NOT NULL
            ORDER BY rowid ASC LIMIT 1
            """, arguments: [name]) {
            let key = AccountKey(rawValue: adopter)
            byAccount[key] = min(byAccount[key] ?? legacy, legacy)
        }
        let toolCutoff = (Array(byAccount.values) + (legacy.map { [$0] } ?? [])).min()
        return PastLimitCutoffs(byAccount: byAccount, tool: toolCutoff)
    }

    /// The earliest exact record, or the earliest hourly summary when its hour is earlier than
    /// that record's hour.
    static func combinedCutoff(exact: Int?, hourly: Int?) -> Int? {
        guard let hourly else { return exact }
        guard let exact else { return hourly }
        let exactHour = exact - ((exact % 3_600) + 3_600) % 3_600
        return hourly < exactHour ? hourly : exact
    }
}

extension PastLimitReading.Source {
    /// The tool the source belongs to.
    public var tool: Tool {
        switch self {
        case .codexLog: .codex
        case .claudeApp: .claude
        }
    }
}
