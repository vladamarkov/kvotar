import GRDB
import XCTest
@testable import KvotarCore

/// The windows behind History's limit facts (docs/spec/history.md, "One record, many dates"):
/// where each ended, which readings are its own, its first hit and plans, and that a range or the
/// report clock only selects. Synthetic readings go through the real writers.
final class HistoryLimitWindowsTests: PlanCheckTestCase {

    private typealias Facts = HistoryLimitFacts
    private let minute: TimeInterval = 60
    /// The report clock most tests ask at, seconds after `base`.
    private var clock: TimeInterval { 60 * day }

    override func tearDown() {
        SQLiteStore.historyEvidenceFaultForTesting = nil
        super.tearDown()
    }

    /// An empty store, for the next of several cases in one test.
    private func startOver() throws {
        tearDown()
        try setUpWithError()
    }

    private func facts(_ tool: Tool = .codex, days: Double, at: TimeInterval? = nil) async throws -> Facts {
        let end = at ?? clock
        return try await store.limitFactsForTesting(tool, from: date(end - days * day), until: date(end))
    }

    private func windows(_ facts: Facts, _ limit: Facts.Limit) -> [Facts.Window] {
        facts.windows.filter { $0.limit == limit }
    }

    private func sql(_ statements: String) async throws {
        try await store.withPool { pool in try pool.write { try $0.execute(sql: statements) } }
    }

    /// Codex weekly readings every two minutes; `five` nil with the weekly in the other slot
    /// leaves no main window, so only `weekly_series` holds them.
    private func weekly(_ percent: Double, reset: TimeInterval?, from: TimeInterval, to: TimeInterval,
                        inPrimary: Bool = false, five: Bool = true, models: [M] = [],
                        account: AccountKey? = nil) async throws {
        try await poll(from: from, to: to) { t in
            codex(five: inPrimary || !five ? nil : L(5, t + 4 * hour), weekly: L(percent, reset),
                  weeklyInPrimary: inPrimary, models: models, account: account, at: t)
        }
    }

    private func imported(_ percent: Double, at: TimeInterval, reset: TimeInterval?, limit: String = "",
                          seconds: Int? = 604_800, slot: PastLimitReading.Slot = .secondary, plan: String? = nil,
                          tool: Tool = .codex) -> SQLiteStore.PastLimitImport.Candidate {
        .init(sessionId: nil, headerAccount: tool == .codex ? codexKey : claudeKey, reading: PastLimitReading(
            tool: tool, source: tool == .codex ? .codexLog : .claudeApp, account: nil, readAt: time(at),
            limitKey: limit, limitName: limit.isEmpty ? nil : limit, slot: slot, usedPct: percent,
            resetsAt: reset.map(time), windowSeconds: seconds, planType: plan))
    }

    private func importing(_ candidates: [SQLiteStore.PastLimitImport.Candidate], start: TimeInterval,
                           tool: Tool = .codex) async throws {
        let result = try await store.importPastLimitReadings(
            .init(source: tool == .codex ? .codexLog : .claudeApp, start: time(start), candidates: candidates,
                  expectedLiveAccount: nil), isCancelled: { false })
        XCTAssertEqual(result, .written(rows: candidates.count))
    }

    private func report(end: TimeInterval, scheduled: TimeInterval, readAt: TimeInterval) async throws {
        let read = date(readAt)
        let week = CodexWeekReport(
            periodId: "period-synthetic-\(Int(scheduled))", plan: "plus", startsAt: date(scheduled - 7 * day),
            endsAt: date(end), windowSeconds: 604_800, usedBasisPoints: 100, hasSurfaceGroup: false, rows: [],
            accountingComplete: true, dataAsOf: read, approximate: true, coverageComplete: true, readAt: read)
        let reserved = await store.beginHistoryAttempt(account: codexKey, now: read)
        _ = await store.acceptHistory(ticket: try XCTUnwrap(reserved),
                                      outcome: .reply(CodexHistoryReply(periods: [week], dropped: 0)),
                                      readAt: read, stillValid: { true })
        let saved = try await store.codexWeekReports(account: codexKey)
        XCTAssertEqual(saved.map(\.endsAt), [date(end)], "the report was saved")
    }

    // MARK: Where a Codex week ends

    /// The provider takes the weekly reading away (0 %, no reset), gives it back, takes it away
    /// again and puts another window in its place. Each stage is read before the next is written.
    /// `slots`: beside a 5-hour window, alone in the main slot, and beside a 5-hour limit that has
    /// not started, where only `weekly_series` holds the readings.
    func testAWithdrawnCodexWeekEndsOnlyWhereAnotherReplacesIt() async throws {
        for (slot, inPrimary, five) in [("second", false, true), ("main", true, false), ("no anchor", false, false)] {
            try startOver()
            let reset = 58 * day, lost = 55 * day
            try await weekly(46, reset: reset, from: lost - hour, to: lost - 2 * minute, inPrimary: inPrimary, five: five)
            try await weekly(0, reset: nil, from: lost, to: lost + 10 * minute, inPrimary: inPrimary, five: five)
            try await store.writeDiscontinuityEvents(tool: .codex, observedAt: date(lost), events: [
                .init(eventType: .windowDemolished, windowType: inPrimary ? "weekly" : "five_hour",
                      oldValue: String(time(reset)), newValue: nil, utilizationPct: 46)], account: codexKey)
            let taken = try await facts(days: 7, at: lost + hour)
            XCTAssertEqual(windows(taken, .accountWeekly), [], "\(slot): it may still come back")

            try await weekly(47, reset: reset, from: lost + 2 * hour, to: lost + 3 * hour, inPrimary: inPrimary, five: five)
            let returned = try await facts(days: 7, at: lost + 4 * hour)
            XCTAssertEqual(windows(returned, .accountWeekly), [], "\(slot): the same week, still open")

            let gone = lost + 5 * hour
            try await weekly(47, reset: reset, from: gone - 10 * minute, to: gone - 2 * minute, inPrimary: inPrimary, five: five)
            try await weekly(0, reset: nil, from: gone, to: gone + 10 * minute, inPrimary: inPrimary, five: five)
            let replaced = gone + 20 * minute
            try await weekly(3, reset: replaced + 7 * day - minute, from: replaced, to: replaced + 10 * minute,
                             inPrimary: inPrimary, five: five)
            let recorded = try await facts(days: 7, at: replaced + hour)
            let old = try XCTUnwrap(windows(recorded, .accountWeekly).first, slot)
            XCTAssertEqual(windows(recorded, .accountWeekly).count, 1, "\(slot): the new week is open")
            XCTAssertEqual(old.actualEnd, date(replaced), "\(slot): the recorded end")
            XCTAssertEqual(old.scheduledEnd, date(reset), slot)
            XCTAssertTrue(old.endedEarly, slot)
            XCTAssertEqual(old.peak, 47, slot)
            XCTAssertEqual(old.lastReadAt, date(gone - 2 * minute), slot)
            XCTAssertEqual(recorded.weekly?.endedEarly, 1, slot)

            try await sql("DELETE FROM weekly_window_polls; DELETE FROM weekly_windows")
            let read = try await facts(days: 7, at: replaced + hour)
            XCTAssertEqual(windows(read, .accountWeekly).map(\.actualEnd), [date(gone)],
                           "\(slot): readings alone end it at the first withdrawn zero")
            XCTAssertEqual(read.weekly?.seen, 1, "\(slot): last read two minutes before that")
        }
    }

    func testASavedReportEndsAWeekEarlierAndTheWeekIsMeasuredToThatEnd() async throws {
        let scheduled = 57 * day, ended = 55 * day
        try await weekly(62, reset: scheduled, from: ended - hour, to: ended - 2 * minute)
        try await report(end: ended, scheduled: scheduled, readAt: ended + hour)

        let before = try await facts(days: 30, at: ended + 30 * minute)
        XCTAssertNil(before.weekly, "the report was not read yet")
        let after = try await facts(days: 30)
        XCTAssertEqual(windows(after, .accountWeekly).map(\.actualEnd), [date(ended)])
        XCTAssertEqual(after.weekly?.seen, 1, "last read two minutes before the actual end, not two days")
        XCTAssertEqual(after.weekly?.partlySeen, 0)
        XCTAssertEqual(after.weekly?.latest, .init(endedAt: date(ended), highWaterPct: 62, reached: false))
        XCTAssertEqual(after.weekly?.endedEarly, 1, "no change row says so, the report does")
        XCTAssertEqual(after.changes, [])

        // A range that begins after the actual end, though before the scheduled one.
        let outside = try await facts(days: (clock - ended - 1) / day)
        XCTAssertNil(outside.weekly)
        let edge = try await facts(days: (clock - ended) / day)
        XCTAssertEqual(edge.weekly?.endedEarly, 1, "a window ending at the range's start is in it")
    }

    /// Equal polls every two minutes, the last of them at the very second the week ended: early, by
    /// a report read later, and at its scheduled reset. The poll two minutes before is the week's
    /// last reading, for the account and for a model.
    func testAPollAtTheEndDoesNotHideTheReadingsBeforeIt() async throws {
        let scheduled = 57 * day
        for ended in [55 * day, scheduled] {
            try startOver()
            try await weekly(62, reset: scheduled, from: ended - hour, to: ended,
                             models: [M(key: "model-a", used: 30, reset: scheduled)])
            if ended < scheduled { try await report(end: ended, scheduled: scheduled, readAt: ended + hour) }
            let found = try await facts(days: 30)
            for limit in [Facts.Limit.accountWeekly, .model(key: "model-a", name: "model-a")] {
                let own = windows(found, limit)
                XCTAssertEqual(own.map(\.actualEnd), [date(ended)])
                XCTAssertEqual(own.map(\.lastReadAt), [date(ended - 2 * minute)])
                XCTAssertEqual(own.map(\.completeness), [.seen])
            }
        }
    }

    // MARK: One limit never ends or fills another

    /// Claude takes the weekly limit away while the 5-hour window goes on.
    func testAWeeklyRemovalDoesNotEndTheFiveHourWindow() async throws {
        let gone = 55 * day, five = gone + 3 * hour
        try await poll(from: gone - hour, to: gone + 10 * minute) { t in
            claude(five: L(40, five), weekly: t < gone ? L(30, 58 * day) : nil, at: t)
        }
        try await store.writeDiscontinuityEvents(tool: .claude, observedAt: date(gone), events: [
            .init(eventType: .windowRemoved, windowType: "weekly", oldValue: "604800", newValue: nil,
                  utilizationPct: 30)], account: claudeKey)
        let open = try await facts(.claude, days: 7, at: gone + minute)
        XCTAssertNil(open.fiveHour, "still open")
        XCTAssertEqual(windows(open, .accountWeekly).map(\.actualEnd), [date(gone)])
        let later = try await facts(.claude, days: 7)
        XCTAssertEqual(windows(later, .fiveHour).map(\.actualEnd), [date(five)])
        XCTAssertEqual(later.fiveHour?.partlySeen, 1)

        // The 5-hour window's own removal does end it.
        try startOver()
        try await poll(from: gone - hour, to: gone + 10 * minute) { t in
            claude(five: t < gone ? L(40, five) : nil, weekly: L(30, 58 * day), at: t)
        }
        try await store.writeDiscontinuityEvents(tool: .claude, observedAt: date(gone), events: [
            .init(eventType: .windowRemoved, windowType: "five_hour", oldValue: "18000", newValue: nil,
                  utilizationPct: 40)], account: claudeKey)
        let own = try await facts(.claude, days: 7)
        XCTAssertEqual(windows(own, .fiveHour).map(\.actualEnd), [date(gone)])
        XCTAssertEqual(windows(own, .accountWeekly).map(\.actualEnd), [date(58 * day)])
    }

    /// A weekly main window at 100 %, then after a switch a 5-hour one with the same reset.
    func testTwoWidthsOnOneResetAreTwoWindows() async throws {
        let reset = 57 * day, switched = reset - 3 * hour
        try await weekly(100, reset: reset, from: switched - hour, to: switched - 2 * minute, inPrimary: true)
        try await poll(from: switched, to: reset - 2 * minute) { t in codex(five: L(5, reset), at: t) }
        for bare in [false, true] {
            // Bare: the weekly readings from before widths were stored, proved by the change row.
            if bare {
                try await store.writeDiscontinuityEvents(tool: .codex, observedAt: date(switched), events: [
                    .init(eventType: .windowWidthChanged, windowType: "five_hour", oldValue: "604800",
                          newValue: "18000", utilizationPct: nil)], account: codexKey)
                try await sql("UPDATE quota_series SET primary_window_seconds = NULL WHERE primary_used_pct = 100")
            }
            let found = try await facts(days: 7)
            XCTAssertEqual(windows(found, .fiveHour).map(\.peak), [5], "bare \(bare)")
            XCTAssertEqual(found.fiveHour?.reached, [])
            XCTAssertEqual(windows(found, .accountWeekly).map(\.peak), [100], "bare \(bare)")
            XCTAssertEqual(found.weekly?.reached.map(\.at), [date(switched - hour)])
        }
    }

    /// The switch poll itself came without its width: it is of the new width, from the change row
    /// on, and never the old week's hit.
    func testAWidthIsNeverBorrowedAcrossAWidthChange() async throws {
        let reset = 57 * day, switched = reset - 3 * hour
        let bare = QuotaSnapshot(tool: .codex, primaryUsedPct: 100, primaryResetsAt: date(reset),
                                 primaryWindowSeconds: nil, secondaryUsedPct: nil, secondaryResetsAt: nil,
                                 rateLimitReached: true, accountKey: codexKey)
        for (old, new, week, five) in [(604_800, 18_000, [5.0], [100.0]), (nil, nil, [100], []),
                                       (604_800, 86_400, [5], []), (18_000, 86_400, [5], [])] as [(Int?, Int?, [Double], [Double])] {
            try startOver()
            try await weekly(5, reset: reset, from: switched - hour, to: switched - 2 * minute, inPrimary: true)
            try await write(bare, at: switched)
            if let old, let new {
                try await store.writeDiscontinuityEvents(tool: .codex, observedAt: date(switched), events: [
                    .init(eventType: .windowWidthChanged, windowType: "five_hour", oldValue: String(old),
                          newValue: String(new), utilizationPct: nil)], account: codexKey)
            }
            let found = try await facts(days: 7)
            XCTAssertEqual(windows(found, .accountWeekly).map(\.peak), week, "\(old ?? 0) to \(new ?? 0)")
            XCTAssertEqual(windows(found, .fiveHour).map(\.peak), five, "\(old ?? 0) to \(new ?? 0)")
        }
    }

    /// Between two changes that disagree about it, a reading's width is not known, whatever its
    /// reset was read with.
    func testAWidthTheChangesDisagreeOnStaysUnknown() async throws {
        let reset = 57 * day
        try await weekly(100, reset: reset, from: 55 * day, to: 55 * day, inPrimary: true)
        try await sql("""
            UPDATE quota_series SET primary_window_seconds = NULL;
            DELETE FROM weekly_window_polls; DELETE FROM weekly_windows
            """)
        try await weekly(20, reset: reset, from: 55 * day + hour, to: 55 * day + hour, inPrimary: true)
        for (at, old, new) in [(50 * day, "18000", "604800"), (56 * day, "18000", "604800")] {
            try await store.writeDiscontinuityEvents(tool: .codex, observedAt: date(at), events: [
                .init(eventType: .windowWidthChanged, windowType: nil, oldValue: old, newValue: new,
                      utilizationPct: nil)], account: codexKey)
        }
        let found = try await facts(days: 7)
        XCTAssertEqual(windows(found, .accountWeekly).map(\.peak), [20])
        XCTAssertNil(found.fiveHour)
    }

    // MARK: Change rows as the app writes them

    /// Writes each reading and the change rows the detector and the state engine find in it.
    private func pollAsTheApp(_ readings: [(TimeInterval, QuotaSnapshot)]) async throws {
        let engine = StateEngine(store: store)
        var previous: QuotaSnapshot?
        for (at, snapshot) in readings {
            try await store.writePoll(snapshot: snapshot, now: date(at))
            let moments = DiscontinuityDetector.detect(previous: previous, current: snapshot, now: date(at))
            if !moments.isEmpty {
                try await store.writeDiscontinuityEvents(tool: .codex, observedAt: date(at), events: moments,
                                                         account: codexKey)
            }
            _ = await engine.evaluate(StateInputs(
                tool: .codex, snapshot: snapshot, health: .healthy,
                forecast: Forecast(tool: .codex, tier: .unknown, runwayMinutes: nil, burnRatePerMin: nil,
                                   isEstimate: false, pollCount: 1),
                trigger: .poll, now: date(at)))
            previous = snapshot
        }
    }

    private func main(_ percent: Double, reset: TimeInterval?, seconds: Int) -> QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: percent, primaryResetsAt: reset.map(date),
                      primaryWindowSeconds: seconds, secondaryUsedPct: nil, secondaryResetsAt: nil,
                      rateLimitReached: percent >= 100, accountKey: codexKey)
    }

    private func labels() async throws -> [String] {
        try await store.withPool { pool in
            try pool.read { try String.fetchAll($0, sql: """
                SELECT event_type || ' ' || IFNULL(window_type, '-') FROM discontinuity_events
                WHERE event_type IN ('early_reset', 'window_demolished') ORDER BY observed_at
                """) }
        }
    }

    /// Codex takes the main window away while it runs. The row is named after the reading that
    /// came instead, so a month's can say `five_hour` and a 5-hour window's `monthly`. It ends the
    /// window that was read last before it, once another window is read.
    func testAWithdrawalEndsTheWindowReadBeforeItWhateverItsRowIsCalled() async throws {
        let at = 50 * day, month = 30 * 86_400, five = 18_000
        for (width, reset, incoming, label) in [(month, 58 * day, month, "monthly"), (month, 58 * day, five, "five_hour"),
                                                (five, at + 2 * hour, five, "five_hour"), (five, at + 2 * hour, month, "monthly")] {
            let limit: Facts.Limit = width == month ? .monthWindow : .fiveHour
            for replaced in [false, true] {
                try startOver()
                var readings = [(at - 4 * minute, main(40, reset: reset, seconds: width)),
                                (at - 2 * minute, main(41, reset: reset, seconds: width)),
                                (at, main(0, reset: nil, seconds: incoming))]
                if replaced { readings.append((at + 2 * minute, main(3, reset: 70 * day, seconds: month))) }
                try await pollAsTheApp(readings)
                let written = try await labels()
                XCTAssertEqual(written, ["window_demolished \(label)"])
                let note = "\(width) then \(incoming), replaced \(replaced)"
                let found = try await facts(days: 30)
                XCTAssertEqual(windows(found, limit).map(\.actualEnd), [date(replaced ? at : reset)], note)
                XCTAssertEqual(found.windows.count, 1, note)
                XCTAssertEqual(found.windows.first?.completeness, replaced ? .seen : .partlySeen, note)
            }
        }
    }

    /// An early reset is named after the window it ended, and ends no other limit's window: here a
    /// month that has the same reset, and one that has another.
    func testAnEarlyResetEndsOnlyTheWindowItNames() async throws {
        let at = 50 * day, month = 30 * 86_400, five = 18_000, reset = at + 3 * hour
        for monthEnd in [reset, reset + day] {
            try startOver()
            try await pollAsTheApp([(at - 60 * minute, main(60, reset: monthEnd, seconds: month)),
                                    (at - 4 * minute, main(40, reset: reset, seconds: five)),
                                    (at, main(2, reset: at + 5 * hour, seconds: five))])
            let written = try await labels()
            // The later month's end moving back to the 5-hour window's is no early reset.
            XCTAssertEqual(written, ["early_reset five_hour"])
            let found = try await facts(days: 30)
            XCTAssertEqual(windows(found, .fiveHour).map(\.actualEnd), [date(at), date(at + 5 * hour)])
            XCTAssertEqual(windows(found, .monthWindow).map(\.actualEnd), [date(monthEnd)])
        }
        // And a month's own.
        try startOver()
        try await pollAsTheApp([(at - 2 * minute, main(60, reset: 58 * day, seconds: month)),
                                (at, main(1, reset: 79 * day, seconds: month))])
        let written = try await labels()
        XCTAssertEqual(written, ["early_reset monthly"])
        let found = try await facts(days: 30)
        XCTAssertEqual(windows(found, .monthWindow).map(\.actualEnd), [date(at)])
    }

    // MARK: A week whose reset drifts

    /// One week read with resets 50 and 100 seconds apart, by the account and by a model. Neither
    /// has ended an hour later, and the model's first 100 % is its first reading.
    func testAModelTakesEveryResetItsAccountWeekWasReadWith() async throws {
        let start = 50 * day, reset = start + week
        func read(_ at: TimeInterval, _ deadline: TimeInterval, model: TimeInterval? = nil) async throws {
            try await write(codex(weekly: L(20, deadline), models: [M(key: "model-a", used: 100, reset: model ?? deadline)],
                                  at: at), at: at)
        }
        let drift = [(start + 30, reset), (start + 150, reset + 50), (start + 270, reset + 100)]
        for (at, deadline) in drift { try await read(at, deadline) }
        let open = try await facts(days: 30, at: start + hour)
        XCTAssertEqual(open.windows, [], "both weeks are open")

        try await read(start + 2 * day, reset + 100)
        let after = try await facts(days: 30, at: reset + hour)
        let model = windows(after, .model(key: "model-a", name: "model-a"))
        XCTAssertEqual(model.map(\.actualEnd), [date(reset + 100)])
        XCTAssertEqual(model.map(\.firstHitAt), [date(start + 30)])
        XCTAssertEqual(model.map(\.start), windows(after, .accountWeekly).map(\.start))

        // The account's week replaced a day early, the model read only on the first reset.
        try startOver()
        try await read(start + 30, reset)
        for (at, deadline) in drift.dropFirst() {
            try await write(codex(weekly: L(20, deadline), at: at), at: at)
        }
        let replaced = reset - day
        for at in [replaced, replaced + 2 * minute] {
            try await write(codex(weekly: L(1, replaced + week), at: at), at: at)
        }
        let early = try await facts(days: 30, at: replaced + hour)
        XCTAssertEqual(windows(early, .accountWeekly).map(\.actualEnd), [date(replaced)])
        XCTAssertEqual(windows(early, .model(key: "model-a", name: "model-a")).map(\.actualEnd), [date(replaced)])

        // A model on a reset of its own keeps its own dates.
        try startOver()
        for (at, deadline) in drift { try await read(at, deadline, model: reset - 2 * day) }
        let apart = try await facts(days: 30, at: reset + hour)
        XCTAssertEqual(windows(apart, .model(key: "model-a", name: "model-a")).map(\.actualEnd), [date(reset - 2 * day)])
        XCTAssertEqual(windows(apart, .accountWeekly).map(\.actualEnd), [date(reset + 100)])
    }

    func testAnEndSixtySecondsShortIsNormalAndSixtyOneIsEarly() async throws {
        for (short, early) in [(60.0, false), (61.0, true)] {
            try startOver()
            let scheduled = 57 * day
            try await weekly(62, reset: scheduled, from: scheduled - hour, to: scheduled - 4 * minute)
            try await report(end: scheduled - short, scheduled: scheduled, readAt: scheduled + hour)
            let found = try await facts(days: 30)
            XCTAssertEqual(found.weekly?.seen, 1)
            XCTAssertEqual(windows(found, .accountWeekly).map(\.actualEnd), [date(scheduled - short)])
            XCTAssertEqual(windows(found, .accountWeekly).map(\.endedEarly), [early], "\(short) s short")
        }
    }

    func testAnOrdinaryWeekEndsAtItsResetAndMoreThanThirteenAreRead() async throws {
        for k in 0..<17 {
            let reset = 3 * day + TimeInterval(k) * week
            try await weekly(Double(20 + k), reset: reset, from: reset - 20 * minute, to: reset - minute)
        }
        let end = 3 * day + 16 * week + hour
        let year = try await facts(days: 365, at: end)
        XCTAssertEqual(year.weekly?.seen, 17)
        XCTAssertEqual(year.weekly?.endedEarly, 0)
        XCTAssertEqual(windows(year, .accountWeekly).map(\.peak), (0..<17).map { Double(20 + $0) })
        XCTAssertTrue(windows(year, .accountWeekly).allSatisfy { $0.actualEnd == $0.scheduledEnd })
    }

    // MARK: Limits joined by what they are

    /// The account's and a model's week share a reset and a width. An earlier account reading at
    /// 100 % joins the account's own week and no other limit's.
    func testAnEarlierAccountReadingNeverReachesAModel() async throws {
        let reset = 57 * day
        try await weekly(20, reset: reset, from: 55 * day, to: 55 * day + hour,
                         models: [M(key: "model-a", used: 30, reset: reset)])
        try await importing([imported(100, at: 53 * day, reset: reset)], start: clock)
        let found = try await facts(days: 30)
        let account = try XCTUnwrap(windows(found, .accountWeekly).first)
        XCTAssertEqual(account.firstHitAt, date(53 * day))
        XCTAssertTrue(account.hitFromEarlierReading)
        XCTAssertEqual(account.access, .unknown)
        XCTAssertEqual(account.lastReadAt, date(55 * day + hour), "one week, both readings its own")
        XCTAssertEqual(found.weekly?.seen, 1)
        XCTAssertEqual(found.models.map(\.key), ["model-a"])
        XCTAssertEqual(found.models.first?.windows.reached, [])
        XCTAssertEqual(found.models.first?.windows.highestOther, 30)
    }

    func testAnEarlierModelReadingReachesOnlyItsOwnLimit() async throws {
        let reset = 57 * day
        try await weekly(20, reset: reset, from: 55 * day, to: 55 * day + hour,
                         models: [M(key: "model-a", used: 30, reset: reset)])
        try await importing([imported(100, at: 53 * day, reset: reset, limit: "model-a"),
                             imported(100, at: 45 * day, reset: 50 * day, limit: "model-b")], start: clock)
        let found = try await facts(days: 30)
        XCTAssertEqual(found.weekly?.reached, [])
        XCTAssertEqual(found.weekly?.highestOther, 20)
        XCTAssertEqual(found.models.map(\.key), ["model-a", "model-b"])
        XCTAssertEqual(found.models.first?.windows.reached,
                       [.init(at: date(53 * day), windowEnd: date(reset), access: .unknown, fromEarlierReading: true)])
        XCTAssertEqual(found.models.last?.windows.reached.map(\.windowEnd), [date(50 * day)],
                       "a model with no later reading of its own")
    }

    /// An own week last seen quiet days before its end, filled by an earlier reading at 100 %, and
    /// a quiet week known from earlier readings alone: two finished weeks.
    func testAnEarlierHitAndAnEarlierQuietWeekAreTwoFinishedWeeks() async throws {
        let reset = 57 * day, quiet = 50 * day
        try await weekly(62, reset: reset, from: 54 * day, to: 54 * day + hour)
        try await importing([imported(100, at: 52 * day, reset: reset),
                             imported(88, at: quiet - 3 * minute, reset: quiet)], start: clock)
        let found = try await facts(days: 30)
        XCTAssertEqual(found.weekly?.seen, 2)
        XCTAssertEqual(found.weekly?.partlySeen, 0)
        XCTAssertEqual(found.weekly?.reached, [
            .init(at: date(52 * day), windowEnd: date(reset), access: .unknown, fromEarlierReading: true)])
        XCTAssertEqual(found.weekly?.highestOther, 88, "the earlier quiet week's")
        XCTAssertEqual(found.closed?.stops, 0, "an earlier reading proves no stop")
    }

    /// Two weeks of one Claude model, the newer sent without its name.
    func testAModelKeepsItsNameAndItsWeeks() async throws {
        let first = 50 * day, second = 57 * day
        for (reset, percent) in [(first, 100.0), (second, 30)] {
            try await poll(from: reset - 20 * minute, to: reset - 2 * minute) { t in
                claude(five: L(5, reset + hour), weekly: L(20, reset),
                       models: [M(key: "model-a", used: percent, reset: reset, name: "Model A")], at: t)
            }
        }
        try await sql("UPDATE model_limit_series SET limit_name = NULL WHERE polled_at > \(time(first))")
        let found = try await facts(.claude, days: 30)
        XCTAssertEqual(found.models.map(\.key), ["model-a"])
        XCTAssertEqual(found.models.first?.name, "Model A", "the kept name, not the key")
        XCTAssertEqual(found.models.first?.windows.seen, 2)
        XCTAssertEqual(found.models.first?.windows.reached.map(\.at), [date(first - 20 * minute)])
        XCTAssertEqual(found.models.first?.windows.highestOther, 30)
        XCTAssertEqual(found.weekly?.reached, [])
    }

    // MARK: A model's name in every range

    /// A Claude model's week of readings near `reset`, named `name` (nil: sent without one).
    private func modelWeek(_ reset: TimeInterval, _ percent: Double = 30, name: String?,
                           account: AccountKey? = nil) async throws {
        try await poll(from: reset - 20 * minute, to: reset - 2 * minute) { t in
            claude(five: L(5, reset + hour), weekly: L(20, reset),
                   models: [M(key: "model-a", used: percent, reset: reset, name: name ?? "unnamed")],
                   account: account, at: t)
        }
        if name == nil {
            try await sql("""
                UPDATE model_limit_series SET limit_name = NULL
                WHERE polled_at >= \(time(reset - 20 * minute)) AND polled_at <= \(time(reset))
                """)
        }
    }

    private func modelNames(_ tool: Tool = .claude) async throws -> [String?] {
        var names: [String?] = []
        for days in [7.0, 30, 365] {
            let found = try await facts(tool, days: days)
            XCTAssertEqual(found.models.map(\.key), ["model-a"], "\(days) days")
            names.append(found.models.first?.name)
        }
        return names
    }

    /// Named only in readings long before the runs and models a 7-day range reads from.
    func testAModelNamedLongAgoHasTheSameNameInEveryRange() async throws {
        try await modelWeek(5 * day, name: "Fable")
        try await modelWeek(57 * day, name: nil)
        let names = try await modelNames()
        XCTAssertEqual(names, ["Fable", "Fable", "Fable"])
    }

    /// Of two older names the newer is kept; another account's newer name, a name read at or after
    /// the clock, and a recent row with no name change nothing.
    func testTheNewestOwnNameBeforeTheClockIsTheName() async throws {
        let other = AccountKey(rawValue: "claude:synthetic-b")
        try await modelWeek(5 * day, name: "Old name")
        try await modelWeek(10 * day, name: "New name")
        try await modelWeek(33 * day, name: "Another account", account: other)
        try await modelWeek(57 * day, name: nil)
        try await modelWeek(clock + 20 * minute, name: "After the clock")
        let names = try await modelNames()
        XCTAssertEqual(names, ["New name", "New name", "New name"])
    }

    /// A name read by the tool before Kvotar watched the account, then Kvotar's own unnamed rows.
    func testAnEarlierReadingsNameIsTheNameInEveryRange() async throws {
        try await modelWeek(57 * day, name: nil)
        var named = imported(40, at: 5 * day - hour, reset: 5 * day, limit: "model-a", tool: .claude)
        named.reading.limitName = "Fable"
        try await importing([named], start: clock, tool: .claude)
        let names = try await modelNames()
        XCTAssertEqual(names, ["Fable", "Fable", "Fable"])
    }

    /// An earlier reading's name and Kvotar's own: the newer own name is kept, and a later reading
    /// of a window that is not a week cannot take its place.
    func testANewerOwnNameBeatsAnOlderEarlierReading() async throws {
        var named = imported(40, at: 5 * day - hour, reset: 5 * day, limit: "model-a", tool: .claude)
        named.reading.limitName = "Imported name"
        try await importing([named], start: clock, tool: .claude)
        try await modelWeek(10 * day, name: "Own name")
        try await modelWeek(20 * day, name: "Not a week")
        try await sql("""
            UPDATE model_limit_series SET window_seconds = 18000
            WHERE limit_name = 'Not a week'
            """)
        try await modelWeek(57 * day, name: nil)
        let names = try await modelNames()
        XCTAssertEqual(names, ["Own name", "Own name", "Own name"])
    }

    /// The name is the only thing the lookup moves: with every name gone the windows are the same.
    func testTheNameMovesNoOtherFactOfTheWindows() async throws {
        try await modelWeek(5 * day, 100, name: "Fable")
        try await modelWeek(50 * day, 70, name: nil)
        try await modelWeek(57 * day, name: nil)
        let unnamed = { (facts: Facts) in
            facts.windows.map { w -> Facts.Window in
                guard case .model(let key, _) = w.limit else { return w }
                return Facts.Window(
                    limit: .model(key: key, name: nil), start: w.start, scheduledEnd: w.scheduledEnd,
                    actualEnd: w.actualEnd, endedEarly: w.endedEarly, peak: w.peak, firstHitAt: w.firstHitAt,
                    hitFromEarlierReading: w.hitFromEarlierReading, access: w.access,
                    completeness: w.completeness, lastReadAt: w.lastReadAt, planAtStart: w.planAtStart,
                    planAtEnd: w.planAtEnd, planAtHit: w.planAtHit, planChangedInside: w.planChangedInside)
            }
        }
        var named: [Facts] = []
        for days in [7.0, 30, 365] { named.append(try await facts(.claude, days: days)) }
        XCTAssertEqual(named.map { $0.models.first?.name }, ["Fable", "Fable", "Fable"])
        try await sql("UPDATE model_limit_series SET limit_name = NULL")
        for (days, before) in zip([7.0, 30, 365], named) {
            let after = try await facts(.claude, days: days)
            XCTAssertEqual(after.models.first?.name, nil)
            XCTAssertEqual(unnamed(after), unnamed(before), "\(days) days")
            XCTAssertEqual(after.closed, before.closed)
            XCTAssertEqual(after.coverage, before.coverage)
            XCTAssertEqual(after.unplacedWeekly, before.unplacedWeekly)
            XCTAssertEqual(after.changes, before.changes)
        }
        XCTAssertEqual(named[2].models.first?.windows.seen, 3)
    }

    /// An earlier hit and a later own one in one week: the first is the hit, with no access known.
    func testAccessFollowsTheFirstHit() async throws {
        let reset = 57 * day
        try await weekly(100, reset: reset, from: 55 * day, to: 55 * day + hour)
        let own = try await facts(days: 30)
        XCTAssertEqual(windows(own, .accountWeekly).map(\.access), [.closed])
        try await importing([imported(100, at: 53 * day, reset: reset)], start: clock)
        let both = try await facts(days: 30)
        XCTAssertEqual(windows(both, .accountWeekly).map(\.firstHitAt), [date(53 * day)])
        XCTAssertEqual(windows(both, .accountWeekly).map(\.access), [.unknown])
        XCTAssertEqual(both.closed?.stops, 1, "the own closing still counts")
    }

    /// Imported 200 days before the clock, watched from 150: past the plan check's own limits.
    func testAnOldImportIsReadWhole() async throws {
        let end = 210 * day
        try await weekly(20, reset: 63 * day, from: 60 * day, to: 60 * day + hour)
        try await importing([imported(100, at: 10 * day, reset: 12 * day)], start: 61 * day)
        let year = try await facts(days: 365, at: end)
        let old = try XCTUnwrap(windows(year, .accountWeekly).first)
        XCTAssertEqual(old.actualEnd, date(12 * day))
        XCTAssertEqual(old.peak, 100)
        XCTAssertEqual(old.access, .unknown)
        XCTAssertEqual(year.coverage, .init(stopsFrom: date(60 * day), ownReadingsFrom: date(60 * day),
                                            earlierReadingsFrom: date(10 * day)))
    }

    func testAnImportFollowedOnlyByWithdrawnZerosStaysOpen() async throws {
        try await weekly(0, reset: nil, from: 59 * day, to: 59 * day + hour)
        try await importing([imported(40, at: 58 * day, reset: 62 * day)], start: clock)
        let found = try await facts(days: 30)
        XCTAssertNil(found.weekly)
        let later = try await facts(days: 30, at: 63 * day)
        XCTAssertEqual(later.weekly?.partlySeen, 1, "it ends at its reset, last read long before")
    }

    // MARK: The range and the clock only select

    func testAHitBeforeTheRangeIsTheSameHitInEveryRange() async throws {
        // Full on Monday (four days before the clock), access closed for ten minutes, then
        // credits; the week ends a day before the clock.
        let reset = clock - day, hit = clock - 4 * day
        let credits = { (on: Bool) in
            ExtraUsage(isEnabled: on, monthlyLimit: 5_000, usedCredits: on ? 10 : nil, currency: "USD",
                       currencyExponent: 2)
        }
        try await poll(from: hit - 10 * minute, to: hit + hour) { t in
            claude(five: L(5, hit + 4 * hour), weekly: L(t < hit ? 99 : 100, reset),
                   extra: credits(t >= hit + 10 * minute), at: t)
        }
        var seen: [[Facts.Window]] = []
        for days in [2.0, 7, 30, 365] {
            let found = try await facts(.claude, days: days)
            seen.append(windows(found, .accountWeekly))
            XCTAssertEqual(found.closed?.stops, days == 2 ? 0 : 1, "\(days) days")
        }
        XCTAssertEqual(seen[0].map(\.firstHitAt), [date(hit)])
        XCTAssertEqual(seen[0].map(\.peak), [100])
        XCTAssertEqual(seen[0].map(\.access), [.closed])
        for other in seen.dropFirst() { XCTAssertEqual(other, seen[0]) }
    }

    func testNothingAtTheClockCounts() async throws {
        // Closed for an hour; the first reading with access is exactly at the clock.
        let reset = 62 * day
        try await weekly(100, reset: reset, from: clock - hour, to: clock - 2 * minute)
        try await weekly(1, reset: clock + 7 * day, from: clock, to: clock)
        let at = try await facts(days: 7)
        XCTAssertEqual(at.closed?.stops, 1)
        XCTAssertNil(at.closed?.closedSeconds)
        XCTAssertEqual(at.closed?.stillClosed, true)
        XCTAssertNil(at.weekly, "the reading that replaced the week is not known yet")
        let after = try await facts(days: 7, at: clock + 1)
        XCTAssertEqual(after.closed?.closedSeconds, 3_600)
        XCTAssertEqual(after.weekly?.reached.map(\.windowEnd), [date(clock)])
    }

    func testAWindowEndingAtTheClockIsNotInTheRange() async throws {
        try await weekly(50, reset: clock, from: clock - hour, to: clock - 2 * minute)
        let at = try await facts(days: 7)
        XCTAssertNil(at.weekly)
        let after = try await facts(days: 7, at: clock + 1)
        XCTAssertEqual(after.weekly?.seen, 1)
    }

    func testAnUndatedReadingAtTheClockIsLeftOut() async throws {
        try await poll(from: 61 * day, to: 61 * day) { t in claude(five: L(5, t + hour), weekly: L(5, 65 * day), at: t) }
        try await importing([imported(93, at: clock - 2 * day, reset: nil, seconds: nil, tool: .claude),
                             imported(97, at: clock - 40 * day, reset: nil, seconds: nil, tool: .claude),
                             imported(99, at: clock - day, reset: nil, seconds: nil, slot: .primary, tool: .claude),
                             imported(100, at: clock, reset: nil, seconds: nil, tool: .claude)],
                            start: 61 * day, tool: .claude)
        let at = try await facts(.claude, days: 30)
        XCTAssertEqual(at.unplacedWeekly, .init(highestPct: 93, highestAt: date(clock - 2 * day), reachedAt: nil))
        XCTAssertEqual(at.windows, [], "they belong to no week")
        XCTAssertNil(at.closed, "and prove no stop")
        XCTAssertEqual(at.coverage.earlierReadingsFrom, date(clock - 40 * day))
        XCTAssertNil(at.coverage.stopsFrom, "the first run is after the clock")
        let after = try await facts(.claude, days: 30, at: clock + 1)
        XCTAssertEqual(after.unplacedWeekly?.reachedAt, date(clock))
    }

    /// A run that goes on past the clock keeps only its newest figures. The one rise in credit
    /// spending is exactly at the clock, so it is not said of the time before. Runs split on the
    /// hour: asked there, the run before is whole and says credits were there and not spent.
    func testARunReadPastTheClockLendsItNothing() async throws {
        for (offset, access) in [(20 * minute, Facts.Access.unknown), (0, .creditsAvailable)] {
            try startOver()
            let asked = clock + offset, reset = 62 * day, five = asked - 30 * minute
            try await poll(from: asked - hour, to: asked + 10 * minute) { t in
                claude(five: t < five ? L(100, five) : L(2, five + 5 * hour), weekly: L(100, reset),
                       extra: ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: t < asked ? 10 : 14,
                                         currency: "USD", currencyExponent: 2), at: t)
            }
            let crossing = try await runs(.claude).filter { $0.firstAt < time(asked) && $0.lastAt >= time(asked) }
            XCTAssertEqual(crossing.count, offset == 0 ? 0 : 1)
            let at = try await facts(.claude, days: 7, at: asked)
            XCTAssertEqual(windows(at, .fiveHour).map(\.firstHitAt), [date(asked - hour)])
            XCTAssertEqual(windows(at, .fiveHour).map(\.access), [access])
            let after = try await facts(.claude, days: 7, at: asked + hour)
            XCTAssertEqual(windows(after, .fiveHour).map(\.access), [.creditsSpent])
        }
    }

    // MARK: Stops

    func testAKnownAndAnUnknownClosingWithholdTheTotal() async throws {
        let reset = 62 * day
        // Ten minutes, seen to its end; then one whose end nobody read.
        try await weekly(100, reset: reset, from: 50 * day, to: 50 * day + 8 * minute)
        try await weekly(10, reset: reset, from: 50 * day + 10 * minute, to: 50 * day + 20 * minute)
        let one = try await facts(days: 30)
        XCTAssertEqual(one.closed?.closedSeconds, 600)
        try await weekly(100, reset: reset, from: 52 * day, to: 52 * day + 8 * minute)
        try await weekly(10, reset: reset, from: 53 * day, to: 53 * day + 8 * minute)
        let both = try await facts(days: 30)
        XCTAssertEqual(both.closed, .init(stops: 2, lastAt: date(52 * day), closedSeconds: nil, withoutLength: 1,
                                          stillClosed: false))
    }

    func testTwoClosingsInOneStopAreOneStop() async throws {
        let start = 50 * day
        try await poll(from: start, to: start + 50 * minute) { t in
            let closed = t < start + 10 * minute || (t >= start + 20 * minute && t < start + 40 * minute)
            return claude(five: L(5, start + 4 * hour), weekly: L(t < start + 50 * minute ? 100 : 5, 52 * day),
                          extra: ExtraUsage(isEnabled: !closed, monthlyLimit: 5_000, usedCredits: closed ? nil : 10,
                                            currency: "USD", currencyExponent: 2), at: t)
        }
        let found = try await facts(.claude, days: 30)
        XCTAssertEqual(found.closed, .init(stops: 1, lastAt: date(start + 20 * minute), closedSeconds: 30 * 60,
                                           withoutLength: 0, stillClosed: false))
    }

    // MARK: Failed reads

    func testAFailedPartIsUnknownNeverNone() async throws {
        try await weekly(100, reset: 57 * day, from: 57 * day - hour, to: 57 * day - 2 * minute,
                         models: [M(key: "model-a", used: 30, reset: 57 * day)])
        struct Refused: Error {}
        func failing(_ part: SQLiteStore.HistoryEvidencePart) async throws -> Facts {
            SQLiteStore.historyEvidenceFaultForTesting = { if $0 == part { throw Refused() } }
            defer { SQLiteStore.historyEvidenceFaultForTesting = nil }
            return try await facts(days: 30)
        }
        let noRuns = try await failing(.runs)
        XCTAssertNil(noRuns.closed, "not a watched range with no stop")
        XCTAssertEqual(noRuns.coverage.stopsFrom, date(57 * day - hour), "the first run was read")
        XCTAssertEqual(windows(noRuns, .accountWeekly).map(\.access), [.unknown])
        XCTAssertEqual(noRuns.weekly?.reached.count, 1)
        XCTAssertEqual(noRuns.unread, [.stops])

        let noFirstRun = try await failing(.firstRun)
        XCTAssertNil(noFirstRun.closed, "the stops cannot be dated")
        XCTAssertNil(noFirstRun.coverage.stopsFrom)
        XCTAssertEqual(noFirstRun.unread, [.stops])
        XCTAssertEqual(noFirstRun.weekly?.reached.count, 1, "the readings are still read")

        let noEnds = try await failing(.windowSources)
        XCTAssertNil(noEnds.weekly, "an early end may be missing")
        XCTAssertEqual(noEnds.models, [], "a model's week ends with the account's")
        XCTAssertEqual(noEnds.closed?.stops, 1)
        XCTAssertEqual(noEnds.unread, [.weekEnds])

        let noReadings = try await failing(.readings)
        XCTAssertEqual(noReadings.windows, [])
        XCTAssertEqual(noReadings.unread, [.readings])
        XCTAssertFalse(noReadings.isEmpty)

        let noChanges = try await failing(.changes)
        XCTAssertEqual(noChanges.unread, [.changes])
        let all = try await facts(days: 30)
        XCTAssertEqual(all.unread, [])
        XCTAssertEqual(all.models.map(\.windows.seen), [1])
        XCTAssertEqual(all.closed?.stops, 1)
    }

    // MARK: Widths

    /// Readings stored before widths were, their width known only from a change recorded far
    /// before the range: the same week in 7 and 30 days.
    func testAWidthlessWeekIsRecoveredInEveryRange() async throws {
        try await store.writeDiscontinuityEvents(tool: .codex, observedAt: date(5 * day), events: [
            .init(eventType: .windowWidthChanged, windowType: "5h", oldValue: "18000", newValue: "604800",
                  utilizationPct: nil)], account: codexKey)
        let reset = 57 * day
        try await weekly(62, reset: reset, from: reset - hour, to: reset - 2 * minute, inPrimary: true)
        try await sql("""
            UPDATE quota_series SET primary_window_seconds = NULL;
            DELETE FROM weekly_window_polls; DELETE FROM weekly_windows; DELETE FROM reading_runs
            """)
        for days in [7.0, 30] {
            let found = try await facts(days: days)
            XCTAssertEqual(windows(found, .accountWeekly).map(\.actualEnd), [date(reset)], "\(days) days")
            XCTAssertEqual(windows(found, .accountWeekly).map(\.peak), [62], "\(days) days")
            XCTAssertNil(found.fiveHour)
            XCTAssertEqual(found.coverage.ownReadingsFrom, date(reset - hour))
        }
    }

    // MARK: Readings no window can hold

    private func widthChange(at t: TimeInterval) async throws {
        try await store.writeDiscontinuityEvents(tool: .codex, observedAt: date(t), events: [
            .init(eventType: .windowWidthChanged, windowType: "5h", oldValue: "604800", newValue: "18000",
                  utilizationPct: nil)], account: codexKey)
    }

    private func forgetWidths() async throws {
        try await sql("""
            UPDATE quota_series SET primary_window_seconds = NULL;
            DELETE FROM weekly_window_polls; DELETE FROM weekly_windows
            """)
    }

    /// A window that has not started: 0 %, its reset moving on with each poll, here four weeks
    /// ahead. It is no week, with the width a later change row gives or one stored with it, and it
    /// leaves the real week after it alone, though one of those polls named that week's reset.
    func testAResetThatMovesWithEachPollIsNoWeek() async throws {
        let ahead = 28 * day, reset = 45 * day, start = reset - 7 * day
        for widthStored in [false, true] {
            for polledNearIt in [false, true] {
                try startOver()
                for at in stride(from: 16 * day, through: 20 * day, by: 3 * hour) {
                    try await weekly(0, reset: at + ahead, from: at, to: at, inPrimary: true)
                }
                // With the reset the real week will have.
                try await weekly(0, reset: reset, from: reset - ahead, to: reset - ahead, inPrimary: true)
                let none = try await facts(days: 365, at: 21 * day)
                XCTAssertEqual(none.windows, [])
                if polledNearIt {
                    for used in 1...6 {
                        let at = start + Double(used) * day
                        try await weekly(Double(used * 10), reset: reset, from: at, to: at + 4 * minute, inPrimary: true)
                    }
                }
                if !widthStored { try await forgetWidths() }
                try await widthChange(at: 50 * day)
                for days in [30.0, 365] {
                    let found = try await facts(days: days)
                    let note = "stored \(widthStored), real week \(polledNearIt), \(days) days"
                    XCTAssertEqual(found.windows.map(\.actualEnd), polledNearIt ? [date(reset)] : [], note)
                    XCTAssertEqual(found.windows.map(\.peak), polledNearIt ? [60] : [], note)
                    XCTAssertEqual(found.windows.map(\.endedEarly), polledNearIt ? [false] : [], note)
                    XCTAssertEqual(found.coverage.ownReadingsFrom, polledNearIt ? date(start + day) : nil, note)
                }
            }
        }
    }

    /// The same at a week's own distance: nothing contradicts the width, yet no week runs. A week
    /// read before it ends there once another is read, as with the 0 % that names no reset.
    func testAWeekThatHasNotStartedIsNoSeriesOfWeeks() async throws {
        let gone = 45 * day, reset = 48 * day
        for replaced in [false, true] {
            try startOver()
            try await weekly(40, reset: reset, from: gone - day, to: gone - 2 * minute, inPrimary: true)
            for at in stride(from: gone, through: gone + 8 * day, by: 2 * hour) {
                try await weekly(0, reset: at + week, from: at, to: at, inPrimary: true)
            }
            if replaced {
                try await weekly(5, reset: 61 * day, from: 54 * day, to: 54 * day + hour, inPrimary: true)
            }
            try await forgetWidths()
            try await widthChange(at: 56 * day)
            for days in [30.0, 365] {
                let found = try await facts(days: days)
                XCTAssertEqual(found.windows.map(\.actualEnd), [date(replaced ? gone : reset)], "\(replaced)")
                XCTAssertEqual(found.windows.map(\.peak), [40])
            }
        }
    }

    private typealias Idle = (at: TimeInterval, used: Double, reset: TimeInterval)

    /// Main-window readings with no width saved, before the change row that names it.
    private func widthless(_ readings: [Idle], width: Int) async throws {
        try startOver()
        for r in readings { try await write(main(r.used, reset: r.reset, seconds: width), at: r.at) }
        try await forgetWidths()
        try await store.writeDiscontinuityEvents(tool: .codex, observedAt: date(59 * day), events: [
            .init(eventType: .windowWidthChanged, windowType: nil, oldValue: String(width),
                  newValue: width == 18_000 ? "604800" : "18000", utilizationPct: nil)], account: codexKey)
    }

    /// A few polls before first use, whatever lies between them: only the window that started
    /// counts. Beside even gaps: polls seconds apart that name one reset, and one reset more than a
    /// minute off.
    func testAFewIdlePollsBeforeFirstUseAddNoWindow() async throws {
        // Each poll's second, and how far its reset is from a full window ahead.
        var runs: [[(TimeInterval, TimeInterval)]] = [[(0, 0), (120, 0), (121, -1), (122, -2), (123, -3)],
                                                      [(0, 0), (120, -70), (240, 0)],
                                                      [(0, 0), (30, 0)]]
        for gap in [118.0, 122] {
            for polls in 2...4 { runs.append((0..<polls).map { (Double($0) * gap, 0) }) }
        }
        for (width, limit) in [(604_800, Facts.Limit.accountWeekly), (18_000, .fiveHour), (30 * 86_400, .monthWindow)] {
            for run in runs {
                let wake = 25 * day, wide = TimeInterval(width)
                let used = wake + run[run.count - 1].0 + 94, reset = used + wide
                var readings: [Idle] = []
                for (second, off) in run { readings.append((wake + second, 0, wake + second + wide + off)) }
                readings += [(used + 2, 5, reset), (used + 122, 6, reset)]
                try await widthless(readings, width: width)
                for days in [40.0, 365] {
                    let found = try await facts(days: days)
                    let note = "\(width), \(run), \(days) days"
                    XCTAssertEqual(windows(found, limit).map(\.actualEnd), [date(reset)], note)
                    XCTAssertEqual(found.windows.map(\.peak), [6], note)
                }
            }
        }
    }

    /// Idle polls four weeks ahead, one of them eight seconds from the reset of a week that later
    /// reaches 100 %.
    func testIdlePollsNeverEraseALaterWeek() async throws {
        let reset = 45 * day, hit = reset - 2 * day
        for gap in [118.0, 122] {
            for polls in [2, 3] {
                let first = reset - 8 - 28 * day - gap
                var readings: [Idle] = []
                for n in 0..<polls {
                    let at = first + Double(n) * gap
                    readings.append((at, 0, at + 28 * day))
                }
                readings += [(hit - day, 60, reset), (hit, 100, reset)]
                try await widthless(readings, width: 604_800)
                for days in [30.0, 365] {
                    let found = try await facts(days: days)
                    XCTAssertEqual(windows(found, .accountWeekly).map(\.firstHitAt), [date(hit)], "\(gap), \(polls)")
                    XCTAssertEqual(found.windows.map(\.actualEnd), [date(reset)])
                    XCTAssertEqual(found.coverage.ownReadingsFrom, date(hit - day))
                }
            }
        }
    }

    /// A week nobody used, replaced early by another: the reset jumps, and does not move with the poll.
    func testAnUnusedWeekReplacedEarlyIsStillAWeek() async throws {
        try await widthless([(40 * day, 0, 42 * day), (41 * day, 0, 48 * day)], width: 604_800)
        let found = try await facts(days: 30)
        XCTAssertEqual(windows(found, .accountWeekly).map(\.actualEnd), [date(41 * day), date(48 * day)])
    }

    /// The control: zeros with one fixed reset are a window nobody used, whatever the gap.
    func testZerosWithOneResetAreStillAWindow() async throws {
        for (width, limit) in [(604_800, Facts.Limit.accountWeekly), (18_000, .fiveHour), (30 * 86_400, .monthWindow)] {
            for gap in [30.0, 60, 118, 122] {
                let reset = 45 * day
                var readings: [Idle] = []
                for n in 0..<4 { readings.append((reset - 1000 + Double(n) * gap, 0, reset + Double(n % 2))) }
                try await widthless(readings, width: width)
                for days in [30.0, 365] {
                    let found = try await facts(days: days)
                    XCTAssertEqual(windows(found, limit).map(\.actualEnd), [date(reset + 1)], "\(width), \(gap)")
                    XCTAssertEqual(found.windows.map(\.peak), [0])
                    XCTAssertEqual(found.windows.map(\.lastReadAt), [date(reset - 1000 + 3 * gap)])
                }
            }
        }
    }

    /// Four weeks wide and started: its last seven days would fit a week, and are still not one.
    func testAWidthTheResetsReadingsContradictIsNotUsed() async throws {
        let reset = 45 * day
        for at in stride(from: reset - 27 * day, to: reset, by: 12 * hour) {
            try await weekly(30, reset: reset, from: at, to: at, inPrimary: true)
        }
        try await forgetWidths()
        try await widthChange(at: 50 * day)
        for days in [15.0, 30, 365] {
            let found = try await facts(days: days)
            XCTAssertEqual(found.windows, [], "\(days) days")
            XCTAssertNil(found.coverage.ownReadingsFrom, "\(days) days")
        }
    }

    /// Rising use inside one reset's seven days is a week, and so is one nobody used.
    func testARealWidthlessWeekCountsUsedOrNot() async throws {
        let reset = 45 * day, start = reset - 7 * day
        for used in [10.0, 0] {
            try startOver()
            for n in 0..<7 {
                let at = start + Double(n) * day
                try await weekly(Double(n) * used, reset: reset, from: at, to: at + 6 * minute, inPrimary: true)
            }
            try await weekly(6 * used, reset: reset, from: reset - hour, to: reset - 2 * minute, inPrimary: true)
            try await forgetWidths()
            try await widthChange(at: 50 * day)
            for days in [30.0, 365] {
                let found = try await facts(days: days)
                XCTAssertEqual(windows(found, .accountWeekly).map(\.actualEnd), [date(reset)])
                XCTAssertEqual(found.windows.map(\.peak), [6 * used])
                XCTAssertEqual(found.windows.map(\.completeness), [.seen])
                XCTAssertEqual(found.coverage.ownReadingsFrom, date(start))
            }
        }
    }

    /// Weeks nobody used, each read once at the same hour: the same distance, but each reset had
    /// passed before the next was read.
    func testWeeksReadOnceEachAreStillWeeks() async throws {
        let ends = [38 * day, 45 * day, 52 * day]
        for end in ends { try await weekly(0, reset: end, from: end - 6 * day, to: end - 6 * day, inPrimary: true) }
        let found = try await facts(days: 30)
        XCTAssertEqual(windows(found, .accountWeekly).map(\.actualEnd), ends.map(date))
    }

    /// Every limit: a reset further ahead than the limit's window is wide is no reading of it.
    func testNoLimitTakesAReadingItsWindowCannotHold() async throws {
        for (width, limit) in [(18_000, Facts.Limit.fiveHour), (30 * 86_400, .monthWindow), (604_800, .accountWeekly)] {
            for (past, count) in [(60.0, 1), (61, 0)] {
                try startOver()
                let at = 20 * day, reset = at + TimeInterval(width) + past
                try await write(main(30, reset: reset, seconds: width), at: at)
                let found = try await facts(days: 40)
                XCTAssertEqual(windows(found, limit).count, count, "\(width) and \(past)")
                XCTAssertEqual(found.windows.count, count)
            }
        }
        try startOver()
        let at = 40 * day
        try await write(codex(weekly: L(20, at + 5 * day), models: [M(key: "model-a", used: 30, reset: at + 9 * day)],
                              at: at), at: at)
        try await poll(from: at, to: at) { t in
            claude(five: L(5, t + 6 * hour), weekly: L(9, t + 9 * day), at: t)
        }
        let onCodex = try await facts(days: 30), onClaude = try await facts(.claude, days: 30)
        XCTAssertEqual(onCodex.windows.map(\.limit), [.accountWeekly])
        XCTAssertEqual(onClaude.windows, [])
    }

    // MARK: Months

    /// A provider window 30 or 31 days wide, in the main slot, on its own dates.
    private func monthReading(_ percent: Double, reset: TimeInterval, days: Int, at: TimeInterval) -> QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: percent, primaryResetsAt: date(reset),
                      primaryWindowSeconds: days * 86_400, secondaryUsedPct: nil, secondaryResetsAt: nil,
                      rateLimitReached: percent >= 100, accountKey: codexKey)
    }

    func testAMonthLongWindowIsItsOwnLimit() async throws {
        for (width, reached) in [(30, true), (31, true), (30, false)] {
            try startOver()
            let first = 56 * day, open = first + TimeInterval(width) * day
            // Last read ten days before its end; its first hit 26 days before the clock.
            try await poll(from: first - 22 * day, to: first - 22 * day + 10 * minute) {
                monthReading(80, reset: first, days: width, at: $0)
            }
            let last = first - 10 * day
            try await poll(from: last - 10 * minute, to: last) {
                monthReading(reached ? 100 : 99, reset: first, days: width, at: $0)
            }
            try await poll(from: 57 * day, to: 57 * day + hour) { monthReading(4, reset: open, days: width, at: $0) }
            var seen: [[Facts.Window]] = []
            for days in [7.0, 30, 365] {
                let found = try await facts(days: days)
                XCTAssertNil(found.monthPool)
                XCTAssertNil(found.fiveHour, "a month is no 5-hour window")
                XCTAssertNil(found.weekly)
                XCTAssertEqual(found.monthWindow?.seen, reached ? 1 : 0, "the open month is not counted")
                XCTAssertEqual(found.monthWindow?.partlySeen, reached ? 0 : 1)
                XCTAssertEqual(found.monthWindow?.reached.map(\.at) ?? [], reached ? [date(last - 10 * minute)] : [])
                XCTAssertEqual(found.monthWindow?.reached.map(\.access) ?? [], reached ? [.closed] : [])
                seen.append(found.windows)
                XCTAssertEqual(found.coverage, .init(stopsFrom: date(first - 22 * day), ownReadingsFrom: nil,
                                                     earlierReadingsFrom: nil), "a monthly limit is no weekly reading")
            }
            XCTAssertEqual(seen[0], seen[1])
            XCTAssertEqual(seen[0], seen[2])
        }
    }

    func testACalendarMonthPoolIsItsOwnLimit() async throws {
        // 15 January 2027 is `base`; the pool resets on 1 March, 31 days before 1 April.
        let march = TimeInterval(1_803_859_200 - 1_800_000_000), april = march + 31 * day
        func pool(_ percent: Double, reset: TimeInterval, at: TimeInterval, account: AccountKey? = nil) -> QuotaSnapshot {
            codex(account: account, monthly: MonthlyLimit(
                limitAmount: 1_000, usedAmount: percent * 10, remainingPercent: Int(100 - percent),
                resetsAt: date(reset), unit: .credits), at: at)
        }
        for reached in [true, false] {
            try startOver()
            let last = april - 10 * day
            try await poll(from: march - 2 * hour, to: march - 2 * minute) { pool(40, reset: march, at: $0) }
            try await poll(from: last - 10 * minute, to: last) { pool(reached ? 100 : 99, reset: april, at: $0) }
            try await poll(from: april + day, to: april + day + hour) { pool(3, reset: april + 30 * day, at: $0) }
            var newest: [Facts.Window] = []
            for days in [7.0, 30, 365] {
                let found = try await facts(days: days, at: april + 3 * day)
                XCTAssertNil(found.monthWindow)
                XCTAssertNil(found.weekly)
                let months = windows(found, .monthPool)
                XCTAssertEqual(months.count, days == 365 ? 2 : 1, "the open month is not counted")
                let month = try XCTUnwrap(months.last)
                newest.append(month)
                XCTAssertEqual(month.start, date(march))
                XCTAssertEqual(month.actualEnd, date(april))
                XCTAssertFalse(month.endedEarly)
                XCTAssertEqual(month.completeness, reached ? .seen : .partlySeen)
                XCTAssertEqual(month.firstHitAt, reached ? date(last - 10 * minute) : nil)
                XCTAssertEqual(month.peak, reached ? 100 : 99)
                XCTAssertEqual(found.coverage.stopsFrom, date(march - 2 * hour))
                XCTAssertNil(found.coverage.ownReadingsFrom)
            }
            XCTAssertEqual(newest[0], newest[1])
            XCTAssertEqual(newest[0], newest[2])
        }
    }

    // MARK: Another account in the same store

    func testAnotherAccountsRowsOfEveryKindChangeNothing() async throws {
        let other = AccountKey(rawValue: "codex:synthetic-b")
        let own = { [self] in
            try await weekly(55, reset: 57 * day, from: 57 * day - hour, to: 57 * day - 2 * minute)
        }
        try await own()
        let alone = try await facts(days: 365)
        XCTAssertEqual(alone.weekly?.seen, 1)

        try startOver()
        let pool = MonthlyLimit(limitAmount: 1_000, usedAmount: 1_000, remainingPercent: 0,
                                resetsAt: date(17 * day), unit: .credits)
        try await poll(from: 10 * day, to: 10 * day + 10 * minute) { t in
            codex(five: L(100, t + hour), weekly: L(100, 14 * day), models: [M(key: "model-a", used: 100, reset: 14 * day)],
                  account: other, monthly: pool, at: t)
        }
        // Its week replaced early, so an end is recorded; a width change; a month's window.
        try await weekly(3, reset: 19 * day, from: 12 * day, to: 12 * day + 10 * minute, account: other)
        try await store.writeDiscontinuityEvents(tool: .codex, observedAt: date(12 * day), events: [
            .init(eventType: .windowWidthChanged, windowType: "5h", oldValue: "18000", newValue: "604800",
                  utilizationPct: nil),
            .init(eventType: .planChanged, windowType: nil, oldValue: "plus", newValue: "pro", utilizationPct: nil),
        ], account: other)
        try await importing([.init(sessionId: nil, headerAccount: other, reading: PastLimitReading(
            tool: .codex, source: .codexLog, account: nil, readAt: time(4 * day), slot: .secondary, usedPct: 100,
            resetsAt: time(7 * day), windowSeconds: 604_800))], start: 13 * day)
        try await own()
        let beside = try await facts(days: 365)
        XCTAssertEqual(beside.windows.map(\.limit), alone.windows.map(\.limit))
        XCTAssertEqual(beside.windows, alone.windows)
        XCTAssertEqual(beside.closed, alone.closed)
        XCTAssertEqual(beside.coverage, alone.coverage)
        XCTAssertEqual(beside.changes.filter { $0.kind != .accountSwitched }, [])
    }

    // MARK: Plans

    /// A Codex reading that carries its plan name, as the adapter sends it.
    private func onPlan(_ plan: String, weekly percent: Double, reset: TimeInterval, at: TimeInterval) -> QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: 5, primaryResetsAt: date(at + 4 * hour),
                      primaryWindowSeconds: 18_000, secondaryUsedPct: percent, secondaryResetsAt: date(reset),
                      secondaryWindowSeconds: 604_800, rateLimitReached: percent >= 100, planType: plan,
                      accountKey: codexKey)
    }

    /// Folds every poll but the newest into its hour, as the app does, and shows that it did.
    private func cleanUp() async throws {
        let count = { (table: String) in
            try await self.store.withPool { pool in
                try pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)") ?? 0 }
            }
        }
        let before = try await count("poll_snapshots")
        XCTAssertGreaterThan(before, 1)
        try await store.runRetentionCleanup()
        let after = try await count("poll_snapshots"), hours = try await count("history_rollups")
        XCTAssertEqual(after, 1, "every poll but the newest was folded")
        XCTAssertGreaterThan(hours, 0)
    }

    private func planChange(_ from: String, _ to: String, at: TimeInterval) async throws {
        try await store.writeDiscontinuityEvents(tool: .codex, observedAt: date(at), events: [
            .init(eventType: .planChanged, windowType: nil, oldValue: from, newValue: to, utilizationPct: nil)],
            account: codexKey)
    }

    private func planChanges(_ facts: Facts) -> [Date] {
        facts.changes.filter { $0.kind == .planChanged }.map(\.at)
    }

    func testThreeOfTwelveWeeksWereOnTheEarlierPlan() async throws {
        // Twelve weeks after a first one; the switch falls where the third ends.
        // Long before today, so that the cleanup folds them.
        let first = -400 * day + 3 * day, end = first + 12 * week
        for k in 0...12 {
            let reset = first + TimeInterval(k) * week
            try await poll(from: reset - 10 * minute, to: reset - 2 * minute) {
                onPlan(k <= 3 ? "pro" : "max", weekly: k == 2 ? 100 : 40, reset: reset, at: $0)
            }
        }
        let switched = first + 3 * week
        try await poll(from: switched, to: switched) { onPlan("max", weekly: 1, reset: switched + week, at: $0) }
        try await planChange("pro", "max", at: switched)

        for cleaned in [false, true] {
            if cleaned { try await cleanUp() }
            let found = try await facts(days: 12 * 7 + 0.5, at: end + hour)
            let weeks = windows(found, .accountWeekly).suffix(12)
            XCTAssertEqual(weeks.count, 12)
            XCTAssertEqual(weeks.map(\.planAtEnd).filter { $0 == "pro" }.count, 3)
            XCTAssertEqual(weeks.map(\.planAtEnd).filter { $0 == "max" }.count, 9)
            let old = try XCTUnwrap(weeks.first { $0.actualEnd == date(switched) })
            XCTAssertEqual(old.planAtEnd, "pro", "the outgoing plan")
            let new = try XCTUnwrap(weeks.first { $0.start == date(switched) })
            XCTAssertEqual(new.planAtStart, "max", "the incoming plan")
            XCTAssertEqual(weeks.compactMap(\.planAtHit), ["pro"])
            XCTAssertEqual(weeks.map(\.planChangedInside), Array(repeating: false, count: 12), "cleaned \(cleaned)")
        }
    }

    /// The switch itself ends the old window: a new one is there at the next reading.
    func testASwitchThatReplacesTheWeekKeepsBothPlansApart() async throws {
        let at = 50 * day
        try await poll(from: at - hour, to: at - 2 * minute) { onPlan("plus", weekly: 100, reset: 54 * day, at: $0) }
        let reset = at + week - minute
        try await poll(from: at, to: at + hour) { onPlan("pro", weekly: 2, reset: reset, at: $0) }
        try await poll(from: reset - hour, to: reset - 2 * minute) { onPlan("pro", weekly: 30, reset: reset, at: $0) }
        try await planChange("plus", "pro", at: at)
        let found = try await facts(days: 30)
        XCTAssertEqual(windows(found, .accountWeekly).map(\.actualEnd), [date(at), date(reset)])
        XCTAssertEqual(windows(found, .accountWeekly).map(\.planAtEnd), ["plus", "pro"])
        XCTAssertEqual(windows(found, .accountWeekly).map(\.planAtHit), ["plus", nil])
        XCTAssertEqual(windows(found, .accountWeekly).last?.planAtStart, "pro")
        XCTAssertEqual(windows(found, .accountWeekly).last?.planChangedInside, false)
    }

    /// The new window's calculated start lies a day before the old one ended: what was read in
    /// between was read in the old window, on the old plan.
    func testAReplacementsCalculatedStartDoesNotBackdateItsPlan() async throws {
        let at = 50 * day, reset = at + 6 * day
        try await poll(from: at - 2 * day, to: at - 2 * minute, every: 10 * minute) {
            onPlan("plus", weekly: 60, reset: 54 * day, at: $0)
        }
        try await poll(from: at, to: at + hour) { onPlan("pro", weekly: 2, reset: reset, at: $0) }
        try await planChange("plus", "pro", at: at)
        let weeks = windows(try await facts(days: 30), .accountWeekly)
        XCTAssertEqual(weeks.map(\.actualEnd), [date(at), date(reset)])
        XCTAssertEqual(weeks.last?.start, date(at - day))
        XCTAssertEqual(weeks.last?.planAtStart, "pro")
        XCTAssertEqual(weeks.map(\.planChangedInside), [nil, false], "nobody read the first week's start")
    }

    /// One week, its reset unchanged, that a plan change falls in.
    func testAPlanReadAtTheSecondIsNotReplacedByALaterOne() async throws {
        let start = 50 * day, reset = start + week
        // Plus at the very start, Pro two minutes later; and Plus at the hit, then a day unread.
        try await poll(from: start, to: start) { onPlan("plus", weekly: 100, reset: reset, at: $0) }
        try await poll(from: start + 2 * minute, to: start + hour) { onPlan("pro", weekly: 100, reset: reset, at: $0) }
        try await planChange("plus", "pro", at: start + 2 * minute)
        var found = try await facts(days: 30)
        var week = try XCTUnwrap(windows(found, .accountWeekly).first)
        XCTAssertEqual([week.planAtStart, week.planAtHit, week.planAtEnd], ["plus", "plus", "pro"])
        XCTAssertEqual(week.planChangedInside, true)

        try startOver()
        let hit = start + 2 * day
        try await poll(from: start, to: hit - 2 * minute, every: hour) { onPlan("plus", weekly: 40, reset: reset, at: $0) }
        try await poll(from: hit, to: hit) { onPlan("plus", weekly: 100, reset: reset, at: $0) }
        try await poll(from: hit + day, to: hit + day + hour) { onPlan("pro", weekly: 100, reset: reset, at: $0) }
        try await planChange("plus", "pro", at: hit + day)
        found = try await facts(days: 30)
        week = try XCTUnwrap(windows(found, .accountWeekly).first)
        XCTAssertEqual([week.planAtStart, week.planAtHit, week.planAtEnd], ["plus", "plus", "pro"])
        XCTAssertEqual(week.firstHitAt, date(hit))
        XCTAssertEqual(week.planChangedInside, true)
    }

    /// Three plans in one week and back to the first: the ends agree and the week still crossed.
    /// The changes lie before the shorter range, whose list no longer holds them.
    func testAReturnToTheFirstPlanIsStillAChangeInside() async throws {
        let start = 52 * day, reset = start + week
        let plans = ["plus", "pro", "team", "plus"]
        for (k, plan) in plans.enumerated() {
            let from = start + TimeInterval(k) * 10 * minute
            try await poll(from: from, to: from + 8 * minute) { onPlan(plan, weekly: 10, reset: reset, at: $0) }
            if k > 0 { try await planChange(plans[k - 1], plan, at: from) }
        }
        for days in [3.0, 30] {
            let found = try await facts(days: days)
            let week = try XCTUnwrap(windows(found, .accountWeekly).first)
            XCTAssertEqual([week.planAtStart, week.planAtEnd], ["plus", "plus"])
            XCTAssertEqual(week.planChangedInside, true, "\(days) days")
            XCTAssertEqual(planChanges(found).count, days == 3 ? 0 : 3)
        }
    }

    /// `12 months` read at noon on 21 December 2026 starts at midnight of 22 December 2025. A
    /// switch the day before is outside every period and does not make a third of the pair's two.
    func testSettlingStartsWhereTheLongestPeriodDoes() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Belgrade"))
        let at = { (y: Int, m: Int, d: Int, h: Int) -> TimeInterval in
            calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!.timeIntervalSince(self.base)
        }
        let clock = at(2026, 12, 21, 12), june = at(2026, 6, 10, 9), recent = at(2026, 12, 18, 9)
        let year = at(2025, 12, 22, 0)
        try await poll(from: clock - day, to: clock - day) { onPlan("pro", weekly: 5, reset: clock + day, at: $0) }
        try await planChange("pro", "plus", at: june)
        try await planChange("plus", "pro", at: recent)
        func shown(from start: TimeInterval) async throws -> [Date] {
            planChanges(try await store.limitFactsForTesting(.codex, from: date(start), until: date(clock),
                                                             calendar: calendar))
        }
        let ranges = [at(2026, 12, 15, 0), at(2026, 11, 22, 0), year]
        for outside in [true, false] {
            if outside { try await planChange("plus", "pro", at: at(2025, 12, 21, 18)) }
            else { try await planChange("plus", "pro", at: year + hour) }
            let seen = [try await shown(from: ranges[0]), try await shown(from: ranges[1]), try await shown(from: ranges[2])]
            XCTAssertEqual(seen, outside ? [[date(recent)], [date(recent)], [date(june), date(recent)]] : [[], [], []],
                           "a third switch inside the year does fold them")
        }
    }

    /// The plan changed somewhere in two days nobody watched, and a week ended in them.
    func testAPlanChangeNobodyWatchedLeavesThePlanUnknown() async throws {
        let reset = 50 * day
        try await poll(from: reset - day, to: reset - day + hour) { onPlan("plus", weekly: 30, reset: reset, at: $0) }
        try await poll(from: reset + day, to: reset + day + hour) { onPlan("pro", weekly: 3, reset: reset + week, at: $0) }
        try await planChange("plus", "pro", at: reset + day)
        let found = try await facts(days: 30)
        let weeks = windows(found, .accountWeekly)
        XCTAssertEqual(weeks.map(\.actualEnd), [date(reset), date(reset + week)])
        XCTAssertEqual(weeks.map(\.planAtEnd), [nil, "pro"])
        XCTAssertNil(weeks.last?.planAtStart)
    }

    func testPlanChangesAreSettledOverOneIntervalForEveryRange() async throws {
        // Three flips of a pair in 24 days: two of them outside the 7-day range.
        let end = 500 * day
        try await poll(from: end - 26 * day, to: end - 26 * day + hour) {
            onPlan("enterprise", weekly: 10, reset: end - 20 * day, at: $0)
        }
        for (ago, from, to) in [(25.0, "enterprise", "business"), (12, "business", "enterprise"),
                                (1, "enterprise", "business")] {
            try await planChange(from, to, at: end - ago * day)
        }
        for days in [7.0, 30, 365] {
            let found = try await facts(days: days, at: end)
            XCTAssertEqual(planChanges(found), [], "\(days) days")
            XCTAssertEqual(windows(found, .accountWeekly).compactMap(\.planAtEnd), [], "a name in dispute is no plan")
        }
    }

    func testTwoSwitchesLongAgoDoNotHideThisWeeks() async throws {
        let end = 900 * day
        for (ago, from, to) in [(800.0, "plus", "pro"), (700, "pro", "plus"), (2, "plus", "pro")] {
            try await planChange(from, to, at: end - ago * day)
        }
        // The account is proven by one reading.
        try await poll(from: end - day, to: end - day) { onPlan("pro", weekly: 5, reset: end + day, at: $0) }
        for days in [7.0, 30, 365] {
            let found = try await facts(days: days, at: end)
            XCTAssertEqual(planChanges(found), [date(end - 2 * day)], "\(days) days")
        }
    }

    // MARK: Coverage

    /// Full on Monday with no width sent, called weekly on Tuesday: Monday's hit is the week's, so
    /// the record starts on Monday, also when that week is long before the range.
    func testCoverageStartsNoLaterThanAHitItShows() async throws {
        let monday = 10 * day, reset = 14 * day
        try await write(QuotaSnapshot(tool: .codex, primaryUsedPct: 100, primaryResetsAt: date(reset),
                                      primaryWindowSeconds: nil, secondaryUsedPct: nil, secondaryResetsAt: nil,
                                      rateLimitReached: true, accountKey: codexKey), at: monday)
        try await weekly(100, reset: reset, from: monday + day, to: monday + day + hour, inPrimary: true)
        try await weekly(5, reset: 57 * day, from: 55 * day, to: 55 * day + hour, inPrimary: true)
        let near = try await facts(days: 7, at: 15 * day)
        XCTAssertEqual(windows(near, .accountWeekly).map(\.firstHitAt), [date(monday)])
        XCTAssertEqual(near.coverage.ownReadingsFrom, date(monday))
        for days in [3.0, 7, 365] {
            let found = try await facts(days: days)
            XCTAssertEqual(found.coverage.ownReadingsFrom, date(monday), "\(days) days")
        }
    }

    /// The same where Monday's reading is one Codex kept, saved with no width, and Kvotar's first
    /// poll on Tuesday is the only one that calls that reset weekly. The hit is Monday's, and so is
    /// the start of the weekly readings in every range, read near the week or long after it.
    func testAnEarlierHitProvenByTheFirstPollStartsTheCoverage() async throws {
        let monday = 10 * day, tuesday = 11 * day, reset = 14 * day
        try await importing([
            // Older, and no week's: read after its own reset; and a reset nothing calls weekly.
            imported(40, at: 3 * day, reset: 2 * day, seconds: nil, slot: .primary),
            imported(40, at: 5 * day, reset: 8 * day, seconds: nil, slot: .primary),
            imported(100, at: monday, reset: reset, seconds: nil, slot: .primary)], start: tuesday)
        let alone = try await facts(days: 7, at: tuesday)
        XCTAssertNil(alone.coverage.readingsFrom, "nothing says yet that it was a week")

        try await weekly(100, reset: reset, from: tuesday, to: tuesday + hour, inPrimary: true)
        try await weekly(5, reset: 57 * day, from: 55 * day, to: 55 * day + hour, inPrimary: true)
        let expected = Facts.Coverage(stopsFrom: date(tuesday), ownReadingsFrom: date(tuesday),
                                      earlierReadingsFrom: date(monday))
        let near = try await facts(days: 7, at: 15 * day)
        XCTAssertEqual(windows(near, .accountWeekly).map(\.firstHitAt), [date(monday)])
        XCTAssertEqual(near.coverage, expected)
        XCTAssertEqual(near.coverage.readingsFrom, date(monday))
        // At day 60 the 7 days read back to day 13, past Monday and Tuesday.
        for days in [7.0, 30, 365] {
            let found = try await facts(days: days)
            XCTAssertEqual(found.coverage, expected, "\(days) days")
            XCTAssertEqual(found.coverage.readingsFrom, date(monday), "\(days) days")
        }
    }

    /// The only reading that calls a week a week can come at any time after it: a poll that brings
    /// back the old reset on day 27. It is no reading of that week, but it proves the hit of day 10,
    /// so the coverage starts there too, whoever read that hit.
    func testAWidthProvenLongAfterTheWeekMovesTheCoverageWithTheHit() async throws {
        for isEarlier in [true, false] {
            try startOver()
            if isEarlier {
                try await importing([imported(100, at: 10 * day, reset: 14 * day, seconds: nil, slot: .primary)],
                                    start: 27 * day)
            } else {
                try await write(QuotaSnapshot(
                    tool: .codex, primaryUsedPct: 100, primaryResetsAt: date(14 * day), primaryWindowSeconds: nil,
                    secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: true, accountKey: codexKey),
                    at: 10 * day)
            }
            try await write(main(40, reset: 14 * day, seconds: 604_800), at: 27 * day)
            try await write(main(5, reset: 33 * day, seconds: 604_800), at: 28 * day)
            for days in [7.0, 30, 365] {
                let found = try await facts(days: days, at: 35 * day)
                let label = "\(isEarlier ? "earlier" : "own"), \(days) days"
                XCTAssertEqual(windows(found, .accountWeekly).compactMap(\.firstHitAt),
                               days == 7 ? [] : [date(10 * day)], label)
                XCTAssertEqual(found.coverage.readingsFrom, date(10 * day), label)
                XCTAssertEqual(found.coverage.earlierReadingsFrom, isEarlier ? date(10 * day) : nil, label)
                XCTAssertEqual(found.coverage.ownReadingsFrom, date((isEarlier ? 28 : 10) * day), label)
            }
        }
    }

    /// The coverage dates of the three ranges read at `end`, and every weekly peak a range shows.
    private func coverage(at end: TimeInterval, _ label: String, own: TimeInterval?, earlier: TimeInterval? = nil,
                          peaks: [Double], line: UInt = #line) async throws {
        for days in [7.0, 30, 365] {
            let found = try await facts(days: days, at: end)
            XCTAssertEqual(found.coverage.ownReadingsFrom, own.map(date), "\(label), \(days) days", line: line)
            XCTAssertEqual(found.coverage.earlierReadingsFrom, earlier.map(date), "\(label), \(days) days", line: line)
            XCTAssertEqual(windows(found, .accountWeekly).map(\.peak), peaks, "\(label), \(days) days", line: line)
        }
    }

    /// Day 25's zero looks like a week's until day 27's shows that its reset moves with the clock.
    /// The first reading of all is taken at its own reset. No week holds any of them.
    func testAZeroThatALaterPollDisqualifiesStartsNoCoverage() async throws {
        for (percent, reset, at) in [(40.0, 10.0, 10.0), (0, 31, 25), (0, 33, 27), (5, 36, 30)] {
            try await write(main(percent, reset: reset * day, seconds: 604_800), at: at * day)
        }
        try await coverage(at: 40 * day, "own", own: 30 * day, peaks: [5])
    }

    /// The zeros of days 9 and 27 both have their reset 27 days ahead: a window that had not
    /// started, and so is the zero between them, though alone it reads as a week.
    func testAnEarlierZeroThatALaterPollDisqualifiesStartsNoCoverage() async throws {
        try await importing([imported(0, at: 9 * day, reset: 36 * day, seconds: nil, slot: .primary),
                             imported(0, at: 10 * day, reset: 14 * day, slot: .primary)], start: 27 * day)
        try await write(main(0, reset: 54 * day, seconds: 28 * 86_400), at: 27 * day)
        try await write(main(5, reset: 33 * day, seconds: 604_800), at: 28 * day)
        try await coverage(at: 35 * day, "earlier", own: 28 * day, peaks: [5])
    }

    /// A reading of day 1 named the reset of day 57, further ahead than a week reaches. So the
    /// reading of day 55 saved without its width is not known to be a week's, also in a range that
    /// starts long after day 1.
    func testAWidthContradictedLongBeforeTheRangeIsNotUsed() async throws {
        for (percent, at, seconds) in [(20.0, 1.0, nil), (100, 55, nil), (5, 56, 604_800)] as [(Double, Double, Int?)] {
            try await write(QuotaSnapshot(
                tool: .codex, primaryUsedPct: percent, primaryResetsAt: date(57 * day), primaryWindowSeconds: seconds,
                secondaryUsedPct: nil, secondaryResetsAt: nil, rateLimitReached: percent >= 100,
                accountKey: codexKey), at: at * day)
        }
        try await coverage(at: 60 * day, "contradicted", own: 56 * day, peaks: [5])
        let week = try await facts(days: 7, at: 60 * day), year = try await facts(days: 365, at: 60 * day)
        XCTAssertEqual(week.windows, year.windows)
    }

    /// A first reading at the very second of its reset is in no week, whatever table or slot holds
    /// it, so the record starts with the next one, a month later.
    func testAReadingNoWeekTookStartsNoCoverage() async throws {
        let at = 10 * day, first = 40 * day
        for (inPrimary, five) in [(true, false), (false, true), (false, false)] {
            try startOver()
            try await weekly(30, reset: at, from: at, to: at, inPrimary: inPrimary, five: five)
            try await weekly(30, reset: 45 * day, from: first, to: first + hour, inPrimary: inPrimary, five: five)
            let found = try await facts(days: 7)
            XCTAssertEqual(found.coverage.ownReadingsFrom, date(first))
        }
        try await importing([imported(30, at: day, reset: day), imported(30, at: 2 * day, reset: 3 * day)],
                            start: clock)
        let earlier = try await facts(days: 7)
        XCTAssertEqual(earlier.coverage.earlierReadingsFrom, date(2 * day))
        XCTAssertEqual(earlier.coverage.ownReadingsFrom, date(first))
    }

    /// Review 5, finding 4: the page may say there is no limit reading only where the readings
    /// hold none. A 5-hour reading in a window still open starts no coverage date, and is a reading.
    func testReadingsRecordedIsAPositiveCheck() async throws {
        let empty = try await facts(days: 7)
        XCTAssertEqual(empty.readingsRecorded, false)
        try await poll(from: clock - hour, to: clock - hour + 4 * minute) { codex(five: L(5, $0 + 3 * hour), at: $0) }
        let open = try await facts(days: 7)
        XCTAssertNil(open.coverage.readingsFrom, "no week counted it")
        XCTAssertTrue(open.windows.isEmpty, "its window is still open")
        XCTAssertEqual(open.readingsRecorded, true)
    }

    /// Review 6, finding 2: a Codex poll whose only reading is the calendar month's, its month
    /// still open, has no window, no coverage date and no account reading; the runs hold the
    /// reading all the same.
    func testAnOpenCalendarMonthIsARecordedReading() async throws {
        let reset = clock + 20 * day
        try await poll(from: clock - hour, to: clock - hour + 4 * minute) {
            codex(monthly: MonthlyLimit(limitAmount: 1_000, usedAmount: 30, remainingPercent: 97,
                                        resetsAt: date(reset), unit: .credits), at: $0)
        }
        let found = try await facts(days: 30)
        XCTAssertTrue(found.windows.isEmpty, "the month is still open")
        XCTAssertNil(found.coverage.readingsFrom)
        XCTAssertEqual(found.readingsRecorded, true)
    }

    func testCoverageIsTheFirstReadingThatCounts() async throws {
        // The first reading holds the 5-hour limit alone; the weekly starts a day later.
        // All of it long before today, so that the cleanup folds the polls.
        let past = -400 * day
        try await poll(from: past + 40 * day, to: past + 40 * day + 4 * minute) { codex(five: L(5, $0 + hour), at: $0) }
        try await weekly(10, reset: past + 45 * day, from: past + 41 * day, to: past + 41 * day + 4 * minute)
        let expected = Facts.Coverage(stopsFrom: date(past + 40 * day), ownReadingsFrom: date(past + 41 * day),
                                      earlierReadingsFrom: nil)
        let fresh = try await facts(days: 7, at: past + clock)
        XCTAssertEqual(fresh.coverage, expected, "before any cleanup, and before the range")
        try await cleanUp()
        let cleaned = try await facts(days: 7, at: past + clock)
        XCTAssertEqual(cleaned.coverage, expected)

        // Earlier readings of another limit, with no reset, or read after their own, count for nothing.
        try await importing([imported(5, at: past + 30 * day, reset: past + 30 * day + hour, seconds: 18_000, slot: .primary),
                             imported(5, at: past + 31 * day, reset: past + 33 * day, limit: "model-a"),
                             imported(0, at: past + 32 * day, reset: nil),
                             imported(7, at: past + 33 * day, reset: past + 33 * day - hour),
                             imported(9, at: past + 34 * day, reset: past + 37 * day)], start: past + clock)
        let joined = try await facts(days: 7, at: past + clock)
        XCTAssertEqual(joined.coverage, .init(stopsFrom: date(past + 40 * day), ownReadingsFrom: date(past + 41 * day),
                                              earlierReadingsFrom: date(past + 34 * day)))
        XCTAssertEqual(joined.coverage.readingsFrom, date(past + 34 * day))
    }
}

extension HistoryLimitWindowsTests {
    func testContainedReportKeepsFourWeeksAndBothHitsAcrossReaders() async throws {
        let start = 3 * week
        let cut = start + 3 * day + hour
        let now = cut + day
        for i in 0...3 {
            let from = Double(i) * week
            let end = i == 3 ? cut : from + week
            let peak = i == 0 || i == 3 ? 100.0 : 24.0
            try await poll(from: from, to: end - 1, every: 4 * hour) { t in
                codex(five: L(2, t + 5 * hour), weekly: L(t >= end - day ? peak : 7, from + week), at: t)
            }
        }
        let current = codex(five: L(2, cut + 5 * hour), weekly: L(9, cut + week), at: cut)
        try await write(current, at: cut)
        let reader = PlanCheckReader(store: store, table: table)
        func read() async throws -> PlanCheckResult {
            try await reader.read(tool: .codex, account: codexKey, asOf: date(now), calendar: MonthlyRecord.utc)
        }
        func rows(_ result: PlanCheckResult) -> [PlanComparison.Week] {
            result.compare(target: .custom(percent: 100), range: .eight, table: table).weeks
                .filter { $0.limit == .accountWeekly }
        }
        let unanswered = try await read()
        try await reader.saveAnswer(.often, tool: .codex, account: codexKey, asOf: date(now - 60))
        let before = try await read()
        XCTAssertEqual(rows(before).map(\.use), [100, 24, 24, 100])
        XCTAssertEqual(before.recommendation(table: table).heading, .upgrade)

        // One more reading of the old deadline an hour after the saved report ended.
        try await report(end: cut - 2 * hour, scheduled: start + 8 * hour + week, readAt: cut + hour)
        let after = try await read()
        XCTAssertEqual(after.answer, .often)
        XCTAssertEqual(rows(after), rows(before))
        XCTAssertEqual(after.weeklyHistory.recentCountedHits, 2)
        XCTAssertEqual(after.recommendation(table: table), before.recommendation(table: table))
        try await reader.saveAnswer(nil, tool: .codex, account: codexKey, asOf: date(now))
        let cleared = try await read()
        XCTAssertEqual(cleared.recommendation(table: table), unanswered.recommendation(table: table))

        let history = try await facts(days: 30, at: now)
        let weeks = windows(history, .accountWeekly).sorted { $0.start > $1.start }
        XCTAssertEqual(weeks.map(\.start), rows(after).map { Date(timeIntervalSince1970: Double($0.period.start)) })
        XCTAssertEqual(weeks.first?.actualEnd, date(cut))
        let last = await LocalReportPeriod.lastWeek.span(
            snapshot: current, polledAt: date(cut), restored: false, account: codexKey, store: store,
            now: date(now), calendar: MonthlyRecord.utc).interval
        XCTAssertEqual(last?.start, date(start))
        XCTAssertEqual(last?.end, date(cut))
    }
}
