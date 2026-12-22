import Foundation
import GRDB

// The record of runs and the weekly readings (docs/spec/stops-and-plan-check.md, "The stop
// record"; docs/spec/storage.md). Both are written by `writePoll`, inside the poll's own
// transaction and with the poll's own instant, each in a savepoint of its own: a failure here rolls
// back only its own part, is logged without contents, and keeps the poll. Both tables are
// permanent and hold readings, never conclusions: stops are worked out by `StopReader`.
extension SQLiteStore {

    /// Runs one account may start in a UTC day before one line is logged. A provider that
    /// alternated on every poll would come near 720.
    static let runsPerDayLogThreshold = 300

    /// One fresh reading into the account's runs: the latest run is extended by one `UPDATE`, or a
    /// new one starts by one `INSERT`. A reading with no account key writes nothing. A latest run
    /// that cannot be decoded is left as it is and a new one starts. Returns whether a run was
    /// started or extended: the plan check reads again after each one.
    @discardableResult
    static func writeReadingRun(_ db: Database, snapshot: QuotaSnapshot, now: Date) -> Bool {
        guard let observation = RunObservation(snapshot: snapshot, now: now) else { return false }
        let tool = snapshot.tool.rawValue
        do {
            try db.inSavepoint {
                let row = try Row.fetchOne(db, sql: """
                    SELECT * FROM reading_runs WHERE tool = ? AND account_key = ?
                    ORDER BY id DESC LIMIT 1
                    """, arguments: [tool, observation.accountKey])
                var latest: ReadingRun?
                if let row {
                    latest = ReadingRun(row: row)
                    if latest == nil {
                        Logger.warning("Latest reading run unreadable — a new run starts",
                                       component: .sqliteStore, metadata: ["tool": tool])
                    }
                }
                if let latest, latest.newRunReason(for: observation) == nil {
                    try update(db, latest.extended(with: observation))
                } else {
                    try insert(db, ReadingRun.started(with: observation))
                    try logIfManyRuns(db, observation: observation)
                }
                return .commit
            }
            return true
        } catch {
            Logger.error("Reading run not written — the poll is kept", component: .sqliteStore,
                         metadata: ["tool": tool, "error": Self.errorKind(error)])
            return false
        }
    }

    /// The weekly readings `quota_series` has no row for: written only when this poll left no
    /// `quota_series` row of its own, one row per weekly slot. A seven-day primary, and a secondary
    /// of seven days or with no width (Claude states none). The reset is `secondaryResetsAt`, as in
    /// `quota_series`. Same account, second and slot: the later one replaces.
    static func writeWeeklySeries(_ db: Database, snapshot: QuotaSnapshot, now: Int,
                                  leftQuotaSeriesRow: Bool) {
        guard !leftQuotaSeriesRow, let account = snapshot.accountKey?.rawValue else { return }
        let rows = weeklySeriesRows(snapshot)
        guard !rows.isEmpty else { return }
        let tool = snapshot.tool.rawValue
        do {
            try db.inSavepoint {
                for row in rows {
                    try db.execute(sql: """
                        INSERT INTO weekly_series
                            (tool, account_key, polled_at, slot, used_pct, resets_at, window_seconds)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(tool, account_key, polled_at, slot) DO UPDATE SET
                            used_pct = excluded.used_pct,
                            resets_at = excluded.resets_at,
                            window_seconds = excluded.window_seconds
                        """, arguments: [tool, account, now, row.slot, row.usedPct, row.resetsAt,
                                         row.windowSeconds])
                }
                return .commit
            }
        } catch {
            Logger.error("Weekly reading not written — the poll is kept", component: .sqliteStore,
                         metadata: ["tool": tool, "error": Self.errorKind(error)])
        }
    }

    /// The seven days of a weekly window.
    static let weeklyWindowSeconds = 604_800

    static func weeklySeriesRows(
        _ snapshot: QuotaSnapshot
    ) -> [(slot: String, usedPct: Double?, resetsAt: Int?, windowSeconds: Int?)] {
        var rows: [(slot: String, usedPct: Double?, resetsAt: Int?, windowSeconds: Int?)] = []
        if snapshot.primaryWindowSeconds == weeklyWindowSeconds {
            rows.append(("primary", snapshot.primaryUsedPct,
                         snapshot.primaryResetsAt.map { Int($0.timeIntervalSince1970) },
                         snapshot.primaryWindowSeconds))
        }
        let secondarySent = snapshot.secondaryUsedPct != nil || snapshot.secondaryResetsAt != nil
            || snapshot.secondaryWindowSeconds != nil
        if secondarySent, snapshot.secondaryWindowSeconds == nil
            || snapshot.secondaryWindowSeconds == weeklyWindowSeconds {
            rows.append(("secondary", snapshot.secondaryUsedPct,
                         snapshot.secondaryResetsAt.map { Int($0.timeIntervalSince1970) },
                         snapshot.secondaryWindowSeconds))
        }
        return rows
    }

    /// The error's type only: a database error can quote the statement's values.
    static func errorKind(_ error: Error) -> String {
        if let error = error as? DatabaseError { return "sqlite \(error.resultCode.rawValue)" }
        return String(describing: type(of: error))
    }

    private static func logIfManyRuns(_ db: Database, observation: RunObservation) throws {
        let dayStart = observation.at - ((observation.at % 86_400) + 86_400) % 86_400
        let count = try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM reading_runs
            WHERE tool = ? AND account_key = ? AND last_at >= ? AND first_at >= ?
            """, arguments: [observation.tool.rawValue, observation.accountKey, dayStart,
                             dayStart]) ?? 0
        if count == runsPerDayLogThreshold + 1 {
            Logger.warning("An account started more than 300 reading runs today",
                           component: .sqliteStore,
                           metadata: ["tool": observation.tool.rawValue])
        }
    }

    // MARK: - Rows

    private static let columns = """
        tool, account_key, first_at, last_at, blocked, signals, credits_paying, limits, plans,
        credits_first, credits_first_at, credits_last, credits_last_at, credits_cap,
        credits_currency, credits_exponent, credits_managed_by_org, balance_first, balance_last,
        monthly_used_first, monthly_used_last, monthly_cap, monthly_currency, monthly_exponent,
        saved_resets, monthly_units_sent
        """

    private static func arguments(_ run: ReadingRun) throws -> StatementArguments {
        let values: [DatabaseValueConvertible?] = [
            run.tool.rawValue, run.accountKey, run.firstAt, run.lastAt, run.blocked ? 1 : 0,
            try ReadingRunCoding.signals(run.signals),
            run.creditsPaying.map { $0 ? 1 : 0 },
            try ReadingRunCoding.limits(run.limits), try ReadingRunCoding.plans(run.plans),
            run.creditsFirst, run.creditsFirstAt, run.creditsLast, run.creditsLastAt,
            run.creditsCap, run.creditsCurrency, run.creditsExponent,
            run.creditsManagedByOrganization.map { $0 ? 1 : 0 },
            run.balanceFirst, run.balanceLast, run.monthlyUsedFirst, run.monthlyUsedLast,
            run.monthlyCap, run.monthlyCurrency, run.monthlyExponent,
            try ReadingRunCoding.savedResets(first: run.savedResetsFirst, last: run.savedResetsLast),
            try ReadingRunCoding.monthlyUnits(first: run.monthlyUnitsFirst,
                                              last: run.monthlyUnitsLast),
        ]
        return StatementArguments(values)
    }

    private static func insert(_ db: Database, _ run: ReadingRun) throws {
        try db.execute(sql: """
            INSERT INTO reading_runs (\(columns))
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: arguments(run))
    }

    private static func update(_ db: Database, _ run: ReadingRun) throws {
        guard let id = run.id else { return }
        var args = try arguments(run)
        args += [id]
        try db.execute(sql: """
            UPDATE reading_runs SET (\(columns)) =
                (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            WHERE id = ?
            """, arguments: args)
    }

    // MARK: - Reading

    /// One account's runs in id order, from `since` (a run that ended at or after it) when given.
    public func readReadingRuns(tool: Tool, account: AccountKey,
                                since: Date? = nil) throws -> [ReadingRun] {
        try withPool { pool in
            try pool.read { db in
                try Self.readingRuns(db, tool: tool, account: account, since: since)
            }
        }
    }

    /// The runs History works the stops out from, **one account at a time**: for each account
    /// the owner condition names, its runs in id order from the nearest clear run before (by id)
    /// the first run that can overlap the period (the lowest id ending at or after `since`), so a
    /// stop that began before the period is read whole, and the reading before a closing is there
    /// to say whether it was already under way. Ids, not times, find the edge: a clock correction
    /// can write an earlier time after a later one. With no clear run before it, from the
    /// account's first run; with no run overlapping the period, none. Rows that cannot be decoded
    /// are skipped.
    ///
    /// `owner` given: only exactly that account's runs (nil = none: a run always names one).
    public func stopRecordRuns(tool: Tool, since: Date,
                               owner: AccountKey?? = nil) throws -> [[ReadingRun]] {
        try stopRecordRuns(tool: tool, since: since, filter: .exact(owner))
    }

    /// The History window's read of the same runs: whose runs `history` says.
    public func stopRecordRuns(tool: Tool, since: Date,
                               history: HistoryOwner) throws -> [[ReadingRun]] {
        try stopRecordRuns(tool: tool, since: since, filter: history.filter)
    }

    private func stopRecordRuns(tool: Tool, since: Date,
                                filter: OwnerFilter) throws -> [[ReadingRun]] {
        let start = Int(since.timeIntervalSince1970)
        return try withPool { pool in
            try pool.read { db in
                let accounts: [String]
                if let keys = filter.keys {
                    accounts = keys.compactMap { $0 }
                } else {
                    accounts = try String.fetchAll(db, sql: """
                        SELECT DISTINCT account_key FROM reading_runs WHERE tool = ?
                        ORDER BY account_key
                        """, arguments: [tool.rawValue])
                }
                return try accounts.map { account in
                    try Self.stopRecordRuns(db, tool: tool, account: account, start: start)
                }
                .filter { !$0.isEmpty }
            }
        }
    }

    /// One account's runs for the stop record, inside a transaction the caller holds: in id order
    /// from the nearest clear run before the first run ending at or after `start`.
    static func stopRecordRuns(_ db: Database, tool: Tool, account: String,
                               start: Int) throws -> [ReadingRun] {
        guard let first = try Int64.fetchOne(db, sql: """
            SELECT MIN(id) FROM reading_runs
            WHERE tool = ? AND account_key = ? AND last_at >= ?
            """, arguments: [tool.rawValue, account, start]) else { return [] }
        let anchor = try Int64.fetchOne(db, sql: """
            SELECT MAX(id) FROM reading_runs
            WHERE tool = ? AND account_key = ? AND id < ? AND blocked = 0
            """, arguments: [tool.rawValue, account, first]) ?? 0
        return try decodedRuns(Row.fetchCursor(db, sql: """
            SELECT * FROM reading_runs WHERE tool = ? AND account_key = ? AND id >= ?
            ORDER BY id
            """, arguments: [tool.rawValue, account, anchor]))
    }

    /// The runs of `rows` in their order, decoded one row at a time as the cursor steps: a year
    /// of runs is never held twice, as rows and as runs. Rows that cannot be decoded are skipped.
    /// Each row is copied before it is decoded: a cursor's own row converts a value of the wrong
    /// type silently, where a copied one refuses it, and a damaged row must be refused.
    static func decodedRuns(_ rows: RowCursor) throws -> [ReadingRun] {
        var runs: [ReadingRun] = []
        while let row = try rows.next() {
            if let run = ReadingRun(row: row.copy()) { runs.append(run) }
        }
        return runs
    }

    /// When the stop record begins: the time of the first run (by id) that can be decoded, of
    /// each account the owner condition names, the earliest of them, or nil before any run.
    ///
    /// `owner` given: only exactly that account's runs (nil = none: a run always names one).
    public func firstRunAt(tool: Tool, owner: AccountKey?? = nil) throws -> Date? {
        try firstRunAt(tool: tool, filter: .exact(owner))
    }

    /// The History window's read of the same runs: whose runs `history` says.
    public func firstRunAt(tool: Tool, history: HistoryOwner) throws -> Date? {
        try firstRunAt(tool: tool, filter: history.filter)
    }

    private func firstRunAt(tool: Tool, filter: OwnerFilter) throws -> Date? {
        try withPool { pool in
            try pool.read { db in
                let accounts: [String]
                if let keys = filter.keys {
                    accounts = keys.compactMap { $0 }
                } else {
                    accounts = try String.fetchAll(db, sql: """
                        SELECT DISTINCT account_key FROM reading_runs WHERE tool = ?
                        """, arguments: [tool.rawValue])
                }
                // Each account's first run by id, through the (tool, account) index: the first
                // that can be decoded, so a damaged row (a time out of range) never dates it.
                return try accounts.compactMap { try Self.firstRunAt(db, tool: tool, account: $0) }
                .min()
                .map { Date(timeIntervalSince1970: TimeInterval($0)) }
            }
        }
    }

    /// One account's first run by id that can be decoded: its time, unix seconds.
    static func firstRunAt(_ db: Database, tool: Tool, account: String) throws -> Int? {
        let rows = try Row.fetchCursor(db, sql: """
            SELECT * FROM reading_runs WHERE tool = ? AND account_key = ?
            ORDER BY id
            """, arguments: [tool.rawValue, account])
        while let row = try rows.next() {
            if let run = ReadingRun(row: row) { return run.firstAt }
        }
        return nil
    }

    /// Rows that cannot be decoded are skipped.
    static func readingRuns(_ db: Database, tool: Tool, account: AccountKey,
                            since: Date?) throws -> [ReadingRun] {
        if let since {
            return try decodedRuns(Row.fetchCursor(db, sql: """
                SELECT * FROM reading_runs WHERE tool = ? AND account_key = ? AND last_at >= ?
                ORDER BY id
                """, arguments: [tool.rawValue, account.rawValue, Int(since.timeIntervalSince1970)]))
        }
        return try decodedRuns(Row.fetchCursor(db, sql: """
            SELECT * FROM reading_runs WHERE tool = ? AND account_key = ? ORDER BY id
            """, arguments: [tool.rawValue, account.rawValue]))
    }
}

extension ReadingRun {
    /// A stored run, or nil when a column cannot be decoded.
    /// The run in `row`, or nil when any column cannot be decoded as its type: every column is
    /// decoded by a throwing read, so one damaged value rejects the row and never traps.
    init?(row: Row) {
        do {
            func int(_ column: String) throws -> Int? { try row.decode(Int?.self, forColumn: column) }
            func double(_ column: String) throws -> Double? {
                try row.decode(Double?.self, forColumn: column)
            }
            func text(_ column: String) throws -> String? {
                try row.decode(String?.self, forColumn: column)
            }
            func flag(_ column: String) throws -> Bool? { try int(column).map { $0 != 0 } }
            guard let id = try int("id"),
                  let toolRaw = try text("tool"), let tool = Tool(rawValue: toolRaw),
                  let accountKey = try text("account_key"),
                  let firstAt = try int("first_at"), let lastAt = try int("last_at"),
                  let blocked = try flag("blocked"),
                  let signalsText = try text("signals"),
                  let signals = ReadingRunCoding.signals(from: signalsText),
                  let limitsText = try text("limits"),
                  let limits = ReadingRunCoding.limits(from: limitsText),
                  let plansText = try text("plans"),
                  let plans = ReadingRunCoding.plans(from: plansText),
                  let savedResets = ReadingRunCoding.savedResets(from: try text("saved_resets")),
                  let monthlyUnits = ReadingRunCoding.monthlyUnits(
                      from: try text("monthly_units_sent"))
            else { return nil }
            self.init(
                id: Int64(id), tool: tool, accountKey: accountKey, firstAt: firstAt,
                lastAt: lastAt, blocked: blocked, signals: signals,
                creditsPaying: try flag("credits_paying"),
                limits: limits, plans: plans,
                creditsFirst: try text("credits_first"), creditsFirstAt: try int("credits_first_at"),
                creditsLast: try text("credits_last"), creditsLastAt: try int("credits_last_at"),
                creditsCap: try text("credits_cap"), creditsCurrency: try text("credits_currency"),
                creditsExponent: try int("credits_exponent"),
                creditsManagedByOrganization: try flag("credits_managed_by_org"),
                balanceFirst: try double("balance_first"), balanceLast: try double("balance_last"),
                monthlyUsedFirst: try double("monthly_used_first"),
                monthlyUsedLast: try double("monthly_used_last"),
                monthlyCap: try double("monthly_cap"), monthlyCurrency: try text("monthly_currency"),
                monthlyExponent: try int("monthly_exponent"),
                // An end counts only at the run's own first or last reading: one left by an older
                // build, which extended the run without touching the column, is dropped.
                savedResetsFirst: savedResets.first.flatMap { $0.at == firstAt ? $0 : nil },
                savedResetsLast: savedResets.last.flatMap { $0.at == lastAt ? $0 : nil },
                monthlyUnitsFirst: monthlyUnits.first.flatMap { $0.at == firstAt ? $0 : nil },
                monthlyUnitsLast: monthlyUnits.last.flatMap { $0.at == lastAt ? $0 : nil })
        } catch {
            return nil
        }
        // Right type, wrong range: rejected too.
        guard isWithinRange else { return nil }
    }
}

/// The JSON of the five text columns. Keys sorted, so equal runs give equal text.
enum ReadingRunCoding {

    private struct LimitJSON: Codable {
        let slot: String
        let model: String?
        let occurrence: Int?
        let seconds: Int?
        let spent: Bool
        let first: PointJSON
        let last: PointJSON
    }

    /// `[percent, reset]`, either may be null.
    private struct PointJSON: Codable {
        let percent: Double?
        let reset: Int?

        init(_ point: ReadingRun.Point) {
            percent = point.percent
            reset = point.reset
        }

        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            percent = try c.decodeNil() ? nil : try c.decode(Double.self)
            reset = try c.decodeNil() ? nil : try c.decode(Int.self)
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.unkeyedContainer()
            if let percent { try c.encode(percent) } else { try c.encodeNil() }
            if let reset { try c.encode(reset) } else { try c.encodeNil() }
        }

        var point: ReadingRun.Point { .init(percent: percent, reset: reset) }
    }

    private struct PlanJSON: Codable {
        let source: String
        let at: [Int]
        let word: String?
        let pro: Bool?
        let max: Bool?
        let tier: String?
        let seat: String?
        let organizationType: String?
        let omitted: [String]?

        enum CodingKeys: String, CodingKey {
            case source, at, word, pro, max, tier, seat, omitted
            case organizationType = "organization_type"
        }
    }

    private struct SavedResetsJSON: Codable {
        let at: Int
        let count: Int
        let complete: Bool?
        let nextExpiry: Int?

        enum CodingKeys: String, CodingKey {
            case at, count, complete
            case nextExpiry = "next_expiry"
        }
    }

    private struct UnitsJSON: Codable {
        let at: Int
        let currency: String?
        let exponent: Int?
    }

    private struct EndsJSON<End: Codable>: Codable {
        let first: End?
        let last: End?
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    private static func text<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    static func signals(_ signals: [ReadingRun.Signal]) throws -> String {
        try text(signals.map(\.rawValue).sorted())
    }

    static func signals(from text: String) -> [ReadingRun.Signal]? {
        guard let raw = try? JSONDecoder().decode([String].self, from: Data(text.utf8)) else {
            return nil
        }
        let signals = raw.compactMap(ReadingRun.Signal.init(rawValue:))
        return signals.count == raw.count ? signals.sorted { $0.rawValue < $1.rawValue } : nil
    }

    static func limits(_ limits: [ReadingRun.Limit]) throws -> String {
        try text(limits.map {
            LimitJSON(slot: $0.slot, model: $0.model, occurrence: $0.occurrence,
                      seconds: $0.seconds, spent: $0.spent,
                      first: PointJSON($0.first), last: PointJSON($0.last))
        })
    }

    static func limits(from text: String) -> [ReadingRun.Limit]? {
        guard let raw = try? JSONDecoder().decode([LimitJSON].self, from: Data(text.utf8)) else {
            return nil
        }
        return raw.map {
            ReadingRun.Limit(slot: $0.slot, model: $0.model, occurrence: $0.occurrence,
                             seconds: $0.seconds, spent: $0.spent,
                             first: $0.first.point, last: $0.last.point)
        }
    }

    static func plans(_ plans: [ReadingRun.Plan]) throws -> String {
        try text(plans.map {
            PlanJSON(source: $0.source, at: [$0.firstReadAt, $0.lastReadAt],
                     word: $0.fields.word, pro: $0.fields.pro, max: $0.fields.max,
                     tier: $0.fields.tier, seat: $0.fields.seat,
                     organizationType: $0.fields.organizationType,
                     omitted: $0.fields.omitted.isEmpty ? nil : $0.fields.omitted)
        })
    }

    static func plans(from text: String) -> [ReadingRun.Plan]? {
        guard let raw = try? JSONDecoder().decode([PlanJSON].self, from: Data(text.utf8)),
              raw.allSatisfy({ $0.at.count == 2 }) else { return nil }
        return raw.map {
            ReadingRun.Plan(
                source: $0.source, firstReadAt: $0.at[0], lastReadAt: $0.at[1],
                fields: .init(word: $0.word, pro: $0.pro, max: $0.max, tier: $0.tier,
                              seat: $0.seat, organizationType: $0.organizationType,
                              omitted: $0.omitted ?? []))
        }
    }

    /// `{"first":…,"last":…}`, each end left out when nil; NULL when both are.
    static func savedResets(first: ReadingRun.SavedResetsEnd?,
                            last: ReadingRun.SavedResetsEnd?) throws -> String? {
        guard first != nil || last != nil else { return nil }
        func json(_ end: ReadingRun.SavedResetsEnd?) -> SavedResetsJSON? {
            end.map {
                SavedResetsJSON(at: $0.at, count: $0.count, complete: $0.complete ? true : nil,
                                nextExpiry: $0.nextExpiry)
            }
        }
        return try text(EndsJSON(first: json(first), last: json(last)))
    }

    /// Both ends as stored, before the `at` rule; nil when the text cannot be decoded. NULL
    /// gives two empty ends.
    static func savedResets(
        from text: String?
    ) -> (first: ReadingRun.SavedResetsEnd?, last: ReadingRun.SavedResetsEnd?)? {
        guard let text else { return (nil, nil) }
        guard let raw = try? JSONDecoder().decode(EndsJSON<SavedResetsJSON>.self,
                                                  from: Data(text.utf8)) else { return nil }
        func end(_ json: SavedResetsJSON?) -> ReadingRun.SavedResetsEnd? {
            json.map {
                ReadingRun.SavedResetsEnd(at: $0.at, count: $0.count, complete: $0.complete ?? false,
                                          nextExpiry: $0.nextExpiry)
            }
        }
        return (end(raw.first), end(raw.last))
    }

    /// The same shape for the monthly units.
    static func monthlyUnits(first: ReadingRun.MonthlyUnitsEnd?,
                             last: ReadingRun.MonthlyUnitsEnd?) throws -> String? {
        guard first != nil || last != nil else { return nil }
        func json(_ end: ReadingRun.MonthlyUnitsEnd?) -> UnitsJSON? {
            end.map { UnitsJSON(at: $0.at, currency: $0.currency, exponent: $0.exponent) }
        }
        return try text(EndsJSON(first: json(first), last: json(last)))
    }

    static func monthlyUnits(
        from text: String?
    ) -> (first: ReadingRun.MonthlyUnitsEnd?, last: ReadingRun.MonthlyUnitsEnd?)? {
        guard let text else { return (nil, nil) }
        guard let raw = try? JSONDecoder().decode(EndsJSON<UnitsJSON>.self,
                                                  from: Data(text.utf8)) else { return nil }
        func end(_ json: UnitsJSON?) -> ReadingRun.MonthlyUnitsEnd? {
            json.map { ReadingRun.MonthlyUnitsEnd(at: $0.at, currency: $0.currency,
                                                  exponent: $0.exponent) }
        }
        return (end(raw.first), end(raw.last))
    }
}
