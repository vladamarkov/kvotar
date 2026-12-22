import Foundation

/// The monthly limit and the usage credits, from the runs (docs/spec/stops-and-plan-check.md,
/// rules 2 and 9, "The amount", "Credit spend changes the advice"). Pure.
///
/// - **A month is named by the reset read with it,** and began one calendar month before it, as
///   `MonthlyLimit.cycleStart()` says. Resets are rounded to the minute first, as one can come a
///   second late. One reach per month, the first, from the stored `spent` mark.
/// - **In a row:** the later reset is one calendar month after the earlier, give or take a day.
///   **This month or last:** the time of asking is before the later reset plus one calendar month.
/// - **A schedule:** two rises of the limit by the same amount; with more than two, the gaps must
///   also match within a day, or each be one calendar month.
/// - **Last month's credit spend is always unknown:** nothing the provider sends proves a month's
///   end, so there is no field for it.
public struct MonthlyRecord: Sendable, Equatable {

    public struct Month: Sendable, Equatable {
        /// Unix seconds: the reset read with it, rounded to the minute.
        public let reset: Int
        /// One calendar month before the reset.
        public let start: Int
        /// The first reading in which the limit was reached.
        public let reachedAt: Int?
        /// Claude's reset is worked out by the adapter, not sent: an assumption.
        public let resetAssumed: Bool
    }

    /// The limit rose between two readings.
    public struct Rise: Sendable, Equatable {
        public let at: Int
        public let from: Double
        public let to: Double
        public var by: Double { to - from }
        /// The units both readings sent as sent, where they are the same; nil otherwise (and on
        /// Codex, whose monthly limit is in credits).
        public var currency: String? = nil
        public var exponent: Int? = nil
    }

    /// What an amount rests on: the month, the reading and the days.
    public struct Basis: Sendable, Equatable {
        public let monthReset: Int
        /// The reading the pace is taken at: the first reach, else the latest reading.
        public let readingAt: Int
        /// In major units, or credits.
        public let used: Double
        public let elapsedDays: Double
        public let daysInMonth: Double
        public let pace: Double
    }

    public struct Amount: Sendable, Equatable {
        /// Rounded up: to the next 50 below 300, to the next 100 from there.
        public let value: Double
        /// Nil: Codex's credits.
        public let currency: String?
        public let currentLimit: Double
        public let basis: Basis
    }

    public enum NoAmount: String, Sendable, Equatable {
        case shared, onSchedule, unitsNotSent, growthNotSeen, notAboveLimit, noMonths
    }

    /// A live credit figure: exact decimal text in major units, with its currency and time.
    public struct CreditFigure: Sendable, Equatable {
        public let amount: Decimal
        public let currency: String
        public let at: Int
    }

    /// Every month a reading named, oldest first.
    public let months: [Month]
    /// The latest two months in a row in which the limit was reached, the later one this month or
    /// last.
    public let inARow: [Month]?
    public let rises: [Rise]
    public let onSchedule: Bool
    public let amount: Amount?
    /// Why there is no amount, when the limit was reached in two months in a row.
    public let noAmount: NoAmount?
    /// This month's credit spend: a live figure at most 10 minutes old, with a currency, and
    /// explicitly not the organization's.
    public let creditsThisMonth: CreditFigure?
    /// Earlier live figures charged to this account, the last of each UTC day: dated facts only.
    public let creditFigures: [CreditFigure]
    /// Unix seconds: each live figure charged to this account that rose above the one before it
    /// in its currency, compared as read, before any figure is dropped for its day.
    public let creditRises: [Int]
    /// Every live figure charged to this account, as read and in time order: what spending over a
    /// stretch is cut from, before any figure is dropped for its day.
    public let creditReadings: [CreditFigure]

    /// Months reached, oldest first.
    public var reached: [Month] { months.filter { $0.reachedAt != nil } }

    /// The credits charged to this account between `start` and `end`, in `currency`, cut from the
    /// timestamped readings: from the last reading at or before `start` to the last at or before
    /// `end`. The readings must cover that stretch: the first at most a day before `start`, the
    /// last at most a day before `end`, and no two more than two days apart. A figure below the one
    /// before it began a new month: its whole amount counts. Nil where the readings don't cover
    /// it, or where a change falls between a reading before a bound and one after it, so it can't
    /// be placed inside or outside.
    public func creditSpend(from start: Int, to end: Int, currency: String) -> Decimal? {
        let day = 86_400
        let all = creditReadings.filter { $0.currency == currency }
        guard let base = all.lastIndex(where: { $0.at <= start }), start - all[base].at <= day,
              let last = all.lastIndex(where: { $0.at <= end }), end - all[last].at <= day else { return nil }
        for (bound, i) in [(start, base), (end, last)] where all[i].at < bound && i + 1 < all.count {
            guard all[i + 1].amount == all[i].amount else { return nil }
        }
        var spent = Decimal(0)
        for (a, b) in zip(all[base...last], all[base...last].dropFirst()) {
            guard b.at - a.at <= 2 * day else { return nil }
            spent += b.amount >= a.amount ? b.amount - a.amount : b.amount
        }
        return spent
    }

    // MARK: - Reading

    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    static func addingMonths(_ months: Int, to time: Int) -> Int {
        let date = Date(timeIntervalSince1970: TimeInterval(time))
        return Int(utc.date(byAdding: .month, value: months, to: date)!.timeIntervalSince1970)
    }

    static func roundedToMinute(_ time: Int) -> Int { Int((Double(time) / 60).rounded()) * 60 }

    /// One monthly reading: an end of a run.
    struct Reading {
        let at: Int
        let used: Double?
        let cap: Double?
        let reset: Int?
        let spent: Bool
        let units: ReadingRun.MonthlyUnitsEnd?
        let isFirst: Bool
        /// The percent as read.
        var percent: Double? = nil
    }

    /// The monthly readings of `runs`, both ends of each. No plan is asked here: a caller that
    /// reads one plan passes that plan's runs.
    static func readings(of runs: [ReadingRun]) -> [Reading] {
        var readings: [Reading] = []
        for run in runs {
            guard let limit = run.limits.first(where: { $0.slot == "monthly" && !$0.isModel })
            else { continue }
            let firstUnits = run.monthlyUnitsFirst.flatMap { $0.at == run.firstAt ? $0 : nil }
            let lastUnits = run.monthlyUnitsLast.flatMap { $0.at == run.lastAt ? $0 : nil }
            readings.append(Reading(at: run.firstAt, used: run.monthlyUsedFirst, cap: run.monthlyCap,
                                    reset: limit.first.reset, spent: limit.spent,
                                    units: firstUnits, isFirst: true, percent: limit.first.percent))
            if run.lastAt != run.firstAt {
                readings.append(Reading(at: run.lastAt, used: run.monthlyUsedLast,
                                        cap: run.monthlyCap, reset: limit.last.reset,
                                        spent: limit.spent, units: lastUnits, isFirst: false,
                                        percent: limit.last.percent))
            }
        }
        return readings
    }

    /// The readings of each month, by the reset read with them, rounded to the minute.
    static func byMonth(_ readings: [Reading]) -> [Int: [Reading]] {
        var byReset: [Int: [Reading]] = [:]
        for reading in readings {
            guard let reset = reading.reset else { continue }
            byReset[roundedToMinute(reset), default: []].append(reading)
        }
        return byReset
    }

    public static func read(runs: [ReadingRun], record: PlanOnRecord, tool: Tool, asOf: Date,
                            shared: Bool) -> MonthlyRecord {
        let now = Int(asOf.timeIntervalSince1970)
        let counted = runs.filter { $0.firstAt <= now && record.counts($0.firstAt) }
        let readings = Self.readings(of: counted)
        // Months, by the reset read with them.
        let byReset = byMonth(readings)
        let months = byReset.keys.sorted().map { reset in
            Month(reset: reset, start: addingMonths(-1, to: reset),
                  reachedAt: byReset[reset]?.first { $0.spent }?.at,
                  resetAssumed: tool == .claude)
        }

        // Two months in a row, the later this month or last.
        let reached = months.filter { $0.reachedAt != nil }
        var inARow: [Month]?
        for (earlier, later) in zip(reached, reached.dropFirst()).reversed() {
            let expected = addingMonths(1, to: earlier.reset)
            guard abs(later.reset - expected) <= PlanCheckRules.monthToleranceSeconds else { continue }
            if now < addingMonths(1, to: later.reset) { inARow = [earlier, later] }
            break
        }

        // Rises of the limit, and whether they keep a schedule.
        var rises: [Rise] = []
        for (a, b) in zip(readings, readings.dropFirst()) {
            if let from = a.cap, let to = b.cap, to > from {
                let same = a.units?.currency != nil && a.units?.exponent != nil
                    && a.units?.currency == b.units?.currency && a.units?.exponent == b.units?.exponent
                rises.append(Rise(at: b.at, from: from, to: to, currency: same ? a.units?.currency : nil,
                                  exponent: same ? a.units?.exponent : nil))
            }
        }
        let onSchedule = schedule(rises)

        // The amount, for two months in a row.
        var amount: Amount?
        var noAmount: NoAmount?
        if let pair = inARow {
            (amount, noAmount) = Self.amount(months: pair, readings: readings, byReset: byReset,
                                             tool: tool, shared: shared, onSchedule: onSchedule)
        }

        // Credits: live figures charged to this account. Rises are found on the figures as read;
        // only then is each day reduced to its last.
        var observed: [CreditFigure] = []
        for run in counted where run.creditsManagedByOrganization == false {
            guard let currency = run.creditsCurrency else { continue }
            for (text, at) in [(run.creditsFirst, run.creditsFirstAt), (run.creditsLast, run.creditsLastAt)] {
                guard let text, let at,
                      let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
                else { continue }
                observed.append(CreditFigure(amount: value, currency: currency, at: at))
            }
        }
        observed.sort { $0.at < $1.at }
        var lastIn: [String: Decimal] = [:]
        var creditRises: [Int] = []
        for figure in observed {
            if let before = lastIn[figure.currency], figure.amount > before { creditRises.append(figure.at) }
            lastIn[figure.currency] = figure.amount
        }
        var figures: [CreditFigure] = []
        for figure in observed {
            if let last = figures.last, last.at / 86_400 == figure.at / 86_400 {
                figures[figures.count - 1] = figure
            } else {
                figures.append(figure)
            }
        }
        let live = figures.last.flatMap { figure -> CreditFigure? in
            let age = now - figure.at
            return age >= 0 && age <= PlanCheckRules.liveCreditSeconds ? figure : nil
        }
        return MonthlyRecord(months: months, inARow: inARow, rises: rises, onSchedule: onSchedule,
                             amount: amount, noAmount: noAmount, creditsThisMonth: live,
                             creditFigures: figures, creditRises: creditRises, creditReadings: observed)
    }

    /// Two rises by the same amount; with more than two, the gaps also match within a day, or
    /// each is one calendar month.
    static func schedule(_ rises: [Rise]) -> Bool {
        guard rises.count >= 2, let by = rises.first?.by,
              rises.allSatisfy({ abs($0.by - by) < 1e-9 }) else { return false }
        guard rises.count > 2 else { return true }
        let gaps = zip(rises, rises.dropFirst()).map { $1.at - $0.at }
        let tolerance = PlanCheckRules.monthToleranceSeconds
        let even = gaps.allSatisfy { abs($0 - gaps[0]) <= tolerance }
        let monthly = zip(rises, rises.dropFirst()).allSatisfy { a, b in
            abs(b.at - addingMonths(1, to: a.at)) <= tolerance
        }
        return even || monthly
    }

    /// The pace of each month up to its first reach, else its latest reading, times its days; the
    /// higher of the two. Every figure used needs its own units as sent (Claude), all alike.
    static func amount(months: [Month], readings: [Reading], byReset: [Int: [Reading]], tool: Tool,
                       shared: Bool, onSchedule: Bool) -> (Amount?, NoAmount?) {
        if shared { return (nil, .shared) }
        if onSchedule { return (nil, .onSchedule) }
        guard let latest = readings.last, let latestCap = latest.cap else { return (nil, .noMonths) }

        var units: [(String, Int)] = []
        func major(_ value: Double, _ reading: Reading) -> Double? {
            guard tool == .claude else { return value }
            guard let currency = reading.units?.currency, let exponent = reading.units?.exponent,
                  exponent >= 0, exponent <= 6 else { return nil }
            units.append((currency, exponent))
            return value / pow(10, Double(exponent))
        }

        var best: Basis?
        for month in months {
            let inMonth = byReset[month.reset] ?? []
            guard let reading = inMonth.first(where: \.spent) ?? inMonth.last,
                  let usedRaw = reading.used else { continue }
            guard let used = major(usedRaw, reading) else { return (nil, .unitsNotSent) }
            let elapsed = Double(reading.at - month.start) / 86_400
            let days = Double(month.reset - month.start) / 86_400
            guard elapsed > 0, days > 0 else { continue }
            let pace = used / elapsed * days
            if best == nil || pace > best!.pace {
                best = Basis(monthReset: month.reset, readingAt: reading.at, used: used,
                             elapsedDays: elapsed, daysInMonth: days, pace: pace)
            }
        }
        guard let basis = best else { return (nil, .noMonths) }
        guard let current = major(latestCap, latest) else { return (nil, .unitsNotSent) }
        if let first = units.first, units.contains(where: { $0 != first }) {
            return (nil, .unitsNotSent)
        }

        // Use seen growing on two separate days of the month the amount rests on, up to the
        // reading it rests on. On Claude each rise needs, at both ends, the units the amount is
        // worked out in.
        let inMonth = byReset[basis.monthReset] ?? []
        var days = Set<Int>()
        for (a, b) in zip(inMonth, inMonth.dropFirst()) where b.at <= basis.readingAt {
            guard let x = a.used, let y = b.used, y > x else { continue }
            if tool == .claude {
                guard let u = a.units, let v = b.units, let unit = units.first,
                      u.currency == unit.0, u.exponent == unit.1,
                      v.currency == unit.0, v.exponent == unit.1 else { continue }
            }
            days.insert(b.at / 86_400)
        }
        guard days.count >= 2 else { return (nil, .growthNotSeen) }

        let value = rounded(basis.pace)
        guard value > current else { return (nil, .notAboveLimit) }
        return (Amount(value: value, currency: tool == .claude ? units.first?.0 : nil,
                       currentLimit: current, basis: basis), nil)
    }

    /// Up to the next 50 below 300, and to the next 100 from there.
    static func rounded(_ value: Double) -> Double {
        let fifty = (value / 50).rounded(.up) * 50
        return fifty > 300 ? (value / 100).rounded(.up) * 100 : fifty
    }
}
