import SwiftUI
import KvotarCore

/// The Plan check window (docs/spec/plan-check-v2.md, "The user journey"; the layout plan of
/// rulings 24 and 25): a pinned header with the Kvotar mark and `Overview · Claude · Codex`, the
/// page below it, and the window's help at the foot. Every string comes from `PlanCheckDisplay`;
/// this view only lays it out.
public struct PlanCheckView: View {
    @ObservedObject var viewModel: PlanCheckViewModel
    /// `Try again` after a failed read with nothing to keep.
    let retry: () -> Void
    @State private var whyOpen: Bool
    @State private var questionOpen: Bool
    @State private var showAllStops = false
    /// The window's hover cards (ruling 26 f).
    @StateObject private var cards: PlanCheckHoverCards
    /// False draws the sheet over the window instead of presenting it: the pictures, which an
    /// offscreen window can't present a sheet in.
    let presentsSheets: Bool

    public init(viewModel: PlanCheckViewModel, retry: @escaping () -> Void = {},
                whyOpen: Bool = false, questionOpen: Bool = false, presentsSheets: Bool = true,
                cards: PlanCheckHoverCards? = nil) {
        self.viewModel = viewModel
        _cards = StateObject(wrappedValue: cards ?? PlanCheckHoverCards())
        self.retry = retry
        self.presentsSheets = presentsSheets
        _whyOpen = State(initialValue: whyOpen)
        _questionOpen = State(initialValue: questionOpen)
    }

    public var body: some View {
        GeometryReader { geo in
            // 24 pt side margins at 640, 16 below 540 (ui-review step 1).
            let side: CGFloat = geo.size.width < 540 ? 16 : 24
            VStack(spacing: 0) {
                PlanCheckHeader(viewModel: viewModel, side: side)
                Rectangle().fill(Theme.borderLight).frame(height: 1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if viewModel.showsOverview {
                            PlanCheckOverviewView(viewModel: viewModel, narrow: geo.size.width < 540)
                        } else {
                            content
                        }
                    }
                    .padding(.horizontal, side)
                    .padding(.top, 18)
                    .padding(.bottom, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Inside the scrolling page, as in the popover: the card moves with its element.
                    .overlayPreferenceValue(PlanCheckCardAnchorKey.self) { anchors in
                        PlanCheckCardOverlay(anchors: anchors, cards: cards)
                    }
                }
                if viewModel.showsOverview, let read = viewModel.overview.footer {
                    Rectangle().fill(Theme.borderLight).frame(height: 1)
                    footer(read).padding(.horizontal, side).padding(.vertical, 8)
                }
            }
        }
        .background(Theme.card)
        .environmentObject(cards)
        .onChange(of: viewModel.page) { _ in cards.reset() }
        .sheet(isPresented: presentsSheets ? sheetShown : .constant(false)) {
            PlanCheckSheet(viewModel: viewModel)
        }
        .overlay {
            if !presentsSheets, viewModel.sheet != nil {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.25)
                    PlanCheckSheet(viewModel: viewModel)
                        .fixedSize(horizontal: false, vertical: true)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .shadow(radius: 12)
                        .padding(.horizontal, 16)
                        .padding(.top, 24)
                }
            }
        }
        .onChange(of: viewModel.panel?.conclusionKey) { _ in
            showAllStops = false
        }
        .onChange(of: viewModel.announcement) { text in
            guard let text else { return }
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    private var sheetShown: Binding<Bool> {
        Binding(get: { viewModel.sheet != nil },
                set: { if !$0 { viewModel.closeAllSheets() } })
    }

    /// On the Overview, when its results were read. The window's help is on the popover's
    /// Plan check entry, where it is chosen.
    private func footer(_ read: String) -> some View {
        HStack {
            Spacer(minLength: 8)
            Text(read).font(.system(size: 11)).foregroundStyle(Theme.textSecondary).fixedSize()
        }
    }

    @ViewBuilder private var content: some View {
        switch viewModel.content {
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                quiet(PlanCheckDisplay.loading(viewModel.selected))
            }
        case .noReadings(let text):
            VStack(alignment: .leading, spacing: 4) {
                Text(text)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                quiet(PlanCheckDisplay.noReadingsNote)
            }
        case .failed:
            VStack(alignment: .leading, spacing: 10) {
                quiet(PlanCheckDisplay.couldNotRead)
                Button(PlanCheckDisplay.tryAgain, action: retry)
            }
        case .available(let panel):
            PlanCheckPanelView(panel: panel, current: true, keptNote: nil, viewModel: viewModel,
                               whyOpen: $whyOpen, questionOpen: $questionOpen, showAllStops: $showAllStops)
        case .kept(let panel, let note, let expired):
            PlanCheckPanelView(panel: panel, current: !expired, keptNote: note, viewModel: viewModel,
                               whyOpen: $whyOpen, questionOpen: $questionOpen, showAllStops: $showAllStops)
        }
    }

    private func quiet(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: The header

/// The pinned header (ruling 25 a): the Kvotar mark, `Plan Check`, and one segmented control of
/// the pages offered. The page shown is marked by shape, weight and its selected state, never by
/// colour alone.
struct PlanCheckHeader: View {
    @ObservedObject var viewModel: PlanCheckViewModel
    let side: CGFloat

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                KvotarMarkView(style: .brandAdaptive)
                    .frame(width: 22, height: 22)
                    .accessibilityHidden(true)
                Text(PlanCheckDisplay.Overview.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
            }
            .fixedSize()
            Spacer(minLength: 8)
            PlanCheckSegments(
                items: viewModel.pages.map { page in
                    switch page {
                    case .overview: return .init(id: "overview", label: PlanCheckDisplay.Overview.page)
                    case .tool(let tool): return .init(id: tool.rawValue, label: PlanCheckDisplay.toolName(tool))
                    }
                },
                chosen: {
                    switch viewModel.page {
                    case .overview: return "overview"
                    case .tool(let tool): return tool.rawValue
                    }
                }(),
                enabled: viewModel.pages.count > 1,
                spoken: PlanCheckDisplay.Overview.spoken
            ) { id in
                if id == "overview" { viewModel.showOverview() }
                else if let tool = Tool(rawValue: id) { viewModel.select(tool) }
            }
            .fixedSize()
        }
        .padding(.horizontal, side)
        .padding(.vertical, 10)
        .frame(minHeight: 48)
        .background(Theme.sectionFill)
    }
}

/// A segmented control in the house style: a recessed track, the chosen segment raised, in
/// semibold primary ink.
struct PlanCheckSegments: View {
    struct Item: Equatable {
        let id: String
        let label: String
    }
    let items: [Item]
    let chosen: String?
    var enabled = true
    var height: CGFloat = 24
    let spoken: String
    let action: (String) -> Void

    var body: some View {
        HStack(spacing: 1) {
            ForEach(items, id: \.id) { item in
                let on = item.id == chosen
                Button { action(item.id) } label: {
                    Text(item.label)
                        .font(.system(size: 12, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
                        .padding(.horizontal, 10)
                        .frame(minHeight: height - 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(on ? Theme.card : .clear)
                            .shadow(color: .black.opacity(on ? 0.15 : 0), radius: 1.5, y: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!enabled)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.segmentTrack))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spoken)
    }
}

// MARK: Who pays

/// `Who pays for this plan?` with its info button, `Assumed from plan` while it is a guess, and
/// `I pay` / `My company` in one 26 pt segmented control (ui-review step 2).
struct PlanCheckPayerControl: View {
    let choice: PlanCheckPanel.PayerChoice
    let enabled: Bool
    /// Names this control's cards apart from another account's in the same window.
    var site = ""
    let choose: (PlanTable.Payer) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(choice.prompt)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                PlanCheckHelpButton(id: "payer-help" + site, help: choice.help)
                if let assumed = choice.assumed {
                    Text(assumed)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.amber)
                        .planCheckCard("assumed" + site, PlanCheckDisplay.Cards.assumed, focusable: true)
                }
            }
            PlanCheckSegments(items: choice.options.map { .init(id: $0.payer.rawValue, label: $0.label) },
                              chosen: choice.chosen?.rawValue, enabled: enabled, height: 26,
                              spoken: choice.prompt) { id in
                if let payer = PlanTable.Payer(rawValue: id) { choose(payer) }
            }
            .fixedSize()
        }
    }
}

/// An info button whose explanation is a hover card (ruling 26 f): hover or keyboard focus shows
/// it as the popover's do; pressing it shows or hides it at once.
struct PlanCheckHelpButton: View {
    let id: String
    let help: PlanCheckPanel.Help
    @EnvironmentObject private var cards: PlanCheckHoverCards

    var body: some View {
        Button { cards.toggle(id) } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(help.button)
        .planCheckCard(id, PlanCheckDisplay.Cards.help(help))
    }
}

// MARK: The Overview

/// The Overview (rulings 25 b, 27 b): the total with the year's under it, one card per account with
/// its recommendation, and who pays and the cost details behind one disclosure.
struct PlanCheckOverviewView: View {
    @ObservedObject var viewModel: PlanCheckViewModel
    let narrow: Bool

    var body: some View {
        let o = viewModel.overview
        VStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) { title(o); Spacer(minLength: 12); total(o) }
                VStack(alignment: .leading, spacing: 4) { title(o); total(o) }
            }
            if narrow {
                VStack(alignment: .leading, spacing: 16) { cards(o, equal: false) }
            } else {
                // Side by side, the taller card sets both heights (ruling 26 b).
                HStack(alignment: .top, spacing: 16) { cards(o, equal: true) }
                    .fixedSize(horizontal: false, vertical: true)
            }
            details(o)
        }
    }

    private func title(_ o: PlanCheckOverview) -> some View {
        Text(o.title)
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(Theme.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    /// The month's total, the 12 months' under it.
    @ViewBuilder private func total(_ o: PlanCheckOverview) -> some View {
        if let total = o.total {
            VStack(alignment: narrow ? .leading : .trailing, spacing: 2) {
                Text(total)
                    .font(.system(size: 24, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
                if let yearly = o.yearly {
                    Text(yearly).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.textSecondary)
                }
            }
            .fixedSize()
        }
    }

    private func cards(_ o: PlanCheckOverview, equal: Bool) -> some View {
        ForEach(o.cards, id: \.tool) { card in
            PlanCheckOverviewCard(card: card, viewModel: viewModel)
                .frame(maxWidth: .infinity, maxHeight: equal ? .infinity : nil, alignment: .topLeading)
        }
    }

    /// Each account's Who pays, the price notes and Compare plans, open until closed. A click
    /// on Who pays repaints the price and the total in the same frame (ruling 26 d).
    private func details(_ o: PlanCheckOverview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            DisclosureHeader(title: o.details, isExpanded: viewModel.detailsOpen,
                             toggle: { viewModel.detailsOpen.toggle() }) { EmptyView() }
            if viewModel.detailsOpen {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(o.cards.filter { $0.payer != nil }, id: \.tool) { card in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(card.title).font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.textPrimary)
                                Spacer(minLength: 8)
                                if let price = card.price {
                                    Text(price).font(.system(size: 12).monospacedDigit())
                                        .foregroundStyle(Theme.textSecondary)
                                }
                            }
                            if let payer = card.payer {
                                PlanCheckPayerControl(choice: payer, enabled: viewModel.payerEnabled(for: card.tool),
                                                      site: "-" + card.tool.rawValue) { p in
                                    viewModel.clickPayer(p, for: card.tool)
                                }
                            }
                            // A failed save stays with this account's control.
                            if let notice = card.notice {
                                Text(notice).font(.system(size: 12)).foregroundStyle(Theme.red)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach([o.totalNote, o.yearly == nil ? nil : o.yearlyNote].compactMap { $0 }, id: \.self) {
                            Text($0).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !o.links.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(o.links, id: \.tool) { link in
                                PlanCheckLink(title: link.title) { viewModel.compareFromOverview(link.tool) }
                                    .planCheckCard("compare-\(link.tool.rawValue)", PlanCheckDisplay.Cards.comparePlans)
                            }
                        }
                    }
                }
                .padding(.leading, 4)
            }
        }
    }
}

/// The recommendation's icon: a check mark to keep, a clock to keep for now, a triangle to
/// change. Shape and colour both say it.
struct PlanCheckRecommendationIcon: View {
    let kind: PlanCheckPanel.Recommendation.Kind
    var size: CGFloat = 15

    var body: some View {
        Image(systemName: name)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(colour)
            .accessibilityHidden(true)
    }

    private var name: String {
        switch kind {
        case .keep: return "checkmark.circle.fill"
        case .wait: return "clock.fill"
        case .change: return "exclamationmark.triangle.fill"
        }
    }

    private var colour: Color {
        switch kind {
        case .keep: return Theme.green
        case .wait: return Theme.textSecondary
        case .change: return Theme.amber
        }
    }
}

/// One account: tool and plan, price, the recommendation with its icon, one sentence of why with
/// the assumption as a small info mark, and `Review Claude ›`.
struct PlanCheckOverviewCard: View {
    let card: PlanCheckOverview.Card
    @ObservedObject var viewModel: PlanCheckViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(card.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if let price = card.price {
                    Text(price).font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary).fixedSize()
                }
            }
            if let note = card.note {
                Text(note).font(.system(size: 12)).foregroundStyle(Theme.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let kind = card.kind { PlanCheckRecommendationIcon(kind: kind, size: 16) }
                Text(card.heading)
                    .font(.system(size: card.kind == nil ? 13 : 18, weight: card.kind == nil ? .regular : .semibold))
                    .foregroundStyle(card.kind == nil ? Theme.textSecondary : Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            if let reason = card.reason {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(reason)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let assumes = card.assumes {
                        Image(systemName: "info.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                            .accessibilityLabel(assumes)
                            .planCheckCard("assumes-" + card.tool.rawValue, assumes, focusable: true)
                    }
                }
            }
            // Content at the top, the link at the foot of a card stretched to its neighbour.
            Spacer(minLength: 0)
            PlanCheckLink(title: card.review) { viewModel.review(card.tool) }
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}

// MARK: One tool's tab

/// One panel. `current` false is history only: no block box, no suggestion, no copying. In the
/// order of ruling 28 f, without its `‹ Overview` (ruling 33 f): the plan and account, the recommendation, its reason lines, What to do with its
/// buttons, the boxed question with its follow-up, How Kvotar decided this (closed, with the
/// evidence line, the limits and the weeks), and Who pays last.
struct PlanCheckPanelView: View {
    let panel: PlanCheckPanel
    let current: Bool
    let keptNote: String?
    @ObservedObject var viewModel: PlanCheckViewModel
    @Binding var whyOpen: Bool
    @Binding var questionOpen: Bool
    @Binding var showAllStops: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The plan and account first: the header's tabs lead back to the Overview (ruling 33 f).
            nameAndAccount
            if let notice = viewModel.notice, viewModel.sheet == nil {
                Text(notice)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            if let keptNote {
                VStack(alignment: .leading, spacing: 2) {
                    Text(keptNote).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    if !current {
                        Text(PlanCheckDisplay.couldNotRead).font(.system(size: 12)).foregroundStyle(Theme.amber)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
            }
            // While access is blocked, or stopped with credits left, the finding comes first.
            if current, let box = panel.blockBox { blockBox(box).padding(.top, 16) }
            else if current, panel.recommendation.urgent { urgentFinding.padding(.top, 16) }
            recommendation.padding(.top, 20)
            if current { actions.padding(.top, 18) }
            question.padding(.top, 20)
            Rectangle().fill(Theme.borderLight).frame(height: 1).padding(.top, 20)
            why.padding(.top, 14)
            Rectangle().fill(Theme.borderLight).frame(height: 1).padding(.top, 14)
            payer.padding(.top, 14)
        }
    }

    // MARK: Identity

    /// The tool and plan with the email beneath.
    private var nameAndAccount: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(panel.identity.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let account = panel.identity.account {
                Text(account)
                    .font(.system(size: 12))
                    .foregroundStyle(panel.identity.notIdentified ? Theme.amber : Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The payer last clicked, shown before it is read back.
    private var shownPayer: PlanCheckPanel.PayerChoice {
        viewModel.payerChoice ?? panel.identity.payerChoice
    }

    private var payer: some View {
        PlanCheckPayerControl(choice: shownPayer, enabled: current && viewModel.enabled(.payer(.developer))) { p in
            viewModel.clickPayer(p)
        }
    }

    // MARK: Conclusion

    private func blockBox(_ box: PlanCheckPanel.BlockBox) -> some View {
        (Text(box.title).fontWeight(.semibold) + Text(" ") + Text(box.sentence))
            .font(.system(size: 13))
            .foregroundStyle(Theme.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.redBg))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.red.opacity(0.35), lineWidth: 1))
            .accessibilityElement(children: .combine)
    }

    /// Stopped with credits left: the finding in an amber box above the recommendation.
    private var urgentFinding: some View {
        Text(panel.heading)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.amberBg))
    }

    /// The recommendation with its icon, then its reason lines: the finding (unless it is already
    /// said above), the heading's sentences, the cell's own notes, and the assumption.
    private var recommendation: some View {
        let rec = panel.recommendation
        let lines = panel.reasonLines(showFinding: !(current && (panel.blockBox != nil || rec.urgent)),
                                      notes: panel.recommendationShown(current: current))
        return VStack(alignment: .leading, spacing: 8) {
            // Set aside or expired: the facts alone.
            if panel.recommendationShown(current: current) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    PlanCheckRecommendationIcon(kind: rec.kind, size: 18)
                    Text(rec.heading)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
            if !lines.isEmpty {
                Text(lines.joined(separator: " "))
                    .font(.system(size: 14))
                    .lineSpacing(2)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let assumes = panel.assumes {
                Label {
                    Text(assumes).foregroundStyle(Theme.textPrimary)
                } icon: {
                    Image(systemName: "info.circle.fill").foregroundStyle(Theme.amber)
                }
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// `What to do`: its title with `Hide this suggestion` at its right end under a `Consider …`
    /// heading (ruling 33 e), its paragraph, then the primary button with Compare plans, or what the
    /// advice offers instead. Nothing where there is nothing to say or press.
    @ViewBuilder private var actions: some View {
        let sentences = panel.whatToDoSentences(current: current)
        if sentences.isEmpty {
            // No sentence: no box and no title, the controls alone.
            if panel.advice != .none || panel.compare != nil || panel.hideOffered(current: current) {
                VStack(alignment: .leading, spacing: 8) {
                    if panel.hideOffered(current: current) {
                        HStack { Spacer(minLength: 8); hideLink }
                    }
                    adviceParts
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(PlanCheckDisplay.whatToDoTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    if panel.hideOffered(current: current) { hideLink }
                }
                ForEach(sentences, id: \.self) { text in
                    Text(text)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                adviceParts
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.sectionFill))
        }
    }

    @ViewBuilder private var adviceParts: some View {
        switch panel.advice {
        case .shown(let s):
            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { suggestionButtons(s) }
                    VStack(alignment: .leading, spacing: 8) { suggestionButtons(s) }
                }
                .padding(.top, 4)
                if let warning = panel.adviceWarning {
                    Text(warning)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .setAside(let notice, let undo, let link):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text(notice)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                    PlanCheckLink(title: undo) { Task { await viewModel.undoNotNow() } }
                    if let link {
                        Spacer(minLength: 8)
                        PlanCheckLink(title: link) { viewModel.open(.request) }
                            .planCheckCard("write-link", PlanCheckDisplay.Cards.writeToAdmin)
                    }
                }
                standaloneCompare
            }
        case .link(let note, let label, let opens):
            VStack(alignment: .leading, spacing: 8) {
                if let note {
                    Text(note)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                PlanCheckLink(title: label) { viewModel.open(opens) }
                    .planCheckCard("advice-link", Self.card(opens))
                standaloneCompare
            }
        case .none:
            standaloneCompare
        }
    }

    @ViewBuilder private func suggestionButtons(_ s: PlanCheckPanel.Suggestion) -> some View {
        Button(s.button) { viewModel.open(s.opens) }
            .planCheckProminent()
            .controlSize(.large)
            .fixedSize()
            .planCheckCard("suggestion", Self.card(s.opens))
        if let compare = panel.compare {
            Button(compare) { viewModel.open(.comparison) }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .fixedSize()
                .planCheckCard("compare", PlanCheckDisplay.Cards.comparePlans)
        }
    }

    private var hideLink: some View {
        PlanCheckHideLink { Task { await viewModel.notNow() } }
    }

    /// The card of a control that opens `opens`.
    static func card(_ opens: PlanCheckPanel.Opens) -> String {
        opens == .request ? PlanCheckDisplay.Cards.writeToAdmin : PlanCheckDisplay.Cards.comparePlans
    }

    @ViewBuilder private var standaloneCompare: some View {
        if let compare = panel.compare {
            Button(compare) { viewModel.open(.comparison) }
                .planCheckProminent()
                .controlSize(.large)
                .planCheckCard("compare", PlanCheckDisplay.Cards.comparePlans)
        }
    }

    // MARK: Why

    /// Grouped: the rule, the dated evidence, then coverage, with 12 pt between groups.
    private var why: some View {
        VStack(alignment: .leading, spacing: 10) {
            DisclosureHeader(title: panel.why.title, isExpanded: whyOpen,
                             toggle: { whyOpen.toggle() }) { EmptyView() }
            if whyOpen {
                VStack(alignment: .leading, spacing: 12) {
                    if let basis = panel.basis { small(basis) }
                    if case .days(let days)? = panel.chart { PlanCheckDaysChart(chart: days) }
                    if !panel.limits.isEmpty {
                        PlanCheckLimitsSection(panel: panel, current: current, viewModel: viewModel)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        small(panel.why.rule, primary: true)
                        ForEach(panel.why.facts, id: \.self) { small($0) }
                    }
                    if !panel.why.stops.isEmpty || !panel.why.dated.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            if !panel.why.stops.isEmpty {
                                rows(showAllStops ? panel.why.allStops : panel.why.stops)
                                if let more = panel.why.showAllStops, !showAllStops {
                                    PlanCheckLink(title: more) { showAllStops = true }
                                }
                            }
                            if !panel.why.dated.isEmpty { rows(panel.why.dated) }
                        }
                    }
                    let rest = panel.why.coverage + panel.why.notes + [panel.why.prices].compactMap { $0 }
                    if !rest.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(rest, id: \.self) { small($0) }
                        }
                    }
                }
            }
        }
    }

    private func rows(_ rows: [LabeledRow]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.label)
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 8)
                    Text(row.value)
                        .foregroundStyle(Theme.textPrimary)
                        .multilineTextAlignment(.trailing)
                }
                .font(.system(size: 12).monospacedDigit())
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func small(_ text: String, primary: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(primary ? Theme.textPrimary : Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: The question

    /// Above the long history, because an answer can change the advice (ui-review step 4): the
    /// question and `In the last 30 days · Optional`, its five answers beside it where they fit,
    /// where the answer is kept, and how to clear it once given.
    private var question: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    questionPrompt
                    Spacer(minLength: 8)
                    answers
                }
                VStack(alignment: .leading, spacing: 8) {
                    questionPrompt
                    answers
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(panel.question.spoken)
            // The rule for the answer held, right under the answers (ruling 33 a).
            small(panel.question.effect, primary: true)
            if let followUp = panel.question.followUp { self.followUp(followUp).padding(.top, 8) }
            small(PlanCheckDisplay.questionFootnote(panel.question))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border, lineWidth: 1))
    }

    /// `How did you adjust your work?` · `Select all that apply`: any number chosen.
    private func followUp(_ f: PlanCheckPanel.FollowUp) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(f.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Text(f.hint).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            PlanCheckFlow(spacing: 6) {
                ForEach(f.options, id: \.adjustment) { option in
                    PlanCheckChip(label: option.label, chosen: f.chosen.contains(option.adjustment),
                                  enabled: current && viewModel.enabled(.adjustment(option.adjustment))) {
                        viewModel.press(.adjustment(option.adjustment))
                    }
                }
            }
            small(f.rule)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(f.title)
    }

    private var questionPrompt: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(panel.question.prompt)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(panel.question.span)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
        }
    }

    /// On one line where it fits, else three and two.
    private var answers: some View {
        let options = panel.question.options
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { chips(options[...]) }.fixedSize()
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) { chips(options.prefix(3)) }.fixedSize()
                HStack(spacing: 6) { chips(options.dropFirst(3)) }.fixedSize()
            }
        }
    }

    private func chips(_ options: ArraySlice<PlanCheckPanel.QuestionOption>) -> some View {
        ForEach(options, id: \.answer) { option in
            PlanCheckChip(label: option.label, chosen: panel.question.chosen == option.answer,
                          enabled: current && viewModel.enabled(.answer(option.answer))) {
                viewModel.press(.answer(option.answer))
            }
        }
    }
}

/// Chips left to right, wrapping to the next line where the row is full.
struct PlanCheckFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        let width = rows.map { $0.last.map { $0.x + $0.size.width } ?? 0 }.max() ?? 0
        let height = rows.last?.map { $0.y + $0.size.height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var index = 0
        for row in arrange(width: bounds.width, subviews) {
            for item in row {
                subviews[index].place(at: CGPoint(x: bounds.minX + item.x, y: bounds.minY + item.y),
                                      proposal: ProposedViewSize(item.size))
                index += 1
            }
        }
    }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> [[(x: CGFloat, y: CGFloat, size: CGSize)]] {
        var rows: [[(x: CGFloat, y: CGFloat, size: CGSize)]] = [[]]
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                rows.append([])
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            rows[rows.count - 1].append((x, y, size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return rows
    }
}

/// `Hide this suggestion` (ruling 33 e): a quiet link at the right end of the `What to do` title
/// line, with its hover hint. Tab reaches it as it reaches the popover's plan row, and Return or
/// Space hides; it takes focus only from the Tab key, and only then draws its focus ring and
/// underline (`keyboardOnlyFocus`). One accessibility button named by its label.
struct PlanCheckHideLink: View {
    let action: () -> Void
    @State private var ring = false

    var body: some View {
        Button(action: action) {
            Text(PlanCheckDisplay.hideSuggestion)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .underline(ring)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .keyboardOnlyFocus(mark: $ring)
        .focusEffectDisabled()
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                .padding(-3)
                .opacity(ring ? 1 : 0)
                .allowsHitTesting(false)
        )
        .onKeyPress(keys: [.return, .space]) { _ in
            action()
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(PlanCheckDisplay.hideSuggestion))
        .accessibilityAction { action() }
        .planCheckCard("hide-suggestion", PlanCheckDisplay.Cards.hideSuggestion)
    }
}

/// A plain text link: a real button, reachable from the keyboard.
struct PlanCheckLink: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(Theme.blue)
        }
        .buttonStyle(.plain)
    }
}
