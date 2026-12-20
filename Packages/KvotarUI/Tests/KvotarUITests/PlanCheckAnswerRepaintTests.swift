import XCTest
import SwiftUI
@testable import KvotarCore
@testable import KvotarUI

/// Ruling 29 a: an answer, and each follow-up choice, shows in the click's own frame, with the
/// recommendation, its reason lines, What to do, the Overview card and the popover line worked
/// out from the record already read; the save runs behind and a refused one puts it all back.
/// The press, the panel it builds and a full working out are timed and printed
/// (`PLAN-CHECK-ANSWER-REPAINT`) from a Debug build.
@MainActor
final class PlanCheckAnswerRepaintTests: XCTestCase {

    typealias F = PlanCheckFixtures

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    /// The record prepared once gives, for every answer, follow-up list and payer, exactly what a
    /// full evaluation with that state gives: every fixture.
    func testThePreparedRecordGivesWhatAFullEvaluationGives() throws {
        let table = try PlanCheckTestTable.load()
        let lists: [[PlanCheckChoice]] = WorkAnswer.allCases.map { [.answer($0)] } + [
            [.answer(nil)],
            [.answer(.often), .adjustments([.postponedWork])],
            [.answer(.once), .adjustments([.waitedForReset, .usedLessAI])],
            [.answer(.aFewTimes), .adjustments([.boughtCredits]), .payer(.company)],
            [.payer(.developer), .answer(.never)],
            [.answer(.often), .adjustments([.switchedModels]), .answer(.never)],
            [.answer(.aFewTimes), .adjustments([.postponedWork])],
            [.answer(.aFewTimes), .adjustments([.usedLessAI, .boughtCredits])],
        ]
        /// One list's quick and full result and panel, worked out on any core; asserted in order
        /// below. Nil where the fixture, its record, the state or the quick result is missing.
        struct Case: Sendable {
            let label: String
            let quick: PlanCheckResult?
            let full: PlanCheckResult?
            let quickPanel: PlanCheckPanel?
            let fullPanel: PlanCheckPanel?
        }
        let work = F.names.flatMap { name in lists.map { (name, $0) } }
        let cases = Concurrently.map(work) { name, list -> Case in
            guard let f = F.fixture(name, table: table), let prepared = f.prepared else {
                return Case(label: name, quick: nil, full: nil, quickPanel: nil, fullPanel: nil)
            }
            let at = Int(f.context.now.timeIntervalSince1970)
            guard let state = prepared.state(after: list, on: f.result.state, at: at) else {
                return Case(label: name, quick: nil, full: nil, quickPanel: nil, fullPanel: nil)
            }
            let quick = prepared.result(state: state)
            let input = prepared.input
            let full = PlanCheck.evaluate(.init(
                tool: input.tool, account: input.account, runs: input.runs, table: input.table,
                asOf: input.asOf, calendar: input.calendar, state: state,
                firstOwnReading: input.firstOwnReading, older: input.older, windows: input.windows))
            return Case(label: "\(name) \(list)", quick: quick, full: full,
                        quickPanel: quick.map { PlanCheckDisplay.panel($0, context: f.context) },
                        fullPanel: PlanCheckDisplay.panel(full, context: f.context))
        }
        var checked = 0
        for c in cases {
            let quick = try XCTUnwrap(c.quick, c.label)
            XCTAssertEqual(quick, c.full, c.label)
            XCTAssertEqual(c.quickPanel, c.fullPanel, c.label)
            checked += 1
        }
        XCTAssertEqual(checked, F.names.count * lists.count)
        // Sharing and a reset's answer change what the record was read with: no quick result.
        let f = try XCTUnwrap(F.fixture("fits", table: table))
        XCTAssertNil(f.prepared?.result(after: [.shared(true)], on: f.result.state, at: 0))
    }

    /// One fixture under each list of choices: the fixture and its panel are worked out once
    /// per list, as neither can change for the same list.
    @MainActor private final class Records {
        private let raw: ([PlanCheckChoice]) -> F.Fixture
        private var fixtures: [String: F.Fixture] = [:]
        private var panels: [String: PlanCheckPanel] = [:]

        init(_ raw: @escaping ([PlanCheckChoice]) -> F.Fixture) { self.raw = raw }

        convenience init(_ name: String, table: PlanTable) {
            self.init { F.fixture(name, table: table, choices: $0)! }
        }

        func fixture(_ choices: [PlanCheckChoice]) -> F.Fixture {
            let key = "\(choices)"
            if let f = fixtures[key] { return f }
            let f = raw(choices)
            fixtures[key] = f
            return f
        }

        func panel(_ choices: [PlanCheckChoice]) -> PlanCheckPanel {
            let key = "\(choices)"
            if let p = panels[key] { return p }
            let p = fixture(choices).panel
            panels[key] = p
            return p
        }
    }

    /// The window over a fixture whose read is the fixture with the choices saved so far: the
    /// save and the read each wait for a release.
    @MainActor private final class Slow {
        let records: Records
        /// The fixture with these choices.
        var make: ([PlanCheckChoice]) -> F.Fixture { records.fixture }
        var saved: [PlanCheckChoice] = []
        var saveHolds = false
        var saveFails = false
        /// Each save in turn, refused where true; `saveFails` once these run out.
        var refusals: [Bool] = []
        var readHolds = false
        var saveGates: [CheckedContinuation<Void, Never>] = []
        var readGates: [CheckedContinuation<Void, Never>] = []
        var reads = 0

        init(_ name: String, table: PlanTable) { records = Records(name, table: table) }

        init(make: @escaping ([PlanCheckChoice]) -> F.Fixture) { records = Records(make) }

        init(records: Records) { self.records = records }

        func fixture(_ more: [PlanCheckChoice] = []) -> F.Fixture { make(saved + more) }

        /// The panel of `fixture(more)`.
        func panel(_ more: [PlanCheckChoice] = []) -> PlanCheckPanel { records.panel(saved + more) }

        func load() async -> PlanCheckViewModel.Loaded {
            reads += 1
            if readHolds { await withCheckedContinuation { readGates.append($0) } }
            let f = fixture()
            return .panels(panel(), byPayer: [:], variants: f.variants)
        }

        func save(_ choice: PlanCheckChoice) async throws {
            if saveHolds { await withCheckedContinuation { saveGates.append($0) } }
            let refused = refusals.isEmpty ? saveFails : refusals.removeFirst()
            if refused { throw CancellationError() }
            saved.append(choice)
        }

        func releaseSave() { if !saveGates.isEmpty { saveGates.removeFirst().resume() } }
        func releaseRead() { if !readGates.isEmpty { readGates.removeFirst().resume() } }

        /// Lets every save and read waiting now or soon go on, holding none from here.
        func releaseAll() async {
            saveHolds = false
            readHolds = false
            for _ in 0..<200 {
                releaseSave()
                releaseRead()
                await Task.yield()
            }
        }

        /// Waits until a save or a read is waiting.
        func waitForGate() async {
            for _ in 0..<1_000 where saveGates.isEmpty && readGates.isEmpty { await Task.yield() }
        }
    }

    private func window(_ slow: Slow, tools: [Tool] = [.codex], tool: Tool = .codex) async -> PlanCheckViewModel {
        let vm = PlanCheckViewModel(
            tools: tools, selected: tool,
            load: { _, _ in await slow.load() },
            save: { _, _, choice in try await slow.save(choice) },
            copy: { _ in true }, clock: .fixed(slow.fixture().context.now))
        vm.accountChanged(tool, to: AccountKey(rawValue: "\(tool.rawValue):synthetic-window"))
        await vm.idle(tool)
        vm.select(tool)
        return vm
    }

    /// What a press must show at once: the panel of the fixture with that choice saved.
    private func assertShows(_ vm: PlanCheckViewModel, _ expected: PlanCheckPanel, _ message: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(vm.panel?.question.chosen, expected.question.chosen, message, file: file, line: line)
        XCTAssertEqual(vm.panel?.question.followUp?.chosen, expected.question.followUp?.chosen, message, file: file, line: line)
        // The lines under the answers and the follow-up repaint with the chips (ruling 33 a, b).
        XCTAssertEqual(vm.panel?.question.effect, expected.question.effect, message, file: file, line: line)
        XCTAssertEqual(vm.panel?.question.followUp?.rule, expected.question.followUp?.rule, message, file: file, line: line)
        XCTAssertEqual(vm.panel?.recommendation, expected.recommendation, message, file: file, line: line)
        XCTAssertEqual(vm.panel?.whatToDoSentences(current: true), expected.whatToDoSentences(current: true),
                       message, file: file, line: line)
        XCTAssertEqual(vm.lines[.codex]?.text, expected.line?.text, message, file: file, line: line)
    }

    func testAnAnswerShowsBeforeTheSaveOrTheReadReturns() async throws {
        let slow = Slow("five-hour-you-pay", table: try PlanCheckTestTable.load())
        let vm = await window(slow, tools: [.codex, .claude])
        let never = slow.fixture([.answer(.never)]).panel
        let often = slow.fixture([.answer(.often)]).panel
        XCTAssertNotEqual(never.recommendation.heading, often.recommendation.heading, "the answer changes the heading")
        slow.saveHolds = true
        slow.readHolds = true
        let readsBefore = slow.reads

        vm.press(.answer(.often))
        assertShows(vm, often, "often, at once")
        XCTAssertEqual(vm.overview.cards.first { $0.tool == .codex }?.heading, often.recommendation.heading)
        vm.press(.adjustment(.postponedWork))
        let postponed = slow.fixture([.answer(.often), .adjustments([.postponedWork])]).panel
        assertShows(vm, postponed, "the follow-up, at once")
        vm.press(.answer(.never))
        assertShows(vm, never, "a second answer, at once")
        XCTAssertTrue(slow.saved.isEmpty, "no save has returned")
        XCTAssertEqual(slow.reads, readsBefore, "nothing was read")

        // The first save lands, then a read that waits (the next saves wait for it): what shows stays.
        slow.saveHolds = false
        for _ in 0..<200 { slow.releaseSave(); await Task.yield() }
        XCTAssertEqual(slow.saved, [.answer(.often)])
        XCTAssertFalse(slow.readGates.isEmpty, "a read is waiting")
        assertShows(vm, never, "while the read runs")
        await slow.releaseAll()
        await vm.idle(.codex)
        XCTAssertEqual(slow.saved, [.answer(.often), .toggledAdjustment(.postponedWork), .answer(.never)])
        assertShows(vm, never, "read back")
        let want = slow.fixture().panel
        XCTAssertEqual(vm.panel, want)
    }

    func testARefusedSavePutsItBackAndSaysSo() async throws {
        let slow = Slow("five-hour-you-pay", table: try PlanCheckTestTable.load())
        let vm = await window(slow)
        let before = try XCTUnwrap(vm.panel)
        slow.saveHolds = true
        slow.saveFails = true
        let press = vm.press(.answer(.often))
        assertShows(vm, slow.fixture([.answer(.often)]).panel, "at once")
        await slow.waitForGate()
        slow.releaseSave()
        await press?.value
        XCTAssertEqual(vm.panel, before, "everything as it was")
        XCTAssertEqual(vm.lines[.codex]?.text, before.line?.text)
        XCTAssertEqual(vm.notice, PlanCheckDisplay.couldNotSave)
    }

    /// The answer refused, the follow-up pressed beside it and a payer press after it saved: the
    /// refused answer takes its follow-up with it, nothing writes a list with no answer that asks
    /// it, and the payer stays. The next answer brings no follow-up choice back.
    func testARefusedAnswerTakesItsFollowUpWithIt() async throws {
        let slow = Slow("fits", table: try PlanCheckTestTable.load())
        let vm = await window(slow)
        XCTAssertNil(vm.panel?.question.chosen, "unanswered")
        slow.saveHolds = true
        slow.saveFails = true
        vm.press(.answer(.once))
        vm.press(.adjustment(.postponedWork))
        vm.clickPayer(.company)
        assertShows(vm, slow.fixture([.answer(.once), .adjustments([.postponedWork]), .payer(.company)]).panel,
                    "all at once")
        await slow.waitForGate()
        slow.releaseSave()
        for _ in 0..<50 { await Task.yield() }
        slow.saveFails = false
        await slow.releaseAll()
        await vm.idle(.codex)
        XCTAssertEqual(slow.saved, [.payer(.company)], "no follow-up list written without its answer")
        XCTAssertEqual(vm.panel, slow.fixture().panel)
        XCTAssertNil(vm.panel?.question.chosen)
        XCTAssertEqual(vm.notice, PlanCheckDisplay.couldNotSave)

        // The next answer: no follow-up choice comes back; the payer is still the one saved.
        let often = vm.press(.answer(.often))
        XCTAssertEqual(vm.panel?.question.followUp?.chosen, [])
        await often?.value
        await vm.idle(.codex)
        XCTAssertEqual(slow.saved, [.payer(.company), .answer(.often)])
        XCTAssertEqual(vm.panel?.question.chosen, .often)
        XCTAssertEqual(vm.panel?.question.followUp?.chosen, [])
        XCTAssertFalse(vm.panel?.recommendation.notes.contains("You postponed work because of limits.") ?? true)
        XCTAssertEqual(vm.panel, slow.fixture().panel)
        // A follow-up pressed now is saved beside the answer that asks it.
        let pressed = vm.press(.adjustment(.waitedForReset))
        await pressed?.value
        await vm.idle(.codex)
        XCTAssertEqual(slow.saved.last, .toggledAdjustment(.waitedForReset))
        XCTAssertEqual(vm.panel?.question.followUp?.chosen, [.waitedForReset])
    }

    /// Follow-up presses are kept one by one: a refused answer takes only its own, and the ones
    /// pressed beside a later answer are made again over the last list that held, on screen and
    /// in every save after it.
    func testARefusedAnswerTakesOnlyItsOwnFollowUpPresses() async throws {
        // Once, Postponed work, then the refusal, then Often: no choice left.
        do {
            let slow = Slow("fits", table: try PlanCheckTestTable.load())
            let vm = await window(slow)
            slow.saveHolds = true
            slow.saveFails = true
            vm.press(.answer(.once))
            vm.press(.adjustment(.postponedWork))
            await slow.waitForGate()
            slow.releaseSave()
            for _ in 0..<50 { await Task.yield() }
            slow.saveFails = false
            await slow.releaseAll()
            await vm.idle(.codex)
            let often = vm.press(.answer(.often))
            XCTAssertEqual(vm.panel?.question.followUp?.chosen, [])
            await often?.value
            await vm.idle(.codex)
            XCTAssertEqual(slow.saved, [.answer(.often)])
            XCTAssertEqual(vm.panel, slow.fixture().panel, "read back")
            XCTAssertEqual(vm.panel?.question.followUp?.chosen, [])
        }
        // Once, Postponed work, Often, Switched models, and only Once refused: Switched models alone.
        do {
            let slow = Slow("fits", table: try PlanCheckTestTable.load())
            let vm = await window(slow)
            slow.saveHolds = true
            slow.saveFails = true
            vm.press(.answer(.once))
            vm.press(.adjustment(.postponedWork))
            vm.press(.answer(.often))
            vm.press(.adjustment(.switchedModels))
            XCTAssertEqual(vm.panel?.question.followUp?.chosen, [.switchedModels, .postponedWork], "as pressed")
            await slow.waitForGate()
            slow.releaseSave()
            for _ in 0..<50 { await Task.yield() }
            XCTAssertEqual(vm.panel?.question.chosen, .often, "after the refusal")
            XCTAssertEqual(vm.panel?.question.followUp?.chosen, [.switchedModels], "after the refusal")
            slow.saveFails = false
            await slow.releaseAll()
            await vm.idle(.codex)
            XCTAssertEqual(slow.saved, [.answer(.often), .toggledAdjustment(.switchedModels)])
            XCTAssertEqual(vm.panel, slow.fixture().panel, "read back")
            XCTAssertEqual(vm.panel?.question.followUp?.chosen, [.switchedModels])
            XCTAssertFalse(vm.panel?.recommendation.notes.contains("You postponed work because of limits.") ?? true)
        }
    }

    /// The review's two sequences over a saved answer that asks the follow-up: the follow-up press
    /// belongs to the answer it followed, so a refused Once takes Postponed work with it even
    /// though the saved A few times asks the same question.
    func testAFollowUpPressBelongsToTheAnswerItFollowed() async throws {
        let table = try PlanCheckTestTable.load()
        // A few times saved, no choice: Once refused, Postponed work.
        do {
            let slow = Slow("five-hour-you-pay", table: table)
            slow.saved = [.answer(.aFewTimes)]
            let vm = await window(slow)
            let before = try XCTUnwrap(vm.panel)
            slow.refusals = [true]
            vm.press(.answer(.once))
            vm.press(.adjustment(.postponedWork))
            await slow.releaseAll()
            await vm.idle(.codex)
            XCTAssertEqual(slow.saved, [.answer(.aFewTimes)], "nothing written")
            XCTAssertEqual(vm.panel, slow.fixture().panel, "read back")
            XCTAssertEqual(vm.panel, before, "as it was")
            XCTAssertEqual(vm.panel?.question.followUp?.chosen, [])
            XCTAssertEqual(vm.lines[.codex]?.text, before.line?.text)
        }
        // A few times with Waited for a reset saved: Once refused, Postponed work, Often, Switched
        // models. Waited for a reset and Switched models stay, Postponed work goes.
        do {
            let slow = Slow("five-hour-you-pay", table: table)
            slow.saved = [.answer(.aFewTimes), .adjustments([.waitedForReset])]
            let vm = await window(slow)
            slow.refusals = [true]
            vm.press(.answer(.once))
            vm.press(.adjustment(.postponedWork))
            vm.press(.answer(.often))
            vm.press(.adjustment(.switchedModels))
            await slow.releaseAll()
            await vm.idle(.codex)
            let want: [WorkAdjustment] = [.waitedForReset, .switchedModels]
            XCTAssertEqual(Array(slow.saved.dropFirst(2)), [.answer(.often), .toggledAdjustment(.switchedModels)])
            XCTAssertEqual(slow.fixture().result.state.heldAdjustments, want)
            XCTAssertEqual(vm.panel, slow.fixture().panel, "read back")
            XCTAssertEqual(vm.panel?.question.chosen, .often)
            XCTAssertEqual(vm.panel?.question.followUp?.chosen, want)
        }
    }

    /// Every sequence of up to four presses of an answer and a follow-up choice, each save
    /// saved or refused, from no answer and from a saved answer with a saved choice: what reads
    /// back is what the same presses give with each refused press, and every follow-up press of a
    /// refused answer, taken out.
    func testARefusedAnswerTakesItsOwnPressesAndNothingElse() async throws {
        let presses: [Press] = [.answer(.once), .choice(.postponedWork)]
        var sequences: [[(Press, Bool)]] = [[]]
        var all: [[(Press, Bool)]] = []
        for _ in 1...4 {
            sequences = sequences.flatMap { s in presses.flatMap { p in [s + [(p, false)], s + [(p, true)]] } }
            all += sequences
        }
        let table = try PlanCheckTestTable.load()
        let starts: [[PlanCheckChoice]] = [[], [.answer(.aFewTimes), .adjustments([.waitedForReset])]]
        var checked = 0
        for start in starts {
            let slow = Slow("five-hour-you-pay", table: table)
            let at = Int(slow.fixture().context.now.timeIntervalSince1970)
            let first = start.reduce(PlanCheckState()) { $0.applying($1, at: at) }
            for sequence in all {
                let (made, taken, written, state) = Self.expected(sequence, from: first, at: at)
                slow.saved = start
                slow.refusals = []
                let vm = await window(slow)
                // A press taken with its answer is never saved: it has no turn in the refusals.
                slow.refusals = made.indices.filter { !taken[$0] }.map { made[$0].refused }
                for m in made { vm.press(m.press.control) }
                await slow.releaseAll()
                await vm.idle(.codex)
                let name = "\(start.isEmpty ? "unanswered" : "saved") "
                    + sequence.map { "\($0.0)\($0.1 ? "✗" : "")" }.joined(separator: " ")
                XCTAssertEqual(slow.saved, start + written, name)
                let read = slow.fixture()
                XCTAssertEqual(read.result.state.heldAnswer, state.heldAnswer, name)
                XCTAssertEqual(read.result.state.heldAdjustments, state.heldAdjustments, name)
                XCTAssertTrue(vm.panel == slow.panel(), "\(name): shown as read")
                checked += 1
            }
        }
        XCTAssertEqual(checked, 2 * all.count)
    }

    private enum Press: CustomStringConvertible {
        case answer(WorkAnswer), choice(WorkAdjustment)
        var description: String {
            switch self { case .answer(let a): return a.rawValue; case .choice(let c): return c.rawValue }
        }
        var control: PlanCheckControl {
            switch self { case .answer(let a): return .answer(a); case .choice(let c): return .adjustment(c) }
        }
    }

    /// Two accounts of one tool over one fixture, each with its own saved choices; every save
    /// held until `releaseAll`, then refused in turn where `refusals` says so.
    @MainActor private final class Two {
        let records: Records
        var saved: [AccountKey: [PlanCheckChoice]] = [:]
        var refusals: [Bool] = []
        var holding = true
        var gates: [CheckedContinuation<Void, Never>] = []

        init(records: Records) { self.records = records }

        func load(_ account: AccountKey) -> PlanCheckViewModel.Loaded {
            let choices = saved[account] ?? []
            return .panels(records.panel(choices), byPayer: [:], variants: records.fixture(choices).variants)
        }

        func save(_ account: AccountKey, _ choice: PlanCheckChoice) async throws {
            if holding { await withCheckedContinuation { gates.append($0) } }
            if !refusals.isEmpty, refusals.removeFirst() { throw CancellationError() }
            saved[account, default: []].append(choice)
        }

        func releaseAll() async {
            holding = false
            for _ in 0..<200 {
                if !gates.isEmpty { gates.removeFirst().resume() }
                await Task.yield()
            }
        }
    }

    private struct Made { let press: Press; let value: WorkAnswer?; let refused: Bool; let owner: Int? }

    /// The presses of `sequence` as made over `first`, which of them their refused answer takes,
    /// and what is written and held without the refused and the taken ones.
    private static func expected(_ sequence: [(Press, Bool)], from first: PlanCheckState, at: Int)
        -> (made: [Made], taken: [Bool], written: [PlanCheckChoice], state: PlanCheckState) {
        // As pressed: each answer press as the panel then showed it (the chosen one pressed
        // again clears it), each follow-up press with the answer press it followed, if any.
        // A follow-up press while no answer asks it is no press.
        var shown = first
        var made: [Made] = []
        var owner: Int?
        for (press, refused) in sequence {
            switch press {
            case .answer(let a):
                let value = shown.heldAnswer == a ? nil : a
                owner = made.count
                made.append(.init(press: press, value: value, refused: refused, owner: nil))
                shown = shown.applying(.answer(value), at: at)
            case .choice(let c):
                guard shown.heldAnswer?.asksHowAdjusted == true else { continue }
                made.append(.init(press: press, value: nil, refused: refused, owner: owner))
                shown = shown.applying(.adjustments(flip(c, in: shown)), at: at)
            }
        }
        let refusedAnswers = Set(made.indices.filter { i in
            if case .answer = made[i].press { return made[i].refused } else { return false }
        })
        let taken = made.map { $0.owner.map(refusedAnswers.contains) ?? false }
        // Without them, replayed over the start.
        var state = first
        var written: [PlanCheckChoice] = []
        for (i, m) in made.enumerated() where !m.refused && !taken[i] {
            let choice: PlanCheckChoice
            switch m.press {
            case .answer: choice = .answer(m.value)
            case .choice(let c): choice = .toggledAdjustment(c)
            }
            state = state.applying(choice, at: at)
            written.append(choice)
        }
        return (made, taken, written, state)
    }

    /// The table above with one switch to another account of the same tool at any position,
    /// every save held until the presses are made: the presses before it belong to the first
    /// account and the ones after to the second, each read back as the same presses give with
    /// their refused ones and the presses their refused answers took taken out. Sequences
    /// without a switch are the table above.
    func testARefusedAnswerTakesItsOwnPressesAcrossASwitch() async throws {
        enum Step { case press(Press, Bool), switchAccount }
        let steps: [Step] = [.press(.answer(.once), false), .press(.answer(.once), true),
                             .press(.choice(.postponedWork), false), .press(.choice(.postponedWork), true),
                             .switchAccount]
        var sequences: [[Step]] = [[]]
        var all: [[Step]] = []
        for _ in 1...4 {
            sequences = sequences.flatMap { s in steps.compactMap { step -> [Step]? in
                let switches = s.filter { if case .switchAccount = $0 { return true } else { return false } }.count
                if case .switchAccount = step, switches == 1 { return nil }
                return s + [step]
            } }
            all += sequences.filter { $0.contains { if case .switchAccount = $0 { return true } else { return false } } }
        }
        let table = try PlanCheckTestTable.load()
        let starts: [[PlanCheckChoice]] = [[], [.answer(.aFewTimes), .adjustments([.waitedForReset])]]
        let first = AccountKey(rawValue: "codex:synthetic-window")
        let second = AccountKey(rawValue: "codex:synthetic-other")
        let made = Slow("five-hour-you-pay", table: table)
        let at = Int(made.fixture().context.now.timeIntervalSince1970)
        var checked = 0
        for start in starts {
            let begin = start.reduce(PlanCheckState()) { $0.applying($1, at: at) }
            for sequence in all {
                let cut = sequence.firstIndex { if case .switchAccount = $0 { return true } else { return false } }!
                func presses(_ part: ArraySlice<Step>) -> [(Press, Bool)] {
                    part.compactMap { if case .press(let p, let r) = $0 { return (p, r) } else { return nil } }
                }
                let before = Self.expected(presses(sequence[..<cut]), from: begin, at: at)
                let after = Self.expected(presses(sequence[(cut + 1)...]), from: begin, at: at)

                let two = Two(records: made.records)
                two.saved = [first: start, second: start]
                two.refusals = before.made.indices.filter { !before.taken[$0] }.map { before.made[$0].refused }
                    + after.made.indices.filter { !after.taken[$0] }.map { after.made[$0].refused }
                let vm = PlanCheckViewModel(
                    tools: [.codex], selected: .codex,
                    load: { _, account in await two.load(account) },
                    save: { _, account, choice in try await two.save(account, choice) },
                    copy: { _ in true }, clock: .fixed(made.fixture().context.now))
                vm.accountChanged(.codex, to: first)
                await vm.idle(.codex)
                vm.select(.codex)
                for m in before.made { vm.press(m.press.control) }
                vm.accountChanged(.codex, to: second)
                await vm.idle(.codex)
                for m in after.made { vm.press(m.press.control) }
                await two.releaseAll()
                await vm.idle(.codex)
                let name = "\(start.isEmpty ? "unanswered" : "saved") " + sequence.map {
                    switch $0 {
                    case .press(let p, let r): return "\(p)\(r ? "✗" : "")"
                    case .switchAccount: return "⇄"
                    }
                }.joined(separator: " ")
                XCTAssertEqual(two.saved[first], start + before.written, "\(name): first")
                XCTAssertEqual(two.saved[second], start + after.written, "\(name): second")
                XCTAssertEqual(made.make(two.saved[first] ?? []).result.state.heldAdjustments,
                               before.state.heldAdjustments, name)
                XCTAssertEqual(made.make(two.saved[second] ?? []).result.state.heldAdjustments,
                               after.state.heldAdjustments, name)
                XCTAssertTrue(vm.panel == made.records.panel(two.saved[second] ?? []), "\(name): second shown as read")
                checked += 1
            }
        }
        XCTAssertEqual(checked, 2 * all.count)
    }

    /// One follow-up choice flipped in the list `state` holds, in list order.
    private static func flip(_ c: WorkAdjustment, in state: PlanCheckState) -> [WorkAdjustment] {
        var chosen = Set(state.heldAdjustments)
        if chosen.contains(c) { chosen.remove(c) } else { chosen.insert(c) }
        return WorkAdjustment.allCases.filter(chosen.contains)
    }

    /// An active Not now is handled before the action or the payer: whatever answer and payer
    /// follow it, in either order, the row shows the plan alone and the tab the set-aside state
    /// with Undo and the request's link where one is offered; the Undo the panel offers brings
    /// back the advice that state has without it. An answer that changes the conclusion ends the
    /// Not now, as another conclusion does: that state shows as it would without it.
    func testNotNowHoldsUnderEveryAnswerAndPayer() async throws {
        let table = try PlanCheckTestTable.load()
        var checked = 0, ended = 0
        for name in ["room-to-spare", "five-hour-you-pay"] {
            let records = Records(name, table: table)
            for answer in WorkAnswer.allCases {
                for payer in [PlanTable.Payer.developer, .company] {
                    for answerFirst in [true, false] {
                        let label = "\(name) \(answer) \(payer) \(answerFirst ? "answer first" : "payer first")"
                        let slow = Slow(records: records)
                        // Both start under Keep … for now, where no dismissal is offered (ruling
                        // 33 e) and a press saves nothing; one stored before (as Not now) still
                        // reads, and keeps its Undo until it ends.
                        let bare = slow.panel()
                        XCTAssertFalse(bare.hideOffered(current: true), "\(label): \(bare.recommendation.heading)")
                        slow.saved = [.notNow(conclusion: bare.conclusionKey, stopRunID: bare.stopRunID)]
                        let vm = await window(slow)
                        let setAsideOn = vm.panel?.conclusionKey
                        await vm.notNow()
                        await vm.idle(.codex)
                        XCTAssertEqual(slow.saved.count, 1, "\(label): nothing more to hide")
                        if answerFirst { await vm.answer(answer); await vm.setPayer(payer) }
                        else { await vm.setPayer(payer); await vm.answer(answer) }
                        await vm.idle(.codex)
                        XCTAssertEqual(vm.panel, slow.panel(), "\(label): read back")
                        let without = slow.records.panel(slow.saved.filter {
                            if case .notNow = $0 { return false } else { return true }
                        })
                        guard without.conclusionKey == setAsideOn else {
                            XCTAssertEqual(vm.panel?.advice, without.advice, "\(label): Not now ended")
                            XCTAssertEqual(vm.lines[.codex]?.text, without.line?.text, "\(label): Not now ended")
                            ended += 1
                            continue
                        }
                        XCTAssertNil(vm.lines[.codex], "\(label): the row, the plan alone")
                        XCTAssertEqual(vm.panel?.recommendation.setAside, true, label)
                        guard case .setAside(_, let undo, let link)? = vm.panel?.advice else {
                            XCTFail("\(label): set aside with Undo, not \(String(describing: vm.panel?.advice))")
                            continue
                        }
                        XCTAssertEqual(undo, PlanCheckDisplay.undo, label)
                        XCTAssertEqual(link, without.request == nil ? nil : PlanCheckDisplay.writeToAdmin, label)

                        await vm.undoNotNow()
                        await vm.idle(.codex)
                        XCTAssertEqual(slow.saved.last, .undoNotNow, label)
                        XCTAssertEqual(vm.panel?.advice, without.advice, "\(label): after Undo")
                        XCTAssertEqual(vm.panel?.recommendation, without.recommendation, "\(label): after Undo")
                        XCTAssertEqual(vm.lines[.codex]?.text, without.line?.text, "\(label): the row after Undo")
                        checked += 1
                    }
                }
            }
        }
        XCTAssertEqual(checked + ended, 2 * WorkAnswer.allCases.count * 2 * 2)
        XCTAssertGreaterThan(checked, ended, "most of them keep the Not now")
    }

    /// An active Not now comes before Never: the popover row stays hidden and the tab keeps the
    /// set-aside state with its Undo; the Undo the panel offers brings Never's own Keep back.
    func testNotNowComesBeforeNever() async throws {
        let slow = Slow("five-hour-you-pay", table: try PlanCheckTestTable.load())
        // Stored before ruling 33 under Keep … for now, where no link is offered now.
        let bare = slow.fixture().panel
        slow.saved = [.notNow(conclusion: bare.conclusionKey, stopRunID: bare.stopRunID)]
        let vm = await window(slow)
        guard case .setAside? = vm.panel?.advice else { return XCTFail("Not now offers Undo") }
        await vm.answer(.never)
        await vm.idle(.codex)
        XCTAssertEqual(vm.panel, slow.fixture().panel, "read back")
        XCTAssertNil(vm.lines[.codex], "the row: the plan alone")
        XCTAssertEqual(vm.panel?.recommendation.setAside, true, "still set aside")
        XCTAssertEqual(vm.panel?.recommendationShown(current: true), false)
        guard case .setAside(_, let undo, _)? = vm.panel?.advice else { return XCTFail("Never keeps the Undo") }
        XCTAssertEqual(undo, PlanCheckDisplay.undo)

        // The Undo the panel offers.
        await vm.undoNotNow()
        await vm.idle(.codex)
        let never = slow.fixture().panel
        XCTAssertEqual(slow.saved.last, .undoNotNow)
        XCTAssertNotNil(never.line)
        XCTAssertEqual(vm.panel?.recommendation.heading, never.recommendation.heading)
        XCTAssertTrue(vm.panel?.recommendation.heading.hasPrefix("Keep") ?? false)
        XCTAssertEqual(vm.panel?.recommendation.setAside, false)
        XCTAssertEqual(vm.lines[.codex]?.text, never.line?.text, "Never's Keep, in the row")
    }

    /// Hidden under `Consider upgrading`, then answered Never: the heading is Keep, where no link
    /// is offered, and the dismissal keeps its Undo; the Undo brings Never's Keep back.
    func testAHiddenSuggestionKeepsItsUndoUnderKeep() async throws {
        let slow = Slow("max", table: try PlanCheckTestTable.load())
        let vm = await window(slow, tools: [.claude], tool: .claude)
        await vm.answer(.often)
        await vm.idle(.claude)
        XCTAssertEqual(vm.panel?.recommendation.heading, "Consider upgrading")
        XCTAssertEqual(vm.panel?.hideOffered(current: true), true)
        await vm.notNow()
        await vm.idle(.claude)
        guard case .setAside(let notice, let undo, _)? = vm.panel?.advice else { return XCTFail("hidden") }
        XCTAssertEqual(notice, "Suggestion hidden.")
        XCTAssertEqual(undo, PlanCheckDisplay.undo)
        XCTAssertEqual(vm.panel?.hideOffered(current: true), false, "no second link while hidden")
        await vm.answer(.never)
        await vm.idle(.claude)
        let keep = slow.fixture(slow.saved.filter { if case .notNow = $0 { return false } else { return true } }).panel
        XCTAssertEqual(keep.recommendation.heading, "Keep Max")
        guard case .setAside? = vm.panel?.advice else { return XCTFail("Keep keeps the Undo") }
        await vm.undoNotNow()
        await vm.idle(.claude)
        XCTAssertEqual(vm.panel?.recommendation.heading, "Keep Max")
        XCTAssertEqual(vm.panel?.hideOffered(current: true), false)
    }

    /// A heavy record: Claude Pro read every 20 minutes for 93 days, usage credits on at a flat
    /// $10, the weekly limit at 100 % for the last hour of each of the latest `runOuts` weeks.
    private func heavy(runOuts: Int, table: PlanTable) -> Slow {
        let day = 86_400.0, hour = 3_600.0, end = 93 * day
        let r = F.Recorder(tool: .claude, account: AccountKey(rawValue: "claude:synthetic-window"))
        var deadlines: [TimeInterval] = []
        var d = r.weeklyReset(end) - 7 * day
        while deadlines.count < runOuts, d > 0 {
            if d <= end { deadlines.append(d) }
            d -= 7 * day
        }
        let flat = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 10, currency: "USD", currencyExponent: 2)
        r.history(to: end, every: 20 * 60, plan: "pro", extra: flat,
                  weekly: { t in deadlines.contains { t >= $0 - hour && t < $0 } ? 100 : 10 })
        let runs = r.runs()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = F.base + end
        let context = PlanCheckDisplay.Context(email: "ana@example.com", table: table, now: now)
        return Slow(make: { choices in
            let state = choices.reduce(PlanCheckState()) { $0.applying($1, at: Int(now.timeIntervalSince1970)) }
            let prepared = PlanCheck.prepare(.init(tool: .claude, account: r.account, runs: runs, table: table,
                                                   asOf: now, calendar: calendar, state: state))
            return F.Fixture(name: "heavy", result: prepared.result(state: state)!, context: context,
                             prepared: prepared)
        })
    }

    /// Drawn: an answer repaints the tab in the click's own turn, the save and any read still
    /// waiting, on a heavy record (6,697 readings) with no, four and ten weekly run-outs on credits.
    /// Judged by what happens: once `press` returns, before the run loop turns, the model holds the
    /// new answer, heading, reason lines, What to do and popover line; no read is started; and the
    /// one pass of the run loop that ends the click's turn draws it. The two times kept compare
    /// the same kind of work, plain Swift on the record held, on the same machine in the same run,
    /// so a machine with another balance of processor and drawing moves both sides alike: a press
    /// takes about what the panel it builds takes alone, and that panel about a fifteenth of the
    /// record worked out again from its readings, where working the stops out again for each
    /// answer took a third to a half or more.
    func testAnAnswerRepaintsAtOnce() async throws {
        let table = try PlanCheckTestTable.load()
        func ms(_ d: Duration) -> Double { Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000 }
        func list(_ v: [Double]) -> String { v.map { String(format: "%.1f", $0) }.joined(separator: ",") }
        func median(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            return sorted.count % 2 == 1 ? sorted[sorted.count / 2]
                : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        }
        for runOuts in [0, 4, 10] {
            let slow = heavy(runOuts: runOuts, table: table)
            let read = slow.fixture()
            let held = try XCTUnwrap(read.variants, "\(runOuts) run-outs: the read holds its record")
            let prepared = try XCTUnwrap(read.prepared)
            XCTAssertGreaterThan(prepared.input.runs.count, 0)
            let vm = await window(slow, tools: [.claude], tool: .claude)
            let root = PlanCheckView(viewModel: vm, presentsSheets: false).frame(width: 640, height: 1_100)
            let hosting = NSHostingView(rootView: root)
            hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 1_100)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = hosting
            window.layoutIfNeeded()
            spin(0.2)
            slow.saveHolds = true
            slow.readHolds = true
            let readsBefore = slow.reads

            var presses: [Double] = []
            var builds: [Double] = []
            var choices: [PlanCheckChoice] = []
            var last = try draw(hosting)
            for control in [PlanCheckControl.answer(.often), .adjustment(.postponedWork), .answer(.never),
                            .answer(.once), .adjustment(.switchedModels),
                            // Ruling 30's cell: A few times with postponed work.
                            .answer(.aFewTimes), .adjustment(.postponedWork)] {
                switch control {
                case .answer(let a): choices.append(.answer(a))
                case .adjustment(let a):
                    var chosen = Set(vm.panel?.question.followUp?.chosen ?? [])
                    if chosen.remove(a) == nil { chosen.insert(a) }
                    choices.append(.adjustments(WorkAdjustment.allCases.filter(chosen.contains)))
                default: break
                }
                // The panel the press must show, built alone from the record the read held.
                let still = ContinuousClock.now
                let expected = try XCTUnwrap(held.panel(after: choices, at: read.context.now))
                builds.append(ms(still.duration(to: .now)))
                XCTAssertNotEqual(vm.panel, expected, "\(runOuts) run-outs: \(control) changes what shows")

                let start = ContinuousClock.now
                vm.press(control)
                presses.append(ms(start.duration(to: .now)))
                // Before the run loop turns: the model, then what a layout draws from it.
                XCTAssertEqual(vm.panel?.question.chosen, expected.question.chosen, "\(runOuts) run-outs: \(control)")
                XCTAssertEqual(vm.panel?.question.followUp?.chosen, expected.question.followUp?.chosen,
                               "\(runOuts) run-outs: \(control)")
                XCTAssertEqual(vm.panel?.question.effect, expected.question.effect, "\(runOuts) run-outs: \(control)")
                XCTAssertEqual(vm.panel?.recommendation, expected.recommendation,
                               "\(runOuts) run-outs: \(control), the heading and reason lines in the same turn")
                XCTAssertEqual(vm.panel?.whatToDoSentences(current: true), expected.whatToDoSentences(current: true),
                               "\(runOuts) run-outs: \(control)")
                XCTAssertEqual(vm.lines[.claude]?.text, expected.line?.text, "\(runOuts) run-outs: \(control)")
                // SwiftUI takes the change on the run loop's next pass, the one that ends the
                // click's turn: one pass, no wait for the save or a read, and it is drawn.
                spin(0)
                hosting.layoutSubtreeIfNeeded()
                let drawn = try draw(hosting)
                XCTAssertNotEqual(drawn, last, "\(runOuts) run-outs: \(control) repaints in the click's turn")
                XCTAssertEqual(slow.reads, readsBefore, "\(runOuts) run-outs: \(control) reads nothing")
                last = drawn
            }
            XCTAssertTrue(slow.saved.isEmpty, "measured with the first save still waiting")
            XCTAssertTrue(slow.readGates.isEmpty, "\(runOuts) run-outs: no read was started")
            let cell = slow.fixture([.answer(.aFewTimes), .adjustments([.switchedModels, .postponedWork])]).panel
            XCTAssertEqual(vm.panel?.recommendation.heading, cell.recommendation.heading, "\(runOuts) run-outs")
            if runOuts > 0 { XCTAssertEqual(cell.recommendation.heading, "Consider upgrading", "\(runOuts) run-outs") }

            // The record worked out again from its readings, as a read does.
            var fulls: [Double] = []
            for _ in 0..<3 {
                let start = ContinuousClock.now
                _ = PlanCheck.prepare(prepared.input)
                fulls.append(ms(start.duration(to: .now)))
            }
            print("PLAN-CHECK-ANSWER-REPAINT runOuts=\(runOuts) press=\(list(presses)) build=\(list(builds)) full=\(list(fulls))")
            // Medians, so one press slowed by a loaded machine doesn't decide it. The press does
            // nothing the repaint waits for beyond the panel it builds (here about 1 ×).
            XCTAssertLessThan(median(presses), 5 * median(builds),
                              "\(runOuts) run-outs: the median press, against building its panel alone")
            // That panel is made from the record held, not by working the readings out again for
            // the answer (here about a fifteenth).
            XCTAssertLessThan(median(builds), 0.3 * median(fulls),
                              "\(runOuts) run-outs: the median panel, against the record worked out again")
            window.contentView = nil
            await slow.releaseAll()
            await vm.idle(.claude)
        }
    }

    /// The run loop, from synchronous code: once (`0`), or for a while to let the first draw land.
    private func spin(_ seconds: TimeInterval) {
        if seconds == 0 { RunLoop.main.run(mode: .default, before: Date()) }
        else { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    }

    private func draw(_ hosting: NSView) throws -> Data {
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }
}
