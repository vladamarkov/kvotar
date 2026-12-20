import Foundation

/// Reads one account's plan check (docs/spec/stops-and-plan-check.md, "The plan check"): one
/// transaction for the runs, what the developer said and, for a full read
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
    /// The record each tool's last full read found, for the account it was read for.
    private let last = LastRecords()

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
            last.keep(record, tool: tool, account: account)
            if let result = try await settle(record, state: record.state, text: record.stateText, tool: tool,
                                             account: account, asOf: asOf, calendar: calendar) {
                return result
            }
        }
        throw Conflict()
    }

    /// After a choice that changes only what the developer said: the record the last full read
    /// found for this account (its runs, older readings and plan words), evaluated again with the
    /// state as stored now. Nothing but the state is read. With no such record (another account,
    /// or no full read yet), a full read.
    public func reevaluate(tool: Tool, account: AccountKey, asOf: Date = Date(),
                           calendar: Calendar = .current) async throws -> PlanCheckResult {
        guard let record = last.record(tool: tool, account: account) else {
            return try await read(tool: tool, account: account, asOf: asOf, calendar: calendar)
        }
        for _ in 0..<3 {
            let text = try await store.readSetting(key: SQLiteStore.planCheckKey(tool: tool, account: account))
            if let result = try await settle(record, state: text.flatMap { try? PlanCheckState.decoded($0) },
                                             text: text, tool: tool, account: account, asOf: asOf,
                                             calendar: calendar) {
                return result
            }
        }
        throw Conflict()
    }

    /// The record the last read evaluated for this account, prepared (`PlanCheck.Prepared`): the
    /// result for another answer, follow-up choice or payer comes from it without reading. Nil
    /// with no read yet for this account.
    public func prepared(tool: Tool, account: AccountKey) -> PlanCheck.Prepared? {
        last.prepared(tool: tool, account: account)
    }

    /// The result `choice` would give, from the record the last full read found for this account
    /// and the state `result` settled on: nothing is read or written. The window shows it the
    /// moment a choice is clicked (ruling 26 d), before the save. Nil with no such record.
    public func withChoice(_ choice: PlanCheckChoice, after result: PlanCheckResult, tool: Tool,
                           account: AccountKey, asOf: Date = Date(),
                           calendar: Calendar = .current) -> PlanCheckResult? {
        guard let record = last.record(tool: tool, account: account) else { return nil }
        let state = result.state.applying(choice, at: Int(asOf.timeIntervalSince1970))
        if let prepared = last.prepared(tool: tool, account: account, asOf: asOf, calendar: calendar),
           let quick = prepared.result(state: state) {
            return quick
        }
        return PlanCheck.evaluate(.init(
            tool: tool, account: account, runs: record.runs, table: table, asOf: asOf,
            calendar: calendar, state: state, firstOwnReading: record.firstOwnReading,
            older: record.older, windows: record.windows))
    }

    /// The rules over `record` with `state`; what ended is written over `text`. Nil when a save
    /// came in between.
    private func settle(_ record: SQLiteStore.PlanCheckRecord, state: PlanCheckState?, text: String?,
                        tool: Tool, account: AccountKey, asOf: Date,
                        calendar: Calendar) async throws -> PlanCheckResult? {
        let stored = state ?? .init()
        // What the last evaluation of this account worked out from the same older readings and
        // weeks is taken again (`PlanCheckMemo`): thousands of older readings can lie in the 91 days.
        let prepared = PlanCheck.prepare(.init(
            tool: tool, account: account, runs: record.runs, table: table, asOf: asOf,
            calendar: calendar, state: stored, firstOwnReading: record.firstOwnReading,
            older: record.older, windows: record.windows), reusing: last.prepared(tool: tool, account: account))
        last.keep(prepared, tool: tool, account: account)
        // The state prepared is the state given: a result always comes out.
        guard let result = prepared.result(state: stored) else { throw Conflict() }
        if result.state == stored { return result }
        try await beforeWrite?()
        return try await store.replacePlanCheckState(result.state, tool: tool, account: account,
                                                     expected: text) ? result : nil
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
            state = state.settingAnswer(value, at: at, knownChanges: plan.settled.map(\.key))
            try await beforeWrite?()
            if try await store.replacePlanCheckState(state, tool: tool, account: account,
                                                     expected: record.stateText) {
                return
            }
        }
        throw Conflict()
    }

    /// Saves who reset one limit at one event, for this account alone, replacing an earlier
    /// answer to the same question. Nothing else in the state changes.
    public func saveResetAnswer(_ value: PlanCheckState.ResetAnswer.Value, for reset: LimitWeeks.EarlyReset,
                                tool: Tool, account: AccountKey, asOf: Date = Date()) async throws {
        let since = asOf.addingTimeInterval(-TimeInterval(PlanCheckRules.lookBackDays * 86_400))
        for _ in 0..<3 {
            let record = try await store.readPlanCheckRecord(tool: tool, account: account, since: since)
            let state = (record.state ?? .init())
                .answeringReset(reset, value: value, at: Int(asOf.timeIntervalSince1970))
            try await beforeWrite?()
            if try await store.replacePlanCheckState(state, tool: tool, account: account,
                                                     expected: record.stateText) {
                return
            }
        }
        throw Conflict()
    }
}

/// The record each tool's last full read found, with the account it belongs to. Shared by the
/// copies of one reader.
private final class LastRecords: @unchecked Sendable {
    private let lock = NSLock()
    private var records: [Tool: (account: AccountKey, record: SQLiteStore.PlanCheckRecord)] = [:]
    /// The last evaluation's prepared record, with its account.
    private var prepared: [Tool: (account: AccountKey, prepared: PlanCheck.Prepared)] = [:]

    func keep(_ record: SQLiteStore.PlanCheckRecord, tool: Tool, account: AccountKey) {
        lock.withLock { records[tool] = (account, record) }
    }

    func keep(_ value: PlanCheck.Prepared, tool: Tool, account: AccountKey) {
        lock.withLock { prepared[tool] = (account, value) }
    }

    func prepared(tool: Tool, account: AccountKey) -> PlanCheck.Prepared? {
        lock.withLock { prepared[tool].flatMap { $0.account == account ? $0.prepared : nil } }
    }

    /// The prepared record, where it was prepared at `asOf` with the same calendar.
    func prepared(tool: Tool, account: AccountKey, asOf: Date, calendar: Calendar) -> PlanCheck.Prepared? {
        prepared(tool: tool, account: account).flatMap {
            $0.asOf == asOf && $0.calendar == calendar ? $0 : nil
        }
    }

    func record(tool: Tool, account: AccountKey) -> SQLiteStore.PlanCheckRecord? {
        lock.withLock { records[tool].flatMap { $0.account == account ? $0.record : nil } }
    }
}
