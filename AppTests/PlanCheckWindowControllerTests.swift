import XCTest
import AppKit
import SwiftUI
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
        XCTAssertEqual(window.title, "Plan Check", "the header's words")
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

    /// SwiftUI never sizes the window or sets its limits: the hosting controller reports no size,
    /// and over later layout passes the window keeps the size it was given and its own minimum
    /// and maximum. As the window's content view, SwiftUI's hosting view replaced them with the
    /// content's own (0 × 28 and no maximum) on the first pass; and a window sized to its content
    /// can be asked for a fractional height it cannot take, which made AppKit resize on every pass
    /// until it ended the app (Xcode 27.3).
    func testSwiftUINeverSizesTheWindow() throws {
        let (controller, _, _) = make()
        controller.show(tool: .claude)
        let window = try XCTUnwrap(controller.windowForTesting)
        let hosting = try XCTUnwrap(window.contentViewController?.children.first as? NSHostingController<PlanCheckView>)
        XCTAssertEqual(hosting.sizingOptions, [])
        let frame = window.frame, maxSize = window.maxSize
        for _ in 0..<4 {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(hosting.preferredContentSize, .zero, "no size asked for")
        XCTAssertEqual(window.frame, frame, "the size it was given stays")
        XCTAssertEqual(window.minSize, NSSize(width: 460, height: 420))
        XCTAssertEqual(window.maxSize, maxSize, "nor a maximum")
        XCTAssertEqual(hosting.view.frame, window.contentView?.bounds, "the page fills the window")
        window.setContentSize(NSSize(width: 720, height: 500))
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(hosting.view.frame.size, NSSize(width: 720, height: 500), "and follows a resize")
        window.close()
    }

    /// The footer's entry (no tool) opens the Overview with two tools; a line's opens its tool,
    /// and the footer again comes back to the Overview (ruling 25 b).
    func testTheFooterOpensTheOverviewAndALineItsTool() async throws {
        let (controller, _, _) = make()
        controller.show()
        XCTAssertTrue(controller.viewModel.showsOverview)
        controller.show(tool: .codex)
        XCTAssertFalse(controller.viewModel.showsOverview)
        XCTAssertEqual(controller.viewModel.page, .tool(.codex))
        controller.show()
        XCTAssertEqual(controller.viewModel.page, .overview)
        controller.windowForTesting?.close()
    }

    /// Closing the window takes the user's open of `Who pays and cost details` with it.
    func testClosingForgetsTheDetailsChoice() throws {
        let (controller, _, _) = make()
        controller.show()
        controller.viewModel.detailsOpen = true
        controller.windowForTesting?.close()
        XCTAssertFalse(controller.viewModel.detailsOpen)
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
        XCTAssertEqual(vm.content, .noReadings("No Codex limit readings yet"))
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

    // MARK: Where it opens (ruling 31)

    private let laptop = CGRect(x: 0, y: 0, width: 1512, height: 945)
    private let second = CGRect(x: 1512, y: 0, width: 1920, height: 1055)

    /// A controller over two synthetic displays whose open state the test sets, since the window
    /// never goes on screen.
    private func placed(screens: @escaping () -> [CGRect]) -> (PlanCheckWindowController, (Bool) -> Void) {
        let vm = PlanCheckViewModel(tools: [.claude], load: { _, _ in throw CancellationError() },
                                    save: { _, _, _ in }, copy: { _ in true })
        let refresher = PlanCheckRefresher()
        refresher.attach(vm)
        var open = false
        let laptop = self.laptop
        let controller = PlanCheckWindowController(
            viewModel: vm, refresher: refresher, present: { _ in open = true }, isOpen: { _ in open },
            screens: { PlanCheckPlacement.Screens(main: laptop, all: screens()) })
        return (controller, { open = $0 })
    }

    private func item(atX x: CGFloat, on screen: CGRect) -> PlanCheckPlacement.Anchor {
        .init(source: .menuBarItem, frame: CGRect(x: x, y: screen.maxY + 4, width: 60, height: 24), screen: screen)
    }

    // MARK: Its size (ruling 31, item 58)

    /// A controller with its own saved-frame name and defaults, so neither the app's saved size
    /// nor another test's is read or written; removed again at the end of the test.
    private func sized(screen: CGRect, remembered: CGSize? = nil, flagged: Bool = false)
        -> (PlanCheckWindowController, (Bool) -> Void) {
        let name = "Kvotar.PlanCheck.test-\(UUID().uuidString)"
        let suite = "kvotar-plan-check-window-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        if flagged { defaults.set(true, forKey: PlanCheckWindowController.tallerDefaultKey) }
        if let remembered {
            // What AppKit saves for a window of that content size: a titled window's frame.
            let frame = NSWindow.frameRect(forContentRect: CGRect(origin: CGPoint(x: 100, y: 100), size: remembered),
                                           styleMask: [.titled, .closable, .miniaturizable, .resizable])
            UserDefaults.standard.set("\(Int(frame.minX)) \(Int(frame.minY)) \(Int(frame.width)) \(Int(frame.height)) 0 0 \(Int(screen.width)) \(Int(screen.height)) ",
                                      forKey: "NSWindow Frame \(name)")
        }
        addTeardownBlock {
            UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(name)")
            UserDefaults().removePersistentDomain(forName: suite)
        }
        let vm = PlanCheckViewModel(tools: [.claude], load: { _, _ in throw CancellationError() },
                                    save: { _, _, _ in }, copy: { _ in true })
        let refresher = PlanCheckRefresher()
        refresher.attach(vm)
        var open = false
        let controller = PlanCheckWindowController(
            viewModel: vm, refresher: refresher, present: { _ in open = true }, isOpen: { _ in open },
            screens: { PlanCheckPlacement.Screens(main: screen, all: [screen]) },
            autosaveName: name, defaults: defaults)
        return (controller, { open = $0 })
    }

    private func contentSize(_ window: NSWindow) -> CGSize {
        window.contentRect(forFrameRect: window.frame).size
    }

    /// A11: the first open is 640 × 740, both where the content view is made and where the
    /// window is sized; never taller than a short display.
    func testTheWindowOpens740Tall() throws {
        XCTAssertEqual(PlanCheckWindowController.contentSize, NSSize(width: 640, height: 740))
        let (controller, _) = sized(screen: laptop)
        controller.show(tool: .claude)
        let window = try XCTUnwrap(controller.windowForTesting)
        XCTAssertEqual(contentSize(window), CGSize(width: 640, height: 740))
        let container = try XCTUnwrap(window.contentViewController?.view)
        XCTAssertEqual(container.frame.size, CGSize(width: 640, height: 740))
        window.close()

        let short = CGRect(x: 0, y: 0, width: 1280, height: 600)
        let (low, _) = sized(screen: short)
        low.show(tool: .claude)
        let lowWindow = try XCTUnwrap(low.windowForTesting)
        XCTAssertLessThanOrEqual(lowWindow.frame.height, short.height, "capped by the display")
        XCTAssertGreaterThanOrEqual(lowWindow.frame.minY, short.minY)
        lowWindow.close()
    }

    /// M5: once after the update, a remembered 640 × 660 becomes 640 × 740; a remembered taller or
    /// wider size is the user's and stays; after the once, 640 × 660 chosen again is kept.
    ///
    /// AppKit restores a remembered size against the real display, not the screens the controller
    /// is given: one taller than that display is shrunk to it before the controller sees it (on a
    /// 768-pt CI display a remembered 900 came back 642). So the sizes that must be kept are kept
    /// within what this machine's display holds; one capped so is never 660 or 740 itself.
    func testARememberedOldDefaultBecomesTallerOnce() throws {
        let (old, _) = sized(screen: second, remembered: CGSize(width: 640, height: 660))
        old.show(tool: .claude)
        XCTAssertEqual(contentSize(try XCTUnwrap(old.windowForTesting)), CGSize(width: 640, height: 740))
        old.windowForTesting?.close()

        let display = try XCTUnwrap(NSScreen.main?.visibleFrame)
        let chrome = NSWindow.frameRect(forContentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable]).height
        func fitting(_ size: CGSize) -> CGSize {
            let most = (display.height - chrome).rounded(.down)
            guard size.height > most else { return size }
            // Capped by the display: never the old or the new default itself.
            return CGSize(width: size.width, height: most == 660 || most == 740 ? most - 1 : most)
        }
        for kept in [CGSize(width: 640, height: 900), CGSize(width: 820, height: 660), CGSize(width: 600, height: 500)].map(fitting) {
            let (controller, _) = sized(screen: second, remembered: kept)
            controller.show(tool: .claude)
            XCTAssertEqual(contentSize(try XCTUnwrap(controller.windowForTesting)), kept, "\(kept)")
            controller.windowForTesting?.close()
        }

        let (after, _) = sized(screen: second, remembered: CGSize(width: 640, height: 660), flagged: true)
        after.show(tool: .claude)
        XCTAssertEqual(contentSize(try XCTUnwrap(after.windowForTesting)), CGSize(width: 640, height: 660),
                       "only once: the user's own 660 later is kept")
        after.windowForTesting?.close()
    }

    /// A resize is kept when the window is closed and opened again.
    func testReopeningKeepsAResize() throws {
        let (controller, setOpen) = sized(screen: second)
        controller.show(tool: .claude)
        let window = try XCTUnwrap(controller.windowForTesting)
        window.setContentSize(NSSize(width: 700, height: 660))
        window.close()
        setOpen(false)
        controller.show(tool: .claude)
        XCTAssertEqual(contentSize(window), CGSize(width: 700, height: 660))
        window.close()
    }

    /// A window that was moved and resized, then closed, opens under the item again, the size kept.
    func testAClosedWindowOpensUnderTheItemWithItsSize() throws {
        let (controller, setOpen) = placed(screens: { [self.laptop, self.second] })
        controller.show(tool: .claude, from: item(atX: 700, on: laptop))
        let window = try XCTUnwrap(controller.windowForTesting)
        XCTAssertEqual(window.frame.midX, 730, "centred under the item")
        XCTAssertEqual(window.frame.maxY, laptop.maxY - PlanCheckPlacement.gapBelowMenuBar)

        window.setFrame(CGRect(x: 40, y: 60, width: 700, height: 600), display: false)
        window.close()
        setOpen(false)
        controller.show(tool: .claude, from: item(atX: 2400, on: second))
        XCTAssertEqual(window.frame.size, CGSize(width: 700, height: 600), "the size is kept")
        XCTAssertEqual(window.frame.midX, 2430, "under the item clicked, on its display")
        XCTAssertEqual(window.frame.maxY, second.maxY - PlanCheckPlacement.gapBelowMenuBar)
        window.close()
    }

    /// Opened from the Kvotar window, which closes: level with it and centred on it.
    func testFromTheKvotarWindow() throws {
        let (controller, _) = placed(screens: { [self.laptop] })
        let kvotar = CGRect(x: 200, y: 300, width: 360, height: 520)
        controller.show(from: .init(source: .kvotarWindow, frame: kvotar, screen: laptop))
        let frame = try XCTUnwrap(controller.windowForTesting).frame
        XCTAssertEqual(frame.maxY, kvotar.maxY)
        XCTAssertEqual(frame.midX, kvotar.midX)
        controller.windowForTesting?.close()
    }

    /// Nothing to open against (the debug fixture's own open): centred on the main screen.
    func testNoAnchorCentresOnTheMainScreen() throws {
        let (controller, _) = placed(screens: { [self.laptop] })
        controller.show()
        let frame = try XCTUnwrap(controller.windowForTesting).frame
        XCTAssertEqual(frame.midX, laptop.midX)
        XCTAssertEqual(frame.midY, laptop.midY, accuracy: 0.5, "AppKit keeps whole points")
        controller.windowForTesting?.close()
    }

    /// An open window is raised where the user left it, on another display too; once that
    /// display is gone, it is placed again under the item.
    func testAnOpenWindowStaysWhereItIsUnlessItCannotBeReached() throws {
        var displays = [laptop, second]
        let (controller, _) = placed(screens: { displays })
        controller.show(tool: .claude, from: item(atX: 700, on: laptop))
        let window = try XCTUnwrap(controller.windowForTesting)
        let moved = CGRect(x: 2000, y: 200, width: 640, height: 688)
        window.setFrame(moved, display: false)

        controller.show(tool: .claude, from: item(atX: 300, on: laptop))
        XCTAssertEqual(window.frame, moved, "raised where it is")

        displays = [laptop]
        controller.show(tool: .claude, from: item(atX: 300, on: laptop))
        XCTAssertEqual(window.frame.midX, 330, "recovered under the item")
        XCTAssertEqual(window.frame.size, moved.size)
        window.close()
    }

    /// The display under the laptop is unplugged with the window on it, leaving one point of its
    /// top edge on the laptop: it is placed again, and the page it shows stays.
    func testAWindowWithOnlyAStripShowingIsRecovered() throws {
        let lower = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        var displays = [laptop, lower]
        let (controller, _) = placed(screens: { displays })
        controller.show(tool: .claude, from: item(atX: 700, on: laptop))
        let window = try XCTUnwrap(controller.windowForTesting)
        let strip = CGRect(x: 400, y: -687, width: 640, height: 688)
        window.setFrame(strip, display: false)

        controller.show(tool: .claude, from: item(atX: 380, on: laptop))
        XCTAssertEqual(window.frame, strip, "its title bar is on the lower display")

        displays = [laptop]
        controller.show(tool: .claude, from: item(atX: 380, on: laptop))
        XCTAssertEqual(window.frame.midX, 410, "recovered under the item")
        XCTAssertEqual(window.frame.maxY, laptop.maxY - PlanCheckPlacement.gapBelowMenuBar)
        XCTAssertEqual(window.frame.size, strip.size)
        XCTAssertEqual(controller.viewModel.page, .tool(.claude))
        window.close()
    }

    // MARK: Raised, not reset (ruling 31 e)

    /// A controller over `vm` whose window counts as open once shown, until the test says not.
    private func raised(_ vm: PlanCheckViewModel) -> (PlanCheckWindowController, (Bool) -> Void) {
        let refresher = PlanCheckRefresher()
        refresher.attach(vm)
        var open = false
        let laptop = self.laptop
        let controller = PlanCheckWindowController(
            viewModel: vm, refresher: refresher, present: { _ in open = true }, isOpen: { _ in open },
            screens: { PlanCheckPlacement.Screens(main: laptop, all: [laptop]) })
        return (controller, { open = $0 })
    }

    /// With the window open or minimised, `Plan Check ›` raises it and changes no page: not to the
    /// tool it names, not to the first page. Closed, it opens as before.
    func testAnOpenWindowKeepsItsPage() throws {
        let vm = PlanCheckViewModel(tools: [.claude, .codex], load: { _, _ in throw CancellationError() },
                                    save: { _, _, _ in }, copy: { _ in true })
        let (controller, setOpen) = raised(vm)
        controller.show()
        XCTAssertEqual(controller.viewModel.page, .overview)
        controller.show(tool: .codex)
        XCTAssertEqual(controller.viewModel.page, .overview, "the Overview stays")

        controller.viewModel.select(.codex)
        controller.show()
        XCTAssertEqual(controller.viewModel.page, .tool(.codex), "a tab is not sent to the Overview")
        controller.show(tool: .claude)
        XCTAssertEqual(controller.viewModel.page, .tool(.codex), "nor to another tab")

        controller.windowForTesting?.close()
        setOpen(false)
        controller.show(tool: .claude)
        XCTAssertEqual(controller.viewModel.page, .tool(.claude), "closed, it opens on the tool named")
        setOpen(false)
        controller.show()
        XCTAssertEqual(controller.viewModel.page, .overview, "or on the first page")
        controller.windowForTesting?.close()
    }

    /// An open sheet with an edited draft stays as it is through the button, whichever tool it names.
    func testAnOpenWindowKeepsItsSheetAndDraft() throws {
        // The bundled `Resources/plans.json`, read from the repository.
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent()
        url.deleteLastPathComponent()
        let table = try JSONDecoder().decode(PlanTable.self,
                                             from: Data(contentsOf: url.appendingPathComponent("Resources/plans.json")))
        let state = try XCTUnwrap(PlanCheckPreviews.state("request-replace", table: table))
        let vm = state.viewModel
        let (controller, _) = raised(vm)
        let tool = vm.selected
        let other: Tool = tool == .claude ? .codex : .claude
        XCTAssertEqual(vm.sheet, .request)
        let draft = try XCTUnwrap(vm.draft)
        controller.show(tool: tool)
        controller.show(tool: other)
        controller.show()
        XCTAssertEqual(vm.page, .tool(tool))
        XCTAssertEqual(vm.sheet, .request, "the sheet stays open")
        XCTAssertEqual(vm.draft, draft, "the draft stays")
        XCTAssertTrue(vm.amountOpen)
        controller.windowForTesting?.close()
    }

    /// The sheet SwiftUI puts up lets the app quit. By default a sheet refuses, and `Quit Kvotar`
    /// did nothing while one was open. SwiftUI attaches a sheet only to a window that is on
    /// screen, so this one is, fully transparent.
    func testAnOpenSheetLetsTheAppQuit() throws {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent()
        url.deleteLastPathComponent()
        let table = try JSONDecoder().decode(PlanTable.self,
                                             from: Data(contentsOf: url.appendingPathComponent("Resources/plans.json")))
        let state = try XCTUnwrap(PlanCheckPreviews.state("request-replace", table: table))
        let (controller, _) = raised(state.viewModel)
        controller.show()
        let window = try XCTUnwrap(controller.windowForTesting)
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.close() }
        let deadline = Date().addingTimeInterval(10)
        while window.attachedSheet == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        let sheet = try XCTUnwrap(window.attachedSheet, "the sheet is up")
        XCTAssertFalse(sheet.preventsApplicationTerminationWhenModal)
        window.endSheet(sheet)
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
