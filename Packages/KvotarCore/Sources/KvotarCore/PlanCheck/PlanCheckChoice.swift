import Foundation

/// One choice made in the Plan check window. Each is one typed change, saved in one transaction
/// only over the value it was worked out from, then read again.
public enum PlanCheckChoice: Sendable, Equatable {
    /// The answer to the question about work; nil clears it. Saved through `saveAnswer`.
    case answer(WorkAnswer?)
    /// The follow-up's answers (ruling 28 c); empty clears them.
    case adjustments([WorkAdjustment])
    /// One follow-up answer pressed: it flips in the list as stored when it is written, so a
    /// press made over a panel not yet read back changes that one choice alone.
    case toggledAdjustment(WorkAdjustment)
    case payer(PlanTable.Payer)
    case shared(Bool)
    /// A monthly price for the plan on record, with the rows, word, settled tier and payer it
    /// belongs to.
    case price(amount: String, currency: String, rows: [String], word: String?, tier: String? = nil,
               payer: PlanTable.Payer? = nil)
    case clearPrice
    /// `Not now` for this conclusion and its latest stop.
    case notNow(conclusion: String, stopRunID: Int64?)
    case undoNotNow
    /// The popover line's close mark, for the latest stop the line knew (nil: none yet).
    case closeLine(stopRunID: Int64?)
    /// Who reset one limit at one early reset, from the week's details. Saved through
    /// `saveResetAnswer`.
    case resetAnswer(PlanCheckState.ResetAnswer.Value, LimitWeeks.EarlyReset)
}

extension PlanCheckState {
    /// The state with `choice` made at `at` (Unix seconds). The store's save and the window's
    /// synthetic fixture share it.
    public func applying(_ choice: PlanCheckChoice, at: Int) -> PlanCheckState {
        var state = self
        switch choice {
        case .answer(let value): state = state.settingAnswer(value, at: at)
        case .adjustments(let list):
            // Written only beside an answer that asks it, in this same state: a list whose answer
            // was refused, cleared or ended leaves the state as it was.
            guard list.isEmpty || state.heldAnswer?.asksHowAdjusted == true else { break }
            state.adjustments = list.isEmpty ? nil : .init(WorkAdjustment.allCases.filter(list.contains), at: at)
        case .toggledAdjustment(let adjustment):
            var chosen = Set(state.heldAdjustments)
            if chosen.contains(adjustment) { chosen.remove(adjustment) } else { chosen.insert(adjustment) }
            state = state.applying(.adjustments(WorkAdjustment.allCases.filter(chosen.contains)), at: at)
        case .payer(let payer): state.payer = .init(payer, at: at)
        case .shared(let shared): state.shared = .init(shared, at: at)
        case .price(let amount, let currency, let rows, let word, let tier, let payer):
            state.enteredPrice = .init(amount: amount, currency: currency, rows: rows, word: word,
                                       tier: tier, payer: payer, at: at)
        case .clearPrice: state.enteredPrice = nil
        case .notNow(let conclusion, let stopRunID):
            state.notNow = .init(conclusion: conclusion, stopRunID: stopRunID, at: at)
        case .undoNotNow: state.notNow = nil
        case .closeLine(let stopRunID): state.lineClosed = .init(stopRunID: stopRunID, at: at)
        case .resetAnswer(let value, let reset): state = state.answeringReset(reset, value: value, at: at)
        }
        return state
    }
}

extension PlanCheckReader {

    /// Saves `choice`. A save in between, here or from the reader, is read again; three times
    /// running is a `Conflict`.
    public func save(_ choice: PlanCheckChoice, tool: Tool, account: AccountKey,
                     asOf: Date = Date()) async throws {
        if case .answer(let value) = choice {
            return try await saveAnswer(value, tool: tool, account: account, asOf: asOf)
        }
        if case .resetAnswer(let value, let reset) = choice {
            return try await saveResetAnswer(value, for: reset, tool: tool, account: account, asOf: asOf)
        }
        let at = Int(asOf.timeIntervalSince1970)
        let key = SQLiteStore.planCheckKey(tool: tool, account: account)
        for _ in 0..<3 {
            let text = try await store.readSetting(key: key)
            let state = (text.flatMap { try? PlanCheckState.decoded($0) } ?? .init()).applying(choice, at: at)
            try await beforeWrite?()
            if try await store.replacePlanCheckState(state, tool: tool, account: account, expected: text) {
                return
            }
        }
        throw Conflict()
    }
}
