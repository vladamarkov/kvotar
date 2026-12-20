import Foundation
import KvotarCore

/// The Overview page (rulings 25 b, 27 b): what the developer pays, one card per account with its
/// recommendation, and who pays and the cost details behind one disclosure. Every card is its own
/// account's panel, so nothing is pooled but the price total, and no recommendation is written a
/// second time.
public struct PlanCheckOverview: Sendable, Equatable {

    public struct Link: Sendable, Equatable {
        public let tool: Tool
        public let title: String
    }

    public struct Card: Sendable, Equatable {
        public let tool: Tool
        /// `Claude · Max`.
        public let title: String
        public let account: String?
        /// `$100/mo`, `Company paid`; nil where no price is known.
        public let price: String?
        /// Drawn under `Who pays and cost details`, never on the card. Nil with no panel: no
        /// account to choose for.
        public let payer: PlanCheckPanel.PayerChoice?
        /// The icon beside the heading; nil while the tab has no panel.
        public let kind: PlanCheckPanel.Recommendation.Kind?
        /// The tab's recommendation, word for word, or what the tab says while it has no panel.
        public let heading: String
        /// One sentence of why: the recommendation's reason; nil without one.
        public let reason: String?
        /// `Review Claude ›`.
        public let review: String
        /// A kept result's note: `Kept from 9:00 am …` or `Past result · Last updated at …`.
        public var note: String? = nil
        /// A failed save of this account's payer, shown at its control.
        public var notice: String? = nil
        /// Ruling 13's line where the tab has one: `Assumes you were on Claude Max the whole time.`
        public var assumes: String? = nil
    }

    /// `Your personal subscriptions`, or `Your subscriptions` with no plan marked I pay.
    public let title: String
    /// `$120 / month`: the plans marked I pay with a known price; nil with none.
    public let total: String?
    /// Nil where no plan is marked I pay: there is no total to explain.
    public let totalNote: String?
    public let cards: [Card]
    /// `$1,440 over 12 months`, and its note and the link to Compare plans; nil with no total.
    public let yearly: String?
    public let yearlyNote: String
    /// Compare plans for a plan marked I pay, opened over the Overview (ruling 26 a): one link,
    /// or with two personal plans one each (`Compare Claude plans ›`). Empty with no total.
    public let links: [Link]
    /// `Read at 9:00 am`: the oldest of the cards' reads.
    public let footer: String?
    /// The disclosure under the cards with the payer controls, the notes and the links.
    public var details: String { PlanCheckDisplay.Overview.details }
}

extension PlanCheckDisplay {

    public enum Overview {
        public static let personal = "Your personal subscriptions"
        public static let neutral = "Your subscriptions"
        public static let totalNote = "Only plans marked “I pay” count toward your total."
        public static let yearlyNote = "Based on monthly list prices or the amounts you entered. Tax, extras and reimbursements are unknown."
        public static let link = "Compare plans and edit prices ›"
        public static func link(_ tool: Tool) -> String { "Compare \(toolName(tool)) plans ›" }
        public static let details = "Who pays and cost details"
        public static let companyPaid = "Company paid"
        public static let spoken = "Plan Check pages"
        public static let title = "Plan Check"
        public static let page = "Overview"
        public static let unknownPrices = "Plans with no known price aren’t counted."
        public static let mixedCurrencies = "Prices in different currencies aren’t added together."
        public static let unreadNotCounted = "Plans Kvotar couldn’t read just now aren’t counted."
        public static func read(_ date: Date) -> String { "Read at \(Fmt.clock(date))" }
    }

    /// One entry per tool offered: its panel where one is shown, else what its tab says now.
    public struct OverviewEntry {
        public let tool: Tool
        public let panel: PlanCheckPanel?
        /// The payer shown, a click included; nil uses the panel's.
        public let payer: PlanCheckPanel.PayerChoice?
        public let quiet: String
        public let readAt: Date?
        /// A panel kept after a failed read, with its note; `expired` past its own deadline.
        public var kept: (note: String, expired: Bool)? = nil
        public var notice: String? = nil
    }

    public static func overview(_ entries: [OverviewEntry]) -> PlanCheckOverview {
        var cards: [PlanCheckOverview.Card] = []
        var mine: [PlanCheckPanel.Monthly] = []
        var priced: [Tool] = []
        var anyMine = false
        var unpriced = false
        var unread = false
        for e in entries {
            let payer = e.payer ?? e.panel?.identity.payerChoice
            let pays = payer?.chosen == .developer
            // Past its own deadline a kept result is history: no advice, readings or price of
            // it count as current (review c6-1, must fix 4).
            let expired = e.kept?.expired == true
            anyMine = anyMine || pays
            var price: String?
            if payer?.chosen == .company {
                price = Overview.companyPaid
            } else if pays, expired {
                unread = true
            } else if pays, let m = e.panel?.monthly {
                price = money(m.amount, currency: m.currency) + "/mo"
                mine.append(m)
                priced.append(e.tool)
            } else if pays {
                unpriced = true
            }
            let rec = expired ? nil : e.panel?.recommendation
            // Set aside: the facts, and no advice.
            let aside = rec?.setAside == true
            var card = PlanCheckOverview.Card(
                tool: e.tool, title: e.panel?.identity.cardTitle ?? toolName(e.tool),
                account: e.panel?.identity.account, price: price, payer: payer,
                kind: aside ? nil : rec?.kind,
                heading: aside ? setAside : rec?.heading ?? (expired ? couldNotRead : e.quiet),
                reason: rec?.reason, review: "Review \(toolName(e.tool)) ›")
            card.note = e.kept?.note
            card.notice = e.notice
            card.assumes = expired ? nil : e.panel?.assumes
            cards.append(card)
        }
        let currencies = Set(mine.map(\.currency))
        let sum = currencies.count == 1 ? mine.reduce(Decimal(0)) { $0 + $1.amount } : nil
        let currency = currencies.first
        var note = Overview.totalNote
        if currencies.count > 1 { note += " " + Overview.mixedCurrencies }
        else if unpriced, sum != nil { note += " " + Overview.unknownPrices }
        if unread, sum != nil { note += " " + Overview.unreadNotCounted }
        let reads = entries.compactMap(\.readAt)
        return .init(title: anyMine ? Overview.personal : Overview.neutral,
                     total: sum.map { money($0, currency: currency) + " / month" },
                     totalNote: anyMine ? note : nil, cards: cards,
                     yearly: sum.map { money($0 * 12, currency: currency) + " over 12 months" },
                     yearlyNote: Overview.yearlyNote,
                     links: sum == nil ? [] : priced.map {
                         .init(tool: $0, title: priced.count == 1 ? Overview.link : Overview.link($0))
                     },
                     footer: reads.min().map(Overview.read))
    }
}
