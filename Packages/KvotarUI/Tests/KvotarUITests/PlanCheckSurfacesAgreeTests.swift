import XCTest
import KvotarCore
@testable import KvotarUI

/// One fact, one answer on every surface. A few ordinary accounts are written through the real
/// poll writer into a store; History's limit facts and the Plan check then read that store, and the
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
        /// The stops the account's readings hold, written down from how they were recorded, not
        /// from any reader: newest first.
        var stops: [Stop] = []
    }

    /// One stop: the time of its first reading of the full limit, the window the row names, whether
    /// a reading showed access open in the 10 minutes before it, and the row's value.
    private struct Stop {
        let at: TimeInterval
        let grain: String?
        var underWay = true
        let value: String

        var row: LabeledRow {
            let at = F.base + self.at
            let clock = underWay ? "already under way at \(Fmt.clock(at))" : Fmt.clock(at)
            return LabeledRow(label: ([Fmt.monthDay(at)] + [grain].compactMap { $0 } + [clock]).joined(separator: " · "),
                              value: value)
        }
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
                           line: "Keep Plus for now",
                           stops: [F.deadline(week: 0), F.deadline(week: 2)].map {
                               Stop(at: $0 - 30 * minute, grain: "Weekly", value: "closed about 30m")
                           }))

        // Codex Plus: the 5-hour limit closed access on four days.
        let codexFive = F.Recorder(tool: .codex, account: F.codexKey)
        codexFive.history()
        for d in [44.0, 50, 53, 56] { codexFive.fiveHourStop(at: d * day + 9 * hour, minutes: 58) }
        out.append(Account(name: "codex 5-hour", recorder: codexFive, word: "plus",
                           heading: "Your 5-hour limit keeps running out.",
                           line: "Keep Plus for now",
                           stops: [56.0, 53, 50, 44].map {
                               Stop(at: $0 * day + 9 * hour, grain: "5-hour", value: "closed about 59m")
                           }))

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
        // Access stayed open on credits: a stop with no closing, which the closings below leave out.
        out.append(Account(name: "claude once on credits", recorder: claudeOnce, word: "pro",
                           heading: "Your weekly limit ran out once.", line: "Keep Pro for now",
                           stops: [Stop(at: d - 30 * minute, grain: "Weekly", underWay: false,
                                        value: "limit spent · usage credits were available")]))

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
                               """,
                           stops: [F.deadline(week: 1), F.deadline(week: 3)].map {
                               Stop(at: $0 - 30 * minute, grain: "Weekly", value: "closed about 30m")
                           }))

        // Claude Pro: 98 % two minutes before a weekly reset, then 100 % with that old reset 30
        // seconds after it, as a poll at the boundary can read; then the new week at 2 %.
        let stale = F.Recorder(tool: .claude, account: F.claudeKey)
        let b = F.deadline(week: 1)
        stale.history(plan: "pro", skip: { t in t > b - 5 * self.minute && t < b + self.hour })
        stale.write(stale.claude(five: L(5, b + 5 * hour), weekly: L(98, b), at: b - 2 * minute), at: b - 2 * minute)
        stale.write(stale.claude(five: L(5, b + 5 * hour), weekly: L(100, b), at: b + 30), at: b + 30)
        stale.write(stale.claude(five: L(5, b + 5 * hour), weekly: L(2, b + 7 * day), at: b + 10 * minute),
                    at: b + 10 * minute)
        // The 100 % read past its reset is still a closing; its reading named no window.
        out.append(Account(name: "claude past its reset", recorder: stale, word: "pro",
                           heading: "This plan fits.", line: "Keep Pro",
                           stops: [Stop(at: b + 30, grain: nil, underWay: false, value: "closed about 10m")]))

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
                           line: "Review access options",
                           stops: [Stop(at: end - 2 * hour, grain: "Weekly", value: "still closed")]))

        // Claude Pro, quiet: nothing ran out.
        let quiet = F.Recorder(tool: .claude, account: F.claudeKey)
        quiet.history(plan: "pro")
        out.append(Account(name: "claude quiet", recorder: quiet, word: "pro",
                           heading: "This plan fits.", line: "Keep Pro"))
        return out
    }

    private func history(_ store: SQLiteStore, tool: Tool, now: Date) async throws
        -> (from: Date, facts: HistoryLimitFacts, closed: HistoryLimitFacts.Closed?) {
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
        let reader = HistoryReportReader(store: store, valueEngine: engine)
        // Plan Check's rolling 30 days back from `now`. The page's own period starts at local
        // midnight 29 days back; the closings are read here for Plan Check's bounds, so both
        // sides count the same instants.
        let from = now.addingTimeInterval(-TimeInterval(PlanCheckRules.periodDays) * day)
        let facts = await reader.limitFacts(from: now.addingTimeInterval(-365 * day), until: now)
        // The closings of the same dates.
        let same = await reader.limitFacts(from: from, until: now)
        return (from, try XCTUnwrap(facts.first { $0.tool == tool }), same.first { $0.tool == tool }?.closed)
    }

    /// A store with the account's readings, through the real writer.
    private func stored(_ r: F.Recorder) async throws -> SQLiteStore {
        let store = try SQLiteStore(path: directory.appendingPathComponent("\(UUID().uuidString).sqlite").path)
        let ordered = r.readings.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }
        for (_, reading) in ordered { try await store.writePoll(snapshot: reading.snapshot, now: F.base + reading.at) }
        return store
    }

    /// The Plan check of the account on the evidence the app reads: its runs, the earlier
    /// readings and plan names, and Codex's weekly windows.
    private func evaluate(_ store: SQLiteStore, _ r: F.Recorder, state: PlanCheckState = .init(), now: Date,
                          table: PlanTable) async throws -> PlanCheckResult {
        let since = now.addingTimeInterval(-TimeInterval(PlanCheckRules.lookBackDays) * day)
        let record = try await store.readPlanCheckRecord(tool: r.tool, account: r.account, since: since,
                                                         olderAsOf: now)
        return PlanCheck.evaluate(.init(tool: r.tool, account: r.account, runs: record.runs, table: table,
                                        asOf: now, calendar: calendar, state: state,
                                        firstOwnReading: record.firstOwnReading, older: record.older,
                                        windows: record.windows))
    }

    /// Every finished week the Plan check has a figure for is one of the limit facts' windows:
    /// the same limit, the same dates, the same peak and the same first hit. And the other way:
    /// every weekly window the limit facts have is one of those, but for a week older than the
    /// twelve the Plan check keeps. The count compared.
    private func assertSameWeeks(_ result: PlanCheckResult, _ facts: HistoryLimitFacts, now: Date,
                                 _ name: String) -> Int {
        var compared = 0
        let time = { (t: Int) in Date(timeIntervalSince1970: TimeInterval(t)) }
        for w in facts.windows {
            let model: String?
            switch w.limit {
            case .accountWeekly: model = nil
            case .model(let key, _): model = key
            default: continue
            }
            let label = "\(name) \(model ?? "account") week to \(w.actualEnd), from History"
            guard let record = result.weeklyHistory.limits.first(where: {
                $0.limit.isWeekly && (model == nil ? $0.limit.isAccount : $0.limit.model == model)
            }) else {
                XCTFail("\(label): the Plan check has no such limit")
                continue
            }
            if record.completed.count == 12, let oldest = record.completed.last, w.actualEnd <= time(oldest.period.start) {
                continue
            }
            let same = record.completed.filter {
                time($0.period.end) == w.actualEnd && ($0.observed != nil || $0.earlierPeak != nil)
            }
            XCTAssertEqual(same.count, 1, label)
        }
        for record in result.weeklyHistory.limits where record.limit.isWeekly {
            for week in record.completed where time(week.period.end) < now {
                let earlier = week.earlierPeak.flatMap { $0.hourly ? nil : $0.percent }
                guard let peak = [week.observed, earlier].compactMap({ $0 }).max() else { continue }
                compared += 1
                let label = "\(name) \(record.limit.model ?? "account") week to \(time(week.period.end))"
                let own = facts.windows.filter { w in
                    let same = switch w.limit {
                    case .accountWeekly: record.limit.isAccount
                    case .model(let key, _): record.limit.model == key
                    default: false
                    }
                    return same && w.actualEnd == time(week.period.end)
                }
                XCTAssertEqual(own.count, 1, label)
                XCTAssertEqual(own.first?.start, time(week.period.start), label)
                XCTAssertEqual(own.first?.scheduledEnd, time(week.period.scheduledEnd ?? week.period.end), label)
                XCTAssertEqual(own.first?.endedEarly, week.period.endedEarly, label)
                XCTAssertEqual(own.first?.peak, peak, label)
                XCTAssertEqual(own.first?.firstHitAt, week.datedHits.first.map { time($0.at) }, label)
            }
        }
        return compared
    }

    func testEverySurfaceTellsTheSameFacts() async throws {
        let table = try PlanCheckTestTable.load()
        let now = F.base + end
        var compared = (lines: 0, requests: 0, blocks: 0, hits: 0, weeks: 0, closings: 0)
        for account in accounts() {
            let r = account.recorder
            let name = account.name
            let store = try await stored(r)
            let result = try await evaluate(store, r, state: account.state, now: now, table: table)
            let badge = DisplayFormatter.planDisplayName(account.word, tool: r.tool)
            let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, identified: true,
                                                                      planBadge: badge, table: table, now: now))
            let (from, facts, closed) = try await history(store, tool: r.tool, now: now)

            // Blocks: exactly the stops the readings were written to hold, at their dates, and the
            // panel's rows are those stops' rows.
            let blocks = result.evidence.blocks
            XCTAssertEqual(blocks.sorted { $0.firedAt > $1.firedAt }.map(\.firedAt),
                           account.stops.map { F.base + $0.at }, name)
            XCTAssertTrue(blocks.allSatisfy { $0.firedAt >= from }, name)
            XCTAssertEqual(panel.why.allStops.isEmpty ? panel.why.stops : panel.why.allStops,
                           account.stops.map(\.row), name)

            // Weekly hits: the first reading at 100 % of each finished window, where History's
            // period and the Plan check's weeks both reach. The page lists finished windows only;
            // the one still running is the popover's.
            let weekly = try XCTUnwrap(result.evidence.weeks.limits.first { $0.id.isAccount && $0.id.isWeekly }, name)
            let finished = weekly.weeks.map { (start: Date(timeIntervalSince1970: TimeInterval($0.week.start)),
                                               end: Date(timeIntervalSince1970: TimeInterval($0.week.end))) }
                .filter { $0.end <= now }
            let planHits = weekly.runOuts.map { Date(timeIntervalSince1970: TimeInterval($0)) }
                .filter { hit in hit >= from && finished.contains { hit >= $0.start && hit < $0.end } }
            let historyWeeks = facts.windows.filter { $0.limit == .accountWeekly }
            let historyHits = historyWeeks.compactMap(\.firstHitAt).filter { $0 >= from }.sorted()
            XCTAssertEqual(planHits, historyHits, name)

            // Each finished week the chart and the conclusion mark as run out holds a hit History has.
            for week in weekly.weeks where week.mark == .ranOut {
                let start = Date(timeIntervalSince1970: TimeInterval(week.week.start))
                let stop = Date(timeIntervalSince1970: TimeInterval(week.week.end))
                guard stop > from, stop <= now else { continue }
                XCTAssertTrue(historyHits.contains { $0 >= start && $0 < stop }, "\(name): week to \(stop)")
            }

            // The page's limit facts of the same dates: the same closings, and the same weeks,
            // window by window. A stop on credits has no closing, so it is no closed stop.
            let closings = blocks.filter { !$0.closings.isEmpty }
            XCTAssertEqual(closed?.stops ?? 0, account.stops.filter { !$0.value.hasPrefix("limit spent") }.count, name)
            XCTAssertEqual(closed?.stops, closings.count, name)
            XCTAssertEqual(closed?.lastAt, closings.flatMap(\.closings).map(\.startAt).max(), name)
            XCTAssertEqual(closed?.withoutLength, closings.filter { $0.closedSeconds == nil }.count, name)
            XCTAssertEqual(closed?.stillClosed, closings.contains(where: \.isStillClosed), name)
            if !closings.isEmpty, closings.allSatisfy({ $0.closedSeconds != nil }) {
                XCTAssertEqual(closed?.closedSeconds, closings.compactMap(\.closedSeconds).reduce(0, +), name)
            } else {
                XCTAssertNil(closed?.closedSeconds, name)
            }
            compared.closings += closings.count
            compared.weeks += assertSameWeeks(result, facts, now: now, name)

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
            compared.blocks += blocks.count
            compared.hits += historyHits.count
            if panel.request != nil { compared.requests += 1 }
            let days = Set((blocks.map(\.firedAt) + historyHits).map(Fmt.monthDay))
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
        XCTAssertGreaterThan(compared.weeks, 30, "weeks were compared")
        XCTAssertGreaterThan(compared.closings, 5, "closings were compared")
        XCTAssertEqual(compared.blocks, 11, "every stop of every account")
    }

    /// The weeks no run alone can date: one replaced before its reset, one OpenAI's saved report
    /// ends early, ones read only from the tool's own logs, and a model's.
    func testTheLimitFactsHaveThePlanChecksWeeks() async throws {
        let table = try PlanCheckTestTable.load()
        let now = F.base + end
        let time = { (t: TimeInterval) in F.base + t }
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        let replaced = 40 * day, reported = 50 * day, scheduled = 54 * day
        let reset = { (t: TimeInterval) -> TimeInterval in
            // 100 % from day 39, replaced at day 40. The week after next is not watched past day
            // 49, and OpenAI says it ended on day 50.
            if t < replaced { return 43 * self.day }
            if t < 47 * self.day { return 47 * self.day }
            if t < scheduled { return scheduled }
            return t < 61 * self.day ? 61 * self.day : 68 * self.day
        }
        var t = 37 * day
        while t <= end {
            defer { t += hour }
            if t > 49 * day, t < scheduled + hour { continue }
            let full = t >= 39 * day && t < replaced
            r.write(r.codex(five: L(5, t + 5 * hour), weekly: L(full ? 100 : 20 + (t / day).rounded(.down) / 10, reset(t)),
                            models: [("model-a", L(full ? 40 : 7, reset(t)))], at: t), at: t)
        }
        let store = try await stored(r)

        // The tool's own logs: two weeks before the first reading.
        let earlier = { (percent: Double, at: TimeInterval, reset: TimeInterval) in
            SQLiteStore.PastLimitImport.Candidate(
                sessionId: nil, headerAccount: F.codexKey, reading: PastLimitReading(
                    tool: .codex, source: .codexLog, account: nil,
                    readAt: Int(time(at).timeIntervalSince1970), slot: .secondary, usedPct: percent,
                    resetsAt: Int(time(reset).timeIntervalSince1970), windowSeconds: 604_800, planType: "plus"))
        }
        let imported = try await store.importPastLimitReadings(.init(
            source: .codexLog, start: Int(time(38 * day).timeIntervalSince1970),
            candidates: [earlier(100, 20 * day, 22 * day), earlier(64, 27 * day, 29 * day)], expectedLiveAccount: nil))
        XCTAssertEqual(imported, .written(rows: 2))

        let read = time(51 * day)
        let week = CodexWeekReport(
            periodId: "period-synthetic", plan: "plus", startsAt: time(47 * day), endsAt: time(reported),
            windowSeconds: 604_800, usedBasisPoints: 100, hasSurfaceGroup: false, rows: [],
            accountingComplete: true, dataAsOf: read, approximate: true, coverageComplete: true, readAt: read)
        let reserved = await store.beginHistoryAttempt(account: F.codexKey, now: read)
        let accepted = await store.acceptHistory(
            ticket: try XCTUnwrap(reserved), outcome: .reply(CodexHistoryReply(periods: [week], dropped: 0)),
            readAt: read, stillValid: { true })
        XCTAssertEqual(accepted.saved, 1)

        let result = try await evaluate(store, r, now: now, table: table)
        let (_, facts, _) = try await history(store, tool: .codex, now: now)
        XCTAssertGreaterThan(assertSameWeeks(result, facts, now: now, "every source"), 8)
        let account = facts.windows.filter { $0.limit == .accountWeekly }
        XCTAssertEqual(account.map(\.actualEnd), [22, 29, 40, 47, 50, 61].map { time($0 * day) })
        XCTAssertEqual(account.map(\.endedEarly), [false, false, true, false, true, false])
        XCTAssertEqual(account.map(\.hitFromEarlierReading), [true, false, false, false, false, false])
    }
}
