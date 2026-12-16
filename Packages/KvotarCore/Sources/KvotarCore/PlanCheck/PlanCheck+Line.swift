import Foundation

/// The popover line (docs/spec/stops-and-plan-check.md, "The popover line"). Pure: one result and
/// the time, nothing else.
public enum PlanCheckLine {

    /// Whether the line shows: there is a suggestion that is not set aside, the account's first
    /// own reading is at least 24 hours old, and the line isn't closed. A close mark ends with a
    /// later stop or after seven days (`PlanCheckState.endingSetAsides`); one dated after `now`,
    /// by a clock set back, hides nothing. An early look gives no suggestion, so no line.
    public static func visible(_ result: PlanCheckResult, now: Date) -> Bool {
        switch result.action {
        case .compare, .request: break
        case .none: return false
        }
        guard result.hidden == nil else { return false }
        let at = Int(now.timeIntervalSince1970)
        guard let first = result.plan.firstOwnReading,
              at - first >= PlanCheckRules.settleSeconds else { return false }
        if let closed = result.state.lineClosed, !closed.ended, closed.at <= at,
           at - closed.at < PlanCheckRules.closedLineSeconds {
            return false
        }
        return true
    }
}
