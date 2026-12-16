import SwiftUI
import KvotarCore

/// The Plan check window in every state the pictures name, from `PlanCheckFixtures`: previews,
/// the snapshot test and the app's `KVOTAR_PLAN_CHECK_FIXTURE` draw the same states.
public enum PlanCheckPreviews {

    public struct State {
        public let viewModel: PlanCheckViewModel
        public let whyOpen: Bool
        public let questionOpen: Bool
    }

    /// The plan's picture names, in its order.
    public static let pictures = [
        "five-hour-you-pay", "weekly-company-blocked", "monthly-company", "too-early", "room-to-spare", "fits",
        "stopped-with-credits", "weekly-saved-reset", "model", "blocked-now", "blocked-credit-limit",
        "tight-for-you", "schedule", "one-long", "model-once", "tight-week", "often-tight", "ran-out-once",
        "no-pattern",
        "too-few", "early-sign", "no-table", "failed-read", "kept-and-expired", "not-identified",
        "max-or-ultra", "one-tool", "no-readings",
        "why-open", "question-open", "set-aside", "compare", "compare-own-price", "price", "request",
        "request-no-readings", "request-amount", "request-shared", "request-changed",
    ]

    /// The fixture each picture draws, where it isn't its own name.
    static func fixtureName(_ picture: String) -> String? {
        switch picture {
        case "failed-read", "no-readings": return nil
        case "kept-and-expired", "one-tool", "why-open", "compare", "price": return "five-hour-you-pay"
        case "question-open": return "room-to-spare"
        case "request", "request-changed": return "weekly-company-blocked"
        case "request-no-readings": return "not-identified"
        default: return picture
        }
    }

    @MainActor
    public static func state(_ picture: String, table: PlanTable?,
                             copy: @escaping @MainActor (String) -> Void = { _ in }) -> State? {
        let fixture = fixtureName(picture).flatMap { PlanCheckFixtures.fixture($0, table: table) }
        if fixtureName(picture) != nil, fixture == nil { return nil }
        let tool = fixture?.result.tool ?? .codex
        let tools: [Tool] = picture == "one-tool" ? [tool] : [.claude, .codex]
        let panel = fixture?.panel
        let account = AccountKey(rawValue: "\(tool.rawValue):synthetic-window")
        let vm = PlanCheckViewModel(
            tools: tools, selected: tool,
            load: { asked, _ in
                guard asked == tool, let panel else { return .noReadings }
                return .panel(panel)
            },
            save: { _, _, _ in },
            copy: copy,
            now: { fixture?.context.now ?? PlanCheckFixtures.base })
        let content: PlanCheckViewModel.Content
        switch picture {
        case "failed-read": content = .failed
        case "no-readings": content = .noReadings(PlanCheckDisplay.noReadings(tool))
        case "kept-and-expired":
            content = .kept(panel!, note: PlanCheckDisplay.keptFrom(fixture!.context.now), expired: true)
        default: content = .available(panel!)
        }
        vm.seed(tool, account: account, content: content)
        switch picture {
        case "compare", "compare-own-price": vm.open(.comparison)
        case "price":
            vm.open(.comparison)
            vm.openPriceForm()
        case "request", "request-amount", "request-shared": vm.open(.request)
        case "request-no-readings":
            vm.open(.request)
            vm.draft?.includeReadings = false
        case "request-changed":
            vm.open(.request)
            vm.draftChanged = true
        default: break
        }
        if picture == "request-amount" {
            vm.amountOpen = true
            vm.useSuggestedAmount()
        }
        return State(viewModel: vm, whyOpen: picture == "why-open", questionOpen: picture == "question-open")
    }

    /// The window with its sheet drawn over it, as the pictures show it.
    @MainActor
    public static func view(_ state: State, presentsSheets: Bool = false) -> some View {
        PlanCheckView(viewModel: state.viewModel, whyOpen: state.whyOpen, questionOpen: state.questionOpen,
                      presentsSheets: presentsSheets)
    }
}

#if DEBUG
#Preview("Plan check · 5-hour") {
    if let state = PlanCheckPreviews.state("five-hour-you-pay", table: PlanTable.load()) {
        PlanCheckPreviews.view(state).frame(width: 640, height: 660)
    }
}

#Preview("Plan check · blocked, company") {
    if let state = PlanCheckPreviews.state("weekly-company-blocked", table: PlanTable.load()) {
        PlanCheckPreviews.view(state).frame(width: 640, height: 660)
    }
}
#endif
