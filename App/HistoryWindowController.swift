import AppKit
import SwiftUI
import KvotarCore
import KvotarUI

/// Owns the History window (STEP_109) — the app's first real `NSWindow`. One instance for the
/// process: `show()` creates it lazily and every later call brings the same window forward.
///
/// **Activation policy stays `.accessory`** (recorded decision, STEP_109 task 5). `LSUIElement`
/// makes this a menu-bar app with no dock icon; a window can still become key under `.accessory`,
/// and `NSApp.activate(ignoringOtherApps:)` — the same call the popover and setup card make —
/// brings it to the front. Flipping to `.regular` would grow a dock icon and an app menu on the
/// first report, which changes the app's character for something that needs neither.
///
/// The page is read again on every open and on every focus (`didBecomeKey`), so a first-launch
/// window fills in as the STEP_95 backfill sweep lands rows behind it — nothing waits on the sweep.
/// It shows the History page (docs/spec/history-v2.md, "The page"), dark on every Mac.
@MainActor
final class HistoryWindowController: NSObject, NSWindowDelegate {
    let viewModel: HistoryPageViewModel
    private var window: NSWindow?
    /// The page's Plan Check link.
    var onOpenPlanCheck: () -> Void = {}

    /// Puts the window in front. Tests record instead, so no window reaches the screen.
    private let present: (NSWindow) -> Void

    init(load: @escaping (HistoryPeriod) async -> HistoryPage?,
         present: @escaping (NSWindow) -> Void = { window in
             NSApp.activate(ignoringOtherApps: true)
             window.makeKeyAndOrderFront(nil)
         }) {
        self.viewModel = HistoryPageViewModel(load: load)
        self.present = present
        super.init()
    }

    var windowForTesting: NSWindow? { window }

    /// Opens the page on `30 days`. `destination` is kept for callers that still pass one and is
    /// ignored: every open is the ordinary one (docs/spec/history-v2.md, "The period").
    func show(destination: HistoryDestination? = nil) {
        let window = self.window ?? makeWindow()
        self.window = window
        Self.keepMinimum(window)
        // Not in `windowDidBecomeKey`: a focus is a reload, not an open, and keeps the period.
        viewModel.prepareForOpen()
        viewModel.reload()
        present(window)
    }

    /// Wires both ways in to `show`: the status-item menu item, and the popover's footer
    /// `History ›`. The footer first closes the active quota surface, popover or window: a
    /// transient popover, or a window, left behind a new key window is a stale sheet the user
    /// must dismiss separately (STEP_204). History keeps its own controller and is not routed by
    /// the presenter (REV-99 §2.3a). A destination the popover still passes is not used.
    func connect(menuItem: inout (() -> Void)?, popover: AppViewModel,
                 closeActiveSurface: @escaping () -> Void) {
        menuItem = { [weak self] in self?.show() }
        popover.onOpenHistory = { [weak self] _ in
            closeActiveSurface()
            self?.show()
        }
    }

    /// The rows changed for the same account (past sessions got their owners): an open window
    /// loads again, keeps the reader's place and what it shows until the load lands. A closed one
    /// loads at its next open anyway.
    func refreshIfOpen() {
        guard window?.isVisible == true else { return }
        viewModel.reloadAfterChange()
    }

    /// The tool's account changed: the previous account's content leaves the window, open or
    /// not, and an open one loads again, keeping the reader's place.
    func accountChanged() {
        viewModel.accountChanged(reload: window?.isVisible == true)
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: HistoryPageView(viewModel: viewModel, onOpenPlanCheck: { [weak self] in
            self?.onOpenPlanCheck()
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
        window.center()
        window.setFrameAutosaveName("Kvotar.History")
        window.delegate = self
        return window
    }

    /// The least content the page is laid out for, title bar not counted.
    static let minimumContent = NSSize(width: 560, height: 420)

    /// A frame restored from an older save, or set in code, can be smaller than the minimum:
    /// grown back to it, keeping its top-left corner.
    private static func keepMinimum(_ window: NSWindow) {
        let content = window.contentRect(forFrameRect: window.frame)
        guard content.width < minimumContent.width || content.height < minimumContent.height else { return }
        let grown = NSRect(x: content.minX, y: content.maxY - max(content.height, minimumContent.height),
                           width: max(content.width, minimumContent.width),
                           height: max(content.height, minimumContent.height))
        window.setFrame(window.frameRect(forContentRect: grown), display: false)
    }

    // MARK: NSWindowDelegate

    /// Focus is a reopen: whatever the sweep or the live watchers landed since the last look is
    /// picked up here.
    func windowDidBecomeKey(_ notification: Notification) {
        viewModel.reload()
    }

    /// A resize stops at the minimum content size.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let least = sender.frameRect(forContentRect: NSRect(origin: .zero, size: Self.minimumContent)).size
        return NSSize(width: max(frameSize.width, least.width), height: max(frameSize.height, least.height))
    }

    /// Closing hides the window: what it was reading is dropped and nothing owed is read until
    /// the next open.
    func windowWillClose(_ notification: Notification) {
        viewModel.close()
    }
}
