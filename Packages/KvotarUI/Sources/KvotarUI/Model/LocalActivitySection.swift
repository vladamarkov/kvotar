import Foundation
import KvotarCore

/// The `USAGE BREAKDOWN · <PERIOD>` section, by project, and its `ESTIMATED VALUE` companion as
/// typed render data (docs/spec/usage-breakdown.md, "The section", "By project", "The Elsewhere
/// row"). Built once per render by `DisplayFormatter.localActivitySection` from the selected
/// period's local report and today's report (which alone feeds the value rows); views draw it
/// verbatim and aggregate nothing.
public struct LocalActivitySection: Sendable, Equatable {
    public static let titlePrefix = "USAGE BREAKDOWN"
    /// Between the title's parts, and before a dated week's dates.
    public static let titleSeparator = " · "
    public static let projectsHeading = "PROJECTS · TOKENS"
    public static let summaryLabel = "On this Mac"
    public static let valueTitle = "Estimated token value"
    /// The value disclosure's subtitle (item 14): what the figures are, visible while closed.
    public static let valueSubtitle = "Local usage at published API rates · USD"
    /// The breakdown disclosure's title (item 14). The full `USAGE BREAKDOWN · TODAY` title stays
    /// what VoiceOver reads for the period.
    public static let disclosureTitle = "Usage breakdown"
    /// The collapsed technical rows — recent local rate and cache hit (item 14).
    public static let tokenDetailsTitle = "Token details"
    public static let recentRateLabel = "Recent local rate"
    public static let cacheHitLabel = "Cache hit"
    public static let elsewhereLabel = "Elsewhere"
    public static let periodSwitchAccessibilityLabel = "Period"
    public static let loadingCopy = "Loading local activity…"
    public static let emptyCopy = "No local activity observed today"
    /// The nothing-recorded line of every period but `Today`, also for a window that has not
    /// started.
    public static let emptyPeriodCopy = "No local activity observed in this period"
    public static let unavailableCopy = "Local activity unavailable"
    public static let valueNote = "Based on published API rates in USD. Not your spend or bill."
    public static let organizationValueNote =
        "Based on published API rates in USD. Not your organization’s spend or bill."
    public static let noProjectName = "(no project)"
    public static let unknownModelName = "Unknown model"
    /// An unmapped Codex originator's row (STEP_197) — the `Unknown model` convention: the
    /// tokens are real and stay visible under an honest name.
    public static let unknownSurfaceName = "Unknown app"
    /// The constant `site`s the section's tagged elements report to the diagnostics walk. Never a
    /// project's name: a tagged element records its site and label into the bundle, and project
    /// paths are on the §17 never-store list (STEP_178).
    public static let surfacesSite = "local surfaces"
    public static let recencySite = "project recency"
    public static let titleSite = "usage breakdown title"
    public static let projectsSite = "projects heading"
    public static let elsewhereSite = "elsewhere"
    /// The view switch and the product view (docs/spec/usage-breakdown.md, "Two views", "By
    /// product", "When there is no split").
    public static let byProductLabel = "By product"
    public static let byProjectLabel = "By project"
    public static let viewSwitchAccessibilityLabel = "View"
    public static let productColumnHeading = "Product"
    public static let productValueHeading = "Weekly limit used"
    public static let productTotalTrailing = "of the weekly limit"
    public static let notReportedValue = "— not reported"
    public static let unusableValue = "—"
    public static let lessThanOneValue = "<1%"
    public static let claudeThisWeekNoSplit = "No product breakdown available for this week."
    public static let claudeLastWeekNoSplit = "No saved breakdown for last week."
    public static let codexLastWeekNoSplit = "No breakdown for last week."
    /// The sites of the product view's tagged elements: constant, or by position, never a
    /// product's name or figure.
    public static let byProjectButtonSite = "view switch by project"
    public static let byProductButtonSite = "view switch by product"
    public static let productBarSite = "product bar"
    public static let productTotalSite = "product total"
    public static func productRowSite(_ index: Int) -> String { "product row \(index + 1)" }
    /// The marker glyph itself — a neutral clock, never a status colour (REV-92 §2 decision 6).
    public static let recencyMarker = "◷"
    public static let recencyAccessibilityLabel = "Most recently observed activity"

    /// What the section can honestly show. Fresh-empty, loading and unavailable are different
    /// states (REV-92 §3), and a failed refresh over known data keeps the numbers with a dated
    /// qualifier rather than replacing them with a zero or another period's.
    public enum Availability: Sendable, Equatable {
        case loading
        /// A successful read that observed nothing in the period, or a window not started.
        case empty
        case available
        /// The read failed and nothing earlier is retained, or the period's bounds are unknown.
        case unavailable
        /// The read failed; the numbers shown are the last successful read's of the same period,
        /// dated `asOf`.
        case staleRetained(asOf: Date)
    }

    /// One step of the period switch.
    public struct Step: Sendable, Equatable {
        public let period: LocalReportPeriod
        /// `5-hour`, `Today`, `This week`, `Last week`, `This month`.
        public let label: String
        public let isSelected: Bool

        public init(period: LocalReportPeriod, label: String, isSelected: Bool) {
            self.period = period
            self.label = label
            self.isSelected = isSelected
        }
    }

    public struct ModelRow: Sendable, Equatable {
        public let name: String
        public let tokens: String
        public init(name: String, tokens: String) {
            self.name = name
            self.tokens = tokens
        }
    }

    /// One local app's row under the summary (STEP_197). Helper-thread tokens are already inside
    /// the app's figure; there is no subagent row.
    public struct SurfaceRow: Sendable, Equatable {
        /// `Desktop` / `CLI` / `IDE extension`, or `Unknown app`.
        public let name: String
        public let tokens: String
        /// The neutral clock marker: this app has the newest request in the period.
        public let isMostRecent: Bool

        public init(name: String, tokens: String, isMostRecent: Bool) {
            self.name = name
            self.tokens = tokens
            self.isMostRecent = isMostRecent
        }
    }

    public struct ProjectRow: Sendable, Equatable {
        /// The trailing folder, or `(no project)`.
        public let name: String
        /// The canonical stored path for the hover help; `nil` for `(no project)`.
        public let fullName: String?
        public let tokens: String
        /// The neutral clock marker: this project has the newest request in the period. Means
        /// *most recently observed usage*, never foreground focus or a running process.
        public let isMostRecent: Bool
        /// Empty on every period but `5-hour` and `Today`.
        public let models: [ModelRow]

        public init(name: String, fullName: String?, tokens: String, isMostRecent: Bool,
                    models: [ModelRow]) {
            self.name = name
            self.fullName = fullName
            self.tokens = tokens
            self.isMostRecent = isMostRecent
            self.models = models
        }

        /// One model whose amount is the project's own (item 14): the model keeps its name and
        /// drops the repeated figure — the project row already says it.
        public var modelRepeatsProjectAmount: Bool {
            models.count == 1 && models[0].tokens == tokens
        }
    }

    /// `N more projects`: on `Today` the link to that day's History; on every other period it
    /// expands the list in place, with the hidden rows already built here.
    public enum Overflow: Sendable, Equatable {
        case opensHistory(label: String)
        case expands(label: String, hidden: [ProjectRow])

        public var label: String {
            switch self {
            case .opensHistory(let label), .expands(let label, _): return label
            }
        }
    }

    /// The `Elsewhere` row at the foot of the project view: the estimate of the window or month
    /// the selected period measures.
    public struct ElsewhereRow: Sendable, Equatable {
        /// `≈4% of limit (est.)`, `<1% of limit (est.)`, `≈$12.40 (est.)`, or `—`.
        public let value: String
        /// E-07 (a window estimate and its `—` form) or E-19 (the monthly amount).
        public let explanation: ExplanationElement
        /// The card the row opens, resolved from the registry.
        public let card: String
        /// The card's live line, `nil` when it has none.
        public let live: String?

        public init(value: String, explanation: ExplanationElement, card: String, live: String?) {
            self.value = value
            self.explanation = explanation
            self.card = card
            self.live = live
        }
    }

    /// The section's two views. A period with a split opens on products.
    public enum View: Sendable, Equatable {
        case product
        case project
    }

    /// One product row: a colour chip, the name, a whole percent.
    /// A product row's identity: the provider's key when it sent one, else the name it shows. A
    /// key and a name are different identities even when they are the same text.
    public enum ProductIdentity: Sendable, Hashable {
        case key(String)
        case name(String)
    }

    public struct ProductRow: Sendable, Equatable {
        /// The card exactly as the row hands it to its hover target: the whole card as its
        /// body, never a "left · used" bridge line (a product's share is not a gauge).
        var cardContent: ExplanationCardContent? {
            cardText.map { ExplanationCardContent(body: $0.text, bodyText: $0) }
        }

        /// The row's colour, by its position in the provider's order; the same for its chip and
        /// its bar segment.
        public let palette: Int
        /// The provider's display name, else its key as sent.
        public let name: String
        /// Which product the row is: the provider's key, else its name, never confused with each
        /// other. A pin on the row belongs to this product, so another product moving into the
        /// same place releases it. Kept in memory only; diagnostics record the row by its position.
        public let product: ProductIdentity
        /// `12%`, `0%`, `<1%`, `— not reported`, or `—` for a figure that cannot be used.
        public let value: String
        /// E-28, E-29 or E-30; `nil` when the row is inert.
        public let explanation: ExplanationElement?
        /// The row's whole card: the template's markup with the product's name kept apart as
        /// literal text; `nil` when inert.
        public let cardText: ExplanationRegistry.CardText?
        /// The row's hover site, by position.
        public let site: String

        /// The card as plain text, the name filled in as sent.
        public var card: String? { cardText?.text }

        public init(palette: Int, name: String, product: ProductIdentity? = nil, value: String,
                    explanation: ExplanationElement?, cardText: ExplanationRegistry.CardText?,
                    site: String) {
            self.palette = palette
            self.name = name
            self.product = product ?? .name(name)
            self.value = value
            self.explanation = explanation
            self.cardText = cardText
            self.site = site
        }
    }

    /// One bar segment: a row's share of the whole weekly limit.
    public struct ProductSegment: Sendable, Equatable {
        public let palette: Int
        /// The segment's width as a fraction of the bar, already clamped to the bar.
        public let fraction: Double

        public init(palette: Int, fraction: Double) {
            self.palette = palette
            self.fraction = fraction
        }
    }

    /// The product view: a bar against the whole weekly limit, the provider's total, the column
    /// heading and one row per product.
    public struct ProductView: Sendable, Equatable {
        /// The total's card exactly as the bar and the total hand it to their hover targets,
        /// with no bridge line.
        var totalCardContent: ExplanationCardContent? {
            totalCardText.map { ExplanationCardContent(body: $0.text, bodyText: $0) }
        }

        public let segments: [ProductSegment]
        /// `46% used`, or `46% used · split as of Tue 10 Nov, 2:03 am`; `nil` when the split
        /// came with no weekly percent.
        public let totalLeft: String?
        /// `of the weekly limit` for a live split; `nil` otherwise.
        public let totalRight: String?
        /// E-27's whole card, on the bar and the total; `nil` with no total.
        public let totalCardText: ExplanationRegistry.CardText?
        /// That card as plain text.
        public var totalCard: String? { totalCardText?.text }
        /// Which E-27 card that is, for the diagnostics snapshot (which records the template,
        /// never the filled card).
        public let totalVariant: LiveVariant?
        public let rows: [ProductRow]

        public init(segments: [ProductSegment], totalLeft: String?, totalRight: String?,
                    totalCardText: ExplanationRegistry.CardText?, totalVariant: LiveVariant? = nil,
                    rows: [ProductRow]) {
            self.segments = segments
            self.totalLeft = totalLeft
            self.totalRight = totalRight
            self.totalCardText = totalCardText
            self.totalVariant = totalCardText == nil ? nil : totalVariant
            self.rows = rows
        }
    }

    /// The selected period.
    public let period: LocalReportPeriod
    /// `USAGE BREAKDOWN · LAST WEEK`, without dates.
    public let titleName: String
    /// `27 NOV–4 DEC`: the dates of a dated week (an assumed `Last week`, a recorded week shorter
    /// than seven days), drawn after the name as a quieter run; `nil` otherwise.
    public let titleDates: String?
    /// The full title, dates included: what is spoken and recorded.
    public var title: String {
        titleDates.map { titleName + Self.titleSeparator + $0 } ?? titleName
    }
    /// The popover header's dates (item 14, hands-on review): the inclusive local dates of a week
    /// whose bounds are known, drawn compact at the end of the title row and spoken in full.
    public struct HeaderDates: Sendable, Equatable {
        /// `Dec 10–16`, `Nov 28–Dec 4`, `Dec 4`.
        public let text: String
        /// `December 10 to December 16`.
        public let spoken: String

        public init(text: String, spoken: String) {
            self.text = text
            self.spoken = spoken
        }
    }
    /// `This week` through its known reset, `Last week` as read — ordinary, short, gapped or
    /// assumed; `nil` for every other period and whenever the bounds are not known.
    public let headerDates: HeaderDates?
    /// What VoiceOver reads for the title row: `Usage breakdown, This week, December 10 to
    /// December 16`.
    public var spokenTitle: String {
        ([Self.disclosureTitle, Self.label(for: period)] + [headerDates?.spoken].compactMap { $0 })
            .joined(separator: ", ")
    }
    /// The title's card, on every period (`ExplanationRegistry.breakdownTitleCard`); a week's
    /// follows its dates, its view and whether a provider split exists.
    public let titleCard: String?
    /// The period switch, in order.
    public let steps: [Step]
    public let availability: Availability
    /// The loading / empty / unavailable / no-record line in place of the summary, or the dated
    /// qualifier under kept totals; `nil` when live.
    public let statusCopy: String?
    /// `On this Mac` → `1.2M tokens · 3 sessions`, with the E-23 card and its live line.
    public let summary: LabeledRow?
    /// `since the limit reset on 1 Nov`, on `This month` only.
    public let sinceLine: String?
    /// The recent rate and cache hit rows are drawn on `5-hour` and `Today` only.
    public let showsRateRows: Bool
    /// `~2.3k tokens/min`, or `—` when no rate is current (older than the 2-minute horizon).
    public let recentRate: String
    /// `71%`, or `—` on a zero denominator.
    public let cacheHit: String
    /// The period's local apps, tokens descending (STEP_197). **Empty unless there are two or
    /// more**, the tool is Codex and the period is `5-hour` or `Today`.
    public let surfaces: [SurfaceRow]
    /// The top five projects by tokens.
    public let projects: [ProjectRow]
    /// The `PROJECTS · TOKENS` heading's card.
    public let projectsCard: String?
    /// Grouped rows not shown.
    public let moreCount: Int
    public let overflow: Overflow?
    public let elsewhere: ElsewhereRow?
    /// `Today` / `7-day` / `30-day` in USD; `—` where unknown. Never follows the period.
    public let valueRows: [LabeledRow]
    public let valueNote: String
    /// The newest request in the period — evidence recency, not collector health.
    public let lastEventAt: Date?
    /// When the shown report was read.
    public let readAt: Date?
    /// The figures are the live account's own sessions (decision record 0006): true for an
    /// identified account of either tool, so the summary's card says how activity is grouped.
    public let groupedByAccount: Bool
    /// The view drawn: products only when the period has a split and the setting is on.
    public let view: View
    /// The `By product | By project` switch, drawn only in a period that has a split; `nil`
    /// otherwise and with the setting off.
    public let viewSwitch: View?
    /// The `By project` button's card (E-26); `nil` without a switch.
    public let byProjectCard: String?
    /// The line above the project list of a known week with no split; `nil` otherwise.
    public let noSplitLine: String?
    /// The product view, built whenever the period has a split; drawn only in `View.product`.
    public let productView: ProductView?

    public init(period: LocalReportPeriod = .today, title: String? = nil,
                titleDates: String? = nil, headerDates: HeaderDates? = nil,
                titleCard: String? = nil, steps: [Step] = [],
                availability: Availability, statusCopy: String?, summary: LabeledRow?,
                sinceLine: String? = nil, showsRateRows: Bool = true,
                recentRate: String, cacheHit: String, surfaces: [SurfaceRow] = [],
                projects: [ProjectRow], projectsCard: String? = nil, moreCount: Int,
                overflow: Overflow? = nil, elsewhere: ElsewhereRow? = nil,
                valueRows: [LabeledRow], valueNote: String,
                lastEventAt: Date?, readAt: Date?, groupedByAccount: Bool = false,
                view: View = .project, viewSwitch: View? = nil, byProjectCard: String? = nil,
                noSplitLine: String? = nil, productView: ProductView? = nil) {
        self.period = period
        self.titleName = title ?? Self.title(for: period)
        self.titleDates = titleDates
        self.headerDates = headerDates
        self.titleCard = titleCard
        self.steps = steps
        self.availability = availability
        self.statusCopy = statusCopy
        self.summary = summary
        self.sinceLine = sinceLine
        self.showsRateRows = showsRateRows
        self.recentRate = recentRate
        self.cacheHit = cacheHit
        self.surfaces = surfaces
        self.projects = projects
        self.projectsCard = projectsCard
        self.moreCount = moreCount
        self.overflow = overflow
        self.elsewhere = elsewhere
        self.valueRows = valueRows
        self.valueNote = valueNote
        self.lastEventAt = lastEventAt
        self.readAt = readAt
        self.groupedByAccount = groupedByAccount
        self.view = view
        self.viewSwitch = viewSwitch
        self.byProjectCard = byProjectCard
        self.noSplitLine = noSplitLine
        self.productView = productView
    }

    /// The step's label on the switch.
    public static func label(for period: LocalReportPeriod) -> String {
        switch period {
        case .fiveHour: return "5-hour"
        case .today: return "Today"
        case .thisWeek: return "This week"
        case .lastWeek: return "Last week"
        case .thisMonth: return "This month"
        }
    }

    /// `USAGE BREAKDOWN · TODAY`, plus `· 3–4 NOV` when given the dates of a short week.
    public static func title(for period: LocalReportPeriod, dates: String? = nil) -> String {
        ([titlePrefix, label(for: period).uppercased()] + [dates?.uppercased()].compactMap { $0 })
            .joined(separator: titleSeparator)
    }

    /// One row of the section as the view draws it, in order.
    public enum VisibleRow: Equatable, Sendable {
        case title
        case periodSwitch
        /// `By product | By project`.
        case viewSwitch
        /// A known week with no split says so, above the project list.
        case noSplit(String)
        /// The product view's bar, its total, its column heading and one product row.
        case productBar
        case productTotal
        case productHeading
        case product(ProductRow)
        /// The status line: in place of the summary, or the dated qualifier under kept totals.
        case status(String)
        case summary
        /// The period's own context (the cycle line), whatever the local read found.
        case since(String)
        case surfaces
        case rateRows
        case projectsHeading
        case project(ProjectRow)
        /// The `N more projects` link.
        case overflow(String)
        case elsewhere
    }

    /// The rows the view draws, top to bottom. `projectsExpanded` is the view model's in-place
    /// expansion of the hidden projects (`AppViewModel.projectsExpanded`); the hidden rows are
    /// drawn only when the overflow opens in place. The single place the order is decided.
    /// The product drawn at a product row's `target`, `nil` for any other target.
    public func product(at target: ExplanationTarget) -> ProductIdentity? {
        productView?.rows.first { $0.site == target.site && $0.explanation == target.element }?
            .product
    }

    /// Whether `target` is one of the targets `drawsProductTarget` answers for.
    public static func ownsProductTarget(_ target: ExplanationTarget) -> Bool {
        if target.element == .byProject { return target.site == byProjectButtonSite }
        if target.element == .byProduct { return target.site == byProductButtonSite }
        return [.productTotal, .productAgent, .productLessThanOne,
                .productNotReported].contains(target.element)
    }

    /// Whether the section draws `target` as a card target, for the targets it owns that come
    /// and go with the product view: the `By project` button and the product view's bar, total
    /// and rows. `nil` for any other target. A pin on a target the section no longer draws is
    /// released (`AppViewModel.releasePinIfNotDrawn`).
    public func drawsProductTarget(_ target: ExplanationTarget,
                                   product: ProductIdentity? = nil) -> Bool? {
        guard Self.ownsProductTarget(target) else { return nil }
        let element = target.element
        if element == .byProject, target.site == Self.byProjectButtonSite {
            return viewSwitch != nil && byProjectCard != nil
        }
        if element == .byProduct { return viewSwitch != nil }
        guard view == .product, let productView else { return false }
        switch target.site {
        case Self.productBarSite: return element == .productTotal && productView.totalCard != nil
        case Self.productTotalSite:
            return element == .productTotal && productView.totalCard != nil
                && productView.totalLeft != nil
        default:
            return productView.rows.contains {
                $0.site == target.site && $0.explanation == element && $0.card != nil
                    && (product == nil || $0.product == product)
            }
        }
    }

    public func visibleRows(projectsExpanded: Bool) -> [VisibleRow] {
        var rows: [VisibleRow] = [.title]
        // The switch is always drawn, also with a single step.
        if !steps.isEmpty { rows.append(.periodSwitch) }
        if viewSwitch != nil { rows.append(.viewSwitch) }
        // The product view replaces the project view whole: nothing of it is drawn.
        if view == .product, let productView {
            rows.append(.productBar)
            if productView.totalLeft != nil { rows.append(.productTotal) }
            rows.append(.productHeading)
            rows += productView.rows.map(VisibleRow.product)
            return rows
        }
        if let noSplitLine { rows.append(.noSplit(noSplitLine)) }
        if summary == nil, let statusCopy { rows.append(.status(statusCopy)) }
        if summary != nil {
            rows.append(.summary)
            if let statusCopy { rows.append(.status(statusCopy)) }
        }
        // Known from the account, so drawn with or without a local summary.
        if let sinceLine { rows.append(.since(sinceLine)) }
        if summary != nil {
            if !surfaces.isEmpty { rows.append(.surfaces) }
            if showsRateRows { rows.append(.rateRows) }
        }
        if !projects.isEmpty {
            rows.append(.projectsHeading)
            rows += projects.map(VisibleRow.project)
        }
        if case .expands(_, let hidden)? = overflow, projectsExpanded {
            rows += hidden.map(VisibleRow.project)
        } else if let overflow {
            rows.append(.overflow(overflow.label))
        }
        if elsewhere != nil { rows.append(.elsewhere) }
        return rows
    }
}
