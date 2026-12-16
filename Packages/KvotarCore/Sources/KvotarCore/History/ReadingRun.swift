import Foundation

/// One run of an account's readings: a stretch of consecutive fresh polls whose meaning did not
/// change (docs/spec/stops-and-plan-check.md, "The stop record"). Kvotar keeps its readings for
/// good in this compacted form, one row of `reading_runs` per run. Stops, closings, their lengths
/// and causes are never stored: `StopReader` works them out from the runs, so a wrong rule is a code
/// fix and not wrong data.
///
/// Each fresh poll either extends its account's latest run or starts a new one, by the eight rules
/// in `newRunReason(for:)`. What never starts a run: a percent or a spend that rises, a positive
/// balance that falls to another positive one, a placeholder reset (the adapters remove those).
public struct ReadingRun: Sendable, Equatable {

    /// One limit the run's readings came with, with its percent and reset at both ends of the run.
    /// The account's `primary`, `secondary` and `monthly`; a model's limit carries `model` (its id,
    /// else its name) and its own window (`primary` or `secondary`) as the slot.
    public struct Limit: Sendable, Equatable {
        public let slot: String
        public let model: String?
        /// The width as the provider reported it (Claude's primary: the adapter's 18 000 s). Nil:
        /// not reported, never guessed.
        public let seconds: Int?
        /// Which of several model entries with the same key this is, in the provider's order: nil
        /// for the first, 2 for the next, and so on. Left out of the stored text when nil.
        public let occurrence: Int?
        /// Spent in the run's readings: at 100 % in the reading as the state judged it, after
        /// `degradingExpiredWindows(now:)` at the poll's own instant. Never worked out again from
        /// the stored reset, which is the one the provider reported. Constant within a run (rule 3).
        public let spent: Bool
        public var first: Point
        public var last: Point

        public init(slot: String, model: String? = nil, occurrence: Int? = nil, seconds: Int?,
                    spent: Bool = false, first: Point, last: Point) {
            self.slot = slot
            self.model = model
            self.occurrence = occurrence
            self.seconds = seconds
            self.spent = spent
            self.first = first
            self.last = last
        }

        /// What makes two readings' limits the same limit: the model, if any, with its
        /// occurrence, and the slot.
        public var key: LimitKey { LimitKey(slot: slot, model: model, occurrence: occurrence) }
        public var isModel: Bool { model != nil }
    }

    /// One reading of one limit: its percent and reset, either of which may be missing.
    public struct Point: Sendable, Equatable {
        public let percent: Double?
        /// Unix seconds.
        public let reset: Int?

        public init(percent: Double?, reset: Int?) {
            self.percent = percent
            self.reset = reset
        }
    }

    /// One plan reading of the run, by source: the fields as sent and when the first and the last
    /// of them were read. The time is the provider's answer's, not the poll's.
    public struct Plan: Sendable, Equatable {
        public let source: String
        public var firstReadAt: Int
        public var lastReadAt: Int
        public let fields: Fields

        public init(source: String, firstReadAt: Int, lastReadAt: Int, fields: Fields) {
            self.source = source
            self.firstReadAt = firstReadAt
            self.lastReadAt = lastReadAt
            self.fields = fields
        }

        /// The fields as kept: a value over `maximumValueLength` characters is left out and named
        /// in `omitted`; nothing is cut.
        public struct Fields: Sendable, Equatable {
            public let word: String?
            public let pro: Bool?
            public let max: Bool?
            public let tier: String?
            public let seat: String?
            public let organizationType: String?
            public let omitted: [String]

            public init(word: String? = nil, pro: Bool? = nil, max: Bool? = nil,
                        tier: String? = nil, seat: String? = nil, organizationType: String? = nil,
                        omitted: [String] = []) {
                self.word = word
                self.pro = pro
                self.max = max
                self.tier = tier
                self.seat = seat
                self.organizationType = organizationType
                self.omitted = omitted
            }
        }

        public static let maximumValueLength = 1_000
    }

    /// The saved resets one reading of the run reported, with that reading's time.
    public struct SavedResetsEnd: Sendable, Equatable {
        /// Unix seconds: the reading's own time. The end counts only when this is the run's
        /// `firstAt` (for `first`) or `lastAt` (for `last`); a stored end that is not is dropped.
        public let at: Int
        public let count: Int
        public let complete: Bool
        /// Only when `complete`; then nil means none of them expires.
        public let nextExpiry: Int?

        public init(at: Int, count: Int, complete: Bool, nextExpiry: Int?) {
            self.at = at
            self.count = count
            self.complete = complete
            self.nextExpiry = complete ? nextExpiry : nil
        }
    }

    /// The monthly limit's currency and exponent as one reading sent them, with its time. Same
    /// rule for `at` as `SavedResetsEnd`.
    public struct MonthlyUnitsEnd: Sendable, Equatable {
        public let at: Int
        public let currency: String?
        public let exponent: Int?

        public init(at: Int, currency: String?, exponent: Int?) {
            self.at = at
            self.currency = currency
            self.exponent = exponent
        }
    }

    public enum Signal: String, Sendable, Equatable, CaseIterable {
        case goal
        case provider
        case spendControl = "spend_control"
    }

    /// The row id: the order of runs, also within one second. Nil before it is stored.
    public var id: Int64?
    public let tool: Tool
    public let accountKey: String
    public var firstAt: Int
    public var lastAt: Int
    /// The shared blocked test (`StopObservation.hardBlock`) at each reading of the run.
    public let blocked: Bool
    /// The signals beside the block, sorted.
    public let signals: [Signal]
    /// Claude's usage credits: paying for work (`true`), not paying (`false`), or not reported
    /// (nil: no credits object, and always on Codex).
    public let creditsPaying: Bool?
    public var limits: [Limit]
    /// Sorted by source. Empty: recorded, none.
    public var plans: [Plan]
    /// The first and the last live credits figure in the run, each with its own time; exact
    /// decimal text in major units. A cached figure never lands here.
    public var creditsFirst: String?
    public var creditsFirstAt: Int?
    public var creditsLast: String?
    public var creditsLastAt: Int?
    /// From live readings only. `creditsManagedByOrganization` is set by every live reading, so a
    /// nil there means the run has had none.
    public var creditsCap: String?
    public var creditsCurrency: String?
    public var creditsExponent: Int?
    public var creditsManagedByOrganization: Bool?
    public var balanceFirst: Double?
    public var balanceLast: Double?
    public var monthlyUsedFirst: Double?
    public var monthlyUsedLast: Double?
    public let monthlyCap: Double?
    public let monthlyCurrency: String?
    public let monthlyExponent: Int?
    /// The saved resets at the run's first and last reading, each set by that reading alone:
    /// `first` only by the reading that started the run, `last` by every reading, and cleared by
    /// one with no count. A change of count starts no run.
    public var savedResetsFirst: SavedResetsEnd?
    public var savedResetsLast: SavedResetsEnd?
    /// The monthly units as sent, at both ends, by the same rule. Nil: not sent, or a reading
    /// written by an older build. The `monthly_currency` and `monthly_exponent` columns keep their
    /// meaning: the unit the limit was counted in, defaults included.
    public var monthlyUnitsFirst: MonthlyUnitsEnd?
    public var monthlyUnitsLast: MonthlyUnitsEnd?

    public init(id: Int64? = nil, tool: Tool, accountKey: String, firstAt: Int, lastAt: Int,
                blocked: Bool, signals: [Signal], creditsPaying: Bool?, limits: [Limit],
                plans: [Plan], creditsFirst: String? = nil, creditsFirstAt: Int? = nil,
                creditsLast: String? = nil, creditsLastAt: Int? = nil,
                creditsCap: String? = nil, creditsCurrency: String? = nil,
                creditsExponent: Int? = nil, creditsManagedByOrganization: Bool? = nil,
                balanceFirst: Double? = nil, balanceLast: Double? = nil,
                monthlyUsedFirst: Double? = nil, monthlyUsedLast: Double? = nil,
                monthlyCap: Double? = nil, monthlyCurrency: String? = nil,
                monthlyExponent: Int? = nil, savedResetsFirst: SavedResetsEnd? = nil,
                savedResetsLast: SavedResetsEnd? = nil, monthlyUnitsFirst: MonthlyUnitsEnd? = nil,
                monthlyUnitsLast: MonthlyUnitsEnd? = nil) {
        self.id = id
        self.tool = tool
        self.accountKey = accountKey
        self.firstAt = firstAt
        self.lastAt = lastAt
        self.blocked = blocked
        self.signals = signals
        self.creditsPaying = creditsPaying
        self.limits = limits
        self.plans = plans
        self.creditsFirst = creditsFirst
        self.creditsFirstAt = creditsFirstAt
        self.creditsLast = creditsLast
        self.creditsLastAt = creditsLastAt
        self.creditsCap = creditsCap
        self.creditsCurrency = creditsCurrency
        self.creditsExponent = creditsExponent
        self.creditsManagedByOrganization = creditsManagedByOrganization
        self.balanceFirst = balanceFirst
        self.balanceLast = balanceLast
        self.monthlyUsedFirst = monthlyUsedFirst
        self.monthlyUsedLast = monthlyUsedLast
        self.monthlyCap = monthlyCap
        self.monthlyCurrency = monthlyCurrency
        self.monthlyExponent = monthlyExponent
        self.savedResetsFirst = savedResetsFirst
        self.savedResetsLast = savedResetsLast
        self.monthlyUnitsFirst = monthlyUnitsFirst
        self.monthlyUnitsLast = monthlyUnitsLast
    }

    /// The account limits (models left out) spent in the run's readings.
    public var spentAccountLimits: [Limit] { limits.filter { !$0.isModel && $0.spent } }
}

extension ReadingRun {
    /// The latest time a run may hold: 2200-01-01 UTC. Times and resets run from 0 to it.
    public static let latestTime = 7_258_118_400
    /// The widest width a limit may state: ten years.
    public static let widestWidth = 3_650 * 86_400

    /// Unix seconds, or nil outside 0 … `latestTime` (also for a time that is not a number).
    public static func saneTime(_ date: Date) -> Int? {
        let t = date.timeIntervalSince1970
        guard t.isFinite, t >= 0, t <= Double(latestTime) else { return nil }
        return Int(t)
    }

    static func saneTime(_ value: Int) -> Bool { value >= 0 && value <= latestTime }

    /// The width, or nil outside 0 … `widestWidth`.
    static func saneWidth(_ value: Int) -> Int? { value >= 0 && value <= widestWidth ? value : nil }

    /// Every time, reset and width within its range, the first reading no later than the last,
    /// and an occurrence, if any, of 2 or more. A stored run that fails this is rejected on
    /// decode, so no arithmetic after it can overflow; the writer never writes one.
    var isWithinRange: Bool {
        guard Self.saneTime(firstAt), Self.saneTime(lastAt), firstAt <= lastAt else { return false }
        for time in [creditsFirstAt, creditsLastAt].compactMap({ $0 }) where !Self.saneTime(time) {
            return false
        }
        for limit in limits {
            if let seconds = limit.seconds, Self.saneWidth(seconds) == nil { return false }
            if let occurrence = limit.occurrence, occurrence < 2 { return false }
            for reset in [limit.first.reset, limit.last.reset].compactMap({ $0 })
            where !Self.saneTime(reset) {
                return false
            }
        }
        for plan in plans {
            guard Self.saneTime(plan.firstReadAt), Self.saneTime(plan.lastReadAt),
                  plan.firstReadAt <= plan.lastReadAt else { return false }
        }
        for end in [savedResetsFirst, savedResetsLast].compactMap({ $0 }) {
            guard Self.saneTime(end.at), end.count >= 0 else { return false }
            if let expiry = end.nextExpiry, !Self.saneTime(expiry) { return false }
        }
        for end in [monthlyUnitsFirst, monthlyUnitsLast].compactMap({ $0 })
        where !Self.saneTime(end.at) {
            return false
        }
        return true
    }

    /// A limit's identity: the slot, and for a model its key and its occurrence after the first.
    /// Compared field by field, so a model named `M#2` is never the second `M`.
    public struct LimitKey: Hashable, Sendable {
        public let slot: String
        public let model: String?
        public let occurrence: Int?
    }
}

// MARK: - One reading, as the run writer sees it

/// One fresh reading reduced to what the runs keep. Built from the adapter's snapshot at the poll's
/// own instant; the percents and resets are kept as sent, the blocked test and the signals are read
/// after `degradingExpiredWindows(now:)`.
public struct RunObservation: Sendable, Equatable {

    /// Live credits: Claude's `extra_usage` (or the organization's credits) read live, not filled
    /// from the adapter's cache.
    public struct LiveCredits: Sendable, Equatable {
        /// Exact decimal text, major units; nil when the reading carries no figure.
        public let amount: String?
        public let amountValue: Decimal?
        public let cap: String?
        public let currency: String?
        public let exponent: Int?
        public let managedByOrganization: Bool
    }

    public struct Monthly: Sendable, Equatable {
        public let used: Double
        public let cap: Double
        public let currency: String?
        public let exponent: Int?
    }

    public struct ObservedPlan: Sendable, Equatable {
        public let source: String
        /// Unix seconds: when the provider's answer was read.
        public let readAt: Int
        public let fields: ReadingRun.Plan.Fields
    }

    public struct ObservedLimit: Sendable, Equatable {
        public let slot: String
        public let model: String?
        public let occurrence: Int?
        public let seconds: Int?
        /// At 100 % in the degraded reading.
        public let spent: Bool
        public let point: ReadingRun.Point
        public var key: ReadingRun.LimitKey {
            ReadingRun.LimitKey(slot: slot, model: model, occurrence: occurrence)
        }
    }

    public let tool: Tool
    public let accountKey: String
    public let at: Int
    public let blocked: Bool
    public let signals: [ReadingRun.Signal]
    public let creditsPaying: Bool?
    public let limits: [ObservedLimit]
    /// Sorted by source.
    public let plans: [ObservedPlan]
    public let credits: LiveCredits?
    public let balance: Double?
    public let monthly: Monthly?
    /// The saved resets the reading reported. An expiry outside the sane range leaves the list
    /// unproven.
    public let savedResets: SavedResets?
    /// The monthly units as sent; nil without a monthly limit.
    public let monthlyUnits: MonthlyUnitsSent?

    /// The reading at `now`, or nil when it names no account, or `now` is outside the sane range:
    /// such a reading writes no run.
    public init?(snapshot: QuotaSnapshot, now: Date) {
        guard let account = snapshot.accountKey,
              let at = ReadingRun.saneTime(now) else { return nil }
        let degraded = snapshot.degradingExpiredWindows(now: now)
        tool = snapshot.tool
        accountKey = account.rawValue
        self.at = at
        blocked = StopObservation.hardBlock(degraded: degraded) != nil

        var signals: Set<ReadingRun.Signal> = []
        if degraded.provenance.reachedSignals.contains(.provider) { signals.insert(.provider) }
        if degraded.provenance.reachedSignals.contains(.goalDatabase) { signals.insert(.goal) }
        if degraded.spendControlReached == true { signals.insert(.spendControl) }
        self.signals = signals.sorted { $0.rawValue < $1.rawValue }

        limits = Self.limits(of: snapshot, degraded: degraded, degradedAt: now)
        // A plan reading dated outside the sane range is left out rather than stored as a row the
        // reader would reject.
        plans = snapshot.provenance.plans
            .compactMap { plan in
                ReadingRun.saneTime(plan.readAt).map {
                    ObservedPlan(source: plan.source.rawValue, readAt: $0,
                                 fields: Self.fields(of: plan))
                }
            }
            .sorted { $0.source < $1.source }
        balance = snapshot.provenance.balance

        // Credits are Claude's alone: Codex's `extraUsage` is a fixed placeholder, not a reading.
        if snapshot.tool == .claude, let extra = snapshot.extraUsage {
            if extra.usedCreditsIsCached {
                // A figure from the adapter's cache: not paying, and nothing else of it is kept.
                creditsPaying = false
                credits = nil
            } else {
                creditsPaying = MoneyModel.moneyState(snapshot: degraded) == .charging
                credits = LiveCredits(
                    amount: extra.usedCredits.map(Self.text), amountValue: extra.usedCredits,
                    cap: extra.monthlyLimitMajor.map(Self.text), currency: extra.currency,
                    exponent: extra.currencyExponent,
                    managedByOrganization: extra.managedByOrganization)
            }
        } else {
            creditsPaying = nil
            credits = nil
        }

        monthly = snapshot.monthlyLimit.map { limit in
            var currency: String?
            var exponent: Int?
            if case .money(let c, let e) = limit.unit { currency = c; exponent = e }
            return Monthly(used: limit.usedAmount, cap: limit.limitAmount, currency: currency,
                           exponent: exponent)
        }
        monthlyUnits = snapshot.monthlyLimit == nil ? nil : snapshot.provenance.monthlyUnitsSent
        savedResets = snapshot.provenance.savedResets.flatMap { saved in
            guard saved.count >= 0 else { return nil }
            if let expiry = saved.nextExpiry, !ReadingRun.saneTime(expiry) {
                return SavedResets(count: saved.count)
            }
            return saved
        }
    }

    /// Exact decimal text, independent of the locale.
    static func text(_ value: Decimal) -> String {
        NSDecimalNumber(decimal: value).description(withLocale: Locale(identifier: "en_US_POSIX"))
    }

    static func fields(of reading: PlanReading) -> ReadingRun.Plan.Fields {
        var omitted: [String] = []
        func kept(_ value: String?, _ name: String) -> String? {
            guard let value else { return nil }
            if value.count > ReadingRun.Plan.maximumValueLength { omitted.append(name); return nil }
            return value
        }
        let word = kept(reading.word, "word")
        let tier = kept(reading.tier, "tier")
        let seat = kept(reading.seat, "seat")
        let organizationType = kept(reading.organizationType, "organization_type")
        return ReadingRun.Plan.Fields(word: word, pro: reading.pro, max: reading.max, tier: tier,
                                      seat: seat, organizationType: organizationType,
                                      omitted: omitted)
    }

    /// The limits a reading came with: present when its percent, reset or width was sent. Sorted
    /// by slot, then the models by key and window. A Claude primary the provider did not send (an
    /// absent `five_hour`) carries only the adapter's own width and is left out.
    static func limits(of snapshot: QuotaSnapshot, degraded: QuotaSnapshot,
                       degradedAt: Date) -> [ObservedLimit] {
        // A reset or width outside the sane range is stored as missing.
        func seconds(_ date: Date?) -> Int? { date.flatMap(ReadingRun.saneTime) }
        func width(_ value: Int?) -> Int? { value.flatMap(ReadingRun.saneWidth) }
        func full(_ percent: Double?) -> Bool { (percent ?? 0) >= StateEngine.overQuotaUtil }
        // Which limits are spent, read from the reading as the state judged it: a window past its
        // reset is gone from `degraded`, also when the provider still sent 100. A model entry is
        // judged on its own by the same rule (`withoutExpiredWindows`), so two entries with one
        // key never share a fact.
        var out: [ObservedLimit] = []
        let primarySent = snapshot.primaryUsedPct != nil || snapshot.primaryResetsAt != nil
            || (snapshot.primaryWindowSeconds != nil && snapshot.nullWindowSource != .provider)
        if primarySent {
            out.append(ObservedLimit(
                slot: "primary", model: nil, occurrence: nil,
                seconds: width(snapshot.primaryWindowSeconds),
                spent: full(degraded.primaryUsedPct),
                point: .init(percent: snapshot.primaryUsedPct,
                             reset: seconds(snapshot.primaryResetsAt))))
        }
        if snapshot.secondaryUsedPct != nil || snapshot.secondaryResetsAt != nil
            || snapshot.secondaryWindowSeconds != nil {
            // The reset as the provider reported it, where the adapter steadied it.
            let reset = snapshot.secondaryResetsAt.map { snapshot.reportedSecondaryResetsAt ?? $0 }
            out.append(ObservedLimit(
                slot: "secondary", model: nil, occurrence: nil,
                seconds: width(snapshot.secondaryWindowSeconds),
                spent: full(degraded.secondaryUsedPct),
                point: .init(percent: snapshot.secondaryUsedPct, reset: seconds(reset))))
        }
        if let monthly = snapshot.monthlyLimit {
            out.append(ObservedLimit(
                slot: "monthly", model: nil, occurrence: nil, seconds: nil,
                spent: full(degraded.monthlyLimit?.usedPercentExact),
                point: .init(percent: monthly.usedPercentExact, reset: seconds(monthly.resetsAt))))
        }
        var models: [ObservedLimit] = []
        var seen: [String: Int] = [:]
        for limit in snapshot.additionalRateLimits {
            guard let key = limit.id ?? limit.name else { continue }
            // The provider's order numbers entries that share a key: the first keeps the plain key.
            let count = (seen[key] ?? 0) + 1
            seen[key] = count
            let occurrence = count == 1 ? nil : count
            let live = limit.withoutExpiredWindows(now: degradedAt)
            let windows: [(slot: String, window: AdditionalRateLimit.Window?,
                           live: AdditionalRateLimit.Window?)] = [
                ("primary", limit.primary, live?.primary),
                ("secondary", limit.secondary, live?.secondary),
            ]
            for (slot, window, liveWindow) in windows {
                guard let window, !window.isEmpty else { continue }
                models.append(ObservedLimit(
                    slot: slot, model: key, occurrence: occurrence, seconds: width(window.windowSeconds),
                    spent: full(liveWindow?.usedPercent),
                    point: .init(percent: window.usedPercent, reset: seconds(window.resetsAt))))
            }
        }
        models.sort {
            ($0.model ?? "", $0.occurrence ?? 1, $0.slot) < ($1.model ?? "", $1.occurrence ?? 1, $1.slot)
        }
        return out + models
    }

    /// The saved resets as one end of a run, dated at this reading.
    var savedResetsEnd: ReadingRun.SavedResetsEnd? {
        savedResets.map {
            ReadingRun.SavedResetsEnd(at: at, count: $0.count, complete: $0.complete,
                                      nextExpiry: $0.nextExpiry)
        }
    }

    /// The monthly units as one end of a run, dated at this reading.
    var monthlyUnitsEnd: ReadingRun.MonthlyUnitsEnd? {
        monthlyUnits.map {
            ReadingRun.MonthlyUnitsEnd(at: at, currency: $0.currency, exponent: $0.exponent)
        }
    }

    /// The limits spent in this reading, by key.
    var spentKeys: Set<ReadingRun.LimitKey> { Set(limits.filter(\.spent).map(\.key)) }

    /// The balance's class: not reported, zero, above zero.
    static func balanceClass(_ balance: Double?) -> Int {
        guard let balance else { return 0 }
        return balance > 0 ? 2 : 1
    }
}

// MARK: - The eight rules

extension ReadingRun {

    /// Why a reading starts a new run instead of extending this one. One case per rule.
    public enum NewRunReason: String, Sendable, Equatable {
        /// 1. The last reading is more than 10 minutes old, or the clock went back.
        case gapOrClockBack = "gap_or_clock_back"
        /// 2. Blocked or clear changed, or a signal did.
        case blockOrSignal = "block_or_signal"
        /// 3. The set of limits changed, or a width, or which of them are at 100 %.
        case limits
        /// 4. A limit's reset appeared, went, or moved more than 60 s from the run's first reading.
        case reset
        /// 5. A used percent fell, or a used amount did (credits or monthly); or a percent went
        ///    missing or came back.
        case fall
        /// 6. Credits paying changed; the monthly cap or unit; the credits cap, unit or manager
        ///    (live readings only); the balance between not reported, zero and above zero.
        case money
        /// 7. A plan reading's source or fields changed.
        case plan
        /// 8. A new UTC hour began.
        case hour
        /// Another tool or account: never extended.
        case otherAccount = "other_account"
    }

    /// The width of a stale gap: the state's own TTL for a cached reading.
    public static let gapSeconds = 600

    /// The first rule `observation` breaks against this run, or nil when it extends the run.
    public func newRunReason(for o: RunObservation) -> NewRunReason? {
        guard o.tool == tool, o.accountKey == accountKey else { return .otherAccount }
        // 1.
        if o.at < lastAt || o.at - lastAt > Self.gapSeconds { return .gapOrClockBack }
        // 2.
        if o.blocked != blocked || o.signals != signals { return .blockOrSignal }
        // 3.
        let runLimits = Dictionary(limits.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let seen = Dictionary(o.limits.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        if Set(runLimits.keys) != Set(seen.keys) { return .limits }
        if runLimits.contains(where: { $0.value.seconds != seen[$0.key]?.seconds }) {
            return .limits
        }
        if Set(limits.filter(\.spent).map(\.key)) != o.spentKeys { return .limits }
        // 4.
        for (key, limit) in runLimits {
            guard let reading = seen[key] else { continue }
            switch (limit.first.reset, reading.point.reset) {
            case (nil, nil): continue
            case (let a?, let b?):
                if abs(a - b) > Int(QuotaSnapshot.resetJitterTolerance) { return .reset }
            default: return .reset
            }
        }
        // 5. A percent that went missing or came back is counted here too: a fall across the
        //    missing reading could not be seen otherwise.
        for (key, limit) in runLimits {
            let now = seen[key]?.point.percent
            if (limit.last.percent == nil) != (now == nil) { return .fall }
            if let before = limit.last.percent, let now, now < before { return .fall }
        }
        if let before = creditsLast.flatMap({ Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) }),
           let now = o.credits?.amountValue, now < before { return .fall }
        if let before = monthlyUsedLast, let now = o.monthly?.used, now < before { return .fall }
        // 6.
        if o.creditsPaying != creditsPaying { return .money }
        if o.monthly?.cap != monthlyCap || o.monthly?.currency != monthlyCurrency
            || o.monthly?.exponent != monthlyExponent { return .money }
        if let live = o.credits, creditsManagedByOrganization != nil {
            if live.cap != creditsCap || live.currency != creditsCurrency
                || live.exponent != creditsExponent
                || live.managedByOrganization != creditsManagedByOrganization { return .money }
        }
        if RunObservation.balanceClass(o.balance) != RunObservation.balanceClass(balanceLast) {
            return .money
        }
        // 7.
        if plans.map({ $0.source }) != o.plans.map({ $0.source })
            || zip(plans, o.plans).contains(where: { $0.fields != $1.fields }) { return .plan }
        // 8.
        if o.at / 3_600 != lastAt / 3_600 { return .hour }
        return nil
    }

    /// A new run from one reading.
    public static func started(with o: RunObservation) -> ReadingRun {
        var run = ReadingRun(
            tool: o.tool, accountKey: o.accountKey, firstAt: o.at, lastAt: o.at,
            blocked: o.blocked, signals: o.signals, creditsPaying: o.creditsPaying,
            limits: o.limits.map {
                Limit(slot: $0.slot, model: $0.model, occurrence: $0.occurrence, seconds: $0.seconds,
                      spent: $0.spent,
                      first: $0.point, last: $0.point)
            },
            plans: o.plans.map {
                Plan(source: $0.source, firstReadAt: $0.readAt, lastReadAt: $0.readAt,
                     fields: $0.fields)
            },
            balanceFirst: o.balance, balanceLast: o.balance,
            monthlyUsedFirst: o.monthly?.used, monthlyUsedLast: o.monthly?.used,
            monthlyCap: o.monthly?.cap, monthlyCurrency: o.monthly?.currency,
            monthlyExponent: o.monthly?.exponent,
            savedResetsFirst: o.savedResetsEnd, savedResetsLast: o.savedResetsEnd,
            monthlyUnitsFirst: o.monthlyUnitsEnd, monthlyUnitsLast: o.monthlyUnitsEnd)
        run.takeLiveCredits(o)
        return run
    }

    /// This run, extended by a reading that broke none of the rules.
    public func extended(with o: RunObservation) -> ReadingRun {
        var run = self
        run.lastAt = o.at
        let seen = Dictionary(o.limits.map { ($0.key, $0.point) },
                              uniquingKeysWith: { a, _ in a })
        run.limits = limits.map { limit in
            var limit = limit
            if let point = seen[limit.key] { limit.last = point }
            return limit
        }
        run.plans = zip(plans, o.plans).map { plan, reading in
            var plan = plan
            // A profile reused from memory keeps its time; a fresh one moves `last`.
            plan.lastReadAt = max(plan.lastReadAt, reading.readAt)
            plan.firstReadAt = min(plan.firstReadAt, reading.readAt)
            return plan
        }
        run.balanceLast = o.balance
        run.monthlyUsedLast = o.monthly?.used
        // Each reading sets the last end, and one without a count or units clears it. The first
        // end is the starting reading's alone.
        run.savedResetsLast = o.savedResetsEnd
        run.monthlyUnitsLast = o.monthlyUnitsEnd
        run.takeLiveCredits(o)
        return run
    }

    /// A live reading sets the cap, unit and manager, and a live figure the first (once) and the
    /// last amount, each with its time. A cached reading leaves all of them as they were.
    private mutating func takeLiveCredits(_ o: RunObservation) {
        guard let live = o.credits else { return }
        creditsCap = live.cap
        creditsCurrency = live.currency
        creditsExponent = live.exponent
        creditsManagedByOrganization = live.managedByOrganization
        guard let amount = live.amount else { return }
        if creditsFirst == nil {
            creditsFirst = amount
            creditsFirstAt = o.at
        }
        creditsLast = amount
        creditsLastAt = o.at
    }
}
