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
}
