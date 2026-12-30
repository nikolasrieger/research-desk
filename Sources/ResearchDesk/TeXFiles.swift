import Foundation

struct TeXDocumentSource: Codable, Hashable, Sendable {
    static let editableExtensions: Set<String> = Set(("tex ltx bib bst sty cls clo cfg def fd bbx cbx lbx ist tikz pgf dtx ins texi texinfo "
        + "txt md markdown rst csv tsv dat xml json yaml yml toml ini rc latexmkrc lua py sh pl r gnuplot svg eps ps asy mp mps pro xmp map enc "
        + "log aux bbl blg toc out lof lot idx ind ilg acn acr glg gls glo nlo nls alg table vrb snm nav").split(separator: " ").map(String.init)).union([""])

    var isCompilable: Bool { ["tex", "ltx"].contains(URL(fileURLWithPath: path).pathExtension.lowercased()) }

    static func decodeText(_ data: Data) throws -> String {
        guard data.count <= 15_000_000, !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw ResearchError.message("Choose a UTF-8 text file smaller than 15 MB.")
        }
        return text
    }

    var host = ""
    let path: String
    let root: String
    var isRemote: Bool { !host.isEmpty }
    var name: String { URL(fileURLWithPath: path).lastPathComponent }
    var identity: String { host + ":" + URL(fileURLWithPath: path).standardizedFileURL.path }
    var label: String { isRemote ? host + ":" + path : path }

    func validate() throws {
        guard path.hasPrefix("/"), root.hasPrefix("/"), FileBrowserIO.containsPath(path, in: root),
              Self.editableExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased()),
              !isRemote || (!host.hasPrefix("-") && host.range(of: #"^[a-zA-Z0-9._@-]+$"#, options: .regularExpression) != nil) else {
            throw ResearchError.message("Choose a LaTeX project text file inside the selected project folder.")
        }
    }
}

/// File-backed streams keep large transfers and compiler output out of pipes.
enum TeXProcess {
    static func run(_ executable: String, arguments: [String], input: Data? = nil, timeout: TimeInterval = 180, limit: Int = 200_000_000) throws -> Data {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ResearchDesk-TeX-IO-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let outputURL = folder.appendingPathComponent("stdout"), errorURL = folder.appendingPathComponent("stderr")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)
        let output = try FileHandle(forWritingTo: outputURL), errors = try FileHandle(forWritingTo: errorURL)
        var stdin: FileHandle?
        defer { try? output.close(); try? errors.close(); try? stdin?.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output; process.standardError = errors
        if let input {
            let url = folder.appendingPathComponent("stdin")
            try input.write(to: url)
            stdin = try FileHandle(forReadingFrom: url)
            process.standardInput = stdin
        } else { process.standardInput = FileHandle.nullDevice }
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            if Date() > deadline {
                process.terminate()
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
                throw ResearchError.message("TeX file transfer timed out. Check the SSH connection and try again.")
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard process.terminationStatus == 0 else {
            let data = try Data(contentsOf: errorURL)
            throw ResearchError.message(String(decoding: data.suffix(6000), as: UTF8.self))
        }
        guard (try outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= limit else {
            throw ResearchError.message("TeX inputs exceed the 200 MB transfer limit. Choose a smaller document folder.")
        }
        return try Data(contentsOf: outputURL)
    }
}

protocol TeXRemoteTransport: Sendable {
    func run(host: String, script: String, arguments: [String], input: Data?) throws -> Data
}

struct TeXSSHTransport: TeXRemoteTransport {
    func run(host: String, script: String, arguments: [String], input: Data?) throws -> Data {
        guard !host.hasPrefix("-"), host.range(of: #"^[a-zA-Z0-9._@-]+$"#, options: .regularExpression) != nil else {
            throw ResearchError.message("Invalid SSH host.")
        }
        let command = (["python3", "-c", script] + arguments).map(Command.shellQuote).joined(separator: " ")
        return try TeXProcess.run("/usr/bin/ssh", arguments: Command.sshArguments(host: host, command: command), input: input)
    }
}

struct TeXRemoteIO: Sendable {
    let transport: any TeXRemoteTransport
    init(transport: any TeXRemoteTransport = TeXSSHTransport()) { self.transport = transport }

    static let pathScript = #"""
import os,sys
root=os.path.realpath(os.path.expanduser(sys.argv[1]))
p=os.path.realpath(os.path.expanduser(sys.argv[2]))
if os.path.commonpath([root,p]) != root or not os.path.isfile(p):
    sys.exit('TeX source is unavailable or outside the project folder.')
"""#

    static let readScript = pathScript + "\n" + #"""
if os.path.getsize(p)>15000000: sys.exit('TeX source exceeds 15 MB.')
sys.stdout.buffer.write(open(p,'rb').read())
"""#

    // Includes project-local classes, bibliography, figures, fonts and data inputs.
    // Large research datasets and programming environments are not TeX dependencies.
    static let snapshotScript = pathScript + "\n" + #"""
import tarfile,io
extensions={'.tex','.bib','.bst','.sty','.cls','.clo','.cfg','.def','.fd','.bbx','.cbx','.lbx','.bbl','.ist','.gls','.acr','.acn','.alg','.tikz','.pgf','.eps','.ps','.pdf','.png','.jpg','.jpeg','.gif','.svg','.csv','.tsv','.dat','.txt','.ttf','.otf','.map','.enc','.tfm','.pfb','.pro','.xmp','.ltx','.dtx','.ins','.asy','.mp','.mps','.table','.vrb','.snm','.nav'}
ignored={'.git','.build','.venv','venv','node_modules','__pycache__','.next'}
files=[]; total=0
for current,dirs,names in os.walk(root,followlinks=False):
    dirs[:]=sorted(d for d in dirs if d not in ignored and not os.path.islink(os.path.join(current,d)))
    for name in sorted(names):
        path=os.path.join(current,name)
        ext=os.path.splitext(name)[1].lower()
        if ext not in extensions and ext!='': continue
        resolved=os.path.realpath(path)
        if os.path.commonpath([root,resolved])!=root or not os.path.isfile(resolved): continue
        if path==os.path.splitext(p)[0]+'.pdf': continue
        size=os.path.getsize(resolved)
        total+=size
        if total>200000000 or len(files)>=10000:
            sys.exit('TeX inputs exceed 200 MB or 10,000 files. Open the document from a smaller project folder.')
        files.append((resolved,os.path.relpath(path,root),size))
with tarfile.open(fileobj=sys.stdout.buffer,mode='w|gz',dereference=True) as archive:
    for resolved,relative,size in files:
        info=tarfile.TarInfo(relative); info.size=size; info.mode=0o600
        with open(resolved,'rb') as handle: archive.addfile(info,handle)
"""#

    static let writeScript = pathScript + "\n" + #"""
import json,tempfile,stat
payload=json.load(sys.stdin)
with open(p,'rb') as handle: current=handle.read()
if current!=payload['expected'].encode('utf-8'):
    sys.exit('The SSH file changed since it was opened. Your edits are still in the editor. Reopen the file to review the server version before saving.')
fd,temp=tempfile.mkstemp(prefix='.research-desk-tex-',dir=os.path.dirname(p))
try:
    with os.fdopen(fd,'wb') as handle:
        handle.write(payload['text'].encode('utf-8')); handle.flush(); os.fsync(handle.fileno())
    os.chmod(temp,stat.S_IMODE(os.stat(p).st_mode))
    os.replace(temp,p)
finally:
    if os.path.exists(temp): os.unlink(temp)
"""#

    func read(_ source: TeXDocumentSource) throws -> String {
        try source.validate()
        let data = try transport.run(host: source.host, script: Self.readScript, arguments: [source.root, source.path], input: nil)
        return try TeXDocumentSource.decodeText(data)
    }

    func write(_ source: TeXDocumentSource, text: String, expected: String) throws {
        try source.validate()
        let payload = try JSONSerialization.data(withJSONObject: ["text": text, "expected": expected])
        _ = try transport.run(host: source.host, script: Self.writeScript, arguments: [source.root, source.path], input: payload)
    }

    func snapshot(_ source: TeXDocumentSource, to folder: URL) throws -> URL {
        try source.validate()
        if !source.isRemote { return try localSnapshot(source, to: folder) }
        let data = try transport.run(host: source.host, script: Self.snapshotScript, arguments: [source.root, source.path], input: nil)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let archive = folder.appendingPathComponent("inputs.tgz")
        try data.write(to: archive)
        defer { try? FileManager.default.removeItem(at: archive) }
        _ = try TeXProcess.run("/usr/bin/tar", arguments: ["-xzf", archive.path, "--no-same-owner", "--no-same-permissions", "-C", folder.path])
        let relative = String(URL(fileURLWithPath: source.path).standardizedFileURL.path.dropFirst(URL(fileURLWithPath: source.root).standardizedFileURL.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return folder.appendingPathComponent(relative)
    }
    private func localSnapshot(_ source: TeXDocumentSource, to folder: URL) throws -> URL {
        let manager = FileManager.default
        let root = URL(fileURLWithPath: source.root).standardizedFileURL
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let extensions = Set("tex bib bst sty cls clo cfg def fd bbx cbx lbx bbl ist gls acr acn alg tikz pgf eps ps pdf png jpg jpeg gif svg csv tsv dat txt ttf otf map enc tfm pfb pro xmp ltx dtx ins asy mp mps table vrb snm nav".split(separator: " ").map(String.init))
        let ignored: Set<String> = [".git", ".build", ".venv", "venv", "node_modules", "__pycache__", ".next"]
        guard let enumerator = manager.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey], options: [], errorHandler: { _, _ in false }) else {
            throw ResearchError.message("Could not read the TeX project folder.")
        }
        var total = 0, count = 0
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
            if values.isDirectory == true {
                if ignored.contains(url.lastPathComponent) || values.isSymbolicLink == true { enumerator.skipDescendants() }
                continue
            }
            guard url.pathExtension.isEmpty || extensions.contains(url.pathExtension.lowercased()),
                  FileBrowserIO.containsPath(url.resolvingSymlinksInPath().path, in: root.resolvingSymlinksInPath().path),
                  try url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            total += values.fileSize ?? 0; count += 1
            guard total <= 200_000_000, count <= 10_000 else { throw ResearchError.message("TeX inputs exceed 200 MB or 10,000 files. Open the document from a smaller project folder.") }
            let relative = String(url.path.dropFirst(root.path == "/" ? 1 : root.path.count + 1))
            let target = folder.appendingPathComponent(relative)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.copyItem(at: url.resolvingSymlinksInPath(), to: target)
        }
        let relative = String(URL(fileURLWithPath: source.path).standardizedFileURL.path.dropFirst(root.path == "/" ? 1 : root.path.count + 1))
        return folder.appendingPathComponent(relative)
    }

}
