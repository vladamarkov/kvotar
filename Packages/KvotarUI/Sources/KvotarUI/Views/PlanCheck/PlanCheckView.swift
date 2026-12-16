import SwiftUI
import KvotarCore

/// The Plan check window (docs/spec/stops-and-plan-check.md, "What the window shows"): one
/// tool's conclusion, its evidence, at most one suggestion, and the rest under `Why this
/// conclusion?`. Every string comes from `PlanCheckDisplay`; this view only lays it out.
public struct PlanCheckView: View {
    @ObservedObject var viewModel: PlanCheckViewModel
    /// `Try again` after a failed read with nothing to keep.
    let retry: () -> Void
    @State private var whyOpen: Bool
    @State private var questionOpen: Bool
    @State private var showAllStops = false
    /// False draws the sheet over the window instead of presenting it: the pictures, which an
    /// offscreen window can't present a sheet in.
    let presentsSheets: Bool

    public init(viewModel: PlanCheckViewModel, retry: @escaping () -> Void = {},
                whyOpen: Bool = false, questionOpen: Bool = false, presentsSheets: Bool = true) {
        self.viewModel = viewModel
        self.retry = retry
        self.presentsSheets = presentsSheets
        _whyOpen = State(initialValue: whyOpen)
        _questionOpen = State(initialValue: questionOpen)
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if viewModel.showsToolSwitch { toolSwitch }
                content
                if let notice = viewModel.notice, viewModel.sheet == nil {
                    Text(notice)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.card)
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

    private var toolSwitch: some View {
        Picker(PlanCheckDisplay.toolSwitchSpoken, selection: Binding(
            get: { viewModel.selected }, set: { viewModel.select($0) })) {
            ForEach(viewModel.tools, id: \.self) { tool in
                Text(PlanCheckDisplay.toolName(tool)).tag(tool)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 200)
        .accessibilityLabel(PlanCheckDisplay.toolSwitchSpoken)
    }

    @ViewBuilder private var content: some View {
        switch viewModel.content {
        case .loading:
            quiet(PlanCheckDisplay.reading)
        case .noReadings(let text):
            quiet(text)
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

/// One panel. `current` false is history only: no block box, no suggestion, no copying.
struct PlanCheckPanelView: View {
    let panel: PlanCheckPanel
    let current: Bool
    let keptNote: String?
    @ObservedObject var viewModel: PlanCheckViewModel
    @Binding var whyOpen: Bool
    @Binding var questionOpen: Bool
    @Binding var showAllStops: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            identity
            if let keptNote {
                Text(keptNote)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
            }
            if current, let box = panel.blockBox { blockBox(box) }
            conclusion
            if let chart = panel.chart { chartView(chart) }
            if current { advice }
            Divider().overlay(Theme.borderLight)
            why
            question
        }
    }

    // MARK: Identity

    private var identity: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(panel.identity.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 8)
                if let payer = panel.identity.payer {
                    Text(payer)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                    PlanCheckLink(title: panel.identity.payerChange) { Task { await viewModel.flipPayer() } }
                        .accessibilityLabel(panel.identity.payerChangeSpoken)
                } else if let q = panel.identity.payerQuestion {
                    Text(q.prompt)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                    PlanCheckLink(title: q.developer) { Task { await viewModel.setPayer(.developer) } }
                    PlanCheckLink(title: q.company) { Task { await viewModel.setPayer(.company) } }
                }
            }
            if let account = panel.identity.account {
                Text(account)
                    .font(.system(size: 12))
                    .foregroundStyle(panel.identity.notIdentified ? Theme.amber : Theme.textTertiary)
            }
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

    private var conclusion: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(panel.heading)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if !panel.sentences.isEmpty {
                Text(panel.sentences.joined(separator: " "))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func chartView(_ chart: PlanCheckPanel.Chart) -> some View {
        switch chart {
        case .days(let days): PlanCheckDaysChart(chart: days)
        case .weeks(let bars, let spoken): PlanCheckWeeksChart(bars: bars, spoken: spoken)
        }
    }

    // MARK: Advice

    @ViewBuilder private var advice: some View {
        switch panel.advice {
        case .none:
            EmptyView()
        case .shown(let s):
            VStack(alignment: .leading, spacing: 6) {
                Text(s.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let line = s.line {
                    Text(line)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 14) {
                    Button(s.button) { viewModel.open(s.opens) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                    PlanCheckLink(title: PlanCheckDisplay.notNow) { Task { await viewModel.notNow() } }
                }
                .padding(.top, 4)
                if let warning = panel.adviceWarning {
                    Text(warning)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.sectionFill))
        case .setAside(let notice, let undo, let link):
            HStack(spacing: 10) {
                Text(notice)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                PlanCheckLink(title: undo) { Task { await viewModel.undoNotNow() } }
                if let link {
                    Spacer(minLength: 8)
                    PlanCheckLink(title: link) { viewModel.open(.request) }
                }
            }
        case .link(let note, let label, let opens):
            VStack(alignment: .leading, spacing: 4) {
                if let note {
                    Text(note)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                }
                PlanCheckLink(title: label) { viewModel.open(opens) }
            }
        }
    }

    // MARK: Why

    private var why: some View {
        VStack(alignment: .leading, spacing: 10) {
            DisclosureHeader(title: panel.why.title, isExpanded: whyOpen,
                             toggle: { whyOpen.toggle() }) { EmptyView() }
            if whyOpen {
                VStack(alignment: .leading, spacing: 7) {
                    small(panel.why.rule, primary: true)
                    ForEach(panel.why.facts, id: \.self) { small($0) }
                    if !panel.why.stops.isEmpty {
                        rows(showAllStops ? panel.why.allStops : panel.why.stops)
                        if let more = panel.why.showAllStops, !showAllStops {
                            PlanCheckLink(title: more) { showAllStops = true }
                        }
                    }
                    if !panel.why.dated.isEmpty { rows(panel.why.dated) }
                    ForEach(panel.why.coverage, id: \.self) { small($0) }
                    ForEach(panel.why.notes, id: \.self) { small($0) }
                    if let prices = panel.why.prices { small(prices) }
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

    private var question: some View {
        VStack(alignment: .leading, spacing: 10) {
            DisclosureHeader(title: panel.question.title, isExpanded: questionOpen,
                             toggle: { questionOpen.toggle() }) { EmptyView() }
            if questionOpen {
                VStack(alignment: .leading, spacing: 8) {
                    small(panel.question.prompt, primary: true)
                    HStack(spacing: 6) {
                        ForEach(panel.question.options, id: \.answer) { option in
                            let chosen = panel.question.chosen == option.answer
                            Button {
                                Task { await viewModel.answer(option.answer) }
                            } label: {
                                Text(option.label)
                                    .font(.system(size: 12, weight: chosen ? .semibold : .regular))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .foregroundStyle(chosen ? Theme.segmentSelectedText : Theme.textPrimary)
                                    .background(Capsule().fill(chosen ? Theme.segmentSelected : Theme.segmentTrack))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                        }
                    }
                    if panel.question.chosen != nil {
                        PlanCheckLink(title: panel.question.clear) { Task { await viewModel.answer(nil) } }
                    }
                    small(panel.question.footnote)
                }
            }
        }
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
