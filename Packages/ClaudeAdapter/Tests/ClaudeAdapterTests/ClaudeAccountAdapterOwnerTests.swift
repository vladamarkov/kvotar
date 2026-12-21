import XCTest
import SQLite3
import KvotarCore
@testable import ClaudeAdapter

private let accountA = "aaaaaaaa-1111-4111-8111-111111111111"
private let accountB = "bbbbbbbb-2222-4222-8222-222222222222"
private let orgOne = "cccccccc-3333-4333-8333-333333333333"
private let orgTwo = "dddddddd-4444-4444-8444-444444444444"

/// Answers the usage call with a fixed reading and the profile call per token: each token names
/// its own login and organisation, so one fetcher can play several accounts. Records every call.
private final class AccountsFetcher: HTTPFetcher, @unchecked Sendable {
    struct Profile { var account: String?; var organization: String?; var email: String? }
    private let lock = NSLock()
    private var profiles: [String: Profile] = [:]
    private var profileStatus: [String: Int] = [:]
    private var profileBody: [String: Data] = [:]
    private var profileHeaders: [String: [String: String]] = [:]
    private var usageBody: [String: Data] = [:]
    /// The prepaid call fails as the network would, with the failing URL (which holds the raw
    /// organisation id) in the error.
    var prepaidFailsWithURL = false
    func setUsageBody(_ token: String, _ body: Data?) {
        lock.withLock { usageBody[token] = body }
    }
    /// The prepaid wallet answer per token; a token with none set gets a 503.
    private var prepaidBody: [String: Data] = [:]
    func setPrepaid(_ token: String, cents: Int) {
        lock.withLock { prepaidBody[token] = Data(#"{"amount":\#(cents),"currency":"USD"}"#.utf8) }
    }
    private var unreachable: Set<String> = []
    private var calls: [(path: String, token: String)] = []

    func setProfile(_ token: String, account: String?, organization: String?, email: String?) {
        lock.withLock { profiles[token] = Profile(account: account, organization: organization,
                                                  email: email) }
    }
    func setProfileStatus(_ token: String, _ status: Int?) {
        lock.withLock { profileStatus[token] = status }
    }
    func setProfileHeaders(_ token: String, _ headers: [String: String]?) {
        lock.withLock { profileHeaders[token] = headers }
    }
    func setProfileBody(_ token: String, _ body: Data?) {
        lock.withLock { profileBody[token] = body }
    }
    func setProfileUnreachable(_ token: String, _ value: Bool) {
        lock.withLock { if value { unreachable.insert(token) } else { unreachable.remove(token) } }
    }
    func profileCalls(_ token: String? = nil) -> Int {
        lock.withLock {
            calls.filter { $0.path.hasSuffix("profile") && (token == nil || $0.token == token) }.count
        }
    }
    func prepaidCalls() -> Int { lock.withLock { calls.filter { $0.path.hasSuffix("credits") }.count } }
    func usageCalls() -> Int { lock.withLock { calls.filter { $0.path.hasSuffix("usage") }.count } }

    func get(_ url: URL, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
        let token = (headers["Authorization"] ?? "").replacingOccurrences(of: "Bearer ", with: "")
        if url.path.hasSuffix("credits"), lock.withLock({ prepaidFailsWithURL }) {
            lock.withLock { calls.append((url.path, token)) }
            throw URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: url,
                                                 NSURLErrorFailingURLStringErrorKey: url.absoluteString])
        }
        let headerFields = lock.withLock { profileHeaders[token] }
        let answer: (Data, Int)? = lock.withLock {
            calls.append((url.path, token))
            if url.path.hasSuffix("credits") {
                return prepaidBody[token].map { ($0, 200) } ?? (Data("{}".utf8), 503)
            }
            guard url.path.hasSuffix("profile") else {
                if let body = usageBody[token] { return (body, 200) }
                return (Data(#"{"five_hour":{"utilization":12,"resets_at":"2027-01-15T12:00:00Z"},"seven_day":{"utilization":23,"resets_at":"2027-01-20T12:00:00Z"}}"#.utf8), 200)
            }
            if unreachable.contains(token) { return nil }
            if let status = profileStatus[token] { return (Data("{}".utf8), status) }
            if let body = profileBody[token] { return (body, 200) }
            guard let profile = profiles[token] else { return (Data("{}".utf8), 403) }
            var account: [String: Any] = ["has_claude_max": true]
            account["email"] = profile.email
            account["uuid"] = profile.account
            var body: [String: Any] = ["account": account]
            if let organization = profile.organization { body["organization"] = ["uuid": organization] }
            return (try! JSONSerialization.data(withJSONObject: body), 200)
        }
        guard let answer else { throw URLError(.notConnectedToInternet) }
        return (answer.0, HTTPURLResponse(url: url, statusCode: answer.1, httpVersion: nil,
                                          headerFields: url.path.hasSuffix("profile")
                                              ? headerFields : nil)!)
    }
}

/// A token provider whose token can be changed between polls (a sign-in, a switch, a rotation).
private final class SwitchableToken: ClaudeTokenProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String
    private var expiresAt: Double?
    init(_ token: String) { self.token = token }
    func set(_ value: String) { lock.withLock { token = value } }
    func setExpiry(_ value: Double?) { lock.withLock { expiresAt = value } }
    func credential() throws -> ClaudeCredential? {
        lock.withLock { ClaudeCredential(accessToken: token, expiresAt: expiresAt) }
    }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
}

/// Every Claude reading carries the account its token belongs to, read from the profile the
/// adapter already reads once per token (decision record 0006).
final class ClaudeAccountAdapterOwnerTests: XCTestCase {

    private func make(_ token: String = "tok-a", configURL: URL = isolatedConfigURL())
        -> (ClaudeAccountAdapter, AccountsFetcher, SwitchableToken, Clock) {
        let fetcher = AccountsFetcher()
        fetcher.setProfile("tok-a", account: accountA, organization: orgOne, email: "a@example.com")
        fetcher.setProfile("tok-a2", account: accountA, organization: orgOne, email: "a@example.com")
        fetcher.setProfile("tok-b", account: accountB, organization: orgOne, email: "b@example.com")
        fetcher.setProfile("tok-a-two", account: accountA, organization: orgTwo,
                           email: "a@example.com")
        let provider = SwitchableToken(token)
        let clock = Clock()
        let adapter = ClaudeAccountAdapter(
            tokenProvider: provider, fetcher: fetcher,
            localConfigURL: configURL,
            now: { clock.now })
        return (adapter, fetcher, provider, clock)
    }

    private func key(_ account: String, _ organization: String) -> AccountKey {
        .identified(tool: .claude, userId: account, workspaceId: organization)
    }

    private func assertOwnerNotEstablished(_ adapter: ClaudeAccountAdapter,
                                           file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await adapter.fetchQuotaSnapshot()
            XCTFail("expected owner not established", file: file, line: line)
        } catch let error as AccountAdapterError {
            XCTAssertTrue(error.isOwnerNotEstablished, "\(error)", file: file, line: line)
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
        }
    }

    func testOwnerComesFromTheProfile() async throws {
        let (adapter, _, _, _) = make()
        let snapshot = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(snapshot.accountKey, key(accountA, orgOne))
        XCTAssertEqual(snapshot.email, "a@example.com")
        XCTAssertEqual(snapshot.planType, "max")
    }

    func testKeyIsTheSameWhateverTheCaseOfTheIds() {
        XCTAssertEqual(
            ClaudeAccountAdapter.accountKey(accountUuid: accountA.uppercased(),
                                            organizationUuid: orgOne.uppercased()),
            key(accountA, orgOne))
        XCTAssertNil(ClaudeAccountAdapter.accountKey(accountUuid: accountA, organizationUuid: " "))
        XCTAssertNil(ClaudeAccountAdapter.accountKey(accountUuid: nil, organizationUuid: orgOne))
        XCTAssertNil(ClaudeAccountAdapter.accountKey(accountUuid: "user-1", organizationUuid: orgOne))
    }

    func testOneLoginInTwoOrganisationsGivesTwoKeys() async throws {
        let (adapter, _, provider, _) = make()
        let first = try await adapter.fetchQuotaSnapshot()
        provider.set("tok-a-two")
        let second = try await adapter.fetchQuotaSnapshot()
        XCTAssertNotEqual(first.accountKey, second.accountKey)
        XCTAssertEqual(second.accountKey, key(accountA, orgTwo))
    }

    func testSameTokenKeepsItsOwnerWithNoCall() async throws {
        let (adapter, fetcher, _, clock) = make()
        _ = try await adapter.fetchQuotaSnapshot()
        clock.advance(60)
        let second = try await adapter.fetchQuotaSnapshot()
        // A cold poll on the same token keeps the owner too: nothing to read again.
        clock.advance(3_600)
        let cold = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(second.accountKey, key(accountA, orgOne))
        XCTAssertEqual(cold.accountKey, key(accountA, orgOne))
        XCTAssertEqual(fetcher.profileCalls(), 1, "the profile is read once per token")
        XCTAssertEqual(fetcher.usageCalls(), 3)
    }

    func testNewTokenOnAColdPollWaitsForTheNextPoll() async throws {
        let (adapter, fetcher, provider, clock) = make()
        _ = try await adapter.fetchQuotaSnapshot()
        clock.advance(3_600)
        provider.set("tok-b")
        await assertOwnerNotEstablished(adapter)
        XCTAssertEqual(fetcher.profileCalls("tok-b"), 0, "a cold poll defers the profile")
        let health = await adapter.health
        XCTAssertEqual(health, .unknown)
        // The next poll is warm (the usage answer advanced the clock anchor) and reads it.
        clock.advance(60)
        let next = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(next.accountKey, key(accountB, orgOne))
        XCTAssertEqual(next.email, "b@example.com")
        XCTAssertEqual(fetcher.profileCalls("tok-b"), 1)
    }

    func testUnreachableProfileWaitsAndIsAskedAgain() async throws {
        let (adapter, fetcher, _, clock) = make()
        fetcher.setProfileUnreachable("tok-a", true)
        await assertOwnerNotEstablished(adapter)
        clock.advance(60)
        fetcher.setProfileUnreachable("tok-a", false)
        let next = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(next.accountKey, key(accountA, orgOne))
        XCTAssertEqual(fetcher.profileCalls("tok-a"), 2)
    }

    /// Only 401 and 403 are a refusal. Any other answer that is not a usable profile leaves the
    /// owner unproven: no reading is returned, so none can be stored or compared, and the same
    /// token recovers on the next warm poll with no switch in between.
    func testAnswerThatIsNotAUsableProfileWaitsAndTheSameTokenRecovers() async throws {
        let garbage = Data("not json".utf8)
        let noIds = Data(#"{"account":{"email":"a@example.com"}}"#.utf8)
        let notUuids = Data(#"{"account":{"uuid":"user-1"},"organization":{"uuid":"org-1"}}"#.utf8)
        let cases: [(String, (AccountsFetcher) -> Void)] = [
            ("404", { $0.setProfileStatus("tok-a", 404) }),
            ("400", { $0.setProfileStatus("tok-a", 400) }),
            ("408", { $0.setProfileStatus("tok-a", 408) }),
            ("500", { $0.setProfileStatus("tok-a", 500) }),
            ("503", { $0.setProfileStatus("tok-a", 503) }),
            ("garbage", { $0.setProfileBody("tok-a", garbage) }),
            ("no ids", { $0.setProfileBody("tok-a", noIds) }),
            ("not uuids", { $0.setProfileBody("tok-a", notUuids) }),
        ]
        for (name, breakIt) in cases {
            let (adapter, fetcher, _, clock) = make()
            breakIt(fetcher)
            await assertOwnerNotEstablished(adapter)
            clock.advance(60)
            fetcher.setProfileStatus("tok-a", nil)
            fetcher.setProfileBody("tok-a", nil)
            let next = try await adapter.fetchQuotaSnapshot()
            XCTAssertEqual(next.accountKey, key(accountA, orgOne), name)
            XCTAssertEqual(fetcher.profileCalls("tok-a"), 2, name)
        }
    }

    /// A profile 429 is a rate limit with the endpoint's own wait, recorded as the profile's:
    /// the poll does not ask again before it.
    func testProfile429CarriesItsRetryAfterAndEndpoint() async throws {
        let (adapter, fetcher, _, clock) = make()
        fetcher.setProfileStatus("tok-a", 429)
        fetcher.setProfileHeaders("tok-a", ["Retry-After": "600"])
        do {
            _ = try await adapter.fetchQuotaSnapshot()
            XCTFail("expected a rate limit")
        } catch AccountAdapterError.rateLimited(let retryAfter, let details) {
            XCTAssertEqual(retryAfter, 600)
            XCTAssertEqual(details?.endpoint, .claudeProfile)
        }
        let health = await adapter.health
        XCTAssertEqual(health, .rateLimited(retryAfter: 600))
        // After the wait the same token's profile is asked again and proves the owner.
        clock.advance(60)
        fetcher.setProfileStatus("tok-a", nil)
        fetcher.setProfileHeaders("tok-a", nil)
        let next = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(next.accountKey, key(accountA, orgOne))
    }

    /// A profile 429 with no `Retry-After` is handled like `Retry-After: 0`: the plain retry,
    /// no stated wait for a hold to be made of (polling, Decided 1).
    func testProfile429WithNoHeaderIsThePlainRetry() async throws {
        let (adapter, fetcher, _, _) = make()
        fetcher.setProfileStatus("tok-a", 429)
        do {
            _ = try await adapter.fetchQuotaSnapshot()
            XCTFail("expected a rate limit")
        } catch AccountAdapterError.rateLimited(let retryAfter, let details) {
            XCTAssertEqual(retryAfter, 0)
            XCTAssertEqual(details?.endpoint, .claudeProfile)
            XCTAssertEqual(details?.category, "unknown")
        }
    }

    /// A profile countdown landing at the token's expiry is the token, not a wait the endpoint
    /// asked for: credential expired, as for usage (decision record 0003).
    func testProfile429NearTokenExpiryIsCredentialShaped() async throws {
        let (adapter, fetcher, provider, clock) = make()
        provider.setExpiry((clock.now.timeIntervalSince1970 + 30) * 1000)
        fetcher.setProfileStatus("tok-a", 429)
        fetcher.setProfileHeaders("tok-a", ["Retry-After": "3000"])
        do {
            _ = try await adapter.fetchQuotaSnapshot()
            XCTFail("expected credential expired")
        } catch AccountAdapterError.credentialExpired(let details) {
            XCTAssertEqual(details?.endpoint, .claudeProfile)
        }
        let health = await adapter.health
        XCTAssertEqual(health, .credentialExpired)
    }

    func testRefusedProfileIsTheUnidentifiedModeAndIsNotAskedAgain() async throws {
        for status in [401, 403] {
            let (adapter, fetcher, _, clock) = make()
            fetcher.setProfileStatus("tok-a", status)
            let first = try await adapter.fetchQuotaSnapshot()
            clock.advance(60)
            let second = try await adapter.fetchQuotaSnapshot()
            XCTAssertEqual(first.accountKey, .unidentified)
            XCTAssertEqual(second.accountKey, .unidentified)
            XCTAssertEqual(fetcher.profileCalls(), 1)
        }
    }

    func testProfileWithNoOrganisationIsNotProven() async throws {
        let (adapter, fetcher, _, _) = make()
        fetcher.setProfile("tok-a", account: accountA, organization: nil, email: "a@example.com")
        await assertOwnerNotEstablished(adapter)
    }

    /// Claude Code rotates its token often. A rotation on one account keeps the key, so the
    /// coordinator sees no switch; the per-token resets stay as they were.
    func testTokenRotationOnOneAccountKeepsTheKey() async throws {
        let (adapter, fetcher, provider, clock) = make()
        let before = try await adapter.fetchQuotaSnapshot()
        clock.advance(60)
        provider.set("tok-a2")
        let after = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(before.accountKey, after.accountKey)
        XCTAssertEqual(after.email, "a@example.com")
        XCTAssertEqual(after.primaryResetsAt, before.primaryResetsAt)
        XCTAssertEqual(fetcher.profileCalls("tok-a2"), 1)
    }

    func testAToBToAEachReadingNamesItsOwnAccount() async throws {
        let (adapter, _, provider, clock) = make()
        var owners: [AccountKey?] = []
        var emails: [String?] = []
        for token in ["tok-a", "tok-b", "tok-a"] {
            provider.set(token)
            let snapshot = try await adapter.fetchQuotaSnapshot()
            owners.append(snapshot.accountKey)
            emails.append(snapshot.email)
            clock.advance(60)
        }
        XCTAssertEqual(owners, [key(accountA, orgOne), key(accountB, orgOne), key(accountA, orgOne)])
        XCTAssertEqual(emails, ["a@example.com", "b@example.com", "a@example.com"])
    }

    /// A refused profile after a named account must not carry that account's name.
    func testRefusedProfileAfterANamedAccountBorrowsNoName() async throws {
        let (adapter, fetcher, provider, clock) = make()
        _ = try await adapter.fetchQuotaSnapshot()
        clock.advance(60)
        fetcher.setProfileStatus("tok-c", 403)
        provider.set("tok-c")
        let snapshot = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(snapshot.accountKey, .unidentified)
        XCTAssertNil(snapshot.email)
        XCTAssertNil(snapshot.planType)
    }

    /// A reading whose owner is not proven touches nothing kept per account: B's active credits,
    /// seen while B's profile failed, never stand in for A's switched-off credits in the same
    /// window.
    func testUnprovenReadingLeavesTheCreditsCacheAlone() async throws {
        func usage(enabled: Bool, credits: String) -> Data {
            Data("""
            {"five_hour":{"utilization":40,"resets_at":"2027-01-15T12:00:00Z"},
             "seven_day":{"utilization":23,"resets_at":"2027-01-20T12:00:00Z"},
             "extra_usage":{"is_enabled":\(enabled),"monthly_limit":5000,
                            "used_credits":\(credits),"utilization":null}}
            """.utf8)
        }
        let (adapter, fetcher, provider, clock) = make()
        fetcher.setUsageBody("tok-a", usage(enabled: false, credits: "null"))
        let first = try await adapter.fetchQuotaSnapshot()
        XCTAssertNil(first.extraUsage?.usedCredits)
        clock.advance(60)
        fetcher.setUsageBody("tok-b", usage(enabled: true, credits: "12.5"))
        fetcher.setProfileUnreachable("tok-b", true)
        provider.set("tok-b")
        await assertOwnerNotEstablished(adapter)
        clock.advance(3_600)
        provider.set("tok-a")
        let back = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(back.accountKey, key(accountA, orgOne))
        XCTAssertNil(back.extraUsage?.usedCredits, "B's amount is not shown under A")
        XCTAssertEqual(back.extraUsage?.usedCreditsIsCached, false)
    }

    /// The prepaid wallet is the owner's own: B's reading never shows A's balance, also when
    /// B's own wallet cannot be read, and A's comes back as A's after the return.
    func testPrepaidWalletIsTheOwnersOwn() async throws {
        let (adapter, fetcher, provider, clock) = make()
        fetcher.setPrepaid("tok-a", cents: 4_200)
        let first = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(first.prepaid?.amountCents, 4_200)

        clock.advance(60)
        provider.set("tok-b")
        let underB = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(underB.accountKey, key(accountB, orgOne))
        XCTAssertNil(underB.prepaid, "A's wallet is not shown under B")

        clock.advance(60)
        provider.set("tok-a")
        let back = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(back.accountKey, key(accountA, orgOne))
        XCTAssertEqual(back.prepaid?.amountCents, 4_200)
    }

    /// A cold poll under another token clears A's wallet without reading a profile; on the
    /// return to A's same token the profile is read again and A's wallet comes back.
    func testWalletComesBackAfterAColdPollUnderAnotherToken() async throws {
        let (adapter, fetcher, provider, clock) = make()
        fetcher.setPrepaid("tok-a", cents: 4_200)
        let first = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(first.prepaid?.amountCents, 4_200)

        clock.advance(ClaudeAccountAdapter.coldPollThreshold + 60)
        provider.set("tok-b")
        do {
            _ = try await adapter.fetchQuotaSnapshot()
            XCTFail("a cold poll under an unproven token has no owner")
        } catch AccountAdapterError.ownerNotEstablished {}

        clock.advance(60)
        provider.set("tok-a")
        let back = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(back.accountKey, key(accountA, orgOne))
        XCTAssertEqual(back.prepaid?.amountCents, 4_200)
    }

    /// Usage credits seen for A in a window are not shown for B in the same window: B's
    /// switched-off meter shows no cached amount of A's.
    func testCachedCreditsAreTheOwnersOwn() async throws {
        func usage(enabled: Bool, credits: String) -> Data {
            Data("""
            {"five_hour":{"utilization":40,"resets_at":"2027-01-15T12:00:00Z"},
             "seven_day":{"utilization":23,"resets_at":"2027-01-20T12:00:00Z"},
             "extra_usage":{"is_enabled":\(enabled),"monthly_limit":5000,
                            "used_credits":\(credits),"utilization":null}}
            """.utf8)
        }
        let (adapter, fetcher, provider, clock) = make()
        fetcher.setUsageBody("tok-a", usage(enabled: true, credits: "12.5"))
        let first = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(first.extraUsage?.usedCredits, Decimal(string: "12.5"))

        clock.advance(60)
        fetcher.setUsageBody("tok-b", usage(enabled: false, credits: "null"))
        provider.set("tok-b")
        let underB = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(underB.accountKey, key(accountB, orgOne))
        XCTAssertNil(underB.extraUsage?.usedCredits, "A's amount is not shown under B")
        XCTAssertEqual(underB.extraUsage?.usedCreditsIsCached, false)
    }

    /// A synthetic `~/.claude.json` that names B.
    private func configNamingB() throws -> URL {
        let url = isolatedConfigURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("""
            {"oauthAccount":{"emailAddress":"b-config@example.com",
             "accountUuid":"\(accountB)","organizationUuid":"\(orgOne)"}}
            """.utf8).write(to: url)
        return url
    }

    /// The name travels with the owner it was read for. B's token whose profile failed leaves
    /// nothing behind, so a cold return to A shows A's own email, not the file's B email; and a
    /// profile of A with no email does not take the file's email, which names B.
    func testNameTravelsWithItsOwner() async throws {
        let (adapter, fetcher, provider, clock) = make(configURL: try configNamingB())
        _ = try await adapter.fetchQuotaSnapshot()
        clock.advance(60)
        fetcher.setProfileUnreachable("tok-b", true)
        provider.set("tok-b")
        await assertOwnerNotEstablished(adapter)
        clock.advance(3_600)
        provider.set("tok-a")
        let back = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(back.accountKey, key(accountA, orgOne))
        XCTAssertEqual(back.email, "a@example.com")

        let (noEmail, other, _, _) = make(configURL: try configNamingB())
        other.setProfile("tok-a", account: accountA, organization: orgOne, email: nil)
        let snapshot = try await noEmail.fetchQuotaSnapshot()
        XCTAssertEqual(snapshot.accountKey, key(accountA, orgOne))
        XCTAssertNil(snapshot.email)

        let (bOwn, bFetcher, _, _) = make("tok-b", configURL: try configNamingB())
        bFetcher.setProfile("tok-b", account: accountB, organization: orgOne, email: nil)
        let bSnapshot = try await bOwn.fetchQuotaSnapshot()
        XCTAssertEqual(bSnapshot.email, "b-config@example.com", "the file names B itself")
    }

    /// The raw ids exist only inside the adapter call: not in the log (debug on), not in any
    /// table a reading is written to.
    func testNoRawIdInTheLogOrAnyTable() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-claude-owner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let logBasename = "claude-owner-\(UUID().uuidString.prefix(8))"
        Logger.useLogFile(basename: logBasename)
        Logger.setDebugModeEnabled(true)
        defer {
            Logger.setDebugModeEnabled(false)
            Logger.useLogFile(basename: ProductIdentity.logBasename)
            try? FileManager.default.removeItem(at: Logger.logFileURL(basename: logBasename))
            try? FileManager.default.removeItem(at: root)
        }
        let dbPath = root.appendingPathComponent("kvotar.db").path
        let store = try SQLiteStore(path: dbPath)
        let (adapter, fetcher, provider, clock) = make()
        fetcher.prepaidFailsWithURL = true
        for token in ["tok-a", "tok-b", "tok-a"] {
            provider.set(token)
            let snapshot = try await adapter.fetchQuotaSnapshot()
            try await store.writePoll(snapshot: snapshot, now: clock.now)
            clock.advance(60)
        }
        let logURL = Logger.logFileURL(basename: logBasename)
        let sentinel = "owner-probe-\(UUID().uuidString)"
        Logger.info(sentinel, component: .claudeAccountAdapter)
        for _ in 0..<100 where !(((try? String(contentsOf: logURL, encoding: .utf8)) ?? "")
            .contains(sentinel)) {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let log = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertTrue(log.contains(sentinel))
        XCTAssertGreaterThan(fetcher.prepaidCalls(), 0, "the failing prepaid call was made")
        XCTAssertTrue(log.contains("Claude prepaid fetch failed"))
        let cells = try allCells(dbPath)
        XCTAssertTrue(cells.contains(key(accountA, orgOne).rawValue), "the digest is stored")
        for id in [accountA, accountB, orgOne] {
            for spelling in [id, id.uppercased()] {
                XCTAssertFalse(log.contains(spelling), "raw id in the log")
                XCTAssertFalse(cells.contains(spelling), "raw id in a table")
            }
        }
    }

    /// Every cell of every table, joined.
    private func allCells(_ path: String) throws -> String {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            throw NSError(domain: "sqlite", code: 1)
        }
        defer { sqlite3_close(db) }
        func rows(_ sql: String) -> [[String?]] {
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
        var out: [String] = []
        for table in rows("SELECT name FROM sqlite_master WHERE type = 'table'").compactMap({ $0[0] }) {
            for row in rows("SELECT * FROM \"\(table)\"") { out.append(contentsOf: row.compactMap { $0 }) }
        }
        return out.joined(separator: "\n")
    }
}

/// The Claude desktop app's past readings through the adapter: only for the account its token
/// proved, compared with that profile's organization, and each state of the file. The file is a
/// synthetic one in a temporary folder.
final class ClaudePastLimitsAdapterTests: XCTestCase {

    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("plan-usage-history.json") }

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-claude-past-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private func make(_ token: String = "tok-a", pastLimitsURL: URL? = nil)
        -> (ClaudeAccountAdapter, SwitchableToken) {
        let fetcher = AccountsFetcher()
        fetcher.setProfile("tok-a", account: accountA, organization: orgOne, email: nil)
        fetcher.setProfile("tok-b", account: accountB, organization: orgTwo, email: nil)
        let provider = SwitchableToken(token)
        let adapter = ClaudeAccountAdapter(
            tokenProvider: provider, fetcher: fetcher, localConfigURL: isolatedConfigURL(),
            pastLimitsURL: pastLimitsURL ?? file)
        return (adapter, provider)
    }

    private func key(_ account: String, _ organization: String) -> AccountKey {
        .identified(tool: .claude, userId: account, workspaceId: organization)
    }

    private func writeFile() throws {
        let samples = [
            #"{"t":1780000000000,"org":"\#(orgOne.uppercased())","u":{"fh":10,"sd":20}}"#,
            #"{"t":1780000900000,"org":"\#(orgTwo)","u":{"fh":90,"sd":95}}"#,
        ]
        try Data(#"{"version":2,"samples":[\#(samples.joined(separator: ","))]}"#.utf8).write(to: file)
    }

    func testKeepsOnlyTheLiveOrganization() async throws {
        try writeFile()
        let (adapter, _) = make()
        let snapshot = try await adapter.fetchQuotaSnapshot()
        let owner = try XCTUnwrap(snapshot.accountKey)
        guard case .read(let readings) = await adapter.pastLimitReadings(expected: owner) else {
            return XCTFail("the file was read")
        }
        XCTAssertEqual(readings.map(\.usedPct), [10, 20])
        XCTAssertTrue(readings.allSatisfy { $0.account == owner })
    }

    func testNothingBeforeAProvenOwnerOrForAnotherAccount() async throws {
        try writeFile()
        let (adapter, provider) = make()
        let before = await adapter.pastLimitReadings(expected: key(accountA, orgOne))
        XCTAssertEqual(before, .notRead(.ownerChanged), "no profile read yet")
        _ = try await adapter.fetchQuotaSnapshot()
        let other = await adapter.pastLimitReadings(expected: key(accountB, orgTwo))
        XCTAssertEqual(other, .notRead(.ownerChanged))
        provider.set("tok-b")
        let switched = try await adapter.fetchQuotaSnapshot()
        let previous = await adapter.pastLimitReadings(expected: key(accountA, orgOne))
        XCTAssertEqual(previous, .notRead(.ownerChanged))
        let switchedOwner = try XCTUnwrap(switched.accountKey)
        guard case .read(let readings) = await adapter.pastLimitReadings(
            expected: switchedOwner) else { return XCTFail("read") }
        XCTAssertEqual(readings.map(\.usedPct), [90, 95])
    }

    func testEachFileStateAndWhetherItIsDone() async throws {
        let (adapter, _) = make()
        let first = try await adapter.fetchQuotaSnapshot()
        let owner = try XCTUnwrap(first.accountKey)
        let absent = await adapter.pastLimitReadings(expected: owner)
        XCTAssertEqual(absent, .absent)
        let (noFolder, _) = make(pastLimitsURL: folder.appendingPathComponent("gone/x.json"))
        _ = try await noFolder.fetchQuotaSnapshot()
        let folderAbsent = await noFolder.pastLimitReadings(expected: owner)
        XCTAssertEqual(folderAbsent, .absent)

        try Data("{".utf8).write(to: file)
        let broken = await adapter.pastLimitReadings(expected: owner)
        XCTAssertEqual(broken, .notRead(.notJSON))
        try Data(#"{"version":9,"samples":[]}"#.utf8).write(to: file)
        let unknown = await adapter.pastLimitReadings(expected: owner)
        XCTAssertEqual(unknown, .notRead(.unknownVersion))
        try Data(count: 8 * 1024 * 1024 + 1).write(to: file)
        let tooLarge = await adapter.pastLimitReadings(expected: owner)
        XCTAssertEqual(tooLarge, .notRead(.unreadable))
        try writeFile()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        let denied = await adapter.pastLimitReadings(expected: owner)
        XCTAssertEqual(denied, .notRead(.unreadable))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(
            at: file, withDestinationURL: folder.appendingPathComponent("elsewhere.json"))
        let link = await adapter.pastLimitReadings(expected: owner)
        XCTAssertEqual(link, .notRead(.unreadable), "a link is not followed")
    }
}
