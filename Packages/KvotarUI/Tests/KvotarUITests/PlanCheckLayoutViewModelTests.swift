import XCTest
import KvotarCore
@testable import KvotarUI

/// The layout plan's state (rulings 24 and 25, ui-review steps 8 and 9): the Overview page, a
/// card's own payer, the pinned Compare plans header and the confirmation before an edited
/// request is replaced.
@MainActor
final class PlanCheckLayoutViewModelTests: XCTestCase {

    /// The saves, in the order written.
    @MainActor final class Log {
        var all: [(Tool, AccountKey, PlanCheckChoice)] = []
    }

    private var table: PlanTable?
    private var log = Log()
    private var saved: [(Tool, AccountKey, PlanCheckChoice)] { log.all }

    override func setUp() async throws {
        FixtureTimeZone.pin(self)
        table = try PlanCheckTestTable.load()
        log = Log()
    }

    private func fixture(_ name: String, choices: [PlanCheckChoice] = []) throws -> PlanCheckFixtures.Fixture {
        try XCTUnwrap(PlanCheckFixtures.fixture(name, table: table, choices: choices), name)
    }

    /// Claude and Codex, each with a fixture's panel shown.
    private func two(claude: String = "claude-max-model", codex: String = "codex-two-weeks") throws -> PlanCheckViewModel {
        let c = try fixture(claude), x = try fixture(codex)
        let log = self.log
        let vm = PlanCheckViewModel(
            tools: [.claude, .codex],
            load: { tool, _ in .panel(tool == .claude ? c.panel : x.panel) },
            save: { tool, account, choice in
                await MainActor.run { log.all.append((tool, account, choice)) }
            },
            copy: { _ in true }, clock: .fixed(c.context.now))
        vm.seed(.claude, account: AccountKey(rawValue: "claude:synthetic-overview"), content: .available(c.panel))
        vm.seed(.codex, account: AccountKey(rawValue: "codex:synthetic-overview"), content: .available(x.panel))
        return vm
    }

    // MARK: Ruling 25. The Overview page

    func testTwoToolsOpenOnTheOverview() throws {
        let vm = try two()
        XCTAssertTrue(vm.showsOverview, "Overview opens first with two tools")
        XCTAssertEqual(vm.pages, [.overview, .tool(.claude), .tool(.codex)])
        vm.select(.claude)
        XCTAssertFalse(vm.showsOverview, "the tab shown already selected still leaves the Overview")
        XCTAssertEqual(vm.page, .tool(.claude))
        vm.showOverview()
        XCTAssertEqual(vm.page, .overview)
        vm.setTools([.codex])
        XCTAssertFalse(vm.showsOverview, "one tool: no Overview")
        XCTAssertEqual(vm.pages, [.tool(.codex)])
        vm.showOverview()
        XCTAssertEqual(vm.page, .tool(.codex))
    }

    func testOneToolHasNoOverview() {
        let vm = PlanCheckViewModel(tools: [.codex], load: { _, _ in .noReadings }, save: { _, _, _ in }, copy: { _ in true })
        XCTAssertFalse(vm.showsOverview)
        XCTAssertEqual(vm.pages, [.tool(.codex)])
    }

    /// One card per account, each from its own panel; the total counts the plans marked I pay.
    func testTheOverviewIsEachAccountsOwnCard() throws {
        let vm = try two()
        let o = vm.overview
        XCTAssertEqual(o.cards.map(\.tool), [.claude, .codex])
        XCTAssertEqual(o.cards.map(\.review), ["Review Claude ›", "Review Codex ›"])
        let claude = try fixture("claude-max-model").panel
        XCTAssertEqual(o.cards[0].title, claude.identity.title)
        XCTAssertEqual(o.cards[0].heading, claude.recommendation.heading, "the tab's own words, never new ones")
        XCTAssertEqual(o.cards[0].reason, claude.recommendation.reason)
        XCTAssertEqual(o.cards[0].kind, claude.recommendation.kind)
        XCTAssertEqual(o.details, "Who pays and cost details")
        let prices = [claude.monthly, try fixture("codex-two-weeks").panel.monthly].compactMap { $0 }
        XCTAssertEqual(prices.count, 2, "both assumed paid by the developer, both with a list price")
        let sum = prices.reduce(Decimal(0)) { $0 + $1.amount }
        XCTAssertEqual(o.title, "Your personal subscriptions")
        XCTAssertEqual(o.total, PlanCheckDisplay.money(sum, currency: "USD") + " / month")
        XCTAssertEqual(o.totalNote, "Only plans marked “I pay” count toward your total.")
        XCTAssertEqual(o.yearly, PlanCheckDisplay.money(sum * 12, currency: "USD") + " over 12 months")
        XCTAssertEqual(o.yearlyNote, "Based on monthly list prices or the amounts you entered. Tax, extras and reimbursements are unknown.")
        // Ruling 26 a: two personal plans, one link each.
        XCTAssertEqual(o.links.map(\.title), ["Compare Claude plans ›", "Compare Codex plans ›"])
        XCTAssertEqual(o.links.map(\.tool), [.claude, .codex])
        XCTAssertEqual(o.footer, "Read at \(Fmt.clock(try fixture("claude-max-model").context.now))")
        XCTAssertEqual(o.cards[0].price, PlanCheckDisplay.money(claude.monthly!.amount, currency: "USD") + "/mo")
    }

    /// No plan marked I pay: a neutral title and no total; a company-paid card says so.
    func testCompanyPaidPlansAreNotCounted() throws {
        let vm = try two(claude: "weekly-company-blocked", codex: "company-paid")
        let o = vm.overview
        XCTAssertEqual(o.title, "Your subscriptions")
        XCTAssertNil(o.total)
        XCTAssertNil(o.yearly)
        XCTAssertEqual(o.links, [])
        // c6-2: no total shown, so nothing speaks of "your total".
        XCTAssertNil(o.totalNote)
        XCTAssertEqual(o.cards.map(\.price), ["Company paid", "Company paid"])
    }

    /// A card's Who pays is saved for that card's account, whichever tab was last shown, and
    /// shows at once.
    func testACardsPayerIsItsOwnAccounts() async throws {
        let vm = try two()
        vm.select(.claude)
        vm.showOverview()
        await vm.setPayer(.company, for: .codex)
        XCTAssertEqual(saved.map(\.0), [.codex])
        XCTAssertEqual(saved.map(\.1), [AccountKey(rawValue: "codex:synthetic-overview")])
        XCTAssertEqual(saved.map(\.2), [.payer(.company)])
        XCTAssertEqual(vm.selected, .claude, "the tab chosen before stays")
        XCTAssertEqual(vm.page, .overview)
    }

    /// Review opens its tab; a price link opens that plan's Compare plans as a sheet over the
    /// Overview, never switching tabs (ruling 26 a). Closed, the Overview is still there.
    func testReviewOpensItsTabAndALinkComparesOverTheOverview() throws {
        let vm = try two()
        vm.review(.codex)
        XCTAssertEqual(vm.page, .tool(.codex))
        vm.showOverview()
        vm.compareFromOverview(.claude)
        XCTAssertEqual(vm.page, .overview, "no tab switch")
        XCTAssertEqual(vm.sheet, .comparison)
        XCTAssertEqual(vm.compareSheet?.heading.hasPrefix("Compare plans · Claude"), true, vm.compareSheet?.heading ?? "")
        vm.closeAllSheets()
        XCTAssertEqual(vm.page, .overview)
        vm.compareFromOverview(.codex)
        XCTAssertEqual(vm.page, .overview)
        XCTAssertEqual(vm.compareSheet?.heading.hasPrefix("Compare plans · Codex"), true, vm.compareSheet?.heading ?? "")
    }

    /// One personal plan: one link, the words it always had.
    func testOnePersonalPlanHasOneLink() throws {
        let vm = try two(codex: "company-paid")
        XCTAssertEqual(vm.overview.links.map(\.title), ["Compare plans and edit prices ›"])
        XCTAssertEqual(vm.overview.links.map(\.tool), [.claude])
    }

    // MARK: Step 8. The pinned Compare plans header

    /// The header holds the title, the selection and the range; another range keeps them.
    func testThePinnedCompareHeaderKeepsItsPlace() throws {
        let state = try XCTUnwrap(PlanCheckPreviews.state("compare-max", table: table))
        let vm = state.viewModel
        let first = try XCTUnwrap(vm.compareSheet)
        XCTAssertEqual(first.heading, "Compare plans · Claude Max")
        XCTAssertEqual(first.rangeShort, "Weeks")
        XCTAssertEqual(first.ranges.map(\.short), ["4", "8", "12"])
        XCTAssertEqual(first.ranges.map(\.label), ["4 weeks", "8 weeks", "12 weeks"])
        XCTAssertEqual(first.currentMark, "100% · Current")
        XCTAssertEqual(first.legend, ["Your use", "Selected allowance", "Use past it"])
        XCTAssertNil(first.hint, "named plans are marked")
        vm.setCompareRange(.twelve)
        let twelve = try XCTUnwrap(vm.compareSheet)
        XCTAssertEqual(twelve.heading, first.heading)
        XCTAssertEqual(twelve.selected, first.selected, "the target stays")
        XCTAssertEqual(twelve.value, first.value)
        XCTAssertEqual(twelve.range, .twelve)
    }

    /// Item 58: Codex Plus names its neighbours under the slider's ends, with the hint that
    /// Kvotar doesn't know their usage.
    func testCodexNamesItsNeighboursWithoutPlacingThem() throws {
        let state = try XCTUnwrap(PlanCheckPreviews.state("compare", table: table))
        let sheet = try XCTUnwrap(state.viewModel.compareSheet)
        XCTAssertEqual(sheet.hint, "Drag to try a different allowance. Kvotar doesn’t know how much usage Go or Pro 100 include, so they have no place on the scale.")
        XCTAssertEqual(sheet.smallerEnd, "Smaller: Go · $8/mo")
        XCTAssertEqual(sheet.largerEnd, "Larger: Pro 100 · $100/mo")
    }

    // MARK: Step 9. Replacing an edited request

    private func request() throws -> PlanCheckViewModel {
        let state = try XCTUnwrap(PlanCheckPreviews.state("request-amount", table: table))
        state.viewModel.removeAmount()
        return state.viewModel
    }

    func testAnAmountOverAnEditAsksFirst() throws {
        let vm = try request()
        let edited = "Hi, could we talk about the monthly limit?"
        vm.editAsk(edited)
        vm.useSuggestedAmount()
        XCTAssertEqual(vm.replaceAsked?.question, "Replace your edited message with a request for 2,600 credits?")
        XCTAssertEqual(vm.replaceAsked?.keep, "Keep editing")
        XCTAssertEqual(vm.replaceAsked?.replace, "Replace message")
        XCTAssertEqual(vm.askText, edited, "nothing replaced yet")
        XCTAssertNil(vm.draft?.usedAmount)
        vm.keepEditing()
        XCTAssertNil(vm.replaceAsked)
        XCTAssertEqual(vm.askText, edited)

        vm.useSuggestedAmount()
        vm.replaceMessage()
        XCTAssertNil(vm.replaceAsked)
        XCTAssertEqual(vm.draft?.usedAmount, 2_600)
        XCTAssertTrue(vm.askText.contains("Could you raise the monthly limit on Codex to 2,600 credits?"), vm.askText)
    }

    func testATypedAmountOverAnEditAsksWithItsOwnFigure() throws {
        let vm = try request()
        vm.editAsk("Hello")
        vm.editAmount("3,000")
        vm.useTypedAmount()
        XCTAssertEqual(vm.replaceAsked?.question, "Replace your edited message with a request for 3,000 credits?")
        vm.replaceMessage()
        XCTAssertEqual(vm.draft?.usedAmount, 3_000)
    }

    /// No edit: nothing to ask, the amount applies at once.
    func testAnAmountWithoutAnEditAppliesAtOnce() throws {
        let vm = try request()
        vm.useSuggestedAmount()
        XCTAssertNil(vm.replaceAsked)
        XCTAssertEqual(vm.draft?.usedAmount, 2_600)
    }

    /// A change of sharing that would replace the edited text asks the same way.
    func testSharingOverAnEditAsksFirst() async throws {
        let vm = try request()
        vm.editAsk("Hello")
        await vm.askShared(true)
        XCTAssertEqual(vm.replaceAsked?.question, "Replace your edited message with a new request?")
        XCTAssertEqual(vm.askText, "Hello")
        vm.keepEditing()
        XCTAssertNil(vm.replaceAsked)
    }

    /// An amount typed and not used says how to include it.
    func testAnUnusedAmountSaysHowToIncludeIt() throws {
        let vm = try request()
        vm.editAmount("3,000")
        XCTAssertEqual(vm.amountPending, "Select Use amount to include this figure.")
        vm.useTypedAmount()
        XCTAssertNil(vm.amountPending)
    }
}

/// Review c6-1, must fix 8: the qualification that could reverse the verdict is the one line under
/// it, never only the reassurance; the busiest-week figures go under Details (item 58).
@MainActor
final class PlanCheckComparePinnedTests: XCTestCase {
    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    func testProPinsTheModelsCreditCost() throws {
        let sheet = try XCTUnwrap(PlanCheckPreviews.state("compare-max", table: PlanCheckTestTable.load())?.viewModel.compareSheet)
        XCTAssertEqual(sheet.summaryTitle, "Your weekly use would fit.")
        XCTAssertEqual(sheet.lead, "On Pro, Fable is paid with credits, so what it would cost isn’t known.")
        XCTAssertTrue(sheet.details.first?.hasPrefix("Your busiest week") == true, "\(sheet.details)")
        XCTAssertFalse(sheet.details.contains { $0 == sheet.lead }, "said once")
        XCTAssertFalse(sheet.summary.contains { $0.hasPrefix("It costs") }, "the price beside the selection says it")
    }

    /// With nothing that could reverse it, the summary's first line is the one under the title;
    /// every other line is in Details, once.
    func testWithNoQualificationTheFirstLineLeads() throws {
        let sheet = try XCTUnwrap(PlanCheckPreviews.state("compare", table: PlanCheckTestTable.load())?.viewModel.compareSheet)
        let lead = try XCTUnwrap(sheet.lead)
        XCTAssertEqual([lead] + sheet.details, sheet.summary)
        XCTAssertEqual(Set(sheet.details).count, sheet.details.count)
    }
}
