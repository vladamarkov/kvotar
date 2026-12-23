import XCTest
import KvotarCore
@testable import KvotarUI

/// The evidence the plan's test table names case by case, each from a synthetic history run
/// through the real rules (docs/spec/stops-and-plan-check.md, "The conclusion").
final class PlanCheckEvidenceTests: XCTestCase {
    typealias F = PlanCheckFixtures
    typealias L = PlanCheckFixtures.L
    let day = F.day, hour = F.hour, minute = F.minute, end = F.end

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private func codex() -> F.Recorder { F.Recorder(tool: .codex, account: F.codexKey) }
    private func claude() -> F.Recorder { F.Recorder(tool: .claude, account: F.claudeKey) }
    private var at: Int { Int(F.base.timeIntervalSince1970 + end) }

    private func panel(_ r: F.Recorder, asOf: TimeInterval? = nil, state: PlanCheckState = .init(),
                       table: PlanTable?? = nil) throws -> (PlanCheckResult, PlanCheckPanel) {
        let t = try table ?? PlanCheckTestTable.load()
        let asOf = asOf ?? end
        let result = r.evaluate(asOf: asOf, table: t, state: state)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: "ana@example.com", identified: true,
                                                                  planBadge: nil, table: t, now: F.base + asOf))
        return (result, panel)
    }

    /// The comparison's suggestion for the same record, whatever the heading shows of it.
    private func suggestion(_ r: F.Recorder, asOf: TimeInterval? = nil,
                            state: PlanCheckState = .init()) throws -> PlanCheckPanel.Suggestion? {
        let t = try PlanCheckTestTable.load()
        let asOf = asOf ?? end
        let result = r.evaluate(asOf: asOf, table: t, state: state)
        return PlanCheckTestTable.suggestion(result, context: .init(email: "ana@example.com", identified: true,
                                                                    planBadge: nil, table: t, now: F.base + asOf))
    }

    private func words(_ p: PlanCheckPanel) -> [String] { [p.heading] + p.sentences }

    /// A saved reset used at `used` % `days` before the deadline, the weekly at 5 % after it.
    private func rescue(_ r: F.Recorder, before d: TimeInterval, used: Double = 92, count: Int = 3,
                        counted: Bool = true, at offset: TimeInterval? = nil) {
        let a = offset ?? d - 3 * day + 2 * hour
        r.write(r.codex(five: L(5, a + 5 * hour), weekly: L(used, d),
                        saved: counted ? SavedResets(count: count, complete: true) : nil, at: a), at: a)
        r.write(r.codex(five: L(5, a + 5 * hour), weekly: L(0, d),
                        saved: counted ? SavedResets(count: count - 1, complete: true) : nil, at: a + 2 * minute),
                at: a + 2 * minute)
    }

    private func rescued(_ d: TimeInterval) -> (TimeInterval) -> Bool {
        let a = d - 3 * day + 2 * hour
        return { t in t > a && t < d }
    }

    /// Weekly resets on the boundaries of the weeks counted back from `end`, two run-outs in the
    /// two oldest of the last four weeks, and around the boundary a week ago: 10 % four minutes
    /// before it and 24 % four minutes after. `unread` leaves the week before that boundary unread.
    private func boundaryHistory(unread: Bool) -> F.Recorder {
        let r = codex()
        let week = 7 * day
        let b = end - week
        func reset(_ t: TimeInterval) -> TimeInterval { end - week * ((end - t) / week).rounded(.down) + (t.truncatingRemainder(dividingBy: week) == end.truncatingRemainder(dividingBy: week) ? week : 0) }
        var t: TimeInterval = 0
        while t <= end {
            defer { t += 4 * hour }
            if abs(t - b) < 4 * hour { continue }
            if unread && t > b - week && t < b { continue }
            let full = [end - 2 * week, end - 3 * week].contains { t > $0 - 30 * minute && t < $0 }
            r.write(r.codex(five: L(5, t + 5 * hour), weekly: L(full ? 100 : t > b ? 24 : 5, reset(t)), at: t), at: t)
        }
        for d in [end - 2 * week, end - 3 * week] {
            var u = d - 30 * minute
            while u < d {
                r.write(r.codex(five: L(5, u + 5 * hour), weekly: L(100, d), at: u), at: u)
                u += 5 * minute
            }
        }
        if !unread {
            r.write(r.codex(five: L(5, b), weekly: L(10, b), at: b - 4 * minute), at: b - 4 * minute)
        }
        r.write(r.codex(five: L(5, b + 5 * hour), weekly: L(24, b + week), at: b + 4 * minute), at: b + 4 * minute)
        return r
    }

    /// Claude's weekly limit full from day 50, 10 pm UTC, to its reset on day 52: closed 30
    /// minutes, then on usage credits, then closed 40 minutes the next local day, then on credits.
    private func twoClosings() -> F.Recorder {
        let r = claude()
        let start = 50 * day + 14 * hour, d = F.deadline(week: 1)
        r.history(plan: "pro", skip: { t in t >= start && t < d + hour })
        let off = ExtraUsage(isEnabled: false, currency: "USD", currencyExponent: 2)
        let on = ExtraUsage(isEnabled: true, monthlyLimit: 20_000, usedCredits: 5, currency: "USD", currencyExponent: 2)
        let closed: [(TimeInterval, TimeInterval)] = [(start, start + 30 * minute),
                                                      (start + 20 * hour, start + 20 * hour + 40 * minute)]
        var t = start
        while t < d {
            let isClosed = closed.contains { t >= $0.0 && t < $0.1 }
            r.write(r.claude(five: L(5, t + 5 * hour), weekly: L(100, d), extra: isClosed ? off : on, at: t), at: t)
            t += isClosed ? 5 * minute : (closed.contains { t + 30 * minute > $0.0 && t < $0.1 } ? 5 * minute : 30 * minute)
        }
        r.write(r.claude(five: L(5, d + 5 * hour), weekly: L(0, d + 7 * day), at: d + minute), at: d + minute)
        return r
    }

    /// Five-hour stops on four days, with the weekly limit run out `weeklyHits` times in one week.
    private func fiveHourDays(weeklyHits: Int) -> F.Recorder {
        let r = codex()
        let w = F.deadline(week: 1), first = w - 2 * day + 10 * hour
        r.history(skip: { t in t > first - hour && t < w })
        for d in [44.0, 50, 53, 56] { r.fiveHourStop(at: d * day + 9 * hour, minutes: 58) }
        if weeklyHits == 2 {
            var t = first
            while t < first + 30 * minute {
                r.write(r.codex(five: L(5, t + 5 * hour), weekly: L(100, w), at: t), at: t)
                t += 5 * minute
            }
            r.write(r.codex(five: L(5, t + 5 * hour), weekly: L(0, w), at: first + 35 * minute), at: first + 35 * minute)
        }
        var t = first + hour
        while t < w - hour {
            r.write(r.codex(five: L(5, t + 5 * hour), weekly: L(10, w), at: t), at: t)
            t += 4 * hour
        }
        r.weeklyRunOut(before: w)
        return r
    }

    /// Claude Pro with its weekly limit out in two weeks and $90 of usage credits spent, the
    /// figure read at the end; `managed` makes it an organization's meter.
    private func spendHistory(managed: Bool) -> F.Recorder {
        let r = claude()
        let extra = ExtraUsage(isEnabled: true, monthlyLimit: 20_000, usedCredits: 90, currency: "USD",
                               managedByOrganization: managed, currencyExponent: 2)
        r.history(plan: "pro", extra: extra)
        for d in [F.deadline(week: 0), F.deadline(week: 1)] {
            var t = d - 30 * minute
            while t < d {
                r.write(r.claude(five: L(5, t + 5 * hour), weekly: L(100, d), extra: extra, at: t), at: t)
                t += 5 * minute
            }
        }
        return r
    }

    /// The monthly history of the `schedule` fixture with its rises moved to the 20th: the
    /// reaches are named by month, the rises by their own days.
    private func midMonthSchedule() -> F.Recorder {
        let r = codex()
        let jan20 = F.offset(1, 20), feb1 = F.offset(2, 1), feb20 = F.offset(2, 20), mar1 = F.offset(3, 1)
        let apr1 = F.offset(4, 1), until = mar1 + 9 * day
        var t: TimeInterval = 0
        while t <= until {
            let reset = t < feb1 ? feb1 : t < mar1 ? mar1 : apr1
            let monthStart = reset == feb1 ? F.offset(1, 1) : reset == mar1 ? feb1 : mar1
            let cap: Double = t < jan20 ? 1_000 : t < feb20 ? 1_100 : 1_200
            let reach = monthStart + 24 * day
            let used = t >= reach ? cap : cap * 0.9 * min(1, (t - monthStart) / (24 * day))
            r.write(r.codex(plan: "business", monthly: MonthlyLimit(limitAmount: cap, usedAmount: used,
                                                                    remainingPercent: 0, resetsAt: F.base + reset),
                            at: t), at: t)
            t += 4 * hour
        }
        return r
    }

    private func comparisonLines(_ p: PlanCheckPanel, _ title: String) -> [String] {
        let rows = p.comparison.map { [$0.current] + $0.options + [$0.keep] } ?? []
        return rows.first { $0.title.hasPrefix(title) }?.lines ?? []
    }

    // MARK: Weeks

    func testEachWeekCountsOnce() throws {
        let r = codex()
        let w1 = F.deadline(week: 1), w2 = F.deadline(week: 2)
        r.history(skip: { t in self.rescued(w1)(t) || self.rescued(w2)(t) })
        rescue(r, before: w1, count: 3)
        rescue(r, before: w2, count: 5)
        r.weeklyRunOut(before: F.deadline(week: 0))
        let (result, p) = try panel(r)
        XCTAssertEqual(result.conclusion, .weeklyKeepsRunningOut(weeks: 3, ranOutWeeks: 1))
        XCTAssertEqual(words(p), ["Your weekly limit keeps getting tight.",
                                  "In the last 4 weeks, it ran out in 1 and a saved reset kept it open in 2.",
                                  "Codex was closed for about 30m in total."])
    }

    func testTwoHitsInOneWeek() throws {
        let r = codex()
        let w1 = F.deadline(week: 1), first = w1 - 3 * day + 2 * hour
        r.history(skip: { t in t > first && t < w1 })
        rescue(r, before: w1, count: 3, at: first)
        rescue(r, before: w1, count: 2, at: first + day)
        r.weeklyRunOut(before: F.deadline(week: 0))
        let (_, p) = try panel(r)
        XCTAssertEqual(p.sentences.first, "In the last 4 weeks, it ran out in 1 and a saved reset kept it open in 1.",
                       "two saved resets in one week are one week")
        XCTAssertEqual(p.why.dated.map(\.value), ["saved reset used at 92%", "saved reset used at 92%"])
    }

    func testARescueAloneClaimsNothingMore() throws {
        let r = codex()
        let w1 = F.deadline(week: 1), w2 = F.deadline(week: 2)
        r.history(skip: { t in self.rescued(w1)(t) || self.rescued(w2)(t) })
        rescue(r, before: w1, count: 3)
        rescue(r, before: w2, count: 5)
        let (_, p) = try panel(r)
        XCTAssertEqual(words(p), ["Your weekly limit keeps getting tight.",
                                  "A saved reset kept it open in 2 of the last 4 weeks."])
        let all = (words(p) + p.why.facts).joined(separator: " ")
        XCTAssertFalse(all.contains("closed"), "no closed time")
        XCTAssertFalse(all.contains("credits"), "and no credits")
        XCTAssertTrue(p.why.stops.isEmpty)
    }

    func testNoTotalWithoutEveryLength() throws {
        let r = codex()
        r.history()
        r.fiveHourStop(at: 50 * day + 9 * hour, minutes: 58)
        // Full, then no reading for 8 hours: its length is not known.
        let u = 54 * day + 9 * hour
        r.write(r.codex(five: L(100, u + 2 * hour), weekly: L(10, r.weeklyReset(u)), at: u), at: u)
        r.write(r.codex(five: L(0, u + 13 * hour), weekly: L(10, r.weeklyReset(u)), at: u + 8 * hour), at: u + 8 * hour)
        // Still closed at the end.
        var t = end + 10 * minute
        while t <= end + 40 * minute {
            r.write(r.codex(five: L(100, end + 2 * hour), weekly: L(10, r.weeklyReset(t)), at: t), at: t)
            t += 5 * minute
        }
        let (_, p) = try panel(r, asOf: end + 40 * minute)
        XCTAssertEqual(words(p), ["Your 5-hour limit keeps running out.", "It closed Codex on 3 of the last 30 days."])
        XCTAssertEqual(p.why.stops.map(\.value), ["still closed", "length unknown", "closed about 59m"])
        XCTAssertTrue(p.why.facts.contains("Kvotar recorded 3 blocks in the last 30 days."))
    }

    /// A day on usage credits is a row of its own and no closed day.
    func testACreditsOnlyRowAddsNoDay() throws {
        let r = claude()
        r.history(plan: "pro")
        let on = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 10, currency: "USD", currencyExponent: 2)
        for (d, extra) in [(44.0, nil), (50, nil), (53, nil), (56, on)] as [(TimeInterval, ExtraUsage?)] {
            let a = d * day + 9 * hour
            var t = a
            while t < a + hour {
                r.write(r.claude(five: L(100, a + hour), weekly: L(10, r.weeklyReset(t)), extra: extra, at: t), at: t)
                t += 5 * minute
            }
            r.write(r.claude(five: L(0, a + 6 * hour), weekly: L(10, r.weeklyReset(t)), at: a + hour + minute),
                    at: a + hour + minute)
        }
        let (result, p) = try panel(r)
        XCTAssertEqual(result.conclusion, .fiveHourKeepsRunningOut(days: 3))
        XCTAssertEqual(p.sentences.first, "It closed Claude on 3 of the last 30 days, for about 3h 3m in total.")
        XCTAssertEqual(p.why.stops.first?.value, "limit spent · usage credits were available")
    }

    // MARK: Words of single rules

    /// A reset at 92 % that Kvotar can't place as a saved reset: the week is proven tight, and
    /// nothing says it may have got tight.
    func testPossibleRescueWords() throws {
        let r = codex()
        let w1 = F.deadline(week: 1)
        r.history(skip: rescued(w1))
        rescue(r, before: w1, counted: false)
        let (_, p) = try panel(r)
        XCTAssertEqual(words(p), ["No recurring pattern yet.", "1 of the last 4 weeks got tight.",
                                  "The weekly limit was reset early, and Kvotar couldn’t tell whether a saved reset was used."])
    }

    func testRule7KeepsTheFact() throws {
        let r = codex()
        let d = F.deadline(week: 2)
        r.history(models: { t in [("Fable", L(10, r.weeklyReset(t)))] })
        r.write(r.codex(five: L(5, d + 4 * hour), weekly: L(10, d), models: [("Fable", L(100, d))], at: d - hour),
                at: d - hour)
        let (result, p) = try panel(r, state: .init(answer: .init(.often, at: at - Int(3 * day))))
        XCTAssertEqual(result.conclusion.rule, 7)
        XCTAssertEqual(words(p), ["This plan is tight for you.",
                                  "On Mar 16 you said limits made you change or delay work often.",
                                  "Fable reached its weekly limit in 1 of the last 4 weeks."])
    }

    func testRule9Dates() throws {
        let (result, p) = try panel(midMonthSchedule(), asOf: F.offset(3, 1) + 9 * day)
        XCTAssertEqual(result.conclusion.rule, 9)
        XCTAssertEqual(words(p), ["Your monthly limit rises on a schedule.", "It was reached in January and February.",
                                  "It went up by 100 credits on Jan 20 and Feb 20."])
    }

    func testRule10Closings() throws {
        let (_, p) = try panel(twoClosings())
        XCTAssertEqual(words(p), ["One long interruption in the last 30 days.",
                                  "Access was closed twice, for about 1h 10m in total."])
        XCTAssertEqual(try PlanCheckTestTable.fixture("one-long").panel.sentences,
                       ["Kvotar first saw access closed on Mar 6."], "one closing already under way")
    }

    func testRule4WeeklyWords() throws {
        XCTAssertEqual(try panel(fiveHourDays(weeklyHits: 2)).1.sentences.last,
                       "Your weekly limit also ran out in one week.")
        XCTAssertEqual(try panel(fiveHourDays(weeklyHits: 1)).1.sentences.last,
                       "Your weekly limit also ran out once.")
    }

    // MARK: Prices and spend

    /// After an entered price ended a suggestion, under its Keep heading: the note says why,
    /// above the one prominent Compare plans.
    func testThePlainLink() throws {
        // Room to spare on Plus, entered at $8: Go would not cost less.
        let r = codex()
        r.history()
        let (_, p) = try panel(r, state: .init(enteredPrice: .init(amount: "8", currency: "USD", rows: ["codex-plus"],
                                                                   word: "plus", at: at - 600)))
        XCTAssertTrue(p.recommendation.isKeep)
        XCTAssertEqual(p.advice, .note("At your price, Go would not cost less."))
        XCTAssertEqual(p.compare, "Compare plans")
        // Nowhere else, though rules 8 to 10 and 12 to 16 have something to compare. (A company
        // account with nothing to ask, or under a Keep heading, has a plain link to its request.)
        for f in PlanCheckFixtures.all(table: try PlanCheckTestTable.load()) {
            if case .link(_, _, .comparison) = f.panel.advice { XCTFail("\(f.name) has a plain link") }
            if case .note = f.panel.advice { XCTFail("\(f.name) has a price note") }
            // A request behind the quiet link: a neutral question, or under a Keep heading.
            if case .link(_, _, .request) = f.panel.advice, !f.panel.recommendation.isKeep {
                XCTAssertEqual(f.panel.request?.neutral, true, f.name)
            }
        }
    }

    /// Review c2-2, known gap: a price in another currency than the smaller plan's establishes no
    /// order, so nothing says which costs less; the plain link stays.
    func testAPriceInAnotherCurrencyClaimsNoOrder() throws {
        let r = codex()
        r.history()
        let (result, p) = try panel(r, state: .init(enteredPrice: .init(amount: "8", currency: "EUR", rows: ["codex-plus"],
                                                                        word: "plus", at: at - 600)))
        XCTAssertEqual(result.action, .none(.pricesNotComparable))
        guard case .note(let note) = p.advice else { return XCTFail("\(p.advice)") }
        XCTAssertEqual(note, "Your price is in another currency than Go’s, so Kvotar can’t say which costs less.")
        XCTAssertFalse(note.contains("not cost less"))
        XCTAssertEqual(p.compare, "Compare plans")
    }

    func testAPriceBelongsToItsPlan() throws {
        let own = try PlanCheckTestTable.fixture("compare-own-price").panel
        XCTAssertEqual(comparisonLines(own, "Plus · Current plan"), ["$18 a month, your price"])
        // The same price, entered for Plus, on an account now on Pro 100: list prices again.
        let r = codex()
        r.history(plan: "prolite")
        for d in [44.0, 50, 53, 56] { r.fiveHourStop(at: d * day + 9 * hour, minutes: 58, plan: "prolite") }
        let (_, p) = try panel(r, state: .init(enteredPrice: .init(amount: "18", currency: "USD",
                                                                   rows: ["codex-plus"], word: "plus", at: at - 600)))
        XCTAssertEqual(comparisonLines(p, "Pro 100 · Current plan"), ["$100 a month, list price"])
    }

    func testSpendAfterAnEditedPrice() throws {
        let r = spendHistory(managed: false)
        guard let list = try suggestion(r) else { return XCTFail("a suggestion") }
        XCTAssertEqual(list.title, "Compare your credit spend with Max.")
        XCTAssertEqual(list.line, "You have spent $90 on credits this month; Max lists at $80 more than Pro.")

        let price = PlanCheckState(enteredPrice: .init(amount: "18", currency: "USD", rows: ["claude-pro"],
                                                       word: "pro", at: at - 600))
        let priced = try panel(r, state: price).1
        guard let ordinary = try suggestion(r, state: price) else { return XCTFail("a suggestion") }
        XCTAssertEqual(ordinary.title, "A larger plan could help.", "an entered price brings the ordinary row back")
        XCTAssertEqual(comparisonLines(priced, "Usage credits"),
                       ["Pay for extra usage after a limit runs out.", "Credit spend reported on Mar 19 was $90."],
                       "the spend stands beside the list price, with no difference worked out")

        guard let aged = try suggestion(r, asOf: end + 11 * minute) else { return XCTFail("a suggestion") }
        XCTAssertEqual(aged.title, "A larger plan could help.", "a figure 10 minutes old")

        // March's figure stays a dated fact, and is no spend of April's.
        let april = try panel(r, asOf: F.offset(4, 1) + hour).1
        guard let next = try suggestion(r, asOf: F.offset(4, 1) + hour) else { return XCTFail("a suggestion") }
        XCTAssertEqual(next.title, "A larger plan could help.")
        XCTAssertFalse((comparisonLines(april, "Usage credits") + [next.line ?? ""]).contains { $0.contains("this month") })
    }

    func testOrganizationSpend() throws {
        let p = try panel(spendHistory(managed: true)).1
        guard let s = try suggestion(spendHistory(managed: true)) else { return XCTFail("a suggestion") }
        XCTAssertEqual(s.title, "A larger plan could help.")
        let all = [s.title, s.line ?? ""] + p.why.facts + comparisonLines(p, "Usage credits")
        XCTAssertFalse(all.contains { $0.contains("$90") }, "an organization's meter stays apart")
    }

    // MARK: The answer

    func testTheAnswerIsDated() throws {
        let r = codex()
        r.history()
        let p = try panel(r, state: .init(answer: .init(.often, at: at - Int(29 * day)))).1
        XCTAssertEqual(words(p), ["This plan is tight for you.",
                                  "On Feb 18 you said limits made you change or delay work often.",
                                  "Kvotar recorded no blocks."])
    }

    func testAnEndedAnswer() throws {
        let r = codex()
        r.history()
        let p = try panel(r, state: .init(answer: .init(.often, at: at - Int(31 * day)))).1
        XCTAssertEqual(p.heading, "You have room to spare on this plan.")
        XCTAssertNil(p.question.chosen, "the question is open again")
        let text = (words(p) + p.why.facts + [String(describing: p.request)]).joined(separator: " ")
        XCTAssertFalse(text.contains("you said"))
        XCTAssertFalse(text.contains("Feb 16"))
    }

    /// Both limits full, the weekly resetting at 03:00 and the 5-hour at 06:00: the block lasts
    /// until 06:00, and it is the 5-hour limit's reset, in the box, the sentences and the wait
    /// option.
    func testTheResetIsNamedForItsOwnLimit() throws {
        let r = codex()
        r.history()
        var t = end + hour
        while t <= end + hour + 30 * minute {
            r.write(r.codex(five: L(100, end + 6 * hour), weekly: L(100, end + 3 * hour), at: t), at: t)
            t += 5 * minute
        }
        let (result, p) = try panel(r, asOf: end + hour + 30 * minute)
        let block = try XCTUnwrap(result.block)
        XCTAssertEqual(block.returnsAt, at + Int(6 * hour))
        XCTAssertTrue(block.returnsWith?.isFiveHour == true)
        XCTAssertTrue(p.blockBox?.sentence.hasPrefix("The 5-hour limit’s scheduled reset is") == true,
                      p.blockBox?.sentence ?? "no box")
        let all = ([p.heading] + p.sentences + [p.blockBox?.sentence ?? ""]).joined(separator: " ")
        XCTAssertTrue(all.contains("The 5-hour limit’s scheduled reset is"), all)
        XCTAssertFalse(all.contains("weekly limit’s scheduled reset"), all)
    }

    /// The same block in a company request about the 5-hour limit: the request carries no reset
    /// line (the week lines carry the dates, coordinator c10); the block box still names the
    /// 5-hour limit's.
    func testTheRequestCarriesNoReset() throws {
        let r = codex()
        r.history()
        for d in [50.0, 53, 56] { r.fiveHourStop(at: d * day + 9 * hour, minutes: 58) }
        var t = end + hour
        while t <= end + hour + 30 * minute {
            r.write(r.codex(five: L(100, end + 6 * hour), weekly: L(100, end + 3 * hour), at: t), at: t)
            t += 5 * minute
        }
        let (result, p) = try panel(r, asOf: end + hour + 30 * minute, state: .init(payer: .init(.company, at: at)))
        guard case .fiveHourKeepsRunningOut = result.conclusion else { return XCTFail("\(result.conclusion)") }
        let readings = try XCTUnwrap(p.request?.facts.readings)
        XCTAssertFalse(readings.contains { $0.contains("scheduled reset") }, readings.description)
        XCTAssertFalse(readings.isEmpty)
        XCTAssertTrue(p.blockBox?.sentence.hasPrefix("The 5-hour limit’s scheduled reset is") == true,
                      p.blockBox?.sentence ?? "no box")
    }

    /// A block now, with both limits full and the weekly's reset the later: the Wait row is there,
    /// and names the limit whose reset ends the block, at the time it ends.
    func testTheWaitRowNamesItsLimit() throws {
        let r = codex()
        r.history()
        var t = end + hour
        while t <= end + hour + 30 * minute {
            r.write(r.codex(five: L(100, end + 5 * hour), weekly: L(100, end + 3 * day), at: t), at: t)
            t += 5 * minute
        }
        let (result, p) = try panel(r, asOf: end + hour + 30 * minute)
        guard case .blocking = result.conclusion else { return XCTFail("\(result.conclusion)") }
        XCTAssertTrue(result.block?.returnsWith?.isWeekly == true)
        let rows = (p.comparison?.options ?? []).filter { $0.title == "Wait for the reset" }
        XCTAssertEqual(rows.count, 1, p.comparison?.options.map(\.title).description ?? "no comparison")
        XCTAssertEqual(rows.first?.lines.first?.hasPrefix("The weekly limit’s scheduled reset is"), true,
                       rows.first?.lines.description ?? "")
        XCTAssertFalse(rows.first?.lines.joined().contains("5-hour") ?? true)
    }

    /// Three 5-hour closings; on the last the weekly limit was full too, resetting later. The
    /// request is about the 5-hour limit, so that day's line names it, not the weekly.
    func testTheMatchingCauseIsNamed() throws {
        let r = codex()
        r.history()
        for d in [50.0, 53] { r.fiveHourStop(at: d * day + 9 * hour, minutes: 58) }
        let s = 56 * day + 9 * hour
        var t = s
        while t < s + 58 * minute {
            r.write(r.codex(five: L(100, s + 58 * minute), weekly: L(100, s + 2 * day), at: t), at: t)
            t += 5 * minute
        }
        r.write(r.codex(five: L(0, s + 59 * minute + 5 * hour), weekly: L(10, s + 9 * day), at: s + 59 * minute),
                at: s + 59 * minute)
        let (result, p) = try panel(r, state: .init(payer: .init(.company, at: at)))
        guard case .fiveHourKeepsRunningOut = result.conclusion else { return XCTFail("\(result.conclusion)") }
        let readings = try XCTUnwrap(p.request?.facts.readings)
        XCTAssertFalse(readings.contains { $0.contains("weekly") }, readings.description)
        XCTAssertTrue(readings.allSatisfy { !$0.contains("reached 100%") || $0.contains("the 5-hour limit reached 100% on") },
                      readings.description)
        XCTAssertEqual(reachedDays(readings), 3, readings.description)
    }

    /// The weekly limit ran out in two weeks, each time with the 5-hour limit full too and its reset
    /// the later: the weekly request names the weekly limit on both days.
    func testTheWeeklyRequestNamesTheWeekly() throws {
        let r = codex()
        r.history()
        for k in [0, 2] {
            let d = F.deadline(week: k)
            var t = d - 30 * minute
            while t < d {
                r.write(r.codex(five: L(100, d + 2 * hour), weekly: L(100, d), at: t), at: t)
                t += 5 * minute
            }
        }
        let (result, p) = try panel(r, state: .init(payer: .init(.company, at: at)))
        guard case .weeklyKeepsRunningOut = result.conclusion else { return XCTFail("\(result.conclusion)") }
        let readings = try XCTUnwrap(p.request?.facts.readings)
        XCTAssertEqual(readings.filter { $0.hasPrefix("Week to ") && $0.contains(": reached 100% on") }.count, 2,
                       readings.description)
        XCTAssertFalse(readings.contains { $0.contains("5-hour") }, readings.description)
    }

    /// A Team account whose weekly limit ran out in two weeks while work went on with credits.
    private func runOutsOnCredits(weeks: [Int] = [1, 2]) -> F.Recorder {
        let r = claude()
        let on = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 10, currency: "USD",
                            currencyExponent: 2)
        r.history(plan: "team", organizationType: "claude_team", extra: on)
        for k in weeks {
            let d = F.deadline(week: k) + 4 * hour
            var t = d - 30 * minute
            while t < d {
                r.write(r.claude(five: L(5, t + 5 * hour), weekly: L(100, d), credential: "team",
                                 organizationType: "claude_team", extra: on, at: t), at: t)
                t += 5 * minute
            }
        }
        return r
    }

    func testOneClosedHitAndOneOpenHitDoNotTriggerARecurringRequest() throws {
        let (result, panel) = try panel(runOutsOnCredits(weeks: [0, 2]))
        XCTAssertEqual(result.conclusion.rule, 16)
        XCTAssertEqual(result.weeklyHistory.open?.observed, 100)
        XCTAssertEqual(panel.request?.neutral, true, "no inferred need: only the neutral question")
        XCTAssertEqual(panel.request?.facts.readings, [])
    }

    /// Run-outs that closed nothing are still the cause: each is a line the request may carry.
    func testRunOutsOnCreditsAreReadings() throws {
        let (result, p) = try panel(runOutsOnCredits())
        guard case .weeklyKeepsRunningOut = result.conclusion else { return XCTFail("\(result.conclusion)") }
        let readings = try XCTUnwrap(p.request?.facts.readings)
        XCTAssertEqual(readings.count, 2, readings.description)
        XCTAssertTrue(readings.allSatisfy { $0.hasPrefix("Week to ") && $0.contains(": reached 100% on") && !$0.contains("access") },
                      readings.description)
    }

    /// A 5-hour block now has nothing to do with a weekly request: its reset isn't carried.
    func testAnUnrelatedResetIsLeftOut() throws {
        let r = runOutsOnCredits()
        var t = end + hour
        while t <= end + hour + 30 * minute {
            r.write(r.claude(five: L(100, end + 3 * hour), weekly: L(40, F.deadline(week: 0) + 7 * day + 4 * hour),
                             credential: "team", organizationType: "claude_team", at: t), at: t)
            t += 5 * minute
        }
        let (result, p) = try panel(r, asOf: end + hour + 30 * minute)
        guard case .weeklyKeepsRunningOut = result.conclusion else { return XCTFail("\(result.conclusion)") }
        XCTAssertNotNil(result.block, "the 5-hour block is current")
        let readings = try XCTUnwrap(p.request?.facts.readings)
        XCTAssertFalse(readings.contains { $0.contains("scheduled reset") }, readings.description)
    }

    /// A block from 23:55, with no meter read until the cap is seen after midnight: the cap is
    /// dated from its own reading, not from the block's start.
    func testTheCapIsDatedFromItsOwnReading() throws {
        let r = claude()
        r.history(plan: "team", organizationType: "claude_team")
        let since = end + 14 * hour + 55 * minute
        let capped = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 5_000, currency: "USD",
                                managedByOrganization: true, currencyExponent: 2)
        var t = since
        while t <= since + 60 * minute {
            r.write(r.claude(five: L(5, t + 5 * hour), weekly: L(100, end + 4 * day), credential: "team",
                             organizationType: "claude_team", extra: t < since + 15 * minute ? nil : capped,
                             at: t), at: t)
            t += 5 * minute
        }
        let asOf = since + 60 * minute
        let (result, p) = try panel(r, asOf: asOf)
        guard case .blocking = result.conclusion else { return XCTFail("\(result.conclusion)") }
        let block = try XCTUnwrap(result.block)
        XCTAssertTrue(block.creditMeterFull)
        XCTAssertEqual(block.creditCapSeenAt, Int(F.base.timeIntervalSince1970 + since + 15 * minute))
        let readings = try XCTUnwrap(p.request?.facts.readings)
        XCTAssertTrue(readings.contains("Mar 20: the credit meter was at its limit."), readings.description)
        XCTAssertFalse(readings.contains("Mar 19: the credit meter was at its limit."), readings.description)
    }

    /// A full credit meter sent without a currency: no figure is given one.
    func testACapWithoutACurrencyIsLeftOut() throws {
        let r = claude()
        r.history(plan: "team", organizationType: "claude_team")
        let capped = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 5_000, currency: nil,
                                managedByOrganization: true, currencyExponent: 2)
        var t = end + hour
        while t <= end + 2 * hour {
            r.write(r.claude(five: L(5, t + 5 * hour), weekly: L(100, end + 4 * day), credential: "team",
                             organizationType: "claude_team", extra: capped, at: t), at: t)
            t += 5 * minute
        }
        let (result, p) = try panel(r, asOf: end + 2 * hour)
        guard case .blocking = result.conclusion else { return XCTFail("\(result.conclusion)") }
        XCTAssertTrue(result.block?.creditMeterFull == true)
        let all = (words(p) + (p.request?.facts.readings ?? [])).joined(separator: " ")
        XCTAssertFalse(all.contains("$"), all)
        XCTAssertFalse(all.contains("reached its limit of"), all)
    }

    /// A Claude monthly meter whose reply sent no currency carries the adapter's default only:
    /// it is no meter to show. With the units sent, it is.
    func testAMonthlyMeterNeedsItsUnitsSent() throws {
        func record(sent: MonthlyUnitsSent?) throws -> PlanCheckResult { try read(sent: sent).0 }
        func read(sent: MonthlyUnitsSent?) throws -> (PlanCheckResult, PlanCheckPanel) {
            let r = claude()
            var t: TimeInterval = 0
            while t <= end {
                let monthly = MonthlyLimit(limitAmount: t < end - 10 * day ? 5_000 : 6_000, usedAmount: 1_000 + t / day * 10, remainingPercent: 70,
                                           resetsAt: F.base + end + 10 * day,
                                           unit: .money(currency: "USD", exponent: 2))
                r.write(r.claude(five: L(5, t + 5 * hour), weekly: L(10, r.weeklyReset(t)), credential: "pro",
                                 monthly: monthly, unitsSent: sent, at: t), at: t)
                t += 4 * hour
            }
            return try panel(r)
        }
        XCTAssertNil(try record(sent: nil).evidence.monthlyMeter)
        XCTAssertNil(try record(sent: .init(currency: nil, exponent: 2)).evidence.monthlyMeter)
        XCTAssertEqual(try record(sent: .init(currency: "USD", exponent: 2)).evidence.monthlyMeter?.currency, "USD")
        // The cap went up from 5,000 to 6,000: with no unit sent, the rise isn't said in credits.
        let (result, _) = try read(sent: nil)
        XCTAssertEqual(result.evidence.monthly.rises.count, 1)
        let context = PlanCheckDisplay.Context(email: nil, identified: true, planBadge: nil, table: nil,
                                               now: F.base + end)
        XCTAssertNil(PlanCheckDisplay.Parts(result: result, context: context).risesSentence)
        let (sent, _) = try read(sent: .init(currency: "USD", exponent: 2))
        XCTAssertEqual(PlanCheckDisplay.Parts(result: sent, context: context).risesSentence?.hasPrefix("It went up by $10"), true)
    }

    /// The cap went 5,000 → 6,000 → 7,000, with the units sent only from the last reading: the
    /// rises were read without them, so no figure is given. Sent throughout, it is.
    func testARiseNeedsItsUnitsAtBothEnds() throws {
        func rises(sentFrom: TimeInterval) throws -> String? {
            let r = claude()
            var t: TimeInterval = 0
            while t <= end {
                let cap: Double = t < end - 20 * day ? 5_000 : t < end - 4 * hour ? 6_000 : 7_000
                let monthly = MonthlyLimit(limitAmount: cap, usedAmount: 1_000, remainingPercent: 70,
                                           resetsAt: F.base + end + 10 * day,
                                           unit: .money(currency: "USD", exponent: 2))
                r.write(r.claude(five: L(5, t + 5 * hour), weekly: L(10, r.weeklyReset(t)), credential: "pro",
                                 monthly: monthly, unitsSent: t >= sentFrom ? .init(currency: "USD", exponent: 2) : nil,
                                 at: t), at: t)
                t += 4 * hour
            }
            let (result, _) = try panel(r)
            XCTAssertEqual(result.evidence.monthly.rises.count, 2)
            let context = PlanCheckDisplay.Context(email: nil, identified: true, planBadge: nil, table: nil,
                                                   now: F.base + end)
            return PlanCheckDisplay.Parts(result: result, context: context).risesSentence
        }
        XCTAssertNil(try rises(sentFrom: end))
        XCTAssertEqual(try rises(sentFrom: 0)?.hasPrefix("It went up by $10 on"), true)
    }

    /// The amount's date, its day number and its month come from the cycle's calendar: the same
    /// in Los Angeles as in Berlin.
    func testTheCycleCalendarWherever() throws {
        let previous = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "America/Los_Angeles")!
        defer { NSTimeZone.default = previous }
        let fixture = try XCTUnwrap(F.fixture("request-amount", table: PlanCheckTestTable.load()))
        let amount = try XCTUnwrap(fixture.panel.request?.facts.amount)
        XCTAssertEqual(amount.basis, "From 2,000 credits on Jan 25, day 25 of 31. Actual use may differ.")
        XCTAssertTrue(amount.estimate?.hasPrefix("At January’s pace") == true, amount.estimate ?? "")
    }

    /// The live monthly balance is shown for ten minutes: the window reads again when it stops
    /// being live, not an hour later.
    func testTheLiveBalanceSetsTheDeadline() throws {
        let fixture = try XCTUnwrap(F.fixture("monthly-company", table: PlanCheckTestTable.load()))
        let meter = try XCTUnwrap(fixture.result.evidence.monthlyMeter)
        XCTAssertTrue(fixture.panel.sentences.contains { $0.hasSuffix("left this month.") }, fixture.panel.sentences.description)
        XCTAssertEqual(fixture.result.recheckAt,
                       Date(timeIntervalSince1970: TimeInterval(meter.at + PlanCheckRules.liveCreditSeconds + 1)))
    }

    // MARK: A weekly hit and its stop

    /// A Business account whose weekly limit closed access at 10:55 pm, in an hour its two
    /// answers named Business and Enterprise; from 11 pm they agree and the meter is still full,
    /// until the week's reset. No reading shows credits.
    func testAClosingInAnExcludedHourIsNoCredits() throws {
        let r = codex()
        let d = F.deadline(week: 1)
        r.history(plan: "business", skip: { t in t > d - 2 * self.hour && t < d + self.hour })
        let disputed = [PlanReading(source: .codexRateLimits, readAt: F.base + d - 65 * minute, word: "enterprise")]
        var t = d - 65 * minute
        while t < d {
            r.write(r.codex(five: L(5, t + 5 * hour), weekly: L(100, d), plan: "business",
                            otherPlans: t < d - hour ? disputed : [], at: t), at: t)
            t += 5 * minute
        }
        r.write(r.codex(five: L(5, d + 5 * hour), weekly: L(0, d + 7 * day), plan: "business", at: d + minute),
                at: d + minute)
        let (result, p) = try panel(r)
        XCTAssertNotEqual(result.conclusion, .weeklyOnce(.ranOut))
        let all = (words(p) + p.why.facts).joined(separator: " ")
        XCTAssertFalse(all.contains("credits"), all)
        XCTAssertTrue(all.contains("The weekly limit ran out once"), all)
        XCTAssertEqual(p.why.stops.count, 1)
        XCTAssertTrue(p.why.stops.allSatisfy { $0.value.hasSuffix(" · plan unclear") }, p.why.stops.description)
    }

    /// Claude's weekly limit closed access on day 32 and stayed closed to its reset on day 38,
    /// with no credits read. On day 63 the closing's start is out of the 30 days, but its week is
    /// still one of the last four: it is still a closing, never work on credits.
    func testAClosingOutOfThePeriodIsStillAClosing() throws {
        let r = claude()
        let d = F.deadline(week: 3)
        r.history(plan: "pro", skip: { t in t >= 32 * self.day && t <= d })
        var t = 32 * day
        while t < d {
            r.write(r.claude(five: L(5, t + 5 * hour), weekly: L(100, d), at: t), at: t)
            t += 4 * hour
        }
        r.write(r.claude(five: L(5, d + 5 * hour), weekly: L(0, d + 7 * day), at: d + minute), at: d + minute)
        let (result, p) = try panel(r)
        XCTAssertNotEqual(result.conclusion, .weeklyOnce(.ranOut))
        XCTAssertNotEqual(result.conclusion, .fits)
        let all = (words(p) + p.why.facts).joined(separator: " ")
        XCTAssertFalse(all.contains("credits"), all)
        XCTAssertTrue(all.contains("The weekly limit ran out once"), all)
    }

    /// Claude at 100 % from `from` to the reset at `d`, credits paying throughout when `on`.
    /// With `spending`, each reading at 100 % shows a dollar more of credits than the one before.
    private func full(_ r: F.Recorder, from: TimeInterval, to d: TimeInterval, extra: ExtraUsage?,
                      spending: Bool = false) {
        var t = from
        var extra = extra
        while t < d {
            r.write(r.claude(five: L(5, t + 5 * hour), weekly: L(100, d), extra: extra, at: t), at: t)
            if spending, let e = extra {
                extra = ExtraUsage(isEnabled: true, monthlyLimit: e.monthlyLimit, usedCredits: (e.usedCredits ?? 0) + 1,
                                   currency: e.currency, currencyExponent: 2)
            }
            t += 4 * hour
        }
        r.write(r.claude(five: L(5, d + 5 * hour), weekly: L(0, d + 7 * day), extra: extra, at: d + minute),
                at: d + minute)
    }

    private var creditsOn: ExtraUsage {
        ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 10, currency: "USD", currencyExponent: 2)
    }

    /// Claude at 100 % from day 32 to the reset on day 38, credits paying throughout. On day 60
    /// and on day 63, when its stop has left the 30 days, the week is the same and so is what
    /// is said of it: work went on with usage credits.
    func testCreditsStayWhenTheirStopLeavesThePeriod() throws {
        let r = claude()
        let d = F.deadline(week: 3)
        r.history(plan: "pro", extra: creditsOn, skip: { t in t >= 32 * self.day && t <= d })
        full(r, from: 32 * day, to: d, extra: creditsOn, spending: true)
        for asOf in [60 * day, end] {
            let (result, p) = try panel(r, asOf: asOf)
            XCTAssertEqual(result.conclusion, .weeklyOnce(.ranOut), "day \(asOf / day)")
            XCTAssertEqual(p.sentences, ["It reached 100% on \(Fmt.monthDay(F.base + 32 * day)), and work went on with usage credits."],
                           "day \(asOf / day)")
        }
    }

    /// Ruling 29 d: the same week with credits on but their spending flat says they were
    /// available, never that work went on with them: in the finding, the week's detail and the
    /// stop's row alike; with spending rising, all three say work went on with them.
    func testCreditsOnButNotSpentAreOnlyAvailable() throws {
        let d = F.deadline(week: 3)
        for spending in [false, true] {
            let r = claude()
            r.history(plan: "pro", extra: creditsOn, skip: { t in t >= 32 * self.day && t <= d })
            full(r, from: 32 * day, to: d, extra: creditsOn, spending: spending)
            // Read on day 60, while the stop is inside the 30 days and so has its row.
            let (result, p) = try panel(r, asOf: 60 * day)
            XCTAssertEqual(result.conclusion, .weeklyOnce(.ranOut))
            let day32 = Fmt.monthDay(F.base + 32 * day)
            let detail = try XCTUnwrap(p.limits.first { $0.name == "Weekly" }?.bars
                .first { $0.detail?.lines.contains { $0.contains("It reached 100%") } == true }?.detail?.lines)
            if spending {
                XCTAssertEqual(p.sentences, ["It reached 100% on \(day32), and work went on with usage credits."])
                XCTAssertTrue(detail.contains("Work went on with usage credits."), "\(detail)")
                XCTAssertEqual(p.why.stops.first?.value, "limit spent · continued on usage credits")
            } else {
                XCTAssertEqual(p.sentences, ["It reached 100% on \(day32).", "Usage credits were available."])
                XCTAssertTrue(detail.contains("Usage credits were available."), "\(detail)")
                XCTAssertFalse(detail.contains("Work went on with usage credits."), "\(detail)")
                XCTAssertEqual(p.why.stops.first?.value, "limit spent · usage credits were available")
            }
        }
    }

    /// The meter held at $10 through the stop, a minute before the reset included; the first
    /// clear reading, ten hours after the reset, shows $14. The readings can't place that rise
    /// inside the stop: the finding, the week's detail and the stop's row say credits were
    /// available.
    func testARiseFirstSeenAfterTheResetIsOnlyAvailable() throws {
        let d = F.deadline(week: 3)
        let r = claude()
        let on = creditsOn
        let later = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 14, currency: "USD", currencyExponent: 2)
        r.history(plan: "pro", credits: { t in t > d ? later : on },
                  skip: { t in t >= 32 * self.day && t <= d + 10 * self.hour })
        var t = 32 * day
        while t < d {
            r.write(r.claude(five: L(5, t + 5 * hour), weekly: L(100, d), extra: creditsOn, at: t), at: t)
            t += 4 * hour
        }
        r.write(r.claude(five: L(5, d + 5 * hour), weekly: L(100, d), extra: creditsOn, at: d - minute), at: d - minute)
        r.write(r.claude(five: L(5, d + 15 * hour), weekly: L(0, d + 7 * day), extra: later, at: d + 10 * hour),
                at: d + 10 * hour)
        let (result, p) = try panel(r, asOf: 60 * day)
        XCTAssertEqual(result.conclusion, .weeklyOnce(.ranOut))
        let day32 = Fmt.monthDay(F.base + 32 * day)
        XCTAssertEqual(p.sentences, ["It reached 100% on \(day32).", "Usage credits were available."])
        let detail = try XCTUnwrap(p.limits.first { $0.name == "Weekly" }?.bars
            .first { $0.detail?.lines.contains { $0.contains("It reached 100%") } == true }?.detail?.lines)
        XCTAssertFalse(detail.contains("Work went on with usage credits."), "\(detail)")
        XCTAssertEqual(p.why.stops.first?.value, "limit spent · usage credits were available")
    }

    /// The week to day 38 closed access with no credits; the week to day 52 went on with credits.
    /// On day 63 the first closing has left the 30 days, but the two weeks are not summed up as
    /// work on credits.
    func testMixedWeeksAreNotAllCalledCredits() throws {
        let r = claude()
        let first = F.deadline(week: 3), second = F.deadline(week: 1)
        r.history(plan: "pro", skip: { t in (t >= 32 * self.day && t <= first) || (t >= 48 * self.day && t <= second) })
        full(r, from: 32 * day, to: first, extra: nil)
        full(r, from: 48 * day, to: second, extra: creditsOn)
        let (result, p) = try panel(r)
        XCTAssertEqual(result.conclusion.rule, 3, "\(result.conclusion)")
        let all = (words(p) + p.why.facts).joined(separator: " ")
        XCTAssertFalse(p.sentences.contains("Work went on with usage credits."), all)
    }

    // MARK: A reading past its own reset

    /// A Team account: the weekly limit full in the weeks to `fullWeeks`, then 98 % two minutes
    /// before the reset of day 52 and 100 % with that old reset 30 seconds after it, as a poll at
    /// the boundary can read; the new week's first reading follows at 2 %.
    private func staleAfterReset(fullWeeks: [TimeInterval]) -> F.Recorder {
        let r = claude()
        let d = F.deadline(week: 1)
        r.history(plan: "team", organizationType: "claude_team", skip: { t in t > d - 5 * self.minute && t < d + self.hour })
        for w in fullWeeks { r.weeklyRunOut(before: w, plan: "team", organizationType: "claude_team") }
        r.write(r.claude(five: L(5, d + 5 * hour), weekly: L(98, d), credential: "team",
                         organizationType: "claude_team", at: d - 2 * minute), at: d - 2 * minute)
        r.write(r.claude(five: L(5, d + 5 * hour), weekly: L(100, d), credential: "team",
                         organizationType: "claude_team", at: d + 30), at: d + 30)
        r.write(r.claude(five: L(5, d + 5 * hour), weekly: L(2, d + 7 * day), credential: "team",
                         organizationType: "claude_team", at: d + 10 * minute), at: d + 10 * minute)
        return r
    }

    /// A reading past its own reset is no weekly hit: the chart, the conclusion, the popover line
    /// and the request all leave it out.
    func testAReadingPastItsResetIsNoWeeklyHit() throws {
        let (result, p) = try panel(staleAfterReset(fullWeeks: [F.deadline(week: 2), F.deadline(week: 3)]),
                                    state: .init(payer: .init(.company, at: at)))
        XCTAssertEqual(result.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
        let bars = try XCTUnwrap(p.limits.first { $0.limit == .accountWeekly }).bars.suffix(4)
        XCTAssertEqual(bars.map { $0.ranOut }, [true, true, false, false], bars.map { $0.short }.description)
        let staleDay = Fmt.monthDay(F.base + F.deadline(week: 1))
        let readings = try XCTUnwrap(p.request?.facts.readings)
        XCTAssertFalse(readings.contains { $0.contains(staleDay) }, readings.description)

        let (once, q) = try panel(staleAfterReset(fullWeeks: [F.deadline(week: 2)]),
                                  state: .init(payer: .init(.company, at: at)))
        XCTAssertNotEqual(once.conclusion.rule, 3, "\(once.conclusion)")
        if case .request = once.action { XCTFail("no request from one week: \(once.action)") }
        let later = q.request?.facts.readings ?? []
        XCTAssertFalse(later.contains { $0.contains(staleDay) }, later.description)
    }

    /// Five seconds after the stale 100 % at the reset, before any newer poll: access is still
    /// shown closed, but no limit past its own reset is named as the holder, nor its reset given,
    /// in the box or in the message the request copies.
    func testAStillClosedBlockNamesNoLimitPastItsReset() throws {
        let r = claude()
        let d = F.deadline(week: 1)
        r.history(to: d - 5 * minute, plan: "team", organizationType: "claude_team")
        for w in [F.deadline(week: 2), F.deadline(week: 3)] {
            r.weeklyRunOut(before: w, plan: "team", organizationType: "claude_team")
        }
        r.write(r.claude(five: L(5, d + 5 * hour), weekly: L(98, d), credential: "team",
                         organizationType: "claude_team", at: d - 2 * minute), at: d - 2 * minute)
        r.write(r.claude(five: L(5, d + 5 * hour), weekly: L(100, d), credential: "team",
                         organizationType: "claude_team", at: d + 30), at: d + 30)
        let (result, p) = try panel(r, asOf: d + 35, state: .init(payer: .init(.company, at: at)))
        let box = try XCTUnwrap(p.blockBox, "\(result.conclusion)")
        XCTAssertEqual(box.sentence, "The reset is not known.")
        XCTAssertFalse(box.title.contains("weekly"), box.title)
        let request = try XCTUnwrap(p.request, "\(result.conclusion)")
        let message = PlanCheckDisplay.message(request.facts, draft: PlanCheckDraft(facts: request.facts))
        XCTAssertFalse(message.contains("scheduled reset"), message)
    }

    /// The same boundary reading with credits paying: a stop on credits that names no limit, so
    /// the panel and its Why row name none either, where the sentence once said `weekly`.
    func testAStopOnCreditsPastItsResetNamesNoLimit() throws {
        let on = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 10, currency: "USD",
                            currencyExponent: 2)
        let r = claude()
        let d = F.deadline(week: 1)
        r.history(plan: "pro", extra: on, skip: { t in t > d - 5 * self.minute && t < d + self.hour })
        r.write(r.claude(five: L(5, d + 5 * hour), weekly: L(98, d), extra: on, at: d - 2 * minute), at: d - 2 * minute)
        r.write(r.claude(five: L(5, d + 5 * hour), weekly: L(100, d), extra: on, at: d + 30), at: d + 30)
        r.write(r.claude(five: L(5, d + 5 * hour), weekly: L(2, d + 7 * day), extra: on, at: d + 10 * minute),
                at: d + 10 * minute)
        let (_, p) = try panel(r, state: .init())
        let sentence = "A limit reached 100% on \(Fmt.monthDay(F.base + d)). Usage credits were available."
        XCTAssertEqual(p.sentences, [sentence])
        XCTAssertEqual(p.why.stops.map(\.label), ["\(Fmt.monthDay(F.base + d)) · \(Fmt.clock(F.base + d + 30))"],
                       "the row names no window")
    }
}

/// A larger plan offered only if the developer is on a given one keeps that condition, for a
/// Team seat as for Max or Ultra, and never shows a price.
final class PlanCheckConditionTests: XCTestCase {
    func testALargerSeatKeepsItsCondition() throws {
        FixtureTimeZone.pin(self)
        let f = try XCTUnwrap(PlanCheckFixtures.fixture("weekly-company-blocked", table: PlanCheckTestTable.load(),
                                                        choices: [.payer(.developer)]))
        let suggestion = try XCTUnwrap(PlanCheckTestTable.suggestion(f.result, context: f.context))
        XCTAssertEqual(suggestion.title, "Compare your options.")
        // Blocked now, so the suggestion carries no line of its own.
        XCTAssertTrue(suggestion.line == nil
                      || suggestion.line == "Kvotar can’t tell whether you have Team Standard or Team Premium.")
        let rows = try XCTUnwrap(f.panel.comparison?.options)
        XCTAssertEqual(rows.first?.title, "A larger plan")
        XCTAssertEqual(rows.first?.lines, ["If you have Team Standard, Team Premium includes more usage."])
        XCTAssertFalse(rows.contains { $0.title.hasPrefix("Team Premium") })

        let max = try XCTUnwrap(PlanCheckFixtures.fixture("max-or-ultra", table: PlanCheckTestTable.load()))
        let same = try XCTUnwrap(PlanCheckTestTable.suggestion(max.result, context: max.context))
        XCTAssertEqual(same.line, "Kvotar can’t tell whether you have Max or Ultra.")
    }
}

/// One count across the window: the 30-day chart draws every closing the count holds, and the
/// assessment counts coverage on the same weeks Why lists.
final class PlanCheckOneCountTests: XCTestCase {
    typealias F = PlanCheckFixtures
    typealias L = F.L

    private func parts(_ r: F.Recorder) throws -> PlanCheckDisplay.Parts {
        let table = try PlanCheckTestTable.load()
        let result = r.evaluate(table: table)
        return PlanCheckDisplay.Parts(result: result, context: .init(email: nil, identified: true, planBadge: nil,
                                                                     table: table, now: F.base + F.end))
    }

    func testTheChartDrawsEveryCountedClosing() throws {
        FixtureTimeZone.pin(self)
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history()
        for ago in [29 * F.day + 23 * F.hour, 18 * F.day, 8 * F.day] {
            r.fiveHourStop(at: F.end - ago, minutes: 58)
        }
        let p = try parts(r)
        XCTAssertEqual(p.fiveHourClosings.count, 3)
        let chart = p.daysChart()
        XCTAssertEqual(chart.marks.filter { $0 }.count, 3, "each counted closing has its mark")
        XCTAssertTrue(chart.spoken.hasPrefix("5-hour limit closed Codex on 3 of the last 30 days: "),
                      chart.spoken)
        XCTAssertEqual(chart.spoken.components(separatedBy: ", ").count, 3, chart.spoken)
    }

    func testCoverageIsCountedOnTheWeeksWhyLists() throws {
        FixtureTimeZone.pin(self)
        let r = F.Recorder(tool: .claude, account: F.claudeKey)
        r.history(from: F.end - 32 * F.day, to: F.end - 25 * F.day)
        let p = try parts(r)
        let why = try XCTUnwrap(p.coverage().first)
        let met = Int(why.prefix { $0.isNumber }) ?? -1
        let assessment = p.result.weeklyHistory.assessment
        let watched = Set(p.evidence.watchedWeeks)
        XCTAssertEqual(assessment.filter { watched.contains($0.period) }.count, met, why)
        XCTAssertEqual(assessment.count, PlanCheckRules.assessmentWeeks)
    }
}

/// Two weekly limits with one model's name: the heading, the chart and the request use the one
/// the rule chose, never the first of that name.
final class PlanCheckModelLimitTests: XCTestCase {
    typealias F = PlanCheckFixtures
    typealias L = F.L

    func testTheChosenLimitNotItsName() throws {
        FixtureTimeZone.pin(self)
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(models: { t in [("Fable", L(10, r.weeklyReset(t))), ("Fable", L(10, r.weeklyReset(t)))] })
        for d in [F.deadline(week: 0), F.deadline(week: 1)] {
            let t = d - F.hour
            r.write(r.codex(five: L(5, t + 5 * F.hour), weekly: L(10, d),
                            models: [("Fable", L(10, d)), ("Fable", L(100, d))], at: t), at: t)
        }
        let table = try PlanCheckTestTable.load()
        let result = r.evaluate(table: table, state: .init(payer: .init(.company, at: Int(F.base.timeIntervalSince1970 + F.end))))
        guard case .modelKeepsRunningOut("Fable", 2) = result.conclusion else { return XCTFail("\(result.conclusion)") }
        XCTAssertEqual(result.evidence.modelLimit?.occurrence, 2, "the second of the name; occurrences count from 1")
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, identified: true, planBadge: nil,
                                                                  table: table, now: F.base + F.end))
        let fable = try XCTUnwrap(panel.limits.first { $0.limit == result.evidence.modelLimit })
        XCTAssertEqual(fable.bars.filter(\.ranOut).count, 2, fable.bars.map(\.short).description)
        let readings = panel.request?.facts.readings ?? []
        XCTAssertTrue(readings.allSatisfy { $0.contains("the Fable weekly limit reached 100% on") }, readings.description)
        XCTAssertEqual(reachedDays(readings), 2, readings.description)
    }

    /// One hit by the second of two same-name limits: its date is the one said.
    func testASingleHitIsTheMarkedLimit() throws {
        FixtureTimeZone.pin(self)
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(models: { t in [("Fable", L(10, r.weeklyReset(t))), ("Fable", L(10, r.weeklyReset(t)))] })
        let d = F.deadline(week: 2)
        let t = d - F.hour
        r.write(r.codex(five: L(5, t + 5 * F.hour), weekly: L(10, d),
                        models: [("Fable", L(10, d)), ("Fable", L(100, d))], at: t), at: t)
        let table = try PlanCheckTestTable.load()
        let result = r.evaluate(table: table)
        guard case .modelReachedOnce("Fable", _) = result.conclusion else { return XCTFail("\(result.conclusion)") }
        XCTAssertEqual(result.evidence.modelLimit?.occurrence, 2)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, identified: true, planBadge: nil,
                                                                  table: table, now: F.base + F.end))
        XCTAssertTrue(panel.sentences.contains { $0.hasPrefix("It reached 100% on ") }, panel.sentences.description)
    }
}

/// Bounds say no more than the readings prove.
final class PlanCheckBoundTests: XCTestCase {
    typealias F = PlanCheckFixtures
    typealias L = F.L

    private func parts(_ r: F.Recorder) throws -> PlanCheckDisplay.Parts {
        let table = try PlanCheckTestTable.load()
        return PlanCheckDisplay.Parts(result: r.evaluate(table: table),
                                      context: .init(email: nil, identified: true, planBadge: nil, table: table,
                                                     now: F.base + F.end))
    }

    /// A recorded high of 24.9 % is at most 25 % used, never at most 24 %.
    func testAnUpperBoundRoundsUp() throws {
        FixtureTimeZone.pin(self)
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(weekly: { _ in 24.9 })
        let lines = try parts(r).eachLimitsHighest
        XCTAssertTrue(lines.contains("Weekly limit: at most 25% used."), lines.description)
    }

    /// 94 % with 48 hours to go, then reset with six hours to go: the day to go belongs to the
    /// earlier reading, not to the reset.
    func testMoreThanADayBelongsToItsReading() throws {
        FixtureTimeZone.pin(self)
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        let d = F.deadline(week: 1)
        r.history(skip: { $0 > d - 50 * F.hour && $0 < d + F.hour })
        r.write(r.codex(five: L(5, d - 43 * F.hour), weekly: L(94, d), at: d - 48 * F.hour), at: d - 48 * F.hour)
        r.write(r.codex(five: L(5, d - F.hour), weekly: L(94, d), at: d - 6 * F.hour), at: d - 6 * F.hour)
        r.write(r.codex(five: L(5, d - F.hour), weekly: L(0, d), at: d - 6 * F.hour + 2 * F.minute),
                at: d - 6 * F.hour + 2 * F.minute)
        let p = try parts(r)
        let reset = try XCTUnwrap(p.evidence.weeks.earlyResets.first { $0.limit.isWeekly && $0.limit.isAccount })
        XCTAssertEqual(reset.usedAt, 94)
        let weekly = try XCTUnwrap(p.weekly)
        let week = try XCTUnwrap(weekly.weeks.first { $0.week.start <= reset.at && reset.at < $0.week.end })
        let sentence = p.tightSentence(week)
        XCTAssertFalse(sentence.hasPrefix("The weekly limit was reset at"), sentence)
    }

    /// 94 % one evening with 38 hours to go, next read at 0 % the next morning with 25 to go: a day
    /// was left, but the reset may have come the evening before. The earlier reading's sentence,
    /// and Why's date is when it was first seen.
    func testAResetFirstSeenAfterMidnight() throws {
        FixtureTimeZone.pin(self)
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        let d = F.deadline(week: 1)
        r.history(skip: { $0 > d - 50 * F.hour && $0 < d + F.hour })
        r.write(r.codex(five: L(5, d - 33 * F.hour), weekly: L(94, d), at: d - 38 * F.hour), at: d - 38 * F.hour)
        r.write(r.codex(five: L(5, d - 20 * F.hour), weekly: L(0, d), at: d - 25 * F.hour), at: d - 25 * F.hour)
        let p = try parts(r)
        let reset = try XCTUnwrap(p.evidence.weeks.earlyResets.first { $0.limit.isWeekly && $0.limit.isAccount })
        XCTAssertNotEqual(p.day(reset.before), p.day(reset.at), "the two readings fall on two days")
        let weekly = try XCTUnwrap(p.weekly)
        let week = try XCTUnwrap(weekly.weeks.first { $0.week.start <= reset.at && reset.at < $0.week.end })
        let sentence = p.tightSentence(week)
        XCTAssertFalse(sentence.hasPrefix("The weekly limit was reset at"), sentence)
        let row = try XCTUnwrap(p.datedRows().first { $0.label.hasSuffix("· Weekly") })
        XCTAssertTrue(row.value.hasSuffix(", first seen"), row.value)
    }

    /// The Mac asleep overnight: 94 % with 26 hours to go, next read at 0 % with six hours to go.
    /// Only the first reading proves a day remained; the reset may have come later.
    func testAGapDoesNotLendTheResetADay() throws {
        FixtureTimeZone.pin(self)
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        let d = F.deadline(week: 1)
        r.history(skip: { $0 > d - 50 * F.hour && $0 < d + F.hour })
        r.write(r.codex(five: L(5, d - 21 * F.hour), weekly: L(94, d), at: d - 26 * F.hour), at: d - 26 * F.hour)
        r.write(r.codex(five: L(5, d - F.hour), weekly: L(0, d), at: d - 6 * F.hour), at: d - 6 * F.hour)
        let p = try parts(r)
        let reset = try XCTUnwrap(p.evidence.weeks.earlyResets.first { $0.limit.isWeekly && $0.limit.isAccount })
        XCTAssertEqual(reset.usedAt, 94)
        let weekly = try XCTUnwrap(p.weekly)
        let week = try XCTUnwrap(weekly.weeks.first { $0.week.start <= reset.at && reset.at < $0.week.end })
        let sentence = p.tightSentence(week)
        XCTAssertFalse(sentence.contains("with more than a day to go") && sentence.hasPrefix("The weekly limit was reset at"),
                       sentence)
    }
}

/// How many days the request's week lines say a limit reached 100% on: `reached 100% on Mar 17,
/// Mar 18 and Mar 19` is three.
func reachedDays(_ readings: [String]) -> Int {
    readings.reduce(0) { total, line in
        line.components(separatedBy: "reached 100% on ").dropFirst().reduce(total) { n, rest in
            let clause = rest.components(separatedBy: ";").first ?? ""
            return n + clause.components(separatedBy: " and ").flatMap { $0.components(separatedBy: ", ") }.count
        }
    }
}
