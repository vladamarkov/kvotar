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

    /// Tests only: called before each part is read. A throw fails the whole read; a write made
    /// there by another connection must not be seen.
    enum HistoryWorkPart: Sendable, CaseIterable { case owner, recordsStart, cells, days, previous }
    nonisolated(unsafe) static var historyWorkHookForTesting: ((HistoryWorkPart) throws -> Void)?

    /// The work of the account History shows for `tool` over `period`, cut into `days`, with the
    /// sum of `previous`. Every bound is a whole second, start included, end excluded; the end of
    /// `period` is the report clock.
    func readHistoryWork(tool: Tool, period: (since: Date, until: Date),
                         days: [(since: Date, until: Date)],
                         previous: (since: Date, until: Date)) throws -> HistoryWorkRead {
        try withPool { pool in
            try pool.read { db in
                func part<T>(_ part: HistoryWorkPart, _ read: () throws -> T) throws -> T {
                    try Self.historyWorkHookForTesting?(part)
                    return try read()
                }
                let clock = Int(period.until.timeIntervalSince1970)
                let owner = try part(.owner) { try Self.historyOwner(db, tool: tool).localOwner }
                let (oldest, watched) = try part(.recordsStart) {
                    (try Self.oldestRequest(db, tool: tool, owner: owner, before: clock),
                     try Self.firstWatched(db, tool: tool, before: clock))
                }
                let cells = try part(.cells) {
                    try Self.dailyLocalRead(db, tool: tool, since: period.since, until: period.until,
                                            owner: owner)
                }
                let sums = try part(.days) {
                    try days.map { try Self.tokenSum(db, tool: tool, since: $0.since, until: $0.until, owner: owner) }
                }
                let before = try part(.previous) {
                    try Self.tokenSum(db, tool: tool, since: previous.since, until: previous.until, owner: owner)
                }
                return HistoryWorkRead(owner: owner, oldestRequest: oldest, firstWatched: watched,
                                       cells: cells, days: sums, previous: before)
            }
        }
    }

    private static func oldestRequest(_ db: Database, tool: Tool, owner: LocalOwner?,
                                      before clock: Int) throws -> Int? {
        let filter = LocalOwnerFilter(owner)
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
        let row = try Row.fetchOne(statement, arguments: StatementArguments([
            tool.rawValue, Int(since.timeIntervalSince1970), Int(until.timeIntervalSince1970),
        ] + filter.arguments))
        return ModelTokenTotals(
            model: nil, inputTokens: row?[0] ?? 0, outputTokens: row?[1] ?? 0,
            cacheCreationTokens: row?[2] ?? 0, cacheCreation1hTokens: row?[3] ?? 0,
            cacheReadTokens: row?[4] ?? 0)
    }
}
