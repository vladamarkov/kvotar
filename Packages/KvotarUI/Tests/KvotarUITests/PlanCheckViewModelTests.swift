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
        for name in ["weekly-company-blocked", "blocked-credit-limit", "monthly-company", "request-shared",
                     "five-hour-you-pay", "blocked-now", "room-to-spare", "fits", "max"] {
            let fixture = PlanCheckFixtures.fixture(name, table: table)!
            loads.panels[name] = fixture.panel
            times[name] = fixture.context.now
        }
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
        XCTAssertEqual(vm.content, .noReadings("No readings of Codex yet."))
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
        XCTAssertEqual(line.text, "Your 5-hour limit keeps running out ›")
        XCTAssertEqual(published.last, vm.lines)
        vm.accountChanged(.claude, to: AccountKey(rawValue: "claude:synthetic-b"))
        XCTAssertNil(vm.lines[.claude], "gone before any await")
        XCTAssertEqual(published.last, [:])
        await vm.idle(.claude)
        XCTAssertEqual(vm.lines[.claude]?.account, AccountKey(rawValue: "claude:synthetic-b"))
    }

    /// The close mark hides the line at once, is saved with the latest stop the line knew, and
    /// stays hidden until a read after the save lands. No notice in the window.
    func testTheCloseMark() async throws {
        loads.current = "five-hour-you-pay"
        let vm = model()
        await vm.idle(.claude)
        let stop = try XCTUnwrap(vm.panel).stopRunID
        loads.saveHolds = true
        let task = Task { await vm.closeLine(.claude) }
        await settle()
        XCTAssertNil(vm.lines[.claude], "hidden at once")
        loads.current = "fits"   // the read after the save: what the store now says
        loads.releaseSave()
        await task.value
        XCTAssertEqual(saved, [.closeLine(stopRunID: stop)])
        XCTAssertNil(vm.lines[.claude])
        XCTAssertNil(vm.notice)
    }

    /// A close mark whose save fails brings the line back, and says nothing in the window.
    func testAFailedCloseBringsTheLineBack() async throws {
        loads.current = "five-hour-you-pay"
        let vm = model()
        await vm.idle(.claude)
        loads.saveFails = true
        await vm.closeLine(.claude)
        XCTAssertNotNil(vm.lines[.claude])
        XCTAssertNil(vm.notice)
    }

    /// Saved, but the read after it failed: the kept panel still has the line, which stays hidden
    /// until a later read lands, and the window says nothing about a save it didn't make.
    func testAClosedLineWaitsForARead() async throws {
        loads.current = "five-hour-you-pay"
        let vm = model()
        await vm.idle(.claude)
        loads.fails = true
        await vm.closeLine(.claude)
        guard case .kept = vm.content else { return XCTFail("kept: \(vm.content)") }
        XCTAssertNil(vm.lines[.claude], "the kept panel still has it; it stays hidden")
        XCTAssertNil(vm.notice, "no Saved, but… for the close mark")
        loads.fails = false
        loads.current = "fits"
        await read(vm)
        XCTAssertNil(vm.lines[.claude])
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
        guard case .kept(_, _, true) = vm.content else { return XCTFail("expired: \(vm.content)") }
        XCTAssertNil(vm.lines[.claude])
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
                                      tier: tier)])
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
        vm.draft?.putWorkOff = true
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
        vm.draft?.putWorkOff = true
        vm.draft?.usedAmount = 1_500
        loads.current = "request-shared"
        await vm.setShared(true)
        XCTAssertEqual(saved, [.shared(true)])
        XCTAssertFalse(vm.draftChanged)
        XCTAssertEqual(vm.draftFacts, loads.panels["request-shared"]!.request!.facts)
        XCTAssertNil(vm.draft?.usedAmount)
        XCTAssertEqual(vm.draft?.putWorkOff, true)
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
        vm.draft?.putWorkOff = true
        loads.saveFails = true
        await vm.setShared(true)
        XCTAssertEqual(vm.notice, PlanCheckDisplay.couldNotSave)
        XCTAssertEqual(vm.sheet, .request)
        XCTAssertFalse(vm.draftChanged)
        XCTAssertEqual(vm.draftFacts, facts)
        XCTAssertEqual(vm.draft?.putWorkOff, true)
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

    /// The facts change from outside: the draft ends, and only `Start again` or `Done` is left.
    func testADraftDiesWithItsFacts() async {
        let vm = model()
        await openRequest(vm)
        loads.current = "blocked-credit-limit"
        vm.ask(.claude, .changed)
        await vm.idle(.claude)
        XCTAssertTrue(vm.draftChanged)
        XCTAssertFalse(vm.canCopy)
        XCTAssertTrue(vm.canStartAgain)
        vm.startAgain()
        XCTAssertFalse(vm.draftChanged)
        XCTAssertEqual(vm.draftFacts, loads.panels["blocked-credit-limit"]!.request!.facts)
        XCTAssertTrue(vm.canCopy)
    }

    /// Equal facts after a confirmed read leave the draft alone.
    func testEqualFactsKeepTheDraft() async {
        let vm = model()
        await openRequest(vm)
        vm.draft?.putWorkOff = true
        vm.ask(.claude, .changed)
        await vm.idle(.claude)
        XCTAssertFalse(vm.draftChanged)
        XCTAssertEqual(vm.draft?.putWorkOff, true)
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

    /// A comparison or a price form whose panel no longer has one closes.
    func testAComparisonThatGoesCloses() async {
        XCTAssertNil(loads.panels["fits"]!.comparison)
        loads.current = "five-hour-you-pay"
        let vm = model()
        await vm.idle(.claude)
        vm.open(.comparison)
        vm.openPriceForm()
        XCTAssertEqual(vm.sheet, .price)
        loads.current = "fits"
        vm.ask(.claude, .changed)
        await vm.idle(.claude)
        XCTAssertNil(vm.sheet)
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

    func testNotNowAndUndo() async throws {
        let vm = model()
        await vm.idle(.claude)
        let p = try XCTUnwrap(vm.panel)
        await vm.notNow()
        await vm.undoNotNow()
        XCTAssertEqual(saved, [.notNow(conclusion: p.conclusionKey, stopRunID: p.stopRunID), .undoNotNow])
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
        XCTAssertEqual(saved, [.price(amount: "18.5", currency: "USD", rows: ["codex-plus"], word: "plus")])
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
        XCTAssertEqual(vm.message?.components(separatedBy: "\n").first,
                       "Hi, could you raise the monthly limit on Codex to 2,600 credits?")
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
