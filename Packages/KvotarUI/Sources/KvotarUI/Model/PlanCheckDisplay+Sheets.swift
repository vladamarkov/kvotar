import Foundation
import KvotarCore

// The suggestion, the comparison and the request (docs/spec/stops-and-plan-check.md, "The
// suggestion when the developer pays", "The suggestion when a company pays"). The ask comes first
// and stands alone; readings follow only while their box is ticked, and only this conclusion's.

/// The request being written: in memory only, never stored. All work boxes start off at each new
/// preview, the follow-up's answers included; the readings box starts ticked, except for an
/// account not identified.
public struct PlanCheckDraft: Sendable, Equatable {
    public var includeReadings: Bool
    public var includeAnswer = false
    /// The ways work was adjusted, in list order: the follow-up's list, none ticked at the start.
    public var adjustments: [WorkAdjustment]
    /// An amount the developer added with `Use`; the only figure the ask may hold.
    public var usedAmount: Decimal?
    /// The amount field's text.
    public var amountText = ""
    /// The ask as the developer edited it; nil keeps the written one. Using an amount writes the
    /// ask again around it.
    public var editedAsk: String?

    public init(facts: PlanCheckRequest.Facts) {
        includeReadings = !facts.notIdentified
        // Remembering an answer is not sharing it: the work details start unticked, always.
        adjustments = []
    }

    /// Whether one way is chosen; setting it keeps the list's order.
    public func has(_ adjustment: WorkAdjustment) -> Bool { adjustments.contains(adjustment) }
    public mutating func set(_ adjustment: WorkAdjustment, _ on: Bool) {
        var chosen = Set(adjustments)
        if on { chosen.insert(adjustment) } else { chosen.remove(adjustment) }
        adjustments = WorkAdjustment.allCases.filter(chosen.contains)
    }

    /// The same choices with the ask as written.
    init(written draft: PlanCheckDraft) {
        self = draft
        editedAsk = nil
    }
}

extension PlanCheckDisplay {

    // MARK: The suggestion when the developer compares

    static func suggestion(_ p: Parts) -> PlanCheckPanel.Suggestion? {
        guard case .compare(let comparison) = p.result.action else { return nil }
        let blocked = p.showsBlockBox
        func make(_ title: String, _ line: String?) -> PlanCheckPanel.Suggestion {
            return .init(title: title, line: blocked ? nil : line,
                         button: comparePlans, opens: .comparison)
        }
        let current = p.planName ?? "your plan"
        let larger = comparison.options.lazy.compactMap { option -> (PlanCheckResult.PlanChoice, [String], String?)? in
            if case .larger(let choice, let stated, let ifOn) = option { return (choice, stated, ifOn) }
            return nil
        }.first
        let hasCredits = comparison.options.contains(.credits)
        let creditsLine =
            "Credits let you pay for extra usage when your 5-hour limit runs out."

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
                // Nothing here says credits cost less: only recorded spending can (the
                // recommendation's credits case).
                return make("Consider \(creditsWord(p.tool)) for busy hours.", creditsLine)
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
            // No line: the answer is said once, above, and What to do doesn't say it again.
            return make("Check which limit fills up next time.", nil)
        case .roomToSpare:
            guard let smaller = comparison.options.lazy.compactMap({ option -> (PlanCheckResult.PlanChoice, Decimal?)? in
                if case .smaller(let choice, let difference) = option { return (choice, difference) }
                return nil
            }).first, let name = p.rowName(smaller.0.rowID) else { return nil }
            guard let target = smaller.0.rowID else { return nil }
            let fit = p.result.downgradeFit(to: target, in: p.context.table)
            let spare = PlanCheckRules.requiredSparePercent
            // Decision rule 3: a check that fails keeps the plan, with the smaller one left in
            // Compare plans and no price difference here.
            if let reason = failedDowngradeReason(p) { return make("Keep \(current) for now.", reason) }
            switch fit {
            case .unknown, .notRead, .notWatched, .insufficientMargin:
                return nil
            case .additionalLimits:
                return make("Check the cost of your models on \(name) before switching.",
                            "The subscription costs less. Kvotar can’t tell whether extra charges would outweigh the difference.")
            case .enoughRoom:
                return make("Consider \(name) if it includes the features you use.",
                            "Estimated room left on both weekly and 5-hour limits was at least \(spare)%.")
            }
        default:
            return nil
        }
    }

    /// Why the next smaller plan isn't suggested where there is room to spare and its check fails
    /// (decision rule 3): no ratio, a limit not read or not watched, or too little margin. Nil
    /// where the check passes, adds charges, or there is no smaller plan.
    static func failedDowngradeReason(_ p: Parts) -> String? {
        guard case .roomToSpare = p.result.conclusion, case .compare(let comparison) = p.result.action,
              let smaller = comparison.options.lazy.compactMap({ option -> PlanCheckResult.PlanChoice? in
                  if case .smaller(let choice, _) = option { return choice }
                  return nil
              }).first, let target = smaller.rowID, let name = p.rowName(target) else { return nil }
        switch p.result.downgradeFit(to: target, in: p.context.table) {
        case .unknown: return "Kvotar can’t verify how much usage \(name) includes."
        case .notRead(let limit): return downgradeNotRead(limit)
        case .notWatched(let limit): return downgradeNotWatched(limit)
        case .insufficientMargin:
            return "Your readings don’t establish \(PlanCheckRules.requiredSparePercent)% spare capacity on every limit of \(name)."
        case .additionalLimits, .enoughRoom: return nil
        }
    }

    /// Why a switch can't be checked, where the ratio is known (start review gap 2).
    static func downgradeNotRead(_ limit: PlanCheckLimit) -> String {
        "Kvotar has no reading of your \(limitName(limit)) limit, so it can’t check the room left on it."
    }

    static func downgradeNotWatched(_ limit: PlanCheckLimit) -> String {
        "Kvotar didn’t watch your \(limitName(limit)) limit through all eight weeks, so it can’t check the room left on it."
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
        case .none(.smallerNotCheaperAtYourPrice?), .none(.pricesNotComparable?):
            guard let id = p.result.plan.row?.smaller.planId, let row = p.context.table?.row(id) else { return nil }
            options = []
            notCheaper = row
            isRoom = true
        default:
            return nil
        }
        let record = p.result.plan
        let entered = p.result.state.enteredPrice.flatMap { $0.belongs(to: record, payer: p.result.payer.value) ? $0 : nil }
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
                let detail: String
                switch p.result.downgradeFit(to: choice.rowID ?? "", in: p.context.table) {
                case .enoughRoom(let weekly, let fiveHour, _):
                    // Every ratio here is an estimate of capacity, stated or derived alike.
                    let times = { (r: Double) in r == r.rounded() ? "\(Int(r))×" : String(format: "%.2g×", r) }
                    let allowances = weekly == fiveHour
                        ? "\(times(weekly)) the weekly and 5-hour allowances"
                        : "\(times(weekly)) the weekly and \(times(fiveHour)) the 5-hour allowance"
                    detail = "Estimated from \(currentName ?? "your plan") having \(allowances) of \(name). Check feature access before switching."
                case .insufficientMargin:
                    detail = "A switch needs at least \(PlanCheckRules.requiredSparePercent)% spare capacity on each limit."
                case .additionalLimits:
                    detail = "Some limits can’t be compared directly. Check whether the models you use cost extra."
                case .unknown:
                    detail = "Kvotar can’t verify how much usage \(name) includes."
                case .notRead(let limit):
                    detail = Self.downgradeNotRead(limit)
                case .notWatched(let limit):
                    detail = Self.downgradeNotWatched(limit)
                }
                rows.append(.init(title: title, lines: [detail]))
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

        let form = priceForm(p)
        return .init(title: comparePlans,
                     current: .init(title: "\(currentName ?? "Your plan") · Current plan", lines: currentLines),
                     priceLink: form == nil ? nil : (entered == nil ? "Enter your price" : "Edit price"),
                     orderNote: ranked ? nil : "In no particular order.",
                     options: rows, keep: keep, foot: foot, done: "Done", priceForm: form)
    }

    /// What the developer pays for the plan on record: where a plan is named.
    static func priceForm(_ p: Parts) -> PlanCheckComparison.PriceForm? {
        let record = p.result.plan
        // While a plan change is open the tier now isn't known, so there is no plan to price.
        guard let name = p.planName, let identity = record.identity,
              record.pending == nil, record.contested == nil else { return nil }
        let entered = p.result.state.enteredPrice.flatMap { $0.belongs(to: record, payer: p.result.payer.value) ? $0 : nil }
        var ids: [String] = []
        var word = record.name
        switch identity {
        case .rows(let r): ids = r
        case .unfamiliar(let w): word = w
        }
        return .init(title: "What do you pay for \(name)?", field: "Monthly price in US dollars",
                     note: "Other plans are compared with your price where the currency and payer match.",
                     use: "Use my price", cancel: "Cancel",
                     clear: record.price == nil ? "Clear price" : "Use list price",
                     error: "Enter an amount above 0.", rows: ids, word: word, tier: record.tier,
                     currency: "USD", payer: p.result.payer.value,
                     entered: entered?.amount)
    }

    // MARK: The request

    static func request(_ p: Parts) -> PlanCheckRequest? {
        guard case .request(let r) = p.result.action, let first = r.asks.first else { return neutralRequest(p) }
        let tool = p.toolName
        var asks: [String] = []
        var askWithAmount: String?
        for (i, ask) in r.asks.enumerated() {
            switch ask {
            case .whatStoppedAccess:
                asks.append("Could you check what stopped new \(tool) requests on my account?")
            case .higherMonthlyLimit:
                asks.append("Could you raise the monthly limit on \(tool)?")
                if i == 0 { askWithAmount = "Could you raise the monthly limit on \(tool) to {amount}?" }
            case .whichMonthlyLimitApplies:
                asks.append("Could you check which monthly limit on \(tool) applies to me, and whether it can be raised?")
            case .largerSeat(let rowID, let ifOn):
                // The plan Kvotar knows is named; a seat it can't confirm is never guessed at.
                if ifOn == nil, let seat = p.rowName(rowID) {
                    asks.append("Could you move my \(tool) account to \(seat)?")
                } else {
                    asks.append("Could you check which \(tool) seat I have, and whether a larger one is available?")
                }
            case .compareLargerPlanWithCredits:
                asks.append("Could we compare a larger plan with \(creditsWord(p.tool)) for my \(tool) account?")
            case .creditLimit:
                asks.append(i == 0 ? "Could you check whether the credit limit on my \(tool) account can be raised?"
                            : "Could you also check whether the credit limit can be raised?")
            case .creditsForBusyHours:
                asks.append("Could we look at \(creditsWord(p.tool)) for busy hours in \(tool)?")
            case .modelOptions(let model):
                asks.append("Which options would give me more \(model) usage?")
            case .whichCreditLimitApplies:
                asks.append("Which credit limit on \(tool) applies to me, and could it be raised?")
            case .optionsUntilReset:
                asks.append("What options do I have while new \(tool) requests are blocked?")
            case .whichLimitsApply:
                asks.append("Could you check which usage limits apply to my account, and what options there are?")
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
            readingsHeading: p.context.identified ? "From Kvotar, the app that tracks my limits:"
                : "From Kvotar, the app that tracks my limits. \(tool) didn’t say whose readings these are, so they may cover more than one account.",
            readings: readings(p), notIdentified: !p.context.identified,
            amount: amount(p, r), answer: given?.value,
            answerAt: given.map { Date(timeIntervalSince1970: TimeInterval($0.at)) },
            payer: p.result.payer.value, shared: p.result.state.shared?.value == true,
            monthly: monthly)
        var withHappened = facts
        withHappened.happened = happened(p)
        withHappened.adjustments = p.result.state.heldAdjustments
        return .init(suggestion: suggestion, facts: withHappened, neutral: false)
    }

    /// A company pays and no evidence supports an ask: a neutral question, offered only as a link
    /// the developer chooses, with no readings (docs/spec/plan-check-v2.md, "Who can act").
    static func neutralRequest(_ p: Parts) -> PlanCheckRequest? {
        guard p.result.payer.value == .company else { return nil }
        let given = p.result.state.answer.flatMap { $0.ended ? nil : $0 }
        var facts = PlanCheckRequest.Facts(
            asks: ["Could you tell me which usage limits apply to my \(p.toolName) account, and what options there are if I need more?"],
            askWithAmount: nil, readingsHeading: "", readings: [], notIdentified: !p.context.identified,
            amount: nil, answer: given?.value,
            answerAt: given.map { Date(timeIntervalSince1970: TimeInterval($0.at)) },
            payer: p.result.payer.value, shared: p.result.state.shared?.value == true, monthly: false)
        facts.adjustments = p.result.state.heldAdjustments
        return .init(suggestion: "Ask which limits apply.", facts: facts, neutral: true)
    }

    /// What happened, in plain numbers, for the message's first paragraph: the same counts as the
    /// heading, never a figure the readings don't show. Nil where nothing counted supports one.
    /// The count, the weeks it is out of and the dates come from the completed weeks the attached
    /// lines list, a current block apart (review-c9 must fix 3). A limit is "my" limit only where
    /// the account is identified and the developer hasn't said it is shared (must fix 4).
    static func happened(_ p: Parts) -> String? {
        let tool = p.toolName
        // The answer "It's shared" is about the monthly limit alone (review-c10 must fix 1).
        let shared = p.result.state.shared?.value == true
        /// `My Codex weekly limit`, `The shared Codex monthly limit`, or for readings Codex didn't
        /// say were this account's, `The weekly limit of the Codex account I use`.
        func subject(_ what: String, model: String? = nil) -> String {
            let named = model.map { "\($0) \(what) on \(tool)" } ?? "\(tool) \(what)"
            if shared, what == "monthly limit" { return "The shared \(named)" }
            if p.context.identified { return "My \(named)" }
            return "The \(model.map { "\($0) " } ?? "")\(what) of the \(tool) account I use"
        }
        func lower(_ s: String) -> String { s.prefix(1).lowercased() + s.dropFirst() }
        func recently(_ times: [Int]) -> String {
            times.max().map { ", most recently on \(p.day($0))" } ?? ""
        }
        /// `in 2 of the last 4 completed weeks`; every one: `in both of the last 2 completed weeks`.
        func count(_ k: Int, of n: Int, _ unit: String) -> String {
            guard k == n else { return "in \(k) of the last \(n) completed \(unit)" }
            switch n {
            case 1: return "in the last completed \(unit.dropLast())"
            case 2: return "in both of the last 2 completed \(unit)"
            default: return "in all of the last \(n) completed \(unit)"
            }
        }
        switch p.result.conclusion {
        case .weeklyKeepsRunningOut(let weeks, let ranOut):
            let start = p.weeklyRecent.last?.week.start ?? 0
            let completed = (p.weekly?.runOuts ?? []).filter { $0 >= start && $0 < p.weeklyEnd }
                + p.weeklyClosings.map(\.startAt) + p.olderWeeklyHits
            // The current block is the open week's: said apart, as the readings list it.
            let current = p.evidence.closings.filter {
                $0.startAt >= p.weeklyEnd && $0.startAt == p.result.block?.since && $0.isSevenDayClosing
            }.map(\.startAt)
            let n = p.weeklyRecent.count
            let unit = p.tool == .codex && p.weeklyRecent.contains(where: { $0.week.endedEarly }) ? "windows" : "weeks"
            let ended = p.windowPressure(in: p.weeklyRecent.map(\.week)).compactMap(\.windowEnd).count
            if ranOut > 0 {
                let latest = current.max().map { " and again on \(p.day($0))" } ?? recently(completed)
                return "\(subject("weekly limit")) ran out \(count(ranOut, of: n, unit))\(latest)."
            }
            if ended > 0 {
                return "\(subject("weekly window")) ended early under pressure \(count(ended, of: n, unit))."
            }
            return "A saved reset kept \(lower(subject("weekly limit"))) open \(count(weeks, of: n, unit))."
        case .modelKeepsRunningOut(let model, _):
            guard let limit = p.modelLimit else { return nil }
            let hits = p.modelHits(limit)
            guard !hits.isEmpty else { return nil }
            let n = LimitWeeks.recentCompleted(limit.weeks).count
            return "\(subject("weekly limit", model: model)) ran out \(count(hits.count, of: n, "weeks"))\(recently(hits.map(\.at)))."
        case .fiveHourKeepsRunningOut(let days):
            return "\(subject("5-hour limit")) closed access on \(days) of the last 30 days\(recently(p.fiveHourClosings.map(\.startAt)))."
        case .monthlyKeepsRunningOut:
            return p.reachedMonths(p.evidence.monthly.inARow ?? []).map { "\(subject("monthly limit")) was reached in \($0)." }
        case .blocking:
            let sharedHolds = shared && p.result.block?.holding.contains(where: \.isMonthly) == true
            let whose = p.context.identified && !sharedHolds ? "\(tool) requests on my account" : "requests on the \(tool) account I use"
            return p.result.block.map { "New \(whose) have been blocked since \(p.dateTime($0.since))." }
        case .stoppedWithCreditsLeft:
            return p.evidence.creditsLeft.map { "New \(tool) requests were blocked on \(p.dateTime($0.at)) while credits were left." }
        default:
            return nil
        }
    }

    /// Up to six lines, newest first, from this conclusion only: one line for each week
    /// (`Week to Mar 22: reached 100% on Mar 19; access was closed`), a month's or a credit's
    /// own dated line. A closing known only from a flag or a goal carries no time of its own and
    /// is left out.
    static func readings(_ p: Parts) -> [String] {
        enum Kind { case reached(String?), closed(StopReader.Closing), other(String) }
        var items: [(at: Int, kind: Kind)] = []
        // The limit the request is about goes unnamed on the weekly request's lines, as its first
        // paragraph names it; a 5-hour or a model's request names it on each.
        let own: String? = {
            switch p.result.conclusion {
            case .fiveHourKeepsRunningOut: return "5-hour"
            case .modelKeepsRunningOut(let model, _): return "\(model) weekly"
            default: return nil
            }
        }()
        var dated: [(Int, String)] = []
        /// `about` picks the limit this request is about from a closing's cause, before any other
        /// full limit the row would name; that limit goes unnamed in its week's line.
        func closingItems(_ closings: [StopReader.Closing], about: (StopReader.Limit) -> Bool = { _ in false }) {
            for closing in closings where !closing.cause.isEmpty {
                if closing.readCause.contains(where: about) {
                    items.append((closing.startAt, .reached(own)))
                } else if let limit = closing.named {
                    items.append((closing.startAt, .reached(stopLimitName(limit))))
                }
                items.append((closing.startAt, .closed(closing)))
            }
        }
        switch p.result.conclusion {
        case .stoppedWithCreditsLeft:
            if let left = p.evidence.creditsLeft {
                let proof = left.proof == .monthlyRoom ? "The monthly meter was below its limit."
                    : "There was a credit balance."
                dated.append((left.at, "\(p.day(left.at)): new requests were blocked. \(proof)"))
            }
        case .monthlyKeepsRunningOut:
            for month in p.evidence.monthly.inARow ?? [] {
                if let at = month.reachedAt { dated.append((at, "\(monthName(at)): the monthly limit was reached.")) }
            }
        case .weeklyKeepsRunningOut:
            // A current block is separate evidence for the request. It never displaces a
            // completed week or adds to the total closed time reported for those weeks.
            let current = p.evidence.closings.filter {
                $0.startAt >= p.weeklyEnd && $0.startAt == p.result.block?.since && $0.isSevenDayClosing
            }
            closingItems(current + p.weeklyClosings, about: \.isSevenDay)
            let start = p.weeklyRecent.last?.week.start ?? 0
            // Run-outs that went on with credits close nothing: their own first reading at 100%.
            let closed = p.weeklyClosings.map(\.startAt)
            for at in p.weekly?.runOuts ?? [] where at >= start && at < p.weeklyEnd
                && !closed.contains(where: { abs($0 - at) <= Int(QuotaSnapshot.resetJitterTolerance) }) {
                items.append((at, .reached(nil)))
            }
            // The weeks counted from older readings alone are counted weeks too: listed in their
            // own weeks, as the sentence above counts them (review-c10 must fix 2).
            for at in p.olderWeeklyHits { items.append((at, .reached(nil))) }
            for reset in p.weeklyResets where reset.rescue == .proven && reset.markAt >= start && reset.markAt < p.weeklyEnd {
                // A Codex window's end says what was read before it, a saved reset only where
                // the provider's count or the developer's Yes proves one.
                if let end = reset.windowEnd, end.answer != .confirmed, reset.savedReset != .proven {
                    let name = end.limit.model ?? "the weekly limit"
                    items.append((reset.markAt, .other("the window was reset early on \(p.day(reset.markAt)) with \(name) at \(PlanCheckDisplay.floorPercent(end.percent))%")))
                } else {
                    items.append((reset.markAt, .other("a saved reset was used on \(p.day(reset.markAt))")))
                }
            }
        case .fiveHourKeepsRunningOut:
            closingItems(p.fiveHourClosings, about: \.isFiveHour)
        case .modelKeepsRunningOut(let model, _):
            for at in p.modelRunOutDates(model) { items.append((at, .reached(own))) }
        case .blocking:
            if let block = p.result.block {
                closingItems(p.evidence.closings.filter { $0.startAt == block.since })
                if block.creditMeterFull, let seen = block.creditCapSeenAt {
                    dated.append((seen, "\(p.day(seen)): the credit meter was at its limit."))
                }
            }
        default:
            break
        }
        // The weeks of the limit the request is about: a model's own, else the account's weekly.
        let limit: PlanCheckLimit = {
            if case .modelKeepsRunningOut(let model, _) = p.result.conclusion,
               let id = p.result.weeklyHistory.limits.map(\.limit).first(where: { $0.model == model && $0.isWeekly }) {
                return id
            }
            return .accountWeekly
        }()
        let record = p.result.weeklyHistory.record(limit)
        let periods = ([record?.open].compactMap { $0 } + (record?.completed ?? [])).map(\.period)
        func line(_ p: Parts, items: [(at: Int, kind: Kind)]) -> String {
            var parts: [String] = []
            let sorted = items.sorted { $0.at < $1.at }
            // Each limit's run-outs on one clause: `reached 100% on Mar 17 and Mar 19`.
            var names: [String?] = []
            for case let (_, .reached(name)) in sorted where !names.contains(name) { names.append(name) }
            for name in names {
                var days: [String] = []
                for case let (at, .reached(n)) in sorted where n == name && !days.contains(p.day(at)) { days.append(p.day(at)) }
                parts.append((name.map { "the \($0) limit " } ?? "") + "reached 100% on \(joined(days))")
            }
            let closings = sorted.compactMap { if case .closed(let c) = $0.kind { return c } else { return nil } }
            if !closings.isEmpty {
                if let total = p.knownTotal(closings.filter { !$0.alreadyUnderWay }), !closings.contains(where: \.alreadyUnderWay) {
                    parts.append("access closed for about \(Fmt.span(seconds: total))")
                } else {
                    parts.append("access was closed")
                }
            }
            for case let (_, .other(text)) in sorted { parts.append(text) }
            return parts.joined(separator: "; ")
        }
        var weeks: [LimitWeeks.Week: [(at: Int, kind: Kind)]] = [:]
        for item in items {
            if let week = periods.first(where: { $0.holds(item.at) }) {
                weeks[week, default: []].append(item)
            } else {
                dated.append((item.at, { let l = line(p, items: [item]); return l.prefix(1).uppercased() + l.dropFirst() }()))
            }
        }
        for (week, its) in weeks {
            dated.append((week.end, "Week to \(p.day(p.weekEnd(week))): " + line(p, items: its)))
        }
        let lines = dated.sorted { $0.0 > $1.0 }.map(\.1)
        // The week lines carry the dates: no line of the scheduled reset (coordinator, c10).
        return Array(lines.prefix(6))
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
        let ask = Self.ask(facts, draft: draft).trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty field is left out, never a blank paragraph.
        return ((ask.isEmpty ? [] : [ask]) + attached(facts, draft: draft)).joined(separator: "\n\n")
    }

    /// What follows the ask: the readings while ticked, then what the developer chose to add.
    public static func attached(_ facts: PlanCheckRequest.Facts, draft: PlanCheckDraft) -> [String] {
        var parts: [String] = []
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
        let did = draft.adjustments.map(adjustmentPhrase)
        if !did.isEmpty { work.append("Because of usage limits, I \(joined(did)).") }
        if !work.isEmpty { parts.append(work.joined(separator: " ")) }
        return parts
    }

    /// The ask as Kvotar writes it, like a person would (ruling 26 g): the greeting; what
    /// happened, only while the readings are included (an account not identified starts without
    /// them); each ask in order, the first around a used amount; thanks.
    public static func writtenAsk(_ facts: PlanCheckRequest.Facts, draft: PlanCheckDraft) -> String {
        fill(writtenTemplate(facts, draft: draft), facts, draft)
    }

    /// The ask in the message field: as edited, or as Kvotar writes it; in either, the sentence
    /// of what happened shows only while the readings are included.
    public static func ask(_ facts: PlanCheckRequest.Facts, draft: PlanCheckDraft) -> String {
        fill(draft.editedAsk ?? writtenTemplate(facts, draft: draft), facts, draft)
    }

    /// What an edit keeps: nil for the text as written, else the developer's text with the
    /// sentence of what happened still in Kvotar's hands (review-c9 must fix 1), so the readings
    /// box goes on adding and removing it and no figure stays behind it unticked. Shown, the
    /// sentence is found as written; hidden, it goes back where it was, after the same opening
    /// or before the same ending. A sentence the developer rewrote is their own words.
    public static func editedAsk(_ text: String, facts: PlanCheckRequest.Facts, draft: PlanCheckDraft) -> String? {
        if text == ask(facts, draft: PlanCheckDraft(written: draft)) { return nil }
        guard let happened = facts.happened else { return text }
        if showsHappened(facts, draft) {
            guard let range = text.range(of: happened) else { return text }
            return text.replacingCharacters(in: range, with: happenedMark)
        }
        let template = draft.editedAsk ?? writtenTemplate(facts, draft: draft)
        guard let mark = template.range(of: happenedMark) else { return text }
        let before = String(template[..<mark.lowerBound])
        var after = String(template[mark.upperBound...])
        if after.hasPrefix(" ") { after.removeFirst() }
        if text.hasPrefix(before) {
            let rest = text.dropFirst(before.count)
            let gap = rest.first.map { $0.isWhitespace ? "" : " " } ?? ""
            return before + happenedMark + gap + rest
        }
        if !after.isEmpty, text.hasSuffix(after) {
            return String(text.dropLast(after.count)) + happenedMark + " " + after
        }
        return text
    }

    /// Where the sentence of what happened stands in a written or edited ask; never typed.
    static let happenedMark = "\u{FFFC}"

    private static func showsHappened(_ facts: PlanCheckRequest.Facts, _ draft: PlanCheckDraft) -> Bool {
        draft.includeReadings && !facts.readings.isEmpty && facts.happened != nil
    }

    private static func writtenTemplate(_ facts: PlanCheckRequest.Facts, draft: PlanCheckDraft) -> String {
        var asks = facts.asks
        if let used = draft.usedAmount, let template = facts.askWithAmount, !asks.isEmpty {
            asks[0] = template.replacingOccurrences(
                of: "{amount}", with: amountText(used, currency: facts.amount?.currency))
        }
        let body = ([facts.happened == nil ? nil : happenedMark] + asks).compactMap { $0 }.joined(separator: " ")
        return [facts.greeting, body, facts.thanks].joined(separator: "\n\n")
    }

    /// The sentence in its place while shown; else the place goes, with the space after it.
    private static func fill(_ template: String, _ facts: PlanCheckRequest.Facts, _ draft: PlanCheckDraft) -> String {
        guard template.contains(happenedMark) else { return template }
        if showsHappened(facts, draft), let happened = facts.happened {
            return template.replacingOccurrences(of: happenedMark, with: happened)
        }
        return template.replacingOccurrences(of: happenedMark + " ", with: "")
            .replacingOccurrences(of: happenedMark, with: "")
    }

    // MARK: The request sheet's fixed words

    public enum Sheet {
        public static let title = "Message to your admin"
        /// `Message to your admin · Codex`, with the promise under it.
        public static func heading(_ tool: Tool) -> String { "Message to your admin · \(toolName(tool))" }
        public static let promise = "You decide what to share. Kvotar won’t send this."
        public static let yourMessage = "Your message"
        public static let includedBelow = "Included below your message"
        public static let amountPending = "Select Use amount to include this figure."
        public static func replaceWithAmount(_ amount: String) -> String {
            "Replace your edited message with a request for \(amount)?"
        }
        public static let replaceWithNew = "Replace your edited message with a new request?"
        public static let keepEditing = "Keep editing"
        public static let replaceMessage = "Replace message"
        /// The changed state: a new message can still be started, or the request went.
        public static let detailsChanged = "The details changed. Start again to review a new message."
        public static let noLongerAvailable = "This request is no longer available."
        public static let monthlyCredits = "Monthly amount in credits"
        public static func monthlyIn(_ currency: String) -> String { "Monthly amount in \(currency)" }
        public static let spokenMessage = "Message"
        public static let askField = "Message to your administrator"
        public static let editNote = "Edit the request and choose what to include. You send it yourself."
        public static let copy = "Copy message"
        public static let done = "Done"
        public static let sendYourself = "Copy it and send it yourself. Nothing is sent."
        public static let copied = "Copied. Nothing was sent."
        public static let includeReadings = "Include the readings"
        public static func readingsWarning(_ tool: Tool) -> String {
            "\(toolName(tool)) didn’t say whose readings these are, so they may cover more than one account."
        }
        public static let assumedAlone = "Assuming this limit is yours alone."
        public static let itsShared = "It’s shared"
        public static let toldShared = "You told us this limit is shared."
        public static let onlyMine = "It’s only mine"
        public static let addWork = "Add how this affected my work"
        public static func includeAnswer(_ answer: WorkAnswer) -> String {
            "Include my answer (“\(answerLabel(answer))”)"
        }
        public static let includeAmount = "Include a monthly amount"
        public static func askingFor(_ amount: String) -> String { "Asking for \(amount) a month" }
        public static let amountField = "Monthly amount"
        public static let use = "Use amount"
        public static let remove = "Remove"
        public static func asks(_ amount: String) -> String { "The message asks for \(amount)." }
        public static let checking = "Checking the latest readings…"
        public static let changed = "The readings behind this message changed."
        public static let startAgain = "Start again"
    }
}
