import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers

struct TeXBuildResult: Sendable {
    let pdf: Data?
    let log: String
    var warnings: [String] = []
}

enum TeXCompiler {
    static let directories = ["/Library/TeX/texbin", "/opt/homebrew/bin", "/usr/local/bin"]
        + (ProcessInfo.processInfo.environment["PATH"] ?? "").components(separatedBy: ":")

    static func executable(in directories: [String]) -> URL? {
        tool("latexmk", in: directories) ?? tool("pdflatex", in: directories)
    }

    static func tool(_ name: String, in directories: [String] = directories) -> URL? {
        for directory in directories {
            let url = URL(fileURLWithPath: directory).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    static func requiresPostScript(_ text: String) -> Bool {
        let source = text.replacingOccurrences(of: #"(?m)(?<!\\)%.*$"#, with: "", options: .regularExpression)
        guard let regex = try? NSRegularExpression(pattern: #"\\(?:usepackage|RequirePackage)\s*(?:\[[^\]]*\])?\s*\{([^}]+)\}"#) else { return false }
        let ns = source as NSString
        return regex.matches(in: source, range: NSRange(location: 0, length: ns.length)).contains { match in
            ns.substring(with: match.range(at: 1)).components(separatedBy: ",").contains {
                let package = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return ["tree-dvips", "pstricks", "pstricks-add", "psfrag"].contains(package) || package.hasPrefix("pst-")
            }
        }
    }

    static func failureSummary(_ log: String, status: Int32? = nil) -> String {
        if let regex = try? NSRegularExpression(pattern: #"File [`']([^`'\r\n]+)' not found"#),
           let match = regex.firstMatch(in: log, range: NSRange(location: 0, length: (log as NSString).length)) {
            let name = (log as NSString).substring(with: match.range(at: 1))
            let package = ["lingmacros.sty", "tree-dvips.sty"].contains(name) ? " Install the TeX Live package tree-dvips." : " Install the TeX Live package that provides this file."
            return "Missing LaTeX file: \(name)." + package
        }
        if let regex = try? NSRegularExpression(pattern: #"(?m)^.*?:([0-9]+): (.+)$"#),
           let match = regex.firstMatch(in: log, range: NSRange(location: 0, length: (log as NSString).length)) {
            let ns = log as NSString
            return "Line \(ns.substring(with: match.range(at: 1))): \(ns.substring(with: match.range(at: 2)))"
        }
        if let line = log.components(separatedBy: .newlines).first(where: { $0.hasPrefix("!") && !$0.hasPrefix("!  ==>") }) {
            return String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        if log.contains("No pages of output") { return "LaTeX produced no PDF pages. Check that the document contains printable content." }
        if let status { return "The local compiler exited with status \(status). See the complete output below." }
        return "LaTeX did not produce a readable PDF. See the complete output below."
    }

    static func referenceWarnings(latexLog: String, bibliographyLog: String) -> [String] {
        let missing = TeXCitations.matches(#"I didn't find a database entry for "([^"]+)""#, in: bibliographyLog)
        let undefined = TeXCitations.matches(#"Citation [`']([^`']+)'\s+(?:on page\s+\S+\s+)?undefined"#, in: latexLog)
        let keys = Array(Set(missing + undefined)).sorted()
        guard !keys.isEmpty else { return [] }
        return ["Unresolved citations: " + keys.joined(separator: ", ") + ". Check that each key has an entry in the document's bibliography."]
    }

    private static func readLog(_ url: URL) -> String {
        (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    private static func run(_ executable: URL, arguments: [String], directory: URL, output: FileHandle,
                            logURL: URL, progress: (@Sendable (String) async -> Void)?,
                            searchDirectory: URL? = nil) async throws -> Int32 {
        try output.write(contentsOf: Data("\n— \(executable.lastPathComponent) —\n".utf8))
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = directories.joined(separator: ":")
        if let searchDirectory {
            for key in ["BIBINPUTS", "BSTINPUTS"] {
                environment[key] = searchDirectory.path + "//:" + (environment[key] ?? "")
            }
        }
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output; process.standardError = output
        try process.run()
        let deadline = Date().addingTimeInterval(120)
        var previousLog = ""
        while process.isRunning {
            if let progress {
                let current = readLog(logURL)
                if current != previousLog { previousLog = current; await progress(current) }
            }
            if Task.isCancelled || Date() > deadline {
                process.terminate()
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
                throw ResearchError.message("Compilation cancelled or exceeded the two-minute time limit.")
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return process.terminationStatus
    }

    private static func prepareAuxiliaryFolders(sourceDirectory: URL, output: URL, text: String) throws {
        // Only include commands need matching auxiliary subfolders; never enumerate the workspace.
        var pending: [(URL, String)] = [(sourceDirectory, text)]
        var seen: Set<String> = []
        let pattern = #"\\(include|input|subfile)\s*\{([^}]+)\}"#
        let regex = try NSRegularExpression(pattern: pattern)
        while let (directory, contents) = pending.popLast() {
            let clean = contents.replacingOccurrences(of: #"(?m)(?<!\\)%.*$"#, with: "", options: .regularExpression)
            let source = clean as NSString
            for match in regex.matches(in: clean, range: NSRange(location: 0, length: source.length)) {
                let command = source.substring(with: match.range(at: 1))
                let name = source.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                guard !name.contains("\\") else { continue }
                if command == "include" {
                    let relative = URL(fileURLWithPath: name, relativeTo: URL(fileURLWithPath: "/")).deletingLastPathComponent().path
                    let target = output.appendingPathComponent(String(relative.dropFirst()))
                    if FileBrowserIO.containsPath(target.standardizedFileURL.path, in: output.path) {
                        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                    }
                }
                var url = directory.appendingPathComponent(name)
                if url.pathExtension.isEmpty { url.appendPathExtension("tex") }
                guard seen.insert(url.standardizedFileURL.path).inserted,
                      let nested = try? String(contentsOf: url, encoding: .utf8) else { continue }
                pending.append((directory, nested))
            }
        }
    }

    static func compile(_ source: URL, compiler: URL? = nil, bibtex: URL? = nil,
                        progress: (@Sendable (String) async -> Void)? = nil) async throws -> TeXBuildResult {
        let text = try String(contentsOf: source, encoding: .utf8)
        let postScript = requiresPostScript(text)
        guard let executable = postScript ? tool("latex") : (compiler ?? executable(in: directories)) else {
            return TeXBuildResult(pdf: nil, log: "No local LaTeX compiler found. Install BasicTeX or MacTeX, then compile again.")
        }
        let dvips = postScript ? tool("dvips") : nil
        let ghostscript = postScript ? tool("gs") : nil
        if postScript && (dvips == nil || ghostscript == nil) {
            return TeXBuildResult(pdf: nil, log: "This document uses PostScript diagrams. Local compilation requires latex, dvips, and Ghostscript. Install Ghostscript with brew install ghostscript, then compile again.")
        }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("ResearchDesk-TeX-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: output) }
        let directory = source.deletingLastPathComponent()
        try prepareAuxiliaryFolders(sourceDirectory: directory, output: output, text: text)
        let logURL = output.appendingPathComponent("build-output.txt")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: logURL)
        defer { try? logHandle.close() }
        let base = source.deletingPathExtension().lastPathComponent
        func collectedLog() -> String {
            var log = readLog(logURL)
            let transcript = readLog(output.appendingPathComponent(base + ".log"))
            if !transcript.isEmpty {
                log += "\nFull LaTeX transcript:\n" + transcript
            }
            let bibliographyLog = readLog(output.appendingPathComponent(base + ".blg"))
            if !bibliographyLog.isEmpty { log += "\nBibTeX transcript:\n" + bibliographyLog }
            return log
        }
        func failed(_ status: Int32) -> TeXBuildResult {
            let log = collectedLog()
            return TeXBuildResult(pdf: nil, log: failureSummary(log, status: status) + "\n\n" + log)
        }
        do {
            let managed = executable.lastPathComponent == "latexmk"
            let arguments = (managed ? ["-pdf", "-bibtex"] : []) + ["-no-shell-escape", "-interaction=nonstopmode", "-halt-on-error", "-file-line-error", "-output-directory=\(output.path)", source.path]
            let firstStatus = try await run(executable, arguments: arguments, directory: directory, output: logHandle, logURL: logURL, progress: progress)
            if firstStatus != 0 { return failed(firstStatus) }
            if !managed {
                // Read generated auxiliary files so bibliographies in included TeX files work too.
                let auxiliaryFiles = FileManager.default.enumerator(at: output, includingPropertiesForKeys: nil)
                let needsBibTeX = auxiliaryFiles?.allObjects.compactMap { $0 as? URL }
                    .filter { $0.pathExtension == "aux" }
                    .contains { readLog($0).contains("\\bibdata{") } ?? false
                if needsBibTeX {
                    guard let bibliographyTool = bibtex ?? tool("bibtex") else {
                        return TeXBuildResult(pdf: nil, log: "BibTeX is required for this document but was not found. Install the TeX Live package bibtex, then compile again.\n\n" + collectedLog())
                    }
                    let status = try await run(bibliographyTool, arguments: ["./" + base + ".aux"], directory: output,
                                               output: logHandle, logURL: logURL, progress: progress, searchDirectory: directory)
                    if status != 0 { return TeXBuildResult(pdf: nil, log: "BibTeX failed.\n\n" + collectedLog()) }
                }
                // Two passes after BibTeX resolve both citations and cross-references.
                for _ in 0..<(needsBibTeX ? 2 : 1) {
                    let status = try await run(executable, arguments: arguments, directory: directory, output: logHandle, logURL: logURL, progress: progress)
                    if status != 0 { return failed(status) }
                }
            }
            if let dvips, let ghostscript {
                let dvi = output.appendingPathComponent(base + ".dvi")
                let ps = output.appendingPathComponent(base + ".ps")
                let status = try await run(dvips, arguments: ["-R2", "-o", ps.path, dvi.path], directory: directory, output: logHandle, logURL: logURL, progress: progress)
                if status != 0 { return failed(status) }
                let gsStatus = try await run(ghostscript, arguments: ["-dSAFER", "-dBATCH", "-dNOPAUSE", "-sDEVICE=pdfwrite", "-sOutputFile=" + output.appendingPathComponent(base + ".pdf").path, ps.path], directory: directory, output: logHandle, logURL: logURL, progress: progress)
                if gsStatus != 0 { return failed(gsStatus) }
            }
            try logHandle.synchronize()
            let log = readLog(logURL)
            let pdf = try? Data(contentsOf: output.appendingPathComponent(base + ".pdf"))
            guard let pdf else { return TeXBuildResult(pdf: nil, log: failureSummary(collectedLog()) + "\n\n" + collectedLog()) }
            let warnings = referenceWarnings(latexLog: readLog(output.appendingPathComponent(base + ".log")),
                                             bibliographyLog: readLog(output.appendingPathComponent(base + ".blg")))
            return TeXBuildResult(pdf: pdf, log: log, warnings: warnings)
        } catch {
            return TeXBuildResult(pdf: nil, log: error.localizedDescription + "\n\n" + collectedLog())
        }
    }
}

private struct TeXCommentSnapshot: Codable {
    let text: String
    let comments: [NoteComment]
}

struct TeXEditorTab: Codable, Identifiable {
    var source: TeXDocumentSource
    var text: String
    var savedText: String
    var comments: [NoteComment]
    var id: String { source.identity }
    var dirty: Bool { text != savedText }
}

@MainActor
final class TeXEditorModel: ObservableObject {
    @Published private(set) var tabs: [TeXEditorTab] = []
    @Published private(set) var citationKeys: [String] = []
    private var citationTask: Task<Void, Never>?
    private var tabPDFs: [String: PDFDocument] = [:]
    private var tabLogs: [String: String] = [:]
    @Published var text = ""
    @Published private(set) var source: TeXDocumentSource?
    var file: URL? { source.map { URL(fileURLWithPath: $0.path) } }
    @Published var savedText = ""
    @Published var document: PDFDocument? { didSet { restorePDFPage() } }
    @Published private(set) var pdfPage = 1
    @Published var log = ""
    @Published var compiling = false
    @Published var opening = false
    @Published var saving = false
    @Published var showPicker = false
    @Published var pickerError = ""
    @Published var commentsVisible = false
    @Published var showFind = false
    @Published var showReplace = false
    @Published var query = ""
    @Published var replacement = ""
    @Published var findRequest: NoteFindRequest?
    @Published var focusSearch = UUID()
    @Published var comments: [NoteComment] = [] { didSet { persistComments() } }
    @Published var activeComment: UUID?
    @Published var commentJump: NoteCommentJump?
    private let defaults: UserDefaults
    let initialDirectory: URL?
    let project: Project?
    private let projectID: UUID?
    private let remoteIO: TeXRemoteIO
    private var loadingComments = false
    private var build: Task<Void, Never>?
    var busy: Bool { compiling || opening || saving }
    var dirty: Bool { text != savedText }
    var canCompile: Bool { source?.isCompilable == true }

    init(defaults: UserDefaults = UserDefaults(suiteName: WorkspaceStorage.domain) ?? .standard,
         initialDirectory: URL? = nil, projectID: UUID? = nil, project: Project? = nil,
         remoteIO: TeXRemoteIO = TeXRemoteIO()) {
        self.defaults = defaults
        self.initialDirectory = initialDirectory
        self.projectID = projectID
        self.project = project
        self.remoteIO = remoteIO
        if let projectID {
            let key = "texTabs:" + projectID.uuidString
            if let data = defaults.data(forKey: key), let restored = try? JSONDecoder().decode([TeXEditorTab].self, from: data) {
                tabs = restored.filter { (try? $0.source.validate()) != nil }
                let selected = defaults.string(forKey: key + ".selected")
                if let tab = tabs.first(where: { $0.id == selected }) ?? tabs.first {
                    activate(tab)
                }
                return
            }
            if let data = defaults.data(forKey: "texProjectSource:" + projectID.uuidString),
               let restored = try? JSONDecoder().decode(TeXDocumentSource.self, from: data) {
                if restored.isRemote { Task { await openSource(restored) } }
                else { do { try load(URL(fileURLWithPath: restored.path)) } catch { fail(error) } }
            } else if let path = defaults.string(forKey: "texProjectFile:" + projectID.uuidString) {
                do { try load(URL(fileURLWithPath: path)) } catch { fail(error) }
            }
        }
    }

    var positionDefaults: UserDefaults { defaults }
    var editorPositionKey: String? { source.map { "tex.editorPosition:" + $0.identity } }
    private var pdfPageKey: String? { source.map { "tex.pdfPage:" + $0.identity } }

    private func restorePDFPage() {
        let saved = max(1, pdfPageKey.map { defaults.integer(forKey: $0) } ?? 1)
        pdfPage = document.map { min(saved, max(1, $0.pageCount)) } ?? saved
        if document != nil, let key = pdfPageKey { defaults.set(pdfPage, forKey: key) }
    }
    func setPDFPage(_ page: Int) {
        guard let document, document.pageCount > 0 else { return }
        let target = min(max(1, page), document.pageCount)
        if pdfPage != target { pdfPage = target }
        if let key = pdfPageKey { defaults.set(target, forKey: key) }
    }
    @discardableResult func jumpToPDFPage(_ input: String) -> Bool {
        guard let page = Int(input.trimmingCharacters(in: .whitespacesAndNewlines)),
              let document, document.pageCount > 0, (1...document.pageCount).contains(page) else { return false }
        setPDFPage(page)
        return true
    }

    private var tabsKey: String? { projectID.map { "texTabs:" + $0.uuidString } }

    private func rememberTab() {
        guard !loadingComments, let source else { return }
        let tab = TeXEditorTab(source: source, text: text, savedText: savedText, comments: comments)
        if let index = tabs.firstIndex(where: { $0.id == tab.id }) { tabs[index] = tab }
        else { tabs.append(tab) }
        tabPDFs[source.identity] = document
        tabLogs[source.identity] = log
        persistTabs()
    }

    private func persistTabs() {
        guard let key = tabsKey else { return }
        if let data = try? JSONEncoder().encode(tabs) { defaults.set(data, forKey: key) }
        defaults.set(source?.identity, forKey: key + ".selected")
    }

    private func activate(_ tab: TeXEditorTab) {
        loadingComments = true
        source = tab.source; text = tab.text; savedText = tab.savedText; comments = tab.comments
        activeComment = nil; commentJump = nil; findRequest = nil
        document = tabPDFs[tab.id]; log = tabLogs[tab.id] ?? ""
        loadingComments = false
        persistTabs()
        refreshCitations()
    }

    func selectTab(_ id: String) {
        guard !busy, id != source?.identity else { return }
        rememberTab()
        if let tab = tabs.first(where: { $0.id == id }) { activate(tab) }
    }

    func closeTab(_ id: String) {
        guard !busy else { return }
        rememberTab()
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        if tabs[index].dirty {
            let alert = NSAlert()
            alert.messageText = "Close without saving changes to \(tabs[index].source.name)?"
            alert.addButton(withTitle: "Cancel"); alert.addButton(withTitle: "Discard changes")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        tabs.remove(at: index); tabPDFs.removeValue(forKey: id); tabLogs.removeValue(forKey: id)
        if source?.identity == id {
            if !tabs.isEmpty { activate(tabs[min(index, tabs.count - 1)]) }
            else {
                loadingComments = true
                source = nil; text = ""; savedText = ""; comments = []; document = nil; log = ""; citationKeys = []
                loadingComments = false
                citationTask?.cancel()
            }
        }
        persistTabs()
    }

    func refreshCitations() {
        citationTask?.cancel()
        citationKeys = []
        guard let source, source.isCompilable else { return }
        let text = text, io = remoteIO
        let drafts = Dictionary(uniqueKeysWithValues: tabs.filter { $0.source.host == source.host && $0.source.path.hasSuffix(".bib") }.map { ($0.source.path, $0.text) })
        citationTask = Task {
            let keys = await Task.detached { TeXCitations.load(source: source, text: text, io: io, bibliographyDrafts: drafts) }.value
            guard !Task.isCancelled, self.source == source else { return }
            citationKeys = keys
        }
    }

    private func commentKey(for source: TeXDocumentSource) -> String {
        if source.isRemote { return "texSSHComments:" + source.identity }
        return "texFileComments:" + URL(fileURLWithPath: source.path).standardizedFileURL.resolvingSymlinksInPath().absoluteString
    }

    private func persistComments() {
        guard !loadingComments, let source else { return }
        rememberTab()
        guard !comments.isEmpty else { defaults.removeObject(forKey: commentKey(for: source)); return }
        do {
            defaults.set(try JSONEncoder().encode(TeXCommentSnapshot(text: text, comments: comments)), forKey: commentKey(for: source))
        } catch { fail(error) }
    }

    private func accept(_ source: TeXDocumentSource, contents: String) throws {
        rememberTab()
        if let tab = tabs.first(where: { $0.source == source && $0.dirty }) {
            activate(tab); return
        }
        let snapshot = try defaults.data(forKey: commentKey(for: source)).map {
            try JSONDecoder().decode(TeXCommentSnapshot.self, from: $0)
        }
        loadingComments = true
        self.source = source; text = contents; savedText = contents
        comments = snapshot.map { NoteComment.rebase($0.comments, from: $0.text, to: contents) } ?? []
        activeComment = nil; commentJump = nil; findRequest = nil
        loadingComments = false
        persistComments()
        document = nil; log = ""
        rememberTab()
        refreshCitations()
        if let projectID {
            defaults.set(try JSONEncoder().encode(source), forKey: "texProjectSource:" + projectID.uuidString)
            if !source.isRemote { defaults.set(source.path, forKey: "texProjectFile:" + projectID.uuidString) }
        }
    }

    func load(_ url: URL) throws {
        let root = initialDirectory.flatMap { FileBrowserIO.containsPath(url.path, in: $0.path) ? $0.path : nil } ?? url.deletingLastPathComponent().path
        let source = TeXDocumentSource(path: url.path, root: root)
        try source.validate()
        try accept(source, contents: TeXDocumentSource.decodeText(Data(contentsOf: url)))
    }

    func openSource(_ source: TeXDocumentSource) async {
        guard !busy else { return }
        pickerError = ""
        rememberTab()
        if let tab = tabs.first(where: { $0.source == source && $0.dirty }) {
            activate(tab); showPicker = false; return
        }
        opening = true
        defer { opening = false }
        do {
            try source.validate()
            let io = remoteIO
            let contents = try await Task.detached {
                if source.isRemote { return try io.read(source) }
                return try TeXDocumentSource.decodeText(Data(contentsOf: URL(fileURLWithPath: source.path)))
            }.value
            try accept(source, contents: contents)
            showPicker = false
        } catch { pickerError = error.localizedDescription; fail(error) }
    }

    func setText(_ value: String) {
        let rebased = NoteComment.rebase(comments, from: text, to: value)
        text = value; comments = rebased
    }

    func addComment(_ range: NSRange) {
        guard source != nil, !busy, range.location != NSNotFound, range.location >= 0,
              range.length > 0, NSMaxRange(range) <= (text as NSString).length else { return }
        let comment = NoteComment(quote: (text as NSString).substring(with: range), location: range.location, length: range.length)
        comments.append(comment); activeComment = comment.id
        commentsVisible = true
    }

    func selectComment(_ comment: NoteComment) {
        activeComment = comment.id
        if let range = comment.range { commentJump = NoteCommentJump(range: range) }
    }

    func openFind(replace: Bool) {
        showFind = true; showReplace = replace; focusSearch = UUID()
    }

    func sendFind(_ action: NoteFindRequest.Action) {
        guard !busy else { return }
        findRequest = NoteFindRequest(action: action, query: query, replacement: replacement)
    }

    func requestOpen() {
        guard !busy else { return }
        Task {
            pickerError = ""
            showPicker = true
        }
    }

    @discardableResult func save() -> Bool {
        guard let source, !source.isRemote else { return false }
        do {
            let url = URL(fileURLWithPath: source.path)
            guard try String(contentsOf: url, encoding: .utf8) == savedText else {
                throw ResearchError.message("The file changed on disk. Your edits are still in the editor. Close and reopen the tab to review its current version before saving.")
            }
            try text.write(to: url, atomically: true, encoding: .utf8)
            savedText = text
            rememberTab()
            refreshCitations()
            return true
        } catch { fail(error); return false }
    }

    @discardableResult func saveSource() async -> Bool {
        guard !busy else { return false }
        return await persistSource()
    }

    private func persistSource() async -> Bool {
        guard let source else { return false }
        guard source.isRemote else { return save() }
        saving = true
        defer { saving = false }
        let io = remoteIO, value = text, previous = savedText
        do {
            try await Task.detached { try io.write(source, text: value, expected: previous) }.value
            savedText = value
            rememberTab()
            refreshCitations()
            return true
        } catch { fail(error); return false }
    }

    /// Save support-file drafts before snapshotting so a build uses the open bibliography and styles.
    @discardableResult func saveBundleDrafts() async -> Bool {
        guard let source, source.isCompilable else { return false }
        if dirty, !(await persistSource()) { return false }
        rememberTab()
        let pending = tabs.filter { $0.dirty && $0.source.host == source.host && FileBrowserIO.containsPath($0.source.path, in: source.root) }
        let io = remoteIO
        for tab in pending {
            do {
                try await Task.detached {
                    if tab.source.isRemote { try io.write(tab.source, text: tab.text, expected: tab.savedText) }
                    else {
                        let url = URL(fileURLWithPath: tab.source.path)
                        guard try String(contentsOf: url, encoding: .utf8) == tab.savedText else {
                            throw ResearchError.message("The file changed on disk: " + tab.source.name + ". Its draft is still open; close and reopen the tab to review the disk version.")
                        }
                        try tab.text.write(to: url, atomically: true, encoding: .utf8)
                    }
                }.value
                if let index = tabs.firstIndex(where: { $0.id == tab.id }) { tabs[index].savedText = tab.text }
            } catch {
                fail(error); persistTabs(); return false
            }
        }
        persistTabs()
        refreshCitations()
        return true
    }

    func compile() {
        guard !busy, let source, source.isCompilable else { return }
        compiling = true; log = dirty ? "Saving source…" : "Preparing TeX inputs…"
        let io = remoteIO, value = text
        build = Task {
            defer { compiling = false }
            guard await saveBundleDrafts() else { return }
            log = source.isRemote ? "Downloading TeX inputs from \(source.host)…" : "Preparing TeX inputs…"
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ResearchDesk-TeX-Project-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            do {
                let local: URL
                if source.isRemote {
                    local = try await Task.detached {
                        let local = try io.snapshot(source, to: folder)
                        try value.write(to: local, atomically: true, encoding: .utf8)
                        return local
                    }.value
                } else { local = URL(fileURLWithPath: source.path) }
                log = "Compiling on this MacBook…"
                let result = try await TeXCompiler.compile(local) { [weak self] output in
                    await MainActor.run { self?.log = output }
                }
                guard let data = result.pdf, let pdf = PDFDocument(data: data) else {
                    log = "Build failed.\n" + result.log; return
                }
                document = pdf
                let heading = result.warnings.isEmpty ? "Compiled on this MacBook." : "Compiled with reference warnings."
                log = ([heading] + result.warnings + [result.log]).joined(separator: "\n\n")
                commentsVisible = false
            } catch { fail(error) }
        }
    }

    private func fail(_ error: Error) {
        log = error.localizedDescription
    }

    func exportPDF() {
        guard let document else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = (file?.deletingPathExtension().lastPathComponent ?? "document") + ".pdf"
        if panel.runModal() == .OK, let url = panel.url, !document.write(to: url) {
            log = "Could not export PDF to \(url.path)."
        }
    }
}

struct TeXEditorPane: View {
    @ObservedObject var model: TeXEditorModel
    @FocusState private var searchFocused: Bool
    @FocusState private var pageFocused: Bool
    @State private var pageInput = "1"
    var body: some View {
        VStack(spacing: 0) {
            tabBar
            toolbar
            Divider().overlay(DeskStyle.edge)
            if model.showFind { findBar }
            if model.file == nil && !model.opening {
                VStack(spacing: 16) {
                    Image(systemName: "doc.text").font(.system(size: 36, weight: .light)).foregroundStyle(DeskStyle.muted)
                    Text("Open a LaTeX project file").font(DeskTypography.detailTitle)
                    Text("Edit TeX, bibliography, style, and other project text files from this MacBook or SSH.")
                        .font(DeskTypography.control).foregroundStyle(DeskStyle.muted)
                    Button("Open file…", action: model.requestOpen).buttonStyle(DeskButtonStyle(prominent: true))
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geometry in
                HStack(spacing: 0) {
                    NotesEditor(text: Binding(get: { model.text }, set: model.setText), findRequest: model.findRequest,
                                sourceScrollStorageKey: model.editorPositionKey, scrollDefaults: model.positionDefaults,
                                isEditable: model.file != nil && !model.busy, showsLineNumbers: true, accessibilityLabel: "TeX source",
                                citationKeys: model.citationKeys, comments: model.comments, activeComment: model.activeComment, commentJump: model.commentJump,
                                addComment: model.addComment, selectComment: { id in
                                    model.activeComment = id; model.commentsVisible = true
                                })
                        .id(model.source?.identity).padding(10).frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                    if model.canCompile {
                    Divider().overlay(DeskStyle.edge)
                    VStack(spacing: 0) {
                        HStack {
                            Text("PDF preview").font(.system(size: 11, weight: .medium)).foregroundStyle(DeskStyle.muted)
                            Spacer(minLength: 4)
                            if let document = model.document {
                                TextField("Page", text: $pageInput)
                                    .textFieldStyle(DeskFieldStyle()).frame(width: 48).focused($pageFocused)
                                    .onSubmit {
                                        _ = model.jumpToPDFPage(pageInput)
                                        pageInput = String(model.pdfPage)
                                        pageFocused = false
                                    }
                                    .accessibilityLabel("PDF page number")
                                    .help("Enter a page from 1 to \(document.pageCount), then press Return")
                                Text("/ \(document.pageCount)").font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                            }
                            if model.compiling { ProgressView().controlSize(.mini) }
                        }.padding(.horizontal, 12).frame(height: 36)
                        Divider().overlay(DeskStyle.edge)
                        if let document = model.document {
                            let identity = model.source?.identity
                            TeXPDFDocumentView(document: document, page: model.pdfPage) { page in
                                if model.source?.identity == identity { model.setPDFPage(page) }
                            }.id(identity)
                        } else {
                            VStack(spacing: 10) {
                                Text(model.compiling ? "Compiling…" : "Your PDF will appear here")
                                    .font(.system(size: 13, weight: .medium)).foregroundStyle(DeskStyle.accent)
                                Text("Compile the document to preview it alongside your source.")
                                    .font(.system(size: 11)).foregroundStyle(DeskStyle.muted)
                                    .multilineTextAlignment(.center)
                            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }.frame(width: geometry.size.width * 0.48)
                        .background(DeskStyle.surface)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if model.canCompile || !model.log.isEmpty {
                Divider()
                HStack {
                    Text(model.canCompile ? "Build output" : "File status").font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                    if model.busy { ProgressView().controlSize(.mini) }
                    Spacer()
                }.padding(.horizontal, 12).padding(.top, 8)
                ScrollView {
                    Text(model.log.isEmpty ? "No builds yet." : model.log)
                        .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.frame(height: 130)
            }

        }
        .background(DeskStyle.background).tint(DeskStyle.controlTint)
        .focusedSceneObject(model)
        .onChange(of: model.focusSearch) { _, _ in searchFocused = true }
        .onAppear { pageInput = String(model.pdfPage) }
        .onChange(of: model.pdfPage) { _, page in if !pageFocused { pageInput = String(page) } }
        .onChange(of: model.source?.identity) { _, _ in pageFocused = false; pageInput = String(model.pdfPage) }
        .onChange(of: pageFocused) { _, focused in if !focused { pageInput = String(model.pdfPage) } }
        .sheet(isPresented: $model.showPicker) { TeXSourcePicker(model: model) }
    }

    private var tabBar: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(model.tabs) { tab in
                        HStack(spacing: 6) {
                            Button { model.selectTab(tab.id) } label: {
                                Text(tab.source.name + (tab.dirty ? " •" : ""))
                                    .lineLimit(1).frame(maxWidth: 170)
                            }.buttonStyle(.plain).help(tab.source.label)
                            Button { model.closeTab(tab.id) } label: { Image(systemName: "xmark").font(.system(size: 9)) }
                                .buttonStyle(.plain).help("Close tab").accessibilityLabel("Close " + tab.source.name)
                        }.padding(9)
                            .background(model.source == tab.source ? DeskStyle.raised : Color.clear,
                                        in: RoundedRectangle(cornerRadius: DeskRadius.control))
                    }
                }
            }.scrollIndicators(.hidden)
            Button(action: model.requestOpen) { Image(systemName: "plus") }
                .buttonStyle(DeskButtonStyle(compact: true)).help("Open another project file")
        }.font(DeskTypography.control).padding(.horizontal, 10).padding(.vertical, 5)
            .background(DeskStyle.surface).disabled(model.busy)
    }

    private var findBar: some View {
        let count = NoteSearch.ranges(in: model.text, query: model.query).count
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(DeskStyle.muted)
                TextField("Find in TeX", text: $model.query).textFieldStyle(.plain)
                    .focused($searchFocused).onSubmit { model.sendFind(.next) }
                    .onChange(of: model.query) { _, _ in model.sendFind(.first) }
                Text(model.query.isEmpty ? "" : count == 1 ? "1 match" : "\(count) matches")
                    .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                Button { model.sendFind(.previous) } label: { Image(systemName: "chevron.up") }
                    .help("Previous match").disabled(count == 0)
                Button { model.sendFind(.next) } label: { Image(systemName: "chevron.down") }
                    .help("Next match").disabled(count == 0)
                Button { model.showReplace.toggle() } label: { Image(systemName: "arrow.left.arrow.right") }
                    .foregroundStyle(model.showReplace ? DeskStyle.controlTint : DeskStyle.muted).help("Show replace")
                Button { model.showFind = false } label: { Image(systemName: "xmark") }.help("Close find")
            }
            if model.showReplace {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.left.arrow.right").foregroundStyle(DeskStyle.muted)
                    TextField("Replace with", text: $model.replacement).textFieldStyle(.plain)
                    Button("Replace") { model.sendFind(.replace) }.disabled(count == 0)
                    Button("Replace all") { model.sendFind(.replaceAll) }.disabled(count == 0)
                }
            }
        }
        .disabled(model.busy).font(DeskTypography.control)
        .buttonStyle(DeskButtonStyle(compact: true))
        .padding(10).background(DeskStyle.surface)
        .overlay(alignment: .bottom) { Divider().overlay(DeskStyle.edge) }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Button(action: model.requestOpen) { Image(systemName: "folder") }
                .buttonStyle(DeskButtonStyle(compact: true)).disabled(model.busy)
                .help("Open LaTeX project file").accessibilityLabel("Open LaTeX project file")
            Text(model.source?.name ?? "TeX Editor").font(DeskTypography.controlLabel).lineLimit(1)
                .help(model.source?.label ?? "TeX Editor")
            if model.dirty { Circle().fill(DeskStyle.highlight).frame(width: 5, height: 5).help("Unsaved changes") }
            Spacer(minLength: 8)
            Button { Task { await model.saveSource() } } label: { Image(systemName: "square.and.arrow.down") }
                .buttonStyle(DeskButtonStyle(compact: true)).disabled(!model.dirty || model.busy)
                .help(model.source?.isRemote == true ? "Save source back to SSH (⌘S)" : "Save source (⌘S)")
                .accessibilityLabel("Save")
            Button(action: model.compile) { Image(systemName: "play") }
                .buttonStyle(DeskButtonStyle(compact: true)).disabled(!model.canCompile || model.busy)
                .help(model.canCompile ? "Save project drafts and compile this document" : "Select a TeX document tab to compile").accessibilityLabel("Compile")
            Divider().frame(height: 18).padding(.horizontal, 3)
            Button { model.openFind(replace: false) } label: { Image(systemName: "magnifyingglass") }
                .keyboardShortcut("f", modifiers: .command)
                .buttonStyle(DeskButtonStyle(compact: true)).disabled(model.file == nil || model.busy)
                .help("Find in TeX (⌘F)").accessibilityLabel("Find in TeX")
            Button("Find and replace") { model.openFind(replace: true) }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(model.file == nil || model.busy).hidden().frame(width: 0, height: 0)
            Button {
                model.commentsVisible.toggle()
            } label: { Image(systemName: "text.bubble") }
                .buttonStyle(DeskButtonStyle(compact: true)).disabled(model.file == nil)
                .foregroundStyle(model.commentsVisible ? DeskStyle.controlTint : DeskStyle.muted)
                .help("Comments (\(model.comments.filter { !$0.resolved }.count))").accessibilityLabel("Comments")
                .popover(isPresented: $model.commentsVisible) {
                    NoteCommentsSidebar(comments: $model.comments, activeID: $model.activeComment,
                                        select: model.selectComment, save: {}, close: { model.commentsVisible = false })
                        .padding(12).frame(width: 310, height: 440)
                }
            Menu {
                Button("Refresh citation suggestions") { model.refreshCitations() }.disabled(model.source == nil || model.busy)
                Button("Export PDF…", systemImage: "square.and.arrow.up", action: model.exportPDF).disabled(model.document == nil || model.busy)
                Button("Find and replace…") { model.openFind(replace: true) }.disabled(model.file == nil || model.busy)
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).fixedSize().help("Document actions")
        }.padding(.horizontal, 14).padding(.vertical, 10)
    }
}

private struct TeXSourcePicker: View {
    @ObservedObject var model: TeXEditorModel
    @ObservedObject private var store = BriefAgentStore.shared
    @State private var locationID: String
    init(model: TeXEditorModel) {
        self.model = model
        _locationID = State(initialValue: model.source.flatMap { source in
            source.isRemote ? source.host + ":" + source.root : "local"
        } ?? (model.project?.isRemote == true ? ProjectSSHConnection(host: model.project!.host, path: model.project!.path).id : "local"))
    }
    private var connections: [ProjectSSHConnection] { model.project.map { store.sshConnections(for: $0) } ?? [] }
    private var connection: ProjectSSHConnection? { connections.first { $0.id == locationID } }
    private var labels: [String] { ["This MacBook"] + connections.map { $0.host + " · " + $0.path } }
    private var selectedLabel: String { connection.map { $0.host + " · " + $0.path } ?? "This MacBook" }
    var body: some View {
        VStack(spacing: 0) {
            if !model.pickerError.isEmpty {
                DeskErrorBanner(message: model.pickerError, title: "Could not open project file").padding(12)
            }
            DeskFilePicker(title: "Open LaTeX project files", host: connection?.host ?? "",
                           initialPath: connection?.path ?? model.initialDirectory?.path ?? FileManager.default.homeDirectoryForCurrentUser.path,
                           root: connection?.path, multiple: true, extensions: TeXDocumentSource.editableExtensions, showsHiddenFiles: true, prompt: model.opening ? "Opening…" : "Open",
                           locations: labels, selectedLocation: selectedLabel,
                           selectLocation: { label in
                               locationID = connections.first { $0.host + " · " + $0.path == label }?.id ?? "local"
                           }, choose: { urls in
                               let host = connection?.host ?? "", remoteRoot = connection?.path
                               Task {
                                   for url in urls {
                                       let localRoot = model.initialDirectory.flatMap { FileBrowserIO.containsPath(url.path, in: $0.path) ? $0.path : nil } ?? url.deletingLastPathComponent().path
                                       let source = TeXDocumentSource(host: host, path: url.path, root: remoteRoot ?? localRoot)
                                       await model.openSource(source)
                                       if !model.pickerError.isEmpty { model.showPicker = true; break }
                                   }
                               }
                           }, cancel: { model.showPicker = false })
                .id(locationID).disabled(model.opening)
        }.background(DeskStyle.background).deskAppearance()
    }
}

struct TeXEditorCommands: Commands {
    @FocusedObject private var editor: TeXEditorModel?
    var body: some Commands {
        CommandGroup(replacing: .saveItem) {
            Button("Save") {
                guard let editor else { return }
                Task { await editor.saveSource() }
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(editor == nil || editor?.file == nil || editor?.busy == true || editor?.dirty != true)
        }
    }
}
