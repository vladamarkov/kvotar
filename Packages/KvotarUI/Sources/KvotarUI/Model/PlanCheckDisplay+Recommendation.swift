import Foundation
import KvotarCore

// The recommendation's words (ruling 28): the heading, its reason lines and "What to do", from the
// one value Core works out. The heading names the account's own plan only; a target plan's name,
// what it gives and what it costs are said in "What to do" alone.

extension PlanCheckPanel {
    public struct Recommendation: Sendable, Equatable {
        /// The icon beside the heading.
        public enum Kind: Sendable, Equatable {
            /// `Keep Max`: a check mark.
            case keep
            /// `Keep Max for now`: a clock.
            case wait
            /// A change: a warning triangle.
            case change
        }
        public let kind: Kind
        /// `Keep Max`, `Keep Max for now`, `Consider upgrading`, …
        public let heading: String
        /// While access is blocked, or stopped with credits left: the finding is said first, above
        /// the heading (ruling 28 b).
        public let urgent: Bool
        /// The cell's own reason lines, after the finding: `You said limits didn’t hold up your
        /// work.`, `You postponed work because of limits.`
        public let notes: [String]
        /// The facts the reason starts with, in one order whatever the answer and the conclusion:
        /// every counted hit of the last four weeks, a window that ended early at 90 % or more,
        /// the open week's warning, the busiest week. `Fable ran out in 2 of the last 4 weeks.`,
        /// `Your busiest week used 74% of the weekly limit.` Empty: the finding leads.
        public let facts: [String]
        /// The finding's sentences the facts say again, left out of the reason lines.
        public let restated: [String]
        /// The facts stand in for the finding (a limit that keeps running out), rather than
        /// before it.
        public let factsReplaceFinding: Bool
        /// Why, for the Overview card: the first fact (else the finding), then the cell's first
        /// note; a condition is never first. While blocked, the finding comes first.
        public let reason: String
        /// The paragraph under `What to do`, under a `Consider …` heading only; nil where there is
        /// nothing to add to the buttons.
        public let whatToDo: String?

        /// `Keep …` or `Keep … for now`: no `What to do` box, one Compare plans button.
        public var isKeep: Bool { kind != .change }
    }

    /// Whether the tab shows the recommendation: not on an expired result.
    public func recommendationShown(current: Bool) -> Bool { current }

    /// The sentences of the `What to do` box: under a `Consider …` heading only, never on an
    /// expired result.
    public func whatToDoSentences(current: Bool) -> [String] {
        guard recommendationShown(current: current), !recommendation.isKeep else { return [] }
        return [recommendation.whatToDo, compareLead].compactMap { $0 }
    }

    /// The popover row's reason (ruling 37): under a `Consider …` heading only, the first of the
    /// reason lines the tab shows under that heading; nil under Keep, Keep for now, a block, or
    /// where the row gives no advice.
    public var popoverReason: String? {
        guard let line, line.icon == nil, recommendation.kind == .change else { return nil }
        return reasonLines(showFinding: !(blockBox != nil || recommendation.urgent)).first
    }

    /// The box and its title are drawn only with a sentence in it, never over buttons alone.
    public func whatToDoShown(current: Bool) -> Bool { !whatToDoSentences(current: current).isEmpty }
}

extension PlanCheckResult.Recommendation.Note {
    /// The note names the answer itself: no second line says it.
    var saysAnswer: Bool { self == .saidNoHoldUp || self == .affectedWork }
}

extension PlanCheckDisplay {

    public static let whatToDoTitle = "What to do"

    /// The dated line's words for an answer of A few times or Often: `On Mar 16 you said limits
    /// made you change or delay work often.` Where the finding says it, it is the one line that
    /// says the answer.
    static let datedAnswer = "you said limits made you change or delay work"

    /// Why Keep … for now wins when a limit keeps running out and no work was held back: the
    /// follow-up's answers that got the developer through, or that none held work back.
    static func gotThroughLine(_ list: [WorkAdjustment]) -> String {
        let ways = list.compactMap { adjustment -> String? in
            switch adjustment {
            case .waitedForReset: return "waiting for a reset"
            case .switchedModels: return "switching models"
            case .switchedProvider: return "switching to another provider"
            case .boughtCredits: return "buying extra credits"
            case .postponedWork, .usedLessAI: return nil
            }
        }
        return ways.isEmpty ? "You didn’t report postponing work or using less AI."
            : "You got through by \(joined(ways))."
    }

    /// The reason line an answer adds (ruling 29 b).
    static func answerLine(_ answer: WorkAnswer) -> String? {
        switch answer {
        case .never: return "You said limits didn’t hold up your work."
        case .once: return "You said this happened once."
        case .aFewTimes: return "You said limits changed or delayed your work a few times."
        case .often: return "You said limits often changed or delayed your work."
        case .notSure: return "You weren’t sure how often limits delayed your work."
        }
    }

    /// The heading for a recommendation, with the account's own plan name only.
    static func recommendationHeading(_ heading: PlanCheckResult.Recommendation.Heading, plan: String?) -> String {
        let own = plan ?? "your plan"
        switch heading {
        case .keep: return "Keep \(own)"
        case .keepForNow: return "Keep \(own) for now"
        case .upgrade: return "Consider upgrading"
        case .downgrade: return "Consider downgrading"
        case .buyCredits: return "Consider buying extra credits"
        case .askLargerSeat: return "Consider asking for a larger seat"
        case .askHigherLimit: return "Consider asking for a higher limit"
        }
    }
}

extension PlanCheckDisplay.Parts {

    /// The plan the heading and the card may name: one confirmed row's only; never two plans'
    /// names together, nor a name no row confirms.
    var ownPlanName: String? {
        result.plan.row == nil ? nil : planName
    }

    func recommendation(_ rec: PlanCheckResult.Recommendation, finding: String, said: [String],
                        suggestion: PlanCheckPanel.Suggestion?, request: PlanCheckRequest?) -> PlanCheckPanel.Recommendation {
        let kind: PlanCheckPanel.Recommendation.Kind
        switch rec.heading {
        case .keep: kind = .keep
        case .keepForNow: kind = .wait
        default: kind = .change
        }
        let urgent: Bool
        switch result.conclusion {
        case .blocking, .stoppedWithCreditsLeft: urgent = true
        default: urgent = false
        }
        var notes: [String] = []
        // What the answer did, in every cell (ruling 29 b): said once, first, unless the cell's
        // own note or the finding's dated line already says it.
        let dated = said.contains { $0.contains(PlanCheckDisplay.datedAnswer) }
        if let answer = result.answer, !rec.note.saysAnswer, !dated, let line = PlanCheckDisplay.answerLine(answer) {
            notes.append(line)
        }
        if let note = noteSentence(rec.note) { notes.append(note) }
        for adjustment in rec.heldBack {
            notes.append(adjustment == .postponedWork ? "You postponed work because of limits."
                         : "You used less AI to stay within limits.")
        }
        if rec.compareCreditCost {
            notes.append("Check what the credits cost you against the price of a larger plan.")
        }
        // Under Keep … for now the credit spending measured is a reason, said without the larger
        // plan's price (ruling 29 e as amended): that price is in Compare plans.
        if rec.heading == .keepForNow, let spent = spendingSentence(rec) { notes.append(spent) }
        // Why Keep wins, last (ruling 29 b): only under Keep … for now.
        if rec.heading == .keepForNow, let list = rec.gotThrough {
            notes.append(PlanCheckDisplay.gotThroughLine(list))
        }
        // Under a Keep heading, why the smaller plan isn't suggested (decision rule 3) is a reason
        // line after the facts and the answer, said once; it names no larger plan (ruling 28 d).
        let downgradeReason = kind == .change ? nil : PlanCheckDisplay.failedDowngradeReason(self)
        if let downgradeReason, !notes.contains(downgradeReason) { notes.append(downgradeReason) }
        let list = factList(rec, said: said)
        let facts = list.lines
        // Nothing says no limit was in the way beside a hit, a window cut short or this week's
        // warning.
        if list.limitInTheWay { notes.removeAll { $0 == noteSentence(.noLimitInTheWay) } }
        // Which plan it may be is said in the tab only, never on the card.
        // The card keeps the cell's own note before the answer's line, which the tab says.
        let answerLine = result.answer.flatMap(PlanCheckDisplay.answerLine)
        // The card's one sentence is unchanged by the failed-downgrade reason: the tab says it.
        let ownNotes = notes.filter { $0 != noteSentence(.caution(.planUnclear)) && $0 != downgradeReason }
        let cardNotes = ownNotes.filter { $0 != answerLine }.isEmpty ? ownNotes : ownNotes.filter { $0 != answerLine }
        let reason: String
        if urgent {
            // The urgent line first; the first fact after it, unless that line already names its limit.
            let same = list.firstHit.map { finding.contains(PlanCheckDisplay.limitName($0)) } ?? false
            reason = ([finding] + (same ? [] : facts.prefix(1))).joined(separator: " ")
        } else if let lead = list.cardLead {
            reason = lead
        } else {
            reason = ([facts.first ?? finding] + cardNotes.prefix(1)).joined(separator: " ")
        }
        return .init(kind: kind, heading: PlanCheckDisplay.recommendationHeading(rec.heading, plan: ownPlanName),
                     urgent: urgent, notes: notes, facts: facts, restated: list.restated,
                     factsReplaceFinding: list.replacesFinding, reason: reason,
                     whatToDo: whatToDo(rec, suggestion: suggestion, request: request))
    }

    /// The facts under a recommendation, for the card and the tab alike.
    struct FactList {
        var lines: [String] = []
        /// The finding's sentences the lines say again.
        var restated: [String] = []
        /// The lines stand in for the finding (a limit that keeps running out).
        var replacesFinding = false
        /// The card's own wording of its first fact, where it differs from the line.
        var cardLead: String?
        /// A hit, a window cut short at a high reading or this week's warning is among the lines.
        var limitInTheWay = false
        /// The limit of the first line, where that line is a hit.
        var firstHit: PlanCheckLimit?
    }

    /// One order, whatever the answer and the conclusion (the answer adds lines, never removes
    /// or replaces these): every counted hit in the last four weeks, named by its limit with its
    /// count or date; a window that ended early at 90 % or more, dated, with the reset and why
    /// that alone changes nothing; the open week's warning; the busiest week. A line is left out
    /// only where the same fact is already said.
    func factList(_ rec: PlanCheckResult.Recommendation, said: [String]) -> FactList {
        var list = FactList()
        var datedThisWeek: [PlanCheckLimit] = []
        func add(_ lines: [String]) {
            for line in lines where !list.lines.contains(line) { list.lines.append(line) }
        }
        // 1. Counted hits: the limit that keeps running out with its count, then each other limit.
        if let counted = keepsRunningOut(said: said) {
            add(counted.lines)
            // Run-outs and rescues are one count, said together on the card too.
            if counted.lines.count > 1 { list.cardLead = counted.lines.joined(separator: " ") }
            list.restated += counted.restated
            list.replacesFinding = true
        }
        let readings = [result.conclusion] + [result.readingsAlone].compactMap { $0 }
        for hit in rec.hits where !decides(hit.limit) {
            let once = readings.first { c in
                switch c {
                case .weeklyOnce(.ranOut): return hit.limit.isAccount && hit.limit.isWeekly
                case .modelReachedOnce(let model, _): return hit.limit.model == model
                default: return false
                }
            }
            // Rule 7's own count of the hit, where the readings give one; else its dates.
            add([once.map { headingAndSentences($0).0 } ?? hitLine(hit)])
            // Its dates may already say this week's run-out.
            if once == nil, hit.at.count <= 3,
               let week = evidence.weeks.limits.first(where: { $0.id == hit.limit })?.weeks.first?.week,
               week.isOpen, hit.at.contains(where: week.holds) {
                datedThisWeek.append(hit.limit)
            }
            list.restated += said.filter { restates($0, hit.limit) }
        }
        if !rec.hits.isEmpty {
            list.limitInTheWay = true
            list.firstHit = rec.hits.first { decides($0.limit) }?.limit ?? rec.hits.first?.limit
        }
        // 2. Each window cut short at a high reading in the last four, whatever older windows
        //    did; the finding's own sentence about the same reset is not said again. Each is
        //    its own window, said once: two whose lines would read the same add their readings'
        //    times rather than lose one.
        let resets = recentPressureResets
        let plain = resets.map { ranShort($0)?.1 ?? [] }
        for (i, reset) in resets.enumerated() {
            let twin = plain.enumerated().contains { $0.offset != i && !$0.element.isEmpty && $0.element == plain[i] }
            guard let end = reset.windowEnd, let short = ranShort(reset, clock: twin) else { continue }
            // On thin evidence the card says the fact and why it changes nothing, in one sentence.
            if list.lines.isEmpty, rec.evidence == .thin, resets.count == 1 { list.cardLead = onePressureReason(end) }
            if resets.count == 1 { add([short.0]) }
            list.lines += short.1
            list.limitInTheWay = true
            if let sentence = windowEndSentence(reset), said.contains(sentence) {
                list.restated.append(sentence)
                // A finding about this one reset alone is the fact itself.
                if case .weeklyOnce = result.conclusion { list.replacesFinding = true }
            }
        }
        if !resets.isEmpty, rec.evidence == .thin { add([thinAlone]) }
        // 3. This week's warning or run-out, unless a hit's dates already say it.
        if let open = openPressureOn, !datedThisWeek.contains(open.limit) {
            add([open.said.0] + open.said.1)
            list.limitInTheWay = true
        }
        // 4. The busiest week, where the plan fits.
        if let busiest = busiestWeek(rec, said: said) {
            add([busiest.line])
            list.restated += busiest.restated
        }
        return list
    }

    /// The limit whose run-outs the conclusion counts, where one keeps running out.
    func decides(_ limit: PlanCheckLimit) -> Bool {
        switch result.conclusion {
        case .weeklyKeepsRunningOut: return limit.isAccount && limit.isWeekly
        case .modelKeepsRunningOut(let model, _): return limit.model == model
        case .fiveHourKeepsRunningOut: return limit.isFiveHour
        case .monthlyKeepsRunningOut: return limit.isMonthly
        default: return false
        }
    }

    /// A counted hit by its dates: `GPT-5.3-Codex-Spark ran out on Mar 15.`
    func hitLine(_ hit: PlanCheckResult.Recommendation.Hit) -> String {
        let name = hit.limit.model ?? "Your \(PlanCheckDisplay.limitName(hit.limit)) limit"
        var days: [String] = []
        for at in hit.at where !days.contains(day(at)) { days.append(day(at)) }
        return days.count <= 3 ? "\(name) ran out on \(PlanCheckDisplay.joined(days))."
            : "\(name) ran out on \(days.count) days in the last 4 weeks."
    }

    /// A finding's sentence that says a limit's hit again.
    func restates(_ sentence: String, _ limit: PlanCheckLimit) -> Bool {
        if let model = limit.model { return sentence.hasPrefix("\(model) reached its weekly limit") }
        if limit.isMonthly { return sentence.hasPrefix("The monthly limit was reached") }
        if limit.isWeekly { return sentence.hasPrefix("The weekly limit ran out") }
        return false
    }

    /// A limit that keeps running out: its count, and the finding's sentences that say it again.
    func keepsRunningOut(said: [String]) -> (lines: [String], restated: [String])? {
        let first = Array(said.prefix(1))
        switch result.conclusion {
        case .weeklyKeepsRunningOut(let weeks, let ranOut):
            if let (_, windows) = windowsKeepRunningOut(ranOut: ranOut) {
                // Codex windows: the run-outs, then the windows that ended early, as said.
                let n = weeklyRecent.count
                let ran = ranOut > 0 ? ["Your weekly limit ran out \(ofTheLast(ranOut, n, "windows"))."] : []
                let ended = Array(windows.dropFirst(ranOut > 0 ? 1 : 0).prefix(1))
                return (ran + ended, Array(windows.prefix(ran.count + ended.count)))
            }
            let n = weeklyRecent.isEmpty ? PlanCheckRules.recentWeeks : weeklyRecent.count
            var lines: [String] = []
            if ranOut > 0 { lines.append("Your weekly limit ran out \(ofTheLast(ranOut, n, "weeks")).") }
            if weeks > ranOut { lines.append("A reset got you through \(countOfTheLast(weeks - ranOut, n, "weeks")).") }
            return (lines, first)
        case .modelKeepsRunningOut(let model, let weeks):
            return (["\(model) ran out \(modelWeeks(weeks))."], first)
        case .fiveHourKeepsRunningOut(let days):
            let total = knownTotal(fiveHourClosings).map { ", for about \(Fmt.span(seconds: $0)) in total" } ?? ""
            return (["Your 5-hour limit closed \(toolName) on \(days) of the last 30 days\(total)."], first)
        case .monthlyKeepsRunningOut(let shared):
            guard let months = reachedMonths(evidence.monthly.inARow ?? []) else { return nil }
            return (["\(shared ? "The" : "Your") monthly limit was reached in \(months)."], first)
        default:
            return nil
        }
    }

    /// The busiest week, where the plan fits or a smaller one would.
    func busiestWeek(_ rec: PlanCheckResult.Recommendation, said: [String]) -> (line: String, restated: [String])? {
        switch result.conclusion {
        case .weeklyKeepsRunningOut, .modelKeepsRunningOut, .fiveHourKeepsRunningOut, .monthlyKeepsRunningOut,
             .monthlyOnSchedule:
            return nil
        default: break
        }
        guard rec.evidence == .fits || rec.evidence == .downgradePasses,
              let high = recordHighs.first(where: { $0.0.isAccount && $0.0.isWeekly }) else { return nil }
        let restated = said.filter { $0.hasPrefix("The highest recorded use was") && highestRecorded?.limit == high.0 }
        return ("Your busiest week used \(PlanCheckDisplay.floorPercent(high.1))% of the \(PlanCheckDisplay.limitName(high.0)) limit.",
                restated)
    }

    /// `3 of the last 4 weeks`; every one: `both of the last 2 weeks`, `all of the last 3 weeks`,
    /// `the last week`.
    func countOfTheLast(_ k: Int, _ n: Int, _ unit: String) -> String {
        let phrase = ofTheLast(k, n, unit)
        return phrase.hasPrefix("in ") ? String(phrase.dropFirst(3)) : phrase
    }

    func noteSentence(_ note: PlanCheckResult.Recommendation.Note) -> String? {
        switch note {
        case .none, .adjustedWork: return nil
        case .saidNoHoldUp: return "You said limits didn’t hold up your work."
        case .noLimitInTheWay: return "Your readings show no limit in the way."
        case .ifItRegularlyDelays:
            return result.payer.value == .company
                ? "Consider asking your admin for more if this regularly delays your work."
                : "Consider upgrading if this regularly delays your work."
        case .affectedWork: return "You said limits affected your work, so a smaller plan isn’t suggested."
        case .largestPlan:
            guard let own = ownPlanName else { return nil }
            return "\(toolName) \(own) is the largest plan Kvotar knows of."
        case .caution(let caution):
            switch caution {
            case .planChanging: return "Your plan may have changed, so no change is suggested yet."
            case .planUnclear: return "Kvotar can’t tell which plan you have."
            case .notIdentified: return "\(toolName) didn’t say whose readings these are."
            case .assumedPlan: return "Some of the weeks this rests on come from earlier readings."
            case .coverage(let limit, let read):
                return read ? PlanCheckDisplay.downgradeNotWatched(limit) : PlanCheckDisplay.downgradeNotRead(limit)
            }
        }
    }

    /// What the recommendation asks for, in plain numbers (ruling 28 d): a larger plan with the
    /// ratio for the limit that decided it and the price difference, never a claim without a
    /// ratio; a smaller plan with the saving and the busiest week's share of it; credits; the ask.
    func whatToDo(_ rec: PlanCheckResult.Recommendation, suggestion: PlanCheckPanel.Suggestion?,
                  request: PlanCheckRequest?) -> String? {
        switch rec.heading {
        case .upgrade:
            return withSpending(rec, rec.upgrade.flatMap(upgradeSentence) ?? suggestion?.line)
        case .downgrade:
            guard let down = rec.downgrade, let name = rowName(down.rowID) else { return suggestion?.line }
            var s: [String] = []
            if let saving = down.saving, saving > 0 {
                s.append("\(name) costs \(PlanCheckDisplay.money(saving, currency: down.currency)) less a month.")
            } else {
                s.append("\(name) is the next smaller plan.")
            }
            if let busiest = down.busiest {
                s.append("Your busiest week would have used about \(PlanCheckDisplay.floorPercent(busiest))% of its weekly allowance.")
            }
            s.append("Check that it includes the features you use.")
            return s.joined(separator: " ")
        case .buyCredits:
            // The figures that make credits the cheaper way, where a larger plan exists.
            if let c = rec.credits, let name = rowName(c.rowID) {
                let span = c.weeks.map { $0 == 1 ? "the last week" : "the last \($0) weeks" } ?? "the last 30 days"
                return "You spent \(PlanCheckDisplay.money(c.spent, currency: c.currency)) on credits in \(span). "
                    + "\(name) costs \(PlanCheckDisplay.money(c.difference, currency: c.currency)) more a month than \(ownPlanName ?? "your plan")."
            }
            return "Credits let you pay for extra usage after a limit runs out, without changing your plan."
        case .askLargerSeat, .askHigherLimit:
            return request?.suggestion
        case .keep, .keepForNow:
            // No `What to do` under a Keep heading (ruling 28 d as amended): no larger plan or its
            // price is named on the tab; Compare plans holds them.
            return nil
        }
    }

    /// The credit spending measured where the larger plan wins (ruling 29 e): `You spent $90 on
    /// credits in the last 4 weeks.` With its period; nothing says the larger plan would have
    /// covered it.
    func spendingSentence(_ rec: PlanCheckResult.Recommendation) -> String? {
        guard let s = rec.spending else { return nil }
        let span = s.weeks.map { $0 == 1 ? "the last week" : "the last \($0) weeks" } ?? "the last 30 days"
        return "You spent \(PlanCheckDisplay.money(s.spent, currency: s.currency)) on credits in \(span)."
    }

    /// Under Consider upgrading, the spending before what the larger plan costs: `You spent $90 on
    /// credits in the last 4 weeks. Max costs $80 more a month.`
    func withSpending(_ rec: PlanCheckResult.Recommendation, _ sentence: String?) -> String? {
        let all = [spendingSentence(rec), sentence].compactMap { $0 }
        return all.isEmpty ? nil : all.joined(separator: " ")
    }

    /// The larger plan with the ratio for the limit that decided it and the price difference
    /// (ruling 28 d), never a claim without a ratio.
    func upgradeSentence(_ up: PlanCheckResult.Recommendation.Upgrade) -> String? {
        guard let name = rowName(up.rowID) else { return nil }
        let more = up.difference.map { d in
            d >= 0 ? "\(PlanCheckDisplay.money(d, currency: up.currency)) more a month"
                : "\(PlanCheckDisplay.money(-d, currency: up.currency)) less a month"
        }
        if let ratio = up.ratio, let limit = up.limit {
            let times = PlanCheckDisplay.fraction(ratio)
            let what = "\(up.estimated ? "about " : "")\(times) the \(PlanCheckDisplay.limitName(limit)) allowance"
            return "\(name) has \(what)\(more.map { ", for \($0)" } ?? "")."
        }
        return more.map { "\(name) costs \($0)." } ?? "The next larger plan is \(name)."
    }
}

extension PlanCheckPanel {

    /// The tab's reason lines under the heading: every fact first, the finding (left out where it
    /// is said above, or where a fact stands in for it or says it), the heading's sentences the
    /// facts don't say again, the cell's own notes (left out with
    /// `notes` false: an expired result gives no advice).
    public func reasonLines(showFinding: Bool, notes: Bool = true) -> [String] {
        let rec = recommendation
        let finding = showFinding && !(rec.factsReplaceFinding && !rec.facts.isEmpty) && !rec.facts.contains(heading)
            ? [heading] : []
        return rec.facts + finding + sentences.filter { !rec.restated.contains($0) && !rec.facts.contains($0) }
            + (notes ? rec.notes : [])
    }
}
