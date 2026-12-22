import Foundation
import KvotarCore

/// The History page's state (docs/spec/history.md, "Opening and living" and "The period"): the page on
/// screen, the period asked for, and the three pages held in memory while the window is open.
/// The pages come finished from `load`, so this holds no facts and formats nothing.
///
/// - **One worker** reads one page at a time, always the one wanted now: the period asked for
///   first, then `30 days`, `7 days` and `12 months` behind it, each until it is held and fresh.
/// - **The period is picked just before reading.** `load` is handed `pick`, which it calls once
///   whatever it waits for first (an owner pass holding the store) has cleared. Only then is the
///   period chosen, and the page is stamped with the changes and the local day it was read at:
///   a change before the pick is in what it reads and is used up, one after it leaves that page
///   stale, owing it one more read.
/// - **Changes are counted at once, read when released.** `noteRecordsChanged` counts a write
///   the moment it is committed; `recordsChanged` lets the worker read for every change counted
///   so far. The window gathers a burst of writes between the two, so a burst is one read.
/// - **The page asked for first, then in turn.** The page asked for is read first while it is
///   not held, and its owed refresh goes first once; after that refresh every other page owed a
///   read goes before it again, in the order they were last tried, the one tried longest ago
///   first. The order counts attempts, not what a page holds, so a page that keeps failing or a
///   zone change that moves midnight cannot keep the other two from being read.
/// - **Fresh means read today** after the last released change: the day is compared for
///   equality, never ordered.
/// - **A held page swaps in at once,** without dimming. One not held yet dims the page on screen,
///   with the progress mark, until it lands. A period asked for that could not be read sets the
///   switch back; a page that could not be read keeps what it held, stale, and is not tried
///   again until the rows change again, the day turns, the window is focused or it is asked for.
/// - **Stale together.** New rows and a new local day make every held page stale; they stay on
///   screen and are read again quietly. A page already read on the new day is not stale again.
/// - **An account change** empties the screen and all three pages at once. **Closing** drops them
///   and the running read; nothing is kept on disk. A dropped read is cancelled and kept until it
///   has ended: the next read waits for it, so two never read at once. A late result never wins.
@MainActor
public final class HistoryPageViewModel: ObservableObject {

    /// Called by `load` just before it reads: the period to read now, or nil for none.
    public typealias Pick = @MainActor () -> HistoryPeriod?
    /// Reads the page of the period `pick` returns, or nothing when it returns nil.
    public typealias Load = (_ pick: @escaping Pick) async -> HistoryPage?

    /// The page on screen; nil before the first read lands and after an account change.
    @Published public private(set) var page: HistoryPage?
    /// The period the switch shows: the one asked for.
    @Published public private(set) var target: HistoryPeriod = .opening
    /// The worker is reading or about to.
    @Published public private(set) var isLoading = false

    /// The period of the page on screen.
    public var shown: HistoryPeriod? { page?.period }
    /// The page on screen is another period's than the one asked for: drawn dimmed, with the
    /// progress mark beside the switch, and not read as current.
    public var isDimmed: Bool { page != nil && shown != target }
    /// The page's content may be read by accessibility: not while it is another period's.
    public var contentIsAccessible: Bool { !isDimmed }
    /// What the progress mark beside the switch says, while it is shown.
    public var progressLabel: String? { isDimmed ? HistoryDisplay.pageLoadingText : nil }

    /// The pages held, by period, while the window is open.
    public private(set) var held: [HistoryPeriod: HistoryPage] = [:]
    /// Held pages to read again: read before a change that has been released, or on another day.
    public var stale: Set<HistoryPeriod> {
        Set(held.keys.filter { isStale($0) })
    }

    /// The order pages are read in behind the one asked for.
    static let behind: [HistoryPeriod] = [.thirtyDays, .sevenDays, .twelveMonths]

    private let load: Load
    /// The start of the local day now; a page read on another day is stale.
    private let today: () -> Date
    /// The window is open: only then is anything read or held.
    public private(set) var isOpen = false
    private var worker: Task<Void, Never>?
    /// The last worker dropped by a close or an account change, until it has ended.
    private var retiring: Task<Void, Never>?
    /// Raised at every account change and every close: a read begun under another value is
    /// dropped when it lands.
    private var generation = 0
    /// What the worker set out to read, before `pick`.
    private var attempting: HistoryPeriod?
    /// `pick` was called for the running read.
    private var picked = false
    /// What `pick` chose, and the stamp of the read: the read has begun.
    private var reading: (period: HistoryPeriod, stamp: Stamp)?

    /// The changes counted and the local day, at the moment a read was picked.
    private struct Stamp: Equatable {
        let change: Int
        let day: Date
    }
    /// Writes counted since the window was made: every committed write adds one, at once.
    private var changes = 0
    /// The changes the worker may read for: the window releases a gathered burst at once.
    private var released = 0
    /// The stamp of each held page's read.
    private var stamps: [HistoryPeriod: Stamp] = [:]
    /// The stamp of a read that gave nothing: not tried again while the stamp would be the same.
    private var failed: [HistoryPeriod: Stamp] = [:]
    /// Every read picked gets the next number: the order pages were last tried in.
    private var attempts = 0
    private var lastTried: [HistoryPeriod: Int] = [:]
    /// The last read picked was the page asked for, refreshing a page it held: the next turn goes
    /// to the others owed a read.
    private var refreshedTarget = false

    public init(load: @escaping Load,
                today: @escaping () -> Date = { Calendar.current.startOfDay(for: Date()) }) {
        self.load = load
        self.today = today
    }

    /// Preview and picture seam: a page already on screen, nothing read.
    public init(page: HistoryPage, load: @escaping Load = { _ in nil }) {
        self.load = load
        self.today = { Calendar.current.startOfDay(for: Date()) }
        self.page = page
        self.target = page.period
    }

    /// The window opened: the switch goes to `30 days` and the worker reads.
    public func open() {
        isOpen = true
        target = .opening
        if let ready = held[.opening] { page = ready }
        failed = [:]
        released = changes
        run()
    }

    /// The window became key: a new local day makes the pages stale, and a page that could not be
    /// read is tried again.
    public func focus() {
        guard isOpen else { return }
        failed = [:]
        released = changes
        run()
    }

    /// The reader picked a period. The switch moves now; a held page swaps in at once, another
    /// follows when it lands.
    public func select(_ period: HistoryPeriod) {
        guard period != target else { return }
        target = period
        refreshedTarget = false
        if let ready = held[period] { page = ready }
        failed[period] = nil
        run()
    }

    /// A write the page reads was committed (new local work, a new reading, owners assigned):
    /// counted now, read when `recordsChanged` releases it. A read picked after this includes it.
    public func noteRecordsChanged() {
        guard isOpen else { return }
        changes += 1
    }

    /// Every change counted so far is released: each held page read before one is read again,
    /// oldest first, and stays on screen meanwhile. A page read since the last one is not.
    public func releaseChanges() {
        guard isOpen else { return }
        released = changes
        run()
    }

    /// A write, counted and released at once.
    public func recordsChanged() {
        noteRecordsChanged()
        releaseChanges()
    }

    /// The local day may have turned (wake, midnight, a clock or zone change): a page read on
    /// another day is stale. A page already read on this day is not.
    public func checkDay() {
        run()
    }

    /// The window closed: the running read is dropped, and so are the pages.
    public func close() {
        isOpen = false
        stop()
        page = nil
        dropPages()
    }

    /// A tool's account or its owners changed: the screen and every held page empty now, and
    /// nothing read before comes back. An open window reads again, on the same period.
    public func accountChanged() {
        page = nil
        stop()
        dropPages()
        run()
    }

    // MARK: The worker

    /// The page wanted now. Of the pages owed a read (not held, or stale), the one asked for goes
    /// first while it is not held, and once for its refresh; otherwise the one tried longest ago,
    /// a page never tried first in the usual order. A page whose read just gave nothing waits for
    /// a released change, a new day, a focus or being asked for.
    private var wanted: HistoryPeriod? {
        let order = [target] + Self.behind.filter { $0 != target }
        let owed = order.filter { !waitsAfterFailing($0) && (held[$0] == nil || isStale($0)) }
        if owed.contains(target), held[target] == nil || !refreshedTarget { return target }
        return owed.min { a, b in
            let (ta, tb) = (lastTried[a] ?? -1, lastTried[b] ?? -1)
            if ta != tb { return ta < tb }
            return order.firstIndex(of: a)! < order.firstIndex(of: b)!
        }
    }

    /// The page's last read gave nothing, and no change released since and no new day.
    private func waitsAfterFailing(_ period: HistoryPeriod) -> Bool {
        guard let stamp = failed[period] else { return false }
        return stamp.change >= released && stamp.day == today()
    }

    /// Held, and read before a released change or on another local day.
    private func isStale(_ period: HistoryPeriod) -> Bool {
        guard let stamp = stamps[period] else { return false }
        return stamp.change < released || stamp.day != today()
    }

    private func dropPages() {
        held = [:]
        stamps = [:]
        failed = [:]
        lastTried = [:]
        refreshedTarget = false
    }

    private func stop() {
        generation += 1
        if let worker {
            worker.cancel()
            retiring = worker
        }
        worker = nil
        clearRead()
        isLoading = false
    }

    private func clearRead() {
        attempting = nil
        picked = false
        reading = nil
    }

    private func run() {
        guard isOpen, worker == nil, wanted != nil else { return }
        let generation = generation, previous = retiring
        isLoading = true
        worker = Task { [weak self] in
            // A dropped read still running ends first: never two reads at once.
            await previous?.value
            while !Task.isCancelled, let load = self?.nextRead(generation) {
                let result = await load { [weak self] in self?.pick(generation) }
                if Task.isCancelled { break }
                self?.landed(result, generation: generation)
            }
            self?.ended(generation)
        }
    }

    /// The loader for the next read, or nil when nothing is wanted or the worker is outdated.
    private func nextRead(_ generation: Int) -> Load? {
        guard generation == self.generation, isOpen, let period = wanted else { return nil }
        attempting = period
        return load
    }

    /// Just before reading: the period wanted now. The changes so far are in what it reads.
    private func pick(_ generation: Int) -> HistoryPeriod? {
        guard generation == self.generation, isOpen, !Task.isCancelled else { return nil }
        picked = true
        guard let period = wanted else { return nil }
        reading = (period, Stamp(change: changes, day: today()))
        lastTried[period] = attempts
        attempts += 1
        refreshedTarget = period == target && held[period] != nil
        return period
    }

    private func landed(_ result: HistoryPage?, generation: Int) {
        // A read from before a close or an account change: its state was already reset.
        guard generation == self.generation else { return }
        defer { clearRead() }
        // Nothing picked: nothing was wanted by the time the read could start.
        guard let period = reading?.period ?? (picked ? nil : attempting) else { return }
        if let result, result.period == period, let stamp = reading?.stamp {
            held[period] = result
            stamps[period] = stamp
            failed[period] = nil
            if period == target { page = result }
        } else {
            // Nothing read: what the page held stays, with its own stamp, so it is still stale.
            // Not tried again until the stamp would differ, a focus or it is asked for.
            failed[period] = reading?.stamp ?? Stamp(change: changes, day: today())
            if period == target, let shown, shown != target { target = shown }
        }
    }

    private func ended(_ generation: Int) {
        guard generation == self.generation else { return }
        worker = nil
        isLoading = false
        // Something became wanted as the last read landed.
        run()
    }
}
