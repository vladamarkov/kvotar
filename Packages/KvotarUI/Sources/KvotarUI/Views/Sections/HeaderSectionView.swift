import SwiftUI
import KvotarCore

/// Popover header (UI Spec §2.2): hero % + progress bar + subtitles + plan badge (+ email, Claude).
/// Rendered as the first section of the unified card. A placeholder hero (`——` / `––` / `—`) is a
/// null-window / idle marker, not a number — it renders small and muted so it never reads as a bar.
struct HeaderSectionView: View {
    let header: HeaderSection
    let dot: StatusDot
    /// Which tab this header belongs to — the anatomy pin is keyed per tool (STEP_110).
    let tool: Tool
    /// Every limit the hero is not describing, drawn inside the overview (item 14).
    var otherLimits: OtherLimitsSection? = nil
    /// Plan Check's row (ruling 37), drawn after the last limit and before the details; nil draws
    /// none, and the title line names the plan as before (previews and pictures).
    var planRow: PlanCheckPopoverRow? = nil
    var onOpenPlanCheck: () -> Void = {}

    /// The hero number's and the meter's ink. The account's status dot everywhere except under a
    /// long-limit rank, where those two elements are about the five-hour window and the account's
    /// colour belongs to the strip and the dots instead (REV-96 §5.7 — STEP_195).
    private var heroCue: StatusDot { header.heroCue ?? dot }

    @EnvironmentObject private var vm: AppViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.explanationContext) private var explanation
    // The hover *peek* (UI Spec Part 3 §5.1 — hover = peek, click = pin): all view-local,
    // transient state, which PATTERNS.md blesses for `@State`. The pin itself lives on the view
    // model because AppKit and the tab bar must be able to release it.
    /// Pointer over line 1 — the only tell on a clickable verdict (nothing at rest).
    @State private var hoveringVerdict = false
    /// Pointer over the card itself — keeps a peek alive while the user reads it.
    @State private var hoveringCard = false
    /// The peek is showing (after `ExplanationTiming.peekDelay`); dropped `.graceLeave` after the pointer
    /// leaves both the line and the card.
    @State private var peeking = false
    @State private var peekTimer: Task<Void, Never>?
    /// The header's rendered height — the card hangs directly under it (measured, not guessed).
    @State private var headerHeight: CGFloat = 0
    /// When this header last appeared. AppKit re-evaluates mouse-tracking areas while the popover
    /// window re-frames for a taller tab, and for a few hundred milliseconds the pointer's
    /// window-relative position is wrong — the verdict line receives a hover-enter although the
    /// pointer is on the tab bar (log-verified 2026-08-16: enter 15 ms after `onAppear`, exit
    /// ~250–380 ms later, Codex→Claude only, i.e. only when the popover grows). Hover-enters
    /// inside `ExplanationTiming.settle` of appearing are ignored; nobody rests on a line that fast.
    @State private var appearedAt = Date.distantPast
    /// `Forecast details` starts closed on every open (item 14) — transient view state.
    @State private var detailsExpanded = false
    /// The coordinate space the verdict's position is measured in, so the anatomy card hangs
    /// under the verdict rather than under the whole (now taller) overview.
    fileprivate static let space = "kvotar.header"

    private var heroIsPlaceholder: Bool {
        header.heroText.allSatisfy { $0 == "—" || $0 == "–" || $0 == " " }
    }

    private var pinned: Bool { vm.pinnedAnatomy == tool }
    private var cardShowing: Bool { header.verdict?.anatomy != nil && (pinned || peeking) }

    var body: some View {
        SectionCard {
            headerContent
        }
        .coordinateSpace(name: Self.space)
        .onPreferenceChange(HeaderHeightKey.self) { headerHeight = $0 }
        // The anatomy is the biggest hover card (UI Spec Part 3 §5.1/§5.3): it hangs directly under
        // the header, over the rows beneath, *inside the popover's existing bounds* — the popover
        // never changes size or position (growing it moved the whole window on 2026-08-16: an
        // NSPopover that outgrows the space under the menu bar is re-fitted by AppKit). Hover =
        // peek, click = pin. While pinned, a transparent scrim behind the card catches the next
        // click anywhere in the content — including on the verdict line itself — and releases the
        // pin. `zIndex` lifts card and scrim above the sibling sections that follow.
        .overlay(alignment: .top) {
            ZStack(alignment: .top) {
                if pinned {
                    Color.clear
                        .contentShape(Rectangle())
                        .frame(height: 4000)
                        .onTapGesture { vm.releasePinnedAnatomy() }
                }
                if let anatomy = header.verdict?.anatomy, pinned || peeking {
                    VerdictAnatomyView(anatomy: anatomy, pinned: pinned)
                        .padding(.horizontal, 13)
                        .padding(.top, headerHeight + 4)
                        .onHover { hovering in
                            hoveringCard = hovering
                            if hovering { peekTimer?.cancel() } else { schedulePeekEnd() }
                        }
                        .transition(reduceMotion ? .identity : .opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .zIndex(1)
        .onAppear { appearedAt = Date() }
        .onChange(of: pinned) { _, isPinned in
            // Pinning ends the peek machinery; releasing does not re-peek until the pointer moves.
            if isPinned { peekTimer?.cancel(); peeking = false }
        }
        .onChange(of: vm.activeTab) { _, _ in
            peekTimer?.cancel(); peeking = false
        }
    }

    /// Pointer entered line 1: peek after `ExplanationTiming.peekDelay`. Left it: end the peek after
    /// `.graceLeave` unless the pointer went into the card.
    private func verdictHoverChanged(_ hovering: Bool) {
        // Phantom enter during the window re-frame (see `appearedAt`): not a hover.
        if hovering, Date().timeIntervalSince(appearedAt) < ExplanationTiming.settle { return }
        hoveringVerdict = hovering
        guard header.verdict?.anatomy != nil, !pinned else { return }
        peekTimer?.cancel()
        if hovering {
            peekTimer = Task { @MainActor in
                try? await Task.sleep(for: ExplanationTiming.peekDelay)
                guard !Task.isCancelled else { return }
                if reduceMotion { peeking = true } else {
                    withAnimation(.easeInOut(duration: 0.12)) { peeking = true }
                }
            }
        } else {
            schedulePeekEnd()
        }
    }

    private func schedulePeekEnd() {
        peekTimer?.cancel()
        peekTimer = Task { @MainActor in
            try? await Task.sleep(for: ExplanationTiming.graceLeave)
            guard !Task.isCancelled, !hoveringVerdict, !hoveringCard else { return }
            if reduceMotion { peeking = false } else {
                withAnimation(.easeInOut(duration: 0.12)) { peeking = false }
            }
        }
    }

    private var headerContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let lead = header.chargingLead {
                chargingLeadBlock(lead)
            } else {
                quotaLeadBlock
            }
            // Item 14: every other limit — account windows, then each reported model window — is
            // part of the overview, visible with every disclosure closed. Each row says `left`
            // and names its window; the formatter decided its tone, reset and wording.
            if header.chargingLead?.quotaRow != nil || !(otherLimits?.isEmpty ?? true) {
                OverviewLimitsView(leadRow: header.chargingLead?.quotaRow, section: otherLimits)
                    .padding(.top, 4)
            }
            // Ruling 37: the plan row below the limits, above `Forecast details`. With no limit
            // rows it follows the hero's own lines.
            if let planRow {
                PlanCheckEntryRow(row: planRow, onOpen: onOpenPlanCheck, margin: 0)
                    .padding(.top, 4)
            }
            detailsDisclosure
                .padding(.top, 4)
        }
    }

    /// Caption, plan, hero, meter, verdict, strip and the hero's own details — the quota lead.
    private var quotaLeadBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                // The caption names the limit the number below describes — `5-hour quota
                // left`, `Weekly quota left` (UI Spec §REV92), now above the number as its title
                // (item 14). Under a primary hero it is still E-01 with E-01's live line.
                if let caption = header.limitCaption {
                    if header.limit?.id == .primaryWindow {
                        HeaderTitleText(text: caption)
                            .explainable(.primaryWindow, site: "caption",
                                         body: registryCard(.primaryWindow),
                                         live: header.windowScopeLive?.text)
                    } else {
                        HeaderTitleText(text: caption)
                    }
                }
                Spacer(minLength: 8)
                planMark
            }
            HStack(alignment: .lastTextBaseline) {
                heroNumber
                Spacer(minLength: 8)
                emailText
            }
            // Hidden from VoiceOver on purpose (STEP_180): the meter is the hero number and
            // the caption drawn as geometry, and it has no fact of its own to add.
            ProgressBarView(progress: header.progress, dot: heroCue)
                .accessibilityHidden(true)
                .padding(.vertical, 2)

            // Runway verdict (UI Spec §2.2a): line 1 the state-coloured verdict — the warning
            // and its consequence, always above the fold — line 2 the muted clock-first detail.
            // Absent on the §11.3 low-allowance shape (D-60).
            if let verdict = header.verdict {
                verdictBlock(verdict)
                    .background(GeometryReader { geo in
                        Color.clear.preference(key: HeaderHeightKey.self,
                                               value: geo.frame(in: .named(Self.space)).maxY)
                    })
            }

            // The long-limit strip (REV-96 §2.4): the week's verdict under a five-hour hero.
            if let strip = header.longLimitStrip {
                LongLimitStripView(strip: strip, card: registryCard(strip.explanation))
            }

            // The hero's own detail lines (STEP_178): its reset, or on a monthly meter the
            // organisation-and-pace note. Each carries the card its retired row had.
            ForEach(Array(header.heroDetails.enumerated()), id: \.offset) { _, detail in
                if let element = detail.explanation {
                    HeaderCaptionText(text: detail.text, restColour: Theme.textSecondary)
                        .explainable(element, site: "hero detail",
                                     body: registryCard(element))
                } else {
                    HeaderCaptionText(text: detail.text, restColour: Theme.textSecondary)
                }
            }
        }
    }

    /// The confirmed-charging lead (item 14): money used this month, its cap and who pays, then
    /// the spent quota as a row below (drawn by `OverviewLimitsView`).
    private func chargingLeadBlock(_ lead: ChargingLead) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                HeaderTitleText(text: lead.caption)
                Spacer(minLength: 8)
                planMark
            }
            HStack(alignment: .lastTextBaseline) {
                Text(lead.heroText)
                    .font(.system(size: lead.amount == nil ? 20 : 30, weight: .semibold,
                                  design: .rounded).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityLabel(Text(CompactSpoken.chargingAmount(lead)))
                    .accessibilityValue(Text(StatusDot.red.accessibilityStatusWord))
                Spacer(minLength: 8)
                emailText
            }
            Text(lead.amountLine)
                .font(.callout)
                .foregroundStyle(Theme.textSecondary)
                .accessibilityHidden(true)
            if let progress = lead.progress {
                ProgressBarView(progress: progress, dot: .red)
                    .accessibilityHidden(true)
                    .padding(.vertical, 2)
            }
            Text(lead.payer)
                .font(.callout.weight(.semibold))
                .foregroundStyle(StatusDot.red.color)
                .fixedSize(horizontal: false, vertical: true)
            if let reset = lead.reset {
                HeaderCaptionText(text: reset, restColour: Theme.textSecondary)
            }
        }
    }

    @ViewBuilder
    private var heroNumber: some View {
        if heroIsPlaceholder {
            Text(header.heroText)
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.textTertiary)
        } else {
            // E-04 (STEP_111): the hero % explains itself; a placeholder hero does not.
            Text(header.heroText)
                .font(.system(size: 30, weight: .semibold, design: .rounded)
                    .monospacedDigit())
                .foregroundStyle(heroCue.color)
                .explainable(header.heroExplanation,
                             body: registryCard(header.heroExplanation),
                             live: header.heroLive?.text,
                             bridge: header.heroBridge?.text)
                // STEP_180: the hero's colour is the account's status and nothing spoken
                // carries it, so only the missing channel is added.
                .accessibilityValue(Text(heroCue.accessibilityStatusWord))
        }
    }

    /// Beside the title: without a plan row, the plan as quiet text; with one, the plan's badge
    /// while the row gives advice (ruling 37), and nothing while the row names the plan itself.
    @ViewBuilder
    private var planMark: some View {
        if let planRow {
            if let badge = planRow.badge {
                Text(badge)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.badgeText)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Theme.badgeFill, in: RoundedRectangle(cornerRadius: 5))
            }
        } else {
            planText
        }
    }

    /// The plan, quiet (item 14): plain text, not a pill — it names the subscription and
    /// asserts nothing about the account's health.
    private var planText: some View {
        Text(header.planBadge)
            .font(.caption.weight(.medium))
            .foregroundStyle(Theme.textTertiary)
    }

    @ViewBuilder
    private var emailText: some View {
        if let email = header.email {
            Text(email)
                .font(.caption2)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func verdictBlock(_ verdict: HeaderVerdict) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // The verdict shows its work (UI Spec Part 3 §5.3): on a computed family line 1 is a
            // plain button that toggles the anatomy card; condition verdicts keep the inert Text.
            if verdict.anatomy != nil {
                Button {
                    if reduceMotion {
                        vm.togglePinnedAnatomy(tool)
                    } else {
                        withAnimation(.easeInOut(duration: 0.12)) { vm.togglePinnedAnatomy(tool) }
                    }
                } label: {
                    verdictLine1(verdict, underline: hoveringVerdict || pinned)
                        .padding(.horizontal, 3)
                        .background(pinned ? Theme.blueBg : .clear,
                                    in: RoundedRectangle(cornerRadius: 3))
                        .padding(.horizontal, -3)
                }
                .buttonStyle(.plain)
                .onHover(perform: verdictHoverChanged)
            } else {
                verdictLine1(verdict, underline: false)
            }
            // E-08: the detail line's card is one card per verdict family (`detailLive`).
            if let line2 = verdict.line2 {
                HeaderCaptionText(text: line2, restColour: Theme.textSecondary)
                    .explainable(.verdictDetail, body: verdict.detailLive?.text)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// `Forecast details` / `Reading details` (item 14): closed by default, decided as one value by
    /// the formatter (`HeaderSection.details`). Closed, the row keeps the reading's age on the
    /// right — once; a stale reading's stamp only where the verdict above does not already say it.
    /// Open, it reveals the evidence in its own units (a monthly's daily pace, amount and reset),
    /// the leading limit's published burn, the verdict's inputs, and the technical source line;
    /// the closed summary steps aside so the age is still said once.
    @ViewBuilder
    private var detailsDisclosure: some View {
        let details = header.details
            ?? DetailsDisclosure(title: DetailsDisclosure.readingTitle, source: header.sourceTag,
                                 closedSummary: header.sourceTag?.age)
        let summary = detailsExpanded ? nil : details.closedSummary
        Divider().overlay(Theme.borderLight)
        DisclosureHeader(title: details.title,
                         titleFont: .system(size: 12, weight: .semibold),
                         isExpanded: detailsExpanded,
                         // Spoken as drawn: open, the source line below says the age.
                         spokenFact: summary.map(CompactSpoken.age),
                         spokenFactIsWarning: details.closedSummaryIsWarning,
                         toggle: { detailsExpanded.toggle() }) {
            if let summary {
                Text(summary)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(details.closedSummaryIsWarning ? StatusDot.amber.color
                                                                    : Theme.textTertiary)
            }
        }
        if detailsExpanded {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(details.facts.enumerated()), id: \.offset) { _, row in
                    RowView(row: row)
                }
                headerFactLine(details.burn)
                if let anatomy = details.anatomy {
                    VerdictAnatomyView(anatomy: anatomy, chrome: false)
                }
                if let tag = details.source {
                    SourceTagView(tag: tag)
                }
            }
            .transition(reduceMotion ? .identity : .opacity)
        }
    }

    /// One header fact. An `.inapplicable` fact renders nothing — the shape cannot support the
    /// quantity, and a dash there would read as *we failed to fetch it* (Baseline §15.2).
    @ViewBuilder
    private func headerFactLine(_ fact: HeaderFact?) -> some View {
        if let fact, fact.isApplicable {
            HeaderFactRow(fact: fact)
                .explainable(fact.explanation, site: "header fact",
                             body: fact.explanationBody ?? registryCard(fact.explanation))
        }
    }

    /// The registry card for `element` on this tab, `nil` outside an `ExplanationContext`.
    private func registryCard(_ element: ExplanationElement) -> String? {
        explanation.flatMap { ExplanationRegistry.card(element, tool: $0.tool, grain: $0.grain) }
    }

    /// Line 1 with its optional §1.6 money-glyph prefix — one builder for the clickable and the
    /// inert form so the two can never drift apart in type or colour.
    @ViewBuilder
    private func verdictLine1(_ verdict: HeaderVerdict, underline: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            // §1.6 money glyph as a verdict prefix (accruing row, D-31): charging colour semantics
            // via the shared Theme.money path, independent of the sentence colour. A glyph, never
            // an amount (D-24).
            if verdict.moneyPrefix, let money = Theme.money(.charging) {
                Text(verdict.moneySymbol)
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(money)
            }
            Text(verdict.line1)
                .font(.callout.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(verdict.colour.color)
                .underline(underline, color: verdict.colour.color)
        }
        .contentShape(Rectangle())
    }
}

/// A fact is a real label/value row, not a middot sentence. It wraps under accessibility sizes
/// but keeps the numeric edge aligned at the standard popover width.
private struct HeaderFactRow: View {
    let fact: HeaderFact
    @Environment(\.explanationHovered) private var hovered

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(fact.label)
                .explanationLabelTell(hovered, restColour: Theme.textSecondary)
            Spacer(minLength: 8)
            Text(fact.value)
                .fontWeight(.medium)
                .monospacedDigit()
                .foregroundStyle(fact.dot == .grey ? Theme.textPrimary : fact.dot.color)
                .multilineTextAlignment(.trailing)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The expanded anatomy block (UI Spec Part 3 §5.3): the inputs as rows, the comparison, and the
/// flip line — verdict tier, so it may say "you". Renders exactly what `VerdictAnatomy` carries;
/// nothing is computed here (PATTERNS.md: views hold no business logic). The `*…*` in the flip
/// line marks the quoted next verdict and renders as emphasis.
struct VerdictAnatomyView: View {
    let anatomy: VerdictAnatomy
    var pinned: Bool = false
    /// `false` inside `Forecast details` (item 14): the same rows, inline, without the card.
    var chrome: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if pinned {
                Text("PINNED · ESC")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(0.4)
                    .foregroundStyle(Theme.blue)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            ForEach(Array(anatomy.rows.enumerated()), id: \.offset) { _, row in
                RowView(row: row, font: .caption)
            }
            Divider().padding(.vertical, 3)
            Text(anatomy.comparison)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let flip = anatomy.flip {
                Text(emphasised(flip))
                    .font(.caption)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .modifier(AnatomyChrome(enabled: chrome))
    }

    private func emphasised(_ markdown: String) -> AttributedString {
        (try? AttributedString(markdown: markdown,
                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
    }
}

private struct AnatomyChrome: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.hoverCardChrome() } else { content }
    }
}

/// The overview's title line (item 14): the limit or state the number below describes.
private struct HeaderTitleText: View {
    let text: String
    @Environment(\.explanationHovered) private var hovered

    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .explanationLabelTell(hovered, restColour: Theme.textPrimary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The §2.2 long-limit strip: a dot and a sentence on the tier's own tinted wash (REV-96 §2.4 —
/// STEP_195). Drawn exactly as the mockup has it and with the tokens the model-warning box
/// already uses, so `ThemeContrastTests` covers the pair without a new one.
///
/// **No motion.** The strip appears and disappears with a state change like every other element
/// on this header; nothing pulses, and the menu bar next to it does not either (D-117 keeps the
/// rotating reminder out of this revision).
private struct LongLimitStripView: View {
    let strip: LongLimitStrip
    let card: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            StatusDotView(dot: strip.cue, diameter: 6)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            Text(strip.text)
                .font(.caption.weight(.medium))
                .foregroundStyle(strip.cue.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.tint(strip.cue), in: RoundedRectangle(cornerRadius: 6))
        .explainable(strip.explanation, site: "long limit strip",
                     body: card, live: strip.explanationLive?.text)
        // STEP_180: the tier is carried by hue here, so the spoken form says it in words.
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(strip.cue.accessibilityStatusWord))
    }
}

/// A muted header caption (the D-58 window scope, verdict line 2) that carries the label tell
/// while hovered (STEP_111).
private struct HeaderCaptionText: View {
    let text: String
    let restColour: Color
    @Environment(\.explanationHovered) private var hovered

    var body: some View {
        Text(text)
            .explanationLabelTell(hovered, restColour: restColour)
            .monospacedDigit()
            .font(.subheadline)
    }
}

/// The header's rendered height, so the anatomy card can hang exactly under it.
private struct HeaderHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
