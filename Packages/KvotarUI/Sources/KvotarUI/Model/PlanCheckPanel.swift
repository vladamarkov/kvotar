import Foundation
import KvotarCore

/// One tool's Plan check, every string already written (docs/spec/stops-and-plan-check.md, "What
/// the window shows"). `PlanCheckDisplay` builds it from one `PlanCheckResult`; the views only lay
/// it out. The heading, the chart, `Why this conclusion?` and the request take from the same
/// evidence, so their numbers cannot disagree.
public struct PlanCheckPanel: Sendable, Equatable {

    /// The tool, the plan, the account and who pays.
    public struct Identity: Sendable, Equatable {
        /// `Claude · Pro`, or the tool alone where no plan name is known.
        public let title: String
        /// The email; `Account not identified`; nil for a named account without an email.
        public let account: String?
        public let notIdentified: Bool
        /// `You pay (assumed)`; nil where nobody knows (then `payerQuestion`).
        public let payer: String?
        /// `Change`, spoken `Change to Company pays`.
        public let payerChange: String
        public let payerChangeSpoken: String
        /// `Who pays?` with `I do` and `My company`, where neither the table nor the developer says.
        public let payerQuestion: PayerQuestion?
    }

    public struct PayerQuestion: Sendable, Equatable {
        public let prompt: String
        public let developer: String
        public let company: String
    }

    /// While new requests are blocked, outside rule 6.
    public struct BlockBox: Sendable, Equatable {
        public let title: String
        public let sentence: String
    }

    /// One mark for each of 30 local days, oldest first.
    public struct DaysChart: Sendable, Equatable {
        public let marks: [Bool]
        public let range: String
        public let spoken: String
    }

    /// One week's bar: its highest usable reading inside the week, never a sum or a bound.
    public struct WeekBar: Sendable, Equatable {
        public let label: String
        /// Nil: no readings, and no bar.
        public let percent: Double?
        public let value: String
        /// `Ran out`, `Saved reset used`, `Partly covered`: written, not only coloured.
        public let notes: [String]
        public let ranOut: Bool
    }

    public enum Chart: Sendable, Equatable {
        case days(DaysChart)
        case weeks(bars: [WeekBar], spoken: String)
    }

    /// What the suggestion's button opens.
    public enum Opens: Sendable, Equatable {
        case comparison
        case request
    }

    public struct Suggestion: Sendable, Equatable {
        public let title: String
        /// At most one line; none while the block box shows.
        public let line: String?
        public let button: String
        public let opens: Opens
    }

    /// The suggestion's place, after `Never` and `Not now` are applied.
    public enum Advice: Sendable, Equatable {
        case none
        case shown(Suggestion)
        /// `Suggestion set aside.` with `Undo`; a request stays reachable by a plain link.
        case setAside(notice: String, undo: String, link: String?)
        /// No suggestion, one plain link: `Preview request` after `Never`, or `Compare plans`
        /// after an entered price ended a smaller plan (then `note` says why).
        case link(note: String?, label: String, opens: Opens)
    }

    public struct Why: Sendable, Equatable {
        public let title: String
        /// The rule that was applied.
        public let rule: String
        /// What did not fit above, from the same list, then the conclusion's own facts.
        public let facts: [String]
        /// The stops of the last 30 days, newest first, in History's words.
        public let stops: [LabeledRow]
        /// `Show all 23`, where more than ten.
        public let showAllStops: String?
        public let allStops: [LabeledRow]
        public let dated: [LabeledRow]
        public let coverage: [String]
        public let notes: [String]
        public let prices: String?
    }

    /// The popover line: the conclusion, or `Review access options` during a block.
    public struct Line: Sendable, Equatable {
        /// `Your 5-hour limit keeps running out ›`
        public let text: String
        /// The same without the arrow, for VoiceOver.
        public let spoken: String
    }

    public struct QuestionOption: Sendable, Equatable {
        public let label: String
        public let answer: WorkAnswer
    }

    public struct Question: Sendable, Equatable {
        /// The closed title.
        public let title: String
        public let prompt: String
        public let options: [QuestionOption]
        /// The answer that holds; an ended answer is none, and the question is open again.
        public let chosen: WorkAnswer?
        public let clear: String
        public let footnote: String
    }

    public let tool: Tool
    public let identity: Identity
    public let blockBox: BlockBox?
    public let heading: String
    /// At most two; one while the block box shows.
    public let sentences: [String]
    public let chart: Chart?
    public let advice: Advice
    /// Beside `Preview request` for an account not identified.
    public let adviceWarning: String?
    public let why: Why
    public let question: Question
    public let comparison: PlanCheckComparison?
    public let request: PlanCheckRequest?
    /// Changes with the conclusion: an open window announces a new one once.
    public let conclusionKey: String
    /// The latest stop's run, which `Not now` and the line's close mark are tied to.
    public let stopRunID: Int64?
    /// Where `PlanCheckLine.visible` holds at the read; nil otherwise.
    public let line: Line?
    /// The result's own `recheckAt`: past it, a panel kept after a failed read is history only.
    public let recheckAt: Date
}

/// The popover line of one tool, for the account its panel was read for.
public struct PlanCheckPopoverLine: Sendable, Equatable {
    public let tool: Tool
    public let account: AccountKey
    public let text: String
    public let spoken: String

    public init(tool: Tool, account: AccountKey, text: String, spoken: String) {
        self.tool = tool
        self.account = account
        self.text = text
        self.spoken = spoken
    }
}

/// The comparison sheet: `Compare options` or `Compare plans`.
public struct PlanCheckComparison: Sendable, Equatable {

    public struct Row: Sendable, Equatable {
        public let title: String
        public let lines: [String]
    }

    public let title: String
    /// `Pro · Current plan` and its price line.
    public let current: Row
    /// `Edit price` or `Enter your price`; nil where no plan is named.
    public let priceLink: String?
    /// `In no particular order.` under rule 7.
    public let orderNote: String?
    public let options: [Row]
    /// Always last.
    public let keep: Row
    public let foot: [String]
    public let done: String
    public let priceForm: PriceForm?

    public struct PriceForm: Sendable, Equatable {
        public let title: String
        public let field: String
        public let note: String
        public let use: String
        public let cancel: String
        /// `Use list price` (a list price exists) or `Clear price`; shown while a price is entered.
        public let clear: String
        public let error: String
        /// The plan the price is entered for: its rows, the provider's word and the settled tier.
        public let rows: [String]
        public let word: String?
        public let tier: String?
        public let currency: String
        /// The amount entered now, for the field.
        public let entered: String?
    }
}

/// The request sheet's fixed parts and the facts its message is built from. The message itself is
/// `PlanCheckDisplay.message(_:draft:)`, from these facts and the draft's choices.
public struct PlanCheckRequest: Sendable, Equatable {

    /// Everything the message may hold. A draft is tied to these: after a confirmed read, equal
    /// facts leave it alone, and different ones end it.
    public struct Facts: Sendable, Equatable {
        public let asks: [String]
        /// The ask with a used amount: the first ask rebuilt around `{amount}`; nil where none
        /// can carry one.
        public let askWithAmount: String?
        /// `Recorded by Kvotar for this account:` or the line for an account not identified.
        public let readingsHeading: String
        /// Newest first, up to six.
        public let readings: [String]
        public let notIdentified: Bool
        public let amount: Amount?
        /// The answer that holds, for `Include my answer`, and when it was given.
        public let answer: WorkAnswer?
        public let answerAt: Date?
        public let payer: PlanTable.Payer
        public let shared: Bool
        /// Shown under a monthly request whatever else is open.
        public let monthly: Bool
    }

    /// The amount: an estimate, or a typed one above the current limit.
    public struct Amount: Sendable, Equatable {
        /// `At November’s pace, …`; nil with no estimate.
        public let estimate: String?
        public let basis: String?
        /// The rounded estimate, and its button `Use $700`.
        public let suggested: Decimal?
        public let use: String?
        /// The current limit the amount must be above, in the same units.
        public let currentLimit: Decimal
        /// `$` amounts, or Codex's credits (nil).
        public let currency: String?
        public let noEstimate: String?
        public let tooLow: String
    }

    public let suggestion: String
    public let facts: Facts
}
