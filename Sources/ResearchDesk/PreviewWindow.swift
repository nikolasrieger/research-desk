import SwiftUI

struct PreviewWindowRequest: Codable, Hashable, Identifiable {
    let project: Project
    let path: String
    var id: String { project.id.uuidString + "\u{0}" + path }
}

private struct DeskPreviewActionKey: EnvironmentKey {
    static let defaultValue: @MainActor (PreviewWindowRequest) -> Void = { _ in }
}
extension EnvironmentValues {
    var deskOpenPreview: @MainActor (PreviewWindowRequest) -> Void {
        get { self[DeskPreviewActionKey.self] }
        set { self[DeskPreviewActionKey.self] = newValue }
    }
}

/// One presentation per desk window, shared by file-browser and linked previews.
/// The sheet stays attached to its desk and leaves a small margin around it.
private struct DeskPreviewPopupModifier: ViewModifier {
    @State private var request: PreviewWindowRequest?
    func body(content: Content) -> some View {
        GeometryReader { geometry in
            content
                .environment(\.deskOpenPreview, { request = $0 })
                .sheet(item: $request) { request in
                    DeskPreviewPopup(request: request, size: CGSize(
                        width: max(600, geometry.size.width - 40),
                        height: max(450, geometry.size.height - 40)))
                        .deskAppearance()
                }
        }
    }
}
extension View {
    func deskPreviewPopups() -> some View { modifier(DeskPreviewPopupModifier()) }
}

struct OpenPreviewWindowButton: View {
    let project: Project
    let path: String
    @Environment(\.deskOpenPreview) private var openPreview

    var body: some View {
        Button("Expand preview", systemImage: "arrow.up.left.and.arrow.down.right") {
            openPreview(PreviewWindowRequest(project: project, path: path))
        }
        .labelStyle(.iconOnly)
        .buttonStyle(DeskButtonStyle(compact: true))
        .help("Expand preview")
        .accessibilityLabel("Expand preview")
    }
}

struct DeskPreviewPopup: View {
    let request: PreviewWindowRequest
    let size: CGSize
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(URL(fileURLWithPath: request.path).lastPathComponent)
                    .font(DeskTypography.controlLabel).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Close preview", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly).buttonStyle(DeskButtonStyle(compact: true))
                    .keyboardShortcut(.cancelAction)
                    .help("Close preview (Esc)")
            }.foregroundStyle(DeskStyle.controlText).padding(.horizontal, 14).padding(.vertical, 8)
            Divider().overlay(DeskStyle.edge)
            StandaloneFilePreview(request: request).id(request)
        }
        .frame(width: size.width, height: size.height)
        .background(DeskStyle.sidebar)
    }
}

struct StandaloneFilePreview: View {
    @AppStorage("paperAppearance", store: UserDefaults(suiteName: WorkspaceStorage.domain)) private var paper = false
    let project: Project
    @State private var path: String

    init(request: PreviewWindowRequest) {
        project = request.project
        _path = State(initialValue: request.path)
    }

    var body: some View {
        AgentFilePreviewContent(project: project, path: path, openLink: { url in
            guard let next = AgentFileLink.path(url, project: project) else { return .systemAction }
            path = next
            return .handled
        }, allowsNewWindow: false)
        .id(path)
        .padding(12)
        .frame(minWidth: 600, minHeight: 400)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DeskStyle.background)
        .preferredColorScheme(paper ? .light : .dark)
        .paperScreen()
        .tint(DeskStyle.controlTint)
    }
}
