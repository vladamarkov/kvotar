import AppKit
import SwiftUI
import KvotarCore
import KvotarUI

/// Owns the History window (STEP_109) — the app's first real `NSWindow`. One instance for the
/// process: `show(from:)` creates it lazily and every later call brings the same window forward.
///
/// **Activation policy stays `.accessory`** (recorded decision, STEP_109 task 5). `LSUIElement`
/// makes this a menu-bar app with no dock icon; a window can still become key under `.accessory`,
/// and `NSApp.activate(ignoringOtherApps:)` — the same call the popover and setup card make —
/// brings it to the front. Flipping to `.regular` would grow a dock icon and an app menu on the
/// first report, which changes the app's character for something that needs neither.
///
/// It shows the History page (docs/spec/history.md, "The page"), dark on every Mac. While open
/// it holds the three periods' pages (`HistoryPageViewModel`): new rows make them stale and they
/// are read again quietly, so a first-launch window fills in as the STEP_95 backfill sweep lands
/// rows behind it. Closing drops them.
@MainActor
final class HistoryWindowController: NSObject, NSWindowDelegate {
    let viewModel: HistoryPageViewModel
    private var window: NSWindow?
    /// The page's Plan Check link, given this window to open against (`windowAnchor`).
    var onOpenPlanCheck: (WindowPlacement.Anchor?) -> Void = { _ in }

    /// Puts the window in front. Tests record instead, so no window reaches the screen.
    private let present: (NSWindow) -> Void
    /// The displays' usable frames, read at each open; tests pass synthetic ones.
    private let screens: @MainActor () -> WindowPlacement.Screens
    /// The saved frame's name; tests pass their own so the app's saved size is never touched.
    private let autosaveName: String
    private var keyMonitor: Any?

    /// How long a burst of writes is gathered into one "records changed".
    private let coalesce: Duration
    private var pendingChange: Task<Void, Never>?

    init(load: @escaping HistoryPageViewModel.Load,
         today: @escaping () -> Date = { Calendar.current.startOfDay(for: Date()) },
         coalesce: Duration = .milliseconds(1_500),
         present: @escaping (NSWindow) -> Void = { window in
             NSApp.activate(ignoringOtherApps: true)
             window.makeKeyAndOrderFront(nil)
         },
         screens: @escaping @MainActor () -> WindowPlacement.Screens = { .current() },
         autosaveName: String = HistoryWindowController.frameName) {
        self.viewModel = HistoryPageViewModel(load: load, today: today)
        self.coalesce = coalesce
        self.present = present
        self.screens = screens
        self.autosaveName = autosaveName
        super.init()
    }

    var windowForTesting: NSWindow? { window }

    /// From closed, the page opens on `30 days` (docs/spec/history.md, "The period"), at its
    /// remembered size, against `anchor`, the surface the click came from (`WindowPlacement`).
    /// Open or minimised (the page is open until the window closes), it is restored and raised
    /// where it is, on any display: the period, the held pages and the scroll stay. Only when no
    /// draggable piece of its title bar is on a display is it placed again, still not reset.
    func show(from anchor: WindowPlacement.Anchor? = nil) {
        let window = self.window ?? makeWindow()
        self.window = window
        let wasOpen = viewModel.isOpen
        if window.isMiniaturized { window.deminiaturize(nil) }
        let screens = self.screens()
        if !wasOpen || !WindowPlacement.isReachable(window.frame, screens: screens.all) {
            let size = Self.atLeastMinimum(window.frame.size, of: window)
            window.setFrame(WindowPlacement.frame(anchor: anchor, mainScreen: screens.main, size: size),
                            display: false)
        }
        fitMinimum(window)
        // From closed, `30 days`; a page already held swaps in at once.
        if !wasOpen { viewModel.open() }
        present(window)
    }

    /// What each way in opens against, each read when its click lands.
    struct Anchors {
        /// The quota surface that shows the footer, popover or Kvotar window, read before it closes.
        var surface: () -> WindowPlacement.Anchor?
        /// The status item, popover shown or not.
        var statusItem: () -> WindowPlacement.Anchor?
        /// The standalone Kvotar window, when it is up.
        var kvotarWindow: () -> WindowPlacement.Anchor?
    }

    /// Wires the ways in to `show(from:)`: the menu's `History…`, and the footer `History ›`.
    ///
    /// The menu opens History against the door that built it: the status item from the
    /// right-click, the Kvotar window from its `⋯`, which stays open. The footer reads its surface
    /// first, then closes the active quota surface, popover or window: a transient popover, or a
    /// window, left behind a new key window is a stale sheet the user must dismiss separately
    /// (STEP_204). History keeps its own controller and is not routed by the presenter
    /// (REV-99 §2.3a).
    func connect(menuItem: inout ((MenuDoor) -> Void)?, popover: AppViewModel, anchors: Anchors,
                 closeActiveSurface: @escaping () -> Void) {
        menuItem = { [weak self] door in
            switch door {
            case .statusItem: self?.show(from: anchors.statusItem())
            case .kvotarWindow: self?.show(from: anchors.kvotarWindow())
            }
        }
        popover.onOpenHistory = { [weak self] in
            let anchor = anchors.surface()
            closeActiveSurface()
            self?.show(from: anchor)
        }
    }

    /// This window, for one opened from it (the Plan Check link): its frame and the usable frame
    /// of the display most of it is on. Nil when it is closed or on no display.
    var windowAnchor: WindowPlacement.Anchor? {
        guard let window, viewModel.isOpen else { return nil }
        guard let screen = display(holding: window.frame) else { return nil }
        return WindowPlacement.Anchor(source: .window, frame: window.frame, screen: screen)
    }

    /// The usable frame of the display most of `frame` is on; nil when it is on none.
    private func display(holding frame: CGRect) -> CGRect? {
        func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }
        guard let screen = screens().all.max(by: { area($0.intersection(frame)) < area($1.intersection(frame)) }),
              area(screen.intersection(frame)) > 0 else { return nil }
        return screen
    }

    /// Rows the page reads were written. A burst is gathered into one: an open window then reads
    /// its pages again, keeping the reader's place and what it shows until each lands. A closed
    /// one holds nothing and reads at its next open.
    ///
    /// The write is counted at once, so a read that starts after it is known to include it; the
    /// worker is let go on it when the burst's time is up. A read that began after the write has
    /// used it, and is not repeated for it.
    func recordsChanged() {
        guard viewModel.isOpen else { return }
        viewModel.noteRecordsChanged()
        guard pendingChange == nil else { return }
        pendingChange = Task { [weak self, coalesce] in
            try? await Task.sleep(for: coalesce)
            guard let self, !Task.isCancelled else { return }
            self.pendingChange = nil
            self.viewModel.releaseChanges()
        }
    }

    /// What the coordinator tells the window, wired in one place for the app and its tests.
    func listen(to coordinator: PollCoordinator) {
        coordinator.onAccountActivated = { [weak self] in self?.accountChanged() }
        // The imported weeks are read by the Plan check at once: an open History shows them too.
        coordinator.onPastReadingsImported = { [weak self] _ in self?.recordsChanged() }
        // Every committed write the page reads (a poll, local ingestion, Codex's stop evidence, a
        // backfill, owners assigned) makes its held pages stale: one notice each, from the
        // coordinator. A turn of the clock may start a new local day.
        coordinator.onHistoryRecordsChanged = { [weak self] in self?.recordsChanged() }
        coordinator.onHistoryDayMayHaveChanged = { [weak self] in self?.dayMayHaveChanged() }
        // A pass that starts holding local reads takes the window's content away, as an account
        // change does; the load that follows waits for the pass.
        coordinator.onOwnerPassHoldStarted = { [weak self] in self?.accountChanged() }
    }

    /// The local day may have turned (a wake, midnight, a clock or zone change).
    func dayMayHaveChanged() {
        viewModel.checkDay()
    }

    /// The tool's account changed: the previous account's pages leave the window at once, and
    /// an open one reads again, keeping the reader's period.
    func accountChanged() {
        pendingChange?.cancel()
        pendingChange = nil
        viewModel.accountChanged()
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: HistoryPageView(viewModel: viewModel, onOpenPlanCheck: { [weak self] in
            guard let self else { return }
            self.onOpenPlanCheck(self.windowAnchor)
        }))
        // The window's size follows the frame below, never the page's content.
        hosting.sizingOptions = []
        let window = NSWindow(contentViewController: hosting)
        window.title = HistoryDisplay.pageTitle
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        // The page is dark on every Mac; the title bar and the switch follow it.
        window.appearance = NSAppearance(named: .darkAqua)
        // Two tool columns side by side on first open; at the 560-pt minimum every line wraps
        // inside its cell.
        window.setContentSize(NSSize(width: 860, height: 640))
        window.contentMinSize = Self.minimumContent
        // The window is a long-lived singleton: closing hides it, and the next `show()` brings the
        // same instance back with a fresh report. Releasing on close would leave `self.window`
        // dangling and the next open would touch a freed object.
        window.isReleasedWhenClosed = false
        // A new name: the frame saved by the earlier History window is ignored once, and the page
        // opens at 860 × 640; later resizes are remembered under this one. The saved frame gives
        // the size alone: `show` places the window on every open from closed.
        window.setFrameAutosaveName(autosaveName)
        window.delegate = self
        installKeyMonitor(for: window)
        return window
    }

    nonisolated static let frameName = "Kvotar.HistoryPage"

    /// The least content the page is laid out for, title bar not counted.
    static let minimumContent = NSSize(width: 560, height: 420)

    /// The size a window opens at: a remembered size smaller than the minimum (an older save, or
    /// a display too small for the minimum the last time) grows back to it. `WindowPlacement`
    /// then shrinks it only on a display whose usable frame cannot hold it.
    private static func atLeastMinimum(_ size: CGSize, of window: NSWindow) -> CGSize {
        let least = window.frameRect(forContentRect: NSRect(origin: .zero, size: minimumContent)).size
        return CGSize(width: max(size.width, least.width), height: max(size.height, least.height))
    }

    /// The least frame on the display the window is on: the minimum content and the title bar,
    /// cut on each axis to what that display's usable frame holds. On every display that holds the
    /// minimum it is the minimum itself.
    private func leastFrame(of window: NSWindow) -> CGSize {
        let least = window.frameRect(forContentRect: NSRect(origin: .zero, size: Self.minimumContent)).size
        guard let screen = display(holding: window.frame) else { return least }
        return CGSize(width: min(least.width, screen.width), height: min(least.height, screen.height))
    }

    /// Sets the window's own minimum to `leastFrame`, so it and the resize below agree: on a
    /// display too small for the minimum, a drag along one edge never pushes the other axis past
    /// the display; back on one that holds it, the ordinary minimum returns.
    private func fitMinimum(_ window: NSWindow) {
        let least = leastFrame(of: window)
        window.contentMinSize = window.contentRect(forFrameRect: NSRect(origin: .zero, size: least)).size
    }

    // MARK: Keys

    /// What a key does while History is key. An accessory app has no menu bar of its own, so the
    /// window takes ⌘W and ⌘Q itself; every other key, and any key in another window or sheet,
    /// passes.
    enum KeyAction: Equatable, Sendable { case pass, close, quit }

    nonisolated static func keyAction(key: String?, commandOnly: Bool, inThisWindow: Bool) -> KeyAction {
        guard inThisWindow, commandOnly else { return .pass }
        switch key?.lowercased() {
        case "w": return .close
        case "q": return .quit
        default: return .pass
        }
    }

    private func installKeyMonitor(for window: NSWindow) {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            guard let window else { return event }
            switch Self.keyAction(key: event.charactersIgnoringModifiers,
                                  commandOnly: event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                                  inThisWindow: event.window === window) {
            case .pass: return event
            case .close: window.performClose(nil); return nil
            case .quit: NSApp.terminate(nil); return nil
            }
        }
    }

    // MARK: NSWindowDelegate

    /// A focus checks the local day and tries again a page that could not be read; fresh pages
    /// are not read again.
    func windowDidBecomeKey(_ notification: Notification) {
        viewModel.focus()
    }

    /// A resize stops at the minimum content size, or, on a display too small for it, at what that
    /// display holds on each axis.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        fitMinimum(sender)
        let least = leastFrame(of: sender)
        return NSSize(width: max(frameSize.width, least.width), height: max(frameSize.height, least.height))
    }

    /// Moved to another display: the minimum follows it.
    func windowDidMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === self.window else { return }
        fitMinimum(window)
    }

    /// Closing hides the window: the running read and the held pages are dropped; nothing is
    /// read until the next open.
    func windowWillClose(_ notification: Notification) {
        pendingChange?.cancel()
        pendingChange = nil
        viewModel.close()
    }
}

/// Where the §1a menu was opened, carried by its `History…`: the status item's right-click, or the
/// standalone Kvotar window's `⋯`.
enum MenuDoor: Equatable {
    case statusItem, kvotarWindow
}
