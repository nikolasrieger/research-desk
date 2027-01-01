import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Shared local/SSH browser used by attachment, image and folder pickers.
struct DeskFilePicker: View {
    var title = "Choose a file"
    var host = ""
    var initialPath = "~"
    var root: String? = nil
    var directoriesOnly = false
    var multiple = false
    var extensions: Set<String> = []
    var showsHiddenFiles = false
    var prompt = "Choose"
    var locations: [String] = []
    var selectedLocation = ""
    var selectLocation: ((String) -> Void)? = nil
    let choose: ([URL]) -> Void
    let cancel: () -> Void
    @State private var directory = ""
    @State private var address = ""
    @State private var filter = ""
    @State private var entries: [RemoteEntry] = []
    @State private var selection: Set<String> = []
    @State private var busy = false
    @State private var error = ""
    @State private var loadTask: Task<Void, Never>?
    @State private var loadCancellation: PreviewCancellation?
    private var hasPendingLocation: Bool {
        !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && address != directory
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: directoriesOnly ? "folder.fill" : "doc.on.doc")
                    .font(.system(size: 19)).foregroundStyle(DeskStyle.highlight)
                    .frame(width: 40, height: 40)
                    .background(DeskStyle.highlight.opacity(0.12), in: RoundedRectangle(cornerRadius: DeskRadius.card))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(DeskTypography.detailTitle)
                    if let selectLocation {
                        Menu {
                            ForEach(locations, id: \.self) { location in
                                Button { selectLocation(location) } label: {
                                    if location == selectedLocation { Label(location, systemImage: "checkmark") }
                                    else { Text(location) }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(selectedLocation).lineLimit(1).truncationMode(.middle)
                                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                            }.font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .accessibilityLabel("Image location: " + selectedLocation)
                    } else {
                        Text(host.isEmpty ? "This Mac" : host).font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                    }
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
            }
            HStack(spacing: 8) {
                Button { load(URL(fileURLWithPath: directory).deletingLastPathComponent().path) } label: { Image(systemName: "arrow.up") }
                    .help("Parent folder").accessibilityLabel("Parent folder")
                    .disabled(directory.isEmpty || directory == "/" || directory == root || busy)
                Button { load(root ?? "~") } label: { Image(systemName: "house") }
                    .help("Home folder").accessibilityLabel("Home folder").disabled(busy)
                TextField(directoriesOnly ? "Paste a folder path…" : "Paste a file or folder path…", text: $address).textFieldStyle(DeskFieldStyle()).onSubmit { load(address) }
                Button("Go") { load(address) }.disabled(address.isEmpty)
            }
            TextField("Filter by name", text: $filter).textFieldStyle(DeskFieldStyle())
            if !error.isEmpty { DeskErrorBanner(message: error, title: "Could not open location", onDismiss: { error = "" }) }
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(visibleEntries) { entry in
                        HStack(spacing: 0) {
                            Button {
                                if entry.directory && !(directoriesOnly && multiple) { load(URL(fileURLWithPath: directory).appendingPathComponent(entry.name).path) }
                                else if multiple {
                                    if selection.contains(entry.name) { selection.remove(entry.name) } else { selection.insert(entry.name) }
                                } else { selection = [entry.name] }
                            } label: {
                                HStack(spacing: 11) {
                                    Image(systemName: entry.directory ? "folder.fill" : "doc")
                                        .foregroundStyle(entry.directory ? DeskStyle.highlight : DeskStyle.muted).frame(width: 20)
                                    Text(entry.name).lineLimit(1)
                                    Spacer()
                                    if selection.contains(entry.name) { Image(systemName: "checkmark.circle.fill").foregroundStyle(DeskStyle.highlight) }
                                }.padding(10).contentShape(Rectangle())
                            }.buttonStyle(DeskSidebarRowStyle(selected: selection.contains(entry.name))).disabled(busy)
                            if entry.directory {
                                Button { load(URL(fileURLWithPath: directory).appendingPathComponent(entry.name).path) } label: {
                                    Image(systemName: "chevron.right").font(.caption).padding(10)
                                }.buttonStyle(.plain).help("Open folder").disabled(busy)
                            }
                        }
                    }
                    if visibleEntries.isEmpty && !busy {
                        Text(filter.isEmpty ? "No matching files or folders here" : "No matches")
                            .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted).frame(maxWidth: .infinity).padding(30)
                    }
                }.padding(6)
            }.background(DeskStyle.surface, in: RoundedRectangle(cornerRadius: DeskRadius.card))
            HStack {
                Text(selection.isEmpty ? "" : "\(selection.count) selected").font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(prompt) {
                    if hasPendingLocation { load(address); return }
                    choose(directoriesOnly && selection.isEmpty ? [URL(fileURLWithPath: directory)] : selection.sorted().map { URL(fileURLWithPath: directory).appendingPathComponent($0) })
                }.buttonStyle(DeskButtonStyle(prominent: true)).keyboardShortcut(.defaultAction)
                    .disabled(!hasPendingLocation && (busy || directory.isEmpty || (!directoriesOnly && selection.isEmpty)))
            }
        }.padding(24).frame(width: 650, height: 510).background(DeskStyle.background)
            .foregroundStyle(DeskStyle.accent).buttonStyle(DeskButtonStyle()).deskAppearance()
            .task { load(initialPath) }
            .onDisappear { loadTask?.cancel(); loadCancellation?.cancel() }
    }
    private var visibleEntries: [RemoteEntry] {
        entries.filter { (filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter)) && ($0.directory || (!directoriesOnly && (extensions.isEmpty || extensions.contains(URL(fileURLWithPath: $0.name).pathExtension.lowercased())))) }
    }
    private func load(_ input: String) {
        let requested = PickerLocation.path(input, relativeTo: directory)
        if let root, !requested.hasPrefix("~"), !FileBrowserIO.containsPath(requested, in: root) { error = "Choose a location inside the project."; return }
        loadTask?.cancel(); loadCancellation?.cancel()
        let cancellation = PreviewCancellation()
        loadCancellation = cancellation
        busy = true; error = ""
        loadTask = Task {
            let result = await withTaskCancellationHandler {
                await Task.detached { PickerLocation.list(host: host, path: requested, showsHiddenFiles: showsHiddenFiles, cancellation: cancellation) }.value
            } onCancel: { cancellation.cancel() }
            guard !Task.isCancelled else { return }
            busy = false
            if let listing = result.0 {
                if let root, !FileBrowserIO.containsPath(listing.path, in: root) { error = "Choose a location inside the project."; return }
                do {
                    if let file = try PickerLocation.selectedFile(in: listing, extensions: extensions, directoriesOnly: directoriesOnly) {
                        choose([file]); return
                    }
                } catch { self.error = error.localizedDescription; return }
                directory = listing.path; address = listing.path; entries = listing.entries; selection = []; filter = ""
            } else { error = result.1 }
        }
    }
}

enum PickerLocation {
    static func path(_ input: String, relativeTo directory: String) -> String {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" { value = String(value.dropFirst().dropLast()) }
        if let url = URL(string: value), url.isFileURL { return url.path }
        if value.hasPrefix("/") || value.hasPrefix("~") { return value }
        return URL(fileURLWithPath: directory.isEmpty ? "/" : directory).appendingPathComponent(value).standardizedFileURL.path
    }
    static func selectedFile(in listing: RemoteListing, extensions: Set<String>, directoriesOnly: Bool) throws -> URL? {
        guard let name = listing.selectedFile else { return nil }
        guard !directoriesOnly else { throw ResearchError.message("Choose a folder, rather than a file.") }
        let url = URL(fileURLWithPath: listing.path).appendingPathComponent(name)
        guard extensions.isEmpty || extensions.contains(url.pathExtension.lowercased()) else {
            throw ResearchError.message("This file type is not supported by this picker.")
        }
        return url
    }

    nonisolated static func list(host: String, path: String, showsHiddenFiles: Bool = false, cancellation: PreviewCancellation? = nil) -> (RemoteListing?, String) {
        if !host.isEmpty { return Command.remoteListing(host: host, path: path, cancellation: cancellation, allowFile: true) }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        do {
            try cancellation?.check()
            let values = try url.resourceValues(forKeys: [.isRegularFileKey])
            if values.isRegularFile == true {
                return (RemoteListing(path: url.deletingLastPathComponent().path,
                                      entries: [RemoteEntry(name: url.lastPathComponent, directory: false)], selectedFile: url.lastPathComponent), "")
            }
            let urls = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: showsHiddenFiles ? [] : [.skipsHiddenFiles])
            let entries = try urls.map { url in
                try cancellation?.check()
                return RemoteEntry(name: url.lastPathComponent, directory: try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
            }
                .sorted { $0.directory != $1.directory ? $0.directory : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return (RemoteListing(path: url.path, entries: entries), "")
        } catch { return (nil, error.localizedDescription) }
    }
}

/// Modal bridge for existing synchronous import actions, using the same styled browser.
@MainActor final class DeskOpenPanel {
    var directoryURL: URL?
    var initialPath: String?
    var host = ""
    var canChooseFiles = true
    var canChooseDirectories = false
    var canCreateDirectories = false
    var allowsMultipleSelection = false
    var allowedContentTypes: [UTType] = []
    var message = "Choose a file"
    var prompt = "Choose"
    var locations: [String] = []
    var selectedLocation = ""
    var selectLocation: ((String) -> Void)? = nil
    private(set) var urls: [URL] = []
    var url: URL? { urls.first }

    /// Shows the picker without blocking. A nested modal loop started from a SwiftUI
    /// action keeps SwiftUI from applying updates until it returns, so the picker's own
    /// view froze (busy spinner, dead buttons; only AppKit text fields reacted).
    func begin(_ completion: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 650, height: 510), styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = message
        panel.isReleasedWhenClosed = false
        let parent = NSApp.keyWindow ?? NSApp.mainWindow
        var done = false
        let finish: @MainActor (NSApplication.ModalResponse) -> Void = { [self] response in
            guard !done else { return }
            done = true
            if let parent { parent.endSheet(panel) } else { panel.orderOut(nil) }
            panel.contentView = nil
            completion(response)
            _ = self
        }
        panel.contentView = NSHostingView(rootView: DeskFilePicker(title: message, host: host, initialPath: initialPath ?? directoryURL?.path ?? "~", directoriesOnly: canChooseDirectories && !canChooseFiles, multiple: allowsMultipleSelection, extensions: Set(allowedContentTypes.flatMap { $0.tags[.filenameExtension] ?? [] }), prompt: prompt, choose: { [self] in urls = $0; finish(.OK) }, cancel: { finish(.cancel) }))
        if let parent {
            parent.beginSheet(panel)
        } else {
            panel.center()
            panel.makeKeyAndOrderFront(nil)
        }
    }
}
