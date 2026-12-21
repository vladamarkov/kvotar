import Foundation
import KvotarCore

// Compare plans (docs/spec/plan-check-v2.md, "Compare plans"): a scale with the current plan at
// 100% of its weekly allowance, named plans where a ratio exists, any custom share, the range's
// weeks of every limit, and a summary from `PlanCheckResult.compare`. Every word is here; the
// sheet only lays it out. Changing the target or the range rewrites nothing else: the heading,
// the suggestion and the request never read it.

/// What the Compare plans sheet is built from: one account's result and the plan table. A panel
/// carries it, so the sheet is always this account's and is rebuilt with each read.
public struct PlanCheckPlans: Sendable, Equatable {
    public let result: PlanCheckResult
    public let table: PlanTable?
    /// The popover badge's plan name, where no table row names the plan.
    let planBadge: String?
    /// `Edit price` or `Enter your price`, where a plan is named; nil otherwise.
    public let priceLink: String?
}

/// One state of the Compare plans sheet, every string written.
public struct PlanCheckCompareSheet: Sendable, Equatable {

    /// A named plan on the scale: where a weekly ratio places it.
    public struct Mark: Sendable, Equatable {
        public let name: String
        /// Its weekly allowance as a share of today's.
        public let percent: Double
        /// Nil: the current plan.
        public let target: PlanComparison.Target?
        /// `$20/mo`, where the developer pays and a list price is known.
        public let price: String?
        public let spoken: String
    }

    public struct RangeOption: Sendable, Equatable {
        /// `4 weeks`: the wide header and the spoken label.
        public let label: String
        /// `4`, beside `Weeks` where the header is narrow.
        public let short: String
        public let range: PlanComparison.Range
    }

    /// One limit in one week: its share of the selected allowance.
    public struct Row: Sendable, Equatable {
        public let period: LimitWeeks.Week
        /// `Week to Dec 9`.
        public let label: String
        /// `84%`, `≥95%`, `>100%`; empty for a gap or a limit not projected.
        public let value: String
        /// The bar's length against the sheet's scale, 0…1; nil with no bar.
        public let fraction: Double?
        public let over: Bool
        public let full: Bool
        /// `Estimated`, `At least`, `Earlier reading`, `Full on your plan`, `No reading`.
        public let notes: [String]
        public let spoken: String
    }

    /// One limit's weeks, on its own dates.
    public struct Limit: Sendable, Equatable {
        public let limit: PlanCheckLimit
        /// `Weekly`, `5-hour`, `Fable weekly`.
        public let name: String
        /// Why a limit has no projection; nil where it has one.
        public let note: String?
        public let rows: [Row]
    }

    public let title: String
    /// The pinned header's title: `Compare plans · Claude Max`.
    public let heading: String
    /// `Claude · Max`.
    public let account: String
    /// The slider: from `minimum` to `maximum`, the selection at `percent`.
    public let percent: Double
    public let minimum: Double
    public let maximum: Double
    /// `75%`.
    public let value: String
    /// `of your current weekly allowance`.
    public let caption: String
    /// `Current plan`, `Pro`, `Custom allowance`.
    public let selected: String
    public let sliderSpoken: String
    public let sliderValueSpoken: String
    public let marks: [Mark]
    /// Beside the selected plan: `$80 less per month`; nil where it can't be compared.
    public let price: String?
    public let ranges: [RangeOption]
    /// `Weeks`, before the short range labels at narrow widths.
    public let rangeShort: String
    /// The scale's own mark for today's plan: `100% · Current`.
    public let currentMark: String
    /// Under the scale where no named plan is marked: `Drag to try a different allowance. Plan
    /// sizes aren’t verified.`
    public let hint: String?
    /// The rows' reference line: `100% of selected allowance`.
    public let lineLabel: String
    public let range: PlanComparison.Range
    public let rangeSpoken: String
    /// The outcome and what could reverse it.
    public let summaryTitle: String
    public let summary: [String]
    /// Pinned with the verdict: what could reverse it, and an estimated ratio; with none, the
    /// summary's first line.
    public let pinned: [String]
    /// The rest of the summary, in the scrolling body: the busiest weeks' figures first.
    public let details: [String]
    /// `Assumes you were on Claude Max the whole time.`
    public let assumes: String?
    /// `Usage on Pro`, `Usage at 75% of your current allowance`.
    public let rowsTitle: String
    public let limits: [Limit]
    /// Where the 100% line stands on the bars' scale, 0…1.
    public let lineAt: Double
    public let foot: [String]
    public let priceLink: String?
    public let done: String
}

extension PlanCheckDisplay {

    public enum Compare {
        public static let title = "Compare plans"
        public static let caption = "of your current weekly allowance"
        public static let sliderSpoken = "Weekly allowance compared with your current plan"
        public static let rangeSpoken = "Completed weeks to compare"
        public static let done = "Done"
        public static let customName = "Custom allowance"
        public static let currentName = "Current plan"
        /// The suggestion's options (credits, waiting for the reset), under the weeks.
        public static let otherOptions = "Other options"
        public static let minimum: Double = 5
    }

    /// The plans the scale names, the current one at 100%: every row of this tool whose weekly
    /// allowance has a current ratio to the plan on record, while that plan is settled.
    static func marks(_ plans: PlanCheckPlans) -> [PlanCheckCompareSheet.Mark] {
        let result = plans.result
        let company = result.payer.value == .company
        let name = planName(plans) ?? "Your plan"
        var marks = [PlanCheckCompareSheet.Mark(name: name, percent: 100, target: nil, price: nil,
                                                spoken: "\(name), current plan")]
        guard let table = plans.table, let current = result.plan.row,
              result.plan.pending == nil, result.plan.contested == nil else { return marks }
        for row in table.plans where row.tool == current.tool && row.id != current.id {
            guard let ratio = table.ratio(from: row.id, to: current.id, limit: "weekly", asOf: result.asOf).value,
                  let rowName = row.name else { continue }
            let percent = 100 / ratio
            let price = company ? nil : row.price.flatMap { p in p.value.map { money($0, currency: p.currency) + "/mo" } }
            marks.append(.init(name: rowName, percent: percent, target: .plan(row.id), price: price,
                               spoken: "\(rowName), \(Int(percent.rounded()))% of your current weekly allowance"))
        }
        return marks.sorted { $0.percent < $1.percent }
    }

    /// The target a slider position stands for: a named plan where one is marked there, the
    /// current plan at 100%, else that share of today's allowance.
    public static func target(at percent: Double, in plans: PlanCheckPlans) -> PlanComparison.Target? {
        let rounded = percent.rounded()
        if let mark = marks(plans).first(where: { abs($0.percent - rounded) < 0.5 }) { return mark.target }
        return .custom(percent: rounded)
    }

    static func planName(_ plans: PlanCheckPlans) -> String? {
        let plan = plans.result.plan
        if let row = plan.row { return row.name ?? plans.planBadge }
        if plan.rows.count > 1 {
            let names = plan.rows.compactMap(\.name)
            return names.isEmpty ? nil : names.joined(separator: " or ")
        }
        if plans.table == nil, let word = plan.providerWord { return word.prefix(1).uppercased() + word.dropFirst() }
        return plans.planBadge
    }

    /// The sheet for one target (nil: the current plan) and range.
    public static func compareSheet(_ plans: PlanCheckPlans, target: PlanComparison.Target?,
                                    range: PlanComparison.Range) -> PlanCheckCompareSheet {
        let result = plans.result
        let tool = toolName(result.tool)
        let marks = marks(plans)
        let currentName = planName(plans)
        // The current plan is compared as 100% of itself: its own reference, never a ratio.
        let effective = target ?? .custom(percent: 100)
        let comparison = result.compare(target: effective, range: range, table: plans.table)
        let mark = marks.first { $0.target == target }
        let percent: Double
        switch effective {
        case .custom(let p): percent = p
        case .plan: percent = mark?.percent ?? 100
        }
        let targetName: String
        let selected: String
        if target == nil {
            targetName = currentName ?? "Your current plan"
            selected = Compare.currentName
        } else if let mark {
            targetName = mark.name
            selected = mark.name
        } else {
            targetName = "This allowance"
            selected = Compare.customName
        }
        let value = "\(percentText(percent))%"
        let price = target == nil ? nil : comparison.priceDifference.map { d -> String in
            let currency = result.plan.price?.currency ?? result.state.enteredPrice?.currency
            if d == 0 { return "Same monthly price" }
            return "\(money(abs(d), currency: currency)) \(d > 0 ? "more" : "less") per month"
        }
        let limits = compareLimits(comparison, plans: plans, targetName: targetName, target: target)
        let shares = comparison.weeks.compactMap { $0.share?.value }
        let domain = max(100, shares.max() ?? 0)
        let scaled = limits.map { limit in
            PlanCheckCompareSheet.Limit(limit: limit.limit, name: limit.name, note: limit.note, rows: limit.rows.map { row in
                .init(period: row.period, label: row.label, value: row.value,
                      fraction: row.fraction.map { min(1, $0 / domain) }, over: row.over, full: row.full,
                      notes: row.notes, spoken: row.spoken)
            })
        }
        let (title, summary, qualifications) = compareSummary(comparison, plans: plans, targetName: targetName,
                                                              target: target)
        let pinned = qualifications.isEmpty ? Array(summary.prefix(1)) : qualifications
        let rowsTitle: String
        switch effective {
        case .plan: rowsTitle = "Usage on \(targetName)"
        case .custom(let p) where target == nil || p == 100: rowsTitle = "Usage on \(currentName ?? "your current plan")"
        case .custom(let p): rowsTitle = "Usage at \(percentText(p))% of your current allowance"
        }
        var foot = ["Each figure is a week’s use set against the selected allowance. Estimates are not readings."]
        foot.append("You change plans in your \(result.tool == .claude ? "Claude" : "ChatGPT") account, not in Kvotar.")
        let maximum = max(200, (marks.map(\.percent).max() ?? 0).rounded(.up))
        return .init(
            title: Compare.title,
            heading: Compare.title + " · " + (currentName.map { "\(tool) \($0)" } ?? tool),
            account: currentName.map { "\(tool) · \($0)" } ?? tool,
            percent: percent, minimum: Compare.minimum, maximum: maximum,
            value: value, caption: Compare.caption, selected: selected,
            sliderSpoken: Compare.sliderSpoken,
            sliderValueSpoken: "\(value) of your current weekly allowance" + (selected == Compare.customName ? "" : ", \(selected)"),
            marks: marks, price: price,
            ranges: PlanComparison.Range.allCases.map { .init(label: "\($0.rawValue) weeks", short: "\($0.rawValue)", range: $0) },
            rangeShort: "Weeks", currentMark: "100% · Current",
            hint: marks.count > 1 ? nil : "Drag to try a different allowance. Plan sizes aren’t verified.",
            lineLabel: "100% of selected allowance",
            range: range, rangeSpoken: Compare.rangeSpoken,
            summaryTitle: title, summary: summary,
            pinned: pinned, details: summary.filter { !pinned.contains($0) },
            assumes: comparison.assumedPlan.flatMap { id in plans.table?.row(id)?.name }
                .map { "Assumes you were on \(tool) \($0) the whole time." },
            rowsTitle: rowsTitle, limits: scaled, lineAt: 100 / domain,
            foot: foot, priceLink: plans.priceLink, done: Compare.done)
    }

    /// `75`, `20`, `33.3`: whole where whole.
    static func percentText(_ p: Double) -> String {
        p == p.rounded() ? "\(Int(p))" : String(format: "%.1f", p)
    }

    /// A share as written: rounded down, but never so that it reads as full or as under when it
    /// isn't: just over is `>100%`; under 1 has one decimal (`0.5%`), under 0.1 is `<0.1%`. A
    /// lower bound under 0.1 keeps the first decimal that isn't zero (`≥0.05%`), so its minimum
    /// is never written as a ceiling.
    static func shareText(_ share: PlanComparison.Share) -> String {
        let v = share.value
        var text: String
        if share.versusTarget == .above, v.rounded(.down) <= 100 { text = ">100%" }
        else if share.versusTarget == .below, v.rounded(.down) >= 100 { text = "<100%" }
        else if v > 0, v < 1 {
            let tenth = (v * 10).rounded(.down) / 10
            if tenth > 0 { text = String(format: "%.1f%%", tenth) }
            else if share.atLeast, let digits = (2...6).first(where: { (v * pow(10, Double($0))).rounded(.down) > 0 }) {
                let scale = pow(10, Double(digits))
                text = String(format: "%.\(digits)f%%", (v * scale).rounded(.down) / scale)
            } else { text = "<0.1%" }
        }
        else { text = "\(floorPercent(v))%" }
        // A bound written as a bound already (`<0.1%`, `>100%`) takes no second sign.
        return share.atLeast && !text.hasPrefix("<") && !text.hasPrefix(">") ? "≥" + text : text
    }

    static func limitTitle(_ limit: PlanCheckLimit) -> String {
        let name = limitName(limit)
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// Every limit on record, its range's weeks newest first, each on its own dates.
    static func compareLimits(_ c: PlanComparison.Result, plans: PlanCheckPlans, targetName: String,
                              target: PlanComparison.Target?) -> [PlanCheckCompareSheet.Limit] {
        var order: [PlanCheckLimit] = []
        for w in c.weeks where !order.contains(w.limit) { order.append(w.limit) }
        // The account's weekly limit first, then its 5-hour limit, then each model.
        func rank(_ l: PlanCheckLimit) -> Int { l.isAccount ? (l.isWeekly ? 0 : l.isFiveHour ? 1 : 2) : 3 }
        order = order.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
        return order.map { limit in
            let name = limitTitle(limit)
            let weeks = c.weeks.filter { $0.limit == limit }
            let projected = weeks.contains(where: \.projected)
            var note: String?
            let absent = c.unknowns.contains { u in
                if case .absentLimit(let name, _) = u { return name == limit.tableName } else { return false }
            }
            if !projected {
                if absent, let line = c.unknowns.lazy.compactMap({ u -> String? in
                    guard case .absentLimit(let name, let condition) = u, name == limit.tableName else { return nil }
                    return unknownLine(.absentLimit(limit: name, condition: condition), c: c, targetName: targetName,
                                       outcomeHasNoFigures: false)
                }).first {
                    note = line
                } else if let model = limit.model {
                    note = "No published figure says how much \(model) use \(targetName) includes, so these weeks aren’t projected. A custom allowance applies to it."
                } else {
                    note = "Kvotar has no published ratio for \(targetName)’s \(limitName(limit)) limit, so these weeks aren’t projected."
                }
            }
            let rows = weeks.map { w -> PlanCheckCompareSheet.Row in
                let label = "Week to \(Fmt.monthDay(Date(timeIntervalSince1970: TimeInterval(w.period.end - 1))))"
                var notes: [String] = []
                guard let share = w.share else {
                    let why = w.projected ? "No reading" : "Not projected"
                    if w.projected { notes.append(why) }
                    return .init(period: w.period, label: label, value: "", fraction: nil, over: false, full: false,
                                 notes: notes, spoken: "\(label): \(why.lowercased()).")
                }
                let text = shareText(share)
                if share.assumed { notes.append("Earlier reading") }
                if share.estimated && !share.assumed { notes.append("Estimated") }
                // "≥" in the figure says it is a minimum; no "At least" beside it.
                if w.capped { notes.append("Full on your plan") }
                // A Codex window that ended early under pressure proves no saved reset (ruling 23c).
                else if w.rescued { notes.append(w.period.endedEarly ? "Reset early" : "Saved reset used") }
                let over = share.versusTarget == .above
                let full = share.versusTarget == .equal && !share.atLeast
                var spoken = ["\(label): \(share.atLeast ? "at least " + text.dropFirst() : text)"]
                if over { spoken.append("over the allowance") } else if full { spoken.append("exactly full") }
                spoken += notes.map { $0.lowercased() }
                return .init(period: w.period, label: label, value: text, fraction: share.value, over: over,
                             full: full, notes: notes, spoken: spoken.joined(separator: ", ") + ".")
            }
            return .init(limit: limit, name: name, note: note, rows: rows)
        }
    }

    /// The outcome table of the spec, then every unknown that could reverse it; and those
    /// qualifications apart, with an estimated ratio, to be pinned with the verdict. The price
    /// difference is the selection's own line, never said again here.
    static func compareSummary(_ c: PlanComparison.Result, plans: PlanCheckPlans, targetName: String,
                               target: PlanComparison.Target?) -> (String, [String], [String]) {
        let n = c.range.rawValue
        func when(_ w: PlanComparison.Week) -> String {
            "the week to \(Fmt.monthDay(Date(timeIntervalSince1970: TimeInterval(w.period.end - 1))))"
        }
        func share(_ w: PlanComparison.Week) -> String { w.share.map(shareText) ?? "" }
        var lines: [String] = []
        let title: String
        switch c.outcome {
        case .tooSmall(let limit, let weeks, let worst):
            // The current plan selected: say which of its limits was too small.
            title = target == nil
                ? "Your \(limitName(limit)) limit is too small on \(planName(plans) ?? "your current plan")."
                : "\(targetName) looks too small."
            let counted = Set(c.weeks.filter { $0.limit == limit && $0.share != nil }.map(\.period)).count
            lines.append("Your \(limitName(limit)) use would have been over it in \(weeks) of \(counted) \(counted == 1 ? "week" : "weeks"). The busiest was \(when(worst)), at \(share(worst)).")
        case .full(let limit, let worst):
            title = "Your busiest week would use the full allowance."
            lines.append("Your \(limitName(limit)) use in \(when(worst)) would fill it exactly, with no room to spare.")
        case .fits(let busiest):
            title = c.fitsEveryLimit ? "\(targetName) would fit every limit in these weeks." : "Your weekly use would fit."
            if let busiest {
                lines.append("Your busiest week, \(when(busiest)), would use about \(share(busiest)) of the \(limitName(busiest.limit)) allowance.")
                lines += otherLimits(c, besides: busiest.limit)
            }
        case .demandUnknown(let minimum):
            title = "Kvotar can’t tell whether this would be enough."
            if let minimum {
                lines.append("Your busiest week, \(when(minimum)), used at least \(share(minimum).replacingOccurrences(of: "≥", with: "")) of the \(limitName(minimum.limit)) allowance. Use beyond what was recorded isn’t known.")
            }
        case .oversized(let busiest):
            title = "\(targetName) looks larger than you need."
            lines.append("Even your busiest week, \(when(busiest)), would use about \(share(busiest)) of it. Your current plan already covered every week shown.")
            lines += otherLimits(c, besides: busiest.limit)
        case .noUsablePeriods:
            title = "No week in the last \(n) has a reading to compare."
            lines.append("Kvotar compares plans from completed weeks with readings, and none of these has one yet.")
        }
        var qualifications: [String] = []
        if case .plan(let id) = target, let line = ratioLine(plans, to: id, name: targetName) {
            lines.append(line)
            if line.hasPrefix("Estimated:") { qualifications.append(line) }
        }
        let outcomeHasNoFigures: Bool = { if case .noUsablePeriods = c.outcome { return true } else { return false } }()
        // Only what could reverse the outcome (ruling 18): "too small" rests on a recorded
        // minimum, which caps, partial coverage, gaps or more possible use can't lower, nor a
        // price or a model's charges; the rows keep their notes.
        let tooSmall: Bool = { if case .tooSmall = c.outcome { return true } else { return false } }()
        let gaps = c.unknowns.compactMap { u -> PlanCheckLimit? in if case .gaps(let l, _) = u { l } else { nil } }
        let gapLine = gapsLine(c, limits: gaps)
        var saidGaps = false
        for unknown in c.unknowns {
            if tooSmall, !reversesTooSmall(unknown) { continue }
            if case .gaps = unknown, let gapLine {
                if !saidGaps, !outcomeHasNoFigures {
                    lines.append(gapLine)
                    qualifications.append(gapLine)
                }
                saidGaps = true
                continue
            }
            if let line = unknownLine(unknown, c: c, targetName: targetName, outcomeHasNoFigures: outcomeHasNoFigures) {
                lines.append(line)
                qualifications.append(line)
            }
        }
        return (title, lines, qualifications)
    }

    /// Whether an unknown could turn "too small" into enough: only an unsettled plan, or a
    /// ratio that is no longer usable.
    static func reversesTooSmall(_ u: PlanComparison.Unknown) -> Bool {
        switch u {
        case .planChanging: return true
        default: return false
        }
    }

    /// The gaps in one line where every projected limit misses the same weeks (`2 of the 8 weeks
    /// have no reading.`); nil where they differ, a limit without gaps included, and each limit
    /// with gaps says its own.
    static func gapsLine(_ c: PlanComparison.Result, limits: [PlanCheckLimit]) -> String? {
        guard !limits.isEmpty else { return nil }
        var projected: [PlanCheckLimit] = []
        for w in c.weeks where w.projected && !projected.contains(w.limit) { projected.append(w.limit) }
        let sets = projected.map { l in Set(c.weeks.filter { $0.limit == l && $0.share == nil }.map(\.period)) }
        guard Set(sets).count == 1, let k = sets.first?.count else { return nil }
        return "\(k) of the \(c.range.rawValue) weeks \(k == 1 ? "has" : "have") no reading."
    }

    /// The busiest week of each other projected limit: `On the 5-hour limit, your busiest week
    /// would use about 60%.`
    static func otherLimits(_ c: PlanComparison.Result, besides limit: PlanCheckLimit) -> [String] {
        var seen: [PlanCheckLimit] = []
        for w in c.weeks where w.limit != limit && w.share != nil && !seen.contains(w.limit) { seen.append(w.limit) }
        return seen.compactMap { other in
            guard let top = c.weeks.filter({ $0.limit == other && $0.share?.assumed == false })
                .max(by: { ($0.share?.value ?? 0) < ($1.share?.value ?? 0) }), let s = top.share else { return nil }
            return "On the \(limitName(other)) limit, your busiest week would use \(s.atLeast ? "at least" : "about") \(shareText(s).replacingOccurrences(of: "≥", with: "")) of it."
        }
    }

    /// The multiplier in plain words: `Pro has a fifth of Max’s weekly allowance.`
    static func ratioLine(_ plans: PlanCheckPlans, to id: String, name: String) -> String? {
        guard let table = plans.table, let current = plans.result.plan.row,
              let currentName = current.name else { return nil }
        var parts: [String] = []
        var derived = false
        for limit in ["weekly", "five_hour"] {
            guard case .value(let r, let basis) = table.ratio(from: id, to: current.id, limit: limit,
                                                             asOf: plans.result.asOf) else { continue }
            if basis == .derived { derived = true }
            let word = limit == "weekly" ? "weekly" : "5-hour"
            parts.append("\(fraction(1 / r)) \(currentName)’s \(word) allowance")
        }
        // A model's own ratio, for a model on record (ruling 28 e): always an estimate.
        for model in plans.result.weeklyHistory.limits.compactMap({ $0.limit.isWeekly ? $0.limit.model : nil }) {
            guard case .value(let r, _) = table.modelRatio(current: current.id, target: id, model: model,
                                                           asOf: plans.result.asOf) else { continue }
            derived = true
            parts.append("\(fraction(r)) \(currentName)’s \(model) weekly allowance")
        }
        guard !parts.isEmpty else { return nil }
        let said = "\(name) has about \(parts.joined(separator: " and "))"
        return derived ? "Estimated: \(said), worked out from two published figures."
            : "\(said), as the provider states."
    }

    /// `a fifth of`, `half of`, `twice`, `10 times`.
    static func fraction(_ x: Double) -> String {
        let names: [Double: String] = [0.5: "half of", 0.25: "a quarter of", 0.2: "a fifth of", 0.1: "a tenth of",
                                       2: "twice", 3: "three times", 4: "four times", 5: "five times",
                                       10: "10 times"]
        if let hit = names.first(where: { abs($0.key - x) < 1e-6 }) { return hit.value }
        return x < 1 ? "\(percentText((x * 100 * 10).rounded() / 10))% of" : "\(percentText((x * 10).rounded() / 10)) times"
    }

    static func tableLimitName(_ name: String) -> String { name == "five_hour" ? "5-hour" : name }

    /// One unknown that could change the outcome, in plain words; nil where the summary or the
    /// rows already say it.
    static func unknownLine(_ u: PlanComparison.Unknown, c: PlanComparison.Result, targetName: String,
                            outcomeHasNoFigures: Bool) -> String? {
        func weeks(_ k: Int) -> String { k == 1 ? "1 week" : "\(k) weeks" }
        switch u {
        case .noRatio(let limit, let why):
            let name = tableLimitName(limit)
            switch why {
            case .missing: return "No published ratio gives \(targetName)’s \(name) allowance, so that limit can’t be compared."
            case .stale: return "The published figure for \(targetName)’s \(name) allowance is too old to use."
            case .conflicting: return "Published figures for \(targetName)’s \(name) allowance disagree, so that limit can’t be compared."
            }
        case .estimatedRatio:
            return nil
        case .absentLimit(let limit, let condition):
            let when = condition == "verified_account" ? " for a verified account" : ""
            return "\(targetName) has no \(tableLimitName(limit)) limit\(when)."
        case .creditOnlyModel(let model):
            return "On \(targetName), \(model) is paid with credits, so what it would cost isn’t known."
        case .modelLimit(let model):
            return "\(model) has its own limit, and no published figure says how much \(targetName) includes."
        case .notRead(let limit):
            return "Kvotar has no reading of your \(tableLimitName(limit)) limit, so it can’t be compared."
        case .gaps(let limit, let k):
            let n = c.weeks.filter { $0.limit == limit }.count
            return outcomeHasNoFigures ? nil : "Your \(limitName(limit)) limit has no reading in \(k) of its \(n) weeks."
        case .capped(let k):
            return "In \(weeks(k)) a limit was full on your plan, so use beyond it isn’t known."
        case .rescued(let k):
            // A Codex window that ended early under pressure proves no saved reset (ruling 23c).
            let ended = Set(c.weeks.filter { $0.rescued && !$0.capped && $0.period.endedEarly }.map(\.period)).count
            if ended == k {
                return "In \(weeks(k)) the weekly window was reset early, so how much more you’d have used isn’t known."
            } else if ended > 0 {
                return "In \(weeks(k)) a reset kept the limit open or ended the window early, so how much more you’d have used isn’t known."
            }
            return "In \(weeks(k)) a saved reset kept the limit open, so how much more you’d have used isn’t known."
        case .notWatched(let limit, let k):
            return "Your \(limitName(limit)) limit wasn’t watched throughout \(k) of the \(c.range.rawValue) weeks, so Kvotar can’t tell whether your current plan was enough on it."
        case .openWeekRescued(let limit):
            return "This week a saved reset already refilled your \(limitName(limit)) limit."
        case .openWeekExceeded(let limit):
            return "This week your use across resets has already gone past your \(limitName(limit)) allowance."
        case .weakCoverage(let k):
            return "\(weeks(k)) \(k == 1 ? "was" : "were") only partly watched, so \(k == 1 ? "its figure is" : "their figures are") a minimum."
        case .upperBoundUnknown(let k):
            return "For \(weeks(k)), Kvotar can’t rule out more use than it recorded."
        case .assumedPlan(let k):
            return "\(weeks(k)) \(k == 1 ? "comes" : "come") from earlier readings whose plan isn’t certain, assuming your allowance was the same then."
        case .openWeek(let limit):
            // A hit this week, not the reading now: a reset may have refilled it since.
            return "Your \(limitName(limit)) limit already reached 100% this week."
        case .priceNotComparable:
            return "The prices can’t be compared: the currency, billing period or payer differs, or a price isn’t known."
        case .currentExceeded(let k):
            return "In \(weeks(k)), your use across resets went past your current allowance."
        case .openWeekNearlyFull(let limit, let p, let acrossResets):
            // The highest reading or the use across a reset, never where the meter stands now.
            return acrossResets
                ? "This week your use across resets has already reached at least \(floorPercent(p))% of your \(limitName(limit)) allowance."
                : "This week your \(limitName(limit)) limit already reached \(floorPercent(p))%."
        case .disruptionReported:
            return "You said limits often disrupted your work."
        case .planChanging:
            return "Your plan may have changed, so Kvotar uses no ratio and no price until it’s confirmed."
        }
    }
}
