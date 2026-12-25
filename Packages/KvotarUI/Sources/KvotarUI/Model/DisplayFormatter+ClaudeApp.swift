import Foundation
import KvotarCore

public struct ClaudeAppCard: Sendable, Equatable {
    public let title: String
    public let detail: String
    public let action: String?
    public let permissionNote: String?
}

extension DisplayFormatter {
    public static func claudeAppCard(_ connection: ClaudeAppConnection?) -> ClaudeAppCard? {
        if let connection, connection.codeExpired, !connection.usingApp {
            return expiredCodeCard(connection)
        }
        guard let connection, (connection.codeAbsent && connection.appPresent) || connection.usingApp else { return nil }
        let action = claudeAppAction(connection)
        let detail: String
        switch connection.state {
        case .connected: return nil
        case .codeIdentityDiffers:
            return .init(title: "Using the Claude app", detail: ExplanationRegistry.claudeCodeIdentityDiffers,
                         action: nil, permissionNote: nil)
        case .unavailable:
            detail = connection.usingApp ? "The Claude app or its sign-in file is unavailable. Earlier readings are historical."
                : "Kvotar cannot see the Claude app’s chat sign-in."
        case .signInRequired:
            detail = "Kvotar cannot find a saved sign-in in the Claude app. Sign in to the Claude app, then re-check."
        case .ready: detail = "Connect the Claude app to read its account quota."
        case .permissionRequired: detail = "Access to the Claude app’s sign-in was not granted. Use the button to ask macOS again."
        case .expired: detail = "The Claude app’s sign-in expired. Wait for the Claude app to renew it."
        case .ambiguous: detail = "The Claude app has more than one eligible sign-in. Kvotar cannot choose one."
        case .accountChanged: detail = ExplanationRegistry.claudeAppAccountChanged
        case .noEntry: detail = "Kvotar cannot find an eligible sign-in in the Claude app."
        case .unreadable: detail = "The Claude app’s sign-in could not be read. Re-check after the app finishes updating it."
        }
        let note = action != nil && connection.state != .accountChanged
            ? claudeAppPermissionNote : nil
        return .init(title: "Claude app not connected", detail: detail, action: action, permissionNote: note)
    }

    private static let claudeAppPermissionNote = "Always Allow avoids repeat prompts while the grant, item and Kvotar’s signing identity stay unchanged; macOS keeps the grant."

    private static func claudeAppAction(_ connection: ClaudeAppConnection) -> String? {
        guard connection.offersConnection else { return nil }
        switch connection.state {
        case .permissionRequired: return "Retry"
        case .accountChanged: return "Connect again"
        default: return "Connect Claude app"
        }
    }

    /// Beside an expired Claude Code sign-in the Claude app is named only while it can be
    /// connected. The Terminal advice comes first, and the app is offered as its own account's
    /// quota, never as a repair of the Terminal sign-in.
    private static func expiredCodeCard(_ connection: ClaudeAppConnection) -> ClaudeAppCard? {
        guard let action = claudeAppAction(connection) else { return nil }
        let detail: String
        switch connection.state {
        case .permissionRequired:
            detail = "Run Claude Code in Terminal, or use the button to ask macOS again for access to the Claude app and see that account’s quota."
        case .noEntry:
            detail = "Run Claude Code in Terminal. Kvotar cannot find an eligible sign-in in the Claude app."
        default:
            detail = "Run Claude Code in Terminal, or connect the Claude app to see that account’s quota."
        }
        return .init(title: "Claude Code sign-in expired", detail: detail, action: action,
                     permissionNote: claudeAppPermissionNote)
    }

    public static func claudeAppSource(_ connection: ClaudeAppConnection?) -> String? {
        guard let connection, connection.usingApp else { return nil }
        return connection.isHistorical ? "Source: Claude app · historical reading" : "Source: Claude app"
    }

    static func claudeExpiredLine(_ snapshot: QuotaSnapshot?) -> String {
        snapshot?.source == .claudeApp
            ? "Claude app sign-in expired — waiting for the Claude app to renew it."
            : codeExpiredLine
    }

    static let codeExpiredLine = "Claude Code sign-in expired. Run Claude Code in Terminal."

    /// The idle card's text when there is no reading to put the expired verdict on, as at a launch
    /// with nothing saved. Nil keeps the card's usual text.
    static func claudeIdleDetail(_ connection: ClaudeAppConnection?) -> String? {
        guard let connection, connection.codeExpired, !connection.usingApp else { return nil }
        return codeExpiredLine
    }
}
