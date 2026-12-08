import Foundation
import KvotarCore
@testable import KvotarUI

extension PeriodReportEntry {
    /// A held report read for `period`. `span` defaults to the report's own interval, else the
    /// state's no-span reason, else unknown bounds. `snapshot` and `now` name the reading it was
    /// read for, for the reader of the test; the entry carries only its span.
    static func held(_ state: LocalPeriodReportState, _ period: LocalReportPeriod,
                     for snapshot: QuotaSnapshot?, now: Date,
                     span: DateInterval? = nil) -> PeriodReportEntry {
        let read: LocalPeriodSpan
        if let span {
            read = .interval(span)
        } else if let report = state.report {
            read = .interval(DateInterval(start: report.dayStart,
                                          end: max(report.dayStart, report.readUntil)))
        } else if case .noSpan(let reason) = state {
            read = reason
        } else {
            read = .unknownBounds
        }
        return PeriodReportEntry(state: state, span: read)
    }
}

extension AppViewModel {
    /// What the coordinator does for the reading on screen and one read: the reading's span for
    /// `period` is the entry's (added to that reading's spans), then the report is handed over.
    @MainActor
    func deliverPeriodReport(tool: Tool, period: LocalReportPeriod, _ entry: PeriodReportEntry,
                             now: Date) {
        resolveSpan(tool: tool, period: period, entry.span, now: now)
        applyPeriodReport(tool: tool, period: period, entry, now: now)
    }

    /// Adds `span` to the spans of the reading on screen, as the coordinator's resolution would.
    @MainActor
    func resolveSpan(tool: Tool, period: LocalReportPeriod, _ span: LocalPeriodSpan, now: Date) {
        let held = readingSpans(for: tool)
        var spans = held?.spans ?? [:]
        spans[period] = span
        applyReadingSpans(tool: tool, ReadingSpans(reading: held?.reading ?? 0, spans: spans,
                                                   validUntil: held?.validUntil,
                                                   products: held?.products ?? [:]), now: now)
    }

    /// Gives the reading on screen the products `products`, as the coordinator's resolution
    /// would, keeping its spans.
    @MainActor
    func resolveProducts(tool: Tool, _ products: [LocalReportPeriod: ProductSplit],
                         account: AccountKey? = nil, now: Date) {
        let held = readingSpans(for: tool)
        let evidence = ProductEvidence(account: account, window: .none, recorded: false)
        applyReadingSpans(tool: tool, ReadingSpans(
            reading: held?.reading ?? 0, spans: held?.spans ?? [:], validUntil: held?.validUntil,
            products: products.mapValues { ProductResult(split: $0, evidence: evidence) }),
            now: now)
    }
}
