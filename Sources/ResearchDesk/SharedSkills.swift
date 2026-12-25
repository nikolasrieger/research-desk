import SwiftUI
import UniformTypeIdentifiers

private struct SharedSkill: Identifiable, Sendable {
    let id: UUID
    let name: String
    let instructions: String
    let files: [String]
    let directory: URL

    var archive: URL { directory.appendingPathComponent("bundle.zip") }

    init(directory: URL) throws {
        guard let id = UUID(uuidString: directory.lastPathComponent) else {
            throw ResearchError.message("Invalid skill folder.")
        }
        let content = directory.appendingPathComponent("content")
        let instructions = try String(contentsOf: content.appendingPathComponent("SKILL.md"), encoding: .utf8)
        let declaredName = instructions.split(whereSeparator: \.isNewline)
            .prefix(30).first { $0.hasPrefix("name:") }
            .map { $0.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines) }
        let manifest = try Data(contentsOf: directory.appendingPathComponent("files.json"))
        self.id = id
        self.name = declaredName.flatMap { $0.isEmpty ? nil : $0 } ?? "Imported skill"
        self.instructions = instructions
        self.files = try JSONDecoder().decode([String].self, from: manifest)
        self.directory = directory
    }
}

private enum SharedSkillBundles {
    static var root: URL {
        WorkspaceStorage.fileURL.deletingLastPathComponent().appendingPathComponent("SharedSkills", isDirectory: true)
    }

    static func list() -> [SharedSkill] {
        let directories = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return directories.compactMap { try? SharedSkill(directory: $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func importZIP(_ source: URL) throws {
        let manager = FileManager.default
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let bytes = try input.read(upToCount: 20_000_001) ?? Data()
        guard bytes.count <= 20_000_000 else {
            throw ResearchError.message("Skill ZIPs are limited to 20 MB.")
        }
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staging = root.appendingPathComponent(".import-" + UUID().uuidString)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        let archive = staging.appendingPathComponent("bundle.zip")
        try bytes.write(to: archive, options: .atomic)
        let content = staging.appendingPathComponent("content")
        let (output, error, status) = Command.run("/usr/bin/env", ["python3", "-I", "-c", extractor, archive.path, content.path], timeout: 30)
        guard status == 0 else { throw ResearchError.message(error.isEmpty ? "Could not read the ZIP." : error) }
        let files = try JSONDecoder().decode([String].self, from: Data(output.utf8))
        let instructions = try String(contentsOf: content.appendingPathComponent("SKILL.md"), encoding: .utf8)
        guard !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ResearchError.message("SKILL.md is empty.")
        }
        try JSONEncoder().encode(files).write(to: staging.appendingPathComponent("files.json"), options: .atomic)
        try manager.moveItem(at: staging, to: root.appendingPathComponent(UUID().uuidString))
    }

    static func stage(_ skill: SharedSkill, project: Project) throws -> String {
        if !project.isRemote { return skill.directory.appendingPathComponent("content").path }
        let archive = try Data(contentsOf: skill.archive)
        guard archive.count <= 20_000_000 else { throw ResearchError.message("Skill ZIPs are limited to 20 MB.") }
        // Pass ZIP bytes through stdin so bundle paths and contents remain data.
        let (executable, args) = try WorkspaceTransfer.command(project.host, ["python3", "-I", "-c", extractor, "-"])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let inputURL = scratch.appendingPathComponent("in.zip")
        let outputURL = scratch.appendingPathComponent("out")
        guard FileManager.default.createFile(atPath: inputURL.path, contents: archive, attributes: [.posixPermissions: 0o600]),
              FileManager.default.createFile(atPath: outputURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let input = try FileHandle(forReadingFrom: inputURL)
        defer { try? input.close() }
        // Write stdout to a file, not a pipe: with ControlPersist a newly started
        // SSH master inherits the pipe and keeps it open, so a pipe read never ends.
        let output = try FileHandle(forWritingTo: outputURL)
        defer { try? output.close() }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        if finished.wait(timeout: .now() + 60) == .timedOut {
            process.terminate()
            throw ResearchError.message("Staging the skill on \(project.host) timed out. Check the SSH connection (use SSH login if it expired).")
        }
        let result = (try? Data(contentsOf: outputURL)) ?? Data()
        guard process.terminationStatus == 0,
              let path = try? JSONDecoder().decode(String.self, from: result), path.hasPrefix("/") else {
            throw ResearchError.message("Could not stage the skill on \(project.host). Check SSH access and Python 3.")
        }
        return path
    }

    private static let extractor = #"""
import io, json, os, pathlib, shutil, stat, sys, tempfile, zipfile

STAGED = sys.argv[1] == "-"
root = None
try:
    if STAGED:
        data = sys.stdin.buffer.read(20000001)
        if len(data) > 20000000: raise ValueError("Skill ZIPs are limited to 20 MB.")
        archive = io.BytesIO(data)
        root = pathlib.Path(tempfile.mkdtemp(prefix="research-desk-skill-"))
    else:
        archive = sys.argv[1]
        root = pathlib.Path(sys.argv[2])
        root.mkdir(mode=0o700)
    with zipfile.ZipFile(archive) as bundle:
        names = bundle.infolist()
        if len(names) > 500 or sum(i.file_size for i in names) > 50000000:
            raise ValueError("The expanded skill exceeds 50 MB or 500 entries.")
        files = []
        for item in names:
            name = pathlib.PurePosixPath(item.filename)
            kind = stat.S_IFMT(item.external_attr >> 16)
            if name.is_absolute() or ".." in name.parts or "\\" in item.filename or kind not in (0, stat.S_IFREG, stat.S_IFDIR):
                raise ValueError("The skill contains an unsafe path or file type.")
            if not item.is_dir() and name.parts[0] != "__MACOSX" and name.name != ".DS_Store":
                files.append((name, item))
        skill_files = [name for name, _ in files if name.name == "SKILL.md" and len(name.parts) <= 2]
        if len(skill_files) != 1:
            raise ValueError("The ZIP must contain one SKILL.md at its root or in one enclosing folder.")
        prefix = skill_files[0].parent
        written = []
        for name, item in files:
            try: relative = name.relative_to(prefix)
            except ValueError: raise ValueError("All files must sit inside the skill folder.")
            if relative.as_posix() == "SKILL.md" and item.file_size > 128000:
                raise ValueError("SKILL.md is limited to 128 KB.")
            destination = root / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            with bundle.open(item) as source, destination.open("xb") as output:
                shutil.copyfileobj(source, output)
            os.chmod(destination, 0o600 | (item.external_attr >> 16 & 0o100))
            written.append(relative.as_posix())
    print(json.dumps(str(root) if STAGED else sorted(written)))
except Exception as error:
    if STAGED and root is not None: shutil.rmtree(root, ignore_errors=True)
    sys.exit(str(error))
"""#
}

struct SharedSkillsPane: View {
    @Environment(\.dismiss) private var dismiss
    let project: Project?
    let onAttach: ((BriefAttachment, String) -> Void)?
    @State private var skills: [SharedSkill] = []
    @State private var selection: UUID?
    @State private var target = ""
    @State private var busy = false
    @State private var error = ""
    @State private var preview = false

    init(project: Project? = nil, onAttach: ((BriefAttachment, String) -> Void)? = nil) {
        self.project = project
        self.onAttach = onAttach
    }

    private var selected: SharedSkill? { skills.first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 0) {
            DeskSettingsHeader(title: onAttach == nil ? "Shared skills" : "Choose a skill",
                               subtitle: "Reusable instructions for your agents", symbol: "sparkle", busy: busy, dismiss: { dismiss() }) {
                if busy { ProgressView().controlSize(.small) }
                Button("Import ZIP…", systemImage: "plus", action: chooseZIP)
                    .buttonStyle(DeskButtonStyle(compact: true)).disabled(busy)
            }
            Divider().overlay(DeskStyle.edge)
            DeskSettingsContent(maximumHeight: 580) {
                VStack(alignment: .leading, spacing: 16) {
                    if !error.isEmpty { DeskErrorBanner(message: error, title: "Skills", onDismiss: { error = "" }) }
                    if skills.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "square.stack").font(.title2)
                            Text("Import a skill ZIP to get started.").font(DeskTypography.control)
                        }
                        .foregroundStyle(DeskStyle.muted)
                        .frame(maxWidth: .infinity).padding(.vertical, 32)
                    } else {
                        DeskSettingsContent(maximumHeight: 210) {
                            VStack(spacing: 4) {
                                ForEach(skills) { skill in
                                    let isSelected = selection == skill.id
                                    Button {
                                        selection = skill.id
                                        preview = false
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: "doc.text").foregroundStyle(DeskStyle.muted)
                                                .frame(width: 28, height: 28)
                                                .background(DeskStyle.raised, in: RoundedRectangle(cornerRadius: 8))
                                            Text(skill.name).font(DeskTypography.controlLabel).lineLimit(1)
                                            Spacer(minLength: 6)
                                            if isSelected { Image(systemName: "checkmark.circle.fill").foregroundStyle(DeskStyle.controlTint) }
                                        }
                                        .padding(9).contentShape(Rectangle())
                                        .background(isSelected ? DeskStyle.controlTint.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: DeskRadius.control))
                                    }.buttonStyle(DeskSidebarRowStyle(selected: isSelected)).accessibilityAddTraits(isSelected ? .isSelected : [])
                                }
                            }.padding(5)
                        }
                        .background(DeskStyle.surface, in: RoundedRectangle(cornerRadius: DeskRadius.card))
                        .overlay(RoundedRectangle(cornerRadius: DeskRadius.card).strokeBorder(DeskStyle.edge, lineWidth: 0.5))
                        if let skill = selected {
                            DisclosureGroup("Preview instructions", isExpanded: $preview) {
                                DeskSettingsContent(maximumHeight: 240) {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text(skill.files.joined(separator: " · "))
                                            .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                                        // Rendering a whole 80 KB SKILL.md as one selectable Text inside
                                        // measured, nested scroll views stalls layout on the main thread.
                                        let excerpt = String(skill.instructions.prefix(4000))
                                        Text(excerpt + (skill.instructions.count > 4000 ? "\n\n… (preview truncated; the full text is attached)" : ""))
                                            .font(DeskTypography.code)
                                    }
                                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                }
                                .background(DeskStyle.surface, in: RoundedRectangle(cornerRadius: DeskRadius.control))
                            }.font(DeskTypography.control)
                                .padding(12)
                                .background(DeskStyle.surface, in: RoundedRectangle(cornerRadius: DeskRadius.card))
                                .overlay(RoundedRectangle(cornerRadius: DeskRadius.card).strokeBorder(DeskStyle.edge, lineWidth: 0.5))
                        }
                    }
                    if let project, let onAttach {
                        TextField("Target file or folder (optional)", text: $target)
                            .textFieldStyle(DeskFieldStyle()).disabled(busy)
                        HStack {
                            if project.isRemote {
                                Text("Copies to " + project.host)
                                    .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                            }
                            Spacer()
                            Button("Attach to draft") { attach(project, onAttach: onAttach) }
                                .buttonStyle(DeskButtonStyle(prominent: true)).disabled(selected == nil || busy)
                        }
                    }
                }.padding(24)
            }
        }
        .deskSettingsSheet(width: 560)
        .interactiveDismissDisabled(busy)
        .onAppear { reload() }
    }

    private func reload() {
        skills = SharedSkillBundles.list()
        if selected == nil { selection = skills.first?.id }
    }

    private func chooseZIP() {
        let panel = DeskOpenPanel()
        panel.allowedContentTypes = [.zip]
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            busy = true; error = ""
            Task {
                defer { busy = false }
                do {
                    try await Task.detached { try SharedSkillBundles.importZIP(url) }.value
                    reload()
                } catch { self.error = error.localizedDescription }
            }
        }
    }

    private func attach(_ project: Project, onAttach: @escaping (BriefAttachment, String) -> Void) {
        guard let skill = selected else { return }
        let target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        busy = true; error = ""
        Task {
            defer { busy = false }
            do {
                let path = try await Task.detached { try SharedSkillBundles.stage(skill, project: project) }.value
                let context = """
                The user explicitly selected the shared skill \(skill.name) for this request.
                Its bundle is available on this machine at \(Command.shellQuote(path)). Resolve supporting files from that exact directory and do not search other folders for copies. If this is cite-verify, use citecheck.py from this directory. Start with a read-only check. Show proposed edits and wait for the user's approval before applying them or passing --write. Normal tool approvals still apply.

                Skill instructions:
                \(skill.instructions)
                """
                onAttach(BriefAttachment(label: "Skill: " + skill.name, text: context), target)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
