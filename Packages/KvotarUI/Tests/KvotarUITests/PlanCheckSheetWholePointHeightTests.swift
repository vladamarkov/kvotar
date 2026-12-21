import XCTest
import SwiftUI
import AppKit
import KvotarCore
@testable import KvotarUI

/// Plan Check's sheets ask for their height in whole points, as the popover does
/// (`PopoverWholePointHeightTests`).
///
/// A sheet is sized to its content, and a window's frame is always whole points. At a fractional
/// height the sheet and its content would disagree by a fraction of a point, which is the
/// disagreement that, in the app window, made AppKit resize on every pass until it ended the app
/// (first seen with Xcode 27.3).
///
/// Each test hosts `PlanCheckSheet` in an `NSHostingController` that reports its size as the
/// preferred content size, in an offscreen window, light and dark, and lets SwiftUI finish its
/// layout passes. An offscreen window does not loop, so the tests check the cause: a fractional
/// height, and a window that cannot take it exactly.
@MainActor
final class PlanCheckSheetWholePointHeightTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    /// The height the hosting controller asks for after each layout pass, and the height of the
    /// window's content area after the last one.
    private func hostedHeights(_ vm: PlanCheckViewModel, dark: Bool,
                               passes: Int = 4) -> (asked: [CGFloat], window: CGFloat) {
        let hosting = NSHostingController(rootView: PlanCheckSheet(viewModel: vm))
        hosting.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled]
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.setContentSize(NSSize(width: 480, height: 480))
        var asked: [CGFloat] = []
        for _ in 0..<passes {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            asked.append(hosting.preferredContentSize.height)
        }
        let height = window.contentRect(forFrameRect: window.frame).height
        window.contentViewController = nil
        return (asked, height)
    }

    private func assertWholeAndSettled(_ vm: PlanCheckViewModel, _ label: String,
                                       file: StaticString = #filePath, line: UInt = #line) {
        for dark in [false, true] {
            let label = "\(label)\(dark ? ", dark" : "")"
            let (asked, window) = hostedHeights(vm, dark: dark)
            guard let settled = asked.last, settled > 0 else {
                return XCTFail("\(label): no height asked for, \(asked)", file: file, line: line)
            }
            XCTAssertEqual(settled, settled.rounded(), "\(label): asks for \(settled) pt",
                           file: file, line: line)
            XCTAssertEqual(window, settled, "\(label): the window takes exactly the height asked for",
                           file: file, line: line)
            XCTAssertEqual(asked.dropFirst(2).filter { $0 != settled }, [],
                           "\(label): the height stays put once settled, \(asked)",
                           file: file, line: line)
        }
    }

    private func state(_ picture: String) throws -> PlanCheckViewModel {
        try XCTUnwrap(PlanCheckPreviews.state(picture, table: PlanCheckTestTable.load()), picture).viewModel
    }

    /// Compare plans with a short and a long list of weeks, and with its other options open.
    func testCompareSheetsComeOutInWholePoints() throws {
        let short = try state("compare-max-ultra")
        short.setCompareRange(.four)
        XCTAssertEqual(short.sheet, .comparison)
        assertWholeAndSettled(short, "compare, 4 weeks")

        let long = try state("compare-max-ultra")
        long.setCompareRange(.twelve)
        assertWholeAndSettled(long, "compare, 12 weeks")

        assertWholeAndSettled(try state("compare"), "compare")
        assertWholeAndSettled(try state("compare-max"), "compare, a smaller plan")
    }

    /// The price form, empty and with the error under the field.
    func testPriceSheetsComeOutInWholePoints() async throws {
        let vm = try state("price")
        XCTAssertEqual(vm.sheet, .price)
        assertWholeAndSettled(vm, "price")

        vm.priceText = "not a price"
        await vm.useMyPrice()
        XCTAssertNotNil(vm.priceError, "the case needs the error")
        assertWholeAndSettled(vm, "price with an error")
    }

    /// The request with its message editor at one line and at many, with the amount open, the
    /// question before the message is replaced, and the changed state.
    func testRequestSheetsComeOutInWholePoints() throws {
        let one = try state("request")
        XCTAssertEqual(one.sheet, .request)
        one.editAsk("Hi")
        assertWholeAndSettled(one, "request, one line")

        let many = try state("request")
        many.editAsk((1...30).map { "Line \($0) of a long message about the limit." }.joined(separator: "\n"))
        assertWholeAndSettled(many, "request, many lines")

        assertWholeAndSettled(try state("request"), "request")
        assertWholeAndSettled(try state("request-amount"), "request with the amount")
        assertWholeAndSettled(try state("request-work-unticked"), "request with the work open")
        assertWholeAndSettled(try state("request-replace"), "request, replace asked")
        assertWholeAndSettled(try state("request-changed"), "request changed")
        assertWholeAndSettled(try state("request-gone"), "request gone")
    }
}
