import Foundation

/// The popover's recommendation in the plan row (docs/spec/plan-check-v2.md, "The popover row";
/// ruling 29 c). Pure: one result and the time, nothing else.
public enum PlanCheckLine {

    /// Whether the plan row carries the recommendation: for every account, a Keep too, once the
    /// account's first own reading is at least 24 hours old, and not while `Not now` sets it
    /// aside, under any answer, Never included (`hidden` names Not now first; the saved state is
    /// read too). There is no close mark: one stored before ruling 29 c hides nothing.
    public static func visible(_ result: PlanCheckResult, now: Date) -> Bool {
        guard result.hidden != .notNow, result.state.heldNotNow == nil else { return false }
        let at = Int(now.timeIntervalSince1970)
        guard let first = result.plan.firstOwnReading,
              at - first >= PlanCheckRules.settleSeconds else { return false }
        return true
    }
}
