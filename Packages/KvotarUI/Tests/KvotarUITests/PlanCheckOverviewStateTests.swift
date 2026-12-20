import XCTest
import KvotarCore
@testable import KvotarUI

/// Review c6-1's state fixes for the Overview, the request and the window's return: an old
/// question never applies to a new draft, the popover entry keeps an open sheet, a card carries
/// its own read state, price, latest readings and failed saves.
@MainActor
final class PlanCheckOverviewStateTests: XCTestCase {

    typealias F = PlanCheckFixtures
    struct Refused: Error {}

    @MainActor final class Switches {
        var failSave: Set<Tool> = []
        var failLoad: Set<Tool> = []
    }

    private var table: PlanTable?
    private let d = F.day
    private let h = F.hour

    override func setUp() async throws {
        FixtureTimeZone.pin(self)
        table = try PlanCheckTestTable.load()
    }

    private func fixture(_ name: String) throws -> F.Fixture {
        try XCTUnwrap(F.fixture(name, table: table), name)
    }

    private func two(_ claude: PlanCheckPanel, _ codex: PlanCheckPanel, now: Date,
                     switches: Switches = Switches()) -> PlanCheckViewModel {
        let vm = PlanCheckViewModel(
            tools: [.claude, .codex],
            load: { tool, _ in
                if await MainActor.run(body: { switches.failLoad.contains(tool) }) { throw Refused() }
                return .panel(tool == .claude ? claude : codex)
            },
            save: { tool, _, _ in
                if await MainActor.run(body: { switches.failSave.contains(tool) }) { throw Refused() }
            },
            copy: { _ in true }, clock: .fixed(now))
        vm.seed(.claude, account: AccountKey(rawValue: "claude:synthetic-overview"), content: .available(claude))
        vm.seed(.codex, account: AccountKey(rawValue: "codex:synthetic-overview"), content: .available(codex))
        return vm
    }

    // MARK: Must 2. An old question and a new request

    /// The question about 2,600 credits is pending; the same account's cap is raised to 3,000.
    /// The draft goes, and neither Start again nor Replace message brings 2,600 back.
    func testAnOldQuestionNeverPutsItsAmountIntoANewRequest() throws {
        let vm = try XCTUnwrap(PlanCheckPreviews.state("request-replace", table: table)).viewModel
        XCTAssertNotNil(vm.replaceAsked)
        let raised = try fixture("request-amount-raised")
        vm.show(.codex, content: .available(raised.panel))
        XCTAssertTrue(vm.draftChanged)
        XCTAssertNil(vm.replaceAsked, "the question goes with the draft it was asked for")
        vm.startAgain()
        XCTAssertNil(vm.replaceAsked)
        vm.replaceMessage()
        XCTAssertNil(vm.draft?.usedAmount)
        XCTAssertFalse(vm.askText.contains("2,600"), vm.askText)
        XCTAssertFalse(vm.message?.contains("2,600") ?? false)
    }

    /// Even asked again on the new draft, an amount at or under the current limit is never
    /// applied: the facts are checked again when Replace message is chosen.
    func testReplaceChecksTheFactsAgain() throws {
        let vm = try XCTUnwrap(PlanCheckPreviews.state("request-replace", table: table)).viewModel
        let raised = try fixture("request-amount-raised")
        // The facts change under the open question without ending the draft first.
        vm.seedFactsForTesting(raised.panel)
        vm.replaceMessage()
        XCTAssertNil(vm.draft?.usedAmount, "2,600 is under the new limit")
        XCTAssertFalse(vm.askText.contains("2,600"), vm.askText)
    }

    // MARK: Must 3. The popover entry keeps an open sheet

    func testBringingTheWindowForwardKeepsAnEditedDraft() throws {
        let vm = try XCTUnwrap(PlanCheckPreviews.state("request-amount", table: table)).viewModel
        vm.editAsk("Hi, about the monthly limit")
        XCTAssertEqual(vm.sheet, .request)
        vm.openFirstPage()
        XCTAssertEqual(vm.sheet, .request, "the sheet stays")
        XCTAssertEqual(vm.askText, "Hi, about the monthly limit")
        XCTAssertEqual(vm.page, .tool(.codex))
        vm.closeAllSheets()
        vm.openFirstPage()
        XCTAssertEqual(vm.page, .overview, "with no sheet, the Overview is the first page")
    }

    // MARK: Must 4. An expired result on its card

    func testAnExpiredCardSaysTheReadFailedAndCountsNothing() throws {
        let c = try fixture("claude-max-model"), x = try fixture("codex-two-weeks")
        let vm = two(c.panel, x.panel, now: c.context.now)
        let both = vm.overview.total
        vm.show(.claude, content: .kept(c.panel, note: PlanCheckDisplay.keptFrom(c.context.now), expired: false))
        let kept = vm.overview.cards[0]
        XCTAssertEqual(kept.note, PlanCheckDisplay.keptFrom(c.context.now), "the retained-read warning")
        XCTAssertEqual(kept.heading, c.panel.recommendation.heading, "still current")
        XCTAssertEqual(vm.overview.total, both)

        vm.show(.claude, content: .kept(c.panel, note: PlanCheckDisplay.pastResult(c.context.now), expired: true))
        let o = vm.overview
        let card = o.cards[0]
        XCTAssertEqual(card.heading, PlanCheckDisplay.couldNotRead)
        XCTAssertNil(card.reason, "no recommendation of a result past its deadline")
        XCTAssertEqual(card.note, PlanCheckDisplay.pastResult(c.context.now))
        XCTAssertNil(card.price)
        let codexOnly = try XCTUnwrap(x.panel.monthly)
        XCTAssertEqual(o.total, PlanCheckDisplay.money(codexOnly.amount, currency: codexOnly.currency) + " / month")
        XCTAssertTrue(o.totalNote?.contains(PlanCheckDisplay.Overview.unreadNotCounted) == true, o.totalNote ?? "")
        XCTAssertEqual(o.links.map(\.tool), [.codex], "a link only for a current account")
        vm.compareFromOverview(.claude)
        XCTAssertNil(vm.sheet, "nothing opens for an account Kvotar couldn't read")
        vm.compareFromOverview(.codex)
        XCTAssertEqual(vm.page, .overview)
        XCTAssertEqual(vm.sheet, .comparison)
    }

    // MARK: Must 5. A plan change on record

    /// Plus through day 62, then one Pro reading: Compare withholds the price, and so does the
    /// Overview, saying its total is incomplete.
    func testAPendingPlanChangeAddsNoPrice() throws {
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(to: 62 * d)
        r.write(r.codex(five: F.L(5, 63 * d + 5 * h), weekly: F.L(10, r.weeklyReset(63 * d)), plan: "pro", at: 63 * d), at: 63 * d)
        let result = r.evaluate(asOf: 63 * d, table: table)
        XCTAssertNotNil(result.plan.pending ?? result.plan.contested, "the fixture has a plan change open")
        let x = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + 63 * d))
        XCTAssertNil(x.priceForm, "Compare withholds the price")
        XCTAssertNil(x.monthly, "so does the Overview")
        let c = try fixture("claude-max-model")
        let o = two(c.panel, x, now: c.context.now).overview
        let claude = try XCTUnwrap(c.panel.monthly)
        XCTAssertEqual(o.total, PlanCheckDisplay.money(claude.amount, currency: claude.currency) + " / month")
        XCTAssertTrue(o.totalNote?.contains(PlanCheckDisplay.Overview.unknownPrices) == true, o.totalNote ?? "")
    }

    // MARK: Must 6. Every limit's latest reading

    /// The cards no longer show latest readings (ruling 27 b); the panel still has the monthly one.
    func testAMonthlyLimitHasItsLatestReading() throws {
        let m = try fixture("monthly-company")
        XCTAssertTrue(m.panel.latest.contains { $0.limit.isMonthly }, "\(m.panel.latest.map(\.title))")
    }

    /// Fable at 50 % through the last completed week, not read in the open one: its reading is
    /// shown, dated.
    func testALimitNotReadThisWeekShowsItsLastReadingDated() throws {
        let r = F.Recorder(tool: .claude, account: F.claudeKey)
        let tier = "default_claude_max_5x"
        r.history(from: 40 * d, to: 59 * d - 4 * h, plan: "max", tier: tier, weekly: { _ in 40 },
                  models: { t in [("Fable", F.L(50, r.weeklyReset(t)))] })
        r.history(from: 59 * d, to: 63 * d, plan: "max", tier: tier, weekly: { _ in 30 })
        let result = r.evaluate(asOf: 63 * d, table: table)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + 63 * d))
        let fable = try XCTUnwrap(panel.latest.first { $0.limit.model == "Fable" }, "\(panel.latest.map(\.title))")
        XCTAssertEqual(fable.value, "50%")
        XCTAssertEqual(fable.when, "Last read \(Fmt.monthDay(F.base + 59 * d - 4 * h))")
        let weekly = try XCTUnwrap(panel.latest.first { $0.limit == .accountWeekly })
        XCTAssertNil(weekly.when, "read now")
    }

    /// Review c6-2, Must 2: Fable at 100 % fifteen minutes before its day-59 reset, then a fresh
    /// poll without it fifteen minutes (or an hour) after. Its 100 % is from a prior poll and an
    /// expired window: dated, never shown as current beside the fresh values.
    func testAReadingFromAnEndedWindowOrAPriorPollIsDated() throws {
        for gap in [15 * F.minute, h] {
            let r = F.Recorder(tool: .claude, account: F.claudeKey)
            let tier = "default_claude_max_5x"
            r.history(from: 40 * d, to: 59 * d - 4 * h, plan: "max", tier: tier, weekly: { _ in 40 },
                      models: { t in [("Fable", F.L(50, r.weeklyReset(t)))] })
            let last = 59 * d - 15 * F.minute
            r.write(r.claude(five: F.L(5, last + 5 * h), weekly: F.L(40, 59 * d), models: [("Fable", F.L(100, 59 * d))],
                             credential: "max", tier: tier, at: last), at: last)
            let fresh = 59 * d - 15 * F.minute + gap
            r.write(r.claude(five: F.L(5, fresh + 5 * h), weekly: F.L(30, 66 * d), credential: "max", tier: tier, at: fresh), at: fresh)
            let result = r.evaluate(asOf: fresh + F.minute, table: table)
            let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + fresh + F.minute))
            let fable = try XCTUnwrap(panel.latest.first { $0.limit.model == "Fable" }, "\(panel.latest.map(\.title))")
            XCTAssertNotNil(fable.when, "gap \(gap): \(fable)")
            XCTAssertTrue(fable.spoken.contains("last read"), fable.spoken)
            let weekly = try XCTUnwrap(panel.latest.first { $0.limit == .accountWeekly })
            XCTAssertNil(weekly.when, "read now")
        }
    }

    /// Must 2: a model known only from older exact readings has its latest reading on the card,
    /// dated, as the tab names it.
    func testAModelReadOnlyInOlderReadingsIsOnTheCard() throws {
        let at = { (t: TimeInterval) in Int(F.base.timeIntervalSince1970 + t) }
        let m1 = PlanCheckLimit(slot: "secondary", model: "m1", seconds: 604_800)
        var older: [EarlyLook.Older.Reading] = []
        var t = 40 * d
        while t <= 43 * d - 2 * h {
            older.append(.init(at: at(t), percent: 10, reset: at(47 * d), source: .codexLog))
            older.append(.init(at: at(t), percent: t >= 42 * d ? 97 : 5, reset: at(47 * d), source: .codexLog, limit: m1))
            t += 4 * h
        }
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        t = 43 * d
        while t <= 45 * d {
            r.write(r.codex(five: F.L(4, t + 5 * h), weekly: F.L(10, 50 * d), at: t), at: t)
            t += 4 * h
        }
        let result = r.evaluate(asOf: 45 * d, table: table,
                                older: .init(readings: older, words: [F.word(30, "plus")], planNow: "plus"))
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + 45 * d))
        XCTAssertTrue(panel.limits.contains { $0.limit.model == "m1" }, "\(panel.limits.map(\.title))")
        let model = try XCTUnwrap(panel.latest.first { $0.limit.model == "m1" }, "\(panel.latest.map(\.title))")
        XCTAssertEqual(model.value, "97%")
        XCTAssertEqual(model.when, "Last read \(Fmt.monthDay(F.base + 43 * d - 2 * h))")
    }

    // MARK: Known gap: the card carries the tab's assumption

    func testTheFableCardSaysWhatItAssumes() throws {
        let c = try fixture("claude-max-model"), x = try fixture("codex-two-weeks")
        let assumes = try XCTUnwrap(c.panel.assumes, "the fixture's older reading is taken as the plan now")
        let card = two(c.panel, x.panel, now: c.context.now).overview.cards[0]
        XCTAssertEqual(card.assumes, assumes)
        XCTAssertNil(two(c.panel, x.panel, now: c.context.now).overview.cards[1].assumes)
    }

    // MARK: Must 10. A failed save on its card

    func testAFailedPayerSaveShowsOnItsOwnCard() async throws {
        let c = try fixture("claude-max-model"), x = try fixture("codex-two-weeks")
        let switches = Switches()
        switches.failSave = [.codex, .claude]
        let vm = two(c.panel, x.panel, now: c.context.now, switches: switches)
        vm.select(.claude)
        vm.showOverview()
        await vm.setPayer(.company, for: .codex)
        XCTAssertEqual(vm.overview.cards[1].notice, PlanCheckDisplay.couldNotSave)
        XCTAssertNil(vm.overview.cards[0].notice)
        await vm.setPayer(.company, for: .claude)
        XCTAssertEqual(vm.overview.cards[0].notice, PlanCheckDisplay.couldNotSave)

        // Saved, but the read after it failed.
        switches.failSave = []
        switches.failLoad = [.codex]
        await vm.setPayer(.company, for: .codex)
        await vm.idle(.codex)
        XCTAssertEqual(vm.overview.cards[1].notice, PlanCheckDisplay.savedNotRead)
    }

    /// Review c6-2, Must 5 (ruling 22a): My company clicked twice on Codex while the first save is
    /// still being written; the first fails, the second is saved and read back. The card shows
    /// the confirmed choice and no failure: a notice belongs to the latest payer click only.
    func testAnEarlierFailedPayerSaveNeverContradictsTheLatestClick() async throws {
        let c = try fixture("claude-max-model"), x = try fixture("codex-two-weeks"), paid = try fixture("company-paid")
        @MainActor final class Writes {
            var count = 0
            var release: CheckedContinuation<Void, Never>?
        }
        let writes = Writes()
        let vm = PlanCheckViewModel(
            tools: [.claude, .codex],
            load: { tool, _ in
                let saved = await MainActor.run { writes.count >= 2 }
                return .panel(tool == .claude ? c.panel : saved ? paid.panel : x.panel)
            },
            save: { tool, _, _ in
                let n = await MainActor.run { () -> Int in writes.count += 1; return writes.count }
                guard tool == .codex, n == 1 else { return }
                await withCheckedContinuation { k in Task { @MainActor in writes.release = k } }
                throw Refused()
            },
            copy: { _ in true }, clock: .fixed(c.context.now))
        vm.seed(.claude, account: AccountKey(rawValue: "claude:synthetic-overview"), content: .available(c.panel))
        vm.seed(.codex, account: AccountKey(rawValue: "codex:synthetic-overview"), content: .available(x.panel))
        vm.select(.claude)
        vm.showOverview()
        let first = Task { await vm.setPayer(.company, for: .codex) }
        while writes.release == nil { await Task.yield() }
        let second = Task { await vm.setPayer(.company, for: .codex) }
        for _ in 0..<20 { await Task.yield() }
        writes.release?.resume()
        _ = await first.value
        _ = await second.value
        await vm.idle(.codex)
        XCTAssertEqual(writes.count, 2)
        XCTAssertNil(vm.overview.cards[1].notice, "the latest click was saved")
        XCTAssertEqual(vm.payerChoice(for: .codex)?.chosen, .company)
        XCTAssertNil(vm.notice)
    }
}

/// Review c6-1, must fix 9: an account that wasn't identified has its warning by the readings
/// checkbox before anything is ticked; the box stays off, and the copied readings keep it.
@MainActor
final class PlanCheckReadingsWarningTests: XCTestCase {
    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    func testTheWarningIsByTheCheckboxBeforeItIsTicked() throws {
        let vm = try XCTUnwrap(PlanCheckPreviews.state("request-no-readings", table: PlanCheckTestTable.load())).viewModel
        XCTAssertEqual(vm.draft?.includeReadings, false, "off by default")
        let warning = "Codex didn’t say whose readings these are, so they may cover more than one account."
        XCTAssertEqual(vm.readingsWarning, warning)
        XCTAssertFalse(vm.attachedText.contains(warning), "nothing attached yet")
        vm.draft?.includeReadings = true
        XCTAssertTrue(vm.message?.contains(warning) == true, "the copied evidence keeps it")
    }

    func testAnIdentifiedAccountHasNoWarning() throws {
        let vm = try XCTUnwrap(PlanCheckPreviews.state("request", table: PlanCheckTestTable.load())).viewModel
        XCTAssertNil(vm.readingsWarning)
    }
}
