import SwiftUI
import KvotarCore

// The usage breakdown's product view, built through the real formatter from synthetic splits:
// the cases a real account may never show (a `<1%` row, a missing figure, a closed week with its
// last meter reading, no weekly total, the no-split line), and Codex's `Last week` matched to a
// finished week, for the visual check when the live account has no match. The names and figures
// are invented.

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

    private static var codexSnapshot: QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: 9,
                      primaryResetsAt: now.addingTimeInterval(4 * 86_400),
                      primaryWindowSeconds: 604_800, secondaryUsedPct: nil,
                      secondaryResetsAt: nil, rateLimitReached: false, planType: "plus")
    }

    private static func codexState(_ split: ProductSplit,
                                   view: LocalActivitySection.View? = nil) -> CodexDisplayState {
        let evidence = ProductEvidence(account: nil, window: .none, recorded: true)
        let reports = PeriodReports(entries: [:], reading: ReadingSpans(
            reading: 1, spans: [:], validUntil: nil,
            products: [.lastWeek: ProductResult(split: split, evidence: evidence)]))
        return DisplayFormatter.codex(state: .healthy, snapshot: codexSnapshot, forecast: nil,
                                      period: .lastWeek, periodReports: reports, view: view,
                                      now: now)
    }

    /// Codex's `Last week`, matched to a finished week: the products, a `<1%` row and a row
    /// OpenAI sent no figure for; and the same week by project.
    static var codex: [(String, CodexDisplayState)] {
        let end = now.addingTimeInterval(-3 * 86_400 - 9 * 3600)
        let report = CodexWeekReport(
            periodId: "period-synthetic-1", plan: "plus",
            startsAt: end.addingTimeInterval(-604_800), endsAt: end, windowSeconds: 604_800,
            usedBasisPoints: 2_212.4, hasSurfaceGroup: true,
            rows: [.init(key: "cli", basisPoints: 1_530.6),
                   .init(key: "work_web", basisPoints: 641.8),
                   .init(key: "desktop_app", basisPoints: 40),
                   .init(key: "exec", basisPoints: nil)],
            accountingComplete: true, dataAsOf: end.addingTimeInterval(86_400 + 3_600),
            approximate: true, coverageComplete: true, readAt: now)
        let week = ProductSplit.codexLastWeek(.matched(report))
        return [
            ("product-view-codex-last-week", codexState(week)),
            ("product-view-codex-last-week-by-project", codexState(week, view: .project)),
        ]
    }
}

extension ProductViewPreviewFixture {
    /// A live model for Codex's matched `Last week`: the synthetic reading, its spans, its
    /// finished week and a project report, so a click on `By project` or `By product` re-renders
    /// through the real formatter, and the pick carries to Claude's tab. Times are relative to
    /// the moment the preview opens, so the reading never looks expired.
    @MainActor
    static func codexModel(view: LocalActivitySection.View? = nil) -> AppViewModel {
        let now = Date()
        let weekEnd = now.addingTimeInterval(-3 * 86_400 - 9 * 3600)
        let weekStart = weekEnd.addingTimeInterval(-604_800)
        let snapshot = QuotaSnapshot(tool: .codex, primaryUsedPct: 9,
                                     primaryResetsAt: weekEnd.addingTimeInterval(604_800),
                                     primaryWindowSeconds: 604_800, secondaryUsedPct: nil,
                                     secondaryResetsAt: nil, rateLimitReached: false,
                                     planType: "plus")
        let report = CodexWeekReport(
            periodId: "period-synthetic-1", plan: "plus", startsAt: weekStart, endsAt: weekEnd,
            windowSeconds: 604_800, usedBasisPoints: 2_212.4, hasSurfaceGroup: true,
            rows: [.init(key: "cli", basisPoints: 1_530.6),
                   .init(key: "work_web", basisPoints: 641.8),
                   .init(key: "desktop_app", basisPoints: 40),
                   .init(key: "exec", basisPoints: nil)],
            accountingComplete: true, dataAsOf: weekEnd.addingTimeInterval(86_400 + 3_600),
            approximate: true, coverageComplete: true, readAt: now)
        let lastWeek = DateInterval(start: weekStart, end: weekEnd)
        let evidence = ProductEvidence(account: nil, window: .none, recorded: true)
        let spans = ReadingSpans(
            reading: 1, spans: [.lastWeek: .interval(lastWeek)], validUntil: nil,
            products: [.lastWeek: ProductResult(split: ProductSplit.codexLastWeek(.matched(report)),
                                                evidence: evidence)])
        let model = AppViewModel(claudeState: .atRisk, codexState: .healthy, activeTab: .codex)
        model.apply(tool: .codex, snapshot: snapshot,
                    forecast: Forecast(tool: .codex, tier: .fullRunway, runwayMinutes: nil,
                                       burnRatePerMin: nil, isEstimate: false, pollCount: 5),
                    state: .healthy, now: now, readingSpans: spans)
        model.selectPeriod(.lastWeek, tool: .codex, now: now)
        let projects = DailyLocalReport(
            tool: .codex, dayStart: weekStart, readUntil: weekEnd, totalTokens: 1_840_000,
            sessionCount: 6, cacheHitRatio: 0.6,
            projects: [
                DailyLocalReport.Project(name: "/Users/u/synthetic-app", tokens: 1_200_000,
                                         models: [], latestEventAt: weekEnd.addingTimeInterval(-3_600),
                                         value: 1.2),
                DailyLocalReport.Project(name: "/Users/u/synthetic-site", tokens: 640_000,
                                         models: [], latestEventAt: weekEnd.addingTimeInterval(-86_400),
                                         value: 0.6)],
            lastEventAt: weekEnd.addingTimeInterval(-3_600), value: 1.8)
        model.applyPeriodReport(tool: .codex, period: .lastWeek,
                                PeriodReportEntry(state: .read(.available(projects)),
                                                  span: .interval(lastWeek)),
                                now: now)
        if let view { model.selectView(view, now: now) }
        return model
    }
}

@MainActor
private func codexProductPreview(_ index: Int) -> some View {
    PopoverView().environmentObject(
        ProductViewPreviewFixture.codexModel(view: index == 1 ? .project : nil))
}

#Preview("Codex · Last week by product, matched") { codexProductPreview(0) }
#Preview("Codex · Last week by project, with the switch") { codexProductPreview(1) }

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
