import Foundation
import KvotarCore

// The History page's Work table (docs/spec/history-v2.md, "The Work table"). Nothing is added up
// across the two tools.
extension HistoryDisplay {

    static let squaresNoteLine = "Brighter squares mean more tokens for that tool."
    static let squaresKeyWords = HistoryPage.SquaresKey(less: "Less", more: "More")
    static let valueSmallLine = "at API rates · not a bill"

    static func workRows(_ tools: [ToolSummary], period: HistoryPeriod, dates: PageDates,
                         pricesCheckedOn: String?) -> [HistoryPage.Row] {
        let priced = pricesCheckedOn.flatMap(PageDates.stampDay) != nil && valueShown(tools)
        func row(_ label: String, _ cell: (HistoryWorkFacts.Work, ToolSummary) -> Cell) -> HistoryPage.Row {
            HistoryPage.Row(label: label, cells: tools.map { s in s.work.map { cell($0, s) } ?? .empty })
        }
        let tokens = HistoryPage.Row(label: pageTokensLabel, cells: tools.map { s in
            guard let work = s.work else {
                return Cell([Line(s.workUnread ? unreadSentence : noLocalWork, .value)])
            }
            return tokensCell(work, period: period)
        })
        var rows = [tokens]
        if priced {
            // Per cell too: a tool whose work no rate priced shows no value, never `$0.00`.
            rows.append(row(pageValueLabel) { work, _ in
                guard work.value > 0 else { return .empty }
                return Cell([Line(recapDollars(work.value), .figure), Line(valueSmallLine, .small)])
            })
        }
        let days = row(pageActiveDaysLabel) { work, s in activeDaysCell(work, s, period: period, dates: dates) }
        if period == .twelveMonths {
            // A block only for a tool with work: one with none is no block, not a name alone.
            let blocks = tools.indices.compactMap { i -> HistoryPage.Across? in
                let s = tools[i]
                guard let work = s.work else { return nil }
                return HistoryPage.Across(tool: s.tool, name: s.name, lines: days.cells[i].lines,
                                          grid: yearGrid(work, s, dates: dates))
            }
            rows.append(HistoryPage.Row(label: days.label, cells: days.cells, across: blocks))
        } else {
            rows.append(days)
        }
        rows += [
            row(pageTopProjectsLabel) { work, _ in
                Cell(work.topProjects.prefix(3).map {
                    Line.ranked($0.name.map(DisplayFormatter.projectName) ?? noProjectLabel, Fmt.tokens($0.tokens))
                })
            },
            row(pageTopModelsLabel) { work, _ in
                Cell(work.topModels.prefix(2).map {
                    Line.ranked($0.name.map(DisplayFormatter.modelDisplayName) ?? LocalActivitySection.unknownModelName,
                                Fmt.tokens($0.tokens))
                })
            },
            row(pageSessionsLabel) { work, s in sessionsCell(work, tool: s.tool) },
        ]
        // A row with nothing in any column (no tool's work was read, or none has work) is a label
        // alone: it leaves the table. Tokens stays, to say why.
        return rows.enumerated().filter { i, row in
            i == 0 || row.cells.contains { !$0.lines.isEmpty || !$0.squares.isEmpty }
        }.map(\.element)
    }

    /// `the 30 days before`.
    static func before(_ period: HistoryPeriod) -> String { "the \(period.label) before" }

    static func tokensCell(_ work: HistoryWorkFacts.Work, period: HistoryPeriod) -> Cell {
        var lines = [Line(Fmt.tokens(work.tokens), .figure)]
        if let change = changeLine(now: work.tokens, comparison: work.comparison, period: period) {
            lines.append(Line(change, .detail))
        }
        return Cell(lines)
    }

    /// `↑ 12% vs the 30 days before`; nil where the two ranges may not be compared, or the range
    /// before held no work.
    static func changeLine(now: Int, comparison: HistoryWorkFacts.Comparison?, period: HistoryPeriod) -> String? {
        guard let before = comparison?.previousTokens, before > 0 else { return nil }
        // Exact whole-number arithmetic on the two counts, so no figure drifts at a boundary and
        // none traps: every product is taken at full width (two words), and the rounded figure
        // is a full-width division. Under 1 %, over 999 % and the half-way rounding are decided so.
        let size = now >= before ? UInt(now - before) : UInt(before - now)
        let base = UInt(before)
        func wide(_ a: UInt, _ b: UInt) -> (UInt, UInt) {
            let product = a.multipliedFullWidth(by: b)
            return (product.high, product.low)
        }
        guard wide(size, 100) >= wide(base, 1) else { return "About the same as \(Self.before(period))" }
        let arrow = now > before ? "↑" : "↓"
        let figure: String
        if wide(size, 100) > wide(base, 999) {
            figure = "over 999%"
        } else {
            // round(size × 100 / base) = ⌊(size × 200 + base) / (base × 2)⌋. The quotient is at most
            // 999, and base × 2 fits one word since base is a positive Int.
            let (high, low) = wide(size, 200)
            let (sum, carry) = low.addingReportingOverflow(base)
            let pct = (base * 2).dividingFullWidth((high: high + (carry ? 1 : 0), low: sum)).quotient
            figure = "\(pct)%"
        }
        return "\(arrow) \(figure) vs \(Self.before(period))"
    }

    /// `24 of 30 days`, the squares on `7 days` and `30 days`, then `Busiest Wed Dec 9`; on
    /// `12 months`, `Busiest month Oct · busiest week Oct 11 – 17`.
    static func activeDaysCell(_ work: HistoryWorkFacts.Work, _ s: ToolSummary, period: HistoryPeriod,
                               dates: PageDates) -> Cell {
        let n = work.activeDays
        var lines: [Line]
        if s.covered == true, let total = s.workFacts?.daysInRange {
            lines = [Line("\(n) of \(total) days", .value)]
        } else {
            lines = [Line(n == 1 ? "1 day" : "\(n) days", .value)]
        }
        if period == .twelveMonths {
            if let busiest = busiestMonthAndWeek(work, s, dates: dates) { lines.append(Line(busiest, .detail)) }
        } else if let busiest = work.busiestDay {
            lines.append(Line("Busiest \(dates.weekdayMonthDay(busiest.start))", .detail))
        }
        let squares = period == .twelveMonths ? [] : daySquares(work, s, dates: dates).map(\.square)
        return Cell(lines, squares: squares)
    }

    /// `12 months`: `Busiest month Oct · busiest week Oct 11 – 17`. The month is the calendar
    /// month with the most tokens in the period, a month cut by the period's edges counting what
    /// lies inside it, named with its year where the period holds that month name twice. The
    /// week is the year grid's Sunday-to-Saturday column with the most tokens, written as its
    /// first and last day inside the period (`Dec 27 – Jan 2`; one day where the column holds
    /// one). Ties go to the most recent. Nil with no work.
    static func busiestMonthAndWeek(_ work: HistoryWorkFacts.Work, _ s: ToolSummary,
                                    dates: PageDates) -> String? {
        let calendar = dates.calendar
        var months: [Date: Int] = [:], weeks: [Date: Int] = [:]
        for day in work.days where day.tokens > 0 {
            let start = calendar.startOfDay(for: day.start)
            if let month = calendar.date(from: calendar.dateComponents([.year, .month], from: start)) {
                months[month, default: 0] += day.tokens
            }
            let back = calendar.component(.weekday, from: start) - 1
            if let sunday = calendar.date(byAdding: .day, value: -back, to: start).map(calendar.startOfDay) {
                weeks[sunday, default: 0] += day.tokens
            }
        }
        let latest = { (a: (key: Date, value: Int), b: (key: Date, value: Int)) in (a.value, a.key) < (b.value, b.key) }
        guard let month = months.max(by: latest)?.key, let sunday = weeks.max(by: latest)?.key else { return nil }

        // The period's own days, so the week is cut where the period is.
        let period = daySquares(work, s, dates: dates).map(\.day)
        let saturday = calendar.date(byAdding: .day, value: 6, to: sunday).map(calendar.startOfDay) ?? sunday
        let first = max(sunday, period.first ?? sunday), last = min(saturday, period.last ?? saturday)
        let week: String
        if calendar.isDate(first, inSameDayAs: last) {
            week = dates.monthDay(first)
        } else if calendar.isDate(first, equalTo: last, toGranularity: .month) {
            week = "\(dates.monthDay(first)) – \(calendar.component(.day, from: last))"
        } else {
            week = "\(dates.monthDay(first)) – \(dates.monthDay(last))"
        }

        let name = dates.monthShort(month)
        let twice = Set(period.compactMap { calendar.date(from: calendar.dateComponents([.year, .month], from: $0)) })
            .filter { dates.monthShort($0) == name }.count > 1
        let monthText = twice ? "\(name) \(calendar.component(.year, from: month))" : name
        return "Busiest month \(monthText) · busiest week \(week)"
    }

    // MARK: - Squares

    /// One square per local day of the period, oldest first. A day with work is filled, 1 to 4
    /// against the tool's busiest day; a day the records cover without work is outlined; a day
    /// before the records start without work is blank.
    static func daySquares(_ work: HistoryWorkFacts.Work, _ s: ToolSummary,
                           dates: PageDates) -> [(day: Date, square: HistoryPage.DaySquare)] {
        guard let facts = s.workFacts else { return [] }
        let calendar = dates.calendar
        let first = calendar.startOfDay(for: facts.start)
        let tokens = Dictionary(work.days.map { (calendar.startOfDay(for: $0.start), $0.tokens) },
                                uniquingKeysWith: +)
        let busiest = tokens.values.max() ?? 0
        let recordsFrom = facts.recordsFrom.map(calendar.startOfDay)
        var out: [(Date, HistoryPage.DaySquare)] = []
        for i in 0..<facts.daysInRange {
            guard let day = calendar.date(byAdding: .day, value: i, to: first).map(calendar.startOfDay) else { continue }
            let tip = dates.weekdayMonthDay(day)
            if let t = tokens[day], t > 0, busiest > 0 {
                out.append((day, HistoryPage.DaySquare(.filled(level: level(t, of: busiest)),
                                                       tip: "\(tip) · \(Fmt.tokens(t))")))
            } else if facts.isCovered || (recordsFrom.map { day >= $0 } ?? false) {
                out.append((day, HistoryPage.DaySquare(.outlined, tip: "\(tip) · no work")))
            } else {
                out.append((day, .blank))
            }
        }
        return out
    }

    /// 1 to 4: under a quarter of the busiest day's tokens is 1, a quarter up to a half 2, a half
    /// up to three quarters 3, and from three quarters to the busiest day 4.
    static func level(_ tokens: Int, of busiest: Int) -> Int {
        guard busiest > 0 else { return 1 }
        return min(4, Int(4 * Double(tokens) / Double(busiest)) + 1)
    }

    /// `12 months`: the day squares as weeks, Sunday first, with month names over the columns and
    /// `Mon` `Wed` `Fri` beside the rows. Nil: no squares to draw.
    static func yearGrid(_ work: HistoryWorkFacts.Work, _ s: ToolSummary,
                         dates: PageDates) -> HistoryPage.DayGrid? {
        let days = daySquares(work, s, dates: dates)
        guard let first = days.first else { return nil }
        let calendar = dates.calendar
        // Weeks start on Sunday, as the familiar contribution calendar draws them.
        let lead = calendar.component(.weekday, from: first.day) - 1
        var cells = Array(repeating: HistoryPage.DaySquare.blank, count: lead) + days.map(\.square)
        cells += Array(repeating: .blank, count: (7 - cells.count % 7) % 7)
        let weeks = stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0 ..< $0 + 7]) }
        var months: [HistoryPage.DayGrid.Label] = []
        for (i, entry) in days.enumerated() {
            let column = (lead + i) / 7
            let date = calendar.component(.day, from: entry.day)
            let sunday = calendar.component(.weekday, from: entry.day) == 1
            guard i == 0 || (sunday && date <= 7) else { continue }
            months.append(.init(column, dates.monthShort(entry.day)))
        }
        // The first column's month gives way to the next one when they would overlap.
        if months.count > 1, months[1].index - months[0].index < 3 { months.removeFirst() }
        return HistoryPage.DayGrid(weeks: weeks, months: months,
                                   weekdays: [.init(1, "Mon"), .init(3, "Wed"), .init(5, "Fri")])
    }

    /// A whole count with a thousands separator: `1,164`.
    static func groupedCount(_ count: Int) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        f.groupingSeparator = ","
        return f.string(from: NSNumber(value: count)) ?? "\(count)"
    }

    /// `164 sessions`, the count grouped like other whole numbers (`1,164 sessions`); Codex counts
    /// threads.
    static func sessionsCell(_ work: HistoryWorkFacts.Work, tool: Tool) -> Cell {
        let noun = tool == .codex ? "thread" : "session"
        return Cell([Line("\(groupedCount(work.sessions)) \(work.sessions == 1 ? noun : noun + "s")", .small)])
    }

    /// Whole dollars at the page's scale (`$129`, `$1,204`), cents below ten dollars (`$4.20`) where
    /// rounding would erase the figure. Est. token value is USD by definition (§6.1).
    static func recapDollars(_ value: Double) -> String {
        guard value >= 10 else { return Fmt.dollarValue(value) }
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        f.groupingSeparator = ","
        f.maximumFractionDigits = 0
        return "$" + (f.string(from: NSNumber(value: value.rounded())) ?? "\(Int(value.rounded()))")
    }
}
