import XCTest
import KvotarCore
import KvotarUI

/// When the Plan check is read: after a committed run write while the window shows, never while
/// it is hidden, and at most once a minute after poll writes when reads are slow.
@MainActor
final class PlanCheckRefreshTests: XCTestCase {
    private final class Count: @unchecked Sendable {
        let lock = NSLock()
        private var n = 0
        func add() { lock.lock(); n += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    private let account = AccountKey(rawValue: "codex:synthetic-refresh")

    private func make(visible: Bool) -> (PlanCheckRefresher, PlanCheckViewModel, Count) {
        let count = Count()
        let vm = PlanCheckViewModel(tools: [.codex], load: { _, _ in
            count.add()
            return .noReadings
        }, save: { _, _, _ in }, copy: { _ in })
        let refresher = PlanCheckRefresher()
        refresher.attach(vm)
        refresher.isVisible = { visible }
        vm.accountChanged(.codex, to: account)
        return (refresher, vm, count)
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func testAHiddenWindowReadsNothing() async {
        let (refresher, vm, count) = make(visible: false)
        refresher.runWritten(.codex)
        await settle()
        XCTAssertEqual(count.value, 0)
        XCTAssertFalse(vm.isConfirmed, "the write still keeps Copy off")
    }

    func testARunWriteReadsAnOpenWindow() async {
        let (refresher, vm, count) = make(visible: true)
        refresher.runWritten(.codex)
        await settle()
        XCTAssertEqual(count.value, 1)
        XCTAssertTrue(vm.isConfirmed)
    }

    func testSlowReadsAfterPollsWaitAMinute() async {
        let (refresher, vm, count) = make(visible: true)
        refresher.throttlePollReads = true
        refresher.runWritten(.codex)
        await settle()
        refresher.runWritten(.codex)
        refresher.runWritten(.codex)
        await settle()
        XCTAssertEqual(count.value, 1, "the later writes wait for one read a minute on")
        XCTAssertFalse(vm.isConfirmed)
    }

    func testAnAccountChangeReadsTheNewAccount() async {
        let (refresher, vm, count) = make(visible: true)
        refresher.accountChanged(.codex, to: AccountKey(rawValue: "codex:synthetic-other"))
        XCTAssertEqual(vm.content, .loading, "cleared before any await")
        await settle()
        XCTAssertEqual(count.value, 1)
    }

    // MARK: On a manual clock

    private func scripted(_ script: LoadScript, clock: ManualClock)
        -> (PlanCheckRefresher, PlanCheckViewModel) {
        let vm = PlanCheckViewModel(tools: [.codex], load: { _, _ in try await script.load() },
                                    save: { _, _, _ in }, copy: { _ in }, now: { clock.now })
        let refresher = PlanCheckRefresher(now: { clock.now }, sleep: { await clock.sleep($0) })
        refresher.attach(vm)
        refresher.isVisible = { true }
        vm.accountChanged(.codex, to: account)
        return (refresher, vm)
    }

    private func panel() throws -> PlanCheckPanel {
        try XCTUnwrap(PlanCheckFixtures.fixture("blocked-now", table: nil)).panel
    }

    /// The timer goes at `recheckAt`, which Core puts a second past the edge: a block proven for
    /// 600 seconds is read again at 601, not at 600 and not at 602.
    func testDeadlines() async throws {
        let panel = try panel()
        let clock = ManualClock(panel.recheckAt.addingTimeInterval(-300))
        let script = LoadScript(.panel(panel))
        let (refresher, vm) = scripted(script, clock: clock)
        refresher.read(.codex)
        await settle()
        var count = await script.count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(clock.pending, [300])
        clock.advance(299)
        await settle()
        count = await script.count
        XCTAssertEqual(count, 1, "not before recheckAt")
        clock.advance(1)
        await settle()
        count = await script.count
        XCTAssertEqual(count, 2, "read at recheckAt")
        XCTAssertTrue(vm.isConfirmed)
        clock.finish()
    }

    /// A wake reads again, and Copy is off until that read is done.
    func testAWakeReadsAgain() async throws {
        let clock = ManualClock(Date(timeIntervalSince1970: 1_800_000_000))
        let script = LoadScript(.noReadings)
        let (refresher, vm) = scripted(script, clock: clock)
        refresher.read(.codex)
        await settle()
        await script.hold()
        refresher.wake()
        XCTAssertFalse(vm.isConfirmed)
        await settle()
        await script.release()
        await settle()
        let count = await script.count
        XCTAssertEqual(count, 2)
        XCTAssertTrue(vm.isConfirmed)
        clock.finish()
    }

    /// A failed read with nothing to keep is tried again after a minute, then every ten.
    func testAFailedReadIsTriedAgain() async throws {
        let clock = ManualClock(Date(timeIntervalSince1970: 1_800_000_000))
        let script = LoadScript(.noReadings)
        await script.fail(true)
        let (refresher, vm) = scripted(script, clock: clock)
        refresher.read(.codex)
        await settle()
        XCTAssertEqual(vm.contents[.codex], .failed)
        XCTAssertEqual(clock.pending, [60])
        clock.advance(59)
        await settle()
        var count = await script.count
        XCTAssertEqual(count, 1)
        clock.advance(1)
        await settle()
        count = await script.count
        XCTAssertEqual(count, 2)
        XCTAssertEqual(clock.pending, [600])
        await script.fail(false)
        clock.advance(600)
        await settle()
        count = await script.count
        XCTAssertEqual(count, 3)
        if case .noReadings? = vm.contents[.codex] {} else {
            XCTFail("the read that succeeded is shown: \(String(describing: vm.contents[.codex]))")
        }
        XCTAssertTrue(clock.pending.isEmpty, "no retry once a read succeeds")
        clock.finish()
    }

    /// Many writes during one read give one more read, not one each.
    func testCoalesced() async throws {
        let clock = ManualClock(Date(timeIntervalSince1970: 1_800_000_000))
        let script = LoadScript(.noReadings)
        let (refresher, vm) = scripted(script, clock: clock)
        await script.hold()
        refresher.runWritten(.codex)
        await settle()
        refresher.runWritten(.codex)
        refresher.runWritten(.codex)
        refresher.runWritten(.codex)
        await settle()
        await script.release()
        await settle()
        await script.release()
        await settle()
        let count = await script.count
        XCTAssertEqual(count, 2)
        XCTAssertTrue(vm.isConfirmed)
        clock.finish()
    }
}

/// The view model's load, scripted: a result, a failure, or held until released.
actor LoadScript {
    struct Failure: Error {}
    private let result: PlanCheckViewModel.Loaded
    private(set) var count = 0
    private var failing = false
    private var holding = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ result: PlanCheckViewModel.Loaded) { self.result = result }

    func fail(_ on: Bool) { failing = on }
    func hold() { holding = true }

    /// Lets the held loads finish; loads after this are held no more.
    func release() {
        holding = false
        let held = waiting
        waiting = []
        held.forEach { $0.resume() }
    }

    func load() async throws -> PlanCheckViewModel.Loaded {
        count += 1
        if holding { await withCheckedContinuation { waiting.append($0) } }
        if failing { throw Failure() }
        return result
    }
}

/// Time that moves only when a test moves it. `sleep` waits until `advance` passes its end.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    private var sleepers: [(end: Date, wake: CheckedContinuation<Void, Never>)] = []

    init(_ start: Date) { current = start }

    var now: Date { lock.lock(); defer { lock.unlock() }; return current }

    /// Seconds left on each sleep still waiting, soonest first.
    var pending: [TimeInterval] {
        lock.lock(); defer { lock.unlock() }
        return sleepers.map { $0.end.timeIntervalSince(current) }.sorted()
    }

    func sleep(_ seconds: TimeInterval) async {
        await withCheckedContinuation { (wake: CheckedContinuation<Void, Never>) in
            lock.lock()
            sleepers.append((current.addingTimeInterval(seconds), wake))
            lock.unlock()
        }
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        let due = sleepers.filter { $0.end <= current }
        sleepers.removeAll { $0.end <= current }
        lock.unlock()
        due.forEach { $0.wake.resume() }
    }

    /// Wakes every sleeper, so no task is left waiting when the test ends.
    func finish() {
        lock.lock()
        let all = sleepers
        sleepers = []
        lock.unlock()
        all.forEach { $0.wake.resume() }
    }
}
