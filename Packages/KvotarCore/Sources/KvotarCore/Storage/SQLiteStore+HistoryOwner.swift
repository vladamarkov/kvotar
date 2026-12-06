import Foundation
import GRDB

// Whose quota rows the History window reads (decision record 0006). Two kinds of read, never one
// helper for both:
//
// - *Exact owner*: a reader's `owner:` parameter. Rows whose `account_key` is the given key and
//   nothing else. Launch restore, the forecast, notifications and the popover only ever use this.
// - *Legacy presentation*: a reader's `history:` entry point, with the `HistoryOwner` that
//   `historyOwner(tool:)` decided. The live account's rows, plus the rows recorded before accounts
//   were tracked when the live account adopted them, or when the tool has no live account yet.
//   Only the History window uses this.
extension SQLiteStore {

    /// What the History window reads for one tool.
    public struct HistoryOwner: Sendable, Equatable {
        /// The tool's live account; nil before any account was proven, and always for Claude.
        public let live: AccountKey?
        /// The rows that name no account are read too.
        public let includesRowsWithNoAccount: Bool

        /// Set only when the owner could not be decided: then nothing is read, because any
        /// guess could show one account's rows under another.
        public private(set) var readsNothing = false

        /// False only in the "account not identified" mode.
        public var accountIdentified: Bool { live?.isUnidentified != true }

        /// The owner when `historyOwner(tool:)` failed: no quota rows at all.
        public static let undecided: HistoryOwner = {
            var owner = HistoryOwner(live: nil, includesRowsWithNoAccount: false)
            owner.readsNothing = true
            return owner
        }()

        /// The live account is the tool's first identified account, so its local side also
        /// reads the sessions that name no account. Local only: the quota rows read above
        /// follow `includesRowsWithNoAccount`, the adoption mark, and nothing else.
        public let liveIsFirstAccount: Bool
        /// The one-time pass over past session files is recorded as complete; until then the
        /// first account reads its own sessions only (`AccountKey.localOwner`).
        public let sessionOwnersAssigned: Bool

        public init(live: AccountKey?, includesRowsWithNoAccount: Bool,
                    liveIsFirstAccount: Bool = false, sessionOwnersAssigned: Bool = false) {
            self.live = live
            self.includesRowsWithNoAccount = includesRowsWithNoAccount
            self.liveIsFirstAccount = liveIsFirstAccount
            self.sessionOwnersAssigned = sessionOwnersAssigned
        }

        /// Whose sessions the History window's local side reads, as a local reader's `owner:`
        /// parameter. The live account's, through `AccountKey.localOwner`, with the sessions that
        /// name no account when it is the first identified account; when the owner could not be
        /// decided, no session, as on the quota side: an owner no session carries, because a
        /// stored `account_key` is never the empty string.
        public func localOwner(tool: Tool) -> LocalOwner? {
            if readsNothing { return .only(AccountKey(rawValue: "")) }
            return AccountKey.localOwner(tool: tool, live: live, firstAccount: liveIsFirstAccount,
                                         ownersAssigned: sessionOwnersAssigned)
        }

        var filter: OwnerFilter {
            if readsNothing { return OwnerFilter(keys: []) }
            guard let live else { return OwnerFilter(keys: [nil]) }
            return OwnerFilter(keys: includesRowsWithNoAccount ? [live.rawValue, nil]
                                                               : [live.rawValue])
        }
    }

    /// The one place that decides what History reads for `tool`: the live account's rows; plus
    /// the tool's rows with no account when the live account carries the adoption mark, or when
    /// the tool has no live account yet (so History is not empty on the day of the update).
    public func historyOwner(tool: Tool) throws -> HistoryOwner {
        try withPool { pool in
            try pool.read { db in
                guard try Self.tracksAccounts(db),
                      let live = try String.fetchOne(
                        db, sql: "SELECT account_key FROM accounts WHERE tool = ?",
                        arguments: [tool.rawValue]) else {
                    return HistoryOwner(live: nil, includesRowsWithNoAccount: true)
                }
                let adopted = try Int.fetchOne(db, sql: """
                    SELECT adopted_history_before FROM known_accounts
                    WHERE tool = ? AND account_key = ?
                    """, arguments: [tool.rawValue, live])
                let first = try Self.firstIdentifiedAccount(db, tool: tool)
                let assigned = try String.fetchOne(
                    db, sql: "SELECT value FROM settings WHERE key = ?",
                    arguments: [Self.sessionOwnerPassKey]) != nil
                return HistoryOwner(live: AccountKey(rawValue: live),
                                    includesRowsWithNoAccount: adopted != nil,
                                    liveIsFirstAccount: first?.rawValue == live,
                                    sessionOwnersAssigned: assigned)
            }
        }
    }

    /// An owner condition appended to a reader's `WHERE`, with its bound values: the
    /// `account_key` values a row may carry (nil = rows that name no account), or every row.
    struct OwnerFilter {
        /// Nil: every row. Empty: no row.
        let keys: [String?]?

        /// The condition, `account_key IS ?` for each key.
        var sql: String {
            guard let keys else { return "" }
            guard !keys.isEmpty else { return "AND 0" }
            return "AND (" + keys.map { _ in "account_key IS ?" }.joined(separator: " OR ") + ")"
        }

        /// The same condition written as the `history_rollups` unique index's own expression,
        /// `IFNULL(account_key, '')`, so SQLite can use the index for tool, account and hour.
        /// The empty string is never an account key.
        var rollupSQL: String {
            guard let keys else { return "" }
            guard !keys.isEmpty else { return "AND 0" }
            return "AND IFNULL(account_key, '') IN ("
                + keys.map { _ in "IFNULL(?, '')" }.joined(separator: ", ") + ")"
        }

        var arguments: [DatabaseValueConvertible?] { keys ?? [] }

        /// Every row of the tool.
        static var all: OwnerFilter { OwnerFilter(keys: nil) }

        /// A reader's `owner:` parameter: left out, every row; given, exactly that account's rows
        /// (nil inside = rows that name no account).
        static func exact(_ owner: AccountKey??) -> OwnerFilter {
            guard let owner else { return .all }
            return OwnerFilter(keys: [owner?.rawValue])
        }
    }
}
