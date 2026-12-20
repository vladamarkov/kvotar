import XCTest
import SwiftUI
import AppKit
import KvotarCore
@testable import KvotarUI

/// Ruling 33: the line under the answers says how the answer held is used, the follow-up says what
/// counts as lost work, the footnote says where answers stay; `Hide this suggestion` only under a
/// `Consider …` heading; no `‹ Overview` link in a tab; the Overview's details start closed unless a
/// payer is a guess.
@MainActor
final class PlanCheckQuestionBoxTests: XCTestCase {

    typealias F = PlanCheckFixtures

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private func fixture(_ name: String, _ choices: [PlanCheckChoice] = []) throws -> F.Fixture {
        try XCTUnwrap(F.fixture(name, table: try PlanCheckTestTable.load(), choices: choices), name)
    }

    // MARK: The lines (33 a–d, h)

    private static let personal: [WorkAnswer?: String] = [
        nil: "Your answer changes what Kvotar recommends.",
        .never: "Kvotar won’t suggest paying more. It may suggest a smaller plan if your usage fits one.",
        .once: "Once isn’t enough to suggest a larger plan.",
        .aFewTimes: "Kvotar suggests a larger plan only if you postponed work or used less AI.",
        .often: "Kvotar suggests upgrading when a limit keeps running out.",
        .notSure: "Kvotar goes by your readings alone.",
    ]
    private static let company: [WorkAnswer?: String] = [
        nil: "Your answer changes what Kvotar recommends.",
        .never: "Kvotar won’t suggest asking for more.",
        .once: "Once isn’t enough to suggest asking for more.",
        .aFewTimes: "Kvotar suggests asking for more only if you postponed work or used less AI.",
        .often: "Kvotar suggests asking for more when a limit keeps running out.",
        .notSure: "Kvotar goes by your readings alone.",
    ]

    /// Every answer, both payers: the line under the answers, the follow-up's line only where the
    /// follow-up is asked, and the footnote with the clear hint only once an answer holds.
    func testTheLineForEveryAnswerAndPayer() throws {
        for (payer, lines) in [(PlanTable.Payer.developer, Self.personal), (.company, Self.company)] {
            for answer in [nil] + WorkAnswer.allCases.map(Optional.some) {
                let label = "\(payer) \(String(describing: answer))"
                let f = try fixture("five-hour-you-pay", [.payer(payer)] + (answer.map { [.answer($0)] } ?? []))
                XCTAssertEqual(f.result.answer, answer, label)
                XCTAssertEqual(f.result.payer.value, payer, label)
                let q = f.panel.question
                XCTAssertEqual(q.effect, lines[answer], label)
                if answer?.asksHowAdjusted == true {
                    XCTAssertEqual(q.followUp?.rule,
                                   "Postponed work and used less AI count as lost work. The others mean you got through.", label)
                } else {
                    XCTAssertNil(q.followUp, label)
                }
                XCTAssertEqual(PlanCheckDisplay.questionFootnote(q),
                               answer == nil ? "Your answers stay on this Mac."
                                   : "Select again to clear. Your answers stay on this Mac.", label)
            }
        }
    }

    /// An assumed company payer reads the company lines: the payer the rule goes by.
    func testAnAssumedCompanyPayerReadsTheCompanyLines() throws {
        let f = try fixture("company-paid", [.answer(.once)])
        XCTAssertEqual(f.result.payer.value, .company)
        XCTAssertEqual(f.panel.question.effect, Self.company[.once])
    }

    /// The footnote says nothing about a message or a diagnostics file, anywhere in the box.
    func testTheFootnoteNamesNoOtherWayOut() throws {
        for answer in [nil] + WorkAnswer.allCases.map(Optional.some) {
            let q = try fixture("max", answer.map { [.answer($0)] } ?? []).panel.question
            for text in [q.footnote, q.effect, PlanCheckDisplay.questionFootnote(q), q.followUp?.rule ?? ""] {
                XCTAssertFalse(text.contains("message") || text.contains("diagnostics") || text.contains("leaves"), text)
            }
        }
    }

    // MARK: Hide this suggestion (33 e)

    /// Every heading × payer says whether the link is offered: under every `Consider …` heading,
    /// never under Keep or Keep for now, never on an expired result.
    func testTheLinkOnlyUnderConsider() throws {
        let table = try PlanCheckTestTable.load()
        /// One case's panel and rule, worked out on any core; asserted in order below.
        struct Case: Sendable {
            let label: String
            let offered: Bool
            let change: Bool
            let consider: Bool
            let offeredExpired: Bool
            let kind: String
        }
        let cases = Concurrently.map(F.names + ["credits-spend", "company-paid", "compare-max", "max"]) { name -> [Case] in
            var cases: [Case] = []
            for payer in [nil, PlanTable.Payer.developer, .company] {
                for answer in [nil] + WorkAnswer.allCases.map(Optional.some) {
                    let choices = (payer.map { [PlanCheckChoice.payer($0)] } ?? []) + (answer.map { [.answer($0)] } ?? [])
                    guard let f = F.fixture(name, table: table, choices: choices) else { continue }
                    let panel = f.panel
                    guard !panel.recommendation.setAside else { continue }
                    let rec = f.result.recommendation(table: f.context.table, identified: f.context.identified)
                    cases.append(Case(
                        label: "\(name) \(String(describing: payer)) \(String(describing: answer)): \(panel.recommendation.heading)",
                        offered: panel.hideOffered(current: true), change: rec.heading.isChange,
                        consider: panel.recommendation.heading.hasPrefix("Consider"),
                        offeredExpired: panel.hideOffered(current: false),
                        kind: "\(rec.heading) \(f.result.payer.value == .company ? "company" : "personal")"))
                }
            }
            return cases
        }.flatMap { $0 }
        var seen: [String: Set<Bool>] = [:]
        for c in cases {
            XCTAssertEqual(c.offered, c.change, c.label)
            XCTAssertEqual(c.offered, c.consider, c.label)
            XCTAssertFalse(c.offeredExpired, c.label)
            seen[c.kind, default: []].insert(c.offered)
        }
        let expected: [String: Set<Bool>] = [
            "keep personal": [false], "keep company": [false],
            "keepForNow personal": [false], "keepForNow company": [false],
            "upgrade personal": [true], "downgrade personal": [true], "buyCredits personal": [true],
            "askLargerSeat company": [true], "askHigherLimit company": [true],
        ]
        XCTAssertEqual(seen, expected)
    }

    /// The view model hides only where the link is offered: under Keep, nothing is saved.
    func testHidingUnderKeepDoesNothing() async throws {
        let keep = try fixture("fits", [.answer(.never)]).panel
        XCTAssertFalse(keep.hideOffered(current: true), keep.recommendation.heading)
        let consider = try fixture("max", [.answer(.often)]).panel
        XCTAssertTrue(consider.hideOffered(current: true), consider.recommendation.heading)
        for (panel, saves) in [(keep, 0), (consider, 1)] {
            let saved = Saved()
            let vm = PlanCheckViewModel(tools: [panel.tool], load: { _, _ in .panel(panel) },
                                        save: { _, _, choice in await saved.add(choice) }, copy: { _ in true })
            vm.seed(panel.tool, account: AccountKey(rawValue: "\(panel.tool.rawValue):synthetic-hide"),
                    content: .available(panel))
            await vm.notNow()
            await vm.idle(panel.tool)
            let count = await saved.count
            XCTAssertEqual(count, saves, panel.recommendation.heading)
        }
    }

    actor Saved {
        var choices: [PlanCheckChoice] = []
        func add(_ c: PlanCheckChoice) { choices.append(c) }
        var count: Int { choices.count }
    }

    /// The link's words, its hover hint and the set-aside notice.
    func testTheWords() {
        XCTAssertEqual(PlanCheckDisplay.hideSuggestion, "Hide this suggestion")
        XCTAssertEqual(PlanCheckDisplay.Cards.hideSuggestion,
                       "Hides this suggestion for 30 days, or until Kvotar’s conclusion changes.")
        XCTAssertEqual(PlanCheckDisplay.setAside, "Suggestion hidden.")
    }

    /// Hidden: the notice with its Undo, and the request's link where there is one.
    func testHiddenReadsSuggestionHidden() throws {
        let first = try fixture("max", [.answer(.often)])
        let hidden = try fixture("max", [.answer(.often), .notNow(conclusion: first.panel.conclusionKey,
                                                                  stopRunID: first.panel.stopRunID)])
        XCTAssertEqual(hidden.panel.advice, .setAside(notice: "Suggestion hidden.", undo: "Undo", link: nil))
        XCTAssertFalse(hidden.panel.hideOffered(current: true))
    }

    /// Tab reaches the link without Full Keyboard Access; Return and Space hide.
    func testTheLinkByKeyboard() throws {
        for key in [(code: UInt16(36), chars: "\r"), (code: UInt16(49), chars: " ")] {
            var hidden = 0
            let link = PlanCheckHideLink { hidden += 1 }.padding(8).environmentObject(PlanCheckHoverCards())
            try TestEvents.opening()
            let hosting = NSHostingView(rootView: link)
            hosting.frame = NSRect(x: 0, y: 0, width: 240, height: 40)
            let window = NSWindow(contentRect: hosting.frame.offsetBy(dx: -20_000, dy: -20_000),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = hosting
            defer { window.orderOut(nil); window.contentView = nil }
            _ = NSApplication.shared
            window.orderFrontRegardless()
            window.makeKey()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            try TestEvents.press(key.code, key.chars, in: window)
            XCTAssertEqual(hidden, 0, "no focus before Tab")
            try TestEvents.tab(window)
            XCTAssertEqual(hidden, 0, "Tab only moves focus")
            try TestEvents.press(key.code, key.chars, in: window)
            XCTAssertEqual(hidden, 1, "key \(key.code)")
        }
    }

    /// The window opens with nothing on the link: no focus, so no ring and no card, and Space
    /// hides nothing. Tab reaches it, its card shows, and Return hides. Under each `Consider …`
    /// kind that offers the link.
    func testTheWindowOpensWithoutFocusOnTheLink() async throws {
        for picture in ["rec-upgrade", "rec-downgrade", "rec-credits", "rec-ask-limit"] {
            let shown = try XCTUnwrap(PlanCheckPreviews.state(picture, table: try PlanCheckTestTable.load()),
                                      picture).viewModel
            let panel = try XCTUnwrap(shown.panel, picture)
            XCTAssertTrue(panel.hideOffered(current: true), picture)
            let tool = shown.selected
            let saved = Saved()
            let vm = PlanCheckViewModel(tools: [tool], selected: tool, load: { _, _ in .panel(panel) },
                                        save: { _, _, choice in await saved.add(choice) }, copy: { _ in true },
                                        clock: .fixed(PlanCheckFixtures.base + PlanCheckFixtures.end))
            vm.accountChanged(tool, to: AccountKey(rawValue: "\(tool.rawValue):synthetic-focus"))
            await vm.idle(tool)
            XCTAssertEqual(vm.panel?.hideOffered(current: true), true, picture)
            let cards = PlanCheckHoverCards()
            try TestEvents.opening()
            let hosting = NSHostingView(rootView: PlanCheckView(viewModel: vm, presentsSheets: false, cards: cards)
                .frame(width: 640, height: 900))
            hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 900)
            let window = NSWindow(contentRect: hosting.frame.offsetBy(dx: -20_000, dy: -20_000),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = hosting
            defer { window.orderOut(nil); window.contentView = nil }
            window.orderFrontRegardless()
            window.makeKey()
            TestEvents.wait(0.4)
            XCTAssertNotEqual(cards.active, "hide-suggestion", "\(picture): on open")
            try TestEvents.space(window)
            await vm.idle(tool)
            let afterSpace = await saved.count
            XCTAssertEqual(afterSpace, 0, "\(picture): Space on open hides nothing")
            var tabs = 0
            while cards.active != "hide-suggestion", tabs < 12 {
                try TestEvents.tab(window)
                tabs += 1
            }
            XCTAssertEqual(cards.active, "hide-suggestion", "\(picture): Tab reaches the link")
            try TestEvents.returnKey(window)
            for _ in 0..<50 { await Task.yield() }
            await vm.idle(tool)
            let choices = await saved.choices
            XCTAssertEqual(choices.count, 1, "\(picture): Return hides")
            if case .notNow? = choices.first {} else { XCTFail("\(picture): \(choices)") }
        }
    }

    // MARK: No ‹ Overview in a tab (33 f)

    /// With two tools the header offers the Overview from every tab, enabled; the tab draws no
    /// link of its own, and starts with the plan and the account.
    func testTheHeaderLeadsBackToTheOverview() throws {
        let vm = try XCTUnwrap(PlanCheckPreviews.state("overview", table: try PlanCheckTestTable.load())).viewModel
        for tool in [Tool.claude, .codex] {
            vm.select(tool)
            XCTAssertFalse(vm.showsOverview)
            XCTAssertEqual(vm.pages.first, .overview, "the header's first tab")
            XCTAssertGreaterThan(vm.pages.count, 1, "the header's tabs are enabled")
            vm.showOverview()
            XCTAssertTrue(vm.showsOverview)
        }
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/KvotarUI/Views/PlanCheck/PlanCheckView.swift"), encoding: .utf8)
        XCTAssertFalse(source.contains("‹ Overview\"") || source.contains("Overview.back"))
    }

    // MARK: Who pays and cost details (33 g)

    private func window(_ claude: PlanCheckPanel, _ codex: PlanCheckPanel) -> PlanCheckViewModel {
        PlanCheckViewModel(tools: [.claude, .codex], load: { tool, _ in .panel(tool == .claude ? claude : codex) },
                           save: { _, _, _ in }, copy: { _ in true })
    }

    private func open(_ vm: PlanCheckViewModel) async {
        vm.accountChanged(.claude, to: AccountKey(rawValue: "claude:synthetic-details"))
        vm.accountChanged(.codex, to: AccountKey(rawValue: "codex:synthetic-details"))
        vm.windowOpened()
        await vm.idle(.claude)
        await vm.idle(.codex)
    }

    private func panels(assumed: Bool) throws -> (PlanCheckPanel, PlanCheckPanel) {
        let told: [PlanCheckChoice] = [.payer(.developer)]
        let claude = try fixture("max", told).panel
        let codex = try fixture("fits", assumed ? [] : told).panel
        XCTAssertEqual(claude.tool, .claude)
        XCTAssertEqual(codex.tool, .codex)
        XCTAssertNil(claude.identity.payerChoice.assumed)
        XCTAssertEqual(codex.identity.payerChoice.assumed != nil, assumed)
        return (claude, codex)
    }

    /// Every payer told: closed. Decided when the reads arrive, not before: closed while loading.
    func testClosedWhenEveryPayerIsTold() async throws {
        let (claude, codex) = try panels(assumed: false)
        let vm = window(claude, codex)
        XCTAssertFalse(vm.detailsOpen)
        await open(vm)
        XCTAssertFalse(vm.detailsOpen)
    }

    /// One payer a guess: open, though the window opened before the read arrived.
    func testOpenWhileAPayerIsAGuess() async throws {
        let (claude, codex) = try panels(assumed: true)
        let vm = window(claude, codex)
        vm.windowOpened()
        XCTAssertFalse(vm.detailsOpen, "nothing read yet")
        vm.accountChanged(.claude, to: AccountKey(rawValue: "claude:synthetic-details"))
        await vm.idle(.claude)
        XCTAssertFalse(vm.detailsOpen, "decided when every first panel is known")
        vm.accountChanged(.codex, to: AccountKey(rawValue: "codex:synthetic-details"))
        await vm.idle(.codex)
        XCTAssertTrue(vm.detailsOpen)
    }

    /// The payer told afterwards closes nothing; the user's own close and open hold.
    func testTheUsersChoiceWins() async throws {
        let (claude, codex) = try panels(assumed: true)
        let vm = window(claude, codex)
        await open(vm)
        XCTAssertTrue(vm.detailsOpen)
        vm.clickPayer(.developer, for: .codex)
        XCTAssertNil(vm.overview.cards.first { $0.tool == .codex }?.payer?.assumed)
        XCTAssertTrue(vm.detailsOpen, "a guess that ends closes nothing")
        vm.detailsOpen = false
        vm.select(.claude)
        vm.showOverview()
        XCTAssertFalse(vm.detailsOpen)

        let (c2, x2) = try panels(assumed: false)
        let other = window(c2, x2)
        await open(other)
        XCTAssertFalse(other.detailsOpen)
        other.detailsOpen = true
        other.accountChanged(.codex, to: AccountKey(rawValue: "codex:synthetic-other"))
        await other.idle(.codex)
        XCTAssertTrue(other.detailsOpen, "opened by the user, it stays open")
    }

    /// The panels each read returns, changed between reads.
    private final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var claude: PlanCheckPanel
        private var codex: PlanCheckPanel
        init(_ claude: PlanCheckPanel, _ codex: PlanCheckPanel) { (self.claude, self.codex) = (claude, codex) }
        func set(codex: PlanCheckPanel) { lock.withLock { self.codex = codex } }
        func panel(_ tool: Tool) -> PlanCheckPanel { lock.withLock { tool == .claude ? claude : codex } }
    }

    private func window(_ reads: Reads) -> PlanCheckViewModel {
        PlanCheckViewModel(tools: [.claude, .codex], load: { tool, _ in .panel(reads.panel(tool)) },
                           save: { _, _, _ in }, copy: { _ in true })
    }

    /// The app's startup: both tools read before their accounts are restored, each saying it has
    /// no readings yet; then the accounts arrive, the user opens Claude's tab, the window reads,
    /// and the Overview is selected.
    private func startUp(_ vm: PlanCheckViewModel) async {
        vm.accountChanged(.claude, to: nil)
        vm.accountChanged(.codex, to: nil)
        await vm.idle(.claude)
        await vm.idle(.codex)
        vm.accountChanged(.claude, to: AccountKey(rawValue: "claude:synthetic-details"))
        vm.accountChanged(.codex, to: AccountKey(rawValue: "codex:synthetic-details"))
        vm.select(.claude)
        vm.windowOpened()
        await vm.idle(.claude)
        await vm.idle(.codex)
        vm.showOverview()
    }

    /// The placeholders before the accounts are restored decide nothing: the guessed payer shown
    /// when the Overview first appears opens the details.
    func testFirstOverviewAfterAccountRestore() async throws {
        let (claude, codex) = try panels(assumed: true)
        let vm = window(Reads(claude, codex))
        await startUp(vm)
        XCTAssertTrue(vm.showsOverview)
        XCTAssertNotNil(vm.overview.cards.first { $0.tool == .codex }?.payer?.assumed)
        XCTAssertTrue(vm.detailsOpen)
    }

    /// The same startup with every payer told: closed.
    func testFirstOverviewAfterAccountRestoreAllTold() async throws {
        let (claude, codex) = try panels(assumed: false)
        let vm = window(Reads(claude, codex))
        await startUp(vm)
        XCTAssertTrue(vm.showsOverview)
        XCTAssertFalse(vm.detailsOpen)
    }

    /// A payer that turns out to be a guess later opens details the user has not touched.
    func testALaterGuessOpensUntouchedDetails() async throws {
        let (claude, told) = try panels(assumed: false)
        let (_, assumed) = try panels(assumed: true)
        let reads = Reads(claude, told)
        let vm = window(reads)
        await startUp(vm)
        XCTAssertFalse(vm.detailsOpen)
        reads.set(codex: assumed)
        vm.ask(.codex, .changed)
        await vm.idle(.codex)
        XCTAssertTrue(vm.detailsOpen)
        reads.set(codex: told)
        vm.ask(.codex, .changed)
        await vm.idle(.codex)
        XCTAssertTrue(vm.detailsOpen, "a guess that ends closes nothing")
    }

    /// The user's close holds when a payer turns out to be a guess later.
    func testTheUsersCloseSurvivesALaterGuess() async throws {
        let (claude, told) = try panels(assumed: false)
        let (_, assumed) = try panels(assumed: true)
        let reads = Reads(claude, told)
        let vm = window(reads)
        await startUp(vm)
        vm.detailsOpen = true
        vm.detailsOpen = false
        reads.set(codex: assumed)
        vm.ask(.codex, .changed)
        await vm.idle(.codex)
        XCTAssertNotNil(vm.overview.cards.first { $0.tool == .codex }?.payer?.assumed)
        XCTAssertFalse(vm.detailsOpen)
    }

    /// The reads before the window exists: placeholders, then the restored accounts, all in the
    /// background.
    private func readInBackground(_ vm: PlanCheckViewModel) async {
        vm.accountChanged(.claude, to: nil)
        vm.accountChanged(.codex, to: nil)
        await vm.idle(.claude)
        await vm.idle(.codex)
        vm.accountChanged(.claude, to: AccountKey(rawValue: "claude:synthetic-details"))
        vm.accountChanged(.codex, to: AccountKey(rawValue: "codex:synthetic-details"))
    }

    /// Codex's payer told on its tab, the save read back, then the first visit to the Overview.
    private func tellCodexThenVisitOverview(_ vm: PlanCheckViewModel, _ reads: Reads,
                                            told: PlanCheckPanel) async {
        XCTAssertEqual(vm.page, .tool(.codex))
        XCTAssertNotNil(vm.payerChoice?.assumed)
        reads.set(codex: told)
        await vm.setPayer(.developer, for: .codex)
        XCTAssertNil(vm.panel?.identity.payerChoice.assumed, "the save was read back")
        XCTAssertNil(vm.payerChoice?.assumed)
        vm.showOverview()
        XCTAssertTrue(vm.overview.cards.allSatisfy { $0.payer != nil && $0.payer?.assumed == nil })
    }

    /// A save that waits until released, then is refused.
    private final class HeldSave: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<Void, Error>?
        var held: Bool { lock.withLock { waiting != nil } }
        func save() async throws {
            try await withCheckedThrowingContinuation { c in lock.withLock { waiting = c } }
        }
        func refuse() { lock.withLock { () -> CheckedContinuation<Void, Error>? in defer { waiting = nil }; return waiting }?.resume(throwing: CancellationError()) }
    }

    /// Codex's guess told on its tab, the Overview selected while the save waits, then the save
    /// refused: the guess is back on screen in the Overview, so the details open and show the
    /// notice.
    func testOverviewEnteredWhilePayerSavePendingThenRefused() async throws {
        let (claude, assumed) = try panels(assumed: true)
        let held = HeldSave()
        let vm = PlanCheckViewModel(tools: [.claude, .codex],
                                    load: { tool, _ in .panel(tool == .claude ? claude : assumed) },
                                    save: { _, _, _ in try await held.save() }, copy: { _ in true })
        await readInBackground(vm)
        await vm.idle(.claude)
        await vm.idle(.codex)
        vm.select(.codex)
        vm.windowOpened()
        await vm.idle(.claude)
        await vm.idle(.codex)
        XCTAssertNotNil(vm.payerChoice?.assumed)
        vm.clickPayer(.company, for: .codex)
        for _ in 0..<1_000 where !held.held { await Task.yield() }
        XCTAssertTrue(held.held)
        vm.showOverview()
        XCTAssertFalse(vm.detailsOpen, "the pending choice counts as told")
        held.refuse()
        let codex = { vm.overview.cards.first { $0.tool == .codex } }
        for _ in 0..<1_000 where codex()?.notice == nil { await Task.yield() }
        XCTAssertNotNil(codex()?.payer?.assumed)
        XCTAssertEqual(codex()?.notice, PlanCheckDisplay.couldNotSave)
        XCTAssertTrue(vm.detailsOpen)
    }

    /// The guess was read before the window existed and told on Codex's tab before the Overview
    /// was first shown: it was never on screen there, so the details start closed.
    func testConfirmOnToolBeforeFirstOverview() async throws {
        let (claude, told) = try panels(assumed: false)
        let (_, assumed) = try panels(assumed: true)
        let reads = Reads(claude, assumed)
        let vm = window(reads)
        await readInBackground(vm)
        await vm.idle(.claude)
        await vm.idle(.codex)
        vm.select(.codex)
        vm.windowOpened()
        await vm.idle(.claude)
        await vm.idle(.codex)
        await tellCodexThenVisitOverview(vm, reads, told: told)
        XCTAssertFalse(vm.detailsOpen)
    }

    /// The same with Codex's tab selected before the restored reads finish.
    func testConfirmOnToolBeforeFirstOverviewTabFirst() async throws {
        let (claude, told) = try panels(assumed: false)
        let (_, assumed) = try panels(assumed: true)
        let reads = Reads(claude, assumed)
        let vm = window(reads)
        await readInBackground(vm)
        vm.select(.codex)
        vm.windowOpened()
        await vm.idle(.claude)
        await vm.idle(.codex)
        await tellCodexThenVisitOverview(vm, reads, told: told)
        XCTAssertFalse(vm.detailsOpen)
    }

    /// A guess told inside the open section leaves it open.
    func testAGuessToldInTheOpenSectionLeavesItOpen() async throws {
        let (claude, told) = try panels(assumed: false)
        let (_, assumed) = try panels(assumed: true)
        let reads = Reads(claude, assumed)
        let vm = window(reads)
        await startUp(vm)
        XCTAssertTrue(vm.detailsOpen)
        reads.set(codex: told)
        await vm.setPayer(.developer, for: .codex)
        await vm.idle(.codex)
        XCTAssertNil(vm.overview.cards.first { $0.tool == .codex }?.payer?.assumed)
        XCTAssertTrue(vm.detailsOpen)
    }

    /// Closing the window forgets what was seen and chosen in it: reopened with no guess left,
    /// the details start closed.
    func testReopenedWithNoGuessLeftStartsClosed() async throws {
        let (claude, told) = try panels(assumed: false)
        let (_, assumed) = try panels(assumed: true)
        let reads = Reads(claude, assumed)
        let vm = window(reads)
        await startUp(vm)
        XCTAssertTrue(vm.detailsOpen)
        reads.set(codex: told)
        await vm.setPayer(.developer, for: .codex)
        await vm.idle(.codex)
        XCTAssertTrue(vm.detailsOpen)
        vm.windowClosed()
        vm.openFirstPage()
        vm.windowOpened()
        await vm.idle(.claude)
        await vm.idle(.codex)
        XCTAssertTrue(vm.showsOverview)
        XCTAssertFalse(vm.detailsOpen, "the guess is gone")

        vm.detailsOpen = true
        vm.windowClosed()
        vm.openFirstPage()
        vm.windowOpened()
        XCTAssertFalse(vm.detailsOpen, "the user's open went with the window")
    }
}
