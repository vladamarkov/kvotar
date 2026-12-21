import XCTest
import KvotarCore
@testable import CodexAdapter

/// The saved resets a Codex reading carries (docs/spec/stops-and-plan-check.md, "Resets before
/// the deadline"): the app-server's count with what its list proves, the web reply's count alone,
/// and never one source's count with the other's detail. Every id, title and time is invented.
final class CodexSavedResetsTests: XCTestCase {

    private static let noGoals = CodexSQLiteMetadataReader(
        statePath: URL(fileURLWithPath: "/nonexistent/state_5.sqlite"),
        goalsPath: URL(fileURLWithPath: "/nonexistent/goals_1.sqlite"))

    private static let secretId = "reset-id-synthetic-7f3a"
    private static let secretTitle = "Synthetic title for a reset"
    private static let secretDescription = "Synthetic description for a reset"

    /// One listed reset, as the app-server's schema shapes it.
    private static func credit(status: String = "available", expiresAt: String = "1900100000")
        -> String {
        """
        {"id": "\(secretId)", "resetType": "codexRateLimit", "status": "\(status)",
         "grantedAt": 1899000000, "expiresAt": \(expiresAt),
         "title": "\(secretTitle)", "description": "\(secretDescription)"}
        """
    }

    /// The personal app-server reply with `rateLimitResetCredits` set to `body`.
    private func rpc(_ body: String) throws -> CodexRPCReply {
        try rpcReply("account_read_personal", "ratelimits_personal") { json in
            json.replacingOccurrences(
                of: "\"accountId\": \"00000000-0000-4000-8000-0000000000a1\"\n}",
                with: """
                "accountId": "00000000-0000-4000-8000-0000000000a1",
                "rateLimitResetCredits": \(body)
                }
                """)
        }
    }

    private func saved(_ body: String) throws -> SavedResets? {
        try rpc(body).rateLimits.rateLimitResetCredits?.savedResets
    }

    // MARK: The app-server's list

    func testAFullListIsCompleteWithItsEarliestExpiry() throws {
        let body = """
            {"availableCount": 2, "credits": [\(Self.credit(expiresAt: "1900200000")),
                                              \(Self.credit(expiresAt: "1900100000")),
                                              \(Self.credit(status: "redeemed", expiresAt: "1800000000"))]}
            """
        XCTAssertEqual(try saved(body), SavedResets(count: 2, complete: true, nextExpiry: 1_900_100_000),
                       "a reset already redeemed is not one of the available ones")
    }

    func testAnExplicitNullExpiryMeansNoneExpires() throws {
        let body = """
            {"availableCount": 1, "credits": [\(Self.credit(expiresAt: "null"))]}
            """
        XCTAssertEqual(try saved(body), SavedResets(count: 1, complete: true, nextExpiry: nil))
    }

    func testAShortListIsNotComplete() throws {
        let body = """
            {"availableCount": 3, "credits": [\(Self.credit()), \(Self.credit())]}
            """
        XCTAssertEqual(try saved(body), SavedResets(count: 3))
    }

    func testAMissingOrNullListIsNotComplete() throws {
        XCTAssertEqual(try saved(#"{"availableCount": 2}"#), SavedResets(count: 2))
        XCTAssertEqual(try saved(#"{"availableCount": 2, "credits": null}"#), SavedResets(count: 2))
        XCTAssertEqual(try saved(#"{"availableCount": 0, "credits": []}"#),
                       SavedResets(count: 0, complete: true),
                       "an empty list for none is complete")
    }

    func testAnOddListIsNotComplete() throws {
        let missingExpiry = #"{"id": "x", "status": "available"}"#
        XCTAssertEqual(try saved(#"{"availableCount": 1, "credits": [\#(missingExpiry)]}"#),
                       SavedResets(count: 1), "a missing expiry is not a null one")
        XCTAssertEqual(try saved(#"{"availableCount": 1, "credits": [\#(Self.credit(expiresAt: "\"soon\""))]}"#),
                       SavedResets(count: 1), "an expiry that is not a number")
        XCTAssertEqual(try saved(#"{"availableCount": 1, "credits": [7, \#(Self.credit())]}"#),
                       SavedResets(count: 1), "an entry that is not an object")
        XCTAssertEqual(try saved(#"{"availableCount": 1, "credits": [{"expiresAt": null}, \#(Self.credit())]}"#),
                       SavedResets(count: 1), "an entry without a status")
        XCTAssertEqual(try saved(#"{"availableCount": 1, "credits": "two"}"#), SavedResets(count: 1))
        XCTAssertNil(try saved(#"{"availableCount": "one", "credits": []}"#), "no count, nothing")
        XCTAssertNil(try saved(#"{"availableCount": -1, "credits": []}"#))
        XCTAssertNil(try saved(#""odd""#), "an odd object fails nothing else")
        XCTAssertNotNil(try rpc(#""odd""#).rateLimits.rateLimits.primary)
    }

    /// An odd entry makes the list prove nothing, also when it is not an available one: a status
    /// that cannot be classified, or an expiry no run can hold (a value in milliseconds).
    func testAnUnclassifiableStatusOrAnExpiryOutOfRangeLeavesTheCountAlone() throws {
        let millis = """
            {"availableCount": 2, "credits": [\(Self.credit(expiresAt: "1900100000")),
                                              \(Self.credit(expiresAt: "1900200000000"))]}
            """
        XCTAssertEqual(try saved(millis), SavedResets(count: 2))
        for status in ["", "unknown", "spent"] {
            let body = """
                {"availableCount": 1, "credits": [\(Self.credit()),
                                                  \(Self.credit(status: status))]}
                """
            XCTAssertEqual(try saved(body), SavedResets(count: 1), "status '\(status)'")
        }
        let known = """
            {"availableCount": 1, "credits": [\(Self.credit()),
                                              \(Self.credit(status: "redeeming", expiresAt: "null"))]}
            """
        XCTAssertEqual(try saved(known)?.complete, true, "a known reset that is not available")
    }

    /// The same two lists through the run writer: the run keeps the count and no expiry.
    func testTheRunKeepsTheCountAloneForAnOddList() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-saved-odd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try SQLiteStore(path: dir.appendingPathComponent("kvotar.db").path)
        let bodies = [
            """
            {"availableCount": 2, "credits": [\(Self.credit(expiresAt: "1900100000")),
                                              \(Self.credit(expiresAt: "1900200000000"))]}
            """,
            """
            {"availableCount": 1, "credits": [\(Self.credit()), \(Self.credit(status: ""))]}
            """,
        ]
        for (i, body) in bodies.enumerated() {
            let key = AccountKey(rawValue: "codex:odd-\(i)")
            let snapshot = QuotaSnapshot(
                tool: .codex, primaryUsedPct: 10, primaryResetsAt: nil, secondaryUsedPct: nil,
                secondaryResetsAt: nil, rateLimitReached: false, accountKey: key,
                provenance: ReadingProvenance(
                    savedResets: try rpc(body).rateLimits.rateLimitResetCredits?.savedResets))
            try await store.writePoll(snapshot: snapshot, now: Date(timeIntervalSince1970: 1_800_000_000))
            let run = try await store.readReadingRuns(tool: .codex, account: key).first
            XCTAssertEqual(run?.savedResetsFirst?.complete, false, "list \(i)")
            XCTAssertNil(run?.savedResetsFirst?.nextExpiry, "list \(i)")
        }
    }

    // MARK: Through the adapter

    private func adapter(_ rpc: CodexRPCPolling, _ wham: CodexWhamClient) -> CodexAccountAdapter {
        CodexAccountAdapter(
            rpc: rpc, wham: wham,
            auth: ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: SyntheticAccount.personal)),
            metadataReader: Self.noGoals)
    }

    private var fullList: String {
        """
        {"availableCount": 1, "credits": [\(Self.credit())]}
        """
    }

    /// The web reply with a count of `count`.
    private func web(count: Int) throws -> CodexWhamResult {
        try whamReply("wham_personal", sent: SyntheticAccount.personal) { json in
            json.replacingOccurrences(of: "\"available_count\": 0", with: "\"available_count\": \(count)")
        }
    }

    func testTheAppServerReadingKeepsItsDetailAndLeavesTheSnapshotCountEmpty() async throws {
        let snap = try await adapter(ScriptedCodexRPC(try rpc(fullList)),
                                     FakeWhamClient.failing(AccountAdapterError.reauthRequired))
            .fetchQuotaSnapshot()
        XCTAssertEqual(snap.source, .appServerRPC)
        XCTAssertEqual(snap.provenance.savedResets,
                       SavedResets(count: 1, complete: true, nextExpiry: 1_900_100_000))
        XCTAssertNil(snap.rateLimitResetCreditsCount, "poll_snapshots is as before on this path")
    }

    func testTheWebReadingKeepsItsCountAlone() async throws {
        let snap = try await adapter(FakeCodexRPC.failing(),
                                     FakeWhamClient(result: .success(try web(count: 4))))
            .fetchQuotaSnapshot()
        XCTAssertEqual(snap.source, .wham)
        XCTAssertEqual(snap.provenance.savedResets, SavedResets(count: 4))
    }

    /// App-server, then web: each reading carries its own source's value, never the other's detail.
    func testAppServerThenWeb() async throws {
        let rpc = ScriptedCodexRPC([.success(try rpc(fullList)),
                                    .failure(AccountAdapterError.httpStatus(503))])
        let codex = adapter(rpc, FakeWhamClient(result: .success(try web(count: 1))))
        let first = try await codex.fetchQuotaSnapshot()
        XCTAssertEqual(first.provenance.savedResets?.complete, true)
        let second = try await codex.fetchQuotaSnapshot()
        XCTAssertEqual(second.source, .wham)
        XCTAssertEqual(second.provenance.savedResets, SavedResets(count: 1),
                       "the web count is not joined with the app-server's detail")
    }

    func testWebThenAppServer() async throws {
        let rpc = ScriptedCodexRPC([.failure(AccountAdapterError.httpStatus(503)),
                                    .success(try rpc(fullList))])
        let codex = adapter(rpc, FakeWhamClient(result: .success(try web(count: 3))))
        let first = try await codex.fetchQuotaSnapshot()
        XCTAssertEqual(first.source, .wham)
        XCTAssertEqual(first.provenance.savedResets, SavedResets(count: 3))
        let second = try await codex.fetchQuotaSnapshot()
        XCTAssertEqual(second.source, .appServerRPC)
        XCTAssertEqual(second.provenance.savedResets,
                       SavedResets(count: 1, complete: true, nextExpiry: 1_900_100_000))
    }

    /// The monthly supplement: the app-server's value wins whole where it sent a count; without
    /// one, the web count alone.
    func testTheSupplementTakesOneSourceWhole() {
        let rpcSnapshot = QuotaSnapshot(
            tool: .codex, primaryUsedPct: nil, primaryResetsAt: nil, secondaryUsedPct: nil,
            secondaryResetsAt: nil, rateLimitReached: nil, source: .appServerRPC,
            provenance: ReadingProvenance(savedResets: SavedResets(count: 2, complete: true,
                                                                   nextExpiry: 1_900_000_000)))
        let usage = try! CodexWhamUsage.decode(from: Data("""
            {"plan_type": "business", "rate_limit": null,
             "rate_limit_reset_credits": {"available_count": 5}}
            """.utf8))
        let monthly = MonthlyLimit(limitAmount: 10, usedAmount: 1, remainingPercent: 90,
                                   resetsAt: Date(timeIntervalSince1970: 1_900_000_000))
        let merged = CodexAccountAdapter.mergeWhamSupplement(
            into: rpcSnapshot, usage: usage, headers: .empty, monthly: monthly, now: Date())
        XCTAssertEqual(merged.provenance.savedResets,
                       SavedResets(count: 2, complete: true, nextExpiry: 1_900_000_000))

        let countless = QuotaSnapshot(
            tool: .codex, primaryUsedPct: nil, primaryResetsAt: nil, secondaryUsedPct: nil,
            secondaryResetsAt: nil, rateLimitReached: nil, source: .appServerRPC)
        let fromWeb = CodexAccountAdapter.mergeWhamSupplement(
            into: countless, usage: usage, headers: .empty, monthly: monthly, now: Date())
        XCTAssertEqual(fromWeb.provenance.savedResets, SavedResets(count: 5))
    }

    /// The monthly supplement of an owner-proven web reply with no usable monthly limit: nothing
    /// else is merged, but its count is kept when the app-server sent none. Another owner's reply
    /// gives nothing.
    func testTheSupplementKeepsAProvenWebCountWithoutAMonthlyLimit() async throws {
        let owned: (String) -> String = { json in
            json.replacingOccurrences(
                of: "{", with: """
                {"userId": "user-fixture", "accountId": "acct-fixture",
                 "workspaceRouting": {"chatgptAccountId": "acct-fixture"},
                """, range: json.range(of: "{"))
        }
        let rpc = try rpcReply("account_read_healthy_enterprise",
                               "ratelimits_null_window_enterprise", edit: owned)
        XCTAssertNil(rpc.rateLimits.rateLimitResetCredits)
        func snapshot(_ edit: @escaping (String) -> String) async throws -> QuotaSnapshot {
            let wham = try whamReply("wham_monthly_limit_enterprise") { json in
                edit(json.replacingOccurrences(of: "\"limit\": \"5000\"", with: "\"limit\": \"junk\""))
            }
            return try await CodexAccountAdapter(
                rpc: ScriptedCodexRPC(rpc), wham: FakeWhamClient(result: .success(wham)),
                auth: ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: "acct-fixture")),
                metadataReader: Self.noGoals).fetchQuotaSnapshot()
        }
        let same = try await snapshot { $0 }
        XCTAssertNil(same.monthlyLimit, "nothing else was merged")
        XCTAssertEqual(same.provenance.savedResets, SavedResets(count: 0))
        XCTAssertNil(same.rateLimitResetCreditsCount, "the snapshot's own count is as before")

        let other = try await snapshot {
            $0.replacingOccurrences(of: "\"account_id\": \"acct-fixture\"",
                                    with: "\"account_id\": \"acct-other\"")
        }
        XCTAssertNil(other.provenance.savedResets)
    }

    // MARK: Nothing descriptive is kept

    func testNoIdTitleOrDescriptionIsKept() async throws {
        let reply = try rpc(fullList)
        let decoded = String(describing: reply.rateLimits.rateLimitResetCredits)
        let snap = try await adapter(ScriptedCodexRPC(reply),
                                     FakeWhamClient.failing(AccountAdapterError.reauthRequired))
            .fetchQuotaSnapshot()
        let kept = String(describing: snap)
        for secret in [Self.secretId, Self.secretTitle, Self.secretDescription] {
            XCTAssertFalse(decoded.contains(secret), "decoded: \(secret)")
            XCTAssertFalse(kept.contains(secret), "kept: \(secret)")
        }
    }
}
