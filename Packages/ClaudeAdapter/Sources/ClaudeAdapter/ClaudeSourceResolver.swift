import Foundation
import KvotarCore

/// Chooses an already-owned credential. Only connect() can authorize an interactive key read.
/// All mutable connection state is serialized across suspension points, including profile checks.
public actor ClaudeSourceResolver {
    struct Resolved: Sendable {
        let credential: ClaudeCredential
        let source: QuotaSource
        let profile: ClaudeProfileResponse?
        /// When `profile`'s answer came back from the provider; it is kept in memory between polls.
        var profileReadAt: Date? = nil
        /// When `credential` was read.
        var credentialReadAt: Date? = nil
    }
    private let code: any ClaudeTokenProvider
    private let fetcher: any HTTPFetcher
    private let detector: @Sendable () -> ClaudeAppPresence
    private let readConfig: @Sendable () throws -> ClaudeAppConfigSnapshot
    private let unchanged: @Sendable (Data) -> Bool
    private let readKey: @Sendable (Bool) -> ClaudeAppKeyRead
    private let load: @Sendable () async throws -> ClaudeAppBinding
    /// Saves the binding; the account is set when the binding replaced another account's.
    private let save: @Sendable (ClaudeAppBinding, AccountKey?) async throws -> Void
    private let now: @Sendable () -> Date
    private var binding = ClaudeAppBinding()
    private var loaded = false
    private var key: Data?
    private var proof: (ClaudeAppCandidate, ClaudeProfileResponse, Date)?
    private var codeProof: (ClaudeCredential, ClaudeProfileResponse, Date)?
    private var status = ClaudeAppConnection()
    /// The app, its config and its cache marker were all present at the last look.
    private var canConnect = false
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// A profile 429 met during Connect, which has no poll to end, and when its wait ends. The
    /// next `resolve` throws it before sending anything, with only the wait still left, so the
    /// poll that follows the click waits until the deadline the endpoint asked for and no longer.
    /// A stated wait is capped once, here, by the policy's cap for a first refusal, so the
    /// deadline the poll driver stores is the one every later step keeps. No deadline (`until`
    /// nil) is a 429 with a zero or missing wait: the next poll still ends as that refusal, and
    /// takes the plain retry with no hold stored.
    private var pendingProfile429: (error: AccountAdapterError, until: Date?)?

    /// The end of the wait a profile 429 met during Connect asked for, while it has not ended.
    public var connectWaitUntil: Date? {
        guard let pending = pendingProfile429, case .rateLimited = pending.error,
              let until = pending.until, until > now() else { return nil }
        return until
    }

    public init(code: any ClaudeTokenProvider, fetcher: any HTTPFetcher,
                detector: ClaudeAppDetector,
                load: @escaping @Sendable () async throws -> ClaudeAppBinding,
                save: @escaping @Sendable (ClaudeAppBinding, AccountKey?) async throws -> Void,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.code = code; self.fetcher = fetcher
        self.detector = { detector.detect() }
        let reader = ClaudeAppConfigReader(detector: detector)
        self.readConfig = { try reader.snapshot() }; self.unchanged = { reader.unchanged($0) }
        self.readKey = { ClaudeAppSafeStorage().read(allowInteraction: $0) }
        self.load = load; self.save = save; self.now = now
    }

    init(code: any ClaudeTokenProvider, fetcher: any HTTPFetcher,
         detector: @escaping @Sendable () -> ClaudeAppPresence,
         readConfig: @escaping @Sendable () throws -> ClaudeAppConfigSnapshot,
         unchanged: @escaping @Sendable (Data) -> Bool,
         readKey: @escaping @Sendable (Bool) -> ClaudeAppKeyRead,
         load: @escaping @Sendable () async throws -> ClaudeAppBinding = { .init() },
         save: @escaping @Sendable (ClaudeAppBinding, AccountKey?) async throws -> Void = { _, _ in },
         now: @escaping @Sendable () -> Date) {
        self.code = code; self.fetcher = fetcher; self.detector = detector
        self.readConfig = readConfig; self.unchanged = unchanged; self.readKey = readKey
        self.load = load; self.save = save; self.now = now
    }

    public var connection: ClaudeAppConnection { status }

    /// The token each source last handed to a poll, in memory only. A hold compares a source's
    /// fresh token with that source's own baseline, never Claude Code's with the Claude app's.
    private var baselines: [QuotaSource: String] = [:]
    /// The source the last poll used; nil until one has (a hold restored at launch).
    private var polledSource: QuotaSource?

    /// True when the source the last poll used now holds a different, unexpired token. Zero
    /// network, no dialog. A source with no baseline yet (after a relaunch) takes its fresh token
    /// as the baseline and the answer for it is false. Before any poll, each source is watched
    /// against its own baseline.
    func credentialChanged() async -> Bool {
        await enter(); defer { leave() }
        do {
            try await restore()
            var fresh: [QuotaSource: ClaudeCredential] = [:]
            if polledSource != .claudeApp, case .available(let value) = try code.readOutcome() {
                fresh[.oauth] = value
            }
            if polledSource != .oauth, binding.identityDigest != nil, !binding.permissionDenied,
               !binding.requiresReconnect, detector().canConnect,
               let selected = try await candidate(allowInteraction: false),
               selected.identity.digest == binding.identityDigest {
                fresh[.claudeApp] = selected.credential
            }
            var changed = false
            for (source, credential) in fresh {
                guard let baseline = baselines[source] else {
                    baselines[source] = credential.accessToken; continue
                }
                if credential.accessToken != baseline,
                   !ClaudeAccountAdapter.isCredentialExpired(credential, now: now()) { changed = true }
            }
            return changed
        } catch { return false }
    }

    private func enter() async {
        if busy { await withCheckedContinuation { waiters.append($0) } }
        else { busy = true }
    }
    private func leave() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
    private func restore() async throws {
        if !loaded { binding = try await load(); loaded = true }
    }
    private func persist(_ next: ClaudeAppBinding, reboundTo: AccountKey? = nil) async throws {
        guard next != binding else { return }
        try await save(next, reboundTo)
        binding = next
    }

    /// Records what this read of Claude Code's item and the app's files allows.
    private func updateGate(cli: ClaudeCodeCredentialRead, presence: ClaudeAppPresence) {
        status.codeAbsent = cli == .absent
        if case .available(let value) = cli {
            status.codeExpired = ClaudeAccountAdapter.isCredentialExpired(value, now: now())
        } else { status.codeExpired = false }
        canConnect = presence.canConnect
        updateGate()
    }
    /// A missing Claude Code item opens every action. An expired one opens only the first Connect
    /// and the permission Retry, never "Connect again" after an account change.
    private func updateGate() {
        let expiredAllows = status.codeExpired && !binding.requiresReconnect
            && (binding.identityDigest == nil || binding.permissionDenied)
        status.gate = canConnect && (status.codeAbsent || expiredAllows)
    }

    public func connect() async {
        await enter(); defer { leave() }
        do {
            try await restore()
            let presence = detector()
            let cli = try code.readOutcome()
            updateGate(cli: cli, presence: presence)
            guard status.gate else { return }
            let codeAbsent = status.codeAbsent, codeExpired = status.codeExpired
            status = .init(state: .ready, gate: true, appPresent: true, codeAbsent: codeAbsent,
                           usingApp: binding.identityDigest != nil, codeExpired: codeExpired)
            // Clear permission memory only on a deliberate click. Persistence failure stops here.
            var next = binding; next.permissionDenied = false; next.connectionRequested = true
            try await persist(next)
            updateGate()
            guard let selected = try await candidate(allowInteraction: true) else { return }
            // Beside an expired item, Retry restores the connected account and never moves to
            // another one.
            if !codeAbsent, let bound = binding.identityDigest, bound != selected.identity.digest {
                try await changedIdentity(); return
            }
            let checked: ClaudeProfileResponse?
            do { checked = try await verifiedProfile(selected.credential, source: .claudeApp) }
            catch let error as AccountAdapterError {
                var until: Date?
                if case .rateLimited(let retryAfter, _) = error, retryAfter > 0 {
                    let wait = min(TimeInterval(retryAfter), PollBackoffPolicy.retryAfterCap)
                    until = now().addingTimeInterval(wait)
                }
                pendingProfile429 = (error, until)
                throw error
            }
            // Dated when the answer came back, not when it was asked for.
            let readAt = now()
            guard let profile = checked,
                  identity(profile) == selected.identity else {
                status.state = .unreadable; return
            }
            guard unchanged(selectedSnapshot), !ClaudeAccountAdapter.isCredentialExpired(selected.credential, now: now()) else {
                status.state = .unreadable; return
            }
            let digest = selected.identity.digest
            let rebound = binding.identityDigest.map { $0 != digest } ?? false
            let account = ClaudeAccountAdapter.accountKey(
                accountUuid: selected.identity.account.uuidString,
                organizationUuid: selected.identity.organization.uuidString)
            try await persist(.init(identityDigest: digest, connectionRequested: true),
                              reboundTo: rebound ? account : nil)
            proof = (selected, profile, readAt); codeProof = nil
            status = .init(state: .connected, gate: true, appPresent: true, codeAbsent: codeAbsent,
                           usingApp: true, codeExpired: codeExpired)
            updateGate()
        } catch { status.state = .unreadable }
    }

    func resolve() async throws -> Resolved? {
        await enter(); defer { leave() }
        if let pending = pendingProfile429 {
            pendingProfile429 = nil
            guard case .rateLimited(_, let details) = pending.error else { throw pending.error }
            guard let until = pending.until else {
                throw AccountAdapterError.rateLimited(retryAfter: 0, details: details)
            }
            let left = Int(until.timeIntervalSince(now()).rounded(.up))
            // A wait that has ended asks for nothing: the poll goes ahead.
            if left > 0 { throw AccountAdapterError.rateLimited(retryAfter: left, details: details) }
        }
        let resolved = try await selectSource()
        if let resolved {
            baselines[resolved.source] = resolved.credential.accessToken
            polledSource = resolved.source
        }
        return resolved
    }

    private func selectSource() async throws -> Resolved? {
        try await restore()
        let presence = detector()
        let cli: ClaudeCodeCredentialRead
        do { cli = try code.readOutcome() }
        catch {
            status.gate = false; status.codeAbsent = false; status.codeExpired = false
            canConnect = false
            if binding.identityDigest == nil { throw error }
            // A connected app source does not depend on the CLI remaining absent/readable.
            return try await resolveApp(presence: presence, codeCredential: nil, codeReadAt: now())
        }
        let codeReadAt = now()
        updateGate(cli: cli, presence: presence)
        status.appPresent = presence.app == .present
        guard binding.identityDigest != nil else {
            status.usingApp = false
            if case .available(let credential) = cli, !status.codeExpired {
                status.state = .unavailable
                return .init(credential: credential, source: .oauth, profile: nil,
                             credentialReadAt: codeReadAt)
            }
            if presence.canConnect {
                status.state = binding.permissionDenied ? .permissionRequired : .ready
            } else if presence.app == .present, presence.config == .present,
                      presence.cacheMarker == .absent {
                status.state = .signInRequired
            } else {
                status.state = .unavailable
            }
            if presence.canConnect, binding.connectionRequested, !binding.permissionDenied {
                do {
                    if try await candidate(allowInteraction: false) != nil { status.state = .ready }
                } catch {
                    // The poll still ends as Claude Code's expiry, not as an app read failure.
                    guard status.codeExpired else { throw error }
                }
            }
            // An expired item still counts as detected: the adapter's own expiry gate ends the
            // poll without a request.
            if case .available(let credential) = cli {
                return .init(credential: credential, source: .oauth, profile: nil,
                             credentialReadAt: codeReadAt)
            }
            // Preserve the existing CLI decode-failure result, but never open the connect gate.
            return nil
        }
        let credential: ClaudeCredential?
        if case .available(let value) = cli,
           !ClaudeAccountAdapter.isCredentialExpired(value, now: now()) { credential = value }
        else { credential = nil }
        return try await resolveApp(presence: presence, codeCredential: credential,
                                    codeReadAt: codeReadAt)
    }

    private func resolveApp(presence: ClaudeAppPresence, codeCredential: ClaudeCredential?,
                            codeReadAt: Date) async throws -> Resolved? {
        status.appPresent = presence.app == .present
        status.usingApp = true
        if let cli = codeCredential {
            let checked: ClaudeProfileResponse?
            let checkedAt: Date
            if let cached = codeProof, cached.0 == cli { checked = cached.1; checkedAt = cached.2 }
            else {
                checked = try await verifiedProfile(cli, source: .oauth)
                checkedAt = now()
                if let checked { codeProof = (cli, checked, checkedAt) }
            }
            if let checked, identity(checked)?.digest == binding.identityDigest,
               !ClaudeAccountAdapter.isCredentialExpired(cli, now: now()) {
                status.usingApp = false; status.state = .connected
                return .init(credential: cli, source: .oauth, profile: checked,
                             profileReadAt: checkedAt, credentialReadAt: codeReadAt)
            }
            status.state = .codeIdentityDiffers
        }
        guard presence.app == .present, presence.config == .present else {
            status.state = .unavailable; throw unavailable()
        }
        guard !binding.permissionDenied else { status.state = .permissionRequired; throw unavailable() }
        guard !binding.requiresReconnect else { status.state = .accountChanged; throw unavailable() }
        guard let selected = try await candidate(allowInteraction: false) else { throw unavailable() }
        let selectedAt = now()
        guard selected.identity.digest == binding.identityDigest else {
            try await changedIdentity(); throw unavailable()
        }
        let profile: ClaudeProfileResponse
        let profileReadAt: Date
        if let cached = proof, cached.0 == selected { profile = cached.1; profileReadAt = cached.2 }
        else {
            guard let verified = try await verifiedProfile(selected.credential,
                                                           source: .claudeApp) else {
                status.state = .unreadable; throw unavailable()
            }
            profileReadAt = now()
            guard identity(verified) == selected.identity,
                  identity(verified)?.digest == binding.identityDigest else {
                try await changedIdentity(); throw unavailable()
            }
            profile = verified
        }
        guard unchanged(selectedSnapshot), !ClaudeAccountAdapter.isCredentialExpired(selected.credential, now: now()) else {
            status.state = .unreadable; throw unavailable()
        }
        proof = (selected, profile, profileReadAt)
        status.state = codeCredential == nil ? .connected : .codeIdentityDiffers
        return .init(credential: selected.credential, source: .claudeApp, profile: profile,
                     profileReadAt: profileReadAt, credentialReadAt: selectedAt)
    }

    private func changedIdentity() async throws {
        var next = binding; next.requiresReconnect = true
        // Stop in memory even if saving fails; next selection will independently reject identity.
        status.state = .accountChanged; proof = nil
        try await persist(next)
        updateGate()
    }

    private var selectedSnapshot = Data()
    private func candidate(allowInteraction: Bool) async throws -> ClaudeAppCandidate? {
        let snapshot: ClaudeAppConfigSnapshot
        do { snapshot = try readConfig() }
        catch { status.state = .unreadable; throw error }
        let config: ClaudeAppCache.Config
        do { config = try JSONDecoder().decode(ClaudeAppCache.Config.self, from: snapshot.bytes) }
        catch { status.state = .unreadable; return nil }
        guard config.legacy != nil || config.scoped != nil else { status.state = .noEntry; return nil }
        if key == nil, !(try await obtainKey(allowInteraction: allowInteraction)) { return nil }
        func select(_ key: Data) throws -> ClaudeAppSelection {
            ClaudeAppCache.select(
                legacy: try config.legacy.map { try ClaudeAppCrypto.decrypt($0, key: key) },
                scoped: try config.scoped.map { try ClaudeAppCrypto.decrypt($0, key: key) },
                account: config.lastKnownAccountUuid, now: now())
        }
        let selection: ClaudeAppSelection
        do { selection = try select(key!) }
        catch {
            // A rotated Safe Storage key invalidates the memory cache. The recovery read is
            // silent even during Connect: a click authorizes at most one dialog.
            key = nil
            guard try await obtainKey(allowInteraction: false) else { return nil }
            do { selection = try select(key!) }
            catch { status.state = .unreadable; return nil }
        }
        guard unchanged(snapshot.fingerprint) else { status.state = .unreadable; return nil }
        selectedSnapshot = snapshot.fingerprint
        switch selection {
        case .candidate(let candidate): return candidate
        case .expired: status.state = .expired
        case .ambiguous: status.state = .ambiguous
        case .noEntry: status.state = .noEntry
        case .unreadable: status.state = .unreadable
        }
        return nil
    }

    private func obtainKey(allowInteraction: Bool) async throws -> Bool {
        guard allowInteraction || !binding.permissionDenied else { status.state = .permissionRequired; return false }
        switch readKey(allowInteraction) {
        case .password(let password):
            key = try ClaudeAppCrypto.derive(password: password); return true
        case .permissionDenied:
            status.state = .permissionRequired
            var next = binding; next.permissionDenied = true
            do { try await persist(next) }
            catch { binding.permissionDenied = true; updateGate(); throw error }
            updateGate()
            return false
        case .unavailable: status.state = .unreadable; return false
        }
    }

    /// The credential's verified profile, or nil when there is none to be had. A 429 throws what
    /// `ClaudeAccountAdapter.profile429` makes of it, so the poll stops there and no other
    /// request (the Claude app's, after Claude Code's) follows it. The refused token becomes its
    /// source's baseline and the source the one watched, as a polled token does: the wait that
    /// follows is that token's, and it is no rotation when the wait ends.
    private func verifiedProfile(_ credential: ClaudeCredential,
                                 source: QuotaSource) async throws -> ClaudeProfileResponse? {
        guard !ClaudeAccountAdapter.isCredentialExpired(credential, now: now()) else { return nil }
        let bytes: Data, response: HTTPURLResponse
        do {
            (bytes, response) = try await fetcher.get(ClaudeAccountAdapter.profileURL,
                headers: ["Authorization": "Bearer \(credential.accessToken)",
                          "anthropic-beta": ClaudeAccountAdapter.profileBetaHeader])
        } catch { return nil }
        if response.statusCode == 429 {
            baselines[source] = credential.accessToken
            polledSource = source
            throw ClaudeAccountAdapter.profile429(response, data: bytes,
                                                  token: credential.accessToken,
                                                  expiresAt: credential.expiresAt, now: now())
        }
        do {
            guard (200...299).contains(response.statusCode) else { return nil }
            let profile = try JSONDecoder().decode(ClaudeProfileResponse.self, from: bytes)
            guard identity(profile) != nil else { return nil }
            return profile
        } catch { return nil }
    }
    private func identity(_ profile: ClaudeProfileResponse) -> ClaudeAppIdentity? {
        guard let a = profile.account.uuid.flatMap(UUID.init(uuidString:)),
              let o = profile.organization?.uuid.flatMap(UUID.init(uuidString:)) else { return nil }
        return .init(account: a, organization: o)
    }
    private func unavailable() -> AccountAdapterError {
        if status.state == .expired { return .credentialExpired(details: nil) }
        return .credentialUnreadable("Claude app source unavailable")
    }
}
