import Foundation
import GRDB

// StateEngine transition log (§17.1). Append-only. Written by `StateEngine` on every state
// change; read by exactly one runtime component — the History window's bounded
// critical-observation read below (STEP_158, REV-84), which surfaces recorded entries into the
// four critical states. Everything else about the table stays debugging/dogfood substrate.
//
// Timestamps written as `Int` unix seconds (PATTERNS.md §SQLite rule).
extension SQLiteStore {

    /// Appends one row to `state_transitions`. `from`/`to` are the raw `AppState` strings and
    /// `triggeredBy` the raw `StateTrigger` string, matching the columns' documented value lists.
    public func writeStateTransition(
        tool: Tool,
        from: AppState,
        to: AppState,
        triggeredBy: StateTrigger,
        utilizationPct: Double?,
        account: AccountKey? = nil
    ) throws {
        let now = Int(Date().timeIntervalSince1970)
        do {
            try withPool { pool in
                try pool.write { db in
                    try db.execute(sql: """
                        INSERT INTO state_transitions
                            (tool, timestamp, from_state, to_state, triggered_by, utilization_pct,
                             account_key)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """, arguments: [
                            tool.rawValue, now, from.rawValue, to.rawValue,
                            triggeredBy.rawValue, utilizationPct, account?.rawValue,
                        ])
                }
            }
        } catch {
            Logger.error("State transition write failed", component: .sqliteStore,
                         metadata: ["tool": tool.rawValue, "error": "\(error)"])
            throw error
        }
    }
}
