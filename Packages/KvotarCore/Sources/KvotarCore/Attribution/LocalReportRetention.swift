import Foundation

/// Whether a failed read may keep earlier numbers (docs/spec/usage-breakdown.md, "By project"):
/// only for the same account and the same period. A failed read of one period never shows
/// another period's numbers.
public enum LocalReportRetention {
    /// `previous` when its identity is exactly `requested`, otherwise `nil`. A report with no
    /// identity is never kept by this rule.
    public static func retained(_ previous: DailyLocalReport?,
                                for requested: LocalReportIdentity) -> DailyLocalReport? {
        guard let previous, previous.identity == requested else { return nil }
        return previous
    }
}
