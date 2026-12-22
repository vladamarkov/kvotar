import Foundation
import KvotarCore

/// The History page's display model: `HistoryDisplay.page` in `HistoryDisplay+Page.swift`, with
/// `+PageLimits` and `+PageWork`, builds every string the window prints. Pure static mapping, no
/// I/O, `now` and `calendar` injected.
///
/// This file keeps the change fold and the window names the popover's change line reads
/// (`DeltaLine.windowFactTokens`); the old History modes that first printed them are gone.
public enum HistoryDisplay {

    /// The row for tokens whose working directory was not a project — never recorded, or a temp /
    /// home directory (`ProjectGrouping.isNonProject`). Their tokens are real; the label just
    /// declines to call `/private/tmp` a project.
    public static let noProjectLabel = "(no project)"

    /// One row of *What changed*: a stored change as it is, or the one shape this surface builds
    /// out of two — a provider restructuring its windows in a single poll. The detector records
    /// that as a `window_width_changed` on the primary slot **and** a `window_added` on the
    /// secondary, at the same instant; read one at a time they contradict each other (*weekly
    /// window now 5 hours* beside *weekly window added*, the 2026-08-25 Codex change). The fold is
    /// display-only: nothing is stored differently and the day strip counts the folded entry.
    enum ChangeEntry: Equatable {
        case single(HistoryReport.AccountChange)
        /// `before` / `after` are the widths in seconds of every window the provider carried, in
        /// slot order, as far as the two rows say — `nil` where a row carried no usable width.
        case restructured(at: Date, before: [Int?], after: [Int?])

        var at: Date {
            switch self {
            case .single(let c): return c.at
            case .restructured(let at, _, _): return at
            }
        }
    }

    /// The stored changes, with each same-instant width-change + window-added pair folded into
    /// one `.restructured` entry. Order is whatever the input's is.
    static func changeEntries(_ changes: [HistoryReport.AccountChange]) -> [ChangeEntry] {
        // Pair first, emit second: the store returns the two rows in id order, and the detector
        // appends the secondary's `window_added` before the primary's `window_width_changed`, so
        // whichever comes first has to be able to find the other.
        var partner: [Int: Int] = [:]   // width-change index → window-added index
        var taken = Set<Int>()
        for (i, change) in changes.enumerated() where change.kind == .windowWidthChanged {
            if let j = changes.indices.first(where: { j in
                !taken.contains(j) && changes[j].kind == .windowAdded && changes[j].at == change.at
            }) {
                partner[i] = j
                taken.insert(j)
            }
        }
        var folded: [ChangeEntry] = []
        for (i, change) in changes.enumerated() where !taken.contains(i) {
            if let j = partner[i] {
                folded.append(.restructured(
                    at: change.at,
                    before: [change.oldValue.flatMap(Int.init)],
                    after: [change.newValue.flatMap(Int.init),
                            changes[j].newValue.flatMap(Int.init)]))
            } else {
                folded.append(.single(change))
            }
        }
        return folded
    }

    /// `weekly window`, or just `window` when the row could not name a width (D-58's load-bearing
    /// "say nothing" — a guessed grain would be a claim).
    static func windowNoun(_ grain: String?) -> String {
        grain.map { "\($0) window" } ?? "window"
    }

    /// A stored width (`"604800"`) as the grain the app already calls it — `weekly`, `5-hour`,
    /// `5-day`. Lower case: these sit mid-sentence.
    static func widthName(_ seconds: String?) -> String? {
        DisplayFormatter.windowGrain(seconds: seconds.flatMap(Int.init)).map { $0.lowercased() }
    }

    /// `5-hour + weekly` — the windows a provider carries, in slot order. An unnamed one reads as
    /// `window`, so the count of windows is never lost even where a width is.
    static func widthList(_ widths: [Int?]) -> String {
        widths.map { DisplayFormatter.windowGrain(seconds: $0)?.lowercased() ?? "window" }
            .joined(separator: " + ")
    }

    /// The stored `window_type` in the reader's vocabulary. `DisplayFormatter.windowGrain` is the
    /// width-based one; this is the fallback for a row that carries a name and no usable width.
    static func grainName(_ windowType: String?) -> String? {
        guard let windowType else { return nil }
        switch windowType {
        case "five_hour": return "5-hour"
        case "weekly": return "weekly"
        case "monthly": return "monthly"
        default: return windowType.replacingOccurrences(of: "_", with: "-")
        }
    }
}
