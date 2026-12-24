import Foundation

/// Older readings of the account weekly limit (docs/spec/plan-check-v2.md, "Older records"): one
/// timeline with the new points, each run-out classified once and each claim tested on its own.
/// The early look it once fed is replaced: a hit counted in its period counts in the rules like a
/// new one. Pure; nothing is stored.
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

    /// The older evidence, read with the runs in one transaction: only the account's own limits,
    /// and rows with no account only where the account may read them.
    public struct Older: Sendable, Equatable {
        /// The readings that pass `keep`, by limit, each limit's in the order given, and the limits
        /// in the order first met.
        static func byLimit(_ readings: [Reading], where keep: (Reading) -> Bool)
            -> (limits: [PlanCheckLimit], lists: [[Reading]]) {
            var limits: [PlanCheckLimit] = []
            var lists: [[Reading]] = []
            eachIndex(readings.count) { k in
                let r = readings[k]
                guard keep(r) else { return }
                if let i = limits.firstIndex(of: r.limit) {
                    lists[i].append(r)
                } else {
                    limits.append(r.limit)
                    lists.append([r])
                }
            }
            return (limits, lists)
        }

        public struct Reading: Sendable, Hashable {
            /// Unix seconds; for an hourly maximum, the hour's start.
            public let at: Int
            public let percent: Double
            /// The window's reset, unix seconds; nil when none was given, and always for an hourly
            /// maximum, whose last poll's reset is not the peak's.
            public let reset: Int?
            public let source: Source
            /// A row with no account, read as this account's.
            public let noAccount: Bool
            /// The limit read: the account weekly limit unless said.
            public let limit: PlanCheckLimit
            /// An hour's highest reading, not a reading: it proves a dated high or a hit, never a
            /// time, access, coverage or low use.
            public let hourly: Bool

            public init(at: Int, percent: Double, reset: Int?, source: Source, noAccount: Bool = false,
                        limit: PlanCheckLimit = .accountWeekly, hourly: Bool = false) {
                self.at = at
                self.percent = percent
                self.reset = hourly ? nil : reset
                self.source = source
                self.noAccount = noAccount
                self.limit = limit
                self.hourly = hourly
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

    // MARK: - One timeline, claim by claim

    /// The plan an older reading is compared with: the word now, only while the plan on record is
    /// identified and no change is open or contested. Otherwise no older reading is of this plan.
    public static func planNow(_ older: Older?, record: PlanOnRecord) -> String? {
        guard case .rows? = record.identity, record.pending == nil, record.contested == nil else { return nil }
        return older?.planNow
    }

    /// What one run-out proves, from the older readings and the new points on one timeline
    /// (docs/spec/plan-check-v2.md, "Older records").
    public struct Hit: Sendable, Equatable {
        public enum Claim: Sendable, Equatable {
            /// Counted in its period: a new reading shows it, or an older reading of the plan now
            /// with a known interval and a plan word that supports it.
            case counted
            /// Counted like `counted`, on an assumption (ruling 13): the plan word fits the plan on
            /// record, its tier known now, without naming the tier (a bare `max` on Max), and
            /// nothing else was recorded since. Whatever rests on it says it assumes that plan.
            case assumedCurrentPlan
            /// Shown, never counted: no plan word supports the reading, or the word fits more than
            /// one plan. It never creates pressure, coverage, a fit or a downgrade, and never vetoes
            /// one; compared only as an estimate that says its assumption.
            case uncertain
            /// A dated fact only: every reading showing it is of another plan.
            case otherTier
            /// A dated fact only: its readings have no window to place them in.
            case noInterval

            /// Counts in its period: `counted`, or `assumedCurrentPlan`.
            public var counts: Bool { self == .counted || self == .assumedCurrentPlan }
        }
        /// Unix seconds: when the run-out began, on the timeline.
        public let at: Int
        /// The sources of the older readings at 100 % that make its claim.
        public let sources: Set<Source>
        /// A new reading shows it ran out.
        public let newReading: Bool
        /// An older reading making its claim is a row with no account.
        public let noAccount: Bool
        public let claim: Claim
    }

    /// The account weekly limit's older readings and new points in time order. The timeline is
    /// first split into comparable plan intervals; in each, every run-out is found once, so an
    /// event already full before the first run is not new later. Two run-outs of one interval
    /// whose known resets are within a minute are one, unless a proven refill lies between them.
    /// Then each event is classified on its own, dated from its first reading that makes its claim,
    /// and a slot takes its best event, earliest first.
    public struct Timeline: Sendable {
        let events: [Hit]

        public init(tool: Tool, weekly: LimitWeeks.Limit, older: Older, planNow: String?,
                    firstRun: Int, cut: Int, table: PlanTable?, current: String? = nil,
                    provenRefills: [Int] = []) {
            self.init(tool: tool, id: weekly.id, points: weekly.points, older: older, planNow: planNow,
                      firstRun: firstRun, cut: cut, table: table, current: current,
                      provenRefills: provenRefills)
        }

        /// One limit's timeline: its new points and its older readings; an hourly maximum only
        /// where it is a hit.
        /// - Parameter provenRefills: when each refill of the limit that is proven (a
        ///   provider-proven saved reset that restores it) was first read, unix seconds.
        public init(tool: Tool, id: PlanCheckLimit, points newPoints: [LimitWeeks.Point], older: Older,
                    planNow: String?, firstRun: Int, cut: Int, table: PlanTable?, current: String? = nil,
                    provenRefills: [Int] = []) {
            self.init(tool: tool, id: id, points: newPoints, older: older, planNow: planNow, firstRun: firstRun,
                      cut: cut, table: table, current: current, provenRefills: provenRefills, openings: [])
        }

        init(tool: Tool, id: PlanCheckLimit, points newPoints: [LimitWeeks.Point], older: Older,
             planNow: String?, firstRun: Int, cut: Int, table: PlanTable?, current: String?,
             provenRefills: [Int], openings: Set<Older.Reading>) {
            // Before the first run, and never one read after its own window's known reset.
            var kept: [Older.Reading] = []
            kept.reserveCapacity(older.readings.count)
            eachIndex(older.readings.count) { k in
                let r = older.readings[k]
                guard r.limit == id, r.at < firstRun, r.percent.isFinite, r.percent >= 0,
                      r.reset.map({ r.at <= $0 }) ?? true,
                      !r.hourly || r.percent >= PlanCheckRules.fullPercent else { return }
                kept.append(r)
            }
            let readings = kept.inOrder { ($0.at, $0.percent) < ($1.at, $1.percent) }

            let claims = EarlyLook.claims(readings, words: older.words, planNow: planNow, cut: cut,
                                          tool: tool, table: table, current: current)

            // One timeline: an older reading is a run of its own, a negative index no run has.
            struct Entry {
                let point: LimitWeeks.Point
                let claim: Hit.Claim
                let older: Older.Reading?
            }
            var entries: [Entry] = []
            entries.reserveCapacity(readings.count + newPoints.count)
            eachIndex(readings.count) { i in
                let r = readings[i]
                entries.append(Entry(point: .init(at: r.at, percent: r.percent, reset: r.reset,
                                                  spent: r.percent >= PlanCheckRules.fullPercent, run: -1 - i,
                                                  opensWindow: openings.contains(r)),
                                     claim: claims[i], older: r))
            }
            for p in newPoints { entries.append(Entry(point: p, claim: p.at >= cut ? .counted : .otherTier, older: nil)) }
            entries = entries.inOrder { ($0.point.at, $0.point.run) < ($1.point.at, $1.point.run) }
            // A withdrawn reading, older or new, is no reading of the window (`LimitWeeks.isWithdrawn`):
            // no zero that proves a refill, and nothing between two readings of one run-out. The
            // reading after it with another deadline opens another window, with run-outs of its own.
            let (withdrawn, opens) = LimitWeeks.withdrawals(entries.map(\.point), limit: id)
            if !withdrawn.isEmpty {
                entries = entries.indices.compactMap { k in
                    guard !withdrawn.contains(k) else { return nil }
                    guard opens.contains(k) else { return entries[k] }
                    var point = entries[k].point
                    point.opensWindow = true
                    return Entry(point: point, claim: entries[k].claim, older: entries[k].older)
                }
            }

            // Comparable intervals: the plan now (counted or uncertain), another plan, no window.
            func interval(_ c: Hit.Claim) -> Int {
                switch c {
                case .counted, .assumedCurrentPlan, .uncertain: return 0
                case .otherTier: return 1
                case .noInterval: return 2
                }
            }
            // And whether each holds a full usable reading: only one starts a run-out, so a
            // segment with none has no event.
            var segments: [(range: Range<Int>, full: Bool)] = []
            var start = 0
            var full = false
            eachIndex(entries.count) { i in
                if i > 0, interval(entries[i].claim) != interval(entries[i - 1].claim) {
                    segments.append((start..<i, full))
                    start = i
                    full = false
                }
                let p = entries[i].point
                if p.percent != nil, p.spent, p.isUsable { full = true }
            }
            if !entries.isEmpty { segments.append((start..<entries.count, full)) }

            var events: [Hit] = []
            for (range, full) in segments where full {
                let segment = Array(entries[range])
                let points = segment.map(\.point)
                let starts = LimitWeeks.Series.runOuts(id: id, points: points)
                // The first index in `times` (in order) at or after `t`: found by search, not scan,
                // as thousands of older readings can lie in one segment.
                func first(_ times: [Int], atOrAfter t: Int) -> Int {
                    var low = 0, high = times.count
                    while low < high { let mid = (low + high) / 2; if times[mid] < t { low = mid + 1 } else { high = mid } }
                    return low
                }
                let times = points.map(\.at)
                let zeros = points.filter { $0.percent == 0 && $0.isUsable }.map(\.at)
                // A proven refill between two times: a usable 0 % on the timeline, or a saved
                // reset the provider proved.
                func refilled(after a: Int, by b: Int) -> Bool {
                    let z = first(zeros, atOrAfter: a + 1)
                    return (z < zeros.count && zeros[z] <= b) || provenRefills.contains { $0 > a && $0 <= b }
                }
                var groups: [(start: LimitWeeks.Point, members: [Entry])] = []
                for (k, start) in starts.enumerated() {
                    let next = k + 1 < starts.count ? starts[k + 1].at : Int.max
                    let members = segment[first(times, atOrAfter: start.at)..<first(times, atOrAfter: next)].filter { e in
                        e.point.spent && (e.older != nil || e.point.isUsable)
                    }
                    if let reset = start.reset, let g = groups.lastIndex(where: { g in
                        g.start.reset.map { abs($0 - reset) <= StopReader.tolerance } ?? false
                    }), !refilled(after: groups[g].start.at, by: start.at) {
                        groups[g].members += members
                        continue
                    }
                    groups.append((start, members))
                }
                for g in groups {
                    let newReading = g.members.contains { $0.older == nil && $0.claim == .counted }
                    let best: Hit.Claim = newReading || g.members.contains { $0.claim == .counted } ? .counted
                        : g.members.contains { $0.claim == .assumedCurrentPlan } ? .assumedCurrentPlan
                        : g.members.contains { $0.claim == .uncertain } ? .uncertain
                        : (g.members.first?.claim ?? segment[0].claim)
                    let making = g.members.compactMap { e in e.claim == best ? e.older : nil }
                    // Dated from its first observation that makes the claim: an uncertain
                    // reading before it stays context and never moves a counted hit.
                    let at = g.members.first { $0.claim == best }?.point.at ?? g.start.at
                    events.append(Hit(at: at, sources: Set(making.map(\.source)), newReading: newReading,
                                      noAccount: making.contains(where: \.noAccount), claim: best))
                }
            }
            self.events = events.sorted { $0.at < $1.at }
        }

        /// Ruling 8: a reading is of the plan now when the last plan word at or before it (`w`)
        /// names one plan, the plan now's, and no word since names another. Ruling 13: a word that
        /// fits more than one plan, among them the plan on record (`current`, its tier known), is
        /// taken as that plan, and says so. No word, or such a word with the tier unknown:
        /// uncertain. A word of another plan: another plan's.
        /// `wordRows`: each word's plan-table rows, worked out once for all readings.
        static func support(w: Int, wordRows: [Set<String>], differs: [Bool], lastDiffer: Int?, at: Int,
                            nowRows: Set<String>, current: String?) -> Hit.Claim {
            if let lastDiffer, lastDiffer > at { return .otherTier }
            guard w >= 0 else { return .uncertain }
            if differs[w] { return .otherTier }
            let fits = wordRows[w]
            if nowRows.count == 1, fits == nowRows { return .counted }
            if let current, fits.contains(current), nowRows.contains(current) { return .assumedCurrentPlan }
            return .uncertain
        }

        /// Every run-out that began in the week, earliest first: each in one week only, also
        /// where two Codex windows' dates overlap.
        public func hits(in w: LimitWeeks.Week) -> [Hit] {
            events.filter { w.holds($0.at) }
        }

        /// The week's best run-out: the first counted one, else the first uncertain, else the
        /// first of another plan, else the first with no window.
        public func hit(in w: LimitWeeks.Week) -> Hit? {
            let all = hits(in: w)
            for claim in [Hit.Claim.counted, .assumedCurrentPlan, .uncertain, .otherTier, .noInterval] {
                if let first = all.first(where: { $0.claim == claim }) { return first }
            }
            return nil
        }
    }

    /// Each older reading's standing, for readings in time order, in one pass over the words
    /// (ruling 8): before the settled change or with no plan now, another plan's; a Claude reading
    /// with no reset, in no window; otherwise by its plan word.
    public static func claims(_ readings: [Older.Reading], words unsorted: [Older.Word], planNow: String?,
                              cut: Int, tool: Tool, table: PlanTable?, current: String? = nil) -> [Hit.Claim] {
        let words = unsorted.sorted { $0.at < $1.at }
        let nowRows = planNow.map { rows($0, tool: tool, table: table) } ?? []
        let differs = words.map { w in planNow.map { differ(w.word, $0, tool: tool, table: table) } ?? true }
        let lastDiffer = differs.lastIndex(of: true).map { words[$0].at }
        let wordRows = words.map { rows($0.word, tool: tool, table: table) }
        var w = -1
        var out: [Hit.Claim] = []
        out.reserveCapacity(readings.count)
        eachIndex(readings.count) { k in
            let r = readings[k]
            while w + 1 < words.count, words[w + 1].at <= r.at { w += 1 }
            if r.at < cut || planNow == nil {
                out.append(.otherTier)
            } else if tool == .claude, r.reset == nil {
                out.append(.noInterval)
            } else {
                out.append(Timeline.support(w: w, wordRows: wordRows, differs: differs, lastDiffer: lastDiffer,
                                            at: r.at, nowRows: nowRows, current: current))
            }
        }
        return out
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

extension Array {
    /// As `sorted(by:)` gives it. An array already in order is kept as it is: thousands of older
    /// readings usually come in time order, and a sort (stable) would leave them unchanged.
    func inOrder(by areInIncreasingOrder: (Element, Element) -> Bool) -> [Element] {
        var i = 1
        while i < count {
            if areInIncreasingOrder(self[i], self[i - 1]) { return sorted(by: areInIncreasingOrder) }
            i += 1
        }
        return self
    }
}
