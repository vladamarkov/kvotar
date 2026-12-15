import XCTest
import SQLite3
import KvotarCore
@testable import CodexAdapter

/// What a Codex reading came with besides its numbers (docs/spec/stops-and-plan-check.md): each
/// reply's plan, the signals behind the block flag, and the balance as sent. All fixtures are
/// synthetic.
final class CodexReadingProvenanceTests: XCTestCase {

    private static let noGoals = CodexSQLiteMetadataReader(
        statePath: URL(fileURLWithPath: "/nonexistent/state_5.sqlite"),
        goalsPath: URL(fileURLWithPath: "/nonexistent/goals_1.sqlite"))

    private func personal(_ rpc: CodexRPCPolling, _ wham: CodexWhamClient) -> CodexAccountAdapter {
        CodexAccountAdapter(
            rpc: rpc, wham: wham,
            auth: ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: SyntheticAccount.personal)),
            metadataReader: Self.noGoals)
    }

    private func words(_ snapshot: QuotaSnapshot) -> [String] {
        snapshot.provenance.plans.map { "\($0.source.rawValue)=\($0.word ?? "-")" }
    }

    // MARK: Plans

    func testBothCodexNamesAreKeptWhenTheTwoCallsDisagree() async throws {
        let reply = try rpcReply("account_read_personal", "ratelimits_personal") { json in
            json.replacingOccurrences(of: "\"planType\": \"prolite\",\n    \"rateLimitReachedType\"",
                                      with: "\"planType\": \"plus\",\n    \"rateLimitReachedType\"")
        }
        XCTAssertEqual(reply.account.account.planType, "prolite")
        XCTAssertEqual(reply.rateLimits.rateLimits.planType, "plus")
        let snap = try await personal(ScriptedCodexRPC(reply),
                                      FakeWhamClient.failing(AccountAdapterError.reauthRequired))
            .fetchQuotaSnapshot()
        XCTAssertEqual(snap.planType, "prolite", "the plan shown keeps its precedence")
        XCTAssertEqual(words(snap), ["codex_account=prolite", "codex_rate_limits=plus"])
    }

    func testAPlanFromTheCacheIsNotAPlanReading() async throws {
        let named = try rpcReply("account_read_personal", "ratelimits_personal")
        let unnamed = try rpcReply("account_read_personal", "ratelimits_personal") { json in
            json.replacingOccurrences(of: "\"planType\": \"prolite\",", with: "")
        }
        XCTAssertNil(unnamed.account.account.planType)
        XCTAssertNil(unnamed.rateLimits.rateLimits.planType)
        let rpc = ScriptedCodexRPC([.success(named), .success(unnamed)])
        let adapter = personal(rpc, FakeWhamClient.failing(AccountAdapterError.reauthRequired))
        let first = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(first.provenance.plans.count, 2)
        let second = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(second.planType, "prolite", "the cached plan is still shown")
        XCTAssertEqual(second.provenance.plans, [], "but no reply named it: no plan reading")
    }

    func testTheWebReplyIsOnePlanReading() async throws {
        let snap = try await personal(
            FakeCodexRPC.failing(),
            FakeWhamClient(result: .success(try whamReply("wham_personal",
                                                          sent: SyntheticAccount.personal))))
            .fetchQuotaSnapshot()
        XCTAssertEqual(words(snap), ["codex_web=prolite"])
    }

    /// The supplement's web plan is kept once its owner is proven, also with no usable monthly
    /// limit; another owner's reply adds nothing.
    func testAWebPlanFromTheSupplementNeedsTheSameOwnerButNoMonthlyLimit() async throws {
        let owned: (String) -> String = { json in
            json.replacingOccurrences(
                of: "{", with: """
                {"userId": "user-fixture", "accountId": "acct-fixture",
                 "workspaceRouting": {"chatgptAccountId": "acct-fixture"},
                """, range: json.range(of: "{"))
        }
        let rpc = try rpcReply("account_read_healthy_enterprise",
                               "ratelimits_null_window_enterprise", edit: owned)
        let noMonthly: (String) -> String = { json in
            json.replacingOccurrences(of: "\"plan_type\": \"business\"",
                                      with: "\"plan_type\": \"business_web\"")
                .replacingOccurrences(of: "\"limit\": \"5000\"", with: "\"limit\": \"junk\"")
        }
        func adapter(_ wham: CodexWhamResult) -> CodexAccountAdapter {
            CodexAccountAdapter(
                rpc: ScriptedCodexRPC(rpc), wham: FakeWhamClient(result: .success(wham)),
                auth: ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: "acct-fixture")),
                metadataReader: Self.noGoals)
        }

        let same = try await adapter(try whamReply("wham_monthly_limit_enterprise",
                                                   edit: noMonthly)).fetchQuotaSnapshot()
        XCTAssertNil(same.monthlyLimit, "nothing was merged")
        XCTAssertEqual(same.source, .appServerRPC)
        XCTAssertEqual(words(same).last, "codex_web=business_web")

        let merged = try await adapter(try whamReply("wham_monthly_limit_enterprise"))
            .fetchQuotaSnapshot()
        XCTAssertNotNil(merged.monthlyLimit)
        XCTAssertEqual(words(merged).filter { $0.hasPrefix("codex_web") }, ["codex_web=business"],
                       "merged once, not twice")

        let other = try await adapter(try whamReply("wham_monthly_limit_enterprise") { json in
            json.replacingOccurrences(of: "\"account_id\": \"acct-fixture\"",
                                      with: "\"account_id\": \"acct-other\"")
        }).fetchQuotaSnapshot()
        XCTAssertFalse(words(other).contains { $0.hasPrefix("codex_web") })
    }

    // MARK: When each answer came back

    /// Two replies either side of an hour boundary keep their own times: two plan words in two
    /// hours are not a disagreement within one.
    func testEachReplyIsDatedWhenItCameBack() async throws {
        let account = Date(timeIntervalSince1970: 1_800_003_599)          // 09:59:59
        let limits = Date(timeIntervalSince1970: 1_800_003_601)           // 10:00:01
        let rpc = ScriptedCodexRPC(try rpcReply("account_read_personal", "ratelimits_personal"))
        rpc.receivedAt = CodexRPCReceipt(account: account, rateLimits: limits)
        let snap = try await personal(rpc, FakeWhamClient.failing(AccountAdapterError.reauthRequired))
            .fetchQuotaSnapshot()
        XCTAssertEqual(snap.provenance.plans.map(\.readAt), [account, limits])
    }

    /// The web reply is dated when it came back, also through the supplement.
    func testTheWebReplyIsDatedWhenItCameBack() async throws {
        let at = Date(timeIntervalSince1970: 1_800_003_601)
        var web = try whamReply("wham_personal", sent: SyntheticAccount.personal)
        web.receivedAt = at
        let viaWeb = try await personal(FakeCodexRPC.failing(), FakeWhamClient(result: .success(web)))
            .fetchQuotaSnapshot()
        XCTAssertEqual(viaWeb.provenance.plans.map(\.readAt), [at])

        let owned: (String) -> String = { json in
            json.replacingOccurrences(
                of: "{", with: """
                {"userId": "user-fixture", "accountId": "acct-fixture",
                 "workspaceRouting": {"chatgptAccountId": "acct-fixture"},
                """, range: json.range(of: "{"))
        }
        var supplement = try whamReply("wham_monthly_limit_enterprise")
        supplement.receivedAt = at
        let merged = try await CodexAccountAdapter(
            rpc: ScriptedCodexRPC(try rpcReply("account_read_healthy_enterprise",
                                               "ratelimits_null_window_enterprise", edit: owned)),
            wham: FakeWhamClient(result: .success(supplement)),
            auth: ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: "acct-fixture")),
            metadataReader: Self.noGoals).fetchQuotaSnapshot()
        XCTAssertEqual(merged.provenance.plans.first { $0.source == .codexWeb }?.readAt, at)
    }

    // MARK: Signals

    func testTheProviderFlagIsASignalOnBothTransports() async throws {
        let web = try await personal(
            FakeCodexRPC.failing(),
            FakeWhamClient(result: .success(try whamReply("wham_blocked_plus_reached_type_object"))))
            .fetchQuotaSnapshot()
        XCTAssertEqual(web.rateLimitReached, true)
        XCTAssertEqual(web.provenance.reachedSignals, [.provider])

        let blocked = try rpcReply("account_read_personal", "ratelimits_personal") { json in
            json.replacingOccurrences(of: "\"rateLimitReachedType\": null",
                                      with: "\"rateLimitReachedType\": \"rate_limit_reached\"")
        }
        let rpc = try await personal(ScriptedCodexRPC(blocked),
                                     FakeWhamClient.failing(AccountAdapterError.reauthRequired))
            .fetchQuotaSnapshot()
        XCTAssertEqual(rpc.rateLimitReached, true)
        XCTAssertEqual(rpc.provenance.reachedSignals, [.provider])

        let clear = try await personal(
            ScriptedCodexRPC(try rpcReply("account_read_personal", "ratelimits_personal")),
            FakeWhamClient.failing(AccountAdapterError.reauthRequired)).fetchQuotaSnapshot()
        XCTAssertEqual(clear.provenance.reachedSignals, [])
    }

    /// The goal database adds its own signal beside the provider's, and the rebuild keeps the
    /// plans and the balance.
    func testTheGoalDatabaseAddsItsSignalAndKeepsTheRest() async throws {
        let goalsPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-goals-provenance-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: goalsPath) }
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(goalsPath.path, &db), SQLITE_OK)
        sqlite3_exec(db, """
            CREATE TABLE thread_goals (thread_id TEXT PRIMARY KEY, status TEXT);
            INSERT INTO thread_goals (thread_id, status) VALUES ('t1', 'usage_limited');
            """, nil, nil, nil)
        sqlite3_close(db)
        let reader = CodexSQLiteMetadataReader(
            statePath: URL(fileURLWithPath: "/nonexistent/state_5.sqlite"), goalsPath: goalsPath)

        let blocked = try rpcReply("account_read_personal", "ratelimits_personal") { json in
            json.replacingOccurrences(of: "\"rateLimitReachedType\": null",
                                      with: "\"rateLimitReachedType\": \"rate_limit_reached\"")
                .replacingOccurrences(of: "\"credits\": null", with: "\"credits\": {\"balance\": \"3\"}")
        }
        // No sign-in file: the reading is the unidentified account's, so any goal row counts.
        let both = try await CodexAccountAdapter(
            rpc: ScriptedCodexRPC(blocked), wham: FakeWhamClient.failing(AccountAdapterError.reauthRequired),
            metadataReader: reader).fetchQuotaSnapshot()
        XCTAssertEqual(both.provenance.reachedSignals, [.provider, .goalDatabase])
        XCTAssertEqual(words(both), ["codex_account=prolite", "codex_rate_limits=prolite"])
        XCTAssertEqual(both.provenance.balance, 3)

        let goalOnly = try await CodexAccountAdapter(
            rpc: ScriptedCodexRPC(try rpcReply("account_read_personal", "ratelimits_personal")),
            wham: FakeWhamClient.failing(AccountAdapterError.reauthRequired),
            metadataReader: reader).fetchQuotaSnapshot()
        XCTAssertEqual(goalOnly.rateLimitReached, true)
        XCTAssertEqual(goalOnly.provenance.reachedSignals, [.goalDatabase])
    }

    // MARK: Balance

    private func balanceJSON(_ value: String) -> (String) -> String {
        { json in json.replacingOccurrences(of: "\"credits\": null",
                                            with: "\"credits\": {\"balance\": \(value)}") }
    }

    /// The balance is kept as sent, a number or text that is one; nothing shown changes: the
    /// credit row (`creditsBalance`) and the low-allowance shape read what they read before.
    func testTheBalanceIsRecordedAsSentOnBothTransports() async throws {
        let cases: [(json: String, recorded: Double?, shown: Double?)] = [
            ("12.5", 12.5, 12.5),
            ("\"12.5\"", 12.5, nil),
            ("\"0\"", 0, nil),
            ("0", 0, 0),
            ("\"junk\"", nil, nil),
            ("\"nan\"", nil, nil),
            ("\"inf\"", nil, nil),
            ("null", nil, nil),
        ]
        for c in cases {
            let rpcSnap = try await personal(
                ScriptedCodexRPC(try rpcReply("account_read_personal", "ratelimits_personal",
                                              edit: balanceJSON(c.json))),
                FakeWhamClient.failing(AccountAdapterError.reauthRequired)).fetchQuotaSnapshot()
            XCTAssertEqual(rpcSnap.provenance.balance, c.recorded, "rpc \(c.json)")
            XCTAssertEqual(rpcSnap.creditsBalance, c.shown, "rpc row \(c.json)")

            let webSnap = try await personal(
                FakeCodexRPC.failing(),
                FakeWhamClient(result: .success(try whamReply("wham_personal",
                                                              edit: balanceJSON(c.json)))))
                .fetchQuotaSnapshot()
            XCTAssertEqual(webSnap.provenance.balance, c.recorded, "wham \(c.json)")
            XCTAssertEqual(webSnap.creditsBalance, c.shown, "wham row \(c.json)")
        }
    }

    func testAMergedWebBalanceWinsWhereItHasOne() async throws {
        let owned: (String) -> String = { json in
            json.replacingOccurrences(
                of: "{", with: """
                {"userId": "user-fixture", "accountId": "acct-fixture",
                 "workspaceRouting": {"chatgptAccountId": "acct-fixture"},
                """, range: json.range(of: "{"))
        }
        let rpc = try rpcReply("account_read_healthy_enterprise",
                               "ratelimits_null_window_enterprise", edit: owned)
        let wham = try whamReply("wham_monthly_limit_enterprise", edit: balanceJSON("\"7.25\""))
        let snap = try await CodexAccountAdapter(
            rpc: ScriptedCodexRPC(rpc), wham: FakeWhamClient(result: .success(wham)),
            auth: ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: "acct-fixture")),
            metadataReader: Self.noGoals).fetchQuotaSnapshot()
        XCTAssertEqual(snap.provenance.balance, 7.25)
        XCTAssertNil(snap.creditsBalance, "the credit row still reads numbers only")
    }

    /// A text balance leaves the low-allowance shape as it was: the shape reads
    /// `creditsBalance`, which stays nil for text.
    func testATextBalanceLeavesTheLowAllowanceShapeAlone() throws {
        let data = Data(#"{"balance": "5"}"#.utf8)
        let credits = try JSONDecoder().decode(CodexCredits.self, from: data)
        XCTAssertNil(credits.balance)
        XCTAssertEqual(credits.recordedBalance, 5)
        let shape = QuotaSnapshot(tool: .codex, primaryUsedPct: 10, primaryResetsAt: Date(),
                                  primaryWindowSeconds: 30 * 86_400, secondaryUsedPct: nil,
                                  secondaryResetsAt: nil, rateLimitReached: false,
                                  extraUsage: .disabled, creditsBalance: credits.balance,
                                  provenance: ReadingProvenance(balance: credits.recordedBalance))
        XCTAssertTrue(shape.isLowAllowanceShape)
    }
}
