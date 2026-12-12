import XCTest
import KvotarCore
@testable import KvotarUI

/// The usage breakdown's product view, view switch and no-split lines through the real
/// `DisplayFormatter.claude` / `.codex` (docs/spec/usage-breakdown.md, "Two views", "By product",
/// "When there is no split", "Hover cards"). Every product name and figure is invented.
final class DisplayFormatterProductViewTests: XCTestCase {

    /// Thu 12 Nov 2026, 9:00 am in the fixture zone.
    private let now = Date(timeIntervalSince1970: 1_794_470_400)
    /// Tue 10 Nov 2026, 2:03 am.
    private let tuesday = Date(timeIntervalSince1970: 1_794_272_580)
    /// Wed 11 Nov 2026, 1:58 pm.
    private let wednesday = Date(timeIntervalSince1970: 1_794_401_880)

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    // MARK: Fixtures

    private func snapshot(_ tool: Tool = .claude) -> QuotaSnapshot {
        QuotaSnapshot(tool: tool, primaryUsedPct: 20,
                      primaryResetsAt: now.addingTimeInterval(2 * 3600),
                      primaryWindowSeconds: 18_000, secondaryUsedPct: 46,
                      secondaryResetsAt: now.addingTimeInterval(3 * 86_400),
                      rateLimitReached: false, extraUsage: .disabled, planType: "pro")
    }

    private func row(_ name: String?, key: String? = nil, limit: Double?,
                     share: Double? = nil) -> WeeklySplit.Row {
        WeeklySplit.Row(key: key, displayName: name, percentOfLimit: limit,
                        percentOfUsage: share)!
    }

    private func live(_ rows: [WeeklySplit.Row], weekly: Double? = 46,
                      asOf: Date? = nil) -> ProductSplit {
        .live(.init(rows: rows, weeklyUsedPct: weekly, polledAt: now.addingTimeInterval(-10),
                    asOf: asOf ?? now.addingTimeInterval(-120)))
    }

    private func saved(_ rows: [WeeklySplit.Row], weekly: Double? = 46, asOf: Date?,
                       closed: Bool, meter: Double? = nil, meterAt: Date? = nil) -> ProductSplit {
        .saved(.init(split: .init(rows: rows, windowStartedAt: nil, asOf: asOf,
                                  readAt: now.addingTimeInterval(-3000), weeklyUsedPct: weekly),
                     closed: closed, lastMeterPct: meter, lastMeterAt: meterAt))
    }

    private func reports(_ products: [LocalReportPeriod: ProductSplit]) -> PeriodReports {
        let evidence = ProductEvidence(account: nil, window: .none, recorded: false)
        return PeriodReports(entries: [:], reading: ReadingSpans(
            reading: 1, spans: [:], validUntil: nil,
            products: products.mapValues { ProductResult(split: $0, evidence: evidence) }))
    }

    private func section(_ split: ProductSplit?, period: LocalReportPeriod = .thisWeek,
                         tool: Tool = .claude, view: LocalActivitySection.View? = nil,
                         enabled: Bool = true) -> LocalActivitySection {
        let r = split.map { reports([period: $0]) } ?? .empty
        switch tool {
        case .claude:
            return DisplayFormatter.claude(state: .healthy, snapshot: snapshot(.claude),
                                           forecast: nil, period: period, periodReports: r,
                                           view: view, productsEnabled: enabled,
                                           now: now).localActivity!
        case .codex:
            return DisplayFormatter.codex(state: .healthy, snapshot: snapshot(.codex),
                                          forecast: nil, period: period, periodReports: r,
                                          view: view, productsEnabled: enabled,
                                          now: now).localActivity!
        }
    }

    private func rows(_ s: LocalActivitySection) -> [LocalActivitySection.ProductRow] {
        s.productView?.rows ?? []
    }

    // MARK: Done when

    /// `0%`, `<1%` and `— not reported` each come from their own input.
    func testThreeRowValuesComeFromThreeInputs() {
        let s = section(live([row("Chats", limit: 0, share: 0), row("Design", limit: 0, share: 2),
                              row("Other", limit: nil, share: 5)]))
        XCTAssertEqual(rows(s).map(\.value), ["0%", "<1%", "— not reported"])
        XCTAssertEqual(rows(s).map(\.explanation), [nil, .productLessThanOne, .productNotReported])
    }

    /// The `<1%` card gives both figures, from the row: two renders with different names and
    /// shares, so literal example copy fails.
    func testAClaudeLessThanOneRowCardGivesBothFigures() {
        let a = rows(section(live([row("Chats", limit: 0, share: 2)])))[0]
        XCTAssertEqual(a.card, "**Chats.** Anthropic reported 0% of the weekly limit and 2% of this week's usage.")
        let b = rows(section(live([row("Sketchbook", limit: 0, share: 7.6)])))[0]
        XCTAssertEqual(b.card, "**Sketchbook.** Anthropic reported 0% of the weekly limit and 8% of this week's usage.")
        let tiny = rows(section(live([row("Notes", limit: 0, share: 0.2)])))[0]
        XCTAssertEqual(tiny.card, "**Notes.** Anthropic reported 0% of the weekly limit and <1% of this week's usage.")
    }

    /// Rows that round below the total still show the provider's total, never a sum.
    func testTheTotalIsTheProvidersNotASum() {
        let s = section(live([row("A", limit: 10.4), row("B", limit: 10.4), row("C", limit: 10.4)],
                             weekly: 34))
        XCTAssertEqual(rows(s).map(\.value), ["10%", "10%", "10%"])
        XCTAssertEqual(s.productView?.totalLeft, "34% used")
        XCTAssertEqual(s.productView?.totalRight, "of the weekly limit")
        let fractions = s.productView?.segments.map(\.fraction) ?? []
        XCTAssertEqual(fractions.count, 3)
        for f in fractions { XCTAssertEqual(f, 0.104, accuracy: 1e-9) }
        XCTAssertEqual(s.productView?.segments.map(\.palette), [0, 1, 2])
    }

    /// An unknown product keeps its name and its place; a key-only row shows its key.
    func testAnUnknownProductKeepsItsNameAndPlace() {
        let s = section(live([row("Claude Code", key: "claude_code", limit: 30),
                              row("Aardvark Studio", key: "zz_new", limit: 5),
                              row(nil, key: "mystery_key", limit: 3),
                              row("Chats", key: "chats", limit: 8)]))
        XCTAssertEqual(rows(s).map(\.name), ["Claude Code", "Aardvark Studio", "mystery_key", "Chats"])
        XCTAssertEqual(rows(s).map(\.palette), [0, 1, 2, 3])
        XCTAssertEqual(rows(s).map(\.site),
                       ["product row 1", "product row 2", "product row 3", "product row 4"])
    }

    /// No product card carries the "left · used" bridge line.
    func testNoProductCardCarriesTheBridgeLine() {
        let s = section(live([row("Claude Code", key: "claude_code", limit: 30),
                              row("Chats", limit: 0, share: 2), row("Other", limit: nil)]))
        let cards = rows(s).compactMap(\.card) + [s.productView?.totalCard].compactMap { $0 }
        XCTAssertEqual(Set(rows(s).compactMap(\.explanation)),
                       [.productAgent, .productLessThanOne, .productNotReported])
        XCTAssertEqual(cards.count, 4)
        for card in cards {
            XCTAssertFalse(card.contains("left ·"), card)
            XCTAssertFalse(card.contains("[") , card)
        }
        // The content each target is handed, the bridge slot included, as the view passes it.
        let delivered = rows(s).compactMap(\.cardContent) + [s.productView?.totalCardContent].compactMap { $0 }
        XCTAssertEqual(delivered.count, 4)
        for content in delivered { XCTAssertNil(content.bridge, content.body) }
        XCTAssertEqual(delivered.map(\.body), cards)
    }

    /// A name the provider sent with Markdown punctuation shows exactly as sent, in the row
    /// and in the card as the card draws it; the template's own emphasis still renders.
    func testAProviderNameIsLiteralTextInItsCard() {
        // Character references, a digit-led email autolink, a URL autolink, an inline link,
        // emphasis, code, strikethrough, a backslash escape and an HTML tag: none is parsed.
        let names = ["Studio &amp; Co", "Studio <1@a.test>", "Studio &#65; &copy;",
                     "Studio *Beta* [x] _y_ `z` <https://e.x> ~w~", "[Link](https://e.x)",
                     "a\\*b\\_c", "~~Old~~ **Bold**", "<b>Tag</b>", "  two  spaces  "]
        for name in names {
            let s = section(live([row(name, limit: nil), row(name, limit: 0, share: 3)]))
            XCTAssertEqual(rows(s)[0].name, name)
            for index in [0, 1] {
                let content = try! XCTUnwrap(rows(s)[index].cardContent, name)
                let drawn = try! XCTUnwrap(content.bodyText).rendered()
                let characters = String(drawn.characters)
                XCTAssertTrue(characters.hasPrefix(name + "."), "\(name) → \(characters)")
                // Exactly the plain card with only the template's own `**…**` taken away.
                let card = try! XCTUnwrap(rows(s)[index].card)
                XCTAssertEqual(characters, name + "." + card.dropFirst(("**" + name + ".**").count))
                // The name takes the style of the place it fills: the card's bold lead.
                let nameRange = try! XCTUnwrap(drawn.range(of: name), name)
                for run in drawn[nameRange].runs {
                    XCTAssertEqual(run.inlinePresentationIntent, .stronglyEmphasized, name)
                    XCTAssertNil(run.link, name)
                }
                XCTAssertEqual(rows(s)[index].card?.hasPrefix("**" + name + ".**"), true)
            }
        }
        let line = ExplanationRegistry.liveLine(.verdictDetail, variant: .monthlyOnPace, tool: .claude,
                                                values: ["pace": "$4.00", "limit": "120 *C_F*"],
                                                missing: .noBurn)
        let drawn = String(ExplanationCardView.rendered(try! XCTUnwrap(line.text)).characters)
        XCTAssertTrue(drawn.contains("120 *C_F*"), drawn)
    }

    /// A name that spells a fill token is still just the name. One equal to the first token
    /// (E-30) returns at once instead of replacing itself forever; one that ends with the next
    /// token (E-29, beside a 12% share) keeps its own text and leaves the share where it is. Both
    /// in the plain card and in the card as drawn, styling kept.
    func testANameThatSpellsAFillTokenIsJustTheName() {
        let selfToken = "\u{E000}0\u{E001}"
        let nextToken = "Atlas\u{E000}1\u{E001}"
        let done = expectation(description: "the cards are filled and drawn")
        var results: [(name: String, card: String?, drawn: AttributedString?)] = []
        DispatchQueue.global().async {
            var out: [(String, String?, AttributedString?)] = []
            for (name, split) in [(selfToken, [self.row(selfToken, limit: nil)]),
                                  (nextToken, [self.row(nextToken, limit: 0, share: 12)])] {
                let row = self.rows(self.section(self.live(split)))[0]
                out.append((name, row.card, row.cardContent?.bodyText?.rendered()))
            }
            results = out
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(results.count, 2, "filling or drawing did not return")
        guard results.count == 2 else { return }
        // The same cards for an ordinary name, to compare the rest of each card with.
        let plainNotReported = try! XCTUnwrap(rows(section(live([row("Plain", limit: nil)])))[0].card)
        let plainShare = try! XCTUnwrap(rows(section(live([row("Plain", limit: 0, share: 12)])))[0].card)
        for (result, plain) in zip(results, [plainNotReported, plainShare]) {
            let tail = plain.dropFirst("**Plain.**".count)
            XCTAssertEqual(result.card, "**" + result.name + ".**" + tail)
            let drawn = try! XCTUnwrap(result.drawn)
            XCTAssertEqual(String(drawn.characters), result.name + "." + tail)
            let nameRange = try! XCTUnwrap(drawn.range(of: result.name))
            for run in drawn[nameRange].runs {
                XCTAssertEqual(run.inlinePresentationIntent, .stronglyEmphasized)
            }
        }
        XCTAssertTrue(results[1].card?.contains("12%") == true, "the share stays in its place")
    }

    /// A saved split is labelled with its own report time, never the time Kvotar read it.
    func testASavedSplitIsLabelledWithItsReportTime() {
        let s = section(saved([row("Claude Code", key: "claude_code", limit: 31)], weekly: 46,
                              asOf: tuesday, closed: false))
        XCTAssertEqual(s.productView?.totalLeft, "46% used · split as of Tue 10 Nov, 2:03 am")
        XCTAssertNil(s.productView?.totalRight)
        XCTAssertEqual(s.productView?.totalCard,
                       "**46% used.** Anthropic's split as of Tue 10 Nov, 2:03 am. Rows are rounded, so they may not add up to the total.")
    }

    /// The closed week's card with its meter sentence, and without it when no last reading is
    /// known. The split's percent and the meter's differ, and so do the three times.
    func testTheClosedWeekCardWithAndWithoutItsMeterSentence() {
        let rows = [row("Claude Code", key: "claude_code", limit: 31)]
        let with = section(saved(rows, weekly: 46, asOf: tuesday, closed: true, meter: 48,
                                 meterAt: wednesday), period: .lastWeek)
        XCTAssertEqual(with.productView?.totalCard,
                       "**46% used.** Anthropic's split as of Tue 10 Nov, 2:03 am. Last meter reading before the week closed: 48% at 1:58 pm on Wed 11 Nov. Rows are rounded, so they may not add up to the total.")
        let without = section(saved(rows, weekly: 46, asOf: tuesday, closed: true),
                              period: .lastWeek)
        XCTAssertEqual(without.productView?.totalCard,
                       "**46% used.** Anthropic's split as of Tue 10 Nov, 2:03 am. Rows are rounded, so they may not add up to the total.")
    }

    // MARK: Rules

    /// A saved split with no provider time reads "saved split" and its card has no as-of line.
    func testASavedSplitWithNoTimeSaysSavedSplit() {
        let s = section(saved([row("Chats", limit: 5)], weekly: 46, asOf: nil, closed: false))
        XCTAssertEqual(s.productView?.totalLeft, "46% used · saved split")
        XCTAssertEqual(s.productView?.totalCard,
                       "**46% used.** Rows are rounded, so they may not add up to the total.")
    }

    /// The live card's age is spelled out and counted from Anthropic's `as_of`, not the poll.
    func testTheLiveCardAgeIsSpelledOutFromAnthropicsTime() {
        func card(_ asOf: Date?) -> String? {
            let split = ProductSplit.live(.init(rows: [row("Chats", limit: 5)], weeklyUsedPct: 46,
                                                polledAt: now.addingTimeInterval(-10), asOf: asOf))
            return section(split).productView?.totalCard
        }
        XCTAssertEqual(card(now.addingTimeInterval(-120)),
                       "**46% used.** How much of the weekly limit this account has used. Reported by Anthropic 2 minutes ago. Rows are rounded, so they may not add up.")
        XCTAssertEqual(card(now.addingTimeInterval(-60))?.contains("Reported by Anthropic 1 minute ago."), true)
        XCTAssertEqual(card(now.addingTimeInterval(-3 * 3600))?.contains("Reported by Anthropic 3 hours ago."), true)
        XCTAssertEqual(card(nil),
                       "**46% used.** How much of the weekly limit this account has used. Rows are rounded, so they may not add up.")
    }

    /// One clock style per screen: the product view's times read like the header's
    /// (`Fmt.clock`, `1:58 pm`), so a 24-hour setting on the Mac does not change these strings.
    /// The strings take no locale input; the run's own setting, whatever it is, must not show.
    func testTheSavedTimeUsesThePopoversClockWhateverTheMacsSetting() {
        let s = section(saved([row("Chats", limit: 5)], weekly: 46, asOf: wednesday, closed: true,
                              meter: 48, meterAt: wednesday), period: .lastWeek)
        XCTAssertEqual(s.productView?.totalLeft, "46% used · split as of Wed 11 Nov, 1:58 pm")
        XCTAssertEqual(s.productView?.totalCard?.contains("48% at 1:58 pm on Wed 11 Nov."), true)
        XCTAssertEqual(Fmt.clock(wednesday), "1:58 pm", "the header's clock, the same style")
        XCTAssertFalse((s.productView?.totalLeft ?? "").contains("13:58"))
        XCTAssertFalse((s.productView?.totalCard ?? "").contains("13:58"))
    }

    /// A `Claude Code` row opens the card of the value on screen.
    func testAClaudeCodeRowOpensTheCardOfItsValue() {
        func only(_ r: WeeklySplit.Row) -> LocalActivitySection.ProductRow {
            rows(section(live([r])))[0]
        }
        let ordinary = only(row("Claude Code", key: "claude_code", limit: 30))
        XCTAssertEqual(ordinary.explanation, .productAgent)
        XCTAssertEqual(ordinary.card, "**Claude Code.** Reported by Anthropic. Includes Claude Code on every computer signed in to this account.")
        let zero = only(row("Claude Code", key: "claude_code", limit: 0, share: 2))
        XCTAssertEqual(zero.explanation, .productLessThanOne)
        XCTAssertEqual(zero.card, "**Claude Code.** Anthropic reported 0% of the weekly limit and 2% of this week's usage.")
        let missing = only(row("Claude Code", key: "claude_code", limit: nil))
        XCTAssertEqual(missing.explanation, .productNotReported)
        XCTAssertEqual(missing.card, "**Claude Code.** Anthropic sent no figure for this product.")
        // An ordinary row that is not a coding agent is inert.
        XCTAssertNil(only(row("Chats", limit: 12)).explanation)
    }

    /// A fractional figure that rounds to zero reads `<1%` without the `<1%` card, and a
    /// `Claude Code` row showing that `<1%` is inert: it is not an ordinary value, so not the
    /// "every computer" card either. A literal zero beside a usage share keeps its E-29 card.
    func testAFractionalLimitFigureNeverOpensTheLessThanOneCard() {
        let s = section(live([row("Chats", limit: 0.3), row("Design", limit: 10.4),
                              row("Claude Code", key: "claude_code", limit: 0.3, share: 4)]))
        XCTAssertEqual(rows(s).map(\.value), ["<1%", "10%", "<1%"])
        XCTAssertNil(rows(s)[0].explanation)
        XCTAssertNil(rows(s)[2].explanation)
        XCTAssertNil(rows(s)[2].card)
        let zero = section(live([row("Claude Code", key: "claude_code", limit: 0, share: 4)]))
        XCTAssertEqual(rows(zero)[0].value, "<1%")
        XCTAssertEqual(rows(zero)[0].explanation, .productLessThanOne)
        XCTAssertEqual(rows(zero)[0].card?.contains("4%"), true)
    }

    /// Unusable figures never trap and never read "not reported"; the bar stays inside itself.
    func testUnusableFiguresNeverTrapAndNeverReadNotReported() {
        for split in [live([row("Huge", limit: 1e30), row("Big", limit: 1001),
                            row("Neg", limit: -3), row("NaN", limit: .nan),
                            row("Inf", limit: .infinity)], weekly: .infinity),
                      saved([row("Huge", limit: 1e30), row("Big", limit: 1001),
                             row("Neg", limit: -3), row("NaN", limit: .nan),
                             row("Inf", limit: .infinity)], weekly: -1, asOf: tuesday,
                            closed: false)] {
            let s = section(split)
            XCTAssertEqual(rows(s).map(\.value),
                           ["1000000000000000019884624838656%", "1001%", "—", "—", "—"])
            XCTAssertEqual(rows(s).map(\.explanation), [nil, nil, nil, nil, nil])
            XCTAssertNil(s.productView?.totalLeft, "an unusable total is no total")
            XCTAssertNil(s.productView?.totalCard)
            let fractions = s.productView?.segments.map(\.fraction) ?? []
            XCTAssertEqual(fractions, [1.0], "the bar is clamped and drawn only for usable figures")
        }
    }

    /// Rows with no weekly percent keep the rows, the bar and the switch, with no total.
    func testRowsWithNoWeeklyMeterKeepTheRowsAndTheSwitch() {
        let s = section(live([row("Chats", limit: 5)], weekly: nil))
        XCTAssertEqual(s.viewSwitch, .product)
        XCTAssertNil(s.productView?.totalLeft)
        XCTAssertNil(s.productView?.totalCard)
        XCTAssertEqual(s.visibleRows(projectsExpanded: false).filter {
            if case .productTotal = $0 { return true } else { return false }
        }.count, 0)
        XCTAssertEqual(rows(s).count, 1)
        XCTAssertEqual(s.productView?.segments.count, 1)
    }

    // MARK: The view, the switch and the lines

    /// The product view replaces the project view whole; the picked view wins.
    func testAWeekWithASplitOpensOnProductsAndThePickWins() {
        let split = live([row("Chats", limit: 5)])
        let products = section(split)
        XCTAssertEqual(products.view, .product)
        XCTAssertEqual(products.viewSwitch, .product)
        XCTAssertEqual(products.byProjectCard, ExplanationRegistry.card(.byProject, tool: .claude))
        let visible = products.visibleRows(projectsExpanded: false)
        XCTAssertTrue(visible.contains(.viewSwitch))
        XCTAssertTrue(visible.contains(.productBar))
        XCTAssertFalse(visible.contains { if case .status = $0 { return true } else { return false } })
        let projects = section(split, view: .project)
        XCTAssertEqual(projects.view, .project)
        XCTAssertEqual(projects.viewSwitch, .project)
        XCTAssertFalse(projects.visibleRows(projectsExpanded: false).contains(.productBar))
    }

    /// The three no-split lines, each on its own tab and week; no switch. Codex's `This week`
    /// has no line at all: projects only, no switch.
    func testAKnownWeekWithNoSplitSaysSo() {
        XCTAssertEqual(section(ProductSplit.none).noSplitLine,
                       "No product breakdown available for this week.")
        XCTAssertEqual(section(ProductSplit.none, period: .lastWeek).noSplitLine,
                       "No saved breakdown for last week.")
        let codexThisWeek = section(ProductSplit.none, tool: .codex)
        XCTAssertNil(codexThisWeek.noSplitLine, "Codex's current week has no product line")
        XCTAssertNil(codexThisWeek.viewSwitch)
        XCTAssertFalse(codexThisWeek.visibleRows(projectsExpanded: false).contains {
            if case .noSplit = $0 { return true } else { return false }
        })
        XCTAssertEqual(section(ProductSplit.none, period: .lastWeek, tool: .codex).noSplitLine,
                       "No breakdown for last week.")
        let s = section(ProductSplit.none)
        XCTAssertNil(s.viewSwitch)
        XCTAssertTrue(s.visibleRows(projectsExpanded: false)
            .contains(.noSplit("No product breakdown available for this week.")))
    }

    /// An assumed week, a failed or ambiguous lookup and unknown spans draw the project view
    /// exactly as before: no line, no switch.
    func testAnAssumedOrUnresolvedWeekIsTheProjectView() {
        let plain = section(nil)
        for split in [ProductSplit.assumedWeek, .unavailable(.readFailed),
                      .unavailable(.ambiguousReset), .unavailable(.unknownBounds)] {
            let s = section(split, period: .lastWeek)
            XCTAssertNil(s.viewSwitch, "\(split)")
            XCTAssertNil(s.noSplitLine, "\(split)")
            XCTAssertNil(s.productView, "\(split)")
        }
        XCTAssertNil(plain.viewSwitch)
        XCTAssertNil(plain.noSplitLine)
    }

    /// With the setting off: no switch, no product view, no line, on either tab.
    func testTheSettingOffDrawsTheProjectViewOnly() {
        let off = section(live([row("Chats", limit: 5)]), enabled: false)
        XCTAssertEqual(off.view, .project)
        XCTAssertNil(off.viewSwitch)
        XCTAssertNil(off.productView)
        XCTAssertNil(section(ProductSplit.none, tool: .codex, enabled: false).noSplitLine)
    }

    /// Expired spans draw no product view.
    func testExpiredSpansDrawNoProductView() {
        let evidence = ProductEvidence(account: nil, window: .none, recorded: false)
        let r = PeriodReports(entries: [:], reading: ReadingSpans(
            reading: 1, spans: [:], validUntil: now.addingTimeInterval(-1),
            products: [.thisWeek: ProductResult(split: live([row("Chats", limit: 5)]),
                                                evidence: evidence)]))
        let s = DisplayFormatter.claude(state: .healthy, snapshot: snapshot(), forecast: nil,
                                        period: .thisWeek, periodReports: r,
                                        now: now).localActivity!
        XCTAssertNil(s.viewSwitch)
        XCTAssertNil(s.productView)
    }

    /// The share-only reply shape reads `— not reported` on every row, with the total kept.
    func testTheShareOnlyShapeReadsNotReportedWithTheTotal() {
        let s = section(live([row("Claude Code", key: "claude_code", limit: nil, share: 74),
                              row("Chats", limit: nil, share: 26)]))
        XCTAssertEqual(rows(s).map(\.value), ["— not reported", "— not reported"])
        XCTAssertEqual(s.productView?.totalLeft, "46% used")
        XCTAssertEqual(s.productView?.segments, [])
    }

    // MARK: Codex's finished week (step F)

    /// Wed 11 Nov 2026, 1:58 pm: OpenAI's end, deliberately not midnight.
    private var weekEnd: Date { wednesday }

    private func codexWeek(_ rows: [CodexWeekReport.Row], used: Double? = 2_212.4,
                           dataAsOf: Date? = nil, approximate: Bool? = true,
                           endsAt: Date? = nil) -> ProductSplit {
        let end = endsAt ?? weekEnd
        return .codexWeek(.init(report: CodexWeekReport(
            periodId: "period-synthetic-1", plan: "plus",
            startsAt: end.addingTimeInterval(-604_800), endsAt: end, windowSeconds: 604_800,
            usedBasisPoints: used, hasSurfaceGroup: true, rows: rows,
            accountingComplete: true,
            dataAsOf: dataAsOf ?? now.addingTimeInterval(-3_600 * 5),
            approximate: approximate, coverageComplete: true, readAt: now)))
    }

    private var codexRows: [CodexWeekReport.Row] {
        [.init(key: "cli", basisPoints: 1_530.6), .init(key: "work_web", basisPoints: 681.8),
         .init(key: "desktop_app", basisPoints: 40), .init(key: "exec", basisPoints: nil),
         .init(key: "surface_new_9", basisPoints: 120), .init(key: "work_mobile", basisPoints: 0)]
    }

    /// Codex's `Last week` with a matched report: the switch, products first, the spec's names
    /// (any other key as sent), basis points over 100 by step E's row rules, and the total
    /// `22% used` · `week ending 11 Nov` from OpenAI's own end, date only.
    func testCodexLastWeekShowsOpenAIsWeekByProduct() throws {
        let s = section(codexWeek(codexRows), period: .lastWeek, tool: .codex)
        XCTAssertEqual(s.view, .product)
        XCTAssertEqual(s.viewSwitch, .product)
        XCTAssertNil(s.noSplitLine)
        let view = try XCTUnwrap(s.productView)
        XCTAssertEqual(view.totalLeft, "22% used")
        XCTAssertEqual(view.totalRight, "week ending 11 Nov")
        XCTAssertEqual(view.rows.map(\.name),
                       ["Codex CLI", "Work web", "Codex desktop", "Codex exec", "surface_new_9",
                        "Work mobile"])
        XCTAssertEqual(view.rows.map(\.value), ["15%", "7%", "<1%", "— not reported", "1%", "0%"])
    }

    /// Codex's `This week` never draws a product view, whatever reaches it, and the other tab's
    /// split never draws on Codex.
    func testCodexThisWeekIsProjectsOnly() {
        let s = section(codexWeek(codexRows), period: .thisWeek, tool: .codex)
        XCTAssertNil(s.viewSwitch)
        XCTAssertNil(s.productView)
        XCTAssertNil(s.noSplitLine)
        XCTAssertNil(section(live([row("Chats", limit: 5)]), period: .lastWeek, tool: .codex).productView)
        XCTAssertNil(section(codexWeek(codexRows), period: .lastWeek, tool: .claude).productView)
        // Unbound or restored: no line, no switch.
        let unbound = section(.unavailable(.notBound), period: .lastWeek, tool: .codex)
        XCTAssertNil(unbound.viewSwitch)
        XCTAssertNil(unbound.noSplitLine)
        XCTAssertNil(section(.unavailable(.ambiguousReport), period: .lastWeek, tool: .codex).noSplitLine)
    }

    /// The total's card, filled from OpenAI's figures and dates (date only), its two optional
    /// parts dropped when OpenAI sent no data time or did not call the numbers approximate.
    func testTheCodexTotalCardDropsWhatOpenAIDidNotSend() {
        func card(_ split: ProductSplit) -> String? {
            section(split, period: .lastWeek, tool: .codex).productView?.totalCardText?.text
        }
        let thursdayMorning = now.addingTimeInterval(-3_600 * 5)
        XCTAssertEqual(card(codexWeek(codexRows, dataAsOf: thursdayMorning)),
                       "**22% used.** OpenAI's numbers for the week ending 11 Nov, with data up to 12 Nov. OpenAI calls them approximate. Rows are rounded, so they may not add up.")
        XCTAssertEqual(card(codexWeek(codexRows, dataAsOf: thursdayMorning, approximate: false)),
                       "**22% used.** OpenAI's numbers for the week ending 11 Nov, with data up to 12 Nov. Rows are rounded, so they may not add up.")
        XCTAssertEqual(card(codexWeek(codexRows, dataAsOf: thursdayMorning, approximate: nil)),
                       "**22% used.** OpenAI's numbers for the week ending 11 Nov, with data up to 12 Nov. Rows are rounded, so they may not add up.")
        let noData = section(.codexWeek(.init(report: CodexWeekReport(
            periodId: "p", plan: nil, startsAt: nil, endsAt: weekEnd, windowSeconds: 604_800,
            usedBasisPoints: 2_212.4, hasSurfaceGroup: true, rows: codexRows,
            accountingComplete: true, dataAsOf: nil, approximate: true, coverageComplete: nil,
            readAt: now))), period: .lastWeek, tool: .codex)
        XCTAssertEqual(noData.productView?.totalCardText?.text,
                       "**22% used.** OpenAI's numbers for the week ending 11 Nov. OpenAI calls them approximate. Rows are rounded, so they may not add up.")
        XCTAssertEqual(noData.productView?.totalVariant, .codexWeek)
    }

    /// Only Codex CLI, desktop and exec open the "every computer" card; a row with no figure
    /// gets the not-reported card whatever its key; other rows and `<1%` have none.
    func testCodexRowCards() {
        let rows = rows(section(codexWeek(codexRows + [.init(key: "cli_beta", basisPoints: 300)]),
                                period: .lastWeek, tool: .codex))
        XCTAssertEqual(rows[0].card, "**Codex CLI.** Reported by OpenAI. Includes Codex CLI on every computer signed in to this account.")
        XCTAssertNil(rows[1].explanation, "Work web has no card")
        XCTAssertNil(rows[2].explanation, "a <1% row has no card")
        XCTAssertEqual(rows[3].explanation, .productNotReported)
        XCTAssertEqual(rows[3].card, "**Codex exec.** OpenAI sent no figure for this product.")
        XCTAssertNil(rows[4].explanation)
        XCTAssertNil(rows[5].explanation)
        XCTAssertNil(rows[6].explanation, "a key that only starts like an agent's is not one")
        let agents = DisplayFormatter.productParts(
            tool: .codex, period: .lastWeek,
            products: codexWeek([.init(key: "desktop_app", basisPoints: 300),
                                 .init(key: "exec", basisPoints: 200)]),
            picked: nil, enabled: true, now: now).productView?.rows ?? []
        XCTAssertEqual(agents.map(\.explanation), [.productAgent, .productAgent])
    }

    /// No total figure: the resolver gives the line, never rows without a total; rendered,
    /// `Last week` shows `No breakdown for last week.` with no switch and no product view.
    func testACodexWeekWithNoTotalRendersTheLine() {
        let report = CodexWeekReport(
            periodId: "period-synthetic-1", plan: "plus", startsAt: nil, endsAt: now,
            windowSeconds: 604_800, usedBasisPoints: nil, hasSurfaceGroup: true, rows: codexRows,
            accountingComplete: true, dataAsOf: nil, approximate: true, coverageComplete: nil,
            readAt: now)
        let resolved = ProductSplit.codexLastWeek(.matched(report))
        XCTAssertEqual(resolved, ProductSplit.none)
        let s = section(resolved, period: .lastWeek, tool: .codex)
        XCTAssertEqual(s.noSplitLine, "No breakdown for last week.")
        XCTAssertNil(s.viewSwitch)
        XCTAssertNil(s.productView)
    }

    /// The setting off hides Codex's product view too.
    func testTheSettingOffHidesCodexsWeek() {
        let off = section(codexWeek(codexRows), period: .lastWeek, tool: .codex, enabled: false)
        XCTAssertNil(off.viewSwitch)
        XCTAssertNil(off.productView)
        XCTAssertEqual(off.view, .project)
    }

    /// The pick wins on Codex as on Claude.
    func testThePickWinsOnCodex() {
        let s = section(codexWeek(codexRows), period: .lastWeek, tool: .codex, view: .project)
        XCTAssertEqual(s.view, .project)
        XCTAssertEqual(s.viewSwitch, .project)
    }

    /// The matched Codex preview is a live model: a pick on the switch re-renders it, both ways.
    @MainActor
    func testTheCodexPreviewModelSwitchesOnAPick() {
        let model = ProductViewPreviewFixture.codexModel()
        XCTAssertEqual(model.codexState.localActivity?.view, .product)
        XCTAssertNotNil(model.codexState.localActivity?.productView)
        model.selectView(.project)
        XCTAssertEqual(model.codexState.localActivity?.view, .project)
        XCTAssertEqual(model.codexState.localActivity?.projects.map(\.name),
                       ["synthetic-app", "synthetic-site"])
        model.selectView(.product)
        XCTAssertEqual(model.codexState.localActivity?.view, .product)
    }
}
