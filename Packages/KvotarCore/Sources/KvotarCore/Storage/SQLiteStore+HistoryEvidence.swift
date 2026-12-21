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
            /// The first reading of each kind the weekly limit can be read from, unix seconds.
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
    ///   - changesSince: from when changes are read: one interval whatever the range, so which
    ///     plan names count as settled does not depend on it.
    ///   - wordsSince: from when plan names are read, the same way.
    func readHistoryEvidence(tool: Tool, since: Int, changesSince: Int, wordsSince: Int,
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
                evidence.readings = part(.readings) {
                    try Self.historyReadings(db, tool: tool, owner: owner, since: since, clock: clock)
                }
                evidence.windowSources = part(.windowSources) {
                    guard tool == .codex, let live = owner.live else { return [] }
                    return try Self.codexWindowSources(db, account: live, before: clock)
                }
                evidence.changes = part(.changes) {
                    try Self.historyChanges(db, tool: tool, owner: owner, since: changesSince,
                                            wordsSince: wordsSince, clock: clock)
                }
                return evidence
            }
        }
    }

    // MARK: - Readings

    private static func historyReadings(_ db: Database, tool: Tool, owner: HistoryOwner, since: Int,
                                        clock: Int) throws -> HistoryEvidence.Readings {
        typealias Reading = HistoryEvidence.Reading
        let filter = owner.filter
        let range: [DatabaseValueConvertible?] = [tool.rawValue, since, clock]
        var out = HistoryEvidence.Readings()

        // Read by position: a year holds a great many rows.
        var held = Set<Int>()
        let own = try Row.fetchCursor(db, sql: """
            SELECT polled_at, primary_used_pct, primary_resets_at, primary_window_seconds,
                   secondary_used_pct, secondary_resets_at, secondary_window_seconds
            FROM quota_series
            WHERE tool = ? AND polled_at >= ? AND polled_at < ? \(filter.sql)
            ORDER BY polled_at
            """, arguments: StatementArguments(range + filter.arguments))
        while let row = try own.next() {
            let at: Int = row[0]
            held.insert(at)
            if let percent: Double = row[1] {
                out.account.append(Reading(at: at, percent: percent, reset: row[2], seconds: row[3],
                                           slot: "primary"))
            }
            if let percent: Double = row[4] {
                out.account.append(Reading(at: at, percent: percent, reset: row[5], seconds: row[6],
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
                """, arguments: [tool.rawValue, live.rawValue, since, clock])
            while let row = try weekly.next() {
                let at: Int = row[0]
                guard !held.contains(at) else { continue }
                out.account.append(Reading(at: at, percent: row[2], reset: row[3], seconds: row[4],
                                           slot: row[1]))
            }
        }
        let models = try Row.fetchCursor(db, sql: """
            SELECT polled_at, limit_key, limit_name, window_slot, used_pct, resets_at, window_seconds
            FROM model_limit_series
            WHERE tool = ? AND polled_at >= ? AND polled_at < ? AND used_pct IS NOT NULL \(filter.sql)
            ORDER BY polled_at
            """, arguments: StatementArguments(range + filter.arguments))
        while let row = try models.next() {
            out.models.append(Reading(at: row[0], percent: row[4], reset: row[5], seconds: row[6],
                                      slot: row[3], model: row[1], name: row[2]))
        }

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
                if isAccount { out.account.append(reading) } else { out.models.append(reading) }
            }
        }
        // Stable where two readings share a second.
        func ordered(_ list: [Reading]) -> [Reading] {
            list.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }
                .map(\.element)
        }
        out.account = ordered(out.account)
        out.models = ordered(out.models)
        out.events = try discontinuityEvents(db, tool: tool, start: 0, end: clock,
                                             types: QuotaWindowOutcomes.evidenceEventTypes, filter: filter)
        out.ownWeeklyFrom = try firstOwnWeeklyReading(db, tool: tool, owner: owner, events: out.events,
                                                      clock: clock)
        // The Claude app's readings name no reset and still prove a high weekly reading on a date.
        out.earlierWeeklyFrom = out.account.first { r in
            r.isEarlier && r.isWeekly && (r.reset.map { r.at <= $0 } ?? (tool == .claude))
        }?.at
        return out
    }

    /// The account's first own reading of its weekly limit that names a window, in either slot.
    private static func firstOwnWeeklyReading(_ db: Database, tool: Tool, owner: HistoryOwner,
                                              events: [DiscontinuityRow], clock: Int) throws -> Int? {
        let filter = owner.filter
        let week = weeklyWindowSeconds
        var found: [Int?] = []
        func first(_ condition: String, _ values: [DatabaseValueConvertible?]) throws {
            found.append(try Int.fetchOne(db, sql: """
                SELECT polled_at FROM quota_series
                WHERE tool = ? AND polled_at < ? \(filter.sql) AND (\(condition))
                ORDER BY polled_at LIMIT 1
                """, arguments: StatementArguments([tool.rawValue, clock] + filter.arguments + values)))
        }
        try first("""
            (primary_window_seconds = ? AND primary_resets_at >= polled_at)
            OR (secondary_used_pct IS NOT NULL AND secondary_resets_at >= polled_at
                AND IFNULL(secondary_window_seconds, ?) = ?)
            """, [week, week, week])
        if let live = owner.live {
            found.append(try Int.fetchOne(db, sql: """
                SELECT polled_at FROM weekly_series
                WHERE tool = ? AND account_key = ? AND polled_at < ? AND used_pct IS NOT NULL
                  AND resets_at >= polled_at AND IFNULL(window_seconds, ?) = ?
                ORDER BY polled_at LIMIT 1
                """, arguments: [tool.rawValue, live.rawValue, clock, week, week]))
        }
        // Codex readings stored before widths were: weekly where the width changes on both sides
        // of them say so, as the fold reads them.
        let changes = tool == .codex ? events.filter {
            $0.eventType == DiscontinuityObservation.EventType.windowWidthChanged.rawValue
        } : []
        for i in 0...changes.count where !changes.isEmpty {
            let left = i > 0 ? changes[i - 1] : nil, right = i < changes.count ? changes[i] : nil
            let widths = [left.map { $0.newValue }, right.map { $0.oldValue }].compactMap { $0 }
            guard widths.allSatisfy({ $0.flatMap(Int.init) == week }) else { continue }
            let from = left.map { Int($0.at.timeIntervalSince1970) } ?? 0
            let to = right.map { Int($0.at.timeIntervalSince1970) } ?? clock
            try first("primary_window_seconds IS NULL AND primary_resets_at >= polled_at "
                      + "AND polled_at >= ? AND polled_at <= ?", [from, to])
        }
        return found.compactMap { $0 }.min()
    }

    // MARK: - Changes and plan names

    private static func historyChanges(_ db: Database, tool: Tool, owner: HistoryOwner, since: Int,
                                       wordsSince: Int, clock: Int) throws -> HistoryEvidence.Changes {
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
                """, arguments: StatementArguments([tool.rawValue, wordsSince, clock] + filter.arguments)) {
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
