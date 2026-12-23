import Foundation

/// The popover's recommendation in the plan row (docs/spec/plan-check-v2.md, "The popover row";
/// ruling 29 c). Pure: one result and the time, nothing else.
public enum PlanCheckLine {

    /// Whether the plan row carries the recommendation: for every account, a Keep too, once the
    /// account's first own reading is at least 24 hours old, under any answer, Never included.
    /// Nothing hides it: neither a close mark stored before ruling 29 c nor a `Not now` stored
    /// before "Hide this suggestion" was removed.
    public static func visible(_ result: PlanCheckResult, now: Date) -> Bool {
        let at = Int(now.timeIntervalSince1970)
        guard let first = result.plan.firstOwnReading,
              at - first >= PlanCheckRules.settleSeconds else { return false }
        return true
    }
}
