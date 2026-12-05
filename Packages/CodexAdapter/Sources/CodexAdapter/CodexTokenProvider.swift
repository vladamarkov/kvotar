import CryptoKit
import Foundation
import KvotarCore

/// The Codex OAuth credential read from `~/.codex/auth.json` (Baseline §8.2, §5.2).
public struct CodexCredential: Sendable, Equatable {
    public let accessToken: String
    /// `tokens.account_id` — sent as `ChatGPT-Account-Id` when present (Baseline §8.2).
    public let accountId: String?

    public init(accessToken: String, accountId: String? = nil) {
        self.accessToken = accessToken
        self.accountId = accountId
    }
}

/// What the Codex sign-in file looks like right now (decision record 0006). The adapter reads it
/// around every poll to decide whether the app-server child is out of date. Nothing here is
/// stored or logged.
public struct CodexSignInFile: Sendable, Equatable {

    public enum Status: Sendable, Equatable {
        /// No file. With an answering app-server this is the "account not identified" mode: Codex
        /// keeps its sign-in somewhere Kvotar does not read.
        case absent
        /// The file is there and could not be opened.
        case unreadable
        /// The file was read and is not a sign-in file Kvotar understands.
        case malformed
        /// A readable sign-in file. `workspaceId` is `tokens.account_id`, nil when the file has
        /// none (for example a file that holds no ChatGPT sign-in).
        case present(workspaceId: String?)
    }

    /// Whether two reads saw the same file. A hash of the bytes, because a replacement can keep
    /// the size and the modification time. Held in memory only; it is not the account key.
    public enum Fingerprint: Sendable, Equatable {
        case absent
        case unreadable
        case contents(Data)
    }

    public let status: Status
    public let fingerprint: Fingerprint

    public init(status: Status, fingerprint: Fingerprint) {
        self.status = status
        self.fingerprint = fingerprint
    }

    public static let absent = CodexSignInFile(status: .absent, fingerprint: .absent)
    public static let unreadable = CodexSignInFile(status: .unreadable, fingerprint: .unreadable)
}

/// Supplies the current Codex OAuth credential. Injected so tests can feed a fixed value (or nil)
/// without touching the filesystem (PATTERNS.md §Testing — inject mock conformances).
///
/// Read-only posture: an implementation must never write `auth.json` or attempt to refresh (§5.2,
/// CLAUDE.md absolute rules).
public protocol CodexTokenProvider: Sendable {
    /// Returns the current credential, or `nil` when the credential is genuinely **not there**.
    /// A failure to *attempt* the read must throw `AccountAdapterError.credentialUnreadable`
    /// instead of returning `nil` (STEP_117 / REV-71 §3.2) — `nil` is what the caller turns into
    /// `setupRequired`, which the app reads as "this tool was never set up". A file that was read
    /// and makes no sense throws the same error: it is there, so it is not "never set up".
    /// Must fail silently — never present a dialog.
    func credential() throws -> CodexCredential?

    /// The sign-in file's state and fingerprint. A passive read, like `credential()`; never throws.
    func signInFile() -> CodexSignInFile
}

/// Production `CodexTokenProvider`: a passive read of `~/.codex/auth.json` (Baseline §8.2).
///
/// Reads only `tokens.access_token` and `tokens.account_id`. `tokens.refresh_token` is
/// deliberately not modeled in the decoded shape — this type never refreshes and never writes the
/// file (CLAUDE.md absolute rules).
///
/// **Absent is not the same as unreadable (STEP_117 / REV-71 §3.2).** `Data(contentsOf:)` used to
/// swallow every failure into `nil`, so on 2026-08-17 — when the process had no free file
/// descriptors left — "I could not open this file" was reported as "Codex is not signed in" on a
/// machine where it was. Only `NSFileNoSuchFileError` now means absent; every other read failure
/// (permissions, `EMFILE`, I/O) throws `credentialUnreadable` and lands on the idle path.
///
/// **Malformed is not absent either.** A file that is not JSON, or whose `tokens` object has no
/// access token, used to read as "not signed in". It now reads as a file Kvotar could not use:
/// with a working app-server that must be a failed poll, not the "account not identified" mode,
/// because without the file the child's workspace cannot be checked. A file with no `tokens`
/// object at all is a valid file that holds no ChatGPT sign-in, and still means "not there".
public struct CodexAuthFileReader: CodexTokenProvider {

    /// Default path (Baseline §5.3). Overridable for tests.
    public static func defaultPath() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/auth.json", isDirectory: false)
    }

    private let path: URL

    public init(path: URL? = nil) {
        self.path = path ?? Self.defaultPath()
    }

    public func credential() throws -> CodexCredential? {
        let read = read()
        switch read.file.status {
        case .absent:
            Logger.info("Codex auth.json not present", component: .codexAccountAdapter)
            return nil
        case .unreadable:
            throw AccountAdapterError.credentialUnreadable("auth.json unreadable")
        case .malformed:
            throw AccountAdapterError.credentialUnreadable("auth.json malformed")
        case .present:
            return read.credential
        }
    }

    public func signInFile() -> CodexSignInFile {
        read().file
    }

    /// One read of the file gives both answers, so the state and the credential always describe
    /// the same bytes.
    private func read() -> (file: CodexSignInFile, credential: CodexCredential?) {
        let data: Data
        do {
            data = try Data(contentsOf: path)
        } catch let error as CocoaError
            where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return (.absent, nil)
        } catch {
            Logger.warning("Codex auth.json could not be read",
                           component: .codexAccountAdapter, metadata: ["error": "\(error)"])
            return (.unreadable, nil)
        }
        let fingerprint = CodexSignInFile.Fingerprint.contents(Data(SHA256.hash(data: data)))

        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            Logger.warning("Codex auth.json is not a JSON object", component: .codexAccountAdapter)
            return (CodexSignInFile(status: .malformed, fingerprint: fingerprint), nil)
        }
        // No `tokens` object: a valid file with no ChatGPT sign-in in it.
        guard let rawTokens = object["tokens"], !(rawTokens is NSNull) else {
            return (CodexSignInFile(status: .present(workspaceId: nil), fingerprint: fingerprint), nil)
        }
        guard let tokens = rawTokens as? [String: Any],
              let accessToken = tokens["access_token"] as? String else {
            Logger.warning("Codex auth.json has no usable access token",
                           component: .codexAccountAdapter)
            return (CodexSignInFile(status: .malformed, fingerprint: fingerprint), nil)
        }
        let accountId = tokens["account_id"] as? String
        return (CodexSignInFile(status: .present(workspaceId: accountId), fingerprint: fingerprint),
                CodexCredential(accessToken: accessToken, accountId: accountId))
    }
}
