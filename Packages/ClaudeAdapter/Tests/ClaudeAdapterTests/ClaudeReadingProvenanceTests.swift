import XCTest
import KvotarCore
@testable import ClaudeAdapter

/// The plan fields a Claude reading came with, as each source sent them, with the time that
/// source's answer was read (docs/spec/stops-and-plan-check.md, "The plan on record"). Synthetic
/// fixtures only.
final class ClaudeReadingProvenanceTests: XCTestCase {

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ value: Date) { self.value = value }
        var now: Date { lock.withLock { value } }
        func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
    }

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func adapter(profile: String, tokens: [String] = ["tok"],
                         subscriptionType: String? = nil,
                         clock: Clock) throws -> ClaudeAccountAdapter {
        let fetcher = MockFetcher()
        fetcher.setRoute(ClaudeAccountAdapter.usageURL,
                         StubResponse(data: try fixtureData("usage_healthy")))
        try fetcher.setProfile(.identified(profile))
        return ClaudeAccountAdapter(
            tokenProvider: SequenceTokenProvider(tokens, subscriptionType: subscriptionType),
            fetcher: fetcher, localConfigURL: isolatedConfigURL(), now: { clock.now })
    }

    private func profilePlan(_ snapshot: QuotaSnapshot) throws -> PlanReading {
        try XCTUnwrap(snapshot.provenance.plans.first { $0.source == .claudeProfile })
    }

    func testMaxTeamAndEnterpriseProfilesKeepTheirFieldsAsSent() async throws {
        let clock = Clock(t0)
        let max = try profilePlan(try await adapter(profile: "profile_max", clock: clock)
            .fetchQuotaSnapshot())
        XCTAssertEqual(max, PlanReading(source: .claudeProfile, readAt: t0, pro: false,
                                        max: true, tier: "default_claude_max"))

        let team = try profilePlan(try await adapter(profile: "profile_team", clock: clock)
            .fetchQuotaSnapshot())
        XCTAssertEqual(team, PlanReading(source: .claudeProfile, readAt: t0, pro: false,
                                         max: false, tier: "default_raven",
                                         organizationType: "claude_team"))

        let enterprise = try profilePlan(try await adapter(
            profile: "profile_enterprise_usage_based", clock: clock).fetchQuotaSnapshot())
        XCTAssertEqual(enterprise, PlanReading(
            source: .claudeProfile, readAt: t0, pro: false, max: false,
            tier: "default_claude_zero", seat: "enterprise_usage_based",
            organizationType: "claude_enterprise"))
    }

    /// The reduced word stays what it was; the fields are kept beside it, not in its place.
    func testThePlanWordShownIsUnchanged() async throws {
        let snap = try await adapter(profile: "profile_max", clock: Clock(t0))
            .fetchQuotaSnapshot()
        XCTAssertEqual(snap.planType, "max")
    }

    func testTheCredentialIsASecondPlanReadingReadAtEachPoll() async throws {
        let clock = Clock(t0)
        let a = try adapter(profile: "profile_max", subscriptionType: "max", clock: clock)
        let first = try await a.fetchQuotaSnapshot()
        XCTAssertEqual(first.provenance.plans.map(\.source), [.claudeProfile, .claudeCredential])
        clock.advance(120)
        let second = try await a.fetchQuotaSnapshot()
        let credential = try XCTUnwrap(second.provenance.plans.last)
        XCTAssertEqual(credential, PlanReading(source: .claudeCredential,
                                               readAt: t0 + 120, word: "max"))

        let none = try await adapter(profile: "profile_max", clock: clock).fetchQuotaSnapshot()
        XCTAssertEqual(none.provenance.plans.map(\.source), [.claudeProfile],
                       "no subscriptionType: no credential reading")
    }

    /// A profile reused from memory across an hour keeps the time it was read; the same profile
    /// read again (a new token) is a new reading with its own time, though every field matches.
    func testAReusedProfileKeepsItsTimeAndAFreshIdenticalOneMovesIt() async throws {
        let clock = Clock(t0)
        let a = try adapter(profile: "profile_max", tokens: ["tokA", "tokA", "tokA", "tokB"],
                            clock: clock)
        _ = try await a.fetchQuotaSnapshot()
        clock.advance(120)
        let reused = try await a.fetchQuotaSnapshot()
        XCTAssertEqual(try profilePlan(reused).readAt, t0)
        clock.advance(3_600)
        let overTheHour = try await a.fetchQuotaSnapshot()
        XCTAssertEqual(try profilePlan(overTheHour).readAt, t0, "reused, not read again")
        clock.advance(60)
        let fresh = try await a.fetchQuotaSnapshot()
        XCTAssertEqual(try profilePlan(fresh).readAt, t0 + 3_780)
        XCTAssertEqual(try profilePlan(fresh).tier, try profilePlan(reused).tier)
    }

    /// Moves the clock while the provider answers.
    private final class SlowFetcher: HTTPFetcher, @unchecked Sendable {
        let inner: MockFetcher
        let clock: Clock
        let usageTakes: TimeInterval
        let profileTakes: TimeInterval
        init(_ inner: MockFetcher, clock: Clock, usageTakes: TimeInterval, profileTakes: TimeInterval) {
            self.inner = inner; self.clock = clock
            self.usageTakes = usageTakes; self.profileTakes = profileTakes
        }
        func get(_ url: URL, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
            let answer = try await inner.get(url, headers: headers)
            clock.advance(url.path.hasSuffix("usage") ? usageTakes : profileTakes)
            return answer
        }
    }

    /// The credential is dated when it was read, before the usage call, and the profile when its
    /// answer came back.
    func testTheCredentialIsDatedWhenReadAndTheProfileWhenAnswered() async throws {
        let clock = Clock(t0)
        let mock = MockFetcher()
        mock.setRoute(ClaudeAccountAdapter.usageURL, StubResponse(data: try fixtureData("usage_healthy")))
        try mock.setProfile(.identified("profile_max"))
        let snap = try await ClaudeAccountAdapter(
            tokenProvider: SequenceTokenProvider(["tok"], subscriptionType: "max"),
            fetcher: SlowFetcher(mock, clock: clock, usageTakes: 3, profileTakes: 5),
            localConfigURL: isolatedConfigURL(), now: { clock.now }).fetchQuotaSnapshot()
        XCTAssertEqual(snap.provenance.plans.first { $0.source == .claudeCredential }?.readAt, t0)
        XCTAssertEqual(try profilePlan(snap).readAt, t0 + 8)
    }

    /// After a refused usage call, the credential read again is dated when it was read again.
    func testARetriedCredentialIsDatedWhenItWasReadAgain() async throws {
        let clock = Clock(t0)
        let mock = MockFetcher()
        mock.setRouteSequence(ClaudeAccountAdapter.usageURL, [
            StubResponse(data: Data("{}".utf8), status: 401),
            StubResponse(data: try fixtureData("usage_healthy")),
        ])
        try mock.setProfile(.identified("profile_max"))
        let snap = try await ClaudeAccountAdapter(
            tokenProvider: SequenceTokenProvider(["tokA", "tokB"], subscriptionType: "max"),
            fetcher: SlowFetcher(mock, clock: clock, usageTakes: 3, profileTakes: 0),
            localConfigURL: isolatedConfigURL(), now: { clock.now }).fetchQuotaSnapshot()
        XCTAssertEqual(snap.provenance.plans.first { $0.source == .claudeCredential }?.readAt,
                       t0 + 3)
    }

    func testNoReachedSignalOnClaude() async throws {
        let fetcher = MockFetcher()
        fetcher.setRoute(ClaudeAccountAdapter.usageURL,
                         StubResponse(data: try fixtureData("usage_over_quota_case3")))
        try fetcher.setProfile(.identified("profile_max"))
        let snap = try await ClaudeAccountAdapter(
            tokenProvider: MockTokenProvider(token: "tok"), fetcher: fetcher,
            localConfigURL: isolatedConfigURL()).fetchQuotaSnapshot()
        XCTAssertEqual(snap.rateLimitReached, true)
        XCTAssertEqual(snap.provenance.reachedSignals, [],
                       "Claude's flag is the adapter's own test, not the provider's")
    }

    // MARK: The monthly units as sent

    /// The Enterprise spend reply with its money objects rewritten by `edit`.
    private func enterprise(_ edit: (String) -> String) async throws -> QuotaSnapshot {
        let body = edit(String(decoding: try fixtureData("usage_enterprise_spend"), as: UTF8.self))
        let fetcher = MockFetcher()
        fetcher.setRoute(ClaudeAccountAdapter.usageURL, StubResponse(data: Data(body.utf8)))
        try fetcher.setProfile(.identified("profile_enterprise_usage_based"))
        let at = t0
        return try await ClaudeAccountAdapter(
            tokenProvider: SequenceTokenProvider(["tok"]), fetcher: fetcher,
            localConfigURL: isolatedConfigURL(), now: { at }).fetchQuotaSnapshot()
    }

    /// The limit keeps `USD` and 2 where the reply leaves one out; the provenance keeps only what
    /// both money objects sent.
    func testTheMonthlyUnitsAreKeptAsSent() async throws {
        let both = try await enterprise { $0 }
        XCTAssertEqual(both.provenance.monthlyUnitsSent,
                       MonthlyUnitsSent(currency: "USD", exponent: 2))

        let noCurrency = try await enterprise {
            $0.replacingOccurrences(of: #""currency": "USD", "exponent": 2"#,
                                    with: #""exponent": 2"#)
        }
        XCTAssertEqual(noCurrency.monthlyLimit?.unit, .money(currency: "USD", exponent: 2))
        XCTAssertEqual(noCurrency.provenance.monthlyUnitsSent,
                       MonthlyUnitsSent(currency: nil, exponent: 2))

        let neither = try await enterprise {
            $0.replacingOccurrences(of: #", "currency": "USD", "exponent": 2"#, with: "")
        }
        XCTAssertEqual(neither.monthlyLimit?.unit, .money(currency: "USD", exponent: 2))
        XCTAssertNil(neither.provenance.monthlyUnitsSent)

        let noLimit = try await adapter(profile: "profile_max", clock: Clock(t0))
            .fetchQuotaSnapshot()
        XCTAssertNil(noLimit.monthlyLimit)
        XCTAssertNil(noLimit.provenance.monthlyUnitsSent, "no monthly limit, no units")
    }
}
