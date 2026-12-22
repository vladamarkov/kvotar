import XCTest
import AppKit
import SwiftUI
import KvotarCore
import KvotarUI

/// The History window (docs/spec/history.md, "Opening and living", "The period"): one window, kept when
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

    private var day = Date(timeIntervalSince1970: 1_800_000_000)

    private func make() -> HistoryWindowController {
        HistoryWindowController(load: { [unowned self] pick in
            guard let period = pick() else { return nil }
            self.loads.append(period)
            return await withCheckedContinuation { self.waiting.append($0) }
        }, today: { [unowned self] in self.day }, coalesce: .milliseconds(20),
           present: { [unowned self] _ in self.presented += 1 })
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
        super.tearDown()
    }

    func testOneDarkWindowKeptWhenClosed() throws {
        let controller = make()
        controller.show()
        let window = try XCTUnwrap(controller.windowForTesting)
        XCTAssertEqual(window.title, "History")
        XCTAssertEqual(window.appearance?.name, .darkAqua, "dark on every Mac")
        XCTAssertEqual(window.contentMinSize, NSSize(width: 560, height: 420), "of content, title bar not counted")
        XCTAssertEqual(window.frameAutosaveName, "Kvotar.HistoryPage", "a new name: the old saved frame is ignored")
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

    /// Both ways in, wired as the app wires them, open on `30 days`; a held page swaps in with no
    /// read. The footer first closes the active surface. A focus keeps the period.
    func testBothWaysInOpenOnThirtyDays() async throws {
        let controller = make()
        var menuItem: (() -> Void)?
        let popover = AppViewModel()
        var surfacesClosed = 0
        controller.connect(menuItem: &menuItem, popover: popover, closeActiveSurface: { surfacesClosed += 1 })

        let openFromMenu = try XCTUnwrap(menuItem)
        openFromMenu()
        await landAll()
        controller.viewModel.select(.twelveMonths)
        XCTAssertEqual(controller.viewModel.page?.period, .twelveMonths, "at once")
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        XCTAssertEqual(controller.viewModel.target, .twelveMonths, "a focus keeps the period")

        openFromMenu()
        XCTAssertEqual(controller.viewModel.page?.period, .thirtyDays, "the menu item: 30 days")
        controller.viewModel.select(.sevenDays)
        popover.openHistory()
        XCTAssertEqual(surfacesClosed, 1, "the footer closes the active surface first")
        XCTAssertEqual(controller.viewModel.page?.period, .thirtyDays, "the footer: 30 days")
        await settle()
        XCTAssertEqual(loads.count, 3, "held pages, nothing read")
        XCTAssertEqual(presented, 3)
        controller.windowForTesting?.close()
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
        NSWindow.removeFrame(usingName: HistoryWindowController.frameName)
        defer { NSWindow.removeFrame(usingName: HistoryWindowController.frameName) }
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
