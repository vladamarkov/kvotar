import Foundation

/// The early look (docs/spec/stops-and-plan-check.md, "The first weeks, and thin records"): while
/// rule 8 holds, what the older readings of this account's weekly limit suggest. Pure: the normal
/// weeks, the weekly limit's points and the older evidence in, the counted run-outs out, or nothing.
///
/// When anything about the owner or the plan is unclear there is no early look. Nothing is stored.
public enum EarlyLook {

    /// Where an older reading came from.
    public enum Source: String, Sendable, Hashable, CaseIterable {
        /// Kvotar's own readings from before its reading runs (`quota_series`).
        case kvotar
        /// A Codex session log's line, imported.
        case codexLog = "codex_log"
        /// The Claude desktop app's own file, imported.
        case claudeApp = "claude_app"
    }

    /// The older evidence, read with the runs in one transaction: only the account's own weekly
    /// limit, and rows with no account only where the account may read them.
    public struct Older: Sendable, Equatable {
        public struct Reading: Sendable, Equatable {
            /// Unix seconds.
            public let at: Int
            public let percent: Double
            /// The weekly window's reset, unix seconds; nil when none was given.
            public let reset: Int?
            public let source: Source
            /// A row with no account, read as this account's.
            public let noAccount: Bool

            public init(at: Int, percent: Double, reset: Int?, source: Source, noAccount: Bool = false) {
                self.at = at
                self.percent = percent
                self.reset = reset
                self.source = source
                self.noAccount = noAccount
            }
        }

        /// A plan word read for this account at `at`, unix seconds.
        public struct Word: Sendable, Equatable {
            public let at: Int
            public let word: String

            public init(at: Int, word: String) {
                self.at = at
                self.word = word
            }
        }

        public var readings: [Reading]
        public var words: [Word]
        /// The plan word now: `known_accounts.plan_type`, written with the reading.
        public var planNow: String?

        public init(readings: [Reading] = [], words: [Word] = [], planNow: String?) {
            self.readings = readings
            self.words = words
            self.planNow = planNow
        }
    }

    /// One counted week: the first run-out that began in it.
    public struct Week: Sendable, Equatable {
        public let week: LimitWeeks.Week
        /// Unix seconds: when the week's first run-out began.
        public let at: Int
        /// The older readings' sources that show it ran out; empty where only a new reading does.
        public let sources: Set<Source>
        /// A new reading shows it ran out too.
        public let newReading: Bool
        /// One of its older readings is a row with no account.
        public let noAccount: Bool

        public var isOlderOnly: Bool { !newReading }
    }

    public struct Result: Sendable, Equatable {
        /// The weeks that ran out, newest first: 2 to 4.
        public let weeks: [Week]
        /// A Claude week still open takes one of the four places.
        public let openWeekCounts: Bool

        public var usesNoAccountRows: Bool { weeks.contains(where: \.noAccount) }
        public var sources: Set<Source> { weeks.reduce(into: []) { $0.formUnion($1.sources) } }
    }

    // MARK: - Reading

    public static func read(account: AccountKey, tool: Tool, runs: [ReadingRun],
                            record: PlanOnRecord, weeks: LimitWeeks, older: Older?,
                            table: PlanTable?, asOf: Date) -> Result? {
        let now = Int(asOf.timeIntervalSince1970)
        // 1. A clean current reading: the latest run has the weekly limit, its hours are not
        // disputed, the plan is identified and nothing is changing.
        guard let older, !account.isUnidentified, let planNow = older.planNow,
              let last = runs.last, let firstRun = record.firstOwnReading,
              last.limits.map(PlanCheckLimit.init).contains(where: { $0.isAccount && $0.isWeekly }),
              !record.isDisputed(last.firstAt), !record.isDisputed(last.lastAt),
              case .rows? = record.identity, record.pending == nil, record.contested == nil,
              let weekly = weeks.limits.first(where: { $0.id.isAccount && $0.id.isWeekly })
        else { return nil }

        // Whose plan: any word read in the window that differs from the plan now.
        let from = now - PlanCheckRules.earlyLookBackDays * 86_400
        guard !older.words.contains(where: { $0.at >= from && differ($0.word, planNow, tool: tool, table: table) })
        else { return nil }
        // A settled change in the runs cuts off everything before it.
        let cut = record.settled.map(\.since).max() ?? Int.min

        // 2. The older readings: before the first run, at most 42 days old, and never one read
        // after its own window's known reset.
        let readings = older.readings.filter { r in
            r.at < firstRun && r.at >= from && r.reset.map { r.at <= $0 } ?? true
        }.sorted { ($0.at, $0.percent) < ($1.at, $1.percent) }

        // 3. Run-outs, on the older readings and the new points in time order. An older reading
        // is a run of its own: a negative index no run has.
        var points = readings.enumerated().map { i, r in
            LimitWeeks.Point(at: r.at, percent: r.percent, reset: r.reset,
                             spent: r.percent >= PlanCheckRules.fullPercent, run: -1 - i)
        }
        points += weekly.points
        let series = LimitWeeks.Series(id: weekly.id, points: points)
        var runOuts: [LimitWeeks.Point] = []
        for p in series.runOuts {
            // Two run-outs whose known resets are within a minute are one.
            if let reset = p.reset, runOuts.contains(where: { q in
                q.reset.map { abs($0 - reset) <= StopReader.tolerance } ?? false
            }) { continue }
            runOuts.append(p)
        }
        runOuts = runOuts.filter { $0.at >= cut }
        let reading = { (p: LimitWeeks.Point) in p.run < 0 ? readings[-1 - p.run] : nil }

        // 4. The four weeks: the normal rules' own. A Claude week still open takes a place if
        // they marked it, or if an older reading shows it ran out; then the latest closed weeks.
        let inside = { (p: LimitWeeks.Point, w: LimitWeeks.Week) in p.at >= w.start && p.at < w.end }
        var chosen: [LimitWeeks.Week] = []
        var openCounts = false
        for limitWeek in weekly.weeks {
            let w = limitWeek.week
            if w.isOpen {
                if limitWeek.mark != nil
                    || runOuts.contains(where: { inside($0, w) && reading($0) != nil }) {
                    chosen.append(w)
                    openCounts = true
                }
                continue
            }
            chosen.append(w)
            if chosen.count == PlanCheckRules.recentWeeks { break }
        }

        // 5. Two or more ran out, and at least one only by an older reading.
        // What shows a week ran out: its older readings at 100 %, and any new point at 100 % in it.
        let full = readings.filter { $0.percent >= PlanCheckRules.fullPercent }
        let counted: [Week] = chosen.compactMap { w in
            guard let first = runOuts.first(where: { inside($0, w) }) else { return nil }
            let olderHere = full.filter { $0.at >= w.start && $0.at < w.end }
            return Week(week: w, at: first.at, sources: Set(olderHere.map(\.source)),
                        newReading: weekly.points.contains { $0.spent && inside($0, w) },
                        noAccount: olderHere.contains(where: \.noAccount))
        }
        guard counted.count >= PlanCheckRules.recurringWeeks,
              counted.contains(where: \.isOlderOnly) else { return nil }
        return Result(weeks: counted, openWeekCounts: openCounts)
    }

    /// Two plan words differ, unless both name the same rows of the plan table: another spelling
    /// of the same plan.
    static func differ(_ a: String, _ b: String, tool: Tool, table: PlanTable?) -> Bool {
        if a.lowercased() == b.lowercased() { return false }
        let rowsA = rows(a, tool: tool, table: table)
        let rowsB = rows(b, tool: tool, table: table)
        return rowsA.isEmpty || rowsA != rowsB
    }

    static func rows(_ word: String, tool: Tool, table: PlanTable?) -> Set<String> {
        let key = tool == .codex ? "plan_type" : "subscription_type"
        return Set((table?.plans ?? []).filter { row in
            row.tool == tool.rawValue && row.match.contains { $0[key] == .text(word.lowercased()) }
        }.map(\.id))
    }
}
