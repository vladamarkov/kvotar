import Foundation

/// The one test of whether a fresh reading is blocked, shared by the state engine (ranks 2 and 3)
/// and the record of runs (docs/spec/stops-and-plan-check.md). Before it was shared, the state was
/// the only reader; the record needs the same answer for every fresh reading, also while the
/// displayed state still holds Over quota for its calm polls, so the test is a pure function of the
/// reading rather than of the state.
public enum StopObservation {

    /// Which hard block a reading shows, in the state engine's order: Spend control before Over
    /// quota.
    public enum HardBlock: String, Sendable, Equatable {
        case spendControl = "spend_control"
        case overQuota = "over_quota"
    }

    /// The block a reading shows, read from a snapshot **already through
    /// `degradingExpiredWindows(now:)`**: a limit whose reset has passed is not spent, also when the
    /// provider still sends 100. A model's own limit never decides it.
    ///
    /// - Spend control: the provider's spend-control flag, or a monthly limit at or past its cap.
    /// - Over quota: the primary or the secondary window at 100 % or more, or the block flag.
    public static func hardBlock(degraded snapshot: QuotaSnapshot) -> HardBlock? {
        if snapshot.spendControlReached == true || snapshot.monthlyReached { return .spendControl }
        if let primary = snapshot.primaryUsedPct, primary >= StateEngine.overQuotaUtil {
            return .overQuota
        }
        if let secondary = snapshot.secondaryUsedPct, secondary >= StateEngine.overQuotaUtil {
            return .overQuota
        }
        if snapshot.rateLimitReached == true { return .overQuota }
        return nil
    }

    /// The block a reading shows at `now`, the poll's own instant.
    public static func hardBlock(of snapshot: QuotaSnapshot, at now: Date) -> HardBlock? {
        hardBlock(degraded: snapshot.degradingExpiredWindows(now: now))
    }
}
