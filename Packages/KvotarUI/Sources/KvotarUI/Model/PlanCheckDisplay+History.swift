import KvotarCore

extension PlanCheckDisplay.Parts {
    /// The limit and period a heading is about: what its dates are taken from.
    struct Decided: Equatable {
        let limit: PlanCheckLimit
        /// The week still open, not the completed weeks.
        let open: Bool
    }

    /// Comparable hits outside the recurrence window remain part of the assessment, on every
    /// limit's own record (a model counts its own run-outs, the 5-hour limit its counted
    /// blocks): each slot's counted run-out on the one timeline, older readings included, else,
    /// for the weekly limit, a new one.
    var earlierRunOuts: [(limit: PlanCheckLimit, dates: [Int])] {
        result.weeklyHistory.limits.compactMap { record in
            guard !record.limit.isMonthly else { return nil }
            let own = record.limit == .accountWeekly ? weekly : nil
            let dates = record.assessment.dropFirst(PlanCheckRules.recentWeeks).reversed().compactMap { slot -> Int? in
                if let hit = slot.hit, hit.claim.counts { return hit.at }
                return own?.runOuts.first(where: slot.period.holds)
            }
            return dates.isEmpty ? nil : (record.limit, Array(dates))
        }
    }

    var earlierPressure: (String, [String])? {
        let earlier = earlierRunOuts
        guard !earlier.isEmpty else { return nil }
        // Each limit on its own record: watched throughout the last four weeks (the weekly limit
        // by its watched weeks, any other by its own readings' gaps), and no counted hit in them.
        let watched = Set(evidence.watchedWeeks)
        let records = result.weeklyHistory.limits.filter { !$0.limit.isMonthly }
        let gaps = records.filter { record in
            let recent = record.assessment.prefix(PlanCheckRules.recentWeeks)
            if record.limit == .accountWeekly { return !recent.allSatisfy { watched.contains($0.period) } }
            let own = evidence.weeks.limits.first { $0.id == record.limit }.map { LimitWeeks.recentCompleted($0.weeks) } ?? []
            return !recent.allSatisfy(\.covered) || own.count < recent.count || !own.allSatisfy(\.isWatched)
        }.map(\.limit)
        let hits = records.filter { record in
            record.assessment.prefix(PlanCheckRules.recentWeeks).contains { $0.hit?.claim.counts == true || $0.closedAccess }
        }.map(\.limit)
        let facts = earlier.map { e in
            "You reached the \(PlanCheckDisplay.limitName(e.limit)) limit on \(PlanCheckDisplay.joined(e.dates.map(day)))."
        }
        // A short block in the recent weeks is a second fact, never a reason to drop the dates.
        let block = evidence.stops.isEmpty ? [] : [evidence.stops.count == 1
            ? "Kvotar also recorded one short block."
            : "Kvotar also recorded \(evidence.stops.count) short blocks."]
        let weeklyOnly = earlier.allSatisfy { $0.limit == .accountWeekly }
        let recentHit = !hits.isEmpty || !evidence.stops.isEmpty
        if gaps.isEmpty, !recentHit {
            return (weeklyOnly ? "No recent weekly pressure." : "No recent pressure.",
                    facts + block + [weeklyOnly ? "The last 4 weeks stayed below the limit." : "The last 4 weeks stayed below every limit."])
        }
        // A recent block or hit on a shorter limit: only the weekly limits stayed below.
        if gaps.isEmpty, !hits.contains(where: \.isWeekly) {
            let weeklies = records.filter { $0.limit.isWeekly }.count
            return ("No recent weekly pressure.",
                    facts + block + [weeklies == 1 ? "The last 4 weeks stayed below the weekly limit."
                                        : "The last 4 weeks stayed below every weekly limit."])
        }
        let gapLine = gaps.count == 1
            ? "Gaps in your \(PlanCheckDisplay.limitName(gaps[0])) limit’s last 4 weeks could hide higher usage."
            : "Gaps in the last 4 weeks could hide higher usage."
        return (weeklyOnly || recentHit ? "No recent weekly hits recorded." : "No recent hits recorded.",
                facts + block + [gapLine])
    }

    /// Report pressure in the open period separately from recurrence in completed weeks.
    var openPressure: (String, [String])? { openPressureOn?.said }

    /// The same, with the limit it is about.
    var openPressureOn: (said: (String, [String]), limit: PlanCheckLimit)? {
        for limit in evidence.weeks.limits where limit.id.isWeekly {
            guard let row = limit.weeks.first, row.week.isOpen, let mark = row.mark else { continue }
            let name = PlanCheckDisplay.limitName(limit.id)
            let headline: String
            switch mark {
            case .ranOut: headline = "You reached your \(name) limit this week."
            case .rescued: headline = "A saved reset gave you more \(name) usage this week."
            case .tight: headline = "Your \(name) limit is tight this week."
            }
            let detail = row.highestUsable.map { "The highest reading so far was \(PlanCheckDisplay.floorPercent($0))%." }
            return ((headline, [detail, "This week is still in progress."].compactMap { $0 }), limit.id)
        }
        return nil
    }

    /// `You have readings in 2 of the last 8 weeks.`: the thin-history count, which the evidence
    /// line already gives where it is shown.
    var thinHistoryCount: String {
        let periods = result.weeklyHistory.assessment
        let seen = periods.filter { $0.observed != nil || $0.earlierPeak != nil }.count
        // Codex may know fewer windows than eight: `both weeks`, never `all 2 weeks`.
        let all = seen == 1 ? "the one week" : seen == 2 ? "both weeks" : "all \(seen) weeks"
        return seen == periods.count
            ? "You have readings in \(all)."
            : "You have readings in \(seen) of the last \(periods.count) weeks."
    }

    /// Counts slots, never samples. A previous allowance is context, not evidence of fit.
    var thinHistory: (String, [String]) { thinHistoryOn.said }

    /// After one fact on thin evidence (ruling 28 a): why it changes nothing, for who pays.
    var thinAlone: String {
        result.payer.value == .company ? "That alone isn’t a reason to ask for more."
            : "That alone doesn’t justify paying more."
    }

    /// The card's one sentence for a single Codex window cut short at a high reading: the fact
    /// and why it changes nothing.
    func onePressureReason(_ end: LimitWeeks.WindowEnd) -> String {
        let pct = PlanCheckDisplay.floorPercent(end.percent)
        return result.payer.value == .company ? "One early reset at \(pct)% isn’t a reason to ask for more."
            : "One early reset at \(pct)% doesn’t justify paying more."
    }

    /// The heading for a single Codex window cut short at a high reading.
    func ranShortHeading(_ end: LimitWeeks.WindowEnd) -> String {
        end.limit.model.map { "Your \($0) weekly allowance ran short once." } ?? "One weekly allowance ran short."
    }

    /// A Codex window cut short at a high reading: the heading, then the week (named by the
    /// window's end, as its bar is), the limit by name, the percent, the last reading's own day
    /// where it is another day, and the reset, a saved one only where a Yes or the provider's
    /// count proves it. `clock` adds that reading's time, to tell apart two windows whose lines
    /// would read the same. Nil below the tight line or outside the weeks assessed.
    func ranShort(_ reset: LimitWeeks.EarlyReset, clock: Bool = false) -> (String, [String])? {
        guard let end = reset.windowEnd, end.percent >= PlanCheckRules.tightPercent,
              let window = result.weeklyHistory.assessment.map(\.period).first(where: { $0.holds(reset.markAt) })
        else { return nil }
        let who = end.limit.model ?? "your \(PlanCheckDisplay.limitName(end.limit)) limit"
        let saved = end.answer == .confirmed || reset.savedReset == .proven ? "a saved reset" : "a reset"
        let week = day(weekEnd(window))
        let read = day(reset.markAt)
        let when = (read == week ? "" : " on \(read)") + (clock ? " at \(self.clock(reset.markAt))" : "")
        return (ranShortHeading(end),
                ["In the week to \(week), \(who) reached \(PlanCheckDisplay.floorPercent(end.percent))%\(when) and \(saved) got you through."])
    }

    /// Each Codex window cut short at a high reading in the last four completed windows, newest
    /// first, whatever older windows did.
    var recentPressureResets: [LimitWeeks.EarlyReset] {
        let recent = result.weeklyHistory.assessment.map(\.period).filter { !$0.isOpen }.prefix(PlanCheckRules.recentWeeks)
        return windowPressure(in: Array(recent)).filter { ($0.windowEnd?.percent ?? 0) >= PlanCheckRules.tightPercent }
    }

    /// The same, with the limit and period its heading is about.
    var thinHistoryOn: (said: (String, [String]), on: Decided) {
        if let open = openPressureOn { return (open.said, .init(limit: open.limit, open: true)) }
        let weekly = Decided(limit: .accountWeekly, open: false)
        let thisWeek = Decided(limit: .accountWeekly, open: true)
        let history = result.weeklyHistory
        let periods = history.assessment
        let seen = periods.filter { $0.observed != nil || $0.earlierPeak != nil }.count
        let count = thinHistoryCount
        let current = periods.compactMap(\.observed).max()
        let earlierRow = periods.filter { $0.earlierPeak != nil }
            .max { ($0.earlierPeak?.percent ?? 0) < ($1.earlierPeak?.percent ?? 0) }
        let earlier = earlierRow?.earlierPeak
        let pct = PlanCheckDisplay.floorPercent
        // Ruling 11: a change of allowance is raised only where another plan is on record for
        // the reading; on the plan now, say so and what is still missing.
        func afterEarlier(_ claim: EarlyLook.Hit.Claim?) -> [String] {
            switch claim {
            case .otherTier?: return ["Check whether your allowance has changed since then."]
            case .counted?, .assumedCurrentPlan?:
                return ["That reading was on your current plan.", thinAlone]
            default:
                return ["Kvotar doesn’t know which plan that reading was on.", thinAlone]
            }
        }

        if let open = history.open, let peak = open.observed, peak >= PlanCheckRules.tightPercent {
            return (("This week’s highest reading was \(pct(peak))%.",
                     ["Check when your weekly allowance resets."]), thisWeek)
        }
        // Rulings 20 and 24: a week whose use across a reset passed the allowance leads with what
        // that means; the figure, the one its bar shows, and why are the line below. Only where
        // the figure shown is above 100%, so rounding never makes "wasn’t enough" look unsupported:
        // a figure shown as 100% says the allowance was used in full.
        if let over = periods.filter({ ($0.atLeast ?? 0) > PlanCheckRules.fullPercent })
            .max(by: { ($0.atLeast ?? 0) < ($1.atLeast ?? 0) }), let sum = over.atLeast {
            let above = sum.rounded(.down) > PlanCheckRules.fullPercent
            return ((above ? "One weekly allowance wasn’t enough." : "You used a full weekly allowance.",
                     ["In the week ending \(day(weekEnd(over.period))), you used at least \(pct(sum))% of one weekly allowance across a reset.",
                      PlanCheckDisplay.largerAllowance]), weekly)
        }
        // Ruling 23c: a Codex window that ended early under pressure is the reason to look,
        // whatever the other windows read; with no full window behind it nothing says it fits.
        let ends = windowPressure(in: periods.map(\.period).filter { !$0.isOpen })
        if let last = ends.first, let end = last.windowEnd {
            let k = ends.count
            // One window is not a pattern (coordinator, c6-2): it leads, dated by the window's own
            // end, and the next line says what is still missing. No advice to change plans.
            if k == 1, let said = ranShort(last) {
                // The limit the heading names: its weeks are the evidence, its row leads.
                return ((said.0, said.1 + [thinAlone]), .init(limit: end.limit, open: false))
            }
            let times = k == 1 ? "once" : k == 2 ? "twice" : "\(k) times"
            // Each end said as what it was: near a limit only where one read high; a Yes at a low
            // reading is a saved reset used, nothing more.
            let high = ends.compactMap(\.windowEnd).filter { $0.percent >= PlanCheckRules.tightPercent }
            let heading: String
            if high.isEmpty {
                heading = k == 1 ? "You used a saved reset one week." : "You used a saved reset in \(k) weeks."
            } else if high.count < k {
                heading = "Your weekly window ended early under pressure \(times)."
            } else {
                heading = end.limit.model.map { "Your weekly window ended with \($0) near its limit \(times)." }
                    ?? "Your weekly window ended near its limit \(times)."
            }
            // A saved reset used at a low reading is no reason to look at a larger allowance.
            let advice = high.isEmpty ? nil : PlanCheckDisplay.largerAllowance
            return ((heading, [windowEndSentence(last), advice].compactMap { $0 }), weekly)
        }
        if let hit = evidence.weeks.limits.first(where: { limit in
            (limit.id.isFiveHour || limit.id.model != nil) &&
            limit.weeks.filter { !$0.week.isOpen }.prefix(PlanCheckRules.assessmentWeeks)
                .contains { $0.mark == .ranOut }
        }) {
            return (("Your \(PlanCheckDisplay.limitName(hit.id)) limit reached 100%.",
                     ["Check whether that limit interrupted your work before changing plans."]),
                    .init(limit: hit.id, open: false))
        }
        if let earlier, earlier.percent > (current ?? -1) {
            return (("An earlier weekly reading reached \(pct(earlier.percent))%.",
                     [count] + [ownership(earlier)?.sentence].compactMap { $0 } + afterEarlier(earlierRow?.earlierClaim)), weekly)
        }
        if let current {
            // A low reading on thin evidence: the fact alone, nothing about what would show more.
            let next: String?
            if current >= PlanCheckRules.tightPercent {
                next = "Check whether busy weeks like this one interrupted your work."
            } else if seen == periods.count, seen >= PlanCheckRules.assessmentWeeks {
                next = "Hold off on switching because gaps could hide higher usage."
            } else {
                next = nil
            }
            return (("Your highest weekly reading was \(pct(current))%.", [count] + [next].compactMap { $0 }), weekly)
        }
        if let open = history.open, let peak = open.observed {
            return (("This week’s highest reading was \(pct(peak))%.",
                     ["Check back after the weekly reset."]), thisWeek)
        }
        if let peak = history.open?.earlierPeak {
            return (("An earlier weekly reading reached \(pct(peak.percent))%.",
                     [ownership(peak)?.sentence].compactMap { $0 } + afterEarlier(history.open?.earlierClaim)), thisWeek)
        }
        // With no weekly window Codex has no weeks (ruling 23): the 5-hour limit's own readings
        // of the last 30 days give its highest.
        let lastDays = Int(result.asOf.timeIntervalSince1970) - 30 * 86_400
        if let short = evidence.weeks.limits.first(where: { $0.id.isFiveHour }),
           let peak = short.weeks.prefix(PlanCheckRules.assessmentWeeks).compactMap(\.highestUsable).max()
            ?? (short.weeks.isEmpty
                ? short.points.filter { $0.at >= lastDays && $0.isUsable }.compactMap(\.percent).max() : nil) {
            return (("Your highest 5-hour reading was \(pct(peak))%.",
                     ["A weekly reading would help assess longer stretches of work."]),
                    .init(limit: short.id, open: false))
        }
        return (("No weekly readings yet.", ["A weekly reading will show how close you came to the limit."]), weekly)
    }
}
