import XCTest
import SwiftUI
import KvotarCore
@testable import KvotarUI

/// Review c6-2, Must 4: Compare plans in a short sheet. With the Ultra qualifications over 12
/// weeks, the range selector stays in the frame and the scrolling body keeps a visible height;
/// the verdict and its qualifications move into the scroll area together when space runs out.
/// Drawn in a real offscreen window; the view reports where it placed the two parts.
@MainActor
final class PlanCheckCompareFitTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    @MainActor final class Placed { var frames: [PlanCheckCompareSheetView.Part: CGRect] = [:] }

    private func place(_ sheet: PlanCheckCompareSheet, _ vm: PlanCheckViewModel, width: CGFloat,
                       height: CGFloat) -> [PlanCheckCompareSheetView.Part: CGRect] {
        let placed = Placed()
        let view = PlanCheckCompareSheetView(sheet: sheet, options: vm.panel?.comparison, viewModel: vm,
                                             placed: { part, frame in placed.frames[part] = frame })
            .frame(width: width, height: height, alignment: .topLeading)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        // With KVOTAR_SNAPSHOT_DIR set, the short sheet is also written as a picture.
        if let dir = ProcessInfo.processInfo.environment["KVOTAR_SNAPSHOT_DIR"],
           let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("short-compare-ultra-12-\(Int(width))x\(Int(height)).png"))
        }
        window.contentView = nil
        return placed.frames
    }

    func testTheRangeSelectorAndBodyStayVisibleInAShortSheet() throws {
        let state = try XCTUnwrap(PlanCheckPreviews.state("compare-max-ultra", table: PlanCheckTestTable.load()))
        state.viewModel.setCompareRange(.twelve)
        let sheet = try XCTUnwrap(state.viewModel.compareSheet)
        XCTAssertGreaterThanOrEqual(sheet.pinned.count, 3, "the case needs several qualifications: \(sheet.pinned)")
        for width: CGFloat in [360, 428] {
            let height: CGFloat = 360
            let frames = place(sheet, state.viewModel, width: width, height: height)
            let ranges = try XCTUnwrap(frames[.ranges], "no selector at \(width)")
            XCTAssertLessThanOrEqual(ranges.maxY, height, "selector below the frame at \(width): \(ranges)")
            let body = try XCTUnwrap(frames[.body], "no body at \(width)")
            let visible = min(body.maxY, height) - max(body.minY, 0)
            XCTAssertGreaterThanOrEqual(visible, 100, "body visible \(visible) pt at \(width)")
        }
        // A tall sheet keeps the verdict pinned above the body, as before.
        let tall = place(sheet, state.viewModel, width: 580, height: 900)
        let ranges = try XCTUnwrap(tall[.ranges]), body = try XCTUnwrap(tall[.body])
        XCTAssertLessThan(ranges.maxY, body.minY)
    }
}
