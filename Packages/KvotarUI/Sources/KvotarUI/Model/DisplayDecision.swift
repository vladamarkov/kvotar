import Foundation
import KvotarCore

/// **One display decision per tool per reading** (owner ruling 2026-12-08): which limit owns the
/// warning, every limit's own assessment and the five-hour runway, decided once at one
/// assessment time and then *read* by every surface — the menu bar's steady string, its reminder
/// cycle, the popover's hero, verdict, colour and strip, the `OTHER LIMITS` rows and their hover.
///
/// Before this, the bar and the popover each asked their own question of the reading (the
/// formatted shape, the ranking, the hero's own tier) and could name different limits on one
/// poll: a winning weekly-only week holding `CX 9% ↻4d` while the reminder cycle put the
/// monthly's `⚠mo` in its place, or a red runway in the bar under an amber weekly hero.
/// `AppViewModel` builds it once per reading and hands the same value to the bar and the popover;
/// a caller that has none (a test, a stale render) gets the same derivation from the same inputs.
public struct DisplayDecision: Hashable, Sendable {

    /// The limit that owns the warning.
    public enum Owner: Hashable, Sendable {
        /// The five-hour window speaks: At risk, Bad timing, or a runway short enough for the
        /// bar's `◔` slot. The primary keeps the hero, in the state's colour, with its estimate.
        case fiveHour
        /// A weekly or monthly limit stopped the account (its block episode).
        case block(BlockEpisode.Limit)
        /// The ranked long limit is red and the state is its rank (5b): the held `⚠wk 9%` /
        /// `⚠mo 5%`, or a weekly-only plan's ordinary `CX 9% ↻4d`.
        case red(LongLimitAssessment)
        /// The ranked long limit is ahead of its pace and nothing five-hour speaks over it.
        case amber(LongLimitAssessment)

        /// The long limit this owner is about; `nil` for the five-hour window.
        public var longLimit: BlockEpisode.Limit? {
            switch self {
            case .fiveHour: return nil
            case .block(let limit): return limit
            case .red(let a), .amber(let a): return a.limit
            }
        }
    }

    /// The time every assessment below was read at.
    public let assessedAt: Date
    public let owner: Owner?
    /// The head of Core's one ranking (`rankedLongLimit`) when it is in a warning tier — ahead
    /// of pace or nearly spent. The monthly strip reads it: it may speak under a five-hour red,
    /// which owns the bar but says nothing about the month.
    public let rankedWarning: LongLimitAssessment?
    /// Each limit's own current assessment.
    public let secondary: LongLimitAssessment?
    public let primaryWeekly: LongLimitAssessment?
    public let monthly: LongLimitAssessment?
    public let fiveHour: FiveHourAssessment?
    /// The five-hour exhaustion arm with its pre-emption list (`exhaustionBeforeReset` behind
    /// the states that own the header above it) — whether or not the weekly leads.
    public let primaryRunway: Double?
    /// The long limits with something to warn about, worst tier first, then the nearer reset
    /// (Core's `longLimitsRanked`) — the menu bar's reminder entries.
    public let elevatedLongLimits: [LongLimitAssessment]
    /// How far through its window a day-or-longer primary is (a weekly-only plan's week), 0–100:
    /// the hero hover's calendar pace. `nil` on a five-hour primary or without a reset.
    public let primaryPaceElapsedPct: Double?

    /// §1.3's urgency cap: a runway under this many minutes takes the bar's slot.
    public static let urgentRunwayMinutes = 60.0

    /// The runway the bar's `◔` slot shows: under the urgency cap.
    public var urgentRunway: Double? {
        primaryRunway.flatMap { $0 < Self.urgentRunwayMinutes ? $0 : nil }
    }

    /// Why the secondary weekly leads the popover, when it does.
    public var weeklyLead: DisplayFormatter.WeeklyLead? {
        switch owner {
        case .block(.secondary)?: return .blocked
        case .red(let a)? where a.limit == .secondary: return .nearlySpent
        case .amber(let a)? where a.limit == .secondary:
            // The amber lead is the `wk30%` slot's, which needs a five-hour reading.
            return hasFiveHourReading ? .aheadOfPace : nil
        default: return nil
        }
    }

    /// The same lead on a weekly-only plan, whose weekly is the seven-day primary.
    public var primaryWeeklyLead: DisplayFormatter.WeeklyLead? {
        switch owner {
        case .red(let a)? where a.limit == .primary: return .nearlySpent
        case .amber(let a)? where a.limit == .primary: return .aheadOfPace
        default: return nil
        }
    }

    /// The steady weekly slot's assessment: the amber secondary weekly that owns the warning,
    /// over a five-hour reading.
    public var steadyWeekly: LongLimitAssessment? {
        guard weeklyLead == .aheadOfPace, case .amber(let a)? = owner else { return nil }
        return a
    }

    /// The exhaustion verdict's runway: the primary's, except under a weekly that leads, which
    /// must never sit over a five-hour runway (Baseline §15.2).
    public var exhaustionRunway: Double? {
        weeklyLead == nil && primaryWeeklyLead == nil ? primaryRunway : nil
    }

    /// Whether the cycle may carry the monthly's amber reminder: an amber owner (the agreed
    /// reminder beside the `wk30%` slot, or the monthly's own), never a red owner or a block,
    /// whose held string must not be replaced for seven seconds by another limit.
    public var monthlyMayRemind: Bool {
        if case .amber? = owner { return true }
        return false
    }

    let hasFiveHourReading: Bool

    /// This decision with every limit whose instance is gone from `rendered` dropped — the
    /// popover re-rendered past a reset before the next poll (a monthly that rolled over) must
    /// draw no strip, colour or verdict for a limit its rows no longer show. An instance is
    /// still there when the rendered snapshot carries the same limit with the same reset.
    func keeping(onlyWhatIsIn rendered: QuotaSnapshot) -> DisplayDecision {
        func present(_ a: LongLimitAssessment?) -> LongLimitAssessment? {
            guard let a else { return nil }
            let current = a.limit == .primary
                ? rendered.primaryWeeklyAssessment(now: assessedAt)
                : rendered.longLimit(a.limit, now: assessedAt)
            return current?.resetsAt == a.resetsAt ? a : nil
        }
        let owner: Owner? = {
            switch self.owner {
            case .red(let a)?: return present(a).map(Owner.red)
            case .amber(let a)?: return present(a).map(Owner.amber)
            default: return self.owner
            }
        }()
        let primaryKept = rendered.primaryUsedPct != nil
        return DisplayDecision(
            assessedAt: assessedAt, owner: owner, rankedWarning: present(rankedWarning),
            secondary: present(secondary), primaryWeekly: present(primaryWeekly),
            monthly: present(monthly), fiveHour: fiveHour,
            primaryRunway: primaryKept ? primaryRunway : nil,
            elevatedLongLimits: elevatedLongLimits.compactMap(present),
            primaryPaceElapsedPct: primaryKept ? primaryPaceElapsedPct : nil,
            hasFiveHourReading: hasFiveHourReading && primaryKept)
    }
}

extension DisplayFormatter {

    /// Builds the one decision for a reading at `assessedAt(now)`. Every assessment is read off
    /// the expired-window-degraded snapshot, the one `selectLimit` renders.
    public static func displayDecision(state: AppState, snapshot rawSnapshot: QuotaSnapshot?,
                                       forecast: Forecast?, now: Date) -> DisplayDecision {
        let at = assessedAt(now)
        let snapshot = rawSnapshot?.degradingExpiredWindows(now: at)
        let ranked = snapshot?.rankedLongLimit(now: at)
        let rankedWarning = ranked.flatMap {
            $0.tier == .aheadOfPace || $0.tier == .nearlySpent ? $0 : nil
        }
        let runway = primaryExhaustionRunway(state: state, snapshot: snapshot, forecast: forecast,
                                             now: at)
        let owner: DisplayDecision.Owner? = {
            guard let snapshot else { return nil }
            switch state {
            case .overQuota, .spendControl:
                guard let limit = snapshot.blockEpisode?.limit, limit != .primary else {
                    return nil
                }
                return .block(limit)
            case .atRisk, .badTiming:
                return .fiveHour
            case .nullWindow, .idleFallback:
                return nil
            default:
                break
            }
            // A runway the bar shows takes the bar, and with it the popover, from any amber
            // long limit — a seven-day primary included (its calendar tier is not more urgent
            // than twenty minutes). The long-limit ranks pre-empt the arm, so red never meets it.
            if let runway, runway < DisplayDecision.urgentRunwayMinutes { return .fiveHour }
            // Only the two warning tiers own anything, and never a held state alone: a monthly
            // rollover's held red cannot become a warning about an on-pace week.
            guard let rankedWarning else { return nil }
            if rankedWarning.tier == .nearlySpent {
                return state == .limitNearlySpent ? .red(rankedWarning) : nil
            }
            return .amber(rankedWarning)
        }()
        return DisplayDecision(
            assessedAt: at, owner: owner, rankedWarning: rankedWarning,
            secondary: snapshot?.longLimit(.secondary, now: at),
            primaryWeekly: snapshot?.primaryWeeklyAssessment(now: at),
            monthly: snapshot?.longLimit(.monthly, now: at),
            fiveHour: FiveHourAssessment.assess(snapshot: snapshot, forecast: forecast, now: at),
            primaryRunway: runway,
            elevatedLongLimits: snapshot?.longLimitsRanked(now: at).filter(\.isElevated) ?? [],
            primaryPaceElapsedPct: snapshot.flatMap { s in
                s.primaryWindowLength >= 86_400
                    ? s.paceElapsedPct(now: at).map { min(100, max(0, $0)) } : nil
            },
            hasFiveHourReading: snapshot?.primaryUsedPct != nil)
    }
}
