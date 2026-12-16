import Foundation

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
}
