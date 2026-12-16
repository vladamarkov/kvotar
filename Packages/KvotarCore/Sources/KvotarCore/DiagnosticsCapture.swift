import Foundation

/// Shared constants and the live on/off flag for diagnostics capture (§10.7a, REV-52 / STEP_72).
///
/// A **separate** setting from `DebugMode`. Extended capture is always off by default and becomes
/// active only with an explicit expiry no more than 24 hours in the future.
public enum DiagnosticsCapture {
    /// `settings` key persisting the on/off state. Stored as TEXT `"1"` / `"0"`; absent ⇒ off.
    public static let settingsKey = "diagnostics_capture_enabled"
    public static let expiresAtSettingsKey = "diagnostics_capture_expires_at"
    public static let maximumDuration: TimeInterval = 24 * 60 * 60

    /// The receipt of the developer's last agreement: the permission's expiry
    /// (`expiresAtSettingsKey`) at that moment and the version of `consentText` they saw,
    /// `<expiry>|<version>` (`consentReceipt(forExpiry:)`). Enabling writes it beside the
    /// permission; a save that asks again writes it when the developer chooses Save. Leaves the
    /// permission's own expiry alone. A receipt from before versions is the expiry alone.
    public static let consentExpirySettingsKey = "diagnostics_consent_expiry"

    /// The version of `consentText`. It moves with every change of the text: a permission agreed
    /// to under another version ends when this build first starts.
    public static let consentVersion = 2

    /// The receipt this build writes for a permission with `expiry`.
    public static func consentReceipt(forExpiry expiry: String) -> String {
        "\(expiry)|\(consentVersion)"
    }

    /// What the developer agrees to, word for word (docs/spec/diagnostics.md). Shown when extended
    /// diagnostics are enabled, and again before a save under a permission given to another text.
    public static let consentText = "Kvotar will temporarily retain safety-filtered quota and "
        + "account response details. A diagnostics bundle saved while it is on also includes an "
        + "unredacted copy of Kvotar's database, with your account email, your project folder "
        + "names, the record of each time a limit stopped a tool, the count of your saved "
        + "resets, and what you told the plan check: your answer about work, who pays and the "
        + "price you entered. It never retains prompts, "
        + "code, transcripts, tool output, credentials, or local session files. Only the retained "
        + "responses are deleted when the window expires, or immediately if you turn it off. "
        + "Kvotar keeps its own database."

    /// The title of the alert that asks again before a save.
    public static let consentAgainTitle = "Save Extended Diagnostics?"

    /// One setting as read for a save: its value (nil when none is stored), or a read that failed.
    /// A failed read is never taken for an absent value.
    public enum SettingRead: Equatable, Sendable {
        case value(String?)
        case unreadable
    }

    /// What a save may include, decided once when it is asked for.
    public enum SaveDecision: Equatable, Sendable {
        /// No database and no retained responses.
        case ordinary
        /// Consent was given with this text for the permission that is active now, named by its
        /// expiry.
        case extended(permission: String)
        /// Ask with the consent text first. `bindTo` is the permission's expiry the answer is for;
        /// nil when it could not be read or is not a time.
        case askFirst(bindTo: String?)

        /// `DiagnosticsCapture.rebind(_:after:now:)`.
        public func rebound(after reread: SettingRead, now: Date) -> SaveDecision {
            DiagnosticsCapture.rebind(self, after: reread, now: now)
        }
    }

    /// Decided from the live flag at the click and from one read of the two settings. Capture off,
    /// or a permission whose expiry has passed: ordinary. A permission whose expiry is missing,
    /// unreadable or not a time asks again. So does one whose expiry is not the one consent was
    /// last given for: a permission from before this text (no consent stored), or one given later
    /// in an older build, which writes the permission and not the consent. A consent that could
    /// not be read asks again too.
    public static func saveDecision(captureEnabled: Bool, permissionExpiry: SettingRead,
                                    consentExpiry: SettingRead, now: Date) -> SaveDecision {
        guard captureEnabled else { return .ordinary }
        guard case .value(let raw?) = permissionExpiry, let expiry = TimeInterval(raw) else {
            return .askFirst(bindTo: nil)
        }
        guard expiry > now.timeIntervalSince1970 else { return .ordinary }
        if case .value(let consent) = consentExpiry, consent == consentReceipt(forExpiry: raw) {
            return .extended(permission: raw)
        }
        return .askFirst(bindTo: raw)
    }

    /// Whether a permission stands at this build's start: authorized, and agreed to under this
    /// version of the text for this very expiry. Anything else takes the off path.
    public static func holdsAtLaunch(storedValue: String?, expiresAtValue: String?,
                                     consentValue: String?, now: Date = Date()) -> Bool {
        guard isAuthorized(storedValue: storedValue, expiresAtValue: expiresAtValue, now: now),
              let expiry = expiresAtValue else { return false }
        return consentValue == consentReceipt(forExpiry: expiry)
    }

    /// The settings as read back after the launch's off path: the plan check may save a choice
    /// only once no permission from an older text is left. Off (no permission) is fine, and so is
    /// one that holds under this text.
    public static func noOlderPermission(storedValue: String?, expiresAtValue: String?,
                                         consentValue: String?, now: Date = Date()) -> Bool {
        guard storedValue == "1" || expiresAtValue != nil else { return true }
        return holdsAtLaunch(storedValue: storedValue, expiresAtValue: expiresAtValue,
                             consentValue: consentValue, now: now)
    }

    /// What the launch settled: whether the permission stands, its expiry, and whether the plan
    /// check may save choices.
    public struct LaunchSettlement: Equatable, Sendable {
        public let authorized: Bool
        public let expiresAt: Date?
        public let choicesMaySave: Bool
    }

    /// The launch's check (docs/spec/diagnostics.md): a permission that does not hold under this
    /// text takes the off path (flag `0`, no expiry, retained replies deleted), then the settings
    /// are read back. Choices may be saved only when the read-back shows no older permission; a
    /// failed read or write refuses them.
    public static func settleAtLaunch(
        read: (String) async throws -> String?,
        write: (String, String?) async throws -> Void,
        deletePayloads: () async throws -> Void,
        now: Date = Date()
    ) async -> LaunchSettlement {
        let stored = (try? await read(settingsKey)) ?? nil
        let expiry = (try? await read(expiresAtSettingsKey)) ?? nil
        let consent = (try? await read(consentExpirySettingsKey)) ?? nil
        let holds = holdsAtLaunch(storedValue: stored, expiresAtValue: expiry,
                                  consentValue: consent, now: now)
        if holds {
            let date = expiry.flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
            return .init(authorized: true, expiresAt: date, choicesMaySave: true)
        }
        var failed = false
        do { try await write(settingsKey, "0") } catch { failed = true }
        do { try await write(expiresAtSettingsKey, nil) } catch { failed = true }
        do { try await deletePayloads() } catch { failed = true }
        guard !failed else { return .init(authorized: false, expiresAt: nil, choicesMaySave: false) }
        do {
            let backStored = try await read(settingsKey)
            let backExpiry = try await read(expiresAtSettingsKey)
            let backConsent = try await read(consentExpirySettingsKey)
            let clean = noOlderPermission(storedValue: backStored, expiresAtValue: backExpiry,
                                          consentValue: backConsent, now: now)
            return .init(authorized: false, expiresAt: nil, choicesMaySave: clean)
        } catch {
            return .init(authorized: false, expiresAt: nil, choicesMaySave: false)
        }
    }

    /// The same, against `store`.
    public static func settleAtLaunch(store: SQLiteStore, now: Date = Date()) async -> LaunchSettlement {
        await settleAtLaunch(
            read: { try await store.readSetting(key: $0) },
            write: { try await store.writeSetting(key: $0, value: $1) },
            deletePayloads: { try await store.deleteCapturedPayloads() },
            now: now)
    }

    /// Called after Save in the prompt. A decision with no expiry to bind to reads it once more:
    /// a time not yet passed binds the save to it; anything else (unreadable, none, not a time,
    /// expired) leaves the save unbound, so it is ordinary. A decision already bound is kept.
    public static func rebind(_ decision: SaveDecision, after reread: SettingRead,
                              now: Date) -> SaveDecision {
        guard case .askFirst(bindTo: nil) = decision else { return decision }
        guard case .value(let raw?) = reread, let expiry = TimeInterval(raw),
              expiry > now.timeIntervalSince1970 else { return decision }
        return .askFirst(bindTo: raw)
    }

    /// What a save does once the decision is made and, when it asked, answered (`confirmed` nil
    /// when it did not ask). Cancel saves nothing; Save keeps the consent for the permission it
    /// was asked for.
    public struct SavePlan: Equatable, Sendable {
        public let save: Bool
        public let extended: Bool
        /// The value to store as the consent's expiry; nil stores nothing.
        public let consentToStore: String?
        /// The permission an extended save is bound to, by its expiry; nil for an ordinary save.
        /// `isStillAuthorized` is asked against it before each sensitive part.
        public let permission: String?

        public init(save: Bool, extended: Bool, consentToStore: String?, permission: String?) {
            self.save = save
            self.extended = extended
            self.consentToStore = consentToStore
            self.permission = permission
        }

        public init(_ decision: SaveDecision, confirmed: Bool?) {
            switch decision {
            case .ordinary:
                self.init(save: true, extended: false, consentToStore: nil, permission: nil)
            case .extended(let permission):
                self.init(save: true, extended: true, consentToStore: nil, permission: permission)
            case .askFirst(let bindTo):
                if confirmed == true, let bindTo {
                    self.init(save: true, extended: true,
                              consentToStore: DiagnosticsCapture.consentReceipt(forExpiry: bindTo),
                              permission: bindTo)
                } else if confirmed == true {
                    // Nothing to bind to, even after `rebind`: an ordinary save.
                    self.init(save: true, extended: false, consentToStore: nil, permission: nil)
                } else {
                    self.init(save: false, extended: false, consentToStore: nil, permission: nil)
                }
            }
        }
    }

    /// Whether an extended save may still take a sensitive part: capture is on, the stored
    /// permission is the one the save was bound to (by its expiry), and it has not expired. A save
    /// bound to no expiry is never authorized. Only ever a reason to leave a part out.
    public static func isStillAuthorized(boundTo permission: String?, storedValue: String?,
                                         expiresAtValue: String?, liveFlag: Bool,
                                         now: Date) -> Bool {
        guard liveFlag,
              isAuthorized(storedValue: storedValue, expiresAtValue: expiresAtValue, now: now)
        else { return false }
        guard let permission else { return false }
        return expiresAtValue == permission
    }

    /// The same check, reading the two settings from `store` now. A read that fails is a no.
    public static func isStillAuthorized(boundTo permission: String?, store: SQLiteStore,
                                         now: Date = Date()) async -> Bool {
        do {
            let stored = try await store.readSetting(key: settingsKey)
            let expiry = try await store.readSetting(key: expiresAtSettingsKey)
            return isStillAuthorized(boundTo: permission, storedValue: stored,
                                     expiresAtValue: expiry, liveFlag: isEnabled, now: now)
        } catch {
            return false
        }
    }

    /// Darwin notification name posted after the setting is flipped. Payload-less and
    /// level-triggered — the receiver always re-reads the row, so coalesced or dropped duplicates
    /// are harmless (the `DebugMode` contract, verbatim).
    public static let darwinNotificationName = "com.vladimirmarkovic.kvotar.capture-changed"

    /// Interprets a stored settings value as the on/off flag (`"1"` ⇒ on; anything else ⇒ off).
    public static func isEnabled(_ storedValue: String?) -> Bool {
        storedValue == "1"
    }

    public static func isAuthorized(
        storedValue: String?, expiresAtValue: String?, now: Date = Date()
    ) -> Bool {
        guard storedValue == "1",
              let raw = expiresAtValue,
              let interval = TimeInterval(raw) else { return false }
        return interval > now.timeIntervalSince1970
    }

    // MARK: - Live flag

    // Read on the poll path by the capture decorators, which are **not** async — they must never
    // await an actor to answer "is capture on?". Same lock-guarded static as `Logger`'s debug flag
    // (§10.1), for the same reason.
    private static let lock = NSLock()
    private nonisolated(unsafe) static var _isEnabled = false
    private nonisolated(unsafe) static var _expiresAt: Date?

    public static var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isEnabled && (_expiresAt.map { $0 > Date() } ?? false)
    }

    public static var expiresAt: Date? {
        lock.lock()
        defer { lock.unlock() }
        return _isEnabled ? _expiresAt : nil
    }

    public static func setEnabled(
        _ enabled: Bool, expiresAt: Date? = nil, now: Date = Date()
    ) {
        lock.lock()
        if enabled {
            let requested = expiresAt ?? now.addingTimeInterval(maximumDuration)
            let ceiling = now.addingTimeInterval(maximumDuration)
            _expiresAt = min(requested, ceiling)
            _isEnabled = (_expiresAt ?? now) > now
        } else {
            _isEnabled = false
            _expiresAt = nil
        }
        lock.unlock()
    }
}

/// The build channel this binary was produced for (REV-52 §5). Read from the host bundle's
/// `KvotarChannel` Info.plist key, which `project.yml` fills from the `KVOTAR_CHANNEL`
/// build setting (default `release`).
///
/// It may seed debug logging in an internal beta, but never diagnostics capture. No cadence,
/// threshold, engine, or display behavior may depend on the channel.
public enum BuildChannel: String, Sendable {
    case release
    case beta

    public static func current(bundle: Bundle = .main) -> BuildChannel {
        let raw = bundle.infoDictionary?[ProductIdentity.buildChannelInfoKey] as? String
        return BuildChannel(rawValue: raw?.lowercased() ?? "") ?? .release
    }

    /// What an **absent** settings row should be seeded to on first launch. Absent-only: a user's
    /// explicit choice is never overwritten on a later launch.
    /// Off in every channel. STEP_136 (2026-08-22) turned this on for the pre-alpha tester group;
    /// P1-31 reverted it on 2026-09-07 for the first public build — a stranger installing from a
    /// website is not a consenting tester. Capture opens only through the explicit 24-hour consent.
    public var seedsDiagnosticsOn: Bool { false }
    public var seedsDebugOn: Bool { self == .beta }
}
