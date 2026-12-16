import SwiftUI
import KvotarCore

/// Rule 4's 30 days: one mark for each local day they touch, raised where a counted closing
/// began, oldest first. Nothing is
/// clickable; VoiceOver reads the panel's own sentence.
struct PlanCheckDaysChart: View {
    let chart: PlanCheckPanel.DaysChart

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            // 31 marks and the range fit a 340 pt column: 3 pt marks, 2 pt apart.
            HStack(spacing: 2) {
                ForEach(Array(chart.marks.enumerated()), id: \.offset) { _, marked in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(marked ? Theme.amber : Theme.meterTrack)
                        .frame(minWidth: 3, maxWidth: 12)
                        .frame(height: marked ? 16 : 6)
                }
            }
            .frame(height: 16, alignment: .center)
            Spacer(minLength: 8)
            Text(chart.range)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(chart.spoken)
    }
}

/// Rules 3 and 5: one row for each of the last four weeks, at the highest usable reading inside
/// it. A week with no reading has no bar. `Ran out` and `Saved reset used` are written.
struct PlanCheckWeeksChart: View {
    let bars: [PlanCheckPanel.WeekBar]
    let spoken: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, bar in
                HStack(alignment: .center, spacing: 8) {
                    Text(bar.label)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 48, alignment: .leading)
                    Text(bar.value)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                        .frame(width: 84, alignment: .leading)
                    GeometryReader { geo in
                        if let percent = bar.percent {
                            ZStack(alignment: .leading) {
                                Capsule().fill(Theme.meterTrack)
                                Capsule().fill(bar.ranOut ? Theme.amber : Theme.grey)
                                    .frame(width: max(3, geo.size.width * min(1, percent / 100)))
                            }
                        }
                    }
                    .frame(height: 6)
                    Text(bar.notes.joined(separator: " · "))
                        .font(.system(size: 11, weight: bar.ranOut ? .semibold : .regular))
                        .foregroundStyle(bar.ranOut ? Theme.amber : Theme.textTertiary)
                        .frame(width: 120, alignment: .leading)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }
}
