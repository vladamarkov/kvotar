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
/// It shows the History page (docs/spec/history-v2.md, "The page"), dark on every Mac. While open
/// it holds the three periods' pages (`HistoryPageViewModel`): new rows make them stale and they
/// are read again quietly, so a first-launch window fills in as the STEP_95 backfill sweep lands
/// rows behind it. Closing drops them.
@MainActor
final class HistoryWindowController: NSObject, NSWindowDelegate {
    let viewModel: HistoryPageViewModel
    private var window: NSWindow?
    /// The page's Plan Check link.
    var onOpenPlanCheck: () -> Void = {}

    /// Puts the window in front. Tests record instead, so no window reaches the screen.
    private let present: (NSWindow) -> Void

    /// How long a burst of writes is gathered into one "records changed".
    private let coalesce: Duration
    private var pendingChange: Task<Void, Never>?

    init(load: @escaping HistoryPageViewModel.Load,
         today: @escaping () -> Date = { Calendar.current.startOfDay(for: Date()) },
         coalesce: Duration = .milliseconds(1_500),
         present: @escaping (NSWindow) -> Void = { window in
             NSApp.activate(ignoringOtherApps: true)
             window.makeKeyAndOrderFront(nil)
         }) {
        self.viewModel = HistoryPageViewModel(load: load, today: today)
        self.coalesce = coalesce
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
        // Every way in opens on `30 days`; a page already held swaps in at once.
        viewModel.open()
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
        // A new name: the frame saved by the earlier History window is ignored once, and the page
        // opens at 860 × 640; later moves and resizes are remembered under this one.
        window.setFrameAutosaveName(Self.frameName)
        window.delegate = self
        return window
    }

    static let frameName = "Kvotar.HistoryPage"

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

    /// A focus checks the local day and tries again a page that could not be read; fresh pages
    /// are not read again.
    func windowDidBecomeKey(_ notification: Notification) {
        viewModel.focus()
    }

    /// A resize stops at the minimum content size.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let least = sender.frameRect(forContentRect: NSRect(origin: .zero, size: Self.minimumContent)).size
        return NSSize(width: max(frameSize.width, least.width), height: max(frameSize.height, least.height))
    }

    /// Closing hides the window: the running read and the held pages are dropped; nothing is
    /// read until the next open.
    func windowWillClose(_ notification: Notification) {
        pendingChange?.cancel()
        pendingChange = nil
        viewModel.close()
    }
}
