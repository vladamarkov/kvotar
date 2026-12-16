import Foundation
import KvotarCore

/// Explore quota — the provider-truth mode (STEP_182 — REV-93 §2.3 / UI Spec §6.3).
///
/// Every other block on this surface reads the local token corpus. This one reads what Claude and
/// Codex themselves said about the account: `QuotaWindowOutcomes.compute` (Core, STEP_181) already
/// folded thirty days of `quota_series` readings into the windows they describe, with each
/// window's own recorded width and an explicit statement of how much of it Kvotar watched. What is
/// left is the display contract — the shape to draw, the sentence above it, the segment breaks and
/// the pinned detail — and none of it is arithmetic SwiftUI is allowed to repeat.
///
/// **The retrospective `% used` exception.** Every live surface in the app shows `% left`
/// (REV-77 / D-97). This chart shows consumption ending at a limit, so its axis and its copy read
/// `% used` and 100 % sits at the top (§6.1). No surface mixes the two, and nothing here prints an
/// unlabeled percentage.
extension HistoryDisplay {

    // MARK: - Vocabulary

    /// The mode's own eyebrow subject.
    static let quotaEyebrowSuffix = "quota windows"
    /// The coverage label §6.3 requires, and the sentence that stops it reading as a claim about
    /// monthly or model allowances — whose per-poll history is not drawn here.
    static let quotaScopeNote =
        "Main account window and weekly limit history. Monthly and model allowances are shown "
        + "live in the popover and have no recorded history here."
    /// The weekly chart's eyebrow. The provider's seven-day limit, drawn week by week.
    static let quotaWeeklyTitle = "Weekly window · % used"
    static let quotaUsedEyebrow = "% used"
    /// The fresh-install state. Since the one-time import of past limit readings, earlier
    /// windows can come from the tools' own records, so the page no longer says they cannot.
    static let quotaFreshInstallMessage =
        "Quota history starts as Kvotar observes provider windows on this Mac."
    /// Where a past reading came from, wherever its detail, hover or spoken value shows.
    static func quotaPastSource(_ source: PastLimitReading.Source) -> String {
        switch source {
        case .codexLog: return "From Codex's own records"
        case .claudeApp: return "From the Claude desktop app's records"
        }
    }
    /// Under the Claude title while the period shown reaches back before Kvotar's first record
    /// of the account, and the account has no past readings.
    static func quotaClaudeHistoryNote(_ start: Date) -> String {
        "Claude limit history starts \(Fmt.monthDay(start)), when Kvotar began watching. "
            + "Claude Code keeps no past limit readings."
    }
    /// The detail row of an own window's past readings, and of a run-out among them.
    static let quotaEarlierReadingsLabel = "Earlier readings"
    static let quotaBeforeWatchingNote = "before Kvotar began watching"
    /// Below `quotaPatternFloor` completed windows. The observed points are still drawn.
    static let quotaSparseNote = "Not enough completed windows to show a pattern yet."
    /// What the empty detail slot says before a point is pinned (STEP_183). Selection is by
    /// click or keyboard — hover previews the same facts but is never the only route (§6.3).
    static let quotaSelectHint = "Select a window to see how it ended."
    /// Written beside the open window's ring. The chart has no legend; the ring names itself.
    static let quotaSoFarLabel = "So far"
    /// The open window's reset row, where the reset has not come yet: the chart ends at now.
    static let quotaResetAfterPeriodNote = "after the period shown"
    /// The context disclaimer under a local-activity row: correlation is all this can be.
    static let quotaLocalContextNote =
        "Local work is shown for context. It does not prove what moved the window."
    /// The strip's eyebrow where its windows do not share one recorded width.
    static let quotaMixedWidthTitle = "Main account window"
    /// Why a run of windows is drawn as separate points rather than a line. Rows written before
    /// migration `v23` carry no width, so they have no defensible start — and without a start
    /// nothing can establish that one window abuts the next. Drawing a line would assert exactly
    /// that (§6.3's interpolation ban), so the points stand alone until the recorded history
    /// catches up.
    static let quotaUnrecordedWidthNote =
        "These windows were recorded before Kvotar stored window widths, so their starts are "
        + "unknown and the points are not joined."
    /// A recovered width remains labelled as reconstructed evidence even though it is safe to
    /// draw. The database row itself is unchanged.
    static let quotaRecoveredWidthNote =
        "Earlier window lengths were recovered from provider evidence."
    static let quotaPartlyRecoveredWidthNote =
        "Earlier window lengths were recovered where provider records identify them. Remaining "
        + "unknown points are not joined."

    /// Completed windows needed before the surface stops saying it has too few. Three, the same
    /// floor `minimumQualifyingCycles` uses next door — one outcome is an anecdote and two are a
    /// pair, whatever they show.
    static let quotaPatternFloor = 3
    /// A completed window at or above this used percentage is worth naming beside the blocks.
    static let quotaHighEndingPct = 80.0

    /// The tolerance around a reset/start boundary is the same endpoint wobble the fold already
    /// treats as noise.
    static var quotaAdjacencyTolerance: TimeInterval { QuotaWindowOutcomes.anchorJitterTolerance }

    // MARK: - Page

    static func quotaPage(_ provider: HistoryExperience.Provider,
                          scope: [HistoryReport.ToolReport],
                          report: HistoryReport,
                          calendar: Calendar = .current) -> HistoryExperience.QuotaPage {
        let eyebrow = "\(providerDisplayName(provider)) · \(quotaEyebrowSuffix)"
        let sections = scope.compactMap { quotaSection($0, report: report, calendar: calendar) }
        guard !sections.isEmpty else {
            return HistoryExperience.QuotaPage(
                eyebrow: eyebrow, scopeNote: quotaScopeNote,
                emptyMessage: quotaFreshInstallMessage)
        }
        return HistoryExperience.QuotaPage(eyebrow: eyebrow, scopeNote: quotaScopeNote,
                                           sections: sections)
    }

    /// One provider's section, or nil where the provider reported no window at all in the period.
    /// **A quiet stretch is an absent section, never a section of zeroes** — nothing here invents
    /// a window the provider never named (REV-93 §2.3).
    ///
    /// Two charts share the section: the weekly window's burn-up, from the report's **overall**
    /// weekly limits (the account's seven-day window, or a main window that is itself a week
    /// wide, which the reader lists there), and the strip of the other main windows. A main
    /// window that is one of the weekly limits is drawn once, as a curve, never twice. Either
    /// chart is absent where the provider has nothing for it. The sentence counts the main
    /// windows, as before.
    static func quotaSection(_ t: HistoryReport.ToolReport,
                             report: HistoryReport,
                             calendar: Calendar = .current) -> HistoryExperience.QuotaSection? {
        // Kvotar's own windows, exactly as before; nil where it has none of its own yet.
        let own = quotaStripWindows(t)
        let ownWeekly = own == nil ? [] : quotaWeeklyWindows(t)
        // What the tool recorded before Kvotar watched: past windows join the charts beside the
        // own ones, marked with their source; dots stand alone.
        let past = t.pastLimits
        let sources = Dictionary(past.windows.map { ($0.outcome.id, $0.source) },
                                 uniquingKeysWith: { first, _ in first })
        let atLastReading = Set(past.windows.filter(\.openWhenWatchingBegan).map(\.outcome.id))
        let strip = ((own ?? []) + past.windows.filter { !$0.isWeekly }.map(\.outcome))
            .sorted { $0.resetsAt < $1.resetsAt }
        let historyNote = t.tool == .claude
            ? past.historyStartsAt.map(quotaClaudeHistoryNote) : nil
        let dots = quotaDots(past, period: report, calendar: calendar)
        guard own != nil || !past.windows.isEmpty || !dots.isEmpty || historyNote != nil else {
            return nil
        }

        let points = strip.map {
            quotaPoint($0, tool: t.tool, report: t, period: report, calendar: calendar,
                       atLastReading: atLastReading, pastSource: sources[$0.id])
        }
        let weekly = (ownWeekly + past.windows.filter(\.isWeekly).map(\.outcome))
            .sorted { $0.resetsAt < $1.resetsAt }
        let drawn = weekly.compactMap { window in
            quotaCurve(window, period: report, calendar: calendar,
                       earlier: past.earlier(for: window.id),
                       source: sources[window.id],
                       atLastReading: atLastReading.contains(window.id))
                .map { (window, $0.curve, $0.sample) }
        }
        let weeklyPoints = drawn.map { window, _, sample in
            quotaPoint(window, tool: t.tool, report: t, period: report, calendar: calendar,
                       placedAt: sample, labelled: false, pastSource: sources[window.id])
        }
        let curves = drawn.map(\.1)
        let completed = t.quotaWindows.sorted { $0.resetsAt < $1.resetsAt }
            .filter { $0.completion != .current }
        let hits = quotaEarlierHits(past, strip: own ?? [], weekly: drawn.map(\.0),
                                    period: report, calendar: calendar)
        let stripDots = dots.filter { $0.chart == .strip }
        let stripTitle: String?
        if !strip.isEmpty {
            stripTitle = "\(quotaSectionWidth(strip)) · \(quotaUsedEyebrow)"
        } else if !stripDots.isEmpty,
                  let grain = DisplayFormatter.windowGrain(
                    seconds: QuotaWindowOutcomes.primaryContractSeconds) {
            stripTitle = "\(grain) windows · \(quotaUsedEyebrow)"
        } else {
            stripTitle = nil
        }
        let hasWeekly = !curves.isEmpty || dots.contains { $0.chart == .weekly }
        return HistoryExperience.QuotaSection(
            provider: t.tool,
            title: t.tool.tabLabel,
            weeklyTitle: hasWeekly ? quotaWeeklyTitle : nil,
            stripTitle: stripTitle,
            summary: own == nil ? nil : quotaSummary(completed),
            sparseNote: own != nil && completed.count < quotaPatternFloor ? quotaSparseNote : nil,
            segments: quotaSegments(strip, tool: t.tool, atLastReading: atLastReading),
            points: points,
            weeklyPoints: weeklyPoints,
            curves: curves,
            ticks: quotaTicks(t, period: report, calendar: calendar),
            valueLabels: quotaValueLabels,
            dayLenses: quotaDayLenses(strip, tool: t.tool, period: report, calendar: calendar,
                                      atLastReading: atLastReading),
            weeklyChartLabel: "\(t.tool.tabLabel) weekly chart",
            stripChartLabel: "\(t.tool.tabLabel) window chart",
            caption: t.accountIdentified ? nil : accountNotIdentifiedCaption,
            historyNote: historyNote,
            dots: dots,
            earlierHits: hits,
            dotsAccessibilityLabels: Dictionary(uniqueKeysWithValues: [
                HistoryExperience.QuotaChart.strip, .weekly,
            ].compactMap { chart in
                quotaDotsAccessibility(past, tool: t.tool,
                                       count: dots.filter { $0.chart == chart }.count)
                    .map { (chart, $0) }
            }))
    }

    // MARK: - Past readings

    /// The past readings placed in no window, one per clock hour on each chart, inside the
    /// period: on the weekly chart the weekly limit's, on the strip the five-hour one's.
    static func quotaDots(_ past: PastLimitHistory, period: HistoryReport,
                          calendar: Calendar) -> [HistoryExperience.QuotaDot] {
        past.dots
            .filter { $0.at >= period.periodStart && $0.at <= period.periodEnd }
            .map { dot in
                let chart: HistoryExperience.QuotaChart = dot.isWeekly ? .weekly : .strip
                return HistoryExperience.QuotaDot(
                    id: "dot-\(dot.isWeekly ? "weekly" : "strip")-\(Int(dot.at.timeIntervalSince1970))",
                    chart: chart,
                    x: quotaX(dot.at, period: period),
                    fraction: dot.usedPct / 100,
                    hoverBody: "**\(quotaStamp(dot.at, calendar: calendar))**\n"
                        + "\(Fmt.percentNumber(dot.usedPct))% used · \(quotaPastSource(dot.source))")
            }
    }

    /// The one line VoiceOver reads for a section's dots: how many and where they came from.
    static func quotaDotsAccessibility(_ past: PastLimitHistory, tool: Tool,
                                       count: Int) -> String? {
        guard count > 0, let source = past.dots.first?.source else { return nil }
        let noun = count == 1 ? "earlier reading" : "earlier readings"
        return "\(tool.tabLabel) · \(count) \(noun) · \(quotaPastSource(source))"
    }

    /// An earlier 100 % in one of the own windows drawn: a diamond at its own time on that
    /// window's chart.
    static func quotaEarlierHits(_ past: PastLimitHistory, strip: [QuotaWindowOutcome],
                                 weekly: [QuotaWindowOutcome], period: HistoryReport,
                                 calendar: Calendar) -> [HistoryExperience.QuotaEarlierHit] {
        let stripIDs = Set(strip.map(\.id)), weeklyIDs = Set(weekly.map(\.id))
        return past.earlier.compactMap { earlier in
            guard let at = earlier.hitLimitAt,
                  at >= period.periodStart, at <= period.periodEnd else { return nil }
            let chart: HistoryExperience.QuotaChart
            if weeklyIDs.contains(earlier.windowID) {
                chart = .weekly
            } else if stripIDs.contains(earlier.windowID) {
                chart = .strip
            } else {
                return nil
            }
            let stamp = quotaStamp(at, calendar: calendar)
            let fact = "\(limitHitLegendLabel) · \(quotaPastSource(earlier.source))"
            return HistoryExperience.QuotaEarlierHit(
                id: "earlier-hit-\(earlier.windowID)", pointID: earlier.windowID, chart: chart,
                x: quotaX(at, period: period),
                hoverBody: "**\(stamp)**\n\(fact)",
                accessibilityLabel: "\(stamp) · \(fact)")
        }
    }

    /// The rows an own window's detail gains from its earlier readings: how many and from where,
    /// and, last, the run-out among them where there was one.
    static func quotaEarlierRows(_ earlier: PastLimitHistory.EarlierReadings?) -> [LabeledRow] {
        guard let earlier, !earlier.readings.isEmpty else { return [] }
        let source = quotaPastSource(earlier.source)
        var rows = [LabeledRow(label: quotaEarlierReadingsLabel,
                               value: "\(earlier.readings.count) · \(source)")]
        if let at = earlier.hitLimitAt {
            rows.append(LabeledRow(
                label: limitHitLegendLabel,
                value: "\(Fmt.monthDay(at)), \(Fmt.clock(at)), \(quotaBeforeWatchingNote) · \(source)"))
        }
        return rows
    }

    /// The provider's overall weekly limits, oldest first — the windows the section draws as
    /// curves. A model allowance is not among them.
    static func quotaWeeklyWindows(_ t: HistoryReport.ToolReport) -> [QuotaWindowOutcome] {
        t.weeklyLimits
            .filter { $0.limit == .overall }
            .map(\.outcome)
            .sorted { $0.resetsAt < $1.resetsAt }
    }

    /// The windows the strip draws, oldest first, or nil where the provider reported no main
    /// window at all — then there is no section. A main window is a curve, not a dot, only when
    /// it is itself the weekly: a five-hour window that shares a reset with the weekly stays on
    /// the strip.
    static func quotaStripWindows(_ t: HistoryReport.ToolReport) -> [QuotaWindowOutcome]? {
        let windows = t.quotaWindows.sorted { $0.resetsAt < $1.resetsAt }
        guard !windows.isEmpty else { return nil }
        let weeklyIDs = Set(quotaWeeklyWindows(t).map(\.id))
        return windows.filter {
            !(weeklyIDs.contains($0.id)
                && $0.windowSeconds == QuotaWindowOutcomes.weeklyContractSeconds)
        }
    }

    /// Every window the section draws — the strip's, then each overall weekly that has a
    /// curve — so a link can only name a window the page can select.
    static func quotaDrawnWindows(_ t: HistoryReport.ToolReport, period: HistoryReport,
                                  calendar: Calendar) -> [QuotaWindowOutcome] {
        guard let strip = quotaStripWindows(t) else { return [] }
        return strip + quotaWeeklyWindows(t).filter {
            quotaCurve($0, period: period, calendar: calendar) != nil
        }
    }

    /// Whether an instant fell inside the window: from its start (its first reading where the
    /// width is unknown) to its **actual** end, which is earlier than the reset where the window
    /// was reset early or withdrawn — after that instant the replacement window holds the time.
    static func quotaWindowHolds(_ window: QuotaWindowOutcome, _ instant: Date) -> Bool {
        let from = window.start ?? window.firstObservedAt
        return instant >= from && instant <= window.endedAt
    }

    /// `5-hour windows` where every window on the strip reported the same width, else the
    /// neutral fallback. The width vocabulary is `DisplayFormatter.windowGrain`'s — the same words
    /// the popover's rows and the block history use, so one width is never called by two names
    /// (the UI Spec's illustrative `7-day windows` would be a second name for `Weekly`).
    static func quotaSectionWidth(_ windows: [QuotaWindowOutcome]) -> String {
        let widths = Set(windows.map { $0.windowSeconds })
        guard widths.count == 1, let only = widths.first,
              let grain = DisplayFormatter.windowGrain(seconds: only) else {
            return quotaMixedWidthTitle
        }
        return "\(grain) windows"
    }

    /// The one factual sentence above a chart (§6.3): counts of **completed** windows only, no
    /// advice and no pattern language. The current window is not in `completed` and therefore
    /// cannot reach any figure here — the exclusion is by input, not by a filter that could be
    /// forgotten.
    ///
    /// The denominator is the windows **seen to the end**: a partly seen window's figure is a
    /// floor, so it can neither hit the limit here nor end above 80 % here — it may have done
    /// either after Kvotar stopped looking. Those windows get their own clause, counted, so the
    /// reader knows how much of the strip the first clause does not cover.
    static func quotaSummary(_ completed: [QuotaWindowOutcome]) -> String {
        let full = completed.filter { $0.completion == .completedFull }
        let partial = completed.filter { $0.completion == .completedPartial }
        var sentence: String
        if full.isEmpty {
            sentence = "No window seen to the end yet."
        } else {
            let blocked = full.filter { $0.hitLimitAt != nil }
            let noun = full.count == 1 ? "window seen to the end" : "windows seen to the end"
            if blocked.isEmpty {
                sentence = full.count == 1
                    ? "The one window seen to the end did not hit the limit."
                    : "None of the \(full.count) \(noun) hit the limit."
            } else {
                sentence = "\(blocked.count) of \(full.count) \(noun) hit the limit."
            }
            let high = full.filter { $0.hitLimitAt == nil && $0.highWaterPct >= quotaHighEndingPct }
            if !high.isEmpty {
                let lead = high.count == 1 ? "One more" : "\(high.count) more"
                sentence += " \(lead) ended at or above \(Fmt.percentNumber(quotaHighEndingPct))% used."
            }
        }
        if !partial.isEmpty {
            sentence += partial.count == 1
                ? " 1 window was only partly seen."
                : " \(partial.count) windows were only partly seen."
        }
        return sentence
    }

    // MARK: - Points

    /// `placedAt` moves the point off its own rule onto a curve's mark (the weekly chart);
    /// `labelled: false` keeps the words off it, because the curve writes its own end label.
    static func quotaPoint(_ window: QuotaWindowOutcome, tool: Tool,
                           report t: HistoryReport.ToolReport,
                           period: HistoryReport,
                           calendar: Calendar = .current,
                           placedAt: HistoryExperience.QuotaSample? = nil,
                           labelled: Bool = true,
                           atLastReading: Set<String> = [],
                           pastSource: PastLimitReading.Source? = nil) -> HistoryExperience.QuotaPoint {
        let kind: HistoryExperience.QuotaPoint.Kind
        switch window.completion {
        case .current: kind = .current
        case .completedFull: kind = .completedFull
        case .completedPartial: kind = .completedPartial
        }
        let used = Fmt.percentNumber(window.highWaterPct)
        let label: String
        switch kind {
        case .completedFull: label = "Ended at \(used)% used"
        case .completedPartial: label = "Reached at least \(used)% used"
        case .current: label = "\(quotaSoFarLabel) \(used)% used"
        }
        let hitLimit = window.hitLimitAt != nil
        let ownPlace = quotaPlace(window, atLastReading: atLastReading)
        let inPlaceLabel: String? = !labelled ? nil : kind == .current
            ? quotaSoFarLabel
            : (hitLimit ? limitHitLegendLabel : nil)
        return HistoryExperience.QuotaPoint(
            id: window.id,
            provider: tool,
            at: window.resetsAt,
            kind: kind,
            hitLimit: hitLimit,
            fraction: placedAt?.fraction ?? window.highWaterPct / 100,
            x: placedAt?.x ?? quotaX(ownPlace, period: period),
            label: label,
            accessibilityValue: quotaAccessibility(window, tool: tool, label: label)
                + (pastSource.map { " · \(quotaPastSource($0))" } ?? ""),
            detail: pastSource.map { quotaPastDetail(window, tool: tool, source: $0) }
                ?? quotaDetail(window, tool: tool, report: t, period: period),
            hoverBody: quotaHoverBody(window, label: label, calendar: calendar)
                + (pastSource.map { " · \(quotaPastSource($0))" } ?? ""),
            inPlaceLabel: inPlaceLabel,
            isPast: pastSource != nil)
    }

    /// The instant a window stands at, on the strip and in the day lens alike. The open window
    /// stands at its last recorded reading, never at now or at a reset that has not come: a
    /// reading is the last thing Kvotar knows about it (the fold's rule, applied to geometry).
    /// An ended window stands at its reset. A past window Kvotar began watching while it was
    /// open (`atLastReading`) stands at its last reading too: its reset came after the records.
    static func quotaPlace(_ window: QuotaWindowOutcome,
                           atLastReading: Set<String> = []) -> Date {
        window.completion == .current || atLastReading.contains(window.id)
            ? window.lastObservedAt : window.resetsAt
    }

    /// The hover card: the window's weekday, date and span in bold, then its result — `**Fri Sep
    /// 18, 9:00 am – 2:00 pm**` over `Ended at 87% used`, with `Hit the limit` where it did. The
    /// open window's head is its last reading (`**Last reading Sun Aug 16, 11:40 am**`), the
    /// instant its ring stands at. The same label the point carries, so the card and the mark
    /// cannot disagree. Formatted in the report's calendar, like the axis under it.
    static func quotaHoverBody(_ window: QuotaWindowOutcome, label: String,
                               calendar: Calendar) -> String {
        let when: String
        if window.completion == .current {
            when = "Last reading \(quotaStamp(window.lastObservedAt, calendar: calendar, weekday: true))"
        } else if let start = window.start {
            when = quotaStampSpan(from: start, to: window.resetsAt, calendar: calendar,
                                  weekday: true)
        } else {
            when = "resets \(quotaStamp(window.resetsAt, calendar: calendar, weekday: true))"
        }
        var result = label
        if window.hitLimitAt != nil { result += " · \(limitHitLegendLabel)" }
        return "**\(when)**\n\(result)"
    }

    /// Where the window's reset sits across the report period, 0…1. Geometry the view multiplies
    /// by a width — never a judgement about the window.
    static func quotaX(_ date: Date, period: HistoryReport) -> Double {
        let span = period.periodEnd.timeIntervalSince(period.periodStart)
        guard span > 0 else { return 0 }
        return date.timeIntervalSince(period.periodStart) / span
    }

    /// The spoken value §6.0 requires: provider, span, width, outcome and block state as plain
    /// text, built from the same parts as the drawn point so the two cannot drift.
    static func quotaAccessibility(_ window: QuotaWindowOutcome, tool: Tool,
                                   label: String) -> String {
        var parts = [tool.tabLabel]
        if let grain = DisplayFormatter.windowGrain(seconds: window.windowSeconds) {
            parts.append("\(grain) window")
        }
        parts.append(quotaSpan(window))
        parts.append(label)
        if window.hitLimitAt != nil { parts.append(limitHitLegendLabel) }
        switch window.ending {
        case .reachedReset: break
        case .earlyReset: parts.append(quotaEndingLabel(.earlyReset))
        case .withdrawn: parts.append(quotaEndingLabel(.withdrawn))
        }
        return parts.joined(separator: " · ")
    }

    /// `Sep 3, 2 pm – 7 pm` inside one day, `Sep 1, 2 pm – Sep 8, 2 pm` across days, and the
    /// reset alone where the width was never recorded — a window with no defensible start gets
    /// no invented one (STEP_181's rule, applied to copy).
    static func quotaSpan(_ window: QuotaWindowOutcome) -> String {
        guard let start = window.start else {
            return "resets \(Fmt.monthDay(window.resetsAt)), \(Fmt.clock(window.resetsAt))"
        }
        let startDay = Fmt.monthDay(start), endDay = Fmt.monthDay(window.resetsAt)
        if startDay == endDay {
            return "\(startDay), \(Fmt.clock(start)) – \(Fmt.clock(window.resetsAt))"
        }
        return "\(startDay), \(Fmt.clock(start)) – \(endDay), \(Fmt.clock(window.resetsAt))"
    }

    static func quotaEndingLabel(_ ending: QuotaWindowOutcome.Ending) -> String {
        switch ending {
        case .reachedReset: return "Reset as reported"
        case .earlyReset: return "Reset early"
        case .withdrawn: return "Withdrawn by the provider"
        }
    }

    // MARK: - Selected-point detail

    /// What a selected point pins under its chart (§6.3). A fact with no defensible value is
    /// **omitted**, never printed as a dash: the row set is the evidence, not a fixed grid.
    static func quotaDetail(_ window: QuotaWindowOutcome, tool: Tool,
                            report t: HistoryReport.ToolReport,
                            period: HistoryReport)
        -> HistoryExperience.QuotaDetail {
        var rows: [LabeledRow] = []
        if let grain = DisplayFormatter.windowGrain(seconds: window.windowSeconds) {
            rows.append(LabeledRow(label: "Width", value: grain))
        }
        let used = Fmt.percentNumber(window.highWaterPct)
        switch window.completion {
        case .completedFull:
            rows.append(LabeledRow(label: "Used", value: "\(used)% used"))
        case .completedPartial:
            rows.append(LabeledRow(label: "Used", value: "At least \(used)% used"))
        case .current:
            rows.append(LabeledRow(label: "Used", value: "\(used)% used so far"))
        }
        rows.append(LabeledRow(label: "Coverage", value: quotaCoverage(window)))
        rows.append(LabeledRow(label: "Reset", value: quotaReset(window, period: period)))

        let local = quotaLocalWork(window, report: t)
        if let local { rows.append(local) }
        rows += quotaEarlierRows(t.pastLimits.earlier(for: window.id))

        return HistoryExperience.QuotaDetail(
            title: "\(tool.tabLabel) · \(quotaSpan(window))",
            rows: rows,
            note: local == nil ? nil : quotaLocalContextNote,
            blockLink: quotaBlockLink(window, tool: tool, report: t))
    }

    /// What a selected past window pins: width, how much was read, coverage and where it came
    /// from. No reset row, no local work and no block link: Kvotar was not watching, and a link
    /// names only a window Kvotar recorded.
    static func quotaPastDetail(_ window: QuotaWindowOutcome, tool: Tool,
                                source: PastLimitReading.Source) -> HistoryExperience.QuotaDetail {
        var rows: [LabeledRow] = []
        if let grain = DisplayFormatter.windowGrain(seconds: window.windowSeconds) {
            rows.append(LabeledRow(label: "Width", value: grain))
        }
        let used = Fmt.percentNumber(window.highWaterPct)
        rows.append(LabeledRow(label: "Used", value: window.completion == .completedFull
                                   ? "\(used)% used" : "At least \(used)% used"))
        rows.append(LabeledRow(label: "Coverage", value: quotaCoverage(window)))
        rows.append(LabeledRow(label: "Source", value: quotaPastSource(source)))
        return HistoryExperience.QuotaDetail(title: "\(tool.tabLabel) · \(quotaSpan(window))",
                                             rows: rows)
    }

    /// How much of the window was watched, and off how many readings. `completedFull` earns its
    /// name two ways — the last reading landed inside `fullObservationTolerance` of the reset, or
    /// the window was seen at the ceiling, which §9.3 monotonicity makes an ending rather than a
    /// floor — so the copy names the reason rather than asserting a uniform one.
    static func quotaCoverage(_ window: QuotaWindowOutcome) -> String {
        let readings = "\(window.observationCount) reading"
            + (window.observationCount == 1 ? "" : "s")
        switch window.completion {
        case .current:
            return "Open now · \(readings)"
        case .completedFull:
            if window.hitLimitAt != nil { return "Seen at the limit · \(readings)" }
            return "Seen to the reset · \(readings)"
        case .completedPartial:
            let gap = window.resetsAt.timeIntervalSince(window.lastObservedAt)
            guard gap > 0 else { return "Partly observed · \(readings)" }
            return "Last seen \(Fmt.span(seconds: Int(gap))) before the reset · \(readings)"
        }
    }

    /// The reset instant, and what actually ended the window where that was not its own reset.
    /// The open window's reset lies beyond the chart's right edge, and the row says so, since
    /// its ring stands at its last reading and nothing on the plot marks the reset.
    static func quotaReset(_ window: QuotaWindowOutcome, period: HistoryReport) -> String {
        let stamp = "\(Fmt.monthDay(window.resetsAt)), \(Fmt.clock(window.resetsAt))"
        switch window.ending {
        case .reachedReset:
            if window.completion == .current, window.resetsAt > period.periodEnd {
                return "\(stamp) · \(quotaResetAfterPeriodNote)"
            }
            return stamp
        case .earlyReset, .withdrawn:
            return "\(stamp) · \(quotaEndingLabel(window.ending).lowercased())"
        }
    }

    /// The local work recorded on the **days this window touched** — a day total, named as one.
    /// A five-hour window sits inside a day, so calling the day's tokens the window's would
    /// overstate it by a factor nobody could check; the label says `that day` / `those days` and
    /// the note beside it says the rest.
    static func quotaLocalWork(_ window: QuotaWindowOutcome,
                               report t: HistoryReport.ToolReport) -> LabeledRow? {
        let from = window.start ?? window.resetsAt
        let to = window.resetsAt
        let days = t.days.enumerated().filter { index, day in
            let end = index + 1 < t.days.count ? t.days[index + 1].start : Date.distantFuture
            return end > from && day.start <= to
        }.map(\.element)
        guard !days.isEmpty else { return nil }
        let tokens = days.reduce(0) { $0 + $1.tokens }
        guard tokens > 0 else { return nil }
        let label = days.count == 1 ? "Local work that day" : "Local work those days"
        let span = days.count == 1
            ? Fmt.monthDay(days[0].start)
            : "\(Fmt.monthDay(days[0].start)) – \(Fmt.monthDay(days[days.count - 1].start))"
        return LabeledRow(label: label, value: "\(Fmt.tokens(tokens)) · \(span)")
    }

    /// The recorded hard block that fired inside this window, where one did. Context, not cause:
    /// the link takes the reader to the investigation, and the copy claims nothing beyond the
    /// coincidence of instants.
    static func quotaBlockLink(_ window: QuotaWindowOutcome, tool: Tool,
                               report t: HistoryReport.ToolReport)
        -> HistoryExperience.RecapLink? {
        // The first counted instant inside the window: a closing of a recorded stop, or an old
        // row. A stop that continued on usage credits throughout links nowhere.
        let instants = t.countedBlocks.flatMap { block in
            block.isRecorded
                ? block.closings.map { (at: $0.startAt, underWay: $0.alreadyUnderWay) }
                : [(at: block.firedAt, underWay: false)]
        }
        guard let mark = instants.sorted(by: { $0.at < $1.at })
            .first(where: { quotaWindowHolds(window, $0.at) }) else { return nil }
        let clock = mark.underWay
            ? "already under way at \(Fmt.clock(mark.at))" : Fmt.clock(mark.at)
        return HistoryExperience.RecapLink(
            label: "Recorded block · \(Fmt.monthDay(mark.at)), \(clock)",
            destination: HistoryDestination(
                mode: .hardBlocks, provider: tool,
                banner: "From quota window · \(tool.tabLabel) · \(quotaSpan(window))"))
    }

    /// The mirror of `quotaBlockLink`: a hard block row's link to the window it fell in, on
    /// Explore quota with that window pinned. The window is found among the ones that page
    /// draws (`quotaDrawnWindows`) by the block's own facts, never by a string: it held the
    /// block's instant (`quotaWindowHolds`, to the window's actual end); where the block's
    /// reset was recovered, its reset is that reset; and where the block's width is known, its
    /// width is that width — both within the fold's jitter, the width being rounded to the
    /// minute — so a five-hour block never points at the weekly it shares a reset with. A block
    /// of unknown width takes the narrowest window holding it. A block whose window is not on
    /// the page carries no link.
    static func blockWindowLink(_ block: HistoryReport.LimitBlock, tool: Tool,
                                report t: HistoryReport.ToolReport, period: HistoryReport,
                                calendar: Calendar) -> HistoryExperience.RecapLink? {
        // A monthly limit has no window on that page.
        guard !block.isMonthly else { return nil }
        let tolerance = Int(quotaAdjacencyTolerance)
        let candidates = quotaDrawnWindows(t, period: period, calendar: calendar).filter { window in
            guard quotaWindowHolds(window, block.firedAt) else { return false }
            if let reset = block.resetAt,
               abs(window.resetsAt.timeIntervalSince(reset)) > quotaAdjacencyTolerance {
                return false
            }
            if let width = block.windowSeconds {
                guard let own = window.windowSeconds, abs(own - width) <= tolerance else {
                    return false
                }
            }
            return true
        }
        guard let window = candidates.min(by: {
            ($0.windowSeconds ?? Int.max) < ($1.windowSeconds ?? Int.max)
        }) else { return nil }
        return HistoryExperience.RecapLink(
            label: "Quota window · \(quotaSpan(window))",
            destination: .quotaWindow(
                provider: tool, id: window.id,
                banner: "From hard block · \(tool.tabLabel) · "
                    + "\(Fmt.monthDay(block.firedAt)), \(blockClock(block))"))
    }

    // MARK: - Date axis

    /// The `% used` gridlines: the limit and the floor solid, the halfway hint faint.
    static let quotaValueLabels: [HistoryExperience.QuotaValueLabel] = [
        .init(fraction: 1, label: "100", prominent: true),
        .init(fraction: 0.5, label: "50", prominent: false),
        .init(fraction: 0, label: "0", prominent: true),
    ]

    /// The date axis of one provider's chart, by x. A labelled tick at each weekly reset of the
    /// provider inside the period — the report's **overall** weekly limits (the account's
    /// seven-day window, or a main window that is itself a week wide), an early ending at its
    /// actual time, twins within the anchor jitter collapsed to one tick; a model allowance's
    /// weekly resets at its own first use and is not the provider's reset — and an unlabelled
    /// tick at every other local midnight. A provider with no weekly reset in the period is
    /// labelled at local Mondays instead, in the same form. Midnights come from the report's
    /// calendar, the one its local days were cut on, so the axis and the day strip cannot
    /// disagree about where a day begins.
    static func quotaTicks(_ t: HistoryReport.ToolReport, period: HistoryReport,
                           calendar: Calendar) -> [HistoryExperience.QuotaAxisTick] {
        let resets = (t.weeklyLimits
            .filter { $0.limit == .overall }
            .map(\.outcome.endedAt)
            + t.pastLimits.windows.filter(\.isWeekly).map(\.outcome.endedAt))
            .filter { $0 >= period.periodStart && $0 <= period.periodEnd }
            .sorted()
        var labelled: [Date] = []
        for reset in resets {
            if let last = labelled.last,
               reset.timeIntervalSince(last) <= quotaAdjacencyTolerance { continue }
            labelled.append(reset)
        }
        let midnights = quotaMidnights(period: period, calendar: calendar)
        if labelled.isEmpty {
            labelled = midnights.filter { calendar.component(.weekday, from: $0) == 2 }
        }
        var ticks = labelled.map {
            HistoryExperience.QuotaAxisTick(
                id: "\(Int($0.timeIntervalSince1970))",
                x: quotaX($0, period: period),
                label: quotaTickLabel($0, calendar: calendar))
        }
        ticks += midnights
            .filter { midnight in !labelled.contains(midnight) }
            .map {
                HistoryExperience.QuotaAxisTick(
                    id: "\(Int($0.timeIntervalSince1970))",
                    x: quotaX($0, period: period), label: nil)
            }
        return ticks.sorted { $0.x < $1.x }
    }

    /// Every local midnight strictly inside the period.
    static func quotaMidnights(period: HistoryReport, calendar: Calendar) -> [Date] {
        var midnights: [Date] = []
        var day = calendar.startOfDay(for: period.periodStart)
        while day < period.periodEnd {
            if day > period.periodStart { midnights.append(day) }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return midnights
    }

    /// `Fri Sep 18` — weekday and date in the report's calendar.
    static func quotaTickLabel(_ date: Date, calendar: Calendar) -> String {
        quotaFormatter("EEE MMM d", calendar: calendar).string(from: date)
    }

    /// `Mon Sep 14, 3:00 pm` in the report's calendar — the clock lowercased as `Fmt.clock`
    /// prints it, so one time never reads two ways on the page.
    static func quotaStamp(_ date: Date, calendar: Calendar, weekday: Bool = true) -> String {
        let day = quotaFormatter(weekday ? "EEE MMM d" : "MMM d", calendar: calendar)
        return "\(day.string(from: date)), \(quotaClock(date, calendar: calendar))"
    }

    /// `Fri Sep 18, 9:00 am – 2:00 pm`, or `Fri Sep 18, 9:00 pm – Sat Sep 19, 2:00 am` across
    /// days — the `quotaSpan` rule, in the report's calendar.
    static func quotaStampSpan(from: Date, to: Date, calendar: Calendar,
                               weekday: Bool = true) -> String {
        let day = quotaFormatter(weekday ? "EEE MMM d" : "MMM d", calendar: calendar)
        let fromDay = day.string(from: from), toDay = day.string(from: to)
        if fromDay == toDay {
            return "\(fromDay), \(quotaClock(from, calendar: calendar)) – "
                + quotaClock(to, calendar: calendar)
        }
        return "\(fromDay), \(quotaClock(from, calendar: calendar)) – \(toDay), "
            + quotaClock(to, calendar: calendar)
    }

    private static func quotaClock(_ date: Date, calendar: Calendar) -> String {
        quotaFormatter("h:mm a", calendar: calendar).string(from: date).lowercased()
    }

    private static func quotaFormatter(_ format: String, calendar: Calendar) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = format
        return f
    }

    // MARK: - Weekly curves

    /// One weekly window as its curve: the readings taken inside the period, oldest first, each
    /// placed by its own time and value; the mark on the first reading at the limit where the
    /// week hit it, else on the last reading; its figure at the end; and the boundary where the
    /// provider ended the week early. A window with no reading inside the period (the fold
    /// always has at least one, but a fixture may not) stands as one sample at its last reading.
    /// Nil only where even that falls outside the period.
    ///
    /// **Thinned to the ends of every flat run.** Kvotar polls every few minutes and the weekly
    /// figure changes slowly, so most of a week's thousands of readings repeat the one before.
    /// A reading is kept when it is the first, the last, or reads differently from the reading
    /// before it or the one after it — both ends of a plateau stay, so a line through the kept
    /// readings runs flat until the value actually moved and never ramps across a stretch where
    /// nothing changed. The mark lands on the same reading, and the chart carries hundreds of
    /// samples instead of tens of thousands. The hover rests on the nearest kept reading: a
    /// reading inside a flat run is not drawn, and the run's ends stand for it. The formatters
    /// are built once per curve for the same reason.
    ///
    /// **Earlier readings** (`earlier`, an own week's past readings) extend the curve to the left
    /// and are marked with their source in the hover; the mark and the figure are still worked
    /// out from Kvotar's own readings only. A past week (`source`) names its source on every
    /// reading.
    static func quotaCurve(_ window: QuotaWindowOutcome, period: HistoryReport,
                           calendar: Calendar,
                           earlier: PastLimitHistory.EarlierReadings? = nil,
                           source: PastLimitReading.Source? = nil,
                           atLastReading: Bool = false)
        -> (curve: HistoryExperience.QuotaCurve, sample: HistoryExperience.QuotaSample)? {
        var readings = quotaThinned(window.readings, period: period)
        if readings.isEmpty,
           window.lastObservedAt >= period.periodStart, window.lastObservedAt <= period.periodEnd {
            readings = [.init(at: window.lastObservedAt, usedPct: window.highWaterPct)]
        }
        guard !readings.isEmpty else { return nil }

        let day = quotaFormatter("EEE MMM d", calendar: calendar)
        let clock = quotaFormatter("h:mm a", calendar: calendar)
        func stamp(_ date: Date) -> String {
            "\(day.string(from: date)), \(clock.string(from: date).lowercased())"
        }
        let weekTail: String
        switch window.ending {
        case .reachedReset: weekTail = "week ending \(stamp(window.endedAt))"
        case .earlyReset, .withdrawn:
            weekTail = "week ending \(stamp(window.endedAt)) · \(quotaEndingLabel(window.ending))"
        }
        func sample(_ reading: QuotaWindowOutcome.Reading,
                    from source: PastLimitReading.Source?) -> HistoryExperience.QuotaSample {
            HistoryExperience.QuotaSample(
                x: quotaX(reading.at, period: period),
                fraction: reading.usedPct / 100,
                hoverBody: "**\(stamp(reading.at))**\n"
                    + "\(Fmt.percentNumber(reading.usedPct))% used · \(weekTail)"
                    + (source.map { " · \(quotaPastSource($0))" } ?? ""))
        }
        let before = earlier.map { quotaThinned($0.readings, period: period) } ?? []
        let samples = before.map { sample($0, from: earlier?.source) }
            + readings.map { sample($0, from: source) }
        let hit = window.hitLimitAt != nil
        // A past week Kvotar began watching while it was open stands at its last reading, as on
        // the strip: that is the figure its words give, and the diamond still says it hit.
        let markIndex = before.count
            + ((hit && !atLastReading ? readings.firstIndex { $0.usedPct >= 100 } : nil)
                ?? readings.count - 1)
        // The figure alone: the ring, the fading, the diamond and the boundary already say what
        // kind of week it was, and the hover and the detail say it in words. Only the open week
        // adds `So far`, because its figure is still moving.
        let figure = "\(Fmt.percentNumber(readings[markIndex - before.count].usedPct))%"
        let endLabel = window.completion == .current ? "\(quotaSoFarLabel) · \(figure)" : figure
        let curve = HistoryExperience.QuotaCurve(
            id: window.id, pointID: window.id, samples: samples,
            faded: window.completion == .completedPartial,
            endLabel: endLabel,
            boundaryX: window.ending == .reachedReset ? nil : quotaX(window.endedAt, period: period),
            markIndex: markIndex)
        return (curve, samples[markIndex])
    }

    /// The readings inside the period, oldest first, thinned to the ends of every flat run.
    static func quotaThinned(_ all: [QuotaWindowOutcome.Reading],
                             period: HistoryReport) -> [QuotaWindowOutcome.Reading] {
        let inPeriod = all
            .filter { $0.at >= period.periodStart && $0.at <= period.periodEnd }
            .sorted { $0.at < $1.at }
        var readings: [QuotaWindowOutcome.Reading] = []
        for (index, reading) in inPeriod.enumerated()
        where index == 0 || index == inPeriod.count - 1
            || reading.usedPct != inPeriod[index - 1].usedPct
            || reading.usedPct != inPeriod[index + 1].usedPct {
            readings.append(reading)
        }
        return readings
    }

    // MARK: - Day lens

    /// A window shorter than this belongs to a local day; a day-wide or wider one does not.
    static let quotaDayLensMaxWidth = 86_400

    /// One lens per local day that has a short window on the strip, oldest first. Each window
    /// stands where it does on the strip — its reset, or the open window's last reading — placed
    /// across its own local day in the report's calendar, the one the axis midnights were cut on,
    /// so the lens and the strip agree on which day a window belongs to. A window of unknown
    /// width is left out: nothing shows it is not a week.
    ///
    /// The figure above a mark is the simplified style the weekly chart uses: the number alone,
    /// `So far` only on the open window, because the dot, its fading, the ring and the diamond
    /// already say what kind of window it was and the detail says it in words.
    ///
    /// The hour ticks stand at the day's own clock hours (`calendar.date(bySettingHour:)`), not
    /// at midnight plus so many hours: on the day the clocks change, 6 am is five or seven hours
    /// after midnight, and the label has to say what the clock said.
    static func quotaDayLenses(_ windows: [QuotaWindowOutcome], tool: Tool, period: HistoryReport,
                               calendar: Calendar,
                               atLastReading: Set<String> = []) -> [HistoryExperience.QuotaDayLens] {
        func quotaPlace(_ window: QuotaWindowOutcome) -> Date {
            HistoryDisplay.quotaPlace(window, atLastReading: atLastReading)
        }
        let short = windows.filter { ($0.windowSeconds ?? quotaDayLensMaxWidth) < quotaDayLensMaxWidth }
        var days: [Date: [QuotaWindowOutcome]] = [:]
        for window in short {
            days[calendar.startOfDay(for: quotaPlace(window)), default: []].append(window)
        }
        let dayID = quotaFormatter("yyyy-MM-dd", calendar: calendar)
        let dayLabel = quotaFormatter("MMM d", calendar: calendar)
        let hourLabel = quotaFormatter("h a", calendar: calendar)
        return days.keys.sorted().compactMap { dayStart in
            guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart),
                  dayEnd > dayStart else { return nil }
            let span = dayEnd.timeIntervalSince(dayStart)
            let members = days[dayStart, default: []].sorted {
                quotaPlace($0) < quotaPlace($1)
            }
            let marks = members.map { window in
                let used = Fmt.percentNumber(window.highWaterPct)
                return HistoryExperience.QuotaDayLens.Mark(
                    id: window.id,
                    x: quotaPlace(window).timeIntervalSince(dayStart) / span,
                    label: window.completion == .current
                        ? "\(quotaSoFarLabel) \(used)%" : "\(used)%")
            }
            var ticks: [HistoryExperience.QuotaAxisTick] = []
            for hour in stride(from: 0, to: 24, by: 3) {
                guard let at = calendar.date(bySettingHour: hour, minute: 0, second: 0,
                                             of: dayStart),
                      at >= dayStart, at < dayEnd else { continue }
                ticks.append(.init(
                    id: "\(Int(at.timeIntervalSince1970))",
                    x: at.timeIntervalSince(dayStart) / span,
                    label: hour % 6 == 0 ? hourLabel.string(from: at).lowercased() : nil))
            }
            ticks.append(.init(id: "\(Int(dayEnd.timeIntervalSince1970))", x: 1,
                               label: hourLabel.string(from: dayEnd).lowercased()))
            let noun = members.count == 1 ? "window" : "windows"
            let title = "\(dayLabel.string(from: dayStart)) · \(members.count) \(noun)"
            return HistoryExperience.QuotaDayLens(
                id: dayID.string(from: dayStart),
                title: title,
                marks: marks,
                ticks: ticks,
                periodRange: quotaX(dayStart, period: period)...quotaX(dayEnd, period: period),
                accessibilityLabel: "\(tool.tabLabel) · \(title)")
        }
    }

    // MARK: - Hover

    /// What the pointer can rest on in one chart: a window's mark on the strip, a recorded
    /// reading on the weekly chart, a past reading's dot, or an earlier run-out's diamond.
    enum QuotaTarget {
        case point(HistoryExperience.QuotaPoint)
        case sample(HistoryExperience.QuotaCurve, Int)
        case dot(HistoryExperience.QuotaDot)
        case hit(HistoryExperience.QuotaEarlierHit)

        var x: Double {
            switch self {
            case .point(let point): return point.x
            case .sample(let curve, let index): return curve.samples[index].x
            case .dot(let dot): return dot.x
            case .hit(let hit): return hit.x
            }
        }
    }

    /// Whatever on the chart is nearest on x. A tie goes to the later one.
    static func quotaNearestTarget(_ section: HistoryExperience.QuotaSection, atX x: Double,
                                   chart: HistoryExperience.QuotaChart) -> QuotaTarget? {
        var targets: [QuotaTarget]
        switch chart {
        case .strip:
            targets = section.points.map(QuotaTarget.point)
        case .weekly:
            targets = section.curves.flatMap { curve in
                curve.samples.indices.map { QuotaTarget.sample(curve, $0) }
            }
        }
        targets += section.earlierHits(on: chart).map(QuotaTarget.hit)
        targets += section.dots(on: chart).map(QuotaTarget.dot)
        let ordered = targets.enumerated().sorted { ($0.element.x, $0.offset) < ($1.element.x, $1.offset) }
        var best: QuotaTarget?
        for (_, target) in ordered where best == nil || abs(target.x - x) <= abs(best!.x - x) {
            best = target
        }
        return best
    }

    /// What the pointer at fraction `x` of one of the section's charts rests on: on the strip the
    /// window nearest on x, ringed at its mark; on the weekly chart the recorded reading nearest
    /// on x, ringed where it was read, naming its week; on either, a past reading's dot or an
    /// earlier run-out's diamond where that is nearer. The cursor snaps to the ring. Nil for a
    /// chart with nothing on it.
    static func quotaHover(_ section: HistoryExperience.QuotaSection, atX x: Double,
                           chart: HistoryExperience.QuotaChart = .strip)
        -> HistoryExperience.QuotaHover? {
        switch quotaNearestTarget(section, atX: x, chart: chart) {
        case nil:
            return nil
        case .point(let point):
            return HistoryExperience.QuotaHover(
                provider: section.provider, chart: .strip, pointID: point.id, cursorX: point.x,
                ringFraction: point.fraction, body: point.hoverBody)
        case .sample(let curve, let index):
            let sample = curve.samples[index]
            return HistoryExperience.QuotaHover(
                provider: section.provider, chart: .weekly, pointID: curve.pointID,
                cursorX: sample.x, ringFraction: sample.fraction, body: sample.hoverBody,
                sampleIndex: index)
        case .dot(let dot):
            return HistoryExperience.QuotaHover(
                provider: section.provider, chart: chart, pointID: dot.id, cursorX: dot.x,
                ringFraction: dot.fraction, body: dot.hoverBody, key: dot.id)
        case .hit(let hit):
            return HistoryExperience.QuotaHover(
                provider: section.provider, chart: chart, pointID: hit.pointID, cursorX: hit.x,
                ringFraction: hit.fraction, body: hit.hoverBody, key: hit.id)
        }
    }

    /// The window nearest on x — what a hover rings and a click selects. On the strip, the
    /// nearest point; on the weekly chart, the week of the nearest reading; an earlier run-out's
    /// diamond, the window it belongs to. Nil where a dot is nearest: it is in no window, so a
    /// click on it selects nothing. A tie goes to the later one.
    static func quotaNearestPoint(_ section: HistoryExperience.QuotaSection, atX x: Double,
                                  chart: HistoryExperience.QuotaChart = .strip)
        -> HistoryExperience.QuotaPoint? {
        switch quotaNearestTarget(section, atX: x, chart: chart) {
        case nil, .dot:
            return nil
        case .point(let point):
            return point
        case .sample(let curve, _):
            return section.weeklyPoints.first { $0.id == curve.pointID }
        case .hit(let hit):
            return (section.points + section.weeklyPoints).first { $0.id == hit.pointID }
        }
    }

    // MARK: - Segments

    /// The runs a chart may draw as one connected series. **Three things break a run** and each
    /// names itself, because a line drawn through any of them would assert continuity the data
    /// does not have (§6.3, REV-64):
    ///
    /// 1. the previous window ended as something other than its own reset;
    /// 2. the reported width changed — including into or out of unknown, since an unknown width
    ///    never borrows a neighbour's (STEP_181);
    /// 3. the windows overlap unexpectedly, or the pause between them is long enough that a whole
    ///    same-width outcome could be missing. A shorter idle pause is normal for rolling windows
    ///    and does not by itself prove missing history (STEP_186).
    ///
    /// Where more than one applies, the recorded discontinuity is named first: it is a fact the
    /// provider gave us, where a gap is only an absence.
    ///
    /// Windows with **no** recorded width stay in one run — they are alike in that respect — but
    /// that run is marked `connects: false`, because nothing can establish they abut. Rule 3 is
    /// therefore unreachable for them, and deliberately so: an absent start proves nothing about
    /// a gap either way.
    static func quotaSegments(_ windows: [QuotaWindowOutcome], tool: Tool,
                              atLastReading: Set<String> = []) -> [HistoryExperience.QuotaSegment] {
        var segments: [HistoryExperience.QuotaSegment] = []
        var run: [QuotaWindowOutcome] = []
        var boundary: String?
        let hasUnknown = windows.contains { $0.widthEvidence == .unknown }
        let hasRecovered = windows.contains {
            $0.widthEvidence == .providerContract || $0.widthEvidence == .recordedChange
        }
        let evidenceNote: String? = switch (hasUnknown, hasRecovered) {
        case (true, true): quotaPartlyRecoveredWidthNote
        case (true, false): quotaUnrecordedWidthNote
        case (false, true): quotaRecoveredWidthNote
        case (false, false): nil
        }

        func close() {
            guard let first = run.first else { return }
            let width = DisplayFormatter.windowGrain(seconds: first.windowSeconds)
            let connects = first.windowSeconds != nil
            segments.append(HistoryExperience.QuotaSegment(
                id: "\(tool.rawValue)-seg-\(segments.count)",
                widthLabel: width.map { "\($0) windows" },
                connects: connects,
                boundaryNote: boundary,
                widthNote: segments.isEmpty ? evidenceNote : nil,
                pointIDs: run.map(\.id),
                // The open window stands at its last reading, not at a reset, so a line to it
                // would join unlike instants; it is never on the line, and nor is a past window
                // that stands at its last reading.
                joinedIDs: connects
                    ? run.filter { $0.completion != .current && !atLastReading.contains($0.id) }
                        .map(\.id)
                    : []))
        }

        for window in windows {
            guard let previous = run.last else {
                run = [window]
                continue
            }
            let reason = quotaBreak(previous: previous, next: window)
            if let reason {
                close()
                boundary = reason
                run = [window]
            } else {
                run.append(window)
            }
        }
        close()
        return segments
    }

    /// Why the run breaks between two consecutive windows, or nil where it does not.
    static func quotaBreak(previous: QuotaWindowOutcome,
                           next: QuotaWindowOutcome) -> String? {
        if previous.ending != .reachedReset { return quotaEndingLabel(previous.ending) }
        if previous.windowSeconds != next.windowSeconds { return "Window width changed" }
        guard let start = next.start, let width = next.windowSeconds else { return nil }
        let gap = start.timeIntervalSince(previous.resetsAt)
        if gap < -quotaAdjacencyTolerance { return "Gap in observation" }
        let couldHideAWindow = TimeInterval(width) - quotaAdjacencyTolerance
        return gap >= couldHideAWindow ? "Gap in observation" : nil
    }
}
