import XCTest
@testable import KvotarCore
@testable import KvotarUI

/// Answer and follow-up presses belong to the account they were made for, also when the window
/// switches to another account of the same tool before their saves run: a refused answer still
/// takes its own follow-up presses, and every other press still reaches that account. Both
/// accounts are written to a real temporary store and read back from it. Every reading is
/// invented.
@MainActor
final class PlanCheckAccountSwitchPressTests: XCTestCase {
    typealias F = PlanCheckFixtures

    private var directory: URL!
    private let a = AccountKey(rawValue: "codex:synthetic-switch-a")
    private let b = AccountKey(rawValue: "codex:synthetic-switch-b")

    override func setUpWithError() throws {
        FixtureTimeZone.pin(self)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-switch-press-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Saves wait for a release, and are refused in turn where `refusals` says so.
    @MainActor private final class Gate {
        var holding = true
        var refusals: [Bool] = []
        var waiting: [CheckedContinuation<Void, Never>] = []
        var written: [(AccountKey, PlanCheckChoice)] = []

        func pass() async throws {
            if holding { await withCheckedContinuation { waiting.append($0) } }
            if !refusals.isEmpty, refusals.removeFirst() { throw CancellationError() }
        }

        func wrote(_ account: AccountKey, _ choice: PlanCheckChoice) { written.append((account, choice)) }

        func releaseOne() { if !waiting.isEmpty { waiting.removeFirst().resume() } }

        func waitForSave() async {
            for _ in 0..<1_000 where waiting.isEmpty { await Task.yield() }
        }

        func releaseAll() async {
            holding = false
            for _ in 0..<200 {
                releaseOne()
                await Task.yield()
            }
        }
    }

    private struct Setup {
        let store: SQLiteStore
        let vm: PlanCheckViewModel
        let gate: Gate
        let asOf: Date
    }

    /// The `five-hour-you-pay` history for both accounts, `start` saved for A alone; the window
    /// shows A, read.
    private func setUp(start: [PlanCheckChoice]) async throws -> Setup {
        let table = try PlanCheckTestTable.load()
        let store = try SQLiteStore(path: directory.appendingPathComponent("\(UUID().uuidString).sqlite").path)
        for account in [a, b] {
            let r = F.Recorder(tool: .codex, account: account)
            r.history()
            for d in [44.0, 50, 53, 56] { r.fiveHourStop(at: d * F.day + 9 * F.hour, minutes: 58) }
            let ordered = r.readings.enumerated()
                .sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }
            for (_, reading) in ordered {
                try await store.writePoll(snapshot: reading.snapshot, now: F.base + reading.at)
            }
        }
        let asOf = F.base + F.end
        let reader = PlanCheckReader(store: store, table: table)
        for choice in start { try await reader.save(choice, tool: .codex, account: a, asOf: asOf) }
        let calendar = Calendar.current
        let context = PlanCheckDisplay.Context(email: nil, identified: true, planBadge: nil, table: table,
                                               now: asOf)
        @Sendable func load(_ account: AccountKey, restate: Bool) async throws -> PlanCheckViewModel.Loaded {
            let result = restate
                ? try await reader.reevaluate(tool: .codex, account: account, asOf: asOf, calendar: calendar)
                : try await reader.read(tool: .codex, account: account, asOf: asOf, calendar: calendar)
            let variants = reader.prepared(tool: .codex, account: account)
                .map { PlanCheckVariants(prepared: $0, result: result, context: context) }
            return .panels(PlanCheckDisplay.panel(result, context: context), byPayer: [:], variants: variants)
        }
        let gate = Gate()
        let vm = PlanCheckViewModel(
            tools: [.codex], selected: .codex,
            load: { _, account in try await load(account, restate: false) },
            restate: { _, account in try await load(account, restate: true) },
            save: { tool, account, choice in
                try await gate.pass()
                try await reader.save(choice, tool: tool, account: account, asOf: asOf)
                await gate.wrote(account, choice)
            },
            copy: { _ in true }, clock: .fixed(asOf))
        vm.accountChanged(.codex, to: a)
        await vm.idle(.codex)
        vm.select(.codex)
        return Setup(store: store, vm: vm, gate: gate, asOf: asOf)
    }

    private func stored(_ s: Setup, _ account: AccountKey) async throws -> PlanCheckState? {
        try await s.store.readSetting(key: SQLiteStore.planCheckKey(tool: .codex, account: account))
            .flatMap { try PlanCheckState.decoded($0) }
    }

    private struct Shown: Equatable {
        let answer: WorkAnswer?
        let list: [WorkAdjustment]?
        let line: String?
    }

    private func shown(_ vm: PlanCheckViewModel) -> Shown {
        Shown(answer: vm.panel?.question.chosen, list: vm.panel?.question.followUp?.chosen,
              line: vm.lines[.codex]?.text)
    }

    /// Presses `presses` for A, switches to B while the first save is held, lets the saves run
    /// with `refusals`, then shows A again. Returns what each account shows and stores.
    private func run(start: [PlanCheckChoice], presses: [PlanCheckControl], refusals: [Bool],
                     file: StaticString = #filePath, line: UInt = #line)
        async throws -> (s: Setup, aShown: Shown, bShown: Shown, bBefore: Shown) {
        let s = try await setUp(start: start)
        // B as read alone, before anything is pressed.
        s.vm.accountChanged(.codex, to: b)
        await s.vm.idle(.codex)
        let bBefore = shown(s.vm)
        s.vm.accountChanged(.codex, to: a)
        await s.vm.idle(.codex)
        s.gate.refusals = refusals
        for press in presses { XCTAssertNotNil(s.vm.press(press), "\(press)", file: file, line: line) }
        await s.gate.waitForSave()
        s.vm.accountChanged(.codex, to: b)
        await s.vm.idle(.codex)
        await s.gate.releaseAll()
        await s.vm.idle(.codex)
        let bShown = shown(s.vm)
        s.vm.accountChanged(.codex, to: a)
        await s.vm.idle(.codex)
        return (s, shown(s.vm), bShown, bBefore)
    }

    /// The review's first sequence: A few times saved with no choice; Once (refused) and
    /// Postponed work pressed; the switch before the refusal. A keeps its answer and its empty
    /// list, its advice as before; B is untouched.
    func testARefusedAnswerTakesItsPressAcrossASwitch() async throws {
        let start: [PlanCheckChoice] = [.answer(.aFewTimes)]
        let before = try await setUp(start: start)
        let aBefore = shown(before.vm)
        let r = try await run(start: start, presses: [.answer(.once), .adjustment(.postponedWork)],
                              refusals: [true])
        let a = try await stored(r.s, self.a)
        XCTAssertEqual(a?.heldAnswer, .aFewTimes)
        XCTAssertEqual(a?.heldAdjustments ?? [], [])
        XCTAssertEqual(r.aShown, aBefore, "A as before")
        XCTAssertTrue(r.s.gate.written.isEmpty, "nothing written: \(r.s.gate.written)")
        let b = try await stored(r.s, self.b)
        XCTAssertNil(b, "B untouched")
        XCTAssertEqual(r.bShown, r.bBefore, "B as read alone")
    }

    /// The review's second sequence, four presses: A few times with Waited for a reset saved;
    /// Once (refused), Postponed work, Often, Switched models; the switch before the refusal.
    /// A holds Often with Waited for a reset and Switched models; B is untouched.
    func testFourPressesAcrossASwitchKeepWhatTheirAnswersHeld() async throws {
        let start: [PlanCheckChoice] = [.answer(.aFewTimes), .adjustments([.waitedForReset])]
        let r = try await run(start: start, presses: [.answer(.once), .adjustment(.postponedWork),
                                                      .answer(.often), .adjustment(.switchedModels)],
                              refusals: [true])
        let a = try await stored(r.s, self.a)
        XCTAssertEqual(a?.heldAnswer, .often)
        XCTAssertEqual(a?.heldAdjustments, [.waitedForReset, .switchedModels])
        XCTAssertEqual(r.aShown.answer, .often)
        XCTAssertEqual(r.aShown.list, [.waitedForReset, .switchedModels])
        XCTAssertEqual(r.s.gate.written.map(\.0), [self.a, self.a])
        let bStored = try await stored(r.s, self.b)
        XCTAssertNil(bStored, "B untouched")
        XCTAssertEqual(r.bShown, r.bBefore, "B as read alone")
    }

    /// The same four presses with the later answer refused: Once stays with Postponed work, and
    /// Switched models, Often's own press, goes with it.
    func testALaterRefusedAnswerAcrossASwitchTakesOnlyItsOwnPress() async throws {
        let start: [PlanCheckChoice] = [.answer(.aFewTimes), .adjustments([.waitedForReset])]
        let r = try await run(start: start, presses: [.answer(.once), .adjustment(.postponedWork),
                                                      .answer(.often), .adjustment(.switchedModels)],
                              refusals: [false, false, true])
        let a = try await stored(r.s, self.a)
        XCTAssertEqual(a?.heldAnswer, .once)
        XCTAssertEqual(a?.heldAdjustments, [.waitedForReset, .postponedWork])
        XCTAssertEqual(r.aShown.answer, .once)
        XCTAssertEqual(r.aShown.list, [.waitedForReset, .postponedWork])
        let bStored = try await stored(r.s, self.b)
        XCTAssertNil(bStored, "B untouched")
        XCTAssertEqual(r.bShown, r.bBefore, "B as read alone")
    }

    /// Control: nothing refused. Every press reaches A, each follow-up press flipping its one
    /// choice in the list stored when it is written, as without the switch; B is untouched.
    func testEveryPressReachesItsAccountAcrossASwitch() async throws {
        let start: [PlanCheckChoice] = [.answer(.aFewTimes), .adjustments([.waitedForReset])]
        let presses: [PlanCheckControl] = [.answer(.once), .adjustment(.postponedWork),
                                           .answer(.often), .adjustment(.switchedModels)]
        let r = try await run(start: start, presses: presses, refusals: [])
        let chosen: Set<WorkAdjustment> = [.waitedForReset, .postponedWork, .switchedModels]
        let want = WorkAdjustment.allCases.filter(chosen.contains)
        XCTAssertEqual(r.s.gate.written.map(\.0), [self.a, self.a, self.a, self.a])
        XCTAssertEqual(r.s.gate.written.map(\.1), [
            .answer(.once), .toggledAdjustment(.postponedWork),
            .answer(.often), .toggledAdjustment(.switchedModels),
        ])
        let a = try await stored(r.s, self.a)
        XCTAssertEqual(a?.heldAnswer, .often)
        XCTAssertEqual(a?.heldAdjustments, want)
        XCTAssertEqual(r.aShown.answer, .often)
        XCTAssertEqual(r.aShown.list, want)
        let bStored = try await stored(r.s, self.b)
        XCTAssertNil(bStored, "B untouched")
        XCTAssertEqual(r.bShown, r.bBefore, "B as read alone")
        // Without the switch, the same presses give the same.
        let same = try await setUp(start: start)
        same.gate.holding = false
        let tasks = presses.map { same.vm.press($0) }
        for task in tasks { await task?.value }
        await same.vm.idle(.codex)
        XCTAssertEqual(same.gate.written.map(\.1), r.s.gate.written.map(\.1))
        XCTAssertEqual(shown(same.vm), r.aShown)
    }
    /// A follow-up press for A held; the window goes to B and back to A, which is read again
    /// while that save still waits; a second press for A, then the saves run with `refusals`.
    /// With `backToB`, the window goes to B again before they run. Returns what A stores and
    /// shows after.
    private func pressAfterReturn(backToB: Bool, refusals: [Bool]) async throws
        -> (stored: PlanCheckState?, shown: Shown, b: PlanCheckState?) {
        let s = try await setUp(start: [.answer(.aFewTimes)])
        s.gate.refusals = refusals
        XCTAssertNotNil(s.vm.press(.adjustment(.postponedWork)))
        await s.gate.waitForSave()
        s.vm.accountChanged(.codex, to: b)
        await s.vm.idle(.codex)
        s.vm.accountChanged(.codex, to: a)
        await s.vm.idle(.codex)
        XCTAssertNotNil(s.vm.press(.adjustment(.switchedModels)))
        if backToB {
            s.vm.accountChanged(.codex, to: b)
            await s.vm.idle(.codex)
        }
        await s.gate.releaseAll()
        await s.vm.idle(.codex)
        if backToB {
            s.vm.accountChanged(.codex, to: a)
            await s.vm.idle(.codex)
        }
        return (try await stored(s, a), shown(s.vm), try await stored(s, b))
    }

    /// Postponed work and Switched models, in the list's order.
    private let both = WorkAdjustment.allCases.filter { $0 == .postponedWork || $0 == .switchedModels }

    /// A → B → A, then a second press: both saves land, whatever the panel showed on return.
    func testAPressAfterReturningKeepsTheEarlierOne() async throws {
        let r = try await pressAfterReturn(backToB: false, refusals: [])
        XCTAssertEqual(r.stored?.heldAdjustments, both)
        XCTAssertEqual(r.shown.list, both)
        XCTAssertNil(r.b, "B untouched")
    }

    /// The same, with the window back on B before the saves run.
    func testAPressAfterReturningKeepsTheEarlierOneWhenBIsShownAgain() async throws {
        let r = try await pressAfterReturn(backToB: true, refusals: [])
        XCTAssertEqual(r.stored?.heldAdjustments, both)
        XCTAssertEqual(r.shown.list, both)
        XCTAssertNil(r.b, "B untouched")
    }

    /// The first save refused: only the second press lands.
    func testAPressAfterReturningLandsAloneWhenTheFirstIsRefused() async throws {
        let r = try await pressAfterReturn(backToB: false, refusals: [true])
        XCTAssertEqual(r.stored?.heldAdjustments, [.switchedModels])
        XCTAssertEqual(r.shown.list, [.switchedModels])
        XCTAssertNil(r.b, "B untouched")
    }

    /// The first save refused, with the window back on B before the saves run.
    func testAPressAfterReturningLandsAloneWhenTheFirstIsRefusedAndBIsShownAgain() async throws {
        let r = try await pressAfterReturn(backToB: true, refusals: [true])
        XCTAssertEqual(r.stored?.heldAdjustments, [.switchedModels])
        XCTAssertEqual(r.shown.list, [.switchedModels])
        XCTAssertNil(r.b, "B untouched")
    }
    /// Three presses for A, each after another visit to B and back, every save held: all three
    /// land.
    func testPressesAfterSeveralReturnsAllLand() async throws {
        let s = try await setUp(start: [.answer(.aFewTimes)])
        for (n, adjustment) in [WorkAdjustment.postponedWork, .switchedModels, .usedLessAI].enumerated() {
            if n > 0 {
                s.vm.accountChanged(.codex, to: b)
                await s.vm.idle(.codex)
                s.vm.accountChanged(.codex, to: a)
                await s.vm.idle(.codex)
            }
            XCTAssertNotNil(s.vm.press(.adjustment(adjustment)))
            await s.gate.waitForSave()
        }
        await s.gate.releaseAll()
        await s.vm.idle(.codex)
        let want = WorkAdjustment.allCases.filter { [.postponedWork, .switchedModels, .usedLessAI].contains($0) }
        let aStored = try await stored(s, a)
        XCTAssertEqual(aStored?.heldAdjustments, want)
        XCTAssertEqual(shown(s.vm).list, want)
        let bStored = try await stored(s, b)
        XCTAssertNil(bStored, "B untouched")
    }
}
