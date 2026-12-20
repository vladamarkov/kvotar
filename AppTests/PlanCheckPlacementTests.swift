import XCTest
import CoreGraphics

/// Where the Plan Check window opens: under the menu bar item it came from, level with and centred
/// on the Kvotar window it came from, or centred on the main screen; always inside the usable
/// screen. Screens and frames are synthetic, in AppKit's bottom-left coordinates.
final class PlanCheckPlacementTests: XCTestCase {
    /// A 1512 × 982 display whose usable part stops under a 37 pt menu bar and has no Dock.
    private let laptop = CGRect(x: 0, y: 0, width: 1512, height: 945)
    private let size = CGSize(width: 640, height: 688)

    private func item(atX x: CGFloat, on screen: CGRect) -> PlanCheckPlacement.Anchor {
        PlanCheckPlacement.Anchor(source: .menuBarItem,
                                  frame: CGRect(x: x, y: screen.maxY + 4, width: 60, height: 24),
                                  screen: screen)
    }

    func testUnderAnItemInTheMiddleCentredBelowTheMenuBar() {
        let frame = PlanCheckPlacement.frame(anchor: item(atX: 700, on: laptop), mainScreen: laptop, size: size)
        XCTAssertEqual(frame.midX, 730, "centred under the item")
        XCTAssertEqual(frame.maxY, laptop.maxY - 32, "32 pt below the menu bar")
        XCTAssertEqual(frame.size, size)
    }

    func testAnItemNearTheRightEdgeKeepsTheWindowOnScreen() {
        let frame = PlanCheckPlacement.frame(anchor: item(atX: 1440, on: laptop), mainScreen: laptop, size: size)
        XCTAssertEqual(frame.maxX, laptop.maxX)
        XCTAssertEqual(frame.maxY, laptop.maxY - 32)
        XCTAssertEqual(frame.size, size)
    }

    func testAnItemNearTheLeftEdgeKeepsTheWindowOnScreen() {
        let frame = PlanCheckPlacement.frame(anchor: item(atX: 20, on: laptop), mainScreen: laptop, size: size)
        XCTAssertEqual(frame.minX, laptop.minX)
        XCTAssertEqual(frame.size, size)
    }

    /// Too tall for the space under the gap: it moves up first, then shrinks to the usable height;
    /// too wide: it shrinks to the usable width.
    func testASmallScreenShiftsThenShrinksTheWindow() {
        let short = CGRect(x: 0, y: 0, width: 1280, height: 700)
        let shifted = PlanCheckPlacement.frame(anchor: item(atX: 600, on: short), mainScreen: short, size: size)
        XCTAssertEqual(shifted.size, size, "it fits once moved up")
        XCTAssertEqual(shifted.minY, short.minY)
        XCTAssertLessThanOrEqual(shifted.maxY, short.maxY)

        let tiny = CGRect(x: 0, y: 0, width: 600, height: 500)
        let shrunk = PlanCheckPlacement.frame(anchor: item(atX: 300, on: tiny), mainScreen: tiny, size: size)
        XCTAssertEqual(shrunk, tiny, "shrunk to the usable screen")
    }

    /// The item clicked on a second display, to the left of and below the main one: the window
    /// opens on that display, never on the main one.
    func testASecondDisplay() {
        let second = CGRect(x: -1920, y: -200, width: 1920, height: 1055)
        let frame = PlanCheckPlacement.frame(anchor: item(atX: -400, on: second), mainScreen: laptop, size: size)
        XCTAssertTrue(second.contains(frame))
        XCTAssertEqual(frame.midX, -370)
        XCTAssertEqual(frame.maxY, second.maxY - 32)
    }

    /// The Kvotar window closes as Plan Check opens: top edges level, centred on it.
    func testFromTheKvotarWindowLevelAndCentredOnIt() {
        let kvotar = CGRect(x: 200, y: 300, width: 360, height: 520)
        let anchor = PlanCheckPlacement.Anchor(source: .kvotarWindow, frame: kvotar, screen: laptop)
        let frame = PlanCheckPlacement.frame(anchor: anchor, mainScreen: laptop, size: size)
        XCTAssertEqual(frame.maxY, kvotar.maxY)
        XCTAssertEqual(frame.midX, kvotar.midX)
        XCTAssertEqual(frame.size, size)

        let nearTheTop = CGRect(x: 1300, y: 600, width: 360, height: 345)
        let kept = PlanCheckPlacement.frame(
            anchor: .init(source: .kvotarWindow, frame: nearTheTop, screen: laptop), mainScreen: laptop, size: size)
        XCTAssertEqual(kept.maxY, nearTheTop.maxY, "level where it fits")
        XCTAssertEqual(kept.maxX, laptop.maxX, "and inside the usable screen")

        let low = CGRect(x: 600, y: 0, width: 360, height: 300)
        let raised = PlanCheckPlacement.frame(
            anchor: .init(source: .kvotarWindow, frame: low, screen: laptop), mainScreen: laptop, size: size)
        XCTAssertEqual(raised.minY, laptop.minY, "moved up only as far as it must")
    }

    func testNoAnchorCentresOnTheMainScreen() {
        let main = CGRect(x: 0, y: 80, width: 1512, height: 865)
        let frame = PlanCheckPlacement.frame(anchor: nil, mainScreen: main, size: size)
        XCTAssertEqual(frame.midX, main.midX)
        XCTAssertEqual(frame.midY, main.midY)
        XCTAssertEqual(frame.size, size)
    }

    func testAFrameOffEveryScreenIsNotReachable() {
        let second = CGRect(x: 1512, y: 0, width: 1920, height: 1055)
        let onSecond = CGRect(x: 2000, y: 200, width: 640, height: 688)
        XCTAssertTrue(PlanCheckPlacement.isReachable(onSecond, screens: [laptop, second]))
        XCTAssertFalse(PlanCheckPlacement.isReachable(onSecond, screens: [laptop]), "its display was unplugged")
        let titleBarOff = CGRect(x: 300, y: 940, width: 640, height: 688)
        XCTAssertFalse(PlanCheckPlacement.isReachable(titleBarOff, screens: [laptop]),
                       "the title bar must be on a screen to drag it")
        let sliver = CGRect(x: laptop.maxX - 10, y: 200, width: 640, height: 688)
        XCTAssertFalse(PlanCheckPlacement.isReachable(sliver, screens: [laptop]))
    }

    /// A display below the laptop is unplugged, leaving the window's top edge on the laptop: a
    /// strip too low to drag is not reachable; one 12 pt high is; on the lower display it stays.
    func testOnlyADraggableStripOfTheTitleBarIsReachable() {
        let lower = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        let strip = CGRect(x: 400, y: -687, width: 640, height: 688)
        XCTAssertFalse(PlanCheckPlacement.isReachable(strip, screens: [laptop]), "one point showing")
        XCTAssertFalse(PlanCheckPlacement.isReachable(strip.offsetBy(dx: 0, dy: -1), screens: [laptop]),
                       "nothing showing")
        XCTAssertFalse(PlanCheckPlacement.isReachable(strip.offsetBy(dx: 0, dy: 10), screens: [laptop]),
                       "11 pt showing")
        XCTAssertTrue(PlanCheckPlacement.isReachable(strip.offsetBy(dx: 0, dy: 11), screens: [laptop]),
                      "12 pt showing")
        XCTAssertTrue(PlanCheckPlacement.isReachable(strip, screens: [laptop, lower]),
                      "its title bar is on the lower display")
    }
}
