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
        /// When the live account adopted the rows recorded before accounts were tracked: those
        /// rows are shown marked as assumed. Nil when nothing read is assumed.
        public let assumedBefore: Date?

        /// Set only when the owner could not be decided: then nothing is read, because any
        /// guess could show one account's rows under another.
        public private(set) var readsNothing = false

        /// False only in the "account not identified" mode.
        public var accountIdentified: Bool { live?.isUnidentified != true }

        /// The owner when `historyOwner(tool:)` failed: no quota rows at all.
        public static let undecided: HistoryOwner = {
            var owner = HistoryOwner(live: nil, includesRowsWithNoAccount: false,
                                     assumedBefore: nil)
            owner.readsNothing = true
            return owner
        }()

        public init(live: AccountKey?, includesRowsWithNoAccount: Bool, assumedBefore: Date?) {
            self.live = live
            self.includesRowsWithNoAccount = includesRowsWithNoAccount
            self.assumedBefore = assumedBefore
        }

        var filter: OwnerFilter {
            if readsNothing { return OwnerFilter(sql: "AND 0", arguments: []) }
            guard let live else { return OwnerFilter(sql: "AND account_key IS NULL", arguments: []) }
            if includesRowsWithNoAccount {
                return OwnerFilter(sql: "AND (account_key IS ? OR account_key IS NULL)",
                                   arguments: [live.rawValue])
            }
            return OwnerFilter(sql: "AND account_key IS ?", arguments: [live.rawValue])
        }
    }

    /// The one place that decides what History reads for `tool`: the live account's rows; plus
    /// the tool's rows with no account when the live account carries the adoption mark, or when
    /// the tool has no live account yet (so History is not empty on the day of the update). A row
    /// is assumed when it has no account and the live account is the adopter.
    public func historyOwner(tool: Tool) throws -> HistoryOwner {
        try withPool { pool in
            try pool.read { db in
                guard try Self.tracksAccounts(db),
                      let live = try String.fetchOne(
                        db, sql: "SELECT account_key FROM accounts WHERE tool = ?",
                        arguments: [tool.rawValue]) else {
                    return HistoryOwner(live: nil, includesRowsWithNoAccount: true,
                                        assumedBefore: nil)
                }
                let adopted = try Int.fetchOne(db, sql: """
                    SELECT adopted_history_before FROM known_accounts
                    WHERE tool = ? AND account_key = ?
                    """, arguments: [tool.rawValue, live])
                    .map { Date(timeIntervalSince1970: TimeInterval($0)) }
                return HistoryOwner(live: AccountKey(rawValue: live),
                                    includesRowsWithNoAccount: adopted != nil,
                                    assumedBefore: adopted)
            }
        }
    }

    /// An owner condition appended to a reader's `WHERE`, with its bound values.
    struct OwnerFilter {
        let sql: String
        let arguments: [DatabaseValueConvertible?]

        /// Every row of the tool.
        static var all: OwnerFilter { OwnerFilter(sql: "", arguments: []) }

        /// A reader's `owner:` parameter: left out, every row; given, exactly that account's rows
        /// (nil inside = rows that name no account).
        static func exact(_ owner: AccountKey??) -> OwnerFilter {
            guard let owner else { return .all }
            return OwnerFilter(sql: "AND account_key IS ?", arguments: [owner?.rawValue])
        }
    }
}
