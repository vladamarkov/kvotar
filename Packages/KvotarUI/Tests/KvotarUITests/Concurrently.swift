import Foundation

/// Pure work for many cases at once, the results in the order given, so a test can work out
/// every fixture's result and panel on all cores, then assert on them one by one in its own order.
/// The app builds its panels off the main actor the same way.
enum Concurrently {
    static func map<T: Sendable, R: Sendable>(_ items: [T], _ work: @Sendable (T) -> R) -> [R] {
        let results = Results<R>(count: items.count)
        DispatchQueue.concurrentPerform(iterations: items.count) { i in results.set(i, work(items[i])) }
        return results.values
    }

    private final class Results<R>: @unchecked Sendable {
        private let lock = NSLock()
        private var slots: [R?]

        init(count: Int) { slots = Array(repeating: nil, count: count) }

        func set(_ i: Int, _ value: R) { lock.withLock { slots[i] = value } }

        var values: [R] { lock.withLock { slots.map { $0! } } }
    }
}
