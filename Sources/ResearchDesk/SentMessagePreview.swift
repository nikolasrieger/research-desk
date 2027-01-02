import SwiftUI

private struct SentMessageHeights: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

/// Limit rendered lines, including wrapped paragraphs, while retaining the complete sent message.
struct SentMessagePreview: View {
    let text: String
    @State private var expanded = false
    @State private var overflows = false

    private var message: some View {
        Text(text).font(DeskTypography.body).foregroundStyle(DeskStyle.accent)
    }
    private func height(_ name: String) -> some View {
        GeometryReader { geometry in
            Color.clear.preference(key: SentMessageHeights.self, value: [name: geometry.size.height])
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            message
                .lineLimit(expanded ? nil : 5)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .background(height("visible"))
                .background {
                    if !expanded {
                        GeometryReader { geometry in
                            message.lineLimit(6)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(width: geometry.size.width, alignment: .leading)
                                .background(height("sixLines"))
                                .hidden().accessibilityHidden(true)
                        }
                    }
                }
            if expanded || overflows {
                Button(expanded ? "Read less" : "Read more") { expanded.toggle() }
                    .buttonStyle(.plain).font(DeskTypography.caption)
                    .foregroundStyle(DeskStyle.accent)
                    .accessibilityLabel(expanded ? "Collapse sent message" : "Read full sent message")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onPreferenceChange(SentMessageHeights.self) { heights in
            guard !expanded, let visible = heights["visible"], let six = heights["sixLines"], visible > 0 else { return }
            let needed = six > visible + 0.5
            if overflows != needed { overflows = needed }
        }
        .onChange(of: text) { _, _ in expanded = false }
    }
}
