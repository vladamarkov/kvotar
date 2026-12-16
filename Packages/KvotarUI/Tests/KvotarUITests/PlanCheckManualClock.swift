import Foundation
import KvotarUI

/// Time that moves only when a test moves it. A wait ends when `advance` passes its end, at once
/// when it is zero or less (so a loop of zero waits shows up as reads), or when its task is
/// cancelled.
final class PlanCheckManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    private var sleepers: [(id: UUID, end: Date, wake: CheckedContinuation<Void, Never>)] = []

    init(_ start: Date) { current = start }

    var now: Date { lock.lock(); defer { lock.unlock() }; return current }

    var clock: PlanCheckClock {
        PlanCheckClock(now: { [unowned self] in self.now }, sleep: { [unowned self] in await self.sleep($0) })
    }

    /// Seconds left on each wait still running, soonest first.
    var pending: [TimeInterval] {
        lock.lock(); defer { lock.unlock() }
        return sleepers.map { $0.end.timeIntervalSince(current) }.sorted()
    }

    func sleep(_ seconds: TimeInterval) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (wake: CheckedContinuation<Void, Never>) in
                lock.lock()
                if seconds <= 0 || Task.isCancelled {
                    lock.unlock()
                    wake.resume()
                    return
                }
                sleepers.append((id, current.addingTimeInterval(seconds), wake))
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            let gone = sleepers.filter { $0.id == id }
            sleepers.removeAll { $0.id == id }
            lock.unlock()
            gone.forEach { $0.wake.resume() }
        }
    }

    /// Moves time on and ends the waits it passes.
    func advance(_ seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        let due = sleepers.filter { $0.end <= current }
        sleepers.removeAll { $0.end <= current }
        lock.unlock()
        due.forEach { $0.wake.resume() }
    }

    /// Moves time on without ending any wait: a timer that hasn't fired yet.
    func jump(_ seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }

    /// Ends every wait, so no task is left waiting when the test ends.
    func finish() {
        lock.lock()
        let all = sleepers
        sleepers = []
        lock.unlock()
        all.forEach { $0.wake.resume() }
    }
}
