import Foundation

/// Reads one account's plan check (docs/spec/stops-and-plan-check.md, "The plan check"): one
/// transaction for the runs, what the developer said and the past readings, then the pure rules.
/// It holds the plan table its owner loaded once. What ended is stored back, so an ended part
/// cannot return; nothing else is written. A failed read is an error, never an empty result.
public struct PlanCheckReader: Sendable {

    public let store: SQLiteStore
    public let table: PlanTable?

    public init(store: SQLiteStore, table: PlanTable?) {
        self.store = store
        self.table = table
    }

    public func read(tool: Tool, account: AccountKey, asOf: Date = Date(),
                     calendar: Calendar = .current) async throws -> PlanCheckResult {
        let since = asOf.addingTimeInterval(-TimeInterval(PlanCheckRules.lookBackDays * 86_400))
        let record = try await store.readPlanCheckRecord(tool: tool, account: account, since: since)
        let stored = record.state ?? .init()
        let result = PlanCheck.evaluate(.init(
            tool: tool, account: account, runs: record.runs, table: table, asOf: asOf,
            calendar: calendar, state: stored, pastReadings: record.pastReadings))
        if result.state != stored {
            try await store.writePlanCheckState(result.state, tool: tool, account: account)
        }
        return result
    }
}
