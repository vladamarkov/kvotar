import SwiftUI
import KvotarCore

/// Plan Check's way in from the popover (rulings 32, 34 and 37): the plan row below the limits is
/// one button. With advice it is a soft card (filled, hairline border, rounded): the advice is the
/// title in the primary text colour and, under a `Consider …` heading only, one reason line in
/// smaller quieter type that truncates at its end; only `Review access options` during a block has
/// an icon, the red warning triangle. Without advice, a quiet row with no card: the plan alone on
/// one line. `Plan Check ›` at the right is the destination, not a button of its own.
/// One hover highlight for the whole row, and one focus ring drawn only while focus came from the
/// Tab key (`keyboardOnlyFocus`): the row never takes focus by itself. A click, or Return or Space
/// once tabbed to, opens this tool's tab. The words come from `PlanCheckDisplay.popoverRow`. Not
/// tagged for explanations.
struct PlanCheckEntryRow: View {
    let row: PlanCheckPopoverRow
    let onOpen: () -> Void
    /// Where the text column starts, from the row's container: the popover's margin where the row
    /// stands alone (first on a page with nothing above it), 0 inside the overview, whose content
    /// is already at that margin. The quiet row's text lines up with the column; the card reaches
    /// a little past it on both sides.
    var margin: CGFloat = Theme.sectionInset
    @State private var hovered = false
    @State private var ring = false

    var body: some View {
        Button(action: onOpen) {
            content
                .padding(.horizontal, row.hasAdvice ? 10 : 8)
                .padding(.vertical, row.hasAdvice ? 9 : 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlanCheckRowButtonStyle(hovered: hovered, card: row.hasAdvice))
        .keyboardOnlyFocus(mark: $ring)
        .focusEffectDisabled()
        .overlay(
            RoundedRectangle(cornerRadius: Self.radius)
                .stroke(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                .opacity(ring ? 1 : 0)
                .allowsHitTesting(false)
        )
        .onKeyPress(keys: [.return, .space]) { _ in
            onOpen()
            return .handled
        }
        .onHover { hovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(row.accessibilityLabel))
        .accessibilityValue(Text(row.accessibilityValue))
        .accessibilityHint(Text(row.help))
        .accessibilityAction { onOpen() }
        .help(row.tooltip)
        .padding(.horizontal, margin - (row.hasAdvice ? Self.cardReach : 8))
        .padding(.top, margin > 0 ? 3 : 0)
        .padding(.bottom, margin > 0 ? 2 : 0)
    }

    /// How far the card reaches past the text column: its text sits that far in.
    static let cardReach: CGFloat = 5

    static let radius: CGFloat = 8

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                title
                Spacer(minLength: 8)
                destination
            }
            if let reason = row.reason {
                Text(reason)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    /// The advice, which wraps rather than being cut; or the plan alone on one line.
    private var title: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if row.icon == .blocked {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.red)
                    .frame(width: 13)
            }
            if row.hasAdvice {
                Text(row.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(row.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private var destination: some View {
        Text(row.destination)
            .font(.caption.weight(.medium))
            .foregroundStyle(hovered ? Theme.blueHover : Theme.blue)
            .fixedSize()
    }
}

/// The row's one highlight: the card's fill at rest (none on the quiet row), a fill under the
/// pointer, a deeper one while pressed; the card keeps its hairline border throughout.
private struct PlanCheckRowButtonStyle: ButtonStyle {
    let hovered: Bool
    let card: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: PlanCheckEntryRow.radius)
        configuration.label
            .background(
                shape.fill(configuration.isPressed ? Theme.badgeFill
                           : hovered ? Theme.hoverFill
                           : card ? Theme.sectionFill : Color.clear)
            )
            .overlay(shape.strokeBorder(card ? Theme.borderLight : Color.clear, lineWidth: 1))
    }
}
