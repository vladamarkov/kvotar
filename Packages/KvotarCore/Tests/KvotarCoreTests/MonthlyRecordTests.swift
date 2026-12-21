import XCTest
@testable import KvotarCore

/// Months, the amount and this month's credits (docs/spec/stops-and-plan-check.md, rules 2 and 9,
/// "The amount", "Credit spend changes the advice"), through the real run writer.
final class MonthlyRecordTests: PlanCheckTestCase {

    /// Seconds after `base` of a UTC instant in 2027.
    private func utc(_ month: Int, _ dayOfMonth: Int, _ h: Int = 0, _ second: Int = 0,
                     year: Int = 2027) -> TimeInterval {
        let date = MonthlyRecord.utc.date(from: DateComponents(
            year: year, month: month, day: dayOfMonth, hour: h, second: second))!
        return date.timeIntervalSince(base)
    }

    private func monthly(_ used: Double, cap: Double = 1_000, reset: TimeInterval,
                         unit: QuotaUnit = .credits) -> MonthlyLimit {
        MonthlyLimit(limitAmount: cap, usedAmount: used, remainingPercent: 0,
                     resetsAt: base + reset, unit: unit)
    }

    private func codexMonth(_ readings: [(TimeInterval, Double)], cap: Double = 1_000,
                            reset: TimeInterval, account: AccountKey? = nil) async throws {
        for (at, used) in readings {
            try await write(codex(plan: "business", account: account,
                                  monthly: monthly(used, cap: cap, reset: reset), at: at), at: at)
        }
    }

    private func record(_ tool: Tool = .codex, _ account: AccountKey? = nil, asOf: TimeInterval,
                        shared: Bool = false) async throws -> MonthlyRecord {
        let r = try await runs(tool, account)
        let plan = PlanOnRecord.read(runs: r, tool: tool, table: table, asOf: date(asOf))
        return MonthlyRecord.read(runs: r, record: plan, tool: tool, asOf: date(asOf), shared: shared)
    }

    /// September and October reached, the use seen growing on two days of each.
    private func septemberAndOctober() async throws {
        try await codexMonth([(utc(9, 5), 100), (utc(9, 10), 400), (utc(9, 20), 1_000)],
                             reset: utc(10, 1))
        try await codexMonth([(utc(10, 5), 100), (utc(10, 10), 400), (utc(10, 20), 1_000)],
                             reset: utc(11, 1))
    }

    func testMonthsInARowThisMonthOrLast() async throws {
        try await septemberAndOctober()
        var found = try await record(asOf: utc(11, 30))
        XCTAssertEqual(found.inARow?.map(\.reset), [time(utc(10, 1)), time(utc(11, 1))])
        XCTAssertEqual(found.inARow?.first?.start, time(utc(9, 1)))
        // Seen on 1 December, October is two months back.
        found = try await record(asOf: utc(12, 1, 12))
        XCTAssertNil(found.inARow)
        // 1 December 00:00 exactly is already too late; a second before is not.
        found = try await record(asOf: utc(12, 1))
        XCTAssertNil(found.inARow)
        found = try await record(asOf: utc(12, 1) - 1)
        XCTAssertNotNil(found.inARow)
    }

    func testAResetOnTheFirstOfAugustNamesJuly() async throws {
        try await codexMonth([(utc(7, 20), 1_000)], reset: utc(8, 1))
        let found = try await record(asOf: utc(7, 25))
        XCTAssertEqual(found.months.first?.start, time(utc(7, 1)))
        XCTAssertEqual(found.months.first?.reachedAt, time(utc(7, 20)))
    }

    func testAResetASecondLateIsTheSameMonth() async throws {
        try await codexMonth([(utc(9, 10), 400)], reset: utc(10, 1))
        try await codexMonth([(utc(9, 20), 1_000)], reset: utc(10, 1, 0, 1))
        let found = try await record(asOf: utc(9, 25))
        XCTAssertEqual(found.months.count, 1)
        XCTAssertEqual(found.months.first?.reachedAt, time(utc(9, 20)))
    }

    func testANewCapInOneMonthIsStillOneMonth() async throws {
        try await codexMonth([(utc(10, 5), 900), (utc(10, 10), 1_000)], reset: utc(11, 1))
        try await codexMonth([(utc(10, 12), 1_000), (utc(10, 20), 1_500)], cap: 1_500,
                             reset: utc(11, 1))
        let found = try await record(asOf: utc(10, 25))
        XCTAssertEqual(found.months.count, 1)
        XCTAssertEqual(found.months.first?.reachedAt, time(utc(10, 10)), "the first reach")
        XCTAssertEqual(found.rises, [.init(at: time(utc(10, 12)), from: 1_000, to: 1_500)])
        XCTAssertFalse(found.onSchedule, "one rise is an adjustment")
    }

    func testASchedule() {
        let month = TimeInterval(30 * 86_400)
        func rise(_ at: TimeInterval, _ by: Double = 100) -> MonthlyRecord.Rise {
            .init(at: Int(at), from: 1_000, to: 1_000 + by)
        }
        XCTAssertTrue(MonthlyRecord.schedule([rise(0), rise(month)]), "two equal rises")
        XCTAssertFalse(MonthlyRecord.schedule([rise(0), rise(month, 200)]))
        XCTAssertTrue(MonthlyRecord.schedule([rise(0), rise(month), rise(2 * month + 3_600)]))
        XCTAssertFalse(MonthlyRecord.schedule([rise(0), rise(month), rise(2 * month + 3 * 86_400)]),
                       "three, unevenly spaced")
        XCTAssertFalse(MonthlyRecord.schedule([rise(0)]))
    }

    func testTheAmount() async throws {
        try await septemberAndOctober()
        let found = try await record(asOf: utc(11, 30))
        // October: 1 000 by the 20th, 19 days in, a 31-day month.
        let amount = try XCTUnwrap(found.amount)
        XCTAssertEqual(amount.basis.monthReset, time(utc(11, 1)))
        XCTAssertEqual(amount.basis.pace, 1_000 / 19.0 * 31, accuracy: 1e-6)
        XCTAssertEqual(amount.value, 1_700)
        XCTAssertNil(amount.currency, "Codex stays in credits")
        XCTAssertEqual(amount.currentLimit, 1_000)

        let shared = try await record(asOf: utc(11, 30), shared: true)
        XCTAssertNil(shared.amount)
        XCTAssertEqual(shared.noAmount, .shared)
    }

    func testRounding() {
        XCTAssertEqual(MonthlyRecord.rounded(120), 150)
        XCTAssertEqual(MonthlyRecord.rounded(150), 150)
        XCTAssertEqual(MonthlyRecord.rounded(290), 300)
        XCTAssertEqual(MonthlyRecord.rounded(301), 400)
        XCTAssertEqual(MonthlyRecord.rounded(1_631.6), 1_700)
    }

    func testOneDayOfUseGivesNoAmount() async throws {
        try await codexMonth([(utc(9, 20), 1_000)], reset: utc(10, 1))
        try await codexMonth([(utc(10, 5), 100), (utc(10, 5, 6), 1_000)], reset: utc(11, 1))
        let found = try await record(asOf: utc(11, 10))
        XCTAssertNotNil(found.inARow)
        XCTAssertNil(found.amount)
        XCTAssertEqual(found.noAmount, .growthNotSeen)
    }

    /// A pace that ended at noon on the 1st: a rise the next day, after the reading the amount
    /// rests on, is no second day of growth.
    func testGrowthIsSeenOnlyUpToTheReadingTheAmountRestsOn() async throws {
        func reading(_ at: TimeInterval, _ used: Double, cap: Double, reset: TimeInterval) async throws {
            let limit = MonthlyLimit(limitAmount: cap, usedAmount: used,
                                     remainingPercent: Int(max(0, (cap - used) / cap * 100)),
                                     resetsAt: base + reset)
            try await write(codex(plan: "business", monthly: limit, at: at), at: at)
        }
        for (at, used) in [(utc(2, 5), 30.0), (utc(2, 10), 60), (utc(2, 20), 100)] {
            try await reading(at, used, cap: 100, reset: utc(3, 1))
        }
        try await reading(utc(3, 1, 0, 60), 0.0, cap: 100, reset: utc(4, 1))
        try await reading(utc(3, 1, 12), 100, cap: 100, reset: utc(4, 1))
        try await reading(utc(3, 2, 6), 110, cap: 200, reset: utc(4, 1))
        let found = try await record(asOf: utc(3, 3))
        XCTAssertNotNil(found.inARow)
        XCTAssertNil(found.amount)
        XCTAssertEqual(found.noAmount, .growthNotSeen)
    }

    // MARK: Claude's minor units

    private func claudeMonth(_ readings: [(TimeInterval, Double, MonthlyUnitsSent?)],
                             reset: TimeInterval, account: AccountKey) async throws {
        for (at, used, units) in readings {
            let limit = monthly(used, cap: 100_000, reset: reset,
                                unit: .money(currency: "USD", exponent: 2))
            try await write(claude(five: nil, credential: "enterprise", monthly: limit, units: units,
                                   account: account, at: at), at: at)
        }
    }

    func testMinorUnitsAndUnitsAsSent() async throws {
        let sent = MonthlyUnitsSent(currency: "USD", exponent: 2)
        let a = AccountKey(rawValue: "claude:synthetic-units")
        try await claudeMonth([(utc(9, 5), 10_000, sent), (utc(9, 10), 40_000, sent),
                               (utc(9, 20), 100_000, sent)], reset: utc(10, 1), account: a)
        try await claudeMonth([(utc(10, 5), 10_000, sent), (utc(10, 10), 40_000, sent),
                               (utc(10, 20), 100_000, sent)], reset: utc(11, 1), account: a)
        var found = try await record(.claude, a, asOf: utc(11, 10))
        XCTAssertEqual(found.inARow?.last?.resetAssumed, true)
        let amount = try XCTUnwrap(found.amount)
        XCTAssertEqual(amount.currentLimit, 1_000, "100 000 cents")
        XCTAssertEqual(amount.value, 1_700)
        XCTAssertEqual(amount.currency, "USD")

        // The same, with the units missing on the reading the amount rests on.
        let b = AccountKey(rawValue: "claude:synthetic-units-missing")
        try await claudeMonth([(utc(9, 5), 10_000, sent), (utc(9, 10), 40_000, sent),
                               (utc(9, 20), 100_000, sent)], reset: utc(10, 1), account: b)
        try await claudeMonth([(utc(10, 5), 10_000, sent), (utc(10, 10), 40_000, sent),
                               (utc(10, 20), 100_000, MonthlyUnitsSent(currency: "USD", exponent: nil))],
                              reset: utc(11, 1), account: b)
        found = try await record(.claude, b, asOf: utc(11, 10))
        XCTAssertNotNil(found.inARow)
        XCTAssertNil(found.amount)
        XCTAssertEqual(found.noAmount, .unitsNotSent)
    }

    /// A rise counts only between two readings that both carry the units as sent: 0 and 500
    /// with none, then 1 000 with them the next day, is no second day of growth.
    func testARiseNeedsTheUnitsAtBothEnds() async throws {
        let sent = MonthlyUnitsSent(currency: "USD", exponent: 2)
        let a = AccountKey(rawValue: "claude:synthetic-units-rise")
        try await claudeMonth([(utc(9, 5), 10_000, sent), (utc(9, 10), 40_000, sent),
                               (utc(9, 20), 100_000, sent)], reset: utc(10, 1), account: a)
        try await claudeMonth([(utc(10, 1, 1), 0, nil), (utc(10, 1, 6), 50_000, nil),
                               (utc(10, 2), 100_000, sent)], reset: utc(11, 1), account: a)
        let found = try await record(.claude, a, asOf: utc(10, 3))
        XCTAssertNotNil(found.inARow)
        XCTAssertNil(found.amount)
        XCTAssertEqual(found.noAmount, .growthNotSeen)
    }

    /// Rises in euros prove nothing about a meter read in dollars: the higher limit is asked
    /// for, with no amount.
    func testARiseNeedsTheUnitsTheAmountIsIn() async throws {
        let usd = MonthlyUnitsSent(currency: "USD", exponent: 2)
        let eur = MonthlyUnitsSent(currency: "EUR", exponent: 2)
        let a = AccountKey(rawValue: "claude:synthetic-units-currency")
        try await claudeMonth([(utc(9, 5), 10_000, usd), (utc(9, 10), 40_000, usd),
                               (utc(9, 20), 100_000, usd)], reset: utc(10, 1), account: a)
        try await claudeMonth([(utc(10, 1, 1), 0, eur), (utc(10, 1, 6), 25_000, eur),
                               (utc(10, 2), 50_000, eur), (utc(10, 3, 1), 100_000, usd)],
                              reset: utc(11, 1), account: a)
        let found = try await record(.claude, a, asOf: utc(10, 4))
        XCTAssertNotNil(found.inARow)
        XCTAssertNil(found.amount)
        XCTAssertEqual(found.noAmount, .growthNotSeen)
    }

    // MARK: Credits

    private func credits(_ used: Decimal?, cached: Bool = false, organization: Bool = false,
                         at: TimeInterval, account: AccountKey) async throws {
        let extra = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: used,
                               currency: "USD", usedCreditsIsCached: cached,
                               managedByOrganization: organization, currencyExponent: 2)
        try await write(claude(five: L(20, at + 5 * hour), extra: extra, account: account, at: at),
                        at: at)
    }

    func testThisMonthsCreditSpend() async throws {
        let a = AccountKey(rawValue: "claude:synthetic-credits")
        try await credits(12, at: 0, account: a)
        try await credits(18.5, at: day, account: a)
        var found = try await record(.claude, a, asOf: day + 5 * 60)
        XCTAssertEqual(found.creditsThisMonth, .init(amount: 18.5, currency: "USD", at: time(day)))
        XCTAssertEqual(found.creditFigures.map(\.amount), [12, 18.5], "earlier figures are dated facts")
        XCTAssertEqual(found.creditRises, [time(day)])
        // Older than 10 minutes: no live figure.
        found = try await record(.claude, a, asOf: day + 11 * 60)
        XCTAssertNil(found.creditsThisMonth)

        // A cached figure after it is not live.
        try await credits(30, cached: true, at: 2 * day, account: a)
        found = try await record(.claude, a, asOf: 2 * day + 60)
        XCTAssertNil(found.creditsThisMonth)

        // The organization's credits are never this account's spend.
        let b = AccountKey(rawValue: "claude:synthetic-org-credits")
        try await credits(40, organization: true, at: 0, account: b)
        found = try await record(.claude, b, asOf: 60)
        XCTAssertNil(found.creditsThisMonth)
        XCTAssertTrue(found.creditFigures.isEmpty)

        // Two figures in one day, $0 then $15: kept as the day's last, and still a rise.
        let d = AccountKey(rawValue: "claude:synthetic-credits-one-day")
        try await credits(0, at: 0, account: d)
        try await credits(15, at: 2 * 60, account: d)
        found = try await record(.claude, d, asOf: 3 * 60)
        XCTAssertEqual(found.creditFigures.map(\.amount), [15])
        XCTAssertEqual(found.creditReadings.map(\.amount), [0, 0, 15, 15],
                       "spending is cut from each run's first and last figures, as read")
        XCTAssertEqual(found.creditRises, [time(2 * 60)])

        // No live reading at all: no manager is known, so nothing counts.
        let c = AccountKey(rawValue: "claude:synthetic-no-credits")
        try await write(claude(five: L(20, 5 * hour), account: c, at: 0), at: 0)
        found = try await record(.claude, c, asOf: 60)
        XCTAssertNil(found.creditsThisMonth)
    }
}
