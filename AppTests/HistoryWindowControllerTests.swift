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
    private func land() async {
        await settle()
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
        XCTAssertEqual(window.minSize, NSSize(width: 560, height: 420))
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

    /// Both ways in reach `show`: the menu item with no destination, the popover footer with
    /// none. A destination an older caller still passes is ignored. Each opens on `30 days`.
    func testEveryOpenStartsOnThirtyDays() async throws {
        let controller = make()
        controller.show()
        await land()
        controller.viewModel.select(.twelveMonths)
        await land()
        XCTAssertEqual(controller.viewModel.page?.period, .twelveMonths)
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        XCTAssertEqual(controller.viewModel.target, .twelveMonths, "a focus keeps the period")
        await land()

        controller.show()   // the menu item
        XCTAssertEqual(controller.viewModel.target, .thirtyDays)
        await land()
        controller.viewModel.select(.sevenDays)
        await land()
        controller.show(destination: .projects(provider: .codex, day: Date()))   // an older caller
        XCTAssertEqual(controller.viewModel.target, .thirtyDays, "the destination is ignored")
        await land()
        XCTAssertEqual(controller.viewModel.page?.period, .thirtyDays)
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
