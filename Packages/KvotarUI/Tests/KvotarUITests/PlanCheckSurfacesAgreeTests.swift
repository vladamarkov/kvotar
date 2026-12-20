import XCTest
import KvotarCore
@testable import KvotarUI

/// One fact, one answer on every surface. A few ordinary accounts are written through the real
/// poll writer into a store; History's report and the Plan check then read that store, and the
/// window, the popover line and the request are drawn from the Plan check's result. Weekly hits,
/// blocks, plan names and the dates each surface prints must agree. Every reading is invented.
final class PlanCheckSurfacesAgreeTests: XCTestCase {
    typealias F = PlanCheckFixtures
    typealias L = PlanCheckFixtures.L
    let day = F.day, hour = F.hour, minute = F.minute, end = F.end

    private var directory: URL!

    override func setUpWithError() throws {
        FixtureTimeZone.pin(self)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-surfaces-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = FixtureTimeZone.zone
        return calendar
    }

    /// An ordinary account: its readings, its plan word and who pays.
    private struct Account {
        let name: String
        let recorder: F.Recorder
        let word: String
        var state = PlanCheckState()
        let heading: String
        let line: String?
        var message: String? = nil
    }

    private func accounts() -> [Account] {
        var out: [Account] = []

        // Codex Plus: the weekly limit closed access in two of the last four weeks.
        let codexWeekly = F.Recorder(tool: .codex, account: F.codexKey)
        codexWeekly.history()
        codexWeekly.weeklyRunOut(before: F.deadline(week: 0))
        codexWeekly.weeklyRunOut(before: F.deadline(week: 2))
        out.append(Account(name: "codex weekly", recorder: codexWeekly, word: "plus",
                           heading: "Your weekly limit keeps running out.",
                           line: "Keep Plus for now"))

        // Codex Plus: the 5-hour limit closed access on four days.
        let codexFive = F.Recorder(tool: .codex, account: F.codexKey)
        codexFive.history()
        for d in [44.0, 50, 53, 56] { codexFive.fiveHourStop(at: d * day + 9 * hour, minutes: 58) }
        out.append(Account(name: "codex 5-hour", recorder: codexFive, word: "plus",
                           heading: "Your 5-hour limit keeps running out.",
                           line: "Keep Plus for now"))

        // Claude Pro: the weekly limit read 100 % once with usage credits on (not spent).
        let on = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 10, currency: "USD",
                            currencyExponent: 2)
        let claudeOnce = F.Recorder(tool: .claude, account: F.claudeKey)
        claudeOnce.history(plan: "pro", extra: on)
        let d = F.deadline(week: 1)
        var t = d - 30 * minute
        while t < d {
            claudeOnce.write(claudeOnce.claude(five: L(5, t + 5 * hour), weekly: L(100, d), credential: "pro",
                                               extra: on, at: t), at: t)
            t += 5 * minute
        }
        out.append(Account(name: "claude once on credits", recorder: claudeOnce, word: "pro",
                           heading: "Your weekly limit ran out once.", line: "Keep Pro for now"))

        // Claude Team, the company pays: the weekly limit closed access in two weeks.
        let team = F.Recorder(tool: .claude, account: F.claudeKey)
        team.history(plan: "team", organizationType: "claude_team")
        team.weeklyRunOut(before: F.deadline(week: 1), plan: "team", organizationType: "claude_team")
        team.weeklyRunOut(before: F.deadline(week: 3), plan: "team", organizationType: "claude_team")
        out.append(Account(name: "claude team", recorder: team, word: "team",
                           state: .init(payer: .init(.company, at: Int(F.base.timeIntervalSince1970 + end))),
                           heading: "Your weekly limit keeps running out.",
                           line: "Keep your plan for now",
                           message: """
                               Hi,

                               My Claude weekly limit ran out in 2 of the last 4 completed weeks, most recently on Mar 8. \
                               Could you check which Claude seat I have, and whether a larger one is available?

                               Thanks!

                               From Kvotar, the app that tracks my limits:
                               Week to Mar 8: reached 100% on Mar 8; access was closed
                               Week to Feb 22: reached 100% on Feb 22; access was closed
                               """))

        // Claude Pro: 98 % two minutes before a weekly reset, then 100 % with that old reset 30
        // seconds after it, as a poll at the boundary can read; then the new week at 2 %.
        let stale = F.Recorder(tool: .claude, account: F.claudeKey)
        let b = F.deadline(week: 1)
        stale.history(plan: "pro", skip: { t in t > b - 5 * self.minute && t < b + self.hour })
        stale.write(stale.claude(five: L(5, b + 5 * hour), weekly: L(98, b), at: b - 2 * minute), at: b - 2 * minute)
        stale.write(stale.claude(five: L(5, b + 5 * hour), weekly: L(100, b), at: b + 30), at: b + 30)
        stale.write(stale.claude(five: L(5, b + 5 * hour), weekly: L(2, b + 7 * day), at: b + 10 * minute),
                    at: b + 10 * minute)
        out.append(Account(name: "claude past its reset", recorder: stale, word: "pro",
                           heading: "This plan fits.", line: "Keep Pro"))

        // Claude Pro, still blocked: the weekly limit at 100 % for the last two hours, no
        // credits, its reset three days away.
        let blocked = F.Recorder(tool: .claude, account: F.claudeKey)
        blocked.history(to: end - 3 * hour, plan: "pro")
        var u = end - 2 * hour
        while u <= end {
            blocked.write(blocked.claude(five: L(5, u + 5 * hour), weekly: L(100, end + 3 * day), at: u), at: u)
            u += 5 * minute
        }
        out.append(Account(name: "claude blocked now", recorder: blocked, word: "pro",
                           heading: "Your weekly limit is blocking new requests.",
                           line: "Review access options"))

        // Claude Pro, quiet: nothing ran out.
        let quiet = F.Recorder(tool: .claude, account: F.claudeKey)
        quiet.history(plan: "pro")
        out.append(Account(name: "claude quiet", recorder: quiet, word: "pro",
                           heading: "This plan fits.", line: "Keep Pro"))
        return out
    }

    private func history(_ store: SQLiteStore, tool: Tool, now: Date) async throws
        -> (from: Date, report: HistoryReport.ToolReport) {
        let table = PricingTable(
            version: "1.0.0", updated: "2026-06-08", models: [:],
            fallback: Dictionary(uniqueKeysWithValues: Tool.allCases.map {
                ($0.rawValue, ModelPricing(inputPerMtok: 2.00, outputPerMtok: 8.00,
                                           cacheCreationPerMtok: 0.50, cacheReadPerMtok: 0.50))
            }))
        let bundle = directory.appendingPathComponent("pricing-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: bundle.appendingPathComponent("pricing.json"))
        let engine = EstimatedValueEngine(store: store, bundle: try XCTUnwrap(Bundle(url: bundle)))
        let report = await HistoryReportReader(store: store, valueEngine: engine).report(now: now, calendar: calendar)
        return (report.periodStart, try XCTUnwrap(report.tools.first { $0.tool == tool }))
    }

    func testEverySurfaceTellsTheSameFacts() async throws {
        let table = try PlanCheckTestTable.load()
        let now = F.base + end
        var compared = (lines: 0, requests: 0, blocks: 0, hits: 0)
        for account in accounts() {
            let r = account.recorder
            let name = account.name
            let store = try SQLiteStore(path: directory.appendingPathComponent("\(UUID().uuidString).sqlite").path)
            let ordered = r.readings.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }
            for (_, reading) in ordered { try await store.writePoll(snapshot: reading.snapshot, now: F.base + reading.at) }

            let runs = try await store.readReadingRuns(tool: r.tool, account: r.account)
            let result = PlanCheck.evaluate(.init(tool: r.tool, account: r.account, runs: runs, table: table,
                                                  asOf: now, calendar: calendar, state: account.state))
            let badge = DisplayFormatter.planDisplayName(account.word, tool: r.tool)
            let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, identified: true,
                                                                      planBadge: badge, table: table, now: now))
            let (from, report) = try await history(store, tool: r.tool, now: now)

            // Blocks: the same list, the same rows.
            XCTAssertEqual(result.evidence.blocks.map(\.firedAt), report.limitBlocks.map(\.firedAt), name)
            XCTAssertEqual(panel.why.allStops.isEmpty ? panel.why.stops : panel.why.allStops,
                           report.limitBlocks.sorted { $0.firedAt > $1.firedAt }.map(HistoryDisplay.blockRow), name)

            // Weekly hits: the first reading at 100 % of each window, where History's period
            // and the Plan check's weeks both reach.
            let weekly = try XCTUnwrap(result.evidence.weeks.limits.first { $0.id.isAccount && $0.id.isWeekly }, name)
            let planHits = weekly.runOuts.map { Date(timeIntervalSince1970: TimeInterval($0)) }.filter { $0 >= from }
            let historyHits = report.weeklyLimits.filter { $0.limit == .overall }
                .compactMap(\.outcome.hitLimitAt).filter { $0 >= from }.sorted()
            XCTAssertEqual(planHits, historyHits, name)

            // Each week the chart and the conclusion mark as run out holds a hit History has.
            for week in weekly.weeks where week.mark == .ranOut {
                let start = Date(timeIntervalSince1970: TimeInterval(week.week.start))
                let stop = Date(timeIntervalSince1970: TimeInterval(week.week.end))
                guard stop > from else { continue }
                XCTAssertTrue(historyHits.contains { $0 >= start && $0 < stop }, "\(name): week to \(stop)")
            }

            // Plan names: the window's title takes the popover's name for this plan; where the
            // seat's tier is unknown it names each row the plan can be, each under that name.
            let toolName = r.tool == .codex ? "Codex" : "Claude"
            if result.plan.rows.count > 1 {
                let names = result.plan.rows.compactMap(\.name)
                XCTAssertEqual(panel.identity.title, "\(toolName) · " + names.joined(separator: " or "), name)
                XCTAssertTrue(names.allSatisfy { $0.hasPrefix(badge) }, "\(name): \(names)")
            } else {
                XCTAssertEqual(panel.identity.title, "\(toolName) · \(badge)", name)
            }

            // The popover line is the recommendation, word for word, a Keep too (ruling 29 c),
            // except while blocked (ruling 28 a).
            if let line = panel.line {
                compared.lines += 1
                if result.block == nil {
                    XCTAssertEqual(line.text, panel.recommendation.heading, name)
                }
            }

            // The line and the message, written out: what the popover shows and what `Copy
            // message` copies, before anything is changed in the request.
            let message = panel.request.map { PlanCheckDisplay.message($0.facts, draft: PlanCheckDraft(facts: $0.facts)) }
            XCTAssertEqual(panel.heading, account.heading, name)
            XCTAssertEqual(panel.line?.text, account.line, name)
            XCTAssertEqual(message, account.message, name)
            // Dates: every date the request prints is a day History has a block or a hit on.
            compared.blocks += report.limitBlocks.count
            compared.hits += historyHits.count
            if panel.request != nil { compared.requests += 1 }
            let days = Set((report.limitBlocks.map(\.firedAt) + historyHits).map(Fmt.monthDay))
            // A week's line dates each event after its `Week to …:`; every such date counts.
            for reading in panel.request?.facts.readings ?? [] {
                let events = reading.hasPrefix("Week to ")
                    ? String(reading.drop { $0 != ":" }.dropFirst()) : String(reading.prefix { $0 != "," && $0 != ":" })
                let printed = events.matches(of: /[A-Z][a-z]{2} [0-9]{1,2}/).map { String($0.output) }
                XCTAssertFalse(printed.isEmpty, "\(name): \(reading)")
                for day in printed {
                    XCTAssertTrue(days.contains(day), "\(name): \(reading) not in \(days.sorted())")
                }
            }
        }
        XCTAssertGreaterThan(compared.lines, 0, "a line was compared")
        XCTAssertGreaterThan(compared.requests, 0, "a request was compared")
        XCTAssertGreaterThan(compared.blocks, 0)
        XCTAssertGreaterThan(compared.hits, 0)
    }
}
