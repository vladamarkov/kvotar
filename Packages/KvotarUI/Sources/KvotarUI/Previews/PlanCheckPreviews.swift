import SwiftUI
import KvotarCore

/// The Plan check window in every state the pictures name, from `PlanCheckFixtures`: previews,
/// the snapshot test and the app's `KVOTAR_PLAN_CHECK_FIXTURE` draw the same states.
public enum PlanCheckPreviews {

    public struct State {
        public let viewModel: PlanCheckViewModel
        public let whyOpen: Bool
        public let questionOpen: Bool
        /// The window's hover cards, with one showing in the hover picture.
        public var cards: PlanCheckHoverCards? = nil
    }

    /// The plan's picture names, in its order.
    public static let pictures = [
        "five-hour-you-pay", "weekly-company-blocked", "monthly-company", "too-early", "room-to-spare", "fits",
        "stopped-with-credits", "weekly-saved-reset", "model", "blocked-now", "blocked-credit-limit",
        "tight-for-you", "schedule", "one-long", "model-once", "tight-week", "often-tight", "ran-out-once",
        "no-pattern",
        "too-few", "early-look", "early-look-claude", "early-look-blocked", "early-look-why", "no-table", "failed-read", "kept-and-expired", "not-identified",
        "max-or-ultra", "max", "one-tool", "no-readings",
        "claude-max-model", "codex-two-weeks", "company-paid", "nothing-read", "first-days", "reset-question",
        "week-open",
        "why-open", "question-open", "set-aside", "compare", "compare-own-price", "compare-max", "compare-max-ultra",
        "company-quiet", "request-neutral", "price", "request",
        "request-no-readings", "request-amount", "request-shared", "request-changed", "request-gone",
        "overview", "overview-company", "request-replace", "loading", "codex-over-allowance",
        "overview-compare", "hover-card",
        // Ruling 28: one tab per heading kind, the follow-up open, the Overview's details open.
        "rec-keep", "rec-keep-for-now", "rec-upgrade", "rec-downgrade", "rec-credits", "rec-ask-seat",
        "rec-ask-limit", "follow-up-open", "overview-details",
        // Evidence before advice: a reset is no run-out, no reassurance over a block, credits
        // only with spending, work details unticked in the request.
        "rec-rescues", "rec-rescues-run-out", "rec-blocked-often", "rec-stopped-often", "rec-bought-credits",
        "request-work-unticked",
        // An answer never strengthens one hit, a plan the rows can't tell named nowhere on the
        // card, Not now hiding the advice, the larger plan under Keep for now, thin evidence.
        "rec-one-off-often", "overview-max-or-ultra", "rec-set-aside", "overview-set-aside",
        "rec-fable-keep-for-now", "rec-window-90",
        // Ruling 29 a/b: the question before an answer and after each one, on the same record.
        "answer-none", "answer-never", "answer-once", "answer-a-few-times", "answer-often", "answer-not-sure",
    ]

    /// The choices a picture's fixture is drawn with: the answers that give its heading.
    static func choices(_ picture: String) -> [PlanCheckChoice] {
        switch picture {
        case "rec-upgrade", "rec-ask-seat", "rec-ask-limit": return [.answer(.often)]
        case "rec-one-off-often", "overview-max-or-ultra", "rec-set-aside", "overview-set-aside": return [.answer(.often)]
        case "rec-credits": return [.answer(.once)]
        case "answer-never": return [.answer(.never)]
        case "answer-once": return [.answer(.once)]
        case "answer-a-few-times": return [.answer(.aFewTimes)]
        case "answer-often": return [.answer(.often)]
        case "answer-not-sure": return [.answer(.notSure)]
        case "rec-blocked-often", "rec-stopped-often": return [.answer(.often)]
        case "rec-bought-credits", "request-work-unticked": return [.answer(.once), .adjustments([.boughtCredits])]
        case "follow-up-open": return [.answer(.aFewTimes), .adjustments([.switchedModels, .postponedWork])]
        default: return []
        }
    }

    /// The fixture each picture draws, where it isn't its own name.
    static func fixtureName(_ picture: String) -> String? {
        switch picture {
        case "failed-read", "no-readings", "loading": return nil
        case "overview", "overview-compare", "overview-details": return "claude-max-model"
        case "rec-one-off-often": return "model-once"
        case "overview-max-or-ultra": return "max-or-ultra"
        case "rec-set-aside", "overview-set-aside": return "max"
        case "answer-none", "answer-never", "answer-once", "answer-a-few-times", "answer-often", "answer-not-sure":
            return "max"
        case "rec-fable-keep-for-now": return "fable-twice"
        case "rec-window-90": return "one-window-90"
        case "rec-keep": return "fits"
        case "rec-keep-for-now", "rec-upgrade": return "max"
        case "rec-downgrade", "follow-up-open": return "compare-max"
        case "rec-credits": return "credits-spend"
        case "rec-rescues": return "rescues"
        case "rec-rescues-run-out": return "rescues-run-out"
        case "rec-blocked-often": return "blocked-now"
        case "rec-stopped-often": return "stopped-with-credits"
        case "rec-bought-credits": return "max"
        case "request-work-unticked": return "company-paid"
        case "rec-ask-seat": return "weekly-company-blocked"
        case "rec-ask-limit": return "company-paid"
        case "hover-card": return "weekly-company-blocked"
        case "overview-company": return "weekly-company-blocked"
        case "request-replace": return "request-amount"
        case "kept-and-expired", "one-tool", "why-open", "compare", "price": return "five-hour-you-pay"
        case "question-open": return "room-to-spare"
        case "request", "request-changed", "request-gone": return "weekly-company-blocked"
        case "request-no-readings": return "not-identified"
        case "week-open": return "reset-question"
        case "compare-max-ultra": return "compare-max"
        case "request-neutral": return "company-quiet"
        default: return picture
        }
    }

    @MainActor
    public static func state(_ picture: String, table: PlanTable?,
                             copy: @escaping PlanCheckViewModel.Copy = { _ in true }) -> State? {
        var fixture = fixtureName(picture).flatMap {
            PlanCheckFixtures.fixture($0, table: table, choices: choices(picture))
        }
        // Set aside with Not now on the conclusion it was drawn with.
        if ["rec-set-aside", "overview-set-aside"].contains(picture), let f = fixture, let name = fixtureName(picture) {
            fixture = PlanCheckFixtures.fixture(name, table: table, choices: choices(picture) + [
                .notNow(conclusion: f.panel.conclusionKey, stopRunID: f.panel.stopRunID)])
        }
        if fixtureName(picture) != nil, fixture == nil { return nil }
        let tool = fixture?.result.tool ?? .codex
        let tools: [Tool] = picture == "one-tool" ? [tool] : [.claude, .codex]
        // The Overview's second account: the other tool's own fixture.
        let other: PlanCheckFixtures.Fixture? = ["overview", "overview-compare", "overview-details", "overview-max-or-ultra",
                                                 "overview-set-aside"].contains(picture)
            ? PlanCheckFixtures.fixture("codex-two-weeks", table: table)
            : picture == "overview-company" ? PlanCheckFixtures.fixture("company-paid", table: table) : nil
        let panel = fixture?.panel
        let account = AccountKey(rawValue: "\(tool.rawValue):synthetic-window")
        let vm = PlanCheckViewModel(
            tools: tools, selected: tool,
            load: { asked, _ in
                if asked == other?.result.tool, let o = other { return .panel(o.panel) }
                guard asked == tool, let panel else { return .noReadings }
                return .panel(panel)
            },
            save: { _, _, _ in },
            copy: copy,
            clock: .fixed(fixture?.context.now ?? PlanCheckFixtures.base))
        let content: PlanCheckViewModel.Content
        switch picture {
        case "failed-read": content = .failed
        case "loading": content = .loading
        case "no-readings": content = .noReadings(PlanCheckDisplay.noReadings(tool))
        case "kept-and-expired":
            content = .kept(panel!, note: PlanCheckDisplay.pastResult(fixture!.context.now), expired: true)
        default: content = .available(panel!)
        }
        if case .loading = content {} else { vm.seed(tool, account: account, content: content) }
        if let other {
            vm.seed(other.result.tool, account: AccountKey(rawValue: "\(other.result.tool.rawValue):synthetic-window"),
                    content: .available(other.panel))
        } else {
            // Every other picture shows its tool's tab; the Overview opens first only with two.
            vm.select(tool)
        }
        switch picture {
        case "compare", "compare-own-price": vm.open(.comparison)
        case "compare-max":
            vm.open(.comparison)
            vm.setCompareTarget(.plan("claude-pro"))
        case "compare-max-ultra":
            vm.open(.comparison)
            vm.setCompareTarget(.plan("claude-ultra"))
            vm.setCompareRange(.four)
        case "price":
            vm.open(.comparison)
            vm.openPriceForm()
        case "request", "request-amount", "request-shared", "request-neutral": vm.open(.request)
        case "request-work-unticked":
            vm.open(.request)
            vm.workOpen = true
        case "request-no-readings":
            vm.open(.request)
            vm.draft?.includeReadings = false
        case "request-changed":
            vm.open(.request)
            vm.markDraftChanged()
        case "request-gone":
            // The request went while it was open: the payer is now the developer.
            vm.open(.request)
            if let gone = PlanCheckFixtures.fixture("weekly-company-blocked", table: table,
                                                    choices: [.payer(.developer)]) {
                vm.show(tool, content: .available(gone.panel))
            }
        default: break
        }
        if picture == "week-open", let row = vm.panel?.limits.first,
           let bar = row.bars.last(where: { $0.detail != nil }) {
            vm.selectWeek(row.limit, bar.period)
        }
        if picture == "request-amount" {
            vm.amountOpen = true
            vm.useSuggestedAmount()
        }
        if picture == "overview-compare" { vm.compareFromOverview(.claude) }
        if picture == "overview-details" { vm.detailsOpen = true }
        var cards: PlanCheckHoverCards?
        if picture == "hover-card" {
            cards = PlanCheckHoverCards()
            cards?.toggle("hide-suggestion")
        }
        if picture == "request-replace" {
            // An edited message, then the suggested amount: the question before it is replaced.
            vm.open(.request)
            vm.amountOpen = true
            vm.editAsk("Hi, could we talk about the monthly limit on Codex?")
            vm.useSuggestedAmount()
        }
        return State(viewModel: vm, whyOpen: picture == "why-open" || picture == "early-look-why",
                     questionOpen: picture == "question-open", cards: cards)
    }

    /// The app's `KVOTAR_PLAN_CHECK_FIXTURE`: the picture's state with working choices. They are
    /// kept in memory, and each read rebuilds the fixture over them; only the fixture's own tool
    /// is offered.
    @MainActor
    public static func interactive(_ picture: String, table: PlanTable?,
                                   copy: @escaping PlanCheckViewModel.Copy) -> State? {
        guard let shown = state(picture, table: table, copy: copy) else { return nil }
        guard let name = fixtureName(picture) else { return shown }
        let choices = ChoiceList()
        // The request that goes: the payer saved as the developer, so the window's first read
        // takes the request away from under the open sheet.
        if picture == "request-gone" { choices.add(.payer(.developer)) }
        let tool = shown.viewModel.selected
        let account = shown.viewModel.token(tool).account
        let vm = PlanCheckViewModel(
            tools: [tool], selected: tool,
            load: { _, _ in
                let made = choices.all
                guard let f = PlanCheckFixtures.fixture(name, table: table, choices: Self.choices(picture) + made) else {
                    return .noReadings
                }
                // Each payer's panel from the same choices, as the app's read gives them.
                var byPayer: [PlanTable.Payer: PlanCheckPanel] = [:]
                for payer in [PlanTable.Payer.developer, .company] {
                    byPayer[payer] = PlanCheckFixtures.fixture(name, table: table,
                                                               choices: Self.choices(picture) + made + [.payer(payer)])?.panel
                }
                return .panels(f.panel, byPayer: byPayer, variants: f.variants)
            },
            save: { _, _, choice in choices.add(choice) },
            copy: copy,
            clock: .system)
        var content = shown.viewModel.content
        if picture == "request-gone", let before = PlanCheckFixtures.fixture(name, table: table) {
            content = .available(before.panel)
        }
        vm.seed(tool, account: account, content: content)
        // These three keep their sheet when opened, to be looked at that way.
        switch picture {
        case "price":
            vm.open(.comparison)
            vm.openPriceForm()
        case "request-amount":
            vm.open(.request)
            vm.amountOpen = true
            vm.useSuggestedAmount()
        case "request-gone":
            vm.open(.request)
        default: break
        }
        return State(viewModel: vm, whyOpen: shown.whyOpen, questionOpen: shown.questionOpen)
    }

    private final class ChoiceList: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [PlanCheckChoice] = []
        var all: [PlanCheckChoice] { lock.withLock { list } }
        func add(_ choice: PlanCheckChoice) { lock.withLock { list.append(choice) } }
    }

    /// The window with its sheet drawn over it, as the pictures show it.
    @MainActor
    public static func view(_ state: State, presentsSheets: Bool = false) -> some View {
        PlanCheckView(viewModel: state.viewModel, whyOpen: state.whyOpen, questionOpen: state.questionOpen,
                      presentsSheets: presentsSheets, cards: state.cards)
    }
}

#if DEBUG
#Preview("Plan check · 5-hour") {
    if let state = PlanCheckPreviews.state("five-hour-you-pay", table: PlanTable.load()) {
        PlanCheckPreviews.view(state).frame(width: 640, height: 660)
    }
}

#Preview("Plan check · Claude Max, a model keeps running out") {
    if let state = PlanCheckPreviews.state("claude-max-model", table: PlanTable.load()) {
        PlanCheckPreviews.view(state).frame(width: 640, height: 760)
    }
}

#Preview("Plan check · Claude Max, dark") {
    if let state = PlanCheckPreviews.state("claude-max-model", table: PlanTable.load()) {
        PlanCheckPreviews.view(state).frame(width: 640, height: 760).preferredColorScheme(.dark)
    }
}

#Preview("Plan check · Codex, two weeks") {
    if let state = PlanCheckPreviews.state("codex-two-weeks", table: PlanTable.load()) {
        PlanCheckPreviews.view(state).frame(width: 640, height: 760)
    }
}

#Preview("Plan check · company pays, dark") {
    if let state = PlanCheckPreviews.state("company-paid", table: PlanTable.load()) {
        PlanCheckPreviews.view(state).frame(width: 640, height: 760).preferredColorScheme(.dark)
    }
}

#Preview("Plan check · nothing read") {
    if let state = PlanCheckPreviews.state("nothing-read", table: PlanTable.load()) {
        PlanCheckPreviews.view(state).frame(width: 640, height: 660)
    }
}

#Preview("Plan check · first days") {
    if let state = PlanCheckPreviews.state("first-days", table: PlanTable.load()) {
        PlanCheckPreviews.view(state).frame(width: 640, height: 660)
    }
}

#Preview("Plan check · a week opened, dark") {
    if let state = PlanCheckPreviews.state("week-open", table: PlanTable.load()) {
        PlanCheckPreviews.view(state).frame(width: 640, height: 760).preferredColorScheme(.dark)
    }
}

#Preview("Plan check · blocked, company") {
    if let state = PlanCheckPreviews.state("weekly-company-blocked", table: PlanTable.load()) {
        PlanCheckPreviews.view(state).frame(width: 640, height: 660)
    }
}
#endif

#if DEBUG
#Preview("Plan check · Compare plans, Max to Pro") {
    if let state = PlanCheckPreviews.state("compare-max", table: PlanTable.load()) {
        PlanCheckPreviews.view(state).frame(width: 640, height: 760)
    }
}

#Preview("Plan check · Compare plans, dark") {
    if let state = PlanCheckPreviews.state("compare-max-ultra", table: PlanTable.load()) {
        PlanCheckPreviews.view(state).frame(width: 640, height: 760).preferredColorScheme(.dark)
    }
}

#Preview("Plan check · neutral request") {
    if let state = PlanCheckPreviews.state("request-neutral", table: PlanTable.load()) {
        PlanCheckPreviews.view(state).frame(width: 640, height: 660)
    }
}
#endif
