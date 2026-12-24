import SwiftUI
import AppKit

struct DeskSettingsHeader<Actions: View>: View {
    let title: String
    var subtitle: String = ""
    let symbol: String
    var busy = false
    let dismiss: () -> Void
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(DeskStyle.accent)
                .frame(width: 38, height: 38)
                .background(DeskStyle.raised, in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(DeskStyle.edge, lineWidth: 0.5))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(DeskTypography.sheetTitle).accessibilityAddTraits(.isHeader)
                if !subtitle.isEmpty { Text(subtitle).font(DeskTypography.caption).foregroundStyle(DeskStyle.muted) }
            }
            Spacer(minLength: 12)
            actions()
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                    .frame(width: 16, height: 26)
            }
            .buttonStyle(DeskButtonStyle(compact: true))
            .keyboardShortcut(.cancelAction).disabled(busy)
            .help("Close").accessibilityLabel("Close")
        }.padding(24)
    }
}

private struct SettingsContentHeight: PreferenceKey {
    static let defaultValue: [UUID: CGFloat] = [:]
    static func reduce(value: inout [UUID: CGFloat], nextValue: () -> [UUID: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct DeskSettingsContent<Content: View>: View {
    var maximumHeight: CGFloat = 480
    @ViewBuilder var content: () -> Content
    @State private var contentHeight: CGFloat = 1
    @State private var measurementID = UUID()

    var body: some View {
        ScrollView {
            content().frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: SettingsContentHeight.self, value: [measurementID: geometry.size.height])
                })
        }
        .frame(height: min(contentHeight, min(maximumHeight, max(160, (NSScreen.main?.visibleFrame.height ?? 800) - 220))))
        .onPreferenceChange(SettingsContentHeight.self) { heights in
            guard let height = heights[measurementID] else { return }
            if height.isFinite && abs(contentHeight - height) > 0.5 { contentHeight = height }
        }
    }
}

private struct SettingsSheetSize: NSViewRepresentable {
    let size: CGSize

    final class SizingView: NSView {
        var targetSize = CGSize.zero
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            resizeSheet()
        }
        func resizeSheet() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, window.sheetParent != nil,
                      self.targetSize.width > 0, self.targetSize.height > 1 else { return }
                let target = self.targetSize
                let current = window.contentRect(forFrameRect: window.frame).size
                guard abs(current.width - target.width) > 1 || abs(current.height - target.height) > 1 else { return }
                window.contentMinSize = NSSize(width: target.width, height: 1)
                window.setContentSize(target)
            }
        }
    }
    func makeNSView(context: Context) -> SizingView { SizingView() }
    func updateNSView(_ view: SizingView, context: Context) {
        view.targetSize = size
        view.resizeSheet()
    }
}

extension View {
    func deskSettingsSheet(width: CGFloat = 560) -> some View {
        frame(width: width).fixedSize(horizontal: false, vertical: true)
            .background(DeskStyle.background)
            .background(GeometryReader { geometry in
                SettingsSheetSize(size: geometry.size)
            })
    }
}
