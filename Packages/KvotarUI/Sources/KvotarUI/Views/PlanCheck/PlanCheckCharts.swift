import SwiftUI
import KvotarCore

/// Rule 4's 30 days: one mark for each local day they touch, raised where a counted closing
/// began, oldest first. Nothing is
/// clickable; VoiceOver reads the panel's own sentence.
struct PlanCheckDaysChart: View {
    let chart: PlanCheckPanel.DaysChart

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            strip
            Text(chart.caption)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
                .accessibilityHidden(true)
        }
    }

    private var strip: some View {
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
                .foregroundStyle(Theme.textSecondary)
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(chart.spoken)
    }
}
