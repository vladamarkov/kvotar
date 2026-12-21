import Foundation
import GRDB

// `settings` key-value store access (§17.1). STEP_27: first runtime consumer is the
// notification project-name opt-out key (`notification_project_name_enabled`, absent ⇒ true).
// STEP_144: the four notification-group switches (`NotificationGroup.settingsKey` —
// `notification_at_risk_enabled` / `_fast_burn_` / `_over_quota_` / `_window_reset_`,
// `"true"`/`"false"`, absent ⇒ on / on / on / off), written by the first-run window's screen 4
// and the right-click **Notify me ▸** submenu, read by `NotificationEngine` arbitration.
//
// Timestamps written as `Int` unix seconds (PATTERNS.md §SQLite rule).
extension SQLiteStore {

    /// The stored value for `key`, or nil when the key has never been written.
    public func readSetting(key: String) throws -> String? {
        try withPool { pool in
            try pool.read { db in
                try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = ?",
                                    arguments: [key])
            }
        }
    }

    /// Upserts `value` for `key` (`INSERT OR REPLACE` on the key PK). A nil `value` stores SQL
    /// NULL — the key exists with no value; use it to reset a setting to "unset" semantics.
    ///
    /// Every effective write also appends a `settings_changes` audit row (old → new) in the same
    /// transaction — the REPLACE no longer erases the trail (§17.1, v5.18/REV-43). A no-op write
    /// (key exists, stored value equals the new one) is skipped entirely: no settings write, no
    /// audit row.
    ///
    /// `claudeReboundTo`: the Claude app connection was bound to another account, the one named.
    /// Its reconnect row carries that account's key (a digest, as a switch row does), so History
    /// can join it to the switch that arrives at the same account. Nothing else is cleared: the
    /// last-open snapshot is kept per account, so the arrived account reads only its own.
    public func writeSetting(key: String, value: String?, claudeReboundTo: AccountKey? = nil) throws {
        do {
            try withPool { pool in
                try pool.write { db in
                    try Self.writeSetting(db, key: key, value: value,
                                          claudeReboundTo: claudeReboundTo)
                }
            }
        } catch {
            Self.logSettingWriteFailure(key: key, error: error)
            throw error
        }
    }

    /// A sensitive key's failure names its family and the kind of error only: the database's own
    /// text can quote what was being written.
    static func logSettingWriteFailure(key: String, error: Error) {
        let metadata = isSensitiveSetting(key)
            ? ["key": sensitiveFamily(of: key), "error_kind": errorKind(error)]
            : ["key": key, "error": "\(error)"]
        Logger.error("Setting write failed", component: .sqliteStore, metadata: metadata)
    }

    /// Keys that may hold something the developer told Kvotar: their changes are kept with both
    /// values NULL (storage.md, the sensitive-key rule).
    static let sensitiveSettingPrefixes = ["plan_check."]

    static func isSensitiveSetting(_ key: String) -> Bool {
        sensitiveSettingPrefixes.contains { key.hasPrefix($0) }
    }

    static func sensitiveFamily(of key: String) -> String {
        sensitiveSettingPrefixes.first { key.hasPrefix($0) }.map { String($0.dropLast()) } ?? "sensitive"
    }


    /// `writeSetting(key:value:claudeReboundTo:)` inside a transaction the caller holds.
    static func writeSetting(_ db: Database, key: String, value: String?,
                             claudeReboundTo: AccountKey? = nil) throws {
        let now = Int(Date().timeIntervalSince1970)
        let existing = try Row.fetchOne(
            db, sql: "SELECT value FROM settings WHERE key = ?", arguments: [key])
        let oldValue: String? = existing?["value"]
        if existing != nil, oldValue == value { return }
        try db.execute(
            sql: "INSERT OR REPLACE INTO settings (key, value, updated_at) VALUES (?, ?, ?)",
            arguments: [key, value, now])
        // Sensitive-key rule (§17.1): a key that may hold sensitive material logs the change
        // with both value columns null — the fact survives, the content never lands.
        let sensitive = isSensitiveSetting(key)
        try db.execute(sql: """
            INSERT INTO settings_changes (changed_at, key, old_value, new_value)
            VALUES (?, ?, ?, ?)
            """, arguments: [now, key, sensitive ? nil : oldValue, sensitive ? nil : value])
        if let reboundTo = claudeReboundTo, key == "claude_app_connection" {
            try db.execute(sql: """
                INSERT INTO discontinuity_events (tool, event_type, new_value, observed_at)
                VALUES ('claude', 'account_rebound', ?, ?)
                """, arguments: [reboundTo.rawValue, now])
        }
    }
}

extension SQLiteStore {
    public func readClaudeAppBinding() throws -> ClaudeAppBinding {
        guard let value = try readSetting(key: "claude_app_connection") else { return .init() }
        return try JSONDecoder().decode(ClaudeAppBinding.self, from: Data(value.utf8))
    }
    /// `reboundTo`: the account the connection was bound to, when it replaced another one.
    public func writeClaudeAppBinding(_ binding: ClaudeAppBinding, reboundTo: AccountKey?) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let value = String(decoding: try encoder.encode(binding), as: UTF8.self)
        try writeSetting(key: "claude_app_connection", value: value, claudeReboundTo: reboundTo)
    }
}
