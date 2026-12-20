import Foundation

// The suggestion and the request (docs/spec/stops-and-plan-check.md, "Who pays, and who can act",
// "The suggestion when the developer pays", "The suggestion when a company pays"). One action per
// result, from one table read from the top: two tables can never both apply. Cases and numbers
// only; the words are the display package's.

extension PlanCheckResult {

    /// A plan named in a comparison: its row, its list price, and the price the developer entered
    /// for it, when it is the plan on record.
    public struct PlanChoice: Sendable, Equatable {
        public let rowID: String?
        public let price: PlanTable.Price?
        public let entered: PlanCheckState.EnteredPrice?
    }

    public enum Option: Sendable, Equatable {
        /// Always in a comparison.
        case keep(PlanChoice)
        /// `statedLarger`: the limits a provider's dated statement says are larger, for exactly
        /// this pair; empty gives the general wording. `ifOn`: larger only if the person is on
        /// that row (Max of Max and Ultra, Standard of a Team seat), and then without a price.
        case larger(PlanChoice, statedLarger: [String], ifOn: String?)
        /// Nil difference: a price was entered, so none is calculated.
        case smaller(PlanChoice, difference: Decimal?)
        case credits
        case otherModel(String)
        /// Only with a known reset.
        case waitForReset(at: Int)
    }

    /// This month's spend on usage credits beside the price difference to the larger plan. Nil
    /// difference: a price was entered; the spend is shown beside the list price.
    public struct Spend: Sendable, Equatable {
        public let amount: Decimal
        public let currency: String
        public let difference: Decimal?
        public let largerRowID: String
    }

    public struct Comparison: Sendable, Equatable {
        /// In the spec's order; under rule 7 not ranked.
        public let options: [Option]
        public let ranked: Bool
        /// The answer `A few times` or `Often`: the stronger wording.
        public let stronger: Bool
        /// Rules 3 and 4 only. Never reorders the options: last month's spend is never known.
        public let spend: Spend?
    }

    public enum Ask: Sendable, Equatable {
        case whatStoppedAccess
        case higherMonthlyLimit
        case whichMonthlyLimitApplies
        /// The larger seat, `if I'm on <Seat>`.
        case largerSeat(rowID: String, ifOnRowID: String?)
        case compareLargerPlanWithCredits
        /// The credit limit that blocks now, named only when the kept figures show it at its cap.
        case creditLimit
        case creditsForBusyHours
        case modelOptions(String)
        case whichCreditLimitApplies
        case optionsUntilReset
        case whichLimitsApply
    }

    public struct Request: Sendable, Equatable {
        /// Each a separate ask, in order.
        public let asks: [Ask]
        /// Offered for a monthly limit, never added by itself.
        public let amount: MonthlyRecord.Amount?
        public let noAmount: MonthlyRecord.NoAmount?
        /// `Assuming this limit is yours alone.` stands under a monthly request until the developer
        /// says it is shared.
        public let assumedAlone: Bool
    }

    public enum NoAction: Sendable, Equatable {
        /// A plan change is not settled.
        case pendingChange
        /// Rule 11: only the entered price kept a smaller plan out. A plain `Compare plans` link.
        case smallerNotCheaperAtYourPrice
        /// Rule 11: the entered price is in another currency than the smaller plan's, so neither
        /// is known to cost less. A plain `Compare plans` link, with no order claimed.
        case pricesNotComparable
    }

    public enum Action: Sendable, Equatable {
        case none(NoAction?)
        case compare(Comparison)
        case request(Request)
    }

    /// Advice set aside. A request stays reachable as a plain link; a comparison leaves nothing.
    public enum Hidden: Sendable, Equatable {
        case never
        case notNow
    }
}

extension PlanCheck {

    /// Who sets a limit on this account: from the plan rows, and from the credits meter's own
    /// statement that an organization manages it.
    enum Setter { case developer, administrator, unknown }

    struct ActionFacts {
        let conclusion: PlanCheckResult.Conclusion
        let record: PlanOnRecord
        let table: PlanTable?
        let payer: PlanTable.Payer
        let answer: WorkAnswer?
        let shared: Bool
        let entered: PlanCheckState.EnteredPrice?
        let block: PlanCheckResult.CurrentBlock?
        let monthly: MonthlyRecord
        let otherLimitsHadRoom: Bool?
        let lastRun: ReadingRun?

        var limitSetter: Setter {
            if lastRun?.creditsManagedByOrganization == true { return .administrator }
            guard !record.rows.isEmpty else { return .unknown }
            if record.rows.allSatisfy({ $0.chosenBy == .administrator }) { return .administrator }
            if record.rows.allSatisfy({ $0.chosenBy == .developer }) { return .developer }
            return .unknown
        }

        /// Blocked now with the credits at a cap an organization set.
        var adminCreditLimitReached: Bool {
            (block?.creditMeterFull ?? false) && lastRun?.creditsManagedByOrganization == true
        }

        var current: PlanCheckResult.PlanChoice {
            .init(rowID: record.row?.id, price: record.price, entered: entered)
        }

        /// The next larger plan: the one all fitting rows agree on, with its list price; on a row
        /// that is larger only once the seat is known, if the person is on it. Where the rows
        /// disagree and exactly one names a larger plan that is itself among them (Max of Max and
        /// Ultra, Standard of a Team seat), that plan, if the person is on that row, unpriced.
        var larger: (row: PlanTable.Row, ifOn: String?, priced: Bool)? {
            guard let table, !record.rows.isEmpty else { return nil }
            let ids = Set(record.rows.map(\.larger.planId))
            if ids.count == 1, let id = ids.first ?? nil, let row = table.row(id) {
                let ifOn = record.rows.contains(where: \.largerIfSeatConfirmed) ? record.row?.id : nil
                return (row, ifOn, true)
            }
            let naming = record.rows.filter { $0.larger.planId != nil }
            guard naming.count == 1, let from = naming.first, let id = from.larger.planId,
                  record.rows.contains(where: { $0.id == id }), let row = table.row(id) else { return nil }
            return (row, from.id, false)
        }

        /// The plan is a company's seat, as its rows say, whoever the developer says pays.
        var isSeat: Bool { !record.rows.isEmpty && record.rows.allSatisfy { $0.payer == .company } }

        /// A plan row says credits can be bought, or a reading of this account shows a balance or
        /// a personal credit meter.
        var creditsBuyable: Bool {
            if !record.rows.isEmpty, record.rows.allSatisfy({ $0.credits.value == .yes }) { return true }
            guard let run = lastRun else { return false }
            return run.balanceLast != nil || run.creditsManagedByOrganization == false
        }

        func largerOption(for limit: String?) -> PlanCheckResult.Option? {
            guard let larger else { return nil }
            var stated: [String] = []
            if let table, let from = record.row?.id, let limit {
                stated = table.largerLimits
                    .filter { $0.from == from && $0.to == larger.row.id && $0.limits.contains(limit) }
                    .isEmpty ? [] : [limit]
            }
            // A plan named by its row carries its list price; the tier only picks the account's
            // own row.
            return .larger(.init(rowID: larger.row.id, price: larger.priced ? larger.row.price : nil,
                                 entered: nil),
                           statedLarger: stated, ifOn: larger.ifOn)
        }

        // MARK: The table

        func action() -> PlanCheckResult.Action {
            if record.pending != nil || record.contested != nil { return .none(.pendingChange) }
            // A model whose own limit is changing: nothing about it is suggested yet.
            if case .modelKeepsRunningOut(let model, _) = conclusion,
               record.modelPending.keys.contains(where: { $0.model == model }) {
                return .none(.pendingChange)
            }
            switch conclusion {
            case .tooEarly, .monthlyOnSchedule, .oneLongInterruption, .modelReachedOnce,
                 .fitsButTight, .oftenTight, .weeklyOnce, .fits, .noPattern:
                return .none(nil)
            case .roomToSpare:
                return roomToSpare()
            case .monthlyKeepsRunningOut:
                return monthlyRequest()
            default:
                break
            }
            if case .blocking = conclusion {
                if block?.holding.contains(where: \.isMonthly) == true, limitSetter == .administrator {
                    return .request(request([.optionsUntilReset]))
                }
                if adminCreditLimitReached { return .request(request([.whichCreditLimitApplies])) }
            }
            if case .weeklyKeepsRunningOut = conclusion, adminCreditLimitReached {
                let asks: [PlanCheckResult.Ask] = payer == .company
                    ? [weeklyAsk(), .creditLimit] : [.creditLimit]
                return .request(request(asks))
            }
            if payer == .company { return companyRequest() }
            if case .stoppedWithCreditsLeft = conclusion { return .none(nil) }
            guard payer == .developer else { return .none(nil) }
            return comparison().map { .compare($0) } ?? .none(nil)
        }

        func request(_ asks: [PlanCheckResult.Ask], amount: MonthlyRecord.Amount? = nil,
                     noAmount: MonthlyRecord.NoAmount? = nil,
                     monthly: Bool = false) -> PlanCheckResult.Request {
            .init(asks: asks, amount: amount, noAmount: noAmount, assumedAlone: monthly && !shared)
        }

        /// A larger seat where the plan is a seat with a larger one; otherwise a larger plan or
        /// credits.
        func weeklyAsk() -> PlanCheckResult.Ask {
            if let larger, isSeat { return .largerSeat(rowID: larger.row.id, ifOnRowID: larger.ifOn) }
            return .compareLargerPlanWithCredits
        }

        /// Rule 2. A request where an administrator sets the limit, whoever pays; where nobody
        /// knows who sets it and a company pays, which limit applies.
        func monthlyRequest() -> PlanCheckResult.Action {
            switch limitSetter {
            case .administrator:
                if shared { return .request(request([.whichMonthlyLimitApplies], noAmount: .shared, monthly: true)) }
                return .request(request([.higherMonthlyLimit], amount: monthly.amount,
                                        noAmount: monthly.amount == nil ? monthly.noAmount : nil,
                                        monthly: true))
            case .unknown where payer == .company:
                return .request(request([.whichMonthlyLimitApplies], monthly: true))
            default:
                return .none(nil)
            }
        }

        /// Rules 1 and 3 to 7, a company pays.
        func companyRequest() -> PlanCheckResult.Action {
            switch conclusion {
            case .stoppedWithCreditsLeft: return .request(request([.whatStoppedAccess]))
            case .weeklyKeepsRunningOut: return .request(request([weeklyAsk()]))
            case .fiveHourKeepsRunningOut: return .request(request([.creditsForBusyHours]))
            case .modelKeepsRunningOut(let model, _): return .request(request([.modelOptions(model)]))
            case .blocking: return .request(request([.optionsUntilReset]))
            case .tightForYou: return .request(request([.whichLimitsApply]))
            default: return .none(nil)
            }
        }

        /// Rule 11: the smaller plan, where the developer pays, the answer is not `Once`, and its
        /// list price is known and lower, in one currency.
        func roomToSpare() -> PlanCheckResult.Action {
            guard payer == .developer, answer != .once, let table,
                  let row = record.row, let id = row.smaller.planId, let smaller = table.row(id),
                  let smallPrice = smaller.price,
                  let small = smallPrice.value else { return .none(nil) }
            let choice = PlanCheckResult.PlanChoice(rowID: smaller.id, price: smallPrice, entered: nil)
            if let entered, let mine = entered.value {
                // Two currencies give no order: neither is known to cost less.
                guard entered.currency == smallPrice.currency else { return .none(.pricesNotComparable) }
                guard small < mine else { return .none(.smallerNotCheaperAtYourPrice) }
                return .compare(.init(options: [.smaller(choice, difference: nil), .keep(current)],
                                      ranked: true, stronger: false, spend: nil))
            }
            guard let price = record.price, let list = price.value, price.currency == smallPrice.currency,
                  small < list else { return .none(nil) }
            return .compare(.init(options: [.smaller(choice, difference: list - small), .keep(current)],
                                  ranked: true, stronger: false, spend: nil))
        }

        /// Rules 3 to 7, the developer pays, with at least one real alternative.
        func comparison() -> PlanCheckResult.Comparison? {
            let credits: PlanCheckResult.Option? = creditsBuyable ? .credits : nil
            var options: [PlanCheckResult.Option?]
            var ranked = true
            var spend: PlanCheckResult.Spend?
            switch conclusion {
            case .weeklyKeepsRunningOut:
                options = [largerOption(for: "weekly"), credits]
                spend = creditSpend()
            case .fiveHourKeepsRunningOut:
                options = [credits, largerOption(for: "five_hour")]
                spend = creditSpend()
            case .modelKeepsRunningOut(let model, _):
                options = [otherLimitsHadRoom == true ? .otherModel(model) : nil, credits,
                           largerOption(for: nil)]
            case .blocking:
                options = [credits, largerOption(for: nil),
                           block?.returnsAt.map { .waitForReset(at: $0) }]
            case .tightForYou:
                options = [largerOption(for: nil), credits]
                ranked = false
            default:
                return nil
            }
            let known = options.compactMap { $0 }
            let real = known.contains { option in
                switch option {
                case .larger, .credits, .otherModel: return true
                default: return false
                }
            }
            guard real else { return nil }
            return .init(options: known + [.keep(current)], ranked: ranked,
                         stronger: answer?.saysTight == true, spend: spend)
        }

        /// This month's spend above the price difference to the larger plan, both prices known and
        /// in the spend's currency. With an entered price, the spend stands beside the list price.
        func creditSpend() -> PlanCheckResult.Spend? {
            guard let figure = monthly.creditsThisMonth, let larger, larger.priced,
                  let largerPrice = larger.row.price, largerPrice.currency == figure.currency,
                  let big = largerPrice.value else { return nil }
            if entered != nil {
                return .init(amount: figure.amount, currency: figure.currency, difference: nil,
                             largerRowID: larger.row.id)
            }
            guard let price = record.price, price.currency == figure.currency, let mine = price.value,
                  figure.amount > big - mine else { return nil }
            return .init(amount: figure.amount, currency: figure.currency, difference: big - mine,
                         largerRowID: larger.row.id)
        }

        /// `Not now` sets the action aside, under every answer, Never included, until Undo;
        /// otherwise `Never` removes it, except under rule 11.
        func hidden(notNow: Bool) -> PlanCheckResult.Hidden? {
            if notNow { return .notNow }
            return answer == .never && !isRoom ? .never : nil
        }

        var isRoom: Bool {
            if case .roomToSpare = conclusion { return true }
            return false
        }
    }
}

extension PlanCheckResult {
    public enum DowngradeFit: Equatable, Sendable {
        /// No current ratio for a limit checked, or the plan isn't eligible to be checked.
        case unknown, additionalLimits
        /// A limit of today's plan has no record: missing, never unused.
        case notRead(PlanCheckLimit)
        /// A limit wasn't watched through all eight weeks, or a week's most is unknown.
        case notWatched(PlanCheckLimit)
        case insufficientMargin
        /// Each checked limit's allowance on the current plan over the target's, and whether any
        /// of them is derived rather than stated.
        case enoughRoom(weekly: Double, fiveHour: Double, estimated: Bool)
    }

    /// A comparison is available earlier than a recommendation. Only a cheaper, personal
    /// alternative already eligible under the eight-week rule can pass this second check.
    public func downgradeFit(to target: String, in plans: PlanTable?) -> DowngradeFit {
        guard case .roomToSpare(.toSpare) = conclusion, case .compare(let comparison) = action,
              comparison.options.contains(where: {
                  if case .smaller(let choice, _) = $0 { return choice.rowID == target }
                  return false
              }),
              let plans, let current = plan.row, current.smaller.planId == target,
              plans.version == table?.version, plans.checked == table?.checked else { return .unknown }
        // One ratio for each limit checked, stated or derived, current, never stale or in conflict.
        guard case .value(let weeklyRatio, let weeklyBasis) = plans.ratio(
                  from: target, to: current.id, limit: "weekly", asOf: asOf),
              case .value(let fiveRatio, let fiveBasis) = plans.ratio(
                  from: target, to: current.id, limit: "five_hour", asOf: asOf),
              weeklyRatio > 1, fiveRatio > 1 else { return .unknown }

        // The eight comparable rows of the record, older rows of the plan now included (ruling
        // 13), and the open week's new readings.
        let limits = weeklyHistory.limits
        guard limits.contains(where: { $0.limit.isAccount && $0.limit.isWeekly }) else { return .notRead(.accountWeekly) }
        guard limits.contains(where: { $0.limit.isFiveHour }) else { return .notRead(.accountFiveHour) }
        let full = Double(100 - PlanCheckRules.requiredSparePercent)
        for record in limits {
            let id = record.limit
            // The share of the target's allowance, unrounded: 80 % passes, 80.01 % does not.
            let ratio = id.isWeekly ? weeklyRatio : fiveRatio
            guard id.isAccount, id.isWeekly || id.isFiveHour else { return .additionalLimits }
            // Only weeks that ran their full length: a Codex window cut short says nothing of
            // whether a smaller allowance would have lasted.
            let closed = Array(record.completed.lazy.filter(\.period.isFull).prefix(PlanCheckRules.assessmentWeeks))
            guard closed.count == PlanCheckRules.roomWeeks, closed.allSatisfy(\.covered) else { return .notWatched(id) }
            var bounds = closed.map { ($0.highPeak, id.isWeekly ? $0.atMost : 0) }
            if let open = evidence.weeks.limit(id)?.weeks.first(where: { $0.week.isOpen && $0.isRead }) {
                // The weekly sum only, as in the completed weeks: short windows renewed on
                // schedule are separate allowances, never added up.
                bounds.append((open.highPeak, id.isWeekly ? open.highSum : 0))
            }
            for (peak, sum) in bounds {
                guard let peak, peak.isFinite, let sum else { return .notWatched(id) }
                // Upper bounds may rule a switch out, never appear as measured use.
                guard peak * ratio <= full, sum * ratio <= full else { return .insufficientMargin }
            }
        }
        return .enoughRoom(weekly: weeklyRatio, fiveHour: fiveRatio,
                           estimated: weeklyBasis == .derived || fiveBasis == .derived)
    }
}
