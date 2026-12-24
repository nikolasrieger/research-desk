import SwiftUI

private struct StatisticsPanelModifier: ViewModifier {
    var padding: CGFloat
    func body(content: Content) -> some View {
        content.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [Color.white.opacity(0.025), Color.white.opacity(0.008)], startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.045), lineWidth: 0.5) }
    }
}

extension View {
    func statisticsPanel(padding: CGFloat = 18) -> some View { modifier(StatisticsPanelModifier(padding: padding)) }
}

struct StatisticsMetricCard: View {
    let title: String
    let value: String
    let symbol: String
    let selected: Bool
    let series: [Double]
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 7) {
                    Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(selected ? DeskStyle.controlTint : DeskStyle.muted)
                    Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(selected ? DeskStyle.accent : DeskStyle.muted)
                    Spacer(minLength: 0)
                }
                HStack(alignment: .bottom, spacing: 12) {
                    Text(value).font(.system(size: 30, weight: .regular)).tracking(-0.9).monospacedDigit()
                        .foregroundStyle(selected ? Color.white.opacity(0.94) : DeskStyle.accent).lineLimit(1).minimumScaleFactor(0.65)
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                    StatisticsSparkline(values: series, tint: selected ? DeskStyle.highlight : DeskStyle.muted.opacity(0.4))
                        .frame(width: 62, height: 25).padding(.bottom, 4).accessibilityHidden(true)
                }
            }
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(LinearGradient(colors: selected
                        ? [DeskStyle.controlTint.opacity(0.13), DeskStyle.controlTint.opacity(0.035)]
                        : [Color.white.opacity(hovered ? 0.04 : 0.022), Color.white.opacity(0.008)],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? DeskStyle.controlTint.opacity(0.38) : Color.white.opacity(hovered ? 0.10 : 0.045), lineWidth: 0.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct StatisticsSparkline: View {
    let values: [Double]
    let tint: Color
    var body: some View {
        Canvas { context, size in
            guard let maximum = values.max(), maximum > 0 else { return }
            let step = size.width / CGFloat(values.count)
            let width = max(0.5, step - 1.5)
            for index in values.indices where values[index] > 0 {
                let height = max(1, CGFloat(values[index] / maximum) * (size.height - 1))
                let rect = CGRect(x: CGFloat(index) * step, y: size.height - height, width: width, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: min(1, width / 2)), with: .color(tint))
            }
        }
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
