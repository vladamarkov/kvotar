import Foundation
import os
import KvotarCore
import ClaudeAdapter
import CodexAdapter
import KvotarUI

/// Live poll driver — the Baseline §9 "PollEngine" role (logs under the `PollEngine`
/// component). Runs each account adapter on its own loop, feeds `ForecastEngine` +
/// `StateEngine`, and pushes the result onto `AppViewModel`. Tools poll independently so one
/// populates while the other is still starting (Baseline §13.3).
///
/// STEP_25 owns the §9 behavior here: per-tool `PollBackoffPolicy` (consecutive-429 ladder,
/// persisted/decaying base per R31-1, ±5s jitter), `poll_health_events` persistence, the
/// §9.3 staleness path (failed polls re-evaluate cached state so the 10-min TTL and crossed-
/// reset invalidation fire), and `RetentionScheduler` startup after the first poll (§17.2).
/// Adapters are injected by `AppDelegate` (the composition root) — engine code never
/// constructs concrete adapter types.
@MainActor
final class PollCoordinator {
    private let viewModel: AppViewModel
    private let store: SQLiteStore?
    private let forecast: ForecastEngine
    private let offMachine: OffMachineEstimator
    /// Monthly-cycle attribution split for the period-quota layout (REV-47 — STEP_65; Codex
    /// admitted in REV-48 — STEP_67). Unit-agnostic by construction: dollars on Claude
    /// Enterprise, credits on Codex Enterprise, keyed per tool inside the estimator.
    private let monthlyAttribution: MonthlyAttributionEstimator
    private let stateEngine: StateEngine
    private let notificationEngine: NotificationEngine
    private var claudeOperationBusy = false
    private var claudeOperationWaiters: [CheckedContinuation<Void, Never>] = []
    private let claude: any AccountAdapter
    private let codex: any AccountAdapter
    /// Held concretely (not just inside `codex`) so its `app-server` subprocess can be reaped on
    /// quit — `CodexAccountAdapter` exposes no shutdown seam through the `AccountAdapter` protocol.
    private let codexRPC: CodexRPCClient
    /// Codex's weekly history request (docs/spec/usage-breakdown.md, "Codex's weekly history"):
    /// the Codex adapter itself when it can make it.
    private let codexHistory: (any CodexHistoryReading)?
    /// Local JSONL adapters — held as their concrete types so their `deltaSignals` streams can
    /// be consumed (the §13.1 Trigger 2 wiring, STEP_26) and their `backfillEvents` sweeps driven
    /// (STEP_95 — deliberately not on the `LocalAdapter` protocol, so mocks and engines are
    /// untouched); also injected into `AttributionEngine` as protocols.
    private let claudeLocal: ClaudeLocalAdapter
    private let codexLocal: CodexLocalAdapter
    /// The Claude desktop app's file of past limit readings, reached through the Claude adapter;
    /// nil when the adapter has none (tests give a fake).
    private let pastLimitSource: (any PastLimitSource)?
    /// Whether this launch has tried the Claude import: it is tried at most once per launch.
    private var claudePastLimitsTried = false
    /// The Claude import in flight, for tests to wait on.
    private var claudePastLimitTask: Task<Void, Never>?
    /// Given each Codex past-limit sweep's summary, for tests that count the files it opened and
    /// skipped. Nil outside such a test, so the list of opened files is not kept.
    var onCodexPastLimitSweepForTesting: ((JSONLBackfillReader.Summary) -> Void)?
    /// Set when Kvotar quits, before the quit event is queued for the store: an import that is
    /// waiting for the store, or inside its write, then commits nothing. Read by the store from
    /// its own thread, so it is a lock-guarded flag, not this actor's state.
    private let pastLimitQuitFlag = CancelFlag()
    /// Run inside the import's write each time it checks for a cancel, before the check, on the
    /// store's thread: lets a test hold the write there.
    var onPastLimitCancelCheckForTesting: (@Sendable () -> Void)?
    /// Derives the popover's local-session / surface / est-value / tok-min data from the local JSONL
    /// streams (Step 22). Nil only when there is no store to persist/query against.
    private let attribution: AttributionEngine?
    /// Runs `runRetentionCleanup` every 30 min (§17.2). Started after the first poll completes.
    private let retention: RetentionScheduler?
    private var retentionStarted = false
    /// Fires once per process, the first time a poll outcome leaves a tool *detected* — anything
    /// but the "no credential and no local activity" classification (`applyUndetected`). The
    /// first-run window's launch gate (STEP_143, `OnboardingGate`) hangs off it: there is no
    /// positive detection signal at launch, and a neither-detected install must never fire this.
    var onFirstToolDetected: (() -> Void)?
    private var firstToolDetectedFired = false
    /// §9.2/§9.3 cadence policy, one ladder per tool (each tool is its own endpoint). Since
    /// REV-39 the base is a constant and the 429 ladder is transient and in-memory, so there is
    /// nothing to seed and nothing to persist — a fresh process correctly starts at 60s.
    private var backoff: [Tool: PollBackoffPolicy] = [.claude: .init(), .codex: .init()]
    /// REV-15 (STEP_27): first-launch persistent-429 grace — after ~10 min of 429s with no
    /// success the tool drops to Idle/fallback while the ladder keeps retrying; self-heals on
    /// the first success.
    private var gracePolicy = FirstPollGracePolicy()
    /// Last successful snapshot per tool — the "cached state" the §9.3 staleness path
    /// re-evaluates while polls fail. Kept through TTL expiry since STEP_32: the popover keeps
    /// rendering it with an "as of" stale marker instead of wiping to the idle card.
    private var lastSnapshot: [Tool: QuotaSnapshot] = [:]
    /// When each tool's last *successful* poll landed — the "as of" time on the stale render.
    private var lastSuccessAt: [Tool: Date] = [:]
    /// The snapshot restored from `poll_snapshots` at launch, in a slot distinct from
    /// `lastSnapshot` so the two provenances stay honest (R33-3): it backs the §9.5 forensic
    /// columns on a pre-success 429 and the staleness path's classification, but never
    /// impersonates a live poll (`hasSucceeded` and §9.4 ceiling context are untouched).
    /// STEP_184 rehydrates recent forecast samples separately from bounded persisted history.
    private var restoredSnapshot: [Tool: QuotaSnapshot] = [:]
    /// `polled_at` of the restored row — the stale render's "as of" before any live success,
    /// and the persisted poll clock the first poll of each tool respects (R33-5).
    private var restoredAt: [Tool: Date] = [:]
    /// The newest stored poll time of a tool whose readings were not restored (no account proven
    /// yet): the persisted poll clock only, for the first poll's delay. Nothing else of that row
    /// is restored.
    private var restoredPollClock: [Tool: Date] = [:]
    /// The last poll an automatic trigger (wake, turn alignment, the session tripwire) measures
    /// its floor against: this process's, else the previous process's, whether its reading was
    /// restored or only its poll time.
    private func lastPollTime(_ tool: Tool) -> Date? {
        lastPollAt[tool] ?? restoredAt[tool] ?? restoredPollClock[tool]
    }
    /// Tools currently showing the stale (past-TTL) render, with the state that render carries —
    /// routes JSONL-delta re-renders through the stale path so a delta can't strip the "as of"
    /// marker, and re-applies when the stale classification changes (a stale-kept block expiring
    /// to idle must re-render, R33-1/R33-7). Cleared on success.
    private var staleShown: [Tool: AppState] = [:]
    /// When each tool last completed a poll attempt — gates `wakeRefresh` against the §9.2 floor.
    private var lastPollAt: [Tool: Date] = [:]
    /// The currently-sleeping inter-poll task per tool, so `wakeRefresh` can end just the *sleep*
    /// early (never an in-flight poll) to force an immediate re-poll on wake-from-sleep.
    private var sleepers: [Tool: Task<Void, Never>] = [:]
    /// Tools whose advertised cooldown is written to `settings` (`poll_cooldown_until.<tool>`,
    /// STEP_168 / REV-88) — persisted on a non-zero `Retry-After`, restored at launch, cleared on
    /// the next success. Tracked so the clear costs nothing on the ordinary poll (the settings
    /// no-op skip needs a row to exist; writing nil every success would still cost a read).
    private var cooldownPersisted: Set<Tool> = []
    /// While a hold is pending the sleeper wakes this often to ask the adapter whether the
    /// credential rotated — a read-only Keychain read, the one sanctioned early probe (§9.3).
    private static let credentialProbeSlice: TimeInterval = 120

    private static func cooldownKey(_ tool: Tool) -> String { "poll_cooldown_until.\(tool.rawValue)" }
    /// §9.2 JSONL tripwire (STEP_38): the first local delta after an idle stretch cancels the
    /// tool's sleeper — same mechanism and floor as `wakeRefresh`, per-tool.
    private var tripwire: [Tool: JSONLTripwirePolicy] = [.claude: .init(), .codex: .init()]
    /// §9.2 reset-boundary one-shot (STEP_38): replaces the post-success sleep with a single
    /// poll at `max(resets_at+30s, now+5s)` when a known reset lands before the next tick.
    private var boundary: [Tool: ResetBoundaryPolicy] = [.claude: .init(), .codex: .init()]
    /// §9.2 turn-boundary alignment one-shot (REV-53 §4, STEP_77): when local activity stops, one
    /// floor-respecting poll places an interval boundary at the front edge of the pause, so the
    /// STEP_76 recompute gets a whole classifiable interval out of it.
    private var alignment: [Tool: TurnBoundaryPolicy] = [.claude: .init(), .codex: .init()]
    /// The pending trailing-edge quiet timer per tool. Replaced on every local flush (that is what
    /// makes the mechanism trailing-edge) and cancelled by every completed poll, which has already
    /// placed the boundary the timer was going to ask for.
    private var alignmentTimers: [Tool: Task<Void, Never>] = [:]
    /// §9.2 null-after-hiatus expedite (STEP_45): a null 5-hour window on the first poll after a
    /// long gap earns exactly one quick re-check (+45s) instead of a full base interval.
    /// **Claude only** — on Codex a null window is the normal healthy idle shape (§8.3), so the
    /// expedite would fire after every wake and learn nothing. One instance, not a per-tool
    /// dictionary, for the same reason.
    private var nullExpedite = NullWindowExpeditePolicy()
    /// §9.3 startup network-retry ladder (STEP_38): bounded 15s→45s→120s→300s retries for
    /// network-shaped failures until the first success. Never sees a 429.
    private var startupRetry: [Tool: StartupRetryPolicy] = [.claude: .init(), .codex: .init()]
    /// §17.1 forecast_log sampling clock + row builder (STEP_51). In-memory only — a duplicate
    /// first row after relaunch is harmless data.
    private var forecastLog = ForecastLogRecorder(
        appVersion: ForecastLogRecorder.currentAppVersion())
    /// §11.5's learned tables per tool (STEP_190), and the window anchor each was built under.
    /// Held in memory and recomputed — never persisted, because a stored `p = 0.88` is the kind of
    /// derived conclusion §17's substrate principle keeps out of the database.
    ///
    /// A tool with no entry reads `ShadowTables.empty`, which resolves to the shipped prior alone.
    /// That is the normal state of a fresh install and, until enough `v24`-era windows have closed,
    /// of this machine too.
    private var shadowTables: [Tool: ShadowTables] = [:]
    /// The window anchor each tool's tables were built under, and which tools have been built at
    /// all — two members because a build during a null window stores *no* anchor, and assigning nil
    /// into a dictionary removes the key rather than recording the absence.
    private var shadowTablesAnchor: [Tool: Date] = [:]
    private var shadowTablesBuilt: Set<Tool> = []
    /// The account each tool is on, as last committed (decision record 0006). Restored at launch
    /// from the store. Absent for a tool before its first proven reading.
    private(set) var liveAccount: [Tool: AccountKey] = [:]
    /// Whether the live account is the tool's first identified account, so its local reads also
    /// take the sessions that name no account. Read from the store where the live account is
    /// learnt (launch, activation); the first account stays the first. Absent while unknown: a
    /// failed read is tried again at the account's next successful poll, and until then the
    /// account reads its own sessions only.
    private var liveIsFirstAccount: [Tool: Bool] = [:]
    /// The tools whose one-time pass over past session files is recorded as complete: only then
    /// does the tool's first account read the sessions with no owner (`AccountKey.localOwner`).
    private var sessionOwnersAssigned: Set<Tool> = []
    /// Tools whose owner pass is running. Until it ends, a first account's sessions with no
    /// owner are not read yet, so its local figures would be partial: none is shown, stored or
    /// notified (`holdsLocalRead`).
    private var ownerPassRunning: Set<Tool> = []
    /// Raised when a tool's owner pass starts and when its hold ends: a local read begun under
    /// another value read the other side of that change and is not published.
    private var localReadEpoch: [Tool: Int] = [:]
    /// Tools whose next monthly rise spans a running owner pass, and stays unattributed.
    private var monthlyPassSpanned: Set<Tool> = []
    /// Called when an owner pass starts holding the live account's local reads (an open History
    /// then leaves its content and waits).
    var onOwnerPassHoldStarted: (() -> Void)?
    /// Tests only: runs after a History report is read, before it is checked and returned.
    var afterHistoryReadForTesting: (() async -> Void)?
    /// Tests only: sees the inputs a poll hands the state engine.
    var onStateInputsForTesting: ((StateInputs) -> Void)?
    /// Tests only: runs after a session limit event's stored-owner lookup, before its write.
    var afterQuota429LookupForTesting: (() async -> Void)?
    /// Tests only: runs once the owner pass counts as running, before it reads any file.
    var whileOwnerPassRunsForTesting: ((Tool) async -> Void)?
    /// Tests only: the launch backfill's watermark read fails, as a database read can.
    var watermarkReadFailsForTesting = false

    /// True while the tool's owner pass runs and the live account is its first identified
    /// account, whose local read the pass will widen. Its local section then shows the loading
    /// state, History waits, and no local input from the partial read is stored or notified.
    func holdsLocalRead(_ tool: Tool) -> Bool {
        ownerPassRunning.contains(tool) && liveAccount[tool] != nil
            && liveIsFirstAccount[tool] == true
    }

    /// True while the tool's owner pass runs and the live account is identified, first or not:
    /// its own sessions may still have no owner, so its local read is partial. The state, the
    /// forecast row, the window split on screen and the notification inputs then take no local
    /// input, so missing local work cannot read as Elsewhere.
    func localReadPartial(_ tool: Tool) -> Bool {
        guard ownerPassRunning.contains(tool), let live = liveAccount[tool] else { return false }
        return !live.isUnidentified
    }
    /// Raised each time a tool's account is activated. Work started for a tool captures it and
    /// drops its result when it has moved. The account key alone would not do: after A → B → A
    /// it matches again.
    private(set) var activation: [Tool: Int] = [:]
    /// Tools whose switch is between raising the generation and the last engine reset.
    private var publishing: Set<Tool> = []
    /// Called on the main actor after an account is first proven or a verified switch, so the
    /// History window drops what it shows and an open one reloads: what it reads and marks
    /// depends on the live account.
    var onAccountActivated: (() -> Void)?
    /// The Plan check's own hooks, on the main actor and never awaited: the live account changed
    /// (called in the step that raises `activation[tool]`, before any suspension), a poll
    /// committed a reading run, a past-readings import finished, and past sessions got owners
    /// (the early look reads which other accounts are known).
    var onPlanCheckAccountChanged: ((Tool, AccountKey?) -> Void)?
    var onPlanCheckRunWritten: ((Tool) -> Void)?
    var onPlanCheckPastReadings: ((Tool) -> Void)?
    var onPlanCheckOwnersChanged: ((Tool) -> Void)?
    /// Called on the main actor after past sessions got their accounts, so an open History
    /// window reloads for the same account; what it shows stays until the load lands.
    var onSessionOwnersAssigned: (() -> Void)?
    /// Called on the main actor after a past-readings import wrote its rows, so an open History
    /// window shows the weeks the Plan check now reads.
    var onPastReadingsImported: ((Tool) -> Void)?
    /// Rows the History page reads were written (a poll, local ingestion, a backfill, owners
    /// assigned). Called on every such write; the window coalesces them.
    var onHistoryRecordsChanged: (() -> Void)?
    /// The clock turned in a way that may start a new local day (midnight, a clock or zone
    /// change, a wake).
    var onHistoryDayMayHaveChanged: (() -> Void)?
    /// The `refreshDailyReport` reasons that follow a committed write.
    static let historyWriteReasons: Set<String> = ["poll", "jsonl", "backfill", "backfill-repairs", "session-owners"]
    /// The `refreshDailyReport` reasons that follow a turn of the clock.
    static let historyDayReasons: Set<String> = ["midnight", "calendar", "wake", "day"]

    /// The switch could not be written, so it did not happen: the previous account stays live
    /// and the poll counts as failed. The next poll tries again.
    private struct AccountSwitchNotCommitted: Error {}
    private var shadowRefreshInFlight: Set<Tool> = []
    private var tasks: [Task<Void, Never>] = []
    /// STEP_177 daily local report (REV-92 / Baseline §15.2 "Availability and updates"): one
    /// in-flight read per tool, coalescing every trigger that lands meanwhile into a single
    /// re-run — a burst of JSONL flushes must not queue a burst of reads.
    private var dailyRefreshInFlight: Set<Tool> = []
    private var dailyRefreshPending: Set<Tool> = []
    /// Reads asked for while a switch was being published: they start once it is done, when the
    /// attribution engine reads the incoming account's sessions.
    private var dailyRefreshAfterPublish: Set<Tool> = []
    /// One read at a time per tool and Usage breakdown period, like today's report.
    private struct PeriodSlot: Hashable {
        let tool: Tool
        let period: LocalReportPeriod
    }
    private var periodRefreshInFlight: Set<PeriodSlot> = []
    private var periodRefreshPending: Set<PeriodSlot> = []
    /// The coordinator's last number for a reading of each tool, raised with every new reading
    /// (a poll, a launch restore); spans resolved for another number are never handed over.
    private var readingSerial: [Tool: Int] = [:]
    /// The reading the view model shows for each tool, as it was handed over: its number,
    /// snapshot, poll time and whether it is the launch restore. A redraw, an expiry and a lookup
    /// retry are bound to it, never to the values a poll still in progress has assigned.
    private struct PublishedReading {
        let serial: Int
        let snapshot: QuotaSnapshot
        let polledAt: Date?
        let restored: Bool
        /// Codex: the adapter held a history binding for this reading (a proven live reading);
        /// never for a restored one. Without it Codex's `Last week` shows no products.
        var historyBound = false
        /// The history number the reading was published under.
        var historyNumber = 0
    }
    private var published: [Tool: PublishedReading] = [:]
    /// A resolution of the reading's spans under way, per tool.
    private var spansRefreshInFlight: Set<Tool> = []
    /// Raised each time a poll of the tool begins its write: a product retry is handed over
    /// only when no poll has written since it began.
    private var pollWrites: [Tool: Int] = [:]
    /// A product retry under way, per tool.
    private var productRetryInFlight: Set<Tool> = []
    /// The number of the last read of the hidden setting, so an older read never lands over a
    /// newer one.
    private var productsSettingRead = 0
    /// The tools with a poll that has begun its write and has neither published nor finished:
    /// a product retry for the reading on screen waits for it, since it brings its own. Polls of
    /// one tool run one at a time.
    private var pollWriteOpen: Set<Tool> = []
    /// The next local-midnight refresh, re-armed after each fire and on wake / calendar change.
    private var midnightRefresh: Task<Void, Never>?

    // The §9.2 floor — "never poll faster than 45 seconds regardless of state" — is
    // `PollBackoffPolicy.minInterval`. It used to be duplicated here as a local literal; one
    // constant, one meaning (STEP_45). `wakeRefresh` applies it, plus the ladder delay while
    // the transient 429 ladder is elevated.

    convenience init(viewModel: AppViewModel,
                     store: SQLiteStore?,
                     presenter: UserNotificationPresenter,
                     claude: any AccountAdapter,
                     codex: any AccountAdapter,
                     codexRPC: CodexRPCClient,
                     diagnostics: DiagnosticsSink? = nil) {
        self.init(viewModel: viewModel, store: store, notificationPresenter: presenter,
                  claude: claude, codex: codex, codexRPC: codexRPC,
                  claudeLocal: ClaudeLocalAdapter(diagnostics: diagnostics),
                  codexLocal: CodexLocalAdapter(diagnostics: diagnostics))
        // User dismissal/open arms the at-risk re-arm path (Baseline §13.2). Weak-captured so the
        // presenter's callback does not retain the engine.
        presenter.onAcknowledge = { [weak notificationEngine] tool, event, account, window in
            Task {
                // A notice names the account and window it fired for; one delivered before that
                // was carried marks nothing.
                switch PollCoordinator.dismissal(window: window) {
                case .namedWindow(let window):
                    await notificationEngine?.markDismissed(tool: tool, eventType: event,
                                                            account: account, windowStart: window)
                case .none:
                    break
                }
            }
        }
    }

    /// Which notification row a dismissed notice marks.
    enum Dismissal: Equatable { case namedWindow(Int), none }

    /// A notice names the window it fired for. One with no window was delivered before that
    /// was carried: whose row it is cannot be told, and marking the live account's current one
    /// could re-arm a notice that was never dismissed, so nothing is marked.
    nonisolated static func dismissal(window: Int?) -> Dismissal {
        window.map(Dismissal.namedWindow) ?? .none
    }

    /// The designated initializer. The app goes through the one above; tests come here with a
    /// recording presenter and local adapters rooted in a temporary folder, so nothing is shown
    /// to the user and no real session file is read.
    init(viewModel: AppViewModel,
         store: SQLiteStore?,
         notificationPresenter presenter: any NotificationPresenter,
         claude: any AccountAdapter,
         codex: any AccountAdapter,
         codexRPC: CodexRPCClient,
         claudeLocal: ClaudeLocalAdapter,
         codexLocal: CodexLocalAdapter,
         pastLimitSource: (any PastLimitSource)? = nil) {
        self.viewModel = viewModel
        self.pastLimitSource = pastLimitSource ?? (claude as? any PastLimitSource)
        self.store = store
        self.forecast = ForecastEngine()
        self.offMachine = OffMachineEstimator(store: store)
        self.monthlyAttribution = MonthlyAttributionEstimator(store: store)
        self.stateEngine = StateEngine(store: store)
        self.notificationEngine = NotificationEngine(store: store, presenter: presenter)
        self.claude = claude
        self.codex = codex
        self.codexRPC = codexRPC
        self.codexHistory = codex as? any CodexHistoryReading
        // §17.1 `parse_anomalies` (STEP_72): the sink is the local adapters' only diagnostics
        // dependency — they hand it undecodable JSONL lines (field **names** only, never values).
        self.claudeLocal = claudeLocal
        self.codexLocal = codexLocal
        self.attribution = store.map {
            AttributionEngine(store: $0, claude: claudeLocal, codex: codexLocal)
        }
        self.retention = store.map { RetentionScheduler(store: $0) }
    }

    /// One poll of `tool`, outside the loop: no sleep, no backoff. Tests only. Returns whether
    /// the poll succeeded.
    @discardableResult
    func pollOnceForTesting(tool: Tool) async -> Bool {
        if case .success = await pollOnce(tool: tool, adapter: tool == .claude ? claude : codex) {
            return true
        }
        return false
    }

    /// One poll of `tool` that fails, followed by the loop's own step for a failed poll. Tests
    /// only. Returns the wait the loop would take, or nil when the poll did not fail that way.
    func pollThenFailureStepForTesting(tool: Tool) async -> TimeInterval? {
        guard case .failed(let networkShaped) = await pollOnce(
            tool: tool, adapter: tool == .claude ? claude : codex) else { return nil }
        return intervalAfterFailure(tool: tool, networkShaped: networkShaped, now: Date())
    }

    /// Tests only: runs inside a switch, after the account has changed in memory and before
    /// every engine holds the new one.
    var duringPublishForTesting: (() async -> Void)?
    /// Tests only: called with the local attribution of every redraw from the cached reading.
    var onCachedRedrawForTesting: ((Tool, LocalAttribution?) -> Void)?
    /// Awaited by a cached redraw (a local delta's, a failed poll's stale one) after its reads,
    /// before it decides whether to draw. Tests only.
    var beforeCachedRedrawForTesting: ((Tool) async -> Void)?
    /// Called each time a re-resolution of a reading's spans finishes. Tests only.
    var spansResolvedForTesting: ((Tool) -> Void)?
    /// Tests only: runs after a product retry has read, before its hand-over is checked.
    var beforeProductRetryDeliveryForTesting: ((Tool) async -> Void)?
    /// Tests only: how many product retries have read.
    var productRetriesForTesting = 0
    /// Tests only: runs when a product retry has started, before its read.
    var beforeProductRetryReadForTesting: ((Tool) async -> Void)?

    // MARK: Codex's weekly history (docs/spec/usage-breakdown.md, "Codex's weekly history")

    /// Codex's history step after a poll: given the poll's due time and a way to hand an
    /// accepted 429's wait to the sleeper running it, returns a later deadline, or nil.
    typealias HistoryStep = @MainActor (Date, @escaping @Sendable (Date) -> Void) async -> Date?

    /// The longest a history request may run, and never past the ordinary poll's due time.
    var historyDeadline: TimeInterval = 10
    /// The positive jitter added to the 120-second wait after a history 429 with a zero or
    /// absent `Retry-After`. Injected in tests.
    var historyJitter: () -> TimeInterval = { .random(in: 0...5) }
    /// Raised only when an accepted history write changed what is saved. A reading remembers the
    /// number it was published under; a product retry never hands over across a change.
    private(set) var historyNumber: [Tool: Int] = [:]
    /// A history request is under way.
    private var historyInFlight: Set<Tool> = []
    /// A history outcome is being written and recorded: from just before the accepting write is
    /// submitted until the number is raised (or not).
    private var historyChanging: Set<Tool> = []
    /// The revocation of the history ticket in hand: Re-check, stop and an account switch revoke
    /// it, so a write still queued changes nothing.
    private var historyRevocation: SQLiteStore.CodexHistoryRevocation?
    /// Per refused account, the adapter's count of sign-in changes when the refusal was seen in
    /// this process (or first noticed after a launch). A higher count, then a proven reading of
    /// that account, lifts the refusal.
    private var historyRefusalBaseline: [AccountKey: Int] = [:]
    /// The wait an accepted history 429 with a zero or absent `Retry-After` set (one with a
    /// value sets the hold instead). Read by the ordinary poll's guard.
    private var historyPollNotBefore: Date?
    /// The accepting write in progress: its deadline and its ticket's revocation. It holds the
    /// ordinary poll only while it can still land.
    private var historyAcceptance: (deadline: Date, revocation: SQLiteStore.CodexHistoryRevocation)?
    /// A Re-check cut the wait short: the next ordinary poll goes through a hold, as before.
    private var recheckBypass: Set<Tool> = []
    /// Successful polls in this launch, per tool: the first is busy.
    private var successfulPolls: [Tool: Int] = [:]
    /// Tests only: runs after the delivery checks, just before the accepting write.
    var beforeHistoryAcceptForTesting: (() async -> Void)?
    /// Tests only: the outcome of every history request that reached its delivery checks.
    var onHistoryOutcomeForTesting: ((CodexHistoryOutcome, Bool) -> Void)?
    /// Awaited by a successful poll right after it cached its snapshot, before its reading is
    /// handed over. Tests only.
    var afterPollCachedForTesting: ((Tool) async -> Void)?
    /// Tests only: called with every daily report a finished read hands to the view model.
    var onDailyReportAppliedForTesting: ((Tool, DailyLocalReportState) -> Void)?
    /// Tests only: called with every period report a finished read hands to the view model.
    var onPeriodReportAppliedForTesting: ((Tool, LocalReportPeriod, LocalPeriodReportState) -> Void)?
    /// Tests only: runs after a period read, before its result is handed over.
    var beforePeriodFinishForTesting: (() async -> Void)?
    /// Tests only: runs after a period read's window was checked again, just before the
    /// hand-over decides on the reading as it is then.
    var beforePeriodPublishForTesting: (() async -> Void)?
    /// Tests only: runs after today's read, before its result is handed over.
    var beforeDailyFinishForTesting: (() async -> Void)?
    /// The time local reads are taken and handed over at; a test moves it across a reset or a
    /// midnight. A read keeps its own observation time (`DailyLocalReport.readAt`); the view is
    /// rendered at the moment of the hand-over.
    var clock: () -> Date = Date.init
    /// Tests only: runs in a table rebuild after the tables are built and before they are
    /// handed over; and when a rebuild has ended.
    var beforeShadowAdoptForTesting: (() async -> Void)?
    var afterShadowRebuildForTesting: (() -> Void)?
    func refreshShadowTablesForTesting(tool: Tool) {
        refreshShadowTables(tool, anchor: nil, reason: "test")
    }
    func isShadowRebuildInFlightForTesting(tool: Tool) -> Bool {
        shadowRefreshInFlight.contains(tool)
    }

    /// The launch restore, outside `start()`. Tests only.
    func restoreForTesting() async { await restorePersistedSnapshots() }

    /// One Codex cycle as the loop runs it, with no wait after: the gate's samples, the poll,
    /// then the history step inside the sleeper slot (so a Re-check cuts it short). Returns when
    /// the next poll would be due, from a fixed `interval` after the poll; `nil` when the poll
    /// failed. `busy` stands for the loop's busy rule. Tests only.
    func codexCycleForTesting(interval: TimeInterval = 120, busy: Bool = false) async -> Date? {
        let sampledAt = Date()
        let heldBefore = backoff[.codex]!.isHeld(now: sampledAt)
        let refusedBefore = backoff[.codex]!.isElevated(now: sampledAt)
        guard case .success = await pollOnce(tool: .codex, adapter: codex) else { return nil }
        _ = backoff[.codex]!.succeeded(jitter: 0, now: Date())
        return await codexHistorySlotForTesting(interval: interval, busy: busy,
                                                heldBefore: heldBefore,
                                                refusedBefore: refusedBefore)
    }

    /// The history step and the wait after it, for the reading already published, with no poll
    /// before it: a history commit that lands while the reading on screen stays. Tests only.
    func codexHistoryStepForTesting(interval: TimeInterval = 120) async -> Date? {
        let now = Date()
        return await codexHistorySlotForTesting(
            interval: interval, busy: false, heldBefore: backoff[.codex]!.isHeld(now: now),
            refusedBefore: backoff[.codex]!.isElevated(now: now))
    }

    private func codexHistorySlotForTesting(interval: TimeInterval, busy: Bool,
                                            heldBefore: Bool, refusedBefore: Bool) async -> Date? {
        let completedAt = Date()
        guard let snapshot = lastSnapshot[.codex], let account = snapshot.accountKey else {
            return completedAt.addingTimeInterval(interval)
        }
        let gate = CodexHistoryGate(identified: !account.isUnidentified, bound: false,
                                    pollSucceeded: true, holdPending: heldBefore,
                                    refusedRecently: refusedBefore, busy: busy,
                                    hasStore: store != nil)
        // The loop's own sleeper, which settles the next poll's time and then returns at once.
        var settled: Date?
        let previousHook = sleeperDeadlineForTesting
        sleeperDeadlineForTesting = { settled = $0; previousHook?($0) }
        skipSleepAfterHistoryForTesting = true
        defer {
            sleeperDeadlineForTesting = previousHook
            skipSleepAfterHistoryForTesting = false
        }
        await sleepRespectingHold(tool: .codex, adapter: codex, total: interval,
                                  from: completedAt) { [weak self] due, publish in
            await self?.runHistoryStep(gate: gate, account: account, snapshot: snapshot,
                                       due: due, publish: publish) ?? nil
        }
        return settled
    }
    /// Runs inside the history step just before the refusal marker is read. Tests only.
    var beforeHistoryRefusalCheckForTesting: (@MainActor () async -> Void)?
    /// Replace the waits after successful polls in the real loop, in order; the last repeats.
    /// Tests only.
    var successIntervalsForTesting: [TimeInterval] = []
    /// Runs the real loop for Codex alone, without the rest of `start()`. Tests only.
    func startCodexLoopForTesting() -> Task<Void, Never> {
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runLoop(tool: .codex, adapter: self.codex)
        }
        tasks.append(task)
        return task
    }
    /// Runs the real loop for Claude alone, beside a Codex loop started on its own. Tests only.
    func startClaudeLoopForTesting() -> Task<Void, Never> {
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runLoop(tool: .claude, adapter: self.claude)
        }
        tasks.append(task)
        return task
    }
    /// What wake, alignment and the tripwire do to the wait: cancel the sleeper alone. Tests only.
    func cancelSleeperForTesting(tool: Tool) { sleepers[tool]?.cancel() }
    /// The published reading's poll time and number. Tests only.
    func publishedPolledAtForTesting(tool: Tool) -> Date? { published[tool]?.polledAt }
    func publishedSerialForTesting(tool: Tool) -> Int? { published[tool]?.serial }
    /// The deadline the inter-poll sleeper settled on after the history step: when the next
    /// ordinary poll starts. Tests only.
    var sleeperDeadlineForTesting: ((Date) -> Void)?
    /// Ends the sleeper right after its deadline is settled, so a test records the next poll's
    /// time without waiting for it. Tests only.
    var skipSleepAfterHistoryForTesting = false
    /// History steps started and not yet finished, their bookkeeping included. Tests only.
    private(set) var historyStepsRunningForTesting = 0
    /// Runs inside the history step just before the attempt is reserved. Tests only.
    var beforeHistoryReserveForTesting: (@MainActor () async -> Void)?

    /// Whether a history ticket's write could still land. Tests only.
    var historyTicketHeldForTesting: Bool { historyRevocation != nil }
    /// Tests only: what the midnight timer does when it fires, without waiting for midnight.
    func midnightForTesting() { midnightFired() }

    /// One local-delta evaluation, as the watcher would deliver it. Tests only.
    func handleLocalDeltaForTesting(_ signal: LocalDeltaSignal) async {
        await handleLocalDelta(signal)
    }

    /// The change between the tool's last two readings as the forecast holds it. Tests only.
    func lastTwoPollDeltaForTesting(tool: Tool) async -> Double? {
        await forecast.utilDeltaLast2Polls(for: tool)
    }

    /// One poll of `tool` that is refused with a 429, followed by the loop's own step for it.
    /// Tests only. Returns the wait, or nil when the poll did not end that way.
    func pollThenRateLimitStepForTesting(tool: Tool) async -> TimeInterval? {
        guard case .rateLimited(let retryAfter, let details) = await pollOnce(
            tool: tool, adapter: tool == .claude ? claude : codex) else { return nil }
        return await rateLimitedStep(tool: tool, retryAfter: retryAfter, details: details,
                                     now: Date())
    }

    /// One poll; when it ends as an expired credential, records it as the loop does. Tests only.
    func pollThenCredentialExpiredStepForTesting(tool: Tool) async -> Bool {
        guard case .credentialExpired(let details) = await pollOnce(
            tool: tool, adapter: tool == .claude ? claude : codex) else { return false }
        await writeCredentialExpiredHealthEvent(tool: tool, details: details)
        return true
    }

    /// Puts a long sleep in the tool's sleeper slot, and says whether a trigger has cut it short.
    /// Tests only.
    func armSleeperForTesting(tool: Tool) {
        sleepers[tool] = Task { try? await Task.sleep(nanoseconds: 3_600_000_000_000) }
    }
    func isSleeperCutForTesting(tool: Tool) -> Bool { sleepers[tool]?.isCancelled ?? false }

    /// The notification engine, for its test hooks. Tests only.
    var notificationEngineForTesting: NotificationEngine { notificationEngine }

    /// Seconds left of the tool's polling hold. Tests only.
    func holdRemainingForTesting(tool: Tool) -> TimeInterval {
        backoff[tool]!.holdRemaining(now: Date())
    }

    func start() {
        // Subscribe the notification engine to the window-reset bus. Path 1 (transitions) no
        // longer rides a bus: every evaluate call site below hands its StateChange to
        // `evaluateCycle` together with the poll signal, so the §16 no-stacking arbitration sees
        // both (STEP_28). Prior-run notification rows need no launch sweep (§13.2 v5.17) —
        // enforcement scopes window_start = current, and rows age out via the cleanup job.
        let engine = notificationEngine
        let resets = stateEngine.windowResets
        tasks.append(Task {
            await engine.start(windowResets: resets)
        })
        // Begin consuming the local JSONL streams so per-tool attribution is ready by first poll,
        // and the delta-signal streams so meaningful JSONL deltas re-evaluate state between polls
        // (§13.1 Trigger 2; the adapters only watch once `attribution.start()` runs).
        if let attribution {
            tasks.append(Task { [weak self] in
                // STEP_77 turn-boundary alignment: every local flush (re)arms this tool's quiet
                // timer. The `deltaSignals` subscription below cannot serve — it carries only
                // *meaningful* deltas (§13.1), and an ordinary turn is not one. Registered before
                // `start()` so the first flush of the launch is already observed.
                await self?.observeLocalWrites(attribution)
                await attribution.start()
                // STEP_95: the sweep must start only after both watchers seeded their
                // end-of-file offsets — everything before those seeds is the sweep's job,
                // everything after is the watchers'; starting earlier would leave a gap
                // between the sweep's read end and the seed point.
                self?.startJSONLBackfill()
            })
            tasks.append(Task { [claudeLocal] in
                for await signal in claudeLocal.deltaSignals { await self.handleLocalDelta(signal) }
            })
            tasks.append(Task { [codexLocal] in
                for await signal in codexLocal.deltaSignals { await self.handleLocalDelta(signal) }
            })
        }
        // Launch restore (STEP_32 §9.3, REV-33): render the last persisted poll per tool —
        // *classified* through the StateEngine (`.restore` trigger), so a still-true hard block
        // opens red with its banner instead of a false-calm idle card (R33-1) — and seed the
        // engine's reset anchor + the §9.5 forensic context (R33-3). `hasSucceeded` stays unset:
        // restored data must not impersonate a live poll. STEP_184 separately rehydrates the
        // bounded forecast buffer from recent same-window samples.
        // The poll loops start only after restore so the first poll can respect the persisted
        // poll clock (R33-5) and never races the restore render.
        // STEP_177: both tools start `loading` so the section never reads "no local activity"
        // before the first read; the midnight timer is armed once per launch and re-arms itself.
        for tool in Tool.allCases { viewModel.applyDailyReport(tool: tool, .loading, now: clock()) }
        armMidnightRefresh()
        let restore = Task { await self.restorePersistedSnapshots() }
        tasks.append(restore)
        tasks.append(Task { [claude] in
            await restore.value
            await self.runLoop(tool: .claude, adapter: claude)
        })
        tasks.append(Task { [codex] in
            await restore.value
            await self.runLoop(tool: .codex, adapter: codex)
        })
    }

    /// When the tool last showed local work. The attribution carries it when there are stored
    /// token rows to attribute; a session that has only written lines so far has none, and its
    /// write is taken from the engine directly so the machine is not read as idle.
    /// While the tool's owner pass runs for its first account the answer is not known: nil.
    private func localActivityAt(_ tool: Tool, _ local: LocalAttribution?) async -> Date? {
        guard !localReadPartial(tool) else { return nil }
        if let at = local?.lastActivityAt { return at }
        return await attribution?.lastLocalSignalAt(for: tool)
    }

    private func restorePersistedSnapshots() async {
        // The hidden setting, before anything restored is drawn.
        viewModel.setProductsEnabled(await Self.readProductsSetting(store), now: clock())
        guard let store else { return }
        for tool in [Tool.claude, .codex]
        where ((try? await store.readSetting(key: SQLiteStore.sessionOwnerPassKey(tool: tool)))
               ?? nil) != nil {
            await noteSessionOwnersAssigned(tool: tool)
        }
        for tool in [Tool.claude, .codex] {
            // The account the tool was last on. Everything restored below is that account's own.
            let account = (try? await store.liveAccountKey(tool: tool)) ?? nil
            if let account {
                // A failed read leaves it unknown: own sessions only until the next poll reads it.
                let lookup = try? await store.isFirstIdentifiedAccount(tool: tool, account: account)
                let firstAccount = lookup ?? false
                liveAccount[tool] = account
                liveIsFirstAccount[tool] = lookup
                await notificationEngine.resetAccount(tool: tool, account: account)
                await offMachine.reset(tool: tool, account: account, firstAccount: firstAccount)
                await monthlyAttribution.resetAccount(tool: tool, account: account)
                await attribution?.setLiveAccount(tool: tool, account: account,
                                                  firstAccount: firstAccount)
                viewModel.setAccount(tool: tool, account: account)
                // A daily report read before the engine knew the account read every session of
                // the tool: the new generation drops one still in flight, and one already shown
                // is taken away, so the launch read below is the first that counts.
                activation[tool, default: 0] += 1
                onPlanCheckAccountChanged?(tool, account)
                if tool == .codex { historyRevocation?.revoke() }
                viewModel.applyDailyReport(tool: tool, .loading, now: clock())
            }
            // Before any account was proven (both tools name their account): the stored readings
            // have no owner, so none of them is restored as live state. No forecast seed, no
            // restored card, no notification from them. The first proven reading starts clean.
            // The cooldown below is the endpoint's, not an account's, and is kept; History
            // still shows the rows.
            let unproven = account == nil
            let seedNow = Date()
            if !unproven, let samples = try? await store.readForecastSeedSamples(
                tool: tool, since: seedNow.addingTimeInterval(-ForecastEngine.seedLookback),
                account: account) {
                await forecast.seed(tool: tool, samples: samples, now: seedNow)
            }
            // An advertised cooldown outlives the process (STEP_168 / REV-88): the tester's
            // 12:37 relaunch on 2026-09-07 polled 54 s into a one-hour lockout and was refused
            // again. Read before the snapshot guard — a tool whose first-ever poll 429'd has a
            // cooldown and no snapshot. A past value is a no-op inside `seedHold`.
            if let raw = (try? await store.readSetting(key: Self.cooldownKey(tool))) ?? nil,
               let epoch = TimeInterval(raw) {
                let until = Date(timeIntervalSince1970: epoch)
                let now = Date()
                if until > now {
                    backoff[tool]!.seedHold(until: until, now: now)
                    cooldownPersisted.insert(tool)
                    Logger.info("Restored advertised cooldown", component: .pollEngine,
                                metadata: ["tool": tool.rawValue,
                                           "remaining": "\(Int(backoff[tool]!.holdRemaining(now: now)))s"])
                } else {
                    cooldownPersisted.insert(tool)   // stale row — cleared on the next success
                }
            }
            if unproven {
                // The poll clock is the endpoint's, not an account's: the first poll still
                // waits for the previous process's last poll, whoever's reading that was.
                restoredPollClock[tool] = (try? await store.readLatestPollTime(tool: tool)) ?? nil
                continue
            }
            guard let (snapshot, polledAt) = try? await store.readLatestPollSnapshot(
                tool: tool, account: account)
            else { continue }
            // Seed engine memory before any display decision (R33-3/R33-5): the forensic
            // fallback and the persisted poll clock hold regardless of what renders.
            restoredSnapshot[tool] = snapshot
            restoredAt[tool] = polledAt
            // A live poll may have landed while the read was in flight — never clobber it.
            guard !viewModel.hasSucceeded(tool) else { continue }
            // REV-44: attribute against the reset-anchored window (§3.3) so the restore render's
            // §2.5a/§2.5b local card matches the live path, not a rolling now−5h. The width comes
            // off the snapshot (REV-60) — never a five-hour assumption.
            let windowStart = snapshot.primaryWindowStart
            let local = await attribution?.attribution(for: tool, windowStart: windowStart)
            let now = Date()
            // Classify the restored snapshot (R33-1). `.restore` never refreshes the §9.3 TTL
            // clock, so the engine classifies it as stale — monotone-safe inputs only: a hard
            // block with a live window keeps its rank, everything else is Idle/fallback. The
            // evaluation also seeds `lastPrimaryResetsAt` (a relaunch across a rollover must
            // still emit `windowReset` on its first poll) and may emit the R33-6 first-eval
            // hard-block change, which the per-window notification cap dedupes across launches.
            let restoredForecast = Forecast(tool: tool, tier: .unknown, runwayMinutes: nil,
                                            burnRatePerMin: nil, isEstimate: false, pollCount: 0)
            let inputs = StateInputs(
                tool: tool, snapshot: snapshot, health: .unknown,
                forecast: restoredForecast,
                trigger: .restore, now: now,
                lastLocalActivityAt: localReadPartial(tool) ? nil : local?.lastActivityAt)
            let evaluation = await stateEngine.evaluate(inputs)
            await logForecast(tool: tool, snapshot: snapshot, forecast: restoredForecast,
                              evaluation: evaluation, now: now)
            let reading = newReading(tool, snapshot: snapshot, polledAt: polledAt, restored: true)
            let readingSpans = await resolveSpans(for: reading)
            guard !viewModel.hasSucceeded(tool) else { continue }
            // The restore render *is* the stale render — register it so JSONL-delta re-renders
            // route through the stale path instead of stripping the "as of" marker (STEP_32).
            staleShown[tool] = evaluation.state
            publish(tool, reading)
            // Drawn at the clock of this hand-over, not the evaluation's.
            viewModel.applyCached(tool: tool, state: evaluation.state, snapshot: snapshot,
                                  asOf: polledAt, localAttribution: local, now: clock(),
                                  readingSpans: readingSpans)
            // A switch whose silent baseline was never recorded (the process ended in between):
            // the stored reading is the arrival reading, so the baseline is taken from it now.
            // A later reading is then compared with what the arrival showed.
            let arrival = snapshot.degradingExpiredWindows(now: now)
            await notificationEngine.recoverBaseline(signal: NotificationSignal(
                tool: tool, state: evaluation.state, utilizationPct: arrival.primaryUsedPct,
                runwayMinutes: nil, resetsAt: arrival.primaryResetsAt,
                primaryWindowSeconds: arrival.primaryWindowSeconds,
                isLowAllowanceShape: arrival.isLowAllowanceShape,
                blockEpisode: evaluation.blockEpisode,
                longLimit: arrival.longLimit(now: now),
                weekly: arrival.weeklyAssessment(now: now), now: now))
            await notificationEngine.evaluateCycle(change: evaluation.change, signal: nil,
                                                   now: now)
            // A restorable snapshot is a detected tool — the gate need not wait out the
            // persisted poll clock on a migrated or relaunched store.
            noteDetectionOutcome(tool)
            Logger.info("Restored last persisted poll", component: .pollEngine,
                        metadata: ["tool": tool.rawValue,
                                   "state": evaluation.state.rawValue,
                                   "age": "\(Int(now.timeIntervalSince(polledAt)))s"])
        }
        // STEP_177: the first daily read of the launch, independent of whether anything was
        // restorable — a tool with no persisted poll still has a local corpus to report.
        refreshDailyReports(reason: "launch")
    }

    /// Fires `onFirstToolDetected` once. Called after a poll outcome or a restore has been
    /// applied: an undetected tool has already been dropped from `detectedTools` by then, so
    /// "still listed" means detected.
    private func noteDetectionOutcome(_ tool: Tool) {
        guard !firstToolDetectedFired, viewModel.detectedTools.contains(tool) else { return }
        firstToolDetectedFired = true
        onFirstToolDetected?()
    }

    func stop() {
        historyRevocation?.revoke()
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        midnightRefresh?.cancel()
        midnightRefresh = nil
        if let attribution { Task { await attribution.stop() } }
        if let retention { Task { await retention.stop() } }
        // Terminate the Codex app-server child so it does not outlive the app (STEP_24). Called from
        // `AppDelegate.applicationWillTerminate` via `stop()`.
        codexRPC.shutdown()
    }

    /// Outcome of one poll — lets `runLoop` pick the next delay via the backoff policy.
    /// `networkShaped` routes a transient network failure into the startup retry ladder
    /// (STEP_38); classified inside `pollOnce`, where the error is in hand.
    private enum PollOutcome {
        case success
        case rateLimited(retryAfter: Int, details: RateLimit429Details?)
        /// Credential-shaped rejection (§9.1 — REV-41, STEP_48): the expiry gate fired
        /// (`details == nil`, no request sent) or a countdown 429 was reclassified (`details`
        /// captured). Routed away from the ladder — never advances the consecutive count, never
        /// mutates or persists the base. `details` feeds the `credential_expired` forensic row.
        case credentialExpired(details: RateLimit429Details?)
        case failed(networkShaped: Bool)
    }

    // The persisted per-tool base interval (`poll_base_interval.<tool>`, R31-1) is **gone**
    // (REV-39 / STEP_45): the base is a constant, so there is nothing left to learn, store, or
    // restore. Migration `v13_drop_persisted_poll_base` deletes any rows a prior build wrote.

    private func runLoop(tool: Tool, adapter: any AccountAdapter) async {
        // R33-5 (§9.2 "the poll clock is durable too"): the first poll respects the previous
        // process's poll time — a relaunch must not poll 4 seconds after an outgoing process
        // that had just 429'd. Costs the user nothing: the restored snapshot (correctly
        // classified, R33-1) is already rendering. Runs through the sleeper slot so a manual
        // re-check or wake-refresh can cut it short exactly like an inter-poll sleep.
        let age = (restoredAt[tool] ?? restoredPollClock[tool]).map { Date().timeIntervalSince($0) }
        let delay = firstPollDelay(tool: tool, age: age)
        if delay > 0 {
            Logger.info("First poll delayed to respect persisted poll clock",
                        component: .pollEngine,
                        metadata: ["tool": tool.rawValue,
                                   "age": "\(Int(age ?? 0))s",
                                   "delay": "\(Int(delay))s"])
            await sleepRespectingHold(tool: tool, adapter: adapter, total: delay)
        }
        while !Task.isCancelled {
            await waitOutHistoryWait(tool: tool, adapter: adapter)
            guard !Task.isCancelled else { return }
            // Captured before the poll: the §9.2 cold-gap anchor for the null-window expedite is
            // the previous *successful* poll (matching STEP_42's `lastFetchAt` semantics — a
            // stretch of failures widens the gap, and the recovery poll counts as cold), and
            // `pollOnce` is about to overwrite it. `restoredAt` covers a launch whose first poll
            // has not landed yet; nil means no success has ever been observed.
            let coldGapAnchor = lastSuccessAt[tool] ?? restoredAt[tool]
            // The history gate's samples, taken before the poll: a success clears a hold, and a
            // poll made through a hold (a Re-check) gets no history.
            let sampledAt = Date()
            let heldBefore = backoff[tool]!.isHeld(now: sampledAt)
            let refusedBefore = backoff[tool]!.isElevated(now: sampledAt)
            let activationBefore = activation[tool]
            let outcome = await pollOnce(tool: tool, adapter: adapter)
            recheckBypass.remove(tool)
            let pollCompletedAt = Date()
            lastPollAt[tool] = pollCompletedAt
            // `pollOnce` has already classified an undetected tool (`applyUndetected`), so
            // "still listed" after it returns means detected — by success or by any failure
            // that is not the setup-required shape.
            noteDetectionOutcome(tool)
            // STEP_77: this poll *is* an interval boundary, so any pending alignment timer is
            // moot; the policy re-arms (at most one alignment poll between two scheduled polls)
            // and re-anchors its per-window cap on the window this poll observed.
            alignmentTimers[tool]?.cancel()
            alignmentTimers[tool] = nil
            alignment[tool]!.pollCompleted(primaryResetsAt: lastSnapshot[tool]?.primaryResetsAt)
            // §17.2: retention starts after the *first* poll (any tool, any outcome) so launch
            // cleanup never races the popover's initial population.
            startRetentionIfNeeded()

            let interval: TimeInterval
            var history: HistoryStep?
            switch outcome {
            case .success:
                successfulPolls[tool, default: 0] += 1
                let step = backoff[tool]!.succeeded(jitter: .random(in: -5...5),
                                                    now: pollCompletedAt)
                if step.recovered {
                    Logger.info("Poll recovered after rate limiting", component: .pollEngine,
                                metadata: ["tool": tool.rawValue])
                }
                if cooldownPersisted.contains(tool) {
                    cooldownPersisted.remove(tool)
                    try? await store?.writeSetting(key: Self.cooldownKey(tool), value: nil)
                }
                startupRetry[tool]!.succeeded()
                // Two state-shaped one-shots may want this sleep (§9.1 — neither is on the 429
                // ladder). The boundary policy is consulted first because it mutates its own
                // once-per-boundary bookkeeping; then the sooner of the two wins, and a boundary
                // poll landing earlier also satisfies the expedite (it re-reads the window).
                //
                // Reset-boundary one-shot (§9.2, STEP_38): if a known reset lands before the
                // next tick, replace this sleep with a single poll just past the boundary —
                // still one timer per endpoint, so no two concurrent polls.
                var oneShots: [TimeInterval] = []
                if let snapshot = lastSnapshot[tool],
                   let oneShot = boundary[tool]!.oneShotDelay(
                       primaryResetsAt: snapshot.primaryResetsAt,
                       weeklyResetsAt: snapshot.secondaryResetsAt,
                       now: pollCompletedAt, plannedDelay: step.delay) {
                    Logger.info("Reset-boundary one-shot scheduled", component: .pollEngine,
                                metadata: ["tool": tool.rawValue,
                                           "delay": "\(Int(oneShot))s"])
                    oneShots.append(oneShot)
                }
                let boundaryReplacedWait = !oneShots.isEmpty
                // Null-after-hiatus expedite (§9.2, STEP_45): a 5-hour window that comes back
                // empty on the first poll after a long gap is usually the provider not having
                // re-materialized it yet — worth one quick look, not a faster cadence. Claude
                // only, and never on the Enterprise monthly layout, where a null 5-hour window
                // is the normal shape (§8.3 — the same exclusion REV-46 made). "Empty" is null
                // *or not-started* (REV-80 / D-101): consumer Claude's overnight shape now
                // carries `0%` and no reset instead of a nil percent.
                if tool == .claude, let snapshot = lastSnapshot[tool], snapshot.monthlyLimit == nil,
                   let expedite = nullExpedite.expediteDelay(
                       primaryWindowIsNull: snapshot.primaryUsedPct == nil
                           || snapshot.primaryWindowIsUnanchored,
                       gapSinceLastSuccess: coldGapAnchor.map {
                           pollCompletedAt.timeIntervalSince($0)
                       },
                       plannedDelay: step.delay) {
                    Logger.info("Null-window expedite scheduled", component: .pollEngine,
                                metadata: ["tool": tool.rawValue,
                                           "delay": "\(Int(expedite))s"])
                    oneShots.append(expedite)
                }
                interval = oneShots.min() ?? step.delay
                if tool == .codex, let snapshot = lastSnapshot[tool],
                   let account = snapshot.accountKey {
                    let gate = CodexHistoryGate(
                        identified: !account.isUnidentified, bound: false, pollSucceeded: true,
                        holdPending: heldBefore, refusedRecently: refusedBefore,
                        busy: successfulPolls[tool] == 1 || activation[tool] != activationBefore
                            || boundaryReplacedWait,
                        hasStore: store != nil)
                    history = { [weak self] due, publish in
                        await self?.runHistoryStep(gate: gate, account: account,
                                                   snapshot: snapshot, due: due,
                                                   publish: publish) ?? nil
                    }
                }
            case .rateLimited(let retryAfter, let details):
                interval = await rateLimitedStep(tool: tool, retryAfter: retryAfter,
                                                 details: details, now: pollCompletedAt)
            case .credentialExpired(let details):
                // Credential-shaped (§9.1/§9.2 rule 6 — REV-41, STEP_48): never touch the 429
                // ladder — an expired token is token-scoped, not the endpoint's response to our
                // cadence. Log the forensic row, then keep ticking at the *current* steady
                // cadence (`failed` never advances a rung) so the next tick re-reads the
                // credential and polls straight through the moment Claude Code refreshes it —
                // zero-network recovery in ~one cadence.
                await writeCredentialExpiredHealthEvent(tool: tool, details: details)
                Logger.info("Poll gated — credential expired", component: .pollEngine,
                            metadata: ["tool": tool.rawValue,
                                       "reclassified": "\(details != nil)",
                                       "base": "\(Int(backoff[tool]!.steadyDelay(now: pollCompletedAt)))s"])
                interval = backoff[tool]!.failed(jitter: .random(in: -5...5),
                                                 now: pollCompletedAt)
            case .failed(let networkShaped):
                interval = intervalAfterFailure(tool: tool, networkShaped: networkShaped,
                                                now: pollCompletedAt)
            }
            var wait = interval
            if case .success = outcome, let testing = successIntervalsForTesting.first {
                wait = testing
                if successIntervalsForTesting.count > 1 { successIntervalsForTesting.removeFirst() }
            }
            await sleepRespectingHold(tool: tool, adapter: adapter, total: wait,
                                      from: pollCompletedAt, before: history)
        }
    }

    /// The ordinary Codex poll's guard, at its own start, whichever path woke the loop: while a
    /// hold is pending (an accepted history 429 with a wait sets one, synchronously), while the
    /// zero-`Retry-After` wait of a history 429 runs, and while a history outcome is being
    /// written (that write refuses to commit after the poll's time, so this ends soon), the
    /// poll waits. A Re-check still goes through a hold, as before; wake, alignment and the
    /// tripwire already respect it.
    private func waitOutHistoryWait(tool: Tool, adapter: any AccountAdapter) async {
        guard tool == .codex else { return }
        while !Task.isCancelled {
            if recheckBypass.remove(tool) != nil {
                historyPollNotBefore = nil
                return
            }
            // A write that can still land holds the poll; one past its deadline or revoked will
            // be refused by the database, so it holds nothing (an accepted 429 already set its
            // wait above).
            if let pending = historyAcceptance, Date() <= pending.deadline,
               !pending.revocation.isRevoked {
                try? await Task.sleep(nanoseconds: 20_000_000)
                continue
            }
            let now = Date()
            var until: Date?
            if backoff[tool]!.isHeld(now: now) { until = backoff[tool]!.holdUntil }
            if let notBefore = historyPollNotBefore, notBefore > now {
                until = max(until ?? notBefore, notBefore)
            }
            guard let until, until > now else {
                historyPollNotBefore = nil
                return
            }
            Logger.debug("Ordinary poll waits for a history refusal's wait",
                         component: .pollEngine,
                         metadata: ["remaining": "\(Int(until.timeIntervalSince(now)))s"])
            await sleepRespectingHold(tool: tool, adapter: adapter,
                                      total: until.timeIntervalSince(now))
        }
    }

    /// The first poll's wait: the previous process's poll clock, extended by a restored
    /// advertised cooldown (STEP_168) to its deadline.
    private func firstPollDelay(tool: Tool, age: TimeInterval?) -> TimeInterval {
        max(PollBackoffPolicy.firstPollDelay(age: age, base: PollBackoffPolicy.defaultBase),
            backoff[tool]!.holdRemaining(now: Date()))
    }

    /// The first poll's wait after the launch restore. Tests only.
    func firstPollDelayForTesting(tool: Tool) -> TimeInterval {
        firstPollDelay(tool: tool, age: (restoredAt[tool] ?? restoredPollClock[tool])
            .map { Date().timeIntervalSince($0) })
    }

    /// The loop's step after a 429, from the usage endpoint or from the Claude profile: the
    /// hold, its health row, and the persisted deadline. Returns the wait.
    private func rateLimitedStep(tool: Tool, retryAfter: Int, details: RateLimit429Details?,
                                 now: Date) async -> TimeInterval {
        // A profile 429 holds for exactly the wait it stated; burst damping is the usage
        // endpoint's.
        let step = backoff[tool]!.rateLimited(retryAfter: retryAfter, now: now,
                                              burstDamping: details?.endpoint != .claudeProfile)
        await writePollHealthEvent(tool: tool, retryAfter: retryAfter, step: step,
                                   details: details)
        Logger.warning("Poll rate-limited", component: .pollEngine,
                       metadata: ["tool": tool.rawValue,
                                  "retry_after": "\(retryAfter)s",
                                  "wait": "\(Int(step.waitSeconds))s",
                                  "consecutive": "\(step.consecutiveCount)",
                                  "base": "\(step.baseIntervalAtTime)s"])
        // A countdown is a deadline the next process must honour too (STEP_168 / REV-88).
        // A zero `Retry-After` sets no hold and writes nothing.
        if let holdUntil = backoff[tool]!.holdUntil {
            cooldownPersisted.insert(tool)
            try? await store?.writeSetting(
                key: Self.cooldownKey(tool),
                value: String(Int(holdUntil.timeIntervalSince1970)))
        }
        return step.waitSeconds
    }

    /// The loop's step after a failed poll: how long to wait before the next one.
    /// Startup network-retry ladder (§9.3, STEP_38): a transient network-shaped failure before
    /// the first success retries on 15s→45s→120s→300s, then clears. 429s never reach this step
    /// (caught as `.rateLimited`) — rate-shaped and network-shaped failures never share a
    /// ladder (§9.1).
    private func intervalAfterFailure(tool: Tool, networkShaped: Bool, now: Date) -> TimeInterval {
        if networkShaped, let rung = startupRetry[tool]!.networkFailureDelay() {
            Logger.info("Startup network retry", component: .pollEngine,
                        metadata: ["tool": tool.rawValue, "delay": "\(Int(rung))s"])
            return rung
        }
        return backoff[tool]!.failed(jitter: .random(in: -5...5), now: now)
    }

    /// The one inter-poll sleep (STEP_168). Tracked in `sleepers` so `wakeRefresh`, the tripwire,
    /// the alignment fire and a manual re-check can cancel just this sleep (the loop then iterates
    /// into an immediate `pollOnce`); cancelling it never touches the outer `runLoop` task or a poll.
    ///
    /// While an advertised cooldown is pending the sleep runs in `credentialProbeSlice` pieces and
    /// asks the adapter between them whether the credential rotated — a read-only Keychain read,
    /// zero network. A rotation drops the hold and returns early (the one sanctioned probe: the
    /// tester's only early recovery in 35 lockouts followed a rotation). Cancellation is checked
    /// after every slice and around the actor hop: a cancelled sleep must return, never spin
    /// through the remaining slices; a wake landing during the adapter call must still win. The
    /// deadline is wall-clock, so a system sleep ends the wait at the deadline rather than
    /// sleeping the leftover — the same thing `wakeRefresh` already forces.
    ///
    /// `before` (Codex's weekly history step) runs first, inside the same cancellable slot, under
    /// the fixed deadline taken from the poll's completion. The deadline ends the step even while
    /// it waits on the store: the step is cancelled (its ticket revoked, so late work changes
    /// nothing) and the wait goes on to the next poll. A step that finishes in time with its own
    /// deadline (an accepted history 429's wait) replaces the fixed one. The step is handed its
    /// own way to pass that deadline to this sleeper early; no other sleeper can take it away.
    private func sleepRespectingHold(tool: Tool, adapter: any AccountAdapter,
                                     total: TimeInterval, from anchor: Date? = nil,
                                     before: HistoryStep? = nil) async {
        let sleeper = Task { [weak self] in
            var deadline = (anchor ?? Date()).addingTimeInterval(max(1, total))
            if let before, !Task.isCancelled,
               let replaced = await Self.runBounded(before, until: deadline) {
                deadline = replaced
            }
            self?.sleeperDeadlineForTesting?(deadline)
            if self?.skipSleepAfterHistoryForTesting == true { return }
            while !Task.isCancelled {
                let remaining = deadline.timeIntervalSinceNow
                guard remaining > 0 else { return }
                guard let self else { return }
                let held = self.backoff[tool]!.isHeld(now: Date())
                let slice = held ? min(remaining, Self.credentialProbeSlice) : remaining
                try? await Task.sleep(nanoseconds: UInt64(slice * 1_000_000_000))
                guard !Task.isCancelled, held else { continue }
                if await adapter.credentialChanged(), !Task.isCancelled {
                    self.backoff[tool]!.clearHold()
                    if self.cooldownPersisted.contains(tool) {
                        self.cooldownPersisted.remove(tool)
                        try? await self.store?.writeSetting(key: Self.cooldownKey(tool), value: nil)
                    }
                    Logger.info("Credential changed during cooldown — probing",
                                component: .pollEngine, metadata: ["tool": tool.rawValue])
                    return
                }
            }
        }
        sleepers[tool] = sleeper
        // Stopping the loop reaches the slot, and the history request inside it.
        await withTaskCancellationHandler {
            await sleeper.value
        } onCancel: {
            sleeper.cancel()
        }
        sleepers[tool] = nil
    }

    /// Runs `step` in its own task and waits for it, for the deadline or for the caller's
    /// cancellation, whichever comes first. Returns the step's own deadline only when it finished
    /// first; otherwise the step is cancelled and left to wind down on its own, so a store wait
    /// inside it never holds the next poll.
    ///
    /// The step is handed a way to give its own deadline early (an accepted history 429's wait,
    /// before its bookkeeping is written): the wait then takes it at once, and the step finishes
    /// on its own.
    private static func runBounded(_ step: @escaping HistoryStep,
                                   until deadline: Date) async -> Date? {
        let gate = FirstResult()
        let publish: @Sendable (Date) -> Void = { gate.resume(.some($0)) }
        let work = Task { @MainActor in await step(deadline, publish) }
        let timer = Task {
            let wait = max(0, deadline.timeIntervalSinceNow)
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            gate.resume(nil)
        }
        defer { timer.cancel() }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Date??, Never>) in
                gate.install(continuation)
                Task { gate.resume(.some(await work.value)) }
            }
        } onCancel: {
            work.cancel()
            gate.resume(nil)
        }
        guard let finished = result else {
            work.cancel()
            return nil
        }
        return finished
    }

    /// The first of several racers to answer; later answers are dropped. An answer that comes
    /// before the continuation is installed is kept and delivered on install.
    private final class FirstResult: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Date??, Never>?
        private var pending: Date???
        private var done = false

        func install(_ continuation: CheckedContinuation<Date??, Never>) {
            let ready = lock.withLock { () -> Date??? in
                if let pending { done = true; return pending }
                self.continuation = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }

        func resume(_ value: Date??) {
            let waiting = lock.withLock { () -> CheckedContinuation<Date??, Never>? in
                guard !done else { return nil }
                guard let continuation else {
                    if pending == nil { pending = .some(value) }
                    return nil
                }
                done = true
                self.continuation = nil
                return continuation
            }
            waiting?.resume(returning: value)
        }
    }

    /// One history step after a successful Codex poll (docs/spec/usage-breakdown.md, "When it is
    /// asked"). Order: the gate, the refusal marker, what is missing, the attempt reserved in the
    /// store (no ticket sends nothing), a cancellation check, the request under one deadline
    /// (the earlier of `due` and `historyDeadline`), the delivery checks, then the accepting
    /// write. Returns a later deadline for the next poll after an accepted 429, else nil.
    /// `publish` hands an accepted 429's wait to the sleeper that runs this step, at once.
    private func runHistoryStep(gate sampled: CodexHistoryGate, account: AccountKey,
                                snapshot: QuotaSnapshot, due: Date,
                                publish: @escaping @Sendable (Date) -> Void) async -> Date? {
        historyStepsRunningForTesting += 1
        defer { historyStepsRunningForTesting -= 1 }
        guard let codexHistory, let store else { return nil }
        var gate = sampled
        let proof = gate.identified ? await codexHistory.historyBindingProof(for: account) : nil
        gate.bound = proof != nil
        if let proof {
            await liftHistoryRefusalIfSignInChanged(account: account,
                                                    provenChanges: proof.signInChanges)
        }
        guard gate.open, let proof else {
            Logger.debug("Codex history not asked", component: .pollEngine,
                         metadata: ["reason": gate.closedReason ?? "—"])
            return nil
        }
        guard await historyMissing(account: account, snapshot: snapshot, store: store) else {
            return nil
        }
        // The plain-file rule again, right before the attempt is spent: a link installed since
        // the reading was proven gets no reservation and no request.
        guard !Task.isCancelled, await codexHistory.historySignInIsPlain() else {
            Logger.debug("Codex history not asked", component: .pollEngine,
                         metadata: ["reason": "sign_in_not_plain"])
            return nil
        }
        await beforeHistoryReserveForTesting?()
        // And once more inside the reservation transaction, before the attempt is written: a
        // link installed while the reservation waited for the writer spends nothing.
        let stillPlain = await codexHistory.historySignInCheck()
        guard !Task.isCancelled,
              let ticket = await store.beginHistoryAttempt(account: account, now: clock(),
                                                           signInStillPlain: stillPlain)
        else { return nil }
        historyRevocation = ticket.revocation
        defer { if historyRevocation === ticket.revocation { historyRevocation = nil } }
        // Cancelling the slot, from any trigger, revokes the ticket, so a reply already delivered
        // and waiting for the store changes nothing.
        return await withTaskCancellationHandler {
            await requestHistory(ticket: ticket, proof: proof, account: account,
                                 due: due, reader: codexHistory, store: store, publish: publish)
        } onCancel: {
            ticket.revocation.revoke()
        }
    }

    /// The request and its accepting write, for a reserved `ticket`.
    private func requestHistory(ticket: SQLiteStore.CodexHistoryTicket, proof: CodexHistoryProof,
                                account: AccountKey, due: Date,
                                reader codexHistory: any CodexHistoryReading,
                                store: SQLiteStore,
                                publish: @escaping @Sendable (Date) -> Void) async -> Date? {
        let serial = proof.serial
        let startedUnder = activation[.codex]
        let remaining = min(due.timeIntervalSinceNow, historyDeadline)
        guard !Task.isCancelled, !ticket.revocation.isRevoked, remaining > 0 else { return nil }

        historyInFlight.insert(.codex)
        let fetch = await Self.fetchHistory(codexHistory, serial: serial, within: remaining)
        historyInFlight.remove(.codex)
        // The store's record takes the coordinator's clock; the poll schedule runs on the wall
        // clock, so a 429's wait starts at the reply's real arrival.
        let answeredAt = clock()
        let arrivedAt = Date()
        let delivered = !Task.isCancelled && !ticket.revocation.isRevoked
            && activation[.codex] == startedUnder && liveAccount[.codex] == account
        let stillBound = delivered
            ? await codexHistory.historyBindingSerial(for: account) == serial : false
        guard delivered, stillBound, !Task.isCancelled else {
            Logger.info("Codex history reply discarded", component: .pollEngine,
                        metadata: ["category": fetch.outcome.logCategory])
            onHistoryOutcomeForTesting?(fetch.outcome, false)
            return nil
        }
        if case .discarded = fetch.outcome {
            onHistoryOutcomeForTesting?(fetch.outcome, false)
            return nil
        }

        historyChanging.insert(.codex)
        historyAcceptance = (due, ticket.revocation)
        await beforeHistoryAcceptForTesting?()
        // An advertised hold is saved by the accepting write itself, so it outlives a quit
        // before the bookkeeping: the same deadline the policy sets below, on a copy, rounded up
        // to the whole second, so a relaunch never ends the hold before this process would.
        var holdSetting: (key: String, value: String)?
        if case .rateLimited(let seconds?) = fetch.outcome, seconds > 0 {
            var trial = backoff[.codex]!
            _ = trial.rateLimited(retryAfter: seconds, now: arrivedAt)
            holdSetting = trial.holdUntil.map {
                (Self.cooldownKey(.codex), String(Int($0.timeIntervalSince1970.rounded(.up))))
            }
        }
        // The poll's time travels into the transaction, which refuses to commit after it.
        let acceptance = try? await store.acceptHistory(
            ticket: ticket, outcome: fetch.outcome, readAt: answeredAt, deadline: due,
            rateLimitedSetting: holdSetting, stillValid: fetch.stillValid)
        if acceptance?.evidenceChanged == true {
            historyNumber[.codex, default: 0] += 1
            // Committed stop evidence, between polls as often as not: the History page reads it.
            onHistoryRecordsChanged?()
        }
        historyChanging.remove(.codex)
        if historyAcceptance?.revocation === ticket.revocation { historyAcceptance = nil }
        let accepted = acceptance?.accepted == true
        onHistoryOutcomeForTesting?(fetch.outcome, accepted)
        Logger.info("Codex history outcome", component: .pollEngine,
                    metadata: ["category": fetch.outcome.logCategory,
                               "accepted": "\(accepted)",
                               "saved": "\(acceptance?.saved ?? 0)",
                               "skipped": "\(acceptance?.skipped ?? 0)"])
        guard accepted else { return nil }
        switch fetch.outcome {
        case .refused:
            historyRefusalBaseline[account] = proof.signInChanges
            return nil
        case .rateLimited(let retryAfter):
            return await historyRateLimited(retryAfter: retryAfter, at: arrivedAt,
                                            publish: publish)
        default:
            return nil
        }
    }

    /// The request, raced against its deadline; the loser is cancelled. A deadline reached is
    /// a timeout, and keeps everything saved.
    private static func fetchHistory(_ reader: any CodexHistoryReading, serial: Int,
                                     within seconds: TimeInterval) async -> CodexHistoryFetch {
        await withTaskGroup(of: CodexHistoryFetch?.self) { group in
            group.addTask { await reader.fetchWeeklyHistory(serial: serial) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? CodexHistoryFetch(outcome: .failed(category: "timeout"),
                                              stillValid: { true })
        }
    }

    /// Whether the account's saved weeks leave something to ask for, from one store read of the
    /// reading's weekly evidence and the same choice of `Last week` the screen makes
    /// (`LocalReportPeriod.codexLastWeek`, `CodexWeekMatch.need`). A failed read, an ambiguous
    /// lookup or choice, a reading with no weekly window, a complete `Last week` and one that
    /// aged out ask for nothing; each logs its own reason. The reading is the one the screen
    /// resolves: a window whose reset has passed (beyond the jitter tolerance) is dropped, so an
    /// expired week asks for nothing and leaves the day's attempt unspent.
    private func historyMissing(account: AccountKey, snapshot rawSnapshot: QuotaSnapshot,
                                store: SQLiteStore) async -> Bool {
        func notAsked(_ reason: String) -> Bool {
            Logger.debug("Codex history not asked", component: .pollEngine,
                         metadata: ["reason": reason])
            return false
        }
        let now = clock()
        let snapshot = rawSnapshot.degradingExpiredWindows(now: now)
        let polledAt = published[.codex]?.polledAt
        guard snapshot.weeklyWindow != nil else { return notAsked("no_weekly_window") }
        guard let evidence = try? await store.weeklyProductEvidence(
            tool: .codex, account: account, reading: snapshot, restored: false,
            polledAt: polledAt) else { return notAsked("evidence_unread") }
        guard evidence.current != .ambiguous else { return notAsked("ambiguous") }
        guard case .chosen(let choice)? = LocalReportPeriod.codexLastWeek(
                  snapshot: snapshot, polledAt: polledAt, evidence: evidence, now: now),
              case .read(let reports, let records) = evidence.codexReports
        else { return notAsked("evidence_unread") }
        let need = CodexWeekMatch.need(choice: choice, reports: reports, records: records,
                                       now: now)
        if let reason = need.logReason { return notAsked(reason) }
        return true
    }

    /// Lifts the account's refusal marker once the adapter has seen the sign-in file change in
    /// this process since the refusal; the caller has just proven the account. A refusal kept
    /// from before this launch counts from the launch (the adapter's count starts at zero and its
    /// first read is not a change), so a change made while Kvotar was closed never lifts it, and
    /// one Kvotar saw while running does.
    ///
    /// `provenChanges` is the change count captured with the reading that proved the account
    /// (`CodexHistoryProof`), never the adapter's count now: a step that waits on the store while
    /// another sign-in is proven must not lift this account's marker on that sign-in's change.
    private func liftHistoryRefusalIfSignInChanged(account: AccountKey,
                                                   provenChanges: Int) async {
        guard let store else { return }
        await beforeHistoryRefusalCheckForTesting?()
        guard let state = try? await store.codexHistoryState(account: account), state.refused
        else { return }
        let baseline = historyRefusalBaseline[account] ?? 0
        guard provenChanges > baseline else { return }
        if (try? await store.clearHistoryRefusal(account: account)) != nil {
            historyRefusalBaseline[account] = nil
            Logger.info("Codex history refusal lifted after a sign-in change",
                        component: .pollEngine)
        }
    }

    /// An accepted history 429. With a wait in `Retry-After`: the shared policy's own hold from
    /// the refusal's time (its deadline already saved by the accepting write) and its health
    /// row. Zero or absent: 120 s plus
    /// the jitter, with the refused-recently floor and no stored hold. Returns the next poll's
    /// earliest time.
    private func historyRateLimited(retryAfter: Int?, at refusedAt: Date,
                                    publish: @Sendable (Date) -> Void) async -> Date {
        let details = RateLimit429Details(statusCode: 429, headers: [:], body: nil,
                                          category: (retryAfter ?? 0) > 0 ? "rate_pressure"
                                              : (retryAfter == nil ? "unknown" : "transient"),
                                          endpoint: .whamPlanLimitHistory)
        if let seconds = retryAfter, seconds > 0 {
            // The hold is set here, synchronously, before any bookkeeping is awaited: the
            // ordinary poll's own guard (`waitOutHistoryWait`) reads it.
            let step = backoff[.codex]!.rateLimited(retryAfter: seconds, now: refusedAt)
            if backoff[.codex]!.holdUntil != nil { cooldownPersisted.insert(.codex) }
            publish(refusedAt.addingTimeInterval(step.waitSeconds))
            await writePollHealthEvent(tool: .codex, retryAfter: seconds, step: step,
                                       details: details)
            return refusedAt.addingTimeInterval(step.waitSeconds)
        }
        let step = backoff[.codex]!.rateLimited(retryAfter: 0, now: refusedAt)
        let notBefore = refusedAt.addingTimeInterval(120 + max(0, min(5, historyJitter())))
        // Published before any bookkeeping is awaited, so the next ordinary poll sees it.
        historyPollNotBefore = notBefore
        publish(notBefore)
        await writePollHealthEvent(tool: .codex, retryAfter: 0, step: step, details: details)
        return notBefore
    }

    /// The STEP_168 hold gate for an *automatic* trigger: while a server-advertised cooldown is
    /// pending, wake, tripwire and alignment do not poll — the tester's log shows 1–7 such probes
    /// per lockout, each refused with the same countdown. Logged at DEBUG so a bundle explains a
    /// silent trigger. The manual re-check deliberately does not pass through here.
    private func heldByCooldown(tool: Tool, trigger: String, now: Date) -> Bool {
        guard backoff[tool]!.isHeld(now: now) else { return false }
        Logger.debug("Poll trigger held — advertised cooldown", component: .pollEngine,
                     metadata: ["tool": tool.rawValue, "trigger": trigger,
                                "remaining": "\(Int(backoff[tool]!.holdRemaining(now: now)))s"])
        return true
    }

    /// Forces an immediate re-poll of each tool whose last poll is older than the §9.2 floor.
    /// Called on wake-from-sleep (AppDelegate) — a suspended `Task.sleep` would otherwise strand
    /// the popover on the pre-sleep snapshot (a mid-sleep window reset reads as stale) until the
    /// next scheduled poll. Cancels only the sleeper, so an in-flight poll is untouched and no two
    /// concurrent polls hit the same endpoint. Never bypasses the floor, so rapid re-wakes cannot
    /// hammer the (throttle-sensitive, REV-14) account endpoints.
    ///
    /// **Wake politeness (§9.2, STEP_45 Change C).** While the transient 429 ladder is elevated
    /// the floor rises to the ladder delay: wake and launch are the most contended moment on a
    /// shared credential, and cutting a 300s ladder wait short to re-hit an endpoint that just
    /// refused us is the eager re-hit STEP_42's wake-stagger was written to avoid. At rung 0 —
    /// the normal case — the floor is the plain 45s minimum, exactly as before.
    func wakeRefresh() {
        let now = Date()
        for tool in [Tool.claude, .codex] {
            if heldByCooldown(tool: tool, trigger: "wake", now: now) { continue }
            let floor = pollFloor(tool: tool, now: now)
            if let last = lastPollTime(tool), now.timeIntervalSince(last) < floor {
                continue
            }
            sleepers[tool]?.cancel()   // ends the sleep early → loop iterates → immediate pollOnce
        }
        Logger.info("Wake-from-sleep refresh", component: .pollEngine)
        // STEP_177: the day may have rolled over during sleep, and the suspended midnight timer
        // cannot be trusted to have fired — re-arm it and read now, floor or no floor: this is a
        // local read, not a poll.
        armMidnightRefresh()
        refreshDailyReports(reason: "wake")
    }

    // MARK: - Daily local report (STEP_177 — REV-92 / Baseline §15.2)

    /// The popover opened (`MenuBarController.onOpen`): read today's report so the section shows
    /// what landed since the last trigger. Local only — never a poll. The same open is the
    /// reader's acknowledgement of any amber reminder (REV-100 §2.2 — STEP_211); the quota window
    /// shares this hook, so a look there counts too.
    func popoverOpened() {
        refreshDailyReports(reason: "open")
        viewModel.acknowledgeReminders()
    }

    /// The system time zone or clock changed: local midnight moved, so the population moved.
    func calendarChanged() {
        armMidnightRefresh()
        refreshDailyReports(reason: "calendar")
    }

    private func refreshDailyReports(reason: String) {
        for tool in Tool.allCases { refreshDailyReport(tool, reason: reason) }
    }

    /// One coalesced read of `tool`'s daily report. Success replaces the view model's report;
    /// a failure keeps the last successful one under `.unavailable(retained:)` so the section
    /// can show dated numbers rather than a fabricated zero (a failed read never renders as
    /// "no local activity observed today"). Runs at `.utility` off the poll loop; the calendar is
    /// read at call time so a zone change is honoured on the very next read.
    func refreshDailyReport(_ tool: Tool, reason: String) {
        noteReadRequest(tool, reason: reason)
        // The History window holds pages read from the same rows: a write tells it they are
        // stale, a turn of the clock that the local day may have changed.
        if Self.historyWriteReasons.contains(reason) { onHistoryRecordsChanged?() }
        if Self.historyDayReasons.contains(reason) { onHistoryDayMayHaveChanged?() }
        // The Usage breakdown period on screen, when it is not today, is read at the same
        // moments as today's report.
        if let shown = viewModel.shownPeriod(tool), shown != .today {
            refreshPeriodReport(tool, shown, reason: reason)
        }
        guard let attribution else {
            // No reader (the store could not be opened): today's figures are unavailable, never
            // a loading line that no read will ever end.
            viewModel.applyDailyReport(tool: tool, .unavailable(retained: nil, failedAt: clock()),
                                       now: clock())
            return
        }
        guard !holdsLocalRead(tool) else {
            viewModel.applyDailyReport(tool: tool, .loading, now: clock())
            return
        }
        // Mid-switch the generation is already the incoming account's while the attribution
        // engine may still read the outgoing one's sessions: the read waits for the publish.
        if publishing.contains(tool) {
            dailyRefreshAfterPublish.insert(tool)
            return
        }
        if dailyRefreshInFlight.contains(tool) {
            dailyRefreshPending.insert(tool)
            return
        }
        dailyRefreshInFlight.insert(tool)
        let startedUnder = activation[tool]
        let epoch = localReadEpoch[tool, default: 0]
        let clock = self.clock
        Task(priority: .utility) { [weak self] in
            let now = clock()
            let calendar = Calendar.current
            // What was asked for, named before the read so a failure can be matched against it.
            let requested = await attribution.periodIdentity(
                for: tool, period: .today,
                start: LocalDayPolicy.population(now: now, calendar: calendar).start)
            let result: Result<DailyLocalReport, Error>
            do {
                result = .success(try await attribution.dailyReport(for: tool, now: now,
                                                                    calendar: calendar))
            } catch {
                result = .failure(error)
            }
            await self?.beforeDailyFinishForTesting?()
            await MainActor.run { self?.finishDailyRefresh(tool: tool, reason: reason,
                                                            result: result, now: now,
                                                            startedUnder: startedUnder,
                                                            epoch: epoch,
                                                            requested: requested) }
        }
    }

    /// `requested` is the identity the read asked for: a failure keeps the earlier report only
    /// when it is that same report (the same account, session filter and local day), so a
    /// failed first read after midnight never shows yesterday's projects or value.
    func finishDailyRefresh(tool: Tool, reason: String,
                                    result: Result<DailyLocalReport, Error>, now: Date,
                                    startedUnder: Int?, epoch: Int? = nil,
                                    requested: LocalReportIdentity? = nil) {
        // A report read while another account was live, or across the start or end of the
        // tool's owner pass, is dropped and read again.
        guard activation[tool] == startedUnder,
              epoch.map({ $0 == localReadEpoch[tool, default: 0] }) ?? true else {
            dailyRefreshInFlight.remove(tool)
            dailyRefreshPending.remove(tool)
            refreshDailyReport(tool, reason: "account")
            return
        }
        // A read of a day that has ended meanwhile (started before midnight, finished after) is
        // neither shown nor allowed to keep yesterday's report: today is read again.
        let handedOverAt = clock()
        if let requested,
           requested.start != LocalDayPolicy.population(now: handedOverAt,
                                                       calendar: .current).start {
            dailyRefreshInFlight.remove(tool)
            dailyRefreshPending.remove(tool)
            refreshDailyReport(tool, reason: "day")
            return
        }
        switch result {
        case .success where holdsLocalRead(tool):
            // Read before the pass began: partial for this account. The pass's end reads again.
            viewModel.applyDailyReport(tool: tool, .loading, now: handedOverAt)
        case .success(let report):
            viewModel.applyDailyReport(tool: tool, .available(report), now: handedOverAt)
            onDailyReportAppliedForTesting?(tool, .available(report))
            let selection = report.periodSelection()
            Logger.info("Daily local report", component: .attributionEngine,
                        metadata: ["tool": tool.rawValue, "reason": reason,
                                   "tokens": "\(report.totalTokens)",
                                   "sessions": "\(report.sessionCount)",
                                   "projects": "\(report.projects.count)",
                                   "shown": "\(selection.rows.count)",
                                   "more": "\(selection.moreCount)",
                                   "value": String(format: "%.2f", report.value)])
        case .failure(let error):
            let retained = requested.flatMap {
                LocalReportRetention.retained(viewModel.dailyReport(for: tool)?.report, for: $0)
            }
            viewModel.applyDailyReport(tool: tool,
                                       .unavailable(retained: retained, failedAt: now),
                                       now: handedOverAt)
            onDailyReportAppliedForTesting?(tool, .unavailable(retained: retained, failedAt: now))
            Logger.warning("Daily local report read failed", component: .attributionEngine,
                           metadata: ["tool": tool.rawValue, "reason": reason,
                                      "retained": retained == nil ? "none" : "kept",
                                      "error": "\(error)"])
        }
        dailyRefreshInFlight.remove(tool)
        if dailyRefreshPending.remove(tool) != nil {
            refreshDailyReport(tool, reason: "coalesced")
        }
    }

    // MARK: - Usage breakdown period reports (docs/spec/usage-breakdown.md, "By project")

    /// A new reading of `tool`, numbered: a poll's (`restored: false`) or the launch restore's,
    /// whose weekly lookup follows the latest poll's link rather than its steadied reset.
    private func newReading(_ tool: Tool, snapshot: QuotaSnapshot, polledAt: Date?,
                            restored: Bool, historyBound: Bool = false) -> PublishedReading {
        readingSerial[tool, default: 0] += 1
        return PublishedReading(serial: readingSerial[tool, default: 0], snapshot: snapshot,
                                polledAt: polledAt, restored: restored,
                                historyBound: historyBound,
                                historyNumber: historyNumber[tool, default: 0])
    }

    /// The spans `reading` resolves its periods to, with that reading's own snapshot, poll time
    /// and restore status, and the store as it is now.
    /// The products of its two weeks are resolved from the same store read as their spans, and
    /// stay with the reading: they are the evidence of that reading.
    private func resolveSpans(for reading: PublishedReading) async -> ReadingSpans {
        let now = clock()
        let resolved = await LocalReportPeriod.resolveReading(
            snapshot: reading.snapshot, polledAt: reading.polledAt, restored: reading.restored,
            store: store, now: now, calendar: .current, codexBound: reading.historyBound)
        return ReadingSpans(reading: reading.serial, spans: resolved.spans,
                            validUntil: reading.snapshot.windowsValidUntil(after: now),
                            products: resolved.products)
    }

    /// The spans of `reading` resolved again **without** reading any split row: a poll that has
    /// written but not yet published can never put its split under this reading. A lookup that
    /// failed or found an ambiguous reset wins over anything held: the week shows projects only,
    /// with no split and no no-split line (`ProductSplit.overridesHeld`). Otherwise a week keeps
    /// the products `held` gave it only while their evidence still fits (the same account, the
    /// same window, recorded or assumed alike); a week whose products need no row takes the new
    /// result; any other week has none until it is resolved again (`retryProductsIfNeeded`).
    ///
    /// Codex's `Last week` is one unit, its span and its products (Decided 32): while the
    /// reading still has its weekly window, the refresh keeps the pair the reading holds when
    /// it is delivered (`keepingCodexLastWeek`), since it reads no saved week.
    private func refreshSpansOnly(for reading: PublishedReading,
                                  held: [LocalReportPeriod: ProductResult]) async -> ReadingSpans {
        let now = clock()
        let resolved = await LocalReportPeriod.resolveReading(
            snapshot: reading.snapshot, polledAt: reading.polledAt, restored: reading.restored,
            store: store, now: now, calendar: .current, includeRows: false,
            codexBound: reading.historyBound)
        var products: [LocalReportPeriod: ProductResult] = [:]
        for period in ProductSplit.weeks {
            if let fresh = resolved.products[period], fresh.split.overridesHeld {
                products[period] = fresh
            } else if let old = held[period], old.evidence == resolved.evidence[period] {
                products[period] = old
            } else if let fresh = resolved.products[period] {
                products[period] = fresh
            }
        }
        return ReadingSpans(reading: reading.serial, spans: resolved.spans,
                            validUntil: reading.snapshot.windowsValidUntil(after: now),
                            products: products)
    }

    /// `refreshed`, a windows-only refresh of Codex's reading on screen, with `Last week` as
    /// that reading holds it now, span and products as one unit (Decided 32), while the
    /// reading still has its weekly window (the refresh's `Last week` is not unknown bounds).
    /// Taken when the refresh is delivered, so a product retry that repaired the pair meanwhile
    /// is kept. With no pair held, a failed lookup with no products, which the next read
    /// request retries. Once the weekly window has expired the refresh's own result stands.
    private func keepingCodexLastWeek(_ refreshed: ReadingSpans) -> ReadingSpans {
        guard let fresh = refreshed.spans[.lastWeek], fresh != .unknownBounds else {
            return refreshed
        }
        let held = viewModel.readingSpans(for: .codex)
        let holds = held?.reading == refreshed.reading
        var spans = refreshed.spans
        var products = refreshed.products
        spans[.lastWeek] = (holds ? held?.spans[.lastWeek] : nil) ?? .lookupFailed
        products[.lastWeek] = holds ? held?.products[.lastWeek] : nil
        return ReadingSpans(reading: refreshed.reading, spans: spans,
                            validUntil: refreshed.validUntil, products: products)
    }

    /// Resolves again the weeks of the reading on screen whose products could not be resolved
    /// (a failed read) or stopped fitting at a refresh, once per read request and never on its
    /// own. Deferred while a newer poll of the tool has begun its write and has neither
    /// published nor finished (that poll brings its own products); handed over only when the
    /// reading and the account are unchanged and no poll of the tool has written since the
    /// retry began. Every other reason causes no read.
    ///
    /// A history outcome being written, or one written since the reading was published, also
    /// stops a retry: the reading keeps what it showed until the next reading publishes.
    func retryProductsIfNeeded(_ tool: Tool) {
        guard let reading = published[tool],
              let held = viewModel.readingSpans(for: tool), held.reading == reading.serial,
              !productRetryInFlight.contains(tool), !historyInFlight.contains(tool),
              !historyChanging.contains(tool),
              historyNumber[tool, default: 0] == reading.historyNumber else { return }
        let weeks = ProductSplit.weeks.filter { ProductSplit.needsRetry(held.products[$0]) }
        guard !weeks.isEmpty, !pollWriteOpen.contains(tool) else { return }
        productRetryInFlight.insert(tool)
        let startedUnder = activation[tool]
        let writesBefore = pollWrites[tool, default: 0]
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.beforeProductRetryReadForTesting?(tool)
            let now = self.clock()
            let resolved = await LocalReportPeriod.resolveReading(
                snapshot: reading.snapshot, polledAt: reading.polledAt,
                restored: reading.restored, store: self.store, now: now, calendar: .current,
                codexBound: reading.historyBound)
            await self.beforeProductRetryDeliveryForTesting?(tool)
            self.productRetryInFlight.remove(tool)
            self.productRetriesForTesting += 1
            guard self.activation[tool] == startedUnder,
                  self.published[tool]?.serial == reading.serial,
                  !self.historyChanging.contains(tool),
                  self.historyNumber[tool, default: 0] == reading.historyNumber,
                  self.pollWrites[tool, default: 0] == writesBefore else { return }
            var products: [LocalReportPeriod: ProductResult] = [:]
            for week in weeks { products[week] = resolved.products[week] }
            // Codex's `Last week` is handed over with its span, as one unit (Decided 32).
            var spans: [LocalReportPeriod: LocalPeriodSpan] = [:]
            if tool == .codex, weeks.contains(.lastWeek),
               let span = resolved.spans[.lastWeek] {
                spans[.lastWeek] = span
            }
            self.viewModel.applyProducts(tool: tool, reading: reading.serial, products,
                                         spans: spans, now: self.clock())
            guard let span = spans[.lastWeek], self.viewModel.shownPeriod(tool) == .lastWeek,
                  span != .lookupFailed else { return }
            if let shown = self.viewModel.periodReport(for: tool, period: .lastWeek),
               shown.span.sameWindow(as: span, period: .lastWeek) { return }
            self.refreshPeriodReport(tool, .lastWeek, reason: "spans")
        }
    }

    /// The read requests that read the hidden setting: a poll of either tool, the popover
    /// opening, a period pick that requests a report (not `Today`), a wake, a calendar change, and the two scheduled reads of a new day (the
    /// midnight timer, and a read that crossed midnight and starts again). Launch reads it on
    /// its own, before any restore draws. Each name is the `reason` its caller sends.
    static let settingReadReasons: Set<String> = ["poll", "open", "period", "wake", "calendar",
                                                  "midnight", "day"]
    /// The external read requests that retry products the reading on screen could not resolve:
    /// the popover opening, a pick, a wake and a calendar change. A poll brings products of its
    /// own, and the app's own triggers (a session file changing, a coalesced read) are not
    /// requests, so a failed read is never retried on its own.
    static let productRetryReasons: Set<String> = ["open", "period", "wake", "calendar"]

    /// One read request of `tool`, for `reason`: the setting is read and products retried as
    /// the two lists above say.
    private func noteReadRequest(_ tool: Tool, reason: String) {
        if Self.settingReadReasons.contains(reason) { refreshProductsSetting() }
        if Self.productRetryReasons.contains(reason) { retryProductsIfNeeded(tool) }
    }

    /// Reads the hidden `usage_breakdown_products_enabled` setting and hands it to the view
    /// model: at launch, after every poll of either tool and at every read request, the popover
    /// opening included, so a change is picked up with no relaunch. A read that fails (or no
    /// store) hides products until the next successful read.
    func refreshProductsSetting() {
        productsSettingRead += 1
        let serial = productsSettingRead
        let store = self.store
        Task { @MainActor [weak self] in
            let enabled = await Self.readProductsSetting(store)
            guard let self, serial == self.productsSettingRead else { return }
            self.viewModel.setProductsEnabled(enabled, now: self.clock())
        }
    }

    private static func readProductsSetting(_ store: SQLiteStore?) async -> Bool {
        guard let store else { return false }
        do {
            return UsageBreakdownSettings.isEnabled(
                try await store.readSetting(key: UsageBreakdownSettings.productsEnabledKey))
        } catch {
            Logger.warning("Usage breakdown setting read failed", component: .pollEngine,
                           metadata: ["error": "\(error)"])
            return false
        }
    }

    /// Hands `reading` over as the one on screen. Called in the same main-actor step as the view
    /// model's `apply` / `applyCached` that draws it.
    private func publish(_ tool: Tool, _ reading: PublishedReading) {
        published[tool] = reading
        endPollWrite(tool)
    }

    /// A poll of `tool` begins its write. Ended by its publish, or when the poll finishes.
    private func beginPollWrite(_ tool: Tool) {
        pollWrites[tool, default: 0] += 1
        pollWriteOpen.insert(tool)
    }

    /// The poll that began a write published or finished.
    private func endPollWrite(_ tool: Tool) {
        pollWriteOpen.remove(tool)
    }

    /// Whether a redraw that captured `reading` (nil: none was on screen) may still draw
    /// `snapshot`: the reading on screen is still that one, and the snapshot is its own. A redraw
    /// of an older reading, or of a snapshot a poll in progress assigned, is dropped; the reading
    /// that replaced it drew itself.
    private func redrawStillBound(_ tool: Tool, captured reading: PublishedReading?,
                                  snapshot: QuotaSnapshot) -> Bool {
        guard published[tool]?.serial == reading?.serial else { return false }
        return reading.map { $0.snapshot == snapshot } ?? true
    }

    /// Resolves the spans of the reading on screen again, for that same reading (`reading` is
    /// its number): its spans expired (a window passed its reset), or a read request found them
    /// unknown or the selected period's lookup failed. The resolution reads the published
    /// reading's own inputs, and is handed over only while that reading is still on screen. The
    /// period on screen is read again only when no report is held for the window its span now
    /// names, and never while its lookup still fails: the next read request retries it.
    func refreshReadingSpans(_ tool: Tool, reading serial: Int?) {
        guard let reading = published[tool], reading.serial == serial,
              !spansRefreshInFlight.contains(tool) else { return }
        spansRefreshInFlight.insert(tool)
        let startedUnder = activation[tool]
        let held = viewModel.readingSpans(for: tool)
        let heldProducts = held?.reading == reading.serial ? held?.products ?? [:] : [:]
        Task { @MainActor [weak self] in
            guard let self else { return }
            var spans = await self.refreshSpansOnly(for: reading, held: heldProducts)
            self.spansRefreshInFlight.remove(tool)
            self.spansResolvedForTesting?(tool)
            guard self.activation[tool] == startedUnder,
                  self.published[tool]?.serial == reading.serial else { return }
            if tool == .codex { spans = self.keepingCodexLastWeek(spans) }
            self.viewModel.applyReadingSpans(tool: tool, spans, now: self.clock())
            guard let shown = self.viewModel.shownPeriod(tool), shown != .today,
                  let after = spans.spans[shown], after != .lookupFailed else { return }
            // A report held for this very window stays; otherwise the period is read for it.
            if let held = self.viewModel.periodReport(for: tool, period: shown),
               held.span.sameWindow(as: after, period: shown) { return }
            self.refreshPeriodReport(tool, shown, reason: "spans")
        }
    }

    /// One coalesced read of `period`'s local report for `tool`, any period but `Today`, whose
    /// own read stays `refreshDailyReport`. It reads the span the reading on screen resolved the
    /// period to (`AppViewModel.currentSpan`); while that is unknown, the spans are resolved
    /// first and the read follows them. A period with no span is handed over as such, and nothing
    /// is queried. Same guards as today's read: the account generation, the owner pass, one read
    /// at a time per tool and period (a request during a read runs once that read is done).
    func refreshPeriodReport(_ tool: Tool, _ period: LocalReportPeriod, reason: String) {
        // A pick is a read request of its own; every other caller came through
        // `refreshDailyReport`, which noted its request already.
        if reason == "period" { noteReadRequest(tool, reason: reason) }
        guard period != .today else { return }
        let slot = PeriodSlot(tool: tool, period: period)
        guard !holdsLocalRead(tool) else {
            // The owner pass is running: anything held is partial for this account.
            let span = viewModel.currentSpan(tool: tool, period: period, now: clock())
            viewModel.applyPeriodReport(tool: tool, period: period,
                                        PeriodReportEntry(state: .read(.loading),
                                                          span: span ?? .unknownBounds),
                                        now: clock())
            return
        }
        // Mid-switch: the read after the publish (today's, which brings this one) decides.
        if publishing.contains(tool) { return }
        if periodRefreshInFlight.contains(slot) {
            periodRefreshPending.insert(slot)
            return
        }
        let now = clock()
        guard let span = viewModel.currentSpan(tool: tool, period: period, now: now),
              span != .lookupFailed else {
            // A read request is the retry of unknown or failed spans.
            refreshReadingSpans(tool, reading: published[tool]?.serial)
            return
        }
        guard let attribution else {
            // No reader (the store could not be opened): a period with a span has unavailable
            // figures, handed over with that span so the title keeps its dates; one with no span
            // says why, as after a read.
            let state: LocalPeriodReportState = span.interval == nil
                ? .noSpan(span) : .read(.unavailable(retained: nil, failedAt: now))
            viewModel.applyPeriodReport(tool: tool, period: period,
                                        PeriodReportEntry(state: state, span: span), now: now)
            onPeriodReportAppliedForTesting?(tool, period, state)
            return
        }
        periodRefreshInFlight.insert(slot)
        let startedUnder = activation[tool]
        let epoch = localReadEpoch[tool, default: 0]
        Task(priority: .utility) { [weak self] in
            var read = span
            var requested: LocalReportIdentity?
            var result: Result<DailyLocalReport, Error>?
            if let interval = period.readInterval(span, now: now) {
                read = .interval(interval)
                requested = await attribution.periodIdentity(for: tool, period: period,
                                                             start: interval.start)
                do {
                    result = .success(try await attribution.periodReport(
                        for: tool, period: period, interval: interval, now: now))
                } catch {
                    result = .failure(error)
                }
            }
            await self?.beforePeriodFinishForTesting?()
            await self?.beforePeriodPublishForTesting?()
            await MainActor.run { [read, requested, result] in
                self?.finishPeriodRefresh(tool: tool, period: period, reason: reason, span: read,
                                          requested: requested, result: result, now: now,
                                          startedUnder: startedUnder, epoch: epoch)
            }
        }
    }

    /// Hands a finished read over, only when the span it was read for names the same window as
    /// the span the reading on screen resolves to at this moment (`LocalPeriodSpan.sameWindow`):
    /// one read for another reading's span is dropped and the period is read again; while the
    /// reading's spans are unknown, they are resolved first.
    func finishPeriodRefresh(tool: Tool, period: LocalReportPeriod, reason: String,
                             span: LocalPeriodSpan,
                             requested: LocalReportIdentity?,
                             result: Result<DailyLocalReport, Error>?, now: Date,
                             startedUnder: Int?, epoch: Int? = nil) {
        let slot = PeriodSlot(tool: tool, period: period)
        periodRefreshInFlight.remove(slot)
        guard activation[tool] == startedUnder,
              epoch.map({ $0 == localReadEpoch[tool, default: 0] }) ?? true else {
            periodRefreshPending.remove(slot)
            refreshPeriodReport(tool, period, reason: "account")
            return
        }
        let handedOverAt = clock()
        guard let current = viewModel.currentSpan(tool: tool, period: period, now: handedOverAt)
        else {
            periodRefreshPending.remove(slot)
            refreshReadingSpans(tool, reading: published[tool]?.serial)
            return
        }
        guard current.sameWindow(as: span, period: period) else {
            periodRefreshPending.remove(slot)
            refreshPeriodReport(tool, period, reason: "window")
            return
        }
        let state: LocalPeriodReportState
        var entrySpan = span
        switch (result, requested) {
        case (.success(let report)?, _):
            // Read before the pass began: partial for this account.
            state = holdsLocalRead(tool) ? .read(.loading) : .read(.available(report))
        case (.failure(let error)?, let requested?):
            // An earlier report is kept only for the population it was read for: its own span
            // must name this window (for a finished week, the same end too), and it keeps that
            // span, so old totals are never dated by a new one.
            let held = viewModel.periodReport(for: tool, period: period)
            let sameSpan = held.map { $0.span.sameWindow(as: span, period: period) } ?? false
            let retained = sameSpan
                ? LocalReportRetention.retained(held?.state.report, for: requested) : nil
            if retained != nil, let held { entrySpan = held.span }
            state = .read(.unavailable(retained: retained, failedAt: now))
            Logger.warning("Period local report read failed", component: .attributionEngine,
                           metadata: ["tool": tool.rawValue, "period": "\(period)",
                                      "reason": reason,
                                      "retained": retained == nil ? "none" : "kept",
                                      "error": "\(error)"])
        default:
            state = .noSpan(span)
        }
        viewModel.applyPeriodReport(tool: tool, period: period,
                                    PeriodReportEntry(state: state, span: entrySpan),
                                    now: handedOverAt)
        onPeriodReportAppliedForTesting?(tool, period, state)
        if periodRefreshPending.remove(slot) != nil {
            refreshPeriodReport(tool, period, reason: "coalesced")
        }
    }

    /// Sleeps until the next local midnight (`LocalDayPolicy`, calendar arithmetic — never
    /// `+ 86 400 s`), then reads both tools and re-arms. Two seconds of slack keep the read on
    /// the new day's side of the boundary.
    private func armMidnightRefresh() {
        midnightRefresh?.cancel()
        let now = Date()
        let boundary = LocalDayPolicy.nextBoundary(after: now, calendar: .current)
        let delay = max(1, boundary.timeIntervalSince(now) + 2)
        midnightRefresh = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.midnightFired()
                self?.armMidnightRefresh()
            }
        }
    }

    /// The midnight timer's read of both tools.
    private func midnightFired() { refreshDailyReports(reason: "midnight") }

    /// The §9.2 floor for an *automatic* expedite: the plain 45s minimum, raised to the ladder
    /// delay while the transient 429 ladder is elevated. Shared by `wakeRefresh` and the STEP_77
    /// turn-boundary fire — one constant, one meaning. The user-initiated expedite (`recheck`)
    /// deliberately bypasses it; see its own doc comment.
    private func pollFloor(tool: Tool, now: Date) -> TimeInterval {
        guard backoff[tool]!.isElevated(now: now) else { return PollBackoffPolicy.minInterval }
        return max(PollBackoffPolicy.minInterval, backoff[tool]!.steadyDelay(now: now))
    }

    /// Forces an immediate re-poll of a single `tool` — the first-run "Re-check" button (STEP_30).
    /// Unlike `wakeRefresh`, it bypasses the 45s floor: this is an explicit user action, not an
    /// automatic wake, so it should always take effect. Cancels only the sleeper (an in-flight
    /// poll is untouched); the loop then iterates straight into `pollOnce`.
    /// The pricing table the running app actually loaded, for the diagnostics bundle (STEP_91).
    /// `nil` before the first load or when the bundled file was unreadable.
    func pricingTableStamp() async -> (version: String, updated: String)? {
        await attribution?.pricingTableStamp() ?? nil
    }

    /// The History window's payload (STEP_109), through the attribution engine so it prices with
    /// the same table the popover does. `nil` when there is no store — the window then says so.
    func historyReport() async -> HistoryReport? {
        await readHistory { [attribution] in await attribution?.historyReport() }
    }

    /// The History page for `period` (docs/spec/history-v2.md, "The page"), ending now: both
    /// tools' facts read for one account each, with one `now` and the current calendar, under the
    /// same owner-pass wait and account checks as `historyReport`. `nil` with no store, or when no
    /// attempt could read one account per tool; the window then keeps what it shows.
    func historyPage(period: HistoryPeriod) async -> HistoryPage? {
        await historyPage(pick: { period })
    }

    /// The History page of the period `pick` returns. `pick` is called once, after the owner-pass
    /// wait and just before the first read, so the window chooses what to read only when the read
    /// can start; a repeat across an account change or a pass reads the same period. Nothing is
    /// read when it returns nil.
    func historyPage(pick: @escaping @MainActor () -> HistoryPeriod?) async -> HistoryPage? {
        var picked: HistoryPeriod??
        return await readHistory { [attribution, clock] () async -> HistoryPage? in
            guard let attribution else { return nil }
            if picked == nil { picked = .some(pick()) }
            guard let period = picked ?? nil else { return nil }
            let now = clock()
            let calendar = Calendar.current
            guard let facts = await attribution.historyPageFacts(
                from: period.start(now: now, calendar: calendar), until: now, calendar: calendar) else { return nil }
            return HistoryDisplay.page(limits: facts.limits, work: facts.work, period: period, now: now,
                                       calendar: calendar, pricesCheckedOn: facts.pricesCheckedOn)
        }
    }

    /// One History read. A tool whose owner pass runs for its first account would show a partial
    /// local side: the read waits for the pass, under the window's own loading state. A pass that
    /// starts or ends while it reads makes it read again; a cancelled wait reads nothing.
    private func readHistory<Value>(_ read: () async -> Value?) async -> Value? {
        while !Task.isCancelled {
            while historyReadWaits {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if Task.isCancelled { return nil }
            }
            let epochs = localReadEpoch
            let value = await loadUnderOneAccount(read)
            await afterHistoryReadForTesting?()
            if Task.isCancelled { return nil }
            if localReadEpoch == epochs, !historyReadWaits {
                return value
            }
        }
        return nil
    }

    /// A History read waits while an owner pass holds a tool's local read, and while an account
    /// switch is being published: until every engine holds the incoming account, a read would
    /// still see the outgoing one's state under the new activation.
    private var historyReadWaits: Bool {
        !publishing.isEmpty || Tool.allCases.contains(where: holdsLocalRead)
    }

    /// How often a load is repeated when an account changed under it.
    private static let loadAttempts = 4

    /// Runs `load` until one run began and ended with no account change in between, and returns
    /// that run's result. A result read across a switch may mix two accounts' state and is never
    /// returned. Bounded, so a tool that keeps switching cannot hold the caller.
    func loadUnderOneAccount<Value>(_ load: () async -> Value?) async -> Value? {
        for _ in 0..<Self.loadAttempts {
            // A load nobody waits for any more is not read again.
            if Task.isCancelled { return nil }
            let startedUnder = activation
            let value = await load()
            if activation == startedUnder { return value }
        }
        // Every attempt ran across a switch. Nothing is returned, so the caller keeps what it
        // shows; the switch has already asked for another load.
        return nil
    }

    // MARK: - Account switch (decision record 0006)

    /// Makes `incoming` the tool's live account: resolve, commit, publish. Returns how it
    /// arrived — `.firstProof` for the first account ever proven for the tool, `.switched` for a
    /// change from another account. Throws when the store refused the write; then nothing here
    /// has changed and the previous account is still live in memory and on disk.
    /// `writtenAt` is the poll time the reading was written with: the published reading carries
    /// the same instant, so its products are judged by the time the writer judged them by.
    private func activateAccount(tool: Tool, incoming: AccountKey, snapshot: QuotaSnapshot)
        async throws -> (change: SQLiteStore.PollWrite.Change, writtenAt: Date) {
        let previous = liveAccount[tool]
        let now = Date()
        let writtenAt = clock()
        // Resolve: the incoming account's own last reading and recent samples. A new account has
        // neither. Nothing is changed yet.
        let ownLast = (try? await store?.readLatestPollSnapshot(tool: tool, account: incoming)) ?? nil
        let ownSamples = ((try? await store?.readForecastSeedSamples(
            tool: tool, since: now.addingTimeInterval(-ForecastEngine.seedLookback),
            account: incoming)) ?? nil) ?? []
        // Commit: one transaction for the pointer, the account's row, this reading and the event.
        // Without a store the switch happens in memory only.
        var change: SQLiteStore.PollWrite.Change = previous == nil ? .firstProof : .switched
        if let store {
            do {
                // No liveness stamp on this reading, on purpose: the only local activity held
                // in memory at this moment is the previous account's.
                beginPollWrite(tool)
                let written = try await store.writePoll(snapshot: snapshot,
                                                        lastLocalActivityAt: nil, now: writtenAt)
                // The store's own pointer decides whether this was a switch: it wrote the event.
                if written.change != .none { change = written.change }
                if written.runWritten { onPlanCheckRunWritten?(tool) }
            } catch {
                Logger.warning("Account switch not written — previous account stays live",
                               component: .pollEngine, metadata: ["tool": tool.rawValue])
                throw AccountSwitchNotCommitted()
            }
        }
        // Whether the incoming account is the tool's first identified account: the write above
        // may just have made it so. A failed read leaves it unknown: the account reads its own
        // sessions only until its next successful poll reads it again.
        let lookup = (try? await store?.isFirstIdentifiedAccount(
            tool: tool, account: incoming)) ?? nil
        let firstAccount = lookup ?? false
        // Publish. From here every engine holds the incoming account's state and no other.
        // The generation and everything this object and the view model hold of the outgoing
        // account go in one step, before the first suspension: work that resumes in between
        // finds neither the old generation nor the old inputs.
        liveAccount[tool] = incoming
        liveIsFirstAccount[tool] = lookup
        activation[tool, default: 0] += 1
        onPlanCheckAccountChanged?(tool, incoming)
        if tool == .codex { historyRevocation?.revoke() }
        // Until every engine below holds the incoming account, no local evaluation starts: one
        // that began now would carry the new generation and still read the old account's state.
        // History reads wait for it too (`readHistory`).
        publishing.insert(tool)
        // The History window drops the outgoing account's pages now, before the first suspension:
        // a page it holds is never checked against the activation again, so it must go with it.
        if change != .none { onAccountActivated?() }
        defer {
            publishing.remove(tool)
            if dailyRefreshAfterPublish.remove(tool) != nil {
                refreshDailyReport(tool, reason: "account")
            }
        }
        lastSnapshot[tool] = nil
        published[tool] = nil
        // The first comparison is against this account's own last reading, or nothing.
        restoredSnapshot[tool] = ownLast?.0
        lastSuccessAt[tool] = nil
        staleShown[tool] = nil
        shadowTables[tool] = nil
        shadowTablesBuilt.remove(tool)
        shadowTablesAnchor[tool] = nil
        shadowRefreshInFlight.remove(tool)
        forecastLog.reset(tool: tool)
        viewModel.resetAccountDisplay(tool: tool, account: incoming)
        await forecast.reset(tool: tool)
        await duringPublishForTesting?()
        await forecast.seed(tool: tool, samples: ownSamples, now: now)
        await stateEngine.resetAccount(tool: tool)
        await stateEngine.seedResetAnchor(tool: tool, resetsAt: ownLast?.0.primaryResetsAt,
                                          usedPct: ownLast?.0.primaryUsedPct)
        await offMachine.reset(tool: tool, account: incoming, firstAccount: firstAccount)
        await monthlyAttribution.resetAccount(tool: tool, account: incoming)
        await notificationEngine.resetAccount(tool: tool, account: incoming)
        await attribution?.setLiveAccount(tool: tool, account: incoming,
                                          firstAccount: firstAccount)
        await seedAccountDisplay(tool: tool, account: incoming)
        if change == .switched {
            viewModel.noteAccountChanged(tool: tool, email: snapshot.email,
                                         planType: snapshot.planType)
        }
        // No ids, no email: the log says only that it happened.
        Logger.info("Account activated", component: .pollEngine,
                    metadata: ["tool": tool.rawValue, "change": "\(change)",
                               "returning": ownLast == nil ? "no" : "yes"])
        return (change, writtenAt)
    }

    /// The incoming account's own stored display state: its last look and its warning episodes.
    private func seedAccountDisplay(tool: Tool, account: AccountKey) async {
        guard let store else { return }
        let lookKey = AccountKey.settingsKey(LastOpenSnapshot.settingsKey(tool), account: account)
        if let json = (try? await store.readSetting(key: lookKey)) ?? nil {
            viewModel.seedLastOpenSnapshot(tool: tool, json: json)
        }
        for limit in [BlockEpisode.Limit.secondary, .monthly] {
            let key = AccountKey.settingsKey(
                ReminderEpisode.settingsKey(tool: tool, limit: limit), account: account)
            if let raw = (try? await store.readSetting(key: key)) ?? nil {
                viewModel.seedReminderEpisode(tool: tool, limit: limit, storedValue: raw)
            }
        }
        viewModel.reminderEpisodesSeeded(tool: tool)
    }

    // Serialize the whole poll transaction with reconnection, not only credential resolution:
    // an old poll must finish writing before the new identity's history marker is committed.
    private func enterClaudeOperation() async {
        if claudeOperationBusy { await withCheckedContinuation { claudeOperationWaiters.append($0) } }
        else { claudeOperationBusy = true }
    }
    private func leaveClaudeOperation() {
        if claudeOperationWaiters.isEmpty { claudeOperationBusy = false }
        else { claudeOperationWaiters.removeFirst().resume() }
    }

    func connectClaudeApp() async {
        guard !viewModel.connectingClaudeApp else { return }
        viewModel.connectingClaudeApp = true
        defer { viewModel.connectingClaudeApp = false }
        await enterClaudeOperation()
        defer { leaveClaudeOperation() }
        await claude.connectClaudeApp()
        // A profile 429 met during Connect: its deadline is held and stored now, the way a poll's
        // is, so a relaunch before the next poll keeps it.
        if let until = await claude.connectWaitUntil {
            backoff[.claude]!.seedHold(until: until, now: Date())
            cooldownPersisted.insert(.claude)
            try? await store?.writeSetting(key: Self.cooldownKey(.claude),
                                           value: String(Int(until.timeIntervalSince1970)))
        }
        let current = await claude.claudeAppConnection
        viewModel.applyClaudeAppConnection(current)
        if current?.state == .connected {
            // Work that began on the previous source's account is dropped before the first
            // reset suspends: a local evaluation resuming in between must not redraw or notify
            // that account. No local evaluation starts until the resets are done.
            activation[.claude, default: 0] += 1
            publishing.insert(.claude)
            defer { publishing.remove(.claude) }
            // A notice already chosen for the previous account is not shown either.
            await notificationEngine.invalidateDelivery(tool: .claude)
            await forecast.reset(tool: .claude)
            await stateEngine.resetAccount(tool: .claude)
            lastSnapshot[.claude] = nil
            published[.claude] = nil
            restoredSnapshot[.claude] = nil
            lastSuccessAt[.claude] = nil
            staleShown[.claude] = nil
            viewModel.resetClaudeAccountDisplay()
        }
        recheck(tool: .claude)
    }

    func recheck(tool: Tool) {
        if tool == .codex { historyRevocation?.revoke() }
        if sleepers[tool] != nil { recheckBypass.insert(tool) }
        sleepers[tool]?.cancel()
        Logger.info("Manual re-check", component: .pollEngine, metadata: ["tool": tool.rawValue])
    }

    @discardableResult
    private func pollOnce(tool: Tool, adapter: any AccountAdapter) async -> PollOutcome {
        if tool == .claude { await enterClaudeOperation() }
        defer { if tool == .claude { leaveClaudeOperation() } }
        let outcome = await pollOnceInner(tool: tool, adapter: adapter)
        // A poll that wrote and did not publish (it failed after its write) has finished.
        endPollWrite(tool)
        if tool == .claude { viewModel.applyClaudeAppConnection(await adapter.claudeAppConnection) }
        // STEP_177: today's local report is refreshed on every poll cycle **regardless of
        // outcome** — the section must never depend on the account endpoint answering.
        refreshDailyReport(tool, reason: "poll")
        return outcome
    }

    private func pollOnceInner(tool: Tool, adapter: any AccountAdapter) async -> PollOutcome {
        do {
            let snapshot = try await adapter.fetchQuotaSnapshot()
            let health = await adapter.health
            // A reading for an account other than the live one: activate that account before
            // anything else touches the reading. `arrival` then says how it got here.
            var arrival: SQLiteStore.PollWrite.Change?
            // The poll time this reading was written with, when an arrival wrote it.
            var arrivalWrittenAt: Date?
            // Whether this reading reached the database, by either write.
            var readingWritten = false
            if let incoming = snapshot.accountKey, incoming != liveAccount[tool] {
                let activated = try await activateAccount(tool: tool, incoming: incoming,
                                                          snapshot: snapshot)
                arrival = activated.change
                arrivalWrittenAt = activated.writtenAt
                readingWritten = store != nil
            } else if let account = snapshot.accountKey, liveIsFirstAccount[tool] == nil {
                await lookUpFirstAccountAgain(tool: tool, account: account)
            }
            // One table set and one instant for this evaluation's forecast and its shadow row
            // (REV-105 — STEP_230): the blend the runway divided by is the blend the log keeps,
            // even if a table rebuild lands between the awaits below. An absent entry is
            // `ShadowTables.empty`, which resolves to the shipped prior — an evaluation never
            // waits on a rebuild.
            let blendTables = shadowTables[tool] ?? .empty
            // The poll's one instant: an arrival already wrote the reading with its own clock
            // reading, and the evaluation judges the reading by that same instant, so a reset passing
            // between two clocks cannot make the state and the stored record disagree. The
            // withdrawal question below, the forecast's sample and its shadow, and the evaluation
            // that follows read it too, or one could see a withdrawal and another an expiry a
            // moment later at the reset boundary: a switch back that finishes after the cutoff
            // would otherwise expire the withdrawn deadline the account's history restored, and
            // its zero would become the baseline of a false jump.
            let now = arrivalWrittenAt ?? clock()
            // Asked before `evaluate` below moves the reset anchor: the state engine is the one
            // judge of a withdrawn window, and the forecast must not measure a rise from its zero.
            let withdrawnReset = await stateEngine.withdrawnReset(tool: tool, snapshot: snapshot,
                                                                  now: now)
            let forecastResult = await forecast.record(snapshot: snapshot, at: now,
                                                       tables: blendTables,
                                                       withdrawnReset: withdrawnReset)
            let shortDelta = await forecast.utilDelta(for: tool, overSeconds: 120, now: now)
            let twoPollDelta = await forecast.utilDeltaLast2Polls(for: tool)
            // Off-machine idle floor — the local token count on this machine over the last 2 min.
            // 0 (confirmed idle) when there is no attribution engine, which is the safe default.
            let localTokens = localReadPartial(tool)
                ? nil : await attribution?.localTokensLast2Min(for: tool)
            // Current-window attribution, aligned to the real quota window (§3.3:
            // `primaryResetsAt −` the *reported* window width, REV-60; AttributionEngine falls
            // back per §3.3 when nil).
            // Fetched before StateInputs so the local-derived signals feed classification.
            let windowStart = snapshot.primaryWindowStart
            // Idle "last window" retrospective (REV-46 — STEP_64): on a fresh null 5-hour window
            // (non-monthly) there is no current window to anchor to, so re-anchor the §2.5a/§2.5b
            // attribution to the *last* active window's span. The fresh-idle precondition means no
            // newer activity exists (any would have created an active window), so the open-ended
            // `since:` is uncontaminated. `offMachine.record` below deliberately keeps the original
            // (nil) `windowStart` — its null-window path already returns the last window's share.
            // Rank 6's input (STEP_189): the rise between the last two polls, valid only while
            // they are close together and recent. Computed here rather than beside `shortDelta`
            // above because its recency half is measured against this evaluation's own clock.
            let fastBurnDelta = await forecast.utilDeltaLast2Polls(
                for: tool, withinSeconds: ForecastEngine.fastBurnMaxPollGap, now: now)
            let lastActiveWindow: DateInterval? =
                (snapshot.primaryResetsAt == nil && snapshot.monthlyLimit == nil)
                ? (try? await store?.lastActiveWindow(
                    tool: tool, now: now, owner: .some(snapshot.accountKey))) ?? nil
                : nil
            // Local-day anchor for the §2.5a/§2.5b sections (REV-47/48 §2.4 monthly — STEP_65/67;
            // REV-49 §2.3 windowed Codex — STEP_69): when there is no window to anchor on, the
            // sections answer "what did I do today" and the attribution anchors on local midnight.
            // See `localDayGrain` for the two routes in and why the anchor and the rendered grain
            // are one value.
            let isMonthlyLayout = snapshot.monthlyLimit != nil
            let (localDay, localDayAnchor) = await localDayGrain(
                tool: tool, isMonthlyLayout: isMonthlyLayout,
                windowConfirmed: snapshot.primaryResetsAt != nil,
                hasRetrospective: Self.retrospectiveAvailable(snapshot, lastActiveWindow),
                now: now)
            let attributionWindowStart = localDayAnchor ?? lastActiveWindow?.start ?? windowStart
            let local = await attribution?.attribution(for: tool, windowStart: attributionWindowStart)
            let localActivityAt = await localActivityAt(tool, local)
            // Helper buckets are not surfaces (D-99). `surfaceShares` mixes real surfaces with
            // `Subagent · …` threads, and a helper *runs inside* the surface that spawned it — so
            // counting the raw list read one Codex Desktop plus its own subagents as concurrent
            // surfaces and held §13 rule 8 on. Split once, here, and hand the engines the same
            // definition `DisplayFormatter` names from. Since STEP_192 the count is the split's
            // `activeSurfaces(now:)` — buckets with a token event inside the 8-minute idle gap —
            // not `surfaces`, which is the whole window's split (A28: a surface used once on
            // Monday held the Codex tab amber all week).
            // While the tool's owner pass runs the local read is partial: none of it feeds the
            // state, the forecast row or a notice (`holdsLocalRead`).
            let localInputs = localReadPartial(tool) ? nil : local
            let work = SurfaceWorkSplit(localInputs?.surfaceShares ?? [])
            let activeSurfaces = work.activeSurfaces(now: now)
            let inputs = StateInputs(tool: tool, snapshot: snapshot, health: health,
                                     forecast: forecastResult, trigger: .poll, now: now,
                                     fastBurnDelta: fastBurnDelta,
                                     utilDeltaLast2Polls: twoPollDelta,
                                     localTokensLast2Min: localTokens,
                                     activeSurfaceBucketCount: activeSurfaces.count,
                                     subagentCount: localInputs?.subagentCount ?? 0,
                                     lastLocalActivityAt: localActivityAt)
            onStateInputsForTesting?(inputs)
            let evaluation = await stateEngine.evaluate(inputs)
            let state = evaluation.state
            // `now:` threaded so the `quota_series` row's `polled_at` and the recompute's clock
            // agree to the second (REV-53/STEP_76 — the newest interval's settlement check).
            // `lastLocalActivityAt:` is the §12 liveness timestamp this poll's `Local source` row
            // is rendered from — the newest of {local file write, in-memory token event, persisted
            // event} (STEP_170). Stamping it on the series row is what lets the §12.2 walk tell a
            // stretch the user worked through from one they were away for, twenty minutes before
            // Codex writes the turn's `token_count` (STEP_173). Same value, so the row and the
            // Elsewhere number cannot disagree.
            // On an arrival the reading is already written, in the same transaction as the
            // account pointer.
            if let store, arrival == nil {
                beginPollWrite(tool)
                let written = try? await store.writePoll(
                    snapshot: snapshot, lastLocalActivityAt: localActivityAt, now: now)
                readingWritten = written != nil
                if written?.runWritten == true { onPlanCheckRunWritten?(tool) }
            }
            if tool == .claude, readingWritten, let owner = snapshot.accountKey {
                startClaudePastLimitImport(owner: owner)
            }
            // §11.5 shadow (STEP_190): rebuild the tables when this poll's window is not the one
            // they were built under (launch, then once per rollover), then compute this
            // evaluation's outputs from whatever tables are already in hand — never waiting on the
            // rebuild, which is a background read for a number nobody can see.
            refreshShadowTablesIfWindowMoved(tool, anchor: snapshot.primaryResetsAt)
            let shadow = await forecast.shadow(for: snapshot, tables: blendTables, now: now)
            await logForecast(tool: tool, snapshot: snapshot, forecast: forecastResult,
                              evaluation: evaluation, shadow: shadow, now: now)
            // §17.1 discontinuity moments (STEP_52): the consecutive-poll comparison, against
            // the launch-restored snapshot before the first in-process success so an overnight
            // change is caught — and never duplicated on restart, since equal values compare
            // clean. (`window_reset` rows ride the StateEngine's §13.2 event instead.)
            let previousSnapshot = lastSnapshot[tool] ?? restoredSnapshot[tool]
            // The plan-damping gate's input (REV-73 §4.2 / D-81 — STEP_121). Read **only** on the
            // rare poll where the plan string actually moved, so the steady path is untouched: two
            // provider sources arguing about a name is not a reason to query the substrate 1,400
            // times a day. Empty on the first observation, which is the correct reading — one
            // disagreement is an observation; its twentieth repetition is not.
            var recentPlanChanges: [PlanTransition] = []
            if let store, let previousPlan = previousSnapshot?.planType,
               let currentPlan = snapshot.planType, previousPlan != currentPlan {
                recentPlanChanges = ((try? await store.planChanges(
                    tool: tool,
                    since: now.addingTimeInterval(-PlanChangeStability.dampingWindow),
                    until: now, owner: .some(snapshot.accountKey))) ?? [])
                    .map { PlanTransition(at: $0.at, from: $0.from, to: $0.to) }
                if PlanChangeStability.isDamped(from: previousPlan, to: currentPlan, at: now,
                                                history: recentPlanChanges) {
                    // DEBUG, never INFO: this is a standing condition, and STEP_75's field episode
                    // is what one INFO line per occurrence looks like after 25 hours.
                    Logger.debug("Plan change damped — unstable name pair",
                                 component: .pollEngine,
                                 metadata: ["tool": tool.rawValue,
                                            "plan": "\(previousPlan)→\(currentPlan)"])
                }
            }
            let moments = DiscontinuityDetector.detect(
                previous: previousSnapshot, current: snapshot, now: now,
                recentPlanChanges: recentPlanChanges)
            // No line names saved resets: the count is kept in the record of runs, and only the
            // plan check says whether one was used (docs/spec/stops-and-plan-check.md).
            if let store, !moments.isEmpty {
                try? await store.writeDiscontinuityEvents(tool: tool, observedAt: now,
                                                          events: moments,
                                                          account: snapshot.accountKey)
                Logger.info("Discontinuity recorded", component: .pollEngine,
                            metadata: ["tool": tool.rawValue,
                                       "types": moments.map(\.eventType.rawValue)
                                           .joined(separator: ",")])
            }
            lastSnapshot[tool] = snapshot
            lastSuccessAt[tool] = now
            staleShown[tool] = nil
            await afterPollCachedForTesting?(tool)
            // Cumulative window attribution for the Burn-rate split bar / Off-machine row
            // (REV-53 — STEP_76): retrospective whole-window recompute. The estimator re-walks
            // this window's `quota_series` (this poll's row included — `writePoll` ran above)
            // against landed `local_usage_events`; a settled zero-token interval is exact
            // off-machine, everything else Local. No liveness proxy — idleness is judged in
            // hindsight behind the in-flight guard, so a long turn's late JSONL self-corrects.
            // Not while the local read is partial: missing local tokens would read as Elsewhere.
            let windowAttribution = localReadPartial(tool) ? nil : await offMachine.record(
                tool: tool, resetsAt: snapshot.primaryResetsAt,
                windowSeconds: snapshot.primaryWindowLength,
                currentUsedPct: snapshot.primaryUsedPct, now: now)
            // Monthly attribution split + trailing spend rate (REV-47 — STEP_65; REV-48 — STEP_67):
            // fold this poll's exact meter delta into the cycle accumulator and compute the
            // trailing rate from persisted samples — this poll's own row included (`writePoll`
            // ran above). The monthly meter keeps the REV-27 interval rule with the 8-minute
            // liveness discriminator (REV-53 leaves it untouched — window attribution above no
            // longer uses it). Amounts go in raw, in the meter's own scale (Claude dollars,
            // Codex credits): nothing here inspects `QuotaUnit`. Claude display consumes both
            // since STEP_66; Codex in STEP_68.
            var monthlyAttributionResult: MonthlyAttribution?
            var monthlyRatePerHour: Double?
            if isMonthlyLayout, let limit = snapshot.monthlyLimit {
                let epoch = localReadEpoch[tool, default: 0]
                let localValueLast8Min = await attribution?.localValuePerMin(
                    for: tool, from: now.addingTimeInterval(-LocalAttribution.idleGap), until: now)
                // A rise in the meter over an interval a running owner pass spans, or whose burn
                // read was awaited across the pass's start or end, has no whole local burn to be
                // classified by: it stays unattributed.
                if holdsLocalRead(tool) || localReadEpoch[tool, default: 0] != epoch {
                    monthlyPassSpanned.insert(tool)
                }
                let spanned = monthlyPassSpanned.contains(tool)
                if spanned, !holdsLocalRead(tool) { monthlyPassSpanned.remove(tool) }
                monthlyAttributionResult = await monthlyAttribution.record(
                    tool: tool, cycleReset: limit.resetsAt, usedAmount: limit.usedAmount,
                    localValueLast8Min: localValueLast8Min, attributes: !spanned, now: now)
                let samples = ((try? await store?.readMonthlyUsedSamples(
                    tool: tool, since: now.addingTimeInterval(-3_900),
                    owner: .some(snapshot.accountKey))) ?? nil) ?? []
                monthlyRatePerHour = MonthlySpendRate.compute(samples: samples)
            }
            // Unpriced-model drain (REV-62 §5.3 / STEP_92): everything `resolvePricing`
            // priced at the provider fallback since the last cycle — the attribution reads
            // above are where those lookups ran. One merge-upsert per cycle; empty (and free)
            // in the steady state where every observed model has a pricing row.
            if let store {
                let unpriced = UnpricedModelCollector.shared.drain()
                if !unpriced.isEmpty {
                    try? await store.upsertUnpricedModels(unpriced)
                    Logger.info("Unpriced models recorded", component: .pollEngine,
                                metadata: ["models": unpriced.map { "\($0.provider)/\($0.model)" }
                                    .joined(separator: ",")])
                }
            }
            gracePolicy.succeeded(tool: tool)
            // The reading's own period spans, resolved after this poll's write attempt and handed
            // over with it. Its poll time is the one the write used (an arrival wrote it earlier,
            // with its own), so the display judges its split by the instant the writer did.
            // Codex: whether the adapter proved this reading for the history request.
            var historyBound = false
            if tool == .codex, let codexHistory, let account = snapshot.accountKey,
               !account.isUnidentified {
                historyBound = await codexHistory.historyBindingSerial(for: account) != nil
            }
            let reading = newReading(tool, snapshot: snapshot, polledAt: arrivalWrittenAt ?? now,
                                     restored: false, historyBound: historyBound)
            let readingSpans = await resolveSpans(for: reading)
            publish(tool, reading)
            viewModel.apply(tool: tool, snapshot: snapshot, forecast: forecastResult,
                            state: state, localAttribution: localInputs,
                            offMachine: windowAttribution,
                            fastBurnDelta: fastBurnDelta,
                            moneyGlyph: evaluation.moneyGlyph,
                            lastActiveWindow: lastActiveWindow,
                            monthlyAttribution: monthlyAttributionResult,
                            monthlyRatePerHour: monthlyRatePerHour, localDay: localDay,
                            now: clock(), readingSpans: readingSpans)

            // One notification cycle: the Path 1 transition (if any) and the Path 2 poll signal —
            // off-machine idle inputs, Multi-surface bucket count, active model/project/surfaces
            // for the §4 copy — arbitrated together so at most one banner fires (§16, STEP_28).
            let signal = NotificationSignal(
                tool: tool, state: state, utilizationPct: snapshot.primaryUsedPct,
                runwayMinutes: forecastResult.runwayMinutes, resetsAt: snapshot.primaryResetsAt,
                primaryWindowSeconds: snapshot.primaryWindowSeconds,
                // §16 REV-59 amendment (D-60): read once, off the same snapshot the state and the
                // forecast were decided from, so the engine's gating describes this poll's window.
                isLowAllowanceShape: snapshot.isLowAllowanceShape,
                // §4.1a (STEP_146): this poll's window facts, folded — a restructuring is one.
                windowFacts: WindowFact.fold(moments),
                // The block this poll observed (STEP_193) — taken from the evaluation rather than
                // re-derived, so it comes off the snapshot the engine actually classified (which
                // has been through `degradingExpiredWindows`). Its absence here ends an episode.
                blockEpisode: evaluation.blockEpisode,
                // The worst long limit this poll saw (STEP_194) — what retires a spent
                // `nearly_spent.*` key once its period rolls over.
                longLimit: snapshot.degradingExpiredWindows(now: now).longLimit(now: now),
                // The weekly the ladder reads (STEP_232) — the secondary, or a seven-day primary.
                weekly: snapshot.degradingExpiredWindows(now: now)
                    .weeklyAssessment(now: now),
                utilDeltaShortWindow: shortDelta, fastBurnDelta: fastBurnDelta,
                utilDeltaLast2Polls: twoPollDelta,
                localTokensLast2Min: localTokens,
                lastLocalActivityAt: localActivityAt,
                activeSurfaceBucketCount: activeSurfaces.count,
                model: localInputs?.model, project: localInputs?.project,
                surfaces: activeSurfaces.map(\.label), now: now)
            if arrival == .switched {
                // The first poll after a switch sends nothing; what it shows becomes the
                // account's baseline, so the next unchanged poll sends nothing either.
                await notificationEngine.establishBaseline(signal: signal)
            } else {
                await notificationEngine.evaluateCycle(change: evaluation.change,
                                                       signal: signal, now: now)
            }
            Logger.info("Poll complete", component: .pollEngine,
                        metadata: ["tool": tool.rawValue, "state": state.rawValue,
                                   "util": snapshot.primaryUsedPct.map { "\(Int($0))%" } ?? "—"])
            return .success
        } catch AccountAdapterError.rateLimited(let retryAfter, let details) {
            // A 429 is a "retry soon" signal, not an unavailable account: keep the pre-first-poll
            // "Connecting…" card (never the fallback) and retry per the §9.3 ladder — the endpoint
            // routinely 429s the very first poll and recovers in seconds. But not forever: after
            // the REV-15 grace window (~10 min, mirroring the §9.3 TTL) with no success since
            // launch, drop to Idle/fallback while the ladder keeps retrying quietly; the first
            // success self-heals (STEP_27). Once a tool has succeeded this freezes the last-known
            // state — until the staleness evaluation below drops it past the TTL.
            // R33-4: grace expiry must not wipe a still-true block — `applyUnavailable` only
            // when nothing is restorable; with a restored snapshot the staleness evaluation
            // below keeps (or re-renders) the stale card, correctly classified.
            if !viewModel.hasSucceeded(tool), gracePolicy.rateLimited(tool: tool, now: Date()),
               restoredSnapshot[tool] == nil {
                viewModel.applyUnavailable(tool: tool, now: clock())
                Logger.info("First-launch grace expired — showing fallback",
                            component: .pollEngine, metadata: ["tool": tool.rawValue])
            }
            await evaluateStaleness(tool: tool, adapter: adapter)
            return .rateLimited(retryAfter: retryAfter, details: details)
        } catch AccountAdapterError.credentialExpired(let details) {
            // Credential-shaped rejection (§9.1 — REV-41, STEP_48): the expiry gate fired, or a
            // countdown 429 was reclassified. Treat rendering exactly like a freeze — before the
            // first success show the idle/unavailable interim (STEP_49 turns this into the D-38
            // "sign-in expired" card), but never wipe a restorable block (R33-4). The credential
            // is present, so this is never the first-run/undetected path. Route through the
            // staleness path so the freeze reason (`.credentialExpired`) reaches the display, then
            // return the credential-shaped outcome so `runLoop` leaves the ladder untouched.
            if !viewModel.hasSucceeded(tool), restoredSnapshot[tool] == nil {
                viewModel.applyUnavailable(tool: tool, now: clock())
            }
            await evaluateStaleness(tool: tool, adapter: adapter)
            return .credentialExpired(details: details)
        } catch {
            // First-poll failure with no prior success → Idle/fallback (Baseline §13.3). Once a tool
            // has succeeded, a later failure freezes the last-known state (§9.3) — the footer's
            // "Updated X min ago" conveys the staleness until the TTL invalidates the cache.
            // No credential AND no local JSONL activity observed → the tool is *undetected* and
            // renders nothing in the menu bar (§1.0 v4.6; JSONL presence is since-launch —
            // AttributionEngine's in-memory recency, the same signal as the §15.1 tie-break).
            if !viewModel.hasSucceeded(tool) {
                let hasLocalActivity = await attribution?.lastActivityAt(for: tool) != nil
                switch DetectionStatus.classify(error: error, hasLocalActivity: hasLocalActivity) {
                case .firstRun: viewModel.applyUndetected(tool: tool, now: clock())
                case .idle:
                    // R33-4 (same rule as grace expiry): a pre-success failure must not wipe a
                    // restorable render — the restored card, incl. a still-true block, stands.
                    if restoredSnapshot[tool] == nil { viewModel.applyUnavailable(tool: tool, now: clock()) }
                }
            }
            Logger.warning("Poll failed", component: .pollEngine,
                           metadata: Logger.metadata(for: error)
                               .merging(["tool": tool.rawValue]) { current, _ in current })
            await evaluateStaleness(tool: tool, adapter: adapter)
            return .failed(networkShaped: StartupRetryPolicy.isNetworkShaped(error))
        }
    }

    /// §9.3 staleness path: every failed or rate-limited poll re-evaluates the *cached* state
    /// (trigger `.pollFailure`, which never refreshes the TTL clock) so the 10-min TTL and the
    /// crossed-`resets_at` invalidation can fire. The cached snapshot is the last live poll, or
    /// the launch-restored one before any success (R33-4). Past the TTL the display degrades to
    /// the stale render (STEP_32): last-known snapshot kept with an "as of" marker — but the
    /// classification survives for a still-true hard block (R33-1), so the stale card can stay
    /// red with its banner; it re-renders whenever the stale classification changes (a block
    /// expiring with its window must drop to the idle presentation on that poll, R33-7). The
    /// forecast buffer is cleared on entering staleness so stale samples never seed
    /// post-recovery burn. The loop keeps retrying on its normal cadence.
    private func evaluateStaleness(tool: Tool, adapter: any AccountAdapter) async {
        let cached = lastSnapshot[tool] ?? restoredSnapshot[tool]
        // The reading this redraw is for: it is drawn only while that reading is on screen.
        let captured = published[tool]
        let forecastResult: Forecast
        if let cached {
            forecastResult = await forecast.forecast(for: cached,
                                                     tables: shadowTables[tool] ?? .empty)
        } else {
            forecastResult = Forecast(tool: tool, tier: .unknown, runwayMinutes: nil,
                                      burnRatePerMin: nil, isEstimate: false, pollCount: 0)
        }
        let now = clock()
        let health = await adapter.health
        let inputs = StateInputs(tool: tool, snapshot: cached, health: health,
                                 forecast: forecastResult, trigger: .pollFailure, now: now)
        let evaluation = await stateEngine.evaluate(inputs)
        let state = evaluation.state
        await logForecast(tool: tool, snapshot: cached, forecast: forecastResult,
                          evaluation: evaluation, now: now)
        // TTL-driven transitions produce no Path 2 signal; a change into idle/fallback yields no
        // candidate, but the transport must not silently drop other transitions (STEP_28).
        await notificationEngine.evaluateCycle(change: evaluation.change, signal: nil, now: now)
        // The stale render applies on Idle/fallback (TTL or crossed-reset invalidation — both
        // immediate, §9.3) and on a stale-kept hard block once past the TTL (R33-1; within the
        // TTL the frozen live render with its aging freshness stamp is the honest display).
        let pastTTL = StateEngine.isStale(lastPollAt: lastSuccessAt[tool], now: now)
        let wantsStaleRender = state == .idleFallback || (state.isHardBlock && pastTTL)
        if wantsStaleRender, let cached, let asOf = lastSuccessAt[tool] ?? restoredAt[tool],
           staleShown[tool] != state,
           redrawStillBound(tool, captured: captured, snapshot: cached) {
            // Stale rate evidence goes; a withdrawn window's deadline stays, so a zero after the
            // recovery is still judged against the window that was taken away.
            if staleShown[tool] == nil {
                await forecast.reset(tool: tool, keepingWithdrawnDeadline: true)
            }
            staleShown[tool] = state
            // REV-44: reset-anchored window for the §2.5a/§2.5b local card (matches the live path).
            let windowStart = cached.primaryWindowStart
            let local = await attribution?.attribution(for: tool, windowStart: windowStart)
            await beforeCachedRedrawForTesting?(tool)
            // Another reading reached the screen meanwhile: it drew itself.
            guard redrawStillBound(tool, captured: captured, snapshot: cached) else { return }
            // Freeze reason (REV-37 — STEP_41): a `.rateLimited` health forks the null verdict to
            // "Reconnecting…" (throttled, not idle). Reuses the `health` already fetched above.
            // Drawn at the clock of this hand-over: `now` stays the evaluation's.
            viewModel.applyCached(tool: tool, state: state, snapshot: cached, asOf: asOf,
                                  localAttribution: local, freezeReason: health, now: clock())
            Logger.info("Cached state stale — keeping last-known display",
                        component: .pollEngine,
                        metadata: ["tool": tool.rawValue,
                                   "state": state.rawValue,
                                   "as_of": "\(Int(now.timeIntervalSince(asOf)))s ago"])
        }
    }

    /// §9.2 turn-boundary alignment (REV-53 §4, STEP_77) — one local JSONL flush landed. Replaces
    /// this tool's quiet timer; if that timer survives `TurnBoundaryPolicy.quietDelay` the turn is
    /// over, and `fireAlignmentPoll` places an interval boundary at the front edge of whatever
    /// pause follows. Re-arming on every flush is what keeps the mechanism trailing-edge: nothing
    /// fires mid-burst, so a busy session cannot spend the per-window cap before its first pause.
    // MARK: - JSONL launch backfill (STEP_95, REV-62 §4.2)

    /// First-run sweep horizon when no watermark exists: 90 days — the app's standing retention
    /// horizon (`poll_health_events`, `state_transitions`, `notification_events`), user decision
    /// 2026-08-12. On a routine relaunch the watermark replaces it: every file touched since we
    /// were last up is re-read in full, which is the only rule that fills mid-stream gaps.
    private static let backfillHorizon: TimeInterval = 90 * 86400

    /// Spawns the one-shot background sweep over pre-launch JSONL bytes, both tools sequentially
    /// on a single `.utility` task — it cannot block launch (nothing awaits it) and cannot flood
    /// the poll loop (it never touches it). See `JSONLBackfillReader` for what the sweep
    /// deliberately does not do (no delta signals, no quota-429 replay).
    private func startJSONLBackfill() {
        guard store != nil else { return }
        tasks.append(Task(priority: .utility) { [weak self] in
            // Past sessions get their account first: it needs no live account and no poll, and
            // the local totals of an account depend on it. Codex reads one line per file; Claude
            // searches each file for its owner lines.
            await self?.runSessionOwnerPass(tool: .codex)
            await self?.runSessionOwnerPass(tool: .claude)
            await self?.runBackfill(tool: .claude)
            await self?.refreshDailyReport(.claude, reason: "backfill")
            await self?.runBackfill(tool: .codex)
            await self?.refreshDailyReport(.codex, reason: "backfill")
            // STEP_93: the one-shot attribution enrichment runs after both backfills so every
            // row the sweeps just inserted (which carry their own columns) is already in place
            // and only genuinely historical rows remain to fill.
            await self?.runAttributionEnrichment(tool: .claude)
            await self?.runAttributionEnrichment(tool: .codex)
            // STEP_94: the one-shot re-emission cleanup runs last — it deletes, and everything
            // above only inserts or fills, so this ordering can never delete a row a prior
            // sweep was about to justify.
            await self?.runCodexReEmissionCleanup()
            // STEP_100: the surface repair runs after the cleanup, so it never rewrites a label
            // on a row that is about to be deleted as a re-emission.
            await self?.runCodexSurfaceAttributionRepair()
            // STEP_103: the forked-history cleanup runs last for the same reason the
            // re-emission cleanup runs after the fills — it only deletes.
            await self?.runCodexForkedHistoryCleanup()
            // STEP_177: the enrichment and cleanups above can relabel or remove today's rows.
            await self?.refreshDailyReports(reason: "backfill-repairs")
            // Last: the one-time import of Codex's past limit readings. It reads the session
            // owners the passes above stored, and writes only its own table.
            await self?.runCodexPastLimitImport()
        })
    }

    // MARK: - Past limit readings (docs/spec/stops-and-plan-check.md, "Past limit readings")

    /// Seconds since `since`, to the millisecond, for a log line.
    private static func seconds(since: Date) -> String {
        String(format: "%.3f", Date().timeIntervalSince(since))
    }

    /// Stops both past-limit imports from committing. Called as Kvotar quits, before the quit
    /// event is queued for the store, because that event waits for the same store the import may
    /// hold; the tasks themselves are cancelled later, by `stop()`.
    func cancelPastLimitImports() {
        pastLimitQuitFlag.set()
    }

    /// Writes one import through the store with this task's cancellation and the quit flag passed
    /// in, so a cancel or a quit that arrives while the write waits for the database, or during
    /// it, still commits nothing.
    private static func importCancellably(
        _ batch: SQLiteStore.PastLimitImport, store: SQLiteStore, quit: CancelFlag,
        beforeCheck: (@Sendable () -> Void)?
    ) async throws -> SQLiteStore.PastLimitImportResult {
        let flag = CancelFlag()
        return try await withTaskCancellationHandler {
            try await store.importPastLimitReadings(batch, isCancelled: {
                beforeCheck?()
                return flag.isSet || quit.isSet
            })
        } onCancel: {
            flag.set()
        }
    }

    /// A cancel seen from another thread: set by the task's cancellation handler, read by the
    /// store inside its transaction.
    private final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    /// The one-time import of Codex's past limit readings: one sweep over the session logs of the
    /// 90 days before its start, then the readings and the done mark in one transaction. The start
    /// is stored before the first sweep and fixes the range for every retry; if it cannot be read
    /// or stored, nothing runs. A crash, a cancel, a folder that cannot be listed, a failed lookup
    /// or a failed write writes nothing and is no attempt: the next launch runs it again. A file
    /// that cannot be read is counted in the import's own transaction, which then writes nothing
    /// else; once every such file has been met three times, they are left out and it finishes.
    func runCodexPastLimitImport() async {
        guard let store else { return }
        let source = PastLimitReading.Source.codexLog
        let begun = Date()
        func notDone(_ reason: String, _ extra: [String: String] = [:]) {
            Logger.info("Codex past limit import not done", component: .codexLocalAdapter,
                        metadata: extra.merging(["reason": reason]) { current, _ in current })
        }
        let start: Int
        do {
            guard let stored = try await store.pastLimitStart(
                source: source, now: Int(clock().timeIntervalSince1970)) else { return }
            start = stored
        } catch {
            return notDone("settings_failed")
        }
        let lower = start - SQLiteStore.pastLimitsReach
        let skipped: Set<String>
        do {
            skipped = try await store.pastLimitSessionsWatchedBefore(tool: .codex,
                                                                     lowerBound: lower)
        } catch {
            return notDone("lookup_failed")
        }
        let sweep = await codexLocal.pastLimitReadings(
            after: Date(timeIntervalSince1970: TimeInterval(lower)),
            skip: { skipped.contains($0) })
        onCodexPastLimitSweepForTesting?(sweep.summary)
        let summary = sweep.summary
        var metadata = [
            "files": "\(summary.filesScanned)", "skipped": "\(summary.filesSkipped)",
            "vanished": "\(summary.filesVanished)", "unreadable": "\(summary.filesUnreadable)",
            "undecodable": "\(summary.filesUndecodable)",
            "lines_over_limit": "\(summary.linesOverLimit)",
            "lines": "\(sweep.counts.lines)", "readings": "\(sweep.counts.readings)",
            "lines_without_time": "\(sweep.counts.linesWithoutTime)",
            "lines_inherited": "\(sweep.counts.linesInherited)",
            "limits_without_id": "\(sweep.counts.limitsWithoutId)",
            "limits_with_bad_id": "\(sweep.counts.limitsWithBadId)",
            "text_dropped": "\(sweep.counts.textDropped)",
            "forks_without_time": "\(sweep.counts.forksWithoutTime)",
            "sweep_s": Self.seconds(since: begun),
        ]
        guard !summary.listingFailed, !summary.cancelled, !Task.isCancelled else {
            return notDone(summary.listingFailed ? "listing_failed" : "cancelled", metadata)
        }
        let unreadable = Set(summary.files.filter { $0.end == .failed }
            .map { CodexLocalAdapter.sessionId(forFilePath: $0.path) })
        let writeStart = Date()
        do {
            let result = try await Self.importCancellably(.init(
                source: source, start: start, candidates: sweep.candidates,
                unreadableSessions: unreadable), store: store, quit: pastLimitQuitFlag,
                beforeCheck: onPastLimitCancelCheckForTesting)
            metadata["write_s"] = Self.seconds(since: writeStart)
            metadata["duration_s"] = Self.seconds(since: begun)
            switch result {
            case .written(let rows):
                metadata["rows"] = "\(rows)"
                Logger.info("Codex past limit import done", component: .codexLocalAdapter,
                            metadata: metadata)
                onPlanCheckPastReadings?(.codex)
                onPastReadingsImported?(.codex)
            case .tryAgain:
                notDone("files_unreadable", metadata)
            case .cancelled:
                notDone("cancelled", metadata)
            case .alreadyDone, .ownerChanged:
                return
            }
        } catch {
            // The store logged the failure, with a fixed kind, at ERROR.
            metadata["error"] = SQLiteStore.errorKindForLog(error)
            notDone("write_failed", metadata)
        }
    }

    /// Starts the one-time import of the Claude desktop app's past readings after a Claude reading
    /// that proved its owner was written, once per launch, until it is done.
    private func startClaudePastLimitImport(owner: AccountKey) {
        guard !owner.isUnidentified, !claudePastLimitsTried, pastLimitSource != nil else { return }
        claudePastLimitsTried = true
        claudePastLimitTask = Task(priority: .utility) { [weak self] in
            await self?.runClaudePastLimitImport(expected: owner)
        }
        tasks.append(claudePastLimitTask!)
    }

    /// Waits for this launch's Claude import, if one started.
    func waitForClaudePastLimitImportForTesting() async {
        await claudePastLimitTask?.value
    }

    /// The one-time import of the Claude desktop app's past readings for `expected`, the live,
    /// proven account. Its start is stored the first time and fixes the range, as for Codex. A file
    /// read to its end, or no file, finishes it; a file that could not be read, changed during
    /// the read, is not JSON or has an unknown version, an owner that changed, a cancel or a
    /// failed write leaves it for the next launch. The write checks that `expected` is still the
    /// live account.
    func runClaudePastLimitImport(expected: AccountKey) async {
        guard let store, let pastLimitSource else { return }
        let source = PastLimitReading.Source.claudeApp
        let begun = Date()
        var metadata: [String: String] = [:]
        func notDone(_ reason: String) {
            metadata["duration_s"] = Self.seconds(since: begun)
            Logger.info("Claude past limit import not done", component: .pollEngine,
                        metadata: metadata.merging(["reason": reason]) { _, new in new })
        }
        let start: Int
        do {
            guard let stored = try await store.pastLimitStart(
                source: source, now: Int(clock().timeIntervalSince1970)) else { return }
            start = stored
        } catch {
            return notDone("settings_failed")
        }
        let readings: [PastLimitReading]
        switch await pastLimitSource.pastLimitReadings(expected: expected) {
        case .absent:
            readings = []
            metadata["file"] = "absent"
        case .read(let found):
            readings = found
            metadata["file"] = "read"
            metadata["readings"] = "\(found.count)"
        case .notRead(let failure):
            return notDone(failure.rawValue)
        }
        metadata["read_s"] = Self.seconds(since: begun)
        guard !Task.isCancelled else { return notDone("cancelled") }
        let writeStart = Date()
        do {
            let result = try await Self.importCancellably(.init(
                source: source, start: start,
                candidates: readings.map {
                    .init(sessionId: nil, headerAccount: expected, reading: $0)
                },
                expectedLiveAccount: expected), store: store, quit: pastLimitQuitFlag,
                beforeCheck: onPastLimitCancelCheckForTesting)
            metadata["write_s"] = Self.seconds(since: writeStart)
            switch result {
            case .written(let rows):
                metadata["rows"] = "\(rows)"
                metadata["duration_s"] = Self.seconds(since: begun)
                Logger.info("Claude past limit import done", component: .pollEngine,
                            metadata: metadata)
                onPlanCheckPastReadings?(.claude)
                onPastReadingsImported?(.claude)
            case .ownerChanged:
                notDone(PastLimitReadFailure.ownerChanged.rawValue)
            case .cancelled:
                notDone("cancelled")
            case .alreadyDone, .tryAgain:
                return
            }
        } catch {
            // The store logged the failure, with a fixed kind, at ERROR.
            metadata["error"] = SQLiteStore.errorKindForLog(error)
            notDone("write_failed")
        }
    }

    /// One tool's sweep: read the watermark, sweep files touched after it (or after the 90-day
    /// horizon on first run), log what was recovered, then advance the watermark to *sweep start*
    /// — a crash mid-sweep leaves the old watermark, so the next launch simply re-sweeps and the
    /// `(tool, dedup_key)` guard in `backfillTokenEvents` makes the re-read free.
    ///
    /// **Compressed Codex sessions, once.** Codex compresses a session log that has not changed
    /// for a week (`.jsonl.zst`) and gives the archive the plain file's modification time, so an
    /// install with a watermark never sees an old archive as changed. Until the catch-up is done
    /// (`Self.zstCatchUpDoneKey`), the Codex sweep also reads every archive newer than a lower
    /// bound stored on the first attempt (`Self.zstCatchUpCutoffKey`: the earlier of the
    /// watermark cutoff and 90 days ago) and kept for every retry, so a retry covers the same
    /// range however far the watermark and the clock have moved. The done key is written only
    /// when the sweep met nothing transient (`JSONLBackfillReader.Summary.complete`) and the
    /// task was not cancelled; otherwise the next launch tries again, and rows already stored
    /// are skipped. Until the bound is stored the routine watermark does not move, because the
    /// bound is computed from it: an absent watermark is a first install, but one that could
    /// not be read starts no catch-up and moves nothing.
    func runBackfill(tool: Tool) async {
        guard let store else { return }
        let key = "jsonl_backfill_watermark_\(tool.rawValue)"
        let stored: String?
        var watermarkUnread = false
        do {
            if watermarkReadFailsForTesting { throw CocoaError(.fileReadUnknown) }
            stored = try await store.readSetting(key: key)
        } catch {
            stored = nil
            watermarkUnread = true
        }
        let watermark = stored.flatMap { Int($0) }
            .map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let sweepStart = clock()
        let cutoff = watermark ?? sweepStart.addingTimeInterval(-Self.backfillHorizon)
        let write: @Sendable ([TokenEvent]) async -> JSONLBackfillReader.WriteCounts? = { events in
            try? await store.backfillTokenEvents(events)
        }
        let summary: JSONLBackfillReader.Summary
        var catchUp = ZstCatchUp.done
        switch tool {
        case .claude: summary = await claudeLocal.backfillEvents(since: cutoff, write: write)
        case .codex:
            catchUp = await zstCatchUp(store: store, cutoff: cutoff, now: sweepStart,
                                       mayStart: !watermarkUnread)
            summary = await codexLocal.backfillEvents(
                since: cutoff, compressedSince: catchUp.cutoff, write: write)
        }
        // The record STEP_95 task 4 asks for: the one-off jump in the 30-day figures after this
        // ships must be explainable from the log rather than alarming.
        var metadata = ["first_run": watermark == nil ? "true" : "false",
                        "cutoff": "\(Int(cutoff.timeIntervalSince1970))",
                        "files": "\(summary.filesScanned)",
                        "vanished": "\(summary.filesVanished)",
                        "unreadable": "\(summary.filesUnreadable)",
                        "undecodable": "\(summary.filesUndecodable)",
                        "lines_over_limit": "\(summary.linesOverLimit)",
                        "writes_failed": "\(summary.writesFailed)",
                        "listing_failed": summary.listingFailed ? "true" : "false",
                        "complete": summary.complete ? "true" : "false",
                        "parsed": "\(summary.eventsParsed)",
                        "inserted": "\(summary.eventsInserted)",
                        "inserted_tokens": "\(summary.insertedTokens)",
                        "duration_s": "\(Int(Date().timeIntervalSince(sweepStart)))"]
        if let bound = catchUp.cutoff {
            metadata["compressed_catchup_cutoff"] = "\(Int(bound.timeIntervalSince1970))"
        }
        metadata["slices_not_text"] = "\(summary.slicesNotText)"
        Logger.info("JSONL backfill complete", component: tool == .claude
                        ? .claudeLocalAdapter : .codexLocalAdapter,
                    metadata: metadata)
        if case .pending(_, durable: true) = catchUp, summary.complete, !Task.isCancelled {
            try? await store.writeSetting(
                key: Self.zstCatchUpDoneKey, value: String(Int(sweepStart.timeIntervalSince1970)))
        }
        // The catch-up's range is computed from the watermark until its bound is stored: moving
        // the watermark first would narrow the range a retry reads.
        guard catchUp.keepsWatermark == false else { return }
        try? await store.writeSetting(
            key: key, value: String(Int(sweepStart.timeIntervalSince1970)))
    }

    /// Where the one-time read of compressed Codex sessions stands at a sweep.
    enum ZstCatchUp: Equatable {
        /// Done, or not a tool that has one.
        case done
        /// Not done: archives from `cutoff` are read. `durable` is false when the bound could
        /// not be stored, so the sweep records nothing that would narrow a retry.
        case pending(cutoff: Date, durable: Bool)
        /// Whether it is done, or from where, is not known (a settings read failed): archives in
        /// the routine range only, and nothing recorded.
        case unknown

        var cutoff: Date? {
            if case .pending(let cutoff, _) = self { return cutoff }
            return nil
        }

        /// True while a catch-up may still be owed but its bound is not stored.
        var keepsWatermark: Bool {
            switch self {
            case .done, .pending(_, durable: true): return false
            case .pending(_, durable: false), .unknown: return true
            }
        }
    }

    /// Set when the one-time read of compressed Codex sessions has finished with nothing
    /// transient in the way (docs/spec/storage.md).
    static let zstCatchUpDoneKey = "jsonl_zst_catchup_done_codex"
    /// The lower bound of that read, stored on its first attempt and used by every retry; left
    /// in place, unused, once the read is done.
    static let zstCatchUpCutoffKey = "jsonl_zst_catchup_cutoff_codex"

    /// The catch-up's state at this sweep. A bound already stored is used as it is. Otherwise
    /// the bound is set only when `mayStart` (the watermark it comes from was read, or is
    /// absent on a first install), and stored before the sweep.
    private func zstCatchUp(store: SQLiteStore, cutoff: Date, now: Date,
                            mayStart: Bool) async -> ZstCatchUp {
        let done: String?
        let kept: String?
        do {
            done = try await store.readSetting(key: Self.zstCatchUpDoneKey)
            kept = try await store.readSetting(key: Self.zstCatchUpCutoffKey)
        } catch {
            return .unknown
        }
        guard done == nil else { return .done }
        if let kept, let seconds = Int(kept) {
            return .pending(cutoff: Date(timeIntervalSince1970: TimeInterval(seconds)),
                            durable: true)
        }
        guard mayStart else { return .unknown }
        let bound = min(cutoff, now.addingTimeInterval(-Self.backfillHorizon))
        let stored = (try? await store.writeSetting(
            key: Self.zstCatchUpCutoffKey, value: String(Int(bound.timeIntervalSince1970)))) != nil
        return .pending(cutoff: bound, durable: stored)
    }

    /// The sessions a one-time repair may delete from: each read exactly once in this repair's
    /// own sweep, from its first byte to a clean end with no line skipped (docs/spec/local-usage.md,
    /// "The one-time repairs"). A damaged archive, a file gone or unreadable mid-sweep, a last
    /// record still being written, and a session id two files share give no such evidence.
    static func sessionsReadWhole(
        _ files: [JSONLBackfillReader.FileRead]
    ) -> [String: JSONLBackfillReader.FileRead] {
        var reads: [String: [JSONLBackfillReader.FileRead]] = [:]
        for file in files {
            reads[CodexLocalAdapter.sessionId(forFilePath: file.path), default: []].append(file)
        }
        var whole: [String: JSONLBackfillReader.FileRead] = [:]
        for (session, list) in reads where list.count == 1 && list[0].readWhole {
            whole[session] = list[0]
        }
        return whole
    }

    /// Whether a deleting repair may act on its sweep: not when a root could not be listed in
    /// full (a session id that looks unique may have another file there, holding the rows a
    /// deletion would judge) nor when the sweep was cancelled. The repair then deletes nothing
    /// and leaves its key unset, so the next launch runs it again.
    static func repairMayDelete(_ summary: JSONLBackfillReader.Summary, repair: String) -> Bool {
        guard summary.listingFailed || summary.cancelled || Task.isCancelled else { return true }
        Logger.warning("One-time repair deferred", component: .codexLocalAdapter,
                       metadata: ["repair": repair,
                                  "listing_failed": summary.listingFailed ? "true" : "false",
                                  "cancelled": summary.cancelled || Task.isCancelled
                                      ? "true" : "false"])
        return false
    }

    /// STEP_93's one-shot attribution enrichment (user ruling 2026-08-12): re-read the 90-day
    /// JSONL corpus and fill the v15 per-event `model`/`surface_bucket` columns on rows written
    /// before those columns existed — an UPDATE of the two new columns only, matched on
    /// `(tool, dedup_key)`, never touching a token quantity (REV-43). Claude's pass finishes
    /// with the placeholder-session repair: sessions renamed by a zero-token `<synthetic>` line
    /// take their last real model back.
    ///
    /// Gated on a completion stamp, not a watermark — the sweep covers a fixed horizon once;
    /// a crash before the stamp just re-runs it (each column fills only where NULL, so the
    /// re-run is free). Runs on the same single `.utility` task as the backfill, after it.
    private func runAttributionEnrichment(tool: Tool) async {
        guard let store else { return }
        let key = "jsonl_attribution_enrichment_done_\(tool.rawValue)"
        guard ((try? await store.readSetting(key: key)) ?? nil) == nil else { return }
        let sweepStart = Date()
        let cutoff = sweepStart.addingTimeInterval(-Self.backfillHorizon)
        let enriched = OSAllocatedUnfairLock(initialState: 0)
        let write: @Sendable ([TokenEvent]) async -> JSONLBackfillReader.WriteCounts? = { events in
            guard let updated = try? await store.enrichTokenEventAttribution(events) else {
                return nil
            }
            enriched.withLock { $0 += updated }
            // The reader's insert accounting is unused here; the sweep result we care about is
            // the update count accumulated above.
            return JSONLBackfillReader.WriteCounts(inserted: 0, insertedTokens: 0)
        }
        let summary: JSONLBackfillReader.Summary
        switch tool {
        case .claude: summary = await claudeLocal.backfillEvents(since: cutoff, write: write)
        case .codex: summary = await codexLocal.backfillEvents(since: cutoff, write: write)
        }
        let repaired = tool == .claude
            ? ((try? await store.repairPlaceholderSessionModels()) ?? 0) : 0
        // Same rationale as the backfill log: the displayed per-model rows move once, now, and
        // the log must make that explainable rather than alarming.
        Logger.info("Attribution enrichment complete", component: tool == .claude
                        ? .claudeLocalAdapter : .codexLocalAdapter,
                    metadata: ["files": "\(summary.filesScanned)",
                               "vanished": "\(summary.filesVanished)",
                               "parsed": "\(summary.eventsParsed)",
                               "rows_enriched": "\(enriched.withLock { $0 })",
                               "sessions_repaired": "\(repaired)",
                               "duration_s": "\(Int(Date().timeIntervalSince(sweepStart)))"])
        try? await store.writeSetting(
            key: key, value: String(Int(sweepStart.timeIntervalSince1970)))
    }

    /// STEP_94 (a)'s one-shot historical cleanup: the parser now drops a Codex turn whose
    /// cumulative `total_token_usage` has not advanced (a re-emission), but 92 of the corpus's
    /// 192 re-emissions were ingested before the rule existed, and no SQL can find them — the
    /// cumulative totals that expose them live only in the JSONL. So: re-parse the whole Codex
    /// tree (cutoff `.distantPast`, not the 90-day horizon — the residue reaches back to March,
    /// in files whose mtimes are far older than any watermark) collecting every dedup key a
    /// clean parse yields per session, then let the store delete rows whose key a clean parse
    /// no longer produces. Completion-stamped like the enrichment; the store method carries the
    /// safety bounds (near-now rows exempt, mass-deletion guard per session).
    func runCodexReEmissionCleanup() async {
        guard let store else { return }
        let key = "jsonl_reemission_cleanup_done_codex"
        guard ((try? await store.readSetting(key: key)) ?? nil) == nil else { return }
        let sweepStart = Date()
        let kept = OSAllocatedUnfairLock(initialState: [String: Set<String>]())
        let collect: @Sendable ([TokenEvent]) async -> JSONLBackfillReader.WriteCounts? = { events in
            kept.withLock { keptKeys in
                for event in events {
                    keptKeys[event.sessionId, default: []].insert(event.dedupKey)
                }
            }
            return JSONLBackfillReader.WriteCounts(inserted: 0, insertedTokens: 0)
        }
        let summary = await codexLocal.backfillEvents(since: .distantPast, write: collect)
        guard Self.repairMayDelete(summary, repair: "Re-emission cleanup") else { return }
        // Only a session read whole in this sweep can show that a stored row is a re-record.
        let whole = Self.sessionsReadWhole(summary.files)
        let deleted = (try? await store.reconcileCodexReEmissions(
            keptKeys: kept.withLock { $0 }.filter { whole[$0.key] != nil },
            olderThan: sweepStart.addingTimeInterval(-600))) ?? 0
        Logger.info("Re-emission cleanup complete", component: .codexLocalAdapter,
                    metadata: ["files": "\(summary.filesScanned)",
                               "parsed": "\(summary.eventsParsed)",
                               "deleted": "\(deleted)",
                               "duration_s": "\(Int(Date().timeIntervalSince(sweepStart)))"])
        try? await store.writeSetting(
            key: key, value: String(Int(sweepStart.timeIntervalSince1970)))
    }

    /// STEP_103's one-shot forked-history cleanup: the parser now drops a `token_count` event
    /// stamped within the fork window of a fork-marked `session_meta` line (inherited history —
    /// the parent thread's turns replayed into the fork's file), but 78 such rows were ingested
    /// before the rule existed and no SQL can find them: the fork marker and the timestamps
    /// that expose them live only in the JSONL. So: re-parse the whole Codex tree (cutoff
    /// `.distantPast` — the older case is six weeks back, far older than any watermark)
    /// collecting every dedup key a clean parse still yields, then hand the store **only the
    /// fork-marked sessions'** kept-sets to delete against.
    ///
    /// The kept-keys map is seeded from the sweep's own file reads — every fork-marked session
    /// read whole starts with an **empty** set — before the parse fills them in. The marker and
    /// the kept keys come from the same read of the same file, and a session not read whole in
    /// this sweep (`sessionsReadWhole`) is left alone. Seeding is load-bearing: the
    /// 2026-07-03 fork is a 100% phantom whose clean parse yields zero events, so an
    /// event-driven collection alone would never name it and its 32 rows would survive.
    /// Completion-stamped like its siblings; a crash before the stamp costs a free re-run
    /// (deleting already-deleted keys is a no-op).
    func runCodexForkedHistoryCleanup() async {
        guard let store else { return }
        let key = "jsonl_forked_history_cleanup_done_codex"
        guard ((try? await store.readSetting(key: key)) ?? nil) == nil else { return }
        let sweepStart = Date()
        let kept = OSAllocatedUnfairLock(initialState: [String: Set<String>]())
        let collect: @Sendable ([TokenEvent]) async -> JSONLBackfillReader.WriteCounts? = { events in
            kept.withLock { keptKeys in
                for event in events {
                    keptKeys[event.sessionId, default: []].insert(event.dedupKey)
                }
            }
            return JSONLBackfillReader.WriteCounts(inserted: 0, insertedTokens: 0)
        }
        let summary = await codexLocal.backfillEvents(since: .distantPast, write: collect)
        guard Self.repairMayDelete(summary, repair: "Forked-history cleanup") else { return }
        // The fork marker of each session read whole, from that same read's header.
        let markerIds = Self.sessionsReadWhole(summary.files)
            .filter { $0.value.header?.forkMarkerAt != nil }.map(\.key)
        let allKept = kept.withLock { $0 }
        var markerKept: [String: Set<String>] = [:]
        for id in markerIds { markerKept[id] = allKept[id] ?? [] }
        let deleted = (try? await store.reconcileForkedThreadHistory(
            keptKeys: markerKept,
            olderThan: sweepStart.addingTimeInterval(-600))) ?? (events: 0, sessions: 0)
        Logger.info("Forked-history cleanup complete", component: .codexLocalAdapter,
                    metadata: ["files": "\(summary.filesScanned)",
                               "parsed": "\(summary.eventsParsed)",
                               "marker_sessions": "\(markerIds.count)",
                               "deleted_events": "\(deleted.events)",
                               "deleted_sessions": "\(deleted.sessions)",
                               "duration_s": "\(Int(Date().timeIntervalSince(sweepStart)))"])
        try? await store.writeSetting(
            key: key, value: String(Int(sweepStart.timeIntervalSince1970)))
    }

    /// STEP_100's one-shot surface-attribution repair: re-read the Codex tree and rewrite the
    /// per-event/per-session `surface_bucket` where the corrected rule disagrees with what the
    /// old parser stored.
    ///
    /// The enrichment above cannot cover this — it fills NULLs, and these rows are populated with
    /// the wrong value. Before REV-63 every `("Codex Desktop", "vscode")` session was labelled
    /// `IDE extension` (the desktop app reports the VS Code shell's name for itself) and every
    /// subagent-spawned thread `Unknown`; since STEP_93 that verdict is stored per event, so the
    /// fix would otherwise reach only events ingested from launch onwards while the whole stored
    /// corpus kept telling a desktop-only user they had used an editor extension.
    ///
    /// **Cutoff `.distantPast`, like the re-emission cleanup and unlike the 90-day enrichment**:
    /// the mislabelled rows reach back to the start of the Codex corpus, in files whose mtimes
    /// are far older than any watermark. Completion-stamped, and the update is idempotent (it
    /// matches only rows that disagree), so a crash before the stamp costs a free re-run.
    ///
    /// Codex only. Claude's buckets come from `isSidechain`/`attributionAgent` on each line and
    /// were never affected by this defect, so a Claude pass would rewrite nothing.
    ///
    /// **Second generation, STEP_137 (REV-76 / D-95).** The rule moved again: a
    /// `thread_source: "subagent"` tag with no `parent_thread_id` is a top-level thread, not an
    /// unidentified helper, and the old reading had put 502.6M tokens of the user's own work under
    /// `Subagent · Unknown`. That is the same class of stored-verdict problem this sweep was built
    /// for, so the sweep is reused unchanged and only its completion stamp moves — the key carries
    /// a generation suffix, and the STEP_100 stamp on an existing install becomes a vestigial row.
    /// One sweep still covers both generations: it always re-parses with the *current* parser, so
    /// a machine that never ran the first repair gets both corrections in this pass, and a fresh
    /// install (nothing mislabelled to begin with) parses the tree once rather than twice.
    private func runCodexSurfaceAttributionRepair() async {
        guard let store else { return }
        let key = "jsonl_surface_repair_done_codex_d95"
        guard ((try? await store.readSetting(key: key)) ?? nil) == nil else { return }
        let sweepStart = Date()
        let repaired = OSAllocatedUnfairLock(initialState: 0)
        let write: @Sendable ([TokenEvent]) async -> JSONLBackfillReader.WriteCounts? = { events in
            guard let updated = try? await store.repairSurfaceAttribution(events) else { return nil }
            repaired.withLock { $0 += updated }
            // The reader's insert accounting is unused here (same as the enrichment): the result
            // that matters is the update count accumulated above.
            return JSONLBackfillReader.WriteCounts(inserted: 0, insertedTokens: 0)
        }
        let summary = await codexLocal.backfillEvents(since: .distantPast, write: write)
        // The §2.5b bar moves once, now, for the whole corpus — the log has to make that
        // explainable rather than alarming, exactly as the backfill and enrichment logs do.
        Logger.info("Surface attribution repair complete", component: .codexLocalAdapter,
                    metadata: ["files": "\(summary.filesScanned)",
                               "vanished": "\(summary.filesVanished)",
                               "parsed": "\(summary.eventsParsed)",
                               "rows_repaired": "\(repaired.withLock { $0 })",
                               "duration_s": "\(Int(Date().timeIntervalSince(sweepStart)))"])
        try? await store.writeSetting(
            key: key, value: String(Int(sweepStart.timeIntervalSince1970)))
    }

    /// The one-time pass that gives a tool's past sessions their account (decision record 0006),
    /// one per tool, each behind its own setting (`SQLiteStore.sessionOwnerPassKey(tool:)`).
    /// Sessions stored before the account was recorded have none, and a session whose events are
    /// all stored never passes through the token write again (its duplicates are skipped before
    /// the session row is touched), so the owner comes from this pass over every session file
    /// instead: a Codex file's first line, a Claude file's owner lines wherever they are. It
    /// ignores the backfill watermark, touches no token count, and sets an owner only where none
    /// is stored, so an interrupted pass simply runs again at the next launch. The completion
    /// setting is written only when every file was read or is gone, every root was listed and
    /// every owner stored; a file with no owner, or one gone from disk, leaves its sessions
    /// unassigned. When it finishes, the popover's local section and an open History window load
    /// again.
    func runSessionOwnerPass(tool: Tool) async {
        guard let store else { return }
        let key = SQLiteStore.sessionOwnerPassKey(tool: tool)
        guard ((try? await store.readSetting(key: key)) ?? nil) == nil else {
            await noteSessionOwnersAssigned(tool: tool)
            return
        }
        let passStart = Date()
        ownerPassRunning.insert(tool)
        localReadEpoch[tool, default: 0] += 1
        if holdsLocalRead(tool) {
            monthlyPassSpanned.insert(tool)
            // What is on screen was read with the narrower rule: the loading state replaces it
            // now, not at the next read.
            viewModel.applyDailyReport(tool: tool, .loading, now: clock())
            onOwnerPassHoldStarted?()
        }
        await whileOwnerPassRunsForTesting?(tool)
        let assigned = OSAllocatedUnfairLock(initialState: 0)
        let write: @Sendable ([String: AccountKey]) async -> Bool = { owners in
            guard let updated = try? await store.setSessionOwners(tool: tool, owners: owners)
            else { return false }
            assigned.withLock { $0 += updated }
            return true
        }
        let summary: SessionOwnerSummary
        let component: LogComponent
        switch tool {
        case .claude:
            summary = await claudeLocal.sessionOwners(write: write)
            component = .claudeLocalAdapter
        case .codex:
            summary = await codexLocal.sessionOwners(write: write)
            component = .codexLocalAdapter
        }
        Logger.info("Session owner pass finished", component: component,
                    metadata: ["files": "\(summary.filesScanned)",
                               "unreadable": "\(summary.filesUnreadable)",
                               "empty": "\(summary.filesEmpty)",
                               "gone": "\(summary.filesGone)",
                               "listing_failed": summary.listingFailed ? "true" : "false",
                               "stopped": summary.stopped ? "true" : "false",
                               "tagged": "\(summary.filesTagged)",
                               "sessions_assigned": "\(assigned.withLock { $0 })",
                               "complete": summary.complete ? "true" : "false",
                               "duration_s": "\(Int(Date().timeIntervalSince(passStart)))"])
        // Recorded first, so the reloads below read the sessions with no owner under the first
        // account. A completion that could not be written leaves them out until it is. The hold
        // lasts until every reader has learned it.
        if summary.complete, (try? await store.writeSetting(
            key: key, value: String(Int(passStart.timeIntervalSince1970)))) != nil {
            await noteSessionOwnersAssigned(tool: tool)
        }
        ownerPassRunning.remove(tool)
        localReadEpoch[tool, default: 0] += 1
        // A stored owner can name another account, which takes older rows out of the early
        // look: read again now, also while polling is on hold.
        if assigned.withLock({ $0 }) > 0 { onPlanCheckOwnersChanged?(tool) }
        guard summary.complete else {
            // Ended incomplete: the section shows what the existing rule gives, and a History
            // load that waited reads now.
            refreshDailyReport(tool, reason: "session-owners")
            onSessionOwnersAssigned?()
            return
        }
        refreshDailyReport(tool, reason: "session-owners")
        // The popover's local figures (the 7- and 30-day values among them) were computed
        // before these sessions had owners: computed again now from the reading on screen,
        // not at the next poll, which may be far off while polling is on hold.
        if lastSnapshot[tool] ?? restoredSnapshot[tool] != nil {
            await reevaluateFromCache(tool: tool, startedUnder: activation[tool])
        }
        onSessionOwnersAssigned?()
    }

    /// Reads again whether the live account is the tool's first identified account, after the
    /// read at launch or activation failed. On success every reader that holds the rule learns
    /// it; this poll's figures and its day report are then computed with it.
    private func lookUpFirstAccountAgain(tool: Tool, account: AccountKey) async {
        guard let store,
              let first = try? await store.isFirstIdentifiedAccount(tool: tool, account: account),
              liveAccount[tool] == account else { return }
        liveIsFirstAccount[tool] = first
        await offMachine.setFirstAccount(first, tool: tool, account: account)
        await attribution?.setLiveAccount(tool: tool, account: account, firstAccount: first)
    }

    /// The tool's one-time pass is recorded as complete: every reader that holds the rule
    /// learns it.
    private func noteSessionOwnersAssigned(tool: Tool) async {
        sessionOwnersAssigned.insert(tool)
        await attribution?.setSessionOwnersAssigned(tool: tool)
        await offMachine.setSessionOwnersAssigned(tool: tool)
    }

    /// Registers the attribution engine's notices: every flush for the turn-boundary alignment,
    /// every committed flush for the History window, whatever it changed in memory.
    private func observeLocalWrites(_ attribution: AttributionEngine) async {
        await attribution.setActivityObserver { [weak self] tool, at in
            Task { @MainActor in self?.handleLocalActivity(tool: tool, at: at) }
        }
        await attribution.setStoredObserver { [weak self] _ in
            Task { @MainActor in self?.onHistoryRecordsChanged?() }
        }
    }

    /// The local watchers alone, as `start` runs them, with nothing polled. Tests only.
    func startLocalWatchersForTesting() async {
        guard let attribution else { return }
        await observeLocalWrites(attribution)
        await attribution.start()
    }

    private func handleLocalActivity(tool: Tool, at latestEventAt: Date) {
        guard let delay = alignment[tool]!.activityObserved(now: Date(),
                                                            latestEventAt: latestEventAt)
        else { return }
        alignmentTimers[tool]?.cancel()
        alignmentTimers[tool] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            fireAlignmentPoll(tool: tool)
        }
    }

    /// The quiet stretch survived. Cancels only the sleeper — the loop iterates into an immediate
    /// `pollOnce` — exactly as the JSONL tripwire and `wakeRefresh` do; a poll is never awaited on
    /// this path (MainActor serialization). The floor is the shared ladder-aware one, so nothing
    /// fires while the transient 429 ladder is elevated.
    private func fireAlignmentPoll(tool: Tool) {
        alignmentTimers[tool] = nil
        let now = Date()
        // STEP_168: a pending advertised cooldown outranks the alignment cap — the fire is not
        // spent, so the policy re-arms on the next flush once the hold has passed.
        if heldByCooldown(tool: tool, trigger: "alignment", now: now) { return }
        guard alignment[tool]!.fire(now: now,
                                    lastPollAt: lastPollTime(tool),
                                    floor: pollFloor(tool: tool, now: now)) else { return }
        Logger.info("Turn-boundary alignment poll", component: .pollEngine,
                    metadata: ["tool": tool.rawValue,
                               "fires_this_window": "\(alignment[tool]!.firesSpentThisWindow)"])
        sleepers[tool]?.cancel()
    }

    /// §13.1 Trigger 2 — a meaningful JSONL delta (subagent/surface change, burn-tier crossing,
    /// or quota-429) re-evaluates state between polls against the *cached* snapshot plus fresh
    /// local signals. Debounced 5s adapter-side; `.jsonlDelta` never refreshes the §9.3 TTL
    /// clock, so this cannot keep stale account data alive.
    private func handleLocalDelta(_ signal: LocalDeltaSignal) async {
        let tool = signal.tool
        // An evaluation that began on one account must not land on another.
        let startedUnder = activation[tool]
        // JSONL tripwire (§9.2, STEP_38): the first delta after an idle stretch cancels this
        // tool's sleeper — the loop iterates into an immediate poll, so fresh account data lands
        // seconds after the first turn of a session. Same mechanism as `wakeRefresh`, same 45s
        // floor (against the restored poll clock before the first in-process poll, so a burst of
        // flushes — or a launch mid-session — cannot hammer the endpoint or defeat R33-5).
        // STEP_168: gated before the policy so a held trip is not consumed — the tester's log
        // shows tripwire polls fired into a one-hour countdown and refused every time.
        if heldByCooldown(tool: tool, trigger: "tripwire", now: Date()) {
            // The delta is still recorded below; only the poll is withheld.
        } else if tripwire[tool]!.deltaArrived(now: Date(), lastPollAt: lastPollTime(tool)) {
            Logger.info("JSONL tripwire — immediate poll", component: .pollEngine,
                        metadata: ["tool": tool.rawValue])
            sleepers[tool]?.cancel()
        }
        await writeQuota429Events(signal)
        guard let state = await reevaluateFromCache(tool: tool, startedUnder: startedUnder)
        else { return }
        Logger.debug("JSONL delta evaluated", component: .pollEngine,
                     metadata: ["tool": tool.rawValue, "state": state.rawValue,
                                "surface": "\(signal.surfaceBucketChanged)",
                                "subagent": "\(signal.subagentCountChanged)",
                                "burn_tier": "\(signal.burnTierCrossed)",
                                "quota_429s": "\(signal.quota429Observations.count)"])
        // STEP_177: local ingestion landed — refresh the day's report (coalesced).
        refreshDailyReport(tool, reason: "jsonl")
    }

    /// Evaluates `tool` again against the cached reading with fresh local figures, and redraws
    /// it. Used by a meaningful JSONL delta and after past sessions got their owners. Returns
    /// the evaluated state, or nil when the account moved and nothing was drawn.
    @discardableResult
    private func reevaluateFromCache(tool: Tool, startedUnder: Int?) async -> AppState? {
        // A switch is being published: the engines are part old account, part new. The poll that
        // is switching draws the new account itself, so this evaluation is skipped.
        guard !publishing.contains(tool), activation[tool] == startedUnder else { return nil }

        // Before any live success the launch-restored snapshot backs delta evaluations (R33-4) —
        // without it a JSONL delta would classify from a nil snapshot and wipe a restored block.
        let cached = lastSnapshot[tool] ?? restoredSnapshot[tool]
        // The reading this redraw is for: it is drawn only while that reading is on screen.
        let captured = published[tool]
        // One table set and one instant for the forecast and its shadow row — see `pollOnceInner`.
        let blendTables = shadowTables[tool] ?? .empty
        let forecastAt = Date()
        let forecastResult: Forecast
        if let cached {
            forecastResult = await forecast.forecast(for: cached, tables: blendTables,
                                                     now: forecastAt)
        } else {
            forecastResult = Forecast(tool: tool, tier: .unknown, runwayMinutes: nil,
                                      burnRatePerMin: nil, isEstimate: false, pollCount: 0)
        }
        let shortDelta = await forecast.utilDelta(for: tool, overSeconds: 120)
        let twoPollDelta = await forecast.utilDeltaLast2Polls(for: tool)
        let localTokens = localReadPartial(tool)
            ? nil : await attribution?.localTokensLast2Min(for: tool)
        let windowStart = cached?.primaryWindowStart
        let now = Date()
        // Rank 6's input (STEP_189) — see `pollOnceInner`: bounded on this evaluation's clock, so
        // a JSONL delta long after the spike re-asserts nothing.
        let fastBurnDelta = await forecast.utilDeltaLast2Polls(
            for: tool, withinSeconds: ForecastEngine.fastBurnMaxPollGap, now: now)
        // The day grain and anchor are recomputed here, not inherited: a delta re-render must not
        // revert the §2.5a grain to the 5-hour window (nor re-anchor its rows to a rolling `now−5h`)
        // between polls — on the monthly layout there is no window to fall back on (REV-47 §2.4),
        // and on windowed Codex the fallback is a decision about the *cached* snapshot's window
        // (REV-49 §2.3). Cheap: already-existing session-count reads.
        let isMonthlyLayout = cached?.monthlyLimit != nil
        // The idle retrospective anchor is recomputed here for the same reason (REV-82 —
        // STEP_151): without it a delta re-render on a fresh null window re-anchored the rows to a
        // rolling `now−5h` and the header flipped back to the live grain between polls.
        let lastActiveWindow: DateInterval? =
            (cached != nil && cached?.primaryResetsAt == nil && cached?.monthlyLimit == nil)
            ? (try? await store?.lastActiveWindow(
                tool: tool, now: now, owner: .some(cached?.accountKey))) ?? nil
            : nil
        let (localDay, localDayAnchor) = await localDayGrain(
            tool: tool, isMonthlyLayout: isMonthlyLayout,
            windowConfirmed: cached?.primaryResetsAt != nil,
            hasRetrospective: Self.retrospectiveAvailable(cached, lastActiveWindow),
            now: now)
        let local = await attribution?.attribution(
            for: tool, windowStart: localDayAnchor ?? lastActiveWindow?.start ?? windowStart)
        // Helper buckets are not surfaces (D-99). `surfaceShares` mixes real surfaces with
        // `Subagent · …` threads, and a helper *runs inside* the surface that spawned it — so
        // counting the raw list read one Codex Desktop plus its own subagents as concurrent
        // surfaces and held §13 rule 8 on. Split once, here, and hand the engines the same
        // definition `DisplayFormatter` names from — the recency-filtered `activeSurfaces(now:)`
        // since STEP_192, as in `pollOnceInner`.
        // While the tool's owner pass runs the local read is partial (`holdsLocalRead`).
        let localInputs = localReadPartial(tool) ? nil : local
        let activeSurfaces = SurfaceWorkSplit(localInputs?.surfaceShares ?? [])
            .activeSurfaces(now: now)
        let adapter = tool == .claude ? claude : codex
        let health = await adapter.health
        let inputs = StateInputs(tool: tool, snapshot: cached, health: health,
                                 forecast: forecastResult, trigger: .jsonlDelta, now: now,
                                 fastBurnDelta: fastBurnDelta,
                                 utilDeltaLast2Polls: twoPollDelta,
                                 localTokensLast2Min: localTokens,
                                 activeSurfaceBucketCount: activeSurfaces.count,
                                 subagentCount: localInputs?.subagentCount ?? 0,
                                 lastLocalActivityAt: await localActivityAt(tool, local))
        guard activation[tool] == startedUnder else { return nil }
        let evaluation = await stateEngine.evaluate(inputs)
        let state = evaluation.state
        // §11.5 shadow (STEP_190). No table refresh here — a JSONL delta is not a window boundary,
        // and the poll path owns that trigger. The shadow's own recency bound is what keeps a delta
        // arriving long after the last poll from re-asserting a stale reading.
        var shadow: ShadowForecast?
        if let cached {
            shadow = await forecast.shadow(for: cached, tables: blendTables, now: forecastAt)
        }
        // Before the recorder is advanced and a row is written: not for an account that is no
        // longer the live one.
        guard activation[tool] == startedUnder else { return nil }
        await logForecast(tool: tool, snapshot: cached, forecast: forecastResult,
                          evaluation: evaluation, shadow: shadow, now: now)
        // Path-1 notification for a delta-driven transition (e.g. JSONL-observed over-quota)
        // fires immediately through the same arbitration entry point — no poll signal here, so
        // the transition is the only candidate (STEP_28).
        guard activation[tool] == startedUnder else { return nil }
        await notificationEngine.evaluateCycle(change: evaluation.change, signal: nil, now: now)
        // Checked again at the display write: nothing computed for one account is drawn for
        // another.
        guard activation[tool] == startedUnder else { return nil }
        // Refresh the popover with the delta-driven result. `recordsPoll: false` — this is
        // cached account data; the footer's staleness clock must reflect real polls only.
        // A tool already showing the stale (past-TTL) render stays on the stale path so the
        // delta refreshes the local rows without stripping the "as of" marker (STEP_32).
        if let cached {
            await beforeCachedRedrawForTesting?(tool)
            // Another reading reached the screen meanwhile (or a poll in progress assigned the
            // snapshot): that reading drew itself, and this one is not put back over it.
            guard activation[tool] == startedUnder,
                  redrawStillBound(tool, captured: captured, snapshot: cached) else { return state }
            if staleShown[tool] != nil, let asOf = lastSuccessAt[tool] ?? restoredAt[tool] {
                staleShown[tool] = state
                // Drawn at the clock of this hand-over: `now` stays the evaluation's.
                viewModel.applyCached(tool: tool, state: state, snapshot: cached, asOf: asOf,
                                      localAttribution: local, freezeReason: health, now: clock())
            } else {
                // A JSONL delta between polls carries no fresh account utilization, so no new
                // usage may be invented — but the recompute may legitimately *improve*: the
                // landed turn's tokens or elapsed guard time can settle a pending interval
                // (REV-53 — STEP_76). `current(for:)` re-walks the window read-only.
                let windowAttribution = localReadPartial(tool)
                    ? nil : await offMachine.current(for: tool)
                // Same discipline for the monthly split: `current(for:)` is the non-advancing
                // read (STEP_65), so the cumulative rows keep rendering between polls without a
                // meter delta being attributed to an interval nothing measured.
                var monthlySplit: MonthlyAttribution?
                var monthlyRate: Double?
                if isMonthlyLayout {
                    monthlySplit = await monthlyAttribution.current(for: tool)
                    // The trailing rate is a pure function of already-persisted snapshots, so
                    // recomputing it here returns the same answer the last poll produced rather
                    // than blinking the `$/hr` row to `—` between polls.
                    let samples = ((try? await store?.readMonthlyUsedSamples(
                        tool: tool, since: now.addingTimeInterval(-3_900),
                        owner: .some(cached.accountKey))) ?? nil) ?? []
                    monthlyRate = MonthlySpendRate.compute(samples: samples)
                }
                // The reads above suspended: the account, or the reading on screen, may have
                // changed under them.
                guard activation[tool] == startedUnder else { return nil }
                guard redrawStillBound(tool, captured: captured, snapshot: cached) else {
                    return state
                }
                viewModel.apply(tool: tool, snapshot: cached, forecast: forecastResult,
                                state: state, localAttribution: localInputs,
                                offMachine: windowAttribution,
                                fastBurnDelta: fastBurnDelta,
                                moneyGlyph: evaluation.moneyGlyph,
                                lastActiveWindow: lastActiveWindow,
                                monthlyAttribution: monthlySplit,
                                monthlyRatePerHour: monthlyRate,
                                localDay: localDay, now: clock(), recordsPoll: false)
            }
            onCachedRedrawForTesting?(tool, local)
        }
        return state
    }

    /// The local sections' day grain and their attribution anchor. `(nil, nil)` means "keep the
    /// 5-hour grammar" — the confirmed reset-anchored window — and is what the formatter reads to
    /// pick both section titles, so grain and anchor can never disagree.
    ///
    /// Two ways to land on a day: the **monthly layout** (REV-47 §2.4 — STEP_65; REV-48 §2.4 —
    /// STEP_67), which has no window to anchor on — local midnight while today has sessions,
    /// yesterday's midnight when today is quiet (the recap gate *is* "no events since midnight", so
    /// the open-ended `since:` is uncontaminated), `.none` when both days are quiet; and **windowed
    /// Codex with an unconfirmed window start and no window to recap** (REV-49 §2.3 — STEP_69),
    /// where local midnight supersedes the §3.3 session-meta guess as these sections' anchor. The
    /// latter is always `.today`, never yesterday: with a prior 5-hour window on record the idle
    /// "last window" retrospective (REV-82 — STEP_151, taking up REV-49 §2.4's deferral) wins
    /// instead — `hasRetrospective` — and the anchor falls through to `lastActiveWindow`, exactly
    /// as on Claude.
    ///
    /// Shared by the poll path and the JSONL-delta re-render so the two can never disagree about
    /// which day is being shown. `sessionCount` reads the live account's own sessions.
    /// Whether the idle "last window" retrospective can fire for this snapshot (REV-82 — STEP_151).
    /// Beyond a prior window on record it needs the current window to be the **5-hour** width:
    /// `quota_series` persists no width, so `lastActiveWindow`'s span is five hours by construction
    /// and would misname a 30-day Free/Go window. On Claude the width is always five hours (REV-80),
    /// so this changes nothing there. The display-side gate (`primaryWindowIsUnanchored`, fresh
    /// only) lives in `DisplayFormatter`; this decides only whether "today" yields the anchor.
    private static func retrospectiveAvailable(_ snapshot: QuotaSnapshot?,
                                               _ lastActiveWindow: DateInterval?) -> Bool {
        lastActiveWindow != nil && snapshot?.primaryWindowSeconds == 18_000
    }

    private func localDayGrain(tool: Tool, isMonthlyLayout: Bool, windowConfirmed: Bool,
                               hasRetrospective: Bool, now: Date) async -> (LocalDayGrain?, Date?) {
        let midnight = Calendar.current.startOfDay(for: now)
        guard isMonthlyLayout else {
            guard tool == .codex, !windowConfirmed, !hasRetrospective else { return (nil, nil) }
            return (.today, midnight)
        }
        // The live account's own sessions only (decision record 0006): another account's work
        // must not choose which day this account's section shows.
        let owner = AccountKey.localOwner(live: liveAccount[tool],
                                          firstAccount: liveIsFirstAccount[tool] ?? false,
                                          ownersAssigned: sessionOwnersAssigned.contains(tool))
        let todaySessions = ((try? await store?.sessionCount(tool: tool, since: midnight,
                                                             owner: owner)) ?? nil) ?? 0
        if todaySessions > 0 { return (.today, midnight) }
        let yesterdayMidnight = midnight.addingTimeInterval(-86_400)
        let yesterdaySessions = ((try? await store?.sessionCount(
            tool: tool, since: yesterdayMidnight, owner: owner)) ?? nil) ?? 0
        if yesterdaySessions > 0 { return (.yesterday, yesterdayMidnight) }
        return (LocalDayGrain.none, midnight)
    }

    /// §17.1 (STEP_51): one `forecast_log` row when the tool's 300s sample clock has elapsed or
    /// this evaluation produced a transition — called after every §13 evaluation. `guard let
    /// store` first so a store-less run never advances the clock; `try?` because a failed write
    /// (logged WARN in the store) must never block the evaluation path.
    ///
    /// `shadow` (STEP_190) is supplied by the two paths that hold a live account reading and a real
    /// engine forecast. The launch-restore and staleness paths pass nothing on purpose: their
    /// `Forecast` is a hand-built placeholder or a reading the app is already calling stale, and
    /// pairing a live shadow with a non-prediction would give STEP_191 a pair it cannot grade.
    private func logForecast(tool: Tool, snapshot: QuotaSnapshot?, forecast: Forecast,
                             evaluation: StateEvaluation, shadow: ShadowForecast? = nil,
                             now: Date) async {
        guard let store,
              var entry = forecastLog.entry(tool: tool, snapshot: snapshot, forecast: forecast,
                                            evaluation: evaluation, shadow: shadow, now: now)
        else { return }
        entry.accountKey = snapshot?.accountKey
        try? await store.writeForecastLog(entry)
    }

    /// Rebuilds one tool's §11.5 tables from `quota_series` + `forecast_log` (STEP_190).
    ///
    /// Called at launch and **on window close** — the anchor the tables were built under having
    /// moved — so the read runs about once per quota window, never per poll. Detection is by
    /// comparing anchors here rather than by subscribing to `StateEngine.windowResets`, whose one
    /// consumer is `NotificationEngine`: the coordinator already holds both anchors, and a second
    /// subscriber on that stream would be a new failure mode for no new information.
    ///
    /// Coalesced per tool. A failed read leaves the previous tables in place — the same
    /// failed-is-not-empty rule STEP_177 set for the daily report — because falling back to the
    /// prior on a transient SQLite error would silently change what gets logged.
    private func refreshShadowTables(_ tool: Tool, anchor: Date?, reason: String) {
        guard let store, !shadowRefreshInFlight.contains(tool) else { return }
        shadowRefreshInFlight.insert(tool)
        let startedUnder = activation[tool]
        let owner = liveAccount[tool]
        let task = Task(priority: .utility) { [weak self] in
            // A rebuild that a switch overtook no longer holds the slot: the switch freed it so
            // the new account's own rebuild could start.
            defer {
                if let self, self.activation[tool] == startedUnder {
                    self.shadowRefreshInFlight.remove(tool)
                }
                self?.afterShadowRebuildForTesting?()
            }
            let now = Date()
            let since = now.addingTimeInterval(-ShadowPolicy.trainingLookback)
            // Trained on the live account's own rows only.
            guard let points = try? await store.quotaSeriesRange(
                    tool: tool, since: since, until: now, owner: .some(owner)),
                  let exposures = try? await store.forecastLogWindowExposure(
                    tool: tool, since: since, until: now, owner: .some(owner))
            else {
                Logger.debug("Shadow tables read failed — keeping previous",
                             component: .forecastEngine, metadata: ["tool": tool.rawValue])
                return
            }
            let tables = ShadowTablesReader.build(tool: tool, points: points,
                                                  exposures: exposures, now: now)
            await self?.beforeShadowAdoptForTesting?()
            guard let self, self.adoptShadowTables(tables, tool: tool, anchor: anchor,
                                                   startedUnder: startedUnder) else { return }
            Logger.info("Shadow tables rebuilt", component: .forecastEngine,
                        metadata: ["tool": tool.rawValue, "reason": reason,
                                   "windows": "\(tables.completedWindows)",
                                   "origins": "\(tables.originCount)"])
        }
        tasks.append(task)
    }

    /// Takes freshly built tables, unless the tool's account changed since the build began:
    /// tables trained while another account was live are not this account's. Returns whether
    /// they were taken.
    func adoptShadowTables(_ tables: ShadowTables, tool: Tool, anchor: Date?,
                           startedUnder: Int?) -> Bool {
        guard activation[tool] == startedUnder else { return false }
        shadowTables[tool] = tables
        shadowTablesBuilt.insert(tool)
        shadowTablesAnchor[tool] = anchor
        return true
    }

    /// Rebuilds the tables when this poll's window is not the one they were built under — the
    /// "on window close" trigger of §11.5. The first poll of a process always rebuilds, which is
    /// the "at launch" half; after that a rebuild costs one thirty-day read per window rollover.
    private func refreshShadowTablesIfWindowMoved(_ tool: Tool, anchor: Date?) {
        let built = shadowTablesBuilt.contains(tool)
        let known = shadowTablesAnchor[tool]
        let moved: Bool
        switch (built, known, anchor) {
        case (false, _, _): moved = true                       // the launch build
        case let (true, old?, new?):
            moved = abs(new.timeIntervalSince(old)) > QuotaSnapshot.resetJitterTolerance
        case (true, nil, .some): moved = true                  // built while idle; a window opened
        case (true, _, nil): moved = false                     // a null window ends nothing
        }
        guard moved else { return }
        refreshShadowTables(tool, anchor: anchor, reason: built ? "window_close" : "launch")
    }

    /// The limit events that belong to the live account: those whose own session names it as
    /// its owner, for either tool. A session with no owner gives none under any identified
    /// account, the first included: its limit cannot be told to be this account's. With no
    /// identified account live (none proven yet, or the "account not identified" mode) all of
    /// them, as before accounts were tracked.
    static func limitEvents(_ observations: [Quota429Observation],
                            live: AccountKey?) -> [Quota429Observation] {
        guard let owner = AccountKey.localOwner(live: live, firstAccount: false,
                                                ownersAssigned: false) else { return observations }
        return observations.filter { $0.accountKey == owner.account }
    }

    /// §9.4 — joins JSONL quota-429 observations with poll-side context (utilization%,
    /// plan_type) into `quota_limit_events`, the self-learning ceiling's input. Working
    /// assumption: attributed to the 5-hour window — JSONL carries no window discriminator
    /// (noted in STEP_26). Skipped without a successful poll: utilization at the limit is
    /// unknown, and a row without it would poison the ceiling estimate.
    private func writeQuota429Events(_ signal: LocalDeltaSignal) async {
        guard !signal.quota429Observations.isEmpty, let store else { return }
        let tool = signal.tool
        guard let snapshot = lastSnapshot[tool], let util = snapshot.primaryUsedPct else {
            Logger.debug("Quota 429 observed without poll context — not recorded",
                         component: .pollEngine, metadata: ["tool": tool.rawValue])
            return
        }
        // The reading, the live account and the writes are one account's: work that an account
        // change overtakes is dropped, never joined to the next account's reading.
        let startedUnder = activation[tool]
        let live = liveAccount[tool]
        // The store applies the §9.4 plausibility floor (STEP_80) and reports what it accepted, so
        // this line counts writes rather than observations — a sub-floor observation used to log
        // "recorded" for a row that was never written.
        // A session's limit event says something about the account that session ran under. For
        // an identified live account only its own sessions' events are kept: one from another
        // account's session, or from a file with no tag, would be joined to the wrong reading.
        // Each by the account the store keeps for its session, which wins over the one its file
        // names: the stored owner is never replaced.
        let sessions = Set(signal.quota429Observations.compactMap(\.sessionId))
        // A lookup that failed leaves out every event of a known session this round.
        let stored = try? await store.storedSessionOwners(tool: tool, sessionIds: sessions)
        let resolved = signal.quota429Observations.compactMap { observation -> Quota429Observation? in
            guard let session = observation.sessionId else { return observation }
            guard let stored else { return nil }
            return stored[session].map(observation.owned(by:)) ?? observation
        }
        await afterQuota429LookupForTesting?()
        guard activation[tool] == startedUnder else { return }
        let observations = Self.limitEvents(resolved, live: live)
        var recorded = 0
        for observation in observations {
            guard activation[tool] == startedUnder else { break }
            let written = (try? await store.writeQuotaLimitEvent(
                tool: tool, timestamp: observation.observedAt, utilizationPct: util,
                windowType: .fiveHour, sourceFile: observation.sourceFile,
                planType: snapshot.planType ?? "", account: snapshot.accountKey)) ?? false
            if written { recorded += 1 }
        }
        Logger.info("Quota 429 observed", component: .pollEngine,
                    metadata: ["tool": tool.rawValue,
                               "recorded": "\(recorded)",
                               "discarded": "\(signal.quota429Observations.count - recorded)",
                               "util": "\(Int(util))%"])
    }

    /// §9.5 — endpoint per tool, unless the 429 names its own (the Claude profile, read to prove
    /// a new token's owner): a Claude 429 comes from the OAuth usage endpoint; a *surfaced*
    /// Codex 429 means the wham leg 429'd (an RPC 429 falls through to wham inside
    /// `CodexAccountAdapter` and only counts when wham also 429s — §9.3 Codex rule). An RPC 429
    /// rescued by a wham success is a successful poll and is not persisted; `"rpc"` stays
    /// reserved for a future per-leg report.
    private func writePollHealthEvent(tool: Tool, retryAfter: Int,
                                      step: PollBackoffPolicy.RateLimitStep,
                                      details: RateLimit429Details?) async {
        guard let store else { return }
        let endpoint: PollHealthEndpoint = details?.endpoint
            ?? (tool == .claude ? .oauthUsage : .whamUsage)
        // Copy the last-good account context onto the row now (§9.5 — R31-4): `poll_snapshots`
        // retains only 2h, so it cannot be joined at read time. Before the first success of this
        // process the launch-restored snapshot stands in (R33-3) — the columns came back null on
        // every post-relaunch 429 in the REV-33 incident, which is exactly when they matter.
        let last = lastSnapshot[tool] ?? restoredSnapshot[tool]
        try? await store.writePollHealthEvent(
            tool: tool, endpoint: endpoint, retryAfterSeconds: retryAfter,
            consecutiveCount: step.consecutiveCount, baseIntervalAtTime: step.baseIntervalAtTime,
            details: details,
            lastPrimaryUsedPct: last?.primaryUsedPct,
            lastSecondaryUsedPct: last?.secondaryUsedPct,
            lastPrimaryResetsAt: last?.primaryResetsAt,
            lastExtraUsageEnabled: last?.extraUsage?.isEnabled,
            nullWindowSource: last?.nullWindowSource)
    }

    /// §9.5/§9.1 — one `credential_expired` forensic row per gated (or reclassified) poll (REV-41,
    /// STEP_48). Records the *current, unchanged* ladder state (this class never advances it) and
    /// the last-good account context, copied at write time (§9.5 — poll_snapshots retains 2h).
    /// `retry_after_seconds` is written NULL by the store; a reclassified 429's countdown is
    /// preserved inside `details.headers`. Claude-only (Codex has a different auth posture and is
    /// out of scope, §8.0.1). The endpoint is the OAuth usage leg unless the details name another:
    /// a profile 429 reclassified as expiry is the profile's.
    private func writeCredentialExpiredHealthEvent(tool: Tool,
                                                   details: RateLimit429Details?) async {
        guard let store else { return }
        let last = lastSnapshot[tool] ?? restoredSnapshot[tool]
        try? await store.writeCredentialExpiredEvent(
            tool: tool, endpoint: details?.endpoint ?? .oauthUsage,
            consecutiveCount: backoff[tool]!.consecutive429s,
            baseIntervalAtTime: Int(backoff[tool]!.steadyDelay(now: Date())),
            details: details,
            lastPrimaryUsedPct: last?.primaryUsedPct,
            lastSecondaryUsedPct: last?.secondaryUsedPct,
            lastPrimaryResetsAt: last?.primaryResetsAt,
            lastExtraUsageEnabled: last?.extraUsage?.isEnabled,
            nullWindowSource: last?.nullWindowSource)
    }

    /// Starts the 30-min retention loop once, after the first poll completes (§17.2).
    private func startRetentionIfNeeded() {
        guard !retentionStarted, let retention else { return }
        retentionStarted = true
        tasks.append(Task { await retention.start() })
    }
}
