import XCTest
@testable import ResearchDesk

private struct DependencyTestTransport: TeXRemoteTransport {
    func run(host: String, script: String, arguments: [String], input: Data?) throws -> Data {
        try TeXProcess.run("/usr/bin/env", arguments: ["python3", "-c", script] + arguments, input: input)
    }
}

final class FilePathAndTeXDependencyTests: XCTestCase {
    func testCompleteFilePathsResolveLocallyAndWithTheRemotePickerScript() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("my paper #1.tex")
        try "document".write(to: file, atomically: true, encoding: .utf8)
        for input in [file.path, "'" + file.path + "'", file.absoluteString] {
            let path = PickerLocation.path(input, relativeTo: "/")
            let result = PickerLocation.list(host: "", path: path)
            let listing = try XCTUnwrap(result.0, result.1)
            XCTAssertEqual(listing.selectedFile, file.lastPathComponent)
            XCTAssertEqual(try PickerLocation.selectedFile(in: listing, extensions: ["tex"], directoriesOnly: false)?.path, file.path)
            XCTAssertThrowsError(try PickerLocation.selectedFile(in: listing, extensions: ["png"], directoriesOnly: false))
            XCTAssertThrowsError(try PickerLocation.selectedFile(in: listing, extensions: [], directoriesOnly: true))
        }
        let output = Command.run("/usr/bin/env", ["python3", "-c", Command.directoryListingScript, file.path, "1"])
        XCTAssertEqual(output.2, 0, output.1)
        let remote = try JSONDecoder().decode(RemoteListing.self, from: Data(output.0.utf8))
        XCTAssertEqual(remote.selectedFile, file.lastPathComponent)
        XCTAssertEqual(remote.entries.count, 1, "A full file path must not enumerate its containing folder")
        let folder = try XCTUnwrap(PickerLocation.list(host: "", path: root.path).0)
        XCTAssertNil(folder.selectedFile)
    }

    func testDependencySnapshotIgnoresHugeUnrelatedProjectTreesLocallyAndOverSSH() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = [
            "paper/main.tex": #"""
            \documentclass{article}
            \usepackage{../styles/local}
            \newcommand{\figdir}{../figures/}
            \graphicspath{{\figdir}}
            \input{../sections/chapter}
            \input ../preamble
            \bibliographystyle{../styles/references}
            \bibliography{../refs/references}
            \includegraphics{plot}
            \pgfplotstableread{../data/chart.csv}\datatable
            \addplot table {../data/chart.csv}
            \inputminted{python}{../scripts/example.py}
            Mention \texttt{../data/huge.dat}, without reading it as input.
            % \input{../data/huge.dat}
            \begin{verbatim}\input{../data/huge.dat}\end{verbatim}
            """#,
            "sections/chapter.tex": "\\input{../preamble}",
            "preamble": "\\input{../sections/chapter}",
            "styles/local.sty": "\\InputIfFileExists{../styles/local.cfg}{}{}",
            "styles/local.cfg": "configuration",
            "styles/references.bst": "bibliography style",
            "refs/references.bib": "@article{reference, title={Example}}",
            "figures/plot.png": "figure",
            "data/chart.csv": "x,y\n1,2\n",
            "scripts/example.py": "print('example')"
        ]
        for (name, value) in files {
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try value.write(to: url, atomically: true, encoding: .utf8)
        }
        let data = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        for index in 0..<10_010 { FileManager.default.createFile(atPath: data.appendingPathComponent("unrelated-\(index).csv").path, contents: nil) }
        let huge = data.appendingPathComponent("huge.dat")
        FileManager.default.createFile(atPath: huge.path, contents: nil)
        let handle = try FileHandle(forWritingTo: huge)
        try handle.truncate(atOffset: 300_000_000); try handle.close()
        for host in ["", "example.test"] {
            let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: staged) }
            let source = TeXDocumentSource(host: host, path: root.appendingPathComponent("paper/main.tex").path, root: root.path)
            let local = try TeXRemoteIO(transport: DependencyTestTransport()).snapshot(source, to: staged)
            XCTAssertEqual(local.path, staged.appendingPathComponent("paper/main.tex").path)
            for (name, value) in files { XCTAssertEqual(try String(contentsOf: staged.appendingPathComponent(name), encoding: .utf8), value, name) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: staged.appendingPathComponent("data/huge.dat").path))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staged.appendingPathComponent("data").path), ["chart.csv"])
        }
    }

    @MainActor
    func testLocalCompilationDoesNotStageTheWorkspaceOrApplyRemoteTransferLimits() async throws {
        guard TeXCompiler.tool("pdflatex") != nil else { throw XCTSkip("Local TeX is unavailable") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("main.tex")
        let contents = "\\documentclass{article}\n\\begin{document}Local dependency test.\\end{document}"
        try contents.write(to: file, atomically: true, encoding: .utf8)
        let unrelated = root.appendingPathComponent("unrelated.dat")
        FileManager.default.createFile(atPath: unrelated.path, contents: nil)
        let handle = try FileHandle(forWritingTo: unrelated)
        try handle.truncate(atOffset: 300_000_000); try handle.close()
        let domain = "ResearchDesk.LocalDependencyTest." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = TeXEditorModel(defaults: defaults, initialDirectory: root)
        try model.load(file)
        model.compile()
        for _ in 0..<200 {
            if !model.compiling { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(model.compiling)
        XCTAssertNotNil(model.document, model.log)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), contents)
        XCTAssertEqual(try unrelated.resourceValues(forKeys: [.fileSizeKey]).fileSize, 300_000_000)
    }
}

extension FilePathAndTeXDependencyTests {
    func testStagedRemoteDependenciesCompileNestedIncludesAndBibliography() async throws {
        guard TeXCompiler.tool("pdflatex") != nil else { throw XCTSkip("Local TeX is unavailable") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sections"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: staged) }
        let main = root.appendingPathComponent("main.tex")
        try #"""
        \documentclass{article}
        \begin{document}
        \include{sections/chapter}
        \bibliographystyle{plain}
        \bibliography{references}
        \end{document}
        """#.write(to: main, atomically: true, encoding: .utf8)
        try "Referenced section \\cite{example}.".write(to: root.appendingPathComponent("sections/chapter.tex"), atomically: true, encoding: .utf8)
        try "@book{example, author={Example Author}, title={Dependency Bibliography}, publisher={Example Press}, year={2026}}"
            .write(to: root.appendingPathComponent("references.bib"), atomically: true, encoding: .utf8)
        let source = TeXDocumentSource(host: "example.test", path: main.path, root: root.path)
        let local = try TeXRemoteIO(transport: DependencyTestTransport()).snapshot(source, to: staged)
        let result = try await TeXCompiler.compile(local)
        XCTAssertNotNil(result.pdf, result.log)
        XCTAssertTrue(result.warnings.isEmpty, result.warnings.joined(separator: "\n"))
        XCTAssertTrue(result.log.contains("bibtex"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("main.aux").path), "Build output must remain in the temporary output folder")
    }
}
