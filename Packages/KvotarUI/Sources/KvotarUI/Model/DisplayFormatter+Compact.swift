import Foundation
import KvotarCore

// The compact overview's own decisions (item 14). Everything here reads values the formatter
// already derived — the money state, the limit selection, the credits' own amounts — and decides
// only how the overview leads. No forecast, threshold or money rule is changed here.

extension DisplayFormatter {

    /// The confirmed-charging lead: present only while credits are **paying** on a fresh reading
    /// (`MoneyState.charging` — credits on, a window spent, the cap not reached). A spent cap, a
    /// block with credits off, an armed meter, a positive prepaid balance and any stale reading
    /// all return `nil`, so the overview keeps its quota lead there.
    static func chargingLead(snapshot: QuotaSnapshot?, selection: AccountLimitSelection,
                             state: AppState, staleAsOf: Date?, readingAt: Date?,
                             now: Date) -> ChargingLead? {
        guard staleAsOf == nil, let extra = snapshot?.extraUsage,
              MoneyModel.moneyState(snapshot: snapshot) == .charging else { return nil }
        let orgManaged = extra.managedByOrganization
        let amount = extra.usedCredits.map { creditsUsed($0, extra) }
        let cap = creditsCap(extra).map { "\($0) cap" }
        let amountLine = ([amount == nil ? "Amount not reported" : "used this month", cap]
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
}
