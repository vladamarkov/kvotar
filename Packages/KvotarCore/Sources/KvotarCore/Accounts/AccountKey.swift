import CryptoKit
import Foundation

/// The stored marker of one account: one login in one workspace (decision record 0006).
///
/// It is a digest, never the raw ids. The user id and the workspace id exist only inside the
/// adapter call that builds the key; nothing else in Kvotar holds them, and no table stores them.
/// The digest does not hide who the account is: it sits beside the plain-text email and is the same
/// in every export. It only keeps the provider's ids out of the database.
public struct AccountKey: Sendable, Hashable, Codable, RawRepresentable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// The key of a proven account: SHA-256, in hex, of `"<tool>|<user id>|<workspace id>"`. The
    /// same method as the Claude app binding's digest. The account is the pair, so one user in two
    /// workspaces gives two keys, and so do two users in one workspace.
    public static func identified(tool: Tool, userId: String, workspaceId: String) -> AccountKey {
        let digest = SHA256.hash(data: Data("\(tool.rawValue)|\(userId)|\(workspaceId)".utf8))
        return AccountKey(rawValue: digest.map { String(format: "%02x", $0) }.joined())
    }

    /// The fixed key of the "account not identified" mode: the tool answers but there is no
    /// sign-in file to check its workspace against. Its history stays apart and is never merged
    /// into a named account. Not a hex digest, so it cannot collide with one.
    public static let unidentified = AccountKey(rawValue: "unidentified")

    public var isUnidentified: Bool { self == .unidentified }

    /// An id as it may be used in a key: nil when it is missing or holds nothing but white
    /// space or line breaks. One rule for every place that reads an id, so a reading and a
    /// session of the same login and workspace always get the same key.
    public static func usableId(_ value: String?) -> String? {
        guard let value,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    /// A `settings` key that holds one account's state: the plain key with the account key as a
    /// suffix, and the plain key itself for a tool that names no account.
    public static func settingsKey(_ base: String, account: AccountKey?) -> String {
        account.map { "\(base).\($0.rawValue)" } ?? base
    }

    /// Whose local sessions a local read for `tool` takes, as a local reader's `owner:`
    /// parameter. The one place that decides it: an identified live Codex account reads its own
    /// sessions only, so a session started by another account, or one with no tag, adds nothing
    /// to it. Claude, the "account not identified" mode and a Codex with no account proven yet
    /// read every session of the tool (nil), as before accounts were tracked.
    public static func localOwner(tool: Tool, live: AccountKey?) -> AccountKey?? {
        guard tool == .codex, let live, !live.isUnidentified else { return nil }
        return .some(live)
    }
}
