import SwiftUI
import KvotarCore

/// `USAGE BREAKDOWN · <PERIOD>`, by project (docs/spec/usage-breakdown.md, "The section" and "By
/// project"): the title, the period switch, then the project view of the selected period. Every
/// figure, label and pluralisation is the formatter's; this view sums nothing and decides
/// nothing but whether the in-place overflow is open.
///
/// The report states stay distinguishable (REV-92 §3): an empty period says so, a failed read
/// says so, a missing previous week says so, and a failed refresh keeps the numbers of the same
/// period under a dated qualifier. None of them is ever a fabricated zero.
struct LocalActivitySectionView: View {
    let section: LocalActivitySection
    /// Opens History on this provider's own local day, at the project breakdown (`Today` only).
    var onOpenProjects: () -> Void = {}
    /// The reader picked another period.
    var onSelectPeriod: (LocalReportPeriod) -> Void = { _ in }
    /// Pointer feedback on the projects-overflow link (STEP_180). Transient view state.
    @State private var overflowHovered = false
    /// The in-place expansion of `N more projects` on a period other than `Today`: the period
    /// it was opened on. Cleared whenever the period changes, so a return to that period finds
    /// the list closed again. Transient view state.
    @State private var expandedPeriod: LocalReportPeriod?
    @Environment(\.explanationContext) private var explanation

    private var expanded: Bool { Self.isExpanded(expandedPeriod, section: section) }

    /// Whether the hidden projects are drawn: only on the period the expansion was opened on.
    static func isExpanded(_ expandedPeriod: LocalReportPeriod?,
                           section: LocalActivitySection) -> Bool {
        guard case .expands? = section.overflow else { return false }
        return expandedPeriod == section.period
    }

    /// The expansion after the period changed: always closed.
    static func expansionAfterPeriodChange(_ expandedPeriod: LocalReportPeriod?)
        -> LocalReportPeriod? { nil }

    /// What a click on `N more projects` does: on `Today` it opens that day's History and opens
    /// nothing in place; on any other period it opens the list in place and nothing else.
    static func overflowTapped(section: LocalActivitySection,
                               expandedPeriod: inout LocalReportPeriod?,
                               openHistory: () -> Void) {
        switch section.overflow {
        case .opensHistory?: openHistory()
        case .expands?: expandedPeriod = section.period
        case nil: break
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(section.title)
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Theme.textSecondary)
                .explainable(.breakdownTitle, site: LocalActivitySection.titleSite,
                             body: explanation == nil ? nil : section.titleCard)
            if !section.steps.isEmpty {
                Picker("", selection: Binding(get: { section.period },
                                              set: { onSelectPeriod($0) })) {
                    ForEach(section.steps, id: \.period) { step in
                        Text(step.label).tag(step.period)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel(LocalActivitySection.periodSwitchAccessibilityLabel)
            }
            if let status = section.statusCopy, section.summary == nil {
                statusLine(status)
            }
            if let summary = section.summary {
                RowView(row: summary)
                if let status = section.statusCopy {
                    // The dated qualifier sits under the kept totals.
                    statusLine(status)
                }
            }
            // The period's own context, known from the account whatever the local read found.
            if let since = section.sinceLine {
                Text(since)
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
            if section.summary != nil {
                // STEP_197: the period's local apps, directly under the summary and styled as its
                // sub-rows — the same relationship the model rows have to a project.
                if !section.surfaces.isEmpty {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(section.surfaces.enumerated()), id: \.offset) { _, surface in
                            SurfaceRowView(surface: surface)
                        }
                    }
                    .explainable(.localSource,
                                 site: LocalActivitySection.surfacesSite,
                                 body: card(.localSource))
                }
                if section.showsRateRows {
                    RowView(row: LabeledRow(label: LocalActivitySection.recentRateLabel,
                                            value: section.recentRate))
                    RowView(row: LabeledRow(label: LocalActivitySection.cacheHitLabel,
                                            value: section.cacheHit,
                                            explanation: .cacheHit))
                }
            }
            if !section.projects.isEmpty {
                Text(LocalActivitySection.projectsHeading)
                    .font(.caption2.weight(.semibold))
                    .tracking(0.6)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.top, 2)
                    .explainable(.byProject, site: LocalActivitySection.projectsSite,
                                 body: explanation == nil ? nil : section.projectsCard)
                ForEach(Array(section.projects.enumerated()), id: \.offset) { _, project in
                    ProjectRowView(project: project)
                }
            }
            if case .expands(_, let hidden)? = section.overflow, expanded {
                ForEach(Array(hidden.enumerated()), id: \.offset) { _, project in
                    ProjectRowView(project: project)
                }
            } else if let overflow = section.overflow {
                overflowButton(overflow.label) {
                    Self.overflowTapped(section: section, expandedPeriod: &expandedPeriod,
                                        openHistory: onOpenProjects)
                }
            }
            if let elsewhere = section.elsewhere {
                ElsewhereRowView(row: elsewhere)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderLight).frame(height: 1)
        }
        .onChange(of: section.period) { _, _ in
            expandedPeriod = Self.expansionAfterPeriodChange(expandedPeriod)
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

    var body: some View {
        SectionCard(title: LocalActivitySection.valueTitle) {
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
                    Text(model.tokens)
                        .monospacedDigit()
                        .multilineTextAlignment(.trailing)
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
