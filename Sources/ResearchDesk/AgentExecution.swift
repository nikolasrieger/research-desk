import SwiftUI

struct AgentProjectLocations: Codable, Equatable {
    var remoteHost = ""
    var remotePath = ""
    var additionalConnections: [ProjectSSHConnection]? = nil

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
    let connections: [ProjectSSHConnection]
    let create: (String, Project, Project) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var remote: Bool
    @State private var agent: String
    @State private var connectionID: String
    @State private var error = ""

    init(project: Project, connections: [ProjectSSHConnection], agent: String, create: @escaping (String, Project, Project) -> Void) {
        self.project = project; self.connections = connections; self.create = create
        self._remote = State(initialValue: project.isRemote)
        self._agent = State(initialValue: agent)
        self._connectionID = State(initialValue: project.isRemote ? connections.first?.id ?? "" : "")
    }
    private var connection: ProjectSSHConnection? { connections.first { $0.id == connectionID } }
    private var targets: (execution: Project, workspace: Project)? {
        AgentProjectLocations.sessionProjects(for: project, remote: remote, connection: connection)
    }
    var body: some View {
        VStack(spacing: 0) {
            DeskSettingsHeader(title: "New session", symbol: "text.bubble", dismiss: { dismiss() }) { EmptyView() }
            Divider().overlay(DeskStyle.edge)
            VStack(alignment: .leading, spacing: 20) {
                Picker("Agent", selection: $agent) {
                    Text("Claude Code").tag("claude")
                    Text("Codex").tag("codex")
                    Text("Gemini CLI").tag("gemini")
                }
                DeskSegmented(selection: $remote, options: [
                    .init(value: false, title: "This MacBook"), .init(value: true, title: "SSH server")
                ])
                if !connections.isEmpty {
                    Picker("Connection", selection: $connectionID) {
                        if !project.isRemote && !remote { Text("Local folder").tag("") }
                        ForEach(connections) { connection in
                            Text(connection.host + " · " + connection.path).tag(connection.id)
                        }
                    }
                } else if remote {
                    Text("No SSH connections").font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                }
                if !error.isEmpty { DeskErrorBanner(message: error, title: "Could not create session") }
            }.padding(24)
            Divider().overlay(DeskStyle.edge)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Create") {
                    guard let targets else { return }
                    if !targets.execution.isRemote && targets.workspace.isRemote {
                        do { try FileManager.default.createDirectory(at: URL(fileURLWithPath: targets.execution.path), withIntermediateDirectories: true) }
                        catch { self.error = error.localizedDescription; return }
                    }
                    create(agent, targets.execution, targets.workspace); dismiss()
                }.buttonStyle(DeskButtonStyle(prominent: true)).keyboardShortcut(.defaultAction).disabled(targets == nil)
            }.padding(.horizontal, 24).padding(.vertical, 16)
        }
        .buttonStyle(DeskButtonStyle()).tint(DeskStyle.controlTint).deskSettingsSheet()
        .onChange(of: remote) { _, value in
            if value && connection == nil { connectionID = connections.first?.id ?? "" }
        }
    }
}
