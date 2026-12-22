import XCTest
import KvotarCore
@testable import KvotarUI

/// The Usage breakdown section, by project (docs/spec/usage-breakdown.md): distinct empty-ish
/// states, retained numbers under a dated qualifier, a recent rate that ages out, value rows on
/// every plan that never follow the period, and what each period draws.
final class DisplayFormatterLocalActivityTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_789_048_800)   // 2026-09-10 14:00 UTC
    /// Today's local midnight: the day the report is of, so it is drawn under `Today`.
    private var dayStart: Date { Calendar.current.startOfDay(for: now) }
    /// The origin the fixture's event times are given from.
    private var eventBase: Date { now.addingTimeInterval(-14 * 3600) }

    private func snapshot(plan: String = "pro", tool: Tool = .claude) -> QuotaSnapshot {
        QuotaSnapshot(tool: tool, primaryUsedPct: 38,
                      primaryResetsAt: now.addingTimeInterval(2 * 3600),
                      secondaryUsedPct: 14, secondaryResetsAt: nil,
                      rateLimitReached: false, extraUsage: .disabled, planType: plan)
    }

    private func attribution(rate: Double? = 350, computedAt: Date?) -> LocalAttribution {
        LocalAttribution(project: "/u/kvotar", model: "claude-fable-5-1", surfaceBucket: "Claude Code",
                         subagentCount: 0, cacheHitRatio: 0.5,
                         estValue: .init(weekly: 8.20, thirtyDay: 33.97, today: 1.5),
                         surfaceShares: [], tokensPerMinute: rate, lastActivityAt: now,
                         computedAt: computedAt)
    }

    private func project(_ name: String?, tokens: Int, at: TimeInterval,
                         models: [(String?, Int)]) -> DailyLocalReport.Project {
        DailyLocalReport.Project(
            name: name, tokens: tokens,
            models: models.map { .init(model: $0.0, tokens: $0.1, value: 0.1) },
            latestEventAt: eventBase.addingTimeInterval(at), value: 0.5)
    }

    private func report(_ projects: [DailyLocalReport.Project], tool: Tool = .claude,
                        sessions: Int = 3, cache: Double? = 0.71,
                        surfaces: [DailyLocalReport.Surface] = []) -> DailyLocalReport {
        DailyLocalReport(tool: tool, dayStart: dayStart, readUntil: now,
                         totalTokens: projects.reduce(0) { $0 + $1.tokens },
                         sessionCount: sessions, cacheHitRatio: cache, projects: projects,
                         lastEventAt: projects.map(\.latestEventAt).max(),
                         value: projects.reduce(0) { $0 + $1.value },
                         surfaces: surfaces)
    }

    /// STEP_197 fixtures: one app's day-share, `at` seconds after local midnight.
    private func surface(_ bucket: String, tokens: Int, at: TimeInterval)
        -> DailyLocalReport.Surface {
        DailyLocalReport.Surface(bucket: bucket, tokens: tokens,
                                 latestEventAt: eventBase.addingTimeInterval(at))
    }

    private func codexSection(_ surfaces: [DailyLocalReport.Surface]) -> LocalActivitySection {
        let r = report([project("/Users/u/kvotar", tokens: 14_400_000, at: 22 * 3600,
                                models: [("gpt-6-astra", 14_400_000)])],
                       tool: .codex, surfaces: surfaces)
        return DisplayFormatter.localActivitySection(tool: .codex, report: .available(r),
                                                     attribution: attribution(computedAt: now),
                                                     snapshot: snapshot(), now: now)
    }

    private var populated: DailyLocalReport {
        report([
            project("/Users/u/big", tokens: 1_200_000, at: 10 * 3600,
                    models: [("claude-fable-5-1", 1_000_000), ("claude-sonnet-5", 200_000)]),
            project("/Users/u/mid", tokens: 300_000, at: 9 * 3600, models: [("claude-fable-5-1", 300_000)]),
            project(nil, tokens: 50_000, at: 13 * 3600, models: [(nil, 50_000)]),
            project("/Users/u/tiny", tokens: 1_000, at: 8 * 3600, models: [("claude-sonnet-5", 1_000)]),
        ])
    }

    // MARK: - Availability

    func testNoReportYetIsLoading() {
        let c = DisplayFormatter.claude(state: .healthy, snapshot: snapshot(), forecast: nil,
                                        localAttribution: attribution(computedAt: now), now: now)
        let s = try! XCTUnwrap(c.localActivity)
        XCTAssertEqual(s.availability, .loading)
        XCTAssertEqual(s.statusCopy, "Loading local activity…")
        XCTAssertNil(s.summary)
        XCTAssertTrue(s.projects.isEmpty)
        XCTAssertEqual(s.cacheHit, "—")
        XCTAssertEqual(s.valueRows.map(\.label), ["Today", "7-day", "30-day"])
        XCTAssertEqual(s.valueRows.map(\.value), ["—", "$8.20", "$33.97"],
                       "Today unknown until read; rolling horizons come from the attribution")
    }

    func testFreshEmptyReadSaysNothingObservedNotZeroSessions() {
        let s = DisplayFormatter.localActivitySection(
            tool: .claude, report: .available(report([], sessions: 0, cache: nil)),
            attribution: nil, snapshot: snapshot(), now: now)
        XCTAssertEqual(s.availability, .empty)
        XCTAssertEqual(s.statusCopy, "No local activity observed today")
        XCTAssertNil(s.summary, "never `0 tokens · 0 sessions` as an observation")
        XCTAssertEqual(s.cacheHit, "—")
        XCTAssertEqual(s.valueRows.map(\.value), ["$0.00", "—", "—"])
    }

    func testUnavailableWithNothingRetained() {
        let s = DisplayFormatter.localActivitySection(
            tool: .claude, report: .unavailable(retained: nil, failedAt: now),
            attribution: nil, snapshot: snapshot(), now: now)
        XCTAssertEqual(s.availability, .unavailable)
        XCTAssertEqual(s.statusCopy, "Local activity unavailable")
        XCTAssertEqual(s.valueRows[0].value, "—", "a failed read is never $0.00")
    }

    func testFailedRefreshKeepsRetainedNumbersUnderADatedQualifier() {
        let earlier = report([project("/u/a", tokens: 900, at: 3600, models: [("claude-sonnet-5", 900)])])
        let s = DisplayFormatter.localActivitySection(
            tool: .claude, report: .unavailable(retained: earlier, failedAt: now),
            attribution: nil, snapshot: snapshot(), now: now)
        XCTAssertEqual(s.availability, .staleRetained(asOf: now))
        XCTAssertEqual(s.statusCopy, "As of \(Fmt.clock(now)) · couldn’t refresh")
        XCTAssertEqual(s.summary?.value, "900 tokens · 3 sessions")
        XCTAssertEqual(s.projects.map(\.name), ["a"])
    }

    // MARK: - Populated

    func testPopulatedSummaryRowsMarkerAndOverflow() {
        let s = DisplayFormatter.localActivitySection(
            tool: .claude, report: .available(populated),
            attribution: attribution(computedAt: now), snapshot: snapshot(), now: now)
        XCTAssertEqual(s.availability, .available)
        XCTAssertNil(s.statusCopy)
        XCTAssertEqual(s.summary?.label, "On this Mac")
        XCTAssertEqual(s.summary?.value, "1.6M tokens · 3 sessions")
        XCTAssertEqual(s.summary?.explanation, .localActivity)
        XCTAssertEqual(s.cacheHit, "71%")
        XCTAssertEqual(s.recentRate, "~350 tokens/min")
        // The top five by tokens, the (no project) row kept and named, the marker on the newest.
        XCTAssertEqual(s.projects.map(\.name), ["big", "mid", "(no project)", "tiny"])
        XCTAssertEqual(s.projects.map(\.fullName), ["/Users/u/big", "/Users/u/mid", nil,
                                                    "/Users/u/tiny"])
        XCTAssertEqual(s.projects.map(\.isMostRecent), [false, false, true, false])
        XCTAssertEqual(s.projects[0].models.map(\.name), ["fable-5-1", "sonnet-5"])
        XCTAssertEqual(s.projects[0].models.map(\.tokens), ["1.0M", "200k"])
        XCTAssertEqual(s.projects[2].models.map(\.name), ["Unknown model"])
        XCTAssertEqual(s.moreCount, 0)
        XCTAssertEqual(s.valueRows.map(\.value), ["$2.00", "$8.20", "$33.97"])
        XCTAssertEqual(s.lastEventAt, eventBase.addingTimeInterval(13 * 3600))
        XCTAssertEqual(s.readAt, now)
    }

    func testCodexUsesThreadsAndSingularForms() {
        let one = report([project("/u/x", tokens: 10, at: 1, models: [("gpt-5.5", 10)])],
                         tool: .codex, sessions: 1)
        let s = DisplayFormatter.localActivitySection(
            tool: .codex, report: .available(one), attribution: nil,
            snapshot: snapshot(plan: "plus", tool: .codex), now: now)
        XCTAssertEqual(s.summary?.label, "On this Mac")
        XCTAssertEqual(s.summary?.value, "10 tokens · 1 thread")
        XCTAssertEqual(s.projects[0].models[0].name, "gpt-5.5")
    }

    // MARK: - Recent rate freshness

    func testRecentRateIsCurrentOnlyWithinTheTwoMinuteHorizon() {
        XCTAssertEqual(DisplayFormatter.recentRateValue(attribution(computedAt: now.addingTimeInterval(-60)),
                                                        now: now), "~350 tokens/min")
        XCTAssertEqual(DisplayFormatter.recentRateValue(attribution(computedAt: now.addingTimeInterval(-121)),
                                                        now: now), "—", "older than the horizon")
        XCTAssertEqual(DisplayFormatter.recentRateValue(attribution(computedAt: nil), now: now), "—",
                       "unstamped attribution is age-unknown, never fresh")
        XCTAssertEqual(DisplayFormatter.recentRateValue(attribution(rate: nil, computedAt: now), now: now), "—")
        XCTAssertEqual(DisplayFormatter.recentRateValue(nil, now: now), "—")
    }

    // MARK: - Value note and plan independence

    func testValueNoteNamesTheOrganizationOnSeatPlans() {
        for plan in ["team", "enterprise", "business", "enterprise_cbp_usage_based"] {
            let s = DisplayFormatter.localActivitySection(
                tool: .claude, report: .available(populated), attribution: nil,
                snapshot: snapshot(plan: plan), now: now)
            XCTAssertEqual(s.valueNote, LocalActivitySection.organizationValueNote, plan)
        }
        for plan in ["pro", "max", "plus", "go", "free"] {
            let s = DisplayFormatter.localActivitySection(
                tool: .claude, report: .available(populated), attribution: nil,
                snapshot: snapshot(plan: plan), now: now)
            XCTAssertEqual(s.valueNote, LocalActivitySection.valueNote, plan)
        }
    }

    func testValueRowsRenderOnEveryPlanIncludingEnterprise() {
        // REV-92 supersedes the REV-47 Claude-monthly suppression for this payload: the section
        // is built without looking at the layout, so an Enterprise seat gets its rows too.
        let s = DisplayFormatter.localActivitySection(
            tool: .claude, report: .available(populated),
            attribution: attribution(computedAt: now), snapshot: snapshot(plan: "enterprise"), now: now)
        XCTAssertEqual(s.valueRows.map(\.value), ["$2.00", "$8.20", "$33.97"])
    }
    // MARK: The section's own chrome (STEP_178)

    private func built(_ report: DailyLocalReport) -> LocalActivitySection {
        DisplayFormatter.localActivitySection(tool: .claude, report: .available(report),
                                              attribution: attribution(computedAt: now),
                                              snapshot: snapshot(), now: now)
    }

    /// The overflow label is composed by the formatter, never pluralised in a view, and absent
    /// when nothing is hidden.
    func testOverflowLabelIsComposedAndAbsentWhenNothingIsHidden() {
        let many = built(report(populated.projects + [
            project("/Users/u/x", tokens: 500, at: 7 * 3600, models: [("m", 500)]),
            project("/Users/u/y", tokens: 400, at: 6 * 3600, models: [("m", 400)]),
        ]))
        XCTAssertEqual(many.projects.count, 5)
        XCTAssertEqual(many.moreCount, 1)
        guard case .expands(let label, let hidden)? = many.overflow else {
            return XCTFail("on Today the overflow opens the list in place, as on every period")
        }
        XCTAssertEqual(label, "1 more project")
        XCTAssertEqual(hidden.map(\.fullName), ["/Users/u/y"])

        let two = built(report([
            project("/Users/u/big", tokens: 400, at: 10 * 3600, models: [("m", 400)]),
            project("/Users/u/mid", tokens: 300, at: 9 * 3600, models: [("m", 300)]),
        ]))
        XCTAssertEqual(two.moreCount, 0)
        XCTAssertNil(two.overflow)
    }

    /// The summary's card dates the **newest request of the period**, not the poll and not the
    /// read: an old last request dates the evidence, never the reader. The section has no source
    /// tag any more.
    func testSummaryLiveLineStampsTheNewestRequest() {
        let s = built(report([
            project("/Users/u/big", tokens: 400, at: 14 * 3600 - 240, models: [("m", 400)]),
        ]))
        XCTAssertEqual(s.summary?.explanationLive?.text, "*Newest request here: 4m ago.*")
        XCTAssertEqual(DisplayFormatter.newestRequestLive(nil, tool: .claude, now: now).text, nil,
                       "dropped when the period has no request")
    }


    // MARK: STEP_197 — the day's local apps (UI Spec §REV92 / D-118)

    /// A two-app day names both, tokens descending, with the marker on the app observed most
    /// recently — and `Unknown` renamed, because it is a bucket, not an app.
    func testTwoAppDayNamesBothAndMarksTheMostRecent() {
        let s = codexSection([
            surface("Desktop", tokens: 9_900_000, at: 16 * 3600),
            surface("CLI", tokens: 4_500_000, at: 22 * 3600),
        ])
        XCTAssertEqual(s.surfaces.map(\.name), ["Desktop", "CLI"])
        XCTAssertEqual(s.surfaces.map(\.tokens), ["9.9M", "4.5M"])
        XCTAssertEqual(s.surfaces.map(\.isMostRecent), [false, true])
    }

    /// Tonight's real shape: the CLI's pre-STEP_192 rows are stored as `Unknown` and stay
    /// visible under a name that says what they are, so the rows still sum to the line above.
    func testUnknownBucketRendersAsUnknownApp() {
        let s = codexSection([
            surface("Desktop", tokens: 9_900_000, at: 16 * 3600),
            surface("Unknown", tokens: 4_300_000, at: 22 * 3600 + 53 * 60),
            surface("CLI", tokens: 209_600, at: 22 * 3600 + 56 * 60),
        ])
        XCTAssertEqual(s.surfaces.map(\.name), ["Desktop", "Unknown app", "CLI"])
        XCTAssertEqual(s.surfaces.last?.isMostRecent, true)
        XCTAssertFalse(s.surfaces.contains { $0.name == "Unknown" })
    }

    /// The one-app user is the design target: a single row would restate the summary, so there
    /// are no rows at all. The report still carries the split.
    func testOneAppDayShowsNoRows() {
        XCTAssertTrue(codexSection([surface("Desktop", tokens: 14_400_000, at: 16 * 3600)])
            .surfaces.isEmpty)
        XCTAssertTrue(codexSection([]).surfaces.isEmpty)
    }

    /// Claude observes one surface by construction (REV-81) — even handed a split, its tab
    /// renders none.
    func testClaudeRendersNoSurfaceRows() {
        let r = report([project("/Users/u/big", tokens: 1_200_000, at: 10 * 3600,
                                models: [("claude-fable-5-1", 1_200_000)])],
                       surfaces: [surface("Claude Code", tokens: 1_000_000, at: 10 * 3600),
                                  surface("Unknown", tokens: 200_000, at: 11 * 3600)])
        XCTAssertTrue(built(r).surfaces.isEmpty)
    }

    /// Two apps sharing a last event pick deterministically — the earlier rank wins, the same
    /// rule the project selection applies.
    func testEqualRecencyBreaksByRank() {
        let s = codexSection([
            surface("Desktop", tokens: 9_000_000, at: 20 * 3600),
            surface("CLI", tokens: 1_000_000, at: 20 * 3600),
        ])
        XCTAssertEqual(s.surfaces.map(\.isMostRecent), [true, false])
    }

    // MARK: - Activity per account (decision record 0006)

    /// The summary's card says how activity is grouped, naming its own tool, for an identified
    /// account of either tool: not in the "account not identified" mode, not before any account
    /// is proven. The sentence uses none of the banned polling words.
    func testLocalActivityCardNamesAccountGroupingForAnIdentifiedAccount() {
        func identified(_ tool: Tool) -> AccountKey {
            .identified(tool: tool, userId: "user-synthetic-0001",
                        workspaceId: "workspace-synthetic-a")
        }
        func section(tool: Tool, account: AccountKey?) -> LocalActivitySection {
            let r = report([project("/Users/u/kvotar", tokens: 1_000, at: 3600,
                                    models: [("gpt-synthetic", 1_000)])], tool: tool)
            let snap = QuotaSnapshot(tool: tool, primaryUsedPct: 38,
                                     primaryResetsAt: now.addingTimeInterval(2 * 3600),
                                     secondaryUsedPct: nil, secondaryResetsAt: nil,
                                     rateLimitReached: false, planType: "pro",
                                     accountKey: account)
            return DisplayFormatter.localActivitySection(tool: tool, report: .available(r),
                                                         attribution: nil, snapshot: snap,
                                                         now: now)
        }
        func card(_ section: LocalActivitySection, tool: Tool) -> String? {
            ExplanationRegistry.card(.localActivity, tool: tool,
                                     groupedByAccount: section.groupedByAccount)
        }
        XCTAssertEqual(ExplanationRegistry.accountGroupingSentence(tool: .codex),
                       "Activity is grouped by Codex account.")
        XCTAssertEqual(ExplanationRegistry.accountGroupingSentence(tool: .claude),
                       "Activity is grouped by Claude account.")

        for tool in Tool.allCases {
            let sentence = ExplanationRegistry.accountGroupingSentence(tool: tool)
            let grouped = section(tool: tool, account: identified(tool))
            XCTAssertTrue(grouped.groupedByAccount, "\(tool)")
            XCTAssertTrue(card(grouped, tool: tool)?.hasSuffix(" " + sentence) ?? false, "\(tool)")
            for account in [AccountKey.unidentified as AccountKey?, nil] {
                let other = section(tool: tool, account: account)
                XCTAssertFalse(other.groupedByAccount, "\(tool) \(String(describing: account))")
                XCTAssertFalse(card(other, tool: tool)?.contains(sentence) ?? true)
            }
            let otherTool: Tool = tool == .claude ? .codex : .claude
            XCTAssertFalse(card(grouped, tool: tool)?.contains(
                ExplanationRegistry.accountGroupingSentence(tool: otherTool)) ?? true,
                           "each tab names its own tool")
            for word in UserCopyRules.pollingWords {
                XCTAssertFalse(sentence.lowercased().contains(word.lowercased()), word)
            }
        }
    }

    /// The summary row's card as drawn, on both tabs and every account mode: the concept text,
    /// then the age of the newest request as the styled live line, then, for an identified
    /// account only, the grouping sentence last. The explanation snapshot records the same card
    /// text (concept and grouping sentence) and the same live line. The whole filled card is
    /// within 45 words.
    func testSummaryRowShowsTheCardTheSnapshotRecords() throws {
        func identified(_ tool: Tool) -> AccountKey {
            .identified(tool: tool, userId: "user-synthetic-0001",
                        workspaceId: "workspace-synthetic-a")
        }
        let cases: [(Tool, AccountKey?, Bool)] = Tool.allCases.flatMap { tool in
            [(tool, identified(tool), true), (tool, .unidentified, false), (tool, nil, false)]
        }
        for (tool, account, grouped) in cases {
            let sentence = ExplanationRegistry.accountGroupingSentence(tool: tool)
            let r = report([project("/Users/u/kvotar", tokens: 1_000, at: 3600,
                                    models: [("gpt-synthetic", 1_000)])], tool: tool)
            let snap = QuotaSnapshot(tool: tool, primaryUsedPct: 38,
                                     primaryResetsAt: now.addingTimeInterval(2 * 3600),
                                     secondaryUsedPct: nil, secondaryResetsAt: nil,
                                     rateLimitReached: false, planType: "pro",
                                     accountKey: account)
            let section = DisplayFormatter.localActivitySection(
                tool: tool, report: .available(r), attribution: nil, snapshot: snap, now: now)
            let summary = try XCTUnwrap(section.summary)
            let card = try XCTUnwrap(
                RowView.card(row: summary, context: ExplanationContext(tool: tool)))
            let label = "\(tool) \(String(describing: account))"
            let age = "*Newest request here: 13h ago.*"
            let concept = try XCTUnwrap(ExplanationRegistry.card(.localActivity, tool: tool))
            XCTAssertEqual(card.body, concept, label)
            XCTAssertEqual(card.live, age, "\(label): the age is the styled live line")
            XCTAssertEqual(card.closing, grouped ? sentence : nil, "\(label): the sentence is last")
            XCTAssertEqual(summary.explanationCard(tool: tool, grain: nil),
                           grouped ? concept + " " + sentence : concept, label)
            let drawn = [card.body, card.live, card.closing].compactMap { $0 }
                .joined(separator: " ")
            let words = drawn.split(whereSeparator: { $0 == " " || $0 == "\n" }).count
            XCTAssertLessThanOrEqual(words, 45, "\(label): \(words) words")
        }
    }

    // MARK: - Periods (docs/spec/usage-breakdown.md, "The section" and "By project")

    private func section(_ period: LocalReportPeriod,
                         _ state: LocalPeriodReportState?,
                         snapshot snap: QuotaSnapshot? = nil, span: DateInterval? = nil,
                         tool: Tool = .claude) -> LocalActivitySection {
        let reading = snap ?? snapshot(tool: tool)
        return DisplayFormatter.localActivitySection(
            tool: tool, report: .available(populated), attribution: attribution(computedAt: now),
            snapshot: reading, period: period,
            periodReports: state.map {
                [period: .held($0, period, for: reading, now: now, span: span)]
            } ?? [:], now: now)
    }

    func testTodayTitleStepsAndCards() {
        let s = built(populated)
        XCTAssertEqual(s.period, .today)
        XCTAssertEqual(s.title, "USAGE BREAKDOWN · TODAY")
        // No reported primary width: no `5-hour` step (the header names it `Window`).
        XCTAssertEqual(s.steps.map(\.label), ["Today", "This week", "Last week"])
        XCTAssertEqual(s.steps.filter(\.isSelected).map(\.period), [.today])
        XCTAssertEqual(s.titleCard, ExplanationRegistry.breakdownTitleCard(period: .today,
                                                                           tool: .claude))
        XCTAssertNotNil(s.titleCard)
        XCTAssertEqual(s.projectsCard, ExplanationRegistry.card(.byProject, tool: .claude))
        XCTAssertTrue(s.showsRateRows)
        XCTAssertNil(s.sinceLine)
    }

    /// A long period draws projects without their models, no rate rows and no app rows, an
    /// overflow that opens in place with no marker on a hidden row, and today's value rows.
    func testThisWeekDrawsProjectsOnlyAndExpandsInPlace() {
        let week = DailyLocalReport(
            tool: .claude, dayStart: now.addingTimeInterval(-3 * 86_400), readUntil: now,
            totalTokens: 10_000, sessionCount: 4, cacheHitRatio: 0.4,
            projects: (1...7).map { n in
                DailyLocalReport.Project(name: "/Users/u/p\(n)", tokens: 1_000 * (8 - n),
                                         models: [.init(model: "claude-fable-5-1",
                                                        tokens: 1_000 * (8 - n), value: 0.1)],
                                         latestEventAt: now.addingTimeInterval(-Double(n) * 60),
                                         value: 0.1)
            },
            lastEventAt: now.addingTimeInterval(-60), value: 0.7)
        let s = section(.thisWeek, .read(.available(week)))
        XCTAssertEqual(s.title, "USAGE BREAKDOWN · THIS WEEK")
        // Item 14 (hands-on review): a week's title has help too; with no split it names none.
        XCTAssertEqual(s.titleCard, ExplanationRegistry.breakdownWeekCard(
            period: .thisWeek, tool: .claude, dates: nil, assumed: false, view: nil))
        XCTAssertFalse(s.showsRateRows)
        XCTAssertTrue(s.surfaces.isEmpty)
        XCTAssertEqual(s.projects.count, 5)
        XCTAssertTrue(s.projects.allSatisfy { $0.models.isEmpty })
        guard case .expands(let label, let hidden)? = s.overflow else {
            return XCTFail("expected an in-place overflow")
        }
        XCTAssertEqual(label, "2 more projects")
        XCTAssertEqual(hidden.map(\.name), ["p6", "p7"])
        XCTAssertFalse(hidden.contains(where: \.isMostRecent))
        XCTAssertEqual(s.valueRows.map(\.value), ["$2.00", "$8.20", "$33.97"],
                       "the value rows never follow the period")
    }

    func testPeriodStatesStayDistinct() {
        let loading = section(.thisWeek, nil)
        XCTAssertEqual(loading.availability, .loading)
        let unknown = section(.thisWeek, .noSpan(.unknownBounds))
        XCTAssertEqual(unknown.availability, .unavailable)
        XCTAssertEqual(unknown.statusCopy, "Local activity unavailable")
        let empty = section(.thisWeek, .read(.available(report([], sessions: 0, cache: nil))))
        XCTAssertEqual(empty.availability, .empty)
        XCTAssertEqual(empty.statusCopy, "No local activity observed in this period")
    }

    /// A five-hour window at zero with no reset has not started: nothing recorded, no query, no
    /// Elsewhere row.
    func testUnstartedFiveHourSaysNothingRecorded() {
        let unstarted = QuotaSnapshot(tool: .claude, primaryUsedPct: 0, primaryResetsAt: nil,
                                      primaryWindowSeconds: 18_000, secondaryUsedPct: 14,
                                      secondaryResetsAt: now.addingTimeInterval(86_400),
                                      rateLimitReached: false, extraUsage: .disabled,
                                      planType: "pro")
        let s = DisplayFormatter.localActivitySection(
            tool: .claude, report: .available(populated), attribution: nil,
            snapshot: unstarted, period: .fiveHour,
            offMachine: WindowAttribution(offMachinePct: 3, localPct: 0, unattributedPct: 0,
                                          totalUsedPct: 3), now: now)
        XCTAssertEqual(s.period, .fiveHour)
        XCTAssertEqual(s.availability, .empty)
        XCTAssertEqual(s.statusCopy, "No local activity observed in this period")
        XCTAssertNil(s.elsewhere)
    }

    /// A pick the reading does not offer gives way to the opening step.
    func testAPickTheReadingDoesNotOfferGivesWay() {
        let s = section(.thisMonth, nil)
        XCTAssertEqual(s.period, .today)
    }

    func testShortLastWeekTitleCarriesItsDates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let start = calendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 9))!
        let short = DailyLocalReport(tool: .claude, dayStart: start,
                                     readUntil: start.addingTimeInterval(36 * 3600),
                                     totalTokens: 0, sessionCount: 0, cacheHitRatio: nil,
                                     projects: [], lastEventAt: nil, value: 0)
        let span = DateInterval(start: start, end: start.addingTimeInterval(36 * 3600))
        XCTAssertEqual(DisplayFormatter.shortWeekDates(period: .lastWeek, span: span), "3–4 Nov")
        XCTAssertNil(DisplayFormatter.shortWeekDates(period: .thisWeek, span: span))
        let s = section(.lastWeek, .read(.available(short)), span: span)
        XCTAssertEqual(s.title, "USAGE BREAKDOWN · LAST WEEK · 3–4 NOV")
        // The dates are the account's, known before any local read succeeds.
        let failed = section(.lastWeek, .read(.unavailable(retained: nil, failedAt: now)),
                             span: span)
        XCTAssertEqual(failed.availability, .unavailable)
        XCTAssertEqual(failed.title, "USAGE BREAKDOWN · LAST WEEK · 3–4 NOV")
    }

    /// With no adjoining record, `Last week` is the seven days before `This week` starts: drawn
    /// like any long period (projects only, top five, no model, rate or app rows, no Elsewhere
    /// row), and its title always carries its dates, even though it is a full seven days. The
    /// coordinator holds the read under the plain interval it queried.
    func testAnAssumedLastWeekDrawsProjectsAndAlwaysShowsItsDates() {
        let calendar = Calendar.current
        let thisWeekStart = calendar.date(from: DateComponents(year: 2026, month: 12, day: 4,
                                                               hour: 9))!
        let assumedStart = thisWeekStart.addingTimeInterval(-7 * 86_400)
        let interval = DateInterval(start: assumedStart, end: thisWeekStart)
        let week = DailyLocalReport(
            tool: .claude, dayStart: assumedStart, readUntil: thisWeekStart,
            totalTokens: 21_000, sessionCount: 4, cacheHitRatio: 0.4,
            projects: (1...6).map { n in
                DailyLocalReport.Project(name: "/Users/u/p\(n)", tokens: 1_000 * (7 - n),
                                         models: [.init(model: "claude-fable-5-1",
                                                        tokens: 1_000 * (7 - n), value: 0.1)],
                                         latestEventAt: thisWeekStart.addingTimeInterval(
                                            -Double(n) * 3600),
                                         value: 0.1)
            },
            lastEventAt: thisWeekStart.addingTimeInterval(-3600), value: 0.6)
        func drawn(_ state: LocalPeriodReportState?, span: LocalPeriodSpan = .assumed(interval))
            -> LocalActivitySection {
            var reports = PeriodReports(
                entries: [:], reading: ReadingSpans(reading: 1, spans: [.lastWeek: span],
                                                    validUntil: nil))
            if let state {
                reports.entries[.lastWeek] = PeriodReportEntry(state: state,
                                                               span: .interval(interval))
            }
            return DisplayFormatter.localActivitySection(
                tool: .claude, report: .available(populated),
                attribution: attribution(computedAt: now), snapshot: snapshot(tool: .claude),
                period: .lastWeek, periodReports: reports, now: now)
        }

        let s = drawn(.read(.available(week)))
        XCTAssertEqual(s.period, .lastWeek)
        XCTAssertEqual(s.title, "USAGE BREAKDOWN · LAST WEEK · 27 NOV–4 DEC")
        XCTAssertEqual(s.availability, .available)
        XCTAssertEqual(s.projects.count, 5)
        XCTAssertTrue(s.projects.allSatisfy { $0.models.isEmpty }, "no model rows")
        XCTAssertFalse(s.showsRateRows, "no rate rows")
        XCTAssertTrue(s.surfaces.isEmpty, "no app rows")
        XCTAssertNil(s.elsewhere, "no Elsewhere row on Last week")
        guard case .expands(let label, _)? = s.overflow else {
            return XCTFail("expected an in-place overflow")
        }
        XCTAssertEqual(label, "1 more project")

        // A recorded seven-day week with the same bounds shows no dates.
        let recorded = drawn(.read(.available(week)), span: .interval(interval))
        XCTAssertEqual(recorded.title, "USAGE BREAKDOWN · LAST WEEK")
        XCTAssertEqual(recorded.projects.count, 5, "the same window: the held read is drawn")

        // Every state of an assumed week keeps its dates and never says there is no record.
        let states: [LocalPeriodReportState?] = [
            nil, .read(.loading), .read(.available(week)),
            .read(.available(report([], sessions: 0, cache: nil))),
            .read(.unavailable(retained: nil, failedAt: now)),
            .read(.unavailable(retained: week, failedAt: now)),
        ]
        for state in states {
            let shown = drawn(state)
            XCTAssertEqual(shown.title, "USAGE BREAKDOWN · LAST WEEK · 27 NOV–4 DEC",
                           "\(String(describing: state))")
            XCTAssertFalse((shown.statusCopy ?? "").localizedCaseInsensitiveContains("record"),
                           "\(String(describing: state))")
        }
        for reason in [LocalPeriodSpan.unknownBounds, .lookupFailed] {
            let shown = drawn(nil, span: reason)
            XCTAssertEqual(shown.availability, .unavailable, "\(reason)")
            XCTAssertEqual(shown.statusCopy, "Local activity unavailable", "\(reason)")
            XCTAssertEqual(shown.title, "USAGE BREAKDOWN · LAST WEEK", "\(reason)")
        }
    }

    /// A dated week's title comes in two parts, so the view draws the dates as a quieter run
    /// without building copy: the name exactly as before, and the dates. The full title, dates
    /// included, is unchanged (it is what VoiceOver reads and the diagnostics record).
    func testADatedTitleSuppliesTheNameAndTheDatesApart() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let start = calendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 9))!
        let span = DateInterval(start: start, end: start.addingTimeInterval(36 * 3600))
        let short = section(.lastWeek, .read(.unavailable(retained: nil, failedAt: now)),
                            span: span)
        XCTAssertEqual(short.titleName, "USAGE BREAKDOWN · LAST WEEK")
        XCTAssertEqual(short.titleDates, "3–4 NOV")
        XCTAssertEqual(short.title, "USAGE BREAKDOWN · LAST WEEK · 3–4 NOV")

        let thisWeekStart = calendar.date(from: DateComponents(year: 2026, month: 12, day: 4,
                                                               hour: 9))!
        let interval = DateInterval(start: thisWeekStart.addingTimeInterval(-7 * 86_400),
                                    end: thisWeekStart)
        let assumed = DisplayFormatter.localActivitySection(
            tool: .claude, report: .available(populated), attribution: nil,
            snapshot: snapshot(tool: .claude), period: .lastWeek,
            periodReports: PeriodReports(entries: [:], reading: ReadingSpans(
                reading: 1, spans: [.lastWeek: .assumed(interval)], validUntil: nil)),
            now: now)
        XCTAssertEqual(assumed.titleName, "USAGE BREAKDOWN · LAST WEEK")
        XCTAssertEqual(assumed.titleDates, "27 NOV–4 DEC")
        XCTAssertEqual(assumed.title, "USAGE BREAKDOWN · LAST WEEK · 27 NOV–4 DEC")

        let undated = section(.thisWeek, nil)
        XCTAssertEqual(undated.titleName, "USAGE BREAKDOWN · THIS WEEK")
        XCTAssertNil(undated.titleDates)
        XCTAssertEqual(undated.title, "USAGE BREAKDOWN · THIS WEEK")
    }

    /// An assumed week's last date is the end's local day when any part of that day is inside
    /// the span (an end half a second after midnight keeps the request at 00:00:00, so that day
    /// is named), and the day before when the end is exactly at midnight. A recorded short week
    /// keeps its own rule (one second off the end, a Known gap).
    func testAnAssumedWeeksLastDateFollowsTheDayItsEndReaches() {
        let calendar = Calendar.current
        let midnight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 4))!
        func dates(endingAt end: Date, assumed: Bool = true) -> String? {
            DisplayFormatter.shortWeekDates(
                period: .lastWeek, assumed: assumed,
                span: DateInterval(start: end.addingTimeInterval(-7 * 86_400), end: end))
        }
        XCTAssertEqual(dates(endingAt: midnight.addingTimeInterval(0.5)), "27 Nov–4 Dec")
        XCTAssertEqual(dates(endingAt: midnight), "27 Nov–3 Dec")
        XCTAssertEqual(dates(endingAt: midnight.addingTimeInterval(9 * 3600)), "27 Nov–4 Dec")
        let short = DateInterval(start: midnight.addingTimeInterval(-2 * 86_400),
                                 end: midnight.addingTimeInterval(0.5))
        XCTAssertEqual(DisplayFormatter.shortWeekDates(period: .lastWeek, span: short), "2–3 Dec",
                       "a recorded short week keeps its rule")
    }

    /// Codex (Decided 32): a `Last week` with a gap before `This week` shows its dates, though
    /// it is a full seven days; the last date is the day its end reaches (an end half a second
    /// after midnight names that day, exactly at midnight the day before). Claude's full week
    /// beside the same `This week` shows none.
    func testAGappedCodexLastWeekShowsItsDates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        func local(_ day: Int, _ month: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour,
                                               minute: minute))!
        }
        let w2 = DateInterval(start: local(25, 11, 15, 41), end: local(2, 12, 15, 41))
        let thisWeek = DateInterval(start: local(3, 12, 8, 52), end: local(8, 12, 12))
        func lastWeek(_ tool: Tool) -> LocalActivitySection {
            DisplayFormatter.localActivitySection(
                tool: tool, report: nil, attribution: nil, snapshot: snapshot(tool: tool),
                period: .lastWeek,
                periodReports: PeriodReports(entries: [:], reading: ReadingSpans(
                    reading: 1, spans: [.lastWeek: .interval(w2), .thisWeek: .interval(thisWeek)],
                    validUntil: nil)),
                now: now)
        }
        XCTAssertEqual(lastWeek(.codex).title, "USAGE BREAKDOWN · LAST WEEK · 25 NOV–2 DEC")
        XCTAssertEqual(lastWeek(.codex).titleDates, "25 NOV–2 DEC")
        XCTAssertNil(lastWeek(.claude).titleDates, "Claude: a full week shows no dates")

        func dates(endingAt end: Date) -> String? {
            DisplayFormatter.shortWeekDates(
                period: .lastWeek, span: DateInterval(start: local(25, 11, 15, 41), end: end),
                tool: .codex, thisWeekStart: thisWeek.start)
        }
        XCTAssertEqual(dates(endingAt: local(2, 12)), "25 Nov–1 Dec")
        XCTAssertEqual(dates(endingAt: local(2, 12).addingTimeInterval(0.5)), "25 Nov–2 Dec")
        // A short Codex week that adjoins: its end half a second after midnight on 2 Dec,
        // this week from 00:00:01. A request at 00:00:00 belongs to it, so 2 Dec is its last
        // date, as the product line's `week ending 2 Dec` says.
        XCTAssertEqual(DisplayFormatter.shortWeekDates(
            period: .lastWeek,
            span: DateInterval(start: local(25, 11, 15, 41),
                               end: local(2, 12).addingTimeInterval(0.5)),
            tool: .codex, thisWeekStart: local(2, 12).addingTimeInterval(1)), "25 Nov–2 Dec")
        // The same held short week while `This week`'s lookup has failed: the title still
        // ends on 2 Dec, the last day being Codex's whether or not this week's start is known.
        // Claude's short week keeps its own rule (one second off: 1 Dec).
        func held(_ tool: Tool) -> String? {
            DisplayFormatter.localActivitySection(
                tool: tool, report: nil, attribution: nil, snapshot: snapshot(tool: tool),
                period: .lastWeek,
                periodReports: PeriodReports(entries: [:], reading: ReadingSpans(
                    reading: 1,
                    spans: [.lastWeek: .interval(DateInterval(
                                start: local(25, 11, 15, 41),
                                end: local(2, 12).addingTimeInterval(0.5))),
                            .thisWeek: .lookupFailed],
                    validUntil: nil)),
                now: now).titleDates
        }
        XCTAssertEqual(held(.codex), "25 NOV–2 DEC")
        XCTAssertEqual(held(.claude), "25 NOV–1 DEC")
        // The start alone never picks the last day: Claude given one keeps its own rule.
        XCTAssertEqual(DisplayFormatter.shortWeekDates(
            period: .lastWeek,
            span: DateInterval(start: local(25, 11, 15, 41),
                               end: local(2, 12).addingTimeInterval(0.5)),
            tool: .claude, thisWeekStart: local(2, 12).addingTimeInterval(1)), "25 Nov–1 Dec")
        // A week that adjoins (within 60 s) is not gapped: no dates.
        XCTAssertNil(DisplayFormatter.shortWeekDates(
            period: .lastWeek,
            span: DateInterval(start: thisWeek.start.addingTimeInterval(-7 * 86_400 - 60),
                               end: thisWeek.start.addingTimeInterval(-60)),
            tool: .codex, thisWeekStart: thisWeek.start))
    }

    /// On `This month` the cycle line is the account's: it stays when nothing was recorded here
    /// and only the estimate is drawn.
    /// Just after midnight, yesterday's last read had failed: today's first read is still to
    /// come, so `Today` reads as loading, not unavailable, and the value row has no figure. A
    /// failure observed today stays unavailable.
    func testYesterdaysFailureReadsAsLoadingAfterMidnight() {
        let midnight = Calendar.current.startOfDay(for: now)
        func today(_ state: DailyLocalReportState) -> LocalActivitySection {
            DisplayFormatter.localActivitySection(
                tool: .claude, report: state, attribution: nil, snapshot: snapshot(tool: .claude),
                period: .today, now: now)
        }
        let yesterday = today(.unavailable(retained: nil, failedAt: midnight.addingTimeInterval(-60)))
        XCTAssertEqual(yesterday.availability, .loading)
        XCTAssertEqual(yesterday.valueRows.first?.value, "—")
        let thisMorning = today(.unavailable(retained: nil, failedAt: midnight.addingTimeInterval(60)))
        XCTAssertEqual(thisMorning.availability, .unavailable)
    }

    func testTheCycleLineStaysWithoutALocalSummary() throws {
        let monthly = QuotaSnapshot(
            tool: .codex, primaryUsedPct: nil, primaryResetsAt: nil, secondaryUsedPct: nil,
            secondaryResetsAt: nil, rateLimitReached: nil,
            monthlyLimit: MonthlyLimit(limitAmount: 400, usedAmount: 90, remainingPercent: 78,
                                       resetsAt: now.addingTimeInterval(10 * 86_400)),
            planType: "enterprise")
        let s = DisplayFormatter.localActivitySection(
            tool: .codex, report: .available(report([], tool: .codex, sessions: 0, cache: nil)),
            attribution: nil, snapshot: monthly, period: .thisMonth,
            periodReports: [.thisMonth: .held(.read(.available(report([], tool: .codex, sessions: 0,
                                                                       cache: nil))),
                                              .thisMonth, for: monthly, now: now)],
            monthlyAttribution: MonthlyAttribution(localAmount: 0, offMachineAmount: 30,
                                                   unattributedAmount: 0, usedAmount: 30),
            now: now)
        XCTAssertNil(s.summary)
        let since = try XCTUnwrap(s.sinceLine)
        XCTAssertEqual(s.elsewhere?.value, "≈30 credits (est.)")
        // What the view draws: the cycle line and the estimate, with no local summary.
        let rows = s.visibleRows(projectsExpanded: false)
        XCTAssertTrue(rows.contains(.since(since)), "\(rows)")
        XCTAssertFalse(rows.contains(.summary))
        XCTAssertTrue(rows.contains(.elsewhere))
    }

    /// Two Codex apps and a newest project ranked sixth: on `Today` the app rows and model rows
    /// are drawn and no shown project carries the marker; on `This week` neither the app rows nor
    /// the model rows are drawn, and the marker does not move to a hidden row either.
    func testAppRowsModelRowsAndAHiddenNewestAcrossShortAndLongPeriods() {
        var projects: [DailyLocalReport.Project] = []
        for n in 1...7 {
            let tokens = 1_000 * (8 - n)
            let at: TimeInterval = n == 6 ? 13 * 3600 : TimeInterval(n) * 600
            projects.append(project("/Users/u/p\(n)", tokens: tokens, at: at,
                                    models: [("gpt-5.5", tokens)]))
        }
        let surfaces = [surface("Desktop", tokens: 20_000, at: 13 * 3600),
                        surface("CLI", tokens: 8_000, at: 600)]
        let r = report(projects, tool: .codex, surfaces: surfaces)
        let snap = QuotaSnapshot(tool: .codex, primaryUsedPct: 38,
                                 primaryResetsAt: now.addingTimeInterval(2 * 3600),
                                 primaryWindowSeconds: 18_000, secondaryUsedPct: 14,
                                 secondaryResetsAt: now.addingTimeInterval(3 * 86_400),
                                 rateLimitReached: false, planType: "plus")
        let today: LocalActivitySection = DisplayFormatter.localActivitySection(
            tool: .codex, report: .available(r), attribution: nil, snapshot: snap,
            period: .today, now: now)
        XCTAssertEqual(today.surfaces.map { $0.name }, ["Desktop", "CLI"])
        XCTAssertTrue(today.projects.contains { !$0.models.isEmpty })
        XCTAssertEqual(today.projects.count, 5)
        XCTAssertFalse(today.projects.contains { $0.isMostRecent }, "the newest is sixth")

        let held = PeriodReportEntry.held(.read(.available(r)), .thisWeek, for: snap, now: now)
        let week: LocalActivitySection = DisplayFormatter.localActivitySection(
            tool: .codex, report: .available(r), attribution: nil, snapshot: snap,
            period: .thisWeek, periodReports: [.thisWeek: held], now: now)
        XCTAssertEqual(week.period, LocalReportPeriod.thisWeek)
        XCTAssertTrue(week.surfaces.isEmpty)
        XCTAssertTrue(week.projects.allSatisfy { $0.models.isEmpty })
        XCTAssertFalse(week.projects.contains { $0.isMostRecent })
        guard case .expands(_, let hidden)? = week.overflow else {
            return XCTFail("expected an in-place overflow")
        }
        XCTAssertEqual(hidden.map { $0.name }, ["p6", "p7"])
        XCTAssertFalse(hidden.contains { $0.isMostRecent })
    }

    // MARK: - Token counts

    /// `Fmt.tokens` has a billions tier: a month of heavy use passes a billion tokens, and both
    /// Today's line and the History page's Tokens cell print it.
    func testTokensFormatterHasABillionsTier() {
        XCTAssertEqual(Fmt.tokens(540), "540")
        XCTAssertEqual(Fmt.tokens(980_000), "980k")
        XCTAssertEqual(Fmt.tokens(1_200_000), "1.2M")
        XCTAssertEqual(Fmt.tokens(999_900_000), "999.9M")
        XCTAssertEqual(Fmt.tokens(1_681_427_641), "1.68B")
    }
}
