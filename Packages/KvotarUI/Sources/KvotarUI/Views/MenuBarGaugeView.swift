import SwiftUI

/// The gauge styles of the status item (`MenuBarStyle.paceBars` / `.paceRings`): the same reading
/// as the text row, drawn as quota left against time left. Pure presentation of each line's
/// `MenuBarGauge`; every number, colour and word was decided by the formatter.
///
/// Calm is drawn in the menu bar's own ink, so the item reads like a native extra. Amber and red
/// come from Kvotar's verdict, and a row that is not calm says why in the word beside the gauge.
struct MenuBarGaugeRows: View {
    let lines: [MenuBarRender.TextLine]
    let style: MenuBarStyle
    var motion: MenuBarLayerMotion = .live(pulseDelay: 0)

    var body: some View {
        switch style {
        case .paceRings:
            HStack(spacing: 6) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    PaceRingCell(line: line, motion: motion)
                }
            }
        case .paceBars, .classic:
            if lines.count == 1 {
                PaceBarRow(line: lines[0], metrics: .single, motion: motion)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        PaceBarRow(line: line, metrics: .stacked, motion: motion)
                    }
                }
            }
        }
    }
}

/// The inks both gauges share.
private enum GaugeInk {
    static func fill(_ tone: MenuBarGauge.Tone) -> Color {
        switch tone {
        case .calm:     return Color.primary
        case .ahead:    return Theme.menuBarStatus(.amber)
        case .critical: return Theme.menuBarStatus(.red)
        case .stale:    return Color.primary.opacity(0.35)
        }
    }

    static let track = Color.primary.opacity(0.18)
    /// The blocked track: faint, so the red outline carries the state.
    static let faintTrack = Color.primary.opacity(0.08)
    static let noWindow = Theme.menuBarStatus(.neutral)

    static func outline(_ frame: MenuBarGauge.Frame) -> Color {
        switch frame {
        case .plain:     return Color.clear
        case .blocked:   return Theme.menuBarStatus(.red)
        case .noWindow:  return noWindow
        case .noReading: return Color.secondary
        }
    }

    static func outlineStyle(_ frame: MenuBarGauge.Frame, width: CGFloat) -> StrokeStyle {
        frame == .noReading ? StrokeStyle(lineWidth: width, dash: [1.5, 1.5])
                            : StrokeStyle(lineWidth: width)
    }

    static func word(_ gauge: MenuBarGauge) -> Color {
        switch gauge.frame {
        case .noWindow:  return noWindow
        case .noReading: return Color.secondary
        case .plain, .blocked:
            switch gauge.wordTone {
            case .calm:     return Color.primary
            case .ahead:    return Theme.menuBarStatus(.amber)
            case .critical: return Theme.menuBarStatus(.red)
            case .stale:    return Color.secondary
            }
        }
    }
}

/// The tool prefix, `CL` / `CX`, in ordinary ink and in a column as wide as the wider of the two,
/// so both rows' gauges start at the same x.
private struct GaugeLabel: View {
    let line: MenuBarRender.TextLine
    let size: CGFloat

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(MenuBarLineView.prefixTemplates, id: \.self) { Text($0).hidden() }
            Text(line.fields?.prefix ?? String(line.steady.prefix(2)))
        }
        .font(.system(size: size, weight: .semibold))
        .foregroundStyle(Color.primary)
    }
}

/// The word after a gauge, then the money glyph — the held or armed currency symbol in its own
/// colour. When a weekly warning starts, only the word pulses, and never with Reduce Motion.
private struct GaugeTrail: View {
    let line: MenuBarRender.TextLine
    let gauge: MenuBarGauge
    let size: CGFloat
    let motion: MenuBarLayerMotion

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var font: Font { .system(size: size, weight: .semibold).monospacedDigit() }

    var body: some View {
        if let word = gauge.word {
            if line.showsWeeklySlot, case .live = motion, !reduceMotion,
               let until = line.pulseUntil, until > Date() {
                TimelineView(WeeklyPulseSchedule(until: until)) { context in
                    wordText(word)
                        .opacity(MenuBarReminder.weeklyPulseOpacity(
                            at: context.date, until: until, reduceMotion: reduceMotion))
                }
            } else {
                wordText(word)
            }
        }
        if let money = Theme.money(line.glyph) {
            Text(line.moneySymbol).font(font).foregroundStyle(money)
        }
    }

    private func wordText(_ word: String) -> some View {
        Text(word).font(font).foregroundStyle(GaugeInk.word(gauge)).lineLimit(1)
    }
}

// MARK: Pace Bars

struct PaceBarMetrics: Equatable {
    let font: CGFloat
    let barWidth: CGFloat
    let barHeight: CGFloat
    let tickWidth: CGFloat
    let tickHeight: CGFloat
    /// The thin contrasting edge around the tick, cut out of the bar so it reads on any menu bar.
    let edge: CGFloat
    let rowHeight: CGFloat

    /// Two tools: two rows inside the 24 pt menu bar.
    static let stacked = PaceBarMetrics(font: 7.5, barWidth: 38, barHeight: 5, tickWidth: 1.5,
                                        tickHeight: 9, edge: 0.75, rowHeight: 10)
    /// One tool: one row, a size up.
    static let single = PaceBarMetrics(font: 10, barWidth: 44, barHeight: 6, tickWidth: 2,
                                       tickHeight: 11, edge: 1, rowHeight: 13)
}

private struct PaceBarRow: View {
    let line: MenuBarRender.TextLine
    let metrics: PaceBarMetrics
    let motion: MenuBarLayerMotion

    var body: some View {
        if let gauge = line.gauge {
            HStack(spacing: 4) {
                GaugeLabel(line: line, size: metrics.font)
                PaceBar(gauge: gauge, metrics: metrics)
                GaugeTrail(line: line, gauge: gauge, size: metrics.font, motion: motion)
            }
            .frame(height: metrics.rowHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(line.accessibilityLabel))
        }
    }
}

/// One bar: the track is the whole limit, the fill the quota left — true to length — and the
/// tick the time left before that limit resets.
private struct PaceBar: View {
    let gauge: MenuBarGauge
    let metrics: PaceBarMetrics

    var body: some View {
        let width = metrics.barWidth
        let height = metrics.barHeight
        ZStack(alignment: .leading) {
            body(width: width, height: height)
            if let timeLeft = gauge.timeLeft {
                Capsule()
                    .frame(width: metrics.tickWidth + 2 * metrics.edge,
                           height: metrics.tickHeight + 2 * metrics.edge)
                    .offset(x: timeLeft * width - metrics.tickWidth / 2 - metrics.edge)
                    .blendMode(.destinationOut)
            }
        }
        .frame(width: width, height: metrics.tickHeight + 2 * metrics.edge, alignment: .leading)
        .compositingGroup()
        .overlay(alignment: .leading) {
            if let timeLeft = gauge.timeLeft {
                Capsule()
                    .fill(Color.primary)
                    .frame(width: metrics.tickWidth, height: metrics.tickHeight)
                    .offset(x: timeLeft * width - metrics.tickWidth / 2)
            }
        }
    }

    @ViewBuilder
    private func body(width: CGFloat, height: CGFloat) -> some View {
        switch gauge.frame {
        case .plain:
            ZStack(alignment: .leading) {
                Rectangle().fill(GaugeInk.track)
                Rectangle()
                    .fill(GaugeInk.fill(gauge.tone))
                    .frame(width: (gauge.left ?? 0) * width)
            }
            .frame(width: width, height: height)
            .clipShape(Capsule())
        case .blocked:
            Capsule()
                .fill(GaugeInk.faintTrack)
                .overlay(Capsule().strokeBorder(GaugeInk.outline(.blocked), lineWidth: 1))
                .frame(width: width, height: height)
        case .noWindow, .noReading:
            Capsule()
                .strokeBorder(GaugeInk.outline(gauge.frame),
                              style: GaugeInk.outlineStyle(gauge.frame, width: 1))
                .frame(width: width, height: height)
        }
    }
}

// MARK: Pace Rings

private struct PaceRingCell: View {
    let line: MenuBarRender.TextLine
    let motion: MenuBarLayerMotion

    var body: some View {
        if let gauge = line.gauge {
            HStack(spacing: 3) {
                GaugeLabel(line: line, size: 8)
                PaceRing(gauge: gauge)
                GaugeTrail(line: line, gauge: gauge, size: 8, motion: motion)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(line.accessibilityLabel))
        }
    }
}

/// Two concentric rings from twelve o'clock, with flat ends: the outer is the quota left, the
/// thinner inner one the time left. The outer reaching further round means the quota lasts.
private struct PaceRing: View {
    let gauge: MenuBarGauge

    static let size: CGFloat = 18
    private static let outerWidth: CGFloat = 2.5
    private static let innerWidth: CGFloat = 1.5
    /// The outer band runs from a 6.5 pt to a 9 pt radius; the inner ring sits at 4.25 pt.
    private static let outerInset: CGFloat = outerWidth / 2
    private static let innerInset: CGFloat = 4.75

    var body: some View {
        ZStack {
            outer
            if let timeLeft = gauge.timeLeft {
                Circle()
                    .inset(by: Self.innerInset)
                    .stroke(Color.primary.opacity(0.12), lineWidth: Self.innerWidth)
                Circle()
                    .inset(by: Self.innerInset)
                    .trim(from: 0, to: timeLeft)
                    .stroke(Color.primary.opacity(0.55),
                            style: StrokeStyle(lineWidth: Self.innerWidth, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: Self.size, height: Self.size)
    }

    @ViewBuilder
    private var outer: some View {
        switch gauge.frame {
        case .plain:
            Circle()
                .inset(by: Self.outerInset)
                .stroke(GaugeInk.track, lineWidth: Self.outerWidth)
            if let left = gauge.left, left > 0 {
                Circle()
                    .inset(by: Self.outerInset)
                    .trim(from: 0, to: left)
                    .stroke(GaugeInk.fill(gauge.tone),
                            style: StrokeStyle(lineWidth: Self.outerWidth, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
            }
        case .blocked, .noWindow, .noReading:
            // The outer band, outlined on both edges: red when spent, blue with no window,
            // dashed grey with no reading.
            if gauge.frame == .blocked {
                Circle()
                    .inset(by: Self.outerInset)
                    .stroke(GaugeInk.faintTrack, lineWidth: Self.outerWidth)
            }
            Circle()
                .inset(by: 0.5)
                .stroke(GaugeInk.outline(gauge.frame),
                        style: GaugeInk.outlineStyle(gauge.frame, width: 1))
            Circle()
                .inset(by: Self.outerWidth - 0.5)
                .stroke(GaugeInk.outline(gauge.frame),
                        style: GaugeInk.outlineStyle(gauge.frame, width: 1))
        }
    }
}
