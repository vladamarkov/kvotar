import XCTest
import GRDB
@testable import KvotarCore

/// Codex's saved finished weeks and the per-account record of the history request (migration
/// `v30`; docs/spec/usage-breakdown.md, "Codex's weekly history"). Every id, figure and date
/// here is invented; basis points carry fractions on purpose.
final class SQLiteStoreCodexWeeksTests: XCTestCase {

    private var dbPath: String!
    private var store: SQLiteStore!

    override func setUpWithError() throws {
        dbPath = NSTemporaryDirectory().appending("kvotar-codex-weeks-\(UUID().uuidString).db")
        store = try SQLiteStore(path: dbPath)
    }

    override func tearDown() {
        store = nil
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + s) }
    }

    // MARK: - Fixtures

    private let alice = AccountKey.identified(tool: .codex, userId: "user-synthetic-0001",
                                              workspaceId: "00000000-0000-4000-8000-0000000000a1")
    private let bob = AccountKey.identified(tool: .codex, userId: "user-synthetic-0002",
                                            workspaceId: "00000000-0000-4000-8000-0000000000a1")
    private let week = 604_800

    private func d(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    /// The week 4 Nov 09:00 – 11 Nov 09:00.
    private var start: Date { d("2026-11-04T09:00:00Z") }
    private var end: Date { d("2026-11-11T09:00:00Z") }

    private func report(id: String = "period-synthetic-1", total: Double? = 2_212.4,
                        surface: Bool = true,
                        rows: [CodexWeekReport.Row] = [.init(key: "cli", basisPoints: 1_530.6),
                                                       .init(key: "work_web", basisPoints: 681.8)],
                        complete: Bool? = false, dataAsOf: Date? = nil,
                        readAt: Date? = nil, ends: Date? = nil,
                        window: Int? = 604_800) -> CodexWeekReport {
        CodexWeekReport(periodId: id, plan: "plus", startsAt: start, endsAt: ends ?? end,
                        windowSeconds: window, usedBasisPoints: total, hasSurfaceGroup: surface,
                        rows: surface ? rows : [], accountingComplete: complete,
                        dataAsOf: dataAsOf ?? d("2026-11-12T00:00:00Z"), approximate: true,
                        coverageComplete: true, readAt: readAt ?? d("2026-11-12T10:00:00Z"))
    }

    private func ticket(_ account: AccountKey? = nil,
                        at now: Date? = nil) async throws -> SQLiteStore.CodexHistoryTicket {
        let reserved = await store.beginHistoryAttempt(account: account ?? alice,
                                                       now: now ?? d("2026-11-12T10:00:00Z"))
        return try XCTUnwrap(reserved)
    }

    @discardableResult
    private func accept(_ outcome: CodexHistoryOutcome, account: AccountKey? = nil,
                        at now: Date? = nil) async throws -> SQLiteStore.CodexHistoryAcceptance {
        let t = try await ticket(account, at: now)
        // A new attempt the next day: each accept takes its own ticket.
        try await clearAttempt(account ?? alice)
        return await store.acceptHistory(ticket: t, outcome: outcome,
                                         readAt: now ?? d("2026-11-12T10:00:00Z"),
                                         stillValid: { true })
    }

    private func clearAttempt(_ account: AccountKey) async throws {
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: "UPDATE codex_history_accounts SET last_attempt_at = NULL WHERE account_key = ?",
                               arguments: [account.rawValue])
            }
        }
    }

    private func saved(_ account: AccountKey? = nil) async throws -> [CodexWeekReport] {
        try await store.codexWeekReports(account: account ?? alice)
    }

    private func reply(_ periods: [CodexWeekReport], dropped: Int = 0) -> CodexHistoryOutcome {
        .reply(CodexHistoryReply(periods: periods, dropped: dropped))
    }

    // MARK: - The migration

    /// A database written by a `v29` build keeps its rows and gains three empty tables; the
    /// version moves to 30.
    func testV30MigrationIsAdditive() throws {
        let path = NSTemporaryDirectory().appending("kvotar-codex-v30-\(UUID().uuidString).db")
        defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }
        var migrator = DatabaseMigrator()
        SQLiteStore.registerMigrations(&migrator)
        let pool = try DatabasePool(path: path)
        try migrator.migrate(pool, upTo: "v29_weekly_windows_and_claude_split")
        let tables = ["poll_snapshots", "weekly_windows", "known_accounts"]
        try pool.write { db in
            try db.execute(sql: """
                INSERT INTO poll_snapshots (tool, polled_at, secondary_used_pct, secondary_resets_at,
                                            account_key, plan_type)
                VALUES ('codex', 1793000000, 41.0, 1793300000, 'acct-one', 'plus')
                """)
            try db.execute(sql: """
                INSERT INTO weekly_windows (tool, account_key, scheduled_reset_at, earliest_reset_at,
                    first_seen_at, last_seen_at, last_sighting_seq)
                VALUES ('codex', 'acct-one', 1793300000, 1793300000, 1793000000, 1793000000, 1)
                """)
        }
        func dump() throws -> [String] {
            try pool.read { db in
                try tables.flatMap { table in
                    try Row.fetchAll(db, sql: "SELECT * FROM \(table)").map { "\(table) \($0)" }
                }
            }
        }
        let before = try dump()
        try migrator.migrate(pool)
        XCTAssertEqual(try dump(), before)
        try pool.read { db in
            for table in ["codex_week_reports", "codex_week_report_rows", "codex_history_accounts"] {
                XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)"), 0, table)
            }
            XCTAssertEqual(try String.fetchOne(
                db, sql: "SELECT value FROM settings WHERE key = 'schema_version'"), "30")
        }
    }

    // MARK: - The attempt

    /// The sign-in check runs inside the reserving transaction: when it fails, no ticket and no
    /// attempt is written; when it passes, the attempt is reserved.
    func testTheReservationChecksTheSignInInsideItsTransaction() async throws {
        let now = d("2026-11-12T10:00:00Z")
        let refused = await store.beginHistoryAttempt(account: alice, now: now,
                                                      signInStillPlain: { false })
        XCTAssertNil(refused)
        var state = try await store.codexHistoryState(account: alice)
        XCTAssertNil(state.lastAttemptAt)
        let reserved = await store.beginHistoryAttempt(account: alice, now: now,
                                                       signInStillPlain: { true })
        XCTAssertNotNil(reserved)
        state = try await store.codexHistoryState(account: alice)
        XCTAssertEqual(state.lastAttemptAt, now)
    }

    /// The attempt is written before anything is sent, at most once per 24 hours; a clock set
    /// back counts as within; the setting off, the refusal marker and "no report" each give no
    /// ticket and write nothing.
    func testTheAttemptIsReservedOnlyWhenAllowed() async throws {
        let now = d("2026-11-12T10:00:00Z")
        _ = try await ticket(at: now)
        var state = try await store.codexHistoryState(account: alice)
        XCTAssertEqual(state.lastAttemptAt, now)
        let again = await store.beginHistoryAttempt(account: alice, now: now.addingTimeInterval(23 * 3600))
        XCTAssertNil(again, "within 24 hours")
        let back = await store.beginHistoryAttempt(account: alice, now: now.addingTimeInterval(-3600))
        XCTAssertNil(back, "a clock set back counts as within 24 hours")
        let later = await store.beginHistoryAttempt(account: alice, now: now.addingTimeInterval(24 * 3600))
        XCTAssertNotNil(later)

        // The setting off: no ticket, no attempt row for another account.
        try await store.writeSetting(key: UsageBreakdownSettings.productsEnabledKey, value: "false")
        let off = await store.beginHistoryAttempt(account: bob, now: now)
        XCTAssertNil(off)
        state = try await store.codexHistoryState(account: bob)
        XCTAssertNil(state.lastAttemptAt)
        try await store.writeSetting(key: UsageBreakdownSettings.productsEnabledKey, value: "true")

        // The unidentified account never gets one.
        let unidentified = await store.beginHistoryAttempt(account: .unidentified, now: now)
        XCTAssertNil(unidentified)
    }

    /// 404 is remembered for seven days; 401 leaves a marker until it is cleared.
    func testNoReportIsRememberedForSevenDaysAndARefusalUntilCleared() async throws {
        let now = d("2026-11-12T10:00:00Z")
        try await accept(.noReport, at: now)
        let early = await store.beginHistoryAttempt(
            account: alice, now: now.addingTimeInterval(6 * 86_400 + 23 * 3600))
        XCTAssertNil(early, "6 d 23 h after a 404")
        let late = await store.beginHistoryAttempt(
            account: alice, now: now.addingTimeInterval(7 * 86_400 + 3600))
        XCTAssertNotNil(late, "7 d 1 h after a 404")

        try await clearAttempt(alice)
        let refusal = try await accept(.refused(status: 401), at: now.addingTimeInterval(8 * 86_400))
        XCTAssertTrue(refusal.accepted)
        XCTAssertFalse(refusal.evidenceChanged)
        try await clearAttempt(alice)
        let stopped = await store.beginHistoryAttempt(account: alice,
                                                      now: now.addingTimeInterval(10 * 86_400))
        XCTAssertNil(stopped)
        try await store.clearHistoryRefusal(account: alice)
        let cleared = await store.beginHistoryAttempt(account: alice,
                                                      now: now.addingTimeInterval(10 * 86_400))
        XCTAssertNotNil(cleared)
    }

    /// The stored limits are rounded up, never down: an attempt at .950 s blocks until a full
    /// 24 hours later, and a 404 read at .950 s holds for a full seven days.
    func testFractionalTimesNeverShortenALimit() async throws {
        let now = d("2026-11-12T10:00:00Z").addingTimeInterval(0.95)
        _ = try await ticket(at: now)
        let inside = await store.beginHistoryAttempt(account: alice,
                                                     now: now.addingTimeInterval(86_400 - 0.9))
        XCTAssertNil(inside, "0.9 s inside the 24 hours")
        let outside = await store.beginHistoryAttempt(account: alice,
                                                      now: now.addingTimeInterval(86_400 + 0.05))
        XCTAssertNotNil(outside, "just past the 24 hours, after rounding up")

        try await clearAttempt(alice)
        let readAt = d("2026-11-20T10:00:00Z").addingTimeInterval(0.95)
        try await accept(.noReport, at: readAt)
        try await clearAttempt(alice)
        let early = await store.beginHistoryAttempt(
            account: alice, now: readAt.addingTimeInterval(7 * 86_400 - 0.9))
        XCTAssertNil(early, "0.9 s inside the seven days")
        try await clearAttempt(alice)
        let after = await store.beginHistoryAttempt(
            account: alice, now: readAt.addingTimeInterval(7 * 86_400 + 0.05))
        XCTAssertNotNil(after, "just past the seven days, after rounding up")
    }

    /// A write that runs after its deadline changes nothing, for every outcome; the attempt
    /// reserved earlier stays. Before the deadline the same write is accepted.
    func testTheAcceptingWriteRefusesToCommitAfterItsDeadline() async throws {
        let outcomes: [CodexHistoryOutcome] = [reply([report()]), .noReport,
                                               .refused(status: 401), .rateLimited(retryAfter: 30)]
        for outcome in outcomes {
            let t = try await ticket()
            let late = await store.acceptHistory(ticket: t, outcome: outcome,
                                                 readAt: d("2026-11-12T10:00:00Z"),
                                                 deadline: Date().addingTimeInterval(-0.001),
                                                 stillValid: { true })
            XCTAssertFalse(late.accepted, "\(outcome)")
            let state = try await store.codexHistoryState(account: alice)
            XCTAssertNotNil(state.lastAttemptAt, "the reservation stays")
            XCTAssertNil(state.noReportUntil)
            XCTAssertFalse(state.refused)
            let weeks = try await saved()
            XCTAssertTrue(weeks.isEmpty)
            try await clearAttempt(alice)
        }
        let t = try await ticket()
        let inTime = await store.acceptHistory(ticket: t, outcome: .noReport,
                                               readAt: d("2026-11-12T10:00:00Z"),
                                               deadline: Date().addingTimeInterval(60),
                                               stillValid: { true })
        XCTAssertTrue(inTime.accepted)
    }

    // MARK: - The accepting write

    /// A revoked ticket, the setting turned off (also off then on again), and a failed sign-in
    /// check each make the accepting write change nothing, for every outcome.
    func testTheAcceptingWriteChecksTheTicketTheSettingAndTheSignIn() async throws {
        let outcomes: [CodexHistoryOutcome] = [reply([report()]), .noReport,
                                               .refused(status: 401), .rateLimited(retryAfter: 30)]
        for outcome in outcomes {
            var t = try await ticket()
            try await clearAttempt(alice)
            t.revocation.revoke()
            var result = await store.acceptHistory(ticket: t, outcome: outcome, readAt: end,
                                                   stillValid: { true })
            XCTAssertFalse(result.accepted, "revoked: \(outcome)")

            t = try await ticket()
            try await clearAttempt(alice)
            try await store.writeSetting(key: UsageBreakdownSettings.productsEnabledKey, value: "false")
            try await store.writeSetting(key: UsageBreakdownSettings.productsEnabledKey, value: "true")
            result = await store.acceptHistory(ticket: t, outcome: outcome, readAt: end,
                                               stillValid: { true })
            XCTAssertFalse(result.accepted, "off then on again: \(outcome)")

            t = try await ticket()
            try await clearAttempt(alice)
            result = await store.acceptHistory(ticket: t, outcome: outcome, readAt: end,
                                               stillValid: { false })
            XCTAssertFalse(result.accepted, "sign-in changed: \(outcome)")
        }
        let reports = try await saved()
        XCTAssertTrue(reports.isEmpty)
        let state = try await store.codexHistoryState(account: alice)
        XCTAssertFalse(state.refused)
        XCTAssertNil(state.noReportUntil)

        // Control: nothing changed, the reply is accepted and saved.
        let control = try await accept(reply([report()]))
        XCTAssertTrue(control.accepted)
        XCTAssertTrue(control.evidenceChanged)
        let afterControl = try await saved()
        XCTAssertEqual(afterControl.count, 1)
    }

    /// An accepted 429 is accepted and changes no saved field.
    func testAnAcceptedRateLimitChangesNoEvidence() async throws {
        let result = try await accept(.rateLimited(retryAfter: nil))
        XCTAssertTrue(result.accepted)
        XCTAssertFalse(result.evidenceChanged)
    }

    /// A failure or a discard is never accepted.
    func testFailuresAndDiscardsAreNeverAccepted() async throws {
        try await accept(reply([report(complete: true)]))
        for outcome: CodexHistoryOutcome in [.failed(category: "timeout"),
                                             .failed(category: "bad_body"),
                                             .discarded(reason: "sign_in_changed")] {
            let result = try await accept(outcome)
            XCTAssertFalse(result.accepted)
        }
        let reports = try await saved()
        XCTAssertEqual(reports, [report(complete: true)], "the last good saved report stays")
    }

    // MARK: - What is saved

    /// A period with no total or no `surface` group is saved and has no product view, also after
    /// a reload; zeros are never invented.
    func testAPeriodWithoutATotalOrSurfaceHasNoProductView() async throws {
        try await accept(reply([report(id: "no-total", total: nil),
                                report(id: "no-surface", surface: false)]))
        store = try SQLiteStore(path: dbPath)
        let reports = try await saved()
        XCTAssertEqual(reports.count, 2)
        for report in reports {
            XCTAssertFalse(report.hasProductView, report.periodId)
        }
        let noTotal = try XCTUnwrap(reports.first { $0.periodId == "no-total" })
        XCTAssertNil(noTotal.usedBasisPoints)
        XCTAssertEqual(noTotal.rows.map(\.key), ["cli", "work_web"])
        let noSurface = try XCTUnwrap(reports.first { $0.periodId == "no-surface" })
        XCTAssertFalse(noSurface.hasSurfaceGroup)
        XCTAssertTrue(noSurface.rows.isEmpty)
    }

    /// Rows come back in OpenAI's order with their fractional basis points.
    func testRowsKeepOpenAIsOrderAndFractions() async throws {
        let rows: [CodexWeekReport.Row] = [.init(key: "work_web", basisPoints: 12.25),
                                           .init(key: "cli", basisPoints: 1_530.6),
                                           .init(key: "surface_new_synthetic", basisPoints: nil)]
        try await accept(reply([report(rows: rows)]))
        let reports = try await saved()
        XCTAssertEqual(reports.first?.rows, rows)
    }

    /// One sequence: an unfinished week with figures; an older `data_as_of` changes nothing; the
    /// same `data_as_of` read later replaces it; a later revision replaces it whole (old rows
    /// gone); a newer complete revision with no total is saved and reads unavailable after a
    /// reload; another reply with figures for it changes nothing; an older reply arriving late
    /// changes nothing. The twin case does the same with no `surface` group.
    func testACompletePeriodIsNeverReplacedAndAnUnfinishedOneOnlyByLaterData() async throws {
        for noSurface in [false, true] {
            try await clearAll()
            let asOf = d("2026-11-12T00:00:00Z")
            try await accept(reply([report(dataAsOf: asOf, readAt: d("2026-11-12T10:00:00Z"))]))
            let older = report(total: 9_999.9, dataAsOf: asOf.addingTimeInterval(-3600),
                               readAt: d("2026-11-13T10:00:00Z"))
            try await accept(reply([older]), at: d("2026-11-13T10:00:00Z"))
            var reports = try await saved()
            XCTAssertEqual(reports.first?.usedBasisPoints, 2_212.4, "older data changes nothing")

            let sameLater = report(total: 2_300.5, dataAsOf: asOf, readAt: d("2026-11-14T10:00:00Z"))
            try await accept(reply([sameLater]), at: d("2026-11-14T10:00:00Z"))
            reports = try await saved()
            XCTAssertEqual(reports.first?.usedBasisPoints, 2_300.5, "the same data read later")

            let revision = report(total: 2_400.75, rows: [.init(key: "desktop_app", basisPoints: 2_400.75)],
                                  dataAsOf: asOf.addingTimeInterval(86_400),
                                  readAt: d("2026-11-15T10:00:00Z"))
            try await accept(reply([revision]), at: d("2026-11-15T10:00:00Z"))
            reports = try await saved()
            XCTAssertEqual(reports.first?.rows.map(\.key), ["desktop_app"], "replaced whole")

            let final = noSurface
                ? report(surface: false, complete: true, dataAsOf: asOf.addingTimeInterval(2 * 86_400),
                         readAt: d("2026-11-16T10:00:00Z"))
                : report(total: nil, complete: true, dataAsOf: asOf.addingTimeInterval(2 * 86_400),
                         readAt: d("2026-11-16T10:00:00Z"))
            try await accept(reply([final]), at: d("2026-11-16T10:00:00Z"))
            store = try SQLiteStore(path: dbPath)
            reports = try await saved()
            XCTAssertEqual(reports.first?.hasProductView, false, "unavailable after a reload")
            XCTAssertEqual(reports.first?.isComplete, true)

            let withFigures = report(total: 3_000.25, complete: true,
                                     dataAsOf: asOf.addingTimeInterval(3 * 86_400),
                                     readAt: d("2026-11-17T10:00:00Z"))
            let late = report(total: 1_000.5, dataAsOf: asOf.addingTimeInterval(-86_400),
                              readAt: d("2026-11-18T10:00:00Z"))
            try await accept(reply([withFigures]), at: d("2026-11-17T10:00:00Z"))
            try await accept(reply([late]), at: d("2026-11-18T10:00:00Z"))
            reports = try await saved()
            XCTAssertEqual(reports.count, 1)
            XCTAssertEqual(reports.first?.hasProductView, false, "a complete period is never replaced")
        }
    }

    /// Two accounts with the same period id keep their own weeks; the unidentified account has
    /// none; a period with no usable id, no end, another width or not yet ended is not saved.
    func testTwoAccountsWithTheSamePeriodIdKeepTheirOwnWeeks() async throws {
        try await accept(reply([report(total: 1_111.1)]), account: alice)
        try await accept(reply([report(total: 2_222.2)]), account: bob)
        let a = try await saved(alice)
        let b = try await saved(bob)
        XCTAssertEqual(a.map(\.usedBasisPoints), [1_111.1])
        XCTAssertEqual(b.map(\.usedBasisPoints), [2_222.2])
        let none = try await store.codexWeekReports(account: .unidentified)
        XCTAssertTrue(none.isEmpty)

        let result = try await accept(reply([
            report(id: ""),
            report(id: "other-width", window: 18_000),
            report(id: "not-ended", readAt: d("2026-11-10T10:00:00Z")),
        ], dropped: 1), at: d("2026-11-10T10:00:00Z"))
        XCTAssertEqual(result.saved, 0)
        XCTAssertEqual(result.skipped, 4)
        XCTAssertFalse(result.evidenceChanged)
        let still = try await saved(alice)
        XCTAssertEqual(still.count, 1)
    }

    private func clearAll() async throws {
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: "DELETE FROM codex_week_reports")
                try db.execute(sql: "DELETE FROM codex_history_accounts")
            }
        }
    }
}
