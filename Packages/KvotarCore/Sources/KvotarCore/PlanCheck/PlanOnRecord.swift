import Foundation

/// One limit as the plan check knows it: by its width, so a weekly limit that moves between the
/// provider's slots stays one limit; a model's also by its key and occurrence.
public struct PlanCheckLimit: Hashable, Sendable, Comparable {
    public let model: String?
    public let occurrence: Int?
    /// The width to reason with (a secondary with none is seven days); nil for the monthly limit,
    /// and for a primary that came with none.
    public let seconds: Int?
    public let isMonthly: Bool
    /// Kept only where no width tells two limits apart.
    public let slot: String?

    public init(_ limit: ReadingRun.Limit) {
        self.init(slot: limit.slot, model: limit.model, occurrence: limit.occurrence,
                  seconds: limit.seconds)
    }

    public init(slot: String, model: String? = nil, occurrence: Int? = nil, seconds: Int?) {
        self.model = model
        self.occurrence = occurrence
        isMonthly = slot == "monthly"
        let width = StopReader.effectiveWidth(slot: slot, seconds: seconds)
        self.seconds = width
        self.slot = isMonthly || width != nil ? nil : slot
    }

    /// The account weekly limit, in whichever slot it came.
    public static let accountWeekly = PlanCheckLimit(slot: "secondary", seconds: PlanCheckRules.weekSeconds)
    /// The account 5-hour limit.
    public static let accountFiveHour = PlanCheckLimit(slot: "primary", seconds: 18_000)

    public var isAccount: Bool { model == nil }
    public var isFiveHour: Bool { isAccount && seconds == 18_000 }
    /// Seven days, the account's or a model's.
    public var isWeekly: Bool { seconds == PlanCheckRules.weekSeconds }
    /// Watched by a reading before each reset, not by its gaps.
    public var isLong: Bool { isMonthly || (seconds ?? 0) > 86_400 }
    /// The name the plan table's statements use: `five_hour`, `weekly`.
    public var tableName: String? {
        guard isAccount else { return nil }
        if isFiveHour { return "five_hour" }
        if isWeekly { return "weekly" }
        return nil
    }

    /// One text for the limit, stable across reads: what an answer about it is stored under.
    public var key: String {
        [model ?? "", occurrence.map(String.init) ?? "", isMonthly ? "monthly" : "",
         seconds.map(String.init) ?? "", slot ?? ""].joined(separator: "|")
    }

    public static func < (a: PlanCheckLimit, b: PlanCheckLimit) -> Bool {
        (a.model ?? "", a.occurrence ?? 1, a.isMonthly ? 1 : 0, a.seconds ?? -1, a.slot ?? "")
            < (b.model ?? "", b.occurrence ?? 1, b.isMonthly ? 1 : 0, b.seconds ?? -1, b.slot ?? "")
    }
}

/// The plan an account is on, worked out from every plan reading of its runs
/// (docs/spec/stops-and-plan-check.md, "The plan on record"). Pure.
///
/// - **Votes are answers, by the hour each came back.** A profile reused from memory keeps the
///   time its answer came back, so it votes only in that hour.
/// - **One hour's answers are read together.** The rows each names must share one row, less any
///   row an explicit false flag rules out; otherwise the hour is disputed and its readings are
///   left out. An unfamiliar word read in an hour that names rows stands for those rows wherever
///   it appears, unless two hours tie it to different rows.
/// - **An unfamiliar word never displaces a plan the table identifies,** nor cancels a change to
///   one.
/// - **The plan is its rows and its name:** two names in one catch-all row are two plans.
/// - **A change is measured against the last settled value,** and settles after two answers that
///   both hold the changed value, at least 24 hours apart. Counting then starts at the first of
///   them; what was said before it ends at the second. Until then the new readings are left out.
///   An answer with the settled value cancels it.
/// - **The account's limits are known by width.** One gone from, or new in, every reading with a
///   window for 24 hours restarts the count; until then the readings from its first are left out.
///   A model's limit, gone from or new in every reading the account sent, restarts that model
///   only, and is left out while its change is open.
public struct PlanOnRecord: Sendable, Equatable {

    /// What an answer, or an hour, says the plan is.
    public enum Identity: Sendable, Equatable, Hashable {
        /// The plan table's rows that fit, sorted by id.
        case rows([String])
        /// No row knows the value: the provider's own word.
        case unfamiliar(String)
    }

    /// The plan as the record compares it: its identity and the provider's name for it.
    struct Plan: Equatable {
        let identity: Identity
        let name: String?

        /// The same plan, as far as both say.
        func isCompatible(with other: Plan) -> Bool {
            if let a = name, let b = other.name, a != b { return false }
            switch (identity, other.identity) {
            case let (.rows(a), .rows(b)): return !Set(a).isDisjoint(with: b)
            case let (.unfamiliar(a), .unfamiliar(b)): return a == b
            default: return false
            }
        }

        var isIdentified: Bool {
            if case .rows = identity { return true }
            return false
        }
    }

    public enum Field: String, Sendable, Equatable {
        case plan, tier, seat, limits
    }

    /// A change of one field: settled, or pending since its first answer.
    public struct Change: Sendable, Equatable {
        public let field: Field
        /// Unix seconds: the first answer, or reading, that held the new value. Counting starts
        /// here.
        public let since: Int
        /// Unix seconds: the answer, or reading, that settled it; nil while pending. What the
        /// developer said before it no longer holds.
        public let confirmedAt: Int?

        public init(field: Field, since: Int, confirmedAt: Int? = nil) {
            self.field = field
            self.since = since
            self.confirmedAt = confirmedAt
        }

        /// The change, as an answer remembers it: its field and its first answer.
        public var key: String { "\(field.rawValue)@\(since)" }
    }

    public let identity: Identity?
    /// The provider's name for the settled plan: Codex's plan type, Claude's subscription type.
    public let name: String?
    /// The rows that fit, in the table's order. Empty without a table or an answer.
    public let rows: [PlanTable.Row]
    /// The provider's own plan word, from the latest answer that sent one.
    public let providerWord: String?
    /// The settled `rate_limit_tier` and `seat_tier`; nil when none was sent.
    public let tier: String?
    public let seat: String?
    /// The list price: only when exactly one row fits and, where the tier decides it, the tier is
    /// one the table confirms.
    public let price: PlanTable.Price?
    /// Who pays and who chooses, as the rows say: unknown where they disagree or none fits.
    public let payer: PlanTable.Payer
    public let chosenBy: PlanTable.ChosenBy
    /// Unix seconds: the account's first own reading: its first run ever where the caller knows
    /// it, else the first of the runs read.
    public let firstOwnReading: Int?
    /// Unix seconds: where counting starts on this plan and these limits.
    public let countingStart: Int?
    /// The earliest change not yet settled: readings from its `since` are left out.
    public let pending: Change?
    /// Every change that settled, oldest first.
    public let settled: [Change]
    /// UTC hours (unix seconds / 3 600) whose answers fit no common plan.
    public let disputedHours: Set<Int>
    /// The account limits on record (models left out).
    public let accountLimits: Set<PlanCheckLimit>
    /// Unix seconds: where a model's limit starts counting, after it settled new or gone.
    public let modelStarts: [PlanCheckLimit: Int]
    /// Unix seconds: a model limit's open change: from it, nothing of that model counts.
    public let modelPending: [PlanCheckLimit: Int]
    /// Unix seconds: the latest plan answer, where its hour is disputed and names another plan
    /// than the settled one, or rules out every row of it. No plan is compared, and none fits, until a clean answer; the
    /// count does not restart on it.
    public let contested: Int?

    /// The one row that fits, if exactly one does.
    public var row: PlanTable.Row? { rows.count == 1 ? rows[0] : nil }

    public func isDisputed(_ time: Int) -> Bool { disputedHours.contains(Self.hour(time)) }

    /// Whether `time` counts on this plan: after counting starts, before a pending change, and
    /// not in a disputed hour.
    public func counts(_ time: Int) -> Bool {
        guard let start = countingStart, time >= start else { return false }
        if let pending, time >= pending.since { return false }
        return !isDisputed(time)
    }

    /// Why a time doesn't count on this plan; nil where it does. An earlier plan only where
    /// counting started after it and its hour's answers agree; a disputed hour, or nothing
    /// established, is unclear.
    public enum Exclusion: Sendable, Equatable { case earlierPlan, planUnclear, planChanging }

    public func exclusion(_ time: Int) -> Exclusion? {
        if counts(time) { return nil }
        if isDisputed(time) { return .planUnclear }
        if let pending, time >= pending.since { return .planChanging }
        if let start = countingStart, time < start { return .earlierPlan }
        return .planUnclear
    }

    /// Whether `limit`'s reading at `time` counts: on the plan, and for a model's limit, after
    /// its own start and before its open change.
    public func counts(_ time: Int, limit: PlanCheckLimit) -> Bool {
        guard counts(time) else { return false }
        if let start = modelStarts[limit], time < start { return false }
        if let since = modelPending[limit], time >= since { return false }
        return true
    }

    static func hour(_ time: Int) -> Int { Int((Double(time) / 3_600).rounded(.down)) }

    // MARK: - Reading the runs

    /// One answer: a source's fields, at the time its reply came back.
    struct Answer: Hashable {
        let source: String
        let at: Int
        let fields: ReadingRun.Plan.Fields
    }

    /// What one answer says.
    struct Vote: Equatable {
        /// The rows it names; nil when it names none.
        var rows: Set<String>?
        /// Rows an explicit false flag rules out.
        var excluded: Set<String> = []
        /// Its own fields name rows that no single row holds together.
        var contradictory = false
        /// The provider's name for the plan, as sent.
        var name: String?
        /// The provider's own word, where no row knows the answer.
        var unfamiliar: String?
    }

    /// The plan on record from one account's runs, in id order, up to `asOf`.
    public static func read(runs: [ReadingRun], tool: Tool, table: PlanTable?,
                            asOf: Date, firstOwnReading: Int? = nil) -> PlanOnRecord {
        let now = Int(asOf.timeIntervalSince1970)
        let runs = runs.filter { $0.firstAt <= now }
        var seen = Set<Answer>()
        var answers: [Answer] = []
        for run in runs {
            for plan in run.plans {
                for at in Set([plan.firstReadAt, plan.lastReadAt]) where at <= now {
                    let answer = Answer(source: plan.source, at: at, fields: plan.fields)
                    if seen.insert(answer).inserted { answers.append(answer) }
                }
            }
        }
        answers.sort { ($0.at, $0.source) < ($1.at, $1.source) }
        let votes = answers.map { vote(source: $0.source, fields: $0.fields, tool: tool, table: table) }

        // Each hour read together: the rows its answers share, less what a false flag rules out;
        // disputed where they share none, or name two plans.
        var byHour: [Int: [Vote]] = [:]
        for (answer, v) in zip(answers, votes) { byHour[hour(answer.at), default: []].append(v) }
        var disputed = Set<Int>()
        var hourRows: [Int: Set<String>] = [:]
        for (h, hourVotes) in byHour {
            if hourVotes.contains(where: \.contradictory) { disputed.insert(h); continue }
            let named = hourVotes.compactMap(\.rows)
            guard let first = named.first else { continue }
            // Two names for rows are two plans, also where one row holds both.
            let names = Set(hourVotes.filter { $0.rows != nil }.compactMap(\.name))
            if names.count > 1 { disputed.insert(h); continue }
            let excluded = hourVotes.reduce(into: Set<String>()) { $0.formUnion($1.excluded) }
            let shared = named.dropFirst().reduce(first) { $0.intersection($1) }.subtracting(excluded)
            if shared.isEmpty { disputed.insert(h) } else { hourRows[h] = shared }
        }
        // An unfamiliar word read in an hour that names rows stands for them, unless two hours
        // tie it to different rows.
        var wordRows: [String: Set<String>] = [:]
        var tiedTwice = Set<String>()
        for (answer, v) in zip(answers, votes) {
            guard let word = v.unfamiliar, let rows = hourRows[hour(answer.at)] else { continue }
            if let known = wordRows[word], known != rows { tiedTwice.insert(word) }
            wordRows[word] = rows
        }
        for word in tiedTwice { wordRows[word] = nil }

        let firstOwn = (runs.map(\.firstAt) + [firstOwnReading].compactMap { $0 }).min()
        var plan = Settling<Plan>(compatible: { $0.isCompatible(with: $1) },
                                  displaces: { new, old in new.isIdentified || !old.isIdentified })
        var tier = Settling<String>(compatible: ==)
        var seat = Settling<String>(compatible: ==)
        // The last answer that held the settled tier: a pending one says nothing of it.
        var tierSeenAt: Int?
        var word: String?
        for (answer, v) in zip(answers, votes) where !disputed.contains(hour(answer.at)) {
            if let w = answer.fields.word { word = w }
            if let rows = hourRows[hour(answer.at)] ?? v.unfamiliar.flatMap({ wordRows[$0] }) {
                plan.take(Plan(identity: .rows(rows.sorted()), name: v.name), at: answer.at)
            } else if let label = v.unfamiliar {
                plan.take(Plan(identity: .unfamiliar(label), name: v.name), at: answer.at)
            }
            if let t = answer.fields.tier {
                tier.take(t, at: answer.at)
                if tier.value == t { tierSeenAt = answer.at }
            }
            if let s = answer.fields.seat { seat.take(s, at: answer.at) }
        }

        // The latest answers disputed, and naming another plan than the settled one, or ruling
        // out every row of it.
        var contested: Int?
        if let last = answers.last, disputed.contains(hour(last.at)), let current = plan.value {
            let other = zip(answers, votes).contains { answer, v in
                guard hour(answer.at) == hour(last.at) else { return false }
                if case .rows(let ids) = current.identity, !ids.isEmpty,
                   ids.allSatisfy(v.excluded.contains) { return true }
                guard let rows = v.rows else { return false }
                return !Plan(identity: .rows(rows.sorted()), name: v.name).isCompatible(with: current)
            }
            if other { contested = last.at }
        }

        // The account's limits, by width, from every run with a window that is not in a disputed
        // hour; a model's from every such run.
        var account = LimitSet()
        var models = LimitSet()
        for run in runs where !disputed.contains(hour(run.firstAt)) {
            let here = Set(run.limits.map(PlanCheckLimit.init))
            let own = here.filter(\.isAccount)
            guard !own.isEmpty else { continue }
            account.observe(own, firstAt: run.firstAt, lastAt: run.lastAt)
            models.observe(here.subtracting(own), firstAt: run.firstAt, lastAt: run.lastAt)
        }
        var modelStarts: [PlanCheckLimit: Int] = [:]
        for change in models.settled { modelStarts[change.limit] = change.since }

        var settled: [Change] = []
        settled += plan.settled.map { Change(field: .plan, since: $0.since, confirmedAt: $0.at) }
        settled += tier.settled.map { Change(field: .tier, since: $0.since, confirmedAt: $0.at) }
        settled += seat.settled.map { Change(field: .seat, since: $0.since, confirmedAt: $0.at) }
        settled += account.settled.map { Change(field: .limits, since: $0.since, confirmedAt: $0.at) }
        settled.sort { ($0.since, $0.field.rawValue) < ($1.since, $1.field.rawValue) }
        let pendings: [Change] = [
            plan.pendingSince.map { Change(field: .plan, since: $0) },
            tier.pendingSince.map { Change(field: .tier, since: $0) },
            seat.pendingSince.map { Change(field: .seat, since: $0) },
            account.pending.values.min().map { Change(field: .limits, since: $0) },
        ].compactMap { $0 }
        let pending = pendings.min { ($0.since, $0.field.rawValue) < ($1.since, $1.field.rawValue) }

        var countingStart = firstOwn
        if let last = settled.last?.since, let start = countingStart {
            countingStart = max(start, last)
        }

        // A tier read before the plan last changed no longer describes it, nor does one only a
        // pending answer has sent since.
        var settledTier = tier.value
        if let changed = plan.settled.last?.since, let at = tierSeenAt, at < changed { settledTier = nil }

        var rows: [PlanTable.Row]
        if case .rows(let ids)? = plan.value?.identity, let table {
            rows = table.plans.filter { ids.contains($0.id) }
        } else {
            rows = []
        }
        // Where several rows fit and exactly one lists the settled tier, the account is on that
        // one. The identity stays as the answers voted.
        if rows.count > 1, let t = settledTier {
            let listing = rows.filter { $0.tiers?.contains(t) == true }
            if listing.count == 1 { rows = listing }
        }
        var price: PlanTable.Price?
        if rows.count == 1, let only = rows.first {
            if !only.tierDecidesPrice {
                price = only.price
            } else if let t = settledTier, only.tiers?.contains(t) == true {
                price = only.price
            }
        }
        let payers = Set(rows.map(\.payer))
        let choosers = Set(rows.map(\.chosenBy))
        return PlanOnRecord(
            identity: plan.value?.identity, name: plan.value?.name, rows: rows, providerWord: word,
            tier: settledTier, seat: seat.value, price: price,
            payer: payers.count == 1 ? payers.first! : .unknown,
            chosenBy: choosers.count == 1 ? choosers.first! : .unknown,
            firstOwnReading: firstOwn, countingStart: countingStart, pending: pending,
            settled: settled, disputedHours: disputed, accountLimits: account.current ?? [],
            modelStarts: modelStarts, modelPending: models.pending, contested: contested)
    }

    /// One field's settled value and its pending change.
    struct Settling<Value: Equatable> {
        let compatible: (Value, Value) -> Bool
        /// Whether a new value may displace the settled one: an unfamiliar word never displaces
        /// an identified plan, nor cancels a change to one.
        let displaces: (Value, Value) -> Bool
        private(set) var value: Value?
        private var pending: (value: Value, since: Int)?
        /// Each settled change: its first answer and the answer that settled it.
        private(set) var settled: [(since: Int, at: Int)] = []

        init(compatible: @escaping (Value, Value) -> Bool,
             displaces: @escaping (Value, Value) -> Bool = { _, _ in true }) {
            self.compatible = compatible
            self.displaces = displaces
        }

        var pendingSince: Int? { pending?.since }

        mutating func take(_ answer: Value, at: Int) {
            guard let current = value else { value = answer; return }
            if compatible(current, answer) {
                // An answer with the settled value cancels a change.
                pending = nil
                return
            }
            guard displaces(answer, current) else { return }
            if let p = pending, compatible(p.value, answer) {
                if at - p.since >= PlanCheckRules.settleSeconds {
                    value = p.value
                    settled.append((p.since, at))
                    pending = nil
                }
            } else if let p = pending, !displaces(answer, p.value) {
                return
            } else {
                pending = (answer, at)
            }
        }
    }

    /// A set of limits, each gone from or new in every reading for 24 hours settling.
    struct LimitSet {
        private(set) var current: Set<PlanCheckLimit>?
        private var gone: [PlanCheckLimit: Int] = [:]
        private var new: [PlanCheckLimit: Int] = [:]
        private(set) var settled: [(limit: PlanCheckLimit, since: Int, at: Int)] = []

        /// Each limit's open change: since its first reading.
        var pending: [PlanCheckLimit: Int] { gone.merging(new) { min($0, $1) } }

        mutating func observe(_ here: Set<PlanCheckLimit>, firstAt: Int, lastAt: Int) {
            guard var now = current else { current = here; return }
            for limit in now {
                if here.contains(limit) { gone[limit] = nil } else if gone[limit] == nil {
                    gone[limit] = firstAt
                }
            }
            for limit in here where !now.contains(limit) && new[limit] == nil { new[limit] = firstAt }
            for limit in new.keys where !here.contains(limit) { new[limit] = nil }
            // A difference that held in every reading for 24 hours settles, confirmed by the run's
            // first reading where that one is late enough: its last moves on as the run grows.
            let confirmed = { (since: Int) in
                firstAt - since >= PlanCheckRules.settleSeconds ? firstAt : lastAt
            }
            for (limit, since) in gone where lastAt - since >= PlanCheckRules.settleSeconds {
                now.remove(limit)
                gone[limit] = nil
                settled.append((limit, since, confirmed(since)))
            }
            for (limit, since) in new where lastAt - since >= PlanCheckRules.settleSeconds {
                now.insert(limit)
                new[limit] = nil
                settled.append((limit, since, confirmed(since)))
            }
            settled.sort { ($0.since, $0.limit) < ($1.since, $1.limit) }
            current = now
        }
    }

    // MARK: - One answer

    /// The provider's field names for what one source sent.
    static func facts(source: String, fields: ReadingRun.Plan.Fields) -> PlanTable.Match {
        var facts: PlanTable.Match = [:]
        switch source {
        case PlanReading.Source.codexAccount.rawValue, PlanReading.Source.codexRateLimits.rawValue,
             PlanReading.Source.codexWeb.rawValue:
            if let word = fields.word { facts["plan_type"] = .text(word) }
        case PlanReading.Source.claudeCredential.rawValue:
            if let word = fields.word { facts["subscription_type"] = .text(word) }
        case PlanReading.Source.claudeProfile.rawValue:
            if let pro = fields.pro { facts["has_claude_pro"] = .flag(pro) }
            if let max = fields.max { facts["has_claude_max"] = .flag(max) }
            if let tier = fields.tier { facts["rate_limit_tier"] = .text(tier) }
            if let seat = fields.seat { facts["seat_tier"] = .text(seat) }
            if let type = fields.organizationType { facts["organization_type"] = .text(type) }
        default:
            break
        }
        return facts
    }

    /// The provider's own word for an answer, where no row knows it.
    static func label(source: String, fields: ReadingRun.Plan.Fields) -> String? {
        if let word = fields.word { return word }
        if fields.max == true { return "max" }
        if fields.pro == true { return "pro" }
        return fields.organizationType ?? fields.seat
    }

    static func vote(source: String, fields: ReadingRun.Plan.Fields, tool: Tool,
                     table: PlanTable?) -> Vote {
        let facts = facts(source: source, fields: fields)
        let fallback = label(source: source, fields: fields)
        var vote = Vote(name: fields.word)
        guard let table else {
            vote.unfamiliar = fallback
            return vote
        }
        let rows = table.plans.filter { $0.tool == tool.rawValue }
        // A flag sent false rules out every row named by that flag being true.
        vote.excluded = Set(rows.filter { row in
            facts.contains { key, value in
                value == .flag(false) && row.match.contains { $0[key] == .flag(true) }
            }
        }.map(\.id))
        // The values some row names a plan by; any other value is unfamiliar and decides nothing.
        let known = facts.filter { key, value in
            rows.contains { row in row.match.contains { $0[key] == value } }
        }
        guard !known.isEmpty else {
            vote.unfamiliar = fallback
            return vote
        }
        let fits = rows.filter { row in
            row.match.contains { set in set.allSatisfy { facts[$0.key] == $0.value } }
                && known.allSatisfy { key, value in row.match.contains { $0[key] == value } }
        }
        if fits.isEmpty { vote.contradictory = true } else { vote.rows = Set(fits.map(\.id)) }
        return vote
    }
}
