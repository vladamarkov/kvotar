import Foundation
import KvotarCore

/// Direct `wham/usage` fallback surface consumed by `CodexAccountAdapter` when RPC fails or 429s
/// (Baseline §8.2, §8.3; ARCHITECTURE.md §Data source map). Injected as a protocol so the adapter
/// can be unit-tested with a scripted fake; `CodexWhamHTTPClient` is the live conformance (task
/// Step 10) — passive `~/.codex/auth.json` read, `ChatGPT-Account-Id` header, never-refresh.
///
/// Conformances signal auth failure by throwing `AccountAdapterError.reauthRequired` (401/403,
/// §8.2) so the adapter can map health without inspecting HTTP internals.
public protocol CodexWhamClient: Sendable {
    /// Performs one `wham/usage` fetch and returns the decoded response plus the rate-limit
    /// headers observed on that response (Baseline §9.2 — proactive-slowdown / poll-429 tracking).
    func fetchUsage() async throws -> CodexWhamResult

    /// One weekly history request built from `binding` (docs/spec/usage-breakdown.md, "Whose
    /// history it is"). Never throws: every ending is an outcome.
    func fetchPlanLimitHistory(binding: CodexHistoryBinding) async -> CodexHistoryFetch
}

extension CodexWhamClient {
    /// A client with no history request sends nothing.
    public func fetchPlanLimitHistory(binding: CodexHistoryBinding) async -> CodexHistoryFetch {
        CodexHistoryFetch(outcome: .discarded(reason: "unsupported"), stillValid: { false })
    }
}

/// The proof of the last accepted Codex reading, held by the adapter in memory only: the
/// account it proved, the workspace the sign-in file named, and the fingerprint of that file as
/// it was when the reading was proved. A history request is built from it and from nothing else.
public struct CodexHistoryBinding: Sendable, Equatable {
    public let account: AccountKey
    public let workspaceId: String
    public let fingerprint: CodexSignInFile.Fingerprint
    /// Raised with every new binding, so a request built from an older one is told apart.
    public let serial: Int
    /// How many sign-in changes the adapter had seen in this process when the reading that
    /// proved this binding was taken. Only this count, the proving reading's own, may lift a
    /// refusal marker.
    public let signInChanges: Int

    public init(account: AccountKey, workspaceId: String,
                fingerprint: CodexSignInFile.Fingerprint, serial: Int, signInChanges: Int = 0) {
        self.account = account
        self.workspaceId = workspaceId
        self.fingerprint = fingerprint
        self.serial = serial
        self.signInChanges = signInChanges
    }
}

/// What the coordinator needs of a binding: its serial, and the sign-in change count captured
/// with the reading that proved it.
public struct CodexHistoryProof: Sendable, Equatable {
    public let serial: Int
    public let signInChanges: Int

    public init(serial: Int, signInChanges: Int) {
        self.serial = serial
        self.signInChanges = signInChanges
    }
}

/// How one history request ended, and the check that must still pass when its outcome is
/// accepted: the sign-in file is where it was when the token was read (`CodexSignInIdentity`).
public struct CodexHistoryFetch: Sendable {
    public let outcome: CodexHistoryOutcome
    public let stillValid: @Sendable () -> Bool

    public init(outcome: CodexHistoryOutcome, stillValid: @escaping @Sendable () -> Bool) {
        self.outcome = outcome
        self.stillValid = stillValid
    }
}

/// Rate-limit headers captured on a `wham/usage` response (Baseline §9.2). Field names mirror the
/// generic `X-RateLimit-*` / `Retry-After` convention used elsewhere in the app; the exact header
/// names on this endpoint are unconfirmed (never captured) — parsing is tolerant of absence.
public struct CodexRateLimitHeaders: Sendable, Equatable {
    public let limit: Int?
    public let remaining: Int?
    public let reset: Date?

    public init(limit: Int? = nil, remaining: Int? = nil, reset: Date? = nil) {
        self.limit = limit
        self.remaining = remaining
        self.reset = reset
    }

    public static let empty = CodexRateLimitHeaders()
}

/// One `wham/usage` fetch result: the decoded quota body plus the rate-limit headers observed on
/// the same response.
public struct CodexWhamResult: Sendable, Equatable {
    public let usage: CodexWhamUsage
    public let headers: CodexRateLimitHeaders
    /// The workspace id the request named in `ChatGPT-Account-Id`, nil when the sign-in file had
    /// none. The adapter accepts the reply only when it names the same workspace.
    public let sentWorkspaceId: String?
    /// The fingerprint of the very read of the sign-in file that supplied the request's bearer;
    /// `nil` from a client that does not report it. The adapter binds a web reading to it only
    /// when it equals its own reads before and after the call.
    public let sentFingerprint: CodexSignInFile.Fingerprint?
    /// When the reply came back; nil from a client with no clock. A plan reading is dated by it.
    public var receivedAt: Date?

    public init(usage: CodexWhamUsage, headers: CodexRateLimitHeaders = .empty,
                sentWorkspaceId: String? = nil,
                sentFingerprint: CodexSignInFile.Fingerprint? = nil,
                receivedAt: Date? = nil) {
        self.usage = usage
        self.headers = headers
        self.sentWorkspaceId = sentWorkspaceId
        self.sentFingerprint = sentFingerprint
        self.receivedAt = receivedAt
    }
}
