import Foundation
import KvotarCore

/// Builds the Codex web client the way the app runs it, so the app and the capture test share one
/// composition: the ordinary usage request goes through the capturing wrapper when diagnostics
/// capture is available; the weekly history request has its own fetcher, never wrapped, that
/// follows no redirect (docs/spec/usage-breakdown.md, "Diagnostics").
public enum CodexAdapterComposition {
    public static func webClient(diagnostics: DiagnosticsSink?,
                                 usageFetcher: CodexHTTPFetcher = CodexURLSessionFetcher(),
                                 historyFetcher: CodexHTTPFetcher = CodexURLSessionFetcher.noRedirects(),
                                 tokenProvider: CodexTokenProvider = CodexAuthFileReader())
        -> CodexWhamHTTPClient {
        let usage: CodexHTTPFetcher = diagnostics.map {
            CapturingCodexHTTPFetcher(wrapping: usageFetcher, sink: $0)
        } ?? usageFetcher
        return CodexWhamHTTPClient(fetcher: usage, historyFetcher: historyFetcher,
                                   tokenProvider: tokenProvider)
    }
}
