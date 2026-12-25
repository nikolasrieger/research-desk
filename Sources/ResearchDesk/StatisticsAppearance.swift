import SwiftUI

private struct StatisticsPanelModifier: ViewModifier {
    var padding: CGFloat
    func body(content: Content) -> some View {
        content.padding(padding).frame(maxWidth: .infinity, alignment: .leading)

    }
}

extension View {
    func statisticsPanel(padding: CGFloat = 18) -> some View { modifier(StatisticsPanelModifier(padding: padding)) }
}

struct StatisticsMetricCard: View {
    let title: String
    let value: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                Text(value).font(.system(size: 24)).monospacedDigit()
                    .foregroundStyle(DeskStyle.accent).lineLimit(1).minimumScaleFactor(0.65)
            }
            .padding(.vertical, 16).padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) { Rectangle().fill(selected ? DeskStyle.accent : DeskStyle.edge).frame(height: selected ? 2 : 0.5) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct StatisticsCalendarCell: View {
    let side: CGFloat
    let color: Color
    let selected: Bool
    let label: String
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: side, height: side)
                .overlay {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(selected ? DeskStyle.accent : hovered ? DeskStyle.accent.opacity(0.4) : .clear, lineWidth: 1)
                }
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .onHover { hovered = $0 }
    }
}
