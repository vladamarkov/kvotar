import Foundation

/// The developer's answer to the question about work (docs/spec/stops-and-plan-check.md, "The
/// question about work").
public enum WorkAnswer: String, Sendable, Equatable, Codable, CaseIterable {
    case never
    case once
    case aFewTimes = "a_few_times"
    case often
    case notSure = "not_sure"

    /// `A few times` and `Often` give rule 7 and the stronger wording.
    public var saysTight: Bool { self == .aFewTimes || self == .often }
}

/// How the developer adjusted their work around limits (ruling 28 c), asked only after `Once`,
/// `A few times` or `Often`. Categories only, never free text. The admin request offers the same
/// list.
public enum WorkAdjustment: String, Sendable, Equatable, Codable, CaseIterable {
    case waitedForReset = "waited_for_reset"
    case switchedModels = "switched_models"
    case switchedProvider = "switched_provider"
    case boughtCredits = "bought_credits"
    case postponedWork = "postponed_work"
    case usedLessAI = "used_less_ai"

    /// Work held back by limits: no smaller plan is recommended.
    public var blocksDowngrade: Bool { self == .postponedWork || self == .usedLessAI }
}

extension WorkAnswer {
    /// The answers the follow-up question is asked after.
    public var asksHowAdjusted: Bool { self == .once || self == .aFewTimes || self == .often }
}

/// What the plan check found for one account at one time: cases and numbers, no sentences. The
/// words are the display package's.
public struct PlanCheckResult: Sendable, Equatable {

    /// Who pays: the plan's guess, or what the developer said.
    public struct Payer: Sendable, Equatable {
        public let value: PlanTable.Payer
        public let told: Bool
    }

    /// New requests blocked now (rule 6's block).
    public struct CurrentBlock: Sendable, Equatable {
        /// Unix seconds: the closing's first reading.
        public let since: Int
        /// The full account limits of the last reading whose resets have not passed by more than
        /// 60 s, or are unknown. A model never holds access. Empty: none is named.
        public let holding: [PlanCheckLimit]
        /// The latest of their resets; nil when one is unknown, or none holds it.
        public let returnsAt: Int?
        /// The limit whose reset is `returnsAt`, the one that holds the block longest; the widest
        /// where two reset together. Nil with `returnsAt`.
        public let returnsWith: PlanCheckLimit?
        /// The earliest of their known resets: the holding set changes then.
        public let changesAt: Int?
        /// The last reading's credits were at their cap.
        public let creditMeterFull: Bool
        public let closedProvenUntil: Int?
        /// The credit meter's cap as the last reading sent it, while it is full.
        public let creditCap: Money?
        /// Unix seconds: the first reading seen with the meter at that cap, through the runs that
        /// stayed at it, and not before the block began; nil where none is known. Never the
        /// block's start where no meter was read then.
        public let creditCapSeenAt: Int?
    }

    /// An amount as the provider sent it: exact decimal text in major units, with its currency
    /// and exponent when sent.
    public struct Money: Sendable, Equatable {
        public let amount: Decimal
        public let currency: String?
        public let exponent: Int?

        public init(amount: Decimal, currency: String?, exponent: Int?) {
            self.amount = amount
            self.currency = currency
            self.exponent = exponent
        }
    }

    /// The monthly meter at the latest reading: what is used of the cap. Nil currency: Codex's
    /// credits.
    public struct MonthlyMeter: Sendable, Equatable {
        /// Unix seconds.
        public let at: Int
        public let used: Double
        public let cap: Double
        public let currency: String?
        public let exponent: Int?
    }

    public enum Room: Sendable, Equatable {
        case toSpare
        /// On a company seat.
        case companySeat
        /// No smaller plan.
        case fits
        /// The answer `Once`, on a plan the developer pays.
        case hadRoomButOnce
    }

    public enum OnceKind: Sendable, Equatable {
        case ranOut
        /// Rescued by a saved reset used at 90 % or more.
        case nearlyRanOut
        /// Rescued by a saved reset used below 90 %.
        case savedResetExtraRoom
        /// A Codex window the developer said a saved reset ended, with nothing read at 90 % or
        /// more: a saved reset was used, with no claim of how much use it held.
        case savedResetUsed
    }

    /// What rule 16 names.
    public enum Seen: Sendable, Equatable {
        case stops(Int)
        case fiveHourDays(Int)
        case weeklyRunOutWeeks(Int)
        case weeklyRescuedWeeks(Int)
        case tightWeeks(Int)
        case possibleMarks
        case modelRunOuts(model: String, weeks: Int)
        case monthlyReached
        case reachedOnCredits(Int)
    }

    /// One case per heading in the spec, plus `oftenTight`.
    public enum Conclusion: Sendable, Equatable {
        /// 1.
        case stoppedWithCreditsLeft
        /// 2.
        case monthlyKeepsRunningOut(shared: Bool)
        /// 3. Fewer than two weeks that really ran out: keeps getting tight.
        case weeklyKeepsRunningOut(weeks: Int, ranOutWeeks: Int)
        /// 4.
        case fiveHourKeepsRunningOut(days: Int)
        /// 5.
        case modelKeepsRunningOut(model: String, weeks: Int)
        /// 6.
        case blocking
        /// 7.
        case tightForYou
        /// 8. `tooFewReadings`: Kvotar has run for two weeks or more.
        case tooEarly(tooFewReadings: Bool)
        /// 9.
        case monthlyOnSchedule
        /// 10. Nil seconds: of unknown length.
        case oneLongInterruption(seconds: Int?)
        /// 11.
        case roomToSpare(Room)
        /// 12.
        case modelReachedOnce(model: String, times: Int)
        /// 13.
        case fitsButTight(weeks: Int)
        /// Three or four tight weeks and nothing worse.
        case oftenTight(weeks: Int)
        /// 14.
        case weeklyOnce(OnceKind)
        /// 15.
        case fits
        /// 16.
        case noPattern(seen: [Seen])

        /// The spec's rule number; `oftenTight` comes after 13.
        public var rule: Double {
            switch self {
            case .stoppedWithCreditsLeft: return 1
            case .monthlyKeepsRunningOut: return 2
            case .weeklyKeepsRunningOut: return 3
            case .fiveHourKeepsRunningOut: return 4
            case .modelKeepsRunningOut: return 5
            case .blocking: return 6
            case .tightForYou: return 7
            case .tooEarly: return 8
            case .monthlyOnSchedule: return 9
            case .oneLongInterruption: return 10
            case .roomToSpare: return 11
            case .modelReachedOnce: return 12
            case .fitsButTight: return 13
            case .oftenTight: return 13.5
            case .weeklyOnce: return 14
            case .fits: return 15
            case .noPattern: return 16
            }
        }

        /// The conclusion `Not now` was given for: the case, without its counts.
        public var key: String {
            switch self {
            case .oftenTight: return "often_tight"
            case .modelKeepsRunningOut(let model, _): return "rule_5.\(model)"
            case .modelReachedOnce(let model, _): return "rule_12.\(model)"
            default: return "rule_\(Int(rule))"
            }
        }
    }

    /// Rule 1's proof: the end of the run it rests on, and what showed credits left.
    public struct CreditsLeft: Sendable, Equatable {
        public enum Proof: Sendable, Equatable { case monthlyRoom, balance }
        /// Unix seconds.
        public let at: Int
        public let proof: Proof
    }

    public enum Held: Sendable, Equatable {
        /// The four weeks watched, with no run-out or rescue, proven or possible.
        case held
        /// One of the four weeks ran out.
        case alsoRanOutOnce
    }

    public struct Evidence: Sendable, Equatable {
        public let weeks: LimitWeeks
        public let monthly: MonthlyRecord
        /// Unix seconds: the start of the last 30 days.
        public let periodStart: Int
        /// Closings in the period, on the counted plan, not in a disputed hour, oldest first.
        public let closings: [StopReader.Closing]
        /// Stops with a counted closing.
        public let stops: [StopReader.Stop]
        /// Stops that went on by credits throughout and began in the period: a limit reached
        /// without a stop.
        public let onCredits: [StopReader.Stop]
        /// The account weekly limit's run-outs whose own stop went on with credits throughout,
        /// matched against every stop read, in or out of the period: decided once here, so what
        /// is said of a week does not change when its stop leaves the 30 days.
        public let weeklyRunOutsOnCredits: [Int]
        /// Those of them during whose stop credit spending rose (ruling 29 d): only these went on
        /// with credits in words; the rest had credits available.
        public var weeklyRunOutsSpendingCredits: [Int] = []
        /// Every stop of the period as History lists it, so the day count and the list agree.
        public let blocks: [HistoryReport.LimitBlock]
        /// Local days on which the 5-hour limit closed access.
        public let fiveHourDays: Int
        /// Rule 8's weeks.
        public let watchedWeeks: [LimitWeeks.Week]
        public let held: Held?
        /// Rules 4 and 5: at every hit counted, a usable reading below 100 % of every other known
        /// limit, models included. Nil where the conclusion is about neither.
        public let otherLimitsHadRoom: Bool?
        /// Rules 5 and 12: the model's limit, by key, occurrence and width: the one the rule chose,
        /// never another of the same name.
        public let modelLimit: PlanCheckLimit?
        /// Rule 1's proof; nil under any other rule.
        public let creditsLeft: CreditsLeft?
        /// The monthly meter at the account's latest reading, counted on this plan.
        public let monthlyMeter: MonthlyMeter?
    }

    /// The popover line's key: the latest stop, by its first run id.
    public struct LineKey: Sendable, Equatable, Codable, Hashable {
        public let stopRunID: Int64?
    }

    /// One limit's early reset with what the developer said of it. How much came back is the
    /// reset's own (`refillProven`, `afterProven`); the answer only names who acted.
    public struct ResetEvent: Sendable, Equatable {
        public let reset: LimitWeeks.EarlyReset
        public let answer: PlanCheckState.ResetAnswer.Value?
        /// Ask about this limit: the provider did not prove a saved reset and nothing was answered.
        /// `Not sure` closes the question too; the week's details still let the answer change.
        public var asks: Bool { reset.savedReset != .proven && answer == nil }
    }

    public struct TableStamp: Sendable, Equatable {
        public let version: String
        public let checked: String
    }

    public let tool: Tool
    public let account: AccountKey
    public let asOf: Date
    public let plan: PlanOnRecord
    public let payer: Payer
    public let block: CurrentBlock?
    public let conclusion: Conclusion
    public let evidence: Evidence
    public let weeklyHistory: PlanCheckHistory
    /// Every early reset read, one per limit, oldest first, with the developer's answer.
    public let resets: [ResetEvent]
    /// The one thing to do, from one table read from the top.
    public let action: Action
    /// `Never` or `Not now` set the action aside.
    public let hidden: Hidden?
    /// The answer that held when this was worked out.
    public let answer: WorkAnswer?
    /// Under rule 7, what the readings conclude without the answer: an answer never makes the
    /// evidence stronger than it is. Nil under any other rule.
    public let readingsAlone: Conclusion?
    /// What the developer said, with what ended now marked ended. The reader stores it when it
    /// differs from what it read, so an ended part cannot come back.
    public let state: PlanCheckState
    public let lineKey: LineKey
    /// The first of: the block's proof ending, its first and last holding reset, the credit
    /// figure turning 10 minutes old, a change settling, the first own reading + 24 hours, an answer, `Not now` or a closed
    /// line ending, and an hour on.
    public let recheckAt: Date
    public let table: TableStamp?
    /// The older evidence read with the runs, for one week's details; nil when none was read.
    public let older: EarlyLook.Older?
}

/// The plan check's rules (docs/spec/stops-and-plan-check.md, "The conclusion"). Pure: the runs,
/// the plan table and what the developer said in, the result out.
public enum PlanCheck {

    public struct Input: Sendable {
        public let tool: Tool
        public let account: AccountKey
        /// The account's whole runs, in id order, back to the clear run before the period.
        public let runs: [ReadingRun]
        public let table: PlanTable?
        public let asOf: Date
        /// For rule 4's local days.
        public let calendar: Calendar
        /// What the developer said, as stored.
        public let state: PlanCheckState
        /// Unix seconds: the account's first run ever, where `runs` start later. Nil: the first
        /// of `runs`.
        public let firstOwnReading: Int?
        /// The older readings and plan words (docs/spec/plan-check-v2.md, "Older records"): each
        /// claim tested on its own, a counted hit counting in the rules like a new one. Nil where
        /// they were not read.
        public let older: EarlyLook.Older?
        /// Codex: the account's weekly windows as Kvotar's record and OpenAI's saved reports know
        /// them (`SQLiteStore.codexWindowSources`). The runs' and older readings' resets are read
        /// besides.
        public let windows: [LimitWeeks.WindowSource]

        public init(tool: Tool, account: AccountKey, runs: [ReadingRun], table: PlanTable?,
                    asOf: Date, calendar: Calendar = .current, state: PlanCheckState = .init(),
                    firstOwnReading: Int? = nil, older: EarlyLook.Older? = nil,
                    windows: [LimitWeeks.WindowSource] = []) {
            self.older = older
            self.windows = windows
            self.firstOwnReading = firstOwnReading
            self.tool = tool
            self.account = account
            self.runs = runs
            self.table = table
            self.asOf = asOf
            self.calendar = calendar
            self.state = state
        }

        /// The answer that holds, once what ended is marked.
        var answer: WorkAnswer? { state.heldAnswer }
        var payerTold: PlanTable.Payer? { state.payer.map(\.value) }
        var shared: Bool { state.shared?.value ?? false }
    }

    public static func evaluate(_ input: Input) -> PlanCheckResult {
        // The state `prepare` read is the state given: a result always comes out.
        prepare(input).result(state: input.state)!
    }

    /// The record read once: everything the rules work out that no answer, follow-up choice,
    /// payer, price or set-aside changes (ruling 29 a). `result(state:)` then gives the result
    /// for any such state at a fraction of the cost, reading nothing: the window shows an answer
    /// in the frame it was clicked.
    public struct Prepared: Sendable {
        let given: Input
        let runs: [ReadingRun]
        let now: Int
        let record: PlanOnRecord
        let weeks: LimitWeeks
        let facts: Facts
        let history: PlanCheckHistory
        /// What the weeks and the monthly record were read with: a state that differs in these
        /// needs `evaluate`.
        let resetAnswers: [PlanCheckState.ResetAnswer]?
        let shared: Bool
        /// What the next evaluation of the account can take again.
        let memo: PlanCheckMemo
        /// The time and calendar it was read at.
        public var asOf: Date { given.asOf }
        public var calendar: Calendar { given.calendar }

        /// The result for `state`; nil where it differs from the one prepared in what the weeks
        /// or the monthly record were read with (reset answers, sharing).
        public func result(state given: PlanCheckState) -> PlanCheckResult? {
            var state = given.endingAnswer(asOf: now, record: record)
            if input.tool != .codex { state = state.endingResetAnswers(asOf: now) }
            guard state.resetAnswers == resetAnswers, (given.shared?.value ?? false) == shared else { return nil }
            if input.tool == .codex {
                state = state.endingResetAnswers(
                    before: weeks.accountWeeks.last?.start ?? now - PlanCheckRules.lookBackDays * 86_400)
            }
            let held = Input(tool: input.tool, account: input.account, runs: input.runs,
                             table: input.table, asOf: input.asOf, calendar: input.calendar, state: state,
                             firstOwnReading: input.firstOwnReading, older: input.older,
                             windows: input.windows)
            var history = self.history
            history.answer = held.answer
            var facts = self.facts
            facts.input = held
            facts.history = history
            let monthly = facts.monthly
            let conclusion = facts.conclusion()
            var unheard = facts
            unheard.answerHeard = false
            let readingsAlone = conclusion == .tightForYou ? unheard.conclusion() : nil
            let lineKey = PlanCheckResult.LineKey(stopRunID: facts.stops.last?.runIDs.first)
            state = state.endingSetAsides(asOf: now, conclusion: conclusion.key, lineKey: lineKey)
            let payer = PlanCheckResult.Payer(value: held.payerTold ?? record.payer,
                                              told: held.payerTold != nil)
            let evidence = facts.evidence(for: conclusion)
            let entered = state.enteredPrice.flatMap { $0.belongs(to: record, payer: payer.value) ? $0 : nil }
            let actions = ActionFacts(
                conclusion: conclusion, record: record, table: input.table, payer: payer.value,
                answer: held.answer, shared: held.shared, entered: entered, block: facts.block,
                monthly: monthly, otherLimitsHadRoom: evidence.otherLimitsHadRoom, lastRun: runs.last)
            // Questions only inside the weeks shown: an event before the oldest slot is asked nowhere.
            let shownFrom = (history.completed.last ?? history.open)?.period.start ?? Int.max
            return PlanCheckResult(
                tool: input.tool, account: input.account, asOf: input.asOf, plan: record,
                payer: payer, block: facts.block, conclusion: conclusion, evidence: evidence,
                weeklyHistory: history,
                resets: (weeks.earlyResets + history.olderResets).filter { $0.at >= shownFrom }
                    .sorted { ($0.at, $0.limit) < ($1.at, $1.limit) }
                    .map { .init(reset: $0, answer: state.answer(for: $0)) },
                action: actions.action(), hidden: actions.hidden(notNow: state.heldNotNow != nil),
                answer: held.answer, readingsAlone: readingsAlone,
                state: state, lineKey: lineKey,
                recheckAt: facts.recheckAt(state: state),
                table: input.table.map { .init(version: $0.version, checked: $0.checked) },
                older: input.account.isUnidentified ? nil : input.older)
        }

        /// The result after `choices`, made at `at` (Unix seconds) one after another on `state`,
        /// as the store would save them; nil for a choice that needs `evaluate`.
        public func result(after choices: [PlanCheckChoice], on state: PlanCheckState, at: Int) -> PlanCheckResult? {
            self.state(after: choices, on: state, at: at).flatMap { result(state: $0) }
        }

        /// The state the store would hold after `choices`; nil for sharing or a reset's answer.
        public func state(after choices: [PlanCheckChoice], on state: PlanCheckState, at: Int) -> PlanCheckState? {
            var next = state
            for choice in choices {
                switch choice {
                case .shared, .resetAnswer: return nil
                case .answer(let value):
                    // As `PlanCheckReader.saveAnswer` saves it: with the changes already confirmed.
                    next = next.settingAnswer(value, at: at, knownChanges: record.settled.map(\.key))
                default: next = next.applying(choice, at: at)
                }
            }
            return next
        }

        /// What the record was read for.
        public var input: Input { given }
    }

    /// Reads the record once for `input`'s reset answers and sharing (`Prepared`).
    public static func prepare(_ input: Input) -> Prepared { prepare(input, reusing: nil) }

    /// As `prepare(_:)`, taking from `previous` (an earlier evaluation of the same account) what
    /// it worked out from the same older readings and weeks (`PlanCheckMemo`): the same result,
    /// without working it out again.
    static func prepare(_ input: Input, reusing previous: Prepared?) -> Prepared {
        let memo = PlanCheckMemo()
        let previous = previous?.given.account == input.account && previous?.given.tool == input.tool
            ? previous?.memo : nil
        let now = Int(input.asOf.timeIntervalSince1970)
        let runs = input.runs.filter { $0.firstAt <= now }
        let record = PlanOnRecord.read(runs: runs, tool: input.tool, table: input.table,
                                       asOf: input.asOf, firstOwnReading: input.firstOwnReading)
        // The answer ends first: it can give rule 7, and a reset's answer decides a Codex early end.
        // A Codex reset's answer lasts while its window is read (below); any other's, 13 weeks.
        var state = input.state.endingAnswer(asOf: now, record: record)
        if input.tool != .codex { state = state.endingResetAnswers(asOf: now) }
        let resetAnswers = state.resetAnswers
        // Codex's windows: the record's and the reports', and each older weekly reading's reset.
        var windows = input.windows
        if input.tool == .codex, !input.account.isUnidentified {
            // Rows with no account reach here only where this account adopted them.
            for r in input.older?.readings ?? [] where r.limit.isAccount && r.limit.isWeekly {
                guard let reset = r.reset, r.at < reset else { continue }
                windows.append(.init(start: nil, scheduledEnd: reset, end: nil, width: r.limit.seconds))
            }
        }
        // The older readings' times, of every limit: a window that holds one is on record (an
        // older run-out of the 5-hour limit counts in its week), never left out.
        let olderWeekly = input.account.isUnidentified ? []
            : (input.older?.readings ?? []).filter { $0.percent.isFinite }.map(\.at)
        let readings = LimitWeeks.Readings(runs: runs, record: record, tool: input.tool, now: now,
                                          sources: windows, older: input.account.isUnidentified ? nil : input.older)
        PlanCheckHistory.prepareOlder(readings, plan: record, tool: input.tool, now: now,
                                      table: input.table, memo: memo, reusing: previous)
        let (weeks, olderResets) = LimitWeeks.evaluate(
            readings, runs: runs, record: record, table: input.table, tool: input.tool, now: now,
            answers: state.resetAnswers ?? [], olderWeekly: olderWeekly, older: memo.older?.value)
        if input.tool == .codex {
            state = state.endingResetAnswers(
                before: weeks.accountWeeks.last?.start ?? now - PlanCheckRules.lookBackDays * 86_400)
        }
        let monthly = MonthlyRecord.read(runs: runs, record: record, tool: input.tool,
                                         asOf: input.asOf,
                                         shared: input.state.shared?.value ?? false)
        let held = Input(tool: input.tool, account: input.account, runs: input.runs,
                         table: input.table, asOf: input.asOf, calendar: input.calendar, state: state,
                         firstOwnReading: input.firstOwnReading, older: readings.older,
                         windows: input.windows)
        var facts = Facts(input: held, runs: runs, now: now, record: record, weeks: weeks,
                          monthly: monthly, memo: memo, reusing: previous)
        // The record first: its coverage of older weeks counts in rule 8 like a new week's.
        let history = PlanCheckHistory(
            weeks: weeks, runs: runs, tool: input.tool, plan: record,
            asOf: input.asOf, timelines: facts.timelines, table: input.table,
            stops: facts.stops,
            onCredits: facts.weeklyRunOutsOnCredits, spendingCredits: facts.weeklyRunOutsSpendingCredits,
            answer: held.answer, olderResets: olderResets, memo: memo, reusing: previous)
        facts.applicable = history.applicableLimits
        facts.history = history
        facts.olderWatched = history.completed.filter { row in
            row.covered && row.period.isFull && record.firstOwnReading.map { row.period.end <= $0 } == true
        }.map(\.period)
        return Prepared(given: input, runs: runs, now: now, record: record, weeks: weeks, facts: facts,
                        history: history, resetAnswers: resetAnswers,
                        shared: input.state.shared?.value ?? false, memo: memo)
    }

    // MARK: - What the rules read

    struct Facts {
        var input: Input
        let runs: [ReadingRun]
        let now: Int
        let record: PlanOnRecord
        let weeks: LimitWeeks
        let monthly: MonthlyRecord
        let periodStart: Int
        let stops: [StopReader.Stop]
        let countedClosings: [StopReader.Closing]
        let countedStops: [StopReader.Stop]
        let onCredits: [StopReader.Stop]
        let block: PlanCheckResult.CurrentBlock?
        let weekly: LimitWeeks.Limit?
        /// The account weekly limit's run-outs whose own stop went on with credits throughout.
        let weeklyRunOutsOnCredits: [Int]
        /// Of those, the run-outs during whose stop credit spending rose.
        let weeklyRunOutsSpendingCredits: [Int]
        /// The stops as History's blocks in the period, cut once from `stops`.
        let blocks: [HistoryReport.LimitBlock]
        /// The account weekly limit's older and new readings on one timeline.
        let timeline: EarlyLook.Timeline?
        /// Every limit's timeline, new or older, built once: the only source of counted hits,
        /// for the rules and the record alike. A model's reads its own counting points, from its
        /// own start (ruling 5).
        let timelines: [PlanCheckLimit: EarlyLook.Timeline]
        /// Older weeks the record covers, before the first run: watched weeks for rule 8.
        var olderWatched: [LimitWeeks.Week] = []
        /// The account limits the plan now has, read or not (`PlanCheckHistory.applicableLimits`).
        var applicable: Set<PlanCheckLimit> = []
        /// The record: its older covered rows stand for the weeks before the first run in rule 11.
        var history: PlanCheckHistory?
        /// False: rule 7 is passed over, for what the readings alone conclude.
        var answerHeard = true

        init(input: Input, runs: [ReadingRun], now: Int, record: PlanOnRecord, weeks: LimitWeeks,
             monthly: MonthlyRecord, memo: PlanCheckMemo = PlanCheckMemo(), reusing previous: PlanCheckMemo? = nil) {
            self.input = input
            self.runs = runs
            self.now = now
            self.record = record
            self.weeks = weeks
            self.monthly = monthly
            periodStart = now - PlanCheckRules.periodDays * 86_400
            // Stops come first, from the whole ordered runs; closings are then kept by their
            // start: in the period, on the counted plan, not in a disputed hour.
            stops = StopReader.stops(runs: runs, now: input.asOf)
            let inPeriod = { (t: Int) in t >= now - PlanCheckRules.periodDays * 86_400 && t <= now }
            var closings: [StopReader.Closing] = []
            var counted: [StopReader.Stop] = []
            var credits: [StopReader.Stop] = []
            for stop in stops {
                let own = stop.closings.filter { inPeriod($0.startAt) && record.counts($0.startAt) }
                closings += own
                if !own.isEmpty { counted.append(stop) }
                if stop.closings.isEmpty, inPeriod(stop.startAt), record.counts(stop.startAt) {
                    credits.append(stop)
                }
            }
            countedClosings = closings
            countedStops = counted
            onCredits = credits
            block = Self.block(stops: stops, runs: runs, now: now)
            weekly = weeks.limits.first { $0.id.isAccount && $0.id.isWeekly }
            // Credit use of each stop was worked out once, by the reader: reused here.
            let stops = self.stops
            let stopAt = { (at: Int) in stops.first { $0.startAt <= at && at <= $0.lastBlockedAt } }
            let ranOnCredits = weekly?.runOuts.filter { stopAt($0)?.continuedOnCreditsThroughout ?? false } ?? []
            weeklyRunOutsOnCredits = ranOnCredits
            weeklyRunOutsSpendingCredits = ranOnCredits.filter { stopAt($0)?.creditsRose ?? false }
            blocks = HistoryReportReader.recordedBlocks(
                stops: stops, runs: runs, from: Date(timeIntervalSince1970: TimeInterval(periodStart)),
                until: input.asOf)
            let older = input.account.isUnidentified ? nil : input.older
            // Each limit's older readings, grouped once: a timeline reads its own alone. A timeline
            // made from the same is taken from the last evaluation.
            var grouped: [PlanCheckLimit: [EarlyLook.Older.Reading]]?
            func olderBy() -> [PlanCheckLimit: [EarlyLook.Older.Reading]] {
                if let grouped { return grouped }
                let (limits, lists) = EarlyLook.Older.byLimit(older?.readings ?? []) { _ in true }
                let made = Dictionary(uniqueKeysWithValues: zip(limits, lists))
                grouped = made
                return made
            }
            let planNow = EarlyLook.planNow(older, record: record)
            let settledCut = record.settled.map(\.since).max() ?? Int.min
            let make = { (id: PlanCheckLimit, points: [LimitWeeks.Point]) -> EarlyLook.Timeline in
                let key = PlanCheckMemo.TimelineKey(
                    tool: input.tool, points: points, older: older, planNow: planNow,
                    firstRun: record.firstOwnReading ?? Int.min,
                    // A model's own restart cuts off what came before it.
                    cut: max(settledCut, record.modelStarts[id] ?? Int.min),
                    table: input.table, current: record.row?.id,
                    openings: id == .accountWeekly ? memo.older?.key.openings ?? [] : [],
                    provenRefills: weeks.earlyResets.compactMap {
                        $0.limit == id && $0.refillProven ? $0.at : nil
                    })
                if let kept = previous?.timelines[id], kept.key == key {
                    memo.timelines[id] = kept
                    return kept.value
                }
                let made = EarlyLook.Timeline(tool: input.tool, id: id, points: points,
                                              older: .init(readings: olderBy()[id] ?? [], words: older?.words ?? [],
                                                           planNow: older?.planNow),
                                              planNow: planNow, firstRun: key.firstRun, cut: key.cut,
                                              table: input.table, current: key.current,
                                              provenRefills: key.provenRefills, openings: key.openings)
                memo.timelines[id] = (key, made)
                return made
            }
            var all: [PlanCheckLimit: EarlyLook.Timeline] = [:]
            for limit in weeks.limits {
                // A model counts from its own start and before its own open change.
                let points = limit.id.isAccount ? limit.points
                    : weeks.counting.first { $0.id == limit.id }?.points ?? []
                all[limit.id] = make(limit.id, points)
            }
            let olderLimits: [PlanCheckLimit]
            if let kept = previous?.olderLimits, kept.older == older {
                olderLimits = kept.limits
            } else {
                olderLimits = Array(olderBy().keys)
            }
            memo.olderLimits = (older, olderLimits)
            for id in olderLimits where all[id] == nil { all[id] = make(id, []) }
            timelines = all
            timeline = weekly.flatMap { all[$0.id] }
        }

        // MARK: Rule 6's block

        static func block(stops: [StopReader.Stop], runs: [ReadingRun],
                          now: Int) -> PlanCheckResult.CurrentBlock? {
            guard let closing = stops.last?.closings.last, closing.length == .stillClosed,
                  let last = runs.last else { return nil }
            // A limit read after its own reset holds nothing: its 100 % is the old window's, so
            // it is never named as the holder nor its reset given (access stays shown closed).
            let holding = last.spentAccountLimits.filter { limit in
                guard let reset = limit.last.reset else { return true }
                return last.lastAt <= reset && now - reset <= StopReader.tolerance
            }
            let resets = holding.map(\.last.reset)
            let returnsAt = holding.isEmpty || resets.contains(where: { $0 == nil })
                ? nil : resets.compactMap { $0 }.max()
            let returnsWith = returnsAt.flatMap { at in
                holding.filter { $0.last.reset == at }.map(PlanCheckLimit.init).max {
                    ($0.isMonthly ? Int.max : $0.seconds ?? 0) < ($1.isMonthly ? Int.max : $1.seconds ?? 0)
                }
            }
            var meterFull = false
            var cap: PlanCheckResult.Money?
            var seenAt: Int?
            if let used = last.creditsLast.flatMap(decimal), let capValue = last.creditsCap.flatMap(decimal) {
                meterFull = used >= capValue
                if meterFull {
                    cap = .init(amount: capValue, currency: last.creditsCurrency,
                                exponent: last.creditsExponent)
                    // Back through the runs that ended at the same cap: a run that began below
                    // it reached it inside, seen at its last figure.
                    for run in runs.reversed() {
                        guard let u = run.creditsLast.flatMap(decimal), let c = run.creditsCap.flatMap(decimal),
                              c == capValue, u >= c, run.creditsCurrency == last.creditsCurrency else { break }
                        if let f = run.creditsFirst.flatMap(decimal), f >= c, let at = run.creditsFirstAt {
                            seenAt = at
                        } else {
                            seenAt = run.creditsLastAt
                            break
                        }
                    }
                }
            }
            return .init(since: closing.startAt, holding: holding.map(PlanCheckLimit.init).sorted(),
                         returnsAt: returnsAt, returnsWith: returnsWith, changesAt: resets.compactMap { $0 }.min(),
                         creditMeterFull: meterFull,
                         closedProvenUntil: closing.closedProvenUntil, creditCap: cap,
                         creditCapSeenAt: seenAt.map { max($0, closing.startAt) })
        }

        static func decimal(_ text: String) -> Decimal? {
            Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
        }

        // MARK: Weeks

        var weeklyRecent: [LimitWeeks.LimitWeek] { weekly.map { LimitWeeks.recentCompleted($0.weeks) } ?? [] }

        /// The model weekly limits, each with its last four weeks.
        var modelRecent: [(PlanCheckLimit, [LimitWeeks.LimitWeek])] {
            weeks.counting.filter { $0.id.isWeekly }
                .map { ($0.id, LimitWeeks.recentCompleted($0.weeks)) }
        }

        /// A week whose run-out counts in its period, on the one timeline of older and new
        /// readings (ruling 5): one count, so nothing changes when new readings take over and an
        /// event full across the update is counted once, in the week it began.
        func ranOut(_ week: LimitWeeks.LimitWeek) -> Bool {
            guard let weekly else { return week.mark == .ranOut }
            return ranOut(weekly.id, week)
        }

        /// The same for any limit, on its own timeline.
        func ranOut(_ id: PlanCheckLimit, _ week: LimitWeeks.LimitWeek) -> Bool {
            guard let timeline = timelines[id] else { return week.mark == .ranOut }
            return timeline.hit(in: week.week)?.claim.counts == true
        }

        /// A rescue counted in the week, the first mark that fits: a proven one among new
        /// readings, or, in a week with no mark of its own, a Codex window that older readings
        /// show ended early under pressure, as its row has it.
        func rescued(_ week: LimitWeeks.LimitWeek) -> Bool {
            if week.mark == .rescued { return true }
            guard week.mark == nil, !ranOut(week) else { return false }
            return weekly.flatMap { history?.record($0.id) }?.completed
                .first { $0.period == week.week }?.rescued ?? false
        }


        /// Rule 8's weeks: new watched weeks and the older weeks the record covers, newest first.
        var watchedWeeks: [LimitWeeks.Week] {
            let new = weeks.watchedWeeks(record: record, asOf: input.asOf)
            return (new + olderWatched.filter { !new.contains($0) }).sorted { $0.start > $1.start }
        }

        /// The start of the oldest of the last four weeks.
        var recentStart: Int { weeklyRecent.last?.week.start ?? (now - 4 * PlanCheckRules.weekSeconds) }

        /// Possible marks also withhold reassurance while the current week is open.
        var anyPossible: Bool {
            weeks.limits.contains { limit in
                LimitWeeks.recentCompleted(limit.weeks).contains(where: \.isPossible)
                    || limit.weeks.contains { $0.week.isOpen && $0.isPossible }
            } || olderRecent.contains { $0.possiblyTight || $0.possiblyRescued }
        }

        /// The record's rows of the latest four completed weeks that lie wholly before the first
        /// run, every limit: the same record that admits them as watched weeks also gives their
        /// tight weeks and upper bounds.
        var olderRecent: [PlanCheckHistory.Week] {
            guard let first = record.firstOwnReading else { return [] }
            return (history?.limits ?? []).flatMap { record in
                record.completed.prefix(PlanCheckRules.recentWeeks).filter { $0.period.end <= first }
            }
        }

        /// Tight weeks of the account weekly limit among the latest four, new or older.
        var tightWeeks: Int {
            weeklyRecent.filter { $0.mark == .tight }.count
                + olderRecent.filter { $0.limit == weekly?.id && $0.tight && !$0.rescued }.count
        }

        /// Rule 5's model: the model weekly limit that ran out in the most of its own last four
        /// weeks, two or more, the first by key on a tie; with each counted hit of those weeks,
        /// older or new, and the runs read at its time (none for an older reading).
        var modelWinner: (limit: PlanCheckLimit, weeks: Int, hits: [(at: Int, runs: [Int])])? {
            var best: (limit: PlanCheckLimit, weeks: Int, hits: [(at: Int, runs: [Int])])?
            for limit in weeks.counting where limit.id.isWeekly {
                // An older hit counted in its period counts like a new one (ruling 5), on the
                // one timeline only.
                let ran = LimitWeeks.recentCompleted(limit.weeks).filter { ranOut(limit.id, $0) }
                guard ran.count >= PlanCheckRules.recurringWeeks,
                      ran.count > (best?.weeks ?? 0) else { continue }
                let times = ran.map { week in
                    timelines[limit.id]?.hit(in: week.week)?.at
                        ?? limit.runOutPoints.first { week.week.holds($0.at) }?.at ?? week.week.start
                }
                let hits = times.map { at in (at: at, runs: limit.points.filter { $0.at == at }.map(\.run)) }
                best = (limit.id, ran.count, hits)
            }
            return best
        }

        /// Any limit's run-out in the last four weeks: new readings, and every limit's counted
        /// hits on its one timeline, older readings included.
        var anyRunOut: Bool {
            weeks.limits.contains { limit in limit.runOuts.contains { $0 >= recentStart && $0 <= now } }
                || (history?.limits ?? []).contains { record in
                    ([record.open].compactMap { $0 } + record.completed.prefix(PlanCheckRules.recentWeeks))
                        .contains { $0.hit?.claim.counts == true }
                }
        }

        var monthlyReachedRecently: Bool {
            monthly.reached.contains { ($0.reachedAt ?? 0) >= periodStart }
        }

        // MARK: The rules, in order

        func conclusion() -> PlanCheckResult.Conclusion {
            if creditsLeft() != nil { return .stoppedWithCreditsLeft }
            if monthly.inARow != nil, !monthly.onSchedule {
                return .monthlyKeepsRunningOut(shared: input.shared)
            }
            let hitWeeks = weeklyRecent.filter { ranOut($0) || rescued($0) }
            if hitWeeks.count >= PlanCheckRules.recurringWeeks {
                return .weeklyKeepsRunningOut(weeks: hitWeeks.count,
                                              ranOutWeeks: hitWeeks.filter { ranOut($0) }.count)
            }
            if fiveHourDays >= PlanCheckRules.fiveHourDays {
                return .fiveHourKeepsRunningOut(days: fiveHourDays)
            }
            if let winner = modelWinner {
                return .modelKeepsRunningOut(model: winner.limit.model ?? "", weeks: winner.weeks)
            }
            if let block, block.returnsAt.map({ $0 - now > PlanCheckRules.farResetSeconds }) ?? true {
                return .blocking
            }
            if answerHeard, input.answer?.saysTight == true { return .tightForYou }

            // Rules 9 to 16 wait for two watched weeks, older covered weeks included.
            let watched = watchedWeeks
            if watched.count < PlanCheckRules.watchedWeeksNeeded {
                let running = record.firstOwnReading.map { now - $0 >= 2 * PlanCheckRules.weekSeconds }
                return .tooEarly(tooFewReadings: running ?? false)
            }
            if monthly.inARow != nil, monthly.onSchedule { return .monthlyOnSchedule }
            if countedStops.count == 1, let stop = countedStops.first, isFinished(stop) {
                let seconds = closedSeconds(stop)
                if seconds.map({ $0 >= PlanCheckRules.longStopSeconds }) ?? true {
                    return .oneLongInterruption(seconds: seconds)
                }
            }
            // The plan, its limits or a model's limit changing: no claim that the plan fits until
            // the change settles.
            let settledLimits = record.modelPending.isEmpty && record.pending == nil
                && record.contested == nil
            if weeks.limits.contains(where: { $0.weeks.first?.week.isOpen == true && $0.weeks.first?.mark != nil }) {
                return .noPattern(seen: seen())
            }
            if settledLimits, let room = roomToSpare() { return .roomToSpare(room) }

            let quiet = countedStops.isEmpty && block == nil
            // A counted older run-out is a hit too, on the one timeline.
            let weeklyHit = weeklyRecent.contains { $0.mark == .ranOut || rescued($0) || ranOut($0) }
            // One model, in one week: with two models out, neither is named alone.
            let modelsOut = modelRecent.filter { id, recent in recent.contains { ranOut(id, $0) } }
            if quiet, !weeklyHit, modelsOut.count == 1, let (model, recent) = modelsOut.first {
                let ran = recent.filter { ranOut(model, $0) }
                if ran.count == 1 {
                    return .modelReachedOnce(model: model.model ?? "", times: max(1, ran[0].runOuts))
                }
            }

            let tight = tightWeeks
            if quiet, settledLimits, tight > 0, !weeklyHit, !anyRunOut, !anyPossible,
               onCredits.isEmpty, !monthlyReachedRecently {
                if tight < PlanCheckRules.oftenTightWeeks { return .fitsButTight(weeks: tight) }
                return .oftenTight(weeks: tight)
            }

            let hits = weeklyRecent.filter { $0.hits > 0 }
            if quiet, hits.count == 1, let week = hits.first, week.hits == 1 {
                if week.mark == .ranOut {
                    // A run-out is work on credits only where its own stop never closed access.
                    let own = weekly?.runOuts.filter(week.week.holds) ?? []
                    if !own.isEmpty, own.allSatisfy(wentOnCredits) { return .weeklyOnce(.ranOut) }
                } else {
                    let usedAt = week.rescueUsedAt ?? 0
                    // A Codex window cut short on the developer's Yes alone proves no use past one
                    // allowance.
                    let windowEnd = weeks.earlyResets.contains {
                        $0.windowEnd != nil && $0.rescue == .proven && week.week.holds($0.markAt)
                    }
                    return .weeklyOnce(usedAt >= PlanCheckRules.tightPercent ? .nearlyRanOut
                                       : windowEnd ? .savedResetUsed : .savedResetExtraRoom)
                }
            }
            if settledLimits, rule15() { return .fits }
            return .noPattern(seen: seen())
        }

        /// 1. The provider or Spend control said blocked, every account limit on record was read,
        /// usable and not full, and the monthly limit had room or a balance was above zero: all at
        /// the same end of one run, an end within 7 days that counts on this plan. An expired
        /// monthly figure is no room; no limit on record proves nothing. The latest such end.
        func creditsLeft() -> PlanCheckResult.CreditsLeft? {
            let known = record.accountLimits
            guard !known.isEmpty else { return nil }
            for run in runs.reversed() where run.lastAt >= now - PlanCheckRules.recentBlockSeconds {
                guard run.blocked,
                      run.signals.contains(.provider) || run.signals.contains(.spendControl)
                else { continue }
                let account = run.limits.filter { !$0.isModel }
                guard known.isSubset(of: Set(account.map(PlanCheckLimit.init))) else { continue }
                for first in [false, true] {
                    let at = first ? run.firstAt : run.lastAt
                    guard at >= now - PlanCheckRules.recentBlockSeconds, at <= now,
                          record.counts(at) else { continue }
                    let usable = account.allSatisfy { limit in
                        let point = first ? limit.first : limit.last
                        guard point.percent != nil, !limit.spent else { return false }
                        return point.reset.map { at <= $0 } ?? true
                    }
                    guard usable else { continue }
                    let monthlyRoom = account.contains { limit in
                        let point = first ? limit.first : limit.last
                        guard limit.slot == "monthly", let percent = point.percent,
                              let reset = point.reset else { return false }
                        return percent < PlanCheckRules.fullPercent && reset > at
                    }
                    if monthlyRoom { return .init(at: at, proof: .monthlyRoom) }
                    if (first ? run.balanceFirst : run.balanceLast).map({ $0 > 0 }) ?? false {
                        return .init(at: at, proof: .balance)
                    }
                }
            }
            return nil
        }

        /// 4. Distinct local days of counted closings with the 5-hour limit in their cause.
        var fiveHourDays: Int {
            let days = countedClosings.filter(\.isFiveHourClosing).map { closing in
                input.calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(closing.startAt)))
            }
            return Set(days).count
        }

        /// The stop a reading at `at` lies in, from every stop read: matched before any filter by
        /// period, plan or hour, so a closing that is not counted is still that hit's closing.
        func stop(containing at: Int) -> StopReader.Stop? {
            stops.first { $0.startAt <= at && at <= $0.lastBlockedAt }
        }

        /// Work went on with credits at `at`: its stop never closed access, which takes a reading
        /// that showed credits paying. A reading in no stop shows nothing of the kind.
        func wentOnCredits(_ at: Int) -> Bool {
            stop(containing: at)?.continuedOnCreditsThroughout ?? false
        }

        /// Finished by a clear reading, or by a proven reopening.
        func isFinished(_ stop: StopReader.Stop) -> Bool {
            stop.endedAt != nil || stop.endedByReopening
        }

        /// The sum of a stop's counted closings; nil when one has no known length, or the stop
        /// ended by a reopening nobody read.
        func closedSeconds(_ stop: StopReader.Stop) -> Int? {
            guard !stop.endedByReopening else { return nil }
            var total = 0
            for closing in stop.closings where countedClosings.contains(closing) {
                guard case .known(let seconds) = closing.length else { return nil }
                total += seconds
            }
            return total
        }

        /// 11. Eight complete weeks in a row on the counted plan, each watched for every limit seen
        /// in any of them, with the high peak and the high weekly sum under 25 %; an open Claude
        /// week low too. No stop, run-out, rescue, tight week, possible mark or credits spent. A
        /// week before the first run qualifies by the record's row: covered by older readings of
        /// the plan now (ruling 13's assumed plan included), with no hit or rescue and its upper
        /// bounds low. Only weeks that ran their full length count: a Codex window cut short is
        /// neither room nor its absence.
        func roomToSpare() -> PlanCheckResult.Room? {
            let complete = weeks.accountWeeks.filter { !$0.isOpen && $0.isFull }
            guard complete.count >= PlanCheckRules.roomWeeks else { return nil }
            let eight = Array(complete.prefix(PlanCheckRules.roomWeeks))
            let counted = Set(weeks.countedWeeks(record: record, asOf: input.asOf))
            let older = { (week: LimitWeeks.Week) in
                !counted.contains(week) && record.firstOwnReading.map { week.end <= $0 } == true
            }
            guard eight.allSatisfy({ counted.contains($0) || older($0) }) else { return nil }
            let start = eight.last!.start
            let seen = weeks.limits.filter { limit in
                limit.points.contains { $0.at >= start && $0.at <= now }
            }
            // A limit the plan has but nobody read is missing, never low.
            let ids = Set(seen.map(\.id)).union(record.accountLimits).union(applicable)
            guard !ids.isEmpty else { return nil }
            let low = PlanCheckRules.roomPercent
            for id in ids {
                guard let limit = weeks.limit(id) else { return nil }
                for week in eight where older(week) {
                    guard let row = history?.record(id)?.completed.first(where: { $0.period == week }),
                          row.covered, row.hit == nil, row.datedHits.isEmpty, !row.rescued,
                          !row.possiblyRescued, (row.highPeak ?? 100) < low,
                          !id.isWeekly || (row.atMost ?? 100) < low else { return nil }
                }
                for week in eight where !older(week) {
                    guard let w = limit.onAccountWeeks.first(where: { $0.week == week }),
                          w.isWatched, w.mark == nil, !w.isPossible, w.hits == 0,
                          (w.highPeak ?? 0) < low,
                          !id.isWeekly || w.highSum < low else { return nil }
                }
                if let open = limit.weeks.first(where: { $0.week.isOpen }) {
                    guard (open.highPeak ?? 0) < low, !id.isWeekly || open.highSum < low,
                          open.mark == nil, !open.isPossible else { return nil }
                }
                guard !limit.runOuts.contains(where: { $0 >= start }) else { return nil }
            }
            guard !stops.contains(where: { $0.lastBlockedAt >= start }) else { return nil }
            guard !weeks.earlyResets.contains(where: { $0.at >= start && $0.rescue != nil }) else {
                return nil
            }
            let spent = runs.contains { $0.lastAt >= start && $0.creditsPaying == true }
                || monthly.creditRises.contains { $0 >= start }
            guard !spent else { return nil }

            let payer = input.payerTold ?? record.payer
            if payer == .company { return .companySeat }
            if payer == .developer, input.answer == .once { return .hadRoomButOnce }
            if !record.rows.isEmpty, record.rows.allSatisfy({ $0.smaller == .none }) { return .fits }
            return .toSpare
        }

        /// 15. At most one stop, finished and shorter than an hour; no block now; no limit of any
        /// kind reached without a stop, no monthly reach, no rescue and no tight week, proven or
        /// possible.
        func rule15() -> Bool {
            guard countedStops.count <= 1, block == nil, onCredits.isEmpty,
                  !monthlyReachedRecently, !anyPossible else { return false }
            if let stop = countedStops.first {
                guard isFinished(stop), let seconds = closedSeconds(stop),
                      seconds < PlanCheckRules.longStopSeconds else { return false }
            }
            guard !weeks.limits.contains(where: { limit in
                LimitWeeks.recentCompleted(limit.weeks).contains { $0.mark == .rescued || $0.mark == .tight }
            }), !olderRecent.contains(where: { $0.tight || $0.rescued }) else { return false }
            guard !weeks.earlyResets.contains(where: { $0.at >= recentStart && $0.rescue != nil })
            else { return false }
            // A run-out counted on older readings alone is a run-out too.
            guard !timelines.values.contains(where: { timeline in
                timeline.events.contains { $0.claim.counts && !$0.newReading && $0.at >= recentStart }
            }) else { return false }
            // A run-out counts only inside the stop it closed, and a weekly one that closed
            // access is named by rule 10 or 16: over the last four weeks, also where its stop
            // began before the 30 days.
            for limit in weeks.limits {
                let from = limit.id.isWeekly ? min(periodStart, recentStart) : periodStart
                for event in limit.runOuts where event >= from {
                    guard limit.id.isAccount, !limit.id.isWeekly, countedStops.contains(where: {
                        event >= $0.startAt && event <= $0.lastBlockedAt
                    }) else { return false }
                }
            }
            return true
        }

        func seen() -> [PlanCheckResult.Seen] {
            var out: [PlanCheckResult.Seen] = []
            if !countedStops.isEmpty { out.append(.stops(countedStops.count)) }
            if fiveHourDays > 0 { out.append(.fiveHourDays(fiveHourDays)) }
            let ran = weeklyRecent.filter { $0.mark == .ranOut }.count
            if ran > 0 { out.append(.weeklyRunOutWeeks(ran)) }
            let kept = weeklyRecent.filter(rescued).count
            if kept > 0 { out.append(.weeklyRescuedWeeks(kept)) }
            if tightWeeks > 0 { out.append(.tightWeeks(tightWeeks)) }
            if anyPossible { out.append(.possibleMarks) }
            for (model, recent) in modelRecent {
                let count = recent.filter { ranOut(model, $0) }.count
                if count > 0 { out.append(.modelRunOuts(model: model.model ?? "", weeks: count)) }
            }
            if monthlyReachedRecently { out.append(.monthlyReached) }
            if !onCredits.isEmpty { out.append(.reachedOnCredits(onCredits.count)) }
            return out
        }

        // MARK: Evidence

        func evidence(for conclusion: PlanCheckResult.Conclusion) -> PlanCheckResult.Evidence {
            var hadRoom: Bool?
            var modelLimit: PlanCheckLimit?
            switch conclusion {
            case .fiveHourKeepsRunningOut:
                let five = weeks.limits.first { $0.id.isFiveHour }
                // Each closing at its first reading: the 5-hour limit's points then name the run.
                let hits = countedClosings.filter(\.isFiveHourClosing).map { closing in
                    let points = five?.points.filter { $0.at == closing.startAt } ?? []
                    return (closing.startAt, points.map(\.run))
                }
                hadRoom = otherLimitsHadRoom(at: hits, besides: five?.id)
            case .modelKeepsRunningOut:
                if let winner = modelWinner {
                    modelLimit = winner.limit
                    hadRoom = otherLimitsHadRoom(at: winner.hits, besides: winner.limit)
                }
            case .modelReachedOnce:
                modelLimit = modelRecent.first { id, recent in recent.contains { ranOut(id, $0) } }?.0
                hadRoom = nil
            default:
                hadRoom = nil
            }
            var evidence = PlanCheckResult.Evidence(
                weeks: weeks, monthly: monthly, periodStart: periodStart,
                closings: countedClosings, stops: countedStops, onCredits: onCredits,
                weeklyRunOutsOnCredits: weeklyRunOutsOnCredits,
                blocks: blocks,
                fiveHourDays: fiveHourDays,
                watchedWeeks: watchedWeeks,
                held: held(), otherLimitsHadRoom: hadRoom, modelLimit: modelLimit,
                creditsLeft: { if case .stoppedWithCreditsLeft = conclusion { return creditsLeft() }; return nil }(),
                monthlyMeter: monthlyMeter)
            evidence.weeklyRunOutsSpendingCredits = weeklyRunOutsSpendingCredits
            return evidence
        }

        /// The latest run's monthly meter, where that run counts on this plan. Money only in the
        /// currency and exponent the reply sent: an adapter's default is no unit to show.
        var monthlyMeter: PlanCheckResult.MonthlyMeter? {
            guard let last = runs.last, record.counts(last.firstAt),
                  let used = last.monthlyUsedLast, let cap = last.monthlyCap else { return nil }
            if last.monthlyCurrency != nil {
                guard let sent = last.monthlyUnitsLast, sent.currency == last.monthlyCurrency,
                      sent.exponent == last.monthlyExponent else { return nil }
            }
            return .init(at: last.lastAt, used: used, cap: cap, currency: last.monthlyCurrency,
                         exponent: last.monthlyExponent)
        }

        /// The weekly limit's four weeks, chosen as the conclusion chooses them: each counted (seven
        /// full days on the counted plan) and watched, with no hit and no rescue, proven or
        /// possible; or one of them ran out, the rest so. A possible mark in the week still open
        /// withholds both.
        func held() -> PlanCheckResult.Held? {
            guard let weekly else { return nil }
            let four = LimitWeeks.recentCompleted(weekly.weeks)
            guard four.count == PlanCheckRules.recentWeeks,
                  !weekly.weeks.contains(where: { $0.week.isOpen && $0.isPossible }) else { return nil }
            let counted = Set(weeks.countedWeeks(record: record, asOf: input.asOf))
            let sound = { (w: LimitWeeks.LimitWeek) in
                counted.contains(w.week) && w.isWatched && w.hits == 0 && w.mark != .rescued
                    && !w.isPossible
            }
            if let current = weekly.weeks.first, current.week.isOpen, current.mark != nil {
                return current.mark == .ranOut && current.hits == 1 && four.allSatisfy(sound)
                    ? .alsoRanOutOnce : nil
            }
            if four.allSatisfy(sound) { return .held }
            let ran = four.filter { $0.mark == .ranOut }
            if ran.count == 1, ran[0].hits == 1, four.filter({ $0 != ran[0] }).allSatisfy(sound) {
                return .alsoRanOutOnce
            }
            return nil
        }

        /// A usable reading below 100 % of every other limit seen in the period or since the first
        /// hit, models included,
        /// at each hit: at its time, in the runs it lies in (all of them, where the hit names
        /// none). A missing reading is not room; nor is a second full model.
        func otherLimitsHadRoom(at hits: [(at: Int, runs: [Int])],
                                besides limit: PlanCheckLimit?) -> Bool {
            guard !hits.isEmpty else { return false }
            // Seen back to the first hit counted, where that is older than the period.
            let from = min(periodStart, hits.map(\.at).min() ?? periodStart)
            let others = weeks.limits.filter { other in
                other.id != limit && other.points.contains { $0.at >= from && $0.at <= now }
            }
            for hit in hits {
                for other in others {
                    let points = other.points.filter {
                        $0.at == hit.at && (hit.runs.isEmpty || hit.runs.contains($0.run))
                    }
                    guard !points.isEmpty, points.allSatisfy({ point in
                        point.isUsable && (point.percent ?? 100) < PlanCheckRules.fullPercent
                    }) else { return false }
                }
            }
            return true
        }

        // MARK: When to look again

        func recheckAt(state: PlanCheckState) -> Date {
            var times: [Int] = [now + 3_600]
            if let ending = state.nextEnding() { times.append(ending) }
            // Each of these holds through its last second: look again one second after.
            if let until = block?.closedProvenUntil { times.append(until + 1) }
            for reset in [block?.changesAt, block?.returnsAt].compactMap({ $0 }) {
                times.append(reset + StopReader.tolerance + 1)
            }
            if let figure = monthly.creditsThisMonth {
                times.append(figure.at + PlanCheckRules.liveCreditSeconds + 1)
            }
            // The monthly meter's balance is shown while it is live, with or without a spend
            // suggestion: look again when it stops being live.
            if let meter = monthlyMeter { times.append(meter.at + PlanCheckRules.liveCreditSeconds + 1) }
            if let pending = record.pending { times.append(pending.since + PlanCheckRules.settleSeconds) }
            if let first = record.firstOwnReading { times.append(first + PlanCheckRules.settleSeconds) }
            let next = times.filter { $0 > now }.min() ?? now + 3_600
            return Date(timeIntervalSince1970: TimeInterval(next))
        }
    }
}
