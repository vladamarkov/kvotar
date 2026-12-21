import XCTest
import KvotarCore
@testable import KvotarUI

/// Explore quota (STEP_182 — REV-93 §2.3 / UI Spec §6.3): the per-provider sections, the point
/// types and their copy, the segment breaks, the factual sentence with the current window
/// excluded from it, the sparse and fresh-install states, and the pinned selected-point detail.
final class HistoryExperienceQuotaTests: XCTestCase {

    private func quota(_ tools: [HistoryReport.ToolReport],
                       _ provider: HistoryExperience.Provider = .all)
        -> HistoryExperience.QuotaPage {
        HXFix.pages(tools, provider).quota
    }

    private func claude(_ windows: [QuotaWindowOutcome],
                        blocks: [HistoryReport.LimitBlock] = [],
                        days: [HistoryReport.Day] = []) -> HistoryReport.ToolReport {
        HXFix.tool(.claude, limitBlocks: blocks, days: days, quotaWindows: windows)
    }

    /// Five back-to-back five-hour windows ending on the same day — the dense-short-window case.
    private func contiguousFiveHour(count: Int, used: Double = 62,
                                    tool: Tool = .claude) -> [QuotaWindowOutcome] {
        (0..<count).map { index in
            HXFix.quotaWindow(tool, daysBack: 3, hour: 5 * (index + 1), used: used)
        }
    }

    // MARK: - Sections and provider safety

    func testAllStacksOneSectionPerProvider() {
        // The reader lists a week-wide main window among the weekly limits as well.
        let codexWeek = HXFix.quotaWindow(.codex, daysBack: 4, width: 604_800, used: 40)
        let page = quota([claude(contiguousFiveHour(count: 3)),
                          HXFix.tool(.codex, quotaWindows: [codexWeek],
                                     weeklyLimits: [.init(limit: .overall, outcome: codexWeek)])])
        XCTAssertEqual(page.sections.map(\.provider), [.claude, .codex])
        XCTAssertEqual(page.sections.map(\.title), ["Claude", "Codex"])
        XCTAssertEqual(page.sections[0].stripTitle, "5-hour windows · % used")
        XCTAssertNil(page.sections[0].weeklyTitle, "no weekly limit reported")
        XCTAssertNil(page.sections[1].stripTitle,
                     "a main window a week wide is a curve, never a dot on a strip")
        XCTAssertEqual(page.sections[1].weeklyTitle, "Weekly window · % used")
        XCTAssertEqual(page.eyebrow, "All providers · quota windows")
        XCTAssertNil(page.emptyMessage)
    }

    func testAProviderFilterShowsOnlyThatProvidersSection() {
        let tools = [claude(contiguousFiveHour(count: 3)),
                     HXFix.tool(.codex, quotaWindows: [HXFix.quotaWindow(.codex, daysBack: 4)])]
        XCTAssertEqual(quota(tools, .tool(.claude)).sections.map(\.provider), [.claude])
        XCTAssertEqual(quota(tools, .tool(.claude)).eyebrow, "Claude · quota windows")
    }

    /// Fractions are each window's own utilization on a 0–100 % axis, so two stacked sections
    /// never imply the allowances behind them are comparable.
    func testEachSectionScalesAgainstTheHundredPercentAxisNotItsOwnMaximum() throws {
        let page = quota([claude([HXFix.quotaWindow(.claude, daysBack: 5, hour: 6, used: 20),
                                  HXFix.quotaWindow(.claude, daysBack: 5, hour: 11, used: 40)]),
                          HXFix.tool(.codex, quotaWindows: [
                              HXFix.quotaWindow(.codex, daysBack: 5, used: 90)])])
        let claudeSection = try XCTUnwrap(page.sections.first)
        XCTAssertEqual(claudeSection.points.map(\.fraction), [0.2, 0.4],
                       "40 % is 0.4 of the axis, not 1.0 of its own lane")
        XCTAssertEqual(page.sections[1].points.first?.fraction, 0.9)
    }

    // MARK: - Point types and copy (§6.3)

    func testPointCopyDistinguishesEndedLowerBoundAndSoFar() {
        let windows = [
            HXFix.quotaWindow(.claude, daysBack: 5, hour: 6, used: 87),
            HXFix.quotaWindow(.claude, daysBack: 5, hour: 11, used: 62,
                              lastSeenBefore: 3 * 3600, completion: .completedPartial),
            HXFix.quotaWindow(.claude, daysBack: 5, hour: 16, used: 41, completion: .current),
        ]
        let points = quota([claude(windows)], .tool(.claude)).sections[0].points
        XCTAssertEqual(points.map(\.label),
                       ["Ended at 87% used",
                        "Reached at least 62% used",
                        "So far 41% used"])
        XCTAssertEqual(points.map(\.kind), [.completedFull, .completedPartial, .current])
    }

    /// The open window stands at its last recorded reading, never at now or at a reset that has
    /// not come; an ended window stands at its reset. The ring says `So far` beside itself and
    /// the detail says the reset is off the chart.
    func testTheOpenWindowStandsAtItsLastReadingAndNamesItself() throws {
        let open = HXFix.quotaWindow(.claude, daysBack: 0, hour: 15, used: 41,
                                     lastSeenBefore: 4 * 3600, completion: .current)
        let ended = HXFix.quotaWindow(.claude, daysBack: 1, hour: 15, used: 60)
        let points = quota([claude([ended, open])], .tool(.claude)).sections[0].points
        XCTAssertEqual(points[1].x, x(open.lastObservedAt))
        XCTAssertLessThan(points[1].x, 1, "the last reading was an hour before now")
        XCTAssertEqual(points[0].x, x(ended.resetsAt))
        XCTAssertEqual(points[1].inPlaceLabel, "So far")
        XCTAssertNil(points[0].inPlaceLabel, "an ordinary ended window carries no words")
        let section = quota([claude([ended, open])], .tool(.claude)).sections[0]
        XCTAssertEqual(section.segments.map(\.joinedIDs), [[ended.id], []],
                       "the open window is never on a line; the model says which points are")
        XCTAssertEqual(points[1].hoverBody, "**Last reading Sun Aug 16, 11:00 am**\nSo far 41% used")
        let reset = try XCTUnwrap(points[1].detail.rows.first { $0.label == "Reset" })
        XCTAssertTrue(reset.value.hasSuffix(HistoryDisplay.quotaResetAfterPeriodNote), reset.value)
        let endedReset = try XCTUnwrap(points[0].detail.rows.first { $0.label == "Reset" })
        XCTAssertFalse(endedReset.value.contains(HistoryDisplay.quotaResetAfterPeriodNote))
    }

    /// A diamond names itself where there is room: to the right of the mark when no other mark
    /// stands in the label's way, else to the left, else not at all. The open window's `So far`
    /// always goes right, into the margin the chart reserves for it.
    func testInPlaceLabelsGoWhereTheModelFindsRoom() {
        let lone = HXFix.quotaWindow(.claude, daysBack: 10, hour: 12, used: 100, hitLimit: true)
        let crowdedRight = HXFix.quotaWindow(.claude, daysBack: 3, hour: 10, used: 100,
                                             hitLimit: true)
        let neighbour = HXFix.quotaWindow(.claude, daysBack: 3, hour: 12, used: 50)
        let boxedIn = HXFix.quotaWindow(.claude, daysBack: 2, hour: 10, used: 100, hitLimit: true)
        let before = HXFix.quotaWindow(.claude, daysBack: 2, hour: 8, used: 50)
        let after = HXFix.quotaWindow(.claude, daysBack: 2, hour: 12, used: 50)
        let open = HXFix.quotaWindow(.claude, daysBack: 0, hour: 14, used: 20,
                                     lastSeenBefore: 2 * 3600 + 60, completion: .current)
        let section = quota([claude([lone, crowdedRight, neighbour, before, boxedIn, after, open])],
                            .tool(.claude)).sections[0]
        let sides = section.inPlaceLabelSides(plotWidth: 600)
        XCTAssertEqual(sides[lone.id], .right)
        XCTAssertEqual(sides[crowdedRight.id], .left, "a mark two hours later blocks the right")
        XCTAssertNil(sides[boxedIn.id], "marks on both sides: the diamond keeps its hover and sentence")
        XCTAssertEqual(sides[open.id], .right)
        XCTAssertNil(sides[neighbour.id], "no words on a plain dot")
        XCTAssertEqual(section.points.first { $0.id == lone.id }?.inPlaceLabel, "Hit the limit")
    }

    func testHitLimitIsItsOwnFlagNotAColour() {
        let points = quota([claude([HXFix.quotaWindow(.claude, daysBack: 5, used: 100,
                                                      hitLimit: true)])],
                           .tool(.claude)).sections[0].points
        XCTAssertEqual(points.map(\.hitLimit), [true])
        XCTAssertTrue(points[0].accessibilityValue.contains("Hit the limit"))
        XCTAssertTrue(points[0].accessibilityValue.contains("Claude"))
        XCTAssertTrue(points[0].accessibilityValue.contains("5-hour window"))
    }

    // MARK: - The factual sentence (§6.3)

    func testTheSummaryCountsOnlyCompletedWindows() {
        var windows = contiguousFiveHour(count: 5, used: 50)
        windows[0] = HXFix.quotaWindow(.claude, daysBack: 3, hour: 5, used: 100, hitLimit: true)
        windows[1] = HXFix.quotaWindow(.claude, daysBack: 3, hour: 10, used: 91)
        // …and one still-open window, which must reach no figure.
        windows.append(HXFix.quotaWindow(.claude, daysBack: 0, hour: 12, used: 100,
                                         completion: .current, hitLimit: true))
        let section = quota([claude(windows)], .tool(.claude)).sections[0]
        XCTAssertEqual(section.summary,
                       "1 of 5 windows seen to the end hit the limit. "
                       + "One more ended at or above 80% used.")
        XCTAssertEqual(section.points.count, 6, "the open window is still drawn")
    }

    /// A partly seen window's figure is a floor, so it reaches neither the limit count nor the
    /// 80 % clause — it may have done either after Kvotar stopped looking. It is counted in its
    /// own clause instead, so the reader knows how much of the strip the first clause covers.
    func testPartlySeenWindowsAreCountedApartFromThoseSeenToTheEnd() {
        var windows = contiguousFiveHour(count: 4, used: 50)
        windows[0] = HXFix.quotaWindow(.claude, daysBack: 3, hour: 5, used: 100,
                                       lastSeenBefore: 3600, completion: .completedPartial,
                                       hitLimit: true)
        windows[1] = HXFix.quotaWindow(.claude, daysBack: 3, hour: 10, used: 85,
                                       lastSeenBefore: 3600, completion: .completedPartial)
        XCTAssertEqual(quota([claude(windows)], .tool(.claude)).sections[0].summary,
                       "None of the 2 windows seen to the end hit the limit. "
                       + "2 windows were only partly seen.")
        windows[1] = HXFix.quotaWindow(.claude, daysBack: 3, hour: 10, used: 85)
        XCTAssertEqual(quota([claude(windows)], .tool(.claude)).sections[0].summary,
                       "None of the 3 windows seen to the end hit the limit. "
                       + "One more ended at or above 80% used. 1 window was only partly seen.")
    }

    func testNoneHitTheLimitReadsAsSuch() {
        let section = quota([claude(contiguousFiveHour(count: 4, used: 55))],
                            .tool(.claude)).sections[0]
        XCTAssertEqual(section.summary, "None of the 4 windows seen to the end hit the limit.")
    }

    func testAnOpenWindowAloneHasNoCompletedFigures() {
        let section = quota([claude([HXFix.quotaWindow(.claude, daysBack: 0, used: 44,
                                                       completion: .current)])],
                            .tool(.claude)).sections[0]
        XCTAssertEqual(section.summary, "No window seen to the end yet.")
        XCTAssertEqual(section.sparseNote, HistoryDisplay.quotaSparseNote)
        XCTAssertEqual(section.points.count, 1)
    }

    // MARK: - Sparse and fresh install (§6.3)

    func testSparseHistoryStillDrawsItsPointsAndSaysSo() {
        let section = quota([claude(contiguousFiveHour(count: 2))], .tool(.claude)).sections[0]
        XCTAssertEqual(section.sparseNote, HistoryDisplay.quotaSparseNote)
        XCTAssertEqual(section.points.count, 2)
        XCTAssertNil(quota([claude(contiguousFiveHour(count: 3))],
                           .tool(.claude)).sections[0].sparseNote,
                     "three completed windows clears the floor")
    }

    /// Since past windows can be imported, the empty page no longer says they cannot be
    /// recovered; it keeps the sentence on where quota history starts.
    func testAFreshInstallSaysWhereQuotaHistoryStarts() {
        let page = quota([HXFix.tool(.claude), HXFix.tool(.codex)])
        XCTAssertTrue(page.sections.isEmpty)
        XCTAssertEqual(page.emptyMessage, HistoryDisplay.quotaFreshInstallMessage)
        XCTAssertFalse(page.emptyMessage?.contains("cannot be recovered") ?? true)
        XCTAssertEqual(page.scopeNote, HistoryDisplay.quotaScopeNote)
    }

    /// A quiet stretch is an absent point, never a fabricated 0 % window (REV-93 §7).
    func testNoWindowIsInventedForAQuietStretch() {
        let section = quota([claude([HXFix.quotaWindow(.claude, daysBack: 20, used: 30),
                                     HXFix.quotaWindow(.claude, daysBack: 2, used: 30)])],
                            .tool(.claude)).sections[0]
        XCTAssertEqual(section.points.count, 2, "eighteen quiet days produce no points at all")
    }

    // MARK: - Segments (§6.3)

    func testContiguousSameWidthWindowsAreOneSegment() {
        let section = quota([claude(contiguousFiveHour(count: 4))], .tool(.claude)).sections[0]
        XCTAssertEqual(section.segments.count, 1)
        XCTAssertEqual(section.segments[0].widthLabel, "5-hour windows")
        XCTAssertTrue(section.segments[0].connects)
        XCTAssertNil(section.segments[0].boundaryNote)
        XCTAssertNil(section.segments[0].widthNote)
        XCTAssertEqual(section.segments[0].pointIDs.count, 4)
        XCTAssertEqual(section.segments[0].joinedIDs, section.segments[0].pointIDs,
                       "all ended, all on the line")
    }

    /// The legacy corpus: rows written before migration `v23` carry no width, so nothing can
    /// establish that one window abuts the next. They stay one labelled group of **separate**
    /// points — drawing a line through them would be exactly the interpolation §6.3 forbids, and
    /// on the live database that line would have spanned 87 windows and every gap between them.
    func testWindowsWithNoRecordedWidthAreGroupedButNeverJoined() {
        let section = quota([claude([HXFix.quotaWindow(.claude, daysBack: 9, hour: 5, width: nil),
                                     HXFix.quotaWindow(.claude, daysBack: 6, hour: 5, width: nil),
                                     HXFix.quotaWindow(.claude, daysBack: 2, hour: 5, width: nil)])],
                            .tool(.claude)).sections[0]
        XCTAssertEqual(section.segments.count, 1, "alike in having no shape — one group")
        XCTAssertFalse(section.segments[0].connects)
        XCTAssertTrue(section.segments[0].joinedIDs.isEmpty, "no line through unknown widths")
        XCTAssertNil(section.segments[0].widthLabel)
        XCTAssertEqual(section.segments[0].widthNote, HistoryDisplay.quotaUnrecordedWidthNote)
        XCTAssertEqual(section.segments[0].pointIDs.count, 3)
    }

    func testRecoveredLegacyWidthsJoinAndCarryOneEvidenceNote() {
        let windows = (0..<3).map { index in
            HXFix.quotaWindow(.codex, daysBack: 3, hour: 5 * (index + 1), width: 18_000,
                              widthEvidence: .recordedChange)
        }
        let section = quota([HXFix.tool(.codex, quotaWindows: windows)],
                            .tool(.codex)).sections[0]
        XCTAssertTrue(section.segments[0].connects)
        XCTAssertEqual(section.segments[0].widthNote, HistoryDisplay.quotaRecoveredWidthNote)
        XCTAssertEqual(section.segments.compactMap(\.widthNote).count, 1)
    }

    func testMixedRecoveredAndUnknownWidthsNameBothEvidenceLimits() {
        let windows = [
            HXFix.quotaWindow(.codex, daysBack: 9, width: 604_800,
                              widthEvidence: .recordedChange),
            HXFix.quotaWindow(.codex, daysBack: 2, width: nil,
                              widthEvidence: .unknown),
        ]
        let section = quota([HXFix.tool(.codex, quotaWindows: windows)],
                            .tool(.codex)).sections[0]
        XCTAssertEqual(section.segments.first?.widthNote,
                       HistoryDisplay.quotaPartlyRecoveredWidthNote)
        XCTAssertFalse(section.segments.last?.connects ?? true)
    }

    func testAGapBreaksTheSegment() {
        let section = quota([claude([HXFix.quotaWindow(.claude, daysBack: 9, hour: 5),
                                     HXFix.quotaWindow(.claude, daysBack: 9, hour: 10),
                                     HXFix.quotaWindow(.claude, daysBack: 3, hour: 10)])],
                            .tool(.claude)).sections[0]
        XCTAssertEqual(section.segments.map(\.pointIDs.count), [2, 1])
        XCTAssertEqual(section.segments[1].boundaryNote, "Gap in observation")
    }

    /// Rolling windows commonly start after a short idle pause. That pause is not proof that an
    /// outcome is missing: when a whole same-width window could not fit inside it, the two
    /// observed outcomes remain one trend segment.
    func testShortIdlePauseDoesNotBecomeAMissingHistoryGap() {
        let first = HXFix.quotaWindow(.claude, daysBack: 3, hour: 5)
        let secondReset = first.resetsAt.addingTimeInterval(18_000 + 2 * 3600)
        let second = QuotaWindowOutcome(
            id: "claude-short-idle", tool: .claude, resetsAt: secondReset,
            windowSeconds: 18_000, widthEvidence: .recorded,
            start: secondReset.addingTimeInterval(-18_000),
            firstObservedAt: secondReset.addingTimeInterval(-18_000),
            lastObservedAt: secondReset, observationCount: 12, highWaterPct: 55,
            hitLimitAt: nil, completion: .completedFull, ending: .reachedReset)
        let section = quota([claude([first, second])], .tool(.claude)).sections[0]
        XCTAssertEqual(section.segments.count, 1)
        XCTAssertEqual(section.segments[0].pointIDs.count, 2)
    }

    func testAWidthChangeBeginsANamedSegmentAndNeverBorrowsAWidth() {
        let section = quota([claude([HXFix.quotaWindow(.claude, daysBack: 9, hour: 5),
                                     HXFix.quotaWindow(.claude, daysBack: 8, width: 604_800),
                                     HXFix.quotaWindow(.claude, daysBack: 7, width: nil)])],
                            .tool(.claude)).sections[0]
        XCTAssertEqual(section.segments.map(\.widthLabel),
                       ["5-hour windows", "Weekly windows", nil])
        XCTAssertEqual(section.segments.map(\.connects), [true, true, false])
        XCTAssertEqual(section.segments[1].boundaryNote, "Window width changed")
        XCTAssertEqual(section.segments[2].boundaryNote, "Window width changed")
        XCTAssertEqual(section.stripTitle, "Main account window · % used",
                       "mixed widths cannot be named by one of them")
    }

    func testARecordedEndingBreaksTheSegmentAndNamesItself() {
        let section = quota([claude([
            HXFix.quotaWindow(.claude, daysBack: 9, hour: 5, ending: .earlyReset),
            HXFix.quotaWindow(.claude, daysBack: 9, hour: 10),
            HXFix.quotaWindow(.claude, daysBack: 9, hour: 15, ending: .withdrawn),
            HXFix.quotaWindow(.claude, daysBack: 9, hour: 20)])],
                            .tool(.claude)).sections[0]
        XCTAssertEqual(section.segments.map(\.boundaryNote),
                       [nil, "Reset early", "Withdrawn by the provider"])
        XCTAssertEqual(section.segments.map(\.pointIDs.count), [1, 2, 1],
                       "a recorded ending closes the run before it, not the one after")
    }

    // MARK: - Selected-point detail (§6.3)

    func testTheDetailCarriesWidthUsedCoverageAndReset() throws {
        let point = try XCTUnwrap(
            quota([claude([HXFix.quotaWindow(.claude, daysBack: 5, hour: 17, used: 87,
                                             readings: 24)])],
                  .tool(.claude)).sections[0].points.first)
        XCTAssertEqual(point.detail.rows.map(\.label), ["Width", "Used", "Coverage", "Reset"])
        XCTAssertEqual(point.detail.rows.map(\.value).prefix(3).map { $0 },
                       ["5-hour", "87% used", "Seen to the reset · 24 readings"])
        XCTAssertTrue(point.detail.title.hasPrefix("Claude · "))
        XCTAssertNil(point.detail.blockLink)
        XCTAssertNil(point.detail.note, "no local row ⇒ no context disclaimer")
    }

    func testAPartialDetailSaysHowLongBeforeTheResetItWasLastSeen() throws {
        let point = try XCTUnwrap(
            quota([claude([HXFix.quotaWindow(.claude, daysBack: 5, used: 62,
                                             lastSeenBefore: 3 * 3600, readings: 6,
                                             completion: .completedPartial)])],
                  .tool(.claude)).sections[0].points.first)
        XCTAssertEqual(point.detail.rows.first { $0.label == "Used" }?.value,
                       "At least 62% used")
        XCTAssertEqual(point.detail.rows.first { $0.label == "Coverage" }?.value,
                       "Last seen \(Fmt.span(seconds: 3 * 3600)) before the reset · 6 readings")
    }

    /// Local work is a day total named as one — a five-hour window sits inside a day, so calling
    /// the day's tokens the window's would overstate it by a factor nobody could check.
    func testLocalWorkIsLabelledAsContextNotCause() throws {
        let point = try XCTUnwrap(
            quota([claude([HXFix.quotaWindow(.claude, daysBack: 0, hour: 12, used: 50)],
                          days: HXFix.days([100_000, 200_000, 900_000]))],
                  .tool(.claude)).sections[0].points.last)
        let local = try XCTUnwrap(point.detail.rows.first { $0.label.hasPrefix("Local work") })
        XCTAssertTrue(local.value.hasPrefix(Fmt.tokens(900_000)))
        XCTAssertEqual(point.detail.note, HistoryDisplay.quotaLocalContextNote)
    }

    func testARecordedBlockInsideTheWindowBecomesATypedLink() throws {
        let window = HXFix.quotaWindow(.claude, daysBack: 5, hour: 17, used: 100, hitLimit: true)
        let firedAt = window.resetsAt.addingTimeInterval(-1800)
        let point = try XCTUnwrap(
            quota([claude([window], blocks: [HXFix.block(at: firedAt, lockout: 1800)])],
                  .tool(.claude)).sections[0].points.first)
        let link = try XCTUnwrap(point.detail.blockLink)
        XCTAssertEqual(link.destination.mode, .hardBlocks)
        XCTAssertEqual(link.destination.provider, .claude)
        XCTAssertTrue(link.destination.banner?.hasPrefix("From quota window · Claude · ") == true)
    }

    // MARK: - Date axis

    private func x(_ date: Date) -> Double {
        HistoryDisplay.quotaX(date, period: HXFix.report([]))
    }

    /// The axis is labelled at the provider's own weekly resets — weekday and date in the
    /// report's calendar — and every other local midnight is a small unlabelled tick. A model
    /// allowance's weekly resets at its own first use and is not the provider's reset.
    func testTicksLabelTheWeeklyResetsAndMarkEveryOtherMidnight() throws {
        let early = HXFix.quotaWindow(.claude, daysBack: 12, hour: 14).resetsAt
        let late = HXFix.quotaWindow(.claude, daysBack: 5, hour: 14).resetsAt
        let model = HXFix.quotaWindow(.claude, daysBack: 8, hour: 9).resetsAt
        let tool = HXFix.tool(.claude, quotaWindows: contiguousFiveHour(count: 3),
                              weeklyLimits: [
                                  HXFix.weeklyLimit(endedAt: early, used: 40),
                                  HXFix.weeklyLimit(.claude, .model(key: "m", name: "Opus"),
                                                    endedAt: model, used: 10),
                                  HXFix.weeklyLimit(endedAt: late, used: 55),
                              ])
        let ticks = quota([tool], .tool(.claude)).sections[0].ticks
        let labelled = ticks.filter { $0.label != nil }
        XCTAssertEqual(labelled.map(\.label), ["Tue Aug 4", "Tue Aug 11"],
                       "one tick per overall reset; the model weekly is not a tick")
        XCTAssertEqual(labelled.map(\.x), [x(early), x(late)])
        XCTAssertEqual(ticks.filter { $0.label == nil }.count, 30,
                       "every local midnight strictly inside the 30 days, unlabelled")
        XCTAssertEqual(ticks.map(\.x), ticks.map(\.x).sorted(), "ordered by x")
    }

    func testAProviderWithNoWeeklyResetTicksAtMondays() {
        let codex = HXFix.tool(.codex, quotaWindows: [
            HXFix.quotaWindow(.codex, daysBack: 4, width: 604_800, used: 40)])
        let ticks = quota([codex], .tool(.codex)).sections[0].ticks
        XCTAssertEqual(ticks.compactMap(\.label),
                       ["Mon Jul 20", "Mon Jul 27", "Mon Aug 3", "Mon Aug 10"])
        XCTAssertEqual(ticks.filter { $0.label == nil }.count, 26,
                       "a Monday midnight is the labelled tick, not a second mark")
    }

    /// The midnight ticks and the day strip are cut on one calendar: with no weekly reset every
    /// tick is a midnight (the Mondays labelled), and those are exactly the whole days' starts
    /// the report carries.
    func testMidnightTicksAreTheDayStripsDayStarts() {
        let days = HXFix.days(Array(repeating: 1, count: 31))
        let tool = HXFix.tool(.claude, days: days, quotaWindows: contiguousFiveHour(count: 3))
        let ticks = quota([tool], .tool(.claude)).sections[0].ticks
        let dayStarts = Set(days.filter { !$0.isPartial }.map { x($0.start) })
        XCTAssertEqual(Set(ticks.map(\.x)), dayStarts)
        XCTAssertEqual(ticks.count, dayStarts.count)
    }

    /// Two labelled ticks closer than a label's width at the chart's scale print one label; the
    /// later one gives way. Both ticks still stand.
    func testACrowdedTickKeepsItsMarkAndDropsItsLabel() {
        let first = HXFix.quotaWindow(.claude, daysBack: 6, hour: 14).resetsAt
        let second = HXFix.quotaWindow(.claude, daysBack: 5, hour: 14).resetsAt
        let tool = HXFix.tool(.claude, quotaWindows: contiguousFiveHour(count: 3),
                              weeklyLimits: [HXFix.weeklyLimit(endedAt: first, used: 40),
                                             HXFix.weeklyLimit(endedAt: second, used: 55)])
        let section = quota([tool], .tool(.claude)).sections[0]
        let ids = section.ticks.filter { $0.label != nil }.map(\.id)
        XCTAssertEqual(ids.count, 2)
        // One day apart is 1/30 of the plot: 20 pt on a 600 pt plot, 80 pt on a 2400 pt one.
        XCTAssertEqual(section.labelledTickIDs(plotWidth: 600), [ids[0]])
        XCTAssertEqual(section.labelledTickIDs(plotWidth: 2400), Set(ids))
    }

    /// A label at the right edge is pulled in to stay on the plot, so the spacing rule judges
    /// the labels where they are drawn: 75 pt apart by tick, two labels at 0.85 and 1.0 on a
    /// 500 pt plot land 39 pt apart and the later one gives way.
    func testTheSpacingRuleJudgesLabelsWhereTheEdgePlacesThem() {
        typealias Section = HistoryExperience.QuotaSection
        let section = Section(
            provider: .claude, title: "", summary: "",
            ticks: [.init(id: "a", x: 0.85, label: "Sat Oct 10"),
                    .init(id: "b", x: 1, label: "Fri Oct 16")])
        XCTAssertEqual(Section.tickLabelCenter(x: 1, plotWidth: 500), 464, "pulled in by half a label")
        XCTAssertEqual(Section.tickLabelCenter(x: 0, plotWidth: 500), 36)
        XCTAssertEqual(section.labelledTickIDs(plotWidth: 500), ["a"])
        XCTAssertEqual(section.labelledTickIDs(plotWidth: 1000), ["a", "b"])
    }

    func testTheValueLabelsComeFromTheModel() {
        let labels = quota([claude(contiguousFiveHour(count: 3))], .tool(.claude))
            .sections[0].valueLabels
        XCTAssertEqual(labels.map(\.label), ["100", "50", "0"])
        XCTAssertEqual(labels.map(\.fraction), [1, 0.5, 0])
        XCTAssertEqual(labels.map(\.prominent), [true, false, true])
    }

    // MARK: - Weekly curves

    private let weekEnd = HXFix.now.addingTimeInterval(-5 * 86_400)

    private func weeklySection(_ limits: [WeeklyLimitOutcome],
                               windows: [QuotaWindowOutcome]? = nil) -> HistoryExperience.QuotaSection {
        quota([HXFix.tool(.claude, quotaWindows: windows ?? contiguousFiveHour(count: 3),
                          weeklyLimits: limits)], .tool(.claude)).sections[0]
    }

    /// A week is drawn from its own readings, each placed by its time and value, oldest first;
    /// readings before the period are not drawn; the mark sits on the last reading and the
    /// ending figure is written there. Nothing joins one week to the next: one curve per week.
    func testAWeekIsACurveThroughItsOwnReadingsInsidePeriod() throws {
        let early = HXFix.readings(endingAt: weekEnd, pcts: [5, 20, 48, 74])
        let before = QuotaWindowOutcome.Reading(at: HXFix.now.addingTimeInterval(-40 * 86_400),
                                                usedPct: 1)
        let limits = [
            HXFix.weeklyLimit(endedAt: weekEnd.addingTimeInterval(-7 * 86_400), used: 30,
                              readings: HXFix.readings(endingAt: weekEnd.addingTimeInterval(-7 * 86_400),
                                                       pcts: [10, 30])),
            HXFix.weeklyLimit(endedAt: weekEnd, used: 74, readings: [before] + early),
        ]
        let section = weeklySection(limits)
        XCTAssertEqual(section.curves.count, 2)
        let curve = try XCTUnwrap(section.curves.last)
        XCTAssertEqual(curve.samples.map(\.x), early.map { x($0.at) }, "the reading before the period is gone")
        XCTAssertEqual(curve.samples.map(\.fraction), [0.05, 0.2, 0.48, 0.74])
        XCTAssertEqual(curve.markIndex, 3)
        XCTAssertEqual(curve.endLabel, "74%")
        XCTAssertFalse(curve.faded)
        XCTAssertNil(curve.boundaryX)
        XCTAssertEqual(curve.samples[2].hoverBody,
                       "**Tue Aug 11, 6:00 am**\n48% used · week ending Tue Aug 11, 12:00 pm")
        let point = try XCTUnwrap(section.weeklyPoints.last)
        XCTAssertEqual(point.id, curve.pointID)
        XCTAssertEqual(point.x, curve.samples[3].x, "the point stands on the mark")
        XCTAssertEqual(point.fraction, 0.74)
        XCTAssertNil(point.inPlaceLabel, "the curve writes its own end label")
        XCTAssertEqual(point.label, "Ended at 74% used")
    }

    /// A week that hit the limit marks the first reading at 100; a partly seen week fades; the
    /// open week ends `So far`; an early ending draws its boundary at the event, after the last
    /// reading the curve stops at.
    func testTheEndOfEachKindOfWeekIsNamed() throws {
        let hitEnd = weekEnd.addingTimeInterval(-14 * 86_400)
        let partialEnd = weekEnd.addingTimeInterval(-7 * 86_400)
        let earlyEnd = weekEnd.addingTimeInterval(2 * 86_400)
        let openEnd = HXFix.now.addingTimeInterval(3 * 86_400)
        let limits = [
            HXFix.weeklyLimit(endedAt: hitEnd, used: 100, hitLimit: true,
                              readings: HXFix.readings(endingAt: hitEnd, pcts: [40, 100, 100])),
            HXFix.weeklyLimit(endedAt: partialEnd, used: 60, gap: 2 * 86_400,
                              readings: HXFix.readings(endingAt: partialEnd.addingTimeInterval(-2 * 86_400),
                                                       pcts: [20, 60])),
            HXFix.weeklyLimit(endedAt: earlyEnd, used: 79, ending: .earlyReset,
                              scheduled: weekEnd.addingTimeInterval(7 * 86_400),
                              readings: HXFix.readings(endingAt: earlyEnd.addingTimeInterval(-60),
                                                       pcts: [50, 79])),
            HXFix.weeklyLimit(endedAt: openEnd, used: 54,
                              readings: HXFix.readings(endingAt: HXFix.now.addingTimeInterval(-3600),
                                                       pcts: [10, 54])),
        ]
        let curves = weeklySection(limits).curves
        XCTAssertEqual(curves.map(\.endLabel), ["100%", "60%", "79%", "So far · 54%"],
                       "the figure alone; the shape, the fading and the boundary say the rest")
        XCTAssertEqual(curves[0].markIndex, 1, "the first reading at the limit")
        XCTAssertEqual(curves.map(\.faded), [false, true, false, false])
        XCTAssertEqual(curves[2].boundaryX, x(earlyEnd))
        XCTAssertLessThan(try XCTUnwrap(curves[2].mark).x, x(earlyEnd), "the curve ends at its last reading")
        XCTAssertEqual(curves[3].mark?.x, x(HXFix.now.addingTimeInterval(-3600)),
                       "the open week ends at its latest reading, never at now")
        XCTAssertTrue(curves[2].samples[1].hoverBody.hasSuffix("· Reset early"))
    }

    /// Readings inside a flat run are not drawn, but both ends of the run are, so the line stays
    /// flat until the value moved rather than ramping across the run; the mark is unchanged.
    /// The hover rests on the nearest kept reading.
    func testRepeatedReadingsAreThinnedToTheEndsOfEachFlatRun() throws {
        let readings = HXFix.readings(endingAt: weekEnd, pcts: [10, 10, 10, 10, 20, 20, 30, 30],
                                      every: 600)
        let section = weeklySection([HXFix.weeklyLimit(endedAt: weekEnd, used: 30,
                                                       readings: readings)])
        let curve = try XCTUnwrap(section.curves.first)
        XCTAssertEqual(curve.samples.map(\.fraction), [0.1, 0.1, 0.2, 0.2, 0.3, 0.3])
        XCTAssertEqual(curve.samples.map(\.x), [0, 3, 4, 5, 6, 7].map { x(readings[$0].at) },
                       "the run of 10s keeps its first and last reading, not the ones between")
        XCTAssertEqual(curve.markIndex, 5, "the mark is still the last reading")
        let inside = try XCTUnwrap(
            HistoryDisplay.quotaHover(section, atX: x(readings[2].at), chart: .weekly))
        XCTAssertEqual(inside.ringFraction, 0.1, "a hover inside the run reads the run's value")
        XCTAssertEqual(inside.cursorX, x(readings[3].at), "at the nearest kept reading")
    }

    /// A five-hour window that resets at the same instant as the weekly is still a dot on the
    /// strip, and selecting one never selects the other.
    func testAShortWindowThatSharesTheWeeklyResetStaysOnTheStrip() throws {
        let short = HXFix.quotaWindow(.claude, daysBack: 5, hour: 12, used: 70)
        let week = HXFix.weeklyLimit(endedAt: short.resetsAt, used: 40)
        let section = quota([HXFix.tool(.claude, quotaWindows: [short], weeklyLimits: [week])],
                            .tool(.claude)).sections[0]
        XCTAssertEqual(section.points.map(\.id), [short.id])
        XCTAssertEqual(section.weeklyPoints.map(\.id), [week.outcome.id])
        XCTAssertNotEqual(short.id, week.outcome.id)
        XCTAssertEqual(section.dayLens(selecting: short.id)?.marks.map(\.id), [short.id])
        XCTAssertNil(section.dayLens(selecting: week.outcome.id))
    }

    /// A model allowance's weekly is not the provider's weekly and draws no curve; a week whose
    /// fixture carries no readings stands as one mark at its last reading.
    func testOnlyTheOverallWeeklyIsDrawnAndABareWeekIsOneMark() throws {
        let section = weeklySection([
            HXFix.weeklyLimit(endedAt: weekEnd, used: 40),
            HXFix.weeklyLimit(.claude, .model(key: "m", name: "Opus"), endedAt: weekEnd, used: 90),
        ])
        XCTAssertEqual(section.curves.count, 1)
        XCTAssertEqual(section.curves[0].samples.count, 1)
        XCTAssertEqual(section.curves[0].samples[0].fraction, 0.4)
        XCTAssertEqual(section.curves[0].endLabel, "40%")
    }

    /// A Codex plan whose only window is weekly: the main windows are the weekly limits, drawn
    /// as curves once, so the strip is empty and absent.
    func testAWeeklyOnlyPlanHasCurvesAndNoStrip() {
        let window = HXFix.quotaWindow(.codex, daysBack: 4, width: 604_800, used: 40)
        let tool = HXFix.tool(.codex, quotaWindows: [window],
                              weeklyLimits: [WeeklyLimitOutcome(limit: .overall, outcome: window)])
        let section = quota([tool], .tool(.codex)).sections[0]
        XCTAssertTrue(section.points.isEmpty)
        XCTAssertNil(section.stripTitle)
        XCTAssertEqual(section.curves.map(\.pointID), [window.id])
        XCTAssertEqual(section.weeklyPoints.map(\.id), [window.id])
        XCTAssertEqual(section.summary, "The one window seen to the end did not hit the limit.")
    }

    /// Over the weekly chart the pointer rests on the nearest recorded reading, ringed where it
    /// was read, and a click there selects that reading's week.
    func testAWeeklyHoverRestsOnTheNearestReadingAndSelectsItsWeek() throws {
        let readings = HXFix.readings(endingAt: weekEnd, pcts: [5, 20, 48, 74])
        let section = weeklySection([HXFix.weeklyLimit(endedAt: weekEnd, used: 74, readings: readings)])
        let hover = try XCTUnwrap(
            HistoryDisplay.quotaHover(section, atX: x(readings[1].at) + 0.001, chart: .weekly))
        XCTAssertEqual(hover.chart, .weekly)
        XCTAssertEqual(hover.pointID, section.weeklyPoints[0].id)
        XCTAssertEqual(hover.cursorX, x(readings[1].at))
        XCTAssertEqual(hover.ringFraction, 0.2)
        XCTAssertEqual(hover.body, section.curves[0].samples[1].hoverBody)
        XCTAssertEqual(hover.id, "\(section.weeklyPoints[0].id)@1")
        XCTAssertEqual(HistoryDisplay.quotaNearestPoint(section, atX: 0.99, chart: .weekly)?.id,
                       section.weeklyPoints[0].id)
        let strip = try XCTUnwrap(HistoryDisplay.quotaHover(section, atX: 0.5))
        XCTAssertEqual(strip.chart, .strip)
        XCTAssertEqual(strip.id, strip.pointID)
    }

    // MARK: - Day lens

    /// The selected window's local day, by the hour: every short window of that day at its
    /// reset with its figure above it, the selected one named, and the hour axis — all the
    /// model's, in the report's calendar.
    func testTheDayLensLaysOutTheSelectedWindowsLocalDayByResetTime() throws {
        let day = contiguousFiveHour(count: 4) // Aug 13, resets at 5, 10, 15 and 20
        let next = HXFix.quotaWindow(.claude, daysBack: 2, hour: 2, used: 30)
        let section = quota([claude(day + [next])], .tool(.claude)).sections[0]
        XCTAssertEqual(section.dayLenses.map(\.id), ["2026-08-13", "2026-08-14"])

        let lens = try XCTUnwrap(section.dayLens(selecting: day[1].id))
        XCTAssertEqual(lens.title, "Aug 13 · 4 windows")
        XCTAssertEqual(lens.selectedID, day[1].id)
        XCTAssertEqual(lens.marks.map(\.id), day.map(\.id))
        XCTAssertEqual(lens.marks.map(\.label), ["62%", "62%", "62%", "62%"])
        for (mark, hour) in zip(lens.marks, [5.0, 10, 15, 20]) {
            XCTAssertEqual(mark.x, hour / 24, accuracy: 1e-9)
        }
        XCTAssertEqual(lens.ticks.compactMap(\.label), ["12 am", "6 am", "12 pm", "6 pm", "12 am"])
        XCTAssertEqual(lens.ticks.count, 9, "a tick every three hours, both midnights included")
        for (tick, hour) in zip(lens.ticks, stride(from: 0.0, through: 24, by: 3)) {
            XCTAssertEqual(tick.x, hour / 24, accuracy: 1e-9)
        }
        let dayStart = day[0].resetsAt.addingTimeInterval(-5 * 3600)
        XCTAssertEqual(lens.periodRange.lowerBound, x(dayStart), accuracy: 1e-9)
        XCTAssertEqual(lens.periodRange.upperBound, x(dayStart.addingTimeInterval(86_400)),
                       accuracy: 1e-9)
        XCTAssertEqual(section.dayLens(selecting: next.id)?.title, "Aug 14 · 1 window")
    }

    /// The figure alone over every ended window, `So far` only on the open one, which stands at
    /// its last reading as it does on the strip. The dot, its fading and the diamond say the rest.
    func testTheLensWritesTheFigureAloneAndSoFarOnTheOpenWindow() throws {
        let ended = HXFix.quotaWindow(.claude, daysBack: 0, hour: 1, used: 87)
        let partial = HXFix.quotaWindow(.claude, daysBack: 0, hour: 6, used: 62,
                                        lastSeenBefore: 3 * 3600, completion: .completedPartial)
        let hit = HXFix.quotaWindow(.claude, daysBack: 0, hour: 11, used: 100, hitLimit: true)
        let open = HXFix.quotaWindow(.claude, daysBack: 0, hour: 16, used: 41,
                                     lastSeenBefore: 4 * 3600, completion: .current)
        let section = quota([claude([ended, partial, hit, open])], .tool(.claude)).sections[0]
        let lens = try XCTUnwrap(section.dayLens(selecting: open.id))
        XCTAssertEqual(lens.title, "Aug 16 · 4 windows")
        XCTAssertEqual(lens.marks.map(\.label), ["87%", "62%", "100%", "So far 41%"])
        XCTAssertEqual(lens.marks[3].x, 0.5, accuracy: 1e-9,
                       "the open window stands at its last reading, noon, not at its 4 pm reset")
    }

    /// A weekly window belongs to no day, and a window of unknown width might be one; neither
    /// has a lens, and neither is counted in a day's lens.
    func testTheLensIsAbsentForAWeekAndForAnUnknownWidth() {
        let week = HXFix.quotaWindow(.claude, daysBack: 4, width: 604_800, used: 40)
        let wideOnStrip = HXFix.quotaWindow(.claude, daysBack: 12, width: 604_800, used: 30)
        let unknown = HXFix.quotaWindow(.claude, daysBack: 6, hour: 5, width: nil)
        let short = HXFix.quotaWindow(.claude, daysBack: 6, hour: 10)
        let tool = HXFix.tool(.claude, quotaWindows: [wideOnStrip, unknown, short, week],
                              weeklyLimits: [.init(limit: .overall, outcome: week)])
        let section = quota([tool], .tool(.claude)).sections[0]
        XCTAssertNil(section.dayLens(selecting: week.id))
        XCTAssertNil(section.dayLens(selecting: wideOnStrip.id))
        XCTAssertNil(section.dayLens(selecting: unknown.id))
        XCTAssertEqual(section.dayLens(selecting: short.id)?.title, "Aug 10 · 1 window")
        XCTAssertEqual(section.dayLenses.count, 1)
    }

    /// On the day the clocks change the hour ticks still stand at the clock's own hours: 6 am is
    /// five hours after midnight when the clocks go forward and seven when they go back, and the
    /// label says `6 am` either way. Belgrade changes on 2026-03-29 and 2026-10-25.
    func testTheLensHoursFollowTheClockAcrossADSTChange() throws {
        var belgrade = Calendar(identifier: .gregorian)
        belgrade.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Belgrade"))
        func lens(daysBack: Double) throws -> HistoryExperience.QuotaDayLens {
            let window = HXFix.quotaWindow(.claude, daysBack: daysBack, hour: 12, used: 50)
            return try XCTUnwrap(HistoryDisplay.quotaDayLenses(
                [window], tool: .claude, period: HXFix.report([]), calendar: belgrade).first)
        }
        let forward = try lens(daysBack: 140) // 2026-03-29, a 23-hour day
        XCTAssertEqual(forward.id, "2026-03-29")
        XCTAssertEqual(forward.ticks.compactMap(\.label), ["12 am", "6 am", "12 pm", "6 pm", "12 am"])
        let forwardLabelled = forward.ticks.filter { $0.label != nil }.map(\.x)
        for (tick, hours) in zip(forwardLabelled, [0.0, 5, 11, 17, 23]) {
            XCTAssertEqual(tick, hours / 23, accuracy: 1e-9)
        }
        XCTAssertEqual(forward.marks[0].x, 13.0 / 23, accuracy: 1e-9,
                       "noon UTC is 2 pm in Belgrade, thirteen hours after that midnight")

        let back = try lens(daysBack: -70) // 2026-10-25, a 25-hour day
        XCTAssertEqual(back.id, "2026-10-25")
        XCTAssertEqual(back.ticks.compactMap(\.label), ["12 am", "6 am", "12 pm", "6 pm", "12 am"])
        let backLabelled = back.ticks.filter { $0.label != nil }.map(\.x)
        for (tick, hours) in zip(backLabelled, [0.0, 7, 13, 19, 25]) {
            XCTAssertEqual(tick, hours / 25, accuracy: 1e-9)
        }
        XCTAssertEqual(back.ticks.count, 9, "every third hour exists on both days")
    }

    /// A click on the strip's axis band finds the day under the pointer and opens it on its
    /// first window; a quiet day opens the nearest day that has one. On the lens itself a click
    /// selects the mark nearest on x.
    func testAClickOnTheAxisBandOpensThatDayOnItsFirstWindow() throws {
        let day = contiguousFiveHour(count: 4) // Aug 13
        let next = HXFix.quotaWindow(.claude, daysBack: 2, hour: 2, used: 30) // Aug 14
        let section = quota([claude(day + [next])], .tool(.claude)).sections[0]
        let noon = HXFix.quotaWindow(.claude, daysBack: 3, hour: 12).resetsAt
        XCTAssertEqual(section.dayLens(atX: x(noon))?.id, "2026-08-13")
        XCTAssertEqual(section.dayLens(atX: x(noon))?.marks.first?.id, day[0].id)
        XCTAssertEqual(section.dayLens(atX: 0)?.id, "2026-08-13", "a quiet day opens the nearest")
        XCTAssertEqual(section.dayLens(atX: 1)?.id, "2026-08-14")
        let midnight = HXFix.quotaWindow(.claude, daysBack: 2, hour: 0).resetsAt
        XCTAssertEqual(section.dayLens(atX: x(midnight))?.id, "2026-08-14",
                       "midnight belongs to the day it starts")

        let lens = try XCTUnwrap(section.dayLens(selecting: day[0].id))
        XCTAssertEqual(lens.nearestMark(atX: 0.4)?.id, day[1].id, "9:36 am is nearest the 10 am reset")
        XCTAssertEqual(lens.nearestMark(atX: 0)?.id, day[0].id)
        XCTAssertEqual(lens.nearestMark(atX: 1)?.id, day[3].id)
    }

    // MARK: - Hover

    func testTheHoverCardNamesTheSpanAndTheResultForEachKindOfWindow() {
        let windows = [
            HXFix.quotaWindow(.claude, daysBack: 5, hour: 6, used: 87),
            HXFix.quotaWindow(.claude, daysBack: 5, hour: 11, used: 62,
                              lastSeenBefore: 3 * 3600, completion: .completedPartial),
            HXFix.quotaWindow(.claude, daysBack: 5, hour: 16, used: 41, completion: .current),
            HXFix.quotaWindow(.claude, daysBack: 4, hour: 2, used: 100, hitLimit: true),
        ]
        let points = quota([claude(windows)], .tool(.claude)).sections[0].points
        XCTAssertEqual(points.map(\.hoverBody), [
            "**Tue Aug 11, 1:00 am – 6:00 am**\nEnded at 87% used",
            "**Tue Aug 11, 6:00 am – 11:00 am**\nReached at least 62% used",
            "**Last reading Tue Aug 11, 4:00 pm**\nSo far 41% used",
            "**Tue Aug 11, 9:00 pm – Wed Aug 12, 2:00 am**\nEnded at 100% used · Hit the limit",
        ])
    }

    /// The pointer anywhere over the plot rests on the nearest window on x, ringed, with the
    /// cursor snapped to its mark — even far from any mark, so the card never goes blank.
    func testHoverResolvesToTheNearestWindow() throws {
        let windows = [
            HXFix.quotaWindow(.claude, daysBack: 3, hour: 5, used: 30),
            HXFix.quotaWindow(.claude, daysBack: 2, hour: 20, used: 70),
        ]
        let section = quota([claude(windows)], .tool(.claude)).sections[0]

        let nearFirst = try XCTUnwrap(
            HistoryDisplay.quotaHover(section, atX: section.points[0].x - 0.01))
        XCTAssertEqual(nearFirst.pointID, section.points[0].id)
        XCTAssertEqual(nearFirst.cursorX, section.points[0].x, "the cursor snaps to the mark")
        XCTAssertEqual(nearFirst.body, section.points[0].hoverBody)

        let farLeft = try XCTUnwrap(HistoryDisplay.quotaHover(section, atX: 0))
        XCTAssertEqual(farLeft.pointID, section.points[0].id, "the nearest, however far")

        XCTAssertEqual(HistoryDisplay.quotaNearestPoint(section, atX: 1)?.id,
                       section.points[1].id, "a click at the right edge selects the last window")
    }

    /// A past window is never a link's end: a block inside its time links nowhere, and its own
    /// detail carries no block link; an own window's links are what they were.
    func testLinksUseOwnWindowsOnly() throws {
        let own = HXFix.quotaWindow(.codex, daysBack: 2, used: 100, hitLimit: true)
        let past = HXFix.pastWindow(daysBack: 20, used: 100, hitLimit: true)
        let ownBlock = HXFix.block(at: own.resetsAt.addingTimeInterval(-1_800), lockout: 1_800)
        let pastBlock = HXFix.block(at: past.outcome.resetsAt.addingTimeInterval(-1_800),
                                    lockout: 1_800)
        let tool = HXFix.tool(.codex, limitBlocks: [pastBlock, ownBlock], quotaWindows: [own],
                              pastLimits: .init(windows: [past]))
        let report = HXFix.report([tool])
        XCTAssertNil(HistoryDisplay.blockWindowLink(pastBlock, tool: .codex, report: tool,
                                                    period: report, calendar: HXFix.utcCalendar))
        let link = try XCTUnwrap(HistoryDisplay.blockWindowLink(
            ownBlock, tool: .codex, report: tool, period: report, calendar: HXFix.utcCalendar))
        XCTAssertEqual(link.destination.quotaWindowID, own.id)
        let section = try XCTUnwrap(quota([tool], .tool(.codex)).sections.first)
        XCTAssertNil(section.points.first { $0.id == past.outcome.id }?.detail.blockLink)
        XCTAssertNotNil(section.points.first { $0.id == own.id }?.detail.blockLink)
    }

    func testNoNewQuotaCopyNamesPollingInternals() {
        let open = HXFix.quotaWindow(.claude, daysBack: 0, hour: 15, used: 41,
                                     lastSeenBefore: 4 * 3600, completion: .current)
        let tool = HXFix.tool(.claude, quotaWindows: contiguousFiveHour(count: 3) + [open],
                              weeklyLimits: [HXFix.weeklyLimit(
                                  endedAt: HXFix.now.addingTimeInterval(-5 * 86_400), used: 40)])
        let page = quota([tool], .tool(.claude))
        for string in HXFix.allStrings(of: page) {
            XCTAssertNil(UserCopyRules.pollingWord(in: string), "copy ban in: \(string)")
        }
    }
}
