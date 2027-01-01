import SwiftUI
import AppKit
import Darwin
import SwiftTerm

enum DeskStyle {
    static func adaptive(_ dark: NSColor, _ light: NSColor) -> SwiftUI.Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
    static let background = adaptive(NSColor(white: 0.145, alpha: 1), NSColor(white: 0.91, alpha: 1))
    static let sidebar = adaptive(NSColor(white: 0.125, alpha: 1), NSColor(white: 0.84, alpha: 1))
    static let surface = adaptive(NSColor(white: 0.155, alpha: 1), NSColor(white: 0.93, alpha: 1))
    static let raised = adaptive(NSColor(white: 0.19, alpha: 1), NSColor(white: 0.80, alpha: 1))
    static let edge = adaptive(.white.withAlphaComponent(0.10), .black.withAlphaComponent(0.14))
    static let muted = adaptive(NSColor(white: 0.58, alpha: 1), NSColor(white: 0.40, alpha: 1))
    static let accent = adaptive(NSColor(white: 0.80, alpha: 1), NSColor(white: 0.22, alpha: 1))
    static let controlText = adaptive(NSColor(white: 0.90, alpha: 1), NSColor(white: 0.15, alpha: 1))
    static let controlTint = adaptive(NSColor(white: 0.72, alpha: 1), NSColor(white: 0.32, alpha: 1))
    static let highlight = Color(red: 0.18, green: 0.48, blue: 0.73)
    static let running = Color(red: 0.48, green: 0.67, blue: 0.48)
    static let terminalBackground = NSColor(white: 0.145, alpha: 1)

}

struct DeskVibrancy: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Keep the standard window controls without displaying a document title.
private struct DeskWindowChrome: NSViewRepresentable {
    final class ChromeView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleConfiguration()
        }
        func scheduleConfiguration() {
            DispatchQueue.main.async { [weak self] in self?.configureWindow() }
        }
        private func configureWindow() {
            guard let window else { return }
            window.toolbar?.isVisible = false
            window.toolbar = nil
            window.titleVisibility = .hidden
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(button)?.isHidden = false
            }
        }
    }
    func makeNSView(context: Context) -> ChromeView { ChromeView() }
    func updateNSView(_ view: ChromeView, context: Context) { view.scheduleConfiguration() }
}

/// Quiet charcoal chrome shared by workspace headers and the sidebar.
struct DeskMetalSurface: View {
    var body: some View {
        DeskStyle.sidebar.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct DeskMetalPlate: View {
    var radius: CGFloat = 10
    var pressed = false
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(pressed ? Color.primary.opacity(0.09) : DeskStyle.raised)
            .overlay { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(DeskStyle.edge, lineWidth: 1) }
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct DeskSpatialMark: View {
    var body: some View {
        DeskMark(size: 44)
            .frame(width: 96, height: 96)
            .background(DeskStyle.raised, in: RoundedRectangle(cornerRadius: DeskRadius.sheet))
            .overlay { RoundedRectangle(cornerRadius: DeskRadius.sheet).strokeBorder(DeskStyle.edge, lineWidth: 1) }
            .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
            .frame(width: 240, height: 140)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct DeskEyebrow: View {
    let title: String
    var body: some View {
        Text(title)
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .tracking(0.2).foregroundStyle(DeskStyle.muted)
    }
}

/// Graphite controls: hierarchy comes from a subtle fill and light text.
struct DeskButtonStyle: ButtonStyle {
    var prominent = false
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        Control(configuration: configuration, prominent: prominent, compact: compact)
    }

    private struct Control: View {
        let configuration: ButtonStyle.Configuration
        let prominent: Bool
        let compact: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovered = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        private var activeHover: Bool { hovered && isEnabled }

        var body: some View {
            configuration.label
                .font(DeskTypography.controlLabel)
                .foregroundStyle(prominent ? DeskStyle.controlText : DeskStyle.accent.opacity(activeHover ? 1 : 0.84))
                .padding(.horizontal, compact ? 7 : 11)
                .frame(minHeight: compact ? 26 : 31)
                .background {
                    RoundedRectangle(cornerRadius: DeskRadius.control, style: .continuous)
                        .fill(Color.primary.opacity(prominent ? (configuration.isPressed ? 0.13 : activeHover ? 0.105 : 0.075) : (configuration.isPressed ? 0.07 : activeHover ? 0.035 : 0)))
                        .overlay {
                            RoundedRectangle(cornerRadius: DeskRadius.control, style: .continuous)
                                .strokeBorder(Color.primary.opacity(prominent ? (activeHover ? 0.21 : 0.15) : (activeHover ? 0.14 : 0.075)), lineWidth: 0.5)
                        }
                }
                .contentShape(RoundedRectangle(cornerRadius: DeskRadius.control))
                .opacity(isEnabled ? 1 : 0.38)
                .onHover { hovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

/// Soft inset workspace rows, matching the macOS browser sidebar idiom.
struct DeskSidebarRowStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, selected: selected)
    }
    private struct Row: View {
        let configuration: ButtonStyle.Configuration
        let selected: Bool
        @State private var hovered = false
        var body: some View {
            configuration.label
                .foregroundStyle(DeskStyle.accent)
                .background {
                    RoundedRectangle(cornerRadius: DeskRadius.control, style: .continuous)
                        .fill(selected ? Color.primary.opacity(0.115) : Color.primary.opacity(configuration.isPressed ? 0.09 : hovered ? 0.045 : 0))
                }
                .onHover { hovered = $0 }
                .animation(.easeOut(duration: 0.12), value: hovered)
        }
    }
}

/// A row gesture leaves native List drag tracking free to handle click-and-hold.
private struct DeskProjectRowStyle: ViewModifier {
    let selected: Bool
    let project: Project
    @ObservedObject private var store = BriefAgentStore.shared
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.foregroundStyle(selected ? DeskStyle.controlText : DeskStyle.accent)
            .background {
                RoundedRectangle(cornerRadius: DeskRadius.control, style: .continuous)
                    .fill(Color.primary.opacity(selected ? 0.075 : hovered ? 0.045 : store.hasFreshReply(for: project) ? 0.035 : 0))
                    .overlay {
                        RoundedRectangle(cornerRadius: DeskRadius.control, style: .continuous)
                            .strokeBorder(Color.primary.opacity(selected ? 0.095 : hovered ? 0.045 : 0), lineWidth: 0.5)
                    }
            }
            .overlay(alignment: .leading) {
                if selected { Capsule().fill(DeskStyle.controlTint.opacity(0.9)).frame(width: 2, height: 17).padding(.leading, 1) }
            }
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
    }
}

/// A quiet, shared tab strip for project and paper workspaces.
struct DeskTab: View {
    let title: String
    var symbol: String? = nil
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(title).font(DeskTypography.control)
            }
            .foregroundStyle(selected ? DeskStyle.accent : DeskStyle.muted)
            .padding(.horizontal, 14).frame(height: 35)
            .background(selected ? DeskStyle.background : hovered ? DeskStyle.raised.opacity(0.6) : .clear,
                        in: UnevenRoundedRectangle(topLeadingRadius: 7, topTrailingRadius: 7))
            .overlay(alignment: .top) {
                if selected { Capsule().fill(DeskStyle.controlTint).frame(height: 2).padding(.horizontal, 7) }
            }
            .overlay(alignment: .trailing) { Rectangle().fill(DeskStyle.edge).frame(width: 0.5).padding(.vertical, 10) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// Shared field and menu geometry keeps the workspace chrome consistent.
struct DeskFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration.textFieldStyle(.plain)
            .font(DeskTypography.control)
            .padding(.horizontal, 10).frame(height: 32)
            .background(DeskStyle.background.opacity(0.65), in: RoundedRectangle(cornerRadius: DeskRadius.control))
            .overlay { RoundedRectangle(cornerRadius: DeskRadius.control).strokeBorder(DeskStyle.edge, lineWidth: 0.5) }
    }
}

struct DeskMenuLabel: View {
    let title: String
    var symbol: String? = nil
    var body: some View {
        HStack(spacing: 7) {
            if let symbol { Image(systemName: symbol).font(DeskTypography.caption) }
            Text(title).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(DeskStyle.muted)
        }
        .font(DeskTypography.control).foregroundStyle(DeskStyle.accent)
        .padding(.horizontal, 10).frame(height: 30)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: DeskRadius.control))
        .overlay { RoundedRectangle(cornerRadius: DeskRadius.control).strokeBorder(DeskStyle.edge, lineWidth: 0.5) }
        .contentShape(RoundedRectangle(cornerRadius: DeskRadius.control))
    }
}

struct DeskChoiceMenu: View {
    let title: String
    var symbol: String? = nil
    let choices: [String]
    var selection: String? = nil
    let choose: (String) -> Void
    @State private var presented = false
    var body: some View {
        Button { presented.toggle() } label: { DeskMenuLabel(title: title, symbol: symbol) }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(presented ? "Expanded" : "Collapsed")
            .popover(isPresented: $presented, arrowEdge: .bottom) {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(choices, id: \.self) { choice in
                            Button {
                                choose(choice)
                                presented = false
                            } label: {
                                HStack(spacing: 8) {
                                    Text(choice)
                                    Spacer(minLength: 16)
                                    if selection == choice { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)) }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(DeskButtonStyle(prominent: selection == choice))
                        }
                    }.padding(6)
                }.frame(width: 210, height: min(CGFloat(choices.count) * 32 + 12, 280))
                    .background(DeskStyle.surface)
                    .deskAppearance()
            }
    }
}

private struct DeskSidebarHiddenKey: EnvironmentKey {
    static let defaultValue = false
}
private struct DeskSidebarActionKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> Void = {}
}
extension EnvironmentValues {
    var deskSidebarHidden: Bool {
        get { self[DeskSidebarHiddenKey.self] }
        set { self[DeskSidebarHiddenKey.self] = newValue }
    }
    var deskToggleSidebar: @MainActor () -> Void {
        get { self[DeskSidebarActionKey.self] }
        set { self[DeskSidebarActionKey.self] = newValue }
    }
}
struct DeskSidebarToggle: View {
    @Environment(\.deskToggleSidebar) private var toggle
    var body: some View {
        Button(action: toggle) { Image(systemName: "sidebar.left") }
            .buttonStyle(DeskButtonStyle(compact: true))
            .help("Toggle sidebar (Control-Command-S)")
            .accessibilityLabel("Toggle sidebar")
    }
}

struct DeskMark: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.23)
                .stroke(DeskStyle.accent, lineWidth: min(2.2, size * 0.055))
            VStack(alignment: .leading, spacing: size * 0.12) {
                Capsule().frame(width: size * 0.38, height: min(3, size * 0.065))
                Capsule().frame(width: size * 0.25, height: min(3, size * 0.065))
            }
            .foregroundStyle(DeskStyle.accent)
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Research Desk")
    }
}

enum AgentLocator {
    static func executable(_ name: String) -> String? {
        let name = name == "gemini" ? "agy" : name
        let home = FileManager.default.homeDirectoryForCurrentUser
        let search = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + [home.appendingPathComponent(".local/bin").path, home.appendingPathComponent(".claude/local").path,
               "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        for directory in search {
            let path = URL(fileURLWithPath: directory).appendingPathComponent(name).path
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        if name == "codex" {
            for extensions in [home.appendingPathComponent(".vscode/extensions"), home.appendingPathComponent(".vscode-insiders/extensions")] {
                let entries = (try? FileManager.default.contentsOfDirectory(at: extensions, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                let candidates = entries.filter { $0.lastPathComponent.hasPrefix("openai.chatgpt-") }
                    .sorted { left, right in
                        let leftDate = (try? left.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                        let rightDate = (try? right.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                        return leftDate > rightDate
                    }
                for candidate in candidates {
                    let path = candidate.appendingPathComponent("bin/macos-aarch64/codex").path
                    if FileManager.default.isExecutableFile(atPath: path) { return path }
                }
            }
        }
        return nil
    }
}

@MainActor final class AgentSession: NSObject, ObservableObject, @preconcurrency LocalProcessTerminalViewDelegate {
    let project: Project
    let agent: String
    let resumeID: String?
    var resumeLatest = false
    var initialPrompt: String?
    let claudeSessionID: String
    var artifactURL: URL?
    let resumeWorkspace: String?
    let executable: String?
    let terminal = LocalProcessTerminalView(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
    @Published var started = false
    @Published var exitCode: Int32?
    @Published var ended = false

    init(project: Project, agent: String, executable: String?, resumeID: String? = nil, resumeWorkspace: String? = nil) {
        self.project = project
        self.agent = agent
        self.claudeSessionID = resumeID ?? UUID().uuidString.lowercased()
        self.resumeID = resumeID
        self.resumeWorkspace = resumeWorkspace
        self.executable = executable
        super.init()
        terminal.processDelegate = self
        if agent == "claude" {
            terminal.getTerminal().changeHistorySize(20_000)
            terminal.alternateScreenScrollsByPage = true
        }
        terminal.nativeForegroundColor = NSColor(white: 0.80, alpha: 1)
        terminal.nativeBackgroundColor = DeskStyle.terminalBackground
        terminal.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    }

    func start() {
        guard !started else { return }
        started = true
        var environment = Terminal.getEnvironmentVariables(termName: "xterm-256color")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = [executable.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path },
                     ProcessInfo.processInfo.environment["PATH"],
                     home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
            .compactMap { $0 }.joined(separator: ":")
        environment.append("PATH=" + paths)
        environment.append("SHELL=/bin/zsh")
        var agentArguments = resumeLatest && agent == "codex" ? ["resume", "--last"] : resumeID.map { agent == "codex" ? ["resume", $0] : ["--resume", $0] } ?? (agent == "claude" ? ["--session-id", claudeSessionID] : [])
        if resumeLatest && agent == "gemini" { agentArguments = ["--continue"] }
        if agent == "claude" && !project.isRemote { agentArguments.insert(contentsOf: ["--permission-mode", "auto"], at: 0) }
        if let initialPrompt { agentArguments.append(initialPrompt) }
        let workingDirectory = resumeWorkspace.flatMap { $0.hasPrefix("/") ? $0 : nil } ?? project.path
        if agent == "ssh-login" {
            terminal.startProcess(executable: "/usr/bin/ssh", args: Command.sshLoginArguments(host: project.host), environment: environment)
        } else if agent == "terminal" {
            if project.isRemote {
                let remoteCommand = "cd " + Command.shellQuote(project.path) + " && exec \"${SHELL:-/bin/bash}\" -l"
                terminal.startProcess(executable: "/usr/bin/ssh", args: Command.interactiveSSHArguments(host: project.host, command: remoteCommand), environment: environment)
            } else {
                terminal.startProcess(executable: "/bin/zsh", args: ["-l"], environment: environment, currentDirectory: project.path)
            }
        } else if project.isRemote {
            let agentCommand = ([agent == "gemini" ? "agy" : agent] + agentArguments).map(Command.shellQuote).joined(separator: " ")
            let remoteCommand = "cd " + Command.shellQuote(workingDirectory) + " && exec \"${SHELL:-/bin/bash}\" -lic " + Command.shellQuote(agentCommand)
            terminal.startProcess(executable: "/usr/bin/ssh", args: Command.interactiveSSHArguments(host: project.host, command: remoteCommand), environment: environment)
        } else if let executable {
            let bundledCodex = agent == "codex" && executable.contains("/.vscode") && executable.contains("/extensions/openai.chatgpt-")
            terminal.startProcess(executable: executable, args: (bundledCodex ? ["--no-daemon"] : []) + agentArguments, environment: environment, currentDirectory: workingDirectory)
        }
    }

    /// Replace an exited transport, retaining the saved agent conversation.
    func reloadedSession() -> AgentSession? {
        guard ended else { return nil }
        let id = agent == "claude" ? claudeSessionID : resumeID
        let replacement = AgentSession(project: project, agent: agent, executable: executable,
                                       resumeID: id, resumeWorkspace: resumeWorkspace)
        replacement.resumeLatest = (agent == "codex" || agent == "gemini") && id == nil
        replacement.artifactURL = artifactURL
        return replacement
    }

    /// Reap a stale SSH transport before creating a replacement terminal.
    func reconnect() async -> AgentSession? {
        if !ended {
            stop()
            for _ in 0..<30 {
                if ended { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            if !ended {
                let pid = terminal.process?.shellPid ?? 0
                if pid > 0 { Darwin.kill(pid, SIGKILL) }
                for _ in 0..<20 {
                    if ended { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
        return reloadedSession()
    }

    func stop() {
        guard started, !ended else { return }
        let pid = terminal.process?.shellPid ?? 0
        if pid > 0 { Darwin.kill(pid, SIGTERM) }
        terminal.terminate()
    }
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async {
            self.exitCode = exitCode.map { $0 > 255 ? ($0 >> 8) & 0xff : $0 }
            self.ended = true
        }
    }
}

struct EmbeddedTerminal: NSViewRepresentable {
    @ObservedObject var session: AgentSession
    @AppStorage("paperAppearance", store: UserDefaults(suiteName: WorkspaceStorage.domain)) private var paper = false
    func makeCoordinator() -> PaperTerminalPalette { PaperTerminalPalette() }
    func makeNSView(context: Context) -> LocalProcessTerminalView {
        session.terminal.presentationSuspended = false
        DispatchQueue.main.async { session.start() }
        return session.terminal
    }
    func updateNSView(_ nsView: LocalProcessTerminalView, context: Context) {
        context.coordinator.apply(to: nsView, paper: paper)
    }
    static func dismantleNSView(_ nsView: LocalProcessTerminalView, coordinator: PaperTerminalPalette) {
        coordinator.apply(to: nsView, paper: false)
        nsView.presentationSuspended = true
    }
}

enum SSHHosts {
    static func configured() -> [String] {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        var seenFiles = Set<String>()
        var hosts = Set<String>()
        func read(_ file: URL) {
            let path = file.standardizedFileURL.path
            guard seenFiles.insert(path).inserted,
                  let contents = try? String(contentsOf: file, encoding: .utf8) else { return }
            for rawLine in contents.components(separatedBy: .newlines) {
                let line = String(rawLine.prefix(while: { $0 != "#" })).trimmingCharacters(in: .whitespaces)
                let words = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                guard let key = words.first?.lowercased() else { continue }
                if key == "host" {
                    for host in words.dropFirst() where !host.contains("*") && !host.contains("?") && !host.hasPrefix("!") {
                        hosts.insert(host)
                    }
                } else if key == "include" {
                    for pattern in words.dropFirst() {
                        let expanded = (pattern as NSString).expandingTildeInPath
                        let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : root.appendingPathComponent(pattern)
                        let directory = url.deletingLastPathComponent()
                        let filePattern = url.lastPathComponent
                        if let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                            for candidate in files where fnmatch(filePattern, candidate.lastPathComponent, 0) == 0 { read(candidate) }
                        }
                    }
                }
            }
        }
        read(root.appendingPathComponent("config"))
        return hosts.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

struct Project: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var path: String
    var host: String = ""
    var archived: Bool? = nil
    var isRemote: Bool { !host.isEmpty }
}

struct Snapshot: Sendable {
    var branch = "—"
    var changes = 0
    var summary = "Not checked"
    var files: [String] = []
    var error = ""
}

struct RemoteEntry: Decodable, Identifiable, Sendable {
    let name: String
    let directory: Bool
    var id: String { name }
}

struct RemoteListing: Decodable, Sendable {
    let path: String
    let entries: [RemoteEntry]
    var selectedFile: String? = nil
}

enum Command {
    private static let sshControlDirectory: String? = {
        let path = "/private/tmp/rd-\(getuid())-\(getpid())"
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            guard (attributes[.ownerAccountID] as? NSNumber)?.intValue == Int(getuid()),
                  (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700 else { return nil }
            return path
        } catch { return nil }
    }()

    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 12, maxOutput: Int = 200_000, cancellation: PreviewCancellation? = nil) -> (String, String, Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let directory = FileManager.default.temporaryDirectory
        let outputURL = directory.appendingPathComponent("research-desk-out-\(UUID().uuidString)")
        let errorURL = directory.appendingPathComponent("research-desk-err-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: outputURL.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              FileManager.default.createFile(atPath: errorURL.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let output = try? FileHandle(forWritingTo: outputURL),
              let error = try? FileHandle(forWritingTo: errorURL) else {
            return ("", "Could not create command output files", -1)
        }
        defer {
            try? output.close(); try? error.close()
            try? FileManager.default.removeItem(at: outputURL)
            try? FileManager.default.removeItem(at: errorURL)
        }
        process.standardOutput = output
        process.standardError = error
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try cancellation?.check(); try process.run() } catch { return ("", error.localizedDescription, -1) }
        let deadline = Date().addingTimeInterval(timeout)
        while finished.wait(timeout: .now() + 0.05) == .timedOut {
            var failure: String?
            do { try cancellation?.check() } catch { failure = "Cancelled" }
            if failure == nil && Date() >= deadline { failure = "Timed out" }
            if let failure {
                process.terminate()
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
                return ("", failure, -1)
            }
        }
        let outputRead = try? FileHandle(forReadingFrom: outputURL)
        let errorRead = try? FileHandle(forReadingFrom: errorURL)
        let stdout = String(data: (try? outputRead?.read(upToCount: maxOutput)) ?? Data(), encoding: .utf8) ?? ""
        let stderr = String(data: (try? errorRead?.read(upToCount: 20_000)) ?? Data(), encoding: .utf8) ?? ""
        try? outputRead?.close(); try? errorRead?.close()
        return (stdout.trimmingCharacters(in: .whitespacesAndNewlines), stderr.trimmingCharacters(in: .whitespacesAndNewlines), process.terminationStatus)
    }

    static func shellQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func hasConfiguredControlPath(_ configuration: String) -> Bool {
        configuration.split(separator: "\n").contains { line in
            let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            return fields.count == 2 && fields[0].lowercased() == "controlpath" && fields[1].lowercased() != "none"
        }
    }

    static func sshArguments(host: String, command: String) -> [String] {
        var arguments = ["-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=20",
                         "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3"]
        // Respect an existing SSH multiplexing socket, which may carry an
        // interactive authentication that cannot be repeated in batch mode.
        let configuration = run("/usr/bin/ssh", ["-G", "--", host], timeout: 5).0
        if !hasConfiguredControlPath(configuration), let sshControlDirectory {
            arguments += ["-o", "ControlMaster=auto", "-o", "ControlPersist=yes", "-o", "ControlPath=\(sshControlDirectory)/%C"]
        }
        return arguments + [host, command]
    }

    static func interactiveSSHArguments(host: String, command: String) -> [String] {
        var arguments = sshArguments(host: host, command: command)
        arguments[0] = "-t"
        if let index = arguments.firstIndex(of: "BatchMode=yes") {
            arguments[index] = "BatchMode=no"
        }
        return arguments
    }

    static func sshLoginArguments(host: String) -> [String] {
        var arguments = interactiveSSHArguments(host: host, command: "true")
        arguments[0] = "-tt"
        // Make the authenticated connection reusable even when the user's
        // configured ControlPath does not enable a persistent master itself.
        arguments.insert(contentsOf: ["-o", "ControlMaster=auto", "-o", "ControlPersist=yes"], at: 1)
        return arguments
    }

    static func ssh(_ host: String, _ command: String, maxOutput: Int = 200_000, timeout: TimeInterval = 30, cancellation: PreviewCancellation? = nil) -> (String, String, Int32) {
        guard !host.hasPrefix("-"), host.range(of: #"^[a-zA-Z0-9._@-]+$"#, options: .regularExpression) != nil else {
            return ("", "Invalid SSH host", -1)
        }
        do { try cancellation?.check() } catch { return ("", "Cancelled", -1) }
        return run("/usr/bin/ssh", sshArguments(host: host, command: command), timeout: timeout, maxOutput: maxOutput, cancellation: cancellation)
    }

    static func closeSSHConnections(hosts: [String]) {
        guard let sshControlDirectory else { return }
        for host in Set(hosts) where !host.isEmpty {
            _ = run("/usr/bin/ssh", ["-o", "BatchMode=yes", "-S", "\(sshControlDirectory)/%C", "-O", "exit", host], timeout: 2)
        }
    }

    static let directoryListingScript = #"""
import os,json,sys
p=os.path.abspath(os.path.expanduser(sys.argv[1]))
allow_file=len(sys.argv)>2 and sys.argv[2]=='1'
if allow_file and os.path.isfile(p):
    name=os.path.basename(p)
    print(json.dumps({'path':os.path.dirname(p),'entries':[{'name':name,'directory':False}],'selectedFile':name}))
else:
    if not os.path.isdir(p): sys.exit('File or folder does not exist: '+p)
    entries=sorted(({'name':x.name,'directory':x.is_dir(follow_symlinks=True)} for x in os.scandir(p)),key=lambda x:(not x['directory'],x['name'].lower()))
    print(json.dumps({'path':p,'entries':entries[:500]}))
"""#

    static func remoteListing(host: String, path: String, cancellation: PreviewCancellation? = nil, allowFile: Bool = false) -> (RemoteListing?, String) {
        let command = "python3 -c " + shellQuote(directoryListingScript) + " " + shellQuote(path) + " " + (allowFile ? "1" : "0")
        let (output, error, status) = ssh(host, command, maxOutput: 1_000_000, cancellation: cancellation)
        guard status == 0 else { return (nil, error.isEmpty ? "Could not open remote location" : error) }
        guard let listing = try? JSONDecoder().decode(RemoteListing.self, from: Data(output.utf8)) else {
            return (nil, "Could not read directory listing from remote Python 3")
        }
        return (listing, "")
    }

    static func fileData(_ project: Project, path: String, cancellation: PreviewCancellation? = nil) -> (Data?, String) {
        do { try cancellation?.check() } catch { return (nil, "Cancelled") }
        let limit = 15_000_000
        if project.isRemote {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("preview-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                try FileBrowserIO.copyFile(project, path: path, to: url, limit: limit, cancellation: cancellation)
                return (try Data(contentsOf: url), "")
            } catch { return (nil, error.localizedDescription) }
        }
        guard FileBrowserIO.containsPath(path, in: project.path) else { return (nil, "File is outside this project") }
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        do {
            let values = try file.resourceValues(forKeys: [.fileSizeKey])
            guard (values.fileSize ?? 0) <= limit else { return (nil, "File is larger than 15 MB") }
            let data = try Data(contentsOf: file)
            try cancellation?.check()
            return (data, "")
        } catch { return (nil, error.localizedDescription) }
    }

    static func git(_ project: Project, _ args: [String]) -> (String, String, Int32) {
        if project.isRemote {
            let command = (["git", "-C", project.path] + args).map(shellQuote).joined(separator: " ")
            return ssh(project.host, command)
        }
        return run("/usr/bin/git", ["-C", project.path] + args)
    }

    static func snapshot(_ project: Project) -> Snapshot {
        var result = Snapshot()
        if !project.isRemote {
            let (branch, failure, code) = git(project, ["branch", "--show-current"])
            guard code == 0 else { result.error = failure; return result }
            result.branch = branch.isEmpty ? "detached HEAD" : branch
            let (status, error, statusCode) = git(project, ["status", "--short"])
            guard statusCode == 0 else { result.error = error; return result }
            result.files = status.split(separator: "\n").map(String.init)
            result.changes = result.files.count
            let (log, _, _) = git(project, ["log", "-1", "--format=%h · %s"])
            result.summary = log.isEmpty ? "No commits yet" : log
            return result
        }
        let script = """
        import subprocess,json,sys
        def git(*args):
            p=subprocess.run(['git','-C',sys.argv[1],*args],capture_output=True,text=True)
            if p.returncode: raise RuntimeError(p.stderr.strip())
            return p.stdout.strip()
        try:
            print(json.dumps({'branch':git('branch','--show-current') or 'detached HEAD',
                              'files':git('status','--short').splitlines(),
                              'summary':subprocess.run(['git','-C',sys.argv[1],'log','-1','--format=%h · %s'],capture_output=True,text=True).stdout.strip()}))
        except RuntimeError as e: sys.exit(str(e))
        """
        let command = "python3 -c " + shellQuote(script) + " " + shellQuote(project.path)
        let (output, error, code) = project.isRemote ? ssh(project.host, command) : run("/usr/bin/env", ["python3", "-c", script, project.path])
        guard code == 0, let data = output.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            result.error = error.isEmpty ? "Could not read project status" : error
            return result
        }
        result.branch = value["branch"] as? String ?? "—"
        result.files = value["files"] as? [String] ?? []
        result.changes = result.files.count
        result.summary = (value["summary"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "No commits yet"
        return result
    }
}

@MainActor final class DeskModel: ObservableObject {
    let papers = PaperLibrary()
    @Published var projects: [Project] = []
    @Published var snapshots: [UUID: Snapshot] = [:]
    @Published var selected: UUID? { didSet { saveSelection() } }
    @Published var ideasSelected = false { didSet { defaults.set(ideasSelected, forKey: "ideasSelected") } }
    @Published var statisticsSelected = false { didSet { defaults.set(statisticsSelected, forKey: "statisticsSelected") } }
    @Published var storageError = ""
    @Published var busy = false
    @Published var showLocalFolder = false
    @Published var showRemote = false
    @Published var remoteHost = ""
    @Published var remotePath = ""
    @Published var sshHosts: [String] = []
    @Published var agentError = ""
    @Published var sessions: [UUID: AgentSession] = [:]
    @Published var terminals: [UUID: AgentSession] = [:]
    @Published var history: [UUID: [SavedAgentSession]] = [:]
    @Published var historyLoading: Set<UUID> = []
    @Published var projectTabs: [UUID: Int] = [:] {
        didSet {
            if let data = try? JSONEncoder().encode(projectTabs) { defaults.set(data, forKey: "projectTabs") }
        }
    }
    private var fileBrowsers: [UUID: FileBrowserModel] = [:]
    private var texEditors: [UUID: TeXEditorModel] = [:]

    func texEditor(for project: Project) -> TeXEditorModel {
        if let editor = texEditors[project.id] { return editor }
        let editor = TeXEditorModel(defaults: defaults,
                                    initialDirectory: project.isRemote ? nil : URL(fileURLWithPath: project.path),
                                    projectID: project.id, project: project)
        texEditors[project.id] = editor
        return editor
    }
    private var historyChecked: [UUID: Date] = [:]
    private var historyAttempted: [UUID: Date] = [:]

    func fileBrowser(for project: Project) -> FileBrowserModel {
        if let browser = fileBrowsers[project.id],
           browser.project.path == project.path, browser.project.host == project.host { return browser }
        let browser = FileBrowserModel(project: project)
        fileBrowsers[project.id] = browser
        return browser
    }
    @Published var favoriteSessionKeys: Set<String> = []
    private(set) var notes: [UUID: String] = [:]
    private var projectNotes: [UUID: ProjectNote] = [:]
    func note(for project: Project) -> ProjectNote {
        if let note = projectNotes[project.id] { return note }
        let note = ProjectNote(text: notes[project.id] ?? "")
        if let data = defaults.data(forKey: "noteComments." + project.id.uuidString),
           let comments = try? JSONDecoder().decode([NoteComment].self, from: data) { note.comments = comments }
        projectNotes[project.id] = note
        return note
    }
    @Published var showRename = false
    @Published var renameText = ""
    private var renameID: UUID?
    private let defaults: UserDefaults
    private var noteSaveTask: Task<Void, Never>?
    private var notesNeedSaving = false

    init(defaults: UserDefaults = UserDefaults(suiteName: WorkspaceStorage.domain) ?? .standard,
         loadWorkspace: Bool = true) {
        self.defaults = defaults
        if let data = defaults.data(forKey: "projectTabs"),
           let stored = try? JSONDecoder().decode([UUID: Int].self, from: data) {
            projectTabs = stored.filter { (1...9).contains($0.value) && $0.value != 6 }
        }
        ideasSelected = defaults.bool(forKey: "ideasSelected")
        statisticsSelected = defaults.bool(forKey: "statisticsSelected")
        guard loadWorkspace else { return }
        let legacy = UserDefaults(suiteName: "ResearchDesk")
        for key in ["sessionHistory", "favoriteSessionKeys", "projectNotes"] {
            if defaults.object(forKey: key) == nil, let value = legacy?.object(forKey: key) {
                defaults.set(value, forKey: key)
            }
        }
        do {
            projects = try WorkspaceStorage.loadOrMigrate(primary: defaults, legacy: legacy)
        } catch {
            storageError = "Workspaces could not be loaded: \(error.localizedDescription)"
        }
        if let data = defaults.data(forKey: "sessionHistory"), let stored = try? JSONDecoder().decode([UUID: [SavedAgentSession]].self, from: data) { history = stored }
        if let data = defaults.data(forKey: "sessionHistoryChecked"),
           let stored = try? JSONDecoder().decode([UUID: Date].self, from: data) { historyChecked = stored }
        favoriteSessionKeys = Set(defaults.stringArray(forKey: "favoriteSessionKeys") ?? [])
        if let data = defaults.data(forKey: "projectNotes"), let stored = try? JSONDecoder().decode([UUID: String].self, from: data) { notes = stored }
        let previousSelection = defaults.string(forKey: "selectedWorkspaceID").flatMap(UUID.init(uuidString:))
        selected = projects.contains(where: { $0.id == previousSelection && $0.archived != true }) ? previousSelection : projects.first(where: { $0.archived != true })?.id
        refresh()
    }

    var current: Project? { projects.first { $0.id == selected } }
    var activeProjects: [Project] { projects.filter { $0.archived != true } }
    var archivedProjects: [Project] { projects.filter { $0.archived == true } }
    func setArchived(_ project: Project, archived: Bool) {
        guard let index = projects.firstIndex(where: { $0.id == project.id }) else { return }
        projects[index].archived = archived
        if archived && selected == project.id { selected = activeProjects.first?.id }
        persist()
    }
    var statisticsProject: Project? { statisticsSelected || ideasSelected ? nil : current }
    var statisticsSelectionKey: String? { statisticsProject.map { StatisticsProject.key(host: $0.host, path: $0.path) } }

    func moveProject(_ id: UUID, to target: UUID, after: Bool) {
        guard let reordered = WorkspaceStorage.reordering(projects, moving: id, to: target, after: after) else { return }
        projects = reordered
        persist()
    }

    func persist() {
        do {
            try WorkspaceStorage.save(projects)
            if let data = try? JSONEncoder().encode(projects) { defaults.set(data, forKey: "projects") }
            saveSelection()
            storageError = ""
        } catch {
            storageError = "Workspaces could not be saved: \(error.localizedDescription)"
        }
    }

    private func saveSelection() {
        defaults.set(selected?.uuidString, forKey: "selectedWorkspaceID")
    }

    func prepareRename(_ project: Project) {
        renameID = project.id
        renameText = project.name
        showRename = true
    }

    func renameProject() {
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let renameID, !name.isEmpty, let index = projects.firstIndex(where: { $0.id == renameID }) else { return }
        projects[index].name = name
        persist()
        self.renameID = nil
    }

    private func favoriteKey(_ session: SavedAgentSession) -> String { "\(session.agent):\(session.id)" }
    func isFavorite(_ session: SavedAgentSession) -> Bool { favoriteSessionKeys.contains(favoriteKey(session)) }
    func toggleFavorite(_ session: SavedAgentSession) {
        let key = favoriteKey(session)
        if !favoriteSessionKeys.insert(key).inserted { favoriteSessionKeys.remove(key) }
        defaults.set(Array(favoriteSessionKeys).sorted(), forKey: "favoriteSessionKeys")
    }

    /// Read the live note at click time; preserve its entire contents and append the unmodified response.
    func appendToNotes(_ response: String, for project: Project) {
        guard !response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let current = note(for: project).text
        let separator = current.isEmpty || current.hasSuffix("\n\n") ? "" : current.hasSuffix("\n") ? "\n" : "\n\n"
        setNote(current + separator + response, for: project)
        flushNotes()
    }

    func setNote(_ text: String, for project: Project) {
        guard notes[project.id] != text else { return }
        let note = note(for: project)
        note.comments = NoteComment.rebase(note.comments, from: note.text, to: text)
        notes[project.id] = text
        note.text = text
        saveNoteComments(for: project)
        notesNeedSaving = true
        noteSaveTask?.cancel()
        noteSaveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.flushNotes()
        }
    }

    func saveNoteComments(for project: Project) {
        if let data = try? JSONEncoder().encode(note(for: project).comments) {
            defaults.set(data, forKey: "noteComments." + project.id.uuidString)
        }
    }

    func flushNotes() {
        noteSaveTask?.cancel()
        noteSaveTask = nil
        guard notesNeedSaving else { return }
        if let data = try? JSONEncoder().encode(notes) {
            defaults.set(data, forKey: "projectNotes")
            notesNeedSaving = false
        }
    }

    func addLocal() { showLocalFolder = true }

    func addLocalFolders(_ folders: [URL]) {
        for folder in folders {
            let url = folder.standardizedFileURL
            guard !projects.contains(where: { $0.path == url.path && !$0.isRemote }) else { continue }
            let project = Project(name: url.lastPathComponent, path: url.path)
            projects.append(project)
            select(project)
        }
        persist()
        refresh()
    }

    func addRemote() {
        let host = remoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, path.hasPrefix("/"), !projects.contains(where: { $0.host == host && $0.path == path }) else { return }
        let project = Project(name: URL(fileURLWithPath: path).lastPathComponent, path: path, host: host)
        projects.append(project); selected = project.id; statisticsSelected = false
        remoteHost = ""; remotePath = ""; showRemote = false
        persist(); refresh()
    }

    func prepareRemote() {
        sshHosts = SSHHosts.configured()
        remoteHost = sshHosts.first ?? ""
        showRemote = true
    }

    func checkWorkspaceMove(_ source: Project, to target: Project) throws {
        guard projects.contains(source) else { throw ResearchError.message("The source workspace has changed.") }
        let key = StatisticsProject(target).id
        guard !projects.contains(where: { StatisticsProject($0).id == key }) else {
            throw ResearchError.message("Choose a destination that is not already registered in Research Desk.")
        }
        guard sessions[source.id]?.ended != false,
              !BriefAgentStore.shared.chats(for: source).contains(where: \.running) else {
            throw ResearchError.message("Close the active agent session before moving this workspace.")
        }
    }

    func completeWorkspaceMove(_ source: Project, to target: Project) throws {
        try checkWorkspaceMove(source, to: target)
        guard let index = projects.firstIndex(of: source) else { return }
        var updated = projects
        updated[index] = target
        try WorkspaceStorage.save(updated)
        StatisticsStore.shared.moveWorkspace(from: source, to: target)
        terminals.removeValue(forKey: source.id)?.stop()
        sessions.removeValue(forKey: source.id)
        BriefAgentStore.shared.clearWorkspaceSessions(source)
        fileBrowsers.removeValue(forKey: source.id)
        historyChecked.removeValue(forKey: source.id)
        historyAttempted.removeValue(forKey: source.id)
        history.removeValue(forKey: source.id)
        saveHistory()
        snapshots.removeValue(forKey: source.id)
        projects = updated
        defaults.set(try? JSONEncoder().encode(updated), forKey: "projects")
        select(target)
        refresh()
    }

    func remove(_ project: Project) {
        sessions[project.id]?.stop()
        sessions.removeValue(forKey: project.id)
        terminals[project.id]?.stop()
        terminals.removeValue(forKey: project.id)
        notes.removeValue(forKey: project.id)
        if let data = try? JSONEncoder().encode(notes) { defaults.set(data, forKey: "projectNotes") }
        fileBrowsers.removeValue(forKey: project.id)
        projectTabs.removeValue(forKey: project.id)
        historyChecked.removeValue(forKey: project.id)
        historyAttempted.removeValue(forKey: project.id)
        history.removeValue(forKey: project.id)
        saveHistory()
        projects.removeAll { $0.id == project.id }
        if project.isRemote && !projects.contains(where: { $0.host == project.host }) {
            Command.closeSSHConnections(hosts: [project.host])
        }
        snapshots.removeValue(forKey: project.id)
        if selected == project.id { selected = activeProjects.first?.id }
        persist()
    }

    func stopAgent(_ project: Project) {
        sessions[project.id]?.stop()
        sessions.removeValue(forKey: project.id)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            refreshHistory(project, force: true)
        }
    }

    func shutdown() {
        flushNotes()
        for session in sessions.values { session.stop() }
        for terminal in terminals.values { terminal.stop() }
        Command.closeSSHConnections(hosts: projects.filter(\.isRemote).map(\.host))
    }

    func openTerminal(_ project: Project) {
        if let existing = terminals[project.id], !existing.ended { return }
        terminals[project.id] = AgentSession(project: project, agent: "terminal", executable: nil)
    }

    func stopTerminal(_ project: Project) {
        terminals[project.id]?.stop()
        terminals.removeValue(forKey: project.id)
    }

    func refresh() {
        guard !busy else { return }
        busy = true
        let entries = projects
        Task { [weak self] in
            await withTaskGroup(of: (UUID, Snapshot).self) { group in
                var pending = entries.makeIterator()
                for _ in 0..<min(3, entries.count) {
                    if let project = pending.next() {
                        group.addTask { (project.id, Command.snapshot(project)) }
                    }
                }
                for await (id, snapshot) in group {
                    if self?.projects.contains(where: { $0.id == id }) == true { self?.snapshots[id] = snapshot }
                    if let project = pending.next() {
                        group.addTask { (project.id, Command.snapshot(project)) }
                    }
                }
            }
            self?.busy = false
        }
    }

    func select(_ project: Project) {
        statisticsSelected = false
        ideasSelected = false
        selected = project.id
        saveSelection()
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: "sessionHistory") }
        if let data = try? JSONEncoder().encode(historyChecked) { defaults.set(data, forKey: "sessionHistoryChecked") }
    }

    func refreshHistory(_ project: Project, force: Bool = false) {
        let now = Date()
        if !force {
            if history[project.id] != nil, let checked = historyChecked[project.id],
               now.timeIntervalSince(checked) < 300 { return }
            if let attempted = historyAttempted[project.id], now.timeIntervalSince(attempted) < 30 { return }
        }
        guard historyLoading.insert(project.id).inserted else { return }
        historyAttempted[project.id] = now
        Task.detached { [weak self] in
            let found = SessionHistory.discover(project)
            await MainActor.run {
                guard let self else { return }
                guard self.projects.contains(where: { $0.id == project.id }) else {
                    self.historyLoading.remove(project.id)
                    return
                }
                if let found {
                    self.history[project.id] = found
                    self.historyChecked[project.id] = Date()
                }
                self.historyLoading.remove(project.id)
                self.saveHistory()
            }
        }
    }

    func openAgent(_ name: String, resumeID: String? = nil, resumeWorkspace: String? = nil) {
        guard let project = current else { return }
        agentError = ""
        if let resumeID, UUID(uuidString: resumeID) == nil {
            agentError = "Invalid session ID."
            return
        }
        if let existing = sessions[project.id], !existing.ended {
            agentError = "An agent session is already running for this project. Stop it before starting another."
            return
        }
        if !project.isRemote {
            guard let executable = AgentLocator.executable(name) else {
                agentError = "\(name.capitalized) CLI was not found on this Mac. Install it or add it to a standard executable location, then try again."
                return
            }
            sessions[project.id] = AgentSession(project: project, agent: name, executable: executable, resumeID: resumeID, resumeWorkspace: resumeWorkspace)
        } else {
            sessions[project.id] = AgentSession(project: project, agent: name, executable: nil, resumeID: resumeID, resumeWorkspace: resumeWorkspace)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            refreshHistory(project, force: true)
        }
    }
}

@main struct ResearchDeskApp: App {
    @StateObject private var model = DeskModel()
    @AppStorage("paperAppearance", store: UserDefaults(suiteName: WorkspaceStorage.domain)) private var paperAppearance = false
    @StateObject private var sidebarSizing = SidebarSizing()
    @StateObject private var statistics = StatisticsStore.shared
    @State private var showUsage = false
    @State private var showSettings = false
    @State private var showSharedSkills = false
    @State private var showArchived = false
    @State private var movingWorkspace: Project?
    @AppStorage("petVisible", store: UserDefaults(suiteName: WorkspaceStorage.domain)) private var petVisible = true
    @AppStorage("sidebarHidden", store: UserDefaults(suiteName: WorkspaceStorage.domain)) private var sidebarHidden = false
    var body: some Scene {
        WindowGroup(" ") {
            HStack(spacing: 0) {
                if !sidebarHidden {
                VStack(spacing: 0) {
                    HStack {
                        AppSwitcherMenu {
                            HStack(spacing: 10) {
                                DeskMark(size: 20).padding(7)
                                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5) }
                                Text("Research Desk").font(.system(size: 13, weight: .semibold)).tracking(-0.25).lineLimit(1)
                            }.foregroundStyle(DeskStyle.accent).fixedSize().contentShape(Rectangle())
                        }
                        Spacer()
                        DeskSidebarToggle()
                    }.foregroundStyle(DeskStyle.muted)
                        .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 24)
                    VStack(spacing: 5) {
                        Button { model.statisticsSelected = false; model.ideasSelected = true } label: {
                            DeskNavigationLabel(title: "Research ideas", symbol: "square.and.pencil", selected: model.ideasSelected && !model.statisticsSelected)
                        }.buttonStyle(DeskNavigationStyle(selected: model.ideasSelected && !model.statisticsSelected))
                        Button { model.statisticsSelected = true } label: {
                            DeskNavigationLabel(title: "Statistics", symbol: "chart.bar.xaxis", selected: model.statisticsSelected)
                        }.buttonStyle(DeskNavigationStyle(selected: model.statisticsSelected))
                        Button { showSettings.toggle() } label: {
                            DeskNavigationLabel(title: "Settings", symbol: "slider.horizontal.3", selected: showSettings)
                        }
                        .buttonStyle(DeskNavigationStyle(selected: showSettings))
                        .accessibilityLabel("Settings")
                        .popover(isPresented: $showSettings, arrowEdge: .trailing) {
                            DeskSettingsPopover(petVisible: $petVisible,
                                showSkills: { showSettings = false; showSharedSkills = true },
                                showUsage: { showSettings = false; showUsage = true },
                                showArchived: { showSettings = false; showArchived = true })
                                .deskAppearance()
                        }
                    }.padding(.horizontal, 12).padding(.bottom, 26)
                        .sheet(isPresented: $showUsage) { ClaudeUsagePane() }
                        .sheet(isPresented: $showArchived) { ArchivedWorkspacesPane(model: model) }
                    HStack(spacing: 7) {
                        Text("WORKSPACES").font(.system(size: 9, weight: .semibold)).tracking(1.1)
                        Text("\(model.activeProjects.count)")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.primary.opacity(0.055), in: Capsule())
                        Spacer()
                        Menu {
                            Button("Open local folder…", systemImage: "folder.badge.plus") { model.addLocal() }
                            Button("New SSH connection…", systemImage: "network") { model.prepareRemote() }
                        } label: {
                            Image(systemName: "plus").font(.system(size: 11, weight: .medium)).frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .help("Add workspace").accessibilityLabel("Add workspace")
                    }.foregroundStyle(DeskStyle.muted.opacity(0.85))
                        .padding(.leading, 23).padding(.trailing, 17).padding(.bottom, 8)
                    ScrollView {
                        LazyVStack(spacing: 5) {
                        ForEach(model.activeProjects) { project in
                                HStack(spacing: 11) {
                                    Image(systemName: project.isRemote ? "network" : "folder.fill")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(model.selected == project.id && !model.ideasSelected && !model.statisticsSelected ? DeskStyle.controlText : DeskStyle.muted)
                                        .frame(width: 28, height: 28)
                                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(project.name).font(.system(size: 12.5, weight: model.selected == project.id && !model.ideasSelected && !model.statisticsSelected ? .medium : .regular)).lineLimit(1)
                                        if project.isRemote {
                                            Text(project.host).font(DeskTypography.small).foregroundStyle(DeskStyle.muted).lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 2)
                                    BriefSidebarActivity(project: project, legacyRunning: model.sessions[project.id]?.ended == false)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 8)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(RoundedRectangle(cornerRadius: DeskRadius.control))
                            .modifier(DeskProjectRowStyle(selected: model.selected == project.id && !model.ideasSelected && !model.statisticsSelected, project: project))
                            .overlay {
                                ProjectRowDrag(id: project.id, title: project.name,
                                    accepts: { id in model.projects.contains { $0.id == id } },
                                    select: { model.select(project) },
                                    move: { id, after in model.moveProject(id, to: project.id, after: after) },
                                    menuItems: [
                                        .init(title: "Mark read", action: { BriefAgentStore.shared.mark(project, unread: false) }),
                                        .init(title: "Mark unread", action: { BriefAgentStore.shared.mark(project, unread: true) }),
                                        .separator,
                                        .init(title: "Rename…", action: { model.prepareRename(project) }),
                                        .init(title: "Move workspace…", action: { movingWorkspace = project }),
                                        .init(title: "Archive workspace", action: { model.setArchived(project, archived: true) }),
                                        .init(title: "Remove from desk", action: { model.remove(project) })
                                    ])
                            }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { model.select(project) }
                        }
                        }.padding(.horizontal, 12)
                    }
                    .frame(minHeight: 0, maxHeight: .infinity)
                    .clipped()
                    if petVisible {
                        DeskPetActivityView(pet: DeskPet.teacupHedgehog, model: model)
                            .padding(.bottom, 28).layoutPriority(1)
                    }
                    if !model.storageError.isEmpty {
                        DeskErrorBanner(message: model.storageError, title: "Could not save workspace")
                            .padding(.horizontal, 10).padding(.bottom, 8)
                    }
                }
                .background { DeskSidebarBackdrop() }
                .overlay(alignment: .trailing) {
                    Rectangle().fill(Color.primary.opacity(0.035)).frame(width: 1).allowsHitTesting(false)
                }
                .frame(width: sidebarSizing.width).frame(maxHeight: .infinity)
                DeskSidebarResizeHandle(sizing: sidebarSizing)
                }
                Group {
                if model.statisticsSelected {
                    StatisticsPane(projects: model.projects, store: statistics)
                } else if model.ideasSelected {
                    ResearchIdeasPane(model: model)
                } else if let project = model.current {
                    ProjectDetail(project: project, snapshot: model.snapshots[project.id] ?? Snapshot(), model: model)
                        .id(StatisticsProject(project).id)
                } else {
                    VStack(spacing: 16) {
                        Text("Open a project").font(DeskTypography.detailTitle)
                        HStack {
                            DeskSidebarToggle()
                            Button("Add local project") { model.addLocal() }.buttonStyle(DeskButtonStyle(prominent: true))
                            Button("Add SSH project") { model.prepareRemote() }.buttonStyle(DeskButtonStyle())
                        }.padding(.top, 6)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(DeskStyle.background)
                }
                }
                .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .bottomTrailing) { LocalWorkMemoryNotice().padding(16) }
            .background(DeskWindowChrome().frame(width: 0, height: 0))
            .deskPreviewPopups()
            .paperScreen()
            .environment(\.deskToggleSidebar, { sidebarHidden.toggle() })
            .environment(\.deskSidebarHidden, sidebarHidden)
            .buttonStyle(DeskButtonStyle())
            .frame(minWidth: 820, minHeight: 560)
            .preferredColorScheme(paperAppearance ? .light : .dark)
            .tint(DeskStyle.controlTint)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                sidebarSizing.save()
                statistics.finish()
                model.shutdown()
            }
            .onChange(of: model.statisticsSelectionKey, initial: true) { _, _ in
                LocalWorkMemoryGuard.shared.start()
                DeskMemoryPressure.start()
                statistics.start()
                statistics.select(model.statisticsProject)
            }
            .onDisappear { sidebarSizing.save(); model.flushNotes(); statistics.select(nil) }
            .onChange(of: sidebarHidden) { _, hidden in if hidden { sidebarSizing.save() } }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in model.flushNotes() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
                model.flushNotes()
                statistics.select(nil)
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                statistics.select(model.statisticsProject)
            }
            .sheet(isPresented: $showSharedSkills) { SharedSkillsPane() }
            .sheet(item: $movingWorkspace) { WorkspaceMovePane(source: $0, model: model) }
            .alert("Rename project", isPresented: $model.showRename) {
                TextField("Project name", text: $model.renameText)
                Button("Cancel", role: .cancel) {}
                Button("Save") { model.renameProject() }
            }
            .sheet(isPresented: $model.showLocalFolder) {
                ProjectFolderPicker(host: "", initialPath: model.current.flatMap { $0.isRemote ? nil : $0.path } ?? FileManager.default.homeDirectoryForCurrentUser.path) { model.addLocalFolders($0) }
            }
            .sheet(isPresented: $model.showRemote) {
                AddSSHWorkspacePane(model: model)
            }
        }
        .commands {
            TeXEditorCommands()
            CommandGroup(after: .newItem) {
                Button("TeX Editor") {
                    if let project = model.current {
                        model.statisticsSelected = false
                        model.ideasSelected = false
                        model.projectTabs[project.id] = 9
                    }
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(model.current == nil)
            }
            CommandGroup(after: .toolbar) {
                Toggle("Paper appearance", isOn: $paperAppearance)
                    .keyboardShortcut("p", modifiers: [.control, .command])
                Button(sidebarHidden ? "Show workspace sidebar" : "Hide workspace sidebar") { sidebarHidden.toggle() }
                    .keyboardShortcut("s", modifiers: [.control, .command])
            }
        }


    }
}

struct ProjectDetail: View {
    @Environment(\.deskSidebarHidden) private var sidebarHidden
    let project: Project
    let snapshot: Snapshot
    @ObservedObject var model: DeskModel
    private var tab: Int { model.projectTabs[project.id].flatMap { $0 == 0 || $0 == 6 ? 1 : $0 } ?? 1 }
    @State private var favoritesOnly = false
    @State private var agentFilter = "all"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
              if sidebarHidden { DeskSidebarToggle() }
              ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                  HStack(spacing: 0) {
                tabButton("Agent console", "terminal", 1)
                tabButton("Terminal", "greaterthan.square", 2)
                tabButton("Notes", "note.text", 3)
                tabButton("TeX Editor", "doc.text", 9)
                tabButton("Papers", "book", 4)
                tabButton("Browser", "globe", 7)
                tabButton("Artifacts", "globe", 5)
                tabButton("Settings", "slider.horizontal.3", 8)
                  }
                }.scrollIndicators(.hidden)
                  .onChange(of: tab, initial: true) { _, value in proxy.scrollTo(value, anchor: .center) }
              }
                Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(DeskButtonStyle(compact: true)).help("Refresh project status").disabled(model.busy)
            }.padding(.horizontal, 12).padding(.top, 4)
            Rectangle().fill(DeskStyle.edge).frame(height: 0.5)
            Group {
                switch tab {
                case 0: agent
                case 1: agent
                case 2: machineTerminal
                case 4: PapersPane(project: project, library: model.papers)
                case 5: ArtifactsPane(session: model.sessions[project.id], project: project).id(model.sessions[project.id].map(ObjectIdentifier.init))
                case 7: WorkspaceBrowser(project: project)
                case 8: ProjectSettingsPane(project: project)
                case 9: TeXEditorPane(model: model.texEditor(for: project)).id(project.id)
                default: notesPane
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(DeskStyle.background)
                .padding(.horizontal, 8).padding(.top, 6)
            statusBar
        }
        .background { DeskMetalSurface() }

    }

    @State private var showGitError = false
    private var statusBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                if snapshot.error.isEmpty {
                    Label(snapshot.branch, systemImage: "arrow.triangle.branch")
                    Text("\(snapshot.changes) changed")
                    Spacer(minLength: 12)
                    Text(snapshot.summary).lineLimit(1).truncationMode(.middle)
                } else {
                    Button { showGitError.toggle() } label: {
                        Label("Git status unavailable", systemImage: "exclamationmark.circle")
                    }.buttonStyle(.plain)
                        .help("Show Git error details")
                        .popover(isPresented: $showGitError) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Git status").font(DeskTypography.sheetTitle)
                                DeskErrorBanner(message: snapshot.error, title: "Could not read Git status")
                            }.padding(20).frame(width: 440)
                        }
                    Spacer()
                }
            }.font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                .padding(.horizontal, 24).frame(height: 32)
                .background { DeskMetalSurface() }
        }
    }

    private func tabButton(_ title: String, _ symbol: String, _ index: Int) -> some View {
        DeskTab(title: title, symbol: symbol, selected: tab == index) { model.projectTabs[project.id] = index }
            .id(index)
    }

    private var agent: some View {
        BriefAgentPane(project: project, model: model)
    }

    private var legacyAgent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let session = model.sessions[project.id] {
                AgentConsole(session: session,
                             stopSession: { model.stopAgent(project) },
                             newSession: {
                    model.sessions.removeValue(forKey: project.id)
                    model.refreshHistory(project)
                }, viewArtifact: { model.projectTabs[project.id] = 5 }, reloadSession: {
                    Task { @MainActor in
                        if let replacement = await session.reconnect(), model.sessions[project.id] === session {
                            model.sessions[project.id] = replacement
                        }
                    }
                })
            } else {
                ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            DeskEyebrow(title: "Agent workspace")
                            Text("Pick up where you left off.").font(DeskTypography.pageTitle)
                            
                        }
                        Spacer()
                        Button { model.refreshHistory(project, force: true) } label: { Label("Refresh sessions", systemImage: "arrow.clockwise") }
                            .buttonStyle(DeskButtonStyle()).controlSize(.small)
                            .disabled(model.historyLoading.contains(project.id))
                    }
                    if model.historyLoading.contains(project.id) { ProgressView().controlSize(.small) }
                    VStack(spacing: 12) {
                        launcher("codex", symbol: "chevron.left.forwardslash.chevron.right")
                        launcher("claude", symbol: "terminal")
                        launcher("gemini", symbol: "sparkles")
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Saved sessions")
                                .font(DeskTypography.controlLabel)
                                .foregroundStyle(DeskStyle.muted)
                            Spacer()
                            Menu {
                                Picker("Agent", selection: $agentFilter) {
                                    Text("All agents").tag("all")
                                    Text("Codex").tag("codex")
                                    Text("Claude").tag("claude")
                                    Text("Gemini").tag("gemini")
                                }
                            } label: {
                                Text(agentFilter == "all" ? "All agents" : agentFilter.capitalized)
                                    .font(DeskTypography.controlLabel)
                            }.menuStyle(.borderlessButton).fixedSize().padding(.horizontal, 10)
                                .accessibilityLabel("Filter by agent")
                            Button { favoritesOnly.toggle() } label: {
                                Label("Favorites", systemImage: favoritesOnly ? "star.fill" : "star")
                            }.buttonStyle(DeskButtonStyle(prominent: favoritesOnly))
                                .accessibilityValue(favoritesOnly ? "On" : "Off")
                        }
                        let recent = (model.history[project.id] ?? [])
                            .filter { agentFilter == "all" || $0.agent == agentFilter }
                            .filter { !favoritesOnly || model.isFavorite($0) }
                            .sorted { $0.modified > $1.modified }
                        if recent.isEmpty {
                            Text(favoritesOnly ? "No favorite sessions match this filter." : "Sessions saved by Codex or Claude will appear here.")
                                .font(DeskTypography.control).foregroundStyle(DeskStyle.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(17)
                                
                        } else {
                            VStack(spacing: 0) {
                                ForEach(recent) { saved in
                                    HStack(spacing: 0) {
                                        Button { model.openAgent(saved.agent, resumeID: saved.id, resumeWorkspace: saved.workspace) } label: {
                                            HStack(spacing: 11) {
                                            Image(systemName: saved.agent == "codex" ? "chevron.left.forwardslash.chevron.right" : "terminal")
                                                .foregroundStyle(DeskStyle.accent).frame(width: 18)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(saved.title).font(DeskTypography.controlLabel).lineLimit(1)
                                                Text("\(saved.agent.capitalized) · \(saved.belongs(to: project) ? project.name : saved.locationLabel)")
                                                    .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted).lineLimit(1)
                                            }
                                            Spacer()
                                            Text(saved.modified.formatted(date: .abbreviated, time: .shortened))
                                                .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                                            Image(systemName: "arrow.up.right").font(DeskTypography.small).foregroundStyle(DeskStyle.muted)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.leading, 16).padding(.vertical, 12)
                                        }.buttonStyle(.plain)
                                        Button { model.toggleFavorite(saved) } label: {
                                            Image(systemName: model.isFavorite(saved) ? "star.fill" : "star")
                                                .foregroundStyle(model.isFavorite(saved) ? DeskStyle.accent : DeskStyle.muted)
                                                .frame(width: 42, height: 38)
                                        }.buttonStyle(.plain).help(model.isFavorite(saved) ? "Remove favorite" : "Mark favorite")
                                    }
                                    if saved.id != recent.last?.id {
                                        Rectangle().fill(DeskStyle.edge).frame(height: 1).padding(.leading, 45)
                                    }
                                }
                            }
                        }
                    }.padding(.top, 12)
                    if !model.agentError.isEmpty { DeskErrorBanner(message: model.agentError, title: "Could not start agent") }
                }.padding(20).frame(maxWidth: 960, alignment: .topLeading)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
            .task(id: project.id) { model.refreshHistory(project) }
    }

    private var machineTerminal: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Circle().fill(model.terminals[project.id]?.ended == true ? Color.gray : DeskStyle.accent)
                    .frame(width: 8, height: 8)
                Text(project.isRemote ? "Terminal on \(project.host)" : "Local terminal")
                    .font(.system(size: 13, weight: .semibold))
                Text(project.path).font(.caption.monospaced()).foregroundStyle(DeskStyle.muted)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                if model.terminals[project.id] != nil {
                    Button("Stop") { model.stopTerminal(project) }.buttonStyle(DeskButtonStyle())
                }
                Button("New terminal") { model.stopTerminal(project); model.openTerminal(project) }
                    .buttonStyle(DeskButtonStyle(prominent: true))
            }.padding(.horizontal, 16).padding(.vertical, 6).background { DeskMetalSurface() }
            Rectangle().fill(DeskStyle.edge).frame(height: 1)
            if let session = model.terminals[project.id] {
                EmbeddedTerminal(session: session).id(ObjectIdentifier(session))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.leading, 16).padding(.top, 8)
            } else {
                ContentUnavailableView("Terminal closed", systemImage: "terminal", description: Text("Open a terminal in this project directory."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(DeskStyle.background)
        .task(id: project.id) { model.openTerminal(project) }
    }

    private var notesPane: some View {
        NotesPane(project: project, model: model).id(project.id)
    }

    private func launcher(_ name: String, symbol: String) -> some View {
        let previous = (model.history[project.id] ?? []).filter { $0.agent == name }
        let sameProject = previous.filter { $0.belongs(to: project) }
        let otherWorkspaces = previous.filter { !$0.belongs(to: project) }
        return HStack(spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(DeskStyle.muted)
                    .frame(width: 18)
                Text(name.capitalized).font(DeskTypography.label)
                Spacer()
                Text("\(previous.count) saved").font(.caption).foregroundStyle(DeskStyle.muted)
            }
            HStack(spacing: 8) {
                Button("New session") { model.openAgent(name) }.buttonStyle(DeskButtonStyle())
                Menu {
                    if previous.isEmpty {
                        Text("No saved sessions found")
                    } else {
                        if !sameProject.isEmpty {
                            Section("This project") {
                                ForEach(sameProject) { saved in
                                    Button(saved.title) { model.openAgent(name, resumeID: saved.id, resumeWorkspace: saved.workspace) }
                                        .help(saved.id)
                                }
                            }
                        }
                        if !otherWorkspaces.isEmpty {
                            Section("Other workspaces on this machine") {
                                ForEach(otherWorkspaces) { saved in
                                    Button("\(saved.title) · \(saved.locationLabel)") { model.openAgent(name, resumeID: saved.id, resumeWorkspace: saved.workspace) }
                                        .help("\(saved.workspace ?? "") · \(saved.id)")
                                }
                            }
                        }
                    }
                } label: { Text("Resume").font(DeskTypography.controlLabel)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                }
                    .menuStyle(.borderlessButton).fixedSize()
                    .disabled(previous.isEmpty)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
            .background { DeskMetalPlate(radius: 16) }
    }
}

struct AgentConsole: View {
    @ObservedObject var session: AgentSession
    @StateObject private var dictation = ConsoleDictation()
    @State private var reloading = false
    let stopSession: () -> Void
    let newSession: () -> Void
    var viewArtifact: (() -> Void)? = nil
    var reloadSession: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Circle().fill(session.ended ? Color.gray : DeskStyle.running).frame(width: 5, height: 5)
                Text(session.agent.capitalized).font(.system(size: 13, weight: .semibold))
                if let resumeID = session.resumeID {
                    Text("· \(resumeID.prefix(8))").font(.caption.monospaced()).foregroundStyle(DeskStyle.muted)
                }
                Text(session.ended ? "Ended · exit \(session.exitCode.map(String.init) ?? "unknown")" : "Running")
                    .font(.caption).foregroundStyle(DeskStyle.muted)
                Spacer()
                if !session.ended {
                    Button {
                        dictation.toggle { text in
                            guard !session.ended else { return }
                            session.terminal.pasteText(text)
                            session.terminal.window?.makeFirstResponder(session.terminal)
                        }
                    } label: {
                        Label(dictation.recording ? "Stop dictation" : "Dictate",
                              systemImage: dictation.recording ? "stop.circle.fill" : "mic")
                    }
                    .buttonStyle(DeskButtonStyle(prominent: dictation.recording))
                    .disabled(dictation.busy)
                    .help("Transcribe on this Mac and insert without submitting")
                }
                if session.agent == "claude" {
                    if let viewArtifact { Button("Artifact", action: viewArtifact).buttonStyle(DeskButtonStyle()) }
                    Button { session.terminal.pageUp() } label: {
                        Image(systemName: "chevron.up")
                    }.buttonStyle(DeskButtonStyle(compact: true)).help("Scroll conversation up")
                    Button { session.terminal.pageDown() } label: {
                        Image(systemName: "chevron.down")
                    }.buttonStyle(DeskButtonStyle(compact: true)).help("Scroll conversation down")
                }
                if let reloadSession {
                    Button {
                        dictation.cancel()
                        reloading = true
                        reloadSession()
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(6))
                            reloading = false
                        }
                    } label: {
                        Label(reloading ? "Reconnecting…" : "Reload session", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(DeskButtonStyle())
                    .disabled(reloading)
                    .help("Close the current connection and resume the agent conversation")
                }
                if session.ended {
                    Button("New session", action: newSession).buttonStyle(DeskButtonStyle(prominent: true))
                } else {
                    Button("Stop session", action: stopSession).buttonStyle(DeskButtonStyle())
                }
            }.padding(.horizontal, 16).padding(.vertical, 6).background { DeskMetalSurface() }
            if !dictation.status.isEmpty {
                HStack {
                    Text(dictation.status).font(.caption).foregroundStyle(DeskStyle.muted)
                    Spacer()
                    Button("Cancel") { dictation.cancel() }.buttonStyle(.plain)
                }.padding(.horizontal, 16).padding(.bottom, 8)
            }
            Rectangle().fill(DeskStyle.edge).frame(height: 1)
            EmbeddedTerminal(session: session).id(ObjectIdentifier(session))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.leading, 16).padding(.top, 8)
        }
        .background(DeskStyle.background)
        .onDisappear { dictation.cancel() }
        .onChange(of: ObjectIdentifier(session)) { _, _ in dictation.cancel(); reloading = false }
        .onChange(of: session.ended) { _, ended in if ended { dictation.cancel() } }
    }
}
