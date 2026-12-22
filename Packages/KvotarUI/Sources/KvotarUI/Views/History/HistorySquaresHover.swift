import SwiftUI
import KvotarCore

// The squares' own hover label (docs/spec/history-v2.md, "The Work table"): the day under the
// pointer is worked out from the pointer's place alone, its square is outlined, and a small dark
// label with the square's `tip` stands beside the pointer at once. The system tooltip is not used:
// on the page it never showed. The label is drawn over the scroll view, inside what it shows, so
// no row covers it and no edge cuts it, and is not an accessibility element: the spoken cell
// already says the row.

/// Which square a point falls on. A square owns its own place and the gap after it, so the
/// pointer never falls between two; a blank square (outside the period) is no day.
enum HistorySquareHit {

    /// The column (or row) of `count` squares of `size`, `gap` apart, that `x` falls in.
    static func slot(_ x: CGFloat, count: Int, size: CGFloat, gap: CGFloat) -> Int? {
        let step = size + gap
        guard x >= 0, x < CGFloat(count) * step - gap else { return nil }
        return min(Int(x / step), count - 1)
    }

    /// The strip's square at `point`, measured from the first square's top left: its index, or
    /// nil off the squares or on a blank one.
    static func strip(_ point: CGPoint, squares: [HistoryPage.DaySquare],
                      size: CGFloat = HistoryPageTheme.stripSquare,
                      gap: CGFloat = HistoryPageTheme.stripGap) -> Int? {
        guard point.y >= 0, point.y < size, let i = slot(point.x, count: squares.count, size: size, gap: gap),
              squares[i].tip != nil else { return nil }
        return i
    }

    /// The year grid's square at `point`, measured from the first week's Sunday: its week and day,
    /// or nil off the squares or on a blank one.
    static func grid(_ point: CGPoint, weeks: [[HistoryPage.DaySquare]],
                     size: CGFloat = HistoryPageTheme.gridSquare,
                     gap: CGFloat = HistoryPageTheme.gridGap) -> (week: Int, day: Int)? {
        guard let w = slot(point.x, count: weeks.count, size: size, gap: gap),
              let d = slot(point.y, count: weeks[w].count, size: size, gap: gap),
              weeks[w][d].tip != nil else { return nil }
        return (w, d)
    }
}

/// Where the label stands: below and right of the pointer; above it where it would cross the
/// visible area's bottom, left of it where it would cross the right edge, both at a corner. Never
/// outside the visible area while it fits.
enum HistoryHoverPlacement {
    static func origin(pointer: CGPoint, label: CGSize, visible: CGRect,
                       offset: CGFloat = HistoryPageTheme.hoverLabelOffset) -> CGPoint {
        var x = pointer.x + offset, y = pointer.y + offset
        if x + label.width > visible.maxX { x = pointer.x - offset - label.width }
        if y + label.height > visible.maxY { y = pointer.y - offset - label.height }
        x = min(max(x, visible.minX), max(visible.minX, visible.maxX - label.width))
        y = min(max(y, visible.minY), max(visible.minY, visible.maxY - label.height))
        return CGPoint(x: x, y: y)
    }
}

/// The label under way: its text, where the hovered squares start and the pointer within them.
struct HistoryHoverLabel: Equatable {
    let text: String
    let origin: Anchor<CGPoint>
    let pointer: CGPoint
}

struct HistoryHoverLabelKey: PreferenceKey {
    static let defaultValue: HistoryHoverLabel? = nil
    static func reduce(value: inout HistoryHoverLabel?, nextValue: () -> HistoryHoverLabel?) {
        value = value ?? nextValue()
    }
}

/// For pictures: a pointer already over one tool's squares.
struct HistoryHoverSeed: Equatable {
    let tool: Tool
    let point: CGPoint
}

private struct HistoryHoverSeedKey: EnvironmentKey {
    static let defaultValue: HistoryHoverSeed? = nil
}

extension EnvironmentValues {
    var historyHoverSeed: HistoryHoverSeed? {
        get { self[HistoryHoverSeedKey.self] }
        set { self[HistoryHoverSeedKey.self] = newValue }
    }
}

/// Tracks the pointer over a run of squares: `locate` gives the hovered square's frame and tip
/// for a point, or nil. The hovered square is outlined; the label is handed up to the page.
struct HistorySquaresHover: ViewModifier {
    let tool: Tool
    let locate: (CGPoint) -> (frame: CGRect, tip: String)?

    @State private var pointer: CGPoint?
    @Environment(\.historyHoverSeed) private var seed

    private typealias T = HistoryPageTheme

    func body(content: Content) -> some View {
        let shown = pointer ?? (seed?.tool == tool ? seed?.point : nil)
        let hit = shown.flatMap(locate)
        content
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let point): pointer = point
                case .ended: pointer = nil
                }
            }
            .overlay(alignment: .topLeading) {
                if let hit {
                    RoundedRectangle(cornerRadius: 2)
                        .strokeBorder(T.hoverOutline, lineWidth: 1.5)
                        .frame(width: hit.frame.width + 3, height: hit.frame.height + 3)
                        .offset(x: hit.frame.minX - 1.5, y: hit.frame.minY - 1.5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .anchorPreference(key: HistoryHoverLabelKey.self, value: .topLeading) { origin in
                guard let hit, let shown else { return nil }
                return HistoryHoverLabel(text: hit.tip, origin: origin, pointer: shown)
            }
    }
}

extension View {
    /// A strip's squares, laid out from their first square's top left.
    func stripHover(_ squares: [HistoryPage.DaySquare], tool: Tool) -> some View {
        modifier(HistorySquaresHover(tool: tool) { point in
            guard let i = HistorySquareHit.strip(point, squares: squares), let tip = squares[i].tip else { return nil }
            let step = HistoryPageTheme.stripSquare + HistoryPageTheme.stripGap
            return (CGRect(x: CGFloat(i) * step, y: 0, width: HistoryPageTheme.stripSquare,
                           height: HistoryPageTheme.stripSquare), tip)
        })
    }

    /// A year grid's squares, laid out from the first week's Sunday.
    func gridHover(_ weeks: [[HistoryPage.DaySquare]], tool: Tool) -> some View {
        modifier(HistorySquaresHover(tool: tool) { point in
            guard let at = HistorySquareHit.grid(point, weeks: weeks), let tip = weeks[at.week][at.day].tip else {
                return nil
            }
            let step = HistoryPageTheme.gridSquare + HistoryPageTheme.gridGap
            return (CGRect(x: CGFloat(at.week) * step, y: CGFloat(at.day) * step, width: HistoryPageTheme.gridSquare,
                           height: HistoryPageTheme.gridSquare), tip)
        })
    }

    /// The hover label over a scroll view, beside the pointer and inside what the scroll view
    /// shows (`HistoryHoverPlacement`), measured as drawn.
    func historyHoverLabel() -> some View {
        overlayPreferenceValue(HistoryHoverLabelKey.self) { label in
            GeometryReader { proxy in
                if let label {
                    let base = proxy[label.origin]
                    let pointer = CGPoint(x: base.x + label.pointer.x, y: base.y + label.pointer.y)
                    let visible = CGRect(origin: .zero, size: proxy.size)
                    let place = { (d: ViewDimensions) in
                        HistoryHoverPlacement.origin(pointer: pointer, label: CGSize(width: d.width, height: d.height),
                                                     visible: visible)
                    }
                    HistoryHoverLabelView(text: label.text)
                        .fixedSize()
                        .alignmentGuide(.leading) { -place($0).x }
                        .alignmentGuide(.top) { -place($0).y }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// The small dark label: the square's date and tokens.
struct HistoryHoverLabelView: View {
    let text: String

    private typealias T = HistoryPageTheme

    var body: some View {
        Text(text)
            .font(T.label)
            .foregroundStyle(T.text)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 5).fill(T.hoverLabelFill))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(T.border, lineWidth: 1))
    }
}
