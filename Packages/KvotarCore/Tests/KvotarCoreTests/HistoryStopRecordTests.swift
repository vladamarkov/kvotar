import XCTest
import GRDB
@testable import KvotarCore

/// History reading the stop record (docs/spec/stops-and-plan-check.md, "What changes in History").
/// Synthetic readings go through the real poll writer, then the real History reader: the stops are
/// `StopReader`'s, and History only cuts them to the period, a day or a week.
final class HistoryStopRecordTests: XCTestCase {

    /// Sunday 2027-01-17 00:00 UTC.
    private let sunday = Date(timeIntervalSince1970: 1_800_144_000)
    private var monday: Date { sunday.addingTimeInterval(86_400) }
    /// Wednesday 2027-01-20 12:00 UTC.
    private var wednesday: Date { sunday.addingTimeInterval(3.5 * 86_400) }
    private let minute: TimeInterval = 60
    private let claudeKey = AccountKey(rawValue: "claude:synthetic-a")
    private let codexKey = AccountKey(rawValue: "codex:synthetic-a")

    private var dbPath: String!
    private var store: SQLiteStore!

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }

    override func setUpWithError() throws {
        dbPath = NSTemporaryDirectory().appending("kvotar-history-stops-\(UUID().uuidString).db")
        store = try SQLiteStore(path: dbPath)
    }

    override func tearDown() {
        store = nil
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + s) }
    }

    private func makeReader() throws -> HistoryReportReader {
        let table = PricingTable(
            version: "1.0.0", updated: "2026-06-08", models: [:],
            fallback: Dictionary(uniqueKeysWithValues: Tool.allCases.map {
                ($0.rawValue, ModelPricing(inputPerMtok: 2.00, outputPerMtok: 8.00,
                                           cacheCreationPerMtok: 0.50, cacheReadPerMtok: 0.50))
            }))
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("history-stops-pricing-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: dir.appendingPathComponent("pricing.json"))
        let engine = EstimatedValueEngine(store: store, bundle: try XCTUnwrap(Bundle(url: dir)))
        return HistoryReportReader(store: store, valueEngine: engine)
    }

    private func report(_ tool: Tool, now: Date) async throws -> HistoryReport.ToolReport {
        let reader = try makeReader()
        let report = await reader.report(now: now, calendar: utc)
        return try XCTUnwrap(report.tools.first { $0.tool == tool })
    }

    // MARK: Readings

    private enum Credits { case on, off, spent(Decimal) }

    /// A Claude reading: the weekly at `weekly` %, its reset fixed at `weeklyReset`, the five-hour
    /// window at 40 % with a reset of its own; usage credits on (paying once a limit is spent)
    /// or off.
    private func claudeReading(weekly: Double, weeklyReset: Date, five: Double = 40,
                        fiveReset: Date? = nil, credits: Credits = .on,
                        account: AccountKey? = nil) -> QuotaSnapshot {
        let extra: ExtraUsage
        switch credits {
        case .on: extra = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 10,
                                     currency: "USD", currencyExponent: 2)
        case .spent(let spent): extra = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: spent,
                                                   currency: "USD", currencyExponent: 2)
        case .off: extra = ExtraUsage(isEnabled: false, currency: "USD", currencyExponent: 2)
        }
        return QuotaSnapshot(
            tool: .claude, primaryUsedPct: five,
            primaryResetsAt: fiveReset ?? weeklyReset.addingTimeInterval(-86_400),
            primaryWindowSeconds: 18_000, secondaryUsedPct: weekly,
            secondaryResetsAt: weeklyReset, secondaryWindowSeconds: nil,
            rateLimitReached: weekly >= 100 || five >= 100, extraUsage: extra,
            accountKey: account ?? claudeKey)
    }

    /// Polls every two minutes from `from` up to and including `to`.
    private func poll(_ snapshot: QuotaSnapshot, from: Date, to: Date? = nil) async throws {
        var at = from
        repeat {
            try await store.writePoll(snapshot: snapshot, now: at)
            at = at.addingTimeInterval(120)
        } while at <= (to ?? from)
    }

    /// Sunday 23:30 to 23:50 closed, then on usage credits across midnight, then closed again
    /// on Monday from 1:00. `endsAt` nil leaves the second closing open.
    private func sundayAndMonday(endsAt: Date?) async throws {
        let reset = monday.addingTimeInterval(3 * 86_400)
        try await poll(claudeReading(weekly: 90, weeklyReset: reset),
                       from: monday.addingTimeInterval(-60 * minute),
                       to: monday.addingTimeInterval(-32 * minute))
        try await poll(claudeReading(weekly: 100, weeklyReset: reset, credits: .off),
                       from: monday.addingTimeInterval(-30 * minute),
                       to: monday.addingTimeInterval(-12 * minute))
        try await poll(claudeReading(weekly: 100, weeklyReset: reset),
                       from: monday.addingTimeInterval(-10 * minute),
                       to: monday.addingTimeInterval(58 * minute))
        let secondEnd = endsAt ?? monday.addingTimeInterval(88 * minute)
        try await poll(claudeReading(weekly: 100, weeklyReset: reset, credits: .off),
                       from: monday.addingTimeInterval(60 * minute),
                       to: secondEnd.addingTimeInterval(-2 * minute))
        if let endsAt {
            try await poll(claudeReading(weekly: 30, weeklyReset: reset.addingTimeInterval(86_400)),
                           from: endsAt, to: endsAt.addingTimeInterval(10 * minute))
        }
    }

    // MARK: Days and periods

    /// One stop, two closings: Sunday 20 minutes, Monday 40 minutes. One block; each closing
    /// marks its own day, and each recap week gets its own length.
    func testOneStopClosingOnSundayAndMondayIsOneBlockOnTwoDays() async throws {
        let sundayClosing = monday.addingTimeInterval(-30 * minute)
        try await sundayAndMonday(endsAt: monday.addingTimeInterval(100 * minute))
        let claude = try await report(.claude, now: wednesday)

        XCTAssertEqual(claude.limitBlocks.count, 1)
        let block = try XCTUnwrap(claude.limitBlocks.first)
        XCTAssertTrue(block.isRecorded)
        XCTAssertEqual(block.closings.map(\.startAt),
                       [sundayClosing, monday.addingTimeInterval(60 * minute)])
        XCTAssertEqual(block.firedAt, sundayClosing, "the row stands at its first closing")
        XCTAssertEqual(block.closings.map(\.length), [.known(seconds: 1_200),
                                                       .known(seconds: 2_400)])
        XCTAssertEqual(block.closedSeconds, 3_600)
        XCTAssertEqual(block.limit?.slot, "secondary", "the weekly held it")
        XCTAssertEqual(block.windowSeconds, 604_800, "a secondary with no width is seven days")
        XCTAssertEqual(block.closings.map(\.alreadyUnderWay), [false, false])
        XCTAssertEqual(claude.limitHitCount, 1, "one stop counts once")
        XCTAssertEqual(claude.lastLimitHitAt, monday.addingTimeInterval(60 * minute))
        XCTAssertEqual(claude.days.filter(\.hitLimit).map(\.start),
                       [sunday, monday])

        // The recap weeks, Monday to Sunday: each slices the closings first, then counts.
        let lastWeek = try XCTUnwrap(block.sliced(from: monday.addingTimeInterval(-7 * 86_400),
                                                  until: monday))
        XCTAssertEqual(lastWeek.closedSeconds, 1_200)
        let thisWeek = try XCTUnwrap(block.sliced(from: monday,
                                                  until: monday.addingTimeInterval(7 * 86_400)))
        XCTAssertEqual(thisWeek.closedSeconds, 2_400)
        XCTAssertEqual(thisWeek.firedAt, monday.addingTimeInterval(60 * minute))
        XCTAssertNil(block.sliced(from: monday.addingTimeInterval(86_400),
                                  until: monday.addingTimeInterval(2 * 86_400)),
                     "a day with none of its closings has no block")
    }

    /// The same stop with Monday's closing still under way: Sunday keeps its 20 minutes, Monday
    /// is still closed, and the whole has no length yet.
    func testTheSecondClosingStillClosed() async throws {
        try await sundayAndMonday(endsAt: nil)
        let claude = try await report(.claude, now: monday.addingTimeInterval(89 * minute))
        let block = try XCTUnwrap(claude.limitBlocks.first)
        XCTAssertEqual(claude.limitBlocks.count, 1)
        XCTAssertEqual(block.closings.map(\.length), [.known(seconds: 1_200), .stillClosed])
        XCTAssertTrue(block.isStillClosed)
        XCTAssertNil(block.closedSeconds, "a closing still under way has no length")
        let lastWeek = try XCTUnwrap(block.sliced(from: monday.addingTimeInterval(-7 * 86_400),
                                                  until: monday))
        XCTAssertEqual(lastWeek.closedSeconds, 1_200)
        XCTAssertFalse(lastWeek.isStillClosed)
        let thisWeek = try XCTUnwrap(block.sliced(from: monday,
                                                  until: monday.addingTimeInterval(7 * 86_400)))
        XCTAssertTrue(thisWeek.isStillClosed)
    }

    /// A stop that began before the period and closed twice inside it: one block, at its first
    /// closing in the period, with those two closings and nothing from before.
    func testAStopFromBeforeThePeriodClosingTwiceInsideIt() async throws {
        let now = wednesday
        let reset = now.addingTimeInterval(2 * 86_400)
        let day: TimeInterval = 86_400
        func closing(at start: Date, for length: TimeInterval) async throws {
            try await poll(claudeReading(weekly: 100, weeklyReset: reset),
                           from: start.addingTimeInterval(-10 * minute),
                           to: start.addingTimeInterval(-2 * minute))
            try await poll(claudeReading(weekly: 100, weeklyReset: reset, credits: .off),
                           from: start, to: start.addingTimeInterval(length - 2 * minute))
            try await poll(claudeReading(weekly: 100, weeklyReset: reset),
                           from: start.addingTimeInterval(length),
                           to: start.addingTimeInterval(length + 10 * minute))
        }
        try await poll(claudeReading(weekly: 80, weeklyReset: reset),
                       from: now.addingTimeInterval(-32 * day - 20 * minute))
        try await closing(at: now.addingTimeInterval(-32 * day), for: 15 * minute)
        try await closing(at: now.addingTimeInterval(-5 * day), for: 30 * minute)
        try await closing(at: now.addingTimeInterval(-2 * day), for: 20 * minute)
        try await poll(claudeReading(weekly: 10, weeklyReset: reset.addingTimeInterval(7 * day)),
                       from: now.addingTimeInterval(-1 * day))

        let claude = try await report(.claude, now: now)
        XCTAssertEqual(claude.limitBlocks.count, 1)
        let block = try XCTUnwrap(claude.limitBlocks.first)
        XCTAssertEqual(block.stopStartedAt, now.addingTimeInterval(-32 * day - 10 * minute))
        XCTAssertEqual(block.firedAt, now.addingTimeInterval(-5 * day))
        XCTAssertEqual(block.closings.count, 2, "the closing before the period is not in it")
        XCTAssertEqual(block.closedSeconds, 50 * 60)
        XCTAssertEqual(claude.limitHitCount, 1)
        XCTAssertEqual(claude.days.filter(\.hitLimit).count, 2)
    }

    /// A clock correction at the period's left edge: in id order, clear 20 minutes before the
    /// edge, blocked 5 minutes after it, clear again at 5 minutes before (the clock went back),
    /// then clear. The edge is found by id, so the blocked run is read: one block, counted, on
    /// its day.
    func testAClockCorrectionAtTheLeftEdgeKeepsTheBlock() async throws {
        let now = wednesday
        let edge = now.addingTimeInterval(-TimeInterval(HistoryReport.periodDays) * 86_400)
        let reset = now.addingTimeInterval(2 * 86_400)
        try await poll(claudeReading(weekly: 80, weeklyReset: reset),
                       from: edge.addingTimeInterval(-20 * minute))
        try await poll(claudeReading(weekly: 100, weeklyReset: reset, credits: .off),
                       from: edge.addingTimeInterval(5 * minute))
        try await poll(claudeReading(weekly: 80, weeklyReset: reset),
                       from: edge.addingTimeInterval(-5 * minute))
        try await poll(claudeReading(weekly: 80, weeklyReset: reset),
                       from: edge.addingTimeInterval(10 * minute))

        let claude = try await report(.claude, now: now)
        XCTAssertEqual(claude.limitBlocks.map(\.firedAt), [edge.addingTimeInterval(5 * minute)])
        XCTAssertEqual(claude.limitHitCount, 1)
        // The strip's first day begins at the period's start.
        XCTAssertEqual(claude.days.filter(\.hitLimit).map(\.start), [edge])
    }

    // MARK: The first poll is a block

    /// A first poll that is already blocked is a block, before any hourly summary exists: the
    /// record begins with that run, and nothing waits for the summaries.
    func testTheFirstPollIsABlock() async throws {
        let now = wednesday
        let first = now.addingTimeInterval(-60)
        let blocked = QuotaSnapshot(
            tool: .codex, primaryUsedPct: 100, primaryResetsAt: now.addingTimeInterval(3_600),
            primaryWindowSeconds: 18_000, secondaryUsedPct: 30,
            secondaryResetsAt: now.addingTimeInterval(3 * 86_400),
            secondaryWindowSeconds: 604_800, rateLimitReached: true, accountKey: codexKey)
        try await store.writePoll(snapshot: blocked, now: first)

        let codex = try await report(.codex, now: now)
        XCTAssertNil(codex.watchingSince, "no hourly summary yet")
        XCTAssertEqual(codex.firstRunAt, first)
        XCTAssertEqual(codex.limitBlocks.count, 1)
        let block = try XCTUnwrap(codex.limitBlocks.first)
        XCTAssertEqual(block.firedAt, first)
        XCTAssertEqual(block.closings.first?.alreadyUnderWay, true,
                       "no reading showed access open before it")
        XCTAssertEqual(block.closings.first?.length, .stillClosed)
        XCTAssertEqual(block.windowSeconds, 18_000)
        XCTAssertEqual(codex.limitHitCount, 1)
        XCTAssertEqual(codex.days.filter(\.hitLimit).map(\.start), [utc.startOfDay(for: now)])
    }

    // MARK: A new installation

    /// The first poll ever, 17 minutes into a UTC hour: it starts the first run, and once
    /// retention rolls it up, the first hourly summary begins at the top of that hour. Both
    /// dates come from the same poll (History must not read the 17 minutes as older watching).
    /// Dates are relative to the cleanup, which runs on the wall clock.
    func testANewInstallationsFirstPollGivesTheRunAndItsHour() async throws {
        let now = Date()
        let hour = (now.timeIntervalSince1970 / 3_600).rounded(.down) * 3_600 - 3 * 3_600
        let first = Date(timeIntervalSince1970: hour + 17 * minute)
        let reading = QuotaSnapshot(
            tool: .codex, primaryUsedPct: 20, primaryResetsAt: now.addingTimeInterval(3_600),
            primaryWindowSeconds: 18_000, secondaryUsedPct: 10,
            secondaryResetsAt: now.addingTimeInterval(3 * 86_400),
            secondaryWindowSeconds: 604_800, rateLimitReached: false, accountKey: codexKey)
        try await poll(reading, from: first, to: first.addingTimeInterval(120))
        try await poll(reading, from: now.addingTimeInterval(-60))

        let before = try await report(.codex, now: now)
        XCTAssertNil(before.watchingSince)
        XCTAssertEqual(before.firstRunAt, first)

        try await store.runRetentionCleanup()
        let rolled = try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: "SELECT SUM(snapshot_count) FROM history_rollups") ?? 0
            }
        }
        XCTAssertEqual(rolled, 2, "both early polls were rolled up")
        let after = try await report(.codex, now: now)
        XCTAssertEqual(after.watchingSince, Date(timeIntervalSince1970: hour))
        XCTAssertEqual(after.firstRunAt, first)
    }

    /// A damaged first row (a time the run decoder rejects) does not date the record: the first
    /// run that can be decoded does.
    func testTheRecordBeginsAtTheFirstRunThatCanBeRead() async throws {
        let now = wednesday
        let reset = now.addingTimeInterval(86_400)
        try await poll(claudeReading(weekly: 20, weeklyReset: reset),
                       from: now.addingTimeInterval(-3 * 3_600))
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: "UPDATE reading_runs SET first_at = ?",
                               arguments: [Int64.min])
            }
        }
        let good = now.addingTimeInterval(-2 * 3_600)
        try await poll(claudeReading(weekly: 20, weeklyReset: reset), from: good)
        let claude = try await report(.claude, now: now)
        XCTAssertEqual(claude.firstRunAt, good)
    }

    // MARK: Known only from a signal

    /// Spend control with the primary at 40 % and the monthly at 40 of 100: the row names the
    /// monthly limit, and the block says no limit was reached, also once cut to a week.
    func testABlockKnownOnlyFromASignalSaysNoLimitWasReached() async throws {
        let now = wednesday
        let month = MonthlyLimit(limitAmount: 100, usedAmount: 40, remainingPercent: 60,
                                 resetsAt: now.addingTimeInterval(20 * 86_400))
        let goal = QuotaSnapshot(
            tool: .codex, primaryUsedPct: 40, primaryResetsAt: now.addingTimeInterval(3_600),
            primaryWindowSeconds: 18_000, secondaryUsedPct: nil, secondaryResetsAt: nil,
            rateLimitReached: false, spendControlReached: true,
            monthlyLimit: month, accountKey: codexKey)
        try await poll(goal, from: now.addingTimeInterval(-60 * minute),
                       to: now.addingTimeInterval(-40 * minute))

        let codex = try await report(.codex, now: now)
        let block = try XCTUnwrap(codex.limitBlocks.first)
        XCTAssertTrue(block.isMonthly, "the row's name")
        XCTAssertFalse(block.limitReached)
        XCTAssertEqual(block.closings.first?.namedFromSignal, true)
        let week = try XCTUnwrap(block.sliced(from: now.addingTimeInterval(-86_400), until: now))
        XCTAssertFalse(week.limitReached, "carried through the slice")
    }

    // MARK: On usage credits throughout

    /// A stop whose access never closed is listed, and is in neither the count nor the days.
    func testAStopOnUsageCreditsThroughoutIsListedAndNotCounted() async throws {
        let now = wednesday
        let fiveReset = now.addingTimeInterval(-2 * 3_600)
        let weeklyReset = now.addingTimeInterval(3 * 86_400)
        try await poll(claudeReading(weekly: 50, weeklyReset: weeklyReset, five: 70,
                              fiveReset: fiveReset),
                       from: now.addingTimeInterval(-5 * 3_600))
        try await poll(claudeReading(weekly: 50, weeklyReset: weeklyReset, five: 100,
                              fiveReset: fiveReset),
                       from: now.addingTimeInterval(-4 * 3_600),
                       to: now.addingTimeInterval(-3 * 3_600))
        try await poll(claudeReading(weekly: 52, weeklyReset: weeklyReset, five: 0,
                              fiveReset: fiveReset.addingTimeInterval(18_000)),
                       from: now.addingTimeInterval(-2 * 3_600 + 120))

        let claude = try await report(.claude, now: now)
        XCTAssertEqual(claude.limitBlocks.count, 1)
        let block = try XCTUnwrap(claude.limitBlocks.first)
        XCTAssertTrue(block.continuedOnCredits)
        XCTAssertFalse(block.creditsRose, "credits on at a flat figure: available, not spent")
        XCTAssertEqual(block.firedAt, now.addingTimeInterval(-4 * 3_600))
        XCTAssertEqual(block.limit?.slot, "primary")
        XCTAssertEqual(block.windowSeconds, 18_000)
        XCTAssertEqual(claude.limitHitCount, 0)
        XCTAssertNil(claude.lastLimitHitAt)
        XCTAssertTrue(claude.days.allSatisfy { !$0.hitLimit })
    }

    /// Ruling 29 d: work went on with credits only where credit spending rose while it held.
    func testAStopOnUsageCreditsSaysWhetherSpendingRose() async throws {
        let now = wednesday
        let fiveReset = now.addingTimeInterval(-2 * 3_600)
        let weeklyReset = now.addingTimeInterval(3 * 86_400)
        try await poll(claudeReading(weekly: 50, weeklyReset: weeklyReset, five: 70, fiveReset: fiveReset),
                       from: now.addingTimeInterval(-5 * 3_600))
        try await poll(claudeReading(weekly: 50, weeklyReset: weeklyReset, five: 100, fiveReset: fiveReset),
                       from: now.addingTimeInterval(-4 * 3_600),
                       to: now.addingTimeInterval(-3.5 * 3_600))
        try await poll(claudeReading(weekly: 50, weeklyReset: weeklyReset, five: 100, fiveReset: fiveReset,
                                     credits: .spent(14)),
                       from: now.addingTimeInterval(-3.5 * 3_600 + 120),
                       to: now.addingTimeInterval(-3 * 3_600))
        try await poll(claudeReading(weekly: 52, weeklyReset: weeklyReset, five: 0,
                                     fiveReset: fiveReset.addingTimeInterval(18_000), credits: .spent(14)),
                       from: now.addingTimeInterval(-2 * 3_600 + 120))

        let claude = try await report(.claude, now: now)
        let block = try XCTUnwrap(claude.limitBlocks.first)
        XCTAssertTrue(block.continuedOnCredits)
        XCTAssertTrue(block.creditsRose)
    }

    /// A rise the readings can't place inside the stop is no rise: the meter held at $10 from
    /// before the weekly run-out to a minute before its reset, and the first clear reading, ten
    /// hours after the reset, shows $14. That rise could all have come after the reset.
    func testARiseFirstSeenAfterTheStopIsCreditsAvailable() async throws {
        let now = wednesday
        let weeklyReset = now.addingTimeInterval(-10 * 3_600)
        let fiveReset = weeklyReset.addingTimeInterval(-3_600)
        try await poll(claudeReading(weekly: 90, weeklyReset: weeklyReset, five: 20, fiveReset: fiveReset),
                       from: weeklyReset.addingTimeInterval(-3 * 3_600))
        try await poll(claudeReading(weekly: 100, weeklyReset: weeklyReset, five: 20, fiveReset: fiveReset),
                       from: weeklyReset.addingTimeInterval(-2 * 3_600),
                       to: weeklyReset.addingTimeInterval(-60))
        try await poll(claudeReading(weekly: 3, weeklyReset: weeklyReset.addingTimeInterval(7 * 86_400),
                                     five: 0, fiveReset: now.addingTimeInterval(3_600), credits: .spent(14)),
                       from: now)

        let claude = try await report(.claude, now: now.addingTimeInterval(60))
        let block = try XCTUnwrap(claude.limitBlocks.first)
        XCTAssertTrue(block.continuedOnCredits)
        XCTAssertFalse(block.creditsRose, "first seen after the stop: available, not spent")
    }

    // MARK: Old rows

    /// Only rows with no mark show: one an older build wrote 8 minutes after a clear run does,
    /// one a build with runs wrote never does.
    ///
    /// Retention runs on the wall clock, so the dates are relative to it, and the early polls are
    /// old enough and superseded, so it really rolls them up.
    func testOnlyUnmarkedNotificationRowsShow() async throws {
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let clearAt = now.addingTimeInterval(-3 * 3_600)
        let reading = claudeReading(weekly: 30, weeklyReset: now.addingTimeInterval(86_400))
        try await poll(reading, from: clearAt, to: clearAt.addingTimeInterval(120))
        try await poll(reading, from: now.addingTimeInterval(-60))
        let older = Int(clearAt.timeIntervalSince1970) + 8 * 60
        let key = claudeKey.rawValue
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO notification_events (tool, event_type, fired_at, window_start,
                                                     account_key)
                    VALUES ('claude', 'over_quota', ?, ?, ?)
                    """, arguments: [older, older - 60, key])
            }
        }
        // A banner from a build with runs, here at launch from a stored reading: marked.
        try await store.writeNotificationEvent(
            tool: .claude, eventType: .overQuota, firedAt: older + 3_600,
            windowStart: older + 3_000, copyVariant: nil, account: claudeKey)

        let hits = try await store.limitHits(tool: .claude, since: now.addingTimeInterval(-86_400),
                                             until: now)
        XCTAssertEqual(hits.map { Int($0.firedAt.timeIntervalSince1970) }, [older])
        let claude = try await report(.claude, now: now)
        XCTAssertEqual(claude.limitBlocks.count, 1)
        XCTAssertEqual(claude.limitBlocks.first?.isRecorded, false)
        XCTAssertEqual(claude.limitHitCount, 1)

        // The same rows after retention (the old row may now recover its reset from the summaries).
        try await store.runRetentionCleanup()
        let rolled = try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: "SELECT SUM(snapshot_count) FROM history_rollups") ?? 0
            }
        }
        XCTAssertEqual(rolled, 2, "the cleanup rolled the two early polls up")
        let again = try await report(.claude, now: now)
        XCTAssertEqual(again.limitBlocks.map(\.firedAt), claude.limitBlocks.map(\.firedAt))
        XCTAssertEqual(again.limitBlocks.map(\.isRecorded), [false])
        XCTAssertEqual(again.limitHitCount, 1)
    }

    // MARK: Whose stops

    /// History shows the stops of the account it shows: another account's are never read.
    func testAnotherAccountsStopsAreNotShown() async throws {
        let now = wednesday
        let other = AccountKey(rawValue: "claude:synthetic-b")
        let reset = now.addingTimeInterval(86_400)
        try await poll(claudeReading(weekly: 100, weeklyReset: reset, credits: .off, account: other),
                       from: now.addingTimeInterval(-3 * 3_600),
                       to: now.addingTimeInterval(-2 * 3_600))
        // The live account is the last one polled.
        try await poll(claudeReading(weekly: 20, weeklyReset: reset),
                       from: now.addingTimeInterval(-30 * minute))
        let claude = try await report(.claude, now: now)
        XCTAssertTrue(claude.limitBlocks.isEmpty)
        XCTAssertEqual(claude.firstRunAt, now.addingTimeInterval(-30 * minute))
    }

    // MARK: The weekly samples written beside the runs

    /// In each of two Claude weeks: 98 % three minutes before the reset with the five-hour window
    /// read, then 100 % a minute before it with no five-hour window, a poll that leaves no
    /// `quota_series` row. History's weekly fold and the plan check read one store and both see
    /// the 100 %.
    func testHistoryWeeklyReadsTheSamplesWithoutAFiveHourRow() async throws {
        let first = monday
        let resets = [first, first.addingTimeInterval(7 * 86_400)]
        for reset in resets {
            try await poll(claudeReading(weekly: 50, weeklyReset: reset, credits: .off),
                           from: reset.addingTimeInterval(-2 * 86_400))
            try await poll(claudeReading(weekly: 98, weeklyReset: reset, credits: .off),
                           from: reset.addingTimeInterval(-3 * minute))
            let noFiveHour = QuotaSnapshot(
                tool: .claude, primaryUsedPct: nil, primaryResetsAt: nil, primaryWindowSeconds: nil,
                secondaryUsedPct: 100, secondaryResetsAt: reset, secondaryWindowSeconds: nil,
                rateLimitReached: true,
                extraUsage: ExtraUsage(isEnabled: false, currency: "USD", currencyExponent: 2),
                nullWindowSource: .provider, accountKey: claudeKey)
            try await poll(noFiveHour, from: reset.addingTimeInterval(-minute))
            try await poll(claudeReading(weekly: 5, weeklyReset: reset.addingTimeInterval(7 * 86_400),
                                         credits: .off),
                           from: reset.addingTimeInterval(5 * minute))
        }
        let now = resets[1].addingTimeInterval(86_400)

        let history = try await report(.claude, now: now)
        for reset in resets {
            let week = try XCTUnwrap(history.weeklyLimits.first { $0.outcome.resetsAt == reset },
                                     "\(history.weeklyLimits.map(\.outcome.resetsAt))")
            XCTAssertEqual(week.outcome.highWaterPct, 100)
            XCTAssertEqual(week.outcome.hitLimitAt, reset.addingTimeInterval(-minute))
        }
        XCTAssertEqual(history.limitBlocks.count, 2)

        let runs = try await store.readReadingRuns(tool: .claude, account: claudeKey)
        let result = PlanCheck.evaluate(.init(tool: .claude, account: claudeKey, runs: runs,
                                              table: nil, asOf: now, calendar: utc))
        let weekly = try XCTUnwrap(result.evidence.weeks.limits.first { $0.id.isAccount && $0.id.isWeekly })
        XCTAssertEqual(weekly.runOuts.count, 2)
    }

    /// The weekly samples are read through `weekly_series`' primary key, with no sort, for one
    /// account and for an adopter whose filter adds the rows naming none (never a sample's).
    func testWeeklySamplesUseThePrimaryKey() async throws {
        let filters = [
            SQLiteStore.HistoryOwner(live: claudeKey, includesRowsWithNoAccount: false).filter,
            SQLiteStore.HistoryOwner(live: claudeKey, includesRowsWithNoAccount: true).filter,
        ]
        for filter in filters {
            let (sql, arguments) = try XCTUnwrap(SQLiteStore.weeklySamplesQuery(
                tool: .claude, since: Date(timeIntervalSince1970: 0),
                until: Date(timeIntervalSince1970: 3_600), filter: filter))
            let values = arguments.map { $0?.databaseValue ?? .null }
            let plan = try await store.withPool { pool in
                try pool.read { db in
                    try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql, arguments: StatementArguments(values))
                        .map { $0["detail"] as String? ?? "" }.joined(separator: " | ")
                }
            }
            XCTAssertTrue(plan.contains("PRIMARY KEY (tool=? AND account_key=? AND polled_at>? AND polled_at<?)"),
                          "\(filter.keys ?? []): \(plan)")
            XCTAssertFalse(plan.contains("TEMP B-TREE"), "\(filter.keys ?? []): \(plan)")
        }
        XCTAssertNil(SQLiteStore.weeklySamplesQuery(tool: .claude, since: Date(), until: Date(),
                                                    filter: .exact(.some(nil))),
                     "rows naming no account hold no sample")
    }

    /// A second both tables hold, for two accounts History reads together: the `quota_series`
    /// row is the one read, once.
    func testASecondInBothTablesIsReadOnce() async throws {
        let reset = monday.addingTimeInterval(3 * 86_400)
        let at = monday
        let noAccount = QuotaSnapshot(
            tool: .claude, primaryUsedPct: 40, primaryResetsAt: reset.addingTimeInterval(-86_400),
            primaryWindowSeconds: 18_000, secondaryUsedPct: 40, secondaryResetsAt: reset,
            secondaryWindowSeconds: nil, rateLimitReached: false, accountKey: nil)
        try await store.writePoll(snapshot: noAccount, now: at)
        try await store.writePoll(snapshot: claudeReading(weekly: 60, weeklyReset: reset), now: at)
        let owner = SQLiteStore.HistoryOwner(live: claudeKey, includesRowsWithNoAccount: true)
        let points = try await store.quotaSeriesSecondaryRange(
            tool: .claude, since: at.addingTimeInterval(-60), until: at.addingTimeInterval(60), history: owner)
        XCTAssertEqual(points.map(\.usedPct), [40])
        let own = try await store.quotaSeriesSecondaryRange(
            tool: .claude, since: at.addingTimeInterval(-60), until: at.addingTimeInterval(60),
            history: .init(live: claudeKey, includesRowsWithNoAccount: false))
        XCTAssertEqual(own.map(\.usedPct), [60], "the live account's own sample, where only its rows are read")
    }

    /// A poll 30 seconds after the weekly reset still carries the old reset at 100 %, as a poll
    /// at the boundary can. History's weekly window keeps its 98 %, with no hit; the closing it
    /// made stays a block, and names no limit.
    func testAReadingPastItsOwnResetIsNoHitAndNamesNoLimit() async throws {
        let reset = monday
        try await poll(claudeReading(weekly: 50, weeklyReset: reset, credits: .off),
                       from: reset.addingTimeInterval(-2 * 86_400))
        try await poll(claudeReading(weekly: 98, weeklyReset: reset, credits: .off),
                       from: reset.addingTimeInterval(-2 * minute))
        try await poll(claudeReading(weekly: 100, weeklyReset: reset, fiveReset: reset.addingTimeInterval(3 * 3_600),
                                     credits: .off),
                       from: reset.addingTimeInterval(30))
        try await poll(claudeReading(weekly: 2, weeklyReset: reset.addingTimeInterval(7 * 86_400), credits: .off),
                       from: reset.addingTimeInterval(10 * minute))
        let history = try await report(.claude, now: reset.addingTimeInterval(86_400))

        let week = try XCTUnwrap(history.weeklyLimits.first { $0.outcome.resetsAt == reset })
        XCTAssertEqual(week.outcome.highWaterPct, 98)
        XCTAssertNil(week.outcome.hitLimitAt)
        XCTAssertEqual(history.limitBlocks.count, 1, "access was closed: still a block")
        let block = try XCTUnwrap(history.limitBlocks.first)
        XCTAssertEqual(block.firedAt, reset.addingTimeInterval(30))
        XCTAssertNil(block.limit, "no limit the reading can prove")
        XCTAssertNil(block.windowSeconds)
    }
}
