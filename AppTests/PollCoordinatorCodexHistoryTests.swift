import XCTest
@testable import KvotarCore
import ClaudeAdapter
@testable import CodexAdapter
import KvotarUI

/// Codex's weekly history through the coordinator (docs/spec/usage-breakdown.md, "Codex's weekly
/// history"): the gate, the attempt reserved before the request, the delivery checks, the
/// accepting write, the 429 wait, the refusal marker, and the finished week reaching `Last week`
/// with the next published reading. The real `CodexAccountAdapter`, `CodexWhamHTTPClient` and
/// `CodexAuthFileReader` run on a temporary `auth.json`; the network is a scripted fetcher; the
/// store is a database in a temporary folder. Every token, id and figure is invented.
@MainActor
final class PollCoordinatorCodexHistoryTests: XCTestCase {

    // MARK: Doubles

    /// The app-server is down, so every reading comes through the web path.
    private struct DownRPC: CodexRPCPolling {
        func start() async throws {}
        func poll() async throws -> (account: CodexAccountRead, rateLimits: CodexRateLimits) {
            throw AccountAdapterError.httpStatus(503)
        }
        func shutdown() {}
        func restart() async throws {}
    }

    /// The app-server is down. When armed, its restart (made after the sign-in file changed)
    /// runs `during` once and fails: the file can change again after the poll's first read and
    /// before the web fallback reads it.
    private final class RotatingDownRPC: CodexRPCPolling, @unchecked Sendable {
        private let lock = NSLock()
        private var pending: (() -> Void)?
        func arm(_ during: @escaping () -> Void) { lock.withLock { pending = during } }
        func start() async throws {}
        func poll() async throws -> (account: CodexAccountRead, rateLimits: CodexRateLimits) {
            throw AccountAdapterError.httpStatus(503)
        }
        func shutdown() {}
        func restart() async throws {
            let during = lock.withLock { () -> (() -> Void)? in
                defer { pending = nil }
                return pending
            }
            during?()
            throw AccountAdapterError.httpStatus(503)
        }
    }

    private struct IdleAdapter: AccountAdapter {
        func fetchQuotaSnapshot() async throws -> QuotaSnapshot {
            throw AccountAdapterError.setupRequired
        }
        var health: AdapterHealth { get async { .healthy } }
        func credentialChanged() async -> Bool { false }
        var claudeAppConnection: ClaudeAppConnection? { nil }
        func connectClaudeApp() async {}
    }

    private final class SilentPresenter: NotificationPresenter, @unchecked Sendable {
        func present(_ decision: NotificationDecision) async {}
    }

    /// Answers the usage request with a reading of the personal account, and each history
    /// request with the next scripted reply. A reply can hold until released, or never come.
    final class Network: CodexHTTPFetcher, @unchecked Sendable {
        enum Reply {
            case answer(Int, [String: String], String)
            case hold(Int, [String: String], String)
            case never
        }
        private let lock = NSLock()
        private var replies: [Reply] = []
        private var historyCount = 0
        private var held: CheckedContinuation<Void, Never>?
        private var permits = 0
        private var waiting = false
        private var usageBody: String
        /// The usage reply: whose reading the web path returns.
        var usage: String {
            get { lock.withLock { usageBody } }
            set { lock.withLock { usageBody = newValue } }
        }

        init(usage: String) { self.usageBody = usage }

        private var usageAt: [Date] = []
        var historyRequests: Int { lock.withLock { historyCount } }
        /// When each ordinary usage request was made.
        var usageTimes: [Date] { lock.withLock { usageAt } }
        /// A held reply is waiting for its release.
        var hasArrived: Bool { lock.withLock { waiting } }
        func script(_ reply: Reply) { lock.withLock { replies.append(reply) } }
        /// Lets one held reply go: the one waiting, or the next to arrive.
        func release() {
            let held = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                if let held = self.held {
                    self.held = nil
                    waiting = false
                    return held
                }
                permits += 1
                return nil
            }
            held?.resume()
        }

        func get(_ url: URL, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
            guard url.path.hasSuffix("/plan_limit_history") else {
                lock.withLock { usageAt.append(Date()) }
                return (Data(usage.utf8), Self.response(url, 200, [:]))
            }
            let reply = lock.withLock { () -> Reply in
                historyCount += 1
                return replies.isEmpty ? .answer(500, [:], "{}") : replies.removeFirst()
            }
            switch reply {
            case .answer(let status, let headers, let body):
                return (Data(body.utf8), Self.response(url, status, headers))
            case .hold(let status, let headers, let body):
                await withCheckedContinuation { continuation in
                    let go = lock.withLock { () -> Bool in
                        if permits > 0 { permits -= 1; return true }
                        held = continuation
                        waiting = true
                        return false
                    }
                    if go { continuation.resume() }
                }
                try Task.checkCancellation()
                return (Data(body.utf8), Self.response(url, status, headers))
            case .never:
                while true { try await Task.sleep(nanoseconds: 50_000_000) }
            }
        }

        private static func response(_ url: URL, _ status: Int,
                                     _ headers: [String: String]) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                            headerFields: headers)!
        }
    }

    // MARK: Fixture

    private var directory: URL!
    private var store: SQLiteStore!
    private var network: Network!
    private var adapter: CodexAccountAdapter!
    private var viewModel: AppViewModel!
    private var coordinator: PollCoordinator!

    private let workspace = "00000000-0000-4000-8000-0000000000a1"
    private var personal: AccountKey {
        .identified(tool: .codex, userId: "user-synthetic-0001", workspaceId: workspace)
    }
    /// Whole seconds, so the store's epochs and the readings agree.
    private let base = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    private var weeklyReset: Date { base.addingTimeInterval(4 * 86_400) }
    private var previousReset: Date { weeklyReset.addingTimeInterval(-604_800) }
    private var authURL: URL { directory.appendingPathComponent("codex/auth.json") }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-codex-history-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("codex"), withIntermediateDirectories: true)
        store = try SQLiteStore(path: directory.appendingPathComponent("kvotar.sqlite").path)
        try writeAuth(token: "tok-a")
        network = Network(usage: usageReply())
        adapter = makeAdapter()
        viewModel = AppViewModel()
        coordinator = makeCoordinator(viewModel: viewModel, adapter: adapter)
    }

    override func tearDown() async throws {
        loop?.cancel()
        await loop?.value
        // Nothing may still write to the database when its files are deleted: every writer
        // hold is released, then one more write waits for whatever was queued behind it.
        await settleWrites()
        // Then the connections are closed, so the files are never unlinked while in use; work
        // still winding down gets an error, which it already ignores.
        try? await store?.withPool { pool in try pool.close() }
        coordinator = nil
        adapter = nil
        store = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func writeAuth(token: String, workspace: String? = nil) throws {
        let id = workspace ?? self.workspace
        try """
        {"OPENAI_API_KEY":null,"tokens":{"id_token":"id","access_token":"\(token)",\
        "refresh_token":"REFRESH-MARKER-91ad","account_id":"\(id)"},"last_refresh":"2026-01-01T00:00:00Z"}
        """.write(to: authURL, atomically: true, encoding: .utf8)
    }

    private func usageReply(user: String = "user-synthetic-0001",
                            workspace: String? = nil, reset: Date? = nil) -> String {
        let workspace = workspace ?? self.workspace
        let reset = reset ?? weeklyReset
        return """
        {"user_id":"\(user)","account_id":"\(workspace)","email":"name@example.com",
         "plan_type":"plus","rate_limit":{"allowed":true,"limit_reached":false,
         "primary_window":{"used_percent":9,"limit_window_seconds":604800,
         "reset_at":\(Int(reset.timeIntervalSince1970))},"secondary_window":null},
         "additional_rate_limits":null,"credits":null,
         "spend_control":{"reached":false,"individual_limit":null},
         "rate_limit_reached_type":null,"rate_limit_reset_credits":{"available_count":0}}
        """
    }

    private func makeAdapter(rpc: any CodexRPCPolling = DownRPC(),
                             historyFetcher: (any CodexHTTPFetcher)? = nil) -> CodexAccountAdapter {
        let reader = CodexAuthFileReader(path: authURL)
        return CodexAccountAdapter(
            rpc: rpc,
            wham: CodexWhamHTTPClient(fetcher: network, historyFetcher: historyFetcher ?? network,
                                      tokenProvider: reader),
            auth: reader,
            metadataReader: CodexSQLiteMetadataReader(
                statePath: directory.appendingPathComponent("state.sqlite"),
                goalsPath: directory.appendingPathComponent("goals.sqlite")))
    }

    private func makeCoordinator(viewModel: AppViewModel, adapter: CodexAccountAdapter,
                                 store: SQLiteStore? = nil) -> PollCoordinator {
        let sessions = directory.appendingPathComponent("sessions")
        let coordinator = PollCoordinator(
            viewModel: viewModel, store: store ?? self.store,
            notificationPresenter: SilentPresenter(),
            claude: IdleAdapter(), codex: adapter, codexRPC: CodexRPCClient(),
            claudeLocal: ClaudeLocalAdapter(root: sessions),
            codexLocal: CodexLocalAdapter(
                roots: [sessions],
                metadataReader: CodexSQLiteMetadataReader(
                    statePath: directory.appendingPathComponent("state.sqlite"),
                    goalsPath: directory.appendingPathComponent("goals.sqlite"))))
        coordinator.historyJitter = { 0 }
        return coordinator
    }

    /// The previous week, recorded by an earlier poll, so `Last week` is a real week.
    private func recordPreviousWeek() async throws {
        _ = try await store.writePoll(snapshot: QuotaSnapshot(
            tool: .codex, primaryUsedPct: 70, primaryResetsAt: previousReset,
            primaryWindowSeconds: 604_800, secondaryUsedPct: nil, secondaryResetsAt: nil,
            rateLimitReached: false, source: .wham, planType: "plus", accountKey: personal),
            now: previousReset.addingTimeInterval(-86_400))
    }

    private func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    /// The previous week as OpenAI reports it: complete or not, with a total and three rows.
    private func historyBody(complete: Bool = true, used: Double = 2_212.4,
                             start: Date? = nil, end: Date? = nil,
                             asOf: Date? = nil) -> String {
        let end = end ?? previousReset
        let start = start ?? end.addingTimeInterval(-604_800)
        return """
        {"data_as_of":"\(iso(asOf ?? base))","approximate":true,"coverage_complete":true,
         "periods":[{"id":"period-synthetic-1","window_minutes":10080,"plan_type":"plus",
          "starts_at":"\(iso(start))","ends_at":"\(iso(end))",
          "accounting_complete":\(complete),"used_basis_points":\(used),
          "breakdowns":[{"dimension":"surface","rows":[
            {"key":"cli","basis_points":1530.6},{"key":"work_web","basis_points":681.8},
            {"key":"exec","basis_points":null}]}]}]}
        """
    }

    private func until(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<300 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private func savedWeeks() async throws -> [CodexWeekReport] {
        try await store.codexWeekReports(account: personal)
    }

    private func attemptState() async throws -> SQLiteStore.CodexHistoryAccountState {
        try await store.codexHistoryState(account: personal)
    }

    private var lastWeek: LocalActivitySection? { viewModel.codexState.localActivity }

    /// Lets the next attempt go at once: the day's attempt cleared, as a day passing would.
    private func clearAttempt() async throws {
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: "UPDATE codex_history_accounts SET last_attempt_at = NULL")
            }
        }
    }

    private func clearSavedWeeks() async throws {
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: "DELETE FROM codex_week_report_rows")
                try db.execute(sql: "DELETE FROM codex_week_reports")
            }
        }
    }

    private func recordWindow(reset: Date, at now: Date) async throws {
        _ = try await store.writePoll(snapshot: QuotaSnapshot(
            tool: .codex, primaryUsedPct: 40, primaryResetsAt: reset,
            primaryWindowSeconds: 604_800, secondaryUsedPct: nil, secondaryResetsAt: nil,
            rateLimitReached: false, source: .wham, planType: "plus", accountKey: personal),
            now: now)
    }

    /// Fails every read of the saved weeks' rows while armed.
    private final class RowFault: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        var armed: Bool {
            get { lock.withLock { on } }
            set { lock.withLock { on = newValue } }
        }
        struct Failure: Error {}
        func check() throws { if armed { throw Failure() } }
    }

    /// A pause a hook waits on until the test lets it go.
    private final class Pause: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        private var released = false
        private var reached = false
        var hasReached: Bool { lock.withLock { reached } }
        func wait() async {
            await withCheckedContinuation { continuation in
                let go = lock.withLock { () -> Bool in
                    reached = true
                    if released { return true }
                    self.continuation = continuation
                    return false
                }
                if go { continuation.resume() }
            }
        }
        func release() {
            let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                released = true
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume()
        }
    }

    // MARK: Done when

    /// One eligible cycle: one request, the attempt written, the week saved; the next published
    /// reading shows it on `Last week` by product. A second cycle in the same day sends nothing.
    func testAnEligibleCycleSavesTheWeekAndTheNextReadingShowsIt() async throws {
        try await recordPreviousWeek()
        network.script(.answer(200, [:], historyBody()))
        let due = await coordinator.codexCycleForTesting()
        XCTAssertNotNil(due)
        XCTAssertEqual(network.historyRequests, 1)
        let weeks = try await savedWeeks()
        XCTAssertEqual(weeks.map(\.periodId), ["period-synthetic-1"])
        let value1 = try await attemptState()
        XCTAssertNotNil(value1.lastAttemptAt)
        XCTAssertEqual(coordinator.historyNumber[.codex], 1)

        viewModel.selectPeriod(.lastWeek, tool: .codex)
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 1, "a complete week is saved, and today's attempt is spent")
        let shown = await until { self.lastWeek?.productView?.rows.map(\.name)
            == ["Codex CLI", "Work web", "Codex exec"] }
        XCTAssertTrue(shown, "\(String(describing: lastWeek?.productView?.rows.map(\.name)))")
        XCTAssertEqual(lastWeek?.viewSwitch, .product)
        XCTAssertEqual(lastWeek?.productView?.totalLeft, "22% used")
        XCTAssertTrue(lastWeek?.productView?.totalRight?.hasPrefix("week ending ") == true)
    }

    /// Each closed gate sends nothing, beside an otherwise eligible control that sends one.
    func testNoRequestWhenTheGateIsClosed() async throws {
        try await recordPreviousWeek()
        // Busy cycle.
        _ = await coordinator.codexCycleForTesting(busy: true)
        XCTAssertEqual(network.historyRequests, 0, "busy")
        // The setting off.
        try await store.writeSetting(key: UsageBreakdownSettings.productsEnabledKey, value: "false")
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 0, "setting off")
        let value2 = try await attemptState()
        XCTAssertNil(value2.lastAttemptAt, "no attempt written while off")
        try await store.writeSetting(key: UsageBreakdownSettings.productsEnabledKey, value: nil)
        // A sign-in file that names no workspace: no binding.
        try writeAuth(token: "tok-a", workspace: "")
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 0, "no workspace")
        // The poll fails.
        try FileManager.default.removeItem(at: authURL)
        let failed = await coordinator.codexCycleForTesting()
        XCTAssertNil(failed)
        XCTAssertEqual(network.historyRequests, 0, "poll failed")
        // Control: eligible.
        try writeAuth(token: "tok-a")
        network.script(.answer(200, [:], historyBody(complete: false)))
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 1, "control")
        // Within 24 hours of the attempt, even with an unfinished week saved.
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 1, "attempt in the last 24 hours")
        // Nothing missing: a complete week saved, a day later.
        let later = Date().addingTimeInterval(25 * 3600)
        coordinator.clock = { later }
        network.script(.answer(200, [:], historyBody(complete: true)))
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 2, "the unfinished week is asked again after a day")
        coordinator.clock = { later.addingTimeInterval(25 * 3600) }
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 2, "nothing missing")
    }

    /// A hold pending before the poll, and refused recently, close the gate.
    func testNoRequestThroughAHoldOrAfterARecentRefusal() async throws {
        try await recordPreviousWeek()
        network.script(.answer(429, ["Retry-After": "30"], "{}"))
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 1)
        XCTAssertGreaterThan(coordinator.holdRemainingForTesting(tool: .codex), 0)
        // A day later, a cycle made through the hold (a Re-check) gets no history.
        coordinator.clock = { Date().addingTimeInterval(25 * 3600) }
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 1, "a hold was pending before the poll")
    }

    /// A timeout, then a relaunch on the same store, driven to an otherwise eligible cycle:
    /// nothing is sent. The attempt was written before the request.
    func testARelaunchAfterAFailedAttemptSendsNothing() async throws {
        try await recordPreviousWeek()
        coordinator.historyDeadline = 0.3
        network.script(.never)
        let started = Date()
        _ = await coordinator.codexCycleForTesting()
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "cut at the deadline")
        XCTAssertEqual(network.historyRequests, 1)
        let value3 = try await attemptState()
        XCTAssertNotNil(value3.lastAttemptAt, "written before the request")
        let value4 = try await savedWeeks()
        XCTAssertTrue(value4.isEmpty)

        let relaunchedAdapter = makeAdapter()
        let relaunched = makeCoordinator(viewModel: AppViewModel(), adapter: relaunchedAdapter)
        _ = await relaunched.codexCycleForTesting(busy: true)
        _ = await relaunched.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 1)
    }

    /// 401: the marker stops the read for that sign-in, in this process and after a relaunch,
    /// 25 hours later; a sign-in change seen in this process, then a proven reading, lifts it.
    func testARefusedTokenStopsTheReadForThatSignIn() async throws {
        try await recordPreviousWeek()
        network.script(.answer(401, [:], "{}"))
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 1)
        let value5 = try await attemptState()
        XCTAssertTrue(value5.refused)
        XCTAssertNotNil(viewModel.codexState.header, "the meter stays")

        let later = Date().addingTimeInterval(25 * 3600)
        coordinator.clock = { later }
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 1, "same process")

        let relaunched = makeCoordinator(viewModel: AppViewModel(), adapter: makeAdapter())
        relaunched.clock = { later }
        _ = await relaunched.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 1, "after a relaunch")

        // Codex renews its token: the file changes while Kvotar runs.
        try writeAuth(token: "tok-renewed")
        network.script(.answer(200, [:], historyBody()))
        coordinator.clock = { later.addingTimeInterval(25 * 3600) }
        _ = await coordinator.codexCycleForTesting()
        let value6 = try await attemptState()
        XCTAssertFalse(value6.refused)
        XCTAssertEqual(network.historyRequests, 2)
    }

    /// 404: no report is remembered for seven days.
    func testNoReportIsRememberedForSevenDays() async throws {
        try await recordPreviousWeek()
        network.script(.answer(404, [:], ""))
        let start = Date()
        coordinator.clock = { start }
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 1)
        coordinator.clock = { start.addingTimeInterval(6 * 86_400 + 23 * 3600) }
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 1)
        network.script(.answer(200, [:], historyBody()))
        coordinator.clock = { start.addingTimeInterval(7 * 86_400 + 3600) }
        // A week later the reading carries the next week, as it would.
        network.usage = usageReply(reset: weeklyReset.addingTimeInterval(604_800))
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 2)
    }

    /// A history 429: with `Retry-After: 30` the shared policy's own deadline, a stored hold and
    /// a health row; with `0` or none, 120 s plus the jitter, the refused-recently floor and no
    /// stored hold.
    func testAHistoryRefusalAndTheSharedWait() async throws {
        try await recordPreviousWeek()
        network.script(.answer(429, ["Retry-After": "30"], "{}"))
        let before = Date()
        let value7 = await coordinator.codexCycleForTesting(interval: 1)
        let due = try XCTUnwrap(value7)
        let wait = due.timeIntervalSince(before)
        XCTAssertGreaterThanOrEqual(wait, 30)
        XCTAssertLessThan(wait, 120)
        // The wait reaches the sleeper before its bookkeeping; the health row and the persisted
        // deadline follow.
        var value8: String?
        for _ in 0..<150 where value8 == nil {
            value8 = try await store.readSetting(key: "poll_cooldown_until.codex")
            if value8 == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        }
        XCTAssertNotNil(value8)
        let rows = try await store.withPool { pool in
            try pool.read { db in
                try String.fetchAll(db, sql: "SELECT endpoint FROM poll_health_events WHERE tool = 'codex'")
            }
        }
        XCTAssertEqual(rows, ["wham_plan_limit_history"])

        for (header, jitter) in [("0", 0.0), (nil, 5.0)] as [(String?, Double)] {
            let fresh = makeCoordinator(viewModel: AppViewModel(), adapter: makeAdapter())
            fresh.historyJitter = { jitter }
            fresh.clock = { Date().addingTimeInterval(header == nil ? 6 * 86_400 : 3 * 86_400) }
            // Six days on, the reading carries the next week, as it would.
            network.usage = usageReply(reset: header == nil
                ? weeklyReset.addingTimeInterval(604_800) : weeklyReset)
            try await store.writeSetting(key: "poll_cooldown_until.codex", value: nil)
            network.script(.answer(429, header.map { ["Retry-After": $0] } ?? [:], "{}"))
            let start = Date()
            let value9 = await fresh.codexCycleForTesting(interval: 1)
            let next = try XCTUnwrap(value9)
            XCTAssertEqual(next.timeIntervalSince(start), 120 + jitter, accuracy: 2,
                           "\(String(describing: header))")
            let value10 = try await store.readSetting(key: "poll_cooldown_until.codex")
            XCTAssertNil(value10)
            XCTAssertEqual(fresh.holdRemainingForTesting(tool: .codex), 0)
        }
    }

    /// A Re-check during the request: abandoned, nothing saved, the slot ends at once; the
    /// day's attempt is spent.
    func testRecheckDuringHistoryPollsAtOnce() async throws {
        try await recordPreviousWeek()
        network.script(.hold(200, [:], historyBody()))
        let cycle = Task { await self.coordinator.codexCycleForTesting() }
        let arrived = await until { self.network.hasArrived }
        XCTAssertTrue(arrived)
        coordinator.recheck(tool: .codex)
        network.release()
        _ = await cycle.value
        let value11 = try await savedWeeks()
        XCTAssertTrue(value11.isEmpty)
        let value12 = try await attemptState()
        XCTAssertNotNil(value12.lastAttemptAt)
        XCTAssertEqual(coordinator.historyNumber[.codex, default: 0], 0)
    }

    /// The file changes while the reply is held: the reply is discarded, nothing is saved.
    func testASwitchDuringTheRequestSavesNothing() async throws {
        try await recordPreviousWeek()
        for status in [200, 404, 401, 429] {
            network.script(.hold(status, status == 429 ? ["Retry-After": "30"] : [:],
                                 status == 200 ? historyBody() : "{}"))
        }
        var clockAt = Date()
        for status in [200, 404, 401, 429] {
            coordinator.clock = { clockAt }
            try writeAuth(token: "tok-a")
            let cycle = Task { await self.coordinator.codexCycleForTesting() }
            let arrived = await until { self.network.hasArrived }
            XCTAssertTrue(arrived, "\(status)")
            try writeAuth(token: "tok-b-\(status)")
            network.release()
            let due = await cycle.value
            XCTAssertNotNil(due)
            let state = try await attemptState()
            let value13 = try await savedWeeks()
            XCTAssertTrue(value13.isEmpty, "\(status)")
            XCTAssertNil(state.noReportUntil, "\(status)")
            XCTAssertFalse(state.refused, "\(status)")
            XCTAssertEqual(coordinator.holdRemainingForTesting(tool: .codex), 0, "\(status)")
            clockAt = clockAt.addingTimeInterval(25 * 3600)
        }
        XCTAssertEqual(network.historyRequests, 4)
    }

    /// The setting turned off while the reply is held: the accepting write changes nothing.
    func testTheSettingOffMidRequestSavesNothing() async throws {
        try await recordPreviousWeek()
        network.script(.hold(200, [:], historyBody()))
        let cycle = Task { await self.coordinator.codexCycleForTesting() }
        let arrived = await until { self.network.hasArrived }
        XCTAssertTrue(arrived)
        try await store.writeSetting(key: UsageBreakdownSettings.productsEnabledKey, value: "false")
        try await store.writeSetting(key: UsageBreakdownSettings.productsEnabledKey, value: nil)
        network.release()
        _ = await cycle.value
        let value14 = try await savedWeeks()
        XCTAssertTrue(value14.isEmpty, "off then on again still discards")
    }

    /// The deadline: a reply that never comes is cut at the earlier of 10 s and the poll's due
    /// time, kept as a timeout; the next poll's time does not move.
    func testTheRequestStopsAtItsDeadlineAndKeepsThePollTime() async throws {
        try await recordPreviousWeek()
        network.script(.never)
        coordinator.historyDeadline = 10
        let start = Date()
        let value15 = await coordinator.codexCycleForTesting(interval: 1)
        let due = try XCTUnwrap(value15)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3, "cut at the poll's due time")
        XCTAssertEqual(due.timeIntervalSince(start), 1, accuracy: 0.5, "the poll time stays")
        let value16 = try await savedWeeks()
        XCTAssertTrue(value16.isEmpty)
    }

    /// A restored reading has no binding: `Last week` shows projects, no switch, no line, also
    /// with a matching week saved; a proven reading in this launch then shows it.
    func testARestoredReadingShowsNoProductsUntilProven() async throws {
        try await recordPreviousWeek()
        network.script(.answer(200, [:], historyBody()))
        _ = await coordinator.codexCycleForTesting()
        let value17 = try await savedWeeks()
        XCTAssertEqual(value17.count, 1)

        let relaunchedModel = AppViewModel()
        let relaunched = makeCoordinator(viewModel: relaunchedModel, adapter: makeAdapter())
        await relaunched.restoreForTesting()
        relaunchedModel.selectPeriod(.lastWeek, tool: .codex)
        let restored = await until { relaunchedModel.codexState.localActivity?.period == .lastWeek }
        XCTAssertTrue(restored)
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(relaunchedModel.codexState.localActivity?.viewSwitch)
        XCTAssertNil(relaunchedModel.codexState.localActivity?.noSplitLine)
        XCTAssertNil(relaunchedModel.codexState.localActivity?.productView)

        await relaunched.pollOnceForTesting(tool: .codex)
        let proven = await until { relaunchedModel.codexState.localActivity?.viewSwitch == .product }
        XCTAssertTrue(proven)
    }

    /// A history save waits for the next reading: a product retry that would read the newly
    /// committed week is not started once the number moved, and the reading keeps what it shows.
    func testAHistorySaveNeverReachesTheReadingOnScreenEarly() async throws {
        try await recordPreviousWeek()
        await coordinator.pollOnceForTesting(tool: .codex)
        viewModel.selectPeriod(.lastWeek, tool: .codex)
        let line = await until { self.lastWeek?.noSplitLine == "No breakdown for last week." }
        XCTAssertTrue(line, "\(String(describing: lastWeek?.noSplitLine))")
        network.script(.answer(200, [:], historyBody()))
        // The cycle's own poll publishes first; the save lands after it.
        _ = await coordinator.codexCycleForTesting()
        let value18 = try await savedWeeks()
        XCTAssertEqual(value18.count, 1)
        let retries = coordinator.productRetriesForTesting
        coordinator.popoverOpened()
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(coordinator.productRetriesForTesting, retries, "no retry across the save")
        XCTAssertEqual(lastWeek?.noSplitLine, "No breakdown for last week.")
        XCTAssertNil(lastWeek?.productView)
        await coordinator.pollOnceForTesting(tool: .codex)
        let shown = await until { self.lastWeek?.productView != nil }
        XCTAssertTrue(shown, "the next reading shows the saved week")
    }

    /// Review 4 of the History window, finding 2: stop evidence that a report commits between
    /// polls tells the History window, with no poll after it.
    func testAReportCommittedBetweenPollsTellsTheHistoryWindow() async throws {
        try await recordPreviousWeek()
        await coordinator.pollOnceForTesting(tool: .codex)
        var changed = 0
        coordinator.onHistoryRecordsChanged = { changed += 1 }
        network.script(.answer(200, [:], historyBody()))
        _ = await coordinator.codexHistoryStepForTesting()
        let saved = try await savedWeeks()
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(changed, 1, "the committed evidence, once")
        coordinator.onHistoryRecordsChanged = nil
    }

    // MARK: Fix round 1

    /// Through the accepting write: a linked sign-in gets no request and no reservation; a
    /// rewrite in place and a rename away and back are discarded with the reservation kept; an
    /// unrelated new file in the Codex home folder and an untouched file are saved.
    func testTheSignInFileDecidesThroughTheAcceptingWrite() async throws {
        enum Change: CaseIterable { case linked, inPlace, renameBack, otherFileInHome, untouched }
        try await recordPreviousWeek()
        let target = directory.appendingPathComponent("linked-auth.json")
        for change in Change.allCases {
            try await clearAttempt()
            try await clearSavedWeeks()
            try? FileManager.default.removeItem(at: authURL)
            if change == .linked {
                try writeAuth(token: "tok-a")
                try FileManager.default.moveItem(at: authURL, to: target)
                try FileManager.default.createSymbolicLink(at: authURL, withDestinationURL: target)
                let requests = network.historyRequests
                let due = await coordinator.codexCycleForTesting()
                XCTAssertNotNil(due, "the reading itself stands")
                XCTAssertEqual(network.historyRequests, requests, "\(change)")
                let state = try await attemptState()
                XCTAssertNil(state.lastAttemptAt, "\(change): no reservation")
                continue
            }
            try writeAuth(token: "tok-a")
            network.script(.hold(200, [:], historyBody()))
            let cycle = Task { await self.coordinator.codexCycleForTesting() }
            let arrived = await until { self.network.hasArrived }
            XCTAssertTrue(arrived, "\(change)")
            let aBytes = try Data(contentsOf: authURL)
            try await Task.sleep(nanoseconds: 20_000_000)
            switch change {
            case .inPlace:
                let handle = try FileHandle(forWritingTo: authURL)
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: aBytes)
                try handle.close()
            case .renameBack:
                try writeAuth(token: "tok-b")
                try aBytes.write(to: authURL, options: .atomic)
            case .otherFileInHome:
                try Data("{}".utf8).write(
                    to: directory.appendingPathComponent("codex/other-state.json"))
            case .untouched, .linked:
                break
            }
            network.release()
            _ = await cycle.value
            let saved = try await savedWeeks()
            let state = try await attemptState()
            XCTAssertNotNil(state.lastAttemptAt, "\(change): the reservation stays")
            switch change {
            case .otherFileInHome, .untouched:
                XCTAssertEqual(saved.count, 1, "\(change)")
            default:
                XCTAssertTrue(saved.isEmpty, "\(change)")
            }
        }
    }

    /// The slot cancelled after delivery and before the transaction checks the ticket, as a
    /// wake, an alignment or the tripwire cancels it: no rows, no 404 marker, no hold.
    func testCancellingTheSlotAfterDeliveryChangesNothing() async throws {
        try await recordPreviousWeek()
        let replies: [(Int, [String: String], String)] = [
            (200, [:], historyBody()), (404, [:], ""), (429, ["Retry-After": "30"], "{}")]
        for (status, headers, body) in replies {
            try await clearAttempt()
            network.script(.answer(status, headers, body))
            var outcome: Bool?
            coordinator.onHistoryOutcomeForTesting = { _, accepted in outcome = accepted }
            coordinator.beforeHistoryAcceptForTesting = { [weak coordinator] in
                coordinator?.cancelSleeperForTesting(tool: .codex)
            }
            _ = await coordinator.codexCycleForTesting()
            let written = await until { outcome != nil }
            XCTAssertTrue(written, "\(status)")
            XCTAssertEqual(outcome, false, "\(status)")
            let saved = try await savedWeeks()
            XCTAssertTrue(saved.isEmpty, "\(status)")
            let state = try await attemptState()
            XCTAssertNil(state.noReportUntil, "\(status)")
            XCTAssertEqual(coordinator.holdRemainingForTesting(tool: .codex), 0, "\(status)")
            let cooldown = try await store.readSetting(key: "poll_cooldown_until.codex")
            XCTAssertNil(cooldown, "\(status)")
        }
    }

    /// A refusal kept from before a relaunch is lifted by a sign-in change Kvotar sees while
    /// running (A refused, relaunch into B, switch to A); a change made while Kvotar was closed
    /// leaves it.
    func testARefusalIsLiftedByASwitchSeenAfterARelaunch() async throws {
        try await recordPreviousWeek()
        network.script(.answer(401, [:], "{}"))
        _ = await coordinator.codexCycleForTesting()
        var state = try await attemptState()
        XCTAssertTrue(state.refused)

        // Renewed while Kvotar was closed, then relaunched on A: still refused.
        try writeAuth(token: "tok-renewed-while-closed")
        let later = Date().addingTimeInterval(25 * 3600)
        let first = makeCoordinator(viewModel: AppViewModel(), adapter: makeAdapter())
        first.clock = { later }
        _ = await first.codexCycleForTesting()
        state = try await attemptState()
        XCTAssertTrue(state.refused, "a change made while closed")
        XCTAssertEqual(network.historyRequests, 1)

        // Relaunched into B, then a switch to A while running.
        let workspaceB = "00000000-0000-4000-8000-0000000000b2"
        try writeAuth(token: "tok-b", workspace: workspaceB)
        network.usage = usageReply(user: "user-synthetic-0002", workspace: workspaceB)
        let relaunched = makeCoordinator(viewModel: AppViewModel(), adapter: makeAdapter())
        relaunched.clock = { later }
        _ = await relaunched.codexCycleForTesting(busy: true)
        try writeAuth(token: "tok-a")
        network.usage = usageReply()
        network.script(.answer(200, [:], historyBody()))
        relaunched.clock = { later.addingTimeInterval(3600) }
        _ = await relaunched.codexCycleForTesting()
        state = try await attemptState()
        XCTAssertFalse(state.refused, "a switch seen while running")
        XCTAssertEqual(network.historyRequests, 2)
    }

    /// "Nothing missing" closes the gate: an ambiguous match, and, with no adjoining record, a
    /// complete week matched by the recorded start the screen uses. No request, no reservation.
    func testNothingMissingSendsNothingAndReservesNothing() async throws {
        // Ambiguous: two recorded windows within 60 s of the saved week's end.
        try await recordPreviousWeek()
        try await store.withPool { pool in
            try pool.write { db in
                let twin = Int(self.previousReset.timeIntervalSince1970) + 30
                try db.execute(sql: """
                    INSERT INTO weekly_windows
                        (tool, account_key, scheduled_reset_at, earliest_reset_at, window_seconds,
                         first_seen_at, last_seen_at, last_sighting_seq, last_used_pct,
                         last_used_at)
                    VALUES ('codex', ?, ?, ?, 604800, ?, ?, 0, 50, ?)
                    """, arguments: [self.personal.rawValue, twin, twin, twin - 86_400,
                                     twin - 3_600, twin - 3_600])
            }
        }
        network.script(.answer(200, [:], historyBody(complete: false)))
        _ = await coordinator.codexCycleForTesting(busy: true)
        let seeded = try await savedWeeks()
        XCTAssertTrue(seeded.isEmpty)
        // Seed an unfinished week ending at the shared end directly.
        let reservedticket = await store.beginHistoryAttempt(account: personal, now: Date())
        let ticket = try XCTUnwrap(reservedticket)
        let period = CodexWeekReport(
            periodId: "period-synthetic-1", plan: "plus",
            startsAt: previousReset.addingTimeInterval(-604_800), endsAt: previousReset,
            windowSeconds: 604_800, usedBasisPoints: 2_212.4, hasSurfaceGroup: true,
            rows: [.init(key: "cli", basisPoints: 2_212.4)], accountingComplete: false,
            dataAsOf: base, approximate: true, coverageComplete: true, readAt: base)
        _ = await store.acceptHistory(ticket: ticket,
                                      outcome: .reply(.init(periods: [period], dropped: 0)),
                                      readAt: Date(), stillValid: { true })
        try await clearAttempt()
        let requests = network.historyRequests
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, requests, "ambiguous")
        var state = try await attemptState()
        XCTAssertNil(state.lastAttemptAt, "ambiguous: no reservation")

        // No adjoining record: the recorded start is 55 s after the live reading's.
        try await clearSavedWeeks()
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: "DELETE FROM weekly_window_polls")
                try db.execute(sql: "DELETE FROM weekly_windows")
            }
        }
        let recordedReset = weeklyReset.addingTimeInterval(55)
        try await recordWindow(reset: recordedReset, at: base.addingTimeInterval(-3_600))
        let recordedStart = recordedReset.addingTimeInterval(-604_800)
        let reservedticket2 = await store.beginHistoryAttempt(account: personal, now: Date())
        let ticket2 = try XCTUnwrap(reservedticket2)
        let complete = CodexWeekReport(
            periodId: "period-synthetic-0", plan: "plus",
            startsAt: recordedStart.addingTimeInterval(-604_800 + 20),
            endsAt: recordedStart.addingTimeInterval(20), windowSeconds: 604_800,
            usedBasisPoints: 1_000, hasSurfaceGroup: true,
            rows: [.init(key: "cli", basisPoints: 1_000)], accountingComplete: true,
            dataAsOf: base, approximate: true, coverageComplete: true, readAt: base)
        _ = await store.acceptHistory(ticket: ticket2,
                                      outcome: .reply(.init(periods: [complete], dropped: 0)),
                                      readAt: Date(), stillValid: { true })
        try await clearAttempt()
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, requests, "the recorded start matches within 20 s")
        state = try await attemptState()
        XCTAssertNil(state.lastAttemptAt, "no adjoining record: no reservation")
    }

    /// A history 429 leaves the meter's value and time alone; rendered ten minutes later, its
    /// age has grown and the stale rule applies.
    func testARefusedHistoryLeavesTheMeterAndItsAge() async throws {
        try await recordPreviousWeek()
        _ = await coordinator.pollOnceForTesting(tool: .codex)
        let hero = viewModel.codexState.header?.heroText
        let polledAt = try XCTUnwrap(coordinator.publishedPolledAtForTesting(tool: .codex))
        viewModel.refreshFreshness(now: polledAt.addingTimeInterval(5))
        let ageBefore = viewModel.codexState.header?.sourceTag?.age
        network.script(.answer(429, ["Retry-After": "30"], "{}"))
        _ = await coordinator.codexHistoryStepForTesting()
        XCTAssertEqual(network.historyRequests, 1)
        XCTAssertGreaterThan(coordinator.holdRemainingForTesting(tool: .codex), 0)
        XCTAssertEqual(viewModel.codexState.header?.heroText, hero)
        XCTAssertEqual(coordinator.publishedPolledAtForTesting(tool: .codex), polledAt)
        viewModel.refreshFreshness(now: polledAt.addingTimeInterval(630))
        let tag = viewModel.codexState.header?.sourceTag
        XCTAssertEqual(viewModel.codexState.header?.heroText, hero)
        XCTAssertNotEqual(tag?.age, ageBefore, "the age has grown")
        XCTAssertEqual(tag?.age, "10m ago")
        XCTAssertEqual(tag?.ageIsAmber, true, "past two minutes")
    }

    /// Wednesday's early reset: the saved complete week matches the adjoining record by its
    /// scheduled end, `Last week` shows the switch and the products, a project request after the
    /// observed end is not counted, and eligible cycles over the next 48 hours send nothing.
    func testAnEarlyResetWeekIsMatchedOnceAndNotAskedAgain() async throws {
        let thisStart = weeklyReset.addingTimeInterval(-604_800)
        let scheduled = thisStart.addingTimeInterval(2 * 86_400)
        try await recordWindow(reset: scheduled, at: thisStart.addingTimeInterval(-3 * 86_400))
        try await recordWindow(reset: weeklyReset, at: thisStart)
        func event(_ name: String, at: Date) -> TokenEvent {
            var event = TokenEvent(
                tool: .codex, sessionId: name, project: "/synthetic/\(name)",
                model: "gpt-synthetic", surfaceBucket: "CLI", slug: nil, startedAt: at,
                inputTokens: 1_000, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0,
                recordedAt: at, dedupKey: "\(name)_1", legacyDedupKey: nil,
                originator: "codex_cli_rs")
            event.accountKey = personal
            return event
        }
        try await store.writeTokenEvents([
            event("inside", at: thisStart.addingTimeInterval(-3_600)),
            event("late", at: thisStart.addingTimeInterval(3_600))])
        network.script(.answer(200, [:], historyBody(
            start: scheduled.addingTimeInterval(-604_800), end: thisStart)))
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 1)
        let saved = try await savedWeeks()
        XCTAssertEqual(saved.count, 1)

        await coordinator.pollOnceForTesting(tool: .codex)
        viewModel.selectPeriod(.lastWeek, tool: .codex)
        let shown = await until { self.lastWeek?.productView?.rows.map(\.name)
            == ["Codex CLI", "Work web", "Codex exec"] }
        XCTAssertTrue(shown, "\(String(describing: lastWeek?.productView?.rows.map(\.name)))")
        XCTAssertEqual(lastWeek?.viewSwitch, .product)
        let span = viewModel.readingSpans(for: .codex)?.spans[.lastWeek]?.interval
        XCTAssertEqual(span?.end, thisStart, "Last week ends at its observed end")
        var lastWeekReport: LocalPeriodReportState?
        coordinator.onPeriodReportAppliedForTesting = { tool, period, state in
            if tool == .codex, period == .lastWeek { lastWeekReport = state }
        }
        viewModel.selectView(.project)
        viewModel.selectPeriod(.lastWeek, tool: .codex)

        for hours in [25.0, 50.0] {
            coordinator.clock = { Date().addingTimeInterval(hours * 3600) }
            _ = await coordinator.codexCycleForTesting()
        }
        XCTAssertEqual(network.historyRequests, 1, "nothing asked over the next 48 hours")

        let read = await until { lastWeekReport != nil && !(self.lastWeek?.projects.isEmpty ?? true) }
        XCTAssertTrue(read)
        XCTAssertEqual(lastWeek?.view, .project)
        let names = lastWeek?.projects.map(\.name) ?? []
        XCTAssertTrue(names.contains("inside"), "\(names)")
        XCTAssertFalse(names.contains("late"), "the request after the observed end: \(names)")
    }

    /// Reading A's `Last week` failed its row read (retryable). Its retry is paused before its
    /// read; a history revision commits; the retry, released, reads the new week and is dropped.
    /// A keeps what it showed until the next reading publishes.
    func testARetryPausedAcrossAHistoryCommitIsDropped() async throws {
        try await recordPreviousWeek()
        let fault = RowFault()
        SQLiteStore.codexReportsFaultForTesting = { try fault.check() }
        defer { SQLiteStore.codexReportsFaultForTesting = nil }
        fault.armed = true
        await coordinator.pollOnceForTesting(tool: .codex)
        viewModel.selectPeriod(.lastWeek, tool: .codex)
        let failed = await until {
            self.viewModel.readingSpans(for: .codex)?.products[.lastWeek]?.split
                == .unavailable(.readFailed)
        }
        XCTAssertTrue(failed)
        fault.armed = false

        let pause = Pause()
        coordinator.beforeProductRetryReadForTesting = { _ in await pause.wait() }
        let retries = coordinator.productRetriesForTesting
        coordinator.popoverOpened()
        let paused = await until { pause.hasReached }
        XCTAssertTrue(paused, "the retry started and waits before its read")

        network.script(.answer(200, [:], historyBody()))
        _ = await coordinator.codexHistoryStepForTesting()
        XCTAssertEqual(network.historyRequests, 1)
        let saved = try await savedWeeks()
        XCTAssertEqual(saved.count, 1)

        pause.release()
        let finished = await until { self.coordinator.productRetriesForTesting == retries + 1 }
        XCTAssertTrue(finished)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(lastWeek?.productView, "the retry that read the new week is dropped")
        XCTAssertEqual(viewModel.readingSpans(for: .codex)?.products[.lastWeek]?.split,
                       .unavailable(.readFailed))
        await coordinator.pollOnceForTesting(tool: .codex)
        let next = await until { self.lastWeek?.productView != nil }
        XCTAssertTrue(next, "the next reading shows it")
    }

    /// A failed row read, then an accepted 429 (no saved field changes), the read repaired, the
    /// popover opened before another poll: the saved week recovers locally, with no further GET.
    func testAnAcceptedRefusalLetsTheRepairedReadRecover() async throws {
        try await recordPreviousWeek()
        network.script(.answer(200, [:], historyBody(complete: false)))
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 1)
        try await clearAttempt()

        let fault = RowFault()
        SQLiteStore.codexReportsFaultForTesting = { try fault.check() }
        defer { SQLiteStore.codexReportsFaultForTesting = nil }
        fault.armed = true
        await coordinator.pollOnceForTesting(tool: .codex)
        viewModel.selectPeriod(.lastWeek, tool: .codex)
        let failed = await until {
            self.viewModel.readingSpans(for: .codex)?.products[.lastWeek]?.split
                == .unavailable(.readFailed)
        }
        XCTAssertTrue(failed)
        fault.armed = false

        network.script(.answer(429, ["Retry-After": "30"], "{}"))
        let number = coordinator.historyNumber[.codex, default: 0]
        _ = await coordinator.codexHistoryStepForTesting()
        XCTAssertEqual(network.historyRequests, 2)
        XCTAssertEqual(coordinator.historyNumber[.codex, default: 0], number,
                       "a refusal changes no saved field")

        coordinator.popoverOpened()
        let recovered = await until { self.lastWeek?.productView?.totalLeft == "22% used" }
        XCTAssertTrue(recovered)
        XCTAssertEqual(network.historyRequests, 2)
    }

    /// A five-hour expiry after a history commit and before the next reading: a reading that
    /// held a usable week keeps it; one that held none still shows none. The next reading shows
    /// the new week.
    func testAFiveHourExpiryAfterAHistoryCommitKeepsWhatTheReadingHeld() async throws {
        // Held a usable week: an unfinished one, then a revision commits.
        try await recordPreviousWeek()
        network.script(.answer(200, [:], historyBody(complete: false)))
        _ = await coordinator.codexCycleForTesting()
        await coordinator.pollOnceForTesting(tool: .codex)
        viewModel.selectPeriod(.lastWeek, tool: .codex)
        let held = await until { self.lastWeek?.productView?.totalLeft == "22% used" }
        XCTAssertTrue(held)
        try await clearAttempt()
        network.script(.answer(200, [:], historyBody(complete: true, used: 3_000,
                                                     asOf: base.addingTimeInterval(60))))
        _ = await coordinator.codexHistoryStepForTesting()
        let revised = try await savedWeeks()
        XCTAssertEqual(revised.first?.usedBasisPoints, 3_000)
        try await expireSpans()
        XCTAssertEqual(lastWeek?.productView?.totalLeft, "22% used", "kept")
        await coordinator.pollOnceForTesting(tool: .codex)
        let next = await until { self.lastWeek?.productView?.totalLeft == "30% used" }
        XCTAssertTrue(next)

        // Held none: no saved week, then one commits.
        try await clearSavedWeeks()
        try await clearAttempt()
        await coordinator.pollOnceForTesting(tool: .codex)
        let none = await until { self.lastWeek?.noSplitLine == "No breakdown for last week." }
        XCTAssertTrue(none)
        network.script(.answer(200, [:], historyBody()))
        _ = await coordinator.codexHistoryStepForTesting()
        let saved = try await savedWeeks()
        XCTAssertEqual(saved.count, 1)
        try await expireSpans()
        XCTAssertNil(lastWeek?.productView, "still none")
        XCTAssertEqual(lastWeek?.noSplitLine, "No breakdown for last week.")
        await coordinator.pollOnceForTesting(tool: .codex)
        let shown = await until { self.lastWeek?.productView != nil }
        XCTAssertTrue(shown)
    }

    /// The five-hour expiry's windows-only read, for the reading on screen.
    private func expireSpans() async throws {
        var resolved = false
        coordinator.spansResolvedForTesting = { _ in resolved = true }
        defer { coordinator.spansResolvedForTesting = nil }
        coordinator.refreshReadingSpans(
            .codex, reading: coordinator.publishedSerialForTesting(tool: .codex))
        let done = await until { resolved }
        XCTAssertTrue(done)
        try await Task.sleep(nanoseconds: 50_000_000)
    }

    // MARK: Codex's `Last week` across a gap (Decided 32)

    // The real shape, as offsets from this week's start (`weeklyReset` less a week), which
    // stands for 3 Dec 08:52: W2 ends 17 h 11 min before it (2 Dec 15:41), and W1 ends 5 h
    // 58 min before W2 starts (25 Nov 09:43). The harness's readings follow the real clock, so
    // the plan's fixed instants are the same offsets: the first cycle at 7 Dec 06:00, the later
    // eligible ones at 8 Dec 07:00 and 9 Dec 08:00, 25 hours apart, before this week's reset
    // and before W2's seven days run out (9 Dec 15:41). In seconds: 17 h 11 min is 61,860,
    // 5 h 58 min 21,480, and 7 Dec 06:00 is 3 days 21 h 8 min (335,280) after this week's start.
    private var gapThisStart: Date { weeklyReset.addingTimeInterval(-604_800) }
    private var gapW2End: Date { gapThisStart.addingTimeInterval(-61_860) }
    private var gapW2Start: Date { gapW2End.addingTimeInterval(-604_800) }
    private var gapW1End: Date { gapW2Start.addingTimeInterval(-21_480) }
    private var gapFirst: Date { gapThisStart.addingTimeInterval(335_280) }
    private var gapSecond: Date { gapFirst.addingTimeInterval(25 * 3600) }
    private var gapThird: Date { gapFirst.addingTimeInterval(50 * 3600) }

    private struct Period {
        var id: String
        var start: Date
        var end: Date
        var complete = true
        var used = 2_212.4
    }

    private var gapW1: Period {
        Period(id: "period-w1", start: gapW1End.addingTimeInterval(-604_800), end: gapW1End)
    }
    private var gapW2: Period { Period(id: "period-w2", start: gapW2Start, end: gapW2End) }

    /// A history reply carrying `periods`, each with OpenAI's three rows.
    private func periodsBody(_ periods: [Period], asOf: Date? = nil) -> String {
        let listed = periods.map { period in
            """
            {"id":"\(period.id)","window_minutes":10080,"plan_type":"plus",
             "starts_at":"\(iso(period.start))","ends_at":"\(iso(period.end))",
             "accounting_complete":\(period.complete),"used_basis_points":\(period.used),
             "breakdowns":[{"dimension":"surface","rows":[
               {"key":"cli","basis_points":1530.6},{"key":"work_web","basis_points":681.8},
               {"key":"exec","basis_points":null}]}]}
            """
        }.joined(separator: ",")
        return """
        {"data_as_of":"\(iso(asOf ?? base))","approximate":true,"coverage_complete":true,
         "periods":[\(listed)]}
        """
    }

    /// Saves `periods` as an accepted reply would, then frees the day's attempt again.
    private func seed(_ periods: [Period]) async throws {
        let reserved = await store.beginHistoryAttempt(account: personal, now: Date())
        let ticket = try XCTUnwrap(reserved)
        let reports = periods.map { period in
            CodexWeekReport(
                periodId: period.id, plan: "plus", startsAt: period.start, endsAt: period.end,
                windowSeconds: 604_800, usedBasisPoints: period.used, hasSurfaceGroup: true,
                rows: [.init(key: "cli", basisPoints: period.used)],
                accountingComplete: period.complete, dataAsOf: base, approximate: true,
                coverageComplete: true, readAt: base)
        }
        let accepted = await store.acceptHistory(
            ticket: ticket, outcome: .reply(.init(periods: reports, dropped: 0)), readAt: Date(),
            stillValid: { true })
        XCTAssertTrue(accepted.accepted)
        try await clearAttempt()
    }

    private func codexEvent(_ name: String, at: Date) -> TokenEvent {
        var event = TokenEvent(
            tool: .codex, sessionId: name, project: "/synthetic/\(name)",
            model: "gpt-synthetic", surfaceBucket: "CLI", slug: nil, startedAt: at,
            inputTokens: 1_000, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0,
            recordedAt: at, dedupKey: "\(name)_1", legacyDedupKey: nil,
            originator: "codex_cli_rs")
        event.accountKey = personal
        return event
    }

    private func setClock(_ instant: Date) { coordinator.clock = { instant } }

    /// The reader picks `Last week`, and its local report is read, as the app's pick does.
    private func pickLastWeek() {
        viewModel.selectPeriod(.lastWeek, tool: .codex)
        coordinator.refreshPeriodReport(.codex, .lastWeek, reason: "period")
    }

    /// `25 Nov`, the Mac's time zone, as the total's end is printed.
    private func day(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "d MMM"
        return format.string(from: date)
    }

    /// A dated week's title dates, worked out here on their own: the start's day, then the last
    /// day the half-open week reaches, upper case.
    private func titleDates(_ start: Date, _ end: Date) -> String {
        let calendar = Calendar.current
        let endDay = calendar.startOfDay(for: end)
        let last = end > endDay ? end : calendar.date(byAdding: .day, value: -1, to: endDay)!
        let sameMonth = calendar.component(.month, from: start)
            == calendar.component(.month, from: last)
        let first = sameMonth ? String(calendar.component(.day, from: start)) : day(start)
        return "\(first)–\(day(last))".uppercased()
    }

    private var shownNames: [String] { lastWeek?.projects.map(\.name) ?? [] }
    private var codexRows: [String] { ["Codex CLI", "Work web", "Codex exec"] }

    /// OpenAI's W1 and W2 saved by the first cycle, with no record of W2: the next reading's
    /// `Last week` is W2, its dates, products and projects together; the later eligible cycles
    /// send nothing and reserve nothing, since W2's complete report is saved.
    func testAGappedPreviousWeekShowsOpenAIsWeekAndAsksNothingMore() async throws {
        try await store.writeTokenEvents([
            codexEvent("inside", at: gapW2End.addingTimeInterval(-86_400)),
            codexEvent("gap", at: gapThisStart.addingTimeInterval(-8 * 3600)),
            codexEvent("before", at: gapW2Start.addingTimeInterval(-86_400))])
        setClock(gapFirst)
        network.script(.answer(200, [:], periodsBody([gapW1, gapW2])))
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 1)
        let saved = try await savedWeeks()
        XCTAssertEqual(Set(saved.map(\.periodId)), ["period-w1", "period-w2"])
        let attempt = try await attemptState().lastAttemptAt
        XCTAssertNotNil(attempt)

        await coordinator.pollOnceForTesting(tool: .codex)
        pickLastWeek()
        let shown = await until { self.lastWeek?.productView?.rows.map(\.name) == self.codexRows }
        XCTAssertTrue(shown, "\(String(describing: lastWeek?.productView?.rows.map(\.name)))")
        XCTAssertEqual(lastWeek?.viewSwitch, .product)
        XCTAssertEqual(viewModel.readingSpans(for: .codex)?.spans[.lastWeek],
                       .interval(DateInterval(start: gapW2Start, end: gapW2End)))
        XCTAssertEqual(lastWeek?.productView?.totalLeft, "22% used")
        XCTAssertEqual(lastWeek?.productView?.totalRight, "week ending \(day(gapW2End))")
        XCTAssertEqual(lastWeek?.titleDates, titleDates(gapW2Start, gapW2End))

        viewModel.selectView(.project)
        pickLastWeek()
        let read = await until { !self.shownNames.isEmpty }
        XCTAssertTrue(read)
        XCTAssertEqual(shownNames, ["inside"], "W2 only: not the gap, not the week before")

        for instant in [gapSecond, gapThird] {
            setClock(instant)
            _ = await coordinator.codexCycleForTesting()
        }
        XCTAssertEqual(network.historyRequests, 1, "nothing missing: no request")
        let after = try await attemptState().lastAttemptAt
        XCTAssertEqual(after, attempt, "no reservation")
    }

    /// The control beside it: W2 recorded and no report saved, on the first later cycle.
    func testAMissingReportIsAskedForOnTheFirstLaterCycle() async throws {
        try await missingReportIsAskedFor(at: gapSecond)
    }

    /// The same control, on its own store, at the second later cycle: still within W2's seven
    /// days, so it reserves and sends.
    func testAMissingReportIsAskedForOnTheSecondLaterCycle() async throws {
        try await missingReportIsAskedFor(at: gapThird)
    }

    private func missingReportIsAskedFor(at instant: Date) async throws {
        try await recordWindow(reset: gapW2End, at: gapW2Start.addingTimeInterval(86_400))
        setClock(instant)
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 1)
        let attempt = try await attemptState().lastAttemptAt
        XCTAssertNotNil(attempt)
    }

    /// A recorded, complete W2 and no record of the current window (its write lost): the gate
    /// still finds W2, so nothing is asked and nothing reserved.
    func testWithNoCurrentRecordACompleteRecordedWeekAsksNothing() async throws {
        try await recordWindow(reset: gapW2End, at: gapW2Start.addingTimeInterval(86_400))
        try await seed([gapW2])
        setClock(gapFirst)
        await coordinator.pollOnceForTesting(tool: .codex)
        let reset = Int(weeklyReset.timeIntervalSince1970)
        try await store.withPool { pool in
            try pool.write { db in
                try db.execute(sql: """
                    DELETE FROM weekly_window_polls WHERE window_id IN
                        (SELECT id FROM weekly_windows WHERE scheduled_reset_at = ?)
                    """, arguments: [reset])
                try db.execute(sql: "DELETE FROM weekly_windows WHERE scheduled_reset_at = ?",
                               arguments: [reset])
            }
        }
        _ = await coordinator.codexHistoryStepForTesting()
        XCTAssertEqual(network.historyRequests, 0)
        let attempt = try await attemptState().lastAttemptAt
        XCTAssertNil(attempt)
    }

    /// Two report-only weeks ending 30 s apart at the top, both unfinished and recent: the
    /// choice is ambiguous, so nothing is asked and nothing reserved.
    func testTwoReportOnlyWinnersWithinAMinuteAskNothing() async throws {
        var w2 = gapW2
        w2.complete = false
        let twin = Period(id: "period-w2-twin", start: gapW2Start.addingTimeInterval(30),
                          end: gapW2End.addingTimeInterval(30), complete: false)
        try await seed([w2, twin])
        setClock(gapFirst)
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 0)
        let attempt = try await attemptState().lastAttemptAt
        XCTAssertNil(attempt)
    }

    /// Two unfinished reports matching the winning record W2: ambiguous, nothing asked.
    func testTwoReportsMatchingTheWinningRecordAskNothing() async throws {
        try await recordWindow(reset: gapW2End, at: gapW2Start.addingTimeInterval(86_400))
        var w2 = gapW2
        w2.complete = false
        let other = Period(id: "period-w2-other", start: gapW2Start.addingTimeInterval(20),
                           end: gapW2End.addingTimeInterval(20), complete: false)
        try await seed([w2, other])
        setClock(gapFirst)
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 0)
        let attempt = try await attemptState().lastAttemptAt
        XCTAssertNil(attempt)
    }

    /// Nothing saved: the reading shows the assumed week. A history save then lands; a spans
    /// refresh of the same reading keeps its assumed dates, projects and no switch; the next
    /// reading shows W2's dates, the other request and the products, together.
    func testAFirstSaveUnderAnAssumedWeekShowsWithTheNextReading() async throws {
        // 2 Dec 20:00 is in the assumed week (26 Nov 08:52 → 3 Dec 08:52), not in W2;
        // 25 Nov 20:00 is in W2, not in the assumed week. Both are 4 h 19 min (15,540 s) after
        // 15:41.
        try await store.writeTokenEvents([
            codexEvent("assumed", at: gapW2End.addingTimeInterval(15_540)),
            codexEvent("openai", at: gapW2Start.addingTimeInterval(15_540))])
        setClock(gapFirst)
        await coordinator.pollOnceForTesting(tool: .codex)
        viewModel.selectView(.project)
        pickLastWeek()
        let assumedStart = gapThisStart.addingTimeInterval(-604_800)
        let first = await until { self.shownNames == ["assumed"] }
        XCTAssertTrue(first, "\(shownNames)")
        XCTAssertEqual(lastWeek?.titleDates, titleDates(assumedStart, gapThisStart))
        XCTAssertNil(lastWeek?.viewSwitch)

        network.script(.answer(200, [:], periodsBody([gapW2])))
        _ = await coordinator.codexHistoryStepForTesting()
        let saved = try await savedWeeks()
        XCTAssertEqual(saved.count, 1)
        try await expireSpans()
        XCTAssertEqual(lastWeek?.titleDates, titleDates(assumedStart, gapThisStart), "held")
        XCTAssertEqual(shownNames, ["assumed"])
        XCTAssertNil(lastWeek?.viewSwitch)
        XCTAssertEqual(viewModel.readingSpans(for: .codex)?.spans[.lastWeek],
                       .assumed(DateInterval(start: assumedStart, end: gapThisStart)))

        await coordinator.pollOnceForTesting(tool: .codex)
        pickLastWeek()
        let next = await until { self.shownNames == ["openai"] }
        XCTAssertTrue(next, "\(shownNames)")
        XCTAssertEqual(lastWeek?.titleDates, titleDates(gapW2Start, gapW2End))
        XCTAssertEqual(lastWeek?.viewSwitch, .project)
        XCTAssertEqual(viewModel.readingSpans(for: .codex)?.products[.lastWeek]?.split.hasSplit,
                       true)
    }

    /// A same-id revision that ends the week earlier: the reading on screen keeps its dates,
    /// projects and figures through a spans refresh; the next reading shows the revision's.
    func testARevisedWeekKeepsItsDatesProjectsAndFiguresUntilTheNextReading() async throws {
        let revisedEnd = gapW2End.addingTimeInterval(-106_860)   // 1 Dec 10:00
        try await store.writeTokenEvents([
            // 1 Dec 12:00: inside W2 as first reported, after the revised end.
            codexEvent("between", at: gapW2End.addingTimeInterval(-99_660)),
            // 1 Dec 09:00: inside both, so it stays after the revision.
            codexEvent("kept", at: gapW2End.addingTimeInterval(-110_460))])
        setClock(gapFirst)
        var w2 = gapW2
        w2.complete = false
        network.script(.answer(200, [:], periodsBody([w2])))
        _ = await coordinator.codexCycleForTesting()
        await coordinator.pollOnceForTesting(tool: .codex)
        pickLastWeek()
        let held = await until { self.lastWeek?.productView?.totalLeft == "22% used" }
        XCTAssertTrue(held)

        try await clearAttempt()
        let revised = Period(id: "period-w2", start: gapW2Start, end: revisedEnd, complete: true,
                             used: 3_000)
        network.script(.answer(200, [:], periodsBody([revised], asOf: base.addingTimeInterval(60))))
        _ = await coordinator.codexHistoryStepForTesting()
        let saved = try await savedWeeks()
        XCTAssertEqual(saved.first?.endsAt, revisedEnd)
        try await expireSpans()
        XCTAssertEqual(lastWeek?.titleDates, titleDates(gapW2Start, gapW2End))
        XCTAssertEqual(lastWeek?.productView?.totalLeft, "22% used")
        XCTAssertEqual(lastWeek?.productView?.totalRight, "week ending \(day(gapW2End))")
        viewModel.selectView(.project)
        pickLastWeek()
        let counted = await until { Set(self.shownNames) == ["between", "kept"] }
        XCTAssertTrue(counted, "\(shownNames)")

        await coordinator.pollOnceForTesting(tool: .codex)
        pickLastWeek()
        let next = await until {
            self.lastWeek?.titleDates == self.titleDates(self.gapW2Start, revisedEnd)
        }
        XCTAssertTrue(next, "\(String(describing: lastWeek?.titleDates))")
        // A successful read of the revised span: only the project inside it remains.
        let gone = await until { self.shownNames == ["kept"] }
        XCTAssertTrue(gone, "\(shownNames)")
        viewModel.selectView(.product)
        XCTAssertEqual(lastWeek?.productView?.totalLeft, "30% used")
        XCTAssertEqual(lastWeek?.productView?.totalRight, "week ending \(day(revisedEnd))")
    }

    /// A failed read of the saved weeks fails `Last week` whole; the next read request's retry
    /// brings its span and products back together. A history save since the publish stops it.
    func testAFailedCodexLastWeekLookupRecoversAsOneUnit() async throws {
        setClock(gapFirst)
        var unfinished = gapW2
        unfinished.complete = false
        network.script(.answer(200, [:], periodsBody([gapW1, unfinished])))
        _ = await coordinator.codexCycleForTesting()
        let fault = RowFault()
        SQLiteStore.codexReportsFaultForTesting = { try fault.check() }
        defer { SQLiteStore.codexReportsFaultForTesting = nil }
        fault.armed = true
        await coordinator.pollOnceForTesting(tool: .codex)
        let failed = await until {
            self.viewModel.readingSpans(for: .codex)?.products[.lastWeek]?.split
                == .unavailable(.readFailed)
        }
        XCTAssertTrue(failed)
        XCTAssertEqual(viewModel.readingSpans(for: .codex)?.spans[.lastWeek], .lookupFailed)
        fault.armed = false

        let retries = coordinator.productRetriesForTesting
        coordinator.popoverOpened()
        let recovered = await until {
            self.viewModel.readingSpans(for: .codex)?.spans[.lastWeek]
                == .interval(DateInterval(start: self.gapW2Start, end: self.gapW2End))
        }
        XCTAssertTrue(recovered)
        XCTAssertEqual(coordinator.productRetriesForTesting, retries + 1)
        guard case .codexWeek? = viewModel.readingSpans(for: .codex)?.products[.lastWeek]?.split
        else { return XCTFail("the products came with the span") }
        pickLastWeek()
        let shown = await until { self.lastWeek?.productView?.rows.map(\.name) == self.codexRows }
        XCTAssertTrue(shown)
        XCTAssertEqual(lastWeek?.titleDates, titleDates(gapW2Start, gapW2End))

        // Failed again, then a history save lands before the read request: no retry starts.
        fault.armed = true
        await coordinator.pollOnceForTesting(tool: .codex)
        let failedAgain = await until {
            self.viewModel.readingSpans(for: .codex)?.spans[.lastWeek] == .lookupFailed
        }
        XCTAssertTrue(failedAgain)
        fault.armed = false
        try await clearAttempt()
        network.script(.answer(200, [:], periodsBody([gapW2], asOf: base.addingTimeInterval(60))))
        _ = await coordinator.codexHistoryStepForTesting()
        XCTAssertEqual(network.historyRequests, 2, "the unfinished week is asked again")
        let before = coordinator.productRetriesForTesting
        coordinator.popoverOpened()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(coordinator.productRetriesForTesting, before, "no retry after a save")
        XCTAssertEqual(viewModel.readingSpans(for: .codex)?.spans[.lastWeek], .lookupFailed)
    }

    // MARK: Fix round 2: the real loop

    private var loop: Task<Void, Never>?

    /// Starts the production loop for Codex with short waits after each success.
    private func startLoop(_ intervals: [TimeInterval]) {
        coordinator.successIntervalsForTesting = intervals
        loop = coordinator.startCodexLoopForTesting()
    }

    private func stopLoop() async {
        loop?.cancel()
        await loop?.value
        loop = nil
    }

    /// The time from the second ordinary request to the third; a missing request fails the
    /// test instead of trapping the host.
    private func thirdGap(_ times: [Date]) throws -> TimeInterval {
        let pair = times.count >= 3 ? (times[1], times[2]) : nil
        let (second, third) = try XCTUnwrap(pair, "the third ordinary request never came: \(times.count)")
        return third.timeIntervalSince(second)
    }

    private func waitForUsage(_ count: Int, within seconds: Double) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if network.usageTimes.count >= count { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return network.usageTimes.count >= count
    }

    /// The tasks holding the writer, awaited before the database is closed.
    private var writerHolds: [Task<Void, Never>] = []

    /// Waits for every writer hold to end, then for one write queued after them.
    private func settleWrites() async {
        for hold in writerHolds { await hold.value }
        writerHolds.removeAll()
        try? await store?.withPool { pool in try pool.write { _ in } }
    }

    /// Lets a history 429's bookkeeping finish before the test ends: the writer hold released,
    /// the health row written.
    /// Fails the test when a step is still running after `seconds`.
    private func awaitHistorySteps(_ coordinator: PollCoordinator, within seconds: Double = 30,
                                   file: StaticString = #filePath, line: UInt = #line) async {
        let end = Date().addingTimeInterval(seconds)
        while coordinator.historyStepsRunningForTesting > 0, Date() < end {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(coordinator.historyStepsRunningForTesting, 0,
                       "the history step did not finish", file: file, line: line)
    }

    /// Releases the writer holds, awaits the history step itself to its end, and requires its
    /// health row: a missing row fails the test.
    private func awaitHealthRow(file: StaticString = #filePath, line: UInt = #line) async {
        await settleWrites()
        await awaitHistorySteps(coordinator, file: file, line: line)
        let rows = try? await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM poll_health_events") ?? 0
            }
        }
        XCTAssertGreaterThan(rows ?? 0, 0, "no health row", file: file, line: line)
        await settleWrites()
    }

    /// Holds the store's writer from another thread until the returned closure is called;
    /// returns once held. Calling the closure more than once is harmless.
    private func holdWriterUntilReleased() -> () -> Void {
        let store = self.store!
        let held = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        writerHolds.append(Task.detached {
            try? await store.withPool { pool in
                try pool.write { _ in
                    held.signal()
                    release.wait()
                }
            }
        })
        held.wait()
        return { release.signal() }
    }

    private func healthRowCount(_ store: SQLiteStore) async throws -> Int {
        try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM poll_health_events") ?? 0
            }
        }
    }

    /// Holds the store's writer from another thread until `seconds` pass; returns once held.
    private func holdWriter(_ seconds: TimeInterval) {
        let store = self.store!
        let held = DispatchSemaphore(value: 0)
        writerHolds.append(Task.detached {
            try? await store.withPool { pool in
                try pool.write { _ in
                    held.signal()
                    Thread.sleep(forTimeInterval: seconds)
                }
            }
        })
        held.wait()
    }

    /// The real loop: an accepted history 429 with `Retry-After: 5` sets the next ordinary
    /// request by its own deadline, about 5 s after the refusal, not the 30 s ordinary wait.
    func testTheLoopTakesAHistoryRefusalsOwnDeadline() async throws {
        try await recordPreviousWeek()
        network.script(.answer(429, ["Retry-After": "5"], "{}"))
        startLoop([1, 30])
        let third = await waitForUsage(3, within: 20)
        await stopLoop()
        XCTAssertTrue(third)
        XCTAssertEqual(network.historyRequests, 1)
        let times = network.usageTimes
        let gap = try thirdGap(times)
        XCTAssertGreaterThanOrEqual(gap, 5)
        XCTAssertLessThan(gap, 10, "the refusal's own deadline, not the ordinary 30 s")
    }

    /// The real loop: the attempt's reservation held up by the store; the next ordinary
    /// request keeps its time, nothing is sent, and the late reservation stays.
    func testTheLoopIsNotHeldByADelayedReservation() async throws {
        try await recordPreviousWeek()
        var once = true
        coordinator.beforeHistoryReserveForTesting = { [unowned self] in
            guard once else { return }
            once = false
            self.holdWriter(2.5)
        }
        startLoop([1, 1])
        let third = await waitForUsage(3, within: 10)
        let times = network.usageTimes
        await stopLoop()
        XCTAssertTrue(third)
        XCTAssertLessThan(try thirdGap(times), 2,
                          "the next ordinary request did not wait for the store")
        try await Task.sleep(nanoseconds: 2_000_000_000)
        XCTAssertEqual(network.historyRequests, 0)
        let state = try await attemptState()
        XCTAssertNotNil(state.lastAttemptAt, "the reservation made late stays")
    }

    /// The real loop: a reply that takes eight seconds is saved, and the next ordinary request
    /// comes at the time fixed at the poll's completion.
    func testTheLoopKeepsItsTimeThroughAnEightSecondSuccess() async throws {
        try await recordPreviousWeek()
        network.script(.hold(200, [:], historyBody()))
        startLoop([1, 10])
        let arrived = await until { self.network.hasArrived }
        XCTAssertTrue(arrived)
        try await Task.sleep(nanoseconds: 8_000_000_000)
        network.release()
        let third = await waitForUsage(3, within: 10)
        let times = network.usageTimes
        await stopLoop()
        XCTAssertTrue(third)
        XCTAssertEqual(try thirdGap(times), 10, accuracy: 1)
        let saved = try await savedWeeks()
        XCTAssertEqual(saved.count, 1)
    }

    /// The real loop: an accepted `Retry-After: 300` whose health write is blocked past the
    /// ordinary poll's time. The hold is published before the write, so the ordinary request
    /// is not made.
    func testTheLoopDoesNotPollThroughAHoldWhoseBookkeepingIsBlocked() async throws {
        try await recordPreviousWeek()
        network.script(.answer(429, ["Retry-After": "300"], "{}"))
        coordinator.onHistoryOutcomeForTesting = { [unowned self] outcome, accepted in
            if accepted, case .rateLimited = outcome { self.holdWriter(3) }
        }
        startLoop([1, 1])
        let second = await waitForUsage(2, within: 10)
        XCTAssertTrue(second)
        let refused = await until { self.network.historyRequests == 1 }
        XCTAssertTrue(refused)
        try await Task.sleep(nanoseconds: 4_000_000_000)
        XCTAssertEqual(network.usageTimes.count, 2, "no ordinary request during the hold")
        XCTAssertGreaterThan(coordinator.holdRemainingForTesting(tool: .codex), 280)
        await stopLoop()
        await awaitHealthRow()
    }

    // MARK: Fix round 2: deadline, proof, plain file

    /// A 404 whose write is queued past the poll's time while the main actor is busy, so the
    /// timer cannot cancel the slot: the transaction itself refuses to commit. No marker; the
    /// reservation stays.
    func testAQueuedWriteAfterThePollsTimeIsRefusedByTheDatabase() async throws {
        try await recordPreviousWeek()
        network.script(.answer(404, [:], ""))
        var outcome: Bool?
        coordinator.onHistoryOutcomeForTesting = { _, accepted in outcome = accepted }
        coordinator.beforeHistoryAcceptForTesting = { [unowned self] in
            self.holdWriter(1.5)
            Task { @MainActor in Thread.sleep(forTimeInterval: 2) }
        }
        _ = await coordinator.codexCycleForTesting(interval: 1)
        let written = await until { outcome != nil }
        XCTAssertTrue(written)
        XCTAssertEqual(outcome, false)
        let state = try await attemptState()
        XCTAssertNil(state.noReportUntil, "no 404 marker")
        XCTAssertNotNil(state.lastAttemptAt, "the reservation stays")
    }

    /// A relaunch on previously refused A; A's step waits on the store while B is proven (its
    /// change counted). The A step resumes: B's change does not lift A's marker.
    func testAStepWaitingWhileAnotherSignInIsProvenLiftsNothing() async throws {
        try await recordPreviousWeek()
        network.script(.answer(401, [:], "{}"))
        _ = await coordinator.codexCycleForTesting()
        var state = try await attemptState()
        XCTAssertTrue(state.refused)

        let relaunched = makeCoordinator(viewModel: AppViewModel(), adapter: makeAdapter())
        relaunched.clock = { Date().addingTimeInterval(25 * 3600) }
        let pause = Pause()
        var paused = true
        relaunched.beforeHistoryRefusalCheckForTesting = {
            if paused { paused = false; await pause.wait() }
        }
        let cycle = Task { await relaunched.codexCycleForTesting() }
        let reached = await until { pause.hasReached }
        XCTAssertTrue(reached)
        let workspaceB = "00000000-0000-4000-8000-0000000000b2"
        try writeAuth(token: "tok-b", workspace: workspaceB)
        network.usage = usageReply(user: "user-synthetic-0002", workspace: workspaceB)
        await relaunched.pollOnceForTesting(tool: .codex)
        pause.release()
        _ = await cycle.value
        state = try await attemptState()
        XCTAssertTrue(state.refused, "B's change is not A's proof")
        XCTAssertEqual(network.historyRequests, 1)
    }

    /// A link installed after the ordinary poll and before the history step: no reservation,
    /// no request.
    func testALinkInstalledAfterThePollGetsNoReservation() async throws {
        try await recordPreviousWeek()
        await coordinator.pollOnceForTesting(tool: .codex)
        let target = directory.appendingPathComponent("linked-auth.json")
        try FileManager.default.moveItem(at: authURL, to: target)
        try FileManager.default.createSymbolicLink(at: authURL, withDestinationURL: target)
        network.script(.answer(200, [:], historyBody()))
        _ = await coordinator.codexHistoryStepForTesting()
        XCTAssertEqual(network.historyRequests, 0)
        let state = try await attemptState()
        XCTAssertNil(state.lastAttemptAt, "no reservation")
    }

    // MARK: Fix round 3

    /// The real loop: a 404 whose write is queued past the poll's time. The ordinary request is
    /// made while the writer is still blocked, and the write, released, leaves no marker.
    func testTheLoopIsNotHeldByAWriteThatCanNoLongerLand() async throws {
        try await recordPreviousWeek()
        network.script(.answer(404, [:], ""))
        var once = true
        var outcome: Bool?
        coordinator.onHistoryOutcomeForTesting = { _, accepted in outcome = accepted }
        coordinator.beforeHistoryAcceptForTesting = { [unowned self] in
            guard once else { return }
            once = false
            self.holdWriter(4)
        }
        startLoop([1, 1])
        let second = await waitForUsage(2, within: 10)
        XCTAssertTrue(second)
        let blockedFrom = Date()
        let third = await waitForUsage(3, within: 3)
        let times = network.usageTimes
        XCTAssertTrue(third, "the ordinary request came while the writer was blocked")
        if third { XCTAssertLessThan(times[2].timeIntervalSince(blockedFrom), 3) }
        let written = await until { outcome != nil }
        await stopLoop()
        XCTAssertTrue(written)
        XCTAssertEqual(outcome, false)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let state = try await attemptState()
        XCTAssertNil(state.noReportUntil, "no 404 marker")
    }

    /// The real loop: an accepted `Retry-After: 5` with a 120 s ordinary wait and the health
    /// write blocked for 20 s. The wait reaches the sleeper at once: the next ordinary request
    /// comes about 5 s after the refusal.
    func testAnAcceptedWaitReachesTheSleeperBeforeItsBookkeeping() async throws {
        try await recordPreviousWeek()
        network.script(.answer(429, ["Retry-After": "5"], "{}"))
        coordinator.onHistoryOutcomeForTesting = { [unowned self] outcome, accepted in
            if accepted, case .rateLimited = outcome { self.holdWriter(20) }
        }
        startLoop([1, 120])
        let third = await waitForUsage(3, within: 14)
        let times = network.usageTimes
        await stopLoop()
        XCTAssertTrue(third, "the next ordinary request came before the bookkeeping ended")
        await awaitHealthRow()
        let gap = try thirdGap(times)
        XCTAssertGreaterThanOrEqual(gap, 5)
        XCTAssertLessThan(gap, 10)
    }

    /// A link installed while the reservation waits for the writer, after the check outside it
    /// saw a regular file: the check inside the transaction refuses. No reservation, no GET.
    func testALinkInstalledWhileTheReservationWaitsSpendsNothing() async throws {
        try await recordPreviousWeek()
        await coordinator.pollOnceForTesting(tool: .codex)
        let target = directory.appendingPathComponent("linked-auth.json")
        let auth = authURL
        coordinator.beforeHistoryReserveForTesting = { [unowned self] in
            self.holdWriter(1.5)
            Task.detached {
                try? await Task.sleep(nanoseconds: 300_000_000)
                try? FileManager.default.moveItem(at: auth, to: target)
                try? FileManager.default.createSymbolicLink(at: auth, withDestinationURL: target)
            }
        }
        network.script(.answer(200, [:], historyBody()))
        _ = await coordinator.codexHistoryStepForTesting(interval: 5)
        let linked = (try? FileManager.default.destinationOfSymbolicLink(atPath: auth.path)) != nil
        XCTAssertTrue(linked, "the link was in place when the writer ran")
        XCTAssertEqual(network.historyRequests, 0)
        let state = try await attemptState()
        XCTAssertNil(state.lastAttemptAt, "no reservation")
    }

    // MARK: Final fixes

    /// Both real loops: Codex's history GET is held while Claude's loop polls and starts its own
    /// sleep; the GET then answers 429 with `Retry-After: 5` and the health write is blocked for
    /// 20 s. Claude's sleeper does not take Codex's way to hand over the wait: the next ordinary
    /// Codex request comes about 5 s after the refusal.
    func testAClaudeSleeperDoesNotTakeCodexsAcceptedWait() async throws {
        try await recordPreviousWeek()
        network.script(.hold(429, ["Retry-After": "5"], "{}"))
        coordinator.onHistoryOutcomeForTesting = { [unowned self] outcome, accepted in
            if accepted, case .rateLimited = outcome { self.holdWriter(20) }
        }
        startLoop([1, 120])
        let arrived = await until { self.network.hasArrived }
        XCTAssertTrue(arrived)
        let claudeLoop = coordinator.startClaudeLoopForTesting()
        try await Task.sleep(nanoseconds: 500_000_000)
        network.release()
        let third = await waitForUsage(3, within: 14)
        let times = network.usageTimes
        claudeLoop.cancel()
        await claudeLoop.value
        await stopLoop()
        XCTAssertTrue(third, "the next ordinary request came before the bookkeeping ended")
        await awaitHealthRow()
        let gap = try thirdGap(times)
        XCTAssertGreaterThanOrEqual(gap, 5)
        XCTAssertLessThan(gap, 12)
    }

    /// The sign-in file changed since the last poll, so the poll restarts the app-server; Codex
    /// rotates its token again during that restart, which fails, and the web fallback proves the
    /// rotated token. History answers 403 for it. The next poll sees no new change, so the
    /// marker survives it and an otherwise eligible cycle 25 h later.
    func testAWebFallbackAfterARotationKeepsTheRefusalForThatToken() async throws {
        try await recordPreviousWeek()
        let rpc = RotatingDownRPC()
        adapter = makeAdapter(rpc: rpc)
        coordinator = makeCoordinator(viewModel: viewModel, adapter: adapter)
        await coordinator.pollOnceForTesting(tool: .codex)
        try writeAuth(token: "tok-b")
        let auth = authURL
        let accountId = workspace
        rpc.arm {
            try? """
            {"OPENAI_API_KEY":null,"tokens":{"id_token":"id","access_token":"tok-rotated",\
            "refresh_token":"REFRESH-MARKER-91ad","account_id":"\(accountId)"},\
            "last_refresh":"2026-01-02T00:00:00Z"}
            """.write(to: auth, atomically: true, encoding: .utf8)
        }
        network.script(.answer(403, [:], "{}"))
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 1)
        var state = try await attemptState()
        XCTAssertTrue(state.refused)

        await coordinator.pollOnceForTesting(tool: .codex)
        state = try await attemptState()
        XCTAssertTrue(state.refused, "the next poll sees the same token")

        network.script(.answer(200, [:], historyBody()))
        coordinator.clock = { Date().addingTimeInterval(25 * 3600) }
        _ = await coordinator.codexCycleForTesting()
        state = try await attemptState()
        XCTAssertTrue(state.refused, "25 hours later")
        XCTAssertEqual(network.historyRequests, 1, "nothing sent on the refused token")
    }

    /// An accepted `Retry-After: 300` whose health write is blocked, as if Kvotar quit before
    /// it: the hold's deadline is already saved by the accepting write. The running coordinator
    /// holds, and a fresh one, on its own connection to the same database file, restores the
    /// hold before its first poll.
    ///
    /// The writer stays held until the test lets it go, after the fresh coordinator's restore
    /// and the checks on it, so the hold can only have come from the saved setting. The
    /// restore's own forecast-log write waits out the store's busy timeout behind the held
    /// writer and is dropped; that costs a few seconds, not correctness.
    func testAnAcceptedHoldIsSavedWithTheAcceptance() async throws {
        try await recordPreviousWeek()
        network.script(.answer(429, ["Retry-After": "300"], "{}"))
        var release: (() -> Void)?
        defer { release?() }
        coordinator.onHistoryOutcomeForTesting = { [unowned self] outcome, accepted in
            if accepted, case .rateLimited = outcome { release = self.holdWriterUntilReleased() }
        }
        let started = Date()
        let cycle = Task { await self.coordinator.codexCycleForTesting(interval: 1) }
        let reached = await until { release != nil }
        XCTAssertTrue(reached)
        XCTAssertGreaterThan(coordinator.holdRemainingForTesting(tool: .codex), 280)
        let store = try SQLiteStore(path: directory.appendingPathComponent("kvotar.sqlite").path)
        let saved = try await store.readSetting(key: "poll_cooldown_until.codex")
        let epoch = try XCTUnwrap(saved.flatMap(TimeInterval.init),
                                  "saved before the health write")
        XCTAssertGreaterThan(epoch - started.timeIntervalSince1970, 280)
        var rows = try await healthRowCount(store)
        XCTAssertEqual(rows, 0, "the health write is still blocked")

        let relaunched = makeCoordinator(viewModel: AppViewModel(), adapter: makeAdapter(),
                                         store: store)
        await relaunched.restoreForTesting()
        rows = try await healthRowCount(store)
        XCTAssertEqual(rows, 0, "restored while the health write is still blocked")
        XCTAssertGreaterThan(relaunched.holdRemainingForTesting(tool: .codex), 280)
        XCTAssertGreaterThan(relaunched.firstPollDelayForTesting(tool: .codex), 280)
        release?()
        _ = await cycle.value
        await awaitHealthRow()
    }

    /// Successful polls keep returning a weekly reset that passed more than the tolerance ago:
    /// the screen drops that window, and so does the history check. Nothing is sent and the
    /// day's attempt stays unspent; a later reading with a current week is eligible.
    func testAnExpiredWeeklyReadingLeavesTheAttemptUnspent() async throws {
        try await recordPreviousWeek()
        network.usage = usageReply(reset: base.addingTimeInterval(-120))
        network.script(.answer(200, [:], historyBody()))
        _ = await coordinator.codexCycleForTesting()
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 0, "an expired week asks for nothing")
        var state = try await attemptState()
        XCTAssertNil(state.lastAttemptAt, "the attempt is unspent")

        network.usage = usageReply()
        _ = await coordinator.codexCycleForTesting()
        XCTAssertEqual(network.historyRequests, 1, "a current week is eligible")
        state = try await attemptState()
        XCTAssertNotNil(state.lastAttemptAt)
    }

    // MARK: Final fixes: stop, a slow reply

    /// The production `stop()` while the attempt's reservation waits for the writer: the loop
    /// ends at once, no GET is sent, and a loop started afterwards polls as usual.
    func testStopDuringTheReservationSendsNothing() async throws {
        try await recordPreviousWeek()
        coordinator.beforeHistoryReserveForTesting = { [unowned self] in
            self.holdWriter(2)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 200_000_000)
                self.coordinator.stop()
            }
        }
        startLoop([1, 120])
        let task = try XCTUnwrap(loop)
        let ended = Date()
        await task.value
        XCTAssertLessThan(Date().timeIntervalSince(ended), 2, "the loop ends at the stop")
        let usageBefore = network.usageTimes.count
        try await Task.sleep(nanoseconds: 2_500_000_000)
        XCTAssertEqual(network.historyRequests, 0, "no GET")
        XCTAssertEqual(network.usageTimes.count, usageBefore, "nothing after the stop")

        coordinator.beforeHistoryReserveForTesting = nil
        loop = coordinator.startCodexLoopForTesting()
        let polled = await waitForUsage(usageBefore + 1, within: 5)
        await stopLoop()
        XCTAssertTrue(polled, "the next ordinary poll is unaffected")
    }

    /// The production `stop()` while the reply is on its way: the reply delivered afterwards
    /// writes nothing, and a loop started afterwards polls as usual.
    func testStopDuringDeliveryWritesNothing() async throws {
        try await recordPreviousWeek()
        network.script(.hold(200, [:], historyBody()))
        startLoop([1, 120])
        let arrived = await until { self.network.hasArrived }
        XCTAssertTrue(arrived)
        let stoppedAt = Date()
        coordinator.stop()
        network.release()
        let task = try XCTUnwrap(loop)
        await task.value
        XCTAssertLessThan(Date().timeIntervalSince(stoppedAt), 2, "the loop ends at the stop")
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let saved = try await savedWeeks()
        XCTAssertTrue(saved.isEmpty, "no write")
        XCTAssertEqual(coordinator.historyNumber[.codex, default: 0], 0)
        XCTAssertFalse(coordinator.historyTicketHeldForTesting)
        let state = try await attemptState()
        XCTAssertNotNil(state.lastAttemptAt, "the reservation stays")

        let usageBefore = network.usageTimes.count
        loop = coordinator.startCodexLoopForTesting()
        let polled = await waitForUsage(usageBefore + 1, within: 5)
        await stopLoop()
        XCTAssertTrue(polled, "the next ordinary poll is unaffected")
        XCTAssertEqual(network.historyRequests, 1)
    }

    /// A history reply that answers 200 and then sends one byte every half second, never
    /// finishing, through the production `URLSession` fetcher (whose per-request timeout each
    /// byte resets). The 10-second elapsed limit ends it: a timeout, the saved week kept, the
    /// next poll's time unchanged.
    func testAReplyStillSendingBytesIsEndedAtTenSeconds() async throws {
        try await recordPreviousWeek()
        network.script(.answer(200, [:], historyBody(complete: false)))
        _ = await coordinator.codexCycleForTesting()
        let before = try await savedWeeks()
        XCTAssertEqual(before.count, 1)
        try await clearAttempt()

        TrickleProtocol.reset()
        let slow = makeAdapter(historyFetcher: CodexURLSessionFetcher(
            timeout: 10, protocolClasses: [TrickleProtocol.self], followsRedirects: false))
        let slowCoordinator = makeCoordinator(viewModel: AppViewModel(), adapter: slow)
        var outcome: CodexHistoryOutcome?
        slowCoordinator.onHistoryOutcomeForTesting = { result, _ in outcome = result }
        await slowCoordinator.pollOnceForTesting(tool: .codex)
        let start = Date()
        let value = await slowCoordinator.codexHistoryStepForTesting(interval: 120)
        let elapsed = Date().timeIntervalSince(start)
        let due = try XCTUnwrap(value)
        XCTAssertGreaterThanOrEqual(elapsed, 9.5)
        XCTAssertLessThan(elapsed, 13, "ended at the elapsed limit")
        XCTAssertEqual(due.timeIntervalSince(start), 120, accuracy: 1, "the poll time stays")
        XCTAssertEqual(outcome, .failed(category: "timeout"))
        let sending = try XCTUnwrap(TrickleProtocol.lastByteAfter)
        XCTAssertGreaterThan(sending, 9, "bytes were still arriving near the limit")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(TrickleProtocol.stopped, "the data task was cancelled")
        let after = try await savedWeeks()
        XCTAssertEqual(after, before, "the saved week is kept")
    }

    /// A refusal that arrives late in a second (about .9): the saved deadline is never earlier
    /// than the running hold's, so a relaunch restores a hold that ends no sooner.
    func testARestoredHoldNeverEndsBeforeTheRunningOne() async throws {
        try await recordPreviousWeek()
        network.script(.hold(429, ["Retry-After": "300"], "{}"))
        let cycle = Task { await self.coordinator.codexCycleForTesting(interval: 1) }
        let arrived = await until { self.network.hasArrived }
        XCTAssertTrue(arrived)
        // Released at a fraction of 0.85 to 0.95 of a second.
        while true {
            let fraction = Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1)
            if fraction >= 0.85, fraction < 0.95 { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        network.release()
        _ = await cycle.value
        let runningEnd = Date().addingTimeInterval(
            coordinator.holdRemainingForTesting(tool: .codex))
        let fraction = runningEnd.timeIntervalSince1970.truncatingRemainder(dividingBy: 1)
        XCTAssertGreaterThan(fraction, 0.5, "the running hold ends late in a second")
        let saved = try await store.readSetting(key: "poll_cooldown_until.codex")
        let epoch = try XCTUnwrap(saved.flatMap(TimeInterval.init))
        XCTAssertGreaterThanOrEqual(epoch, runningEnd.timeIntervalSince1970 - 0.01)

        let relaunched = makeCoordinator(viewModel: AppViewModel(), adapter: makeAdapter())
        await relaunched.restoreForTesting()
        let restoredEnd = Date().addingTimeInterval(
            relaunched.holdRemainingForTesting(tool: .codex))
        XCTAssertGreaterThanOrEqual(restoredEnd.timeIntervalSince1970,
                                    runningEnd.timeIntervalSince1970 - 0.01,
                                    "the restored hold ends no sooner than the running one")
        await awaitHealthRow()
    }
}

/// Answers a history request with 200 and then one byte every half second, for a minute, until
/// the task is stopped. Records when the last byte went out, counted from the start.
final class TrickleProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var last: TimeInterval?
    nonisolated(unsafe) private static var wasStopped = false
    private let cancelled = NSLock()
    private var isCancelled = false

    static var lastByteAfter: TimeInterval? { lock.withLock { last } }
    static var stopped: Bool { lock.withLock { wasStopped } }
    static func reset() { lock.withLock { last = nil; wasStopped = false } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let started = Date()
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        DispatchQueue.global().async { [self] in
            for _ in 0..<120 {
                Thread.sleep(forTimeInterval: 0.5)
                if cancelled.withLock({ isCancelled }) { return }
                client?.urlProtocol(self, didLoad: Data(" ".utf8))
                let after = Date().timeIntervalSince(started)
                Self.lock.withLock { Self.last = after }
            }
        }
    }

    override func stopLoading() {
        cancelled.withLock { isCancelled = true }
        Self.lock.withLock { Self.wasStopped = true }
    }
}
