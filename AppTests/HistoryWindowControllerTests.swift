import XCTest
import AppKit
import SwiftUI
import KvotarCore
import KvotarUI

/// The History window (docs/spec/history.md, "Opening and living", "The period"): one window, kept when
/// closed, dark, opened on `30 days` from closed by every way in, against where the click was, and
/// loaded once per open or focus; a return to an open window keeps its period, pages and place. The
/// window is never put on screen: `present` records. Displays are synthetic, and the saved frame
/// has a name of the test's own, so the app's saved size is never read or written.
@MainActor
final class HistoryWindowControllerTests: XCTestCase {

    private var loads: [HistoryPeriod] = []
    private var presented = 0
    private var waiting: [CheckedContinuation<HistoryPage?, Never>] = []

    private static var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func page(_ period: HistoryPeriod) -> HistoryPage {
        HistoryDisplay.page(limits: [:], work: [:], period: period, now: Date(timeIntervalSince1970: 1_800_000_000),
                            calendar: Self.utc, pricesCheckedOn: nil)
    }

    private var day = Date(timeIntervalSince1970: 1_800_000_000)

    /// A 1512 × 945 laptop display, the main one, and a taller one to its right.
    private let laptop = CGRect(x: 0, y: 0, width: 1512, height: 945)
    private let second = CGRect(x: 1512, y: 0, width: 1920, height: 1055)
    private var displays: [CGRect] = []
    private var mainDisplay = CGRect.zero
    private var frameName = ""

    override func setUp() {
        super.setUp()
        displays = [laptop, second]
        mainDisplay = laptop
        frameName = "Kvotar.HistoryPage.test-\(UUID().uuidString)"
    }

    private func make() -> HistoryWindowController {
        HistoryWindowController(load: { [unowned self] pick in
            guard let period = pick() else { return nil }
            self.loads.append(period)
            return await withCheckedContinuation { self.waiting.append($0) }
        }, today: { [unowned self] in self.day }, coalesce: .milliseconds(20),
           present: { [unowned self] _ in self.presented += 1 },
           screens: { [unowned self] in WindowPlacement.Screens(main: self.mainDisplay, all: self.displays) },
           autosaveName: frameName)
    }

    private static let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]

    /// The frame of a History window with `content`.
    private func frameSize(content: CGSize) -> CGSize {
        NSWindow.frameRect(forContentRect: CGRect(origin: .zero, size: content), styleMask: Self.style).size
    }

    /// Closes the window as the user does. AppKit tells the delegate of a close only once for a
    /// window that never reached the screen, while the app's window is always on screen when it is
    /// closed: here the close is passed on when AppKit stays silent.
    private func shut(_ controller: HistoryWindowController) {
        guard let window = controller.windowForTesting else { return }
        window.close()
        if controller.viewModel.isOpen {
            controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window))
        }
        XCTAssertFalse(controller.viewModel.isOpen, "closed")
    }

    private func contentSize(_ window: NSWindow) -> CGSize {
        window.contentRect(forFrameRect: window.frame).size
    }

    /// The status item at `x` on `screen`, above its usable frame.
    private func item(atX x: CGFloat, on screen: CGRect) -> WindowPlacement.Anchor {
        .init(source: .menuBarItem, frame: CGRect(x: x, y: screen.maxY + 4, width: 60, height: 24), screen: screen)
    }

    /// The standalone Kvotar window at `frame` on `screen`.
    private func kvotarWindow(_ frame: CGRect, on screen: CGRect) -> WindowPlacement.Anchor {
        .init(source: .window, frame: frame, screen: screen)
    }

    /// Writes a saved frame of `content` under the test's name, as AppKit saves it.
    private func remember(content: CGSize) {
        let frame = NSWindow.frameRect(forContentRect: CGRect(origin: CGPoint(x: 100, y: 100), size: content),
                                       styleMask: Self.style)
        UserDefaults.standard.set("\(Int(frame.minX)) \(Int(frame.minY)) \(Int(frame.width)) \(Int(frame.height)) 0 0 1512 945 ",
                                  forKey: "NSWindow Frame \(frameName)")
    }

    private func settle() async { for _ in 0..<30 { await Task.yield() } }

    /// Lands the oldest load with a page of the period it asked for.
    private func land(file: StaticString = #filePath, line: UInt = #line) async {
        await settle()
        guard !waiting.isEmpty else { return XCTFail("no load is waiting", file: file, line: line) }
        let next = waiting.removeFirst()
        next.resume(returning: page(loads[loads.count - waiting.count - 1]))
        await settle()
    }

    /// Lands every load until none is left.
    private func landAll() async {
        await settle()
        while !waiting.isEmpty { await land() }
    }

    override func tearDown() {
        for continuation in waiting { continuation.resume(returning: nil) }
        waiting = []
        UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(frameName)")
        super.tearDown()
    }

    func testOneDarkWindowKeptWhenClosed() throws {
        let controller = make()
        controller.show()
        let window = try XCTUnwrap(controller.windowForTesting)
        XCTAssertEqual(window.title, "History")
        XCTAssertEqual(window.appearance?.name, .darkAqua, "dark on every Mac")
        XCTAssertEqual(window.contentMinSize, NSSize(width: 560, height: 420), "of content, title bar not counted")
        XCTAssertEqual(HistoryWindowController.frameName, "Kvotar.HistoryPage", "a new name: the old saved frame is ignored")
        XCTAssertEqual(window.frameAutosaveName, frameName, "the name it is given")
        XCTAssertFalse(window.isReleasedWhenClosed)
        window.close()
        controller.show()
        XCTAssertTrue(controller.windowForTesting === window, "the same window comes back")
        XCTAssertEqual(presented, 2)
    }

    /// An open reads 30 days, then 7 days and 12 months; a focus while fresh reads nothing.
    func testAnOpenReadsThreePagesAndAFocusNothingMore() async throws {
        let controller = make()
        controller.show()
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        await settle()
        XCTAssertEqual(loads, [.thirtyDays], "one read at a time")
        await landAll()
        XCTAssertEqual(loads, [.thirtyDays, .sevenDays, .twelveMonths])
        XCTAssertEqual(controller.viewModel.page?.period, .thirtyDays)
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        await settle()
        XCTAssertEqual(loads.count, 3, "a focus while the pages are fresh reads nothing")
        controller.windowForTesting?.close()
    }

    // MARK: Where it opens, and a return

    /// The ways in as the app wires them, each with its own anchor, which records when it is read.
    private struct Doors {
        var menuItem: (MenuDoor) -> Void
        var popover: AppViewModel
    }

    private var surface: WindowPlacement.Anchor?
    private var statusItem: WindowPlacement.Anchor?
    private var quotaWindow: WindowPlacement.Anchor?
    private var events: [String] = []

    private func connect(_ controller: HistoryWindowController) throws -> Doors {
        var menuItem: ((MenuDoor) -> Void)?
        let popover = AppViewModel()
        controller.connect(
            menuItem: &menuItem, popover: popover,
            anchors: .init(surface: { [unowned self] in self.events.append("surface read"); return self.surface },
                           statusItem: { [unowned self] in self.statusItem },
                           kvotarWindow: { [unowned self] in self.quotaWindow }),
            closeActiveSurface: { [unowned self] in
                // A closed surface has no frame left to read.
                self.events.append("surface closed")
                self.surface = nil
            })
        return Doors(menuItem: try XCTUnwrap(menuItem), popover: popover)
    }

    /// H1: from closed, each door opens History on `30 days` at its size, against the surface the
    /// click came from: the popover's footer under the status item, the Kvotar window's footer
    /// level with that window (which closes), the right-click menu under the status item, the
    /// Kvotar window's `⋯` level with that window (which stays), and with nothing to open against,
    /// centred on the main display.
    func testFromClosedEachDoorOpensAgainstItsSurface() async throws {
        let controller = make()
        let doors = try connect(controller)
        let size = frameSize(content: CGSize(width: 860, height: 640))
        let kvotar = CGRect(x: 2000, y: 300, width: 360, height: 520)

        // a. The popover's footer, the item on the second display.
        surface = item(atX: 2400, on: second)
        doors.popover.openHistory()
        let window = try XCTUnwrap(controller.windowForTesting)
        XCTAssertEqual(events, ["surface read", "surface closed"], "the anchor is read before the surface closes")
        XCTAssertEqual(window.frame, WindowPlacement.frame(anchor: item(atX: 2400, on: second), mainScreen: laptop, size: size))
        XCTAssertEqual(window.frame.midX, 2430, "centred under the item")
        XCTAssertEqual(window.frame.maxY, second.maxY - WindowPlacement.gapBelowMenuBar)
        XCTAssertEqual(controller.viewModel.target, .thirtyDays)
        shut(controller)

        // b. The footer in the Kvotar window, on the second display.
        events = []
        surface = kvotarWindow(kvotar, on: second)
        doors.popover.openHistory()
        XCTAssertEqual(events, ["surface read", "surface closed"])
        XCTAssertEqual(window.frame.maxY, kvotar.maxY, "level with the Kvotar window")
        XCTAssertEqual(window.frame.midX, kvotar.midX, "centred on it")
        shut(controller)

        // c. The right-click menu: under the status item, on the laptop; no surface is closed.
        events = []
        surface = kvotarWindow(kvotar, on: second)
        statusItem = item(atX: 700, on: laptop)
        quotaWindow = kvotarWindow(kvotar, on: second)
        doors.menuItem(.statusItem)
        XCTAssertEqual(window.frame.midX, 730, "under the icon, not the Kvotar window")
        XCTAssertEqual(window.frame.maxY, laptop.maxY - WindowPlacement.gapBelowMenuBar)
        XCTAssertEqual(window.frame.size, size)
        shut(controller)

        // d. The Kvotar window's `⋯`: level with that window, which stays open.
        doors.menuItem(.kvotarWindow)
        XCTAssertEqual(window.frame.maxY, kvotar.maxY)
        XCTAssertEqual(window.frame.midX, kvotar.midX)
        XCTAssertEqual(events, [], "the menu closes no surface")
        shut(controller)

        // e. Nothing to open against: centred on the main display.
        statusItem = nil
        doors.menuItem(.statusItem)
        XCTAssertEqual(window.frame.midX, laptop.midX)
        XCTAssertEqual(window.frame.midY, laptop.midY, accuracy: 0.5, "AppKit keeps whole points")
        XCTAssertEqual(window.frame.size, size)
        XCTAssertEqual(presented, 5)
        await landAll()
        shut(controller)
    }

    /// H2: with History open, every door raises it where it is, on the other display too: the
    /// period, the held pages and the place stay, and nothing is read. Closed and opened again,
    /// it is `30 days` against the new anchor.
    func testAReturnKeepsThePeriodThePagesAndThePlace() async throws {
        let controller = make()
        let doors = try connect(controller)
        statusItem = item(atX: 700, on: laptop)
        quotaWindow = kvotarWindow(CGRect(x: 200, y: 300, width: 360, height: 520), on: laptop)
        doors.menuItem(.statusItem)
        await landAll()
        XCTAssertEqual(loads.count, 3)
        controller.viewModel.select(.twelveMonths)
        XCTAssertEqual(controller.viewModel.page?.period, .twelveMonths, "at once")
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        XCTAssertEqual(controller.viewModel.target, .twelveMonths, "a focus keeps the period")
        let window = try XCTUnwrap(controller.windowForTesting)
        let moved = CGRect(x: 2100, y: 200, width: 900, height: 700)
        window.setFrame(moved, display: false)

        doors.menuItem(.statusItem)
        doors.menuItem(.kvotarWindow)
        surface = item(atX: 300, on: laptop)
        doors.popover.openHistory()
        XCTAssertEqual(events, ["surface read", "surface closed"], "the footer still closes its surface")
        XCTAssertEqual(controller.viewModel.target, .twelveMonths, "the period stays")
        XCTAssertEqual(controller.viewModel.page?.period, .twelveMonths)
        XCTAssertEqual(controller.viewModel.held.count, 3, "the pages stay")
        XCTAssertEqual(window.frame, moved, "raised where it is, on the other display")
        await settle()
        XCTAssertEqual(loads.count, 3, "nothing read again")
        XCTAssertEqual(presented, 4)

        shut(controller)
        doors.menuItem(.statusItem)
        XCTAssertEqual(controller.viewModel.target, .thirtyDays, "from closed: 30 days")
        XCTAssertEqual(window.frame.midX, 730, "against the item again")
        XCTAssertEqual(window.frame.size, moved.size, "at the size it was left")
        await landAll()
        shut(controller)
    }

    /// H3: open, with no draggable piece of its title bar left on a display (its display is gone):
    /// placed again against the new anchor, at its size, the period and pages kept.
    func testAnUnreachableOpenWindowIsPlacedAgainAndKeepsItsPage() async throws {
        let controller = make()
        controller.show(from: item(atX: 700, on: laptop))
        await landAll()
        controller.viewModel.select(.sevenDays)
        let window = try XCTUnwrap(controller.windowForTesting)
        let moved = CGRect(x: 2100, y: 200, width: 900, height: 700)
        window.setFrame(moved, display: false)

        displays = [laptop]
        controller.show(from: item(atX: 700, on: laptop))
        XCTAssertEqual(window.frame.midX, 730, "recovered under the item")
        XCTAssertEqual(window.frame.maxY, laptop.maxY - WindowPlacement.gapBelowMenuBar)
        XCTAssertEqual(window.frame.size, moved.size)
        XCTAssertEqual(controller.viewModel.target, .sevenDays, "the period stays")
        XCTAssertEqual(controller.viewModel.held.count, 3)
        await settle()
        XCTAssertEqual(loads.count, 3, "nothing read again")
        window.close()
    }

    /// H2 and H3, minimised: restored, raised where it is while reachable, placed again once its
    /// display is gone, and never reset. AppKit minimises only a window on screen, so this one is,
    /// fully transparent.
    func testAMinimisedWindowIsRestoredNotReset() async throws {
        let controller = make()
        controller.show(from: item(atX: 700, on: laptop))
        await landAll()
        controller.viewModel.select(.twelveMonths)
        let window = try XCTUnwrap(controller.windowForTesting)
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.close() }
        let placed = window.frame
        func minimise() throws {
            window.miniaturize(nil)
            let deadline = Date().addingTimeInterval(10)
            while !window.isMiniaturized, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            guard window.isMiniaturized else { throw XCTestError(.failureWhileWaiting, userInfo: [NSLocalizedDescriptionKey: "not minimised"]) }
        }
        func restored() {
            let deadline = Date().addingTimeInterval(10)
            while window.isMiniaturized, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        try minimise()
        XCTAssertTrue(controller.viewModel.isOpen, "minimised is open")
        controller.show(from: item(atX: 300, on: laptop))
        restored()
        XCTAssertFalse(window.isMiniaturized, "restored")
        XCTAssertEqual(window.frame, placed, "where it was")
        XCTAssertEqual(controller.viewModel.target, .twelveMonths)

        try minimise()
        let away = CGRect(x: 5000, y: 5000, width: placed.width, height: placed.height)
        window.setFrame(away, display: false)
        XCTAssertEqual(window.frame, away, "moved off every display while minimised")
        XCTAssertFalse(WindowPlacement.isReachable(window.frame, screens: displays))
        // An anchor away from the first placement: neither an ignored move nor a restore to where
        // it was can pass.
        controller.show(from: item(atX: 1000, on: laptop))
        restored()
        XCTAssertFalse(window.isMiniaturized)
        XCTAssertNotEqual(window.frame, placed, "not back where it was first placed")
        XCTAssertEqual(window.frame.midX, 1030, "placed again under the new item")
        XCTAssertEqual(window.frame.maxY, laptop.maxY - WindowPlacement.gapBelowMenuBar)
        XCTAssertEqual(controller.viewModel.target, .twelveMonths, "not reset")
        await settle()
        XCTAssertEqual(loads.count, 3, "nothing read again")
    }

    // MARK: Its size

    /// H4: the size is remembered across launches under the saved-frame name; the place is not.
    /// A fresh controller (a new launch) reads the saved size and opens it against the anchor.
    func testTheSizeIsRememberedAcrossLaunchesButNotThePlace() async throws {
        remember(content: CGSize(width: 700, height: 500))
        let controller = make()
        controller.show(from: item(atX: 2400, on: second))
        let window = try XCTUnwrap(controller.windowForTesting)
        XCTAssertEqual(contentSize(window), CGSize(width: 700, height: 500), "the size survives")
        XCTAssertEqual(window.frame.midX, 2430, "the old place loses to the anchor")
        XCTAssertEqual(window.frame.maxY, second.maxY - WindowPlacement.gapBelowMenuBar)
        await landAll()
        window.close()
    }

    /// H4: with nothing saved, 860 × 640 of content; a saved size below the minimum grows to it.
    func testAnEmptyOrUndersizedSave() async throws {
        let first = make()
        first.show(from: item(atX: 700, on: laptop))
        XCTAssertEqual(contentSize(try XCTUnwrap(first.windowForTesting)), CGSize(width: 860, height: 640))
        await landAll()
        first.windowForTesting?.close()

        UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(frameName)")
        frameName = "Kvotar.HistoryPage.test-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(frameName)") }
        remember(content: CGSize(width: 300, height: 200))
        let small = make()
        small.show(from: item(atX: 700, on: laptop))
        XCTAssertEqual(contentSize(try XCTUnwrap(small.windowForTesting)), CGSize(width: 560, height: 420))
        await landAll()
        small.windowForTesting?.close()
    }

    /// H1, the fit: on a display whose usable frame cannot hold the minimum, the window takes the
    /// display's size; the next open from closed on a display that holds it grows back to at least
    /// the minimum. A resize there still stops at the minimum.
    func testATinyDisplayFitsTheWindowAndALargerOneGrowsItBack() async throws {
        let tiny = CGRect(x: 0, y: 0, width: 500, height: 380)
        displays = [tiny]
        mainDisplay = tiny
        let controller = make()
        controller.show(from: item(atX: 200, on: tiny))
        let window = try XCTUnwrap(controller.windowForTesting)
        XCTAssertEqual(window.frame, tiny, "the display's size, inside it")
        window.layoutIfNeeded()
        let laidOut = window.contentLayoutRect
        XCTAssertLessThanOrEqual(laidOut.width, tiny.width)
        XCTAssertLessThanOrEqual(laidOut.height, tiny.height)
        XCTAssertEqual(try XCTUnwrap(window.delegate?.windowWillResize?(window, to: NSSize(width: 300, height: 200))),
                       tiny.size, "a drag below the minimum stops at the display, not past it")
        await landAll()
        shut(controller)

        // A short display: the height is cut to it; a drag of a side edge changes the width alone.
        let short = CGRect(x: 0, y: 0, width: 1024, height: 380)
        displays = [short]
        mainDisplay = short
        controller.show(from: item(atX: 400, on: short))
        XCTAssertEqual(window.frame.height, short.height)
        let sideways = try XCTUnwrap(window.delegate?.windowWillResize?(window, to: NSSize(width: 800, height: 380)))
        XCTAssertEqual(sideways, NSSize(width: 800, height: 380), "the height stays inside the display")
        XCTAssertLessThanOrEqual(window.frameRect(forContentRect: NSRect(origin: .zero, size: window.contentMinSize)).height,
                                 short.height, "the window's own minimum agrees")
        XCTAssertEqual(try XCTUnwrap(window.delegate?.windowWillResize?(window, to: NSSize(width: 300, height: 380))).width,
                       frameSize(content: CGSize(width: 560, height: 420)).width, "the width still stops at the minimum")
        shut(controller)

        // A narrow display: the width is cut to it; a drag of the bottom edge changes the height alone.
        let narrow = CGRect(x: 0, y: 0, width: 500, height: 900)
        displays = [narrow]
        mainDisplay = narrow
        controller.show(from: item(atX: 200, on: narrow))
        XCTAssertEqual(window.frame.width, narrow.width)
        let downwards = try XCTUnwrap(window.delegate?.windowWillResize?(window, to: NSSize(width: 500, height: 700)))
        XCTAssertEqual(downwards, NSSize(width: 500, height: 700), "the width stays inside the display")
        XCTAssertLessThanOrEqual(window.frameRect(forContentRect: NSRect(origin: .zero, size: window.contentMinSize)).width,
                                 narrow.width, "the window's own minimum agrees")
        shut(controller)

        displays = [laptop]
        mainDisplay = laptop
        controller.show(from: item(atX: 700, on: laptop))
        window.layoutIfNeeded()
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.width, 560)
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.height, 420)
        XCTAssertTrue(laptop.contains(window.frame))
        let dragged = try XCTUnwrap(window.delegate?.windowWillResize?(window, to: NSSize(width: 300, height: 200)))
        XCTAssertEqual(dragged, frameSize(content: CGSize(width: 560, height: 420)), "a resize stops at the minimum")
        XCTAssertEqual(window.contentMinSize, NSSize(width: 560, height: 420), "the ordinary minimum is back")
        await landAll()
        shut(controller)
    }

    // MARK: Keys

    /// H5: in History, ⌘W closes and ⌘Q quits; every other key, W or Q with another modifier, and
    /// any key in another window or a Plan Check sheet pass.
    func testKeysActOnlyInHistory() {
        typealias Rule = HistoryWindowController
        XCTAssertEqual(Rule.keyAction(key: "w", commandOnly: true, inThisWindow: true), .close)
        XCTAssertEqual(Rule.keyAction(key: "W", commandOnly: true, inThisWindow: true), .close)
        XCTAssertEqual(Rule.keyAction(key: "q", commandOnly: true, inThisWindow: true), .quit)
        for key in ["c", "v", "x", "a", "k"] {
            XCTAssertEqual(Rule.keyAction(key: key, commandOnly: true, inThisWindow: true), .pass, "⌘\(key) passes")
        }
        for key in ["w", "q"] {
            XCTAssertEqual(Rule.keyAction(key: key, commandOnly: false, inThisWindow: true), .pass,
                           "⇧⌘\(key), ⌥⌘\(key) or plain \(key) passes")
            XCTAssertEqual(Rule.keyAction(key: key, commandOnly: true, inThisWindow: false), .pass,
                           "another window or a Plan Check sheet keeps ⌘\(key)")
        }
        XCTAssertEqual(Rule.keyAction(key: nil, commandOnly: true, inThisWindow: true), .pass)
    }

    /// Closed during a read and opened again before it returns: the new `30 days` read waits for
    /// that one to end, so two never run at once, and its result never shows.
    func testAQuickReopenNeverRunsTwoLoads() async throws {
        let controller = make()
        controller.show()
        await land()
        await settle()
        controller.windowForTesting?.close()
        controller.show()
        await settle()
        XCTAssertEqual(loads, [.thirtyDays, .sevenDays], "nothing new while 7 days still reads")
        XCTAssertEqual(waiting.count, 1)
        waiting.removeFirst().resume(returning: page(.sevenDays))
        await settle()
        XCTAssertNil(controller.viewModel.page, "closing dropped the pages; the late one never shows")
        XCTAssertEqual(loads, [.thirtyDays, .sevenDays, .thirtyDays], "then one 30-day read")
        await landAll()
        XCTAssertEqual(controller.viewModel.page?.period, .thirtyDays)
        controller.windowForTesting?.close()
    }

    /// The page keeps at least 560 × 420 of content (docs/spec/history.md, "The look"): after
    /// layout, after a resize below it, and after a saved frame that was smaller. SwiftUI never
    /// sizes the window.
    func testTheContentNeverGoesBelowItsMinimum() async throws {
        let controller = make()
        controller.show()
        let window = try XCTUnwrap(controller.windowForTesting)
        let hosting = try XCTUnwrap(window.contentViewController as? NSHostingController<HistoryPageView>)
        XCTAssertEqual(hosting.sizingOptions, [])
        let minimum = NSSize(width: 560, height: 420)
        func content(_ note: String) {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let size = window.contentLayoutRect.size
            XCTAssertGreaterThanOrEqual(size.width, minimum.width, note)
            XCTAssertGreaterThanOrEqual(size.height, minimum.height, note)
            XCTAssertEqual(hosting.preferredContentSize, .zero, "\(note): no size asked for")
        }
        content("after layout")
        XCTAssertEqual(window.contentLayoutRect.size, NSSize(width: 860, height: 640), "the first open")
        // A drag to a smaller frame is held at the minimum.
        let small = NSRect(x: 40, y: 40, width: 300, height: 200)
        window.setFrame(window.constrainFrameRect(small, to: nil), display: false)
        let dragged = window.delegate?.windowWillResize?(window, to: NSSize(width: 300, height: 200))
            ?? NSSize(width: 300, height: 200)
        window.setFrame(NSRect(origin: window.frame.origin, size: dragged), display: false)
        content("after a resize below it")
        // A frame smaller than the minimum, as an older build may have left: the next open from
        // closed grows it back.
        shut(controller)
        window.setFrame(from: "40 40 300 200 0 0 1440 900 ")
        controller.show()
        content("after a small saved frame")
        await landAll()
        window.close()
    }

    /// Closed mid-read: nothing more is read while closed, the held pages are gone, and the next
    /// open reads `30 days` first.
    func testClosingStopsItsWork() async throws {
        let controller = make()
        controller.show()
        await land()
        await settle()
        controller.windowForTesting?.close()
        await settle()
        waiting.removeFirst().resume(returning: page(.sevenDays))   // the 7-day read returns late
        await settle()
        XCTAssertEqual(loads, [.thirtyDays, .sevenDays], "nothing starts after close")
        XCTAssertTrue(controller.viewModel.held.isEmpty)
        controller.show()
        await settle()
        XCTAssertEqual(loads, [.thirtyDays, .sevenDays, .thirtyDays], "the next open: 30 days first")
        await landAll()
        controller.windowForTesting?.close()
    }

    /// A closed window reads nothing for new rows, a new day or an account change; the next open
    /// reads.
    func testAClosedWindowReadsAtTheNextOpen() async throws {
        let controller = make()
        controller.show()
        await landAll()
        controller.windowForTesting?.close()
        controller.recordsChanged()
        controller.dayMayHaveChanged()
        controller.accountChanged()
        try await Task.sleep(for: .milliseconds(60))
        await settle()
        XCTAssertNil(controller.viewModel.page)
        XCTAssertEqual(loads.count, 3, "nothing reads while closed")
        controller.show()
        await settle()
        XCTAssertEqual(loads.count, 4)
        await landAll()
        controller.windowForTesting?.close()
    }

    /// A burst of writes is one "records changed": each page is read again once, the one shown
    /// first, and the page stays on screen meanwhile.
    func testABurstOfWritesIsOneRefresh() async throws {
        let controller = make()
        controller.show()
        await landAll()
        controller.viewModel.select(.sevenDays)
        for _ in 0..<5 { controller.recordsChanged() }
        try await Task.sleep(for: .milliseconds(60))
        await settle()
        XCTAssertEqual(controller.viewModel.page?.period, .sevenDays, "the page stays")
        await landAll()
        XCTAssertEqual(Array(loads.dropFirst(3)), [.sevenDays, .thirtyDays, .twelveMonths])
        controller.windowForTesting?.close()
    }

    /// An account change empties the window and all three pages at once and reads again on the
    /// same period; a pending refresh is dropped with them.
    func testAnAccountChangeEmptiesAllThree() async throws {
        let controller = make()
        controller.show()
        await landAll()
        controller.viewModel.select(.twelveMonths)
        controller.recordsChanged()
        controller.accountChanged()
        XCTAssertNil(controller.viewModel.page)
        XCTAssertTrue(controller.viewModel.held.isEmpty)
        try await Task.sleep(for: .milliseconds(60))
        await landAll()
        XCTAssertEqual(Array(loads.dropFirst(3)), [.twelveMonths, .thirtyDays, .sevenDays], "read once each")
        XCTAssertEqual(controller.viewModel.page?.period, .twelveMonths)
        controller.windowForTesting?.close()
    }

    /// A new local day, on a wake or at midnight, makes the pages stale; the same day does not.
    func testANewDayReadsThePagesAgain() async throws {
        let controller = make()
        controller.show()
        await landAll()
        controller.dayMayHaveChanged()
        await settle()
        XCTAssertEqual(loads.count, 3)
        day = day.addingTimeInterval(86_400)
        controller.dayMayHaveChanged()
        await landAll()
        XCTAssertEqual(loads.count, 6)
        controller.windowForTesting?.close()
    }

    /// The page's Plan Check link reaches the controller's callback with History as its anchor.
    func testThePlanCheckLinkIsWired() throws {
        let controller = make()
        var anchors: [WindowPlacement.Anchor?] = []
        controller.onOpenPlanCheck = { anchors.append($0) }
        controller.show(from: item(atX: 2400, on: second))
        let window = try XCTUnwrap(controller.windowForTesting)
        let hosting = try XCTUnwrap(window.contentViewController as? NSHostingController<HistoryPageView>)
        XCTAssertEqual(hosting.sizingOptions, [], "SwiftUI never sizes the window")
        hosting.rootView.onOpenPlanCheck()
        XCTAssertEqual(anchors, [WindowPlacement.Anchor(source: .window, frame: window.frame, screen: second)])
        window.close()
    }

    /// H6: from History's link, a closed Plan Check opens level with History and centred on it;
    /// an open one, edited and moved to the other display, is raised where it is with its sheet
    /// and draft. History stays open throughout.
    func testThePlanCheckLinkOpensPlanCheckOverHistory() throws {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent()
        url.deleteLastPathComponent()
        let table = try JSONDecoder().decode(PlanTable.self,
                                             from: Data(contentsOf: url.appendingPathComponent("Resources/plans.json")))
        let state = try XCTUnwrap(PlanCheckPreviews.state("request-replace", table: table))
        let vm = state.viewModel
        let refresher = PlanCheckRefresher()
        refresher.attach(vm)
        var planCheckOpen = false
        let planCheckName = "Kvotar.PlanCheck.test-\(UUID().uuidString)"
        let suite = "kvotar-history-link-test-\(UUID().uuidString)"
        defer {
            UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(planCheckName)")
            UserDefaults().removePersistentDomain(forName: suite)
        }
        let planCheck = PlanCheckWindowController(
            viewModel: vm, refresher: refresher, present: { _ in planCheckOpen = true },
            isOpen: { _ in planCheckOpen },
            screens: { [unowned self] in WindowPlacement.Screens(main: self.laptop, all: self.displays) },
            autosaveName: planCheckName, defaults: UserDefaults(suiteName: suite)!)
        let history = make()
        history.onOpenPlanCheck = { planCheck.show(from: $0) }
        history.show(from: item(atX: 2400, on: second))
        let historyWindow = try XCTUnwrap(history.windowForTesting)
        let hosting = try XCTUnwrap(historyWindow.contentViewController as? NSHostingController<HistoryPageView>)

        hosting.rootView.onOpenPlanCheck()
        let planCheckWindow = try XCTUnwrap(planCheck.windowForTesting)
        XCTAssertEqual(planCheckWindow.frame.maxY, historyWindow.frame.maxY, "level with History")
        XCTAssertEqual(planCheckWindow.frame.midX, historyWindow.frame.midX, "centred on it")
        XCTAssertTrue(history.viewModel.isOpen, "History stays open")

        let page = vm.page
        let draft = try XCTUnwrap(vm.draft)
        let elsewhere = CGRect(x: 100, y: 100, width: 640, height: 700)
        planCheckWindow.setFrame(elsewhere, display: false)
        hosting.rootView.onOpenPlanCheck()
        XCTAssertEqual(planCheckWindow.frame, elsewhere, "an open Plan Check is raised where it is")
        XCTAssertEqual(vm.page, page)
        XCTAssertEqual(vm.sheet, .request, "the sheet stays open")
        XCTAssertEqual(vm.draft, draft, "the draft stays")
        XCTAssertTrue(history.viewModel.isOpen, "History stays open")
        planCheckWindow.close()
        historyWindow.close()
    }
}
