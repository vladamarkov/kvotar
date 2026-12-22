import Foundation
import KvotarCore

// The History page's Work table (docs/spec/history-v2.md, "The Work table"). Nothing is added up
// across the two tools.
extension HistoryDisplay {

    static func workRows(_ tools: [ToolSummary], period: HistoryPeriod, dates: PageDates,
                         pricesCheckedOn: String?) -> [HistoryPage.Row] {
        let priced = pricesCheckedOn.flatMap(PageDates.stampDay) != nil
        func row(_ label: String, _ cell: (HistoryWorkFacts.Work, ToolSummary) -> Cell) -> HistoryPage.Row {
            HistoryPage.Row(label: label, cells: tools.map { s in s.work.map { cell($0, s) } ?? .empty })
        }
        let tokens = HistoryPage.Row(label: pageTokensLabel, cells: tools.map { s in
            guard let work = s.work else {
                return Cell([Line(s.workUnread ? unreadSentence : noLocalWork, .value)])
            }
            return tokensCell(work, period: period)
        })
        return [
            tokens,
            row(pageActiveDaysLabel) { work, s in activeDaysCell(work, s, period: period, dates: dates) },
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
            row(pageSessionsLabel) { work, s in sessionsCell(work, tool: s.tool, priced: priced) },
        ]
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

    static func activeDaysCell(_ work: HistoryWorkFacts.Work, _ s: ToolSummary, period: HistoryPeriod,
                               dates: PageDates) -> Cell {
        let n = work.activeDays
        var lines: [Line]
        if s.covered == true, let total = s.workFacts?.daysInRange {
            lines = [Line("\(n) of \(total) days", .value)]
        } else {
            lines = [Line(n == 1 ? "1 day" : "\(n) days", .value)]
        }
        if period != .twelveMonths, let busiest = work.busiestDay {
            lines.append(Line("Busiest \(dates.weekdayMonthDay(busiest.start))", .detail))
        }
        return Cell(lines)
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

    /// `164 sessions · est. token value $1,460`, the count grouped like other whole numbers
    /// (`1,164 sessions`); Codex counts threads. With no price table, the count alone.
    static func sessionsCell(_ work: HistoryWorkFacts.Work, tool: Tool, priced: Bool) -> Cell {
        let noun = tool == .codex ? "thread" : "session"
        var text = "\(groupedCount(work.sessions)) \(work.sessions == 1 ? noun : noun + "s")"
        if priced {
            text += " · est. token value \(work.valueIsApproximate ? "≈ " : "")\(recapDollars(work.value))"
        }
        return Cell([Line(text, .small)])
    }
}
