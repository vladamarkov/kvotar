import SwiftUI
import KvotarCore

/// `USAGE BREAKDOWN · <PERIOD>`, by project (docs/spec/usage-breakdown.md, "The section" and "By
/// project"): the title, the period switch, then the project view of the selected period. Every
/// figure, label and pluralisation is the formatter's, which rows show and in what order is
/// `LocalActivitySection.visibleRows`, and whether the hidden projects are open is the view
/// model's; this view draws the rows it is given and decides nothing.
///
/// The report states stay distinguishable (REV-92 §3): an empty period says so, a failed read
/// says so, a missing previous week says so, and a failed refresh keeps the numbers of the same
/// period under a dated qualifier. None of them is ever a fabricated zero.
struct LocalActivitySectionView: View {
    let section: LocalActivitySection
    /// Whether the hidden projects are open in place: the view model's state, closed again
    /// whenever the shown period changes (`AppViewModel.projectsExpanded`).
    var projectsExpanded: Bool = false
    /// Opens History on this provider's own local day, at the project breakdown (`Today` only).
    var onOpenProjects: () -> Void = {}
    /// Opens the hidden projects in place (every period but `Today`).
    var onExpandProjects: () -> Void = {}
    /// The reader picked another period.
    var onSelectPeriod: (LocalReportPeriod) -> Void = { _ in }
    /// The reader picked a view on the `By product | By project` switch. The view model selects
    /// it; nothing is pinned.
    var onSelectView: (LocalActivitySection.View) -> Void = { _ in }
    /// Pointer feedback on the projects-overflow link (STEP_180). Transient view state.
    @State private var overflowHovered = false
    /// Item 14: the breakdown opens expanded; closing it is transient view state.
    @State private var collapsed = false
    /// Item 14: the technical token rows start closed.
    @State private var tokenDetailsOpen = false
    @Environment(\.explanationContext) private var explanation

    /// What a click on `N more projects` does: on `Today` it opens that day's History and opens
    /// nothing in place; on any other period it opens the list in place and nothing else.
    static func overflowTapped(section: LocalActivitySection, expand: () -> Void,
                               openHistory: () -> Void) {
        switch section.overflow {
        case .opensHistory?: openHistory()
        case .expands?: expand()
        case nil: break
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(section.visibleRows(projectsExpanded: projectsExpanded).enumerated()),
                    id: \.offset) { _, row in
                if row == .title || !collapsed {
                    rowView(row)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.sectionInset)
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderLight).frame(height: 1)
        }
    }

    @ViewBuilder
    private func rowView(_ row: LocalActivitySection.VisibleRow) -> some View {
        switch row {
        case .title:
            // Item 14: the title is the disclosure's own row, open by default. One line, open or
            // closed: the title, its help, a week's compact dates and the chevron — the dates
            // never wrap below the title, so the period switch never moves. VoiceOver reads the
            // period and the full range. The help button pins the card; the rest toggles.
            DisclosureHeader(title: LocalActivitySection.disclosureTitle,
                             titleLineLimit: 1,
                             isExpanded: !collapsed, spokenTitle: section.spokenTitle,
                             help: .init(element: .breakdownTitle,
                                         site: LocalActivitySection.titleSite,
                                         body: explanation == nil ? nil : section.titleCard),
                             toggle: { collapsed.toggle() }) {
                if let dates = section.headerDates {
                    Text(dates.text)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .fixedSize()
                        .help(dates.spoken)
                }
            }
        case .periodSwitch:
            CompactSegments(segments: section.steps.map { .init(value: $0.period, label: $0.label) },
                            selected: section.period,
                            accessibilityLabel: LocalActivitySection.periodSwitchAccessibilityLabel,
                            select: onSelectPeriod)
        case .viewSwitch:
            viewSwitch
        case .noSplit(let text):
            statusLine(text)
        case .productBar:
            if let product = section.productView {
                ProductBarView(segments: product.segments)
                    .padding(.top, 2)
                    .explainable(.productTotal, site: LocalActivitySection.productBarSite,
                                 content: explanation == nil ? nil : product.totalCardContent)
            }
        case .productTotal:
            if let product = section.productView, let left = product.totalLeft {
                ProductTotalView(left: left, right: product.totalRight)
                    .explainable(.productTotal, site: LocalActivitySection.productTotalSite,
                                 content: explanation == nil ? nil : product.totalCardContent)
            }
        case .productHeading:
            HStack {
                Text(LocalActivitySection.productColumnHeading)
                Spacer(minLength: 8)
                Text(LocalActivitySection.productValueHeading)
            }
            .font(.caption2.weight(.semibold))
            .tracking(0.6)
            .foregroundStyle(Theme.textTertiary)
            .padding(.top, 2)
        case .product(let row):
            ProductRowView(row: row)
        case .status(let text):
            statusLine(text)
        case .summary:
            if let summary = section.summary { RowView(row: summary) }
        case .since(let text):
            Text(text)
                .font(.caption)
                .foregroundStyle(Theme.textTertiary)
        case .surfaces:
            // STEP_197: the period's local apps, directly under the summary and styled as its
            // sub-rows — the same relationship the model rows have to a project.
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(section.surfaces.enumerated()), id: \.offset) { _, surface in
                    SurfaceRowView(surface: surface)
                }
            }
            .explainable(.localSource, site: LocalActivitySection.surfacesSite,
                         body: card(.localSource))
        case .rateRows:
            // Item 14: technical token metrics behind their own closed disclosure.
            DisclosureHeader(title: LocalActivitySection.tokenDetailsTitle,
                             titleFont: .system(size: 12, weight: .semibold),
                             isExpanded: tokenDetailsOpen, toggle: { tokenDetailsOpen.toggle() })
            if tokenDetailsOpen {
                RowView(row: LabeledRow(label: LocalActivitySection.recentRateLabel,
                                        value: section.recentRate))
                RowView(row: LabeledRow(label: LocalActivitySection.cacheHitLabel,
                                        value: section.cacheHit, explanation: .cacheHit))
            }
        case .projectsHeading:
            Text(LocalActivitySection.projectsHeading)
                .font(.caption2.weight(.semibold))
                .tracking(0.6)
                .foregroundStyle(Theme.textTertiary)
                .padding(.top, 2)
                .explainable(.byProject, site: LocalActivitySection.projectsSite,
                             body: explanation == nil ? nil : section.projectsCard)
        case .project(let project):
            ProjectRowView(project: project)
        case .overflow(let label):
            overflowButton(label) {
                Self.overflowTapped(section: section, expand: onExpandProjects,
                                    openHistory: onOpenProjects)
            }
        case .elsewhere:
            if let elsewhere = section.elsewhere { ElsewhereRowView(row: elsewhere) }
        }
    }

    /// `By product | By project`, drawn as a segmented control like the period switch. Each
    /// segment is its own target so each can carry its card (`By project`: E-26) at its own
    /// site, on hover only: resting on it peeks, and its click only selects the project view
    /// (`AppViewModel.selectView`). `By product` carries its card (E-31) the same way.
    private var viewSwitch: some View {
        HStack(spacing: 2) {
            viewSegment(.product, label: LocalActivitySection.byProductLabel)
                .explainable(.byProduct, site: LocalActivitySection.byProductButtonSite,
                             body: card(.byProduct), pinsOnClick: false)
            viewSegment(.project, label: LocalActivitySection.byProjectLabel)
                .explainable(.byProject, site: LocalActivitySection.byProjectButtonSite,
                             body: explanation == nil ? nil : section.byProjectCard,
                             pinsOnClick: false)
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.segmentTrack))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(LocalActivitySection.viewSwitchAccessibilityLabel)
    }

    /// A segment's click has one job, switching the view; its card never pins.
    private func viewSegment(_ view: LocalActivitySection.View, label: String) -> some View {
        CompactSegmentButton(label: label, isSelected: section.viewSwitch == view) {
            onSelectView(view)
        }
    }

    private func statusLine(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func overflowButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(label)
                Text("›")
            }
            .font(.caption)
            // STEP_180: action blue, one shade heavier under the pointer (REV-92 §4).
            .foregroundStyle(overflowHovered ? Theme.blueHover : Theme.blue)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { overflowHovered = $0 }
    }

    private func card(_ element: ExplanationElement) -> String? {
        guard let explanation else { return nil }
        return ExplanationRegistry.card(element, tool: explanation.tool, grain: explanation.grain,
                                        groupedByAccount: section.groupedByAccount)
    }
}

/// The product view's bar: the whole weekly limit as the track, one segment per product drawn
/// to scale, in the row's own colour. Widths are the formatter's fractions, already clamped.
private struct ProductBarView: View {
    let segments: [LocalActivitySection.ProductSegment]

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    Rectangle()
                        .fill(Theme.product(segment.palette))
                        .frame(width: geo.size.width * CGFloat(segment.fraction))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 8)
        .background(Theme.meterTrack)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .accessibilityHidden(true)
    }
}

/// The provider's total: `46% used` and, for a live split, `of the weekly limit`.
private struct ProductTotalView: View {
    let left: String
    let right: String?
    @Environment(\.explanationHovered) private var hovered

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(left)
                .fontWeight(.medium)
                .monospacedDigit()
                .explanationLabelTell(hovered, restColour: Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let right {
                Text(right).foregroundStyle(Theme.textSecondary)
            }
        }
        .font(.callout)
    }
}

/// One product: a colour chip, the name, a whole percent; its card when the value has one.
private struct ProductRowView: View {
    let row: LocalActivitySection.ProductRow
    @Environment(\.explanationContext) private var explanation

    var body: some View {
        if let element = row.explanation {
            ProductRowContent(row: row)
                .explainable(element, site: row.site,
                             content: explanation == nil ? nil : row.cardContent)
        } else {
            ProductRowContent(row: row)
        }
    }
}

private struct ProductRowContent: View {
    let row: LocalActivitySection.ProductRow
    @Environment(\.explanationHovered) private var hovered

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Theme.product(row.palette))
                .frame(width: 9, height: 9)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                .accessibilityHidden(true)
            Text(row.name)
                .explanationLabelTell(hovered, restColour: Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(row.value)
                .fontWeight(.medium)
                .monospacedDigit()
                .foregroundStyle(Theme.textPrimary)
        }
        .font(.callout)
    }
}

/// The `Elsewhere` row: a hatched chip, the label and the estimate, carrying its own card.
private struct ElsewhereRowView: View {
    let row: LocalActivitySection.ElsewhereRow
    @Environment(\.explanationContext) private var explanation

    var body: some View {
        ElsewhereRowContent(value: row.value)
            .padding(.top, 2)
            .contentShape(Rectangle())
            .explainable(row.explanation, site: LocalActivitySection.elsewhereSite,
                         body: explanation == nil ? nil : row.card, live: row.live)
    }
}

/// The row's content, split out so the label can read the hover tell `.explainable` sets: the
/// same brightening and dotted underline every explainable row label shows.
private struct ElsewhereRowContent: View {
    let value: String
    @Environment(\.explanationHovered) private var hovered

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            HatchedChip()
                .frame(width: 9, height: 9)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            Text(LocalActivitySection.elsewhereLabel)
                .explanationLabelTell(hovered, restColour: Theme.textSecondary)
            Spacer(minLength: 8)
            Text(value)
                .fontWeight(.medium)
                .monospacedDigit()
                .foregroundStyle(Theme.textPrimary)
        }
        .font(.callout)
    }
}

/// Diagonal stripes in a small square: the chip that marks an estimate of usage this Mac did not
/// record.
private struct HatchedChip: View {
    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            context.clip(to: Path(roundedRect: rect, cornerRadius: 2))
            var stripes = Path()
            var x: CGFloat = -size.height
            while x < size.width {
                stripes.move(to: CGPoint(x: x, y: size.height))
                stripes.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 3
            }
            context.stroke(stripes, with: .color(Theme.textTertiary), lineWidth: 1)
            context.stroke(Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 2),
                           with: .color(Theme.textTertiary), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}

/// The `LOCAL ACTIVITY · ESTIMATED VALUE` companion — `Today` / `7-day` / `30-day` in USD, on
/// **every** plan (§REV92 supersedes REV-47's Claude-monthly suppression: a list-price estimate
/// of local work answers a different question from an organisation's own money meter).
struct LocalValueSectionView: View {
    let section: LocalActivitySection
    /// Item 14: closed by default; opening it is transient view state.
    @State private var expanded = false

    var body: some View {
        SectionCard {
            DisclosureHeader(title: LocalActivitySection.valueTitle,
                             subtitle: LocalActivitySection.valueSubtitle,
                             isExpanded: expanded, toggle: { expanded.toggle() })
            if expanded {
                ForEach(Array(section.valueRows.enumerated()), id: \.offset) { index, row in
                    RowView(row: LabeledRow(label: row.label, value: row.value,
                                            explanation: index == 0 ? .estTokenValue
                                                                    : .rollingHorizons))
                }
                Text(section.valueNote)
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// One local app under the project view's summary (STEP_197). Deliberately the same
/// shape as a project's model row — indent, weight and colour — because it is the same kind of
/// thing: a component of the total on the line above.
private struct SurfaceRowView: View {
    let surface: LocalActivitySection.SurfaceRow

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(surface.name)
                .fixedSize(horizontal: false, vertical: true)
            if surface.isMostRecent {
                Text(LocalActivitySection.recencyMarker)
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
                    .accessibilityLabel(LocalActivitySection.recencyAccessibilityLabel)
            }
            Spacer(minLength: 8)
            Text(surface.tokens)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
        .font(.callout)
        .foregroundStyle(Theme.textSecondary)
        .padding(.leading, 12)
    }
}

/// One project: its name and tokens, its own per-event model totals beneath on `5-hour` and
/// `Today`, and — on at most one row — a neutral clock marking the newest request of the period.
/// The marker is *observed recency*, never foreground editor focus and never a running process,
/// and it carries a constant explanation site so a project path can never reach the diagnostics
/// bundle through it.
private struct ProjectRowView: View {
    let project: LocalActivitySection.ProjectRow
    @Environment(\.explanationContext) private var explanation

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(project.name)
                    .font(.callout)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(project.fullName ?? project.name)
                if project.isMostRecent {
                    Text(LocalActivitySection.recencyMarker)
                        .font(.caption2)
                        .foregroundStyle(Theme.textTertiary)
                        .accessibilityLabel(LocalActivitySection.recencyAccessibilityLabel)
                        .explainable(.projectRecency,
                                     site: LocalActivitySection.recencySite,
                                     body: card(.projectRecency))
                }
                Spacer(minLength: 8)
                Text(project.tokens)
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textPrimary)
            }
            ForEach(Array(project.models.enumerated()), id: \.offset) { _, model in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(model.name)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if !project.modelRepeatsProjectAmount {
                        Text(model.tokens)
                            .monospacedDigit()
                            .multilineTextAlignment(.trailing)
                    }
                }
                .font(.callout)
                .foregroundStyle(Theme.textSecondary)
                .padding(.leading, 12)
            }
        }
    }

    private func card(_ element: ExplanationElement) -> String? {
        guard let explanation else { return nil }
        return ExplanationRegistry.card(element, tool: explanation.tool, grain: explanation.grain)
    }
}
