import Foundation
import GRDB

// What the work facts of a date range rest on (docs/spec/history-v2.md, "The Work table"): one
// tool's stored requests, read in one transaction so every figure is of the same moment. A
// backfill that adds old requests between two reads would otherwise make one day larger than the
// whole period. Sums and dates only; `HistoryWorkFacts` decides what they say.
extension SQLiteStore {

    struct HistoryWorkRead: Sendable {
        /// Whose sessions were read; nil: every session of the tool, no account being known.
        var owner: LocalOwner?
        /// The owner as this read's own transaction resolved it. Never shown: the History page
        /// compares it with the limit read's and a later look (one account per page).
        var history: HistoryOwner? = nil
        /// The oldest request of those sessions before the clock; unix seconds.
        var oldestRequest: Int?
        /// When Kvotar is first known to have watched the tool, on any account; unix seconds.
        var firstWatched: Int?
        /// The period's cells, as the popover's report reads them.
        var cells: DailyLocalRead
        /// One sum for each of the days asked for, in their order.
        var days: [ModelTokenTotals]
        var previous: ModelTokenTotals
    }

    /// A work read that failed after its owner was looked up: the owner it resolved, so the
    /// History page can still tell whose read it was (one account per page), and the cause.
    struct HistoryWorkFailure: Error {
        let owner: HistoryOwner
        let underlying: Error
    }

    /// Tests only: called before each part is read. A throw fails the whole read; a write made
    /// there by another connection must not be seen.
    enum HistoryWorkPart: Sendable, CaseIterable { case owner, recordsStart, cells, days, previous }
    nonisolated(unsafe) static var historyWorkHookForTesting: ((HistoryWorkPart) throws -> Void)?

    /// One query over the stored requests, as it is executed: which kind, and the range of
    /// request times it reads (unix seconds, start included, end excluded).
    struct LocalEventQuery: Sendable, Equatable {
        enum Kind: String, Sendable { case oldest, grouped, sum, daily }
        let kind: Kind
        let since: Int
        let until: Int
    }

    /// Tests only: called at the execution of every query over the stored requests that the work
    /// reads and the popover's report run, in order.
    nonisolated(unsafe) static var localEventQueryHookForTesting: ((LocalEventQuery) -> Void)?

    /// The work of the account History shows for `tool` over `period`, cut into `days`, with the
    /// sum of `previous`. Every bound is a whole second, start included, end excluded; the end of
    /// `period` is the report clock.
    ///
    /// The period's requests are read once (`historyCells`): the cells, the session count and the
    /// days' sums all come from that one grouped result. The popover's `dailyLocalRead` reads the
    /// same requests four times; History needs no surface split and reads a year of them.
    func readHistoryWork(tool: Tool, period: (since: Date, until: Date),
                         days: [(since: Date, until: Date)],
                         previous: (since: Date, until: Date)) throws -> HistoryWorkRead {
        try withPool { pool in
            try pool.read { db -> HistoryWorkRead in
                func part<T>(_ part: HistoryWorkPart, _ read: () throws -> T) throws -> T {
                    try Self.historyWorkHookForTesting?(part)
                    return try read()
                }
                let clock = Int(period.until.timeIntervalSince1970)
                let history: HistoryOwner = try part(.owner) { try Self.historyOwner(db, tool: tool) }
                let owner = history.localOwner
                do {
                let (oldest, watched): (Int?, Int?) = try part(.recordsStart) {
                    let oldest = try Self.oldestRequest(db, tool: tool, owner: owner, before: clock)
                    return (oldest, try Self.firstWatched(db, tool: tool, before: clock))
                }
                let read: (cells: DailyLocalRead, days: [ModelTokenTotals]) = try part(.cells) {
                    return try Self.historyCells(db, tool: tool, period: period, days: days, owner: owner)
                }
                let sums: [ModelTokenTotals] = try part(.days) { read.days }
                let before: ModelTokenTotals = try part(.previous) {
                    return try Self.tokenSum(db, tool: tool, since: previous.since, until: previous.until,
                                             owner: owner)
                }
                return HistoryWorkRead(owner: owner, history: history, oldestRequest: oldest,
                                       firstWatched: watched, cells: read.cells, days: sums, previous: before)
                } catch {
                    throw HistoryWorkFailure(owner: history, underlying: error)
                }
            }
        }
    }

    /// The step B read, one query per day and the popover's four passes over the period: kept
    /// only as the reference the one-pass read is tested against.
    func readHistoryWorkByDays(tool: Tool, period: (since: Date, until: Date),
                               days: [(since: Date, until: Date)],
                               previous: (since: Date, until: Date)) throws -> HistoryWorkRead {
        try withPool { pool in
            try pool.read { db in
                let clock = Int(period.until.timeIntervalSince1970)
                let owner = try Self.historyOwner(db, tool: tool).localOwner
                return HistoryWorkRead(
                    owner: owner,
                    oldestRequest: try Self.oldestRequest(db, tool: tool, owner: owner, before: clock),
                    firstWatched: try Self.firstWatched(db, tool: tool, before: clock),
                    cells: try Self.dailyLocalRead(db, tool: tool, since: period.since, until: period.until,
                                                   owner: owner),
                    days: try days.map {
                        try Self.tokenSum(db, tool: tool, since: $0.since, until: $0.until, owner: owner)
                    },
                    previous: try Self.tokenSum(db, tool: tool, since: previous.since, until: previous.until,
                                                owner: owner))
            }
        }
    }

    /// The period's requests in one pass, grouped by local day, session and effective model: the
    /// cells of `dailyLocalRead` (without its surface split), its session count, and one sum per
    /// day as `tokenSum` gives it. Same population: a request counts in the cells and the days
    /// only with its session row and, an owner given, that session's account; the session count,
    /// as `dailyLocalRead`'s, takes every token-bearing request of an owned session, and with no
    /// owner every token-bearing request, with a session row or without.
    static func historyCells(_ db: Database, tool: Tool, period: (since: Date, until: Date),
                             days: [(since: Date, until: Date)], owner: LocalOwner?)
        throws -> (cells: DailyLocalRead, days: [ModelTokenTotals]) {
        let start = Int(period.since.timeIntervalSince1970)
        let end = Int(period.until.timeIntervalSince1970)
        let bounds = days.map { (since: Int($0.since.timeIntervalSince1970), until: Int($0.until.timeIntervalSince1970)) }
        var sums = days.map { _ in ModelTokenTotals(model: nil, inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0,
                                                    cacheCreation1hTokens: 0, cacheReadTokens: 0) }
        guard end > start else { return (DailyLocalRead(rows: [], sessionCount: 0), sums) }

        // The local day of a request, as an index into `days`; -1 outside them. Local days cannot
        // be computed in SQL: they follow the calendar's zone and its clock changes.
        let dayOf = DatabaseFunction("kvotar_history_day", argumentCount: 1, pure: true) { values in
            guard let at = Int.fromDatabaseValue(values[0]) else { return -1 }
            var low = 0, high = bounds.count - 1, found = -1
            while low <= high {
                let mid = (low + high) / 2
                if bounds[mid].since <= at { found = mid; low = mid + 1 } else { high = mid - 1 }
            }
            return found >= 0 && at < bounds[found].until ? found : -1
        }
        db.add(function: dayOf)
        defer { db.remove(function: dayOf) }

        let filter = LocalOwnerFilter(owner)
        let ownerCondition = owner == nil ? "" : "AND local_sessions.session_id IS NOT NULL \(filter.sessions())"
        localEventQueryHookForTesting?(.init(kind: .grouped, since: start, until: end))
        let rows = try Row.fetchCursor(db, sql: """
            SELECT kvotar_history_day(local_usage_events.recorded_at) AS day,
                   local_usage_events.session_id AS session,
                   local_sessions.session_id IS NOT NULL AS joined,
                   \(Self.effectiveProject) AS project,
                   COALESCE(local_usage_events.model, local_sessions.model) AS model,
                   MAX(local_usage_events.recorded_at) AS latest,
                   SUM(local_usage_events.input_tokens) AS input_tokens,
                   SUM(local_usage_events.output_tokens) AS output_tokens,
                   SUM(local_usage_events.cache_creation_tokens) AS cache_creation_tokens,
                   SUM(COALESCE(local_usage_events.cache_creation_1h_tokens, 0))
                       AS cache_creation_1h_tokens,
                   SUM(local_usage_events.cache_read_tokens) AS cache_read_tokens,
                   MAX((local_usage_events.input_tokens + local_usage_events.output_tokens
                        + local_usage_events.cache_creation_tokens
                        + local_usage_events.cache_read_tokens) > 0) AS bearing
            FROM local_usage_events
            LEFT JOIN local_sessions
                ON local_usage_events.session_id = local_sessions.session_id
               AND local_usage_events.tool = local_sessions.tool
            WHERE local_usage_events.tool = ? AND local_usage_events.recorded_at >= ?
              AND local_usage_events.recorded_at < ? \(ownerCondition)
            GROUP BY day, local_usage_events.session_id,
                     COALESCE(local_usage_events.model, local_sessions.model)
            """, arguments: StatementArguments([tool.rawValue, start, end] + filter.arguments))

        struct Cell { var totals: ModelTokenTotals; var latest: Int }
        struct Key: Hashable { let project: String?; let model: String? }
        var cells: [Key: Cell] = [:]
        var order: [Key] = []
        var sessions = Set<String>()
        func add(_ a: ModelTokenTotals, _ b: ModelTokenTotals) -> ModelTokenTotals {
            ModelTokenTotals(model: a.model, inputTokens: a.inputTokens + b.inputTokens,
                             outputTokens: a.outputTokens + b.outputTokens,
                             cacheCreationTokens: a.cacheCreationTokens + b.cacheCreationTokens,
                             cacheCreation1hTokens: a.cacheCreation1hTokens + b.cacheCreation1hTokens,
                             cacheReadTokens: a.cacheReadTokens + b.cacheReadTokens)
        }
        while let row = try rows.next() {
            let session: String = row["session"]
            if (row["bearing"] as Int? ?? 0) != 0 { sessions.insert(session) }
            guard (row["joined"] as Int? ?? 0) != 0 else { continue }
            let model: String? = row["model"]
            let totals = ModelTokenTotals(
                model: model, inputTokens: row["input_tokens"], outputTokens: row["output_tokens"],
                cacheCreationTokens: row["cache_creation_tokens"],
                cacheCreation1hTokens: row["cache_creation_1h_tokens"],
                cacheReadTokens: row["cache_read_tokens"])
            let latest: Int = row["latest"]
            let key = Key(project: row["project"], model: model)
            if let prior = cells[key] {
                cells[key] = Cell(totals: add(prior.totals, totals), latest: max(prior.latest, latest))
            } else {
                cells[key] = Cell(totals: totals, latest: latest)
                order.append(key)
            }
            let day: Int = row["day"]
            if day >= 0 { sums[day] = add(sums[day], totals) }
        }
        let cellRows = order.map { key -> DailyProjectModelRow in
            let cell = cells[key]!
            return DailyProjectModelRow(project: key.project, totals: cell.totals,
                                        latestEventAt: Date(timeIntervalSince1970: TimeInterval(cell.latest)))
        }
        return (DailyLocalRead(rows: cellRows, sessionCount: sessions.count), sums.map {
            ModelTokenTotals(model: nil, inputTokens: $0.inputTokens, outputTokens: $0.outputTokens,
                             cacheCreationTokens: $0.cacheCreationTokens,
                             cacheCreation1hTokens: $0.cacheCreation1hTokens, cacheReadTokens: $0.cacheReadTokens)
        })
    }

    private static func oldestRequest(_ db: Database, tool: Tool, owner: LocalOwner?,
                                      before clock: Int) throws -> Int? {
        let filter = LocalOwnerFilter(owner)
        localEventQueryHookForTesting?(.init(kind: .oldest, since: Int.min, until: clock))
        return try Int.fetchOne(db, sql: filter.eventTimeExtremeSQL("MIN") ?? """
            SELECT MIN(recorded_at) FROM local_usage_events WHERE tool = ?
            """, arguments: StatementArguments([tool.rawValue] + filter.arguments))
            .flatMap { $0 < clock ? $0 : nil }
    }

    /// The first moment before `clock` at which Kvotar is known to have watched the tool, on any
    /// account or none: the earliest of every record that keeps a poll's own time. An hour's
    /// summary counts by its last poll, never by the hour's start: the start can lie before the
    /// first poll, and in a time zone off the whole hour on the day before it.
    ///
    /// Not `pastLimitCutoffs`: that one goes back to the hour's start where the first polls
    /// named no account, on purpose, so that no import overlaps a watched minute. Here an earlier
    /// date would claim records nobody has.
    static func firstWatched(_ db: Database, tool: Tool, before clock: Int) throws -> Int? {
        let records = [("known_accounts", "first_seen_at"), ("quota_series", "polled_at"),
                       ("weekly_series", "polled_at"), ("model_limit_series", "polled_at"),
                       ("poll_snapshots", "polled_at"),
                       ("reading_runs", "first_at"), ("history_rollups", "last_polled_at")]
        return try records.compactMap { table, time in
            try Int.fetchOne(db, sql: "SELECT MIN(\(time)) FROM \(table) WHERE tool = ? AND \(time) < ?",
                             arguments: [tool.rawValue, clock])
        }.min()
    }

    /// Every token column of `[since, until)` summed, over the requests `dailyLocalRead` reads.
    /// `model` is nil and never read.
    private static func tokenSum(_ db: Database, tool: Tool, since: Date, until: Date,
                                 owner: LocalOwner?) throws -> ModelTokenTotals {
        let filter = LocalOwnerFilter(owner)
        let statement = try db.cachedStatement(sql: """
            SELECT IFNULL(SUM(local_usage_events.input_tokens), 0),
                   IFNULL(SUM(local_usage_events.output_tokens), 0),
                   IFNULL(SUM(local_usage_events.cache_creation_tokens), 0),
                   IFNULL(SUM(local_usage_events.cache_creation_1h_tokens), 0),
                   IFNULL(SUM(local_usage_events.cache_read_tokens), 0)
            FROM local_usage_events
            JOIN local_sessions
                ON local_usage_events.session_id = local_sessions.session_id
               AND local_usage_events.tool = local_sessions.tool
            WHERE local_usage_events.tool = ? AND local_usage_events.recorded_at >= ?
              AND local_usage_events.recorded_at < ? \(filter.sessions())
            """)
        localEventQueryHookForTesting?(.init(kind: .sum, since: Int(since.timeIntervalSince1970),
                                             until: Int(until.timeIntervalSince1970)))
        let row = try Row.fetchOne(statement, arguments: StatementArguments([
            tool.rawValue, Int(since.timeIntervalSince1970), Int(until.timeIntervalSince1970),
        ] + filter.arguments))
        return ModelTokenTotals(
            model: nil, inputTokens: row?[0] ?? 0, outputTokens: row?[1] ?? 0,
            cacheCreationTokens: row?[2] ?? 0, cacheCreation1hTokens: row?[3] ?? 0,
            cacheReadTokens: row?[4] ?? 0)
    }
}
