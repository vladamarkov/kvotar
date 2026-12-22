import XCTest
import AppKit
import SwiftUI
import KvotarCore
import KvotarUI

/// The History window (docs/spec/history-v2.md, "The page", "The period"): one window, kept when
/// closed, dark, opened on `30 days` by every way in, and loaded once per open or focus. The
/// window is never put on screen: `present` records.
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

    private func make() -> HistoryWindowController {
        HistoryWindowController(load: { [unowned self] period in
            self.loads.append(period)
            return await withCheckedContinuation { self.waiting.append($0) }
        }, present: { [unowned self] _ in self.presented += 1 })
    }

    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    /// Lands the oldest load with a page of the period it asked for.
    private func land(file: StaticString = #filePath, line: UInt = #line) async {
        await settle()
        guard !waiting.isEmpty else { return XCTFail("no load is waiting", file: file, line: line) }
        let next = waiting.removeFirst()
        next.resume(returning: page(loads[loads.count - waiting.count - 1]))
        await settle()
    }

    override func tearDown() {
        for continuation in waiting { continuation.resume(returning: nil) }
        waiting = []
        super.tearDown()
    }

    func testOneDarkWindowKeptWhenClosed() throws {
        let controller = make()
        controller.show()
        let window = try XCTUnwrap(controller.windowForTesting)
        XCTAssertEqual(window.title, "History")
        XCTAssertEqual(window.appearance?.name, .darkAqua, "dark on every Mac")
        XCTAssertEqual(window.contentMinSize, NSSize(width: 560, height: 420), "of content, title bar not counted")
        XCTAssertEqual(window.frameAutosaveName, "Kvotar.History")
        XCTAssertFalse(window.isReleasedWhenClosed)
        window.close()
        controller.show()
        XCTAssertTrue(controller.windowForTesting === window, "the same window comes back")
        XCTAssertEqual(presented, 2)
    }

    /// Open: one load. Focused while that load runs: still one. A focus later: one more.
    func testOpenAndFocusLoadExactlyAsOften() async throws {
        let controller = make()
        controller.show()
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        await settle()
        XCTAssertEqual(loads, [.thirtyDays], "open + becoming key = one load")
        await land()
        XCTAssertEqual(controller.viewModel.page?.period, .thirtyDays)
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        await settle()
        XCTAssertEqual(loads.count, 2, "a later focus is one more")
        await land()
    }

    /// Both ways in, wired as the app wires them: after another period was chosen, the menu item
    /// and the popover's footer each give exactly one `30 days` load; the footer first closes the
    /// active surface. A focus keeps the period.
    func testBothWaysInOpenOnThirtyDaysWithOneLoadEach() async throws {
        let controller = make()
        var menuItem: (() -> Void)?
        let popover = AppViewModel()
        var surfacesClosed = 0
        controller.connect(menuItem: &menuItem, popover: popover, closeActiveSurface: { surfacesClosed += 1 })

        let openFromMenu = try XCTUnwrap(menuItem)
        openFromMenu()
        await land()
        controller.viewModel.select(.twelveMonths)
        await land()
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        XCTAssertEqual(controller.viewModel.target, .twelveMonths, "a focus keeps the period")
        await land()

        var before = loads.count
        openFromMenu()
        await settle()
        XCTAssertEqual(Array(loads.dropFirst(before)), [.thirtyDays], "the menu item: one 30-day load")
        await land()

        controller.viewModel.select(.sevenDays)
        await land()
        before = loads.count
        popover.openHistory()
        await settle()
        XCTAssertEqual(surfacesClosed, 1, "the footer closes the active surface first")
        XCTAssertEqual(Array(loads.dropFirst(before)), [.thirtyDays], "the footer: one 30-day load")
        await land()
        XCTAssertEqual(controller.viewModel.page?.period, .thirtyDays)
        XCTAssertEqual(presented, 3)
    }

    /// Closed during a year's read and opened again before it returns: the new `30 days` load
    /// waits for that read to end, so two never run at once, and the year never shows.
    func testAQuickReopenNeverRunsTwoLoads() async throws {
        let controller = make()
        controller.show()
        await land()
        controller.viewModel.select(.twelveMonths)
        await settle()
        controller.windowForTesting?.close()
        controller.show()
        await settle()
        XCTAssertEqual(loads, [.thirtyDays, .twelveMonths], "nothing new while the year still reads")
        XCTAssertEqual(waiting.count, 1)
        waiting.removeFirst().resume(returning: page(.twelveMonths))
        await settle()
        XCTAssertEqual(controller.viewModel.page?.period, .thirtyDays, "the year never shows")
        XCTAssertEqual(loads, [.thirtyDays, .twelveMonths, .thirtyDays], "then one 30-day load")
        await land()
        XCTAssertTrue(waiting.isEmpty)
        controller.windowForTesting?.close()
    }

    /// The page keeps at least 560 × 420 of content (docs/spec/history-v2.md, "The look"): after
    /// layout, after a resize below it, and after a saved frame that was smaller. SwiftUI never
    /// sizes the window.
    func testTheContentNeverGoesBelowItsMinimum() async throws {
        NSWindow.removeFrame(usingName: "Kvotar.History")
        defer { NSWindow.removeFrame(usingName: "Kvotar.History") }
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
        // A saved frame smaller than the minimum, as an older build may have left.
        window.setFrame(from: "40 40 300 200 0 0 1440 900 ")
        controller.show()
        content("after a small saved frame")
        await land()
        window.close()
    }

    /// Closed with periods queued and no account change: nothing more is read while closed, and
    /// the next open is exactly one `30 days` load.
    func testClosingStopsItsWork() async throws {
        let controller = make()
        controller.show()
        await land()
        controller.viewModel.select(.sevenDays)
        controller.viewModel.select(.twelveMonths)
        await settle()
        controller.windowForTesting?.close()
        await settle()
        waiting.removeFirst().resume(returning: page(.sevenDays))   // the 7-day read returns late
        await settle()
        XCTAssertEqual(loads, [.thirtyDays, .sevenDays], "nothing starts after close")
        controller.show()
        await settle()
        XCTAssertEqual(loads, [.thirtyDays, .sevenDays, .thirtyDays], "the next open: one 30-day load")
        await land()
        XCTAssertTrue(waiting.isEmpty)
    }

    /// A closed window's account change empties the page and loads nothing until the next open.
    func testAClosedWindowsAccountChangeLoadsAtTheNextOpen() async throws {
        let controller = make()
        controller.show()
        await land()
        controller.windowForTesting?.close()
        controller.refreshIfOpen()
        controller.accountChanged()
        await settle()
        XCTAssertNil(controller.viewModel.page)
        XCTAssertEqual(loads.count, 1, "nothing loads while closed")
        controller.show()
        await settle()
        XCTAssertEqual(loads.count, 2)
        await land()
    }

    /// The page's Plan Check link reaches the controller's callback.
    func testThePlanCheckLinkIsWired() throws {
        let controller = make()
        var opened = 0
        controller.onOpenPlanCheck = { opened += 1 }
        controller.show()
        let window = try XCTUnwrap(controller.windowForTesting)
        let hosting = try XCTUnwrap(window.contentViewController as? NSHostingController<HistoryPageView>)
        XCTAssertEqual(hosting.sizingOptions, [], "SwiftUI never sizes the window")
        hosting.rootView.onOpenPlanCheck()
        XCTAssertEqual(opened, 1)
    }
}
