import Foundation
import KvotarCore

/// Every string of the Plan check window (docs/spec/stops-and-plan-check.md, "What the window
/// shows"; the words are the plan's own table). One `PlanCheckResult` in, one `PlanCheckPanel`
/// out: the heading's sentences, the chart, `How Kvotar decided this` and the request read the same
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

    public static let windowTitle = "Plan Check"
    public static let toolSwitchSpoken = "Tool"
    public static let reading = "Reading local records…"
    /// Said once in the body while a tool's first read runs.
    public static func loading(_ tool: Tool) -> String { "Reading \(toolName(tool)) history…" }
    public static let noToolReadings = "No readings of Claude Code or Codex yet."
    public static func noReadings(_ tool: Tool) -> String { "No \(toolName(tool)) limit readings yet" }
    public static let noReadingsNote = "Kvotar needs a limit reading for this account to compare usage."
    /// A kept result past its own deadline: history only, said so before the heading.
    public static func pastResult(_ date: Date) -> String { "Past result · Last updated at \(Fmt.clock(date))" }
    /// The window's footer help and the entry's accessibility hint.
    /// On the popover's Plan check entry: its tooltip and its spoken hint.
    public static let windowHelp = "Opens Plan Check in a separate window. Choose it again to bring the window forward."
    public static let couldNotRead = "Kvotar couldn’t read its own records just now."
    public static let tryAgain = "Try again"
    public static func keptFrom(_ date: Date) -> String {
        "Couldn’t update just now. This is from \(Fmt.clock(date))."
    }
    public static let couldNotSave = "Couldn’t save that. Nothing changed."
    public static let savedNotRead = "Saved, but this page couldn’t update."
    /// The dismissal (ruling 33 e): a quiet link on the `What to do` title line, under a
    /// `Consider …` heading only.
    public static let hideSuggestion = "Hide this suggestion"
    public static let setAside = "Suggestion hidden."
    public static let undo = "Undo"
    public static let writeToAdmin = "Write to your admin"
    public static let comparePlans = "Compare plans"
    public static let whyTitle = "How Kvotar decided this"
    public static let blockedTitle = "New requests are blocked."
    public static let unsettled =
        "Your plan may have changed. Kvotar needs another reading confirming it at least a day later."
    public static let maxStops = 10
    /// The popover: the line during a block, and the plan row below the limits (ruling 37),
    /// one button that opens that tool's tab, with its destination label and its spoken name.
    public static let reviewAccessOptions = "Review access options"
    public static let popoverButton = "Plan Check ›"
    public static let popoverButtonSpoken = "Open Plan Check"

    /// The plan row's words: `Claude · Max`, the tool and the plan the header names.
    public static func popoverRowTitle(_ tool: Tool, plan: String?) -> String {
        guard let plan, !plan.isEmpty else { return toolName(tool) }
        return "\(toolName(tool)) · \(plan)"
    }

    /// The plan row (rulings 32 and 37): the advice as its title, one reason line under a
    /// `Consider …` heading, and the plan as the quota title's badge; or the plan alone where there
    /// is no advice (set aside, expired, the first 24 hours, none).
    public static func popoverRow(_ tool: Tool, plan: String?, line: PlanCheckPopoverLine?) -> PlanCheckPopoverRow {
        let planTitle = popoverRowTitle(tool, plan: plan)
        guard let line, !line.text.isEmpty else {
            return .init(title: planTitle, reason: nil, badge: nil, icon: nil, destination: popoverButton,
                         accessibilityLabel: popoverButtonSpoken, accessibilityValue: planTitle, help: windowHelp,
                         tooltip: windowHelp, hasAdvice: false)
        }
        let reason = line.reason.flatMap { $0.isEmpty ? nil : $0 }
        var spokenReason = reason
        if spokenReason?.hasSuffix(".") == true { spokenReason?.removeLast() }
        let value = ([line.spoken] + [spokenReason].compactMap { $0 } + [planTitle]).joined(separator: ", ")
        return .init(title: line.text, reason: reason, badge: plan.flatMap { $0.isEmpty ? nil : $0 }, icon: line.icon,
                     destination: popoverButton, accessibilityLabel: popoverButtonSpoken, accessibilityValue: value,
                     help: windowHelp, tooltip: reason.map { "\($0)\n\(windowHelp)" } ?? windowHelp, hasAdvice: true)
    }

    /// The window's hover cards (ruling 26 f), drawn in the popover's card.
    public enum Cards {
        public static let hideSuggestion = "Hides this suggestion for 30 days, or until Kvotar’s conclusion changes."
        public static let comparePlans =
            "See how your recent weeks would fit other plans or a share of today’s allowance, with prices where Kvotar knows them."
        public static let writeToAdmin =
            "Opens a message you can edit, with the readings you choose to include. Kvotar sends nothing."
        public static let assumed = "Kvotar guessed who pays from your plan’s name. Choose I pay or My company to say."
        /// An info button's explanation as one card: its title in bold, then its paragraphs.
        public static func help(_ help: PlanCheckPanel.Help) -> String {
            (["**\(help.title)**"] + help.paragraphs).joined(separator: "\n\n")
        }
    }

    static func toolName(_ tool: Tool) -> String { tool == .claude ? "Claude" : "Codex" }
    static func creditsWord(_ tool: Tool) -> String { tool == .claude ? "usage credits" : "credits" }

    /// A limit spent with access open (ruling 29 d): work went on with credits only where credit
    /// spending rose; else credits were only available.
    static func creditsSentence(_ spent: Bool, tool: Tool) -> String {
        spent ? "Work went on with \(creditsWord(tool))."
            : "\(tool == .claude ? "Usage credits" : "Credits") were available."
    }

    // MARK: The panel

    /// `Who pays?` with `chosen` filled; `(assumed)` beside it where the developer didn't say. A
    /// click shows its payer this way, as said, before it is read back.
    public static func payerChoice(_ chosen: PlanTable.Payer?, told: Bool) -> PlanCheckPanel.PayerChoice {
        return .init(prompt: "Who pays for this plan?",
                     options: [.init(label: "I pay", payer: .developer),
                               .init(label: "My company", payer: .company)],
                     chosen: chosen, assumed: chosen != nil && !told ? "Assumed from plan" : nil,
                     help: payerHelp)
    }

    /// Why who pays matters, opened from the info button beside the choice (ui-review step 2).
    static let payerHelp = PlanCheckPanel.Help(
        title: "Why does this matter?",
        paragraphs: [
            "If you pay, Kvotar helps you compare plans and prices. If your company pays, you can preview a request for your administrator. Only an administrator can change some limits, even if you pay.",
            "This choice applies to this account. It won’t change your bill or send a message.",
        ],
        button: "Why does this matter?")

    static let largerAllowance = "If limits delayed your work, try a larger allowance in Compare plans."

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
        var weeklyRecent: [LimitWeeks.LimitWeek] { weekly.map { LimitWeeks.recentCompleted($0.weeks) } ?? [] }

        /// The block box shows outside rule 6, while new requests are blocked.
        var showsBlockBox: Bool {
            guard result.block != nil else { return false }
            if case .blocking = result.conclusion { return false }
            return true
        }

        func panel() -> PlanCheckPanel {
            let (heading, said) = headingAndSentences()
            // The evidence line gives the count of weeks with readings: no sentence repeats it.
            let basis = self.basis
            // The advice that goes with Compare plans stands apart from the evidence, beside its
            // button.
            let lead = said.first { $0 == PlanCheckDisplay.largerAllowance }
            let all = (basis == nil ? said : said.filter { $0 != thinHistoryCount }).filter { $0 != lead }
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
            let advice = advice(request: request)
            // Ruling 28: one recommendation, worked out once in Core; the finding is its reason.
            let core = result.recommendation(table: context.table, identified: context.identified)
            var rec = recommendation(core, finding: heading, said: said, suggestion: PlanCheckDisplay.suggestion(self),
                                     request: request)
            if case .setAside = advice { rec = rec.settingAside(finding: heading) }
            let comparison = PlanCheckDisplay.comparison(self)
            let form = PlanCheckDisplay.priceForm(self)
            let rows = ordered(limitRows())
            let plans = PlanCheckPlans(result: result, table: context.table, planBadge: context.planBadge,
                                       priceLink: form == nil ? nil : form?.entered == nil ? "Enter your price" : "Edit price")
            return PlanCheckPanel(
                tool: tool, identity: identity(), blockBox: blockBox(), recommendation: rec, heading: heading,
                sentences: shown, basis: basis, assumes: assumes,
                compare: compareButton(advice), compareLead: lead,
                limitsTitle: "Limits and weeks", limits: rows, limitsNote: limitsNote(),
                legend: legend(rows),
                selectHint: rows.contains { ($0.bars + [$0.open].compactMap { $0 }).contains { $0.detail != nil } }
                    ? "Select a week for details" : nil,
                datesCaption: "Week ending", latest: latest(rows), monthly: monthly,
                review: "Review \(toolName) ›",
                chart: chart(), advice: advice,
                adviceWarning: !context.identified && request != nil ? notIdentifiedNote : nil,
                why: why(moved: moved), question: question(),
                comparison: comparison, plans: plans, priceForm: form, request: request,
                conclusionKey: result.conclusion.key, stopRunID: result.lineKey.stopRunID,
                line: line(rec), recheckAt: result.recheckAt)
        }

        /// The popover plan row's recommendation, where the rule shows one at the read (ruling
        /// 29 c): the heading, a Keep too, or during a block `Review access options`, because the
        /// block is described above it, with the warning triangle (ruling 34). Plain words, no
        /// arrow: the row's button is the way in.
        func line(_ rec: PlanCheckPanel.Recommendation) -> PlanCheckPanel.Line? {
            guard PlanCheckLine.visible(result, now: result.asOf), !rec.setAside else { return nil }
            if result.block != nil {
                let spoken = PlanCheckDisplay.reviewAccessOptions
                return .init(text: spoken, spoken: spoken, icon: .blocked)
            }
            var spoken = rec.heading
            if spoken.hasSuffix(".") { spoken.removeLast() }
            return .init(text: spoken, spoken: spoken)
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
            var identity = PlanCheckPanel.Identity(
                title: title, account: account, notIdentified: !context.identified,
                payer: label, payerChange: "Change", payerChangeSpoken: "Change to \(other)",
                payerQuestion: question, payerChoice: payerChoice())
            identity.cardTitle = ownPlanName.map { "\(toolName) · \($0)" } ?? toolName
            return identity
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

        func headingAndSentences(_ conclusion: PlanCheckResult.Conclusion? = nil) -> (String, [String]) {
            switch conclusion ?? result.conclusion {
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
                if let codex = windowsKeepRunningOut(ranOut: ranOut) { return codex }
                let rescued = weeks - ranOut
                var s: [String] = []
                // Out of the completed weeks there are, as the request counts them.
                let n = weeklyRecent.isEmpty ? PlanCheckRules.recentWeeks : weeklyRecent.count
                if rescued == 0 {
                    s.append("It ran out \(ofTheLast(ranOut, n, "weeks")).")
                } else if ranOut > 0 {
                    s.append("In the last \(n) weeks, it ran out in \(ranOut) and a saved reset kept it open in \(rescued).")
                } else {
                    s.append("A saved reset kept it open \(ofTheLast(rescued, n, "weeks")).")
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
                var s = ["It reached 100% \(modelWeeks(weeks))."]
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
                    s.append("On \(day(given.at)) \(PlanCheckDisplay.datedAnswer) \(how).")
                }
                if let first = facts().first { s.append(first) }
                return ("This plan is tight for you.", s)

            case .tooEarly:
                return thinHistory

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
                        weekly?.runOutPoints.first { week.week.holds($0.at) }?.at
                    }
                    // Credits are named only where a stop on credits holds the run-out.
                    let s = at.map { at in
                        spentCredits(at) ? ["It reached 100% on \(day(at)), and work went on with \(creditsWord(tool))."]
                            : onCredits(at) ? ["It reached 100% on \(day(at)).", creditsSentence(false, tool: tool)]
                            : ["It reached 100% on \(day(at))."]
                    } ?? []
                    return ("Your weekly limit ran out once.", s)
                case .nearlyRanOut:
                    // A Codex window's end names the limit that read high, never the weekly limit
                    // where that read low.
                    let model = rescuedWeekReset?.windowEnd?.limit.model
                    return (model.map { "Your \($0) weekly limit nearly ran out once." }
                            ?? "Your weekly limit nearly ran out once.", savedResetSentence.map { [$0] } ?? [])
                case .savedResetUsed:
                    return ("You used a saved reset one week.", savedResetSentence.map { [$0] } ?? [])
                case .savedResetExtraRoom:
                    var s = savedResetSentence.map { [$0] } ?? []
                    s.append("Recorded use passed one weekly allowance before the original reset date.")
                    return ("A saved reset gave you extra room one week.", s)
                }

            case .fits:
                if let earlierPressure { return earlierPressure }
                return ("This plan fits.", [evidence.stops.isEmpty
                        ? "Kvotar recorded no blocks or tight weeks."
                        : "Kvotar recorded one short block and no tight weeks."])

            case .noPattern:
                if let openPressure { return openPressure }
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

        /// Rule 3's weeks counted from older readings alone, by their run-out: the request's lines
        /// and How Kvotar decided this list the same ones.
        var olderWeeklyHits: [Int] {
            result.weeklyHistory.completed.prefix(PlanCheckRules.recentWeeks).compactMap(\.hit)
                .filter { $0.claim.counts && !$0.newReading }.map(\.at)
        }

        /// The weekly limit's own closings inside the last four weeks.
        var weeklyEnd: Int { weeklyRecent.first?.week.end ?? now + 1 }
        var weeklyClosings: [StopReader.Closing] {
            let start = weeklyRecent.last?.week.start ?? (now - 28 * 86_400)
            return evidence.closings.filter { closing in
                closing.startAt >= start && closing.startAt < weeklyEnd && closing.isSevenDayClosing
            }
        }

        var weeklyClosedSentence: String? {
            if let total = knownTotal(weeklyClosings) {
                return "\(toolName) was closed for about \(Fmt.span(seconds: total)) in total."
            }
            // Said of the weeks together only where every run-out in them went on with credits.
            let start = weeklyRecent.last?.week.start ?? (now - 28 * 86_400)
            let recent = weekly?.runOuts.filter { $0 >= start && $0 < weeklyEnd } ?? []
            if weeklyClosings.isEmpty, !recent.isEmpty, recent.allSatisfy(onCredits) {
                return creditsSentence(recent.allSatisfy(spentCredits), tool: tool)
            }
            return nil
        }

        /// The run-out at `at` went on with credits, as Core decided it for that run-out.
        func onCredits(_ at: Int) -> Bool { evidence.weeklyRunOutsOnCredits.contains(at) }
        /// And credit spending rose during its stop (ruling 29 d).
        func spentCredits(_ at: Int) -> Bool { evidence.weeklyRunOutsSpendingCredits.contains(at) }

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

        /// Each limit's highest reading over the eight comparable weeks of the record, older
        /// rows counted on the plan now included (as its rows show them): the highest of them.
        var highestRecorded: (limit: PlanCheckLimit, percent: Double)? {
            var best: (PlanCheckLimit, Double)?
            for (limit, top) in recordHighs where top > (best?.1 ?? -1) { best = (limit, top) }
            return best
        }

        /// Each limit's highest reading in its eight assessed weeks and the open one: a new
        /// reading or an older one counted on the plan now, never another plan's.
        var recordHighs: [(PlanCheckLimit, Double)] {
            result.weeklyHistory.limits.compactMap { record in
                let rows = [record.open].compactMap { $0 } + record.assessment
                let top = rows.flatMap { [$0.observed, $0.countedPeak].compactMap { $0 } }.max()
                return top.map { (record.limit, $0) }
            }
        }

        /// `in 2 of the last 4 weeks`, out of the weeks counted; every one: `in both of the last 2
        /// weeks`, `in all of the last 3 weeks`, `in the last week`.
        func ofTheLast(_ k: Int, _ n: Int, _ unit: String) -> String {
            guard k == n else { return "in \(k) of the last \(n) \(unit)" }
            switch n {
            case 1: return "in the last \(unit.dropLast())"
            case 2: return "in both of the last 2 \(unit)"
            default: return "in all of the last \(n) \(unit)"
            }
        }

        /// The model rule's count out of that model's own completed weeks, the ones the request
        /// counts (review-c10 must fix 3).
        func modelWeeks(_ k: Int) -> String {
            ofTheLast(k, modelLimit.map { LimitWeeks.recentCompleted($0.weeks).count } ?? PlanCheckRules.recentWeeks, "weeks")
        }

        /// The limit the model rule chose: by its ID, so two limits with one name are not mixed.
        var modelLimit: LimitWeeks.Limit? {
            guard let id = evidence.modelLimit else { return nil }
            return evidence.weeks.counting.first { $0.id == id }
        }

        func modelRunOutDates(_ model: String) -> [Int] {
            guard let limit = modelLimit else { return [] }
            return modelHits(limit).map(\.at)
        }

        /// A model's run-outs in its last four completed weeks, as the rules count them: on the one
        /// timeline of older and new readings, a counted older hit included (ruling 13).
        func modelHits(_ limit: LimitWeeks.Limit) -> [(at: Int, older: Bool)] {
            let rows = result.weeklyHistory.record(limit.id)?.completed ?? []
            return LimitWeeks.recentCompleted(limit.weeks).compactMap { week in
                if let row = rows.first(where: { $0.period == week.week }) {
                    guard let hit = row.hit, hit.claim.counts else { return nil }
                    return (hit.at, !hit.newReading)
                }
                guard week.mark == .ranOut else { return nil }
                return limit.runOutPoints.first { week.week.holds($0.at) }.map { ($0.at, false) }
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

        /// The week's first proven saved reset: `A saved reset was used on Dec 8, at 94% used.`; for
        /// a Codex window, what its early end shows.
        var savedResetSentence: String? {
            guard let reset = rescuedWeekReset else { return nil }
            if let sentence = windowEndSentence(reset) { return sentence }
            return "A saved reset was used on \(day(reset.at)), at \(floorPercent(reset.usedAt))% used."
        }

        /// The first proven rescue of the account weekly limit in its first rescued recent week.
        var rescuedWeekReset: LimitWeeks.EarlyReset? {
            guard let week = weeklyRecent.first(where: { $0.mark == .rescued }) else { return nil }
            return weeklyResets.first { $0.rescue == .proven && week.week.holds($0.markAt) }
        }

        /// Every Codex window that ended early, the windows before Kvotar's first run included:
        /// those are classified from the older readings (`PlanCheckHistory.olderResets`).
        var windowEnds: [LimitWeeks.EarlyReset] {
            (evidence.weeks.earlyResets + result.weeklyHistory.olderResets).filter { $0.windowEnd != nil }
        }

        /// The account weekly limit's early resets every surface reads: the new readings', and
        /// the Codex windows that ended early before Kvotar's first run. An older drop that ended
        /// no window proves nothing and is left out.
        var weeklyResets: [LimitWeeks.EarlyReset] {
            (evidence.weeks.earlyResets + result.weeklyHistory.olderResets.filter { $0.windowEnd != nil })
                .filter { $0.limit.isAccount && $0.limit.isWeekly }
                .sorted { ($0.at, $0.limit) < ($1.at, $1.limit) }
        }

        /// The early ends of Codex weekly windows that count as pressure (ruling 23c), in the
        /// completed weeks given, newest first: one per window.
        func windowPressure(in weeks: [LimitWeeks.Week]) -> [LimitWeeks.EarlyReset] {
            weeks.compactMap { week in
                windowEnds.first { $0.windowEnd?.pressure == true && week.holds($0.markAt) }
            }
        }

        /// What a Codex window's early end shows, no more: the limit that read high just before
        /// it, or the saved reset that the provider's count or the developer's Yes proves. The
        /// window is named by its last reading. Nil for any other reset.
        func windowEndSentence(_ reset: LimitWeeks.EarlyReset) -> String? {
            guard let end = reset.windowEnd else { return nil }
            let window = "the window to \(day(reset.markAt))"
            let high = end.percent >= PlanCheckRules.tightPercent && end.answer != .denied
            let name = end.limit.model ?? "The weekly limit"
            let pct = floorPercent(end.percent)
            if end.answer == .confirmed || reset.savedReset == .proven {
                if high { return "\(name) was at \(pct)% when a saved reset ended \(window)." }
                let who = end.answer == .confirmed ? "You said a saved reset" : "A saved reset"
                return "\(who) ended \(window), at \(pct)% used."
            }
            return "\(name) was at \(pct)% when \(window) was reset."
        }

        /// Rule 3 on Codex, where weekly windows ended early under pressure: the limit that read
        /// high is named, nothing is said of a saved reset the readings don't prove, and the
        /// windows are counted as there are. Nil where no window ended so.
        func windowsKeepRunningOut(ranOut: Int) -> (String, [String])? {
            let ends = windowPressure(in: weeklyRecent.map(\.week)).compactMap(\.windowEnd)
            guard !ends.isEmpty else { return nil }
            let n = weeklyRecent.count
            let names = Set(ends.map { PlanCheckDisplay.limitName($0.limit) })
            var s: [String] = []
            if ranOut > 0 { s.append("It ran out in \(ranOut) of the last \(n) windows.") }
            let low = ends.map(\.percent).min() ?? 0
            let same = ends.allSatisfy { floorPercent($0.percent) == floorPercent(low) }
            let at = same ? "\(floorPercent(low))%" : "\(floorPercent(low))% or more"
            let subject: String
            if names.count == 1, let model = ends.first?.limit.model {
                subject = "with \(model) at \(at)"
            } else if names == ["weekly"] {
                subject = "with the weekly limit at \(at)"
            } else {
                subject = "with a limit at \(at)"
            }
            if ends.allSatisfy({ $0.percent >= PlanCheckRules.tightPercent && $0.answer != .denied }) {
                s.append("A weekly window ended early \(subject) in \(ends.count) of the last \(n) windows.")
            } else {
                s.append("A weekly window ended early under pressure in \(ends.count) of the last \(n) windows.")
            }
            if ranOut > 0, let closed = weeklyClosedSentence { s.append(closed) }
            let heading: String
            if ranOut >= 2 {
                heading = "Your weekly limit keeps running out."
            } else if names.count == 1, let name = names.first, ranOut == 0 || name == "weekly" {
                heading = "Your \(name) limit keeps getting tight."
            } else {
                heading = "Your limits keep getting tight."
            }
            return (heading, s)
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
                let ran = modelHits(limit).count
                if ran > 0, let model = limit.id.model {
                    out.append("\(model) reached its weekly limit \(ofTheLast(ran, LimitWeeks.recentCompleted(limit.weeks).count, "weeks")).")
                }
            }
            if let month = evidence.monthly.reached.last(where: { ($0.reachedAt ?? 0) >= evidence.periodStart }),
               let at = month.reachedAt {
                out.append("The monthly limit was reached in \(monthName(at)).")
            }
            if let block = evidence.blocks.last(where: \.continuedOnCredits) {
                // A stop whose spent limits were all read past their reset names none.
                let name = block.limit.map { "The \(stopLimitName($0)) limit" } ?? "A limit"
                out.append(block.creditsRose
                    ? "\(name) reached 100% on \(Fmt.monthDay(block.firedAt)), and work went on with \(creditsWord(tool))."
                    : "\(name) reached 100% on \(Fmt.monthDay(block.firedAt)). \(creditsSentence(false, tool: tool))")
            }
            // A Codex window's early end is said by the heading and the window's own row, never as
            // a saved reset.
            let ended = Set(windowPressure(in: weeklyRecent.map(\.week)).map(\.markAt))
            let rescued = weeklyRecent.filter { week in
                week.mark == .rescued && !ended.contains(where: week.week.holds)
            }.count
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
            let early = weeklyResets.filter { $0.at >= start }
            if let used = early.last(where: { $0.savedReset == .proven && $0.rescue == nil }) {
                out.append("A saved reset was used on \(day(used.markAt)).")
            }
            if early.contains(where: { $0.savedReset == .unknown && $0.windowEnd == nil }) {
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
            return .init(marks: marks, range: range, spoken: spoken,
                         caption: "Raised marks show days when a block began")
        }

        // MARK: Advice

        func advice(request: PlanCheckRequest?) -> PlanCheckPanel.Advice {
            // An active Not now, once, before the action or the payer: set aside with its Undo,
            // whatever the answer, the payer or whether an action remains; a request stays
            // reachable as its link.
            if result.hidden == .notNow {
                return .setAside(notice: setAside, undo: undo, link: request == nil ? nil : writeToAdmin)
            }
            switch result.action {
            case .none(.smallerNotCheaperAtYourPrice?):
                let smaller = rowName(result.plan.row?.smaller.planId) ?? "the smaller plan"
                return .link(note: "At your price, \(smaller) would not cost less.", label: comparePlans,
                             opens: .comparison)
            case .none(.pricesNotComparable?):
                let smaller = rowName(result.plan.row?.smaller.planId) ?? "the smaller plan"
                return .link(note: "Your price is in another currency than \(smaller)’s, so Kvotar can’t say which costs less.",
                             label: comparePlans, opens: .comparison)
            case .none:
                // A company pays and nothing supports an ask: the developer may still ask.
                if let request, request.neutral { return .link(note: nil, label: writeToAdmin, opens: .request) }
                return .none
            case .compare:
                guard let suggestion = PlanCheckDisplay.suggestion(self), result.hidden != .never else { return .none }
                return .shown(suggestion)
            case .request:
                guard let request else { return .none }
                if result.hidden == .never { return .link(note: nil, label: writeToAdmin, opens: .request) }
                return .shown(.init(title: request.suggestion, line: nil, button: writeToAdmin, opens: .request))
            }
        }

        // MARK: How Kvotar decided this

        func why(moved: [String]) -> PlanCheckPanel.Why {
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
                allStops: all, dated: datedRows(), coverage: coverage(), notes: notes() + olderNotes,
                prices: result.table.flatMap { stamp in
                    longDay(stamp.checked).map { "Plan prices: version \(stamp.version), checked \($0)." }
                })
        }

        /// Rule 3 counted a week from older readings alone: what those readings are
        /// (docs/spec/plan-check-v2.md, "Older records").
        var olderNotes: [String] {
            guard case .weeklyKeepsRunningOut = result.conclusion else { return [] }
            let hits = result.weeklyHistory.completed.prefix(PlanCheckRules.recentWeeks)
                .compactMap(\.hit).filter { $0.claim.counts && !$0.newReading }
            guard !hits.isEmpty else { return [] }
            let sources = hits.reduce(into: Set<EarlyLook.Source>()) { $0.formUnion($1.sources) }
            var notes = ["Older readings can’t show whether you were blocked, and don’t show every plan change."]
            var from: [String] = []
            if sources.contains(.kvotar) { from.append("from before this version of Kvotar") }
            if sources.contains(.codexLog) { from.append("from Codex’s own records on this Mac") }
            if let first = from.first {
                notes.append("Some readings are " + ([first] + from.dropFirst().map { "some " + $0 })
                    .joined(separator: ", ") + ".")
            }
            if hits.contains(where: \.noAccount) {
                notes.append("Some are from before Kvotar told accounts apart. They are counted as this account’s.")
            }
            return notes
        }

        var eachLimitsHighest: [String] {
            recordHighs.map { limit, top in
                let name = limitName(limit)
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
                switch plan.exclusion(at) {
                case .earlierPlan?: why = "earlier plan"
                case .planUnclear?: why = "plan unclear"
                case .planChanging?: why = "plan changing"
                case nil: return row
                }
                return LabeledRow(label: row.label, value: row.value + " · " + why)
            }
        }

        func datedRows() -> [LabeledRow] {
            var rows: [(Int, LabeledRow)] = []
            for limit in evidence.weeks.counting where limit.id.model != nil && limit.id.isWeekly {
                for hit in modelHits(limit) {
                    rows.append((hit.at, LabeledRow(label: "\(day(hit.at)) · \(limit.id.model ?? "") weekly",
                                                    value: hit.older ? "100% used · older reading" : "100% used")))
                }
            }
            // Rule 3's weeks counted from older readings alone: dated by their run-out.
            if case .weeklyKeepsRunningOut = result.conclusion {
                for at in olderWeeklyHits {
                    rows.append((at, LabeledRow(label: "\(day(at)) · Weekly", value: "100% used · older reading")))
                }
            }
            let start = weeklyRecent.last?.week.start ?? (now - 28 * 86_400)
            for reset in weeklyResets where reset.at >= start {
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
            switch result.conclusion {
            case .roomToSpare, .tooEarly:
                weeks = Array(weekly.onAccountWeeks.filter { !$0.week.isOpen }.prefix(PlanCheckRules.assessmentWeeks))
            default:
                weeks = LimitWeeks.recentCompleted(weekly.onAccountWeeks)
            }
            guard !weeks.isEmpty else { return [] }
            // Rule 8's own count: a week meets the check only when every limit on record was
            // watched in it, the 5-hour limit's gaps included.
            let watched = Set(evidence.watchedWeeks.map(\.start))
            let met = weeks.filter { watched.contains($0.week.start) }.count
            let earlier = Set(result.weeklyHistory.assessment.compactMap { $0.earlierPeak == nil ? nil : $0.period })
            let read = weeks.filter { $0.isRead || earlier.contains($0.week) }
            let partly = read.filter { !watched.contains($0.week.start) }.count
            let none = weeks.count - read.count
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
            if tool == .codex {
                out.append("A Codex week here is one of its weekly windows, with the same dates as in the menu bar.")
            }
            if !evidence.weeks.earlyResets.isEmpty { out.append("An early reset alone doesn’t show who made it.") }
            if tool == .claude, evidence.monthly.months.contains(where: \.resetAssumed) {
                out.append("The month’s reset date is an estimate.")
            }
            // Said of the monthly limit only: the answer is about that limit (review-c10 must fix 1).
            if result.state.shared?.value == true, case .monthlyKeepsRunningOut = result.conclusion {
                out.append("You told us this limit is shared.")
            }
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
            var question = PlanCheckPanel.Question(
                title: title,
                prompt: "How often did limits change or delay your work?",
                span: "In the last 30 days · Optional",
                saved: "Saved on this Mac", clearHint: "Select again to clear",
                options: WorkAnswer.allCases.map { .init(label: answerLabel($0), answer: $0) },
                chosen: held, clear: "Clear",
                footnote: PlanCheckDisplay.answersStay)
            question.effect = PlanCheckDisplay.answerRule(held, company: result.payer.value == .company)
            if held?.asksHowAdjusted == true {
                question.followUp = .init(title: "How did you adjust your work?", hint: "Select all that apply",
                                          options: PlanCheckDisplay.adjustmentOptions,
                                          chosen: result.state.heldAdjustments,
                                          rule: PlanCheckDisplay.adjustmentRule)
            }
            return question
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
        func clock(_ t: Int) -> String { Fmt.clock(Date(timeIntervalSince1970: TimeInterval(t))) }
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

    /// The one list of ways work was adjusted (ruling 28 c): the follow-up's and the request's.
    /// Under the question: where the answers are kept (ruling 33 d). Kvotar sends them nowhere.
    public static let answersStay = "Your answers stay on this Mac."

    /// The line under the answers (ruling 33 a, c, h): the rule for the answer held, true of the
    /// rules as built. A company payer is asked for more in place of paying more.
    public static func answerRule(_ answer: WorkAnswer?, company: Bool) -> String {
        switch answer {
        case nil: return "Your answer changes what Kvotar recommends."
        case .never?:
            return company ? "Kvotar won’t suggest asking for more."
                : "Kvotar won’t suggest paying more. It may suggest a smaller plan if your usage fits one."
        case .once?:
            return company ? "Once isn’t enough to suggest asking for more." : "Once isn’t enough to suggest a larger plan."
        case .aFewTimes?:
            return "Kvotar suggests \(company ? "asking for more" : "a larger plan") only if you postponed work or used less AI."
        case .often?:
            return "Kvotar suggests \(company ? "asking for more" : "upgrading") when a limit keeps running out."
        case .notSure?: return "Kvotar goes by your readings alone."
        }
    }

    /// The question's last line: `Select again to clear. Your answers stay on this Mac.` once an
    /// answer holds, `Your answers stay on this Mac.` before.
    public static func questionFootnote(_ q: PlanCheckPanel.Question) -> String {
        q.chosen == nil ? q.footnote : "\(q.clearHint). \(q.footnote)"
    }

    /// Under the follow-up's choices (ruling 33 b).
    public static let adjustmentRule = "Postponed work and used less AI count as lost work. The others mean you got through."

    public static let adjustmentOptions: [PlanCheckPanel.AdjustmentOption] =
        WorkAdjustment.allCases.map { .init(label: adjustmentLabel($0), adjustment: $0) }

    static func adjustmentLabel(_ a: WorkAdjustment) -> String {
        switch a {
        case .waitedForReset: return "Waited for a reset"
        case .switchedModels: return "Switched models"
        case .switchedProvider: return "Switched to another provider"
        case .boughtCredits: return "Bought extra credits"
        case .postponedWork: return "Postponed work"
        case .usedLessAI: return "Used less AI to stay within limits"
        }
    }

    /// The same choice inside "Because of usage limits, I …".
    static func adjustmentPhrase(_ a: WorkAdjustment) -> String {
        switch a {
        case .waitedForReset: return "waited for a reset"
        case .switchedModels: return "switched models"
        case .switchedProvider: return "switched to another provider"
        case .boughtCredits: return "bought extra credits"
        case .postponedWork: return "postponed work"
        case .usedLessAI: return "used less AI to stay within limits"
        }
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
