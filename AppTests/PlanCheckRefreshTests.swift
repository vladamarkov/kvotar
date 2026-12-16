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
}
