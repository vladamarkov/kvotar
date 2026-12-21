import XCTest
import GRDB
@testable import KvotarCore

/// Where two rules, or a rule and a record, meet (docs/spec/stops-and-plan-check.md, "What is
/// counted" and "The conclusion"): one fixture each, through the real run writer.
final class PlanCheckCollisionTests: PlanCheckRuleTestCase {

    /// One short stop is `This plan fits`, not `No recurring pattern yet`.
    func testAShortStopIsNotNoPattern() async throws {
        try await history(to: end)
        try await fiveHourStop(at: 55 * day + 9 * hour, minutes: 20)
        let found = try await check()
        XCTAssertEqual(found.evidence.stops.count, 1)
        XCTAssertEqual(found.conclusion, .fits)
    }

    /// The weekly at 100 % and a saved reset used on it, in one week, mark that week once: it ran
    /// out, the first mark that fits. One week is not rule 3.
    func testARunOutAndARescueInOneWeekAreOneWeek() async throws {
        let d = deadline(week: 1)
        let at = d - 3 * day + 2 * hour
        try await history(to: end)
        var t = at
        while t <= at + 20 * minute {
            try await write(codex(five: L(5, at + 5 * hour), weekly: L(100, d),
                                  saved: SavedResets(count: 3, complete: true), at: t), at: t)
            t += 5 * minute
        }
        try await write(codex(five: L(5, at + 5 * hour), weekly: L(0, d),
                              saved: SavedResets(count: 2, complete: true), at: at + 22 * minute),
                        at: at + 22 * minute)
        let found = try await check()
        let weekly = found.evidence.weeks.limits.first { $0.id.isAccount && $0.id.isWeekly }!
        XCTAssertEqual(weekly.weeks.compactMap(\.mark), [.ranOut])
        XCTAssertEqual(found.evidence.weeks.earlyResets.first?.rescue, .proven)
        XCTAssertEqual(found.conclusion, .noPattern(seen: [.stops(1), .weeklyRunOutWeeks(1)]))
    }

    /// Two weeks that each ran out prove rule 3 though neither was watched.
    func testTwoPartlyWatchedWeeksProveRule3() async throws {
        try await history(to: end, every: 13 * hour)
        try await weeklyRunOut(before: deadline(week: 0))
        try await weeklyRunOut(before: deadline(week: 1))
        let found = try await check()
        XCTAssertLessThan(found.evidence.watchedWeeks.count, 2)
        XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
    }

    /// Credits pay from 23:30, stop at 00:20 and resume at 00:50: one stop, which began the day
    /// before, and one closing of 30 minutes that belongs to the day access closed.
    func testCreditsStoppingAndResuming() async throws {
        let paying = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 10,
                                currency: "USD", currencyExponent: 2)
        // The cap is in minor units, the credits used in major ones.
        let capped = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 50,
                                currency: "USD", currencyExponent: 2)
        let raised = ExtraUsage(isEnabled: true, monthlyLimit: 10_000, usedCredits: 50,
                                currency: "USD", currencyExponent: 2)
        let midnight = 51 * day
        let reset = midnight + 70 * minute
        try await history(.claude, to: end, plan: "pro",
                          skip: { t in t > midnight - hour && t < midnight + 2 * self.hour })
        var t = midnight - 30 * minute
        while t < reset {
            let extra = t < midnight + 20 * minute ? paying : t < midnight + 50 * minute ? capped : raised
            try await write(claude(five: L(100, reset), weekly: L(10, weeklyReset(t)), credential: "pro",
                                   extra: extra, at: t), at: t)
            t += 5 * minute
        }
        try await write(claude(five: L(0, reset + 5 * hour), weekly: L(10, weeklyReset(t)),
                               credential: "pro", extra: raised, at: reset + minute),
                        at: reset + minute)
        let found = try await check(tool: .claude)
        XCTAssertEqual(found.evidence.stops.count, 1)
        XCTAssertEqual(found.evidence.stops.first?.startAt, time(midnight - 30 * minute))
        XCTAssertEqual(found.evidence.closings.map(\.startAt), [time(midnight + 20 * minute)])
        XCTAssertEqual(found.evidence.closings.first?.length, .known(seconds: 30 * 60))
        XCTAssertEqual(found.evidence.fiveHourDays, 1)
        XCTAssertTrue(found.evidence.onCredits.isEmpty)
        XCTAssertEqual(found.conclusion, .fits)
    }

    /// One raise of the monthly limit between two months that reached it is an adjustment, not a
    /// schedule: rule 2.
    func testARaisedMonthlyLimitIsNotASchedule() async throws {
        let feb1 = offset(2, 1)
        let until = offset(3, 1) + 9 * day
        let account = try await monthlyAccount("raised", caps: { $0 < feb1 ? 1_000 : 1_100 },
                                               until: until)
        let found = try await check(account, asOf: until)
        XCTAssertEqual(found.evidence.monthly.rises.count, 1)
        XCTAssertFalse(found.evidence.monthly.onSchedule)
        XCTAssertEqual(found.conclusion, .monthlyKeepsRunningOut(shared: false))
    }

    /// A model at 40 % leaves no room to spare, though the account's own limits stay low.
    func testAModelAt40PercentAgainstRoomToSpare() async throws {
        try await history(to: end, models: { t in [M(key: "m1", used: 40, reset: self.weeklyReset(t))] })
        var found = try await check()
        XCTAssertEqual(found.conclusion, .fits)

        let low = AccountKey(rawValue: "codex:synthetic-model-low")
        try await history(to: end, account: low,
                          models: { t in [M(key: "m1", used: 20, reset: self.weeklyReset(t))] })
        found = try await check(low)
        XCTAssertEqual(found.conclusion, .roomToSpare(.toSpare))
    }

    /// Three 5-hour closings on three days, the middle one in an hour two sources disagree on the
    /// plan: it is left out, so two days, not rule 4.
    func testTwoStopsWithADisputedHourBetween() async throws {
        try await history(to: end)
        try await fiveHourStop(at: 50 * day + 9 * hour, minutes: 20)
        try await fiveHourStop(at: 56 * day + 9 * hour, minutes: 20)
        let at = 53 * day + 9 * hour
        var t = at
        while t < at + 20 * minute {
            let other = PlanReading(source: .codexRateLimits, readAt: base + t, word: "pro")
            try await write(codex(five: L(100, at + 20 * minute), weekly: L(10, weeklyReset(t)),
                                  otherPlans: [other], at: t), at: t)
            t += 5 * minute
        }
        try await write(codex(five: L(0, at + 21 * minute + 5 * hour), weekly: L(10, weeklyReset(t)),
                              at: at + 21 * minute), at: at + 21 * minute)
        let found = try await check()
        XCTAssertTrue(found.plan.isDisputed(time(at)))
        XCTAssertEqual(found.evidence.closings.count, 2)
        XCTAssertEqual(found.evidence.fiveHourDays, 2)
        XCTAssertEqual(found.conclusion, .noPattern(seen: [.stops(2), .fiveHourDays(2)]))
    }

    /// A closing that began before the last 30 days is not counted, though it ended inside them.
    func testAPeriodThatStartsInsideABlock() async throws {
        let periodStart = end - 30 * day
        try await history(to: end, skip: { t in abs(t - periodStart) < 2 * self.hour })
        try await fiveHourStop(at: periodStart - 20 * minute, minutes: 40)
        let found = try await check()
        XCTAssertTrue(found.evidence.stops.isEmpty)
        XCTAssertTrue(found.evidence.closings.isEmpty)
        XCTAssertEqual(found.conclusion, .fits)
    }

    /// Two closings of 35 minutes in one stop, credits paying between them, add up to over an
    /// hour: rule 10, not rule 15.
    func testTwo35MinuteClosingsInOneStop() async throws {
        let on = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 10, currency: "USD",
                            currencyExponent: 2)
        let off = ExtraUsage(isEnabled: false, monthlyLimit: nil, usedCredits: nil, currency: nil,
                             currencyExponent: nil)
        let at = 55 * day + 9 * hour
        let reset = at + 100 * minute
        try await history(.claude, to: end, plan: "pro",
                          skip: { t in t > at - hour && t < reset + self.hour })
        var t = at
        while t < reset {
            let paying = t >= at + 35 * minute && t < at + 65 * minute
            try await write(claude(five: L(100, reset), weekly: L(10, weeklyReset(t)), credential: "pro",
                                   extra: paying ? on : off, at: t), at: t)
            t += 5 * minute
        }
        try await write(claude(five: L(0, reset + 5 * hour), weekly: L(10, weeklyReset(t)),
                               credential: "pro", extra: off, at: reset), at: reset)
        let found = try await check(tool: .claude)
        XCTAssertEqual(found.evidence.stops.count, 1)
        XCTAssertEqual(found.evidence.closings.map(\.length),
                       [.known(seconds: 35 * 60), .known(seconds: 35 * 60)])
        XCTAssertEqual(found.conclusion, .oneLongInterruption(seconds: 70 * 60))
    }

    /// A monthly limit reached once, with a stop of 20 minutes, has no rule of its own: 16, not 15.
    func testAShortMonthlyStopIsNotFits() async throws {
        let account = AccountKey(rawValue: "codex:synthetic-monthly-stop")
        let reset = offset(4, 1)
        let reached = 55 * day + 9 * hour
        var at: TimeInterval = 0
        while at <= end {
            let raisedLater = at > reached + 20 * minute
            let cap: Double = raisedLater ? 2_000 : 1_000
            let used: Double = at >= reached && at <= reached + 20 * minute ? 1_000 : (at < reached ? 300 : 1_000)
            let limit = MonthlyLimit(limitAmount: cap, usedAmount: used, remainingPercent: 0,
                                     resetsAt: base + reset)
            try await write(codex(five: L(5, at + 5 * hour), weekly: L(10, weeklyReset(at)),
                                  plan: "business", account: account, monthly: limit, at: at), at: at)
            at += at >= reached && at < reached + 25 * minute ? 5 * minute
                : at < reached && at + 4 * hour > reached ? reached - at : 4 * hour
        }
        let found = try await check(account)
        XCTAssertEqual(found.evidence.stops.count, 1)
        XCTAssertEqual(found.conclusion, .noPattern(seen: [.stops(1), .monthlyReached]))
    }

    /// Two saved resets in one week, each used at 92 %, are two hits in one rescued week: not
    /// rule 14.
    func testTwoHitsInOneWeek() async throws {
        let d = deadline(week: 1)
        let first = d - 3 * day + 2 * hour
        for (k, at) in [first, first + day].enumerated() {
            try await write(codex(five: L(5, at + 5 * hour), weekly: L(92, d),
                                  saved: SavedResets(count: 3 - k, complete: true), at: at), at: at)
            try await write(codex(five: L(5, at + 5 * hour), weekly: L(0, d),
                                  saved: SavedResets(count: 2 - k, complete: true), at: at + 2 * minute),
                            at: at + 2 * minute)
        }
        try await history(to: end, skip: { t in t > first && t < d }, weekly: { _ in 10 })
        let found = try await check()
        let weekly = found.evidence.weeks.limits.first { $0.id.isAccount && $0.id.isWeekly }!
        // Both refills keep the deadline: one window, ending on it.
        let window = try XCTUnwrap(weekly.weeks.first { $0.week.end == time(d) })
        XCTAssertEqual(window.mark, .rescued)
        XCTAssertEqual(window.hits, 2)
        XCTAssertEqual(found.conclusion.rule, 16)
    }

    /// Past readings at 100 % dated in the week Kvotar began watching enter no mark, peak or
    /// coverage: the weeks read the same with and without them.
    func testPastReadingsInTheInstallWeek() async throws {
        let first = 45 * day
        try await history(from: first, to: end)
        try await flush()
        held = []
        let reader = PlanCheckReader(store: store, table: table)
        let before = try await reader.read(tool: .codex, account: codexKey, asOf: date(end),
                                           calendar: utcCalendar)
        let key = codexKey.rawValue
        let times = [first - day, first + hour, first + day].map(time)
        try await store.withPool { pool in
            try pool.write { db in
                for at in times {
                    try db.execute(sql: """
                        INSERT INTO past_limit_readings (tool, source, account_key, read_at,
                            limit_key, slot, used_pct, window_seconds)
                        VALUES ('codex', 'codex_log', ?, ?, '', 'secondary', 100, 604800)
                        """, arguments: [key, at])
                }
            }
        }
        let after = try await reader.read(tool: .codex, account: codexKey, asOf: date(end),
                                          calendar: utcCalendar)
        XCTAssertEqual(after.evidence.weeks, before.evidence.weeks)
        XCTAssertEqual(after.conclusion, before.conclusion)
    }

    /// A reading taken at the very second of asking counts, once: a 45 % 5-hour reading leaves no
    /// room to spare. A weekly run-out then lies in the open Codex window: a warning of its own,
    /// never a second finished week.
    func testAReadingAtTheTimeOfAskingCounts() async throws {
        try await history(to: end - 4 * hour)
        try await write(codex(five: L(45, end + 5 * hour), weekly: L(10, weeklyReset(end)), at: end),
                        at: end)
        var found = try await check()
        XCTAssertEqual(found.conclusion, .fits)
        let five = found.evidence.weeks.limits.first { $0.id.isFiveHour }
        XCTAssertEqual(five?.weeks.first?.highestUsable, 45)

        let other = AccountKey(rawValue: "codex:synthetic-at-asking")
        try await history(to: end - 4 * hour, account: other)
        try await weeklyRunOut(before: deadline(week: 2), account: other)
        try await write(codex(five: L(5, end + 5 * hour), weekly: L(100, weeklyReset(end)),
                              account: other, at: end), at: end)
        found = try await check(other)
        XCTAssertEqual(found.conclusion, .blocking)
        XCTAssertEqual(found.weeklyHistory.open?.hit?.claim, .counted)
        XCTAssertEqual(found.weeklyHistory.recentCountedHits, 1)
    }

    /// A weekly hit while the 5-hour limit has been gone for six hours: the change is open, so
    /// the hit does not make rule 3; the block stands, and nothing is suggested.
    func testAHitWhileALimitChangeIsOpen() async throws {
        try await history(to: end - 6 * hour)
        try await weeklyRunOut(before: deadline(week: 2))
        try await poll(from: end - 5 * hour, to: end, every: 30 * minute) { t in
            self.codex(weekly: L(t >= end - self.hour ? 100 : 50, self.weeklyReset(end)), at: t)
        }
        let found = try await check()
        XCTAssertEqual(found.plan.pending?.field, .limits)
        XCTAssertEqual(found.conclusion, .blocking)
        XCTAssertEqual(found.block?.holding, [PlanCheckLimit(slot: "secondary", seconds: 604_800)])
        XCTAssertEqual(found.action, .none(.pendingChange))
    }

    /// A model full before days 52 and 59, then gone from every reading through day 63: that
    /// model starts again, so its old run-outs make no rule 5.
    func testAModelGoneForDaysMakesNoRule5() async throws {
        try await history(to: end, models: { t in
            t < 59 * self.day ? [M(key: "m1", used: 10, reset: self.weeklyReset(t))] : []
        })
        for d in [52.0, 59] {
            let at = d * day - hour
            try await write(codex(five: L(5, at + 5 * hour), weekly: L(10, d * day),
                                  models: [M(key: "m1", used: 100, reset: d * day)], at: at), at: at)
        }
        let found = try await check()
        XCTAssertNotEqual(found.conclusion.rule, 5)
        XCTAssertNotEqual(found.conclusion.rule, 12)
        // Its run-outs still stand against room to spare and a smaller plan.
        XCTAssertNotEqual(found.conclusion.rule, 11)
        if case .compare(let comparison) = found.action {
            XCTAssertFalse(comparison.options.contains { if case .smaller = $0 { return true }; return false })
        }
    }

    /// A ran out twice; B, never read before, was full at the second hit. B's change is open, but
    /// it was full: no room, and no other model to switch to.
    func testAModelFirstReadFullAtAHitIsNoRoom() async throws {
        // The second hit late in the window that ended on day 59, asked two hours after it.
        let second = deadline(week: 0) - 2 * hour
        let asOf = deadline(week: 0) + 2 * hour
        try await history(to: asOf, models: { t in
            [M(key: "m1", used: 10, reset: self.weeklyReset(t))]
                + (t >= second ? [M(key: "m2", used: 100, reset: self.weeklyReset(t))] : [])
        })
        for at in [deadline(week: 1) - hour, second] {
            let d = weeklyReset(at)
            try await write(codex(five: L(5, at + 5 * hour), weekly: L(10, d),
                                  models: [M(key: "m1", used: 100, reset: d)]
                                      + (at == second ? [M(key: "m2", used: 100, reset: d)] : []),
                                  at: at), at: at)
        }
        let found = try await check(asOf: asOf)
        XCTAssertNotNil(found.plan.modelPending[PlanCheckLimit(slot: "secondary", model: "m2", seconds: 604_800)])
        XCTAssertEqual(found.conclusion, .modelKeepsRunningOut(model: "m1", weeks: 2))
        XCTAssertEqual(found.evidence.otherLimitsHadRoom, false)
        if case .compare(let comparison) = found.action {
            XCTAssertFalse(comparison.options.contains(.otherModel("m1")))
        }
    }

    /// A model's limit gone for six hours: its run-outs still make rule 5, with nothing
    /// suggested; on a quiet account, no claim that the plan fits.
    func testAModelChangeOpenForSixHours() async throws {
        let gone = { (t: TimeInterval) in t > self.end - 6 * self.hour }
        try await history(to: end, models: { t in
            gone(t) ? [] : [M(key: "m1", used: 10, reset: self.weeklyReset(t))]
        })
        for d in [deadline(week: 0), deadline(week: 1)] {
            let at = d - hour
            try await write(codex(five: L(5, at + 5 * hour), weekly: L(10, d),
                                  models: [M(key: "m1", used: 100, reset: d)], at: at), at: at)
        }
        var found = try await check()
        XCTAssertEqual(found.conclusion, .modelKeepsRunningOut(model: "m1", weeks: 2))
        XCTAssertEqual(found.action, .none(.pendingChange))

        let quiet = AccountKey(rawValue: "codex:synthetic-model-open")
        try await history(to: end, account: quiet, models: { t in
            gone(t) ? [] : [M(key: "m1", used: 10, reset: self.weeklyReset(t))]
        })
        found = try await check(quiet)
        XCTAssertFalse(found.plan.modelPending.isEmpty)
        XCTAssertEqual(found.conclusion, .noPattern(seen: []))
    }

    /// Nine quiet Pro weeks, then a first Max reading at 99 % in the week still open: the change
    /// is open, so no claim that the plan fits.
    func testAPlanChangeOpenMakesNoFit() async throws {
        let shift = 30 * minute
        try await history(.claude, to: end, plan: "pro", shift: shift)
        let at = end + hour
        try await write(claude(five: L(5, at + 5 * hour), weekly: L(99, weeklyReset(at, shift: shift)),
                               credential: "max", at: at), at: at)
        let found = try await check(tool: .claude, asOf: at + minute)
        XCTAssertNotNil(found.plan.pending)
        XCTAssertNotEqual(found.conclusion.rule, 11)
        XCTAssertNotEqual(found.conclusion.rule, 13)
        XCTAssertNotEqual(found.conclusion.rule, 15)
        XCTAssertEqual(found.action, .none(.pendingChange))
    }

    /// B was full beside A's first counted hit and gone later that day; on day 65 that hit is
    /// older than 30 days, but still counted, so B still says there was no room.
    func testAModelGoneBeforeTheThirtyDaysStillCountsAtAnOlderHit() async throws {
        try await history(.claude, to: 65 * day, plan: "pro", models: { t in
            [M(key: "m1", used: 10, reset: self.weeklyReset(t))]
                + (t < 34 * self.day + 6 * self.hour ? [M(key: "m2", used: 10, reset: self.weeklyReset(t))] : [])
        })
        for (at, both) in [(34 * day + hour, true), (51 * day + hour, false)] {
            let r = weeklyReset(at)
            try await write(claude(five: L(5, at + 5 * hour), weekly: L(10, r),
                                   models: [M(key: "m1", used: 100, reset: r)]
                                       + (both ? [M(key: "m2", used: 100, reset: r)] : []),
                                   at: at), at: at)
        }
        let found = try await check(tool: .claude, asOf: 65 * day)
        XCTAssertEqual(found.conclusion, .modelKeepsRunningOut(model: "m1", weeks: 2))
        XCTAssertEqual(found.evidence.otherLimitsHadRoom, false)
    }

    /// A settled Pro account: in the latest hour the credential still says Pro, but a fresh
    /// profile says neither Pro nor Max. That rules out the settled plan: no comparison and no
    /// fit, and the count goes on. A clean Pro answer in the next hour ends the hold.
    func testAProfileRulingOutTheSettledPlanHoldsIt() async throws {
        for hits in [true, false] {
            let a = AccountKey(rawValue: "claude:synthetic-ruled-out-\(hits)")
            try await history(.claude, to: end, plan: "pro", account: a)
            if hits {
                for d in [45 * day, 59 * day] {
                    var r = d - 30 * minute
                    while r < d {
                        try await write(claude(five: L(5, r + 5 * hour), weekly: L(100, d), account: a, at: r), at: r)
                        r += 5 * minute
                    }
                }
            }
            let at = end + 10 * minute
            try await write(claude(five: L(5, end + 5 * hour), weekly: L(10, weeklyReset(at)),
                                   profile: profile(pro: false, max: false, readAt: at), account: a, at: at), at: at)
            var found = try await check(a, tool: .claude, asOf: at + minute)
            XCTAssertNotNil(found.plan.contested, "\(hits)")
            XCTAssertEqual(found.plan.countingStart, time(0))
            if hits {
                XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2))
                XCTAssertEqual(found.action, .none(.pendingChange))
            } else {
                XCTAssertNotEqual(found.conclusion.rule, 11)
                XCTAssertNotEqual(found.conclusion.rule, 15)
            }

            let clean = end + hour + 5 * minute
            try await write(claude(five: L(5, clean + 5 * hour), weekly: L(10, weeklyReset(clean)), account: a,
                                   at: clean), at: clean)
            found = try await check(a, tool: .claude, asOf: clean + minute)
            XCTAssertNil(found.plan.contested)
            if hits {
                guard case .compare = found.action else { XCTFail("\(found.action)"); continue }
            } else {
                XCTAssertEqual(found.conclusion.rule, 11)
            }
        }
    }

    /// Minutes after an upgrade, its hour still holds the old plan's answer: no comparison, and
    /// the history does not restart. A clean answer for the old plan ends the hold; one for the
    /// new plan opens the usual change.
    func testTheFirstMinutesAfterAnUpgrade() async throws {
        for exit in ["plus", "prolite"] {
            let a = AccountKey(rawValue: "codex:synthetic-upgrade-\(exit)")
            try await history(to: end, account: a)
            for d in [45 * day, 59 * day] { try await weeklyRunOut(before: d, account: a) }
            for m in [10.0, 15, 20] {
                let at = end + m * minute
                try await write(codex(five: L(5, end + 5 * hour), weekly: L(10, weeklyReset(at)), plan: "prolite",
                                      account: a, at: at), at: at)
            }
            var found = try await check(a, asOf: end + 21 * minute)
            XCTAssertEqual(found.conclusion, .weeklyKeepsRunningOut(weeks: 2, ranOutWeeks: 2), exit)
            XCTAssertEqual(found.action, .none(.pendingChange), exit)
            XCTAssertEqual(found.plan.countingStart, time(0), exit)

            let at = end + hour + 5 * minute
            try await write(codex(five: L(5, at + 5 * hour), weekly: L(10, weeklyReset(at)), plan: exit,
                                  account: a, at: at), at: at)
            found = try await check(a, asOf: at + minute)
            if exit == "plus" {
                XCTAssertEqual(found.plan.pending, nil)
                guard case .compare = found.action else { XCTFail("\(found.action)"); continue }
            } else {
                XCTAssertEqual(found.plan.pending?.field, .plan)
                XCTAssertEqual(found.action, .none(.pendingChange))
            }
        }
        // A quiet account in those minutes: no claim that the plan fits.
        let quiet = AccountKey(rawValue: "codex:synthetic-upgrade-quiet")
        try await history(to: end, account: quiet)
        for m in [10.0, 15, 20] {
            let at = end + m * minute
            try await write(codex(five: L(5, end + 5 * hour), weekly: L(10, weeklyReset(at)), plan: "prolite",
                                  account: quiet, at: at), at: at)
        }
        let found = try await check(quiet, asOf: end + 21 * minute)
        XCTAssertNotNil(found.plan.contested)
        XCTAssertNotEqual(found.conclusion.rule, 11)
        XCTAssertNotEqual(found.conclusion.rule, 15)
    }

    /// A Claude week still open, possibly tight, takes no place among the four but still
    /// withholds `This plan fits` and `held`.
    func testAPossibleMarkInTheOpenWeek() async throws {
        let shift = 30 * minute
        let deadline = 66 * day + shift
        let crossing = deadline - day
        let asOf = crossing + 2 * hour
        try await history(.claude, to: asOf, plan: "pro", shift: shift,
                          skip: { t in t >= crossing - 2 * self.hour && t < crossing + self.hour },
                          weekly: { t in t >= crossing ? 91 : 10 })
        try await poll(from: crossing - 20 * minute, to: crossing + 20 * minute, every: 5 * minute) { t in
            let used = 89 + 2 * (t - (crossing - 20 * self.minute)) / (40 * self.minute)
            return self.claude(five: L(5, crossing + 5 * self.hour), weekly: L(used, deadline),
                               credential: "pro", at: t)
        }
        let found = try await check(tool: .claude, asOf: asOf)
        let weekly = try XCTUnwrap(found.evidence.weeks.limits.first { $0.id.isWeekly && $0.id.isAccount })
        let open = try XCTUnwrap(weekly.weeks.first)
        XCTAssertTrue(open.week.isOpen)
        XCTAssertNil(open.mark)
        XCTAssertTrue(open.isPossible)
        XCTAssertEqual(found.conclusion, .noPattern(seen: [.possibleMarks]))
        XCTAssertNil(found.evidence.held)
    }

    /// Four clean weeks and a weekly run-out in the week still open: the allowance did not hold.
    func testARunOutInTheOpenWeekIsNotHeld() async throws {
        try await history(.claude, to: end - 4 * hour, plan: "pro")
        var t = end - 30 * minute
        while t <= end {
            try await write(claude(five: L(5, t + 5 * hour), weekly: L(100, 66 * day), credential: "pro",
                                   at: t), at: t)
            t += 5 * minute
        }
        let found = try await check(tool: .claude, asOf: end)
        XCTAssertEqual(found.conclusion, .blocking)
        XCTAssertEqual(found.evidence.held, .alsoRanOutOnce)
    }

    /// Rule 5 checks the hits it counts: on Claude a model's weeks are its own, so a hit the
    /// account's weeks leave out still needs the other limits to have had room.
    func testRule5ChecksTheHitsItCounts() async throws {
        let modelReset = { (t: TimeInterval) in self.weeklyReset(t, shift: -2 * self.day) }
        try await history(.claude, to: end, plan: "pro",
                          weekly: { t in t >= 60 * self.day ? 95 : 10 },
                          models: { t in [M(key: "A", used: 10, reset: modelReset(t)),
                                          M(key: "B", used: 10, reset: modelReset(t))] })
        for (d, bFull) in [(35.0, true), (49, false)] {
            let at = d * day + hour
            try await write(claude(five: L(5, at + 5 * hour), weekly: L(10, weeklyReset(at)),
                                   models: [M(key: "A", used: 100, reset: modelReset(at)),
                                            M(key: "B", used: bFull ? 100 : 10, reset: modelReset(at))],
                                   credential: "pro", at: at), at: at)
        }
        let found = try await check(tool: .claude)
        XCTAssertEqual(found.conclusion, .modelKeepsRunningOut(model: "A", weeks: 2))
        XCTAssertEqual(found.evidence.otherLimitsHadRoom, false, "B was full at the first hit")
    }

    /// A week watched only from a settled plan change in its middle is not seven full days on
    /// the plan: the allowance is not said to have held.
    func testAWeekPartlyOnThePlanIsNotHeld() async throws {
        let change = end - 22 * day
        try await history(to: change - 4 * hour)
        try await history(from: change, to: end, plan: "prolite")
        for d in [50.0, 53, 56] { try await fiveHourStop(at: d * day + 9 * hour, minutes: 30, plan: "prolite") }
        let found = try await check()
        XCTAssertEqual(found.plan.countingStart, time(change))
        XCTAssertEqual(found.conclusion, .fiveHourKeepsRunningOut(days: 3))
        XCTAssertNil(found.evidence.held)
    }

    /// Credit spend seen only within one day, $0 then $15 two minutes apart, is spend: no room
    /// to spare.
    func testCreditSpendWithinOneDayIsNoRoomToSpare() async throws {
        try await history(.claude, to: end, plan: "pro")
        for (k, used) in [(0.0, Decimal(0)), (2, 15)] {
            let at = 20 * day + hour + k * minute
            let extra = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: used,
                                   currency: "USD", usedCreditsIsCached: false,
                                   managedByOrganization: false, currencyExponent: 2)
            try await write(claude(five: L(5, at + 5 * hour), weekly: L(10, weeklyReset(at)),
                                   credential: "pro", extra: extra, at: at), at: at)
        }
        let found = try await check(tool: .claude)
        XCTAssertNotEqual(found.conclusion.rule, 11)
    }
}
