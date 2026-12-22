import Foundation

// The recommendation (ruling 28; docs/spec/plan-check-v2.md, "The window"): one per account, from
// the conclusion already reached and the work-impact answer, never a new rule about what counts
// as evidence. Cases and numbers only; the words are the display package's.

extension PlanCheckResult {

    public struct Recommendation: Sendable, Equatable {

        public enum Heading: Sendable, Equatable {
            /// `Keep Max`.
            case keep
            /// `Keep Max for now`: thin evidence, or a caution holds a change back.
            case keepForNow
            case upgrade
            case downgrade
            case buyCredits
            /// Company pays: in place of upgrading or credits.
            case askLargerSeat
            case askHigherLimit

            /// A change of plan or of what is bought.
            public var isChange: Bool { self != .keep && self != .keepForNow }
        }

        /// The row of ruling 28 b's table, from the conclusion.
        public enum Evidence: Sendable, Equatable {
            /// Room to spare and the downgrade test as built passes.
            case downgradePasses
            /// Fits, or fits but tight, room to spare without a passing test included.
            case fits
            /// A one-off, one close week, no full period, a single block.
            case thin
            /// A limit keeps running out.
            case keepsRunningOut
        }

        /// What holds a change back: every caution as built.
        public enum Caution: Sendable, Equatable {
            /// A plan change is not settled.
            case planChanging
            /// The rows can't tell which plan this is (Max or Ultra).
            case planUnclear
            /// The provider didn't say whose readings these are.
            case notIdentified
            /// A downgrade rests on older readings taken as the plan now.
            case assumedPlan
            /// A limit the downgrade test needs was not read, or not watched throughout.
            case coverage(PlanCheckLimit, read: Bool)
        }

        /// The cell's own reason, beside the conclusion's.
        public enum Note: Sendable, Equatable {
            case none
            /// A limit keeps running out, answered Never.
            case saidNoHoldUp
            /// Fits or thin, answered Often, with no block, closing or interruption known.
            case noLimitInTheWay
            /// A limit keeps running out in half the weeks or fewer, with no answer.
            case ifItRegularlyDelays
            /// Room to spare, but limits affected work.
            case affectedWork
            /// Work was postponed or AI use cut back: no smaller plan.
            case adjustedWork
            /// A larger plan is called for and none is known, nor credits.
            case largestPlan
            case caution(Caution)
        }

        public struct Upgrade: Sendable, Equatable {
            public let rowID: String
            /// The deciding limit: `weekly`, `five_hour`, a model's weekly limit; nil for a monthly one.
            public let limit: PlanCheckLimit?
            /// The deciding limit's allowance on the larger plan over today's; nil with no ratio.
            public let ratio: Double?
            public let estimated: Bool
            /// Its monthly price less today's, in one currency; nil where not known.
            public let difference: Decimal?
            public let currency: String?
        }

        /// Credit spending recorded inside the weeks judged, above zero, below the larger plan's
        /// price difference over those same weeks: the evidence "Consider buying extra credits"
        /// needs where a larger plan exists.
        public struct Credits: Sendable, Equatable {
            public let spent: Decimal
            /// The monthly price difference.
            public let difference: Decimal
            public let currency: String
            public let rowID: String
            /// The completed weeks the spending covers; nil: the last 30 days (the 5-hour limit).
            public let weeks: Int?
        }

        public struct Spending: Sendable, Equatable {
            public let spent: Decimal
            public let currency: String
            /// The completed weeks it covers; nil: the last 30 days (the 5-hour limit).
            public let weeks: Int?
        }

        public struct Downgrade: Sendable, Equatable {
            public let rowID: String
            /// Today's monthly price less the smaller plan's.
            public let saving: Decimal?
            public let currency: String?
            /// The busiest of the eight weeks as a share of the smaller plan's weekly allowance.
            public let busiest: Double?
        }

        public let heading: Heading
        public let evidence: Evidence
        public let note: Note
        public let upgrade: Upgrade?
        public let downgrade: Downgrade?
        public let credits: Credits?
        /// Credit spending measured inside the weeks judged where the larger plan wins over credits
        /// (ruling 29 e): under Keep … for now the measured amount alone, as a reason line; under
        /// Consider upgrading beside the larger plan's price difference. Never a claim that the
        /// larger plan would have covered it.
        public var spending: Spending? = nil
        /// Why Keep … for now wins (Q1): the final heading is Keep … for now on a limit that keeps
        /// running out, answered Once or A few times, with no work held back, whatever note or
        /// caution the cell gives. The follow-up's answers that got the developer through, in the
        /// list's order; empty where none was chosen. Nil everywhere else.
        public var gotThrough: [WorkAdjustment]? = nil
        /// The follow-up said work was postponed or AI use cut back.
        public let heldBack: [WorkAdjustment]
        /// The follow-up said credits were bought, no spending is recorded, and a larger plan is
        /// known: the cost is the developer's to compare.
        public let compareCreditCost: Bool
        /// Each limit's run-outs counted in the last four weeks, whatever the conclusion, oldest
        /// first: the hits lead, and nothing says no limit was in the way.
        public let hits: [Hit]
        public var countedHit: Bool { !hits.isEmpty }

        /// One limit's counted run-outs: when each was read.
        public struct Hit: Sendable, Equatable {
            public let limit: PlanCheckLimit
            public let at: [Int]
        }
    }

    /// The recommendation, worked out once from this result and the answer it holds.
    /// `identified` false: the provider didn't say whose readings these are.
    public func recommendation(table: PlanTable?, identified: Bool = true) -> Recommendation {
        Recommending(result: self, table: table, identified: identified).decide()
    }
}

struct Recommending {
    typealias R = PlanCheckResult.Recommendation
    let result: PlanCheckResult
    let table: PlanTable?
    let identified: Bool
    /// The downgrade test's outcome where a test supplies it; nil works it out.
    var fit: PlanCheckResult.DowngradeFit? = nil

    var heldBack: [WorkAdjustment] { result.state.heldAdjustments.filter(\.blocksDowngrade) }

    /// The follow-up's answers that mean the developer got through: every one but the two that
    /// hold work back.
    var gotThrough: [WorkAdjustment] { result.state.heldAdjustments.filter { !$0.blocksDowngrade } }

    var evidence: R.Evidence { evidence(result.conclusion) }

    func evidence(_ conclusion: PlanCheckResult.Conclusion) -> R.Evidence {
        switch conclusion {
        case .roomToSpare(.toSpare):
            if case .enoughRoom = downgradeFit { return .downgradePasses }
            return .fits
        case .roomToSpare(.hadRoomButOnce):
            return .downgradePasses
        case .tightForYou:
            // The answer never makes the evidence stronger: the class is what the readings alone
            // conclude (a one-off stays thin), and room to spare is no smaller plan here.
            if let alone = result.readingsAlone, alone != .tightForYou {
                let e = evidence(alone)
                return e == .downgradePasses ? .fits : e
            }
            return result.evidence.watchedWeeks.count < PlanCheckRules.watchedWeeksNeeded ? .thin : .fits
        case .roomToSpare, .fits, .fitsButTight, .oftenTight, .monthlyOnSchedule:
            return .fits
        case .weeklyKeepsRunningOut, .fiveHourKeepsRunningOut, .modelKeepsRunningOut, .monthlyKeepsRunningOut:
            return .keepsRunningOut
        case .tooEarly, .oneLongInterruption, .modelReachedOnce, .weeklyOnce, .noPattern, .blocking,
             .stoppedWithCreditsLeft:
            return .thin
        }
    }

    // MARK: The table

    func decide() -> R {
        let answer = result.answer
        switch evidence {
        case .thin:
            return make(.keepForNow, answer == .often && !limitInTheWayKnown ? .noLimitInTheWay : .none)
        case .fits:
            if case .roomToSpare(.toSpare) = result.conclusion, case .notRead(let limit) = downgradeFit {
                return make(.keepForNow, .caution(.coverage(limit, read: false)))
            }
            if case .roomToSpare(.toSpare) = result.conclusion, case .notWatched(let limit) = downgradeFit {
                return make(.keepForNow, .caution(.coverage(limit, read: true)))
            }
            return make(.keep, answer == .often && !limitInTheWayKnown ? .noLimitInTheWay : .none)
        case .downgradePasses:
            if answer?.asksHowAdjusted == true { return make(.keep, .affectedWork) }
            if !heldBack.isEmpty { return make(.keep, .adjustedWork) }
            return change(.downgrade)
        case .keepsRunningOut:
            switch answer {
            case .never?:
                return make(.keep, .saidNoHoldUp)
            case .aFewTimes? where !heldBack.isEmpty && ranOutInTwoWeeks:
                // Work lost more than once and a limit that really recurs: Often's cell, whatever
                // credits were spent (ruling 30).
                return wantsMore()
            case .once?, .aFewTimes?:
                if credits != nil { return change(.buyCredits) }
                return make(.keepForNow)
            case .often?:
                return wantsMore()
            case .notSure?, nil:
                guard let (k, n) = counted, 2 * k > n else { return make(.keepForNow, .ifItRegularlyDelays) }
                return wantsMore()
            }
        }
    }

    func make(_ heading: R.Heading, _ note: R.Note = .none, upgrade: R.Upgrade? = nil,
              downgrade: R.Downgrade? = nil) -> R {
        // No larger plan is named under Keep or Keep … for now: Compare plans holds it there.
        var r = R(heading: heading, evidence: evidence, note: note, upgrade: upgrade, downgrade: downgrade,
                  credits: heading == .buyCredits ? credits : nil, heldBack: heldBack,
                  compareCreditCost: compareCreditCost, hits: hits)
        // Why Keep wins, from the final heading, the evidence, the answer and the follow-up alone,
        // so a caution that turned a change into Keep … for now keeps it too.
        if heading == .keepForNow, evidence == .keepsRunningOut, heldBack.isEmpty,
           result.answer == .once || result.answer == .aFewTimes {
            r.gotThrough = gotThrough
        }
        // Spending measured while the larger plan wins stays said (ruling 29 e).
        if heading == .keepForNow || heading == .upgrade, evidence == .keepsRunningOut,
           result.payer.value != .company {
            r.spending = spending
        }
        return r
    }

    /// A larger plan of the same tool; on the largest, credits where the plan has them; else Keep.
    func wantsMore() -> R {
        // While the plan is changing, no plan is "larger": nothing is suggested yet.
        if let caution = caution(change: .upgrade), caution == .planChanging {
            return make(.keepForNow, .caution(caution))
        }
        if result.payer.value == .company || larger != nil { return change(.upgrade) }
        if unclearLarger { return make(.keepForNow, .caution(.planUnclear)) }
        if creditsOffered { return change(.buyCredits) }
        // The largest only where the table says so: one row, with no larger plan.
        if let row = result.plan.row, table != nil, row.larger == .none { return make(.keep, .largestPlan) }
        return make(.keepForNow)
    }

    /// A change, held back by any caution; a company is asked in place of upgrading or credits,
    /// never for a smaller plan.
    func change(_ heading: R.Heading) -> R {
        if let caution = caution(change: heading) { return make(.keepForNow, .caution(caution)) }
        if result.payer.value == .company {
            guard heading != .downgrade, case .request(let request) = result.action else { return make(.keepForNow) }
            let seat = request.asks.contains { if case .largerSeat = $0 { return true } else { return false } }
            return make(seat && heading == .upgrade ? .askLargerSeat : .askHigherLimit)
        }
        switch heading {
        case .upgrade: return make(.upgrade, upgrade: upgrade)
        case .downgrade: return make(.downgrade, downgrade: downgrade)
        default: return make(heading)
        }
    }

    // MARK: Cautions

    /// Every caution as built that holds a change back, the first that applies.
    func caution(change: R.Heading) -> R.Caution? {
        if case .none(.pendingChange?) = result.action { return .planChanging }
        if result.plan.pending != nil || result.plan.contested != nil { return .planChanging }
        if !identified { return .notIdentified }
        // Older readings taken as the plan now hold back a downgrade only (ruling 35 as narrowed):
        // a word without its tier may have meant a larger tier then, and a smaller plan that looks
        // safe on those weeks may not be. Elsewhere the window says the assumption beside the result.
        if change == .downgrade, result.weeklyHistory.assumedPlan != nil { return .assumedPlan }
        return nil
    }

    // MARK: Facts from the result

    var decidingLimit: PlanCheckLimit? {
        switch result.conclusion {
        case .weeklyKeepsRunningOut: return .accountWeekly
        case .fiveHourKeepsRunningOut: return .accountFiveHour
        case .modelKeepsRunningOut: return result.evidence.modelLimit
        default: return nil
        }
    }

    /// A block, a closing or an interruption is known in the result: the readings do show a
    /// limit in the way, whatever the evidence class.
    var limitInTheWayKnown: Bool {
        for conclusion in [result.conclusion] + [result.readingsAlone].compactMap({ $0 }) {
            switch conclusion {
            case .blocking, .stoppedWithCreditsLeft, .oneLongInterruption, .modelReachedOnce, .weeklyOnce:
                return true
            default: break
            }
        }
        let e = result.evidence
        return countedHit || result.block != nil || e.creditsLeft != nil || !e.closings.isEmpty || !e.stops.isEmpty
            || !e.blocks.isEmpty
    }

    /// Any limit's run-out in the last four weeks, new readings or counted older ones: before two
    /// watched weeks too, where the conclusion is still too early to name it.
    var countedHit: Bool { !hits.isEmpty }

    /// The same, by limit, in the order the readings name the limits.
    var hits: [R.Hit] {
        let weeks = result.evidence.weeks
        let now = Int(result.asOf.timeIntervalSince1970)
        let weekly = weeks.limits.first { $0.id.isAccount && $0.id.isWeekly }
        let start = weekly.flatMap { LimitWeeks.recentCompleted($0.weeks).last?.week.start }
            ?? now - PlanCheckRules.recentWeeks * PlanCheckRules.weekSeconds
        var found: [(PlanCheckLimit, [Int])] = []
        func add(_ limit: PlanCheckLimit, _ at: [Int]) {
            guard !at.isEmpty else { return }
            if let i = found.firstIndex(where: { $0.0 == limit }) { found[i].1 += at } else { found.append((limit, at)) }
        }
        for limit in weeks.limits { add(limit.id, limit.runOuts.filter { $0 >= start && $0 <= now }) }
        for record in result.weeklyHistory.limits {
            let slots = [record.open].compactMap { $0 } + record.completed.prefix(PlanCheckRules.recentWeeks)
            add(record.limit, slots.compactMap { slot in slot.hit.flatMap { $0.claim.counts ? $0.at : nil } })
        }
        return found.map { .init(limit: $0.0, at: Array(Set($0.1)).sorted()) }
    }

    /// The weeks a weekly or model limit ran out in, out of its completed weeks counted; nil for
    /// the 5-hour limit (counted in days) and a monthly one (in months). Weeks a reset got
    /// through are not run-outs.
    var counted: (Int, Int)? {
        switch result.conclusion {
        case .weeklyKeepsRunningOut(_, let weeks):
            guard let limit = result.evidence.weeks.limits.first(where: { $0.id.isAccount && $0.id.isWeekly })
            else { return nil }
            let n = LimitWeeks.recentCompleted(limit.weeks).count
            return n > 0 ? (weeks, n) : nil
        case .modelKeepsRunningOut(_, let weeks):
            guard let id = result.evidence.modelLimit,
                  let limit = result.evidence.weeks.counting.first(where: { $0.id == id }) else { return nil }
            let n = LimitWeeks.recentCompleted(limit.weeks).count
            return n > 0 ? (weeks, n) : nil
        default:
            return nil
        }
    }

    /// The deciding limit really ran out in at least two completed weeks: a week a reset got
    /// through is not a run-out. The 5-hour and monthly limits recur by their own tests.
    var ranOutInTwoWeeks: Bool {
        switch result.conclusion {
        case .weeklyKeepsRunningOut(_, let ranOut): return ranOut >= PlanCheckRules.recurringWeeks
        case .modelKeepsRunningOut(_, let weeks): return weeks >= PlanCheckRules.recurringWeeks
        case .fiveHourKeepsRunningOut, .monthlyKeepsRunningOut: return true
        default: return false
        }
    }

    var options: [PlanCheckResult.Option] {
        if case .compare(let c) = result.action { return c.options }
        return []
    }

    /// Credits where the comparison offers them and the spending recorded inside the weeks judged
    /// is above zero and below the next larger plan's price difference over those same weeks, in
    /// one currency. Option order alone, a $0 reading or a new month's first dollar is no evidence.
    var credits: R.Credits? {
        guard creditsOffered, let up = upgrade, let difference = up.difference, let currency = up.currency,
              let judged, let spent = result.evidence.monthly.creditSpend(from: judged.start, to: judged.end,
                                                                         currency: currency),
              spent > 0 else { return nil }
        let month = Decimal(365.25 / 12 * 86_400)
        guard spent < difference * Decimal(judged.end - judged.start) / month else { return nil }
        return .init(spent: spent, difference: difference, currency: currency, rowID: up.rowID, weeks: judged.weeks)
    }

    /// Credit spending recorded inside the weeks judged, above zero, in the larger plan's currency
    /// where one is priced, else in the plan's own: what was spent, whatever it is weighed against.
    var spending: R.Spending? {
        guard let judged else { return nil }
        let currency = upgrade?.currency ?? price?.1 ?? result.plan.price?.currency
        guard let currency,
              let spent = result.evidence.monthly.creditSpend(from: judged.start, to: judged.end, currency: currency),
              spent > 0 else { return nil }
        return .init(spent: spent, currency: currency, weeks: judged.weeks)
    }

    /// The stretch the deciding limit was judged over: its recent completed weeks, or the 5-hour
    /// limit's 30 days; nil for a monthly limit.
    var judged: (start: Int, end: Int, weeks: Int?)? {
        let weeks: [LimitWeeks.LimitWeek]
        switch result.conclusion {
        case .weeklyKeepsRunningOut:
            guard let limit = result.evidence.weeks.limits.first(where: { $0.id.isAccount && $0.id.isWeekly })
            else { return nil }
            weeks = LimitWeeks.recentCompleted(limit.weeks)
        case .modelKeepsRunningOut:
            guard let id = result.evidence.modelLimit,
                  let limit = result.evidence.weeks.counting.first(where: { $0.id == id }) else { return nil }
            weeks = LimitWeeks.recentCompleted(limit.weeks)
        case .fiveHourKeepsRunningOut:
            return (result.evidence.periodStart, Int(result.asOf.timeIntervalSince1970), nil)
        default:
            return nil
        }
        guard let newest = weeks.first, let oldest = weeks.last else { return nil }
        return (oldest.week.start, newest.week.end, weeks.count)
    }

    var compareCreditCost: Bool {
        result.state.heldAdjustments.contains(.boughtCredits) && result.evidence.monthly.creditsThisMonth == nil
            && result.payer.value != .company && tableLarger
    }

    /// The plan table names a next larger plan for this one row, whatever the action offers.
    var tableLarger: Bool {
        guard let id = result.plan.row?.larger.planId else { return false }
        return table?.row(id) != nil
    }

    var creditsOffered: Bool { options.contains(.credits) }

    /// The next larger plan of the same tool, named by its row.
    var larger: (choice: PlanCheckResult.PlanChoice, rowID: String)? {
        for option in options {
            if case .larger(let choice, _, nil) = option, let id = choice.rowID { return (choice, id) }
        }
        return nil
    }

    /// A larger plan only if the developer is on a given row: which plan is unclear.
    var unclearLarger: Bool {
        options.contains { if case .larger(_, _, let ifOn) = $0 { return ifOn != nil } else { return false } }
    }

    var downgradeFit: PlanCheckResult.DowngradeFit {
        if let fit { return fit }
        guard let target = result.plan.row?.smaller.planId else { return .unknown }
        return result.downgradeFit(to: target, in: table)
    }

    /// Today's monthly price: the entered one where it belongs to this plan and payer, else the
    /// list price.
    var price: (Decimal, String)? {
        if let entered = result.state.enteredPrice, entered.belongs(to: result.plan, payer: result.payer.value),
           let value = entered.value {
            return (value, entered.currency)
        }
        if let p = result.plan.price, let value = p.value { return (value, p.currency) }
        return nil
    }

    var upgrade: R.Upgrade? {
        guard let (choice, id) = larger else { return nil }
        let limit = decidingLimit
        var ratio: Double?
        var estimated = false
        if let current = result.plan.row?.id, let table, let limit {
            let lookup = limit.isAccount
                ? table.ratio(from: current, to: id, limit: limit.isFiveHour ? "five_hour" : "weekly", asOf: result.asOf)
                : table.modelRatio(current: current, target: id, model: limit.model ?? "", asOf: result.asOf)
            if case .value(let r, let basis) = lookup {
                ratio = r
                // A model's ratio is always an estimate (ruling 28 e).
                estimated = basis == .derived || !limit.isAccount
            }
        }
        var difference: Decimal?
        var currency: String?
        if let target = choice.price, let value = target.value, let (mine, unit) = price, unit == target.currency {
            difference = value - mine
            currency = unit
        }
        return .init(rowID: id, limit: limit, ratio: ratio, estimated: estimated, difference: difference,
                     currency: currency)
    }

    var downgrade: R.Downgrade? {
        for option in options {
            guard case .smaller(let choice, let difference) = option, let id = choice.rowID else { continue }
            var saving = difference
            var currency = choice.price?.currency
            if saving == nil, let target = choice.price?.value, let (mine, unit) = price, unit == choice.price?.currency {
                saving = mine - target
                currency = unit
            }
            var busiest: Double?
            if case .enoughRoom(let weekly, _, _) = downgradeFit,
               let record = result.weeklyHistory.record(.accountWeekly) {
                let peaks = record.completed.filter(\.period.isFull).prefix(PlanCheckRules.assessmentWeeks)
                    .compactMap(\.highPeak)
                busiest = peaks.max().map { $0 * weekly }
            }
            return .init(rowID: id, saving: saving, currency: currency, busiest: busiest)
        }
        return nil
    }
}
