import XCTest
import SwiftUI
import KvotarCore
@testable import KvotarUI

/// Ruling 26 f: the window's hover cards behave as the popover's. Resting on an element opens its
/// card after the popover's delay; sweeping past opens nothing; leaving ends it after the same
/// grace unless the pointer reached the card; keyboard focus shows it at once. Timings shrunk as
/// in the popover's and History's tests.
@MainActor
final class PlanCheckHoverCardTests: XCTestCase {

    private let clock = ManualClock()

    private func cards() -> PlanCheckHoverCards {
        let cards = PlanCheckHoverCards()
        cards.hoverPeekDelay = .milliseconds(20)
        cards.hoverGraceLeave = .milliseconds(20)
        cards.hoverClock = clock
        return cards
    }

    private func settle(_ ms: Int = 60) async { await clock.advance(ms) }

    func testTheWindowUsesThePopoversTimings() {
        let cards = PlanCheckHoverCards()
        XCTAssertEqual(cards.hoverPeekDelay, ExplanationTiming.peekDelay)
        XCTAssertEqual(cards.hoverGraceLeave, ExplanationTiming.graceLeave)
    }

    func testRestingOpensTheCardAfterTheDelay() async {
        let c = cards()
        c.hover("not-now", hovering: true)
        XCTAssertNil(c.active, "nothing at rest")
        await settle()
        XCTAssertEqual(c.active, "not-now")
    }

    func testSweepingPastOpensNothing() async {
        let c = cards()
        for id in ["a", "b", "c"] {
            c.hover(id, hovering: true)
            c.hover(id, hovering: false)
        }
        await settle()
        XCTAssertNil(c.active)
    }

    func testLeavingEndsTheCardUnlessThePointerReachedIt() async {
        let c = cards()
        c.hover("compare", hovering: true)
        await settle()
        c.hover("compare", hovering: false)
        c.cardHover(true)
        await settle()
        XCTAssertEqual(c.active, "compare", "kept while the card is read")
        c.cardHover(false)
        await settle()
        XCTAssertNil(c.active)
    }

    func testKeyboardFocusShowsTheCardAtOnce() {
        let c = cards()
        c.focus("payer-help", focused: true)
        XCTAssertEqual(c.active, "payer-help", "no delay for the keyboard")
        c.focus("payer-help", focused: false)
        XCTAssertNil(c.active)
    }

    /// An info button pressed shows its card at once; pressed again, it goes.
    func testPressingAnInfoButtonTogglesItsCard() {
        let c = cards()
        c.toggle("payer-help")
        XCTAssertEqual(c.active, "payer-help")
        c.toggle("payer-help")
        XCTAssertNil(c.active)
    }

    /// Every card's words come from the display model, say something, and use no polling word.
    func testEveryCardIsInTheDisplayModel() throws {
        let table = try PlanCheckTestTable.load()
        XCTAssertEqual(PlanCheckDisplay.Cards.hideSuggestion,
                       "Hides this suggestion for 30 days, or until Kvotar’s conclusion changes.")
        var texts = [PlanCheckDisplay.Cards.hideSuggestion, PlanCheckDisplay.Cards.comparePlans,
                     PlanCheckDisplay.Cards.writeToAdmin, PlanCheckDisplay.Cards.assumed]
        var kinds = Set<String>()
        for name in PlanCheckFixtures.names {
            guard let f = PlanCheckFixtures.fixture(name, table: table) else { continue }
            let p = f.panel
            texts.append(PlanCheckDisplay.Cards.help(p.identity.payerChoice.help))
            for item in p.legend {
                texts.append(item.card)
                kinds.insert("\(item.kind)")
            }
            for bar in p.limits.flatMap({ $0.bars + [$0.open].compactMap { $0 } }) where bar.short.hasSuffix("*") {
                XCTAssertEqual(bar.card, p.limitsNote, name)
            }
        }
        XCTAssertEqual(kinds, ["earlier", "ranOut", "atLeast"], "every key item has a card")
        for text in texts {
            XCTAssertFalse(text.isEmpty)
            XCTAssertNil(UserCopyRules.pollingWord(in: text), text)
        }
        XCTAssertEqual(PlanCheckPanel.LegendItem(kind: .earlier, text: "Earlier reading").card,
                       "A reading Kvotar found from before it began recording this account, drawn lighter.")
        XCTAssertEqual(PlanCheckPanel.LegendItem(kind: .ranOut, text: "Counted run-out").card,
                       "The limit reached 100% that week, and it counts toward how often it ran out.")
        XCTAssertEqual(PlanCheckPanel.LegendItem(kind: .atLeast, text: "").card,
                       "Use is counted before and after a reset, so the week needed at least this much of one allowance.")
        XCTAssertEqual(PlanCheckDisplay.Cards.comparePlans,
                       "See how your recent weeks would fit other plans or a share of today’s allowance, with prices where Kvotar knows them.")
        XCTAssertEqual(PlanCheckDisplay.Cards.writeToAdmin,
                       "Opens a message you can edit, with the readings you choose to include. Kvotar sends nothing.")
        XCTAssertEqual(PlanCheckDisplay.Cards.assumed,
                       "Kvotar guessed who pays from your plan’s name. Choose I pay or My company to say.")
    }
}

/// The static explanations take keyboard focus (review-c9 must fix 5): stepping through the
/// window's key views reaches `Assumed from plan` and each entry of the bars key, and each shows
/// its card. Hosted in a real window and stepped with `selectNextKeyView`, never `cards.focus`.
@MainActor
final class PlanCheckCardFocusTests: XCTestCase {

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    func testTabReachesTheStaticExplanations() throws {
        let cards = PlanCheckHoverCards()
        let legend: [PlanCheckPanel.LegendItem] = [.init(kind: .ranOut, text: "Counted run-out"),
                                                   .init(kind: .earlier, text: "Earlier reading"),
                                                   .init(kind: .atLeast, text: "≥ At least")]
        let root = VStack(alignment: .leading, spacing: 12) {
            PlanCheckPayerControl(choice: PlanCheckDisplay.payerChoice(.developer, told: false), enabled: true) { _ in }
            PlanCheckLegend(items: legend)
        }
        .padding(20)
        .frame(width: 640, height: 300)
        .environmentObject(cards)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 300)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.orderOut(nil); window.contentView = nil }
        window.makeKeyAndOrderFront(nil)
        spin(0.2)
        var seen: Set<String> = []
        for _ in 0..<16 {
            window.selectNextKeyView(nil)
            spin(0.05)
            if let active = cards.active { seen.insert(active) }
        }
        for id in ["assumed", "key-ranOut", "key-earlier", "key-atLeast"] {
            XCTAssertTrue(seen.contains(id), "\(id) not reached: \(seen.sorted())")
        }
    }
}
