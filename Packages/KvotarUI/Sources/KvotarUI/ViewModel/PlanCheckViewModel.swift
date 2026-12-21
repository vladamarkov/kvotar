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
/// **The popover row's recommendation** comes from the same panel (`lines`), for the account the
/// panel was read for, and changes with an answer in the click's frame (ruling 29 a, c).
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
        /// The panel, with the one each other payer would give, worked out from the same record
        /// (ruling 26 d): a payer click shows it at once. `variants` gives the panel of any
        /// answer and follow-up choice from that record (ruling 29 a).
        case panels(PlanCheckPanel, byPayer: [PlanTable.Payer: PlanCheckPanel], variants: PlanCheckVariants? = nil)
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

    /// One limit in one week: what the week's details show.
    public struct WeekSelection: Sendable, Equatable {
        public let limit: PlanCheckLimit
        /// The week shown now.
        public let period: LimitWeeks.Week
        /// The week as it was chosen: every read follows from it, never from the week it moved
        /// to, so a selection never walks on day by day.
        public let anchor: LimitWeeks.Week
        public init(limit: PlanCheckLimit, period: LimitWeeks.Week, anchor: LimitWeeks.Week? = nil) {
            self.limit = limit
            self.period = period
            self.anchor = anchor ?? period
        }
    }

    /// A page under the header: the Overview, with two tools or more, or one tool's tab.
    public enum Page: Equatable, Hashable {
        case overview
        case tool(Tool)
    }

    /// Asked before an edited request is replaced: `Replace your edited message with a request
    /// for 2,600 credits?` with `Keep editing` and `Replace message`.
    public struct ReplaceAsk: Equatable {
        public let question: String
        public let keep: String
        public let replace: String
    }

    /// What `Replace message` does, with the facts of the draft it was asked for: it applies only
    /// to that draft.
    private enum Replacement: Equatable {
        case amount(Decimal, PlanCheckRequest.Facts)
        case shared(Bool, PlanCheckRequest.Facts)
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

    @Published public private(set) var tools: [Tool] {
        didSet { if tools.count < 2 { showsOverview = false } }
    }
    @Published public var selected: Tool
    /// The Overview is the page shown: the first page with two tools (ruling 25 b).
    @Published public private(set) var showsOverview: Bool {
        didSet { noteGuessedPayer() }
    }
    /// The question shown before an edited request is replaced, while it waits for an answer.
    @Published public private(set) var replaceAsked: ReplaceAsk?
    private var replacement: Replacement?
    @Published public private(set) var contents: [Tool: Content] = [:] {
        didSet {
            updateLines()
            followSelections()
            noteGuessedPayer()
        }
    }
    @Published public private(set) var sheet: Sheet?
    /// Compare plans: the target chosen (nil: the current plan) and the weeks compared. Each
    /// opening starts from the account's current plan and eight weeks; a read, the price form or
    /// another range keeps them.
    @Published public private(set) var compareTarget: PlanComparison.Target?
    @Published public private(set) var compareRange: PlanComparison.Range = .eight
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
    /// The Overview's `Who pays and cost details` (ruling 33 g, replacing 31 f): the user's own
    /// open or close while the window lives; before one, open once a guessed payer has been on
    /// screen in the Overview. A page with no panel yet (no account, still loading) has no payer,
    /// and nothing read before the window opens or while a tool's tab shows counts.
    public var detailsOpen: Bool {
        get { detailsChosen ?? detailsGuessed }
        set { detailsChosen = newValue }
    }
    @Published private var detailsChosen: Bool?
    /// A guessed payer was on screen in the Overview: a payer that stops being a guess later
    /// closes nothing. Forgotten, with the user's choice, when the window closes.
    @Published private var detailsGuessed = false
    /// The window is open: from its opening until it closes.
    private var windowShown = false
    @Published public var amountOpen = false
    @Published public var priceText = ""
    /// The price form as it was opened: what is typed belongs to its plan and payer only.
    private var priceFormOpened: PlanCheckComparison.PriceForm?
    @Published public private(set) var priceError: String?
    @Published public private(set) var amountError: String?
    /// A new conclusion for the tool shown, said once to VoiceOver.
    @Published public private(set) var announcement: String?
    /// The week opened in each tool's window. It stays through reads, sheets and a switch of tool
    /// and back while the panel still has that week; another account starts with none.
    @Published public private(set) var selections: [Tool: WeekSelection] = [:]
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
    /// After a saved choice only: the record last read, evaluated again with what is stored now.
    private let restate: Load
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
        /// When `timer` falls due.
        var timerAt: Date?
        /// The reads running now include one of the store: only that may move the deadline later.
        var cycleFull = false
        /// When the read behind the panel shown started.
        var panelReadFrom: Date?
        var failures = 0
        /// A read after a run write held back by the one-a-minute rule.
        var waiting: Task<Void, Never>?
        var lastRunWriteRead: Date?
        var readAt: Date?
        /// The next read reads the store: nothing has been read yet, or something other than a
        /// saved choice asked. A read after a saved choice only evaluates the last record again.
        var full = true
        var idle: [CheckedContinuation<Void, Never>] = []
    }

    @Published private var readers: [Tool: Reader] = [:]
    private var accounts: [Tool: AccountKey] = [:]
    private var activation: [Tool: Int] = [:]
    /// The sharing change made here while the request was open: once confirmed, the draft is
    /// rebuilt in place if nothing else changed.
    private var expectedShared: (tool: Tool, shared: Bool)?
    private var saves: Task<Void, Never>?

    /// A payer click: its change count, and once written, the change count of its commit.
    struct PayerClick {
        let payer: PlanTable.Payer
        let clicked: Int
        var saved: Int?
    }
    /// For each tool, the payer shown before a read confirms it (the last click, or after a
    /// refused click the last one written), and the last one written.
    private struct PayerClicks {
        var shown: PayerClick?
        var written: PayerClick?
    }
    /// A pending click that goes (saved, refused or rolled back) can put a guess back on screen.
    @Published private var payerClicks: [Tool: PayerClicks] = [:] {
        didSet { noteGuessedPayer() }
    }
    /// The panel each other payer gives, from the last read's record: a click shows it at once.
    private var payerPanels: [Tool: [PlanTable.Payer: PlanCheckPanel]] = [:]
    /// A payer's save that failed, or was saved but not read back, for each account: shown at
    /// that account's control, on its card and its tab, whichever was in view.
    @Published private var payerNotices: [Tool: String] = [:]
    /// The change count of the last payer save written, for each tool: a failed read after it
    /// says so at the payer.
    private var payerSaved: [Tool: Int] = [:]
    /// The change count of the latest payer click, for each tool: only its save's outcome is said
    /// at the payer (ruling 22a, last click wins), never an earlier click's.
    private var lastPayerClick: [Tool: Int] = [:]
    /// The record the last read held, for the panel of any answer or follow-up choice.
    private var variants: [Tool: PlanCheckVariants] = [:]
    /// An answer or a follow-up press not yet read back: its change count, and once written, the
    /// change count of its commit.
    struct WorkClick {
        let choice: PlanCheckChoice
        let clicked: Int
        var saved: Int?
        /// A follow-up press: the one choice it flipped. Its list is made again, over the list
        /// the presses before it leave, each time it is shown or saved.
        var toggle: WorkAdjustment? = nil
        /// A follow-up press: the change count of the answer press it followed; nil where it
        /// followed the saved answer. A refused answer takes the presses that are its own.
        var answer: Int? = nil
    }
    /// For each tool, the answers and follow-up presses not yet read back, in the order pressed,
    /// a refused one taken out: together with the read's state they are what the store holds.
    private var workClicks: [Tool: [WorkClick]] = [:]
    /// Follow-up presses a refused answer took with it: their saves are not made.
    private var droppedClicks: [Tool: Set<Int>] = [:]
    /// The answers and follow-up presses of an account no longer shown, whose saves have not all
    /// run: the presses and the ones a refused answer took. They stay with the account they were
    /// pressed for until its saves finish.
    private struct LeftWork {
        var clicks: [WorkClick]
        var dropped: Set<Int>
    }
    /// For each tool, by the activation the presses were made in.
    private var leftWork: [Tool: [Int: LeftWork]] = [:]
    /// The panel the pending presses give, worked out in the press's own frame (ruling 29 a):
    /// shown in place of the panel read until a read has them all.
    @Published private var workPanels: [Tool: PlanCheckPanel] = [:] {
        didSet {
            updateLines()
            noteGuessedPayer()
        }
    }

    /// `restate`: what reads after a saved choice; `load` when not given.
    public init(tools: [Tool], selected: Tool? = nil, load: @escaping Load, restate: Load? = nil,
                save: @escaping Save, copy: @escaping Copy, clock: PlanCheckClock = .system) {
        self.tools = tools
        self.selected = selected ?? tools.first ?? .claude
        self.showsOverview = tools.count > 1
        self.load = load
        self.restate = restate ?? load
        self.save = save
        self.copy = copy
        self.clock = clock
    }

    private func now() -> Date { clock.now() }

    // MARK: What the view reads

    public var showsToolSwitch: Bool { tools.count > 1 }

    /// The header's pages: `Overview · Claude · Codex`, only the tools offered; no Overview with one.
    public var pages: [Page] { (tools.count > 1 ? [.overview] : []) + tools.map { .tool($0) } }

    public var page: Page { showsOverview ? .overview : .tool(selected) }

    /// The Overview page: each tool's card from its own panel, the payer as last clicked.
    public var overview: PlanCheckOverview {
        PlanCheckDisplay.overview(tools.map { tool in
            var kept: (note: String, expired: Bool)?
            if case .kept(_, let note, let expired)? = contents[tool] { kept = (note, expired) }
            return .init(tool: tool, panel: panel(of: tool), payer: payerChoice(for: tool),
                         quiet: quietText(tool), readAt: panel(of: tool) == nil ? nil : readers[tool]?.readAt,
                         kept: kept, notice: payerNotices[tool])
        })
    }

    private var payerGuessed: Bool { tools.contains { payerChoice(for: $0)?.assumed != nil } }

    /// Keeps the details open once the Overview has shown a guessed payer on screen.
    private func noteGuessedPayer() {
        if windowShown, showsOverview, !detailsGuessed, payerGuessed { detailsGuessed = true }
    }

    public func showOverview() {
        guard tools.count > 1, !showsOverview else { return }
        closeAllSheets()
        notice = nil
        showsOverview = true
    }

    /// The popover's `Plan check ›`: the window's first page, the Overview with two tools. A
    /// window brought forward with a sheet open keeps it, and what was typed in it.
    public func openFirstPage() {
        guard sheet == nil else { return }
        showOverview()
    }

    /// The facts behind an open draft change in place, as a read that rebuilds it would leave
    /// them: tests only.
    func seedFactsForTesting(_ panel: PlanCheckPanel) {
        contents[selected] = .available(panel)
        draftFacts = panel.request?.facts
    }

    /// `Review Claude ›`: that tool's tab.
    public func review(_ tool: Tool) { select(tool) }

    /// An Overview price link: that account's Compare plans as a sheet over the Overview, which
    /// stays the page shown (ruling 26 a). The tab behind it becomes that tool's, so the sheet
    /// reads its panel; nothing opens for an account that isn't current.
    public func compareFromOverview(_ tool: Tool) {
        guard showsOverview, tools.contains(tool), isCurrent(tool) else { return }
        if selected != tool {
            closeAllSheets()
            notice = nil
            selected = tool
        }
        open(.comparison)
    }

    public var content: Content {
        guard tools.contains(selected) else { return .noReadings(PlanCheckDisplay.noToolReadings) }
        switch contents[selected] ?? .loading {
        case .available(let p): return .available(shown(p, selected))
        case .kept(let p, let note, let expired): return .kept(shown(p, selected), note: note, expired: expired)
        case let other: return other
        }
    }

    /// The panel shown, kept or live.
    public var panel: PlanCheckPanel? { panel(of: selected) }

    /// `Who pays?` as shown: the payer last clicked at once, until a read after its save shows
    /// it; otherwise as read.
    public var payerChoice: PlanCheckPanel.PayerChoice? { payerChoice(for: selected) }

    /// The same for any tool: the overview's cards.
    public func payerChoice(for tool: Tool) -> PlanCheckPanel.PayerChoice? {
        guard let read = panel(of: tool)?.identity.payerChoice else { return nil }
        guard let clicked = payerClicks[tool]?.shown else { return read }
        return PlanCheckDisplay.payerChoice(clicked.payer, told: true)
    }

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
              now() < p.recheckAt, let facts = draftFacts, p.request?.facts == facts,
              !askText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return true
    }

    /// The ask in the message field: as edited, or as Kvotar writes it.
    public var askText: String {
        guard let facts = draftFacts, let draft else { return "" }
        return PlanCheckDisplay.ask(facts, draft: draft)
    }

    /// What the message adds after the ask, as previewed under the field.
    public var attachedText: String {
        guard let facts = draftFacts, let draft else { return "" }
        return PlanCheckDisplay.attached(facts, draft: draft).joined(separator: "\n\n")
    }

    /// Typing in the message field. Edits live only in this draft and go when it closes.
    /// Once the ask is edited, the used amount goes: the labels never name an amount the text
    /// may no longer ask for. The developer's text stays.
    public func editAsk(_ text: String) {
        guard let facts = draftFacts, var current = draft else { return }
        if let edited = PlanCheckDisplay.editedAsk(text, facts: facts, draft: current) {
            current.usedAmount = nil
            current.editedAsk = edited
        } else {
            current.editedAsk = nil
        }
        draft = current
    }

    /// By the readings checkbox, before it is ticked: the readings may not be this account's alone.
    public var readingsWarning: String? {
        guard let facts = draftFacts, facts.notIdentified, !facts.readings.isEmpty else { return nil }
        return PlanCheckDisplay.Sheet.readingsWarning(selected)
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
        guard tools.contains(tool) else { return }
        showsOverview = false
        guard tool != selected else { return }
        closeAllSheets()
        notice = nil
        selected = tool
    }

    /// The account live for `tool` changed: its panel, sheet and draft go now, before any await,
    /// and anything started for the old account lands nowhere. Then it is read.
    public func accountChanged(_ tool: Tool, to account: AccountKey?) {
        // Presses whose saves still run keep what replays them, for their own account.
        let pressed = workClicks[tool] ?? []
        if pressed.contains(where: { $0.saved == nil }) || droppedClicks[tool]?.isEmpty == false {
            leftWork[tool, default: [:]][activation[tool] ?? 0] = LeftWork(
                clicks: pressed, dropped: droppedClicks[tool] ?? [])
        }
        activation[tool, default: 0] += 1
        accounts[tool] = account
        contents[tool] = nil
        var r = readers[tool] ?? Reader()
        r.changes += 1
        r.timer?.cancel()
        r.timer = nil
        r.timerAt = nil
        r.waiting?.cancel()
        r.waiting = nil
        r.failures = 0
        r.saveToConfirm = nil
        // Saves still waiting belong to the account they were clicked for.
        r.savesWaiting = 0
        readers[tool] = r
        selections[tool] = nil
        payerClicks[tool] = nil
        payerPanels[tool] = nil
        variants[tool] = nil
        workClicks[tool] = nil
        workPanels[tool] = nil
        droppedClicks[tool] = nil
        payerNotices[tool] = nil
        payerSaved[tool] = nil
        lastPayerClick[tool] = nil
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
        windowShown = true
        noteGuessedPayer()
        for tool in tools { ask(tool, .opened) }
    }

    /// The window closed: what its Overview showed and what the user opened or closed go with it.
    public func windowClosed() {
        windowShown = false
        detailsChosen = nil
        detailsGuessed = false
    }

    /// Back from sleep: every tool's facts may have changed.
    public func wake() {
        for tool in tools { ask(tool, .changed) }
    }

    /// A read now, unless one is running: then one more after it. A read held back by the
    /// one-a-minute rule is replaced by this one. `full` false: asked only by a saved choice.
    /// A choice's re-evaluation never cancels or delays a full read already scheduled: the read
    /// held back by the one-a-minute rule and the deadline stay as they are.
    private func startRead(_ tool: Tool, afterRunWrite: Bool = false, full: Bool = true) {
        var r = readers[tool] ?? Reader()
        if full {
            r.full = true
            r.waiting?.cancel()
            r.waiting = nil
        }
        if afterRunWrite { r.lastRunWriteRead = now() }
        if r.running {
            r.again = true
            readers[tool] = r
            return
        }
        r.running = true
        r.cycleFull = false
        if full {
            r.timer?.cancel()
            r.timer = nil
            r.timerAt = nil
        }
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
        let full = readers[tool]?.full ?? true
        readers[tool]?.full = false
        if full { readers[tool]?.cycleFull = true }
        do {
            let loaded = try await (full ? load : restate)(tool, account)
            guard self.token(tool) == token else { return false }
            switch loaded {
            case .noReadings:
                payerPanels[tool] = nil
                variants[tool] = nil
                contents[tool] = .noReadings(PlanCheckDisplay.noReadings(tool))
            case .panel(let panel), .panels(let panel, _, _):
                let before = self.panel(of: tool)
                if case .panels(_, let others, let held) = loaded {
                    payerPanels[tool] = others
                    variants[tool] = held
                } else {
                    payerPanels[tool] = nil
                    variants[tool] = nil
                }
                confirmWork(tool, readFrom: started)
                contents[tool] = .available(panel)
                readers[tool]?.readAt = now()
                readers[tool]?.panelReadFrom = from
                if tool == selected, let before, before.conclusionKey != panel.conclusionKey {
                    announcement = panel.heading
                }
            }
            let confirmedNow = confirm(tool, started: started)
            if let mark = readers[tool]?.saveToConfirm, started >= mark { readers[tool]?.saveToConfirm = nil }
            confirmPayer(tool, readFrom: started)
            // A read that confirms the facts ends `Saved, but this page couldn’t update.`
            if confirmedNow, tool == selected, notice == PlanCheckDisplay.savedNotRead { notice = nil }
            if confirmedNow, payerNotices[tool] == PlanCheckDisplay.savedNotRead { payerNotices[tool] = nil }
            reconcileSheet(tool, confirmedRead: confirmedNow)
            return true
        } catch {
            guard self.token(tool) == token else { return false }
            if full { readers[tool]?.full = true }
            keepAfterFailure(tool)
            if let mark = readers[tool]?.saveToConfirm, started >= mark {
                readers[tool]?.saveToConfirm = nil
                if tool == selected { notice = PlanCheckDisplay.savedNotRead }
                if payerSaved[tool] == mark { payerNotices[tool] = PlanCheckDisplay.savedNotRead }
            }
            reconcileSheet(tool, confirmedRead: false)
            return false
        }
    }

    /// The read that started at `started` confirms the facts if nothing changed since and no save
    /// is waiting.
    @discardableResult
    private func confirm(_ tool: Tool, started: Int) -> Bool {
        // A run written and held back by the one-a-minute rule is not read yet.
        guard let r = readers[tool], started == r.changes, r.savesWaiting == 0, r.waiting == nil else { return false }
        readers[tool]?.confirmed = started
        return true
    }

    /// Sets the one timer once reading has ended: the panel's `recheckAt`, or a retry after a
    /// failure, whichever is sooner while a kept panel can still expire. A panel whose read
    /// started at or after its `recheckAt` sets none: it was read past its deadline, and reading
    /// again at once would only read it again. One whose `recheckAt` came while it was being read
    /// is read once more at once.
    private func arm(_ tool: Tool, afterSuccess ok: Bool) {
        // Reads that only re-evaluated a choice keep a deadline that was already due sooner.
        let kept = readers[tool].flatMap { $0.cycleFull || $0.timer == nil ? nil : $0.timerAt }
        readers[tool]?.timer?.cancel()
        readers[tool]?.timer = nil
        readers[tool]?.timerAt = nil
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
        if let kept { target = min(target ?? kept, kept) }
        guard let target else { return }
        let delay = max(0, target.timeIntervalSince(now()))
        let sleep = clock.sleep
        readers[tool]?.timerAt = target
        readers[tool]?.timer = Task { [weak self] in
            await sleep(delay)
            guard !Task.isCancelled, let self else { return }
            self.readers[tool]?.timer = nil
            self.readers[tool]?.timerAt = nil
            self.deadlinePassed(tool)
        }
    }

    private func deadlinePassed(_ tool: Tool) {
        if case .kept(let p, _, false)? = contents[tool], now() >= p.recheckAt {
            contents[tool] = .kept(p, note: PlanCheckDisplay.pastResult(readers[tool]?.readAt ?? now()), expired: true)
            reconcileSheet(tool, confirmedRead: false)
        }
        ask(tool, .changed)
    }

    /// Each account's panel for the overview, where one is shown.
    public func shownPanel(_ tool: Tool) -> PlanCheckPanel? { panel(of: tool) }

    /// One overview card's line: the heading of a live panel; a kept one's with its note; past
    /// its own deadline, the failed read instead of advice that has expired.
    public func overview(_ tool: Tool) -> (heading: String, note: String?) {
        switch contents[tool] {
        case .available(let p)?: return (p.heading, nil)
        case .kept(let p, let note, false)?: return (p.heading, note)
        case .kept(_, _, true)?: return (PlanCheckDisplay.couldNotRead, nil)
        default: return (quietText(tool), nil)
        }
    }

    /// What the overview says of an account with no panel.
    public func quietText(_ tool: Tool) -> String {
        switch contents[tool] {
        case .noReadings(let text)?: return text
        case .failed?: return PlanCheckDisplay.couldNotRead
        default: return PlanCheckDisplay.reading
        }
    }

    private func panel(of tool: Tool) -> PlanCheckPanel? {
        switch contents[tool] {
        case .available(let p)?, .kept(let p, _, _)?: return shown(p, tool)
        default: return nil
        }
    }

    /// The panel as shown: while a payer click is not yet read back, the panel the last read
    /// worked out for that payer (ruling 26 d), so the suggestion, its button and the Overview
    /// change with the chip; otherwise as read.
    private func shown(_ read: PlanCheckPanel, _ tool: Tool) -> PlanCheckPanel {
        if let pressed = workPanels[tool] { return pressed }
        guard let clicked = payerClicks[tool]?.shown else { return read }
        let choice = read.identity.payerChoice
        if choice.chosen == clicked.payer, choice.assumed == nil { return read }
        return payerPanels[tool]?[clicked.payer] ?? read
    }

    private func isCurrent(_ tool: Tool) -> Bool {
        switch contents[tool] {
        case .available?: return true
        case .kept(_, _, let expired)?: return !expired
        default: return false
        }
    }

    /// Rule 6 can't be kept as history: it gives way to the plain failed state. What is kept is
    /// the panel as read, never one a pending payer click shows: the click, its other-payer
    /// panels and a refused save's return all still apply to it.
    private func keepAfterFailure(_ tool: Tool) {
        let read: PlanCheckPanel? = {
            switch contents[tool] {
            case .available(let p)?, .kept(let p, _, _)?: return p
            default: return nil
            }
        }()
        guard let kept = read, kept.conclusionKey != "rule_6" else {
            contents[tool] = .failed
            return
        }
        let at = readers[tool]?.readAt ?? now()
        let expired = now() >= kept.recheckAt
        // Past its own deadline it is a past result, said so before the heading (ui-review step 11).
        contents[tool] = .kept(kept, note: expired ? PlanCheckDisplay.pastResult(at) : PlanCheckDisplay.keptFrom(at),
                               expired: expired)
    }

    // MARK: The sheet

    /// The sheet shows its content, or the changed state, or it closes; never nothing. Called
    /// after every change of what `tool` shows.
    private func reconcileSheet(_ tool: Tool, confirmedRead: Bool) {
        guard tool == selected, let sheet else { return }
        switch sheet {
        case .comparison:
            if !isCurrent { closeAllSheets() }
        case .price:
            // The form is for the plan and payer it was opened for: another one read since closes
            // it, and what was typed goes with it.
            guard isCurrent, let form = panel?.priceForm, let opened = priceFormOpened,
                  form.samePlan(as: opened) else {
                closeAllSheets()
                return
            }
        case .request:
            guard !draftChanged, let open = draftFacts else { return }
            guard isCurrent, let facts = panel?.request?.facts else {
                endDraft()
                return
            }
            guard confirmedRead, facts != open else { return }
            // Another payer: a new draft from the new facts, so nothing written for the other
            // payer stays in it; with no request left, the changed state.
            if facts.payer != open.payer {
                dropReplace()
                draftFacts = facts
                draft = PlanCheckDraft(facts: facts)
                copiedText = nil
                amountError = nil
                expectedShared = nil
                return
            }
            if let expected = expectedShared, expected.tool == tool, facts.shared == expected.shared,
               Self.onlySharingDiffers(open, facts) {
                // Rebuilt in place: the ask changes, the amount goes, the ticks stay.
                dropReplace()
                draftFacts = facts
                draft?.usedAmount = nil
                draft?.amountText = ""
                draft?.editedAsk = nil
                expectedShared = nil
                return
            }
            endDraft()
        }
    }

    private func endDraft() {
        draftChanged = true
        expectedShared = nil
        dropReplace()
    }

    /// The question before replacing an edited message belongs to the draft it was asked for.
    private func dropReplace() {
        replacement = nil
        replaceAsked = nil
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

    /// `quiet`: a choice made outside the window shows no notice
    /// there.
    private func choose(_ choice: PlanCheckChoice, for tool: Tool, quiet: Bool) async -> Bool {
        guard let task = startChoice(choice, for: tool, quiet: quiet) else { return false }
        return await task.value
    }

    /// Everything a click shows happens here, before anything is awaited: the click's own
    /// frame. The save runs in the returned task, after every earlier one.
    @discardableResult
    private func startChoice(_ choice: PlanCheckChoice, for tool: Tool, quiet: Bool,
                             toggle: WorkAdjustment? = nil) -> Task<Bool, Never>? {
        let token = token(tool)
        guard let account = token.account else { return nil }
        if !quiet { notice = nil }
        var r = readers[tool] ?? Reader()
        r.changes += 1
        r.savesWaiting += 1
        let clicked = r.changes
        let wasConfirmed = r.confirmed == clicked - 1 && r.savesWaiting == 1
        readers[tool] = r
        if case .payer(let payer) = choice {
            payerClicks[tool, default: .init()].shown = .init(payer: payer, clicked: clicked)
            payerNotices[tool] = nil
            lastPayerClick[tool] = clicked
            if workClicks[tool]?.isEmpty == false { showWork(tool) }
        }
        if Self.isWork(choice) {
            var click = WorkClick(choice: choice, clicked: clicked, toggle: toggle)
            if case .adjustments = choice {
                click.answer = workClicks[tool]?.last(where: { if case .answer = $0.choice { return true } else { return false } })?.clicked
            }
            workClicks[tool, default: []].append(click)
            showWork(tool)
        }
        let sharing: Bool? = { if case .shared(let s) = choice { return s } else { return nil } }()
        let previous = saves
        let save = self.save
        let task = Task { [weak self] () -> Bool in
            await previous?.value
            var failed = false
            // A follow-up whose answer was refused is not written: it goes quietly.
            let dropped = self?.takeDropped(tool, clicked, in: token.activation) ?? false
            if dropped { failed = true } else {
                // A follow-up press writes its one flip over the list stored when it is written,
                // never over a list worked out from a panel that may not hold the saves before it.
                let made = toggle.map(PlanCheckChoice.toggledAdjustment) ?? choice
                do { try await save(tool, account, made) } catch { failed = true }
            }
            guard let self else { return false }
            guard self.token(tool) == token else {
                // The account's own presses still settle: a refused answer takes its presses.
                if Self.isWork(choice) {
                    self.settleLeftWork(tool, token.activation, clicked: clicked, failed: failed,
                                        takesPresses: !dropped && { if case .answer = choice { return true } else { return false } }())
                }
                // Switched away and back while it was written: the live account's facts changed,
                // so they are read again, with no sheet or notice from the older activation.
                if !failed, self.accounts[tool] == account {
                    self.readers[tool]?.changes += 1
                    self.startRead(tool)
                }
                return false
            }
            self.readers[tool]?.savesWaiting -= 1
            if failed, case .payer = choice, self.payerClicks[tool]?.shown?.clicked == clicked {
                // Back to the last one written, if a read hasn't shown it yet; else as read.
                self.payerClicks[tool]?.shown = self.payerClicks[tool]?.written
                if self.workClicks[tool]?.isEmpty == false { self.showWork(tool) }
            }
            if Self.isWork(choice) {
                // A refused press goes, a refused answer with its own follow-up presses; the rest
                // are made again over what the store holds.
                if failed { self.workClicks[tool]?.removeAll { $0.clicked == clicked } }
                if failed, !dropped, case .answer = choice { self.dropFollowUps(of: clicked, tool) }
                if let i = self.workClicks[tool]?.firstIndex(where: { $0.clicked == clicked }) {
                    self.workClicks[tool]?[i].saved = self.readers[tool].map { $0.changes + 1 }
                }
                if failed { self.showWork(tool) }
            }
            // A payer click a later one replaced says nothing of its own outcome.
            let latestPayer: Bool = { if case .payer = choice { return self.lastPayerClick[tool] == clicked } else { return true } }()
            if failed {
                if self.readers[tool]?.changes == clicked, wasConfirmed { self.readers[tool]?.confirmed = clicked }
                if tool == self.selected, !quiet, latestPayer, !dropped { self.notice = PlanCheckDisplay.couldNotSave }
                if case .payer = choice, latestPayer { self.payerNotices[tool] = PlanCheckDisplay.couldNotSave }
                // The last save refused, with facts an earlier one changed still unconfirmed:
                // read them again.
                if self.readers[tool]?.savesWaiting == 0, !self.isConfirmed(tool) { self.startRead(tool) }
                return false
            }
            self.readers[tool]?.changes += 1
            if case .payer(let payer) = choice, let mark = self.readers[tool]?.changes {
                let written = PayerClick(payer: payer, clicked: clicked, saved: mark)
                self.payerClicks[tool, default: .init()].written = written
                if self.payerClicks[tool]?.shown?.clicked == clicked { self.payerClicks[tool]?.shown = written }
            }
            // A quiet save waits for no read in the window: a failed read after it says nothing.
            if !quiet { self.readers[tool]?.saveToConfirm = self.readers[tool]?.changes }
            if case .payer = choice, latestPayer { self.payerSaved[tool] = self.readers[tool]?.changes }
            if let sharing, tool == self.selected, self.sheet == .request {
                self.expectedShared = (tool, sharing)
            }
            self.startRead(tool, full: false)
            await self.idle(tool)
            return self.token(tool) == token
        }
        saves = Task { _ = await task.value }
        return task
    }

    /// A refused answer takes the follow-up presses that followed it, before the next answer
    /// press, and nothing else: they go, and are not saved. The rest stay, made again over the
    /// last state that held.
    private func dropFollowUps(of answer: Int, _ tool: Tool) {
        guard let pressed = workClicks[tool] else { return }
        for click in pressed where click.answer == answer {
            droppedClicks[tool, default: []].insert(click.clicked)
        }
        workClicks[tool] = pressed.filter { $0.answer != answer }
    }

    /// Whether a press was taken by its refused answer, live or of an account no longer shown;
    /// it is taken out either way.
    private func takeDropped(_ tool: Tool, _ clicked: Int, in act: Int) -> Bool {
        if activation[tool] ?? 0 == act { return droppedClicks[tool]?.remove(clicked) != nil }
        return leftWork[tool]?[act]?.dropped.remove(clicked) != nil
    }

    /// A save of an account no longer shown, settled as the live ones are: a refused press goes,
    /// a refused answer with its own follow-up presses, and a written one stays under the presses
    /// after it. Once none is left to run, nothing is kept.
    private func settleLeftWork(_ tool: Tool, _ act: Int, clicked: Int, failed: Bool, takesPresses: Bool) {
        guard var left = leftWork[tool]?[act] else { return }
        if failed {
            left.clicks.removeAll { $0.clicked == clicked }
            if takesPresses {
                for click in left.clicks where click.answer == clicked { left.dropped.insert(click.clicked) }
                left.clicks.removeAll { $0.answer == clicked }
            }
        } else if let i = left.clicks.firstIndex(where: { $0.clicked == clicked }) {
            left.clicks[i].saved = clicked
        }
        if left.dropped.isEmpty, left.clicks.allSatisfy({ $0.saved != nil }) {
            leftWork[tool]?[act] = nil
            if leftWork[tool]?.isEmpty == true { leftWork[tool] = nil }
        } else {
            leftWork[tool]?[act] = left
        }
    }

    /// A follow-up press's list: its one flip over the list `state` holds; any other choice as
    /// pressed.
    private static func made(_ click: WorkClick, over state: PlanCheckState) -> PlanCheckChoice {
        guard let toggle = click.toggle else { return click.choice }
        var chosen = Set(state.heldAdjustments)
        if chosen.contains(toggle) { chosen.remove(toggle) } else { chosen.insert(toggle) }
        return .adjustments(WorkAdjustment.allCases.filter(chosen.contains))
    }

    /// The pending presses as they are shown: each follow-up press made again over the last
    /// read's state and the presses left before it.
    private func madeChoices(_ tool: Tool) -> [PlanCheckChoice] {
        Self.made(workClicks[tool] ?? [], over: workBase(tool), at: Int(now().timeIntervalSince1970))
    }

    /// The state the pending presses are made over: the last read's.
    private func workBase(_ tool: Tool) -> PlanCheckState? {
        variants[tool]?.state ?? readWork(tool, at: Int(now().timeIntervalSince1970))
    }

    private static func made(_ pressed: [WorkClick], over base: PlanCheckState?, at: Int) -> [PlanCheckChoice] {
        guard var state = base else { return pressed.map(\.choice) }
        return pressed.map { click in
            let choice = Self.made(click, over: state)
            state = state.applying(choice, at: at)
            return choice
        }
    }

    /// Where the read kept no record to work from: the answer and the follow-up list it showed.
    private func readWork(_ tool: Tool, at: Int) -> PlanCheckState? {
        let read: PlanCheckPanel
        switch contents[tool] {
        case .available(let p)?, .kept(let p, _, _)?: read = p
        default: return nil
        }
        return PlanCheckState().applying(.answer(read.question.chosen), at: at)
            .applying(.adjustments(read.question.followUp?.chosen ?? []), at: at)
    }

    /// Answers and follow-up presses: the choices that change only what the developer said about
    /// their work, shown from the record already read.
    private static func isWork(_ choice: PlanCheckChoice) -> Bool {
        switch choice {
        case .answer, .adjustments: return true
        default: return false
        }
    }

    /// The panel the pending presses give, with a payer click not yet read back, from the last
    /// read's record; none once every press is read back, or where the record can't give it.
    private func showWork(_ tool: Tool) {
        let pressed = workClicks[tool] ?? []
        guard !pressed.isEmpty, let held = variants[tool] else {
            if workPanels[tool] != nil { workPanels[tool] = nil }
            return
        }
        let payer = payerClicks[tool]?.shown.map { [PlanCheckChoice.payer($0.payer)] } ?? []
        workPanels[tool] = held.panel(after: payer + madeChoices(tool), at: now())
    }

    /// A read that started after a press's save was written has it: the presses it holds give
    /// way to what was read, and the rest are shown over it.
    private func confirmWork(_ tool: Tool, readFrom started: Int) {
        guard let pressed = workClicks[tool] else { return }
        let left = pressed.filter { click in click.saved.map { started < $0 } ?? true }
        workClicks[tool] = left.isEmpty ? nil : left
        showWork(tool)
    }

    /// A read that started after a payer's save was written shows it: the click shown and the
    /// one written give way to what was read.
    private func confirmPayer(_ tool: Tool, readFrom started: Int) {
        guard var clicks = payerClicks[tool] else { return }
        if let mark = clicks.written?.saved, started >= mark { clicks.written = nil }
        if let mark = clicks.shown?.saved, started >= mark { clicks.shown = nil }
        payerClicks[tool] = clicks.shown == nil && clicks.written == nil ? nil : clicks
    }

    /// `Hide this suggestion`: only where the panel offers it, under a `Consider …` heading.
    public func notNow() async {
        guard let p = panel, isCurrent, p.hideOffered(current: true) else { return }
        await choose(.notNow(conclusion: p.conclusionKey, stopRunID: p.stopRunID))
    }

    public func undoNotNow() async { await choose(.undoNotNow) }

    // MARK: The popover row

    private func updateLines() {
        var next: [Tool: PlanCheckPopoverLine] = [:]
        for tool in tools where isCurrent(tool) {
            guard let account = accounts[tool], let panel = panel(of: tool), let line = panel.line else { continue }
            next[tool] = .init(tool: tool, account: account, text: line.text, spoken: line.spoken, icon: line.icon,
                               reason: panel.popoverReason)
        }
        if next != lines { lines = next }
    }

    public func answer(_ answer: WorkAnswer?) async { await choose(.answer(answer)) }

    /// Who reset one limit at one early reset: Yes, No or Not sure, changeable later.
    public func answerReset(_ value: PlanCheckState.ResetAnswer.Value, for reset: LimitWeeks.EarlyReset) async {
        await choose(.resetAnswer(value, reset))
    }

    // MARK: The window's controls

    /// Whether a control can be used: only on a current result; a week only where it has details.
    public func enabled(_ control: PlanCheckControl) -> Bool {
        guard isCurrent else { return false }
        if case .week(let limit, let period) = control {
            return panel?.limits.first(where: { $0.limit == limit })?.bar(period)?.detail != nil
        }
        return true
    }

    /// What pressing a control does; nothing where it can't be used. The chosen impact answer
    /// pressed again clears it.
    public func perform(_ control: PlanCheckControl) async {
        guard enabled(control) else { return }
        switch control {
        case .payer(let payer): await setPayer(payer)
        case .answer, .adjustment: await press(control)?.value
        case .reset(let value, let reset): await answerReset(value, for: reset)
        case .week(let limit, let period): selectWeek(limit, period)
        }
    }

    /// An answer or a follow-up choice pressed: the choice, the recommendation and everything
    /// that follows from it change in this call, from the record the last read held (ruling 29 a);
    /// the save runs behind, after every earlier one, and a refused one puts it all back. The
    /// returned task ends once the press has settled.
    @discardableResult
    public func press(_ control: PlanCheckControl) -> Task<Void, Never>? {
        guard enabled(control) else { return nil }
        switch control {
        case .answer(let answer):
            // The follow-up's choices still being saved stay only beside an answer that still
            // asks it, as the stored ones do. The chosen answer pressed again clears it.
            let next = panel?.question.chosen == answer ? nil : answer
            guard tools.contains(selected), let task = startChoice(.answer(next), for: selected, quiet: false) else {
                return nil
            }
            return Task { _ = await task.value }
        case .adjustment(let adjustment):
            // A press flips one choice of the list shown, presses still being saved included; its
            // save flips that one choice in the list stored when it is written.
            guard let followUp = panel?.question.followUp, tools.contains(selected) else { return nil }
            var chosen = Set(followUp.chosen)
            if chosen.contains(adjustment) { chosen.remove(adjustment) } else { chosen.insert(adjustment) }
            let list = WorkAdjustment.allCases.filter(chosen.contains)
            guard let task = startChoice(.adjustments(list), for: selected, quiet: false, toggle: adjustment) else {
                return nil
            }
            return Task { _ = await task.value }
        default: return nil
        }
    }

    // MARK: The week opened

    /// Opens one week of one limit; the same week again closes it. Only a week with details opens.
    public func selectWeek(_ limit: PlanCheckLimit, _ period: LimitWeeks.Week) {
        let next = WeekSelection(limit: limit, period: period)
        if selections[selected]?.limit == limit, selections[selected]?.period == period {
            selections[selected] = nil
        } else if panel?.limits.first(where: { $0.limit == limit })?.bar(period)?.detail != nil {
            selections[selected] = next
        }
    }

    /// A rolling week's bounds move with the time of asking: each new panel keeps the opened week
    /// on the week now covering most of the week first chosen, and closes it once no week shown
    /// covers half of that one.
    private func followSelections() {
        for (tool, s) in selections {
            guard let row = panel(of: tool)?.limits.first(where: { $0.limit == s.limit }) else { continue }
            let next = Self.following(s.anchor, in: row).map {
                WeekSelection(limit: s.limit, period: $0.period, anchor: s.anchor)
            }
            if next != s { selections[tool] = next }
        }
    }

    /// The bar with details that is the same week: a Codex window keeps its start and its
    /// scheduled reset when it ends early, so either finds it first; else the bar that shares the
    /// most of `period`, more than half of it.
    static func following(_ period: LimitWeeks.Week, in row: PlanCheckPanel.LimitRow) -> PlanCheckPanel.Bar? {
        if let same = row.bar(period), same.detail != nil { return same }
        let bars = (row.bars + [row.open].compactMap { $0 }).filter { $0.detail != nil }
        if let window = bars.first(where: { $0.period.start == period.start })
            ?? bars.first(where: { $0.period.scheduledEnd != nil && $0.period.scheduledEnd == period.scheduledEnd }) {
            return window
        }
        func shared(_ b: PlanCheckPanel.Bar) -> Int {
            min(b.period.end, period.end) - max(b.period.start, period.start)
        }
        return bars.filter { 2 * shared($0) > period.end - period.start }.max { shared($0) < shared($1) }
    }

    /// The opened week in the panel shown, with its limit; nil where none is or it has gone.
    public var openedWeek: (row: PlanCheckPanel.LimitRow, bar: PlanCheckPanel.Bar)? {
        guard let s = selections[selected], let row = panel?.limits.first(where: { $0.limit == s.limit }),
              let bar = row.bar(s.period), bar.detail != nil else { return nil }
        return (row, bar)
    }

    /// `Change`: one click flips who pays.
    public func flipPayer() async {
        guard let p = panel else { return }
        let company = p.identity.payer?.hasPrefix("Company") == true
        await choose(.payer(company ? .developer : .company))
    }

    public func setPayer(_ payer: PlanTable.Payer) async { await choose(.payer(payer)) }

    /// A click on Who pays, the tab's (nil) or an Overview card's: the chip and everything that
    /// depends on it change in this call, from the panel the last read worked out for that payer
    /// (ruling 26 d); the save follows, after every earlier one.
    public func clickPayer(_ payer: PlanTable.Payer, for tool: Tool? = nil) {
        let tool = tool ?? selected
        guard tools.contains(tool), tool == selected ? enabled(.payer(payer)) : isCurrent(tool) else { return }
        startChoice(.payer(payer), for: tool, quiet: false)
    }

    /// An overview card's Who pays: saved for that card's account, on a current result.
    public func setPayer(_ payer: PlanTable.Payer, for tool: Tool) async {
        guard tools.contains(tool), isCurrent(tool) else { return }
        await choose(.payer(payer), for: tool, quiet: false)
    }

    /// Whether a card's Who pays can be used.
    public func payerEnabled(for tool: Tool) -> Bool { isCurrent(tool) }

    public func setShared(_ shared: Bool) async { await choose(.shared(shared)) }

    // MARK: Sheets

    public func open(_ opens: PlanCheckPanel.Opens) {
        guard let p = panel, isCurrent else { return }
        notice = nil
        switch opens {
        case .comparison:
            compareTarget = nil
            compareRange = .eight
            sheet = .comparison
        case .request:
            guard let request = p.request else { return }
            dropReplace()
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
        guard let form = panel?.priceForm else { return }
        priceFormOpened = form
        priceText = form.entered ?? ""
        priceError = nil
        sheet = .price
    }

    /// Esc or Cancel: the price form goes back to the comparison; anything else closes.
    public func closeSheet() {
        if sheet == .price, isCurrent {
            sheet = .comparison
            return
        }
        closeAllSheets()
    }

    public func closeAllSheets() {
        replacement = nil
        replaceAsked = nil
        if sheet == .price {
            priceText = ""
            priceFormOpened = nil
        }
        sheet = nil
        draft = nil
        draftFacts = nil
        draftChanged = false
        copiedText = nil
        expectedShared = nil
    }

    /// `Use my price`: an amount of money above zero for the plan on record.
    public func useMyPrice() async {
        guard sheet == .price, let form = panel?.priceForm, let opened = priceFormOpened,
              form.samePlan(as: opened) else { return }
        guard let value = PlanCheckDisplay.parseAmount(priceText, money: true), value > 0 else {
            priceError = form.error
            return
        }
        priceError = nil
        let saved = await choose(.price(amount: "\(value)", currency: form.currency, rows: form.rows,
                                        word: form.word, tier: form.tier, payer: form.payer))
        if saved, sheet == .price { sheet = .comparison }
    }

    public func clearPrice() async {
        let saved = await choose(.clearPrice)
        if saved, sheet == .price { sheet = .comparison }
    }

    // MARK: Compare plans

    /// The Compare plans sheet for the panel shown, at the target and range chosen. A named plan
    /// the scale no longer marks falls back to the current plan.
    public var compareSheet: PlanCheckCompareSheet? {
        guard let p = panel else { return nil }
        var target = compareTarget
        if case .plan = target, !PlanCheckDisplay.marks(p.plans).contains(where: { $0.target == target }) {
            target = nil
        }
        return PlanCheckDisplay.compareSheet(p.plans, target: target, range: compareRange)
    }

    /// The slider moved: a named plan where one is marked, else that share of today's allowance.
    public func setComparePercent(_ percent: Double) {
        guard let p = panel, isCurrent else { return }
        compareTarget = PlanCheckDisplay.target(at: percent, in: p.plans)
    }

    /// A named plan's mark pressed; nil for the current plan.
    public func setCompareTarget(_ target: PlanComparison.Target?) {
        guard isCurrent else { return }
        compareTarget = target
    }

    /// Another range: the target stays.
    public func setCompareRange(_ range: PlanComparison.Range) {
        guard isCurrent else { return }
        compareRange = range
    }

    /// `Start again`: a new draft from the facts now shown, if there is still a request.
    public func startAgain() {
        guard canStartAgain, let request = panel?.request else {
            closeAllSheets()
            return
        }
        dropReplace()
        draftFacts = request.facts
        draft = PlanCheckDraft(facts: request.facts)
        draftChanged = false
        copiedText = nil
        amountError = nil
    }

    // MARK: The amount

    public func useSuggestedAmount() {
        guard var draft, let amount = draftFacts?.amount, let value = amount.suggested else { return }
        if draft.editedAsk != nil, let facts = draftFacts { return askReplace(.amount(value, facts)) }
        draft.usedAmount = value
        draft.editedAsk = nil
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
        if draft.editedAsk != nil, let facts = draftFacts { return askReplace(.amount(value, facts)) }
        draft.usedAmount = value
        draft.editedAsk = nil
        self.draft = draft
    }

    /// `Select Use amount to include this figure.`: an amount typed and not used.
    public var amountPending: String? {
        guard let draft, draft.usedAmount == nil,
              !draft.amountText.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return PlanCheckDisplay.Sheet.amountPending
    }

    /// `It’s shared` or `It’s only mine` in the request: a change that rebuilds the ask asks
    /// first where the ask was edited.
    public func askShared(_ shared: Bool) async {
        if sheet == .request, draft?.editedAsk != nil, let facts = draftFacts { return askReplace(.shared(shared, facts)) }
        await setShared(shared)
    }

    private func askReplace(_ what: Replacement) {
        let question: String
        switch what {
        case .amount(let value, _):
            let unit = PlanCheckDisplay.amountText(value, currency: draftFacts?.amount?.currency)
            question = PlanCheckDisplay.Sheet.replaceWithAmount(unit)
        case .shared:
            question = PlanCheckDisplay.Sheet.replaceWithNew
        }
        replacement = what
        replaceAsked = .init(question: question, keep: PlanCheckDisplay.Sheet.keepEditing,
                             replace: PlanCheckDisplay.Sheet.replaceMessage)
    }

    /// `Keep editing`: nothing changes.
    public func keepEditing() {
        replacement = nil
        replaceAsked = nil
    }

    /// `Replace message`: the amount or the sharing goes in, and the edited text goes. Only for
    /// the draft it was asked for, and an amount only while it is still above the current limit
    /// in the same unit; otherwise nothing changes.
    public func replaceMessage() {
        guard let what = replacement else { return }
        dropReplace()
        switch what {
        case .amount(let value, let facts):
            guard var draft, let now = draftFacts, now == facts, let amount = now.amount,
                  amount.currency == facts.amount?.currency, value > amount.currentLimit else { return }
            draft.usedAmount = value
            draft.editedAsk = nil
            draft.amountText = PlanCheckDisplay.amountField(value, money: draftFacts?.amount?.currency != nil)
            amountError = nil
            self.draft = draft
        case .shared(let shared, let facts):
            guard draftFacts == facts else { return }
            draft?.editedAsk = nil
            Task { await setShared(shared) }
        }
    }

    public func removeAmount() {
        draft?.usedAmount = nil
        draft?.amountText = ""
        draft?.editedAsk = nil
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

/// One control of the window, as the views draw it and press it.
public enum PlanCheckControl: Sendable, Equatable {
    case payer(PlanTable.Payer)
    case answer(WorkAnswer)
    /// One of the follow-up's choices, pressed: on, or off again.
    case adjustment(WorkAdjustment)
    case reset(PlanCheckState.ResetAnswer.Value, LimitWeeks.EarlyReset)
    case week(PlanCheckLimit, LimitWeeks.Week)
}
