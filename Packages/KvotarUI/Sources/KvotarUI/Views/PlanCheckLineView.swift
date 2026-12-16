import SwiftUI
import KvotarCore

/// The Plan check's popover line (docs/spec/stops-and-plan-check.md, "The popover line"): the
/// conclusion in plain ink on the card, a hairline below, two separate buttons. No status colour
/// and no icon: the box above already carries any alarm. Not tagged for explanations, and nothing
/// moves.
struct PlanCheckLineView: View {
    let line: PlanCheckPopoverLine
    let onOpen: () -> Void
    let onClose: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button(action: onOpen) {
                Text(line.text)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textPrimary)
                    .underline(hovered)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .accessibilityLabel(Text(line.spoken))
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(PlanCheckDisplay.hideLine)
            .accessibilityLabel(Text(PlanCheckDisplay.hideLine))
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(Theme.card)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderLight).frame(height: 1)
        }
    }
}
