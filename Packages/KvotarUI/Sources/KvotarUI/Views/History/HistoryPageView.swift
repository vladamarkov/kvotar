import SwiftUI
import KvotarCore

/// The History page (docs/spec/history-v2.md, "The page"): it prints a `HistoryPage` and computes
/// nothing. Header, lead, the Limits panel, the Work panel, the footer; each line styled by its
/// role alone. Long lines wrap inside their cell and never truncate. The content is no wider than
/// 960 pt, centred, header included.
public struct HistoryPageView: View {

    @ObservedObject var viewModel: HistoryPageViewModel
    public let onOpenPlanCheck: () -> Void

    public init(viewModel: HistoryPageViewModel, onOpenPlanCheck: @escaping () -> Void = {}) {
        self.viewModel = viewModel
        self.onOpenPlanCheck = onOpenPlanCheck
    }

    private typealias T = HistoryPageTheme

    public var body: some View {
        GeometryReader { geometry in
            let width = max(0, min(geometry.size.width, T.contentMaxWidth) - 2 * T.pagePadding)
            VStack(alignment: .leading, spacing: 0) {
                header
                    .frame(width: width)
                    .padding(.top, 16)
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity)
                content(width: width)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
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
            if let progress = viewModel.progressLabel {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(progress)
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
    private func content(width: CGFloat) -> some View {
        if let page = viewModel.page {
            if page.isEmpty {
                centred(page.emptyLine ?? page.noReportText)
                    .opacity(viewModel.isDimmed ? T.pendingOpacity : 1)
                    .accessibilityHidden(!viewModel.contentIsAccessible)
            } else {
                // The scroll bar stays at the window's edge; the page is centred inside.
                ScrollView(.vertical) {
                    HistoryPageBody(page: page, width: width, onOpenPlanCheck: onOpenPlanCheck)
                        .opacity(viewModel.isDimmed ? T.pendingOpacity : 1)
                        .accessibilityHidden(!viewModel.contentIsAccessible)
                        .frame(width: width)
                        .padding(.bottom, 24)
                        .frame(maxWidth: .infinity)
                }
                // Over the scroll view, not its content: the label stays inside what it shows.
                .historyHoverLabel()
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
/// so the pictures can draw it at any width.
struct HistoryPageBody: View {
    let page: HistoryPage
    /// The width the page is laid out at: the panels' width.
    let width: CGFloat
    var onOpenPlanCheck: () -> Void = {}
    /// The border is one pixel on every screen (docs/spec/history-v2.md, "The look").
    @Environment(\.displayScale) private var displayScale

    private typealias T = HistoryPageTheme

    /// The squares fit their columns at this width; else the text stands alone.
    private var squaresFit: Bool { T.squaresFit(page, panelWidth: width) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            lead
            panel(heading: page.limitsHeading, under: { page.coverage[$0] ?? [] }, rows: page.limits,
                  closing: [page.limitsEmptyLine, page.limitsCaution].compactMap { $0 })
            VStack(alignment: .leading, spacing: 8) {
                panel(heading: page.workHeading, under: { page.workScope[$0].map { [$0] } ?? [] },
                      rows: page.work, closing: [])
                if let note = page.squaresNote, squaresFit {
                    Text(note)
                        .font(T.label)
                        .foregroundStyle(T.notes)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            footer
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Lead

    private var lead: some View {
        VStack(alignment: .leading, spacing: 6) {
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

    private func panel(heading: String, under: @escaping (Tool) -> [String], rows: [HistoryPage.Row],
                       closing: [String]) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: T.columnSpacing, verticalSpacing: 0) {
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
                        ForEach(Array(under(tool).enumerated()), id: \.offset) { _, line in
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
            .padding(.vertical, 10)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                Divider().overlay(T.border).gridCellUnsizedAxes(.horizontal)
                GridRow {
                    Text(row.label)
                        .font(T.label)
                        .foregroundStyle(T.secondary)
                        .frame(width: T.labelColumnWidth, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if row.across.isEmpty {
                        ForEach(Array(row.cells.enumerated()), id: \.offset) { i, cell in
                            HistoryPageCellView(cell: cell, tool: page.tools[i], squares: squaresFit)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel(page.spokenCell(row, column: i))
                        }
                    } else {
                        across(row)
                            .gridCellColumns(max(page.tools.count, 1))
                    }
                }
                .padding(.vertical, 10)
            }
            ForEach(Array(closing.enumerated()), id: \.offset) { _, line in
                Divider().overlay(T.border).gridCellUnsizedAxes(.horizontal)
                Text(line)
                    .font(T.label)
                    .foregroundStyle(T.notes)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                    .gridCellColumns(page.tools.count + 1)
            }
        }
        .padding(.horizontal, T.panelPadding)
        .background(RoundedRectangle(cornerRadius: T.panelCorner).fill(T.panel))
        .overlay(RoundedRectangle(cornerRadius: T.panelCorner)
            .strokeBorder(T.border, lineWidth: T.borderPixels / displayScale))
    }

    /// `12 months`' Active days: one block per tool across the tool columns, then the key.
    private func across(_ row: HistoryPage.Row) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(row.across.enumerated()), id: \.offset) { _, block in
                VStack(alignment: .leading, spacing: 6) {
                    // On one line where it fits; else the lines after the count go under it,
                    // each whole.
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            blockName(block)
                            ForEach(Array(block.lines.enumerated()), id: \.offset) { _, line in
                                blockLine(line).fixedSize()
                            }
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                blockName(block)
                                if let first = block.lines.first { blockLine(first) }
                            }
                            ForEach(Array(block.lines.dropFirst().enumerated()), id: \.offset) { _, line in
                                blockLine(line).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(page.spokenBlock(row, block))
                    if let grid = block.grid, squaresFit {
                        HistoryYearGridView(grid: grid, colour: T.tool(block.tool), tool: block.tool)
                            .accessibilityHidden(true)
                    }
                }
            }
            if let key = page.squaresKey, squaresFit {
                HistorySquaresKeyView(key: key)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func blockName(_ block: HistoryPage.Across) -> some View {
        Text(block.name)
            .font(T.label.weight(.semibold))
            .foregroundStyle(T.tool(block.tool))
    }

    private func blockLine(_ line: HistoryPage.Line) -> some View {
        Text(line.text)
            .font(line.role == .value ? T.value : T.label)
            .foregroundStyle(line.role == .value ? T.text : T.secondary)
    }

    // MARK: Footer

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                notes.frame(minWidth: 300, idealWidth: 420, maxWidth: 560, alignment: .leading)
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

/// One day's square: blank, outlined, or filled at its level. Its date and tokens show on hover
/// in the page's own label (`HistorySquaresHover`).
struct HistoryDaySquareView: View {
    let square: HistoryPage.DaySquare
    let colour: Color
    let size: CGFloat

    private typealias T = HistoryPageTheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 2)
        Group {
            switch square.fill {
            case .blank:
                Color.clear
            case .outlined:
                shape.strokeBorder(T.outline, lineWidth: 1)
            case .filled(let level):
                shape.fill(T.fill(level, colour))
            }
        }
        .frame(width: size, height: size)
    }
}

/// `12 months`: a year of squares, weeks as columns starting on Sunday, with month names over the
/// columns and `Mon` `Wed` `Fri` beside the rows.
struct HistoryYearGridView: View {
    let grid: HistoryPage.DayGrid
    let colour: Color
    var tool: Tool = .claude

    private typealias T = HistoryPageTheme

    var body: some View {
        let step = T.gridSquare + T.gridGap
        VStack(alignment: .leading, spacing: T.gridGap) {
            ZStack(alignment: .topLeading) {
                Color.clear.frame(width: T.gridWidth(weeks: grid.weeks.count), height: T.gridMonthRow)
                ForEach(Array(grid.months.enumerated()), id: \.offset) { _, month in
                    Text(month.text)
                        .font(T.gridLabel)
                        .foregroundStyle(T.notes)
                        .fixedSize()
                        .offset(x: T.gridWeekdayColumn + T.gridGap + CGFloat(month.index) * step)
                }
            }
            HStack(alignment: .top, spacing: T.gridGap) {
                ZStack(alignment: .topLeading) {
                    Color.clear.frame(width: T.gridWeekdayColumn, height: 7 * step - T.gridGap)
                    ForEach(Array(grid.weekdays.enumerated()), id: \.offset) { _, day in
                        Text(day.text)
                            .font(T.gridLabel)
                            .foregroundStyle(T.notes)
                            .fixedSize()
                            .frame(height: T.gridSquare)
                            .offset(y: CGFloat(day.index) * step)
                    }
                }
                HStack(alignment: .top, spacing: T.gridGap) {
                    ForEach(Array(grid.weeks.enumerated()), id: \.offset) { _, week in
                        VStack(spacing: T.gridGap) {
                            ForEach(Array(week.enumerated()), id: \.offset) { _, square in
                                HistoryDaySquareView(square: square, colour: colour, size: T.gridSquare)
                            }
                        }
                    }
                }
                .gridHover(grid.weeks, tool: tool)
            }
        }
        .fixedSize()
    }
}

/// `Less`, an outlined square and the four levels, `More`.
struct HistorySquaresKeyView: View {
    let key: HistoryPage.SquaresKey

    private typealias T = HistoryPageTheme

    var body: some View {
        HStack(spacing: 3) {
            Text(key.less).font(T.gridLabel).foregroundStyle(T.notes)
            HistoryDaySquareView(square: .init(.outlined, tip: nil), colour: T.secondary, size: T.gridSquare)
            ForEach(1...4, id: \.self) { level in
                HistoryDaySquareView(square: .init(.filled(level: level), tip: nil), colour: T.secondary,
                                     size: T.gridSquare)
            }
            Text(key.more).font(T.gridLabel).foregroundStyle(T.notes)
        }
    }
}

/// One tool's cell: its lines, each set by its role, and its squares after the first line.
struct HistoryPageCellView: View {
    let cell: HistoryPage.Cell
    var tool: Tool = .claude
    /// The squares fit the column.
    var squares = true

    private typealias T = HistoryPageTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(cell.lines.enumerated()), id: \.offset) { i, line in
                lineView(line)
                if i == 0, squares, !cell.squares.isEmpty {
                    HStack(spacing: T.stripGap) {
                        ForEach(Array(cell.squares.enumerated()), id: \.offset) { _, square in
                            HistoryDaySquareView(square: square, colour: T.tool(tool), size: T.stripSquare)
                        }
                    }
                    .stripHover(cell.squares, tool: tool)
                    .padding(.vertical, 3)
                    .accessibilityHidden(true)
                }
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
                    .font(T.value)
                    .foregroundStyle(T.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(value)
                    .font(T.value)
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
