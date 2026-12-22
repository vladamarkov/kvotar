import Foundation

/// Computes a `HistoryReport` from the permanent local corpus (STEP_109). Pure aggregation over
/// existing store reads and the one pricing engine — nothing here waits on the launch backfill
/// sweep, so a first-run window shows whatever has landed so far and fills in on the next reload.
///
/// **Never throws.** A failed query yields an empty section for that tool (rows are independent —
/// the window degrades to fewer rows, never a blank page). The one thing it will not do is
/// fabricate: a `nil` cache ratio stays nil, a missing project stays nil.
public struct HistoryReportReader: Sendable {
    private let store: SQLiteStore
    private let valueEngine: EstimatedValueEngine
    /// Runs once the past readings have been read, before anything is built from them: lets a
    /// test commit an import there.
    var afterPastLimitsReadForTesting: (@Sendable () async -> Void)?

    public init(store: SQLiteStore, valueEngine: EstimatedValueEngine) {
        self.store = store
        self.valueEngine = valueEngine
    }

    /// The last `HistoryReport.periodDays` days ending at `now`, bucketed by week newest-first.
    /// `calendar` decides where a *local* day begins (STEP_116's day strip and STEP_114's 5-hour
    /// day aggregation both need it); injectable so tests are timezone-independent.
    public func report(now: Date = Date(), calendar: Calendar = .current) async -> HistoryReport {
        let periodEnd = now
        let periodStart = now.addingTimeInterval(-TimeInterval(HistoryReport.periodDays) * 86_400)
        var tools: [HistoryReport.ToolReport] = []
        for tool in Tool.allCases {
            tools.append(await toolReport(tool: tool, from: periodStart, until: periodEnd,
                                          calendar: calendar))
        }
        let stamp = await valueEngine.tableStamp()
        return HistoryReport(periodStart: periodStart, periodEnd: periodEnd, tools: tools,
                             pricingVersion: stamp?.version, pricingUpdated: stamp?.updated)
    }

    // MARK: - Limit facts for a date range (docs/spec/history-v2.md)

    /// Each tool's limit facts for `[start, end)`, `end` being the report clock. The whole of one
    /// tool's evidence is read in one transaction (`SQLiteStore.readHistoryEvidence`): the
    /// account's own limits over its whole record, the rest from far enough before `start` that a
    /// window or a stop that ends in the range is read whole; the range then only selects. Never
    /// throws: what could not be read is named in `unread`, never a zero.
    public func limitFacts(from start: Date, until end: Date,
                           calendar: Calendar = .current) async -> [HistoryLimitFacts] {
        var facts: [HistoryLimitFacts] = []
        for tool in Tool.allCases {
            facts.append(await limitFacts(tool: tool, from: start, until: end, calendar: calendar))
        }
        return facts
    }

    func limitFacts(tool: Tool, from start: Date, until end: Date,
                    calendar: Calendar) async -> HistoryLimitFacts {
        await ownedLimitFacts(tool: tool, from: start, until: end, calendar: calendar).facts
    }

    /// The same, with the owner the read's own transaction resolved. A part that fails after the
    /// lookup keeps it; nil where the lookup or the whole transaction failed.
    func ownedLimitFacts(tool: Tool, from start: Date, until end: Date,
                         calendar: Calendar) async -> (facts: HistoryLimitFacts, owner: SQLiteStore.HistoryOwner?) {
        let from = Int(start.timeIntervalSince1970), clock = Int(end.timeIntervalSince1970)
        let settledFrom = min(start, HistoryLimitFacts.longestRangeStart(until: end, calendar: calendar))
        let evidence = try? await store.readHistoryEvidence(
            tool: tool, since: from - HistoryLimitFacts.readAheadSeconds,
            changesSince: Int(settledFrom.timeIntervalSince1970) - HistoryLimitFacts.readAheadSeconds,
            clock: clock)
        return (HistoryLimitFacts.build(tool: tool, from: start, until: end, settledFrom: settledFrom,
                                        evidence: evidence ?? .init()),
                evidence?.owner)
    }

    // MARK: - Work facts for a date range (docs/spec/history-v2.md)

    /// Each tool's work for `[start, end)`: `start` a local midnight, `end` the report clock. One
    /// tool's figures are read in one transaction (`SQLiteStore.readHistoryWork`) and folded by
    /// the popover's own report. Never throws: a tool that could not be read is `isUnread`.
    public func workFacts(from start: Date, until end: Date,
                          calendar: Calendar = .current) async -> [HistoryWorkFacts] {
        var facts: [HistoryWorkFacts] = []
        for tool in Tool.allCases {
            facts.append(await workFacts(tool: tool, from: start, until: end, calendar: calendar))
        }
        return facts
    }

    func workFacts(tool: Tool, from start: Date, until end: Date,
                   calendar: Calendar) async -> HistoryWorkFacts {
        await ownedWorkFacts(tool: tool, from: start, until: end, calendar: calendar).facts
    }

    /// The same, with the owner the read's own transaction resolved: also for a read that failed
    /// after the owner was looked up; nil where the lookup itself failed.
    func ownedWorkFacts(tool: Tool, from start: Date, until end: Date,
                        calendar: Calendar) async -> (facts: HistoryWorkFacts, owner: SQLiteStore.HistoryOwner?) {
        let spans = HistoryWorkFacts.Spans(from: start, until: end, calendar: calendar)
        let read: SQLiteStore.HistoryWorkRead
        do {
            read = try await store.readHistoryWork(tool: tool, period: spans.period, days: spans.days,
                                                   previous: spans.previous)
        } catch {
            let failure = error as? SQLiteStore.HistoryWorkFailure
            Logger.warning("Work facts were not read", component: .sqliteStore,
                           metadata: ["tool": tool.rawValue,
                                      "error": SQLiteStore.errorKind(failure?.underlying ?? error)])
            return (HistoryWorkFacts(tool: tool, start: start, end: end, daysInRange: spans.days.count,
                                     work: nil, recordsFrom: nil, isCovered: false, isUnread: true,
                                     ownerKnown: false), failure?.owner)
        }
        // A read nobody waits for is not priced: the facts are dropped by the caller.
        if Task.isCancelled {
            return (HistoryWorkFacts(tool: tool, start: start, end: end, daysInRange: spans.days.count,
                                     work: nil, recordsFrom: nil, isCovered: false, isUnread: true,
                                     ownerKnown: false), read.history)
        }
        let report = await DailyLocalReportReader.fold(
            tool: tool, read: read.cells, population: DateInterval(start: start, end: max(start, end)),
            valueEngine: valueEngine, quiet: true)
        var approximate = false
        for model in Set(report.projects.flatMap(\.models).map(\.model)) where !approximate {
            approximate = await valueEngine.isPricedAtFallback(model: model, tool: tool)
        }
        return (HistoryWorkFacts.build(tool: tool, from: start, until: end, spans: spans, calendar: calendar,
                                       read: read, report: report, approximate: approximate),
                read.history)
    }

    // MARK: - The History page's facts (docs/spec/history-v2.md, "The page")

    /// How often the page's reads are repeated when an owner changed under them.
    static let pageAttempts = 4

    /// Tests only: run between the limit reads and the work reads of one attempt, and after
    /// both, before the owners are looked up again.
    var betweenPageReadsForTesting: (@Sendable () async -> Void)?
    var afterPageReadsForTesting: (@Sendable () async -> Void)?

    /// Every tool's limit and work facts for `[start, end)` and the price table's stamp, read for
    /// **one account per tool**. The limit read and the work read each look the owner up in
    /// their own transaction; after both, the owner is looked up once more. The facts are
    /// returned only when, for every tool, the three agree. Otherwise the attempt is thrown away
    /// and read again, a bounded number of times; then nil, never a page that mixes two
    /// accounts. Each read must have resolved its owner: one whose lookup failed is read again
    /// like a mismatch. A source that failed after the lookup keeps the owner, and the facts say
    /// that source was not read.
    public func pageFacts(from start: Date, until end: Date,
                          calendar: Calendar = .current) async -> HistoryPageFacts? {
        for _ in 0..<Self.pageAttempts {
            // A read nobody waits for any more is not repeated.
            if Task.isCancelled { return nil }
            var limits: [Tool: HistoryLimitFacts] = [:], work: [Tool: HistoryWorkFacts] = [:]
            var owners: [Tool: [SQLiteStore.HistoryOwner?]] = [:]
            for tool in Tool.allCases {
                // Between the expensive reads: a cancelled attempt stops at the next one.
                if Task.isCancelled { return nil }
                let read = await ownedLimitFacts(tool: tool, from: start, until: end, calendar: calendar)
                limits[tool] = read.facts
                owners[tool, default: []].append(read.owner)
            }
            await betweenPageReadsForTesting?()
            for tool in Tool.allCases {
                if Task.isCancelled { return nil }
                let read = await ownedWorkFacts(tool: tool, from: start, until: end, calendar: calendar)
                work[tool] = read.facts
                owners[tool, default: []].append(read.owner)
            }
            if Task.isCancelled { return nil }
            let stamp = await valueEngine.tableStamp()
            await afterPageReadsForTesting?()
            var oneAccount = true
            for tool in Tool.allCases {
                guard let after = try? await store.historyOwner(tool: tool),
                      owners[tool, default: []].allSatisfy({ $0 == after }) else {
                    oneAccount = false
                    break
                }
            }
            if oneAccount {
                return HistoryPageFacts(limits: limits, work: work, pricesCheckedOn: stamp?.updated)
            }
        }
        return nil
    }

    private func toolReport(tool: Tool, from start: Date, until end: Date,
                            calendar: Calendar) async -> HistoryReport.ToolReport {
        // Whose quota-side rows the whole report reads: one legacy read decision for every
        // section, the weekly recap included (decision record 0006). The live account's rows,
        // plus the rows from before accounts were tracked when it adopted them. When the owner
        // cannot be read, no quota-side row is shown: the rows that name no account could be
        // another account's adopted history.
        let owner = (try? await store.historyOwner(tool: tool)) ?? .undecided
        // Whose sessions every local total reads, decided by the one helper: the live account's
        // own, plus the sessions that name no account when it is the tool's first identified
        // account (not the quota side's adoption mark). With no
        // account proven yet every session of the tool is read; when the owner could not be
        // read, none is.
        let local = owner.localOwner
        let modelTotals = (try? await store.tokenTotalsByModel(tool: tool, since: start, until: end,
                                                               owner: local)) ?? []
        // Each period model row priced on its own through the one engine (STEP_159 — REV-84
        // §5.3): the same per-row formula `value` reduces over, so the list sums to it.
        var modelValues: [HistoryReport.ModelValue] = []
        for totals in modelTotals {
            modelValues.append(HistoryReport.ModelValue(
                model: totals.model, value: await valueEngine.value(for: [totals], tool: tool)))
        }
        // Active-in-period, subagents folded in — the same semantics as the popover's Sessions row.
        let sessions = (try? await store.sessionCount(tool: tool, since: start, owner: local)) ?? 0
        let value = (try? await valueEngine.value(for: tool, from: start, until: end,
                                                  owner: local)) ?? 0

        // Project rows are grouped by `ProjectGrouping` **before** truncation: every stored folder
        // is its own row, and temp/home directories fold into one nil ("no project") row.
        // Grouping after the top-N cut could drop a non-project row whose fold survived.
        let rawProjects = (try? await store.projectTotals(tool: tool, since: start, until: end,
                                                          owner: local)) ?? []
        var grouped: [String?: (sessions: Int, tokens: Int)] = [:]
        for row in rawProjects {
            let key = ProjectGrouping.canonical(row.project)
            let tokens = DisplayedTokens.sum(row.totals, tool: tool)
            let prior = grouped[key] ?? (0, 0)
            grouped[key] = (prior.sessions + row.sessionCount, prior.tokens + tokens)
        }
        let projects = grouped
            .map { HistoryReport.Project(name: $0.key, sessions: $0.value.sessions, tokens: $0.value.tokens) }
            .filter { $0.tokens > 0 }
            .sorted { $0.tokens > $1.tokens }
            .prefix(HistoryReport.topRowLimit)

        // Session values are priced **per event model** (the session-level `model` is display
        // only — pricing at it is the mis-attribution STEP_93 removed), and only for the top N, so
        // this is ≤5 session-scoped queries, not one per session in the corpus.
        let sessionRows = ((try? await store.sessionTotals(tool: tool, since: start, until: end,
                                                           owner: local)) ?? [])
            .map { ($0, DisplayedTokens.sum($0.totals, tool: tool)) }
            .filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }
            .prefix(HistoryReport.topRowLimit)
        var topSessions: [HistoryReport.Session] = []
        for (row, tokens) in sessionRows {
            let byModel = (try? await store.tokenTotalsByModel(
                tool: tool, since: start, until: end, sessionId: row.sessionId,
                owner: local)) ?? []
            let sessionValue = await valueEngine.value(for: byModel, tool: tool)
            // Same grouping as the project rows, so a session's label names the row its
            // tokens were counted under.
            topSessions.append(HistoryReport.Session(
                sessionId: row.sessionId,
                project: ProjectGrouping.canonical(row.project),
                model: row.model,
                lastSeenAt: row.lastSeenAt, tokens: tokens, value: sessionValue))
        }

        let weeks = await weekBuckets(tool: tool, from: start, until: end, owner: local)
        let evidenceFrom = (try? await store.oldestEventDate(tool: tool, owner: local)) ?? nil

        // Events — poll-side evidence, recorded from the day the app starts watching.
        let accountChanges = await accountChanges(tool: tool, from: start, until: end,
                                                  owner: owner)
        // The blocks: the stops of the stop record, worked out by `StopReader` one account at a
        // time, and the old notification rows with no `beside_runs` mark. One list, three uses:
        // the block rows, the count and newest date derived from them, and the strip's blocked
        // days, so the three change source together.
        let hits = (try? await store.limitHits(tool: tool, since: start, until: end,
                                               history: owner)) ?? []
        let oldBlocks = await limitBlocks(tool: tool, hits: hits, owner: owner)
        let runs = (try? await store.stopRecordRuns(tool: tool, since: start,
                                                    history: owner)) ?? []
        let recorded = runs.flatMap { Self.recordedBlocks(runs: $0, from: start, until: end) }
        let limitBlocks = (oldBlocks + recorded).enumerated()
            .sorted { ($0.element.firedAt, $0.offset) < ($1.element.firedAt, $1.offset) }
            .map(\.element)
        let firstRunAt = (try? await store.firstRunAt(tool: tool, history: owner)) ?? nil
        let watchingSince = (try? await store.watchingSince(tool: tool, history: owner)) ?? nil
        // Recorded entries into the four critical states (STEP_158 — REV-84 §3.2). The raw
        // string is typed here, the reader being the owning component; an unfamiliar stored
        // state never matches the query's IN-list, and this guard is the second belt.
        let criticalObservations = ((try? await store.criticalStateEntries(
            tool: tool, since: start, until: end, history: owner)) ?? [])
            .compactMap { entry in
                HistoryReport.CriticalObservation.State(rawValue: entry.toState).map {
                    HistoryReport.CriticalObservation(at: entry.at, state: $0,
                                                      utilizationPct: entry.utilizationPct)
                }
            }
        let workPerPercent = await workPerPercentSeries(
            tool: tool, from: max(start, watchingSince ?? start), until: end, calendar: calendar,
            owner: owner, local: local)
        // One hourly read, two folds: local calendar days (the strip) and local clock hours (the
        // limits chart). Both are Swift-side, because both grains are the caller's calendar's.
        let hourly = (try? await store.hourlyTokenTotalsByModel(tool: tool, since: start,
                                                                until: end, owner: local)) ?? []
        // The day's project rows (STEP_178) — a second bounded hourly read, folded on the same
        // calendar and grouped by the same `ProjectGrouping` rule as the popover's own daily
        // report, so a day here and the popover name a repo the same way (Baseline §15.2: the
        // destination payload is what reconciles the two lists).
        let hourlyProjects = (try? await store.hourlyProjectTotals(tool: tool, since: start,
                                                                   until: end, owner: local)) ?? []
        let days = await dayBuckets(tool: tool, hourly: hourly, hourlyProjects: hourlyProjects,
                                    from: start, until: end, owner: local,
                                    limitHits: limitBlocks.flatMap(\.markedInstants),
                                    calendar: calendar)
        let workByHour = Self.hourProfile(hourly: hourly, tool: tool, calendar: calendar)
        // Provider-observed quota windows (STEP_181/186 — REV-93 §4). One bounded series read plus
        // durable discontinuity facts: three types can end a window early, while a recorded width
        // switch can recover the width of legacy Codex rows on either side. `end` is the report
        // clock, so a window whose reset has not passed classifies as current here and nowhere else.
        // Absence of rows is absence of observation: the fold invents nothing for a period the app
        // did not watch.
        let quotaSeries = (try? await store.quotaSeriesRange(tool: tool, since: start,
                                                             until: end, history: owner)) ?? []
        let quotaBreaks = (try? await store.discontinuityEvents(
            tool: tool, since: start, until: end,
            types: QuotaWindowOutcomes.evidenceEventTypes, history: owner)) ?? []
        let quotaWindows = QuotaWindowOutcomes.compute(
            tool: tool, points: quotaSeries, discontinuities: quotaBreaks, now: end)
        // Weekly limits (STEP_227 — REV-104 §4): the secondary window and every model allowance's
        // weekly, through the same fold. Two more bounded reads; a failure is an empty list.
        let secondarySeries = (try? await store.quotaSeriesSecondaryRange(
            tool: tool, since: start, until: end, history: owner)) ?? []
        let modelLimitRows = (try? await store.modelLimitSeriesRange(
            tool: tool, since: start, until: end, history: owner)) ?? []
        let weeklyLimits = Self.weeklyLimits(
            tool: tool, secondary: secondarySeries, mainWindows: quotaWindows,
            modelRows: modelLimitRows, discontinuities: quotaBreaks, now: end)

        let pastLimits = await pastLimitHistory(
            tool: tool, owner: owner, mainPoints: quotaSeries, mainWindows: quotaWindows,
            secondaryPoints: secondarySeries, weeklyLimits: weeklyLimits,
            tokenHistoryFrom: evidenceFrom, from: start, until: end, calendar: calendar)

        return HistoryReport.ToolReport(
            tool: tool, sessions: sessions,
            totalTokens: DisplayedTokens.total(modelTotals, tool: tool),
            modelTotals: modelTotals,
            cacheHitRatio: CacheHit.ratio(tool: tool, totals: modelTotals),
            value: value,
            projects: Array(projects), topSessions: topSessions,
            weeks: weeks, evidenceFrom: evidenceFrom,
            accountChanges: accountChanges, limitBlocks: limitBlocks,
            watchingSince: watchingSince,
            workPerPercent: workPerPercent, days: days, workByHour: workByHour,
            criticalObservations: criticalObservations, modelValues: modelValues,
            quotaWindows: quotaWindows, weeklyLimits: weeklyLimits,
            accountIdentified: owner.accountIdentified, firstRunAt: firstRunAt,
            pastLimits: pastLimits)
    }

    // MARK: - Past limit readings (docs/spec/stops-and-plan-check.md, "What it feeds")

    /// The past side of Explore quota for the account History shows, and nothing for another
    /// account or for readings with no account. The import's cut is applied again with today's
    /// cutoff, so an account first polled after the import is right by itself. A failed read
    /// shows nothing past, and no sentence.
    func pastLimitHistory(tool: Tool, owner: SQLiteStore.HistoryOwner,
                          mainPoints: [QuotaSeriesPoint], mainWindows: [QuotaWindowOutcome],
                          secondaryPoints: [QuotaSeriesPoint],
                          weeklyLimits: [WeeklyLimitOutcome], tokenHistoryFrom: Date?,
                          from start: Date, until end: Date,
                          calendar: Calendar) async -> PastLimitHistory {
        guard !owner.readsNothing, let live = owner.live,
              let cutoffs = try? await store.pastLimitCutoffs(tool: tool),
              let state = try? await store.readPastLimitState(
                tool: tool, account: live, source: tool == .claude ? .claudeApp : .codexLog)
        else { return .empty }
        // The rows and the done mark come from one transaction: an import committed after it
        // is seen at the next open, whole.
        let readings = state.readings
        let firstOwnRecord = cutoffs.cutoff(for: live)
        await afterPastLimitsReadForTesting?()
        var historyStart: Date?
        if tool == .claude {
            historyStart = PastLimitHistory.claudeHistoryStart(
                importDone: state.importDone, hasPastRows: !readings.isEmpty,
                tokenHistoryFrom: tokenHistoryFrom, firstOwnRecord: firstOwnRecord,
                periodStart: start)
        }
        let own = PastLimitHistory.ownWindows(
            mainPoints: mainPoints, mainWindows: mainWindows,
            secondaryPoints: secondaryPoints, weeklyLimits: weeklyLimits)
        return PastLimitHistory.build(
            tool: tool, readings: readings, firstOwnRecord: firstOwnRecord, own: own,
            from: start, until: end, calendar: calendar, historyStartsAt: historyStart)
    }

    // MARK: - The stop record (docs/spec/stops-and-plan-check.md, "What changes in History")

    /// One account's stops as History's blocks in `[start, end)`. `StopReader` decides; this only
    /// cuts. A period holds each closing that starts in it, and a stop with one or more of them
    /// is one block, cut to those closings. A stop with no closing at all (access stayed open on
    /// usage credits) is a block when it began in the period. Pure.
    static func recordedBlocks(runs: [ReadingRun], from start: Date,
                               until end: Date) -> [HistoryReport.LimitBlock] {
        recordedBlocks(stops: StopReader.stops(runs: runs, now: end), runs: runs, from: start, until: end)
    }

    /// The same from `stops` the reader already gave for `runs` at `end`: nothing is read again.
    static func recordedBlocks(stops: [StopReader.Stop], runs: [ReadingRun], from start: Date,
                               until end: Date) -> [HistoryReport.LimitBlock] {
        let byID = Dictionary(runs.compactMap { run in run.id.map { ($0, run) } },
                              uniquingKeysWith: { first, _ in first })
        return stops.compactMap { stop in
            let closings = stop.closings.map { closing in
                HistoryReport.LimitBlock.Closing(
                    startAt: Date(timeIntervalSince1970: TimeInterval(closing.startAt)),
                    alreadyUnderWay: closing.alreadyUnderWay,
                    limit: closing.named, namedFromSignal: closing.namedFromSignal,
                    length: closing.length)
            }
            let firstRun = stop.runIDs.first.flatMap { byID[$0] }
            let open = firstRun.map { namedLimit($0, kind: stop.kind) }
            let block = HistoryReport.LimitBlock(
                stopStartedAt: Date(timeIntervalSince1970: TimeInterval(stop.startAt)),
                closings: closings,
                limitWhenOpen: open?.limit, openFromSignal: open?.fromSignal ?? true,
                creditsRose: closings.isEmpty && stop.creditsRose)
            return block.sliced(from: start, until: end)
        }
    }

    /// The limit a stop that never closed names: the one spent in its first reading with the
    /// latest reset, by the reader's own rule, among those read inside their own window (none
    /// where every spent one was read after its reset); with none spent, the monthly limit on a
    /// Spend control stop that has one, else the primary window, and `fromSignal` says so.
    static func namedLimit(_ run: ReadingRun, kind: StopReader.Kind)
        -> (limit: StopReader.Limit?, fromSignal: Bool) {
        let account = run.limits.filter { !$0.isModel }
        let limit = { (l: ReadingRun.Limit) in
            StopReader.Limit(slot: l.slot, seconds: l.seconds, reset: l.first.reset)
        }
        let spent = account.filter(\.spent).map(limit)
        if let named = StopReader.latestReset(spent.filter { $0.reset.map { run.firstAt <= $0 } ?? true }) {
            return (named, false)
        }
        if !spent.isEmpty { return (nil, false) }
        let pick = (kind == .spendControl ? account.first { $0.slot == "monthly" } : nil)
            ?? account.first { $0.slot == "primary" }
        return (pick.map(limit), true)
    }

    // MARK: - Weekly limits (STEP_227 — REV-104 §4)

    /// Folds one tool's weekly readings into limit instances, oldest reset first. Pure.
    ///
    /// - The **overall** weekly is the secondary window (Claude's `seven_day`, a Codex plan's
    ///   second window) folded with the seven-day provider contract and the `weekly` breaks only,
    ///   plus any main window that is itself seven days wide — Codex's, on a plan whose only
    ///   window is weekly — taken from `mainWindows` as already folded, never folded twice.
    /// - Each **model** allowance's seven-day window is folded per `(limit_key, window_slot)`.
    ///   No discontinuity facts are recorded for model allowances, so none end one early.
    /// - Five-hour model windows and monthly limits are not weekly limits and are left out.
    static func weeklyLimits(tool: Tool, secondary: [QuotaSeriesPoint],
                             mainWindows: [QuotaWindowOutcome],
                             modelRows: [SQLiteStore.ModelLimitSeriesRow],
                             discontinuities: [SQLiteStore.DiscontinuityRow],
                             now: Date) -> [WeeklyLimitOutcome] {
        let weekly = QuotaWindowOutcomes.weeklyContractSeconds
        let weeklyBreaks = discontinuities.filter { $0.windowType == "weekly" }

        var result = QuotaWindowOutcomes.compute(
            tool: tool, points: secondary, discontinuities: weeklyBreaks, now: now,
            providerContractSeconds: weekly)
            .map { WeeklyLimitOutcome(limit: .overall, outcome: $0) }
        result += mainWindows
            .filter { $0.windowSeconds == weekly }
            .map { WeeklyLimitOutcome(limit: .overall, outcome: $0) }

        let byLimit = Dictionary(grouping: modelRows.filter { $0.windowSeconds == weekly }) {
            "\($0.limitKey)\u{1F}\($0.windowSlot)"
        }
        for rows in byLimit.values {
            guard let key = rows.first?.limitKey else { continue }
            let name = rows.last(where: { $0.limitName != nil })?.limitName
            let points = rows.map {
                QuotaSeriesPoint(polledAt: $0.polledAt, usedPct: $0.usedPct,
                                 resetsAt: $0.resetsAt, windowSeconds: $0.windowSeconds)
            }
            result += QuotaWindowOutcomes.compute(
                tool: tool, points: points, now: now, providerContractSeconds: weekly)
                .map { WeeklyLimitOutcome(limit: .model(key: key, name: name), outcome: $0) }
        }

        // On a shared reset the overall reads before the model limits beneath it.
        func rank(_ w: WeeklyLimitOutcome) -> Int { w.limit == .overall ? 0 : 1 }
        return result.sorted {
            ($0.outcome.resetsAt, rank($0), $0.id) < ($1.outcome.resetsAt, rank($1), $1.id)
        }
    }

    // MARK: - Account changes (REV-73 / D-81 — STEP_121)

    /// Plan changes and the four observable window facts for the period, oldest first — the rows
    /// the *What changed* sub-heading draws, and the days the strip's second marker lands on.
    ///
    /// **Plan rows are collapsed on the way out** (`PlanChangeStability.settled`). The stored rows
    /// are permanent and none of them is deleted; what the collapse withholds is the *claim* that a
    /// pair of names trading places three times or more inside the period was an account changing.
    /// On the dogfood corpus that turns 232 rows into the three real ones.
    ///
    /// `window_demolished` and `limit_changed` are deliberately **not** here: D-81 names the five
    /// kinds this block re-homes, and the withdrawn window is REV-64's own event with its own story.
    /// They stay on the developer surfaces that already print them.
    ///
    /// The rows are `owner`'s, except `account_switched` and the Claude app's
    /// `account_rebound`, which are read for the whole tool: a switch belongs to both accounts it
    /// joins and shows under either, and a reconnect belongs to no one account's readings.
    ///
    /// A reconnect and the switch it led to tell one change: History shows the switch, which
    /// names the account. A reconnect records the account it verified (its key), and the switch
    /// it led to is the first switch after it, before any other reconnect, when that switch
    /// arrives at that account, however long after. A switch to another account first means the
    /// reconnect led to none, and it keeps its own row, as one with no switch after it does. A
    /// reconnect recorded before it named its account is joined by time, as it was then: the
    /// first switch after it within `reboundFoldWindow`.
    func accountChanges(tool: Tool, from start: Date, until end: Date,
                        owner: SQLiteStore.HistoryOwner) async -> [HistoryReport.AccountChange] {
        let switched = HistoryReport.AccountChange.Kind.accountSwitched.rawValue
        let rebound = HistoryReport.AccountChange.Kind.accountRebound.rawValue
        let toolWide = [switched, rebound]
        let owned = (try? await store.discontinuityEvents(
            tool: tool, since: start, until: end,
            types: HistoryReport.AccountChange.Kind.allCases.map(\.rawValue)
                .filter { !toolWide.contains($0) },
            history: owner)) ?? []
        let changes = owner.readsNothing ? [] : (try? await store.discontinuityEvents(
            tool: tool, since: start, until: end, types: toolWide)) ?? []
        // A switch row holds account keys. The name shown is the arrived-at account's own email
        // and plan, read from its row in `known_accounts`.
        let known = changes.contains { $0.eventType == switched }
            ? (try? await store.knownAccounts(tool: tool)) ?? [] : []
        return Self.accountChanges(owned: owned, toolWide: changes, known: known)
    }

    /// The changes of the rows read, worked out as `accountChanges(tool:from:until:owner:)`
    /// says. Pure: plan names are settled over the rows given, so a caller that shows a part of
    /// them settles first and cuts after.
    static func accountChanges(owned: [SQLiteStore.DiscontinuityRow],
                               toolWide changes: [SQLiteStore.DiscontinuityRow],
                               known accounts: [SQLiteStore.KnownAccount]) -> [HistoryReport.AccountChange] {
        let switched = HistoryReport.AccountChange.Kind.accountSwitched.rawValue
        let rebound = HistoryReport.AccountChange.Kind.accountRebound.rawValue
        // Both reads are oldest first; the merge keeps that order (a stable sort by time).
        let merged = (owned + changes).enumerated()
            .sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }
            .map(\.element)
        let rows = merged.enumerated().filter { index, row in
            guard row.eventType == rebound else { return true }
            let next = merged[(index + 1)...].prefix { $0.eventType != rebound }
                .first { $0.eventType == switched }
            let switchFollows: Bool
            if let account = row.newValue {
                switchFollows = next?.newValue == account
            } else {
                switchFollows = next
                    .map { $0.at.timeIntervalSince(row.at) <= Self.reboundFoldWindow } ?? false
            }
            return !switchFollows
        }.map(\.element)
        let plans = PlanChangeStability.settled(
            rows.filter { $0.eventType == HistoryReport.AccountChange.Kind.planChanged.rawValue }
                .map { PlanTransition(at: $0.at, from: $0.oldValue, to: $0.newValue) })
        let kept = Set(plans.map(\.at))
        let known = Dictionary(uniqueKeysWithValues: accounts.map { ($0.key.rawValue, $0) })
        return rows.compactMap { row in
            guard let kind = HistoryReport.AccountChange.Kind(rawValue: row.eventType) else {
                return nil
            }
            // A collapsed plan row keeps its instant, so identity by instant is enough — and two
            // plan rows at the same second would be the same disagreement anyway.
            if kind == .planChanged, !kept.contains(row.at) { return nil }
            let account = kind == .accountSwitched ? row.newValue.flatMap { known[$0] } : nil
            return HistoryReport.AccountChange(at: row.at, kind: kind, windowType: row.windowType,
                                               oldValue: row.oldValue, newValue: row.newValue,
                                               email: account?.email, planType: account?.planType)
        }
    }

    /// For a reconnect recorded with no account: how long after it the switch it led to may
    /// land (the first poll after the reconnect, behind at most the longest polling hold).
    static let reboundFoldWindow: TimeInterval = 3_600

    // MARK: - Limit blocks (REV-73 / D-80 — STEP_120)

    /// Every recorded block, joined to the permanent hourly rollups for the window that blocked and
    /// when it reset. No new column and no migration: `notification_events` stores the instant, and
    /// `history_rollups` stores the reset.
    ///
    /// The join is not a lookup, because `primary_resets_at_last` is the **last** value seen in the
    /// hour. Three rules, all of them earned from the live corpus (REV-73 §2, §4.3):
    ///
    /// 1. **Candidates** come from the fired hour *and the one before it*, keeping only resets at or
    ///    after the block. The earliest is the block's own — a later one belongs to a later window.
    /// 2. **The rollover guard.** If the primary dropped inside the fired hour, that hour's `_last`
    ///    already holds the *next* window's reset, and the blocking reset must lie inside the hour.
    ///    Where it does not, the value was overwritten and the reset is **unknown** — on the corpus
    ///    that is one Codex block whose naive reading is `7d` for a lockout that really lasted four
    ///    minutes, the same class of error REV-73 §2.2 found on the Claude side.
    /// 3. **The width sanity-checks the reset.** `resetAt − windowStart` must be positive and no
    ///    smaller than the lockout it implies. That is what catches the one unusable stored key
    ///    (§2.3). Fail it and both the reset and the width go nil together: without a width there is
    ///    nothing left to check the reset against, and a guessed duration is worse than none.
    func limitBlocks(tool: Tool, hits: [SQLiteStore.LimitHit],
                     owner: SQLiteStore.HistoryOwner) async -> [HistoryReport.LimitBlock] {
        guard let first = hits.first, let last = hits.last else { return [] }
        // One range read covering every block's hour and the hour before it. The hour of the
        // first verified poll can hold two rows, the old one and the account's. The rollover
        // check reads them folded into one; every row's reset stays a candidate, so the earlier
        // row's reset is not lost to the later one.
        let rollups = (try? await store.historyRollups(
            tool: tool,
            since: first.firedAt.addingTimeInterval(-2 * Self.hour),
            until: last.firedAt.addingTimeInterval(Self.hour), history: owner)) ?? []
        var byHour: [Int: HistoryRollup] = [:]
        for rollup in HistoryRollup.oneRowPerHour(rollups) { byHour[rollup.hourStart] = rollup }
        var resetsByHour: [Int: [Int]] = [:]
        for rollup in rollups {
            if let reset = rollup.primaryResetsAtLast {
                resetsByHour[rollup.hourStart, default: []].append(reset)
            }
        }
        return hits.map {
            Self.limitBlock(hit: $0, rollupsByHour: byHour, resetsByHour: resetsByHour)
        }
    }

    static let hour: TimeInterval = 3600

    /// `resetsByHour` holds every stored row's last reset per hour, where an hour has more than
    /// one row; left out, each hour's one row gives its own.
    static func limitBlock(hit: SQLiteStore.LimitHit,
                           rollupsByHour: [Int: HistoryRollup],
                           resetsByHour: [Int: [Int]]? = nil) -> HistoryReport.LimitBlock {
        let fired = Int(hit.firedAt.timeIntervalSince1970)
        let firedHour = fired - fired % 3600
        let hourRollup = rollupsByHour[firedHour]
        let resets: (Int) -> [Int] = { hour in
            resetsByHour?[hour] ?? [rollupsByHour[hour]?.primaryResetsAtLast].compactMap { $0 }
        }
        let candidates = (resets(firedHour - 3600) + resets(firedHour))
            .filter { $0 >= fired }
        guard let reset = candidates.min() else { return .init(firedAt: hit.firedAt, resetAt: nil,
                                                               windowSeconds: nil) }

        // Rule 2 — the fired hour rolled over, so the blocking reset happened inside it.
        if let rollup = hourRollup, let last = rollup.primaryUsedPctLast,
           let max = rollup.primaryUsedPctMax, last < max, reset >= firedHour + 3600 {
            return .init(firedAt: hit.firedAt, resetAt: nil, windowSeconds: nil)
        }

        // Rule 3 — the stored window key is the only width source history keeps, so it is used
        // only to check the reset, never to produce one.
        let width = reset - Int(hit.windowStart.timeIntervalSince1970)
        guard width > 0, reset - fired <= width else {
            return .init(firedAt: hit.firedAt, resetAt: nil, windowSeconds: nil)
        }
        // The reset is a rollup value observed to the second, so a width derived from it carries
        // that jitter — a five-hour window measures 17 999 s on one corpus block. Rounded to the
        // minute here, once, rather than leaving every grain vocabulary downstream to cope.
        return .init(firedAt: hit.firedAt,
                     resetAt: Date(timeIntervalSince1970: TimeInterval(reset)),
                     windowSeconds: Int((Double(width) / 60).rounded()) * 60)
    }

    /// Displayed tokens per **local** clock hour — 24 entries, hour 0 first. Same rows and the same
    /// hour-start convention as the day fold beside it, so the two charts on the page cannot
    /// disagree about which events are in the period.
    static func hourProfile(hourly: [SQLiteStore.HourlyModelTokenTotals], tool: Tool,
                            calendar: Calendar) -> [Int] {
        var profile = [Int](repeating: 0, count: 24)
        for row in hourly {
            let hour = calendar.component(.hour, from: row.hourStart)
            guard hour >= 0, hour < 24 else { continue }
            profile[hour] += DisplayedTokens.sum(row.totals, tool: tool)
        }
        return profile
    }

    /// The `discontinuity_events` types the "Work per 1 % of window" panel places on its timeline
    /// (REV-69 §5, task file): the four window facts, the withdrawn window, the monthly limit and
    /// plan changes — a plan change being the likeliest explanation of a rate step.
    static let markerEventTypes = ["window_added", "window_removed", "window_width_changed",
                                   "early_reset", "window_demolished", "limit_changed",
                                   "plan_changed"]

    /// The REV-69 series over `[start, end)` — the poll-side rollups joined with the hourly local
    /// corpus **priced through this reader's one engine** (a second pricing path is the failure
    /// mode STEP_109 named). Never throws; a failed read yields `.empty`. `calendar` picks the
    /// local day for the 5-hour rollup; injectable so tests are timezone-independent.
    func workPerPercentSeries(tool: Tool, from start: Date, until end: Date,
                              calendar: Calendar = .current,
                              owner: SQLiteStore.HistoryOwner,
                              local: LocalOwner? = nil) async -> WorkPerPercentSeries {
        guard start < end,
              let rollups = try? await store.historyRollups(tool: tool, since: start, until: end,
                                                            history: owner),
              let hourly = try? await store.hourlyTokenTotalsByModel(tool: tool, since: start,
                                                                     until: end, owner: local)
        else { return .empty }
        var work: [WorkPerPercentSeries.HourlyWork] = []
        work.reserveCapacity(hourly.count)
        for row in hourly {
            let dollars = await valueEngine.value(for: [row.totals], tool: tool)
            work.append(.init(hourStart: row.hourStart, model: row.totals.model, dollars: dollars,
                              tokens: DisplayedTokens.sum(row.totals, tool: tool)))
        }
        let markers = ((try? await store.discontinuityEvents(
            tool: tool, since: start, until: end, types: Self.markerEventTypes,
            history: owner)) ?? [])
            .map { WorkPerPercentSeries.Marker(at: $0.at, eventType: $0.eventType,
                                               windowType: $0.windowType,
                                               oldValue: $0.oldValue, newValue: $0.newValue) }
        // The width the provider currently reports for the primary window — Codex carries one on
        // every poll and the rollups do not keep it (STEP_101/P1-28: `poll_snapshots` does).
        // Read from the live account's last reading: the width is what that account's window
        // is now, and the default read would find only rows that name no account.
        let width = owner.readsNothing ? nil
            : (try? await store.readLatestPollSnapshot(tool: tool, account: owner.live))??
                .snapshot.primaryWindowSeconds
        return WorkPerPercentSeries.compute(tool: tool, rollups: rollups, hourly: work,
                                            markers: markers, until: end,
                                            primaryWindowSeconds: width, calendar: calendar)
    }

    /// One entry per **local calendar day** the period touches, oldest first (STEP_116).
    ///
    /// **31 slots, not 30.** The period is `now − 30×24h`, an arbitrary time of day, so it spans 31
    /// local days and the oldest is a sliver — clipped at `start` and flagged, exactly as the
    /// oldest `Week` is. The population is *exactly* `[start, end)`, which is what makes the day
    /// sums equal `totalTokens` and the weekly rows by construction rather than by coincidence.
    /// (Reading a day of slack would complete the oldest day at the price of that identity.)
    ///
    /// **A row is assigned by the hour it starts in** — the STEP_114 convention. In a whole-hour
    /// zone that is exact. In a half-hour zone (UTC+5:30) the hour straddling local midnight lands
    /// wholly in the day its start falls in: up to an hour of skew, never a lost or duplicated
    /// token.
    private func dayBuckets(tool: Tool, hourly: [SQLiteStore.HourlyModelTokenTotals],
                            hourlyProjects: [SQLiteStore.HourlyProjectTokenTotals] = [],
                            from start: Date, until end: Date, owner: LocalOwner? = nil,
                            limitHits: [Date], calendar: Calendar) async -> [HistoryReport.Day] {
        guard start < end else { return [] }
        var tokens: [Date: Int] = [:]
        // Project rows, folded on the same calendar and grouped by `ProjectGrouping`.
        var projectTokens: [Date: [String?: Int]] = [:]
        for row in hourlyProjects {
            let day = calendar.startOfDay(for: row.hourStart)
            let key = ProjectGrouping.canonical(row.project)
            projectTokens[day, default: [:]][key, default: 0] +=
                DisplayedTokens.sum(row.totals, tool: tool)
        }
        // The same rows folded once more, keeping the model dimension (STEP_158): the selected-day
        // detail needs per-model totals and a day value, and both must reconcile with the strip by
        // construction — one population, two folds, never a second query or pricing path.
        var modelTotals: [Date: [String?: SQLiteStore.ModelTokenTotals]] = [:]
        for row in hourly {
            let day = calendar.startOfDay(for: row.hourStart)
            tokens[day, default: 0] += DisplayedTokens.sum(row.totals, tool: tool)
            modelTotals[day, default: [:]][row.totals.model] =
                Self.merged(modelTotals[day]?[row.totals.model], row.totals)
        }

        let hours = (try? await store.sessionActivityHours(tool: tool, since: start,
                                                           until: end, owner: owner)) ?? []
        var sessions: [Date: Set<String>] = [:]
        for hour in hours {
            sessions[calendar.startOfDay(for: hour.hourStart), default: []].insert(hour.sessionId)
        }

        let blocked = Set(limitHits.map { calendar.startOfDay(for: $0) })

        var days: [HistoryReport.Day] = []
        let firstDay = calendar.startOfDay(for: start)
        let lastDay = calendar.startOfDay(for: end)
        var cursor = firstDay
        // `byAdding: .day` rather than +86_400, so a DST day is still one day.
        while cursor <= lastDay {
            let dayTotals = (modelTotals[cursor]?.values).map(Array.init) ?? []
            let sortedTotals = dayTotals.sorted {
                let (a, b) = (DisplayedTokens.sum($0, tool: tool),
                              DisplayedTokens.sum($1, tool: tool))
                return a == b ? ($0.model ?? "") < ($1.model ?? "") : a > b
            }
            // Each model row priced on its own (STEP_159 — REV-84 §5.1): the day value is
            // their sum in the same order, so the detail rows and their total cannot disagree.
            var dayModelValues: [HistoryReport.ModelValue] = []
            for totals in sortedTotals {
                dayModelValues.append(HistoryReport.ModelValue(
                    model: totals.model, value: await valueEngine.value(for: [totals], tool: tool),
                    pricedAtFallback: await valueEngine.isPricedAtFallback(model: totals.model,
                                                                           tool: tool)))
            }
            let dayProjects = (projectTokens[cursor] ?? [:])
                .map { HistoryReport.DayProject(project: $0.key, tokens: $0.value) }
                .sorted { $0.tokens == $1.tokens ? ($0.project ?? "") < ($1.project ?? "")
                                                 : $0.tokens > $1.tokens }
            days.append(HistoryReport.Day(
                start: cursor == firstDay ? start : cursor,
                isPartial: cursor == firstDay,
                tokens: tokens[cursor] ?? 0,
                sessions: sessions[cursor]?.count ?? 0,
                hitLimit: blocked.contains(cursor),
                modelTotals: sortedTotals,
                value: dayModelValues.reduce(0) { $0 + $1.value },
                modelValues: dayModelValues,
                projects: dayProjects))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return days
    }

    /// Sums two per-model totals rows — the pure fold behind the day-grain model grouping
    /// (STEP_158). Every column adds, including the 1-hour cache subset, so the per-row tier
    /// rule survives the grouping exactly as it survives SQL's `GROUP BY` in the period reads.
    private static func merged(_ a: SQLiteStore.ModelTokenTotals?,
                               _ b: SQLiteStore.ModelTokenTotals) -> SQLiteStore.ModelTokenTotals {
        guard let a else { return b }
        return SQLiteStore.ModelTokenTotals(
            model: b.model,
            inputTokens: a.inputTokens + b.inputTokens,
            outputTokens: a.outputTokens + b.outputTokens,
            cacheCreationTokens: a.cacheCreationTokens + b.cacheCreationTokens,
            cacheCreation1hTokens: a.cacheCreation1hTokens + b.cacheCreation1hTokens,
            cacheReadTokens: a.cacheReadTokens + b.cacheReadTokens)
    }

    /// 7-day buckets walking back from `end`; the last one is clipped at `start` and flagged
    /// partial. For the 30-day period that is four full weeks and one 2-day remainder.
    private func weekBuckets(tool: Tool, from start: Date, until end: Date,
                             owner: LocalOwner?) async -> [HistoryReport.Week] {
        var weeks: [HistoryReport.Week] = []
        var bucketEnd = end
        while bucketEnd > start {
            let fullStart = bucketEnd.addingTimeInterval(-HistoryReport.weekSeconds)
            let bucketStart = max(fullStart, start)
            let isPartial = fullStart < start
            let totals = (try? await store.tokenTotalsByModel(tool: tool, since: bucketStart,
                                                               until: bucketEnd,
                                                               owner: owner)) ?? []
            let value = (try? await valueEngine.value(for: tool, from: bucketStart,
                                                      until: bucketEnd, owner: owner)) ?? 0
            weeks.append(HistoryReport.Week(start: bucketStart, end: bucketEnd, isPartial: isPartial,
                                            tokens: DisplayedTokens.total(totals, tool: tool),
                                            value: value))
            bucketEnd = bucketStart
        }
        return weeks
    }
}
