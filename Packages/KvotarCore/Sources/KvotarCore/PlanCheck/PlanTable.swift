import Foundation

/// The plan check's table of plans (docs/spec/stops-and-plan-check.md, "The plan table"):
/// `Resources/plans.json`, bundled into the app target beside `pricing.json`. A row names a plan by
/// the provider's own field values, never by a label, with its list price, who pays, who chooses it,
/// its smaller and larger neighbour, whether it can buy usage credits, and the pages each fact was
/// read from. Nothing about which limits a plan has is in the file.
///
/// Only the pairs the providers' pages compare are stated, in `largerLimits`, and only the plans a
/// page says one saved reset renews several limits for, in `savedResets`.
public struct PlanTable: Sendable, Equatable, Decodable {

    /// A field value a row matches: the provider sends strings and flags.
    public enum FieldValue: Sendable, Equatable, Hashable, Decodable {
        case text(String)
        case flag(Bool)

        public init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let flag = try? c.decode(Bool.self) {
                self = .flag(flag)
            } else {
                self = .text(try c.decode(String.self))
            }
        }
    }

    /// One field set a row matches: every field in it must hold the value. Keys are the provider's
    /// own names: `plan_type` (Codex), `subscription_type` (the Claude credential),
    /// `has_claude_pro`, `has_claude_max`, `rate_limit_tier`, `seat_tier`, `organization_type`.
    public typealias Match = [String: FieldValue]

    /// A plan, `none` (there is no such plan) or `unknown` (no page says).
    public enum Neighbour: Sendable, Equatable, Decodable {
        case plan(String)
        case none
        case unknown

        public init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer().decode(String.self)
            switch value {
            case "none": self = .none
            case "unknown": self = .unknown
            default: self = .plan(value)
            }
        }

        public var planId: String? {
            if case .plan(let id) = self { return id }
            return nil
        }
    }

    public enum Payer: String, Sendable, Equatable, Codable {
        case developer, company, unknown
    }

    public enum ChosenBy: String, Sendable, Equatable, Decodable {
        case developer, administrator, unknown
    }

    /// Whether the plan can buy usage credits, as a page says; `unknown` where none does.
    public enum CreditsAnswer: String, Sendable, Equatable, Decodable {
        case yes, no, unknown
    }

    public struct Source: Sendable, Equatable, Decodable {
        public let url: String
        /// `yyyy-MM-dd`: the day the page was read.
        public let readOn: String
        /// What the page supports: `name`, `match`, `price`, `larger`, `credits`, ...
        public let supports: [String]
        /// How a fact the page alone does not show was confirmed.
        public let note: String?

        enum CodingKeys: String, CodingKey {
            case url, supports, note
            case readOn = "read_on"
        }
    }

    public struct Price: Sendable, Equatable, Decodable {
        /// Exact decimal text, major units, per month.
        public let amount: String
        public let currency: String
        /// The day the price was read, and the last day it holds, if known.
        public let from: String
        public let until: String?

        public var value: Decimal? { Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX")) }
    }

    public struct Credits: Sendable, Equatable, Decodable {
        public let value: CreditsAnswer
        public let source: Source?
    }

    public struct Row: Sendable, Equatable, Decodable {
        public let id: String
        /// `claude` or `codex`.
        public let tool: String
        /// The plan's name as the provider writes it. Nil: the popover badge's name is used.
        public let name: String?
        /// The field sets that identify the plan; any one is enough.
        public let match: [Match]
        /// The rate-limit tier decides which of several rows with the same fields this is. A tier
        /// in `tiers` is confirmed; any other keeps the name and the use, without a price.
        public let tierDecidesPrice: Bool
        public let tiers: [String]?
        /// The monthly list price; nil where none is published for one person.
        public let price: Price?
        public let payer: Payer
        public let chosenBy: ChosenBy
        public let smaller: Neighbour
        public let larger: Neighbour
        /// The larger plan is offered only once the person says which seat they hold.
        public let largerIfSeatConfirmed: Bool
        public let credits: Credits
        public let sources: [Source]

        enum CodingKeys: String, CodingKey {
            case id, tool, name, match, tiers, price, payer, smaller, larger, credits, sources
            case tierDecidesPrice = "tier_decides_price"
            case chosenBy = "chosen_by"
            case largerIfSeatConfirmed = "larger_if_seat_confirmed"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            tool = try c.decode(String.self, forKey: .tool)
            name = try c.decodeIfPresent(String.self, forKey: .name)
            match = try c.decode([Match].self, forKey: .match)
            tierDecidesPrice = try c.decode(Bool.self, forKey: .tierDecidesPrice)
            tiers = try c.decodeIfPresent([String].self, forKey: .tiers)
            price = try c.decodeIfPresent(Price.self, forKey: .price)
            payer = try c.decode(Payer.self, forKey: .payer)
            chosenBy = try c.decode(ChosenBy.self, forKey: .chosenBy)
            smaller = try c.decode(Neighbour.self, forKey: .smaller)
            larger = try c.decode(Neighbour.self, forKey: .larger)
            largerIfSeatConfirmed =
                try c.decodeIfPresent(Bool.self, forKey: .largerIfSeatConfirmed) ?? false
            credits = try c.decode(Credits.self, forKey: .credits)
            sources = try c.decode([Source].self, forKey: .sources)
        }

        /// Whether `other` shares a field set with this row, so one answer can fit both.
        public func overlaps(_ other: Row) -> Bool {
            tool == other.tool && match.contains { other.match.contains($0) }
        }
    }

    /// The limits a larger plan is stated to have more of than a smaller one, for exactly one pair.
    public struct LargerLimits: Sendable, Equatable, Decodable {
        public let from: String
        public let to: String
        /// `five_hour`, `weekly`.
        public let limits: [String]
        public let source: Source
    }

    /// One saved reset renews all of `limits` on `plan`, as a page states.
    public struct SavedResetStatement: Sendable, Equatable, Decodable {
        public let plan: String
        public let limits: [String]
        public let source: Source
    }

    public let version: String
    /// `yyyy-MM-dd`: the day every page was last read.
    public let checked: String
    public let plans: [Row]
    public let largerLimits: [LargerLimits]
    public let savedResets: [SavedResetStatement]

    enum CodingKeys: String, CodingKey {
        case version, checked, plans
        case largerLimits = "larger_limits"
        case savedResets = "saved_resets"
    }

    public func row(_ id: String) -> Row? { plans.first { $0.id == id } }

    /// How old the table may be, in whole UTC days, before its pages must be read again.
    public static let stalenessLimitDays = 90

    /// Whole UTC days from the `yyyy-MM-dd` stamp to `now`: negative for a stamp in the future,
    /// nil for one that is not a real day. The same rule as the price table's `ageInDays`.
    public static func ageInDays(of stamp: String, asOf now: Date = Date()) -> Int? {
        let parts = stamp.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2]
        else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day))
        else { return nil }
        // A day that overflows ("2026-13-40") is normalised by the calendar: not a real day.
        let echo = calendar.dateComponents([.year, .month, .day], from: date)
        guard echo.year == year, echo.month == month, echo.day == day else { return nil }
        let today = calendar.startOfDay(for: now)
        return calendar.dateComponents([.day], from: date, to: today).day
    }

    /// The bundled table, or nil when the file is missing or cannot be decoded: one log line,
    /// naming no value. Without it the plan check shows the provider's own plan word and no price.
    public static func load(bundle: Bundle = .main) -> PlanTable? {
        guard let url = bundle.url(forResource: "plans", withExtension: "json") else {
            Logger.warning("Bundled plans.json not found", component: .planCheck)
            return nil
        }
        do {
            return try JSONDecoder().decode(PlanTable.self, from: Data(contentsOf: url))
        } catch {
            Logger.warning("Bundled plans.json decode failed", component: .planCheck,
                           metadata: ["error": String(describing: type(of: error))])
            return nil
        }
    }
}
