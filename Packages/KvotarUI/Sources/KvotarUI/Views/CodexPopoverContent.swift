import SwiftUI
import KvotarCore

/// Codex tab body (UI Spec §REV92) — the twin of the Claude tab plus the two Codex-only notes
/// and the Enterprise credits/spend card. Pure rendering.
struct CodexPopoverContent: View {
    let state: CodexDisplayState
    /// The "Since you last looked" line for this tab (§2.8 row 0 — STEP_112); nil = absent.
    var deltaLine: String? = nil
    var onDismissDeltaLine: () -> Void = {}
    /// Opens History at this provider's own local day, on the project breakdown.
    var onOpenProjects: () -> Void = {}
    /// The reader picked another Usage breakdown period.
    var onSelectPeriod: (LocalReportPeriod) -> Void = { _ in }
    /// The reader picked a view on the `By product | By project` switch.
    var onSelectView: (LocalActivitySection.View) -> Void = { _ in }
    /// The in-place expansion of the hidden projects, and the click that opens it.
    var projectsExpanded: Bool = false
    var onExpandProjects: () -> Void = {}
    /// The Plan check's recommendation for this tab's account, in the plan row (ruling 29 c).
    var planCheckLine: PlanCheckPopoverLine? = nil
    /// Nil draws no plan row, and the header names the plan: previews and pictures.
    var onOpenPlanCheck: (() -> Void)? = nil

    /// Plan Check's one way in for this tool (ruling 37): its words, where the row is drawn.
    private var planRowModel: PlanCheckPopoverRow? {
        onOpenPlanCheck == nil ? nil
            : PlanCheckDisplay.popoverRow(.codex, plan: state.header?.planBadge, line: planCheckLine)
    }

    /// The row on its own, first, on a page with no overview to put it in: loading, idle, or no
    /// header. With an overview it sits inside it, below the limits.
    @ViewBuilder private var planRow: some View {
        if let onOpenPlanCheck, let row = planRowModel {
            PlanCheckEntryRow(row: row, onOpen: onOpenPlanCheck)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch state.phase {
            case .loading:
                // The way into Plan Check stays while the tab loads or idles, so it is never out of reach.
                planRow
                LoadingCardView(tool: .codex)
            case .idle:
                planRow
                IdleCardView(tool: .codex)
            case .firstRun:
                FirstRunCardView(tool: .codex)
            case .content:
                // Row 0 (REV-68/D-75): only on the open where the §2.8 gate passed; above the
                // header, gone on click or with the popover, never re-computed while open.
                if let deltaLine {
                    DeltaLineView(text: deltaLine, onDismiss: onDismissDeltaLine)
                }
                if let header = state.header {
                    // Plan Check's row is inside the overview, below the limits (ruling 37).
                    HeaderSectionView(header: header, dot: state.dot, tool: .codex,
                                      otherLimits: state.otherLimits, planRow: planRowModel,
                                      onOpenPlanCheck: onOpenPlanCheck ?? {})
                } else {
                    planRow
                }
                // Both notes describe the account's own allowance, so they sit with the header
                // rather than with a limits list a single-limit account never draws (STEP_178).
                if state.quotaNote != nil || state.nullWindowNote != nil {
                    SectionCard {
                        if let note = state.quotaNote {
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let url = state.quotaNoteURL {
                            Link(CodexDisplayState.upgradeLinkLabel, destination: url)
                                .font(.caption)
                                .foregroundStyle(Theme.blue)
                        }
                        if let note = state.nullWindowNote {
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                // Recommendation directly under the header (§0.6 v4.6). The near-cap deep link
                // (E5, REV-38) rides along when present.
                if let recommendation = state.recommendation {
                    RecommendationSectionView(text: recommendation,
                                              severity: state.recommendationSeverity,
                                              linkURL: state.recommendationURL,
                                              linkLabel: "Request limit increase ↗")
                }
                // Other limits are drawn inside the overview since item 14.
                if let local = state.localActivity {
                    LocalActivitySectionView(section: local, projectsExpanded: projectsExpanded,
                                             onOpenProjects: onOpenProjects,
                                             onExpandProjects: onExpandProjects,
                                             onSelectPeriod: onSelectPeriod,
                                             onSelectView: onSelectView)
                    LocalValueSectionView(section: local)
                }
                if let credits = state.creditsSpend {
                    CreditsSpendSectionView(section: credits)
                }
            }
        }
        // What every explainable element on this tab needs to resolve its card (STEP_111): the
        // copy column, the D-58 grain word for the E-01 `[Width]`, and the freeze reason.
        .environment(\.explanationContext,
                     ExplanationContext(tool: .codex, grain: state.windowGrain,
                                        freeze: state.sourceFreeze))
    }
}
