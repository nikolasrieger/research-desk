import XCTest
import SwiftUI
import AppKit
import PDFKit
@testable import ResearchDesk

final class TeXEditorLayoutTests: XCTestCase {
    @MainActor
    func testOptionalPanelsFitProjectPane() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("manuscript.tex")
        let text = """
        \\documentclass{article}
        \\usepackage{graphicx}
        \\title{Research manuscript}
        \\author{Research Desk}

        \\begin{document}
        \\maketitle

        \\section{Introduction}
        This is the introduction to our manuscript.
        \\input{sections/results}

        \\end{document}
        """
        try text.write(to: file, atomically: true, encoding: .utf8)
        let domain = "ResearchDesk.TeXLayoutTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = TeXEditorModel(defaults: defaults)
        try model.load(file)
        let image = NSImage(size: NSSize(width: 612, height: 792), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            ("Research manuscript" as NSString).draw(at: NSPoint(x: 130, y: 680), withAttributes: [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.black])
            ("1  Introduction" as NSString).draw(at: NSPoint(x: 70, y: 580), withAttributes: [.font: NSFont.systemFont(ofSize: 17), .foregroundColor: NSColor.black])
            return true
        }
        let pdf = PDFDocument()
        pdf.insert(try XCTUnwrap(PDFPage(image: image)), at: 0)
        model.document = pdf
        let hosting = NSHostingView(rootView: TeXEditorPane(model: model).preferredColorScheme(.dark))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.close() }
        for width in [600, 1000] {
            window.setContentSize(NSSize(width: width, height: 600))
            for panel in ["source", "pdf", "comments", "find"] {
                model.previewVisible = panel == "pdf"
                model.commentsVisible = panel == "comments"
                model.showFind = panel == "find"
                if panel == "find" {
                    model.openFind(replace: true); model.query = "introduction"; model.replacement = "overview"
                }
                if panel == "comments", model.comments.isEmpty {
                    model.addComment(NSRange(location: (text as NSString).range(of: "introduction").location, length: 12))
                    model.comments[0].body = "Add context for the main research question."
                }
                for _ in 0..<4 { hosting.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(25)) }
                let editor = try XCTUnwrap(findEditor(in: hosting))
                let scroll = try XCTUnwrap(editor.enclosingScrollView)
                let rect = scroll.convert(scroll.bounds, to: hosting)
                XCTAssertGreaterThanOrEqual(rect.width, CGFloat(width) * 0.45, "Source must retain readable width with \(panel)")
                XCTAssertGreaterThanOrEqual(rect.minX, -1)
                XCTAssertLessThanOrEqual(rect.maxX, hosting.bounds.width + 1)
                XCTAssertEqual(hosting.bounds.width, CGFloat(width), accuracy: 1)
                if let directory = ProcessInfo.processInfo.environment["TEX_LAYOUT_SCREENSHOTS"],
                   let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("tex-\(width)-\(panel).png"))
                }
            }
        }
    }
    @MainActor
    func testFindReplaceUpdatesSourceCommentsAndSave() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let domain = "ResearchDesk.TeXFindTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let file = root.appendingPathComponent("document.tex")
        try "🦔 tea and TEA".write(to: file, atomically: true, encoding: .utf8)
        let model = TeXEditorModel(defaults: defaults)
        try model.load(file)
        model.addComment(NSRange(location: 3, length: 3))
        let hosting = NSHostingView(rootView: TeXEditorPane(model: model).preferredColorScheme(.dark))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.close() }
        func settle() async throws {
            for _ in 0..<6 { hosting.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(25)) }
        }
        try await settle()
        model.openFind(replace: true)
        model.query = "tea"; model.replacement = "coffee"
        try await settle()
        XCTAssertTrue(model.showFind)
        XCTAssertTrue(model.showReplace)
        let editor = try XCTUnwrap(findEditor(in: hosting))
        model.sendFind(.first)
        try await settle()
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: 3))
        model.sendFind(.next)
        try await settle()
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 11, length: 3))
        model.sendFind(.previous)
        try await settle()
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: 3))
        model.sendFind(.replace)
        try await settle()
        XCTAssertEqual(model.text, "🦔 coffee and TEA")
        XCTAssertTrue(model.dirty)
        XCTAssertNil(model.comments[0].location)
        XCTAssertEqual(model.comments[0].quote, "tea")
        model.sendFind(.replaceAll)
        try await settle()
        XCTAssertEqual(model.text, "🦔 coffee and coffee")
        XCTAssertTrue(NoteSearch.ranges(in: model.text, query: "tea").isEmpty)
        let saved = await model.saveSource()
        XCTAssertTrue(saved)
        XCTAssertFalse(model.dirty)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "🦔 coffee and coffee")
        // Reopening must not replay the last replacement request on another file.
        try model.load(file)
        XCTAssertNil(model.findRequest)
    }

    @MainActor private func findEditor(in view: NSView) -> CommentTextView? {
        if let editor = view as? CommentTextView { return editor }
        for child in view.subviews { if let editor = findEditor(in: child) { return editor } }
        return nil
    }

}
