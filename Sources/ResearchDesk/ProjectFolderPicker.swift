import SwiftUI

struct ProjectFolderPicker: View {
    @Environment(\.dismiss) private var dismiss
    let host: String
    let initialPath: String
    let choose: ([URL]) -> Void

    @State private var path = ""
    @State private var address = ""
    @State private var folders: [RemoteEntry] = []
    @State private var filter = ""
    @State private var busy = false
    @State private var error = ""
    @State private var newFolder = false
    @State private var name = ""

    private var local: Bool { host.isEmpty }
    private var visibleFolders: [RemoteEntry] {
        folders.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 19)).foregroundStyle(DeskStyle.controlTint)
                    .frame(width: 38, height: 38)
                    .background(DeskStyle.controlTint.opacity(0.12), in: RoundedRectangle(cornerRadius: DeskRadius.card))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Choose project folder").font(DeskTypography.detailTitle)
                    Text(local ? "This Mac" : host).font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("New folder", systemImage: "folder.badge.plus") {
                    name = ""; newFolder = true
                }.buttonStyle(DeskButtonStyle()).disabled(path.isEmpty || busy)
            }
            HStack(spacing: 8) {
                Button {
                    browse(URL(fileURLWithPath: path).deletingLastPathComponent().path)
                } label: { Image(systemName: "arrow.up") }
                    .buttonStyle(DeskButtonStyle()).help("Parent folder").accessibilityLabel("Parent folder")
                    .disabled(path.isEmpty || path == "/" || busy)
                Button { browse("~") } label: { Image(systemName: "house") }
                    .buttonStyle(DeskButtonStyle()).help("Home folder").accessibilityLabel("Home folder").disabled(busy)
                TextField("Paste a folder path…", text: $address).textFieldStyle(DeskFieldStyle()).onSubmit { browse(address) }
                Button("Go") { browse(address) }.buttonStyle(DeskButtonStyle()).disabled(busy || address.isEmpty)
            }
            TextField("Filter folders", text: $filter).textFieldStyle(DeskFieldStyle())
            if !error.isEmpty { DeskErrorBanner(message: error, title: "Folder browser", onDismiss: { error = "" }) }
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(visibleFolders) { folder in
                        Button {
                            browse(URL(fileURLWithPath: path).appendingPathComponent(folder.name).path)
                        } label: {
                            HStack(spacing: 11) {
                                Image(systemName: "folder.fill").foregroundStyle(DeskStyle.controlTint.opacity(0.8))
                                Text(folder.name).lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(DeskStyle.muted)
                            }.padding(9).contentShape(Rectangle())
                        }.buttonStyle(DeskSidebarRowStyle(selected: false)).disabled(busy)
                    }
                    if visibleFolders.isEmpty && !busy {
                        Text(filter.isEmpty ? "No folders here" : "No matching folders")
                            .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                            .frame(maxWidth: .infinity).padding(28)
                    }
                }.padding(6)
            }.background(DeskStyle.surface, in: RoundedRectangle(cornerRadius: DeskRadius.card))
            HStack {
                if local { Button("Choose multiple folders…", action: nativePicker).disabled(busy) }
                Spacer()
                Button("Cancel") { dismiss() }.disabled(busy)
                Button(local ? "Add this folder" : "Choose this folder") {
                    choose([URL(fileURLWithPath: path)])
                    dismiss()
                }.buttonStyle(DeskButtonStyle(prominent: true)).disabled(path.isEmpty || busy)
            }
        }
        .padding(24).frame(width: 610, height: 510).background(DeskStyle.background)
        .foregroundStyle(DeskStyle.accent).buttonStyle(DeskButtonStyle()).preferredColorScheme(.dark)
        .interactiveDismissDisabled(busy)
        .onAppear { browse(initialPath) }
        .alert("New folder", isPresented: $newFolder) {
            TextField("Folder name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Create") { createFolder() }
        } message: { Text(path) }
    }

    private func nativePicker() {
        let panel = DeskOpenPanel()
        panel.directoryURL = path.isEmpty ? nil : URL(fileURLWithPath: path)
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add projects"
        panel.begin { response in
            guard response == .OK else { return }
            choose(panel.urls)
            dismiss()
        }
    }

    private func browse(_ input: String) {
        guard !busy else { return }
        let requested = PickerLocation.path(input, relativeTo: path)
        guard requested.hasPrefix("/") || requested == "~" || requested.hasPrefix("~/") else {
            error = "Enter an absolute folder path."; return
        }
        busy = true; error = ""
        let host = host
        Task {
            let (listing, failure) = await Task.detached { Self.list(host: host, path: requested) }.value
            busy = false
            guard let listing else { error = failure; return }
            path = listing.path; address = listing.path
            folders = listing.entries.filter(\.directory)
            filter = ""
        }
    }

    private func createFolder() {
        let folder = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folder.isEmpty, folder != ".", folder != "..", !folder.contains("/"),
              !folder.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            error = "Enter a single folder name without slashes or control characters."; return
        }
        let target = URL(fileURLWithPath: path).appendingPathComponent(folder, isDirectory: true)
        let host = host
        busy = true; error = ""
        Task {
            let failure = await Task.detached { () -> String? in
                if host.isEmpty {
                    do {
                        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                        return nil
                    } catch { return error.localizedDescription }
                }
                let script = "import os,sys; os.mkdir(sys.argv[1])"
                let command = "python3 -c " + Command.shellQuote(script) + " " + Command.shellQuote(target.path)
                let (_, error, status) = Command.ssh(host, command)
                return status == 0 ? nil : (error.isEmpty ? "Could not create folder." : error)
            }.value
            busy = false
            if let failure { error = failure } else { browse(target.path) }
        }
    }

    nonisolated private static func list(host: String, path: String) -> (RemoteListing?, String) {
        if !host.isEmpty { return Command.remoteListing(host: host, path: path) }
        let folder = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        do {
            let entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            let folders = entries.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .map { RemoteEntry(name: $0.lastPathComponent, directory: true) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return (RemoteListing(path: folder.path, entries: folders), "")
        } catch { return (nil, error.localizedDescription) }
    }
}
