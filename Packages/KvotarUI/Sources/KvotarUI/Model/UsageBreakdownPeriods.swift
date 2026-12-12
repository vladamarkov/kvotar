import Foundation
import KvotarCore

/// Which steps the Usage breakdown section's period switch offers, and which one it opens on
/// (docs/spec/usage-breakdown.md, "The section"). Pure over the effective reading the header
/// draws (after expiry and withdrawal) and the header's own limit selection, so the switch can
/// never offer a period the reading does not carry, or open on one it does not offer.
enum UsageBreakdownPeriods {

    /// The five-hour width. A reading whose five-hour object is absent still carries this width
    /// on Claude, so the width alone is not a window: the window needs a value too.
    static let fiveHourSeconds = LocalReportPeriod.fiveHourSeconds

    /// The primary window reports a five-hour width. A primary with no reported width is not
    /// five hours here (the header names it `Window`): the step and a share of "the 5-hour limit"
    /// need the width in the reading.
    static func primaryIsFiveHour(_ snapshot: QuotaSnapshot) -> Bool {
        snapshot.primaryWindowSeconds == fiveHourSeconds
    }

    /// The steps in switch order: `5-hour` when the reading carries a five-hour window, started or
    /// not; `Today` always; `This week` and `Last week` when it carries a weekly window, with or
    /// without a usable reset; `This month` when it carries a monthly limit (a Team seat's spend
    /// cap is not one: no monthly limit is built for it).
    static func steps(snapshot: QuotaSnapshot?) -> [LocalReportPeriod] {
        var steps: [LocalReportPeriod] = []
        if hasFiveHourWindow(snapshot) { steps.append(.fiveHour) }
        steps.append(.today)
        if hasWeeklyWindow(snapshot) { steps += [.thisWeek, .lastWeek] }
        if snapshot?.monthlyLimit != nil { steps.append(.thisMonth) }
        return steps
    }

    /// The step the section opens on: the period of the limit the header leads with. A
    /// five-hour hero with a value opens `5-hour`; a weekly hero (a block on the weekly, or a
    /// primary a week wide) opens `This week`; a monthly hero opens `This month`; anything else,
    /// the `——` placeholder or a window of another width, opens `Today`. Always one of `steps`.
    static func openingStep(selection: AccountLimitSelection,
                            snapshot: QuotaSnapshot?) -> LocalReportPeriod {
        let offered = steps(snapshot: snapshot)
        let wanted: LocalReportPeriod
        switch selection.hero?.id {
        case .primaryWindow?:
            if let snapshot, selection.hero?.usedPercent != nil, primaryIsFiveHour(snapshot) {
                wanted = .fiveHour
            } else if snapshot?.primaryWindowSeconds == QuotaSnapshot.weeklyWindowSeconds,
                      selection.hero?.usedPercent != nil {
                wanted = .thisWeek
            } else {
                wanted = .today
            }
        case .secondaryWindow?: wanted = .thisWeek
        case .monthly?: wanted = .thisMonth
        default: wanted = .today
        }
        return offered.contains(wanted) ? wanted : .today
    }

    /// The step shown: the reader's pick for this tab while the reading still offers it,
    /// otherwise the opening step.
    static func selectedStep(picked: LocalReportPeriod?, selection: AccountLimitSelection,
                             snapshot: QuotaSnapshot?) -> LocalReportPeriod {
        if let picked, steps(snapshot: snapshot).contains(picked) { return picked }
        return openingStep(selection: selection, snapshot: snapshot)
    }

    static func hasFiveHourWindow(_ snapshot: QuotaSnapshot?) -> Bool {
        guard let snapshot else { return false }
        return primaryIsFiveHour(snapshot) && snapshot.primaryUsedPct != nil
    }

    /// A week-wide primary with a value or a reset, or a secondary that is a week wide or
    /// reports no width (the shared fallback) with a value or a reset.
    static func hasWeeklyWindow(_ snapshot: QuotaSnapshot?) -> Bool {
        guard let snapshot else { return false }
        if snapshot.primaryWindowSeconds == QuotaSnapshot.weeklyWindowSeconds,
           snapshot.primaryUsedPct != nil || snapshot.primaryResetsAt != nil { return true }
        let weeklyWidth = snapshot.secondaryWindowSeconds == nil
            || snapshot.secondaryWindowSeconds == QuotaSnapshot.weeklyWindowSeconds
        return weeklyWidth
            && (snapshot.secondaryUsedPct != nil || snapshot.secondaryResetsAt != nil)
    }
}
