import XCTest
import SwiftUI
import AppKit
import PDFKit
@testable import ResearchDesk

final class TeXWorkspaceTests: XCTestCase {
    func testCitationKeysAndUTF16CompletionRanges() throws {
        let bibliography = """
        @article{Smith2025, title={Example}}
        @book {Jones:2024, title={Another}}
        @comment{ignored, metadata}
        @string{publisher, value}
        """
        XCTAssertEqual(TeXCitations.keys(in: bibliography), ["Smith2025", "Jones:2024"])
        for command in ["cite", "parencite", "textcite", "citep", "autocite*", "nocite"] {
            let text = "🦔 \\" + command + "[see][p. 4]{Smith2025, Jo"
            let range = try XCTUnwrap(TeXCitations.completionRange(in: text, caret: (text as NSString).length))
            XCTAssertEqual((text as NSString).substring(with: range), "Jo")
        }
        XCTAssertNil(TeXCitations.completionRange(in: "\\cite{Smith} prose", caret: 18))
        XCTAssertNil(TeXCitations.completionRange(in: "\\section{Jo", caret: 11))
    }

    @MainActor
    func testTabsRestoreDraftsSelectionAndIndependentComments() throws {
        let domain = "ResearchDesk.TeXTabsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first.tex"), second = root.appendingPathComponent("second.tex")
        try "first".write(to: first, atomically: true, encoding: .utf8)
        try "second".write(to: second, atomically: true, encoding: .utf8)
        let id = UUID()
        let model = TeXEditorModel(defaults: defaults, initialDirectory: root, projectID: id)
        try model.load(first)
        model.addComment(NSRange(location: 0, length: 5))
        model.setText("first draft")
        let firstID = try XCTUnwrap(model.source?.identity)
        try model.load(first)
        XCTAssertEqual(model.text, "first draft", "Opening the current file must preserve its draft")
        try model.load(second)
        XCTAssertEqual(model.tabs.count, 2)
        XCTAssertTrue(model.comments.isEmpty)
        model.selectTab(firstID)
        XCTAssertEqual(model.text, "first draft")
        XCTAssertEqual(model.comments.count, 1)
        XCTAssertTrue(model.dirty)
        let restored = TeXEditorModel(defaults: defaults, initialDirectory: root, projectID: id)
        XCTAssertEqual(restored.tabs.count, 2)
        XCTAssertEqual(restored.source?.identity, firstID)
        XCTAssertEqual(restored.text, "first draft")
        XCTAssertTrue(restored.save())
        restored.closeTab(firstID)
        XCTAssertEqual(restored.source?.name, "second.tex")
        restored.closeTab(try XCTUnwrap(restored.source?.identity))
        let empty = TeXEditorModel(defaults: defaults, initialDirectory: root, projectID: id)
        XCTAssertTrue(empty.tabs.isEmpty)
        XCTAssertNil(empty.source, "Closing all tabs must not reopen the legacy last file")
    }

    @MainActor
    func testCitationCompletionReplacesWholeKey() {
        let source = "🦔 \\cite{First2025, Smith:20"
        let editor = CommentTextView(frame: .zero)
        editor.string = source; editor.citationCompletion = true
        editor.setSelectedRange(NSRange(location: (source as NSString).length, length: 0))
        let view = NotesEditor(text: .constant(source), findRequest: nil, citationKeys: ["Smith:2024", "Smith:2025", "Jones2023"])
        let range = editor.rangeForUserCompletion
        XCTAssertEqual((source as NSString).substring(with: range), "Smith:20")
        let completions = view.makeCoordinator().textView(editor, completions: [], forPartialWordRange: range, indexOfSelectedItem: nil)
        XCTAssertEqual(completions, ["Smith:2024", "Smith:2025"])
    }

    @MainActor
    func testFileBrowserUsesSharedPDFPreview() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("figure.pdf")
        let image = NSImage(size: NSSize(width: 80, height: 80), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill(); return true
        }
        let document = PDFDocument()
        document.insert(try XCTUnwrap(PDFPage(image: image)), at: 0)
        XCTAssertTrue(document.write(to: file))
        let browser = FileBrowserModel(project: Project(name: "Preview", path: root.path))
        browser.show(path: file.path, name: file.lastPathComponent)
        let host = NSHostingView(rootView: FilesPane(browser: browser))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 950, height: 650), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.close() }
        func pdf(in view: NSView) -> PDFView? {
            if let view = view as? PDFView { return view }
            return view.subviews.lazy.compactMap { pdf(in: $0) }.first
        }
        for _ in 0..<40 {
            host.layoutSubtreeIfNeeded()
            if let view = pdf(in: host), view.document != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(pdf(in: host)?.document?.pageCount, 1)
    }

    func testBibliographyResourcesAndInlineItems() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "@article{External2026, title={Example}}".write(to: root.appendingPathComponent("references.bib"), atomically: true, encoding: .utf8)
        let source = TeXDocumentSource(path: root.appendingPathComponent("paper.tex").path, root: root.path)
        let keys = TeXCitations.load(source: source, text: "\\addbibresource{references.bib}\n\\bibitem{Inline2025}\n% \\bibliography{ignored}", io: TeXRemoteIO())
        XCTAssertEqual(keys, ["External2026", "Inline2025"])
    }
}
