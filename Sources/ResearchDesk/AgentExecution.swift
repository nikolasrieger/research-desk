import SwiftUI

struct AgentProjectLocations: Codable, Equatable {
    var remoteHost = ""
    var remotePath = ""

    init(project: Project) {
        if project.isRemote { remoteHost = project.host; remotePath = project.path }
    }

    func workingProject(for project: Project, remote: Bool) -> Project? {
        if project.isRemote && remote { return project }
        let path = (remote ? remotePath : (project.isRemote ? Self.localConversationDirectory(project).path : project.path)).trimmingCharacters(in: .whitespacesAndNewlines)
        let host = remoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/"), !remote || (!host.isEmpty && !host.hasPrefix("-") && !host.contains(where: { $0.isWhitespace || $0.isNewline })) else { return nil }
        var working = project
        working.path = path; working.host = remote ? host : ""
        return working
    }
    static func localConversationDirectory(_ project: Project) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(WorkspaceStorage.domain)
            .appendingPathComponent("LocalAgentSessions")
            .appendingPathComponent(project.id.uuidString)
    }
    static func remoteWorkspaceContext(execution: Project, workspace: Project) -> String {
        guard !execution.isRemote, workspace.isRemote else { return "" }
        return """
        <research-desk-remote-workspace>
        Your agent process runs on the user's MacBook. The project files remain on SSH host \(workspace.host) in \(workspace.path).
        The local current directory is only a conversation workspace, not a local project copy. Do not treat it as the project repository.
        For requested file inspection, commands, or edits, use SSH to that host and work in that remote folder. Do not clone, copy, or synchronize the project unless the user requests it. For conversation-only requests, no SSH connection is needed.
        </research-desk-remote-workspace>
        """
    }

}

struct NewAgentConversationPane: View {
    let project: Project
    let create: (String, AgentProjectLocations, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var locations: AgentProjectLocations
    @State private var remote: Bool
    @State private var agent: String
    @State private var error = ""
    private let hosts = SSHHosts.configured()

    init(project: Project, locations: AgentProjectLocations, agent: String, create: @escaping (String, AgentProjectLocations, Bool) -> Void) {
        self.project = project; self.create = create
        self._locations = State(initialValue: locations)
        self._remote = State(initialValue: project.isRemote)
        self._agent = State(initialValue: agent)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("New agent session").font(.title2.bold())
            Text(project.name).foregroundStyle(DeskStyle.muted)
            Picker("Agent", selection: $agent) {
                Text("Claude Code").tag("claude")
                Text("Codex").tag("codex")
                Text("Gemini CLI").tag("gemini")
            }
            Picker("Run on", selection: $remote) {
                Text("This MacBook").tag(false)
                Text("SSH server").tag(true)
            }.pickerStyle(.segmented)
            if remote && project.isRemote {
                Text("Project folder: \(project.host):\(project.path)").font(.caption).foregroundStyle(DeskStyle.muted)
            } else if remote {
                HStack {
                    TextField("SSH host alias", text: $locations.remoteHost)
                    if !hosts.isEmpty {
                        Menu("Hosts") { ForEach(hosts, id: \.self) { host in Button(host) { locations.remoteHost = host } } }
                    }
                }
                TextField("Absolute folder path on the server", text: $locations.remotePath)
            } else {
                Text(project.isRemote ? "Project files stay on \(project.host):\(project.path). This agent runs on your MacBook and accesses the project over SSH when needed." : "Project folder: \(project.path)")
                    .font(.caption).foregroundStyle(DeskStyle.muted)
            }
            Text("Each session keeps its selected machine. Project files are not copied or synchronized.")
                .font(.caption).foregroundStyle(DeskStyle.muted)
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Create session") {
                    if project.isRemote && !remote {
                        do { try FileManager.default.createDirectory(at: AgentProjectLocations.localConversationDirectory(project), withIntermediateDirectories: true) }
                        catch { self.error = error.localizedDescription; return }
                    }
                    create(agent, locations, remote); dismiss()
                }
                    .buttonStyle(DeskButtonStyle(prominent: true))
                    .disabled(locations.workingProject(for: project, remote: remote) == nil)
            }
        }.padding(24).frame(width: 520).background(DeskStyle.background)
    }
}
