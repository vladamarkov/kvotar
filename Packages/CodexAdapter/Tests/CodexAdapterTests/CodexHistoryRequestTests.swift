import XCTest
import SQLite3
import KvotarCore
@testable import CodexAdapter

/// Codex's weekly history request (docs/spec/usage-breakdown.md, "Codex's weekly history"): the
/// formed request on the wire, its binding to the proven reading and to the very sign-in file
/// that supplied the token, its statuses, the lenient decode, and that no reply reaches
/// diagnostics capture. Every token, id and figure is invented; `auth.json` is a file in a
/// temporary folder.
final class CodexHistoryRequestTests: XCTestCase {

    private let refreshMarker = "REFRESH-MARKER-91ad"
    private var scratch: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-codex-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
        HistoryWireProtocol.reset()
    }

    override func tearDown() {
        HistoryWireProtocol.reset()
        try? FileManager.default.removeItem(at: scratch)
        scratch = nil
        super.tearDown()
    }

    // MARK: - Fixtures

    private static let isolatedMetadataReader = CodexSQLiteMetadataReader(
        statePath: URL(fileURLWithPath: "/nonexistent/state_5.sqlite"),
        goalsPath: URL(fileURLWithPath: "/nonexistent/goals_1.sqlite"))

    private var codexHome: URL { scratch.appendingPathComponent("codex-home", isDirectory: true) }
    private var authURL: URL { codexHome.appendingPathComponent("auth.json") }

    private func authJSON(token: String, workspace: String?) -> String {
        let account = workspace.map { #","account_id":"\#($0)""# } ?? ""
        return """
        {"OPENAI_API_KEY":null,"tokens":{"id_token":"id","access_token":"\(token)",\
        "refresh_token":"\(refreshMarker)"\(account)},"last_refresh":"2026-01-01T00:00:00Z"}
        """
    }

    /// Writes the sign-in file by an atomic rename, as Codex does.
    private func writeAuth(token: String, workspace: String? = SyntheticAccount.personal,
                           to url: URL? = nil) throws {
        try authJSON(token: token, workspace: workspace)
            .write(to: url ?? authURL, atomically: true, encoding: .utf8)
    }

    private func wireFetcher(redirects: Bool) -> CodexURLSessionFetcher {
        CodexURLSessionFetcher(timeout: 5, protocolClasses: [HistoryWireProtocol.self],
                               followsRedirects: redirects)
    }

    private func client(history: CodexHTTPFetcher? = nil,
                        auth: CodexTokenProvider? = nil) -> CodexWhamHTTPClient {
        CodexWhamHTTPClient(fetcher: wireFetcher(redirects: true),
                            historyFetcher: history ?? wireFetcher(redirects: false),
                            tokenProvider: auth ?? CodexAuthFileReader(path: authURL))
    }

    private func adapter(rpcAnswers: Bool, wham: CodexWhamClient,
                         auth: CodexTokenProvider? = nil) throws -> CodexAccountAdapter {
        let rpc = rpcAnswers
            ? ScriptedCodexRPC(try rpcReply("account_read_personal", "ratelimits_personal"))
            : ScriptedCodexRPC([.failure(AccountAdapterError.httpStatus(503))])
        return CodexAccountAdapter(rpc: rpc, wham: wham,
                                   auth: auth ?? CodexAuthFileReader(path: authURL),
                                   metadataReader: Self.isolatedMetadataReader)
    }

    /// A proven reading through the app-server or the web path, then the binding's serial.
    private func provenReading(_ adapter: CodexAccountAdapter) async throws -> Int {
        let snapshot = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(snapshot.accountKey, SyntheticAccount.personalKey)
        let serial = await adapter.historyBindingSerial(for: SyntheticAccount.personalKey)
        return try XCTUnwrap(serial, "the reading is bound")
    }

    private var historyRequests: [HistoryWireProtocol.Request] {
        HistoryWireProtocol.requests.filter { $0.url.path.hasSuffix("/plan_limit_history") }
    }

    // MARK: - Done when: one eligible request, one address

    /// Under the real fetcher, through the URL protocol: one GET to the exact address with
    /// `days=7`, the file's token as bearer, the workspace header, `User-Agent: Kvotar/…`, no
    /// cookie, no body, no refresh marker; `auth.json` byte-identical afterwards. Once with the
    /// reading proven by the app-server and once by the web path.
    func testAnEligibleHistoryRequestIsOneGetToOneAddress() async throws {
        for appServer in [true, false] {
            HistoryWireProtocol.reset()
            try writeAuth(token: "tok-history-\(appServer)")
            let before = try Data(contentsOf: authURL)
            HistoryWireProtocol.handler = { request in
                if request.url?.path.hasSuffix("/plan_limit_history") == true {
                    return .respond(200, ["Set-Cookie": "synthetic=1"],
                                    try! fixtureData("plan_limit_history_personal"))
                }
                return .respond(200, [:], try! fixtureData("wham_personal"))
            }
            let adapter = try adapter(rpcAnswers: appServer, wham: client())
            let serial = try await provenReading(adapter)
            let fetch = await adapter.fetchWeeklyHistory(serial: serial)

            guard case .reply(let reply) = fetch.outcome else {
                return XCTFail("\(appServer): \(fetch.outcome)")
            }
            XCTAssertEqual(reply.periods.count, 2)
            XCTAssertTrue(fetch.stillValid())
            let sent = historyRequests
            XCTAssertEqual(sent.count, 1, "\(appServer)")
            let request = try XCTUnwrap(sent.first)
            XCTAssertEqual(request.method, "GET")
            XCTAssertEqual(request.url.absoluteString,
                           "https://chatgpt.com/backend-api/wham/usage/plan_limit_history?days=7")
            XCTAssertEqual(request.headers["Authorization"], "Bearer tok-history-\(appServer)")
            XCTAssertEqual(request.headers["ChatGPT-Account-Id"], SyntheticAccount.personal)
            XCTAssertTrue(request.headers["User-Agent"]?.hasPrefix("Kvotar/") == true)
            XCTAssertNil(request.headers["Cookie"])
            XCTAssertFalse(request.hasBody)
            for (name, value) in request.headers {
                for banned in ["refresh", "grant_type", refreshMarker] {
                    XCTAssertFalse((name + value).lowercased().contains(banned.lowercased()),
                                   "R3: header \(name) carries '\(banned)'")
                }
            }
            // Every other request went to the usage address only.
            for other in HistoryWireProtocol.requests where other.url != request.url {
                XCTAssertEqual(other.url, CodexWhamHTTPClient.usageURL)
            }
            XCTAssertEqual(try Data(contentsOf: authURL), before, "R2: auth.json changed")
        }
    }

    /// A 302 is never followed: no second request, and the outcome is a failure.
    func testARedirectIsNotFollowedAndCountsAsAFailure() async throws {
        try writeAuth(token: "tok-a")
        HistoryWireProtocol.handler = { request in
            if request.url?.host == "elsewhere.invalid" { return .respond(200, [:], Data("{}".utf8)) }
            if request.url?.path.hasSuffix("/plan_limit_history") == true {
                return .redirect(URL(string: "https://elsewhere.invalid/landing")!)
            }
            return .respond(200, [:], try! fixtureData("wham_personal"))
        }
        let adapter = try adapter(rpcAnswers: true, wham: client())
        let serial = try await provenReading(adapter)
        let fetch = await adapter.fetchWeeklyHistory(serial: serial)
        XCTAssertEqual(fetch.outcome, .failed(category: "redirect"))
        XCTAssertEqual(historyRequests.count, 1)
        XCTAssertTrue(HistoryWireProtocol.requests.filter { $0.url.host == "elsewhere.invalid" }.isEmpty,
                      "the redirect's destination is never asked")
    }

    // MARK: - Statuses

    /// 401 and 403 are a refusal, 404 "no report", 429 keeps `Retry-After` as sent (absent stays
    /// absent), a 5xx, another status and a bad body are failures.
    func testStatusesMapToOutcomes() {
        let url = CodexWhamHTTPClient.historyURL
        func outcome(_ status: Int, _ headers: [String: String] = [:],
                     _ body: String = "{\"periods\":[]}") -> CodexHistoryOutcome {
            CodexWhamHTTPClient.historyOutcome(
                HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                headerFields: headers)!,
                data: Data(body.utf8), readAt: Date(timeIntervalSince1970: 1_795_000_000))
        }
        XCTAssertEqual(outcome(401), .refused(status: 401))
        XCTAssertEqual(outcome(403), .refused(status: 403))
        XCTAssertEqual(outcome(404), .noReport)
        XCTAssertEqual(outcome(429, ["Retry-After": "30"]), .rateLimited(retryAfter: 30))
        XCTAssertEqual(outcome(429, ["Retry-After": "0"]), .rateLimited(retryAfter: 0))
        XCTAssertEqual(outcome(429), .rateLimited(retryAfter: nil))
        XCTAssertEqual(outcome(500), .failed(category: "server_error"))
        XCTAssertEqual(outcome(503), .failed(category: "server_error"))
        XCTAssertEqual(outcome(418), .failed(category: "http_status"))
        XCTAssertEqual(outcome(302), .failed(category: "redirect"))
        XCTAssertEqual(outcome(200, [:], "not json"), .failed(category: "bad_body"))
        XCTAssertEqual(outcome(200, [:], "[1,2]"), .failed(category: "bad_body"))
        XCTAssertEqual(outcome(200), .reply(CodexHistoryReply(periods: [], dropped: 0)))
    }

    // MARK: - The decode is lenient

    /// The fixture: a good period, a non-object, a period with no total and no groups (unix
    /// times with a fraction), and one with no id. Markers in the three ignored dimensions reach
    /// no decoded value.
    func testTheDecodeIsLenientAndReadsOnlyTheSurfaceGroup() throws {
        let readAt = Date(timeIntervalSince1970: 1_795_000_000)
        let reply = try CodexPlanLimitHistory.decode(try fixtureData("plan_limit_history_personal"),
                                                     readAt: readAt)
        XCTAssertEqual(reply.periods.map(\.periodId), ["period-synthetic-1", "period-synthetic-2"])
        XCTAssertEqual(reply.dropped, 2)
        let first = reply.periods[0]
        XCTAssertEqual(first.windowSeconds, 604_800)
        XCTAssertEqual(first.usedBasisPoints, 2_212.4)
        XCTAssertEqual(first.rows, [.init(key: "cli", basisPoints: 1_530.6),
                                    .init(key: "work_web", basisPoints: 681.8),
                                    .init(key: "desktop_app", basisPoints: 0)])
        XCTAssertTrue(first.hasSurfaceGroup)
        XCTAssertEqual(first.accountingComplete, true)
        XCTAssertEqual(first.approximate, true)
        XCTAssertEqual(first.coverageComplete, true)
        XCTAssertEqual(first.dataAsOf, ISO8601DateFormatter().date(from: "2026-11-12T00:00:00Z"))
        XCTAssertEqual(first.startsAt, ISO8601DateFormatter().date(from: "2026-11-04T09:00:00Z"))
        XCTAssertEqual(first.readAt, readAt)
        let second = reply.periods[1]
        XCTAssertNil(second.usedBasisPoints)
        XCTAssertFalse(second.hasSurfaceGroup)
        XCTAssertFalse(second.hasProductView)
        XCTAssertEqual(second.endsAt, Date(timeIntervalSince1970: 1_795_597_200.5))
        XCTAssertFalse("\(reply)".contains("MARKER"), "an ignored dimension reached a value")
    }

    /// Every field absent in turn: the period still decodes (only the id is needed), with that
    /// field unknown; a bad period beside a good one drops only itself.
    func testEveryFieldAbsentInTurn() throws {
        let full: [String: Any] = [
            "id": "p-1", "window_minutes": 10080, "plan_type": "plus",
            "starts_at": "2026-11-04T09:00:00.250Z", "ends_at": "2026-11-11T09:00:00Z",
            "accounting_complete": false, "used_basis_points": 12.5,
            "breakdowns": [["dimension": "surface", "rows": [["key": "exec", "basis_points": 12.5]]]],
        ]
        for field in full.keys {
            var period = full
            period.removeValue(forKey: field)
            let body = try JSONSerialization.data(withJSONObject: ["periods": [period, 7]])
            let reply = try CodexPlanLimitHistory.decode(body, readAt: Date())
            if field == "id" {
                XCTAssertTrue(reply.periods.isEmpty)
                XCTAssertEqual(reply.dropped, 2)
            } else {
                XCTAssertEqual(reply.periods.count, 1, field)
                XCTAssertEqual(reply.dropped, 1, field)
            }
        }
        let body = try JSONSerialization.data(withJSONObject: ["periods": [full]])
        let start = try XCTUnwrap(CodexPlanLimitHistory.decode(body, readAt: Date()).periods.first?.startsAt)
        XCTAssertEqual(start.timeIntervalSince1970.truncatingRemainder(dividingBy: 1), 0.25,
                       accuracy: 0.001, "ISO-8601 with a fraction")
        XCTAssertEqual(try CodexPlanLimitHistory.decode(Data("{}".utf8), readAt: Date()),
                       CodexHistoryReply(periods: [], dropped: 0))
    }

    // MARK: - The binding

    /// An identified reading whose sign-in file names no workspace is not bound: no request.
    func testNoWorkspaceInTheFileGivesNoBinding() async throws {
        try writeAuth(token: "tok-a", workspace: nil)
        HistoryWireProtocol.handler = { _ in .respond(200, [:], Data("{}".utf8)) }
        let adapter = try adapter(rpcAnswers: true, wham: client())
        let snapshot = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(snapshot.accountKey, SyntheticAccount.personalKey)
        let serial = await adapter.historyBindingSerial(for: SyntheticAccount.personalKey)
        XCTAssertNil(serial)
        let fetch = await adapter.fetchWeeklyHistory(serial: 1)
        XCTAssertEqual(fetch.outcome, .discarded(reason: "binding_changed"))
        XCTAssertTrue(historyRequests.isEmpty)
    }

    /// Sign-ins A and B in one workspace: the adapter's reads see A, the web client's own read
    /// sees B. No binding, so no request, and nothing could be saved under either.
    func testTheWebReadingIsBoundToTheTokenItSent() async throws {
        try writeAuth(token: "tok-b")
        let readB = CodexAuthFileReader(path: authURL).signInRead()
        try writeAuth(token: "tok-a")
        let auth = SplitReadAuth(adapterSees: CodexAuthFileReader(path: authURL).signInFile(),
                                 clientReads: readB)
        HistoryWireProtocol.handler = { _ in .respond(200, [:], try! fixtureData("wham_personal")) }
        let adapter = try adapter(rpcAnswers: false, wham: client(auth: auth), auth: auth)
        let snapshot = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(snapshot.accountKey, SyntheticAccount.personalKey, "the reading itself stands")
        let serial = await adapter.historyBindingSerial(for: SyntheticAccount.personalKey)
        XCTAssertNil(serial)
        XCTAssertTrue(historyRequests.isEmpty)
    }

    /// A second person signs in to the same workspace after the reading: the file changed, so
    /// nothing is sent.
    func testASecondSignInInTheSameWorkspaceGetsNoRequest() async throws {
        try writeAuth(token: "tok-a")
        HistoryWireProtocol.handler = { _ in .respond(200, [:], try! fixtureData("wham_personal")) }
        let adapter = try adapter(rpcAnswers: true, wham: client())
        let serial = try await provenReading(adapter)
        try writeAuth(token: "tok-second-person")
        let fetch = await adapter.fetchWeeklyHistory(serial: serial)
        XCTAssertEqual(fetch.outcome, .discarded(reason: "sign_in_changed"))
        XCTAssertTrue(historyRequests.isEmpty)
    }

    /// The file changes while the request runs: the reply is discarded.
    func testAFileChangedDuringTheRequestSavesNothing() async throws {
        try writeAuth(token: "tok-a")
        let gate = HistoryWireProtocol.pauseHistory()
        let adapter = try adapter(rpcAnswers: true, wham: client())
        let serial = try await provenReading(adapter)
        let pending = Task { await adapter.fetchWeeklyHistory(serial: serial) }
        try await gate.waitUntilArrived()
        try writeAuth(token: "tok-b")
        gate.release()
        let fetch = await pending.value
        XCTAssertEqual(fetch.outcome, .discarded(reason: "sign_in_changed"))
        XCTAssertEqual(historyRequests.count, 1)
    }

    // MARK: - A switch there and back, seen from the file itself

    /// Pause the GET, switch A → B → A, release: the bytes are A's again, so the reply arrives,
    /// but the identity check that runs at the accepting write fails. Run for a restore by
    /// rename and an in-place rewrite of A's bytes. Controls: an untouched file, a second read of
    /// it, and an unrelated new file in the Codex home folder (whose timestamps are not compared)
    /// all pass.
    func testASwitchThereAndBackFailsTheIdentityCheck() async throws {
        enum Change: CaseIterable { case rename, inPlace, otherFileInHome, untouched, readOnly }
        for change in Change.allCases {
            try? FileManager.default.removeItem(at: scratch)
            try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
            HistoryWireProtocol.reset()
            try writeAuth(token: "tok-a")
            let gate = HistoryWireProtocol.pauseHistory()
            let adapter = try adapter(rpcAnswers: true, wham: client())
            let serial = try await provenReading(adapter)
            let pending = Task { await adapter.fetchWeeklyHistory(serial: serial) }
            try await gate.waitUntilArrived()
            let aBytes = try Data(contentsOf: authURL)
            // Let at least one clock tick pass so a change is visible in the times.
            try await Task.sleep(nanoseconds: 20_000_000)
            switch change {
            case .rename:
                try writeAuth(token: "tok-b")
                try aBytes.write(to: authURL, options: .atomic)
            case .inPlace:
                let handle = try FileHandle(forWritingTo: authURL)
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: aBytes)
                try handle.close()
            case .otherFileInHome:
                try Data("{}".utf8).write(to: codexHome.appendingPathComponent("state.json"))
            case .untouched:
                break
            case .readOnly:
                _ = try Data(contentsOf: authURL)
                _ = CodexAuthFileReader(path: authURL).signInRead()
            }
            gate.release()
            let fetch = await pending.value
            guard case .reply = fetch.outcome else {
                XCTFail("\(change): the bytes are A's, so the reply arrives: \(fetch.outcome)")
                continue
            }
            switch change {
            case .untouched, .readOnly, .otherFileInHome:
                XCTAssertTrue(fetch.stillValid(), "\(change)")
            case .rename, .inPlace:
                XCTAssertFalse(fetch.stillValid(), "\(change)")
            }
            XCTAssertEqual(historyRequests.count, 1, "\(change)")
        }
    }

    /// A sign-in reached through a link, the file or the Codex home folder, gets no binding:
    /// the reading stands, and no history request can be made.
    func testALinkedSignInGetsNoBinding() async throws {
        enum Link: CaseIterable { case file, home }
        HistoryWireProtocol.handler = { _ in .respond(200, [:], try! fixtureData("wham_personal")) }
        for link in Link.allCases {
            try? FileManager.default.removeItem(at: scratch)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            HistoryWireProtocol.reset()
            HistoryWireProtocol.handler = { _ in .respond(200, [:], try! fixtureData("wham_personal")) }
            switch link {
            case .file:
                try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
                let target = scratch.appendingPathComponent("a.json")
                try writeAuth(token: "tok-a", to: target)
                try FileManager.default.createSymbolicLink(at: authURL, withDestinationURL: target)
            case .home:
                let real = scratch.appendingPathComponent("real-home", isDirectory: true)
                try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
                try writeAuth(token: "tok-a", to: real.appendingPathComponent("auth.json"))
                try FileManager.default.createSymbolicLink(at: codexHome, withDestinationURL: real)
            }
            XCTAssertNil(CodexAuthFileReader(path: authURL).signInRead().identity, "\(link)")
            let adapter = try adapter(rpcAnswers: true, wham: client())
            let snapshot = try await adapter.fetchQuotaSnapshot()
            XCTAssertEqual(snapshot.accountKey, SyntheticAccount.personalKey, "\(link)")
            let serial = await adapter.historyBindingSerial(for: SyntheticAccount.personalKey)
            XCTAssertNil(serial, "\(link)")
            XCTAssertTrue(historyRequests.isEmpty, "\(link)")
        }
    }

    /// Sign-out at write time: a missing file fails the identity check.
    func testASignOutFailsTheIdentityCheck() async throws {
        try writeAuth(token: "tok-a")
        HistoryWireProtocol.handler = { request in
            request.url?.path.hasSuffix("/plan_limit_history") == true
                ? .respond(404, [:], Data()) : .respond(200, [:], try! fixtureData("wham_personal"))
        }
        let adapter = try adapter(rpcAnswers: true, wham: client())
        let serial = try await provenReading(adapter)
        let fetch = await adapter.fetchWeeklyHistory(serial: serial)
        XCTAssertEqual(fetch.outcome, .noReport)
        try FileManager.default.removeItem(at: authURL)
        XCTAssertFalse(fetch.stillValid())
    }

    /// A new poll clears the binding; a failed poll leaves none.
    func testANewPollClearsTheBinding() async throws {
        try writeAuth(token: "tok-a")
        HistoryWireProtocol.handler = { _ in .respond(200, [:], try! fixtureData("wham_personal")) }
        let rpc = ScriptedCodexRPC([
            .success(try rpcReply("account_read_personal", "ratelimits_personal")),
            .failure(AccountAdapterError.httpStatus(503)),
        ])
        let wham = ScriptedWham([.failure(AccountAdapterError.httpStatus(500))])
        let adapter = CodexAccountAdapter(rpc: rpc, wham: wham, auth: CodexAuthFileReader(path: authURL),
                                          metadataReader: Self.isolatedMetadataReader)
        _ = try await adapter.fetchQuotaSnapshot()
        let bound = await adapter.historyBindingSerial(for: SyntheticAccount.personalKey)
        XCTAssertNotNil(bound)
        _ = try? await adapter.fetchQuotaSnapshot()
        let after = await adapter.historyBindingSerial(for: SyntheticAccount.personalKey)
        XCTAssertNil(after)
    }

    /// The adapter counts sign-in changes it sees between polls.
    func testSignInChangesAreCounted() async throws {
        try writeAuth(token: "tok-a")
        let adapter = try adapter(rpcAnswers: true, wham: ScriptedWham([.failure(AccountAdapterError.httpStatus(500))]))
        _ = try? await adapter.fetchQuotaSnapshot()
        var changes = await adapter.signInChanges()
        XCTAssertEqual(changes, 0)
        try writeAuth(token: "tok-rotated")
        _ = try? await adapter.fetchQuotaSnapshot()
        changes = await adapter.signInChanges()
        XCTAssertEqual(changes, 1)
    }

    // MARK: - Nothing reaches capture

    /// Built through `CodexAdapterComposition` with the real recording sink and capture on. An
    /// ordinary usage reply reaches capture first; then a history 200 and a 429, each carrying a
    /// marker (in an ignored dimension, and in the refusal body): no capture row, the marker in
    /// no table and in no log line.
    func testAHistoryReplyIsNeverCaptured() async throws {
        let marker = "CAPTURE-MARKER-5e1f"
        let dbPath = scratch.appendingPathComponent("kvotar.db").path
        let logBasename = "history-capture-\(UUID().uuidString.prefix(8))"
        Logger.useLogFile(basename: logBasename)
        DiagnosticsCapture.setEnabled(true)
        defer {
            DiagnosticsCapture.setEnabled(false)
            Logger.useLogFile(basename: ProductIdentity.logBasename)
            try? FileManager.default.removeItem(at: Logger.logFileURL(basename: logBasename))
        }
        let store = try SQLiteStore(path: dbPath)
        try writeAuth(token: "tok-a")
        let historyBody = try fixtureString("plan_limit_history_personal")
            .replacingOccurrences(of: "MARKER-THREAD-77c1", with: marker)
        let historyStatus = Counter()
        HistoryWireProtocol.handler = { request in
            if request.url?.path.hasSuffix("/plan_limit_history") == true {
                historyStatus.increment()
                return historyStatus.count == 1
                    ? .respond(200, [:], Data(historyBody.utf8))
                    : .respond(429, ["Retry-After": "30", "X-Synthetic": marker],
                               Data("{\"detail\":\"\(marker)\"}".utf8))
            }
            return .respond(200, [:], try! fixtureData("wham_personal"))
        }
        let web = CodexAdapterComposition.webClient(
            diagnostics: LiveDiagnosticsSink(store: store),
            usageFetcher: wireFetcher(redirects: true),
            historyFetcher: wireFetcher(redirects: false),
            tokenProvider: CodexAuthFileReader(path: authURL))
        let adapter = try adapter(rpcAnswers: false, wham: web)
        let serial = try await provenReading(adapter)
        try await waitUntil { (try? self.count(dbPath, "raw_payloads")) ?? 0 >= 1 }
        let before = try count(dbPath, "raw_payloads")

        let first = await adapter.fetchWeeklyHistory(serial: serial)
        guard case .reply = first.outcome else { return XCTFail("\(first.outcome)") }
        let second = await adapter.fetchWeeklyHistory(serial: serial)
        XCTAssertEqual(second.outcome, .rateLimited(retryAfter: 30))
        // Give a stray capture write time to land, then look.
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(try count(dbPath, "raw_payloads"), before, "a history reply was captured")
        XCTAssertEqual(try count(dbPath, "payload_shapes WHERE endpoint LIKE '%history%'"), 0)
        XCTAssertTrue(try cellsContaining(dbPath, marker).isEmpty)
        let sentinel = "history-capture-complete-\(UUID().uuidString)"
        Logger.info(sentinel, component: .codexAccountAdapter)
        let logURL = Logger.logFileURL(basename: logBasename)
        try await waitUntil {
            ((try? String(contentsOf: logURL, encoding: .utf8)) ?? "").contains(sentinel)
        }
        let log = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertFalse(log.contains(marker))
        XCTAssertTrue(log.contains("Codex history request finished"))
    }

    // MARK: - Helpers

    private func waitUntil(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(condition(), "timed out waiting")
    }

    private func rows(_ path: String, _ sql: String) throws -> [[String?]] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            throw NSError(domain: "sqlite", code: 1)
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var result: [[String?]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            result.append((0..<sqlite3_column_count(statement)).map { i in
                sqlite3_column_text(statement, i).map { String(cString: $0) }
            })
        }
        return result
    }

    private func count(_ path: String, _ table: String) throws -> Int {
        Int(try rows(path, "SELECT COUNT(*) FROM \(table)").first?[0] ?? "0") ?? 0
    }

    private func cellsContaining(_ path: String, _ needle: String) throws -> [String] {
        var hits: [String] = []
        for table in try rows(path, "SELECT name FROM sqlite_master WHERE type = 'table'")
            .compactMap({ $0[0] }) {
            for row in try rows(path, "SELECT * FROM \"\(table)\"")
            where row.contains(where: { $0?.contains(needle) == true }) {
                hits.append(table)
            }
        }
        return hits
    }
}

/// The adapter's own reads see one file; the web client's read sees another.
private struct SplitReadAuth: CodexTokenProvider {
    let adapterSees: CodexSignInFile
    let clientReads: CodexSignInRead

    func credential() throws -> CodexCredential? { clientReads.credential }
    func signInFile() -> CodexSignInFile { adapterSees }
    func signInRead() -> CodexSignInRead { clientReads }
}

/// Answers every request itself and records it. A history request can be held until released.
final class HistoryWireProtocol: URLProtocol, @unchecked Sendable {
    enum Reply {
        case respond(Int, [String: String], Data)
        case redirect(URL)
    }

    struct Request {
        let url: URL
        let method: String
        let headers: [String: String]
        let hasBody: Bool
    }

    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var arrived = false
        private let released = DispatchSemaphore(value: 0)
        func arrive() { lock.withLock { arrived = true } }
        var hasArrived: Bool { lock.withLock { arrived } }
        func release() { released.signal() }
        func wait() { released.wait() }
        func waitUntilArrived() async throws {
            for _ in 0..<200 where !hasArrived { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertTrue(hasArrived, "the request never arrived")
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var recorded: [Request] = []
    nonisolated(unsafe) private static var _handler: (@Sendable (URLRequest) -> Reply)?
    nonisolated(unsafe) private static var gate: Gate?

    static var requests: [Request] { lock.withLock { recorded } }
    static var handler: (@Sendable (URLRequest) -> Reply)? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    static func reset() {
        lock.withLock { recorded = []; _handler = nil; gate = nil }
    }

    /// Holds the next history request until the returned gate is released; it then answers 200
    /// with the fixture. Usage requests answer the personal reply.
    static func pauseHistory() -> Gate {
        let gate = Gate()
        lock.withLock { self.gate = gate }
        handler = { request in
            request.url?.path.hasSuffix("/plan_limit_history") == true
                ? .respond(200, [:], try! fixtureData("plan_limit_history_personal"))
                : .respond(200, [:], try! fixtureData("wham_personal"))
        }
        return gate
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = self.request
        let url = request.url!
        Self.lock.withLock {
            Self.recorded.append(Request(
                url: url, method: request.httpMethod ?? "GET",
                headers: request.allHTTPHeaderFields ?? [:],
                hasBody: request.httpBody != nil || request.httpBodyStream != nil))
        }
        let reply = Self.handler?(request) ?? .respond(500, [:], Data())
        let held = url.path.hasSuffix("/plan_limit_history") ? Self.lock.withLock { Self.gate } : nil
        DispatchQueue.global().async { [self] in
            if let held { held.arrive(); held.wait() }
            switch reply {
            case .respond(let status, let headers, let body):
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                               headerFields: headers)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body)
                client?.urlProtocolDidFinishLoading(self)
            case .redirect(let destination):
                let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                               headerFields: ["Location": destination.absoluteString])!
                client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: destination),
                                    redirectResponse: response)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data())
                client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    override func stopLoading() {}
}
