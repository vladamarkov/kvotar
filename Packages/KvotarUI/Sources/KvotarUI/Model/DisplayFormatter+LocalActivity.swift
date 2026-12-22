import Foundation
import KvotarCore

// The Usage breakdown section, by project (docs/spec/usage-breakdown.md, "The section", "By
// project", "The Elsewhere row"), as typed render data. Pure over the selected period's report
// state, today's report (the value rows' only source), the current `LocalAttribution` (for the
// recent rate and the two rolling value horizons), the effective reading and the header's limit
// selection (for the steps and the opening step), the Elsewhere inputs the header fact used to
// read, and an injected clock. Nothing here re-aggregates: every token and dollar figure is a
// report's, and each report reconciles by construction.

extension DisplayFormatter {

    /// The projects shown before `N more projects`.
    static let shownProjectLimit = 5

    /// `state` as far as it is the current local day's: a report (or a kept one) of another day
    /// is not drawn, so yesterday's projects and value never stand under today, and a failure
    /// observed on another day reads as loading until today's first read lands.
    static func todayOnly(_ state: DailyLocalReportState, now: Date) -> DailyLocalReportState {
        let today = LocalDayPolicy.dayStart(now: now, calendar: .current)
        switch state {
        case .available(let report) where report.dayStart != today:
            return .loading
        case .unavailable(_, let failedAt)
            where LocalDayPolicy.dayStart(now: failedAt, calendar: .current) != today:
            // Yesterday's failed read: today's first read is still to come.
            return .loading
        case .unavailable(let retained?, let failedAt) where retained.dayStart != today:
            return .unavailable(retained: nil, failedAt: failedAt)
        default:
            return state
        }
    }

    /// Builds the section for one tool's render. `period` is the reader's pick for this tab
    /// (`nil`: none this session); the shown step falls back to the opening step when the
    /// reading no longer offers it. `snapshot` is the reading the header draws; its expired
    /// windows are degraded here exactly as the header's selection degrades them, so the steps,
    /// the Elsewhere row and the spans read the same windows the header names.
    ///
    /// A held period report is drawn only when its population matches the span the reading on
    /// screen resolves to (`PeriodReports.drawable`); until that span is known, and for a report of
    /// another window, the step reads as loading.
    static func localActivitySection(tool: Tool, report state: DailyLocalReportState?,
                                     attribution: LocalAttribution?, snapshot rawSnapshot: QuotaSnapshot?,
                                     period picked: LocalReportPeriod? = nil,
                                     selection: AccountLimitSelection = .empty,
                                     periodReports: PeriodReports = .empty,
                                     offMachine: WindowAttribution? = nil,
                                     monthlyAttribution: MonthlyAttribution? = nil,
                                     staleAsOf: Date? = nil, retrospective: Bool = false,
                                     view pickedView: LocalActivitySection.View? = nil,
                                     productsEnabled: Bool = true,
                                     now: Date) -> LocalActivitySection {
        let snapshot = rawSnapshot?.degradingExpiredWindows(now: now)
        // Today's report is drawn only for the local day it is now: after midnight, until the
        // new day's read arrives, the step is loading and the value row shows no figure.
        let state = state.map { todayOnly($0, now: now) }
        let period = UsageBreakdownPeriods.selectedStep(picked: picked, selection: selection,
                                                        snapshot: snapshot)
        let steps = UsageBreakdownPeriods.steps(snapshot: snapshot).map {
            LocalActivitySection.Step(period: $0, label: LocalActivitySection.label(for: $0),
                                      isSelected: $0 == period)
        }
        // `Today` keeps its own read, which also feeds the value rows. A five-hour window that has
        // not started is known from the reading itself: nothing is queried for it.
        let shown: LocalPeriodReportState?
        if period == .today {
            shown = .read(state ?? .loading)
        } else if period == .fiveHour, snapshot?.primaryWindowIsUnanchored == true {
            shown = .noSpan(.notStarted)
        } else if let current = periodReports.currentSpan(period, at: now) {
            // The reading on screen resolved this period: a period with no span says why, and a
            // held report is drawn only when it was read for this very span.
            if current.interval == nil {
                shown = .noSpan(current)
            } else {
                shown = periodReports.drawable(period, at: now)?.state
            }
        } else {
            shown = nil
        }
        let currentSpan = period == .today ? nil : periodReports.currentSpan(period, at: now)
        let heldSpan = currentSpan?.interval

        let availability: LocalActivitySection.Availability
        let statusCopy: String?
        let emptyCopy = period == .today ? LocalActivitySection.emptyCopy
                                         : LocalActivitySection.emptyPeriodCopy
        switch shown {
        case nil, .read(.loading)?:
            availability = .loading
            statusCopy = LocalActivitySection.loadingCopy
        case .read(.available(let r))?:
            availability = r.isEmpty ? .empty : .available
            statusCopy = r.isEmpty ? emptyCopy : nil
        case .read(.unavailable(let retained, _))?:
            if let retained {
                availability = .staleRetained(asOf: retained.readAt)
                statusCopy = "As of \(asOfStamp(retained.readAt, now: now)) · couldn’t refresh"
            } else {
                availability = .unavailable
                statusCopy = LocalActivitySection.unavailableCopy
            }
        case .noSpan(.notStarted)?:
            availability = .empty
            statusCopy = LocalActivitySection.emptyPeriodCopy
        case .noSpan(.unknownBounds)?, .noSpan(.lookupFailed)?, .noSpan(.interval)?,
             .noSpan(.assumed)?:
            availability = .unavailable
            statusCopy = LocalActivitySection.unavailableCopy
        }
        let report = shown?.report
        let detailed = period == .today || period == .fiveHour

        // The summary describes the population; on an empty period the summary is nil and the
        // status line says so, so `0 tokens · 0 sessions` is never printed as an observation.
        // The same rule that decides whose sessions the report read.
        let groupedByAccount = AccountKey.localOwner(live: snapshot?.accountKey,
                                                     firstAccount: false,
                                                     ownersAssigned: false) != nil
        var summary: LabeledRow?
        var projects: [LocalActivitySection.ProjectRow] = []
        var moreCount = 0
        var overflow: LocalActivitySection.Overflow?
        if let report, !report.isEmpty {
            summary = LabeledRow(
                label: LocalActivitySection.summaryLabel,
                value: "\(Fmt.tokens(report.totalTokens)) tokens · "
                    + sessionsPhrase(report.sessionCount, tool: tool),
                explanation: .localActivity,
                explanationLive: newestRequestLive(report.lastEventAt, tool: tool, now: now),
                explanationGroupedByAccount: groupedByAccount)
            let picked = report.periodSelection(limit: shownProjectLimit)
            func row(_ project: DailyLocalReport.Project, newest: Bool)
                -> LocalActivitySection.ProjectRow {
                LocalActivitySection.ProjectRow(
                    name: project.name.map(projectName) ?? LocalActivitySection.noProjectName,
                    fullName: project.name,
                    tokens: Fmt.tokens(project.tokens),
                    isMostRecent: newest,
                    models: detailed ? project.models.map {
                        LocalActivitySection.ModelRow(
                            name: $0.model.map(modelDisplayName)
                                ?? LocalActivitySection.unknownModelName,
                            tokens: Fmt.tokens($0.tokens))
                    } : [])
            }
            projects = picked.rows.enumerated().map { index, project in
                row(project, newest: picked.newestIndexInRows == index)
            }
            moreCount = picked.moreCount
            if moreCount > 0 {
                let label = "\(moreCount) more project\(moreCount == 1 ? "" : "s")"
                // The recency marker never moves to a hidden project. Every period, `Today`
                // included, opens the hidden rows in place (docs/spec/history-v2.md, "What goes
                // away").
                overflow = .expands(label: label, hidden: report.projects
                    .dropFirst(picked.rows.count).map { row($0, newest: false) })
            }
        }
        let surfaces = detailed ? surfaceRows(tool: tool, report: report) : []

        // The value rows never follow the period: `Today` is today's own report, the two
        // rolling horizons the existing `estValue` ones (Baseline §15.2). A missing input is `—`.
        let today = state?.report
        let valueRows = [
            LabeledRow(label: "Today", value: today.map { Fmt.dollarValue($0.value) } ?? "—"),
            LabeledRow(label: "7-day",
                       value: attribution.map { Fmt.dollarValue($0.estValue.weekly) } ?? "—"),
            LabeledRow(label: "30-day",
                       value: attribution.map { Fmt.dollarValue($0.estValue.thirtyDay) } ?? "—"),
        ]

        let notStarted = shown == .noSpan(.notStarted)
        let products = productParts(tool: tool, period: period,
                                    products: periodReports.currentProducts(period, at: now),
                                    picked: pickedView, enabled: productsEnabled, now: now)
        let headerDates = breakdownHeaderDates(period: period, span: heldSpan,
                                               weeklyReset: snapshot?.weeklyWindow?.resetsAt)
        let titleCard: String?
        switch period {
        case .thisWeek, .lastWeek:
            titleCard = ExplanationRegistry.breakdownWeekCard(
                period: period, tool: tool, dates: headerDates?.text,
                assumed: currentSpan?.isAssumed == true,
                view: products.viewSwitch == nil ? nil : products.view)
        default:
            titleCard = ExplanationRegistry.breakdownTitleCard(period: period, tool: tool)
        }
        return LocalActivitySection(
            period: period,
            title: LocalActivitySection.title(for: period),
            titleDates: shortWeekDates(period: period, assumed: currentSpan?.isAssumed == true,
                                       span: heldSpan ?? report.map {
                                           DateInterval(start: $0.dayStart,
                                                        end: max($0.dayStart, $0.readUntil))
                                       },
                                       tool: tool,
                                       thisWeekStart: tool == .codex
                                           ? periodReports.currentSpan(.thisWeek, at: now)?
                                               .interval?.start
                                           : nil)?.uppercased(),
            headerDates: headerDates,
            titleCard: titleCard,
            steps: steps,
            availability: availability,
            statusCopy: statusCopy,
            summary: summary,
            sinceLine: period == .thisMonth ? monthSinceLine(snapshot?.monthlyLimit) : nil,
            showsRateRows: detailed,
            recentRate: recentRateValue(attribution, now: now),
            cacheHit: report?.cacheHitRatio.map { Fmt.percent($0 * 100) } ?? "—",
            surfaces: surfaces,
            projects: projects,
            projectsCard: ExplanationRegistry.card(.byProject, tool: tool),
            moreCount: moreCount,
            overflow: overflow,
            elsewhere: notStarted ? nil : elsewhereRow(
                tool: tool, period: period, snapshot: snapshot, offMachine: offMachine,
                monthlyAttribution: monthlyAttribution, stale: staleAsOf != nil,
                retrospective: retrospective),
            valueRows: valueRows,
            valueNote: isOrganizationPlan(snapshot?.planType, tool: tool)
                ? LocalActivitySection.organizationValueNote : LocalActivitySection.valueNote,
            lastEventAt: report?.lastEventAt,
            readAt: report?.readAt,
            groupedByAccount: groupedByAccount,
            view: products.view,
            viewSwitch: products.viewSwitch,
            byProjectCard: products.byProjectCard,
            noSplitLine: products.noSplitLine,
            productView: products.productView)
    }

    /// E-23's live line: the age of the newest request in the period, in the freshness format.
    /// Dropped when the period has no request.
    static func newestRequestLive(_ newest: Date?, tool: Tool, now: Date) -> ExplanationLive {
        ExplanationRegistry.liveLine(
            .localActivity, variant: .live, tool: tool,
            values: ["age": newest.map { Fmt.relativeAge(max(0, now.timeIntervalSince($0))) }],
            missing: .noAttribution)
    }

    /// `3–4 Nov` for a finished week shorter than seven days (a window cut short), from the span
    /// read, which is known from the account's windows even when the local read failed;
    /// `30 Oct–2 Nov` across a month; `nil` for a full recorded week and every other period. An
    /// assumed week (no adjoining record, `LocalPeriodSpan.assumed`) always shows its dates: no
    /// record says the provider's window ran there. Its last date is the end's local day when any
    /// part of that day is inside the span, the day before when the end is exactly at midnight.
    /// A recorded short week takes one second off its end (a Known gap).
    ///
    /// Codex only (Decided 32): a `Last week` that ends more than 60 s before `This week`
    /// starts (`thisWeekStart`, used only to see the gap) also shows its dates. Any Codex week's
    /// last date (`tool`) is found as for an assumed week, adjoining or not, and whether or not
    /// `This week`'s start is known.
    static func shortWeekDates(period: LocalReportPeriod, assumed: Bool = false,
                               span interval: DateInterval?, tool: Tool? = nil,
                               thisWeekStart: Date? = nil) -> String? {
        guard period == .lastWeek, let interval else { return nil }
        let gapped = thisWeekStart.map {
            interval.end < $0.addingTimeInterval(-QuotaSnapshot.resetJitterTolerance)
        } ?? false
        guard assumed || gapped
                || interval.duration < TimeInterval(QuotaSnapshot.weeklyWindowSeconds)
                - QuotaSnapshot.resetJitterTolerance else { return nil }
        let start = interval.start
        let calendar = Calendar.current
        let last: Date
        // Every Codex week (a saved report's dates included) and every assumed week take the
        // half-open last day, so the title names the day of the last request the week counts.
        if assumed || tool == .codex {
            let endDay = calendar.startOfDay(for: interval.end)
            last = max(start, interval.end > endDay
                ? interval.end
                : calendar.date(byAdding: .day, value: -1, to: endDay) ?? endDay)
        } else {
            last = max(start, interval.end.addingTimeInterval(-1))
        }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "d MMM"
        if calendar.isDate(start, inSameDayAs: last) { return day.string(from: last) }
        let sameMonth = calendar.component(.month, from: start)
            == calendar.component(.month, from: last)
        let first = DateFormatter()
        first.locale = Locale(identifier: "en_US_POSIX")
        first.dateFormat = sameMonth ? "d" : "d MMM"
        return "\(first.string(from: start))–\(day.string(from: last))"
    }

    /// The popover header's dates for a week (item 14, hands-on review): the inclusive local
    /// dates of the span the reading on screen resolved, never a calendar week.
    ///
    /// - `This week`: from the span's start (the resolved start: the record's, else the reading's)
    ///   through the weekly quota's known reset, not the open read's end. No reset after the
    ///   start, no dates.
    /// - `Last week`: the span as resolved — recorded, cut short, gapped (Codex) or assumed.
    /// - The last date is the end's local day when any part of that day is inside the span, the
    ///   day before when the end is exactly midnight — the half-open rule the History titles use.
    ///   So a week ending at 9 am on Dec 9 and the week starting then both name Dec 9.
    /// - `nil` for every other period and while the span is not known: nothing is guessed.
    static func breakdownHeaderDates(period: LocalReportPeriod, span: DateInterval?,
                                     weeklyReset: Date?,
                                     calendar: Calendar = .current)
        -> LocalActivitySection.HeaderDates? {
        guard let span else { return nil }
        let start = span.start
        let end: Date
        switch period {
        case .thisWeek:
            guard let weeklyReset, weeklyReset > start else { return nil }
            end = weeklyReset
        case .lastWeek:
            guard span.end > start else { return nil }
            end = span.end
        default:
            return nil
        }
        let endDay = calendar.startOfDay(for: end)
        let last = max(start, end > endDay
            ? end : calendar.date(byAdding: .day, value: -1, to: endDay) ?? endDay)
        func format(_ pattern: String, _ date: Date) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.dateFormat = pattern
            return f.string(from: date)
        }
        if calendar.isDate(start, inSameDayAs: last) {
            return .init(text: format("MMM d", last), spoken: format("MMMM d", last))
        }
        let sameMonth = calendar.isDate(start, equalTo: last, toGranularity: .month)
        let sameYear = calendar.isDate(start, equalTo: last, toGranularity: .year)
        let text = "\(format("MMM d", start))–\(format(sameMonth ? "d" : "MMM d", last))"
        let spoken = sameYear
            ? "\(format("MMMM d", start)) to \(format("MMMM d", last))"
            : "\(format("MMMM d, yyyy", start)) to \(format("MMMM d, yyyy", last))"
        return .init(text: text, spoken: spoken)
    }

    /// `since the limit reset on 1 Nov`: the monthly limit's cycle start, in UTC like the cycle.
    static func monthSinceLine(_ monthly: MonthlyLimit?) -> String? {
        guard let start = monthly?.cycleStart() else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "d MMM"
        return "since the limit reset on \(f.string(from: start))"
    }

    // MARK: The Elsewhere row (docs/spec/usage-breakdown.md, "The Elsewhere row")

    /// The estimate drawn in the period of the window it measures: the window estimate measures
    /// the primary window, so it shows under `5-hour` when that window is five hours wide and
    /// under `This week` when it is a week wide, never both; the monthly amount shows under
    /// `This month`. The rules are the retired header fact's: absent at a measured zero or where
    /// it does not apply (the low-allowance shape, the retrospective grain), `—` when unknown or
    /// stale, a less-than form when a positive figure rounds to zero.
    static func elsewhereRow(tool: Tool, period: LocalReportPeriod, snapshot: QuotaSnapshot?,
                             offMachine: WindowAttribution?,
                             monthlyAttribution: MonthlyAttribution?, stale: Bool,
                             retrospective: Bool) -> LocalActivitySection.ElsewhereRow? {
        guard let snapshot else { return nil }
        switch period {
        case .thisMonth:
            guard let monthly = snapshot.monthlyLimit else { return nil }
            let card = ExplanationRegistry.card(.monthlyOffMachine, tool: tool) ?? ""
            guard let split = monthlyAttribution, !stale else {
                return .init(value: "—", explanation: .monthlyOffMachine, card: card, live: nil)
            }
            guard split.offMachineAmount != 0 else { return nil }
            let amount = split.offMachineAmount > 0 && split.offMachineAmount.rounded() == 0
                ? boundedMonthlyAmount(unit: monthly.unit)
                : "≈\(elsewhereAmount(split.offMachineAmount, unit: monthly.unit))"
            return .init(value: "\(amount) (est.)", explanation: .monthlyOffMachine, card: card,
                         live: nil)
        case .fiveHour, .thisWeek:
            let measured = period == .fiveHour
                ? UsageBreakdownPeriods.primaryIsFiveHour(snapshot)
                : snapshot.primaryWindowSeconds == QuotaSnapshot.weeklyWindowSeconds
            guard measured, snapshot.primaryUsedPct != nil,
                  !snapshot.isLowAllowanceShape, !retrospective else { return nil }
            let unknown = ElsewhereUnknown.row(tool: tool)
            if stale { return unknown }
            guard let split = offMachine else { return unknown }
            guard split.offMachinePct != 0, split.hasUsage else { return nil }
            let pct = Int(split.offMachinePct.rounded())
            return .init(value: pct == 0 ? "<1% of limit (est.)" : "≈\(pct)% of limit (est.)",
                         explanation: .offMachine,
                         card: ExplanationRegistry.card(.offMachine, tool: tool) ?? "",
                         live: ExplanationRegistry.liveLine(
                            .offMachine, variant: .live, tool: tool,
                            values: ["period": period == .fiveHour ? "5-hour" : "weekly"],
                            missing: .noWindow).text)
        case .today, .lastWeek:
            return nil
        }
    }

    /// `$12.40`, or `120 credits` (`1 credit`): credits name their unit on this row.
    static func elsewhereAmount(_ value: Double, unit: QuotaUnit) -> String {
        let amount = monthlyAmount(value, unit: unit)
        guard case .credits = unit else { return amount }
        return amount == "1" ? "1 credit" : "\(amount) credits"
    }

    /// The `—` row and its whole card.
    private enum ElsewhereUnknown {
        static func row(tool: Tool) -> LocalActivitySection.ElsewhereRow {
            .init(value: "—", explanation: .offMachine,
                  card: ExplanationRegistry.liveTemplate(.offMachine, variant: .unknown,
                                                         tool: tool) ?? "",
                  live: nil)
        }
    }

    /// The day's local apps as rows (STEP_197 — UI Spec §REV92 / D-118).
    ///
    /// Two gates, both deliberate. **Codex only:** Claude's collector observes one surface by
    /// construction (`Claude Code`, REV-81), so a row would restate the summary label. **Two or
    /// more:** a single `Desktop 14.4M` under `Codex 14.4M` tells the one-app user — the design
    /// target — nothing they cannot already read on the line above. The report always carries the
    /// full split; this is where the decision not to show it lives.
    ///
    /// The marker goes to the app with the newest observed event, ties broken by rank so two apps
    /// sharing a last event pick deterministically — the same rule `DailyLocalReport.selection`
    /// applies to projects.
    static func surfaceRows(tool: Tool, report: DailyLocalReport?)
        -> [LocalActivitySection.SurfaceRow] {
        guard tool == .codex, let report, report.surfaces.count > 1 else { return [] }
        let newest = report.surfaces.indices.max { a, b in
            let (sa, sb) = (report.surfaces[a], report.surfaces[b])
            if sa.latestEventAt != sb.latestEventAt { return sa.latestEventAt < sb.latestEventAt }
            return a > b   // earlier rank wins a tie, so the max is the lower index
        }
        return report.surfaces.enumerated().map { index, surface in
            LocalActivitySection.SurfaceRow(
                name: surfaceDisplayName(surface.bucket),
                tokens: Fmt.tokens(surface.tokens),
                isMostRecent: index == newest)
        }
    }

    /// The stored bucket as the user sees it. Only `Unknown` is renamed — it is a bucket, not an
    /// app, and `Unknown app` says which of the two it is (STEP_197).
    static func surfaceDisplayName(_ bucket: String) -> String {
        bucket == SurfaceWorkSplit.unknownLabel
            ? LocalActivitySection.unknownSurfaceName : bucket
    }

    /// The recent local rate, current only while the attribution that measured it is younger
    /// than its own 2-minute horizon (`AttributionEngine.rateWindow`). A cached attribution
    /// re-rendered ten minutes later still carries the old number; showing it as current would
    /// claim a rate nothing has measured since (REV-92 §7). An unstamped attribution — fixtures
    /// predating STEP_177 — is age-unknown and reads `—` rather than fresh.
    static func recentRateValue(_ attribution: LocalAttribution?, now: Date) -> String {
        guard let attribution, let rate = attribution.tokensPerMinute,
              let computedAt = attribution.computedAt,
              now.timeIntervalSince(computedAt) <= AttributionEngine.rateWindow
        else { return "—" }
        return "~\(Fmt.tokRate(rate)) tokens/min"
    }

    /// `3 sessions` / `1 session` (Claude), `3 threads` / `1 thread` (Codex — the word the Codex
    /// app uses, as the legacy card already does).
    static func sessionsPhrase(_ count: Int, tool: Tool) -> String {
        let noun = tool == .claude ? "session" : "thread"
        return "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    /// Whether the value note names an organization's spend (UI Spec §REV92): the plan strings
    /// both providers use for a seat someone else pays for. Education is deliberately not here —
    /// a student's plan is their own.
    static func isOrganizationPlan(_ planType: String?, tool: Tool) -> Bool {
        guard let planType else { return false }
        switch planDisplayName(planType, tool: tool) {
        case "Team", "Business", "Enterprise": return true
        default: return false
        }
    }
}
