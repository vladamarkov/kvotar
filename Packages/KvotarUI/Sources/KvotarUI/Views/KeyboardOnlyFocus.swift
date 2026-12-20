import AppKit
import SwiftUI

/// Focus for a control that draws its own focus mark: the popover's plan row and Plan Check's
/// `Hide this suggestion`. Each is `.focusable()` so Tab reaches it without Full Keyboard Access,
/// and SwiftUI would then also hand it focus by itself: when its window opens, on a click and
/// when its view is built again after a tool-tab switch. It would show its mark, and Return or
/// Space would act on it unseen. Here focus is kept only when it arrives from the Tab key; any
/// other arrival is given straight back. It is also dropped when the window stops being key, so a
/// popover opened again starts without it.
enum KeyboardFocus {
    /// The Tab key, with or without Shift.
    static let tabKeyCode: UInt16 = 48

    /// How old the Tab key may be: the app's last event stays current until the next one, so a
    /// window opened later with no event of its own must not read an old Tab as its own.
    static let recent: TimeInterval = 1

    /// Whether focus arriving during `event` came from the keyboard: only a recent Tab key moves
    /// focus from the keyboard. Its release counts too, as SwiftUI may report the change after
    /// the key is up. A click, a window opening (no event, or the click or shortcut that opened
    /// it) and Return or Space do not. `now` is in the events' clock, seconds since startup.
    static func arrivedByKeyboard(_ event: NSEvent?,
                                  now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard let event, event.type == .keyDown || event.type == .keyUp else { return false }
        return event.keyCode == tabKeyCode && now - event.timestamp <= recent
    }

    /// What a view does when its focus changes to `focused` during `event`: whether it keeps
    /// focus, and whether it draws its mark.
    static func settle(focused: Bool, event: NSEvent?,
                       now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> (keep: Bool, mark: Bool) {
        let keep = focused && arrivedByKeyboard(event, now: now)
        return (keep, keep)
    }
}

extension View {
    /// A Tab stop that takes focus only from the Tab key (`KeyboardFocus`); `mark` is true while
    /// the view holds focus that way, for the view to draw its own focus mark.
    func keyboardOnlyFocus(mark: Binding<Bool>) -> some View {
        modifier(KeyboardOnlyFocus(mark: mark))
    }
}

private struct KeyboardOnlyFocus: ViewModifier {
    @Binding var mark: Bool
    @FocusState private var focused: Bool
    @Environment(\.controlActiveState) private var active

    func body(content: Content) -> some View {
        content
            .focusable()
            .focused($focused)
            .onChange(of: focused) { _, now in
                let settled = KeyboardFocus.settle(focused: now, event: NSApp.currentEvent)
                if now, !settled.keep { focused = false }
                mark = settled.mark
            }
            .onChange(of: active) { _, now in
                guard now != .key else { return }
                focused = false
                mark = false
            }
    }
}
