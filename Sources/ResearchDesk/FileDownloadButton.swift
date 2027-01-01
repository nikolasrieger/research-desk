import SwiftUI

/// Downloads run independently of preview resolution, decoding, and rendering.
@MainActor final class FileDownloadState: ObservableObject {
    @Published private(set) var downloading = false
    @Published private(set) var error = ""
    @Published private(set) var downloadedURL: URL?

    func download(project: Project, path: String, directory: URL? = nil) async {
        guard !downloading else { return }
        downloading = true; error = ""; downloadedURL = nil
        defer { downloading = false }
        do {
            downloadedURL = try await Task.detached {
                let requested = project.isRemote ? path : (path as NSString).expandingTildeInPath
                let scoped = AgentFileLink.previewProject(path: requested, project: project)
                let destination = try directory ?? FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                return try FileBrowserIO.download(scoped, path: requested, directory: destination)
            }.value
        } catch { self.error = error.localizedDescription }
    }
}

struct FileDownloadButton: View {
    let project: Project
    let path: String
    var enabled = true
    @StateObject private var state = FileDownloadState()
    @StateObject private var feedback = CopyFeedback()
    @State private var showError = false

    var body: some View {
        Button {
            feedback.clear(); showError = false
            Task {
                await state.download(project: project, path: path)
                if state.downloadedURL != nil { feedback.succeeded() }
                else if !state.error.isEmpty { showError = true }
            }
        } label: {
            if state.downloading { ProgressView().controlSize(.mini).frame(width: 14, height: 14) }
            else { Image(systemName: feedback.copied ? "checkmark" : "arrow.down.to.line") }
        }
        .buttonStyle(DeskButtonStyle(compact: true))
        .disabled(!enabled || path.isEmpty || state.downloading)
        .help(state.downloading ? "Downloading…" : feedback.copied ? "Downloaded to Downloads" : "Download file to Downloads")
        .accessibilityLabel(state.downloading ? "Downloading file" : "Download file")
        .onChange(of: path) { _, _ in feedback.clear(); showError = false }
        .onDisappear { feedback.clear() }
        .popover(isPresented: $showError) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Could not download file").font(DeskTypography.sheetTitle)
                Text(state.error).font(.caption).textSelection(.enabled)
            }.padding(16).frame(maxWidth: 340)
        }
    }
}
