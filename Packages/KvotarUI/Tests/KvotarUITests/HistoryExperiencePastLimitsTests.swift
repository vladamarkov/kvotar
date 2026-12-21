import XCTest
import KvotarCore
@testable import KvotarUI

/// What Explore quota shows of the past limit readings (docs/spec/history.md, "Explore quota";
/// docs/spec/stops-and-plan-check.md, "What it feeds"): past windows marked with their source,
/// an earlier run-out in an own window, the Claude app's dots, and the sentence on where Claude's
/// limit history starts. Kvotar's own windows, figures and links do not change. All synthetic.
final class HistoryExperiencePastLimitsTests: XCTestCase {

    private let codexSource = "From Codex's own records"
    private let claudeSource = "From the Claude desktop app's records"

    private func quota(_ tools: [HistoryReport.ToolReport],
                       _ provider: HistoryExperience.Provider = .all)
        -> HistoryExperience.QuotaPage {
        HXFix.pages(tools, provider).quota
    }

    private func section(_ tool: HistoryReport.ToolReport) throws -> HistoryExperience.QuotaSection {
        try XCTUnwrap(quota([tool], .tool(tool.tool)).sections.first)
    }

    private func x(_ date: Date) -> Double {
        HistoryDisplay.quotaX(date, period: HXFix.report([]))
    }

    private func dot(_ daysBack: Double, pct: Double, weekly: Bool = false) -> PastLimitHistory.Dot {
        .init(at: HXFix.now.addingTimeInterval(-daysBack * 86_400), usedPct: pct,
              isWeekly: weekly, source: .claudeApp)
    }

    // MARK: Source

    /// A past window names where it came from on hover, in its detail and to VoiceOver; it has
    /// no reset row, no local work and no block link. An own window's detail has no source.
    func testPastWindowsNameTheirSource() throws {
        let own = HXFix.quotaWindow(.codex, daysBack: 2, used: 30)
        let past = HXFix.pastWindow(daysBack: 20, used: 64, lastSeenBefore: 4_800)
        let section = try section(HXFix.tool(
            .codex, quotaWindows: [own], pastLimits: .init(windows: [past])))
        let point = try XCTUnwrap(section.points.first { $0.id == past.outcome.id })
        XCTAssertEqual(point.detail.rows.map(\.label), ["Width", "Used", "Coverage", "Source"])
        XCTAssertEqual(point.detail.rows.map(\.value)[1], "At least 64% used")
        XCTAssertEqual(point.detail.rows.map(\.value)[2], "Last seen 1h 20m before the reset · 12 readings")
        XCTAssertEqual(point.detail.rows.last?.value, codexSource)
        XCTAssertNil(point.detail.blockLink)
        XCTAssertTrue(point.hoverBody.hasSuffix("Reached at least 64% used · \(codexSource)"),
                      point.hoverBody)
        XCTAssertTrue(point.accessibilityValue.hasSuffix(codexSource), point.accessibilityValue)
        let ownPoint = try XCTUnwrap(section.points.first { $0.id == own.id })
        XCTAssertFalse(ownPoint.detail.rows.contains { $0.label == "Source" })
        XCTAssertFalse(HXFix.allStrings(of: ownPoint).contains { $0.contains(codexSource) })
        XCTAssertEqual(section.points.map(\.id), [past.outcome.id, own.id], "by reset, oldest first")
    }

    /// A percent above 100 is drawn at the 100 line and written as read.
    func testDrawingStopsAtOneHundred() throws {
        let past = HXFix.pastWindow(daysBack: 20, used: 1_001, hitLimit: true)
        let codex = try section(HXFix.tool(.codex, pastLimits: .init(windows: [past])))
        XCTAssertEqual(codex.points.first?.fraction, 1)
        XCTAssertEqual(codex.points.first?.label, "Ended at 1001% used")
        XCTAssertTrue(codex.points.first?.hitLimit == true)

        let claude = try section(HXFix.tool(.claude, pastLimits: .init(dots: [dot(10, pct: 1e30)])))
        XCTAssertEqual(claude.dots.first?.fraction, 1)
        XCTAssertTrue(claude.dots.first?.hoverBody.contains("1e+30% used") == true)
    }

    // MARK: Past windows

    /// A past window Kvotar began watching while it was open stands at its last reading, reads
    /// `Reached at least`, is never on a line and keeps a run-out.
    func testAnOpenPastWindowStandsAtItsLastReading() throws {
        let before = HXFix.pastWindow(daysBack: 1, hour: 2, used: 40)
        let open = HXFix.pastWindow(daysBack: 1, hour: 7, used: 100, lastSeenBefore: 3_600,
                                    openWhenWatchingBegan: true, hitLimit: true)
        let section = try section(HXFix.tool(.codex, pastLimits: .init(windows: [before, open])))
        let point = try XCTUnwrap(section.points.last)
        XCTAssertEqual(point.id, open.outcome.id)
        XCTAssertEqual(point.x, x(open.outcome.lastObservedAt))
        XCTAssertEqual(point.kind, .completedPartial)
        XCTAssertEqual(point.label, "Reached at least 100% used")
        XCTAssertTrue(point.hitLimit)
        XCTAssertFalse(section.segments.flatMap(\.joinedIDs).contains(open.outcome.id))
        XCTAssertTrue(section.segments.flatMap(\.joinedIDs).contains(before.outcome.id))
    }

    /// A past week is a curve of its own, faded where partly seen, and its reset is a date tick.
    func testAPastWeekIsACurveAndItsResetATick() throws {
        let week = HXFix.pastWindow(daysBack: 12, width: 604_800, used: 52, lastSeenBefore: 7_200)
        let section = try section(HXFix.tool(.codex, pastLimits: .init(windows: [week])))
        let curve = try XCTUnwrap(section.curves.first)
        XCTAssertTrue(curve.faded)
        XCTAssertEqual(curve.endLabel, "52%")
        XCTAssertTrue(curve.samples.allSatisfy { $0.hoverBody.hasSuffix(codexSource) })
        XCTAssertEqual(section.weeklyPoints.map(\.id), [week.outcome.id])
        XCTAssertTrue(section.ticks.contains { $0.label != nil && $0.x == x(week.outcome.endedAt) })
        XCTAssertNil(section.stripTitle)
    }

    /// A past week open when Kvotar began, read at 100 % on Monday and 105 % on Tuesday: its mark
    /// stands on the last reading, as on the strip, with its figure and the diamond. A week seen
    /// to its end still marks the first reading at the limit.
    func testAPartlySeenPastWeekIsMarkedAtItsLastReading() throws {
        func week(open: Bool) -> PastLimitHistory.Window {
            let base = HXFix.pastWindow(daysBack: 12, width: 604_800, used: 105,
                                        openWhenWatchingBegan: open, hitLimit: true)
            let o = base.outcome
            let monday = o.resetsAt.addingTimeInterval(-4 * 86_400)
            let readings: [QuotaWindowOutcome.Reading] = [
                .init(at: monday.addingTimeInterval(-86_400), usedPct: 60),
                .init(at: monday, usedPct: 100),
                .init(at: monday.addingTimeInterval(86_400), usedPct: 105),
            ]
            let outcome = QuotaWindowOutcome(
                id: o.id, tool: o.tool, resetsAt: o.resetsAt, windowSeconds: o.windowSeconds,
                widthEvidence: o.widthEvidence, start: o.start,
                firstObservedAt: readings[0].at, lastObservedAt: readings[2].at,
                observationCount: 3, highWaterPct: 105, hitLimitAt: monday,
                completion: open ? .completedPartial : .completedFull, ending: o.ending,
                endedAt: o.endedAt, readings: readings)
            return .init(outcome: outcome, source: .codexLog, openWhenWatchingBegan: open)
        }
        let open = try section(HXFix.tool(.codex, pastLimits: .init(windows: [week(open: true)])))
        let curve = try XCTUnwrap(open.curves.first)
        XCTAssertEqual(curve.markIndex, curve.samples.count - 1)
        XCTAssertEqual(curve.endLabel, "105%")
        let mark = try XCTUnwrap(open.weeklyPoints.first)
        XCTAssertEqual(mark.x, curve.samples.last?.x)
        XCTAssertTrue(mark.hitLimit)
        XCTAssertEqual(mark.label, "Reached at least 105% used")

        let ended = try section(HXFix.tool(.codex, pastLimits: .init(windows: [week(open: false)])))
        let endedCurve = try XCTUnwrap(ended.curves.first)
        XCTAssertEqual(endedCurve.samples[endedCurve.markIndex].fraction, 1)
        XCTAssertEqual(endedCurve.endLabel, "100%")
    }

    // MARK: Earlier readings of own windows

    /// An earlier 100 % in an own window is a diamond at its own time and the detail's last row;
    /// the window's own point, figure and mark are what they were without it. A click on the
    /// diamond selects the window.
    func testAnEarlierHitIsItsOwnFact() throws {
        let own = HXFix.quotaWindow(.codex, daysBack: 3, used: 30)
        let hitAt = own.resetsAt.addingTimeInterval(-4 * 3_600)
        let earlier = PastLimitHistory.EarlierReadings(
            windowID: own.id, source: .codexLog,
            readings: [.init(at: hitAt.addingTimeInterval(-600), usedPct: 80),
                       .init(at: hitAt, usedPct: 100)])
        let plain = try section(HXFix.tool(.codex, quotaWindows: [own]))
        let section = try section(HXFix.tool(.codex, quotaWindows: [own],
                                             pastLimits: .init(earlier: [earlier])))
        let point = try XCTUnwrap(section.points.first)
        let before = try XCTUnwrap(plain.points.first)
        XCTAssertEqual(point.label, before.label)
        XCTAssertEqual(point.hitLimit, before.hitLimit)
        XCTAssertEqual(point.fraction, before.fraction)
        XCTAssertEqual(point.hoverBody, before.hoverBody)
        XCTAssertEqual(section.summary, plain.summary, "the sentence counts Kvotar's own windows")
        XCTAssertEqual(Array(point.detail.rows.dropLast(2)), before.detail.rows)
        XCTAssertEqual(point.detail.rows.suffix(2).map(\.label), ["Earlier readings", "Hit the limit"])
        XCTAssertEqual(point.detail.rows.suffix(2).first?.value, "2 · \(codexSource)")
        let row = try XCTUnwrap(point.detail.rows.last?.value)
        XCTAssertTrue(row.contains("before Kvotar began watching · \(codexSource)"), row)

        let hit = try XCTUnwrap(section.earlierHits.first)
        XCTAssertEqual(hit.chart, .strip)
        XCTAssertEqual(hit.pointID, own.id)
        XCTAssertEqual(hit.x, x(hitAt))
        XCTAssertEqual(hit.hoverBody, "**Thu Aug 13, 8:00 am**\nHit the limit · \(codexSource)")
        let hover = try XCTUnwrap(HistoryDisplay.quotaHover(section, atX: hit.x))
        XCTAssertEqual(hover.body, hit.hoverBody)
        XCTAssertEqual(HistoryDisplay.quotaNearestPoint(section, atX: hit.x)?.id, own.id)
    }

    /// An own week's earlier readings extend its curve to the left; its mark and figure are
    /// worked out from Kvotar's readings only.
    func testEarlierReadingsExtendTheWeekButNotItsMark() throws {
        let weekEnd = HXFix.now.addingTimeInterval(-5 * 86_400)
        let limit = HXFix.weeklyLimit(.codex, endedAt: weekEnd, used: 30,
                                      readings: HXFix.readings(endingAt: weekEnd, pcts: [10, 30]))
        let earlier = PastLimitHistory.EarlierReadings(
            windowID: limit.outcome.id, source: .codexLog,
            readings: HXFix.readings(endingAt: weekEnd.addingTimeInterval(-4 * 86_400),
                                     pcts: [50, 100]))
        let section = try section(HXFix.tool(
            .codex, quotaWindows: [HXFix.quotaWindow(.codex, daysBack: 2)],
            weeklyLimits: [limit], pastLimits: .init(earlier: [earlier])))
        let curve = try XCTUnwrap(section.curves.first)
        XCTAssertEqual(curve.samples.map(\.fraction), [0.5, 1, 0.1, 0.3])
        XCTAssertEqual(curve.markIndex, 3)
        XCTAssertEqual(curve.endLabel, "30%")
        XCTAssertTrue(curve.samples[0].hoverBody.hasSuffix(codexSource))
        XCTAssertFalse(curve.samples[3].hoverBody.contains(codexSource))
        XCTAssertEqual(section.weeklyPoints.first?.label, "Ended at 30% used")
        XCTAssertEqual(section.earlierHits.map(\.chart), [.weekly])
    }

    // MARK: Dots

    /// A dot shows its card on hover and selects nothing; VoiceOver hears one line for them all.
    func testDotsShowACardAndSelectNothing() throws {
        let section = try section(HXFix.tool(.claude, pastLimits: .init(dots: [
            dot(20, pct: 44), dot(19, pct: 12, weekly: true), dot(18, pct: 15, weekly: true),
        ])))
        XCTAssertEqual(section.dots(on: .strip).count, 1)
        XCTAssertEqual(section.dots(on: .weekly).count, 2)
        let strip = try XCTUnwrap(section.dots(on: .strip).first)
        let hover = try XCTUnwrap(HistoryDisplay.quotaHover(section, atX: strip.x))
        XCTAssertEqual(hover.body, strip.hoverBody)
        XCTAssertTrue(strip.hoverBody.hasSuffix("44% used · \(claudeSource)"), strip.hoverBody)
        XCTAssertNil(HistoryDisplay.quotaNearestPoint(section, atX: strip.x))
        XCTAssertNil(HistoryDisplay.quotaNearestPoint(section, atX: 0.5, chart: .weekly))
        // Each chart says its own count, singular or plural, with the source.
        XCTAssertEqual(section.dotsAccessibilityLabel(on: .strip),
                       "Claude · 1 earlier reading · \(claudeSource)")
        XCTAssertEqual(section.dotsAccessibilityLabel(on: .weekly),
                       "Claude · 2 earlier readings · \(claudeSource)")
        let stripOnly = try self.section(HXFix.tool(.claude, pastLimits: .init(dots: [dot(20, pct: 44)])))
        XCTAssertNil(stripOnly.dotsAccessibilityLabel(on: .weekly))
    }

    // MARK: Sections

    /// A section exists with any window, dot or sentence, and its summary and each chart only
    /// with something in them.
    func testEachSectionStandsAlone() throws {
        let weeklyOnly = try section(HXFix.tool(.codex, pastLimits: .init(windows: [
            HXFix.pastWindow(daysBack: 12, width: 604_800, used: 52)])))
        XCTAssertNotNil(weeklyOnly.weeklyTitle)
        XCTAssertNil(weeklyOnly.stripTitle)
        XCTAssertNil(weeklyOnly.summary, "the sentence counts Kvotar's own windows: none yet")
        XCTAssertNil(weeklyOnly.sparseNote)

        let dotsOnly = try section(HXFix.tool(.claude, pastLimits: .init(dots: [
            dot(20, pct: 44), dot(19, pct: 12, weekly: true)])))
        XCTAssertEqual(dotsOnly.weeklyTitle, "Weekly window · % used")
        XCTAssertEqual(dotsOnly.stripTitle, "5-hour windows · % used")
        XCTAssertTrue(dotsOnly.points.isEmpty && dotsOnly.curves.isEmpty)
        XCTAssertNil(dotsOnly.summary)

        let start = HXFix.now.addingTimeInterval(-10 * 86_400)
        let sentenceOnly = try section(HXFix.tool(.claude, pastLimits: .init(historyStartsAt: start)))
        XCTAssertNotNil(sentenceOnly.historyNote)
        XCTAssertNil(sentenceOnly.weeklyTitle)
        XCTAssertNil(sentenceOnly.stripTitle)
        XCTAssertNil(sentenceOnly.summary)

        let own = [HXFix.quotaWindow(.codex, daysBack: 2, used: 30),
                   HXFix.quotaWindow(.codex, daysBack: 3, used: 40)]
        let mixed = try section(HXFix.tool(.codex, quotaWindows: own, pastLimits: .init(windows: [
            HXFix.pastWindow(daysBack: 20, used: 100, hitLimit: true)])))
        XCTAssertEqual(mixed.points.count, 3)
        XCTAssertEqual(mixed.summary, "None of the 2 windows seen to the end hit the limit.")

        let none = quota([HXFix.tool(.claude), HXFix.tool(.codex)])
        XCTAssertTrue(none.sections.isEmpty)
        XCTAssertEqual(none.emptyMessage,
                       "Quota history starts as Kvotar observes provider windows on this Mac.")
    }

    /// On a first launch, imported readings alone open the window on its pages rather than on
    /// the whole-report empty state: Explore quota shows them, and the recap and Hard blocks are
    /// what they would be without them.
    func testImportedReadingsAloneOpenTheWindow() throws {
        func blank(_ past: PastLimitHistory) -> HistoryReport.ToolReport {
            HXFix.tool(.claude, sessions: 0, totalTokens: 0, modelTotals: [], cacheHit: nil,
                       value: 0, pastLimits: past)
        }
        let without = HXFix.experience([blank(.empty)])
        XCTAssertNotNil(without.emptyMessage, "the fixture is blank without the import")
        let with = HXFix.experience([blank(.init(dots: [dot(10, pct: 44)]))])
        XCTAssertNil(with.emptyMessage)
        XCTAssertEqual(with.pages(.all).quota.sections.first?.dots.count, 1)
        XCTAssertEqual(with.recap, without.recap)
        for provider: HistoryExperience.Provider in [.all, .tool(.claude)] {
            let blocks = with.pages(provider).hardBlocks, before = without.pages(provider).hardBlocks
            XCTAssertEqual(blocks.emptyMessage, before.emptyMessage)
            XCTAssertEqual(blocks.conclusion, before.conclusion)
            XCTAssertEqual(blocks.rows.count, before.rows.count)
        }
    }

    /// `Select a window to see how it ended.` shows while a window can be selected on either
    /// chart — a weekly-only plan too — and not for dots or the sentence alone.
    func testTheSelectHintNeedsAWindowOnEitherChart() {
        let week = HXFix.quotaWindow(.codex, daysBack: 4, width: 604_800, used: 40)
        let weeklyOnly = quota([HXFix.tool(.codex, quotaWindows: [week], weeklyLimits: [
            WeeklyLimitOutcome(limit: .overall, outcome: week)])], .tool(.codex))
        XCTAssertTrue(weeklyOnly.hasSelectableWindow)
        let pastWeek = quota([HXFix.tool(.codex, pastLimits: .init(windows: [
            HXFix.pastWindow(daysBack: 12, width: 604_800, used: 52)]))], .tool(.codex))
        XCTAssertTrue(pastWeek.hasSelectableWindow)
        let dotsOnly = quota([HXFix.tool(.claude, pastLimits: .init(dots: [dot(20, pct: 44)]))])
        XCTAssertFalse(dotsOnly.hasSelectableWindow)
        let sentenceOnly = quota([HXFix.tool(.claude, pastLimits: .init(
            historyStartsAt: HXFix.now.addingTimeInterval(-10 * 86_400)))])
        XCTAssertFalse(sentenceOnly.hasSelectableWindow)
    }

    /// The sentence stands under the Claude title; Codex never has one.
    func testTheClaudeSentenceStandsUnderItsTitle() throws {
        let start = HXFix.now.addingTimeInterval(-10 * 86_400)
        let claude = try section(HXFix.tool(
            .claude, quotaWindows: [HXFix.quotaWindow(.claude, daysBack: 2)],
            pastLimits: .init(historyStartsAt: start)))
        XCTAssertEqual(claude.historyNote,
                       "Claude limit history starts \(Fmt.monthDay(start)), when Kvotar began "
                       + "watching. Claude Code keeps no past limit readings.")
        let codex = try section(HXFix.tool(
            .codex, quotaWindows: [HXFix.quotaWindow(.codex, daysBack: 2)],
            pastLimits: .init(historyStartsAt: start)))
        XCTAssertNil(codex.historyNote)
    }

    /// The new copy names no polling internals.
    func testNoPastCopyNamesPollingInternals() {
        let tools = [
            HXFix.tool(.claude, pastLimits: .init(dots: [dot(20, pct: 44)],
                                                  historyStartsAt: HXFix.now.addingTimeInterval(-9 * 86_400))),
            HXFix.tool(.codex, quotaWindows: [HXFix.quotaWindow(.codex, daysBack: 3)],
                       pastLimits: .init(windows: [HXFix.pastWindow(daysBack: 20)])),
        ]
        for string in HXFix.allStrings(of: quota(tools)) {
            XCTAssertNil(UserCopyRules.pollingWord(in: string), "copy ban in: \(string)")
        }
    }
}
