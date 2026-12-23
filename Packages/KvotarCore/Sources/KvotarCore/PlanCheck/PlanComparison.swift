import Foundation

/// Compare plans (docs/spec/plan-check-v2.md, "Compare plans"): what each week of the account's
/// record would have used of another allowance. Pure: the record, a range, a target and the plan
/// table in, values without words out. The range only chooses the weeks shown; it never changes
/// the main assessment, the recommendation or the request, which never read it.
public enum PlanComparison {

    public enum Range: Int, Sendable, Equatable, CaseIterable {
        case four = 4, eight = 8, twelve = 12
    }

    public enum Target: Sendable, Equatable {
        /// A plan table row.
        case plan(String)
        /// A share of today's weekly allowance, in percent: 75 is three quarters of it.
        case custom(percent: Double)
    }

    /// Where a figure stands against the target, compared before any scaling or rounding.
    public enum Relation: Sendable, Equatable { case below, equal, above }

    /// One week's use as a share of the target's allowance for one limit, in percent, unrounded.
    public struct Share: Sendable, Equatable {
        /// The proven minimum's share.
        public let value: Double
        /// Only a lower bound: more may have been used (a gap, a cap, a refill not proven).
        public let atLeast: Bool
        /// Rests on a derived ratio, or on readings whose plan is uncertain ("assuming your
        /// allowance was the same then").
        public let estimated: Bool
        /// The readings' plan is uncertain (ruling 8): never a reason for or against a change.
        public let assumed: Bool
        /// The proven minimum against the target.
        public let versusTarget: Relation
        /// The most the week could have used against the target; nil where that is unknown.
        public let mostVersusTarget: Relation?

        public init(value: Double, atLeast: Bool, estimated: Bool, assumed: Bool,
                    versusTarget: Relation, mostVersusTarget: Relation?) {
            self.value = value
            self.atLeast = atLeast
            self.estimated = estimated
            self.assumed = assumed
            self.versusTarget = versusTarget
            self.mostVersusTarget = mostVersusTarget
        }
    }

    public struct Week: Sendable, Equatable {
        public let limit: PlanCheckLimit
        public let period: LimitWeeks.Week
        /// Nil: a gap, which stays a gap, or a limit no ratio projects (`projected`).
        public let share: Share?
        /// The week hit its limit on the current plan: demand above it is not known.
        public let capped: Bool
        /// A saved reset the provider proves kept the limit open: not full, but demand above the
        /// proven use is not known.
        public let rescued: Bool
        public let covered: Bool
        /// A ratio or the custom share applies to the limit; false for a model limit of a named
        /// plan, or a limit the target does not have.
        public let projected: Bool
        /// The proven minimum as a share of today's allowance, unscaled: over 100, the current
        /// plan was not enough that week. Nil with no figure.
        public let use: Double?
        /// The target's allowance of this limit as a share of today's, in percent, from the same
        /// scale as `share`: `use` against it is `share`. Nil where the limit is not projected.
        public let allowance: Double?
    }

    /// Something that could change the outcome.
    public enum Unknown: Sendable, Equatable {
        /// No current ratio for this limit and pair.
        case noRatio(limit: String, PlanTable.RatioLookup.Missing)
        /// The ratio is derived from two published figures: an estimate.
        case estimatedRatio(limit: String)
        /// The target has no such limit, on a condition (`verified_account`): never "unlimited".
        case absentLimit(limit: String, condition: String)
        /// A model the target pays for with credits: its charges are not known.
        case creditOnlyModel(String)
        /// A model limit on record no ratio can predict: its weeks are shown, not projected.
        case modelLimit(String)
        /// A limit the target is compared on that was never read: missing, not unused.
        case notRead(limit: String)
        /// One limit's weeks in the range with no figure, on its own dates.
        case gaps(limit: PlanCheckLimit, Int)
        /// Weeks that hit a limit on record: demand above it unknown.
        case capped(Int)
        /// Weeks a saved reset kept open: not full, but demand above the proven use unknown.
        case rescued(Int)
        /// Weeks of the range in which a limit of today's plan the target doesn't project was not
        /// watched throughout: whether today's plan was enough on it is not known.
        case notWatched(limit: PlanCheckLimit, weeks: Int)
        /// Weeks whose figure is only a lower bound or not fully watched.
        case weakCoverage(Int)
        /// Weeks whose most is unknown, or could reach the target.
        case upperBoundUnknown(Int)
        /// Weeks shown on the assumption that the allowance then was today's.
        case assumedPlan(Int)
        /// The open week already hit a limit, or closed access.
        case openWeek(PlanCheckLimit)
        /// A saved reset already refilled the limit in the open week: past pressure, access open now.
        case openWeekRescued(PlanCheckLimit)
        /// The open week's proven use already passed today's allowance, across a reset.
        case openWeekExceeded(PlanCheckLimit)
        /// Prices not in one currency, interval and payer, or not known.
        case priceNotComparable
        /// Weeks whose proven use passed today's allowance: the current plan was not enough.
        case currentExceeded(Int)
        /// The open week already reached 90% or more at some point, kept apart from the completed
        /// weeks: `percent` is the highest reading or, where `acrossResets`, the proven use across
        /// a reset; never the reading now.
        case openWeekNearlyFull(PlanCheckLimit, percent: Double, acrossResets: Bool)
        /// The developer said limits often disrupted their work.
        case disruptionReported
        /// A plan change is not settled: nothing that needs today's tier or price.
        case planChanging
    }

    public enum Outcome: Sendable, Equatable {
        /// A recorded minimum exceeds the target: the limit, the weeks affected, the worst.
        case tooSmall(limit: PlanCheckLimit, weeks: Int, worst: Week)
        /// The busiest week would use the full allowance, exactly.
        case full(limit: PlanCheckLimit, worst: Week)
        /// Every weekly figure shown fits; the unknowns name what is unresolved, and
        /// `fitsEveryLimit` says whether anything is.
        case fits(busiest: Week?)
        /// Capped, weakly covered, an upper bound that could reach the target, a limit full now or
        /// in the range: the observed minimum, no reassurance.
        case demandUnknown(minimum: Week?)
        /// A larger plan whose busiest comparable week would use under half of it, with the
        /// current plan already enough on every limit (decision rule 3).
        case oversized(busiest: Week)
        /// No usable period.
        case noUsablePeriods
    }

    public struct Result: Sendable, Equatable {
        public let target: Target
        public let range: Range
        /// Newest first, every limit on record, the range's completed weeks.
        public let weeks: [Week]
        public let outcome: Outcome
        /// The limit that decides the outcome.
        public let deciding: PlanCheckLimit?
        /// Weeks over the target on the deciding limit, newest first.
        public let affected: [LimitWeeks.Week]
        public let worst: Week?
        public let unknowns: [Unknown]
        /// Monthly target price less the current one, only in one currency, interval and payer.
        public let priceDifference: Decimal?
        /// The plan assumed for older readings the weeks rest on (ruling 13), to be said once
        /// beside the result; nil where none is.
        public let assumedPlan: String?
        /// The whole plan fits: `fits` with no limit unread, unprojected or without a ratio, no
        /// gap, no assumed week and no figure whose most is unknown. Never while a model limit ran out or is unknown (ruling 10).
        public var fitsEveryLimit: Bool {
            guard case .fits = outcome else { return false }
            return !unknowns.contains { unknown in
                switch unknown {
                case .noRatio, .modelLimit, .notRead, .gaps, .assumedPlan, .creditOnlyModel,
                     .upperBoundUnknown, .currentExceeded, .openWeekNearlyFull, .disruptionReported,
                     .planChanging, .notWatched, .openWeekExceeded, .openWeekRescued, .rescued: return true
                default: return false
                }
            }
        }
    }

    /// How one limit's use is set against the target: a custom share of today's allowance, or
    /// the ratio of today's allowance to the target's.
    struct Scale {
        let percent: Double?
        let ratio: Double?
        let estimated: Bool

        /// The target's allowance as a share of today's, in percent.
        var allowance: Double? {
            if let percent { return percent }
            guard let ratio, ratio > 0 else { return nil }
            return 100 / ratio
        }

        func share(_ use: Double) -> Double {
            if let percent { return use * 100 / percent }
            return use * (ratio ?? 0)
        }

        /// Compared unscaled against a custom share, so 78 against 78 is equal.
        func relation(_ use: Double) -> Relation {
            let (x, y) = percent.map { (use, $0) } ?? (use * (ratio ?? 0), 100)
            return x > y ? .above : x == y ? .equal : .below
        }
    }

    /// The comparison. `current` is the plan on record; nil compares a custom target only.
    /// `price` and `payer` are what the account pays now, an entered price included; nil takes
    /// the current row's list price and payer. `settled` false: a plan change is open, so no
    /// claim rests on today's tier or price.
    public static func compare(history: PlanCheckHistory, current given: PlanTable.Row?, target: Target,
                               range: Range, table: PlanTable?, asOf: Date,
                               price givenPrice: PlanTable.Price? = nil, payer: PlanTable.Payer? = nil,
                               settled: Bool = true) -> Result {
        var unknowns: [Unknown] = []
        let current = settled ? given : nil
        let price = settled ? givenPrice : nil
        if !settled { unknowns.append(.planChanging) }
        var scales: [PlanCheckLimit: Scale] = [:]
        // Every limit the account reports; a named plan is also compared on both account limits,
        // read or not.
        var compared = history.limits.map(\.limit)
        var targetRow: PlanTable.Row?
        switch target {
        case .custom(let percent):
            if percent > 0, percent.isFinite {
                for limit in compared { scales[limit] = Scale(percent: percent, ratio: nil, estimated: false) }
            }
        case .plan(let id):
            targetRow = table?.row(id)
            for limit in [PlanCheckLimit.accountWeekly, .accountFiveHour] where !compared.contains(limit) {
                compared.append(limit)
            }
            for limit in compared {
                guard limit.isAccount else {
                    // A model's own ratio where the table has one for the pair (ruling 28 e:
                    // Fable, Max → Ultra), always an estimate; every other stays unprojected.
                    if limit.isWeekly, let model = limit.model, let current, let table,
                       case .value(let r, _) = table.modelRatio(current: current.id, target: id, model: model,
                                                                asOf: asOf) {
                        scales[limit] = Scale(percent: nil, ratio: 1 / r, estimated: true)
                        unknowns.append(.estimatedRatio(limit: "\(model) weekly"))
                    } else {
                        unknowns.append(.modelLimit(limit.model ?? ""))
                    }
                    continue
                }
                let name = limit.tableName ?? ""
                if let absent = table?.absentLimits.first(where: { $0.plan == id && $0.limit == name }) {
                    unknowns.append(.absentLimit(limit: name, condition: absent.condition))
                    continue
                }
                guard let current, let table else {
                    unknowns.append(.noRatio(limit: name, .missing))
                    continue
                }
                switch table.ratio(from: id, to: current.id, limit: name, asOf: asOf) {
                case .value(let r, let basis):
                    scales[limit] = Scale(percent: nil, ratio: r, estimated: basis == .derived)
                    if basis == .derived { unknowns.append(.estimatedRatio(limit: name)) }
                case .none(let why):
                    unknowns.append(.noRatio(limit: name, why))
                }
            }
            for model in table?.creditOnlyModels.filter({ $0.plan == id }).map(\.model) ?? [] {
                unknowns.append(.creditOnlyModel(model))
            }
        }

        // Every limit that applies to the plan now and was never read: missing, not unused, for
        // a custom target and for a limit the target lacks alike, since today's own allowance of
        // it is not known to suffice.
        for limit in history.applicableLimits.sorted()
        where history.record(limit) == nil {
            unknowns.append(.notRead(limit: limit.tableName ?? ""))
        }

        // The range's completed weeks of every limit on record, newest first. A limit the plan
        // doesn't have and nothing ever reported (the weekly limit of a monthly-only account) has
        // no weeks to compare: it is not a gap.
        let records = history.limits.filter { record in
            compared.contains(record.limit)
                && (history.applicableLimits.contains(record.limit)
                    || ([record.open].compactMap { $0 } + record.completed).contains { $0.missing == nil })
        }
        var weeks: [Week] = []
        for record in records {
            for row in record.completed.prefix(range.rawValue) {
                weeks.append(week(row, limit: record.limit, scale: scales[record.limit]))
            }
        }

        let projected = weeks.filter(\.projected)
        let shown = projected.filter { $0.share != nil }
        let counting = shown.filter { !($0.share?.assumed ?? true) }
        let distinct = { (list: [Week]) in Set(list.map(\.period)).count }
        // Gaps, each limit on its own dates: a model's weeks never add to the account's.
        for record in records {
            let k = projected.filter { $0.limit == record.limit && $0.share == nil }.count
            if k > 0 { unknowns.append(.gaps(limit: record.limit, k)) }
        }
        let gaps = projected.contains { $0.share == nil }
        // A hit on any limit on record, projected or not: demand above it is not known.
        let capped = distinct(weeks.filter(\.capped))
        if capped > 0 { unknowns.append(.capped(capped)) }
        // A saved reset kept a week open: not full, but how much more would have been used is not.
        let rescued = distinct(weeks.filter { $0.rescued && !$0.capped })
        if rescued > 0 { unknowns.append(.rescued(rescued)) }
        // Today's plan on its own: an account limit the target doesn't project still has to have
        // been watched in every week, or whether today's plan was enough on it is unknown.
        for record in records where record.limit.isAccount && scales[record.limit] == nil {
            let watched = record.completed.prefix(range.rawValue).filter(\.covered).count
            if watched < range.rawValue { unknowns.append(.notWatched(limit: record.limit, weeks: range.rawValue - watched)) }
        }
        // Each fact once: a full or rescued week is said as that, not also as weakly covered or
        // without a most.
        let plain = { (w: Week) in !w.capped && !w.rescued }
        let weak = distinct(shown.filter { plain($0) && ($0.share?.atLeast == true || !$0.covered) })
        if weak > 0 { unknowns.append(.weakCoverage(weak)) }
        let unbounded = counting.filter { $0.share?.mostVersusTarget != .below }
        let unboundedPlain = distinct(unbounded.filter(plain))
        if unboundedPlain > 0 { unknowns.append(.upperBoundUnknown(unboundedPlain)) }
        let assumed = distinct(shown.filter { $0.share?.assumed == true })
        if assumed > 0 { unknowns.append(.assumedPlan(assumed)) }
        // The open week, apart: a limit full or access closed now contradicts any reassurance; a
        // saved reset that refilled it is past pressure with access open now, said as that.
        let openPressure = history.limits.compactMap { record -> PlanCheckLimit? in
            guard let open = record.open else { return nil }
            let full = open.hit?.claim.counts == true || open.closedAccess
                || (open.observed ?? 0) >= PlanCheckRules.fullPercent
            if full { unknowns.append(.openWeek(record.limit)) }
            else if open.rescued { unknowns.append(.openWeekRescued(record.limit)) }
            return full || open.rescued ? record.limit : nil
        }
        // Today's allowance on its own (decision rule 3): a week whose proven use passed it, an
        // open week already nearly full, or work often disrupted. Kept apart from the counts.
        let exceeded = distinct(weeks.filter { !($0.share?.assumed ?? false) && ($0.use ?? 0) > PlanCheckRules.fullPercent })
        if exceeded > 0 { unknowns.append(.currentExceeded(exceeded)) }
        // The open week's minimum: its highest counted reading and, for a weekly limit, its
        // proven use across resets, not only the reading now.
        for record in history.limits where !openPressure.contains(record.limit) {
            guard let open = record.open else { continue }
            let peak = [open.observed, open.countedPeak].compactMap { $0 }.max() ?? 0
            let sum = record.limit.isWeekly ? open.atLeast ?? 0 : 0
            let least = max(peak, sum)
            if least > PlanCheckRules.fullPercent { unknowns.append(.openWeekExceeded(record.limit)) }
            else if least >= PlanCheckRules.tightPercent {
                unknowns.append(.openWeekNearlyFull(record.limit, percent: least, acrossResets: sum > peak))
            }
        }
        if history.answer == .often { unknowns.append(.disruptionReported) }
        let difference = settled ? priceDifference(price: price ?? current?.price, payer: payer ?? current?.payer,
                                                   target: targetRow) : nil
        if case .plan = target, difference == nil { unknowns.append(.priceNotComparable) }

        // The deciding limit: the one with the most weeks over, then the highest share.
        let busiest = { (list: [Week]) in list.max { ($0.share?.value ?? -1) < ($1.share?.value ?? -1) } }
        let over = counting.filter { $0.share?.versusTarget == .above }
        let exactlyFull = counting.filter { $0.share?.versusTarget == .equal && $0.share?.atLeast == false }
        let outcome: Outcome
        var deciding: PlanCheckLimit?
        var affected: [LimitWeeks.Week] = []
        var worst: Week?
        if !over.isEmpty {
            let byLimit = Dictionary(grouping: over, by: \.limit)
            let limit = byLimit.max { a, b in
                (a.value.count, busiest(a.value)?.share?.value ?? 0) < (b.value.count, busiest(b.value)?.share?.value ?? 0)
            }!.key
            let mine = byLimit[limit] ?? []
            worst = busiest(mine)
            deciding = limit
            affected = mine.map(\.period)
            outcome = .tooSmall(limit: limit, weeks: mine.count, worst: worst!)
        } else if let top = busiest(exactlyFull) {
            worst = top
            deciding = top.limit
            affected = exactlyFull.filter { $0.limit == top.limit }.map(\.period)
            outcome = .full(limit: top.limit, worst: top)
        } else if shown.isEmpty {
            outcome = .noUsablePeriods
        } else {
            // A fit rests on weeks that ran their full length: a Codex window cut short is shown,
            // but says nothing of whether the target would have lasted a whole week.
            let full = counting.filter(\.period.isFull)
            worst = busiest(full) ?? busiest(counting) ?? busiest(shown)
            deciding = worst?.limit
            let weekly = counting.filter { $0.limit.isAccount && $0.limit.isWeekly }
            // Reassurance needs every measured weekly figure's most below the target, no hit in
            // the range on any limit, and nothing full now. A shorter limit whose most is unknown
            // is named, and keeps the whole plan from fitting, but the weekly figures still fit.
            // With no week that ran its full length, the minimum is all there is (ruling 23d).
            if weekly.isEmpty || unbounded.contains(where: { $0.limit.isWeekly }) || capped > 0 || rescued > 0
                || !openPressure.isEmpty || !weekly.contains(where: \.period.isFull) {
                outcome = .demandUnknown(minimum: worst)
            } else if case .plan = target, let top = worst,
                      scales.values.allSatisfy({ ($0.ratio ?? 1) < 1 }), !scales.isEmpty,
                      unknowns.allSatisfy(allowsOversized), !gaps,
                      projected.filter(\.period.isFull).allSatisfy({ $0.share != nil && $0.covered && $0.share?.atLeast == false }),
                      Set(projected.map(\.limit)).allSatisfy({ limit in
                          projected.filter { $0.limit == limit }.count >= range.rawValue }),
                      !full.isEmpty,
                      (top.share?.value ?? 100) < 50 {
                outcome = .oversized(busiest: top)
            } else {
                outcome = .fits(busiest: worst)
            }
        }
        return Result(target: target, range: range, weeks: weeks, outcome: outcome, deciding: deciding,
                      affected: affected, worst: worst, unknowns: unknowns, priceDifference: difference,
                      assumedPlan: history.assumedPlan)
    }

    /// Decision rule 3: an oversized upgrade needs nothing unresolved but an estimate or a price.
    static func allowsOversized(_ unknown: Unknown) -> Bool {
        switch unknown {
        case .estimatedRatio, .absentLimit, .priceNotComparable: return true
        default: return false
        }
    }

    /// One row's share: the proven minimum times the scale. The minimum is the highest of the
    /// new reading, an older reading counted on the plan now, and the proven sum across resets
    /// (weekly limits); the most is the row's upper bound for a weekly limit, and the minimum
    /// itself for a shorter one only where watched. A capped week has no most.
    static func week(_ row: PlanCheckHistory.Week, limit: PlanCheckLimit, scale: Scale?) -> Week {
        let counted = row.earlierClaim?.counts == true ? row.earlierPeak?.percent : nil
        // A cap holds in every slot it touches: a run-out begun in an earlier slot and still full
        // here is counted once, but demand above it is unknown here too.
        let full = [row.observed, counted].contains { ($0 ?? 0) >= PlanCheckRules.fullPercent }
        let capped = row.hit?.claim.counts == true || row.closedAccess || full
        // A saved reset kept the limit open: demand above the proven use is unknown, so no most.
        let rescued = row.rescued
        guard let scale else {
            return Week(limit: limit, period: row.period, share: nil, capped: capped, rescued: rescued,
                        covered: row.covered, projected: false, use: nil, allowance: nil)
        }
        let sum = limit.isWeekly ? row.atLeast : nil
        var low = [row.observed, counted, sum].compactMap { $0 }.max()
        var assumed = false
        if low == nil, row.earlierClaim == .uncertain, let peak = row.earlierPeak {
            low = peak.percent
            assumed = true
        }
        guard let low else {
            return Week(limit: limit, period: row.period, share: nil, capped: capped, rescued: rescued,
                        covered: row.covered, projected: true, use: nil, allowance: scale.allowance)
        }
        let most: Double? = capped || rescued || assumed ? nil
            : limit.isWeekly ? row.atMost.map { max($0, low) }
            : row.covered ? low : nil
        return Week(limit: limit, period: row.period,
                    share: Share(value: scale.share(low), atLeast: most != low,
                                 estimated: scale.estimated || assumed, assumed: assumed,
                                 versusTarget: scale.relation(low), mostVersusTarget: most.map(scale.relation)),
                    capped: capped, rescued: rescued, covered: row.covered, projected: true, use: low,
                    allowance: scale.allowance)
    }

    /// The target's monthly price less what the account pays now, only where both are known, in
    /// one currency, both monthly, and paid by the same payer. An entered price is monthly.
    static func priceDifference(price: PlanTable.Price?, payer: PlanTable.Payer?,
                                target: PlanTable.Row?) -> Decimal? {
        guard let price, let payer, let target, let b = target.price, price.currency == b.currency,
              payer == target.payer, payer != .unknown, let x = price.value, let y = b.value else { return nil }
        return y - x
    }

    static func priceDifference(current: PlanTable.Row?, target: PlanTable.Row?) -> Decimal? {
        priceDifference(price: current?.price, payer: current?.payer, target: target)
    }
}

extension PlanCheckResult {
    /// Compare plans for this account: its record, its plan on record, and what it pays now (an
    /// entered price that belongs to the plan, else the list price) by whoever pays.
    public func compare(target: PlanComparison.Target, range: PlanComparison.Range = .eight,
                        table: PlanTable?) -> PlanComparison.Result {
        let entered = state.enteredPrice.flatMap { $0.belongs(to: plan, payer: payer.value) ? $0 : nil }
        let price = entered.map { PlanTable.Price(amount: $0.amount, currency: $0.currency, from: "", until: nil) }
            ?? plan.price
        return PlanComparison.compare(history: weeklyHistory, current: plan.row, target: target, range: range,
                                      table: table, asOf: asOf, price: price, payer: payer.value,
                                      settled: plan.pending == nil && plan.contested == nil)
    }
}
