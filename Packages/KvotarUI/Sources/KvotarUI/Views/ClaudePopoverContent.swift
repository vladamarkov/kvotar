import SwiftUI
import KvotarCore

/// Claude tab body (UI Spec §REV92). Renders the loading / idle cards or the approved section
/// stack depending on `phase`. Pure rendering from the display state — no logic.
///
/// The order is the contract's: delta → header → recommendation → `OTHER LIMITS` →
/// `USAGE BREAKDOWN` → `LOCAL ACTIVITY · ESTIMATED VALUE` → credits. The Account-quota,
/// Burn-rate, Monthly and two-part local sections were retired at the STEP_178 cutover; their
/// facts live on the header and in the two sections above.
struct ClaudePopoverContent: View {
    let state: ClaudeDisplayState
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
            : PlanCheckDisplay.popoverRow(.claude, plan: state.header?.planBadge, line: planCheckLine)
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
                LoadingCardView(tool: .claude)
            case .idle:
                planRow
                IdleCardView(tool: .claude)
            case .firstRun:
                FirstRunCardView(tool: .claude)
            case .content:
                // Row 0 (REV-68/D-75): only on the open where the §2.8 gate passed; above the
                // header, gone on click or with the popover, never re-computed while open.
                if let deltaLine {
                    DeltaLineView(text: deltaLine, onDismiss: onDismissDeltaLine)
                }
                if let header = state.header {
                    // Plan Check's row is inside the overview, below the limits (ruling 37).
                    HeaderSectionView(header: header, dot: state.dot, tool: .claude,
                                      otherLimits: state.otherLimits, planRow: planRowModel,
                                      onOpenPlanCheck: onOpenPlanCheck ?? {})
                } else {
                    planRow
                }
                // Recommendation directly under the header (§0.6 v4.6): in critical states the
                // action is the second thing seen, not the last. The near-cap deep link
                // (E5, REV-40) rides along when present — admin-facing, the seat cannot self-serve.
                if let recommendation = state.recommendation {
                    RecommendationSectionView(text: recommendation,
                                              severity: state.recommendationSeverity,
                                              linkURL: state.recommendationURL,
                                              linkLabel: "Manage in Claude web ↗")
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
                // Usage-credits card (§2.4a): renders last on the Claude tab, below the estimated
                // value section. Present whenever the account exposes an extra_usage object; nil
                // (suppressed) only for Enterprise / no pay-as-you-go.
                if let credits = state.creditsCard {
                    CreditsCardSectionView(section: credits)
                }
            }
        }
        // What every explainable element on this tab needs to resolve its card (STEP_111): the
        // copy column and the freeze reason the source-tag card may name.
        .environment(\.explanationContext,
                     ExplanationContext(tool: .claude, freeze: state.sourceFreeze))
    }
}
