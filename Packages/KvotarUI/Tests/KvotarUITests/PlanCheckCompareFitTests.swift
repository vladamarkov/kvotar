import XCTest
import SwiftUI
import KvotarCore
@testable import KvotarUI

/// Compare plans in a real offscreen window; the view reports where it placed its parts.
/// Review c6-2, Must 4: in a short sheet the range selector stays in the frame and the scrolling
/// body keeps a visible height. Item 58: the header never changes height while the target moves,
/// and the slider is one view, never rebuilt.
@MainActor
final class PlanCheckCompareFitTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    @MainActor final class Placed { var frames: [PlanCheckCompareSheetView.Part: CGRect] = [:] }

    /// The sheet as the window mounts it: one view, rebuilt from the view model as it changes.
    private struct Mounted: View {
        @ObservedObject var vm: PlanCheckViewModel
        let placed: (PlanCheckCompareSheetView.Part, CGRect) -> Void
        var body: some View {
            if let sheet = vm.compareSheet {
                PlanCheckCompareSheetView(sheet: sheet, options: vm.panel?.comparison, viewModel: vm, placed: placed)
            }
        }
    }

    private final class Window {
        let window: NSWindow
        let hosting: NSView
        let placed: Placed
        init(_ window: NSWindow, _ hosting: NSView, _ placed: Placed) {
            self.window = window; self.hosting = hosting; self.placed = placed
        }
    }

    private func mount(_ vm: PlanCheckViewModel, width: CGFloat, height: CGFloat) -> Window {
        let placed = Placed()
        let view = Mounted(vm: vm, placed: { part, frame in placed.frames[part] = frame })
            .frame(width: width, height: height, alignment: .topLeading)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        settle(window)
        return Window(window, hosting, placed)
    }

    private func settle(_ window: NSWindow) {
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        window.layoutIfNeeded()
    }

    private func snapshot(_ w: Window, _ name: String) {
        // With KVOTAR_SNAPSHOT_DIR set, the sheet is also written as a picture.
        guard let dir = ProcessInfo.processInfo.environment["KVOTAR_SNAPSHOT_DIR"],
              let rep = w.hosting.bitmapImageRepForCachingDisplay(in: w.hosting.bounds) else { return }
        w.hosting.cacheDisplay(in: w.hosting.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    private func sliders(in view: NSView) -> [NSSlider] {
        (view as? NSSlider).map { [$0] } ?? view.subviews.flatMap(sliders)
    }

    /// The targets the header must hold steady through: the current plan, custom shares on both
    /// sides, a priced mark (Pro, with its price row) and a long verdict (Ultra over 12 weeks).
    private let targets: [(String, (PlanCheckViewModel) -> Void)] = [
        ("current", { $0.setCompareTarget(nil) }),
        ("custom 140", { $0.setComparePercent(140) }),
        ("Pro", { $0.setCompareTarget(.plan("claude-pro")) }),
        ("custom 37", { $0.setComparePercent(37) }),
        ("Ultra", { $0.setCompareTarget(.plan("claude-ultra")) }),
    ]

    /// A5: one mounted sheet; at each width the slider's frame, the weeks control's position and
    /// the body's origin are the same for every target, the long verdict included.
    func testTheHeaderKeepsItsHeightForEveryTarget() throws {
        let state = try XCTUnwrap(PlanCheckPreviews.state("compare-max-ultra", table: PlanCheckTestTable.load()))
        let vm = state.viewModel
        vm.setCompareRange(.twelve)
        for width: CGFloat in [360, 428, 580] {
            vm.setCompareTarget(nil)
            let w = mount(vm, width: width, height: 640)
            var seen: [String: [PlanCheckCompareSheetView.Part: CGRect]] = [:]
            for (name, choose) in targets {
                choose(vm)
                settle(w.window)
                seen[name] = w.placed.frames
                snapshot(w, "compare-header-\(Int(width))-\(name.replacingOccurrences(of: " ", with: "-"))")
            }
            let first = try XCTUnwrap(seen["current"])
            for part in [PlanCheckCompareSheetView.Part.slider, .ranges] {
                XCTAssertNotNil(first[part], "\(part) placed at \(width)")
            }
            for (name, frames) in seen {
                XCTAssertEqual(frames[.slider], first[.slider], "slider frame at \(width), \(name)")
                XCTAssertEqual(frames[.ranges]?.origin, first[.ranges]?.origin, "weeks control at \(width), \(name)")
                XCTAssertEqual(frames[.body]?.minY, first[.body]?.minY, "body origin at \(width), \(name)")
            }
            w.window.contentView = nil
        }
        // The case is a long verdict: Ultra over 12 weeks has several lines under Details.
        vm.setCompareTarget(.plan("claude-ultra"))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(vm.compareSheet).details.count, 2, "\(String(describing: vm.compareSheet?.details))")
    }

    /// A6: the slider is one platform view for the life of the sheet: changing the target, the
    /// range or the price row never replaces it. Uninterrupted dragging is Vladimir's look.
    func testTheSliderIsNeverRebuilt() throws {
        let state = try XCTUnwrap(PlanCheckPreviews.state("compare-max-ultra", table: PlanCheckTestTable.load()))
        let vm = state.viewModel
        for width: CGFloat in [360, 580] {
            vm.setCompareTarget(nil)
            let w = mount(vm, width: width, height: 640)
            let before = sliders(in: w.hosting)
            XCTAssertEqual(before.count, 1, "one slider at \(width)")
            for (name, choose) in targets + [("range 4", { $0.setCompareRange(.four) })] {
                choose(vm)
                settle(w.window)
                let now = sliders(in: w.hosting)
                XCTAssertEqual(now.count, 1, "\(name) at \(width)")
                XCTAssertTrue(now.first === before.first, "the slider was rebuilt for \(name) at \(width)")
            }
            w.window.contentView = nil
        }
    }

    /// The short sheet: the weeks control in the frame, the body with a visible height.
    func testTheRangeSelectorAndBodyStayVisibleInAShortSheet() throws {
        let state = try XCTUnwrap(PlanCheckPreviews.state("compare-max-ultra", table: PlanCheckTestTable.load()))
        state.viewModel.setCompareRange(.twelve)
        for width: CGFloat in [360, 428] {
            let height: CGFloat = 360
            let w = mount(state.viewModel, width: width, height: height)
            snapshot(w, "short-compare-ultra-12-\(Int(width))x\(Int(height))")
            let ranges = try XCTUnwrap(w.placed.frames[.ranges], "no selector at \(width)")
            XCTAssertLessThanOrEqual(ranges.maxY, height, "selector below the frame at \(width): \(ranges)")
            let body = try XCTUnwrap(w.placed.frames[.body], "no body at \(width)")
            let visible = min(body.maxY, height) - max(body.minY, 0)
            XCTAssertGreaterThanOrEqual(visible, 100, "body visible \(visible) pt at \(width)")
            w.window.contentView = nil
        }
    }
}
