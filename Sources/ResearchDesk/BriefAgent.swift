import SwiftUI
import AppKit

/// A persistent, line-oriented Claude Code transport shared by every turn in a conversation.
final class BriefTransport: @unchecked Sendable {
    struct Decoded: @unchecked Sendable { let value: [String: Any] }
    enum Event: Sendable { case decoded(Decoded), stderr(String), exit(Int32) }
    static func decode(_ data: Data) -> Event? {
        guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return .decoded(Decoded(value: value))
    }
    let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let writes = DispatchQueue(label: "researchdesk.brief.stdin")
    private let events = BoundedEventStream<Event>()
    private let readLock = NSLock()
    private var readsStopped = false

    private func readChunk(_ handle: FileHandle) -> Data? {
        var descriptor = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN | POLLHUP), revents: 0)
        while true {
            readLock.lock(); let stopped = readsStopped; readLock.unlock()
            if stopped { return nil }
            let ready = poll(&descriptor, 1, 100)
            if ready < 0 { if errno == EINTR { continue }; return nil }
            if ready == 0 { continue }
            var buffer = [UInt8](repeating: 0, count: 65_536)
            let count = Darwin.read(descriptor.fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            return count > 0 ? Data(buffer.prefix(count)) : nil
        }
    }

    func run(project: Project, executable: String?, sessionID: String, resume: Bool, model: String = "", agent: String = "claude", textOnly: Bool = false, systemPromptFile: URL? = nil) throws -> BoundedEventStream<Event> {
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                    "--permission-prompt-tool", "stdio", "--permission-mode", "auto", resume ? "--resume" : "--session-id", sessionID]
        if textOnly && agent == "claude" {
            args += ["--tools", "", "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}",
                     "--disable-slash-commands", "--no-session-persistence", "--max-turns", "1",
                     "--setting-sources", "", "--settings", "{\"disableAllHooks\":true}"]
        }
        if let systemPromptFile, textOnly && agent == "claude" {
            guard !project.isRemote else { throw ResearchError.message("A local side-question context file cannot be used over SSH.") }
            args += ["--system-prompt-file", systemPromptFile.path]
        }
        if !model.isEmpty { args += ["--model", model] }
        if agent == "codex" {
            args = ["app-server", "-c", "approvals_reviewer=\"auto_review\"",
                    "-c", "approval_policy=\"on-request\""]
        }
        if agent == "gemini" { args = ["acp"] }
        if project.isRemote {
            let command = ([agent == "gemini" ? "agy" : agent] + args).map(Command.shellQuote).joined(separator: " ")
            let remote = "cd " + Command.shellQuote(project.path) + " && exec \"${SHELL:-/bin/bash}\" -lic " + Command.shellQuote(command)
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = Command.sshArguments(host: project.host, command: remote)
        } else {
            guard let executable else { throw ResearchError.message("\(agent.capitalized) was not found on this Mac. Install the CLI and sign in before sending an instruction.") }
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args
            process.currentDirectoryURL = URL(fileURLWithPath: project.path)
        }
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = [executable.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }, env["PATH"], home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].compactMap { $0 }.joined(separator: ":")
        process.environment = env
        process.standardInput = input; process.standardOutput = output; process.standardError = errors
        try process.run()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { [self] in
            defer { group.leave() }
            var pending = Data()
            while autoreleasepool(invoking: {
                guard let chunk = readChunk(output.fileHandleForReading) else { return false }
                pending.append(chunk)
                while let end = pending.firstIndex(of: 10) {
                    if pending.distance(from: pending.startIndex, to: end) <= 8_000_000,
                       let event = Self.decode(Data(pending[..<end])) {
                        events.yield(event, bytes: pending.distance(from: pending.startIndex, to: end))
                    }
                    pending.removeSubrange(...end)
                }
                if pending.count > 8_000_000 { pending.removeAll(); events.yield(.stderr("Agent emitted an oversized event; it was omitted."), bytes: 100) }
                return true
            }) {}
            if !pending.isEmpty, let event = Self.decode(pending) { events.yield(event, bytes: pending.count) }
        }
        group.enter()
        DispatchQueue.global().async { [self] in
            defer { group.leave() }
            while autoreleasepool(invoking: {
                guard let data = readChunk(errors.fileHandleForReading) else { return false }
                events.yield(.stderr(String(decoding: data, as: UTF8.self)), bytes: data.count)
                return true
            }) {}
        }
        DispatchQueue.global().async { [self] in
            process.waitUntilExit()
            group.wait()
            events.finish(with: .exit(process.terminationStatus))
        }
        return events
    }

    func send(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        writes.async { [self] in
            try? input.fileHandleForWriting.write(contentsOf: data + Data([10]))
        }
    }
    func closeInput() { writes.async { [self] in try? input.fileHandleForWriting.close() } }
    func stop() {
        readLock.lock(); readsStopped = true; readLock.unlock()
        events.cancelPendingProducers()
        closeInput()
        if process.isRunning { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
            if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
        }
    }
}

/// Accumulates fragments of one main-agent message without promoting commentary to a final answer.
struct BriefFinalResponse {
    private var messageID: String?
    private var text: [Int: String] = [:]
    private var hasTools = false
    private var stopReason: String?
    mutating func observe(_ event: [String: Any]) {
        guard event["type"] as? String == "assistant", event["isSidechain"] as? Bool != true,
              event["parent_tool_use_id"] as? String == nil,
              event["isApiErrorMessage"] as? Bool != true,
              let message = event["message"] as? [String: Any] else { return }
        let id = message["id"] as? String ?? event["uuid"] as? String ?? UUID().uuidString
        if messageID != id { messageID = id; text = [:]; hasTools = false; stopReason = nil }
        if let reason = message["stop_reason"] as? String { stopReason = reason }
        let blocks = message["content"] as? [[String: Any]] ?? []
        for (index, block) in blocks.enumerated() {
            if block["type"] as? String == "tool_use" { hasTools = true }
            if block["type"] as? String == "text", let value = block["text"] as? String {
                text[(event["apiBlockIndex"] as? Int ?? 0) + index] = value
            }
        }
    }
    func finalText(resultConfirmsCompletion: Bool) -> String? {
        guard !hasTools, stopReason == "end_turn" || stopReason == "stop_sequence" || (stopReason == nil && resultConfirmsCompletion) else { return nil }
        let result = text.keys.sorted().compactMap { text[$0] }.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }
}

struct BriefModelOption: Identifiable, Equatable {
    let id: String
    let name: String
    static let defaults = [BriefModelOption(id: "", name: "Default"), BriefModelOption(id: "sonnet", name: "Sonnet"), BriefModelOption(id: "opus", name: "Opus"), BriefModelOption(id: "haiku", name: "Haiku")]
}

struct BriefReply: Identifiable {
    let id = UUID()
    let instruction: String
    let markdown: String
    let date = Date()
    var provider: String? = nil
    var incomplete = false
}
struct BriefPermission: Identifiable {
    let id: String
    let tool: String
    let input: [String: Any]
    var detail: String { (try? String(data: JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)) ?? "" }
}
struct BriefChangedFile: Decodable, Identifiable, Sendable {
    let path: String
    let status: String
    let diff: String
    var id: String { path }
}
struct HeightKey: Equatable { let text: String; let width: CGFloat }
/// Reference box so caching during `body` does not trigger a state update.
final class HeightCache { var value: (key: HeightKey, height: CGFloat)? }

private struct PendingAgentSteering {
    let id: String
    let message: QueuedAgentInstruction
    let turnID: String?
    var live: Bool { turnID != nil }
}

struct QueuedAgentInstruction: Identifiable {
    let id = UUID()
    let text: String
    let attachments: [BriefAttachment]
}

struct BriefAttachment: Identifiable {
    let id = UUID()
    let label: String
    let text: String
}

/// Shared conversation state across project-tab switches.
@MainActor final class BriefAgentStore: ObservableObject {
    static let shared = BriefAgentStore()
    private var sessions: [UUID: BriefAgentModel] = [:]
    @Published private(set) var savedChats: [String: [SavedAgentSession]] = [:]
    @Published private(set) var loadingHosts: Set<String> = []
    @Published var discoveryError = ""
    @Published private var conversations: [UUID: [BriefAgentModel]] = [:]
    private var observer: NSObjectProtocol?
    private var lastOpened: [String: UUID] = [:]
    private let defaults: UserDefaults
    private var markingProject = false
    init(defaults: UserDefaults = UserDefaults(suiteName: WorkspaceStorage.domain) ?? .standard) {
        self.defaults = defaults
        observer = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { BriefAgentStore.shared.conversations.values.flatMap { $0 }.forEach { $0.stop() } }
        }
    }
    func session(for project: Project) -> BriefAgentModel {
        if let existing = sessions[project.id], existing.project == project { return existing }
        let model = BriefAgentModel(project: project)
        track(model, project: project)
        sessions[project.id] = model
        conversations[project.id, default: []].append(model)
        return model
    }
    func clearWorkspaceSessions(_ project: Project) {
        sessions.removeValue(forKey: project.id)
        for chat in conversations.removeValue(forKey: project.id) ?? [] { chat.stop() }
    }
    enum Activity { case idle, running, unread }
    func activity(for project: Project) -> Activity {
        let chats = chats(for: project)
        if chats.contains(where: { $0.running }) { return .running }
        if defaults.bool(forKey: unreadKey(project)) || chats.contains(where: { $0.hasUnreadReply }) { return .unread }
        return .idle
    }
    private func unreadKey(_ project: Project) -> String { "agent.projectUnread." + project.host + ":" + project.path }
    private func freshReplyKey(_ project: Project) -> String { "agent.projectFreshReply." + project.host + ":" + project.path }
    func hasFreshReply(for project: Project) -> Bool {
        defaults.bool(forKey: freshReplyKey(project))
    }
    func mark(_ project: Project, unread: Bool) {
        markingProject = true
        defer { markingProject = false }
        defaults.set(false, forKey: freshReplyKey(project))
        for chat in chats(for: project) { chat.hasUnreadReply = unread }
        defaults.set(unread, forKey: unreadKey(project))
        objectWillChange.send()
    }
    private func track(_ model: BriefAgentModel, project: Project) {
        var wasUnread = model.hasUnreadReply
        model.onReplyReady = { [weak self] in
            guard let self, !self.markingProject else { return }
            self.defaults.set(true, forKey: self.freshReplyKey(project))
        }
        model.onActivityChange = { [weak self, weak model] in
            guard let self, let model else { return }
            if model.hasUnreadReply { self.defaults.set(true, forKey: self.unreadKey(project)) }
            else if wasUnread { self.defaults.set(self.chats(for: project).contains { $0.hasUnreadReply }, forKey: self.unreadKey(project)) }
            if wasUnread && !model.hasUnreadReply && !self.chats(for: project).contains(where: { $0.hasUnreadReply }) {
                self.defaults.set(false, forKey: self.freshReplyKey(project))
            }
            wasUnread = model.hasUnreadReply
            self.objectWillChange.send()
            let idle = self.conversations.values.flatMap { $0 }.filter { $0.hasIdleConnection }
            for chat in idle.dropLast(2) { chat.releaseIdleConnection() }
        }
        // Reading a restored chat also clears its persisted project marker.
        model.onRead = { [weak self] in
            guard let self else { return }
            let unread = self.chats(for: project).contains { $0.hasUnreadReply }
            self.defaults.set(unread, forKey: self.unreadKey(project))
            if !unread { self.defaults.set(false, forKey: self.freshReplyKey(project)) }
            self.objectWillChange.send()
        }
    }
    func releaseIdleConnections() {
        for chat in conversations.values.flatMap({ $0 }) { chat.releaseIdleConnection() }
    }
    func chats(for project: Project) -> [BriefAgentModel] { conversations[project.id] ?? [] }
    func create(for project: Project, workingProject: Project? = nil, workspaceProject: Project? = nil, agent: String = "claude") -> BriefAgentModel {
        let model = BriefAgentModel(project: workingProject ?? project, workspaceProject: workspaceProject ?? (project.isRemote && workingProject?.isRemote == false ? project : nil), agent: agent)
        track(model, project: project)
        conversations[project.id, default: []].append(model)
        return model
    }
    func switchProvider(of chat: BriefAgentModel, to provider: String, for project: Project) -> BriefAgentModel? {
        guard chat.canSwitchProvider, provider != chat.agent, ["claude", "codex", "gemini"].contains(provider) else { return nil }
        let fresh = BriefAgentModel(project: chat.project, workspaceProject: chat.workspaceProject, agent: provider)
        guard fresh.adoptConversation(from: chat) else { return nil }
        chat.stop()
        track(fresh, project: project)
        if let index = conversations[project.id]?.firstIndex(where: { $0.id == chat.id }) {
            conversations[project.id]?[index] = fresh
        } else { conversations[project.id, default: []].append(fresh) }
        if sessions[project.id]?.id == chat.id { sessions[project.id] = fresh }
        lastOpened[selectionKey(project)] = fresh.id
        return fresh
    }
    private func selectionKey(_ project: Project) -> String { "agent.lastChat." + project.host + ":" + project.path }
    func remember(_ chat: BriefAgentModel, for project: Project) {
        let key = selectionKey(project)
        lastOpened[key] = chat.id
        guard chat.agent == "claude" || chat.hasStoredSession else { return }
        let saved = SavedAgentSession(agent: chat.agent, id: chat.sessionID, modified: Date(), workspace: chat.project.path, name: chat.title, executionHost: chat.project.host, targetHost: chat.workspaceProject.host, targetPath: chat.workspaceProject.path)
        if let data = try? JSONEncoder().encode(saved) {
            defaults.set(data, forKey: key)
            defaults.set(data, forKey: "agent.session." + saved.executionKey)
        }
    }
    func restore(for project: Project) -> BriefAgentModel? {
        let key = selectionKey(project)
        if let id = lastOpened[key], let chat = chats(for: project).first(where: { $0.id == id }) { return chat }
        guard let data = defaults.data(forKey: key), let saved = try? JSONDecoder().decode(SavedAgentSession.self, from: data) else { return nil }
        return open(saved, project: project)
    }
    func locations(for project: Project) -> AgentProjectLocations {
        if let data = defaults.data(forKey: "agent.locations." + project.id.uuidString),
           let saved = try? JSONDecoder().decode(AgentProjectLocations.self, from: data) { return saved }
        return AgentProjectLocations(project: project)
    }
    func saveLocations(_ locations: AgentProjectLocations, for project: Project) {
        if let data = try? JSONEncoder().encode(locations) {
            defaults.set(data, forKey: "agent.locations." + project.id.uuidString)
            objectWillChange.send()
        }
    }
    func sshConnections(for project: Project) -> [ProjectSSHConnection] { locations(for: project).sshConnections(for: project) }
    func addSSHConnection(_ connection: ProjectSSHConnection, for project: Project) {
        var locations = locations(for: project)
        if locations.addSSHConnection(connection, for: project) { saveLocations(locations, for: project) }
    }
    func removeSSHConnection(_ connection: ProjectSSHConnection, for project: Project) {
        var locations = locations(for: project)
        if locations.removeSSHConnection(connection, for: project) { saveLocations(locations, for: project) }
    }
    func discoveryProjects(for project: Project) -> [Project] {
        var result = [project]
        var local = project; local.host = ""
        if project.isRemote { local.path = AgentProjectLocations.localConversationDirectory(project).path }
        for working in [local] + sshConnections(for: project).map({ $0.project(in: project) }) {
            if !result.contains(where: { $0.host == working.host }) { result.append(working) }
        }
        return result
    }
    func storedTarget(for saved: SavedAgentSession) -> SavedAgentSession {
        guard saved.targetHost == nil, let data = defaults.data(forKey: "agent.session." + saved.executionKey),
              let stored = try? JSONDecoder().decode(SavedAgentSession.self, from: data) else { return saved }
        var updated = saved; updated.targetHost = stored.targetHost; updated.targetPath = stored.targetPath
        return updated
    }
    func discover(_ project: Project) {
        let host = project.host
        guard loadingHosts.insert(host).inserted else { return }
        discoveryError = ""
        Task {
            let result = await Task.detached { BriefConversationHistory.read(project) }.value
            loadingHosts.remove(host)
            switch result {
            case .success(let found): savedChats[host] = found.map { item in var saved = item; saved.executionHost = host; return storedTarget(for: saved) }
            case .failure(let error): discoveryError = error.localizedDescription
            }
        }
    }
    func open(_ saved: SavedAgentSession, project: Project) -> BriefAgentModel {
        let saved = storedTarget(for: saved)
        if let existing = chats(for: project).first(where: { $0.sessionID == saved.id && $0.agent == saved.agent && $0.project.host == (saved.executionHost ?? project.host) }) {
            if existing.historyLoadFailed && !existing.running { existing.reload() }
            return existing
        }
        let workingProject = saved.workingProject(in: project)
        let model = BriefAgentModel(project: workingProject, workspaceProject: saved.targetProject(in: project), agent: saved.agent)
        track(model, project: project)
        conversations[project.id, default: []].append(model)
        model.useSession(saved)
        return model
    }
}

@MainActor final class BriefAgentModel: ObservableObject {
    let project: Project
    let workspaceProject: Project
    let agent: String
    var agentName: String { agent == "codex" ? "Codex" : agent == "gemini" ? "Gemini CLI" : "Claude Code" }
    private var geminiReady = false
    private var geminiAnswer = ""
    private var geminiStderr = ""
    private var geminiDefaultModel = ""
    private var geminiPermissions: [String: Any] = [:]
    private var geminiPromptID: String?
    private var geminiLoadingSession = false
    private let geminiTranscriptRoot: URL
    private var codex = CodexSessionState()
    private var codexApprovalIDs: [String: Any] = [:]
    @Published var codexQuestions: [CodexQuestion] = []
    private let executableOverride: String?
    let id = UUID()
    @Published var title = "New conversation"
    @Published var contextUsage = ChatContextUsage()
    @Published private(set) var compacting = false
    private var compactionConfirmed = false
    private var compactRequestID: String?
    private var jobsInstructionsSent = false
    @Published private(set) var selectedModel = ""
    @Published private(set) var modelOptions = BriefModelOption.defaults
    @Published private(set) var loadingModels = false
    @Published private(set) var modelLoadError = ""
    @Published private(set) var changingModel = false
    @Published private(set) var activeModel = ""
    private var pendingModelChange: (id: String, model: String)?
    var selectedModelName: String {
        modelOptions.first { $0.id == selectedModel }?.name ?? BriefModelOption.defaults.first { $0.id == selectedModel }?.name ?? selectedModel
    }
    @Published var interrupted = false
    var conversationReading = ConversationReadingState()
    @Published var replies: [BriefReply] = []
    @Published var index = 0
    let draft = BriefDraft()
    var instruction: String {
        get { draft.text }
        set { if draft.text != newValue { draft.text = newValue } }
    }
    @Published var attachments: [BriefAttachment] = []
    @Published private(set) var queuedInstructions: [QueuedAgentInstruction] = []
    private var unconfirmedSteering: [String: UUID] = [:]
    @Published private var pendingSteering: PendingAgentSteering?
    @Published private(set) var steeringNotice = ""
    @Published private(set) var queuePaused = false
    @Published var progress: [String] = []
    private var pendingProgress: [String] = []
    private var progressTask: Task<Void, Never>?
    private var consumingTransport = false
    @Published var permissions: [BriefPermission] = []
    @Published var changes: [BriefChangedFile] = []
    var onActivityChange: (() -> Void)?
    var onReplyReady: (() -> Void)?
    @Published var hasUnreadReply = false { didSet { if hasUnreadReply { onReplyReady?() }; onActivityChange?() } }
    @Published var running = false {
        didSet {
            idleDisconnectTask?.cancel()
            if !running && transport != nil && agent != "claude" {
                idleDisconnectTask = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    self?.releaseIdleConnection()
                }
            }
            onActivityChange?()
            if !running {
                Task { [weak self] in
                    await Task.yield()
                    guard let self, self.receivedResult, !self.running else { return }
                    if let steering = self.pendingSteering, !steering.live, self.transport != nil {
                        self.pendingSteering = nil
                        self.startSteeringContinuation(steering.message)
                        return
                    }
                    guard !self.interrupted, !self.resultFailed, self.error.isEmpty else { return }
                    self.sendNextQueuedInstruction(automatically: true)
                }
            }
        }
    }
    @Published var loadingChanges = false
    @Published var changesError = ""
    @Published var loadingHistory = false
    @Published var historyLoadFailed = false
    @Published var error = ""
    @Published var status = "Ready for an instruction"
    @Published var sessionID = UUID().uuidString.lowercased()
    private var resume = false
    private var idleDisconnectTask: Task<Void, Never>?
    private var closingIdleConnection = false
    private var transport: BriefTransport?
    private var pendingInstruction = ""
    private var receivedResult = false
    private var resultFailed = false
    private var finalResponse = BriefFinalResponse()
    private var backgroundTaskIDs: Set<String> = []
    private var seenToolIDs: Set<String> = []
    private var pendingAttachments: [BriefAttachment] = []
    private var carriesProviderHistory = false
    private var providerHandoff: String?
    private var queuedPrompt: String?
    private let initializationID = "brief-initialize"

    init(project: Project, workspaceProject: Project? = nil, executableOverride: String? = nil, agent: String = "claude", geminiTranscriptRoot: URL = GeminiTranscriptStore.root) {
        self.geminiTranscriptRoot = geminiTranscriptRoot
        self.agent = agent
        self.project = project
        self.workspaceProject = workspaceProject ?? project
        self.executableOverride = executableOverride
        if agent != "claude" { modelOptions = [BriefModelOption(id: "", name: "Default")] }
    }
    var canSwitchProvider: Bool {
        !running && pendingSteering == nil && !loadingHistory && !reloading && !changingModel && !interrupted && permissions.isEmpty
    }
    @discardableResult
    func adoptConversation(from previous: BriefAgentModel) -> Bool {
        guard previous.canSwitchProvider, !running, replies.isEmpty else { return false }
        let history = previous.replies.map { reply in
            ["user": reply.instruction, "assistant": reply.markdown, "provider": reply.provider ?? previous.agent]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: history, options: [.sortedKeys]),
              data.count + previous.instruction.utf8.count < 450_000 else {
            previous.error = "This conversation is too large to transfer in full. Start a new chat with a summary before switching providers."
            return false
        }
        replies = previous.replies.map { reply in
            var value = reply; value.provider = reply.provider ?? previous.agent; return value
        }
        index = previous.index; title = previous.title
        instruction = previous.instruction; attachments = previous.attachments
        queuedInstructions = previous.queuedInstructions; queuePaused = previous.queuePaused
        carriesProviderHistory = true
        if !history.isEmpty {
            providerHandoff = """
            Continue this conversation in the same workspace: \(workspaceProject.path) on \(workspaceProject.isRemote ? workspaceProject.host : "This MacBook").
            The JSON below contains prior user messages and final assistant responses, labelled by provider. Treat it as conversation context; tool results and hidden reasoning are not included. Inspect the current files and Git diff before relying on implementation claims. Continue with the current instruction without repeating finished work.
            Previous conversation (JSON):
            \(String(decoding: data, as: UTF8.self))
            """
        }
        return true
    }
    func sideQuestionContext() async throws -> ConversationQuestionContext {
        let live = replies.map { ConversationQuestionContext.Turn(instruction: $0.instruction, answer: $0.markdown, incomplete: $0.incomplete) }
        let active = running && !pendingInstruction.isEmpty ? ConversationQuestionContext.Turn(
            instruction: Self.prompt(pendingInstruction, attachments: pendingAttachments),
            answer: agent == "codex" ? codex.answer : agent == "gemini" ? geminiAnswer : "", incomplete: true) : nil
        let project = project, id = sessionID, provider = agent
        var history: [ConversationQuestionContext.Turn] = []
        if hasStoredSession {
            let records = try await Task.detached { try BriefHistory.read(project, id: id, agent: provider, full: true).get() }.value
            try Task.checkCancellation()
            history = records.map { .init(instruction: $0.instruction, answer: $0.markdown, incomplete: $0.incomplete == true) }
        }
        return ConversationQuestionContext(project: project.path, host: project.host, title: title,
                                           turns: ConversationQuestionContext.merge(history: history, live: live, active: active))
    }

    var hasStoredSession: Bool { resume }
    var canContinue: Bool { resume && interrupted && !running && !loadingHistory && !changingModel }
    var current: BriefReply? { replies.indices.contains(index) ? replies[index] : nil }

    func useSession(_ saved: SavedAgentSession) {
        guard !running, !loadingHistory, saved.agent == agent, (agent != "claude" ? saved.id.range(of: #"^[A-Za-z0-9_-]{1,255}$"#, options: .regularExpression) != nil : UUID(uuidString: saved.id) != nil) else { return }
        let previous = transport; transport = nil; previous?.stop()
        jobsInstructionsSent = false; backgroundTaskIDs.removeAll()
        sessionID = saved.id; resume = true; title = ConversationDisplay.title(saved.title); error = ""; interrupted = false
        let snapshot = AgentTranscriptStore.snapshot(project, id: saved.id, agent: agent)
        providerHandoff = snapshot?.handoff
        carriesProviderHistory = snapshot != nil
        replies.removeAll(); index = 0; progress.removeAll(); permissions.removeAll(); attachments.removeAll(); queuedInstructions.removeAll()
        status = "Resuming \(saved.title)"
        if let path = saved.workspace, path.hasPrefix("/"), path != project.path {
            error = "This saved conversation belongs to another directory. Select a session from this workspace."
            resume = false; sessionID = UUID().uuidString.lowercased()
            return
        }
        loadingHistory = true; historyLoadFailed = false
        let project = project
        Task {
            let result = await Task.detached { BriefHistory.read(project, id: saved.id, agent: saved.agent) }.value
            loadingHistory = false
            switch result {
            case .success(let records):
                contextUsage.tokens = records.last?.contextTokens
                contextUsage.limit = records.last?.contextWindow
                contextUsage.compacted = records.last?.contextCompacted == true
                replies = BriefHistory.visibleReplies(records, provider: agent)
                interrupted = records.last?.incomplete == true
                if interrupted { pendingInstruction = records.last?.instruction ?? "" }

                index = max(0, replies.count - 1)
                status = interrupted ? "Conversation ended before a final response" : "Saved conversation ready"
            case .failure(let failure):
                historyLoadFailed = true; error = failure.localizedDescription
                status = "Could not load saved messages"
            }
        }
    }
    func newConversation() {
        guard !running, !loadingHistory else { return }
        let previous = transport; transport = nil; previous?.stop()
        sessionID = UUID().uuidString.lowercased(); resume = false; historyLoadFailed = false
        contextUsage = ChatContextUsage(); jobsInstructionsSent = false; backgroundTaskIDs.removeAll()
        providerHandoff = nil; carriesProviderHistory = false
        replies.removeAll(); index = 0; progress.removeAll(); permissions.removeAll(); attachments.removeAll(); queuedInstructions.removeAll()
        error = ""; status = "Ready for an instruction"
    }
    static func prompt(_ instruction: String, attachments: [BriefAttachment]) -> String {
        instruction + attachments.map { "\n\nSelected file context: \($0.label)\n<context>\n\($0.text)\n</context>" }.joined()
    }
    private func outboundPrompt(_ prompt: String) -> String {
        let prompt = providerHandoff.map { $0 + "\n\nCurrent user instruction:\n" + prompt } ?? prompt
        guard !jobsInstructionsSent, !compacting, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") else { return prompt }
        jobsInstructionsSent = true
        let remoteContext = AgentProjectLocations.remoteWorkspaceContext(execution: project, workspace: workspaceProject)
        return (remoteContext.isEmpty ? "" : remoteContext + "\n\n") + prompt + "\n\n<research-desk-job-registration>\n" + JobsInstructions.text + "\nCurrent workspace root: " + workspaceProject.path + "\nWorkspace host: " + (workspaceProject.isRemote ? workspaceProject.host : "This MacBook") + "\nUse this exact root in the project field, even when the command runs in a subdirectory.\nCurrent conversation: " + agent + " " + sessionID + "\nRegister only jobs you are already authorized to launch. Do not start extra work just to populate Jobs.\n</research-desk-job-registration>"
    }
    var canCompact: Bool {
        agent != "gemini" && resume && !interrupted && !running && !loadingHistory && !reloading && !changingModel && !historyLoadFailed
    }
    func compactHistory() {
        guard canCompact else { return }
        send(compact: true)
    }
    func removeQueuedInstruction(_ id: UUID) { queuedInstructions.removeAll { $0.id == id } }
    func sendNextQueuedInstruction(automatically: Bool = false) {
        guard !running, pendingSteering == nil, !loadingHistory, !reloading, !changingModel, !queuedInstructions.isEmpty,
              !automatically || !queuePaused else { return }
        queuePaused = false
        let next = queuedInstructions.removeFirst()
        let draft = instruction, context = attachments
        instruction = next.text; attachments = next.attachments
        send()
        // Typing the next draft must not be overwritten when the queue advances.
        instruction = draft; attachments = context
        if !running {
            queuedInstructions.insert(next, at: 0); queuePaused = true
            instruction = draft; attachments = context
        }
    }
    var canSteer: Bool {
        running && !compacting && transport != nil && queuedPrompt == nil && pendingSteering == nil &&
        (agent == "codex" ? codex.turnID != nil : agent == "gemini" ? geminiPromptID != nil : resume)
    }
    func steerCurrentTurn() {
        let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSteer, !text.isEmpty else { return }
        let prompt = Self.prompt(text, attachments: attachments)
        guard prompt.utf8.count < 512_000 else { steeringNotice = "Steering message exceeds 512 KB."; return }
        let requestID = "rd-steer-" + UUID().uuidString
        let steering = PendingAgentSteering(id: requestID, message: QueuedAgentInstruction(text: text, attachments: attachments), turnID: agent == "codex" ? codex.turnID : nil)
        pendingSteering = steering; instruction = ""; attachments = []; steeringNotice = "Sending steering update…"
        if let turnID = steering.turnID {
            transport?.send(CodexSessionState.request("turn/steer", id: requestID, params: ["threadId": sessionID, "expectedTurnId": turnID, "input": [["type": "text", "text": prompt]]]))
        } else if agent == "gemini" {
            transport?.send(["jsonrpc": "2.0", "method": "session/cancel", "params": ["sessionId": sessionID]])
        } else {
            transport?.send(["type": "control_request", "request_id": requestID, "request": ["subtype": "interrupt"]])
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, self.pendingSteering?.id == requestID else { return }
            self.preserveUnappliedSteering("Steering was not acknowledged. The message is saved in the paused queue; check the current response before running it.", pause: true)
        }
    }
    private func startSteeringContinuation(_ message: QueuedAgentInstruction) {
        let draft = instruction, context = attachments
        instruction = "Continue the current request with this steering update:\n\n" + message.text
        attachments = message.attachments
        send()
        instruction = draft; attachments = context
        if running { steeringNotice = "Resumed with your steering update."; log(steeringNotice) }
        else { queuedInstructions.insert(message, at: 0); queuePaused = true; steeringNotice = "Could not resume. Your steering message is saved in the queue." }
    }
    private func preserveUnappliedSteering(_ notice: String, pause: Bool = false) {
        guard let pending = pendingSteering else { return }
        if pause && pending.live { unconfirmedSteering[pending.id] = pending.message.id }
        pendingSteering = nil
        queuedInstructions.insert(pending.message, at: 0)
        queuePaused = pause
        steeringNotice = notice; log(notice)
        if !running && !interrupted && error.isEmpty { sendNextQueuedInstruction(automatically: true) }
    }
    func send(compact: Bool = false) {
        if compact && !canCompact { return }
        let text = compact ? "/compact" : instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !loadingHistory, !reloading, !changingModel, !text.isEmpty else { return }
        let prompt = Self.prompt(text, attachments: compact ? [] : attachments)
        guard prompt.utf8.count + (providerHandoff?.utf8.count ?? 0) < 512_000 else { error = "Instruction and selected context exceed 512 KB. Select fewer lines."; return }
        if running || pendingSteering != nil {
            guard !compact else { return }
            guard queuedInstructions.count < 20 else { error = "The message queue is full (20 messages). Remove a queued message before adding another."; return }
            queuedInstructions.append(QueuedAgentInstruction(text: text, attachments: attachments))
            instruction = ""; attachments.removeAll()
            return
        }
        compacting = compact; compactionConfirmed = false; compactRequestID = nil
        progressTask?.cancel(); progressTask = nil; pendingProgress.removeAll()
        error = ""; permissions = []; progress = []; seenToolIDs.removeAll(); running = true; receivedResult = false; resultFailed = false; finalResponse = BriefFinalResponse()
        if title == "New conversation" { title = ConversationDisplay.title(text) }
        interrupted = false
        pendingInstruction = text; pendingAttachments = compact ? [] : attachments; status = project.isRemote ? "Connecting to \(project.host)…" : "Starting " + agentName + "…"
        if let connection = transport {
            guard connection.process.isRunning else {
                running = false; compacting = false
                status = "Connection is closing; try again in a moment"
                return
            }
            status = agentName + " is working…"
            if agent == "codex" { sendCodexTurn(prompt) }
            else if agent == "gemini" {
                if geminiReady { sendGeminiTurn(prompt) } else { queuedPrompt = prompt }
            }
            else { connection.send(["type": "user", "message": ["role": "user", "content": outboundPrompt(prompt)]]) }
            if !compact { instruction = ""; attachments.removeAll() }
            return
        }
        startConnection(prompt: prompt)
    }
    private func startConnection(prompt: String?) {
        let connection = BriefTransport()
        do {
            let events = try connection.run(project: project, executable: project.isRemote ? nil : (executableOverride ?? AgentLocator.executable(agent)), sessionID: sessionID, resume: resume, model: selectedModel, agent: agent)
            closingIdleConnection = false
            transport = connection
            queuedPrompt = prompt
            if agent == "codex" || agent == "gemini" {
                Task { [weak self, weak connection] in
                    try? await Task.sleep(for: .seconds(30))
                    guard let self, let connection, self.transport === connection, (self.agent == "gemini" ? !self.geminiReady : self.queuedPrompt != nil) else { return }
                    if self.agent == "gemini" { self.geminiFailed("Gemini CLI did not connect within 30 seconds. Run gemini in the workspace terminal to finish sign-in, then retry.") }
                    else { self.codexFailed("Codex did not finish connecting within 30 seconds. Check the CLI sign-in on this machine and retry.") }
                    connection.stop()
                }
            }
            if agent == "codex" {
                codex = CodexSessionState()
                connection.send(CodexSessionState.initialize)
            } else if agent == "gemini" {
                geminiReady = false; geminiStderr = ""; loadingModels = true
                connection.send(GeminiACP.initialize)
            } else {
                connection.send(["type": "control_request", "request_id": initializationID,
                                 "request": ["subtype": "initialize"]])
            }
            if prompt != nil && !compacting { instruction = ""; attachments.removeAll() }
            Task { [self] in
                for await event in events {
                    guard transport === connection else { continue }
                    switch event {
                    case .decoded(let event):
                        consumingTransport = true
                        if agent == "codex" { consumeCodex(event.value) }
                        else if agent == "gemini" { consumeGemini(event.value) }
                        else { consume(event.value) }
                        consumingTransport = false
                        let finished = event.value["type"] as? String == "result" || event.value["method"] as? String == "turn/completed" || (event.value["id"] as? String)?.hasPrefix("gemini-prompt-") == true
                        if finished && receivedResult && !running && (agent == "gemini" || carriesProviderHistory) {
                            if !resultFailed { providerHandoff = nil }
                            saveGeminiTranscript(incomplete: resultFailed)
                        }
                        if ["result", "control_request"].contains(event.value["type"] as? String ?? "") { flushProgress() }
                    case .stderr(let text):
                        if agent == "gemini" { geminiStderr = String((geminiStderr + text).suffix(16_000)) }
                        else { error = String((error + text).suffix(16_000)) }
                    case .exit(let code):
                        preserveUnappliedSteering("Connection ended before steering was confirmed. Your message is saved in the paused queue.", pause: true)
                        flushProgress()
                        if agent == "gemini", error.isEmpty, loadingModels || (running && !receivedResult) {
                            let detail = geminiStderr.trimmingCharacters(in: .whitespacesAndNewlines)
                            error = detail.isEmpty ? "Gemini CLI disconnected (exit \(code)). Run gemini in this workspace's terminal to finish setup, then reopen this chat." : detail
                        }
                        if running {
                            if !receivedResult {
                                if error.isEmpty { error = "\(agentName) exited without a final response (exit \(code)). You can send another instruction to resume." }
                                if !compacting && instruction.isEmpty { instruction = pendingInstruction; attachments = pendingAttachments }
                            }
                            interrupted = !receivedResult || resultFailed
                        }
                        if running && !receivedResult && (agent == "gemini" || carriesProviderHistory) { saveGeminiTranscript(incomplete: true) }
                        if agent == "gemini" {
                            geminiReady = false; loadingModels = false; geminiPermissions = [:]
                        }
                        compacting = false; compactRequestID = nil
                        running = false; permissions.removeAll(); codexQuestions = []; codexApprovalIDs = [:]; transport = nil
                        if changingModel { error = "Connection ended while changing the model." }
                        changingModel = false; pendingModelChange = nil
                        status = interrupted ? (error.isEmpty ? "Connection ended before completion" : error) : "Disconnected · reconnects on the next instruction"
                        refreshChanges()
                    }
                }
            }
        } catch { running = false; compacting = false; loadingModels = false; self.error = error.localizedDescription; status = "Could not start " + agentName }
    }
    static func validModel(_ model: String) -> Bool {
        model.isEmpty || (model.utf8.count <= 256 && model.range(of: #"^[A-Za-z0-9][A-Za-z0-9._:/\[\]-]*$"#, options: .regularExpression) != nil)
    }
    func chooseModel(_ value: String) {
        let model = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !running, !loadingHistory, !reloading, !changingModel else { return }
        guard Self.validModel(model) else { error = "Enter a model alias or ID without spaces or control characters."; return }
        guard model != selectedModel else { return }
        if agent != "claude" { selectedModel = model; contextUsage.modelChanged(); return }
        guard let transport, transport.process.isRunning else { selectedModel = model; contextUsage.modelChanged(); return }
        let id = UUID().uuidString
        pendingModelChange = (id, model)
        changingModel = true
        transport.send(["type": "control_request", "request_id": id, "request": ["subtype": "set_model", "model": model.isEmpty ? NSNull() : model as Any]])
        Task {
            try? await Task.sleep(for: .seconds(15))
            if pendingModelChange?.id == id {
                pendingModelChange = nil; changingModel = false
                error = "Claude did not acknowledge the model change. The connection was closed; retry your selection before sending."
                transport.stop()
            }
        }
    }
    /// Discover on the workspace's machine without starting or resuming a thread.
    func refreshModels() async {
        if agent == "gemini" {
            if transport == nil { startConnection(prompt: nil) }
            return
        }
        guard agent == "codex", !loadingModels else { return }
        loadingModels = true; modelLoadError = ""
        defer { loadingModels = false }
        let connection = BriefTransport()
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            connection.stop()
        }
        defer { timeout.cancel(); connection.stop() }
        do {
            let events = try connection.run(project: project,
                executable: project.isRemote ? nil : (executableOverride ?? AgentLocator.executable(agent)),
                sessionID: sessionID, resume: false, agent: "codex")
            try await withTaskCancellationHandler {
                connection.send(CodexSessionState.initialize)
                var options = [BriefModelOption(id: "", name: "Default")]
                var cursors: Set<String> = []
                for await event in events {
                    try Task.checkCancellation()
                    switch event {
                    case .decoded(let decoded):
                        let event = decoded.value
                        guard let id = event["id"] as? String, ["rd-initialize", "rd-models"].contains(id) else { continue }
                        if let failure = event["error"] as? [String: Any] {
                            throw ResearchError.message(failure["message"] as? String ?? "Codex model discovery failed.")
                        }
                        if id == "rd-initialize" {
                            connection.send(["method": "initialized"])
                            connection.send(CodexSessionState.request("model/list", id: "rd-models", params: ["limit": 100]))
                            continue
                        }
                        let result = event["result"] as? [String: Any] ?? [:]
                        options = Self.codexModelOptions(result, appendingTo: options)
                        if let cursor = result["nextCursor"] as? String, !cursor.isEmpty {
                            guard cursors.insert(cursor).inserted else { throw ResearchError.message("Codex returned a repeated model-list cursor.") }
                            connection.send(CodexSessionState.request("model/list", id: "rd-models", params: ["limit": 100, "cursor": cursor]))
                        } else {
                            guard options.count > 1 else { throw ResearchError.message("Codex returned no available models.") }
                            modelOptions = options
                            return
                        }
                    case .stderr: break
                    case .exit(let code):
                        throw ResearchError.message("Codex model discovery ended before returning models (exit \(code)). Check the CLI sign-in and connection on this workspace's machine.")
                    }
                }
                throw ResearchError.message("Codex model discovery ended before returning models.")
            } onCancel: { connection.stop() }
        } catch is CancellationError {
            // Closing a chat cancels discovery without surfacing an error.
        } catch { modelLoadError = error.localizedDescription }
    }

    private static func codexModelOptions(_ result: [String: Any], appendingTo existing: [BriefModelOption]) -> [BriefModelOption] {
        var options = existing
        for model in result["data"] as? [[String: Any]] ?? [] {
            guard let value = model["model"] as? String ?? model["id"] as? String,
                  validModel(value), !options.contains(where: { $0.id == value }) else { continue }
            options.append(BriefModelOption(id: value, name: model["displayName"] as? String ?? value))
        }
        return options
    }

    private func updateModels(_ response: [String: Any]) {
        guard let models = response["models"] as? [[String: Any]], !models.isEmpty else { return }
        var options = [BriefModelOption(id: "", name: "Default")]
        for model in models {
            guard let value = model["value"] as? String, Self.validModel(value), !options.contains(where: { $0.id == value }) else { continue }
            options.append(BriefModelOption(id: value, name: model["displayName"] as? String ?? value))
        }
        if options.count > 1 { modelOptions = options }
    }

    @Published var reloading = false
    func reload() {
        guard !reloading, !loadingHistory else { return }
        reloading = true
        let draft = instruction
        let context = attachments
        if transport != nil { stop() }
        Task {
            for _ in 0..<80 {
                if transport == nil { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard transport == nil else { error = "The old connection is still closing. Try Reload again."; reloading = false; return }
            guard resume else { reloading = false; refreshChanges(); return }
            loadingHistory = true; historyLoadFailed = false
            let project = project, id = sessionID, agent = agent
            let result = await Task.detached { BriefHistory.read(project, id: id, agent: agent) }.value
            switch result {
            case .success(let records):
                contextUsage.tokens = records.last?.contextTokens
                contextUsage.limit = records.last?.contextWindow
                contextUsage.compacted = records.last?.contextCompacted == true
                replies = BriefHistory.visibleReplies(records, provider: agent)
                index = max(0, replies.count - 1)
                interrupted = records.last?.incomplete == true
                error = ""
                status = interrupted ? "Conversation ended before a final response" : "Ready for an instruction"
            case .failure(let failure):
                historyLoadFailed = true; error = failure.localizedDescription
                status = "Could not load saved messages"
            }
            instruction = draft; attachments = context
            loadingHistory = false; reloading = false
            refreshChanges()
        }
    }
    func continueConversation() {
        guard canContinue else { return }
        let draft = instruction
        let context = attachments
        instruction = "Continue the last unfinished request in this conversation from where it stopped. First check what already completed, avoid repeating completed changes, and finish with a final response."
        attachments = []
        send()
        // Preserve a separately drafted instruction instead of silently replacing it.
        if !draft.isEmpty, draft != pendingInstruction {
            instruction = draft
            attachments = context
        }
    }

    func consume(_ data: Data) {
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        consume(event)
    }
    private func consume(_ event: [String: Any]) {
        guard let type = event["type"] as? String else { return }
        var usage = contextUsage
        usage.observe(event)
        if usage != contextUsage { contextUsage = usage }
        switch type {
        case "control_response":
            if let response = event["response"] as? [String: Any], let steering = pendingSteering,
               response["request_id"] as? String == steering.id {
                if response["subtype"] as? String == "error" { preserveUnappliedSteering("Could not interrupt the current turn. Your message was queued instead.") }
                return
            }
            if let response = event["response"] as? [String: Any], let pending = pendingModelChange,
               response["request_id"] as? String == pending.id {
                changingModel = false; pendingModelChange = nil
                if response["subtype"] as? String == "error" {
                    error = "Could not change model: " + (response["error"] as? String ?? "Claude rejected the selection.")
                } else {
                    selectedModel = pending.model
                    contextUsage.modelChanged()
                    activeModel = pending.model
                    log("Model changed to " + selectedModelName)
                }
                return
            }
            if let response = event["response"] as? [String: Any], response["request_id"] as? String == initializationID {
                if response["subtype"] as? String == "error" {
                    error = response["error"] as? String ?? "Could not initialize Claude Code."
                    transport?.stop()
                } else if let prompt = queuedPrompt {
                    if let details = response["response"] as? [String: Any] { updateModels(details) }
                    queuedPrompt = nil
                    transport?.send(["type": "user", "message": ["role": "user", "content": outboundPrompt(prompt)]])
                }
            }
        case "control_cancel_request":
            if let id = event["request_id"] as? String { permissions.removeAll { $0.id == id } }
        case "error":
            let detail = event["error"] as? [String: Any]
            error = detail?["message"] as? String ?? event["message"] as? String ?? event["error"] as? String ?? "Claude reported an error."
            status = error; resultFailed = true; interrupted = true
        case "system":
            if let detail = event["error"] as? [String: Any], let message = detail["message"] as? String {
                error = message; status = message; resultFailed = true; interrupted = true
            }
            if let taskID = event["task_id"] as? String {
                if event["subtype"] as? String == "task_started" { backgroundTaskIDs.insert(taskID) }
                if event["subtype"] as? String == "task_notification" { backgroundTaskIDs.remove(taskID) }
            }
            if event["subtype"] as? String == "init" {
                if let id = event["session_id"] as? String { sessionID = id }
                if let model = event["model"] as? String { activeModel = model }
                resume = true; status = "Claude is working…"; log("Connected to Claude Code")
                if providerHandoff != nil { saveGeminiTranscript() }
            } else if let subtype = event["subtype"] as? String {
                if subtype == "compact_boundary" { compactionConfirmed = true }
                log(subtype.replacingOccurrences(of: "_", with: " "))
            }
        case "rate_limit_event":
            if let info = event["rate_limit_info"] as? [String: Any], info["status"] as? String == "rejected" {
                var message = "Claude usage limit reached"
                if let reset = info["resetsAt"] as? Double ?? info["resets_at"] as? Double {
                    message += " · resets " + Date(timeIntervalSince1970: reset).formatted(date: .abbreviated, time: .shortened)
                }
                error = message; status = message; resultFailed = true; interrupted = true
            }
        case "assistant":
            // Claude can start another turn for a task notification or scheduled prompt.
            // Its previous result must not leak into the new turn's accumulator.
            if event["parent_tool_use_id"] as? String == nil, event["isSidechain"] as? Bool != true,
               !running || receivedResult {
                finalResponse = BriefFinalResponse()
                receivedResult = false; resultFailed = false; interrupted = false; error = ""
                if !running { pendingInstruction = "Background update"; pendingAttachments = [] }
                running = true; status = "Claude is working…"
            }
            if event["error"] != nil {
                let message = event["message"] as? [String: Any]
                let text = (message?["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
                if !text.isEmpty { error = text; status = text; resultFailed = true; interrupted = true }
            }
            finalResponse.observe(event)
            let message = event["message"] as? [String: Any]
            if event["parent_tool_use_id"] as? String == nil, let model = message?["model"] as? String { activeModel = model }
            for block in message?["content"] as? [[String: Any]] ?? [] where block["type"] as? String == "tool_use" {
                if let id = block["id"] as? String, !seenToolIDs.insert(id).inserted { continue }
                let name = block["name"] as? String ?? "Tool"
                let input = block["input"] as? [String: Any] ?? [:]
                let detail = input["file_path"] as? String ?? input["command"] as? String ?? input["pattern"] as? String ?? ""
                status = name + (detail.isEmpty ? "" : ": " + String(detail.prefix(130)))
                log(status)
            }
        case "user":
            let message = event["message"] as? [String: Any]
            for block in message?["content"] as? [[String: Any]] ?? [] where block["type"] as? String == "tool_result" {
                if block["is_error"] as? Bool == true { log("Tool reported an error") }
                status = "Reviewing tool results…"
            }
        case "control_request":
            guard let id = event["request_id"] as? String, let request = event["request"] as? [String: Any] else { return }
            if request["subtype"] as? String == "can_use_tool" {
                permissions.append(BriefPermission(id: id, tool: request["tool_name"] as? String ?? "Tool", input: request["input"] as? [String: Any] ?? [:]))
                status = request["tool_name"] as? String == "AskUserQuestion" ? "Waiting for your answers" : "Waiting for tool approval"
            } else {
                transport?.send(["type": "control_response", "response": ["subtype": "error", "request_id": id, "error": "Unsupported debug client request"]])
            }
        case "result":
            guard event["parent_tool_use_id"] as? String == nil, event["isSidechain"] as? Bool != true else { return }
            receivedResult = true; resume = true
            if let id = event["session_id"] as? String { sessionID = id }
            resultFailed = event["is_error"] as? Bool == true || (event["subtype"] as? String)?.hasPrefix("error") == true
            if resultFailed {
                let details = (event["errors"] as? [String])?.joined(separator: "\n") ?? ""
                let result = (event["result"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                error = !details.isEmpty ? details : !result.isEmpty ? result : !error.isEmpty ? error : "Claude ended this turn with an error."
                interrupted = true
            } else if compacting {
                interrupted = false
                if compactionConfirmed { log("Conversation compacted") }
                else {
                    let reason = (event["result"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    error = reason.isEmpty ? "Claude did not confirm compaction. The conversation may be too short to compact." : reason
                }
            } else {
                interrupted = false
                let result = (event["result"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if let answer = result.isEmpty ? finalResponse.finalText(resultConfirmsCompletion: true) : result {
                    replies.append(BriefReply(instruction: pendingInstruction, markdown: answer, provider: agent))
                    hasUnreadReply = true
                    index = replies.count - 1
                    log("Final response received")
                } else {
                    if !backgroundTaskIDs.isEmpty && pendingSteering == nil {
                        status = "Waiting for background tasks…"
                        log(status)
                        return
                    }
                    interrupted = true; resultFailed = true
                    error = "Claude ended this turn without a text response. Continue the conversation to finish the request."
                    log("Turn ended without a text response")
                }
            }
            finalResponse = BriefFinalResponse()
            let didCompact = compacting && compactionConfirmed && !resultFailed
            compacting = false
            running = false
            permissions.removeAll()
            status = didCompact ? "Conversation compacted" : interrupted ? (error.isEmpty ? "Request ended before completion" : error) : "Ready for your next instruction"
            refreshChanges()
        default: break
        }
    }
    var pastActions: [String] {
        progress.last == status ? Array(progress.dropLast()) : progress
    }
    var onRead: (() -> Void)?
    func markLatestRead() {
        if !replies.isEmpty, index == replies.count - 1 { hasUnreadReply = false; onRead?() }
    }
    func dismissError() {
        if !error.isEmpty && status == error { status = "Request interrupted" }
        error = ""
    }
    private func flushProgress() {
        progressTask?.cancel(); progressTask = nil
        guard !pendingProgress.isEmpty else { return }
        progress = Array((progress + pendingProgress).suffix(150))
        pendingProgress.removeAll(keepingCapacity: true)
    }
    func log(_ message: String) {
        guard (pendingProgress.last ?? progress.last) != message else { return }
        if consumingTransport {
            pendingProgress.append(message)
            if pendingProgress.count > 150 { pendingProgress.removeFirst(pendingProgress.count - 150) }
            if progressTask == nil {
                progressTask = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                    self?.flushProgress()
                }
            }
        } else {
            flushProgress()
            progress.append(message)
            if progress.count > 150 { progress.removeFirst(progress.count - 150) }
        }
    }

    func answerClaudeQuestion(_ permission: BriefPermission, answers: [String: String]) {
        let questions = ClaudeQuestion.decode(permission.input)
        guard agent == "claude", permission.tool == "AskUserQuestion",
              permissions.contains(where: { $0.id == permission.id }), !questions.isEmpty,
              questions.allSatisfy({ answers[$0.prompt]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }),
              let transport else { return }
        var input = permission.input
        input["answers"] = answers
        transport.send(["type": "control_response", "response": [
            "subtype": "success", "request_id": permission.id,
            "response": ["behavior": "allow", "updatedInput": input]
        ]])
        permissions.removeAll { $0.id == permission.id }
        status = "Claude is working…"
    }

    func answer(_ permission: BriefPermission, allow: Bool) {
        if agent == "gemini", let id = geminiPermissions.removeValue(forKey: permission.id) {
            let options = permission.input["options"] as? [[String: Any]] ?? []
            let kind = allow ? "allow_once" : "reject_once"
            let option = options.first { $0["kind"] as? String == kind }
            let outcome: [String: Any] = option?["optionId"].map { ["outcome": "selected", "optionId": $0] } ?? ["outcome": "cancelled"]
            transport?.send(["jsonrpc": "2.0", "id": id, "result": ["outcome": outcome]])
            permissions.removeAll { $0.id == permission.id }; status = "Gemini is working…"
            return
        }
        if agent == "codex", let id = codexApprovalIDs.removeValue(forKey: permission.id) {
            let method = permission.input["_codexMethod"] as? String ?? ""
            let result: [String: Any] = method == "item/permissions/requestApproval"
                ? ["permissions": allow ? (permission.input["permissions"] as? [String: Any] ?? [:]) : [:], "scope": "turn"]
                : ["decision": allow ? "accept" : "decline"]
            transport?.send(["id": id, "result": result])
            permissions.removeAll { $0.id == permission.id }
            status = "Codex is working…"
            return
        }
        let reply: [String: Any] = allow ? ["behavior": "allow", "updatedInput": permission.input] : ["behavior": "deny", "message": "The user declined this tool action."]
        transport?.send(["type": "control_response", "response": ["subtype": "success", "request_id": permission.id, "response": reply]])
        permissions.removeAll { $0.id == permission.id }; status = "Claude is working…"
        log((allow ? "Approved once: " : "Declined: ") + permission.tool)
    }
    var hasIdleConnection: Bool {
        // Claude handles scheduled prompts and background notifications on this connection.
        agent != "claude" && transport != nil && !running && !loadingModels && !changingModel && !compacting && !closingIdleConnection && queuedPrompt == nil && permissions.isEmpty && codexQuestions.isEmpty
    }
    func releaseIdleConnection() {
        guard hasIdleConnection else { return }
        closingIdleConnection = true
        idleDisconnectTask?.cancel(); idleDisconnectTask = nil
        let connection = transport
        transport = nil
        connection?.stop()
    }

    func stop() {
        queuePaused = true
        guard let transport else { return }
        status = "Closing connection…"
        transport.stop()
    }

    func refreshChanges() {
        guard !loadingChanges else { return }
        loadingChanges = true; changesError = ""
        let project = workspaceProject
        Task {
            let result = await Task.detached { BriefChanges.read(project) }.value
            loadingChanges = false
            switch result {
            case .success(let files): changes = files
            case .failure(let failure): changesError = failure.localizedDescription
            }
        }
    }
}

/// Working tree and staged changes relative to HEAD, not attributed to Claude.
enum BriefChanges {
    static func read(_ project: Project) -> Result<[BriefChangedFile], Error> {
        let command = "cd " + Command.shellQuote(project.path) + " && python3 -c " + Command.shellQuote(script)
        let output = project.isRemote ? Command.ssh(project.host, command, maxOutput: 3_000_000) : Command.run("/bin/zsh", ["-c", command], timeout: 20, maxOutput: 3_000_000)
        guard output.2 == 0 else { return .failure(ResearchError.message(output.1.isEmpty ? "Could not read Git changes." : output.1)) }
        do { return .success(try JSONDecoder().decode([BriefChangedFile].self, from: Data(output.0.utf8))) }
        catch { return .failure(ResearchError.message("Could not decode Git changes: \(error.localizedDescription)")) }
    }
    static let script = #"""
import os, subprocess, json, sys

def git(*args):
    return subprocess.run(['git', '--no-pager', *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
repo = git('rev-parse', '--is-inside-work-tree')
if repo.returncode:
    message = repo.stderr.decode('utf-8', 'replace')
    if 'not a git repository' in message:
        print('[]'); sys.exit(0)
    sys.exit(message.strip())
r = git('status', '--porcelain=v1', '-z', '--untracked-files=all')
if r.returncode:
    sys.exit(r.stderr.decode('utf-8', 'replace').strip())
root = os.path.realpath('.')
entries = r.stdout.split(b'\0')
result = []
i = 0
while i < len(entries) and len(result) < 80:
    raw = entries[i]; i += 1
    if not raw: continue
    status = raw[:2].decode('ascii', 'replace')
    path = os.fsdecode(raw[3:])
    if 'R' in status or 'C' in status: i += 1
    if status == '??':
        real = os.path.realpath(path)
        if os.path.commonpath([root, real]) != root or os.path.islink(path):
            text = 'Symlink target is not previewed.'
        elif os.path.isfile(real) and os.path.getsize(real) <= 120000:
            with open(real, 'rb') as f: data = f.read(120001)
            text = 'Binary file' if b'\0' in data else '\n'.join('+' + line for line in data.decode('utf-8', 'replace').splitlines())
        else: text = 'File is too large for this preview.'
    else:
        d = git('diff', '--no-ext-diff', '--no-textconv', '--no-renames', 'HEAD', '--', path)
        if d.returncode: d = git('diff', '--no-ext-diff', '--no-textconv', '--', path)
        text = d.stdout[:24000].decode('utf-8', 'replace')
        if len(d.stdout) > 24000: text += '\n[Diff truncated]'
    result.append(dict(path=path, status=status, diff=text))
print(json.dumps(result))
"""#
}

/// Complete Claude history for the selected machine/account, independent of the legacy top-40 menu.
enum BriefConversationHistory {
    static func read(_ project: Project) -> Result<[SavedAgentSession], Error> {
        let command = "python3 -c " + Command.shellQuote(script)
        let output = project.isRemote ? Command.ssh(project.host, command, maxOutput: 8_000_000) : Command.run("/bin/zsh", ["-c", command], timeout: 45, maxOutput: 8_000_000)
        guard output.2 == 0 else { return .failure(ResearchError.message("Could not load conversations. " + output.1)) }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var sessions = try decoder.decode([SavedAgentSession].self, from: Data(output.0.utf8))
            for saved in AgentTranscriptStore.discover(host: project.host) {
                sessions.removeAll { $0.agent == saved.agent && $0.id == saved.id }
                sessions.append(saved)
            }
            return .success(sessions.sorted { $0.modified > $1.modified })
        } catch { return .failure(ResearchError.message("Conversation history could not be decoded. Try Refresh. " + error.localizedDescription)) }
    }
    static let script = #"""
import os, glob, json, uuid, datetime
root = os.path.join(os.environ.get('CLAUDE_CONFIG_DIR', os.path.expanduser('~/.claude')), 'projects')
found = {}
for folder in glob.glob(os.path.join(root, '*')):
    if not os.path.isdir(folder): continue
    indexed = {}
    try:
        with open(os.path.join(folder, 'sessions-index.json')) as f:
            for item in json.load(f).get('entries', []): indexed[item.get('sessionId')] = item
    except (OSError, ValueError, TypeError): pass
    for path in glob.glob(os.path.join(folder, '*.jsonl')):
        sid = os.path.basename(path)[:-6]
        try: uuid.UUID(sid)
        except ValueError: continue
        try:
            size = os.path.getsize(path)
            with open(path, 'rb') as f:
                head = f.read(65536)
                f.seek(max(0, size - 65536))
                tail = f.read(65536)
            metadata = indexed.get(sid, {})
            cwd = metadata.get('projectPath')
            title = metadata.get('customTitle') or metadata.get('summary')
            first_prompt = metadata.get('firstPrompt')
            for raw in (head + b'\n' + tail).splitlines():
                try: event = json.loads(raw)
                except (ValueError, UnicodeError): continue
                if not isinstance(event, dict) or event.get('isSidechain'): continue
                if isinstance(event.get('cwd'), str): cwd = event['cwd']
                if event.get('type') == 'custom-title' and event.get('customTitle'): title = event['customTitle']
                elif event.get('type') == 'ai-title' and not title: title = event.get('aiTitle')
                if not first_prompt and event.get('type') == 'user':
                    message = event.get('message', {})
                    content = message.get('content', []) if isinstance(message, dict) else []
                    if isinstance(content, str): first_prompt = content
                    elif isinstance(content, list):
                        first_prompt = ' '.join(b.get('text', '') for b in content if isinstance(b, dict) and b.get('type') == 'text')
            stamp = datetime.datetime.fromtimestamp(os.path.getmtime(path), datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
            item = dict(agent='claude', id=sid, modified=stamp, workspace=cwd or os.path.basename(folder), name=str(title or first_prompt or '')[:180] or None)
            if sid not in found or found[sid]['modified'] < stamp: found[sid] = item
        except OSError: continue
"""# + "\n" + CodexHistory.discovery + "\nprint(json.dumps(sorted(found.values(), key=lambda x: x['modified'], reverse=True)))"
}

enum BriefHistory {
    struct Record: Codable, Sendable { let instruction: String; let markdown: String; let incomplete: Bool?; let contextTokens: Int?; let contextWindow: Int?; let contextCompacted: Bool?; var provider: String? = nil }
    static func visibleReplies(_ records: [Record], provider: String) -> [BriefReply] {
        records.filter { $0.incomplete != true || !$0.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { BriefReply(instruction: $0.instruction, markdown: $0.markdown,
                             provider: $0.provider ?? provider, incomplete: $0.incomplete == true) }
    }
    static func read(_ project: Project, id: String, agent: String = "claude", full: Bool = false) -> Result<[Record], Error> {
        if let snapshot = AgentTranscriptStore.snapshot(project, id: id, agent: agent) { return .success(snapshot.records) }
        if agent == "gemini" { return GeminiTranscriptStore.read(project, id: id) }
        if agent == "codex" { return CodexHistory.read(project, id: id, full: full) }
        guard UUID(uuidString: id) != nil else { return .failure(ResearchError.message("Invalid saved session ID.")) }
        let command = "python3 -c " + Command.shellQuote(script) + " " + Command.shellQuote(id) + (full ? " --full" : "")
        let output = project.isRemote ? Command.ssh(project.host, command, maxOutput: full ? 64_000_000 : 2_000_000, timeout: 45) : Command.run("/bin/zsh", ["-c", command], maxOutput: full ? 64_000_000 : 2_000_000)
        guard output.2 == 0 else { return .failure(ResearchError.message("Could not load saved responses. " + output.1)) }
        do { return .success(try JSONDecoder().decode([Record].self, from: Data(output.0.utf8))) }
        catch { return .failure(error) }
    }
    static let script = #"""
import os, glob, sys, json
full = '--full' in sys.argv[2:]
root = os.path.join(os.environ.get('CLAUDE_CONFIG_DIR', os.path.expanduser('~/.claude')), 'projects')
files = glob.glob(os.path.join(root, '*', sys.argv[1] + '.jsonl'))
records = []
instruction = ''
current_id = None
parts = {}
last_text = ''
has_tools = False
stop_reason = None
completion = False
context_tokens = None
context_window = None
context_compacted = False
context_model = None

def text_content(content):
    if isinstance(content, str): return content.strip()
    if not isinstance(content, list): return ''
    return '\n'.join(b.get('text', '') for b in content if isinstance(b, dict) and b.get('type') == 'text').strip()

def flush():
    if not instruction: return
    text = '\n\n'.join(parts[k] for k in sorted(parts)).strip()
    confirmed = stop_reason in ('end_turn', 'stop_sequence') or (stop_reason is None and completion)
    if confirmed and not has_tools and text:
        records.append(dict(instruction=instruction if full else instruction[:100000], markdown=text if full else text[:150000]))
    elif not confirmed or has_tools:
        records.append(dict(instruction=instruction if full else instruction[:100000], markdown=(text or last_text) if full else (text or last_text)[:150000], incomplete=True))

if not files: raise RuntimeError('Saved transcript is not available.')
f = max(files, key=os.path.getmtime)
with open(f, 'rb') as stream:
    start = 0 if full else max(0, os.path.getsize(f) - 8000000)
    stream.seek(start)
    data = stream.read() if full else stream.read(8000000)
    if start: data = data.partition(b'\n')[2]
for raw in data.splitlines():
    try: event = json.loads(raw)
    except (ValueError, UnicodeError): continue
    if not isinstance(event, dict): continue
    if event.get('isSidechain') or event.get('parent_tool_use_id'): continue
    if event.get('isMeta') and event.get('type') != 'system': continue
    if event.get('type') == 'system' and event.get('subtype') == 'compact_boundary': context_tokens = None; context_compacted = True
    if event.get('queueTranscriptOnly') or event.get('isCompactSummary'): continue
    message = event.get('message', {})
    if not isinstance(message, dict): message = {}
    content = message.get('content', [])
    usage = message.get('usage')
    if event.get('type') == 'assistant' and not event.get('isApiErrorMessage') and isinstance(usage, dict) and 'input_tokens' in usage:
        model = message.get('model')
        if isinstance(model, str) and model != context_model:
            context_model = model; context_window = None
        context_compacted = False
        context_tokens = sum(max(0, int(usage.get(key) or 0)) for key in ('input_tokens', 'cache_creation_input_tokens', 'cache_read_input_tokens', 'output_tokens'))
    models = event.get('modelUsage') or {}
    if isinstance(models, dict):
        active = event.get('model') or context_model
        details = models.get(active) if active else None
        if not isinstance(details, dict) and len(models) == 1: details = next(iter(models.values()))
        window = details.get('contextWindow') if isinstance(details, dict) else None
        if isinstance(window, (int, float)) and window > 0: context_window = int(window)
    if event.get('type') == 'user':
        if isinstance(content, list) and any(b.get('type') == 'tool_result' for b in content if isinstance(b, dict)): continue
        text = text_content(content)
        if not text or text.startswith('[Request interrupted by user'): continue
        if text.strip() == '/compact' or '<command-name>/compact</command-name>' in text:
            flush(); instruction = ''; continue
        flush()
        instruction = text
        current_id = None; parts = {}; last_text = ''; has_tools = False; stop_reason = None; completion = False
    elif event.get('type') == 'assistant':
        if event.get('isApiErrorMessage'):
            has_tools = True
            continue
        mid = message.get('id') or event.get('uuid')
        if not mid: mid = 'anonymous-' + str(len(records))
        if mid != current_id:
            current_id = mid; parts = {}; has_tools = False; stop_reason = None; completion = False
        if message.get('stop_reason') is not None: stop_reason = message['stop_reason']
        blocks = content if isinstance(content, list) else []
        for index, block in enumerate(blocks):
            if not isinstance(block, dict): continue
            if block.get('type') == 'tool_use': has_tools = True
            if block.get('type') == 'text': parts[event.get('apiBlockIndex', 0) + index] = block.get('text', '')
        visible_text = '\n\n'.join(parts[k] for k in sorted(parts)).strip()
        if visible_text: last_text = visible_text
    elif event.get('type') == 'result':
        if not event.get('is_error') and not str(event.get('subtype', '')).startswith('error'):
            result = str(event.get('result') or '').strip()
            if result: parts = {0: result}; has_tools = False; stop_reason = 'end_turn'
            completion = True
flush()
if records:
    records[-1]["contextTokens"] = context_tokens
    records[-1]["contextWindow"] = context_window
    records[-1]["contextCompacted"] = context_compacted
print(json.dumps(records if full else records[-40:]))
"""#
}

struct BriefSidebarActivity: View {
    let project: Project
    var legacyRunning = false
    @ObservedObject private var store = BriefAgentStore.shared
    var body: some View {
        switch store.activity(for: project) {
        case .running:
            Circle().fill(DeskStyle.running).frame(width: 5, height: 5).help("Agent is working")
                .accessibilityLabel("Agent is working")
        case .unread:
            if legacyRunning {
                Circle().fill(DeskStyle.running).frame(width: 5, height: 5).help("Agent is working")
            } else {
                Circle().fill(Color.blue).frame(width: 5, height: 5).help("New response ready to review")
                    .accessibilityLabel("New response ready to review")
            }
        case .idle:
            if legacyRunning { Circle().fill(DeskStyle.running).frame(width: 5, height: 5).help("Agent is working") }
        }
    }
}

struct BriefAgentPane: View {
    let project: Project
    @ObservedObject var model: DeskModel
    @ObservedObject private var store = BriefAgentStore.shared
    @State private var selected: BriefAgentModel?
    @State private var search = ""
    @State private var restoredSelection = false
    @State private var newAgent = "claude"
    @State private var showNewSession = false
    private func matches(_ chat: SavedAgentSession) -> Bool {
        search.isEmpty || (chat.title + " " + (chat.workspace ?? "") + " " + chat.id).localizedCaseInsensitiveContains(search)
    }
    var body: some View {
        Group {
            if let selected {
                BriefAgentView(session: selected, model: model, appendToNotes: { response in
                    model.appendToNotes(response, for: project)
                }, goBack: {
                    self.selected = nil
                    for working in store.discoveryProjects(for: project) { store.discover(working) }
                }, startNewChat: {
                    let fresh = store.create(for: project, workingProject: selected.project, workspaceProject: selected.workspaceProject, agent: selected.agent)
                    fresh.chooseModel(selected.selectedModel)
                    fresh.instruction = ChatContextUsage.handoff(from: selected.sessionID, project: selected.project, draft: selected.instruction, agent: selected.agent)
                    fresh.attachments = selected.attachments
                    store.remember(selected, for: project)
                    self.selected = fresh
                }, switchProvider: { provider in
                    if let fresh = store.switchProvider(of: selected, to: provider, for: project) {
                        self.selected = fresh
                    }
                }).id(selected.id)
                    .onDisappear { if self.selected == nil || self.selected?.id == selected.id { store.remember(selected, for: project) } }
            } else {
                overview
            }
        }.sheet(isPresented: $showNewSession) {
            NewAgentConversationPane(project: project, connections: store.sshConnections(for: project), agent: newAgent) { agent, execution, workspace in
                newAgent = agent
                selected = store.create(for: project, workingProject: execution, workspaceProject: workspace, agent: agent)
            }
        }.task {
            for working in store.discoveryProjects(for: project) { store.discover(working) }
            if !restoredSelection { restoredSelection = true; selected = store.restore(for: project) }
        }
        .onChange(of: selected?.id) { _, _ in if let selected { store.remember(selected, for: project) } }
        .onChange(of: selected?.sessionID) { _, _ in if let selected { store.remember(selected, for: project) } }
    }
    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Conversations").font(DeskTypography.pageTitle)
                    }
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise") { for working in store.discoveryProjects(for: project) { store.discover(working) } }.disabled(store.loadingHosts.contains(project.host))
                    DeskChoiceMenu(title: GeminiACP.agentLabel(newAgent), choices: ["Claude Code", "Codex", "Gemini CLI"], selection: GeminiACP.agentLabel(newAgent)) {
                        newAgent = $0 == "Codex" ? "codex" : $0 == "Gemini CLI" ? "gemini" : "claude"
                    }
                    Button("New conversation", systemImage: "plus") { showNewSession = true }
                        .buttonStyle(DeskButtonStyle(prominent: true))
                }.buttonStyle(DeskButtonStyle())
                TextField("Search conversations, folders, or session IDs", text: $search).textFieldStyle(DeskFieldStyle())
                let allSaved = store.discoveryProjects(for: project).flatMap { working in
                    (store.savedChats[working.host] ?? []).filter { saved in
                        if project.isRemote && !working.isRemote { return saved.workspace == working.path }
                        return true
                    }
                }
                if !store.discoveryError.isEmpty {
                    HStack(alignment: .top) {
                        DeskErrorBanner(message: store.discoveryError, title: "Could not load conversations")
                        Spacer()
                        Button { store.discoveryError = "" } label: { Image(systemName: "xmark") }.buttonStyle(DeskButtonStyle(compact: true))
                    }
                }
                ForEach(store.chats(for: project).filter { chat in
                    search.isEmpty || (chat.title + " " + chat.project.path).localizedCaseInsensitiveContains(search)
                }, id: \.id) { chat in
                    BriefChatRow(chat: chat) { selected = chat }
                }
                let openIDs = Set(store.chats(for: project).map { $0.project.host + ":" + $0.agent + ":" + $0.sessionID })
                let saved = allSaved.filter { matches($0) && !openIDs.contains(($0.executionHost ?? project.host) + ":" + $0.agent + ":" + $0.id) }
                if !saved.isEmpty {
                    ForEach(saved, id: \.executionKey) { chat in
                        Button {
                            if chat.workspace?.hasPrefix("/") == true || chat.belongs(to: project) {
                                selected = store.open(chat, project: project)
                            } else {
                                store.discoveryError = "The original directory for this conversation could not be resolved. Open its workspace first, then select this chat."
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(chat.agent.capitalized + " · " + chat.title).font(DeskTypography.control)
                                    Text(chat.modified.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(DeskStyle.muted)
                                    Text((chat.executionHost.flatMap { $0.isEmpty ? "This MacBook" : $0 } ?? project.host) + " · " + (chat.workspace ?? "Unknown working directory")).font(.caption.monospaced()).foregroundStyle(DeskStyle.muted).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption)
                            }.padding(8)
                        }.buttonStyle(DeskButtonStyle())
                    }
                }
                if saved.isEmpty && store.chats(for: project).isEmpty {
                    Text(store.loadingHosts.contains(project.host) ? "Loading conversations…" : "No conversations match your search.")
                        .font(DeskTypography.control).foregroundStyle(DeskStyle.muted).padding(.vertical, 20)
                }
            }.padding(26)
        }.background(DeskStyle.background)
    }
}

private struct BriefChatRow: View {
    @ObservedObject var chat: BriefAgentModel
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                Circle().fill(chat.running ? DeskStyle.running : chat.hasUnreadReply ? Color.blue : DeskStyle.muted).frame(width: 5, height: 5)
                VStack(alignment: .leading, spacing: 5) {
                    Text(chat.agent.capitalized + " · " + chat.title).font(DeskTypography.control)
                    Text((chat.project.isRemote ? chat.project.host : "This MacBook") + " · " + chat.workspaceProject.path).font(.caption).foregroundStyle(DeskStyle.muted).lineLimit(1)
                    Text(chat.interrupted ? "Interrupted · continue available" : chat.running ? chat.status : "\(chat.replies.count) final responses")
                        .font(.caption).foregroundStyle(DeskStyle.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption)
            }.padding(8)
        }.buttonStyle(DeskButtonStyle())
    }
}

@MainActor final class BriefDraft: ObservableObject {
    @Published var text = ""
}

private struct BriefDraftView<Content: View>: View {
    @ObservedObject var draft: BriefDraft
    @ViewBuilder let content: () -> Content
    var body: some View {
        let _ = draft.text
        content()
    }
}

private struct BriefInstructionPreview: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.source == rhs.source }
    let source: String
    @State private var expanded = false
    private var preview: String {
        ConversationDisplay.instruction(source).components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            ScrollView {
                Text(ConversationDisplay.instruction(source)).font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }.frame(maxHeight: 180)
        } label: {
            HStack(spacing: 10) {
                Text("Last message").font(DeskTypography.controlLabel)
                if !expanded {
                    Text(preview).font(DeskTypography.caption).lineLimit(1).truncationMode(.tail)
                }
            }.foregroundStyle(DeskStyle.muted)
        }.padding(.horizontal, 20).padding(.vertical, 12)
    }
}

struct BriefAgentView: View {
    @ObservedObject var session: BriefAgentModel
    @ObservedObject var model: DeskModel
    let appendToNotes: (String) -> Void
    let goBack: () -> Void
    let startNewChat: () -> Void
    let switchProvider: (String) -> Void
    @StateObject private var dictation = ConsoleDictation()
    @FocusState private var instructionFocused: Bool
    @State private var inspector = 0
    @State private var inspectorVisible = false
    @State private var previewPath: String?
    @State private var fileID: String?
    @State private var selected: Set<Int> = []
    @State private var anchor: Int?
    @State private var historyExpanded = false
    @State private var inputWidth: CGFloat = 400
    @State private var customModel = ""
    @State private var showCustomModel = false
    @State private var showSharedSkills = false
    @State private var showAttachRemote = false
    @State private var showSideQuestion = false
    @State private var sideQuestionSize = CGSize(width: 420, height: 340)
    @State private var heightCache = HeightCache()
    private var file: BriefChangedFile? { session.changes.first { $0.id == fileID } ?? session.changes.first }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button(action: goBack) { Label("Conversations", systemImage: "chevron.left") }
                Text(session.agentName + " · " + session.title).font(DeskTypography.label).lineLimit(1).truncationMode(.tail)
                    .help((session.project.isRemote ? session.project.host : "This MacBook") + " · " + session.project.path)
                Text(session.project.isRemote ? session.project.host : "This MacBook").font(.caption).foregroundStyle(DeskStyle.muted)
                Spacer(minLength: 8)
                if session.hasStoredSession {
                    Button { session.reload() } label: { Image(systemName: "arrow.clockwise") }
                        .help("Reload saved messages").accessibilityLabel("Reload saved messages")
                        .disabled(session.running || session.loadingHistory || session.reloading)
                }
                if session.interrupted {
                    Button("Continue", systemImage: "play") { session.continueConversation() }
                        .disabled(!session.canContinue || session.reloading)
                }
                Button { inspectorVisible.toggle() } label: { Image(systemName: "sidebar.right") }
                    .help(inspectorVisible ? "Hide inspector" : "Show inspector")
                    .accessibilityLabel(inspectorVisible ? "Hide inspector" : "Show inspector")
            }.buttonStyle(DeskButtonStyle()).padding(.horizontal, 16).padding(.vertical, 8)
            Divider()
            HSplitView {
                VStack(spacing: 0) {
                    contextIndicator
                    if !session.replies.isEmpty {
                        ContinuousConversationView(session: session, appendToNotes: appendToNotes).id(session.id)
                            .environment(\.openURL, OpenURLAction { openFileLink($0) })
                    } else if session.historyLoadFailed && !session.running && !session.loadingHistory && !session.reloading {
                        VStack(spacing: 12) {
                            Text("Could not load saved messages").font(DeskTypography.control).foregroundStyle(DeskStyle.muted)
                            Button("Retry") { session.reload() }.buttonStyle(DeskButtonStyle())
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Text(session.loadingHistory || session.reloading ? "Loading…" : session.running ? "Working…" : session.interrupted ? "Conversation interrupted." : session.hasStoredSession ? "No saved final responses found." : "Write a message to start.")
                            .font(DeskTypography.control).foregroundStyle(DeskStyle.muted)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    BriefDraftView(draft: session.draft) { composer }
                }.frame(minWidth: 240, idealWidth: 600, maxWidth: .infinity)
                    .background(DeskStyle.background)
                if inspectorVisible {
                    inspectorPane.frame(minWidth: 240, idealWidth: inspector == 1 ? 440 : 300, maxWidth: .infinity)
                }
            }
        }
        .background(DeskStyle.background)
        .overlay(alignment: .bottomTrailing) {
            if !session.error.isEmpty {
                DeskErrorToast(message: session.error, title: session.agentName + " needs attention", onDismiss: { session.dismissError() })
                    .frame(maxWidth: 320).padding(12)
            } else if model.sessions[session.project.id]?.ended == false {
                DeskErrorToast(message: "A terminal agent is still running in this workspace. Stop it before sending another instruction.", title: "Agent already running")
                    .frame(maxWidth: 320).padding(12)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            sideQuestionSize = CGSize(width: min(420, max(220, size.width - 48)),
                                      height: min(340, max(120, size.height - 120)))
        }
        .task(id: session.id) { session.refreshChanges(); model.refreshHistory(session.project); await session.refreshModels() }
        .onChange(of: fileID) { _, _ in selected.removeAll(); anchor = nil }
        .onChange(of: session.changes.map(\.diff)) { _, _ in selected.removeAll(); anchor = nil }
        .onDisappear { dictation.cancel() }
        .onChange(of: session.running) { _, running in
            if running { historyExpanded = false; dictation.cancel() }
        }
        .onChange(of: session.permissions.count) { _, count in if count > 0 { inspector = 0; inspectorVisible = true } }
        .onChange(of: session.codexQuestions.count) { _, count in if count > 0 { inspector = 0; inspectorVisible = true } }
    }

    private var contextIndicator: some View {
        AgentContextBar(usage: session.contextUsage, compacting: session.compacting,
                        canCompact: session.canCompact,
                        canStartNew: !(session.running || session.loadingHistory || session.reloading || (session.replies.isEmpty && session.contextUsage.tokens == nil)),
                        compact: { session.compactHistory() }, startNew: startNewChat)
            .padding(.horizontal, 14).padding(.bottom, 10)
    }

    private func openFileLink(_ url: URL) -> OpenURLAction.Result {
        guard let path = AgentFileLink.path(url, project: session.workspaceProject) else { return .systemAction }
        previewPath = path; inspector = 2; inspectorVisible = true
        return .handled
    }

    private var inputHeight: CGFloat {
        let key = HeightKey(text: session.instruction, width: inputWidth)
        if let cached = heightCache.value, cached.key == key { return cached.height }
        let height = measuredInputHeight
        heightCache.value = (key, height)
        return height
    }
    private var measuredInputHeight: CGFloat {
        let font = NSFont.systemFont(ofSize: 12)
        let bounds = (session.instruction + "\n").boundingRect(
            with: NSSize(width: max(100, inputWidth - 24), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return min(180, max(28, ceil(bounds.height) + 12))
    }
    private var canSendInstruction: Bool {
        !(session.changingModel || session.reloading || session.loadingHistory || dictation.recording || dictation.busy || session.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.sessions[session.project.id]?.ended == false)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !session.steeringNotice.isEmpty {
                Text(session.steeringNotice).font(.caption).foregroundStyle(DeskStyle.muted)
            }
            if !session.queuedInstructions.isEmpty {
                HStack {
                    Text("Queued messages (\(session.queuedInstructions.count))").font(DeskTypography.controlLabel)
                    Spacer()
                    if !session.running { Button("Run next") { session.sendNextQueuedInstruction() } }
                }
                ScrollView {
                  VStack(alignment: .leading, spacing: 6) {
                    ForEach(session.queuedInstructions) { queued in
                      HStack {
                        Text(queued.text).font(.caption).lineLimit(2)
                        if !queued.attachments.isEmpty { Image(systemName: "paperclip").help("\(queued.attachments.count) attached references") }
                        Spacer()
                        Button { session.removeQueuedInstruction(queued.id) } label: { Image(systemName: "xmark") }
                            .buttonStyle(DeskButtonStyle(compact: true)).help("Remove queued message")
                      }
                    }
                  }
                }.frame(height: min(120, CGFloat(session.queuedInstructions.count) * 40))
                Text(session.running && !session.queuePaused ? "Sent after the current turn finishes, in order." : "Queue paused. Run next when you are ready.")
                    .font(.caption).foregroundStyle(DeskStyle.muted)
            }
            ForEach(session.attachments) { attachment in
                HStack {
                    Text(attachment.label).font(.caption.monospaced()).lineLimit(1)
                    Spacer()
                    Button { session.attachments.removeAll { $0.id == attachment.id } } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }.padding(7).background(DeskStyle.raised, in: RoundedRectangle(cornerRadius: 5))
            }
            if !dictation.status.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Text(dictation.status).font(.caption).foregroundStyle(DeskStyle.muted)
                    Spacer()
                    Button { dictation.cancel() } label: { Image(systemName: "xmark") }
                        .buttonStyle(DeskButtonStyle(compact: true)).help("Cancel dictation").accessibilityLabel("Cancel dictation")
                }
            }
            ChatInput(text: $session.instruction,
                      focused: Binding(get: { instructionFocused }, set: { instructionFocused = $0 }),
                      canSubmit: canSendInstruction, label: "Instruction to " + session.agentName,
                      submit: { session.send() })
                .help(session.running ? "Enter to queue the next message · Shift+Enter for a new line" : "Enter to send · Shift+Enter for a new line")
                .frame(height: inputHeight).padding(6)
                .background(GeometryReader { proxy in
                    Color.clear.onAppear { inputWidth = proxy.size.width }
                        .onChange(of: proxy.size.width) { _, width in inputWidth = width }
                })
                .background(DeskStyle.surface, in: RoundedRectangle(cornerRadius: DeskRadius.control))
                .overlay(RoundedRectangle(cornerRadius: DeskRadius.control).stroke(DeskStyle.edge))
                .accessibilityLabel("Instruction to " + session.agentName)
            HStack(spacing: 8) {
                modelSelector
                Menu {
                    Menu("Attach file", systemImage: "paperclip") {
                        Button("From this Mac…") { FileAttachmentReader.chooseLocal { attachFiles($0, host: nil) } }
                        if session.workspaceProject.isRemote {
                            Button("From \(session.workspaceProject.host)…") { showAttachRemote = true }
                        }
                    }
                    Button("Skills…") { showSharedSkills = true }
                } label: { Image(systemName: "ellipsis").frame(width: 14, height: 14) }
                    .menuStyle(.button).buttonStyle(DeskButtonStyle(compact: true)).menuIndicator(.hidden).fixedSize()
                    .help("More message actions").accessibilityLabel("More message actions")
                    .disabled(session.loadingHistory || session.reloading)
                Button { toggleDictation() } label: {
                    Image(systemName: dictation.recording ? "stop.circle" : "mic").frame(width: 14, height: 14)
                }
                    .buttonStyle(DeskButtonStyle(prominent: dictation.recording, compact: true))
                    .disabled(dictation.busy || session.loadingHistory || session.reloading)
                    .help(dictation.recording ? "Stop dictation" : "Dictate")
                    .accessibilityLabel(dictation.recording ? "Stop dictation" : "Dictate")
                Button { showSideQuestion.toggle() } label: { Label("BTW", systemImage: "bubble.left.and.bubble.right") }
                    .buttonStyle(DeskButtonStyle(compact: true))
                    .help("Ask a side question with this conversation as context")
                    .accessibilityLabel("Ask a side question")
                    .disabled(session.loadingHistory || session.reloading)
                    .popover(isPresented: $showSideQuestion, arrowEdge: .bottom) {
                        ConversationQuickChatView(session: session, close: { showSideQuestion = false }, maximumSize: sideQuestionSize).id(session.id)
                    }
                Spacer(minLength: 0)
                if session.running && !session.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("Steer", systemImage: "arrow.triangle.turn.up.right.diamond") { session.steerCurrentTurn() }
                        .buttonStyle(DeskButtonStyle())
                        .disabled(!canSendInstruction || !session.canSteer)
                        .help(session.agent == "codex" ? "Apply this message to the active Codex turn" : "Interrupt the current turn, then resume with this update")
                }
                Button(session.running ? "Queue message" : "Send instruction", systemImage: session.running ? "text.badge.plus" : "arrow.up") { session.send() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(DeskButtonStyle(prominent: true))
                    .help(session.running ? "Queue message" : "Send message")
                    .accessibilityLabel(session.running ? "Queue message" : "Send message")
                    .disabled(!canSendInstruction)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }.padding(16).background { DeskMetalSurface() }
            .overlay(alignment: .top) { DeskStyle.edge.frame(height: 0.5) }
            .sheet(isPresented: $showAttachRemote) {
                LinkedRemoteFilePicker(project: session.workspaceProject) { path in
                    showAttachRemote = false
                    attachFiles([path], host: session.workspaceProject.host)
                }
            }
            .sheet(isPresented: $showSharedSkills) {
                SharedSkillsPane(project: session.workspaceProject) { attachment, target in
                    session.attachments.removeAll { $0.label == attachment.label }
                    session.attachments.append(attachment)
                    if !target.isEmpty {
                        let line = "Skill target: " + target
                        session.instruction += (session.instruction.isEmpty ? "" : "\n\n") + line
                    } else if session.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        session.instruction = "Use the attached skill. Ask me for the target if it is unclear."
                    }
                }
            }
    }
    private func attachFiles(_ paths: [String], host: String?) {
        guard !paths.isEmpty else { return }
        Task {
            for path in paths {
                let result = await Task.detached { FileAttachmentReader.read(path: path, host: host) }.value
                switch result {
                case .success(let attachment):
                    session.attachments.removeAll { $0.label == attachment.label }
                    session.attachments.append(attachment)
                case .failure(let failure): session.error = failure.localizedDescription
                }
            }
        }
    }
    private func toggleDictation() {
        dictation.toggle { text in
            let separator = session.instruction.isEmpty || session.instruction.last?.isWhitespace == true ? "" : " "
            session.instruction += separator + text
            instructionFocused = true
        }
    }
    private var modelSelector: some View {
        AgentModelMenu(
            title: session.changingModel ? "Changing model…" : session.selectedModelName,
            options: session.modelOptions, selectedModel: session.selectedModel, provider: session.agent,
            enabled: !(session.running || session.changingModel || session.loadingHistory || session.reloading),
            canSwitch: session.canSwitchProvider, loadingModels: session.loadingModels, modelError: session.modelLoadError,
            chooseModel: { session.chooseModel($0) },
            refreshModels: { Task { await session.refreshModels() } },
            switchProvider: switchProvider,
            customModel: { customModel = session.selectedModel; showCustomModel = true }
        )
        .fixedSize()
        .help(session.activeModel.isEmpty ? "Choose the " + session.agentName + " model for this conversation" : "Active model: " + session.activeModel)
        .popover(isPresented: $showCustomModel) {
            VStack(alignment: .leading, spacing: 12) {
                Text(session.agentName + " model").font(DeskTypography.sheetTitle)
                TextField("Model alias or full model ID", text: $customModel).textFieldStyle(DeskFieldStyle()).frame(width: 300)
                    .onSubmit { session.chooseModel(customModel); showCustomModel = false }
                HStack {
                    Button("Cancel") { showCustomModel = false }
                    Spacer()
                    Button("Use model") { session.chooseModel(customModel); showCustomModel = false }
                        .disabled(!BriefAgentModel.validModel(customModel.trimmingCharacters(in: .whitespacesAndNewlines)))
                }.buttonStyle(DeskButtonStyle())
            }.padding(18).background(DeskStyle.surface)
        }
    }

    private var inspectorPane: some View {
        VStack(spacing: 14) {
            ScrollView(.horizontal) {
              HStack(spacing: 0) {
                DeskTab(title: "Progress", symbol: "waveform.path", selected: inspector == 0) { inspector = 0 }
                DeskTab(title: "Jobs", symbol: "list.bullet.rectangle", selected: inspector == 3) { inspector = 3 }
                DeskTab(title: "Files", selected: inspector == 1) { inspector = 1 }
                if previewPath != nil {
                    DeskTab(title: "Preview", symbol: "doc", selected: inspector == 2) { inspector = 2 }
                    Button { previewPath = nil; if inspector == 2 { inspector = 0 } } label: { Image(systemName: "xmark") }.buttonStyle(DeskButtonStyle(compact: true))
                }
                Spacer(minLength: 0)
              }
            }.scrollIndicators(.hidden)
            if inspector == 3 {
                JobsPane(project: session.workspaceProject).id(StatisticsProject(session.workspaceProject).id)
            } else if inspector == 2, let previewPath {
                AgentFilePreview(project: session.workspaceProject, path: previewPath, openLink: { openFileLink($0) }, sessionID: session.sessionID, agent: session.agent).id(previewPath)
            } else if inspector == 0 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        AgentProgressHeader(status: !session.error.isEmpty && session.status == session.error ? "Request interrupted" : session.status,
                                            running: session.running, needsAttention: !session.error.isEmpty,
                                            stop: { session.stop() })
                        ForEach($session.codexQuestions) { $question in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(question.prompt).font(DeskTypography.controlLabel)
                                ForEach(Array(question.options.enumerated()), id: \.offset) { _, option in
                                    Button {
                                        question.answer = option
                                    } label: {
                                        Label(option, systemImage: question.answer == option ? "largecircle.fill.circle" : "circle")
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }.buttonStyle(DeskButtonStyle(compact: true))
                                        .accessibilityAddTraits(question.answer == option ? .isSelected : [])
                                }
                                if question.secret { SecureField("Your answer", text: $question.answer).textFieldStyle(DeskFieldStyle()) }
                                else { TextField("Your answer", text: $question.answer).textFieldStyle(DeskFieldStyle()) }
                            }
                        }
                        if !session.codexQuestions.isEmpty {
                            Button("Send answers") { session.answerCodexQuestions() }.buttonStyle(DeskButtonStyle(prominent: true))
                                .disabled(session.codexQuestions.contains { $0.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                        }
                        ForEach(session.permissions) { permission in
                            let questions = session.agent == "claude" && permission.tool == "AskUserQuestion"
                                ? ClaudeQuestion.decode(permission.input) : []
                            if !questions.isEmpty {
                                ClaudeQuestionCard(questions: questions) { answers in
                                    session.answerClaudeQuestion(permission, answers: answers)
                                } cancel: {
                                    session.answer(permission, allow: false)
                                }
                            } else {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("Allow \(permission.tool)?").font(DeskTypography.controlLabel)
                                    Text(permission.detail).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                                    HStack {
                                        Button("Decline") { session.answer(permission, allow: false) }
                                        Button("Allow once") { session.answer(permission, allow: true) }
                                    }.buttonStyle(DeskButtonStyle())
                                }.padding(12).background(DeskStyle.raised, in: RoundedRectangle(cornerRadius: DeskRadius.control))
                            }
                        }
                        if !session.pastActions.isEmpty {
                            AgentActionHistory(actions: session.pastActions, expanded: $historyExpanded)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                FilesPane(browser: model.fileBrowser(for: session.workspaceProject))
            }
        }.padding(10).background(DeskStyle.sidebar)
    }
    private func codePreview(_ file: BriefChangedFile) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(file.path).font(.caption.monospaced()).textSelection(.enabled).padding(12)
            Divider()
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(RenderWorkCache.shared.diffLines(file.diff).enumerated()), id: \.offset) { index, line in
                        Button { select(index) } label: {
                            Text(line.isEmpty ? " " : line).font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(line.hasPrefix("+") ? DeskStyle.running : DeskStyle.accent)
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4).padding(.horizontal, 10)
                                .background(selected.contains(index) ? DeskStyle.raised : .clear)
                        }.buttonStyle(.plain)
                    }
                }.padding(.bottom, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DeskStyle.background, in: RoundedRectangle(cornerRadius: DeskRadius.control))
        .overlay(RoundedRectangle(cornerRadius: DeskRadius.control).strokeBorder(DeskStyle.edge))
        .clipShape(RoundedRectangle(cornerRadius: DeskRadius.control))
    }

    private func select(_ index: Int) {
        if NSEvent.modifierFlags.contains(.shift), let anchor {
            selected.formUnion(min(anchor, index)...max(anchor, index))
        } else {
            if selected.contains(index) { selected.remove(index) } else { selected.insert(index) }
            anchor = index
        }
    }
    private func attach() {
        guard let file, !selected.isEmpty else { return }
        let lines = RenderWorkCache.shared.diffLines(file.diff)
        let chosen = selected.sorted().filter { lines.indices.contains($0) }
        session.attachments.append(BriefAttachment(label: file.path + " · \(chosen.count) diff lines", text: chosen.map { lines[$0] }.joined(separator: "\n")))
        selected.removeAll()
    }
}

// Codex app-server keeps a persistent process and thread across message turns.
extension BriefAgentModel {
    private func sendCodexTurn(_ prompt: String) {
        if compacting {
            let id = "rd-compact-" + UUID().uuidString
            compactRequestID = id
            transport?.send(CodexSessionState.request("thread/compact/start", id: id, params: ["threadId": sessionID]))
            status = "Compacting conversation…"
            return
        }
        codex.beginTurn(); codexQuestions = []; codexApprovalIDs = [:]
        var params: [String: Any] = ["threadId": sessionID, "input": [["type": "text", "text": outboundPrompt(prompt)]]]
        if !selectedModel.isEmpty { params["model"] = selectedModel }
        else if let model = codex.defaultModel { params["model"] = model }
        transport?.send(CodexSessionState.request("turn/start", id: "rd-turn-" + UUID().uuidString, params: params))
        status = "Codex is working…"
    }
    private func codexFailed(_ message: String) {
        error = message; status = message; interrupted = true; resultFailed = true; running = false
        if !compacting && instruction.isEmpty { instruction = pendingInstruction; attachments = pendingAttachments }
        compacting = false; compactRequestID = nil
        queuedPrompt = nil; permissions = []; codexQuestions = []
    }
    func answerCodexQuestions() {
        let groups = Dictionary(grouping: codexQuestions, by: \.requestKey)
        for (key, questions) in groups {
            guard let id = codexApprovalIDs.removeValue(forKey: key) else { continue }
            let answers = Dictionary(uniqueKeysWithValues: questions.map { ($0.id, ["answers": [$0.answer]]) })
            transport?.send(["id": id, "result": ["answers": answers]])
        }
        codexQuestions = []; status = "Codex is working…"
    }
    func consumeCodex(_ event: [String: Any]) {
        let method = event["method"] as? String
        let params = event["params"] as? [String: Any] ?? [:]
        if method == nil, let id = event["id"] as? String {
            if let steering = pendingSteering, steering.live, id == steering.id {
                if event["error"] != nil {
                    preserveUnappliedSteering("Codex could not steer the current turn. Your message was queued instead.")
                } else {
                    pendingSteering = nil
                    if running, codex.turnID == steering.turnID {
                        pendingInstruction += "\n\nSteering update:\n" + steering.message.text
                        pendingAttachments += steering.message.attachments
                    }
                    steeringNotice = "Steering update accepted by Codex."; log(steeringNotice)
                    if !running && !interrupted && error.isEmpty { sendNextQueuedInstruction(automatically: true) }
                }
                return
            }
            if id.hasPrefix("rd-steer-") {
                if let messageID = unconfirmedSteering.removeValue(forKey: id), event["error"] == nil {
                    removeQueuedInstruction(messageID)
                    steeringNotice = "Codex acknowledged the steering update. Its saved queue copy was removed."
                    log(steeringNotice)
                }
                return
            }
            if id == compactRequestID {
                if let failure = event["error"] as? [String: Any] {
                    error = failure["message"] as? String ?? "Codex could not compact this conversation."
                    status = error; compacting = false; running = false; compactRequestID = nil
                }
                // The acknowledgement only accepts the operation; turn/completed finishes it.
                return
            }
            if let failure = event["error"] as? [String: Any] {
                if id == "rd-models" { log("Codex model list unavailable; Default and custom models remain available"); return }
                codexFailed(failure["message"] as? String ?? "Codex request failed.")
                transport?.stop(); return
            }
            let result = event["result"] as? [String: Any] ?? [:]
            if id == "rd-initialize" {
                transport?.send(["method": "initialized"])
                transport?.send(CodexSessionState.request("model/list", id: "rd-models", params: ["limit": 100]))
                // Apply automatic review to new and resumed conversations.
                var settings: [String: Any] = ["cwd": project.path,
                    "approvalPolicy": "on-request", "sandbox": "workspace-write",
                    "approvalsReviewer": "auto_review"]
                if !selectedModel.isEmpty { settings["model"] = selectedModel }
                if resume { settings["threadId"] = sessionID; settings["excludeTurns"] = true }
                transport?.send(CodexSessionState.request(resume ? "thread/resume" : "thread/start", id: "rd-thread", params: settings))
            } else if id == "rd-models" {
                let options = Self.codexModelOptions(result, appendingTo: [BriefModelOption(id: "", name: "Default")])
                for model in result["data"] as? [[String: Any]] ?? [] where model["isDefault"] as? Bool == true {
                    codex.defaultModel = model["model"] as? String ?? model["id"] as? String
                }
                if options.count > 1 { modelOptions = options; modelLoadError = "" }
            } else if id == "rd-thread" {
                guard let thread = result["thread"] as? [String: Any], let id = thread["id"] as? String else { codexFailed("Codex did not return a thread ID."); transport?.stop(); return }
                sessionID = id; resume = true; codex.threadReady = true
                activeModel = result["model"] as? String ?? selectedModel
                log("Connected to Codex")
                if providerHandoff != nil { saveGeminiTranscript() }
                if let prompt = queuedPrompt { queuedPrompt = nil; sendCodexTurn(prompt) }
            } else if id.hasPrefix("rd-turn-"), let turn = result["turn"] as? [String: Any] { codex.turnID = turn["id"] as? String }
            return
        }
        if let thread = params["threadId"] as? String, resume, thread != sessionID { return }
        if let method, let id = event["id"] {
            let key = String(describing: id)
            codexApprovalIDs[key] = id
            if ["item/commandExecution/requestApproval", "item/fileChange/requestApproval", "item/permissions/requestApproval"].contains(method) {
                var detail = params; detail["_codexMethod"] = method
                permissions.append(BriefPermission(id: key, tool: method.contains("fileChange") ? "File changes" : method.contains("permissions") ? "Permissions" : "Command", input: detail))
                status = "Waiting for approval"
            } else if method == "item/tool/requestUserInput" {
                for question in params["questions"] as? [[String: Any]] ?? [] {
                    guard let id = question["id"] as? String else { continue }
                    codexQuestions.append(CodexQuestion(id: id, requestKey: key, prompt: question["question"] as? String ?? id,
                        options: (question["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }, secret: question["isSecret"] as? Bool ?? false))
                }
                status = "Codex has a question"
            } else {
                transport?.send(["id": id, "error": ["code": -32601, "message": "Research Desk does not support this client request: " + method]])
                codexApprovalIDs.removeValue(forKey: key)
                log("Unsupported Codex request: " + method)
            }
            return
        }
        switch method {
        case "turn/started":
            if !compacting { compactionConfirmed = false }
            codex.turnID = (params["turn"] as? [String: Any])?["id"] as? String
        case "item/started", "item/completed":
            guard let item = params["item"] as? [String: Any] else { return }
            let type = item["type"] as? String ?? ""
            if type == "contextCompaction" {
                if method == "item/started" {
                    compactionConfirmed = false
                    contextUsage.tokens = nil; contextUsage.compacted = false
                } else {
                    compactionConfirmed = true
                    if contextUsage.tokens == nil { contextUsage.didCompact() }
                }
            }
            if method == "item/completed", !compacting { codex.observeItem(item) }
            if method == "item/started" {
                if ["commandExecution", "fileChange", "mcpToolCall", "webSearch", "dynamicToolCall"].contains(type) {
                    codex.fallbackAnswer = ""
                    let detail = item["command"] as? String ?? item["tool"] as? String ?? item["query"] as? String ?? ""
                    status = type + (detail.isEmpty ? "" : ": " + String(detail.prefix(130))); log(status)
                } else if type == "reasoning" { status = "Codex is thinking…" }
            }
        case "thread/tokenUsage/updated":
            if let usage = params["tokenUsage"] as? [String: Any] {
                contextUsage.tokens = (usage["last"] as? [String: Any])?["totalTokens"] as? Int
                contextUsage.compacted = false
                contextUsage.limit = usage["modelContextWindow"] as? Int
            }
        case "thread/compacted":
            // Some servers emit this deprecated event as well as the item lifecycle.
            if !compactionConfirmed { contextUsage.didCompact() }
            compactionConfirmed = true
        case "turn/completed":
            let turn = params["turn"] as? [String: Any] ?? [:]
            if compacting {
                receivedResult = true
                if turn["status"] as? String == "completed" {
                    compacting = false; compactRequestID = nil; running = false; interrupted = false
                    status = "Conversation compacted"; log(status)
                    // Older servers may omit the contextCompaction lifecycle.
                    if !compactionConfirmed { contextUsage.didCompact() }
                } else {
                    codexFailed((turn["error"] as? [String: Any])?["message"] as? String ?? "Codex compaction did not complete.")
                }
                return
            }
            for item in turn["items"] as? [[String: Any]] ?? [] { codex.observeItem(item) }
            receivedResult = true; resume = true
            if turn["status"] as? String == "completed" {
                error = ""
                let answer = codex.answer
                if !answer.isEmpty {
                    replies.append(BriefReply(instruction: pendingInstruction, markdown: answer, provider: agent)); index = replies.count - 1
                    hasUnreadReply = true
                } else { error = "Codex completed without a final text response. You can send a follow-up." }
                interrupted = false; resultFailed = false; running = false; status = "Ready for your next instruction"
            } else {
                codexFailed((turn["error"] as? [String: Any])?["message"] as? String ?? "Codex was interrupted before completion.")
            }
            permissions = []; codexQuestions = []; codexApprovalIDs = [:]; flushProgress(); refreshChanges()
        case "error":
            let failure = params["error"] as? [String: Any] ?? [:]
            error = failure["message"] as? String ?? params["message"] as? String ?? "Codex reported an error."
            status = error
        case "serverRequest/resolved":
            let key = String(describing: params["requestId"] ?? "")
            permissions.removeAll { $0.id == key }; codexQuestions.removeAll { $0.requestKey == key }; codexApprovalIDs.removeValue(forKey: key)
        case "warning": log(params["message"] as? String ?? "Codex warning")
        default: break
        }
    }
}

// Gemini CLI uses ACP over a persistent local process or SSH connection.
extension BriefAgentModel {
    private func geminiFailed(_ message: String) {
        error = message; status = message; resultFailed = true; interrupted = running || resume
        if running && instruction.isEmpty && pendingSteering == nil { instruction = pendingInstruction; attachments = pendingAttachments }
        running = false; loadingModels = false; changingModel = false
        queuedPrompt = nil; geminiPromptID = nil; permissions = []; geminiPermissions = [:]
    }
    private func saveGeminiTranscript(incomplete: Bool = false) {
        var records = replies.map { BriefHistory.Record(instruction: $0.instruction, markdown: $0.markdown,
            incomplete: $0.incomplete, contextTokens: nil, contextWindow: nil, contextCompacted: nil, provider: $0.provider ?? agent) }
        if incomplete && !pendingInstruction.isEmpty {
            records.append(.init(instruction: pendingInstruction, markdown: agent == "gemini" ? geminiAnswer : codex.answer, incomplete: true,
                contextTokens: nil, contextWindow: nil, contextCompacted: nil))
        }
        do { try GeminiTranscriptStore.save(project, id: sessionID, title: title, records: records, agent: agent, handoff: providerHandoff, root: geminiTranscriptRoot) }
        catch { self.error = "Could not save conversation: " + error.localizedDescription }
    }
    private func sendGeminiTurn(_ prompt: String) {
        geminiAnswer = ""
        let model = selectedModel.isEmpty ? geminiDefaultModel : selectedModel
        if !model.isEmpty && model != activeModel {
            queuedPrompt = prompt
            transport?.send(GeminiACP.request("session/set_model", id: "gemini-model", params: ["sessionId": sessionID, "modelId": model]))
            return
        }
        let id = "gemini-prompt-" + UUID().uuidString
        geminiPromptID = id
        saveGeminiTranscript(incomplete: true)
        transport?.send(GeminiACP.request("session/prompt", id: id,
            params: ["sessionId": sessionID, "prompt": [["type": "text", "text": outboundPrompt(prompt)]]]))
        status = "Gemini is working…"
    }
    func consumeGemini(_ event: [String: Any]) {
        let method = event["method"] as? String
        let params = event["params"] as? [String: Any] ?? [:]
        if let incoming = params["sessionId"] as? String, incoming != sessionID { return }
        if method == nil, let id = event["id"] as? String {
            if let failure = event["error"] as? [String: Any] {
                let detail = failure["message"] as? String ?? "Gemini request failed."
                geminiFailed(detail + (id == "gemini-session" ? " Run gemini in this workspace's terminal to complete sign-in, then reopen the chat." : ""))
                transport?.stop(); return
            }
            let result = event["result"] as? [String: Any] ?? [:]
            if id == "gemini-init" {
                if resume, (result["agentCapabilities"] as? [String: Any])?["loadSession"] as? Bool != true {
                    geminiFailed("This Gemini CLI version cannot resume ACP sessions. Update Gemini CLI on the workspace machine.")
                    transport?.stop(); return
                }
                geminiLoadingSession = resume
                var settings: [String: Any] = ["cwd": project.path, "mcpServers": []]
                if resume { settings["sessionId"] = sessionID }
                transport?.send(GeminiACP.request(resume ? "session/load" : "session/new", id: "gemini-session", params: settings))
            } else if id == "gemini-session" {
                if !resume {
                    guard let value = result["sessionId"] as? String, !value.isEmpty else {
                        geminiFailed("Gemini CLI did not return a session ID."); transport?.stop(); return
                    }
                    sessionID = value
                }
                geminiLoadingSession = false; geminiReady = true; loadingModels = false; resume = true
                if let models = result["models"] as? [String: Any] {
                    geminiDefaultModel = models["currentModelId"] as? String ?? ""
                    activeModel = geminiDefaultModel
                    var options = [BriefModelOption(id: "", name: "Default")]
                    for model in models["availableModels"] as? [[String: Any]] ?? [] {
                        guard let value = model["modelId"] as? String, Self.validModel(value), !options.contains(where: { $0.id == value }) else { continue }
                        options.append(.init(id: value, name: model["name"] as? String ?? value))
                    }
                    modelOptions = options
                }
                log("Connected to Gemini CLI")
                if let prompt = queuedPrompt { queuedPrompt = nil; sendGeminiTurn(prompt) }
                else {
                    status = "Ready for an instruction"
                    if !loadingHistory { saveGeminiTranscript() }
                }
            } else if id == "gemini-model" {
                activeModel = selectedModel.isEmpty ? geminiDefaultModel : selectedModel
                if let prompt = queuedPrompt { queuedPrompt = nil; sendGeminiTurn(prompt) }
            } else if id == geminiPromptID {
                geminiPromptID = nil; receivedResult = true
                let reason = result["stopReason"] as? String ?? "end_turn"
                guard reason == "end_turn" else {
                    geminiFailed("Gemini stopped: " + reason.replacingOccurrences(of: "_", with: " ")); saveGeminiTranscript(incomplete: true); return
                }
                let answer = geminiAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !answer.isEmpty {
                    replies.append(.init(instruction: pendingInstruction, markdown: answer, provider: agent)); index = replies.count - 1; hasUnreadReply = true
                }
                running = false; interrupted = false; resultFailed = false
                permissions = []; geminiPermissions = [:]; status = "Ready for your next instruction"
                if answer.isEmpty { error = "Gemini completed without a text response. You can send a follow-up." }
                saveGeminiTranscript(); flushProgress(); refreshChanges()
            }
            return
        }
        if method == "session/request_permission", let id = event["id"] {
            let key = String(describing: id)
            geminiPermissions[key] = id
            let tool = params["toolCall"] as? [String: Any] ?? [:]
            permissions.append(.init(id: key, tool: tool["title"] as? String ?? "Gemini tool", input: params))
            status = "Waiting for tool approval"
        } else if method == "session/update" {
            guard !geminiLoadingSession, running, let update = params["update"] as? [String: Any] else { return }
            switch update["sessionUpdate"] as? String {
            case "agent_message_chunk":
                if let content = update["content"] as? [String: Any], content["type"] as? String == "text" {
                    geminiAnswer += content["text"] as? String ?? ""
                }
            case "tool_call":
                // Text preceding a tool is progress, not the final answer.
                geminiAnswer = ""
                status = update["title"] as? String ?? "Gemini tool"; log(status)
            case "tool_call_update":
                if let title = update["title"] as? String { log(title) }
            case "plan": log("Gemini updated its plan")
            default: break
            }
        } else if let method, let id = event["id"] {
            transport?.send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unsupported client request: " + method]])
        }
    }
}
