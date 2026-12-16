import Foundation
import KvotarCore

// The suggestion, the comparison and the request (docs/spec/stops-and-plan-check.md, "The
// suggestion when the developer pays", "The suggestion when a company pays"). The ask comes first
// and stands alone; readings follow only while their box is ticked, and only this conclusion's.

/// The request being written: in memory only, never stored. All work boxes start off at each new
/// preview; the readings box starts ticked, except for an account not identified.
public struct PlanCheckDraft: Sendable, Equatable {
    public var includeReadings: Bool
    public var includeAnswer = false
    public var putWorkOff = false
    public var switchedTools = false
    public var switchedModels = false
    /// An amount the developer added with `Use`; the only figure the ask may hold.
    public var usedAmount: Decimal?
    /// The amount field's text.
    public var amountText = ""

    public init(facts: PlanCheckRequest.Facts) {
        includeReadings = !facts.notIdentified
    }
}

extension PlanCheckDisplay {

    // MARK: The suggestion when the developer compares

    static func suggestion(_ p: Parts) -> PlanCheckPanel.Suggestion? {
        guard case .compare(let comparison) = p.result.action else { return nil }
        let blocked = p.showsBlockBox
        func make(_ title: String, _ line: String?) -> PlanCheckPanel.Suggestion {
            let isRoom: Bool
            if case .roomToSpare = p.result.conclusion { isRoom = true } else { isRoom = false }
            return .init(title: title, line: blocked ? nil : line,
                         button: isRoom ? comparePlans : compareOptions, opens: .comparison)
        }
        let current = p.planName ?? "your plan"
        let larger = comparison.options.lazy.compactMap { option -> (PlanCheckResult.PlanChoice, [String], String?)? in
            if case .larger(let choice, let stated, let ifOn) = option { return (choice, stated, ifOn) }
            return nil
        }.first
        let hasCredits = comparison.options.contains(.credits)
        let creditsLine =
            "Credits let you pay for extra usage when your 5-hour limit runs out, without raising your monthly subscription."

        switch p.result.conclusion {
        case .weeklyKeepsRunningOut, .fiveHourKeepsRunningOut:
            let isWeekly: Bool
            if case .weeklyKeepsRunningOut = p.result.conclusion { isWeekly = true } else { isWeekly = false }
            if let spend = comparison.spend, let difference = spend.difference,
               let name = p.rowName(spend.largerRowID), p.result.plan.row != nil {
                return make("Compare your credit spend with \(name).",
                            "You have spent \(money(spend.amount, currency: spend.currency)) on credits this month; \(name) lists at \(money(difference, currency: spend.currency)) more than \(current).")
            }
            // A larger plan only if the developer is on a given one: the same condition as the
            // request, for a seat as for Max or Ultra, and never a price.
            if let larger, let ifOn = larger.2 {
                let which = "\(p.rowName(ifOn) ?? "Max") or \(p.rowName(larger.0.rowID) ?? "Ultra")"
                return make("Compare your options.", "Kvotar can’t tell whether you have \(which).")
            }
            if isWeekly {
                if let larger, let name = p.rowName(larger.0.rowID) {
                    let title = comparison.stronger ? "Consider a larger plan." : "A larger plan could help."
                    let line = larger.1.contains("weekly")
                        ? "\(name) has a larger weekly limit than \(current)." : "\(name) includes more usage."
                    return make(title, line)
                }
                if hasCredits {
                    return make("Consider \(creditsWord(p.tool)) for busy weeks.",
                                "Credits let you pay for extra usage after the weekly limit runs out.")
                }
                return make("Compare your options.", nil)
            }
            if hasCredits {
                return make(larger == nil ? "Consider \(creditsWord(p.tool)) for busy hours."
                            : "Consider \(creditsWord(p.tool)) instead of upgrading.", creditsLine)
            }
            return make("Compare your options.", nil)
        case .modelKeepsRunningOut(let model, _):
            if comparison.options.contains(.otherModel(model)) {
                return make("Use another model when \(model) fills up.", nil)
            }
            return make("Compare your options for \(model).", nil)
        case .blocking:
            var names: [String] = []
            for option in comparison.options {
                switch option {
                case .credits: names.append("credits")
                case .larger: names.append("a larger plan")
                case .waitForReset: names.append("waiting for the reset")
                default: break
                }
            }
            guard let first = names.first else { return make("Compare your options.", nil) }
            names[0] = first.prefix(1).uppercased() + first.dropFirst()
            let line = names.count > 2
                ? names.dropLast().joined(separator: ", ") + ", or " + names.last! + "."
                : names.joined(separator: " or ") + "."
            return make("Compare your options.", line)
        case .tightForYou:
            return make("Check which limit fills up next time.", "Your answer tells us limits affected your work.")
        case .roomToSpare:
            guard let smaller = comparison.options.lazy.compactMap({ option -> (PlanCheckResult.PlanChoice, Decimal?)? in
                if case .smaller(let choice, let difference) = option { return (choice, difference) }
                return nil
            }).first, let name = p.rowName(smaller.0.rowID) else { return nil }
            let title = smaller.1.map {
                "\(name) costs \(money($0, currency: smaller.0.price?.currency)) less per month than \(current)."
            } ?? "Compare your plan with \(name)."
            return make(title, "Smaller limits. Your current percentages cannot predict whether these will be enough.")
        default:
            return nil
        }
    }

    // MARK: The comparison

    static func comparison(_ p: Parts) -> PlanCheckComparison? {
        var options: [PlanCheckResult.Option]
        var ranked = true
        var spend: PlanCheckResult.Spend?
        var notCheaper: PlanTable.Row?
        let isRoom: Bool
        switch p.result.action {
        case .compare(let c):
            options = c.options
            ranked = c.ranked
            spend = c.spend
            if case .roomToSpare = p.result.conclusion { isRoom = true } else { isRoom = false }
        case .none(.smallerNotCheaperAtYourPrice?):
            guard let id = p.result.plan.row?.smaller.planId, let row = p.context.table?.row(id) else { return nil }
            options = []
            notCheaper = row
            isRoom = true
        default:
            return nil
        }
        let record = p.result.plan
        let entered = p.result.state.enteredPrice.flatMap { $0.belongs(to: record) ? $0 : nil }
        let currentName = p.planName
        var currentLines: [String] = []
        if let entered, let value = entered.value {
            currentLines.append("\(money(value, currency: entered.currency)) a month, your price")
        } else if let price = record.price, let value = price.value {
            currentLines.append("\(money(value, currency: price.currency)) a month, list price")
        } else {
            currentLines.append("Price not known")
        }
        var rows: [PlanCheckComparison.Row] = []
        if !ranked {
            rows.append(.init(title: "Check the limits next time",
                              lines: ["See which one is at 100% when work has to wait."]))
        }
        if let row = notCheaper {
            var title = row.name ?? "A smaller plan"
            if let price = row.price, let value = price.value {
                title += " · \(money(value, currency: price.currency)) a month, list price"
            }
            rows.append(.init(title: title, lines: ["Smaller limits. Your current percentages cannot predict whether these will be enough."]))
        }
        let figure = p.evidence.monthly.creditsThisMonth ?? p.evidence.monthly.creditFigures.last
        for option in options {
            switch option {
            case .keep:
                continue
            case .larger(let choice, let stated, let ifOn):
                let name = p.rowName(choice.rowID) ?? "A larger plan"
                if ifOn != nil {
                    rows.append(.init(title: "A larger plan",
                                      lines: ["If you have \(p.rowName(ifOn) ?? "Max"), \(name) includes more usage."]))
                    continue
                }
                var title = name
                if let price = choice.price, let value = price.value {
                    if entered != nil {
                        title += " · \(money(value, currency: price.currency)) a month, list price"
                    } else if let mine = record.price, let list = mine.value, mine.currency == price.currency {
                        let difference = value - list
                        title += " · \(money(abs(difference), currency: price.currency)) \(difference >= 0 ? "more" : "less") per month"
                    }
                }
                var lines = [stated.contains("weekly") || stated.contains("five_hour")
                    ? "\(name) has a larger \(stated.contains("weekly") ? "weekly" : "5-hour") limit than \(currentName ?? "your plan")."
                    : "\(name) includes more usage."]
                lines.append("The fee applies in quiet months too.")
                rows.append(.init(title: title, lines: lines))
            case .smaller(let choice, let difference):
                let name = p.rowName(choice.rowID) ?? "A smaller plan"
                var title = name
                if let difference {
                    title += " · \(money(difference, currency: choice.price?.currency)) less per month"
                } else if let price = choice.price, let value = price.value {
                    title += " · \(money(value, currency: price.currency)) a month, list price"
                }
                rows.append(.init(title: title, lines: ["Smaller limits. Your current percentages cannot predict whether these will be enough."]))
            case .credits:
                var lines = ["Pay for extra usage after a limit runs out."]
                if let figure {
                    lines.append("Credit spend reported on \(p.day(figure.at)) was \(money(figure.amount, currency: figure.currency)).")
                }
                if spend?.difference != nil { lines.append("Extra usage may still cost more.") }
                rows.append(.init(title: p.tool == .claude ? "Usage credits" : "Credits", lines: lines))
            case .otherModel:
                rows.append(.init(title: "Another model", lines: ["Your other limits still had room."]))
            case .waitForReset(let at):
                // The limit whose reset this is; with none known, no name is guessed.
                let line = p.result.block?.returnsWith.map {
                    "The \(limitName($0)) limit’s scheduled reset is \(p.dateTime(at))."
                } ?? "The scheduled reset is \(p.dateTime(at))."
                rows.append(.init(title: "Wait for the reset", lines: [line]))
            }
        }
        let keep = PlanCheckComparison.Row(
            title: currentName.map { "Keep \($0)" } ?? "Keep my current plan",
            lines: [isRoom ? "Keeps the extra room for busier weeks." : "No change."])
        var foot: [String] = []
        if let stamp = p.result.table, let checked = longDay(stamp.checked) {
            foot.append("List prices in US dollars, read \(checked).")
        }
        foot.append("You change plans in your \(p.tool == .claude ? "Claude" : "ChatGPT") account, not in Kvotar.")

        var form: PlanCheckComparison.PriceForm?
        if let name = currentName, let identity = record.identity {
            var ids: [String] = []
            var word = record.name
            switch identity {
            case .rows(let r): ids = r
            case .unfamiliar(let w): word = w
            }
            form = .init(title: "What do you pay for \(name)?", field: "Monthly price in US dollars",
                         note: "Other plans will show list prices, without a difference.",
                         use: "Use my price", cancel: "Cancel",
                         clear: record.price == nil ? "Clear price" : "Use list price",
                         error: "Enter an amount above 0.", rows: ids, word: word, tier: record.tier,
                         currency: "USD",
                         entered: entered?.amount)
        }
        return .init(title: isRoom ? comparePlans : compareOptions,
                     current: .init(title: "\(currentName ?? "Your plan") · Current plan", lines: currentLines),
                     priceLink: form == nil ? nil : (entered == nil ? "Enter your price" : "Edit price"),
                     orderNote: ranked ? nil : "In no particular order.",
                     options: rows, keep: keep, foot: foot, done: "Done", priceForm: form)
    }

    // MARK: The request

    static func request(_ p: Parts) -> PlanCheckRequest? {
        guard case .request(let r) = p.result.action, let first = r.asks.first else { return nil }
        let tool = p.toolName
        var asks: [String] = []
        var askWithAmount: String?
        for (i, ask) in r.asks.enumerated() {
            switch ask {
            case .whatStoppedAccess:
                asks.append("Hi, could you check what stopped new \(tool) requests on my account?")
            case .higherMonthlyLimit:
                asks.append("Hi, could you raise the monthly limit on \(tool)?")
                if i == 0 { askWithAmount = "Hi, could you raise the monthly limit on \(tool) to {amount}?" }
            case .whichMonthlyLimitApplies:
                asks.append("Hi, could you check which monthly limit on \(tool) applies to me, and whether it can be raised?")
            case .largerSeat(let rowID, let ifOn):
                let seat = p.rowName(rowID) ?? "a larger seat"
                let on = p.rowName(ifOn).map { ", if I’m on \($0)" } ?? ""
                asks.append("Hi, could we look at \(seat) for my \(tool) account\(on)?")
            case .compareLargerPlanWithCredits:
                asks.append("Hi, could we compare a larger plan with \(creditsWord(p.tool)) for my \(tool) account?")
            case .creditLimit:
                asks.append(i == 0 ? "Hi, could you check whether the credit limit on my \(tool) account can be raised?"
                            : "Could you also check whether the credit limit can be raised?")
            case .creditsForBusyHours:
                asks.append("Hi, could we look at \(creditsWord(p.tool)) for busy hours in \(tool)?")
            case .modelOptions(let model):
                asks.append("Hi, which options would give me more \(model) usage?")
            case .whichCreditLimitApplies:
                asks.append("Hi, which credit limit on \(tool) applies to me, and could it be raised?")
            case .optionsUntilReset:
                asks.append("Hi, what options do I have while new \(tool) requests are blocked?")
            case .whichLimitsApply:
                asks.append("Hi, could you check which usage limits apply to my account, and what options there are?")
            }
        }
        let suggestion: String
        switch first {
        case .whatStoppedAccess: suggestion = "Ask what stopped access."
        case .higherMonthlyLimit: suggestion = "Ask for a higher monthly limit."
        case .whichMonthlyLimitApplies: suggestion = "Ask which limit applies to you."
        case .largerSeat: suggestion = "Ask about a larger seat."
        case .compareLargerPlanWithCredits: suggestion = "Ask about a larger plan or credits."
        case .creditLimit, .whichCreditLimitApplies: suggestion = "Ask whether the credit limit can be raised."
        case .creditsForBusyHours: suggestion = "Ask about \(creditsWord(p.tool))."
        case .modelOptions(let model): suggestion = "Ask about more \(model) usage."
        case .optionsUntilReset: suggestion = "Ask what options you have while blocked."
        case .whichLimitsApply: suggestion = "Ask which limits apply."
        }
        let monthly = r.asks.contains(.higherMonthlyLimit) || r.asks.contains(.whichMonthlyLimitApplies)
        let given = p.result.state.answer.flatMap { $0.ended ? nil : $0 }
        let facts = PlanCheckRequest.Facts(
            asks: asks, askWithAmount: askWithAmount,
            readingsHeading: p.context.identified ? "Recorded by Kvotar for this account:"
                : "Recorded by Kvotar. \(tool) didn’t say whose readings these are, so they may cover more than one account.",
            readings: readings(p), notIdentified: !p.context.identified,
            amount: amount(p, r), answer: given?.value,
            answerAt: given.map { Date(timeIntervalSince1970: TimeInterval($0.at)) },
            payer: p.result.payer.value, shared: p.result.state.shared?.value == true,
            monthly: monthly)
        return .init(suggestion: suggestion, facts: facts)
    }

    /// Up to six lines, newest first, from this conclusion only. A closing known only from a flag
    /// or a goal carries no time of its own and is left out.
    static func readings(_ p: Parts) -> [String] {
        var lines: [(Int, String)] = []
        var fixed: [String] = []
        /// `about` picks the limit this request is about from a closing's cause, before any other
        /// full limit the row would name.
        func closingLines(_ closings: [StopReader.Closing], about: (StopReader.Limit) -> Bool = { _ in false }) {
            for closing in closings where !closing.cause.isEmpty {
                let t = p.dateTime(closing.startAt)
                if let limit = closing.readCause.first(where: about) ?? closing.named {
                    lines.append((closing.startAt, "\(t): the \(stopLimitName(limit)) limit read 100%."))
                }
                if closing.alreadyUnderWay {
                    lines.append((closing.startAt, "\(t): access was already closed."))
                } else if case .known(let seconds) = closing.length {
                    lines.append((closing.startAt, "\(t): access closed, for about \(Fmt.span(seconds: seconds))."))
                } else {
                    lines.append((closing.startAt, "\(t): access closed."))
                }
            }
        }
        switch p.result.conclusion {
        case .stoppedWithCreditsLeft:
            if let left = p.evidence.creditsLeft {
                let proof = left.proof == .monthlyRoom ? "The monthly meter was below its limit."
                    : "There was a credit balance."
                lines.append((left.at, "\(p.day(left.at)): new requests were blocked. \(proof)"))
            }
        case .monthlyKeepsRunningOut:
            for month in p.evidence.monthly.inARow ?? [] {
                if let at = month.reachedAt { lines.append((at, "\(monthName(at)): the monthly limit was reached.")) }
            }
        case .weeklyKeepsRunningOut:
            closingLines(p.weeklyClosings, about: \.isSevenDay)
            let start = p.weeklyRecent.last?.week.start ?? 0
            // Run-outs that went on with credits close nothing: their own first reading at 100%.
            let closed = p.weeklyClosings.map(\.startAt)
            for at in p.weekly?.runOuts ?? [] where at >= start
                && !closed.contains(where: { abs($0 - at) <= Int(QuotaSnapshot.resetJitterTolerance) }) {
                lines.append((at, "\(p.dateTime(at)): the weekly limit read 100%."))
            }
            for reset in p.evidence.weeks.earlyResets where reset.limit.isAccount && reset.limit.isWeekly
                && reset.rescue == .proven && reset.at >= start {
                lines.append((reset.at, "\(p.day(reset.at)): a saved reset was used."))
            }
        case .fiveHourKeepsRunningOut:
            closingLines(p.fiveHourClosings, about: \.isFiveHour)
        case .modelKeepsRunningOut(let model, _):
            for at in p.modelRunOutDates(model) {
                lines.append((at, "\(p.dateTime(at)): the \(model) weekly limit read 100%."))
            }
        case .blocking:
            if let block = p.result.block {
                closingLines(p.evidence.closings.filter { $0.startAt == block.since })
                if block.creditMeterFull, let seen = block.creditCapSeenAt {
                    lines.append((seen, "\(p.day(seen)): the credit meter was at its limit."))
                }
            }
        default:
            break
        }
        // The reset only where its limit is the one this request is about.
        if let block = p.result.block, block.returnsAt != nil, let owner = block.returnsWith {
            let related: Bool
            switch p.result.conclusion {
            case .blocking: related = true
            case .weeklyKeepsRunningOut: related = owner.isAccount && owner.isWeekly
            case .fiveHourKeepsRunningOut: related = owner.isFiveHour
            case .monthlyKeepsRunningOut: related = owner.isMonthly
            default: related = false
            }
            if related { fixed.append(p.resetSentence) }
        }
        let dated = lines.sorted { $0.0 > $1.0 }.map(\.1)
        return Array((fixed + dated).prefix(6))
    }

    static func amount(_ p: Parts, _ r: PlanCheckResult.Request) -> PlanCheckRequest.Amount? {
        guard r.asks.first == .higherMonthlyLimit else { return nil }
        if let amount = r.amount {
            let currency = amount.currency
            let value = Decimal(amount.value)
            let pace = Decimal(amount.basis.pace)
            let month = monthName(amount.basis.readingAt)
            let figure = { (d: Decimal) in currency == nil ? credits(NSDecimalNumber(decimal: d).doubleValue) : money(d, currency: currency) }
            let paceText = figure(roundedDown(pace))
            return .init(
                estimate: "At \(month)’s pace, a full month would be about \(paceText). Rounded up to \(figure(value)).",
                basis: "From \(figure(roundedDown(Decimal(amount.basis.used)))) on \(p.cycleDay(amount.basis.readingAt)), day \(Int(amount.basis.elapsedDays.rounded(.down)) + 1) of \(Int(amount.basis.daysInMonth)). Actual use may differ.",
                suggested: value, use: "Use \(figure(value))",
                currentLimit: Decimal(amount.currentLimit), currency: currency, noEstimate: nil,
                tooLow: "Enter more than \(figure(Decimal(amount.currentLimit))).")
        }
        switch r.noAmount {
        case .growthNotSeen?, .notAboveLimit?:
            guard let meter = p.evidence.monthlyMeter else { return nil }
            let cap = meter.currency == nil
                ? Decimal(meter.cap) : Decimal(meter.cap / pow(10, Double(meter.exponent ?? 2)))
            let figure = { (d: Decimal) in meter.currency == nil ? credits(NSDecimalNumber(decimal: d).doubleValue) : money(d, currency: meter.currency) }
            return .init(estimate: nil, basis: nil, suggested: nil, use: nil, currentLimit: cap,
                         currency: meter.currency,
                         noEstimate: "Kvotar has no amount to suggest. You can enter one above \(figure(cap)).",
                         tooLow: "Enter more than \(figure(cap)).")
        default:
            // Shared, units not sent, or no current limit to compare with: no amount control.
            return nil
        }
    }

    static func roundedDown(_ value: Decimal) -> Decimal {
        var v = value
        var out = Decimal()
        NSDecimalRound(&out, &v, 0, .down)
        return out
    }

    /// A typed amount, the whole field: digits, or digits grouped by commas in threes; for money,
    /// then at most two decimals after a point. Nil for anything else, so `2300,50`, `2000.1` in
    /// credits and `2200.2.2` are refused rather than read as another number.
    public static func parseAmount(_ text: String, money: Bool) -> Decimal? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let whole = #"(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)"#
        let pattern = "^" + whole + (money ? #"(?:\.[0-9]{1,2})?"# : "") + "$"
        guard trimmed.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return Decimal(string: trimmed.replacingOccurrences(of: ",", with: ""),
                       locale: Locale(identifier: "en_US_POSIX"))
    }

    /// The amount field holds the number alone: `2,600`, `700.50`.
    public static func amountField(_ value: Decimal, money: Bool) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US_POSIX")
        f.usesGroupingSeparator = true
        f.groupingSeparator = ","
        var whole = Decimal()
        var v = value
        NSDecimalRound(&whole, &v, 0, .plain)
        let cents = money && whole != value
        f.minimumFractionDigits = cents ? 2 : 0
        f.maximumFractionDigits = cents ? 2 : 0
        return f.string(from: NSDecimalNumber(decimal: value)) ?? "\(value)"
    }

    /// The figure an amount is written as: money in its currency, or Codex's credits.
    public static func amountText(_ value: Decimal, currency: String?) -> String {
        currency == nil ? credits(NSDecimalNumber(decimal: value).doubleValue) : money(value, currency: currency)
    }

    // MARK: The message

    /// Exactly what `Copy message` copies: the ask, then the readings while ticked, then what the
    /// developer chose to add.
    public static func message(_ facts: PlanCheckRequest.Facts, draft: PlanCheckDraft) -> String {
        var asks = facts.asks
        if let used = draft.usedAmount, let template = facts.askWithAmount, !asks.isEmpty {
            asks[0] = template.replacingOccurrences(
                of: "{amount}", with: amountText(used, currency: facts.amount?.currency))
        }
        var parts = [asks.joined(separator: " ")]
        if draft.includeReadings, !facts.readings.isEmpty {
            parts.append(([facts.readingsHeading] + facts.readings).joined(separator: "\n"))
        }
        var work: [String] = []
        if draft.includeAnswer, let answer = facts.answer, let at = facts.answerAt,
           answer != .never, answer != .notSure {
            let how: String
            switch answer {
            case .once: how = "once"
            case .aFewTimes: how = "a few times"
            default: how = "often"
            }
            work.append("On \(Fmt.monthDay(at)) I reported that limits made me change or delay work \(how) in the previous 30 days.")
        }
        var did: [String] = []
        if draft.putWorkOff { did.append("put work off") }
        if draft.switchedTools { did.append("switched tools") }
        if draft.switchedModels { did.append("switched models") }
        if !did.isEmpty { work.append("Because of usage limits, I \(joined(did)).") }
        if !work.isEmpty { parts.append(work.joined(separator: " ")) }
        return parts.joined(separator: "\n\n")
    }

    // MARK: The request sheet's fixed words

    public enum Sheet {
        public static let title = "Request preview"
        public static let spokenMessage = "Message"
        public static let copy = "Copy message"
        public static let done = "Done"
        public static let sendYourself = "Copy it and send it yourself. Nothing is sent."
        public static let copied = "Copied. Nothing was sent."
        public static let includeReadings = "Include the readings"
        public static let assumedAlone = "Assuming this limit is yours alone."
        public static let itsShared = "It’s shared"
        public static let toldShared = "You told us this limit is shared."
        public static let onlyMine = "It’s only mine"
        public static let addWork = "Add how this affected my work"
        public static func includeAnswer(_ answer: WorkAnswer) -> String {
            "Include my answer (“\(answerLabel(answer))”)"
        }
        public static let putWorkOff = "I put work off"
        public static let switchedTools = "I switched tools"
        public static let switchedModels = "I switched models"
        public static let includeAmount = "Include a monthly amount"
        public static func askingFor(_ amount: String) -> String { "Asking for \(amount) a month" }
        public static let amountField = "Monthly amount"
        public static let use = "Use"
        public static let remove = "Remove"
        public static func asks(_ amount: String) -> String { "The message asks for \(amount)." }
        public static let checking = "Checking the latest readings…"
        public static let changed = "The readings behind this message changed."
        public static let startAgain = "Start again"
    }
}
