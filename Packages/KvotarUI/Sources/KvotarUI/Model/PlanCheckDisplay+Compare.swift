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
        /// `Week to Dec 9`; a Codex window whose end day another row shares, by its range:
        /// `Dec 15 – Dec 19, 2:10 PM`. The same words in the spoken row and the verdict.
        public let label: String
        /// `84%`, `≥95%`, `>100%`; empty for a gap or a limit not projected.
        public let value: String
        /// The recorded use's length on the sheet's one fixed rail, 0…1: it never moves with the
        /// target. Nil with no bar (a gap, a limit not projected).
        public let fill: Double?
        /// The selected allowance's length on the same rail, 0…1: it moves with the target. Use
        /// past it is drawn red.
        public let track: Double?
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
    /// sizes aren’t verified.`, or, beside the neighbouring plans' labels, that their usage isn't
    /// known.
    public let hint: String?
    /// Under the slider's ends, plain labels of the neighbouring plans no ratio places on the
    /// scale: `Smaller: Plus · $20/mo`, `Larger: Pro 200 · $200/mo` (no price when a company
    /// pays). Not selectable, no position.
    public let smallerEnd: String?
    public let largerEnd: String?
    /// The bars' key: `Your use`, `Selected allowance`, `Use past it`.
    public let legend: [String]
    public let range: PlanComparison.Range
    public let rangeSpoken: String
    /// The verdict: for "can't tell", the figure first.
    public let summaryTitle: String
    /// Every line of the summary, in its own order.
    public let summary: [String]
    /// The one line under the verdict: why the figure is a minimum, the constraint a partial fit
    /// misses, or the summary's first line.
    public let lead: String?
    /// `Details ›`: the remaining lines, each once, opened at the top of the body.
    public let detailsLabel: String
    public let hideDetailsLabel: String
    public let details: [String]
    /// `Assumes you were on Claude Max the whole time.`, always shown.
    public let assumes: String?
    /// `Usage on Pro`, `Usage at 75% of your current allowance`.
    public let rowsTitle: String
    public let limits: [Limit]
    /// Some row is labelled by its range: the label column is wider and may take two lines.
    public let rangeLabels: Bool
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
        public static let details = "Details ›"
        public static let hideDetails = "Hide details"
        public static let legend = ["Your use", "Selected allowance", "Use past it"]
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
        let maximum = max(200, (marks.map(\.percent).max() ?? 0).rounded(.up))
        // One rail for the sheet: the slider's maximum, widened to the largest use recorded on
        // any limit in the longest range, every limit at today's own allowance. The target,
        // the range shown and which limits are projected never change it, so a fill stays put.
        let reference = result.compare(target: .custom(percent: 100), range: .twelve, table: plans.table)
        let rail = max(maximum, reference.weeks.compactMap(\.use).max() ?? 0)
        let labels = periodLabels(comparison.weeks)
        let limits = compareLimits(comparison, plans: plans, targetName: targetName, target: target,
                                   labels: labels, rail: rail)
        let onName: String
        switch effective {
        case .plan: onName = targetName
        case .custom(let p) where target == nil || p == 100: onName = currentName ?? "your current plan"
        case .custom(let p): onName = "\(percentText(p))% of your allowance"
        }
        let verdict = compareSummary(comparison, plans: plans, targetName: targetName, target: target,
                                     onName: onName, labels: labels)
        let rowsTitle: String
        switch effective {
        case .plan: rowsTitle = "Usage on \(targetName)"
        case .custom(let p) where target == nil || p == 100: rowsTitle = "Usage on \(currentName ?? "your current plan")"
        case .custom(let p): rowsTitle = "Usage at \(percentText(p))% of your current allowance"
        }
        var foot = ["Each figure is a week’s use set against the selected allowance. Estimates are not readings."]
        foot.append("You change plans in your \(result.tool == .claude ? "Claude" : "ChatGPT") account, not in Kvotar.")
        let ends = neighbourEnds(plans, marks: marks)
        let hint: String?
        if !ends.names.isEmpty {
            let one = ends.names.count == 1
            hint = "Drag to try a different allowance. Kvotar doesn’t know how much usage \(ends.names.joined(separator: " or ")) "
                + "\(one ? "includes" : "include"), so \(one ? "it has" : "they have") no place on the scale."
        } else {
            hint = marks.count > 1 ? nil : "Drag to try a different allowance. Plan sizes aren’t verified."
        }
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
            hint: hint, smallerEnd: ends.smaller, largerEnd: ends.larger, legend: Compare.legend,
            range: range, rangeSpoken: Compare.rangeSpoken,
            summaryTitle: verdict.title, summary: verdict.summary,
            lead: verdict.lead, detailsLabel: Compare.details, hideDetailsLabel: Compare.hideDetails,
            details: verdict.details,
            assumes: comparison.assumedPlan.flatMap { id in plans.table?.row(id)?.name }
                .map { "Assumes you were on \(tool) \($0) the whole time." },
            rowsTitle: rowsTitle, limits: limits,
            rangeLabels: labels.values.contains { $0.values.contains { !$0.hasPrefix("Week to ") } },
            foot: foot, priceLink: plans.priceLink, done: Compare.done)
    }

    /// The neighbouring plans of a settled, single plan row that no ratio places on the scale:
    /// `Smaller: Plus · $20/mo`, `Larger: Pro 200 · $200/mo`. None for a pending or contested
    /// plan, a plan Kvotar can't name, or a larger seat offered only on a condition; no price where
    /// a company pays, as on the marks.
    static func neighbourEnds(_ plans: PlanCheckPlans, marks: [PlanCheckCompareSheet.Mark])
        -> (smaller: String?, larger: String?, names: [String]) {
        let result = plans.result
        // Codex only (R8): a Claude plan without a current ratio keeps the marks' own fallback.
        guard result.tool == .codex, let table = plans.table, let row = result.plan.row,
              result.plan.pending == nil, result.plan.contested == nil else { return (nil, nil, []) }
        let company = result.payer.value == .company
        var names: [String] = []
        func label(_ side: String, _ neighbour: PlanTable.Neighbour, conditional: Bool) -> String? {
            guard !conditional, let id = neighbour.planId, let other = table.row(id), let name = other.name,
                  !marks.contains(where: { $0.target == .plan(id) }) else { return nil }
            names.append(name)
            let price = company ? nil : other.price.flatMap { p in p.value.map { money($0, currency: p.currency) + "/mo" } }
            return "\(side): \(name)" + (price.map { " · \($0)" } ?? "")
        }
        let smaller = label("Smaller", row.smaller, conditional: false)
        let larger = label("Larger", row.larger, conditional: row.largerIfSeatConfirmed)
        return (smaller, larger, names)
    }

    /// Each limit's rows labelled `Week to Dec 9`; a row whose end day another row of the same
    /// limit shares (a Codex window cut short) by its range instead, with the time at an end on a
    /// day where two windows meet: `Dec 15 – Dec 19, 2:10 PM`.
    static func periodLabels(_ weeks: [PlanComparison.Week]) -> [PlanCheckLimit: [LimitWeeks.Week: String]] {
        let calendar = Calendar.current
        func day(_ t: Int) -> Date { calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(t))) }
        var out: [PlanCheckLimit: [LimitWeeks.Week: String]] = [:]
        for limit in Set(weeks.map(\.limit)) {
            let periods = weeks.filter { $0.limit == limit }.map(\.period)
            let endDays = periods.map { day($0.end - 1) }
            // Every boundary's day, start and end, of every row.
            let boundaries = periods.flatMap { [day($0.start), day($0.end)] }
            var labels: [LimitWeeks.Week: String] = [:]
            for (i, p) in periods.enumerated() {
                let collides = endDays.enumerated().contains { $0.offset != i && $0.element == endDays[i] }
                guard collides else {
                    labels[p] = "Week to \(Fmt.monthDay(Date(timeIntervalSince1970: TimeInterval(p.end - 1))))"
                    continue
                }
                // A time where another boundary falls on the same day, or the window starts and
                // ends on one day.
                func end(_ t: Int, own other: Int) -> String {
                    let date = Date(timeIntervalSince1970: TimeInterval(t))
                    let shared = boundaries.filter { $0 == day(t) }.count > 1 || day(t) == day(other)
                    return shared ? "\(Fmt.monthDay(date)), \(Fmt.clock(date))" : Fmt.monthDay(date)
                }
                labels[p] = "\(end(p.start, own: p.end)) – \(end(p.end, own: p.start))"
            }
            out[limit] = labels
        }
        return out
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
                              target: PlanComparison.Target?, labels: [PlanCheckLimit: [LimitWeeks.Week: String]],
                              rail: Double) -> [PlanCheckCompareSheet.Limit] {
        var order: [PlanCheckLimit] = []
        for w in c.weeks where !order.contains(w.limit) { order.append(w.limit) }
        // The account's weekly limit first, then its 5-hour limit, then each model; a model whose
        // limit decides the summary comes first, the others keep their order.
        func rank(_ l: PlanCheckLimit) -> Int {
            if l == c.deciding, l.model != nil { return -1 }
            return l.isAccount ? (l.isWeekly ? 0 : l.isFiveHour ? 1 : 2) : 3
        }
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
                let label = labels[limit]?[w.period]
                    ?? "Week to \(Fmt.monthDay(Date(timeIntervalSince1970: TimeInterval(w.period.end - 1))))"
                var notes: [String] = []
                guard let share = w.share, let use = w.use, let allowance = w.allowance else {
                    let why = w.projected ? "No reading" : "Not projected"
                    if w.projected { notes.append(why) }
                    return .init(period: w.period, label: label, value: "", fill: nil, track: nil, over: false,
                                 full: false, notes: notes, spoken: "\(label): \(why.lowercased()).")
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
                return .init(period: w.period, label: label, value: text, fill: use / rail, track: allowance / rail,
                             over: over, full: full, notes: notes, spoken: spoken.joined(separator: ", ") + ".")
            }
            return .init(limit: limit, name: name, note: note, rows: rows)
        }
    }

    /// The verdict: a title, at most one line under it, and the rest for `Details`.
    struct Verdict: Equatable {
        let title: String
        let lead: String?
        let details: [String]
        /// Every line in the summary's own order.
        let summary: [String]
    }

    /// The outcome table of the spec, then every unknown that could reverse it, each fact once.
    /// Under the title, one line: for "can't tell" what made demand unknown, on the right limit
    /// with its own count; for a partial fit the constraint it leaves open; else the summary's
    /// first line. The price difference is the selection's own line, never said again here.
    static func compareSummary(_ c: PlanComparison.Result, plans: PlanCheckPlans, targetName: String,
                               target: PlanComparison.Target?, onName: String,
                               labels: [PlanCheckLimit: [LimitWeeks.Week: String]]) -> Verdict {
        let n = c.range.rawValue
        func label(_ w: PlanComparison.Week) -> String {
            labels[w.limit]?[w.period] ?? "Week to \(Fmt.monthDay(Date(timeIntervalSince1970: TimeInterval(w.period.end - 1))))"
        }
        // `the week to Dec 9`, or a window cut short by its range: `the window Dec 15 – Dec 19`.
        func when(_ w: PlanComparison.Week) -> String {
            let l = label(w)
            return l.hasPrefix("Week to ") ? "the week to " + l.dropFirst("Week to ".count) : "the window " + l
        }
        func share(_ w: PlanComparison.Week) -> String { w.share.map(shareText) ?? "" }
        let on: String = {
            if case .custom(let p) = target, p != 100 { return "at \(onName)" }
            return "on \(onName)"
        }()
        var lines: [String] = []
        var title: String
        var lead: String?
        // The facts the lead already says, kept out of Details: every cap or every reset where the
        // lead counts them on each limit, one open-week fact where it names that one.
        var said: (PlanComparison.Unknown) -> Bool = { _ in false }
        switch c.outcome {
        case .tooSmall(let limit, let weeks, let worst):
            // The current plan selected: say which of its limits was too small.
            title = target == nil
                ? "Your \(limitName(limit)) limit is too small on \(planName(plans) ?? "your current plan")."
                : "\(targetName) looks too small."
            let periods = Array(Set(c.weeks.filter { $0.limit == limit && $0.share != nil }.map(\.period)))
            let counted = periods.count
            // Rows labelled as windows are counted as windows, as the gap line counts them.
            let noun = unit(c, periods) == "windows" ? (counted == 1 ? "window" : "windows") : (counted == 1 ? "week" : "weeks")
            lines.append("Your \(limitName(limit)) use would have been over it in \(weeks) of \(counted) \(noun). The busiest was \(when(worst)), at \(share(worst)).")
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
            if let minimum, let s = minimum.share {
                // The figure first: the recorded minimum on the selected allowance.
                let name = causeName(minimum.limit, in: c)
                let use = s.estimated ? "Estimated \(name) use"
                    : "\(name.prefix(1).uppercased() + name.dropFirst()) use"
                // Demand is unknown, so the figure is a minimum: `at least 73%`; a bound already
                // written as one reads `over 100%` or `under 0.1%`.
                var figure = shareText(s).replacingOccurrences(of: "≥", with: "")
                if figure.hasPrefix(">") { figure = "over " + figure.dropFirst() }
                else if figure.hasPrefix("<") { figure = "under " + figure.dropFirst() }
                else { figure = "at least " + figure }
                let week = label(minimum)
                let at = week.hasPrefix("Week to ") ? "week to " + week.dropFirst("Week to ".count) : week
                title = "\(use) \(on), \(at): \(figure)."
            }
            (lead, said) = demandCause(c, minimum: minimum)
        case .oversized(let busiest):
            title = "\(targetName) looks larger than you need."
            lines.append("Even your busiest week, \(when(busiest)), would use about \(share(busiest)) of it. Your current plan already covered every week shown.")
            lines += otherLimits(c, besides: busiest.limit)
        case .noUsablePeriods:
            title = "No week in the last \(n) has a reading to compare."
            lines.append("Kvotar compares plans from completed weeks with readings, and none of these has one yet.")
        }
        if case .plan(let id) = target, let line = ratioLine(plans, to: id, name: targetName) {
            lines.append(line)
        }
        let outcomeHasNoFigures: Bool = { if case .noUsablePeriods = c.outcome { return true } else { return false } }()
        // Only what could reverse the outcome (ruling 18): "too small" rests on a recorded
        // minimum, which caps, partial coverage, gaps or more possible use can't lower, nor a
        // price or a model's charges; the rows keep their notes.
        let tooSmall: Bool = { if case .tooSmall = c.outcome { return true } else { return false } }()
        let gaps = c.unknowns.compactMap { u -> PlanCheckLimit? in if case .gaps(let l, _) = u { l } else { nil } }
        let gapLine = gapsLine(c, limits: gaps)
        var saidGaps = false
        // A partial fit: what keeps the whole plan from fitting stays under the title, direct
        // contrary evidence first (use past or near the allowance, a reset that kept a limit
        // open, disruption reported), then a limit not compared, then missing or uncertain weeks.
        var constraint: (rank: Int, line: String)?
        func consider(_ rank: Int?, _ line: String) {
            guard let rank, rank < (constraint?.rank ?? .max) else { return }
            constraint = (rank, line)
        }
        for unknown in c.unknowns {
            if tooSmall, !reversesTooSmall(unknown) { continue }
            if said(unknown) { continue }
            if case .gaps = unknown, let gapLine {
                if !saidGaps, !outcomeHasNoFigures {
                    lines.append(gapLine)
                    consider(fitRank(unknown), gapLine)
                }
                saidGaps = true
                continue
            }
            if let line = unknownLine(unknown, c: c, targetName: targetName, outcomeHasNoFigures: outcomeHasNoFigures) {
                lines.append(line)
                consider(fitRank(unknown), line)
            }
        }
        if case .fits = c.outcome, !c.fitsEveryLimit, let constraint { lead = constraint.line }
        if lead == nil { lead = lines.first }
        var details: [String] = []
        for line in lines where line != lead && !details.contains(line) { details.append(line) }
        return Verdict(title: title, lead: lead, details: details, summary: lines.contains(where: { $0 == lead }) ? lines : [lead].compactMap { $0 } + lines)
    }

    /// What keeps a fit from being a whole-plan fit, by how directly it contradicts it: 0 direct
    /// evidence, 1 a limit or price not compared, 2 weeks missing or uncertain; nil for a fact that
    /// doesn't keep the plan from fitting.
    static func fitRank(_ u: PlanComparison.Unknown) -> Int? {
        switch u {
        case .openWeekExceeded, .openWeek, .currentExceeded, .openWeekNearlyFull, .openWeekRescued,
             .rescued, .disruptionReported:
            return 0
        case .planChanging, .noRatio, .modelLimit, .notRead, .creditOnlyModel, .notWatched:
            return 1
        case .gaps, .assumedPlan, .upperBoundUnknown:
            return 2
        default:
            return nil
        }
    }

    /// A limit as the cause line and the figure-first title name it: a model alone (`Fable`),
    /// with its window where the model has more than one limit on record (`m 5-hour`,
    /// `m weekly`); an account limit by its window (`weekly`).
    static func causeName(_ l: PlanCheckLimit, in c: PlanComparison.Result) -> String {
        guard let model = l.model else { return limitName(l) }
        let meters = Set(c.weeks.map(\.limit).filter { $0.model == model })
        guard meters.count > 1 else { return model }
        if l.isWeekly { return "\(model) weekly" }
        if l.isFiveHour { return "\(model) 5-hour" }
        return "\(model) " + (DisplayFormatter.windowGrain(seconds: l.seconds)?.lowercased() ?? "limit")
    }

    /// Why demand is unknown, said on the limits it happened to, each with its own count: `Fable
    /// hit its limit in 2 weeks, so actual demand is unknown.` A full limit first, then a reset
    /// that kept a limit open (a saved reset and a window cut short counted apart), then the open
    /// week; else the recorded figure is only a minimum. With it, the facts it says.
    static func demandCause(_ c: PlanComparison.Result, minimum: PlanComparison.Week?)
        -> (String?, (PlanComparison.Unknown) -> Bool) {
        func weeks(_ k: Int) -> String { k == 1 ? "1 week" : "\(k) weeks" }
        func order(_ limits: [PlanCheckLimit]) -> [PlanCheckLimit] {
            var seen: [PlanCheckLimit] = []
            if let m = minimum?.limit, limits.contains(m) { seen.append(m) }
            for l in limits where !seen.contains(l) { seen.append(l) }
            return seen
        }
        func count(_ list: [PlanComparison.Week], _ l: PlanCheckLimit) -> Int {
            Set(list.filter { $0.limit == l }.map(\.period)).count
        }
        func sentence(_ parts: [String], _ end: String) -> String {
            let line = parts.joined(separator: " and ") + end
            return line.prefix(1).uppercased() + line.dropFirst()
        }
        let capped = c.weeks.filter(\.capped)
        if !capped.isEmpty {
            let parts = order(capped.map(\.limit)).map { l -> String in
                let k = count(capped, l)
                if l.model != nil { return "\(causeName(l, in: c)) hit its limit in \(weeks(k))" }
                return "your \(limitName(l)) limit was full in \(weeks(k))"
            }
            return (sentence(parts, ", so actual demand is unknown."),
                    { if case .capped = $0 { return true } else { return false } })
        }
        let rescued = c.weeks.filter { $0.rescued && !$0.capped }
        if !rescued.isEmpty {
            let parts = order(rescued.map(\.limit)).map { l -> String in
                let name = l.model != nil ? "\(causeName(l, in: c)) limit" : "\(limitName(l)) limit"
                // A Codex window that ended early under pressure proves no saved reset (ruling
                // 23c): the two kinds are counted apart.
                let early = count(rescued.filter(\.period.endedEarly), l)
                let saved = count(rescued.filter { !$0.period.endedEarly }, l)
                switch (saved, early) {
                case (0, _): return "your \(name)’s window was reset early in \(weeks(early))"
                case (_, 0): return "a saved reset kept your \(name) open in \(weeks(saved))"
                default:
                    return "a saved reset kept your \(name) open in \(weeks(saved)) and its window was reset early in \(weeks(early))"
                }
            }
            return (sentence(parts, ", so how much more you’d have used isn’t known."),
                    { if case .rescued = $0 { return true } else { return false } })
        }
        for u in c.unknowns {
            if case .openWeek(let l) = u {
                return ("Your \(limitName(l)) limit already reached 100% this week, so actual demand is unknown.", { $0 == u })
            }
            if case .openWeekRescued(let l) = u {
                return ("This week a saved reset already refilled your \(limitName(l)) limit, so actual demand is unknown.", { $0 == u })
            }
        }
        guard minimum != nil else { return (nil, { _ in false }) }
        return ("Use beyond what Kvotar recorded isn’t known.", { _ in false })
    }

    /// Whether an unknown could turn "too small" into enough: only an unsettled plan, or a
    /// ratio that is no longer usable.
    static func reversesTooSmall(_ u: PlanComparison.Unknown) -> Bool {
        switch u {
        case .planChanging: return true
        default: return false
        }
    }

    /// The gaps in one line where every projected limit shows the same rows and misses the same
    /// ones (`2 of the 8 weeks have no reading.`), counting the rows shown; nil where the rows or
    /// the gaps differ, a limit without gaps included, and each limit with gaps says its own.
    static func gapsLine(_ c: PlanComparison.Result, limits: [PlanCheckLimit]) -> String? {
        guard !limits.isEmpty else { return nil }
        var projected: [PlanCheckLimit] = []
        for w in c.weeks where w.projected && !projected.contains(w.limit) { projected.append(w.limit) }
        let rows = projected.map { l in c.weeks.filter { $0.limit == l }.map(\.period) }
        let sets = projected.map { l in Set(c.weeks.filter { $0.limit == l && $0.share == nil }.map(\.period)) }
        guard Set(sets).count == 1, Set(rows).count == 1, let k = sets.first?.count, let m = rows.first?.count
        else { return nil }
        return "\(k) of the \(m) \(unit(c, rows.first ?? [])) \(k == 1 ? "has" : "have") no reading."
    }

    /// `weeks`, or `windows` where a Codex window among the rows ended early.
    static func unit(_ c: PlanComparison.Result, _ periods: [LimitWeeks.Week]) -> String {
        periods.contains(where: \.endedEarly) ? "windows" : "weeks"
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
            let rows = c.weeks.filter { $0.limit == limit }.map(\.period)
            return outcomeHasNoFigures ? nil : "Your \(limitName(limit)) limit has no reading in \(k) of its \(rows.count) \(unit(c, rows))."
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
