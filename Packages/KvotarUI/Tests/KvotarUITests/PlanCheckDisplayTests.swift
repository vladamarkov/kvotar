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

    /// The suggestion the comparison gives, whatever the heading: under a `Keep …` heading the tab
    /// shows none (Compare plans alone), and its words still feed What to do under `Consider …`.
    static func suggestion(_ result: PlanCheckResult, context: PlanCheckDisplay.Context) -> PlanCheckPanel.Suggestion? {
        PlanCheckDisplay.suggestion(.init(result: result, context: context))
    }
}

/// Every heading and its evidence, in the spec's words (docs/spec/stops-and-plan-check.md, "The
/// conclusion"), from synthetic histories run through the real rules.
final class PlanCheckDisplayTests: XCTestCase {

    /// The window's title bar reads as its header does.
    func testTheWindowTitleIsTheHeaders() {
        XCTAssertEqual(PlanCheckDisplay.windowTitle, "Plan Check")
        XCTAssertEqual(PlanCheckDisplay.windowTitle, PlanCheckDisplay.Overview.title)
    }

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
                       ["Your weekly limit keeps running out.", "It ran out in 2 of the last 4 weeks."])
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
        // Keep Max for now: Compare plans alone on the tab; the comparison's own words stay.
        XCTAssertEqual(max.advice, .none)
        XCTAssertEqual(max.compare, PlanCheckDisplay.comparePlans)
        let f = try PlanCheckTestTable.fixture("max")
        let suggestion = try XCTUnwrap(PlanCheckTestTable.suggestion(f.result, context: f.context))
        XCTAssertEqual(suggestion.line, "Ultra includes more usage.")

        let either = try PlanCheckTestTable.fixture("max-or-ultra").panel
        XCTAssertEqual(either.identity.title, "Claude · Max or Ultra")
        XCTAssertEqual(either.comparison?.current.lines, ["Price not known"])
    }

    /// Final review gap: the price form promises only what it does (an entered price is compared
    /// where the currency and payer match), and isn't offered while a plan change is open.
    func testThePriceFormsPromise() throws {
        let form = try XCTUnwrap(PlanCheckTestTable.fixture("max").panel.comparison?.priceForm)
        XCTAssertEqual(form.note, "Other plans are compared with your price where the currency and payer match.")
        let table = try PlanCheckTestTable.load()
        let day = 86_400.0
        let r = PlanCheckFixtures.Recorder(tool: .claude, account: AccountKey(rawValue: "claude:synthetic-pending"))
        r.history(from: 0, to: 59.6 * day, plan: "pro")
        r.history(from: 59.7 * day, to: 60 * day, every: 2 * 3_600, plan: "max", weekly: { _ in 100 })
        let result = r.evaluate(asOf: 60 * day, table: table)
        XCTAssertNotNil(result.plan.pending, "the move to Max is open")
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: PlanCheckFixtures.base + 60 * day))
        XCTAssertNil(panel.priceForm, "no form for a plan nobody knows now")
        XCTAssertNil(panel.comparison?.priceForm)
    }

    /// "Other options" is the display model's copy, not the view's.
    func testOtherOptionsIsModelCopy() {
        XCTAssertEqual(PlanCheckDisplay.Compare.otherOptions, "Other options")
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
                       ["Your highest weekly reading was 10%."],
                       "Codex knows only the two windows read since day 50")
        XCTAssertEqual(try words("too-few"),
                       ["Your highest weekly reading was 10%.",
                        "Hold off on switching because gaps could hide higher usage."])
    }

    func testAnEarlierPeakIsUsefulBeforeAnyPattern() throws {
        let panel = try PlanCheckTestTable.fixture("older-peak").panel
        XCTAssertEqual(panel.heading, "An earlier weekly reading reached 96%.")
        // Ruling 11: the plan on record then matches the plan now, so no change is implied.
        XCTAssertFalse(panel.sentences.contains("Check whether your allowance has changed since then."))
        XCTAssertTrue(panel.sentences.contains("That reading was on your current plan."), "\(panel.sentences)")
        XCTAssertNil(panel.chart, "no weeks chart: the window's rows draw the weeks")
        XCTAssertNil(panel.request)
    }

    /// Ruling 11: the change is said only where another plan's word is on record.
    func testAnEarlierPeakUnderAnotherPlanAsksAboutTheChange() throws {
        let panel = try PlanCheckTestTable.fixture("older-peak-other-plan").panel
        XCTAssertEqual(panel.heading, "An earlier weekly reading reached 96%.")
        XCTAssertTrue(panel.sentences.contains("Check whether your allowance has changed since then."))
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
        let f = try PlanCheckTestTable.fixture("room-to-spare")
        // A Keep heading: the comparison stays available as Compare plans alone.
        XCTAssertTrue(f.panel.recommendation.isKeep)
        XCTAssertEqual(f.panel.compare, PlanCheckDisplay.comparePlans, "rule 11 keeps the comparison available")
        // Decision rule 3: a failed check keeps the plan; why the smaller plan isn't suggested is
        // a reason line on the tab, after the facts, said once; no box and no plan price.
        XCTAssertEqual(f.panel.recommendation.heading, "Keep Plus")
        XCTAssertFalse(f.panel.whatToDoShown(current: true))
        let lines = f.panel.reasonLines(showFinding: true)
        XCTAssertEqual(lines.filter { $0 == "Kvotar can’t verify how much usage Go includes." }.count, 1, "\(lines)")
        XCTAssertEqual(lines.last, "Kvotar can’t verify how much usage Go includes.")
        XCTAssertFalse(lines.joined().contains("$"), "\(lines)")
    }

    func testDowngradeRequiresTwentyPercentSpareOnBothLimitsBeforeRounding() throws {
        typealias F = PlanCheckFixtures
        let table = try PlanCheckTestTable.load()
        func fixture(weekly: Double, short: Double, open: Double? = nil,
                     endDay: Double = 55) throws -> PlanCheckPanel {
            let r = F.Recorder(tool: .claude, account: F.claudeKey)
            // Start before day zero to observe eight complete weeks within the table’s validity.
            let end = endDay * F.day
            var t = -10 * F.day
            while t <= end {
                let used = r.weeklyReset(t) > end ? open ?? weekly : weekly
                r.write(r.claude(five: .init(short, t + 5 * F.hour),
                                 weekly: .init(used, r.weeklyReset(t)), credential: "max",
                                 tier: "default_claude_max_5x", at: t), at: t)
                t += 4 * F.hour
            }
            let result = r.evaluate(asOf: end, table: table)
            let context = PlanCheckDisplay.Context(email: nil, table: table, now: result.asOf)
            return PlanCheckDisplay.panel(result, context: context)
        }
        // What the tab shows: the heading, the box only under Consider, and under Keep the failed
        // check's reason once among the reason lines, naming no larger plan or price.
        func keeps(_ panel: PlanCheckPanel, _ reason: String, _ label: String) {
            XCTAssertEqual(panel.recommendation.heading, "Keep Max", label)
            XCTAssertFalse(panel.whatToDoShown(current: true), label)
            let lines = panel.reasonLines(showFinding: true)
            XCTAssertEqual(lines.filter { $0 == reason }.count, 1, "\(label): \(lines)")
            XCTAssertFalse(lines.contains { $0.contains("Ultra") || $0.contains("$") }, "\(label): \(lines)")
        }
        let exact = try fixture(weekly: 16, short: 16)
        XCTAssertEqual(exact.recommendation.heading, "Consider downgrading")
        XCTAssertTrue(exact.whatToDoSentences(current: true).joined().contains("Pro"), "\(exact.whatToDoSentences(current: true))")
        let margin = "Your readings don’t establish 20% spare capacity on every limit of Pro."
        keeps(try fixture(weekly: 10, short: 10, open: 16.01), margin, "this week at 16.01%")
        keeps(try fixture(weekly: 10, short: 10, endDay: 62), "Kvotar can’t verify how much usage Pro includes.", "expired ratio")
        for (weekly, short) in [(16.01, 10.0), (10, 16.01)] {
            keeps(try fixture(weekly: weekly, short: short), margin, "\(weekly)/\(short)")
        }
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
                        "It reached 100% on Mar 8.", "Usage credits were available."])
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
        let bars = try XCTUnwrap(weekly.limits.first { $0.limit == .accountWeekly }).bars
        XCTAssertEqual(bars.suffix(4).filter(\.ranOut).count, 2)
        XCTAssertTrue(weekly.sentences[0].contains("2 of the last 4 weeks"))
        XCTAssertEqual(weekly.why.stops.count, 2)

        let blocked = try PlanCheckTestTable.fixture("weekly-company-blocked").panel
        guard let request = blocked.request else { return XCTFail("rule 3 with a request") }
        let blockedBars = try XCTUnwrap(blocked.limits.first { $0.limit == .accountWeekly }).bars
        XCTAssertEqual(blockedBars.suffix(4).filter(\.ranOut).count, 2)
        // The current block still belongs in the dated evidence and the administrator request.
        XCTAssertNotNil(blocked.blockBox)
        XCTAssertEqual(blocked.why.stops.count, 3)
        XCTAssertEqual(reachedDays(request.facts.readings), 3, request.facts.readings.description)
    }

    func testFloorsRoundDown() {
        XCTAssertEqual(PlanCheckDisplay.floorPercent(120.6), "120")
        XCTAssertEqual(PlanCheckDisplay.floorPercent(99.99), "99")
        XCTAssertEqual(PlanCheckDisplay.floorPercent(90), "90")
    }

    func testEveryStringKeepsTheCopyRules() throws {
        let banned = ["would save", "will save", "would have been", "lost", "stopping you"]
        let all = PlanCheckFixtures.all(table: try PlanCheckTestTable.load())
        // The scan reaches the window's new parts: a row line, a week's detail, a reset's question,
        // the payer choice, the question's span and the assumption.
        let scanned = Set(all.flatMap { Self.strings($0.panel) })
        for part in ["Lighter bars are earlier readings.", "Readings cover the whole week.", "Did you use a saved reset?",
                     "My company", "In the last 30 days · Optional", "Earlier reading", "Assumed from plan",
                     "Why does this matter?", "Highest single reading · 5% · week ending Mar 15", "Assumes you were on Claude Max the whole time."] {
            XCTAssertTrue(scanned.contains(part), part)
        }
        for f in all {
            for text in Self.strings(f.panel) {
                XCTAssertNil(UserCopyRules.pollingWord(in: text), "\(f.name): \(text)")
                for word in banned {
                    XCTAssertFalse(text.lowercased().contains(word), "\(f.name): \(text)")
                }
                if text.contains("enough") {
                    // Ruling 24's heading is a past fact, not a promise about a plan.
                    XCTAssertTrue(text.contains("will be enough") || text.contains("enough readings")
                                  || text == "One weekly allowance wasn’t enough."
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
        case .note(let note): out.append(note)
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
        // The window's own parts: the dates, the assumption, who pays, the question, and every
        // limit row with its bars, week details and reset questions.
        out += [p.basis, p.assumes, p.compare].compactMap { $0 } + [p.limitsTitle]
        let payer = p.identity.payerChoice
        out += [payer.prompt, payer.help.title, payer.help.button] + payer.options.map(\.label)
        out += payer.help.paragraphs + [payer.assumed].compactMap { $0 }
        out += [p.question.title, p.question.prompt, p.question.span, p.question.clear, p.question.footnote,
                p.question.saved, p.question.clearHint]
        // The layout's own words: the key, the hint, the dates' caption, the overview card's.
        out += p.legend.map(\.text) + [p.selectHint].compactMap { $0 } + [p.datesCaption, p.review]
        out += p.latest.flatMap { [$0.title, $0.value, $0.spoken] }
        if case .days(let d)? = p.chart { out += [d.caption, d.range, d.spoken] }
        out += p.question.options.map(\.label)
        for row in p.limits {
            out += [row.name, row.title, row.window, row.filled, row.spoken]
            out += [row.busiest, row.coverage, row.key, row.resetNote, row.gapCaption].compactMap { $0 }
            for bar in row.bars + [row.open].compactMap({ $0 }) {
                out += [bar.label, bar.short, bar.spoken]
                guard let d = bar.detail else { continue }
                out += [d.title] + d.lines
                for reset in d.resets { out += [reset.text] + [reset.question].compactMap { $0 } + reset.options.map(\.label) }
            }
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
        // Ruling 26 g: a greeting, what happened in plain numbers, the ask naming only what
        // Kvotar knows (the seat isn't confirmed, so no "if I'm on"), thanks; then one line a week.
        XCTAssertEqual(PlanCheckDisplay.message(r.facts, draft: PlanCheckDraft(facts: r.facts)), """
            Hi,

            My Claude weekly limit ran out in 2 of the last 4 completed weeks and again on Mar 19. \
            Could you check which Claude seat I have, and whether a larger one is available?

            Thanks!

            From Kvotar, the app that tracks my limits:
            Week to Mar 22: reached 100% on Mar 19; access was closed
            Week to Mar 15: reached 100% on Mar 15; access was closed
            Week to Mar 1: reached 100% on Mar 1; access was closed
            """)
        XCTAssertFalse(PlanCheckDisplay.message(r.facts, draft: PlanCheckDraft(facts: r.facts)).contains("if I’m on"))

        let credit = try XCTUnwrap(try PlanCheckTestTable.fixture("blocked-credit-limit").panel.request)
        XCTAssertEqual(credit.facts.asks, ["Which credit limit on Claude applies to me, and could it be raised?"])
        XCTAssertEqual(credit.facts.readings.last, "Mar 19: the credit meter was at its limit.")

        let monthly = try XCTUnwrap(try PlanCheckTestTable.fixture("monthly-company").panel.request)
        XCTAssertEqual(monthly.facts.asks, ["Could you raise the monthly limit on Codex?"])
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
            // Without the readings, no figure: the greeting, the asks and thanks alone.
            XCTAssertEqual(message, "Hi,\n\n" + r.facts.asks.joined(separator: " ") + "\n\nThanks!", name)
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
                       "From Kvotar, the app that tracks my limits. Codex didn’t say whose readings these are, so they may cover more than one account.")
        // Unticked, so the message says nothing of what happened: the readings may be another's.
        let message = PlanCheckDisplay.message(r.facts, draft: PlanCheckDraft(facts: r.facts))
        XCTAssertFalse(message.contains("My "), message)
        XCTAssertNil(message.rangeOfCharacter(from: .decimalDigits), message)
    }

    /// Ticked, an account not identified is never called mine: the sentence names the account
    /// the developer uses, as the heading over the readings warns (review-c9 must fix 4).
    func testNotIdentifiedTickedClaimsNoOwnership() throws {
        let r = try XCTUnwrap(try PlanCheckTestTable.fixture("not-identified").panel.request)
        var draft = PlanCheckDraft(facts: r.facts)
        draft.includeReadings = true
        let ask = PlanCheckDisplay.writtenAsk(r.facts, draft: draft)
        XCTAssertFalse(ask.contains("My "), ask)
        XCTAssertEqual(r.facts.happened,
                       "The 5-hour limit of the Codex account I use closed access on 4 of the last 30 days, most recently on Mar 12.")
    }

    /// A limit the developer marked shared is the shared one, never "my" limit.
    func testASharedLimitIsTheSharedOne() throws {
        let r = try XCTUnwrap(try PlanCheckTestTable.fixture("request-shared").panel.request)
        XCTAssertEqual(r.facts.happened, "The shared Codex monthly limit was reached in January and February.")
    }

    /// A model's sentence counts the completed weeks its readings hold, the same ones the
    /// attached lines list: two weeks of readings give both of two, never "of the last 4".
    func testAModelsSentenceCountsItsOwnCompletedWeeks() throws {
        typealias F = PlanCheckFixtures
        typealias L = F.L
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        r.history(from: 45 * F.day, models: { t in [("Spark", L(10, r.weeklyReset(t)))] })
        for d in [F.deadline(week: 0), F.deadline(week: 1)] {
            let t = d - F.hour
            r.write(r.codex(five: L(5, t + 5 * F.hour), weekly: L(10, d), models: [("Spark", L(100, d))], at: t), at: t)
        }
        let table = try PlanCheckTestTable.load()
        let result = r.evaluate(table: table, state: .init(payer: .init(.company, at: Int(F.base.timeIntervalSince1970 + F.end))))
        guard case .modelKeepsRunningOut("Spark", 2) = result.conclusion else { return XCTFail("\(result.conclusion)") }
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, identified: true, planBadge: nil,
                                                                  table: table, now: F.base + F.end))
        let facts = try XCTUnwrap(panel.request?.facts)
        let happened = try XCTUnwrap(facts.happened)
        XCTAssertTrue(happened.hasPrefix("My Spark weekly limit on Codex ran out in both of the last 2 completed weeks, most recently on "),
                      happened)
        XCTAssertEqual(facts.readings.count, 2, facts.readings.description)
        let latest = try XCTUnwrap(facts.readings.first?.components(separatedBy: "reached 100% on ").last)
        XCTAssertTrue(happened.hasSuffix("most recently on \(latest)."), "\(happened) / \(facts.readings)")
    }

    /// Without a current hit, the latest date is the latest completed week's.
    func testTheWeeklySentenceTakesItsDateFromTheCompletedWeeks() throws {
        let r = try XCTUnwrap(try PlanCheckTestTable.fixture("company-paid").panel.request)
        let happened = try XCTUnwrap(r.facts.happened)
        XCTAssertFalse(happened.contains("again on"), happened)
        XCTAssertTrue(happened.contains("completed weeks"), happened)
    }

    /// The reset is not among the readings: the week lines carry the dates (coordinator, c10).
    func testTheReadingsCarryNoScheduledReset() throws {
        for name in PlanCheckFixtures.names {
            guard let f = PlanCheckFixtures.fixture(name, table: try PlanCheckTestTable.load()),
                  let r = f.panel.request else { continue }
            XCTAssertFalse(r.facts.readings.contains { $0.contains("scheduled reset") }, name)
        }
    }
}
