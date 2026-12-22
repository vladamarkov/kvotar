import Foundation

/// Reads the History page's facts from the permanent local corpus (STEP_109): each tool's limit
/// facts and work facts for a date range, priced through the one pricing engine. Nothing here
/// waits on the launch backfill sweep, so a first-run window shows whatever has landed so far and
/// fills in on the next read. Also home to a stop cut to a range (`recordedBlocks`), which the
/// plan check shares with the page, the change fold (`accountChanges`), and the
/// work-per-1% series ([capacity learning](docs/spec/capacity-learning.md)).
///
/// A failed read is unknown, never none: it is said so on the page, never shown as an empty
/// period.
public struct HistoryReportReader: Sendable {
    private let store: SQLiteStore
    private let valueEngine: EstimatedValueEngine

    public init(store: SQLiteStore, valueEngine: EstimatedValueEngine) {
        self.store = store
        self.valueEngine = valueEngine
    }

    // MARK: - Limit facts for a date range (docs/spec/history.md)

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

    // MARK: - Work facts for a date range (docs/spec/history.md)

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

    // MARK: - The History page's facts (docs/spec/history.md, "Opening and living")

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

    // MARK: - Account changes (REV-73 / D-81 — STEP_121)

    /// Plan changes and the four observable window facts of the rows read, oldest first — the
    /// dated changes the History page reads (`HistoryLimitWindows`). Pure: plan names are settled over the rows given, so a caller that shows a part
    /// of them settles first and cuts after.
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
    /// `owned` are the account's own rows; `toolWide` are `account_switched` and the Claude app's
    /// `account_rebound`, read for the whole tool: a switch belongs to both accounts it joins and
    /// shows under either, and a reconnect belongs to no one account's readings. A switch's name is
    /// the arrived-at account's own email and plan, from its row in `known`.
    ///
    /// A reconnect and the switch it led to tell one change: History shows the switch, which
    /// names the account. A reconnect records the account it verified (its key), and the switch
    /// it led to is the first switch after it, before any other reconnect, when that switch
    /// arrives at that account, however long after. A switch to another account first means the
    /// reconnect led to none, and it keeps its own row, as one with no switch after it does. A
    /// reconnect recorded before it named its account is joined by time, as it was then: the
    /// first switch after it within `reboundFoldWindow`.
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
}
