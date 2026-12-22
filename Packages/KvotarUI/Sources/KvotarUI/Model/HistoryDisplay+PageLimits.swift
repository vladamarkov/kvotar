import Foundation
import KvotarCore

// The History page's Limits table and coverage lines (docs/spec/history-v2.md, "The Limits table",
// "Coverage"). It answers how often a limit was reached and how close it came: counts, dates,
// readings and lengths only, never a size of an allowance.
extension HistoryDisplay {

    typealias Line = HistoryPage.Line
    typealias Cell = HistoryPage.Cell
    typealias Window = HistoryLimitFacts.Window

    static let pageUnavailableLabel = "Unavailable"
    static let noLimitWindowsToShow = "No completed limit windows to show"
    static let limitsCautionLine = "Based on recorded readings. Some limits may have been reached between readings."
    static let noneRecorded = "None recorded"
    static let noAccessRecords = "No access records for these dates"
    static let accessUnreadLine = "Access records couldn’t be read just now"

    // MARK: - One limit's windows

    /// The windows of one limit that ended in the period, oldest first, as the row reads them.
    struct LimitRecord {
        let windows: [Window]

        var count: Int { windows.count }
        var reached: [Window] { windows.filter { $0.firstHitAt != nil } }
        /// Every counted window was watched to its end.
        var endingsKnown: Bool { windows.allSatisfy { $0.completeness == .seen } }
        var anyEndingUnknown: Bool { !endingsKnown }
        /// The highest reading of the windows that did not reach the limit, partly seen ones too.
        var highestOther: Double? { windows.filter { $0.firstHitAt == nil }.map(\.peak).max() }
        var endedEarly: Bool { windows.contains(where: \.endedEarly) }
        /// The newest end of a window that reached the limit.
        var lastReachedEnd: Date? { reached.map(\.actualEnd).max() }

        /// Nil for no window.
        init?(_ windows: [Window]) {
            guard !windows.isEmpty else { return nil }
            self.windows = windows.sorted { $0.actualEnd < $1.actualEnd }
        }
    }

    /// One model's weekly limit of one tool, with its row's label.
    struct ModelRow {
        let tool: Tool
        let key: String
        let label: String
        let record: LimitRecord
    }

    // MARK: - Rows

    static func limitRows(_ tools: [ToolSummary], dates: PageDates) -> [HistoryPage.Row] {
        // A tool with no limit to show is empty in the limits' rows, and says so once below.
        func row(_ label: String, keep: Bool, _ cell: (ToolSummary) -> Cell) -> HistoryPage.Row? {
            guard keep else { return nil }
            return HistoryPage.Row(label: label, cells: tools.map { $0.showsLimits ? cell($0) : .empty })
        }
        var rows: [HistoryPage.Row?] = []
        rows.append(row(pageWeeklyLimitLabel, keep: tools.contains {
            $0.weeksUnread || $0.weekly != nil || $0.limits?.unplacedWeekly != nil
        }) { weeklyCell($0, dates: dates) })
        rows.append(row(pageMonthlyLimitLabel, keep: tools.contains {
            $0.monthWindow != nil || $0.monthPool != nil || $0.readingsUnread || $0.stopsUnread
        }) { monthlyCell($0, dates: dates) })
        for model in modelRows(tools) {
            rows.append(HistoryPage.Row(label: model.label, cells: tools.map { s in
                s.tool == model.tool ? Cell(limitLines(model.record, grain: model.record.endedEarly
                                                       ? .weeklyWindow : .week, none: "", dates: dates)) : .empty
            }))
        }
        rows.append(row(pageFiveHourLimitLabel, keep: tools.contains { $0.fiveHour != nil || $0.readingsUnread }) {
            fiveHourCell($0, dates: dates)
        })
        // Only where a tool was unavailable. Every column shown says what its own record allows, a
        // column of work alone too: access is a fact of the tool, not of its limit windows.
        if tools.contains(where: { $0.closings > 0 }) {
            rows.append(HistoryPage.Row(label: pageUnavailableLabel, cells: tools.map { unavailableCell($0, dates: dates) }))
        }
        rows.append(row(pageChangesLabel, keep: tools.contains { $0.changesUnread || !$0.shownChanges.isEmpty }) {
            changesCell($0, dates: dates)
        })
        var out = rows.compactMap { $0 }
        guard !out.isEmpty else { return out }
        // The tool with nothing to show: its one line, in the first row where its cell is free.
        // Another tool's model row is never free: its blank says the model is not this tool's.
        let reserved = Set(modelRows(tools).map(\.label))
        for i in tools.indices where !tools[i].showsLimits {
            let line = Cell([Line(noLimitWindowsToShow, .value)])
            if let r = out.firstIndex(where: { !reserved.contains($0.label) && $0.cells[i].lines.isEmpty }) {
                var cells = out[r].cells
                cells[i] = line
                out[r] = HistoryPage.Row(label: out[r].label, cells: cells, across: out[r].across)
            } else {
                // No free cell: a row of its own, first, with no label of its own.
                out.insert(HistoryPage.Row(label: "", cells: tools.indices.map { $0 == i ? line : .empty }), at: 0)
            }
        }
        return out
    }

    /// Once across the Limits table, when it has no row at all.
    static func limitsEmptyLine(_ tools: [ToolSummary], rows: [HistoryPage.Row]) -> String? {
        rows.isEmpty ? noLimitWindowsToShow : nil
    }

    /// The caution under the Limits table: some counted window was last read well before its end.
    static func limitsCaution(_ tools: [ToolSummary]) -> String? {
        tools.contains(where: \.anyShownEndingUnknown) ? limitsCautionLine : nil
    }

    static func unreadCell() -> Cell { Cell([Line(unreadSentence, .value)]) }

    /// Each model's weekly limit with a window in the period: one row per tool and model, by tool,
    /// then name (unnamed last), then key. A name used twice in one tool, or no name, takes an
    /// ordinal. Keys are never shown.
    static func modelRows(_ tools: [ToolSummary]) -> [ModelRow] {
        var out: [ModelRow] = []
        for s in tools {
            let ordered = s.models.sorted { a, b in
                switch (a.name, b.name) {
                case let (x?, y?): return x == y ? a.key < b.key : x < y
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return a.key < b.key
                }
            }
            var seen: [String: Int] = [:]
            let names = ordered.map { $0.name ?? "Unnamed model" }
            for (model, name) in zip(ordered, names) {
                guard let record = LimitRecord(s.limits?.windows.filter {
                    if case .model(let key, _) = $0.limit { return key == model.key }
                    return false
                } ?? []) else { continue }
                seen[name, default: 0] += 1
                let shared = names.filter { $0 == name }.count > 1
                let shown = shared ? "\(name) \(seen[name] ?? 1)" : name
                out.append(ModelRow(tool: s.tool, key: model.key, label: "\(shown) weekly limit", record: record))
            }
        }
        return out
    }

    // MARK: - Weekly, monthly, model

    /// The nouns of one limit's cell.
    struct Grain {
        let one: String
        let many: String
        /// `Week ending`, `Weekly window ending`, `Month ending`.
        let ending: String
        /// What `No … ended in this period` names.
        let window: String

        static let week = Grain(one: "week", many: "weeks", ending: "Week ending", window: "weekly window")
        static let weeklyWindow = Grain(one: "weekly window", many: "weekly windows", ending: "Weekly window ending",
                                        window: "weekly window")
        static let month = Grain(one: "month", many: "months", ending: "Month ending", window: "monthly window")
    }

    /// How often one limit was reached and how close it came.
    /// - Reached, every ending seen: `Reached in 2 of 4 weeks`; one week: `Reached`, `Week ending Dec 17`.
    /// - Reached, an ending not seen: `Reached twice`.
    /// - Then `Highest other reading 81%`, when a window did not reach it.
    /// - Not reached: `Highest reading 81%`, then `in 4 weeks`, or `Week ending Dec 17` for one.
    /// - No window: `none`, when given.
    static func limitLines(_ record: LimitRecord?, grain: Grain, none: String, dates: PageDates) -> [Line] {
        guard let record else { return none.isEmpty ? [] : [Line(none, .value)] }
        let reached = record.reached.count
        if reached > 0 {
            var lines: [Line]
            if !record.endingsKnown {
                lines = [Line("Reached \(times(reached))", .value)]
            } else if record.count == 1, let only = record.windows.first {
                lines = [Line("Reached", .value),
                         Line("\(grain.ending) \(dates.monthDayInPeriodYear(only.actualEnd))", .detail)]
            } else {
                lines = [Line("Reached in \(reached) of \(record.count) \(grain.many)", .value)]
            }
            if let other = record.highestOther { lines.append(Line("Highest other reading \(reading(other))", .detail)) }
            return lines
        }
        guard let high = record.highestOther else { return [] }
        let scope = record.count == 1
            ? "\(grain.ending) \(dates.monthDayInPeriodYear(record.windows[0].actualEnd))"
            : "in \(record.count) \(grain.many)"
        return [Line("Highest reading \(reading(high))", .value), Line(scope, .small)]
    }

    /// `weeks`, or `weekly windows` where one of the period's weeks ended early.
    static func weekGrain(_ s: ToolSummary) -> Grain {
        (s.weeklyRecord?.endedEarly ?? false) ? .weeklyWindow : .week
    }

    static func weeklyCell(_ s: ToolSummary, dates: PageDates) -> Cell {
        guard !s.weeksUnread else { return unreadCell() }
        let grain = weekGrain(s)
        let earlier = s.limits?.unplacedWeekly
        // Only the earlier line: it stands alone, and no week is said to have ended.
        var lines = limitLines(s.weeklyRecord, grain: grain,
                               none: earlier == nil ? "No \(grain.window) ended in this period" : "", dates: dates)
        if let earlier {
            lines.append(Line("Earlier reading: \(reading(earlier.highestPct)) on "
                              + dates.monthDayInPeriodYear(earlier.highestAt), .small))
        }
        return Cell(lines)
    }

    /// The provider's month-long window where one ended in the period, else the calendar month.
    /// The calendar month adds one small line beside a provider window when it was reached.
    static func monthlyCell(_ s: ToolSummary, dates: PageDates) -> Cell {
        let none = "No \(Grain.month.window) ended in this period"
        var lines: [Line]
        if let window = s.record(.monthWindow) {
            lines = limitLines(window, grain: .month, none: none, dates: dates)
        } else if s.readingsUnread {
            lines = [Line(unreadSentence, .value)]
        } else if let pool = s.record(.monthPool) {
            return Cell(limitLines(pool, grain: .month, none: none, dates: dates))
        } else if s.stopsUnread {
            // The calendar month rests on the stop record: not known, never "no month".
            return unreadCell()
        } else {
            return Cell(limitLines(nil, grain: .month, none: none, dates: dates))
        }
        if let pool = s.record(.monthPool), !pool.reached.isEmpty {
            lines.append(Line("Calendar-month limit reached \(times(pool.reached.count))", .small))
        }
        return Cell(lines)
    }

    /// `Reached in 3 windows`, then `Last window at 100% ended Dec 10`; else `Highest reading 88%`.
    /// No denominator.
    static func fiveHourCell(_ s: ToolSummary, dates: PageDates) -> Cell {
        guard !s.readingsUnread else { return unreadCell() }
        guard let record = s.record(.fiveHour) else {
            return Cell([Line("No 5-hour window ended in this period", .value)])
        }
        let reached = record.reached.count
        if reached > 0, let last = record.lastReachedEnd {
            return Cell([Line("Reached in \(reached) \(reached == 1 ? "window" : "windows")", .value),
                         Line("Last window at 100% ended \(dates.monthDayInPeriodYear(last))", .detail)])
        }
        guard let high = record.highestOther else { return .empty }
        return Cell([Line("Highest reading \(reading(high))", .value)])
    }

    // MARK: - Unavailable

    /// `4 times · last Dec 10`, then `About 4h 5m in total` or `Total duration unknown`. The other
    /// tool: what its record allows.
    static func unavailableCell(_ s: ToolSummary, dates: PageDates) -> Cell {
        guard !s.stopsUnread else { return unreadCell() }
        guard let closed = s.closed else { return Cell([Line(noAccessRecords, .small)]) }
        guard closed.stops > 0 else {
            // Compared as instants: a record starting at noon on the period's first day starts inside it.
            if let from = s.limits?.coverage.stopsFrom, from > s.start {
                return Cell([Line("\(noneRecorded) since \(dates.monthDayInPeriodYear(from))", .small)])
            }
            return Cell([Line(noneRecorded, .small)])
        }
        let count = capitalised(times(closed.stops))
        let first: String
        switch (closed.stops, closed.lastAt.map(dates.monthDayInPeriodYear)) {
        case (1, let day?): first = "\(count) · \(day)"
        case (_, let day?): first = "\(count) · last \(day)"
        case (_, nil): first = count
        }
        let total = closed.closedSeconds.map { "\(length($0)) in total" } ?? "Total duration unknown"
        return Cell([Line(first, .value), Line(total, .detail)])
    }

    static func capitalised(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    // MARK: - Coverage

    /// The lines under a tool's name: where a record it rests on starts inside the period.
    /// `Weekly readings since Sep 13`, `Access records since Dec 16`; each on its own, both on the
    /// same date too. A failed source gives no date. A date in another year than the period's last
    /// day carries its year.
    static func coverageLines(_ s: ToolSummary, dates: PageDates, unavailableRow: Bool) -> [String] {
        // The access record's failure shows in the Unavailable row when there is one; else here.
        if s.stopsUnread, !unavailableRow { return coverageDates(s, dates: dates) + [accessUnreadLine] }
        return coverageDates(s, dates: dates)
    }

    static func coverageDates(_ s: ToolSummary, dates: PageDates) -> [String] {
        guard let coverage = s.limits?.coverage else { return [] }
        var lines: [String] = []
        if !s.weeksUnread, let from = coverage.readingsFrom, from > s.start {
            lines.append("Weekly readings since \(dates.monthDayInPeriodYear(from))")
        }
        if !s.stopsUnread, let from = coverage.stopsFrom, from > s.start {
            lines.append("Access records since \(dates.monthDayInPeriodYear(from))")
        }
        return lines
    }

    // MARK: - Changes

    /// At most two summaries per tool: the plan's and the account's. The plan's counts of finished
    /// weeks sit under the plan summary, outside that cap.
    static func changesCell(_ s: ToolSummary, dates: PageDates) -> Cell {
        guard !s.changesUnread else { return unreadCell() }
        let changes = s.shownChanges
        guard !changes.isEmpty else { return .empty }
        let plans = changes.filter { $0.kind == .planChanged }.sorted { $0.at < $1.at }
        let accounts = changes.filter { $0.kind == .accountSwitched }.sorted { $0.at < $1.at }
        var out: [Line] = []
        if let newest = plans.last {
            let buckets = planBuckets(s, changes: plans)
            // The plans named are the newest change's and the weeks counted.
            let names = PlanNames(changes: [newest], counted: buckets.map { Array($0.onPlan.keys) } ?? [],
                                  tool: s.tool)
            let move = "\(names.name(newest.oldValue)) → \(names.name(newest.newValue))"
            let day = dates.monthDayInPeriodYear(newest.at)
            out.append(Line(plans.count == 1 ? "Plan changed \(move) on \(day)"
                                             : "Plan changed \(times(plans.count)) · last \(move) on \(day)", .value))
            out += buckets.map { planCountLines($0, names: names, several: plans.count > 1) } ?? []
        }
        if let newest = accounts.last {
            let day = dates.monthDayInPeriodYear(newest.at)
            out.append(Line(accounts.count == 1 ? "Account changed on \(day)"
                                                : "Account changed \(times(accounts.count)) · last \(day)", .value))
        }
        return Cell(out)
    }

    /// The period's finished weeks, each in one bucket: wholly on one plan, spanning a change, or
    /// on a plan not known. `left`: the plans left in the period that hold a week, oldest change
    /// first. Nil without a plan change, or where the weeks were not read.
    struct PlanBuckets {
        let total: Int
        let onPlan: [String: Int]
        let spanned: Int
        /// Every week that spanned a change holds the one change the cell names.
        let spannedTheNamedChange: Bool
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
        // A week's flag covers the whole week, which can start before the period and so before
        // the first change listed: only a week holding the one named change spanned `the change`.
        var named = planChanges.count == 1
        for week in weeks {
            if week.planChangedInside == true {
                spanned += 1
                if let only = planChanges.first, !(week.start <= only.at && only.at < week.actualEnd) { named = false }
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
        return PlanBuckets(total: weeks.count, onPlan: onPlan, spanned: spanned, spannedTheNamedChange: named,
                           unknown: unknown, left: left)
    }

    /// The plan counts under the plan summary, over the period's finished weeks: `3 of the 12
    /// finished weeks were on Pro` for each plan left, then the weeks that spanned a change, then
    /// those whose plan is not known.
    static func planCountLines(_ b: PlanBuckets, names: PlanNames, several: Bool) -> [Line] {
        var lines: [Line] = []
        for plan in b.left {
            let n = b.onPlan[plan] ?? 0
            if b.total == 1 {
                lines.append(Line("The 1 finished week was on \(names.name(plan))", .small))
                continue
            }
            lines.append(Line("\(n) of the \(b.total) finished weeks \(n == 1 ? "was" : "were") on "
                              + names.name(plan), .small))
        }
        if b.spanned > 0 {
            let change = several || !b.spannedTheNamedChange ? "a plan change" : "the change"
            lines.append(Line(b.spanned == 1 ? "1 week spanned \(change)" : "\(b.spanned) weeks spanned \(change)",
                              .small))
        }
        if b.unknown > 0 {
            lines.append(Line(b.unknown == 1 ? "Plan not known for 1 finished week"
                                             : "Plan not known for \(b.unknown) finished weeks", .small))
        }
        return lines
    }

    /// How a plan is named in one tool's Changes cell. Every plan the cell names (both sides of the
    /// shown plan change, and each plan a week is counted on) is taken together: where any two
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
