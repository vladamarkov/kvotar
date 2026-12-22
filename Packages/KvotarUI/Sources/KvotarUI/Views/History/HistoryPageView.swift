import SwiftUI
import KvotarCore

/// The History page (docs/spec/history-v2.md, "The page"): it prints a `HistoryPage` and computes
/// nothing. Header, lead, the Limits panel, the Work panel, the footer; each line styled by its
/// role alone. Long lines wrap inside their cell and never truncate.
public struct HistoryPageView: View {

    @ObservedObject var viewModel: HistoryPageViewModel
    public let onOpenPlanCheck: () -> Void

    public init(viewModel: HistoryPageViewModel, onOpenPlanCheck: @escaping () -> Void = {}) {
        self.viewModel = viewModel
        self.onOpenPlanCheck = onOpenPlanCheck
    }

    private typealias T = HistoryPageTheme

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, T.pagePadding)
                .padding(.top, 18)
                .padding(.bottom, 14)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(background)
        .foregroundStyle(T.text)
        .environment(\.colorScheme, .dark)
    }

    private var background: some View {
        T.page
            .overlay(alignment: .topTrailing) {
                RadialGradient(colors: [T.glow, .clear], center: .topTrailing, startRadius: 0, endRadius: 520)
                    .allowsHitTesting(false)
            }
            .ignoresSafeArea()
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            Text(HistoryDisplay.pageTitle)
                .font(T.title)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            if viewModel.isDimmed {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(HistoryDisplay.pageLoadingText)
            }
            Picker(selection: Binding(get: { viewModel.target }, set: { viewModel.select($0) })) {
                ForEach(HistoryPeriod.allCases, id: \.self) { period in
                    Text(period.label).tag(period)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let page = viewModel.page {
            if page.isEmpty {
                centred(page.emptyLine ?? page.noReportText)
                    .opacity(viewModel.isDimmed ? T.pendingOpacity : 1)
            } else {
                ScrollView(.vertical) {
                    HistoryPageBody(page: page, onOpenPlanCheck: onOpenPlanCheck)
                        .opacity(viewModel.isDimmed ? T.pendingOpacity : 1)
                        .padding(.horizontal, T.pagePadding)
                        .padding(.bottom, 24)
                }
            }
        } else {
            centred(viewModel.isLoading ? HistoryDisplay.pageLoadingText : HistoryDisplay.pageNoReportText)
        }
    }

    private func centred(_ text: String) -> some View {
        Text(text)
            .font(T.supporting)
            .foregroundStyle(T.secondary)
            .multilineTextAlignment(.center)
            .padding(T.pagePadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Everything under the header: lead, both panels and the footer. Separate from the view model
/// so the pictures can draw it at any height.
struct HistoryPageBody: View {
    let page: HistoryPage
    var onOpenPlanCheck: () -> Void = {}

    private typealias T = HistoryPageTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            lead
            panel(heading: page.limitsHeading, rows: page.limits, coverage: true)
            panel(heading: page.workHeading, rows: page.work, coverage: false)
            footer
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Lead

    private var lead: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(page.eyebrow)
                .font(T.eyebrowFont)
                .foregroundStyle(T.eyebrow)
            Text(page.headline)
                .font(T.headline)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let supporting = page.supporting {
                Text(supporting)
                    .font(T.supporting)
                    .foregroundStyle(T.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let mark = page.partialMark {
                Text(mark)
                    .font(T.label)
                    .foregroundStyle(T.eyebrow)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Panels

    private func panel(heading: String, rows: [HistoryPage.Row], coverage: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 0) {
                GridRow {
                    Text(heading)
                        .font(T.label.weight(.semibold))
                        .foregroundStyle(T.secondary)
                        .frame(width: T.labelColumnWidth, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(Array(page.tools.enumerated()), id: \.offset) { i, tool in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(page.toolNames[i])
                                .font(T.label.weight(.semibold))
                                .foregroundStyle(T.tool(tool))
                            if coverage, let line = page.coverage[tool] {
                                Text(line)
                                    .font(T.label)
                                    .foregroundStyle(T.notes)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.vertical, 12)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Divider().overlay(T.border).gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        Text(row.label)
                            .font(T.label)
                            .foregroundStyle(T.secondary)
                            .frame(width: T.labelColumnWidth, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(Array(row.cells.enumerated()), id: \.offset) { i, cell in
                            HistoryPageCellView(cell: cell)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel(Self.spoken(row: row.label,
                                                                tool: page.toolNames[safe: i], cell: cell))
                        }
                    }
                    .padding(.vertical, 12)
                }
            }
            .padding(.horizontal, 18)
        }
        .background(RoundedRectangle(cornerRadius: T.panelCorner).fill(T.panel))
        .overlay(RoundedRectangle(cornerRadius: T.panelCorner).strokeBorder(T.border, lineWidth: 1))
    }

    /// A cell read aloud: the row, the tool, then its lines.
    static func spoken(row: String, tool: String?, cell: HistoryPage.Cell) -> String {
        ([row, tool].compactMap { $0 } + cell.texts).joined(separator: ", ")
    }

    // MARK: Footer

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                notes.frame(minWidth: 340, idealWidth: 420, maxWidth: 560, alignment: .leading)
                Spacer(minLength: 0)
                link
            }
            VStack(alignment: .leading, spacing: 12) {
                notes
                link
            }
        }
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(page.footerNotes.enumerated()), id: \.offset) { _, note in
                Text(note)
                    .font(T.note)
                    .foregroundStyle(T.notes)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var link: some View {
        Button(action: onOpenPlanCheck) {
            Text(page.planCheckLink)
                .font(T.label.weight(.semibold))
                .foregroundStyle(T.text)
                .underline()
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityAddTraits(.isLink)
    }
}

/// One tool's cell: its lines, each set by its role.
struct HistoryPageCellView: View {
    let cell: HistoryPage.Cell

    private typealias T = HistoryPageTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(cell.lines.enumerated()), id: \.offset) { _, line in
                lineView(line)
            }
        }
    }

    @ViewBuilder
    private func lineView(_ line: HistoryPage.Line) -> some View {
        switch line.role {
        case .value:
            wrapped(line.text, T.value, T.text)
        case .detail:
            wrapped(line.text, T.label, T.secondary)
        case .small:
            wrapped(line.text, T.label, T.notes)
        case .figure:
            wrapped(line.text, T.figure, T.text)
        case .ranked(let name, let value):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(name)
                    .font(T.label)
                    .foregroundStyle(T.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(value)
                    .font(T.label)
                    .foregroundStyle(T.secondary)
                    .fixedSize()
            }
        }
    }

    private func wrapped(_ text: String, _ font: Font, _ colour: Color) -> some View {
        Text(text)
            .font(font)
            .foregroundStyle(colour)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
