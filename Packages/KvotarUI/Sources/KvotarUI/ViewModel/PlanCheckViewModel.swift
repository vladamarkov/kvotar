import Foundation
import KvotarCore

/// The Plan check window's state (docs/spec/stops-and-plan-check.md, "What the window shows").
/// Main actor, no store: `load`, `save` and `copy` come from the app. For each tool it holds what
/// is shown; it also holds the open sheet and the request's draft, which are never stored.
///
/// One flag for each tool, "facts not confirmed since the last change", keeps `Copy message` off:
/// a committed run write, a saved choice, a passed deadline, a wake and an account change raise
/// it, and only a successful read that started after the latest change clears it.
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

    /// The account a load, a save or a copy belongs to: its key and the number of the activation
    /// that made it live, so A → B → A drops what was started for the first A.
    public struct Token: Sendable, Equatable {
        public let account: AccountKey?
        public let activation: Int
    }

    public typealias Load = @Sendable (Tool, AccountKey) async throws -> Loaded
    public typealias Save = @Sendable (Tool, AccountKey, PlanCheckChoice) async throws -> Void

    @Published public private(set) var tools: [Tool]
    @Published public var selected: Tool
    @Published public private(set) var contents: [Tool: Content] = [:]
    @Published public var sheet: Sheet?
    @Published public var draft: PlanCheckDraft?
    /// The facts the open draft was written from.
    @Published public private(set) var draftFacts: PlanCheckRequest.Facts?
    /// The facts changed from outside: the sheet shows `The readings behind this message changed.`
    @Published public internal(set) var draftChanged = false
    @Published public private(set) var copied = false
    /// `Couldn’t save that. Nothing changed.` or `Saved, but this page couldn’t update.`
    @Published public private(set) var notice: String?
    /// The request sheet's two closed parts, open or not; reset with each new draft.
    @Published public var workOpen = false
    @Published public var amountOpen = false
    @Published public var priceText = ""
    @Published public private(set) var priceError: String?
    @Published public private(set) var amountError: String?
    /// A new conclusion, said once to VoiceOver.
    @Published public private(set) var announcement: String?

    private let load: Load
    private let save: Save
    private let copy: @MainActor (String) -> Void
    private let now: () -> Date

    private var accounts: [Tool: AccountKey] = [:]
    private var activation: [Tool: Int] = [:]
    private var changes: [Tool: Int] = [:]
    private var confirmed: [Tool: Int] = [:]
    private var reading: Set<Tool> = []
    private var again: Set<Tool> = []
    /// A change made here to the draft's own facts (`It’s shared`): the next read rebuilds the
    /// draft in place instead of ending it.
    private var ownChange: Tool?
    private var expiry: [Tool: Task<Void, Never>] = [:]

    public init(tools: [Tool], selected: Tool? = nil, load: @escaping Load, save: @escaping Save,
                copy: @escaping @MainActor (String) -> Void, now: @escaping () -> Date = Date.init) {
        self.tools = tools
        self.selected = selected ?? tools.first ?? .claude
        self.load = load
        self.save = save
        self.copy = copy
        self.now = now
    }

    // MARK: What the view reads

    public var showsToolSwitch: Bool { tools.count > 1 }

    public var content: Content {
        guard tools.contains(selected) else { return .noReadings(PlanCheckDisplay.noToolReadings) }
        return contents[selected] ?? .loading
    }

    /// The panel shown, kept or live.
    public var panel: PlanCheckPanel? {
        switch content {
        case .available(let p), .kept(let p, _, _): return p
        default: return nil
        }
    }

    /// Whether the panel may offer a suggestion, a block box and a copy: live, or kept but not
    /// yet past its own `recheckAt`.
    public var isCurrent: Bool {
        switch content {
        case .available: return true
        case .kept(_, _, let expired): return !expired
        default: return false
        }
    }

    public var isConfirmed: Bool { (confirmed[selected] ?? 0) == (changes[selected] ?? 0) }

    public var canCopy: Bool {
        guard case .available(let p) = content, sheet == .request, !draftChanged, isConfirmed,
              let facts = draftFacts, p.request?.facts == facts else { return false }
        return true
    }

    public var message: String? {
        guard let facts = draftFacts, let draft else { return nil }
        return PlanCheckDisplay.message(facts, draft: draft)
    }

    /// Shows `content` for `tool` without a read: previews, pictures and the app's fixture.
    func seed(_ tool: Tool, account: AccountKey?, content: Content) {
        accounts[tool] = account
        contents[tool] = content
        if case .available = content { readAt[tool] = now() }
    }

    // MARK: Tools and accounts

    public func setTools(_ tools: [Tool]) {
        self.tools = tools
        if !tools.contains(selected), let first = tools.first { selected = first }
    }

    public func select(_ tool: Tool) {
        guard tool != selected else { return }
        closeSheet()
        selected = tool
    }

    /// The account that is live for `tool` changed: its panel, sheet and draft go now, before
    /// any await, and anything started for the old account is dropped when it lands.
    public func accountChanged(_ tool: Tool, to account: AccountKey?) {
        activation[tool, default: 0] += 1
        accounts[tool] = account
        contents[tool] = nil
        changes[tool, default: 0] += 1
        expiry[tool]?.cancel()
        if tool == selected { closeSheet() }
    }

    public func token(_ tool: Tool) -> Token {
        Token(account: accounts[tool], activation: activation[tool] ?? 0)
    }

    /// Something the facts depend on changed: a run write, a deadline, a wake.
    public func markChanged(_ tool: Tool) {
        changes[tool, default: 0] += 1
    }

    // MARK: Reading

    /// Reads `tool` again. One read at a time: requests during a read give one more after it.
    public func reload(_ tool: Tool) async {
        guard !reading.contains(tool) else {
            again.insert(tool)
            return
        }
        reading.insert(tool)
        defer { reading.remove(tool) }
        repeat {
            again.remove(tool)
            _ = await readOnce(tool)
        } while again.contains(tool)
    }

    /// One read; true when it succeeded and still belongs to the live account.
    @discardableResult
    private func readOnce(_ tool: Tool) async -> Bool {
        let token = token(tool)
        let started = changes[tool] ?? 0
        guard let account = token.account else {
            contents[tool] = .noReadings(PlanCheckDisplay.noReadings(tool))
            confirmed[tool] = started
            return true
        }
        if contents[tool] == nil { contents[tool] = .loading }
        do {
            let loaded = try await load(tool, account)
            guard self.token(tool) == token else { return false }
            switch loaded {
            case .noReadings:
                contents[tool] = .noReadings(PlanCheckDisplay.noReadings(tool))
            case .panel(let panel):
                let before = self.panel(of: tool)
                contents[tool] = .available(panel)
                readAt[tool] = now()
                if let before, before.conclusionKey != panel.conclusionKey { announcement = panel.heading }
                expiry[tool]?.cancel()
            }
            if started == (changes[tool] ?? 0) { confirmed[tool] = started }
            settleDraft(tool)
            return true
        } catch {
            guard self.token(tool) == token else { return false }
            keepAfterFailure(tool)
            return false
        }
    }

    private func panel(of tool: Tool) -> PlanCheckPanel? {
        switch contents[tool] {
        case .available(let p)?, .kept(let p, _, _)?: return p
        default: return nil
        }
    }

    /// Rule 6 can't be kept as history: it gives way to the plain failed state.
    private func keepAfterFailure(_ tool: Tool) {
        guard let kept = panel(of: tool), kept.conclusionKey != "rule_6" else {
            contents[tool] = .failed
            return
        }
        let at = readAt[tool] ?? now()
        let expired = now() >= kept.recheckAt
        contents[tool] = .kept(kept, note: PlanCheckDisplay.keptFrom(at), expired: expired)
        if !expired { scheduleExpiry(tool, at: kept.recheckAt) }
    }

    /// When the panel shown for each tool was read.
    private var readAt: [Tool: Date] = [:]

    private func scheduleExpiry(_ tool: Tool, at: Date) {
        expiry[tool]?.cancel()
        let delay = max(0, at.timeIntervalSince(now()))
        expiry[tool] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.expireKept(tool)
        }
    }

    /// The kept panel's own `recheckAt` passed: history only.
    public func expireKept(_ tool: Tool) {
        guard case .kept(let p, let note, false)? = contents[tool] else { return }
        contents[tool] = .kept(p, note: note, expired: true)
        if tool == selected, sheet != nil { closeSheet() }
    }

    // MARK: Choices

    /// Saves one choice for the selected tool, then reads again.
    public func choose(_ choice: PlanCheckChoice) async {
        let tool = selected
        let token = token(tool)
        guard let account = token.account else { return }
        notice = nil
        markChanged(tool)
        do {
            try await save(tool, account, choice)
        } catch {
            guard self.token(tool) == token else { return }
            notice = PlanCheckDisplay.couldNotSave
            return
        }
        guard self.token(tool) == token else { return }
        if case .shared = choice, sheet == .request { ownChange = tool }
        if !(await readAfterSave(tool)) { notice = PlanCheckDisplay.savedNotRead }
    }

    private func readAfterSave(_ tool: Tool) async -> Bool {
        if reading.contains(tool) {
            again.insert(tool)
            await reload(tool)
            return isConfirmed
        }
        reading.insert(tool)
        defer { reading.remove(tool) }
        let ok = await readOnce(tool)
        while again.contains(tool) {
            again.remove(tool)
            _ = await readOnce(tool)
        }
        return ok
    }

    public func notNow() async {
        guard let p = panel, isCurrent else { return }
        await choose(.notNow(conclusion: p.conclusionKey, stopRunID: p.stopRunID))
    }

    public func undoNotNow() async { await choose(.undoNotNow) }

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
        copied = false
        switch opens {
        case .comparison:
            sheet = p.comparison == nil ? nil : .comparison
        case .request:
            guard let request = p.request else { return }
            draftFacts = request.facts
            draft = PlanCheckDraft(facts: request.facts)
            draftChanged = false
            amountError = nil
            workOpen = false
            amountOpen = false
            sheet = .request
        }
    }

    public func openPriceForm() {
        guard let form = panel?.comparison?.priceForm else { return }
        priceText = form.entered ?? ""
        priceError = nil
        sheet = .price
    }

    public func closeSheet() {
        if sheet == .price, panel?.comparison != nil {
            sheet = .comparison
            return
        }
        sheet = nil
        draft = nil
        draftFacts = nil
        draftChanged = false
        copied = false
        ownChange = nil
    }

    public func closeAllSheets() {
        sheet = nil
        draft = nil
        draftFacts = nil
        draftChanged = false
        copied = false
        ownChange = nil
    }

    /// `Use my price`: above 0, in US dollars, for the plan on record.
    public func useMyPrice() async {
        guard let form = panel?.comparison?.priceForm else { return }
        guard let value = Self.decimal(priceText), value > 0 else {
            priceError = form.error
            return
        }
        priceError = nil
        await choose(.price(amount: "\(value)", currency: form.currency, rows: form.rows, word: form.word))
        if notice == nil { sheet = .comparison }
    }

    public func clearPrice() async {
        await choose(.clearPrice)
        if notice == nil { sheet = .comparison }
    }

    /// `Start again`: a new draft from the facts now shown, if there is still a request.
    public func startAgain() {
        guard let request = panel?.request else {
            closeAllSheets()
            return
        }
        draftFacts = request.facts
        draft = PlanCheckDraft(facts: request.facts)
        draftChanged = false
        copied = false
    }

    // MARK: The amount

    public func useSuggestedAmount() {
        guard var draft, let amount = draftFacts?.amount, let value = amount.suggested else { return }
        draft.usedAmount = value
        draft.amountText = PlanCheckDisplay.amountText(value, currency: amount.currency)
        amountError = nil
        self.draft = draft
    }

    /// `Use`: a typed amount above the current limit.
    public func useTypedAmount() {
        guard var draft, let amount = draftFacts?.amount else { return }
        let text = draft.amountText.replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: "€", with: "").replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard let value = Self.decimal(text), value > amount.currentLimit else {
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

    /// Copies exactly the preview's string, after checking the flag again.
    public func copyMessage() {
        guard canCopy, let text = message else { return }
        copy(text)
        copied = true
    }

    // MARK: The draft and its facts

    private func settleDraft(_ tool: Tool) {
        guard tool == selected, let open = draftFacts else {
            if ownChange == tool { ownChange = nil }
            return
        }
        let facts = panel(of: tool)?.request?.facts
        if facts == open { return }
        if ownChange == tool, let facts, isConfirmed {
            // Rebuilt in place: the ask changes, the amount goes, the ticks stay.
            draftFacts = facts
            draft?.usedAmount = nil
            draft?.amountText = ""
            ownChange = nil
            return
        }
        draftChanged = true
        copied = false
    }

    static func decimal(_ text: String) -> Decimal? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        return Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX"))
    }
}
