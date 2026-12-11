import SwiftUI

/// Shared geometry: controls, cards and sheets each use one corner radius.
enum DeskRadius {
    static let control: CGFloat = 8
    static let card: CGFloat = 12
    static let sheet: CGFloat = 16
}

extension DeskTypography {
    static let sheetTitle = Font.system(size: 18, weight: .semibold)
    static let label = Font.system(size: 13, weight: .medium)
    static let metric = Font.system(size: 26, weight: .semibold).monospacedDigit()
    static let codeSmall = Font.system(size: 11, design: .monospaced)
}

/// A quiet raised panel used for grouped content.
struct DeskCardModifier: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content.padding(padding)
            .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: DeskRadius.card, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: DeskRadius.card, style: .continuous).strokeBorder(DeskStyle.edge, lineWidth: 0.5) }
    }
}
extension View {
    func deskCard(padding: CGFloat = 16) -> some View { modifier(DeskCardModifier(padding: padding)) }
}

/// The one segmented selector. Same look in sheets, headers and toolbars.
struct DeskSegmented<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: String
        var symbol: String? = nil
        var id: String { title }
    }
    @Binding var selection: Value
    let options: [Option]
    var fill = true
    var iconsOnly = false
    @Namespace private var space

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let selected = option.value == selection
                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) { selection = option.value }
                } label: {
                    HStack(spacing: 6) {
                        if let symbol = option.symbol { Image(systemName: symbol).font(.system(size: 11, weight: .medium)) }
                        if !iconsOnly || option.symbol == nil { Text(option.title).font(DeskTypography.controlLabel) }
                    }
                    .foregroundStyle(selected ? DeskStyle.accent : DeskStyle.muted)
                    .frame(maxWidth: fill ? .infinity : nil).padding(.horizontal, iconsOnly ? 9 : 12).frame(height: 28)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: DeskRadius.control - 2, style: .continuous)
                                .fill(Color.white.opacity(0.12))
                                .overlay { RoundedRectangle(cornerRadius: DeskRadius.control - 2, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5) }
                                .matchedGeometryEffect(id: "selection", in: space)
                        }
                    }
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .help(option.title).accessibilityLabel(option.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: DeskRadius.control + 1, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: DeskRadius.control + 1, style: .continuous).strokeBorder(DeskStyle.edge, lineWidth: 0.5) }
    }
}

/// Round icon-only button for sheet and pane headers.
struct DeskIconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(DeskButtonStyle(compact: true)).help(label).accessibilityLabel(label)
    }
}

/// Thin capsule meter; turns amber and red as a limit is approached.
struct DeskMeter: View {
    let fraction: Double
    var height: CGFloat = 6
    private var tint: Color { fraction >= 0.9 ? .red : fraction >= 0.75 ? .orange : DeskStyle.highlight }
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule().fill(tint).frame(width: max(height, geo.size.width * min(1, max(0, fraction))))
            }
        }.frame(height: height).animation(.easeOut(duration: 0.4), value: fraction)
    }
}

/// Shared title row for sheets and panes.
struct DeskSheetHeader<Trailing: View>: View {
    let title: String
    var dismiss: (() -> Void)? = nil
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(DeskTypography.sheetTitle).foregroundStyle(DeskStyle.accent).accessibilityAddTraits(.isHeader)
            Spacer()
            trailing()
            if let dismiss { DeskIconButton(symbol: "xmark", label: "Close", action: dismiss) }
        }
    }
}
