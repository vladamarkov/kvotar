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
    private let present: (NSWindow) -> Void

    init(viewModel: PlanCheckViewModel, refresher: PlanCheckRefresher,
         present: @escaping (NSWindow) -> Void = { window in
             NSApp.activate(ignoringOtherApps: true)
             window.makeKeyAndOrderFront(nil)
         }) {
        self.viewModel = viewModel
        self.refresher = refresher
        self.present = present
        super.init()
    }

    var windowForTesting: NSWindow? { window }

    /// The tools the window offers: exactly the popover's detected tools. A live account kept for a
    /// tool the popover dropped is not offered; accounts are the reader's own business.
    static func tools(detected: [Tool]) -> [Tool] {
        Tool.allCases.filter { detected.contains($0) }
    }

    func show(tool: Tool? = nil) {
        let window = self.window ?? makeWindow()
        self.window = window
        if let tool { viewModel.select(tool) }
        present(window)
        refresher.windowOpened()
    }

    private func makeWindow() -> NSWindow {
        let view = PlanCheckView(viewModel: viewModel, retry: { [weak refresher] in refresher?.windowOpened() })
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = PlanCheckDisplay.windowTitle
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 640, height: 660))
        window.minSize = NSSize(width: 460, height: 420)
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("Kvotar.PlanCheck")
        window.delegate = self
        installKeyMonitor(for: window)
        return window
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
}
