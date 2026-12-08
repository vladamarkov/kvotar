import Foundation
import KvotarCore

// The Usage breakdown section's view switch, product view and no-split lines
// (docs/spec/usage-breakdown.md, "Two views", "By product", "When there is no split", "Hover
// cards", "The off switch"), as typed render data. Pure over the split the reading on screen
// resolved for the selected week (`PeriodReports.currentProducts`), the picked view, the hidden
// setting, the tool and an injected clock. Every figure is the provider's: the total is never a
// sum of rows, and nothing here looks anything up.

extension DisplayFormatter {

    /// What the product half of the section adds for one render.
    struct ProductParts: Equatable {
        var view: LocalActivitySection.View = .project
        var viewSwitch: LocalActivitySection.View?
        var byProjectCard: String?
        var noSplitLine: String?
        var productView: LocalActivitySection.ProductView?
    }

    /// The view, the switch, the no-split line and the product view of `period`.
    ///
    /// - With the setting off: nothing; the project view is drawn with no switch and no line.
    /// - A week with a split (Claude): the switch, and the picked view, products when nothing
    ///   was picked.
    /// - A known week with no split (`ProductSplit.none`): the tool's line, no switch.
    /// - Anything else (an assumed week, a split that could not be resolved, spans still unknown,
    ///   a period that cannot have a split): nothing, the project view exactly as it is.
    static func productParts(tool: Tool, period: LocalReportPeriod, products: ProductSplit?,
                             picked: LocalActivitySection.View?, enabled: Bool,
                             now: Date) -> ProductParts {
        guard enabled, let products else { return ProductParts() }
        switch products {
        case .none:
            return ProductParts(noSplitLine: noSplitLine(tool: tool, period: period))
        case .live, .saved, .codexWeek:
            // Claude's split is live or saved; Codex's is a finished week of OpenAI's history,
            // on `Last week` only. Any other pairing has nothing to draw.
            let fits: Bool
            switch products {
            case .codexWeek: fits = tool == .codex && period == .lastWeek
            default: fits = tool == .claude
            }
            guard fits, let productView = productView(tool: tool, split: products,
                                                      now: now) else {
                return ProductParts()
            }
            let view = picked ?? .product
            return ProductParts(view: view, viewSwitch: view,
                                byProjectCard: ExplanationRegistry.card(.byProject, tool: tool),
                                productView: productView)
        case .assumedWeek, .unavailable:
            return ProductParts()
        }
    }

    /// The line a known week with no split shows above the project list. Codex's current week
    /// has none (maintainer, 2026-12-07): nothing can be shown there until the week ends, so it
    /// shows projects only, for every account.
    static func noSplitLine(tool: Tool, period: LocalReportPeriod) -> String? {
        switch (tool, period) {
        case (.claude, .thisWeek): return LocalActivitySection.claudeThisWeekNoSplit
        case (.claude, .lastWeek): return LocalActivitySection.claudeLastWeekNoSplit
        case (.codex, .lastWeek): return LocalActivitySection.codexLastWeekNoSplit
        default: return nil
        }
    }

    /// The bar, the total and the rows of a split; `nil` for a week with none.
    static func productView(tool: Tool, split: ProductSplit,
                            now: Date) -> LocalActivitySection.ProductView? {
        guard let source = split.rows else { return nil }
        let rows = source.enumerated().map { index, row in
            productRow(row, index: index, tool: tool)
        }
        // One segment per row with a usable limit figure, to scale against the whole weekly
        // limit; a segment too small to see is not drawn, and the bar never overflows.
        var segments: [LocalActivitySection.ProductSegment] = []
        var filled = 0.0
        for (index, row) in source.enumerated() {
            guard let limit = usableFigure(row.percentOfLimit) else { continue }
            let fraction = min(limit / 100, max(0, 1 - filled))
            guard fraction > 0 else { continue }
            filled += fraction
            segments.append(.init(palette: index, fraction: fraction))
        }

        var totalLeft: String?
        var totalRight: String?
        var card: ExplanationRegistry.CardText?
        var cardVariant: LiveVariant?
        switch split {
        case .live(let live):
            if let weekly = usableFigure(live.weeklyUsedPct) {
                let used = wholeNumber(weekly)
                totalLeft = "\(used)% used"
                totalRight = LocalActivitySection.productTotalTrailing
                cardVariant = .live
                card = ExplanationRegistry.productCardText(
                    .productTotal, variant: .live, tool: tool,
                    values: ["used": used,
                             "age": live.asOf.map { Fmt.spelledAge(now.timeIntervalSince($0)) }])
            }
        case .saved(let saved):
            if let weekly = usableFigure(saved.split.weeklyUsedPct) {
                let used = wholeNumber(weekly)
                let asOf = saved.split.asOf.map(Fmt.dayAndClock)
                totalLeft = asOf.map { "\(used)% used · split as of \($0)" }
                    ?? "\(used)% used · saved split"
                let meter = usableFigure(saved.lastMeterPct)
                let variant: LiveVariant
                if !saved.closed {
                    variant = .savedOpen
                } else if meter != nil, saved.lastMeterAt != nil {
                    variant = .savedClosed
                } else {
                    variant = .savedClosedNoMeter
                }
                cardVariant = variant
                card = ExplanationRegistry.productCardText(
                    .productTotal, variant: variant, tool: tool,
                    values: ["used": used, "asOf": asOf,
                             "meter": meter.map(wholeNumber),
                             "meterAt": saved.lastMeterAt.map(Fmt.clockOnDay)])
            }
        case .codexWeek(let week):
            if let weekly = usableFigure(week.report.usedPercent) {
                let used = wholeNumber(weekly)
                let weekEnd = week.report.endsAt.map(Fmt.dayMonth)
                totalLeft = "\(used)% used"
                totalRight = weekEnd.map { "week ending \($0)" }
                cardVariant = .codexWeek
                card = ExplanationRegistry.productCardText(
                    .productTotal, variant: .codexWeek, tool: tool,
                    values: ["used": used, "weekEnd": weekEnd,
                             "dataUpTo": week.report.dataAsOf.map(Fmt.dayMonth),
                             "approximate": week.report.approximate == true ? "" : nil])
            }
        default:
            break
        }
        return LocalActivitySection.ProductView(segments: segments, totalLeft: totalLeft,
                                                totalRight: totalRight, totalCardText: card,
                                                totalVariant: cardVariant, rows: rows)
    }

    /// One row: its value, and the card that explains the value on screen. A missing figure
    /// reads `— not reported` (E-30); a figure that cannot be used reads `—` with no card; a
    /// Claude reported zero beside a usage share above zero reads `<1%` with both figures
    /// (E-29); any other figure that rounds to zero reads `<1%` when it is above zero, `0%`
    /// otherwise; and a coding agent beside an ordinary value, a whole percent, opens the "every
    /// computer" card (E-28). A `<1%` with no E-29 card (Anthropic reported a positive fraction)
    /// is not an ordinary value, so that row is inert like every other row.
    static func productRow(_ row: WeeklySplit.Row, index: Int,
                           tool: Tool) -> LocalActivitySection.ProductRow {
        let name = row.displayName ?? productName(key: row.key, tool: tool)
        let site = LocalActivitySection.productRowSite(index)
        func make(_ value: String, _ element: ExplanationElement?, _ variant: LiveVariant?,
                  _ values: [String: String?] = [:]) -> LocalActivitySection.ProductRow {
            let card = element.flatMap { element in
                variant.flatMap {
                    ExplanationRegistry.productCardText(element, variant: $0, tool: tool,
                                                    values: values.merging(["product": name],
                                                                           uniquingKeysWith: { a, _ in a }))
                }
            }
            return .init(palette: index, name: name, product: row.key.map { .key($0) } ?? .name(name), value: value,
                         explanation: card == nil ? nil : element, cardText: card, site: site)
        }
        guard let raw = row.percentOfLimit else {
            return make(LocalActivitySection.notReportedValue, .productNotReported, .notReported)
        }
        guard let limit = usableFigure(raw) else {
            return make(LocalActivitySection.unusableValue, nil, nil)
        }
        let share = usableFigure(row.percentOfUsage)
        if limit.rounded() == 0 {
            if tool == .claude, limit == 0, let share, share > 0 {
                return make(LocalActivitySection.lessThanOneValue, .productLessThanOne,
                            .lessThanOne, ["share": shareNumber(share)])
            }
            if limit > 0 || (share ?? 0) > 0 {
                return make(LocalActivitySection.lessThanOneValue, nil, nil)
            }
        }
        let value = "\(wholeNumber(limit))%"
        return isCodingAgent(row, tool: tool) ? make(value, .productAgent, .agent) : make(value, nil, nil)
    }

    /// The whole-card variant of a product row's element, for the diagnostics snapshot.
    static func productRowVariant(_ element: ExplanationElement) -> LiveVariant? {
        switch element {
        case .productAgent: return .agent
        case .productLessThanOne: return .lessThanOne
        case .productNotReported: return .notReported
        default: return nil
        }
    }

    /// Whether a row is the coding agent itself: Claude's `Claude Code`; Codex's CLI, desktop
    /// app and exec.
    static func isCodingAgent(_ row: WeeklySplit.Row, tool: Tool) -> Bool {
        switch tool {
        case .claude: return row.key == "claude_code" || row.displayName == "Claude Code"
        case .codex: return ["cli", "desktop_app", "exec"].contains(row.key ?? "")
        }
    }

    /// A row's name when the provider sent only a key: Codex's surfaces by the spec's table
    /// (docs/spec/usage-breakdown.md, "By product"); any other key shows as sent.
    static func productName(key: String?, tool: Tool) -> String {
        guard let key else { return "" }
        guard tool == .codex else { return key }
        switch key {
        case "cli": return "Codex CLI"
        case "desktop_app": return "Codex desktop"
        case "exec": return "Codex exec"
        case "work_web": return "Work web"
        case "work_desktop": return "Work desktop"
        case "work_mobile": return "Work mobile"
        default: return key
        }
    }

    /// A provider figure that can be drawn: finite and not negative. Anything else is unusable,
    /// never zero and never "not reported".
    static func usableFigure(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }

    /// A whole number for a usable figure, however large, through a conversion that cannot trap.
    static func wholeNumber(_ value: Double) -> String {
        let rounded = value.rounded()
        return rounded == 0 ? "0" : String(format: "%.0f", rounded)
    }

    /// The usage share in E-29's sentence: whole, `<1` for a share above zero that rounds away.
    static func shareNumber(_ share: Double) -> String {
        share.rounded() == 0 && share > 0 ? "<1" : wholeNumber(share)
    }
}

// The product view's times use the popover's one clock style, `Fmt.clock` (`2:03 am`), like the
// header and the other cards, whatever the Mac's 12/24-hour setting.
extension Fmt {
    /// `11 Nov`: a Codex week's end and its data time, dates only.
    static func dayMonth(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d MMM"
        return f.string(from: date)
    }

    /// `Tue 10 Nov`.
    static func weekdayDayMonth(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE d MMM"
        return f.string(from: date)
    }

    /// `Tue 10 Nov, 2:03 am`: a saved split's own time.
    static func dayAndClock(_ date: Date) -> String {
        "\(weekdayDayMonth(date)), \(clock(date))"
    }

    /// `1:58 pm on Wed 11 Nov`: a closed week's last meter reading.
    static func clockOnDay(_ date: Date) -> String {
        "\(clock(date)) on \(weekdayDayMonth(date))"
    }

    /// `2 minutes ago`, spelled out, for the live split's card only: seconds under a minute,
    /// then minutes, hours and days, each `1 … ago` or `N …s ago`. A time ahead of now reads as
    /// no time at all past.
    static func spelledAge(_ seconds: TimeInterval) -> String {
        let s = seconds.isFinite ? max(0, seconds) : 0
        func phrase(_ n: Double, _ unit: String) -> String {
            let whole = n < 1e15 ? Int(n) : Int(1e15)
            return "\(whole) \(unit)\(whole == 1 ? "" : "s") ago"
        }
        if s < 60 { return phrase(s, "second") }
        if s < 3600 { return phrase(s / 60, "minute") }
        if s < 86_400 { return phrase(s / 3600, "hour") }
        return phrase(s / 86_400, "day")
    }
}
