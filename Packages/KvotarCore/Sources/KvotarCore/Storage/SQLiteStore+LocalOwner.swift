import Foundation
import GRDB

// Whose local sessions a local reader reads (decision record 0006). A local session's account is
// the one named in its session file's tag, stored on `local_sessions.account_key`; an event's
// account is its session's. There is no legacy read on the local side: a past session has its
// real account, from the one-time pass, or none, and a session with none is returned to no
// account.
extension SQLiteStore {

    /// The condition a local reader adds for its `owner:` parameter: left out, every session of
    /// the tool; given, exactly that account's sessions (nil inside = sessions that name none).
    struct LocalOwnerFilter {
        let owner: AccountKey??

        init(_ owner: AccountKey??) { self.owner = owner }

        /// The condition on a `local_sessions` row, or on a query that joins it as `table`.
        func sessions(_ table: String = "local_sessions") -> String {
            owner == nil ? "" : "AND \(table).account_key IS ?"
        }

        /// The condition on a `local_usage_events` row read without its session, through the
        /// session's primary key.
        func events(_ table: String = "local_usage_events") -> String {
            guard owner != nil else { return "" }
            return """
                AND EXISTS (SELECT 1 FROM local_sessions AS owning_session
                            WHERE owning_session.session_id = \(table).session_id
                              AND owning_session.tool = \(table).tool
                              AND owning_session.account_key IS ?)
                """
        }

        /// The newest (`MAX`) or oldest (`MIN`) `recorded_at` of the tool's events, for an owner
        /// given: it starts from the owner's sessions through the `(tool, account_key,
        /// last_seen_at)` index and takes each session's extreme through the per-session event
        /// index, instead of looking up the session of every event of the tool. Bound values:
        /// the tool, then `arguments`. Nil when no owner is given; the plain form is then used.
        func eventTimeExtremeSQL(_ aggregate: String) -> String? {
            guard owner != nil else { return nil }
            return """
                SELECT \(aggregate)((SELECT \(aggregate)(event.recorded_at)
                                   FROM local_usage_events AS event
                                   WHERE event.session_id = session.session_id
                                     AND event.tool = session.tool))
                FROM local_sessions AS session
                WHERE session.tool = ? AND session.account_key IS ?
                """
        }

        /// The bound value of either condition.
        var arguments: [DatabaseValueConvertible?] {
            guard let owner else { return [] }
            return [owner?.rawValue]
        }
    }
}
