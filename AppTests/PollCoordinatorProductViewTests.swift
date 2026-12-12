import XCTest
@testable import KvotarCore
import ClaudeAdapter
import CodexAdapter
import KvotarUI

/// The usage breakdown's product view through the coordinator: each published reading's products
/// resolved with its spans from a real store, kept across a span refresh only while their
/// evidence fits, retried once per external read request under two guards, and the hidden
/// setting read at launch, after every poll and at every read request
/// (docs/spec/usage-breakdown.md, "By product", "The off switch"). Everything is synthetic:
/// scripted readings, a database in a temporary folder, no real session file.
@MainActor
final class PollCoordinatorProductViewTests: XCTestCase {

    // MARK: Doubles

    /// Also a history reader: `bound` stands for the adapter's proof of a live reading, which
    /// Codex's `Last week` needs before it shows anything of a finished week.
    private actor ScriptedAdapter: AccountAdapter, CodexHistoryReading {
        private var script: [Result<QuotaSnapshot, Error>] = []
        private var bound = false
        func setBound(_ value: Bool) { bound = value }
        func historyBindingSerial(for account: AccountKey) async -> Int? { bound ? 1 : nil }
        func fetchWeeklyHistory(serial: Int) async -> CodexHistoryFetch {
            CodexHistoryFetch(outcome: .discarded(reason: "unsupported"), stillValid: { false })
        }
        func signInChanges() async -> Int { 0 }
        func historyBindingProof(for account: AccountKey) async -> CodexHistoryProof? {
            bound ? CodexHistoryProof(serial: 1, signInChanges: 0) : nil
        }
        func historySignInIsPlain() async -> Bool { true }
        func historySignInCheck() async -> @Sendable () -> Bool { { true } }
        func enqueue(_ snapshot: QuotaSnapshot) { script.append(.success(snapshot)) }
        func enqueue(error: Error) { script.append(.failure(error)) }
        func fetchQuotaSnapshot() async throws -> QuotaSnapshot {
            guard !script.isEmpty else { throw AccountAdapterError.setupRequired }
            return try script.removeFirst().get()
        }
        var health: AdapterHealth { get async { .healthy } }
        func credentialChanged() async -> Bool { false }
        var claudeAppConnection: ClaudeAppConnection? { nil }
        func connectClaudeApp() async {}
    }

    private final class SilentPresenter: NotificationPresenter, @unchecked Sendable {
        func present(_ decision: NotificationDecision) async {}
    }

    // MARK: Fixture

    private var directory: URL!
    private var store: SQLiteStore!
    private var claude: ScriptedAdapter!
    private var codex: ScriptedAdapter!
    private var viewModel: AppViewModel!
    private var coordinator: PollCoordinator!

    private let alice = AccountKey(rawValue: String(repeating: "a1", count: 32))
    private var personal: AccountKey {
        .identified(tool: .codex, userId: "user-synthetic-0001",
                    workspaceId: "00000000-0000-4000-8000-0000000000a1")
    }
    /// Whole seconds, so the store's epochs and the readings agree.
    private let base = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    private var weeklyReset: Date { base.addingTimeInterval(3 * 86_400) }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-products-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try SQLiteStore(path: directory.appendingPathComponent("kvotar.sqlite").path)
        claude = ScriptedAdapter()
        codex = ScriptedAdapter()
        viewModel = AppViewModel()
        coordinator = makeCoordinator(viewModel: viewModel)
        viewModel.onReadingSpansExpired = { [weak coordinator] tool, reading in
            coordinator?.refreshReadingSpans(tool, reading: reading)
        }
    }

    override func tearDown() async throws {
        SQLiteStore.faultForTesting = nil
        coordinator = nil
        store = nil
        Self.used.append(directory)
    }

    private static var used: [URL] = []

    override class func tearDown() {
        MainActor.assumeIsolated {
            for directory in used { try? FileManager.default.removeItem(at: directory) }
            used.removeAll()
        }
        super.tearDown()
    }

    private func makeCoordinator(viewModel: AppViewModel) -> PollCoordinator {
        let sessions = directory.appendingPathComponent("sessions")
        return PollCoordinator(
            viewModel: viewModel, store: store, notificationPresenter: SilentPresenter(),
            claude: claude, codex: codex, codexRPC: CodexRPCClient(),
            claudeLocal: ClaudeLocalAdapter(root: sessions),
            codexLocal: CodexLocalAdapter(
                roots: [sessions],
                metadataReader: CodexSQLiteMetadataReader(
                    statePath: directory.appendingPathComponent("state.sqlite"),
                    goalsPath: directory.appendingPathComponent("goals.sqlite"))))
    }

    private func split(_ names: [String], limit: Double = 20,
                       asOf: TimeInterval = -600) -> WeeklySplit {
        WeeklySplit(rows: names.map {
            WeeklySplit.Row(key: nil, displayName: $0, percentOfLimit: limit,
                            percentOfUsage: 50)!
        }, windowStartedAt: nil, asOf: base.addingTimeInterval(asOf))
    }

    private func reading(weekly: Double?, split: WeeklySplit? = nil,
                         fiveHourReset: Date? = nil, weeklyReset: Date? = nil) -> QuotaSnapshot {
        QuotaSnapshot(tool: .claude, primaryUsedPct: 12,
                      primaryResetsAt: fiveHourReset ?? base.addingTimeInterval(4 * 3600),
                      primaryWindowSeconds: 18_000, secondaryUsedPct: weekly,
                      secondaryResetsAt: weeklyReset ?? self.weeklyReset,
                      rateLimitReached: false, extraUsage: .disabled, planType: "pro",
                      accountKey: alice, weeklySplit: split)
    }

    private func codexReading() -> QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: 9,
                      primaryResetsAt: base.addingTimeInterval(3 * 3600),
                      primaryWindowSeconds: 18_000, secondaryUsedPct: 20,
                      secondaryResetsAt: base.addingTimeInterval(4 * 86_400),
                      secondaryWindowSeconds: 604_800, rateLimitReached: false,
                      source: .appServerRPC, planType: "plus", accountKey: personal)
    }

    @discardableResult
    private func poll(_ snapshot: QuotaSnapshot) async -> Bool {
        await claude.enqueue(snapshot)
        return await coordinator.pollOnceForTesting(tool: .claude)
    }

    private func until(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<300 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private func pause(_ ms: UInt64 = 300) async {
        try? await Task.sleep(nanoseconds: ms * 1_000_000)
    }

    private func sql(_ statement: String) async throws {
        try await store.withPool { pool in try pool.write { db in try db.execute(sql: statement) } }
    }

    private struct InjectedFault: Error {}

    /// A fixed clock the test moves by hand.
    private final class Clock { var now = Date() }

    private func windowIDs() async throws -> [Int64] {
        try await store.withPool { pool in
            try pool.read { db in
                try Int64.fetchAll(db, sql: "SELECT id FROM weekly_windows WHERE tool = 'claude' ORDER BY id")
            }
        }
    }

    /// The week before `weeklyReset`, recorded by an earlier poll.
    private var previousReset: Date { weeklyReset.addingTimeInterval(-604_800) }

    private var section: LocalActivitySection? { viewModel.claudeState.localActivity }
    private var products: [String] { section?.productView?.rows.map(\.name) ?? [] }
    private var total: String? { section?.productView?.totalLeft }
    private var drawsProducts: Bool { section?.view == .product && section?.productView != nil }

    // MARK: Done when

    /// A later poll carries a different meter and no split: `This week` shows the split saved
    /// for the same window, with its own earlier total, its as-of time and the open-week card.
    func testAReadingWithNoSplitShowsTheSavedOneOfItsWindow() async throws {
        await poll(reading(weekly: 46, split: split(["Claude Code", "Chats"])))
        viewModel.selectPeriod(.thisWeek, tool: .claude)
        let live = await until { self.total == "46% used" }
        XCTAssertTrue(live, "\(String(describing: total))")
        await poll(reading(weekly: 50))
        let saved = await until { self.total?.hasPrefix("46% used · split as of ") == true }
        XCTAssertTrue(saved, "\(String(describing: total))")
        XCTAssertEqual(products, ["Claude Code", "Chats"])
        let card = try XCTUnwrap(section?.productView?.totalCard)
        XCTAssertTrue(card.hasPrefix("**46% used.** Anthropic's split as of "), card)
        XCTAssertFalse(card.contains("before the week closed"), card)
    }

    /// A relaunch restores the reading and shows the split its latest poll was linked to, also
    /// when the restored (steadied) reset matches another recorded window: two windows with
    /// their own saved splits, and the rows say which one was restored.
    func testARestoredReadingShowsThePollLinkedSplit() async throws {
        let oneReset = base.addingTimeInterval(2 * 86_400)
        let twoReset = base.addingTimeInterval(5 * 86_400)
        await poll(reading(weekly: 30, split: split(["Window One Product"]), weeklyReset: oneReset))
        await poll(reading(weekly: 46, split: split(["Window Two Product"]), weeklyReset: twoReset))
        await poll(reading(weekly: 50, weeklyReset: twoReset))
        let windows = try await windowIDs()
        XCTAssertEqual(windows.count, 2)
        // The latest poll stays linked to window two; its stored reset now reads window one's.
        try await sql("""
            UPDATE poll_snapshots SET secondary_resets_at = \(Int(oneReset.timeIntervalSince1970))
            WHERE id = (SELECT MAX(id) FROM poll_snapshots WHERE tool = 'claude')
            """)
        let relaunched = AppViewModel()
        let restored = makeCoordinator(viewModel: relaunched)
        await restored.restoreForTesting()
        relaunched.selectPeriod(.thisWeek, tool: .claude)
        let shown = await until {
            relaunched.claudeState.localActivity?.productView?.rows.map(\.name)
                == ["Window Two Product"]
        }
        XCTAssertTrue(shown, "\(String(describing: relaunched.claudeState.localActivity?.productView?.rows.map(\.name)))")
        XCTAssertEqual(relaunched.claudeState.localActivity?.productView?.totalLeft?
            .hasPrefix("46% used · split as of "), true)
    }

    /// The setting off: no switch, no product view and no no-split line on either tab, picked
    /// up at a Claude poll; a split is still saved while off, and is the one shown once on.
    /// Codex shows its `Last week` line for a real recorded week and a proven reading; its
    /// `This week` never has one.
    func testTheSettingOffHidesProductsOnBothTabsAndStillSaves() async throws {
        await codex.setBound(true)
        // Codex's previous week, recorded by an earlier poll, so `Last week` is a real week.
        let current = codexReading()
        let previousReset = current.secondaryResetsAt!.addingTimeInterval(-604_800)
        try await store.writePoll(snapshot: QuotaSnapshot(
            tool: .codex, primaryUsedPct: 5, primaryResetsAt: previousReset.addingTimeInterval(-86_400),
            primaryWindowSeconds: 18_000, secondaryUsedPct: 70, secondaryResetsAt: previousReset,
            secondaryWindowSeconds: 604_800, rateLimitReached: false, source: .appServerRPC,
            planType: "plus", accountKey: personal), now: previousReset.addingTimeInterval(-86_400))
        await codex.enqueue(current)
        await coordinator.pollOnceForTesting(tool: .codex)
        await poll(reading(weekly: 46, split: split(["Claude Code"])))
        viewModel.selectPeriod(.thisWeek, tool: .codex)
        let thisWeek = await until { self.viewModel.codexState.localActivity?.period == .thisWeek }
        XCTAssertTrue(thisWeek)
        XCTAssertNil(viewModel.codexState.localActivity?.noSplitLine,
                     "Codex's current week has no product line")
        XCTAssertNil(viewModel.codexState.localActivity?.viewSwitch)
        viewModel.selectPeriod(.thisWeek, tool: .claude)
        viewModel.selectPeriod(.lastWeek, tool: .codex)
        let ready = await until {
            self.products == ["Claude Code"]
                && self.viewModel.codexState.localActivity?.noSplitLine
                    == "No breakdown for last week."
        }
        XCTAssertTrue(ready, "\(String(describing: viewModel.codexState.localActivity?.noSplitLine))")

        try await store.writeSetting(key: "usage_breakdown_products_enabled", value: "false")
        await poll(reading(weekly: 47))
        let hidden = await until { !self.viewModel.productsEnabled }
        XCTAssertTrue(hidden)
        // The app already knows products are off when this split arrives: it is still saved.
        await poll(reading(weekly: 48, split: split(["Written While Off"], limit: 30)))
        await pause()
        XCTAssertEqual(section?.view, .project)
        XCTAssertNil(section?.viewSwitch)
        XCTAssertNil(section?.productView)
        XCTAssertFalse(section?.visibleRows(projectsExpanded: false).contains(.viewSwitch) ?? true)
        XCTAssertNil(viewModel.codexState.localActivity?.noSplitLine)
        XCTAssertNil(viewModel.codexState.localActivity?.viewSwitch)

        try await store.writeSetting(key: "usage_breakdown_products_enabled", value: "true")
        await poll(reading(weekly: 49))
        let back = await until { self.products == ["Written While Off"] }
        XCTAssertTrue(back, "the split saved while off: \(products)")
        XCTAssertEqual(total?.hasPrefix("48% used · split as of "), true)
        XCTAssertEqual(viewModel.codexState.localActivity?.noSplitLine,
                       "No breakdown for last week.")
    }

    /// An identified Codex reading the adapter did not prove (no binding) shows projects on a
    /// real recorded `Last week`, with no line and no switch.
    func testAnUnboundCodexReadingShowsNoLastWeekLine() async throws {
        let current = codexReading()
        let previousReset = current.secondaryResetsAt!.addingTimeInterval(-604_800)
        try await store.writePoll(snapshot: QuotaSnapshot(
            tool: .codex, primaryUsedPct: 5, primaryResetsAt: previousReset.addingTimeInterval(-86_400),
            primaryWindowSeconds: 18_000, secondaryUsedPct: 70, secondaryResetsAt: previousReset,
            secondaryWindowSeconds: 604_800, rateLimitReached: false, source: .appServerRPC,
            planType: "plus", accountKey: personal), now: previousReset.addingTimeInterval(-86_400))
        await codex.enqueue(current)
        await coordinator.pollOnceForTesting(tool: .codex)
        viewModel.selectPeriod(.lastWeek, tool: .codex)
        let shown = await until { self.viewModel.codexState.localActivity?.period == .lastWeek }
        XCTAssertTrue(shown)
        await pause()
        XCTAssertNil(viewModel.codexState.localActivity?.noSplitLine)
        XCTAssertNil(viewModel.codexState.localActivity?.viewSwitch)
    }

    /// Rows with no weekly percent keep the rows, the bar and the switch, with no total, from
    /// the poll's write through the reader to the formatter.
    func testRowsWithNoWeeklyMeterKeepTheRowsAndTheSwitch() async throws {
        await poll(reading(weekly: nil, split: split(["Claude Code", "Chats"])))
        await poll(reading(weekly: nil))
        viewModel.selectPeriod(.thisWeek, tool: .claude)
        let shown = await until { self.products == ["Claude Code", "Chats"] }
        XCTAssertTrue(shown)
        XCTAssertEqual(section?.viewSwitch, .product)
        XCTAssertNil(total)
        XCTAssertNil(section?.productView?.totalCard)
        XCTAssertEqual(section?.productView?.segments.count, 2)
    }

    /// The same no-total split once its week has closed: `Last week` keeps the rows, the bar
    /// and the switch, with no total line and no total card.
    func testAClosedWeekWithNoWeeklyMeterKeepsItsRows() async throws {
        await poll(reading(weekly: nil, split: split(["Claude Code", "Chats"]),
                           weeklyReset: previousReset))
        await poll(reading(weekly: 12))
        viewModel.selectPeriod(.lastWeek, tool: .claude)
        let shown = await until { self.products == ["Claude Code", "Chats"] }
        XCTAssertTrue(shown, "\(products)")
        XCTAssertEqual(section?.period, .lastWeek)
        XCTAssertEqual(section?.viewSwitch, .product)
        XCTAssertEqual(section?.productView?.segments.count, 2)
        XCTAssertNil(total)
        XCTAssertNil(section?.productView?.totalCard)
        XCTAssertFalse(section?.visibleRows(projectsExpanded: false).contains(.productTotal) ?? true)
    }

    // MARK: A failed product lookup

    /// The saved split cannot be read while the record can: the projects stay, with no switch
    /// and no line; nothing is retried without a request; one retry per request; a later
    /// request recovers.
    func testAFailedProductLookupIsRetriedOncePerReadRequest() async throws {
        await poll(reading(weekly: 46, split: split(["Claude Code", "Chats"])))
        viewModel.selectPeriod(.thisWeek, tool: .claude)
        try await sql("ALTER TABLE claude_weekly_split_rows RENAME TO split_rows_away")
        await poll(reading(weekly: 50))
        let failed = await until { self.section?.productView == nil }
        XCTAssertTrue(failed)
        XCTAssertNil(section?.viewSwitch)
        XCTAssertNil(section?.noSplitLine)
        XCTAssertEqual(section?.view, .project)
        await pause()
        XCTAssertEqual(coordinator.productRetriesForTesting, 0, "no retry without a request")

        coordinator.popoverOpened()
        let first = await until { self.coordinator.productRetriesForTesting == 1 }
        XCTAssertTrue(first)
        await pause()
        XCTAssertEqual(coordinator.productRetriesForTesting, 1, "once per request")
        XCTAssertNil(section?.productView)
        coordinator.popoverOpened()
        let second = await until { self.coordinator.productRetriesForTesting == 2 }
        XCTAssertTrue(second)

        try await sql("ALTER TABLE split_rows_away RENAME TO claude_weekly_split_rows")
        coordinator.popoverOpened()
        let recovered = await until { self.products == ["Claude Code", "Chats"] }
        XCTAssertTrue(recovered)
        XCTAssertEqual(coordinator.productRetriesForTesting, 3)
        coordinator.popoverOpened()
        await pause()
        XCTAssertEqual(coordinator.productRetriesForTesting, 3, "nothing left to retry")
    }

    /// A retry that finished reading after a poll of the tool began its write is dropped, also
    /// while that poll has not published yet.
    func testARetryReleasedAfterAPollWriteIsDropped() async throws {
        await poll(reading(weekly: 46, split: split(["Claude Code"])))
        viewModel.selectPeriod(.thisWeek, tool: .claude)
        try await sql("ALTER TABLE claude_weekly_split_rows RENAME TO split_rows_away")
        await poll(reading(weekly: 50))
        _ = await until { self.section?.productView == nil }
        try await sql("ALTER TABLE split_rows_away RENAME TO claude_weekly_split_rows")

        var cached = false
        var release = false
        coordinator.afterPollCachedForTesting = { tool in
            guard tool == .claude else { return }
            cached = true
            while !release { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        coordinator.beforeProductRetryDeliveryForTesting = { [weak self] _ in
            guard let self else { return }
            Task { await self.poll(self.reading(weekly: 52)) }
            _ = await self.until { cached }
        }
        coordinator.popoverOpened()
        let read = await until { self.coordinator.productRetriesForTesting == 1 }
        XCTAssertTrue(read)
        await pause()
        XCTAssertTrue(cached)
        XCTAssertNil(section?.productView, "the retry was dropped: a poll wrote meanwhile")
        release = true
        let published = await until { self.products == ["Claude Code"] }
        XCTAssertTrue(published, "the poll brings its own products")
    }

    /// The reverse order: poll B writes a 46% split and is paused after its write; then a read
    /// request for reading A, whose saved split could not be read. No product read is made, A
    /// shows projects with nothing of B's, and 46% first appears when B publishes.
    func testARetryWaitsForAPollThatHasWrittenAndNotPublished() async throws {
        await poll(reading(weekly: 31, split: split(["Week A Product"])))
        viewModel.selectPeriod(.thisWeek, tool: .claude)
        try await sql("ALTER TABLE claude_weekly_split_rows RENAME TO split_rows_away")
        await poll(reading(weekly: 33))
        _ = await until { self.section?.productView == nil }
        try await sql("ALTER TABLE split_rows_away RENAME TO claude_weekly_split_rows")

        var cached = false
        var release = false
        coordinator.afterPollCachedForTesting = { tool in
            guard tool == .claude, !cached else { return }
            cached = true
            while !release { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        let b = Task { await self.poll(self.reading(weekly: 46, split: self.split(["Week B Product"]))) }
        _ = await until { cached }
        coordinator.popoverOpened()
        await pause()
        XCTAssertEqual(coordinator.productRetriesForTesting, 0, "deferred: B brings its own")
        XCTAssertNil(section?.productView, "nothing of B's under A")
        release = true
        _ = await b.value
        let shown = await until { self.total == "46% used" }
        XCTAssertTrue(shown, "\(String(describing: total))")
        XCTAssertEqual(products, ["Week B Product"])
    }

    // MARK: A span refresh

    /// A shows a saved 31%; poll B writes 46% and is paused before publishing; A's five-hour
    /// window expires and A's spans are resolved again. While B is paused the total, a product
    /// name and the card are A's; once B publishes they are B's.
    func testARefreshNeverBringsTheNextPollsSplitUnderTheReadingOnScreen() async throws {
        final class Clock { var now = Date() }
        let clock = Clock()
        clock.now = base
        coordinator.clock = { clock.now }
        let fiveHourReset = base.addingTimeInterval(600)
        await poll(reading(weekly: 31, split: split(["Week A Product"]), fiveHourReset: fiveHourReset))
        await poll(reading(weekly: 33, fiveHourReset: fiveHourReset))
        viewModel.selectPeriod(.thisWeek, tool: .claude, now: clock.now)
        let a = await until { self.total?.hasPrefix("31% used · split as of ") == true }
        XCTAssertTrue(a, "\(String(describing: total))")
        let aCard = section?.productView?.totalCard

        var resolved = 0
        coordinator.spansResolvedForTesting = { _ in resolved += 1 }
        var during: (total: String?, products: [String], card: String?)?
        coordinator.afterPollCachedForTesting = { [weak self] tool in
            guard let self, tool == .claude, during == nil else { return }
            clock.now = fiveHourReset.addingTimeInterval(120)
            self.viewModel.refreshFreshness(now: clock.now)
            _ = await self.until { resolved >= 1 }
            await self.pause(100)
            during = (self.total, self.products, self.section?.productView?.totalCard)
        }
        await poll(reading(weekly: 46, split: split(["Week B Product"]),
                           fiveHourReset: clock.now.addingTimeInterval(4 * 3600)))
        XCTAssertEqual(resolved, 1, "A's spans were resolved while B was paused")
        let seen = try XCTUnwrap(during)
        XCTAssertEqual(seen.total?.hasPrefix("31% used · split as of "), true, "\(String(describing: seen.total))")
        XCTAssertEqual(seen.products, ["Week A Product"])
        XCTAssertEqual(seen.card, aCard)
        let b = await until { self.total == "46% used" }
        XCTAssertTrue(b, "B's once B is published: \(String(describing: total))")
        XCTAssertEqual(products, ["Week B Product"])
    }

    /// An identified account whose write for a new week failed shows the reading's own split
    /// (or its no-split line); when a later refresh's weekly lookup fails, the week shows
    /// projects only: a failed lookup wins over what the reading held, even with equal evidence.
    func testAFailedLookupAtARefreshClearsALiveSplit() async throws {
        try await failedLookupAtARefresh(withSplit: true)
    }

    func testAFailedLookupAtARefreshClearsANoSplitLine() async throws {
        try await failedLookupAtARefresh(withSplit: false)
    }

    private func failedLookupAtARefresh(withSplit: Bool) async throws {
        let clock = Clock()
        clock.now = base
        coordinator.clock = { clock.now }
        let fiveHourReset = base.addingTimeInterval(600)
        await poll(reading(weekly: 20, weeklyReset: previousReset))
        try await sql("ALTER TABLE poll_snapshots RENAME TO poll_snapshots_away")
        await poll(reading(weekly: 46, split: withSplit ? split(["Live Product"]) : nil,
                           fiveHourReset: fiveHourReset))
        viewModel.selectPeriod(.thisWeek, tool: .claude, now: clock.now)
        let windows = try await windowIDs()
        XCTAssertEqual(windows.count, 1, "the new week's write failed")
        let before = await until {
            withSplit ? self.products == ["Live Product"]
                : self.section?.noSplitLine == "No product breakdown available for this week."
        }
        XCTAssertTrue(before, "\(products) \(String(describing: section?.noSplitLine))")

        try await sql("ALTER TABLE weekly_windows RENAME TO weekly_windows_away")
        var resolved = 0
        coordinator.spansResolvedForTesting = { _ in resolved += 1 }
        clock.now = fiveHourReset.addingTimeInterval(120)
        viewModel.refreshFreshness(now: clock.now)
        let refreshed = await until { resolved >= 1 }
        XCTAssertTrue(refreshed)
        await pause(100)
        XCTAssertNil(section?.productView)
        XCTAssertNil(section?.viewSwitch)
        XCTAssertNil(section?.noSplitLine)
    }

    /// The first split after an account arrives is judged by the poll time it was written with,
    /// not a later one: a supplied start 61 s after the write is refused by the writer, and the
    /// display refuses it too although the clock moved on during the arrival.
    func testAnArrivingAccountsSplitIsJudgedByItsWriteTime() async throws {
        let clock = Clock()
        clock.now = base
        coordinator.clock = { clock.now }
        let later = base.addingTimeInterval(2)
        coordinator.duringPublishForTesting = { clock.now = later }
        let start = base.addingTimeInterval(61)
        let early = WeeklySplit(rows: [WeeklySplit.Row(key: nil, displayName: "Too Early",
                                                       percentOfLimit: 20, percentOfUsage: 50)!],
                                windowStartedAt: start, asOf: start)
        await poll(reading(weekly: 46, split: early))
        XCTAssertEqual(clock.now, later, "the clock moved during the arrival")
        viewModel.selectPeriod(.thisWeek, tool: .claude, now: clock.now)
        let settled = await until {
            self.section?.period == .thisWeek && (self.section?.noSplitLine != nil || self.drawsProducts)
        }
        XCTAssertTrue(settled)
        XCTAssertNil(section?.productView, "the writer refused it, so the display does too")
        XCTAssertEqual(section?.noSplitLine, "No product breakdown available for this week.")
    }

    /// `Last week` shows the previous window's saved split; while the next poll is paused, the
    /// previous window stops adjoining and the reading on screen is refreshed: its `Last week`
    /// becomes the assumed week, and the switch and the saved card go with it.
    func testAPreviousWindowThatStopsAdjoiningTakesItsSplitAway() async throws {
        let clock = Clock()
        clock.now = base
        coordinator.clock = { clock.now }
        let fiveHourReset = base.addingTimeInterval(600)
        await poll(reading(weekly: 70, split: split(["Week A Product"]), weeklyReset: previousReset))
        await poll(reading(weekly: 20, fiveHourReset: fiveHourReset))
        viewModel.selectPeriod(.lastWeek, tool: .claude, now: clock.now)
        let a = await until { self.products == ["Week A Product"] }
        XCTAssertTrue(a, "\(products)")
        XCTAssertNotNil(section?.productView?.totalCard)
        XCTAssertNil(section?.titleDates, "a recorded seven-day week is not dated")
        let windows = try await windowIDs()
        let previousID = try XCTUnwrap(windows.first)
        // The assumed week: the seven days that end where This week starts, titled by its first
        // and last day (`27 NOV–4 DEC`).
        let assumedEnd = previousReset
        let assumedStart = assumedEnd.addingTimeInterval(-604_800)
        let calendar = Calendar.current
        let endDay = calendar.startOfDay(for: assumedEnd)
        let lastDay = assumedEnd > endDay ? assumedEnd : endDay.addingTimeInterval(-86_400)
        func format(_ date: Date, _ pattern: String) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = pattern
            return formatter.string(from: date)
        }
        let sameMonth = calendar.component(.month, from: assumedStart)
            == calendar.component(.month, from: lastDay)
        let expectedDates = (format(assumedStart, sameMonth ? "d" : "d MMM") + "–"
                             + format(lastDay, "d MMM")).uppercased()

        var resolved = 0
        coordinator.spansResolvedForTesting = { _ in resolved += 1 }
        var during: (assumed: Bool?, dates: String?, view: LocalActivitySection.ProductView?,
                     viewSwitch: LocalActivitySection.View?, line: String?)?
        coordinator.afterPollCachedForTesting = { [weak self] tool in
            guard let self, tool == .claude, during == nil else { return }
            try? await self.sql("""
                UPDATE weekly_windows SET scheduled_reset_at = scheduled_reset_at - 7200
                WHERE id = \(previousID)
                """)
            clock.now = fiveHourReset.addingTimeInterval(120)
            self.viewModel.refreshFreshness(now: clock.now)
            _ = await self.until { resolved >= 1 }
            await self.pause(100)
            during = (self.viewModel.readingSpans(for: .claude)?.spans[.lastWeek]?.isAssumed,
                      self.section?.titleDates, self.section?.productView,
                      self.section?.viewSwitch, self.section?.noSplitLine)
        }
        await poll(reading(weekly: 22, fiveHourReset: clock.now.addingTimeInterval(4 * 3600)))
        let seen = try XCTUnwrap(during)
        XCTAssertEqual(seen.assumed, true, "the reading on screen has the assumed week")
        XCTAssertEqual(seen.dates, expectedDates, "the rendered title carries the assumed dates")
        XCTAssertNil(seen.view, "no saved card on an assumed week")
        XCTAssertNil(seen.viewSwitch)
        XCTAssertNil(seen.line)
    }

    /// Two saved weeks; only `Last week`'s rows query fails. `This week` keeps its named rows
    /// before and during the retry that `Last week` needs, and `Last week` recovers once the
    /// query works.
    func testOneWeeksFailedRowsLeaveTheOtherWeekDrawn() async throws {
        await poll(reading(weekly: 70, split: split(["Week A Product"]), weeklyReset: previousReset))
        await poll(reading(weekly: 40, split: split(["Week B Product"])))
        let windows = try await windowIDs()
        let previousID = try XCTUnwrap(windows.first)
        SQLiteStore.faultForTesting = { query in
            if query == .splitRows(previousID) { throw InjectedFault() }
        }
        await poll(reading(weekly: 42))
        viewModel.selectPeriod(.thisWeek, tool: .claude)
        let before = await until { self.products == ["Week B Product"] }
        XCTAssertTrue(before, "\(products)")

        var duringRetry: [String]?
        coordinator.beforeProductRetryDeliveryForTesting = { [weak self] _ in
            duringRetry = self?.products
        }
        coordinator.popoverOpened()
        let retried = await until { self.coordinator.productRetriesForTesting == 1 }
        XCTAssertTrue(retried)
        XCTAssertEqual(duringRetry, ["Week B Product"])
        await pause(100)
        XCTAssertEqual(products, ["Week B Product"], "after the retry")
        viewModel.selectPeriod(.lastWeek, tool: .claude)
        XCTAssertNil(section?.productView, "Last week still cannot be read")

        SQLiteStore.faultForTesting = nil
        coordinator.popoverOpened()
        let recovered = await until { self.products == ["Week A Product"] }
        XCTAssertTrue(recovered, "\(products)")
    }

    // MARK: The setting

    /// The scheduled midnight read reads the setting, with every poll on hold.
    func testTheMidnightReadReadsTheSetting() async throws {
        await poll(reading(weekly: 46, split: split(["Claude Code"])))
        viewModel.selectPeriod(.thisWeek, tool: .claude)
        _ = await until { self.drawsProducts }
        await pause()
        try await store.writeSetting(key: "usage_breakdown_products_enabled", value: "false")
        await pause()
        XCTAssertTrue(viewModel.productsEnabled, "nothing else has read the setting since")
        coordinator.midnightForTesting()
        let off = await until { !self.viewModel.productsEnabled }
        XCTAssertTrue(off, "picked up at the midnight read")
        XCTAssertFalse(drawsProducts)
    }

    /// One app-wide value. In one launch, with no relaunch: turned off and picked up when the
    /// popover opens with every poll failing; a read error hides products although the last
    /// value read was on, until the next read that succeeds; turned on again the same way.
    func testTheSettingIsReadAtEveryReadRequestAndAFailedReadHides() async throws {
        await poll(reading(weekly: 46, split: split(["Claude Code"])))
        viewModel.selectPeriod(.thisWeek, tool: .claude)
        _ = await until { self.drawsProducts }

        try await store.writeSetting(key: "usage_breakdown_products_enabled", value: "false")
        await claude.enqueue(error: AccountAdapterError.setupRequired)
        await coordinator.pollOnceForTesting(tool: .claude)
        let offAtAFailedPoll = await until { !self.viewModel.productsEnabled }
        XCTAssertTrue(offAtAFailedPoll, "a failed poll still reads the setting")
        XCTAssertFalse(drawsProducts)

        try await store.writeSetting(key: "usage_breakdown_products_enabled", value: "true")
        coordinator.popoverOpened()
        let onAtOpen = await until { self.drawsProducts }
        XCTAssertTrue(onAtOpen, "picked up when the popover opens")

        try await sql("ALTER TABLE settings RENAME TO settings_away")
        coordinator.popoverOpened()
        let hiddenOnError = await until { !self.viewModel.productsEnabled }
        XCTAssertTrue(hiddenOnError, "a failed read hides products")
        XCTAssertFalse(drawsProducts)
        try await sql("ALTER TABLE settings_away RENAME TO settings")
        coordinator.popoverOpened()
        let recovered = await until { self.drawsProducts }
        XCTAssertTrue(recovered, "the next read that succeeds")
    }

    /// The setting is read at launch, before anything restored is drawn.
    func testTheSettingIsReadAtLaunch() async throws {
        await poll(reading(weekly: 46, split: split(["Claude Code"])))
        try await store.writeSetting(key: "usage_breakdown_products_enabled", value: "false")
        let relaunched = AppViewModel()
        let restored = makeCoordinator(viewModel: relaunched)
        await restored.restoreForTesting()
        XCTAssertFalse(relaunched.productsEnabled)
        relaunched.selectPeriod(.thisWeek, tool: .claude)
        XCTAssertNil(relaunched.claudeState.localActivity?.productView)
    }
}
