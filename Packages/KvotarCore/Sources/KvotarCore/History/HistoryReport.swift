import Foundation

/// The History window's whole payload (STEP_109) — raw, formatting-free values, exactly as
/// `LocalAttribution` is for the popover. No view logic here; the UI package turns these into rows.
///
/// **Calendar time, never plan windows.** Reset anchors live only in poll data (`poll_snapshots`,
/// `quota_series`) and cannot be reconstructed for the past, so a window-aligned report could show
/// nothing from before the day the app was installed — which is the whole point of reading the
/// backfilled corpus. Wall-clock timestamps are the only time structure the local corpus has.
public struct HistoryReport: Sendable, Equatable {

    /// One 7-day bucket, `[start, end)`. The oldest bucket in a 30-day period is clipped (30 is not
    /// a multiple of 7) and says so, rather than pretending to a full week it does not cover.
    public struct Week: Sendable, Equatable {
        public let start: Date
        public let end: Date
        public let isPartial: Bool
        public let tokens: Int
        public let value: Double

        public init(start: Date, end: Date, isPartial: Bool, tokens: Int, value: Double) {
            self.start = start
            self.end = end
            self.isPartial = isPartial
            self.tokens = tokens
            self.value = value
        }
    }

    /// One **local calendar day** of the period (STEP_116 — the day strip). Days with nothing are
    /// present with zeros: the strip's axis is the calendar, not the data. The oldest day is
    /// clipped at `periodStart` and flagged, exactly as the oldest `Week` is — the period is 30×24
    /// hours from an arbitrary time of day, so it touches 31 local days and the first is a sliver.
    public struct Day: Sendable, Equatable {
        /// Local midnight — except the clipped oldest day, whose slot begins at `periodStart`.
        public let start: Date
        public let isPartial: Bool
        /// Displayed tokens under this tool's own rule (`DisplayedTokens`). Never a cross-tool sum.
        public let tokens: Int
        /// Distinct sessions active that day. A session spanning midnight counts in both days —
        /// the same "active in the period" semantics `sessionCount` has.
        public let sessions: Int
        /// Access closed this day: a closing of the stop record started in it, or an old
        /// `over_quota` notification row was recorded in it. A stop that continued on usage
        /// credits marks no day.
        public let hitLimit: Bool
        /// Per-event-model token totals for exactly this local-day bucket (STEP_158 — REV-84
        /// §5.1), grouped from the same hourly read the strip's `tokens` are folded from — so
        /// `tokens == DisplayedTokens.total(modelTotals, tool:)` by construction, and the day
        /// rows sum to `ToolReport.totalTokens`. An unknown model stays an honest nil-model
        /// row, never dropped. Largest displayed count first.
        public let modelTotals: [SQLiteStore.ModelTokenTotals]
        /// Per-model Est. token value, index-aligned with `modelTotals` (STEP_159 — REV-84
        /// §5.1: the selected-day model rows carry a value). Priced per row through the same
        /// engine, so the list sums to `value` in the same addition order — exactly.
        public let modelValues: [ModelValue]
        /// Est. token value for the day: `modelTotals` priced through the one
        /// `EstimatedValueEngine` — never a second pricing path. Day values sum to
        /// `ToolReport.value` within floating-point tolerance.
        public let value: Double
        /// The day's work grouped by project (STEP_178 — REV-92 §2 decision 6): what the
        /// popover's `N more projects ›` sends the reader here to read. Grouped with
        /// `ProjectGrouping.canonical` over the **provider-wide** stored path set — the same
        /// basis the popover's daily report uses — so the two lists agree row for row and the
        /// popover's overflow count matches what is drawn here. Largest displayed count first;
        /// `(no project)` is a row like any other. Sums to `tokens` by construction.
        public let projects: [DayProject]

        public init(start: Date, isPartial: Bool, tokens: Int, sessions: Int, hitLimit: Bool,
                    modelTotals: [SQLiteStore.ModelTokenTotals] = [], value: Double = 0,
                    modelValues: [ModelValue] = [], projects: [DayProject] = []) {
            self.start = start
            self.isPartial = isPartial
            self.tokens = tokens
            self.sessions = sessions
            self.hitLimit = hitLimit
            self.modelTotals = modelTotals
            self.modelValues = modelValues
            self.value = value
            self.projects = projects
        }
    }

    /// One project's share of one local day (STEP_178). The canonical stored path (`nil` for the
    /// no-project group) and its displayed tokens — no session count, because the hourly read
    /// this is folded from cannot distinguish a session that spans two hours from two sessions.
    public struct DayProject: Sendable, Equatable {
        public let project: String?
        public let tokens: Int

        public init(project: String?, tokens: Int) {
            self.project = project
            self.tokens = tokens
        }
    }

    /// Est. token value for one model row (STEP_159 amendment to the STEP_158 contract): the
    /// matching `modelTotals` entry priced through the one `EstimatedValueEngine`. A parallel,
    /// index-aligned list rather than a widened totals type, so the token contract STEP_158
    /// shipped is untouched and a display layer zips the two without a lookup.
    public struct ModelValue: Sendable, Equatable {
        public let model: String?
        public let value: Double
        /// Priced at the provider fallback because today's table has no row for the model — the
        /// recap's `≈` (REV-104 §2.3, STEP_228). Today's table, because the report reprices on
        /// every open; `unpriced_models` records when pricing ran, not when the tokens were used.
        public let pricedAtFallback: Bool

        public init(model: String?, value: Double, pricedAtFallback: Bool = false) {
            self.model = model
            self.value = value
            self.pricedAtFallback = pricedAtFallback
        }
    }

    public struct Project: Sendable, Equatable {
        public let name: String?          // nil when the corpus never recorded one
        public let sessions: Int
        public let tokens: Int

        public init(name: String?, sessions: Int, tokens: Int) {
            self.name = name
            self.sessions = sessions
            self.tokens = tokens
        }
    }

    public struct Session: Sendable, Equatable {
        public let sessionId: String
        public let project: String?
        public let model: String?
        public let lastSeenAt: Date
        public let tokens: Int
        public let value: Double

        public init(sessionId: String, project: String?, model: String?,
                    lastSeenAt: Date, tokens: Int, value: Double) {
            self.sessionId = sessionId
            self.project = project
            self.model = model
            self.lastSeenAt = lastSeenAt
            self.tokens = tokens
            self.value = value
        }
    }

    /// One recorded quota block (REV-73 / D-80 — STEP_120): the instant it fired, the window that
    /// blocked, and when that window reset. A block is **not one kind of event** — on the dogfood
    /// corpus two Claude blocks fired six and seven minutes before their window reset while two
    /// cost three and a half and nearly three hours — so the row prints the clock and the cost
    /// rather than one identical tick each.
    ///
    /// `resetAt` and `windowSeconds` are derived together and are **both nil or both set**: the
    /// width is what sanity-checks the reset (`lockout ≤ width`), so without one we do not trust
    /// the other. A block whose reset cannot be recovered keeps its row and loses its duration —
    /// never a guessed one (REV-73 §4.3).
    ///
    /// **Two sources** (docs/spec/stops-and-plan-check.md, "What changes in History"). A block is
    /// either one stop of the stop record, worked out by `StopReader` from the account's runs, with
    /// its closings inside the slice it was cut to; or an old `over_quota` notification row, one
    /// written before the record began or by an older build, with the reset recovered as before.
    /// The two kinds of time are never added: a recorded stop has closings and lengths, an old row
    /// has a reset and a lockout.
    public struct LimitBlock: Sendable, Equatable {

        /// One stretch of closed access inside a recorded stop.
        public struct Closing: Sendable, Equatable {
            /// The first reading of closed access.
            public let startAt: Date
            /// No reading showed access open in the 10 minutes before it.
            public let alreadyUnderWay: Bool
            /// The limit the row names (`StopReader.Closing.named`); nil when the reading held none.
            public let limit: StopReader.Limit?
            /// No limit was at 100 %: the closing is known only from a flag or a goal, and
            /// `limit` is the reader's fallback name (`StopReader.Closing.namedFromSignal`).
            public let namedFromSignal: Bool
            public let length: StopReader.Length

            public init(startAt: Date, alreadyUnderWay: Bool, limit: StopReader.Limit?,
                        namedFromSignal: Bool = false, length: StopReader.Length) {
                self.startAt = startAt
                self.alreadyUnderWay = alreadyUnderWay
                self.limit = limit
                self.namedFromSignal = namedFromSignal
                self.length = length
            }
        }

        /// The row's instant. An old row: when it was recorded (`notification_events.fired_at`).
        /// A recorded stop: its first closing in the slice, or, when access never closed, the
        /// stop's first blocked reading.
        public let firedAt: Date
        /// An old row's window reset, from the hourly rollups. `nil` when the rollup hour is
        /// missing, or when the window reset inside the fired hour and the rollup's `_last` column
        /// had already advanced to the *next* window's reset (the rollover guard). Always nil on a
        /// recorded stop: its length is read, never the reset.
        public let resetAt: Date?
        /// The width of the window the row names. An old row: `resetAt − window_start`, nil when
        /// that key is unusable — one corpus row claims a window starting Aug 30 for a block on
        /// Aug 1. A recorded stop: the named limit's width (a secondary with none is seven days),
        /// nil for the monthly limit and for a primary that came with none.
        public let windowSeconds: Int?
        /// The stop record's: true; an old notification row: false.
        public let isRecorded: Bool
        /// A recorded stop's closings inside the slice, oldest first. Empty when access never
        /// closed there.
        public let closings: [Closing]
        /// A recorded stop's first blocked reading; an old row's `firedAt`.
        public let stopStartedAt: Date
        /// The limit a recorded stop names: its first closing's here, or, where access never
        /// closed, the limit spent in its first reading.
        public let limit: StopReader.Limit?
        /// A recorded stop known only from a flag or a goal: no limit was at 100 % in any of its
        /// closings here (or, where access never closed, in its first reading). Its `limit` is
        /// only a name for the row; nothing says that limit was reached.
        public let limitFromSignal: Bool

        /// An old notification row.
        public init(firedAt: Date, resetAt: Date?, windowSeconds: Int?) {
            self.firedAt = firedAt
            self.resetAt = resetAt
            self.windowSeconds = windowSeconds
            self.isRecorded = false
            self.closings = []
            self.stopStartedAt = firedAt
            self.limit = nil
            self.limitFromSignal = false
        }

        /// One stop of the stop record, cut to a slice: `closings` are those that start inside it.
        /// `limitWhenOpen` is the limit spent in the stop's first reading, named only when no
        /// closing is in the slice; `openFromSignal` says it is only a fallback name.
        public init(stopStartedAt: Date, closings: [Closing], limitWhenOpen: StopReader.Limit?,
                    openFromSignal: Bool = false, creditsRose: Bool = false) {
            self.isRecorded = true
            self.creditsRose = creditsRose
            self.closings = closings
            self.stopStartedAt = stopStartedAt
            self.firedAt = closings.first?.startAt ?? stopStartedAt
            self.limit = closings.isEmpty ? limitWhenOpen : closings[0].limit
            self.resetAt = nil
            self.windowSeconds = limit?.effectiveSeconds
            self.limitFromSignal = closings.isEmpty
                ? openFromSignal : closings.allSatisfy(\.namedFromSignal)
        }

        /// An old row's lockout, `resetAt − firedAt`. `nil` whenever the reset is unknown, and
        /// always on a recorded stop.
        public var lockoutSeconds: Int? {
            resetAt.map { Int($0.timeIntervalSince(firedAt)) }
        }

        /// A recorded stop whose access never closed in the slice: the limit was spent and work
        /// went on, paid for by usage credits. It is listed, and counted nowhere.
        public var continuedOnCredits: Bool { isRecorded && closings.isEmpty }
        /// Credit spending rose while it held (ruling 29 d): only then is work said to have gone
        /// on with credits; otherwise credits were only available.
        public private(set) var creditsRose = false

        /// Counted as a block: an old row, or a recorded stop with a closing in the slice.
        public var isCounted: Bool { !continuedOnCredits }

        /// The row names the monthly limit (also as a fallback name: see `limitReached`).
        public var isMonthly: Bool { limit?.slot == "monthly" }

        /// A limit was seen at 100 %: always for an old row (an Over quota notification), and for
        /// a recorded stop unless it is known only from a flag or a goal.
        public var limitReached: Bool { !limitFromSignal }

        /// The row's closing began before Kvotar saw access open.
        public var alreadyUnderWay: Bool { closings.first?.alreadyUnderWay ?? false }

        /// The time access was closed in the slice, when every closing there has a known length.
        /// Nil on an old row, on a stop with no closing, and wherever one length is not known.
        public var closedSeconds: Int? {
            guard isRecorded, !closings.isEmpty else { return nil }
            var total = 0
            for closing in closings {
                guard case .known(let seconds) = closing.length else { return nil }
                total += seconds
            }
            return total
        }

        /// Access is still closed: the slice's last closing is the stop's and has not ended.
        public var isStillClosed: Bool { closings.last?.length == .stillClosed }

        /// The latest instant the row stands for: its last closing in the slice, else `firedAt`.
        public var lastAt: Date { closings.last?.startAt ?? firedAt }

        /// The days and weeks a block marks: each closing's start, or an old row's instant. A stop
        /// that continued on credits marks none.
        public var markedInstants: [Date] {
            isRecorded ? closings.map(\.startAt) : [firedAt]
        }

        /// The block cut to `[start, end)`: a recorded stop keeps only the closings that start
        /// there, and a stop with none in the slice is left out unless it had none at all and
        /// began there. An old row is kept when its instant is inside. Nil when nothing is left.
        public func sliced(from start: Date, until end: Date) -> LimitBlock? {
            let inside = { (date: Date) in date >= start && date < end }
            guard isRecorded else { return inside(firedAt) ? self : nil }
            if closings.isEmpty { return inside(stopStartedAt) ? self : nil }
            let kept = closings.filter { inside($0.startAt) }
            guard !kept.isEmpty else { return nil }
            return LimitBlock(stopStartedAt: stopStartedAt, closings: kept, limitWhenOpen: nil)
        }
    }

    /// One recorded change to the account or to its windows (REV-73 §4.2 / D-81 — STEP_121): a
    /// plan change, or one of the four observable window facts. **One list, not two**, because the
    /// *What changed* rows interleave them by date and the day strip marks a day on either.
    ///
    /// Values are raw as stored (`go` → `plus`; widths in seconds) — this is a `discontinuity_events`
    /// row, typed at read by its owning component, and every word the reader sees is the display
    /// package's. Plan rows arrive already collapsed by `PlanChangeStability.settled`.
    public struct AccountChange: Sendable, Equatable {
        public enum Kind: String, Sendable, CaseIterable {
            case planChanged = "plan_changed"
            case accountRebound = "account_rebound"
            /// The tool is signed in to another account (decision record 0006). `oldValue` and
            /// `newValue` are account keys, never shown; `email` and `planType` name the account
            /// arrived at.
            case accountSwitched = "account_switched"
            case windowAdded = "window_added"
            case windowRemoved = "window_removed"
            case windowWidthChanged = "window_width_changed"
            case earlyReset = "early_reset"
        }

        public let at: Date
        public let kind: Kind
        /// `"five_hour"` / `"weekly"` / … as stored; nil on the account-scoped kinds and wherever
        /// the detector could not name a width (D-58's load-bearing "say nothing").
        public let windowType: String?
        public let oldValue: String?
        public let newValue: String?
        /// On `accountSwitched` only: the email and the raw plan of the account arrived at, each
        /// nil when it is not known. Always the new account's own, never the previous one's.
        public let email: String?
        public let planType: String?

        public init(at: Date, kind: Kind, windowType: String? = nil,
                    oldValue: String? = nil, newValue: String? = nil,
                    email: String? = nil, planType: String? = nil) {
            self.at = at
            self.kind = kind
            self.windowType = windowType
            self.oldValue = oldValue
            self.newValue = newValue
            self.email = email
            self.planType = planType
        }
    }

    /// One recorded entry into a critical state (STEP_158 — REV-84 §3.2/§5.1): the instant
    /// `StateEngine` observed the account cross into At risk, Bad timing, Over quota, or Spend
    /// control, read back from the `state_transitions` log.
    ///
    /// **An instant, never an interval.** A row proves Kvotar recorded entry into the state at
    /// that moment; it says nothing about what happened between polls, and the absence of a row
    /// is absence of retained evidence — never proof the account had headroom. `state_transitions`
    /// retains 90 days and exists only from the day the app was watching, unlike the token
    /// corpus, which is permanent and backfilled 90 days behind — the report's 30-day period sits
    /// inside both horizons, but they are different facts and the copy must not equate them.
    /// `triggered_by` deliberately does not cross this boundary (§9.1/§10 internals ban), and no
    /// duration is inferred.
    public struct CriticalObservation: Sendable, Equatable {
        /// The four §13 destinations the History window reports. Raw values match the stored
        /// `to_state` strings; any other stored state is not a critical observation and is
        /// skipped at read.
        public enum State: String, Sendable, CaseIterable {
            case atRisk = "at_risk"
            case badTiming = "bad_timing"
            case overQuota = "over_quota"
            case spendControl = "spend_control"
        }

        public let at: Date
        public let state: State
        /// Stored account utilization at the transition, when the log kept one.
        public let utilizationPct: Double?

        public init(at: Date, state: State, utilizationPct: Double?) {
            self.at = at
            self.state = state
            self.utilizationPct = utilizationPct
        }
    }

    /// One tool's whole report. Every member is empty-able: a tool with no local corpus yields a
    /// section whose rows individually drop out, never a blank page or a fabricated zero.
    public struct ToolReport: Sendable, Equatable {
        public let tool: Tool
        public let sessions: Int
        public let totalTokens: Int
        public let modelTotals: [SQLiteStore.ModelTokenTotals]
        /// Per-model Est. token value over the whole period, index-aligned with `modelTotals`
        /// (STEP_159 — REV-84 §5.3: the Models dimension shows tokens and value). Sums to
        /// `value` within floating-point tolerance.
        public let modelValues: [ModelValue]
        public let cacheHitRatio: Double?
        public let value: Double
        public let projects: [Project]      // largest first, already truncated
        public let topSessions: [Session]   // largest first, already truncated
        public let weeks: [Week]            // most recent first
        /// One entry per local calendar day, **oldest first** — the strip reads left to right,
        /// unlike `weeks`, which is newest first. Empty when the day read failed or the corpus is.
        public let days: [Day]
        /// Oldest local event for this tool — how far back the evidence actually reaches, which is
        /// not the same as the period start on a machine the app has not been watching for long.
        public let evidenceFrom: Date?
        // Events (STEP_109 addendum). Unlike the token corpus these cannot be backfilled — they are
        // recorded from the day the app starts polling — so `watchingSince` lets the section say so.
        /// Plan changes and window facts, **oldest first**, inside the period (STEP_121). Plan
        /// rows are already collapsed: a name pair that traded places three times or more is two
        /// provider sources disagreeing, not an account changing (`PlanChangeStability`).
        public let accountChanges: [AccountChange]
        /// Every block in the period, **oldest first** by its row's instant: each stop of the stop
        /// record with a closing that starts in the period (cut to those closings), each stop
        /// that began in the period and continued on usage credits throughout, and each old
        /// `over_quota` notification row (one with no `beside_runs` mark). The count and the last
        /// date are read off `countedBlocks`, so a tally and a row can never disagree.
        public let limitBlocks: [LimitBlock]
        /// Displayed tokens per **local** clock hour, 24 entries, hour 0 first (STEP_120). Bucketed
        /// by the hour's start, the STEP_114/STEP_116 convention — exact in a whole-hour zone, up
        /// to an hour of skew in a half-hour one, never a lost or duplicated token.
        public let workByHour: [Int]
        public let watchingSince: Date?             // nil until polling evidence exists
        /// The first run of the stop record for the account History shows: where the record
        /// begins. Nil before any run.
        public let firstRunAt: Date?
        /// "Work per 1 % of window" (REV-69 / STEP_114) — the quota-change evidence series over
        /// `[max(periodStart, watchingSince), periodEnd)`, with its `discontinuity_events` markers.
        public let workPerPercent: WorkPerPercentSeries
        /// Recorded transitions **into** the four critical states inside the period, oldest
        /// first (STEP_158). Multiple entries on one day are multiple facts — the presentation
        /// layer may summarize, but the times stay accessible. Hard blocks are *not* here:
        /// `limitBlocks` stays their one source, read from the stop record of runs (an old
        /// `notification_events` row only where it has no `beside_runs` mark), so a block is
        /// recorded with notifications off too.
        public let criticalObservations: [CriticalObservation]
        /// Provider-observed quota windows inside the period, oldest first (REV-93 §4, STEP_181) —
        /// the evidence Explore quota charts. Provider truth, not local observation: each entry is
        /// one window the endpoint itself reported, with its own width where one was recorded and
        /// an explicit statement of how much of it Kvotar watched. **A quiet stretch is missing
        /// from this list, never a 0% entry**, and the poll-side horizon means the list starts at
        /// `watchingSince`, not at `periodStart`.
        public let quotaWindows: [QuotaWindowOutcome]
        /// Every **weekly** limit instance inside the period, oldest reset first (STEP_227 —
        /// REV-104 §4): the overall weekly (the secondary window, or a main window that is itself
        /// seven days wide) and each model allowance's weekly, folded by the same rules as
        /// `quotaWindows`. Overall and model limits are separate entries and are never summed.
        /// Starts where their readings start — 2026-09-13 for the secondary, 2026-09-16 for model
        /// allowances — and is empty for a tool with no weekly limit.
        public let weeklyLimits: [WeeklyLimitOutcome]
        /// False in the "account not identified" mode (Codex answers but there is no sign-in
        /// file); that history is its own.
        public let accountIdentified: Bool
        /// What the tool recorded of this account's limits before Kvotar watched it: past
        /// windows, earlier readings of own windows, the Claude app's readings as dots, and where
        /// Claude's limit history starts (docs/spec/stops-and-plan-check.md, "What it feeds").
        /// Read by Explore quota only: `quotaWindows`, `weeklyLimits` and everything built on
        /// them stay Kvotar's own.
        public let pastLimits: PastLimitHistory

        public init(tool: Tool, sessions: Int, totalTokens: Int,
                    modelTotals: [SQLiteStore.ModelTokenTotals], cacheHitRatio: Double?,
                    value: Double, projects: [Project], topSessions: [Session],
                    weeks: [Week], evidenceFrom: Date?,
                    accountChanges: [AccountChange] = [], limitBlocks: [LimitBlock] = [],
                    watchingSince: Date? = nil,
                    workPerPercent: WorkPerPercentSeries = .empty,
                    days: [Day] = [], workByHour: [Int] = [],
                    criticalObservations: [CriticalObservation] = [],
                    modelValues: [ModelValue] = [],
                    quotaWindows: [QuotaWindowOutcome] = [],
                    weeklyLimits: [WeeklyLimitOutcome] = [],
                    accountIdentified: Bool = true,
                    firstRunAt: Date? = nil,
                    pastLimits: PastLimitHistory = .empty) {
            self.tool = tool
            self.sessions = sessions
            self.totalTokens = totalTokens
            self.modelTotals = modelTotals
            self.modelValues = modelValues
            self.cacheHitRatio = cacheHitRatio
            self.value = value
            self.projects = projects
            self.topSessions = topSessions
            self.weeks = weeks
            self.evidenceFrom = evidenceFrom
            self.accountChanges = accountChanges
            self.limitBlocks = limitBlocks
            self.watchingSince = watchingSince
            self.workPerPercent = workPerPercent
            self.days = days
            self.workByHour = workByHour
            self.criticalObservations = criticalObservations
            self.quotaWindows = quotaWindows
            self.weeklyLimits = weeklyLimits
            self.accountIdentified = accountIdentified
            self.firstRunAt = firstRunAt
            self.pastLimits = pastLimits
        }

        /// The blocks that count: every old row, and every recorded stop with a closing in the
        /// period. A stop that continued on usage credits throughout is listed, never counted.
        public var countedBlocks: [LimitBlock] { limitBlocks.filter(\.isCounted) }
        /// Blocks in the period. Derived, so the facts tile and the rows cannot diverge.
        public var limitHitCount: Int { countedBlocks.count }
        public var lastLimitHitAt: Date? { countedBlocks.map(\.lastAt).max() }

        /// Nothing observed in the period — the caller renders an honest empty section.
        public var isEmpty: Bool { totalTokens == 0 && sessions == 0 }

        /// The busiest **complete** week, for the comparison line. Partial buckets are excluded:
        /// comparing a full week against a clipped one would manufacture a trend.
        public var busiestCompleteWeek: Week? {
            weeks.filter { !$0.isPartial }.max { $0.tokens < $1.tokens }
        }

        /// The most recent bucket, which is the one a comparison is drawn against.
        public var currentWeek: Week? { weeks.first }
    }

    public let periodStart: Date
    public let periodEnd: Date
    public let tools: [ToolReport]
    public let pricingVersion: String?
    public let pricingUpdated: String?

    public init(periodStart: Date, periodEnd: Date, tools: [ToolReport],
                pricingVersion: String?, pricingUpdated: String?) {
        self.periodStart = periodStart
        self.periodEnd = periodEnd
        self.tools = tools
        self.pricingVersion = pricingVersion
        self.pricingUpdated = pricingUpdated
    }

    /// Every tool section is empty — the brand-new-user case.
    public var isEmpty: Bool { tools.allSatisfy(\.isEmpty) }

    /// The period the window reports on. 30 days matches the §2.5b `30-day` row exactly, so the two
    /// surfaces can be cross-checked against each other.
    public static let periodDays = 30
    public static let weekSeconds: TimeInterval = 7 * 86_400
    /// How many project and session rows the window shows before truncating.
    public static let topRowLimit = 5
}

/// One weekly limit instance and which limit it belongs to (STEP_227 — REV-104 §2.4). The outcome
/// carries everything the recap states — reset, high water, hit limit, ending, and how long before
/// the reset it was last read.
public struct WeeklyLimitOutcome: Sendable, Equatable, Identifiable {
    public enum Limit: Sendable, Equatable {
        /// The account's all-models weekly.
        case overall
        /// A model allowance's weekly — `key` is `model_limit_series.limit_key`.
        case model(key: String, name: String?)
    }

    public let limit: Limit
    public let outcome: QuotaWindowOutcome

    /// The overall weekly and a model weekly routinely share a reset, so the outcome's own id
    /// is not unique across limits.
    public var id: String {
        switch limit {
        case .overall: return "overall-\(outcome.id)"
        case .model(let key, _): return "model-\(key)-\(outcome.id)"
        }
    }

    public init(limit: Limit, outcome: QuotaWindowOutcome) {
        self.limit = limit
        self.outcome = outcome
    }
}
