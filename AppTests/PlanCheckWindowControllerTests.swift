import XCTest
import AppKit
import KvotarCore
import KvotarUI

/// The Plan check window: one window, kept when closed, read on every open and every focus; and
/// keys that act only in it or its sheet. The window is never put on screen: `present` records.
@MainActor
final class PlanCheckWindowControllerTests: XCTestCase {

    private func make() -> (PlanCheckWindowController, LoadScript, () -> Int) {
        let script = LoadScript(.noReadings)
        let vm = PlanCheckViewModel(tools: [.claude, .codex], load: { _, _ in try await script.load() },
                                    save: { _, _, _ in }, copy: { _ in true })
        // The accounts arrive before the window opens, and each is read once then.
        vm.accountChanged(.claude, to: AccountKey(rawValue: "claude:synthetic-window"))
        vm.accountChanged(.codex, to: AccountKey(rawValue: "codex:synthetic-window"))
        let refresher = PlanCheckRefresher()
        refresher.attach(vm)
        var presented = 0
        let controller = PlanCheckWindowController(viewModel: vm, refresher: refresher,
                                                   present: { _ in presented += 1 })
        return (controller, script, { presented })
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func testOneWindowKeptWhenClosed() async throws {
        let (controller, _, presented) = make()
        controller.show(tool: .codex)
        let window = try XCTUnwrap(controller.windowForTesting)
        XCTAssertEqual(window.title, "Plan check")
        XCTAssertEqual(window.minSize, NSSize(width: 460, height: 420))
        XCTAssertFalse(window.isReleasedWhenClosed, "closing hides it")
        XCTAssertEqual(controller.viewModel.selected, .codex)
        window.close()
        controller.show(tool: .claude)
        XCTAssertTrue(controller.windowForTesting === window, "the same window comes back")
        XCTAssertEqual(controller.viewModel.selected, .claude)
        XCTAssertEqual(presented(), 2)
        window.close()
    }

    func testReadOnOpenAndFocus() async throws {
        let (controller, script, _) = make()
        await settle()
        var count = await script.count
        XCTAssertEqual(count, 2, "each tool once when its account arrives, before any window")
        controller.show()
        await settle()
        count = await script.count
        XCTAssertEqual(count, 4, "each tool once on open")
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        await settle()
        count = await script.count
        XCTAssertEqual(count, 6, "and again on focus")
        controller.windowForTesting?.close()
    }

    /// Codex is a tab in the popover before its first reading: `Plan check ›` on that tab opens
    /// Codex, which says it has no readings yet, and stays on Codex when the reading comes.
    func testATabWithoutAReadingOpensItsTool() async throws {
        let claude = AccountKey(rawValue: "claude:synthetic-window")
        let tools = PlanCheckWindowController.tools(detected: [.claude, .codex])
        XCTAssertEqual(tools, [.claude, .codex], "the popover's tabs")

        let script = LoadScript(.noReadings)
        let vm = PlanCheckViewModel(tools: [.claude], load: { _, _ in try await script.load() },
                                    save: { _, _, _ in }, copy: { _ in true })
        vm.accountChanged(.claude, to: claude)
        vm.setTools(tools)
        let refresher = PlanCheckRefresher()
        refresher.attach(vm)
        let controller = PlanCheckWindowController(viewModel: vm, refresher: refresher, present: { _ in })
        controller.show(tool: .codex)
        await settle()
        XCTAssertEqual(vm.selected, .codex)
        XCTAssertEqual(vm.content, .noReadings("No readings of Codex yet."))
        let before = await script.count

        vm.accountChanged(.codex, to: AccountKey(rawValue: "codex:synthetic-window"))
        await settle()
        let after = await script.count
        XCTAssertEqual(after, before + 1, "its first reading is read")
        XCTAssertEqual(vm.selected, .codex, "and the window stays on it")
        controller.windowForTesting?.close()
    }

    /// Claude's account is still kept, but the popover now shows Codex alone: the window offers
    /// Codex alone, with no switch, and a Claude panel that was shown gives way to Codex.
    func testATabThePopoverDroppedIsNotOffered() async throws {
        XCTAssertEqual(PlanCheckWindowController.tools(detected: [.codex]), [.codex])
        XCTAssertEqual(PlanCheckWindowController.tools(detected: []), [], "the welcome: nothing")
        let (controller, _, _) = make()
        controller.show(tool: .claude)
        await settle()
        XCTAssertEqual(controller.viewModel.selected, .claude)
        XCTAssertTrue(controller.viewModel.showsToolSwitch)

        controller.viewModel.setTools(PlanCheckWindowController.tools(detected: [.codex]))
        await settle()
        XCTAssertFalse(controller.viewModel.showsToolSwitch, "no switch")
        XCTAssertEqual(controller.viewModel.selected, .codex, "Claude's panel gives way")
        XCTAssertEqual(controller.viewModel.tools, [.codex])
        controller.windowForTesting?.close()
    }

    func testKeysActOnlyInThisWindow() {
        typealias Rule = PlanCheckKeyRule
        XCTAssertEqual(Rule.action(key: "w", commandOnly: true, place: .window, sheetAttached: false), .close)
        XCTAssertEqual(Rule.action(key: "w", commandOnly: true, place: .window, sheetAttached: true), .swallow,
                       "not while a sheet is up")
        XCTAssertEqual(Rule.action(key: "w", commandOnly: true, place: .sheet, sheetAttached: true), .swallow)
        XCTAssertEqual(Rule.action(key: "q", commandOnly: true, place: .sheet, sheetAttached: true), .quit)
        XCTAssertEqual(Rule.action(key: "c", commandOnly: true, place: .sheet, sheetAttached: true), .copy)
        XCTAssertEqual(Rule.action(key: "V", commandOnly: true, place: .window, sheetAttached: false), .paste)
        XCTAssertEqual(Rule.action(key: "x", commandOnly: true, place: .window, sheetAttached: false), .cut)
        XCTAssertEqual(Rule.action(key: "a", commandOnly: true, place: .window, sheetAttached: false), .selectAll)
        for key in ["w", "q", "c", "v"] {
            XCTAssertEqual(Rule.action(key: key, commandOnly: true, place: .elsewhere, sheetAttached: false), .pass,
                           "another window keeps ⌘\(key)")
            XCTAssertEqual(Rule.action(key: key, commandOnly: false, place: .window, sheetAttached: false), .pass,
                           "⌘ with another modifier passes")
        }
        XCTAssertEqual(Rule.action(key: "k", commandOnly: true, place: .window, sheetAttached: false), .pass)
    }
}
