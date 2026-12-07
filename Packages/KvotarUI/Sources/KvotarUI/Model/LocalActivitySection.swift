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
    public static let valueTitle = "LOCAL ACTIVITY · ESTIMATED VALUE"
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
    /// The title's card on `Today`, `5-hour` and `This month`; `nil` (inert) elsewhere.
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

    public init(period: LocalReportPeriod = .today, title: String? = nil,
                titleDates: String? = nil, titleCard: String? = nil, steps: [Step] = [],
                availability: Availability, statusCopy: String?, summary: LabeledRow?,
                sinceLine: String? = nil, showsRateRows: Bool = true,
                recentRate: String, cacheHit: String, surfaces: [SurfaceRow] = [],
                projects: [ProjectRow], projectsCard: String? = nil, moreCount: Int,
                overflow: Overflow? = nil, elsewhere: ElsewhereRow? = nil,
                valueRows: [LabeledRow], valueNote: String,
                lastEventAt: Date?, readAt: Date?, groupedByAccount: Bool = false) {
        self.period = period
        self.titleName = title ?? Self.title(for: period)
        self.titleDates = titleDates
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
    public func visibleRows(projectsExpanded: Bool) -> [VisibleRow] {
        var rows: [VisibleRow] = [.title]
        // The switch is always drawn, also with a single step.
        if !steps.isEmpty { rows.append(.periodSwitch) }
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
