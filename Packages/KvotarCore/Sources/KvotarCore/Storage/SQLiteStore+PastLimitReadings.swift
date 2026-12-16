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
        /// Settings cleared in the same transaction once the import is done.
        public var clearedKeys: [String]

        public init(source: PastLimitReading.Source, start: Int, candidates: [Candidate],
                    expectedLiveAccount: AccountKey? = nil, clearedKeys: [String] = []) {
            self.source = source
            self.start = start
            self.candidates = candidates
            self.expectedLiveAccount = expectedLiveAccount
            self.clearedKeys = clearedKeys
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
    }

    /// Writes one source's import in one transaction: stop if it is already done; check the live
    /// account where one is expected; give each reading its owner; keep the readings inside the
    /// range and older than their owner's first own record; collapse exact repeats; write the
    /// rows, in order, and the done mark. Any failure writes nothing.
    public func importPastLimitReadings(_ batch: PastLimitImport) throws -> PastLimitImportResult {
        let tool = batch.source.tool
        return try withPool { pool in
            try pool.write { db in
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
                let owners = try Self.storedSessionOwners(db, tool: tool)
                let cutoffs = try Self.pastLimitCutoffs(db, tool: tool)
                let lower = batch.start - Self.pastLimitsReach
                var kept = Set<PastLimitReading>()
                for candidate in batch.candidates {
                    var reading = candidate.reading
                    reading.tool = tool
                    reading.source = batch.source
                    reading.account = candidate.sessionId.flatMap { owners[$0] }
                        ?? candidate.headerAccount
                    guard reading.readAt > lower, reading.readAt <= batch.start else { continue }
                    if let cutoff = cutoffs.cutoff(for: reading.account),
                       reading.readAt >= cutoff { continue }
                    kept.insert(reading)
                }
                let rows = kept.sorted()
                for row in rows {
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
                for key in batch.clearedKeys {
                    try db.execute(sql: "DELETE FROM settings WHERE key = ?", arguments: [key])
                }
                return .written(rows: rows.count)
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

    private static func pastLimitReading(row: Row) -> PastLimitReading? {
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

    /// Exact records: the account's first sighting, its first polled reading, weekly reading and
    /// run. The earliest wins. An hourly summary counts, by its hour's start, only when its hour
    /// is earlier than the hour of every exact record: a summary of the first polled hour would
    /// otherwise move the cutoff back to the start of that hour, into time Kvotar was watching.
    /// The account that adopted the rows recorded before accounts were tracked counts them as its
    /// own, here only.
    static func pastLimitCutoffs(_ db: Database, tool: Tool) throws -> PastLimitCutoffs {
        let name = tool.rawValue
        var exact: [String?: Int] = [:]
        var hourly: [String?: Int] = [:]
        func take(_ sql: String, into map: inout [String?: Int]) throws {
            for row in try Row.fetchAll(db, sql: sql, arguments: [name]) {
                guard let at = row[1] as Int? else { continue }
                let key = row[0] as String?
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
            SELECT account_key, MIN(hour_start) FROM history_rollups WHERE tool = ?
            GROUP BY account_key
            """, into: &hourly)

        let toolExact = exact.values.min()
        let toolHourly = hourly.values.min()
        if let adopter = try String.fetchOne(db, sql: """
            SELECT account_key FROM known_accounts
            WHERE tool = ? AND adopted_history_before IS NOT NULL
            ORDER BY rowid ASC LIMIT 1
            """, arguments: [name]) {
            if let unowned = exact[nil] { exact[adopter] = min(exact[adopter] ?? unowned, unowned) }
            if let unowned = hourly[nil] {
                hourly[adopter] = min(hourly[adopter] ?? unowned, unowned)
            }
        }
        var byAccount: [AccountKey: Int] = [:]
        for key in Set(exact.keys).union(hourly.keys).compactMap({ $0 }) {
            if let cutoff = combinedCutoff(exact: exact[key], hourly: hourly[key]) {
                byAccount[AccountKey(rawValue: key)] = cutoff
            }
        }
        return PastLimitCutoffs(byAccount: byAccount,
                                tool: combinedCutoff(exact: toolExact, hourly: toolHourly))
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
