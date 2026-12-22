import Foundation

/// The History record types the page and the plan check share (STEP_109): a recorded stop cut to
/// a range (`LimitBlock`) and a dated change to the account or its windows (`AccountChange`).
/// Raw, formatting-free values; the UI package turns them into rows.
public enum HistoryReport {

    /// One recorded quota block (REV-73 / D-80 — STEP_120): when it began, the limit that
    /// blocked, and how long access stayed closed. A block is **not one kind of event** — on the dogfood
    /// corpus two Claude blocks fired six and seven minutes before their window reset while two
    /// cost three and a half and nearly three hours — so the row prints the clock and the cost
    /// rather than one identical tick each.
    ///
    /// A block is one stop of the stop record, worked out by `StopReader` from the account's runs,
    /// with its closings inside the slice it was cut to (docs/spec/stops-and-plan-check.md). Old
    /// `over_quota` notification rows are no longer read as blocks.
    public struct LimitBlock: Sendable, Equatable {

        /// One stretch of closed access inside a recorded stop.
        public struct Closing: Sendable, Equatable {
            /// The first reading of closed access.
            public let startAt: Date
            /// No reading showed access open in the 10 minutes before it.
            public let alreadyUnderWay: Bool
            /// The limit the row names (`StopReader.Closing.named`); nil when the reading held none.
            public let limit: StopReader.Limit?
            /// No limit was at 100 %: the closing is known only from a flag or a goal, and
            /// `limit` is the reader's fallback name (`StopReader.Closing.namedFromSignal`).
            public let namedFromSignal: Bool
            public let length: StopReader.Length

            public init(startAt: Date, alreadyUnderWay: Bool, limit: StopReader.Limit?,
                        namedFromSignal: Bool = false, length: StopReader.Length) {
                self.startAt = startAt
                self.alreadyUnderWay = alreadyUnderWay
                self.limit = limit
                self.namedFromSignal = namedFromSignal
                self.length = length
            }
        }

        /// The row's instant: its first closing in the slice, or, when access never closed, the
        /// stop's first blocked reading.
        public let firedAt: Date
        /// The width of the window the row names: the named limit's width (a secondary with none
        /// is seven days), nil for the monthly limit and for a primary that came with none.
        public let windowSeconds: Int?
        /// The stop's closings inside the slice, oldest first. Empty when access never closed
        /// there.
        public let closings: [Closing]
        /// The stop's first blocked reading.
        public let stopStartedAt: Date
        /// The limit the stop names: its first closing's here, or, where access never closed, the
        /// limit spent in its first reading.
        public let limit: StopReader.Limit?
        /// A stop known only from a flag or a goal: no limit was at 100 % in any of its closings
        /// here (or, where access never closed, in its first reading). Its `limit` is only a name
        /// for the row; nothing says that limit was reached.
        public let limitFromSignal: Bool

        /// One stop of the stop record, cut to a slice: `closings` are those that start inside it.
        /// `limitWhenOpen` is the limit spent in the stop's first reading, named only when no
        /// closing is in the slice; `openFromSignal` says it is only a fallback name.
        public init(stopStartedAt: Date, closings: [Closing], limitWhenOpen: StopReader.Limit?,
                    openFromSignal: Bool = false, creditsRose: Bool = false) {
            self.creditsRose = creditsRose
            self.closings = closings
            self.stopStartedAt = stopStartedAt
            self.firedAt = closings.first?.startAt ?? stopStartedAt
            self.limit = closings.isEmpty ? limitWhenOpen : closings[0].limit
            self.windowSeconds = limit?.effectiveSeconds
            self.limitFromSignal = closings.isEmpty
                ? openFromSignal : closings.allSatisfy(\.namedFromSignal)
        }

        /// A stop whose access never closed in the slice: the limit was spent and work
        /// went on, paid for by usage credits. It is listed, and counted nowhere.
        public var continuedOnCredits: Bool { closings.isEmpty }
        /// Credit spending rose while it held (ruling 29 d): only then is work said to have gone
        /// on with credits; otherwise credits were only available.
        public private(set) var creditsRose = false

        /// Counted as a block: a stop with a closing in the slice.
        public var isCounted: Bool { !continuedOnCredits }

        /// The row names the monthly limit (also as a fallback name: see `limitReached`).
        public var isMonthly: Bool { limit?.slot == "monthly" }

        /// A limit was seen at 100 %: unless the stop is known only from a flag or a goal.
        public var limitReached: Bool { !limitFromSignal }

        /// The row's closing began before Kvotar saw access open.
        public var alreadyUnderWay: Bool { closings.first?.alreadyUnderWay ?? false }

        /// The time access was closed in the slice, when every closing there has a known length.
        /// Nil on a stop with no closing, and wherever one length is not known.
        public var closedSeconds: Int? {
            guard !closings.isEmpty else { return nil }
            var total = 0
            for closing in closings {
                guard case .known(let seconds) = closing.length else { return nil }
                total += seconds
            }
            return total
        }

        /// Access is still closed: the slice's last closing is the stop's and has not ended.
        public var isStillClosed: Bool { closings.last?.length == .stillClosed }

        /// The latest instant the row stands for: its last closing in the slice, else `firedAt`.
        public var lastAt: Date { closings.last?.startAt ?? firedAt }

        /// The block cut to `[start, end)`: it keeps only the closings that start there, and a stop
        /// with none in the slice is left out unless it had none at all and began there. Nil when
        /// nothing is left.
        public func sliced(from start: Date, until end: Date) -> LimitBlock? {
            let inside = { (date: Date) in date >= start && date < end }
            if closings.isEmpty { return inside(stopStartedAt) ? self : nil }
            let kept = closings.filter { inside($0.startAt) }
            guard !kept.isEmpty else { return nil }
            return LimitBlock(stopStartedAt: stopStartedAt, closings: kept, limitWhenOpen: nil)
        }
    }

    /// One recorded change to the account or to its windows (REV-73 §4.2 / D-81 — STEP_121): a
    /// plan change, or one of the four observable window facts. **One list, not two**, because the
    /// *What changed* rows interleave them by date and the day strip marks a day on either.
    ///
    /// Values are raw as stored (`go` → `plus`; widths in seconds) — this is a `discontinuity_events`
    /// row, typed at read by its owning component, and every word the reader sees is the display
    /// package's. Plan rows arrive already collapsed by `PlanChangeStability.settled`.
    public struct AccountChange: Sendable, Equatable {
        public enum Kind: String, Sendable, CaseIterable {
            case planChanged = "plan_changed"
            case accountRebound = "account_rebound"
            /// The tool is signed in to another account (decision record 0006). `oldValue` and
            /// `newValue` are account keys, never shown; `email` and `planType` name the account
            /// arrived at.
            case accountSwitched = "account_switched"
            case windowAdded = "window_added"
            case windowRemoved = "window_removed"
            case windowWidthChanged = "window_width_changed"
            case earlyReset = "early_reset"
        }

        public let at: Date
        public let kind: Kind
        /// `"five_hour"` / `"weekly"` / … as stored; nil on the account-scoped kinds and wherever
        /// the detector could not name a width (D-58's load-bearing "say nothing").
        public let windowType: String?
        public let oldValue: String?
        public let newValue: String?
        /// On `accountSwitched` only: the email and the raw plan of the account arrived at, each
        /// nil when it is not known. Always the new account's own, never the previous one's.
        public let email: String?
        public let planType: String?

        public init(at: Date, kind: Kind, windowType: String? = nil,
                    oldValue: String? = nil, newValue: String? = nil,
                    email: String? = nil, planType: String? = nil) {
            self.at = at
            self.kind = kind
            self.windowType = windowType
            self.oldValue = oldValue
            self.newValue = newValue
            self.email = email
            self.planType = planType
        }
    }

    /// Thirty days back from now: the stop-record tests and the opt-in live diagnostics read this
    /// far. No screen reads it: the History page's periods are `HistoryPeriod`'s, and Plan Check's
    /// is `PlanCheckRules.periodDays`.
    public static let periodDays = 30
}
