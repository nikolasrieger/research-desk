import SwiftUI

struct PreviewWindowRequest: Codable, Hashable {
    let project: Project
    let path: String
}

struct OpenPreviewWindowButton: View {
    let project: Project
    let path: String
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open in New Window", systemImage: "arrow.up.forward.square") {
            openWindow(id: "file-preview", value: PreviewWindowRequest(project: project, path: path))
        }
        .labelStyle(.iconOnly)
        .buttonStyle(DeskButtonStyle(compact: true))
        .help("Open in New Window")
        .accessibilityLabel("Open in New Window")
    }
}

struct StandaloneFilePreview: View {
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
        .preferredColorScheme(.dark)
        .tint(DeskStyle.controlTint)
        .navigationTitle(URL(fileURLWithPath: path).lastPathComponent)
    }
}
