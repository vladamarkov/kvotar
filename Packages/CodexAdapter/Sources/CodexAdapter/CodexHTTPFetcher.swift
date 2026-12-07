import Foundation

/// Minimal HTTP GET seam over the direct `wham/usage` endpoint (Baseline §8.2). Injected so tests
/// can return fixture bodies with chosen status codes and headers, with no real network — the
/// same pattern as Claude's `HTTPFetcher` (ClaudeAdapter/Seams.swift), duplicated here because
/// `CodexAdapter` cannot import `ClaudeAdapter` (ARCHITECTURE.md §SPM package dependency graph).
public protocol CodexHTTPFetcher: Sendable {
    func get(_ url: URL, headers: [String: String]) async throws -> (Data, HTTPURLResponse)
}

/// Production `CodexHTTPFetcher` over `URLSession`. 10-second request timeout — the wham/usage
/// fallback budget (Baseline §13.3 Timeout chain: "Codex wham/usage fallback — 10s").
public struct CodexURLSessionFetcher: CodexHTTPFetcher {

    private let session: URLSession

    public init(timeout: TimeInterval = 10) {
        self.init(timeout: timeout, protocolClasses: nil)
    }

    /// A fetcher that follows no redirect: a 3xx reply is handed back as it is, and the caller
    /// treats it as a failure. Used by the weekly history request, whose token must reach only
    /// the one address it was meant for.
    public static func noRedirects(timeout: TimeInterval = 10) -> CodexURLSessionFetcher {
        CodexURLSessionFetcher(timeout: timeout, protocolClasses: nil, followsRedirects: false)
    }

    /// One session lives as long as the app and serves whichever account is signed in, so it must
    /// keep nothing of one account for the next: no response cache, no cookies. The request
    /// headers carry the sign-in on every call.
    init(timeout: TimeInterval, protocolClasses: [AnyClass]?, followsRedirects: Bool = true) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.waitsForConnectivity = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        if let protocolClasses { config.protocolClasses = protocolClasses }
        self.session = URLSession(configuration: config,
                                  delegate: followsRedirects ? nil : RefusesRedirects(),
                                  delegateQueue: nil)
    }

    public func get(_ url: URL, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        // Identify honestly (REV-14): never mimic another client to dodge a rate limiter.
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }

    /// `Kvotar/<version>` from the host app bundle (`CFBundleShortVersionString`).
    private static let userAgent =
        "Kvotar/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0")"
}

/// Answers every redirect with "do not follow": the 3xx reply itself completes the task.
private final class RefusesRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
