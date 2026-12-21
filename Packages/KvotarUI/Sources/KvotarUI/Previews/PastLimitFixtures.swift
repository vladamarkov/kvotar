import Foundation
import KvotarCore

/// Explore quota with past limit readings (docs/spec/stops-and-plan-check.md, "What it feeds"),
/// built **through the real fold and the real past-reading rules** from synthetic readings, so
/// a preview and a snapshot show what the code makes of them, not a stub. One definition, two
/// consumers: the previews below and `HistoryExperienceSnapshots`. Every figure is made up.
///
/// Kvotar began watching eight days before `now`; the readings before that are the tools' own.
enum PastLimitFixtures {

    /// 2026-08-16 12:00:00 UTC.
    static let now = Date(timeIntervalSince1970: 1_786_881_600)
    static var periodStart: Date { now.addingTimeInterval(-30 * 86_400) }
    /// Kvotar's first record of the account.
    static var watchingBegan: Date { now.addingTimeInterval(-8 * 86_400) }

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }()

    /// One fixture: its name, the provider shown and the experience.
    struct Fixture {
        let name: String
        let provider: Tool
        let experience: HistoryExperience
        /// The window to pin, where the fixture is about a detail.
        var selectedID: String?
    }

    static var all: [Fixture] {
        [pastCodex, pastCodexEarlierHit, pastClaudeDots, pastClaudeNone, pastDotsOnly]
    }

    // MARK: Fixtures

    /// Codex: past five-hour windows and past weeks before Kvotar watched, one window open when
    /// it began (partly seen), and Kvotar's own windows since.
    static var pastCodex: Fixture {
        let own = ownCodex(earlierHit: false)
        return Fixture(name: "past-codex", provider: .codex,
                       experience: experience([own.report]))
    }

    /// Codex: the five-hour window Kvotar began watching in ran out before it was watched — a
    /// small diamond at that time — and is pinned, so its detail shows the earlier readings.
    static var pastCodexEarlierHit: Fixture {
        let own = ownCodex(earlierHit: true)
        return Fixture(name: "past-codex-earlier-hit", provider: .codex,
                       experience: experience([own.report]), selectedID: own.startedInID)
    }

    /// Claude with the desktop app's file: its readings stand as dots before Kvotar's windows.
    static var pastClaudeDots: Fixture {
        Fixture(name: "past-claude-dots", provider: .claude,
                experience: experience([claude(dots: true, sentence: false, ownWindows: true)]))
    }

    /// Claude without past readings: the sentence on where its limit history starts.
    static var pastClaudeNone: Fixture {
        Fixture(name: "past-claude-none", provider: .claude,
                experience: experience([claude(dots: false, sentence: true, ownWindows: true)]))
    }

    /// Claude with dots and no window of Kvotar's yet: the charts stand on the dots alone.
    static var pastDotsOnly: Fixture {
        Fixture(name: "past-dots-only", provider: .claude,
                experience: experience([claude(dots: true, sentence: false, ownWindows: false)]))
    }

    // MARK: Building

    private static func experience(_ tools: [HistoryReport.ToolReport]) -> HistoryExperience {
        HistoryDisplay.experience(
            HistoryReport(periodStart: periodStart, periodEnd: now, tools: tools,
                          pricingVersion: "1.4", pricingUpdated: "2026-08-11"),
            now: now, calendar: calendar)
    }

    private static func unix(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }

    /// Midnight `daysBack` days before `now`'s day, plus `hour`.
    private static func at(daysBack: Int, hour: Double) -> Date {
        calendar.startOfDay(for: now)
            .addingTimeInterval(-Double(daysBack) * 86_400 + hour * 3_600)
    }

    /// Readings every 20 minutes over the last `hours` before `reset` (none after `until`),
    /// climbing to `peak`.
    private static func climb(reset: Date, hours: Double, peak: Double,
                              until: Date = .distantFuture) -> [(Date, Double)] {
        let steps = Int(hours * 3)
        return (0...steps).compactMap { step in
            let time = reset.addingTimeInterval(-hours * 3_600 + Double(step) * 1_200 - 60)
            guard time <= until else { return nil }
            return (time, (peak * Double(step + 1) / Double(steps + 1)).rounded())
        }
    }

    private static func point(_ time: Date, _ pct: Double, _ reset: Date,
                              _ width: Int) -> QuotaSeriesPoint {
        QuotaSeriesPoint(polledAt: time, usedPct: pct, resetsAt: reset, windowSeconds: width)
    }

    private static func past(_ tool: Tool, _ source: PastLimitReading.Source, _ time: Date,
                             _ pct: Double, reset: Date?, width: Int?,
                             slot: PastLimitReading.Slot) -> PastLimitReading {
        PastLimitReading(tool: tool, source: source, account: nil, readAt: unix(time),
                         slot: slot, usedPct: pct, resetsAt: reset.map(unix),
                         windowSeconds: width)
    }

    private static let fiveHours = 18_000
    private static let week = 604_800
    /// Busy days before Kvotar watched, and the peaks of their windows.
    private static let pastDays: [(daysBack: Int, peaks: [Double])] = [
        (27, [42, 61]), (26, [55]), (24, [70, 100, 48]), (21, [35, 52]), (20, [88]),
        (17, [64, 100]), (14, [40, 58, 33]), (13, [76]), (10, [51, 92]), (9, [30]),
    ]

    private static func ownCodex(earlierHit: Bool)
        -> (report: HistoryReport.ToolReport, startedInID: String?) {
        let began = watchingBegan
        var main: [QuotaSeriesPoint] = []
        var secondary: [QuotaSeriesPoint] = []
        var readings: [PastLimitReading] = []

        // Kvotar's own five-hour windows, three a day from the day it began.
        let peaks: [Double] = [36, 58, 22, 71, 44, 100, 27, 63, 39, 50, 18, 66, 47, 31, 55]
        var index = 0
        for daysBack in 0...7 {
            for hour in [10.0, 15.0, 20.0] {
                let reset = at(daysBack: daysBack, hour: hour)
                guard reset > began else { continue }
                let peak = peaks[index % peaks.count]
                index += 1
                for (time, pct) in climb(reset: reset, hours: 3, peak: peak, until: now)
                where time >= began {
                    main.append(point(time, pct, reset, fiveHours))
                }
            }
        }
        // The window open when Kvotar began, reset two hours later. Its readings before that are
        // Codex's own. Without an earlier run-out Kvotar read none of it, so it is a past window
        // partly seen at its last reading. With one, the past readings reach 100 % an hour and
        // twenty minutes before Kvotar's first reading, which reads 100 % too: the window hit the
        // limit before Kvotar watched, and the diamond and the detail say when.
        let startedIn = began.addingTimeInterval(2 * 3_600)
        var time = startedIn.addingTimeInterval(-5 * 3_600)
        var pct = 10.0
        while time < began.addingTimeInterval(-10 * 60) {
            let reading = earlierHit && time >= began.addingTimeInterval(-80 * 60)
                ? 100 : min(pct, earlierHit ? 96 : 64)
            readings.append(past(.codex, .codexLog, time, reading, reset: startedIn,
                                 width: fiveHours, slot: .primary))
            time = time.addingTimeInterval(1_200)
            pct += 8
        }
        if earlierHit {
            time = began.addingTimeInterval(120)
            while time < startedIn {
                main.append(point(time, 100, startedIn, fiveHours))
                time = time.addingTimeInterval(1_200)
            }
        }

        // The weeks: the open one, and the one Kvotar began in, read by Kvotar since then.
        let thisWeek = now.addingTimeInterval(2 * 86_400)
        let lastWeek = thisWeek.addingTimeInterval(-7 * 86_400)
        for (time, pct) in climb(reset: thisWeek, hours: 5 * 24, peak: 38, until: now)
        where time >= began {
            secondary.append(point(time, pct, thisWeek, week))
        }
        for (time, pct) in climb(reset: lastWeek, hours: 6 * 24, peak: 81) where time >= began {
            secondary.append(point(time, pct, lastWeek, week))
        }
        // And the weekly readings before that, which extend last week's curve to the left.
        for (time, pct) in climb(reset: lastWeek, hours: 6 * 24, peak: 81)
        where time < began {
            readings.append(past(.codex, .codexLog, time, pct, reset: lastWeek, width: week,
                                 slot: .secondary))
        }
        // Earlier weeks, Codex's own records only.
        for (weeksBack, peak) in [(2, 74.0), (3, 100.0)] {
            let reset = lastWeek.addingTimeInterval(-Double(weeksBack - 1) * 7 * 86_400)
            let hours = weeksBack == 3 ? 6.0 * 24 : 5.0 * 24
            for (time, pct) in climb(reset: reset, hours: hours, peak: peak)
            where time > reset.addingTimeInterval(-hours * 3_600 + 3_600) {
                readings.append(past(.codex, .codexLog, time, pct, reset: reset, width: week,
                                     slot: .secondary))
            }
        }
        // Past five-hour windows on the busy days; the last one of a day partly seen.
        for day in pastDays where at(daysBack: day.daysBack, hour: 0) < began {
            for (slot, peak) in day.peaks.enumerated() {
                let reset = at(daysBack: day.daysBack, hour: 11 + Double(slot) * 5)
                let partly = slot == day.peaks.count - 1 && peak < 100
                for (time, pct) in climb(reset: reset, hours: partly ? 1.5 : 3, peak: peak) {
                    let shifted = partly ? time.addingTimeInterval(-5_000) : time
                    readings.append(past(.codex, .codexLog, shifted, pct, reset: reset,
                                         width: fiveHours, slot: .primary))
                }
            }
        }

        let mainWindows = QuotaWindowOutcomes.compute(tool: .codex, points: main, now: now)
        let weekly = QuotaWindowOutcomes.compute(tool: .codex, points: secondary, now: now,
                                                 providerContractSeconds: week)
            .map { WeeklyLimitOutcome(limit: .overall, outcome: $0) }
        let ownWindows = PastLimitHistory.ownWindows(
            mainPoints: main, mainWindows: mainWindows, secondaryPoints: secondary,
            weeklyLimits: weekly)
        let pastLimits = PastLimitHistory.build(
            tool: .codex, readings: readings, firstOwnRecord: unix(began), own: ownWindows,
            from: periodStart, until: now, calendar: calendar)
        let startedInID = mainWindows.first { $0.resetsAt == startedIn }?.id
        return (tool(.codex, windows: mainWindows, weekly: weekly, past: pastLimits),
                startedInID)
    }

    private static func claude(dots: Bool, sentence: Bool,
                               ownWindows: Bool) -> HistoryReport.ToolReport {
        let began = watchingBegan
        var main: [QuotaSeriesPoint] = []
        var secondary: [QuotaSeriesPoint] = []
        if ownWindows {
            let peaks: [Double] = [48, 72, 31, 100, 55, 64, 26, 83, 40, 59]
            var index = 0
            for daysBack in 0...7 {
                for hour in [11.0, 17.0] {
                    let reset = at(daysBack: daysBack, hour: hour)
                    guard reset > began else { continue }
                    for (time, pct) in climb(reset: reset, hours: 4,
                                             peak: peaks[index % peaks.count], until: now) {
                        main.append(point(time, pct, reset, fiveHours))
                    }
                    index += 1
                }
            }
            let thisWeek = now.addingTimeInterval(3 * 86_400)
            for (time, pct) in climb(reset: thisWeek, hours: 4 * 24, peak: 38, until: now) {
                secondary.append(point(time, pct, thisWeek, week))
            }
            let lastWeek = thisWeek.addingTimeInterval(-7 * 86_400)
            for (time, pct) in climb(reset: lastWeek, hours: 4 * 24, peak: 67) {
                secondary.append(point(time, pct, lastWeek, week))
            }
        }
        // The desktop app's file: a reading every quarter hour while it was open.
        var readings: [PastLimitReading] = []
        if dots {
            for day in pastDays where at(daysBack: day.daysBack, hour: 0) < began {
                let weeklyBase = Double(30 - day.daysBack) * 3
                for quarter in 0..<(day.peaks.count * 12) {
                    let time = at(daysBack: day.daysBack, hour: 9 + Double(quarter) / 4)
                    let five = min(day.peaks[quarter / 12], Double(quarter % 12 + 1) * 9)
                    readings.append(past(.claude, .claudeApp, time, five, reset: nil, width: nil,
                                         slot: .primary))
                    readings.append(past(.claude, .claudeApp, time,
                                         weeklyBase + Double(quarter) / 2, reset: nil,
                                         width: nil, slot: .secondary))
                }
            }
        }
        let mainWindows = QuotaWindowOutcomes.compute(tool: .claude, points: main, now: now)
        let weekly = QuotaWindowOutcomes.compute(tool: .claude, points: secondary, now: now,
                                                 providerContractSeconds: week)
            .map { WeeklyLimitOutcome(limit: .overall, outcome: $0) }
        let pastLimits = PastLimitHistory.build(
            tool: .claude, readings: readings, firstOwnRecord: unix(began), own: [],
            from: periodStart, until: now, calendar: calendar,
            historyStartsAt: sentence ? began : nil)
        return tool(.claude, windows: mainWindows, weekly: weekly, past: pastLimits)
    }

    private static func tool(_ tool: Tool, windows: [QuotaWindowOutcome],
                             weekly: [WeeklyLimitOutcome],
                             past: PastLimitHistory) -> HistoryReport.ToolReport {
        HistoryReport.ToolReport(
            tool: tool, sessions: 40, totalTokens: 900_000_000,
            modelTotals: [SQLiteStore.ModelTokenTotals(
                model: tool == .claude ? "claude-opus-5" : nil, inputTokens: 900_000_000,
                outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0)],
            cacheHitRatio: 0.9, value: 420, projects: [], topSessions: [], weeks: [],
            evidenceFrom: now.addingTimeInterval(-40 * 86_400),
            watchingSince: watchingBegan, quotaWindows: windows, weeklyLimits: weekly,
            pastLimits: past)
    }
}
