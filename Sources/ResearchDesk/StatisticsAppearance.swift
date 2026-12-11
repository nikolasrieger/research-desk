import SwiftUI

private struct StatisticsPanelModifier: ViewModifier {
    var padding: CGFloat
    func body(content: Content) -> some View {
        content.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(DeskStyle.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.055), lineWidth: 0.5) }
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
            VStack(alignment: .leading, spacing: 15) {
                HStack(spacing: 7) {
                    Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(selected ? DeskStyle.highlight : DeskStyle.muted)
                    Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(DeskStyle.muted)
                    Spacer(minLength: 0)
                    Circle().fill(selected ? DeskStyle.highlight : .clear).frame(width: 4, height: 4)
                }
                Text(value).font(.system(size: 32, weight: .regular)).tracking(-0.8).monospacedDigit()
                    .foregroundStyle(DeskStyle.accent).lineLimit(1).minimumScaleFactor(0.65)
                StatisticsSparkline(values: series, tint: selected ? DeskStyle.highlight : DeskStyle.muted.opacity(0.55))
                    .frame(height: 24).accessibilityHidden(true)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? DeskStyle.highlight.opacity(0.055) : Color.white.opacity(hovered ? 0.04 : 0.018), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? DeskStyle.highlight.opacity(0.45) : Color.white.opacity(hovered ? 0.13 : 0.065), lineWidth: 0.5)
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
            var baseline = Path()
            baseline.move(to: CGPoint(x: 0, y: size.height - 0.5))
            baseline.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
            context.stroke(baseline, with: .color(.white.opacity(0.045)), lineWidth: 0.5)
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
