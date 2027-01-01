import XCTest
@testable import ResearchDesk

final class TeXEditorTests: XCTestCase {
    func testCompilerBuildAndFailureWithSpacesInPaths() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TeX test \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("my paper.tex")
        try "source".write(to: source, atomically: true, encoding: .utf8)
        let compiler = folder.appendingPathComponent("pdflatex")
        // Simulate the compiler contract without requiring a TeX distribution in CI.
        let script = """
        #!/bin/sh
        for arg in "$@"; do
          case "$arg" in -output-directory=*) output="${arg#-output-directory=}" ;; esac
        done
        test -f 'my paper.tex' || exit 3
        printf 'test PDF' > "$output/my paper.pdf"
        printf 'compiled successfully\\n'
        """
        try script.write(to: compiler, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: compiler.path)
        XCTAssertEqual(TeXCompiler.executable(in: [folder.path]), compiler)
        let result = try await TeXCompiler.compile(source, compiler: compiler)
        XCTAssertEqual(result.pdf, Data("test PDF".utf8))
        XCTAssertTrue(result.log.contains("compiled successfully"))
        try (script + "\nexit 1\n").write(to: compiler, atomically: true, encoding: .utf8)
        let failure = try await TeXCompiler.compile(source, compiler: compiler)
        XCTAssertNil(failure.pdf, "A failed compiler may leave a PDF behind; do not present it as success.")
    }

    func testMissingCompiler() {
        XCTAssertNil(TeXCompiler.executable(in: ["/nonexistent/tex-tools"]))
    }
}

extension TeXEditorTests {
    @MainActor
    func testCommentsPersistPerFileAndFollowSourceEdits() throws {
        let domain = "ResearchDesk.TeXCommentsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("first.tex")
        let second = folder.appendingPathComponent("second.tex")
        try "🦔 passage".write(to: first, atomically: true, encoding: .utf8)
        try "other".write(to: second, atomically: true, encoding: .utf8)
        let editor = TeXEditorModel(defaults: defaults)
        try editor.load(first)
        editor.commentsVisible = false
        editor.addComment(NSRange(location: 3, length: 7))
        XCTAssertTrue(editor.commentsVisible)
        XCTAssertEqual(editor.activeComment, editor.comments.first?.id)
        editor.comments[0].body = "Check this claim"
        editor.setText("Hello 🦔 passage")
        XCTAssertEqual(editor.comments[0].location, 9)
        editor.comments[0].resolved = true
        XCTAssertTrue(editor.save())
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "Hello 🦔 passage")
        let reopened = TeXEditorModel(defaults: defaults)
        try reopened.load(first)
        XCTAssertEqual(reopened.comments, editor.comments)
        reopened.selectComment(reopened.comments[0])
        XCTAssertEqual(reopened.commentJump?.range, NSRange(location: 9, length: 7))
        try reopened.load(second)
        XCTAssertTrue(reopened.comments.isEmpty)
        XCTAssertNil(reopened.activeComment)
        XCTAssertNil(reopened.commentJump)
        // External changes also rebase stored anchors when the file is opened.
        try "Prefix Hello 🦔 passage".write(to: first, atomically: true, encoding: .utf8)
        try reopened.load(first)
        XCTAssertEqual(reopened.comments[0].location, 16)
        reopened.setText("Prefix Hello 🦔 replacement")
        XCTAssertNil(reopened.comments[0].location)
        XCTAssertEqual(reopened.comments[0].quote, "passage")
        XCTAssertEqual(reopened.comments[0].body, "Check this claim")
        reopened.comments.removeAll()
        let deleted = TeXEditorModel(defaults: defaults)
        try deleted.load(first)
        XCTAssertTrue(deleted.comments.isEmpty)
    }

    @MainActor
    func testInvalidCommentSelectionDoesNotCreateComments() throws {
        let editor = TeXEditorModel()
        editor.addComment(NSRange(location: 0, length: 1))
        XCTAssertTrue(editor.comments.isEmpty)
    }
}

extension TeXEditorTests {
    @MainActor
    func testProjectEditorsKeepIndependentDraftsAndRestoreTabAndFile() throws {
        let domain = "ResearchDesk.TeXProjectTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("paper.tex")
        try "saved source".write(to: file, atomically: true, encoding: .utf8)
        let first = Project(name: "First", path: folder.path)
        let second = Project(name: "Second", path: "/tmp")
        let desk = DeskModel(defaults: defaults, loadWorkspace: false)
        let editor = desk.texEditor(for: first)
        XCTAssertEqual(editor.initialDirectory?.path, folder.path)
        try editor.load(file)
        editor.setText("unsaved draft")
        editor.addComment(NSRange(location: 0, length: 7))
        editor.comments[0].body = "Review"
        let other = desk.texEditor(for: second)
        XCTAssertFalse(editor === other)
        XCTAssertNil(other.file)
        XCTAssertTrue(other.comments.isEmpty)
        desk.projectTabs[first.id] = 9
        desk.projectTabs[second.id] = 3
        XCTAssertTrue(desk.texEditor(for: first) === editor)
        XCTAssertEqual(desk.texEditor(for: first).text, "unsaved draft")
        XCTAssertEqual(desk.texEditor(for: first).comments[0].body, "Review")
        XCTAssertTrue(editor.dirty)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "saved source")
        XCTAssertTrue(editor.save())
        let reopened = DeskModel(defaults: defaults, loadWorkspace: false)
        XCTAssertEqual(reopened.projectTabs[first.id], 9)
        XCTAssertEqual(reopened.projectTabs[second.id], 3)
        XCTAssertEqual(reopened.texEditor(for: first).file, file)
        XCTAssertEqual(reopened.texEditor(for: first).text, "unsaved draft")
        XCTAssertEqual(reopened.texEditor(for: first).comments[0].body, "Review")
        XCTAssertNil(reopened.texEditor(for: second).file)
    }
}

private final class LocalTeXRemoteTransport: TeXRemoteTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var scripts: [String] { lock.lock(); defer { lock.unlock() }; return recorded }
    func run(host: String, script: String, arguments: [String], input: Data?) throws -> Data {
        lock.lock(); recorded.append(script); lock.unlock()
        // Execute the remote file-operation scripts locally, without an SSH server.
        return try TeXProcess.run("/usr/bin/env", arguments: ["python3", "-c", script] + arguments, input: input)
    }
}

extension TeXEditorTests {
    func testRemoteSnapshotIncludesNestedTeXInputsAndRejectsTraversal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SSH TeX's \(UUID().uuidString)")
        let mirror = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: mirror) }
        let files = ["paper/main.tex": "\\input{../sections/results}\n\\bibliography{../refs/references}\n\\usepackage{../styles/local}\n\\includegraphics{../figures/plot.pdf}", "sections/results.tex": "Results",
                     "refs/references.bib": "@article{example}", "figures/plot.pdf": "figure",
                     "styles/local.sty": "style", ".git/config": "private", "data.bin": "dataset"]
        for (path, body) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: url, atomically: true, encoding: .utf8)
        }
        let source = TeXDocumentSource(host: "example.test", path: root.appendingPathComponent("paper/main.tex").path, root: root.path)
        let io = TeXRemoteIO(transport: LocalTeXRemoteTransport())
        XCTAssertEqual(try io.read(source), files["paper/main.tex"])
        let staged = try io.snapshot(source, to: mirror)
        XCTAssertEqual(staged, mirror.appendingPathComponent("paper/main.tex"))
        for path in ["paper/main.tex", "sections/results.tex", "refs/references.bib", "figures/plot.pdf", "styles/local.sty"] {
            XCTAssertEqual(try String(contentsOf: mirror.appendingPathComponent(path), encoding: .utf8), files[path])
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: mirror.appendingPathComponent(".git/config").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mirror.appendingPathComponent("data.bin").path))
        let outside = TeXDocumentSource(host: "example.test", path: root.appendingPathComponent("../outside.tex").path, root: root.path)
        XCTAssertThrowsError(try io.read(outside))
    }

    @MainActor
    func testRemoteSaveWritesOriginalAndDetectsConflicts() async throws {
        let domain = "ResearchDesk.TeXRemoteSaveTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("paper.tex")
        try "Original 🦔".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        let transport = LocalTeXRemoteTransport()
        let source = TeXDocumentSource(host: "example.test", path: file.path, root: root.path)
        let model = TeXEditorModel(defaults: defaults, remoteIO: TeXRemoteIO(transport: transport))
        await model.openSource(source)
        XCTAssertEqual(model.source, source)
        XCTAssertEqual(model.text, "Original 🦔")
        model.addComment(NSRange(location: 0, length: 8))
        model.comments[0].body = "Remote comment"
        model.setText("Edited on MacBook 🦔")
        let saved = await model.saveSource()
        XCTAssertTrue(saved)
        XCTAssertFalse(model.dirty)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Edited on MacBook 🦔")
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue, 0o640)
        try "Changed on server".write(to: file, atomically: true, encoding: .utf8)
        model.setText("Another local edit")
        let conflict = await model.saveSource()
        XCTAssertFalse(conflict)
        XCTAssertTrue(model.dirty)
        XCTAssertEqual(model.text, "Another local edit")
        XCTAssertTrue(model.log.contains("changed since it was opened"))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Changed on server")
        let reopened = TeXEditorModel(defaults: defaults, remoteIO: TeXRemoteIO(transport: transport))
        await reopened.openSource(source)
        XCTAssertEqual(reopened.comments[0].body, "Remote comment")
        let local = TeXEditorModel(defaults: defaults)
        try local.load(file)
        XCTAssertTrue(local.comments.isEmpty, "Local and SSH identities must have separate comments.")
    }

    @MainActor
    func testCompileStopsWhenAutosaveConflictsWithDiskChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("paper.tex")
        try "Original".write(to: file, atomically: true, encoding: .utf8)
        let domain = "ResearchDesk.TeXAutosaveTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = TeXEditorModel(defaults: defaults)
        try model.load(file)
        model.setText("My draft")
        try "Changed on disk".write(to: file, atomically: true, encoding: .utf8)
        model.compile()
        let deadline = Date().addingTimeInterval(5)
        while model.compiling && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.compiling)
        XCTAssertNil(model.document)
        XCTAssertTrue(model.dirty)
        XCTAssertEqual(model.text, "My draft")
        XCTAssertTrue(model.log.contains("file changed on disk"), model.log)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Changed on disk")
    }

    @MainActor
    func testSSHDocumentAutosavesBeforeCompilingLocally() async throws {
        guard TeXCompiler.executable(in: ["/Library/TeX/texbin", "/opt/homebrew/bin", "/usr/local/bin"]) != nil else {
            throw XCTSkip("A local TeX installation is required for this integration test.")
        }
        let domain = "ResearchDesk.TeXLocalCompileTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SSH paper \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("chapters"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("paper.tex")
        let original = "\\documentclass{article}\n\\begin{document}\nOriginal on SSH.\n\\input{chapters/result}\n\\end{document}\n"
        try original.write(to: file, atomically: true, encoding: .utf8)
        try "Included result.".write(to: root.appendingPathComponent("chapters/result.tex"), atomically: true, encoding: .utf8)
        let transport = LocalTeXRemoteTransport()
        let model = TeXEditorModel(defaults: defaults, remoteIO: TeXRemoteIO(transport: transport))
        await model.openSource(TeXDocumentSource(host: "example.test", path: file.path, root: root.path))
        model.setText(original.replacingOccurrences(of: "Original on SSH.", with: "Edited on MacBook."))
        model.compile()
        let deadline = Date().addingTimeInterval(30)
        while model.compiling && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(model.compiling)
        XCTAssertNotNil(model.document, model.log)
        XCTAssertTrue(model.document?.string?.contains("Edited on MacBook.") == true, model.log)
        XCTAssertTrue(model.document?.string?.contains("Included result.") == true, model.log)
        XCTAssertFalse(model.dirty)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), model.text)
        XCTAssertEqual(transport.scripts, [TeXRemoteIO.readScript, TeXRemoteIO.writeScript, TeXRemoteIO.snapshotScript], "Save must finish before snapshotting; LaTeX must run locally.")
    }
}

extension TeXEditorTests {
    func testPostScriptDetectionAndMissingPackageSummary() {
        XCTAssertTrue(TeXCompiler.requiresPostScript("\\usepackage{lingmacros, tree-dvips}"))
        XCTAssertTrue(TeXCompiler.requiresPostScript("\\usepackage[dvips]{pstricks}"))
        XCTAssertFalse(TeXCompiler.requiresPostScript("% \\usepackage{tree-dvips}\n\\usepackage{graphicx}"))
        XCTAssertFalse(TeXCompiler.requiresPostScript("\\documentclass{article}"))
        XCTAssertEqual(TeXCompiler.failureSummary("! LaTeX Error: File `lingmacros.sty' not found."), "Missing LaTeX file: lingmacros.sty. Install the TeX Live package tree-dvips.")
        XCTAssertEqual(TeXCompiler.failureSummary("/tmp/document.tex:4: Undefined control sequence."), "Line 4: Undefined control sequence.")
    }

    func testFailureIncludesTranscriptWhenConsoleOnlyShowsStartup() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("book.tex")
        try "source".write(to: source, atomically: true, encoding: .utf8)
        let compiler = folder.appendingPathComponent("pdflatex")
        let script = """
        #!/bin/sh
        for arg in "$@"; do
          case "$arg" in -output-directory=*) output="${arg#-output-directory=}" ;; esac
        done
        printf 'Normal LaTeX startup\\n'
        printf "! LaTeX Error: File 'lingmacros.sty' not found.\\n" > "$output/book.log"
        exit 1
        """
        try script.write(to: compiler, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: compiler.path)
        let result = try await TeXCompiler.compile(source, compiler: compiler)
        XCTAssertNil(result.pdf)
        XCTAssertTrue(result.log.hasPrefix("Missing LaTeX file: lingmacros.sty."))
        XCTAssertTrue(result.log.contains("Normal LaTeX startup"))
        XCTAssertTrue(result.log.contains("Full LaTeX transcript:"))
    }

    func testPostScriptTreeDocumentBuildsPDF() async throws {
        guard TeXCompiler.tool("latex") != nil, TeXCompiler.tool("dvips") != nil, TeXCompiler.tool("gs") != nil else {
            throw XCTSkip("Local LaTeX, dvips, and Ghostscript are required.")
        }
        let (_, _, status) = Command.run("/Library/TeX/texbin/kpsewhich", ["tree-dvips.sty"])
        guard status == 0 else { throw XCTSkip("tree-dvips is required.") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("tree.tex")
        let text = """
        \\documentclass{article}
        \\usepackage{lingmacros,tree-dvips}
        \\begin{document}
        \\section*{Local tree test}
        \\begin{tabular}{cc}
        \\node{parent}{Parent} & \\node{child}{Child}
        \\end{tabular}
        \\nodeconnect{parent}{child}
        \\end{document}
        """
        try text.write(to: source, atomically: true, encoding: .utf8)
        let result = try await TeXCompiler.compile(source)
        XCTAssertNotNil(result.pdf, result.log)
        XCTAssertTrue(result.log.contains("— dvips —"), result.log)
        XCTAssertTrue(result.log.contains("— gs —"), result.log)
        XCTAssertTrue(result.pdf?.starts(with: Data("%PDF".utf8)) == true)
    }
}
