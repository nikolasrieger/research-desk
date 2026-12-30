import XCTest
import PDFKit
@testable import ResearchDesk

final class BibTeXCompilationTests: XCTestCase {
    func testBibTeXRunsBetweenFirstAndFinalLaTeXPasses() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BibTeX test \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("paper with spaces.tex")
        try "source".write(to: source, atomically: true, encoding: .utf8)
        let compiler = folder.appendingPathComponent("pdflatex")
        let bibtex = folder.appendingPathComponent("bibtex")
        let script = #"""
        #!/bin/sh
        for arg in "$@"; do
          case "$arg" in -output-directory=*) output="${arg#-output-directory=}" ;; esac
        done
        count=0
        test ! -f "$output/count" || count=$(cat "$output/count")
        count=$((count + 1))
        printf '%s' "$count" > "$output/count"
        if [ "$count" -eq 1 ]; then
          mkdir -p "$output/sections"
          printf '\\@input{sections/references.aux}\n' > "$output/paper with spaces.aux"
          printf '\\bibdata{references}\n' > "$output/sections/references.aux"
        else
          test -f "$output/paper with spaces.bbl" || exit 4
        fi
        if [ "$count" -eq 3 ]; then printf 'bibliography PDF' > "$output/paper with spaces.pdf"; fi
        printf 'LaTeX pass %s\n' "$count"
        """#
        let bibliographyScript = #"""
        #!/bin/sh
        test "$1" = './paper with spaces.aux' || exit 5
        test -f "$1" || exit 6
        test -n "$BIBINPUTS" && test -n "$BSTINPUTS" || exit 7
        printf 'bibliography' > 'paper with spaces.bbl'
        printf 'BibTeX completed\n'
        """#
        for (url, contents) in [(compiler, script), (bibtex, bibliographyScript)] {
            try contents.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let result = try await TeXCompiler.compile(source, compiler: compiler, bibtex: bibtex)
        XCTAssertEqual(result.pdf, Data("bibliography PDF".utf8))
        XCTAssertTrue(result.log.contains("LaTeX pass 1"))
        XCTAssertTrue(result.log.contains("BibTeX completed"))
        XCTAssertTrue(result.log.contains("LaTeX pass 3"))

        try "#!/bin/sh\nprintf 'Missing bibliography database\\n'\nexit 2\n".write(to: bibtex, atomically: true, encoding: .utf8)
        let failed = try await TeXCompiler.compile(source, compiler: compiler, bibtex: bibtex)
        XCTAssertNil(failed.pdf)
        XCTAssertTrue(failed.log.contains("BibTeX failed"))
        XCTAssertTrue(failed.log.contains("Missing bibliography database"))
    }

    func testReferenceWarningsDeduplicateAndListMissingKeys() {
        let warnings = TeXCompiler.referenceWarnings(
            latexLog: "LaTeX Warning: Citation `missing' on page 2 undefined on input line 67.\nLaTeX Warning: Citation `another' on page \n4 undefined on input line 69.",
            bibliographyLog: "Warning--I didn't find a database entry for \"missing\"")
        XCTAssertEqual(warnings, ["Unresolved citations: another, missing. Check that each key has an entry in the document's bibliography."])
        XCTAssertTrue(TeXCompiler.referenceWarnings(latexLog: "", bibliographyLog: "").isEmpty)
    }

    func testRealBibliographyIsIncludedInPDF() async throws {
        guard let compiler = TeXCompiler.tool("pdflatex"), let bibtex = TeXCompiler.tool("bibtex") else {
            throw XCTSkip("Local TeX tools are unavailable")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Real BibTeX \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("paper with spaces.tex")
        try #"""
        \documentclass{article}
        \begin{document}
        Example citation \cite{example2026}.
        \bibliographystyle{plain}
        \bibliography{references}
        \end{document}
        """#.write(to: source, atomically: true, encoding: .utf8)
        try "@book{example2026, author={Example Author}, title={Unique Bibliography Title}, publisher={Example Press}, year={2026}}"
            .write(to: folder.appendingPathComponent("references.bib"), atomically: true, encoding: .utf8)
        let result = try await TeXCompiler.compile(source, compiler: compiler, bibtex: bibtex)
        let data = try XCTUnwrap(result.pdf, result.log)
        let text = try XCTUnwrap(PDFDocument(data: data)?.string)
        XCTAssertTrue(text.contains("Unique Bibliography Title"), text)
        XCTAssertFalse(text.contains("[?]"), text)
        XCTAssertTrue(result.log.contains("bibtex"))
        XCTAssertTrue(result.warnings.isEmpty, "First-pass citation warnings must disappear after a successful bibliography build")
        let contents = try String(contentsOf: source, encoding: .utf8)
        try contents.replacingOccurrences(of: "\\cite{example2026}", with: "\\cite{example2026,missingEntry}")
            .write(to: source, atomically: true, encoding: .utf8)
        let incomplete = try await TeXCompiler.compile(source, compiler: compiler, bibtex: bibtex)
        XCTAssertNotNil(incomplete.pdf, "A missing entry is a warning, not a fatal compiler failure")
        XCTAssertEqual(incomplete.warnings.count, 1)
        XCTAssertTrue(incomplete.warnings.first?.contains("missingEntry") == true)
        XCTAssertFalse(incomplete.warnings.first?.contains("example2026") == true)
    }
}
