import Foundation
import KvotarCore

/// The History page's state (docs/spec/history-v2.md, "The page" and "The period"): the page on
/// screen, the period asked for, and when to load. The page comes finished from `load`, so this
/// holds no facts and formats nothing.
///
/// - Every ordinary open starts on `30 days` (`prepareForOpen`); a focus keeps the period.
/// - One load at a time. A reload asked while a load of the period asked for runs is answered by
///   that load. Rows that changed while a load read (`reloadAfterChange`) owe exactly one more
///   load; a load still waiting to read will read them anyway.
///   A period asked for while another loads is read when that load lands, if it is still asked
///   for and not already on screen: a choice taken back reads nothing.
/// - A load never blanks the page. The page and the period it shows are committed together when
///   the load lands. A result for a period no longer asked for is dropped.
/// - The switch moves at once. While the page on screen is another period's, it is drawn dimmed
///   (`isDimmed`), hidden from accessibility, with a small progress mark beside the switch; a
///   period that could not be read sets the switch back.
/// - Closing the window drops the running load and anything owed; the page stays for the next
///   open, which loads `30 days`. A dropped load is cancelled and kept until it has ended: the
///   next load waits for it, so two never read at once.
/// - An account change empties the page at once, open window or not, and drops what was read
///   before it. Only an open window loads again; a closed one loads at its next open.
@MainActor
public final class HistoryPageViewModel: ObservableObject {

    /// The page on screen; nil before the first load lands and after an account change.
    @Published public private(set) var page: HistoryPage?
    /// The period the switch shows: the one asked for.
    @Published public private(set) var target: HistoryPeriod = .opening
    /// A load is running.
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

    private let load: (HistoryPeriod) async -> HistoryPage?
    private var running: Task<Void, Never>?
    private var runningPeriod: HistoryPeriod?
    /// The running load has begun to read: before that, a change to the rows is read anyway.
    private var reading = false
    /// The last load dropped by a close or an account change, until it has ended.
    private var retiring: Task<Void, Never>?
    /// Raised at every account change and every close: a load begun under another value is
    /// dropped when it lands.
    private var generation = 0
    /// The rows changed while a load read: one more load of the period asked for is owed.
    private var refreshOwed = false
    /// The rows changed before the running load began to read: that load reads them, so only a
    /// load of another period than the one asked for leaves a refresh owed.
    private var changedBeforeRead = false

    public init(load: @escaping (HistoryPeriod) async -> HistoryPage?) {
        self.load = load
    }

    /// Preview and picture seam: a page already on screen.
    public init(page: HistoryPage, load: @escaping (HistoryPeriod) async -> HistoryPage? = { _ in nil }) {
        self.load = load
        self.page = page
        self.target = page.period
    }

    /// An ordinary open: the switch goes to `30 days`. The page on screen, if another period's,
    /// stays dimmed until that one lands. The caller then calls `reload`.
    public func prepareForOpen() {
        target = .opening
    }

    /// An open or a focus: one load, unless a load of the period asked for runs and answers it.
    /// A load of another period running: one load of the period asked for is owed after it.
    public func reload() {
        guard running != nil else { return start() }
        if runningPeriod != target { refreshOwed = true }
    }

    /// The rows changed: one more load, after the running one if any, keeping the period and the
    /// page until it lands.
    public func reloadAfterChange() {
        guard running != nil else { return start() }
        if reading { refreshOwed = true } else { changedBeforeRead = true }
    }

    /// The reader picked a period. The switch moves now; the page follows when it lands. Back to
    /// the period on screen, nothing is read, and a running load of another period is dropped
    /// when it lands.
    public func select(_ period: HistoryPeriod) {
        guard period != target else { return }
        target = period
        if running == nil, shown != period { start() }
    }

    /// The window closed: the running load is cancelled and dropped, nothing owed is read. The
    /// page stays; the next open loads.
    public func close() {
        stop()
    }

    /// A tool's account changed: the page goes now and nothing read before comes back. `reload`
    /// is true for an open window, which loads again on the same period; a closed one loads at
    /// its next open.
    public func accountChanged(reload: Bool) {
        page = nil
        stop()
        if reload { start() }
    }

    // MARK: Loading

    private func stop() {
        generation += 1
        if let running {
            running.cancel()
            retiring = running
        }
        running = nil
        reading = false
        runningPeriod = nil
        refreshOwed = false
        changedBeforeRead = false
        isLoading = false
    }

    private func start() {
        let period = target, generation = generation, previous = retiring
        runningPeriod = period
        refreshOwed = false
        changedBeforeRead = false
        reading = false
        isLoading = true
        running = Task { [weak self, load] in
            // A dropped load still reading ends first: never two reads at once.
            await previous?.value
            guard !Task.isCancelled, let model = self, generation == model.generation else { return }
            model.reading = true
            let result = await load(period)
            self?.landed(result, period: period, generation: generation)
        }
    }

    private func landed(_ result: HistoryPage?, period: HistoryPeriod, generation: Int) {
        // A load from before a close or an account change: its state was already reset.
        guard generation == self.generation else { return }
        running = nil
        runningPeriod = nil
        reading = false
        isLoading = false
        if period == target {
            if let result {
                page = result
            } else if let shown {
                // The period could not be read: the switch goes back to the page on screen.
                target = shown
            }
        }
        // Owed: the rows changed while it read, or before it read and it was another period's,
        // or another period is asked for and not on screen.
        if refreshOwed || (changedBeforeRead && target != period) || (target != period && target != shown) {
            start()
        }
    }
}
