import Foundation

/// Reads one account's plan check (docs/spec/stops-and-plan-check.md, "The plan check"): one
/// transaction for the runs, what the developer said, the past readings and, for a full read
/// only, the early look's older evidence, then the pure rules. Saving an answer reads no older
/// evidence, so it works when those tables can't be read.
/// It holds the plan table its owner loaded once. What ended is stored back, so an ended part
/// cannot return; nothing else is written. A failed read is an error, never an empty result.
public struct PlanCheckReader: Sendable {

    /// Something was saved between each read and its write, three times running.
    public struct Conflict: Error {}

    public let store: SQLiteStore
    public let table: PlanTable?
    /// Called just before a write; tests save something here to make a conflict.
    var beforeWrite: (@Sendable () async throws -> Void)?

    public init(store: SQLiteStore, table: PlanTable?) {
        self.store = store
        self.table = table
    }

    /// What ended is written only over the value it was worked out from: a save in between (an
    /// answer cleared, a price entered) wins, and the account is read again.
    public func read(tool: Tool, account: AccountKey, asOf: Date = Date(),
                     calendar: Calendar = .current) async throws -> PlanCheckResult {
        let since = asOf.addingTimeInterval(-TimeInterval(PlanCheckRules.lookBackDays * 86_400))
        for _ in 0..<3 {
            let record = try await store.readPlanCheckRecord(tool: tool, account: account, since: since,
                                                             olderAsOf: asOf)
            let stored = record.state ?? .init()
            let result = PlanCheck.evaluate(.init(
                tool: tool, account: account, runs: record.runs, table: table, asOf: asOf,
                calendar: calendar, state: stored, pastReadings: record.pastReadings,
                firstOwnReading: record.firstOwnReading, older: record.older))
            if result.state == stored { return result }
            try await beforeWrite?()
            if try await store.replacePlanCheckState(result.state, tool: tool, account: account,
                                                     expected: record.stateText) {
                return result
            }
        }
        throw Conflict()
    }

    /// Saves the answer to the question about work (nil clears it), with the plan changes
    /// already confirmed at `asOf`, so a later reading of the same change cannot end it.
    public func saveAnswer(_ value: WorkAnswer?, tool: Tool, account: AccountKey,
                           asOf: Date = Date()) async throws {
        let since = asOf.addingTimeInterval(-TimeInterval(PlanCheckRules.lookBackDays * 86_400))
        let at = Int(asOf.timeIntervalSince1970)
        for _ in 0..<3 {
            let record = try await store.readPlanCheckRecord(tool: tool, account: account, since: since)
            var state = record.state ?? .init()
            let plan = PlanOnRecord.read(runs: record.runs, tool: tool, table: table, asOf: asOf,
                                         firstOwnReading: record.firstOwnReading)
            state.answer = value.map { .init($0, at: at, knownChanges: plan.settled.map(\.key)) }
            try await beforeWrite?()
            if try await store.replacePlanCheckState(state, tool: tool, account: account,
                                                     expected: record.stateText) {
                return
            }
        }
        throw Conflict()
    }
}
