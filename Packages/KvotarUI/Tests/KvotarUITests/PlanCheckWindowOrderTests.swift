import XCTest
import SwiftUI
import KvotarCore
@testable import KvotarUI

/// Rulings 27 b, 28 f and 28 g: the pictures' headings, the Overview's details, and the popover's
/// `Plan Check ›`.
@MainActor
final class PlanCheckWindowOrderTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private func state(_ picture: String) throws -> PlanCheckPreviews.State {
        try XCTUnwrap(PlanCheckPreviews.state(picture, table: PlanCheckTestTable.load()), picture)
    }

    /// One picture per heading kind, each showing the heading it is named for.
    func testEachHeadingKindHasAPicture() throws {
        let expected = ["rec-keep": "Keep Plus", "rec-keep-for-now": "Keep Max for now",
                        "rec-upgrade": "Consider upgrading", "rec-downgrade": "Consider downgrading",
                        "rec-credits": "Consider buying extra credits",
                        "rec-ask-seat": "Consider asking for a larger seat",
                        "rec-ask-limit": "Consider asking for a higher limit"]
        for (picture, heading) in expected {
            XCTAssertEqual(try state(picture).viewModel.panel?.recommendation.heading, heading, picture)
        }
        let followUp = try XCTUnwrap(try state("follow-up-open").viewModel.panel?.question.followUp)
        XCTAssertEqual(followUp.chosen, [.switchedModels, .postponedWork])
    }

    /// The Overview's details are titled as ruled; the picture of them shows them open.
    func testTheDetailsTitle() throws {
        XCTAssertTrue(try state("overview-details").viewModel.detailsOpen)
        XCTAssertEqual(PlanCheckDisplay.Overview.details, "Who pays and cost details")
    }

    /// Closed by the user, the details stay closed while the window lives: through a tab and back,
    /// the button's first page, a payer click and a new read.
    func testClosedDetailsStayClosed() async throws {
        let vm = try state("overview").viewModel
        vm.detailsOpen = false
        vm.select(.codex)
        vm.showOverview()
        vm.openFirstPage()
        if let card = vm.overview.cards.first(where: { $0.payer != nil }) { vm.clickPayer(.company, for: card.tool) }
        vm.accountChanged(.claude, to: AccountKey(rawValue: "claude:synthetic-other"))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(vm.detailsOpen)
    }

    /// A payer click inside the open disclosure repaints the card's price and the total in the
    /// same frame (ruling 26 d), before any save.
    func testAPayerClickInTheDetailsRepaintsAtOnce() throws {
        let vm = try state("overview-details").viewModel
        let root = PlanCheckView(viewModel: vm, presentsSheets: false).frame(width: 640, height: 900)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 900)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        defer { window.contentView = nil }
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        func drawn() throws -> Data {
            hosting.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        }
        let before = try drawn()
        let total = vm.overview.total
        vm.clickPayer(.company, for: .claude)
        RunLoop.main.run(until: Date())
        XCTAssertEqual(vm.overview.cards[0].price, PlanCheckDisplay.Overview.companyPaid)
        XCTAssertNotEqual(vm.overview.total, total)
        XCTAssertNotEqual(try drawn(), before, "the price and the total repaint")
    }

    /// The popover's button and the strings it is built from; the footer keeps History alone.
    func testThePopoverButton() {
        XCTAssertEqual(PlanCheckDisplay.popoverButton, "Plan Check ›")
        XCTAssertEqual(PlanCheckDisplay.popoverButtonSpoken, "Open Plan Check")
    }
}
