import XCTest
import CommonCrypto
import Security
import KvotarCore
@testable import ClaudeAdapter

private let appAccount = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
private let appOrg = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
private let otherOrg = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!
private let appNow = Date(timeIntervalSince1970: 1_800_000_000)
private let expiredCLI = ClaudeCodeCredentialRead.available(
    .init(accessToken: "synthetic-cli", expiresAt: appNow.timeIntervalSince1970 * 1000 - 1))
private let password = Data("synthetic-safe-storage-password".utf8)

private func cacheKey(account: UUID = appAccount, org: UUID = appOrg,
                      client: UUID = ClaudeAppCache.productionClient,
                      scopes: String = "user:profile user:inference") -> String {
    "acct:\(account.uuidString)|\(client.uuidString):\(org.uuidString):https://api.anthropic.com:\(scopes)"
}
private func entry(_ token: String = "synthetic-access", expiry: Double = appNow.timeIntervalSince1970 * 1000 + 60_000) -> [String: Any] {
    ["token": token, "expiresAt": expiry, "refreshToken": ["ignored": true]]
}
private func json(_ value: Any) -> Data { try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) }
private func encrypt(_ data: Data) -> String {
    let key = try! ClaudeAppCrypto.derive(password: password)
    var output = Data(count: data.count + 16), count = 0
    let capacity = output.count
    let status = output.withUnsafeMutableBytes { out in
        key.withUnsafeBytes { secret in
            data.withUnsafeBytes { input in
                CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        secret.baseAddress, key.count, [UInt8](repeating: 32, count: 16),
                        input.baseAddress, data.count, out.baseAddress, capacity, &count)
            }
        }
    }
    precondition(status == kCCSuccess)
    return (Data("v10".utf8) + output.prefix(count)).base64EncodedString()
}
private func config(_ entries: [String: Any], account: UUID = appAccount) -> Data {
    json(["lastKnownAccountUuid": account.uuidString, "oauth:tokenCacheV2": encrypt(json(entries))])
}

private final class AppFixture: ClaudeTokenProvider, HTTPFetcher, @unchecked Sendable {
    private let lock = NSLock()
    struct State {
        var cli: ClaudeCodeCredentialRead = .absent
        var cliThrows = false
        var presence: ClaudeAppPresence = {
            var value = ClaudeAppPresence(); value.app = .present; value.config = .present
            value.cacheMarker = .present; return value
        }()
        var config = ClaudeAppSourceTests.defaultConfig
        var configReadFails = false
        var unchanged = true
        var keyResult = ClaudeAppKeyRead.password(password)
        var keyReads: [Bool] = []
        var requests: [(String, String)] = []
        var binding = ClaudeAppBinding()
        var saves = 0
        var rebounds = 0
        var reboundTo: AccountKey?
        var saveFails = false
        var changeDuringProfile = false
        var profileOrg = appOrg
        var cliOrg = appOrg
        /// Tokens whose profile answers 429 with `Retry-After: retryAfter` (none when nil).
        var profile429: Set<String> = []
        var retryAfter: String? = "600"
        /// Tokens whose usage call answers 401; on that answer Claude Code's credential becomes
        /// `rotateTo`, when set.
        var usage401: Set<String> = []
        var rotateTo: ClaudeCredential?
        /// Seconds the resolver's clock runs past `appNow`.
        var clockOffset: TimeInterval = 0
        /// Seconds the clock moves while a profile call is answered.
        var profileTakes: TimeInterval = 0
    }
    private var state = State()
    func change(_ body: (inout State) -> Void) { lock.withLock { body(&state) } }
    func value<T>(_ body: (State) -> T) -> T { lock.withLock { body(state) } }
    func credential() throws -> ClaudeCredential? {
        if case .available(let value) = try readOutcome() { return value }; return nil
    }
    func readOutcome() throws -> ClaudeCodeCredentialRead {
        try lock.withLock {
            if state.cliThrows { throw AccountAdapterError.credentialUnreadable("fixture") }
            return state.cli
        }
    }
    func get(_ url: URL, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
        let limited: Bool = lock.withLock {
            let token = headers["Authorization"] ?? ""
            guard url.path.hasSuffix("profile"),
                  state.profile429.contains(where: { token.hasSuffix($0) }) else { return false }
            state.requests.append((url.path, token)); return true
        }
        let refused: Bool = lock.withLock {
            let token = headers["Authorization"] ?? ""
            guard url.path.hasSuffix("usage"),
                  state.usage401.contains(where: { token.hasSuffix($0) }) else { return false }
            state.requests.append((url.path, token))
            if let next = state.rotateTo { state.cli = .available(next) }
            return true
        }
        if refused {
            return (Data(), HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil,
                                            headerFields: nil)!)
        }
        if limited {
            return (Data(ClaudeAppSourceTests.bodySentinel.utf8),
                    HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil,
                                    headerFields: ["X-Fixture": ClaudeAppSourceTests.headerSentinel]
                                        .merging(value(\.retryAfter).map { ["Retry-After": $0] } ?? [:])
                                        { a, _ in a })!)
        }
        let bytes: Data = lock.withLock {
            let token = headers["Authorization"] ?? ""
            state.requests.append((url.path, token))
            if url.path.hasSuffix("profile") {
                if state.changeDuringProfile { state.unchanged = false }
                state.clockOffset += state.profileTakes
                let org = token.contains("synthetic-cli") ? state.cliOrg : state.profileOrg
                return json(["account": ["uuid": appAccount.uuidString, "email": "fixture@example.invalid", "has_claude_pro": false],
                             "organization": ["uuid": org.uuidString]])
            }
            return json(["five_hour": ["utilization": 12, "resets_at": "2027-01-15T12:00:00Z"],
                         "seven_day": ["utilization": 23, "resets_at": "2027-01-20T12:00:00Z"]])
        }
        return (bytes, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    func resolver() -> ClaudeSourceResolver {
        .init(code: self, fetcher: self, detector: { self.value(\.presence) },
              readConfig: {
                  if self.value(\.configReadFails) { throw ClaudeAppCrypto.Failure.invalid }
                  return self.value { .init(bytes: $0.config, fingerprint: Data([1])) }
              },
              unchanged: { _ in self.value(\.unchanged) }, readKey: { allowed in
                  self.lock.withLock { self.state.keyReads.append(allowed); return self.state.keyResult }
              }, load: { self.value(\.binding) }, save: { binding, rebound in
                  try self.lock.withLock {
                      if self.state.saveFails { throw AccountAdapterError.credentialUnreadable("fixture persistence failure") }
                      self.state.binding = binding; self.state.saves += 1
                      if let rebound { self.state.rebounds += 1; self.state.reboundTo = rebound }
                  }
              }, now: { appNow.addingTimeInterval(self.value(\.clockOffset)) })
    }
}

final class ClaudeAppSourceTests: XCTestCase {
    fileprivate static let defaultConfig = config([cacheKey(): entry()])
    fileprivate static let headerSentinel = "header-sentinel-7f3a"
    fileprivate static let bodySentinel = "body-sentinel-9c2e"

    /// The profile 429 met while reading the credential is logged by its category, status and
    /// endpoint only: none of its headers or body reach the ordinary log.
    func testProfile429OnTheCredentialReadLogsNoHeaderOrBody() async throws {
        let logBasename = "claude-app-source-\(UUID().uuidString.prefix(8))"
        Logger.useLogFile(basename: logBasename)
        Logger.setDebugModeEnabled(true)
        defer {
            Logger.setDebugModeEnabled(false)
            Logger.useLogFile(basename: ProductIdentity.logBasename)
            try? FileManager.default.removeItem(at: Logger.logFileURL(basename: logBasename))
        }
        let fixture = AppFixture()
        let adapter = ClaudeAccountAdapter(tokenProvider: fixture, fetcher: fixture,
                                           sourceResolver: fixture.resolver(),
                                           localConfigURL: isolatedConfigURL(), now: { appNow })
        await adapter.connectClaudeApp()
        let cli = ClaudeCredential(accessToken: "synthetic-cli",
                                   expiresAt: appNow.timeIntervalSince1970 * 1000 + 3_600_000)
        fixture.change { $0.cli = .available(cli); $0.profile429 = ["synthetic-cli"] }
        _ = try? await adapter.fetchQuotaSnapshot()

        let logURL = Logger.logFileURL(basename: logBasename)
        let marker = "profile-429-probe-\(UUID().uuidString)"
        Logger.info(marker, component: .claudeAccountAdapter)
        for _ in 0..<100 where !(((try? String(contentsOf: logURL, encoding: .utf8)) ?? "")
            .contains(marker)) {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let log = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertTrue(log.contains("claude_profile"), "the endpoint is named")
        XCTAssertTrue(log.contains("429"), "the status is named")
        XCTAssertFalse(log.contains(Self.headerSentinel), "a header in the log")
        XCTAssertFalse(log.contains(Self.bodySentinel), "the body in the log")
    }

    func testTypedDecodeEligibilityAndV2Shadowing() throws {
        func select(_ v2: [String: Any], legacy: [String: Any]? = nil) -> ClaudeAppSelection {
            ClaudeAppCache.select(legacy: legacy.map(json), scoped: json(v2), account: appAccount, now: appNow)
        }
        guard case .candidate(let candidate) = select([cacheKey(): entry()]) else { return XCTFail() }
        XCTAssertEqual(candidate.credential.accessToken, "synthetic-access")
        XCTAssertEqual(select([cacheKey(): NSNull()], legacy: [cacheKey(): entry()]), .noEntry)
        XCTAssertEqual(select([cacheKey(): entry(expiry: 0)], legacy: [cacheKey(): entry()]), .expired)
        XCTAssertEqual(select([cacheKey(): ["token": "synthetic"]]), .noEntry)
        XCTAssertEqual(select([cacheKey(): ["expiresAt": 9e12]]), .noEntry)
        XCTAssertEqual(select([cacheKey(): entry("")], legacy: [cacheKey(): entry()]), .noEntry)
        XCTAssertEqual(select([cacheKey(scopes: "user:inference"): entry()]), .noEntry)
        XCTAssertEqual(select([cacheKey(client: otherOrg): entry()]), .noEntry)
        XCTAssertEqual(select([cacheKey(account: otherOrg): entry()]), .noEntry)
        XCTAssertEqual(select([cacheKey().replacingOccurrences(of: "api.anthropic.com", with: "api.anthropic.com.evil.invalid"): entry()]), .noEntry)
        XCTAssertEqual(select([cacheKey(): entry(), cacheKey(org: otherOrg): entry()]), .ambiguous)
        XCTAssertEqual(select([cacheKey(): entry(), cacheKey(scopes: "user:inference user:profile"): entry()]), .unreadable)
        XCTAssertEqual(ClaudeAppCache.select(legacy: json([cacheKey(): entry()]), scoped: Data("broken".utf8), account: appAccount, now: appNow), .unreadable)
    }

    func testClientAndScopeSuitabilityRankBeforeExpiry() {
        let otherClient = UUID(uuidString: "44444444-4444-4444-8444-444444444444")!
        let entries = [cacheKey(): entry("full"), cacheKey(scopes: "user:profile"): entry("partial", expiry: 9e12),
                       cacheKey(client: otherClient): entry("other", expiry: 9e12)]
        let selection = ClaudeAppCache.select(legacy: nil, scoped: json(entries), account: appAccount,
                                             now: appNow, clients: [ClaudeAppCache.productionClient, otherClient])
        guard case .candidate(let candidate) = selection else { return XCTFail() }
        XCTAssertEqual(candidate.credential.accessToken, "full")
    }

    func testCryptoRoundTripAndInvalidCiphertext() throws {
        let key = try ClaudeAppCrypto.derive(password: password)
        XCTAssertEqual(key.map { String(format: "%02x", $0) }.joined(), "6bd0d3469c81f15d3ad682aa12144756")
        XCTAssertEqual(try ClaudeAppCrypto.decrypt(encrypt(Data("fixture".utf8)), key: key), Data("fixture".utf8))
        XCTAssertThrowsError(try ClaudeAppCrypto.decrypt(Data("v10broken".utf8).base64EncodedString(), key: key))
        XCTAssertNotEqual(try? ClaudeAppCrypto.decrypt(encrypt(Data("fixture".utf8)), key: Data(repeating: 0, count: 16)), Data("fixture".utf8))
    }

    /// An unreadable, undecodable or unexpired Claude Code item never opens the gate, and a token
    /// with no expiry counts as unexpired. Absence and expiry each still need the app and marker.
    func testGateNeedsAbsenceOrExpiryAndClickRechecksIt() async throws {
        for mode in 0..<9 {
            let fixture = AppFixture()
            fixture.change {
                switch mode {
                case 0: $0.cli = .undecodable
                case 1: $0.cliThrows = true
                case 2: $0.presence.app = .absent
                case 3: $0.presence.cacheMarker = .absent
                case 4: $0.cli = .available(.init(accessToken: "synthetic-cli"))
                case 5: $0.cli = .available(.init(accessToken: "synthetic-cli", expiresAt: 9e12))
                case 6: $0.cli = expiredCLI; $0.presence.app = .absent
                case 7: $0.cli = expiredCLI; $0.presence.config = .absent
                default: $0.cli = expiredCLI; $0.presence.cacheMarker = .absent
                }
            }
            let resolver = fixture.resolver()
            _ = try? await resolver.resolve()
            await resolver.connect()
            let state = await resolver.connection
            XCTAssertFalse(state.offersConnection, "mode \(mode)")
            XCTAssertEqual(fixture.value(\.keyReads), [], "mode \(mode)")
        }
        let fixture = AppFixture() // card-to-click race
        let target = fixture.resolver()
        _ = try await target.resolve()
        fixture.change { $0.cli = .available(.init(accessToken: "synthetic-cli")) }
        await target.connect()
        XCTAssertTrue(fixture.value(\.keyReads).isEmpty)
    }

    /// An expired Claude Code item offers Connect while the user still counts as detected: the
    /// poll ends as that expiry, with no request and no Safe Storage read.
    func testExpiredCodeOffersConnectAndStaysDetected() async throws {
        let fixture = AppFixture()
        fixture.change { $0.cli = expiredCLI }
        let adapter = ClaudeAccountAdapter(tokenProvider: fixture, fetcher: fixture,
                                           sourceResolver: fixture.resolver(),
                                           localConfigURL: isolatedConfigURL(), now: { appNow })
        do { _ = try await adapter.fetchQuotaSnapshot(); XCTFail("expired token used") }
        catch { XCTAssertEqual(error as? AccountAdapterError, .credentialExpired(details: nil)) }
        let health = await adapter.health
        XCTAssertEqual(health, .credentialExpired)
        let offered = await adapter.claudeAppConnection
        XCTAssertEqual(offered?.state, .ready)
        XCTAssertEqual(offered?.offersConnection, true)
        XCTAssertEqual(offered?.codeExpired, true)
        XCTAssertEqual(offered?.codeAbsent, false, "expired is not missing")
        XCTAssertTrue(fixture.value(\.keyReads).isEmpty)
        XCTAssertTrue(fixture.value(\.requests).isEmpty)

        // The offer goes with the next fresh reading.
        fixture.change { $0.cli = .available(.init(accessToken: "synthetic-cli", expiresAt: 9e12)) }
        let snapshot = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(snapshot.source, .oauth)
        let after = await adapter.claudeAppConnection
        XCTAssertEqual(after?.offersConnection, false)
        XCTAssertEqual(after?.codeExpired, false)
        XCTAssertTrue(fixture.value(\.keyReads).isEmpty)
    }

    /// Terminal renewed the token between the offer and the click: nothing is read or asked.
    func testCodeRenewedBeforeTheClickStopsBeforeSafeStorage() async throws {
        let fixture = AppFixture()
        fixture.change { $0.cli = expiredCLI }
        let resolver = fixture.resolver()
        _ = try await resolver.resolve()
        let offered = await resolver.connection
        XCTAssertTrue(offered.offersConnection)
        fixture.change { $0.cli = .available(.init(accessToken: "synthetic-cli", expiresAt: 9e12)) }
        await resolver.connect()
        XCTAssertTrue(fixture.value(\.keyReads).isEmpty)
        XCTAssertTrue(fixture.value(\.requests).isEmpty)
        XCTAssertNil(fixture.value { $0.binding.identityDigest })
        let state = await resolver.connection
        XCTAssertFalse(state.offersConnection)
    }

    /// Connected from an expired item: the app is used while it stays expired, a renewed token of
    /// the same account wins, and another account's gives the existing "differs" state.
    func testConnectFromExpiredCodeKeepsPrecedence() async throws {
        let fixture = AppFixture()
        fixture.change { $0.cli = expiredCLI }
        let resolver = fixture.resolver()
        _ = try await resolver.resolve()
        await resolver.connect()
        XCTAssertEqual(fixture.value(\.keyReads), [true])
        let connected = await resolver.connection
        XCTAssertEqual(connected.state, .connected)
        let expired = try await resolver.resolve()
        XCTAssertEqual(expired?.source, .claudeApp)
        fixture.change { $0.cli = .available(.init(accessToken: "synthetic-cli", expiresAt: 9e12)) }
        let same = try await resolver.resolve()
        XCTAssertEqual(same?.source, .oauth)
        fixture.change {
            $0.cli = .available(.init(accessToken: "synthetic-cli-2", expiresAt: 9e12))
            $0.cliOrg = otherOrg
        }
        let different = try await resolver.resolve()
        XCTAssertEqual(different?.source, .claudeApp)
        let mismatch = await resolver.connection
        XCTAssertEqual(mismatch.state, .codeIdentityDiffers)
        XCTAssertEqual(fixture.value(\.keyReads), [true], "one click, one interactive read")
    }

    /// A denial beside an expired item is remembered across a relaunch, still ends each poll as
    /// the expiry, and only Retry asks again.
    func testDenialFromExpiredCodeIsRememberedUntilRetry() async throws {
        let fixture = AppFixture()
        fixture.change { $0.cli = expiredCLI; $0.keyResult = .permissionDenied }
        let resolver = fixture.resolver()
        _ = try await resolver.resolve()
        await resolver.connect()
        let denied = await resolver.connection
        XCTAssertEqual(denied.state, .permissionRequired)
        XCTAssertTrue(denied.offersConnection)

        let restarted = fixture.resolver()
        let polled = try await restarted.resolve()
        XCTAssertEqual(polled?.source, .oauth, "handed to the expiry gate, still detected")
        let remembered = await restarted.connection
        XCTAssertEqual(remembered.state, .permissionRequired)
        XCTAssertTrue(remembered.offersConnection)
        XCTAssertEqual(fixture.value(\.keyReads), [true])

        fixture.change { $0.keyResult = .password(password) }
        await restarted.connect()
        XCTAssertEqual(fixture.value(\.keyReads), [true, true])
        let resolved = try await restarted.resolve()
        XCTAssertEqual(resolved?.source, .claudeApp)
    }

    /// A grant revoked after connecting offers Retry beside an expired item at once. If the app
    /// moved to another account meanwhile, that Retry does not follow it.
    func testRetryBesideExpiredCodeNeverRebinds() async throws {
        let fixture = AppFixture()
        fixture.change { $0.cli = expiredCLI }
        await fixture.resolver().connect()
        fixture.change { $0.keyResult = .permissionDenied }
        let restarted = fixture.resolver()
        _ = try? await restarted.resolve()
        let revoked = await restarted.connection
        XCTAssertEqual(revoked.state, .permissionRequired)
        XCTAssertTrue(revoked.offersConnection)

        fixture.change {
            $0.keyResult = .password(password); $0.requests = []
            $0.config = config([cacheKey(org: otherOrg): entry("synthetic-new")]); $0.profileOrg = otherOrg
        }
        await restarted.connect()
        let changed = await restarted.connection
        XCTAssertEqual(changed.state, .accountChanged)
        XCTAssertFalse(changed.offersConnection, "expiry does not offer Connect again")
        XCTAssertTrue(fixture.value(\.requests).isEmpty)
        XCTAssertEqual(fixture.value(\.rebounds), 0)
        let reads = fixture.value(\.keyReads)
        await restarted.connect()
        XCTAssertEqual(fixture.value(\.keyReads), reads, "the click is refused too")

        // With the item gone, the existing Connect again applies.
        fixture.change { $0.cli = .absent }
        _ = try? await restarted.resolve()
        let absent = await restarted.connection
        XCTAssertTrue(absent.offersConnection)
    }

    /// After a click that found nothing usable, background polls stay silent and still end as
    /// Claude Code's expiry, also when the app's config cannot be read.
    func testExpiredCodeOutranksAnUnusableApp() async throws {
        let fixture = AppFixture()
        fixture.change { $0.cli = expiredCLI; $0.config = config([cacheKey(): entry(expiry: 0)]) }
        let resolver = fixture.resolver()
        await resolver.connect()
        let polled = try await resolver.resolve()
        XCTAssertEqual(polled?.source, .oauth)
        let state = await resolver.connection
        XCTAssertEqual(state.state, .expired)
        XCTAssertFalse(state.offersConnection)
        fixture.change { $0.configReadFails = true }
        let unreadable = try await resolver.resolve()
        XCTAssertEqual(unreadable?.source, .oauth)
        XCTAssertEqual(fixture.value(\.keyReads), [true])
    }

    func testMissingMarkerGuidesSignInWithoutTreatingReadErrorsAsSignedOut() async throws {
        for mode in 0..<4 {
            let fixture = AppFixture()
            fixture.change {
                $0.presence.cacheMarker = .absent
                if mode == 1 { $0.presence.cacheMarker = .unknown }
                if mode == 2 { $0.presence.config = .absent }
                if mode == 3 { $0.presence.config = .unknown }
            }
            let resolver = fixture.resolver()
            _ = try await resolver.resolve()
            let status = await resolver.connection
            XCTAssertEqual(status.state, mode == 0 ? .signInRequired : .unavailable)
            XCTAssertFalse(status.offersConnection)
            await resolver.connect()
            XCTAssertTrue(fixture.value(\.keyReads).isEmpty)
            XCTAssertTrue(fixture.value(\.requests).isEmpty)
            if mode == 0 {
                fixture.change { $0.presence.cacheMarker = .present }
                _ = try await resolver.resolve()
                let signedIn = await resolver.connection
                XCTAssertEqual(signedIn.state, .ready)
                XCTAssertTrue(signedIn.offersConnection)
                XCTAssertTrue(fixture.value(\.keyReads).isEmpty)
            }
        }
    }

    func testConnectProfileBeforeUsageAndKeyCachedAcrossPolls() async throws {
        let fixture = AppFixture()
        let source = fixture.resolver()
        let adapter = ClaudeAccountAdapter(tokenProvider: fixture, fetcher: fixture, sourceResolver: source,
                                           localConfigURL: isolatedConfigURL(), now: { appNow })
        await adapter.connectClaudeApp()
        let snapshot = try await adapter.fetchQuotaSnapshot()
        _ = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(snapshot.source, .claudeApp)
        XCTAssertEqual(snapshot.email, "fixture@example.invalid")
        XCTAssertEqual(fixture.value(\.keyReads), [true])
        XCTAssertEqual(fixture.value { $0.requests.map(\.0) }, ["/api/oauth/profile", "/api/oauth/usage", "/api/oauth/usage"])
        XCTAssertNotNil(fixture.value { $0.binding.identityDigest })
    }

    /// The Claude app source hands over the profile it verified; the reading carries that
    /// account's key with no profile call of the adapter's own.
    func testAppSourceReadingCarriesTheVerifiedOwner() async throws {
        let fixture = AppFixture()
        let adapter = ClaudeAccountAdapter(tokenProvider: fixture, fetcher: fixture,
                                           sourceResolver: fixture.resolver(),
                                           localConfigURL: isolatedConfigURL(),
                                           now: { appNow })
        await adapter.connectClaudeApp()
        let first = try await adapter.fetchQuotaSnapshot()
        let second = try await adapter.fetchQuotaSnapshot()
        let expected = AccountKey.identified(tool: .claude, userId: appAccount.uuidString.lowercased(),
                                             workspaceId: appOrg.uuidString.lowercased())
        XCTAssertEqual(first.accountKey, expected)
        XCTAssertEqual(second.accountKey, expected)
        XCTAssertEqual(fixture.value { $0.requests.filter { $0.0.hasSuffix("profile") }.count }, 1)
    }

    /// With the app bound, a profile 429 on Claude Code's credential ends the poll as that
    /// wait: the Claude app's credential is not read and nothing more is asked.
    func testCodeProfile429EndsThePollBeforeTheApp() async throws {
        let fixture = AppFixture()
        let adapter = ClaudeAccountAdapter(tokenProvider: fixture, fetcher: fixture,
                                           sourceResolver: fixture.resolver(),
                                           localConfigURL: isolatedConfigURL(), now: { appNow })
        await adapter.connectClaudeApp()
        let cli = ClaudeCredential(accessToken: "synthetic-cli",
                                   expiresAt: appNow.timeIntervalSince1970 * 1000 + 3_600_000)
        fixture.change { $0.cli = .available(cli); $0.profile429 = ["synthetic-cli"]; $0.requests = [] }
        do {
            _ = try await adapter.fetchQuotaSnapshot()
            XCTFail("expected a rate limit")
        } catch AccountAdapterError.rateLimited(let retryAfter, let details) {
            XCTAssertEqual(retryAfter, 600)
            XCTAssertEqual(details?.endpoint, .claudeProfile)
        }
        XCTAssertEqual(fixture.value { $0.requests.map(\.0) }, ["/api/oauth/profile"])
        let health = await adapter.health
        XCTAssertEqual(health, .rateLimited(retryAfter: 600))
    }

    /// A usage 401 whose re-read finds a rotated token, and that token's profile answers a 429
    /// near its expiry: the poll ends as that expiry, named for the profile endpoint.
    func testRereadKeepsTheProfilesExpiry() async throws {
        let fixture = AppFixture()
        let adapter = ClaudeAccountAdapter(tokenProvider: fixture, fetcher: fixture,
                                           sourceResolver: fixture.resolver(),
                                           localConfigURL: isolatedConfigURL(), now: { appNow })
        await adapter.connectClaudeApp()
        let expiry = appNow.timeIntervalSince1970 * 1000 + 3_600_000
        fixture.change {
            $0.cli = .available(.init(accessToken: "synthetic-cli", expiresAt: expiry))
            $0.usage401 = ["synthetic-cli"]
            $0.rotateTo = .init(accessToken: "synthetic-cli-2",
                                expiresAt: appNow.timeIntervalSince1970 * 1000 + 60_000)
            $0.profile429 = ["synthetic-cli-2"]
        }
        do {
            _ = try await adapter.fetchQuotaSnapshot()
            XCTFail("expected the token's expiry")
        } catch AccountAdapterError.credentialExpired(let details) {
            XCTAssertEqual(details?.endpoint, .claudeProfile)
        }
        let health = await adapter.health
        XCTAssertEqual(health, .credentialExpired)
    }

    /// A profile 429 during Connect is kept: the next poll ends as that wait and sends nothing.
    func testConnectProfile429IsTheNextPollsWait() async throws {
        let fixture = AppFixture()
        fixture.change {
            $0.profile429 = ["synthetic-access"]
            $0.config = config([cacheKey(): entry(expiry: appNow.timeIntervalSince1970 * 1000 + 3_600_000)])
        }
        let adapter = ClaudeAccountAdapter(tokenProvider: fixture, fetcher: fixture,
                                           sourceResolver: fixture.resolver(),
                                           localConfigURL: isolatedConfigURL(), now: { appNow })
        await adapter.connectClaudeApp()
        XCTAssertEqual(fixture.value { $0.requests.count }, 1)
        do {
            _ = try await adapter.fetchQuotaSnapshot()
            XCTFail("expected a rate limit")
        } catch AccountAdapterError.rateLimited(let retryAfter, _) {
            XCTAssertEqual(retryAfter, 600)
        }
        XCTAssertEqual(fixture.value { $0.requests.count }, 1, "the poll sent nothing")
    }

    /// A Connect-time wait is a deadline: Connect hands it over at once, and a poll that comes
    /// late waits only for what is left of it; one after the deadline goes ahead.
    func testConnectProfile429IsADeadline() async throws {
        let fixture = AppFixture()
        fixture.change {
            $0.profile429 = ["synthetic-access"]
            $0.config = config([cacheKey(): entry(expiry: appNow.timeIntervalSince1970 * 1000 + 3_600_000)])
        }
        let resolver = fixture.resolver()
        let adapter = ClaudeAccountAdapter(tokenProvider: fixture, fetcher: fixture,
                                           sourceResolver: resolver,
                                           localConfigURL: isolatedConfigURL(), now: { appNow })
        await adapter.connectClaudeApp()
        let until = await adapter.connectWaitUntil
        XCTAssertEqual(until, appNow.addingTimeInterval(600))
        fixture.change { $0.clockOffset = 400 }
        do {
            _ = try await adapter.fetchQuotaSnapshot()
            XCTFail("expected a rate limit")
        } catch AccountAdapterError.rateLimited(let retryAfter, _) {
            XCTAssertEqual(retryAfter, 200, "only the wait still left")
        }
        let after = await adapter.connectWaitUntil
        XCTAssertNil(after, "handed to the poll")

        let late = AppFixture()
        late.change {
            $0.profile429 = ["synthetic-access"]
            $0.config = config([cacheKey(): entry(expiry: appNow.timeIntervalSince1970 * 1000 + 3_600_000)])
        }
        let lateResolver = late.resolver()
        await lateResolver.connect()
        late.change { $0.clockOffset = 700 }
        do { _ = try await lateResolver.resolve() }
        catch AccountAdapterError.rateLimited { XCTFail("a wait that ended asks for nothing") }
        catch {}
    }

    /// A Connect 429 with no stated wait is not dropped as over: the next poll ends as that
    /// refusal with a zero wait (the plain retry), and no deadline is handed over. A stated wait
    /// is capped once, when it is kept.
    func testConnectProfile429WithNoWaitIsStillTheNextPollsRefusal() async throws {
        for header in [nil, "0"] as [String?] {
            let fixture = AppFixture()
            fixture.change {
                $0.profile429 = ["synthetic-access"]; $0.retryAfter = header
                $0.config = config([cacheKey(): entry(expiry: appNow.timeIntervalSince1970 * 1000 + 3_600_000)])
            }
            let adapter = ClaudeAccountAdapter(tokenProvider: fixture, fetcher: fixture,
                                               sourceResolver: fixture.resolver(),
                                               localConfigURL: isolatedConfigURL(), now: { appNow })
            await adapter.connectClaudeApp()
            let until = await adapter.connectWaitUntil
            XCTAssertNil(until, "no hold for \(header ?? "no header")")
            let sent = fixture.value { $0.requests.count }
            do {
                _ = try await adapter.fetchQuotaSnapshot()
                XCTFail("expected the refusal")
            } catch AccountAdapterError.rateLimited(let retryAfter, _) {
                XCTAssertEqual(retryAfter, 0)
            }
            XCTAssertEqual(fixture.value { $0.requests.count }, sent, "nothing sent at once")
        }

        let long = AppFixture()
        long.change {
            $0.profile429 = ["synthetic-access"]; $0.retryAfter = "5000"
            $0.config = config([cacheKey(): entry(expiry: appNow.timeIntervalSince1970 * 1000 + 3_600_000)])
        }
        let adapter = ClaudeAccountAdapter(tokenProvider: long, fetcher: long,
                                           sourceResolver: long.resolver(),
                                           localConfigURL: isolatedConfigURL(), now: { appNow })
        await adapter.connectClaudeApp()
        let capped = await adapter.connectWaitUntil
        XCTAssertEqual(capped, appNow.addingTimeInterval(PollBackoffPolicy.retryAfterCap))
    }

    /// With the app bound and Claude Code's matching credential in use, the hold compares
    /// Claude Code's token with its own: the app's different token is no rotation, a new Claude
    /// Code token is.
    func testHoldComparesTheSelectedSourceWithItself() async throws {
        let fixture = AppFixture()
        let adapter = ClaudeAccountAdapter(tokenProvider: fixture, fetcher: fixture,
                                           sourceResolver: fixture.resolver(),
                                           localConfigURL: isolatedConfigURL(), now: { appNow })
        await adapter.connectClaudeApp()
        let expiry = appNow.timeIntervalSince1970 * 1000 + 3_600_000
        fixture.change { $0.cli = .available(.init(accessToken: "synthetic-cli", expiresAt: expiry)) }
        let snapshot = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(snapshot.source, .oauth)
        let unchanged = await adapter.credentialChanged()
        XCTAssertFalse(unchanged, "the app's token is not Claude Code's")
        fixture.change { $0.cli = .available(.init(accessToken: "synthetic-cli-2", expiresAt: expiry)) }
        let rotated = await adapter.credentialChanged()
        XCTAssertTrue(rotated)
    }

    /// A rotation whose new token's profile answers 429: the refused token is the baseline, so
    /// when the wait ends the unchanged token is no rotation; a later new token is.
    func testRefusedTokenIsTheHoldsBaseline() async throws {
        let fixture = AppFixture()
        let adapter = ClaudeAccountAdapter(tokenProvider: fixture, fetcher: fixture,
                                           sourceResolver: fixture.resolver(),
                                           localConfigURL: isolatedConfigURL(), now: { appNow })
        await adapter.connectClaudeApp()
        let expiry = appNow.timeIntervalSince1970 * 1000 + 3_600_000
        fixture.change { $0.cli = .available(.init(accessToken: "synthetic-cli", expiresAt: expiry)) }
        _ = try await adapter.fetchQuotaSnapshot()
        fixture.change {
            $0.cli = .available(.init(accessToken: "synthetic-cli-2", expiresAt: expiry))
            $0.profile429 = ["synthetic-cli-2"]
        }
        do { _ = try await adapter.fetchQuotaSnapshot(); XCTFail("expected a rate limit") }
        catch AccountAdapterError.rateLimited {}
        let unchanged = await adapter.credentialChanged()
        XCTAssertFalse(unchanged, "the refused token is not a rotation")
        fixture.change { $0.cli = .available(.init(accessToken: "synthetic-cli-3", expiresAt: expiry)) }
        let rotated = await adapter.credentialChanged()
        XCTAssertTrue(rotated)
    }

    /// After a relaunch no poll has run: the first look takes each source's token as its
    /// baseline, and a later rotation is seen.
    func testHoldSeesARotationAfterARelaunch() async throws {
        let fixture = AppFixture()
        let expiry = appNow.timeIntervalSince1970 * 1000 + 3_600_000
        fixture.change { $0.cli = .available(.init(accessToken: "synthetic-cli", expiresAt: expiry)) }
        let adapter = ClaudeAccountAdapter(tokenProvider: fixture, fetcher: fixture,
                                           sourceResolver: fixture.resolver(),
                                           localConfigURL: isolatedConfigURL(), now: { appNow })
        let first = await adapter.credentialChanged()
        XCTAssertFalse(first)
        fixture.change { $0.cli = .available(.init(accessToken: "synthetic-cli-2", expiresAt: expiry)) }
        let rotated = await adapter.credentialChanged()
        XCTAssertTrue(rotated)
        XCTAssertTrue(fixture.value(\.requests).isEmpty, "zero network")
    }

    func testDeniedPermissionRememberedAcrossRelaunchUntilClick() async throws {
        let fixture = AppFixture()
        fixture.change { $0.keyResult = .permissionDenied }
        let resolver = fixture.resolver()
        await resolver.connect()
        _ = try await resolver.resolve()
        let restarted = fixture.resolver()
        _ = try await restarted.resolve()
        XCTAssertEqual(fixture.value(\.keyReads), [true])
        let state = await restarted.connection
        XCTAssertEqual(state.state, .permissionRequired)
        fixture.change { $0.keyResult = .password(password) }
        await restarted.connect()
        XCTAssertEqual(fixture.value(\.keyReads), [true, true])
    }

    /// A verified profile is dated when its answer came back, not when it was asked for, on every
    /// path: Connect, a relaunch that verifies again, and Claude Code's own credential. Reuse from
    /// memory keeps that time.
    func testAVerifiedProfileIsDatedWhenItsAnswerCameBack() async throws {
        func profileReadAt(_ resolved: ClaudeSourceResolver.Resolved?) -> Date? { resolved?.profileReadAt }
        let fixture = AppFixture()
        fixture.change { $0.profileTakes = 2 }
        let resolver = fixture.resolver()
        await resolver.connect()
        let connected = try await resolver.resolve()
        XCTAssertEqual(profileReadAt(connected), appNow + 2, "Connect")

        let relaunched = try await fixture.resolver().resolve()
        XCTAssertEqual(profileReadAt(relaunched), appNow + 4, "a relaunch verifies again")
        let reused = try await resolver.resolve()
        XCTAssertEqual(profileReadAt(reused), appNow + 2, "reused from memory")

        fixture.change { $0.cli = .available(.init(accessToken: "synthetic-cli", expiresAt: 9e12)) }
        let code = try await resolver.resolve()
        XCTAssertEqual(code?.source, .oauth)
        XCTAssertEqual(profileReadAt(code), appNow + 6, "Claude Code's credential")
    }

    func testRelaunchUsesSuppressedReadAndRemembersRevokedGrant() async throws {
        let fixture = AppFixture()
        await fixture.resolver().connect()
        let restarted = fixture.resolver()
        _ = try await restarted.resolve()
        XCTAssertEqual(fixture.value(\.keyReads), [true, false])
        fixture.change { $0.keyResult = .permissionDenied }
        let revoked = fixture.resolver()
        _ = try? await revoked.resolve()
        _ = try? await revoked.resolve()
        XCTAssertEqual(fixture.value(\.keyReads), [true, false, false])
        XCTAssertTrue(fixture.value { $0.binding.permissionDenied })
    }

    func testCLIIdentityPrecedenceAndExpiredCLIContinuation() async throws {
        let fixture = AppFixture()
        let resolver = fixture.resolver()
        await resolver.connect()
        fixture.change { $0.cli = .available(.init(accessToken: "synthetic-cli", expiresAt: 0)) }
        let expired = try await resolver.resolve()
        XCTAssertEqual(expired?.source, .claudeApp)
        XCTAssertEqual(fixture.value { $0.requests.count }, 1)
        fixture.change { $0.cli = .available(.init(accessToken: "synthetic-cli", expiresAt: 9e12)); $0.cliOrg = otherOrg }
        let different = try await resolver.resolve()
        XCTAssertEqual(different?.source, .claudeApp)
        let mismatch = await resolver.connection
        XCTAssertEqual(mismatch.state, .codeIdentityDiffers)
        fixture.change { $0.cli = .available(.init(accessToken: "synthetic-cli-rotated", expiresAt: 9e12)); $0.cliOrg = appOrg }
        let same = try await resolver.resolve()
        XCTAssertEqual(same?.source, .oauth)
    }

    func testChangedIdentityStopsUntilExplicitRebind() async throws {
        let fixture = AppFixture()
        let resolver = fixture.resolver()
        await resolver.connect()
        fixture.change { $0.config = config([cacheKey(org: otherOrg): entry("synthetic-new")]); $0.profileOrg = otherOrg }
        _ = try? await resolver.resolve()
        let changed = await resolver.connection
        XCTAssertEqual(changed.state, .accountChanged)
        XCTAssertEqual(fixture.value { $0.requests.count }, 1)
        _ = try? await fixture.resolver().resolve()
        XCTAssertEqual(fixture.value { $0.requests.count }, 1)
        await resolver.connect()
        let rebound = try await resolver.resolve()
        XCTAssertEqual(rebound?.source, .claudeApp)
        XCTAssertEqual(fixture.value(\.rebounds), 1)
        XCTAssertEqual(fixture.value(\.reboundTo),
                       ClaudeAccountAdapter.accountKey(accountUuid: appAccount.uuidString,
                                                       organizationUuid: otherOrg.uuidString),
                       "the reconnect names the account it verified, by its key")
    }

    func testProfileMismatchConfigChangeAndPersistenceFailureNeverUseCandidate() async {
        for mode in 0..<3 {
            let fixture = AppFixture()
            fixture.change {
                if mode == 0 { $0.profileOrg = otherOrg }
                if mode == 1 { $0.unchanged = false }
                if mode == 2 { $0.saveFails = true }
            }
            let resolver = fixture.resolver()
            await resolver.connect()
            XCTAssertNil(fixture.value { $0.binding.identityDigest })
            XCTAssertFalse(fixture.value { $0.requests.contains { $0.0.hasSuffix("usage") } })
        }
    }

    func testAwaitedProfileCannotCommitAChangedConfig() async {
        let fixture = AppFixture()
        fixture.change { $0.changeDuringProfile = true }
        await fixture.resolver().connect()
        XCTAssertNil(fixture.value { $0.binding.identityDigest })
        XCTAssertEqual(fixture.value { $0.requests.count }, 1)
    }

    func testCommonBackgroundPollEntryAndCooldownReadNeverAllowInteraction() async throws {
        // Launch, timer, wake, Re-check and notification-triggered quota checks all use
        // AccountAdapter.fetchQuotaSnapshot. A fresh resolver forces an actual key read here.
        let fixture = AppFixture()
        fixture.change {
            $0.binding = .init(identityDigest: ClaudeAppIdentity(account: appAccount, organization: appOrg).digest,
                              connectionRequested: true)
        }
        let resolver = fixture.resolver()
        let adapter = ClaudeAccountAdapter(tokenProvider: fixture, fetcher: fixture, sourceResolver: resolver,
            localConfigURL: isolatedConfigURL(), now: { appNow })
        _ = try await adapter.fetchQuotaSnapshot()
        _ = await adapter.credentialChanged()
        _ = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(fixture.value(\.keyReads), [false])
        XCTAssertEqual(fixture.value { $0.requests.filter { $0.0.hasSuffix("profile") }.count }, 1)
    }

    func testPermissionLossRanksBeforeExpiryAndInvalidConfig() async {
        let fixture = AppFixture()
        await fixture.resolver().connect()
        fixture.change { $0.config = config([cacheKey(): entry(expiry: 0)]); $0.keyResult = .permissionDenied }
        let restarted = fixture.resolver()
        _ = try? await restarted.resolve()
        let status = await restarted.connection
        XCTAssertEqual(status.state, .permissionRequired)
        XCTAssertTrue(status.offersConnection)
    }

    func testConfigReadFailureStopsConnectedSourceAndMarksReadingHistorical() async {
        let fixture = AppFixture()
        let resolver = fixture.resolver()
        await resolver.connect()
        fixture.change { $0.configReadFails = true }
        do { _ = try await resolver.resolve(); XCTFail("unreadable config used") }
        catch { }
        let status = await resolver.connection
        XCTAssertEqual(status.state, .unreadable)
        XCTAssertTrue(status.isHistorical)
        XCTAssertEqual(fixture.value { $0.requests.count }, 1)
    }

    func testConnectedAppExpiryGatesNetworkAndSetsAdapterHealth() async {
        let fixture = AppFixture()
        let resolver = fixture.resolver()
        let adapter = ClaudeAccountAdapter(tokenProvider: fixture, fetcher: fixture,
            sourceResolver: resolver, localConfigURL: isolatedConfigURL(), now: { appNow })
        await adapter.connectClaudeApp()
        fixture.change { $0.config = config([cacheKey(): entry(expiry: 0)]) }
        do { _ = try await adapter.fetchQuotaSnapshot(); XCTFail("expired token used") }
        catch { XCTAssertEqual(error as? AccountAdapterError, .credentialExpired(details: nil)) }
        let health = await adapter.health
        XCTAssertEqual(health, .credentialExpired)
        XCTAssertEqual(fixture.value { $0.requests.count }, 1) // only the connection profile
    }

    func testExpiredAmbiguousAndMissingAppOfferNoPermissionRemedy() async {
        for mode in 0..<3 {
            let fixture = AppFixture()
            fixture.change {
                if mode == 0 { $0.config = config([cacheKey(): entry(expiry: 0)]) }
                if mode == 1 { $0.config = config([cacheKey(): entry(), cacheKey(org: otherOrg): entry()]) }
                if mode == 2 { $0.presence.app = .absent }
            }
            let resolver = fixture.resolver()
            await resolver.connect()
            _ = try? await resolver.resolve()
            let state = await resolver.connection
            XCTAssertFalse(state.offersConnection)
        }
    }
}

final class ClaudeAppSuppressionTests: XCTestCase {
    private final class Spy: @unchecked Sendable {
        let lock = NSLock()
        var calls: [String] = []
        var getFails = false, setFails = false, restoreFails = false
        var prior = true
        func add(_ call: String) { lock.withLock { calls.append(call) } }
        var operations: ClaudeAppKeychainOperations {
            .init(interaction: { self.add("get"); return (self.getFails ? -1 : 0, self.prior) },
                  setInteraction: { value in
                      self.add("set:\(value)")
                      return (!value && self.setFails) || (value && self.restoreFails) ? -1 : 0
                  }, read: { allowed in self.add("read:\(allowed)"); return .password(password) })
        }
    }
    func testSuppressionSequenceRestoresPriorStateAndClickIsOnlyAllowedRead() {
        for prior in [true, false] {
            let spy = Spy(); spy.prior = prior
            let reader = ClaudeAppSafeStorage(operations: spy.operations)
            XCTAssertEqual(reader.read(allowInteraction: false), .password(password))
            XCTAssertEqual(spy.calls, ["get", "set:false", "read:false", "set:\(prior)"])
        }
        let spy = Spy()
        _ = ClaudeAppSafeStorage(operations: spy.operations).read(allowInteraction: true)
        XCTAssertEqual(spy.calls, ["read:true"])
    }
    func testInteractiveAndBackgroundReadersShareOneLock() {
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let firstDone = DispatchSemaphore(value: 0), secondDone = DispatchSemaphore(value: 0)
        let secondStarted = DispatchSemaphore(value: 0)
        let spy = Spy()
        var operations = spy.operations
        operations.read = { allowed in
            spy.add("read:\(allowed)")
            if !allowed { entered.signal(); _ = release.wait(timeout: .now() + 3) }
            return .password(password)
        }
        let background = ClaudeAppSafeStorage(operations: operations)
        let interactive = ClaudeAppSafeStorage(operations: operations)
        DispatchQueue.global().async {
            _ = background.read(allowInteraction: false); firstDone.signal()
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
        DispatchQueue.global().async {
            secondStarted.signal()
            _ = interactive.read(allowInteraction: true); secondDone.signal()
        }
        XCTAssertEqual(secondStarted.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(secondDone.wait(timeout: .now() + 0.1), .timedOut)
        release.signal()
        XCTAssertEqual(firstDone.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(secondDone.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(spy.calls, ["get", "set:false", "read:false", "set:true", "read:true"])
    }

    func testGetDisableAndRestoreFailuresFailClosed() {
        for mode in 0..<3 {
            let spy = Spy(); spy.getFails = mode == 0; spy.setFails = mode == 1; spy.restoreFails = mode == 2
            XCTAssertEqual(ClaudeAppSafeStorage(operations: spy.operations).read(allowInteraction: false), .unavailable)
            if mode != 2 { XCTAssertFalse(spy.calls.contains("read:false")) }
        }
    }
}
