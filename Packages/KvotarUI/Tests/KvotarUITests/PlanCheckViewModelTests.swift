import XCTest
import KvotarCore
@testable import KvotarUI

/// A load the test answers by hand: each call waits until `answer` releases it.
@MainActor
final class ManualLoads {
    var panels: [String: PlanCheckPanel] = [:]
    var current = "weekly-company-blocked"
    var fails = false
    var calls = 0
    var gates: [CheckedContinuation<Void, Never>] = []
    var holds = false
    var saveFails = false
    var saved: [PlanCheckChoice] = []
    var copied: [String] = []

    func save(_ choice: PlanCheckChoice) throws {
        if saveFails { throw CancellationError() }
        saved.append(choice)
    }

    func load() async throws -> PlanCheckViewModel.Loaded {
        calls += 1
        if holds { await withCheckedContinuation { gates.append($0) } }
        if fails { throw CancellationError() }
        return .panel(panels[current]!)
    }

    func releaseAll() {
        let g = gates
        gates = []
        g.forEach { $0.resume() }
    }
}

@MainActor
final class PlanCheckViewModelTests: XCTestCase {
    let account = AccountKey(rawValue: "claude:synthetic-a")
    var loads: ManualLoads!
    var copied: [String] { loads.copied }
    var saved: [PlanCheckChoice] { loads.saved }
    var saveFails: Bool {
        get { loads.saveFails }
        set { loads.saveFails = newValue }
    }

    override func setUp() async throws {
        FixtureTimeZone.pin(self)
        loads = ManualLoads()
        let table = try PlanCheckTestTable.load()
        for name in ["weekly-company-blocked", "blocked-credit-limit", "monthly-company", "request-shared",
                     "five-hour-you-pay"] {
            loads.panels[name] = PlanCheckFixtures.fixture(name, table: table)!.panel
        }
    }

    private func model() -> PlanCheckViewModel {
        let loads = self.loads!
        let vm = PlanCheckViewModel(
            tools: [.claude, .codex], selected: .claude,
            load: { _, _ in try await loads.load() },
            save: { _, _, choice in try await loads.save(choice) },
            copy: { loads.copied.append($0) })
        vm.accountChanged(.claude, to: account)
        return vm
    }

    private func openRequest(_ vm: PlanCheckViewModel) async {
        await vm.reload(.claude)
        vm.open(.request)
    }

    func testCopyCopiesThePreview() async {
        let vm = model()
        await openRequest(vm)
        XCTAssertTrue(vm.canCopy)
        vm.copyMessage()
        XCTAssertEqual(copied, [vm.message!])
        XCTAssertTrue(vm.copied)
    }

    /// Copy stays off from a change until a read that started after it lands; an older read
    /// landing late does not bring it back, nor does a failed one.
    func testOnlyANewerReadAllowsCopy() async {
        let vm = model()
        await openRequest(vm)
        loads.holds = true
        let older = Task { await vm.reload(.claude) }
        while loads.gates.isEmpty { await Task.yield() }
        vm.markChanged(.claude)
        XCTAssertFalse(vm.canCopy)
        // Asked again during the read: one more read after it.
        await vm.reload(.claude)
        loads.releaseAll()
        while loads.gates.isEmpty { await Task.yield() }
        XCTAssertFalse(vm.canCopy, "the read that started before the change doesn't confirm")
        loads.releaseAll()
        await older.value
        XCTAssertTrue(vm.canCopy, "the read after the change brings Copy back")

        loads.holds = false
        vm.markChanged(.claude)
        loads.fails = true
        await vm.reload(.claude)
        XCTAssertFalse(vm.canCopy, "a failed read leaves it off")
    }

    /// The facts change from outside: the draft ends, and only `Start again` or `Done` is left.
    func testADraftDiesWithItsFacts() async {
        let vm = model()
        await openRequest(vm)
        loads.current = "blocked-credit-limit"
        vm.markChanged(.claude)
        await vm.reload(.claude)
        XCTAssertTrue(vm.draftChanged)
        XCTAssertFalse(vm.canCopy)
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
        vm.markChanged(.claude)
        await vm.reload(.claude)
        XCTAssertFalse(vm.draftChanged)
        XCTAssertEqual(vm.draft?.putWorkOff, true)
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

        // With a failed read after the save, the sheet stays and Copy stays off.
        loads.fails = true
        await vm.setShared(false)
        XCTAssertEqual(vm.sheet, .request)
        XCTAssertFalse(vm.canCopy)
        XCTAssertEqual(vm.notice, PlanCheckDisplay.savedNotRead)
    }

    func testFailedWrite() async {
        let vm = model()
        await vm.reload(.claude)
        saveFails = true
        await vm.answer(.often)
        XCTAssertEqual(vm.notice, PlanCheckDisplay.couldNotSave)
    }

    func testSavedButNotRead() async {
        let vm = model()
        await vm.reload(.claude)
        loads.fails = true
        await vm.answer(.often)
        XCTAssertEqual(saved, [.answer(.often)])
        XCTAssertEqual(vm.notice, PlanCheckDisplay.savedNotRead)
    }

    /// A kept panel past its own `recheckAt` is history only; rule 6 gives way to the failed state.
    func testAKeptPanelExpires() async {
        let vm = model()
        await vm.reload(.claude)
        loads.fails = true
        await vm.reload(.claude)
        guard case .kept(_, _, let expired) = vm.content else { return XCTFail("kept") }
        XCTAssertFalse(expired)
        vm.open(.request)
        XCTAssertEqual(vm.sheet, .request)
        vm.expireKept(.claude)
        XCTAssertFalse(vm.isCurrent)
        XCTAssertNil(vm.sheet)
        vm.open(.request)
        XCTAssertNil(vm.sheet, "no request from history")

        loads.current = "blocked-credit-limit"
        loads.fails = false
        await vm.reload(.claude)
        loads.fails = true
        await vm.reload(.claude)
        XCTAssertEqual(vm.content, .failed, "rule 6 isn't kept")
    }

    /// A → B → A: what was started for the first A is dropped, and the panel goes at once.
    func testAnAccountSwitchDropsALateLoad() async {
        let vm = model()
        await openRequest(vm)
        loads.holds = true
        let late = Task { await vm.reload(.claude) }
        while loads.gates.isEmpty { await Task.yield() }
        vm.accountChanged(.claude, to: AccountKey(rawValue: "claude:synthetic-b"))
        XCTAssertEqual(vm.content, .loading)
        XCTAssertNil(vm.sheet)
        XCTAssertNil(vm.draft)
        vm.accountChanged(.claude, to: account)
        loads.releaseAll()
        await late.value
        XCTAssertEqual(vm.content, .loading, "the late load for the first A is dropped")
    }

    func testNotNowAndUndo() async throws {
        let vm = model()
        await vm.reload(.claude)
        let p = try XCTUnwrap(vm.panel)
        await vm.notNow()
        await vm.undoNotNow()
        XCTAssertEqual(saved, [.notNow(conclusion: p.conclusionKey, stopRunID: p.stopRunID), .undoNotNow])
    }

    func testWhoPaysFlips() async {
        let vm = model()
        await vm.reload(.claude)
        await vm.flipPayer()
        XCTAssertEqual(saved, [.payer(.developer)], "Company pays (assumed) flips to You pay")
    }

    func testThePriceForm() async {
        loads.current = "five-hour-you-pay"
        let vm = model()
        await vm.reload(.claude)
        vm.open(.comparison)
        vm.openPriceForm()
        vm.priceText = "0"
        await vm.useMyPrice()
        XCTAssertEqual(vm.priceError, "Enter an amount above 0.")
        XCTAssertTrue(saved.isEmpty)
        vm.priceText = "18"
        await vm.useMyPrice()
        XCTAssertEqual(saved, [.price(amount: "18", currency: "USD", rows: ["codex-plus"], word: "plus")])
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
        XCTAssertEqual(amount.estimate, "At January’s pace, a full month would be about 1,291 credits. Rounded up to 1,300 credits.")
        vm.useSuggestedAmount()
        XCTAssertEqual(vm.message?.components(separatedBy: "\n").first,
                       "Hi, could you raise the monthly limit on Codex to 1,300 credits?")
    }

    func testATypedAmountMustBeAboveTheLimit() throws {
        let vm = try model("request-amount")
        vm.editAmount("900")
        vm.useTypedAmount()
        XCTAssertNotNil(vm.amountError)
        XCTAssertNil(vm.draft?.usedAmount)
        vm.editAmount("1,500")
        vm.useTypedAmount()
        XCTAssertEqual(vm.draft?.usedAmount, 1_500)
        vm.editAmount("1,600")
        XCTAssertNil(vm.draft?.usedAmount, "editing drops a used amount")
    }

    func testNoEstimateOffersNoGuess() throws {
        let vm = try model("request-shared")
        XCTAssertNil(vm.draftFacts?.amount, "a shared limit has no amount control")
        let other = try model("monthly-company")
        XCTAssertNil(other.draftFacts?.amount?.suggested)
    }
}
