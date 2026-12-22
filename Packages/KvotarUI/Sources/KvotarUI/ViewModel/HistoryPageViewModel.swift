import Foundation
import KvotarCore

/// The History page's state (docs/spec/history-v2.md, "The page" and "The period"): the page on
/// screen, the period asked for, and when to load. The page comes finished from `load`, so this
/// holds no facts and formats nothing.
///
/// - Every ordinary open starts on `30 days` (`prepareForOpen`); a focus keeps the period.
/// - One load at a time. A reload asked while a load of the same period and the same account is
///   running, with no data change signalled, is absorbed. A data change (`reloadAfterChange`) or
///   another period queues exactly one load after the one running.
/// - A load never blanks the page. The page and the period it shows are committed together when
///   the load lands. A result for a period no longer asked for is dropped.
/// - The switch moves at once. While the page on screen is another period's, it is drawn dimmed
///   (`isDimmed`) with a small progress mark beside the switch; a period that could not be read
///   sets the switch back.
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

    private let load: (HistoryPeriod) async -> HistoryPage?
    private var running: Task<Void, Never>?
    private var runningPeriod: HistoryPeriod?
    private var runningEpoch = 0
    /// Raised at every account change: a load begun under another value is dropped.
    private var accountEpoch = 0
    /// One more load is owed after the running one: the rows changed, another period was asked
    /// for, or an open window's account changed. A closed window owes none.
    private var followUp = false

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

    /// An open or a focus. Absorbed by a running load of the same period under the same account;
    /// otherwise one load, now or after the running one.
    public func reload() {
        guard running != nil else { return start() }
        if runningPeriod == target, runningEpoch == accountEpoch { return }
        followUp = true
    }

    /// The rows changed: one more load, after the running one if any, keeping the period and the
    /// page until it lands.
    public func reloadAfterChange() {
        if running != nil { followUp = true } else { start() }
    }

    /// The reader picked a period. The switch moves now; the page follows when it lands. Back to
    /// the period on screen, nothing is read, and a running load of another period is dropped
    /// when it lands.
    public func select(_ period: HistoryPeriod) {
        guard period != target else { return }
        target = period
        guard shown != period else { return }
        if running == nil { start() } else { followUp = true }
    }

    /// A tool's account changed: the page goes now and nothing read before comes back. `reload`
    /// is true for an open window, which loads again on the same period; a closed one forgets any
    /// queued load and loads at its next open.
    public func accountChanged(reload: Bool) {
        accountEpoch += 1
        page = nil
        running?.cancel()
        if reload {
            if running != nil { followUp = true } else { start() }
        } else {
            followUp = false
        }
    }

    // MARK: Loading

    private func start() {
        let period = target, epoch = accountEpoch
        runningPeriod = period
        runningEpoch = epoch
        followUp = false
        isLoading = true
        running = Task { [weak self, load] in
            let result = await load(period)
            self?.landed(result, period: period, epoch: epoch)
        }
    }

    private func landed(_ result: HistoryPage?, period: HistoryPeriod, epoch: Int) {
        running = nil
        runningPeriod = nil
        isLoading = false
        if epoch == accountEpoch, period == target {
            if let result {
                page = result
            } else if let shown {
                // The period could not be read: the switch goes back to the page on screen.
                target = shown
            }
        }
        if followUp { start() }
    }
}
