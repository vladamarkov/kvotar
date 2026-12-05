import XCTest
import KvotarCore
@testable import KvotarUI

/// A change that a running History load may have missed, such as the tool's account changing,
/// is followed by one more load. An ordinary reload request during a load is still coalesced.
@MainActor
final class HistoryViewModelReloadAfterChangeTests: XCTestCase {

    /// Counts the loads and holds each one until it is released.
    private actor Loader {
        private(set) var started = 0
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func load() async -> HistoryReport? {
            started += 1
            await withCheckedContinuation { waiting.append($0) }
            return nil
        }
        func releaseOne() { if !waiting.isEmpty { waiting.removeFirst().resume() } }
    }

    private func waitUntil(_ condition: @escaping () async -> Bool) async {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func testChangeDuringALoadIsFollowedByOneMoreLoad() async {
        let loader = Loader()
        let model = HistoryViewModel(load: { await loader.load() })

        model.reload()
        await waitUntil { await loader.started == 1 }
        model.reloadAfterChange()
        model.reloadAfterChange()
        await loader.releaseOne()
        await waitUntil { await loader.started == 2 }
        var started = await loader.started
        XCTAssertEqual(started, 2, "the change is not dropped, and two changes are one load")

        await loader.releaseOne()
        await waitUntil { !model.isLoading }
        started = await loader.started
        XCTAssertEqual(started, 2)
        XCTAssertFalse(model.isLoading)
    }

    func testOrdinaryReloadDuringALoadIsStillCoalesced() async {
        let loader = Loader()
        let model = HistoryViewModel(load: { await loader.load() })

        model.reload()
        await waitUntil { await loader.started == 1 }
        model.reload()
        await loader.releaseOne()
        await waitUntil { !model.isLoading }
        let started = await loader.started
        XCTAssertEqual(started, 1)
    }

    // MARK: Account change (decision record 0006)

    private var shown: HistoryReport { HXFix.report([HXFix.tool(.codex)]) }

    /// A switch: the previous account's experience leaves at once, the reader's place stays,
    /// and a load that returns nothing brings none of it back.
    func testAccountChangeClearsTheExperienceAndANilLoadKeepsNothing() async {
        var answer: HistoryReport? = shown
        let model = HistoryViewModel(load: { answer })
        model.reload()
        await waitUntil { model.experience != nil }
        XCTAssertNotNil(model.experience)
        model.mode = .exploreUsage
        model.provider = .tool(.codex)

        answer = nil
        model.accountChanged()
        XCTAssertNil(model.experience, "nothing of the previous account while the load runs")
        await waitUntil { !model.isLoading }
        XCTAssertNil(model.experience, "a load that returned nothing keeps nothing")
        XCTAssertEqual(model.mode, .exploreUsage)
        XCTAssertEqual(model.provider, .tool(.codex))
    }

    /// A closed window's content goes too, so its next open does not show it first.
    func testAccountChangeWhileClosedClearsWithoutLoading() async {
        let model = HistoryViewModel(experience: HXFix.experience([HXFix.tool(.codex)]))
        model.accountChanged(reload: false)
        XCTAssertNil(model.experience)
        XCTAssertFalse(model.isLoading)
    }

    /// A reload for the same account, after past sessions got their owners, never blanks: a nil
    /// result keeps what is shown.
    func testSameAccountRefreshNeverBlanks() async {
        var answer: HistoryReport? = shown
        let model = HistoryViewModel(load: { answer })
        model.reload()
        await waitUntil { model.experience != nil }
        answer = nil
        model.reloadAfterChange()
        XCTAssertNotNil(model.experience)
        await waitUntil { !model.isLoading }
        XCTAssertNotNil(model.experience)
    }

    /// A's load is ready just as B's change clears the window, and B's read is held: A's result
    /// is dropped and never reappears; the follow-up load still runs and shows B.
    func testAsResultReadyAsBClearsNeverReappears() async {
        actor Gate {
            private(set) var started = 0
            private var waiting: [CheckedContinuation<Void, Never>] = []
            func enter() async -> Int {
                started += 1
                let n = started
                await withCheckedContinuation { waiting.append($0) }
                return n
            }
            func releaseOne() { if !waiting.isEmpty { waiting.removeFirst().resume() } }
        }
        let gate = Gate()
        let aReport = HXFix.report([HXFix.tool(.codex)])
        let bReport = HXFix.report([HXFix.tool(.codex), HXFix.tool(.claude)])
        let model = HistoryViewModel(load: {
            await gate.enter() == 1 ? aReport : bReport
        })
        model.reload()
        await waitUntil { await gate.started == 1 }
        model.accountChanged()
        await gate.releaseOne()
        await waitUntil { await gate.started == 2 }
        let started = await gate.started
        XCTAssertEqual(started, 2, "the follow-up load runs")
        XCTAssertNil(model.experience, "A never reappears while B's read is held")
        let aPages = HistoryDisplay.experience(aReport, now: Date()).pages.count
        let bPages = HistoryDisplay.experience(bReport, now: Date()).pages.count
        XCTAssertNotEqual(aPages, bPages, "the two results can be told apart")

        await gate.releaseOne()
        await waitUntil { !model.isLoading }
        XCTAssertEqual(model.experience?.pages.count, bPages, "B's own result is shown")
    }
}
