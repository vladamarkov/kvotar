import SwiftUI

/// Small reusable presentation pieces shared across popover sections. Pure rendering — no logic.
/// Styling follows UI Prototype v6.1 via the adaptive `Theme` tokens.

/// A coloured status dot (menu bar and popover tabs, Baseline §14.1 / §15.1).
struct StatusDotView: View {
    let dot: StatusDot
    var diameter: CGFloat = 8

    var body: some View {
        Circle()
            .fill(dot.color)
            .frame(width: diameter, height: diameter)
    }
}

/// A popover section block (prototype `.ps`): optional uppercase title, consistent padding, a
/// hairline bottom divider, and an optional left-accent bar for danger/warning/info sections.
/// Sections stack with zero spacing so the dividers read as one unified card.
struct SectionCard<Content: View>: View {
    var title: String? = nil
    var accent: Color? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                // Item 14: section titles in sentence case and primary ink, the compact
                // overview's hierarchy, instead of tracked uppercase labels.
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.sectionInset)
        .padding(.vertical, 11)
        .overlay(alignment: .leading) {
            if let accent { Rectangle().fill(accent).frame(width: 3) }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderLight).frame(height: 1)
        }
    }
}

/// A single label / value row, value optionally colour-cued. A row tagged with an explanation
/// element (STEP_111) is a hover-card target: the whole row is the hover/click surface, the label
/// carries the tell (§5.1). Rows without a tag — and every row where no `ExplanationContext` is in
/// the environment (the History window) — render exactly as before.
///
/// A tagged row's card carries its live line too where the formatter filled one (REV-75/D-88 —
/// STEP_130 computes, STEP_131 draws): E-01, E-02, E-07 and E-12 all reach the card through here.
struct RowView: View {
    let row: LabeledRow
    /// `.callout` everywhere the popover already draws rows; the verdict anatomy passes `.caption`
    /// so its block reads as the verdict's footnote, not another quota card (STEP_110).
    var font: Font = .callout
    @Environment(\.explanationContext) private var explanation

    var body: some View {
        RowContent(row: row, font: font)
            .explainable(row.explanation ?? .heroPercent, site: row.label,
                         body: card?.body, live: card?.live, closing: card?.closing,
                         bridge: card?.bridge)
    }

    private var card: ExplanationCardContent? { Self.card(row: row, context: explanation) }

    /// The card this row shows, as drawn: the row's own parts (`LabeledRow.explanationCardParts`),
    /// its live line and its bridge. None where there is no explanation context.
    static func card(row: LabeledRow, context: ExplanationContext?) -> ExplanationCardContent? {
        guard let context,
              let parts = row.explanationCardParts(tool: context.tool, grain: context.grain)
        else { return nil }
        return ExplanationCardContent(body: parts.body, live: row.explanationLive?.text,
                                      bridge: row.explanationBridge?.text,
                                      closing: parts.closing)
    }
}

/// The row's content, split out so the label can read the hover tell set by `.explainable`.
private struct RowContent: View {
    let row: LabeledRow
    let font: Font
    @Environment(\.explanationHovered) private var hovered

    var body: some View {
        HStack(spacing: 6) {
            Text(row.label)
                .explanationLabelTell(hovered, restColour: Theme.textSecondary)
            Spacer(minLength: 8)
            if let dot = row.dot {
                StatusDotView(dot: dot, diameter: 6)
            }
            Text(row.value)
                .fontWeight(.medium)
                .monospacedDigit()
                .foregroundStyle(row.dot?.color ?? Theme.textPrimary)
        }
        .font(font)
    }
}

/// The header quota bar. `progress` is what is **left** of the window (REV-77 / D-97 — UI Spec
/// §0.1 / §2.2): the bar drains as quota is spent, and at or past 100% used it is empty under a
/// red state — the v4.6 §0.5 overflow stripe is retired, since nothing is left to overflow.
/// The `106%` survives as the used figure of the hero card's bridge line.
struct ProgressBarView: View {
    let progress: Double
    let dot: StatusDot

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.meterTrack)
                Capsule()
                    .fill(dot.color)
                    .frame(width: geo.size.width * min(max(progress, 0), 1))
            }
        }
        .frame(height: 5)
    }
}

/// A plan badge pill. Neutral on every `PlanBadgeKind` since STEP_180 — see `Theme.badge`.
struct PlanBadgeView: View {
    let text: String
    let kind: PlanBadgeKind

    var body: some View {
        let colors = Theme.badge(kind)
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(colors.bg, in: Capsule())
            .foregroundStyle(colors.fg)
    }
}

/// Burn-rate urgency pill: none / low / mid / high (UI Spec §2.4).
struct PillView: View {
    let label: String
    let dot: StatusDot

    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Theme.tint(dot), in: Capsule())
            .foregroundStyle(dot.color)
    }
}

/// Muted source / freshness tag under a section (Baseline §15 — every number needs a source label).
/// The always-on per-source age stamp (UI Spec v4.7 §2.2a, D-21) is appended muted, turning amber
/// past 2 minutes; the "as of" stale-keep form lives inside `base` and carries no age.
///
/// Every source tag is an E-09 hover-card target (STEP_111, UI Spec Part 3 §5.2 rule 4) — the one
/// state-aware card, assembled from the terms the tag currently shows (`exact` / `est.` / `as of`)
/// plus the freeze reason from the tab's `ExplanationContext`. A tag showing none of those terms
/// (the local JSONL tag, the "Priced at…" note) resolves to no card and stays inert.
struct SourceTagView: View {
    let tag: SourceTag
    @Environment(\.explanationContext) private var explanation

    var body: some View {
        SourceTagText(tag: tag)
            .explainable(.sourceTag, site: tag.base, body: cardBody)
    }

    private var cardBody: String? {
        guard let explanation else { return nil }
        return ExplanationRegistry.sourceTagCard(tool: explanation.tool, tag: tag,
                                                 freeze: explanation.freeze)
    }
}

/// The tag's text, split out so it can read the hover tell set by `.explainable`.
private struct SourceTagText: View {
    let tag: SourceTag
    @Environment(\.explanationHovered) private var hovered

    var body: some View {
        let base = Text(tag.base).explanationLabelTell(hovered, restColour: Theme.textTertiary)
        let content = tag.age.map { age in
            base + Text(" · \(age)")
                .foregroundStyle(tag.ageIsAmber ? StatusDot.amber.color : Theme.textTertiary)
        } ?? base
        content
            .font(.system(size: 11, weight: .regular))
            // STEP_180: past two base ticks the age turns amber and that is the whole signal —
            // the text itself reads the same either way. Spoken, the amber has to be said.
            .accessibilityValue(Text(tag.ageIsAmber ? "older than expected" : ""))
    }
}

/// A compact disclosure row (item 14): a sentence-case title, an optional trailing fact that stays
/// visible while closed, and a chevron. A real button, so it takes keyboard focus and VoiceOver
/// reads it with its expanded or collapsed state — and with the trailing fact (`spokenFact`), so a
/// prepaid balance or a reading's age shown beside a closed title is not hidden from assistive
/// users. The whole row — title, trailing fact and chevron — toggles on click and from the
/// keyboard. With `help`, a small info button sits beside the title: hovering it shows the
/// explanation card, clicking it (or its accessibility action) pins the card. Two distinct,
/// reachable actions, and nobody has to hunt for the chevron.
/// The open/closed state is the caller's transient view state — nothing is persisted. Spoken
/// strings come from `CompactSpoken`, not from here.
struct DisclosureHeader<Trailing: View>: View {
    struct Help {
        let element: ExplanationElement
        let site: String
        let body: String?
    }

    let title: String
    var subtitle: String? = nil
    var titleFont: Font = .system(size: 13, weight: .semibold)
    /// `1` keeps the title on one line (the Usage breakdown row, whose trailing dates must not
    /// push it onto two); `nil` lets it wrap.
    var titleLineLimit: Int? = nil
    let isExpanded: Bool
    var spokenTitle: String? = nil
    var spokenFact: String? = nil
    var spokenFactIsWarning: Bool = false
    var help: Help? = nil
    let toggle: () -> Void
    @ViewBuilder var trailing: Trailing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        if let help, let helpBody = help.body {
            // Three hit areas on one row: the title and the rest of the row both toggle; the info
            // button between them pins the help. VoiceOver sees one toggle and one help button.
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                toggleButton { titleBlock }
                DisclosureHelpButton(target: ExplanationTarget(help.element, site: help.site),
                                     body: helpBody, title: title)
                toggleButton { rowTail }
                    .accessibilityHidden(true)
            }
        } else {
            toggleButton { HStack(alignment: .firstTextBaseline, spacing: 6) {
                titleBlock
                rowTail
            } }
        }
    }

    private var rowTail: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Spacer(minLength: 8)
            trailing
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(hovered ? Theme.textSecondary : Theme.textTertiary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .accessibilityHidden(true)
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(titleFont)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(titleLineLimit)
            if let subtitle {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        // The title and subtitle take the free width before the row's spacer does, so a
        // subtitle such as `Local usage at published API rates · USD` stays on one line when
        // there is room for it.
        .layoutPriority(1)
    }

    private func toggleButton<Label: View>(@ViewBuilder _ label: () -> Label) -> some View {
        Button {
            if reduceMotion { toggle() } else {
                withAnimation(.easeInOut(duration: 0.15)) { toggle() }
            }
        } label: {
            label().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(Text(CompactSpoken.disclosureLabel(
            title: spokenTitle ?? title, subtitle: spokenTitle == nil ? subtitle : nil,
            fact: spokenFact)))
        .accessibilityValue(Text(CompactSpoken.disclosureValue(
            expanded: isExpanded, factIsWarning: spokenFact != nil && spokenFactIsWarning)))
        .accessibilityHint(Text(CompactSpoken.disclosureHint(expanded: isExpanded)))
    }
}

/// The disclosure's help (item 14): an info button that shows the explanation card on hover and
/// pins it on click, keyboard or the accessibility action. Built only where a card exists, so the
/// view model is always in the environment.
private struct DisclosureHelpButton: View {
    let target: ExplanationTarget
    let body_: String
    let title: String
    @EnvironmentObject private var vm: AppViewModel

    init(target: ExplanationTarget, body: String, title: String) {
        self.target = target
        self.body_ = body
        self.title = title
    }

    var body: some View {
        Button { vm.togglePinnedCard(target) } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 11))
                .foregroundStyle(vm.hoveredExplanation == target || vm.pinnedCard == target
                                 ? Theme.textSecondary : Theme.textTertiary)
                .padding(2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Hover shows the card; the button's own click pins it.
        .explainable(target.element, site: target.site, body: body_, pinsOnClick: false)
        .accessibilityLabel(Text(CompactSpoken.helpLabel(title)))
        .help(CompactSpoken.helpLabel(title))
    }
}

extension DisclosureHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil,
         titleFont: Font = .system(size: 13, weight: .semibold),
         isExpanded: Bool, spokenTitle: String? = nil, help: Help? = nil,
         toggle: @escaping () -> Void) {
        self.init(title: title, subtitle: subtitle, titleFont: titleFont,
                  isExpanded: isExpanded, spokenTitle: spokenTitle, help: help,
                  toggle: toggle) { EmptyView() }
    }
}

/// A segmented choice drawn the compact way (item 14): a recessed track, the selected segment in
/// medium gray with white text. Each segment is a button, so keyboard focus, VoiceOver's selected
/// trait and the click all work without the system picker's own styling.
struct CompactSegments<Value: Hashable>: View {
    struct Segment: Hashable {
        let value: Value
        let label: String
    }
    let segments: [Segment]
    let selected: Value
    let accessibilityLabel: String
    let select: (Value) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(segments, id: \.self) { segment in
                CompactSegmentButton(label: segment.label, isSelected: segment.value == selected) {
                    select(segment.value)
                }
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.segmentTrack))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(accessibilityLabel))
    }
}

/// One segment of `CompactSegments`, also used where a segment carries its own hover card.
struct CompactSegmentButton: View {
    let label: String
    let isSelected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .foregroundStyle(isSelected ? Theme.segmentSelectedText : Theme.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 5)
                    .fill(isSelected ? Theme.segmentSelected
                                     : (hovered ? Theme.hoverFill : Color.clear)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
