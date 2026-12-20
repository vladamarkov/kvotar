import XCTest
@testable import KvotarCore

/// docs/spec/plan-check-v2.md, "Acceptance cases": one test per row, named after it, on both
/// tools where the row applies. Synthetic runs only. What only the window shows (words, which
/// weeks can be opened, the selection kept) is tested on the display model in KvotarUI.
final class AcceptanceCaseTests: PlanCheckRuleTestCase {

    let weekly = PlanCheckLimit.accountWeekly
    let five = PlanCheckLimit.accountFiveHour
    /// Claude cases with a ratio are asked at day 60: by day 63 the table's ratios are 90 days
    /// old, stale, and no ratio would be used.
    var now: TimeInterval { 60 * day }

    func rows(_ r: PlanCheckResult, _ limit: PlanCheckLimit) -> [PlanCheckHistory.Week] {
        r.weeklyHistory.record(limit)?.completed ?? []
    }

    func fact(_ r: PlanCheckResult, _ limit: PlanCheckLimit) -> PlanCheckResult.LimitFacts? {
        r.limitFacts.first { $0.limit == limit }
    }

    // MARK: No history

    /// "No Claude history": name the missing data, show the plan facts there are. And Codex.
    func testNoClaudeHistory() async throws {
        for tool in [Tool.claude, .codex] {
            let found = try await check(tool: tool, asOf: 60 * day)
            XCTAssertEqual(found.conclusion.rule, 8, "\(tool)")
            XCTAssertTrue(rows(found, weekly).allSatisfy { $0.missing == .beforeRecord }, "\(tool)")
            XCTAssertTrue(found.requestFacts.isEmpty)
            let compared = PlanComparison.compare(history: found.weeklyHistory, current: nil,
                                                  target: .custom(percent: 50), range: .eight,
                                                  table: table, asOf: date(60 * day))
            XCTAssertEqual(compared.outcome, .noUsablePeriods)
        }
    }

    /// "Open Claude week only": the current readings and any hit; no completed-week estimate.
    func testOpenClaudeWeekOnly() async throws {
        try await history(.claude, from: 59.5 * day, to: 60 * day, plan: "pro", weekly: { _ in 40 })
        let found = try await check(tool: .claude, asOf: 60 * day)
        XCTAssertEqual(found.weeklyHistory.open?.observed, 40)
        XCTAssertTrue(found.weeklyHistory.completed.allSatisfy { $0.observed == nil && $0.atLeast == nil })
        let compared = PlanComparison.compare(history: found.weeklyHistory, current: table.row("claude-pro"),
                                              target: .custom(percent: 50), range: .eight, table: table,
                                              asOf: date(60 * day))
        XCTAssertEqual(compared.outcome, .noUsablePeriods, "never divided by an empty set")
    }

    /// "One closed week plus current": one completed row with a figure, the rest before the record.
    func testOneClosedWeekPlusCurrent() async throws {
        try await history(.claude, from: 52 * day, to: 60 * day, plan: "pro", weekly: { _ in 20 })
        let found = try await check(tool: .claude, asOf: 60 * day)
        let withFigure = found.weeklyHistory.completed.filter { $0.missing == nil }
        XCTAssertEqual(withFigure.count, 1)
        XCTAssertEqual(withFigure.first?.period, found.weeklyHistory.completed.first?.period)
        XCTAssertNotNil(found.weeklyHistory.open?.observed)
        XCTAssertEqual(fact(found, weekly)?.weeksWithFigure, 1)
    }

    // MARK: Light and full histories

    /// "Twelve light weeks, no resets": zero resets; the cheaper plan only if every check passes.
    func testTwelveLightWeeksNoResets() async throws {
        try await history(from: 0, to: end)
        var found = try await check()
        XCTAssertTrue(found.resets.isEmpty)
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
        XCTAssertEqual(found.downgradeFit(to: "codex-go", in: table), .unknown, "Codex has no ratio")

        try await history(.claude, from: 0, to: end, plan: "pro")
        found = try await check(tool: .claude)
        XCTAssertTrue(found.resets.isEmpty)
        XCTAssertEqual(fact(found, weekly)?.filledWeeks, 0)
    }

    /// "Three full overall weeks, no Fable use, frequent disruption": overall pressure first; the
    /// Fable limit is shown with its own quiet figures.
    func testThreeFullOverallWeeksNoFableUseFrequentDisruption() async throws {
        let fable = PlanCheckLimit(slot: "secondary", model: "Fable", seconds: 604_800)
        try await history(.claude, from: 0, to: end, plan: "max",
                          models: { t in [M(key: "Fable", used: 0, reset: self.weeklyReset(t))] })
        for k in 0..<3 {
            let deadline = weeklyReset(end) - TimeInterval(k + 1) * 7 * day
            var t = deadline - 30 * minute
            while t < deadline {
                try await write(claude(five: L(5, t + 5 * hour), weekly: L(100, deadline),
                                       models: [M(key: "Fable", used: 0, reset: deadline)],
                                       credential: "max", at: t), at: t)
                t += 5 * minute
            }
        }
        let found = try await check(tool: .claude, answer: .often)
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 3, ranOutWeeks: 3))
        XCTAssertEqual(fact(found, weekly)?.filledWeeks, 3)
        let fableFacts = try XCTUnwrap(fact(found, fable))
        XCTAssertEqual(fableFacts.busiest?.percent, 0, "unused, and read: not missing")
        XCTAssertEqual(fableFacts.filledWeeks, 0)
    }

    /// "Light weekly use, five-hour meter full in three weeks": the short limit's risk, and the
    /// target's 5-hour allowance checked.
    func testLightWeeklyUseFiveHourFullInThreeWeeks() async throws {
        try await history(.claude, from: 0, to: now, plan: "max",
                          five: { t in [38, 45, 52].contains(Int(t / self.day)) && Int(t / 3600) % 24 == 12 ? 100 : 10 })
        let found = try await check(tool: .claude, asOf: now)
        XCTAssertEqual(rows(found, five).filter { ($0.observed ?? 0) >= 100 }.count, 3)
        let compared = PlanComparison.compare(history: found.weeklyHistory, current: table.row("claude-max"),
                                              target: .plan("claude-pro"), range: .eight, table: table,
                                              asOf: date(now))
        guard case .tooSmall(let limit, let weeks, _) = compared.outcome else { return XCTFail("\(compared.outcome)") }
        XCTAssertEqual(limit, five)
        XCTAssertEqual(weeks, 3)
    }

    /// "Missing model field": other limits keep their figures; a week without the model's field
    /// is not reported, never unused.
    func testMissingModelField() async throws {
        let m1 = PlanCheckLimit(slot: "secondary", model: "m1", seconds: 604_800)
        try await history(from: 0, to: end, models: { t in
            t < 49 * self.day ? [M(key: "m1", used: 20, reset: self.weeklyReset(t))] : []
        })
        let found = try await check()
        XCTAssertNotNil(rows(found, weekly).first?.observed)
        let newest = try XCTUnwrap(rows(found, m1).first)
        XCTAssertNil(newest.observed)
        XCTAssertEqual(newest.missing, .notReported)
    }

    /// "Missing five-hour field": the weekly evidence stays; no full-plan fit while the short
    /// limit is unknown.
    func testMissingFiveHourField() async throws {
        try await history(.claude, from: 0, to: now, plan: "max", five: { _ in nil })
        let found = try await check(tool: .claude, asOf: now)
        XCTAssertNotNil(rows(found, weekly).first?.observed)
        XCTAssertTrue(rows(found, five).allSatisfy { $0.observed == nil })
        let compared = PlanComparison.compare(history: found.weeklyHistory, current: table.row("claude-max"),
                                              target: .plan("claude-pro"), range: .eight, table: table,
                                              asOf: date(now))
        XCTAssertTrue(compared.weeks.contains { $0.limit == weekly && $0.share != nil }, "the weekly evidence stays")
        XCTAssertFalse(compared.weeks.contains { $0.limit == five && $0.share != nil })
        XCTAssertFalse(compared.fitsEveryLimit, "no full-plan fit while the short limit is unknown")
    }

    /// "One missing week in eight": the dates stay fixed and the gap shows. Claude keeps the
    /// unread week as a row; Codex knows no window no reading named, so the gap stands before
    /// the next window, not watched, and no window is made up for it.
    func testOneMissingWeekInEight() async throws {
        for tool in [Tool.codex, .claude] {
            let account = AccountKey(rawValue: "\(tool.rawValue):synthetic-gap")
            try await history(tool, from: 0, to: end, plan: tool == .codex ? "plus" : "pro", account: account,
                              skip: { (34 * self.day..<46 * self.day).contains($0) })
            let found = try await check(account, tool: tool)
            let eight = Array(found.weeklyHistory.assessment)
            XCTAssertEqual(eight.count, 8, "\(tool)")
            if tool == .claude {
                for (a, b) in zip(eight, eight.dropFirst()) { XCTAssertEqual(a.period.start, b.period.end, "\(tool)") }
                XCTAssertTrue(eight.contains { $0.missing == .notRead }, "\(tool)")
                continue
            }
            var gaps: [LimitWeeks.GapBefore] = []
            for (a, b) in zip(eight, eight.dropFirst()) {
                if let gap = a.period.gapBefore {
                    XCTAssertEqual(a.period.start - b.period.end, gap.seconds)
                    gaps.append(gap)
                } else {
                    XCTAssertEqual(a.period.start, b.period.end)
                }
            }
            XCTAssertEqual(gaps, [.init(seconds: Int(week), watched: false)])
            // Two runs later, the same dates.
            let later = try await check(account, tool: tool, asOf: end + 2 * hour)
            XCTAssertEqual(later.weeklyHistory.assessment.map(\.period), eight.map(\.period))
        }
    }

    /// "Light history, current week already full": the current contradiction before reassurance.
    func testLightHistoryCurrentWeekAlreadyFull() async throws {
        try await history(.claude, from: 0, to: end, plan: "pro", weekly: { $0 >= self.weeklyReset(self.end) - 7 * self.day ? 100 : 10 })
        let found = try await check(tool: .claude)
        XCTAssertNotEqual(found.conclusion, .roomToSpare(.toSpare))
        XCTAssertNotEqual(found.conclusion, .fits)
        XCTAssertEqual(found.weeklyHistory.open?.observed, 100)

        try await history(from: 0, to: end, weekly: { $0 >= self.end - 2 * self.day ? 100 : 10 })
        let codex = try await check()
        XCTAssertNotEqual(codex.conclusion, .roomToSpare(.toSpare))
    }

    // MARK: Company accounts

    /// "Company account, no hits": no inferred need, nothing for a request.
    func testCompanyAccountNoHits() async throws {
        try await history(from: 0, to: end)
        let found = try await check(payer: .company)
        if case .request = found.action { XCTFail("no inferred need: \(found.action)") }
        XCTAssertTrue(found.requestFacts.isEmpty)
    }

    /// "Company hits only in weeks five to eight back": the real dates in the eight weeks; no
    /// recurring pressure now.
    func testCompanyHitsOnlyInWeeksFiveToEightBack() async throws {
        try await history(from: 0, to: end)
        try await weeklyRunOut(before: deadline(week: 5) + 3 * day)
        try await weeklyRunOut(before: deadline(week: 6) + 3 * day)
        let found = try await check(payer: .company)
        XCTAssertNotEqual(found.conclusion.rule, 3)
        let facts = try XCTUnwrap(found.requestFacts.first { $0.limit == weekly })
        XCTAssertEqual(facts.filled.count, 2)
        let order = found.weeklyHistory.assessment.map(\.period)
        XCTAssertTrue(facts.filled.allSatisfy { (order.firstIndex(of: $0) ?? 0) >= 4 })
    }

    // MARK: Resets and short windows

    /// "Unconfirmed early drop, 84 → 35 → 46": the drop moved the deadline, so the window ended
    /// early at 84 %: an early end counted neither way until answered; only the affected limit
    /// asked about; no projected crossing. 35 → 46 is the next window, This week.
    func testUnconfirmedEarlyDrop84To35To46() async throws {
        try await history(to: 55 * day)
        let fall = 58 * day + 2 * minute
        for (at, used, reset) in [(56 * day, 0.0, 60 * day), (58 * day, 84, 60 * day),
                                  (fall, 35, fall + 7 * day), (59 * day, 46, fall + 7 * day)] {
            try await write(codex(five: L(5, at + 5 * hour), weekly: L(used, reset), at: at), at: at)
        }
        let found = try await check(asOf: 60 * day)
        let ended = try XCTUnwrap(rows(found, weekly).first)
        XCTAssertTrue(ended.period.endedEarly)
        XCTAssertEqual(ended.period.end, time(fall))
        XCTAssertEqual(ended.atLeast, 84)
        XCTAssertFalse(ended.rescued)
        XCTAssertEqual(found.weeklyHistory.open?.period.start, time(fall))
        XCTAssertEqual(found.weeklyHistory.open?.observed, 46)
        let event = try XCTUnwrap(found.resets.first { $0.reset.usedAt == 84 })
        XCTAssertTrue(event.asks)
        XCTAssertEqual(event.reset.limit, weekly, "only the limit that fell")
        XCTAssertEqual(event.reset.windowEnd?.percent, 84)
        XCTAssertEqual(event.reset.windowEnd?.pressure, false)
        XCTAssertFalse(found.resets.contains { $0.reset.limit == five }, "the 5-hour limit never fell")
        XCTAssertNil(event.reset.crossing)
    }

    /// "One short Codex window": one partial window described; cost and capacity apart. Readings
    /// for a day, in the window that began on day 59: This week, as in the popover.
    func testOneShortCodexWindow() async throws {
        try await history(from: 59 * day, to: 60 * day, weekly: { _ in 30 })
        let found = try await check(asOf: 60 * day)
        let open = try XCTUnwrap(found.weeklyHistory.open)
        XCTAssertEqual(open.period.start, time(59 * day))
        XCTAssertEqual(open.observed, 30)
        XCTAssertFalse(open.covered, "a partial window")
        XCTAssertEqual(rows(found, weekly), [], "no finished window")
        let compared = PlanComparison.compare(history: found.weeklyHistory, current: table.row("codex-plus"),
                                              target: .custom(percent: 50), range: .eight, table: table,
                                              asOf: date(60 * day))
        XCTAssertNil(compared.priceDifference, "a custom target has no price")
        guard case .noUsablePeriods = compared.outcome else { return XCTFail("\(compared.outcome)") }
    }

    /// "Open Codex window only": progress inside the open window, This week; proven hits only,
    /// a warning now and never a finished week.
    func testOpenCodexWindowOnly() async throws {
        try await history(from: 59.8 * day, to: 60 * day, weekly: { _ in 100 })
        let found = try await check(asOf: 60 * day)
        let facts = try XCTUnwrap(fact(found, weekly))
        XCTAssertEqual(facts.weeksWithFigure, 0, "no finished window")
        XCTAssertEqual(facts.filledWeeks, 0)
        let open = try XCTUnwrap(found.weeklyHistory.open, "the open window is This week")
        XCTAssertNotNil(open.hit, "a reading at 100 % proves the hit")
        XCTAssertEqual(open.hit?.claim, .counted)
        XCTAssertEqual(found.weeklyHistory.recentCountedHits, 0, "the open window warns; it is no finished week")
        XCTAssertFalse(open.covered, "progress so far, not a watched week")
        let compared = PlanComparison.compare(history: found.weeklyHistory, current: table.row("codex-plus"),
                                              target: .custom(percent: 50), range: .eight, table: table,
                                              asOf: date(60 * day))
        XCTAssertFalse(compared.fitsEveryLimit)
        if case .fits = compared.outcome { XCTFail("no reassurance from one partial slot") }
    }

    // MARK: Comparison rows

    /// "Switch 4, 8 and 12 weeks at 200%": each range shows its own weeks, a week keeps its share
    /// whichever range shows it, and the recommendation stays. Both tools.
    func testSwitch4812WeeksAt200Percent() async throws {
        for tool in [Tool.codex, .claude] {
            let account = AccountKey(rawValue: "\(tool.rawValue):synthetic-range")
            try await history(tool, from: 0, to: now, plan: tool == .codex ? "plus" : "pro", account: account,
                              weekly: { $0 > 40 * self.day ? 30 : 10 })
            let found = try await check(account, tool: tool, asOf: now)
            var seen: [LimitWeeks.Week: Double] = [:]
            for range in PlanComparison.Range.allCases {
                let r = found.compare(target: .custom(percent: 200), range: range, table: table)
                let rows = r.weeks.filter { $0.limit == weekly }
                // Codex's windows exist only where a reading named them: nine finished since
                // day 0. Claude's provider weeks go back as far as the range.
                let count = tool == .codex ? min(range.rawValue, 9) : range.rawValue
                XCTAssertEqual(rows.count, count, "\(tool) \(range)")
                // The newest weeks, exactly, on the deadlines, the newest finished one on day 59.
                let end = time(59 * day)
                let expected = (0..<count).map { k in
                    LimitWeeks.Week(start: end - Int(week) * (k + 1), end: end - Int(week) * k, isOpen: false,
                                    scheduledEnd: tool == .codex ? end - Int(week) * k : nil)
                }
                XCTAssertEqual(rows.map(\.period).sorted { $0.start > $1.start }, expected, "\(tool) \(range)")
                for row in rows {
                    guard let value = row.share?.value else { continue }
                    if let before = seen[row.period] { XCTAssertEqual(before, value, "\(tool)") }
                    seen[row.period] = value
                }
            }
            XCTAssertTrue(seen.values.contains(5), "10 % of today's allowance is 5 % of twice it: \(tool)")
            let again = try await check(account, tool: tool, asOf: now)
            XCTAssertEqual(again.conclusion, found.conclusion, "\(tool)")
            XCTAssertEqual(again.action, found.action, "\(tool)")
        }
    }

    /// Max 5x, its tier confirmed by the profile, read every 4 hours to day 60.
    func confirmedMax(state: PlanCheckState? = nil) async throws -> PlanCheckResult {
        if state == nil {
            var at = 0.0
            while at <= now {
                let profile = self.profile(pro: false, max: true, tier: "default_claude_max_5x", readAt: at)
                try await write(claude(five: L(12, at + 5 * hour), weekly: L(14, weeklyReset(at)),
                                       profile: profile, credential: nil, at: at), at: at)
                at += 4 * hour
            }
        }
        return try await check(tool: .claude, asOf: now, state: state)
    }

    /// "Current monthly price 15, smaller plan 20 in same currency": it costs 5 more, and no
    /// saving is suggested.
    func testCurrentMonthlyPrice15SmallerPlan20() async throws {
        let plain = try await confirmedMax()
        guard case .rows(let ids)? = plain.plan.identity else { return XCTFail("no rows") }
        var state = PlanCheckState()
        state.enteredPrice = .init(amount: "15", currency: "USD", rows: ids, tier: plain.plan.tier, at: time(now))
        let found = try await confirmedMax(state: state)
        XCTAssertEqual(found.compare(target: .plan("claude-pro"), table: table).priceDifference, 5)
        XCTAssertEqual(found.action, .none(.smallerNotCheaperAtYourPrice), "the saving claim is removed")
    }

    /// "Price currency, cadence or payer differs": the facts apart, no difference. An entered price
    /// is taken as monthly; nothing records another cadence, so it is never compared as one.
    func testPriceCurrencyCadenceOrPayerDiffers() async throws {
        let plain = try await confirmedMax()
        guard case .rows(let ids)? = plain.plan.identity else { return XCTFail("no rows") }
        var state = PlanCheckState()
        state.enteredPrice = .init(amount: "90", currency: "EUR", rows: ids, tier: plain.plan.tier, at: time(now))
        let euro = try await confirmedMax(state: state)
        XCTAssertEqual(euro.action, .none(.pricesNotComparable), "no order between two currencies")
        var r = euro.compare(target: .plan("claude-pro"), table: table)
        XCTAssertNil(r.priceDifference)
        XCTAssertTrue(r.unknowns.contains(.priceNotComparable))
        state.enteredPrice = nil
        state.payer = .init(.company, at: time(now))
        r = try await confirmedMax(state: state).compare(target: .plan("claude-pro"), table: table)
        XCTAssertNil(r.priceDifference)
        XCTAssertTrue(r.unknowns.contains(.priceNotComparable))
    }

    /// "Capped reading with final 32 hours missing": the recorded use is a minimum; extra demand
    /// is unknown and can change the answer. The window ends on day 59; its last 32 hours unread.
    func testCappedReadingWithFinal32HoursMissing() async throws {
        let windowEnd = 59 * day
        try await history(from: 0, to: now, skip: { $0 > windowEnd - 32 * self.hour && $0 < windowEnd },
                          weekly: { (57 * self.day..<59 * self.day).contains($0) ? 100 : 10 })
        let found = try await check(asOf: now)
        let newest = try XCTUnwrap(rows(found, weekly).first)
        XCTAssertEqual(newest.period.end, time(windowEnd))
        XCTAssertNotNil(newest.hit, "it reached 100 %")
        XCTAssertEqual(newest.atLeast, 100, "the window's own reading at 100 %: a minimum")
        XCTAssertNil(newest.atMost, "the most is unknown")
        XCTAssertFalse(newest.covered)
        let r = found.compare(target: .custom(percent: 200), table: table)
        XCTAssertTrue(r.unknowns.contains { if case .capped = $0 { true } else { false } }, "\(r.unknowns)")
        guard case .demandUnknown = r.outcome else { return XCTFail("\(r.outcome)") }
    }

    /// "Verified weekly ratio and unknown short-limit ratio": Pro to Ultra has a stated weekly
    /// ratio and no 5-hour one: a weekly estimate only, the missing comparison named, no whole-plan fit.
    func testVerifiedWeeklyRatioAndUnknownShortLimitRatio() async throws {
        try await history(.claude, from: 0, to: now, plan: "pro", five: { _ in 6 }, weekly: { _ in 8 })
        let found = try await check(tool: .claude, asOf: now)
        let r = found.compare(target: .plan("claude-ultra"), table: table)
        let weeklyShares = r.weeks.filter { $0.limit == weekly }.compactMap(\.share)
        XCTAssertFalse(weeklyShares.isEmpty)
        XCTAssertTrue(weeklyShares.allSatisfy { !$0.estimated }, "stated, not derived")
        XCTAssertTrue(r.weeks.filter { $0.limit == five }.allSatisfy { $0.share == nil })
        XCTAssertTrue(r.unknowns.contains { u in
            switch u {
            case .noRatio(let limit, _), .absentLimit(let limit, _): return limit == "five_hour"
            default: return false
            }
        }, "\(r.unknowns)")
        XCTAssertFalse(r.fitsEveryLimit)
    }

    // MARK: Pressure and its dates

    /// "Two hits in the newest four completed weeks versus two only in the earlier four":
    /// recurring pressure for the first account only; both show their two dated observations.
    func testTwoHitsInTheNewestFourVersusTwoOnlyInTheEarlierFour() async throws {
        let recent = AccountKey(rawValue: "codex:synthetic-recent")
        let earlier = AccountKey(rawValue: "codex:synthetic-earlier")
        try await history(from: 0, to: end, account: recent)
        try await history(from: 0, to: end, account: earlier)
        for k in [0, 2] { try await weeklyRunOut(before: deadline(week: k), account: recent) }
        for k in [5, 6] { try await weeklyRunOut(before: deadline(week: k), account: earlier) }
        let a = try await check(recent)
        let b = try await check(earlier)
        XCTAssertEqual(a.conclusion.rule, 3)
        XCTAssertNotEqual(b.conclusion.rule, 3)
        for r in [a, b] {
            XCTAssertEqual(r.requestFacts.first { $0.limit == weekly }?.filled.count, 2)
            XCTAssertEqual(r.weeklyHistory.assessment.flatMap(\.datedHits).count, 2)
        }
    }

    /// "Late imported hit overlaps a native reading": the run-out counts once. Readings of another
    /// plan never cover a week, though the same readings of the plan now do.
    func testLateImportedHitOverlapsANativeReading() async throws {
        try await history(from: 44.6 * day, to: now, weekly: { $0 < 45 * self.day ? 100 : 10 })
        let late = EarlyLook.Older.Reading(at: time(44.5 * day), percent: 100, reset: time(45 * day),
                                           source: .codexLog)
        // Every 4 hours through the slot of days 32 to 39, both account limits.
        var quiet: [EarlyLook.Older.Reading] = []
        var d = 31.0
        while d <= 40 {
            let t = d * day
            quiet.append(.init(at: time(t), percent: 20, reset: time(weeklyReset(t)), source: .kvotar))
            quiet.append(.init(at: time(t), percent: 5, reset: time(t + 5 * hour), source: .kvotar,
                               limit: five))
            d += 4.0 / 24
        }
        func evaluate(_ word: String) async throws -> PlanCheckResult {
            try await flush()
            held = []
            return PlanCheck.evaluate(.init(
                tool: .codex, account: codexKey, runs: try await runs(.codex, codexKey), table: table,
                asOf: date(now), calendar: utcCalendar, state: .init(),
                older: .init(readings: [late] + quiet, words: [.init(at: time(0), word: word)], planNow: "plus")))
        }
        let mine = try await evaluate("plus")
        let slot = try XCTUnwrap(rows(mine, weekly).first { $0.period.start <= time(44.5 * day) && time(44.5 * day) < $0.period.end })
        XCTAssertEqual(slot.datedHits.count, 1, "one event, not two")
        XCTAssertEqual(rows(mine, weekly).compactMap(\.hit).count, 1)
        let quietSlot = { (r: PlanCheckResult) in
            self.rows(r, self.weekly).first { $0.period.start <= self.time(35 * self.day) && self.time(35 * self.day) < $0.period.end }
        }
        XCTAssertEqual(quietSlot(mine)?.covered, true, "readings of the plan now cover it")
        let other = try await evaluate("pro")
        XCTAssertEqual(quietSlot(other)?.covered, false, "another plan's readings never do")
    }

    /// "Overall and model deadlines differ": each limit's weeks are on its own dates, and a
    /// Fable-only reset leaves the overall limit's use as it was.
    func testOverallAndModelDeadlinesDiffer() async throws {
        let fable = PlanCheckLimit(slot: "secondary", model: "Fable", seconds: 604_800)
        let fableReset = { (t: TimeInterval) in self.weeklyReset(t - 3 * self.day) + 3 * self.day }
        let plain = AccountKey(rawValue: "claude:synthetic-plain")
        let reset = AccountKey(rawValue: "claude:synthetic-reset")
        for account in [plain, reset] {
            try await history(.claude, from: 0, to: now, plan: "max", account: account, weekly: { _ in 40 },
                              models: { t in
                                  // Fable falls to zero on day 52 for `reset`, before its deadline.
                                  if account == reset, t >= 52 * self.day, t < fableReset(52 * self.day) {
                                      return [M(key: "Fable", used: 0, reset: 52 * self.day + 7 * self.day)]
                                  }
                                  return [M(key: "Fable", used: 30, reset: fableReset(t))]
                              })
        }
        let a = try await check(plain, tool: .claude, asOf: now)
        let b = try await check(reset, tool: .claude, asOf: now)
        let overall = rows(a, weekly).map(\.period)
        let model = rows(a, fable).map(\.period)
        XCTAssertFalse(model.isEmpty)
        XCTAssertTrue(Set(model).isDisjoint(with: Set(overall)), "the model's weeks on its own dates")
        // Exactly: the account's newest completed week ends on day 59, Fable's three days earlier
        // in the cycle, on day 55.
        XCTAssertEqual(overall.first, .init(start: time(52 * day), end: time(59 * day), isOpen: false))
        XCTAssertEqual(model.first, .init(start: time(48 * day), end: time(55 * day), isOpen: false))
        XCTAssertEqual(rows(a, weekly).first { $0.period.isOpen }?.period, nil, "the open week is apart")
        XCTAssertEqual(a.weeklyHistory.record(fable)?.open?.period, .init(start: time(55 * day), end: time(62 * day), isOpen: true))
        let fableFall = try XCTUnwrap(b.resets.first { $0.reset.limit == fable }?.reset)
        XCTAssertEqual(fableFall.oldDeadline, time(55 * day), "before Fable's own deadline, not the account's")
        XCTAssertTrue(b.resets.contains { $0.reset.limit == fable }, "the Fable reset is recorded")
        XCTAssertFalse(b.resets.contains { $0.reset.limit == weekly })
        XCTAssertEqual(rows(b, weekly).map(\.atLeast), rows(a, weekly).map(\.atLeast), "overall use unchanged")
    }

    // MARK: Also verified

    /// Several resets and repeated 100 % readings in one week make one week.
    func testRepeatedFullReadingsAndResetsInOneWeekMakeOneWeek() async throws {
        try await history(from: 0, to: 55 * day)
        for at in [56 * day, 56.5 * day, 57 * day] {
            try await write(codex(five: L(5, at + 5 * hour), weekly: L(100, 59 * day), at: at), at: at)
        }
        try await write(codex(five: L(5, 57.2 * day + 5 * hour), weekly: L(20, 59 * day), at: 57.2 * day), at: 57.2 * day)
        try await write(codex(five: L(5, 58 * day + 5 * hour), weekly: L(100, 59 * day), at: 58 * day), at: 58 * day)
        let found = try await check(asOf: 60 * day)
        XCTAssertEqual(found.weeklyHistory.recentCountedHits, 1)
        XCTAssertEqual(fact(found, weekly)?.filledWeeks, 1)
    }
}
