import Foundation
import KvotarCore

/// Synthetic histories for the Plan check window's previews, pictures, tests and the running app's
/// fixture (`KVOTAR_PLAN_CHECK_FIXTURE`). Each reading goes through `RunObservation`, then
/// `ReadingRun.started(with:)` or `extended(with:)` as the run writer would, and the result comes
/// from `PlanCheck.evaluate`: never a hand-made result, so no fixture shows a state the rules don't
/// reach. No real account, credential or database.
public enum PlanCheckFixtures {

    public struct Fixture: Sendable {
        public let name: String
        public let result: PlanCheckResult
        public let context: PlanCheckDisplay.Context
        /// The record the result was worked out from, for the panel another answer would give.
        public var prepared: PlanCheck.Prepared?
        public var panel: PlanCheckPanel { PlanCheckDisplay.panel(result, context: context) }
        /// What a read of this fixture gives the window: the panel and its variants.
        public var variants: PlanCheckVariants? {
            prepared.map { PlanCheckVariants(prepared: $0, result: result, context: context) }
        }
    }

    /// The start of a UTC hour; offsets are seconds after it (2027-01-15).
    public static let base = Date(timeIntervalSince1970: 1_800_000_000)
    static let hour: TimeInterval = 3_600
    static let day: TimeInterval = 86_400
    static let week: TimeInterval = 7 * 86_400
    static let minute: TimeInterval = 60
    static let end = 63 * day
    static let codexKey = AccountKey(rawValue: "codex:synthetic-window")
    static let claudeKey = AccountKey(rawValue: "claude:synthetic-window")

    /// Every name the pictures and the fixture switch know, in the plan's order.
    public static let names = [
        "five-hour-you-pay", "weekly-company-blocked", "monthly-company", "too-early",
        "room-to-spare", "fits", "stopped-with-credits", "weekly-saved-reset", "model",
        "blocked-now", "blocked-credit-limit", "tight-for-you", "schedule", "one-long",
        "model-once", "tight-week", "often-tight", "ran-out-once", "no-pattern", "too-few",
        "older-peak", "older-peak-other-plan", "early-look", "early-look-claude", "early-look-blocked", "early-look-why", "no-table",
        "not-identified", "max-or-ultra", "max",
        "old-not-now", "compare-own-price", "request-amount", "request-shared",
        "claude-max-model", "codex-two-weeks", "company-paid", "nothing-read", "first-days", "reset-question",
        "compare-max", "company-quiet", "codex-over-allowance",
    ]

    public static func all(table: PlanTable?) -> [Fixture] {
        names.compactMap { fixture($0, table: table) }
    }

    // MARK: Readings

    /// One limit: a percent and a reset, seconds after `base`.
    struct L {
        var used: Double?
        var reset: TimeInterval?
        init(_ used: Double?, _ reset: TimeInterval? = nil) {
            self.used = used
            self.reset = reset
        }
    }

    /// The runs one account's readings make, as the writer leaves them.
    final class Recorder {
        let tool: Tool
        let account: AccountKey
        var readings: [(at: TimeInterval, snapshot: QuotaSnapshot)] = []

        init(tool: Tool, account: AccountKey) {
            self.tool = tool
            self.account = account
        }

        func write(_ snapshot: QuotaSnapshot, at: TimeInterval) { readings.append((at, snapshot)) }

        /// In time order, the earlier written first at an equal time.
        func runs() -> [ReadingRun] {
            var runs: [ReadingRun] = []
            let ordered = readings.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }
            for (_, reading) in ordered {
                guard let o = RunObservation(snapshot: reading.snapshot, now: base + reading.at) else { continue }
                if let last = runs.last, last.newRunReason(for: o) == nil {
                    runs[runs.count - 1] = last.extended(with: o)
                } else {
                    var run = ReadingRun.started(with: o)
                    run.id = Int64(runs.count + 1)
                    runs.append(run)
                }
            }
            return runs
        }

        func codex(five: L? = nil, weekly: L? = nil, models: [(String, L)] = [], plan: String? = "plus",
                   flag: Bool? = nil, signals: Set<ReadingProvenance.Signal> = [],
                   balance: Double? = nil, monthly: MonthlyLimit? = nil, saved: SavedResets? = nil,
                   otherPlans: [PlanReading] = [], at: TimeInterval) -> QuotaSnapshot {
            var plans = otherPlans
            if let plan { plans.append(PlanReading(source: .codexAccount, readAt: base + at, word: plan)) }
            let spent = [five?.used, weekly?.used].contains { ($0 ?? 0) >= 100 }
            return QuotaSnapshot(
                tool: .codex, primaryUsedPct: five?.used,
                primaryResetsAt: five?.reset.map { base + $0 },
                primaryWindowSeconds: five == nil ? nil : 18_000,
                secondaryUsedPct: weekly?.used, secondaryResetsAt: weekly?.reset.map { base + $0 },
                secondaryWindowSeconds: weekly == nil ? nil : 604_800,
                rateLimitReached: flag ?? spent,
                additionalRateLimits: models.map { key, l in
                    AdditionalRateLimit(id: key, name: key,
                                        secondary: .init(usedPercent: l.used, resetsAt: l.reset.map { base + $0 },
                                                         windowSeconds: 604_800))
                },
                monthlyLimit: monthly, accountKey: account,
                provenance: ReadingProvenance(plans: plans, reachedSignals: signals, balance: balance,
                                              savedResets: saved))
        }

        func claude(five: L? = L(0), weekly: L? = nil, models: [(String, L)] = [], credential: String? = "pro",
                    organizationType: String? = nil, tier: String? = nil, extra: ExtraUsage? = nil,
                    monthly: MonthlyLimit? = nil, unitsSent: MonthlyUnitsSent? = nil,
                    at: TimeInterval) -> QuotaSnapshot {
            var plans: [PlanReading] = []
            if let tier {
                plans.append(PlanReading(source: .claudeProfile, readAt: base + at, pro: false, max: true,
                                         tier: tier))
            }
            if let organizationType {
                plans.append(PlanReading(source: .claudeProfile, readAt: base + at,
                                         organizationType: organizationType))
            }
            if let credential {
                plans.append(PlanReading(source: .claudeCredential, readAt: base + at, word: credential))
            }
            let spent = [five?.used, weekly?.used].contains { ($0 ?? 0) >= 100 }
            return QuotaSnapshot(
                tool: .claude, primaryUsedPct: five?.used,
                primaryResetsAt: five?.reset.map { base + $0 },
                primaryWindowSeconds: five == nil ? nil : 18_000,
                secondaryUsedPct: weekly?.used, secondaryResetsAt: weekly?.reset.map { base + $0 },
                secondaryWindowSeconds: nil, rateLimitReached: spent, extraUsage: extra,
                additionalRateLimits: models.map { key, l in
                    AdditionalRateLimit(id: key, name: key,
                                        secondary: .init(usedPercent: l.used, resetsAt: l.reset.map { base + $0 },
                                                         windowSeconds: 604_800))
                },
                monthlyLimit: monthly, accountKey: account,
                provenance: ReadingProvenance(plans: plans, monthlyUnitsSent: monthly == nil ? nil : unitsSent))
        }

        /// The weekly deadline in force at `t`: every 7 days from day 3.
        func weeklyReset(_ t: TimeInterval) -> TimeInterval {
            let first = 3 * day
            guard t >= first else { return first }
            return first + week * ((t - first) / week).rounded(.down) + week
        }

        /// A quiet history: a reading every `every` from `from` to `to`.
        func history(from: TimeInterval = 0, to: TimeInterval = end, every: TimeInterval = 4 * hour,
                     plan: String = "plus", organizationType: String? = nil, tier: String? = nil,
                     extra: ExtraUsage? = nil, credits: ((TimeInterval) -> ExtraUsage?)? = nil,
                     weekly: (TimeInterval) -> Double = { _ in 10 },
                     models: (TimeInterval) -> [(String, L)] = { _ in [] },
                     skip: (TimeInterval) -> Bool = { _ in false }) {
            var at = from
            while at <= to {
                defer { at += every }
                if skip(at) { continue }
                let five = L(5, at + 5 * hour)
                let w = L(weekly(at), weeklyReset(at))
                write(tool == .codex
                      ? codex(five: five, weekly: w, models: models(at), plan: plan, at: at)
                      : claude(five: five, weekly: w, models: models(at), credential: plan,
                               organizationType: organizationType, tier: tier, extra: credits?(at) ?? extra, at: at), at: at)
            }
        }

        /// The 5-hour limit full from `at` for `minutes`, then a clear reading.
        func fiveHourStop(at: TimeInterval, minutes: Int, plan: String = "plus") {
            let reset = at + TimeInterval(minutes) * minute
            var t = at
            while t < reset {
                write(codex(five: L(100, reset), weekly: L(10, weeklyReset(t)), plan: plan, at: t), at: t)
                t += 5 * minute
            }
            write(codex(five: L(0, reset + minute + 5 * hour), weekly: L(10, weeklyReset(t)), plan: plan,
                        at: reset + minute), at: reset + minute)
        }

        /// The weekly limit full for the last 30 minutes before `deadline`.
        func weeklyRunOut(before deadline: TimeInterval, plan: String = "plus",
                          organizationType: String? = nil, tier: String? = nil) {
            var t = deadline - 30 * minute
            while t < deadline {
                write(tool == .codex
                      ? codex(five: L(5, t + 5 * hour), weekly: L(100, deadline), plan: plan, at: t)
                      : claude(five: L(5, t + 5 * hour), weekly: L(100, deadline), credential: plan,
                               organizationType: organizationType, tier: tier, at: t), at: t)
                t += 5 * minute
            }
        }

        func evaluate(asOf: TimeInterval = end, table: PlanTable?, state: PlanCheckState = .init(),
                      older: EarlyLook.Older? = nil, windows: [LimitWeeks.WindowSource] = []) -> PlanCheckResult {
            prepare(asOf: asOf, table: table, state: state, older: older, windows: windows).result(state: state)!
        }

        func prepare(asOf: TimeInterval = end, table: PlanTable?, state: PlanCheckState = .init(),
                     older: EarlyLook.Older? = nil, windows: [LimitWeeks.WindowSource] = []) -> PlanCheck.Prepared {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            return PlanCheck.prepare(.init(
                tool: tool, account: account, runs: runs(), table: table, asOf: base + asOf,
                calendar: calendar, state: state, older: older, windows: windows))
        }
    }

    /// The deadlines in the Codex weeks counted back from `end`: week 0 holds day 59.
    /// A personal Claude credit meter at `spent` dollars.
    static func creditsSpent(_ spent: Decimal) -> ExtraUsage {
        ExtraUsage(isEnabled: true, monthlyLimit: 20_000, usedCredits: spent, currency: "USD",
                   managedByOrganization: false, currencyExponent: 2)
    }

    static func deadline(week k: Int) -> TimeInterval { (59 - 7 * TimeInterval(k)) * day }

    /// An older reading at `d` days, its weekly reset at `reset` days.
    static func old(_ d: TimeInterval, _ used: Double = 100, reset: TimeInterval?,
                    source: EarlyLook.Source = .kvotar, noAccount: Bool = false) -> EarlyLook.Older.Reading {
        let at = { (offset: TimeInterval) in Int(base.timeIntervalSince1970 + offset * day) }
        return .init(at: at(d), percent: used, reset: reset.map(at), source: source, noAccount: noAccount)
    }

    /// A plan word of the account on day `d`: what makes an older reading the plan now's.
    static func word(_ d: TimeInterval, _ plan: String) -> EarlyLook.Older.Word {
        .init(at: Int(base.timeIntervalSince1970 + d * day), word: plan)
    }

    static func offset(_ month: Int, _ d: Int) -> TimeInterval {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        return utc.date(from: DateComponents(year: 2027, month: month, day: d))!.timeIntervalSince(base)
    }

    // MARK: The fixtures

    /// `later` reads the same history that many seconds after the fixture's own time; `choices`
    /// are made over the fixture's own state, as the window's synthetic fixture saves them.
    /// `older` replaces the fixture's own older evidence, for tests that add it everywhere.
    public static func fixture(_ name: String, table: PlanTable?, later: TimeInterval = 0,
                               choices: [PlanCheckChoice] = [], older replaced: EarlyLook.Older? = nil) -> Fixture? {
        let codex = Recorder(tool: .codex, account: codexKey)
        let claude = Recorder(tool: .claude, account: claudeKey)
        let email = "ana@example.com"
        func make(_ r: Recorder, asOf: TimeInterval = end, state: PlanCheckState = .init(),
                  older: EarlyLook.Older? = nil, identified: Bool = true,
                  table t: PlanTable?? = nil) -> Fixture {
            let chosen = t ?? table
            let asOf = asOf + later
            let state = choices.reduce(state) { $0.applying($1, at: Int(base.timeIntervalSince1970 + asOf)) }
            let prepared = r.prepare(asOf: asOf, table: chosen, state: state, older: replaced ?? older)
            return Fixture(name: name, result: prepared.result(state: state)!,
                           context: .init(email: identified ? email : nil, identified: identified,
                                          planBadge: nil, table: chosen, now: base + asOf),
                           prepared: prepared)
        }
        let at = Int(base.timeIntervalSince1970 + end)
        switch name {
        case "five-hour-you-pay", "no-table", "old-not-now", "compare-own-price":
            codex.history()
            for d in [44.0, 50, 53, 56] { codex.fiveHourStop(at: d * day + 9 * hour, minutes: 58) }
            if name == "old-not-now" {
                // `Not now` as an older build stored it, active on this conclusion: ignored.
                let first = codex.evaluate(table: table)
                let old = #"{"notNow":{"at":\#(at - 600),"conclusion":"\#(first.conclusion.key)","ended":false,"#
                    + #""stopRunID":\#(first.lineKey.stopRunID ?? 0)}}"#
                return make(codex, state: (try? PlanCheckState.decoded(old)) ?? .init())
            }
            if name == "compare-own-price" {
                return make(codex, state: .init(enteredPrice: .init(amount: "18", currency: "USD",
                                                                    rows: ["codex-plus"], word: "plus",
                                                                    at: at - 600)))
            }
            return make(codex, table: name == "no-table" ? .some(nil) : nil)
        case "not-identified":
            codex.history()
            for d in [44.0, 50, 53, 56] { codex.fiveHourStop(at: d * day + 9 * hour, minutes: 58) }
            return make(codex, state: .init(payer: .init(.company, at: at)), identified: false)
        case "weekly-company-blocked":
            claude.history(plan: "team", organizationType: "claude_team")
            claude.weeklyRunOut(before: deadline(week: 0), plan: "team", organizationType: "claude_team")
            claude.weeklyRunOut(before: deadline(week: 2), plan: "team", organizationType: "claude_team")
            var t = end + hour
            while t <= end + hour + 30 * minute {
                claude.write(claude.claude(five: L(20, end + 5 * hour), weekly: L(100, 66 * day),
                                           credential: "team", organizationType: "claude_team", at: t), at: t)
                t += 5 * minute
            }
            return make(claude, asOf: end + hour + 30 * minute)
        case "monthly-company", "schedule", "request-amount", "request-shared", "request-amount-raised":
            let feb1 = offset(2, 1), mar1 = offset(3, 1), apr1 = offset(4, 1)
            let until = mar1 + 9 * day
            var t: TimeInterval = 0
            let caps: (TimeInterval) -> Double = name == "schedule"
                ? { $0 < feb1 ? 1_000 : $0 < mar1 ? 1_100 : 1_200 }
                : name == "request-amount" ? { _ in 2_000 }
                // The same account after its cap was raised past the amount the request suggested.
                : name == "request-amount-raised" ? { _ in 3_000 }
                : { $0 < feb1 ? 1_000 : $0 < mar1 ? 1_100 : 1_300 }
            while t <= until {
                let reset = t < feb1 ? feb1 : t < mar1 ? mar1 : apr1
                let monthStart = reset == feb1 ? offset(1, 1) : reset == mar1 ? feb1 : mar1
                let cap = caps(t)
                let reach = monthStart + 24 * day
                let used = t >= reach ? cap : cap * 0.9 * min(1, (t - monthStart) / (24 * day))
                let limit = MonthlyLimit(limitAmount: cap, usedAmount: used, remainingPercent: 0,
                                         resetsAt: base + reset)
                codex.write(codex.codex(plan: "business", monthly: limit, at: t), at: t)
                t += 4 * hour
            }
            return make(codex, asOf: until,
                        state: name == "request-shared" ? .init(shared: .init(true, at: at)) : .init())
        case "older-peak-other-plan":
            // The same peak, read under another plan's word: a change is on record.
            codex.history(from: 50 * day, to: 60 * day)
            return make(codex, asOf: 60 * day,
                        older: .init(readings: [old(6, 96, reset: 10)], words: [word(0, "pro")], planNow: "plus"))
        case "too-early", "older-peak", "early-look", "early-look-why":
            // Kvotar's first run on day 50; the older readings before it.
            codex.history(from: 50 * day, to: 60 * day)
            let older: [EarlyLook.Older.Reading]
            switch name {
            case "older-peak":
                older = [old(6, 96, reset: 10)]
            case "early-look":
                older = [old(34, reset: 38), old(41, reset: 45), old(48, reset: 52)]
            case "early-look-why":
                older = [old(34, reset: 38, noAccount: true), old(40, 30, reset: 45, noAccount: true),
                         old(41, reset: 45, source: .codexLog)]
            default:
                older = []
            }
            return make(codex, asOf: 60 * day,
                        older: .init(readings: older, words: [word(0, "plus")], planNow: "plus"))
        case "early-look-claude":
            // The Claude desktop app's readings carry no reset.
            claude.history(from: 50 * day, to: 60 * day, plan: "pro")
            let older = [old(40, reset: nil, source: .claudeApp), old(43, 30, reset: nil, source: .claudeApp),
                         old(47, reset: nil, source: .claudeApp)]
            return make(claude, asOf: 60 * day,
                        older: .init(readings: older, words: [word(0, "pro")], planNow: "pro"))
        case "early-look-blocked":
            // Blocked now, the weekly reset within the day: rule 8 still, with the block box.
            codex.history(from: 50 * day, to: 60 * day)
            var t = 60 * day + 5 * minute
            while t <= 60 * day + 30 * minute {
                codex.write(codex.codex(five: L(20, 61 * day), weekly: L(100, 60 * day + 12 * hour), at: t), at: t)
                t += 5 * minute
            }
            return make(codex, asOf: 60 * day + 30 * minute,
                        older: .init(readings: [old(41, reset: 45), old(48, reset: 52)],
                                     words: [word(0, "plus")], planNow: "plus"))
        case "room-to-spare":
            codex.history()
            return make(codex)
        case "fits":
            codex.history(weekly: { _ in 30 })
            return make(codex)
        case "stopped-with-credits":
            codex.history()
            codex.write(codex.codex(five: L(20, end + 6 * hour), weekly: L(30, 66 * day), flag: true,
                                    signals: [.provider], balance: 5, at: end + hour), at: end + hour)
            return make(codex, asOf: end + hour + minute)
        case "weekly-saved-reset":
            let d = deadline(week: 2)
            let a = d - 3 * day + 2 * hour
            codex.history(weekly: { t in t > a && t < d ? 5 : 10 })
            codex.write(codex.codex(five: L(5, a + 5 * hour), weekly: L(92, d),
                                    saved: SavedResets(count: 3, complete: true), at: a), at: a)
            codex.write(codex.codex(five: L(5, a + 5 * hour), weekly: L(0, d),
                                    saved: SavedResets(count: 2, complete: true), at: a + 2 * minute),
                        at: a + 2 * minute)
            codex.weeklyRunOut(before: deadline(week: 0))
            return make(codex)
        case "model", "model-once", "model-long-name":
            // `model-long-name`: the popover line's longest picture; not in `names`.
            let fullBefore = name == "model-once" ? [deadline(week: 2)] : [deadline(week: 0), deadline(week: 1)]
            let model = name == "model-long-name" ? "GPT-5.3-Codex-Spark" : "Fable"
            codex.history(models: { t in [(model, L(10, codex.weeklyReset(t)))] })
            for d in fullBefore {
                let t = d - hour
                codex.write(codex.codex(five: L(5, t + 5 * hour), weekly: L(10, d),
                                        models: [(model, L(100, d))], at: t), at: t)
            }
            return make(codex)
        case "blocked-now":
            codex.history()
            var t = end + hour
            while t <= end + hour + 30 * minute {
                codex.write(codex.codex(five: L(20, end + 5 * hour), weekly: L(100, 66 * day), at: t), at: t)
                t += 5 * minute
            }
            return make(codex, asOf: end + hour + 30 * minute)
        case "blocked-credit-limit":
            let capped = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 50, currency: "USD",
                                    usedCreditsIsCached: false, managedByOrganization: true,
                                    currencyExponent: 2)
            claude.history(plan: "team", organizationType: "claude_team", extra: capped)
            var t = end + hour
            while t <= end + hour + 30 * minute {
                claude.write(claude.claude(five: L(5, end + 5 * hour), weekly: L(100, 66 * day),
                                           credential: "team", organizationType: "claude_team",
                                           extra: capped, at: t), at: t)
                t += 5 * minute
            }
            return make(claude, asOf: end + hour + 30 * minute,
                        state: .init(payer: .init(.developer, at: at)))
        case "tight-for-you":
            codex.history()
            return make(codex, state: .init(answer: .init(.often, at: at - Int(3 * day))))
        case "one-long":
            codex.history()
            codex.fiveHourStop(at: 50 * day + 9 * hour, minutes: 120)
            return make(codex)
        case "tight-week", "often-tight":
            let deadlines = name == "tight-week" ? [deadline(week: 1)]
                : [deadline(week: 0), deadline(week: 1), deadline(week: 3)]
            codex.history(weekly: { t in deadlines.contains { t > $0 - 3 * day && t < $0 } ? 95 : 10 })
            return make(codex)
        case "ran-out-once":
            let on = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 10, currency: "USD",
                                currencyExponent: 2)
            claude.history(plan: "pro", extra: on)
            let d = deadline(week: 1) + 4 * hour
            var t = d - 30 * minute
            while t < d {
                claude.write(claude.claude(five: L(5, t + 5 * hour), weekly: L(100, d), credential: "pro",
                                           extra: on, at: t), at: t)
                t += 5 * minute
            }
            return make(claude)
        case "no-pattern":
            codex.history()
            codex.fiveHourStop(at: 50 * day + 9 * hour, minutes: 30)
            codex.fiveHourStop(at: 53 * day + 9 * hour, minutes: 30)
            return make(codex)
        case "too-few":
            codex.history(every: 13 * hour)
            return make(codex)
        case "claude-max-model":
            // Max confirmed now; Fable full in two of the last four weeks, once in an older
            // reading under a bare `max`: counted on the plan now, and said so (ruling 13).
            let tier = "default_claude_max_5x"
            let fable = PlanCheckLimit(slot: "secondary", model: "Fable", seconds: 604_800)
            let full = { (t: TimeInterval) in t >= 57 * day && t < 59 * day }
            claude.history(from: 50 * day, plan: "max", tier: tier, weekly: { full($0) ? 60 : 40 },
                           models: { t in [("Fable", L(full(t) ? 100 : 20, claude.weeklyReset(t)))] })
            let older = [EarlyLook.Older.Reading(at: Int(base.timeIntervalSince1970 + 47 * day), percent: 100,
                                                 reset: Int(base.timeIntervalSince1970 + 52 * day), source: .kvotar,
                                                 limit: fable),
                         old(47, 70, reset: 52)]
            return make(claude, older: .init(readings: older, words: [word(30, "max")], planNow: "max"))
        case "codex-two-weeks":
            codex.history(from: 49 * day, weekly: { t in t > 56 * day ? 35 : 20 })
            return make(codex)
        case "company-paid":
            codex.history()
            codex.weeklyRunOut(before: deadline(week: 0))
            codex.weeklyRunOut(before: deadline(week: 2))
            return make(codex, state: .init(payer: .init(.company, at: at)))
        case "nothing-read":
            return make(codex)
        case "first-days":
            claude.history(from: 61 * day, plan: "pro", weekly: { _ in 12 })
            return make(claude)
        case "reset-question":
            // 0 → 84 → 35 → 46 in the newest week, with no saved-reset count.
            codex.history(to: 55 * day)
            let fall = 58 * day + 2 * minute
            for (at, used, reset) in [(56 * day, 10.0, 59 * day), (58 * day, 84, 59 * day),
                                      (fall, 35, fall + 7 * day), (59 * day, 46, fall + 7 * day)] {
                codex.write(codex.codex(five: L(5, at + 5 * hour), weekly: L(used, reset), at: at), at: at)
            }
            return make(codex, asOf: 60 * day)
        case "codex-over-allowance":
            // Ruling 24: read from day 53; 90% on day 54, a refill to 0 on day 55 that keeps the
            // window's deadline, then 30%: at least 120% of one weekly allowance.
            var t = 53 * day
            while t <= 60 * day {
                let used = t < 54 * day ? 0.0 : t < 55 * day ? 90 : t < 56 * day ? 0 : t < 59 * day ? 30 : 5
                let reset = t < 59 * day ? 59 * day : 66 * day
                codex.write(codex.codex(five: L(5, t + 5 * hour), weekly: L(used, reset), at: t), at: t)
                t += 4 * hour
            }
            return make(codex, asOf: 60 * day)
        case "company-quiet":
            // A company pays and no limit gave a reason: only a neutral question.
            codex.history()
            return make(codex, state: .init(payer: .init(.company, at: at)))
        case "compare-max":
            // Max confirmed, 14% weekly and 12% on the 5-hour limit for eight whole weeks; read on
            // day 59.5, while the table's ratios are current, so Compare plans names Pro and Ultra.
            var t: TimeInterval = 0
            while t <= 59.5 * day - hour {
                claude.write(claude.claude(five: L(12, t + 5 * hour), weekly: L(14, claude.weeklyReset(t)),
                                           credential: "max", tier: "default_claude_max_5x", at: t), at: t)
                t += 4 * hour
            }
            return make(claude, asOf: 59.5 * day)
        case "rescues", "rescues-run-out":
            // A saved reset got the weekly limit through weeks 1 to 3 (`rescues`), or weeks 1
            // and 2 with a run-out in week 0 (`rescues-run-out`). Not in `names`.
            let weeks = name == "rescues" ? [1, 2, 3] : [1, 2]
            let starts = weeks.map { deadline(week: $0) - 3 * day + 2 * hour }
            codex.history(weekly: { t in zip(starts, weeks).contains { t > $0.0 && t < deadline(week: $0.1) } ? 5 : 10 })
            for (i, (a, k)) in zip(starts, weeks).enumerated() {
                let d = deadline(week: k)
                codex.write(codex.codex(five: L(5, a + 5 * hour), weekly: L(92, d),
                                        saved: SavedResets(count: 4 - i, complete: true), at: a), at: a)
                codex.write(codex.codex(five: L(5, a + 5 * hour), weekly: L(0, d),
                                        saved: SavedResets(count: 3 - i, complete: true), at: a + 2 * minute),
                            at: a + 2 * minute)
            }
            if name == "rescues-run-out" { codex.weeklyRunOut(before: deadline(week: 0)) }
            return make(codex)
        case "credits-spend":
            // Claude Pro, the weekly limit out in two weeks, $10 of usage credits spent over the
            // four weeks judged: below Max's $80 difference, the evidence credits need. Not in
            // `names`.
            let extra = ExtraUsage(isEnabled: true, monthlyLimit: 20_000, usedCredits: 10, currency: "USD",
                                   managedByOrganization: false, currencyExponent: 2)
            claude.history(plan: "pro", extra: extra, credits: { t in Self.creditsSpent(t < 40 * day ? 0 : 10) })
            for d in [deadline(week: 0), deadline(week: 2)] {
                var t = d - 30 * minute
                while t < d {
                    claude.write(claude.claude(five: L(5, t + 5 * hour), weekly: L(100, d), extra: extra, at: t), at: t)
                    t += 5 * minute
                }
            }
            return make(claude)
        case "max-or-ultra", "max":
            // Max: the profile sends the one tier the plan table confirms.
            let tier = name == "max" ? "default_claude_max_5x" : nil
            claude.history(plan: "max", tier: tier)
            claude.weeklyRunOut(before: deadline(week: 0), plan: "max", tier: tier)
            claude.weeklyRunOut(before: deadline(week: 2), plan: "max", tier: tier)
            return make(claude)
        case "fable-twice":
            // A personal Claude Max, Fable out in 2 of the last 4 weeks, read while the Fable
            // ratio is current. Not in `names`.
            let tier = "default_claude_max_5x"
            let full = { (t: TimeInterval) in
                [deadline(week: 0), deadline(week: 2)].contains { $0 - t > 0 && $0 - t <= day }
            }
            claude.history(to: 59.5 * day, plan: "max", tier: tier, weekly: { _ in 40 },
                           models: { t in [("Fable", L(full(t) ? 100 : 20, claude.weeklyReset(t)))] })
            return make(claude, asOf: 59.5 * day,
                        state: .init(payer: .init(.developer, at: Int(base.timeIntervalSince1970 + 59.5 * day))))
        case "one-window-90":
            // Codex: the only finished windows ended early, the first at 90 %, none full length.
            // Not in `names`.
            for (from, due, stop, top) in [(40 * day, 47 * day, 43 * day, 90.0), (43 * day, 50 * day, 46 * day, 39),
                                           (46 * day, 53 * day, 49 * day, 12), (49 * day, 56 * day, 51 * day + 2 * hour, 5)] {
                var t = from
                let open = top == 5
                while t <= stop - (open ? 0 : 2 * hour) {
                    let used = !open && t >= stop - day ? top : min(top, 10)
                    codex.write(codex.codex(five: L(4, t + 5 * hour), weekly: L(used, due), at: t), at: t)
                    t += 4 * hour
                }
            }
            return make(codex, asOf: 51 * day + 2 * hour,
                        state: .init(payer: .init(.developer, at: Int(base.timeIntervalSince1970 + 51 * day))))
        default:
            return nil
        }
    }
}
