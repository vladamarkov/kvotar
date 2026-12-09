import Foundation
import KvotarCore

// The compact overview's own decisions (item 14). Everything here reads values the formatter
// already derived — the money state, the limit selection, the credits' own amounts — and decides
// only how the overview leads. No forecast, threshold or money rule is changed here.

extension DisplayFormatter {

    /// The one decision both charging surfaces — the menu bar's currency slot and the popover's
    /// charging lead — read (item 14): the **effective** reading still confirms that credits pay.
    /// A spent window that has passed its reset (with the usual tolerance) no longer counts, so
    /// the money headline cannot outlive the quota row the selection already discarded. The
    /// caller withholds it for a stale or historical reading.
    static func confirmsCharging(snapshot: QuotaSnapshot?, now: Date) -> Bool {
        guard let snapshot else { return false }
        return MoneyModel.moneyState(snapshot: snapshot.degradingExpiredWindows(now: now))
            == .charging
    }

    /// The confirmed-charging lead: present only while credits are **paying** on a fresh reading
    /// (`MoneyState.charging` — credits on, a window spent, the cap not reached). A spent cap, a
    /// block with credits off, an armed meter, a positive prepaid balance and any stale reading
    /// all return `nil`, so the overview keeps its quota lead there.
    static func chargingLead(snapshot: QuotaSnapshot?, selection: AccountLimitSelection,
                             state: AppState, staleAsOf: Date?, readingAt: Date?,
                             now: Date) -> ChargingLead? {
        guard staleAsOf == nil, let extra = snapshot?.extraUsage,
              confirmsCharging(snapshot: snapshot, now: now) else { return nil }
        let orgManaged = extra.managedByOrganization
        let amount = extra.usedCredits.map { creditsUsed($0, extra) }
        let cap = creditsCap(extra).map { "\($0) cap" }
        let amountLine = ([amount == nil ? amountNotReported : "used this month", cap]
            .compactMap { $0 }).joined(separator: " · ")
        var progress: Double?
        if let used = extra.usedCredits, let capMajor = extra.monthlyLimitMajor, capMajor > 0 {
            let share = NSDecimalNumber(decimal: used / capMajor).doubleValue
            progress = min(max(share, 0), 1)
        }
        // The organization's meter runs on the calendar month (§8.0.4); a self-serve account's
        // cycle is not reported, so no reset is claimed for it.
        let reset = orgManaged
            ? MonthlyLimit.nextCalendarMonthStartUTC(after: now)
                .map { "Credit cap resets \(Fmt.monthDay($0))" }
            : nil
        let quotaRow = selection.hero.map {
            otherLimitRow($0, label: accountRowLabel($0), tool: snapshot?.tool ?? .claude,
                          state: state, snapshot: snapshot, staleAsOf: nil,
                          readingAt: readingAt, decision: selection.decision, now: now)
        }
        return ChargingLead(
            caption: "Usage credits · Charging now",
            amount: amount, amountLine: amountLine, progress: progress,
            payer: orgManaged ? "Your organization is paying for new requests."
                              : "Your usage credits are paying for new requests.",
            reset: reset, quotaRow: quotaRow)
    }

    // MARK: Forecast details / Reading details

    /// The overview's disclosure, decided once from the verdict that was drawn, the selected
    /// limit, its published evidence and the reading's freshness (item 14).
    static func detailsDisclosure(header h: HeaderSection, snapshot: QuotaSnapshot?,
                                  staleAsOf: Date?, now: Date) -> DetailsDisclosure {
        let source = h.sourceTag
        // The closed row states the reading's age once. A fresh reading: its age (amber when
        // older than expected). A stale one: its as-of stamp, unless the verdict above already
        // says when it last knew.
        var summary: String?
        var warning = false
        if let age = source?.age {
            summary = age
            warning = source?.ageIsAmber ?? false
        } else if let staleAsOf {
            let above = [h.verdict?.line1, h.verdict?.line2].compactMap { $0 }.joined(separator: " ")
            let stamp = asOfStamp(staleAsOf, now: now)
            let clock = Fmt.clockPastInSentence(staleAsOf, from: now)
            if !above.contains(stamp) && !above.contains(clock) { summary = "as of \(stamp)" }
        }
        let family = h.verdictFamily
        let heroID = h.limit?.id

        // The limit being forecast publishes its own measured rate, and only that limit's.
        func gatedBurn() -> HeaderFact? {
            guard let fact = h.accountBurn, case .shown = fact.availability,
                  fact.limitID == (heroID ?? fact.limitID) else { return nil }
            return fact
        }

        // The monthly family: its own evidence — daily pace, amount of cap, time to reset.
        if family == .monthly, let monthly = monthlyLayoutLimit(snapshot) {
            let reached = monthlyReached(snapshot: snapshot, monthly: monthly)
            let resetDate = Fmt.monthDay(monthly.resetsAt)
            var facts: [LabeledRow] = []
            let pace = staleAsOf == nil && !reached ? monthly.pacePerDay(now: now) : nil
            if let pace {
                facts.append(LabeledRow(label: "Daily pace", value: paceToken(pace, unit: monthly.unit)))
            }
            facts.append(LabeledRow(label: "Used", value: usedOfLimitText(monthly)))
            let phrase = staleAsOf == nil ? weeklyResetPhrase(monthly.resetsAt, now: now) : nil
            facts.append(LabeledRow(label: "Resets",
                                    value: phrase.map { "\(resetDate) · in \($0)" } ?? resetDate))
            // A measured hourly rate is its own evidence: early in a cycle it can be published
            // before a daily average exists (that needs a full day), and then stands alone.
            let hourly = staleAsOf == nil && !reached ? gatedBurn() : nil
            let forecast = pace != nil || hourly != nil
            return DetailsDisclosure(
                title: forecast ? DetailsDisclosure.forecastTitle : DetailsDisclosure.readingTitle,
                facts: facts, burn: hourly,
                anatomy: nil, source: source,
                closedSummary: summary, closedSummaryIsWarning: warning)
        }

        // A block, a spend stop, a condition or a stale reading is a fact, not a forecast. A
        // block still shows its inputs — they state its cause — but never a rate.
        let factual: Bool = {
            if staleAsOf != nil { return true }
            switch family {
            case .overQuota?, .spendControl?, .signInExpired?, .reconnecting?, .unknown?,
                 .idle?, .nullWindow?, .notStarted?, .measuring?, .monthly?:
                return true
            default:
                return false
            }
        }()
        let burn = factual ? nil : gatedBurn()
        // The raw rate leaves the anatomy: it is published once, above, or not at all when the
        // sample is too short to publish. The consequence (runway, stop, shortfall) stays.
        // A calm week with no verdict line still forecasts: its projection is the anatomy.
        let anatomy = (h.verdict?.anatomy ?? h.projection).map { a in
            VerdictAnatomy(rows: a.rows.filter { !$0.label.hasPrefix("Burn") },
                           comparison: a.comparison, flip: a.flip)
        }
        let forecast = !factual && (anatomy != nil || burn != nil)
        return DetailsDisclosure(
            title: forecast ? DetailsDisclosure.forecastTitle : DetailsDisclosure.readingTitle,
            burn: burn, anatomy: anatomy, source: source,
            closedSummary: summary, closedSummaryIsWarning: warning)
    }
}

/// What the compact controls say to assistive technology (item 14). Display copy, so it lives
/// with the formatter rather than in the views.
enum CompactSpoken {
    static let olderThanExpected = "older than expected"
    static let showExplanation = "Show explanation"

    /// `Usage credits · Off, Prepaid $30.24` — the title, any subtitle, and the trailing fact
    /// the closed row shows.
    static func disclosureLabel(title: String, subtitle: String?, fact: String?) -> String {
        [title, subtitle, fact].compactMap { $0 }.joined(separator: ", ")
    }

    /// The disclosure state, plus the age warning the amber colour carries visually.
    static func disclosureValue(expanded: Bool, factIsWarning: Bool) -> String {
        let state = expanded ? "expanded" : "collapsed"
        return factIsWarning ? "\(state), \(olderThanExpected)" : state
    }

    /// The disclosure's help button: `About Usage breakdown`.
    static func helpLabel(_ title: String) -> String { "About \(title)" }

    static func disclosureHint(expanded: Bool) -> String {
        expanded ? "Collapses this section" : "Expands this section"
    }

    /// A reading's age as the closed row speaks it: `Read 35s ago`; a stale stamp as-is.
    static func age(_ summary: String) -> String {
        summary.hasPrefix("as of") ? summary : "Read \(summary)"
    }

    /// The charging lead's amount as one phrase: `€29.96 used this month · €70.00 cap`.
    static func chargingAmount(_ lead: ChargingLead) -> String {
        lead.amount == nil ? lead.amountLine : "\(lead.heroText) \(lead.amountLine)"
    }

    /// A limit row's value with its status word: `92% left, running low`.
    static func limitValue(_ value: String, status: String?) -> String {
        [value, status].compactMap { $0 }.joined(separator: ", ")
    }
}
