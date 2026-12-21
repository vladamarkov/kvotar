import Foundation
import KvotarCore

/// The window's own parts beside the conclusion (docs/spec/plan-check-v2.md, "The user journey"):
/// the dates the conclusion rests on, what it assumes, who pays, and every limit with its weeks and
/// their details. All read from the one record (`limitFacts`, `weekDetail`); nothing is worked out
/// a second time.
extension PlanCheckDisplay.Parts {

    // MARK: Beside the heading

    /// The limit and period the conclusion is about: the first row, and the evidence line's
    /// source. Nil where the conclusion rests on no limit's weeks.
    var decided: Decided? {
        switch result.conclusion {
        case .fiveHourKeepsRunningOut:
            return result.weeklyHistory.limits.map(\.limit).first(where: { $0.isAccount && $0.isFiveHour })
                .map { .init(limit: $0, open: false) }
        case .stoppedWithCreditsLeft, .monthlyKeepsRunningOut, .blocking, .monthlyOnSchedule, .oneLongInterruption:
            return nil
        case .modelKeepsRunningOut(let model, _), .modelReachedOnce(let model, _):
            return result.weeklyHistory.limits.map(\.limit).first(where: { $0.model == model && $0.isWeekly })
                .map { .init(limit: $0, open: false) }
        case .tooEarly:
            return thinHistoryOn.on
        case .weeklyOnce(.nearlyRanOut):
            // The heading names the limit that read high at a window's end: a model's weeks
            // then decide, as in the thin-history case.
            if let limit = rescuedWeekReset?.windowEnd?.limit, limit.model != nil {
                return .init(limit: limit, open: false)
            }
            return .init(limit: .accountWeekly, open: false)
        case .noPattern:
            return openPressureOn.map { .init(limit: $0.limit, open: true) } ?? .init(limit: .accountWeekly, open: false)
        default:
            return .init(limit: .accountWeekly, open: false)
        }
    }

    /// The dates the conclusion rests on, as one compact line (ui-review step 3): the limit, how
    /// many of its weeks have readings, and their dates; a 5-hour rule's 30 days.
    /// `Fable weekly readings · All 8 weeks · Oct 16–Dec 11`.
    var basis: String? {
        if case .fiveHourKeepsRunningOut = result.conclusion {
            return "5-hour readings · Last 30 days · \(day(now - 30 * 86_400))–\(day(now))"
        }
        guard let on = decided, let record = result.weeklyHistory.record(on.limit) else { return nil }
        let weeks = record.assessment
        let what = (on.limit == .accountWeekly ? "Weekly" : capitalized(PlanCheckDisplay.limitName(on.limit))) + " readings"
        var span: String? {
            guard let newest = weeks.first, let oldest = weeks.last else { return nil }
            return "\(day(oldest.period.start))–\(day(weekEnd(newest.period)))"
        }
        let read = weeks.filter { $0.missing == nil }.count
        if on.open {
            guard let open = record.open else { return nil }
            let earlier = read == 0 ? nil : span.map { "Earlier weeks: \(read) of \(weeks.count) with readings, \($0)" }
            return ([what, "This week so far", "from \(day(open.period.start))"] + [earlier].compactMap { $0 })
                .joined(separator: " · ")
        }
        guard read > 0, let span else { return nil }
        // Codex may have fewer windows than eight: `Both weeks`, never `All 2 weeks`.
        let all = weeks.count == 1 ? "1 week" : weeks.count == 2 ? "Both weeks" : "All \(weeks.count) weeks"
        let count = read == weeks.count ? all : "\(read) of \(weeks.count) weeks"
        return "\(what) · \(count) · \(span)"
    }

    /// Ruling 13: older readings taken as the plan on record, said once.
    var assumes: String? {
        guard let id = result.weeklyHistory.assumedPlan, let name = rowName(id) else { return nil }
        return "Assumes you were on \(toolName) \(name) the whole time."
    }

    /// `Compare plans`, for every account with readings, where nothing above already opens it.
    func compareButton(_ advice: PlanCheckPanel.Advice) -> String? {
        switch advice {
        case .shown(let s) where s.opens == .comparison: return nil
        case .link(_, _, .comparison): return nil
        default: return PlanCheckDisplay.comparePlans
        }
    }

    func payerChoice() -> PlanCheckPanel.PayerChoice {
        let payer = result.payer
        return PlanCheckDisplay.payerChoice(payer.value == .unknown ? nil : payer.value, told: payer.told)
    }

    // MARK: Limits and weeks

    /// Every limit with a figure in the weeks shown, the account's first: a limit never read has
    /// no row, and no bars are drawn for it.
    func limitRows() -> [PlanCheckPanel.LimitRow] {
        let facts = Dictionary(result.limitFacts.map { ($0.limit, $0) }, uniquingKeysWith: { a, _ in a })
        return result.weeklyHistory.limits.compactMap { record in
            let eight = Array(record.assessment)
            guard eight.contains(where: { $0.missing == nil }) || (record.open != nil && record.open?.missing == nil),
                  let fact = facts[record.limit] else { return nil }
            return limitRow(record, eight: eight, fact: fact)
        }
    }

    func limitRow(_ record: PlanCheckHistory.LimitRecord, eight: [PlanCheckHistory.Week],
                  fact: PlanCheckResult.LimitFacts) -> PlanCheckPanel.LimitRow {
        let id = record.limit
        let name = capitalized(PlanCheckDisplay.limitName(id))
        // The highest single reading among the bars shown, this week's and earlier readings
        // included, as its bar draws it; never a figure counted across a reset.
        let peaks = (eight + [record.open].compactMap { $0 }).compactMap { row -> (Double, PlanCheckHistory.Week)? in
            (shownEarlier(row)?.percent ?? row.observed).map { ($0, row) }
        }
        let busiest = peaks.max { $0.0 < $1.0 }.map { percent, row -> String in
            let when = row.period.isOpen ? "this week" : "week ending \(day(weekEnd(row.period)))"
            return "Highest single reading · \(floorPercent(percent))% · \(when)"
                + (shownEarlier(row) != nil ? " · earlier reading" : "")
        }
        let hits = eight.filter { $0.hit?.claim.counts == true }.count
        // A Codex window cut short under pressure is said as that, never as a saved reset's rescue,
        // and only on the account's weekly row and the row of the limit that read high: the
        // window is the account's, and the other limits' rows are not about it.
        // How many ended early is said apart from how many of those counted as pressure: an
        // early end with nothing high read and no answer is neither (ruling 23c).
        let about = { (row: PlanCheckHistory.Week) -> Bool in
            id.isAccount && id.isWeekly ? row.period.endedEarly : self.windowEnd(row.period)?.limit == id
        }
        let endedEarly = eight.filter(about).count
        // Each end by its own pressure flag, a run-out in the same window included: reaching
        // 100 % never hides an end from this count.
        let cut = eight.filter { row in
            guard about(row), let end = windowEnd(row.period), end.pressure else { return false }
            return true
        }.count
        let rescued = eight.filter { $0.rescued && $0.hit?.claim.counts != true && windowEnd($0.period) == nil }.count
        let read = fact.weeksWithFigure
        let total = fact.weeks
        var filled: String
        func weeksOf(_ n: Int) -> String { n == 1 ? "1 week" : "\(n) weeks" }
        if read == 0 {
            filled = total == 0 || eight.allSatisfy({ $0.missing == .beforeRecord })
                ? "No completed week since Kvotar’s first reading." : total == 1 ? "No readings in the last week." : "No readings in the last \(total) weeks."
        } else {
            let none = total - read
            let rest = none == 0 ? "" : "; \(none) of the \(total) had none"
            let weeks = read == total ? weeksOf(total) : "\(read) \(read == 1 ? "week" : "weeks") with readings"
            // "Didn't reach" only where every week with readings was watched throughout; sparse
            // readings say only what was recorded.
            let watched = eight.filter { $0.missing == nil }.allSatisfy(\.covered)
            // A 100% bar whose run-out can't be counted is shown, and its week says why: the row
            // never says no reading reached 100%.
            let uncounted = eight.filter { notCounted($0) != nil }.count
            if hits > 0 {
                filled = "Reached 100% in \(hits) of \(weeks)\(rest)."
            } else if uncounted > 0 {
                let of = read == total ? "the \(weeksOf(total))" : "the \(read) \(read == 1 ? "week" : "weeks") with readings"
                filled = "Read 100% in \(uncounted) of \(of), but no run-out could be counted\(rest)."
            } else if watched {
                filled = read == total ? (total == 1 ? "Didn’t reach 100% in the 1 week." : "Didn’t reach 100% in any of the \(total) weeks.")
                    : "Didn’t reach 100% in the \(weeks)\(rest)."
            } else {
                filled = "Kvotar recorded no reading at 100% in the \(weeks)\(rest)."
            }
            if rescued > 0 { filled += " A saved reset kept it open in \(rescued)." }
            if endedEarly > 0 {
                let counted = cut == 0 ? (endedEarly == 1 ? "it didn’t count" : "none counted")
                    : cut == endedEarly ? (endedEarly == 1 ? "it counted" : endedEarly == 2 ? "both counted" : "all counted")
                    : "\(cut) counted"
                filled += " \(endedEarly) ended early; \(counted) as pressure."
            }
        }
        let partly = eight.filter { $0.missing == nil && !$0.covered }.count
        // Ruling 23a: windows before the first weekly reading are not shown; said once, on the
        // account's weekly row.
        let before = id.isAccount && id.isWeekly
            ? evidence.weeks.noWeeklyBefore.map { "No weekly readings before \(day($0))." } : nil
        let partlyLine = partly == 0 ? nil : "\(partly) \(partly == 1 ? "week" : "weeks") partly covered."
        let lines = [partlyLine, before].compactMap { $0 }
        let coverage = lines.isEmpty ? nil : lines.joined(separator: " ")
        // The oldest weeks with no figure share one quiet caption (ui-review step 5); "before
        // Kvotar’s first reading" only where the record says so.
        let leading = Array(eight.reversed().prefix { $0.missing != nil })
        let gaps = leading.count >= 2 ? leading.count : 0
        // Any other week with no figure says so above its dash.
        let bars = eight.reversed().enumerated().map { bar($1, name: name, labelled: $0 >= gaps) }
        let open = record.open.map { bar($0, name: name) }
        let gapCaption: String? = gaps == 0 ? nil
            : leading.allSatisfy({ $0.missing == .beforeRecord }) ? "Before Kvotar’s first reading"
            : id.isWeekly && id.isAccount ? "No weekly readings for these \(gaps) weeks"
            : "No readings for these \(gaps) weeks"
        // How older readings were matched is said once for the window (`limitsNote`).
        let key = (bars + [open].compactMap { $0 }).contains(where: \.earlier)
            ? "Lighter bars are earlier readings." : nil
        // Said once on the row: a figure above every reading counts use on both sides of a reset.
        let resetNote = (eight + [record.open].compactMap { $0 }).contains { lowerBound($0) != nil }
            ? "Higher figures count use before and after a reset." : nil
        // The group's label is short: each week is its own element with its own label.
        let spoken = (["\(name) limit, \(window(id))."] + [busiest, filled, coverage, resetNote, key].compactMap { $0 })
            .joined(separator: " ")
        return .init(limit: id, name: name, title: rowTitle(id), window: window(id), busiest: busiest, filled: filled,
                     coverage: coverage, bars: bars, open: open, leadingGaps: gaps, gapCaption: gapCaption,
                     key: key, resetNote: resetNote, spoken: spoken)
    }

    /// Under `Limits and weeks`, once: how the older readings shown were matched to this account,
    /// where some were not by their own login.
    func limitsNote() -> String? {
        let shown = result.weeklyHistory.limits.flatMap { record in
            (Array(record.assessment) + [record.open].compactMap { $0 }).compactMap(shownEarlier)
        }
        let owners: [Ownership] = [.organizationOnly, .noAccount].filter { o in shown.contains { ownership($0) == o } }
        // Marked as its bars are: how a reading is known to be this account's is not its age.
        return owners.isEmpty ? nil : "* " + owners.map(\.key).joined(separator: " ")
    }

    /// Why a week whose bar reads 100% doesn't count as a run-out: nil where it counts, or the
    /// bar is under 100%, or its figure is only use across resets.
    func notCounted(_ row: PlanCheckHistory.Week) -> String? {
        let older = shownEarlier(row)
        let peak = older?.percent ?? row.observed ?? 0
        guard peak >= PlanCheckRules.fullPercent, row.hit?.claim.counts != true else { return nil }
        func why(_ claim: EarlyLook.Hit.Claim?) -> String? {
            switch claim {
            case .uncertain?: return "the plan for this reading is unclear"
            case .otherTier?: return "this reading was on another plan"
            case .noInterval?: return "its week isn’t known"
            default: return nil
            }
        }
        if older != nil, let reason = why(row.earlierClaim) { return reason }
        if row.limit.isMonthly { return "a monthly limit’s run-outs are counted by month" }
        if let reason = why(row.hit?.claim) { return reason }
        return "it was still full from a run-out counted before this week"
    }

    /// A row's heading, the window in its name: `5-hour limit`, `Fable weekly limit`.
    func rowTitle(_ id: PlanCheckLimit) -> String {
        if id.isMonthly { return "Monthly limit · weekly peaks" }
        return capitalized(PlanCheckDisplay.limitName(id)) + " limit"
    }

    /// The deciding limit first (ui-review step 6), the rest in the record's order. During a
    /// block, the limit that holds access, where one is named.
    func ordered(_ rows: [PlanCheckPanel.LimitRow]) -> [PlanCheckPanel.LimitRow] {
        let holder: PlanCheckLimit? = {
            if case .blocking = result.conclusion { return result.block?.returnsWith ?? result.block?.holding.first }
            return nil
        }()
        guard let first = decided?.limit ?? holder, let i = rows.firstIndex(where: { $0.limit == first }) else { return rows }
        var rows = rows
        rows.insert(rows.remove(at: i), at: 0)
        return rows
    }

    /// The key above the rows: only the symbols a bar uses.
    func legend(_ rows: [PlanCheckPanel.LimitRow]) -> [PlanCheckPanel.LegendItem] {
        let bars = rows.flatMap { $0.bars + [$0.open].compactMap { $0 } }
        var items: [PlanCheckPanel.LegendItem] = []
        if bars.contains(where: \.earlier) { items.append(.init(kind: .earlier, text: "Earlier reading")) }
        if bars.contains(where: \.ranOut) { items.append(.init(kind: .ranOut, text: "Counted run-out")) }
        if rows.contains(where: { $0.resetNote != nil }) {
            items.append(.init(kind: .atLeast, text: "At least: includes use before and after a reset."))
        }
        return items
    }

    /// Each limit's latest usable reading, for the overview card: the monthly and model limits
    /// too, whichever week it falls in, an older exact reading of the plan now where it is the
    /// latest. One that isn't from the account's latest poll, or whose window has since reset, is
    /// dated. A reading, never a peak or a sum across resets.
    func latest(_ rows: [PlanCheckPanel.LimitRow]) -> [PlanCheckPanel.Latest] {
        var lasts: [PlanCheckLimit: (at: Int, percent: Double, reset: Int?)] = [:]
        for limit in evidence.weeks.limits {
            if let p = limit.points.last(where: { $0.isUsable && $0.percent != nil }), let percent = p.percent {
                lasts[limit.id] = (p.at, percent, p.reset)
            }
        }
        for (id, r) in result.weeklyHistory.latestOlder where r.at > (lasts[id]?.at ?? Int.min) {
            lasts[id] = (r.at, r.percent, r.reset)
        }
        // The account's latest poll: every limit it reported carries its time, a withdrawn
        // reading's too, which has no figure.
        let newest = evidence.weeks.limits.compactMap(\.lastReadAt).max() ?? lasts.values.map(\.at).max() ?? now
        return rows.compactMap { row in
            guard let last = lasts[row.limit] else { return nil }
            let value = "\(floorPercent(last.percent))%"
            let prior = last.at < newest || (last.reset.map { $0 <= now } ?? false)
            var latest = PlanCheckPanel.Latest(limit: row.limit, title: row.title, percent: last.percent, value: value,
                                               spoken: "\(row.title), latest reading \(value)"
                                                   + (prior ? ", last read \(day(last.at))." : "."))
            if prior { latest.when = "Last read \(day(last.at))" }
            return latest
        }
    }

    /// What the plan costs a month where the developer pays: the price entered, else the list price.
    var monthly: PlanCheckPanel.Monthly? {
        let record = result.plan
        // As Compare plans: while a plan change is open or contested, no price is the plan's.
        guard result.payer.value == .developer, record.pending == nil, record.contested == nil else { return nil }
        if let entered = result.state.enteredPrice, entered.belongs(to: record, payer: result.payer.value),
           let value = entered.value {
            return .init(amount: value, currency: entered.currency, entered: true)
        }
        guard let price = record.price, let value = price.value else { return nil }
        return .init(amount: value, currency: price.currency, entered: false)
    }

    func window(_ id: PlanCheckLimit) -> String {
        if id.isMonthly { return "Monthly" }
        if id.isFiveHour { return "5-hour window" }
        if id.isWeekly { return "7-day window" }
        return DisplayFormatter.windowGrain(seconds: id.seconds).map { "\($0) window" } ?? "Window not known"
    }

    /// One week's bar: its highest reading, new or older, or what was proven across resets where
    /// that is more, as `at least`. A week with no figure has none.
    /// The use proven across resets where it is above the week's highest reading: of one weekly
    /// allowance only, never a sum of 5-hour windows.
    /// Compared unrounded, before any figure is formatted: 100.4 above a 99.9 peak is at least
    /// 100%, never the peak's 99%. The margin only absorbs a sum's floating-point noise.
    func lowerBound(_ row: PlanCheckHistory.Week) -> Double? {
        let peak = max(row.observed ?? -1, row.earlierPeak?.percent ?? -1)
        return row.limit.isWeekly ? row.atLeast.flatMap { $0 > peak + 1e-6 ? $0 : nil } : nil
    }

    /// The older reading a bar shows: above every new one.
    func shownEarlier(_ row: PlanCheckHistory.Week) -> EarlyLook.Older.Reading? {
        row.earlierPeak.flatMap { $0.percent > (row.observed ?? -1) ? $0 : nil }
    }

    /// How an older reading is known to be this account's, where not by its own login.
    enum Ownership: Equatable {
        case organizationOnly, noAccount
        var key: String {
            switch self {
            case .organizationOnly: return "Some were matched to this account by organization only."
            case .noAccount: return "Some were recorded before Kvotar told accounts apart."
            }
        }
        var spoken: String {
            switch self {
            case .organizationOnly: return "matched by organization only"
            case .noAccount: return "recorded without an account"
            }
        }
        var detail: String {
            switch self {
            case .organizationOnly: return "Kvotar matched it to this account by organization only."
            case .noAccount: return "It was recorded before Kvotar told accounts apart, and is counted as this account’s."
            }
        }
        var sentence: String {
            switch self {
            case .organizationOnly: return "That reading was matched to this account by organization only."
            case .noAccount: return "That reading was recorded before Kvotar told accounts apart."
            }
        }
    }

    func ownership(_ r: EarlyLook.Older.Reading) -> Ownership? {
        if r.noAccount { return .noAccount }
        if r.source == .claudeApp { return .organizationOnly }
        return nil
    }

    /// `labelled`: a week with no figure says `No data` above its dash; the oldest such weeks
    /// share one caption instead.
    func bar(_ row: PlanCheckHistory.Week, name: String, labelled: Bool = true) -> PlanCheckPanel.Bar {
        let older = shownEarlier(row)
        let peak = older?.percent ?? row.observed
        let lower = lowerBound(row)
        let percent = lower ?? peak
        let label = row.period.isOpen ? "This week" : day(weekEnd(row.period))
        // `*`: the reading's owner is known only as the note under Limits and weeks says.
        let owned = older.flatMap(ownership) == nil ? "" : "*"
        let short = percent.map { (lower != nil ? "≥\(floorPercent($0))%" : "\(floorPercent($0))%") + owned }
            ?? (labelled ? "No data" : "")
        // Marked where its run-out counts, as the line and the heading count it: a meter still
        // full from a run-out begun in an earlier week reads 100% here without a second one.
        let ranOut = row.hit?.claim.counts == true
        var spoken = [(row.period.isOpen ? "This week" : "Week to \(label)") + ": " + (percent.map {
            lower != nil ? "at least \(floorPercent($0))%" : "\(floorPercent($0))%"
        } ?? missingWord(row.missing))]
        if ranOut { spoken.append("ran out") }
        if let older {
            spoken.append("earlier reading")
            if let o = ownership(older) { spoken.append(o.spoken) }
        }
        if let reason = notCounted(row) { spoken.append("not counted: \(reason)") }
        return .init(period: row.period, label: label, percent: percent, short: short,
                     spoken: spoken.joined(separator: ", ") + ".", earlier: older != nil, ranOut: ranOut,
                     detail: percent == nil ? nil : weekDetail(row, name: name),
                     card: owned.isEmpty || percent == nil ? nil : limitsNote())
    }

    func missingWord(_ missing: PlanCheckHistory.Missing?) -> String {
        switch missing {
        case .beforeRecord?: return "before Kvotar’s records"
        case .notReported?: return "not reported"
        case .notRead?, nil: return "no readings"
        }
    }

    // MARK: A week's details

    func weekDetail(_ row: PlanCheckHistory.Week, name: String) -> PlanCheckPanel.WeekDetail {
        let detail = result.weekDetail(limit: row.limit, period: row.period)
        let title = "\(name) · " + (row.period.isOpen ? "this week" : "week to \(day(weekEnd(row.period)))")
        var lines: [String] = []
        // Only usable readings: one past its own deadline proves nothing of this week. A counted
        // older reading competes at its own time and precision.
        let usable = (detail?.readings ?? []).filter(\.isUsable)
        let newTop = usable.max { ($0.percent ?? 0, -$0.at) < ($1.percent ?? 0, -$1.at) }
        let counted = row.countedReading
        let olderIsTop = counted.map { c in newTop.map { c.percent > ($0.percent ?? 0) } ?? true } ?? false
        if olderIsTop, let c = counted {
            lines.append("Highest reading: \(floorPercent(c.percent))% \(when(c)), an earlier reading.")
            if let o = ownership(c) { lines.append(o.detail) }
        } else if let top = newTop, let p = top.percent {
            lines.append("Highest reading: \(floorPercent(p))% on \(dateTime(top.at)).")
        }
        if let last = usable.last, let l = last.percent, olderIsTop || last.at != newTop?.at {
            lines.append("Last reading: \(floorPercent(l))% on \(dateTime(last.at)).")
        }
        let uncounted = notCounted(row)
        if let older = row.earlierPeak {
            // Said once: where the highest line already is an earlier reading, no second line.
            if !olderIsTop {
                lines.append("An earlier reading reached \(floorPercent(older.percent))% \(when(older)).")
                if let o = ownership(older) { lines.append(o.detail) }
            }
            switch row.earlierClaim {
            case .assumedCurrentPlan?: lines.append("Kvotar assumes it was on your current plan.")
            case .otherTier? where uncounted == nil: lines.append("That reading was on another plan.")
            case .uncertain? where uncounted == nil: lines.append("Kvotar doesn’t know which plan that reading was on.")
            case .noInterval? where uncounted == nil: lines.append("Its week isn’t known, so it isn’t counted.")
            default: break
            }
        }
        if let uncounted { lines.append("Not counted: \(uncounted).") }
        if let hit = row.hit, hit.claim.counts, hit.newReading {
            lines.append("It reached 100% on \(day(hit.at)).")
        }
        if let least = lowerBound(row) {
            lines.append("Without the reset, this week would have needed at least \(floorPercent(least))% of the allowance.")
        }
        if let end = windowEnd(row.period) {
            // A Codex window cut short: said as such, its pressure by the limit that was high;
            // only on the account's weekly row and the row of that limit, as in the row's
            // summary: the other limits' weeks are not about it.
            if (row.limit.isAccount && row.limit.isWeekly) || end.limit == row.limit {
                lines.append("Ended early on \(dateTime(row.period.end)), before its reset due \(day(end.dueAt)).")
                if end.highEnough {
                    lines.append("\(end.name) was at \(floorPercent(end.percent))% when this window was reset.")
                } else if end.pressure {
                    lines.append("A saved reset ended it early.")
                }
            }
        } else if row.period.endedEarly {
            lines.append("Ended early on \(dateTime(row.period.end)).")
        } else if row.rescued { lines.append("A saved reset kept it open.") }
        else if row.possiblyRescued { lines.append("A reset may have kept it open. The readings don’t prove it.") }
        if row.onCredits { lines.append(PlanCheckDisplay.creditsSentence(row.creditsSpent, tool: tool)) }
        if row.closedAccess { lines.append("This limit closed access.") }
        if row.earlierClosedAccess {
            switch row.earlierClosedWhy {
            case .earlierPlan?: lines.append("Access closed on an earlier plan.")
            case .planChanging?: lines.append("Access closed while the plan was changing.")
            case .planUnclear?, nil: lines.append("Access closed while the plan was unclear.")
            }
        }
        if row.period.isOpen {
            lines.append("This week is still in progress.")
        } else {
            lines.append(row.covered ? "Readings cover the whole week."
                         : "Readings don’t cover the whole week, so use may have been higher.")
        }
        if let gap = row.period.gapBefore {
            let span = Fmt.span(seconds: gap.seconds)
            lines.append(gap.watched ? "Not used in the \(span) before this window."
                         : "No reading in the \(span) before this window.")
        }
        let resets = (detail?.resets ?? []).map(resetRow)
        return .init(title: title, lines: lines, resets: resets)
    }

    /// How a Codex window that ended before its reset ended: the highest limit just before, and
    /// whether that, a saved reset or the developer's Yes makes it pressure.
    func windowEnd(_ period: LimitWeeks.Week) -> (name: String, limit: PlanCheckLimit, percent: Double,
                                                  highEnough: Bool, pressure: Bool, dueAt: Int)? {
        guard period.endedEarly, let due = period.scheduledEnd,
              let reset = windowEnds.first(where: { period.holds($0.markAt) }),
              let end = reset.windowEnd else { return nil }
        let name = end.limit.model ?? "The weekly limit"
        let high = end.percent >= PlanCheckRules.tightPercent && end.answer != .denied
        return (name, end.limit, end.percent, high && end.pressure, end.pressure, due)
    }

    /// An older reading's time at its own precision: a moment, or an hour's highest.
    func when(_ r: EarlyLook.Older.Reading) -> String {
        r.hourly ? "in the hour from \(dateTime(r.at))" : "on \(dateTime(r.at))"
    }

    func resetRow(_ event: PlanCheckResult.ResetEvent) -> PlanCheckPanel.ResetRow {
        let r = event.reset
        var text = "Fell from \(floorPercent(r.usedAt))% on \(dateTime(r.at)), before its reset due \(day(r.oldDeadline))."
        // What the reset did: a model's own reset gives back that model's usage, which lowers
        // the account limit's reading part of the way.
        let models = r.fellWith.compactMap(\.model)
        if r.limit.isAccount, !models.isEmpty {
            text = "\(PlanCheckDisplay.joined(models)) usage was given back on \(day(r.at)). " + text
        }
        let proven = r.savedReset == .proven
        if proven { text += " The provider’s count shows a saved reset was used." }
        return .init(text: text, question: proven ? nil : "Did you use a saved reset?",
                     options: proven ? [] : [.init(label: "Yes", value: .confirmed), .init(label: "No", value: .denied),
                                             .init(label: "Not sure", value: .notSure)],
                     chosen: event.answer, reset: r)
    }

    func capitalized(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }
    func floorPercent(_ v: Double) -> String { PlanCheckDisplay.floorPercent(v) }
}
