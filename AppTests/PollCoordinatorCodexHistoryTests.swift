import XCTest
@testable import KvotarCore
import ClaudeAdapter
import CodexAdapter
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
        let usage: String

        init(usage: String) { self.usage = usage }

        var historyRequests: Int { lock.withLock { historyCount } }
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

    private func usageReply() -> String {
        """
        {"user_id":"user-synthetic-0001","account_id":"\(workspace)","email":"name@example.com",
         "plan_type":"plus","rate_limit":{"allowed":true,"limit_reached":false,
         "primary_window":{"used_percent":9,"limit_window_seconds":604800,
         "reset_at":\(Int(weeklyReset.timeIntervalSince1970))},"secondary_window":null},
         "additional_rate_limits":null,"credits":null,
         "spend_control":{"reached":false,"individual_limit":null},
         "rate_limit_reached_type":null,"rate_limit_reset_credits":{"available_count":0}}
        """
    }

    private func makeAdapter() -> CodexAccountAdapter {
        let reader = CodexAuthFileReader(path: authURL)
        return CodexAccountAdapter(
            rpc: DownRPC(),
            wham: CodexWhamHTTPClient(fetcher: network, historyFetcher: network,
                                      tokenProvider: reader),
            auth: reader,
            metadataReader: CodexSQLiteMetadataReader(
                statePath: directory.appendingPathComponent("state.sqlite"),
                goalsPath: directory.appendingPathComponent("goals.sqlite")))
    }

    private func makeCoordinator(viewModel: AppViewModel,
                                 adapter: CodexAccountAdapter) -> PollCoordinator {
        let sessions = directory.appendingPathComponent("sessions")
        let coordinator = PollCoordinator(
            viewModel: viewModel, store: store, notificationPresenter: SilentPresenter(),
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
                             end: Date? = nil) -> String {
        let end = end ?? previousReset
        return """
        {"data_as_of":"\(iso(base))","approximate":true,"coverage_complete":true,
         "periods":[{"id":"period-synthetic-1","window_minutes":10080,"plan_type":"plus",
          "starts_at":"\(iso(end.addingTimeInterval(-604_800)))","ends_at":"\(iso(end))",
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
        let value8 = try await store.readSetting(key: "poll_cooldown_until.codex")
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
        let value15 = await coordinator.codexCycleForTesting(interval: 0.5)
        let due = try XCTUnwrap(value15)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3, "cut at the poll's due time")
        XCTAssertEqual(due.timeIntervalSince(start), 0.5, accuracy: 0.4, "the poll time stays")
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
}
