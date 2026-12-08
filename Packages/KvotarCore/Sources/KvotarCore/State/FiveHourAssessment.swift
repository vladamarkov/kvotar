import Foundation

/// How the **short** primary window — Claude's five-hour window, a Codex five-hour window under
/// a weekly — is doing against its own reset: its percentage, its reset, and whether the current
/// burn runs it out first (owner ruling 2026-12-08).
///
/// One assessment, two readers: the popover's `5-hour` row (its colour, while the weekly leads
/// the popover) and the weekly notification's "Your 5-hour window is fine" clause. They used to
/// decide separately — the row by a fixed threshold, the notification by "under 90 % used" — and
/// could tell a reader at 70 % used with a ten-minute runway that the window was fine.
public struct FiveHourAssessment: Sendable, Equatable {

    /// What the short window's own clocks say about the time to its reset.
    public enum Outlook: Sendable, Equatable {
        /// The burn runs the window out before it resets (`exhaustionRunwayMinutes`' arm: a
        /// positive runway, a future reset, the runway shorter, and the pace clock firing).
        case runsOutFirst
        /// Measured evidence that the reset arrives first: a runway at least as long as the time
        /// to the reset, or a measured zero burn.
        case resetComesFirst
        /// Neither can be said: no burn measured yet, no reset, or a runway shorter than the
        /// reset that the pace clock does not confirm.
        case unknown
    }

    public let usedPct: Double
    public let resetsAt: Date?
    /// The runway, when the window runs out first.
    public let runwayMinutes: Double?
    public let outlook: Outlook

    public init(usedPct: Double, resetsAt: Date?, runwayMinutes: Double?, outlook: Outlook) {
        self.usedPct = usedPct
        self.resetsAt = resetsAt
        self.runwayMinutes = runwayMinutes
        self.outlook = outlook
    }

    /// True only on measured evidence that the window is fine until its reset: room left and
    /// the reset coming first.
    public var isFine: Bool { usedPct < 100 && outlook == .resetComesFirst }

    /// The assessment of `snapshot`'s primary window, or `nil` when there is no short window to
    /// assess: no reading, or a primary a day or wider (a weekly-only plan's weekly, the 30-day
    /// low-allowance window), which is not a five-hour window at all.
    public static func assess(snapshot: QuotaSnapshot?, forecast: Forecast?,
                              now: Date) -> FiveHourAssessment? {
        guard let snapshot, let used = snapshot.primaryUsedPct,
              snapshot.primaryWindowLength < 86_400 else { return nil }
        let reset = snapshot.primaryResetsAt
        if used >= 100 {
            return FiveHourAssessment(usedPct: used, resetsAt: reset, runwayMinutes: nil,
                                      outlook: .unknown)
        }
        if let runway = snapshot.exhaustionBeforeReset(forecast: forecast, now: now) {
            return FiveHourAssessment(usedPct: used, resetsAt: reset, runwayMinutes: runway,
                                      outlook: .runsOutFirst)
        }
        let outlook: Outlook
        if let reset, reset > now, let forecast {
            let minutesToReset = reset.timeIntervalSince(now) / 60
            if let runway = forecast.runwayMinutes, runway >= minutesToReset {
                outlook = .resetComesFirst
            } else if forecast.burnRatePerMin == 0 {
                outlook = .resetComesFirst
            } else {
                outlook = .unknown
            }
        } else {
            outlook = .unknown
        }
        return FiveHourAssessment(usedPct: used, resetsAt: reset, runwayMinutes: nil,
                                  outlook: outlook)
    }
}

extension QuotaSnapshot {
    /// **The exhaustion arm, once** (D-113's decision, moved into Core so the state's five-hour
    /// assessment and the display's verdict and `◔` slot read one derivation): the runway when
    /// the primary window runs out before its reset — a positive runway, a future reset, the
    /// runway shorter than the time to it, and the §11.3 pace clock firing. `nil` otherwise.
    public func exhaustionBeforeReset(forecast: Forecast?, now: Date) -> Double? {
        guard let runway = forecast?.runwayMinutes, runway > 0,
              let minutesToReset = primaryResetsAt.map({ $0.timeIntervalSince(now) / 60 }),
              minutesToReset > 0, runway < minutesToReset,
              paceExceeded(now: now) == true else { return nil }
        return runway
    }
}
