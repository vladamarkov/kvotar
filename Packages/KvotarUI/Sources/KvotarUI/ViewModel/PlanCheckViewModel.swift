import Foundation
import KvotarCore

/// The time the Plan check reads by: the system's in the app, a manual one in tests.
public struct PlanCheckClock: Sendable {
    public let now: @Sendable () -> Date
    /// Waits the given seconds, or until the waiting task is cancelled.
    public let sleep: @Sendable (TimeInterval) async -> Void

    public init(now: @escaping @Sendable () -> Date,
                sleep: @escaping @Sendable (TimeInterval) async -> Void) {
        self.now = now
        self.sleep = sleep
    }

    public static let system = PlanCheckClock(now: Date.init, sleep: { seconds in
        try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    })

    /// A clock stopped at `date` whose waits last until cancelled: previews and pictures.
    public static func fixed(_ date: Date) -> PlanCheckClock {
        PlanCheckClock(now: { date }, sleep: { _ in
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 1_000_000_000_000) }
        })
    }
}

/// The Plan check window's state (docs/spec/stops-and-plan-check.md, "What the window shows").
/// Main actor, no store: `load`, `save` and `copy` come from the app.
///
/// **One reader for each tool.** Every reason to read comes through `ask`: a committed run write,
/// a wake, the window opening or taking focus, an account change, a saved choice, opening a
/// request, a deadline. At most one read runs, and requests during it leave one mark to read once
/// more. When reading really ends, one timer is set: the panel's own `recheckAt`, or after a failed
/// read a retry (a minute, then ten). It reads also while the window is closed: the popover line
/// needs the result.
///
/// **The popover line** comes from the same panel (`lines`), for the account the panel was read
/// for. Its close mark hides it at once and is saved like any choice; a failed save brings it back.
///
/// **Copy waits for confirmed facts.** Each change (a write, a wake, a deadline, an account change,
/// a click on a choice and its commit) counts; a read confirms only when no change came after it
/// started and no save is waiting. **Saves run one after another, in the order clicked.** A choice
/// belongs to the account shown when it was clicked; after a switch it is still written there, and
/// the screen no longer acts on it.
@MainActor
public final class PlanCheckViewModel: ObservableObject {

    public enum Loaded: Sendable, Equatable {
        case panel(PlanCheckPanel)
        /// The tool is set up but has no reading yet.
        case noReadings
    }

    public enum Content: Equatable {
        case loading
        case noReadings(String)
        case available(PlanCheckPanel)
        /// An earlier panel kept after a failed read, with its time. Past its own `recheckAt` it
        /// is history only: no block box, no suggestion and no copying.
        case kept(PlanCheckPanel, note: String, expired: Bool)
        /// A failed read with nothing to keep.
        case failed
    }

    public enum Sheet: Equatable {
        case comparison
        case price
        case request
    }

    /// Why a read is asked for.
    public enum Reason: Equatable {
        /// A committed run write: the facts changed, and slow reads wait a minute between them.
        case runWritten
        /// The facts may have changed: a wake, a past-readings import, a deadline.
        case changed
        /// The window opened or took focus: nothing changed, but what is shown is read again.
        case opened
    }

    /// The account a load, a save or a copy belongs to: its key and the number of the activation
    /// that made it live, so A → B → A drops what was started for the first A.
    public struct Token: Sendable, Equatable {
        public let account: AccountKey?
        public let activation: Int
    }

    public typealias Load = @Sendable (Tool, AccountKey) async throws -> Loaded
    public typealias Save = @Sendable (Tool, AccountKey, PlanCheckChoice) async throws -> Void
    /// Puts the text on the pasteboard; false when it didn't take.
    public typealias Copy = @MainActor (String) -> Bool

    @Published public private(set) var tools: [Tool]
    @Published public var selected: Tool
    @Published public private(set) var contents: [Tool: Content] = [:] {
        didSet { updateLines() }
    }
    @Published public private(set) var sheet: Sheet?
    @Published public var draft: PlanCheckDraft?
    /// The facts the open draft was written from.
    @Published public private(set) var draftFacts: PlanCheckRequest.Facts?
    /// The facts changed, or the request went: the sheet shows `The readings behind this message
    /// changed.` with `Done`, and `Start again` only if there is still a request.
    @Published public private(set) var draftChanged = false
    /// The exact text the last copy put on the pasteboard.
    @Published private var copiedText: String?
    /// `Couldn’t save that. Nothing changed.` or `Saved, but this page couldn’t update.`, shown in
    /// the open sheet, else on the panel.
    @Published public private(set) var notice: String?
    /// The request sheet's two closed parts, open or not; reset with each new draft.
    @Published public var workOpen = false
    @Published public var amountOpen = false
    @Published public var priceText = ""
    @Published public private(set) var priceError: String?
    @Published public private(set) var amountError: String?
    /// A new conclusion for the tool shown, said once to VoiceOver.
    @Published public private(set) var announcement: String?
    /// The popover line for each tool, with the account it was read for: from a live panel, or
    /// a kept one not yet past its `recheckAt`, and not just closed.
    @Published public private(set) var lines: [Tool: PlanCheckPopoverLine] = [:] {
        didSet { if lines != oldValue { onLinesChanged?(lines) } }
    }
    /// The app passes the lines to the popover's view model.
    public var onLinesChanged: (([Tool: PlanCheckPopoverLine]) -> Void)?
    /// Reads after run writes at most once a minute for each tool, the last one always made,
    /// except while a request preview is open: one full read is slower than 100 ms.
    public var throttleRunWrites = false

    private let load: Load
    private let save: Save
    private let copy: Copy
    private let clock: PlanCheckClock

    private struct Reader {
        var running = false
        /// Asked for during a read: one more read after it.
        var again = false
        var changes = 0
        var confirmed = 0
        /// Saves clicked and not yet written or refused.
        var savesWaiting = 0
        /// The change count a save's commit raised: the read after it must succeed.
        var saveToConfirm: Int?
        /// The one deadline: the panel's `recheckAt`, or a retry after a failed read.
        var timer: Task<Void, Never>?
        /// When the read behind the panel shown started.
        var panelReadFrom: Date?
        var failures = 0
        /// A read after a run write held back by the one-a-minute rule.
        var waiting: Task<Void, Never>?
        var lastRunWriteRead: Date?
        var readAt: Date?
        var idle: [CheckedContinuation<Void, Never>] = []
    }

    @Published private var readers: [Tool: Reader] = [:]
    private var accounts: [Tool: AccountKey] = [:]
    private var activation: [Tool: Int] = [:]
    /// The sharing change made here while the request was open: once confirmed, the draft is
    /// rebuilt in place if nothing else changed.
    private var expectedShared: (tool: Tool, shared: Bool)?
    private var saves: Task<Void, Never>?
    /// A line closed here, hidden until a read that started after its save lands: the change
    /// count of the save's commit, or `Int.max` while it is being written.
    private var lineClosing: [Tool: Int] = [:] {
        didSet { updateLines() }
    }

    public init(tools: [Tool], selected: Tool? = nil, load: @escaping Load, save: @escaping Save,
                copy: @escaping Copy, clock: PlanCheckClock = .system) {
        self.tools = tools
        self.selected = selected ?? tools.first ?? .claude
        self.load = load
        self.save = save
        self.copy = copy
        self.clock = clock
    }

    private func now() -> Date { clock.now() }

    // MARK: What the view reads

    public var showsToolSwitch: Bool { tools.count > 1 }

    public var content: Content {
        guard tools.contains(selected) else { return .noReadings(PlanCheckDisplay.noToolReadings) }
        return contents[selected] ?? .loading
    }

    /// The panel shown, kept or live.
    public var panel: PlanCheckPanel? { panel(of: selected) }

    /// Whether the panel may offer a suggestion, a block box and a copy: live, or kept but not
    /// yet past its own `recheckAt`.
    public var isCurrent: Bool { isCurrent(selected) }

    public var isConfirmed: Bool { isConfirmed(selected) }

    private func isConfirmed(_ tool: Tool) -> Bool {
        let r = readers[tool] ?? Reader()
        return r.confirmed == r.changes && r.savesWaiting == 0
    }

    public var canCopy: Bool {
        guard case .available(let p) = content, sheet == .request, !draftChanged, isConfirmed,
              now() < p.recheckAt, let facts = draftFacts, p.request?.facts == facts else { return false }
        return true
    }

    /// `Copied. Nothing was sent.` stands only while the preview is the text copied.
    public var copied: Bool { copiedText != nil && copiedText == message }

    public var message: String? {
        guard let facts = draftFacts, let draft else { return nil }
        return PlanCheckDisplay.message(facts, draft: draft)
    }

    /// `Start again` is offered in the changed state only while there is a request to start.
    public var canStartAgain: Bool { isCurrent && panel?.request != nil }

    /// Shows `content` for `tool` without a read: previews, pictures and the app's fixture.
    func seed(_ tool: Tool, account: AccountKey?, content: Content) {
        accounts[tool] = account
        contents[tool] = content
        if case .available = content { readers[tool, default: Reader()].readAt = now() }
    }

    /// `content` as a read would leave it, sheet and draft included: the `request-gone` picture.
    func show(_ tool: Tool, content: Content) {
        contents[tool] = content
        reconcileSheet(tool, confirmedRead: true)
    }

    /// The changed state without a read: the `request-changed` picture.
    func markDraftChanged() { endDraft() }

    /// Ends after every read asked for `tool` so far is done.
    public func idle(_ tool: Tool) async {
        guard readers[tool]?.running == true else { return }
        await withCheckedContinuation { readers[tool, default: Reader()].idle.append($0) }
    }

    // MARK: Tools and accounts

    /// The tools offered, the same as the popover's tabs. One offered before its account is known
    /// is read at once, so it says it has no readings yet rather than loading until then.
    public func setTools(_ tools: [Tool]) {
        let added = tools.filter { !self.tools.contains($0) }
        self.tools = tools
        // The selected tool went: its sheets and notice go with it, also with no tool left.
        if !tools.contains(selected) {
            closeAllSheets()
            notice = nil
            if let first = tools.first { select(first) }
        }
        for tool in added where accounts[tool] == nil && contents[tool] == nil { accountChanged(tool, to: nil) }
        updateLines()
    }

    public func select(_ tool: Tool) {
        guard tool != selected, tools.contains(tool) else { return }
        closeAllSheets()
        notice = nil
        selected = tool
    }

    /// The account live for `tool` changed: its panel, sheet and draft go now, before any await,
    /// and anything started for the old account lands nowhere. Then it is read.
    public func accountChanged(_ tool: Tool, to account: AccountKey?) {
        activation[tool, default: 0] += 1
        accounts[tool] = account
        contents[tool] = nil
        var r = readers[tool] ?? Reader()
        r.changes += 1
        r.timer?.cancel()
        r.timer = nil
        r.waiting?.cancel()
        r.waiting = nil
        r.failures = 0
        r.saveToConfirm = nil
        // Saves still waiting belong to the account they were clicked for.
        r.savesWaiting = 0
        readers[tool] = r
        lineClosing[tool] = nil
        if tool == selected {
            closeAllSheets()
            notice = nil
        }
        startRead(tool)
    }

    public func token(_ tool: Tool) -> Token {
        Token(account: accounts[tool], activation: activation[tool] ?? 0)
    }

    // MARK: Reading

    /// The one door for every read.
    public func ask(_ tool: Tool, _ reason: Reason) {
        if reason != .opened { readers[tool, default: Reader()].changes += 1 }
        // A clock set back makes the time since the last read negative: that read counts as a
        // minute old, so a correction never stretches the wait.
        if reason == .runWritten, throttleRunWrites, !(tool == selected && sheet == .request),
           let last = readers[tool]?.lastRunWriteRead, case let since = now().timeIntervalSince(last),
           since >= 0, since < 60 {
            guard readers[tool]?.waiting == nil else { return }
            let delay = 60 - since
            let sleep = clock.sleep
            readers[tool]?.waiting = Task { [weak self] in
                await sleep(delay)
                guard !Task.isCancelled, let self else { return }
                self.readers[tool]?.waiting = nil
                self.startRead(tool, afterRunWrite: true)
            }
            return
        }
        startRead(tool, afterRunWrite: reason == .runWritten)
    }

    /// Every tool, for the window opening or taking focus.
    public func windowOpened() {
        for tool in tools { ask(tool, .opened) }
    }

    /// Back from sleep: every tool's facts may have changed.
    public func wake() {
        for tool in tools { ask(tool, .changed) }
    }

    /// A read now, unless one is running: then one more after it. A read held back by the
    /// one-a-minute rule is replaced by this one.
    private func startRead(_ tool: Tool, afterRunWrite: Bool = false) {
        var r = readers[tool] ?? Reader()
        r.waiting?.cancel()
        r.waiting = nil
        if afterRunWrite { r.lastRunWriteRead = now() }
        if r.running {
            r.again = true
            readers[tool] = r
            return
        }
        r.running = true
        r.timer?.cancel()
        r.timer = nil
        readers[tool] = r
        Task { [weak self] in await self?.runReads(tool) }
    }

    private func runReads(_ tool: Tool) async {
        var ok = false
        repeat {
            readers[tool]?.again = false
            ok = await readOnce(tool)
        } while readers[tool]?.again == true
        readers[tool]?.running = false
        readers[tool]?.again = false
        arm(tool, afterSuccess: ok)
        let waiting = readers[tool]?.idle ?? []
        readers[tool]?.idle = []
        waiting.forEach { $0.resume() }
    }

    /// One read; true when it succeeded and still belongs to the live account.
    private func readOnce(_ tool: Tool) async -> Bool {
        let token = token(tool)
        let started = readers[tool]?.changes ?? 0
        guard let account = token.account else {
            contents[tool] = .noReadings(PlanCheckDisplay.noReadings(tool))
            confirm(tool, started: started)
            return true
        }
        if contents[tool] == nil { contents[tool] = .loading }
        let from = now()
        do {
            let loaded = try await load(tool, account)
            guard self.token(tool) == token else { return false }
            switch loaded {
            case .noReadings:
                contents[tool] = .noReadings(PlanCheckDisplay.noReadings(tool))
            case .panel(let panel):
                let before = self.panel(of: tool)
                contents[tool] = .available(panel)
                readers[tool]?.readAt = now()
                readers[tool]?.panelReadFrom = from
                if tool == selected, let before, before.conclusionKey != panel.conclusionKey {
                    announcement = panel.heading
                }
            }
            let confirmedNow = confirm(tool, started: started)
            if let mark = readers[tool]?.saveToConfirm, started >= mark { readers[tool]?.saveToConfirm = nil }
            if let mark = lineClosing[tool], started >= mark { lineClosing[tool] = nil }
            // A read that confirms the facts ends `Saved, but this page couldn’t update.`
            if confirmedNow, tool == selected, notice == PlanCheckDisplay.savedNotRead { notice = nil }
            reconcileSheet(tool, confirmedRead: confirmedNow)
            return true
        } catch {
            guard self.token(tool) == token else { return false }
            keepAfterFailure(tool)
            if let mark = readers[tool]?.saveToConfirm, started >= mark {
                readers[tool]?.saveToConfirm = nil
                if tool == selected { notice = PlanCheckDisplay.savedNotRead }
            }
            reconcileSheet(tool, confirmedRead: false)
            return false
        }
    }

    /// The read that started at `started` confirms the facts if nothing changed since and no save
    /// is waiting.
    @discardableResult
    private func confirm(_ tool: Tool, started: Int) -> Bool {
        guard let r = readers[tool], started == r.changes, r.savesWaiting == 0 else { return false }
        readers[tool]?.confirmed = started
        return true
    }

    /// Sets the one timer once reading has ended: the panel's `recheckAt`, or a retry after a
    /// failure, whichever is sooner while a kept panel can still expire. A panel whose read
    /// started at or after its `recheckAt` sets none: it was read past its deadline, and reading
    /// again at once would only read it again. One whose `recheckAt` came while it was being read
    /// is read once more at once.
    private func arm(_ tool: Tool, afterSuccess ok: Bool) {
        readers[tool]?.timer?.cancel()
        readers[tool]?.timer = nil
        var target: Date?
        if ok {
            readers[tool]?.failures = 0
            if case .available(let p)? = contents[tool], p.recheckAt > (readers[tool]?.panelReadFrom ?? now()) {
                target = p.recheckAt
            }
        } else if token(tool).account != nil {
            let failures = (readers[tool]?.failures ?? 0) + 1
            readers[tool]?.failures = failures
            target = now().addingTimeInterval(failures == 1 ? 60 : 600)
            if case .kept(let p, _, false)? = contents[tool], let t = target { target = min(t, p.recheckAt) }
        }
        guard let target else { return }
        let delay = max(0, target.timeIntervalSince(now()))
        let sleep = clock.sleep
        readers[tool]?.timer = Task { [weak self] in
            await sleep(delay)
            guard !Task.isCancelled, let self else { return }
            self.readers[tool]?.timer = nil
            self.deadlinePassed(tool)
        }
    }

    private func deadlinePassed(_ tool: Tool) {
        if case .kept(let p, let note, false)? = contents[tool], now() >= p.recheckAt {
            contents[tool] = .kept(p, note: note, expired: true)
            reconcileSheet(tool, confirmedRead: false)
        }
        ask(tool, .changed)
    }

    private func panel(of tool: Tool) -> PlanCheckPanel? {
        switch contents[tool] {
        case .available(let p)?, .kept(let p, _, _)?: return p
        default: return nil
        }
    }

    private func isCurrent(_ tool: Tool) -> Bool {
        switch contents[tool] {
        case .available?: return true
        case .kept(_, _, let expired)?: return !expired
        default: return false
        }
    }

    /// Rule 6 can't be kept as history: it gives way to the plain failed state.
    private func keepAfterFailure(_ tool: Tool) {
        guard let kept = panel(of: tool), kept.conclusionKey != "rule_6" else {
            contents[tool] = .failed
            return
        }
        let at = readers[tool]?.readAt ?? now()
        contents[tool] = .kept(kept, note: PlanCheckDisplay.keptFrom(at), expired: now() >= kept.recheckAt)
    }

    // MARK: The sheet

    /// The sheet shows its content, or the changed state, or it closes; never nothing. Called
    /// after every change of what `tool` shows.
    private func reconcileSheet(_ tool: Tool, confirmedRead: Bool) {
        guard tool == selected, let sheet else { return }
        switch sheet {
        case .comparison:
            if !isCurrent || panel?.comparison == nil { closeAllSheets() }
        case .price:
            if !isCurrent || panel?.comparison?.priceForm == nil { closeAllSheets() }
        case .request:
            guard !draftChanged, let open = draftFacts else { return }
            guard isCurrent, let facts = panel?.request?.facts else {
                endDraft()
                return
            }
            guard confirmedRead, facts != open else { return }
            if let expected = expectedShared, expected.tool == tool, facts.shared == expected.shared,
               Self.onlySharingDiffers(open, facts) {
                // Rebuilt in place: the ask changes, the amount goes, the ticks stay.
                draftFacts = facts
                draft?.usedAmount = nil
                draft?.amountText = ""
                expectedShared = nil
                return
            }
            endDraft()
        }
    }

    private func endDraft() {
        draftChanged = true
        expectedShared = nil
    }

    static func onlySharingDiffers(_ a: PlanCheckRequest.Facts, _ b: PlanCheckRequest.Facts) -> Bool {
        a.readingsHeading == b.readingsHeading && a.readings == b.readings && a.notIdentified == b.notIdentified
            && a.answer == b.answer && a.answerAt == b.answerAt && a.payer == b.payer && a.monthly == b.monthly
    }

    // MARK: Choices

    /// Saves one choice for the tool shown, after every earlier one. True when it was written and
    /// the window still shows the account it was clicked for.
    @discardableResult
    public func choose(_ choice: PlanCheckChoice) async -> Bool {
        // A tab no longer offered takes no choice.
        guard tools.contains(selected) else { return false }
        return await choose(choice, for: selected, quiet: false)
    }

    /// `quiet`: a choice made outside the window (the popover line's close mark) shows no notice
    /// there.
    private func choose(_ choice: PlanCheckChoice, for tool: Tool, quiet: Bool) async -> Bool {
        let token = token(tool)
        guard let account = token.account else { return false }
        if !quiet { notice = nil }
        var r = readers[tool] ?? Reader()
        r.changes += 1
        r.savesWaiting += 1
        let clicked = r.changes
        let wasConfirmed = r.confirmed == clicked - 1 && r.savesWaiting == 1
        readers[tool] = r
        let sharing: Bool? = { if case .shared(let s) = choice { return s } else { return nil } }()
        let previous = saves
        let save = self.save
        let task = Task { [weak self] () -> Bool in
            await previous?.value
            var failed = false
            do { try await save(tool, account, choice) } catch { failed = true }
            guard let self else { return false }
            guard self.token(tool) == token else {
                // Switched away and back while it was written: the live account's facts changed,
                // so they are read again, with no sheet or notice from the older activation.
                if !failed, self.accounts[tool] == account {
                    self.readers[tool]?.changes += 1
                    self.startRead(tool)
                }
                return false
            }
            self.readers[tool]?.savesWaiting -= 1
            if failed {
                if self.readers[tool]?.changes == clicked, wasConfirmed { self.readers[tool]?.confirmed = clicked }
                if tool == self.selected, !quiet { self.notice = PlanCheckDisplay.couldNotSave }
                // The last save refused, with facts an earlier one changed still unconfirmed:
                // read them again.
                if self.readers[tool]?.savesWaiting == 0, !self.isConfirmed(tool) { self.startRead(tool) }
                return false
            }
            self.readers[tool]?.changes += 1
            // A quiet save waits for no read in the window: a failed read after it says nothing.
            if !quiet { self.readers[tool]?.saveToConfirm = self.readers[tool]?.changes }
            if case .closeLine = choice, self.lineClosing[tool] != nil {
                self.lineClosing[tool] = self.readers[tool]?.changes
            }
            if let sharing, tool == self.selected, self.sheet == .request {
                self.expectedShared = (tool, sharing)
            }
            self.startRead(tool)
            await self.idle(tool)
            return self.token(tool) == token
        }
        saves = Task { _ = await task.value }
        return await task.value
    }

    public func notNow() async {
        guard let p = panel, isCurrent else { return }
        await choose(.notNow(conclusion: p.conclusionKey, stopRunID: p.stopRunID))
    }

    public func undoNotNow() async { await choose(.undoNotNow) }

    // MARK: The popover line

    /// The close mark: hides `tool`'s line at once and saves it with the latest stop the line
    /// knew. If the save fails, the line comes back.
    public func closeLine(_ tool: Tool) async {
        guard lines[tool] != nil, let p = panel(of: tool) else { return }
        lineClosing[tool] = .max
        let saved = await choose(.closeLine(stopRunID: p.stopRunID), for: tool, quiet: true)
        if !saved, lineClosing[tool] == .max { lineClosing[tool] = nil }
    }

    private func updateLines() {
        var next: [Tool: PlanCheckPopoverLine] = [:]
        for tool in tools where lineClosing[tool] == nil && isCurrent(tool) {
            guard let account = accounts[tool], let line = panel(of: tool)?.line else { continue }
            next[tool] = .init(tool: tool, account: account, text: line.text, spoken: line.spoken)
        }
        if next != lines { lines = next }
    }

    public func answer(_ answer: WorkAnswer?) async { await choose(.answer(answer)) }

    /// `Change`: one click flips who pays.
    public func flipPayer() async {
        guard let p = panel else { return }
        let company = p.identity.payer?.hasPrefix("Company") == true
        await choose(.payer(company ? .developer : .company))
    }

    public func setPayer(_ payer: PlanTable.Payer) async { await choose(.payer(payer)) }

    public func setShared(_ shared: Bool) async { await choose(.shared(shared)) }

    // MARK: Sheets

    public func open(_ opens: PlanCheckPanel.Opens) {
        guard let p = panel, isCurrent else { return }
        notice = nil
        switch opens {
        case .comparison:
            guard p.comparison != nil else { return }
            sheet = .comparison
        case .request:
            guard let request = p.request else { return }
            draftFacts = request.facts
            draft = PlanCheckDraft(facts: request.facts)
            draftChanged = false
            copiedText = nil
            amountError = nil
            workOpen = false
            amountOpen = false
            sheet = .request
            // Copy waits for a confirmed read: read now rather than after a held-back one.
            if !isConfirmed || readers[selected]?.waiting != nil { startRead(selected) }
        }
    }

    public func openPriceForm() {
        guard let form = panel?.comparison?.priceForm else { return }
        priceText = form.entered ?? ""
        priceError = nil
        sheet = .price
    }

    /// Esc or Cancel: the price form goes back to the comparison; anything else closes.
    public func closeSheet() {
        if sheet == .price, isCurrent, panel?.comparison != nil {
            sheet = .comparison
            return
        }
        closeAllSheets()
    }

    public func closeAllSheets() {
        sheet = nil
        draft = nil
        draftFacts = nil
        draftChanged = false
        copiedText = nil
        expectedShared = nil
    }

    /// `Use my price`: an amount of money above zero for the plan on record.
    public func useMyPrice() async {
        guard let form = panel?.comparison?.priceForm else { return }
        guard let value = PlanCheckDisplay.parseAmount(priceText, money: true), value > 0 else {
            priceError = form.error
            return
        }
        priceError = nil
        let saved = await choose(.price(amount: "\(value)", currency: form.currency, rows: form.rows,
                                        word: form.word, tier: form.tier))
        if saved, sheet == .price, panel?.comparison != nil { sheet = .comparison }
    }

    public func clearPrice() async {
        let saved = await choose(.clearPrice)
        if saved, sheet == .price, panel?.comparison != nil { sheet = .comparison }
    }

    /// `Start again`: a new draft from the facts now shown, if there is still a request.
    public func startAgain() {
        guard canStartAgain, let request = panel?.request else {
            closeAllSheets()
            return
        }
        draftFacts = request.facts
        draft = PlanCheckDraft(facts: request.facts)
        draftChanged = false
        copiedText = nil
        amountError = nil
    }

    // MARK: The amount

    public func useSuggestedAmount() {
        guard var draft, let amount = draftFacts?.amount, let value = amount.suggested else { return }
        draft.usedAmount = value
        draft.amountText = PlanCheckDisplay.amountField(value, money: amount.currency != nil)
        amountError = nil
        self.draft = draft
    }

    /// `Use`: a typed amount above the current limit. Digits, thousands commas where they belong,
    /// and for money at most two decimals; anything else is the error.
    public func useTypedAmount() {
        guard var draft, let amount = draftFacts?.amount else { return }
        guard let value = PlanCheckDisplay.parseAmount(draft.amountText, money: amount.currency != nil),
              value > amount.currentLimit else {
            amountError = amount.tooLow
            return
        }
        amountError = nil
        draft.usedAmount = value
        self.draft = draft
    }

    public func removeAmount() {
        draft?.usedAmount = nil
        draft?.amountText = ""
        amountError = nil
    }

    /// Editing the field drops a used amount; `Use` is needed again.
    public func editAmount(_ text: String) {
        guard var draft else { return }
        draft.amountText = text
        draft.usedAmount = nil
        self.draft = draft
    }

    // MARK: Copy

    /// Copies exactly the preview's string, after checking the facts and the clock again.
    public func copyMessage() {
        guard canCopy, let text = message else { return }
        copiedText = copy(text) ? text : nil
    }
}
