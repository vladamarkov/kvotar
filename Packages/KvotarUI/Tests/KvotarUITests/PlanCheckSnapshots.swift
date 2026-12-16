import XCTest
import SwiftUI
import KvotarCore
@testable import KvotarUI

/// Every Plan check state drawn through a real offscreen `NSHostingView`, light and dark. Always
/// drawn in memory, so it proves each state draws; with `KVOTAR_SNAPSHOT_DIR` set it also writes
/// the pictures. Whether a state fits is checked by eye, and by the layout test at 460 and 340 pt.
@MainActor
final class PlanCheckSnapshots: XCTestCase {

    private var outDir: String? { ProcessInfo.processInfo.environment["KVOTAR_SNAPSHOT_DIR"] }
    static let narrow = ["five-hour-you-pay", "weekly-company-blocked", "request-amount"]

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private func hosting(_ picture: String, width: CGFloat, height: CGFloat,
                         dark: Bool) throws -> (NSHostingView<AnyView>, NSWindow) {
        let state = try XCTUnwrap(PlanCheckPreviews.state(picture, table: PlanCheckTestTable.load()), picture)
        let root = AnyView(PlanCheckPreviews.view(state).frame(width: width, height: height, alignment: .topLeading))
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        return (hosting, window)
    }

    private func draw(_ picture: String, width: CGFloat = 640, height: CGFloat = 660, dark: Bool,
                      name: String) throws {
        let (hosting, window) = try hosting(picture, width: width, height: height, dark: dark)
        defer { window.contentView = nil }
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds), name)
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]), name)
        XCTAssertGreaterThan(png.count, 1_000, name)
        if let outDir {
            try png.write(to: URL(fileURLWithPath: outDir).appendingPathComponent("\(name).png"))
        }
    }

    func testEveryStateDraws() throws {
        for picture in PlanCheckPreviews.pictures {
            for dark in [false, true] {
                try draw(picture, dark: dark, name: "\(picture)-\(dark ? "dark" : "light")")
            }
        }
        for picture in Self.narrow {
            for dark in [false, true] {
                try draw(picture, width: 460, dark: dark, name: "narrow-\(picture)-\(dark ? "dark" : "light")")
            }
        }
    }

    /// The panel's needed height at a narrow width stays within reach: nothing is clipped
    /// sideways, and the content only grows downward, where the window scrolls.
    func testTheLayoutFitsNarrowWidths() throws {
        for picture in ["five-hour-you-pay", "weekly-company-blocked", "monthly-company", "room-to-spare"] {
            let state = try XCTUnwrap(PlanCheckPreviews.state(picture, table: PlanCheckTestTable.load()))
            for width: CGFloat in [460, 340] {
                let view = NSHostingView(rootView: PlanCheckPanelView(
                    panel: try XCTUnwrap(state.viewModel.panel), current: true, keptNote: nil,
                    viewModel: state.viewModel, whyOpen: .constant(true), questionOpen: .constant(true),
                    showAllStops: .constant(false))
                    .frame(width: width - 48))
                let needed = view.fittingSize
                XCTAssertLessThanOrEqual(needed.width, width - 48 + 0.5, "\(picture) at \(width)")
                XCTAssertGreaterThan(needed.height, 0, "\(picture) at \(width)")
                XCTAssertLessThan(needed.height, 2_400, "\(picture) at \(width)")
            }
        }
    }
}
