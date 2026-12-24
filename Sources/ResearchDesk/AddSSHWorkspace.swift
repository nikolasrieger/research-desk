import SwiftUI

struct AddSSHWorkspacePane: View {
    @ObservedObject var model: DeskModel
    var body: some View {
        SSHConnectionSheet(title: "Add SSH workspace", hosts: model.sshHosts, selectedHost: $model.remoteHost, path: $model.remotePath,
            allows: { connection in !model.projects.contains { ProjectSSHConnection(host: $0.host, path: $0.path).id == connection.id } }) { connection in
                model.remoteHost = connection.host; model.remotePath = connection.path
                model.addRemote()
            }
    }
}

struct SSHConnectionSheet: View {
    let title: String
    let hosts: [String]
    @Binding var selectedHost: String
    @Binding var path: String
    var allows: (ProjectSSHConnection) -> Bool = { _ in true }
    let save: (ProjectSSHConnection) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var presentedSheet: SetupSheet?
    @State private var authenticatedHost: String?
    @FocusState private var pathFocused: Bool

    private enum SetupSheet: String, Identifiable {
        case folders, login
        var id: String { rawValue }
    }

    private var host: String { selectedHost.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var connection: ProjectSSHConnection { ProjectSSHConnection(host: host, path: path) }
    private var canAdd: Bool { connection.isValid && allows(connection) }

    var body: some View {
        VStack(spacing: 0) {
            DeskSettingsHeader(title: title, symbol: "network", dismiss: { dismiss() }) {
                EmptyView()
            }
            Divider().overlay(DeskStyle.edge)
            DeskSettingsContent(maximumHeight: 420) {
                VStack(alignment: .leading, spacing: 18) {
                    connectionField
                    folderField
                }.padding(24)
            }
            Divider().overlay(DeskStyle.edge)
            HStack(spacing: 10) {
                Button("SSH login…", systemImage: authenticatedHost == host ? "checkmark" : "key") { presentedSheet = .login }
                    .disabled(host.isEmpty)
                    .help(authenticatedHost == host ? "Signed in. Open SSH login." : "SSH login")
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Add", action: add)
                    .buttonStyle(DeskButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canAdd)
            }.padding(.horizontal, 24).padding(.vertical, 16)
        }
        .foregroundStyle(DeskStyle.accent)
        .buttonStyle(DeskButtonStyle())
        .tint(DeskStyle.controlTint)
        .deskSettingsSheet()
        .onAppear { if !host.isEmpty { pathFocused = true } }
        .onChange(of: selectedHost) { _, _ in authenticatedHost = nil }
        .sheet(item: $presentedSheet) { sheet in
            switch sheet {
            case .folders:
                ProjectFolderPicker(host: host, initialPath: path.isEmpty ? "~" : path) { folders in
                    if let folder = folders.first { path = folder.path }
                }
            case .login:
                SSHLoginPane(host: host) { authenticatedHost = host }
            }
        }
    }

    private var connectionField: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Host").font(DeskTypography.controlLabel)
            Menu {
                ForEach(hosts, id: \.self) { alias in
                    Button { selectedHost = alias } label: {
                        if alias == selectedHost { Label(alias, systemImage: "checkmark") }
                        else { Text(alias) }
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Text(host.isEmpty ? (hosts.isEmpty ? "No SSH hosts" : "Choose a host") : host)
                        .font(DeskTypography.code)
                        .foregroundStyle(host.isEmpty ? DeskStyle.muted : DeskStyle.accent)
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                        .foregroundStyle(DeskStyle.muted)
                }
                .padding(.horizontal, 11).frame(height: 36)
                .background(DeskStyle.surface, in: RoundedRectangle(cornerRadius: DeskRadius.control))
                .overlay { RoundedRectangle(cornerRadius: DeskRadius.control).strokeBorder(DeskStyle.edge, lineWidth: 0.5) }
                .contentShape(RoundedRectangle(cornerRadius: DeskRadius.control))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .frame(maxWidth: .infinity)
            .disabled(hosts.isEmpty)
            .accessibilityLabel("SSH host")
            .accessibilityValue(host.isEmpty ? "No host selected" : host)
        }
    }

    private var folderField: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Folder").font(DeskTypography.controlLabel)
            HStack(spacing: 10) {
                TextField("/path/to/project", text: $path)
                    .textFieldStyle(DeskFieldStyle())
                    .focused($pathFocused)
                    .accessibilityLabel("Absolute project folder on the SSH server")
                    .onSubmit(add)
                Button("Browse…") { presentedSheet = .folders }
                    .disabled(host.isEmpty)
            }
        }
    }
    private func add() {
        guard canAdd else { return }
        save(connection)
        dismiss()
    }

}
