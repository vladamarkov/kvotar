import XCTest
import KvotarCore
@testable import KvotarUI

/// The words of the layout plan (ui-review steps 2–6 and 9–11, rulings 24 and 25): every
/// sentence the new layout says, from synthetic fixtures run through the real rules.
final class PlanCheckLayoutWordsTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private func fixture(_ name: String, choices: [PlanCheckChoice] = []) throws -> PlanCheckFixtures.Fixture {
        try XCTUnwrap(PlanCheckFixtures.fixture(name, table: PlanCheckTestTable.load(), choices: choices), name)
    }

    private func day(_ t: Int) -> String { Fmt.monthDay(Date(timeIntervalSince1970: TimeInterval(t))) }

    private func row(_ panel: PlanCheckPanel, _ name: String) throws -> PlanCheckPanel.LimitRow {
        try XCTUnwrap(panel.limits.first { $0.name == name }, "\(panel.limits.map(\.name))")
    }

    // MARK: Step 2. Who pays

    func testWhoPaysExplainsItselfAtTheChoice() throws {
        let company = try fixture("company-paid").panel.identity.payerChoice
        XCTAssertEqual(company.prompt, "Who pays for this plan?")
        XCTAssertEqual(company.options.map(\.label), ["I pay", "My company"])
        XCTAssertNil(company.assumed, "said by the developer")
        let guess = try fixture("room-to-spare").panel.identity.payerChoice
        XCTAssertEqual(guess.options.map(\.label), ["I pay", "My company"], "the guess is said apart, not in the label")
        XCTAssertEqual(guess.assumed, "Assumed from plan")
        XCTAssertEqual(guess.chosen, .developer)
        XCTAssertEqual(guess.help.title, "Why does this matter?")
        XCTAssertEqual(guess.help.button, "Why does this matter?")
        XCTAssertEqual(guess.help.paragraphs, [
            "If you pay, Kvotar helps you compare plans and prices. If your company pays, you can preview a request for your administrator. Only an administrator can change some limits, even if you pay.",
            "This choice applies to this account. It won’t change your bill or send a message.",
        ])
        XCTAssertNil(PlanCheckDisplay.payerChoice(.developer, told: true).assumed, "a click is said")
    }

    // MARK: Step 3. The conclusion and its evidence line

    func testTheEvidenceLineIsOneCompactLine() throws {
        for (name, count) in [("company-paid", "All 8 weeks"), ("codex-two-weeks", "Both weeks")] {
            let f = try fixture(name)
            let weeks = f.result.weeklyHistory.assessment
            XCTAssertEqual(f.panel.basis, "Weekly readings · \(count) · \(day(weeks.last!.period.start))–\(day(weeks.first!.period.end - 1))", name)
        }
        let five = try fixture("five-hour-you-pay")
        let now = Int(five.result.asOf.timeIntervalSince1970)
        XCTAssertEqual(five.panel.basis, "5-hour readings · Last 30 days · \(day(now - 30 * 86_400))–\(day(now))")
        let first = try fixture("first-days")
        XCTAssertEqual(first.panel.basis,
                       "Weekly readings · This week so far · from \(day(Int(try XCTUnwrap(first.result.weeklyHistory.open).period.start)))")
        let fable = try fixture("claude-max-model")
        XCTAssertTrue(fable.panel.basis?.hasPrefix("Fable weekly readings · ") == true, fable.panel.basis ?? "nil")
    }

    /// The thin-history count is the evidence line's: never said again as a sentence.
    func testTheCountIsNotRepeatedAsASentence() throws {
        let two = try fixture("codex-two-weeks").panel
        XCTAssertNotNil(two.basis)
        XCTAssertFalse(two.sentences.contains { $0.hasPrefix("You have readings in") }, "\(two.sentences)")
    }

    /// The window's own Codex picture says ruling 24's heading.
    func testTheOverAllowanceFixtureLeadsWithWhatItMeans() throws {
        let p = try fixture("codex-over-allowance").panel
        XCTAssertEqual(p.heading, "One weekly allowance wasn’t enough.")
        // c6-2: the advice is apart from the evidence, beside Compare plans; the evidence line
        // and rows say `1 week`, never `The one week` or `in the 1 weeks`.
        XCTAssertFalse(p.sentences.contains { $0.hasPrefix("If limits delayed") }, "\(p.sentences)")
        XCTAssertEqual(p.compareLead, "If limits delayed your work, try a larger allowance in Compare plans.")
        XCTAssertNotNil(p.compare)
        let said = ([p.basis].compactMap { $0 } + p.limits.map(\.filled)).joined(separator: " | ")
        XCTAssertFalse(said.contains("The one week") || said.contains("1 weeks"), said)
        XCTAssertTrue(p.basis?.contains("· 1 week ·") == true, p.basis ?? "no basis")
        XCTAssertTrue(p.limits.contains { $0.filled.contains("in the 1 week.") || $0.filled.contains("of 1 week") }, said)
    }

    /// c6-2: every button that opens Compare plans says so.
    @MainActor
    func testEveryCompareButtonSaysComparePlans() throws {
        let table = try PlanCheckTestTable.load()
        var seen = 0
        for picture in PlanCheckPreviews.pictures {
            guard let p = try PlanCheckPreviews.state(picture, table: table)?.viewModel.panel else { continue }
            if case .shown(let s) = p.advice, s.opens == .comparison {
                XCTAssertEqual(s.button, "Compare plans", picture)
                seen += 1
            }
            XCTAssertNotEqual(p.comparison?.title, "Compare options", picture)
        }
        XCTAssertGreaterThan(seen, 0)
    }

    /// c6-2: the key shows ≥ once, as its sample, and words it without repeating the sign.
    func testTheAtLeastKeyShowsTheSignOnce() throws {
        let key = try fixture("codex-over-allowance").panel.legend.first { $0.kind == .atLeast }
        XCTAssertEqual(key?.text, "At least: includes use before and after a reset.")
    }

    /// c6-2: a week with no figure inside the weeks shown is labelled; the oldest ones share the
    /// caption instead.
    @MainActor
    func testAMissingWeekIsLabelled() throws {
        let weekly = try row(fixture("claude-max-model").panel, "Weekly")
        XCTAssertTrue(weekly.bars.prefix(weekly.leadingGaps).allSatisfy { $0.short.isEmpty }, "the caption says it")
        let table = try PlanCheckTestTable.load()
        let interior = try PlanCheckPreviews.pictures.flatMap { picture -> [PlanCheckPanel.Bar] in
            guard let p = try PlanCheckPreviews.state(picture, table: table)?.viewModel.panel else { return [] }
            return p.limits.flatMap { r in r.bars.dropFirst(r.leadingGaps).filter { $0.percent == nil } }
        }
        XCTAssertFalse(interior.isEmpty, "some picture has a gap between weeks with readings")
        XCTAssertTrue(interior.allSatisfy { $0.short == "No data" }, "\(interior.map(\.short))")
    }

    // MARK: Step 4. The question

    func testTheQuestionSaysItIsOptionalAndWhereItIsKept() throws {
        let q = try fixture("company-paid").panel.question
        XCTAssertEqual(q.prompt, "How often did limits change or delay your work?")
        XCTAssertEqual(q.span, "In the last 30 days · Optional")
        XCTAssertEqual(q.saved, "Saved on this Mac")
        XCTAssertEqual(q.clearHint, "Select again to clear")
        XCTAssertEqual(q.footnote, "Your answers stay on this Mac.")
        XCTAssertEqual(q.options.map(\.label), ["Never", "Once", "A few times", "Often", "Not sure"])
    }

    // MARK: Steps 5 and 6. Limits and weeks

    func testRowsAreLimitsWithTheDecidingOneFirst() throws {
        let claude = try fixture("claude-max-model").panel
        XCTAssertEqual(claude.limits.map(\.name), ["Fable weekly", "5-hour", "Weekly"], "the deciding limit first")
        XCTAssertEqual(claude.limits.map(\.title), ["Fable weekly limit", "5-hour limit", "Weekly limit"])
        let monthly = try fixture("monthly-company").panel
        if let row = monthly.limits.first(where: { $0.limit.isMonthly }) {
            XCTAssertEqual(row.title, "Monthly limit · weekly peaks")
        }
        let quiet = try row(fixture("company-paid").panel, "5-hour")
        XCTAssertEqual(quiet.busiest, "Highest single reading · 5% · week ending \(quiet.bars.last!.label)")
        XCTAssertEqual(claude.datesCaption, "Week ending")
    }

    func testLeadingGapsShareOneCaption() throws {
        let weekly = try row(fixture("claude-max-model").panel, "Weekly")
        XCTAssertEqual(weekly.leadingGaps, 6)
        XCTAssertEqual(weekly.gapCaption, "Before Kvotar’s first reading", "the record says these weeks came before it")
        let two = try row(fixture("codex-two-weeks").panel, "Weekly")
        XCTAssertEqual(two.leadingGaps, 0)
        XCTAssertNil(two.gapCaption)
    }

    func testTheKeyNamesOnlySymbolsInUse() throws {
        let claude = try fixture("claude-max-model").panel
        XCTAssertEqual(claude.legend.map(\.kind), [.earlier, .ranOut])
        XCTAssertEqual(claude.legend.map(\.text), ["Earlier reading", "Counted run-out"])
        XCTAssertEqual(try fixture("company-paid").panel.legend.map(\.kind), [.ranOut])
        let across = try fixture("ran-out-once").panel.legend
        XCTAssertTrue(across.contains(.init(kind: .atLeast, text: "At least: includes use before and after a reset.")),
                      "\(across)")
        XCTAssertEqual(claude.selectHint, "Select a week for details")
        XCTAssertNil(try fixture("nothing-read").panel.selectHint, "no week to open")
    }

    func testTheDaysStripHasOneCaption() throws {
        guard case .days(let days)? = try fixture("five-hour-you-pay").panel.chart else { return XCTFail("no strip") }
        XCTAssertEqual(days.caption, "Raised marks show days when a block began")
    }

    // MARK: Ruling 25. The overview's facts of one account

    func testACardsFacts() throws {
        let max = try fixture("claude-max-model").panel
        XCTAssertEqual(max.review, "Review Claude ›")
        XCTAssertEqual(max.latest.map(\.title), ["Fable weekly limit", "5-hour limit", "Weekly limit"],
                       "every limit read this week, models included, in the rows' order")
        for l in max.latest {
            XCTAssertEqual(l.value, "\(Int(l.percent.rounded(.down)))%")
            XCTAssertEqual(l.spoken, "\(l.title), latest reading \(l.value).")
        }
        XCTAssertEqual(max.monthly?.currency, "USD")
        XCTAssertEqual(max.monthly?.entered, false)
        XCTAssertNil(try fixture("company-paid").panel.monthly, "a company pays: no price of the developer's")
        let own = try fixture("compare-own-price").panel.monthly
        XCTAssertEqual(own, .init(amount: 18, currency: "USD", entered: true))
        XCTAssertEqual(try fixture("codex-two-weeks").panel.review, "Review Codex ›")
    }

    // MARK: Step 11. Quiet states and the window's help

    func testQuietStatesSayWhatIsHappening() {
        XCTAssertEqual(PlanCheckDisplay.loading(.codex), "Reading Codex history…")
        XCTAssertEqual(PlanCheckDisplay.loading(.claude), "Reading Claude history…")
        XCTAssertEqual(PlanCheckDisplay.noReadings(.codex), "No Codex limit readings yet")
        XCTAssertEqual(PlanCheckDisplay.noReadingsNote, "Kvotar needs a limit reading for this account to compare usage.")
        let nine = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: PlanCheckFixtures.base)!
        XCTAssertEqual(PlanCheckDisplay.pastResult(nine), "Past result · Last updated at \(Fmt.clock(nine))")
        // c6-2: the help sits on the popover's Plan check entry, so it names no "here".
        XCTAssertEqual(PlanCheckDisplay.windowHelp, "Opens Plan Check in a separate window. Choose it again to bring the window forward.")
    }
}
