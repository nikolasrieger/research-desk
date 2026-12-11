import SwiftUI
import AppKit

@MainActor final class SidebarSizing: ObservableObject {
    @Published private(set) var width: CGFloat
    private let defaults: UserDefaults
    private static let key = "sidebarWidth"
    init(defaults: UserDefaults = UserDefaults(suiteName: WorkspaceStorage.domain) ?? .standard) {
        self.defaults = defaults
        let stored = defaults.object(forKey: Self.key) == nil ? 224 : defaults.double(forKey: Self.key)
        width = stored.isFinite ? min(360, max(200, stored)) : 224
    }
    func resize(to value: CGFloat) {
        guard value.isFinite else { return }
        let updated = min(360, max(200, value.rounded()))
        if width != updated { width = updated }
    }
    func save() { defaults.set(Double(width), forKey: Self.key) }
}

struct DeskSidebarResizeHandle: View {
    @ObservedObject var sizing: SidebarSizing
    @State private var dragStart: CGFloat?
    @State private var hovered = false
    var body: some View {
        Rectangle().fill(Color.white.opacity(hovered || dragStart != nil ? 0.16 : 0.035))
            .frame(width: 1).frame(width: 6).frame(maxHeight: .infinity)
            .background(Color.white.opacity(hovered || dragStart != nil ? 0.02 : 0))
            .contentShape(Rectangle())
            .onHover { value in
                hovered = value
                (value ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
            }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if dragStart == nil { dragStart = sizing.width }
                    sizing.resize(to: (dragStart ?? sizing.width) + value.translation.width)
                }
                .onEnded { value in
                    sizing.resize(to: (dragStart ?? sizing.width) + value.translation.width)
                    dragStart = nil
                    sizing.save()
                })
            .accessibilityElement()
            .accessibilityLabel("Sidebar width")
            .accessibilityValue("\(Int(sizing.width)) points")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: sizing.resize(to: sizing.width + 10)
                case .decrement: sizing.resize(to: sizing.width - 10)
                @unknown default: return
                }
                sizing.save()
            }
            .onDisappear { if hovered { NSCursor.arrow.set() } }
    }
}
