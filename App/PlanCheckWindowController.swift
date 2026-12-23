import AppKit
import SwiftUI
import KvotarCore
import KvotarUI

/// Owns the Plan check window (docs/spec/stops-and-plan-check.md, "What the window shows"), on the
/// pattern of `HistoryWindowController`: one window, made at the first `show(tool:)`; closing
/// hides it. Kvotar stays an accessory app. Every open and every focus reads again, and a reload
/// never blanks what is shown.
@MainActor
final class PlanCheckWindowController: NSObject, NSWindowDelegate {
    let viewModel: PlanCheckViewModel
    private let refresher: PlanCheckRefresher
    private var window: NSWindow?
    private var keyMonitor: Any?
    /// Brings the window forward; tests pass one that shows nothing on screen.
    private let present: @MainActor (NSWindow) -> Void
    /// Whether the window is open or minimised; tests answer for a window never put on screen.
    private let isOpen: @MainActor (NSWindow) -> Bool
    /// The displays' usable frames, read at each open; tests pass synthetic ones.
    private let screens: @MainActor () -> PlanCheckPlacement.Screens
    /// The saved frame's name; tests pass their own so the app's saved size is never touched.
    private let autosaveName: String
    /// Where the one-time size change is recorded; tests pass their own.
    private let defaults: UserDefaults

    /// The content size a window opens at the first time (ruling 31, item 58: 740 tall, was 660).
    static let contentSize = NSSize(width: 640, height: 740)
    /// The size the window opened at before: a window still exactly this size was never resized.
    static let previousContentSize = NSSize(width: 640, height: 660)
    static let frameAutosaveName = "Kvotar.PlanCheck"
    /// Set once the remembered size has been looked at after the update to 740.
    static let tallerDefaultKey = "PlanCheckWindow.tallerDefaultApplied"

    init(viewModel: PlanCheckViewModel, refresher: PlanCheckRefresher,
         present: @escaping @MainActor (NSWindow) -> Void = { window in
             NSApp.activate(ignoringOtherApps: true)
             window.makeKeyAndOrderFront(nil)
         },
         isOpen: @escaping @MainActor (NSWindow) -> Bool = { $0.isVisible || $0.isMiniaturized },
         screens: @escaping @MainActor () -> PlanCheckPlacement.Screens = PlanCheckWindowController.currentScreens,
         autosaveName: String = PlanCheckWindowController.frameAutosaveName,
         defaults: UserDefaults = .standard) {
        self.viewModel = viewModel
        self.refresher = refresher
        self.present = present
        self.isOpen = isOpen
        self.screens = screens
        self.autosaveName = autosaveName
        self.defaults = defaults
        super.init()
    }

    static func currentScreens() -> PlanCheckPlacement.Screens {
        let all = NSScreen.screens.map(\.visibleFrame)
        return PlanCheckPlacement.Screens(main: NSScreen.main?.visibleFrame ?? all.first ?? .zero, all: all)
    }

    var windowForTesting: NSWindow? { window }

    /// The tools the window offers: exactly the popover's detected tools. A live account kept for a
    /// tool the popover dropped is not offered; accounts are the reader's own business.
    static func tools(detected: [Tool]) -> [Tool] {
        Tool.allCases.filter { detected.contains($0) }
    }

    /// From closed, `tool` opens that tool's tab (the popover row's `Plan Check ›`); nil opens the
    /// window's first page, the Overview with two tools (ruling 25 b). An open or minimised window
    /// is only raised (ruling 31 e): its page, an open sheet, a draft and the scroll stay as they
    /// are. A minimised window is restored before it is brought forward.
    ///
    /// Where it opens (ruling 31): a closed window keeps its size and opens against `anchor`, the
    /// surface the click came from (`PlanCheckPlacement`); an open or minimised one is raised where
    /// it is, on any display, unless no draggable piece of its title bar is on one, when it is
    /// placed again.
    func show(tool: Tool? = nil, from anchor: PlanCheckPlacement.Anchor? = nil) {
        let window = self.window ?? makeWindow()
        self.window = window
        let wasOpen = isOpen(window)
        if !wasOpen {
            if let tool { viewModel.select(tool) } else { viewModel.openFirstPage() }
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        let screens = self.screens()
        if !wasOpen || !PlanCheckPlacement.isReachable(window.frame, screens: screens.all) {
            window.setFrame(PlanCheckPlacement.frame(anchor: anchor, mainScreen: screens.main,
                                                     size: window.frame.size), display: false)
        }
        present(window)
        refresher.windowOpened()
    }

    private func makeWindow() -> NSWindow {
        let view = PlanCheckView(viewModel: viewModel, retry: { [weak refresher] in refresher?.windowOpened() })
        // SwiftUI never sizes this window or sets its limits: the size set below, the size the
        // user gives it and its minimum hold. A window sized to its content can be asked for a fractional height it
        // cannot take, which made AppKit resize on every pass until it ended the app (first seen
        // with Xcode 27.3). The hosting view sits inside a plain view, because as the window's
        // content view it replaces the window's minimum and maximum with the content's own on
        // every constraints pass, whatever its sizing options.
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = []
        let container = NSViewController()
        container.view = NSView(frame: NSRect(origin: .zero, size: Self.contentSize))
        container.addChild(hosting)
        hosting.view.frame = container.view.bounds
        hosting.view.autoresizingMask = [.width, .height]
        container.view.addSubview(hosting.view)
        let window = PlanCheckWindow(contentViewController: container)
        window.title = PlanCheckDisplay.windowTitle
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(Self.contentSize)
        window.minSize = NSSize(width: 460, height: 420)
        window.isReleasedWhenClosed = false
        // The saved frame gives the size alone: `show` places it on every open from closed, never
        // taller than the display allows.
        window.setFrameAutosaveName(autosaveName)
        applyTallerDefaultOnce(window)
        window.delegate = self
        installKeyMonitor(for: window)
        return window
    }

    /// Once after the update that made the window 740 tall: a remembered size that is still the
    /// old default, exactly 640 × 660, was never chosen by the user and takes the new one. Any
    /// other remembered size is the user's and stays, then and later.
    private func applyTallerDefaultOnce(_ window: NSWindow) {
        guard !defaults.bool(forKey: Self.tallerDefaultKey) else { return }
        defaults.set(true, forKey: Self.tallerDefaultKey)
        let content = window.contentRect(forFrameRect: window.frame).size
        if content == Self.previousContentSize { window.setContentSize(Self.contentSize) }
    }

    /// The keys `PlanCheckKeyRule` names, for this window and its sheet only.
    private func installKeyMonitor(for window: NSWindow) {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            guard let window else { return event }
            let place: PlanCheckKeyRule.Place = event.window === window ? .window
                : event.window?.sheetParent === window ? .sheet : .elsewhere
            let action = PlanCheckKeyRule.action(
                key: event.charactersIgnoringModifiers,
                commandOnly: event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                place: place, sheetAttached: window.attachedSheet != nil)
            let selector: Selector
            switch action {
            case .pass: return event
            case .swallow: return nil
            case .quit: NSApp.terminate(nil); return nil
            case .close: window.performClose(nil); return nil
            case .copy: selector = #selector(NSText.copy(_:))
            case .paste: selector = #selector(NSText.paste(_:))
            case .cut: selector = #selector(NSText.cut(_:))
            case .selectAll: selector = #selector(NSText.selectAll(_:))
            }
            return NSApp.sendAction(selector, to: nil, from: event.window) ? nil : event
        }
    }

    // MARK: NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        refresher.windowOpened()
    }

    /// Closing hides the window; what its Overview showed and the details the user opened or
    /// closed are forgotten.
    func windowWillClose(_ notification: Notification) {
        viewModel.windowClosed()
    }
}

/// The Plan check window. A sheet stops the app from quitting unless its own window says otherwise,
/// so `Quit Kvotar` did nothing while Compare plans was up. Every sheet here lets the app quit: a
/// choice is saved when it is clicked, and an unfinished form is not worth a Quit that does nothing.
final class PlanCheckWindow: NSWindow {
    override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        sheetWindow.preventsApplicationTerminationWhenModal = false
        super.beginSheet(sheetWindow, completionHandler: handler)
    }

    override func beginCriticalSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        sheetWindow.preventsApplicationTerminationWhenModal = false
        super.beginCriticalSheet(sheetWindow, completionHandler: handler)
    }
}
