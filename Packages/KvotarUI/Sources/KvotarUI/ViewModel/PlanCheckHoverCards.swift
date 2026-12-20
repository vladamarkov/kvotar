import Foundation

/// The Plan check window's hover cards (ruling 26 f): the popover's gesture, on the popover's
/// timings (`ExplanationTiming`). The pointer resting on an element for the peek delay opens its
/// card; every element waits the full delay, so sweeping past opens nothing; leaving ends it after
/// the grace unless the pointer went into the card or back onto it. Keyboard focus shows the card
/// at once. One card at a time, nothing pinned, nothing kept. The popover keeps its own state on
/// `AppViewModel`; the window has no registry elements, so it is keyed by the element's name.
@MainActor
public final class PlanCheckHoverCards: ObservableObject {
    /// The element under the pointer: its label shows the hover tell.
    @Published public private(set) var hovered: String?
    @Published private var peeked: String?
    @Published private var focused: String?
    private var cardHovered = false
    private var timer: Task<Void, Never>?
    private var endTimer: Task<Void, Never>?

    public var hoverPeekDelay: Duration = ExplanationTiming.peekDelay
    public var hoverGraceLeave: Duration = ExplanationTiming.graceLeave
    public var hoverClock: any Clock<Duration> = ContinuousClock()

    public init() {}

    /// The card to draw: the focused element's, else the one peeked.
    public var active: String? { focused ?? peeked }

    public func hover(_ id: String, hovering: Bool) {
        if hovering {
            hovered = id
            timer?.cancel()
            timer = Task { @MainActor [weak self] in
                guard let self else { return }
                try? await self.hoverClock.sleep(for: self.hoverPeekDelay)
                guard !Task.isCancelled, self.hovered == id else { return }
                self.endTimer?.cancel()
                self.peeked = id
            }
        } else {
            if hovered == id { hovered = nil }
            timer?.cancel()
            scheduleEnd()
        }
    }

    /// The pointer entered or left the card itself: entering keeps it; leaving ends it after the
    /// same grace.
    public func cardHover(_ hovering: Bool) {
        cardHovered = hovering
        if hovering {
            timer?.cancel()
            endTimer?.cancel()
        } else {
            scheduleEnd()
        }
    }

    /// Keyboard focus reached or left an element: its card shows at once and goes with it.
    public func focus(_ id: String, focused isFocused: Bool) {
        if isFocused { focused = id } else if focused == id { focused = nil }
    }

    /// An info button pressed (a click, or Space from the keyboard): its card at once, or gone if
    /// it is the one showing.
    public func toggle(_ id: String) {
        timer?.cancel()
        endTimer?.cancel()
        if active == id {
            peeked = nil
            if focused == id { focused = nil }
        } else {
            peeked = id
        }
    }

    /// Drop every card at once: a page or account switch.
    public func reset() {
        timer?.cancel()
        endTimer?.cancel()
        cardHovered = false
        if hovered != nil { hovered = nil }
        if peeked != nil { peeked = nil }
        if focused != nil { focused = nil }
    }

    private func scheduleEnd() {
        endTimer?.cancel()
        guard let showing = peeked else { return }
        endTimer = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await self.hoverClock.sleep(for: self.hoverGraceLeave)
            guard !Task.isCancelled, self.peeked == showing, self.hovered != showing,
                  !self.cardHovered else { return }
            self.peeked = nil
        }
    }
}
