import SwiftUI

struct ProjectSettingsPane: View {
    let project: Project
    @ObservedObject private var store = BriefAgentStore.shared
    @State private var presentedSheet: SettingsSheet?

    private enum SettingsSheet: Identifiable {
        case add(ProjectSSHConnectionDraft)
        case login(ProjectSSHConnection)
        var id: String {
            switch self {
            case .add(let draft): return "add:" + draft.id.uuidString
            case .login(let connection): return "login:" + connection.id
            }
        }
    }
    private var connections: [ProjectSSHConnection] { store.sshConnections(for: project) }
    private func isPrimary(_ connection: ProjectSSHConnection) -> Bool {
        project.isRemote && connection.id == ProjectSSHConnection(host: project.host, path: project.path).id
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Text("SSH connections").font(DeskTypography.sectionTitle)
                    Spacer()
                    Button("Add connection", systemImage: "plus") {
                        presentedSheet = .add(ProjectSSHConnectionDraft(hosts: SSHHosts.configured()))
                    }.buttonStyle(DeskButtonStyle())
                }
                VStack(spacing: 0) {
                    ForEach(connections) { connection in
                        HStack(spacing: 14) {
                            Image(systemName: "network").foregroundStyle(DeskStyle.muted).frame(width: 20)
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 8) {
                                    Text(connection.host).font(DeskTypography.controlLabel)
                                    if isPrimary(connection) { Text("Primary").font(DeskTypography.small).foregroundStyle(DeskStyle.muted) }
                                }
                                Text(connection.path).font(DeskTypography.codeSmall).foregroundStyle(DeskStyle.muted)
                                    .textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                            }
                            Spacer(minLength: 10)
                            Button { presentedSheet = .login(connection) } label: { Image(systemName: "key") }
                                .buttonStyle(DeskButtonStyle(compact: true)).help("SSH login").accessibilityLabel("SSH login to " + connection.host)
                            if !isPrimary(connection) {
                                Button { store.removeSSHConnection(connection, for: project) } label: { Image(systemName: "xmark") }
                                    .buttonStyle(DeskButtonStyle(compact: true)).help("Remove connection").accessibilityLabel("Remove connection to " + connection.host)
                            }
                        }.padding(.vertical, 16)
                        if connection.id != connections.last?.id { Divider().overlay(DeskStyle.edge) }
                    }
                    if connections.isEmpty {
                        Text("No SSH connections").font(DeskTypography.control).foregroundStyle(DeskStyle.muted)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 16)
                    }
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .sheet(item: $presentedSheet) { sheet in
            switch sheet {
            case .add(let draft):
                ProjectSSHConnectionDraftSheet(project: project, draft: draft)
            case .login(let connection):
                SSHLoginPane(host: connection.host) { }
            }
        }
    }
}

/// The presentation carries the host snapshot and owns the editable values together.
@MainActor final class ProjectSSHConnectionDraft: ObservableObject, Identifiable {
    let id = UUID()
    let hosts: [String]
    @Published var selectedHost: String
    @Published var path = ""

    init(hosts: [String]) {
        self.hosts = hosts
        self.selectedHost = hosts.first ?? ""
    }
}

struct ProjectSSHConnectionDraftSheet: View {
    let project: Project
    @ObservedObject var draft: ProjectSSHConnectionDraft
    @ObservedObject private var store = BriefAgentStore.shared

    var body: some View {
        SSHConnectionSheet(title: "Add SSH connection", hosts: draft.hosts, selectedHost: $draft.selectedHost, path: $draft.path,
            allows: { connection in !store.sshConnections(for: project).contains { $0.id == connection.id } }) { connection in
                store.addSSHConnection(connection, for: project)
            }
    }
}
