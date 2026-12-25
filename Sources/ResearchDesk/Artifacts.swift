import SwiftUI
import UniformTypeIdentifiers

enum ArtifactLink {
    static func parse(_ input: String) -> URL? {
        guard let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return nil }
        if host == "claude.ai" {
            let pattern = #"^/(?:code/artifact|public/artifacts|artifacts?)/[A-Za-z0-9_-]+/?$"#
            guard url.path.range(of: pattern, options: .regularExpression) != nil else { return nil }
        } else if host.hasSuffix(".claude.site") {
            guard host != ".claude.site" else { return nil }
        } else { return nil }
        return url
    }

    static func latest(in data: Data) -> URL? {
        // Read complete JSON records only. A partial final record is normal
        // while Claude is writing its transcript.
        var latest: URL?
        let expression = try! NSRegularExpression(pattern: #"https://[^\s<>\"\\]+"#)
        func inspect(_ object: Any) {
            if let value = object as? String {
                let range = NSRange(value.startIndex..., in: value)
                for match in expression.matches(in: value, range: range) {
                    guard let found = Range(match.range, in: value) else { continue }
                    let candidate = String(value[found]).trimmingCharacters(in: CharacterSet(charactersIn: ").,;]}'"))
                    if let url = parse(candidate) { latest = url }
                }
            } else if let values = object as? [Any] { values.forEach(inspect) }
            else if let values = object as? [String: Any] { values.keys.sorted().forEach { inspect(values[$0]!) } }
        }
        for line in data.split(separator: 10) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            // A user's pasted URL is not evidence that Claude published it.
            if object["type"] as? String == "user" {
                let message = object["message"] as? [String: Any]
                let blocks = message?["content"] as? [[String: Any]] ?? []
                blocks.filter { $0["type"] as? String == "tool_result" }.forEach(inspect)
            } else { inspect(object) }
        }
        return latest
    }
}

enum ArtifactDiscovery {
    static let tailLimit = 8_000_000
    static func latest(project: Project, sessionID: String) throws -> URL? {
        guard UUID(uuidString: sessionID) != nil else { throw ResearchError.message("Invalid Claude session ID.") }
        if project.isRemote {
            let command = "python3 -c " + Command.shellQuote(remoteScript) + " " + Command.shellQuote(sessionID)
            let (output, failure, code) = Command.ssh(project.host, command, maxOutput: 16_000)
            guard code == 0 else { throw ResearchError.message(failure.isEmpty ? "Could not inspect the remote Claude session." : failure) }
            let record = try JSONDecoder().decode(RemoteResult.self, from: Data(output.utf8))
            if !record.found { throw ResearchError.message("The Claude transcript is not available yet. Publish an artifact in this session, then refresh.") }
            return record.url.flatMap(ArtifactLink.parse)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let config = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".claude")
        return try local(root: config.appendingPathComponent("projects"), sessionID: sessionID)
    }
    static func local(root: URL, sessionID: String) throws -> URL? {
        guard UUID(uuidString: sessionID) != nil else { throw ResearchError.message("Invalid Claude session ID.") }
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let candidates = folders.map { $0.appendingPathComponent(sessionID + ".jsonl") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) >
                ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
        guard let file = candidates.first else { throw ResearchError.message("The Claude transcript is not available yet. Publish an artifact in this session, then refresh.") }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        let start = end > UInt64(tailLimit) ? end - UInt64(tailLimit) : 0
        try handle.seek(toOffset: start)
        var data = try handle.read(upToCount: tailLimit) ?? Data()
        if start > 0, let newline = data.firstIndex(of: 10) { data = Data(data.suffix(from: data.index(after: newline))) }
        return ArtifactLink.latest(in: data)
    }
    private struct RemoteResult: Decodable { let found: Bool; let url: String? }
    static let remoteScript = #"""
import os, sys, json, glob, re
from urllib.parse import urlparse
sid = sys.argv[1]
assert re.fullmatch(r'[0-9a-fA-F-]{36}', sid)
root = os.path.join(os.environ.get('CLAUDE_CONFIG_DIR', os.path.expanduser('~/.claude')), 'projects')
files = glob.glob(os.path.join(root, '*', sid + '.jsonl'))
latest = None
def inspect(value):
    global latest
    if isinstance(value, str):
        for raw in re.findall(r'https://[^\s<>"\\]+', value):
            raw = raw.rstrip(').,;]}\'')
            u = urlparse(raw)
            host = (u.hostname or '').lower()
            valid = (host == 'claude.ai' and re.fullmatch(r'/(?:code/artifact|public/artifacts|artifacts?)/[A-Za-z0-9_-]+/?', u.path)) or host.endswith('.claude.site')
            if valid and not u.username and not u.password:
                latest = raw
    elif isinstance(value, list):
        for item in value: inspect(item)
    elif isinstance(value, dict):
        for key in sorted(value): inspect(value[key])
if files:
    f = max(files, key=os.path.getmtime)
    with open(f, 'rb') as stream:
        start = max(0, os.path.getsize(f) - 8000000)
        stream.seek(start)
        data = stream.read(8000000)
        if start: data = data.partition(b'\n')[2]
    for line in data.splitlines():
        try:
            obj = json.loads(line)
            if obj.get('type') == 'user':
                content = obj.get('message', {}).get('content', [])
                if isinstance(content, list):
                    for block in content:
                        if isinstance(block, dict) and block.get('type') == 'tool_result': inspect(block)
            else: inspect(obj)
        except (ValueError, AttributeError): pass
print(json.dumps({'found':bool(files), 'url':latest}))
"""#
}

struct ArtifactsPane: View {
    let session: AgentSession?
    let project: Project
    @State private var htmlFile: ArtifactHTMLFile?
    @State private var htmlSource = ""
    @State private var input = ""
    @State private var url: URL?
    @State private var error = ""
    @State private var webError = ""
    @State private var loading = false
    @State private var reload = 0
    @State private var request = UUID()
    @State private var previewCancellation: PreviewCancellation?
    @State private var recent: [String] = []
    @State private var selectedPath: String?
    @AppStorage("artifactSidebarVisible", store: UserDefaults(suiteName: WorkspaceStorage.domain)) private var sidebarVisible = true
    private let defaults = UserDefaults(suiteName: WorkspaceStorage.domain) ?? .standard
    var body: some View {
        HStack(spacing: 0) {
            if sidebarVisible {
                recentSidebar
                Rectangle().fill(DeskStyle.edge).frame(width: 1)
            }
            artifactContent
        }.background(DeskStyle.background)
            .task(id: project.id) { recent = ArtifactHistory.load(project: project, defaults: defaults) }
    }
    private var recentSidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recent artifacts").font(DeskTypography.controlLabel).foregroundStyle(DeskStyle.muted)
                .padding(.horizontal, 12).padding(.top, 14)
            if recent.isEmpty {
                Text("Opened artifacts appear here.").font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                    .padding(.horizontal, 12).padding(.top, 4)
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(recent, id: \.self) { path in
                            Button {
                                input = path
                                open()
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(ArtifactHistory.title(path)).font(DeskTypography.controlLabel).lineLimit(1)
                                    Text(path).font(DeskTypography.small).foregroundStyle(DeskStyle.muted)
                                        .lineLimit(1).truncationMode(.middle)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 9).padding(.vertical, 8)
                                    .background(selectedPath == path ? DeskStyle.controlTint.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: DeskRadius.control))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).help(path)
                                .contextMenu {
                                    Button("Remove from recents", role: .destructive) {
                                        recent = ArtifactHistory.remove(path, project: project, defaults: defaults)
                                    }
                                }
                        }
                    }.padding(.horizontal, 5)
                }
            }
            Spacer(minLength: 0)
        }.frame(width: 190).frame(maxHeight: .infinity, alignment: .top)
            .background(DeskStyle.sidebar)
    }
    private var artifactContent: some View {
        VStack(spacing: 0) {
            HStack {
                Button { sidebarVisible.toggle() } label: {
                    Image(systemName: "sidebar.left")
                }
                .buttonStyle(DeskButtonStyle(compact: true))
                .help(sidebarVisible ? "Hide recent artifacts" : "Show recent artifacts")
                .accessibilityLabel(sidebarVisible ? "Hide recent artifacts" : "Show recent artifacts")
                TextField("Link or HTML path", text: $input)
                    .help("Use an absolute path for HTML on the workspace host, or Choose file for HTML on this Mac.").textFieldStyle(DeskFieldStyle()).onSubmit { open() }
                Button("Open") { open() }.disabled(input.isEmpty)
                Button("Choose file…") { chooseHTML() }
                Button("From chat") { discover() }.disabled(session?.agent != "claude" || loading)
                if loading { ProgressView().controlSize(.small) }
            }.padding(12).background { DeskMetalSurface() }
            if let url {
                HStack {
                    Text(url.isFileURL ? (htmlFile == nil ? "HTML preview" : "Remote HTML preview") : "Claude artifact").font(.caption).foregroundStyle(DeskStyle.muted)
                    Spacer()
                    Button("Reload") { if htmlFile != nil { openHTML(htmlSource, force: true) } else { reload += 1 } }
                    Button("Open in browser") { NSWorkspace.shared.open(url) }
                }.padding(.horizontal, 12).padding(.vertical, 5)
            }
            if !error.isEmpty { DeskErrorBanner(message: error, title: "Could not open artifact", onDismiss: { error = "" }).padding(12) }
            if !webError.isEmpty { DeskErrorBanner(message: webError, title: "Preview could not load", onDismiss: { webError = "" }).padding(12) }
            if let url {
                HostedArtifactWebView(url: url, reload: reload, error: $webError, readAccessRoot: htmlFile?.root ?? (url.isFileURL && FileBrowserIO.containsPath(url.path, in: project.path) ? URL(fileURLWithPath: project.path) : nil))
            } else {
                VStack(spacing: 8) {
                    Text("Artifacts").font(DeskTypography.sectionTitle)
                }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.background(DeskStyle.background)
            .task { if let existing = session?.artifactURL { input = existing.absoluteString; url = existing } else if session?.agent == "claude" { discover() } }
            .onDisappear { previewCancellation?.cancel(); request = UUID(); loading = false }
    }
    private func remember(_ path: String) {
        selectedPath = path
        recent = ArtifactHistory.remember(path, project: project, defaults: defaults)
    }
    private func chooseHTML() {
        previewCancellation?.cancel()
        let panel = DeskOpenPanel()
        panel.allowedContentTypes = [.html]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let selected = panel.url else { return }
            request = UUID(); loading = false; htmlFile = nil
            input = selected.absoluteString; url = selected; error = ""; webError = ""
            remember(selected.absoluteString)
        }
    }
    private func openHTML(_ value: String, force: Bool = false) {
        previewCancellation?.cancel()
        let cancellation = PreviewCancellation()
        previewCancellation = cancellation
        let path: String
        if let file = URL(string: value), file.isFileURL { path = file.path }
        else if value.hasPrefix("/") { path = value }
        else { path = URL(fileURLWithPath: project.path).appendingPathComponent(value).standardizedFileURL.path }
        guard ["html", "htm"].contains(URL(fileURLWithPath: path).pathExtension.lowercased()) else {
            error = "Choose an .html or .htm file."; return
        }
        request = UUID(); let token = request
        loading = true; error = ""; webError = ""
        let project = project
        Task {
            let result = await Task.detached { () -> Result<ArtifactHTMLFile?, Error> in
                Result {
                    if !project.isRemote || value.hasPrefix("file:") {
                        guard FileManager.default.isReadableFile(atPath: path) else { throw ResearchError.message("HTML file could not be read.") }
                        return nil
                    }
                    var previewProject = project
                    let page = URL(fileURLWithPath: path).standardizedFileURL
                    if !FileBrowserIO.containsPath(page.path, in: project.path) {
                        guard value.hasPrefix("/") else {
                            throw ResearchError.message("Enter an absolute path to open an artifact outside the workspace.")
                        }
                        previewProject.path = page.deletingLastPathComponent().path
                    }
                    return try ArtifactHTML.snapshot(project: previewProject, path: page.path, force: force, cancellation: cancellation)
                }
            }.value
            guard request == token else { return }
            loading = false
            switch result {
            case .success(let file):
                htmlSource = value; htmlFile = file; url = file?.url ?? URL(fileURLWithPath: path); reload += 1
                let saved = project.isRemote && !value.hasPrefix("file:") ? path : URL(fileURLWithPath: path).absoluteString
                remember(saved)
            case .failure(let failure): error = failure.localizedDescription
            }
        }
    }
    private func open() {
        previewCancellation?.cancel()
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.lowercased().hasPrefix("https:") { openHTML(value); return }
        guard let parsed = ArtifactLink.parse(input) else { error = "Use a hosted artifact URL on claude.ai or claude.site."; return }
        request = UUID(); loading = false
        htmlFile = nil; url = parsed; session?.artifactURL = parsed; error = ""; webError = ""
        remember(parsed.absoluteString)
    }
    private func discover() {
        guard let session, session.agent == "claude" else { return }
        let project = session.project
        let id = session.claudeSessionID
        request = UUID(); let token = request
        loading = true; error = ""
        Task {
            let result = await Task.detached { () -> Result<URL?, Error> in
                Result { try ArtifactDiscovery.latest(project: project, sessionID: id) }
            }.value
            guard request == token else { return }
            loading = false
            switch result {
            case .success(let found):
                if let found { htmlFile = nil; url = found; input = found.absoluteString; session.artifactURL = found; webError = ""; remember(found.absoluteString) }
                else { error = "No hosted artifact link found in the most recent 8 MB of this chat. Use /artifacts in Claude to copy its link, then paste it above." }
            case .failure(let failure): error = failure.localizedDescription
            }
        }
    }
}
