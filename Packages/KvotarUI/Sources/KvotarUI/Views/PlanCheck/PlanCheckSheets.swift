import SwiftUI
import KvotarCore

/// The window's sheet: the comparison, the price form, or the request preview. Esc closes it.
/// The view model closes a comparison or a price form whose panel no longer has one, and turns a
/// request whose facts went into the changed state, so a sheet is never blank.
struct PlanCheckSheet: View {
    @ObservedObject var viewModel: PlanCheckViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let notice = viewModel.notice {
                Text(notice)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
            }
            switch viewModel.sheet {
            case .comparison?:
                if let c = viewModel.compareSheet {
                    PlanCheckCompareSheetView(sheet: c, options: viewModel.panel?.comparison, viewModel: viewModel)
                }
            case .price?:
                if let form = viewModel.panel?.priceForm { PlanCheckPriceSheet(form: form, viewModel: viewModel) }
            case .request?:
                PlanCheckRequestSheet(viewModel: viewModel)
            case nil:
                EmptyView()
            }
        }
        .frame(minWidth: 360, idealWidth: viewModel.sheet == .comparison ? 580 : 480,
               maxWidth: viewModel.sheet == .comparison ? 600 : 480)
        .background(Theme.card)
    }
}

// MARK: Compare plans

/// Compare plans: the scale, the range, the summary and each limit's weeks against the selected
/// allowance. Everything it says comes from `PlanCheckCompareSheet`; the suggestion's options sit
/// under `Other options`.
struct PlanCheckCompareSheetView: View {
    let sheet: PlanCheckCompareSheet
    let options: PlanCheckComparison?
    @ObservedObject var viewModel: PlanCheckViewModel
    /// False for the picture test, which draws the content at its whole height.
    var scrolls = true
    /// Pictures and tests open `Details` from the start.
    var detailsOpen = false
    /// The fit test's probe: where the slider, the range selector, the scrolling body, the
    /// verdict title, Details link, the open Details and each row's label were placed.
    var placed: ((Part, CGRect) -> Void)? = nil
    enum Part: Hashable { case slider, ranges, body, title, detailsLink, details, label(String) }
    @State private var optionsOpen = false
    @State private var detailsToggled = false

    /// The header is pinned and never changes height while the slider moves (ui-review step 8,
    /// as revised): the title and `Done`, the scale with its price row always reserved, and the
    /// weeks control, always `Weeks 4 8 12`. No part of it is chosen by fitting, so the slider is
    /// one view, never rebuilt mid-drag. A hairline, then the one scrolling body, which starts
    /// with the verdict.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            Rectangle().fill(Theme.borderLight).frame(height: 1)
            if scrolls {
                ScrollViewReader { proxy in
                    ScrollView { content.id(Part.body) }
                        .onChange(of: sheet.range) { proxy.scrollTo(Part.body, anchor: .top) }
                        .frame(minHeight: 100, idealHeight: 400)
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { placed?(.body, $0) }
                }
            } else {
                content
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // It may wrap: the account's name, never the target, decides its height.
                Text(sheet.heading)
                    .font(.system(size: 15, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if let link = sheet.priceLink {
                    PlanCheckLink(title: link) { viewModel.openPriceForm() }.fixedSize()
                }
                Button(sheet.done) { viewModel.closeAllSheets() }
                    .keyboardShortcut(.cancelAction)
                    .planCheckProminent(defaultAction: true)
                    .fixedSize()
            }
            scale
            ranges
        }
    }

    /// `Weeks 4 8 12` at every width; each spoken in full.
    private var ranges: some View {
        HStack(spacing: 4) {
            Text(sheet.rangeShort).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            ForEach(sheet.ranges, id: \.label) { option in
                PlanCheckChip(label: option.short, chosen: option.range == sheet.range,
                              enabled: viewModel.isCurrent) { viewModel.setCompareRange(option.range) }
                    .accessibilityLabel(option.label)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(sheet.rangeSpoken)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { placed?(.ranges, $0) }
    }

    /// The verdict, the one line under it, `Details ›` with the rest, and the assumption, which
    /// stays outside Details.
    private var verdict: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 3) {
                Text(sheet.summaryTitle).font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { placed?(.title, $0) }
                if let lead = sheet.lead {
                    Text(lead).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if !sheet.details.isEmpty {
                let open = detailsOpen != detailsToggled
                PlanCheckLink(title: open ? sheet.hideDetailsLabel : sheet.detailsLabel) { detailsToggled.toggle() }
                    .fixedSize()
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { placed?(.detailsLink, $0) }
                    .accessibilityAddTraits(open ? .isSelected : [])
                if open {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(sheet.details, id: \.self) { line in
                            Text(line).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { placed?(.details, $0) }
                }
            }
            if let assumes = sheet.assumes {
                Text(assumes).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            verdict
            VStack(alignment: .leading, spacing: 4) {
                Text(sheet.rowsTitle).font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                availability(sheet.availability.shared)
            }
            legend
            ForEach(sheet.limits, id: \.limit) { limit in limitView(limit) }
            if let options, !options.options.isEmpty {
                DisclosureHeader(title: PlanCheckDisplay.Compare.otherOptions, titleFont: .system(size: 12, weight: .regular),
                                 isExpanded: optionsOpen, toggle: { optionsOpen.toggle() }) { EmptyView() }
                if optionsOpen {
                    ForEach(Array(options.options.enumerated()), id: \.offset) { _, row in optionRow(row) }
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                ForEach(sheet.foot, id: \.self) { line in
                    Text(line).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The bars' key: recorded use, the selected allowance, use past it.
    private var legend: some View {
        HStack(spacing: 12) {
            ForEach(Array(zip(sheet.legend, [Theme.blue, Theme.meterTrack, Theme.red])), id: \.0) { word, color in
                HStack(spacing: 4) {
                    Capsule().fill(color).frame(width: 14, height: 6)
                    Text(word).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// Labelled ends, a clear `100% · Current` mark and the named plans that can be selected. Each
    /// line keeps its height whatever is selected: the price row is reserved when empty.
    private var scale: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(sheet.value).font(.system(size: 15, weight: .semibold)).monospacedDigit()
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(sheet.selected).font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(sheet.caption).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                Text(sheet.price ?? " ").font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            HStack(spacing: 6) {
                Text("\(Int(sheet.minimum))%").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                Slider(value: Binding(get: { sheet.percent }, set: { viewModel.setComparePercent($0) }),
                       in: sheet.minimum...sheet.maximum)
                    .disabled(!viewModel.isCurrent)
                    .accessibilityLabel(sheet.sliderSpoken)
                    .accessibilityValue(sheet.sliderValueSpoken)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { placed?(.slider, $0) }
                Text("\(Int(sheet.maximum))%").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    ForEach(sheet.marks, id: \.name) { mark in
                        let x = (mark.percent - sheet.minimum) / (sheet.maximum - sheet.minimum) * geo.size.width
                        let chosen = mark.target == currentTarget
                        Button { viewModel.setCompareTarget(mark.target) } label: {
                            VStack(spacing: 0) {
                                Text(mark.target == nil ? sheet.currentMark : mark.name)
                                    .font(.system(size: 11, weight: chosen ? .semibold : .regular))
                                    .underline(chosen)
                                if let price = mark.price {
                                    Text(price).font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                                }
                            }
                            .fixedSize()
                        }
                        .buttonStyle(.plain)
                        .disabled(!viewModel.isCurrent)
                        .accessibilityLabel(mark.spoken)
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                        .position(x: min(max(x, 40), geo.size.width - 40), y: 14)
                    }
                }
            }
            .frame(height: 30)
            if sheet.smallerEnd != nil || sheet.largerEnd != nil {
                // Plain words, not choices: Kvotar can't place these plans on the scale.
                HStack(alignment: .firstTextBaseline) {
                    Text(sheet.smallerEnd ?? "")
                    Spacer(minLength: 8)
                    Text(sheet.largerEnd ?? "")
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
            if let hint = sheet.hint {
                Text(hint).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.sectionFill))
    }

    private var currentTarget: PlanComparison.Target? {
        sheet.marks.first { $0.name == sheet.selected }?.target
            ?? (sheet.selected == PlanCheckDisplay.Compare.currentName ? nil : .custom(percent: sheet.percent))
    }

    @ViewBuilder private func availability(_ line: String?) -> some View {
        if let line {
            Text(line).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Rows of at least 24 pt: 12 pt dates and values, 8 pt rails; a missing or unprojected value
    /// has no rail. Below 480 pt notes go under the row.
    private func limitView(_ limit: PlanCheckCompareSheet.Limit) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(limit.name).font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            availability(sheet.availability.byLimit[limit.limit])
            if let note = limit.note {
                Text(note).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(limit.rows, id: \.period) { row in
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        rowLine(row)
                        notes(row).frame(width: 110, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        rowLine(row)
                        notes(row).padding(.leading, labelWidth + 8)
                    }
                }
                .frame(minHeight: 24)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.spoken)
            }
        }
    }

    /// Wider, in two lines at most, where a Codex window is labelled by its range.
    private var labelWidth: CGFloat { sheet.rangeLabels ? 128 : 96 }

    private func rowLine(_ row: PlanCheckCompareSheet.Row) -> some View {
        HStack(spacing: 8) {
            Text(row.label).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .lineLimit(sheet.rangeLabels ? 2 : 1)
                .minimumScaleFactor(sheet.rangeLabels ? 1 : 0.85)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { placed?(.label(row.label), $0) }
                .frame(width: labelWidth, alignment: .leading)
            PlanCheckCompareRail(fill: row.fill, track: row.track, full: row.full)
                .frame(minWidth: 52)
                .frame(height: 14)
            Text(row.value).font(.system(size: 12, weight: .medium)).monospacedDigit()
                .frame(width: 50, alignment: .trailing)
        }
    }

    private func notes(_ row: PlanCheckCompareSheet.Row) -> some View {
        Text(row.notes.joined(separator: " · ")).font(.system(size: 11))
            .foregroundStyle(Theme.textSecondary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func optionRow(_ row: PlanCheckComparison.Row) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(row.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            ForEach(row.lines, id: \.self) { line in
                Text(line).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.sectionFill))
        .accessibilityElement(children: .contain)
    }
}

/// One week's rail, on the sheet's fixed scale: the grey track is the selected allowance and
/// moves with the slider; the fill is the recorded use and stays put; use past the track is red.
/// No minimum length: the figure beside it always says the amount.
struct PlanCheckCompareRail: View {
    let fill: Double?
    let track: Double?
    var full = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                if let fill, let track {
                    Capsule().fill(Theme.segmentTrack).frame(height: 8)
                    // The allowance's end, drawn as the old 100% line was: readable without
                    // relying on the grey track's contrast. It sits under the bar's own layers,
                    // so it shows above and below the bar and never covers use past the
                    // allowance, however short.
                    Rectangle().fill(Theme.textSecondary)
                        .frame(width: 1, height: 14)
                        .offset(x: Swift.min(w - 1, w * track))
                    Capsule().fill(Theme.meterTrack).frame(width: w * min(1, track), height: 8)
                    let within = min(fill, track)
                    if within > 0 {
                        Capsule().fill(full ? Theme.amber : Theme.blue).frame(width: w * within, height: 8)
                    }
                    if fill > track {
                        Rectangle().fill(Theme.red)
                            .frame(width: w * (min(1, fill) - track), height: 8)
                            .offset(x: w * track)
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}

// MARK: The price

struct PlanCheckPriceSheet: View {
    let form: PlanCheckComparison.PriceForm
    @ObservedObject var viewModel: PlanCheckViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(form.title)
                .font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            // The currency stays in view while a price is typed, not only as the placeholder.
            Text(form.field).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            TextField(form.field, text: $viewModel.priceText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .accessibilityLabel(form.field)
                .onSubmit { Task { await viewModel.useMyPrice() } }
            if let error = viewModel.priceError {
                Text(error).font(.system(size: 12)).foregroundStyle(Theme.red)
            }
            Text(form.note).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if form.entered != nil {
                    PlanCheckLink(title: form.clear) { Task { await viewModel.clearPrice() } }
                }
                Spacer()
                Button(form.cancel) { viewModel.closeSheet() }
                    .keyboardShortcut(.cancelAction)
                Button(form.use) { Task { await viewModel.useMyPrice() } }
                    .planCheckProminent(defaultAction: true)
            }
        }
        .padding(20)
    }
}

// MARK: The request

struct PlanCheckRequestSheet: View {
    typealias Words = PlanCheckDisplay.Sheet
    @ObservedObject var viewModel: PlanCheckViewModel
    /// The message's own height at the field's width, measured from the same text.
    @State private var messageHeight: CGFloat = 0
    /// Tallest the field grows before it scrolls.
    private let messageMax: CGFloat = 260

    /// ui-review step 9: the title and the promise at the top, `Your message` then `Included below
    /// your message` in copy order, the form scrolling as a whole above a fixed footer with `Done`,
    /// `Copy message` and the copy status.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Words.heading(viewModel.selected))
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(Words.promise).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 12)
            Rectangle().fill(Theme.borderLight).frame(height: 1)
            if viewModel.draftChanged || viewModel.draftFacts == nil {
                Text(viewModel.canStartAgain ? Words.detailsChanged : Words.noLongerAvailable)
                    .font(.system(size: 13)).foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(18)
                Rectangle().fill(Theme.borderLight).frame(height: 1)
                HStack {
                    if viewModel.canStartAgain {
                        Button(Words.startAgain) { viewModel.startAgain() }
                    }
                    Spacer()
                    Button(Words.done) { viewModel.closeAllSheets() }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 18)
                .frame(height: 48)
            } else if let facts = viewModel.draftFacts {
                ScrollView {
                    form(facts)
                        .padding(18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 200, idealHeight: 440)
                Rectangle().fill(Theme.borderLight).frame(height: 1)
                if let ask = viewModel.replaceAsked {
                    // Asked in the fixed footer, so it is in view wherever the form is scrolled:
                    // nothing changes until one of the two is chosen.
                    VStack(alignment: .leading, spacing: 6) {
                        Text(ask.question).font(.system(size: 12, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Spacer()
                            Button(ask.keep) { viewModel.keepEditing() }
                                .keyboardShortcut(.cancelAction)
                            Button(ask.replace) { viewModel.replaceMessage() }
                                .planCheckProminent(defaultAction: true)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Theme.amberBg)
                    .accessibilityElement(children: .contain)
                } else {
                    footer.padding(.horizontal, 18).frame(minHeight: 48)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(!viewModel.isConfirmed ? Words.checking : viewModel.copied ? Words.copied : Words.sendYourself)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(Words.done) { viewModel.closeAllSheets() }
                .keyboardShortcut(.cancelAction)
            Button(Words.copy) { viewModel.copyMessage() }
                .disabled(!viewModel.canCopy)
                .planCheckProminent(defaultAction: true)
        }
    }

    @ViewBuilder private func form(_ facts: PlanCheckRequest.Facts) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(Words.yourMessage).font(.system(size: 12, weight: .semibold))
            TextEditor(text: Binding(get: { viewModel.askText }, set: { viewModel.editAsk($0) }))
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                // As tall as its text, sign-off included, up to `messageMax`; then it scrolls
                // (coordinator, c10). The hidden copy is laid out as the editor lays out its
                // lines: 5 pt line padding each side, and a line to spare for the next one typed.
                .frame(height: min(messageMax, max(60, messageHeight)))
                .background(alignment: .top) {
                    Text(viewModel.askText + "\n ")
                        .font(.system(size: 13))
                        .padding(.horizontal, 5)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .background(GeometryReader { g in
                            Color.clear.preference(key: PlanCheckMessageHeightKey.self, value: g.size.height)
                        })
                        .accessibilityHidden(true)
                }
                .onPreferenceChange(PlanCheckMessageHeightKey.self) { messageHeight = $0 }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.border, lineWidth: 1))
                .accessibilityLabel(Words.yourMessage)
            let rest = viewModel.attachedText
            if !rest.isEmpty {
                Text(Words.includedBelow).font(.system(size: 12, weight: .semibold))
                Text(rest)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(Words.spokenMessage)
            }
            if !facts.readings.isEmpty {
                Toggle(Words.includeReadings, isOn: draftBinding(\.includeReadings))
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                if let warning = viewModel.readingsWarning {
                    Text(warning).font(.system(size: 11)).foregroundStyle(Theme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 20)
                }
            }
            if facts.monthly {
                HStack(spacing: 8) {
                    Text(facts.shared ? Words.toldShared : Words.assumedAlone)
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    PlanCheckLink(title: facts.shared ? Words.onlyMine : Words.itsShared) {
                        Task { await viewModel.askShared(!facts.shared) }
                    }
                }
            }
            if let amount = facts.amount { amountPart(amount) }
            DisclosureHeader(title: Words.addWork, titleFont: .system(size: 12, weight: .regular),
                             isExpanded: viewModel.workOpen, toggle: { viewModel.workOpen.toggle() }) { EmptyView() }
            if viewModel.workOpen {
                VStack(alignment: .leading, spacing: 4) {
                    if let answer = facts.answer, answer != .never, answer != .notSure {
                        Toggle(Words.includeAnswer(answer), isOn: draftBinding(\.includeAnswer))
                    }
                    ForEach(PlanCheckDisplay.adjustmentOptions, id: \.adjustment) { option in
                        Toggle(option.label, isOn: Binding(
                            get: { viewModel.draft?.has(option.adjustment) ?? false },
                            set: { on in viewModel.draft?.set(option.adjustment, on) }))
                    }
                }
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
                .padding(.leading, 4)
            }
        }
    }

    @ViewBuilder private func amountPart(_ amount: PlanCheckRequest.Amount) -> some View {
        let used = viewModel.draft?.usedAmount.map { PlanCheckDisplay.amountText($0, currency: amount.currency) }
        DisclosureHeader(title: used.map(Words.askingFor) ?? Words.includeAmount,
                         titleFont: .system(size: 12, weight: .regular),
                         isExpanded: viewModel.amountOpen, toggle: { viewModel.amountOpen.toggle() }) { EmptyView() }
        if viewModel.amountOpen {
            VStack(alignment: .leading, spacing: 6) {
                if let estimate = amount.estimate {
                    Text(estimate).font(.system(size: 12)).foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let basis = amount.basis {
                        Text(basis).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // Once an amount is used, the field, `Use amount` and `Remove` are enough.
                    if let use = amount.use, used == nil {
                        Button(use) { viewModel.useSuggestedAmount() }
                    }
                } else if let none = amount.noEstimate {
                    Text(none).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                let label = amount.currency.map(Words.monthlyIn) ?? Words.monthlyCredits
                Text(label).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                HStack(spacing: 8) {
                    TextField(label, text: Binding(
                        get: { viewModel.draft?.amountText ?? "" },
                        set: { viewModel.editAmount($0) }))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 140)
                        .accessibilityLabel(label)
                    Button(Words.use) { viewModel.useTypedAmount() }
                    if used != nil {
                        PlanCheckLink(title: Words.remove) { viewModel.removeAmount() }
                    }
                }
                if let pending = viewModel.amountPending {
                    Text(pending).font(.system(size: 11)).foregroundStyle(Theme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = viewModel.amountError {
                    Text(error).font(.system(size: 12)).foregroundStyle(Theme.red)
                }
            }
            .padding(.leading, 4)
        }
    }

    private func draftBinding(_ key: WritableKeyPath<PlanCheckDraft, Bool>) -> Binding<Bool> {
        Binding(get: { viewModel.draft?[keyPath: key] ?? false },
                set: { value in viewModel.draft?[keyPath: key] = value })
    }
}

private struct PlanCheckMessageHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
