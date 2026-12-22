import Foundation
import GRDB

// What the limit facts of a date range rest on (docs/spec/history-v2.md, "One record, many
// dates"): one account's stored evidence, read in one transaction so every fact is of the same
// moment. Readings and dates only; `HistoryLimitFacts` decides what they say.
extension SQLiteStore {

    /// One account's evidence before the clock it was read for. A part whose read failed is nil,
    /// and the facts that rest on it are unknown: never an empty part, which would read as quiet.
    struct HistoryEvidence: Sendable {

        /// One reading of one limit, as stored.
        struct Reading: Sendable, Equatable {
            /// Unix seconds.
            var at: Int
            var percent: Double
            var reset: Int?
            var seconds: Int?
            /// `primary` / `secondary`.
            var slot: String
            /// A model's key and name; nil for the account's own limit.
            var model: String?
            var name: String?
            /// Kept by the tool from before Kvotar watched the account.
            var isEarlier = false
        }

        struct Readings: Sendable {
            /// Oldest first. The account's whole record, whatever the range: a later reading can say
            /// how wide an earlier one's window was, or that it had not started, and the coverage
            /// dates are the first of these that a week counted.
            var account: [Reading] = []
            /// The models' own limits, from `since`, and their earlier readings whole.
            var models: [Reading] = []
            /// What ended a window or changed its width, over the account's whole record: a width
            /// that changed long before the range still says how wide a window in it was.
            var events: [DiscontinuityRow] = []
            /// Each model's newest name before the clock, by key, over the account's whole record
            /// and its earlier readings: a model is called the same whatever the range. Read for
            /// the name alone; no window rests on it.
            var modelNames: [String: String] = [:]
        }

        /// A plan name read at an instant; nil: the provider gave none.
        struct PlanWord: Sendable, Equatable {
            var at: Int
            var word: String?
        }

        struct Changes: Sendable {
            var owned: [DiscontinuityRow] = []
            var toolWide: [DiscontinuityRow] = []
            var known: [KnownAccount] = []
            /// Oldest first.
            var words: [PlanWord] = []
        }

        /// Whose evidence this is, as this read's own transaction resolved it. Never shown: the
        /// History page compares it with the work read's and a later look (one account per page).
        var owner: HistoryOwner?
        /// In id order, from the clear run before the first one that reaches the range.
        var runs: [ReadingRun]?
        var firstRunAt: Int?
        var readings: Readings?
        /// Codex: the weekly windows Kvotar recorded and OpenAI reported.
        var windowSources: [LimitWeeks.WindowSource]?
        var changes: Changes?
    }

    /// Tests only: called before each part is read; a throw fails that part alone.
    enum HistoryEvidencePart: Sendable { case firstRun, runs, readings, windowSources, changes }
    nonisolated(unsafe) static var historyEvidenceFaultForTesting: ((HistoryEvidencePart) throws -> Void)?

    /// The evidence of the account History shows for `tool`, before `clock`.
    ///
    /// - Parameters:
    ///   - since: from when the runs and the models' readings are read.
    ///   - changesSince: from when changes and plan names are read: one interval whatever the
    ///     range, so the plans of a window do not depend on it.
    func readHistoryEvidence(tool: Tool, since: Int, changesSince: Int,
                             clock: Int) throws -> HistoryEvidence {
        try withPool { pool in
            try pool.read { db in
                let owner = try Self.historyOwner(db, tool: tool)
                func part<T>(_ part: HistoryEvidencePart, _ read: () throws -> T) -> T? {
                    do {
                        try Self.historyEvidenceFaultForTesting?(part)
                        return try read()
                    } catch {
                        Logger.warning("Limit facts: a part was not read", component: .sqliteStore,
                                       metadata: ["tool": tool.rawValue, "part": "\(part)",
                                                  "error": Self.errorKind(error)])
                        return nil
                    }
                }
                // The import cutoff, worked out once for the readings and the plan words: each
                // part that needs it fails on its own if it cannot be read.
                var cutoffs: Result<PastLimitCutoffs, Error>?
                func cutoff() throws -> PastLimitCutoffs {
                    if let cutoffs { return try cutoffs.get() }
                    let result = Result { try Self.pastLimitCutoffs(db, tool: tool) }
                    cutoffs = result
                    return try result.get()
                }
                var evidence = HistoryEvidence()
                evidence.owner = owner
                // Where the stop record starts. A failure keeps the owner and leaves the stops
                // unread: without a start, no stop can be dated. A start that was read stays when
                // only the later runs fail.
                let firstRun: Int?? = part(.firstRun) {
                    try owner.live.flatMap { try Self.firstRunAt(db, tool: tool, account: $0.rawValue) }
                }
                evidence.firstRunAt = firstRun.flatMap { $0 }.flatMap { $0 < clock ? $0 : nil }
                evidence.runs = firstRun == nil ? nil : part(.runs) {
                    try owner.live.map {
                        try Self.stopRecordRuns(db, tool: tool, account: $0.rawValue, start: since)
                    } ?? []
                }
                evidence.windowSources = part(.windowSources) {
                    guard tool == .codex, let live = owner.live else { return [] }
                    return try Self.codexWindowSources(db, account: live, before: clock)
                }
                evidence.readings = part(.readings) {
                    try Self.historyReadings(db, tool: tool, owner: owner, since: since, clock: clock,
                                             cutoffs: cutoff)
                }
                evidence.changes = part(.changes) {
                    try Self.historyChanges(db, tool: tool, owner: owner, since: changesSince,
                                            clock: clock, cutoffs: cutoff)
                }
                return evidence
            }
        }
    }

    // MARK: - Readings

    private static func historyReadings(_ db: Database, tool: Tool, owner: HistoryOwner, since: Int,
                                        clock: Int, cutoffs: () throws -> PastLimitCutoffs)
        throws -> HistoryEvidence.Readings {
        typealias Reading = HistoryEvidence.Reading
        let filter = owner.filter
        var out = HistoryEvidence.Readings()
        let models = try Row.fetchCursor(db, sql: """
            SELECT polled_at, limit_key, limit_name, window_slot, used_pct, resets_at, window_seconds
            FROM model_limit_series
            WHERE tool = ? AND polled_at >= ? AND polled_at < ? AND used_pct IS NOT NULL \(filter.sql)
            ORDER BY polled_at
            """, arguments: StatementArguments([tool.rawValue, since, clock] + filter.arguments))
        while let row = try models.next() {
            out.models.append(Reading(at: row[0], percent: row[4], reset: row[5], seconds: row[6],
                                      slot: row[3], model: row[1], name: row[2]))
        }

        var earlier: [Reading] = []
        // The readings a tool kept from before the account's first own record, all of them: the
        // plan check's 91 days and its choice of widths are its own.
        if let live = owner.live {
            let cutoff = min(try cutoffs().cutoff(for: live) ?? clock, clock)
            let rows = try Row.fetchCursor(db, sql: """
                SELECT read_at, limit_key, limit_name, slot, used_pct, resets_at, window_seconds
                FROM past_limit_readings
                WHERE tool = ? AND account_key = ? AND read_at < ?
                """, arguments: [tool.rawValue, live.rawValue, cutoff])
            while let row = try rows.next() {
                let key: String = row[1]
                let isAccount = key == PastLimitReading.accountLimit
                let reading = Reading(at: row[0], percent: row[4], reset: row[5], seconds: row[6],
                                      slot: row[3], model: isAccount ? nil : key, name: row[2],
                                      isEarlier: true)
                if isAccount { earlier.append(reading) } else { out.models.append(reading) }
            }
        }
        // Stable where two readings share a second.
        func ordered(_ list: [Reading]) -> [Reading] {
            list.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }
                .map(\.element)
        }
        out.account = ordered(try ownReadings(db, tool: tool, owner: owner, before: clock) + earlier)
        out.models = ordered(out.models)
        out.modelNames = try modelNames(db, tool: tool, owner: owner, clock: clock,
                                        earlier: out.models.filter(\.isEarlier))
        out.events = try discontinuityEvents(db, tool: tool, start: 0, end: clock,
                                             types: QuotaWindowOutcomes.evidenceEventTypes, filter: filter)

        return out
    }

    /// Each model's newest name before `clock`: of the rows the models' read takes (a weekly
    /// reading its window can hold, of the same owner), over the whole record rather than from
    /// `since`, and of the earlier readings. A row sent without a name erases none.
    private static func modelNames(_ db: Database, tool: Tool, owner: HistoryOwner, clock: Int,
                                   earlier: [HistoryEvidence.Reading]) throws -> [String: String] {
        let filter = owner.filter
        let week = QuotaWindowOutcomes.weeklyContractSeconds
        let jitter = Int(QuotaWindowOutcomes.anchorJitterTolerance)
        var newest: [String: (at: Int, name: String)] = [:]
        // One row per key: SQLite takes the other columns from the row that holds the MAX.
        for row in try Row.fetchAll(db, sql: """
            SELECT limit_key, limit_name, MAX(polled_at) FROM model_limit_series
            WHERE tool = ? AND polled_at < ? AND used_pct IS NOT NULL AND limit_name IS NOT NULL
              AND (window_seconds = ? OR (window_seconds IS NULL AND window_slot = 'secondary'))
              AND (resets_at IS NULL OR resets_at - polled_at <= ?) \(filter.sql)
            GROUP BY limit_key
            """, arguments: StatementArguments([tool.rawValue, clock, week, week + jitter] + filter.arguments)) {
            newest[row[0]] = (row[2], row[1])
        }
        for r in earlier where r.isWeekly && r.at < clock {
            guard let key = r.model, let name = r.name,
                  r.reset.map({ $0 - r.at <= week + jitter }) ?? true,
                  r.at > newest[key]?.at ?? Int.min else { continue }
            newest[key] = (r.at, name)
        }
        return newest.mapValues(\.name)
    }

    /// Every own reading of the account's limits before `clock`.
    private static func ownReadings(_ db: Database, tool: Tool, owner: HistoryOwner,
                                    before clock: Int) throws -> [HistoryEvidence.Reading] {
        typealias Reading = HistoryEvidence.Reading
        let filter = owner.filter
        var out: [Reading] = []
        // Read by position: a year holds a great many rows.
        var held = Set<Int>()
        let own = try Row.fetchCursor(db, sql: """
            SELECT polled_at, primary_used_pct, primary_resets_at, primary_window_seconds,
                   secondary_used_pct, secondary_resets_at, secondary_window_seconds
            FROM quota_series
            WHERE tool = ? AND polled_at < ? \(filter.sql)
            ORDER BY polled_at
            """, arguments: StatementArguments([tool.rawValue, clock] + filter.arguments))
        while let row = try own.next() {
            let at: Int = row[0]
            held.insert(at)
            if let percent: Double = row[1] {
                out.append(Reading(at: at, percent: percent, reset: row[2], seconds: row[3],
                                   slot: "primary"))
            }
            if let percent: Double = row[4] {
                out.append(Reading(at: at, percent: percent, reset: row[5], seconds: row[6],
                                   slot: "secondary"))
            }
        }
        // The weekly readings of polls that left no `quota_series` row, both slots; at a second
        // both tables hold, the `quota_series` row is kept. This table always names an account.
        if let live = owner.live {
            let weekly = try Row.fetchCursor(db, sql: """
                SELECT polled_at, slot, used_pct, resets_at, window_seconds
                FROM weekly_series
                WHERE tool = ? AND account_key = ? AND polled_at < ? AND used_pct IS NOT NULL
                ORDER BY polled_at
                """, arguments: [tool.rawValue, live.rawValue, clock])
            while let row = try weekly.next() {
                let at: Int = row[0]
                guard !held.contains(at) else { continue }
                out.append(Reading(at: at, percent: row[2], reset: row[3], seconds: row[4],
                                   slot: row[1]))
            }
        }
        return out
    }

    // MARK: - Changes and plan names

    private static func historyChanges(_ db: Database, tool: Tool, owner: HistoryOwner, since: Int,
                                       clock: Int, cutoffs: () throws -> PastLimitCutoffs)
        throws -> HistoryEvidence.Changes {
        typealias Kind = HistoryReport.AccountChange.Kind
        let filter = owner.filter
        let shared = [Kind.accountSwitched.rawValue, Kind.accountRebound.rawValue]
        var out = HistoryEvidence.Changes()
        out.owned = try discontinuityEvents(
            db, tool: tool, start: since, end: clock,
            types: Kind.allCases.map(\.rawValue).filter { !shared.contains($0) }, filter: filter)
        out.toolWide = try discontinuityEvents(db, tool: tool, start: since, end: clock, types: shared,
                                               filter: .all)
        out.known = try knownAccounts(db, tool: tool)

        // The plan name of each hour's last poll, of the polls not yet folded into an hour, and
        // of the earlier readings.
        var words: [HistoryEvidence.PlanWord] = []
        for (table, time) in [("history_rollups", "last_polled_at"), ("poll_snapshots", "polled_at")] {
            for row in try Row.fetchAll(db, sql: """
                SELECT \(time), plan_type FROM \(table)
                WHERE tool = ? AND \(time) >= ? AND \(time) < ? AND plan_type IS NOT NULL \(filter.sql)
                """, arguments: StatementArguments([tool.rawValue, since, clock] + filter.arguments)) {
                words.append(.init(at: row[0], word: row[1]))
            }
        }
        if let live = owner.live {
            let cutoff = min(try cutoffs().cutoff(for: live) ?? clock, clock)
            for row in try Row.fetchAll(db, sql: """
                SELECT DISTINCT read_at, plan_type FROM past_limit_readings
                WHERE tool = ? AND account_key = ? AND read_at < ? AND plan_type IS NOT NULL
                """, arguments: [tool.rawValue, live.rawValue, cutoff]) {
                words.append(.init(at: row[0], word: row[1]))
            }
        }
        // A change is dated by the first reading after it: the old name held at the reading
        // before, and what lies between the two is not known.
        for change in out.owned where change.eventType == Kind.planChanged.rawValue {
            let at = Int(change.at.timeIntervalSince1970)
            words.removeAll { $0.at == at }
            words.append(.init(at: at, word: change.newValue))
            if let before = try lastReading(db, tool: tool, owner: owner, before: at) {
                words.removeAll { $0.at == before }
                words.append(.init(at: before, word: change.oldValue))
            }
        }
        out.words = words.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }
            .map(\.element)
        return out
    }

    /// The account's last reading before `time`. A run that was read across it had one at most
    /// ten minutes before, whose own time it no longer holds: the second before stands for it.
    private static func lastReading(_ db: Database, tool: Tool, owner: HistoryOwner,
                                    before time: Int) throws -> Int? {
        let filter = owner.filter
        var found = [try Int.fetchOne(db, sql: """
            SELECT MAX(polled_at) FROM quota_series WHERE tool = ? AND polled_at < ? \(filter.sql)
            """, arguments: StatementArguments([tool.rawValue, time] + filter.arguments))]
        if let live = owner.live {
            found.append(try Int.fetchOne(db, sql: """
                SELECT MAX(MIN(last_at, ?)) FROM reading_runs
                WHERE tool = ? AND account_key = ? AND first_at < ?
                """, arguments: [time - 1, tool.rawValue, live.rawValue, time]))
        }
        return found.compactMap { $0 }.max()
    }
}

extension SQLiteStore.HistoryEvidence.Reading {
    /// The width to reason with: a secondary that came with none is seven days (Claude states
    /// none); a primary with none stays unknown.
    var width: Int? { StopReader.effectiveWidth(slot: slot, seconds: seconds) }
    var isWeekly: Bool { width == QuotaWindowOutcomes.weeklyContractSeconds }
}
