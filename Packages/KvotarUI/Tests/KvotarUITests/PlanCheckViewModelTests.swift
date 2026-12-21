import XCTest
import Combine
import KvotarCore
@testable import KvotarUI

/// A load and a save the test answers by hand: while `holds`, each call waits until released.
/// A load answers with the panel `current` named when it started.
@MainActor
final class ManualLoads {
    var panels: [String: PlanCheckPanel] = [:]
    var current = "weekly-company-blocked"
    var fails = false
    var calls = 0
    var gates: [CheckedContinuation<Void, Never>] = []
    var holds = false
    var saveFails = false
    var saveHolds = false
    var saveGates: [CheckedContinuation<Void, Never>] = []
    var saved: [PlanCheckChoice] = []
    var savedFor: [AccountKey] = []
    var copied: [String] = []
    var copyTakes = true
    /// The panels another payer gives, by the fixture names that draw them: a load carries them
    /// beside its own, as the app's load does from the record it read.
    var byPayer: [String: [PlanTable.Payer: String]] = [:]

    func save(_ choice: PlanCheckChoice, account: AccountKey) async throws {
        if saveHolds { await withCheckedContinuation { saveGates.append($0) } }
        if saveFails { throw CancellationError() }
        saved.append(choice)
        savedFor.append(account)
    }

    func load() async throws -> PlanCheckViewModel.Loaded {
        calls += 1
        let name = current
        if holds { await withCheckedContinuation { gates.append($0) } }
        if fails { throw CancellationError() }
        if let others = byPayer[name] {
            return .panels(panels[name]!, byPayer: others.mapValues { panels[$0]! })
        }
        return .panel(panels[name]!)
    }

    func releaseAll() {
        let g = gates
        gates = []
        g.forEach { $0.resume() }
    }

    /// Lets the oldest held load go on.
    func releaseFirst() {
        guard !gates.isEmpty else { return }
        gates.removeFirst().resume()
    }

    /// Lets the oldest held save go on.
    func releaseSave() {
        guard !saveGates.isEmpty else { return }
        saveGates.removeFirst().resume()
    }
}

/// Choices saved by the window, read back by the next load.
actor SavedChoices {
    private(set) var all: [PlanCheckChoice] = []
    func add(_ choice: PlanCheckChoice) { all.append(choice) }
}

/// The Plan check's reader and sheet, on a manual clock: one read at a time for each tool, one
/// deadline, saves in the order clicked, and a sheet that is never blank.
@MainActor
final class PlanCheckViewModelTests: XCTestCase {
    let account = AccountKey(rawValue: "claude:synthetic-a")
    var loads: ManualLoads!
    var clock: PlanCheckManualClock!
    var table: PlanTable?
    var copied: [String] { loads.copied }
    var saved: [PlanCheckChoice] { loads.saved }

    override func setUp() async throws {
        FixtureTimeZone.pin(self)
        loads = ManualLoads()
        table = try PlanCheckTestTable.load()
        let made = Self.made ?? Self.make(table: table)
        Self.made = made
        loads.panels = made.panels
        times = made.times
    }

    /// The panels and times every test starts from, worked out for the first test only: each is
    /// a value, the same for every test, and every test gets its own copy.
    private static var made: (panels: [String: PlanCheckPanel], times: [String: Date])?

    private static func make(table: PlanTable?) -> (panels: [String: PlanCheckPanel], times: [String: Date]) {
        let plain = ["weekly-company-blocked", "blocked-credit-limit", "monthly-company", "request-shared",
                     "five-hour-you-pay", "blocked-now", "room-to-spare", "fits", "max",
                     "reset-question", "codex-two-weeks", "nothing-read", "company-paid", "claude-max-model"]
            .map { ($0, $0, [PlanCheckChoice]()) }
        let chosen = [("monthly-company-developer", "monthly-company", [PlanCheckChoice.payer(.developer)]),
                      ("fits-company", "fits", [.payer(.company)]),
                      ("weekly-company-answered", "weekly-company-blocked", [.answer(.often)])]
        let fixtures = Concurrently.map(plain + chosen) { name, base, choices in
            (name, PlanCheckFixtures.fixture(base, table: table, choices: choices)!)
        }
        var panels: [String: PlanCheckPanel] = [:]
        var times: [String: Date] = [:]
        for (name, fixture) in fixtures {
            panels[name] = fixture.panel
            times[name] = fixture.context.now
        }
        return (panels, times)
    }

    override func tearDown() async throws {
        clock?.finish()
    }

    private var times: [String: Date] = [:]

    /// The window on the fixture `loads.current` names, on a clock at that fixture's own time.
    private func model() -> PlanCheckViewModel {
        let loads = self.loads!
        clock = PlanCheckManualClock(times[loads.current]!)
        let vm = PlanCheckViewModel(
            tools: [.claude, .codex], selected: .claude,
            load: { _, _ in try await loads.load() },
            save: { _, account, choice in try await loads.save(choice, account: account) },
            copy: { text in
                guard loads.copyTakes else { return false }
                loads.copied.append(text)
                return true
            },
            clock: clock.clock)
        vm.accountChanged(.claude, to: account)
        return vm
    }

    /// Reads once more and waits until reading ends.
    private func read(_ vm: PlanCheckViewModel) async {
        vm.ask(.claude, .opened)
        await vm.idle(.claude)
    }

    private func settle() async {
        for _ in 0..<30 { await Task.yield() }
    }

    private func openRequest(_ vm: PlanCheckViewModel) async {
        await vm.idle(.claude)
        vm.open(.request)
        await vm.idle(.claude)
    }

    /// A tool offered before its account is known says so at once, without waiting for one.
    func testAToolOfferedWithoutAnAccount() async {
        let vm = PlanCheckViewModel(tools: [.claude], load: { _, _ in .noReadings }, save: { _, _, _ in },
                                    copy: { _ in true })
        vm.setTools([.claude, .codex])
        vm.select(.codex)
        await vm.idle(.codex)
        XCTAssertEqual(vm.content, .noReadings("No Codex limit readings yet"))
    }

    // MARK: The week opened

    /// An opened week stays through reads and a switch of tool and back; another account starts
    /// with none, and a week without details never opens.
    func testAnOpenedWeekIsKept() async throws {
        loads.current = "reset-question"
        let vm = model()
        await vm.idle(.claude)
        let row = try XCTUnwrap(vm.panel?.limits.first { $0.limit.isWeekly })
        let bar = try XCTUnwrap(row.bars.last)
        vm.selectWeek(row.limit, bar.period)
        XCTAssertEqual(vm.openedWeek?.bar, bar)
        await read(vm)
        XCTAssertEqual(vm.openedWeek?.bar.period, bar.period, "kept through a read")
        vm.select(.codex)
        vm.select(.claude)
        XCTAssertEqual(vm.openedWeek?.bar.period, bar.period, "kept on return")
        vm.selectWeek(row.limit, bar.period)
        XCTAssertNil(vm.openedWeek, "the same week again closes it")
        vm.selectWeek(row.limit, bar.period)
        vm.accountChanged(.claude, to: AccountKey(rawValue: "claude:synthetic-b"))
        XCTAssertNil(vm.openedWeek, "another account starts with none")
        await vm.idle(.claude)
        XCTAssertNotNil(vm.panel?.limits.first { $0.limit == row.limit }?.bar(bar.period)?.detail,
                        "the second account has the same weeks")
        XCTAssertNil(vm.openedWeek, "and still none after its read")

        // Claude: weeks before Kvotar's records are gaps. (Codex shows no window it never read.)
        loads.current = "claude-max-model"
        await read(vm)
        let two = try XCTUnwrap(vm.panel?.limits.first { $0.limit.isWeekly })
        let gap = try XCTUnwrap(two.bars.first)
        XCTAssertNil(gap.detail)
        vm.selectWeek(two.limit, gap.period)
        XCTAssertNil(vm.openedWeek, "a gap doesn't open")
    }

    /// A Codex window keeps its dates (docs/spec/plan-check-v2.md, "Weeks"): the week opened stays
    /// on the same dates through a save and reads later, and closes once that week has left the
    /// weeks shown, here when the window open now has finished and pushed it out.
    func testAnOpenedWindowKeepsItsDates() async throws {
        loads.current = "reset-question"
        for (name, later) in [("second-later", 1.0), ("three-days-later", 3 * 86_400.0),
                              ("five-weeks-later", 35 * 86_400.0)] {
            loads.panels[name] = try XCTUnwrap(PlanCheckFixtures.fixture("reset-question", table: table, later: later)).panel
        }
        let vm = model()
        await vm.idle(.claude)
        let row = try XCTUnwrap(vm.panel?.limits.first { $0.limit.isWeekly })
        let bars = row.bars
        let oldest = try XCTUnwrap(bars.first { $0.detail != nil })
        vm.selectWeek(row.limit, oldest.period)

        loads.current = "second-later"
        let reset = try XCTUnwrap(row.bars.last?.detail?.resets.first)
        await vm.answerReset(.confirmed, for: reset.reset)
        await vm.idle(.claude)
        let same = try XCTUnwrap(vm.panel?.limits.first { $0.limit.isWeekly })
        XCTAssertEqual(same.bars.map(\.period), bars.map(\.period), "a second later, the same windows")
        XCTAssertEqual(vm.openedWeek?.bar.period, oldest.period, "kept through the save's read")
        XCTAssertEqual(vm.openedWeek?.bar.label, oldest.label)

        loads.current = "three-days-later"
        await read(vm)
        XCTAssertEqual(vm.openedWeek?.bar.period, oldest.period, "the same dates days later")

        loads.current = "five-weeks-later"
        await read(vm)
        XCTAssertNil(vm.openedWeek, "closed once its week left the weeks shown")
        loads.current = "three-days-later"
        await read(vm)
        XCTAssertNil(vm.openedWeek, "and stays closed")
    }

    /// Final review 10: read again every day for nine days, the opened week stays on the week
    /// first chosen. It follows while a week shown covers most of that one, then closes; it
    /// never walks on, day by day, to a week that shares little or nothing with it.
    func testAnOpenedWeekNeverWalksAway() async throws {
        loads.current = "reset-question"
        for k in 1...9 {
            loads.panels["day-\(k)"] = try XCTUnwrap(PlanCheckFixtures.fixture(
                "reset-question", table: table, later: Double(k) * 86_400)).panel
        }
        let vm = model()
        await vm.idle(.claude)
        let row = try XCTUnwrap(vm.panel?.limits.first { $0.limit.isWeekly })
        let chosen = try XCTUnwrap(row.bars.first { $0.detail != nil }).period
        vm.selectWeek(row.limit, chosen)
        for k in 1...9 {
            loads.current = "day-\(k)"
            await read(vm)
            if let open = vm.openedWeek?.bar.period {
                let shared = min(open.end, chosen.end) - max(open.start, chosen.start)
                XCTAssertGreaterThan(2 * shared, chosen.end - chosen.start, "day \(k): \(open) against \(chosen)")
            }
        }
        XCTAssertNil(vm.openedWeek, "closed once no week shown covers most of the week chosen")
    }

    /// The window's controls, as the views draw and press them: each choice is saved, read back
    /// from the saved state and shown chosen; on an expired result none can be used.
    func testTheControlsRoundTrip() async throws {
        let table = self.table
        let saved = SavedChoices()
        clock = PlanCheckManualClock(times["reset-question"]!)
        let vm = PlanCheckViewModel(
            tools: [.claude], selected: .claude,
            load: { _, _ in
                let choices = await saved.all
                return .panel(PlanCheckFixtures.fixture("reset-question", table: table, choices: choices)!.panel)
            },
            save: { _, _, choice in await saved.add(choice) },
            copy: { _ in true }, clock: clock.clock)
        vm.accountChanged(.claude, to: account)
        await vm.idle(.claude)

        let payer = PlanCheckControl.payer(.company)
        XCTAssertTrue(vm.enabled(payer))
        await vm.perform(payer)
        await vm.idle(.claude)
        XCTAssertEqual(vm.panel?.identity.payerChoice.chosen, .company)

        for answer in [WorkAnswer.often, .never] {
            await vm.perform(.answer(answer))
            await vm.idle(.claude)
            XCTAssertEqual(vm.panel?.question.chosen, answer)
        }
        await vm.perform(.answer(.never))
        await vm.idle(.claude)
        XCTAssertNil(vm.panel?.question.chosen, "the chosen answer again clears it")

        let reset = try XCTUnwrap(vm.panel?.limits.first { $0.limit.isWeekly }?.bars.last?.detail?.resets.first)
        for value in [PlanCheckState.ResetAnswer.Value.confirmed, .denied, .notSure] {
            await vm.perform(.reset(value, reset.reset))
            await vm.idle(.claude)
            let shown = vm.panel?.limits.first { $0.limit.isWeekly }?.bars.last?.detail?.resets.first
            XCTAssertEqual(shown?.chosen, value, "\(value) read back")
        }
        let count = await saved.all.count
        XCTAssertEqual(count, 7)
    }

    func testAnExpiredResultsControlsCantBeUsed() async throws {
        let state = try XCTUnwrap(PlanCheckPreviews.state("kept-and-expired", table: table))
        let vm = state.viewModel
        let panel = try XCTUnwrap(vm.panel)
        XCTAssertFalse(vm.isCurrent)
        let controls: [PlanCheckControl] = panel.identity.payerChoice.options.map { .payer($0.payer) }
            + panel.question.options.map { .answer($0.answer) }
        XCTAssertFalse(controls.isEmpty)
        for control in controls {
            XCTAssertFalse(vm.enabled(control), "\(control)")
            await vm.perform(control)
        }
        XCTAssertEqual(vm.content, state.viewModel.content, "nothing was saved or read")
    }

    /// Yes, No and Not sure are each one saved choice for that reset, then read again.
    func testTheResetAnswerIsSaved() async throws {
        loads.current = "reset-question"
        let vm = model()
        await vm.idle(.claude)
        let reset = try XCTUnwrap(vm.panel?.limits.first { $0.limit.isWeekly }?.bars.last?.detail?.resets.first)
        let before = loads.calls
        await vm.answerReset(.denied, for: reset.reset)
        XCTAssertEqual(saved, [.resetAnswer(.denied, reset.reset)])
        XCTAssertEqual(loads.savedFor, [account])
        XCTAssertGreaterThan(loads.calls, before, "read again after the save")
    }

    // MARK: The popover line

    /// The line comes from the panel read for the account, with that account, and goes at once
    /// with an account change.
    func testTheLineFollowsThePanel() async throws {
        loads.current = "five-hour-you-pay"
        let vm = model()
        var published: [[Tool: PlanCheckPopoverLine]] = []
        vm.onLinesChanged = { published.append($0) }
        await vm.idle(.claude)
        let line = try XCTUnwrap(vm.lines[.claude])
        XCTAssertEqual(line.account, account)
        XCTAssertEqual(line.text, "Keep Plus for now")
        XCTAssertEqual(published.last, vm.lines)
        vm.accountChanged(.claude, to: AccountKey(rawValue: "claude:synthetic-b"))
        XCTAssertNil(vm.lines[.claude], "gone before any await")
        XCTAssertEqual(published.last, [:])
        await vm.idle(.claude)
        XCTAssertEqual(vm.lines[.claude]?.account, AccountKey(rawValue: "claude:synthetic-b"))
    }

    /// Under a `Consider …` heading the line carries the panel's reason (ruling 37); under a Keep,
    /// none.
    func testTheLineCarriesTheReason() async throws {
        let often = try XCTUnwrap(PlanCheckFixtures.fixture("max", table: table, choices: [.answer(.often)]))
        loads.panels["max-often"] = often.panel
        times["max-often"] = often.context.now
        loads.current = "max"
        let vm = model()
        await vm.idle(.claude)
        XCTAssertEqual(vm.lines[.claude]?.text, "Keep Max for now")
        XCTAssertNil(vm.lines[.claude]?.reason)
        loads.current = "max-often"
        await read(vm)
        let line = try XCTUnwrap(vm.lines[.claude])
        XCTAssertEqual(line.text, "Consider upgrading")
        XCTAssertNotNil(line.reason)
        XCTAssertEqual(line.reason, often.panel.popoverReason)
    }

    /// A kept panel has its line until its own `recheckAt`; past it, none.
    func testAKeptPanelLosesItsLine() async throws {
        loads.current = "five-hour-you-pay"
        let vm = model()
        await vm.idle(.claude)
        loads.fails = true
        vm.ask(.claude, .changed)
        await vm.idle(.claude)
        guard case .kept(let p, _, false) = vm.content else { return XCTFail("kept") }
        XCTAssertNotNil(vm.lines[.claude], "kept, not yet expired")
        await settle()
        clock.advance(p.recheckAt.timeIntervalSince(clock.now))
        await settle()
        await vm.idle(.claude)
        guard case .kept(_, let note, true) = vm.content else { return XCTFail("expired: \(vm.content)") }
        XCTAssertNil(vm.lines[.claude])
        // ui-review step 11: past its deadline it says it is a past result, and from when.
        XCTAssertTrue(note.hasPrefix("Past result · Last updated at "), note)
    }

    // MARK: The price

    /// `Use my price` on a Max account saves the form's settled tier with the price, so the price
    /// can't follow the account to the other known tier.
    func testUseMyPriceOnMaxSavesTheTier() async throws {
        loads.current = "max"
        let vm = model()
        await vm.idle(.claude)
        let form = try XCTUnwrap(vm.panel?.comparison?.priceForm)
        let tier = try XCTUnwrap(form.tier, "the fixture has a settled tier")
        vm.open(.comparison)
        vm.openPriceForm()
        vm.priceText = "180"
        await vm.useMyPrice()
        XCTAssertEqual(saved, [.price(amount: "180", currency: form.currency, rows: form.rows, word: form.word,
                                      tier: tier, payer: form.payer)])
    }

    /// Final review 1: a price typed for one plan is never saved for another. Read again under the
    /// open form, the plan is another one: the form closes, its text goes, nothing is saved.
    func testThePriceFormClosesWhenThePlanChanges() async throws {
        loads.current = "max"
        let vm = model()
        await vm.idle(.claude)
        vm.open(.comparison)
        vm.openPriceForm()
        XCTAssertEqual(vm.sheet, .price)
        vm.priceText = "99"
        loads.current = "fits"
        await read(vm)
        XCTAssertNotEqual(vm.sheet, .price, "the form for Max doesn't become one for another plan")
        await vm.useMyPrice()
        XCTAssertEqual(saved, [])
        XCTAssertEqual(vm.priceText, "", "the 99 typed for Max is gone")
    }

    /// Final review 1: the price is saved with the payer it was entered for.
    func testUseMyPriceSavesThePayer() async throws {
        loads.current = "max"
        let vm = model()
        await vm.idle(.claude)
        let form = try XCTUnwrap(vm.panel?.comparison?.priceForm)
        vm.open(.comparison)
        vm.openPriceForm()
        vm.priceText = "15"
        await vm.useMyPrice()
        guard case .price(_, _, _, _, _, let payer)? = saved.last else { return XCTFail("\(saved)") }
        XCTAssertEqual(payer, form.payer)
        XCTAssertNotNil(payer)
    }

    /// The selected tool's tab goes with no other to take its place: its sheet and notice go
    /// with it, and its old form saves nothing.
    func testTheLastToolGoingClosesItsSheet() async throws {
        loads.current = "max"
        let vm = model()
        await vm.idle(.claude)
        vm.setTools([.claude])
        vm.open(.comparison)
        vm.openPriceForm()
        XCTAssertEqual(vm.sheet, .price)
        vm.setTools([])
        XCTAssertNil(vm.sheet)
        XCTAssertNil(vm.notice)
        vm.priceText = "180"
        await vm.useMyPrice()
        XCTAssertEqual(saved, [], "no tab, no save")
    }

    // MARK: Copy

    func testCopyCopiesThePreview() async {
        let vm = model()
        await openRequest(vm)
        XCTAssertTrue(vm.canCopy)
        vm.copyMessage()
        XCTAssertEqual(copied, [vm.message!])
        XCTAssertTrue(vm.copied)
    }

    /// `Copied.` belongs to the exact text copied: a change to the draft ends it, and a copy the
    /// pasteboard didn't take never shows it.
    func testCopiedBelongsToTheTextCopied() async {
        let vm = model()
        await openRequest(vm)
        vm.copyMessage()
        XCTAssertTrue(vm.copied)
        vm.draft?.includeReadings = false
        XCTAssertFalse(vm.copied, "the preview is no longer what was copied")
        vm.draft?.includeReadings = true
        XCTAssertTrue(vm.copied, "the same text again is what was copied")
        loads.copyTakes = false
        vm.draft?.set(.postponedWork, true)
        vm.copyMessage()
        XCTAssertFalse(vm.copied, "a copy that didn't take says nothing")
    }

    /// Copy checks the clock itself: past the panel's `recheckAt` it is off before any timer fires.
    func testCopyChecksTheClock() async throws {
        let vm = model()
        await openRequest(vm)
        XCTAssertTrue(vm.canCopy)
        let p = try XCTUnwrap(vm.panel)
        clock.jump(p.recheckAt.timeIntervalSince(clock.now))
        XCTAssertFalse(vm.canCopy)
        vm.copyMessage()
        XCTAssertTrue(copied.isEmpty)
    }

    /// Copy stays off from a change until a read that started after it lands; an older read
    /// landing late does not bring it back, nor does a failed one.
    func testOnlyANewerReadAllowsCopy() async {
        let vm = model()
        await openRequest(vm)
        loads.holds = true
        vm.ask(.claude, .opened)
        while loads.gates.isEmpty { await Task.yield() }
        vm.ask(.claude, .changed)
        XCTAssertFalse(vm.canCopy)
        loads.releaseAll()
        while loads.gates.isEmpty { await Task.yield() }
        XCTAssertFalse(vm.canCopy, "the read that started before the change doesn't confirm")
        XCTAssertEqual(loads.calls, 3, "asked during the read: one more read after it")
        loads.releaseAll()
        await vm.idle(.claude)
        XCTAssertTrue(vm.canCopy, "the read after the change brings Copy back")

        loads.holds = false
        loads.fails = true
        vm.ask(.claude, .changed)
        await vm.idle(.claude)
        XCTAssertFalse(vm.canCopy, "a failed read leaves it off")
    }

    // MARK: Saves

    /// From the click until the read after the save is in, Copy is off; then the draft is rebuilt
    /// from what was read, never from what was shown before.
    func testCopyWaitsForTheReadAfterASave() async {
        loads.current = "monthly-company"
        let vm = model()
        await openRequest(vm)
        loads.saveHolds = true
        let save = Task { await vm.setShared(true) }
        while loads.saveGates.isEmpty { await Task.yield() }
        XCTAssertFalse(vm.canCopy, "off from the click")
        loads.current = "request-shared"
        loads.holds = true
        loads.releaseSave()
        while loads.gates.isEmpty { await Task.yield() }
        XCTAssertFalse(vm.canCopy, "off until the read after the save is in")
        XCTAssertNotEqual(vm.draftFacts, loads.panels["request-shared"]!.request!.facts)
        loads.releaseAll()
        await save.value
        XCTAssertEqual(vm.draftFacts, loads.panels["request-shared"]!.request!.facts)
        XCTAssertTrue(vm.canCopy)
    }

    /// `It’s shared` rebuilds the draft in place: the ask changes, the amount goes, the ticks stay.
    func testSharedRebuilds() async {
        loads.current = "monthly-company"
        let vm = model()
        await openRequest(vm)
        vm.draft?.set(.postponedWork, true)
        vm.draft?.usedAmount = 1_500
        loads.current = "request-shared"
        await vm.setShared(true)
        XCTAssertEqual(saved, [.shared(true)])
        XCTAssertFalse(vm.draftChanged)
        XCTAssertEqual(vm.draftFacts, loads.panels["request-shared"]!.request!.facts)
        XCTAssertNil(vm.draft?.usedAmount)
        XCTAssertEqual(vm.draft?.has(.postponedWork), true)
        XCTAssertTrue(vm.canCopy)

        // With a failed read after the save, the sheet stays, Copy stays off, and it says so.
        loads.fails = true
        await vm.setShared(false)
        XCTAssertEqual(vm.sheet, .request)
        XCTAssertFalse(vm.canCopy)
        XCTAssertEqual(vm.notice, PlanCheckDisplay.savedNotRead)

        // The next save that is read clears the notice.
        loads.fails = false
        loads.current = "monthly-company"
        await vm.setShared(false)
        XCTAssertNil(vm.notice, "no stale notice once a later save is read")
    }

    /// A failed save leaves what was shown, the draft included, and says so; Copy comes back.
    func testAFailedSaveKeepsWhatWasShown() async {
        loads.current = "monthly-company"
        let vm = model()
        await openRequest(vm)
        let facts = vm.draftFacts
        vm.draft?.set(.postponedWork, true)
        loads.saveFails = true
        await vm.setShared(true)
        XCTAssertEqual(vm.notice, PlanCheckDisplay.couldNotSave)
        XCTAssertEqual(vm.sheet, .request)
        XCTAssertFalse(vm.draftChanged)
        XCTAssertEqual(vm.draftFacts, facts)
        XCTAssertEqual(vm.draft?.has(.postponedWork), true)
        XCTAssertTrue(vm.canCopy, "nothing changed, so the confirmed facts stand")
    }

    func testSavedButNotRead() async {
        let vm = model()
        await vm.idle(.claude)
        loads.fails = true
        await vm.answer(.often)
        XCTAssertEqual(saved, [.answer(.often)])
        XCTAssertEqual(vm.notice, PlanCheckDisplay.savedNotRead)
        await settle()  // the timer’s task starts its wait
        XCTAssertEqual(clock.pending, [60], "the failed read after a save is tried again in a minute")
    }

    /// `Saved, but this page couldn’t update.` goes when a retry reads the saved change, with no
    /// other click.
    func testARetryEndsSavedButNotRead() async {
        loads.current = "monthly-company"
        let vm = model()
        await openRequest(vm)
        loads.fails = true
        await vm.setShared(true)
        XCTAssertEqual(vm.notice, PlanCheckDisplay.savedNotRead)
        loads.fails = false
        loads.current = "request-shared"
        clock.advance(60)
        await settle()
        await vm.idle(.claude)
        XCTAssertNil(vm.notice)
        XCTAssertEqual(vm.draftFacts, loads.panels["request-shared"]!.request!.facts)
        XCTAssertTrue(vm.canCopy)
    }

    /// A failed save keeps its own notice through a read that confirms: only `Saved, but…` goes.
    func testAFailedSaveNoticeStays() async {
        let vm = model()
        await vm.idle(.claude)
        loads.saveFails = true
        await vm.answer(.often)
        XCTAssertEqual(vm.notice, PlanCheckDisplay.couldNotSave)
        await read(vm)
        XCTAssertEqual(vm.notice, PlanCheckDisplay.couldNotSave)
    }

    /// Two `It’s shared` clicks; the first is written, the second refused. When the queue empties
    /// with the facts unconfirmed, they are read again: the draft follows what was saved.
    func testARefusedLastSaveReadsAgain() async {
        loads.current = "monthly-company"
        let vm = model()
        await openRequest(vm)
        loads.saveHolds = true
        let first = Task { await vm.setShared(true) }
        while loads.saveGates.isEmpty { await Task.yield() }
        let second = Task { await vm.setShared(true) }
        await settle()
        loads.current = "request-shared"
        loads.releaseSave()
        while loads.saveGates.isEmpty { await Task.yield() }
        loads.saveFails = true
        loads.releaseSave()
        _ = await (first.value, second.value)
        await vm.idle(.claude)
        XCTAssertTrue(vm.isConfirmed)
        XCTAssertEqual(vm.draftFacts, loads.panels["request-shared"]!.request!.facts)
        XCTAssertTrue(vm.canCopy)
    }

    /// Saves go one after another in the order clicked: an older answer is written before a newer
    /// `Clear`, never over it.
    func testSavesKeepTheirOrder() async {
        let vm = model()
        await vm.idle(.claude)
        loads.saveHolds = true
        let first = Task { await vm.answer(.often) }
        while loads.saveGates.isEmpty { await Task.yield() }
        let second = Task { await vm.answer(nil) }
        await settle()
        XCTAssertEqual(loads.saveGates.count, 1, "the second save waits for the first")
        loads.releaseSave()
        while loads.saveGates.isEmpty { await Task.yield() }
        loads.releaseSave()
        _ = await (first.value, second.value)
        XCTAssertEqual(saved, [.answer(.often), .answer(nil)])
        XCTAssertTrue(vm.isConfirmed)
    }

    /// A payer click shows at once, before its save returns, and the chips stay usable; a second
    /// click while the first is saving is shown and written last, so it wins.
    func testAPayerClickShowsAtOnceAndTheLastClickWins() async {
        loads.current = "monthly-company"
        let vm = model()
        await vm.idle(.claude)
        XCTAssertEqual(vm.payerChoice?.chosen, .company)
        loads.saveHolds = true
        let first = Task { await vm.perform(.payer(.developer)) }
        while loads.saveGates.isEmpty { await Task.yield() }
        XCTAssertEqual(vm.payerChoice?.chosen, .developer, "shown before the save returns")
        XCTAssertEqual(vm.payerChoice?.options.map(\.label), ["I pay", "My company"])
        XCTAssertEqual(vm.panel?.identity.payerChoice.chosen, .company, "nothing read yet")
        XCTAssertTrue(vm.enabled(.payer(.company)), "the chips stay usable while it saves")
        let second = Task { await vm.perform(.payer(.company)) }
        await settle()
        XCTAssertEqual(vm.payerChoice?.chosen, .company, "the last click shows")
        loads.current = "monthly-company-developer"
        loads.releaseSave()
        while loads.saveGates.isEmpty { await Task.yield() }
        XCTAssertEqual(vm.payerChoice?.chosen, .company, "a read of the first save doesn't undo the second click")
        loads.current = "monthly-company"
        loads.releaseSave()
        _ = await (first.value, second.value)
        await vm.idle(.claude)
        XCTAssertEqual(saved, [.payer(.developer), .payer(.company)])
        XCTAssertEqual(vm.payerChoice?.chosen, .company)
        XCTAssertEqual(vm.payerChoice, vm.panel?.identity.payerChoice, "the read shows what was saved")
    }

    /// Ruling 26 d: a payer click changes the chip, the suggestion with its button and the
    /// Overview in the same call, from the panel the last read worked out for that payer: nothing
    /// waits on the save or a read. The read after the save shows the same.
    func testAPayerClickChangesEverythingThatDependsOnItAtOnce() async {
        loads.current = "fits-company"
        loads.byPayer["fits-company"] = [.developer: "fits"]
        let company = loads.panels["fits-company"]!
        let mine = loads.panels["fits"]!
        XCTAssertNotEqual(company.advice, mine.advice, "the payer changes the suggestion")
        let vm = model()
        await vm.idle(.claude)
        let before = vm.overview
        XCTAssertEqual(vm.panel?.advice, company.advice)
        loads.saveHolds = true
        let reads = loads.calls
        vm.clickPayer(.developer)
        // No await between the click and these: the same frame.
        XCTAssertEqual(vm.payerChoice?.chosen, .developer)
        XCTAssertEqual(vm.panel?.advice, mine.advice, "the suggestion and its button")
        XCTAssertEqual(vm.panel?.heading, mine.heading)
        guard case .available(let shown) = vm.content else { return XCTFail("\(vm.content)") }
        XCTAssertEqual(shown.advice, mine.advice, "what the tab draws")
        XCTAssertEqual(vm.overview.cards.first?.payer?.chosen, .developer)
        XCTAssertNil(before.total, "a company plan counts toward no total")
        XCTAssertNotNil(vm.overview.total, "the Overview's total follows the click")
        XCTAssertEqual(loads.calls, reads, "nothing was read for it")
        while loads.saveGates.isEmpty { await Task.yield() }
        XCTAssertEqual(vm.panel?.advice, mine.advice, "still shown while it saves")
        loads.current = "fits"
        loads.releaseSave()
        await settle()
        await vm.idle(.claude)
        XCTAssertEqual(saved, [.payer(.developer)])
        XCTAssertEqual(vm.panel?.advice, mine.advice)
    }

    /// The same click refused: the chip and everything that followed it go back, with the notice.
    func testARefusedPayerClickPutsEverythingBack() async {
        loads.current = "fits-company"
        loads.byPayer["fits-company"] = [.developer: "fits"]
        let company = loads.panels["fits-company"]!
        let vm = model()
        await vm.idle(.claude)
        loads.saveHolds = true
        loads.saveFails = true
        vm.clickPayer(.developer)
        XCTAssertNotEqual(vm.panel?.advice, company.advice)
        while loads.saveGates.isEmpty { await Task.yield() }
        loads.releaseSave()
        await settle()
        await vm.idle(.claude)
        XCTAssertEqual(vm.payerChoice?.chosen, .company)
        XCTAssertEqual(vm.panel?.advice, company.advice)
        XCTAssertEqual(vm.notice, PlanCheckDisplay.couldNotSave)
    }

    /// A failed read keeps the result as read, never the panel a pending click showed: a second
    /// click back to the read payer shows that payer's advice at once (review-c9 must fix 2).
    func testAFailedReadAfterAPayerSaveKeepsTheReadAdvice() async {
        loads.current = "fits-company"
        loads.byPayer["fits-company"] = [.developer: "fits"]
        let company = loads.panels["fits-company"]!
        let mine = loads.panels["fits"]!
        let vm = model()
        await vm.idle(.claude)
        loads.fails = true
        vm.clickPayer(.developer)
        await settle()
        await vm.idle(.claude)
        guard case .kept = vm.content else { return XCTFail("\(vm.content)") }
        XCTAssertEqual(vm.payerChoice?.chosen, .developer, "saved, not yet read back")
        XCTAssertEqual(vm.panel?.advice, mine.advice)
        loads.saveHolds = true
        vm.clickPayer(.company)
        XCTAssertEqual(vm.payerChoice?.chosen, .company)
        XCTAssertEqual(vm.panel?.advice, company.advice, "the company's advice at once, not the other payer's")
        while loads.saveGates.isEmpty { await Task.yield() }
        loads.releaseSave()
        await settle()
    }

    /// A read that fails while a click is saving, then the save refused: everything goes back to
    /// the payer read, beside the notice.
    func testAFailedReadDuringAPayerSaveThenARefusedSavePutsEverythingBack() async {
        loads.current = "fits-company"
        loads.byPayer["fits-company"] = [.developer: "fits"]
        let company = loads.panels["fits-company"]!
        let vm = model()
        await vm.idle(.claude)
        let total = vm.overview.total
        loads.saveHolds = true
        vm.clickPayer(.developer)
        while loads.saveGates.isEmpty { await Task.yield() }
        loads.fails = true
        vm.ask(.claude, .changed)
        await settle()
        guard case .kept = vm.content else { return XCTFail("\(vm.content)") }
        loads.saveFails = true
        loads.releaseSave()
        await settle()
        XCTAssertEqual(vm.payerChoice?.chosen, .company)
        XCTAssertEqual(vm.panel?.advice, company.advice)
        XCTAssertEqual(vm.overview.total, total, "no total for a company plan")
        XCTAssertEqual(vm.notice, PlanCheckDisplay.couldNotSave)
    }

    /// A refused payer save puts the chip back to what was there, with the notice.
    func testARefusedPayerSavePutsTheChipBack() async {
        loads.current = "monthly-company"
        let vm = model()
        await vm.idle(.claude)
        loads.saveHolds = true
        loads.saveFails = true
        let click = Task { await vm.perform(.payer(.developer)) }
        while loads.saveGates.isEmpty { await Task.yield() }
        XCTAssertEqual(vm.payerChoice?.chosen, .developer)
        loads.releaseSave()
        _ = await click.value
        XCTAssertEqual(vm.payerChoice?.chosen, .company)
        XCTAssertEqual(vm.notice, PlanCheckDisplay.couldNotSave)
    }

    /// A saved choice re-evaluates what was last read; a poll, an opening and an account change
    /// read the store.
    func testAChoiceReEvaluatesAndAPollReadsTheStore() async {
        loads.current = "monthly-company"
        let loads = self.loads!
        clock = PlanCheckManualClock(times["monthly-company"]!)
        var kinds: [String] = []
        let vm = PlanCheckViewModel(
            tools: [.claude], selected: .claude,
            load: { _, _ in await MainActor.run { kinds.append("full") }; return try await loads.load() },
            restate: { _, _ in await MainActor.run { kinds.append("restate") }; return try await loads.load() },
            save: { _, account, choice in try await loads.save(choice, account: account) },
            copy: { _ in true }, clock: clock.clock)
        vm.accountChanged(.claude, to: account)
        await vm.idle(.claude)
        await vm.perform(.payer(.developer))
        await vm.idle(.claude)
        await vm.answer(.often)
        await vm.idle(.claude)
        vm.ask(.claude, .runWritten)
        await vm.idle(.claude)
        await vm.setShared(true)
        await vm.idle(.claude)
        vm.ask(.claude, .opened)
        await vm.idle(.claude)
        XCTAssertEqual(kinds, ["full", "restate", "restate", "full", "restate", "full"])
    }

    /// A press never cancels or delays a full read already scheduled: a run written 20 seconds
    /// after the last read waits for the minute; an answer saved meanwhile re-evaluates the
    /// record at once, and the held-back full read is still made when it falls due.
    func testAPressKeepsAHeldBackFullRead() async {
        loads.current = "weekly-company-blocked"
        let loads = self.loads!
        clock = PlanCheckManualClock(times["weekly-company-blocked"]!)
        var kinds: [String] = []
        let vm = PlanCheckViewModel(
            tools: [.claude], selected: .claude,
            load: { _, _ in await MainActor.run { kinds.append("full") }; return try await loads.load() },
            restate: { _, _ in await MainActor.run { kinds.append("restate") }; return try await loads.load() },
            save: { _, account, choice in try await loads.save(choice, account: account) },
            copy: { _ in true }, clock: clock.clock)
        vm.throttleRunWrites = true
        vm.accountChanged(.claude, to: account)
        await vm.idle(.claude)
        vm.ask(.claude, .runWritten)
        await vm.idle(.claude)
        await settle()
        let deadline = clock.pending
        clock.advance(20)
        vm.ask(.claude, .runWritten)
        await settle()
        XCTAssertEqual(kinds, ["full", "full"], "the second run write waits for the minute")
        loads.current = "weekly-company-answered"
        await vm.press(.answer(.often))?.value
        await vm.idle(.claude)
        await settle()
        XCTAssertEqual(kinds, ["full", "full", "restate"])
        XCTAssertEqual(vm.panel, loads.panels["weekly-company-answered"])
        XCTAssertFalse(vm.isConfirmed, "the run written is not read yet")
        // The deadline the last full read set is still there, no later.
        for delay in deadline { XCTAssertTrue(clock.pending.contains { $0 <= delay - 20 }, "\(clock.pending)") }
        clock.advance(40)
        await settle()
        await vm.idle(.claude)
        XCTAssertEqual(kinds, ["full", "full", "restate", "full"], "the held-back full read, on time")
        XCTAssertTrue(vm.isConfirmed)
    }

    /// A → B → A while `It’s shared` is written for A: once it lands, A's facts are read again, so
    /// a request opened then is built from them and Copy waits for that read.
    func testASaveAcrossTwoSwitchesIsReadAgain() async {
        loads.current = "monthly-company"
        let vm = model()
        await openRequest(vm)
        vm.closeAllSheets()
        loads.saveHolds = true
        let save = Task { await vm.setShared(true) }
        while loads.saveGates.isEmpty { await Task.yield() }
        vm.accountChanged(.claude, to: AccountKey(rawValue: "claude:synthetic-b"))
        vm.accountChanged(.claude, to: account)
        await vm.idle(.claude)
        loads.current = "request-shared"
        loads.releaseSave()
        _ = await save.value
        await settle()
        await vm.idle(.claude)
        vm.open(.request)
        await vm.idle(.claude)
        XCTAssertEqual(vm.draftFacts, loads.panels["request-shared"]!.request!.facts)
        XCTAssertTrue(vm.canCopy)
    }

    /// A choice clicked for account A is written to A after a switch, and the screen doesn't act on
    /// it: no notice, no draft and no read for B because of it.
    func testAChoiceBelongsToTheAccountItWasClickedFor() async {
        let vm = model()
        await vm.idle(.claude)
        loads.saveHolds = true
        let save = Task { await vm.choose(.answer(.often)) }
        while loads.saveGates.isEmpty { await Task.yield() }
        let b = AccountKey(rawValue: "claude:synthetic-b")
        vm.accountChanged(.claude, to: b)
        await vm.idle(.claude)
        let reads = loads.calls
        loads.saveFails = true
        loads.releaseSave()
        let acted = await save.value
        XCTAssertFalse(acted)
        XCTAssertNil(vm.notice, "a failure for A isn't shown on B")
        XCTAssertEqual(loads.calls, reads, "no read for B because of A's save")
        XCTAssertTrue(vm.isConfirmed)

        loads.saveFails = false
        loads.saveHolds = true
        let next = Task { await vm.answer(.once) }
        while loads.saveGates.isEmpty { await Task.yield() }
        vm.accountChanged(.claude, to: account)
        await vm.idle(.claude)
        loads.releaseSave()
        _ = await next.value
        XCTAssertEqual(loads.savedFor, [b], "written to the account it was clicked for")
    }

    // MARK: The sheet

    /// The facts change from outside, the payer the same: the draft ends, and only `Start again`
    /// or `Done` is left. (Another payer rebuilds it: `testAPayerChangeRebuildsTheRequest`.)
    func testADraftDiesWithItsFacts() async {
        let vm = model()
        await openRequest(vm)
        let answered = loads.panels["weekly-company-answered"]!.request!.facts
        XCTAssertEqual(answered.payer, vm.draftFacts?.payer)
        XCTAssertNotEqual(answered, vm.draftFacts)
        loads.current = "weekly-company-answered"
        vm.ask(.claude, .changed)
        await vm.idle(.claude)
        XCTAssertTrue(vm.draftChanged)
        XCTAssertFalse(vm.canCopy)
        XCTAssertTrue(vm.canStartAgain)
        vm.startAgain()
        XCTAssertFalse(vm.draftChanged)
        XCTAssertEqual(vm.draftFacts, answered)
        XCTAssertTrue(vm.canCopy)
    }

    /// Equal facts after a confirmed read leave the draft alone.
    func testEqualFactsKeepTheDraft() async {
        let vm = model()
        await openRequest(vm)
        vm.draft?.set(.postponedWork, true)
        vm.ask(.claude, .changed)
        await vm.idle(.claude)
        XCTAssertFalse(vm.draftChanged)
        XCTAssertEqual(vm.draft?.has(.postponedWork), true)
    }

    /// A request that goes leaves `changed` with `Done` alone, never a blank sheet.
    func testARequestThatGoesShowsChanged() async {
        XCTAssertNil(loads.panels["room-to-spare"]!.request)
        let vm = model()
        await openRequest(vm)
        loads.current = "room-to-spare"
        vm.ask(.claude, .changed)
        await vm.idle(.claude)
        XCTAssertEqual(vm.sheet, .request)
        XCTAssertTrue(vm.draftChanged)
        XCTAssertFalse(vm.canStartAgain, "nothing to start again")
        vm.startAgain()
        XCTAssertNil(vm.sheet)
    }

    /// Compare plans stays open through a read to a panel with no suggestion; a price form whose
    /// panel names no plan closes.
    func testAComparisonStaysAndAPriceFormThatGoesCloses() async {
        XCTAssertNil(loads.panels["fits"]!.comparison)
        XCTAssertNil(loads.panels["nothing-read"]!.priceForm)
        loads.current = "five-hour-you-pay"
        let vm = model()
        await vm.idle(.claude)
        vm.open(.comparison)
        loads.current = "fits"
        vm.ask(.claude, .changed)
        await vm.idle(.claude)
        XCTAssertEqual(vm.sheet, .comparison)
        XCTAssertNotNil(vm.compareSheet)
        vm.openPriceForm()
        XCTAssertEqual(vm.sheet, .price)
        loads.current = "nothing-read"
        vm.ask(.claude, .changed)
        await vm.idle(.claude)
        XCTAssertNil(vm.sheet)
    }

    // MARK: The company request

    /// Another payer rebuilds the open request from the new facts: the edited ask, a used amount
    /// and the copy go, and the sheet never shows the changed state while a request remains.
    func testAPayerChangeRebuildsTheRequest() async throws {
        loads.current = "monthly-company"
        let vm = model()
        await openRequest(vm)
        XCTAssertEqual(vm.draftFacts?.payer, .company)
        vm.editAsk("Could you raise it a lot?")
        XCTAssertEqual(vm.askText, "Could you raise it a lot?")
        loads.current = "monthly-company-developer"
        vm.ask(.claude, .changed)
        await vm.idle(.claude)
        XCTAssertEqual(vm.sheet, .request)
        XCTAssertFalse(vm.draftChanged)
        XCTAssertEqual(vm.draftFacts?.payer, .developer)
        XCTAssertNil(vm.draft?.editedAsk)
        XCTAssertEqual(vm.askText, "Hi,\n\nMy Codex monthly limit was reached in January and February. Could you raise the monthly limit on Codex?\n\nThanks!")
    }

    /// Another account closes the request at once; its own request starts with its own facts.
    func testAnAccountChangeClearsTheRequest() async throws {
        let vm = model()
        await openRequest(vm)
        vm.editAsk("About my seat")
        let first = try XCTUnwrap(vm.draftFacts)
        loads.current = "company-paid"
        vm.accountChanged(.claude, to: AccountKey(rawValue: "claude:synthetic-b"))
        XCTAssertNil(vm.sheet)
        XCTAssertNil(vm.draft)
        XCTAssertNil(vm.draftFacts)
        await openRequest(vm)
        let second = try XCTUnwrap(vm.draftFacts)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(second, loads.panels["company-paid"]!.request!.facts, "only the new account's facts")
        XCTAssertNil(vm.draft?.editedAsk)
        XCTAssertFalse(vm.message?.contains("About my seat") ?? true)
    }

    /// An empty ask can't be copied; an edited one is copied exactly as shown, and nothing is sent.
    func testAnEditedAskIsCopiedAsShown() async throws {
        loads.current = "fits-company"
        let vm = model()
        await vm.idle(.claude)
        XCTAssertEqual(vm.panel?.advice, .link(note: nil, label: "Write to your admin", opens: .request))
        await openRequest(vm)
        XCTAssertEqual(vm.message, PlanCheckCompanyRequestTests.neutralMessage)
        XCTAssertTrue(vm.canCopy)
        vm.editAsk("   ")
        XCTAssertFalse(vm.canCopy)
        vm.copyMessage()
        XCTAssertEqual(copied, [])
        vm.editAsk("Which limits apply to me?")
        vm.copyMessage()
        XCTAssertEqual(copied, ["Which limits apply to me?"])
        XCTAssertTrue(vm.copied)
        XCTAssertEqual(saved, [], "nothing is sent or stored")
    }

    /// The sentence of what happened stays under the readings box after an edit elsewhere in the
    /// message: unticked, the copy holds the developer's words and no figure; ticked again, the
    /// sentence is back where it was (review-c9 must fix 1).
    func testAnEditKeepsWhatHappenedUnderTheReadingsBox() async throws {
        let vm = model()
        await openRequest(vm)
        let happened = try XCTUnwrap(vm.draftFacts?.happened)
        XCTAssertTrue(vm.askText.contains(happened))
        vm.editAsk(vm.askText.replacingOccurrences(of: "Hi,", with: "Hi Alex,"))
        vm.draft?.includeReadings = false
        XCTAssertEqual(vm.askText, """
            Hi Alex,

            Could you check which Claude seat I have, and whether a larger one is available?

            Thanks!
            """)
        vm.copyMessage()
        XCTAssertEqual(copied, [vm.askText])
        XCTAssertNil(copied.first?.rangeOfCharacter(from: .decimalDigits), copied.first ?? "")
        vm.draft?.includeReadings = true
        XCTAssertTrue(vm.askText.hasPrefix("Hi Alex,\n\n" + happened + " Could you check"), vm.askText)
        // Unticked and edited again: the developer's words stay, the sentence comes back in place.
        vm.draft?.includeReadings = false
        vm.editAsk(vm.askText.replacingOccurrences(of: "Thanks!", with: "Thanks a lot!"))
        XCTAssertFalse(vm.askText.contains(happened))
        vm.draft?.includeReadings = true
        XCTAssertEqual(vm.askText, "Hi Alex,\n\n" + happened
                       + " Could you check which Claude seat I have, and whether a larger one is available?\n\nThanks a lot!")
    }

    // MARK: Compare plans

    /// The selection is kept across ranges, reads and the price form; each opening, and another
    /// account, starts from the current plan and eight weeks.
    func testTheComparisonKeepsItsSelectionAcrossRanges() async throws {
        loads.current = "max"
        let vm = model()
        await vm.idle(.claude)
        vm.open(.comparison)
        XCTAssertNil(vm.compareTarget)
        XCTAssertEqual(vm.compareSheet?.selected, "Current plan")
        vm.setComparePercent(75.4)
        XCTAssertEqual(vm.compareTarget, .custom(percent: 75))
        for range in [PlanComparison.Range.four, .twelve, .eight, .four] {
            vm.setCompareRange(range)
            XCTAssertEqual(vm.compareTarget, .custom(percent: 75), "\(range)")
            XCTAssertEqual(vm.compareSheet?.value, "75%")
            XCTAssertEqual(vm.compareSheet?.range, range)
            XCTAssertEqual(vm.compareSheet?.limits.first?.rows.count, range.rawValue)
        }
        await read(vm)
        XCTAssertEqual(vm.compareSheet?.value, "75%", "a read keeps it")
        vm.openPriceForm()
        vm.closeSheet()
        XCTAssertEqual(vm.sheet, .comparison)
        XCTAssertEqual([vm.compareSheet?.value, vm.compareSheet?.range.rawValue.description], ["75%", "4"])
        vm.closeAllSheets()
        vm.open(.comparison)
        XCTAssertNil(vm.compareTarget, "a new opening starts from the current plan")
        XCTAssertEqual(vm.compareRange, .eight)
        vm.setComparePercent(40)
        vm.accountChanged(.claude, to: AccountKey(rawValue: "claude:synthetic-b"))
        XCTAssertNil(vm.sheet)
        await vm.idle(.claude)
        vm.open(.comparison)
        XCTAssertNil(vm.compareTarget)
        XCTAssertEqual(vm.compareSheet?.selected, "Current plan")
    }

    /// Compare plans is offered for every account with readings: beside a suggestion that opens
    /// something else, or none at all.
    func testCompareIsOfferedForEveryAccount() async throws {
        for name in ["fits", "nothing-read", "company-paid", "weekly-company-blocked", "codex-two-weeks", "reset-question"] {
            let p = try XCTUnwrap(loads.panels[name])
            XCTAssertEqual(p.compare, "Compare plans", name)
        }
        if case .shown(let s) = loads.panels["five-hour-you-pay"]!.advice { XCTAssertEqual(s.opens, .comparison) }
        XCTAssertNil(loads.panels["five-hour-you-pay"]!.compare, "its suggestion's own button opens it")
        loads.current = "fits"
        let vm = model()
        await vm.idle(.claude)
        vm.open(.comparison)
        XCTAssertEqual(vm.sheet, .comparison)
    }

    /// A failed read with nothing to keep, or a rule 6 panel, closes the comparison.
    func testAFailedReadClosesTheComparison() async {
        loads.current = "blocked-credit-limit"
        let vm = model()
        await vm.idle(.claude)
        XCTAssertEqual(vm.panel?.conclusionKey, "rule_6")
        vm.open(.comparison)
        if vm.sheet == nil { vm.open(.request) }
        XCTAssertNotNil(vm.sheet)
        loads.fails = true
        vm.ask(.claude, .changed)
        await vm.idle(.claude)
        XCTAssertEqual(vm.content, .failed)
        XCTAssertTrue(vm.sheet == nil || vm.draftChanged, "closed, or changed with Done: never blank")
    }

    /// A first failed read past the panel's own `recheckAt` keeps it as history: an open request
    /// shows `changed`, not the old draft.
    func testAnExpiredFirstFailureEndsTheDraft() async throws {
        let vm = model()
        await openRequest(vm)
        let p = try XCTUnwrap(vm.panel)
        clock.jump(p.recheckAt.timeIntervalSince(clock.now) + 1)
        loads.fails = true
        vm.ask(.claude, .changed)
        await vm.idle(.claude)
        guard case .kept(_, _, true) = vm.content else { return XCTFail("kept and expired: \(vm.content)") }
        XCTAssertTrue(vm.draftChanged)
        XCTAssertFalse(vm.canStartAgain)
    }

    /// A kept panel past its own `recheckAt` is history only; rule 6 gives way to the failed state.
    func testAKeptPanelExpires() async throws {
        let vm = model()
        await vm.idle(.claude)
        loads.fails = true
        vm.ask(.claude, .changed)
        await vm.idle(.claude)
        guard case .kept(let p, _, false) = vm.content else { return XCTFail("kept") }
        vm.open(.comparison)
        let shown = vm.sheet
        // The kept panel's own deadline comes before the retry: it expires then, and reads again.
        let left = p.recheckAt.timeIntervalSince(clock.now)
        await settle()  // the timer’s task starts its wait
        XCTAssertEqual(clock.pending, [min(60, left)])
        clock.advance(left)
        await settle()
        await vm.idle(.claude)
        guard case .kept(_, _, true) = vm.content else { return XCTFail("expired: \(vm.content)") }
        XCTAssertFalse(vm.isCurrent)
        if shown != nil { XCTAssertNil(vm.sheet) }
        vm.open(.request)
        XCTAssertNil(vm.sheet, "no request from history")

        loads.current = "blocked-credit-limit"
        loads.fails = false
        await read(vm)
        loads.fails = true
        await read(vm)
        XCTAssertEqual(vm.content, .failed, "rule 6 isn't kept")
    }

    /// An overview card never shows a kept result as current. Kept, it says so;
    /// past its own deadline, the card says the read failed instead of the old heading, also
    /// while the other tool is selected.
    func testTheOverviewMarksAKeptResult() async throws {
        loads.current = "fits"
        let vm = model()
        await vm.idle(.claude)
        let heading = try XCTUnwrap(vm.panel?.heading)
        XCTAssertEqual(vm.overview(.claude).heading, heading)
        XCTAssertNil(vm.overview(.claude).note)
        loads.fails = true
        vm.ask(.claude, .changed)
        await vm.idle(.claude)
        guard case .kept(let p, let note, false) = vm.content else { return XCTFail("kept") }
        vm.select(.codex)
        XCTAssertEqual(vm.overview(.claude).heading, heading)
        XCTAssertEqual(vm.overview(.claude).note, note, "kept, and said so on its card")
        clock.advance(p.recheckAt.timeIntervalSince(clock.now))
        await settle()
        await vm.idle(.claude)
        guard case .kept(_, _, true)? = vm.contents[.claude] else { return XCTFail("expired") }
        XCTAssertEqual(vm.overview(.claude).heading, PlanCheckDisplay.couldNotRead, "the expired heading is gone")
        XCTAssertNil(vm.overview(.claude).note)
        XCTAssertEqual(vm.overview(.codex).heading, PlanCheckDisplay.reading)
    }

    // MARK: Reading

    /// A → B → A: what was started for the first A is dropped, and the panel goes at once.
    func testAnAccountSwitchDropsALateLoad() async {
        let vm = model()
        await openRequest(vm)
        loads.holds = true
        vm.ask(.claude, .changed)
        while loads.gates.isEmpty { await Task.yield() }
        vm.accountChanged(.claude, to: AccountKey(rawValue: "claude:synthetic-b"))
        XCTAssertEqual(vm.content, .loading)
        XCTAssertNil(vm.sheet)
        XCTAssertNil(vm.draft)
        loads.current = "blocked-credit-limit"
        vm.accountChanged(.claude, to: account)
        // One read at a time: the late load for the first A ends, and the next starts.
        loads.releaseFirst()
        while loads.gates.isEmpty { await Task.yield() }
        XCTAssertEqual(vm.content, .loading, "the late load for the first A is dropped")
        loads.holds = false
        loads.releaseAll()
        await vm.idle(.claude)
        XCTAssertEqual(vm.panel, loads.panels["blocked-credit-limit"])
        XCTAssertEqual(loads.calls, 3, "the first read, the late one, and one for the live account: not one for each switch")
    }

    /// The deadline is the panel's `recheckAt`, used once: at it, one read, then the next panel's.
    func testTheDeadline() async throws {
        loads.current = "blocked-now"
        let vm = model()
        await vm.idle(.claude)
        let p = try XCTUnwrap(vm.panel)
        let left = p.recheckAt.timeIntervalSince(clock.now)
        await settle()  // the timer’s task starts its wait
        XCTAssertEqual(clock.pending, [left])
        clock.advance(left - 1)
        await settle()
        XCTAssertEqual(loads.calls, 1, "not before recheckAt")
        clock.advance(1)
        await settle()
        await vm.idle(.claude)
        XCTAssertEqual(loads.calls, 2, "read at recheckAt")
        await settle()  // the timer’s task starts its wait
        XCTAssertTrue(clock.pending.isEmpty, "the same panel again: its deadline was used")
        await settle()
        XCTAssertEqual(loads.calls, 2, "no loop of reads on an overdue panel")
    }

    /// A read that starts just before the deadline and ends just after it was made before the
    /// deadline: it is read once more at once, then not again.
    func testAReadAcrossItsDeadlineReadsAgain() async throws {
        loads.current = "blocked-now"
        let vm = model()
        await vm.idle(.claude)
        let p = try XCTUnwrap(vm.panel)
        clock.advance(p.recheckAt.timeIntervalSince(clock.now) - 0.1)
        await settle()
        XCTAssertEqual(loads.calls, 1)
        loads.holds = true
        vm.ask(.claude, .opened)
        while loads.gates.isEmpty { await Task.yield() }
        clock.jump(0.3)
        loads.holds = false
        loads.releaseAll()
        await settle()
        await vm.idle(.claude)
        XCTAssertEqual(loads.calls, 3, "read once more: the deadline came during the read")
        await settle()  // the timer’s task starts its wait
        XCTAssertTrue(clock.pending.isEmpty)
        await settle()
        XCTAssertEqual(loads.calls, 3)
    }

    /// A failed read with nothing to keep is tried again after a minute, then every ten.
    func testAFailedReadIsTriedAgain() async {
        loads.fails = true
        let vm = model()
        await vm.idle(.claude)
        XCTAssertEqual(vm.content, .failed)
        await settle()  // the timer’s task starts its wait
        XCTAssertEqual(clock.pending, [60])
        clock.advance(59)
        await settle()
        XCTAssertEqual(loads.calls, 1)
        clock.advance(1)
        await settle()
        await vm.idle(.claude)
        XCTAssertEqual(loads.calls, 2)
        await settle()  // the timer’s task starts its wait
        XCTAssertEqual(clock.pending, [600])
        loads.fails = false
        clock.advance(600)
        await settle()
        await vm.idle(.claude)
        XCTAssertEqual(loads.calls, 3)
        XCTAssertEqual(vm.panel, loads.panels["weekly-company-blocked"])
    }

    /// Many writes during one read give one more read, not one each.
    func testCoalesced() async {
        loads.holds = true
        let vm = model()
        while loads.gates.isEmpty { await Task.yield() }
        vm.ask(.claude, .runWritten)
        vm.ask(.claude, .runWritten)
        vm.ask(.claude, .changed)
        loads.holds = false
        loads.releaseAll()
        await vm.idle(.claude)
        XCTAssertEqual(loads.calls, 2)
        XCTAssertTrue(vm.isConfirmed)
    }

    /// A wake reads again, and Copy is off until that read is done.
    func testAWakeReadsAgain() async {
        let vm = model()
        await openRequest(vm)
        loads.holds = true
        vm.wake()
        XCTAssertFalse(vm.canCopy)
        while loads.gates.isEmpty { await Task.yield() }
        loads.holds = false
        loads.releaseAll()
        await vm.idle(.claude)
        XCTAssertTrue(vm.canCopy)
    }

    /// The reader works with the window closed: the popover line needs its result. No window was
    /// ever opened here.
    func testItReadsWithTheWindowClosed() async {
        let vm = model()
        await vm.idle(.claude)
        XCTAssertEqual(loads.calls, 1, "the account's first read")
        vm.ask(.claude, .runWritten)
        await vm.idle(.claude)
        vm.wake()
        await vm.idle(.claude)
        XCTAssertEqual(loads.calls, 3)
        XCTAssertTrue(vm.isConfirmed)
    }

    /// Slow reads after run writes wait a minute; the last write is always read.
    func testRunWritesWaitAMinute() async {
        let vm = model()
        vm.throttleRunWrites = true
        await vm.idle(.claude)
        vm.ask(.claude, .runWritten)
        await vm.idle(.claude)
        vm.ask(.claude, .runWritten)
        vm.ask(.claude, .runWritten)
        await settle()
        XCTAssertEqual(loads.calls, 2, "the later writes wait")
        XCTAssertFalse(vm.isConfirmed)
        clock.advance(60)
        await settle()
        await vm.idle(.claude)
        XCTAssertEqual(loads.calls, 3, "one read a minute on, for both")
        XCTAssertTrue(vm.isConfirmed)
    }

    /// A clock set back half an hour after a read doesn't hold the next run write's read for half
    /// an hour: that read counts as a minute old.
    func testAClockSetBackDoesNotStretchTheWait() async {
        let vm = model()
        vm.throttleRunWrites = true
        await vm.idle(.claude)
        vm.ask(.claude, .runWritten)
        await vm.idle(.claude)
        XCTAssertEqual(loads.calls, 2)
        clock.jump(-1_800)
        vm.ask(.claude, .runWritten)
        await settle()
        await vm.idle(.claude)
        XCTAssertEqual(loads.calls, 3, "read at once")
    }

    /// Opening a request reads at once rather than after a held-back write.
    func testOpeningARequestReadsAtOnce() async {
        let vm = model()
        vm.throttleRunWrites = true
        await vm.idle(.claude)
        vm.ask(.claude, .runWritten)
        await vm.idle(.claude)
        vm.ask(.claude, .runWritten)
        await settle()
        XCTAssertEqual(loads.calls, 2)
        vm.open(.request)
        await vm.idle(.claude)
        XCTAssertEqual(loads.calls, 3)
        XCTAssertTrue(vm.canCopy)
        clock.advance(60)
        await settle()
        XCTAssertEqual(loads.calls, 3, "the held-back read was replaced, not added")
    }

    /// A read held back by the one-a-minute rule is made when it falls due, window or not.
    func testAHeldBackReadIsMadeWhenItFallsDue() async {
        let vm = model()
        vm.throttleRunWrites = true
        await vm.idle(.claude)
        vm.ask(.claude, .runWritten)
        await vm.idle(.claude)
        vm.ask(.claude, .runWritten)
        await settle()
        XCTAssertEqual(loads.calls, 2)
        clock.advance(60)
        await settle()
        await vm.idle(.claude)
        XCTAssertEqual(loads.calls, 3)
        XCTAssertTrue(vm.isConfirmed)
    }

    /// An account change replaces a held-back read.
    func testAnAccountChangeReplacesAHeldBackRead() async {
        let vm = model()
        vm.throttleRunWrites = true
        await vm.idle(.claude)
        vm.ask(.claude, .runWritten)
        await vm.idle(.claude)
        vm.ask(.claude, .runWritten)
        vm.accountChanged(.claude, to: AccountKey(rawValue: "claude:synthetic-b"))
        await vm.idle(.claude)
        XCTAssertEqual(loads.calls, 3)
        clock.advance(60)
        await settle()
        XCTAssertEqual(loads.calls, 3)
    }

    /// A change that turns Copy off is published, so the button follows it.
    func testAChangeIsPublished() async {
        let vm = model()
        await openRequest(vm)
        var published = 0
        let sink = vm.objectWillChange.sink { published += 1 }
        vm.ask(.claude, .changed)
        XCTAssertGreaterThan(published, 0)
        sink.cancel()
        await vm.idle(.claude)
    }

    /// A new conclusion is said for the tool shown only, never for the other one.
    func testOnlyTheToolShownIsAnnounced() async {
        let vm = model()
        await vm.idle(.claude)
        vm.accountChanged(.codex, to: AccountKey(rawValue: "codex:synthetic-a"))
        await vm.idle(.codex)
        loads.current = "blocked-credit-limit"
        vm.ask(.codex, .changed)
        await vm.idle(.codex)
        XCTAssertNil(vm.announcement, "Codex changed while Claude is shown")
        vm.ask(.claude, .changed)
        await vm.idle(.claude)
        XCTAssertEqual(vm.announcement, loads.panels["blocked-credit-limit"]!.heading)
    }

    func testFailedWrite() async {
        let vm = model()
        await vm.idle(.claude)
        loads.saveFails = true
        await vm.answer(.often)
        XCTAssertEqual(vm.notice, PlanCheckDisplay.couldNotSave)
    }

    /// Hiding saves Not now only where the link is offered (ruling 33 e); Undo always saves.
    func testNotNowAndUndo() async throws {
        let vm = model()
        await vm.idle(.claude)
        let p = try XCTUnwrap(vm.panel)
        await vm.notNow()
        await vm.undoNotNow()
        let hid: [PlanCheckChoice] = p.hideOffered(current: true)
            ? [.notNow(conclusion: p.conclusionKey, stopRunID: p.stopRunID)] : []
        XCTAssertEqual(saved, hid + [.undoNotNow], p.recommendation.heading)
    }

    func testWhoPaysFlips() async {
        let vm = model()
        await vm.idle(.claude)
        await vm.flipPayer()
        XCTAssertEqual(saved, [.payer(.developer)], "Company pays (assumed) flips to You pay")
    }

    func testThePriceForm() async {
        loads.current = "five-hour-you-pay"
        let vm = model()
        await vm.idle(.claude)
        vm.open(.comparison)
        vm.openPriceForm()
        for bad in ["0", "18,5", "18.505", "1.8.5", "$18", "18 dollars", ",18"] {
            vm.priceText = bad
            await vm.useMyPrice()
            XCTAssertEqual(vm.priceError, "Enter an amount above 0.", bad)
        }
        XCTAssertTrue(saved.isEmpty)
        vm.priceText = "18.50"
        await vm.useMyPrice()
        XCTAssertEqual(saved, [.price(amount: "18.5", currency: "USD", rows: ["codex-plus"], word: "plus", payer: .developer)])
        XCTAssertEqual(vm.sheet, .comparison)
    }
}

/// The amount: a typed one above the current limit, an estimate, and an edit that drops it.
@MainActor
final class PlanCheckAmountTests: XCTestCase {

    private func model(_ name: String) throws -> PlanCheckViewModel {
        FixtureTimeZone.pin(self)
        let state = try XCTUnwrap(PlanCheckPreviews.state(name, table: PlanCheckTestTable.load()))
        state.viewModel.open(.request)
        return state.viewModel
    }

    func testTheEstimate() throws {
        let vm = try model("request-amount")
        let amount = try XCTUnwrap(vm.draftFacts?.amount)
        XCTAssertEqual(amount.estimate, "At January’s pace, a full month would be about 2,583 credits. Rounded up to 2,600 credits.")
        // The day a person counts: Jan 25 is day 25, though 24 days and some hours had passed.
        XCTAssertEqual(amount.basis, "From 2,000 credits on Jan 25, day 25 of 31. Actual use may differ.")
        vm.useSuggestedAmount()
        XCTAssertEqual(vm.draft?.amountText, "2,600", "the field holds the number alone")
        vm.useTypedAmount()
        XCTAssertNil(vm.amountError, "Use takes back what the suggestion wrote")
        XCTAssertEqual(vm.draft?.usedAmount, 2_600)
        XCTAssertEqual(vm.message?.components(separatedBy: "\n\n").dropFirst().first,
                       "My Codex monthly limit was reached in January and February. Could you raise the monthly limit on Codex to 2,600 credits?")
    }

    /// Final review 9: 2,600 used, then the ask edited to 3,000. The labels no longer name an
    /// amount the text doesn't ask for: the amount goes, the edited text stays.
    func testEditingTheAskDropsTheUsedAmount() throws {
        let vm = try model("request-amount")
        vm.useSuggestedAmount()
        XCTAssertEqual(vm.draft?.usedAmount, 2_600)
        let edited = "Hi, could you raise the monthly limit on Codex to 3,000 credits?"
        vm.editAsk(edited)
        XCTAssertNil(vm.draft?.usedAmount, "no label says the message asks for 2,600")
        XCTAssertEqual(vm.draft?.editedAsk, edited, "the developer's text is kept")
        XCTAssertEqual(vm.message?.components(separatedBy: "\n\n").first, edited)
        XCTAssertFalse(vm.message?.contains("2,600") ?? true)
    }

    /// A suggested amount is always above the limit the account has now, in every fixture.
    func testASuggestedAmountIsAboveTheCurrentLimit() throws {
        FixtureTimeZone.pin(self)
        var seen = 0
        for f in PlanCheckFixtures.all(table: try PlanCheckTestTable.load()) {
            guard let amount = f.panel.request?.facts.amount, let suggested = amount.suggested else { continue }
            seen += 1
            XCTAssertGreaterThan(suggested, amount.currentLimit, f.name)
        }
        XCTAssertGreaterThan(seen, 0)
        // monthly-company already has 1,300 credits and is offered no amount at that figure.
        let company = try XCTUnwrap(PlanCheckFixtures.fixture("monthly-company", table: PlanCheckTestTable.load()))
        XCTAssertNil(company.panel.request?.facts.amount?.suggested)
        XCTAssertEqual(company.panel.request?.facts.amount?.currentLimit, 1_300)
    }

    func testATypedAmountMustBeAboveTheLimit() throws {
        let vm = try model("request-amount")
        vm.editAmount("1,900")
        vm.useTypedAmount()
        XCTAssertEqual(vm.amountError, "Enter more than 2,000 credits.")
        XCTAssertNil(vm.draft?.usedAmount)
        vm.editAmount("2,500")
        vm.useTypedAmount()
        XCTAssertEqual(vm.draft?.usedAmount, 2_500)
        vm.editAmount("2,600")
        XCTAssertNil(vm.draft?.usedAmount, "editing drops a used amount")
        // Codex's credits are whole: a decimal, a misplaced comma or a unit is refused.
        for bad in ["2300,50", "2000.1", "2200.2.2", "2,60,0", "2,600 credits", "2600 credits", "-2600", ""] {
            vm.editAmount(bad)
            vm.useTypedAmount()
            XCTAssertEqual(vm.amountError, "Enter more than 2,000 credits.", bad)
            XCTAssertNil(vm.draft?.usedAmount, bad)
        }
        vm.editAmount(" 23,000 ")
        vm.useTypedAmount()
        XCTAssertEqual(vm.draft?.usedAmount, 23_000)
    }

    /// Digits, thousands commas where they belong, and for money at most two decimals after a point.
    func testTheAmountParser() {
        let money: [(String, Decimal?)] = [
            ("700", 700), ("1,500", 1_500), ("1,500.5", 1_500.5), ("1500.25", 1_500.25), ("12,345,678", 12_345_678),
            ("2300,50", nil), ("2200.2.2", nil), ("700.505", nil), ("1,50", nil), ("1500,", nil), (".5", nil),
            ("$700", nil), ("700 USD", nil), ("7 00", nil), ("1,5000", nil), ("", nil)]
        for (text, value) in money {
            XCTAssertEqual(PlanCheckDisplay.parseAmount(text, money: true), value, text)
        }
        XCTAssertNil(PlanCheckDisplay.parseAmount("2000.1", money: false))
        XCTAssertNil(PlanCheckDisplay.parseAmount("2000.00", money: false))
        XCTAssertEqual(PlanCheckDisplay.parseAmount("2,000", money: false), 2_000)
        XCTAssertEqual(PlanCheckDisplay.amountField(2_600, money: false), "2,600")
        XCTAssertEqual(PlanCheckDisplay.amountField(700.5, money: true), "700.50")
        XCTAssertEqual(PlanCheckDisplay.amountField(1_700, money: true), "1,700")
    }

    func testNoEstimateOffersNoGuess() throws {
        let vm = try model("request-shared")
        XCTAssertNil(vm.draftFacts?.amount, "a shared limit has no amount control")
        let other = try model("monthly-company")
        XCTAssertNil(other.draftFacts?.amount?.suggested)
    }
}

/// The app's `KVOTAR_PLAN_CHECK_FIXTURE`: choices kept in memory, the panel rebuilt over them, and
/// only the fixture's own tool offered.
@MainActor
final class PlanCheckInteractiveFixtureTests: XCTestCase {
    func testChoicesAreKeptAndRead() async throws {
        FixtureTimeZone.pin(self)
        let state = try XCTUnwrap(PlanCheckPreviews.interactive("weekly-company-blocked",
                                                                table: PlanCheckTestTable.load(),
                                                                copy: { _ in true }))
        let vm = state.viewModel
        XCTAssertEqual(vm.tools, [.claude])
        XCTAssertFalse(vm.showsToolSwitch)
        XCTAssertNotNil(vm.panel?.request)
        await vm.setPayer(.developer)
        XCTAssertNil(vm.panel?.request, "the developer pays: the panel was rebuilt over the choice")
        await vm.setPayer(.company)
        XCTAssertNotNil(vm.panel?.request)
    }

    /// request-gone, request-amount and price open with their sheet, and keep it through the
    /// window's first read.
    func testThreeKeepTheirSheet() async throws {
        FixtureTimeZone.pin(self)
        func opened(_ picture: String) async throws -> PlanCheckViewModel {
            let state = try XCTUnwrap(PlanCheckPreviews.interactive(picture, table: PlanCheckTestTable.load(),
                                                                    copy: { _ in true }))
            state.viewModel.windowOpened()
            await state.viewModel.idle(state.viewModel.selected)
            return state.viewModel
        }
        let gone = try await opened("request-gone")
        XCTAssertEqual(gone.sheet, .request)
        XCTAssertTrue(gone.draftChanged, "the request went: changed, with Done")
        let amount = try await opened("request-amount")
        XCTAssertEqual(amount.sheet, .request)
        XCTAssertFalse(amount.draftChanged)
        XCTAssertNotNil(amount.draft?.usedAmount)
        let price = try await opened("price")
        XCTAssertEqual(price.sheet, .price)
    }
}
