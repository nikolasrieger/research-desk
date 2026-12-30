import XCTest
import SwiftUI
import AppKit
import PDFKit
@testable import ResearchDesk

private struct BundleTestTransport: TeXRemoteTransport {
    func run(host: String, script: String, arguments: [String], input: Data?) throws -> Data {
        try TeXProcess.run("/usr/bin/env", arguments: ["python3", "-c", script] + arguments, input: input)
    }
}

final class TeXBundleEditorTests: XCTestCase {
    func testBundleTextTypesAndBinaryRejection() throws {
        for name in ["main.tex", "appendix.ltx", "references.bib", "layout.sty", "journal.cls", "plain.bst", "style.bbx", "labels.cbx", "english.lbx", "settings.cfg", "figure.tikz", "data.csv", "build.log", ".latexmkrc", "README"] {
            let source = TeXDocumentSource(path: "/project/" + name, root: "/project")
            XCTAssertNoThrow(try source.validate(), name)
            XCTAssertEqual(source.isCompilable, name.hasSuffix(".tex") || name.hasSuffix(".ltx"))
        }
        XCTAssertThrowsError(try TeXDocumentSource(path: "/project/figure.pdf", root: "/project").validate())
        XCTAssertThrowsError(try TeXDocumentSource(path: "/outside/references.bib", root: "/project").validate())
        XCTAssertThrowsError(try TeXDocumentSource.decodeText(Data([65, 0, 66])))
        XCTAssertThrowsError(try TeXDocumentSource.decodeText(Data([0xff])))
    }

    @MainActor
    func testMixedTabsRestoreAndSaveBundleDraftsLocallyAndOverSSH() async throws {
        for host in ["", "test.example"] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let domain = "ResearchDesk.BundleTabs." + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
            defer { defaults.removePersistentDomain(forName: domain) }
            let main = root.appendingPathComponent("main.tex"), bib = root.appendingPathComponent("references.bib")
            try "\\bibliography{references}".write(to: main, atomically: true, encoding: .utf8)
            try "@book{original, title={Original}}".write(to: bib, atomically: true, encoding: .utf8)
            let projectID = UUID()
            let model = TeXEditorModel(defaults: defaults, initialDirectory: root, projectID: projectID, remoteIO: TeXRemoteIO(transport: BundleTestTransport()))
            let mainSource = TeXDocumentSource(host: host, path: main.path, root: root.path)
            await model.openSource(mainSource)
            XCTAssertTrue(model.canCompile)
            await model.openSource(TeXDocumentSource(host: host, path: bib.path, root: root.path))
            XCTAssertFalse(model.canCompile)
            let draft = "@book{added2026, title={Added Reference}}"
            model.setText(draft)
            model.compile()
            XCTAssertFalse(model.compiling, "Supporting files must not be sent to LaTeX")
            let restored = TeXEditorModel(defaults: defaults, initialDirectory: root, projectID: projectID, remoteIO: TeXRemoteIO(transport: BundleTestTransport()))
            XCTAssertEqual(restored.source?.name, "references.bib")
            XCTAssertEqual(restored.text, draft)
            XCTAssertTrue(restored.dirty)
            restored.selectTab(mainSource.identity)
            for _ in 0..<20 {
                if restored.citationKeys.contains("added2026") { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(restored.citationKeys, ["added2026"], "Suggestions should include the unsaved bibliography draft")
            let saved = await restored.saveBundleDrafts()
            XCTAssertTrue(saved, restored.log)
            XCTAssertEqual(try String(contentsOf: bib, encoding: .utf8), draft)
            XCTAssertTrue(restored.tabs.allSatisfy { !$0.dirty })
            // A changed file must stop the build without overwriting its new disk contents.
            restored.selectTab(host + ":" + bib.standardizedFileURL.path)
            restored.setText("new draft")
            try "external change".write(to: bib, atomically: true, encoding: .utf8)
            restored.selectTab(mainSource.identity)
            let conflicted = await restored.saveBundleDrafts()
            XCTAssertFalse(conflicted)
            XCTAssertEqual(try String(contentsOf: bib, encoding: .utf8), "external change")
            XCTAssertTrue(restored.tabs.contains { $0.source.name == "references.bib" && $0.dirty })
        }
    }

    @MainActor
    func testBibliographyTabUsesFullWidthEditorAndShowsHiddenConfigFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bib = root.appendingPathComponent("references.bib")
        try "@book{reference, title={Example}}".write(to: bib, atomically: true, encoding: .utf8)
        try "configuration".write(to: root.appendingPathComponent(".latexmkrc"), atomically: true, encoding: .utf8)
        let listing = PickerLocation.list(host: "", path: root.path, showsHiddenFiles: true)
        XCTAssertTrue(listing.0?.entries.contains { $0.name == ".latexmkrc" } == true)
        let domain = "ResearchDesk.BundleLayout." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = TeXEditorModel(defaults: defaults, initialDirectory: root)
        try model.load(bib)
        let view = NSHostingView(rootView: TeXEditorPane(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = view
        defer { window.close() }
        for _ in 0..<4 { view.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
        func descendants(_ node: NSView) -> [NSView] { [node] + node.subviews.flatMap(descendants) }
        let editor = try XCTUnwrap(descendants(view).compactMap { $0 as? NSTextView }.first)
        XCTAssertGreaterThan(try XCTUnwrap(editor.enclosingScrollView).frame.width, 800)
        XCTAssertFalse(descendants(view).contains { $0 is PDFView })
    }
}
