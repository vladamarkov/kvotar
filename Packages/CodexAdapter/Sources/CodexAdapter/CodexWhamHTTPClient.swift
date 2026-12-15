import Foundation
import KvotarCore

/// Live `CodexWhamClient` conformance: direct `GET https://chatgpt.com/backend-api/wham/usage`
/// (Baseline §8.2, §5.2; task Step 10).
///
/// Auth is a passive read of `~/.codex/auth.json` via the injected `CodexTokenProvider` —
/// `tokens.access_token` as `Authorization: Bearer`, `tokens.account_id` as `ChatGPT-Account-Id`
/// when present. Never refreshes or writes `auth.json` (CLAUDE.md absolute rules).
///
/// `struct` — holds no mutable state between calls, matching `CodexRPCResponses`'s stateless
/// normalization style; state (health, identity caching) lives in `CodexAccountAdapter`.
public struct CodexWhamHTTPClient: CodexWhamClient {

    static let usageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    /// The weekly history (docs/spec/usage-breakdown.md, "Codex's weekly history").
    static let historyURL =
        URL(string: "https://chatgpt.com/backend-api/wham/usage/plan_limit_history?days=7")!

    private let fetcher: CodexHTTPFetcher
    /// The history request's own fetcher: not wrapped for diagnostics capture, and following no
    /// redirect. Its replies never reach the capture folder.
    private let historyFetcher: CodexHTTPFetcher
    private let tokenProvider: CodexTokenProvider
    /// Dates the reply when it comes back.
    private let clock: @Sendable () -> Date

    public init(
        fetcher: CodexHTTPFetcher = CodexURLSessionFetcher(),
        historyFetcher: CodexHTTPFetcher = CodexURLSessionFetcher.noRedirects(),
        tokenProvider: CodexTokenProvider = CodexAuthFileReader(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.clock = clock
        self.fetcher = fetcher
        self.historyFetcher = historyFetcher
        self.tokenProvider = tokenProvider
    }

    public func fetchUsage() async throws -> CodexWhamResult {
        // One read gives the bearer and the fingerprint of the bytes it came from.
        // `nil` means the file is genuinely absent → setup required. A read that could not be
        // attempted throws `credentialUnreadable`, so it never reaches `DetectionStatus.classify`
        // as "never set up" (STEP_117 / REV-71 §3.2).
        let read = tokenProvider.signInRead()
        switch read.file.status {
        case .unreadable: throw AccountAdapterError.credentialUnreadable("auth.json unreadable")
        case .malformed: throw AccountAdapterError.credentialUnreadable("auth.json malformed")
        case .absent, .present: break
        }
        guard let credential = read.credential else {
            Logger.warning("Codex auth.json token unavailable — entering setup-required mode",
                           component: .codexAccountAdapter)
            throw AccountAdapterError.setupRequired
        }

        var headers = ["Authorization": "Bearer \(credential.accessToken)"]
        if let accountId = credential.accountId {
            headers["ChatGPT-Account-Id"] = accountId
        }

        let (data, response) = try await fetcher.get(Self.usageURL, headers: headers)
        let receivedAt = clock()
        try checkStatus(response, data: data, token: credential.accessToken)

        let usage: CodexWhamUsage
        do {
            usage = try CodexWhamUsage.decode(from: data)
        } catch {
            throw AccountAdapterError.decoding("\(error)")
        }

        return CodexWhamResult(usage: usage, headers: Self.parseRateLimitHeaders(response),
                               sentWorkspaceId: credential.accountId,
                               sentFingerprint: read.file.fingerprint,
                               receivedAt: receivedAt)
    }

    // MARK: - The weekly history request

    /// One `GET …/plan_limit_history?days=7`, built from `binding` alone. One read of the
    /// sign-in file supplies the bearer: when its fingerprint or its workspace is not the
    /// binding's, nothing is sent. The reply is then checked against the file again: a changed
    /// fingerprint discards it. Headers: `Authorization` and `ChatGPT-Account-Id` (the binding's
    /// workspace); the fetcher adds `User-Agent`. No token is refreshed and nothing is written.
    ///
    /// Status: 2xx decodes; 401 and 403 are a refusal; 404 is "no report"; 429 carries
    /// `Retry-After` as sent; a 3xx (never followed), a 5xx, any other status, a timeout and a
    /// body that does not decode are failures with a fixed category. The log line holds the
    /// status, the category and counts, never an id or a figure.
    public func fetchPlanLimitHistory(binding: CodexHistoryBinding) async -> CodexHistoryFetch {
        let read = tokenProvider.signInRead()
        guard read.file.fingerprint == binding.fingerprint,
              case .present(let workspace) = read.file.status, workspace == binding.workspaceId,
              let credential = read.credential, credential.accountId == binding.workspaceId,
              let identity = read.identity else {
            Logger.info("Codex history not sent — sign-in changed", component: .codexAccountAdapter)
            return CodexHistoryFetch(outcome: .discarded(reason: "sign_in_changed"),
                                     stillValid: { false })
        }
        let provider = tokenProvider
        let stillValid: @Sendable () -> Bool = { provider.identityNow() == identity }
        let headers = ["Authorization": "Bearer \(credential.accessToken)",
                       "ChatGPT-Account-Id": binding.workspaceId]

        let outcome: CodexHistoryOutcome
        var status = "—"
        do {
            let (data, response) = try await historyFetcher.get(Self.historyURL, headers: headers)
            status = "\(response.statusCode)"
            outcome = Self.historyOutcome(response, data: data, readAt: Date())
        } catch {
            if error is CancellationError || Task.isCancelled
                || (error as? URLError)?.code == .cancelled {
                outcome = .discarded(reason: "cancelled")
            } else if (error as? URLError)?.code == .timedOut {
                outcome = .failed(category: "timeout")
            } else {
                outcome = .failed(category: "network")
            }
        }
        guard tokenProvider.signInFile().fingerprint == binding.fingerprint else {
            Logger.info("Codex history reply discarded — sign-in changed",
                        component: .codexAccountAdapter, metadata: ["status": status])
            return CodexHistoryFetch(outcome: .discarded(reason: "sign_in_changed"),
                                     stillValid: { false })
        }
        var metadata = ["status": status, "category": outcome.logCategory]
        if case .reply(let reply) = outcome {
            metadata["periods"] = "\(reply.periods.count)"
            metadata["dropped"] = "\(reply.dropped)"
        }
        Logger.info("Codex history request finished", component: .codexAccountAdapter,
                    metadata: metadata)
        return CodexHistoryFetch(outcome: outcome, stillValid: stillValid)
    }

    static func historyOutcome(_ response: HTTPURLResponse, data: Data,
                               readAt: Date) -> CodexHistoryOutcome {
        switch response.statusCode {
        case 200...299:
            guard let reply = try? CodexPlanLimitHistory.decode(data, readAt: readAt) else {
                return .failed(category: "bad_body")
            }
            return .reply(reply)
        case 300...399: return .failed(category: "redirect")
        case 401, 403: return .refused(status: response.statusCode)
        case 404: return .noReport
        case 429: return .rateLimited(retryAfter: retryAfterSeconds(response))
        case 500...599: return .failed(category: "server_error")
        default: return .failed(category: "http_status")
        }
    }

    // MARK: - Status handling (Baseline §8.2, §9.3 — mirrors ClaudeAccountAdapter)

    private func checkStatus(_ response: HTTPURLResponse, data: Data, token: String) throws {
        switch response.statusCode {
        case 200...299:
            return
        case 401, 403:
            Logger.warning("Codex wham/usage rejected token",
                           component: .codexAccountAdapter,
                           metadata: ["status": "\(response.statusCode)"])
            throw AccountAdapterError.reauthRequired
        case 429:
            let rawRetryAfter = Self.retryAfterSeconds(response)
            let retryAfter = rawRetryAfter ?? 120
            Logger.warning("Codex wham/usage poll 429", component: .codexAccountAdapter,
                           metadata: ["retry_after": "\(retryAfter)s"])
            let details = RateLimit429Details(
                statusCode: 429,
                headers: Self.forensicHeaders(response),
                body: Self.redactedBody(data, token: token),
                category: Self.classify429(rawRetryAfter: rawRetryAfter))
            throw AccountAdapterError.rateLimited(retryAfter: retryAfter, details: details)
        default:
            Logger.warning("Codex wham/usage unexpected status",
                           component: .codexAccountAdapter,
                           metadata: ["status": "\(response.statusCode)"])
            throw AccountAdapterError.httpStatus(response.statusCode)
        }
    }

    // MARK: - Header parsing (Baseline §9.2) — header names unconfirmed on this endpoint; tolerant.

    private static func parseRateLimitHeaders(_ response: HTTPURLResponse) -> CodexRateLimitHeaders {
        let limit = intHeader(response, "X-RateLimit-Limit")
        let remaining = intHeader(response, "X-RateLimit-Remaining")
        let reset = intHeader(response, "X-RateLimit-Reset").map {
            Date(timeIntervalSince1970: TimeInterval($0))
        }
        return CodexRateLimitHeaders(limit: limit, remaining: remaining, reset: reset)
    }

    private static func retryAfterSeconds(_ response: HTTPURLResponse) -> Int? {
        intHeader(response, "Retry-After")
    }

    private static func intHeader(_ response: HTTPURLResponse, _ name: String) -> Int? {
        guard let value = response.value(forHTTPHeaderField: name) else { return nil }
        return Int(value.trimmingCharacters(in: .whitespaces))
    }

    // MARK: - 429 forensic capture (§9.5 — R31-4; mirrors ClaudeAccountAdapter)

    private static let maxForensicBodyChars = 4096

    /// Response headers for the forensic row (§9.5), verbatim except any `Authorization` /
    /// `ChatGPT-Account-Id` credential keys (defensively dropped — §10.6).
    private static func forensicHeaders(_ response: HTTPURLResponse) -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            let name = String(describing: key)
            if name.caseInsensitiveCompare("Authorization") == .orderedSame { continue }
            if name.caseInsensitiveCompare("ChatGPT-Account-Id") == .orderedSame { continue }
            out[name] = String(describing: value)
        }
        return out
    }

    /// Redacts the known bearer token and caps length before storage (§10.6). Never write the token.
    private static func redactedBody(_ data: Data, token: String) -> String? {
        guard !data.isEmpty, var body = String(data: data, encoding: .utf8) else { return nil }
        if !token.isEmpty { body = body.replacingOccurrences(of: token, with: "<redacted>") }
        if body.count > maxForensicBodyChars {
            body = String(body.prefix(maxForensicBodyChars)) + "…[truncated]"
        }
        return body
    }

    /// §9.5 `category`, analysis-only (nothing branches on it): absent → unknown; ≤ floor →
    /// transient; else → rate_pressure.
    private static func classify429(rawRetryAfter: Int?) -> String {
        guard let ra = rawRetryAfter else { return "unknown" }
        return TimeInterval(ra) <= PollBackoffPolicy.retryAfterFloor ? "transient" : "rate_pressure"
    }
}
