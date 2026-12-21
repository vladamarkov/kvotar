import Foundation
import KvotarCore

/// Codex account-quota adapter (Baseline §8.1, §8.2, §8.3, §8.7, §5.2; task Step 9).
///
/// Applies the RPC-primary → `wham/usage`-fallback precedence (ARCHITECTURE.md §Data source map,
/// §Timeout chain): it tries the app-server RPC first and, on any RPC failure or 429, falls through
/// to the direct `wham/usage` client before surfacing an error. It normalizes either source into a
/// shared `QuotaSnapshot` and reports only — it owns no poll timer and never writes to
/// `SQLiteStore` (persistence is `writePoll`, owned by `PollEngine`).
///
/// Null-window rule (§8.3, §13): `rate_limit: null` (wham) or `primary: null` (RPC) is a healthy
/// no-active-window state — leave the window fields `nil` (display `—`), do not set a warning /
/// `rateLimitReached` on null alone.
///
/// `actor` because it caches cross-call identity (`email`, `planType`) and health under Swift 6
/// strict concurrency, matching `ClaudeAccountAdapter` and the `AccountAdapter` protocol's
/// `var health { get async }`.
public actor CodexAccountAdapter: AccountAdapter {

    private let rpc: CodexRPCPolling
    private let wham: CodexWhamClient
    private let auth: CodexTokenProvider
    private let metadataReader: CodexSQLiteMetadataReader
    private let overallBudget: Duration

    private var currentHealth: AdapterHealth = .unknown

    /// Thrown when a poll exceeds the §13.3 overall Codex budget across the RPC + wham legs.
    /// Surfaces to the caller as a generic failure → Idle/fallback (not a rate-limit).
    public struct OverallBudgetExceeded: Error {}

    /// Cached account identity — Codex carries `email`/`plan_type` on every RPC/wham response, but
    /// we still only expose them once resolved and reuse them if a later poll omits them (§8.0.3 /
    /// §8.2 identity handling).
    private var cachedEmail: String?
    private var cachedPlanType: String?

    /// Last observed unanchored-window verdict, so `noteUnanchored` logs edges, not levels.
    private var wasUnanchored = false

    /// The previous poll's **raw** `(when we asked, what the provider said)` pair — the input to the
    /// invariance clause below (REV-64 §4). Recorded *before* the rule nulls an unanchored anchor,
    /// because the dropped value is exactly what the next poll has to compare against.
    ///
    /// One slot serves both transports: a poll runs RPC **or** wham, never both — the monthly
    /// supplement calls `mergeWhamSupplement`, not `normalize(wham:)` — so the two can never
    /// interleave observations into this pair.
    private var lastRawAnchor: AnchorSlot?

    /// The same raw pair for the **main secondary** (the weekly on Plus/Pro/Business), kept apart
    /// from the primary's because the two windows start at different times: one shared slot would
    /// clear the other window's evidence every poll. Recorded and cleared by the primary's rules —
    /// both transports, never the monthly supplement, cleared on an account switch.
    private var lastRawSecondaryAnchor: AnchorSlot?

    /// One window's raw `(when we asked, what the provider said)` pair.
    typealias RawAnchor = (askedAt: Date, resetsAt: Date)

    /// What one window's slot keeps between polls: the raw pair, the width it was reported with
    /// (a change of width is a different window, so it is no predecessor), and how long the
    /// reply took (the provider computes its placeholder somewhere inside that span, so a slow
    /// reply can explain that much drift on its own).
    struct AnchorSlot: Equatable {
        let askedAt: Date
        let resetsAt: Date
        let windowSeconds: Int
        let replyDelay: TimeInterval
    }

    // MARK: Account boundary (decision record 0006)

    /// The owner of the last accepted reading. When a reading arrives under another key, the
    /// cached email and plan and the raw reset anchor are cleared before it is normalized, so the
    /// new account borrows nothing from the previous one.
    private var lastOwner: AccountKey?

    /// The sign-in file's fingerprint when the child was last started, as far as this adapter
    /// knows. A child keeps the sign-in it started with, so a different fingerprint means the
    /// child may be out of date and is restarted once. Memory only: never stored, never logged.
    private var childFingerprint: CodexSignInFile.Fingerprint?

    /// Polls in a row that found the child answering for a workspace other than the sign-in
    /// file's. After `maxMismatchPolls` the child is no longer restarted for it; the poll fails
    /// until the file changes.
    private var mismatchPolls = 0
    static let maxMismatchPolls = 3

    // MARK: History binding (docs/spec/usage-breakdown.md, "Whose history it is")

    /// The proof of the last accepted reading, for the weekly history request: set only when a
    /// poll returns an identified reading of a sign-in file that names a workspace, the reading's
    /// own; cleared when a poll starts. Memory only: never stored, never logged.
    private var historyBinding: CodexHistoryBinding?
    private var bindingSerial = 0
    /// The sign-in file's fingerprint at the previous poll, and how many times it was seen to
    /// change while this process ran. A refusal of the history request is lifted only after such
    /// a change, once the account is proven again.
    private var lastSeenFingerprint: CodexSignInFile.Fingerprint?
    private var signInChangeCount = 0

    /// - Parameter overallBudget: total wall-clock budget across the RPC + wham legs of one poll
    ///   (Baseline §13.3: 18s; RPC worst case ≈12s + wham 10s would otherwise reach ≈22s).
    /// - Parameter auth: the sign-in file, read passively around every poll. It has no default on
    ///   purpose: a default would read the real `~/.codex/auth.json` from any test that forgot it.
    public init(
        rpc: CodexRPCPolling,
        wham: CodexWhamClient,
        auth: CodexTokenProvider,
        metadataReader: CodexSQLiteMetadataReader = CodexSQLiteMetadataReader(),
        overallBudget: Duration = .seconds(18)
    ) {
        self.rpc = rpc
        self.wham = wham
        self.auth = auth
        self.metadataReader = metadataReader
        self.overallBudget = overallBudget
    }

    public var health: AdapterHealth { currentHealth }

    // MARK: - AccountAdapter

    /// One poll with RPC → wham precedence, bounded by the §13.3 overall Codex budget. Any RPC error
    /// (timeout, crash, 429, or unavailable binary) falls through to `wham/usage` before an error is
    /// surfaced (ARCHITECTURE.md §Data source map; on RPC 429, fall through before counting the 429,
    /// §9.3). If the combined RPC + wham sequence exceeds `overallBudget`, both legs are cancelled
    /// and `OverallBudgetExceeded` is thrown → Idle/fallback.
    public func fetchQuotaSnapshot() async throws -> QuotaSnapshot {
        do {
            return try await withDeadline(overallBudget) { try await self.fetchQuotaSnapshotInner() }
        } catch is OverallBudgetExceeded {
            currentHealth = .unknown
            Logger.warning("Codex poll exceeded overall budget", component: .codexAccountAdapter,
                           metadata: ["budget": "\(overallBudget)"])
            throw OverallBudgetExceeded()
        }
    }

    /// Runs `work` but throws `OverallBudgetExceeded` if it outlasts `budget`. The losing branch is
    /// cancelled; because `CodexRPCClient.call` is cancellation-aware and wham is a URLSession fetch,
    /// both legs unwind promptly on expiry.
    private func withDeadline<T: Sendable>(
        _ budget: Duration,
        _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: budget)
                throw OverallBudgetExceeded()
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    private func fetchQuotaSnapshotInner() async throws -> QuotaSnapshot {
        historyBinding = nil
        let file = auth.signInFile()
        observe(file.fingerprint)
        let outcome: ChildOutcome
        do {
            outcome = try await readChild(file: file)
        } catch let error as AccountAdapterError {
            currentHealth = Self.health(for: error)
            Logger.warning("Codex reading not accepted", component: .codexAccountAdapter,
                           metadata: Logger.metadata(for: error))
            throw error
        }

        switch outcome {
        case .accepted(let account, let rateLimits, let owner, let requestedAt, let receivedAt):
            noteOwner(owner)
            var snapshot = normalize(account: account, rateLimits: rateLimits,
                                     requestedAt: requestedAt, receivedAt: receivedAt,
                                     accountKey: owner)
            do {
                snapshot = try await supplementMonthlyLimitIfNeeded(snapshot, file: file)
            } catch let error as AccountAdapterError {
                currentHealth = Self.health(for: error)
                Logger.warning("Codex reading not accepted", component: .codexAccountAdapter,
                               metadata: Logger.metadata(for: error))
                throw error
            }
            snapshot = applyUsageLimitedSignal(to: snapshot)
            currentHealth = .healthy
            // The file that passed the owner checks names the reading's workspace (a conflict
            // would have thrown above), so the reading is bound to it.
            if case .present(let workspace) = file.status, let workspace = Self.nonBlank(workspace) {
                bind(owner, workspace: workspace, fingerprint: file.fingerprint)
            }
            logPoll("RPC", snapshot)
            return snapshot
        case .useWeb(let reason, let childAnswered):
            Logger.info("Codex RPC unavailable — falling through to wham/usage",
                        component: .codexAccountAdapter, metadata: ["error": reason])
            return try await fetchViaWham(childAnsweredWithoutOwner: childAnswered)
        }
    }

    // MARK: - Owner of a reading (decision record 0006)

    private enum ChildOutcome {
        /// Both calls answered and the reading has an owner.
        /// `requestedAt`: when the quota calls were sent, for the placeholder rule's drift.
        /// `receivedAt`: when each reply came back, which dates its plan reading.
        case accepted(CodexAccountRead, CodexRateLimits, AccountKey, requestedAt: Date,
                      receivedAt: CodexRPCReceipt?)
        /// The child did not answer, or its replies do not say whose they are. The web path reads
        /// the sign-in file itself and its reply names its own owner.
        /// `childAnswered`: the child replied and named no owner, as opposed to not replying.
        case useWeb(reason: String, childAnswered: Bool = false)
    }

    /// The two app-server calls, with the restart rules around them.
    ///
    /// 1. The sign-in file differs from the one the child started under: restart before the calls,
    ///    once per fingerprint. This covers a switch, a sign-out and sign-in, and token rotation.
    /// 2. The child's workspace differs from the file's: the child is out of date. Restart it and
    ///    ask once more; the overall poll deadline bounds the second attempt.
    /// 3. The two calls name different workspaces: the same as 2.
    /// 4. The file changed while the calls ran: the result is dropped and the poll fails. The next
    ///    poll starts with rule 1. The same when a call failed and the file changed meanwhile:
    ///    the web path is not taken.
    ///
    /// A conflict (2, 3 after the retry, or 4) throws `ownerNotEstablished` and does not use the
    /// web path; neither does a cancelled poll. Only a child that did not answer, or whose replies
    /// carry no owner, falls through to the web path, as before.
    private func readChild(file: CodexSignInFile) async throws -> ChildOutcome {
        if let startedUnder = childFingerprint, startedUnder != file.fingerprint {
            childFingerprint = file.fingerprint
            mismatchPolls = 0
            Logger.info("Codex sign-in file changed — restarting the app-server child",
                        component: .codexAccountAdapter)
            do {
                try await rpc.restart()
            } catch {
                try Self.rethrowIfCancelled(error)
                return .useWeb(reason: "\(error)")
            }
        } else if childFingerprint == nil {
            childFingerprint = file.fingerprint
        }

        var retried = false
        while true {
            let account: CodexAccountRead
            let rateLimits: CodexRateLimits
            let requestedAt = Date()
            let receivedAt: CodexRPCReceipt?
            do {
                (account, rateLimits, receivedAt) = try await rpc.pollWithReceipt()
            } catch {
                try Self.rethrowIfCancelled(error)
                if retried {
                    throw AccountAdapterError.ownerNotEstablished(
                        "app-server child failed after a conflict")
                }
                // The web path would start from a sign-in that is not the one this poll began
                // with: the poll fails, and the next one starts with rule 1.
                guard auth.signInFile().fingerprint == file.fingerprint else {
                    throw AccountAdapterError.ownerNotEstablished(
                        "sign-in file changed while the app-server call failed")
                }
                return .useWeb(reason: "\(error)")
            }

            guard auth.signInFile().fingerprint == file.fingerprint else {
                throw AccountAdapterError.ownerNotEstablished("sign-in file changed during the poll")
            }

            let fileWorkspace: String?
            switch file.status {
            case .absent:
                // The app-server answers and there is no file to check it against: one history,
                // "account not identified", with no switch detection.
                return .accepted(account, rateLimits, .unidentified, requestedAt: requestedAt,
                                 receivedAt: receivedAt)
            case .unreadable, .malformed:
                // Not the "not identified" mode: the file is there, Kvotar could not use it, and
                // without it the child's workspace cannot be checked.
                throw AccountAdapterError.ownerNotEstablished("sign-in file could not be used")
            case .present(let workspaceId):
                fileWorkspace = workspaceId
            }

            // A blank id is a missing id: an empty user id would give two logins in one
            // workspace the same key.
            let userId = Self.nonBlank(account.userId)
            let childWorkspace = Self.nonBlank(account.workspaceRouting?.chatgptAccountId)
            let limitsWorkspace = Self.nonBlank(rateLimits.accountId)

            // A conflict is looked for first, among whatever workspace ids are present: two
            // ids that disagree are a conflict also when a third id is missing.
            let named = [childWorkspace, limitsWorkspace, Self.nonBlank(fileWorkspace)]
                .compactMap { $0 }
            let conflict = Set(named).count > 1

            if !conflict {
                guard let userId, let childWorkspace, limitsWorkspace != nil else {
                    if retried {
                        // The conflict that caused the restart was real. A child that now names
                        // no owner has not cleared it, so the web path is not taken.
                        throw AccountAdapterError.ownerNotEstablished(
                            "app-server child names no owner after a conflict")
                    }
                    // Missing ids are not a conflict and not a reason to restart (the workspace
                    // field is experimental upstream).
                    return .useWeb(reason: "app-server replies carry no owner",
                                   childAnswered: true)
                }
                mismatchPolls = 0
                return .accepted(account, rateLimits, AccountKey.identified(
                    tool: .codex, userId: userId, workspaceId: childWorkspace),
                    requestedAt: requestedAt, receivedAt: receivedAt)
            }

            // Nothing from this reading is kept.
            if retried || mismatchPolls >= Self.maxMismatchPolls {
                throw AccountAdapterError.ownerNotEstablished(
                    "app-server child answers for another workspace")
            }
            retried = true
            mismatchPolls += 1
            Logger.info("Codex app-server child is out of date — restarting it",
                        component: .codexAccountAdapter,
                        metadata: ["attempt": "\(mismatchPolls)"])
            do {
                try await rpc.restart()
            } catch {
                try Self.rethrowIfCancelled(error)
                // A known conflict never falls through to the web path, also when the restart
                // or the call after it fails.
                throw AccountAdapterError.ownerNotEstablished(
                    "app-server child could not be restarted after a conflict")
            }
        }
    }

    private static func nonBlank(_ value: String?) -> String? { AccountKey.usableId(value) }

    /// Counts a change of the sign-in file and remembers the file seen, together.
    private func observe(_ fingerprint: CodexSignInFile.Fingerprint) {
        if let last = lastSeenFingerprint, last != fingerprint { signInChangeCount += 1 }
        lastSeenFingerprint = fingerprint
    }

    private func bind(_ owner: AccountKey, workspace: String,
                      fingerprint: CodexSignInFile.Fingerprint) {
        // The file a reading proves is the file seen: a token the web fallback reads after the
        // app-server leg was counted against the file read before it, so a binding never carries
        // a count that the next poll would raise for the same token.
        observe(fingerprint)
        guard !owner.isUnidentified, case .contents = fingerprint else { return }
        // A sign-in reached through a link (the file or the Codex home) gets no binding, so no
        // history request: its continuity cannot be established by `stat`.
        guard auth.identityNow() != nil else {
            Logger.debug("Codex history not bound — sign-in is not a plain file",
                         component: .codexAccountAdapter)
            return
        }
        bindingSerial += 1
        historyBinding = CodexHistoryBinding(account: owner, workspaceId: workspace,
                                             fingerprint: fingerprint, serial: bindingSerial,
                                             signInChanges: signInChangeCount)
    }

    private static func isAdvertisedWait(_ error: Error) -> Bool {
        if case AccountAdapterError.rateLimited = error { return true }
        return false
    }

    private static func rethrowIfCancelled(_ error: Error) throws {
        if error is CancellationError || Task.isCancelled { throw CancellationError() }
    }

    /// The owner a web reply names for itself. The reply must carry both ids, and its workspace
    /// must be the one the request asked for.
    private static func webOwner(_ result: CodexWhamResult) throws -> AccountKey {
        guard let userId = nonBlank(result.usage.userId),
              let workspaceId = nonBlank(result.usage.accountId) else {
            throw AccountAdapterError.ownerNotEstablished("web reply carries no owner")
        }
        if let sent = result.sentWorkspaceId, sent != workspaceId {
            throw AccountAdapterError.ownerNotEstablished("web reply is for another workspace")
        }
        return AccountKey.identified(tool: .codex, userId: userId, workspaceId: workspaceId)
    }

    /// Clears what belongs to the previous account before a reading of another one is normalized:
    /// the cached email and plan, and the raw reset anchor. Token rotation keeps the key, so it
    /// clears nothing.
    private func noteOwner(_ owner: AccountKey) {
        guard owner != lastOwner else { return }
        if lastOwner != nil {
            Logger.info("Codex reading belongs to another account — cached identity cleared",
                        component: .codexAccountAdapter)
        }
        lastOwner = owner
        cachedEmail = nil
        cachedPlanType = nil
        lastRawAnchor = nil
        lastRawSecondaryAnchor = nil
        wasUnanchored = false
    }

    /// `childAnsweredWithoutOwner`: the web call is here only to prove an owner the working
    /// child did not name. Its failure then means the owner is not established. It does not
    /// mean the user is signed out, which a working child contradicts. A wait the endpoint
    /// asks for is still passed on as it is.
    private func fetchViaWham(childAnsweredWithoutOwner: Bool = false) async throws -> QuotaSnapshot {
        let file = auth.signInFile()
        do {
            let requestedAt = Date()
            let result = try await wham.fetchUsage()
            guard auth.signInFile().fingerprint == file.fingerprint else {
                throw AccountAdapterError.ownerNotEstablished(
                    "sign-in file changed during the web call")
            }
            let owner = try Self.webOwner(result)
            noteOwner(owner)
            let snapshot = applyUsageLimitedSignal(
                to: normalize(wham: result.usage, headers: result.headers,
                              requestedAt: requestedAt, receivedAt: result.receivedAt,
                              accountKey: owner))
            currentHealth = .healthy
            // Bound only to the token the request actually sent: the client's own read must be
            // the same file as the adapter's reads before and after the call, and the request
            // must have named a workspace (the reply's own, checked by `webOwner`).
            if let sent = result.sentFingerprint, sent == file.fingerprint,
               let workspace = Self.nonBlank(result.sentWorkspaceId) {
                bind(owner, workspace: workspace, fingerprint: file.fingerprint)
            }
            logPoll("wham", snapshot)
            return snapshot
        } catch {
            try Self.rethrowIfCancelled(error)
            // A failure that belongs to the previous sign-in says nothing about the current one:
            // it must not mark the account signed out or set its health.
            var failure: Error = auth.signInFile().fingerprint == file.fingerprint
                ? error
                : AccountAdapterError.ownerNotEstablished(
                    "the web call failed while the sign-in file changed")
            if childAnsweredWithoutOwner, !Self.isAdvertisedWait(failure),
               (failure as? AccountAdapterError)?.isOwnerNotEstablished != true {
                failure = AccountAdapterError.ownerNotEstablished(
                    "the child named no owner and the web call did not prove one")
            }
            if let adapterError = failure as? AccountAdapterError {
                currentHealth = Self.health(for: adapterError)
            } else {
                currentHealth = .unknown
            }
            Logger.warning("Codex wham/usage fallback failed",
                           component: .codexAccountAdapter, metadata: Logger.metadata(for: failure))
            throw failure
        }
    }

    // MARK: - Normalization: RPC (Baseline §8.1)

    /// Maps the two RPC result payloads into a `QuotaSnapshot`. Windows are taken from
    /// `account/rateLimits/read`; `null` primary/secondary → Null-window (fields `nil`, no warning).
    /// **`spendControlReached` *is* carried by RPC** (STEP_98, corrected from the opposite claim):
    /// the 2026-08-12 capture shows it on every `account/rateLimits/read` body, beside
    /// `rateLimitReachedType`. **Saved resets** (`rateLimitResetCredits`) go to the reading's
    /// provenance only, with what the list proves; `rateLimitResetCreditsCount` stays nil on this
    /// path, so `poll_snapshots` and the hourly summary are as before.
    /// An **unanchored** primary or main secondary window loses its reset here (REV-57 §4/§5).
    /// `requestedAt` is when the quota call was sent (`nil`: at `now`); the placeholder rule
    /// judges drift from it, so a slow reply is not read as a window that started.
    func normalize(account: CodexAccountRead, rateLimits: CodexRateLimits,
                   now: Date = Date(), requestedAt: Date? = nil,
                   receivedAt: CodexRPCReceipt? = nil,
                   accountKey: AccountKey? = nil) -> QuotaSnapshot {
        mergeIdentity(email: account.account.email,
                      planType: account.account.planType ?? rateLimits.rateLimits.planType)

        let limits = rateLimits.rateLimits
        let primary = limits.primary
        let secondary = limits.secondary

        // RPC reports the window width in minutes; wham in seconds. Normalize to seconds here so
        // the rule below and `QuotaSnapshot` speak one unit (REV-57 §4.1).
        let primaryWindowSeconds = primary?.windowDurationMins.map { $0 * 60 }
        let primaryResetsAt = Self.date(primary?.resetsAt)
        let unanchored = Self.classifyWindow(
            usedPct: primary?.usedPercent, resetsAt: primaryResetsAt,
            windowSeconds: primaryWindowSeconds, now: now, requestedAt: requestedAt,
            slot: &lastRawAnchor)
        noteUnanchored(unanchored, source: "RPC", windowSeconds: primaryWindowSeconds)
        // The main secondary gets the same rule with its own predecessor: a not-started weekly
        // is sent as `asked + width` too, and its reset feeds the weekly record and pace.
        let secondaryWindowSeconds = secondary?.windowDurationMins.map { $0 * 60 }
        let secondaryResetsAt = Self.date(secondary?.resetsAt)
        let secondaryUnanchored = Self.classifyWindow(
            usedPct: secondary?.usedPercent, resetsAt: secondaryResetsAt,
            windowSeconds: secondaryWindowSeconds, now: now, requestedAt: requestedAt,
            slot: &lastRawSecondaryAnchor)

        // D1: working assumption — validate when blocked-state captured.
        // RPC blocked shape is unconfirmed; when windows are null we treat it as healthy/no-active
        // window and defer over-quota detection to wham (§8.3, §20 D1). With windows present, a
        // non-nil `rateLimitReachedType` is the provisional over-quota signal.
        let reached: Bool?
        if primary == nil && secondary == nil {
            reached = nil
        } else {
            reached = limits.rateLimitReachedType != nil
        }

        return QuotaSnapshot(
            tool: .codex,
            // Utilization survives an unanchored window — 0% is true and useful; only the
            // deadline was fiction (REV-57 §4).
            primaryUsedPct: primary?.usedPercent,
            primaryResetsAt: unanchored ? nil : primaryResetsAt,
            primaryWindowSeconds: primaryWindowSeconds,
            secondaryUsedPct: secondary?.usedPercent,
            secondaryResetsAt: secondaryUnanchored ? nil : secondaryResetsAt,
            // Same minutes → seconds normalization as the primary above (STEP_188): the wire has
            // always carried this and nothing read it.
            secondaryWindowSeconds: secondaryWindowSeconds,
            rateLimitReached: reached,
            // Codex `credits`/`extra_usage` is Alpha-deferred (P2-7 / A2, §8.1 "Extra charge row
            // (Alpha)"): `credits` is null on Enterprise (the only validated plan), so `.disabled`
            // is intentional here, not an unhandled field.
            extraUsage: .disabled,
            spendControlReached: limits.spendControlReached,
            rateLimitResetCreditsCount: nil,
            creditsBalance: limits.credits?.balance,
            additionalRateLimits: Self.additionalLimits(from: rateLimits, now: now),
            monthlyLimit: Self.monthlyLimit(from: limits.individualLimit),
            source: .appServerRPC,
            email: cachedEmail,
            planType: cachedPlanType,
            accountKey: accountKey,
            // Each reply that named a plan is one plan reading, both when the two name different
            // plans (`planType` above keeps the first); a plan from the cache is none. Each is
            // dated when its own reply came back.
            provenance: ReadingProvenance(
                plans: [
                    account.account.planType.map {
                        PlanReading(source: .codexAccount, readAt: receivedAt?.account ?? now,
                                    word: $0)
                    },
                    limits.planType.map {
                        PlanReading(source: .codexRateLimits,
                                    readAt: receivedAt?.rateLimits ?? now, word: $0)
                    },
                ].compactMap { $0 },
                reachedSignals: reached == true ? [.provider] : [],
                balance: limits.credits?.recordedBalance,
                savedResets: rateLimits.rateLimitResetCredits?.savedResets)
        )
    }

    /// Live Enterprise/Business accounts can return a healthy RPC null-window with no
    /// `individualLimit`, while `wham/usage` carries the monthly workspace limit. Treat wham as a
    /// field supplement in that narrow shape instead of letting the next RPC poll erase the monthly
    /// layout. Supplement failure is non-fatal: the RPC poll remains healthy.
    ///
    /// The supplement is a second request, so it can answer for another account when a switch
    /// happens between the two: it is merged only when its own ids give the reading's key and the
    /// sign-in file did not change meanwhile. Otherwise it is discarded and the RPC poll stands.
    ///
    /// A sign-in file that changed while the supplement ran, or a cancelled call, fails the whole
    /// poll: the reading was taken for an account that may no longer be the one signed in, and it
    /// must not be published as healthy after the change.
    private func supplementMonthlyLimitIfNeeded(
        _ snapshot: QuotaSnapshot, file: CodexSignInFile
    ) async throws -> QuotaSnapshot {
        guard snapshot.monthlyLimit == nil,
              snapshot.isNullWindow,
              Self.isPeriodQuotaPlan(snapshot.planType)
        else { return snapshot }

        do {
            let fetched: Result<CodexWhamResult, Error>
            do { fetched = .success(try await wham.fetchUsage()) } catch { fetched = .failure(error) }
            if case .failure(let error) = fetched { try Self.rethrowIfCancelled(error) }
            guard auth.signInFile().fingerprint == file.fingerprint else {
                throw AccountAdapterError.ownerNotEstablished(
                    "sign-in file changed during the monthly supplement")
            }
            let result = try fetched.get()
            guard let owner = try? Self.webOwner(result), owner == snapshot.accountKey else {
                Logger.info("Codex monthly supplement is for another account — discarded",
                            component: .codexAccountAdapter)
                return snapshot
            }
            // The owner is proven, so the web reply's plan is a plan reading of this account,
            // also when the reply carries no usable monthly limit and nothing else is merged.
            var snapshot = snapshot
            if let plan = result.usage.planType {
                snapshot.provenance.plans.append(
                    PlanReading(source: .codexWeb, readAt: result.receivedAt ?? Date(), word: plan))
            }
            // So are its saved resets, when the app-server sent no count: the web count alone,
            // also when nothing else is merged. The snapshot's own count field is left as it was.
            if snapshot.provenance.savedResets == nil {
                snapshot.provenance.savedResets = result.usage.rateLimitResetCredits?.savedResets
            }
            guard let monthly = Self.monthlyLimit(from: result.usage.spendControl?.individualLimit) else {
                return snapshot
            }
            Logger.info("Codex RPC missing monthly limit — supplemented from wham/usage",
                        component: .codexAccountAdapter,
                        metadata: ["plan": snapshot.planType ?? "unknown"])
            return Self.mergeWhamSupplement(into: snapshot, usage: result.usage,
                                            headers: result.headers, monthly: monthly, now: Date())
        } catch let error as AccountAdapterError where error.isOwnerNotEstablished {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Logger.info("Codex monthly supplement unavailable — keeping RPC poll",
                        component: .codexAccountAdapter,
                        metadata: ["error": "\(error)"])
            return snapshot
        }
    }

    private static func isPeriodQuotaPlan(_ planType: String?) -> Bool {
        guard let planType = planType?.lowercased() else { return false }
        return planType == "enterprise" || planType == "business"
    }

    static func mergeWhamSupplement(into snapshot: QuotaSnapshot,
                                            usage: CodexWhamUsage,
                                            headers: CodexRateLimitHeaders,
                                            monthly: MonthlyLimit,
                                            now: Date) -> QuotaSnapshot {
        QuotaSnapshot(
            tool: snapshot.tool,
            primaryUsedPct: snapshot.primaryUsedPct,
            primaryResetsAt: snapshot.primaryResetsAt,
            primaryWindowSeconds: snapshot.primaryWindowSeconds,
            secondaryUsedPct: snapshot.secondaryUsedPct,
            secondaryResetsAt: snapshot.secondaryResetsAt,
            // Carried for completeness; this path is null-window-gated, so it is always nil here.
            secondaryWindowSeconds: snapshot.secondaryWindowSeconds,
            rateLimitReached: snapshot.rateLimitReached,
            extraUsage: snapshot.extraUsage,
            prepaid: snapshot.prepaid,
            rateLimitLimit: snapshot.rateLimitLimit ?? headers.limit,
            rateLimitRemaining: snapshot.rateLimitRemaining ?? headers.remaining,
            rateLimitReset: snapshot.rateLimitReset ?? headers.reset,
            spendControlReached: usage.spendControl?.reached ?? snapshot.spendControlReached,
            rateLimitResetCreditsCount: usage.rateLimitResetCredits?.availableCount
                ?? snapshot.rateLimitResetCreditsCount,
            creditsBalance: usage.credits?.balance ?? snapshot.creditsBalance,
            additionalRateLimits: snapshot.additionalRateLimits.isEmpty
                ? additionalLimits(fromWham: usage.additionalRateLimits, now: now)
                : snapshot.additionalRateLimits,
            monthlyLimit: monthly,
            source: .wham,
            nullWindowSource: snapshot.nullWindowSource,
            email: snapshot.email ?? usage.email,
            planType: snapshot.planType ?? usage.planType,
            accountKey: snapshot.accountKey,
            // The web plan was added once its owner was proven (the caller). The merged reply's
            // balance wins where it has one, as `creditsBalance` above. The saved resets come
            // whole from one source: the app-server's when it sent a count, else the web's count.
            provenance: ReadingProvenance(
                plans: snapshot.provenance.plans,
                reachedSignals: snapshot.provenance.reachedSignals,
                balance: usage.credits?.recordedBalance ?? snapshot.provenance.balance,
                savedResets: snapshot.provenance.savedResets
                    ?? usage.rateLimitResetCredits?.savedResets,
                monthlyUnitsSent: snapshot.provenance.monthlyUnitsSent)
        )
    }

    /// Extracts the non-primary entries of `rateLimitsByLimitId` as model allowances, **every
    /// window intact** (STEP_176 — Baseline §15.2). Confirmed 2026-09-10: the main `codex` entry
    /// does appear in the dictionary (skipped by id), and `codex_bengalfox` (Spark) carries a full
    /// `Limits` object with `primary` 300 min and `secondary` 10 080 min — the RPC decoder already
    /// decoded both; only this mapper was throwing them away. Sorted by key for a stable order.
    static func additionalLimits(from rateLimits: CodexRateLimits,
                                 now: Date = Date()) -> [AdditionalRateLimit] {
        guard let byId = rateLimits.rateLimitsByLimitId else { return [] }
        let primaryId = rateLimits.rateLimits.limitId
        return byId
            .filter { key, entry in key != primaryId && entry.limitId != primaryId }
            .sorted { $0.key < $1.key }
            .map { key, entry in
                let primary = modelWindow(usedPct: entry.primary?.usedPercent,
                                          resetsAt: date(entry.primary?.resetsAt),
                                          windowSeconds: entry.primary?.windowDurationMins.map { $0 * 60 },
                                          now: now)
                let secondary = entry.secondary.map {
                    modelWindow(usedPct: $0.usedPercent, resetsAt: date($0.resetsAt),
                                windowSeconds: $0.windowDurationMins.map { $0 * 60 }, now: now)
                }
                return AdditionalRateLimit(
                    id: entry.limitId ?? key,
                    name: entry.limitName,
                    usedPercent: primary.usedPercent,
                    resetsAt: primary.resetsAt,
                    primaryWindowSeconds: primary.windowSeconds,
                    secondary: secondary)
            }
    }

    /// The wham twin (STEP_176), shared by `normalize(wham:)` and `mergeWhamSupplement` so the
    /// monthly-supplement path cannot silently lose a window the direct path keeps. The nested
    /// `rate_limit` object is the captured shape; the flat pre-capture fields are the fallback.
    /// `id` is `metered_feature` — the same key RPC sorts by — so the two transports name one
    /// allowance identically. Provider order is kept (the array is already the provider's list).
    static func additionalLimits(fromWham entries: [CodexWhamUsage.AdditionalLimit]?,
                                 now: Date) -> [AdditionalRateLimit] {
        (entries ?? []).map { entry in
            let primaryRaw = entry.rateLimit?.primaryWindow ?? entry.primaryWindow
            let primary = modelWindow(usedPct: primaryRaw?.usedPercent ?? entry.usedPercent,
                                      resetsAt: date(primaryRaw?.resetAt ?? entry.resetAt),
                                      windowSeconds: primaryRaw?.limitWindowSeconds,
                                      now: now)
            let secondary = entry.rateLimit?.secondaryWindow.map {
                modelWindow(usedPct: $0.usedPercent, resetsAt: date($0.resetAt),
                            windowSeconds: $0.limitWindowSeconds, now: now)
            }
            return AdditionalRateLimit(
                id: entry.meteredFeature ?? entry.limitId,
                name: entry.limitName,
                usedPercent: primary.usedPercent,
                resetsAt: primary.resetsAt,
                primaryWindowSeconds: primary.windowSeconds,
                secondary: secondary)
        }
    }

    /// One model window, with REV-57's **two-clause** unanchored rule applied (0 % used and a
    /// deadline sitting exactly one width out): the deadline is dropped, the 0 % kept. Observed on
    /// Spark's five-hour window on both transports (2026-09-10: `reset_after_seconds` exactly
    /// 18 000, and the RPC and wham probes 54 s apart reported deadlines 54 s apart — recomputed
    /// per request, the REV-57 signature). STEP_102's third clause (drift across polls) is
    /// deliberately **not** applied here: it needs a per-window predecessor, and nothing fires on
    /// a model window — no reset detection, no notification, no forecast — so the cost of the
    /// two-clause rule is at most the ≤ 60 s "not started" flash on a display row at a genuine
    /// window start, never the storm the third clause was written to prevent.
    static func modelWindow(usedPct: Double?, resetsAt: Date?, windowSeconds: Int?,
                            now: Date) -> AdditionalRateLimit.Window {
        let unanchored = isUnanchoredCandidate(usedPct: usedPct, resetsAt: resetsAt,
                                               windowSeconds: windowSeconds, now: now)
        return AdditionalRateLimit.Window(usedPercent: usedPct,
                                          resetsAt: unanchored ? nil : resetsAt,
                                          windowSeconds: windowSeconds)
    }

    // MARK: - Normalization: wham/usage (Baseline §8.2, §8.3)

    /// Maps a `wham/usage` response into a `QuotaSnapshot`. `rate_limit: null` → Null-window
    /// (fields `nil`, no warning). `spend_control.reached` and banked resets are carried here.
    /// `headers` are the rate-limit headers observed on the same response (Step 10, §9.2) — the
    /// RPC path has no HTTP headers, so `normalize(account:rateLimits:)` never populates these.
    func normalize(wham usage: CodexWhamUsage, headers: CodexRateLimitHeaders = .empty,
                   now: Date = Date(), requestedAt: Date? = nil, receivedAt: Date? = nil,
                   accountKey: AccountKey? = nil) -> QuotaSnapshot {
        mergeIdentity(email: usage.email, planType: usage.planType)

        let rateLimit = usage.rateLimit
        let primary = rateLimit?.primaryWindow
        let secondary = rateLimit?.secondaryWindow

        // Already seconds on this transport (`limit_window_seconds`); the RPC twin converts from
        // minutes. Same rule, same units, so the two sources cannot disagree (REV-57 §5).
        let primaryWindowSeconds = primary?.limitWindowSeconds
        let primaryResetsAt = Self.date(primary?.resetAt)
        let unanchored = Self.classifyWindow(
            usedPct: primary?.usedPercent, resetsAt: primaryResetsAt,
            windowSeconds: primaryWindowSeconds, now: now, requestedAt: requestedAt,
            slot: &lastRawAnchor)
        noteUnanchored(unanchored, source: "wham", windowSeconds: primaryWindowSeconds)
        // The main secondary, as on the RPC path: same rule, its own predecessor.
        let secondaryWindowSeconds = secondary?.limitWindowSeconds
        let secondaryResetsAt = Self.date(secondary?.resetAt)
        let secondaryUnanchored = Self.classifyWindow(
            usedPct: secondary?.usedPercent, resetsAt: secondaryResetsAt,
            windowSeconds: secondaryWindowSeconds, now: now, requestedAt: requestedAt,
            slot: &lastRawSecondaryAnchor)

        // D1: working assumption — validate when blocked-state captured.
        // `rate_limit: null` = healthy/no-active-window → nil (§8.3). Otherwise `limit_reached`
        // is the provisional over-quota trigger (§8.2, §20 D1).
        let reached: Bool? = rateLimit == nil ? nil : (rateLimit?.limitReached ?? false)

        return QuotaSnapshot(
            tool: .codex,
            primaryUsedPct: primary?.usedPercent,
            primaryResetsAt: unanchored ? nil : primaryResetsAt,
            primaryWindowSeconds: primaryWindowSeconds,
            secondaryUsedPct: secondary?.usedPercent,
            secondaryResetsAt: secondaryUnanchored ? nil : secondaryResetsAt,
            // Already seconds on this transport, exactly as the primary width above (STEP_188).
            secondaryWindowSeconds: secondaryWindowSeconds,
            rateLimitReached: reached,
            // Codex `credits`/`extra_usage` Alpha-deferred (P2-7 / A2, §8.1) — null on Enterprise,
            // so `.disabled` is intentional. See the RPC normalize path above.
            extraUsage: .disabled,
            rateLimitLimit: headers.limit,
            rateLimitRemaining: headers.remaining,
            rateLimitReset: headers.reset,
            spendControlReached: usage.spendControl?.reached,
            rateLimitResetCreditsCount: usage.rateLimitResetCredits?.availableCount,
            creditsBalance: usage.credits?.balance,
            additionalRateLimits: Self.additionalLimits(fromWham: usage.additionalRateLimits, now: now),
            monthlyLimit: Self.monthlyLimit(from: usage.spendControl?.individualLimit),
            source: .wham,
            email: cachedEmail,
            planType: cachedPlanType,
            accountKey: accountKey,
            provenance: ReadingProvenance(
                plans: usage.planType.map {
                    [PlanReading(source: .codexWeb, readAt: receivedAt ?? now, word: $0)]
                } ?? [],
                reachedSignals: reached == true ? [.provider] : [],
                balance: usage.credits?.recordedBalance,
                savedResets: usage.rateLimitResetCredits?.savedResets)
        )
    }

    // MARK: - Helpers

    /// RPC `individualLimit` → normalized `MonthlyLimit` (Baseline §8.2, REV-38). `nil` when the
    /// field is null/absent (no monthly limit configured) or a required numeric fails to parse —
    /// string parsing is `MonthlyLimit`'s locale-safe failable init, shared with the wham twin.
    static func monthlyLimit(from limit: CodexRateLimits.IndividualLimit?) -> MonthlyLimit? {
        guard let limit else { return nil }
        return MonthlyLimit(
            limitString: limit.limit,
            usedString: limit.used,
            remainingPercent: limit.remainingPercent,
            resetsAtUnixSeconds: limit.resetsAt,
            source: limit.source)
    }

    /// wham `spend_control.individual_limit` → normalized `MonthlyLimit` — same rule as the RPC
    /// twin above; only the transport key set differs (`resetAt` vs `resetsAt`).
    static func monthlyLimit(from limit: CodexWhamUsage.IndividualLimit?) -> MonthlyLimit? {
        guard let limit else { return nil }
        return MonthlyLimit(
            limitString: limit.limit,
            usedString: limit.used,
            remainingPercent: limit.remainingPercent,
            resetsAtUnixSeconds: limit.resetAt,
            source: limit.source)
    }

    /// Folds in `goals_1.sqlite`'s `usage_limited` signal (Baseline §8.5, task Step 12) —
    /// opportunistic secondary over-quota detection alongside the primary RPC/wham windows.
    /// Only ever turns `rateLimitReached` on; a normal/empty `thread_goals` table never clears
    /// a `true` that RPC/wham already reported.
    ///
    /// The goals database is shared by every account that used this Codex home, so for an
    /// identified account a goal counts only when its thread's session file is tagged with that
    /// account. A missing, untagged or unreadable file is skipped. A reading with no identified
    /// account keeps the plain "any row" rule.
    private func applyUsageLimitedSignal(to snapshot: QuotaSnapshot) -> QuotaSnapshot {
        if let account = snapshot.accountKey, !account.isUnidentified {
            let parser = CodexJSONLParser()
            let limited = metadataReader.usageLimitedRolloutPaths().contains {
                parser.sessionOwner(ofFileAtPath: $0) == account
            }
            guard limited else { return snapshot }
        } else {
            guard metadataReader.hasUsageLimitedGoal() else { return snapshot }
        }
        return QuotaSnapshot(
            tool: snapshot.tool,
            primaryUsedPct: snapshot.primaryUsedPct,
            primaryResetsAt: snapshot.primaryResetsAt,
            primaryWindowSeconds: snapshot.primaryWindowSeconds,
            secondaryUsedPct: snapshot.secondaryUsedPct,
            secondaryResetsAt: snapshot.secondaryResetsAt,
            secondaryWindowSeconds: snapshot.secondaryWindowSeconds,
            rateLimitReached: true,
            extraUsage: snapshot.extraUsage,
            rateLimitLimit: snapshot.rateLimitLimit,
            rateLimitRemaining: snapshot.rateLimitRemaining,
            rateLimitReset: snapshot.rateLimitReset,
            spendControlReached: snapshot.spendControlReached,
            rateLimitResetCreditsCount: snapshot.rateLimitResetCreditsCount,
            creditsBalance: snapshot.creditsBalance,
            additionalRateLimits: snapshot.additionalRateLimits,
            monthlyLimit: snapshot.monthlyLimit,
            source: snapshot.source,
            email: snapshot.email,
            planType: snapshot.planType,
            accountKey: snapshot.accountKey,
            provenance: ReadingProvenance(
                plans: snapshot.provenance.plans,
                reachedSignals: snapshot.provenance.reachedSignals.union([.goalDatabase]),
                balance: snapshot.provenance.balance,
                savedResets: snapshot.provenance.savedResets,
                monthlyUnitsSent: snapshot.provenance.monthlyUnitsSent)
        )
    }

    /// Updates the cached identity, keeping a previously-resolved value when a later poll omits it.
    private func mergeIdentity(email: String?, planType: String?) {
        if let email { cachedEmail = email }
        if let planType { cachedPlanType = planType }
    }

    private static func date(_ unixSeconds: Int?) -> Date? {
        unixSeconds.map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }

    // MARK: - Unanchored windows (REV-57 §4)

    /// **An unanchored window is not a window.**
    ///
    /// While `used_percent == 0` the Codex backend answers a hypothetical rather than saying "no
    /// window is open": it returns `reset_at = request_time + limit_window_seconds`, recomputed on
    /// **every** request (spike F4/R19/R20). The reported deadline therefore slides forward with
    /// wall-clock, advancing by exactly one poll gap per poll — and every guard that asks "did the
    /// reset move?" is comparing the advance against the poll cadence itself, which it cannot win
    /// (REV-57 §3: 89 reset notifications in 90 minutes, one per poll, plus a matching run of
    /// fabricated `discontinuity_events` rows).
    ///
    /// **Three clauses, all required** *(third added REV-64 §4 / STEP_102)*.
    ///
    /// `used_percent == 0` was documented here as the clause that keeps a real window "that happens
    /// to sit one window-width out — possible for a single poll right after a genuine reset" from
    /// being read as one that never started. **It cannot do that job, and the claim is withdrawn.**
    /// A window is anchored by its *first turn*, whose usage has not registered yet, so 0% is the
    /// **normal** condition at a genuine start, not the exception. The two clauses do not vote
    /// independently — they fire together, exactly when they must not. Captured 2026-08-13
    /// 10:34:47, twenty seconds after a real window opened: the true anchor sat 604,780s out,
    /// inside the 60s band, and was discarded. It stays as a **conservative guard** (it costs
    /// nothing and the provider does tie the behaviour to 0%), no longer as the disambiguator.
    ///
    /// The clause that *does* distinguish them keys on the placeholder's real defining property:
    /// not its **value** but its **invariance**. The backend recomputes `reset_at = request_time +
    /// width` on every request, so `reset − now` is **constant across polls**; a real anchor is
    /// fixed in absolute time, so its `reset − now` **shrinks by the elapsed time**. Measured on
    /// the captured sequence: 0s drift between two placeholder polls, 20s at the real start, 62s
    /// across a 62s gap once anchored, and 0s across an 89-minute sleep.
    ///
    /// **Strictly narrowing, which is the safety argument.** A third *required* clause can only
    /// make the rule fire **less** often, so REV-57's 87-notification storm cannot return — bounded
    /// in the safe direction by construction, not by tuning. It is also **gap-independent**:
    /// invariance holds across a 90-minute sleep exactly as across a 60s poll, so nothing here is
    /// expressed as a fraction of the cadence (what defeated all four of REV-57's original guards).
    /// And it does not reopen §13.4's ruling that "no threshold expressed in seconds can
    /// distinguish a sliding anchor from the cadence" — that ruling is about a threshold on the
    /// anchor's *value*; this compares two consecutive observations of the same quantity.
    ///
    /// **The cost, stated rather than glossed:** the rule is no longer a pure static function of
    /// `now`. REV-57 chose statelessness deliberately; STEP_102 spends it, because invariance is
    /// the only signal keyed on what the provider actually does rather than on a coincidence of
    /// arithmetic. `previous` is the caller's retained raw pair; **nil (the first poll of a
    /// process) falls back to the two-clause rule** — bounded at one poll, and REV-64 §11 rules
    /// against persisting the pair across relaunches to close it.
    ///
    /// Claude does not use this rule: its adapter produces the unanchored shape directly from a
    /// present `five_hour` with `resets_at: null` (REV-80 / D-101 — before that it set no width
    /// at all, and the guard exited on the first line). The sliding-anchor rule stays Codex-only
    /// by construction, not by a tool check —
    /// keying on `plan_type` is what D-34 rejected, and the grain varies by plan anyway (five
    /// hours on Plus/Pro/Business, 30 days on Free/Go — spike S2/S4).
    ///
    /// The instant-reply form. The adapter's polls go through `classifyWindow`, which also allows
    /// for the time a reply took.
    static func isUnanchoredWindow(
        usedPct: Double?, resetsAt: Date?, windowSeconds: Int?, now: Date,
        previous: RawAnchor? = nil
    ) -> Bool {
        guard isUnanchoredCandidate(usedPct: usedPct, resetsAt: resetsAt,
                                    windowSeconds: windowSeconds, now: now),
              let resetsAt else { return false }
        guard let previous else { return true }
        let drift = previous.resetsAt.timeIntervalSince(previous.askedAt)
            - resetsAt.timeIntervalSince(now)
        return abs(drift) <= anchorDriftTolerance
    }

    /// REV-57's original two clauses, on their own: 0% used, and a deadline sitting one window
    /// width out within the jitter tolerance. Two jobs, which is why it is named rather than
    /// inlined — it decides whether the rule *may* engage at all, **and** whether this reading is
    /// a usable predecessor for the next poll's drift comparison.
    ///
    /// **Only a placeholder-shaped reading is a usable predecessor** *(STEP_102, found in test —
    /// REV-64 §4 does not say this and its worked table does not cover the case)*. Drift answers
    /// "is the provider recomputing this deadline, or is it standing still?", and that question is
    /// only meaningful when the previous reading was a candidate for the same answer. Feed it a
    /// **live anchored** window instead and the arithmetic is nonsense: at the 2026-08-13
    /// withdrawal the predecessor was a real 3%-used anchor 583,313 s out and the successor a fresh
    /// placeholder 604,800 s out, giving 21,487 s of "drift" — so the withdrawal poll would read as
    /// a **real anchor**, `StateEngine`'s advance clause would fire against the dead one, and the
    /// step would fabricate the very `window_reset` row it exists to delete. Falling back to the
    /// two-clause rule there restores the pre-STEP_102 verdict, which was already correct for this
    /// shape, and hands the demolition branch the unanchored snapshot it keys on.
    static func isUnanchoredCandidate(
        usedPct: Double?, resetsAt: Date?, windowSeconds: Int?, now: Date
    ) -> Bool {
        guard let windowSeconds, let resetsAt, usedPct == 0 else { return false }
        let overshoot = resetsAt.timeIntervalSince(now) - TimeInterval(windowSeconds)
        return abs(overshoot) <= QuotaSnapshot.resetJitterTolerance
    }

    /// How far `reset − now` may move between two polls and still read as the provider recomputing
    /// its placeholder rather than a real anchor standing still (REV-64 §4). Observed placeholder
    /// drift is **exactly 0s** on every captured poll, against the ±1s endpoint wobble REV-57
    /// documents — the margin is not delicate.
    ///
    /// Unlike the 60s jitter band this constant is **not load-bearing**: widening it degrades
    /// toward the pre-STEP_102 behaviour (a `not started` flash of up to one poll at a genuine
    /// window start), never toward the notification storm.
    static let anchorDriftTolerance: TimeInterval = 5

    /// Classifies one window against its own predecessor **and** retains this poll's raw pair for
    /// the next poll, in one step, so the verdict and the evidence it leaves can never come from
    /// different slots or transports. The pair is recorded straight off the payload, *before*
    /// `QuotaSnapshot` is built with the anchor nulled, and only after a placeholder-shaped
    /// reading. Anything else — a live window, or a payload carrying no anchor at all (a provider
    /// null-window) — clears the pair: a stale pair from before the gap would compare two
    /// unrelated windows. A poll that fails before normalization leaves the pair as it was (one
    /// rejected after it does not: see codex-account.md, Known gaps).
    ///
    /// **When the provider computed its reset is unknown**: some instant between `requestedAt`
    /// (the request sent; `nil` = `now`) and `now` (the reply read), on a clock that may be off by
    /// up to the 60 s band. So the reading is placeholder-shaped when `reset − width` falls in
    /// `[sent − 60 s, received + 60 s]` (`isPlaceholderShaped`; with an instant reply this is the
    /// two-clause test exactly). That one result decides both the verdict and whether the pair is
    /// kept. The drift then compares `reset − sent` across the two polls, allowing the longer
    /// reply time of the two; a pair recorded under another width is no predecessor (the first
    /// observation of this width).
    static func classifyWindow(usedPct: Double?, resetsAt: Date?, windowSeconds: Int?,
                               now: Date, requestedAt: Date? = nil,
                               slot: inout AnchorSlot?) -> Bool {
        let sent = min(requestedAt ?? now, now)
        let replyDelay = now.timeIntervalSince(sent)
        guard let resetsAt, let windowSeconds,
              isPlaceholderShaped(usedPct: usedPct, resetsAt: resetsAt,
                                  windowSeconds: windowSeconds, sent: sent, received: now)
        else {
            slot = nil
            return false
        }
        let previous = slot.flatMap { $0.windowSeconds == windowSeconds ? $0 : nil }
        slot = AnchorSlot(askedAt: sent, resetsAt: resetsAt, windowSeconds: windowSeconds,
                          replyDelay: replyDelay)
        guard let previous else { return true }
        let drift = previous.resetsAt.timeIntervalSince(previous.askedAt)
            - resetsAt.timeIntervalSince(sent)
        return abs(drift) <= anchorDriftTolerance + max(replyDelay, previous.replyDelay)
    }

    /// 0 % used, and `reset − width` (the instant the provider would have computed a placeholder
    /// at) somewhere between the request sent and the reply read, give or take the 60 s band.
    static func isPlaceholderShaped(usedPct: Double?, resetsAt: Date, windowSeconds: Int,
                                    sent: Date, received: Date) -> Bool {
        guard usedPct == 0 else { return false }
        let generated = resetsAt.addingTimeInterval(-TimeInterval(windowSeconds))
        let band = QuotaSnapshot.resetJitterTolerance
        return generated >= sent.addingTimeInterval(-band)
            && generated <= received.addingTimeInterval(band)
    }

    /// Logs the unanchored window on **transition only** — this state persists for as long as the
    /// user leaves the quota untouched (days, on a 30-day grain), and a per-poll line would be the
    /// log-noise twin of the notification storm this rule exists to stop.
    private func noteUnanchored(_ unanchored: Bool, source: String, windowSeconds: Int?) {
        guard unanchored != wasUnanchored else { return }
        wasUnanchored = unanchored
        if unanchored {
            Logger.info("Codex window not started — reset anchor dropped",
                        component: .codexAccountAdapter,
                        metadata: ["source": source,
                                   "window_seconds": windowSeconds.map(String.init) ?? "—"])
        } else {
            Logger.info("Codex window anchored", component: .codexAccountAdapter,
                        metadata: ["source": source])
        }
    }

    private static func health(for error: AccountAdapterError) -> AdapterHealth {
        switch error {
        case .reauthRequired: return .reauthRequired
        case .setupRequired: return .setupRequired
        case .rateLimited(let retryAfter, _): return .rateLimited(retryAfter: retryAfter)
        // `.credentialUnreadable` is deliberately **not** `.setupRequired` (STEP_117 / REV-71
        // §3.2): we could not read `auth.json`, which says nothing about whether the user is
        // signed in. `.unknown` is the existing "detected, currently failing" health and forks no
        // display state, so the popover takes the idle path rather than the first-run welcome.
        case .credentialUnreadable: return .unknown
        // Codex never throws `.credentialExpired` (its auth posture differs — the expiry gate is
        // Claude-only, §8.0.1/STEP_48); mapped for exhaustiveness only.
        case .credentialExpired, .httpStatus, .decoding: return .unknown
        // The tool answered; the reading has no proven owner. A failed poll like any other: the
        // retained numbers stay, labelled as their own account's last reading.
        case .ownerNotEstablished: return .unknown
        }
    }

    private func logPoll(_ source: String, _ snapshot: QuotaSnapshot) {
        Logger.info("Codex poll complete", component: .codexAccountAdapter,
                    metadata: [
                        "source": source,
                        "window": snapshot.isNullWindow ? "null" : "tracked",
                        "primary": snapshot.primaryUsedPct.map { "\(Int($0))%" } ?? "—",
                        "reached": snapshot.rateLimitReached.map { "\($0)" } ?? "n/a",
                        "spend_control": snapshot.spendControlReached.map { "\($0)" } ?? "n/a",
                        "monthly": snapshot.monthlyLimit == nil ? "missing" : "present",
                        // STEP_176 — one token per model allowance, both windows:
                        // `GPT-5.3-Codex-Spark:0%/0%` (primary/secondary; `—` = not reported).
                        "scoped": snapshot.additionalRateLimits.isEmpty ? "none"
                            : snapshot.additionalRateLimits.map { limit in
                                let name = limit.name ?? limit.id ?? "?"
                                let p = limit.usedPercent.map { "\(Int($0))%" } ?? "—"
                                let s = limit.secondary.map { $0.usedPercent.map { "\(Int($0))%" } ?? "—" }
                                return s.map { "\(name):\(p)/\($0)" } ?? "\(name):\(p)"
                            }.joined(separator: ","),
                        "plan": cachedPlanType ?? "unknown",
                        "email": cachedEmail == nil ? "none" : "<redacted>",
                    ])
    }
}

/// The weekly history request as the poll coordinator sees it (docs/spec/usage-breakdown.md,
/// "Codex's weekly history"). The adapter holds the binding; the coordinator never sees the
/// token, the workspace or the fingerprint, only a serial that names the binding.
public protocol CodexHistoryReading: Sendable {
    /// The serial of the binding held for `account`'s last accepted reading; `nil` when none.
    func historyBindingSerial(for account: AccountKey) async -> Int?
    /// One request built from the binding named `serial`; discarded when that binding is gone.
    func fetchWeeklyHistory(serial: Int) async -> CodexHistoryFetch
    /// How many times this process has seen the sign-in file change.
    func signInChanges() async -> Int
    /// The binding held for `account`'s last accepted reading, with the change count taken with
    /// that reading; `nil` when none.
    func historyBindingProof(for account: AccountKey) async -> CodexHistoryProof?
    /// Whether the sign-in file is, right now, a regular file in a Codex home that is not a link.
    func historySignInIsPlain() async -> Bool
    /// The same check as a closure the store runs inside the reservation transaction.
    func historySignInCheck() async -> @Sendable () -> Bool
}

extension CodexAccountAdapter: CodexHistoryReading {
    public func historyBindingSerial(for account: AccountKey) -> Int? {
        guard let historyBinding, historyBinding.account == account else { return nil }
        return historyBinding.serial
    }

    public func fetchWeeklyHistory(serial: Int) async -> CodexHistoryFetch {
        guard let binding = historyBinding, binding.serial == serial else {
            return CodexHistoryFetch(outcome: .discarded(reason: "binding_changed"),
                                     stillValid: { false })
        }
        return await wham.fetchPlanLimitHistory(binding: binding)
    }

    public func signInChanges() -> Int { signInChangeCount }

    public func historyBindingProof(for account: AccountKey) -> CodexHistoryProof? {
        guard let historyBinding, historyBinding.account == account else { return nil }
        return CodexHistoryProof(serial: historyBinding.serial,
                                 signInChanges: historyBinding.signInChanges)
    }

    public func historySignInIsPlain() -> Bool { auth.identityNow() != nil }

    public func historySignInCheck() -> @Sendable () -> Bool {
        let auth = self.auth
        return { auth.identityNow() != nil }
    }
}
