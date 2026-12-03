import SwiftUI

enum WorkspaceTransfer {
    struct Plan: Decodable, Sendable {
        let files: Int
        let bytes: Int64
        let skipped: [String]
        let skippedCount: Int
        let digest: String
        let largeFiles: [String]
    }

    static func command(_ host: String, _ args: [String]) throws -> (String, [String]) {
        if host.isEmpty { return ("/usr/bin/env", args) }
        guard !host.hasPrefix("-"), host.range(of: #"^[a-zA-Z0-9._@-]+$"#, options: .regularExpression) != nil else {
            throw ResearchError.message("Invalid SSH host.")
        }
        return ("/usr/bin/ssh", Command.sshArguments(host: host, command: args.map(Command.shellQuote).joined(separator: " ")))
    }

    static func preview(source: Project, destination: Project, limit: Int, includeGit: Bool, includeLarge: Set<String>) throws -> Plan {
        try checkLocations(source, destination)
        let (exe, args) = try command(source.host, arguments("preview", source.path, limit, includeGit) + [try encodedPaths(includeLarge)])
        let (output, error, status) = Command.run(exe, args, timeout: 120, maxOutput: 2_000_000)
        guard status == 0 else { throw ResearchError.message(error.isEmpty ? "Could not scan the source." : error) }
        return try JSONDecoder().decode(Plan.self, from: Data(output.utf8))
    }

    private static func checkLocations(_ source: Project, _ destination: Project) throws {
        let (exe, args) = try command(destination.host, arguments("check", destination.path, 0, false)
            + [source.host == destination.host ? source.path : ""])
        let (_, error, status) = Command.run(exe, args, timeout: 30)
        guard status == 0 else { throw ResearchError.message(error.isEmpty ? "Destination is unavailable." : error) }
    }

    static func copy(source: Project, destination: Project, limit: Int, includeGit: Bool, includeLarge: Set<String>, plan: Plan) throws {
        try checkLocations(source, destination)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = directory.appendingPathComponent("workspace.tar")
        let errors = directory.appendingPathComponent("stderr")
        guard FileManager.default.createFile(atPath: archive.path, contents: nil),
              FileManager.default.createFile(atPath: errors.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let output = try FileHandle(forWritingTo: archive)
        defer { try? output.close() }
        try transfer(source.host, arguments("pack", source.path, limit, includeGit) + [try encodedPaths(includeLarge), plan.digest], output: output, errors: errors)
        let input = try FileHandle(forReadingFrom: archive)
        defer { try? input.close() }
        try transfer(destination.host, arguments("unpack", destination.path, limit, includeGit) + [String(plan.files)], input: input, errors: errors)
    }

    private static func transfer(_ host: String, _ args: [String], input: FileHandle? = nil, output: FileHandle? = nil, errors: URL) throws {
        let (executable, arguments) = try command(host, args)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let errorHandle = try FileHandle(forWritingTo: errors)
        defer { try? errorHandle.close() }
        try errorHandle.truncate(atOffset: 0)
        process.standardError = errorHandle
        process.standardInput = input ?? FileHandle.nullDevice
        process.standardOutput = output ?? FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let data = (try? errorHandle.offset()) ?? 0
            let reader = try FileHandle(forReadingFrom: errors)
            defer { try? reader.close() }
            try reader.seek(toOffset: data > 4096 ? data - 4096 : 0)
            let message = String(decoding: (try? reader.readToEnd()) ?? Data(), as: UTF8.self)
            throw ResearchError.message(message.isEmpty ? "Workspace transfer failed." : message)
        }
    }

    private static func encodedPaths(_ paths: Set<String>) throws -> String {
        String(decoding: try JSONEncoder().encode(paths.sorted()), as: UTF8.self)
    }

    private static func arguments(_ mode: String, _ path: String, _ limit: Int, _ includeGit: Bool) -> [String] {
        ["python3", "-c", script, mode, path, String(limit), includeGit ? "yes" : "no"]
    }

    static let script = #"""
import hashlib, json, os, pathlib, shutil, stat, sys, tarfile, tempfile

mode, path, limit, git = sys.argv[1:5]
path = os.path.abspath(path)
limit = int(limit) * 1000000
include_large = set(json.loads(sys.argv[5])) if mode in ("preview", "pack") else set()

def check_destination(source=""):
    if os.path.lexists(path):
        raise ValueError("Destination already exists. Choose a new folder path.")
    parent = os.path.dirname(path)
    if not os.path.isdir(parent):
        raise ValueError("Destination parent folder does not exist.")
    if source and os.path.commonpath([os.path.realpath(path), os.path.realpath(source)]) == os.path.realpath(source):
        raise ValueError("Choose a destination outside the source folder.")

def fail(error):
    raise error

def scan():
    if not os.path.isdir(path):
        raise ValueError("Source folder does not exist.")
    entries, skipped, large_files = [], [], []
    excluded_dirs = {".venv", "venv", "node_modules", "__pycache__", ".cache"}
    for base, dirs, files in os.walk(path, followlinks=False, onerror=fail):
        dirs.sort()
        for name in list(dirs):
            item = os.path.join(base, name)
            rel = os.path.relpath(item, path)
            if os.path.islink(item) or name in excluded_dirs or (name == ".git" and git != "yes"):
                dirs.remove(name)
                skipped.append(rel + "/")
            else:
                entries.append((rel, None, None))
        for name in sorted(files):
            item = os.path.join(base, name)
            rel = os.path.relpath(item, path)
            info = os.lstat(item)
            excluded = (not stat.S_ISREG(info.st_mode) or name == ".env" or
                        name.startswith(".env.") or name == ".git")
            too_large = info.st_size > limit and rel not in include_large
            if too_large and not excluded:
                large_files.append(rel)
            skip = excluded or too_large
            if skip:
                if git == "yes" and (rel == ".git" or rel.startswith(".git/")):
                    raise ValueError("Git history cannot be copied intact. Increase the limit or turn off Git history.")
                skipped.append(rel)
            else:
                entries.append((rel, info.st_size, info.st_mtime_ns))
    digest = hashlib.sha256(json.dumps([entries, skipped]).encode()).hexdigest()
    return entries, skipped, digest, large_files

def unpack():
    check_destination()
    parent = os.path.dirname(path)
    stage = tempfile.mkdtemp(prefix=".research-desk-", dir=parent)
    reserved = False
    try:
        count = 0
        with tarfile.open(fileobj=sys.stdin.buffer, mode="r|") as archive:
            for item in archive:
                parts = pathlib.PurePosixPath(item.name)
                if parts.is_absolute() or ".." in parts.parts or not parts.parts:
                    raise ValueError("Unsafe archive path.")
                output = os.path.join(stage, *parts.parts)
                if item.isdir():
                    os.makedirs(output, exist_ok=True)
                elif item.isfile():
                    os.makedirs(os.path.dirname(output), exist_ok=True)
                    with archive.extractfile(item) as source, open(output, "xb") as target:
                        shutil.copyfileobj(source, target)
                    if os.path.getsize(output) != item.size:
                        raise ValueError("Incomplete file transfer.")
                    os.chmod(output, item.mode & 0o777)
                    os.utime(output, (item.mtime, item.mtime))
                    count += 1
                else:
                    raise ValueError("Unsupported archive entry.")
        if count != int(sys.argv[5]):
            raise ValueError("Transfer did not contain the expected files.")
        os.mkdir(path, 0o700)
        reserved = True
        os.rename(stage, path)
        reserved = False
    finally:
        if reserved: os.rmdir(path)
        if os.path.exists(stage): shutil.rmtree(stage)

try:
    if mode == "check":
        check_destination(sys.argv[5])
    elif mode == "unpack":
        unpack()
    else:
        entries, skipped, digest, large_files = scan()
        if mode == "preview":
            print(json.dumps(dict(files=sum(size is not None for _, size, _ in entries),
                bytes=sum(size or 0 for _, size, _ in entries), skipped=skipped[:200],
                skippedCount=len(skipped), digest=digest, largeFiles=large_files[:200])))
        elif mode == "pack":
            if digest != sys.argv[6]:
                raise ValueError("Source changed since the preview. Scan it again.")
            with tarfile.open(fileobj=sys.stdout.buffer, mode="w|") as archive:
                for rel, size, modified in entries:
                    source = os.path.join(path, rel)
                    info = os.lstat(source)
                    if size is None:
                        if not stat.S_ISDIR(info.st_mode): raise ValueError("Source folder changed.")
                    elif not stat.S_ISREG(info.st_mode) or (info.st_size, info.st_mtime_ns) != (size, modified):
                        raise ValueError("Source file changed. Scan again.")
                    archive.add(source, arcname=rel, recursive=False)
                if scan()[2] != digest:
                    raise ValueError("Source changed during transfer. Scan again.")
except (OSError, ValueError, tarfile.TarError) as error:
    sys.exit(str(error))
"""#
}

struct WorkspaceMovePane: View {
    @Environment(\.dismiss) private var dismiss
    let source: Project
    @ObservedObject var model: DeskModel
    @State private var host = ""
    @State private var path = ""
    @State private var limit = "50"
    @State private var includeGit = false
    @State private var includedLargeFiles: Set<String> = []
    @State private var reviewNeeded = false
    @State private var plan: WorkspaceTransfer.Plan?
    @State private var operation = ""
    @State private var error = ""

    private var destination: Project {
        var project = source
        project.host = host
        project.path = URL(fileURLWithPath: path.trimmingCharacters(in: .whitespacesAndNewlines)).standardizedFileURL.path
        return project
    }
    private var valid: Bool {
        path.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") && (Int(limit) ?? 0) > 0
    }
    private var hosts: [String] {
        Array(Set(SSHHosts.configured() + model.projects.map(\.host)).subtracting([""])).sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Move \(source.name)").font(DeskTypography.detailTitle)
            Group {
                Picker("Destination", selection: $host) {
                    Text("This Mac").tag("")
                    ForEach(hosts, id: \.self) { Text($0).tag($0) }
                }.onChange(of: host) { _, _ in path = ""; plan = nil; error = "" }
                TextField("Full destination folder path", text: $path)
                    .textFieldStyle(DeskFieldStyle()).onChange(of: path) { _, _ in plan = nil }
                HStack {
                    Text("Skip individual files larger than")
                    TextField("50", text: $limit).frame(width: 65).onChange(of: limit) { _, _ in plan = nil }
                    Text("MB")
                }
                Toggle("Include Git history", isOn: $includeGit).onChange(of: includeGit) { _, _ in plan = nil }
            }.disabled(!operation.isEmpty)
            Text("Skips symbolic links, common caches, virtual environments, and .env files.")
                .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
            if let plan {
                Text("\(plan.files.formatted()) files · \(ByteCountFormatter.string(fromByteCount: plan.bytes, countStyle: .file)) · \(plan.skippedCount) skipped")
                    .font(DeskTypography.controlLabel)
                if !plan.skipped.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(plan.skipped.enumerated()), id: \.offset) { _, item in
                                if plan.largeFiles.contains(item) {
                                    Toggle("Include " + item, isOn: Binding(
                                        get: { includedLargeFiles.contains(item) },
                                        set: { included in
                                            if included { includedLargeFiles.insert(item) }
                                            else { includedLargeFiles.remove(item) }
                                            reviewNeeded = true
                                        }
                                    )).toggleStyle(.checkbox).font(DeskTypography.code)
                                } else {
                                    Text(item).font(DeskTypography.code).textSelection(.enabled)
                                }
                            }
                            if plan.skippedCount > plan.skipped.count { Text("Showing the first \(plan.skipped.count) excluded paths.") }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 140)
                }
                if !includedLargeFiles.isEmpty {
                    Button("Clear large-file exceptions") {
                        includedLargeFiles.removeAll()
                        reviewNeeded = true
                    }
                }
                if reviewNeeded {
                    Text("Review the transfer again to apply the selected exceptions.")
                        .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                }
                Text("After the copy, Research Desk will switch this workspace to the destination. The source folder will stay on its machine.")
                    .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
            }
            if !error.isEmpty { DeskErrorBanner(message: error, title: "Workspace move") }
            if !operation.isEmpty {
                HStack { ProgressView().controlSize(.small); Text(operation) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.disabled(!operation.isEmpty)
                Button("Preview transfer") { run(move: false) }.disabled(!valid || !operation.isEmpty)
                Button("Copy and switch") { run(move: true) }
                    .buttonStyle(DeskButtonStyle(prominent: true))
                    .disabled(plan == nil || reviewNeeded || !valid || !operation.isEmpty)
            }
        }
        .padding(24).frame(width: 600)
        .disabled(!operation.isEmpty)
        .interactiveDismissDisabled(!operation.isEmpty)
    }

    private func run(move: Bool) {
        let target = destination, source = source, includeGit = includeGit
        guard let limit = Int(limit) else { return }
        let reviewedPlan = plan
        let includeLarge = includedLargeFiles
        do { try model.checkWorkspaceMove(source, to: target) }
        catch { self.error = error.localizedDescription; return }
        error = ""
        operation = move ? "Copying workspace…" : "Scanning files…"
        Task {
            defer { operation = "" }
            do {
                if move, let reviewedPlan {
                    try await Task.detached { try WorkspaceTransfer.copy(source: source, destination: target, limit: limit, includeGit: includeGit, includeLarge: includeLarge, plan: reviewedPlan) }.value
                    do { try model.completeWorkspaceMove(source, to: target) }
                    catch { throw ResearchError.message("The copy was saved at \(target.path), but Research Desk could not switch: \(error.localizedDescription)") }
                    dismiss()
                } else {
                    plan = try await Task.detached { try WorkspaceTransfer.preview(source: source, destination: target, limit: limit, includeGit: includeGit, includeLarge: includeLarge) }.value
                    reviewNeeded = false
                }
            } catch {
                plan = nil
                self.error = error.localizedDescription
            }
        }
    }
}
