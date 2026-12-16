import Foundation

/// One choice made in the Plan check window. Each is one typed change, saved in one transaction
/// only over the value it was worked out from, then read again.
public enum PlanCheckChoice: Sendable, Equatable {
    /// The answer to the question about work; nil clears it. Saved through `saveAnswer`.
    case answer(WorkAnswer?)
    case payer(PlanTable.Payer)
    case shared(Bool)
    /// A monthly price for the plan on record, with the rows and word it belongs to.
    case price(amount: String, currency: String, rows: [String], word: String?)
    case clearPrice
    /// `Not now` for this conclusion and its latest stop.
    case notNow(conclusion: String, stopRunID: Int64?)
    case undoNotNow
}

extension PlanCheckReader {

    /// Saves `choice`. A save in between, here or from the reader, is read again; three times
    /// running is a `Conflict`.
    public func save(_ choice: PlanCheckChoice, tool: Tool, account: AccountKey,
                     asOf: Date = Date()) async throws {
        if case .answer(let value) = choice {
            return try await saveAnswer(value, tool: tool, account: account, asOf: asOf)
        }
        let at = Int(asOf.timeIntervalSince1970)
        let key = SQLiteStore.planCheckKey(tool: tool, account: account)
        for _ in 0..<3 {
            let text = try await store.readSetting(key: key)
            var state = text.flatMap { try? PlanCheckState.decoded($0) } ?? .init()
            switch choice {
            case .answer: break
            case .payer(let payer): state.payer = .init(payer, at: at)
            case .shared(let shared): state.shared = .init(shared, at: at)
            case .price(let amount, let currency, let rows, let word):
                state.enteredPrice = .init(amount: amount, currency: currency, rows: rows, word: word, at: at)
            case .clearPrice: state.enteredPrice = nil
            case .notNow(let conclusion, let stopRunID):
                state.notNow = .init(conclusion: conclusion, stopRunID: stopRunID, at: at)
            case .undoNotNow: state.notNow = nil
            }
            try await beforeWrite?()
            if try await store.replacePlanCheckState(state, tool: tool, account: account, expected: text) {
                return
            }
        }
        throw Conflict()
    }
}
