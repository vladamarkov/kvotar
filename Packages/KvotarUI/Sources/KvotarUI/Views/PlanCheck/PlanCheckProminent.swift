import SwiftUI

/// When the window's and its sheets' prominent buttons are drawn prominent: while their window is
/// the key window, or the main window under one of its sheets.
enum PlanCheckProminence {
    static func prominent(_ state: ControlActiveState) -> Bool { state != .inactive }
}

/// The system's bordered styles hand a button to AppKit, which draws its bezel from the real
/// window's and app's state while SwiftUI picks the label's colour from its own: with another app
/// in front that gave a white label on the white inactive bezel, and swapping in `.bordered` at
/// that moment put a new AppKit button in the inactive window that drew as an empty gap. So while
/// inactive the button is drawn by SwiftUI alone, in Kvotar's colours: the label in the primary
/// text colour on the card fill, inside the border.
private struct PlanCheckInactiveButtonStyle: ButtonStyle {
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let large = size == .large
        let shape = RoundedRectangle(cornerRadius: large ? 7 : 6, style: .continuous)
        configuration.label
            .font(.system(size: 13))
            .foregroundStyle(enabled ? Theme.textPrimary : Theme.textTertiary)
            .padding(.horizontal, 8)
            .frame(minHeight: large ? 28 : 20)
            .background(shape.fill(configuration.isPressed ? Theme.hoverFill : Theme.card))
            .overlay(shape.strokeBorder(Theme.border, lineWidth: 1))
            .contentShape(shape)
    }
}

private struct PlanCheckProminentModifier: ViewModifier {
    /// A sheet's default button (Return) rather than a filled button in the window.
    let defaultAction: Bool
    @Environment(\.controlActiveState) private var state

    @ViewBuilder func body(content: Content) -> some View {
        if !PlanCheckProminence.prominent(state) {
            content.buttonStyle(PlanCheckInactiveButtonStyle())
        } else if defaultAction {
            content.keyboardShortcut(.defaultAction)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}

extension View {
    /// The system's prominent look while the window is active, Kvotar's own quiet one while it is
    /// not; a sheet's default button keeps Return only while active (an inactive window takes no
    /// keys).
    func planCheckProminent(defaultAction: Bool = false) -> some View {
        modifier(PlanCheckProminentModifier(defaultAction: defaultAction))
    }
}
