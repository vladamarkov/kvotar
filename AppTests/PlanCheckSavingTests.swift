import XCTest
import KvotarCore
import KvotarUI

/// The app's own decision for a Plan check choice: written to the account it was clicked for,
/// even after a switch.
@MainActor
final class PlanCheckSavingTests: XCTestCase {
    private actor Writes {
        var all: [(AccountKey, PlanCheckChoice)] = []
        var holding = true
        var waiting: [CheckedContinuation<Void, Never>] = []
        func write(_ account: AccountKey, _ choice: PlanCheckChoice) async {
            if holding { await withCheckedContinuation { waiting.append($0) } }
            all.append((account, choice))
        }
        func release() {
            holding = false
            waiting.forEach { $0.resume() }
            waiting = []
        }
        var count: Int { waiting.count }
    }

    private let a = AccountKey(rawValue: "claude:synthetic-a")
    private let b = AccountKey(rawValue: "claude:synthetic-b")

    private func model(writes: Writes) -> PlanCheckViewModel {
        let vm = PlanCheckViewModel(
            tools: [.claude], load: { _, _ in .noReadings },
            save: PlanCheckSaving.save(write: { _, account, choice in
                await writes.write(account, choice)
            }),
            copy: { _ in true })
        vm.accountChanged(.claude, to: a)
        return vm
    }

    /// `Often`, then `Clear` queued behind it; B goes live before `Clear` is written. Both land on A,
    /// in order, so A's answer is cleared as clicked.
    func testAQueuedChoiceIsWrittenToItsAccount() async {
        let writes = Writes()
        let vm = model(writes: writes)
        await vm.idle(.claude)
        let often = Task { await vm.choose(.answer(.often)) }
        while await writes.count == 0 { await Task.yield() }
        let clear = Task { await vm.choose(.answer(nil)) }
        for _ in 0..<20 { await Task.yield() }
        vm.accountChanged(.claude, to: b)
        await writes.release()
        _ = await (often.value, clear.value)
        let all = await writes.all
        XCTAssertEqual(all.map(\.0), [a, a])
        XCTAssertEqual(all.map(\.1), [.answer(.often), .answer(nil)])
    }
}
