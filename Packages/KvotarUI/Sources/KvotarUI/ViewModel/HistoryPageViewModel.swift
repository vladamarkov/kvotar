import Foundation
import KvotarCore

/// The History page's state (docs/spec/history-v2.md, "The page" and "The period"): the page on
/// screen, the period asked for, and the three pages held in memory while the window is open.
/// The pages come finished from `load`, so this holds no facts and formats nothing.
///
/// - **One worker** reads one page at a time, always the one wanted now: the period asked for
///   first, then `30 days`, `7 days` and `12 months` behind it, each until it is held and fresh.
/// - **The period is picked just before reading.** `load` is handed `pick`, which it calls once
///   whatever it waits for first (an owner pass holding the store) has cleared. Only then is the
///   period chosen: a change to the rows before that is read anyway, a change after it leaves
///   that page stale, owing it one more read.
/// - **A held page swaps in at once,** without dimming. One not held yet dims the page on screen,
///   with the progress mark, until it lands. A period asked for that could not be read sets the
///   switch back; a page that could not be read is not tried again until the rows change, the
///   window is focused or it is asked for.
/// - **Stale together.** New rows (`recordsChanged`) and a new local day make every held page
///   stale; they stay on screen and are read again quietly, the one asked for first.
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
    /// Held pages to read again.
    public private(set) var stale: Set<HistoryPeriod> = []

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
    /// What `pick` chose: the read has begun.
    private var reading: HistoryPeriod?
    /// The rows changed after the read began: its page lands stale.
    private var changedWhileReading = false
    /// Pages whose read gave nothing.
    private var failed: Set<HistoryPeriod> = []
    /// The local day each held page was read on.
    private var readOn: [HistoryPeriod: Date] = [:]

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
        failed = []
        checkDay()
        run()
    }

    /// The window became key: a new local day makes the pages stale, and a page that could not be
    /// read is tried again.
    public func focus() {
        guard isOpen else { return }
        failed = []
        checkDay()
        run()
    }

    /// The reader picked a period. The switch moves now; a held page swaps in at once, another
    /// follows when it lands.
    public func select(_ period: HistoryPeriod) {
        guard period != target else { return }
        target = period
        if let ready = held[period] { page = ready }
        failed.remove(period)
        run()
    }

    /// The rows changed (new local work, a new reading, owners assigned): every held page is
    /// read again, the one asked for first, and stays on screen meanwhile.
    public func recordsChanged() {
        guard isOpen else { return }
        markAllStale()
        run()
    }

    /// The local day may have turned (wake, midnight, a clock or zone change): if it has, every
    /// held page is stale.
    public func checkDay() {
        let day = today()
        if readOn.values.contains(where: { $0 != day }) { markAllStale() }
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

    /// The page wanted now: the one asked for, then the rest in order, each while not held or
    /// stale, and not failed.
    private var wanted: HistoryPeriod? {
        ([target] + Self.behind).first { (held[$0] == nil || stale.contains($0)) && !failed.contains($0) }
    }

    private func markAllStale() {
        stale = Set(held.keys)
        if reading != nil { changedWhileReading = true }
        failed = []
    }

    private func dropPages() {
        held = [:]
        stale = []
        failed = []
        readOn = [:]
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
        changedWhileReading = false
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
        reading = period
        stale.remove(period)
        changedWhileReading = false
        readOn[period] = today()
        return period
    }

    private func landed(_ result: HistoryPage?, generation: Int) {
        // A read from before a close or an account change: its state was already reset.
        guard generation == self.generation else { return }
        defer { clearRead() }
        // Nothing picked: nothing was wanted by the time the read could start.
        guard let period = reading ?? (picked ? nil : attempting) else { return }
        if let result, result.period == period {
            held[period] = result
            failed.remove(period)
            if changedWhileReading { stale.insert(period) }
            if period == target { page = result }
        } else {
            // Nothing read: not tried again until the rows change, a focus or it is asked for.
            failed.insert(period)
            if held[period] == nil { readOn[period] = nil }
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
