import Foundation
import GRDB

// What the developer told the plan check about one account: one JSON value per account in
// `settings`, key `plan_check.<tool>.<account key>` (docs/spec/storage.md). A sensitive key: its
// changes are audited with both values NULL, and a failed write logs only the kind of error.
extension SQLiteStore {

    public static func planCheckKey(tool: Tool, account: AccountKey) -> String {
        "plan_check.\(tool.rawValue).\(account.rawValue)"
    }

    /// The stored state; empty when nothing was ever said, or the value no longer reads.
    public func readPlanCheckState(tool: Tool, account: AccountKey) throws -> PlanCheckState {
        guard let text = try readSetting(key: Self.planCheckKey(tool: tool, account: account)) else {
            return .init()
        }
        guard let state = try? PlanCheckState.decoded(text) else {
            Logger.warning("Plan check state unreadable", component: .sqliteStore)
            return .init()
        }
        return state
    }

    /// Stores `state`; an empty state clears the key's value.
    public func writePlanCheckState(_ state: PlanCheckState, tool: Tool, account: AccountKey) throws {
        try writeSetting(key: Self.planCheckKey(tool: tool, account: account),
                         value: state.isEmpty ? nil : try state.encoded())
    }

    /// Stores `state` only while the stored value is still `expected`, the text the caller read,
    /// in one transaction. False: something was saved in between, and nothing is written.
    public func replacePlanCheckState(_ state: PlanCheckState, tool: Tool, account: AccountKey,
                                      expected: String?) throws -> Bool {
        let key = Self.planCheckKey(tool: tool, account: account)
        let value = state.isEmpty ? nil : try state.encoded()
        do {
            return try withPool { pool in
                try pool.write { db in
                    let now = try String.fetchOne(
                        db, sql: "SELECT value FROM settings WHERE key = ?", arguments: [key])
                    guard now == expected else { return false }
                    try Self.writeSetting(db, key: key, value: value)
                    return true
                }
            }
        } catch {
            Self.logSettingWriteFailure(key: key, error: error)
            throw error
        }
    }
}

extension SQLiteStore {

    /// Everything the plan check reads for one account, in one transaction: its runs back to the
    /// clear run before `since`, what the developer said, its imported past readings, and when its
    /// first run was.
    public struct PlanCheckRecord: Sendable {
        public let runs: [ReadingRun]
        /// Nil: nothing stored. An unreadable value reads as nothing said.
        public let state: PlanCheckState?
        /// The stored text, as read: a later write goes through only while it is unchanged.
        public let stateText: String?
        public let pastReadings: [PastLimitReading]
        /// Unix seconds: the account's first run ever, which the runs read may start well after.
        public let firstOwnReading: Int?
    }

    /// A failed read throws: an empty record would read as a quiet account.
    public func readPlanCheckRecord(tool: Tool, account: AccountKey,
                                    since: Date) throws -> PlanCheckRecord {
        let start = Int(since.timeIntervalSince1970)
        let (runs, text, past, first) = try withPool { pool in
            try pool.read { db in
                let runs = try Self.stopRecordRuns(db, tool: tool, account: account.rawValue,
                                                   start: start)
                let text = try String.fetchOne(
                    db, sql: "SELECT value FROM settings WHERE key = ?",
                    arguments: [Self.planCheckKey(tool: tool, account: account)])
                let past = try Row.fetchAll(db, sql: """
                    SELECT * FROM past_limit_readings WHERE tool = ? AND account_key = ?
                    """, arguments: [tool.rawValue, account.rawValue])
                    .compactMap(Self.pastLimitReading(row:)).sorted()
                let first = try Self.firstRunAt(db, tool: tool, account: account.rawValue)
                return (runs, text, past, first)
            }
        }
        var state: PlanCheckState?
        if let text {
            state = try? PlanCheckState.decoded(text)
            if state == nil { Logger.warning("Plan check state unreadable", component: .sqliteStore) }
        }
        return .init(runs: runs, state: state, stateText: text, pastReadings: past,
                     firstOwnReading: first)
    }
}
