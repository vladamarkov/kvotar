import Foundation
import KvotarCore

/// One tool's Plan check, every string already written (docs/spec/stops-and-plan-check.md, "What
/// the window shows"). `PlanCheckDisplay` builds it from one `PlanCheckResult`; the views only lay
/// it out. The heading, the chart, `How Kvotar decided this` and the request take from the same
/// evidence, so their numbers cannot disagree.
public struct PlanCheckPanel: Sendable, Equatable {

    /// The tool, the plan, the account and who pays.
    public struct Identity: Sendable, Equatable {
        /// `Claude · Pro`, or the tool alone where no plan name is known.
        public let title: String
        /// The Overview card's title: `Claude · Pro` on one confirmed plan row, else the tool
        /// alone; which plans it may be is said in the tab only.
        public var cardTitle: String = ""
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
        public let payerChoice: PayerChoice
    }

    /// `Who pays?` with both answers always visible, the one that holds chosen (docs/spec/
    /// plan-check-v2.md, "Who can act": payer visible and editable for each account).
    public struct PayerChoice: Sendable, Equatable {
        public struct Option: Sendable, Equatable {
            public let label: String
            public let payer: PlanTable.Payer
        }
        public let prompt: String
        public let options: [Option]
        /// Nil where nobody knows yet.
        public let chosen: PlanTable.Payer?
        /// `Assumed from plan` beside the prompt while the choice is a guess; nil once said.
        public let assumed: String?
        /// The info button's explanation: why the choice matters, what it doesn't do.
        public let help: Help
    }

    /// An explanation opened from an info button: a title and its paragraphs.
    public struct Help: Sendable, Equatable {
        public let title: String
        public let paragraphs: [String]
        /// The button's spoken label.
        public let button: String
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
        /// `Raised marks show days when a block began`, said once.
        public let caption: String
    }

    /// One limit the account reports, quiet model limits included (docs/spec/plan-check-v2.md,
    /// "The user journey" 3): its window, busiest reading, how often it filled out of how many
    /// weeks, and a bar for each of the eight assessed weeks with the open week apart.
    public struct LimitRow: Sendable, Equatable {
        public let limit: PlanCheckLimit
        /// `Weekly`, `5-hour`, `Fable weekly`.
        public let name: String
        /// The row's heading: `5-hour limit`, `Fable weekly limit`, `Monthly limit · weekly peaks`.
        public let title: String
        /// `7-day window`: spoken only, the title already says the window.
        public let window: String
        /// `Highest single reading · 84% · week ending Dec 9`; nil with no figure in the eight weeks.
        public let busiest: String?
        /// `Reached 100% in 2 of 6 weeks with readings.`, with the weeks that had none.
        public let filled: String
        /// `3 weeks partly covered.`; nil where none was.
        public let coverage: String?
        /// The eight assessed weeks, oldest first; a missing week keeps its place.
        public let bars: [Bar]
        public let open: Bar?
        /// The oldest weeks with no figure, drawn as small dashes under one caption: `No weekly
        /// readings for these 6 weeks`; 0 and nil where fewer than two lead.
        public let leadingGaps: Int
        public let gapCaption: String?
        /// `Lighter bars are earlier readings.`, where one is.
        public let key: String?
        /// `Higher figures count use before and after a reset.`, where a bar's figure does.
        public let resetNote: String?
        /// The group's short label: the limit and its lines, not its weeks, which are labelled
        /// one by one.
        public let spoken: String

        public func bar(_ period: LimitWeeks.Week) -> Bar? {
            open?.period == period ? open : bars.first { $0.period == period }
        }
    }

    /// One limit in one week. A week with no figure has no bar and can't be opened.
    public struct Bar: Sendable, Equatable {
        public let period: LimitWeeks.Week
        /// `Dec 9` (the week's last day) or `This week`.
        public let label: String
        public let percent: Double?
        /// Above the bar: `84%`, `≥95%`, or nothing for a missing week.
        public let short: String
        /// Spoken and under the chart: `Week to Dec 9: 84%, ran out`, `not reported`.
        public let spoken: String
        /// From an older reading: drawn lighter.
        public let earlier: Bool
        public let ranOut: Bool
        /// Nil for a week with no figure: only real weeks can be opened.
        public let detail: WeekDetail?
        /// The hover card of a bar marked `*`: how its reading was matched to this account.
        public var card: String? = nil
    }

    /// What selecting a week shows: its readings, resets, closures and coverage.
    public struct WeekDetail: Sendable, Equatable {
        /// `Weekly · week to Dec 9`, `Weekly · this week`.
        public let title: String
        public let lines: [String]
        public let resets: [ResetRow]
    }

    /// One early reset of the selected limit, and the question about it where one is asked.
    public struct ResetRow: Sendable, Equatable {
        public struct Option: Sendable, Equatable {
            public let label: String
            public let value: PlanCheckState.ResetAnswer.Value
        }
        public let text: String
        /// `Did you use a saved reset?`; nil where the provider's count already says.
        public let question: String?
        public let options: [Option]
        public let chosen: PlanCheckState.ResetAnswer.Value?
        /// What the answer is saved for.
        public let reset: LimitWeeks.EarlyReset
    }

    /// One symbol of the key above the rows, only where a bar uses it.
    public struct LegendItem: Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case earlier, ranOut, atLeast }
        public let kind: Kind
        public let text: String

        /// Its hover card (ruling 26 f).
        public var card: String {
            switch kind {
            case .earlier: return "A reading Kvotar found from before it began recording this account, drawn lighter."
            case .ranOut: return "The limit reached 100% that week, and it counts toward how often it ran out."
            case .atLeast: return "Use is counted before and after a reset, so the week needed at least this much of one allowance."
            }
        }
    }

    /// One limit's latest reading, for the overview card: its bar and figure.
    public struct Latest: Sendable, Equatable {
        public let limit: PlanCheckLimit
        /// `Fable weekly limit`.
        public let title: String
        public let percent: Double
        /// `45%`.
        public let value: String
        /// `Last read Mar 8` for a reading from before the account's latest read; nil for one
        /// read now.
        public var when: String? = nil
        public let spoken: String
    }

    /// What the plan costs a month: the price entered, or the list price.
    public struct Monthly: Sendable, Equatable {
        public let amount: Decimal
        public let currency: String
        public let entered: Bool
    }

    public enum Chart: Sendable, Equatable {
        case days(DaysChart)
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

    /// The suggestion's place, after `Never` and the heading are applied. Under a `Keep …`
    /// heading there is no suggestion: Compare plans is the one prominent button, with at most a
    /// quiet `Write to your admin` link or the smaller plan's price note beside it.
    public enum Advice: Sendable, Equatable {
        case none
        case shown(Suggestion)
        /// No suggestion, one plain link: `Write to your admin` after `Never` or under a Keep
        /// heading, or `Compare plans` after an entered price ended a smaller plan (then `note`
        /// says why).
        case link(note: String?, label: String, opens: Opens)
        /// Under a Keep heading, why the smaller plan is not suggested (`At your price, … would
        /// not cost less.`), above the prominent Compare plans.
        case note(String)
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

    /// The popover's plan row: the recommendation, or `Review access options` during a block.
    public struct Line: Sendable, Equatable {
        /// `Keep Max`, `Consider upgrading`, `Review access options`
        public let text: String
        public let spoken: String
        /// The warning triangle during a block; no icon otherwise (ruling 34).
        public var icon: PlanCheckPopoverRow.Icon? = nil
    }

    public struct QuestionOption: Sendable, Equatable {
        public let label: String
        public let answer: WorkAnswer
    }

    /// One way of adjusting work (ruling 28 c): the follow-up and the request offer the same list.
    public struct AdjustmentOption: Sendable, Equatable {
        public let label: String
        public let adjustment: WorkAdjustment
    }

    /// "How did you adjust your work?", shown only after Once, A few times or Often.
    public struct FollowUp: Sendable, Equatable {
        public let title: String
        public let hint: String
        public let options: [AdjustmentOption]
        /// In list order.
        public let chosen: [WorkAdjustment]
        /// Under the choices: which of them count as lost work (ruling 33 b).
        public let rule: String
    }

    public struct Question: Sendable, Equatable {
        /// The closed title.
        public let title: String
        public let prompt: String
        /// `In the last 30 days · Optional`: the time the answer is read as covering, and that it is
        /// optional, shown before one is given.
        public let span: String
        /// `Saved on this Mac`, with `footnote` behind it before an answer.
        public let saved: String
        /// `Select again to clear`, once an answer holds.
        public let clearHint: String
        public let options: [QuestionOption]
        /// The prompt and its span, spoken as one.
        public var spoken: String { "\(prompt) \(span)" }
        /// The answer that holds; an ended answer is none, and the question is open again.
        public let chosen: WorkAnswer?
        public let clear: String
        public let footnote: String
        /// Under the answers, the rule for the answer held (ruling 33 a): before any answer `Your
        /// answer changes what Kvotar recommends.`; after one, e.g. `Once isn’t enough to suggest a
        /// larger plan.` A reason line under the heading still says what the answer did.
        public var effect: String = ""
        /// Nil until an answer that asks it holds.
        public var followUp: FollowUp? = nil
    }

    public let tool: Tool
    public let identity: Identity
    public let blockBox: BlockBox?
    /// The big heading and what goes with it (ruling 28): the same on the Overview card and in the
    /// popover line.
    public let recommendation: Recommendation
    /// The finding: the first reason line under the recommendation, or above it while access is
    /// blocked.
    public let heading: String
    /// At most two; one while the block box shows.
    public let sentences: [String]
    /// The dates the conclusion rests on: `Based on readings in 6 of the 8 weeks from Oct 22 to
    /// Dec 16.`; nil where the sentences already name them.
    public let basis: String?
    /// Ruling 13, said once beside the result: `Assumes you were on Claude Max the whole time.`
    public let assumes: String?
    /// `Compare plans`, for every account with readings, where the suggestion's own button doesn't
    /// already open it.
    public let compare: String?
    /// The advice that goes with Compare plans, set apart from the evidence and shown beside its
    /// button: `If limits delayed your work, try a larger allowance in Compare plans.`
    public let compareLead: String?
    /// `Limits and weeks`.
    public let limitsTitle: String
    /// The deciding limit first, then the rest in the record's order.
    public let limits: [LimitRow]
    /// Under `Limits and weeks`, once for the window: how older readings were matched to this
    /// account, where some were not by their own login.
    public let limitsNote: String?
    /// The key above the rows, only for symbols a bar uses.
    public let legend: [LegendItem]
    /// `Select a week for details`, where a week can be opened.
    public let selectHint: String?
    /// `Week ending`, above the bars' dates.
    public let datesCaption: String
    /// Each limit's latest reading this week, for the overview card.
    public let latest: [Latest]
    /// What the plan costs a month, where a price is known and the developer pays.
    public let monthly: Monthly?
    /// `Review Claude ›`: the overview card's button to this tab.
    public let review: String
    public let chart: Chart?
    public let advice: Advice
    /// Beside `Write to your admin` for an account not identified.
    public let adviceWarning: String?
    public let why: Why
    public let question: Question
    /// The suggestion's options: credits, a larger or smaller plan, waiting for the reset; shown in
    /// Compare plans under `Other options`.
    public let comparison: PlanCheckComparison?
    /// What Compare plans is built from: this account's record and the plan table.
    public let plans: PlanCheckPlans
    /// What the developer pays for the plan on record, where a plan is named.
    public let priceForm: PlanCheckComparison.PriceForm?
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

/// The recommendation in one tool's popover plan row, for the account its panel was read for.
public struct PlanCheckPopoverLine: Sendable, Equatable {
    public let tool: Tool
    public let account: AccountKey
    public let text: String
    public let spoken: String
    /// The warning triangle during a block; no icon otherwise.
    public let icon: PlanCheckPopoverRow.Icon?
    /// Under a `Consider …` heading, the first reason line the tab shows (ruling 37); nil otherwise.
    public let reason: String?

    public init(tool: Tool, account: AccountKey, text: String, spoken: String,
                icon: PlanCheckPopoverRow.Icon? = nil, reason: String? = nil) {
        self.tool = tool
        self.account = account
        self.text = text
        self.spoken = spoken
        self.icon = icon
        self.reason = reason
    }
}

/// The popover's plan row (rulings 32 and 37), one button for the whole row, below the limits:
/// with advice, the advice is the title, under a `Consider …` heading one reason line, and the plan
/// moves to a badge beside the quota title; without, the plan alone on one line. `Plan Check ›` is
/// the destination at the right, never a button of its own.
public struct PlanCheckPopoverRow: Sendable, Equatable {
    /// The row's one icon (ruling 34): the warning triangle while access is blocked. Every other
    /// advice has none, its title in the primary text colour.
    public enum Icon: Sendable, Equatable { case blocked }

    /// `Keep Max for now`, or `Claude · Max` without advice.
    public let title: String
    /// Under a `Consider …` heading only: the first reason line the tab shows. One line drawn; the
    /// full text is in the spoken value and the tooltip.
    public let reason: String?
    /// `Max`, beside the quota title while the row gives advice; nil without advice or a plan.
    public let badge: String?
    /// The warning triangle during a block; nil otherwise.
    public let icon: Icon?
    /// `Plan Check ›`.
    public let destination: String
    /// `Open Plan Check`.
    public let accessibilityLabel: String
    /// The advice, the reason where shown, then the plan:
    /// `Consider upgrading, Fable ran out in 2 of the last 4 weeks, Claude · Max`.
    public let accessibilityValue: String
    /// The spoken hint.
    public let help: String
    /// The tooltip: the reason in full where shown, then the hint.
    public let tooltip: String
    /// Whether there is advice to show: the card, rather than the quiet row.
    public let hasAdvice: Bool
}

/// The comparison sheet: `Compare plans`.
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
        /// Who pays now: the price is saved for this payer only.
        public let payer: PlanTable.Payer
        /// The amount entered now, for the field.
        public let entered: String?

        /// The same plan and payer: a form read again for them may keep what was typed.
        func samePlan(as other: PriceForm) -> Bool {
            (rows, word, tier, currency, payer) == (other.rows, other.word, other.tier, other.currency, other.payer)
        }
    }
}

/// The request sheet's fixed parts and the facts its message is built from. The message itself is
/// `PlanCheckDisplay.message(_:draft:)`, from these facts and the draft's choices.
public struct PlanCheckRequest: Sendable, Equatable {

    /// Everything the message may hold. A draft is tied to these: after a confirmed read, equal
    /// facts leave it alone, and different ones end it.
    public struct Facts: Sendable, Equatable {
        /// The message reads like a person's (ruling 26 g): `Hi,`, then what happened in plain
        /// numbers (while the readings are included), the asks, and `Thanks!`.
        public var greeting = "Hi,"
        /// `My Claude weekly limit ran out in 2 of the last 4 weeks, most recently on Mar 19.`;
        /// nil where nothing counted supports one.
        public var happened: String?
        public var thanks = "Thanks!"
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
        /// The follow-up's answers that hold, in list order: the request starts from them.
        public var adjustments: [WorkAdjustment] = []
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
    /// A neutral question for a company account with no evidence for an ask: offered as a link
    /// only, never as a suggestion.
    public let neutral: Bool
}
