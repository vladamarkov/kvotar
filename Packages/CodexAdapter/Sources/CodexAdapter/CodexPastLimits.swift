import Foundation
import KvotarCore

/// Reads the limit readings Codex wrote on the token lines of its session logs
/// (docs/spec/stops-and-plan-check.md, "What is imported from Codex"). Pure: bytes in, readings out.
///
/// Only these fields are decoded. The first line: `type`, `timestamp`, the two creator ids (made
/// into an account key at once) and whether a fork marker is there. A token line: `type`,
/// `timestamp`, `payload.type`, and in `payload.rate_limits` the limit's id, name and plan, and per
/// window the percent used, the width and the reset. Nothing else of a line is read.
///
/// A line is decoded only when its bytes hold `"rate_limits"`, and used only when it is a
/// `token_count` line in an `event_msg` or `response_item` envelope. One bad line loses that line.
public struct CodexPastLimits {

    /// The id Codex gives the account's own limit. Any other well-formed id is a model's own.
    static let accountLimitId = "codex"

    /// The first line of a session file, as far as the import needs it.
    struct Header: Equatable, Sendable {
        /// The session's owner, from the line's creator ids; nil when either is missing.
        var account: AccountKey?
        var fork: Fork

        enum Fork: Equatable, Sendable {
            case none
            /// A fork marker, at the line's own time.
            case at(Date)
            /// A fork marker on a line with no time that can be read: which lines are inherited
            /// cannot be told, so the file is skipped.
            case noUsableTime
        }

        /// The file is skipped whole.
        var skipsFile: Bool { fork == .noUsableTime }
    }

    /// What one read found, beside the readings. Counts only, for the log.
    public struct Counts: Equatable, Sendable {
        /// `token_count` lines with a `rate_limits` block that were looked at.
        public var lines = 0
        public var readings = 0
        /// Lines whose time could not be read.
        public var linesWithoutTime = 0
        /// Lines of a fork copied from its parent.
        public var linesInherited = 0
        /// Lines whose limit id is missing or null: their limits are dropped.
        public var limitsWithoutId = 0
        /// Lines whose limit id is there but not a well-formed id (a number, empty, a character
        /// outside the allowed set, too long): their limits are dropped.
        public var limitsWithBadId = 0
        /// A plan or name that failed the check and was dropped.
        public var textDropped = 0
        /// Files skipped whole: a fork whose first line has no usable time.
        public var forksWithoutTime = 0

        public init() {}

        mutating func add(_ other: Counts) {
            lines += other.lines
            readings += other.readings
            linesWithoutTime += other.linesWithoutTime
            linesInherited += other.linesInherited
            limitsWithoutId += other.limitsWithoutId
            limitsWithBadId += other.limitsWithBadId
            textDropped += other.textDropped
            forksWithoutTime += other.forksWithoutTime
        }
    }

    /// The header a first line gives; nil when it is not a `session_meta` line.
    static func header(_ line: Data) -> Header? {
        guard let raw = try? JSONDecoder().decode(RawHeader.self, from: line),
              raw.type == "session_meta" else { return nil }
        var account: AccountKey?
        if let user = AccountKey.usableId(raw.creatorUserId),
           let workspace = AccountKey.usableId(raw.creatorAccountId) {
            account = .identified(tool: .codex, userId: user, workspaceId: workspace)
        }
        let fork: Header.Fork
        if raw.hasForkMarker {
            fork = raw.timestamp.flatMap { parseTime($0) }.map(Header.Fork.at) ?? .noUsableTime
        } else {
            fork = .none
        }
        return Header(account: account, fork: fork)
    }

    /// The readings on the whole lines in `data`, with no account: the import gives each its
    /// owner. `header` is the file's, nil when it has none.
    static func readings(in data: Data, header: Header?, counts: inout Counts)
        -> [PastLimitReading] {
        guard header?.skipsFile != true else { return [] }
        var readings: [PastLimitReading] = []
        var start = data.startIndex
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: 0x0A) ?? data.endIndex
            let line = data[start..<end]
            start = end < data.endIndex ? data.index(after: end) : end
            guard line.range(of: marker) != nil else { continue }
            readings.append(contentsOf: lineReadings(Data(line), header: header, counts: &counts))
        }
        return readings
    }

    private static let marker = Data(#""rate_limits""#.utf8)

    private static func lineReadings(_ line: Data, header: Header?, counts: inout Counts)
        -> [PastLimitReading] {
        guard let raw = try? JSONDecoder().decode(RawLine.self, from: line),
              raw.payload?.type == "token_count",
              raw.type == "event_msg" || raw.type == "response_item",
              let limits = raw.payload?.rateLimits else { return [] }
        counts.lines += 1
        guard let at = raw.timestamp.flatMap({ parseTime($0) }) else {
            counts.linesWithoutTime += 1
            return []
        }
        // The signed test token counting uses: a copied line sits up to 2 s after the marker, or
        // at any time before it.
        if case .at(let marker)? = header?.fork,
           at.timeIntervalSince(marker) <= CodexJSONLParser.forkedHistoryWindow {
            counts.linesInherited += 1
            return []
        }
        guard limits.hasLimitId else {
            counts.limitsWithoutId += 1
            return []
        }
        guard let id = limits.limitId, isPlainText(id, allowsSpaces: false) else {
            counts.limitsWithBadId += 1
            return []
        }
        let plan = checkedText(limits.planType, allowsSpaces: false, counts: &counts)
        let name = checkedText(limits.limitName, allowsSpaces: true, counts: &counts)
        let readAt = Int(at.timeIntervalSince1970.rounded(.down))
        var readings: [PastLimitReading] = []
        for (slot, window) in [(PastLimitReading.Slot.primary, limits.primary),
                               (.secondary, limits.secondary)] {
            guard let window, let used = window.usedPercent, used.isFinite, used >= 0 else {
                continue
            }
            let width = window.windowMinutes.flatMap { widthSeconds(minutes: $0) }
            var reset = window.resetsAt.flatMap { resetSeconds($0) }
            if let resetAt = reset, let width,
               CodexAccountAdapter.isPlaceholderShaped(
                   usedPct: used, resetsAt: Date(timeIntervalSince1970: TimeInterval(resetAt)),
                   windowSeconds: width, sent: at, received: at) {
                // Not started: the reset is where the provider put a placeholder.
                reset = nil
            }
            readings.append(PastLimitReading(
                tool: .codex, source: .codexLog, account: nil, readAt: readAt,
                limitKey: id == accountLimitId ? PastLimitReading.accountLimit : id,
                limitName: name, slot: slot, usedPct: used, resetsAt: reset,
                windowSeconds: width, planType: plan))
        }
        counts.readings += readings.count
        return readings
    }

    // MARK: - Checks

    /// 1 to 64 characters of `A–Z a–z 0–9 . _ -`, and spaces where allowed. The check limits
    /// shape only.
    static func isPlainText(_ value: String, allowsSpaces: Bool) -> Bool {
        let scalars = value.unicodeScalars
        guard (1...64).contains(scalars.count) else { return false }
        return scalars.allSatisfy { scalar in
            switch scalar {
            case "A"..."Z", "a"..."z", "0"..."9", ".", "_", "-": return true
            case " ": return allowsSpaces
            default: return false
            }
        }
    }

    private static func checkedText(_ value: String?, allowsSpaces: Bool,
                                    counts: inout Counts) -> String? {
        guard let value else { return nil }
        guard isPlainText(value, allowsSpaces: allowsSpaces) else {
            counts.textDropped += 1
            return nil
        }
        return value
    }

    /// 1 minute to 366 days, in seconds; else unknown.
    static func widthSeconds(minutes: Double) -> Int? {
        guard minutes.isFinite, minutes >= 1, minutes <= 366 * 1_440 else { return nil }
        return Int((minutes * 60).rounded())
    }

    /// Unix seconds in the years 2020 to 2100; else unknown.
    static func resetSeconds(_ value: Double) -> Int? {
        guard value.isFinite, value >= 1_577_836_800, value < 4_102_444_800 else { return nil }
        return Int(value.rounded(.down))
    }

    /// Codex's times, with or without a fraction. The formatters are made once: a sweep reads
    /// tens of thousands of lines, and `ISO8601DateFormatter` is safe to share across threads.
    private static func parseTime(_ string: String) -> Date? {
        fractionalTime.date(from: string) ?? plainTime.date(from: string)
    }

    nonisolated(unsafe) private static let fractionalTime: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    nonisolated(unsafe) private static let plainTime = ISO8601DateFormatter()
}

// MARK: - The decoded fields, and nothing else

private struct RawHeader: Decodable {
    let type: String?
    let timestamp: String?
    let creatorUserId: String?
    let creatorAccountId: String?
    let hasForkMarker: Bool

    private enum Keys: String, CodingKey { case type, timestamp, payload }
    private enum PayloadKeys: String, CodingKey {
        case creatorUserId = "creator_user_id"
        case creatorAccountId = "creator_account_id"
        case forkedFromId = "forked_from_id"
        case parentThreadId = "parent_thread_id"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        type = try? container.decodeIfPresent(String.self, forKey: .type)
        timestamp = try? container.decodeIfPresent(String.self, forKey: .timestamp)
        let payload = try? container.nestedContainer(keyedBy: PayloadKeys.self, forKey: .payload)
        creatorUserId = (try? payload?.decodeIfPresent(String.self, forKey: .creatorUserId)) ?? nil
        creatorAccountId = (try? payload?.decodeIfPresent(String.self,
                                                           forKey: .creatorAccountId)) ?? nil
        // Present means any value but null; its value is never read.
        func present(_ key: PayloadKeys) -> Bool {
            guard let payload, payload.contains(key) else { return false }
            return (try? payload.decodeNil(forKey: key)) == false
        }
        hasForkMarker = present(.forkedFromId) || present(.parentThreadId)
    }
}

private struct RawLine: Decodable {
    let type: String?
    let timestamp: String?
    let payload: RawPayload?

    private enum Keys: String, CodingKey { case type, timestamp, payload }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        type = try? container.decodeIfPresent(String.self, forKey: .type)
        timestamp = try? container.decodeIfPresent(String.self, forKey: .timestamp)
        payload = (try? container.decodeIfPresent(RawPayload.self, forKey: .payload)) ?? nil
    }
}

private struct RawPayload: Decodable {
    let type: String?
    let rateLimits: RawRateLimits?

    private enum Keys: String, CodingKey {
        case type
        case rateLimits = "rate_limits"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        type = try? container.decodeIfPresent(String.self, forKey: .type)
        rateLimits = (try? container.decodeIfPresent(RawRateLimits.self, forKey: .rateLimits))
            ?? nil
    }
}

private struct RawRateLimits: Decodable {
    /// The key is there with a value other than null.
    let hasLimitId: Bool
    let limitId: String?
    let limitName: String?
    let planType: String?
    let primary: RawWindow?
    let secondary: RawWindow?

    private enum Keys: String, CodingKey {
        case limitId = "limit_id"
        case limitName = "limit_name"
        case planType = "plan_type"
        case primary, secondary
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        hasLimitId = container.contains(.limitId)
            && !((try? container.decodeNil(forKey: .limitId)) ?? false)
        limitId = (try? container.decodeIfPresent(String.self, forKey: .limitId)) ?? nil
        limitName = (try? container.decodeIfPresent(String.self, forKey: .limitName)) ?? nil
        planType = (try? container.decodeIfPresent(String.self, forKey: .planType)) ?? nil
        primary = (try? container.decodeIfPresent(RawWindow.self, forKey: .primary)) ?? nil
        secondary = (try? container.decodeIfPresent(RawWindow.self, forKey: .secondary)) ?? nil
    }
}

private struct RawWindow: Decodable {
    let usedPercent: Double?
    let windowMinutes: Double?
    let resetsAt: Double?

    private enum Keys: String, CodingKey {
        case usedPercent = "used_percent"
        case windowMinutes = "window_minutes"
        case resetsAt = "resets_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        usedPercent = (try? container.decodeIfPresent(Double.self, forKey: .usedPercent)) ?? nil
        windowMinutes = (try? container.decodeIfPresent(Double.self, forKey: .windowMinutes))
            ?? nil
        resetsAt = (try? container.decodeIfPresent(Double.self, forKey: .resetsAt)) ?? nil
    }
}
