import SwiftUI
import KvotarCore

/// Every limit the account reports, the deciding one first, with its eight assessed weeks and the
/// open week apart (docs/spec/plan-check-v2.md, "The user journey" 3 and 4; ui-review steps 5 and
/// 6). One key above the rows names only the symbols in use; rows sit on the plain base with 1 pt
/// separators. A week with a figure opens its details under its row; a missing week is a small
/// dash, and the oldest missing weeks share one caption. Every string comes from `PlanCheckDisplay`.
struct PlanCheckLimitsSection: View {
    let panel: PlanCheckPanel
    /// False is history only: weeks don't open and no question is asked.
    let current: Bool
    @ObservedObject var viewModel: PlanCheckViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(panel.limitsTitle)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            if let note = panel.limitsNote {
                Text(note).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            if !panel.legend.isEmpty {
                PlanCheckLegend(items: panel.legend).padding(.top, 8)
            }
            if let hint = panel.selectHint, current {
                Text(hint).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .padding(.top, 4)
            }
            ForEach(Array(panel.limits.enumerated()), id: \.element.limit) { index, row in
                if index > 0 { Rectangle().fill(Theme.borderLight).frame(height: 1).padding(.top, 16) }
                limit(row).padding(.top, 16)
            }
        }
    }

    private func limit(_ row: PlanCheckPanel.LimitRow) -> some View {
        let opened = viewModel.openedWeek.flatMap { $0.row.limit == row.limit ? $0.bar : nil }
        return VStack(alignment: .leading, spacing: 6) {
            Text(row.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            if let busiest = row.busiest {
                Text(busiest)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(panel.datesCaption)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
                .accessibilityHidden(true)
            PlanCheckLimitBars(row: row, opened: opened?.period,
                               enabled: { current && viewModel.enabled(.week(row.limit, $0)) }) { period in
                Task { await viewModel.perform(.week(row.limit, period)) }
            }
            Text(([row.filled] + [row.coverage].compactMap { $0 }).joined(separator: " "))
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let opened, let detail = opened.detail {
                PlanCheckWeekDetailView(detail: detail, current: current, viewModel: viewModel)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The key: a sample of each symbol in use and its words.
struct PlanCheckLegend: View {
    let items: [PlanCheckPanel.LegendItem]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { entries }
            VStack(alignment: .leading, spacing: 4) { entries }
        }
        .accessibilityElement(children: .combine)
    }

    private var entries: some View {
        ForEach(items, id: \.text) { item in
            HStack(spacing: 6) {
                sample(item.kind).frame(width: 12, height: 12).accessibilityHidden(true)
                Text(item.text)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .planCheckCard("key-\(item.kind)", item.card, focusable: true)
        }
    }

    @ViewBuilder private func sample(_ kind: PlanCheckPanel.LegendItem.Kind) -> some View {
        switch kind {
        case .earlier: PlanCheckBarShape(earlier: true, ranOut: false)
        case .ranOut: PlanCheckBarShape(earlier: false, ranOut: true)
        case .atLeast:
            Text("≥").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textPrimary)
        }
    }
}

/// One bar's fill: grey, striped and lighter for an earlier reading, amber with a distinct top
/// stroke for a counted run-out.
struct PlanCheckBarShape: View {
    let earlier: Bool
    let ranOut: Bool

    var body: some View {
        let base = ranOut ? Theme.amber : Theme.grey
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 2).fill(earlier ? base.opacity(0.35) : base)
            if earlier {
                PlanCheckStripes().stroke(base, lineWidth: 1).clipShape(RoundedRectangle(cornerRadius: 2))
            }
            if ranOut {
                Rectangle().fill(Theme.textPrimary).frame(height: 2)
            }
        }
    }
}

/// Diagonal stripes, 4 pt apart.
struct PlanCheckStripes: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        var x = -rect.height
        while x < rect.width {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += 4
        }
        return path
    }
}

/// The eight weeks, oldest first, then the open week after a rule, on the grid every limit
/// shares (`PlanCheckWeekGrid`): 56 pt bars against 100 %, values in 12 pt tabular figures, dates
/// in 11 pt. Fewer weeks than eight (Codex's windows) sit at the right; the oldest weeks with no
/// figure keep their own columns, and their one caption spans them.
struct PlanCheckLimitBars: View {
    let row: PlanCheckPanel.LimitRow
    let opened: LimitWeeks.Week?
    let enabled: (LimitWeeks.Week) -> Bool
    let select: (LimitWeeks.Week) -> Void

    private let height: CGFloat = 56

    var body: some View {
        let first = PlanCheckWeekGrid.firstColumn(bars: row.bars.count)
        PlanCheckWeekGrid {
            ForEach(Array(row.bars.enumerated()), id: \.element.period) { i, bar in
                column(bar)
                    .planCheckCard("bar-\(row.limit)-\(bar.period.start)", bar.card)
                    .layoutValue(key: PlanCheckWeekGrid.Slot.self, value: .week(first + i, span: 1, row: 0))
            }
            if row.leadingGaps > 0, let caption = row.gapCaption {
                Text(caption)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                    .layoutValue(key: PlanCheckWeekGrid.Slot.self, value: .week(first, span: row.leadingGaps, row: 1))
            }
            if let open = row.open {
                Rectangle()
                    .fill(Theme.border)
                    .frame(width: 1)
                    .accessibilityHidden(true)
                    .layoutValue(key: PlanCheckWeekGrid.Slot.self, value: .rule)
                column(open)
                    .planCheckCard("bar-\(row.limit)-open", open.card)
                    .layoutValue(key: PlanCheckWeekGrid.Slot.self, value: .open)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.spoken)
    }

    @ViewBuilder private func column(_ bar: PlanCheckPanel.Bar) -> some View {
        let chosen = opened == bar.period
        let content = VStack(spacing: 3) {
            Text(bar.short)
                .font(.system(size: bar.percent == nil ? 10 : 12).monospacedDigit())
                .foregroundStyle(bar.ranOut ? Theme.amber : Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(height: 14)
            ZStack(alignment: .bottom) {
                if let percent = bar.percent {
                    RoundedRectangle(cornerRadius: 3).fill(Theme.meterTrack.opacity(0.5))
                    // Zero is an empty track, never a sliver that reads as some use.
                    if percent > 0 {
                        PlanCheckBarShape(earlier: bar.earlier, ranOut: bar.ranOut)
                            .frame(height: max(2, height * min(1, percent / 100)))
                    }
                } else {
                    // A gap stays a gap: a small dash above its date, no box, never a zero.
                    RoundedRectangle(cornerRadius: 1).fill(Theme.border).frame(width: 10, height: 2)
                }
            }
            .frame(height: height)
            .overlay(RoundedRectangle(cornerRadius: 3)
                .stroke(chosen ? Theme.textPrimary : .clear, lineWidth: 2))
            Text(bar.label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Image(systemName: "arrowtriangle.up.fill")
                .font(.system(size: 6))
                .foregroundStyle(chosen ? Theme.textPrimary : .clear)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
        if enabled(bar.period) {
            PlanCheckBarButton(chosen: chosen, action: { select(bar.period) }) { content }
                .accessibilityLabel(bar.spoken)
                .accessibilityAddTraits(chosen ? .isSelected : [])
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(bar.spoken)
        }
    }
}

/// One grid for every limit's weeks: eight equal columns, then a rule and the open week's 56 pt
/// column, reserved whether or not a week is open, so the weeks of every row line up. Row 0 holds
/// the weeks; row 1 a caption spanning the columns it is about.
struct PlanCheckWeekGrid: Layout {
    static let columns = 8
    static let spacing: CGFloat = 4
    static let openWidth: CGFloat = 56

    enum Slot: LayoutValueKey {
        case week(Int, span: Int, row: Int)
        case rule
        case open
        static let defaultValue = Slot.week(0, span: 1, row: 0)
    }

    /// Where the first of `bars` weeks goes: the newest is always in the last column.
    static func firstColumn(bars: Int) -> Int { max(0, columns - bars) }

    static func weekWidth(in width: CGFloat) -> CGFloat {
        max(0, (width - openWidth - 1 - 2 * spacing - CGFloat(columns - 1) * spacing) / CGFloat(columns))
    }

    /// Column `i`, or `span` columns from it, with the spacing between them.
    static func column(_ i: Int, span: Int = 1, in width: CGFloat) -> (x: CGFloat, width: CGFloat) {
        let w = weekWidth(in: width)
        return (CGFloat(i) * (w + spacing), CGFloat(span) * w + CGFloat(span - 1) * spacing)
    }

    static func ruleX(in width: CGFloat) -> CGFloat { width - openWidth - spacing - 1 }

    static func openColumn(in width: CGFloat) -> (x: CGFloat, width: CGFloat) { (width - openWidth, openWidth) }

    /// Eight 44 pt weeks where no width is offered.
    private static let idealWidth = 8 * 44 + 7 * spacing + 2 * spacing + 1 + openWidth

    private func frame(_ slot: Slot, in width: CGFloat) -> (x: CGFloat, width: CGFloat, row: Int) {
        switch slot {
        case .week(let i, let span, let row):
            let c = Self.column(i, span: span, in: width)
            return (c.x, c.width, row)
        case .rule: return (Self.ruleX(in: width), 1, 0)
        case .open:
            let c = Self.openColumn(in: width)
            return (c.x, c.width, 0)
        }
    }

    private func heights(_ subviews: Subviews, width: CGFloat) -> [CGFloat] {
        var rows: [CGFloat] = [0, 0]
        for view in subviews {
            let f = frame(view[Slot.self], in: width)
            if case .rule = view[Slot.self] { continue }
            let h = view.sizeThatFits(.init(width: f.width, height: nil)).height
            rows[f.row] = max(rows[f.row], h)
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? Self.idealWidth
        let rows = heights(subviews, width: width)
        return CGSize(width: width, height: rows[0] + (rows[1] > 0 ? 2 + rows[1] : 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = heights(subviews, width: bounds.width)
        for view in subviews {
            let f = frame(view[Slot.self], in: bounds.width)
            let isRule: Bool = { if case .rule = view[Slot.self] { return true } else { return false } }()
            let y = bounds.minY + (f.row == 0 ? 0 : rows[0] + 2)
            let h = isRule ? rows[0] : rows[f.row]
            view.place(at: CGPoint(x: bounds.minX + f.x, y: y), anchor: .topLeading,
                       proposal: .init(width: f.width, height: h))
        }
    }
}

/// A selectable week: a clear rollover and the system focus ring.
struct PlanCheckBarButton<Content: View>: View {
    let chosen: Bool
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            content()
                .background(RoundedRectangle(cornerRadius: 4).fill(hovered && !chosen ? Theme.hoverFill : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable()
        .onHover { hovered = $0 }
    }
}

/// One opened week: its lines, then each early reset with its question, 12 pt inset.
struct PlanCheckWeekDetailView: View {
    let detail: PlanCheckPanel.WeekDetail
    let current: Bool
    @ObservedObject var viewModel: PlanCheckViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(detail.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                ForEach(detail.lines, id: \.self) { line in
                    Text(line)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(Array(detail.resets.enumerated()), id: \.offset) { _, reset in
                VStack(alignment: .leading, spacing: 6) {
                    Text(reset.text)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let question = reset.question, current {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) { resetQuestion(question, reset) }
                            VStack(alignment: .leading, spacing: 6) { resetQuestion(question, reset) }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel(question)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.sectionFill))
    }

    @ViewBuilder private func resetQuestion(_ question: String, _ reset: PlanCheckPanel.ResetRow) -> some View {
        Text(question)
            .font(.system(size: 12))
            .foregroundStyle(Theme.textSecondary)
        HStack(spacing: 6) {
            ForEach(reset.options, id: \.value) { option in
                let control = PlanCheckControl.reset(option.value, reset.reset)
                PlanCheckChip(label: option.label, chosen: reset.chosen == option.value,
                              enabled: viewModel.enabled(control)) {
                    Task { await viewModel.perform(control) }
                }
            }
        }
        .fixedSize()
    }
}

/// A choice among a few answers, the one that holds filled.
/// One that can't be used is drawn faded and disabled, never a button that silently does nothing.
struct PlanCheckChip: View {
    let label: String
    let chosen: Bool
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: chosen ? .semibold : .regular))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .foregroundStyle(chosen ? Theme.segmentSelectedText : Theme.textPrimary)
                .background(Capsule().fill(chosen ? Theme.segmentSelected : Theme.segmentTrack))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
