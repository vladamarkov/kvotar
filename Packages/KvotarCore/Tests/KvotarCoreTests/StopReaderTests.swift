import XCTest
import GRDB
@testable import KvotarCore

/// The stops worked out from the runs (docs/spec/stops-and-plan-check.md, "The reader"). Every
/// sequence is a table of synthetic readings passed through the real run writer, then the reader.
final class StopReaderTests: XCTestCase {

    /// The start of a UTC hour.
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private var t0: Int { Int(base.timeIntervalSince1970) }
    private let codex = AccountKey(rawValue: "codex:synthetic-a")
    private let claudeKey = AccountKey(rawValue: "claude:synthetic")

    private var dbPath: String!
    private var store: SQLiteStore!

    override func setUpWithError() throws {
        dbPath = NSTemporaryDirectory().appending("kvotar-stops-\(UUID().uuidString).db")
        store = try SQLiteStore(path: dbPath)
    }

    override func tearDown() {
        store = nil
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + s) }
    }

    // MARK: Readings

    private let hour: TimeInterval = 3_600
    private let minute: TimeInterval = 60

    /// A Codex reading: the five-hour window and, when given, the weekly. Resets are seconds after
    /// `base`.
    private func reading(
        _ account: AccountKey? = nil, tool: Tool = .codex,
        five: Double? = 10, fiveReset: TimeInterval? = 5 * 3_600, fiveWidth: Int? = 18_000,
        weekly: Double? = nil, weeklyReset: TimeInterval? = 6 * 86_400, weeklyWidth: Int? = 604_800,
        flag: Bool? = nil, spend: Bool? = nil, extra: ExtraUsage? = nil,
        monthly: MonthlyLimit? = nil, signals: Set<ReadingProvenance.Signal> = [],
        balance: Double? = nil, plans: [PlanReading] = []
    ) -> QuotaSnapshot {
        let spent = (five ?? 0) >= 100
        return QuotaSnapshot(
            tool: tool, primaryUsedPct: five, primaryResetsAt: fiveReset.map { base + $0 },
            primaryWindowSeconds: fiveWidth, secondaryUsedPct: weekly,
            secondaryResetsAt: weekly == nil ? nil : weeklyReset.map { base + $0 },
            secondaryWindowSeconds: weekly == nil ? nil : weeklyWidth,
            rateLimitReached: flag ?? spent, extraUsage: extra, spendControlReached: spend,
            monthlyLimit: monthly, accountKey: account ?? (tool == .claude ? claudeKey : codex),
            provenance: ReadingProvenance(plans: plans, reachedSignals: signals, balance: balance))
    }

    /// A Claude reading with usage credits: enabled with room (paying once a window is spent),
    /// switched off (not paying), or absent (not reported).
    private enum Credits { case on, off, capReached, absent }

    private func claude(_ account: AccountKey? = nil,
                        five: Double = 100, fiveReset: TimeInterval = 5 * 3_600,
                        weekly: Double? = nil, weeklyReset: TimeInterval? = 6 * 86_400,
                        credits: Credits) -> QuotaSnapshot {
        let extra: ExtraUsage?
        switch credits {
        case .on: extra = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 10,
                                     currency: "USD", currencyExponent: 2)
        case .capReached: extra = ExtraUsage(isEnabled: true, monthlyLimit: 5_000,
                                             usedCredits: 50, currency: "USD",
                                             currencyExponent: 2)
        case .off: extra = ExtraUsage(isEnabled: false, currency: "USD", currencyExponent: 2)
        case .absent: extra = nil
        }
        return reading(account, tool: .claude, five: five, fiveReset: fiveReset, weekly: weekly,
                       weeklyReset: weeklyReset, weeklyWidth: nil, flag: five >= 100,
                       extra: extra)
    }

    private func write(_ snapshot: QuotaSnapshot, at offset: TimeInterval) async throws {
        try await store.writePoll(snapshot: snapshot, now: base + offset)
    }

    /// Polls every two minutes from `from` to `to`, inclusive.
    private func poll(_ snapshot: QuotaSnapshot, from: TimeInterval, to: TimeInterval? = nil) async throws {
        var at = from
        repeat {
            try await write(snapshot, at: at)
            at += 120
        } while at <= (to ?? from)
    }

    private func stops(_ account: AccountKey? = nil, tool: Tool = .codex,
                       now: TimeInterval) async throws -> [StopReader.Stop] {
        let runs = try await store.readReadingRuns(tool: tool, account: account ?? codex)
        return StopReader.stops(runs: runs, now: base + now)
    }

    private func claudeStops(now: TimeInterval) async throws -> [StopReader.Stop] {
        try await stops(claudeKey, tool: .claude, now: now)
    }

    // MARK: A clear is final

    func testAClearIsFinal() async throws {
        let month = { (used: Double, cap: Double) in
            MonthlyLimit(limitAmount: cap, usedAmount: used, remainingPercent: 0,
                         resetsAt: self.base + 20 * 86_400)
        }
        // Monthly 100/100, raised to 110 (clear), then 110/110: two stops.
        try await poll(reading(monthly: month(100, 100)), from: 0, to: 600)
        try await poll(reading(monthly: month(100, 110)), from: 720, to: 840)
        try await poll(reading(monthly: month(110, 110)), from: 960, to: 1_080)
        var found = try await stops(now: 1_200)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found.map(\.kind), [.spendControl, .spendControl])
        XCTAssertEqual(found.first?.endedAt, t0 + 720)

        // A refill under the same deadline, across a restart (a gap) and a switch away and back.
        let other = AccountKey(rawValue: "codex:synthetic-b")
        let weeklyKey = AccountKey(rawValue: "codex:synthetic-weekly")
        try await poll(reading(weeklyKey, five: nil, fiveReset: nil, weekly: 100), from: 0, to: 240)
        try await poll(reading(weeklyKey, five: nil, fiveReset: nil, weekly: 30), from: 360)
        try await poll(reading(other, five: 50), from: 480, to: 2_400)
        try await poll(reading(weeklyKey, five: nil, fiveReset: nil, weekly: 100), from: 7_200,
                       to: 7_440)
        found = try await stops(weeklyKey, now: 7_500)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[1].closings.first?.alreadyUnderWay, true)
    }

    // MARK: Change of limit

    func testAChangeOfLimitInsideAStopIsOneStop() async throws {
        // Both spent; the weekly lifted early; the five-hour still spent.
        try await poll(reading(five: 100, weekly: 100), from: 0, to: 600)
        try await poll(reading(five: 100, weekly: 60), from: 720, to: 1_200)
        // Back to the first limit as well.
        try await poll(reading(five: 100, weekly: 100), from: 1_320, to: 1_500)
        try await poll(reading(five: 20, weekly: 100, flag: false), from: 1_620, to: 1_800)
        let found = try await stops(now: 1_900)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].closings.count, 1)
        XCTAssertEqual(found[0].closings[0].length, .stillClosed)
        XCTAssertEqual(found[0].closings[0].cause.map(\.slot), ["primary", "secondary"])
        XCTAssertEqual(found[0].closings[0].named?.slot, "secondary", "the latest reset")
    }

    // MARK: Reset drift

    func testResetDriftIsOneStop() async throws {
        let r: TimeInterval = 5 * 3_600
        for (i, drift) in [0.0, 50, 100, 150, 40, -60].enumerated() {
            try await poll(reading(five: 100, fiveReset: r + drift), from: TimeInterval(i) * 240)
        }
        // A deadline moved by an hour, and a reset learned late.
        try await poll(reading(five: 100, fiveReset: r + 3_600), from: 1_680)
        try await poll(reading(five: 100, fiveReset: nil), from: 1_800)
        try await poll(reading(five: 100, fiveReset: r + 3_600), from: 1_920)
        let found = try await stops(now: 2_000)
        XCTAssertEqual(found.count, 1)
        XCTAssertGreaterThan(found[0].runIDs.count, 5)
    }

    func testTheSameWindowThirtySecondsPastItsReset() async throws {
        try await poll(reading(five: 100, fiveReset: 600), from: 0, to: 600)
        try await poll(reading(five: 100, fiveReset: 600), from: 630)
        let found = try await stops(now: 700)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].runIDs.count, 1)
    }

    func testABlockWithNoResetUntilAClearIsOneStop() async throws {
        try await poll(reading(five: 100, fiveReset: nil), from: 0, to: 3_000)
        try await poll(reading(five: 0, fiveReset: nil), from: 3_120)
        let found = try await stops(now: 3_200)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].closings[0].length, .known(seconds: 3_120))
    }

    // MARK: Gaps

    /// 5-hour spent at 9:59 with its reset at 10:00, and the new window spent at 10:06, or at
    /// 10:11 after a gap: two stops both times.
    func testANewWindowSpentAfterTheResetIsASecondStop() async throws {
        for (key, second) in [("a", 6 * minute), ("b", 11 * minute)] {
            let account = AccountKey(rawValue: "codex:gap-\(key)")
            try await poll(reading(account, five: 100, fiveReset: minute), from: 0)
            try await poll(reading(account, five: 100, fiveReset: second + 5 * hour), from: second)
            let found = try await stops(account, now: second + 60)
            XCTAssertEqual(found.count, 2, key)
            XCTAssertEqual(found[0].endedByReopening, true, key)
            XCTAssertEqual(found[0].closings[0].length, .unknown, key)
        }
    }

    /// The five-hour window passed its reset, and a weekly the earlier reading did not have is at
    /// 100 %: nothing shows it was below 100 % before, so no reopening is proven.
    func testALimitAbsentBeforeProvesNoReopening() async throws {
        try await poll(reading(five: 100, fiveReset: minute), from: 0)
        try await poll(reading(five: 5, fiveReset: 6 * minute + 5 * hour, weekly: 100),
                       from: 6 * minute)
        let found = try await stops(now: 7 * minute)
        XCTAssertEqual(found.count, 1)

        // The same with the weekly present before but its percent missing, in the same window.
        let missing = AccountKey(rawValue: "codex:missing-percent")
        let weekly = QuotaSnapshot(
            tool: .codex, primaryUsedPct: 100, primaryResetsAt: base + minute,
            primaryWindowSeconds: 18_000, secondaryUsedPct: nil,
            secondaryResetsAt: base + 6 * 86_400, secondaryWindowSeconds: 604_800,
            rateLimitReached: true, accountKey: missing)
        try await poll(weekly, from: 0)
        try await poll(reading(missing, five: 5, fiveReset: 6 * minute + 5 * hour, weekly: 100),
                       from: 6 * minute)
        let missingStops = try await stops(missing, now: 7 * minute)
        XCTAssertEqual(missingStops.count, 1)
    }

    func testAWeeklyHeldOvernightIsOneStopOfKnownLength() async throws {
        let weekly = { (reset: TimeInterval) in
            self.reading(five: nil, fiveReset: nil, weekly: 100, weeklyReset: reset)
        }
        try await poll(weekly(3 * 86_400), from: 0, to: 600)
        try await poll(weekly(3 * 86_400), from: 10 * hour, to: 10 * hour + 240)
        try await poll(reading(five: nil, fiveReset: nil, weekly: 40), from: 10 * hour + 360)
        let found = try await stops(now: 11 * hour)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].closings[0].length, .known(seconds: Int(10 * hour) + 360))
    }

    func testAReplacedWeeklyWhoseOldResetHasNotPassedIsOneStopOfUnknownLength() async throws {
        try await poll(reading(five: nil, fiveReset: nil, weekly: 100, weeklyReset: 3 * 86_400),
                       from: 0, to: 600)
        try await poll(reading(five: nil, fiveReset: nil, weekly: 100,
                               weeklyReset: 3 * 86_400 + 7 * 86_400),
                       from: 10 * hour, to: 10 * hour + 240)
        try await poll(reading(five: nil, fiveReset: nil, weekly: 40), from: 10 * hour + 360)
        let found = try await stops(now: 11 * hour)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].closings[0].length, .unknown)
    }

    func testBlockedAtNightOpenInTheMorningIsUnknown() async throws {
        try await poll(reading(five: 100, fiveReset: 20 * hour), from: 0, to: 240)
        try await poll(reading(five: 10, fiveReset: 20 * hour + 5 * hour), from: 10 * hour)
        let found = try await stops(now: 11 * hour)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].closings[0].length, .unknown)
        XCTAssertEqual(found[0].closings[0].endedAt, t0 + Int(10 * hour))
    }

    // MARK: Accounts

    func testAnotherAccountsClearEndsNothing() async throws {
        let other = AccountKey(rawValue: "codex:synthetic-b")
        try await poll(reading(five: 100), from: 0, to: 240)
        try await poll(reading(other, five: 5), from: 300)                 // under 10 minutes
        try await poll(reading(five: 100), from: 480, to: 600)
        try await poll(reading(other, five: 5), from: 700, to: 1_500)      // over 10 minutes
        try await poll(reading(five: 100), from: 1_800, to: 1_920)
        try await poll(reading(five: 0, fiveReset: 10 * hour), from: 2_040)
        let found = try await stops(now: 2_100)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].closings[0].length, .known(seconds: 2_040),
                       "the gap has the same window at 100 % on both sides")
        let theirs = try await stops(other, now: 2_100)
        XCTAssertEqual(theirs.count, 0)
    }

    func testTheUnidentifiedAccountIsAnAccountLikeAnyOther() async throws {
        try await poll(reading(.unidentified, five: 100), from: 0, to: 240)
        try await poll(reading(.unidentified, five: 0, fiveReset: 10 * hour), from: 360)
        let found = try await stops(.unidentified, now: 400)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].closings[0].length, .known(seconds: 360))
    }

    // MARK: Credits

    func testCreditsAbsentThroughoutClosesAtTheStart() async throws {
        try await poll(claude(credits: .absent), from: 0, to: 600)
        try await poll(claude(five: 0, fiveReset: 10 * hour, credits: .absent), from: 720)
        let found = try await claudeStops(now: 800)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].closings.count, 1)
        XCTAssertEqual(found[0].closings[0].length, .known(seconds: 720))
    }

    func testAbsentThenNotPayingIsOneClosing() async throws {
        try await poll(claude(fiveReset: 30 * hour, credits: .absent), from: 0, to: 600)
        try await poll(claude(fiveReset: 30 * hour, credits: .off), from: 720, to: 20 * hour)
        let found = try await claudeStops(now: 20 * hour + 60)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].closings.count, 1)
        XCTAssertEqual(found[0].closings[0].startAt, t0)
        XCTAssertEqual(found[0].closings[0].length, .stillClosed)
    }

    func testAbsentThenPayingIsOfUnknownLength() async throws {
        try await poll(claude(credits: .absent), from: 0, to: 600)
        try await poll(claude(credits: .on), from: 720, to: 840)
        let found = try await claudeStops(now: 900)
        XCTAssertEqual(found[0].closings.count, 1)
        XCTAssertEqual(found[0].closings[0].length, .unknown,
                       "with no credits reported, a paying reading proves nothing")
    }

    func testPayingAbsentCapReachedPayingOff() async throws {
        try await poll(claude(credits: .on), from: 0, to: 240)
        try await poll(claude(credits: .absent), from: 360, to: 480)
        try await poll(claude(credits: .capReached), from: 600, to: 840)
        try await poll(claude(credits: .on), from: 960, to: 1_080)
        try await poll(claude(credits: .off), from: 1_200, to: 1_320)
        let found = try await claudeStops(now: 1_380)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].closings.map(\.startAt), [t0 + 600, t0 + 1_200])
        XCTAssertEqual(found[0].closings.map(\.alreadyUnderWay), [false, false])
        XCTAssertEqual(found[0].closings[0].length, .known(seconds: 360))
        XCTAssertEqual(found[0].closings[1].length, .stillClosed)
    }

    func testOffThenAbsentThenPayingAnHourLaterIsUnknown() async throws {
        try await poll(claude(credits: .off), from: 0, to: 120)
        try await poll(claude(credits: .absent), from: 240, to: 3_600)
        try await poll(claude(credits: .on), from: 3_720)
        let found = try await claudeStops(now: 3_800)
        XCTAssertEqual(found[0].closings.count, 1)
        XCTAssertEqual(found[0].closings[0].length, .unknown)
    }

    func testOnCreditsThroughoutHasNoClosing() async throws {
        try await poll(claude(credits: .on), from: 0, to: 600)
        try await poll(claude(five: 5, fiveReset: 10 * hour, credits: .on), from: 720)
        let found = try await claudeStops(now: 800)
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found[0].continuedOnCreditsThroughout)
    }

    // MARK: Limits of a closing

    func testTheCauseIsTheFirstReadingsLimits() async throws {
        // The weekly closed access; the five-hour spent later adds no five-hour day.
        try await poll(reading(five: 40, weekly: 100, flag: true), from: 0, to: 240)
        try await poll(reading(five: 100, weekly: 100), from: 360, to: 600)
        let found = try await stops(now: 660)
        XCTAssertEqual(found[0].closings.count, 1)
        XCTAssertEqual(found[0].closings[0].cause.map(\.slot), ["secondary"])
        XCTAssertFalse(found[0].closings[0].isFiveHourClosing)
    }

    /// Credits stop at a real UTC midnight (2027-01-16 00:00). The 5-hour reads 100,100,0,100 in
    /// one sequence and 100,0,0,100 in the other, from 23:58 every two minutes: the first has a
    /// 5-hour closing at midnight, on the new day, and another later; the second only the later one.
    func testTheMidnightCreditPairDiffers() async throws {
        let midnight: TimeInterval = 57_600
        XCTAssertEqual(utcDay(base + midnight), "2027-01-16")
        let sequences: [(AccountKey, [(Double, TimeInterval, Credits)])] = [
            (AccountKey(rawValue: "claude:midnight-a"),
             [(100, midnight + 60, .on), (100, midnight + 60, .off),
              (0, midnight + 120 + 18_000, .off), (100, midnight + 120 + 18_000, .off)]),
            (AccountKey(rawValue: "claude:midnight-b"),
             [(100, midnight - 60, .on), (0, midnight + 18_000, .off),
              (0, midnight + 18_000, .off), (100, midnight + 18_000, .off)]),
        ]
        var starts: [[Int]] = []
        for (key, readings) in sequences {
            for (index, r) in readings.enumerated() {
                try await write(claude(key, five: r.0, fiveReset: r.1, credits: r.2),
                                at: midnight - 120 + TimeInterval(index) * 120)
            }
            let found = try await stops(key, tool: .claude, now: midnight + 300)
            let closings = found.flatMap(\.closings)
            XCTAssertTrue(closings.allSatisfy(\.isFiveHourClosing), key.rawValue)
            XCTAssertTrue(closings.allSatisfy {
                utcDay(Date(timeIntervalSince1970: TimeInterval($0.startAt))) == "2027-01-16"
            }, key.rawValue)
            starts.append(closings.map { $0.startAt - t0 })
        }
        XCTAssertEqual(starts, [[57_600, 57_840], [57_840]])
    }

    private func utcDay(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    func testAFlagBesideAFullWeeklyNamesTheWeeklyOnly() async throws {
        try await poll(reading(five: 0, weekly: 100, flag: true, signals: [.provider]), from: 0)
        let found = try await stops(now: 60)
        XCTAssertEqual(found[0].closings[0].cause.map(\.slot), ["secondary"])
        XCTAssertEqual(found[0].closings[0].named?.slot, "secondary")
        XCTAssertFalse(found[0].closings[0].namedFromSignal)
    }

    func testBothSpentThenOnlyTheWeeklyIsStillClosedWithItsCauseUnchanged() async throws {
        try await poll(reading(five: 100, fiveReset: 600, weekly: 100), from: 0, to: 600)
        try await poll(reading(five: nil, fiveReset: nil, weekly: 100), from: 720, to: 960)
        let found = try await stops(now: 1_000)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].closings[0].length, .stillClosed)
        XCTAssertEqual(found[0].closings[0].cause.map(\.slot), ["primary", "secondary"])
        XCTAssertTrue(found[0].closings[0].isFiveHourClosing)
    }

    func testASpendControlFlagWithNoMonthlyNamesThePrimaryAndNoFiveHourDay() async throws {
        try await poll(reading(five: 40, flag: false, spend: true), from: 0, to: 240)
        let found = try await stops(now: 300)
        XCTAssertEqual(found[0].kind, .spendControl)
        let closing = try XCTUnwrap(found[0].closings.first)
        XCTAssertEqual(closing.named?.slot, "primary")
        XCTAssertEqual(closing.named?.seconds, 18_000)
        XCTAssertTrue(closing.namedFromSignal)
        XCTAssertFalse(closing.isFiveHourClosing)
    }

    func testASpendControlFlagNamesTheMonthlyLimitWhereThereIsOne() async throws {
        let month = MonthlyLimit(limitAmount: 100, usedAmount: 40, remainingPercent: 60,
                                 resetsAt: base + 20 * 86_400)
        try await poll(reading(five: 40, flag: false, spend: true, monthly: month), from: 0)
        let found = try await stops(now: 60)
        XCTAssertEqual(found[0].closings[0].named?.slot, "monthly")
    }

    // MARK: Days

    /// One stop, two closings, each with its own length (Sunday 20 minutes, Monday 40).
    func testTwoClosingsInOneStopEachKeepTheirLength() async throws {
        let week = { (credits: Credits) in
            self.claude(five: 40, weekly: 100, weeklyReset: 3 * 86_400, credits: credits)
        }
        try await poll(week(.off), from: 0, to: 1_200)
        try await poll(week(.on), from: 1_200 + 120, to: 20 * hour)
        try await poll(week(.off), from: 20 * hour + 120, to: 20 * hour + 2_520)
        try await poll(week(.on), from: 20 * hour + 2_640)
        var found = try await claudeStops(now: 21 * hour)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].closings.map(\.length),
                       [.known(seconds: 1_320), .known(seconds: 2_520)])

        // Again, with the second still closed.
        try await store.withPool { pool in
            try pool.write { db in try db.execute(sql: "DELETE FROM reading_runs") }
        }
        try await poll(week(.off), from: 0, to: 1_200)
        try await poll(week(.on), from: 1_320, to: 20 * hour)
        try await poll(week(.off), from: 20 * hour + 120, to: 20 * hour + 2_520)
        found = try await claudeStops(now: 20 * hour + 2_600)
        XCTAssertEqual(found[0].closings.map(\.length), [.known(seconds: 1_320), .stillClosed])
    }

    // MARK: Still closed

    func testStillClosedNeedsAFreshReadingAndAResetAhead() async throws {
        try await poll(reading(five: 100, fiveReset: 2 * hour), from: 0, to: 600)
        var found = try await stops(now: 600 + 600)
        XCTAssertEqual(found[0].closings[0].length, .stillClosed)
        found = try await stops(now: 600 + 660)
        XCTAssertEqual(found[0].closings[0].length, .unknown, "the last reading is 11 minutes old")

        let early = AccountKey(rawValue: "codex:reset-passed")
        try await poll(reading(early, five: 100, fiveReset: 300), from: 0, to: 300)
        found = try await stops(early, now: 420)
        XCTAssertEqual(found[0].closings[0].length, .unknown, "its only reset has passed")
    }

    /// A closing held only by a flag or a goal: the signal in the last reading holds it, so a
    /// reading at most 10 minutes old is still closed; an older one is not.
    func testAFlagOrAGoalAloneHoldsAFreshClosingStillClosed() async throws {
        try await poll(reading(five: 40, flag: true, signals: [.provider]), from: 0, to: 600)
        var found = try await stops(now: 1_200)
        XCTAssertEqual(found[0].closings[0].length, .stillClosed, "the flag holds it")
        found = try await stops(now: 1_260)
        XCTAssertEqual(found[0].closings[0].length, .unknown, "the last reading is 11 minutes old")

        let goal = AccountKey(rawValue: "codex:goal-alone")
        try await poll(reading(goal, five: 40, flag: true, signals: [.goalDatabase],
                               balance: 0), from: 0, to: 600)
        found = try await stops(goal, now: 900)
        XCTAssertEqual(found[0].closings[0].length, .stillClosed, "the goal holds it")
    }

    // MARK: Widths

    /// Claude states no weekly width: it reads as seven days, so a new week proves a reopening.
    func testASecondaryWithNoWidthReadsAsSevenDays() async throws {
        let r1: TimeInterval = 600
        try await poll(claude(five: 10, fiveReset: 9 * hour, weekly: 100, weeklyReset: r1,
                              credits: .absent), from: 0, to: 600)
        try await poll(claude(five: 10, fiveReset: 9 * hour, weekly: 100,
                              weeklyReset: 720 + 7 * 86_400, credits: .absent), from: 720)
        let found = try await claudeStops(now: 800)
        XCTAssertEqual(found.count, 2)
    }

    func testAPrimaryWithNoWidthProvesNoNewWindow() async throws {
        try await poll(reading(five: 100, fiveReset: 600, fiveWidth: nil), from: 0, to: 600)
        try await poll(reading(five: 100, fiveReset: 720 + 5 * hour, fiveWidth: nil), from: 720)
        let found = try await stops(now: 800)
        XCTAssertEqual(found.count, 1)
    }

    /// Each reading uses its own width: a later spent primary with none cannot prove a new window,
    /// though the earlier one had a width that would.
    func testALaterPrimaryWithNoWidthBorrowsNoWidth() async throws {
        try await poll(reading(five: 100, fiveReset: 600), from: 0, to: 540)
        try await poll(reading(five: 100, fiveReset: 600 + 5 * hour, fiveWidth: nil), from: 900)
        let found = try await stops(now: 960)
        XCTAssertEqual(found.count, 1)
    }

    /// With no width on either side and a deadline that moved, whether one window held across a
    /// long gap is unknown: the gap is not bridged and the length is unknown.
    func testAnUnknownWindowBridgesNoLongGap() async throws {
        try await poll(reading(five: 100, fiveReset: 600, fiveWidth: nil), from: 0, to: 540)
        try await poll(reading(five: 100, fiveReset: 36_540 + 5 * hour, fiveWidth: nil),
                       from: 36_540)
        try await poll(reading(five: 0, fiveReset: 36_540 + 5 * hour, fiveWidth: nil),
                       from: 36_660)
        let found = try await stops(now: 36_700)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].closings[0].length, .unknown)
    }

    /// The same deadline is the same window, with or without a width.
    func testTheSameDeadlineBridgesALongGapWithNoWidth() async throws {
        try await poll(reading(five: 100, fiveReset: 9 * hour, fiveWidth: nil), from: 0, to: 540)
        try await poll(reading(five: 100, fiveReset: 9 * hour + 30, fiveWidth: nil), from: 3_600)
        try await poll(reading(five: 0, fiveReset: 14 * hour, fiveWidth: nil), from: 3_720)
        let found = try await stops(now: 3_800)
        XCTAssertEqual(found[0].closings[0].length, .known(seconds: 3_720))
    }

    func testALimitPastItsResetThatStillSays100EndsTheStop() async throws {
        try await poll(reading(five: 100, fiveReset: 600), from: 0, to: 600)
        try await poll(reading(five: 100, fiveReset: 600, flag: true), from: 720)
        let found = try await stops(now: 800)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].endedAt, t0 + 720)
        XCTAssertEqual(found[0].closings[0].length, .known(seconds: 720))
    }

    // MARK: Clock

    func testAClockThatWentBackMakesTheLengthUnknown() async throws {
        // Back inside a closing.
        let inside = AccountKey(rawValue: "codex:clock-inside")
        try await poll(reading(inside, five: 100), from: 600, to: 900)
        try await poll(reading(inside, five: 100), from: 300, to: 1_200)   // back, then caught up
        try await poll(reading(inside, five: 0, fiveReset: 10 * hour), from: 1_320)
        var found = try await stops(inside, now: 1_400)
        XCTAssertEqual(found[0].closings[0].length, .unknown)

        // At its end.
        let atEnd = AccountKey(rawValue: "codex:clock-end")
        try await poll(reading(atEnd, five: 100), from: 600, to: 900)
        try await poll(reading(atEnd, five: 0, fiveReset: 10 * hour), from: 780)
        found = try await stops(atEnd, now: 1_000)
        XCTAssertEqual(found[0].closings[0].length, .unknown)
    }

    /// A reading from the future (the clock was corrected back) is not fresh: a negative age is
    /// never 10 minutes or less.
    func testAReadingFromTheFutureIsNotStillClosed() async throws {
        try await poll(reading(five: 100, fiveReset: 4 * hour), from: 2 * hour)
        let found = try await stops(now: hour)
        XCTAssertEqual(found[0].closings[0].length, .unknown)
    }

    /// The evidence that access was closed was read before a clock went back; the readings after
    /// it say nothing about credits. It does not hold the closing still closed.
    func testARollbackAfterTheEvidenceIsNotStillClosed() async throws {
        try await poll(claude(fiveReset: 5 * hour, credits: .off), from: 600, to: 900)
        try await poll(claude(fiveReset: 5 * hour, credits: .absent), from: 300, to: 840)
        let found = try await claudeStops(now: 1_000)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].closings[0].length, .unknown)
    }

    // MARK: What Part B reads from the runs

    /// The monthly limit reached in two real months in a row: spent from 23:50 on 31 January to the
    /// reset at 1 February 00:00 UTC, and again from 00:02. A later reset after the old one passed
    /// is a new window, so two Spend control stops, one starting in each month.
    func testTwoMonthsInARow() async throws {
        let february: TimeInterval = 1_440_000            // 2027-02-01 00:00 UTC
        let march: TimeInterval = 3_859_200               // 2027-03-01 00:00 UTC
        let month = { (reset: TimeInterval) in
            MonthlyLimit(limitAmount: 100, usedAmount: 100, remainingPercent: 0,
                         resetsAt: self.base + reset)
        }
        try await poll(reading(five: 10, fiveReset: february + 3_600, monthly: month(february)),
                       from: february - 600, to: february - 120)
        try await poll(reading(five: 10, fiveReset: february + 3_600, monthly: month(march)),
                       from: february + 120, to: february + 600)
        let found = try await stops(now: february + 660)
        XCTAssertEqual(found.map(\.kind), [.spendControl, .spendControl])
        XCTAssertEqual(found.map(\.closings.count), [1, 1])
        XCTAssertEqual(found.map { utcDay(Date(timeIntervalSince1970: TimeInterval($0.startAt))) },
                       ["2027-01-31", "2027-02-01"])
    }

    /// A weekly at 100 % with no reset is kept as sent, spent, with and without a primary beside it.
    func testAWeeklyWithNoReset() async throws {
        let withPrimary = AccountKey(rawValue: "codex:weekly-primary")
        try await poll(reading(withPrimary, five: 10, weekly: 100, weeklyReset: nil), from: 0)
        let alone = AccountKey(rawValue: "codex:weekly-alone")
        try await poll(reading(alone, five: nil, fiveReset: nil, fiveWidth: nil, weekly: 100,
                               weeklyReset: nil), from: 0)
        for key in [withPrimary, alone] {
            let runs = try await store.readReadingRuns(tool: .codex, account: key)
            let weekly = try XCTUnwrap(runs.first?.limits.first { $0.slot == "secondary" },
                                       key.rawValue)
            XCTAssertEqual(weekly.first, ReadingRun.Point(percent: 100, reset: nil), key.rawValue)
            XCTAssertTrue(weekly.spent, key.rawValue)
            let found = try await stops(key, now: 60)
            XCTAssertEqual(found.first?.closings.first?.cause.map(\.slot), ["secondary"],
                           key.rawValue)
        }
        let aloneRuns = try await store.readReadingRuns(tool: .codex, account: alone)
        XCTAssertEqual(aloneRuns.first?.limits.map(\.slot), ["secondary"], "no primary invented")
    }

    /// A weekly absent from :30, or from :45, then polled every two minutes for a full day and read
    /// back the next day at :35: every run from the absence on, across each UTC hour, holds no
    /// weekly, the runs leave no gap, and the two are told apart to the poll.
    func testALimitAbsentFromHalfPastOrQuarterTo() async throws {
        let nextDay: TimeInterval = 86_400 + 35 * minute
        var lastSeen: [Int] = []
        var goneFrom: [Int] = []
        for minuteGone in [30, 45] {
            let key = AccountKey(rawValue: "codex:absent-\(minuteGone)")
            let gone = TimeInterval(minuteGone) * minute
            try await poll(reading(key, five: 10, fiveReset: 2 * 86_400, weekly: 40),
                           from: 0, to: gone - 120)
            try await poll(reading(key, five: 10, fiveReset: 2 * 86_400), from: gone, to: nextDay)
            let runs = try await store.readReadingRuns(tool: .codex, account: key)
            XCTAssertEqual(runs.first?.limits.map(\.slot), ["primary", "secondary"])
            XCTAssertTrue(runs.dropFirst().allSatisfy { $0.limits.map(\.slot) == ["primary"] })
            XCTAssertGreaterThanOrEqual(runs.count, 25, "a new UTC hour starts a run")
            let absent = Array(runs.dropFirst())
            for (a, b) in zip(absent, absent.dropFirst()) { XCTAssertEqual(b.firstAt - a.lastAt, 120) }
            XCTAssertGreaterThan(runs.last!.lastAt - t0, Int(nextDay) - 120)
            lastSeen.append(runs[0].lastAt - t0)
            goneFrom.append(runs[1].firstAt - t0)
        }
        XCTAssertEqual(lastSeen, [1_680, 2_520])
        XCTAssertEqual(goneFrom, [1_800, 2_700])
    }

    /// Plan A with a weekly, then plan B without one, and the reverse: each run keeps its plan
    /// reading beside the limits it came with.
    func testAPlanWithAWeeklyAndOneWithout() async throws {
        let at = base
        let a = [PlanReading(source: .codexAccount, readAt: at, word: "plan-a")]
        let b = [PlanReading(source: .codexAccount, readAt: at, word: "plan-b")]
        for (name, order) in [("ab", [(a, true), (b, false)]), ("ba", [(b, false), (a, true)])] {
            let key = AccountKey(rawValue: "codex:plans-\(name)")
            try await poll(reading(key, five: 10, weekly: order[0].1 ? 40 : nil, plans: order[0].0),
                           from: 0, to: 240)
            try await poll(reading(key, five: 10, weekly: order[1].1 ? 40 : nil, plans: order[1].0),
                           from: 360, to: 600)
            let runs = try await store.readReadingRuns(tool: .codex, account: key)
            XCTAssertEqual(runs.map { $0.plans.map(\.fields.word) },
                           order.map { [$0.0[0].word] }, name)
            XCTAssertEqual(runs.map { $0.limits.contains { $0.slot == "secondary" } },
                           order.map(\.1), name)
        }
    }

    func testTheFactsPartBReads() async throws {
        // A flag below the cap is not a reach; the monthly limit at 100 % is.
        let month = { (used: Double, cap: Double) in
            MonthlyLimit(limitAmount: cap, usedAmount: used, remainingPercent: 0,
                         resetsAt: self.base + 20 * 86_400)
        }
        try await poll(reading(five: 10, spend: true, monthly: month(80, 100)), from: 0)
        try await poll(reading(five: 10, monthly: month(100, 100)), from: 120)
        try await poll(reading(five: 10, monthly: month(100, 120)), from: 240)   // raised
        try await poll(reading(five: 10, monthly: month(120, 120)), from: 360)   // again, same hour
        let runs = try await store.readReadingRuns(tool: .codex, account: codex)
        let reached = runs.filter { run in
            run.limits.contains { $0.slot == "monthly" && $0.spent }
        }
        XCTAssertEqual(reached.map(\.monthlyCap), [100, 120])
        XCTAssertEqual(runs.first?.signals, [.spendControl])
        XCTAssertEqual(runs.first?.spentAccountLimits.isEmpty, true)

        // A goal alone with a balance, and the provider's flag with a balance.
        let goal = AccountKey(rawValue: "codex:goal")
        try await poll(reading(goal, five: 10, flag: true, signals: [.goalDatabase],
                               balance: 12.5), from: 0)
        try await poll(reading(goal, five: 10, flag: true, signals: [.goalDatabase, .provider],
                               balance: 12.5), from: 120)
        let goalRuns = try await store.readReadingRuns(tool: .codex, account: goal)
        XCTAssertEqual(goalRuns.map(\.signals), [[.goal], [.goal, .provider]])
        XCTAssertEqual(goalRuns.map(\.balanceLast), [12.5, 12.5])

        // A seven-day primary is the weekly limit.
        let seven = AccountKey(rawValue: "codex:seven")
        try await poll(reading(seven, five: 100, fiveReset: 3 * 86_400, fiveWidth: 604_800), from: 0)
        let sevenStops = try await stops(seven, now: 60)
        XCTAssertEqual(sevenStops[0].closings[0].cause.map(\.isSevenDay), [true])
        XCTAssertEqual(sevenStops[0].closings[0].cause.map(\.isFiveHour), [false])

        // A model filling while the account stays clear, with the account's percents beside it.
        let modelKey = AccountKey(rawValue: "codex:model")
        let model = { (used: Double) in
            QuotaSnapshot(tool: .codex, primaryUsedPct: 12, primaryResetsAt: self.base + 9_000,
                          primaryWindowSeconds: 18_000, secondaryUsedPct: nil,
                          secondaryResetsAt: nil, rateLimitReached: false,
                          additionalRateLimits: [AdditionalRateLimit(
                            id: "m", name: "M", usedPercent: used, resetsAt: self.base + 9_000,
                            primaryWindowSeconds: 18_000)],
                          accountKey: modelKey)
        }
        try await poll(model(90), from: 0)
        try await poll(model(100), from: 120)
        let modelRuns = try await store.readReadingRuns(tool: .codex, account: modelKey)
        XCTAssertEqual(modelRuns.map(\.blocked), [false, false])
        XCTAssertEqual(modelRuns.last?.limits.map(\.last.percent), [12, 100])
        let modelStops = try await stops(modelKey, now: 200)
        XCTAssertEqual(modelStops.count, 0)
    }
}
