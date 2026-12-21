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
            /// Oldest first.
            var account: [Reading] = []
            var models: [Reading] = []
            /// What ended a window or changed its width, over the account's whole record: a width
            /// that changed long before the range still says how wide a window in it was.
            var events: [DiscontinuityRow] = []
            /// Codex, where a reading of the main window was saved without its width: every dated
            /// main reading of the account's whole record. A reading saved long after a week can be
            /// the only one that says how wide it was, so what a width rests on has no time limit
            /// and is the same for every range and for the dates below.
            var widths: [Reading] = []
            /// The first reading of each kind that a window of the account's weekly limit took
            /// (`HistoryLimitFacts.firstWeekly`), whatever `since` was; unix seconds.
            var ownWeeklyFrom: Int?
            var earlierWeeklyFrom: Int?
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

        /// In id order, from the clear run before the first one that reaches the range.
        var runs: [ReadingRun]?
        var firstRunAt: Int?
        var readings: Readings?
        /// Codex: the weekly windows Kvotar recorded and OpenAI reported.
        var windowSources: [LimitWeeks.WindowSource]?
        var changes: Changes?
    }

    /// Tests only: called before each part is read; a throw fails that part alone.
    enum HistoryEvidencePart: Sendable { case runs, readings, windowSources, changes }
    nonisolated(unsafe) static var historyEvidenceFaultForTesting: ((HistoryEvidencePart) throws -> Void)?

    /// The evidence of the account History shows for `tool`, before `clock`.
    ///
    /// - Parameters:
    ///   - since: from when readings and runs are read.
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
                var evidence = HistoryEvidence()
                evidence.firstRunAt = try owner.live.flatMap {
                    try Self.firstRunAt(db, tool: tool, account: $0.rawValue)
                }.flatMap { $0 < clock ? $0 : nil }
                evidence.runs = part(.runs) {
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
                                             sources: evidence.windowSources)
                }
                evidence.changes = part(.changes) {
                    try Self.historyChanges(db, tool: tool, owner: owner, since: changesSince,
                                            clock: clock)
                }
                return evidence
            }
        }
    }

    // MARK: - Readings

    private static func historyReadings(_ db: Database, tool: Tool, owner: HistoryOwner, since: Int, clock: Int,
                                        sources: [LimitWeeks.WindowSource]?) throws -> HistoryEvidence.Readings {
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
            let cutoff = min(try pastLimitCutoffs(db, tool: tool).cutoff(for: live) ?? clock, clock)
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
        out.account = ordered(try ownReadings(db, tool: tool, owner: owner, from: since, to: clock) + earlier)
        out.models = ordered(out.models)
        out.events = try discontinuityEvents(db, tool: tool, start: 0, end: clock,
                                             types: QuotaWindowOutcomes.evidenceEventTypes, filter: filter)

        if tool == .codex {
            func isWidthless(_ r: Reading) -> Bool { r.slot == "primary" && r.seconds == nil && r.reset != nil }
            let needed = earlier.contains(where: isWidthless)
            if try needed || hasWidthlessReading(db, tool: tool, owner: owner, clock: clock) {
                out.widths = ordered(try ownReadings(db, tool: tool, owner: owner, from: 0, to: clock) + earlier)
                    .filter { $0.slot == "primary" && $0.reset != nil }
            }
        }

        // Coverage: the same windows, worked out from the start of the record, whatever `since` was,
        // until one of them takes a reading. Each step holds every week that begins in its first
        // half whole, and the readings before it that can show a reset to be a longer window's.
        let step = weeklyWindowSeconds + 86_400
        var start = HistoryEvidence.Readings(events: out.events, widths: out.widths)
        // The earlier readings, with every own reading that can be of the same week. A reading is
        // of a week only before its reset, eight days after the last earlier one at the latest.
        // How wide a window was is not decided here: that rests on `widths`.
        if let last = earlier.map(\.at).max() {
            start.account = ordered(try ownReadings(db, tool: tool, owner: owner, from: 0,
                                                    to: min(last + 2 * step, clock)) + earlier)
            out.earlierWeeklyFrom = HistoryLimitFacts.firstWeekly(tool: tool, readings: start, sources: sources,
                                                                  clock: clock).earlier
        }
        var from = try firstWeeklyCandidate(db, tool: tool, owner: owner, from: 0, clock: clock)
        while let at = from, out.ownWeeklyFrom == nil, tool != .codex || sources != nil {
            start.account = ordered(try ownReadings(db, tool: tool, owner: owner,
                                                    from: at - HistoryLimitFacts.readAheadSeconds,
                                                    to: min(at + 2 * step, clock)) + earlier)
            out.ownWeeklyFrom = HistoryLimitFacts.firstWeekly(tool: tool, readings: start, sources: sources,
                                                              clock: clock).own
            from = try firstWeeklyCandidate(db, tool: tool, owner: owner, from: at + step, clock: clock)
        }
        return out
    }

    /// Whether an own dated reading of the main window was saved without its width.
    private static func hasWidthlessReading(_ db: Database, tool: Tool, owner: HistoryOwner,
                                            clock: Int) throws -> Bool {
        let filter = owner.filter
        // `weekly_series` holds a main reading only with its width.
        return try Bool.fetchOne(db, sql: """
            SELECT EXISTS(SELECT 1 FROM quota_series
                          WHERE tool = ? AND polled_at < ? AND primary_window_seconds IS NULL
                            AND primary_resets_at IS NOT NULL \(filter.sql))
            """, arguments: StatementArguments([tool.rawValue, clock] + filter.arguments)) == true
    }

    /// Kvotar's own readings of the account's limits in `[from, to)`.
    private static func ownReadings(_ db: Database, tool: Tool, owner: HistoryOwner, from: Int,
                                    to: Int) throws -> [HistoryEvidence.Reading] {
        typealias Reading = HistoryEvidence.Reading
        let filter = owner.filter
        var out: [Reading] = []
        // Read by position: a year holds a great many rows.
        var held = Set<Int>()
        let own = try Row.fetchCursor(db, sql: """
            SELECT polled_at, primary_used_pct, primary_resets_at, primary_window_seconds,
                   secondary_used_pct, secondary_resets_at, secondary_window_seconds
            FROM quota_series
            WHERE tool = ? AND polled_at >= ? AND polled_at < ? \(filter.sql)
            ORDER BY polled_at
            """, arguments: StatementArguments([tool.rawValue, from, to] + filter.arguments))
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
                WHERE tool = ? AND account_key = ? AND polled_at >= ? AND polled_at < ?
                  AND used_pct IS NOT NULL
                ORDER BY polled_at
                """, arguments: [tool.rawValue, live.rawValue, from, to])
            while let row = try weekly.next() {
                let at: Int = row[0]
                guard !held.contains(at) else { continue }
                out.append(Reading(at: at, percent: row[2], reset: row[3], seconds: row[4],
                                   slot: row[1]))
            }
        }
        return out
    }

    /// The first own reading from `from` on that could be a weekly limit's, so where it is worth
    /// working out windows. Not the coverage date: only a window that takes a reading settles that.
    private static func firstWeeklyCandidate(_ db: Database, tool: Tool, owner: HistoryOwner, from: Int,
                                             clock: Int) throws -> Int? {
        let filter = owner.filter, week = weeklyWindowSeconds
        let farthest = week + Int(QuotaWindowOutcomes.anchorJitterTolerance)
        // A main reading with no width may prove weekly on Codex, never on Claude.
        let main = tool == .codex
            ? "(primary_resets_at - polled_at <= \(farthest) AND IFNULL(primary_window_seconds, \(week)) = \(week)) OR " : ""
        var found = [try Int.fetchOne(db, sql: """
            SELECT polled_at FROM quota_series
            WHERE tool = ? AND polled_at >= ? AND polled_at < ? \(filter.sql)
              AND (\(main)(secondary_used_pct IS NOT NULL AND secondary_resets_at - polled_at <= \(farthest)
                   AND IFNULL(secondary_window_seconds, \(week)) = \(week)))
            ORDER BY polled_at LIMIT 1
            """, arguments: StatementArguments([tool.rawValue, from, clock] + filter.arguments))]
        if let live = owner.live {
            found.append(try Int.fetchOne(db, sql: """
                SELECT polled_at FROM weekly_series
                WHERE tool = ? AND account_key = ? AND polled_at >= ? AND polled_at < ?
                  AND used_pct IS NOT NULL AND resets_at - polled_at <= ?
                ORDER BY polled_at LIMIT 1
                """, arguments: [tool.rawValue, live.rawValue, from, clock, farthest]))
        }
        return found.compactMap { $0 }.min()
    }

    // MARK: - Changes and plan names

    private static func historyChanges(_ db: Database, tool: Tool, owner: HistoryOwner, since: Int,
                                       clock: Int) throws -> HistoryEvidence.Changes {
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
            let cutoff = min(try pastLimitCutoffs(db, tool: tool).cutoff(for: live) ?? clock, clock)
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
