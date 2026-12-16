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
                if let c = viewModel.panel?.comparison { PlanCheckComparisonSheet(comparison: c, viewModel: viewModel) }
            case .price?:
                if let form = viewModel.panel?.comparison?.priceForm { PlanCheckPriceSheet(form: form, viewModel: viewModel) }
            case .request?:
                PlanCheckRequestSheet(viewModel: viewModel)
            case nil:
                EmptyView()
            }
        }
        .frame(minWidth: 360, idealWidth: 480, maxWidth: 480)
        .background(Theme.card)
    }
}

// MARK: The comparison

struct PlanCheckComparisonSheet: View {
    let comparison: PlanCheckComparison
    @ObservedObject var viewModel: PlanCheckViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(comparison.title)
                .font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            row(comparison.current, trailing: comparison.priceLink.map { link in
                AnyView(PlanCheckLink(title: link) { viewModel.openPriceForm() })
            })
            if let note = comparison.orderNote {
                Text(note).font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
            }
            ForEach(Array(comparison.options.enumerated()), id: \.offset) { _, option in
                row(option, trailing: nil)
            }
            row(comparison.keep, trailing: nil)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(comparison.foot, id: \.self) { line in
                    Text(line).font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button(comparison.done) { viewModel.closeAllSheets() }
                    .keyboardShortcut(.cancelAction)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }

    private func row(_ row: PlanCheckComparison.Row, trailing: AnyView?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 8)
                if let trailing { trailing }
            }
            ForEach(row.lines, id: \.self) { line in
                Text(line).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.sectionFill))
        .accessibilityElement(children: .contain)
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
            TextField(form.field, text: $viewModel.priceText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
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
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }
}

// MARK: The request

struct PlanCheckRequestSheet: View {
    typealias Words = PlanCheckDisplay.Sheet
    @ObservedObject var viewModel: PlanCheckViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(Words.title)
                .font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if viewModel.draftChanged || viewModel.draftFacts == nil {
                Text(Words.changed).font(.system(size: 13)).foregroundStyle(Theme.textPrimary)
                HStack {
                    if viewModel.canStartAgain {
                        Button(Words.startAgain) { viewModel.startAgain() }
                    }
                    Spacer()
                    Button(Words.done) { viewModel.closeAllSheets() }
                        .keyboardShortcut(.cancelAction)
                }
            } else if let facts = viewModel.draftFacts {
                draftBody(facts)
            }
        }
        .padding(20)
    }

    @ViewBuilder private func draftBody(_ facts: PlanCheckRequest.Facts) -> some View {
        ScrollView {
            Text(viewModel.message ?? "")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
        }
        .frame(minHeight: 90, maxHeight: 200)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.sectionFill))
        .accessibilityLabel(Words.spokenMessage)

        if !facts.readings.isEmpty {
            Toggle(Words.includeReadings, isOn: draftBinding(\.includeReadings))
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
        }
        if facts.monthly {
            HStack(spacing: 8) {
                Text(facts.shared ? Words.toldShared : Words.assumedAlone)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                PlanCheckLink(title: facts.shared ? Words.onlyMine : Words.itsShared) {
                    Task { await viewModel.setShared(!facts.shared) }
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
                Toggle(Words.putWorkOff, isOn: draftBinding(\.putWorkOff))
                Toggle(Words.switchedTools, isOn: draftBinding(\.switchedTools))
                Toggle(Words.switchedModels, isOn: draftBinding(\.switchedModels))
            }
            .toggleStyle(.checkbox)
            .font(.system(size: 12))
            .padding(.leading, 4)
        }
        HStack(spacing: 10) {
            Button(Words.copy) { viewModel.copyMessage() }
                .disabled(!viewModel.canCopy)
                .keyboardShortcut(.defaultAction)
            Button(Words.done) { viewModel.closeAllSheets() }
                .keyboardShortcut(.cancelAction)
            Spacer(minLength: 8)
        }
        Text(!viewModel.isConfirmed ? Words.checking : viewModel.copied ? Words.copied : Words.sendYourself)
            .font(.system(size: 11))
            .foregroundStyle(Theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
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
                        Text(basis).font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // Once an amount is used, the field, `Use` and `Remove` are enough.
                    if let use = amount.use, used == nil {
                        Button(use) { viewModel.useSuggestedAmount() }
                    }
                } else if let none = amount.noEstimate {
                    Text(none).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    TextField(Words.amountField, text: Binding(
                        get: { viewModel.draft?.amountText ?? "" },
                        set: { viewModel.editAmount($0) }))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 140)
                    Button(Words.use) { viewModel.useTypedAmount() }
                    if used != nil {
                        PlanCheckLink(title: Words.remove) { viewModel.removeAmount() }
                    }
                }
                if let used {
                    Text(Words.asks(used)).font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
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
