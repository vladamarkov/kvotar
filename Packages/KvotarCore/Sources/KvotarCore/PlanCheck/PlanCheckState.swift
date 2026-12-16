import Foundation

/// What the developer said about one account, kept with how each part ended
/// (docs/spec/stops-and-plan-check.md, "The question about work", "Not now", "Who pays"). One JSON
/// value per account in `settings`, key `plan_check.<tool>.<account key>`.
///
/// A part that ends is kept, marked ended, so the next reading cannot bring it back: a `Not now`
/// ended by another conclusion stays ended when the first conclusion returns.
public struct PlanCheckState: Sendable, Equatable, Codable {

    /// A value the developer gave, with the instant they gave it.
    public struct Given<Value: Sendable & Equatable & Codable>: Sendable, Equatable, Codable {
        public var value: Value
        /// Unix seconds.
        public var at: Int
        public var ended: Bool
        /// The plan changes already confirmed when it was given (`PlanOnRecord.Change.key`): a
        /// later reading can move a confirmation's time, never make it new. Nil in a value saved
        /// without them.
        public var knownChanges: [String]?

        public init(_ value: Value, at: Int, ended: Bool = false, knownChanges: [String]? = nil) {
            self.value = value
            self.at = at
            self.ended = ended
            self.knownChanges = knownChanges
        }
    }

    /// A monthly price the developer entered, for the plan it was entered for: the rows that fit
    /// then, and the plan's name, or the provider's word where no row did. Never used for another
    /// plan.
    public struct EnteredPrice: Sendable, Equatable, Codable {
        public var amount: String
        public var currency: String
        public var rows: [String]
        public var word: String?
        public var at: Int

        public init(amount: String, currency: String, rows: [String], word: String? = nil, at: Int) {
            self.amount = amount
            self.currency = currency
            self.rows = rows.sorted()
            self.word = word
            self.at = at
        }

        public var value: Decimal? { Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX")) }

        /// The plan on record is the one the price was entered for: the same rows and, where
        /// both have one, the same name.
        public func belongs(to record: PlanOnRecord) -> Bool {
            switch record.identity {
            case .rows(let ids)?:
                guard ids.sorted() == rows else { return false }
                if let word, let name = record.name { return word == name }
                return true
            case .unfamiliar(let w)?: return rows.isEmpty && w == word
            case nil: return false
            }
        }
    }

    /// `Not now`, for one conclusion and the latest stop it knew.
    public struct NotNow: Sendable, Equatable, Codable {
        public var conclusion: String
        public var stopRunID: Int64?
        public var at: Int
        public var ended: Bool

        public init(conclusion: String, stopRunID: Int64?, at: Int, ended: Bool = false) {
            self.conclusion = conclusion
            self.stopRunID = stopRunID
            self.at = at
            self.ended = ended
        }
    }

    /// The popover line's close mark, for the latest stop it knew.
    public struct LineClosed: Sendable, Equatable, Codable {
        public var stopRunID: Int64?
        public var at: Int
        public var ended: Bool

        public init(stopRunID: Int64?, at: Int, ended: Bool = false) {
            self.stopRunID = stopRunID
            self.at = at
            self.ended = ended
        }
    }

    public var answer: Given<WorkAnswer>?
    public var payer: Given<PlanTable.Payer>?
    /// The developer said the monthly limit is shared (true) or theirs alone (false).
    public var shared: Given<Bool>?
    public var enteredPrice: EnteredPrice?
    public var notNow: NotNow?
    public var lineClosed: LineClosed?

    public init(answer: Given<WorkAnswer>? = nil, payer: Given<PlanTable.Payer>? = nil,
                shared: Given<Bool>? = nil, enteredPrice: EnteredPrice? = nil,
                notNow: NotNow? = nil, lineClosed: LineClosed? = nil) {
        self.answer = answer
        self.payer = payer
        self.shared = shared
        self.enteredPrice = enteredPrice
        self.notNow = notNow
        self.lineClosed = lineClosed
    }

    public var isEmpty: Bool { self == PlanCheckState() }

    // MARK: Ending

    /// Ends what no longer holds at `asOf`: an answer after 30 days, or once a change was confirmed
    /// after it was given and not known to it (where it was saved with those it knew); nothing else about the plan record ends the rest.
    public func endingAnswer(asOf: Int, record: PlanOnRecord) -> PlanCheckState {
        var next = self
        if var answer, !answer.ended {
            let expired = asOf - answer.at >= PlanCheckRules.answerSeconds
            // A change it knew of never ends it; any other only if confirmed after it.
            let changed = record.settled.contains { change in
                if answer.knownChanges?.contains(change.key) == true { return false }
                return (change.confirmedAt ?? change.since + PlanCheckRules.settleSeconds) > answer.at
            }
            if expired || changed {
                answer.ended = true
                next.answer = answer
            }
        }
        return next
    }

    /// Ends, for good, a price entered before a settled change to or from a tier the table
    /// confirms: the answers' rows can stay the same while the plan changed. A first tier, and
    /// answers without one, keep it.
    public func endingPrice(record: PlanOnRecord) -> PlanCheckState {
        guard let price = enteredPrice else { return self }
        let switched = record.confirmedTierSwitches.contains {
            ($0.confirmedAt ?? $0.since) > price.at
        }
        guard switched else { return self }
        var next = self
        next.enteredPrice = nil
        return next
    }

    /// Ends a `Not now` on another conclusion, a later stop or after 30 days, and the line's close
    /// mark on a later stop or after 7 days.
    public func endingSetAsides(asOf: Int, conclusion: String,
                                lineKey: PlanCheckResult.LineKey) -> PlanCheckState {
        var next = self
        if var notNow, !notNow.ended {
            if notNow.conclusion != conclusion || Self.isLater(lineKey.stopRunID, than: notNow.stopRunID)
                || asOf - notNow.at >= PlanCheckRules.answerSeconds {
                notNow.ended = true
                next.notNow = notNow
            }
        }
        if var closed = lineClosed, !closed.ended {
            if Self.isLater(lineKey.stopRunID, than: closed.stopRunID)
                || asOf - closed.at >= PlanCheckRules.closedLineSeconds {
                closed.ended = true
                next.lineClosed = closed
            }
        }
        return next
    }

    /// A stop recorded after the one known: run ids give the order of recording.
    static func isLater(_ stop: Int64?, than known: Int64?) -> Bool {
        guard let stop else { return false }
        guard let known else { return true }
        return stop > known
    }

    /// The answer that still holds.
    public var heldAnswer: WorkAnswer? { answer.flatMap { $0.ended ? nil : $0.value } }
    public var heldNotNow: NotNow? { notNow.flatMap { $0.ended ? nil : $0 } }

    /// When the first part that can end by the clock ends.
    func nextEnding() -> Int? {
        var times: [Int] = []
        if let answer, !answer.ended { times.append(answer.at + PlanCheckRules.answerSeconds) }
        if let notNow, !notNow.ended { times.append(notNow.at + PlanCheckRules.answerSeconds) }
        if let closed = lineClosed, !closed.ended {
            times.append(closed.at + PlanCheckRules.closedLineSeconds)
        }
        return times.min()
    }

    // MARK: Stored form

    // Keys as Swift names them: a snake-case round trip turns `stopRunID` into `stopRunId` and
    // drops it.

    public func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    public static func decoded(_ text: String) throws -> PlanCheckState {
        let decoder = JSONDecoder()
        return try decoder.decode(PlanCheckState.self, from: Data(text.utf8))
    }
}
