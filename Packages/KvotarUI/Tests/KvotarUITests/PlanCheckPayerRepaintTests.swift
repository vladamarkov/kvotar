import XCTest
import SwiftUI
import KvotarCore
@testable import KvotarUI

/// Ruling 26 d, measured: a Who pays click repaints the window with the other payer's suggestion
/// in the click's own turn, from the panel the last read worked out, with the save still
/// waiting. The time from the click to the drawn pixels is printed (`PLAN-CHECK-REPAINT`); a
/// Debug build of the tests is what `make test` runs.
@MainActor
final class PlanCheckPayerRepaintTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    /// The run loop, from synchronous code: once (`0`), or for a while to let the first draw land.
    private func spin(_ seconds: TimeInterval) {
        if seconds == 0 { RunLoop.main.run(mode: .default, before: Date()) }
        else { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    }

    /// Draws the view into a bitmap: the repaint.
    private func draw(_ hosting: NSView) throws -> NSBitmapImageRep {
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        return rep
    }

    private func pixels(_ rep: NSBitmapImageRep) throws -> Data {
        try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func testAPayerClickRepaintsAtOnce() async throws {
        let table = try PlanCheckTestTable.load()
        let company = try XCTUnwrap(PlanCheckFixtures.fixture("fits", table: table, choices: [.payer(.company)]))
        let mine = try XCTUnwrap(PlanCheckFixtures.fixture("fits", table: table))
        let gate = ManualLoads()
        gate.saveHolds = true
        let vm = PlanCheckViewModel(
            tools: [.claude], selected: .claude,
            load: { _, _ in .panels(company.panel, byPayer: [.developer: mine.panel]) },
            save: { _, account, choice in try await gate.save(choice, account: account) },
            copy: { _ in true }, clock: .fixed(company.context.now))
        vm.accountChanged(.claude, to: AccountKey(rawValue: "claude:synthetic-repaint"))
        await vm.idle(.claude)
        XCTAssertEqual(vm.panel?.advice, company.panel.advice)

        let root = PlanCheckView(viewModel: vm, presentsSheets: false).frame(width: 640, height: 900)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 900)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        defer { window.contentView = nil }
        window.layoutIfNeeded()
        spin(0.2)
        let before = try pixels(try draw(hosting))

        var times: [Double] = []
        for payer in [PlanTable.Payer.developer, .company, .developer] {
            let start = ContinuousClock.now
            vm.clickPayer(payer)
            // One pass of the run loop: the update SwiftUI schedules for the change, then layout
            // and drawing. No save and no read has finished.
            spin(0)
            hosting.layoutSubtreeIfNeeded()
            let rep = try draw(hosting)
            let elapsed = start.duration(to: .now)
            let drawn = try pixels(rep)
            times.append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000)
            XCTAssertEqual(vm.panel?.advice, payer == .developer ? mine.panel.advice : company.panel.advice)
            if payer == .developer { XCTAssertNotEqual(drawn, before, "the repaint shows the other suggestion") }
        }
        XCTAssertTrue(gate.saved.isEmpty, "measured with the first save still waiting")
        let worst = times.max() ?? 0
        print("PLAN-CHECK-REPAINT ms=\(times.map { String(format: "%.1f", $0) }.joined(separator: ","))")
        XCTAssertLessThan(worst, 300, "a click repaints well within 0.3 s, even in Debug")
        gate.saveHolds = false
        gate.releaseSave()
    }
}
