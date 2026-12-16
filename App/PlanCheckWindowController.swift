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

    init(viewModel: PlanCheckViewModel, refresher: PlanCheckRefresher) {
        self.viewModel = viewModel
        self.refresher = refresher
        super.init()
    }

    var isVisible: Bool { window?.isVisible == true }

    func show(tool: Tool? = nil) {
        let window = self.window ?? makeWindow()
        self.window = window
        if let tool { viewModel.select(tool) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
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

    /// ⌘W closes (not while a sheet is up), ⌘Q quits; ⌘C, ⌘V, ⌘X and ⌘A go to the focused text,
    /// because an accessory app may have no Edit menu. Esc closes a sheet (its cancel button). A
    /// key pressed in another window passes through.
    private func installKeyMonitor(for window: NSWindow) {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            guard let window, let target = event.window,
                  target === window || target.sheetParent === window else { return event }
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  let key = event.charactersIgnoringModifiers?.lowercased() else { return event }
            let action: Selector?
            switch key {
            case "q": NSApp.terminate(nil); return nil
            case "w":
                guard target === window, window.attachedSheet == nil else { return nil }
                window.performClose(nil)
                return nil
            case "c": action = #selector(NSText.copy(_:))
            case "v": action = #selector(NSText.paste(_:))
            case "x": action = #selector(NSText.cut(_:))
            case "a": action = #selector(NSText.selectAll(_:))
            default: action = nil
            }
            guard let action else { return event }
            return NSApp.sendAction(action, to: nil, from: target) ? nil : event
        }
    }

    // MARK: NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        refresher.windowOpened()
    }
}
