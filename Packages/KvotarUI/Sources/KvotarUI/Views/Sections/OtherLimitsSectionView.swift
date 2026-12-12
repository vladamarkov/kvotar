import SwiftUI

/// The overview's limit rows (item 14, formerly the `OTHER LIMITS` section): every limit the
/// hero is *not* describing, each exactly once — account limits first, then one group per model
/// allowance with each reported window as its own row. They sit inside the overview so they stay
/// visible with every disclosure closed, including while credits pay (`leadRow` is then the spent
/// quota the charging lead replaced). Their source is the overview's own, stated once there.
struct OverviewLimitsView: View {
    var leadRow: OtherLimitRow? = nil
    let section: OtherLimitsSection?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let leadRow {
                OtherLimitRowView(row: leadRow)
            }
            ForEach(Array((section?.rows ?? []).enumerated()), id: \.offset) { _, row in
                OtherLimitRowView(row: row)
            }
            ForEach(Array((section?.modelGroups ?? []).enumerated()), id: \.offset) { _, group in
                VStack(alignment: .leading, spacing: 0) {
                    if group.showsHeading {
                        Text(group.name)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.top, 8)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(Array(group.rows.enumerated()), id: \.offset) { _, row in
                        OtherLimitRowView(row: row)
                            .padding(.leading, group.showsHeading ? 10 : 0)
                    }
                }
            }
        }
    }
}

/// One limit: its name and what is left, then its own muted detail lines.
///
/// Two states the row can be in beyond plain (REV-96 §2.4 — STEP_195). **Blocked:** another
/// limit's block makes this one unusable, so the whole row steps back to tertiary ink — the value
/// already ends `· blocked by the weekly` and the dot is already gone, and a row in full contrast
/// beside them would still read as an offer. **Highlighted:** this row is the one the strip under
/// the verdict is about, so it sits on a faint chip; the reader who reads the strip and looks down
/// the list should not have to work out which of three rows it meant.
private struct OtherLimitRowView: View {
    let row: OtherLimitRow
    @Environment(\.explanationContext) private var explanation

    /// Tertiary everywhere on a blocked row — label, value, reset and meta together, because a
    /// half-dimmed row reads as an error rather than as withdrawn quota.
    private var valueColour: Color {
        if row.isBlocked { return Theme.textTertiary }
        if row.isStale { return Theme.textSecondary }
        return row.cue?.color ?? Theme.textPrimary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                OtherLimitLabel(text: row.label, blocked: row.isBlocked)
                    .explainable(row.explanation, site: row.label,
                                 body: card(row.explanation),
                                 live: row.explanationLive?.text,
                                 bridge: row.explanationBridge?.text)
                Spacer(minLength: 8)
                if let cue = row.cue, !row.isModelWarning, cue != .green {
                    StatusDotView(dot: cue, diameter: 6)
                        .accessibilityHidden(true)
                }
                Text(row.value)
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(valueColour)
                    .multilineTextAlignment(.trailing)
                    // The tone is a colour; spoken, it is said in words.
                    .accessibilityValue(Text(row.cue.map(\.accessibilityStatusWord) ?? ""))
            }
            .fixedSize(horizontal: false, vertical: true)
            // `Running low · only this model · resets Sep 14` — the model's own state in words,
            // then the reset, on one muted line under the label.
            if row.note != nil || row.reset != nil {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    if let note = row.note {
                        detailText(row.reset == nil ? note : "\(note) · ")
                    }
                    if let reset = row.reset {
                        resetText(reset)
                    }
                }
            }
            // `$69.16 of $120.00` — the money meter's own amounts beside its percentage.
            if let detail = row.detail {
                detailText(detail)
            }
            // `Set by your organization · ~$3.96/day · on pace` (E-16).
            if let meta = row.meta {
                if let element = meta.explanation {
                    detailText(meta.text)
                        .explainable(element, site: "\(row.label) pace", body: card(element))
                } else {
                    detailText(meta.text)
                }
            }
        }
        .padding(.vertical, row.isModelWarning ? 7 : 5)
        .padding(.horizontal, row.isModelWarning ? 10 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A model allowance at its warning line or used up is a tinted row in its own tone, with
        // a leading edge in the same hue (item 14); a healthy one stays a quiet row. The row the
        // §2.2 strip is about sits on a faint neutral chip.
        .background {
            if row.isModelWarning, let cue = row.cue {
                RoundedRectangle(cornerRadius: 6).fill(Theme.tint(cue))
                    .overlay(alignment: .leading) {
                        Rectangle().fill(cue.color).frame(width: 3)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else if row.isHighlighted {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Theme.rowHighlight)
                    .padding(.horizontal, -7)
            }
        }
        .padding(.vertical, row.isModelWarning ? 3 : 0)
        .overlay(alignment: .top) {
            if !row.isModelWarning {
                Rectangle().fill(Theme.borderLight).frame(height: 1)
            }
        }
    }

    @ViewBuilder
    private func resetText(_ reset: String) -> some View {
        let text = Text(row.note == nil ? Self.capitalisedFirst(reset) : reset)
            .font(.caption)
            .foregroundStyle(Theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .help(row.resetAccessibilityText ?? reset)
            .accessibilityLabel(Text(row.resetAccessibilityText ?? reset))
        if let element = row.resetExplanation {
            text.explainable(element, site: "\(row.label) reset", body: card(element))
        } else {
            text
        }
    }

    /// `resets 6:12 am` reads as a line of its own under the label: `Resets 6:12 am`.
    static func capitalisedFirst(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    private func detailText(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(Theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func card(_ element: ExplanationElement) -> String? {
        guard let explanation else { return nil }
        return ExplanationRegistry.card(element, tool: explanation.tool, grain: explanation.grain)
    }
}

private struct OtherLimitLabel: View {
    let text: String
    var blocked: Bool = false
    @Environment(\.explanationHovered) private var hovered

    var body: some View {
        Text(text)
            .font(.callout)
            .explanationLabelTell(hovered,
                                  restColour: blocked ? Theme.textTertiary : Theme.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
