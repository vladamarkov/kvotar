import XCTest
import KvotarCore
@testable import KvotarUI

/// The repository's plan table, read from `Resources/plans.json` beside the packages.
enum PlanCheckTestTable {
    static func load() throws -> PlanTable {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let data = try Data(contentsOf: url.appendingPathComponent("Resources/plans.json"))
        return try JSONDecoder().decode(PlanTable.self, from: data)
    }

    static func fixture(_ name: String) throws -> PlanCheckFixtures.Fixture {
        try XCTUnwrap(PlanCheckFixtures.fixture(name, table: load()), name)
    }
}

/// Every heading and its evidence, in the spec's words (docs/spec/stops-and-plan-check.md, "The
/// conclusion"), from synthetic histories run through the real rules.
final class PlanCheckDisplayTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private func words(_ name: String) throws -> [String] {
        let panel = try PlanCheckTestTable.fixture(name).panel
        return [panel.heading] + panel.sentences
    }

    func testRule01() throws {
        let f = try PlanCheckTestTable.fixture("stopped-with-credits")
        XCTAssertEqual(f.result.conclusion.rule, 1)
        XCTAssertEqual(try words("stopped-with-credits"),
                       ["Codex stopped with credits left.", "New requests were blocked on Mar 19, 10:00 am."])
        XCTAssertTrue(f.panel.why.facts.contains("There was a credit balance."))
    }

    func testRule02() throws {
        XCTAssertEqual(try PlanCheckTestTable.fixture("monthly-company").result.conclusion.rule, 2)
        XCTAssertEqual(try words("monthly-company"),
                       ["Your monthly limit keeps running out.", "It was reached in January and February.",
                        "861 of 1,300 credits are left this month."])
    }

    func testRule03() throws {
        XCTAssertEqual(try words("max-or-ultra"),
                       ["Your weekly limit keeps running out.", "It ran out in 2 of the last 4 weeks.",
                        "Claude was closed for about 1h in total."])
        XCTAssertEqual(try words("weekly-saved-reset"),
                       ["Your weekly limit keeps getting tight.",
                        "In the last 4 weeks, it ran out in 1 and a saved reset kept it open in 1.",
                        "Codex was closed for about 30m in total."])
        // A week still closed has no length: no total, and the box takes a sentence's place.
        let blocked = try PlanCheckTestTable.fixture("weekly-company-blocked").panel
        XCTAssertEqual([blocked.heading] + blocked.sentences,
                       ["Your weekly limit keeps running out.", "It ran out in 3 of the last 4 weeks."])
    }

    /// The one confirmed tier names Max, with its list price and Ultra's difference; without it,
    /// Max or Ultra as before.
    func testMaxByItsTier() throws {
        let max = try PlanCheckTestTable.fixture("max").panel
        XCTAssertEqual(max.identity.title, "Claude · Max")
        XCTAssertEqual([max.heading] + max.sentences, try words("max-or-ultra"))
        let comparison = try XCTUnwrap(max.comparison)
        XCTAssertEqual(comparison.current.title, "Max · Current plan")
        XCTAssertEqual(comparison.current.lines, ["$100 a month, list price"])
        XCTAssertEqual(comparison.options.first?.title, "Ultra · $100 more per month")
        guard case .shown(let suggestion) = max.advice else { return XCTFail("\(max.advice)") }
        XCTAssertEqual(suggestion.line, "Ultra includes more usage.")

        let either = try PlanCheckTestTable.fixture("max-or-ultra").panel
        XCTAssertEqual(either.identity.title, "Claude · Max or Ultra")
        XCTAssertEqual(either.comparison?.current.lines, ["Price not known"])
    }

    /// A price entered under the form's tier applies; one entered under another known tier does
    /// not, and the comparison keeps Max's list price and Ultra's difference; one entered with no
    /// tier known applies.
    func testAnEnteredPriceFollowsItsTier() throws {
        let table = try PlanCheckTestTable.load()
        let form = try XCTUnwrap(PlanCheckTestTable.fixture("max").panel.comparison?.priceForm)
        XCTAssertEqual(form.tier, "default_claude_max_5x")
        func comparison(_ tier: String?) throws -> PlanCheckComparison {
            let choice = PlanCheckChoice.price(amount: "200", currency: "USD", rows: form.rows, word: form.word,
                                               tier: tier)
            let f = try XCTUnwrap(PlanCheckFixtures.fixture("max", table: table, choices: [choice]))
            XCTAssertEqual(f.result.state.enteredPrice?.tier, tier)
            return try XCTUnwrap(f.panel.comparison)
        }
        XCTAssertEqual(try comparison(form.tier).current.lines, ["$200 a month, your price"])
        XCTAssertEqual(try comparison(nil).current.lines, ["$200 a month, your price"])
        let other = try comparison("tier_other")
        XCTAssertEqual(other.current.lines, ["$100 a month, list price"])
        XCTAssertEqual(other.options.first?.title, "Ultra · $100 more per month")
        XCTAssertEqual(other.priceLink, "Enter your price")
    }

    func testRule04() throws {
        XCTAssertEqual(try words("five-hour-you-pay"),
                       ["Your 5-hour limit keeps running out.",
                        "It closed Codex on 4 of the last 30 days, for about 3h 56m in total.",
                        "Your weekly allowance held."])
    }

    func testRule05() throws {
        XCTAssertEqual(try words("model"),
                       ["Your Fable weekly limit keeps running out.", "It reached 100% in 2 of the last 4 weeks.",
                        "Your other limits still had room both times."])
    }

    func testRule06() throws {
        XCTAssertEqual(try words("blocked-now"),
                       ["Your weekly limit is blocking new requests.",
                        "The weekly limit’s scheduled reset is Mar 22, 9:00 am."])
        XCTAssertEqual(try words("blocked-credit-limit"),
                       ["New requests are blocked.", "The credit meter has reached its limit of $50.",
                        "The weekly limit’s scheduled reset is Mar 22, 9:00 am."])
    }

    func testRule07() throws {
        XCTAssertEqual(try words("tight-for-you"),
                       ["This plan is tight for you.",
                        "On Mar 16 you said limits made you change or delay work often.",
                        "Kvotar recorded no blocks."])
    }

    func testRule08() throws {
        XCTAssertEqual(try words("too-early"),
                       ["It’s too early to judge your plan.",
                        "Kvotar needs two weeks of readings to tell whether this plan fits.",
                        "Kvotar started checking coverage on Mar 6."])
        XCTAssertEqual(try words("too-few"),
                       ["There are too few readings to judge your plan.",
                        "Kvotar needs two weeks of readings to tell whether this plan fits.",
                        "None of the last 4 weeks has enough readings."])
    }

    func testRule09() throws {
        XCTAssertEqual(try words("schedule"),
                       ["Your monthly limit rises on a schedule.", "It was reached in January and February.",
                        "It went up by 100 credits on Feb 1 and Mar 1."])
    }

    func testRule10() throws {
        XCTAssertEqual(try words("one-long"),
                       ["One long interruption in the last 30 days.", "Kvotar first saw access closed on Mar 6."])
    }

    func testRule11() throws {
        XCTAssertEqual(try words("room-to-spare"),
                       ["You have room to spare on this plan.", "Kvotar recorded no blocks in 8 weeks.",
                        "The highest recorded use was 10% of the weekly limit."])
        guard case .shown(let s) = try PlanCheckTestTable.fixture("room-to-spare").panel.advice
        else { return XCTFail("rule 11 suggests the smaller plan") }
        XCTAssertEqual(s.title, "Go costs $12 less per month than Plus.")
        XCTAssertEqual(s.line, "Smaller limits. Your current percentages cannot predict whether these will be enough.")
    }

    func testRule12() throws {
        XCTAssertEqual(try words("model-once"), ["Fable reached its weekly limit once.", "It reached 100% on Mar 1."])
    }

    func testRule13() throws {
        XCTAssertEqual(try words("tight-week"),
                       ["This plan fits, although one week got tight.",
                        "By Mar 5, 95% was used with more than a day to go.", "Kvotar recorded no blocks."])
    }

    func testOftenTight() throws {
        XCTAssertEqual(try words("often-tight"),
                       ["Your weekly limit often gets tight.", "It got tight in 3 of the last 4 weeks.",
                        "Kvotar recorded no week at 100%."])
    }

    func testRule14() throws {
        XCTAssertEqual(try words("ran-out-once"),
                       ["Your weekly limit ran out once.",
                        "It reached 100% on Mar 8, and work went on with usage credits."])
    }

    func testRule15() throws {
        XCTAssertEqual(try words("fits"), ["This plan fits.", "Kvotar recorded no blocks or tight weeks."])
    }

    func testRule16() throws {
        XCTAssertEqual(try words("no-pattern"),
                       ["No recurring pattern yet.", "Kvotar recorded 2 blocks in the last 30 days, about 1h 2m in total."])
    }

    // MARK: Across every fixture

    /// A heading, at most two sentences (one beside the block box), and one suggestion: a title,
    /// a short line of at most two sentences, and a button. Each sentence is one, none is empty,
    /// and no line stands beside the block box.
    func testEveryPanelFitsTenSeconds() throws {
        func oneSentence(_ text: String) -> Bool {
            !text.isEmpty && text.hasSuffix(".") && !text.dropLast().contains(". ")
        }
        for f in PlanCheckFixtures.all(table: try PlanCheckTestTable.load()) {
            let p = f.panel
            XCTAssertFalse(p.heading.isEmpty, f.name)
            XCTAssertLessThanOrEqual(p.sentences.count, p.blockBox == nil ? 2 : 1, f.name)
            for sentence in p.sentences { XCTAssertTrue(oneSentence(sentence), "\(f.name): \(sentence)") }
            if case .shown(let s) = p.advice {
                XCTAssertFalse(s.title.isEmpty, f.name)
                XCTAssertFalse(s.button.isEmpty, f.name)
                if let line = s.line {
                    XCTAssertTrue(line.hasSuffix("."), "\(f.name): \(line)")
                    XCTAssertLessThanOrEqual(line.dropLast().components(separatedBy: ". ").count, 2, "\(f.name): \(line)")
                }
                if p.blockBox != nil { XCTAssertNil(s.line, "\(f.name): no line beside the block box") }
            }
        }
    }

    /// Heading, chart, Why and request count the same closings.
    func testOneSetOfEvidence() throws {
        let fiveHour = try PlanCheckTestTable.fixture("five-hour-you-pay").panel
        guard case .days(let chart)? = fiveHour.chart else { return XCTFail("rule 4 draws the days") }
        XCTAssertEqual(chart.marks.filter { $0 }.count, 4)
        XCTAssertTrue(fiveHour.sentences[0].contains("4 of the last 30 days"))
        XCTAssertEqual(fiveHour.why.stops.count, 4)
        XCTAssertTrue(chart.spoken.hasPrefix("5-hour limit closed Codex on 4 of the last 30 days"))

        let weekly = try PlanCheckTestTable.fixture("max-or-ultra").panel
        guard case .weeks(let bars, _)? = weekly.chart else { return XCTFail("rule 3 draws the weeks") }
        XCTAssertEqual(bars.filter(\.ranOut).count, 2)
        XCTAssertTrue(weekly.sentences[0].contains("2 of the last 4 weeks"))
        XCTAssertEqual(weekly.why.stops.count, 2)

        let blocked = try PlanCheckTestTable.fixture("weekly-company-blocked").panel
        guard case .weeks(let blockedBars, _)? = blocked.chart, let request = blocked.request
        else { return XCTFail("rule 3 with a request") }
        XCTAssertEqual(blockedBars.filter(\.ranOut).count, 3)
        XCTAssertEqual(blocked.why.stops.count, 3)
        XCTAssertEqual(request.facts.readings.filter { $0.contains("the weekly limit read 100%") }.count, 3)
    }

    func testFloorsRoundDown() {
        XCTAssertEqual(PlanCheckDisplay.floorPercent(120.6), "120")
        XCTAssertEqual(PlanCheckDisplay.floorPercent(99.99), "99")
        XCTAssertEqual(PlanCheckDisplay.floorPercent(90), "90")
    }

    func testEveryStringKeepsTheCopyRules() throws {
        let banned = ["would save", "will save", "would have been", "lost", "stopping you"]
        for f in PlanCheckFixtures.all(table: try PlanCheckTestTable.load()) {
            for text in Self.strings(f.panel) {
                XCTAssertNil(UserCopyRules.pollingWord(in: text), "\(f.name): \(text)")
                for word in banned {
                    XCTAssertFalse(text.lowercased().contains(word), "\(f.name): \(text)")
                }
                if text.contains("enough") {
                    XCTAssertTrue(text.contains("will be enough") || text.contains("enough readings")
                                  || text.contains("two weeks of readings"), "\(f.name): \(text)")
                }
            }
        }
    }

    func testMissingInputsDropTheirClause() throws {
        // A monthly reading older than the live figure drops `is left this month`.
        let stale = try XCTUnwrap(PlanCheckFixtures.fixture("monthly-company", table: PlanCheckTestTable.load(),
                                                            later: 601)).panel
        XCTAssertEqual(stale.sentences, ["It was reached in January and February."])
        // No table: no price line, no comparison, no suggestion.
        let noTable = try PlanCheckTestTable.fixture("no-table").panel
        XCTAssertNil(noTable.why.prices)
        XCTAssertNil(noTable.comparison)
        XCTAssertEqual(noTable.advice, .none)
        // No account named: the identity says so, and no email reaches the panel.
        let unnamed = try PlanCheckTestTable.fixture("not-identified").panel
        XCTAssertEqual(unnamed.identity.account, "Account not identified")
    }

    /// A 5-hour reset in four hours and a weekly one days away: access returns at the weekly one.
    func testTheBoxNamesTheHoldingLimit() throws {
        let r = PlanCheckFixtures.Recorder(tool: .codex, account: AccountKey(rawValue: "codex:synthetic-box"))
        let end = 63 * 86_400.0, hour = 3_600.0, minute = 60.0
        r.history()
        var t = end + hour
        while t <= end + hour + 30 * minute {
            r.write(r.codex(five: .init(100, end + 5 * hour), weekly: .init(100, 66 * 86_400), at: t), at: t)
            t += 5 * minute
        }
        let table = try PlanCheckTestTable.load()
        let asOf = end + hour + 30 * minute
        let result = r.evaluate(asOf: asOf, table: table)
        let panel = PlanCheckDisplay.panel(result, context: .init(
            email: nil, identified: true, planBadge: nil, table: table,
            now: PlanCheckFixtures.base.addingTimeInterval(asOf)))
        let box = try XCTUnwrap(panel.blockBox ?? panel.sentences.first.map { .init(title: "", sentence: $0) })
        XCTAssertTrue(box.sentence.contains("The weekly limit’s scheduled reset is Mar 22"), box.sentence)
    }

    func testStopRowsMatchHistory() throws {
        let f = try PlanCheckTestTable.fixture("no-pattern")
        let expected = f.result.evidence.blocks.sorted { $0.firedAt > $1.firedAt }.map(HistoryDisplay.blockRow)
        XCTAssertEqual(f.panel.why.stops, expected)
        XCTAssertEqual(f.panel.why.stops.map(\.label), ["Mar 9 · 5-hour · already under way at 6:00 pm",
                                                        "Mar 6 · 5-hour · already under way at 6:00 pm"])
    }

    // MARK: Helpers

    static func strings(_ p: PlanCheckPanel) -> [String] {
        var out = [p.heading] + p.sentences + p.why.facts + p.why.coverage + p.why.notes + [p.why.rule]
        out += [p.identity.title, p.identity.account, p.identity.payer].compactMap { $0 }
        if let b = p.blockBox { out += [b.title, b.sentence] }
        switch p.advice {
        case .shown(let s): out += [s.title, s.button] + [s.line].compactMap { $0 }
        case .setAside(let notice, let undo, _): out += [notice, undo]
        case .link(let note, let label, _): out += [note, label].compactMap { $0 }
        case .none: break
        }
        if let c = p.comparison {
            out += [c.title, c.current.title] + c.current.lines + c.foot + [c.keep.title] + c.keep.lines
            for row in c.options { out += [row.title] + row.lines }
        }
        if let r = p.request {
            out += [r.suggestion, PlanCheckDisplay.message(r.facts, draft: PlanCheckDraft(facts: r.facts))]
        }
        return out
    }
}

/// The request: the ask first and alone, the readings after, nothing that names the person.
final class PlanCheckRequestTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    func testEachMessage() throws {
        let r = try XCTUnwrap(try PlanCheckTestTable.fixture("weekly-company-blocked").panel.request)
        XCTAssertEqual(r.suggestion, "Ask about a larger seat.")
        XCTAssertEqual(PlanCheckDisplay.message(r.facts, draft: PlanCheckDraft(facts: r.facts)), """
            Hi, could we look at Team Premium for my Claude account, if I’m on Team Standard?

            Recorded by Kvotar for this account:
            The weekly limit’s scheduled reset is Mar 22, 9:00 am.
            Mar 19, 10:00 am: the weekly limit read 100%.
            Mar 19, 10:00 am: access was already closed.
            Mar 15, 8:30 am: the weekly limit read 100%.
            Mar 15, 8:30 am: access was already closed.
            Mar 1, 8:30 am: the weekly limit read 100%.
            """)

        let credit = try XCTUnwrap(try PlanCheckTestTable.fixture("blocked-credit-limit").panel.request)
        XCTAssertEqual(credit.facts.asks, ["Hi, which credit limit on Claude applies to me, and could it be raised?"])
        XCTAssertEqual(credit.facts.readings.last, "Mar 19: the credit meter was at its limit.")

        let monthly = try XCTUnwrap(try PlanCheckTestTable.fixture("monthly-company").panel.request)
        XCTAssertEqual(monthly.facts.asks, ["Hi, could you raise the monthly limit on Codex?"])
        XCTAssertEqual(monthly.facts.readings, ["February: the monthly limit was reached.",
                                                "January: the monthly limit was reached."])
        XCTAssertTrue(monthly.facts.monthly)
    }

    func testTheAskStandsAlone() throws {
        for name in PlanCheckFixtures.names {
            guard let f = PlanCheckFixtures.fixture(name, table: try PlanCheckTestTable.load()),
                  let r = f.panel.request else { continue }
            var draft = PlanCheckDraft(facts: r.facts)
            draft.includeReadings = false
            let message = PlanCheckDisplay.message(r.facts, draft: draft)
            XCTAssertEqual(message, r.facts.asks.joined(separator: " "), name)
            XCTAssertNil(message.rangeOfCharacter(from: .decimalDigits), "\(name): \(message)")
            XCTAssertFalse(message.lowercased().contains("because"), name)
        }
    }

    func testTheMessageHoldsNoIdentity() throws {
        for name in PlanCheckFixtures.names {
            guard let f = PlanCheckFixtures.fixture(name, table: try PlanCheckTestTable.load()),
                  let r = f.panel.request else { continue }
            var draft = PlanCheckDraft(facts: r.facts)
            draft.includeReadings = true
            let message = PlanCheckDisplay.message(r.facts, draft: draft)
            XCTAssertFalse(message.contains("@"), name)
            XCTAssertFalse(message.contains("synthetic"), name)
        }
    }

    func testNotIdentified() throws {
        let r = try XCTUnwrap(try PlanCheckTestTable.fixture("not-identified").panel.request)
        XCTAssertTrue(r.facts.notIdentified)
        XCTAssertFalse(PlanCheckDraft(facts: r.facts).includeReadings)
        XCTAssertEqual(r.facts.readingsHeading,
                       "Recorded by Kvotar. Codex didn’t say whose readings these are, so they may cover more than one account.")
    }
}
