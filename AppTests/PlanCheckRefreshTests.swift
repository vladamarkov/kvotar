import XCTest
import KvotarCore
import KvotarUI

/// The app's events reach the Plan check's one reader for each tool: a committed run write, a
/// wake, a clock change, an account change, a past-readings import and the window opening. When and how often it
/// reads is the view model's, tested on a manual clock in `PlanCheckViewModelTests`.
@MainActor
final class PlanCheckRefreshTests: XCTestCase {
    private let account = AccountKey(rawValue: "codex:synthetic-refresh")

    private func make() -> (PlanCheckRefresher, PlanCheckViewModel, LoadScript) {
        let script = LoadScript(.noReadings)
        let vm = PlanCheckViewModel(tools: [.codex], load: { _, _ in try await script.load() },
                                    save: { _, _, _ in }, copy: { _ in true })
        let refresher = PlanCheckRefresher()
        refresher.attach(vm)
        refresher.accountChanged(.codex, to: account)
        return (refresher, vm, script)
    }

    /// Every event reads once, window open or not, and the read confirms.
    func testEachEventReads() async {
        let (refresher, vm, script) = make()
        await vm.idle(.codex)
        var expected = 1
        let events: [(String, () -> Void)] = [
            ("run write", { refresher.runWritten(.codex) }),
            ("wake", { refresher.wake() }),
            ("clock set", { refresher.clockChanged() }),
            ("past readings", { refresher.choicesChanged(.codex) }),
            ("open", { refresher.windowOpened() }),
            ("account", { refresher.accountChanged(.codex, to: AccountKey(rawValue: "codex:synthetic-other")) }),
        ]
        for (name, event) in events {
            event()
            await vm.idle(.codex)
            expected += 1
            let count = await script.count
            XCTAssertEqual(count, expected, name)
            XCTAssertTrue(vm.isConfirmed, name)
        }
    }

    /// With no window at all, a run write and a wake are read: the popover line needs them.
    func testItReadsWithoutAWindow() async {
        let (refresher, vm, script) = make()
        await vm.idle(.codex)
        refresher.runWritten(.codex)
        await vm.idle(.codex)
        refresher.wake()
        await vm.idle(.codex)
        let count = await script.count
        XCTAssertEqual(count, 3)
        XCTAssertTrue(vm.isConfirmed)
    }

    func testAnAccountChangeClearsAtOnce() async {
        let (refresher, vm, _) = make()
        await vm.idle(.codex)
        refresher.accountChanged(.codex, to: AccountKey(rawValue: "codex:synthetic-other"))
        XCTAssertEqual(vm.content, .loading, "cleared before any await")
        await vm.idle(.codex)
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
