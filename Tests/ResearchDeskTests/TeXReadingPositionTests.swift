import XCTest
import SwiftUI
import AppKit
import PDFKit
@testable import ResearchDesk

@MainActor
final class TeXReadingPositionTests: XCTestCase {
    private func pdf(_ count: Int) throws -> PDFDocument {
        let result = PDFDocument()
        for number in 1...count {
            let image = NSImage(size: NSSize(width: 612, height: 792), flipped: false) { rect in
                NSColor.white.setFill(); rect.fill()
                ("Page \(number)" as NSString).draw(at: NSPoint(x: 70, y: 700), withAttributes: [.font: NSFont.systemFont(ofSize: 24)])
                return true
            }
            result.insert(try XCTUnwrap(PDFPage(image: image)), at: result.pageCount)
        }
        return result
    }
    private func settle(_ view: NSView) async throws {
        for _ in 0..<8 { view.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
    }
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    private func fixture() throws -> (URL, UserDefaults, String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let domain = "ResearchDesk.ReadingPosition." + UUID().uuidString
        return (root, try XCTUnwrap(UserDefaults(suiteName: domain)), domain)
    }

    func testPageJumpStateIsPerFilePersistentAndClampedForShorterPDFs() throws {
        let (root, defaults, domain) = try fixture()
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: domain) }
        let first = root.appendingPathComponent("first.tex"), second = root.appendingPathComponent("second.tex")
        try "first".write(to: first, atomically: true, encoding: .utf8)
        try "second".write(to: second, atomically: true, encoding: .utf8)
        let id = UUID()
        let model = TeXEditorModel(defaults: defaults, initialDirectory: root, projectID: id)
        try model.load(first)
        let firstID = try XCTUnwrap(model.source?.identity)
        model.document = try pdf(5)
        XCTAssertTrue(model.jumpToPDFPage(" 4 "))
        XCTAssertEqual(model.pdfPage, 4)
        for invalid in ["0", "6", "-1", "abc", ""] { XCTAssertFalse(model.jumpToPDFPage(invalid)); XCTAssertEqual(model.pdfPage, 4) }
        try model.load(second)
        XCTAssertEqual(model.pdfPage, 1)
        model.document = try pdf(3); model.setPDFPage(2)
        model.selectTab(firstID)
        XCTAssertEqual(model.pdfPage, 4)
        model.document = try pdf(3)
        XCTAssertEqual(model.pdfPage, 3)
        let reopened = TeXEditorModel(defaults: defaults, initialDirectory: root, projectID: id)
        XCTAssertEqual(reopened.source?.identity, firstID)
        XCTAssertEqual(reopened.pdfPage, 3)
        reopened.document = try pdf(6)
        XCTAssertEqual(reopened.pdfPage, 3)
    }

    func testNativePDFViewJumpsTracksScrollingAndRestoresReplacementDocument() async throws {
        let (root, defaults, domain) = try fixture()
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: domain) }
        let file = root.appendingPathComponent("main.tex")
        try "source".write(to: file, atomically: true, encoding: .utf8)
        let model = TeXEditorModel(defaults: defaults, initialDirectory: root)
        try model.load(file)
        model.document = try pdf(5)
        let host = NSHostingView(rootView: TeXEditorPane(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.contentView = nil; window.close() }
        try await settle(host)
        let view = try XCTUnwrap(descendants(host).compactMap { $0 as? PDFView }.first)
        XCTAssertTrue(model.jumpToPDFPage("4"))
        try await settle(host)
        XCTAssertEqual(view.document?.index(for: try XCTUnwrap(view.currentPage)), 3)
        view.go(to: try XCTUnwrap(view.document?.page(at: 1)))
        try await settle(host)
        XCTAssertEqual(model.pdfPage, 2)
        model.document = try pdf(6)
        try await settle(host)
        XCTAssertEqual(model.pdfPage, 2)
        XCTAssertEqual(view.document?.index(for: try XCTUnwrap(view.currentPage)), 1)
    }

    func testSourceRestoresTopLogicalRowPerFileAcrossWidthChangesAndReopening() async throws {
        let (root, defaults, domain) = try fixture()
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: domain) }
        let first = root.appendingPathComponent("first.tex"), second = root.appendingPathComponent("second.tex")
        let source = (1...400).map { "Line \($0) 🌙 " + String(repeating: "wrapped text ", count: 14) }.joined(separator: "\n")
        try source.write(to: first, atomically: true, encoding: .utf8)
        try source.write(to: second, atomically: true, encoding: .utf8)
        let id = UUID()
        let model = TeXEditorModel(defaults: defaults, initialDirectory: root, projectID: id)
        try model.load(first)
        let firstID = try XCTUnwrap(model.source?.identity)
        let firstKey = try XCTUnwrap(model.editorPositionKey)
        let host = NSHostingView(rootView: TeXEditorPane(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.contentView = nil; window.close() }
        func editor() throws -> NSTextView { try XCTUnwrap(descendants(host).compactMap { $0 as? NSTextView }.first) }
        func scrollToLine(_ line: Int) throws {
            let editor = try editor(), scroll = try XCTUnwrap(editor.enclosingScrollView), layout = try XCTUnwrap(editor.layoutManager)
            layout.ensureLayout(for: try XCTUnwrap(editor.textContainer))
            let offset = SourceLineNumbers.starts(in: editor.string)[line]
            let y = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: offset), effectiveRange: nil).minY + editor.textContainerInset.height + 1
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y)); scroll.reflectScrolledClipView(scroll.contentView)
        }
        func topLine() throws -> Int {
            let editor = try editor(), scroll = try XCTUnwrap(editor.enclosingScrollView), layout = try XCTUnwrap(editor.layoutManager)
            let glyph = layout.glyphIndex(for: NSPoint(x: 0, y: scroll.contentView.bounds.minY - editor.textContainerInset.height), in: try XCTUnwrap(editor.textContainer))
            let character = layout.characterIndexForGlyph(at: glyph)
            return (editor.string as NSString).substring(to: character).components(separatedBy: "\n").count - 1
        }
        try await settle(host); try scrollToLine(119); try await settle(host)
        XCTAssertEqual(defaults.integer(forKey: firstKey + ".line"), 119)
        try model.load(second)
        try await settle(host); try scrollToLine(29); try await settle(host)
        XCTAssertEqual(defaults.integer(forKey: try XCTUnwrap(model.editorPositionKey) + ".line"), 29)
        window.setContentSize(NSSize(width: 700, height: 700)); try await settle(host)
        model.selectTab(firstID); try await settle(host)
        XCTAssertEqual(try topLine(), 119, "Restore the row, not the old pixel offset under a different wrap width")
        let reopened = TeXEditorModel(defaults: defaults, initialDirectory: root, projectID: id)
        host.rootView = TeXEditorPane(model: reopened)
        try await settle(host)
        XCTAssertEqual(try topLine(), 119)
    }

    func testActualRecompilationReturnsToSavedPage() async throws {
        guard TeXCompiler.tool("pdflatex") != nil else { throw XCTSkip("Local TeX unavailable") }
        let (root, defaults, domain) = try fixture()
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: domain) }
        let file = root.appendingPathComponent("main.tex")
        let pages = (1...5).map { "Page \($0)." }.joined(separator: "\n\\newpage\n")
        try ("\\documentclass{article}\n\\begin{document}\n" + pages + "\n\\end{document}").write(to: file, atomically: true, encoding: .utf8)
        let model = TeXEditorModel(defaults: defaults, initialDirectory: root)
        try model.load(file)
        func build() async throws {
            model.compile()
            for _ in 0..<200 { if !model.compiling { break }; try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertFalse(model.compiling)
            XCTAssertEqual(model.document?.pageCount, 5, model.log)
        }
        try await build()
        model.setPDFPage(4)
        let previous = model.document
        try await build()
        XCTAssertFalse(previous === model.document)
        XCTAssertEqual(model.pdfPage, 4)
    }
}
