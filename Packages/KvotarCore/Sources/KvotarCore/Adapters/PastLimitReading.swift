import Foundation

/// One limit reading a tool recorded before Kvotar was watching (docs/spec/stops-and-plan-check.md,
/// "Past limit readings"): a percent used at an instant, for one window of one limit. It holds
/// numbers, the provider's own limit id, name and plan word, and an account key; nothing else.
///
/// Two readings are the same only when every field is equal. Readings are ordered by `readAt`,
/// then `resetsAt` (none first), then `usedPct`, then the rest, so the order a file listed them
/// in never matters.
public struct PastLimitReading: Sendable, Hashable, Comparable {

    /// Where the reading was found.
    public enum Source: String, Sendable, Hashable, CaseIterable {
        /// A token line of a Codex session log.
        case codexLog = "codex_log"
        /// The Claude desktop app's own file of limit readings.
        case claudeApp = "claude_app"
    }

    /// Which window of the limit: the main (shorter) one or the second one.
    public enum Slot: String, Sendable, Hashable, CaseIterable {
        case primary, secondary
    }

    /// The `limitKey` of the account's own limit; a model's own limit keeps its id.
    public static let accountLimit = ""

    public var tool: Tool
    public var source: Source
    /// The session's owner, or the proven account the file was read for; nil when the session
    /// has no owner.
    public var account: AccountKey?
    /// The line's or sample's own time, unix seconds.
    public var readAt: Int
    /// `accountLimit` for the account's limit, else the model limit's id.
    public var limitKey: String
    public var limitName: String?
    public var slot: Slot
    /// As read: 0 or more, with no upper cap.
    public var usedPct: Double
    /// Nil when none was given, or the window had not started.
    public var resetsAt: Int?
    public var windowSeconds: Int?
    public var planType: String?

    public init(tool: Tool, source: Source, account: AccountKey?, readAt: Int,
                limitKey: String = PastLimitReading.accountLimit, limitName: String? = nil,
                slot: Slot, usedPct: Double, resetsAt: Int? = nil, windowSeconds: Int? = nil,
                planType: String? = nil) {
        self.tool = tool
        self.source = source
        self.account = account
        self.readAt = readAt
        self.limitKey = limitKey
        self.limitName = limitName
        self.slot = slot
        self.usedPct = usedPct
        self.resetsAt = resetsAt
        self.windowSeconds = windowSeconds
        self.planType = planType
    }

    /// The order rows are written and read in.
    public static func < (lhs: PastLimitReading, rhs: PastLimitReading) -> Bool {
        lhs.sortKey.lexicographicallyPrecedes(rhs.sortKey)
    }

    private var sortKey: [SortPart] {
        [.int(readAt), .optionalInt(resetsAt), .double(usedPct), .text(tool.rawValue),
         .text(source.rawValue), .optionalText(account?.rawValue), .text(limitKey),
         .optionalText(limitName), .text(slot.rawValue), .optionalInt(windowSeconds),
         .optionalText(planType)]
    }

    private enum SortPart: Comparable {
        case int(Int), optionalInt(Int?), double(Double), text(String), optionalText(String?)

        static func < (lhs: SortPart, rhs: SortPart) -> Bool {
            switch (lhs, rhs) {
            case (.int(let a), .int(let b)): return a < b
            case (.double(let a), .double(let b)): return a < b
            case (.text(let a), .text(let b)): return a < b
            case (.optionalInt(let a), .optionalInt(let b)):
                switch (a, b) {
                case (nil, nil): return false
                case (nil, _): return true
                case (_, nil): return false
                case (let a?, let b?): return a < b
                }
            case (.optionalText(let a), .optionalText(let b)):
                switch (a, b) {
                case (nil, nil): return false
                case (nil, _): return true
                case (_, nil): return false
                case (let a?, let b?): return a < b
                }
            default: return false
            }
        }
    }
}
/// A source of past limit readings that belongs to a proven account (the Claude desktop app's
/// file). The coordinator reaches it through this protocol, so tests give it a fake.
public protocol PastLimitSource: Sendable {
    /// The readings of `expected`, when it is still the live, proven account of the source.
    func pastLimitReadings(expected: AccountKey) async -> PastLimitFileRead
}

/// How reading a past-limit file ended.
public enum PastLimitFileRead: Sendable, Equatable {
    /// Read to its end: the readings of the expected account, possibly none.
    case read([PastLimitReading])
    /// There is no file, or no folder.
    case absent
    /// Not read this time; a later launch tries again.
    case notRead(PastLimitReadFailure)
}

/// Why a past-limit file was not read: a fixed kind, never a parser, file or system text.
public enum PastLimitReadFailure: String, Sendable, Equatable {
    case unreadable = "unreadable"
    case changedDuringRead = "changed_during_read"
    case notJSON = "not_json"
    case unknownVersion = "unknown_version"
    case ownerChanged = "owner_changed"
}
