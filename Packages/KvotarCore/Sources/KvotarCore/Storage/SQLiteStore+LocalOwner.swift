import Foundation
import GRDB

// Whose local sessions a local reader reads (decision record 0006). A local session's account is
// the one named in its session file's tag, stored on `local_sessions.account_key`; an event's
// account is its session's. A past session has its real account, from the one-time pass, or none;
// a session with none is read by the tool's first identified account, and by no other identified
// account. Nothing is rewritten: the column stays NULL.
// An event whose session row is missing is read by no identified account, the first included:
// the joined readers drop it for every owner, so the `EXISTS` form does the same.
extension SQLiteStore {

    /// The condition a local reader adds for its `owner:` parameter: left out, every session of
    /// the tool; given, the sessions `LocalOwner` names. One bound value in every form.
    struct LocalOwnerFilter {
        let owner: LocalOwner?

        init(_ owner: LocalOwner?) { self.owner = owner }

        /// The condition on the `account_key` of the session row `table`.
        private func accountCondition(_ table: String) -> String {
            switch owner {
            case nil: return ""
            case .only: return "\(table).account_key IS ?"
            case .withUnowned:
                return "(\(table).account_key IS ? OR \(table).account_key IS NULL)"
            }
        }

        /// The condition on a `local_sessions` row, or on a query that joins it as `table`.
        func sessions(_ table: String = "local_sessions") -> String {
            owner == nil ? "" : "AND \(accountCondition(table))"
        }

        /// The condition on a `local_usage_events` row read without its session, through the
        /// session's primary key.
        func events(_ table: String = "local_usage_events") -> String {
            guard owner != nil else { return "" }
            return """
                AND EXISTS (SELECT 1 FROM local_sessions AS owning_session
                            WHERE owning_session.session_id = \(table).session_id
                              AND owning_session.tool = \(table).tool
                              AND \(accountCondition("owning_session")))
                """
        }

        /// The newest (`MAX`) or oldest (`MIN`) `recorded_at` of the tool's events, for an owner
        /// given: it starts from the owner's sessions through the `(tool, account_key,
        /// last_seen_at)` index and takes each session's extreme through the per-session event
        /// index, instead of looking up the session of every event of the tool. Bound values:
        /// the tool, then `arguments`. Nil when no owner is given; the plain form is then used.
        ///
        /// The index is named, not left to the planner: SQLite's choice for the `.withUnowned`
        /// condition turned to the `(tool, last_seen_at)` index when `local_sessions` gained a
        /// column in `v31`, its estimate of a row's width having changed, and that index reads
        /// every session of the tool.
        func eventTimeExtremeSQL(_ aggregate: String) -> String? {
            guard owner != nil else { return nil }
            return """
                SELECT \(aggregate)((SELECT \(aggregate)(event.recorded_at)
                                   FROM local_usage_events AS event
                                   WHERE event.session_id = session.session_id
                                     AND event.tool = session.tool))
                FROM local_sessions AS session
                    INDEXED BY local_sessions_tool_account_last_seen_at
                WHERE session.tool = ? AND \(accountCondition("session"))
                """
        }

        /// The bound value of either condition.
        var arguments: [DatabaseValueConvertible?] {
            guard let owner else { return [] }
            return [owner.account?.rawValue]
        }
    }
}
