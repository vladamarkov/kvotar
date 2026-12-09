import AppKit
import SwiftUI
import XCTest
import KvotarCore
@testable import KvotarUI

/// The owner's hands-on review of the compact popover (item 14): the Usage breakdown header's
/// dates and help, the estimate grammar, and a calm week whose recent burn projects a stop.
final class CompactPopoverRevisionTests: XCTestCase {

    // MARK: Fixtures

    private static func local(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0,
                              _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day,
                                                   hour: hour, minute: minute))!
    }

    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func utcDate(_ month: Int, _ day: Int, _ hour: Int = 0, year: Int = 2026) -> Date {
        utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func report(_ tool: Tool, now: Date) -> DailyLocalReport {
        DailyLocalReport(tool: tool, dayStart: Calendar.current.startOfDay(for: now),
                         readUntil: now, totalTokens: 12_000, sessionCount: 2,
                         cacheHitRatio: 0.5,
                         projects: [.init(name: "/Users/u/sample", tokens: 12_000, models: [],
                                          latestEventAt: now, value: 0.4)],
                         lastEventAt: now, value: 0.4)
    }

    /// A weekly reading: a five-hour primary and a weekly resetting at `weeklyReset`.
    private func weeklyReading(_ tool: Tool, now: Date, weeklyReset: Date?) -> QuotaSnapshot {
        QuotaSnapshot(tool: tool, primaryUsedPct: 20,
                      primaryResetsAt: now.addingTimeInterval(3 * 3600),
                      primaryWindowSeconds: 18_000,
                      secondaryUsedPct: 30, secondaryResetsAt: weeklyReset,
                      secondaryWindowSeconds: tool == .codex ? 604_800 : nil,
                      rateLimitReached: false, source: tool == .claude ? .oauth : .appServerRPC,
                      planType: "pro")
    }

    private func weekSection(_ period: LocalReportPeriod, span: LocalPeriodSpan, tool: Tool = .claude,
                             now: Date, weeklyReset: Date?) -> LocalActivitySection {
        let r = report(tool, now: now)
        let reports = PeriodReports(
            entries: [period: PeriodReportEntry(state: .read(.available(r)), span: span)],
            reading: ReadingSpans(reading: 1, spans: [period: span], validUntil: nil))
        return DisplayFormatter.localActivitySection(
            tool: tool, report: .available(r), attribution: nil,
            snapshot: weeklyReading(tool, now: now, weeklyReset: weeklyReset),
            period: period, periodReports: reports, now: now)
    }

    // MARK: 1. The header's dates

    /// `This week` runs through the weekly quota's known reset — not to the read instant, and not
    /// a Monday–Sunday week.
    func testThisWeekShowsTheQuotaCycleThroughItsReset() {
        let start = Self.local(2026, 12, 10, 9)
        let now = Self.local(2026, 12, 12, 15)
        let reset = Self.local(2026, 12, 17, 9)
        let s = weekSection(.thisWeek, span: .interval(DateInterval(start: start, end: now)),
                            now: now, weeklyReset: reset)
        XCTAssertEqual(s.headerDates?.text, "Dec 10–17")
        XCTAssertEqual(s.headerDates?.spoken, "December 10 to December 17")
        XCTAssertEqual(s.spokenTitle, "Usage breakdown, This week, December 10 to December 17")
        // The History title is unchanged: an open week has no dates there.
        XCTAssertNil(s.titleDates)
    }

    /// An ordinary recorded seven-day `Last week` is dated too, its last day the reset's day.
    func testAnOrdinaryLastWeekIsDated() {
        let start = Self.local(2026, 12, 3, 9)
        let end = Self.local(2026, 12, 10, 9)
        let now = Self.local(2026, 12, 12, 15)
        let s = weekSection(.lastWeek, span: .interval(DateInterval(start: start, end: end)),
                            now: now, weeklyReset: Self.local(2026, 12, 17, 9))
        XCTAssertEqual(s.headerDates?.text, "Dec 3–10")
        XCTAssertNil(s.titleDates, "History keeps its undated full week")
    }

    /// An assumed `Last week` across two months names both months, and the help says it is
    /// assumed, with the same dates.
    func testAnAssumedLastWeekAcrossMonthsIsDatedAndSaidToBeAssumed() {
        let start = Self.local(2026, 11, 28)
        let end = Self.local(2026, 12, 5)
        let now = Self.local(2026, 12, 6, 12)
        let s = weekSection(.lastWeek, span: .assumed(DateInterval(start: start, end: end)),
                            now: now, weeklyReset: Self.local(2026, 12, 12))
        XCTAssertEqual(s.headerDates?.text, "Nov 28–Dec 4", "midnight ends the day before")
        XCTAssertEqual(s.headerDates?.spoken, "November 28 to December 4")
        let card = try? XCTUnwrap(s.titleCard)
        XCTAssertTrue(card?.contains("assumed") == true, card ?? "")
        XCTAssertTrue(card?.contains("Nov 28–Dec 4") == true, card ?? "")
    }

    /// Unknown bounds are never dated, and a reset that is not after the start dates nothing.
    func testUnknownBoundsAreNotDated() {
        let now = Self.local(2026, 12, 12, 15)
        let s = weekSection(.thisWeek, span: .unknownBounds, now: now,
                            weeklyReset: Self.local(2026, 12, 17, 9))
        XCTAssertNil(s.headerDates)
        XCTAssertNil(DisplayFormatter.breakdownHeaderDates(
            period: .thisWeek, span: DateInterval(start: utcDate(12, 10), end: utcDate(12, 11)),
            weeklyReset: utcDate(12, 9), calendar: utc))
        XCTAssertNil(DisplayFormatter.breakdownHeaderDates(
            period: .thisWeek, span: nil, weeklyReset: utcDate(12, 17), calendar: utc))
        for period in [LocalReportPeriod.today, .fiveHour, .thisMonth] {
            XCTAssertNil(DisplayFormatter.breakdownHeaderDates(
                period: period, span: DateInterval(start: utcDate(12, 10), end: utcDate(12, 11)),
                weeklyReset: utcDate(12, 17), calendar: utc))
        }
    }

    /// Short, same-day and year-crossing weeks keep the inclusive-day rule.
    func testShortSameDayAndYearCrossingWeeks() {
        func dates(_ start: Date, _ end: Date, _ period: LocalReportPeriod = .lastWeek,
                   reset: Date? = nil) -> LocalActivitySection.HeaderDates? {
            DisplayFormatter.breakdownHeaderDates(period: period,
                                                  span: DateInterval(start: start, end: end),
                                                  weeklyReset: reset, calendar: utc)
        }
        XCTAssertEqual(dates(utcDate(12, 3, 10), utcDate(12, 4, 8))?.text, "Dec 3–4")
        XCTAssertEqual(dates(utcDate(12, 3, 10), utcDate(12, 3, 18))?.text, "Dec 3")
        XCTAssertEqual(dates(utcDate(12, 3, 10), utcDate(12, 4))?.text, "Dec 3",
                       "a week ending at midnight does not reach the next day")
        let crossing = dates(utcDate(12, 29, 9), utcDate(1, 5, 9, year: 2027))
        XCTAssertEqual(crossing?.text, "Dec 29–Jan 5")
        XCTAssertEqual(crossing?.spoken, "December 29, 2026 to January 5, 2027")
    }

    /// The dates sit on the title row: at 340 pt the section is exactly as tall with the widest
    /// range as without one, so the period switch below never moves.
    @MainActor
    func testTheDatesNeverPushThePeriodSwitchDown() {
        let start = Self.local(2026, 11, 28, 9)
        let now = Self.local(2026, 12, 1, 15)
        let dated = weekSection(.thisWeek, span: .interval(DateInterval(start: start, end: now)),
                                now: now, weeklyReset: Self.local(2026, 12, 5, 9))
        XCTAssertEqual(dated.headerDates?.text, "Nov 28–Dec 5")
        // The same week and projects, with no reset known: no dates.
        let undated = weekSection(.thisWeek, span: .interval(DateInterval(start: start, end: now)),
                                  now: now, weeklyReset: nil)
        XCTAssertNil(undated.headerDates)
        XCTAssertEqual(undated.projects, dated.projects)

        func height(_ section: LocalActivitySection) -> (total: CGFloat, title: CGFloat) {
            let vm = AppViewModel.previewModel()
            let view = LocalActivitySectionView(section: section)
                .environment(\.explanationContext, ExplanationContext(tool: .claude))
                .environmentObject(vm)
                .frame(width: 340)
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: 340, height: 600)
            hosting.layoutSubtreeIfNeeded()
            let title = NSHostingView(rootView: DisclosureHeader(
                title: LocalActivitySection.disclosureTitle, titleLineLimit: 1,
                isExpanded: true, toggle: {}) {
                    Text(section.headerDates?.text ?? "").font(.caption).lineLimit(1).fixedSize()
                }.frame(width: 312))
            return (hosting.fittingSize.height, title.fittingSize.height)
        }
        let a = height(dated)
        let b = height(undated)
        XCTAssertEqual(a.total, b.total, accuracy: 0.5)
        XCTAssertEqual(a.title, b.title, accuracy: 0.5)
        XCTAssertLessThan(a.title, 24, "one line")
    }

    // MARK: 5. Help on every period

    /// Every period of both providers has help on the title, and a week's help matches the view.
    func testEveryPeriodHasHelpThatMatchesTheView() {
        for tool in [Tool.claude, .codex] {
            for period in [LocalReportPeriod.today, .fiveHour, .thisMonth] {
                XCTAssertNotNil(ExplanationRegistry.breakdownTitleCard(period: period, tool: tool))
            }
        }
        let claudeProduct = ExplanationRegistry.breakdownWeekCard(
            period: .thisWeek, tool: .claude, dates: "Dec 10–17", assumed: false, view: .product)!
        XCTAssertTrue(claudeProduct.contains("Dec 10–17"))
        XCTAssertTrue(claudeProduct.contains("percent of the whole weekly limit"))
        XCTAssertTrue(claudeProduct.contains("recorded on this Mac"))
        XCTAssertLessThan(claudeProduct.range(of: "By product")!.lowerBound,
                          claudeProduct.range(of: "By project")!.lowerBound,
                          "the selected view is explained first")
        let claudeProject = ExplanationRegistry.breakdownWeekCard(
            period: .thisWeek, tool: .claude, dates: nil, assumed: false, view: .project)!
        XCTAssertLessThan(claudeProject.range(of: "By project")!.lowerBound,
                          claudeProject.range(of: "By product")!.lowerBound)
        let codexWeek = ExplanationRegistry.breakdownWeekCard(
            period: .lastWeek, tool: .codex, dates: "Dec 3–10", assumed: false, view: .product)!
        XCTAssertTrue(codexWeek.contains("OpenAI's report for that finished week"))
        XCTAssertTrue(codexWeek.contains("percent of that week's limit"))
        // No split on screen: the card names no provider split.
        for tool in [Tool.claude, .codex] {
            for period in [LocalReportPeriod.thisWeek, .lastWeek] {
                let card = ExplanationRegistry.breakdownWeekCard(
                    period: period, tool: tool, dates: nil, assumed: false, view: nil)!
                XCTAssertFalse(card.contains("By product"), card)
                XCTAssertFalse(card.contains("Anthropic"), card)
                XCTAssertFalse(card.contains("OpenAI"), card)
                XCTAssertTrue(card.contains("on this Mac"), card)
                XCTAssertNil(UserCopyRules.pollingWords.first { card.lowercased().contains($0) })
            }
        }
    }

    // MARK: 3. The estimate grammar

    func testEstimatesRoundByMagnitude() {
        XCTAssertEqual(Fmt.estimatedSpan(38), "38m")
        XCTAssertEqual(Fmt.estimatedSpan(5 * 60 + 59), "5h59m")
        XCTAssertEqual(Fmt.estimatedSpan(6 * 60), "6h")
        XCTAssertEqual(Fmt.estimatedSpan(13 * 60 + 20), "13h")
        XCTAssertEqual(Fmt.estimatedSpan(13 * 60 + 40), "14h")
        XCTAssertEqual(Fmt.estimatedSpan(47 * 60 + 40), "48h")
        XCTAssertEqual(Fmt.estimatedSpan(48 * 60), "2 days")
        XCTAssertEqual(Fmt.estimatedSpan(79 * 60 + 59), "3 days")
        XCTAssertEqual(Fmt.approxSpan(116), "~1h56m")
        XCTAssertEqual(Fmt.approxSpan(13 * 60), "~13h")
        XCTAssertEqual(Fmt.approxSpan(4 * 1_440), "about 4 days")
        let now = utcDate(12, 9, 6)
        XCTAssertEqual(Fmt.estimatedStop(116, from: now), "in ~1h56m")
        XCTAssertEqual(Fmt.estimatedStop(13 * 60, from: now), "in ~13h")
        XCTAssertEqual(Fmt.estimatedStop(79 * 60 + 59, from: now),
                       "around \(Fmt.monthDay(now.addingTimeInterval((79 * 60 + 59) * 60)))")
    }

    /// From 48 hours a warning names the stop's date once, and line 2 does not restate it.
    func testALongRunwayWarningNamesTheDateOnce() {
        let now = LongLimitFixture.now
        let snapshot = QuotaSnapshot(tool: .codex, primaryUsedPct: 30,
                                     primaryResetsAt: now.addingTimeInterval(5.9 * 86_400),
                                     primaryWindowSeconds: 604_800,
                                     secondaryUsedPct: nil, secondaryResetsAt: nil,
                                     rateLimitReached: false, source: .appServerRPC,
                                     planType: "pro")
        let forecast = Forecast(tool: .codex, tier: .fullRunway, runwayMinutes: 79 * 60 + 59,
                                burnRatePerMin: 70.0 / (79 * 60 + 59), isEstimate: false,
                                pollCount: 10)
        let v = DisplayFormatter.headerVerdict(tool: .codex, state: .elevated, snapshot: snapshot,
                                               forecast: forecast, now: now)!
        let date = Fmt.monthDay(now.addingTimeInterval((79 * 60 + 59) * 60))
        XCTAssertEqual(v.line1, "Won't make it — slow down or you'll stop around \(date)")
        XCTAssertFalse(v.line1.contains("~"))
        XCTAssertFalse(v.line2?.contains(date) ?? false, v.line2 ?? "")
        XCTAssertFalse(v.line2?.contains("stops") ?? false, v.line2 ?? "")
        XCTAssertEqual(v.anatomy.flatMap { a in a.rows.first { $0.label == "Runway at this burn" } }?.value,
                       "Stops around \(date)")
    }

    // MARK: 4. A calm week whose recent burn projects a stop

    /// The owner's screenshot: Codex Pro, 81 % of a seven-day primary left, a calm week, and the
    /// recent rate projecting a stop days before the reset. The overview states the percentage
    /// and the reset once, with no green "Won't make it"; Forecast details keeps the projection
    /// in conditional words.
    func testACalmWeekKeepsItsProjectionInForecastDetails() {
        let now = LongLimitFixture.now
        let reset = now.addingTimeInterval(6.6 * 86_400)
        let snapshot = QuotaSnapshot(tool: .codex, primaryUsedPct: 19, primaryResetsAt: reset,
                                     primaryWindowSeconds: 604_800, secondaryUsedPct: nil,
                                     secondaryResetsAt: nil, rateLimitReached: false,
                                     source: .appServerRPC, planType: "pro")
        let runway = 79.0 * 60 + 59
        let forecast = Forecast(tool: .codex, tier: .fullRunway, runwayMinutes: runway,
                                burnRatePerMin: 81 / runway, isEstimate: false, pollCount: 10)
        let state = DisplayFormatter.codex(state: .healthy, snapshot: snapshot, forecast: forecast,
                                           pollAsOf: now.addingTimeInterval(-30), now: now)
        let h = try! XCTUnwrap(state.header)
        XCTAssertEqual(h.heroText, "81%")
        XCTAssertNil(h.verdict, "no green Won't make it, and no reassurance either")
        let resetDate = Fmt.monthDay(reset)
        XCTAssertEqual(h.heroDetails.map(\.text), ["Resets \(resetDate)"])
        let details = try! XCTUnwrap(h.details)
        XCTAssertEqual(details.title, DetailsDisclosure.forecastTitle)
        let stop = Fmt.monthDay(now.addingTimeInterval(runway * 60))
        XCTAssertEqual(details.anatomy?.comparison,
                       "At the recent usage rate, quota could run out around \(stop).")
        let everything = ([h.verdict?.line1, h.verdict?.line2, state.recommendation]
                          + h.heroDetails.map(\.text)
                          + (details.anatomy?.rows.map(\.value) ?? [])
                          + [details.anatomy?.comparison, details.anatomy?.flip])
            .compactMap { $0 }.joined(separator: "\n")
        XCTAssertFalse(everything.contains("Won't make it"), everything)
        XCTAssertFalse(everything.contains("On pace"), everything)
        XCTAssertFalse(everything.contains("Safe"), everything)
        XCTAssertEqual(everything.components(separatedBy: resetDate).count - 1, 2,
                       "the reset once on the overview, once in the details' evidence")
        // The menu bar is not this change's: still the percentage, no runway slot.
        let bar = DisplayFormatter.toolMenuBar(tool: .codex, state: .healthy, snapshot: snapshot,
                                               forecast: forecast, now: now)
        XCTAssertEqual(bar.percentText, "81%")
        XCTAssertFalse(bar.timeSlot?.contains("◔") ?? false, bar.timeSlot ?? "")
    }

    /// The approved weekly alerts are untouched: an amber weekly-only week keeps its verdict.
    func testAnAmberWeekKeepsItsWarning() {
        let fixture = LongLimitFixture.codexWeeklyOnlyAmber
        let h = fixture.codex.header
        XCTAssertNotNil(h?.verdict)
        XCTAssertNil(h?.projection)
    }

    // MARK: 5. A weekly-only plan's warning explains its own week

    /// The seven-day primary's amber and red leads show the week's own evidence in Forecast
    /// details — used against elapsed, its own reset — from the assessment the lead was chosen
    /// from, with no secondary reported. No row compares the week with itself, and no stop clock
    /// is invented: the weekly warning has no runway to state.
    func testAWeeklyOnlyWarningExplainsItsOwnWeek() throws {
        // Amber at 85 %, under the 90 % line: the pace rows and the points-ahead sentence.
        // Red at 91 %, past the line: the line row too, and the week-catches-up flip.
        let amberRows = ["Weekly used", "Week elapsed", "Even pace would be", "Weekly resets"]
        let redRows = ["Weekly used", "Nearly-spent line", "Week elapsed", "Even pace would be",
                       "Weekly resets"]
        let cases: [(LongLimitFixture, StatusDot, [String], [String], String, String)] = [
            (.codexWeeklyOnlyAmber, .amber, amberRows, ["85%", "77% · day 6 of 7", "77% used"],
             "You've used 85% of the week with 77% of it gone — 8 points ahead of even pace.",
             "Reads *on pace* again once the calendar catches up. 15% left is about 9% a day."),
            (.codexWeeklyOnlyRed, .red, redRows, ["91%", "90% used", "43% · day 4 of 7", "43% used"],
             "Weekly is at 91%, past the 90% line, with 43% of the week gone — at this pace it "
                + "runs out before the reset.",
             "Clears once the week catches up with the usage, or at the reset on "),
        ]
        for (fixture, colour, labels, values, comparison, flipPrefix) in cases {
            XCTAssertNil(fixture.snapshot.secondaryUsedPct, fixture.name)
            let h = try XCTUnwrap(fixture.codex.header, fixture.name)
            let verdict = try XCTUnwrap(h.verdict, fixture.name)
            XCTAssertEqual(verdict.colour, colour, fixture.name)
            let reset = Fmt.monthDay(try XCTUnwrap(fixture.snapshot.primaryResetsAt))
            let details = try XCTUnwrap(h.details, fixture.name)
            XCTAssertEqual(details.title, DetailsDisclosure.forecastTitle, fixture.name)
            let anatomy = try XCTUnwrap(details.anatomy, fixture.name)
            XCTAssertEqual(anatomy.rows.map(\.label), labels, fixture.name)
            XCTAssertEqual(anatomy.rows.map(\.value), values + [reset], fixture.name)
            XCTAssertEqual(anatomy.comparison, comparison, fixture.name)
            let flip = try XCTUnwrap(anatomy.flip, fixture.name)
            XCTAssertTrue(flip.hasPrefix(flipPrefix), flip)
            let text = (anatomy.rows.flatMap { [$0.label, $0.value] }
                        + [anatomy.comparison, flip].compactMap { $0 }).joined(separator: "\n")
            for word in ["5-hour", "not the driver", "isn't the problem", "Runway", "Stops",
                         "stops", "Burn"] {
                XCTAssertFalse(text.contains(word), "\(fixture.name): \(word) in \(text)")
            }
            XCTAssertNil(h.projection, fixture.name)
        }
    }
}
