import Foundation

/// Every threshold of the plan check (docs/spec/stops-and-plan-check.md, "The plan check"), in one
/// place. They are starting values the maintainer confirms before the branch merges; a change here
/// is the whole change. The window fold keeps its own tolerance: `watchedResetSeconds` is the plan
/// check's alone.
public enum PlanCheckRules {
    /// Fixed completed slots. An open provider week is shown separately.
    public static let assessmentWeeks = 8
    public static let comparisonWeeks = 12
    /// Include the open period when reading the twelve completed periods.
    public static let historicalDays = (comparisonWeeks + 1) * 7
    /// Rules 3 and 5: run out in 2 of the last 4 weeks.
    public static let recentWeeks = 4
    public static let recurringWeeks = 2
    /// Three or four tight weeks, and nothing worse: often tight.
    public static let oftenTightWeeks = 3
    /// Rule 4: the 5-hour limit closed access on 3 different days in 30.
    public static let fiveHourDays = 3
    public static let periodDays = 30
    /// Room to spare: eight weeks in a row under 25 %.
    public static let roomWeeks = 8
    public static let roomPercent = 25.0
    /// Minimum spare capacity in every applicable target meter, before display rounding.
    public static let requiredSparePercent = 20
    /// Tight: 90 % used with more than a day to go, or a sum above 100 %.
    public static let tightPercent = 90.0
    public static let fullPercent = 100.0
    public static let dayToGoSeconds = 86_400
    /// A plan field, or the set of account limits, settles after 24 hours.
    public static let settleSeconds = 86_400
    /// Rule 8: two watched weeks before rules 9 to 16 apply.
    public static let watchedWeeksNeeded = 2
    /// A week is watched for a limit longer than a day when a usable reading came at most 12 hours
    /// before each of its resets and before its end.
    public static let watchedResetSeconds = 12 * 3_600
    /// A gap this long between two 5-hour readings could hide a whole window.
    public static let fiveHourGapSeconds = 5 * 3_600
    /// A fall of 5 points or more is a reset; a smaller one in the same window is the provider
    /// correcting itself: a reset goes to zero, so a drop of a few points within minutes is not one.
    public static let resetFallPoints = 5.0
    /// Rules 10 and 15: a long stop is an hour or more.
    public static let longStopSeconds = 3_600
    /// Rule 1: blocked now or in the last 7 days. Rule 6: the next reset more than a day away.
    public static let recentBlockSeconds = 7 * 86_400
    public static let farResetSeconds = 86_400
    /// A saved reset is proven used only between neighbouring runs at most 10 minutes apart.
    public static let savedResetGapSeconds = 600
    /// This month's credit figure is live for 10 minutes.
    public static let liveCreditSeconds = 600
    /// An answer and a `Not now` hold for 30 days.
    public static let answerSeconds = 30 * 86_400
    /// Two months are in a row, and rises on a schedule are evenly spaced, give or take a day.
    public static let monthToleranceSeconds = 86_400
    /// A closed popover line comes back after seven days.
    public static let closedLineSeconds = 7 * 86_400
    /// How far back the reader goes: two months in a row, the later one last month, and any block
    /// under way before it.
    public static let lookBackDays = 93
    /// A week.
    public static let weekSeconds = 7 * 86_400
}
