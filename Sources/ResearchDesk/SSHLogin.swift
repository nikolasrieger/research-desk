import SwiftUI

/// Answer OpenSSH askpass challenges directly and reuse the authenticated master.
struct SSHLoginPane: View {
    let host: String
    let onConnected: () -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = SSHAuthentication()
    @State private var checking = false
    @State private var connected = false
    @State private var error = ""
    @State private var response = ""
    @State private var revealResponse = false
    @FocusState private var responseFocused: Bool

    init(host: String, onConnected: @escaping () -> Void) {
        self.host = host
        self.onConnected = onConnected
    }

    var body: some View {
        VStack(spacing: 0) {
            DeskSettingsHeader(title: "SSH login", subtitle: host, symbol: "key", dismiss: { dismiss() }) {
                if checking { ProgressView().controlSize(.small) }
                if connected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(DeskStyle.highlight).accessibilityLabel("Connected")
                }
            }
            Divider().overlay(DeskStyle.edge)
            VStack(alignment: .leading, spacing: 14) {
                if validHost {
                    if !session.ended {
                        if session.waiting {
                            Text(session.prompt.trimmingCharacters(in: .whitespacesAndNewlines))
                                .font(DeskTypography.control).foregroundStyle(DeskStyle.muted)
                                .textSelection(.enabled)
                        } else {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Connecting…").font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                            }
                        }
                        responseInput
                    }
                    if connected {
                        Text("Connected").font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                    }
                } else {
                    DeskErrorBanner(message: "Choose a valid SSH host from your configuration.", title: "Invalid host")
                }
                if !error.isEmpty { DeskErrorBanner(message: error, title: "SSH login failed") }
            }.padding(24)
        }
        .deskSettingsSheet()
        .onAppear { if validHost { session.start(host: host) } }
        .onChange(of: session.waiting) { _, waiting in
            if waiting { responseFocused = true }
        }
        .onChange(of: session.ended) { _, ended in
            guard ended else { return }
            response = ""; revealResponse = false
            guard session.exitCode == 0 else {
                error = session.output.trimmingCharacters(in: .whitespacesAndNewlines)
                if error.isEmpty { error = "SSH login did not complete. Close and try again." }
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
        .onDisappear {
            response = ""; revealResponse = false
            session.stop()
        }
    }

    private var responseInput: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Group {
                    if revealResponse { TextField("Password or code", text: $response) }
                    else { SecureField("Password or code", text: $response) }
                }
                .textFieldStyle(.plain)
                .font(DeskTypography.control)
                .focused($responseFocused)
                .onSubmit(sendResponse)
                .accessibilityLabel("SSH authentication response")
                Button {
                    revealResponse.toggle()
                    responseFocused = true
                } label: { Image(systemName: revealResponse ? "eye.slash" : "eye") }
                    .buttonStyle(.plain).foregroundStyle(DeskStyle.muted)
                    .help(revealResponse ? "Hide response" : "Reveal response")
                    .accessibilityLabel(revealResponse ? "Hide response" : "Reveal response")
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(DeskStyle.background.opacity(0.65), in: RoundedRectangle(cornerRadius: DeskRadius.control))
            .overlay(RoundedRectangle(cornerRadius: DeskRadius.control)
                .strokeBorder(responseFocused ? DeskStyle.controlTint.opacity(0.5) : DeskStyle.edge, lineWidth: 0.5))
            Button("Send", action: sendResponse)
                .buttonStyle(DeskButtonStyle(prominent: true))
                .disabled(!canSendResponse)
                .help(session.waiting ? "Send response to SSH (Return)" : "Waiting for SSH")
        }
    }

    private var canSendResponse: Bool {
        session.waiting && !session.ended && !response.isEmpty && !response.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }

    private func sendResponse() {
        guard canSendResponse, session.send(response) else { return }
        response = ""
        revealResponse = false
        responseFocused = true
    }

    private var validHost: Bool {
        !host.hasPrefix("-") && host.range(of: #"^[a-zA-Z0-9._@-]+$"#, options: .regularExpression) != nil
    }
}
