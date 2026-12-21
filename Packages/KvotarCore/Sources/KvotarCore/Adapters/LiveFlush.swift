import Foundation

/// The one rule both local adapters use to keep old lines read live from raising a signal
/// ([local usage](docs/spec/local-usage.md#the-live-watcher), meaningful-change signal).
///
/// The live watcher reads a file it finds after launch from its start, and a file that shrank
/// from its start again. Resuming a compressed Codex session writes the whole old log back as a
/// plain file; resuming or forking a Claude session copies earlier lines into a new file. Those
/// old lines pass through the live path. Their requests are delivered and stored as always (the
/// store drops what it already holds, and each line keeps its own time). Only the signals are
/// judged here: a line whose own time is more than 15 minutes before the flush is history, and
/// history feeds no burn tier, no first-seen bucket and no limit observation, as the launch
/// backfill already does with old lines.
///
/// A line with no parsable time carries the read time (both parsers do that), so it is never
/// history; nor is a line dated in the future. The 15 minutes is the window the worktree rule
/// already uses for a live request (`WorktreeRootCache.liveWindow`). The two rules differ on
/// purpose at the edges: there a line with no time or a future time is never live, here it is
/// never history.
public struct LiveFlush: Sendable {
    /// How old a line's own time may be, at the flush, and still count as written now.
    public static let window: TimeInterval = WorktreeRootCache.liveWindow

    /// True when `t` is more than `window` before `now`. Nil and future times are not history.
    public static func isHistory(_ t: Date?, now: Date) -> Bool {
        guard let t else { return false }
        return now.timeIntervalSince(t) > window
    }

    /// The requests of the flush that are not history.
    public let liveEvents: [TokenEvent]
    /// The limit observations of the flush that are not history.
    public let liveObservations: [Quota429Observation]
    /// The token total for the burn tier, or nil when the tracker must not be touched: the flush
    /// held history and nothing live. Recording zero then could expire an earlier burst and
    /// report a crossing that no current work caused. A flush with nothing in it at all (a
    /// write with no usage and no limit line) still records zero, as before.
    public let burnTokens: Int?

    /// Folds one flush, judged with one `now`. Requests are judged by `recordedAt`, limit
    /// observations by `observedAt`; both are the line's own time when it parses, else the read
    /// time.
    public init(events: [TokenEvent], observations: [Quota429Observation], now: Date) {
        liveEvents = events.filter { !Self.isHistory($0.recordedAt, now: now) }
        liveObservations = observations.filter { !Self.isHistory($0.observedAt, now: now) }
        let sawHistory = liveEvents.count < events.count
            || liveObservations.count < observations.count
        if sawHistory && liveEvents.isEmpty && liveObservations.isEmpty {
            burnTokens = nil
        } else {
            burnTokens = liveEvents.reduce(0) { $0 + $1.inputTokens + $1.outputTokens }
        }
    }
}
