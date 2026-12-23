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
    /// then, the plan's name, or the provider's word where no row did, and the settled tier then
    /// (nil where none was known, and in a price stored before the tier was kept). Never used for
    /// another plan.
    public struct EnteredPrice: Sendable, Equatable, Codable {
        public var amount: String
        public var currency: String
        public var rows: [String]
        public var word: String?
        public var tier: String?
        /// Who paid when it was entered: a company's price is never the developer's. Nil in a
        /// price stored before the payer was kept.
        public var payer: PlanTable.Payer?
        public var at: Int

        public init(amount: String, currency: String, rows: [String], word: String? = nil,
                    tier: String? = nil, payer: PlanTable.Payer? = nil, at: Int) {
            self.amount = amount
            self.currency = currency
            self.rows = rows.sorted()
            self.word = word
            self.tier = tier
            self.payer = payer
            self.at = at
        }

        public var value: Decimal? { Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX")) }

        /// The plan on record is the one the price was entered for: the same rows and, where
        /// both have one, the same name and the same settled tier. The rows of Max and Ultra are
        /// the same; only the tier tells them apart. Away and back to the same tier, the price
        /// applies again.
        public func belongs(to record: PlanOnRecord, payer now: PlanTable.Payer? = nil) -> Bool {
            if let tier, let now = record.tier, tier != now { return false }
            if let payer, let now, payer != now { return false }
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

    /// Who reset one limit at one early reset, as the developer said: for this account, that
    /// event and that limit alone. It names who acted: no reading and no zero baseline comes from
    /// it, and a denial leaves the drop as read (docs/spec/plan-check-v2.md, "Early resets").
    /// Where the drop ended a Codex weekly window early, Yes makes that end pressure and No rules
    /// it out ("Weeks"); elsewhere no rescue comes from it.
    public struct ResetAnswer: Sendable, Equatable, Codable {
        public enum Value: String, Sendable, Equatable, Codable, CaseIterable {
            case confirmed
            case denied
            case notSure = "not_sure"
        }
        /// `PlanCheckLimit.key`.
        public var limit: String
        /// Unix seconds: the last reading before the reset and the first after it.
        public var before: Int
        public var resetAt: Int
        public var value: Value
        /// Unix seconds: when it was given.
        public var at: Int
        public var ended: Bool

        public init(limit: String, before: Int, resetAt: Int, value: Value, at: Int, ended: Bool = false) {
            self.limit = limit
            self.before = before
            self.resetAt = resetAt
            self.value = value
            self.at = at
            self.ended = ended
        }

        /// A Codex window's end is named by the window's last weekly reading alone: when its end
        /// was seen can change with a later poll, the window it ended cannot.
        func isFor(_ reset: LimitWeeks.EarlyReset) -> Bool {
            limit == reset.limit.key && ((before == reset.before && (resetAt == reset.at || reset.windowEnd != nil))
                || (!ended && matches(reset.windowEnd?.formerEnd)))
        }

        private func matches(_ former: LimitWeeks.FormerEnd?) -> Bool {
            before == former?.before && resetAt == former?.resetAt
        }

        static func value(in answers: [Self], limit: String, before: Int, at: Int,
                          window: Bool, former: LimitWeeks.FormerEnd?) -> Value? {
            if let current = answers.last(where: {
                !$0.ended && $0.limit == limit && $0.before == before && (window || $0.resetAt == at)
            }) { return current.value }
            guard let former else { return nil }
            return answers.last { !$0.ended && $0.limit == limit && $0.matches(former) }?.value
        }

        /// It ends when its event leaves the weeks the plan check reads.
        var endsAt: Int { resetAt + LimitWeeks.weeksRead * PlanCheckRules.weekSeconds }
    }

    public var answer: Given<WorkAnswer>?
    public var payer: Given<PlanTable.Payer>?
    /// The developer said the monthly limit is shared (true) or theirs alone (false).
    public var shared: Given<Bool>?
    public var enteredPrice: EnteredPrice?
    public var notNow: NotNow?
    public var lineClosed: LineClosed?
    /// Nil in a value saved before answers about resets existed.
    public var resetAnswers: [ResetAnswer]?
    /// The follow-up to `answer` (ruling 28 c): held only beside an answer that asks it, ended and
    /// cleared with it. Nil in a value saved before it existed.
    public var adjustments: Given<[WorkAdjustment]>?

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

    // MARK: The answer and its follow-up

    /// The answer set or cleared at `at`; the follow-up stays only beside an answer that still
    /// asks it.
    public func settingAnswer(_ value: WorkAnswer?, at: Int, knownChanges: [String]? = nil) -> PlanCheckState {
        var next = self
        next.answer = value.map { .init($0, at: at, knownChanges: knownChanges) }
        if value?.asksHowAdjusted != true { next.adjustments = nil }
        return next
    }

    /// The follow-up's answers that hold, in the list's order; empty where none do.
    public var heldAdjustments: [WorkAdjustment] {
        guard heldAnswer?.asksHowAdjusted == true, let given = adjustments, !given.ended else { return [] }
        return WorkAdjustment.allCases.filter(given.value.contains)
    }

    // MARK: Resets

    /// The developer's answer about one limit of one reset, in place of any earlier one.
    public func answeringReset(_ reset: LimitWeeks.EarlyReset, value: ResetAnswer.Value,
                               at: Int) -> PlanCheckState {
        var next = self
        var answers = (resetAnswers ?? []).filter { !$0.isFor(reset) }
        answers.append(ResetAnswer(limit: reset.limit.key, before: reset.before, resetAt: reset.at,
                                   value: value, at: at))
        next.resetAnswers = answers
        return next
    }

    /// The answer that holds for this limit of this reset.
    public func answer(for reset: LimitWeeks.EarlyReset) -> ResetAnswer.Value? {
        ResetAnswer.value(in: resetAnswers ?? [], limit: reset.limit.key, before: reset.before,
                          at: reset.at, window: reset.windowEnd != nil, former: reset.windowEnd?.formerEnd)
    }

    /// Ends each answer whose event has left the weeks read.
    public func endingResetAnswers(asOf: Int) -> PlanCheckState {
        guard let answers = resetAnswers else { return self }
        var next = self
        next.resetAnswers = answers.map { answer in
            var answer = answer
            if !answer.ended, asOf >= answer.endsAt { answer.ended = true }
            return answer
        }
        return next
    }

    /// Codex: ends each answer whose event lies before `start`, the oldest window read. An answer
    /// lasts while its window is shown, however old, and no longer.
    public func endingResetAnswers(before start: Int) -> PlanCheckState {
        guard let answers = resetAnswers else { return self }
        var next = self
        next.resetAnswers = answers.map { answer in
            var answer = answer
            if !answer.ended, answer.before < start { answer.ended = true }
            return answer
        }
        return next
    }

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
                // The follow-up ends with the answer it follows.
                next.adjustments?.ended = true
            }
        }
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
        times += (resetAnswers ?? []).filter { !$0.ended }.map(\.endsAt)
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
