import XCTest
import KvotarCore
@testable import KvotarUI

/// Hard blocks, the day detail, the links and the recap reading the stop record
/// (docs/spec/history.md, "Hard blocks read the stop record"; rulings of 2026-12-15): a row says
/// only what Kvotar saw, totals add known lengths only, and a stop that continued on usage credits
/// is a row and nothing else.
final class HistoryExperienceStopRecordTests: XCTestCase {

    private func pages(_ tools: [HistoryReport.ToolReport],
                       _ provider: HistoryExperience.Provider = .tool(.claude))
        -> HistoryExperience.ProviderPages {
        HXFix.pages(tools, provider)
    }

    private func claude(_ blocks: [HistoryReport.LimitBlock], watching: Date? = nil,
                        firstRun: Date? = HXFix.now.addingTimeInterval(-27 * 86_400),
                        days: [HistoryReport.Day] = [],
                        workByHour: [Int] = [],
                        quotaWindows: [QuotaWindowOutcome] = []) -> HistoryReport.ToolReport {
        HXFix.tool(.claude, limitBlocks: blocks, watchingSince: watching, days: days,
                   workByHour: workByHour, quotaWindows: quotaWindows, firstRunAt: firstRun)
    }

    // MARK: - The plan's picture

    func testThePlansPictureOfARecord() {
        let watching = HXFix.now.addingTimeInterval(-27 * 86_400)
        let page = pages([claude(HXFix.recordBlocks, watching: watching)]).hardBlocks
        let d14 = HXFix.at(daysBack: 2, hour: 15, minute: 34)
        let d12 = HXFix.at(daysBack: 4, hour: 11, minute: 2)
        let d10 = HXFix.at(daysBack: 6, hour: 9, minute: 5)
        let d03 = HXFix.at(daysBack: 13, hour: 16, minute: 40)
        XCTAssertEqual(page.conclusion, "3 recorded blocks · last \(Fmt.monthDay(d14)).",
                       "the stop on usage credits is a row, not a block in the count")
        XCTAssertEqual(page.consequence?.label, "Known consequence")
        XCTAssertEqual(page.consequence?.figure, "closed about 1h 26m")
        XCTAssertEqual(page.consequence?.caption, "Length known for 1 of 3 blocks.")
        XCTAssertEqual(page.rows.map(\.row.label), [
            "\(Fmt.monthDay(d14)) · 5-hour · \(Fmt.clock(d14))",
            "\(Fmt.monthDay(d12)) · 5-hour · \(Fmt.clock(d12))",
            "\(Fmt.monthDay(d10)) · Weekly · already under way at \(Fmt.clock(d10))",
            "\(Fmt.monthDay(d03)) · Monthly · \(Fmt.clock(d03))",
        ])
        XCTAssertEqual(page.rows.map(\.row.value), [
            "closed about 1h 26m", "limit spent · continued on usage credits",
            "length unknown", "length unknown",
        ])
        XCTAssertEqual(page.rows.map(\.warn), [false, false, true, true],
                       "an unknown length is flagged, never read as zero")
        XCTAssertEqual(page.coverageNote,
                       "Recorded since \(Fmt.monthDay(watching)), when Kvotar began watching. "
                       + "An unknown length does not mean zero.")
        XCTAssertFalse(HXFix.allStrings(of: page).contains { $0.contains("Notify me") },
                       "blocks no longer depend on a notification switch")
    }

    // MARK: - Rows

    func testStillClosedAndSummedClosings() {
        let first = HXFix.at(daysBack: 3, hour: 23, minute: 30)
        let open = HXFix.recorded([
            HXFix.closing(at: first, length: .known(seconds: 1_200)),
            HXFix.closing(at: first.addingTimeInterval(5_400), length: .stillClosed),
        ])
        let summed = HXFix.recorded([
            HXFix.closing(at: first.addingTimeInterval(-86_400), length: .known(seconds: 1_200)),
            HXFix.closing(at: first.addingTimeInterval(-80_000), length: .known(seconds: 2_400)),
        ])
        XCTAssertEqual(HistoryDisplay.blockRow(open).value, "still closed")
        XCTAssertEqual(HistoryDisplay.blockRow(summed).value, "closed about 1h")
        XCTAssertFalse(HistoryDisplay.blockRowWarns(open))
        // An old row beside them keeps its own grammar.
        let old = HXFix.block(at: first.addingTimeInterval(-3 * 86_400), lockout: 3600)
        XCTAssertEqual(HistoryDisplay.blockRow(old).value, "locked out 1h")
    }

    // MARK: - Known consequence

    func testOldRowsCountAsNotKnownOnceTheRecordHasAStop() {
        let old = HXFix.block(at: HXFix.at(daysBack: 20, hour: 10), lockout: 7_200)
        let new = HXFix.recorded([HXFix.closing(at: HXFix.at(daysBack: 2, hour: 10),
                                                length: .known(seconds: 1_800))])
        let page = pages([claude([old, new])]).hardBlocks
        XCTAssertEqual(page.consequence?.figure, "closed about 30m",
                       "a lockout and an observed length are never added")
        XCTAssertEqual(page.consequence?.caption, "Length known for 1 of 2 blocks.")

        let none = pages([claude([HXFix.recorded([HXFix.closing(
            at: HXFix.at(daysBack: 2, hour: 10), length: .unknown)])])]).hardBlocks
        XCTAssertEqual(none.consequence?.figure, "Unknown")
        XCTAssertEqual(none.consequence?.caption, "No length is known.")

        let two = HXFix.recorded([HXFix.closing(at: HXFix.at(daysBack: 3, hour: 9),
                                                length: .known(seconds: 7_200))])
        let all = pages([claude([new, two])]).hardBlocks
        XCTAssertEqual(all.consequence?.figure, "closed about 2h 30m")
        XCTAssertEqual(all.consequence?.caption,
                       "Length known for all 2 blocks. Longest 2h on "
                       + "\(Fmt.monthDay(HXFix.at(daysBack: 3, hour: 9))).")

        let onlyCredits = pages([claude([HXFix.recorded([], startedAt: HXFix.at(daysBack: 2,
                                                                              hour: 9))])])
        XCTAssertNil(onlyCredits.hardBlocks.consequence, "nothing counted, no card")
        XCTAssertEqual(onlyCredits.hardBlocks.conclusion,
                       "No recorded hard blocks in the last 30 days.")
        XCTAssertEqual(onlyCredits.hardBlocks.rows.count, 1, "but the row is listed")
    }

    /// The cutover: an old row with a recovered lockout beside a recorded stop on usage credits
    /// throughout. The slice holds a recorded stop, so the card and the recap use observed
    /// lengths; only the old row counts, and its lockout is never a length.
    func testTheCutoverDecidesTheKindOfTimeFromTheWholeSlice() {
        let days = HXFix.days(Array(repeating: 100_000, count: 14))
        let old = HXFix.block(at: HXFix.dayStart(index: 1, of: 14).addingTimeInterval(10 * 3600),
                              lockout: 7_200)
        let credits = HXFix.recorded([], startedAt: HXFix.dayStart(index: 3, of: 14)
            .addingTimeInterval(14 * 3600))
        let codex = HXFix.tool(.codex, limitBlocks: [], days: days)
        for (name, provider, tools) in [
            ("one provider", HistoryExperience.Provider.tool(.claude),
             [claude([old, credits], days: days)]),
            ("All", .all, [claude([old, credits], days: days), codex]),
        ] {
            let page = pages(tools, provider).hardBlocks
            XCTAssertEqual(page.consequence?.figure, "Unknown", name)
            XCTAssertEqual(page.consequence?.caption, "No length is known.", name)
            let week = HXFix.experience(tools).recap.weeks[0]
            XCTAssertEqual(week.lead.grounding, "How long access was closed is not known.", name)
            XCTAssertEqual(week.action?.evidence, "How long access was closed is not known.", name)
        }
        // Only old rows: today's texts stand.
        let oldOnly = [claude([old], days: days)]
        XCTAssertEqual(pages(oldOnly).hardBlocks.consequence?.caption, "The reset was recovered.")
        XCTAssertEqual(HXFix.experience(oldOnly).recap.weeks[0].lead.grounding, "Known lockout 2h.")
    }

    /// While the latest block is still closed and no length is known, the card says so; with a
    /// known length, nothing changes.
    func testTheSummaryWhileABlockIsGoingOn() {
        let going = HXFix.recorded([HXFix.closing(at: HXFix.at(daysBack: 0, hour: 9),
                                                  length: .stillClosed)])
        let lone = pages([claude([going])]).hardBlocks.consequence
        XCTAssertEqual(lone?.figure, "Still closed")
        XCTAssertEqual(lone?.caption, "Its length is not known yet.")

        let unknown = HXFix.recorded([HXFix.closing(at: HXFix.at(daysBack: 3, hour: 9),
                                                    length: .unknown)])
        let several = pages([claude([unknown, going])]).hardBlocks.consequence
        XCTAssertEqual(several?.figure, "Still closed")
        XCTAssertEqual(several?.caption, "No length is known yet.")

        let earlierGoing = HXFix.recorded([HXFix.closing(at: HXFix.at(daysBack: 4, hour: 9),
                                                         length: .stillClosed)])
        XCTAssertEqual(pages([claude([earlierGoing, unknown])]).hardBlocks.consequence?.figure,
                       "Unknown", "the latest block is not the one still closed")

        let known = HXFix.recorded([HXFix.closing(at: HXFix.at(daysBack: 3, hour: 9),
                                                  length: .known(seconds: 1_800))])
        let some = pages([claude([known, going])]).hardBlocks.consequence
        XCTAssertEqual(some?.figure, "closed about 30m")
        XCTAssertEqual(some?.caption, "Length known for 1 of 2 blocks.")
    }

    // MARK: - On usage credits throughout

    func testAStopOnUsageCreditsStaysOutOfEverythingButTheList() throws {
        let at = HXFix.at(daysBack: 4, hour: 14)
        let window = HXFix.quotaWindow(.claude, daysBack: 4, hour: 17, used: 100, hitLimit: true)
        let credits = HXFix.recorded([], startedAt: at)
        let tool = claude([credits], days: HXFix.days([0, 400_000, 900_000, 100_000, 50_000]),
                          workByHour: (0..<24).map { _ in 1_000 }, quotaWindows: [window])
        let all = pages([tool])
        XCTAssertNil(all.hardBlocks.chart, "no mark on the hour chart")
        XCTAssertNil(all.hardBlocks.patternNote)
        // Ruling 29 d: no credit spending rose while it held, so credits were only available.
        XCTAssertEqual(all.hardBlocks.rows.first?.row.value,
                       "limit spent · usage credits were available")
        // The window around the stop is drawn, so the missing link is the rule's doing.
        let point = try XCTUnwrap(all.quota.sections.first?.points.first)
        XCTAssertNil(point.detail.blockLink, "no Recorded block link")
        let recap = HXFix.experience([HXFix.tool(.claude,
                                                 limitBlocks: [HXFix.recorded([],
                                                     startedAt: HXFix.dayStart(index: 2, of: 14)
                                                         .addingTimeInterval(14 * 3600))],
                                                 days: HXFix.days(Array(repeating: 100_000,
                                                                        count: 14)))]).recap
        XCTAssertNotEqual(recap.weeks.first?.lead.eyebrow, HistoryDisplay.recapCapacityEyebrow)
        XCTAssertNil(recap.weeks.first?.action)
    }

    // MARK: - Days

    /// Sunday 20 minutes, Monday 40 minutes, one stop: each day's detail shows its own closing.
    func testTheDayDetailShowsThatDaysClosings() {
        // Day indices of a 14-day strip ending Sunday Aug 16: index 6 is Sunday Aug 9, 7 Monday.
        let sunday = HXFix.dayStart(index: 6, of: 14).addingTimeInterval(23.5 * 3600)
        let monday = HXFix.dayStart(index: 7, of: 14).addingTimeInterval(3600)
        let stop = HXFix.recorded([HXFix.closing(at: sunday, length: .known(seconds: 1_200)),
                                   HXFix.closing(at: monday, length: .known(seconds: 2_400))])
        let page = pages([claude([stop], days: HXFix.days(Array(repeating: 100_000,
                                                                count: 14)))]).explore
        XCTAssertEqual(page.days[6].detail.blocks.map(\.row.value), ["closed about 20m"])
        XCTAssertEqual(page.days[7].detail.blocks.map(\.row.value), ["closed about 40m"])
        XCTAssertEqual(page.days[7].detail.blocks.first?.row.label,
                       "\(Fmt.monthDay(monday)) · 5-hour · \(Fmt.clock(monday))")
        XCTAssertTrue(page.days[8].detail.blocks.isEmpty)
    }

    // MARK: - Recap

    /// The same stop in two recap weeks: each week its own closing and its own length.
    func testEachRecapWeekGetsItsOwnLength() {
        let sunday = HXFix.dayStart(index: 6, of: 14).addingTimeInterval(23.5 * 3600)
        let monday = HXFix.dayStart(index: 7, of: 14).addingTimeInterval(3600)
        let stop = HXFix.recorded([HXFix.closing(at: sunday, length: .known(seconds: 1_200)),
                                   HXFix.closing(at: monday, length: .stillClosed)])
        let tool = claude([stop], days: HXFix.days(Array(repeating: 100_000, count: 14)))
        let week = HXFix.experience([tool]).recap.weeks[0]
        XCTAssertEqual(week.lead.sentence, "Claude ran out of its window once.")
        XCTAssertEqual(week.lead.grounding, "Closed for about 20m.")
        XCTAssertEqual(week.action?.evidence, "Closed for about 20m.")
    }

    func testRecapLengthsAndTheMonthlyLimit() {
        let days = HXFix.days(Array(repeating: 100_000, count: 14))
        func instant(_ index: Int) -> Date {
            HXFix.dayStart(index: index, of: 14).addingTimeInterval(14 * 3600)
        }
        func week(_ blocks: [HistoryReport.LimitBlock]) -> HistoryExperience.RecapWeek {
            HXFix.experience([claude(blocks, days: days)]).recap.weeks[0]
        }
        let known = HXFix.recorded([HXFix.closing(at: instant(1), length: .known(seconds: 7_200))])
        let unknown = HXFix.recorded([HXFix.closing(at: instant(3), length: .unknown)])
        let old = HXFix.block(at: instant(4), lockout: 3600)
        XCTAssertEqual(week([known]).lead.grounding, "Closed for about 2h.")
        XCTAssertEqual(week([known, unknown, old]).lead.grounding,
                       "Closed for about 2h across 1 of 3 blocks; the rest are unknown.")
        XCTAssertEqual(week([unknown]).lead.grounding, "How long access was closed is not known.")
        XCTAssertEqual(week([unknown]).action?.evidence,
                       "How long access was closed is not known.")
        // With only old rows, today's texts.
        XCTAssertEqual(week([old]).lead.grounding, "Known lockout 1h.")
        let monthly = HXFix.recorded([HXFix.closing(at: instant(2), length: .unknown,
                                                    limit: HXFix.monthly)])
        XCTAssertEqual(week([monthly]).lead.sentence, "Claude reached its monthly limit once.")
    }

    /// A block known only from a flag or a goal never says a limit was reached or ran out; the
    /// row keeps its planned label.
    func testABlockKnownOnlyFromASignalNeverClaimsALimitRanOut() {
        let days = HXFix.days(Array(repeating: 100_000, count: 14))
        func instant(_ index: Int) -> Date {
            HXFix.dayStart(index: index, of: 14).addingTimeInterval(14 * 3600)
        }
        func signal(_ index: Int, limit: StopReader.Limit = HXFix.monthly) -> HistoryReport.LimitBlock {
            HXFix.recorded([HistoryReport.LimitBlock.Closing(
                startAt: instant(index), alreadyUnderWay: false, limit: limit,
                namedFromSignal: true, length: .unknown)])
        }
        func week(_ blocks: [HistoryReport.LimitBlock]) -> HistoryExperience.RecapWeek {
            HXFix.experience([HXFix.tool(.codex, limitBlocks: blocks, days: days)]).recap.weeks[0]
        }
        let one = week([signal(2)])
        XCTAssertEqual(one.lead.sentence, "Codex was blocked once.")
        XCTAssertEqual(one.action?.sentence, "Codex was blocked once this week. The reset clock "
                       + "for the current window is on the menu bar before a long run.")
        XCTAssertEqual(week([signal(2, limit: HXFix.fiveHour)]).lead.sentence,
                       "Codex was blocked once.")
        let reached = HXFix.recorded([HXFix.closing(at: instant(4), length: .unknown)])
        let several = week([signal(2), reached])
        XCTAssertEqual(several.lead.sentence, "Work stopped 2 times — Codex 2 times.")
        XCTAssertEqual(several.action?.sentence, "Codex was blocked 2 times this week. The reset "
                       + "clock for the current window is on the menu bar before a long run.")
        XCTAssertEqual(week([reached]).action?.sentence, "Codex ran out once this week. The reset "
                       + "clock for the current window is on the menu bar before a long run.")
        let row = HXFix.pages([HXFix.tool(.codex, limitBlocks: [signal(2)], days: days)],
                              .tool(.codex)).hardBlocks.rows.first?.row.label
        XCTAssertEqual(row, "\(Fmt.monthDay(instant(2))) · Monthly · \(Fmt.clock(instant(2)))")
    }

    // MARK: - Links

    func testLinksNameAClosingAlreadyUnderWayAndAMonthlyBlockHasNone() throws {
        let window = HXFix.quotaWindow(.claude, daysBack: 5, hour: 17, used: 100, hitLimit: true)
        let start = window.resetsAt.addingTimeInterval(-1800)
        let underWay = HXFix.recorded([HXFix.closing(at: start, length: .unknown,
                                                     underWay: true)])
        let tool = claude([underWay], quotaWindows: [window])
        let row = try XCTUnwrap(pages([tool]).hardBlocks.rows.first)
        XCTAssertEqual(row.link?.destination.banner,
                       "From hard block · Claude · \(Fmt.monthDay(start)), "
                       + "already under way at \(Fmt.clock(start))")
        let link = try XCTUnwrap(pages([tool]).quota.sections.first?.points.first?.detail.blockLink)
        XCTAssertEqual(link.label, "Recorded block · \(Fmt.monthDay(start)), "
                       + "already under way at \(Fmt.clock(start))")

        let monthly = HXFix.recorded([HXFix.closing(at: start, length: .unknown,
                                                    limit: HXFix.monthly)])
        XCTAssertNil(pages([claude([monthly], quotaWindows: [window])]).hardBlocks.rows.first?.link)
    }

    // MARK: - Hour chart and pattern

    func testTheHourChartSkipsOnlyClosingsAlreadyUnderWay() throws {
        let seen = HXFix.recorded([HXFix.closing(at: HXFix.at(daysBack: 2, hour: 10))])
        let underWay = HXFix.recorded([HXFix.closing(at: HXFix.at(daysBack: 3, hour: 20),
                                                     underWay: true)])
        let chart = try XCTUnwrap(pages([claude([seen, underWay],
                                                workByHour: (0..<24).map { _ in 1_000 })])
                                    .hardBlocks.chart)
        let marked = chart.points.enumerated().filter { !$0.element.blockCounts.isEmpty }
            .map(\.offset)
        XCTAssertEqual(marked, [10], "the closing already under way at 8 pm is not drawn")
        // Twelve closings at 3 pm, one under way: the floor counts the eleven seen.
        let twelve = (0..<12).map { index in
            HXFix.recorded([HXFix.closing(at: HXFix.at(daysBack: Double(index + 1), hour: 15),
                                          underWay: index == 0)])
        }
        XCTAssertNil(HistoryDisplay.claimedRhythm(twelve, calendar: HXFix.utcCalendar))
        let thirteen = twelve + [HXFix.recorded([HXFix.closing(at: HXFix.at(daysBack: 14,
                                                                            hour: 15))])]
        XCTAssertEqual(HistoryDisplay.claimedRhythm(thirteen, calendar: HXFix.utcCalendar),
                       "3–7 pm")
    }

    /// One block, two closings in one hour (credits paying between them): two marks, and the
    /// chart's words say access closed twice, never two blocks. The page still counts one block.
    func testTheChartSaysAccessClosedForTheClosingsOfOneBlock() throws {
        let stop = HXFix.recorded([
            HXFix.closing(at: HXFix.at(daysBack: 2, hour: 8), length: .known(seconds: 600)),
            HXFix.closing(at: HXFix.at(daysBack: 2, hour: 8, minute: 20),
                          length: .known(seconds: 600)),
        ])
        let page = pages([claude([stop], workByHour: (0..<24).map { $0 >= 18 ? 5_000 : 1_000 })])
            .hardBlocks
        XCTAssertEqual(page.conclusion, "1 recorded block · last \(Fmt.monthDay(HXFix.at(daysBack: 2, hour: 8))).")
        let chart = try XCTUnwrap(page.chart)
        XCTAssertEqual(chart.points[8].blockCounts[.claude], 2, "both marks are drawn")
        XCTAssertTrue(chart.points[8].hoverBody.hasSuffix("\naccess closed 2 times"),
                      chart.points[8].hoverBody)
        XCTAssertEqual(chart.caption, "Access closed 2 times, all in the morning, though you "
                       + "work hardest in the evening.")
        XCTAssertEqual(chart.cue, "Bars: local tokens by hour over the last 30 days. Dots: each "
                       + "time access closed, on windows of 6 hours or less.")
        XCTAssertEqual(chart.legend.last?.label, "Access closed")
        for text in [chart.caption, chart.cue] + chart.points.map(\.hoverBody) {
            XCTAssertFalse(text.contains("block"), text)
        }
        // A single closing.
        let one = try XCTUnwrap(pages([claude([HXFix.recorded([HXFix.closing(
            at: HXFix.at(daysBack: 2, hour: 14))])], workByHour: (0..<24).map { _ in 1_000 })])
            .hardBlocks.chart)
        XCTAssertEqual(one.caption, "Access closed once, in the afternoon.")
        XCTAssertTrue(one.points[14].hoverBody.hasSuffix("\naccess closed once"))
        // Only old rows: today's words.
        let old = try XCTUnwrap(pages([claude([HXFix.block(at: HXFix.at(daysBack: 2, hour: 14))],
                                              workByHour: (0..<24).map { _ in 1_000 })])
            .hardBlocks.chart)
        XCTAssertEqual(old.caption, "The one block landed in the afternoon.")
        XCTAssertEqual(old.cue, HistoryDisplay.hourChartCue)
        XCTAssertTrue(old.points[14].hoverBody.hasSuffix("\n1 block"))
    }

    // MARK: - Coverage note

    func testTheCoverageNoteWithAndWithoutOlderWatching() {
        let firstRun = HXFix.now.addingTimeInterval(-10 * 86_400)
        // Nothing older than the first run: one date, no middle sentence.
        let fresh = pages([claude([], watching: firstRun.addingTimeInterval(3_600),
                                  firstRun: firstRun)]).hardBlocks
        XCTAssertEqual(fresh.coverageNote,
                       "Recorded since \(Fmt.monthDay(firstRun)), when Kvotar began watching. "
                       + "An unknown length does not mean zero.")
        // Watching older than the first run, inside the period.
        let watching = HXFix.now.addingTimeInterval(-25 * 86_400)
        let older = pages([claude([], watching: watching, firstRun: firstRun)]).hardBlocks
        XCTAssertEqual(older.coverageNote,
                       "Recorded since \(Fmt.monthDay(watching)), when Kvotar began watching. "
                       + "Before \(Fmt.monthDay(firstRun)), blocks were recorded only while "
                       + "Notify me ▸ Over quota was on. An unknown length does not mean zero.")
        // A first run before the period: nothing to say about older watching.
        let longAgo = pages([claude([], watching: watching.addingTimeInterval(-30 * 86_400),
                                    firstRun: watching.addingTimeInterval(-10 * 86_400))])
            .hardBlocks
        XCTAssertFalse(longAgo.coverageNote.contains("Before "))
        // On All, the latest such first run.
        let codexFirst = HXFix.now.addingTimeInterval(-5 * 86_400)
        let both = pages([claude([], watching: watching, firstRun: firstRun),
                          HXFix.tool(.codex, watchingSince: watching, firstRunAt: codexFirst)],
                         .all).hardBlocks
        XCTAssertTrue(both.coverageNote.contains("Before \(Fmt.monthDay(codexFirst)),"))
        // No run yet: today's sentence.
        let none = pages([claude([], watching: watching, firstRun: nil)]).hardBlocks
        XCTAssertEqual(none.coverageNote,
                       "Recorded since \(Fmt.monthDay(watching)), when Kvotar began watching. "
                       + "Blocks are recorded only while Notify me ▸ Over quota is on. "
                       + "An unknown reset means an unknown lockout, not zero.")
    }

    /// The first poll was a block and no hourly summary exists yet: the date comes from the
    /// record, never `nothing yet` beside a row.
    /// A new installation: the first poll started the first run at 8:17 and, once rolled up, the
    /// first hourly summary at 8:00. The same poll, so no older watching; an older hour is, and
    /// so is an older unmarked row.
    func testANewInstallationHasNoOlderWatching() {
        let first = HXFix.at(daysBack: 3, hour: 8, minute: 17)
        let sameHour = HXFix.at(daysBack: 3, hour: 8)
        let start = HXFix.now.addingTimeInterval(-30 * 86_400)
        func note(_ watching: Date?, _ blocks: [HistoryReport.LimitBlock] = []) -> String {
            HistoryDisplay.coverageNote([claude(blocks, watching: watching, firstRun: first)],
                                        periodStart: start)
        }
        let plain = "Recorded since \(Fmt.monthDay(sameHour)), when Kvotar began watching. "
            + "An unknown length does not mean zero."
        XCTAssertEqual(note(nil), plain, "before the first cleanup")
        XCTAssertEqual(note(sameHour), plain, "after it: the same poll's hour")
        XCTAssertTrue(note(sameHour.addingTimeInterval(-3_600)).contains("Before "),
                      "an hour before the first run's is older watching")
        let oldRow = HXFix.block(at: HXFix.at(daysBack: 4, hour: 9))
        XCTAssertTrue(note(nil, [oldRow]).contains("Before "), "an older unmarked row")
    }

    func testAFirstPollBlockDatesTheCoverageNote() {
        let first = HXFix.now.addingTimeInterval(-600)
        let stop = HXFix.recorded([HXFix.closing(at: first, length: .stillClosed, underWay: true)])
        let page = pages([HXFix.tool(.claude, sessions: 0, totalTokens: 0, modelTotals: [],
                                     modelValues: [], cacheHit: nil, value: 0,
                                     limitBlocks: [stop], firstRunAt: first)]).hardBlocks
        XCTAssertEqual(page.rows.map(\.row.value), ["still closed"])
        XCTAssertEqual(page.coverageNote,
                       "Recorded since \(Fmt.monthDay(first)), when Kvotar began watching. "
                       + "An unknown length does not mean zero.")
        XCTAssertEqual(page.conclusion, "1 recorded block · last \(Fmt.monthDay(first)).")
    }
}
