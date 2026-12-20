import SwiftUI

/// The window's hover cards (ruling 26 f): the popover's card (`ExplanationCardView`, its chrome
/// and its placement, 6 pt below the element or above where below would leave the page) on the
/// popover's timings, through `PlanCheckHoverCards`. Copy comes from `PlanCheckDisplay`.

struct PlanCheckCardAnchor {
    let bounds: Anchor<CGRect>
    let text: String
}

struct PlanCheckCardAnchorKey: PreferenceKey {
    static let defaultValue: [String: PlanCheckCardAnchor] = [:]
    static func reduce(value: inout [String: PlanCheckCardAnchor], nextValue: () -> [String: PlanCheckCardAnchor]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension View {
    /// Makes this view a hover-card target named `id` (unique in the window); nil `text` leaves
    /// it as it is. Hover opens the card after the popover's delay, keyboard focus at once; the
    /// card's words are also its accessibility hint. `focusable`: a plain label or key entry,
    /// which takes no keyboard focus of its own, is made a stop so the keyboard reaches its card.
    @ViewBuilder
    func planCheckCard(_ id: String, _ text: String?, focusable: Bool = false) -> some View {
        if let text, focusable {
            self.focusable().modifier(PlanCheckCardModifier(id: id, text: text))
        } else if let text {
            modifier(PlanCheckCardModifier(id: id, text: text))
        } else {
            self
        }
    }
}

private struct PlanCheckCardModifier: ViewModifier {
    let id: String
    let text: String
    @EnvironmentObject private var cards: PlanCheckHoverCards
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .onHover { cards.hover(id, hovering: $0) }
            .focused($focused)
            .onChange(of: focused) { _, now in cards.focus(id, focused: now) }
            .accessibilityHint(Text(ExplanationCardView.rendered(text)))
            .anchorPreference(key: PlanCheckCardAnchorKey.self, value: .bounds) {
                [id: PlanCheckCardAnchor(bounds: $0, text: text)]
            }
    }
}

/// Draws the one active card over the page, in the page's own coordinates, so it scrolls with
/// the element it explains. At most 320 pt wide, from the element's leading edge, kept inside
/// the page.
struct PlanCheckCardOverlay: View {
    let anchors: [String: PlanCheckCardAnchor]
    @ObservedObject var cards: PlanCheckHoverCards
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Each card's measured height, per element as the popover keeps them: a card is clear until
    /// its own measurement lands.
    @State private var heights: [String: CGFloat] = [:]

    var body: some View {
        GeometryReader { geo in
            if let id = cards.active, let anchor = anchors[id] {
                let rect = geo[anchor.bounds]
                let width = min(320, max(0, geo.size.width - 26))
                let x = min(max(13, rect.minX), max(13, geo.size.width - 13 - width))
                let height = heights[id] ?? 0
                let below = rect.maxY + 6 + height <= geo.size.height
                let y = below ? rect.maxY + 6 : max(0, rect.minY - 6 - height)
                ExplanationCardView(content: .init(body: anchor.text))
                    .frame(width: width)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(GeometryReader { card in
                        Color.clear.preference(key: PlanCheckCardHeightKey.self, value: card.size.height)
                    })
                    .onPreferenceChange(PlanCheckCardHeightKey.self) { heights[id] = $0 }
                    .opacity(heights[id] == nil ? 0 : 1)
                    .offset(x: x, y: y)
                    .onHover { cards.cardHover($0) }
                    .id(id)
                    .transition(reduceMotion ? .identity : .opacity)
                    .accessibilityHidden(true)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: cards.active)
    }
}

private struct PlanCheckCardHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
