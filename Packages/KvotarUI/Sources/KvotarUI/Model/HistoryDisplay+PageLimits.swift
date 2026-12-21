import Foundation
import KvotarCore

// The History page's Limits table and coverage lines (docs/spec/history-v2.md, "The Limits table",
// "Coverage"). Counts, dates and lengths only: never a size of an allowance.
extension HistoryDisplay {

    typealias Line = HistoryPage.Line
    typealias Cell = HistoryPage.Cell

    // MARK: - Rows

    static func limitRows(_ tools: [ToolSummary], dates: PageDates) -> [HistoryPage.Row] {
        // A tool with limit facts that hold nothing reads so in the first row, and has no other.
        let quiet = { (s: ToolSummary) in !s.hasLimits }
        func row(_ label: String, keep: Bool, _ cell: (ToolSummary) -> Cell) -> HistoryPage.Row? {
            guard keep else { return nil }
            return HistoryPage.Row(label: label, cells: tools.map { quiet($0) ? .empty : cell($0) })
        }
        let first = HistoryPage.Row(label: pageAccessClosedLabel, cells: tools.map {
            quiet($0) ? Cell([Line(noLimitReadings, .value)]) : accessCell($0, dates: dates)
        })
        let weekly = row(pageWeeklyLimitLabel, keep: tools.contains {
            $0.weeksUnread || $0.weekly != nil || !$0.models.isEmpty || $0.limits?.unplacedWeekly != nil
        }) { weeklyCell($0, dates: dates) }
        let monthly = row(pageMonthlyLimitLabel, keep: tools.contains {
            $0.monthWindow != nil || $0.monthPool != nil || $0.readingsUnread || $0.stopsUnread
        }) { monthlyCell($0, dates: dates) }
        let five = row(pageFiveHourLimitLabel, keep: tools.contains { $0.fiveHour != nil || $0.readingsUnread },
                       fiveHourCell)
        let changes = row(pageChangesLabel, keep: tools.contains {
            $0.changesUnread || !($0.limits?.changes.isEmpty ?? true)
        }) { changesCell($0, dates: dates) }
        return [first] + [weekly, monthly, five, changes].compactMap { $0 }
    }

    static func unreadCell() -> Cell { Cell([Line(unreadSentence, .value)]) }

    // MARK: - Access closed

    static func accessCell(_ s: ToolSummary, dates: PageDates) -> Cell {
        guard !s.stopsUnread else { return unreadCell() }
        guard let closed = s.closed else { return Cell([Line(noStopRecords, .value)]) }
        guard closed.stops > 0 else { return Cell([Line(noStopRecorded, .value)]) }
        var lines: [Line] = []
        let last = closed.lastAt.map(dates.monthDay)
        switch (closed.stops, last) {
        case (1, let day?): lines.append(Line("Closed once · \(day)", .value))
        case (let n, let day?): lines.append(Line("Closed \(times(n)) · last \(day)", .value))
        case (let n, nil): lines.append(Line("Closed \(times(n))", .value))
        }
        if let seconds = closed.closedSeconds {
            lines.append(Line("\(length(seconds)) unavailable in total", .detail))
        } else if closed.withoutLength > 0 {
            let n = closed.withoutLength
            let text = n == 1 && closed.stillClosed
                ? "Total unknown: 1 stop has no recorded end"
                : "Total unknown: \(n) \(n == 1 ? "stop has" : "stops have") no known length"
            lines.append(Line(text, .detail))
        }
        return Cell(lines)
    }

    // MARK: - Weekly, monthly, 5-hour

    /// The nouns of one limit's cell: `week` / `weekly window` / `month`.
    struct Grain {
        let one: String
        let many: String
        /// `Week ending`, `Weekly window ending`, `Month ending`.
        let ending: String

        static let week = Grain(one: "week", many: "weeks", ending: "Week ending")
        static let weeklyWindow = Grain(one: "weekly window", many: "weekly windows", ending: "Weekly window ending")
        static let month = Grain(one: "month", many: "months", ending: "Month ending")
    }

    /// The ordinary lines of a weekly or monthly limit's cell.
    static func windowLines(_ w: HistoryLimitFacts.Windows?, grain: Grain, dates: PageDates) -> [Line] {
        guard let w else { return [Line("No \(grain.one) finished in these dates", .value)] }
        var lines: [Line] = []
        let reached = w.reached.count
        if w.seen >= 2 {
            if reached > 0 {
                lines.append(Line("Reached in \(reached) of \(w.seen) finished \(grain.many)", .value))
                if let other = w.highestOther { lines.append(Line("Highest other reading \(reading(other))", .detail)) }
            } else {
                lines.append(Line("Not reached in \(w.seen) finished \(grain.many)", .value))
                if let high = w.highestOther { lines.append(Line("Highest reading \(reading(high))", .detail)) }
            }
        } else if w.seen == 1, let latest = w.latest {
            let day = dates.monthDay(latest.endedAt)
            if latest.reached {
                lines.append(Line("Reached", .value))
                lines.append(Line("\(grain.ending) \(day)", .detail))
            } else {
                lines.append(Line("Not reached", .value))
                lines.append(Line("\(grain.ending) \(day): \(reading(latest.highWaterPct))", .detail))
            }
        }
        if w.partlySeen > 0 {
            let n = w.partlySeen
            if w.seen > 0 {
                lines.append(Line(n == 1 ? "1 more was only partly seen" : "\(n) more were only partly seen", .detail))
            } else {
                lines.append(Line(n == 1 ? "1 \(grain.one) was only partly seen"
                                         : "\(n) \(grain.many) were only partly seen", .value))
                if let high = w.highestOther { lines.append(Line("Highest reading \(reading(high))", .detail)) }
            }
        }
        return lines
    }

    /// `weeks`, or `weekly windows` where one of the period's weeks ended early.
    static func weekGrain(_ s: ToolSummary) -> Grain {
        (s.weekly?.endedEarly ?? 0) > 0 ? .weeklyWindow : .week
    }

    static func weeklyCell(_ s: ToolSummary, dates: PageDates) -> Cell {
        guard !s.weeksUnread else { return unreadCell() }
        var lines = windowLines(s.weekly, grain: weekGrain(s), dates: dates)
        for model in s.models where !model.windows.reached.isEmpty {
            let count = times(model.windows.reached.count)
            lines.append(Line(model.name.map { "\($0) weekly limit reached \(count)" }
                              ?? "A model’s weekly limit reached \(count)", .small))
        }
        if let earlier = s.limits?.unplacedWeekly {
            lines.append(Line("Earlier reading: \(reading(earlier.highestPct)) on \(dates.monthDay(earlier.highestAt))",
                              .small))
        }
        return Cell(lines)
    }

    /// The provider's month-long window where one ended in the period, else the calendar month.
    /// The calendar month adds one small line beside a provider window when it was reached.
    static func monthlyCell(_ s: ToolSummary, dates: PageDates) -> Cell {
        var lines: [Line]
        if let window = s.monthWindow {
            lines = windowLines(window, grain: .month, dates: dates)
        } else if s.readingsUnread {
            lines = [Line(unreadSentence, .value)]
        } else if let pool = s.monthPool {
            return Cell(windowLines(pool, grain: .month, dates: dates))
        } else if s.stopsUnread {
            // The calendar month rests on the stop record: not known, never "no month".
            return unreadCell()
        } else {
            return Cell(windowLines(nil, grain: .month, dates: dates))
        }
        if let pool = s.monthPool, !pool.reached.isEmpty {
            lines.append(Line("Calendar-month limit reached \(times(pool.reached.count))", .small))
        }
        return Cell(lines)
    }

    static func fiveHourCell(_ s: ToolSummary) -> Cell {
        guard !s.readingsUnread else { return unreadCell() }
        guard let w = s.fiveHour else { return Cell([Line("No 5-hour windows recorded", .value)]) }
        var lines: [Line] = []
        let reached = w.reached.count
        if w.seen == 1 {
            lines.append(Line(reached > 0 ? "1 window, which hit the limit" : "1 window, which did not hit the limit",
                              .value))
        } else if w.seen > 1 {
            lines.append(Line(reached > 0 ? "\(reached) of \(w.seen) windows hit the limit"
                                          : "None of \(w.seen) windows hit the limit", .value))
        }
        if w.partlySeen > 0 {
            let n = w.partlySeen
            lines.append(w.seen > 0
                ? Line("\(n) more \(n == 1 ? "was" : "were") only partly seen", .detail)
                : Line(n == 1 ? "1 window was only partly seen" : "\(n) windows were only partly seen", .value))
        }
        return Cell(lines)
    }

    // MARK: - Coverage

    /// The line under a tool's name: what its limit figures rest on. Nil: no line. Stops and weekly
    /// readings both starting at or before the period's first day cover it: the count alone. Two
    /// starts on different days are both named, also when one lies before the period; a single
    /// source is named only when it starts inside it. A date in another year than the period's last
    /// day carries its year.
    static func coverageLine(_ s: ToolSummary, dates: PageDates) -> String? {
        guard s.hasLimits, let coverage = s.limits?.coverage else { return nil }
        let stops = s.stopsUnread ? nil : coverage.stopsFrom.map(dates.day)
        let readings = s.weeksUnread ? nil : coverage.readingsFrom.map(dates.day)
        guard stops != nil || readings != nil else { return nil }
        let count = finishedCount(s)
        let named = dates.monthDayInPeriodYear
        let inside = { (day: Date) in day > s.start }
        switch (stops, readings) {
        case let (stops?, readings?):
            // Both at or before the period's start: the whole period is covered, whatever the days.
            if !inside(stops), !inside(readings) { return count }
            if stops != readings { return "Weekly readings since \(named(readings)) · stops since \(named(stops))" }
            return (["Since \(named(stops))"] + [count].compactMap { $0 }).joined(separator: " · ")
        case let (stops?, nil):
            guard inside(stops) else { return count }
            return (["Stops since \(named(stops))"] + [count].compactMap { $0 }).joined(separator: " · ")
        case let (nil, readings?):
            guard inside(readings) else { return count }
            return (["Weekly readings since \(named(readings))"] + [count].compactMap { $0 }).joined(separator: " · ")
        case (nil, nil):
            return nil
        }
    }

    /// `4 finished weeks`; `finished months` for an account whose period holds monthly windows and
    /// no weekly one. Nil for none, or where the windows were not read.
    static func finishedCount(_ s: ToolSummary) -> String? {
        if let weekly = s.weekly {
            guard weekly.seen > 0 else { return nil }
            let grain = weekGrain(s)
            return "\(weekly.seen) finished \(weekly.seen == 1 ? grain.one : grain.many)"
        }
        guard !s.weeksUnread, let month = s.monthly?.windows, month.seen > 0 else { return nil }
        return "\(month.seen) finished \(month.seen == 1 ? "month" : "months")"
    }

    // MARK: - Changes

    /// At most this many lines of changes per tool; the plan's counts come on top.
    static let changeLineLimit = 3

    /// One line of the Changes cell, before the cap. A plan change's words wait until the shown
    /// lines are chosen: only they name the plans.
    private struct ChangeLine {
        var text: String
        var plan: HistoryReport.AccountChange?
        /// Its newest change.
        let at: Date
        let isPlan: Bool
        /// The folded changes it stands for.
        let entries: Int
    }

    static func changesCell(_ s: ToolSummary, dates: PageDates) -> Cell {
        guard !s.changesUnread else { return unreadCell() }
        let changes = s.limits?.changes ?? []
        guard !changes.isEmpty else { return .empty }
        let entries = changeEntries(changes)
        let buckets = planBuckets(s, changes: changes)

        var lines: [ChangeLine] = []
        var groups: [String: [ChangeEntry]] = [:]
        var order: [String] = []
        for entry in entries {
            if case .single(let change) = entry, change.kind == .planChanged {
                lines.append(ChangeLine(text: "", plan: change, at: change.at, isPlan: true, entries: 1))
                continue
            }
            let key = groupKey(entry, tool: s.tool)
            if groups[key.key] == nil { order.append(key.key) }
            groups[key.key, default: []].append(entry)
        }
        for key in order {
            guard let group = groups[key]?.sorted(by: { $0.at < $1.at }), let newest = group.last else { continue }
            let lead = groupKey(newest, tool: s.tool).lead
            let text: String
            switch group.count {
            case 1: text = "\(lead) on \(dates.monthDay(newest.at))"
            case 2: text = "\(lead) on \(dates.monthDay(group[0].at)) and \(dates.monthDay(newest.at))"
            default: text = "\(lead) \(group.count) times · last \(dates.monthDay(newest.at))"
            }
            lines.append(ChangeLine(text: text, plan: nil, at: newest.at, isPlan: false, entries: group.count))
        }
        lines.sort { $0.at > $1.at }
        var shown = Array(lines.prefix(changeLineLimit))
        if let newestPlan = lines.first(where: \.isPlan), !shown.contains(where: \.isPlan) {
            shown[shown.count - 1] = newestPlan
            shown.sort { $0.at > $1.at }
        }
        // The plans named are those of the shown plan changes and the weeks counted: a change the
        // cap hides renames nothing.
        let names = PlanNames(changes: shown.compactMap(\.plan), counted: buckets.map { Array($0.onPlan.keys) } ?? [],
                              tool: s.tool)
        for i in shown.indices {
            guard let change = shown[i].plan else { continue }
            shown[i].text = "Plan changed \(names.name(change.oldValue)) → \(names.name(change.newValue)) on "
                + dates.monthDay(change.at)
        }
        var out: [Line] = []
        let planLines = buckets.map { planCountLines($0, names: names) } ?? []
        let newestShownPlan = shown.first(where: \.isPlan)
        for line in shown {
            out.append(Line(line.text, .value))
            if line.isPlan, line.at == newestShownPlan?.at, line.text == newestShownPlan?.text { out += planLines }
        }
        let hidden = entries.count - shown.map(\.entries).reduce(0, +)
        if hidden > 0 {
            out.append(Line(hidden == 1 ? "1 more change" : "\(hidden) more changes", .detail))
        }
        return Cell(out)
    }

    /// What a non-plan change is grouped by, and the words that lead its line.
    private static func groupKey(_ entry: ChangeEntry, tool: Tool) -> (key: String, lead: String) {
        switch entry {
        case .restructured:
            let (lead, value) = changeParts(entry, tool: tool)
            return ("restructured \(value)", "\(lead) \(value)")
        case .single(let change):
            let grain = grainName(change.windowType)
            switch change.kind {
            case .accountSwitched: return ("account", "Account changed")
            case .accountRebound: return ("rebound", "Connected again to the Claude app")
            case .earlyReset:
                let lead: String
                switch grain {
                case "weekly": lead = "Week reset early"
                case let named?: lead = "\(named) window reset early"
                case nil: lead = "Window reset early"
                }
                return ("reset \(grain ?? "")", lead.prefix(1).uppercased() + lead.dropFirst())
            case .windowWidthChanged:
                let (lead, value) = changeParts(entry, tool: tool)
                return ("width \(value)", "\(lead) \(value)")
            case .windowAdded, .windowRemoved:
                let text = changeHoverLine(entry, tool: tool, named: false)
                return ("\(change.kind.rawValue) \(text)", text)
            case .planChanged:
                return ("plan", planChangedLabel)
            }
        }
    }

    /// The period's finished weeks, each in one bucket: wholly on one plan, spanning a change, or
    /// on a plan not known. `left`: the plans left in the period that hold a week, oldest change
    /// first. Nil without a plan change, or where the weeks were not read.
    struct PlanBuckets {
        let total: Int
        let onPlan: [String: Int]
        let spanned: Int
        let unknown: Int
        let left: [String]
    }

    static func planBuckets(_ s: ToolSummary, changes: [HistoryReport.AccountChange]) -> PlanBuckets? {
        let planChanges = changes.filter { $0.kind == .planChanged }.sorted { $0.at < $1.at }
        guard !planChanges.isEmpty, let limits = s.limits, !s.weeksUnread else { return nil }
        let weeks = limits.windows.filter { $0.limit == .accountWeekly && $0.completeness == .seen }
        guard !weeks.isEmpty else { return nil }
        var onPlan: [String: Int] = [:]
        var spanned = 0, unknown = 0
        for week in weeks {
            if week.planChangedInside == true {
                spanned += 1
            } else if week.planChangedInside == false, let plan = week.planAtStart, week.planAtEnd == plan {
                onPlan[plan, default: 0] += 1
            } else {
                unknown += 1
            }
        }
        var left: [String] = []
        for change in planChanges {
            if let old = change.oldValue, !left.contains(old), onPlan[old, default: 0] > 0 { left.append(old) }
        }
        return PlanBuckets(total: weeks.count, onPlan: onPlan, spanned: spanned, unknown: unknown, left: left)
    }

    /// The plan counts under the newest plan change: `3 of the 12 weeks were on Pro` for each plan
    /// left, then the weeks that spanned a change, then those whose plan is not known.
    static func planCountLines(_ b: PlanBuckets, names: PlanNames) -> [Line] {
        var lines: [Line] = []
        for plan in b.left {
            let n = b.onPlan[plan] ?? 0
            if b.total == 1 {
                lines.append(Line("The 1 finished week was on \(names.name(plan))", .small))
                continue
            }
            lines.append(Line("\(n) of the \(b.total) \(b.total == 1 ? "week" : "weeks") \(n == 1 ? "was" : "were") on "
                              + names.name(plan), .small))
        }
        if b.spanned > 0 {
            lines.append(Line(b.spanned == 1 ? "1 week spanned the change" : "\(b.spanned) weeks spanned the change",
                              .small))
        }
        if b.unknown > 0 {
            lines.append(Line(b.unknown == 1 ? "Plan not known for 1 week" : "Plan not known for \(b.unknown) weeks",
                              .small))
        }
        return lines
    }

    /// How a plan is named in one tool's Changes cell. Every plan the cell names (both sides of
    /// each shown plan change, and each plan a week is counted on) is taken together: where any two
    /// different plans would read the same (`prolite` and `pro` are both `Pro`), the whole cell
    /// uses the provider's own words, in the lines and the counts alike.
    struct PlanNames {
        let tool: Tool
        private let recorded: Bool

        init(changes: [HistoryReport.AccountChange], counted: [String], tool: Tool) {
            self.tool = tool
            var plans = Set(counted)
            for change in changes where change.kind == .planChanged {
                plans.formUnion([change.oldValue, change.newValue].compactMap { $0 })
            }
            let shown = plans.map { DisplayFormatter.planDisplayName($0, tool: tool) }
            recorded = Set(shown).count < plans.count
        }

        func name(_ plan: String?) -> String {
            guard let plan else { return "—" }
            return recorded ? DisplayFormatter.planChangeName(plan, tool: tool)
                            : DisplayFormatter.planDisplayName(plan, tool: tool)
        }
    }
}
