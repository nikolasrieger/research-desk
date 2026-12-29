import SwiftUI

struct DeskSidebarBackdrop: View {
    @AppStorage("paperAppearance", store: UserDefaults(suiteName: WorkspaceStorage.domain)) private var paper = false
    var body: some View {
        if paper {
            DeskStyle.sidebar
        } else {
            DeskVibrancy().overlay(DeskStyle.sidebar.opacity(0.82))
        }
    }
}

struct DeskNavigationLabel: View {
    let title: String
    let symbol: String
    let selected: Bool
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? DeskStyle.controlText : DeskStyle.muted)
                .frame(width: 27, height: 27)
                .background(Color.primary.opacity(selected ? 0.065 : 0.035), in: RoundedRectangle(cornerRadius: 8))
            Text(title).font(.system(size: 12.5, weight: selected ? .semibold : .medium))
            Spacer(minLength: 0)
        }.padding(.horizontal, 10).frame(height: 43)
            .contentShape(RoundedRectangle(cornerRadius: 10))
    }
}

struct DeskNavigationStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        Row(label: configuration.label, selected: selected, pressed: configuration.isPressed)
    }
    private struct Row<Label: View>: View {
        let label: Label
        let selected: Bool
        let pressed: Bool
        @State private var hovered = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            label.foregroundStyle(selected ? DeskStyle.controlText : DeskStyle.accent)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(pressed ? 0.09 : selected ? 0.065 : hovered ? 0.035 : 0))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.primary.opacity(selected ? 0.10 : hovered ? 0.06 : 0), lineWidth: 0.5)
                        }
                }
                .onHover { hovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
        }
    }
}

struct DeskSettingsPopover: View {
    @Binding var petVisible: Bool
    @AppStorage("paperAppearance", store: UserDefaults(suiteName: WorkspaceStorage.domain)) private var paperEnabled = false
    @State private var showPaperControls = false
    let showSkills: () -> Void
    let showUsage: () -> Void
    let showArchived: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            item("Skills", symbol: "sparkle", action: showSkills)
            item("Usage", symbol: "chart.bar", action: showUsage)
            item("Archived workspaces", symbol: "archivebox", action: showArchived)
            Divider().padding(.vertical, 5)
            HStack(spacing: 8) {
                Text("Desk pet").font(.system(size: 12)).foregroundStyle(DeskStyle.controlText)
                Spacer()
                Toggle("Desk pet", isOn: $petVisible).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }.padding(.horizontal, 10).frame(height: 32)
            HStack(spacing: 8) {
                Button("Paper-style") { showPaperControls = true }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(DeskStyle.controlText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .popover(isPresented: $showPaperControls, arrowEdge: .trailing) {
                        PaperDisplaySettings()
                            .padding(16).frame(width: 350)
                            .background(DeskStyle.surface)
                            .deskAppearance().paperScreen()
                    }
                Toggle("Paper-style enabled", isOn: $paperEnabled)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }.padding(.horizontal, 10).frame(height: 32)
        }.padding(8).frame(width: 220).background(DeskStyle.surface)
    }
    private func item(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 12))
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).frame(height: 32)
        }.buttonStyle(DeskSidebarRowStyle(selected: false))
    }
}
