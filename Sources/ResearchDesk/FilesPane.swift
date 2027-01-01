import SwiftUI
import AppKit
import AVKit

enum FileBrowserIO {
    static let folderArchiveScript = #"""
import os, sys, zipfile
root = os.path.abspath(sys.argv[1])
folder = os.path.abspath(sys.argv[2])
if os.path.commonpath([root, folder]) != root or not os.path.isdir(folder):
    sys.exit("Folder is unavailable or outside the workspace.")
name = os.path.basename(folder.rstrip(os.sep)) or "workspace"
with zipfile.ZipFile(sys.stdout.buffer, "w", compression=zipfile.ZIP_DEFLATED, allowZip64=True) as archive:
    for current, directories, files in os.walk(folder, followlinks=False, onerror=lambda error: (_ for _ in ()).throw(error)):
        directories[:] = [d for d in directories if not os.path.islink(os.path.join(current, d))]
        relative = os.path.relpath(current, folder)
        target = name if relative == "." else os.path.join(name, relative)
        archive.writestr(target.replace(os.sep, "/") + "/", b"")
        for file in files:
            path = os.path.join(current, file)
            if os.path.islink(path) or not os.path.isfile(path): continue
            archive.write(path, os.path.join(target, file).replace(os.sep, "/"))
"""#

    static func downloadFolder(_ project: Project, path: String, directory: URL) throws -> URL {
        guard containsPath(path, in: project.path) else { throw CocoaError(.fileReadNoPermission) }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".research-desk-" + UUID().uuidString)
        let errorURL = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: temporary); try? manager.removeItem(at: errorURL) }
        guard manager.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              manager.createFile(atPath: errorURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        let output = try FileHandle(forWritingTo: temporary)
        let errors = try FileHandle(forWritingTo: errorURL)
        defer { try? output.close(); try? errors.close() }
        let process = Process()
        let args = ["python3", "-c", folderArchiveScript, project.path, path]
        if project.isRemote {
            guard !project.host.hasPrefix("-"), project.host.range(of: #"^[a-zA-Z0-9._@-]+$"#, options: .regularExpression) != nil else { throw CocoaError(.fileReadNoPermission) }
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = Command.sshArguments(host: project.host, command: args.map(Command.shellQuote).joined(separator: " "))
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = args
        }
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = (try? String(contentsOf: errorURL, encoding: .utf8)) ?? "Could not download folder."
            throw ResearchError.message(String(message.suffix(4000)))
        }
        try output.close()
        let name = URL(fileURLWithPath: path).lastPathComponent
        var index = 0
        while true {
            let suffix = index == 0 ? "" : " (\(index))"
            let destination = directory.appendingPathComponent(name + suffix + ".zip")
            do { try manager.moveItem(at: temporary, to: destination); return destination }
            catch CocoaError.fileWriteFileExists { index += 1 }
        }
    }
    static func containsPath(_ path: String, in root: String) -> Bool {
        func normalized(_ value: String) -> String {
            var parts: [Substring] = []
            for part in URL(fileURLWithPath: value).path.split(separator: "/") {
                if part == ".." { if !parts.isEmpty { parts.removeLast() } }
                else if part != "." { parts.append(part) }
            }
            return "/" + parts.joined(separator: "/")
        }
        let base = normalized(root)
        let file = normalized(path)
        return file == base || file.hasPrefix(base == "/" ? "/" : base + "/")
    }

    static let remotePathScript = """
    import os,sys
    requested_root=os.path.abspath(os.path.expanduser(sys.argv[1]))
    requested_path=os.path.abspath(os.path.expanduser(sys.argv[2]))
    if os.path.commonpath([requested_root,requested_path]) != requested_root:
        sys.exit('File path is outside this project.\\nRequested file: '+requested_path+'\\nProject: '+requested_root)
    p=os.path.realpath(requested_path)
    """

    static let remotePreviewScript = remotePathScript + "\n" + """
    import base64,stat
    try:
        with open(p,'rb') as f:
            info=os.fstat(f.fileno())
            if not stat.S_ISREG(info.st_mode):
                sys.exit('Not a regular file: '+requested_path)
            if info.st_size>15000000:
                sys.exit('File is larger than 15 MB: '+requested_path)
            data=f.read(15000001)
            if len(data)>15000000:
                sys.exit('File is larger than 15 MB: '+requested_path)
            sys.stdout.write(base64.b64encode(data).decode('ascii'))
    except OSError as error:
        sys.exit('Could not read '+requested_path+': '+str(error))
    """

    static let remoteCopyScript = remotePathScript + "\n" + """
        import stat,shutil
        limit=int(sys.argv[3])
        prefix=int(sys.argv[4]) if len(sys.argv)>4 else -1
        try:
            with open(p,'rb') as f:
                info=os.fstat(f.fileno())
                if not stat.S_ISREG(info.st_mode):
                    sys.exit('Not a regular file: '+requested_path)
                if limit>=0 and info.st_size>limit:
                    sys.exit('File is too large to preview. Download it from the Files context menu.')
                if prefix>=0: sys.stdout.buffer.write(f.read(prefix))
                else: shutil.copyfileobj(f,sys.stdout.buffer,1024*1024)
        except OSError as error:
            sys.exit('Could not read '+requested_path+': '+str(error))
        """

    /// Streams remote bytes to disk, so downloads and movies do not pass through base64 or RAM.
    static func copyFile(_ project: Project, path: String, to destination: URL, limit: Int? = nil, prefix: Int? = nil, cancellation: PreviewCancellation? = nil) throws {
        try cancellation?.check()
        if !project.isRemote {
            guard containsPath(path, in: project.path) else {
                throw CocoaError(.fileReadNoPermission)
            }
            let source = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
            if let limit, (values.fileSize ?? 0) > limit {
                throw NSError(domain: "ResearchDesk", code: 1, userInfo: [NSLocalizedDescriptionKey: "Media preview is limited to 500 MB. Download the file to play it locally."])
            }
            if let prefix {
                let input = try FileHandle(forReadingFrom: source)
                defer { try? input.close() }
                let data = try input.read(upToCount: prefix) ?? Data()
                try cancellation?.check()
                guard FileManager.default.createFile(atPath: destination.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
            } else { try FileManager.default.copyItem(at: source, to: destination) }
            return
        }
        guard !project.host.hasPrefix("-"), project.host.range(of: #"^[a-zA-Z0-9._@-]+$"#, options: .regularExpression) != nil else {
            throw CocoaError(.fileReadNoPermission)
        }
        let command = "python3 -c " + Command.shellQuote(remoteCopyScript) + " " + Command.shellQuote(project.path) + " " + Command.shellQuote(path) + " " + String(limit ?? -1) + " " + String(prefix ?? -1)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = Command.sshArguments(host: project.host, command: command)
        let errorURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              FileManager.default.createFile(atPath: errorURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        let output = try FileHandle(forWritingTo: destination)
        let errors = try FileHandle(forWritingTo: errorURL)
        defer { try? output.close(); try? errors.close(); try? FileManager.default.removeItem(at: errorURL) }
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let deadline = Date().addingTimeInterval(300)
        while process.isRunning && Date() < deadline {
            do { try cancellation?.check() } catch {
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
                throw error
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning { process.terminate(); process.waitUntilExit(); throw NSError(domain: "ResearchDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: "Transfer timed out. Try again."]) }
        guard process.terminationStatus == 0 else {
            let message = (try? String(contentsOf: errorURL, encoding: .utf8)) ?? "Could not download remote file."
            throw NSError(domain: "ResearchDesk", code: 3, userInfo: [NSLocalizedDescriptionKey: String(message.suffix(4000))])
        }
    }

    static func download(_ project: Project, path: String, directory: URL) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".research-desk-" + UUID().uuidString)
        defer { try? manager.removeItem(at: temporary) }
        try copyFile(project, path: path, to: temporary)
        let name = URL(fileURLWithPath: path).lastPathComponent
        let original = directory.appendingPathComponent(name)
        var candidate = original
        var index = 1
        while true {
            do { try manager.moveItem(at: temporary, to: candidate); return candidate }
            catch CocoaError.fileWriteFileExists {
                let ext = original.pathExtension
                let stem = ext.isEmpty ? name : original.deletingPathExtension().lastPathComponent
                candidate = directory.appendingPathComponent("\(stem) (\(index))" + (ext.isEmpty ? "" : "." + ext))
                index += 1
            }
        }
    }

    static func uncommittedPaths(_ project: Project) -> Set<String> {
        let command = "python3 -c " + Command.shellQuote(gitStatusScript) + " " + Command.shellQuote(project.path)
        let result = project.isRemote ? Command.ssh(project.host, command, maxOutput: 2_000_000) : Command.run("/bin/zsh", ["-c", command], maxOutput: 2_000_000)
        guard result.2 == 0, let paths = try? JSONDecoder().decode([String].self, from: Data(result.0.utf8)) else { return [] }
        return Set(paths)
    }
    static func isUncommitted(_ path: String, directory: Bool, changes: Set<String>) -> Bool {
        changes.contains(path) || (directory && changes.contains { $0.hasPrefix(path.hasSuffix("/") ? path : path + "/") })
    }
    static let gitStatusScript = #"""
import os, subprocess, sys, json
project = os.path.abspath(sys.argv[1])
root = subprocess.run(['git', '-C', project, 'rev-parse', '--show-toplevel'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
if root.returncode:
    print('[]'); sys.exit(0)
root = os.fsdecode(root.stdout).rstrip('\n')
status = subprocess.run(['git', '-C', project, 'status', '--porcelain=v1', '-z', '--untracked-files=all', '--', '.'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
if status.returncode:
    print('[]'); sys.exit(0)
entries = status.stdout.split(b'\0')
paths = set()
i = 0
while i < len(entries):
    entry = entries[i]; i += 1
    if len(entry) < 4: continue
    names = [entry[3:]]
    if b'R' in entry[:2] or b'C' in entry[:2]:
        if i < len(entries): names.append(entries[i]); i += 1
    for name in names:
        absolute = os.path.join(root, os.fsdecode(name))
        relative = os.path.relpath(absolute, os.path.realpath(project))
        if relative == '..' or relative.startswith('../'): continue
        paths.add(os.path.normpath(os.path.join(project, relative)))
print(json.dumps(sorted(paths)))
"""#

    static func listing(_ project: Project, path: String, cancellation: PreviewCancellation? = nil) -> (RemoteListing?, String) {
        if project.isRemote { return Command.remoteListing(host: project.host, path: path, cancellation: cancellation) }
        let directory = URL(fileURLWithPath: path)
        guard containsPath(path, in: project.path) else {
            return (nil, "Folder is outside this project")
        }
        do {
            try cancellation?.check()
            let urls = try FileManager.default.contentsOfDirectory(at: directory.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [])
            let entries = try urls.map { url -> RemoteEntry in
                try cancellation?.check()
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                let isDirectory = values?.isSymbolicLink == true
                    ? ((try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false)
                    : (values?.isDirectory ?? false)
                return RemoteEntry(name: url.lastPathComponent, directory: isDirectory)
            }.sorted { left, right in
                if left.directory != right.directory { return left.directory }
                return left.name.localizedStandardCompare(right.name) == .orderedAscending
            }
            return (RemoteListing(path: directory.path, entries: Array(entries.prefix(500))), "")
        } catch { return (nil, error.localizedDescription) }
    }
}

final class MediaPreviewFile: Sendable {
    let url: URL
    private let ownsDirectory: Bool
    init(url: URL, ownsDirectory: Bool = true) { self.url = url; self.ownsDirectory = ownsDirectory }

    static func load(project: Project, path: String, cancellation: PreviewCancellation? = nil) throws -> MediaPreviewFile {
        try cancellation?.check()
        if !project.isRemote {
            guard FileBrowserIO.containsPath(path, in: project.path) else { throw CocoaError(.fileReadNoPermission) }
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
            // AVPlayer can read and seek in the original file without staging the whole movie.
            return MediaPreviewFile(url: url, ownsDirectory: false)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("research-desk-media-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            let media = MediaPreviewFile(url: folder.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent))
            try FileBrowserIO.copyFile(project, path: path, to: media.url, limit: 500_000_000, cancellation: cancellation)
            try cancellation?.check()
            return media
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    deinit { if ownsDirectory { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
}

struct FilePreview: Sendable {
    static func isMovie(_ name: String) -> Bool {
        ["mp4", "m4v", "mov"].contains(URL(fileURLWithPath: name).pathExtension.lowercased())
    }
    var media: MediaPreviewFile? = nil
    var isGIF: Bool { URL(fileURLWithPath: name).pathExtension.lowercased() == "gif" }

    let name: String
    let path: String
    let data: Data
    let isImage: Bool
    var content: PreviewContent? = nil
}

@MainActor final class FileBrowserModel: ObservableObject {
    let project: Project
    @Published var directory: String
    @Published var entries: [RemoteEntry] = []
    @Published var selectedPath: String?
    @Published var search = ""
    @Published var renderMarkdown = true
    @Published var loading = false
    @Published var error = ""
    @Published var downloading = false
    @Published var downloadError = ""
    @Published var uncommittedPaths: Set<String> = []
    private var loadingGit = false
    private var gitChecked: Date?
    private var gitRefreshPending = false
    private var listingCache = DirectoryListingCache()
    private var requestID = UUID()
    private var listingCancellation: PreviewCancellation?
    private var pendingDirectory: String?
    private let listDirectory: @Sendable (Project, String, PreviewCancellation) -> (RemoteListing?, String)
    @Published private(set) var changedEntries: Set<String> = []

    func download(path: String, folder: Bool = false) {
        guard !downloading else { return }
        downloading = true
        downloadError = ""
        let project = project
        Task.detached { [weak self] in
            do {
                let directory = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                _ = try folder ? FileBrowserIO.downloadFolder(project, path: path, directory: directory) : FileBrowserIO.download(project, path: path, directory: directory)
                await MainActor.run {
                    self?.downloading = false
                }
            } catch {
                let message = error.localizedDescription
                await MainActor.run { self?.downloading = false; self?.downloadError = message }
            }
        }
    }

    init(project: Project, listDirectory: @escaping @Sendable (Project, String, PreviewCancellation) -> (RemoteListing?, String) = { project, path, cancellation in
        FileBrowserIO.listing(project, path: path, cancellation: cancellation)
    }) {
        self.project = project
        self.listDirectory = listDirectory
        directory = project.path
        load(project.path)
    }

    deinit { listingCancellation?.cancel() }

    private func updateChangedEntries() {
        var result = uncommittedPaths
        for path in uncommittedPaths {
            var parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
            while FileBrowserIO.containsPath(parent, in: project.path) {
                result.insert(parent)
                let next = URL(fileURLWithPath: parent).deletingLastPathComponent().path
                if next == parent { break }
                parent = next
            }
        }
        if changedEntries != result { changedEntries = result }
    }

    func refreshGitStatus(force: Bool = false) {
        if loadingGit { gitRefreshPending = gitRefreshPending || force; return }
        if !force, let gitChecked, Date().timeIntervalSince(gitChecked) < 10 { return }
        loadingGit = true
        let project = project
        Task { [weak self] in
            let changes = await Task.detached(priority: .background) { FileBrowserIO.uncommittedPaths(project) }.value
            guard let self else { return }
            if self.uncommittedPaths != changes { self.uncommittedPaths = changes; self.updateChangedEntries() }
            self.gitChecked = Date()
            self.loadingGit = false
            if self.gitRefreshPending {
                self.gitRefreshPending = false
                self.refreshGitStatus(force: true)
            }
        }
    }

    var canGoUp: Bool { directory != project.path }

    func up() {
        guard canGoUp else { return }
        load(URL(fileURLWithPath: directory).deletingLastPathComponent().path)
    }

    func open(_ entry: RemoteEntry) {
        let path = URL(fileURLWithPath: directory).appendingPathComponent(entry.name).path
        if entry.directory { load(path) } else { show(path: path, name: entry.name) }
    }

    func invalidateListings() { listingCache.removeAll() }

    func load(_ path: String, force: Bool = false) {
        guard FileBrowserIO.containsPath(path, in: project.path) else { return }
        if !force, pendingDirectory == path { return }
        listingCancellation?.cancel()
        listingCancellation = nil
        pendingDirectory = nil
        requestID = UUID()
        let request = requestID
        error = ""
        selectedPath = nil
        directory = path
        // Folder contents change only on an explicit refresh or a completed Git action.
        // Revisiting a folder should never wait for another SSH listing or Git scan.
        if !force, let listing = listingCache.previousValue(for: path) {
            entries = listing.entries
            loading = false
            return
        }
        entries = listingCache.previousValue(for: path)?.entries ?? []
        loading = true
        pendingDirectory = path
        let cancellation = PreviewCancellation()
        listingCancellation = cancellation
        let project = self.project, listDirectory = self.listDirectory
        Task.detached(priority: .userInitiated) { [weak self] in
            let (listing, failure) = listDirectory(project, path, cancellation)
            guard (try? cancellation.check()) != nil else { return }
            await MainActor.run {
                guard let self, self.requestID == request else { return }
                self.pendingDirectory = nil
                self.listingCancellation = nil
                self.loading = false
                self.error = failure
                if let listing {
                    self.listingCache.insert(listing, for: path)
                    self.directory = listing.path
                    self.entries = listing.entries
                }
            }
        }
    }

    func show(path: String, name: String) {
        // The shared preview owns loading and cancellation; selecting a file does no I/O.
        guard selectedPath != path else { return }
        selectedPath = path
    }
}

struct FilesPane: View {
    @ObservedObject var browser: FileBrowserModel
    @State private var linkedPath: String?
    @State private var commitMessage = ""
    @State private var showingCommit = false
    @State private var gitBusy = false
    @State private var gitMessage = ""

    private var visibleEntries: [RemoteEntry] {
        guard !browser.search.isEmpty else { return browser.entries }
        return browser.entries.filter { $0.name.localizedCaseInsensitiveContains(browser.search) }
    }

    var body: some View {
        let changed = browser.changedEntries
        HSplitView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Button { browser.up() } label: { Image(systemName: "arrow.left") }
                        .buttonStyle(DeskButtonStyle(compact: true)).disabled(!browser.canGoUp).help("Parent folder")
                    Text(browser.directory == browser.project.path ? browser.project.name : URL(fileURLWithPath: browser.directory).lastPathComponent)
                        .font(DeskTypography.controlLabel).lineLimit(1)
                        .help(fullPath(browser.directory))
                    Spacer(minLength: 0)
                    Button { browser.load(browser.directory, force: true); browser.refreshGitStatus(force: true) } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(DeskButtonStyle(compact: true)).help("Refresh files and Git status")
                }
                TextField("Filter this folder", text: $browser.search)
                    .textFieldStyle(DeskFieldStyle())
                HStack(spacing: 8) {
                    Menu {
                        Button("Refresh status") { browser.refreshGitStatus(force: true) }
                        Divider()
                        Button("Stage all") { runGit(["add", "-A", "--", "."]) }
                        Button("Commit…") { showingCommit = true }
                        Divider()
                        Button("Push") { runGit(["push"]) }
                        Button("Pull") { runGit(["pull"]) }
                        Button("Fetch") { runGit(["fetch"]) }
                    } label: {
                        Label("Git", systemImage: "arrow.triangle.branch")
                            .font(DeskTypography.controlLabel)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .help("Git actions").disabled(gitBusy)
                    Spacer()
                    if gitBusy || browser.downloading { ProgressView().controlSize(.small) }
                    Button { browser.download(path: browser.directory, folder: true) } label: {
                        Image(systemName: "arrow.down.to.line").frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain).foregroundStyle(DeskStyle.muted)
                    .help("Download current folder as ZIP")
                    .accessibilityLabel("Download current folder as ZIP")
                    .disabled(browser.downloading)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(DeskStyle.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: DeskRadius.control))
                if !gitMessage.isEmpty { Text(gitMessage).font(.caption).textSelection(.enabled) }
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(visibleEntries) { entry in
                            let path = URL(fileURLWithPath: browser.directory).appendingPathComponent(entry.name).path
                            Button { browser.open(entry) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: entry.directory ? "folder" : "doc.text")
                                        .foregroundStyle(DeskStyle.muted)
                                        .frame(width: 16)
                                    Text(entry.name).font(DeskTypography.control).lineLimit(1)
                                    Spacer()
                                    if entry.directory { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(DeskStyle.muted) }
                                    if changed.contains(path) {
                                        Circle().fill(Color.gray).frame(width: 5, height: 5)
                                            .help("Uncommitted changes").accessibilityLabel("Uncommitted changes")
                                    }
                                }.padding(.horizontal, 8).padding(.vertical, 5)
                                    .background(browser.selectedPath == path ? DeskStyle.raised : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 4))
                            }.buttonStyle(.plain)
                                .help(fullPath(path))
                                .contextMenu {
                                    if !entry.directory {
                                        Button("Download to Downloads") { browser.download(path: path) }.disabled(browser.downloading)
                                    }
                                }
                        }
                    }
                }
                if !browser.downloadError.isEmpty {
                    DeskErrorBanner(message: browser.downloadError, title: "Download failed", onDismiss: { browser.downloadError = "" })
                }
                if browser.loading { ProgressView().controlSize(.small) }
                if !browser.error.isEmpty { DeskErrorBanner(message: browser.error, title: "Could not load files", onDismiss: { browser.error = "" }) }
            }.padding(12).frame(minWidth: 150, idealWidth: 234, maxWidth: .infinity, maxHeight: .infinity)
                .background(DeskStyle.surface)
            previewPane.frame(minWidth: 220, idealWidth: 700, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DeskStyle.background)
        .sheet(isPresented: $showingCommit) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Commit staged changes").font(DeskTypography.sheetTitle)
                TextField("Commit message", text: $commitMessage)
                    .textFieldStyle(DeskFieldStyle())
                HStack {
                    Spacer()
                    Button("Cancel") { showingCommit = false }
                    Button("Commit") {
                        let message = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
                        showingCommit = false
                        runGit(["commit", "-m", message])
                    }.disabled(commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || gitBusy)
                }
            }.padding(24).frame(width: 450)
        }
        .sheet(isPresented: Binding(get: { linkedPath != nil }, set: { if !$0 { linkedPath = nil } })) {
            if let linkedPath {
                VStack {
                    HStack { Spacer(); Button("Close") { self.linkedPath = nil } }
                    AgentFilePreview(project: browser.project, path: linkedPath, openLink: { url in
                        guard let path = AgentFileLink.path(url, project: browser.project) else { return .systemAction }
                        self.linkedPath = path; return .handled
                    }).id(linkedPath)
                }.padding(16).frame(minWidth: 700, minHeight: 540)
            }
        }

    }

    private func runGit(_ arguments: [String]) {
        guard !gitBusy else { return }
        gitBusy = true
        gitMessage = ""
        let project = browser.project
        Task {
            let result = await Task.detached {
                let command = "GIT_TERMINAL_PROMPT=0 git -C " + Command.shellQuote(project.path) + " " + arguments.map(Command.shellQuote).joined(separator: " ")
                return project.isRemote ? Command.ssh(project.host, command, timeout: 120) : Command.run("/bin/zsh", ["-c", command], timeout: 120)
            }.value
            gitBusy = false
            let output = [result.0, result.1].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n")
            gitMessage = output.isEmpty ? (result.2 == 0 ? "Done" : "Git failed (\(result.2)).") : output
            if result.2 == 0 && arguments.first == "commit" { commitMessage = "" }
            browser.invalidateListings()
            browser.refreshGitStatus(force: true)
        }
    }

    private func fullPath(_ path: String) -> String {
        browser.project.isRemote ? browser.project.host + ":" + path : path
    }

    @ViewBuilder private var previewPane: some View {
        if let path = browser.selectedPath {
            AgentFilePreviewContent(project: browser.project, path: path, openLink: { url in
                guard let path = AgentFileLink.path(url, project: browser.project) else { return .systemAction }
                linkedPath = path; return .handled
            }, markdownPreview: $browser.renderMarkdown,
               download: { browser.download(path: path) }, downloading: browser.downloading)
                .id(path).padding(10)
        } else {
            Text("Select a file")
                .font(DeskTypography.code)
                .foregroundStyle(DeskStyle.muted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// AppKit advances GIF frames; SwiftUI's static Image only draws a single frame.
struct DeskAnimatedImage: NSViewRepresentable {
    let image: NSImage
    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }
    func updateNSView(_ view: NSImageView, context: Context) { view.image = image }
    static func dismantleNSView(_ view: NSImageView, coordinator: ()) { view.animates = false; view.image = nil }
}

/// Use AppKit directly: the SwiftUI VideoPlayer overlay can abort while creating
/// its generic view metadata on some macOS/Swift runtime combinations.
struct DeskMoviePlayer: NSViewRepresentable {
    let media: MediaPreviewFile

    final class Coordinator {
        var media: MediaPreviewFile?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        view.allowsPictureInPicturePlayback = true
        view.videoGravity = .resizeAspect
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        guard context.coordinator.media?.url != media.url else { return }
        view.player?.pause()
        view.player = nil
        context.coordinator.media = media
        view.player = AVPlayer(url: media.url)
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        view.player?.pause()
        view.player?.replaceCurrentItem(with: nil)
        view.player = nil
        coordinator.media = nil
    }
}
