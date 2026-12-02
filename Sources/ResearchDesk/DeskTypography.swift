import SwiftUI

/// Shared type scale for app chrome and monospaced Markdown reading surfaces.
enum DeskTypography {
    static let pageTitle = Font.system(size: 26, weight: .medium)
    static let sectionTitle = Font.system(size: 14, weight: .medium)
    static let detailTitle = Font.system(size: 20, weight: .medium)
    static let body = Font.system(size: 14)
    static let control = Font.system(size: 12)
    static let controlLabel = Font.system(size: 12, weight: .medium)
    static let caption = Font.system(size: 11)
    static let small = Font.system(size: 10)
    static let code = Font.system(size: 12, design: .monospaced)

    static let markdownBody = Font.system(size: 14, design: .monospaced)

    static func markdownHeading(_ level: Int) -> Font {
        let size: CGFloat = level == 1 ? 26 : level == 2 ? 20 : 17
        return .system(size: size, weight: .medium, design: .monospaced)
    }
}

struct DeskPageHeader<Actions: View>: View {
    @Environment(\.deskSidebarHidden) private var sidebarHidden
    let title: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(spacing: 14) {
            if sidebarHidden { DeskSidebarToggle() }
            Text(title)
                .font(DeskTypography.pageTitle)
                .foregroundStyle(DeskStyle.accent)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            actions()
        }
        .frame(height: 46)
    }
}
