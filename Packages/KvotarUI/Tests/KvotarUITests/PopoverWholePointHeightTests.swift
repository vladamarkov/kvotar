import XCTest
import SwiftUI
import AppKit
@testable import KvotarUI

/// The popover asks for its height in whole points.
///
/// The app window hosts `PopoverView` in an `NSHostingController` that reports the view's size as
/// its preferred content size, and a window's frame is always whole points. At a fractional height
/// the window and the view disagreed by half a point, AppKit resized the window on every pass, and
/// the app ended at launch with "more Update Constraints in Window passes than there are views in
/// the window" (first seen with Xcode 27.3).
///
/// Each test hosts the popover the way `QuotaWindowController.makeWindow` does, in an offscreen
/// window, and lets SwiftUI finish its layout passes. An offscreen window does not loop, so the
/// tests check the cause: a fractional height, and a window that cannot take it exactly.
@MainActor
final class PopoverWholePointHeightTests: XCTestCase {

    /// The height the hosting controller asks for after each layout pass, and the height of the
    /// window's content area after the last one.
    private func hostedHeights(_ model: AppViewModel,
                               passes: Int = 4) -> (asked: [CGFloat], window: CGFloat) {
        let hosting = NSHostingController(rootView: PopoverView().environmentObject(model))
        hosting.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.setContentSize(NSSize(width: PopoverView.width, height: 480))
        var asked: [CGFloat] = []
        for _ in 0..<passes {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            asked.append(hosting.preferredContentSize.height)
        }
        return (asked, window.contentRect(forFrameRect: window.frame).height)
    }

    private func assertWholeAndSettled(_ model: AppViewModel, _ label: String,
                                       file: StaticString = #filePath, line: UInt = #line) {
        let (asked, window) = hostedHeights(model)
        guard let settled = asked.last else {
            return XCTFail("no layout pass", file: file, line: line)
        }
        XCTAssertEqual(settled, settled.rounded(), "\(label): asks for \(settled) pt",
                       file: file, line: line)
        XCTAssertEqual(window, settled, "\(label): the window takes exactly the height asked for",
                       file: file, line: line)
        XCTAssertEqual(asked.dropFirst(2).filter { $0 != settled }, [],
                       "\(label): the height stays put once settled, \(asked)",
                       file: file, line: line)
    }

    /// A height budget with half a point in it caps the scrolling body there, so the popover's own
    /// height is fractional whatever the fonts measure. Whole points once it reaches the window.
    func testACappedHeightComesOutInWholePoints() {
        let model = AppViewModel.previewModel()
        model.popoverMaxHeight = 400.5
        assertWholeAndSettled(model, "capped at 400.5")
    }

    /// The uncapped path, where the popover hugs its content. Which states come out fractional
    /// depends on the system's font metrics, so several are hosted.
    func testANaturalHeightComesOutInWholePoints() {
        let models: [(String, AppViewModel)] = [
            ("Claude healthy", .previewModel(claude: .healthy)),
            ("Claude at risk", .previewModel(claude: .atRisk)),
            ("Claude no window", .previewModel(claude: .nullWindow)),
            ("Codex healthy", .previewModel(codex: .healthy, activeTab: .codex)),
            ("Claude only", .previewSingleToolModel(detected: .claude)),
        ]
        for (label, model) in models {
            assertWholeAndSettled(model, label)
        }
    }
}
