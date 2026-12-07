import SwiftUI
import KvotarCore

// The usage breakdown's product view, built through the real formatter from synthetic splits:
// the cases a real account may never show (a `<1%` row, a missing figure, a closed week with its
// last meter reading, no weekly total, the no-split line). The names and figures are invented.

enum ProductViewPreviewFixture {
    static let now = Date(timeIntervalSince1970: 1_794_470_400)

    private static var snapshot: QuotaSnapshot {
        QuotaSnapshot(tool: .claude, primaryUsedPct: 20,
                      primaryResetsAt: now.addingTimeInterval(2 * 3600),
                      primaryWindowSeconds: 18_000, secondaryUsedPct: 46,
                      secondaryResetsAt: now.addingTimeInterval(3 * 86_400),
                      rateLimitReached: false, extraUsage: .disabled, planType: "pro")
    }

    private static func row(_ name: String, key: String? = nil, limit: Double?,
                            share: Double? = nil) -> WeeklySplit.Row {
        WeeklySplit.Row(key: key, displayName: name, percentOfLimit: limit,
                        percentOfUsage: share)!
    }

    private static var rows: [WeeklySplit.Row] {
        [row("Claude Code", key: "claude_code", limit: 31, share: 67),
         row("Chats", limit: 11, share: 24), row("Design", limit: 0, share: 2),
         row("Other", limit: nil, share: 7)]
    }

    private static func state(_ split: ProductSplit, period: LocalReportPeriod,
                              view: LocalActivitySection.View? = nil) -> ClaudeDisplayState {
        let evidence = ProductEvidence(account: nil, window: .none, recorded: false)
        let reports = PeriodReports(entries: [:], reading: ReadingSpans(
            reading: 1, spans: [:], validUntil: nil,
            products: [period: ProductResult(split: split, evidence: evidence)]))
        return DisplayFormatter.claude(state: .healthy, snapshot: snapshot, forecast: nil,
                                       period: period, periodReports: reports, view: view,
                                       now: now)
    }

    /// Each case by name, for the previews and the composition snapshots.
    static var all: [(String, ClaudeDisplayState)] {
        let live = ProductSplit.live(.init(rows: rows, weeklyUsedPct: 46,
                                           polledAt: now.addingTimeInterval(-10),
                                           asOf: now.addingTimeInterval(-120)))
        let saved = SQLiteStore.SavedWeeklySplit(
            rows: rows, windowStartedAt: nil, asOf: now.addingTimeInterval(-2 * 86_400 - 25_000),
            readAt: now.addingTimeInterval(-2 * 86_400), weeklyUsedPct: 46)
        let closed = ProductSplit.saved(.init(split: saved, closed: true, lastMeterPct: 48,
                                              lastMeterAt: now.addingTimeInterval(-70_000)))
        let noTotal = ProductSplit.live(.init(rows: rows, weeklyUsedPct: nil,
                                              polledAt: now, asOf: now.addingTimeInterval(-60)))
        return [
            ("product-view-live", state(live, period: .thisWeek)),
            ("product-view-by-project", state(live, period: .thisWeek, view: .project)),
            ("product-view-saved-closed", state(closed, period: .lastWeek)),
            ("product-view-no-total", state(noTotal, period: .thisWeek)),
            ("product-view-no-split", state(.none, period: .thisWeek)),
        ]
    }
}

@MainActor
private func productPreview(_ index: Int) -> some View {
    PopoverView().environmentObject(AppViewModel.previewModel(
        claude: ProductViewPreviewFixture.all[index].1, activeTab: .claude))
}

#Preview("Claude · Usage breakdown by product") { productPreview(0) }
#Preview("Claude · Usage breakdown by project, with the switch") { productPreview(1) }
#Preview("Claude · Last week's saved split, closed") { productPreview(2) }
#Preview("Claude · Split with no weekly total") { productPreview(3) }
#Preview("Claude · Week with no split") { productPreview(4) }
