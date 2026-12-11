import SwiftUI

/// Authenticate in a real terminal; the resulting SSH master is reused by
/// the app's non-interactive file, agent, and status commands.
struct SSHLoginPane: View {
    let host: String
    let onConnected: () -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session: AgentSession
    @State private var checking = false
    @State private var connected = false
    @State private var error = ""

    init(host: String, onConnected: @escaping () -> Void) {
        self.host = host
        self.onConnected = onConnected
        _session = StateObject(wrappedValue: AgentSession(project: Project(name: host, path: "/", host: host), agent: "ssh-login", executable: nil))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("SSH login").font(DeskTypography.detailTitle)
            Text("Connect to \(host). Enter your password or verification code in the terminal when prompted.")
                .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
            if validHost {
                EmbeddedTerminal(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: DeskRadius.control))
                    .overlay(RoundedRectangle(cornerRadius: DeskRadius.control).strokeBorder(DeskStyle.edge))
            } else {
                DeskErrorBanner(message: "Choose a valid SSH host from your configuration.", title: "Invalid host")
                Spacer()
            }
            if checking { Label("Checking connection…", systemImage: "network").font(DeskTypography.caption) }
            if connected { Label("Connected. Research Desk can reuse this login.", systemImage: "checkmark.circle").font(DeskTypography.caption) }
            if !error.isEmpty { DeskErrorBanner(message: error, title: "SSH login failed") }
            HStack {
                Spacer()
                Button(connected ? "Done" : "Close") { dismiss() }
                    .buttonStyle(DeskButtonStyle(prominent: connected))
            }
        }
        .padding(24).frame(width: 680, height: 460).background(DeskStyle.background)
        .onChange(of: session.ended) { _, ended in
            guard ended else { return }
            guard session.exitCode == 0 else {
                error = "The SSH connection ended before login completed. Check the terminal output and try again."
                return
            }
            checking = true
            Task {
                let result = await Task.detached { Command.ssh(host, "true") }.value
                checking = false
                if result.2 == 0 { connected = true; onConnected() }
                else { error = result.1.isEmpty ? "The login could not be reused for background commands." : result.1 }
            }
        }
        .onDisappear { if !session.ended { session.stop() } }
    }

    private var validHost: Bool {
        !host.hasPrefix("-") && host.range(of: #"^[a-zA-Z0-9._@-]+$"#, options: .regularExpression) != nil
    }
}
