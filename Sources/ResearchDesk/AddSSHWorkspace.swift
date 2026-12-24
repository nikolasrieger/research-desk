import SwiftUI

struct AddSSHWorkspacePane: View {
    @ObservedObject var model: DeskModel
    @Environment(\.dismiss) private var dismiss
    @State private var presentedSheet: SetupSheet?
    @State private var authenticatedHost: String?
    @FocusState private var pathFocused: Bool

    private enum SetupSheet: String, Identifiable {
        case folders, login
        var id: String { rawValue }
    }

    private var host: String { model.remoteHost.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canAdd: Bool { !host.isEmpty && model.remotePath.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") }

    var body: some View {
        VStack(spacing: 0) {
            DeskSettingsHeader(title: "Add SSH workspace", subtitle: "Connect a project on your server", symbol: "network", dismiss: { dismiss() }) {
                EmptyView()
            }
            Divider().overlay(DeskStyle.edge)
            DeskSettingsContent(maximumHeight: 420) {
                VStack(alignment: .leading, spacing: 24) {
                    connectionField
                    folderField
                    Divider().overlay(DeskStyle.edge)
                    authenticationRow
                }.padding(24)
            }
            Divider().overlay(DeskStyle.edge)
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Add workspace") { model.addRemote() }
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
        .onChange(of: model.remoteHost) { _, _ in authenticatedHost = nil }
        .sheet(item: $presentedSheet) { sheet in
            switch sheet {
            case .folders:
                ProjectFolderPicker(host: host, initialPath: model.remotePath.isEmpty ? "~" : model.remotePath) { folders in
                    if let folder = folders.first { model.remotePath = folder.path }
                }
            case .login:
                SSHLoginPane(host: host) { authenticatedHost = host }
            }
        }
    }

    private var connectionField: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("SSH host").font(DeskTypography.controlLabel)
            Menu {
                ForEach(model.sshHosts, id: \.self) { alias in
                    Button { model.remoteHost = alias } label: {
                        if alias == model.remoteHost { Label(alias, systemImage: "checkmark") }
                        else { Text(alias) }
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Text(host.isEmpty ? "Choose a host" : host)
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
            .disabled(model.sshHosts.isEmpty)
            .accessibilityLabel("SSH host")
            .accessibilityValue(host.isEmpty ? "No host selected" : host)
            Text(model.sshHosts.isEmpty ? "No hosts found. Add a Host entry to ~/.ssh/config, then reopen this sheet." : "From your SSH configuration.")
                .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
        }
    }

    private var folderField: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Project folder").font(DeskTypography.controlLabel)
            HStack(spacing: 10) {
                TextField("/home/you/project", text: $model.remotePath)
                    .textFieldStyle(DeskFieldStyle())
                    .focused($pathFocused)
                    .accessibilityLabel("Absolute project folder on the SSH server")
                    .onSubmit { if canAdd { model.addRemote() } }
                Button("Browse…", systemImage: "folder") { presentedSheet = .folders }
                    .disabled(host.isEmpty)
            }
            Text("An absolute path on the server. Your files stay there.")
                .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
        }
    }

    private var authenticationRow: some View {
        HStack(spacing: 12) {
            Image(systemName: authenticatedHost == host ? "checkmark" : "key")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(DeskStyle.muted).frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                Text(authenticatedHost == host ? "Signed in to \(host)" : "Password or verification code?")
                    .font(DeskTypography.controlLabel)
                Text(authenticatedHost == host ? "This connection is ready to use." : "Sign in before browsing if your server asks.")
                    .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
            }
            Spacer(minLength: 10)
            Button(authenticatedHost == host ? "Sign in again…" : "SSH login…") { presentedSheet = .login }
                .disabled(host.isEmpty)
        }
    }
}
