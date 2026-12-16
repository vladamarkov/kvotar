import Foundation
import KvotarCore

/// Every string of the Plan check window (docs/spec/stops-and-plan-check.md, "What the window
/// shows"; the words are the plan's own table). One `PlanCheckResult` in, one `PlanCheckPanel`
/// out: the heading's sentences, the chart, `Why this conclusion?` and the request read the same
/// evidence here, once. A clause whose input is missing is dropped; floors round down; money goes
/// through `Fmt.money` without `.00`, and only with a currency the provider sent.
public enum PlanCheckDisplay {

    /// What the panel needs beside the result: who the account is, the table for plan names, and
    /// the time it is drawn.
    public struct Context: Sendable {
        /// The account's email; nil where none is known (the line is left out).
        public let email: String?
        /// The provider named the account. False: `Account not identified`.
        public let identified: Bool
        /// The popover badge's plan name, where no table row names the plan.
        public let planBadge: String?
        public let table: PlanTable?
        public let now: Date

        public init(email: String?, identified: Bool = true, planBadge: String? = nil,
                    table: PlanTable?, now: Date) {
            self.email = email
            self.identified = identified
            self.planBadge = planBadge
            self.table = table
            self.now = now
        }
    }

    // MARK: Fixed words

    public static let windowTitle = "Plan check"
    public static let toolSwitchSpoken = "Tool"
    public static let reading = "Reading local records…"
    public static let noToolReadings = "No readings of Claude Code or Codex yet."
    public static func noReadings(_ tool: Tool) -> String { "No readings of \(toolName(tool)) yet." }
    public static let couldNotRead = "Kvotar couldn’t read its own records just now."
    public static let tryAgain = "Try again"
    public static func keptFrom(_ date: Date) -> String {
        "Couldn’t update just now. This is from \(Fmt.clock(date))."
    }
    public static let couldNotSave = "Couldn’t save that. Nothing changed."
    public static let savedNotRead = "Saved, but this page couldn’t update."
    public static let notNow = "Not now"
    public static let setAside = "Suggestion set aside."
    public static let undo = "Undo"
    public static let previewRequest = "Preview request"
    public static let compareOptions = "Compare options"
    public static let comparePlans = "Compare plans"
    public static let whyTitle = "Why this conclusion?"
    public static let blockedTitle = "New requests are blocked."
    public static let unsettled =
        "Your plan may have changed. Kvotar needs another reading confirming it at least a day later."
    public static let maxStops = 10
    /// The popover: the line during a block, its close mark, and the footer link.
    public static let reviewAccessOptions = "Review access options"
    public static let hideLine = "Hide this line"
    public static let footerLink = "Plan check"

    static func toolName(_ tool: Tool) -> String { tool == .claude ? "Claude" : "Codex" }
    static func creditsWord(_ tool: Tool) -> String { tool == .claude ? "usage credits" : "credits" }

    // MARK: The panel

    public static func panel(_ result: PlanCheckResult, context: Context) -> PlanCheckPanel {
        let p = Parts(result: result, context: context)
        return p.panel()
    }

    /// The working: one result and its context, read once.
    struct Parts {
        let result: PlanCheckResult
        let context: Context
        var tool: Tool { result.tool }
        var toolName: String { PlanCheckDisplay.toolName(result.tool) }
        var now: Int { Int(result.asOf.timeIntervalSince1970) }
        var evidence: PlanCheckResult.Evidence { result.evidence }
        var weekly: LimitWeeks.Limit? {
            evidence.weeks.limits.first { $0.id.isAccount && $0.id.isWeekly }
        }
        var weeklyRecent: [LimitWeeks.LimitWeek] { weekly.map { recentFour($0.weeks) } ?? [] }

        /// The block box shows outside rule 6, while new requests are blocked.
        var showsBlockBox: Bool {
            guard result.block != nil else { return false }
            if case .blocking = result.conclusion { return false }
            return true
        }

        func panel() -> PlanCheckPanel {
            let (heading, all) = headingAndSentences()
            let shown: [String]
            var moved: [String] = []
            if showsBlockBox {
                shown = Array(all.prefix(1))
                moved = Array(all.dropFirst(1))
            } else {
                shown = Array(all.prefix(2))
                moved = Array(all.dropFirst(2))
            }
            let request = PlanCheckDisplay.request(self)
            return PlanCheckPanel(
                tool: tool, identity: identity(), blockBox: blockBox(), heading: heading,
                sentences: shown, chart: chart(), advice: advice(request: request),
                adviceWarning: !context.identified && request != nil ? notIdentifiedNote : nil,
                why: why(moved: moved), question: question(),
                comparison: PlanCheckDisplay.comparison(self), request: request,
                conclusionKey: result.conclusion.key, stopRunID: result.lineKey.stopRunID,
                line: line(heading: heading), recheckAt: result.recheckAt)
        }

        /// The popover line, where the rule shows one at the read: the heading without its full
        /// stop, or during a block `Review access options`, because the block is described above it.
        func line(heading: String) -> PlanCheckPanel.Line? {
            guard PlanCheckLine.visible(result, now: result.asOf) else { return nil }
            var spoken = heading
            if result.block != nil {
                spoken = PlanCheckDisplay.reviewAccessOptions
            } else if spoken.hasSuffix(".") {
                spoken.removeLast()
            }
            return .init(text: spoken + " ›", spoken: spoken)
        }

        var notIdentifiedNote: String {
            "\(toolName) didn’t say whose readings these are, so they may cover more than one account."
        }

        // MARK: Identity

        /// The plan's name: the one row's, the provider's own word without a table, or the badge's.
        var planName: String? {
            if let row = result.plan.row { return row.name ?? context.planBadge }
            if result.plan.rows.count > 1 {
                let names = result.plan.rows.compactMap(\.name)
                return names.isEmpty ? nil : names.joined(separator: " or ")
            }
            if context.table == nil, let word = result.plan.providerWord {
                return word.prefix(1).uppercased() + word.dropFirst()
            }
            return context.planBadge
        }

        func rowName(_ id: String?) -> String? {
            guard let id, let row = context.table?.row(id) else { return nil }
            return row.name
        }

        func identity() -> PlanCheckPanel.Identity {
            let title = planName.map { "\(toolName) · \($0)" } ?? toolName
            let account: String? = context.identified ? context.email : "Account not identified"
            let payer = result.payer
            var label: String?
            var question: PlanCheckPanel.PayerQuestion?
            switch payer.value {
            case .developer: label = "You pay"
            case .company: label = "Company pays"
            case .unknown:
                question = .init(prompt: "Who pays?", developer: "I do", company: "My company")
            }
            if let l = label, !payer.told { label = l + " (assumed)" }
            let other = payer.value == .company ? "You pay" : "Company pays"
            return .init(title: title, account: account, notIdentified: !context.identified,
                         payer: label, payerChange: "Change", payerChangeSpoken: "Change to \(other)",
                         payerQuestion: question)
        }

        // MARK: The block

        /// The limit that holds the block longest: the one whose reset is the latest. With a reset
        /// not known, the widest holding limit, a monthly one before a weekly before a 5-hour one.
        var holdingLongest: PlanCheckLimit? {
            guard let block = result.block else { return nil }
            if let owner = block.returnsWith { return owner }
            return block.holding.max { a, b in
                (a.isMonthly ? Int.max : a.seconds ?? 0) < (b.isMonthly ? Int.max : b.seconds ?? 0)
            }
        }

        var resetSentence: String {
            guard let block = result.block else { return "" }
            if let at = block.returnsAt, let limit = block.returnsWith {
                return "The \(limitName(limit)) limit’s scheduled reset is \(dateTime(at))."
            }
            return "The reset is not known."
        }

        func blockBox() -> PlanCheckPanel.BlockBox? {
            guard showsBlockBox else { return nil }
            return .init(title: blockedTitle, sentence: resetSentence)
        }

        // MARK: Heading and evidence

        func headingAndSentences() -> (String, [String]) {
            switch result.conclusion {
            case .stoppedWithCreditsLeft:
                var s: [String] = []
                if let left = evidence.creditsLeft {
                    s.append("New requests were blocked on \(dateTime(left.at)).")
                    s.append(left.proof == .monthlyRoom ? "The monthly meter was below its limit."
                             : "There was a credit balance.")
                }
                return ("\(toolName) stopped with credits left.", s)

            case .monthlyKeepsRunningOut(let shared):
                var s: [String] = []
                if let months = reachedMonths(evidence.monthly.inARow ?? []) {
                    s.append("It was reached in \(months).")
                }
                if let left = monthlyLeft { s.append(left) }
                return (shared ? "The monthly limit keeps running out."
                        : "Your monthly limit keeps running out.", s)

            case .weeklyKeepsRunningOut(let weeks, let ranOut):
                let rescued = weeks - ranOut
                var s: [String] = []
                if rescued == 0 {
                    s.append("It ran out in \(ranOut) of the last 4 weeks.")
                } else if ranOut > 0 {
                    s.append("In the last 4 weeks, it ran out in \(ranOut) and a saved reset kept it open in \(rescued).")
                } else {
                    s.append("A saved reset kept it open in \(rescued) of the last 4 weeks.")
                }
                if ranOut > 0, let closed = weeklyClosedSentence { s.append(closed) }
                return (ranOut >= 2 ? "Your weekly limit keeps running out."
                        : "Your weekly limit keeps getting tight.", s)

            case .fiveHourKeepsRunningOut(let days):
                let total = knownTotal(fiveHourClosings).map { ", for about \(Fmt.span(seconds: $0)) in total" } ?? ""
                var s = ["It closed \(toolName) on \(days) of the last 30 days\(total)."]
                if let held = weeklyHeldSentence { s.append(held) }
                return ("Your 5-hour limit keeps running out.", s)

            case .modelKeepsRunningOut(let model, let weeks):
                var s = ["It reached 100% in \(weeks) of the last 4 weeks."]
                if evidence.otherLimitsHadRoom == true {
                    s.append("Your other limits still had room \(weeks == 2 ? "both times" : "each time").")
                }
                return ("Your \(model) weekly limit keeps running out.", s)

            case .blocking:
                guard let block = result.block else { return (blockedTitle, []) }
                var s: [String] = []
                if block.creditMeterFull, let cap = block.creditCap, let figure = money(cap) {
                    s.append("The credit meter has reached its limit of \(figure).")
                }
                s.append(resetSentence)
                if !block.creditMeterFull, let limit = holdingLongest {
                    return ("Your \(limitName(limit)) limit is blocking new requests.", s)
                }
                return (blockedTitle, s)

            case .tightForYou:
                var s: [String] = []
                if let given = result.state.answer, !given.ended, given.value.saysTight {
                    let how = given.value == .often ? "often" : "a few times"
                    s.append("On \(day(given.at)) you said limits made you change or delay work \(how).")
                }
                if let first = facts().first { s.append(first) }
                return ("This plan is tight for you.", s)

            case .tooEarly(let tooFew):
                if let look = result.earlyLook {
                    // Under the block box one sentence says both.
                    let count = "It reached 100% in \(look.weeks.count) of the last 4 weeks"
                    return ("Early look: your weekly limit may run out often.", showsBlockBox
                            ? ["\(count), going by older readings."]
                            : ["\(count).", "This is based on older readings, so it may change."])
                }
                var s = ["Kvotar needs two weeks of readings to tell whether this plan fits."]
                if tooFew {
                    let count = watchedInLastFour
                    s.append(count == 0 ? "None of the last 4 weeks has enough readings."
                             : "\(count) of the last 4 weeks \(count == 1 ? "has" : "have") enough readings.")
                } else if let started = coverageStarted {
                    s.append(started)
                }
                return (tooFew ? "There are too few readings to judge your plan."
                        : "It’s too early to judge your plan.", s)

            case .monthlyOnSchedule:
                var s: [String] = []
                if let months = reachedMonths(evidence.monthly.reached.suffix(2)) {
                    s.append("It was reached in \(months).")
                }
                if let rises = risesSentence { s.append(rises) }
                return ("Your monthly limit rises on a schedule.", s)

            case .oneLongInterruption(let seconds):
                return (seconds == nil ? "One interruption of unknown length."
                        : "One long interruption in the last 30 days.", interruptionSentences)

            case .roomToSpare(let room):
                let heading: String
                switch room {
                case .toSpare: heading = "You have room to spare on this plan."
                case .companySeat: heading = "You have a lot of room on this seat."
                case .fits: heading = "This plan fits."
                case .hadRoomButOnce: heading = "You had room to spare, but limits affected your work once."
                }
                var s = ["Kvotar recorded no blocks in 8 weeks."]
                if let top = highestRecorded {
                    s.append("The highest recorded use was \(floorPercent(top.percent))% of the \(limitName(top.limit)) limit.")
                }
                return (heading, s)

            case .modelReachedOnce(let model, let times):
                var s: [String] = []
                let dates = modelRunOutDates(model)
                if !dates.isEmpty { s.append("It reached 100% on \(joined(dates.map(day))).") }
                return (times == 1 ? "\(model) reached its weekly limit once."
                        : "\(model) reached its weekly limit in one week.", s)

            case .fitsButTight(let weeks):
                let tight = weeklyRecent.filter { $0.mark == .tight }
                var s: [String] = []
                if weeks == 1, let week = tight.first {
                    s.append(tightSentence(week))
                } else if !tight.isEmpty {
                    s.append("The weeks to \(joined(tight.reversed().map { day(weekEnd($0.week)) })) got tight.")
                }
                s.append("Kvotar recorded no blocks.")
                return ("This plan fits, although \(weeks == 1 ? "one week" : "\(numberWord(weeks)) weeks") got tight.", s)

            case .oftenTight(let weeks):
                return ("Your weekly limit often gets tight.",
                        ["It got tight in \(weeks) of the last 4 weeks.", "Kvotar recorded no week at 100%."])

            case .weeklyOnce(let kind):
                switch kind {
                case .ranOut:
                    let at = weeklyRecent.first { $0.mark == .ranOut }.flatMap { week in
                        weekly?.runOutPoints.first { $0.at >= week.week.start && $0.at < week.week.end }?.at
                    }
                    // Credits are named only where a stop on credits holds the run-out.
                    let s = at.map { at in
                        [onCredits(at) ? "It reached 100% on \(day(at)), and work went on with \(creditsWord(tool))."
                            : "It reached 100% on \(day(at))."]
                    } ?? []
                    return ("Your weekly limit ran out once.", s)
                case .nearlyRanOut:
                    return ("Your weekly limit nearly ran out once.", savedResetSentence.map { [$0] } ?? [])
                case .savedResetExtraRoom:
                    var s = savedResetSentence.map { [$0] } ?? []
                    s.append("Recorded use passed one weekly allowance before the original reset date.")
                    return ("A saved reset gave you extra room one week.", s)
                }

            case .fits:
                return ("This plan fits.", [evidence.stops.isEmpty
                        ? "Kvotar recorded no blocks or tight weeks."
                        : "Kvotar recorded one short block and no tight weeks."])

            case .noPattern:
                return ("No recurring pattern yet.", Array(facts().prefix(2)))
            }
        }

        // MARK: The facts the sentences rest on

        /// The 5-hour limit's counted closings.
        var fiveHourClosings: [StopReader.Closing] { evidence.closings.filter(\.isFiveHourClosing) }

        /// Their total, only where every one has a known length.
        func knownTotal(_ closings: [StopReader.Closing]) -> Int? {
            guard !closings.isEmpty else { return nil }
            var total = 0
            for closing in closings {
                guard case .known(let seconds) = closing.length else { return nil }
                total += seconds
            }
            return total
        }

        /// The weekly limit's own closings inside the last four weeks.
        var weeklyClosings: [StopReader.Closing] {
            let start = weeklyRecent.last?.week.start ?? (now - 28 * 86_400)
            return evidence.closings.filter { closing in
                closing.startAt >= start && closing.isSevenDayClosing
            }
        }

        var weeklyClosedSentence: String? {
            if let total = knownTotal(weeklyClosings) {
                return "\(toolName) was closed for about \(Fmt.span(seconds: total)) in total."
            }
            // Said of the weeks together only where every run-out in them went on with credits.
            let start = weeklyRecent.last?.week.start ?? (now - 28 * 86_400)
            let recent = weekly?.runOuts.filter { $0 >= start } ?? []
            if weeklyClosings.isEmpty, !recent.isEmpty, recent.allSatisfy(onCredits) {
                return "Work went on with \(creditsWord(tool))."
            }
            return nil
        }

        /// The run-out at `at` went on with credits, as Core decided it for that run-out.
        func onCredits(_ at: Int) -> Bool { evidence.weeklyRunOutsOnCredits.contains(at) }

        var weeklyHeldSentence: String? {
            switch evidence.held {
            case .held?: return "Your weekly allowance held."
            case .alsoRanOutOnce?: return "Your weekly limit also ran out once."
            case nil:
                let ran = weeklyRecent.filter { $0.mark == .ranOut }
                if ran.count == 1, ran[0].runOuts >= 2 { return "Your weekly limit also ran out in one week." }
                return nil
            }
        }

        var monthlyLeft: String? {
            guard let meter = evidence.monthlyMeter, now - meter.at <= PlanCheckRules.liveCreditSeconds
            else { return nil }
            let left = max(0, meter.cap - meter.used)
            let leftWords = meter.currency == nil ? Fmt.credits(left) : monthly(left, meter)
            // Credits are counted, so they `are` left; an amount of money `is`.
            return "\(leftWords) of \(monthly(meter.cap, meter)) \(meter.currency == nil ? "are" : "is") left this month."
        }

        var risesSentence: String? {
            let rises = evidence.monthly.rises
            guard let first = rises.first, rises.allSatisfy({ $0.by == first.by }) else { return nil }
            // Codex's monthly limit is in credits. Claude's needs the same units, sent at both ends
            // of every rise; otherwise no figure is given.
            let amount: String
            if tool == .codex {
                amount = PlanCheckDisplay.credits(first.by)
            } else {
                guard let currency = first.currency, let exponent = first.exponent,
                      rises.allSatisfy({ $0.currency == currency && $0.exponent == exponent }) else { return nil }
                amount = money(Decimal(first.by / pow(10, Double(exponent))), currency: currency)
            }
            return "It went up by \(amount) on \(joined(rises.map { day($0.at) }))."
        }

        var interruptionSentences: [String] {
            guard let stop = evidence.stops.first else { return [] }
            let closings = stop.closings.filter { evidence.closings.contains($0) }
            if closings.count == 1, let closing = closings.first {
                if closing.alreadyUnderWay { return ["Kvotar first saw access closed on \(day(closing.startAt))."] }
                if case .known(let seconds) = closing.length {
                    return ["\(toolName) was closed for about \(Fmt.span(seconds: seconds)) on \(day(closing.startAt))."]
                }
                return ["\(toolName) closed on \(day(closing.startAt)).",
                        "Kvotar couldn’t tell how long access was closed."]
            }
            if let total = knownTotal(closings) {
                return ["Access was closed \(timesWord(closings.count)), for about \(Fmt.span(seconds: total)) in total."]
            }
            return ["Access was closed \(timesWord(closings.count)).",
                    "Kvotar couldn’t tell how long access was closed."]
        }

        /// Each limit's highest usable reading over the last eight weeks: the highest of them.
        var highestRecorded: (limit: PlanCheckLimit, percent: Double)? {
            let start = now - PlanCheckRules.roomWeeks * PlanCheckRules.weekSeconds
            var best: (PlanCheckLimit, Double)?
            for limit in evidence.weeks.limits {
                let top = limit.weeks.filter { $0.week.end > start }.compactMap(\.highestUsable).max()
                if let top, top > (best?.1 ?? -1) { best = (limit.id, top) }
            }
            return best
        }

        /// The limit the model rule chose: by its ID, so two limits with one name are not mixed.
        var modelLimit: LimitWeeks.Limit? {
            guard let id = evidence.modelLimit else { return nil }
            return evidence.weeks.counting.first { $0.id == id }
        }

        func modelRunOutDates(_ model: String) -> [Int] {
            guard let limit = modelLimit else { return [] }
            let recent = recentFour(limit.weeks)
            return limit.runOutPoints.map(\.at).filter { at in
                recent.contains { $0.week.start <= at && at < $0.week.end }
            }
        }

        func tightSentence(_ week: LimitWeeks.LimitWeek) -> String {
            // The reset's own deadline: the readings on both sides of it had more than a day to go,
            // so the reset itself did, and on the same day, so that is its date. Otherwise the
            // earlier tight reading is what is proven.
            if let reset = evidence.weeks.earlyResets.first(where: {
                $0.limit.isAccount && $0.limit.isWeekly && $0.at >= week.week.start && $0.at < week.week.end
                    && $0.usedAt >= PlanCheckRules.tightPercent && $0.oldDeadline - $0.at > 86_400
                    && day($0.before) == day($0.at)
            }) {
                return "The weekly limit was reset at \(floorPercent(reset.usedAt))% on \(day(reset.at)), with more than a day to go."
            }
            if let at = week.tightAt, let percent = week.tightPercent {
                return "By \(day(at)), \(floorPercent(percent))% was used with more than a day to go."
            }
            return "Recorded use passed one weekly allowance in the week to \(day(weekEnd(week.week))), across resets."
        }

        /// The week's first proven saved reset: `A saved reset was used on Dec 8, at 94% used.`
        var savedResetSentence: String? {
            guard let week = weeklyRecent.first(where: { $0.mark == .rescued }),
                  let reset = evidence.weeks.earlyResets.first(where: {
                      $0.limit.isAccount && $0.limit.isWeekly && $0.rescue == .proven
                          && $0.at >= week.week.start && $0.at < week.week.end
                  }) else { return nil }
            return "A saved reset was used on \(day(reset.at)), at \(floorPercent(reset.usedAt))% used."
        }

        /// The weeks that met the coverage check among the four Why lists: the weekly limit's
        /// last four closed weeks, on the account's weeks. With no weekly limit, the weeks begun
        /// in the last 28 days.
        var watchedInLastFour: Int {
            let watched = Set(evidence.watchedWeeks.map(\.start))
            guard let weekly else {
                let start = now - 4 * PlanCheckRules.weekSeconds
                return evidence.watchedWeeks.filter { $0.start >= start }.count
            }
            return weekly.onAccountWeeks.filter { !$0.week.isOpen }.prefix(PlanCheckRules.recentWeeks)
                .filter { watched.contains($0.week.start) }.count
        }

        /// The first run's day: older readings may go back further, so this dates Kvotar's
        /// checking, never the readings.
        var coverageStarted: String? {
            result.plan.firstOwnReading.map { "Kvotar started checking coverage on \(day($0))." }
        }

        /// The list of facts, in order, each with its own period, for rules 7 and 16 and Why.
        func facts() -> [String] {
            var out: [String] = []
            if !evidence.stops.isEmpty {
                let total = knownTotal(evidence.closings).map { ", about \(Fmt.span(seconds: $0)) in total" } ?? ""
                let n = evidence.stops.count
                out.append("Kvotar recorded \(n) \(n == 1 ? "block" : "blocks") in the last 30 days\(total).")
            }
            if let week = weeklyRecent.first(where: { $0.mark == .ranOut }) {
                out.append("The weekly limit ran out \(timesWord(week.runOuts)) in the week to \(day(weekEnd(week.week))).")
            }
            for limit in evidence.weeks.counting where limit.id.model != nil && limit.id.isWeekly {
                let ran = recentFour(limit.weeks).filter { $0.mark == .ranOut }.count
                if ran > 0, let model = limit.id.model {
                    out.append("\(model) reached its weekly limit in \(ran) of the last 4 weeks.")
                }
            }
            if let month = evidence.monthly.reached.last(where: { ($0.reachedAt ?? 0) >= evidence.periodStart }),
               let at = month.reachedAt {
                out.append("The monthly limit was reached in \(monthName(at)).")
            }
            if let block = evidence.blocks.last(where: \.continuedOnCredits) {
                // A stop whose spent limits were all read past their reset names none.
                let name = block.limit.map { "The \(stopLimitName($0)) limit" } ?? "A limit"
                out.append("\(name) reached 100% on \(Fmt.monthDay(block.firedAt)), and work went on with \(creditsWord(tool)).")
            }
            let rescued = weeklyRecent.filter { $0.mark == .rescued }.count
            if rescued > 0 { out.append("A saved reset kept the weekly limit open in \(rescued) of the last 4 weeks.") }
            let tight = weeklyRecent.filter { $0.mark == .tight }.count
            if tight > 0 { out.append("\(tight) of the last 4 weeks got tight.") }
            // Only a week that may have got tight with no mark; a possible rescue has its own
            // sentence below, and its week may already be proven tight.
            let mayBeTight = { (w: LimitWeeks.LimitWeek) in w.possiblyTight && w.mark == nil }
            if weeklyRecent.contains(where: mayBeTight) || weekly?.weeks.first(where: { $0.week.isOpen }).map(mayBeTight) == true {
                out.append("One week may have got tight between readings.")
            }
            let start = weeklyRecent.last?.week.start ?? (now - 28 * 86_400)
            let early = evidence.weeks.earlyResets.filter { $0.limit.isAccount && $0.limit.isWeekly && $0.at >= start }
            if let used = early.last(where: { $0.savedReset == .proven && $0.rescue == nil }) {
                out.append("A saved reset was used on \(day(used.at)).")
            }
            if early.contains(where: { $0.savedReset == .unknown }) {
                out.append("The weekly limit was reset early, and Kvotar couldn’t tell whether a saved reset was used.")
            }
            if out.isEmpty { out.append("Kvotar recorded no blocks.") }
            return out
        }

        // MARK: The chart

        func chart() -> PlanCheckPanel.Chart? {
            switch result.conclusion {
            case .fiveHourKeepsRunningOut:
                return .days(daysChart())
            case .weeklyKeepsRunningOut:
                return weekly.map { .weeks(bars: bars(recentFour($0.weeks), name: "weekly limit"),
                                           spoken: "") }.map(spokenWeeks)
            case .modelKeepsRunningOut(let model, _):
                return modelLimit.map { .weeks(bars: bars(recentFour($0.weeks), name: "\(model) weekly limit"),
                                          spoken: "") }.map(spokenWeeks)
            default:
                return nil
            }
        }

        /// Every local day the count's 30 days touch, so each counted closing has its mark: 31
        /// days unless the 30 begin at midnight.
        func daysChart() -> PlanCheckPanel.DaysChart {
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: result.asOf)
            let first = calendar.startOfDay(for: result.asOf.addingTimeInterval(-30 * 86_400))
            var days: [Date] = []
            var day = first
            while day <= today {
                days.append(day)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
            let closed = Set(fiveHourClosings.map {
                calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval($0.startAt)))
            })
            let marks = days.map { closed.contains($0) }
            let range = "\(Fmt.monthDay(days.first ?? today)) – \(Fmt.monthDay(today))"
            let dates = days.filter { closed.contains($0) }.reversed().map(Fmt.monthDay)
            let spoken = "5-hour limit closed \(toolName) on \(marks.filter { $0 }.count) of the last 30 days"
                + (dates.isEmpty ? "." : ": " + dates.joined(separator: ", ") + ".")
            return .init(marks: marks, range: range, spoken: spoken)
        }

        func bars(_ weeks: [LimitWeeks.LimitWeek], name: String) -> [PlanCheckPanel.WeekBar] {
            weeks.reversed().map { week in
                var notes: [String] = []
                if week.mark == .ranOut { notes.append("Ran out") }
                if week.mark == .rescued { notes.append("Saved reset used") }
                if week.isRead, !week.isWatched { notes.append("Partly covered") }
                let percent = week.highestUsable
                return .init(label: day(weekEnd(week.week)), percent: percent,
                             value: percent.map { "\(floorPercent($0))% used" } ?? "No readings",
                             notes: notes, ranOut: week.mark == .ranOut)
            }
        }

        func spokenWeeks(_ chart: PlanCheckPanel.Chart) -> PlanCheckPanel.Chart {
            guard case .weeks(let bars, _) = chart else { return chart }
            let name: String
            if case .modelKeepsRunningOut(let model, _) = result.conclusion {
                name = "\(model) weekly limit"
            } else {
                name = "weekly limit"
            }
            let parts = bars.map { bar -> String in
                let value = bar.percent == nil ? "no readings" : bar.value
                let notes = bar.notes.map { $0.lowercased() }
                return (["Week to \(bar.label): \(value)"] + notes).joined(separator: ", ")
            }
            return .weeks(bars: bars, spoken: "Highest recorded use of the \(name). " + parts.joined(separator: ". ") + ".")
        }

        // MARK: Advice

        func advice(request: PlanCheckRequest?) -> PlanCheckPanel.Advice {
            switch result.action {
            case .none(.smallerNotCheaperAtYourPrice?):
                let smaller = rowName(result.plan.row?.smaller.planId) ?? "the smaller plan"
                return .link(note: "At your price, \(smaller) would not cost less.", label: comparePlans,
                             opens: .comparison)
            case .none:
                return .none
            case .compare:
                guard let suggestion = PlanCheckDisplay.suggestion(self) else { return .none }
                switch result.hidden {
                case .never?: return .none
                case .notNow?: return .setAside(notice: setAside, undo: undo, link: nil)
                case nil: return .shown(suggestion)
                }
            case .request:
                guard let request else { return .none }
                switch result.hidden {
                case .never?: return .link(note: nil, label: previewRequest, opens: .request)
                case .notNow?: return .setAside(notice: setAside, undo: undo, link: previewRequest)
                case nil:
                    return .shown(.init(title: request.suggestion, line: nil, button: previewRequest,
                                        opens: .request))
                }
            }
        }

        // MARK: Why this conclusion?

        func why(moved: [String]) -> PlanCheckPanel.Why {
            if let look = result.earlyLook { return earlyLookWhy(look, moved: moved) }
            var facts = moved
            let list = self.facts()
            let shownCount: Int
            switch result.conclusion {
            case .tightForYou: shownCount = 1
            case .noPattern: shownCount = 2
            default: shownCount = 0
            }
            let rest = list.dropFirst(shownCount).filter { !(shownCount == 0 && $0 == "Kvotar recorded no blocks.") }
            facts += rest
            if case .roomToSpare = result.conclusion { facts += eachLimitsHighest }
            if let spend = evidence.monthly.creditsThisMonth ?? evidence.monthly.creditFigures.last {
                facts.append("Credit spend reported on \(day(spend.at)) was \(money(spend.amount, currency: spend.currency)).")
            }
            if case .weeklyOnce(.savedResetExtraRoom) = result.conclusion {} else if
                list.contains(where: { $0.hasPrefix("A saved reset was used on") && !$0.contains(" at ") }) {
                facts.append("The readings don’t show whether use passed one weekly allowance.")
            }
            if case .fitsButTight = result.conclusion,
               let sum = weeklyRecent.first(where: { $0.mark == .tight && $0.tightAt == nil }) {
                facts.append("At least \(floorPercent(sum.lowSum))% of one weekly allowance, across resets.")
            }
            var uniqueFacts: [String] = []
            for fact in facts where !uniqueFacts.contains(fact) { uniqueFacts.append(fact) }

            let all = stopRows()
            return .init(
                title: whyTitle, rule: ruleSentence, facts: uniqueFacts,
                stops: Array(all.prefix(maxStops)),
                showAllStops: all.count > maxStops ? "Show all \(all.count)" : nil,
                allStops: all, dated: datedRows(), coverage: coverage(), notes: notes(),
                prices: result.table.flatMap { stamp in
                    longDay(stamp.checked).map { "Plan prices: version \(stamp.version), checked \($0)." }
                })
        }

        /// Under an early look, only what it rests on: the rule, two lines in place of rule 8's
        /// sentences, the weeks counted, and what older readings are. The new readings' own
        /// counts, coverage and prices are left out, so no week is counted twice across the
        /// update.
        func earlyLookWhy(_ look: EarlyLook.Result, moved: [String]) -> PlanCheckPanel.Why {
            let facts = moved + ["To say this plan fits, Kvotar needs two weeks that pass the coverage check."]
                + [coverageStarted].compactMap { $0 }
            let dated = look.weeks.map { week in
                LabeledRow(label: "\(day(week.at)) · Weekly",
                           value: week.sources.isEmpty ? "100% used" : "100% used · older reading")
            }
            var notes = ["Older readings can’t show whether you were blocked, and don’t show every plan change."]
            var from: [String] = []
            if look.sources.contains(.kvotar) { from.append("from before this version of Kvotar") }
            if look.sources.contains(.codexLog) { from.append("from Codex’s own records on this Mac") }
            if look.sources.contains(.claudeApp) {
                from.append("from the Claude desktop app’s records on this Mac, matched by organization only")
            }
            if let first = from.first {
                notes.append("Some readings are " + ([first] + from.dropFirst().map { "some " + $0 })
                    .joined(separator: ", ") + ".")
            }
            if look.usesNoAccountRows {
                notes.append("Some are from before Kvotar told accounts apart. They are counted as this account’s.")
            }
            return .init(title: whyTitle, rule: ruleSentence, facts: facts, stops: [], showAllStops: nil,
                         allStops: [], dated: dated, coverage: [], notes: notes, prices: nil)
        }

        var eachLimitsHighest: [String] {
            let start = now - PlanCheckRules.roomWeeks * PlanCheckRules.weekSeconds
            return evidence.weeks.limits.compactMap { limit in
                guard let top = limit.weeks.filter({ $0.week.end > start }).compactMap(\.highestUsable).max()
                else { return nil }
                let name = limitName(limit.id)
                return "\(name.prefix(1).uppercased() + name.dropFirst()) limit: at most \(ceilPercent(top))% used."
            }
        }

        var ruleSentence: String {
            switch result.conclusion {
            case .stoppedWithCreditsLeft: return "Access stopped while a credit meter still had room. The cause is not known."
            case .monthlyKeepsRunningOut: return "A monthly limit reached in two months in a row."
            case .weeklyKeepsRunningOut: return "A weekly limit that ran out in 2 or more of the last 4 weeks. A week kept open by a saved reset counts too."
            case .fiveHourKeepsRunningOut: return "A 5-hour limit that closed access on 3 or more days in 30."
            case .modelKeepsRunningOut: return "One model’s weekly limit that ran out in 2 or more of the last 4 weeks."
            case .blocking: return "Blocked now, and the reset that ends the block is more than a day away or not known."
            case .tightForYou: return "Your answer says limits affected your work. It doesn’t show which limit."
            case .tooEarly:
                if result.earlyLook != nil {
                    return "An early look needs a weekly limit at 100% in 2 or more of the last 4 weeks."
                }
                return "A conclusion such as “This plan fits” needs two weeks that pass the coverage check."
            case .monthlyOnSchedule: return "A limit that rises on a schedule is not counted as running out."
            case .oneLongInterruption: return "One block of an hour or more, or of unknown length. One is not a pattern."
            case .roomToSpare: return "Eight weeks that pass the coverage check, every limit under 25%, and no block."
            case .modelReachedOnce: return "One model’s limit in one week. A pattern needs two weeks."
            case .fitsButTight, .oftenTight: return "A week is tight at 90% with more than a day to go, at an early reset from 90% or more with more than a day to go, or when more than one allowance was used across resets."
            case .weeklyOnce: return "One week is not a pattern."
            case .fits: return "At most one short block, and no tight week."
            case .noPattern: return "A pattern needs 2 of 4 weeks for a weekly limit, 3 days in 30 for the 5-hour limit, or 2 months in a row for a monthly one."
            }
        }

        /// Every recorded block; one the rules leave out says why: before this plan, in an hour
        /// whose answers named two plans, or while a change of plan is open.
        func stopRows() -> [LabeledRow] {
            let plan = result.plan
            return evidence.blocks.sorted { $0.firedAt > $1.firedAt }.map { block in
                let row = HistoryDisplay.blockRow(block)
                let at = Int(block.firedAt.timeIntervalSince1970)
                let why: String
                if let start = plan.countingStart, at < start {
                    why = "earlier plan"
                } else if plan.isDisputed(at) {
                    why = "plan unclear"
                } else if let pending = plan.pending, at >= pending.since {
                    why = "plan changing"
                } else {
                    return row
                }
                return LabeledRow(label: row.label, value: row.value + " · " + why)
            }
        }

        func datedRows() -> [LabeledRow] {
            var rows: [(Int, LabeledRow)] = []
            for limit in evidence.weeks.counting where limit.id.model != nil && limit.id.isWeekly {
                let recent = recentFour(limit.weeks)
                for point in limit.runOutPoints where recent.contains(where: { $0.week.start <= point.at && point.at < $0.week.end }) {
                    rows.append((point.at, LabeledRow(label: "\(day(point.at)) · \(limit.id.model ?? "") weekly",
                                                      value: "100% used")))
                }
            }
            let start = weeklyRecent.last?.week.start ?? (now - 28 * 86_400)
            for reset in evidence.weeks.earlyResets where reset.limit.isAccount && reset.limit.isWeekly && reset.at >= start {
                var value = reset.savedReset == .proven
                    ? "saved reset used at \(floorPercent(reset.usedAt))%" : "reset at \(floorPercent(reset.usedAt))%"
                // Seen only after a night without readings: the date is when it was first seen.
                if day(reset.before) != day(reset.at) { value += ", first seen" }
                rows.append((reset.at, LabeledRow(label: "\(day(reset.at)) · Weekly", value: value)))
            }
            for month in evidence.monthly.reached.suffix(2) {
                if let at = month.reachedAt {
                    rows.append((at, LabeledRow(label: "\(monthName(at)) · Monthly", value: "limit reached")))
                }
            }
            return rows.sorted { $0.0 > $1.0 }.map(\.1)
        }

        func coverage() -> [String] {
            guard let weekly else { return [] }
            let weeks: [LimitWeeks.LimitWeek]
            if case .roomToSpare = result.conclusion {
                weeks = Array(weekly.onAccountWeeks.filter { !$0.week.isOpen }.prefix(PlanCheckRules.roomWeeks))
            } else {
                weeks = Array(weekly.onAccountWeeks.filter { !$0.week.isOpen }.prefix(PlanCheckRules.recentWeeks))
            }
            guard !weeks.isEmpty else { return [] }
            // Rule 8's own count: a week meets the check only when every limit on record was
            // watched in it, the 5-hour limit's gaps included.
            let watched = Set(evidence.watchedWeeks.map(\.start))
            let met = weeks.filter { watched.contains($0.week.start) }.count
            let partly = weeks.filter { $0.isRead && !watched.contains($0.week.start) }.count
            let none = weeks.filter { !$0.isRead }.count
            var parts = ["\(met) \(met == 1 ? "week" : "weeks") met the coverage check"]
            if partly > 0 { parts.append("\(partly) \(partly == 1 ? "was" : "were") partly covered") }
            if none > 0 { parts.append("\(none) had no readings") }
            var out = [joined(parts) + "."]
            for week in weeks {
                let gaps = week.gaps.filter { $0.kind != .unprovenIdle }
                let lines = gaps.compactMap { gap -> String? in
                    guard let seconds = gap.seconds, seconds >= 60 else { return nil }
                    return "last reading \(Fmt.span(seconds: seconds)) before the \(gap.kind == .reset ? "reset" : "week’s end")"
                }
                if !lines.isEmpty {
                    out.append("Week to \(day(weekEnd(week.week))): \(lines.joined(separator: ", ")).")
                }
            }
            out.append("A week meets it with a reading at most 12 hours before each reset and before its end.")
            if evidence.weeks.limits.contains(where: { $0.id.isFiveHour }) {
                out.append("For the 5-hour limit, a gap of 5 hours or more needs the same weekly percentage on both sides, in the same weekly window.")
            }
            return out
        }

        func notes() -> [String] {
            var out: [String] = []
            if case .none(.pendingChange?) = result.action { out.append(unsettled) }
            if !evidence.closings.isEmpty { out.append("Closed time measures access only.") }
            if tool == .codex { out.append("A Codex week here is 7 days, counted back from now.") }
            if !evidence.weeks.earlyResets.isEmpty { out.append("An early reset alone doesn’t show who made it.") }
            if tool == .claude, evidence.monthly.months.contains(where: \.resetAssumed) {
                out.append("The month’s reset date is an estimate.")
            }
            if result.state.shared?.value == true { out.append("You told us this limit is shared.") }
            if result.hidden == .never { out.append("You answered Never, so there is no suggestion.") }
            if !context.identified { out.append(notIdentifiedNote) }
            return out
        }

        // MARK: The question

        func question() -> PlanCheckPanel.Question {
            let held = result.answer
            let title: String
            if let held {
                title = "Impact on your work · \(answerLabel(held))"
            } else if case .roomToSpare = result.conclusion {
                title = "Have you been holding back to stay within your limits?"
            } else {
                title = "Did limits affect your work?"
            }
            return .init(
                title: title,
                prompt: "In the last 30 days, how often did limits make you change or delay work?",
                options: WorkAnswer.allCases.map { .init(label: answerLabel($0), answer: $0) },
                chosen: held, clear: "Clear",
                footnote: "Optional. Saved on this Mac. It leaves only in a message or an extended diagnostics file that you share yourself.")
        }

        // MARK: Formatting

        func day(_ t: Int) -> String { Fmt.monthDay(Date(timeIntervalSince1970: TimeInterval(t))) }
        /// A day of a monthly cycle, in the cycle's own calendar (UTC): `Jan 25`, beside `day 25`.
        func cycleDay(_ t: Int) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "MMM d"
            return f.string(from: Date(timeIntervalSince1970: TimeInterval(t)))
        }
        func dateTime(_ t: Int) -> String {
            let date = Date(timeIntervalSince1970: TimeInterval(t))
            return "\(Fmt.monthDay(date)), \(Fmt.clock(date))"
        }
        /// The week's last second: `the week to Dec 8`.
        func weekEnd(_ week: LimitWeeks.Week) -> Int { week.end - 1 }

        func reachedMonths<S: Sequence>(_ months: S) -> String? where S.Element == MonthlyRecord.Month {
            let names = months.compactMap(\.reachedAt).map(monthName)
            return names.isEmpty ? nil : joined(names)
        }

        /// The monthly meter's figure in its own units: money with a currency, else credits.
        func monthly(_ raw: Double, _ meter: PlanCheckResult.MonthlyMeter) -> String {
            guard let currency = meter.currency else { return PlanCheckDisplay.credits(raw) }
            let exponent = Double(meter.exponent ?? 2)
            return money(Decimal(raw / pow(10, exponent)), currency: currency)
        }

        /// Money only with the currency it was sent in; nil without one.
        func money(_ m: PlanCheckResult.Money) -> String? {
            m.currency.map { PlanCheckDisplay.money(m.amount, currency: $0) }
        }
        func money(_ amount: Decimal, currency: String?) -> String { PlanCheckDisplay.money(amount, currency: currency) }
    }

    // MARK: Shared formatting

    /// The last four weeks of a limit, as the rules choose them: a week still open takes a place
    /// only when it was marked.
    static func recentFour(_ weeks: [LimitWeeks.LimitWeek]) -> [LimitWeeks.LimitWeek] {
        var out: [LimitWeeks.LimitWeek] = []
        for week in weeks {
            if week.week.isOpen {
                if week.mark != nil { out.append(week) }
                continue
            }
            out.append(week)
            if out.count == PlanCheckRules.recentWeeks { break }
        }
        return out
    }

    /// `5-hour`, `weekly`, `monthly`, `Fable weekly`.
    static func limitName(_ limit: PlanCheckLimit) -> String {
        if let model = limit.model { return limit.isWeekly ? "\(model) weekly" : model }
        if limit.isMonthly { return "monthly" }
        if limit.isFiveHour { return "5-hour" }
        if limit.isWeekly { return "weekly" }
        return DisplayFormatter.windowGrain(seconds: limit.seconds)?.lowercased() ?? "account"
    }

    static func stopLimitName(_ limit: StopReader.Limit) -> String {
        if limit.slot == "monthly" { return "monthly" }
        if limit.isFiveHour { return "5-hour" }
        if limit.isSevenDay { return "weekly" }
        return DisplayFormatter.windowGrain(seconds: limit.effectiveSeconds)?.lowercased() ?? "account"
    }

    /// Money as sent, without `.00` on a whole amount. A missing currency is USD.
    public static func money(_ amount: Decimal, currency: String?) -> String {
        var value = amount
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 0, .plain)
        return Fmt.money(major: amount, exponent: rounded == amount ? 0 : 2, currency: currency ?? "USD")
    }

    /// Codex's credits: `700 credits`.
    static func credits(_ value: Double) -> String { "\(Fmt.credits(value)) credits" }

    /// Floors round down, never to nearest: 120.6 reads 120.
    static func floorPercent(_ value: Double) -> String { "\(Int(value.rounded(.down)))" }

    /// An upper bound rounds up, so it stays a bound: 24.9 reads 25.
    static func ceilPercent(_ value: Double) -> String { "\(Int(value.rounded(.up)))" }

    /// A monthly cycle's month, in the calendar the cycle is counted in (UTC), so its name and
    /// its day numbers agree wherever the Mac is.
    static func monthName(_ t: Int) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "MMMM"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(t)))
    }

    /// `Dec 16, 2026` from the table's `yyyy-MM-dd`.
    static func longDay(_ stamp: String) -> String? {
        let parts = stamp.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "MMM d, yyyy"
        return f.string(from: date)
    }

    static func joined(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        default: return items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
    }

    static func timesWord(_ n: Int) -> String {
        switch n {
        case 1: return "once"
        case 2: return "twice"
        default: return "\(n) times"
        }
    }

    static func numberWord(_ n: Int) -> String {
        let words = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
        return n >= 0 && n < words.count ? words[n] : "\(n)"
    }

    static func answerLabel(_ answer: WorkAnswer) -> String {
        switch answer {
        case .never: return "Never"
        case .once: return "Once"
        case .aFewTimes: return "A few times"
        case .often: return "Often"
        case .notSure: return "Not sure"
        }
    }
}
