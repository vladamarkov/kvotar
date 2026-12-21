import CoreGraphics

/// Where the Plan Check window opens (docs/spec/plan-check-v2.md, ruling 31): where the click was,
/// never where the window was last left. AppKit-free, in screen coordinates with the origin at the
/// bottom left; the controller supplies the frames.
enum PlanCheckPlacement {
    enum Source: Equatable {
        /// The popover's status item, whose frame is taken before the popover closes.
        case menuBarItem
        /// The standalone Kvotar window, which closes as Plan Check opens.
        case kvotarWindow
    }

    /// What the window opens against: the source's frame and the usable frame of its display.
    struct Anchor: Equatable {
        var source: Source
        var frame: CGRect
        var screen: CGRect
    }

    /// The usable frames of the displays: the main one, for a window with no anchor, and every one,
    /// to tell whether a window left open can still be reached.
    struct Screens: Equatable {
        var main: CGRect
        var all: [CGRect]
    }

    /// How far below the menu bar a window opened from the status item hangs, as the popover does.
    static let gapBelowMenuBar: CGFloat = 32

    /// The frame for a window of `size`: centred under the status item and `gapBelowMenuBar` below
    /// the menu bar; level with and centred on the Kvotar window; else centred on the main screen.
    /// Always inside the usable screen: moved first, shrunk only where it cannot fit.
    static func frame(anchor: Anchor?, mainScreen: CGRect, size: CGSize) -> CGRect {
        let screen = anchor?.screen ?? mainScreen
        let width = min(size.width, screen.width)
        let height = min(size.height, screen.height)
        let midX: CGFloat
        let top: CGFloat
        switch anchor?.source {
        case .menuBarItem?:
            midX = anchor!.frame.midX
            top = screen.maxY - gapBelowMenuBar
        case .kvotarWindow?:
            midX = anchor!.frame.midX
            top = anchor!.frame.maxY
        case nil:
            midX = screen.midX
            top = screen.midY + height / 2
        }
        let x = min(max(midX - width / 2, screen.minX), screen.maxX - width)
        let y = min(max(top - height, screen.minY), screen.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// The smallest piece of the title bar, on one display, that can still be grabbed and dragged.
    static let draggableTitleBar = CGSize(width: 60, height: 12)

    /// Whether a draggable piece of the window's title bar is on a display: a frame left on a
    /// display that is gone, pushed off every edge, or showing only a strip of its top edge is
    /// placed again.
    static func isReachable(_ frame: CGRect, screens: [CGRect]) -> Bool {
        let titleBar = CGRect(x: frame.minX, y: frame.maxY - min(28, frame.height),
                              width: frame.width, height: min(28, frame.height))
        return screens.contains { screen in
            let seen = screen.intersection(titleBar)
            return !seen.isNull && seen.width >= draggableTitleBar.width
                && seen.height >= draggableTitleBar.height
        }
    }
}
